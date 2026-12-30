# `NOT` binds tighter than `AND` and `OR`; a leading `UNLESS`

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: that commit's code and fixtures, and runs of an `l4` built from it.
"`main`" is release 1.7.126, run on the same files.
Fixtures are under `jl4/examples/`.

One text has two answers, and `main` gives its own without a message:

```l4
GIVEN a IS A BOOLEAN, b IS A BOOLEAN
GIVETH A BOOLEAN
f a b MEANS
  NOT a
    OR b

#EVAL f TRUE TRUE    -- main: FALSE, for NOT (a OR b)
                     -- unstable: TRUE, for (NOT a) OR b, with a warning
```

On `main` a `NOT` takes every operator to the right of it, and `NOT a OR b` on one line is refused.
On `unstable` it has a priority, as in Python, and `NOT a OR b` is `(NOT a) OR b` in every layout that parses.
A whole group is negated by brackets, or by `UNLESS a OR b`.

### The rules for `NOT`

- B1. `NOT` takes the comparison, sum or call that follows it, and stops at `AND`, `OR`, `IMPLIES`, `UNLESS` and their other spellings (`&&`, `...`, `||`, `..`, `=>`), wherever they stand (`ok/not-precedence.l4`).
  `NOT n EQUALS 0` is `NOT (n EQUALS 0)`, as on `main`.
  What an `OF`, a `LIST`, an `ELSE` or an `IN` takes at its end is as on `main`: `NOT f OF a AND b` is `NOT (f OF (a AND b))`.
- B2. Of some 6,500 layouts run on both builds, these differ.
  "Below, right" means on a later line, further right than the `NOT`.

  | Written                                                                   | a, b, c           | `main`                                                                         | `unstable`                                              |
  | ------------------------------------------------------------------------- | ----------------- | ------------------------------------------------------------------------------ | ------------------------------------------------------- |
  | `NOT a`, and below, right, `AND b`; or `NOT`, and below, right, `a AND b` | FALSE, FALSE      | `NOT (a AND b)`: TRUE                                                          | `(NOT a) AND b`: FALSE, warned                          |
  | the first of these under `#EVAL` or another directive                     | FALSE, FALSE      | `NOT (a AND b)`: TRUE                                                          | `parse/unexpected-AND`                                  |
  | `NOT a AND b` on one line, or `NOT a AND` with `b` below                  | any               | refused, `check/negation-reaches-over-connective`, but for the next three rows | `(NOT a) AND b`, no message                             |
  | either of these, then any `WHERE` that starts right of the `NOT`          | FALSE, FALSE      | `NOT (a AND b)`: TRUE                                                          | `(NOT a) AND b`: FALSE; no message on either            |
  | `NOT a EQUALS b AND`, and `c` on the next line                            | TRUE, TRUE, FALSE | `NOT (a EQUALS (b AND c))`: TRUE                                               | `(NOT (a EQUALS b)) AND c`: FALSE; no message on either |
  | `NOT a AND b`, and below, right, `EQUALS c`                               | TRUE, FALSE, TRUE | `NOT ((a AND b) EQUALS c)`: TRUE                                               | `((NOT a) AND b) EQUALS c`: FALSE; no message on either |

  The other connectives do the same (`parse/unexpected-OR`, and so on), and other comparisons of two conditions do as `EQUALS`.
  A connective below, not right of the `NOT`, is outside it on both.

- B3. The warning is `lint/not-reach-changed` (`not-ok/nlg/not-reach-changed.l4`).
  It shows both readings, comes with `check` and `run`, also for an imported file, and leaves the exit status 0.
  It says "Value may change", or "Rendering only" where only quoted words leave the `NOT`.
  Brackets end it, and mean the same on both.
- B4. A `WHERE` right of the `NOT`, straight after what is negated, belongs to that alone, as on `main`; after `NOT a AND b`, to the whole.

In `main`'s own tree (ce4249398b, files that parse) this moves six `NOT`s: two each in `ok/logic.l4` and `ok/not-reach-accepted.l4`, one each in `ok/rodentsAndVermin.l4` and `jl4/experiments/classic/vermin_and_rodent.l4`.
Bracket them first: the rodents rule means the whole group, and its only `#EVAL` gives FALSE either way.
A text scan found no silent layout there.

### The rules for a leading `UNLESS`

- B5. `UNLESS` with nothing before it negates all that follows it: `UNLESS a AND b` is `NOT (a AND b)`, and `UNLESS a UNLESS b` is `NOT (a AND NOT b)` (`ok/prefix-unless.l4`).
  Between two conditions it is `AND NOT`, as on `main`, which has no other `UNLESS`.
- B6. A connective below in the `UNLESS`'s own column, or right of it, is inside; further left, outside.

  ```l4
    UNLESS a          -- with OR in the column of UNLESS: NOT (a OR b)
    OR b              -- with OR further left:            (NOT a) OR b
  ```

- B7. It is read where an expression begins: a rule's body, after `IF`, `THEN`, `ELSE`, `OTHERWISE`, `CONSIDER`, `IN`, `OF` and a field's `IS`, in a `LIST`, in brackets.
  After `NOT` or an operator, such as `AND`, `UNLESS` or `EQUALS`, it is a parse error, also on a line of its own (`not-ok/tc/unless-in-operand-position.l4`); write `a AND (UNLESS b)`.

### Who decided, and what it needs

Meng ruled B1 and the warning on 2026-12-17, in place of his ruling of 2026-09-05, and that `main` should first refuse the one-line form, as it does since build 114.
He ruled B5 on 2026-12-14 and 2026-12-17: `UNLESS` means `AND NOT` and nothing more, and keeps the loosest priority.
B6, B7 and the warning's code and words were chosen in building.

Ruled on 2026-12-20, confirmed on 2026-12-23, and not built: a label after `NOT` is written in brackets with what it labels, `NOT ("(3)" ... a)`, and leaving them out is an error.
Build that, by this test: after the `NOT` a string, bare or in brackets of its own, and then a connective, so also `NOT ("(3)") ... a`.
A string counts as TRUE in an `AND`, so by B1 alone that would be FALSE whatever `a` is, silently.
Ours still reads it as `main` does, `NOT ("(3)" ... a)`.
With `... a` below, not right of the `NOT`, both builds give that FALSE today; the ruling leaves this out, and we would refuse it.

It needs nothing else that `main` lacks.

### What it touches

- `main`'s refusal, its code and its fixtures `not-ok/tc/not-same-line-*.l4` and `not-ok/tc/not-bracketed-operand.l4` go.
- Printer and traces: do they keep the brackets of `NOT (a AND b)`? Ours do, and write a leading `UNLESS` as `NOT (…)`.

### Known faults

- legalese/l4-ide#1597: the three silent rows; no fixture has them.
  `main`'s refusal does not look under a `WHERE` or a comparison, and our warning passes over every connective on the `NOT`'s own line.
  Mend and release the refusal first; then we know of no silent change.
- Do not copy: the parse error in the second row says nothing of the old reading.

### Tests to take

- `ok/prefix-unless.l4`, `not-ok/tc/unless-in-operand-position.l4` and `not-ok/nlg/not-reach-changed.l4` use nothing else that `main` lacks.
- `ok/not-precedence.l4`: in `whereInside` a `WHERE` hides a name of the file, which `main` refuses (`check/ambiguous-identifier`), and the rules `label…` pin the reading that is to go.
- `jl4-core/test/NotTightSpec.hs`: the trees.

## The record: the one-line `NOT` refusal on `main`

The reasons for B1 to B7 are elsewhere, in `specs/todo/SET-OPERATORS-SPEC.md` §18.4 and `specs/todo/SUBJECT-TO-NOTWITHSTANDING-SPEC.md` §12.4 and §12.5; the user's pages are `logical.md` and `UNLESS.md` in `doc/reference/operators/`.

> From here on: the record of how `main` came to refuse `NOT a AND b` on one line, written on 2026-12-03, when "now" and "today" were that day.
> It describes `main` and not `unstable`; where it speaks of `unstable`, _What is built_ is right.
> Its line numbers are those of 36496ed08: at release 1.7.126 the ones in `NotReach.hs` still hold, and the ones in `TypeCheck.hs`, `Types.hs` and `Print.hs` do not.

Status, 2026-12-19: #846 merged into `main` on 2026-12-05, and this page is a record of `main`.
`unstable` retired the refusal under R-NOT-2 (`specs/todo/SET-OPERATORS-SPEC.md` §18.4, built in #1079), and has none of the code cited below, so do not read it as a description of `unstable`; it came into `unstable` with the sync of `main` (legalese/l4-ide#1121).
What follows was written on 2026-12-03, while #846 was open: serrynaimo had asked for changes on 2026-12-01.
The two points of that review are addressed in the commits after the merge of `origin/main` (164cdc41a) on 2026-12-03: the `@nlg` descriptions of the two `excel-date` functions, and the message and docs for every spelling of a connective.
Checked on 2026-12-03, on the host `nye`, at 36496ed08 (the commit before the one that wrote this status), by `etc/verify-branch.sh --base origin/main` from `unstable` (`main` has no such script) and `jl4-lsp-test`: `cabal build all` and the suites `jl4-test` (1925 examples), `l4-cli-test` (460), `jl4-core-test` (920), `jl4-service-test` (581) and `jl4-lsp-test` (139) pass with no failures; `doc/test-docs.sh` with the branch's own `l4` first on `PATH` passes; prettier 3.4.2 over the changed files passes.
Seven steps of that script did not run, because the five scripts they call (`etc/check-corpus-goldens.mjs`, `etc/check-canon-citations.mjs`, `etc/sync-canon.mjs`, `etc/probe-service-restart.mjs`, `etc/probe-cli-crlf.mjs`) are not on `main`: nothing was checked by them.
Not run: `jl4-mlir-test` and `l4-agreement-test`, the other two suites of `cabal test all`, which `main`'s CI runs (`.github/workflows/pr-checks.yml`) beside `./doc/test-docs.sh`; the evaluation differential; and CI itself.
The record of 2026-11-21 that stood here, `cabal test all`, `doc/test-docs.sh` and an `l4 check` over every `.l4` file the repository tracks, was of the branch before this merge of `main`; that is a different tree and it was not repeated.
Source spec: `specs/todo/SET-OPERATORS-SPEC.md` §18.1 to §18.3 (ruling R-NOT-1), which lives on `unstable` and not on `main`.
This page describes only what the port gives `main`.
Ported from `unstable` 1d0610096, 2eee7eb2e and 5171acee2 (legalese/l4-ide#356).

Scope: the check that refuses a `NOT` whose operand runs over a connective on the `NOT`'s own line, its message and code, and the printer change it forced.
A connective is `AND`, `OR`, `IMPLIES` or `UNLESS`, or a symbol the parser reads as one of the first three: `&&` and `...` (`AND`), `||` and `..` (`OR`), `=>` (`IMPLIES`).
No other spec on `main` owns `NOT`'s reach.

### What it does

`NOT` has no precedence; its operand is delimited by layout.
The parser keeps adding operators to the operand for as long as they start to the right of the `NOT`, and on one line everything after the `NOT` is to its right.
So `NOT a AND b` and `NOT (a) AND b` both mean `NOT (a AND b)`, while most readers take them as `(NOT a) AND b`.
Before the port both parsed, checked and gave the wide answer with no diagnostic.
Now both are a check error, which shows both readings printed from the real expressions and names the two ways to write the narrow one.

The same holds for the other spellings of a connective: `NOT a UNLESS b`, `NOT a && b`, `NOT a || b`, `NOT a => b`, `NOT a ... b` and `NOT a .. b` on one line are each refused.
`UNLESS` is parsed as an `And` node with a `NOT` inside, so it is refused through the same path as `AND`.

The message names the connective the author wrote, token for token (`displayPosToken` of the connective's token), so `NOT a UNLESS b` is told to move the `UNLESS`, not an `AND` it never wrote.
It used to name the node the parser built (`AND` for `UNLESS`, `&&` and `...`; `OR` for `||` and `..`; `IMPLIES` for `=>`).
The readings it prints are still `L4.Print.prettyLayout`'s, which has one spelling per connective, so for any spelling other than `AND`, `OR` and `IMPLIES` the message ends with one more sentence: "The readings above write UNLESS as AND NOT, which is how L4 reads it." (`&&` and `...` as `AND`, `||` and `..` as `OR`, `=>` as `IMPLIES`; `connectiveReading` in `NotReach.hs` is the table.)

A ditto mark `^` that stands for a connective (the lexer resolves it to the token at the same column on the line above) is named by the connective it copies, so `NOT c ^ d` under an `AND` is told to move the `AND`, not a `^`.
The message then adds "The ^ stands for AND here. On a line of its own it would copy whatever is above it there, so write AND out.", because moving a `^` to a line of its own changes what it copies.

Not refused: `(NOT a) AND b`, `NOT (a AND b)`, every form whose connective is on a later line than the `NOT` (the columns decide; `NOT a AND` with `b` on the next line is refused, run 2026-12-29), a `NOT` last on its line (`a AND NOT b`), comparisons (`NOT n EQUALS 0`), the `NOT` that `UNLESS` produces (no keyword on the page; a `NOT` the author wrote before an `UNLESS` is refused, see above), and the statutory-label idiom `NOT "(3)" ... x`, where the left operand of the implicit `AND` is an inert string (with a second connective on that line, as in `NOT "(3)" ... x AND y`, it is refused, run 2026-12-29).
Nor is a connective on the `NOT`'s line refused where a `WHERE` starts right of the `NOT`, or beside a comparison of two conditions: it still gets the wide answer with no diagnostic, which is a fault (run 2026-12-29; legalese/l4-ide#1597, and the table under B2).

### Where it lives

- `jl4-core/src/L4/Lint/NotReach.hs`: `NotReachSite` (`:72`), `detectSameLineNotReach` (`:103`), `sameLineNotReach` (`:113`), `firstSameLineConnective` (`:138`), `connectiveReading` (`:158`) and `isLabel` (`:190`).
  It walks the parsed module, before desugaring and name resolution, and reads token positions off the annotations.
- `jl4-core/src/L4/TypeCheck.hs:192-193`: the sites are added to the structural errors of `doCheckProgramWithDependencies`, beside the computed-field cycle errors, so the rest of the module is still checked.
- `jl4-core/src/L4/TypeCheck.hs:4946`: the message, in `prettyCheckError`.
- `jl4-core/src/L4/TypeCheck/Types.hs:131`, `:333`, `:434`: the `NotReachesConnective` constructor, its code, and its range (from the `NOT` to the end of the connective it reaches over).
- `jl4-core/src/L4/Print.hs:503-504`: `NOT` prints its operand through `parensIfOpenTailed`, so `Not (And a b)` comes back as `NOT (a AND b)`; see `specs/as-built/printer-bracket.md`.

### What the port changed against `unstable`

- **A diagnostic code.** `main` gives every checker diagnostic a code, and `checkErrorCode` has no wildcard, so the constructor could not build without one.
  The port uses `check/negation-reaches-over-connective`, listed in `jl4-lsp/DIAGNOSTIC-CODES.md` and anchored on the error page.
  `unstable` printed `Code: <none>` for this error (it has had neither the error nor the fixtures since 2026-12-17), so its two `not-ok/tc` goldens differed from `main`'s in that line only.
  The name is assumed, not ruled.
- **The wiring.** `main`'s `doCheckProgramWithDependencies` has no section-`GIVEN` or type-synonym checks, so the refusal joins the computed-field cycle errors, the one structural list `main` has.
- **The text linter is not ported.** `unstable` also ran `etc/check-not-precedence.mjs` in CI (#341 and a26d1d85a), until 2026-12-17, over files that no test type-checks; `main` has neither the script nor its CI job.
  On `main` the check runs only where a file is type-checked.
- **The docs are `main`'s own.** `unstable`'s `NOT.md`, `IMPLIES.md` and their sections do not exist on `main`; the refusal is described in `doc/reference/operators/logical.md`, `doc/reference/operators/README.md`, `doc/reference/errors/README.md` and `doc/courses/foundation/module-3-control-flow.md`.

### What review of #846 changed (2026-12-01, serrynaimo; decided by Claude 2026-12-03, pending Meng)

- **The message names the connective the author wrote.**
  `NOT a UNLESS b` used to be told to "move the AND to a line of its own", and its readings showed `AND (NOT b)`, so an author who wrote `UNLESS` read about an `AND` they never wrote.
  The same labelling called `&&` and `...` "AND", `||` and `..` "OR", and `=>` "IMPLIES".
  Now the closing advice names the token on the page.
  Assumed, not ruled: the readings above it stay in `prettyLayout`'s spelling, with the one added sentence described under "What it does", instead of being re-spelled in the author's.
  `prettyLayout` has one spelling per connective and none for `UNLESS`, and it is also what `l4 batch` re-prints a module through, so respelling there is a larger change than a wording fix.
- **The docs list every spelling.** `doc/reference/operators/logical.md`, `doc/reference/errors/README.md` (the contents line and the entry), `jl4-lsp/DIAGNOSTIC-CODES.md` and, as a pointer from where an `UNLESS` author looks, `doc/reference/operators/UNLESS.md`.

### Sites on `main` that the refusal found

Measured 2026-11-21 by running the branch's `l4 check` over all 702 tracked `.l4` files; each is bracketed in a commit of its own family, before the commit that adds the check.

- `jl4-core/libraries/excel-date.l4`, `ExcelWorkday` and `ExcelNetworkDays`: `isWorkday MEANS NOT weekend AND NOT holiday` meant `NOT (weekend AND NOT holiday)`, so both functions counted a weekday holiday as a working day.
  Two value goldens move, January 2024 with one holiday: 23 working days before, 22 after (`ok/tests/excel-date-tests.golden`, `ok/excel-date/tests/workdays.golden`).
  `unstable` made the same fix in cf58afa29.
  Their `@nlg` descriptions said "weekdays, and weekend days listed in" the holiday list, which described the old code and not the fixed one (serrynaimo's review of #846, 2026-12-01); they now say "skipping weekends and the days listed in" the list, and the two `nlg` goldens that quote them moved with them (`ok/excel-date/tests/workdays.nlg.golden`, `ok/tests/excel-date-tests.nlg.golden`).
  Every file that imports the library was flagged through it until it was fixed.
- The XOR snippet `OR NOT x AND y`, which meant `OR NOT (x AND y)`: `ok/xor.l4`, `ok/ref.l4`, `lsp/semantic-tokens/annotations.l4`, `tests-cli/fixtures/clean.l4`, and the copy in `jl4/README.md`.
- `jl4/experiments/query-planner-tests/03-dont-care-branch.l4` and `06-reactive-relevance.l4`: `(NOT c AND alt)` meant `NOT (c AND alt)`; their header comments state the narrow formula.
- `doc/reference/operators/implies-example.l4`: `NOT a OR b`, offered as equivalent to `a IMPLIES b`, meant `NOT (a OR b)`.

Markdown that no check reads carried the same spellings and is corrected with them: `doc/concepts/legal-modeling/default-reasoning.md`, `doc/tutorials/getting-started/encoding-legislation.md`, the `IMPLIES` sentence in `logical.md`, `specs/done/BOOLEAN-MINIMIZATION-SPEC.md`, and module 3 of the foundation course, which said `NOT` binds tightest and that `NOT a AND b` means `(NOT a) AND b`.

### Diagnostics

| Code                                     | Severity | When                                                                                               |
| ---------------------------------------- | -------- | -------------------------------------------------------------------------------------------------- |
| `check/negation-reaches-over-connective` | Error    | A written `NOT` whose operand has a bare connective on the NOT's line, but see _Not refused_ above |

The connective is any of `AND`, `&&`, `...`, `OR`, `||`, `..`, `IMPLIES`, `=>` and `UNLESS`.

### Tests and fixtures that pin it

- `jl4/examples/not-ok/tc/not-same-line-connective.l4` (six sites) and `not-bracketed-operand.l4` (three) pin the refused spellings and the message.
- `jl4/examples/not-ok/tc/not-same-line-spellings.l4` (seven sites) pins the message for `UNLESS`, `&&`, `||`, `=>`, `...`, `..` and a `^` that copies an `AND`, including the connective it names and the sentences that say how the readings spell it and what the `^` stands for.
- `jl4/examples/ok/not-reach-accepted.l4` evaluates every accepted spelling, with `unstable`'s six-row table of readings as assertions, and ends with two more: the message's advice followed for `UNLESS` and `&&` (the connective on a line of its own, in the `NOT`'s column) is accepted and reads narrow.
- `jl4-service/test/QueryPlanSpec.hs` spells its narrow case `(NOT a) AND b`.
- No test on `main` pins the printer change: `main`'s `jl4/tests/Main.hs` has no `prettyLayout` round-trip block, which is what pins it on `unstable` (true on 2026-12-03; `main` has the block at ce4249398b, 2026-12-29).
  What needs it on `main` is `l4 batch`, which re-prints a module and checks the printed text, so a printed `NOT a AND b` would now be refused.
  Probed by hand on 2026-11-21 with the branch's `l4`: `l4 batch` and `l4 run` give the same answer for `NOT (p AND q)`, `(NOT p) IMPLIES q`, `NOT (p IMPLIES q)`, `(NOT p) OR q`, `r AND NOT (p OR q)` and the two-line `NOT p` / `AND q`, each with `"status":"success"`.

### Limits

- The printer change has no automated guard on `main` (true on 2026-12-03; see above), and the evaluation differential that `unstable` runs by hand after a `Print.hs` change (`JL4_EVALDIFF`) does not exist on `main`, so it was not run.
- Files that no test type-checks are not covered: on `main` nothing reads `jl4/experiments/` or other unchecked `.l4` files for this trap, because the text linter was not ported.
- A file with a parse error is never checked, so its sites are not reported until it parses.
- The refusal is structural: it does not ask whether the two readings differ for the inputs a file actually uses.
- When one line holds connectives of different precedence, the message names the outermost, not the leftmost: `NOT a AND b UNLESS c` names the `UNLESS` (probed 2026-12-03 on this branch's `l4`: the range ends at the `UNLESS`), and with the `UNLESS` moved to a line of its own the same `NOT` is refused again, naming the `AND`.
  The code has always tried a node's own token before its left operand (`firstSameLineConnective`); before 2026-12-03 the name was that of the node the parser built, which for this line was `AND` as well.
  Not changed: naming the leftmost one would settle it in one move, and is a separate change.
- On a line with more than one spelling the added sentence explains only the connective the message names.
  Probed 2026-12-03 on this branch's `l4`: `NOT a AND b && c` names the `AND` and prints the `&&` as `AND` in the readings with no comment, and `NOT a AND (b UNLESS c)` prints the bracketed `UNLESS` as `AND (NOT c)` with no comment.
  `NOT a && b AND c` names the `&&` and explains it.
