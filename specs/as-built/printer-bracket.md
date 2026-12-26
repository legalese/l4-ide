# Printer: bracket nested connectives (as built)

As built on `main` by legalese/l4-ide#547.
Source spec: none.
The rule came from `unstable`, where it was written for smucclaw/l4-ide#932; this page describes only what `main` has, except the two bullets on R-NOT-2, which describe `unstable` (`main` refuses a one-line `NOT a AND b` instead, #846), and the two bullets on `PrintRoundtripSpec` and on the corpus `#TRACE` check, which describe `unstable`.

Scope: the operand-bracketing rule of `prettyLayout` (`parensIfOpenTailed` and its call sites, of which the arms for `AND`, `OR`, `RAND` and `ROR` are the four this page is about, a `scanOp` that flattens a chain of `AND` or `OR` through the checker's desugared form, and a `scanRegulative` that flattens a chain of `RAND` or `ROR` on the right only).
No other spec under `specs/` owns `prettyLayout` grouping.

## What it does

`prettyLayout` turns a checked module back into L4 source.
`l4 batch` and the REPL re-emit a module through it and then parse and run the printed text, so a printer that loses grouping changes answers without any error.
Before this change each operand of an `AND`/`OR`/`RAND`/`ROR` chain was printed bare, so `(a OR b) AND c` came back as `a OR b AND c`, and `(NOT x) AND y` as `NOT x AND y`.
Now an operand is bracketed when it is itself a connective, a `NOT`, or has an open tail that would swallow the next connective; everything else stays bare.

## Where it lives

- `jl4-core/src/L4/Print.hs:331`, `:336`, `:341` and `:346`: the `And`/`Or`/`RAnd`/`ROr` arms of `printWithLayout` render `prettyConj "<op>" (fmap parensIfOpenTailed chain)`.
- `jl4-core/src/L4/Print.hs:447-487`: the note explaining both reasons to bracket, with the failures that motivated it.
- `jl4-core/src/L4/Print.hs:488-525`: `parensIfOpenTailed :: LayoutPrinterWithName a => Expr a -> Doc ann` and its local `openTailed` classifier.
- `jl4-core/src/L4/Print.hs:842-863`: `scanOp` with `scanOr` and `scanAnd`, which carry a `HasName a` constraint.
- `jl4-core/src/L4/Print.hs`, `scanRegulative` with `scanROr` and `scanRAnd`, which flatten a chain of `RAND` or `ROR` on its right operand only.
- `jl4-core/src/L4/Print.hs:865-870`: `prettyConj`, unchanged.
- Consumers: `jl4/app/L4/Cli/Batch.hs:132` and `jl4-repl/app/Main.hs:587`, `:670` and `:719`; also evaluation traces and `#EVAL` output.

## Behaviour and rules (read in code)

- `parensIfOpenTailed e` classifies `carameliseNode e`, i.e. what will be printed, so a desugared `App __GEQ__ [a, b]` counts as `Geq a b` and stays bare.
- Bracketed because it is a connective nested in a chain of a different kind: `And`, `Or`, `RAnd`, `ROr`, `Implies`, and `Not` (bracketed so that the printed text reads the same under R-NOT-2 and the rule before it; `Print.hs`, the note in `parensIfOpenTailed`).
- Bracketed because of an open tail: `App` with at least one argument (`f OF x, y`), `AppNamed`, `Concat`, `List`, `Consider`, `MultiWayIf`, `IfThenElse`, `Regulative`, `LetIn`, `Where`, `Lam`, `Breach` with a `BY` or `BECAUSE`, `Post`, `Event`.
- Left bare: a bare `BREACH`, literals, variables, projections, and every other operator, including comparisons (`EQUALS`, `GREATER THAN`, …), which bracket their own operands or bind tighter.
- `scanOp` matches on `carameliseNode e` at every level, so a chain the checker left as `App __AND__ [a, b]` still flattens fully; without that, `a AND b AND c AND d` printed as `a AND (b AND (c AND d))`.
- An associative chain of one `AND` or `OR` is therefore flattened and printed without brackets, and only a genuinely different nested operand reaches `parensIfOpenTailed`.
- A chain of `RAND` or `ROR` is flattened on the right only (`scanRegulative`), because the parser groups these two to the right.
  `a RAND (b RAND c)` prints as `a RAND b RAND c`.
  A left operand that is itself the same connective stays one operand, so it keeps its brackets and `(a RAND b) RAND c` prints as written.
  Without them the print reads back as `a RAND (b RAND c)`, which is another tree (legalese/l4-ide#1125, fixed by the commit "Printer: an RAND or ROR in brackets on the left keeps its brackets").
- `NOT` prints its own operand through `parensIfOpenTailed` (`Print.hs`, the `Not` case), so `Not (And x y)` prints as `NOT (x AND y)`: bare, `NOT x AND y` would read `(NOT x) AND y` (R-NOT-2).

## Diagnostics

None; this is a printer change.

## Tests and fixtures that pin it

- `jl4/tests-cli/Main.hs`, "l4 batch keeps the grouping the rule wrote": five cases run `l4 batch` on `jl4/tests-cli/fixtures/batch-bracket.l4` and check the answer the fixture's own `#EVAL` gives under `l4 run`.
  Each puts one kind of operand inside an `AND`: an `OR`, a `NOT`, an `IMPLIES`, an `IF … THEN … ELSE`, and a function call.
  With the printer as it was before this change, `l4 batch` answered `true` to all five, with `"status":"success"` and no diagnostic; `l4 run` and the fixed printer answer `false`.
- Three trace goldens show the brackets and would move if they were dropped:
  - `jl4/examples/ok/tests/lazytrace-exception.golden:34`, which prints `x AND (and OF xs)`;
  - `jl4/examples/legal/tests/ceo-performance-award.golden:59`, where the `PROVIDED` guard's `OR` of two `OF` applications is bracketed inside the `AND`, and each application is bracketed too;
  - `jl4/examples/legal/tests/ny-environmental-7.3.golden:8` and `:17`, where a `CONSIDER` conjunct is bracketed.
- `jl4-core/test/PrintRoundtripSpec.hs`, "prettyLayout output keeps the brackets of a left operand that is an RAND or an ROR": pins the printed text of both nests of `RAND` and of `ROR`, and that each prints again as it did.
- Before this change, `l4 batch` on `main` re-printed `(a OR b) AND c` as `a OR b AND c` and `(NOT x) AND y` as `NOT x AND y`.
  The parser, which this change does not touch, reads those as `a OR (b AND c)` and `NOT (x AND y)`: measured with `#EVAL`, `TRUE OR FALSE AND FALSE` is TRUE where `(TRUE OR FALSE) AND FALSE` is FALSE, and `NOT TRUE AND FALSE` is TRUE where `(NOT TRUE) AND FALSE` is FALSE.

## Limits (verified on `main`, except the first, which is `unstable`)

- The corpus round-trip in `jl4/tests/Main.hs` runs the `#TRACE`s of every corpus file that has one, in the file and in its print, and requires the same answers, the places a message names aside.
  Nothing checks the `#EVAL` and `#ASSERT` lines of the corpus the same way, because the filter that `l4 batch` uses drops them from the print.
  The evaluation differential of `AGENTS.md` §3.2.1 is run by hand for those.
  The batch cases above pin the five shapes they name; a shape they do not name, and the three goldens do not exercise, could regress without a failing test.
- The note at `Print.hs:454` and `:476` cites `regcf-wizard.l4` and `regcf.l4` and says they now live in legalese/canon; neither file is in this repository.
- `openTailed` has no arm for the state-ledger constructors (`Record`, `ReadCell`) or `Refuse`, because `main` does not have them.
  They fall to the `_ -> False` arm, which is the right answer for an atom and would need revisiting if a later change adds an open-tailed form of one.
