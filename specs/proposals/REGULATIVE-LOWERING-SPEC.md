# Regulative Lowering: an explicit transition system from the evaluator, then the backends

Status, checked 2026-12-29 against `unstable` 3e958e4345: built: `l4 explore`, which lists every position a contract can reach (§4), checks a property of all of them (`--always`, `--reachable`, `--stays`, §5) and writes the graph for other tools (`--emit DIR`: `.aut`, `.tla`, `.smv`, `.pnml`, `.dot`, §6).
Pull request #759 was merged into `unstable` on 2026-10-27.
Not built: a job in CI that runs those other tools, and the classes of open-ended numbers that the amendment to R-L4 asks for (`SYMBOLIC-OPEN-ACTS-SPEC.md`).
`main` has no `l4 explore`.

> What is built, for a reader who starts from `main` (checked 2026-12-30): [every position that a contract can reach](../as-built/explore.md).
> Where this record differs from that page, the page is right.

**Status (older):** Proposal, written 2026-10-25. **On this branch the work packages WP0 to WP6 of §8 are built and committed, and so are the companion's WPO0 to WPO6.** Pull request #759 proposed them, and was merged into `unstable` on 2026-10-27.
This tree was the branch `mengwong/lowering-integ`, pushed to `legalese/l4-ide` on 2026-10-27: the merge of `mengwong/lowering-explore` (`232efd48f`) and `mengwong/lowering-ledger` (`bae8b7525`) onto `unstable` (`63254397f`, fetched 2026-10-26), and then of `unstable` at `1b975bc90` (2026-10-27). The two branches it merges are local only: everything on them is in this branch's history.
That last merge brought in #756, #757 and #758. `git merge-tree` found no conflict in it; #758's tests in `jl4-service/test/IntegrationSpec.hs` and #757's edit of `jl4/tests-cli/Main.hs` sit beside this branch's edits to the same two files, and `cabal build all` passed on the result (exit 0). Every check quoted below ran before it, except what the pull request records.
The checks quoted below ran on those two branches at the commits named, before the merge, except the two that begin "Checked 2026-10-26 on this tree", which ran on this tree.
Checked 2026-10-26 on this tree at `9ddb5b682`, before WPO6 and the §4.1 change were merged, with the full `etc/verify-branch.sh` and not `--quick`: `cabal build all`; `jl4-test` 4823 examples, 0 failures; `l4-cli-test` 648 examples, 0 failures (83 pending); `jl4-core-test` 1604 examples, 0 failures (13 pending); `jl4-service-test` 742 examples, 0 failures, with `JL4_LEDGER_TEST_POSTGRES_URL` set to the local PostgreSQL 17.11 so that the live Postgres items ran and were not pending; the service restart probe; the corpus-golden and canon checks; `doc/test-docs.sh --no-l4`; prettier 3.4.2 on the changed files; and the commit trailers; with one warning, probe (c): three assertions at `jl4/tests-cli/CliTest/Explore.hs:225`, `:229` and `:237` that may compare output carrying `\r` on Windows, the same three as on the explore branch, and not run on Windows.
Checked 2026-10-26 on this tree at `82f5d2853`, which has WPO6 and the §4.1 change merged, with the full `etc/verify-branch.sh` and not `--quick`: `cabal build all`; `jl4-test` 4823 examples, 0 failures; `l4-cli-test` 655 examples, 0 failures (83 pending); `jl4-core-test` 1606 examples, 0 failures (13 pending); `jl4-service-test` 752 examples, 0 failures, with `JL4_LEDGER_TEST_POSTGRES_URL` set to the local PostgreSQL 17.11 so that the live Postgres items ran and were not pending; the service restart probe; the corpus-golden and canon checks; `doc/test-docs.sh --no-l4`; prettier 3.4.2 on the changed files; and the commit trailers; with one warning, probe (c): the same three assertions as before, now at `jl4/tests-cli/CliTest/Explore.hs:290`, `:294` and `:302`, not run on Windows.
Checked 2026-10-26 on this tree at `fd022545c`, which has the `commits` field merged, with the full `etc/verify-branch.sh` and not `--quick`: `cabal build all`; `jl4-test` 4823 examples, 0 failures; `l4-cli-test` 655 examples, 0 failures (83 pending); `jl4-core-test` 1607 examples, 0 failures (13 pending); `jl4-service-test` 753 examples, 0 failures, with `JL4_LEDGER_TEST_POSTGRES_URL` set in the environment of the run to the local PostgreSQL 17.11 (a separate run of the 18 examples whose names mention Postgres, on the same tree, also passed: 18 examples, 0 failures); the service restart probe; the corpus-golden and canon checks; `doc/test-docs.sh --no-l4`; prettier 3.4.2 on the changed files; and the commit trailers; with one warning, probe (c): the same three assertions as before, at `jl4/tests-cli/CliTest/Explore.hs:290`, `:294` and `:302`, not run on Windows.
The commit after it, `bae8b7525` merged from the ledger branch, changes a spec header and nothing else.
Checked 2026-10-26 on `mengwong/lowering-explore` at `2c24d9547`: the cross-validation harness of WP4 (`make -C jl4/examples/explore/harness check`, with mCRL2, TLC and NuSMV installed and `RELEASE=1`) passed 287 of 287 checks against an `l4` built from this tree.
Also at that commit: `jl4-core-test` 1574 examples, 0 failures (13 pending); `l4-cli-test` 641 examples, 0 failures (83 pending); `doc/test-docs.sh` 0 errors.
Not run on those branches: `jl4-test` (the goldens, about 12 minutes; it ran on this tree, above); not run on any of them: the suites and harnesses that `etc/verify-branch.sh` does not run (`jl4-lsp-test`, `jl4-mlir-test`, `jl4-websessions-test`, `jl4-proleg-burden`, `jl4-proleg-roundtrip`, the DMN harnesses, the go selftest, WASM, TypeScript), the Nix build and CI on this branch.
On `mengwong/lowering-explore`, after merging the pushed formatting fix `d8cda38fa` (draft PR #746 passed CI at that commit, Repo-Wide Invariants and TypeScript Checks included, 2026-10-26), `etc/verify-branch.sh --quick` passed at `dd4e2d08b`: `cabal build all`, `l4-cli-test` 641 examples, `jl4-core-test` 1574, `jl4-service-test` 661, the corpus-golden and canon checks, `doc/test-docs.sh --no-l4`, prettier 3.4.2 and the commit trailers, with one warning, probe (c), on three assertions of the explorer's CLI tests (`jl4/tests-cli/CliTest/Explore.hs`, lines 225, 229 and 237) that the script flags as possibly comparing text that still carries a `\r` on Windows; they are unchanged and have not been run on Windows.
A pass of that script is not a green CI.
Not built: a CI job that runs the harness; checks of the `.pnml` and `.dot` outputs; runs of Apalache, Spin and TAPAAL.
Three silent failures of `l4 explore` reproduced on 2026-10-26 are fixed in `2c24d9547`, which is assumed, not ruled and can be reverted alone; a fourth, a property input named for a cell nothing writes, was silent by design and has been refused since `67a61e4ed` (ruled 2026-10-26, R-L8 in §9); §12 lists them.
§4.1's rule for what a run keeps in a state was ruled in session on 2026-10-26 and built in `67a61e4ed`, a commit that reverts alone; the spec text that records it is in the commit after it.
Checked 2026-10-26 on `mengwong/lowering-explore` at `67a61e4ed`: `etc/verify-branch.sh --quick` passed (exit 0): `cabal build all`, `l4-cli-test` 648 examples, 0 failures (83 pending), `jl4-core-test` 1576, 0 failures (13 pending), `jl4-service-test` 661, 0 failures, the corpus-goldens presence check, the canon checks, `doc/test-docs.sh --no-l4`, prettier 3.4.2 on the changed files and the commit trailers.
Its probe (c) warned on 3 lines of `jl4/tests-cli/CliTest/Explore.hs`, the three it warned on before this change (they moved down by the lines this change added), and not on any of this change's.
Also at that commit: `doc/test-docs.sh` with its L4 examples, 116 L4 files, 0 errors; and the harness of WP4 without `RELEASE=1` and with none of mCRL2, TLC or NuSMV installed, 236 checks, 114 pass, 0 fail, 122 unknown.
Not run at that commit: `jl4-test`; the harness with its tools (the 287 of 287 above is from `2c24d9547`, before the harness gained `--unwritten`); and `ltscompare`, so the prediction in §6.2 stands unchecked.
**Author:** Meng Wong, drafted by session pitch-Oct from the five verification probes of 2026-10-25.
**Parent:** [VERIFICATION-BACKEND-LOWERING-SPEC.md](VERIFICATION-BACKEND-LOWERING-SPEC.md), whose Phase 0 and Phases 2 to 4 this document narrows to one fragment and one fixture.
**Related:** [BOUNDED-DEONTICS-SPEC.md](../todo/BOUNDED-DEONTICS-SPEC.md) (object and assertion levels; contract time ruled discrete, T2, 2026-09-09), `specs/todo/lexipedia-superset/LTS-VISUALISER.md` §2.4 (counterfactuals come from running the evaluator, never from a second semantics), `doc/reference/regulative/lts-list.md`, `doc/reference/regulative/STATE-GRAPH.md`.

## 0. Why now: D1 has fired

The parent spec's register of deferred obligations says Phase 0 is owed on **"the first deontic, timed or defeasible property anyone wants to check"**, and records Meng's worry that Phase 1 ships and Phase 0 never starts.
A property of that kind was posed on 2026-10-24; the 2022 PDPA race (§7, D-L5) and LTS-VISUALISER's "can red be lit?" question came earlier, but neither was taken from L4 source to a checker, so the trigger fires here.
The scenario is a classic race condition, and this spec explores how L4 deals with it: Alice and Bob each mean to buy dinner tonight, neither wants to buy it if the other already has, so each checks whether dinner has been bought, finds it has not, and buys, and if their checks and purchases interleave, two dinners are bought.
The formal model checks one side, Alice's, with Bob's purchase as the environment's act; Bob's side is the same model by renaming.
The fix L4 offers is the atomic design (D3 in §1): the shared dinner ledger checks and accepts in one step.
In the model, Alice may buy dinner for both while dinner is unbought, and the arrangement opens at 18:00 with dinner unbought.
In **Sequence A** Alice checks at 18:05 and finds dinner unbought, Bob's purchase is recorded at 18:06, Alice tries to buy at 18:07 (a correct design blocks it), and the message "I bought it" reaches her at 18:08; in **Sequence B** Alice buys at 18:05:30 and the purchase is permitted.
The property checked is a safety property over every ordering of those events: **a dinner is bought only if the ledger's record said _open_ (nobody else had bought) at the instant the purchase took effect.**
That is deontic (a permission in force), temporal (record time against knowledge time) and, so far, not defeasible.

Measurements below were taken on the original private example and the probes' hand models; the dinner fixtures of §7 are specified, not yet built or run (true on 2026-10-25; they are in `jl4/examples/explore/brief/`).
Names and times in quoted measurements are given in the dinner skin; the map from the original names is kept in the private record.
The original private example is encoded in L4 in the private probes repository (draft PR legalese/solutions#1, commit `b0de111`), with four hand-picked `#TRACE`s.
Four traces prove nothing about the other orderings, so on 2026-10-25 five probes modelled the same system by hand in six tools (Spin and NuSMV shared a probe) and checked it over every interleaving.
This document turns what the probes learned into the first lowering.

This is the narrowed Phase 0 the register asks for, not a way round it.
The D1 row in the parent spec is not edited; it gains a pointer here (§11), and its defeasibility half stays owed.

## 1. What the probes established

The shared brief (`BRIEF.md`) and the reports (`{tla,mcrl2,petri,maude,spin-smv}/REPORT.md`) are in the verification directory of the private `legalese/solutions` repo, pushed 2026-10-25 as draft PR legalese/solutions#1, commit `b0de111`.
Every number below is quoted from those reports.

One tool-neutral model, six state variables (`ledger`, `message`, `belief`, `alice`, `dinners`, `okAtBuy`), three designs for the purchase step, six properties tagged by logic class.

| design                | the purchase step                                         | P1 (safety)  | states / transitions (mCRL2; TLC and Maude agree) |
| --------------------- | --------------------------------------------------------- | ------------ | ------------------------------------------------- |
| D1, naive             | trust the bought-check's read                             | **violated** | 12 / 21                                           |
| D2, re-read then send | re-read the ledger, then buy as a second step             | **violated** | 15 / 30                                           |
| D3, atomic            | the ledger (the authority) checks and accepts in one step | holds        | 10 / 21                                           |

Findings that bind this spec:

1. **Unanimity.** TLC (and Apalache, inductively), mCRL2, TAPAAL `verifypn`, Maude, Spin and NuSMV agree on every P1 cell.
   Every D1 counterexample is Sequence A (§0); D2's is re-read, Bob's purchase, buy.
2. **The exhaustive check earns its keep on D2.** A timed replay of Sequence A _passes_ D2, because the 18:07 re-read sees Bob's purchase; only the search over all timings finds the window between a re-read just before 18:06 and a buy just after (TLA+ report, its timed module).
   Hand-picked traces, including the four in the original private example, cannot find it.
3. **The original private example is D3, but it is not the brief's model.** Its next-step function refuses a read older than the purchase, and its contract asks the ledger at the moment of purchase (Maude report §5; Spin report §5), so the example is right, and D1 and D2 have to be _written_ as fixtures to be found wrong.
   But the brief abstracts the scenario, not the example's L4, and the two differ in nine places (buy-blocker, 2026-10-25, checked against the example): Bob's purchase is a `GIVEN` parameter in L4 and a transition in the brief; L4 has no belief or message state; the message does not stop L4's Alice; a blocked purchase leaves L4's Alice in `the evening` (the contract) with her menu picks, where the brief's goes to `Stopped`; the bought-check is optional and repeatable in L4, once and required in the brief; after a purchase L4 continues with no menu picks left, the brief terminates; L4 has a closing deadline, the brief has none; `okAtBuy` has no L4 counterpart; the buy act carries its `ledger answered` payload, where the brief has a separate `NoAnswer` action.
   **So no bisimulation can hold between the original private example and the probes' models, with or without relabelling**, and §6.2 and §7 are written accordingly.
4. **The environment is not in the L4 source.** Every report had to hand-write `BobBuys`, `Deliver` and `NoAnswer`: in the original private example the ledger's record is a _parameter_ per `#TRACE`, so no explorer can vary it (TLA+ report §5, "must come from outside the L4 source").
5. **Data is the hard part, in every tool.** Strings (every `because`) do not travel; `NUMBER` becomes a bounded integer; lists and ledgers must be bounded or abstracted; `permission at`'s `filter`/`maximum` (the original private example's permission check) has to be unrolled or replaced by the booleans the properties read (all four reports §5).
6. **The tools already disagree on one fixture.** D1 satisfies P5/P6 without fairness in mCRL2, Maude, Spin and NuSMV, and violates them in TLC, because TLA+ lets the whole system stutter forever by default (TLA+ report §2; mCRL2 report §3 finding 1).
   This is the parent spec's named failure mode, "N backends each quietly encoding a slightly different notion", on the first fixture.
7. **Traps.** Spin's global fairness switch made P6 vacuous (caught by checking that a run in which Bob never buys exists); TAPAAL's LTL engine printed a counterexample with an impossible last step (caught by replaying it on the net); P2 and P4 hold by construction and needed mutants to show the checks can fail.
8. **Licences.** UPPAAL and nuXmv were not installed: academic or non-commercial terms, and UPPAAL needs registration; Legalese is a company.
   Dense time has exactly one usable home in this portfolio: TAPAAL's continuous-time engine `verifytapn` 1.3.3 ran P7 and found D1 failing P1 precisely when the attempt falls in [360, 480] s, between Bob's purchase and the message, with the counterexample's delays 300, 60, 60 being Sequence A's timing, offsets 300, 360, 420 from the opening (cross-checked 70/70 against an independent event-order enumerator).
   Its discrete-time engine `verifydtapn` segfaults, Real-Time Maude does not run on Maude 3.5.1, mCRL2's real-valued time is unusable in the macOS release.
   Integer clocks worked in TLC, Spin, mCRL2 and Maude, which is what T2 (discrete contract time) already asks for.
   Two TAPAAL traps for any later use: transition priorities are ignored, so the same-second tie rule cannot be expressed there, and the mCRL2 probe did not model it either (same-second steps are ordered nondeterministically); and **a default optimisation gave a wrong answer on the probe's encoding**: with the coloured engine's default colour partitioning, `EF is-fireable(Send_ledgerTaken)` on D2 returned FALSE, TRUE with `--disable-partitioning` or `-C`, and the unfolded net does fire it; the probe did not find whether the fault is in `verifypn` or in an unusual feature of its encoding, so this is not a claim of a soundness bug in TAPAAL, and two further silent encoding errors of the probe's own changed state counts (Petri report §3.5 for the coloured nets, §6 for the timed run).
9. **Scores** (installation / generation from L4 / headless pictures / timed / teaching, out of 5): TLA+ 5/4/3/3/3; Spin 5/4/3/2/3; NuSMV 3/4/3/2/4; mCRL2 4/3/4/2/2; TAPAAL 4/3/3/4/3 (revised after its timed track finished); Maude 5/3/3/2/3.
10. **The §4.3 shape does not run on `unstable` yet** (skeptic L2 on the bench of 2026-10-25, re-verified by the author the same day).
    `(THE JOIN)` as a value needs card B1 of EVERY-EACH-QUANTIFIER-SPEC §2.6, which lives on branch `lang/lifecycle-values`; the installed `l4` (built 2026-10-21, `--version` prints `dev`) rejects the original private example with `unexpected (`.
    With `the evening RAND the ledger` in that operand order Alice's rules read **zero** official rows, because each `RAND` operand runs over the whole trace before the next starts (consequences.md:418), so two of the example's four traces, Sequence B among them, block a legitimate purchase and still print `FULFILLED`; swapping the operands restores all four outcomes.
    The snippet as first printed also lacked a `record opening` act, without which every purchase is blocked.
    buy-blocker then measured the composition itself (2026-10-25, two builds: `lang/lifecycle-values` at 5279313a8 and the `unstable` binary of 2026-10-21, identical results): **neither operand order reads the record in event order**.
    After the left operand of a `RAND` reaches WHNF the right operand receives the whole event list (`jl4-core/src/L4/EvaluateLazy/Machine.hs:3223-3229`, `RBinOp1`), so with the ledger first Alice at 65100 reads two status events, including Bob's purchase at 65160 from her future, and with Alice first she reads none; a same-strand `COMMIT` then `RECALL` reads correctly.
    The failure exits 0, and the visible symptom is a breach blamed on the wrong party.
    This behaviour is **already ruled, not new** (buy-blocker's correction, 2026-10-25): NORM-LOG-SPEC card N10 (draft legalese/l4-ide#499, branch `spec/norm-log`, head 727b40aee) was measured 2026-09-26 and ruled 2026-10-11 by METRONOME: option B now, a run-time check on red-ink (history) reads that errors naming both sites when a later-running sibling writes a matching entry; option A as the goal, lockstep operands one event at a time with the settle walk interleaved, conditioned on a corpus evaluation differential and a ruling on a losing `ROR` alternative's entries; nothing of N10 is built.
    B covers red ink only; a plain `RECALL` of black ink, which a `COMMIT` read is, "stays order-dependent until A", and card N12 proposed extending the check to black ink, which N12's ruling of 2026-10-26 holds until A lands.
    `specs/todo/EVERY-EACH-QUANTIFIER-SPEC.md:3639` ("What it does not promise", on `unstable` since #640) gives the same `a RAND b` / `b RAND a` example and cites N10.
    Since smucclaw/l4-ide#1069 a `RAND`'s operands run in step, one event of the trace at a time (N10's option A, for `RAND` only; Note [Operands in step] in `jl4-core/src/L4/EvaluateLazy/Machine.hs`), so the operand-order half of this finding no longer holds for a `RAND`, and card B1 is on `unstable` (legalese/l4-ide#743, merged 2026-10-25); the §4.3 composition itself has not been re-run since, and an `ROR` still runs each operand over the whole trace before the next (§4.3).
    STATE-AS-LEDGER-SPEC.md:256-258 and :239 are the earlier statement that the shared official record "needs ratification and a formal interleaving semantics".
    buy-blocker's measurement adds one data point to N10's §7 evidence: with a `COMMIT` read across operands, neither order reads the right value.
    A single chain over two parties (`PARTY p MAY act` with `p` bound by the event) is not expressible either ("could not find a definition for the identifier p"); the gap is scoped in `specs/todo/PARTY-BINDER-SPEC.md` (D-L9), which measured that `EVERY p … UPON EACH` puts the actor in scope but multiplies the live `MAY`s on a recursive chain, so the missing construct is one obligation whose bearer is whoever acts.
    So §4.3's option A has no working evaluator form today and waits on N10's goal A; §4.3 adds option C, which does run, and R-L2 is re-posed.
11. **`WF_vars(Next)` is the wrong fairness even over real steps.** With every edge a real step (§4.6's `lastAct`/`beat`), pausing forever satisfies `WF_vars(Next)`, so TLC reports P5 and P6 **violated** on D3 with a counterexample ending in repeated `Pause` steps, while weak fairness per labelled action (`WF_vars(Check) /\ WF_vars(BuyChecked)`) makes both hold, which is the probes' table (skeptic L7's stand-in `WfTest.tla`, 22 distinct states; re-run by the author 2026-10-25 with the same two results).
    §4.6 and §6.1 are written accordingly, and R-L6 is reversed.

## 2. The route: an explicit transition system from the evaluator

Each probe's §5 says the same thing in different words: the data half of a generator is easy and the hard half is **extracting finitely many control states with a guard and an effect per event from an L4 contract** (mCRL2 report §5), and then choosing how `PARTY`, `MUST`, `SHANT`, `ROR` and the ledger are read by a tool that has no notion of any of them.
Every one of those choices is a place for the lowering to diverge from the evaluator.

The tree already has the step relation, computed the only way LTS-VISUALISER §2.4 permits: by running the evaluator.
`L4.Lts.WhatIf` reads the **candidates** off a position's residual (`candidatesOf`: for every obligation in force, its own `(party, action)` act; for every distinct live deadline, a tick to just past it) and replays each one on the trace (`tryCandidate`), classifying what came back.
`l4 lts` renders one step of that.
**Iterating it to a fixpoint is the explicit labelled transition system of the contract, and it is faithful by construction, because the evaluator is the semantics.**

So this spec does not lower L4's regulative constructs to any tool.
It lowers the **explicit graph**, which every finite-state tool reads as a table.
The compiled, symbolic lowering (parties as processes, obligations as records, clocks as variables) that the probes mapped is deferred, with a register entry (§10), to be built when the explicit route hits a state space it cannot enumerate.

```
 .l4 contract + environment party + bounds
          │  l4 explore         (replay-driven BFS over positions; L4.Lts.WhatIf iterated)
          ▼
 explicit LTS: states = canonical positions, edges = acts and ticks, labels = boolean decisions
          ├──→ in-process: safety, reachability, counterexample as a #TRACE      (no external tool)
          ├──→ .aut (Aldebaran)   → mCRL2 ltscompare against the probe's hand model (bisimulation)
          ├──→ .tla + .cfg        → TLC (safety, liveness, fairness); Apalache (inductive)
          ├──→ .smv               → NuSMV (CTL and LTL, shortest witnesses)
          └──→ .pnml, .dot        → pictures (the visualiser, the teaching page)
```

What this buys: one semantics; counterexamples that are already L4 (§5.4); a harness whose oracle exists (§6).
What it costs: explicit state, so bounds (§4.4) and, eventually, the symbolic route.

## 3. The narrowed Phase 0, proposed for ruling

The parent spec's Phase 0 has four items.
For this fragment they resolve as follows; each is **proposed, not ruled** (R-L1 in §9).
Resolving is not discharging: the explicit route never lowers L4's constructs to any tool (§2), so items 1 and 2 are answered **for this route only** and reopen for the symbolic lowering (D-L1); what R-L1 asks is that Phase 0 does not gate the explicit route.
The graph of record is the explicit LTS of §4, not the structural graph `l4 state-graph` draws from every rule, which LTS-VISUALISER G9 says is unsound for reachability.

| Phase 0 item               | here                                                                                                                                                                                                                         |
| -------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Define the IR              | the explicit LTS of §4: positions, acts, ticks, labels. No new IR; `Position`, `Candidate` and `Verdict` in `L4.Lts.WhatIf` are the types                                                                                    |
| Pin a reference semantics  | the jl4 evaluator's replay, as LTS-VISUALISER §2.4 already rules; Maude stays a _backend_, not the host (Joe Watt's 2023 semantics does not load on Maude 3.5.1 and has no state or guards, Maude report §5b)                |
| Defeasibility strategy     | **not exercised by this fragment**: the dinner race has no priorities, exceptions or contrary-to-duty chains. Stated, not solved; D1's defeasibility half stays in the parent register                                       |
| Assertion-language surface | **deferred**. Properties are boolean decisions over the position (§5), which needs no syntax. The surface syntax (parent Phase 3) is owed when the first property cannot be written that way; liveness is the likely trigger |

## 4. The explorer: `l4 explore`

> As built: [the rules E1 to E10](../as-built/explore.md#the-rules).
> Since this section was written, a position also holds who decides a breach, whether its day is over, who lost a side of an `ROR`, and who acted last.

### 4.1 Position and state identity

A **position** is what `L4.Lts.WhatIf.position` computes: the residual contract, the ledger (`RECORD`ed values), the clock, the marking.
Two positions are **the same state** when their canonical forms are equal.
The canonical form is: the residual after `reifyExpr` with source ranges erased and binders renamed in order of occurrence; a **projection** of the ledger; the clock **dropped** unless a live deadline reads it (§4.5).
The projection is chosen by what the run's observers can tell apart.
Two positions are the same state when no observer of the run can distinguish them, so a state is a position seen through its observers.
The observers are the rules of the file, which read the ledger by `RECALL`; the properties a run names, which read it through their inputs (§5.1); and, for an emitted model, the consumer's properties, which the run cannot see.
So the projection keeps, in recorded order (since `RECALL ALL` reads order):

- every ledger that some rule `RECALL`s, found statically from the literal `RECALL` sites of the file and the files it imports;
- with properties named, every cell that a named property takes as an input, whole where the input is a `LIST` and as its latest entry where it is a `MAYBE`;
- with `--emit` and no property named, every cell that any property-shaped rule of the file or its imports takes as an input, because the emitted model goes to a consumer whose properties this run cannot see; a rule is property-shaped when it gives a `BOOLEAN`, takes only `LIST` and `MAYBE` inputs named for cells, and reads no ledger itself, and a cell that no write names is left out, since it is empty in every state;
- every cell that `--keep` or `--keep-latest` names.

Every other ledger is dropped, and the coverage line names each one dropped.
A bare run, with neither a property nor `--emit`, keeps only what the rules read, and so merges positions that differ only in a cell nothing in that run observes.
On D1 that is 10 states and 18 transitions and not 12 and 21: Sequence A's bad purchase and Sequence B's good one differ only in `open at acceptance` and `dinners bought`, which no rule of D1 reads and which a bare run has no property to ask about.
For that run the 10-state graph is the right one, and not an error to correct; naming P1 to P4, or `--emit`, gives 12 and 21.
The static scan reads the property file with the other imports and finds no `RECALL` in it, because a property reads no ledger: its inputs are the cells it is handed.
The counts are pinned by `jl4/tests-cli/CliTest/Explore.hs` (the examples under "unwritten cells and the cells an emitted model keeps").

A property input is named for a cell, and nothing in the module ties the name to a cell.
That convention is a declaration, and its defect was that nothing checked it: an input named for a cell that nothing writes is the empty list in every state, which a misspelt name gives too, so the property held vacuously and the run exited 0.
Ruled 2026-10-26 (R-L8, §9): `l4 explore` refuses, with exit 1, naming the property and the cell, a property input named for a cell that no literal `RECORD`, `COMMIT` or `ATTEST` of the file or its imports writes.
`--unwritten CELL` (repeatable) lifts the refusal for that cell alone, for a cell written by something the text cannot show or empty by design in this file, since one set of properties serves several designs: `dinners cancelled` is such a cell for the brief's three designs.
A misspelt `--unwritten` lifts nothing, so the real refusal stands.
A file in which some write names its cell by an expression that is not a literal is not checked this way, since any cell may be written there.
Letting a property `RECALL` its cells itself (option B of the bench discussion) was not chosen: a property is evaluated in a fresh directive with an empty ledger (`withFreshLedger`, `jl4-core/src/L4/EvaluateLazy.hs:200-208`, read), so it would need a new evaluator entry point, and a `RECALL ALL` of a cell nothing wrote is the empty list with no error (`jl4-core/src/L4/EvaluateLazy/Machine.hs:4457-4471`, read, not run), so it would not have closed the typo either.

On the original private example the projection is what makes exploration terminate at all, because the contract appends a time-stamped string to `decision log` on **every** act, and no two paths would ever merge if the log were in the state (buy-blocker, 2026-10-25).
A write-only ledger is audit output.
Without a canonical form a contract like `the evening`, which recurses through `HENCE` with changing menu picks, never terminates (TLA+ report §5: "the set of reachable residual contracts must be finite").
The canonicalisation of the residual and the clock is **assumed, not ruled**, and it is a place where a faithfulness bug can hide silently: two positions the evaluator would treat differently, merged.
The guards against it that are read in the code are not the bisimulation of §6.2 (see there): a property is not labelled in a state where a cell it reads was not kept (`unkeptCells` in `L4/Lts/Explore/Check.hs`), and every counterexample or witness is replayed on the evaluator before it is printed (`replayPath`, called in the same file).
The projection of cells is ruled (R-L8).

Such a bug was found (legalese/l4-ide#1165): a name the residual prints and nothing has worked out, a function local to the rule, and a section `GIVEN` given another value by a `WITH` all print as the name alone, so positions that differ in them were one state and `always` was said to hold of a contract that breaks it.
The canonical form therefore also holds, beside the printed residual, what each such name stands for: the value, or the expression still to be worked out with the names in it read the same way, without working anything out (`L4.Lts.Explore.Meaning`).
The same is held for a ledger value and a kept answer that have no literal form, for the obligations a breached position still waits on, and for a kept answer that is a contract.
The line after a `ONCE ALL HAVE` join is not in a member's residual, so for a member waiting on a join the key holds the place in the source its `EVERY` is written at and everything its environment holds that can differ between positions.
Instants the evaluator binds (`THE ARMING` and the like) are left out, so that the clock stays out of the state.
A value is followed five links deep, a link being something still to be worked out or a closure or contract that holds an environment, and not a cell of a list or a record; deeper, the states are compared by name only, the coverage says so, and the graph is incomplete.
The limit is measured: the repository's 300 files with a `#TRACE` need at most 3, and at 3 to 8 none of their graphs changes; the positions that differ at the limit grow as a power of the number of ways a value is built up each round and never read (two ways 95 states at five links and 191 at six; an act with three values to choose from 608 and 1823).
This compares more finely than the positions need: two expressions for one value give two states, which costs states.
It is not a proof that no two positions that differ are merged: the review found two definitions of one spelling, the pending obligations of a breached position that name nothing, and a number printed through a double, all older than this change and filed separately (#1167, #1168, #1169).
Decided by Claude 2026-12-22, pending Meng's review.

### 4.2 Candidates, and the finite enumeration of binders

Candidates are `candidatesOf`'s, unchanged: every obligation in force contributes its act, whatever its modal (`MUST`, `MAY` and `SHANT` alike, checked against `candidatesOf`'s body on 2026-10-25, which case-splits on nothing but the residual), and every distinct live deadline contributes one tick to just past it.

One change is needed.
An action pattern that **binds** a variable names a set of acts; `WhatIf` answers for the set by replaying **one** witness (`BoundAct`, WhatIf.hs:263-315; `witnessFor`, :898-915, by three routes: the other side of a `PROVIDED` comparison, else `simplestOfType` (:1057, `0` for a `NUMBER`, `""` for a `STRING`), else, for a binder that is the whole action, the act the `#TRACE` itself wrote).
Exhaustive exploration cannot do that.
`l4 explore` enumerates the set when the binder's type is **finite**: `BOOLEAN`, or a `DECLARE … IS ONE OF` or a record whose every field is finite by the same rule; it **refuses, naming the binder, its type and the offending constructor**, when a field is `NUMBER`, `STRING` or `LIST OF …`, and still explores the finite constructors beside it.
A binder that is the whole action (`PARTY Alice MAY act` in the original private example) has no recorded type today (WhatIf.hs:985), so the explorer recovers it from the obligation's action type; under this rule the example's `Act`, three constructors with one `BOOLEAN` field, is finite: four acts (skeptic L4, 2026-10-25; the first draft said the example had one `BOOLEAN` binder, which was wrong).
The refusal is loud, ends in the coverage line (§4.4), and `l4 explore` **exits non-zero** on any refusal or `unknown` verdict, so a CI job cannot read a refused run as green; house style elsewhere exits 0 on a deferral, and this is the exception.
A tool-chosen sample is never offered.
An amendment to R-L4, ruled on 2026-12-29 and not built, lets the explorer split such a number into classes with a proof that none is missed ([SYMBOLIC-OPEN-ACTS-SPEC.md](SYMBOLIC-OPEN-ACTS-SPEC.md)).
An **author-declared** finite domain per binder, with the bound printed and the verdict reported as "holds within <domain>", is the route every probe took for `NUMBER` (spin-smv report :282, mcrl2 :134, tla :298) and is registered as D-L7, not built here.

### 4.3 The environment is a party

Finding 4 of §1 is the first thing the fixtures have to fix: a timing fact the execution system supplies has to be an **event**, or no explorer can vary it.
In L4 that is one more party with a `MAY`:

```l4
GIVETH A DEONTIC Party Act
`the ledger` MEANS
    PARTY Ledger
    MAY   `record Bob's purchase`
    WITHIN 0 OF closing
    HENCE COMMIT `dinner status record` IS (`Status event` (THE JOIN) taken)
          HENCE FULFILLED
    LEST  FULFILLED
```

composed with Alice's contract by `RAND`, with a sibling `` `record opening` `` act of the same shape (without it every purchase is blocked), and read by the rules through `` RECALL ALL OFFICIAL's `dinner status record` ``.
This is **option A**, and before smucclaw/l4-ide#1069 it did not work (§1 finding 10): a `RAND` ran each operand over the whole trace before the next, so a cross-operand `RECALL` read either nothing or the future, in neither order the record as it stood.
The evaluator now runs a `RAND`'s operands in step, which is NORM-LOG-SPEC N10's goal A (ruled 2026-10-11, METRONOME) built for `RAND`: each event of the trace is offered to the left operand and then to the right before the next is offered to either, so a cross-operand `RECALL` reads the record as it stood at its event, whichever operand is written first (Note [Operands in step] in `jl4-core/src/L4/EvaluateLazy/Machine.hs`); the members of an `EVERY … UPON EACH`, folded into a `RAND`, run the same way.
`(THE JOIN)` as a value is card B1, on `unstable` since legalese/l4-ide#743 (merged 2026-10-25).
Whether N10's own conditions on A are met, and so whether D-L8 is discharged, is for N10's owner to record: the corpus evaluation differential is reported in the message of the commit that built it, and the losing `ROR` alternative is ruled by N17 and N18 (2026-10-26) but not built: an `ROR` still runs each operand over the whole trace before the next.
What in step cannot order is refused at run time, loudly, together with an `ROR` whose operands read each other's records out of time order, and a read that an `ROR` alternative left unrun (its left alternative being fulfilled) could have answered: a read and a sibling's record made at one instant while both operands take one event (`jl4-core/src/L4/EvaluateLazy/SiblingReads.hs`; the check is N10's option B, which N20 amends; its reach to black ink is N12's proposal, held by N12's ruling of 2026-10-26 until A lands, so that reach is not ruled; its reach to the norm log, red ink, is built since 2026-12-26, on the branch of legalese/l4-ide#893: a norm-log read inside an operand is answered from the log as the operands left it at earlier events and refused by name where a sibling's entry at the same event could decide it, as STATES' condition 5 asks, and where that goes past N19 it is assumed, not ruled: NORM-LOG-SPEC §6.5). N19 (2026-10-26) gives that case an answer this build does not compute, so it is refused rather than answered; at two instants that one event shows, the accesses are made in time order (N20, built in legalese/l4-ide#1200).
A `RAND` evaluated under an evaluation trace (`#EVALTRACE`, the REPL) runs in step too.
On option A's composition the explorer therefore gives a verdict: on `jl4/tests-cli/fixtures/sibling-reads/dinner-ab.l4`, Alice and Bob as the two operands of a `RAND` on one official record, `every dinner was accepted while open` is violated after 3 events and `l4 explore` exits 4 (measured 2026-11-13).
**Option C**, which runs today, is one chain and one party whose closed action type names the actor inside the act.
The snippet below is a sketch with elisions, not a fixture; buy-blocker ran a probe of this shape (buy-blocker's option C probe, in that session's scratchpad), not this text:

```l4
-- unrun sketch
DECLARE Act IS ONE OF
    `Alice checks whether dinner is bought`
    `Alice buys dinner`               HAS `ledger answered` IS A BOOLEAN
    `ledger records opening`
    `ledger records Bob's purchase`
    `Messages delivers the message`

`the evening` MEANS
    PARTY World
    MAY   act
    WITHIN 0 OF closing
    HENCE CONSIDER act
          WHEN `ledger records Bob's purchase` THEN COMMIT `dinner status record` IS … HENCE `the evening`
          …
```

Every act is an event the explorer can vary and the ledger can serialize, a same-strand `COMMIT` is read by the next step in event order (buy-blocker's control), and the probes' labels (`BobBuys`, `Deliver`, `CheckBought`, …) map one for one, so the §6.2 bisimulation is unaffected.
What C loses is `PARTY` as the actor: who did what is a constructor name, not a party, until D-L8 lands and the fixtures can be rewritten as A with no change to their graphs.
A party binder in the subject (`ANY p MAY act`, proposed in `specs/todo/PARTY-BINDER-SPEC.md`, D-L9) would recover `PARTY` as the actor on C itself for an all-`MAY` chain, without waiting for D-L8, because one chain has no cross-operand read; it does not lift the silent limit in the next paragraph.
C has a second, **silent** limit, measured by buy-blocker on 2026-10-25 (the 2026-10-21 `unstable` binary, no B1 needed): while any `MUST` or `SHANT` is pending in the chain, events of the other parties are dropped, because the obligation waits for its one action and a non-matching event goes nowhere; Bob's purchase arriving during `PARTY Alice MUST Alice pays WITHIN …` was never `COMMIT`ted, the official record stayed empty, a later read saw 0 and breached with the blame on Alice, exit 0.
So C is sound only for a contract whose chain is a `MAY` over every act at every point, which the original private example and the brief's three designs are; a fixture with a real obligation and environment acts arriving during it needs A (D-L8), or has to encode the deadline as data inside a `World` `MAY`, which flattens the regulative layer and is not called L4's encoding here.
The explorer and the ledger therefore **refuse** a C-shaped contract whose chain contains a `MUST` or `SHANT` with other parties' acts in its action type, loudly, until D-L8.
(As ruled, R-L2; the explorer as built does not refuse it: it leaves out the other parties' acts, says nothing, and exits with 0, #1648, checked 2026-12-30. Whether the ledger refuses it was not checked.)
Positive control for C's reads: with the opening at 64800 and Bob's purchase at 65160, Alice reads one status event at 65100 and two at 65220, and a trace expecting two at 65100 breaches (buy-blocker's option C probe).
One trap for fixture authors: `WITHIN 75600` on a recursive `MAY` re-arms from each act, so `WAIT UNTIL 75601` leaves the chain pending; use the anchored `WITHIN 0 OF closing`, as the original private example does.
WP0 builds C; its acceptance compares the dinners-bought ledger and not the `FULFILLED` line, since every trace prints `FULFILLED` under a wrong read.
`COMMIT` rather than `RECORD` because the ledger's record binds every party, so it belongs to the official record (STATE-AS-LEDGER R1), and the parser accepts `RECALL ALL OFFICIAL's` (`jl4-core/src/L4/Parser.hs:3023`); Alice's own decision log stays a `RECORD` (Meng, 2026-10-25; the operational spec's §3.8 gives the reason).
Delivery of the message "I bought it" is the same shape (`PARTY Messages MAY deliver`).
No new syntax: R-V3 measured a new directive at fifteen compiler-enforced sites plus two that fail silently, and nothing here needs one.
Whether the environment is written into the contract (this) or supplied as an alphabet beside it is **R-L2** (§9); this spec builds the former.

### 4.4 Bounds and the coverage line

One full replay per candidate (`WhatIf` header, "Cost"), so the explorer is bounded three ways, each a flag with a default: depth of events, number of states, and the clock (a `WITHIN 0 OF closing` on every party bounds it from inside the contract, which is the preferred form).
Every run ends with a **coverage line** in the manner of R-V8: states and transitions explored; whether the frontier was exhausted or which bound stopped it; every binder refused and why; every candidate `WhatIf` listed as _untried_ and why.
"A run that explored nothing proves nothing, and a checker that never started can look exactly like one that found no violation" (BRIEF.md); the positive control of §6.3 is the other half of that sentence.

### 4.5 Time

Contract time is discrete (T2).
`candidatesOf` already offers, per distinct live deadline, a tick to **just past it** (`tickPast`), and that is half of a region abstraction.
The other half is new: every act in a `#TRACE` carries a `NUMBER` time, so the explorer has to **choose** the instant at which a candidate act fires.
The representatives are **regions**: every recorded event time and every live deadline **exactly**, plus one interior instant in each open interval between consecutive ones, plus one instant after the last.
(As built also each instant at which a deadline that the act starts would fall together with one already running; no act is tried past the next live deadline; and the instant after the last only where no deadline is running.
These are not all the instants that count: a later deadline, reached by a lapse or by a second act, can meet a running one on an instant that is not tried.
The explorer reports that, with exit status 2, and `--chains` tries those instants; after two lapses in a row it does not report it, exit status 0.
Only every whole instant, `--grid 1`, is known to be enough: rules E4 and E5 of the page above, checked 2026-12-30.)
The boundaries are not optional: the fixture's tie rule (Bob's purchase recorded at _t_ blocks Alice's purchase at _t_) lives at exactly _t_ = 360, TAPAAL's D1 window is the closed interval [360, 480], and both mCRL2 and TAPAAL found the same-second ordering question at 360; a scheme that fires acts only at `clock + 1` never visits _t_ = _r_ and would miss all three (buy-blocker, 2026-10-25; the Petri probe's `explicit_timed.py` enumerated exactly these regions, cross-checked 70/70).
This is sound when guards compare times only against recorded event times and deadlines, as `permission at` does.
(The build does not check that they do, and does not say so: `HENCE IF THE JOIN EQUALS 3 …` is missed, with exit status 0, and so is a question that reads a recorded day, #1645, checked 2026-12-30.)
A fixed grid (`--grid n`) is the fallback for a guard that reads the clock arithmetically (an interest accrual), on the stated condition that every event time and deadline in the fixture is a multiple of _n_: the example's times happen to be multiples of 30, which is the only reason two probes' 30-second grids hit its boundaries.
**The instant after the last, 2026-12-17 (legalese/l4-ide#1085).**
Until this date the explorer did not take it when the last instant was a tie with a deadline that only the act's successor holds: it took the instant after the act's window opened, which lies before that tie.
It now takes one whole instant past the last instant at which anything can change, in a position that holds no deadline and with no `--until`.
No such instant is taken in a position that holds a deadline: what lies further on is left to the tick, and an extra act past it would add an edge that carries the effect of the lapse.
This withholds only the extra instant: a position whose deadline has already passed still tries its acts at its clock, as before.
The tick does not reach everything: legalese/l4-ide#1088 has two contracts where only `--grid 1` finds the position from which every move ends in breach.
That narrowing is assumed, not ruled.
**Merged clocks are named, 2026-12-17 (legalese/l4-ide#1088).**
The state holds no clock, so an arrival at a later clock than the one explored is taken for the same position, although a day fixed in absolute time may be still ahead and the two then differ.
The coverage line now says so, as an `UNTRIED` entry (exit 2), for the states where an arrival was dropped with a countdown moved or a deadline passed and such a day ahead: one written `OF` something, or `BEFORE`, the deadline of a window that opens on such a day, or one armed by the lapse of such a deadline.
The absence of this entry is not proof that nothing was missed.
The first form of the rule, in #1096, did not count a deadline that runs from a fixed opening (`AFTER 20 OF 0 WITHIN 10`) and was silent on a contract missing 9 edges; other such gaps may remain.
It errs towards naming, it does not remove the loss, and it does not see an instant that was never tried.
Keying the state so that the two stay apart is still to do.
A prototype that did (a second run with every instant tried up to the last day named) was measured and not adopted, for its cost: it took one file from 1.9 s to 181 s ([legalese/l4-ide#1088](https://github.com/legalese/l4-ide/issues/1088)).
Stopping there is assumed, not ruled.
How readily to name: the louder rule above, decided by GM 2026-12-18 on Meng's direction, assumed, not ruled.
The narrower one, which does not count `THE ARMING` and `THE JOIN`, warned on fewer graphs and found none of the four in the repository's examples that were missing edges.
Meng, 2026-12-17T20:52:40Z: "The 1096 question is an example of a question you should trust your instincts on and not block on me".
The coverage line says which scheme was used.
**Assumed, not ruled.**
The explorer therefore keeps the clock out of the state (§4.1) except where a live deadline reads it, and treats "Alice waits" as the tick candidate.
A **dense** clock is out of scope (T2), and so, by licence, is UPPAAL; the timed cross-validator is TLC or mCRL2 over the integer clock the probes already ran (§1 finding 8).
Same-instant ordering is **not** something clock models give for free (the mCRL2 probe did not model the tie, so same-second steps are ordered nondeterministically and the question is left open, mcrl2/REPORT.md:173 and :185; the probes' README lists it among its traps).
The fixture's hand rule, Bob's recorded purchase beats Alice's purchase in the same second, lives in the original private example's `permission at`, labelled there "assumed, not ruled", and under the §4.3 re-encoding it governs only a query made after both events are recorded; between two **events** in the same second the evaluator keeps authored order (a stable sort by `AT`, `jl4-core/src/L4/EvaluateLazy/Machine.hs:6959-6962`), so the explorer and the ledger both decide the tie by event order, and a purchase by Alice recorded before Bob's same-second purchase is permitted, where the `GIVEN`-list encoding blocked it.
That is a visible change of answer and is on the bench as R-O1 (operational spec); emitted models are not asked to re-derive any tie rule.

### 4.6 Stuttering, decided

Finding 6 of §1 has to be settled before any backend is called L4's.
In L4's explicit graph a **pause is an act**: `buy dinner FALSE` is a real event whose replay leaves the canonical state unchanged, so it is a self-loop labelled with that act.
There is no implicit stutter: a state with no candidate is terminal, and the explorer gives terminal states a self-loop labelled `terminal` so that no tool reports them as deadlocks.
Consequence: D1, which has no pause act, **satisfies** "eventually buys or stops" without fairness, which is the mCRL2, Maude, Spin and NuSMV reading.
The TLA+ emitter (§6.1) has to make TLC agree, and the obvious way is wrong: in TLA+ a step that changes no variable _is_ a stutter, `⟨Next⟩_vars` requires `vars' ≠ vars`, so a self-loop emitted as `UNCHANGED vars` is invisible to `WF_vars(Next)`, and since `BobBuys` stays enabled in the paused and bought states and does change `vars`, `WF_vars(Next)` would **force Bob to buy eventually** and make "if Bob never buys, Alice eventually buys" pass vacuously, the trap Spin's `pan -f` fell into (buy-blocker, 2026-10-25; spin-smv report §3.3).
So the emitter gives every edge a real step: each transition also writes `lastAct' = "<label>"` and flips a bit `beat' = 1 - beat`, so a self-loop changes `vars` and a pause is a step TLC can see.
That alone is not enough, and the first draft of this section got it wrong: with every edge a step, pausing forever satisfies `WF_vars(Next)`, and TLC then reports P5 and P6 **violated** on D3 with a counterexample ending in repeated `Pause` steps (§1 finding 11).
So fairness is stated **per labelled action**, as the TLA+ probe did by hand (tla/REPORT.md:66-70): weak fairness on each of Alice's non-pause acts and on the ledger's answering acts, none on the pause, none on the environment's acts (`BobBuys`, `Deliver`), none on `terminal`; under that `FairSpec` P5 and P6 hold on D3, and the non-vacuity control of §6.3 is still violated, as it must be.
The emitter derives the list from the graph: every label whose actor is Alice, or the ledger answering her, and whose edge is not a self-loop; the ledger's recording of Bob's purchase is the environment's act and gets none.
**Assumed, not ruled** for the step encoding (a rule author never sees it); the per-action list is R-L6, reversed from the first draft, and guarded by the non-vacuity control of §6.3.

## 5. Properties

### 5.1 Properties are boolean decisions over the position

A property is an ordinary L4 `DECIDE` of type `BOOLEAN` whose inputs are what the position holds: the ledger cells it reads, each input named for its cell (a `LIST` is handed the cell's whole history, as `RECALL ALL` reads it, and a `MAYBE` its latest entry), and, as designed, the contract's standing (`FULFILLED`, `BREACH BY p`, in progress).
A property does not `RECALL` itself: the built checker refuses one that does, and one whose input is named for a cell nothing writes (§4.1).
P1 of the brief, in L4 (`brief/properties.l4`):

```l4
GIVEN `open at acceptance` IS A LIST OF BOOLEAN     -- COMMITted by the accepting step: was the record open at that instant?
GIVETH A BOOLEAN
`every dinner was accepted while open` MEANS all (GIVEN ok YIELD ok) `open at acceptance`
```

The explorer evaluates every property at every state and **labels** the state.
No new syntax, no new directive, no property language: the assertion surface of parent Phase 3 is deferred (§3), and R-V3's cost argument applies.

### 5.2 What is checked in-process

On a finite explicit graph two classes need no external tool:

- **Safety / invariant** (`AG p`, `□ p`): no reachable state is labelled `¬p`.
- **Reachability** (`EF p`): some reachable state is labelled `p`.
- **Safety over steps** (`□(p ⇒ □p)`, P4): no edge from a `p` state to a `¬p` state.

`l4 explore` (as built `--always`, `--reachable` and `--stays`; there is no `--check`) reports each in R-V8's three verdicts: `holds`, `violated` with a counterexample (§5.4), `unknown` with the bound or refusal that stopped it.

### 5.3 What goes to a backend

**Liveness** (`◇ p`, `□ q ⇒ ◇ p`) and **fairness** need cycle detection under a fairness assumption, and their counterexamples are lassos, not paths.
They go to the emitted TLA+ (TLC, `WF_vars` on Alice's acts and on the ledger answering, as BRIEF.md specified) and NuSMV (`JUSTICE`), and the in-process checker reports them `unknown (liveness: run the emitted model)` rather than guessing.
Both tools' readings are then compared (§6.3).

### 5.4 Counterexamples are `#TRACE`s

Every explored state is reached by a path of acts and ticks from the contract's `AT t`, and that path **is** a `#TRACE`.
The explorer prints a violated safety property's counterexample as runnable L4 source:

```l4
-- `every dinner was accepted while open` violated after 3 events (l4 explore, D1 fixture)
#TRACE (`the evening` `the arrangement` (LIST `Dinner for two`)) RAND `the ledger` AT 64800 WITH
    PARTY Alice  DOES `check whether dinner is bought`  AT 65100
    PARTY Ledger DOES `record Bob's purchase`           AT 65160
    PARTY Alice  DOES (`buy dinner` TRUE)               AT 65220
```

Pasted into the fixture file it reproduces the violation under `l4 run`, which is the two-oracle discipline of R-V5 for paths: the evaluator confirms what the explorer found.
This closes the parent spec's open question on witness translation for this route (§11).
A lasso from TLC or NuSMV is lifted the same way, as a `#TRACE` for the stem and a note naming the repeated acts.

## 6. Emitters and the cross-validation harness

### 6.1 Emitters

All three read the explicit graph; none interprets L4.

| target             | form                                                                                                                                                                              | why                                                                                                                                                                                                                                                                                                                                                                                                                                                               | licence         |
| ------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------- |
| `.aut` (Aldebaran) | one line per edge, `(from, "label", to)`                                                                                                                                          | mCRL2 and CADP read it directly; it is what `pbessolve`'s evidence already comes out as (mCRL2 report §3)                                                                                                                                                                                                                                                                                                                                                         | mCRL2: Boost    |
| `.tla` + `.cfg`    | `VARIABLE s`, `Init == s = 0`, `Next == \/ (s = i /\ s' = j) …`, labels as `DEFINE`d predicates, `INVARIANT`/`PROPERTY`, `FairSpec` with weak fairness per labelled action (§4.6) | best install (one 2.2 MB MIT jar), Apalache for inductive proofs, `-dump dot` for pictures; the probe's own recommendation                                                                                                                                                                                                                                                                                                                                        | MIT; Apache-2.0 |
| `.smv`             | `VAR s : 0..n`, `TRANS`, `DEFINE` labels, `SPEC`/`LTLSPEC`, `JUSTICE`                                                                                                             | the easiest encoding to generate (Spin report §5), CTL beside LTL, shortest counterexamples, `AG`/`EF` as the teaching door                                                                                                                                                                                                                                                                                                                                       | LGPL            |
| `.pnml`, `.dot`    | the graph as a one-safe net / as GraphViz                                                                                                                                         | the visualiser and the teaching page, as a **picture target**; TAPAAL reads PNML for untimed checks (run with `--disable-partitioning`, every verdict replayed, a zero-state "holds" treated as no run: README.md:81-86), but its dense-time engine reads hand-built timed-arc nets with ticket places (petri/REPORT.md:405-419) that an untimed explicit graph cannot supply, and T2 rules contract time discrete, so PNML is not a door to a timed check (D-L6) | TAPAAL: GPL     |

**Breach, 2026-12-17 (legalese/l4-ide#1085).**
Every target also says which states are in breach and which parties each breach names, the `breached` and `breach` of `--json`: predicates `breached` and `breached_by_<party>` in `.tla` and `.smv`, one place for each in `.pnml`, marked exactly while the token is on such a state, a self-loop for each on the state in `.aut` (none on a state with no edge, which stays a deadlock), and a line on the node in `.dot`.
Assumed, not ruled.

The comparison's own order ("Recommendation (not ruled)", `verification/README.md` in legalese/solutions#1) is TLA+ first, PNML second, NuSMV third.
This spec amends it (skeptic L7, 2026-10-25): **TLA+ and NuSMV are built together as the first pair**, because §6.3 quotes no liveness verdict until TLC and NuSMV agree, so NuSMV cannot be third; **PNML comes last**, as a picture target (above).
`.aut` is not a target in that sense: it is the form the §6.2 bisimulation reads, and it comes first in the build only because the harness needs it before any verdict is trusted; it makes mCRL2 (119 MB, Boost licence) a required harness tool through `ltscompare`.
That order is R-L7 below, because the probes left it unruled.
Spin is not a first target: its edge, parties as processes and messages as channels, is an edge for a _symbolic_ lowering, and its global fairness switch is a trap (§1 finding 7).
Maude is not a first target: Joe Watt's semantic embedding needs a Full Maude port (register, §10).

### 6.2 Faithfulness is measured, not argued: bisimulation against the hand models

The probes left five hand-built models of **one** system with state counts 12/21, 15/30 and 10/21.
The acceptance test for the explorer is that **its graph for an L4 encoding of that same system is bisimilar to the probe's mCRL2 model**, modulo hiding and relabelling: emit `.aut`, run `ltscompare -ebisim` (or `-ebranching-bisim`) against the probe's data-free `dN-viz` LTS, and fail on inequivalence.
Two consequences of §1 finding 3:

- The L4 under test is **not** the original private example; it is `brief/d1.l4`, `brief/d2.l4`, `brief/d3.l4` (§7), which encode the brief's six variables and transitions one for one, with Bob's purchase and the message's delivery as acts (of one `World` party naming the actor in the act, §4.3 option C, until D-L8), belief as recorded state, and `Stopped` as termination.
  Then the test is about the lowering and not about two different models.
- The reference LTSs are **vendored** into l4-ide as text `.aut`, because they come from the private `legalese/solutions` repo and l4-ide's CI must not depend on it (l4-ide's CLAUDE.md §1.2, the dmnmd reasoning).
  They do not exist in solutions yet: `run.sh` writes no `-viz` LTS, only the tracked sources `verification/mcrl2/build/d{1,2,3}-viz.mcrl2` are there (skeptic L5, 2026-10-25).
  From those sources, `mcrl22lps dN-viz.mcrl2 dN.lps` then `lps2lts dN.lps dN-viz.aut` under mCRL2 202607.0, run by the author on 2026-10-25, gave `des (0,21,12)`, `des (0,30,15)` and `des (0,21,10)`, with labels of the form `step(t)`.
  Those files carry the original action names and are not the vendored ones: WP0 regenerates the reference `.aut` files from relabelled mCRL2 sources, structure-preserving (the same state and transition counts, labels in the dinner skin), and the public harness vendors only the relabelled files; the label map from the original action names to the dinner names is kept in the private record.
  Beside each vendored file the harness records the two commands, the mCRL2 version, the SHA-256 of its relabelled source and of the `.aut` when built, and the solutions commit of the source it was relabelled from, so a changed brief cannot leave the bisimulation green against a stale oracle.
  Compare against the `-viz` build, whose labels are `step(t)`; the plain `dN.lts` labels carry the whole post-state.

A generated model and a hand model agreeing up to bisimulation is the executable faithfulness the parent spec asks for, for what the `.aut` carries: the act labels and the shape of the graph.
It is not claimed to be a guard on which ledger cells §4.1 keeps.
The `.aut` compares on act labels, so two states with the same futures of acts and different ledgers are not told apart by it, and a bare run's 10-state D1 is such a merge (§4.1).
UNVERIFIED: a reviewer's prediction (2026-10-26) that `ltscompare -ebisim` of the bare 10-state D1 `.aut` against the D1 reference prints `true`; `ltscompare` was not run, so this is a prediction and not a finding.
The cheapest check is to run it.
Where two graphs are not bisimilar the harness prints the distinguishing trace, which is itself a `#TRACE` (§5.4) and so a bug report that runs.

### 6.3 Verdict agreement, positive controls, mutants

- Every property on every fixture: in-process verdict, TLC verdict, NuSMV verdict must agree; disagreement is a harness failure with no tolerated kind, because §4.6's per-action fairness is what makes TLC agree, and a disagreement is a bug in an emitter, not a reading to average.
- A tool that is not installed makes its cells **unknown**, never **holds**, and the release gate fails on any unknown liveness cell; NuSMV is in neither Homebrew nor conda (spin-smv/REPORT.md:48), so CI pins its archive and SHA-256.
- **Positive control:** D1 must violate P1 and the counterexample must be Sequence A. "If D1 passes P1 in your tool, suspect your encoding before you believe it" (BRIEF.md).
- **Mutants:** P2 and P4 hold by construction (§1 finding 7); the fixtures ship one mutant each (a cancel act; a double buy) under which they fail, so a green run is known to be able to go red.
- **Replay every counterexample** on the evaluator before printing it (TAPAAL trap b).
- **Non-vacuity of fairness.** Under every fairness assumption the harness uses, the claim "the environment eventually acts" (`<>(ledger = Taken)` in the brief's terms) must be **violated**: a fair run in which Bob never buys must exist, or "if Bob never buys, Alice eventually buys" has passed on an empty set (Spin's `pan -f` trap; TLA+ report §2's two controls).
  This is an acceptance item, not advice.

## 7. Fixtures

**`jl4/examples/explore/brief/`: the lowering test.** The brief's model, encoded one for one in L4, in the dinner skin of §0, as R-L5 ruled for the public tree: Alice, who may buy dinner for both while it is unbought; the dinner ledger, the authority that records each purchase and answers each attempt; Bob's purchase as the environment's act; the message "I bought it", delivered after it.
The fixtures are specified here (built since, in October 2026):

| file                | design                                                                                                              | expected                                                                                                                         |
| ------------------- | ------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `d1-naive.l4`       | Alice buys on the belief her check left                                                                             | P1 violated, the three-step counterexample; bisimilar to `d1-viz.aut`; 12 / 21                                                   |
| `d2-reread.l4`      | re-read as one act, buy as another                                                                                  | P1 violated, re-read, Bob's purchase, buy; bisimilar to `d2-viz.aut`; 15 / 30                                                    |
| `d3-atomic.l4`      | the ledger checks and accepts in one act                                                                            | P1, P2, P4 hold; P3 reachable; bisimilar to `d3-viz.aut`; 10 / 21                                                                |
| `properties.l4`     | P1 to P6 as boolean decisions over the ledger and standing                                                          |                                                                                                                                  |
| `mutants/`          | `d3-cancel.l4` (P4 must fail), `d3-double.l4` (P2 must fail)                                                        |                                                                                                                                  |
| `refused-number.l4` | a permission whose act carries a `NUMBER` payload                                                                   | refused, naming the binder, its type and the constructor; exit non-zero; the finite constructors beside it still explored (§4.2) |
| `reference/*.aut`   | the probes' `-viz` LTSs, relabelled to the dinner skin (§6.2) and vendored as text, with the mCRL2 version recorded |                                                                                                                                  |

D1 and D2 are **wrong on purpose** and live beside a README that says so, so that nobody fixes them.

The original private example (§0) is kept in the private probes repository (legalese/solutions#1); no fixture, work package or acceptance item of this spec depends on it.

Owed, not promised: the 2022 PDPA breach-notification race (parent Phase 3, "reproduce the regulatory race condition as a regression fixture") has a hand-built UPPAAL model and no L4 encoding on record; it is listed in §10, not here.

## 8. Work packages

Sized for a Workflow of at most ten agents.
WP0 gates everything; WP2 and WP3 run in parallel after WP1; WP4 after both.
Each agent's final message states what it did **not** attempt.

| WP                         | does                                                                                                                                                                                                                                                                                                                                                                                         | files                                                                    | acceptance                                                                                                                                                                                                                                                                                                                              | oracle                                             |
| -------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------- |
| **WP0 fixtures**           | encode the brief's model as §7's three dinner-skin contracts plus properties and mutants; regenerate the three `-viz` `.aut` references from relabelled mCRL2 sources and vendor them with their commands, mCRL2 version and SHA-256 (§6.2); re-encoding the original private example is tracked privately, with its own preconditions, and is not a work package of this spec               | `jl4/examples/explore/brief/*`                                           | `l4 run` green on all; hand-written `#TRACE`s of the three-step D1 path on `brief/d1.l4` show the bad purchase; each fixture's dinners-bought ledger compared trace by trace, not its `FULFILLED` line, since every trace prints `FULFILLED` under a wrong read (§4.3); the relabelled `.aut` files keep the counts 12/21, 15/30, 10/21 | BRIEF.md's transitions, read one for one           |
| **WP1 explorer**           | `l4 explore`: BFS over positions via `L4.Lts.WhatIf`; canonical state (§4.1); finite-binder enumeration and loud refusal (§4.2); bounds and coverage line (§4.4); terminal self-loops (§4.6); `--json` and `--dot`                                                                                                                                                                           | `jl4-core/src/L4/Lts/Explore.hs`, `jl4/app/L4/Cli/Explore.hs`, `Main.hs` | state and transition counts 12/21, 15/30, 10/21 on the three fixtures; terminates; coverage line names the refused binder on a fixture with a `NUMBER` payload                                                                                                                                                                          | the probes' counts (BRIEF.md and the five reports) |
| **WP2 in-process checker** | `--check`: label states with the boolean decisions; safety, reachability, step-safety; three verdicts; counterexample as a `#TRACE` that `l4 run` reproduces                                                                                                                                                                                                                                 | `L4/Lts/Explore/Check.hs`                                                | D1 and D2 violate P1 with the expected paths; D3 holds; P3 reachable everywhere; mutants fail P2/P4; every printed counterexample replays red                                                                                                                                                                                           | BRIEF.md's P1 to P4 table                          |
| **WP3 emitters**           | `.aut` first (the oracle), then `.tla`+`.cfg` and `.smv` together, then `.dot`, then `.pnml` last (§6.1 order); fairness per labelled action, §4.6 and §5.3                                                                                                                                                                                                                                  | `L4/Lts/Explore/Emit/*.hs`, `l4 explore --emit`                          | files load in mCRL2 (`ltsconvert`), TLC and NuSMV without edits, where installed                                                                                                                                                                                                                                                        | each tool's own parser                             |
| **WP4 harness**            | bisimulation against the vendored `reference/*.aut` (§6.2); verdict agreement across in-process, TLC, NuSMV incl. P5/P6 under fairness; positive control; non-vacuity of fairness; mutant checks; one `make`/`cabal` target that marks any tool not installed as **unknown**, loudly, fails the release gate on an unknown liveness cell (§6.3), and never reaches into `legalese/solutions` | `jl4/examples/explore/harness/`, CI job                                  | all of §6.3 green on the three `brief/` fixtures; `<>(environment acted)` violated under every fairness used                                                                                                                                                                                                                            | the vendored `.aut` files                          |
| **WP5 docs**               | `doc/reference/regulative/explore.md` one sentence per line: what the graph is, what the coverage line means, loud and silent failures sorted (CLAUDE.md rule 7); update `lts-list.md`'s "picture may follow" note                                                                                                                                                                           | `doc/`                                                                   | `doc/test-docs.sh` green                                                                                                                                                                                                                                                                                                                |                                                    |
| **WP6 parent edits**       | §11's four edits to `VERIFICATION-BACKEND-LOWERING-SPEC.md`                                                                                                                                                                                                                                                                                                                                  | that file                                                                | diff is four hunks                                                                                                                                                                                                                                                                                                                      |                                                    |

Not in any package, by design: a symbolic lowering; a property syntax; dense time; UPPAAL; the PDPA fixture; Maude.

## 9. Rulings (ruled 2026-10-25 on the Lowering Rulings bench)

Meng marked every card on the bench on 2026-10-25 between 14:32 and 14:41 UTC, on its version 4, under the legalese.com account (https://claude.ai/artifact/91v4P8RffWfqxrP7Ba5u96); the marks were copied verbatim the same evening into the bench's regenerated copy under the gmail account, https://claude.ai/artifact/CwGXLC6dCAzUfFGZQ2VDye, which is the link cited below; the bench page itself narrates the original case and is not to be made public without the same re-skin.
Each ruling is recorded on its line; the text above each ruling is the proposal as it stood when marked, re-skinned after the mark under L5 into the scenario of §0, and the marked text is in the private record.

These are visible to a rule author or a reader of the output, so they are Meng's; everything else in this document is assumed and labelled.

- **R-L1 Phase 0 and the explicit route.** Rule that parent Phase 0 does not gate the explicit route: §3's table answers items 1 and 2 (IR, reference semantics) for this route only, and they reopen for the symbolic lowering (D-L1); defeasibility (D-L3) and the assertion surface (D-L2) stay in the parent register with their triggers. This is the first ruling that makes the jl4 evaluator the reference semantics for deontic verification (BACKEND-PORTFOLIO's I2 has ruling P1 still proposed; LTS-VISUALISER §2.4 is scoped to P2 and declines the fan-out), so it is a ruling, not a confirmation, and the bisimulation of §6.2 is the only oracle independent of the evaluator. Recommendation: accept; the alternative is a Phase 0 that blocks on a property nobody has yet asked.
  **Ruled 2026-10-25, card L1: accept**, with the card's three conditions (D-L1 reopens parent items 1 and 2 for the symbolic route; D-L2 and D-L3 stay in the parent register with their triggers; WP6's four edits); Meng's note: "Agree with the three conditions." Bench: https://claude.ai/artifact/CwGXLC6dCAzUfFGZQ2VDye#L1.
- **R-L2 Where the environment lives.** A: in the contract, as parties with `MAY` composed by `RAND` (§4.3), which needs NORM-LOG-SPEC N10's goal A (lockstep operands, ruled 2026-10-11, built for `RAND` by smucclaw/l4-ide#1069 and not for `ROR`; D-L8 points at it) and card B1 (on `unstable` since legalese/l4-ide#743) before it runs; B: as an alphabet of external events supplied beside the source, a new input surface; C: in the contract, as acts of one chain whose closed action type names the actor (§4.3), which runs on today's evaluator for a chain that is a `MAY` at every point, and **silently drops other parties' events while a `MUST` or `SHANT` is pending** (§4.3, measured). Recommendation: C now, for WP0 and the operational lowering, whose fixtures are all-`MAY` chains, with the explorer and the ledger refusing a C-shaped chain that holds a `MUST` or `SHANT` over other parties' acts; A registered as D-L8 and the fixtures rewritten as A when it lands, their graphs unchanged; B is not built. The first draft recommended A as "existing syntax"; buy-blocker's measurement of 2026-10-25 (§1 finding 10) showed it reads the record wrongly in both operand orders.
  **Ruled 2026-10-25, card L2: accept, option C**, as printed: C now for WP0 and the operational lowering, the explorer and the ledger refusing a C-shaped chain that holds a `MUST` or `SHANT` over other parties' acts, A registered as D-L8, B not built; no note. Recorded after the mark: D-L9 (`specs/todo/PARTY-BINDER-SPEC.md`, scoped the same day) offers C a route to `PARTY` as the actor without D-L8; it is a proposal and changes nothing in this ruling. Bench: https://claude.ai/artifact/CwGXLC6dCAzUfFGZQ2VDye#L2.
- **R-L3** is folded into R-L7: TLC and NuSMV are built together and must agree on liveness; a disagreement blocks, a missing tool yields unknown (§6.3).
- **R-L4 Refusal over sampling for unbounded binders** (§4.2). Recommendation: refuse, loudly and with a non-zero exit, per constructor; an author-declared finite domain is the third option, registered as D-L7, and no tool-chosen sample is ever offered. The first draft cited the parent's R-V8 Bedrock figures as precedent; they describe an over-refusing sound tool and cut the other way, so they are withdrawn here.
  **Ruled 2026-10-25, card L4: accept, option A**: refuse per constructor, loudly, non-zero exit; D-L7 stays registered; no tool-chosen sample; no note. Bench: https://claude.ai/artifact/CwGXLC6dCAzUfFGZQ2VDye#L4.
  **Amended 2026-12-29, in session: accept** ([SYMBOLIC-OPEN-ACTS-SPEC.md](SYMBOLIC-OPEN-ACTS-SPEC.md) §9, R-OA1, with R-OA2 and R-OA3). Not built: until it is, `l4 explore` refuses as ruled above.
  Text: _"An act with an open `NUMBER` may be explored, and not refused, where the explorer splits the numbers into classes and all of these hold: every number in a class has the same outcome at every obligation in force that the act could match; the evaluator, and not the solver, decides that outcome and makes the move, at one number from each class; a solver has proved that no number is outside every class; and the rule does not go on to use the number. The output names each class, the number tried and the solver. Where any of these is missing, the constructor is refused as ruled on 2026-10-25. A number tried without that proof is a sample, and is still never offered."_
  What changes: a refusal becomes a set of moves where there is a proof. What does not: no sample, the loud refusal and its exit status, D-L7, and the evaluator as the reference semantics (R-L1).
- **R-L5 What enters the public tree.** The brief's model goes into l4-ide in a neutral skin (§7), and the original private example stays in the private `solutions` repo. The branch is unpushed, so the ruling covers the specs on it too. A: the fixture split as stated, with the specs in the same skin before the push; B: push the specs as they stood; C: keep everything private. Recommendation: A; it keeps CI free of the private repo.
  **Ruled 2026-10-25, card L5: modify, option A.** The scenario of the specs and fixtures is Alice and Bob each wanting to buy dinner unless the other already has, a classic race condition, and how L4 deals with it; the specs name no external case. Meng's note is held in the private record. Bench: https://claude.ai/artifact/CwGXLC6dCAzUfFGZQ2VDye#L5.
- **R-L6 TLA+ fairness, reversed.** The first draft recommended `WF_vars(Next)` over real steps and rejected a per-action list as one more place to diverge; TLC showed `WF_vars(Next)` violates P5 and P6 on D3 (§1 finding 11). Recommendation: weak fairness per labelled action, derived from the graph by the emitter (§4.6), with the `lastAct`/`beat` step encoding kept so a pause is a visible step; a reader of an emitted `.tla` sees the list.
- **R-L7 Target order.** The comparison in legalese/solutions#1 recommends TLA+ first, PNML second, NuSMV third, Spin as the alternative; it marks this "not ruled". Recommendation: TLA+ and NuSMV together as the first pair (the harness needs both for liveness), PNML last as a picture target (not a dense-time door: T2, petri/REPORT.md:405-419), Spin kept as the alternative, Maude and UPPAAL out; `.aut` built first as the harness oracle, which makes mCRL2 a required harness tool. The parent's phase order (Z3, Alloy, UPPAAL/TAPAAL, TLA+) is reordered by this for the explicit route, and WP6 says so.
  **Ruled 2026-10-25, card L7: accept, option A**: TLA+ and NuSMV as the first pair, PNML last as a picture target, Spin the alternative, Maude and UPPAAL out, `.aut` first as the harness oracle with mCRL2 a required harness tool, fairness per labelled action (R-L6 folded in); no note. Bench: https://claude.ai/artifact/CwGXLC6dCAzUfFGZQ2VDye#L7.
  **Amended 2026-10-30 for the enterprise edition only.** Meng, relayed in GM's handoff of 2026-10-30: "I'd actually be okay with adding Maude and F\*"; he then fired BINGOCARD, whose action adds a `.maude` `--emit` target in the private `legalese/l4-verify`, not in l4-ide (BACKEND-PORTFOLIO-SPEC §2.5.1, Decision 1).
  The community explorer's targets are unchanged by this, and UPPAAL stays out of both editions, as R-L7 ruled on 2026-10-25; its licence restricts commercial use, so it could not be run in l4-ide either (BACKEND-PORTFOLIO-SPEC §2.5.1, Decision 2).
- **R-L8 What a run keeps in a state (§4.1): A and A+ together, not B. Ruled 2026-10-26, in session, not on the bench**, on the conditions that a property input named for a cell no literal `RECORD`, `COMMIT` or `ATTEST` writes is refused with exit 1 unless `--unwritten CELL` names it (nothing is refused where a write names its cell by a non-literal), that `--emit` with no property named keeps every written cell that any property-shaped rule reads and nothing changes for a bare run or for `--emit` with a property named, and that a property does not `RECALL` itself; Meng's note, verbatim: "okay. in that case i will take your recommendation to do A and A+ together, please go ahead." Built in `67a61e4ed`.

## 10. Register of deferred obligations

| id        | deferred                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | trigger                                                                                                            | owed by             |
| --------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------ | ------------------- |
| **D-L1**  | the symbolic lowering (parties as processes, obligations as records, clocks as variables), as each probe's §5 mapped it; it **reopens parent Phase 0 items 1 and 2** (IR, reference semantics), which §3 answers for the explicit route only                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      | the first fixture whose explicit graph exceeds the explorer's bounds with the frontier not exhausted               | §2, §3              |
| **D-L2**  | the assertion-language surface syntax (parent Phase 3)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | the first property that cannot be written as a boolean decision over the position; liveness is the likely one      | §3, §5.1            |
| **D-L3**  | defeasibility (parent D1's other half)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | the first fixture with a priority, an exception or a contrary-to-duty chain                                        | §3                  |
| **D-L4**  | porting Joe Watt's 2023 Maude semantics from Full Maude to plain `mod`, and adding state and guards (Maude report §5b, about 25 lines sketched)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | a decision to make Maude the reference _host_ rather than a backend                                                | §3                  |
| **D-L5**  | the PDPA breach-notification race as an L4 fixture                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | the pilot's L4 encoding being located or rewritten; the 2022 model is UPPAAL only                                  | §7                  |
| **D-L6**  | dense time as a _checked_ property (UPPAAL is out on licence; TAPAAL `verifytapn` is the one engine that ran, with the traps of §1 finding 8, and it needs hand-built timed-arc nets, not PNML from the explicit graph)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | T2 being revisited, or a timed property the integer-clock cross-validators of §4.5 cannot state                    | §4.5, §6.1          |
| **D-L8**  | **not a new obligation**: a pointer to NORM-LOG-SPEC N10's goal A, lockstep `RAND`/`ROR` operands one event at a time (ruled 2026-10-11 by METRONOME, draft legalese/l4-ide#499; built for `RAND` by smucclaw/l4-ide#1069, Note [Operands in step] in Machine.hs; an `ROR` still runs each operand over the whole trace before the next), with N10's conditions (a corpus evaluation differential; a ruling on a losing `ROR` alternative's entries) and N12 for black-ink reads; when it lands, §4.3 option A replaces option C with no change to the fixtures' graphs                                                                                                                                                                           | N10's own trigger; this spec adds the first fixture whose parties act on one official record as a reason           | §4.3                |
| **D-L9**  | a party bound by the matching event, `ANY [Cast] p [IN roll] [WHO …] MAY/SHANT act`, one obligation consumed once with the actor in scope in the continuation an act reached, a `MAY`'s `HENCE` or a `SHANT`'s `LEST` (`specs/todo/PARTY-BINDER-SPEC.md`, proposed 2026-10-25 at WHODUNIT, reviewed by the every-each session the same day, nothing built); it gives option C `PARTY` as the actor for all-`MAY` chains without D-L8, and leaves C's silent `MUST`/`SHANT` limit to D-L8                                                                                                                                                                                                                                                          | a ruling on that spec's R-P1; the first fixture whose ledger `party` column must hold the real actor is the reason | §1 finding 10, §4.3 |
| **D-L7**  | an author-declared finite domain per unbounded binder, with the bound printed and the verdict "holds within <domain>" (every probe's route for `NUMBER`; the parent's open question "checked up to scope N", VERIFICATION-BACKEND-LOWERING-SPEC.md:532)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | the first fixture with a money payload                                                                             | §4.2                |
| **D-L10** | **not a new obligation**: a pointer to NORM-LOG-SPEC N12, whether a `RECALL` re-served within one temporal scope should see a later `RECORD` (smucclaw/l4-ide#1034, open when read on 2026-10-26, and the issue records no ruling). The ledger session reported on 2026-10-26 that Meng ruled option D, a ledger read's cache entry keyed on the ledger's version; that report was not checked against a ruling, and D is not built. If it lands, the cached answer that the explorer keeps in a state for a no-input ledger-reading rule (`jl4-core/src/L4/Lts/Explore.hs`, commit `0087ebbbb`) becomes redundant, and `LtsExploreSpec` case 5 (note then peek against peek then note) should fail, which is the signal to remove that component |
| **D-L11** | exploring an open `NUMBER` that the rule goes on to use (a receipt for the amount paid, a ledger, a running balance), which needs a state that holds a symbol and what is known of it, and a rule for when two such states are one (proposed with [SYMBOLIC-OPEN-ACTS-SPEC.md](SYMBOLIC-OPEN-ACTS-SPEC.md) §10, 2026-12-29)                                                                                                                                                                                                                                                                                                                                                                                                                       | Stage 1 of that spec having landed, and a property someone wants to check that needs the number                    | §4.2                |

## 11. Edits to the parent spec (WP6)

1. In §"Deferred obligations", row **D1** (the parent register's D1, not the probes' design D1 nor UNKNOWN-EVALUATION-SPEC §9's D1), append: _"Triggered 2026-10-24 by the safety property of a check-then-act race. [REGULATIVE-LOWERING-SPEC.md](REGULATIVE-LOWERING-SPEC.md) §3 answers the IR and reference-semantics items for the explicit-LTS route only (its R-L1); they reopen for the symbolic lowering (its D-L1). Defeasibility is still owed (its D-L3, trigger: a priority, an exception or a contrary-to-duty chain); the assertion surface is still owed (its D-L2, trigger: the first property not writable as a boolean decision)."_ and qualify "Phase 2 cannot start without it" with "except the explicit-LTS route".
   The row is not otherwise changed.
2. In §"Open Questions", **Witness translation**, append: _"Answered for the explicit-LTS route by REGULATIVE-LOWERING-SPEC §5.4: a state is a path of events, so a counterexample is a `#TRACE`."_
3. At :148, "portfolio invariant I1" names the architecture pattern; the evaluator-as-oracle invariant is BACKEND-PORTFOLIO-SPEC I2 (:239). Correct the number (skeptic L1, 2026-10-25).
4. After the phase order (:161-187), add one line: _"For the explicit-LTS route, REGULATIVE-LOWERING-SPEC R-L7 orders the emitters TLA+ with NuSMV, then PNML as a picture; Z3 and Alloy are untouched by it."_

## 12. What this spec does not claim

- On this branch the explorer is built, and the state counts quoted (12/21, 15/30, 10/21) are the probes' hand models, which `l4 explore` reproduces only under the run written out in `jl4/examples/explore/brief/README.md` (the clock bounded at closing, and the cells `properties.l4` reads kept with `--keep` and `--keep-latest`, or named by the properties, or kept by `--emit` with none named, §4.1).
  A bare `l4 explore d1-naive.l4` reports 20 states and 38 transitions (measured 2026-10-26 at `8cf825feb`).
  On `unstable` nothing of this is built (true until 2026-10-27, when #759 was merged).
- Three silent failures of `l4 explore` were reproduced on 2026-10-26 at `8cf825feb`, each exiting 0 on a confident line, and are fixed in `2c24d9547` (assumed, not ruled: the exit status of an error case is for Meng to rule on).
  An `--until` before the contract's outset fired no act and held every `--always` and `--stays` property of the one state, D1's P1 included; it now exits 1.
  A file with no `#TRACE` and a named property, `--emit` or `--fair` printed "Nothing to explore" and exited 0; it now exits 1, and still exits 0 when none of those was asked for.
  A position that merged into a state already seen dropped its coverage notes, so the coverage line could say "no write-only cell dropped" when a cell was written and dropped; it now notes them.
- The fourth silent failure, a property input named for a cell nothing writes (read as an empty list in every state, so the property held vacuously and the run exited 0), was by design until Meng ruled on 2026-10-26 (R-L8, §4.1); since `67a61e4ed` it is refused, exit 1, unless `--unwritten` names the cell.
  What stays silent is a cell the file's text does write but no state explored has written: the property's line says "never written in any state explored", and the exit status is 0.
- Not verified, and so not claimed: that the bisimulation of §6.2 cannot see the bare 10-state D1 (§6.2, UNVERIFIED); and whether a `RECALL` can name its cell by a non-literal expression.
  The parser reads the cell as an expression (`jl4-core/src/L4/Parser.hs`, `recallExpr`, read) and `readSitesOf` keeps only literal names (`jl4-core/src/L4/Lts/Explore.hs`), so a computed name would not be kept; whether the grammar admits one was not checked.
- `--emit` with no property named keeps the written cells that property-shaped rules read, found by their shape.
  A helper rule of that shape that is not a property adds its input's name, which changes nothing unless a write names that cell, and a consumer's property over a cell that no rule or property of the file mentions is not served.
  The 12-state D1 `.aut` is measured; that it is the model a given checker needs is not.
- The ledger of the companion spec is in this tree as well, from `mengwong/lowering-ledger`.
- The probes ran on 10 to 25 untimed states; nothing here says the explicit route scales to a whole contract, and D-L1 exists because it may not.
- The probes' models were written by Sonnet agents from one brief and spot-checked against their logs by the parent session; the bisimulation check of §6.2 is what would make them an oracle rather than a reference.
- The probe reports cited here are in the private `legalese/solutions` repo, pushed 2026-10-25 as draft PR legalese/solutions#1 (commit `b0de111`), so they resolve for the team and for nobody else.
- Neither §4.3 option has been run end to end by this spec's author; skeptic L2's run (Alice-first operand order reads zero official rows) and buy-blocker's measurement (neither order reads the record in event order, both builds) are the evidence for A's failure, recorded in §1 finding 10, and buy-blocker's same-strand control is the evidence that C's reads work.
- Ten of this spec's claims were corrected on 2026-10-25 by the skeptics of the Lowering Rulings bench, and each correction is marked where it lands (§1 findings 10 and 11, §4.2, §4.3, §4.5, §4.6, §6.1, §6.2, §9); the first drafts are in the session record, not in this branch.
