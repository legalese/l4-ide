# The ladder on any web page, and the compiled backend

Checked against `unstable` 3e958e4345 on 2026-12-30, for the ladder with #1576, merged after it.
B1, B2, "The data" and the tests were checked again on 2027-01-02, with the change that mends #1640 and the first case of #1641.
"`main`" is its code at ce4249398b, and its build 126.

## Part 1: a ladder on any web page

This shows a deployed rule's ladder on a page of your own, without Svelte or the editor.

`main` has the data, inside the answer to `POST …/query-plan`, and `ts-shared/ladder-core`, which decodes them and gives a verdict; only its editor draws.
`unstable` adds `GET /deployments/{id}/functions/{name}/ladder` for an `@export`, a layout in `ladder-core`, and `ts-shared/ladder-svg`, which writes it as SVG.

```js
import {
  defaultViewSpec,
  fromVizFunDecl,
  spreadValue,
} from "@repo/ladder-core";
import { LadderController } from "@repo/ladder-svg";

const ladder = fromVizFunDecl(reply.funDecl); // reply: the route's JSON
const next = { UnknownV: "TrueV", TrueV: "FalseV", FalseV: "UnknownV" };
const leafWrap = { maxTextWidth: 240, maxLines: 6 }; // else a long text is one line
let answers = new Map();
const picture = new LadderController(element, ladder.fn, {
  onAct: ({ t, id }) => {
    const now = answers.get(id) ?? "UnknownV";
    if (t === "value") answers = spreadValue(ladder, id, next[now], answers);
    draw();
  },
});
const view = () =>
  defaultViewSpec({ valuation: answers, showCurrent: true, leafWrap });
const draw = () => picture.render(view());
draw();
```

Run in Chrome: clicks answer boxes, and `verdictFor(ladder.fn, answers)` gives the verdict.
Without `showCurrent` every wire is thin and grey.
A still picture needs no browser: `sceneToSvg(layout(ladder.fn, view(), estimateMetrics))`.
That counts letters, so capitals and Chinese overflow; `canvasMetrics()` measures, in a browser, and for Georgia only (#1499).

### What the picture promises

"Ours" is what our build does instead: do not copy it.

- B1. The picture is the rule as written: its groups, in its order.
  `AND` runs from left to right on one wire, `OR` is branches from top to bottom.
  - `main` (#1640), and ours before 2027-01-02: the service multiplies the rule out.
    `a AND b OR c AND d` comes as four `OR`s with each condition twice, `NOT (a AND b)` as `NOT a OR NOT b`.
    The query plan is built from that drawing, takes the copies of a condition for separate questions, and so puts some questions in the wrong order and goes on asking some that no longer matter.
    Ours now sends the rule as written and plans from the same drawing; the editor's data always were as written, with the same `atomId`s.
- B2. The verdict is L4's answer: `Holds` for TRUE, `Fails` for FALSE, and neither where L4 refuses or stops.
  The wire is thick as far as the answers carry, and green when the rule holds.
  Plain words of the text, constants and refusals cannot be answered; plain words never change the verdict.
  - `main` (#1641), and ours before 2027-01-02: `("the tenant" ... a AND b) OR c` says `Fails` once `c` is FALSE, though L4 says TRUE if `a` and `b` are.
    Multiplied out, the words stand in an `OR`, and `ladder-core` ignores that they count as TRUE (`context: "InertAnd"`).
    Ours reads `context` now, in the values, the verdict and the wire.
  - `main` (#1640), and ours before 2027-01-02: a click makes `REFUSE "not modelled"` true, and the rule `Holds`; the server knows which boxes refuse (`getRefusingAtoms`) and does not say.
    Ours now sends them (`refusals`, below), and `takesValue` in `ladder-core` says which boxes can be answered: no refusal, no constant, no plain words.
    L4 reads from left to right, so `REFUSE "x" OR a` refuses whatever `a` is, and `a OR REFUSE "x"` holds when `a` does; `stopsFor` follows that order and gives the reason, and `verdictFor` says `Undetermined` there.
  - Still boxes that can be answered: a call with inputs of a rule that refuses, a comparison with a refusal inside it, a `CONSIDER` that names what is in a value (`WHEN JUST x`, drawn as one box) with a refusal in it, and a rule or a `WHERE` definition that refuses on only some paths.
    The last, left unanswered, does not hold the verdict back either: `` `the exemption applies` b OR c `` with `c` TRUE is `Holds`, though L4 refuses if the first rule does.
  - A row whose answer is FALSE has no branch of its own, and a refusal in its condition is drawn only where a later row has another answer (`guardedToLadder` in `L4.Viz.GuardedRows`).
  - The web editor draws one module, so there an imported name that always refuses, `TBD` among them, is a box that can be answered too.
- B3. `NOT` is a small circle after the box, where the answer turns: a FALSE box lets the wire through.
  A negated group has a dashed frame too.
- B4. A call of another rule is one box.
  With `fromVizFunDecl(…, { calls: "expand" })` it is drawn open, in a shaded panel, if the data carry its body (`expansion`).
  No service sends that; `main`'s language server does, `unstable`'s when asked (`{"expandCalls": true}`).
- B5. A rule that is an `IMPLIES` ends in two lamps, "complies" and "in breach"; if its left side is false, neither is lit and it says "N/A".
  `main`'s TypeScript has the node for this, `Implies`; its server does not send it: `(a AND b) IMPLIES c` comes as `NOT a OR NOT b OR c`, and says `Holds`, not "N/A".
  An `IMPLIES` inside another group comes as `NOT a OR b`.
- B6. In a `CONSIDER` or `IF` the first case that fits is taken, and a case without a branch is drawn as one where L4 stops.
  `main` does this, with a node `Consider` that names the `missing` cases: keep it.
  `ladder-svg` draws it; ask `stopsFor` before `verdictFor`, which says `Fails`.
  - Ours (#1641): an `OR` of independent questions, so red and green can both be true.
    A missing case is a box of its own behind the branches that did not match, labelled `L4 has no answer for this case: boat`, and is in `refusals`; the verdict there is `Undetermined`, and `stopsFor` has the reason.
    The service, the language server, the web editor and the REPL's plan draw it, from the checker's warnings (`L4.Viz.MissingCases`); `l4 verify`, `l4 coverage` and the exporters do not.
    What the checker does not report (`@nonexhaustive`, an `EXACTLY` it cannot read) is not drawn, nor what a rule written as clauses misses, and the rule `Fails` there.
    With `WHEN JUST x` the whole is one box of source text.
- B7. Boxes with one `atomId` are one question: `spreadValue` answers them all.

### The data

`{"verDocId", "funDecl": {"name", "params", "body"}}`, where `body` is made of `And`, `Or`, `Not`, `Implies`, boxes (`UBoolVar`, or `App` for a call with only BOOLEAN inputs), `TrueE`, `FalseE`, plain words (`InertE`) and, on `main`, `Consider`.
The query plan takes the `atomId`s as names of answers.
Ours also sends `funDecl.refusals`, a list of `{"unique", "reason"}`, for the boxes that L4 can only refuse at: a `REFUSE`, a case that a `CONSIDER` misses, or the bare name of a rule that always refuses, of this module or, in the service and the language server, of an import (`TBD`).
`unique` is the `name.unique` of the box; the field is left out when there is none.
A result that is no BOOLEAN gets 400, and so do more than 10,000 nodes (`--max-ladder-nodes`), or 300 boxes for a rule in `DECIDE` clauses; outlasting `--eval-timeout` gets 500.
The query plan alone also gets 400 when its decision diagram is past 100,000 nodes, or past 500,000 steps of joining its parts (`planLimits`, assumed and not ruled); the ladder is still drawn.
The web editor's planner and the REPL's have the same limits and plan from the rule as written too.

### Who decided, and what it needs

Meng: how boxes, wires and the circle look (2026-11-27 and 28), the panels (2026-10-05), B5 (2026-07-14), B7 (2026-10-07).
Claude, pending his review: that a rule that may refuse is drawn, though the query plan declines it; and, decided 2027-01-02, that the service draws and plans the rule as written, how `refusals` is sent, that `verdictFor` says `Undetermined` at a refusal, and the limit on the decision diagram.
No other ruling is recorded on B1, B2 and B6.
It needs only the node `Implies` that `main` lacks.

### Question to ask

Must it be this layout?
`main`'s `look()` (`l4-ladder-visualizer/src/lib/view/look.ts`) needs no browser.
It lacks a writer of SVG, B5's second lamp and an export, and its caller must say which boxes no longer matter and what the lamp says.

### Tests to take

`ladder-svg/test/` (288) and `ladder-core/test/` (267), all pass.
`ladder-core/test/fixtures/ladder-truth.jsonl` holds 120 random rules, each with its drawing and what L4 says on every set of answers; `jl4-service/test/LadderTruthSpec.hs` writes and checks it, and two tests read it.
The route: `describe "ladder"` in `jl4-service/test/IntegrationSpec.hs`.

## Part 2: the compiled backend, `jl4-mlir`

**What it is for:** to answer rules fast, and where there is no service and no Haskell: in Node, a browser, another program.
`jl4-mlir wasm fee.l4` compiles the exports of a file to WebAssembly; `jl4-mlir run fee.wasm -f fee` answers a request as the service does.
Its README gives 0.17 s for 1,200 calls, against the service's 159 s: on 2026-04-12, before its numbers were exact fractions, and not since.
It is not `jl4-wasm`, the interpreter itself as WebAssembly.

**State:** equal to the service in every case that CI compares, but narrower.
No release carries it, no caller was found in this repository or our others, and no other package depends on it.
A design in another of our repositories, not built, would compile the conditions of a contract with it.

Not built for this page: the evidence is the code, its node tests that need no build (they pass) and CI's comparison of this commit.

### Who decided

Meng: it stays, because he expects such use to grow (2026-12-30: "standalone WebAssembly programs that run without l4 may not be much in use today but are likely to grow in future"); and how a DATETIME is read (2026-12-04).
For the rest the record names nobody.

### What it runs

Decisions over numbers (exact fractions), BOOLEAN, text, dates, records, enumerations, `MAYBE` and lists, with the prelude, recursion and `CONSIDER`.

### What it refuses

The `.schema.json` beside the `.wasm` marks the export `"supported": false`, with an `unsupportedReason`.
`run` prints the reason and exits 1; `scripts/wasm-server.mjs` answers 501.
Nothing passes the request on to the service.

- A rule that can reach a `REFUSE`, so also `YMD`.
- A list in the result; an `EITHER`, or an alternative with fields, in an input or the result.
- A lambda in the export itself, a pattern that is worked out, `FETCH`, `POST`, `ENV`.
- A contract: the export is left out.

Not refused, though it stops when run: a named function given to `map`, or a lambda in a called rule.

### Where it answers otherwise

It differs from the service, without a message, at least here:

- a BOOLEAN input `"no"` is TRUE;
- a value that the enumeration lacks becomes its first;
- a DATETIME can be an hour apart where Node's zone data differ, and `Datetime` is wrong near a change of clocks (03:30 on 8 March 2026 in Chicago is 08:30 UTC, compiled 09:30).

### How it was compared

CI compiles ten files and asks the service the same, for 37 minutes after each merge into `unstable`.
On 2026-12-29: 80 rules, 1,357 requests; 1,037 answers equal, 320 refused by both (texts that are no DATETIME), none different.
Only 84 of the 1,037 are about anything but dates.
Traces differ, and nothing fails for that; nor does a difference block a merge (`continue-on-error`).
To take: `jl4-mlir/test/fixtures/*.cases.json` and `scripts/parity-harness.mjs`.

### What `main` has

An earlier copy, which CI there compiles but never compares.
On 2026-11-04 a build with the same backend source said, without a message, that 2 `EQUALS` 2 is FALSE (#1499).
The comparison is written the same today, but the cause was never found and `main`'s type checker has changed: one run would tell.
By the log, the prelude's `sum` gave the length of the list; `main` lacks the repair.
`unstable`'s copy is about 7,600 added lines, half of them tests, and names parts of the syntax tree that `main` lacks (`BUT WITH`, `UNTIL`, `RECORD`).

### What it needs next

Proposed, not begun:

1. A comparison about more than dates: numbers, text, records, lists, `CONSIDER`, and the speed again.
2. A message, or a refusal, wherever it answers otherwise than `l4`, and for the rules that now stop only when run.
3. `unstable`'s copy on `main` in place of the older one, without what `main`'s syntax tree lacks, and with the comparison in its CI.

## The design record

- The drawing: [DESIGN](../todo/ladder-diagrams-2026/DESIGN.md) §5 (layout), §6 (looks), §25 (`IMPLIES`), §27 (panels); its §22 rests on `TYPICALLY`, which L4 no longer has.
- The route: [EMBEDDABLE](../todo/lexipedia-superset/EMBEDDABLE.md) §5.2; its `<l4-ladder>` is not built.
- Calls: [WHERE-INLINING-SPEC](../todo/WHERE-INLINING-SPEC.md) §10.
- The backend: [the log](../../jl4-mlir/PARITY-HUNT-LOG.md), for why each fault stayed hidden; [the list of repairs](../todo/mlir-parity-fixes.md).
