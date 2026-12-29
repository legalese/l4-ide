# Rules that start themselves again, and `@ends-because`

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: its code and fixtures, and runs of an `l4` built from it.
`main` (run: release 1.7.126) has none; `@ends-because` is a syntax error there.

A duty's `HENCE` or `LEST` may lead back to its own rule, also through others: rent is due again each month.
Some such rules never let time pass, or double each time round.
`l4 check` says so; a warning stops nothing.

```l4
DECLARE Person IS ONE OF Alex, Sam
DECLARE Action IS ONE OF pay, sign

GIVETH A DEONTIC Person Action
rent MEANS                        -- no warning
  PARTY Alex MUST pay WITHIN 30
  HENCE rent

GIVETH A DEONTIC Person Action
chaser MEANS                      -- "starts 2 copies"
  PARTY Alex MUST pay WITHIN 7
  LEST (chaser RAND chaser)
```

### The rules

- B1. `lint/starts-copies-at-once`: a `HENCE` or `LEST` is a `RAND` or `ROR` that names rules of the loop twice or more.
- B2. `lint/starts-again-with-no-time`: the loop passes only deadlines at or before the moment they start, as `WITHIN 0` before a `LEST`.
- B3. `lint/not-shown-to-end`: anything else that L4 cannot show to wait.
  Waiting is an act (the `HENCE` of a `MUST`, the `LEST` of a `SHANT`), or a deadline above 0, written as a number or a name defined as one.
  `WITHIN days` and `WITHIN 3 PLUS 4` do not count; see the user's [table](../../doc/reference/regulative/rules-that-start-themselves-again.md#i-could-not-check-that-this-comes-to-an-end).
  In a file that names `EVALTRACE`, no wait counts.
- B4. B3 is also said where a rule of the loop uses itself with no duty between, unless an input runs down to a stop: `n MINUS 1` under `IF n AT MOST 0` (not `EQUALS 0`), or the rest of a list.
- B5. `@ends-because <reason>`, on a line above the rule, silences B3, only on the rule that shows it, the loop's first in the file.
  Every mark leaves an Information message with its reason, also where it silences nothing (`lint/ends-because-noted`).
- B6. A mark with no reason, or on what is not a definition, is an error (`check/ends-because-needs-reason`, `check/ends-because-on-non-definition`).
  On a rule in no loop it draws `lint/ends-because-off-cycle`.
- B7. A loop with no `HENCE` or `LEST` draws no warning.
- B8. Nor does a file with an error.

Not seen: a loop through a rule's input (`LEST k`); doubling under an `IF`, or through another name (`LEST b`, `b MEANS a RAND a`).

When `main` has records: `lint/starts-again-beside-open-sides`, where one side of a `RAND` or `ROR` calls the rule again with the same inputs and another records.

### Who decided, what it needs, what it touches

Meng accepted B1 on 2026-11-20: never silenced, naming the rule and the operator, saying whether a countdown bounds it.
His conditions: first a stop for runs that pile up duties (`main` has none; ours `--max-open`), a count over every tracked file, fixtures for and against.
He accepted B5 that day, and B7 the next.
Claude chose, "pending Meng's review": B4, "first of the loop", a message for every mark, `off-cycle`, B8, and the warning on records.
Nobody is named for B2 and B3.

Does the mark survive the printing in `l4 batch`?

### Known faults

- B2 reads no `IF`: a countdown that ends is told it "does not stop by itself" (legalese/l4-ide#1590).
- Runs can be slow (legalese/l4-ide#1398).

### Tests to take

In `jl4/examples/ok/`: `ends-because-basic`, and in `cycles/` `no-time`, `could-not-check`, `marks`, `stray-mark`; pairs in `jl4-core/test/CyclesSpec.hs`.
With more than `main` has: `multiplies`, `opens-after`, `piles-up`, `not-ok/tc/ends-because-misplaced.l4`.

## The design record

The last section of `specs/todo/GLOBAL-DEPENDENCY-GRAPH-SPEC.md`; the rest of that file was never built.
