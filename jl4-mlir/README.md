# jl4-mlir

MLIR / WebAssembly compiler backend for L4.

Takes a typechecked L4 program (`Module Resolved` straight out of `jl4-core`) and lowers it through MLIR's standard dialects — `func`, `arith`, `scf`, `cf`, `memref`, `llvm` — down to a `.wasm` binary that runs in Node, browsers, or any wasm runtime. Alongside the binary it emits a `.schema.json` sidecar in the shape of [`jl4-service`](../jl4-service/)'s `FunctionSchema`, so a compiled `.wasm` can slot in where the HTTP service already speaks, with the differences listed under [CLI](#cli).

```
test.l4  ──►  MLIR (textual IR)
                │  mlir-opt      (convert-scf-to-cf, *-to-llvm, ...)
                ▼
             LLVM dialect
                │  mlir-translate --mlir-to-llvmir
                ▼
             LLVM IR
                │  llc -march=wasm32 -filetype=obj
                ▼
             wasm32 object
                │  wasm-ld --no-entry --export-dynamic
                ▼
             test.wasm  +  test.schema.json
```

## Why

Running rules via the HTTP evaluator is convenient but slow; on a 12-function `test.l4` fixture each call costs ~160 ms of Haskell CPU. Compiling the same rules to wasm drops per-call cost to tens of microseconds and lets the rules execute anywhere — edge workers, in-browser agents, embedded in other services — without Haskell on the host. See [Performance](#performance).

## Build

```bash
# one-time toolchain setup (macOS)
brew install llvm
export PATH="/opt/homebrew/opt/llvm/bin:$PATH"

cabal build jl4-mlir
```

The runtime toolchain (`mlir-opt`, `mlir-translate`, `llc`, `wasm-ld`) must be on `PATH`. Any recent LLVM/MLIR works; the package has been used with the Homebrew `llvm` and `llvm@22` formulas.

## CLI

```bash
jl4-mlir wasm <file.l4> [-o out.wasm] [-O 0..3] [-v]  # full pipeline
jl4-mlir wasm <file.l4> --mlir-only                   # stop after .mlir
jl4-mlir wasm <file.l4> --llvm-only                   # stop after .ll

jl4-mlir list  <file.wasm>                            # show exports + signatures
jl4-mlir run   <file.wasm> -f <fn-name>               # invoke; JSON in on stdin
```

Example:

```bash
jl4-mlir wasm validation/test.l4 -o /tmp/test.wasm
jl4-mlir list /tmp/test.wasm
echo '{"arguments":{"years of service":5,"performance rating":4}}' \
  | jl4-mlir run /tmp/test.wasm --function is-eligible
# {"contents":{"result":{"value":true}},"report":"default","tag":"SimpleResponse"}
```

The request and response shapes are those of [`jl4-service`](../jl4-service/)'s `POST /deployments/<id>/functions/<fn>/evaluation` endpoint, so a client that sends every input with a value of its type gets the same answer from either backend.
A required input left out or sent as null, a record input missing a required field, or a list input with a null element is refused, naming the first such input.
The HTTP wrapper (`scripts/wasm-server.mjs`) answers `422` with `jl4-service`'s own body, `{"contents":{"contents":"Parameter 'y': missing required parameter","tag":"InterpreterError"},"report":"default","tag":"Error"}`; for a field or element sent as null, `jl4-service`'s message is its JSON decoder's instead (`Expected JSON boolean but got: Null`).
`jl4-mlir run` exits 1: with `Request validation failed: Missing required parameters: p` for an input left out, and with the runtime's `MissingInputError` for one sent as null or missing inside a record or list.
A function the schema marks `"supported": false` is not run, and an evaluation that stops with an error is answered in another shape; see [Scope & limitations](#scope--limitations).
Beyond that they differ, at least in these ways (read from the source; this is not an exhaustive audit):

- a successful response carries no `presumed` list, which the service's always does;
- a `BOOLEAN` sent as `{}`, or as any other value JavaScript counts as true, such as `"no"`, reads `TRUE` (`marshalArg`), where the service takes `{}` as not known;
- an enum value the schema does not list becomes the enum's first member, where the service refuses it;
- a `TYPICALLY` default is not used, and `presumption` is not read: the WASM schema lists a defaulted input as required, where the service's lets a caller leave it out.

### DATETIME inputs and text

A DATETIME input (`"format": "date-time"` in the schema), and the text that `TODATETIME`, `DATETIME_FROM_TEXT` and a request read a DATETIME from, are read as the interpreter reads them, in the zone of the document.
The zone is what the module's own `TIMEZONE` export returns (the lowering of `TIMEZONE IS`, a literal or a name such as `SGT`), and `Etc/UTC` when the document declares none.
Card Z1b, option B, accepted by Meng 2026-12-04; the choices the card leaves are decided by Claude 2026-12-05, pending Meng's review.

| The text                                                                              | The instant                  | The zone       |
| ------------------------------------------------------------------------------------- | ---------------------------- | -------------- |
| `Z`, an offset, `UTC` or `GMT` straight after the time, or a space and `UTC` or `GMT` | the one the text names       | the document's |
| an offset or `Z`, then `[Zone]`                                                       | the one the text names       | that name      |
| a time with seconds, a space and an `Area/City` name the interpreter's list has       | that local time in that zone | that name      |
| `[Zone]` with no offset, an `Area/City` name the interpreter's list has               | that local time in that zone | that name      |
| no zone and no offset                                                                 | that clock time              | the document's |

A local time is turned into an instant by the two-candidate method (the offsets a day before and a day after, each kept where it agrees with itself), and is refused where the zone skips it, has it twice, or has no reliable data for it after 2037 in a zone that still changes its clocks.
A refusal is the interpreter's own message.
The WASM server answers an input the reader refuses with status `422` and a message that names the input, `Parameter 'd': could not read "2026-03-08T02:30:00" as a DATETIME: that local time does not exist in America/Chicago, the time zone of the document: ...`, and `jl4-mlir run` exits 1 with that message.
jl4-service gives the same status for a refusal that depends on the document's zone, but in the reader's words alone, which quote the text and do not name the input ([its README](../jl4-service/README.md#values-of-the-wrong-form)); `jl4-mlir` names the input in every refusal.
`TODATETIME` gives `NOTHING` for such a text, and `DATETIME_FROM_TEXT` stops the evaluation with the reader's words (`500` here, as for any evaluation error, see below).
`DATETIME_IN_TZ` is lowered too.
Before this, `jl4-mlir run --node` read every DATETIME input as `1970-01-01T00:00:00Z` whatever the text, `TODATETIME` ignored the document's zone and read a text with no zone in the host's zone, and a time with a name after a space or in brackets was `NOTHING`.

The zone names are the list the interpreter reads (`knownTZ`), copied into the runtime between the `BEGIN GENERATED` and `END GENERATED` markers of `runtime/jl4-runtime.mjs` by `scripts/known-zones.hs`; a test in `test/Main.hs` fails when the copy and the list differ.
The runtime cannot take its zone names from the host's `Intl`, which also takes a name in any case (`america/new_york`) and an offset (`+08:00`).
The compiled backend takes zone offsets from the host's `Intl`; the interpreter takes them from the `tz` package's data.
Versions as read on 2026-12-06: the Haskell `tzdata` package 0.2.20260911.0 (from the build plan), which ships IANA 2026c (its `tzdata.cabal` says so), and Node 26.4.0 with `process.versions.tz` 2026a.
Neither is said to be the right one.
Measured on 2026-12-06 on Node 26.4.0 with tz 2026a, the two differ by an hour in eight zones and agree in the others: `Africa/Casablanca` and `Africa/El_Aaiun` from 2026-09-20, and `America/Edmonton`, `America/Inuvik`, `America/Vancouver`, `America/Yellowknife`, `Canada/Mountain` and `Canada/Pacific` from 2026-11-01 (the two differ on some days from those dates, not on every day after them: local noon on each day from 2026-01-01 to 2028-12-30, 756 of 1095 days for each Moroccan name and 315 of 1095 for each of the six Canadian names differ; on the other days and before those dates the two agree).
Which zones differ depends on the host's tz release: on Node 24.22.3 with tz 2026e (GitHub's runner, 2026-12-06) those eight agree, and `America/Winnipeg`, `America/Rainy_River` and `Canada/Central` give 17:00Z for local noon on 1 January 2027 and 2028, where the interpreter's data (IANA 2026c) give 18:00Z.
On Node 26.4.0 (tz 2026a), in those zones, on those days, the compiled backend reads a local time an hour from the interpreter's, reads an offset the interpreter refuses (`"2027-01-15T10:30:00-08:00[America/Vancouver]"` is 18:30 UTC compiled, where the interpreter says the offset of `America/Vancouver` at that time is -07:00), and refuses an offset the interpreter reads (`"2027-01-15T10:30:00-07:00[America/Vancouver]"` and `"2027-01-15T10:30:00+00:00[Africa/Casablanca]"`).
`runtime/datetime-reader.test.mjs` pins this: `test/fixtures/datetime-reader.expected.json` holds the interpreter's instant for local noon on 1 January and 1 July of 2026, 2027 and 2028 in each of the 553 zones with a `/` in their names (`zoneClocks`); a row that matches passes, a row that differs by exactly an hour in any zone is only noted (the note names the zones, says which are among the eight and which are not, and prints the host's Node and tz versions), and any other difference fails; the test also fails when more than 40 of the 553 zones differ by an hour, so a release that moves a few zones does not fail an unrelated pull request and a reader that goes wrong, such as one that ignores summer time, does fail it; the list of eight only labels the note, and one of the eight that agrees on the host is noted too.
What still fails is a host-data change that is not exactly an hour (a 30-minute rule, a zone that moves by two hours) and a release that moves more than 40 zones at once (decided by Claude 2026-12-06, pending Meng's review).
The host cannot work with `Factory` at all, which it refuses where the interpreter reads it.
After 2037 a local time in a zone that still changes its clocks is refused when either the interpreter's list or the host's data says so.

What the compiled reader does not read, and refuses, where the interpreter reads: a year that is not four digits (the year 0000 is read), a second 60 with `Z`, an offset or `UTC`, a fraction of a second of more than six digits, `Factory` after an offset (after a space, or in brackets with no offset, both refuse it), an offset the interpreter's data give in the eight zones above on the days where the two differ, and, after 2037, a local time in a zone that still changes its clocks where the host's data say it does, which the interpreter's list may not.
`runtime/datetime-reader.test.mjs` runs the reader over `test/fixtures/datetime-reader.expected.json`, the interpreter's answer for each of 137 texts in five documents (`scripts/gen-datetime-expected.mjs` writes it from a built `l4`, and `--check` says whether it is current; a `jl4-mlir-test` case fails when it is not), and `test/fixtures/datetime-input*.l4` with their `.cases.json` are run against jl4-service by `scripts/parity-harness.mjs`.
`DATETIME_DATE` and `DATETIME_TIME` read the clock of the DATETIME's own zone, from the host's `Intl`, as the interpreter's do; a DATETIME whose zone is empty, or one `Intl` cannot work with, has its UTC clock read.
In a document whose `TIMEZONE IS` zone the interpreter cannot load, the interpreter stops there with "Could not load timezone", and the compiled backend answers: for an input `"2026-01-31T10:30:00Z"` the hour is 10 in a document in `Nowhere/Land` (UTC's clock) and 18 in one in `"+08:00"`, which `Intl` takes as an offset (measured on 2026-12-06).
The parity fixtures call them for an input, for the text of `TODATETIME` and through `DATETIME_IN_TZ`, in a document in `Asia/Singapore`, one in `America/Chicago`, one with `TIMEZONE IS SGT` and one with none.
After 2037, in a zone that still changes its clocks, the interpreter's data stop and `DATETIME_TIME` gives a wrong hour (smucclaw/l4-ide#1134: hour 17 for `2040-07-01T23:00:00Z` in `America/Chicago`); the compiled backend gives the host's, 18, and that row is in the node test and not in the parity fixtures (decided by Claude 2026-12-06, pending Meng's review).
Not changed here, and known: `DATETIME_FROM_DTZ` (and so `Datetime`) turns a local time into an instant with the offset at that clock reading taken for UTC, which is off by an hour for some local times within hours of a clock change (`DATETIME_FROM_DTZ` of 03:30 on 8 March 2026 in `America/Chicago` is 09:30 UTC compiled and 08:30 UTC interpreted), and takes the earlier instant of a time the zone has twice where the interpreter takes the later.

## Architecture

| Module                                                        | Role                                                                                                                                                                                      |
| ------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [`L4.MLIR.Lower`](src/L4/MLIR/Lower.hs)                       | `Module Resolved → MLIRModule`. Lambda-lifts WHERE / LET IN bindings with proper closure conversion, mangles overloaded names by arity, synthesizes externs for unresolved prelude calls. |
| [`L4.MLIR.Emit`](src/L4/MLIR/Emit.hs)                         | MLIR textual IR pretty-printer.                                                                                                                                                           |
| [`L4.MLIR.Dialect.*`](src/L4/MLIR/Dialect/)                   | Op constructors for `func`, `arith`, `scf`, `cf`, `memref`, `llvm`.                                                                                                                       |
| [`L4.MLIR.Runtime.Builtins`](src/L4/MLIR/Runtime/Builtins.hs) | Runtime imports (`__l4_min`, `__l4_list_count`, `__l4_alloc`, ...) declared as externs; resolved at wasm load time.                                                                       |
| [`L4.MLIR.Schema`](src/L4/MLIR/Schema.hs)                     | Emits the `.schema.json` sidecar — same shape as `jl4-service`'s `FunctionSchema.hs`.                                                                                                     |
| [`L4.MLIR.Marshal`](src/L4/MLIR/Marshal.hs)                   | JSON request / response types (`FnArguments`, `SimpleResponse`, etc.) that mirror `Backend.Api` verbatim.                                                                                 |
| [`L4.MLIR.Pipeline`](src/L4/MLIR/Pipeline.hs)                 | Drives `mlir-opt` → `mlir-translate` → `llc` → `wasm-ld`.                                                                                                                                 |

### ABI: uniform f64

Every L4 value crosses function boundaries as a single f64. Numbers and booleans use the value numerically (`0.0` / `1.0` for bool). Pointers (strings, records, lists, MAYBE) are bit-cast through an i64, so the f64 payload _is_ the pointer. In linear memory a slot is always 8 bytes — read it as f64, and `bitcast f64 → i64` recovers the original integer unchanged.

One consequence: when calling wasm from JavaScript, pointer-typed arguments must be passed as the f64 _bit pattern_ of the u64 pointer (not as a plain JS number, which would be reinterpreted as the IEEE 754 encoding of that integer). The Node runtime generated by `jl4-mlir run` handles this with an 8-byte scratch `DataView`; see [`app/Main.hs`](app/Main.hs) `generateNodeRunner`.

### Memory layout

| L4 type                       | Representation                                                              |
| ----------------------------- | --------------------------------------------------------------------------- |
| `NUMBER`, `BOOLEAN`           | Plain f64                                                                   |
| `STRING`                      | Pointer to NUL-terminated UTF-8 bytes                                       |
| record `R HAS a IS T, b IS U` | Pointer to contiguous 8-byte slots, one per field in declaration order      |
| `LIST OF T`                   | Null-terminated linked list of 16-byte nodes (slot 0 = head, slot 1 = tail) |
| `MAYBE T`                     | Pointer to a 2-slot record (slot 0 = tag `0.0`/`1.0`, slot 1 = payload)     |
| `DECLARE D IS ONE OF A, B, C` | Numeric enum tag as f64 (`0.0`, `1.0`, ...)                                 |

Optional record fields (those absent from the schema's `required` list) are always emitted as `MAYBE` records.

## Scope & limitations

This is a working compiler, not a finished one. Out of 431 `.l4` files in this repository, the batch script compiles 379 to either a `.wasm` binary or a valid MLIR module; the remaining 52 fail at jl4-core's typecheck stage, not in the MLIR backend.

Known gaps:

- String operations are real, not stubs: `__l4_str_concat`, `__l4_str_len`, `__l4_to_string`, plus `TOUPPER`/`TOLOWER`/`TRIM`/`CONTAINS`/`SUBSTRING`/`REPLACE`/`INDEXOF` are implemented in `runtime/jl4-runtime.mjs` and wired through `Lower.hs`. Lengths and indices count Unicode code points, as jl4-service's do; there is no `SPLIT`.
- A function from which evaluation may reach a `REFUSE`, directly or through a definition it calls in its own module or an imported one, is marked `"supported": false` in the `.schema.json`, with the reason in `unsupportedReason`; so is a function whose own body holds a construct the backend cannot compile, such as a lambda (`GIVEN x YIELD ...`), and a function with an `EITHER` in an input or its result, at any depth (in a `LIST`, a `MAYBE`, a record's field or behind a synonym), because the runtime does not read `{"LEFT": [v]}` or `{"RIGHT": [v]}`, and likewise one with a constructor that carries data, which the runtime does not read or write in its tagged form, `{"Card": {"card fee": 2}}`, and one with a type whose only constructor is named like it and carries fields (``DECLARE `Deposit Refund` IS ONE OF `Deposit Refund` HAS amount IS A NUMBER``), which every other tool reads as a record and the backend does not compile as one. Such a function is not run: `jl4-mlir run` prints the reason on stderr and exits 1, and the WASM server answers `501` with the reason in `error`. Evaluate such a function with jl4-service instead.
- A field that is worked out (`area IS A NUMBER MEANS width TIMES depth`), and a rule read with `'s`, are not stored in the record. A function that reads one as `p's area`, itself or in a definition it calls, is marked `"supported": false`, with the field's name in the reason. Written as a call, `area p`, it is compiled.
- A field of one choice of a `ONE OF` (`Square HAS side IS A NUMBER`) is not kept, so a function that reads one is marked `"supported": false` too.
- An `EITHER` built or matched only inside a body, with none in the function's inputs or result, is compiled (`test/fixtures/either-probe.l4`, which CI compares with jl4-service).
- A lambda in a definition that a function calls, and a named function passed to a higher-order helper such as `map`, do not mark the function unsupported. It is marked `"supported": true`, and the WASM server answers it `500` with `unresolved runtime symbol` in `error`, where jl4-service answers it.
- An evaluation that stops with an error, such as a division by zero, is answered `500` with the message in `error`, as `{"error": "Division by zero in the operation:\nDIVIDED_BY"}`. jl4-service answers it `422` with the message in a tagged body, as `{"tag": "Error", "contents": {"tag": "InterpreterError", "contents": "Division by zero in the operation:\nDIVIDED BY\n"}}`.
- A function that returns `DEONTIC` is not compiled to wasm. Its wasm body is a placeholder that returns `0.0` ([Lower.hs](src/L4/MLIR/Lower.hs)). The JS runtime can walk a contract stored in the `.schema.json`, but the export check refuses an `@export` of a contract rule, so no export carries one.
- An `@export` that the export check refuses, because an input or the result has no JSON form, a contract rule's `DEONTIC` result included, is left out of the `.schema.json`, as jl4-service leaves it out of a deployment; the rest of the file is compiled.
- No GraphViz rendering of a trace. jl4-service answers an evaluation with `?trace=full&graphviz=true` with one, tagged `GraphVizResponse`; the WASM server ignores `graphviz`. A request with `?trace=full` gets the trace itself, tagged `TraceResponse`, with `result` and `reasoning`.
- The WASM server answers only the evaluation route, and reads the trace level only from the `?trace=` query, not from the `X-L4-Trace` header that jl4-service also accepts. It has no state-graphs route: each state graph's GraphViz source is in the `.schema.json`, written when the program is compiled.
- Only the Node.js wasm runtime is wired end-to-end for marshaling. `--wasmtime` / `--wasmer` flags exist but are not yet connected to the schema-driven marshaler.

## Performance

Benchmark on the same `test.l4` fixture (kept outside this repo) — 12 exported functions, 100 calls each = 1,200 calls total. Both backends serve HTTP on loopback, accept the same `{arguments: ...}` body, and returned the same `SimpleResponse` envelope as of the README's first commit (2026-04-12), before the service added `presumed` to its responses (2026-10-02).

| Backend                                       |  Wall time | Per-call avg | Server RSS |
| --------------------------------------------- | ---------: | -----------: | ---------: |
| `jl4-service` (Haskell evaluator)             |  **159 s** |       132 ms |     127 MB |
| `jl4-mlir` (Node HTTP wrapper around `.wasm`) | **173 ms** |      0.14 ms |     ~75 MB |

Across non-trivial functions (anything taking a record input), the wasm path runs between 1,300× and 2,000× faster per call and uses ~40% less server memory. Tiny scalar-only functions (`is-eligible`, `calculate-bonus`) are a wash because per-request overhead dominates on both sides.

Output correctness was verified on all 12 exports by then: 11 returned JSON byte-identical to the service, 1 (`order-total`) differed by a single ULP due to floating-point accumulation order.

## Scripts

```bash
jl4-mlir/scripts/batch-compile.sh     # scan every .l4 in the repo and report compile status
```

## See also

- [jl4-core](../jl4-core/) — parser, typechecker, evaluator
- [jl4-service](../jl4-service/) — HTTP/MCP decision service (the reference wire format)
- [jl4-wasm](../jl4-wasm/) — unrelated: a WebAssembly build of the _L4 compiler itself_ for in-browser editing
