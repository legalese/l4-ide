# jl4-service result encoding, wrapper answers, and per-id deployment dedup (as built)

As built on unstable at 73a953821 (the encoding and the dedup), 9c56c0ead (the wrapper answers) and 35d7b63b3 (the batch response). Source spec: none. Differences from the source spec: not applicable.

Scope: the two jl4-service hunks of PR #162 (`632366e63c`, branch `feat/regcf-projections`), from its commit `a9caf2f69`; the answer side of PR #562 (`9c56c0ead`, branch `fix/service-wrapper-unbox`), from its commits `eba40d689` and `079d6a616`; and, of #549 (`35d7b63b3`), only the batch endpoint returning an errored case with its `@error`.
The rest of #162 is Reg CF projection work (state graph, BPMN/DMN exporters, corpus, figures); its `StateGraph.hs` and `Syntax.hs` hunks are separate changes on unstable, and its backends and the Reg CF subject are not carried.
#562 was written on unstable and then merged with #549 (presumption and defaults, `35d7b63b3`), which rewrote how the wrapper reads a request; #549 is not on main.
This change keeps main's request handling and carries #562's handling of the wrapper's answer.

## What it does

- A function result that is a constructor is returned under the name the service's own `returnSchema` declares, without L4 source quoting: an enum value named with spaces comes back as `financial statements reviewed …`, not backtick-quoted.
- `NOTHING` is returned as JSON `null`, and `JUST x` as the encoding of `x`.
  Both are recognised by their uniques, so a rule's own constructor called `Nothing` or `Just` is an ordinary answer.
- A request evaluated through the generated wrapper is answered exactly as the direct path answers it: a `MAYBE` answer of `NOTHING` is `null`, and a one-element list stays a list.
- When the wrapper cannot call the function, the request is rejected with a message that names the input: a required input that is absent gets the direct path's message (`Parameter 'n': missing required parameter`, or `ASSUME 'n': …`), and a required `DATE`, `TIME` or `DATETIME` string that does not parse is quoted (`Parameter 'end date': could not read "garbage" as a DATE`).
  Before, main answered such a request 200 with the string `"NOTHING"`, as if the rule had.
- Deploying a bundle whose sources equal an existing deployment's, under a different id, now creates that deployment; before, the service answered "ready" naming the other deployment and created nothing.
  An upload with no id gets a fresh UUID, so it is never matched either: each one creates a new deployment, where main answered "ready" with the existing one whose sources matched.
  So a client that redeploys in a loop without an id now gains a deployment per upload, up to `--max-deployments` (default 1024); the README says so.
  The answer named the other deployment and carried its metadata: its functions and their schemas, its files and their exports, and its description.
- A batch case that fails comes back in `cases` with its `@id` and, as `@error`, the message its evaluation stopped with (`prettyEvaluatorError`), and is still counted in `casesIgnored`; before, it was left out of `cases` and only counted.
  The message can differ from the single-case endpoint's for the same input, since a batch case with a `null` takes the wrapper and a single request does not.
  A case that reaches `--eval-timeout` or `--max-eval-memory-mb` still fails the whole batch with `500`; unstable returns it with `@error` and `@limit`, from `0765fef5d` and `a09544dd6`, later commits of #549 that need its `EvalLimits` module and the threaded RTS, and are not carried.
  Because main runs every case of a batch at once on the non-threaded RTS, each case's clock counts its siblings' work: 40 cases of a rule that answers one request in about 0.12 s fail the batch at `--eval-timeout 3`, and 10 answer (measured 2026-10-07 on this branch's build).
  This is the batch-response piece of #549 (`35d7b63b3`) and nothing else from it.
  A case that refuses comes back with its `@id` and, as `@refused`, the reason as a string (`main` writes the object `{"kind": "refused", "reason": …}`), and is counted in `casesProcessed`, not in `casesIgnored`.
  Main has no defaults, so no `@presumed`.
- A refusal is an answer at every door of a decision of this service (`/evaluation`, batch, the MCP decision tools and their tasks), and each of those writes it with the reason its rule gave.
  The instance ledger is the one exception.
  Decided by Claude 2026-12-23, pending Meng's review: an act whose guard reaches a `REFUSE` answers `503` `unknown`, as a write that did not happen.
  Ruled by Meng 2026-11-02, on the second review of #762: a refusal is an answer at every door, so that an org-wide MCP client and a request log do not count it as a failed call.
  `main` has followed the ruling since then; this tree followed it from the change that closes legalese/l4-ide#1208, which had been resolved away at the sync of 2026-12-04 (`7cf530e119`).
  A refusal is told from another error by its tag, `Refused`, and by `contents.tag`, `EvaluatorRefused`.
  A single request answers it with a `200` whose body is `{"tag": "Refused", "contents": {"tag": "EvaluatorRefused", "contents": <reason>, "presumed": […]}, "report": "default"}`.
  `SimpleResponse`'s `ToJSON` (`jl4-service/src/Types.hs`) tags an `EvaluatorRefused` `Refused` and any other `SimpleError` `Error`, and `evalFunctionHandler` (`jl4-service/src/DataPlane.hs`) answers a refusal and throws `throwEvalError`'s `422` only for another error.
  `Backend/Api.hs` keeps the reason a string under `contents` and puts the defaults it rests on in `presumed`.
  `SimpleResponse`'s `FromJSON` reads a body tagged `Refused`, and one tagged `Error` with a refusal in it, as a `SimpleError`, so a refusal written before the change is still read, and is written back tagged `Refused`.
  A batch case carries the reason, a string, as `@refused` (`CaseRefused`, `jl4-service/src/Types.hs`), in a `200` that counts it in `casesProcessed`; it was an answer before.
  An MCP tool call answers it without `isError`, with that body as its text: `mcpOutcome` (`jl4-service/src/McpServer.hs`) gives `ToolRefused` for an `EvaluatorRefused` and `ToolFailed` for any other error, and `evalResultToToolPayload` writes `isError` only for `ToolFailed`.
  That text still has the tool's spelling of input names put into it, in the reason and in `presumed`, as an error's text has: a reason that names the input `age in years` reaches an MCP client as `age-in-years`, because `evalResultToToolPayload` runs `sanitizeFieldNamesInText` over a refusal's text as it did when a refusal was an error result (measured by an example, "still puts the tool's spelling of an input's name into a refusal's reason over MCP", below).
  `main` keeps the reason word for word; that is one of the four differences that #1208 lists and this change leaves alone.
  A task, with which the service answers an MCP tool call from a client that asks for one while the deployment is still compiling, has as its result what the same call made at once answers, a result with no `isError` for a refusal: `runEvalWorker` evaluates the call with `runMcpEvaluationIO` and stores `evalResultToToolPayload`'s result.
  The OpenAPI document gives the evaluation's `200` as a `oneOf` of `EvaluationAnswer` and `EvaluationRefusal`, with a discriminator on `tag` that maps `SimpleResponse`, `TraceResponse` and `GraphVizResponse` to the first and `Refused` to the second (`buildComponents`, `jl4-service/src/OpenApiDoc.hs`); the deployment's document and the organisation's both have it.
  The document does not list the `422`, and did not before.
  A `422` is only an evaluation that stops with an error.
  The query plan does not answer a refusal: it declines a rule that may refuse with a `400` and `"kind": "declined"` (`specs/as-built/refuse.md`; `specs/todo/IMPLICIT-PROPS-DESIGN.md` §11.9.6).
  The instance ledger answers an act whose guard reaches a `REFUSE` with `503`, `"result": "unknown"`, `applied` false and `Retry-After: 1`, the refusal's text in `because`, and was not changed: it is a write that did not happen, which a client that reads the status alone must not take for one that did (see the comment on `refusingGuardSpec`, `jl4-service/test/LedgerRoutesSpec.hs`).
  `unknown` is also what the ledger calls an evaluator error or a timeout in the replay, so it is `because`, which for a refusal holds `The model refuses to answer:` and the reason, that tells them apart.
  Two doors used to read some inputs differently: the MCP tool dropped an input named `startTime`, `events` or `arguments`, and the evaluation endpoint took a function with inputs named `startTime` and `events` for a contract rule. Both went with the contract path (2026-12-02), since contract rules cannot be deployed, so every door now reads such an input as any other.

## Where it lives

- `jl4-service/src/Backend/Jl4.hs`, with this change: `valueToFnLiteral` (`:1106`) recognises `NOTHING` (`:1170`) and `JUST` (`:1183`) by unique, and uses `constructorText` for nullary and applied constructors (`:1173`, `:1186`); `constructorText = rawNameToText . rawName . getActual` (`:1216-1217`).
- `jl4-service/src/Backend/Jl4.hs`, with this change: `handleEvalResult` opens the wrapper's envelope by unique (`openEnvelope`) and hands the answer to `handleEvalResultDirect`; `wrapperDeclined` builds the rejection. The comment above `handleEvalResult` says why a top-level `null` is answered with 200 rather than rejected, as the old handler did.
- `jl4-service/src/Backend/CodeGen.hs`, with this change: `GeneratedCode` carries `answerShape` (`AnswerShape`, `:96`) and `requiredInputs` (`RequiredInput`, `:105`), computed by `isRequiredInput` and `requiredInputsOf` (`:116`, `:120`); they replace `decodeFailedSentinel`, which nothing read.
- `jl4-core/src/L4/EvaluateLazy/Machine.hs`, with this change: exports `parseDateText`, `parseTimeText` and `parseDatetimeText`, the parsers of `TODATE`, `TOTIME` and `TODATETIME`, for `wrapperDeclined` (from #570, `a982e3060`, on unstable; card Z1b removed `parseDatetimeText`, and a DATETIME is read by `readDatetimeText`).
- `jl4-service/src/ControlPlane.hs:175`, with this change: `postDeploymentHandler`'s shortcut for already-deployed sources looks up the requested id (`Map.lookup deployId`) and compares its version, where main scanned the registry for any deployment with the same version.
- `jl4-service/src/DataPlane.hs`, with this change: the batch handler's `outputCase`; `CaseOutcome` and the `@error` and `@refused` keys in `jl4-service/src/Types.hs`.

## Behaviour and rules

- Constructor names come from `getActual`, matching `L4.FunctionSchema`, so values and the declared enum agree by construction.
- `TRUE` and `FALSE` (any casing) are still JSON booleans; other nullary constructors are strings.
- A record constructor still becomes an object keyed by field names when the entity info has them.
- The code comment on the `JUST` unwrapping names `L4.Evaluate.ValueLazyJSON`, the module that serves `l4 batch --json` and that reaches main with #817, which puts the sentence back (`jl4-service/src/Backend/Jl4.hs:2255` on this tree).
  The change this page describes dropped the sentence while the module was not on main.
- The wrapper answers `JUST answer`, or `NOTHING` without calling the function when a required input (one that is neither a `BOOLEAN` nor a `MAYBE`) is absent or is a temporal string its `TODATE`, `TOTIME` or `TODATETIME` rejects.
  A function with no inputs gets a bare `#EVAL` with no envelope (`Bare`).
- Absent means left out, `null` or `{}`. When an input is absent, the first absent required input in the wrapper's unwrapping order (rule `GIVEN`s, then `ASSUME`s) is named, even if the wrapper stopped earlier at a string it could not parse.
- Otherwise the required temporal string the wrapper's own parser rejects is quoted; when several are rejected, the message names them all, without quoting.
  The check uses the parsers `TODATE`, `TOTIME` and `TODATETIME` use, so a string the wrapper read is never blamed: with `"2026/01/31"` and `"2026-02-30"`, the second is named.
  #562 checked with the service's own ISO parsers (`parseIsoDate` and its siblings), which accept `2026-02-30` and reject `2026/01/31`; #570 (`a982e3060`) fixed that on unstable, and this change carries it.
- A value of the wrong JSON type is not a decline: JSONDECODE stops with its own error (`Expected JSON number but got: "abc"`; main wrote the value in Haskell's notation, `String "abc"`).
  JSONDECODE answers `LEFT`, which the wrapper also turns into `NOTHING`, only when the JSON text does not parse (`decodeJsonToValueTyped`, `jl4-core/src/L4/EvaluateLazy/Machine.hs:1373-1377`); the service writes that text itself.
- A `MAYBE (MAYBE x)` answer cannot tell `NOTHING` from `JUST NOTHING`: both are `null`. Main answered `"NOTHING"` and `{"JUST": ["NOTHING"]}`.
- The dedup shortcut is keyed on content hash AND requested id.
  Unstable at 9c56c0ead has the same condition (`jl4-service/src/ControlPlane.hs:178 @ 9c56c0ead`) and also gives an id-less upload a fresh UUID, so it behaves the same; legalese/l4-ide#574 corrects its README line on duplicate detection, which described the content-only match, and adds the same test.
- A top-level `null` on the wrapper path is an answer (`NOTHING` or `JUST NOTHING`), answered 200 as on the direct path; main's old wrapper handler rejected any top-level unknown with a 422.
  Neither path can produce the evaluator's `Omitted` truncation marker at the top level: `nf` starts at depth `maximumStackSize` (200) and marks `Omitted` only below 0, and the rest of a list after the cells that the list length limit allows.
- A list answer is given whole, on the direct path, the wrapper path and in a batch alike, bare or inside another value, up to the list length limit of 100,000 elements for each list (legalese/l4-ide#1485, old smucclaw/l4-ide#1005; `L4.Evaluate.ReadBudget`, set for a request by `requestEvalConfig`).
  A cell of a list takes no level of the cells after it, so the length of a list is not counted against the nesting limit, and a list inside another has the whole limit to itself.
  Where a limit stops an answer, the call fails and names it: a single evaluation is a `422` and a batch case comes back with its `@error`, from `handleEvalResultDirect` and `nfToFnLiteral` (`jl4-service/src/Backend/Jl4.hs`).
  The nesting limit is 200 levels, each constructor around a value one level, and the wrapper's `JUST` takes one of them (`evaluateModule` builds its `EvalConfig` with `requestEvalConfig` and does not set `answerInJust`, so the answer inside the wrapper's `JUST` is read one level in, where the direct path reads at 200).
  Before the change a list of more than 200 elements came back ending in two `null`s with status 200, one level sooner inside each constructor around it, and a refusal or a division by zero at the end of such a list was not reached.
  `main` sets `answerInJust = shape == WrappedInJust` for the wrapper (`jl4-service/src/Backend/Jl4.hs:1787` at `aabd6968d`) and reads at the same depth on every path.

## Tests and fixtures that pin it

- `jl4-service/test/IntegrationSpec.hs`, "answers on the direct and wrapper paths (smucclaw/l4-ide#1003)": `wireCases`, 35 requests against `wireProbeJL4` (`TestData.hs`), each answer shape on both paths; `trace=full` and batch on the wrapper path.
- The same block, "when the wrapper cannot call the function": an unreadable and a missing `DATE`; two `DATE`s where only the second is unreadable to `TODATE` (`twoDatesJL4`, from #570); a batch case the wrapper declines, returned with its `@error` and counted, which the direct path would have answered; a missing `ASSUME` on both paths (`declineLabelsJL4`); and a missing input of a deontic rule (`deonticRecordPartyJL4`).
- The same file, "batch evaluation", "returns a case that refuses as refused and processed, and every door carries the same refusal": one case that refuses and one that answers, in a batch, then the refusing input as a single request and as an MCP tool call: the batch case carries the reason as `@refused` and counts in `casesProcessed`, the single request is a `200` tagged `Refused` whose `contents` is the `EvaluatorRefused`, and the MCP result has no `isError` and its text is the single request's body.
- The same block, "answers an MCP tool called as a task, while its deployment compiles, as a call is answered, a refusal among them": the same rule, its deployment held compiling while a client that asks for a task calls the tool, then compiled; the task's result, polled with `tasks/get`, equals the result of the same call made at once, for a case that refuses and for one that answers.
- "reports a REFUSE as a refusal, not as an interpreter error": the single request is a `200` tagged `Refused`.
- "answers a refusal on the wrapper path as on the direct path: 200, tagged Refused", and "still puts the tool's spelling of an input's name into a refusal's reason over MCP, and not over REST", which pins the wording that #1208 leaves for a separate decision.
- "OpenAPI says that an evaluation's 200 may be a refusal, with a reason and no result", for the deployment's document and the organisation's: the evaluation's `200` is `EvaluationResponse`, a `oneOf` of `EvaluationAnswer` and `EvaluationRefusal` with the discriminator's mapping, the refusal's `contents` requires `tag`, `contents` and `presumed`, and the answer's requires `result`.
- `jl4-service/test/LedgerRoutesSpec.hs`, "an act whose guard reaches a REFUSE": the ledger's `503`, `unknown`, not applied, with the instance still at its opening.
- `jl4-service/test/WebMcpParitySpec.hs`, "returns a refusal as a tool result with no error, and an evaluation that stopped with an error as an error": the WebMCP script, run under `node` against a stub of `fetch`, marks `isError` for a `422` tagged `Error` and not for a `200` tagged `Refused` or `SimpleResponse`.
- `main` has, in the same file, "answers read to the same depth on every path": rules whose list answer ends in a `REFUSE` or a `1 DIVIDED BY 0`, as an element or as the rest, a rule that answers the first of those lists inside its own `JUST`, and one that answers it in a record inside a record, each called at the last length that reaches that end and at one past it, on the direct path, the wrapper path and in a batch.
  It is not in this tree: run here with its refusal expectations changed to this tree's, its direct-path examples pass, and its wrapper-path and batch examples fail for the reason above.
- `jl4-core/test/RefuseSpec.hs`, "is reached one element sooner inside any other constructor, when the caller says the answer is wrapped": with `answerInJust` set, an answer whose head is a constructor other than `JUST` is read as it is without the setting, its constructor taking a level, and a constructor inside it one more.
- `jl4-service/test/SchemaSpec.hs`: "writes a refused case as @id and @refused, and reads it back as a refusal" (`OutputCase`) and "a refusal in the place of an error": a refusal read as an `EvaluatorError` and written back as it was; a response that refused read and written back as it was; a refusal written tagged `Refused` and an error that is not one tagged `Error`; and a refusal tagged `Error`, as one was written before, read and written back tagged `Refused`.
  `main` has a third example for a refused case, `reads no case from an @refused whose kind is not "refused"`, which this tree has no use for: its `@refused` is the reason, a string, and not an object with a `kind`.
- `jl4-service/test/CodeGenSpec.hs`: a function with no inputs gets `Bare`, ordinary and deontic; `requiredInputs` leaves out `BOOLEAN` and `MAYBE` inputs, lists `GIVEN`s before `ASSUME`s, and marks a `DATE`.
- With `Jl4.hs`, `CodeGen.hs` and `CodeGenSpec.hs` as they are with the encoding change alone, 15 of these fail; as on main, 19 fail; with `Jl4.hs` checking dates with the service's ISO parsers instead of `TODATE`'s, only the two-`DATE` test fails.
- `jl4-service/test/IntegrationSpec.hs`, "skips recompiling identical sources only under the same id": a POST for `beta` with `alpha`'s bytes answers `beta`, `GET /deployments/beta` is then 200, and the same bytes posted again under `beta` answer `ready` with no `updateId`. With main's content-only match it fails at the first; with no shortcut at all, at the third.
- The same file, "batch, where null takes the wrapper" and "returns a batch case the wrapper declines with its `@error`": the errored case's `@id` and `@error`, and, in the second, the outcomes a client reads by decoding the body as a `BatchResponse`. With main's batch handler both fail; with `FromJSON OutputCase` ignoring `@error`, the second does.
- `jl4-service/test/SchemaSpec.hs`, "OutputCase": an errored case is written as `@id` and `@error`, an answered one as `@id` and its result, and both read back as written. With `@error` neither written nor read, the first and third fail.
- The jl4-mlir differential harness compares the WASM backend's results with these encodings; jl4-mlir's commit `598f60d28` (inside #190, on unstable) moved the WASM runtime to them.
  On main jl4-mlir still emits the old encodings, so with this change `jl4-mlir/scripts/parity-harness.mjs` reports those cells as differences.

## Limits on main with this change

Measured 2026-10-07 against jl4-service built from main 838c92ed4, run with `XDG_DATA_HOME` pointed at an empty directory (on a machine whose `~/.local/share/jl4/libraries` holds a newer prelude, the wrapper's `IMPORT prelude` resolves to it instead and fails to parse it). None of these is changed by this change, which touches only the answer side:

- On the wrapper path, a name the module gets by `IMPORT` is not found (measured with `prelude`'s `range`), so every function in a module that uses one fails with "I could not find a definition"; a function with a `BOOLEAN` input fails the same way, on the `fromMaybe` the generated wrapper uses to read it.
- On the wrapper path, a required `LIST OF NUMBER` input fails with a type error (the wrapper reads it as `LIST OF MAYBE OF NUMBER`), and so does a required `TIME` or `DATETIME` input (`TOTIME` and `TODATETIME` are applied to an already-typed value).
  So the `TIME` and `DATETIME` rejections above are not reached on main; the `DATE` one is.
  Since 2026-12-21, `jl4-service/src/Backend/MaybeLift.hs` reads an input's type itself, and lifts a `TIME` or `DATETIME` input, and a `MAYBE` of either or of `DATE`, to `MAYBE STRING`, as it lifts a `DATE`, so those requests are answered on the wrapper path.
  Since 2026-12-22 it wraps a `LIST` input as a whole and leaves its elements as the rule takes them, and `stringConversionFn`, now in the same module, converts only a `DATE`, `TIME` or `DATETIME` input and a `MAYBE` of one, so a required `LIST OF NUMBER`, `LIST OF DATE` or `LIST OF (MAYBE DATE)` input is answered there too.
  The dates in a list are read by `JSONDECODE`, and a `null` in a list whose elements are not `MAYBE` stops with its error (`Expected JSON number but got: null`).
- On the wrapper path, a function with a `MAYBE` input followed by another input fails with a parser error in the generated input record (measured with `MAYBE NUMBER` and `MAYBE DATE`).
- On the direct path, a `DATE` string that does not parse is not rejected: the rule receives the text (`date first` with `"garbage"` answers `"garbage"`).
- The published `returnSchema` gives a record's fields at the top level, without the constructor key the answer has, and a `MAYBE` as its inner type, without `null` (smucclaw/l4-ide#1010).
- On unstable, jl4-service-test answers such requests on the wrapper path ("MAYBE inputs on the wrapper path" in `jl4-service/test/IntegrationSpec.hs @ 9c56c0ead`); the fixes are in unstable's request handling, which this change does not carry.
