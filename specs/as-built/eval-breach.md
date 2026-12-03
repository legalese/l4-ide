# Breach semantics at deadlines and in `RAND`/`ROR` (as built)

As built on `main` by this PR, measured on `main` at `4c887e0db`.
Source spec: none.
Differences from the source spec: not applicable.
The work came from `unstable`; this page describes only what `main` has.

Source: PR #57 (`bbe9be7ed`).
On `unstable` later PRs went further: #411 gives breaches a `Blame` record that names every failure, and #412 adds `THE DEADLINE` and the other anchors.
None of that is part of this PR.

These differ from #57 by hand, all taken from #412 and its later repairs on `unstable`:

- The clock after a missed deadline starts at that deadline, not at the event that revealed it. #57 kept the revealing event; ruling R-Q7, with R-Q5, changed it (`specs/todo/EVERY-EACH-QUANTIFIER-SPEC.md` §2.5 on `unstable`, ruled 2026-09-07). Carrying #57's rule alone turned a residual on `main` into a false `FULFILLED`: a payment on day 5000 discharged a grace period that closed on day 44.
- #57's at-most-once rule is gone. The event is handed on, layer by layer, and a chain whose deadlines stop advancing is refused after 1,000 hand-offs (the `Reoffered` mark and `maximumStalledReoffers` on `unstable`, without its log, its anchors or its `Blame`). With the new clock an event can properly pass several expired layers, and dropping it at the second gave false verdicts.
- The clock is floored at the failed rule's arming (spec row A2), so a computed negative `WITHIN` cannot count a cure from before the rule began. `unstable` also adds a note when the floor engages; there is no note here.
- A rule inside an expression prints on one line with `group` and `hang`, as `unstable` does, with every break an operand needs made hard, as `unstable` has them. It is also in brackets under `HENCE` and `LEST`, which goes beyond `unstable`'s hunk, assumed, not ruled.
- The docs are rewritten beyond #57's hunk, because `main`'s pages teach `main`'s behaviour.

## What it does

- A missed deadline no longer swallows the event that revealed it.
  The event is offered to the rule that follows, so a late payment that is the first thing recorded can discharge the `LEST` reparation it was written for, if it falls inside that reparation's window.
- The rule after a missed deadline counts from that deadline. With `MUST pay 1000 WITHIN 30 LEST (MUST pay 1100 WITHIN 14)`, the 14 days close on day 44, whenever the miss came to light.
- A lapsed `MAY` goes to its `LEST`, by default `FULFILLED`. `HENCE` is taken only when the permission is exercised.
- Two breached operands of `RAND` or `ROR`, of any kind, report one breach instead of a residual that prints `BREACH ... OR BREACH ...`.
- `l4 batch --json` labels the fields of a missed deadline by what they hold.
- `l4 batch`, which prints a module and parses it again, reads back most files with a `#TRACE`: see "Measured against `main`".

Three binaries, the unstable one being `unstable-20261104-68498bc`:

| Rule                                                                    | Trace                                              | `main`             | this PR      | `unstable`   |
| ----------------------------------------------------------------------- | -------------------------------------------------- | ------------------ | ------------ | ------------ |
| late fee, from `module-6-regulative.md`: 30 days, then 14               | pay at 5000, the first event                       | residual           | `BREACH`     | `BREACH`     |
|                                                                         | unrelated event at 31, pay at 5000                 | `BREACH`           | `BREACH`     | `BREACH`     |
|                                                                         | unrelated event at 4999, pay at 5000               | `FULFILLED`        | `BREACH`     | `BREACH`     |
|                                                                         | pay at 40, inside the grace period                 | residual           | `FULFILLED`  | `FULFILLED`  |
| three no-smoking windows, 0-5, 5-10, 10-15                              | smoke at 12, `WAITUNTIL` 20                        | residual           | breach at 12 | breach at 12 |
|                                                                         | `WAITUNTIL` 11, smoke at 12, `WAITUNTIL` 20        | breach at 12       | breach at 12 | breach at 12 |
| licence, from `module-a2-cross-cutting.md`, layers due at 335, 349, 409 | reinstate at 380, `WAITUNTIL` 500                  | residual           | `FULFILLED`  | `FULFILLED`  |
|                                                                         | `WAITUNTIL` 350, reinstate at 380, `WAITUNTIL` 500 | `BREACH` "revoked" | `FULFILLED`  | `FULFILLED`  |
| `WITHIN days - 30` at 20 days, then `MUST b WITHIN 3`                   | `b` at 1                                           | residual           | `FULFILLED`  | `FULFILLED`  |
| the same, then `SHANT b WITHIN 3`                                       | `b` at 1, then `a` at 2                            | residual           | breach at 1  | breach at 1  |

## Behaviour and rules (read in code, and pinned by `ok/deontic-breach-semantics.l4`)

- Expiry is strict: an event exactly at the deadline is in time (`jl4-core/src/L4/EvaluateLazy/Machine.hs:1279`).
- On expiry, `reoffer` (`Machine.hs:1327`) copies the event, puts it back on the event list and hands the list to the continuation, whose clock starts at the missed deadline, or at the rule's arming if that is later.
- A re-offered event is handed on to every layer it is past, until the first whose window is open. A hand-off whose deadline does not pass the clock where the stall began marks its copy in `reofferedEvents` with that time and how many hand-offs in a row failed to pass it; an unmarked event counts from the clock of the layer reading it, so a walk whose deadlines keep advancing marks nothing, and a mark goes when its copy can no longer be read. Past `maximumStalledReoffers`, 1,000 (`Machine.hs:650`), the run stops with an error, which is what ends a rule that names itself with a window never open.
- Routing at expiry: `SHANT` to `HENCE`; `MAY` to `LEST`, default `FULFILLED` (`Machine.hs:1351`); `MUST` and `DO` to `LEST`, or a `DeadlineMissed` breach when there is none. All of them count from the missed deadline, including the `HENCE` of a kept `SHANT`.
- `L4.StateGraph` draws the lapse of a `MAY` with a `WITHIN` and no `LEST` as a timeout edge to `FULFILLED`, the path the evaluator takes (`jl4-core/src/L4/StateGraph.hs:365`); a `MAY` with no `WITHIN` never lapses and gets no edge. `jl4-core/test/StateGraphLapseSpec.hs` pins both, and `mayDrink` and `breachInHence` in `jl4/examples/state-graphs/` are regenerated.
- A violated `SHANT` with no `LEST` breaches with its deadline equal to the event's time, a sentinel that reaches the wire (`Machine.hs:1419`). Its `LEST` counts from that act.
- Both operands breached (`Machine.hs:1453`): a breach is dated at the event that revealed it, not at its deadline. If separate events revealed the two, `RAND` reports the earlier and `ROR` the later. If one event revealed both, the usual case, they tie, and a tie, or a pair with a `LEST BREACH` (`ExplicitBreach`, which records no time), reports the left operand for `RAND` and the right for `ROR`, whichever deadline came first.
- A rule inside an expression prints on one line, with a rule under its `HENCE` or `LEST` in brackets (`jl4-core/src/L4/Print.hs:559`), and `#TRACE` prints with `AT`, `WITH` and one event to a line (`Print.hs:426`). `WITH`, `WHERE`, `BRANCH`, `LET` and an event use hard breaks, so such an operand keeps its lines, indented under `PARTY`. A rule's own value, as a residual, keeps its clause lines.
- The `ToJSON` instances of `NF`, `Value` and `ReasonForBreach` moved to the orphan module `L4.Evaluate.ValueLazyJSON`, because the breach renders its action with `prettyLayout` and `L4.Print` imports `L4.Evaluate.ValueLazy`.
- A `deadline_missed` object carries `eventParty`, `eventAction`, `timestamp`, `obligatedParty`, `obligationAction` and `deadline`. The old labels `deadline`, `now`, `elapsed`, `action` and `limit` named the wrong slots, and `action` was a derived `Show` of the AST.

## Measured against `main`

`l4 run` with `main`'s binary and this PR's over 3,453 files with a directive (`ok/`, `legal/`, `doc/`, and `legalese/commons` at `d468311a6`), each under `JL4_FIXED_NOW=2025-01-31T15:45:30Z` with `JL4_LIBRARY_PATH` unset.
3,246 ran on both sides; the other 207 stop at a parse, check or import error before evaluating on both sides, and so say nothing.
26 files changed, in 39 results, of five kinds:

| Kind                                                                                | Results | Example                                                                                       |
| ----------------------------------------------------------------------------------- | ------- | --------------------------------------------------------------------------------------------- |
| Printing only: a rule under `HENCE` or `LEST` on one line, bracketed                | 13      | `` LEST BREACH BY `the employer` `` becomes ``LEST (BREACH BY `the employer`)``               |
| One breach where two printed                                                        | 10      | `BREACH BY the transferee ... OR BREACH BY another party ...` becomes the right operand alone |
| The re-offer reached a residual, whose `WITHIN` now counts from the missed deadline | 8       | `` WITHIN `the days to pay` `` becomes `WITHIN 60`, one less than its 61                      |
| The re-offered event, or the new clock, moves the verdict                           | 4       | `contracts.l4`: `FULFILLED` becomes a breach at 9 of the fine due at 8                        |
| An `#ASSERT ... EQUALS FULFILLED` now meets a breach, so it cannot be evaluated     | 4       | commons `rtw-cases-core.l4:677`, a payment at 18 against a deadline of 17                     |

The exit code moved from 0 to 1 in the 3 files with that last kind (`rtw-cases-core.l4`, `qlt-cases-owner.l4`, `voca-cases-applicant.l4`), all in commons, whose encodings count from the revealing event; they exit 1 on `unstable` too.
The other verdicts are `gva-cases-core.l4` [195] and `probate-administration-act.l4` [433], a waiting `MAY` to `FULFILLED`, and `module-a2-cross-cutting-examples.l4` Test 4, a waiting `MAY` to the `BREACH` under its `HENCE`.
No changed result comes from a lapsed `MAY` taking `LEST` instead of `HENCE`, so `deontic-breach-semantics.l4` is the only evidence for that routing.

The same 39 results on the `unstable` binary, with `WAITUNTIL` respelled for it: 22 are equal, ignoring brackets and line breaks.
10 are the one-breach kind, where `unstable` names every failure (#411); it raises an internal error on the rule's name in 2 of them.
4 are the `#ASSERT` kind, with the same outcome but different addresses in the message.
3 could not be compared, because `unstable` raises that internal error (2) or refuses the file (1).

**Against `unstable`, generated.** 590,744 comparisons of a trace on a rule, on this PR's binary and the `unstable` one: three levels exhaustively over the modals, `HENCE` and `LEST`, four levels and windows of 0 and -1 sampled, rules with both branches filled, and `RAND`/`ROR` over two levels. Traces are events on and off the recomputed deadlines, with and without a later clock event, and clock events alone.
583,411 are identical, ignoring brackets and line breaks, and ignoring a phrase `unstable` adds when the floor engages (`but was only entered at`).
7,024 are `RAND`/`ROR` breaches where `unstable` names every failure, and this PR's one is among them.
309 differ only in printing.
None is unexplained.
Generators: `mgen3.py` and `mcmp3.py`, kept with the review, not in this tree.
The differences kept are those two: one breach against every failure named, and no note or phrase when the floor engages.

`l4 batch` against `l4 run`: each file with a `#TRACE` in that corpus, with an `@export` added.
241 files give `#TRACE` results under `l4 run`; `main` reads back 0 of the 24 in this repository's `ok/`, `legal/` and `doc/` (measured), and 230 of the 241 read back now, with 1,290 `#TRACE` results and no verdict different (fulfilled, breached or open).
Of the 11 that do not, 3 are in this repository: `legal/promissory-note.l4` and `doc/courses/advanced/module-a3-contracts-examples.l4` (`check/wrong-argument-count`), and `doc/courses/foundation/module-7-examples.l4` (`check/unknown-identifier`).
`CLAUDE.md` section 3.2.1's differential needs a harness `main` does not have, so this comparison stands in for it.

## Tests that pin it

- `jl4/examples/ok/deontic-breach-semantics.l4` and its four goldens. Each `#TRACE` says in a comment which rule it pins: the clock after a missed deadline with the late-fee traces, the `HENCE` of a kept `SHANT`, `MAY ... LEST BREACH`, two breaches at separate events and at one, mixed `RAND` and `ROR` in both orders, an event handed on through several layers to a third, a middle `WITHIN 0`, three prohibitions, and the floor.
- `jl4/examples/ok/deontic-stalled-chain.l4`: a rule naming itself with `WITHIN 0` and with a negative `WITHIN`, refused, and with a window of its own, which ends.
- `legal/promissory-note.l4` (a comment re-synced to the new output) and two of its goldens, `ok/contracts.golden` and `legal/ceo-performance-award.golden`.
- `jl4/tests-cli/Main.hs` under "l4 batch": "serializes a #TRACE breach with correctly-labeled fields", with `fixtures/breach-trace.l4` and `fixtures/breach-inputs.json`, "agrees with l4 run on every #TRACE of the deontic breach fixture", which also pins the printing of `#TRACE` with several events and of a rule under `HENCE` and `LEST`, and "reads back a rule whose clauses hold WITH, WHERE, BRANCH and LET", with `fixtures/batch-rule-operands.l4`.

## Limits and known defects

- A both-breached `ROR` names only one party until #411 reaches `main`. `qda-cases-buyer.l4` [81], `BREACH BY the transferee ... OR BREACH BY another party to the transaction`, now says only `another party to the transaction`.
- The same rule applied twice to the same clock and events under a `RAND` or `ROR` is evaluated once, however it is reached: written twice, `x RAND x` (`sameRule`, `Machine.hs:768`), through a second name, `x RAND (the same rule)`, through a parameter, or from two rules that name each other. Each operand is applied through a memo keyed by the rule's syntax node, what every name it uses denotes, the clock and the events, all read without evaluating anything (`applyOperand`, `Machine.hs:1549`, and NOTE [Applying RAND and ROR operands once], `Machine.hs:415`). Without it, each window a late event is past doubled the work: `x` and `y`, each `WITHIN 1 LEST (x RAND y)`, start `x` and `y` again from both `LEST`s at every window. The memo is emptied at each directive and when the temporal context changes.
- When both operands of a `RAND` or `ROR` return the very same value, the compound is that value, and a residual compound over the same two values is made once (NOTE [One residual for the same operand twice], `Machine.hs:591`). Assumed, not ruled, like `sameRule`: an open contract prints one copy of a rule where the tree had several identical ones. With `x` and `y` above, a `WAITUNTIL 12` leaves 2 obligations, as on `main`, where `f300bca69` printed 2,048; the aliased `x` with 13 events in time leaves 1, where `main` printed 8,192. Sameness is by object identity, so two equal-looking residuals reached separately stay two.
- By construction, not measured: a trace (`#EVALTRACE`) shows an operand answered from the memo returning at once, without the steps of the first application, and a `FETCH` or `POST` in such a rule's `PROVIDED` is not made again for it.
- Under a `RAND` or `ROR` that names a rule other than by itself, each window an event is past holds the compound's frame until the window after it is evaluated, as on `f300bca69`; the memo's key rides in that frame and adds none. So an event a million windows late exceeds the frame limit (1,000,000; `JL4_MAX_FRAME_DEPTH` raises it) and the run stops with "Stack overflow": `x` and `y` above answer at `WAITUNTIL 990000`, in 5.0 s and 2.1 GB, and the aliased `x` with its second event at 990,000, in 2.6 s and 1.6 GB. `main` answers both in 0.02 s; `f300bca69` did not finish either: it was stopped at 60 s, at 10.8 GB for `x` and `y` at `WAITUNTIL 40` and at 8.6 GB for the aliased `x` with its second event at 30.
- The memo keeps an entry for every operand it applies, until the directive ends. On a chain that was already linear, `x` with `WITHIN 1 LEST (x RAND z)` and `z` a rule that names neither, the answer is the same as on `f300bca69` but costs more memory and, at the far end, time: at `WAITUNTIL 100000` 6.3 s and 351 MB against 5.8 s and 201 MB, and at 700,000 73 s and 2.1 GB against 37 s and 914 MB (`main`: 0.02 s, since it counts the `LEST` from the event). Most of that time is printing a residual of one obligation per window, on both.

  Measured on `l4 run`, best of three unless marked, on 2026-11-18, against `main` at `8500b4d21`, this PR's previous head `f300bca69`, and this PR. `x'` is `the same rule MEANS x`; "left" counts the obligations in a residual.

  | Rule and trace                                                                | `main`            | `f300bca69`                  | this PR        |
  | ----------------------------------------------------------------------------- | ----------------- | ---------------------------- | -------------- |
  | `WITHIN 1 HENCE (x RAND x') LEST (x RAND x')`, events at 0 and 12             | 0.02 s, 4 left    | 1.0 s, 8,192 left            | 0.02 s, 1 left |
  | the same, events at 0 and 30                                                  | 0.02 s            | past 60 s, 8.6 GB (one run)  | 0.02 s         |
  | the same, events at 0 and 100,000                                             | 0.02 s, 46 MB     | not run                      | 0.30 s, 198 MB |
  | the same, 13 events in time, 1 apart                                          | 1.0 s, 8,192 left | 1.0 s, 8,192 left            | 0.03 s, 1 left |
  | `x`, `y` each `WITHIN 1 LEST (x RAND y)`, `WAITUNTIL 12`                      | 0.02 s, 2 left    | 0.18 s, 2,048 left           | 0.02 s, 2 left |
  | the same, `WAITUNTIL 20`                                                      | 0.02 s            | 46 s, 1.3 GB (one run)       | 0.02 s         |
  | the same, `WAITUNTIL 40`                                                      | 0.02 s            | past 60 s, 10.8 GB (one run) | 0.02 s, 2 left |
  | the same, `WAITUNTIL 100,000`                                                 | 0.02 s, 46 MB     | not run                      | 0.50 s, 210 MB |
  | `WITHIN 1 HENCE (x RAND x) LEST (x RAND x)`, events at 0 and 20               | 0.02 s            | 0.02 s                       | 0.02 s         |
  | `WITHIN 1 HENCE (x RAND x) LEST x`, 14 events 10 apart                        | 0.02 s            | 0.02 s                       | 0.02 s         |
  | `MAY ... WITHIN 1 HENCE (x ROR x) LEST (x ROR x)`, events at 0, 10, 20 and 30 | 0.02 s            | 0.02 s                       | 0.02 s         |
  | `WITHIN 1 LEST x`, one event a million windows late                           | 0.02 s, 45 MB     | 0.29 s, 45 MB                | 0.29 s, 45 MB  |
  | `WITHIN 0 LEST (MUST b WITHIN 1 LEST x)`, a million windows late              | 0.02 s, 45 MB     | 1.3 s, 60 MB                 | 1.3 s, 61 MB   |
  | `WITHIN 1 HENCE (x RAND x) LEST x`, 14 events in time, 0.5 apart              | 1.4 s, 72 MB      | 0.02 s                       | 0.02 s         |

  `jl4-core/test/LateEventScaleSpec.hs` holds the second and the seventh rows, with their counts of 1 and 2, the tenth to the twelfth, the ninth with its second event at 30, and `x n` and `y n`, each `WITHIN n LEST (x n ROR y n)`, at `WAITUNTIL 40` with its count of 2, each to a time limit of 20 s. That parameterised pair took 0.25 s and left 2,048 obligations at `WAITUNTIL 12` on `f300bca69`.

- A rule that names itself with a window never open used to leave a residual on `main`; it is now an error.
- `jl4-mlir`'s runtime (`runDeontic` in `jl4-mlir/runtime/jl4-runtime.mjs`) routes an expiry by the same table, counts what follows from the missed deadline and offers it the revealing event.
  The `deadline:` cases in `jl4-mlir/runtime/jl4-runtime.test.mjs` give the verdicts `l4 run` gives for the same traces.
  A `MAY` whose window has not yet closed is left waiting there too, where `main`'s runtime answered `FULFILLED`: the cases at `jl4-mlir/runtime/jl4-runtime.test.mjs:552-580` pin a permission open, lapsed and used.
  On 2026-11-18, `jl4-mlir/test/fixtures/deontic-permission.l4` gave byte-identical answers on `jl4-service` and the WASM runtime for it open, lapsed and used (`jl4-mlir/scripts/parity-harness.mjs`), and 2 of its 5 cases differed on the old runtime.
  That was true before #779 merged into `main` on 2026-12-02, and it cannot be measured on this tree or on `main` now.
  The export check refuses an `@export` whose result is a `DEONTIC`, as a warning that leaves the rule out of a deployment (`jl4-core/src/L4/Export.hs:486-487` and `:515`; `withoutRefused`, which `jl4-mlir/src/L4/MLIR/Schema.hs:415` applies as well), and `jl4-service` no longer runs a contract rule.
  So the harness prints `[deploy-fail]  deontic-permission: deploy deontic-permission not ready`, then `PARITY OK`, and exits 0 with nothing compared; this was run on this tree on 2026-12-03.
  That is the harness's own code, on `main` too: `jl4-mlir/scripts/parity-harness.mjs:250-253` turns a deploy failure into `continue`, `:455` counts only `differs` and `wasm-error` as failures, and `:479` exits 0.
  The same holds for the other three `deontic-*.l4` fixtures: `l4 check` on this tree refuses all four, and `main`'s binary refuses `deontic-sale.l4`.
  The only check that reaches `runDeontic` now is `jl4-mlir/runtime/jl4-runtime.test.mjs`, and `jl4-mlir/README.md:105` says no export carries a contract rule.
  The fixture is kept as the source and the cases (`deontic-permission.cases.json`) of those three states, for when a contract rule can be deployed again.
- `-- expect:` comments in commons now describe `main`'s old output, and 4 of its `#ASSERT`s now fail. See the stale list in this PR's description; commons pins a released `l4`, so nothing there moves until a release carries this.
- For a `WAITUNTIL`, `l4 batch --json` gives `eventParty` as `NEVERMATCHESPARTY` and `eventAction` as `NEVERMATCHESACT`. `obligationAction` is the action as written: `MUST pay n`, with the input's name and not its value. `doc/tutorials/getting-started/l4-cli.md` says so.
