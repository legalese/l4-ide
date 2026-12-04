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

- String operations are real, not stubs: `__l4_str_concat`, `__l4_str_len`, `__l4_to_string`, plus `TOUPPER`/`TOLOWER`/`TRIM`/`CONTAINS`/`SUBSTRING`/`REPLACE`/`INDEXOF` are implemented in `runtime/jl4-runtime.mjs` and wired through `Lower.hs`. The remaining string limitations are narrower: lengths and indices are JS UTF-16 code units (not Unicode code points), and there is no `SPLIT`.
- A function from which evaluation may reach a `REFUSE`, directly or through a definition it calls in its own module or an imported one, is marked `"supported": false` in the `.schema.json`, with the reason in `unsupportedReason`; so is a function whose own body holds a construct the backend cannot compile, such as a lambda (`GIVEN x YIELD ...`), and a function with an `EITHER` in an input or its result, at any depth (in a `LIST`, a `MAYBE`, a record's field or behind a synonym), because the backend lowers neither `LEFT` nor `RIGHT` and the runtime does not read `{"LEFT": [v]}` or `{"RIGHT": [v]}`, and likewise one with a constructor that carries data, which the runtime does not read or write in its tagged form, `{"Card": {"card fee": 2}}`, and one with a type whose only constructor is named like it and carries fields (``DECLARE `Deposit Refund` IS ONE OF `Deposit Refund` HAS amount IS A NUMBER``), which every other tool reads as a record and the backend does not compile as one. Such a function is not run: `jl4-mlir run` prints the reason on stderr and exits 1, and the WASM server answers `501` with the reason in `error`. Evaluate such a function with jl4-service instead.
- An `EITHER` built or matched only inside a body, with none in the function's inputs or result, does not mark the function unsupported: a `LEFT` or `RIGHT` built there stops with `unresolved runtime symbol 'RIGHT'` (or `'LEFT'`) in `jl4-mlir run`. The lowering also lets a pattern on either match every value.
- A lambda in a definition that a function calls, and a named function passed to a higher-order helper such as `map`, do not mark the function unsupported. It is marked `"supported": true`, and the WASM server answers it `500` with `unresolved runtime symbol` in `error`, where jl4-service answers it.
- An evaluation that stops with an error, such as a division by zero, is answered `500` with the message in `error`, as `{"error": "Division by zero in the operation:\nDIVIDED_BY"}`. jl4-service answers it `422` with the message in a tagged body, as `{"tag": "Error", "contents": {"tag": "InterpreterError", "contents": "Division by zero in the operation:\nDIVIDED BY\n"}}`.
- A function that returns `DEONTIC` is not compiled to wasm. Its wasm body is a placeholder that returns `0.0` ([Lower.hs](src/L4/MLIR/Lower.hs)); the JS runtime evaluates the function instead, walking the contract stored in the `.schema.json` against the request's `events`.
- An `@export` that the export check refuses, because an input or the result has no JSON form, is left out of the `.schema.json`, as jl4-service leaves it out of a deployment; the rest of the file is compiled. A function whose result is a `DEONTIC` itself is not refused, as `jl4-service` deploys it, and is evaluated as above.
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
