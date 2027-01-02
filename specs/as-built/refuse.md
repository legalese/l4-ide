# `REFUSE` and `#ASSERT REFUSED` (as built)

Status, 2026-12-26, after the sync of `main` into `unstable` (legalese/l4-ide#1121) and the change that carries QUESTIONS, option A (`specs/todo/IMPLICIT-PROPS-DESIGN.md` §11.9.6): partly a record of `main`, not of this tree.
This tree's query planners decline a rule that may refuse, as `main`'s do: `L4.Refusal` exports `planDecline` and `declineMessage`, jl4-query-plan has `L4.Decision.EditorQueryPlan`, and the service, the language server, the web editor and the REPL say why in one sentence.
`l4-agreement-test` and `Agreement/Registry.hs` are `main`'s, not here, so the sentences below on `l4-agreement-test` and on a table row that it checks describe `main`.
This tree has no `l4/ask` backend (`L4.Decision.Ask`), so there is no Interview planner here to decline; `AskModel` already shows a decline, for a backend that gives one.
As of 2026-12-23, with the change that closes legalese/l4-ide#1208, this tree's service answers a refusal as an answer at every door of a decision (`/evaluation`, batch, the MCP decision tools and their tasks), as `main`'s does.
The instance ledger is the one exception.
Decided by Claude 2026-12-23, pending Meng's review: an act whose guard reaches a `REFUSE` answers `503` `unknown`, as a write that did not happen.
The query plan is no longer an answer to a refusal at all: it declines a rule that may refuse, with `400`.

Scope: the expression `REFUSE "reason"`, the directive `#ASSERT REFUSED`, and what each surface does with a refusal.
The reference page, `doc/reference/control-flow/REFUSE.md`, tells users what they do; this record says where they live and what pins them.
The service's wire form of a refusal is described in `specs/as-built/service-wire-format.md`, and is summarised here only.
Code is cited by module and function, not by line.

## What it does

- `REFUSE "reason"` is an expression of any type that stops evaluation with the author's reason.
  A refusal is an outcome of its own: not a value, not an evaluation error, and not a fact a caller could supply.
- `#ASSERT REFUSED e` holds when `e` refuses, and `#ASSERT REFUSED e BECAUSE "reason"` when it refuses with exactly that reason.
- Core decides, for every directive, whether it answered, refused or stopped with an error, and every surface reports that outcome.
  A refusal is a warning, and neither a success nor a failure.
- Every query planner declines a rule that may refuse, with the reasons it may refuse with, in one sentence that core writes.

## Where it lives

- **Syntax.** `Refuse Anno (Expr n)` is an `Expr`, and `AssertRefused Anno (Expr n) (Maybe (Expr n))` a `Directive` (`L4.Syntax`).
  `REFUSE` is a keyword (`L4.Lexer`).
  The parser takes a string literal after `REFUSE` and after `BECAUSE`, and rejects a `BECAUSE` that starts a line not indented further than its `#ASSERT` (`L4.Parser`).
- **Types.** `L4.TypeCheck` checks the message against `STRING` and gives the `REFUSE` a fresh inference variable, which unifies with whatever type the context expects.
  The message and the `BECAUSE` each have a type error of their own that says a string literal is expected.
- **Evaluation.** A refusal is `RefusalException Refusal`, a top-level arm of `EvalException` (`L4.EvaluateLazy.Exceptions`), raised by `refuseWith` (`L4.EvaluateLazy.Machine`).
  `tryEval` is the only `try` over an `EvalException` in the machine, and it is used only at the directive boundary, so nothing in the language turns a refusal back into a value; the note on `refuseWith` states that as an invariant.
- **Outcomes.** `nfDirective` (`L4.EvaluateLazy`) builds each directive's `EvalDirectiveValue`: `Assertion AssertionOutcome`, which is `Holds`, `Fails`, `FailsBecause`, `Refused` or `Errored`, or `Reduction ReductionOutcome`, which is `Reduced`, `ReducedRefused` or `ReducedErrored`.
  `prettyRefusal` (`L4.EvaluateLazy.Exceptions`) writes "The model refuses to answer:" and the reason's lines, indented.
- **Severity and success.** `evalResultSeverity` and `evalResultSuccess` (`L4.Diagnostic`) give a refusal `DSWarning` and `Nothing`.
  The language server's diagnostics (`LSP.L4.Rules`), its Inspector (`LSP.L4.Inspector`) and the browser API (`L4.API`) take severity and success from them.
- **The marker.** `main` has `refusalMarker` and `parseRefusalMarker` (`L4.EvaluateLazy.Exceptions`), which write and read `{"kind": "refused", "reason": …}`, and its jl4-service writes a refusal with them at every door (`fa4870392d`); this tree has no `refusalMarker` (`grep -rn refusalMarker --include=*.hs` finds nothing).
  jl4-service here writes a refusal as `EvaluatorRefused` (`jl4-service/src/Backend/Api.hs:327-333`) for `/evaluation` and the MCP tools, and as `CaseRefused`, written as `@refused` (`jl4-service/src/Types.hs:636`), for `/evaluation/batch`.
- **The command line.** `L4.Cli.Run` writes `"kind": "refused"` for an `#EVAL`, and the reason under `"refused"` for an `#ASSERT`, in `l4 run --json`; `L4.Cli.Batch` gives a refusing row `"status": "refused"`.
- **Traces.** The text trace marks the step with `↯` and `refused:` and the reason (`printExceptionOrNF`, `printEvalExceptionShort` in `L4.EvaluateLazy.Trace`), and the DOT trace labels its node `↯ refused:` and the reason (`L4.EvaluateLazy.GraphViz2`).
- **The REPL.** `jl4-repl/app/Main.hs` prints `Refused:` and the reason.
- **Documents.** `L4.Nlg` writes a `REFUSE` as "the model refuses to answer:" and the reason in curly quotes; `L4.Nlg.Phrasebook` carries its Hebrew.
- **The query plan.** `L4.Refusal`: `refusalReasons` reads, from what is written and without evaluating, the reason of every `REFUSE` a definition may reach, following names through every module it is given; `planDecline` and `declineMessage` give a planner's decline and its sentence.
  The callers are jl4-service (`Backend.DecisionQueryPlan`, with the decline kept on each compiled function as `compiledDecline`), the language server (`LSP.L4.Actions`, `drawnDecline`, kept with the graph last drawn), the REPL, and the web editor's planner (`L4.Decision.EditorQueryPlan` in jl4-query-plan, which jl4-wasm's `QueryPlanWasm` exports to JavaScript); the ladder, in VS Code and the web editor, gives no verdict for a declined rule and shows the sentence instead (`LadderModel.setDeclined`), and the Wizard shows the sentence and asks nothing (`AskModel`), both in `ts-shared/l4-ladder-visualizer`.
- **Depth.** A directive reads a value to a fixed depth, 200 levels, and each list in it to a fixed length, 201 cells (200 are shown), or 100,000 for a caller that hands the answer on (`EvalConfig.readWholeAnswer`: `l4 batch`, `l4 list-exports`, `l4 run --json`, the service); the length of a list counts nothing against the depth (legalese/l4-ide#1485, `L4.Evaluate.ReadBudget`); an `#ASSERT REFUSED` whose value goes deeper or longer is "could not be evaluated", with the sentence in `L4.EvaluateLazy.Exceptions` for the depth and the one from `listCutUndecided` for the length.
  `answerInJust` (`EvalConfig`) makes a caller that asks for `JUST (f args)` read as deep as a directive that asks for `f args`.
  `l4 batch` sets it (`jl4/app/L4/Cli/Batch.hs:620`, at `0ceab5523b` plus this change); the service's wrapper does not (`answerInJust` does not occur in `jl4-service/src/Backend/Jl4.hs`), where `main`'s sets it (`jl4-service/src/Backend/Jl4.hs:1787` at `aabd6968d`).
- **The WASM backend.** `jl4-mlir`'s `L4.MLIR.Schema` marks a function that may refuse, by `refusalReasons`, unsupported, with `refuseUnsupportedReason`.

## Behaviour and rules

- `AND`, `OR` and `IF` evaluate left to right and stop when the answer is known, so a refusal they do not reach does not refuse: `FALSE AND r` is `FALSE`, `r AND FALSE` refuses, `TRUE OR r` is `TRUE`.
- `NOT`, `CONSIDER` and `IF` force their operand, so each refuses on a refusal; a `LET` that is not read does not.
- In `REFUSE "a" APPEND "b"`, `REFUSE` takes `"a"`; `REFUSE ("a" APPEND "b")` is a parse error and `REFUSE 42` a type error.
- `l4 run` exits `0` for a refusal, as for an answer, and `1` for an evaluation that stops with an error.
- A plain `#ASSERT` of an expression that refuses reports `assertion refused:` and the reason, at warning severity; in `l4 run --json` it is `"kind": "assertion"`, `"value": null`, and the reason under `"refused"`.
  `doc/check-l4-run-output.sh` fails on a `Result:` followed by a line that holds only `assertion refused:`, so `doc/test-docs.sh` fails on a documentation example with such an `#ASSERT`.
- An `#ASSERT REFUSED` reports `assertion satisfied`; `assertion failed: expected a refusal, but the expression produced a value`; `assertion failed: expected the refusal "…", got "…"`; or `assertion could not be evaluated:` and the cause, an evaluation error or the depth sentence.
- `l4 batch` reports a refusing row and goes on to the next.
- jl4-service answers a refusal as an answer at every door of a decision: `/evaluation` with `200` and `{"tag": "Refused", "contents": {"tag": "EvaluatorRefused", "contents": <reason>, "presumed": […]}, "report": "default"}`; an MCP tool call without `isError`, with that body as its text; `/evaluation/batch` with `@refused` for the case, the reason as a string, counted in `casesProcessed`; and the OpenAPI document gives the evaluation's `200` as a `oneOf` of an answer and a refusal, with a discriminator on `tag`.
  Code: `SimpleResponse`'s `ToJSON` and `FromJSON` (`jl4-service/src/Types.hs`), `evalFunctionHandler` and `throwEvalError` (`jl4-service/src/DataPlane.hs`), `mcpOutcome` and `evalResultToToolPayload` (`jl4-service/src/McpServer.hs`), `buildComponents` (`jl4-service/src/OpenApiDoc.hs`), and `EvaluatorRefused`'s `ToJSON` (`jl4-service/src/Backend/Api.hs`).
  A refusal is told from another error by its tag, `Refused`, and by `contents.tag`, `EvaluatorRefused` (`jl4-service/test/IntegrationSpec.hs`, "reports a REFUSE as a refusal, not as an interpreter error").
  A `422`, and a decision tool's `isError: true`, are for an error and never for a refusal: an evaluation that stops with an error, and, for `isError`, also a call the MCP door cannot honour and a task that failed.
  Ruled by Meng 2026-11-02: a refusal is an answer at every door, so that an org-wide MCP client and a request log do not count it as a failed call (the second review of #762).
  Until the change that closes #1208 a refusal here was a `422` tagged `Error` and an MCP result with `isError: true`, and the OpenAPI document gave the evaluation's `200` one `EvaluationResponse` object with no `oneOf` and no discriminator; `main` had changed them on 2026-11-02 and 2026-11-03 (`453876057e`, `37edf97eb2`), and the sync of `main` into `unstable` on 2026-12-04 (`7cf530e119`) resolved that code away.
  The query plan was not changed by that change; it answered `200` with `"verdict": "Refused"` until QUESTIONS, option A, below.
  The instance ledger was not changed, and is the exception to "at every door": it answers an act whose guard reaches a `REFUSE` with `503`, `unknown`, `applied` false and `Retry-After: 1`, with the refusal's text in `because` (`specs/as-built/service-wire-format.md`).
  Decided by Claude 2026-12-23, pending Meng's review: an act whose guard reaches a `REFUSE` answers `503` `unknown`, as a write that did not happen.
  Three differences from `main` that #1208 lists are left for a separate decision and remain: the MCP door rewrites input names in a refusal's reason (`main` keeps it word for word), the service's wrapper does not set `answerInJust`, and its query plan does not take `?route=true`.
- A query planner declines a rule whose `refusalReasons` is not empty, whatever inputs it is given.
  The service answers `400` with `"kind": "declined"`, the `rule`, its `reasons` and `declineMessage`'s sentence, `No query plan for <rule>: it may refuse to answer, with the reason "…".`
  It declines in the plan handler and not where the cache that a plan is built from is made, so a ladder fetched first does not change the answer; and it declines before it asks for that cache, so a declined rule that does not return a `BOOLEAN` is told why, and not that it cannot be drawn (`queryPlanHandler'` in `jl4-service/src/DataPlane.hs`).
  `GET .../ladder` is not declined: the cache of such a rule holds the ordinary drawing, of the rule as it is written, and the route serves it.
  The drawing names the boxes that evaluation can only refuse at, with their reasons (`funDecl.refusals`), so that no viewer asks about one (decided by Claude 2027-01-02, pending Meng's review; legalese/l4-ide#1640).
  Decided by Claude 2026-12-26, pending Meng's review: only the plan route declines, because Meng's ruling is about the question list and not the picture.
  `main` keeps its own way: its service has no separate ladder route, the ladder comes inside the plan answer, and that answer declines, so a declined rule has no picture on `main`'s service and has one here.
  In VS Code and the web editor the ladder of a declined rule is drawn, gives no verdict and counts no questions, and the sentence is written under the bar.
- **What QUESTIONS, option A left in the tree.** The case-by-case planner that marked a refusing leaf `BRefuse` and answered `"verdict": "Refused"` with the reasons under `"refusal"` is unreachable from every planner, because a rule with a refusing leaf has a reason in `refusalReasons` and is declined.
  It is kept for the tests that name it, for a measurement program, and so that `l4 verify` stays total.
  `BooleanDecisionQuerySpec` ("BRefuse") and `QueryPlanSpec` ("a refusal", which plans from a ladder of its own with `LSP.L4.Viz.QueryPlan.queryPlanFromLadder`) pin it as a function.
  `jl4/measure/M3Measure.hs` matches `BRefuse` and plans from its own ladder, and does not decline, which is right for a measurement.
  `l4 verify` matches `BRefuse` in `LSP.L4.Analysis.Verify` and never builds one.
  The ladder's drawing still computes `L4.Refusal.alwaysRefusing` (`L4.Viz.Ladder`, `LSP.L4.Viz.Ladder`) and records the refusing leaves it finds.
  Both drawings send that record as `funDecl.refusals`, less the leaves that are not drawn.
  The service and the language server also give the drawing the definitions of the imports that always refuse (`alwaysRefusingGiven`), so that `TBD` is recorded; `l4 coverage` and the web editor do not.
  Its other readers (`getRefusingAtoms`) are the service's cache builder, the web editor's planner and `LSP.L4.Viz.QueryPlan.buildQueryPlanCache`.
  The cache builder fills it for a declined rule that its ladder route draws, and builds no plan from it.
  `buildQueryPlanCache` is also called by the coverage report (`jl4/app/L4/Cli/CoverageEngine.hs`), for atom ids only.
  Removing all of it is possible and outside this port.
  The ruling, with its conditions and Meng's note, is in `specs/todo/IMPLICIT-PROPS-DESIGN.md` §11.9.6.

## Tests and fixtures that pin it

- **jl4-core-test.** `RefuseSpec` ("REFUSE": the keyword, the grammar and the type rule); `MayRefuseSpec` ("the reasons a definition may refuse with", and "what a query planner answers for a rule that may refuse"); `RefusalReportSpec` ("reporting a refusal").
- **jl4-test.** The corpus files `ok/refuse.l4`, `ok/refuse-polymorphic.l4`, `ok/refuse-uncatchable.l4` and `ok/assert-refused-outcomes.l4`, the `not-ok/tc/` files `refuse-computed-message.l4`, `refuse-nonliteral.l4` and `assert-refused-*.l4`, with their goldens; `KeywordList` holds the editor highlighter's keyword list (`ts-shared/l4-highlight/src/tokens.ts`), `REFUSE` in it, to the lexer's.
- **l4-cli-test.** "l4 run on a directive that refuses", "l4 batch on a row that refuses", "the REPL on an expression that refuses", "the query planners on a rule that may refuse", "l4 run and l4 batch read a long list answer to the same depth", and the refusal cases of "l4 trace", over the fixtures `jl4/tests-cli/fixtures/refuse-*` and `assert-refused-*`.
- **l4-agreement-test (`main` only).** "every surface gives core's verdict", "every query planner declines a rule as core does, or agrees with core", and "the registry of surfaces", over the agreement corpus.
  "the reference page for REFUSE" holds the page's table to the registry of surfaces: one table, one row for each surface and none for anything else, each row naming a refusal and its reason and no error, the text by which the test reads each text surface quoted in its row, and the query plan's row quoting `declineMessage`'s sentence for the rule `covered` of `doc/reference/control-flow/refuse-example.l4`.
- **jl4-service-test.** `IntegrationSpec` ("returns a case that refuses as refused and processed, and every door carries the same refusal", "a module whose #ASSERT REFUSED has its BECAUSE on a line of its own", and "a rule that may refuse" under the query plan); `QueryPlanSpec` ("a rule that may refuse"); `QueryPlanWasmDeclineSpec` ("the web editor's query planner, run natively": `L4.Decision.EditorQueryPlan`, and "the editor's drawing of a rule the planner declines"); `SchemaSpec` ("a refusal in the place of an error", and a refused `OutputCase`); `WebMcpParitySpec` (the WebMCP script returns a refusal as a tool result with no error); `LedgerRoutesSpec` ("an act whose guard reaches a REFUSE"); and, for the single request, the MCP call, the task and the OpenAPI document, `IntegrationSpec` (named in `specs/as-built/service-wire-format.md`).
- **jl4-mlir.** "REFUSE marks the export unsupported", and the deontic `REFUSE` cases beside it.
- **TypeScript.** In `ts-shared/l4-ladder-visualizer`: "a declined rule gives no verdict and counts no questions" (`consider-model.test.ts`), "a declined rule gives no answer, and says why" (`view.test.ts`) and "says when the rule is declined" (`ask-model.test.ts`), and "shows the sentence of the planner as text, with no verdict and no question count" and "is shown by the pane, under the bar, and only for a declined rule" (`declined-note.test.ts`, which renders the pane on the server); in `ts-apps/regcf-wizard`, `declinedMessage` (`envelope.test.ts`); and `tools.test.ts` in `ts-shared/legalese-agent`.
- **Documentation.** `doc/test-docs.sh` runs `doc/reference/control-flow/refuse-example.l4` and checks its output with `doc/check-l4-run-output.sh`.

## Limits

- The reason is a string literal: a computed reason, such as `REFUSE (1 PLUS 1)`, is a parse error, and `REFUSE 42` a type error.
- Under `IMPORT daydate`, `PLUS` has more than one meaning, and a refusal added to a number checks where its type is settled: by a `GIVETH A NUMBER` on a named refusal or on a rule whose answer is the sum, or by what the sum is used for, such as `TIMES` or a function whose input is a number; brackets do not settle it, and a refusal declared for any type does not either.
  Where nothing settles it, as in a rule with no `GIVETH` whose body is `1 PLUS REFUSE "…"` alone, or in `(1 PLUS REFUSE "…") EQUALS (1 PLUS REFUSE "…")` even in a rule with `GIVETH A NUMBER`, the type checker reports "There are multiple definitions for the identifier".
- The WASM backend does not run a function that may refuse; jl4-service evaluates it.
- An `#ASSERT REFUSED` of a value deeper or a list longer than a directive reads cannot say whether it refuses past that, and reports that it could not be evaluated.
- `specs/as-built/service-wire-format.md` states where two of the service's doors read inputs differently, and so can answer where a batch case refuses.
- "the reference page for REFUSE" compares the page with the registry of surfaces and with the constants the agreement test reads output by; it does not compare the rows of the surfaces that answer in JSON, or the paragraph below the table, with any surface's output.
