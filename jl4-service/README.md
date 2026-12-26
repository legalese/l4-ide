# jl4-service

Multi-tenant decision service for L4 rule bundles. Deploy L4 programs as persistent, namespaced REST APIs with zip-upload bundles, async non-destructive deploys, backwards-compatibility-gated updates, and filesystem persistence.

## Features

- **Multi-tenant** — isolated deployments under `/deployments/{id}`
- **Zip-bundle deployment** — upload multiple `.l4` files at once, persisted to disk
- **Filesystem-backed** — deployments auto-reload on startup
- **Staging** — old version serves traffic while new bundle compiles
- **Deduplication** — SHA-256 content hash skips recompilation of identical sources
- **Health check** — `GET /health` with deployment counts
- **Concurrency limits** — configurable, returns 503 when exceeded
- **Per-evaluation memory limit** — GHC allocation limit (default 256 MB)
- **Configurable timeouts** — separate eval and compile timeouts
- **Upload validation** — zip size, file count, path traversal, deployment ID format
- **Structured logging** — JSON lines to stdout
- **OpenAPI** — metadata at `/deployments/{id}/openapi.json`
- **GraphViz DOT output** — raw DOT only, clients render themselves

## Quick Start

```bash
# Build
cabal build jl4-service

# Start with default settings (port 8080, store at /tmp/jl4-store)
cabal run jl4-service

# Start with debug logging and custom port
cabal run jl4-service -- --debug --port 9000 --store-path ~/.local/share/jl4-service

# Or configure via environment variables
JL4_PORT=9000 JL4_DEBUG=true cabal run jl4-service
```

## Deploying a Bundle

Create a zip archive containing `.l4` files, then upload it:

```bash
# Create a bundle
cd jl4/experiments && zip -r /tmp/bundle.zip *.l4

# Deploy with a chosen ID
curl -X POST http://localhost:8080/deployments \
  -F "id=my-rules" \
  -F "sources=@/tmp/bundle.zip"
# Returns 202 with {"id":"my-rules","status":"compiling","updateId":"<job>"}

# Poll the deploy/update job until it applies (or is rejected)
curl http://localhost:8080/deployments/my-rules/updates/<job>
# {"updateId":"<job>","deploymentId":"my-rules","status":"applied"}
# (with "refusedExports" when an @export could not be deployed; see below)

# The deployment itself is then ready
curl http://localhost:8080/deployments/my-rules
# {"id":"my-rules","status":"ready",...}
```

If you omit the `id` field, a UUID is generated automatically.

L4 functions are discovered via `@export` annotations in the source:

```l4
@export default Check whether a person qualifies
GIVEN walks IS A BOOLEAN
      eats  IS A BOOLEAN
      drinks IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE compute_qualifies IF walks AND eats AND drinks
```

## Libraries and `IMPORT`

A deployment resolves an `IMPORT` against the files of its own bundle and the standard library built into the service, and against nothing else.
The service does not read `JL4_LIBRARY_PATH`, its working directory or the per-user library folder.
A library that is not part of the standard library has to be in the bundle, beside the file that imports it.
A bundle file named like a standard library module, such as `prelude.l4`, is used for the bundle's own imports in place of the built-in one.

The service logs three `WARN` lines about this:

- `JL4_LIBRARY_PATH is set and ignored`, at start-up, with the path, when the variable is set.
- `Bundle file stands in for a standard library module`, each time a bundle is compiled that ships a file named like a standard library module with different text. It names the deployment, the file and the module.
- `Bundle IMPORT resolves to nothing: no bundle file and no built-in standard library module has this name`, for each `IMPORT` that resolves to neither. It names the deployment, the importing file and the module, and is logged when the bundle is compiled, which a restart does again from the stored sources. The deployment is still accepted, and a call that needs the missing definition answers 422.
  When the module's name differs only in capital letters from a built-in standard library module, or from a bundle `.l4` file the importing file could have reached (other than itself), the line also has a `hint` field: ``Capital letters count in a module name: `dayDate` and `daydate` are different names. Did you mean `daydate`?``.
  When the only near match is the importing file itself (`Foo.l4` that writes `IMPORT foo`), the `hint` is `` `foo` differs from `Foo`, the name of this file's own module, only in its capitals. If you meant this file, remove the IMPORT: a module cannot import itself, and a file's own definitions need no IMPORT. ``
  For a name that differs by more than capitals in a way some disks ignore, such as `ß` for `ss`, the field begins `Module names must match exactly, letter for letter:` instead.
  When a bundle file of the module's name ends in `.L4` rather than `.l4` (`rates.L4` for `IMPORT rates`), in a folder the importing file could have reached, the `hint` also says to rename it, on a line of its own: `` `IMPORT rates` cannot use `rates.L4`, because a module's file name must end in `.l4`, in small letters. To use that file, rename it to `rates.l4`. ``
  A restart compiles the `.l4` files of the store only, so the `hint` for such a file is on the deploy's line and not on the restart's.

[Library Resolution](../doc/reference/libraries/resolution.md) has the whole order for the `l4` command and the editor.

## API Reference

### Health

| Method | Endpoint  | Description                               |
| ------ | --------- | ----------------------------------------- |
| `GET`  | `/health` | Health check with deployment state counts |

Returns `{"status":"healthy","deployments":{"total":N,"ready":N,"pending":N,"compiling":N,"failed":N}}`. Exempt from the concurrency limiter so orchestrator probes always succeed.

### Control Plane

Manage deployment lifecycle.

| Method   | Endpoint                          | Description                                                                                           |
| -------- | --------------------------------- | ----------------------------------------------------------------------------------------------------- |
| `POST`   | `/deployments`                    | Create or overwrite a deployment (multipart: `id` + `sources` zip)                                    |
| `GET`    | `/deployments`                    | List all deployments (`?functions=simple\|full\|none`, `?scope=id`)                                   |
| `GET`    | `/deployments/{id}`               | Get the **live** deployment status (`?functions=simple\|full\|none`; triggers compilation if pending) |
| `GET`    | `/deployments/{id}/updates/{job}` | Poll an async deploy/update job (see below)                                                           |
| `PUT`    | `/deployments/{id}`               | Update an existing deployment, enforcing the backwards-compatibility gate                             |
| `DELETE` | `/deployments/{id}`               | Remove a deployment                                                                                   |

Deployment states: `pending` (lazy-load, not yet compiled), `compiling` (compilation in progress), `ready` (compiled and serving), `failed` (compilation error stored). `GET /deployments/{id}` always reflects the **live** deployment only — an in-flight `POST`/`PUT` never changes it.

#### Async deploy/update jobs

`POST` and `PUT` are asynchronous and non-destructive. They return `202` with `{"status":"compiling","updateId":"<job>"}`; the work (compile + bounded time/memory, plus the compatibility check on `PUT`) runs in the background. The currently-live version keeps serving the whole time — nothing is persisted or swapped unless the new bundle compiles **and** (for `PUT`) is backwards-compatible. A brand-new `POST` id simply does not exist (`GET` 404s) until its job applies.

Poll the returned job at `GET /deployments/{id}/updates/{job}`:

| Status      | Meaning                                                            |
| ----------- | ------------------------------------------------------------------ |
| `compiling` | Still compiling / being compatibility-checked                      |
| `applied`   | The new bundle is compiled, compatible, and now the live version   |
| `rejected`  | Breaking change, compile failure, or timeout — `error` has details |

`POST` is **ungated** (create/overwrite — it does not run the compatibility check). `PUT` enforces the **backwards-compatibility gate**: the new bundle's exported-function interface (every parameter name/type/required-ness and the return type, recursively) must stay compatible with what is currently deployed. Adding a new optional parameter or a new function is fine; renames, type changes, removed/newly-required parameters, narrowed input enums (and the mirror cases on the return value) are rejected. For a `oneOf`, a form (the names, or the tagged object) that is removed is rejected; one that is added is fine on an input and rejected on the return value, as a new enum value there is; a form on both sides is compared by these same rules. The keys of the tagged object are constructors, of which a value holds one, so they are compared as an enum's values are, not as a record's fields: a constructor that carries data added to the return value is rejected ("may now return new values"), one removed from an input is rejected ("no longer accepts"), and the fields of a constructor on both sides are compared as a record's are. A type whose only constructor is named like it is a record, its fields alone; given a second constructor, its form changes to the tagged object, and that is rejected in either direction with "form changed from an object of its fields (amount) to an object keyed by its constructor (Appealed, Outcome)". Terminal jobs are retained for 10 minutes, then pruned.

#### An `@export` that cannot be sent

An `@export` whose input or result has no JSON form (an `EVENT`, a function, a `DEONTIC`, and the other types in [the error's reference entry](../doc/reference/errors/README.md#an-export-with-an-input-or-result-that-cannot-be-sent-yet)), that reaches an `ASSUME` through another rule or an imported file ([the reference entry](../doc/reference/errors/README.md#an-export-that-reaches-an-assume-it-cannot-be-given)), or that reads an `ASSUME` with no written type ([its entry](../doc/reference/errors/README.md#an-export-that-reads-an-assume-with-no-written-type)), is left out of the deployment, and the file's other exports are deployed.
The deployment names each one it left out, with the reasons the editor and `l4 check` give, in a `refusedExports` field: in the applied job, and in the `metadata` of `GET /deployments/{id}` and of the list.

```json
"refusedExports": [
  { "name": "who acted", "file": "rules.l4",
    "reasons": ["`who acted` cannot be deployed, because its input `e` is an EVENT. ..."] }
]
```

The field is left out when nothing was refused, so a client that does not know it sees the same response as before.
It follows the visibility headers, as `functions` and `files` do: with `X-Include-Functions: false` it is left out, and with `X-Include-Files: false` each entry is left without its `file`.
That holds for the deployment's status, the list, the job, an identical `POST` that answers at once, MCP's `tools/list`, and the reason a call is given (below), which a caller that may not see functions does not get.

**Two exports may answer to the same name**: two files may export the same name, or one file may export two names that sanitize the same (`` `who-acted` `` and `who acted`).
The export check judges each export by itself, so it may refuse one and not the other.
The name is then served, by the export the check does not refuse: it is among the functions, a call by it is answered, and over MCP it is a tool.
The refused entry is still listed, with its `file`, and carries `"nameServed": true`, so a client reading `refusedExports` must not conclude that a name listed there cannot be called; it can, whenever `nameServed` is true.
A name is served when a call by it would reach a served export: the same name, or one that sanitizes to the same name, as a call's own name is matched.
A call to a refused export answers `404`, as for a function that does not exist, with an `error` that begins ``Function not found: `who acted` cannot be deployed, because`` and gives the reasons.
Over MCP the export is not among the tools; `tools/list` names each one left out, with its reasons, under the result's `_meta`, as `l4/refusedExports` (`deployment`, `name`, `file`, `reasons`, and `nameServed` when true), and a `tools/call` of the name it would have had (`who-acted`) gets the `-32602` error a name that is no tool gets, with the reason added: ``Unknown tool: who-acted: `who acted` cannot be deployed, because ...``.
A `PUT` that leaves out a function the live version serves is rejected as a breaking change, and the message says `rule who acted removed: `who acted` cannot be deployed, because ...`.

A deployment in which **every** `@export` is refused is still rejected, with the reasons, because it would serve nothing.
The rule is about the whole deployment, not each file: a file all of whose exports are refused deploys, with nothing served from it, when another file in the deployment has an export that is served.
A parse or type error in any file still rejects the whole deployment.
A restart compiles the stored sources the same way, so a deployment stored before an export was refused comes back with its other exports, and says which one it left out.
Under `--lazy-load`, MCP's tool list is read from the metadata cache that the service which last compiled the deployment wrote, so a cache written before the export check can list as a tool an export this build refuses, until the deployment is compiled.
A call to it compiles the deployment, and then gets the error for a function that is not there with the reason: ``Function not found: `who acted` cannot be deployed, because ...``.

`l4 check` warns about a refused export, so `l4 deploy` uploads the file and prints what the service left out.
A service built before this behaviour answers it as it would any client: one with the export check rejects the whole file, and one older than the export check publishes the export unchecked.

**Optimistic compilation:** Evaluation and function listing on pending deployments trigger compilation with a 2-second optimistic timeout. If compilation finishes within 2 seconds, the result is returned inline (200). If not, the response is HTTP 202 with `{"status":"compiling","retryAfterMs":2000}` and a `Retry-After: 2` header — the client should retry after the delay. File browsing endpoints never require compilation.

**Validation rules:**

- Deployment IDs: max 36 characters, `[a-zA-Z0-9_-]` only, no `..` sequences
- Zip uploads: max 2 MB (configurable), max 5096 files (configurable), no path traversal
- If the `id` field is omitted, a UUID is generated automatically
- Duplicate detection: if the uploaded sources match the deployment already registered under the requested id (by content hash), that deployment is returned, as `ready` with no `updateId`, instead of recompiling
- **An upload without an `id` always compiles and takes a deployment slot.** It is given a new id, so it never matches an existing deployment, however identical its sources. A client that redeploys in a loop without an `id` therefore gains one deployment per upload, until the service reaches `--max-deployments` (default 1024) and rejects every new one with `400` `Maximum deployment limit reached`. To replace a deployment rather than add one, send the same `id` each time, or `PUT /deployments/{id}`. Until legalese/l4-ide#571, an upload whose sources matched any ready deployment got that deployment back, whatever id it asked for, and nothing was created

### Data Plane

Evaluate functions within a deployment. All routes are available in both short form (`/{id}/{fn}/...`) and long form (`/deployments/{id}/functions/{fn}/...`).

| Method | Endpoint                                               | Short Route                      |
| ------ | ------------------------------------------------------ | -------------------------------- |
| `GET`  | `/deployments/{id}/functions`                          | `/{id}/functions`                |
| `GET`  | `/deployments/{id}/functions/{fn}`                     | `/{id}/{fn}`                     |
| `POST` | `/deployments/{id}/functions/{fn}/evaluation`          | `/{id}/{fn}/evaluation`          |
| `POST` | `/deployments/{id}/functions/{fn}/evaluation/batch`    | `/{id}/{fn}/evaluation/batch`    |
| `POST` | `/deployments/{id}/functions/{fn}/query-plan`          | `/{id}/{fn}/query-plan`          |
| `GET`  | `/deployments/{id}/functions/{fn}/state-graphs`        | `/{id}/{fn}/state-graphs`        |
| `GET`  | `/deployments/{id}/functions/{fn}/state-graphs/{name}` | `/{id}/{fn}/state-graphs/{name}` |
| `GET`  | `/deployments/{id}/openapi.json`                       | `/{id}/openapi.json`             |
| `GET`  | `/deployments/{id}/files`                              | `/{id}/files`                    |
| `GET`  | `/deployments/{id}/files/{path}.l4`                    | `/{id}/{path}.l4`                |

Function names with spaces can use hyphens or URL-encoding in the path (e.g., `check-person` or `check%20person` for `check person`).

### File Browsing

Browse L4 source files within a deployment. **File browsing works immediately after upload — no compilation required.** This includes all deployment states: pending, compiling, ready, and failed.

| Method | Endpoint                            | Description                                                    |
| ------ | ----------------------------------- | -------------------------------------------------------------- |
| `GET`  | `/deployments/{id}/files`           | List files with content (`?identifier=`, `?search=`, `?file=`) |
| `GET`  | `/deployments/{id}/files/{path}.l4` | Raw file content (`?lines=start:end` for line range)           |

The `/files` endpoint supports three query parameters (combinable):

- `?identifier=name` — find definitions and references of an L4 identifier: one whole name, case-sensitive, backticks optional (text-based, works pre-compilation)
- `?search=patterns` — grep source files (works pre-compilation). Each space-separated pattern is a case-insensitive regular expression, and a line matches if any one does; spaces inside `()`, `[]`, `{}`, backticks or double quotes stay in one pattern, and double quotes make a phrase. `\s \d \w` work; a pattern that isn't a valid regular expression is matched as plain text. The MCP tool `search_text` takes the same query and says when nothing matched, or a pattern was taken as plain text.
- `?file=path.l4` — scope to a specific file

Export information (which functions a file exports) is available only after compilation. Pre-compilation responses include file content but empty export lists.

### Evaluation

```bash
curl -X POST http://localhost:8080/deployments/my-rules/functions/compute_qualifies/evaluation \
  -H "Content-Type: application/json" \
  -d '{"arguments":{"walks": true, "drinks": true, "eats": true}}'
```

#### Answers

The direct path and the wrapper path described below encode an answer the same way.
A `MAYBE` answer is `null` for `NOTHING` and the value itself for `JUST`.
A list is a JSON array, even when it has one element.
An enum answer is its name, without backticks; a constructor named `TRUE` or `FALSE`, in any case, comes back as `true` or `false`.
A record is an object keyed by its constructor's name, holding its fields: `{"Pair": {"left": 5, "right": 6}}`.
A constructor that carries data is written the same way, keyed by its name, `{"Card": {"card fee": 2}}`, and one that carries none is its name, `"Cash"`, in an answer and in an input alike.
A type whose only constructor is named like the type and carries data (``DECLARE `Deposit Refund` IS ONE OF `Deposit Refund` HAS amount IS A NUMBER``) is a record: it is answered as one, `{"Deposit Refund": {"amount": 40}}`, published as one, and read as its fields alone, `{"amount": 40}`.
The published schema says so: a type whose constructors all carry data is an object with one key per constructor; one with both kinds is a `oneOf` of a string `enum` of the names and that object, with no `type` of its own; one whose constructors carry nothing is a string `enum` of their names.
An input that sends the bare name of a constructor that carries data, or an object in another form, is refused with a `422` that names the input, at any depth and on every path, as an `EITHER` in another form is.
A record input that is not an object, at any depth, is refused the same way: ``Parameter 'p': a `Pair` is an object of its fields (left, right)``.
A field's name is spelled as declared, spaces included, and not hyphenated as a request's may be: `{"Pair": {"left": 5, "right side": 6}}`.
A `MAYBE (MAYBE x)` answer cannot tell `NOTHING` from `JUST NOTHING`: both are `null`.
An `EITHER` answer is `{"RIGHT": [v]}` or `{"LEFT": [v]}`, the value in an array of one, and the published schema describes it so, with both keys optional.
An `EITHER` input is read in the same form, `{"RIGHT": [5]}` or `{"LEFT": ["x"]}`, and in no other.
A bare `5`, an object with both keys or neither, or `{"RIGHT": 5}` without the array is refused with a `422` that names the input: `Parameter 'e': an EITHER is written {"LEFT": [value]} or {"RIGHT": [value]}`.
That holds at any depth (in a record's field, a list's element or a `MAYBE`), on both paths, in a batch case (its `@error`) and in an MCP tool call (`isError`).
A missing, `null` or `{}` `EITHER` input is missing, as any other is.

A function that reaches a `REFUSE` gives no answer: it declines to, with its author's reason.
The response is a `200`, as for an answer, with the body `{"tag": "Refused", "contents": {"kind": "refused", "reason": "not modelled"}}`: its `contents` is the refusal, where an answer's `contents` has a `result`. A refusal is how the rules answer that case, so it is not an error: a `422` is only an evaluation that stops with one.
The reason is as the rule wrote it.

The function's published `returnSchema` does not describe two of these shapes yet: it gives a record's fields at the top level, without the constructor's name, and a `MAYBE` as its inner type, without `null` (smucclaw/l4-ide#1010).

#### Missing inputs

An input left out of `arguments`, or sent as `null`, is missing.
Most requests are evaluated directly, and a missing input that is not a `MAYBE` is rejected before evaluation starts: `Parameter 'walks': missing required parameter`, or `ASSUME 'age': missing required parameter` for an input declared with `ASSUME`.
A synonym at the head of an input's type is read as the type it stands for.
An input declared through a synonym for `MAYBE` is a `MAYBE`, so it may be left out or sent as `null`: `DECLARE MaybeYear IS A MAYBE NUMBER`, or a synonym that takes a type, `DECLARE Optional OF a IS A MAYBE a` used as `Optional OF NUMBER`.
The function's published schema lists such an input as optional, as it does a plain `MAYBE NUMBER`: `GET /functions/{fn}`, `openapi.json` and MCP `tools/list` leave it out of `required`.

Some requests go through a generated wrapper instead: any request with a `{}` in the value of one of its inputs, or a `null` inside a record or list; and every batch case or MCP call with a `null` in it.
On that path a missing input that is neither a `BOOLEAN` nor a `MAYBE` is rejected with the direct path's message, and a missing `BOOLEAN` is not read as `FALSE` but stops evaluation only if the rule reads it (see below).
On both paths, an input declared through a synonym for a `MAYBE` is a `MAYBE`: it may be left out, or sent as `null` or `{}`.
An input declared through any other synonym takes the values of the type the synonym stands for: a record's fields, one of an enum's names, a list, or a date, a time or a date and time as a string. So does a synonym below the head of a type, as in `MAYBE Hue`.
One kind of synonym differs from the type written out when the input is left out; the limits below say how.

A `BOOLEAN` left out on the wrapper path, or sent as `null` in a batch case or an MCP call, is not read as `FALSE`.
The wrapper puts a placeholder in its place, an assumed term named after the input: `` `has criminal record (not supplied)` ``.
When the rule does not read the input, the request is answered as usual: `` `is resident` AND NOT `has criminal record` `` answers `false` when `is resident` is `false`.
When the rule reads the input, evaluation stops with a `422` that names the placeholder: ``I could not continue evaluating, because I needed to know the value of `has criminal record (not supplied)` but it is an assumed term.``
When the rule's answer is the input itself, the `422` says ``#EVAL produced ASSUME: `b (not supplied)` `` instead, naming the wrapper's own `#EVAL`.
A batch case stopped this way comes back with that message as its `@error`, and an MCP call with it as its text and `isError: true`.
Whether the rule reads the input depends on the order it evaluates its inputs in, so a missing input read first stops the request even when a later input would settle the answer.
For `a OR b`, a request with `a` left out and `b` true fails naming `` `a (not supplied)` ``, and one with `a` true and `b` left out answers `true`.
Sent without a `{}`, the first takes the direct path and is rejected before evaluation: `Parameter 'a': missing required parameter`.

Limits:

- On the wrapper path, an input declared through a synonym for a `BOOLEAN` that is left out, or sent as `null` in a batch case or an MCP call, is rejected with `Parameter 'b': missing required parameter`, where a `BOOLEAN` written out is given the placeholder described above, so the request is answered when the rule does not read it.
- On the wrapper path, a value supplied for an input declared with `ASSUME` is not used: a rule that reads the input stops on it, naming the input itself (`` `has criminal record` ``), whatever the request sends for it.
  This holds for a `NUMBER` as for a `BOOLEAN`; the direct path uses the value.
- A list answer of more than 200 elements comes back cut short and ending in two `null`s, with status 200, on the direct path, the wrapper path and in a batch alike.
  Each constructor around the list takes one element of that depth: a list inside the rule's own `JUST`, or in a record's field, is cut one element sooner, and a list in a record inside a record two sooner.
  So a `MAYBE` list of 200 elements comes back as 199 elements and two `null`s.

#### Values of the wrong form

Every input is checked before the request is evaluated, on both paths, and a value that does not have the form its type is sent in is rejected with status 422 and a message that names the input.
A `BOOLEAN` is `true` or `false`, a `NUMBER` a number, and a `STRING` a string: `Parameter 'b': a BOOLEAN is true or false`, `Parameter 'n': a NUMBER is a number, such as 5 or 2.5`, `Parameter 's': a STRING is a string, in quotes`.
A `DATE`, a `TIME` or a `DATETIME` is a string that reads as one: a value that is not a string is rejected with `Parameter 'd': a DATE is a string such as "2026-01-31"`, and a string that does not read with a message that quotes it, `Parameter 'end date': could not read "garbage" as a DATE, a string such as "2026-01-31"`.
Each is read as `JSONDECODE` reads one (see [JSON](../doc/reference/builtins/http-json.md)): a `DATE` such as `"2026-01-31"`, `"2026-1-5"` or `"31/01/2026"`; a `TIME` such as `"14:30"`, `"14:30:15.5"` or `"14:30:00Z"`; a `DATETIME` such as `"2026-01-31T14:30:00Z"`, `"2026-01-31T14:30:00+08:00"`, `"2026-01-31 14:30"` or `"2026-01-31 14:30:00 Asia/Singapore"`.
An answer can be sent back as it is: a `DATETIME` is answered as `"2026-01-31 14:30:00 UTC"`, which is read as that instant.
A `DATETIME` that names no zone by name is given `UTC` as its zone on the direct path and the document's timezone on the wrapper path: the instant is the same, and `DATETIME_TZ` and `DATETIME_TIME` of it differ in a document that declares another timezone.
A `LIST` is an array, a record an object of its fields, an enumeration the name of one of its constructors, and an `EITHER` `{"LEFT": [value]}` or `{"RIGHT": [value]}`.
These are checked inside a record, a list and a `MAYBE` too, and the message names the input that holds the value; a `null` inside a record or a list is passed to the generated wrapper, which reads it as `NOTHING` where the type is a `MAYBE`, and otherwise rejects it in its own words, without the input's name: `Expected JSON string for DATE field but got: null`.
Only the first input with a value of the wrong form is named.
A batch case rejected this way comes back in `cases` with the same message as its `@error`, and is counted in `summary.casesIgnored` (see [Batch Evaluation](#batch-evaluation)).

#### Trace Output

Include execution traces with `?trace=full` or the `X-L4-Trace: full` header. Add `?graphviz=true` to include DOT source in the response (requires `trace=full`).

```bash
curl -X POST 'http://localhost:8080/deployments/my-rules/functions/compute_qualifies/evaluation?trace=full&graphviz=true' \
  -H "Content-Type: application/json" \
  -d '{"arguments":{"walks": true, "drinks": true, "eats": true}}'
```

Each node of the response's `reasoning` tree has `exampleCode`, `explanation` and `children`.
`exampleCode` is the step as L4 source, and `explanation` is its result.
Wherever the answer prints rule source, a string literal in it is escaped the way the source spells it: a line break is `\n`, a tab `\t` and a carriage return `\r`.
So `"line\nnext"` in `exampleCode` stays on one line.
A string that is itself the result, such as the answer of an ordinary function, keeps its line breaks in `explanation`.

#### Contract rules

A function whose result is a `DEONTIC` is a contract, and jl4-service cannot run one yet.
Its `@export` is left out at deploy, as is any `@export` whose input or result has no JSON form (an `EVENT`, a function, a type variable, or a record or a constructor with a field of one of those), and the deployment names it in `refusedExports` (above) with the words `l4 check` uses: `` `the duty` cannot be deployed, because its result is a DEONTIC, a contract rule. ``
A bundle whose every `@export` is left out is refused.
The rule still evaluates where it is written, with its `#EVAL` and `#EVALTRACE`, and [the errors reference](../doc/reference/errors/README.md) says what to do instead.

### Batch Evaluation

Evaluate a function across many input cases in parallel:

```bash
curl -X POST http://localhost:8080/deployments/my-rules/functions/compute_qualifies/evaluation/batch \
  -H "Content-Type: application/json" \
  -d '{
    "outcomes": ["result"],
    "cases": [
      {"@id": 1, "walks": true, "eats": true, "drinks": true},
      {"@id": 2, "walks": false, "eats": true, "drinks": true},
      {"@id": 3, "walks": true, "eats": false, "drinks": false}
    ]
  }'
```

The response has one entry per case, in the order the cases were sent, each under its `@id`:

```json
{
  "cases": [
    { "@id": 1, "value": true },
    { "@id": 2, "value": false },
    { "@id": 3, "value": false }
  ],
  "summary": {
    "casesIgnored": 0,
    "casesProcessed": 3,
    "casesRead": 3,
    "processorCasesPerSec": 0,
    "processorDurationSec": 0,
    "processorQueuedSec": 0
  }
}
```

An answered case carries the function's result under `value`.
A case that refused carries `@refused`, the refusal as a single request's `200` carries it, `{"kind": "refused", "reason": "…"}`, has no `value`, and is counted in `casesProcessed`: a refusal is how the rules answer that case.
A case that failed carries `@error`, the message its evaluation stopped with, has no `value`, and is counted in `casesIgnored`; the other cases keep their answers, and the batch is still a `200`.
That message is not always the one the single-case endpoint gives for the same input, because a case with a `null` in it goes through the generated wrapper and a single request does not (see [Missing inputs](#missing-inputs)); a value of the wrong form is rejected in the same words by both (see [Values of the wrong form](#values-of-the-wrong-form)).
A case that runs past `--eval-timeout` or `--max-eval-memory-mb` is not returned this way: it fails the whole batch with `500`, and no case comes back.
Every case of a batch starts at once on one core, so each case's clock also counts the other cases' work, and a large batch of quick cases can fail this way: measured 2026-10-07 with `--eval-timeout 3`, 10 cases of a rule that answers a single request in about 0.12 s all answer, and 40 fail the batch.
Unstable returns such a case with `@error` and `@limit` and keeps the others (legalese/l4-ide#549, commits `0765fef5d` and `a09544dd6`); this version does not carry that.
Until legalese/l4-ide#571, a failed case was left out of `cases` and only counted.
The three `processor…` fields of `summary` are not measured, and are always `0`.

### Query Planning

Build interactive questionnaires by asking only the questions that still matter:

```bash
curl -X POST http://localhost:8080/deployments/my-rules/functions/compute_qualifies/query-plan \
  -H "Content-Type: application/json" \
  -d '{"arguments":{"walks": true}}'
```

Returns which inputs are still needed, ranked by impact on the outcome.

#### Choices

A `CONSIDER` on an input, in a rule that returns a boolean, is asked as one question with a case per `WHEN`.
With this rule:

```l4
DECLARE `Employment type` IS ONE OF
  `full-time employee`
  `part-time employee`
  contractor
  intern

@export
GIVEN `employment type` IS AN `Employment type`
      `is on the payroll` IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE `is an employee` IF
  CONSIDER `employment type`
    WHEN `full-time employee` THEN TRUE
    WHEN `part-time employee` THEN `is on the payroll`
    WHEN contractor THEN FALSE
```

each `WHEN` is a yes-or-no atom of its own, labelled with the input and the case as the rule writes them, `` `employment type` is `part-time employee` ``, and it is listed in `stillNeeded`, `ranked`, `inputs` and `asks` like any other atom.
A label that is a single name, such as `is on the payroll`, comes without its backticks.
`choices` groups them, with one entry for each `CONSIDER` whose answer still matters:

```json
"choices": [
  {
    "choiceId": 2,
    "label": "employment type",
    "lanes": [
      { "atomId": "f11ea663-ce07-5fa4-9eb4-a5bb7aec7a05", "index": 0, "label": "full-time employee", "unique": 1000000004 },
      { "atomId": "fc8425a4-3cc0-5151-b21a-fa3041f46ae0", "index": 1, "label": "part-time employee", "unique": 1000000007 },
      { "atomId": "a470f342-c04e-5f42-a654-f1b65ea40801", "index": 2, "label": "contractor", "unique": 1000000010 }
    ],
    "missing": ["intern"]
  }
]
```

- `label` names the input, and each lane's `label` names its case, both without backticks.
- To answer, send the chosen case's `atomId` as `true` in `arguments`, as in `{"arguments": {"fc8425a4-3cc0-5151-b21a-fa3041f46ae0": true}}`. The choice's other cases then count as `false`, and the choice leaves `choices`.
- The input's own value, such as `"employment type": "part-time employee"`, does not answer it: the plan reads only `true` and `false` arguments.
- `missing` lists the cases that no `WHEN` names. To choose one, send every lane's `atomId` as `false`.

The rule has no answer for a case that no `WHEN` names: evaluating it with `intern` stops with "reached a CONSIDER that has no branch for it".
The plan says so too. When the answers reach such a case, `determined` stays `null`, nothing more is asked, and `stopsAt` names the `CONSIDER`:

```json
"stopsAt": { "choiceId": 2, "label": "employment type", "missing": ["intern"] }
```

- `stopsAt` is `null` until the answers reach a case with no `WHEN`.
- A `CONSIDER` that evaluation never reaches does not stop it. `AND` and `OR` are read left to right, and stop at the first operand that settles them.
- This is also why the contractor's lane is asked about: a contractor's answer is `FALSE`, but an intern's evaluation stops.

#### The next question: `?route=true`

```bash
curl -X POST 'http://localhost:8080/deployments/my-rules/functions/is%20an%20employee/query-plan?route=true' \
  -H "Content-Type: application/json" \
  -d '{"arguments":{}}'
```

adds `route`, the question to ask next and how many questions are left:

```json
"route": { "next": { "kind": "choice", "choiceId": 2 }, "atMost": 2, "atLeast": 1, "exact": true }
```

- `next` is either `{"kind": "choice", "choiceId": …}`, an entry of `choices`, or `{"kind": "atom", "atom": {…}}`, one yes-or-no atom.
- `atMost` is the most questions, this one included, that settle the result whatever the answers, when each question asked is the one `route` names. `atLeast` is the fewest, on the answers that settle it soonest. A choice counts as one question.
- `exact` is `false` when the search gave up, because the result still depends on more than 40 atoms or the search went past 20000 steps. `next` is then the first ranked question, `atMost` counts every open question, and `atLeast` is `1`.
- A case with no `WHEN` settles the route too, because evaluation stops there.
- `route` is `null` unless the request asks for it, and once `determined` or `stopsAt` is set.

A rule that may refuse to answer is not planned, whatever inputs the request gives.
It is answered with `400` and a body that says why:

```json
{
  "error": "No query plan for covered: it may refuse to answer, with the reason \"insurance is not modelled\".",
  "kind": "declined",
  "reasons": ["insurance is not modelled"],
  "rule": "covered"
}
```

`error` is one sentence that names the rule and every reason it may refuse with, `rule` names the rule, and `reasons` lists those reasons.
A rule may refuse when a `REFUSE` is written in it, or in a definition it uses directly or through others, in its own file or in a file it imports, whether or not any input reaches that `REFUSE`.
This answer comes before any of the ones below, so a rule that may refuse and does not return a boolean gets it too.

Any other rule that cannot be planned is answered with `400` and `{"error": "…"}` alone.
A rule that does not return a boolean gets "Can only visualize, as a ladder diagram, a DECIDE that returns a boolean."
A rule written as `DECIDE` clauses that comes to more than 20000 parts when written out as the `CONSIDER` it stands for gets "These clauses are too long to draw: …".
A rule written as `DECIDE` clauses whose simplified ladder is more than 300 boxes gets "These clauses would draw a ladder of more than 300 boxes, too many to show. …".
A rule whose first clause names each input as its `GIVEN` does, or is `` `_` ``, is not read through, and is planned however long it is.
A first clause that gives an input a new name is read through, and is limited like any other.

An atom's `label` is rule source too, so a string literal in it is escaped in the same way, and the atom's `atomId` is computed from the label.

### MCP (Model Context Protocol)

The service exposes an [MCP](https://modelcontextprotocol.io/) JSON-RPC 2.0 endpoint that AI agents and LLM tool-use clients can call directly. MCP provides structured tool discovery and invocation without requiring browser integration.

| Method | Endpoint                    | Description                                                   |
| ------ | --------------------------- | ------------------------------------------------------------- |
| `GET`  | `/.well-known/mcp`          | MCP discovery endpoint (server info, capabilities, endpoints) |
| `GET`  | `/.well-known/mcp/manifest` | MCP manifest (legacy/alternative discovery)                   |
| `POST` | `/.mcp`                     | Org-wide MCP JSON-RPC endpoint (all deployments)              |
| `POST` | `/{id}/.mcp`                | Deployment-scoped MCP endpoint (short route)                  |
| `POST` | `/deployments/{id}/.mcp`    | Deployment-scoped MCP endpoint (canonical route)              |

The org-wide endpoint (`/.mcp`) exposes tools from all deployments. The scoped endpoints (`/{id}/.mcp`) restrict tool visibility to a single deployment. On a scoped endpoint the file tools (`list_files`, `read_file`, `search_identifier`, `search_text`) also reach only that deployment: a `deployment` argument naming another one finds nothing.

#### Field Name Sanitization

L4 uses backtick identifiers with spaces (e.g., `` `function or purpose` ``), but JSON schema property names and URL path segments work better with hyphens. The service automatically sanitizes field names:

- **MCP and WebMCP schemas**: spaces and special characters are replaced with hyphens (e.g., `function or purpose` → `function-or-purpose`)
- **Accented letters** become plain ones, because AI providers accept only `a-z A-Z 0-9 _ -`: `Gebühr für eine Änderung` → `Gebuhr-fur-eine-Anderung`
- **Letters with no plain form** (Hebrew, Chinese) are left out, and the name ends in a code made from the whole name: `האם השוכר זכאי` → `rule-df890d`, or `input-…` for a field. The field's description then starts with its L4 name
- **Two rules of one deployment with the same sanitized name** each get such a code, as MCP and WebMCP tools and in URLs: `section 33D(1)` and `section 33D-1` are `section-33D-1-78b80a` and `section-33D-1-6a7560`
- **OpenAPI** (`/openapi.json`): uses sanitized names in URL paths; parameter schemas preserve original L4 names
- **Incoming arguments** (MCP tool calls, REST API evaluation, batch): both hyphenated and original spaced names are accepted and mapped back to the L4 originals
- **Function names in URLs**: both hyphenated (`/functions/check-person/evaluation`) and URL-encoded (`/functions/check%20person/evaluation`) forms are accepted. A form that fits two rules of the deployment (`section-33D-1`) is a 404 that names both

**Collision detection:** If two L4 field names would sanitize to the same hyphenated form (e.g., `` `foo bar` `` and `` `foo-bar` ``), compilation fails with a clear error message explaining the collision.

#### MCP Discovery

```bash
# Fetch the MCP discovery document (primary endpoint)
curl http://localhost:8080/.well-known/mcp
# {"name":"L4 Rules Engine","version":"1.0.0","protocol_version":"2025-03-26","capabilities":{"tools":{}},...}

# Fetch the MCP manifest (legacy/alternative)
curl http://localhost:8080/.well-known/mcp/manifest
# {"version":"2025-03-26","capabilities":{"tools":true},"endpoints":{"mcp":"/.mcp"}}
```

#### MCP JSON-RPC

Send standard JSON-RPC 2.0 requests to the `/.mcp` endpoint. The service supports `tools/list` (discover available tools) and `tools/call` (invoke a tool):

```bash
# List available tools
curl -X POST http://localhost:8080/.mcp \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'

# Call a tool
curl -X POST http://localhost:8080/.mcp \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"my-rules/compute_qualifies","arguments":{"walks":true,"eats":true,"drinks":true}}}'

# Scoped to a single deployment
curl -X POST http://localhost:8080/my-rules/.mcp \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

A tool call whose function refuses answers without `isError`, as an answer does, and its text is the refusal, the body the evaluation endpoint answers it with: `{"tag":"Refused","contents":{"kind":"refused","reason":"not modelled"}}`. A client tells it from an answer by that `tag` or by the `kind`, and relays it rather than treating the tool as broken.
The reason is as the rule wrote it, with no input name rewritten.
A client that asks for a task while the deployment is still compiling gets that text as the task's result.

#### MCP Schema Design

MCP tool schemas are optimized to minimize tokens in AI context windows:

- Parameters are listed directly at the top level of the tool's `inputSchema` (no wrapper). The AI calls the tool with `{"product": {...}}`.

This differs from the REST API which always uses `{"arguments": {...}}` for consistency.

### WebMCP (Browser AI Agent Integration)

Deployments are automatically [WebMCP](https://webmachinelearning.github.io/webmcp/)-compatible. Browser AI agents can discover and call deployed L4 rules as structured tools via a JavaScript snippet.

| Method | Endpoint                         | Description                                           |
| ------ | -------------------------------- | ----------------------------------------------------- |
| `GET`  | `/` (browser)                    | Deployment explorer — lists all deployments/functions |
| `GET`  | `/deployments?functions=full`    | All deployments with full function schemas            |
| `GET`  | `/deployments?scope=deploy-id`   | Filtered by deployment                                |
| `GET`  | `/openapi.json`                  | Org-wide OpenAPI 3.0 spec                             |
| `GET`  | `/deployments/{id}/openapi.json` | Per-deployment OpenAPI 3.0 spec                       |
| `GET`  | `/.webmcp/embed.js`              | Org-wide JS that registers WebMCP tools               |
| `GET`  | `/.well-known/webmcp`            | Discovery manifest listing all deployments            |

The `/deployments` endpoint serves cached metadata even for pending (lazy-loaded) deployments, so it works immediately after a restart without triggering compilation.

Query parameters for `GET /deployments` (and `GET /deployments/{id}`; `scope` is list-only):

- `?functions=simple` — name, description, returnType per function (default)
- `?functions=full` — include full parameter schemas in function details
- `?functions=none` — omit functions from metadata
- `?scope=id1,id2` — filter to specific deployments

The script registers tools based on the `data-tools` attribute. By default (`auto`), it registers per-rule tools if ≤ 10 rules, otherwise discovery tools (`search_rules`, `get_rule_schema`, `evaluate_rule`). File browsing tools (`list_files`, `read_file`, `search_identifier`, `search_text`) must be opted into explicitly via `file-tools` or `all`. Use comma-separated values to combine categories (e.g., `data-tools="rules,file-tools"`).

#### Visibility Headers

A reverse proxy can set these headers to control what jl4-service includes in responses. All default to `true` when absent (local dev, direct access).

| Header                | Controls                                                               | Permission    |
| --------------------- | ---------------------------------------------------------------------- | ------------- |
| `X-Include-Functions` | Functions in deployment metadata, function listing tools in MCP/WebMCP | `l4:rules`    |
| `X-Include-Files`     | Files in deployment metadata, file browsing tools in MCP/WebMCP        | `l4:read`     |
| `X-Include-Evaluate`  | Evaluation/batch/query-plan paths in OpenAPI, evaluation tools in MCP  | `l4:evaluate` |

#### Origin-Trial Token

While WebMCP is a Chrome origin trial, Chrome offers the API to a page only if the page carries a trial token or the user has turned the feature on. A reverse proxy can pass a token in the `X-Origin-Trial-Token` request header on `GET /.webmcp/embed.js`; the script then adds it to the embedding page as an `origin-trial` meta tag.

- Without the header, or with a value that is not base64, the script adds no token.
- Register the token for the origin that serves the script, with third-party matching enabled.

> **Note:** The legacy path `/webmcp.js` is redirected to `/.webmcp/embed.js` with a 301. Update existing embeds when convenient.

#### Embedding on Third-Party Websites

```html
<!-- All deployments, all functions -->
<script src="https://your-host/.webmcp/embed.js"></script>

<!-- Scoped to specific deployments -->
<script
  src="https://your-host/.webmcp/embed.js"
  data-scope="sell-scenario,safe-valuation"
></script>

<!-- With API key for cross-origin auth -->
<script
  src="https://your-host/.webmcp/embed.js"
  data-api-key="sk_live_xxx"
></script>
```

Put the tag in the page's `<head>`, without `async` or `defer`. The script registers its tools only after it has fetched the deployments, so it asks browser agents to wait for them with `document.modelContext.waitForToolsUntil()` (Chrome 160 and later). Browsers honour that request only if the page makes it early in page load.

**Configuration attributes:**

- `data-scope` — Filter by deployment and/or function: `deploy-id` (one deployment), `id1,id2` (multiple), `id/function-name` (specific function), `*/function-name` (function across all deployments). Default: all.
- `data-tools` — Comma-separated list of tool categories: `rules` (one tool per rule), `rule-tools` (search/schema/evaluate), `file-tools` (list/read/search files), `auto` (default: `rules` if ≤10, otherwise `rule-tools`), `all` (everything). Example: `rules,file-tools`.
- `data-api-key` — API key for cloud-hosted deployments on [Legalese Cloud](https://legalese.cloud). Not needed for self-hosted instances.

## CLI Options

All options can also be set via environment variables. CLI arguments take precedence over environment variables.

| Option                      | Env Var                       | Description                                                                                                                                                                              | Default          |
| --------------------------- | ----------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `--port`, `-p`              | `JL4_PORT`                    | HTTP port                                                                                                                                                                                | `8080`           |
| `--store-path`              | `JL4_STORE_PATH`              | Directory for persisting deployment bundles                                                                                                                                              | `/tmp/jl4-store` |
| `--server-name`, `-s`       | `JL4_SERVER_NAME`             | Server URL for OpenAPI metadata                                                                                                                                                          | -                |
| `--lazy-load`               | `JL4_LAZY_LOAD`               | Register deployments as pending on startup; compile on first evaluation/function access (optimistic 2s timeout, returns 202 if still compiling). File browsing always works immediately. | `false`          |
| `--debug`                   | `JL4_DEBUG`                   | Enable debug mode (verbose errors, debug-level logs)                                                                                                                                     | `false`          |
| `--max-zip-size`            | `JL4_MAX_ZIP_SIZE`            | Maximum zip upload size in bytes                                                                                                                                                         | `2097152` (2 MB) |
| `--max-file-count`          | `JL4_MAX_FILE_COUNT`          | Maximum number of files per zip upload                                                                                                                                                   | `5096`           |
| `--max-deployments`         | `JL4_MAX_DEPLOYMENTS`         | Maximum number of concurrent deployments                                                                                                                                                 | `1024`           |
| `--max-concurrent-requests` | `JL4_MAX_CONCURRENT_REQUESTS` | Maximum concurrent requests (503 when exceeded)                                                                                                                                          | `20`             |
| `--max-eval-memory-mb`      | `JL4_MAX_EVAL_MEMORY_MB`      | Per-evaluation allocation limit in MB                                                                                                                                                    | `256`            |
| `--eval-timeout`            | `JL4_EVAL_TIMEOUT`            | Evaluation timeout in seconds                                                                                                                                                            | `60`             |
| `--compile-timeout`         | `JL4_COMPILE_TIMEOUT`         | Compilation timeout in seconds                                                                                                                                                           | `60`             |

Boolean env vars accept `1`, `true`, or `yes` (case-insensitive).

## Logging

All output is structured JSON (one object per line) to stdout, suitable for log aggregators:

```json
{"time":"2026-02-21 19:25:34 UTC","level":"info","msg":"Starting jl4-service","port":8080,"debug":true,...}
{"time":"2026-02-21 19:25:35 UTC","level":"info","msg":"http_request","method":"GET","path":"/health","status":200,"duration_ms":0.42}
```

Log levels: `debug`, `info`, `warn`, `error`. Debug-level messages are suppressed unless `--debug` is set.

## Error Sanitization

By default, error responses return generic messages (e.g., `"Deployment compilation failed"`, `"Evaluation resource limit exceeded"`). When `--debug` is enabled, full error details are included in API responses and logs.

## Resource Limits

The service enforces several resource limits to protect against abuse:

- **Concurrency**: Returns `503 Service at capacity` when `--max-concurrent-requests` is exceeded. The `/health` endpoint is exempt.
- **Evaluation memory**: Each evaluation is limited to `--max-eval-memory-mb` of GHC heap allocations via `setAllocationCounter`. Returns `500` on limit exceeded.
- **Evaluation timeout**: Each evaluation is limited to `--eval-timeout` seconds. Returns `500` on timeout.
- **Compilation timeout**: Bundle compilation is limited to `--compile-timeout` seconds, whether it is a deploy or a deployment being loaded from the store at startup. The limit is on wall-clock time.
- **Compilation memory**: `--max-compile-memory-mb` sets a GHC allocation counter on the thread that compiles. Measured with 8 MB and with 2048 MB, at deploy (a large example file) and at restart (a store of 110 deployments), it stopped no compile: every deployment still compiled. Do not rely on it to stop a large compile.
- **Zip size**: Upload rejected with `400` if larger than `--max-zip-size`.
- **File count**: Upload rejected with `400` if zip contains more than `--max-file-count` entries.
- **Deployment count**: New deployment rejected with `400` if `--max-deployments` is reached.

## Persistence

Deployments are stored on disk at `{store-path}/{deployment-id}/`:

```
{store-path}/
  my-rules/
    sources/
      main.l4
      helper.l4
    metadata.json
    metadata-cache.json
  other-deploy/
    sources/
      rules.l4
    metadata.json
    metadata-cache.json
```

`metadata-cache.json` is a cache, written after a successful compile; the sources and `metadata.json` are what a deployment is.

A deploy writes into a temporary directory of its own, `{id}.{random UUID}.tmp`, and then renames it into place. A name that ends in `.tmp` is never a deployment. On startup the service removes a `.tmp` directory left by an interrupted deploy, but only once it was last modified more than twice `--compile-timeout` plus five minutes ago, and at least ten minutes ago. So several jl4-service processes can share one store directory without one removing a deploy that another is still writing.

On startup, the service scans the store directory and compiles every deployment from its stored sources, the way a deploy compiles them and under the same limits (see Resource Limits), as many at once as it has capabilities, which on this build is one: it runs GHC's non-threaded runtime. A timeout counts wall-clock time, and a compile starts only when one of those places is free, so a deployment is not failed for waiting its turn. The service opens its port only after every deployment has loaded, so a store of k deployments that each time out delays the port by about k times `--compile-timeout`. A deployment that does not finish in `--compile-timeout` stays `failed` until it is redeployed or the service restarts (a PUT to a failed deployment is not checked for compatibility, as before). Nothing is kept from the compile that made the deployment, so a restart serves what a deploy of those sources would serve, with one exception: an `IMPORT` below a `§` heading. A new deploy is refused for one (`import/under-heading`), but a deployment stored by an earlier build that holds one is compiled as it is, without that error, and the log has a warning for each such `IMPORT` that names the deployment, the file, the line and the module. The `IMPORT` is not read either way, so the deployment answers as it did. A deployment whose stored sources no longer parse or type-check for any other reason (a file was edited on disk, or the service's checks changed) is `failed`, with the errors a deploy of them would be rejected with; the log has a warning that names the file and prints the errors, and the other deployments load as usual. A `bundle.cbor` that an earlier version of the service left beside the sources is not read and not touched; it is safe to delete. With `--lazy-load`, deployments are registered as pending and compiled on first evaluation or function access (with a 2-second optimistic timeout). A `PUT` or `POST` to a pending deployment compiles it first, from its stored sources, so the compatibility gate and the version bump compare the new bundle with what this build compiles the old one to, as an eager start does, and not with the metadata an earlier build cached; if the old sources no longer compile, the deployment is failed, as an eager start would leave it, and the gate skips it. File browsing (`list_files`, `read_file`, `search_identifier`, `search_text`) reads directly from disk and works immediately regardless of compilation state.

## Testing

```bash
# Run jl4-service tests
cabal test jl4-service-test

# Run with pattern filter
cabal test jl4-service-test --test-options='--match "BundleStore"'
```

Test coverage:

- **ApiSpec** -- FnLiteral JSON parsing, query parameter coercion
- **BooleanDecisionQuerySpec** -- Boolean formula support/restriction
- **BundleStoreSpec** -- Filesystem persistence round-trips
- **CodeGenSpec** -- Input field name collision avoidance
- **DecisionQueryCacheKeySpec** -- Cache key determinism
- **IntegrationSpec** -- Full deployment lifecycle, evaluation, batch, control plane HTTP, field name remapping, answers after a restart
- **SanitizationSpec** -- Property name sanitization, reverse mapping, collision detection
- **SchemaSpec** -- QuickCheck property tests for API type serialization

## Architecture

```
jl4-service/
  app/Main.hs              -- Entry point
  src/
    Application.hs          -- WAI app wiring, startup, middleware (CORS, concurrency, logging)
    Logging.hs              -- Structured JSON logger
    Options.hs              -- CLI argument parsing with env var defaults
    Types.hs                -- Core domain types (DeploymentId, AppEnv, health, batch types)
    BundleStore.hs          -- Filesystem persistence (save/load/list/delete)
    Compiler.hs             -- Bundle compilation (typecheck + export discovery)
    Compatibility.hs        -- Recursive backwards-compatibility diff (PUT gate)
    ControlPlane.hs         -- POST/GET/PUT/DELETE /deployments + async deploy/update jobs
    DataPlane.hs            -- /deployments/{id}/functions/... evaluation handlers + short routes
    DeploymentLoader.hs     -- Shared compilation logic (eager startup, lazy compile-on-access)
    ExplorerPage.hs         -- Landing page HTML (deployment explorer, API docs)
    McpServer.hs            -- MCP JSON-RPC 2.0 handler (tools/list, tools/call)
    Schema.hs               -- OpenAPI spec generation
    Shared.hs               -- Shared utilities (scope matching, metadata, sanitization, JSON errors)
    WebMCPPage.hs           -- Org-wide WebMCP JavaScript (tool registration, sanitization)
    Backend/
      Api.hs                -- FnLiteral, ResponseWithReason, RunFunction
      Jl4.hs                -- L4 typechecking and evaluation via Shake rules
      FunctionSchema.hs     -- Parameter schema extraction from L4 types
      DecisionQueryPlan.hs  -- Query planning for interactive elicitation
      CodeGen.hs            -- Evaluation wrapper code generation
      BooleanDecisionQuery.hs  -- Boolean formula analysis (BDD-based)
      MaybeLift.hs          -- Deep Maybe lifting for partial inputs
      DirectiveFilter.hs    -- Directive-based function filtering
  test/
    Spec.hs                 -- hspec-discover entry point
    TestData.hs             -- Shared L4 source fixtures
    ...Spec.hs              -- Test modules
```
