# Breach semantics at deadlines and in `RAND`/`ROR` (as built)

As built on `main` by #817, measured on `main` at `4c887e0db`.
Source spec: none.
Differences from the source spec: not applicable.

Status, 2026-12-23, after the merge of #817 into `unstable`: partly a record of `main`, not of this tree.
`unstable` had these semantics before #817 (the clock after a missed deadline since 2026-09-16, a lapsed `MAY` taking its `LEST` since 2026-07-06, the re-offered event and the refusal of a stalled chain), built on its own evaluator, and the merge kept that evaluator.
This tree therefore differs from `main` as #817 left it, in these ways; the sentences below say where each one matters, and a sentence that cites a line of `Machine.hs`, `Print.hs` or another source file cites `main`'s line, which does not hold here:

- **Both operands of a `RAND` or `ROR` breached.** This tree follows R-T3 and ruling S4 of 2026-12-16 (Semantics Rulings, `specs/todo/EVERY-EACH-QUANTIFIER-SPEC.md`, NORM-LOG-SPEC §6.1): a `RAND`'s breach names every failure of both operands, duplicates kept, and an `ROR`'s names only the failures of the operand that decides it, both on a tie. Each is dated at the failures' effective instants, not at the event that revealed them: the JSON says it (`effective`), and so does the `AT` of an explicit breach. The text of a breach of a missed deadline still prints the event that revealed it after `at`, and each failure's own deadline after `which was at`, so with `WAITUNTIL 20` and deadlines at 10 and 15 it says "at 20" and "which was at 10". `main` reports one breach, dated at the revealing event.
- **No operand memo, no `sameRule`, no de-duplicated residual.** `main` applies an operand that is the same rule at the same clock and events once, evaluates `x RAND x` as `x` (`sameRule`), and prints each object of a residual once. This tree does none of these. `sameRule` assumes that `x RAND x` is `x`, which R-T3 does not (a failure named twice is kept twice). The memo is keyed by the clock and the events an operand is applied to, and on this tree an operand of a `RAND` or an `ROR` takes the events one at a time (`Lockstep`, NORM-LOG-SPEC N10 and N17), so it does not carry over as it is. The sections "Measured against `main`" and "Limits and known defects" that count obligations left, the memo and its keys describe `main`. On this tree a rule that names itself on both sides of a `RAND` or `ROR`, or a pair of rules that name each other, leaves more obligations for each window an event is past. What stops it depends on the shape: with the rule under both the `HENCE` and the `LEST`, `l4 run` stops it at the limit of open obligations (10,000, `--max-open`); with a `RAND` under the `LEST` alone, it stops at the step limit (10,000,000 steps, `--max-steps`), after about 2 GB of memory at 26 windows; with an `ROR` under the `LEST` alone, it stops at the same step limit, after about 1.5 GB of memory at 26 windows (see "Limits and known defects").
- **`l4 batch` runs a `#TRACE`.** On this tree a row of `l4 batch` runs the file's `#TRACE`s before its own `#EVAL`, and its `output` lists every directive's result, a breach among them. #1043's drop of it is not on this tree.
- **The printer is `unstable`'s,** not the one #1023 gave `main`. `main`'s line layout of a result (`prettyResidualObligation`, and the breaks that `prettyResidualOp` makes) is not here, and the examples of `ResidualPrintScaleSpec` that pin where lines break are pending (`itOnMain`). The brackets are here: a residual `RAND` or `ROR` puts an obligation that the connective follows in brackets (`printRJoin`), as `main`'s `prettyResidualOp` does, because an obligation ends in its `HENCE` or `LEST`, and `… HENCE FULFILLED RAND PARTY Bob …` reads as `HENCE (FULFILLED RAND (PARTY Bob …))`, which is another contract. The spelling is this tree's, `RAND` and `ROR` where `main` prints `AND` and `OR`, and a part that is itself a residual of two parts is in brackets when it comes first, so `(a RAND b) RAND c` prints with its grouping showing and `main` prints one chain.
- **A re-offered copy of an event carries its `Reoffered` mark for every hand-off**, not only a stalled one, because the deontic step log reads the mark to say that a look was of a re-offered copy, and the marks are kept until the directive ends. `main` marks only a stalled hand-off and drops a mark with its copy, which keeps a walk of many windows small: a rule `WITHIN 1 LEST x` with one event 500,000 windows late has 212 MB resident on this tree.
- **`L4.StateGraph` captions the lapse of a `MAY` `lapses`,** where `main` captions it `timeout`.
- **The refusal of a stalled chain** has this tree's wording, which also names an anchored deadline no later than the one just missed.
- **A breach's JSON** carries the blame arrays besides the labels below: `obligatedParties`, `failures`, `anchor`, `decisive`, `effective`, `observed`.
- **`jl4-mlir`'s runtime** refuses a prohibition (`MUSTNOT`), as it did, and routes a lapse as the core does.

What the behaviour below rests on:

- The clock after a missed deadline starts at that deadline, not at the event that revealed it. Counting from the revealing event turned a residual on `main` into a false `FULFILLED`: a payment on day 5000 discharged a grace period that closed on day 44.
- The event is handed on, layer by layer, and a chain whose deadlines stop advancing is refused after 1,000 hand-offs (the `Reoffered` mark and `maximumStalledReoffers`). An event can properly pass several expired layers, and dropping it at the second gave false verdicts.
- The clock is floored at the failed rule's arming, so a computed negative `WITHIN` cannot count a cure from before the rule began. The result says when it engages, in a note: "An obligation, MUST pay 1, was entered at 0, after its own deadline of -10, so it could never be met in time: it fails at 0, when it was entered" (the two `cure after a negative window` results of `ok/deontic-breach-semantics.golden`). `main` gives no note.
- On `main`, a rule inside an expression prints on one line with `group` and `hang`, with every break an operand needs made hard, and in brackets under `HENCE` and `LEST`. This tree's printer brackets a rule under `HENCE` and `LEST` as well; see the status above.
- The docs are rewritten where `main`'s pages teach `main`'s earlier behaviour.

## What it does

- A missed deadline no longer swallows the event that revealed it.
  The event is offered to the rule that follows, so a late payment that is the first thing recorded can discharge the `LEST` reparation it was written for, if it falls inside that reparation's window.
- The rule after a missed deadline counts from that deadline. With `MUST pay 1000 WITHIN 30 LEST (MUST pay 1100 WITHIN 14)`, the 14 days close on day 44, whenever the miss came to light.
- A lapsed `MAY` goes to its `LEST`, by default `FULFILLED`. `HENCE` is taken only when the permission is exercised.
- Two breached operands of `RAND` or `ROR`, of any kind, report a breach instead of a residual that prints `BREACH ... OR BREACH ...`. On `main` it is one breach; on this tree a `RAND`'s names every failure and an `ROR`'s the failures of the operand that decides it (see the status above).
- The JSON that `evalDirectiveResultToJsonWithFields` writes for a missed deadline labels its fields by what they hold.
  A row of `l4 batch` carries it for every `#TRACE` of the file that ends in a breach: see "Where the breach JSON is written".
- The printer that `l4 batch` prints a module with reads a `#TRACE` back, with its events and the rules under its `HENCE` and `LEST`: `PrintRoundtripSpec` prints three files of `#TRACE`s and runs the printed text, and `l4 batch` runs the `#TRACE`s of the printed module (`tests-cli`, "l4 batch").

`main`'s binary before #817 and #817's, as measured on `main`. The late-fee and no-smoking traces are pinned on this tree by `ok/deontic-breach-semantics.l4`, and give the answers of the right-hand column here too; the other rows were not repeated on this tree:

| Rule                                                                    | Trace                                              | `main`             | this PR      |
| ----------------------------------------------------------------------- | -------------------------------------------------- | ------------------ | ------------ |
| late fee, from `module-6-regulative.md`: 30 days, then 14               | pay at 5000, the first event                       | residual           | `BREACH`     |
|                                                                         | unrelated event at 31, pay at 5000                 | `BREACH`           | `BREACH`     |
|                                                                         | unrelated event at 4999, pay at 5000               | `FULFILLED`        | `BREACH`     |
|                                                                         | pay at 40, inside the grace period                 | residual           | `FULFILLED`  |
| three no-smoking windows, 0-5, 5-10, 10-15                              | smoke at 12, `WAITUNTIL` 20                        | residual           | breach at 12 |
|                                                                         | `WAITUNTIL` 11, smoke at 12, `WAITUNTIL` 20        | breach at 12       | breach at 12 |
| licence, from `module-a2-cross-cutting.md`, layers due at 335, 349, 409 | reinstate at 380, `WAITUNTIL` 500                  | residual           | `FULFILLED`  |
|                                                                         | `WAITUNTIL` 350, reinstate at 380, `WAITUNTIL` 500 | `BREACH` "revoked" | `FULFILLED`  |
| `WITHIN days - 30` at 20 days, then `MUST b WITHIN 3`                   | `b` at 1                                           | residual           | `FULFILLED`  |
| the same, then `SHANT b WITHIN 3`                                       | `b` at 1, then `a` at 2                            | residual           | breach at 1  |

## Behaviour and rules (read in code, and pinned by `ok/deontic-breach-semantics.l4`)

This section describes this tree. Code is cited by module and function.

- Expiry is strict: an event exactly at the deadline is in time (the strict comparison at the expiry in `backwardContractFrame`, `jl4-core/src/L4/EvaluateLazy/Machine.hs`).
- On expiry, `reofferResolve` copies the event, puts it back on the event list and hands the list to the continuation, whose clock starts at the missed deadline, or at the rule's arming if that is later (`clockR`).
- A re-offered event is handed on to every layer it is past, until the first whose window is open. Each copy carries a `Reoffered` mark, set by `markReoffered` and read back as `ev'reoffered`, with the latest deadline it has revealed the expiry of and how many hand-offs in a row failed to pass it. Past `maximumStalledReoffers`, 1,000, the run stops with `stalledChainRefusal`, which is what ends a rule that names itself with a window never open (`ok/deontic-stalled-chain.l4`).
- Routing at expiry: `SHANT` to `HENCE`; `MAY` to `LEST`, default `FULFILLED`; `MUST` and `DO` to `LEST`, or a `DeadlineMissed` breach when there is none. All of them count from the missed deadline, including the `HENCE` of a kept `SHANT`.
- `L4.StateGraph` draws the lapse of a `MAY` with a `WITHIN` and no `LEST` as an edge captioned `lapses` to `FULFILLED`, the path the evaluator takes; a `MAY` with no `WITHIN` never lapses and gets no edge (`lestArmWording`). `jl4-core/test/StateGraphLapseSpec.hs` pins both, and `mayDrink` and `breachInHence` in `jl4/examples/state-graphs/` draw the edge.
- A violated `SHANT` with no `LEST` breaches with its deadline equal to the event's time, a sentinel that reaches the wire (`Contract10`, the `DMustNot` branch). Its `LEST` counts from that act.
- Both operands breached: a `RAND` is lost at the earlier effective instant of the failures and names every failure of both operands, in the order the operands are written, duplicates kept; an `ROR` is lost at the later and names the failures of the operand that decides it, both on a tie (`combineBlame`; ruling S4). A breach dated at the event that revealed it, a tie left to the left operand for `RAND` and the right for `ROR`, is `main`'s reading and not this tree's.
- A rule under a `HENCE` or `LEST` in an expression is in brackets in the text this tree prints; see the status above for what is `main`'s printer and not this tree's.
- The `ToJSON` instances of `NF`, `Value` and `ReasonForBreach` are in the orphan module `L4.Evaluate.ValueLazyJSON`, because the breach renders its action with `prettyLayout` and `L4.Print` imports `L4.Evaluate.ValueLazy`.
- A `deadline_missed` object carries `eventParty`, `eventAction`, `timestamp`, `obligatedParty`, `obligationAction` and `deadline`, and the blame arrays of the status above. The old labels `deadline`, `now`, `elapsed`, `action` and `limit` named the wrong slots, and `action` was a derived `Show` of the AST. A party or an action that carries data is written in it with its field names, as in a result (`ValueLazyJSON.hs`, `reasonToJson`).

## Where the breach JSON is written

`evalDirectiveResultToJsonWithFields` (`jl4-core/src/L4/EvaluateLazy.hs`), through `nfToJsonWithFieldNames`, writes it, and `jl4-core/test/BreachJsonSpec.hs` holds its labels.
Its callers outside the tests are `l4 batch` (`jl4/app/L4/Cli/Batch.hs`, `encode`) and `l4 list-exports` (`jl4/app/L4/Cli/ListExports.hs`).

- A row of `l4 batch` is the answer of an export, and `output` lists the result of every directive the row ran. On this tree the row runs the file's `#TRACE`s too, so a `#TRACE` that ends in a breach puts one in `output`: `l4 batch jl4/examples/ok/deontic-breach-semantics.l4 --inputs jl4/tests-cli/fixtures/breach-inputs.json` gives `{"result":{"breached":{"anchor":0,"decisive":[0],"effective":10,"failures":[...],"observed":20,"parties":["Bob"],"party":"Bob","reason":"missed second","type":"explicit_breach"}},"trace":null}` as its first result (measured on this tree, 2026-12-23).
- The answer of the exported function is the last result of the row. It holds no breach, because an `@export` whose result is a `DEONTIC`, or any type that holds one, is refused with `check/export-deontic-type` (`jl4-core/src/L4/Export/Shape.hs`; read from the code, and probed on `main` on 2026-12-18 and not on this tree).

Nothing else writes it for a user. Read from the code of this tree on 2026-12-23, and probed for `l4 run --json` only on `main`:

- `l4 run --json` writes each result as text (`evalResultToJson`, `jl4/app/L4/Cli/Run.hs`). A `#TRACE` that ends in a breach gives `"kind": "value"` and a string that begins `DEONTIC BREACHED:`.
- The REPL has no encoder of a result to JSON. `l4Eval` and `l4EvalDirective` in `jl4-core/src/L4/API.hs`, the browser editor's evaluation, send `prettyLayoutNF` text.
- The language server's result panel has a writer of its own, `nfToJson` in `jl4-lsp/src/LSP/L4/Inspector.hs`.
- `jl4-service` writes a breach with `serializeBreachReason` (`jl4-service/src/Backend/Jl4.hs`), for a result that a deployed export gives, and no deployed export gives one: it refuses an `@export` that returns a `DEONTIC`.
  This is from the code and the service's tests; no running service was probed.
- The positional `ToJSON` instances of `NF`, `Value` and `ReasonForBreach` in `ValueLazyJSON.hs` are used by no code of this tree that was found, and by the test harness `jl4/tests-agreement` on `main`.

A breach's party and action that carry data are written with their field names, as a result writes them (`nfToJsonWithFieldNames`, through `reasonToJson` in `jl4-core/src/L4/Evaluate/ValueLazyJSON.hs`).

## Measured against `main`

This section is `main`'s: the measurements compare `main`'s binary with #817 as it was merged there, and were not repeated on this tree.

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

The exit code moved from 0 to 1 in the 3 files with that last kind (`rtw-cases-core.l4`, `qlt-cases-owner.l4`, `voca-cases-applicant.l4`), all in commons, whose encodings count from the revealing event.
Six files added to commons since then move from 0 to 1 as well, measured on 2026-12-22 at commons `61f5bb15`:

- `wirc-cases.l4`, `taa-cases.l4` (Transport Accident Act 1986) and `mai-cases-claimant.l4` have an `#ASSERT ... EQUALS FULFILLED` of the last kind in the table.
- In `maia-cases-claims.l4`, `rp-cases.l4` and `mva-cases-insured.l4`, 7 assertions fail because the answer to an exported question changes: the question runs a rule with `EVALTRACE` and reads whether it ends `FULFILLED`.
  The first two take a day off the period under `LEST`, because on `main` it starts at the event that revealed the miss, one day after the deadline.
  It now starts at the deadline, so an act on the last day is answered as out of time.
  In the third, the duty under `LEST` asks for the same act as the first duty and has no deadline, so one late payment now meets it, and the answer is that the payment was in time.

These encodings have to change with this PR: the first two count the whole period under `LEST`, and the third compares the day of the act with the deadline.
The other verdicts are `gva-cases-core.l4` [195] and `probate-administration-act.l4` [433], a waiting `MAY` to `FULFILLED`, and `module-a2-cross-cutting-examples.l4` Test 4, a waiting `MAY` to the `BREACH` under its `HENCE`.
No changed result comes from a lapsed `MAY` taking `LEST` instead of `HENCE`, so `deontic-breach-semantics.l4` is the only evidence for that routing.

`l4 batch` against `l4 run`: each file with a `#TRACE` in that corpus, with an `@export` added, measured while `l4 batch` still ran a `#TRACE`.
Since #1043 it leaves one out, so this comparison cannot be repeated through it; `PrintRoundtripSpec` holds it for two files (see "Tests that pin it"), by printing the module with its `#TRACE`s and running the printed text.
241 files give `#TRACE` results under `l4 run`; `main` reads back 0 of the 24 in this repository's `ok/`, `legal/` and `doc/` (measured), and 230 of the 241 read back now, with 1,290 `#TRACE` results and no verdict different (fulfilled, breached or open).
Of the 11 that did not, 3 are in this repository: `legal/promissory-note.l4` and `doc/courses/advanced/module-a3-contracts-examples.l4` (`check/wrong-argument-count`), and `doc/courses/foundation/module-7-examples.l4` (`check/unknown-identifier`).
The first two failed because an argument of an action that has parts of its own, `(EXACTLY ...)`, printed without its brackets and read back as part of the arguments after it (`Print.hs`, `patternArguments`).
They read back since the printer brackets it, with an `@export` added to each (measured on 2026-12-15 on these two files only; the other nine were not run again, and the 230 above is the count before the change).
The head of a `FOLLOWED BY` is bracketed when it is a `FOLLOWED BY` or an `EXACTLY` too: written bare, `(a FOLLOWED BY b) FOLLOWED BY rest` reads back as `a FOLLOWED BY (b FOLLOWED BY rest)`, which matches a list of two or more, and `(EXACTLY 1) FOLLOWED BY rest` as an `EXACTLY` of `1 FOLLOWED BY rest`.
So is a constructor at the head whose last argument is an `EXACTLY`: bare, `(Pair a (EXACTLY 1)) FOLLOWED BY rest` reads back as `Pair a (EXACTLY (1 FOLLOWED BY rest))`, which does not check.
`batch-action-args.l4` has all three, the last at the head and in the tail of a `FOLLOWED BY`; the first answers a different verdict if it is not bracketed (measured on 2026-12-15).

## Tests that pin it

- `jl4/examples/ok/deontic-breach-semantics.l4` and its four goldens. Each `#TRACE` says in a comment which rule it pins: the clock after a missed deadline with the late-fee traces, the `HENCE` of a kept `SHANT`, `MAY ... LEST BREACH`, two breaches at separate events and at one, mixed `RAND` and `ROR` in both orders, an event handed on through several layers to a third, a middle `WITHIN 0`, three prohibitions, and the floor.
  Its answers for a `RAND` and an `ROR` that are both breached are this tree's (ruling S4), not `main`'s.
  It ends in an `@export` so that `l4 batch` has a function to call; the rule that names itself with a window never open is in `ok/deontic-stalled-chain.l4`, because a row of `l4 batch` runs every `#TRACE` of the file and a refused chain makes the row an error.
- `jl4/examples/ok/deontic-stalled-chain.l4`: a rule naming itself with `WITHIN 0` and with a negative `WITHIN`, refused, and with a window of its own, which ends.
- The goldens `jl4/examples/ok/tests/contracts.golden`, `jl4/examples/legal/tests/ceo-performance-award.golden` and `jl4/examples/legal/tests/promissory-note.golden`, which hold results of rules with a `HENCE` or `LEST`: unchanged by the merge, which brought no change to what this tree prints for them.
- `jl4/tests-cli/Main.hs` under "l4 batch": "reads back a rule whose clauses hold WITH, WHERE, BRANCH and LET", with `fixtures/batch-rule-operands.l4` and `fixtures/breach-inputs.json`; "reads back a rule whose action has an EXACTLY or a constructor on an argument before the last", with `fixtures/batch-action-args.l4` and `fixtures/batch-action-args.json` (it checks the row's status and its last result, the answer of the exported function); and "reads back every rule of the deontic breach fixture".
  A row runs the file's `#TRACE`s, so these three show that the printed rules parse and check and that the row succeeds; what each `#TRACE` answers once printed is held in `jl4-core-test`.
  `batch-action-args.l4` gives the recipient of an action the type `Payee` and not `Party`: the checker takes a field of type `Party` for the one who performs the action (`check/regulative-actor-mismatch`).
- `jl4-core/test/PrintRoundtripSpec.hs`, "prettyLayout output re-parses into rules that give every #TRACE the answer it had": the module of `fixtures/batch-action-args.l4` (12 `#TRACE`s), of `ok/deontic-breach-semantics.l4` and of `fixtures/batch-rule-operands.l4` (5), printed with `prettyLayout` and its `#TRACE`s kept, gives each `#TRACE` the answer the file gives.
- `jl4-core/test/BreachJsonSpec.hs`: a `#TRACE` that ends in a breach, as `evalDirectiveResultToJsonWithFields` writes it, with the labels of a missed deadline and the field names of a party or an action that carries data.
- `jl4-core/test/StateGraphLapseSpec.hs`: the lapse edge of a `MAY` with and without a `WITHIN`, a `HENCE` and a `LEST`.
- `jl4-core/test/LateEventScaleSpec.hs`: an event 500,000 windows late reaches the window it is in, a `RAND` of a rule with itself, however the second is reached, gives the verdict the rule gives, and a recursion 200,000 calls deep outside any contract runs in time. `main`'s other cases there count the obligations a memo leaves, and are not run here.
- `jl4-core/test/ResidualPrintScaleSpec.hs`: where the brackets stand in the text of a residual `RAND` or `ROR` of obligations, in a result that was traced and in one that was not, with 12 shapes whose printed text, read back as a rule, gives the same answers as the contract written under six sets of events (they are #817's 17 examples of brackets, in this tree's spelling, and the read-back is new). `main`'s examples of where a result's lines break are pending (`itOnMain`), 14 of them.
- `jl4-mlir/runtime/jl4-runtime.test.mjs`, the `deadline:` cases: a lapsed permission takes its `LEST` (default `FULFILLED`), a duty its `LEST` (default `BREACH`), and the rule that follows counts from the missed deadline and is offered the event; a permission whose window is open is still waiting. `main`'s four cases for a prohibition are not here: this tree's runtime refuses a prohibition.

Not here: `jl4-core/test/OperandMemoSpec.hs` and `OperandKeySpec.hs`, which compare the answers of `main`'s evaluator with and without its operand memo.

## Limits and known defects

- **A rule that names itself on both sides of a `RAND` or `ROR`, or rules that name each other, leave more obligations for each window an event is past.** Nothing evaluates the repeated operand once. Measured with the evaluator of this tree on `` `x` MEANS PARTY Alice MUST tick WITHIN 1 LEST (`x` RAND `x`) `` and one event by Alice at 14, 18, 22 and 26: `l4 run` takes about 0.1 s, 1 s, 18 s and, at 26, runs to the step limit and stops with "I stopped evaluating: it took more than 10000000 steps" (about 2 GB resident, with other jobs running on the host, so the seconds are rough and the doubling is the finding). With `HENCE (x RAND x)` as well as the `LEST`, `l4 run` stops after a few windows with "more than 10000 obligations were open at once" (`--max-open`). `l4Eval` applies the counted budgets of the editor (`EL.withCountedBudgets`: the limits of open obligations and of steps; `jl4-core/src/L4/API.hs`, read from the code and not run), so it has limits where `main`'s has none. `main` with #817 evaluates `x RAND x` as `x` (`sameRule`), so the first does not grow there.
- **The same with an `ROR`, `` `x` MEANS PARTY Alice MUST tick WITHIN 1 LEST (`x` ROR `x`) ``, grows as fast, and the default step limit stops it.** One event at 14 gives `FULFILLED` at once, at 18 in a few seconds, and at 26 and at 30 `l4 run` stops with "I stopped evaluating: it took more than 10000000 steps" (`eval/too-many-steps`), after 54 s and 47 s and about 1.5 GB resident (the host was busy, with a load average of 6 to 20, so the seconds are rough). `main` with #817 answers `FULFILLED` at once, for this and for the `RAND` form.
- **An event a million windows late stops with "Stack overflow: Recursion depth of 1000000 exceeded".** Each hand-off leaves a `RestoreCurrentParty` frame (the ledger's party threading), and the frame limit is 1,000,000. `` `x` MEANS PARTY Alice MUST tick WITHIN 1 LEST `x` `` with one event at 500,000.5 answers `FULFILLED` in 1.3 s and 212 MB resident, and with one at 1,000,000.5 stops with that error after 2.5 s. `main` with #817 answers a million windows in 0.29 s (its table of rules and traces, in `main`'s page named below). `JL4_MAX_FRAME_DEPTH` raises the limit.
- Every re-offered copy of an event keeps its `Reoffered` mark until the directive ends (status above); on a walk of 500,000 windows the marks are about 35 MB of the 212 MB (measured by dropping a mark with its copy, which left 177 MB and cost 13% more time, and was not kept).
- A `#TRACE` that ends in a breach gives an `l4 batch` row a breach in `output`; the answer of the exported function is the last result.
- `main`'s page, as #817 left it (`git show e9c9e05460:specs/as-built/eval-breach.md`), holds what the operand memo does and costs, measured on `main`: the keys and their budgets, the tables of obligations left by argument shape, the residual that lists each object once, and the rulings of 2026-12-19 on the doubling that remains there. None of it describes this tree. Whether `unstable` takes any of it is open: `sameRule` and the de-duplicated residual change what an `x RAND x` names, which R-T3 keeps twice, and the memo is keyed by the events an operand is applied to, which a `RAND` and an `ROR` here take one at a time.
