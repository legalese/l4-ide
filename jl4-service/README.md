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
| `PUT`    | `/deployments/{id}`               | Update an existing deployment, behind the compatibility gate (`?applyToKeptContracts=true`, below)    |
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

Every job response also carries a `notices` array, `[]` when there is nothing to report.
It is `[]` for every upload now.
Its one kind of notice, `default-changed`, reported a published default that an upload changed, and no input has a default any more.

`POST` is **ungated** (create/overwrite — it does not run the compatibility check). `PUT` enforces the **backwards-compatibility gate**: the new bundle's exported-function interface (every parameter name/type/required-ness and the return type, recursively) must stay compatible with what is currently deployed. Adding a new optional parameter or a new function is fine; renames, type changes, removed/newly-required parameters, narrowed input enums (and the mirror cases on the return value) are rejected. For a `oneOf`, a form (the names, or the tagged object) that is removed is rejected; one that is added is fine on an input and rejected on the return value, as a new enum value there is; a form on both sides is compared by these same rules. The keys of the tagged object are constructors, of which a value holds one, so they are compared as an enum's values are, not as a record's fields: a constructor that carries data added to the return value is rejected ("may now return new values"), one removed from an input is rejected ("no longer accepts"), and the fields of a constructor on both sides are compared as a record's are. A type whose only constructor is named like it is a record, its fields alone; given a second constructor, its form changes to the tagged object, and that is rejected in either direction with "form changed from an object of its fields (amount) to an object keyed by its constructor (Appealed, Outcome)". Terminal jobs are retained for 10 minutes, then pruned.

While the [instance ledger](#instance-ledger) holds instances of a deployment, `DELETE` and an overwriting `POST` are refused with `409`, naming the instances, and with `503` when the ledger's store cannot say whether it holds any.
A `POST` of the same bytes is no overwrite and is still answered `ready`.

**A `PUT` is refused while the ledger holds an instance, a finished one included, and any `.l4` file differs from what is deployed**, because every instance is read under the live rules, its past too.
The ordinary way is to deploy the new rules under another id; the instances then go on under the old one.
The answer is `409` at once, without a job (`503` when the ledger's store cannot say which instances it holds); nothing is saved.
Files are compared as text: a comment is enough, and the service does not work out which instances would come to another answer.
`error` says it for a person, and `keptContracts` has `held`, `instances` (the first 100), `files` with the first lines that differ, and `notKnown` for what could not be read.
`applyToKeptContracts=true`, as a query parameter or a field of the upload, applies the update all the same; the job's `keptContracts` and the log then name the instances.
Insisting does not pass the compatibility gate.
The job asks again before it saves, so an instance that was made while the update compiled makes the job `rejected`, with the same fields.
A library that comes with a new version of this service is not compared.
[New rules for a deployment with contracts](../doc/reference/regulative/ledger.md#new-rules-for-a-deployment-with-contracts) has an example, and every way in which the rules of a deployment can change.

**An annotation line the compiler ignores is a compile failure here.** `l4 check` and the editor lex an `@name` that is none of the annotations L4 knows as a comment and warn about it, so that a file written for a newer L4 still opens. A deployment is what this service publishes, and a misspelt `@export` is a rule that silently is not, so a deploy (`POST` or `PUT`) of a bundle that holds one is `rejected`, with the file, the line and the column, and the warning's own text, which names the annotation and suggests the known one. The same goes for a known annotation without the form it needs, such as a bare `@lang`. A service older than the file it is given therefore refuses an annotation it cannot honour, and names it. This is what the service always did with such a line, as a lexer error, now with a better message; nothing already stored can hold one, so a restart refuses nothing it accepted before. Each ignored line is also logged at warn level (`Ignored annotation`, with the deployment and the file).

A name that merely begins with a known annotation's is not an ignored line: `@exports` is `@export` followed by the text `s`, and `@descr` is `@desc` followed by `r`, as they always were. The service accepts them, as it did, and does not warn about them; an `@exports` does not publish a function (a bundle whose only `@export` is spelt that way is `applied` with `functions: []`). `l4 check` does not warn about them either.

The API shows a failed deployment's reason only when the service runs with `--debug`, and says `Compilation failed` otherwise (an existing choice, not changed here); the reason is always in the server log.

**The gate compares the incoming bundle with the interface this build compiles the live version to.**
By default every deployment is compiled when the service starts.
Under `--lazy-load` (off by default; it registers each deployment as pending when the service starts and compiles it on its first evaluation or function access, as [CLI Options](#cli-options) says) a `PUT` or `POST` to a deployment that has not been loaded since the start compiles it first, from its stored sources, so the gate and the version bump compare the new bundle with what this build compiles the old one to, and not with the schema an earlier build cached ([Persistence](#persistence)).
So an upgrade of the service that changes how a function's schema is published does not by itself make a `PUT` of an unchanged bundle breaking.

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
When each one is refused as a contract rule, its result a `DEONTIC` itself, the message adds that the [instance ledger](#instance-ledger) runs the contract once the `@export` is removed (card CLEDGER, option A, 2026-12-05).
It does not when any refusal has another reason (an input that cannot be sent, or a contract held in another type, such as a record with a `DEONTIC` field), or when the ledger would refuse the deployment's instances, as it does a deployment with two `.l4` files that no other imports.
The rule is about the whole deployment, not each file: a file all of whose exports are refused deploys, with nothing served from it, when another file in the deployment has an export that is served.
A parse or type error in any file still rejects the whole deployment.
A restart compiles the stored sources the same way, so a deployment stored before an export was refused comes back with its other exports, and says which one it left out.
Under `--lazy-load`, MCP's tool list is read from the metadata cache that the service which last compiled the deployment wrote, so a cache written before the export check can list as a tool an export this build refuses, until the deployment is compiled.
A call to it compiles the deployment, and then gets the error for a function that is not there with the reason: ``Function not found: `who acted` cannot be deployed, because ...``.

`l4 check` warns about a refused export, so `l4 deploy` uploads the file and prints what the service left out.
A service built before this behaviour answers it as it would any client: one with the export check rejects the whole file, and one older than the export check publishes the export unchecked.

**Optimistic compilation:** Evaluation and function listing on pending deployments trigger compilation with a 2-second optimistic timeout. If compilation finishes within 2 seconds, the result is returned inline (200). If not, the response is HTTP 202 with `{"status":"compiling","retryAfterMs":2000}` and a `Retry-After: 2` header — the client should retry after the delay. File browsing endpoints never require compilation.

**Validation rules:**

- Deployment IDs: max 128 characters, `[a-zA-Z0-9_-]` only, must not start with a dot, no `..` sequences, and not one of the reserved words `health` / `deployments` / `openapi.json`
- Zip uploads: max 2 MB (configurable), max 5096 files (configurable), no path traversal
- If the `id` field is omitted, a UUID is generated automatically
- Duplicate detection: if the uploaded sources match the deployment already registered under the requested id (by content hash), that deployment is returned, as `ready` with no `updateId`, instead of recompiling
- **An upload without an `id` always compiles and takes a deployment slot.** It is given a new id, so it never matches an existing deployment, however identical its sources. A client that redeploys in a loop without an `id` therefore gains one deployment per upload, until the service reaches `--max-deployments` (default 1024) and rejects every new one with `400` `Maximum deployment limit reached`. To replace a deployment rather than add one, send the same `id` each time, or `PUT /deployments/{id}`. Until legalese/l4-ide#162 (2026-07-28), an upload whose sources matched any ready deployment got that deployment back, whatever id it asked for, and nothing was created

### Data Plane

Evaluate functions within a deployment. All routes are available in both short form (`/{id}/{fn}/...`) and long form (`/deployments/{id}/functions/{fn}/...`).

| Method | Endpoint                                               | Short Route                      |
| ------ | ------------------------------------------------------ | -------------------------------- |
| `GET`  | `/deployments/{id}/functions`                          | `/{id}/functions`                |
| `GET`  | `/deployments/{id}/functions/{fn}`                     | `/{id}/{fn}`                     |
| `POST` | `/deployments/{id}/functions/{fn}/evaluation`          | `/{id}/{fn}/evaluation`          |
| `POST` | `/deployments/{id}/functions/{fn}/evaluation/batch`    | `/{id}/{fn}/evaluation/batch`    |
| `POST` | `/deployments/{id}/functions/{fn}/query-plan`          | `/{id}/{fn}/query-plan`          |
| `GET`  | `/deployments/{id}/functions/{fn}/ladder`              | `/{id}/{fn}/ladder`              |
| `GET`  | `/deployments/{id}/functions/{fn}/state-graphs`        | `/{id}/{fn}/state-graphs`        |
| `GET`  | `/deployments/{id}/functions/{fn}/state-graphs/{name}` | `/{id}/{fn}/state-graphs/{name}` |
| `GET`  | `/deployments/{id}/openapi.json`                       | `/{id}/openapi.json`             |
| `GET`  | `/deployments/{id}/files`                              | `/{id}/files`                    |
| `GET`  | `/deployments/{id}/files/{path}.l4`                    | `/{id}/{path}.l4`                |

Function names with spaces can use hyphens or URL-encoding in the path (e.g., `check-person` or `check%20person` for `check person`).

### Instance Ledger

A deployment whose contract is a regulative rule can run instances of it: an instance is the event history of one `#TRACE` of the contract, kept in the instance ledger's store, and acts are proposed to it one at a time (`specs/proposals/OPERATIONAL-LOWERING-SPEC.md`).
The contract needs no `@export`: the `contract` a create request names is L4 source, which the ledger runs.
An `@export` of a contract rule is refused ([An `@export` that cannot be sent](#an-export-that-cannot-be-sent)), so a deployment whose only `@export` is the contract is rejected; without the `@export` it is accepted, and the ledger runs the contract, if the deployment has one `.l4` file that no other imports (below).
Long routes only.

| Method | Endpoint                                          | Body                                                                                             | Answer                                                                         |
| ------ | ------------------------------------------------- | ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------ |
| `POST` | `/deployments/{id}/instances`                     | `instance`, `contract`                                                                           | `201` and row 1; `409` if the instance exists; `422` refused                   |
| `POST` | `/deployments/{id}/instances/{instance}/events`   | `party`, `action`, `idempotencyKey`; optionally `decidedAgainst`, `strict`, `cells`, `claimedAt` | `200` and the row; `409` for a strict proposal whose cell moved; `422` refused |
| `GET`  | `/deployments/{id}/instances/{instance}/position` |                                                                                                  | `200`: the head, the enabled set in the words of `l4 lts`, the next deadline   |

The position reads a deadline as `l4 lts` did before smucclaw/l4-ide#1107.
One written as a name or as arithmetic (`` WITHIN `ten days` ``), which `l4 lts` now works out, is not counted in `nextDeadline` (which is `null` when it is the only deadline) until its obligation has seen an event, and so `deadlinePassed` does not reflect it: it stays `false` when this is the only deadline, however late the clock stands, because the reply says a deadline has passed only of a `nextDeadline` it has.
The obligation is listed under `deadlineNotKnown`, and the ledger does not tick past it.
The `what-may-I-do-now` tool says the same, since it gives the position's own reply (measured 2026-11-29, over HTTP and over MCP, by `test/LedgerMcpSpec.hs`).
After an event the contract holds the deadline as a number and the position dates it, so a `` WITHIN `ten days` `` armed by a `HENCE` is not known just after the event that arms it and is dated after one more (measured by review on 2026-11-25 on a running service, on a fresh instance and on the `HENCE` case, and the `HENCE` case again with `l4 lts` of `unstable`, which reads deadlines as the position does).
Meng ruled on 2026-11-29 (card S4, Explore Deadline Rulings) that it stays so for now, and that reading it as `l4 lts` does is the target, to land, or be ruled out, before the instance ledger first reaches `main`.
The position also lists an act that reads a section `GIVEN` of the deployed file itself as not tried, a `WITH` supplying the `GIVEN` or not (card S1, Explore Deadline Rulings, condition 4, ruled by Meng 2026-11-29).
Where an act reads a section `GIVEN` of an imported file, and that file supplies the `GIVEN` with a `WITH`, the position's answer was measured while a `GIVEN` could have a default, and was silently wrong: it passed the awaited act over and listed nothing as not tried, where `l4 lts` listed the act as not tried (`jl4-core/test/LtsListSpec.hs`, case 9c, measured through the code the service calls, not on a running service).
Whether the answer is still wrong now that no `GIVEN` has a default has not been measured (2026-12-27).
[The ledger page](../doc/reference/regulative/ledger.md) says the same.
Every reply is JSON and says whether it `applied` anything.
`404` is an instance the ledger does not hold: an append or a read never creates one.
`503` applied nothing: the evaluator could not decide, a limit stopped the request, every one of the ledger's slots was taken, or the store could not be opened.
A retry with the same `idempotencyKey` is always safe; if the row was written before the reply was lost, the retry reads it back.
The contract's source is the one `.l4` file of the deployment that no other `.l4` file imports, and a deployment with two such files is refused with `422`.
A contract that has a period in days, weeks, months or years in one of its limits of time, or in one of a rule that it uses, is refused with `422` when the instance is made, because such a period is counted from a day and the ledger clock is a number; the reply names the rule and the line (legalese/l4-ide#1639).
A contract with a limit that names a day (`BEFORE`, `AFTER`, `WITHIN n OF`, `AFTER n OF` or `EXPIRES ON` a date) is refused in the same way, because on that clock a duty due before a day in 2090 was in breach at its first event, and a ban until that day was over at once.
A contract that reads `TODAY`, `NOW`, `CURRENTTIME` or `` `RULES EFFECTIVE DATE` ``, itself or in a rule that it uses, is refused in the same way, because what has already happened would change with the day on which it is read (legalese/l4-ide#1707).
The ledger clock is whole seconds since the Unix epoch, and what one unit of a contract's time is against wall time is not decided, so a contract written against another unit or epoch runs with every deadline shifted, and nothing says so.
Each request runs under `--eval-timeout` and the ledger's own allocation limit, `--ledger-max-eval-memory-mb`.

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
On the direct path the service evaluates the rule directly; on the wrapper path it writes a short piece of L4 source around the request's values, the generated wrapper, and runs that.
Which path a request takes depends on what it contains: [Missing and uncertain inputs](#missing-and-uncertain-inputs) lists the requests that take the wrapper path.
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
A function that reaches a `REFUSE` gives no result: it declines to answer, with its author's reason.
The response is a `200`, as for an answer, with the body `{"tag":"Refused","contents":{"tag":"EvaluatorRefused","contents":"not modelled","presumed":[]},"report":"default"}`: its `tag` is `Refused`, and its `contents` is the refusal, where an answer's `contents` has a `result`.
A refusal is how the rules answer that case, so it is not an error: a `422` is only an evaluation that stops with an error.
The reason is as the rule wrote it.
An `EITHER` answer is `{"RIGHT": [v]}` or `{"LEFT": [v]}`, the value in an array of one, and the published schema describes it so, with both keys optional.
An `EITHER` input is read in the same form, `{"RIGHT": [5]}` or `{"LEFT": ["x"]}`, and in no other.
A bare `5`, an object with both keys or neither, or `{"RIGHT": 5}` without the array is refused with a `422` that names the input: `Parameter 'e': an EITHER is written {"LEFT": [value]} or {"RIGHT": [value]}`.
That holds at any depth (in a record's field, a list's element or a `MAYBE`), on both paths, in a batch case (its `@error`) and in an MCP tool call (`isError`).
A missing, `null` or `{}` `EITHER` input is missing, as any other is.
A `DATETIME` answer is RFC 3339 in UTC, `"2026-01-31T10:30:00Z"`, whatever the value's zone; it was `"2026-01-31 10:30:00 UTC"` before.
That older text is still read as the same instant, on both paths, in a record's field as at the top level.
Ruled: W1, option B, accepted with no note, with the card's conditions (one text written by JSONENCODE, `l4 batch`, jl4-service and the compiled backend; readers keep reading the older text; `main` through a later main-bound PR; release notes name the change), 2026-11-22T23:21Z, JSON Wire Forms, https://claude.ai/artifact/GR6QfNiPg734Jqh9Np2SCH (collection `l4-jsonwire-1123`).
Ruled: Z1b, option B, accepted with no note, 2026-12-04, JSON Wire Forms, https://claude.ai/artifact/GR6QfNiPg734Jqh9Np2SCH (collection `l4-jsonwire-1123`), with the card's conditions: (1) every surface gives a `DATETIME` read from text the zone it names by name, and otherwise the document's `TIMEZONE` (`UTC`, one name, when the document declares none), and the instant is always the one the text names, so the direct path changes to match `JSONDECODE`, the wrapper path, `l4 batch` and `TODATETIME`; (2) text with no zone and no offset is a clock time in the document's `TIMEZONE`, in `JSONDECODE`, on both paths, in `l4 batch` and in `TODATETIME`; (3) in the same change, a built-in that gives the same instant in a named zone (`DATETIME_IN_TZ`), with a datetime page that says to read a clock through it when the place's zone is not the document's and that `Datetime str tz` changes the instant; (4) client-visible, in this README and the release notes: on the direct path a `Z` or offset input in a document whose `TIMEZONE` is not UTC reads on the document's clock (10 becomes 18 in the Singapore example), and text with no zone, read there as UTC until now, moves by the document's offset with no error; (5) the compiled backend's `TODATETIME` and its `DATETIME` input follow the same rule; (6) built on #779's readers after #779 reaches `unstable`, then to `main` through a later main-bound PR. On `unstable` since this change: (1) and (2) on every surface, (3) the built-in `DATETIME_IN_TZ` with the datetime page that says to read a clock through it, and (4) in this README; (5) in the compiled backend as far as the host's `Intl` agrees with the interpreter's time zone data, which it does not in eight zones, and with one difference after 2037 in a zone that still changes its clocks, where the interpreter's hour is wrong (smucclaw/l4-ide#1134) and the compiled backend's is the host's (both in `jl4-mlir/README.md`); (6) is built on #779's readers, and the main-bound PR has not landed (2026-12-06). The one name for a document with none is `Etc/UTC` (decided by Claude 2026-12-05, pending Meng's review).
The eight zones of (5) are those measured on the host named in `jl4-mlir/README.md` (Node 26.4.0, tz 2026a); which zones differ depends on the host's tz release.

The function's published `returnSchema` does not describe two of these shapes yet: it gives a record's fields at the top level, without the constructor's name, and a `MAYBE` as its inner type, without `null` (smucclaw/l4-ide#1010).

#### Missing and uncertain inputs

An input left out of `arguments` is _absent_. An input sent as `null` is _not known_, and one sent as `{}` is _uncertain_.
They are different.
An absent `MAYBE` input is `NOTHING` while presumption is soft, and `presumed` lists it if the rule read it.
A `MAYBE` input sent as `null` is `NOTHING` too, and nothing is presumed.
An input that is not a `MAYBE` is refused when it is `null`, and when it is absent; the one exception is a `BOOLEAN` that is absent on the wrapper path, described below, which is refused only if the answer depends on it.
A `{}` one is neither: on the wrapper path a `BOOLEAN` that is `{}` is an assumed term (a name the rule needs that nobody has given a value), refused only if the rule reads it.

**Inputs left out.** No input has a default any more: `TYPICALLY` has been removed from L4, and a file that writes it is refused when it is deployed (see [Defaults without `TYPICALLY`](../doc/reference/types/defaults-without-typically.md)).
An input a caller may leave out is a `MAYBE`, and one left out is `NOTHING`.
The function's schema says so: a `MAYBE` input is not under `required`.
Every response says which inputs the answer rests on that the request left out, in `presumed`, beside `result`.
The entries name the request's own inputs that were left out and were actually read by the evaluation (a record field by its path, `cfg.timeout`).
A `MAYBE` input left out is `NOTHING` while presumption is soft, and is listed this way; one sent as `null` is `NOTHING` and is not listed.
**The entries come in more than one shape**, so a client that treats an entry as the name of an input filters on the prefix: a bare name or path (`premium`, `cfg.timeout`) is an input of the request, and `JSONDECODE Settings: limit` is a `MAYBE` field left out of a decode the rules made, of JSON written in the rules or of text the request sent.
An entry that begins `WITH`, which listed a default taken at a call inside the rules, no longer occurs.
A record the rules decode with `JSONDECODE` leaves a `MAYBE` field out as `NOTHING` whether `presumption` is `soft` or `hard`, whether the JSON is written in the rules or is text the request sent in an argument, and `presumed` lists it, written `JSONDECODE`, the type, a colon and the path (`JSONDECODE Pricing.Settings: limit`); the presumption switch reaches neither kind of decode.
One service-side detail: a record declared under a heading in an imported file is named without the heading (``JSONDECODE `Paint Order`: coats``), because the headings of an imported file are not carried to the evaluator (carrying them would change the format of `bundle.cbor`).
The command-line guide, under [Facts a case leaves out](../doc/tutorials/getting-started/l4-cli/batch.md#facts-a-case-leaves-out), covers `l4 batch`.
A refusal (`EvaluatorRefused`, from a `REFUSE` the rule reached) is an answer too, and carries the left-out inputs it rests on in its own `presumed`, beside the reason: `{"contents":{"contents":"cannot decide for a non-resident","presumed":["is resident"],"tag":"EvaluatorRefused"},"tag":"Refused"}`.
Any other error response has no `presumed`, since it carries no answer.
An answer also has `warnings`, a list of text, when `arguments` (or an MCP call's arguments) held a name that matches no input of the rule.
There is one entry for each name, in the order of the names, saying that it was ignored and the input it may misspell when one is close: `Unknown parameter 'factro' (did you mean 'factor'?). A name that matches no input is ignored, and the answer does not use it. Presumption hard refuses such a name`.
It is left out of the JSON when empty, so a response with nothing to warn of is what it always was.
A refusal (`EvaluatorRefused`) has none, because it has no place for one, and its `presumed` still lists the input that a misspelt name left out; an evaluation that stops with an error has none either.
A name sent with the value `null` counts as sent.
A name that the function's published schema lists is an input here, whether or not the rule reads it, so a caller that follows the schema is not warned of one.
The batch endpoint carries the same entries for an answered case as `@warnings`, beside its `@presumed`, and leaves the key out when there are none.
With `"presumption": "hard"` such a name refuses the request instead (`Unknown parameter 'factro' (did you mean 'factor'?). Presumption is hard, so a name that matches no input is refused rather than ignored`), and a batch case that has one is an `@error` in the same words.
`presumption` and `evalBackend` sent among the arguments are not inputs: they are read at the top level of the request, beside `arguments`, so the warning says that.
For `presumption` it also says that the request was answered with presumption soft.
An MCP tool's answer has the names in the spelling its tool lists them.
The query-plan endpoint is not changed: its `arguments` are keyed by an atom's `unique`, its `atomId` or an input's name.
An input the rule never reached is not listed, even if it was left out.
A section `GIVEN` that one rule reads and another overrides for one calculation, as in `outer MEANS inner PLUS (inner WITH r IS 100)`, takes the request's value for the read that was not overridden, and the override for the one that was.
A request that supplies a section `GIVEN` whose every read is overridden is accepted, and the value changes nothing.
A request that leaves out a section `GIVEN` that is not a `MAYBE` is refused (`'r': missing required parameter`), even when every read of it is overridden.
`null` is "not known" on every input that is not a `MAYBE`, whatever its type, so `/evaluation`, an MCP call and a batch case all reject it by name (`Parameter 'shade' is null, which means the value is not known: supply a value`). A type that is a synonym for a `MAYBE` is a `MAYBE`, so it may be left out or sent as `null`: `DECLARE MaybeYear IS A MAYBE NUMBER`, or a synonym that takes a type, `DECLARE Optional OF a IS A MAYBE a` used as `Optional OF NUMBER`.
The function's published schema lists such an input as optional, as it does a plain `MAYBE NUMBER`: `GET /functions/{fn}`, `openapi.json` and MCP `tools/list` leave it out of `required`.
For this rule:

```l4
@export default premium due
GIVEN `unused flag` IS A BOOLEAN
      premium IS A MAYBE NUMBER
GIVETH A NUMBER
`premium due` MEANS
  CONSIDER premium
    WHEN JUST p THEN p
    WHEN NOTHING THEN 0
```

```bash
curl -X POST http://localhost:8080/deployments/my-rules/functions/premium-due/evaluation \
  -H "Content-Type: application/json" \
  -d '{"arguments":{"unused flag": false}}'
# {"contents":{"presumed":["premium"],"result":{"value":0}},"tag":"SimpleResponse"}
```

`premium` was left out, so it is `NOTHING`, the rule answers `0`, and `presumed` says that the answer rests on it.
Sent as `null`, `premium` is `NOTHING` too, and `presumed` is `[]`.
An input that is not a `MAYBE` and is left out is refused, under soft and under hard alike (a missing `BOOLEAN` on the wrapper path, below, is refused only if the answer depends on it): for a section `GIVEN` written ``GIVEN `has capacity` IS A BOOLEAN`` the direct path answers `422`, `Parameter 'has capacity': missing required parameter`.

**`"presumption": "hard"`** in the request (beside `arguments`) refuses a `MAYBE` input that the request leaves out, where soft reads it as `NOTHING`: the status is `422` and the message `Parameter 'premium': missing required parameter (a MAYBE left out is NOTHING only while presumption is soft)`.
Soft and hard treat an input that is not a `MAYBE` alike: the switch changes nothing for it.
A `MAYBE` field that a `JSONDECODE` inside the rules leaves out is still `NOTHING`, and is listed.
`"soft"`, the default, reads a `MAYBE` input that the request leaves out as `NOTHING`.
The batch endpoint takes the same field for all its cases, and each case carries its own `@presumed`; see [Batch Evaluation](#batch-evaluation) for a case that is refused or fails.
An MCP tool takes the same argument under the same name, `presumption`, with the same two values (see [MCP Schema Design](#mcp-schema-design)), and its result is the same JSON as the HTTP response, `presumed` included, so a tool call's `presumed` names the inputs the call left out.
The WebMCP script's tools forward it into the request.

**An input that is not a `MAYBE`, left out or `null`.**
Most requests are evaluated directly, and a left-out input that is not a `MAYBE` is refused before evaluation starts: `Parameter 'walks': missing required parameter`, or `ASSUME 'age': missing required parameter` for an input declared with `ASSUME`.
Every such input is named, one per line.

A `null` at the top level of a request's arguments is read the same way on `/evaluation`, over MCP and in a batch case: as an input the caller does not know.
It is refused for an input that is not a `MAYBE`, before evaluation starts, whatever else the request holds (a `{}` in another input included) and whichever operand a rule reads first, with the message `/evaluation` always gave, `Parameter 'p' is null, which means the value is not known: supply a value`.
That message does not call the input "not supplied", which is the wording for an input left out; every null input is named, one per line.
A `MAYBE` input sent as `null` is `NOTHING` on all three.
A `{}` in place of an input is a different case: it is below.

Some requests go through a generated wrapper instead: any request with a `{}` in the value of one of its inputs, or a `null` inside a record or list.
On that path a missing `BOOLEAN` input costs nothing unless the answer depends on it.
A rule that reads it where the other facts decide anyway, as in `walks OR TRUE`, still answers.
If the answer does depend on it, evaluation stops and names it, and every other input the answer is waiting for:

```
I could not continue evaluating, because I needed to know the value of
  `walks (not supplied)`
but it is an assumed term.
```

It stops however the rule reads the input, including through a `CONSIDER` with an `OTHERWISE` branch: the request answers `422` and names the input.

A missing `DATE`, `TIME` or `DATETIME` input is refused on this path with the direct path's message. One whose string does not parse is refused before the request is routed, on both paths, with a message that quotes it (see [Values of the wrong form](#values-of-the-wrong-form)).

A synonym for a record, an enum or a `LIST` is read as the type it stands for on this path, and so is a synonym below the head of a type, as in `MAYBE Hue`: the decoder expands it.

Every evaluation and batch response says which report it carries, as `"report": "default"`.
The default report is the only one: it shows an answer that is still waiting for an input as the `422` above.

Limits, measured 2026-10-02:

- On the wrapper path, a missing input that is neither a `BOOLEAN` nor a `MAYBE` fails the whole request even when the rule would never have read it. The message names it, `Missing required field 'unused' in JSON object`, or, for a `DATE`, `TIME` or `DATETIME`, which the wrapper reads as a string and converts, `Parameter 'unused': missing required parameter`.
- **`null` is refused early; a `{}` in its place is refused late, for a top-level `BOOLEAN`.** A top-level `null` for an input that is not a `MAYBE` is refused before evaluation, on every surface, whatever else the request holds: `{"is adult": false, "has capacity": null, "unused flag": false}` is refused, and so is the same request with `"unused flag": {}`, both naming `has capacity`. A `{}` in place of a top-level `BOOLEAN` input is uncertain, and on the wrapper path it is an assumed term, refused only if the rule reads it: `{"is adult": false, "has capacity": {}, "unused flag": false}` answers `false`, because `has capacity` is never read.
  So with `p` sent as `{}`, `p AND q` answers `false` when `q` is `false` and is refused, naming `p (not supplied)`, when `q` is `true`, and `q AND p` does the same, while `p IMPLIES q` is refused, naming `p (not supplied)`, even when `q` is `true` (measured 2026-12-05). `"presumption": "hard"` does not change this, because that switch is about inputs left out and not about uncertainty. `l4 batch` is stricter for a top-level `BOOLEAN`, and the two differ: it refuses a `{}` for it (`Field 'p' is {}, which means the value is not known: supply a value`) where the service answers. For any other input that is not a `MAYBE` they agree that it is refused: on `/evaluation` the service refuses a `{}` at once, whether or not the rule reads the input, with the same words (a number, a string, an enum, a list and a record, and a `BOOLEAN` that is a field of a record, an item of a list or a synonym such as `DECLARE Flag IS A BOOLEAN`; measured on `unstable` at 7a6487cd1 on 2026-12-04 and again on 2026-12-05).
  A `DATE`, `TIME` or `DATETIME` is refused as `Parameter 'd': missing required parameter` instead.
  This is the early/late split described above; it is the documented behaviour of `{}`, not a defect of the null rule.
  - The wording is not the same on every surface: `l4 batch` says `Field 'p'` where the service says `Parameter 'p'`, an MCP call spells the input as its tool does (`has-capacity` for `has capacity`), and where more than one input is `null` `l4 batch` names only the first and the service names each.
  - The slow path of `createFunction`, which runs only when a module does not precompile and then type-checks, does not read a top-level `null` as the other paths do. No request that reaches it has been found.
- On the wrapper path, a value supplied for an input declared with `ASSUME` does not reach the rule, which stops as if the input were missing. So the `422` can name an `ASSUME` input the request did supply: the wrapper never passed its value on. Inputs declared with a section `GIVEN` are delivered.

Measured 2026-10-06, and changed by legalese/l4-ide#1485 (old smucclaw/l4-ide#1005):

- A list answer is given whole, bare or inside another value, on the direct path, on the wrapper path and in a batch, up to the list length limit of 100,000 elements for each list: a list of lists is given whole if none of them is longer than that and all of them together hold no more than the limit on all the lists of an answer, below.
  Before the change, a list answer of more than 200 elements on the direct path, or more than 199 on the wrapper path, came back cut short and ending in two `null`s, with status 200; a list inside another value was cut sooner.
- Where a limit stops an answer, the call fails and names the limit, and nothing of the answer is returned: a single evaluation is a `422`, and a batch case comes back with its `@error`, like any case that fails.
  There are three limits: the list length limit, 100,000 elements (`JL4_MAX_LIST_CELLS` changes it for the process that reads it); the limit on all the lists of an answer together, a hundred times that and at most a million, so that a limit of 10,000 or more leaves it at a million whatever `JL4_MAX_LIST_CELLS` says (a schedule of 40 tenants of 120 lines is 4,800); and the nesting limit, 200 levels, which only a value built deeper than any answer measured here reaches.
- A refusal or a division by zero at the end of a long list answer is reached now, where before it lay past the cut, so a rule that answered with a list ending in `null`s can now answer `Refused` or fail with its error.
- The service's own limits on an evaluation (`--eval-timeout`, `--max-eval-memory-mb`) apply as before, and a list this long is stopped by them first with their usual `500`: a list of 100,000 elements built by counting down came back as "Evaluation resource limit exceeded" under the test service's 256 MB and 60 s when it was tried by hand (2026-12-28; no test holds that), and the integration test answers it whole once the memory limit is lifted.
- Reading a 100,000-element list answer of small numbers takes about 0.4 s of processor time and 130 MB in `l4 batch`, against 0.1 s and 70 MB for an answer of 1 (measured 2026-12-28, on `unstable` with this change, on nye). A list of large values costs more, as its values do: an endless list of Fibonacci numbers, which `l4 run` shows 200 elements of, is read to 100,000 here: 108 s and 3.7 GB before the call failed, measured by hand on 2026-12-28 on nye with no limit set (the service's own limits stop it first). A list that holds endless lists is stopped by the limit on all the lists together, and not read for each of them in turn. Neither limit counts the work of the values in a list, so a list of 100,000 values that are each deep or large costs what they cost. A list pinned to a date (`EVAL AS OF`, `EVAL UNDER …`, `VALUE AT`) is pinned to the same limits, whoever asks. The pin reads each list as far as its limit before the rule runs, so an endless list in a pinned value costs the reading of 100,000 cells (one such list, of which a rule took 5, took 1.7 s and 222 MB where `unstable` took 0.6 s and 140 MB; twelve of them took 16 s and 1.3 GB and then failed on the total, measured by a review on 2026-12-28). What a rule reads within what was pinned answers, and a read past it fails and names the limit, since the rest of the list would be read under another date. A list that two parts of the pinned value share is pinned once, counted from the first place it is reached, so a read of it from the second place can reach the limit sooner than counting from there would.

Measured 2026-10-15, on `unstable` at `6930bccf6`:

- On the wrapper path, an input declared through a synonym for a `BOOLEAN` is decoded as its own type, where a `BOOLEAN` written out is lifted to `MAYBE` (above).
  Left out, it is refused with `Missing required field 'b' in JSON object`, even when the rule never reads it; a `BOOLEAN` written out and left out is refused only if the rule reads it, and then names `b (not supplied)`.
  A top-level `null` for it is refused like any input that is not a `MAYBE`, with `Parameter 'b' is null, which means the value is not known: supply a value` (a `null` inside a record is the decoder's `Field …`).
  A value, and a string that is not a boolean, are treated the same: the string is refused in both, with `Expected JSON boolean for field 'b' but got: String "maybe"`.
- On the wrapper path, an input declared through a synonym for a `DATE`, `TIME` or `DATETIME` is decoded as its own type, where the type written out is read from a string and converted (above).
  Left out, it is refused with `Missing required field 'd' in JSON object`; a string that does not parse, with `Could not parse date string 'garbage'. Expected format: YYYY-MM-DD` (`Could not parse time string …` for a `TIME`, `Could not parse datetime string …` for a `DATETIME`); a top-level `null`, with `Parameter 'd' is null, which means the value is not known: supply a value`.
  The type written out gives `Parameter 'd': missing required parameter` and `Parameter 'd': could not read "garbage" as a DATE`.
  A value that parses is answered the same.

#### Values of the wrong form

Every input is checked before the request is evaluated, on both paths, and a value that does not have the form its type is sent in is rejected with status 422 and a message that names the input.
A `BOOLEAN` is `true` or `false`, a `NUMBER` a number, and a `STRING` a string: `Parameter 'b': a BOOLEAN is true or false`, `Parameter 'n': a NUMBER is a number, such as 5 or 2.5`, `Parameter 's': a STRING is a string, in quotes`.
A `DATE`, a `TIME` or a `DATETIME` is a string that reads as one: a value that is not a string is rejected with `Parameter 'd': a DATE is a string such as "2026-01-31"`, and a string that does not read with a message that quotes it, `Parameter 'end date': could not read "garbage" as a DATE, a string such as "2026-01-31"`.
Each is read as `JSONDECODE` reads one (see [JSON](../doc/reference/builtins/http-json.md)): a `DATE` such as `"2026-01-31"`, `"2026-1-5"` or `"31/01/2026"`; a `TIME` such as `"14:30"` or `"14:30:15.5"`; a `DATETIME` such as `"2026-01-31T14:30:00Z"`, `"2026-01-31T14:30:00+08:00"`, `"2026-01-31 14:30"` or `"2026-01-31 14:30:00 Asia/Singapore"`.
The last two, a time with no zone and one followed by a zone's name, are read on both paths since card Z1b (option B, 2026-12-04).
Both paths read a `DATETIME` with the built-in `DATETIME_FROM_TEXT`, which reads what `TODATETIME` and `JSONDECODE` read, and stops with the reader's own message where `TODATETIME` gives `NOTHING`.
So they give the same instant, the same zone and the same refusal.
A time with `Z`, an offset or `UTC` after it is the instant it names, in the document's timezone (`Etc/UTC` when it declares none); a time with no zone is that clock time in the document's timezone; a time with seconds and a zone's name after a space, or the name in brackets with no offset, is that local time in that zone, with that zone.
A refusal that depends on the document's timezone is made when the rule reads the input, on both paths, and not before the request is routed: a time with no zone that the document's zone skips or has twice, one after 2037 in a zone that still changes its clocks, and any time with no zone in a document whose timezone this program does not list.
It is answered with status 422 in the reader's own words, which quote the text and do not name the input, so a request with two `DATETIME` inputs says which one was refused only by the text it quotes.
In a document in `America/Chicago`, `"2026-03-08T02:30:00"` is refused with `Could not parse datetime string '2026-03-08T02:30:00': that local time does not exist in America/Chicago, the time zone of the document: the clocks go forward over it. ...`.
An input the rule never reads is not refused, since the reading is made when the input is used.
The check before routing refuses a text that no row of the reader's table reads, and a second 60 as a local time (a time with no zone, a zone's name after a space, or a name in brackets with no offset), since no zone's clock has a leap second; both are refused whatever the document's timezone, with the input's name.
These are decided by Claude 2026-12-05, pending Meng's review.
A second 60 in a `TIME`, or in a `DATETIME` with `Z`, an offset or `UTC`, is read on both paths as the second after it: `"12:30:60"` is 12:31:00 (decided by Claude 2027-01-02, pending Meng's review).
A `DATE` with a time after it, such as `"2026-01-31T14:30:00Z"` or `"2026-01-31 14:30"`, is read on the direct path only, as the date written: `JSONDECODE` and `TODATE` refuse it, so the wrapper path does too.
A date followed by anything that is not a time, such as `"2026-01-31xyz"`, is refused on both paths.
A `TIME` followed by `Z`, an offset or the name of a zone, such as `"14:30:00Z"`, `"14:30:00-05:00"` or `"14:30:00 Asia/Singapore"`, is read on the direct path only, as the clock written, the zone left out: `JSONDECODE` and `TOTIME` refuse it, so the wrapper path does too.
A `TIME` with a field of one digit, such as `"1:5"`, is read on the direct path, and so in a batch case that takes it, and in a record's field on the wrapper path, which reads a field with `JSONDECODE`; at the top level of a request the wrapper path reads a `TIME` with `TOTIME`, which refuses it: `Parameter 't': could not read "1:5" as a TIME`.
An answer can be sent back as it is: a `DATETIME` is answered as `"2026-01-31T14:30:00Z"`, which is read as that instant.
A `DATETIME` takes the zone its text names by name, and otherwise the document's timezone, on both paths.
This narrows and changes what the direct path read, decided by Claude 2026-12-05, pending Meng's review:

- It gave `UTC` as the zone of a text that names none, and read a time with no zone as UTC.
  In a document in `Asia/Singapore`, `"2026-01-31 10:30"` was 10:30 UTC on the direct path and is now 02:30 UTC on both, and `DATETIME_TZ` and `DATETIME_TIME` of a `"2026-01-31T10:30:00Z"` input are now `Asia/Singapore` and 18:30, where they were `UTC` and 10:30.
  The instant of a text with `Z`, an offset or `UTC` is unchanged.
- It read a zone's name with no `/` in it after a space (`"2026-01-31 10:30:00 EST"`, `"2026-01-31 10:30:00 CET"`, `"2026-01-31 10:30:00 Singapore"`) as the local time in that zone, and now refuses them, in brackets with no offset as well, as `TODATETIME` does, and as it refuses `CST`: a name with no `/` in it other than `UTC` and `GMT` is read as an abbreviation is.
  `"2026-01-31 10:30:00 GMT"` is read as `"2026-01-31 10:30:00 UTC"` is.
  A name with no `/` in it after an offset, such as `"2026-07-01T23:00:00+02:00[CET]"`, is still read: the offset fixes the instant.
- It rebuilt a time that names a zone through `DATETIME_FROM_DTZ`, so at the hour the clocks go back it took the later of the two instants, and `"2026-11-01T01:30:00-05:00[America/Chicago]"` was 07:30 UTC, where the offset in the text says 06:30 UTC.
  It now gives 06:30 UTC.
- A time with `Z` or an offset after 2037, in a document whose zone still changes its clocks, is read as the instant it names in the document's zone, as `TODATETIME` reads it.
  The time zone data this program carries stops at 2037, so the local hour in that zone after 2037 is wrong ([smucclaw/l4-ide#1134](https://github.com/smucclaw/l4-ide/issues/1134), open), and the direct path shares that now, where it read `UTC`.

A `DATETIME` refused for a reason the reader names is rejected with that reason, on both paths: `Parameter 'w': could not read "2026-01-31 10:30:00 CST" as a DATETIME: the time zone abbreviation 'CST' is not read, because an abbreviation does not fix one offset. Write Z or an offset such as +08:00 after the time.`
A `LIST` is an array, a record an object of its fields, an enumeration the name of one of its constructors, and an `EITHER` `{"LEFT": [value]}` or `{"RIGHT": [value]}`.
These are checked inside a record, a list and a `MAYBE` too, and the message names the input that holds the value; a `null` inside a record is passed to the generated wrapper, which rejects it in its own words, without the input's name; a `null` inside a list is read as `NOTHING` where the elements are a `MAYBE`, and otherwise refused, naming the element: `Field 'xs[1]' is null, which means the value is not known: supply a value`.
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

A `MAYBE` input that the request left out is a node of the `reasoning` tree (W8 of `specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md`).
Its `exampleCode` is `["premium"]`, for an input `premium`, and the first entry of its `explanation` is `premium took its default (a MAYBE left out is NOTHING)`.
`exampleCode` is the string the `presumed` list uses for the same input: its name, a JSON path such as `cfg.timeout` for a field below it, or `JSONDECODE Settings: limit` for a field a rule's own `JSONDECODE` left out.
So a client can mark the nodes that `presumed` lists by comparing strings, without reading the sentence.
The sentence is the first entry of its `explanation`, and the result follows it; every other node's `explanation` is the result alone, so the result is the last entry of every node's.
The tree has such a node for each entry `presumed` lists, and none for an input the request supplied.
The nodes come in the order of the tree, which is the order of the steps that read them, and not always the order `presumed` lists them in, so match nodes to `presumed` by comparing the strings and not by position.

#### Contract rules

A function whose result is a `DEONTIC` is a contract, and jl4-service cannot run one yet.
Its `@export` is left out at deploy, as is any `@export` whose input or result has no JSON form (an `EVENT`, a function, a type variable, or a record or a constructor with a field of one of those), and the deployment names it in `refusedExports` (above) with the words `l4 check` uses: `` `the duty` cannot be deployed, because its result is a DEONTIC, a contract rule. ``
A bundle whose every `@export` is left out is refused.
The rule still evaluates where it is written, with its `#EVAL` and `#EVALTRACE`, and [the errors reference](../doc/reference/errors/README.md) says what to do instead.

### Batch Evaluation

Evaluate a function across many input cases:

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
    { "@id": 1, "@presumed": [], "value": true },
    { "@id": 2, "@presumed": [], "value": false },
    { "@id": 3, "@presumed": [], "value": false }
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
`outcomes` is required, but the service does not use it yet: every answered case carries the whole result.
Every case carries its own `@presumed`, the inputs its answer or refusal rests on that it left out (see [Missing and uncertain inputs](#missing-and-uncertain-inputs), which gives the forms an entry takes).
A case the rule refused carries `@refused` (the reason) and still counts as processed; a case that failed carries `@error` (the message) and is counted in `casesIgnored`.
That message is not always the one the single-case endpoint gives for the same input, because a case with a `{}` or a `null` inside a record goes through the generated wrapper, and a single request holding neither does not (see [Missing and uncertain inputs](#missing-and-uncertain-inputs)); a value of the wrong form is rejected in the same words by both (see [Values of the wrong form](#values-of-the-wrong-form)).
Neither has a `value`.
A case whose evaluation fails on the service's own fault, and not on a limit or on what the case said, is an `@error` too: it says the case could not be evaluated, the details are in the service log, and the cases beside it are answered.
That wording and that treatment are **assumed, not ruled**.
The three `processor…` fields of `summary` are not measured, and are always `0`.
The deployment's OpenAPI document, `GET /deployments/{id}/openapi.json`, describes this response key by key.

#### When a case reaches a limit

Each case is evaluated under its own [limits](#resource-limits), `--eval-timeout` and `--max-eval-memory-mb`, as a single evaluation is, with what is still outside them listed under [What the limits do not cover yet](#what-the-limits-do-not-cover-yet).
A case that reaches one fails on its own: the other cases keep their answers, and the batch is still a `200`.
It carries `@error`, and `@limit` beside it:

```json
{
  "@error": "Evaluation resource limit exceeded: this case did not finish within the time limit of 3 s (--eval-timeout)",
  "@id": 4,
  "@limit": "time",
  "@presumed": []
}
```

`@limit` is `"time"` when the case did not finish within `--eval-timeout`, and `"memory"` when it allocated more than `--max-eval-memory-mb`.
No other case has a `@limit` key.

**How to read it.**
`@limit` marks a case the service stopped before it finished, and sending it again may give an answer: to a service with a higher limit, or, for `"time"`, when the service is less busy, since the time limit is wall-clock (see below).
A `"time"` stop can differ from one attempt to the next, because the time limit is wall-clock and depends on how busy the service is.
A `"memory"` stop does not depend on what earlier requests worked out: a request reads the values defined at the top level of an imported module over a copy of its own, so every case works them out again, and identical cases get the same memory verdict.
Before smucclaw/l4-ide#1116 was fixed, such a value was computed once and kept across requests on the direct path (the wrapper path runs each request in a session of its own, so it kept nothing between requests), so the first case that needed it paid its time and memory and later cases found it ready; a deployment whose `--max-eval-memory-mb` fitted a case only because an earlier case had worked such a value out now needs a higher limit.
Measured on 2026-11-26: at `+RTS -N1`, under a 64 MB limit, a batch of a case that does not fit, then one that does, then the first case again came back as `"memory"`, an answer and `"memory"`; before the fix it came back as `"memory"`, an answer and an answer.
(Ruled by Meng 2026-11-26, CLEANSLATE: every `#EVAL`, `#TRACE` and service request reads an imported rule afresh, as it reads the file's own, with no opt-out for the service; smucclaw/l4-ide#1116.)
The recursion-depth limit is the evaluator's own, fixed at 1,000,000 levels, and it arrives as a plain `@error`, a message that begins `Stack overflow:`, with no `@limit`.

#### How the cases share the cores

The cases run concurrently, but no more batch cases run at once, counting every batch in flight, than the service has cores (its capabilities, `+RTS -N`; see [CLI Options](#cli-options)).
A case's clock starts when the case starts running, not when its batch arrives, so waiting behind other cases, of its own batch or another, does not count against it.
So neither the size of a batch nor the number of batches sent at once decides whether a case meets the time limit, though the other work listed below can.
Each request has at most as many cases waiting for a slot as there are slots, and a freed slot goes to the case that has waited longest, so the requests take turns.
A small batch sent behind a big one therefore waits about one case-time for each request ahead of it, not for the whole of the big batch, and `--max-concurrent-requests` bounds how many requests can be ahead: measured on 2026-10-03 at `+RTS -N2`, a one-case batch sent 0.5 s after a batch of twelve 2-second cases answered in 1.5 s.
Only batch cases take slots.
Everything else the service does runs beside them on the same cores: single evaluations and MCP calls, compiling deployments, query plans, rendering ladder diagrams and state graphs, and encoding responses, a batch's own included.
On one core the whole batch takes as long as its cases take together, and more cores shorten it: measured on 2026-10-02 on a machine busy with other work, 100 cases of 0.19 s each took 15.7 s on one core and 4.0 to 5.5 s on ten.

#### What a batch can cost

A batch whose cases all run to the time limit takes about ⌈cases ÷ cores⌉ × `--eval-timeout`, and longer while other batches are in flight, since the requests take turns at the same slots.
A case's time includes finishing its answer: a number the evaluator leaves unfinished is computed inside the case's clock, while it holds its slot.
Measured on 2026-10-07 on an M-series Mac, on single evaluations under a 1-second limit: a number that takes 3.1 s to finish (an exponent of 20,000) and one that takes 12.2 s (40,000) both came back as the limit at 1.0 s, where before they answered after 3.1 s and 12.2 s.
The service sets no limit on the number of cases in a batch.
It also goes on working through a batch after the client has disconnected: measured on 2026-10-02 at `+RTS -N4`, 24 cases that each ran to a 2-second limit kept more than three cores busy for about 12 s, although the client gave up after 6 s.

### Query Planning

Build interactive questionnaires by asking only the questions that still matter:

```bash
curl -X POST http://localhost:8080/deployments/my-rules/functions/compute_qualifies/query-plan \
  -H "Content-Type: application/json" \
  -d '{"arguments":{"walks": true}}'
```

Returns which inputs are still needed, ranked by impact on the outcome.

A client asks the first of `asks`, sends its answer with the others, and goes on until the reply says that there is nothing more to ask, in one of two ways:

- `determined` is `true` or `false`: the answers settle the rule;
- `refusal` is there: with these answers L4 has no answer to give, whatever the rest are.
  Its `reasons` say why, and `determined` is then `null`.

So a client must look at both: one that waits for `determined` alone never finishes a case of the second kind.

The second happens where the answers reach a case that a `CONSIDER` in the rule has no branch for.
L4 stops there with an error, and the plan says, for a rule about a house and a flat that is asked about a boat:

```json
{
  "determined": null,
  "asks": [],
  "inputs": [],
  "stillNeeded": [],
  "refusal": {
    "reasons": ["L4 has no answer for this case: boat"]
  }
}
```

(The reply has its other fields too, and `refusal` has an `atoms` list with the box of the ladder that says it.)
In every other case `refusal` is `null`.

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
The prelude's `TBD` and a date written with `YMD` count, since both refuse.
This answer comes before any of the ones below, so a rule that may refuse and does not return a boolean gets it too.
Only `/query-plan` declines: `GET .../ladder` goes on drawing a rule that may refuse (see [Ladder Diagrams](#ladder-diagrams)).
A rule with a missing case is not declined.
A refusal is written by the author of the rule; a missing case is a gap, which the check warns about.
It may concern one rare value, and the plan is right for all the others; at the gap it says so.

Any other rule that cannot be planned is answered with `400` and `{"error": "…"}` alone.
A rule that does not return a boolean gets "Can only visualize, as a ladder diagram, a DECIDE that returns a boolean."
A rule written as `DECIDE` clauses that comes to more than 20000 parts when written out as the `CONSIDER` it stands for gets "These clauses are too long to draw: …".
A rule written as `DECIDE` clauses whose ladder is more than 300 boxes gets "These clauses would draw a ladder of more than 300 boxes, too many to show. …".

### Ladder Diagrams

Fetch the AND/OR structure of a boolean `DECIDE` on its own, without posting an
argument set:

```bash
curl http://localhost:8080/deployments/my-rules/functions/compute_qualifies/ladder
```

Returns a `RenderAsLadderInfo` — `{"verDocId": …, "funDecl": {"name", "params", "body"}}` —
where `body` is the `And`/`Or`/`Not`/`Implies`/`UBoolVar`/`App` tree the IDE's ladder
renderer consumes.
The rule is drawn as it is written: `(a AND b) OR (c AND d)` is four boxes, in that shape.

A rule can hold a condition that evaluation can only refuse at: a `REFUSE "…"`, or the name of a rule that always refuses.
It is drawn as a box like the others, but it is not a question: L4 takes no answer for it.
`funDecl` then has a `refusals` list, one entry for each such box, with the box's `name.unique` and the reason L4 refuses with: `[{"unique": 12, "reason": "not modelled"}]`.
The field is absent when there is none.
The name can come from an imported file: the prelude's `TBD` is such a rule.
A case that a `CONSIDER` has no branch for is in the list too, since L4 stops there with an error: it is a box of its own, and its reason is its label, as in `L4 has no answer for this case: boat`.
The cases are those that the check warns about when the rule is deployed, with at most five named in one box.
A rule with such a case is planned by `/query-plan`, unlike a rule with a `REFUSE` (see [Query Planning](#query-planning)).
Not in the list, so that the box looks like a question although L4 refuses or stops there, or may:

- a call with inputs of a rule that refuses;
- a comparison with a `REFUSE` inside it;
- a `CONSIDER` that takes a value apart and names what is in it (`WHEN JUST x`), which is drawn as one box;
- a rule, or a `WHERE` definition, that refuses or stops on only some paths.

A case that the check does not report, as under `@nonexhaustive`, and a case missing from a rule written as `DECIDE` clauses have no box at all, and there the ladder and the plan say that the rule is not satisfied.

And a row of a `BRANCH`, an `IF` or a `CONSIDER` whose answer is `FALSE` has no branch of its own, and a `REFUSE` or a missing case in its condition is drawn only where a later row has another answer.

For a rule that cannot refuse, this is **the same value** that every `query-plan` 200 already returns in its `ladder` field.
Both read one memoised structure per function, so the GET adds no information the POST did not already expose.
A rule that may refuse is the one difference: `query-plan` declines it, as described under [Query Planning](#query-planning), and this route draws it, so the GET gives a picture that the POST does not.
The picture says nothing about which inputs settle an answer, which is what a plan would say.
Only `@export`ed, boolean-returning `DECIDE`s can be visualized — anything else is a `400`, as is any decision whose ladder exceeds `--max-ladder-nodes` (see [Resource Limits](#resource-limits)).

Ladder leaves and `query-plan` atoms are now in **one** `atomId` namespace. Every
`atomId` the plan reports — in `ranked`, `stillNeeded`, `asks[].atoms`, and as a
key of `impactByAtomId` — appears on the diagram, and **is** accepted as a binding
key in `arguments`. Fetch the diagram once, then post answers keyed by what the
diagram calls its leaves.

> **The containment runs one way.** Every plan atom is a ladder leaf; not every
> ladder leaf is a plan atom. The standing exception is the boolean **arguments of
> an `App`**: the visualiser draws them, but `vizExprToBoolExpr` compiles the whole
> application to a single BDD variable and does not descend, so the arguments are
> not atoms, carry no `impactByAtomId` entry, and binding one does nothing. That
> was true before this change and is still true; what changed is that they now keep
> a UUID instead of being rewritten to a bare decimal that a client could not tell
> apart from a `unique` binding key. `QueryPlanSpec`'s
> `atom identity, across shapes` group pins both the containment and its exception.

> **An atomId names a QUESTION, not a node.** It is a UUID5 over the function
> name and the **term** the leaf stands for, so two occurrences of one condition —
> which a rule that says one thing twice has, and which an `IF` or a `BRANCH` draws
> routinely — carry the **same** `atomId`, and can carry different `unique`s.
> That is intended: binding the atomId binds every occurrence at once, which is
> what "the user answered that question" means. If you need to address a single
> occurrence, bind its `unique` (as a decimal string) instead.
>
> Two leaves get one `atomId` exactly when they are the same term: the same
> structure, naming the same things (WHERE-INLINING-SPEC §10.1, ruling R3). Two
> leaves that merely **print** alike — two mixfix operators sharing a head keyword,
> or an input and a rule of the same name — get two. A name counts by what it
> refers to, never by its spelling or its position in the file.
>
> **A `label` is the leaf printed as rule source**, in `asks[].atoms[]`, in
> `ranked` and on a ladder leaf, so a string literal in it is escaped the way the
> source spells it: a line break is `\n`, a tab `\t` and a carriage return `\r`
> (`note EQUALS "a\nb"`). The `atomId` does not depend on how a label prints: it
> is a hash of the term, read from the syntax tree and never from the printed
> text, so the escaping moves no `atomId`.
>
> **How long an `atomId` lasts.** It survives a redeploy of the same source, and
> an edit elsewhere in the module: adding or moving other rules, and renaming or
> inserting section headings, do not change it. It changes when what the leaf
> says changes, including a `WHERE` definition the leaf reads, since a leaf is
> keyed by what it means and not by the name of a local it uses. It can also
> change when another declaration of the same name is added above one it names (the later
> of the two is then told apart by its sections), when an imported module it
> names changes, or on an L4 release that changes how terms are represented. A
> `unique`, by contrast, changes whenever anything above it in the file does, so
> store `atomId`s, not `unique`s.
>
> **One exception: a leaf whose value depends on when it is evaluated** — it
> reads the ledger (`RECALL`), records to it, fetches or posts, or calls a rule
> that does. Two occurrences of such a leaf can disagree in one evaluation, so
> each gets its own `atomId`, numbered in drawing order within its decision. Such
> an id moves when a leaf of that kind is added or removed earlier in the same
> decision.
>
> **Every `atomId` changed once** (upstream `smucclaw/l4-ide#1013`), when it
> stopped being a hash of the leaf's printed label and became the hash of its
> term. An id saved from a build without that change names nothing in a build
> with it; fetch the diagram again.
>
> This was broken until 2026-08-03 (upstream `smucclaw/l4-ide#935`): the two
> surfaces minted ids in different namespaces, so a binding keyed by a ladder
> `atomId` returned `200` and silently did nothing. `QueryPlanSpec`'s
> `atom identity` group and the `ladder` cases in `test/IntegrationSpec.hs` pin
> both halves, including end-to-end that such a binding moves `determined`.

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

Beside the decision tools, every endpoint lists one tool of the [instance ledger](#instance-ledger), `what-may-I-do-now`, to callers that may evaluate.
Given an `instance` (and on the org-wide endpoint its `deployment`), it answers with the instance's position, the same answer as `GET .../position`, and, given a `party` and an `action`, what the ledger would do with that act were it proposed now.
It never appends: to act, an agent proposes the act on the instance's events route, naming the head the tool reported as `decidedAgainst`, and the ledger decides there against the head current when the act arrives.
On a service started with `--ledger-mcp-write` a deployment's own endpoint also lists a write tool, `act-…`, for each act the caller's party may perform; the party is the `X-L4-Party` request header and is a claim, not an authentication.
See [Write tools over MCP](../doc/reference/regulative/ledger.md#write-tools-over-mcp).
The tool is registered in front of the MCP handler, so the decision tools are answered as before, and still answered when the ledger's store cannot be opened.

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

A tool call whose function refuses answers without `isError`, as an answer does, and its text is the refusal, the body the evaluation endpoint answers it with: `{"tag":"Refused","contents":{"tag":"EvaluatorRefused","contents":"not modelled","presumed":[]},"report":"default"}`.
A client tells it from an answer by that `tag`, and relays it rather than treating the tool as broken.
A client that asks for a task while the deployment is still compiling gets that text as the task's result.
As in an error's message, the tool's spelling of an input's name is put into the reason and into `presumed`: a reason that names the input `age in years` reaches the client as `age-in-years`.

#### MCP Schema Design

MCP tool schemas are optimized to minimize tokens in AI context windows:

- Parameters are listed directly at the top level of the tool's `inputSchema` (no wrapper). The AI calls the tool with `{"product": {...}}`. An input is matched by the rule's own spelling or by the name the tool lists it under, so an input spelt `events?` is the key `events`, here and in a batch case. A key that is not one of the function's inputs, `startTime` and `events` included, is an unknown argument: it is ignored. Until DEON (ruled 2026-12-04, option B) removed the service's contract path, a `startTime` or `events` here was refused as a trace sent to a rule that is not a contract; treating them as any other unknown argument is decided by Claude 2026-12-05, pending Meng's review. An `arguments` that is not one of the function's inputs is refused with an error result that names it and says the inputs go at the top level of the call (it used to be left out, so that `{"arguments": {"m": 7}}` on a rule whose only input is a `MAYBE` was answered from `NOTHING`, with a success; assumed, not ruled, and the alternative, reading the nested object as the inputs, is a leniency that was not ruled); one that is an input is read as an input, and a `null` is a key left out.

- **`presumption`**: every function tool advertises an optional `presumption` argument, `"soft"` or `"hard"`, in its `inputSchema`, and reads it as `/evaluation` does (absent or `null` is `"soft"`). It is one of the top-level arguments and is never an input. The two values are accepted in any capitalisation, as on `/evaluation` (`Backend/Api.hs` lowercases them); any other value is refused with an error result that names it, `presumption must be "soft" or "hard", not "medium"`, and is not read as soft. A `presumption` put in one of two wrong places is refused, not dropped, and the error says where it goes: beside `arguments` in the `tools/call` params (the shape of an HTTP body), and inside an `arguments` wrapper around the tool's inputs, which sit at the top level of the call. Any other placement, such as `_meta.presumption` or a member of the JSON-RPC envelope, is not read and is ignored, and the call is answered soft. A known limit, unchanged: a key with any other name, such as a misspelling, on a tool whose only unread input is a `MAYBE` is ignored. The tasks path (a call made while the deployment compiles) reads it too, and a call it refuses is refused at once rather than queued. A hard request is answered hard or refused: a `MAYBE` input the call left out is refused, and is not read as `NOTHING`. A `MAYBE` field that a record the rule decodes from JSON of its own (`JSONDECODE`) leaves out is still `NOTHING` under `"hard"`, as on `/evaluation`, and the answer lists it under `presumed` as `JSONDECODE <type>: <field>`. This service's MCP tools advertise `presumption` and read it. A server placed in front of this service, such as the auth-proxy that derives MCP schemas from cached metadata (outside this repository), may not list it until that server is updated. [Connect an AI agent](../doc/tutorials/legalese-cloud/ai-agents.md#telling-a-rule-not-to-assume-anything) says which servers list it and what a server that does not know the argument does.
- **A rule with an input named `presumption`** (tested on the sanitized name, so `presumption ` also matches) cannot be offered as a tool, since the argument would shadow the input or the input the argument. Such a tool is **left out of `tools/list`** with a warning in the log naming the input, and a call to it is an error result that names the input. This reading of "refused when the tools are listed" (`specs/todo/presumption-assertion/CONTRACT.md` §4.1) is **assumed, not ruled**: the alternative is to fail the whole `tools/list`, which would take down every other tool in the scope for one rule.
  **A consequence of this choice:** such a tool used to be listed and to take every key but a wrapper as an input, so after an upgrade, with no redeploy, it **vanishes from `tools/list`**, and the reason is only in the server log (`MCP tool not listed: an input is named like the reserved presumption key`). The fix is to rename the input in the rule and redeploy, or to call the rule over HTTP.
- **The wording of a refusal differs by surface, and the meaning does not.** A missing input is `Missing required field` in `l4 batch`, `Parameter '...': missing required parameter` from the service, and the same on MCP and WebMCP with the input named as the tool lists it, hyphenated (`has-capacity` for `has capacity`). A client that matches the text of a refusal should match on the input's name, not on the sentence.
- **The two surfaces do not always spell a name the same way.** A tool name that starts with a digit is kept as it is on the MCP endpoint and gets a leading `_` in the WebMCP script. And what counts as a letter or a number outside ASCII is decided by each engine's own Unicode tables, the service's (GHC) and the browser's, which are not the same set for every code point, so an input with an unusual character in its name can be listed differently by the two. Property names are otherwise cut and suffixed alike (WebMcpParitySpec checks the cases that differed).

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

The script registers tools based on the `data-tools` attribute. By default (`auto`), it registers per-rule tools if there are at most 10 rules in scope, otherwise discovery tools (`search_rules`, `get_rule_schema`, `evaluate_rule`). File browsing tools (`list_files`, `read_file`, `search_identifier`, `search_text`) must be opted into explicitly via `file-tools` or `all`. Use comma-separated values to combine categories (e.g., `data-tools="rules,file-tools"`).

#### Visibility Headers

A reverse proxy can set these headers to control what jl4-service includes in responses. All default to `true` when absent (local dev, direct access).

| Header                | Controls                                                                     | Permission    |
| --------------------- | ---------------------------------------------------------------------------- | ------------- |
| `X-Include-Functions` | Functions in deployment metadata, function listing tools in MCP/WebMCP       | `l4:rules`    |
| `X-Include-Files`     | Files in deployment metadata, file browsing tools in MCP/WebMCP              | `l4:read`     |
| `X-Include-Evaluate`  | Evaluation/batch/query-plan/ladder paths in OpenAPI, evaluation tools in MCP | `l4:evaluate` |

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

| Option                        | Env Var                         | Description                                                                                                                                                                                                                                   | Default          |
| ----------------------------- | ------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `--port`, `-p`                | `JL4_PORT`                      | HTTP port                                                                                                                                                                                                                                     | `8080`           |
| `--host`                      | `JL4_HOST`                      | Address to listen on: `*` for every interface, or an address such as `127.0.0.1` to accept connections from this machine only (see [Listening on one address](#listening-on-one-address))                                                     | `*`              |
| `--store-path`                | `JL4_STORE_PATH`                | Directory for persisting deployment bundles                                                                                                                                                                                                   | `/tmp/jl4-store` |
| `--server-name`, `-s`         | `JL4_SERVER_NAME`               | Server URL for OpenAPI metadata                                                                                                                                                                                                               | -                |
| `--lazy-load`                 | `JL4_LAZY_LOAD`                 | Register deployments as pending on startup; compile on first evaluation/function access (optimistic 2s timeout, returns 202 if still compiling). File browsing always works immediately.                                                      | `false`          |
| `--debug`                     | `JL4_DEBUG`                     | Enable debug mode (verbose errors, debug-level logs)                                                                                                                                                                                          | `false`          |
| `--max-zip-size`              | `JL4_MAX_ZIP_SIZE`              | Maximum zip upload size in bytes                                                                                                                                                                                                              | `2097152` (2 MB) |
| `--max-file-count`            | `JL4_MAX_FILE_COUNT`            | Maximum number of files per zip upload                                                                                                                                                                                                        | `5096`           |
| `--max-deployments`           | `JL4_MAX_DEPLOYMENTS`           | Maximum number of concurrent deployments                                                                                                                                                                                                      | `1024`           |
| `--max-concurrent-requests`   | `JL4_MAX_CONCURRENT_REQUESTS`   | Maximum concurrent requests (503 when exceeded)                                                                                                                                                                                               | `20`             |
| `--max-eval-memory-mb`        | `JL4_MAX_EVAL_MEMORY_MB`        | Per-evaluation allocation limit in MB                                                                                                                                                                                                         | `256`            |
| `--eval-timeout`              | `JL4_EVAL_TIMEOUT`              | Evaluation timeout in seconds                                                                                                                                                                                                                 | `60`             |
| `--compile-timeout`           | `JL4_COMPILE_TIMEOUT`           | Compilation timeout in seconds                                                                                                                                                                                                                | `60`             |
| `--max-ladder-nodes`          | `JL4_MAX_LADDER_NODES`          | Maximum ladder-diagram size, in IR nodes, that `query-plan` and `ladder` will build or serve (400 when exceeded)                                                                                                                              | `10000`          |
| `--ledger-store`              | `JL4_LEDGER_STORE`              | Instance-ledger store: `sqlite` (`ledger.sqlite3` under the store path, one process), `postgres` (several processes), `memory` (tests only). Checked at startup; opened on first use                                                          | `sqlite`         |
| `--ledger-postgres-url`       | `JL4_LEDGER_POSTGRES_URL`       | Connection string for `--ledger-store postgres`; needs a binary built with `cabal build -f postgres jl4-service`, and libpq                                                                                                                   | -                |
| `--ledger-allow-nondurable`   | `JL4_LEDGER_ALLOW_NONDURABLE`   | Allow `--ledger-store memory`, which loses every instance on restart                                                                                                                                                                          | `false`          |
| `--ledger-max-eval-memory-mb` | `JL4_LEDGER_MAX_EVAL_MEMORY_MB` | Allocation limit in MB of one instance-ledger request, in place of `--max-eval-memory-mb`: one append re-typechecks its contract and allocated about 2.1 GB on the dinner fixture, and 192 to 256 MB since the libraries are checked once     | `8192`           |
| `--ledger-mcp-write`          | `JL4_LEDGER_MCP_WRITE`          | Let an agent append over MCP: one `act-…` write tool per act the caller's party (the `X-L4-Party` header, a claim and not an authentication) may perform, listed on a deployment's own endpoint; off until who the caller is has been decided | `false`          |
| `--check-store`               | -                               | Do not serve: compile every deployment stored in the given directory, report, and exit (see [Checking a store before a rollout](#checking-a-store-before-a-rollout))                                                                          | -                |
| `--json`                      | -                               | With `--check-store`, print the report as one JSON document                                                                                                                                                                                   | `false`          |

Boolean env vars accept `1`, `true`, or `yes` (case-insensitive).

The service runs GHC's threaded runtime on every core of the machine (`-N`), and runs as many batch cases at once, across all batches, as there are cores.
To use fewer, pass runtime options on the command line, `jl4-service +RTS -N2 -RTS`, or in the environment, `GHCRTS=-N2`.

In a container, `-N` may count the host's cores rather than the container's CPU quota (`docker run --cpus`, a Kubernetes CPU limit); this is reasoned, not measured.
If it does, the service runs more batch cases at once than it has CPU for, and each case's clock counts the others' work again.
In a container with a CPU quota, set `+RTS -N<cpus> -RTS` or `GHCRTS=-N<cpus>` to the quota.
Each capability also costs memory: measured on 2026-10-02, the idle service used 106 MB at `-N10` and 59 MB at `-N1`, the same as on the non-threaded runtime the service used before.

### Listening on one address

By default the service accepts connections on every network interface of the machine, as it did before `--host` existed.
That is what a deployment that other machines call wants, and it is the default so that no deployment changes.
A service that only this machine should reach, such as a test, a probe or a local demo, should say so with `--host 127.0.0.1`: other machines then cannot connect to it.
The repository's own gate starts the service this way in `etc/probe-service-restart.mjs`, and starts a binary that has no `--host` without it, with a warning.

The value is handed to Warp's `setHost` as written, so `*` means every interface and anything else is an address or a host name to bind.
Prefer the literal address to a name.
Measured on macOS on 2026-11-26, `--host localhost` bound `[::1]`, the IPv6 loopback, and a request to `127.0.0.1` on that port got no answer.
A value that cannot be bound stops the service at start with the resolver's error.
`JL4_HOST=` with nothing after it counts as unset, so `JL4_HOST="$ADDRESS"` with `ADDRESS` unset leaves the service on every interface, as `--host "$ADDRESS"` did before it was refused.
`--host ""` is refused with a usage error, because an empty host reached Warp as every interface (measured with `lsof` on macOS on 2026-11-26), and a script that meant one address with `--host "$ADDRESS"` would have exposed the service on all of them when `ADDRESS` was unset.

In a container, leave the default.
A port published by the container runtime arrives on the container's own network interface and not on its loopback address, so `--host 127.0.0.1` there would make the service unreachable from outside; this is reasoned, not measured.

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
- **Evaluation memory**: Each evaluation is limited to `--max-eval-memory-mb` of GHC heap allocations via `setAllocationCounter`, on the thread that evaluates: the calling thread on the direct path, and on the wrapper path the thread the evaluator runs on for the module and for each module it imports (see [What the limits do not cover yet](#what-the-limits-do-not-cover-yet)). The limit covers finishing the answer as well as evaluating it, so a trace counts: a traced single evaluation allocates the trace as well, and a call that fits without `?trace=full` can pass the limit with it (a 1,000-step recursion allocated 6.7 MB untraced and 79 MB traced, measured on 2026-10-07). A batch does not write the reasoning tree, so its cases are not charged for building it; but a traced batch case still pays for recording the trace, and without `graphviz=true` the batch writes nothing from it (measured on 2026-10-07: a 1,000-step case was answered at 40 MB and stopped at 38 MB with `?trace=full`, and needs about 7 MB without it). That waste was there before the limits forced the response. Returns `500` on limit exceeded; in a batch, the case that exceeds it carries `@error` and `"@limit": "memory"` instead, and the batch is still a `200` (see [When a case reaches a limit](#when-a-case-reaches-a-limit)). The counter belongs to the evaluation's own thread, so nothing else running at the same time counts against it.
- **Evaluation timeout**: Each evaluation is limited to `--eval-timeout` seconds. Returns `500` on timeout; in a batch, the case that times out carries `@error` and `"@limit": "time"` instead. The limit is on wall-clock time, so it counts any other work sharing the evaluation's core. Batch cases, counting every batch in flight, never run more at once than there are cores, so batch cases do not slow each other down by sharing a core. A batch case's clock still counts the garbage collector's pauses, which every running evaluation shares, and any of the work that takes no slot (single evaluations, MCP calls, compiles, query plans, ladder and state-graph rendering, response encoding) that is sharing its core at the time.
- **Query plan timeout**: A query plan request has one `--eval-timeout` for all its work: drawing the rule, building its decision diagram and computing the plan. It answers `500` with `Query plan timed out` when the time runs out.
  The drawing and the diagram are kept, so later requests need not make them again; a request whose time runs out while the rule is still being drawn says so with its own message.
  A plan has no memory limit.
- **Compilation timeout**: Bundle compilation is limited to `--compile-timeout` seconds, whether it is a deploy or a deployment being loaded from the store at startup. The limit is on wall-clock time.
- **Compilation memory**: `--max-compile-memory-mb` sets a GHC allocation counter on the thread that compiles. Measured with 8 MB and with 2048 MB, at deploy (a large example file) and at restart (a store of 110 deployments), and again on a store of 105 deployments with values from 8 MB to 2 GB, at deploy and at restart, it stopped no compile: every deployment still compiled. Do not rely on it to stop a large compile.
  Until smucclaw/l4-ide#1131 was fixed, a deploy also left the limit on after its compile, on the thread that goes on to save the bundle and register the deployment, where only the metadata-cache write has a handler of its own.
  A limit too small for that work stopped the job somewhere after its compile, and the update stayed `compiling`; in the runs measured, nothing was logged after `Compilation complete`, and depending on where the job stopped, the bundle could already have been saved to the store.
  A synthetic bundle of sixty rules was stopped that way at 1 MB and 2 MB and applied at 4 MB (measured 2026-12-02 with a calibration version of `CompileLimitSpec`).
  The limit is now lifted when the compile ends, at deploy as it already was when a deployment is loaded from the store.
- **Zip size**: Upload rejected with `400` if larger than `--max-zip-size`.
- **File count**: Upload rejected with `400` if zip contains more than `--max-file-count` entries.
- **Deployment count**: New deployment rejected with `400` if `--max-deployments` is reached.
- **Ladder size**: `query-plan` and `ladder` return `400` if the decision's ladder diagram exceeds `--max-ladder-nodes`. This bounds a _response_, not a runtime, which is why no timeout covers it on `ladder`. A rule is drawn as it is written, so its ladder is mostly as large as its text, but each row of an `IF`, a `BRANCH` or a `CONSIDER` is drawn with the conditions of the rows before it: a `BRANCH` of a hundred rows is past the default, and a condition that is itself an `IF` is drawn twice. The default is far above any diagram a person could read and far below the pathological cases; raise it if a legitimate model meets it. The check short-circuits, so an oversized decision is refused in milliseconds rather than measured at length.
- **Query plan size**: `query-plan` returns `400` if working out which conditions settle the answer takes a decision diagram past a fixed limit on its size or on the steps of building it. That can happen to a rule whose ladder is small, when it names its conditions in an unlucky order; `ladder` still draws it. Split the decision into named sub-decisions to get a plan.

### What the limits do not cover yet

Three gaps listed here until 2026-10-07 are closed: the memory limit on the wrapper path (smucclaw/l4-ide#1018), arithmetic left unfinished by the evaluator (#1019), and a limit hit inside an imported value (#1020).
What is still outside the limits:

- **On the wrapper path the memory limit applies to each module separately.** The evaluator runs the module you call, and each module it imports, as separate build tasks on separate threads, and each thread gets the whole `--max-eval-memory-mb`. A call that imports modules can therefore allocate up to that limit once per module before it is stopped. The time limit is not split this way: it covers the whole call. The direct path has one thread and so one limit.
- **`X-Eval-Alloc-Bytes` counts the calling thread only.** On the wrapper path that is not where the evaluating happens, so the header understates what the call allocated: measured on 2026-10-07, a wrapper-path call that spent 1.2 s evaluating reported 29,520 bytes.
- **Turning the answer into JSON text is outside both limits.** The answer is fully computed inside them, but writing it out happens after. That work grows with the size of the answer, not with how it was reached; it has not been measured separately, but the largest answer tried, 400 KB of digits, came back whole in 0.76 s end to end under a 1-second limit.
- **A limit that stops a very deep recursion answers a little late.** Before it answers, the evaluator makes the values it was part-way through usable again, and that cannot be cut short. It costs about 0.2 µs for each frame of the evaluator's own stack, and the evaluator stops at 1,000,000 frames. A frame is not a level of recursion: a non-tail recursion such as `sum to` takes about 2.2 frames a level (measured on 2026-10-07, `sum to 400000` answers and `sum to 500000` is refused for exceeding 1,000,000). So the cost is at most about a quarter of a second, and only for a recursion some 450,000 levels deep. Measured with a 1-second limit and a call of `sum to 900000`, which the limit stops before it finishes, the answer came back after 1.12 to 1.27 s, where before it came back after 1.00 to 1.09 s.

## Checking a store before a rollout

A restart compiles every stored deployment with the binary that is starting (see [Persistence](#persistence)). A new binary can therefore refuse a deployment that the old one served: its sources type-check differently under the new compiler, a library it imports has changed, or it no longer fits the compile limits. That is found only once the new binary is serving, as a deployment that is `failed`.
A restart can also take a deployment and lose part of it: it leaves out a function that the new binary refuses, and it serves a function that reads a name the new binary's library no longer has, although each call that needs the name is an error.

`jl4-service --check-store DIR` runs that compile first, with the new binary and the store it is about to serve.
It compiles every deployment in `DIR` the way a restart does, under the same `--compile-timeout` and `--max-compile-memory-mb`, and no more at once than a restart compiles (one per capability).
It prints one line for each deployment and a summary, and exits.
It starts no server, and it writes nothing to `DIR`: it does not create the directory, clean up a stale `<id>.tmp` directory, backfill a `metadata.json`, or save a metadata cache.
The log goes to stderr, so stdout holds the report alone. `--store-path` is not read in this mode: the directory is the argument.

```
$ jl4-service --check-store /var/lib/jl4-service/store --compile-timeout 120
sales-rules	ok	3 functions
claims-pilot	failed	Compilation timed out or exceeded memory limit
travel-policy	failed	I found a problem while checking the definition of `is big`: There are multiple definitions for the identifier `__GT__` and I do not have sufficient information to make a choice between them. The options are: ...
3 deployments: 1 ok, 2 failed
```

Each line is the deployment's id, `ok` or `failed`, and then the number of functions it publishes or the error, separated by tabs. An error that spans lines is joined onto one. A deployment is `failed` when a restart would register it as failed: its sources do not parse or type-check, the compiler raises an error (inputs whose names collide once sanitised), its `metadata.json` does not decode, or it does not compile within the limits.
It is `failed` too when it compiles and one of two things in it that worked before may stop working.

**A function that was served before is not served now**, because the new binary refuses it, because the files no longer publish it, or because a function of the same name in another file would answer instead.
What was served before is what `metadata-cache.json` lists (see [Persistence](#persistence)), so it is what the binary that compiled the store last served.
Without a cache that can be read, a function that is refused now is a failure, and the line says that it is not recorded whether it was served before.

**A name is read and never declared**, and a function or a contract needs it.
A function that the report names may fail: some of its calls do, or all, or, with an imported file, perhaps none.
In the file of the function, it is one with a call that reads the name.
In a file that it imports, it is one that reads any name of that file, or that has an input whose type has a part from that file, because a file that reads such a name is not evaluated for the files that import it.
Whether the function looks at such an input is not worked out: a guess that missed one would call a deployment `ok` that is not.
The instance ledger is stricter in one case and less strict in the other: it runs no contract of a file that reads such a name, and with an imported file it stops only where a contract needs the name itself.
The cache can show that the name was not declared before either, and then nothing is lost, and it does not fail the check.
It can show that only for a name in a file with a published function, and only if the name stands for a value and not for a function; otherwise the deployment is `failed`, and the line says that it is not recorded.

```
two	failed	1 function. `second` was served before and is refused now: ...
fees	failed	2 functions. `base fee` is read in fees.l4 and never declared, so it has no value, even when the call gives it one. Declare it in fees.l4 and deploy again. A call of `fee` may fail, because it can need the name. That was not so before.
```

What was broken before, and a name that nothing needs, is a note at the end of the line, and the deployment is `ok`.
Which functions need a name is read from the text of the rules, so a function is named even if only some of its calls need the name.
What fails a check, and what is only a note, was decided by Claude 2027-01-02, pending Meng's review.

With `--json` the report is one JSON document instead, with each error as it is:

```json
{
  "store": "/var/lib/jl4-service/store",
  "deployments": [
    {
      "id": "sales-rules",
      "status": "ok",
      "functions": 3,
      "error": null,
      "importsBelowHeading": [],
      "bundleCbor": { "present": false, "writtenBy": null },
      "functionsNotServed": [],
      "undeclaredNames": []
    }
  ],
  "summary": { "total": 1, "ok": 1, "failed": 0 }
}
```

`status` is the verdict.
A deployment that compiles and is `failed` has its number of `functions` and an `error` that says what would stop working.
`functionsNotServed` is an array of `{ "name", "file", "reasons", "servedBefore", "answeredBy" }`.
`reasons` is empty for a function that is not refused, `servedBefore` is `null` when there is no cache, and `answeredBy` is the `{ "name", "file" }` of another function that a call by that name would now get, or `null`.
An entry fails the check unless its `servedBefore` is `false`.
`undeclaredNames` is an array of `{ "name", "file", "reason", "functions", "contracts", "undeclaredBefore", "failsCheck" }`: the functions and the contracts are those that need the name, and `undeclaredBefore` is `null` when the cache cannot tell.
Both arrays are empty for a deployment that does not compile.

The exit status is `0` when no deployment is `failed` (a store with none is `0 deployments`), `1` when any is, and `2` when the check could not be made: the directory is not there or cannot be read, or the command line is wrong. A script can therefore stop a rollout on anything but `0`, and tell a failed deployment from a failed check.

An `IMPORT` below a `§` heading is not read, and a new deploy of a bundle that holds one is refused (`import/under-heading`).
A restart compiles a stored deployment that holds one as it is, with a warning in the log, and the check does the same, so such a deployment is `ok`.
The report names each such `IMPORT`, so that the `ok` is not read as saying that a new deploy of the same files would be accepted.
The text line goes on after the function count with how many there are and where, by file, line and module, for example `; 1 IMPORT below a § heading, not read, which a new deploy would refuse: rules.l4 line 7 (rates)`.
In the JSON, `importsBelowHeading` is an array of `{ "file", "line", "module" }`, empty when there are none (`line` is `null` if the line is not known).
The list is made for a deployment that fails for another reason too, except that a file that does not parse is passed over, since what its `IMPORT`s are cannot be read; the compile reports that file.

A `bundle.cbor` that an older build left beside a deployment's sources is not read, and the check does not touch it. The report says `bundle.cbor present, written by an unknown build` for such a deployment, because nothing in the file says which build wrote it.

The check compiles; it does not evaluate. A deployment that is `ok` can still answer a call differently under a new binary.
Three things that can be lost are not found ([legalese/l4-ide#1774](https://github.com/legalese/l4-ide/issues/1774)): a contract that the new binary's ledger no longer starts, for a reason other than such a name; a contract that is no rule by itself, such as a field of a record or one written out in the request; and an input whose type has changed, so that a request which was right before is refused.
It does not try the instances that the ledger keeps either: one whose contract still compiles can stand differently under a new binary, or have no position any more ([legalese/l4-ide#1633](https://github.com/legalese/l4-ide/issues/1633)).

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

A deploy writes into a temporary directory of its own, `{id}.{random UUID}.tmp`, and then renames it into place.
A name that ends in `.tmp` is never a deployment.
On startup the service removes a `.tmp` directory left by an interrupted deploy, but only once it was last modified more than twice `--compile-timeout` plus five minutes ago, and at least ten minutes ago.
So several jl4-service processes can share one store directory without one removing a deploy that another is still writing.

On startup, the service scans the store directory and compiles every deployment from its stored sources, the way a deploy compiles them and under the same limits (see Resource Limits), as many at once as it has capabilities (one per core unless `+RTS -N` says otherwise). A timeout counts wall-clock time, and a compile starts only when one of those places is free, so a deployment is not failed for waiting its turn. Unless `--lazy-load` is set, the service opens its port only after every deployment has loaded, so a store of k deployments that each time out delays the port by about k times `--compile-timeout`, divided by the number that compile at once. A deployment that does not finish in `--compile-timeout` stays `failed` until it is redeployed or the service restarts (a PUT to a failed deployment is not checked for compatibility, as before). Nothing is kept from the compile that made the deployment, so a restart serves what a deploy of those sources would serve, with one exception: an `IMPORT` below a `§` heading. A new deploy is refused for one (`import/under-heading`), but a deployment stored by an earlier build that holds one is compiled as it is, without that error, and the log has a warning for each such `IMPORT` that names the deployment, the file, the line and the module. The `IMPORT` is not read either way, so the deployment answers as it did. A deployment whose stored sources no longer parse or type-check for any other reason (a file was edited on disk, or the service's checks changed) is `failed`, with the errors a deploy of them would be rejected with; the log has a warning that names the file and prints the errors, and the other deployments load as usual. A `bundle.cbor` that an earlier version of the service left beside the sources is not read and not touched; it is safe to delete. With `--lazy-load`, deployments are registered as pending and compiled on first evaluation or function access (with a 2-second optimistic timeout). A `PUT` or `POST` to a pending deployment compiles it first, from its stored sources, so the compatibility gate and the version bump compare the new bundle with what this build compiles the old one to, as an eager start does, and not with the metadata an earlier build cached; if the old sources no longer compile, the deployment is failed, as an eager start would leave it, and the gate skips it. File browsing (`list_files`, `read_file`, `search_identifier`, `search_text`) reads directly from disk and works immediately regardless of compilation state.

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
- **LoggingSpec** -- Log lines stay whole when many threads log at once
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
    Ledger.hs               -- Instance-ledger routes: /deployments/{id}/instances/...
    Ledger/Mcp.hs           -- The ledger's MCP tools (what-may-I-do-now; the act-* write tools when on), registered in front of McpServer
    Ledger/Service.hs       -- The ledger as the service holds it: store opened on first use, clock, limits, slots
    Ledger/Store/           -- The ledger's stores: sqlite (the default), Postgres, in-memory (tests)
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
