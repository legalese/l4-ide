# Verification Backend Lowering Specification

> `main` has an `l4 prove` and an `l4 coverage` of its own, later than those of this document, and `unstable` is to take them (#1548).
> What each answers, and which is right (checked 2026-12-30): [the analyses on both branches](../as-built/analyses-on-both-branches.md).
> The rulings below are about the engine that `unstable` had before it took them.
>
> **Ruled 2027-01-01 by Meng, for the merge that takes them: four things that a user of `unstable` sees change.**
>
> 1. `l4 prove --json` calls a claim whose condition is never `TRUE` `"proved"`, with `"saysNothing"` beside it, and no longer `"vacuous"`.
>    The page on `l4 prove` tells a script to read `saysNothing`.
> 2. `l4 verify` exits 2 where it finds something; 1 means a file or an option that it could not use, or a rule that may refuse under `--fail-on-may-refuse`.
> 3. A date in an answer of `l4 prove` and `l4 coverage` is written in words, `15 January 2025`, and no longer `DATE_FROM_DMY OF 15, 1, 2025`.
>    This replaces default (a) of the amendments "`l4 coverage` reads dates" and "`l4 coverage` reads day numbers".
>    The form that L4 reads is to be printed beside the words in a later change; it is proposed, not built.
> 4. `main`'s report of `l4 coverage` takes the place of TALLYSTICK items 4 to 6 and CROSSWORD items 1 to 4 ([CATALA-EXPORT-SPEC](../todo/CATALA-EXPORT-SPEC.md), "A standalone report").
>
> Accepted by Meng the same day, of what the last readings of that merge changed:
>
> 5. `l4 verify` calls a condition "repeated" where any one of the places that use it can do without it, and says that the rule may still need it once.
>    Before, it said that the condition excludes nothing.
> 6. `l4 verify` has no such finding where one of the places needs the condition.
> 7. `l4 lts` says "it can only end in breach" only of a contract whose duties each bind one named party and fall due `WITHIN` a time from when they begin.
> 8. An edge in the report of `l4 coverage` ends only at values where the condition has an answer.

**Status:** Proposal. **Phase 1 is ruled, and partly built: `l4 prove` is on `unstable`.** R-V1–R-V10 were answered by Meng on 2026-09-07 (§"Phase 1 rulings").
`l4 prove` was built on `feat/l4-prove` and merged into `unstable` by legalese/l4-ide#784 on 2026-11-12 (merge commit `2818cc21e`).
What #784 built, by ruling: R-V2's unfolding (every reached `DECIDE` a `define-fun`), not its generated obligations; R-V3's selection of obligations (an `#ASSERT` that reads a section `GIVEN` and that the evaluator did not decide), not its diagnostic reword; R-V4 (each `analyzeSafety` clause a side condition or a named refusal); R-V5; R-V6 with z3 only; R-V7 except `STRING`, `DATE`, optional types and a bodiless `DECLARE` as an uninterpreted sort, all of which `jl4-core/src/L4/Prove/Lower.hs` refuses by name (`sortOf`, `datatypeSort`); [PROVER-COVERAGE-SPEC.md](../todo/PROVER-COVERAGE-SPEC.md) plans the date and the option; R-V8.
`l4 prove` has since gained cvc5 as a second solver, asked where z3 gives no answer (2026-11-25, smucclaw/l4-ide#1098; decided by Claude 2026-11-25, pending Meng's review; see the note under R-V6).
**R-V10 is discharged as a design** in #784 (2026-10-30): the Mode A/B gate now calls the real emitted scope at a witness per realisable combination; executing it needs catala, which runs on nye and in CI's `catala-validate` job when a change touches the `catala` paths filter (Catala 1.3.0). See CATALA-EXPORT-SPEC §8.4's discharge note.
R-V3's `deferred` outcome and its `l4 run` exit-code change are withdrawn: UNKNOWN-EVALUATION-SPEC U1b (ruled 2026-10-01) supersedes them, by Meng's firing of PECKINGORDER on 2026-10-30; see the note under R-V3.
**Author:** Meng Wong
**Date:** 2026-06-29 (Phase 1 rulings appended 2026-09-07)
**Related:** [BOUNDED-DEONTICS-SPEC.md](../todo/BOUNDED-DEONTICS-SPEC.md), [ACTUS-L4-BRIDGE-SPEC.md](../done/ACTUS-L4-BRIDGE-SPEC.md), [DEONTIC-TRACE-API-SPEC.md](../done/DEONTIC-TRACE-API-SPEC.md), [PROHIBITION-BREACH-SPEC.md](../done/PROHIBITION-BREACH-SPEC.md)

## Overview

This specification elaborates **Phase 2 of [BOUNDED-DEONTICS-SPEC.md](../todo/BOUNDED-DEONTICS-SPEC.md)** ("Transpilation to Verification Backends") into a concrete architecture for **lowering** L4 to a portfolio of formal-methods tools: Z3 (SMT), Alloy, TLA+, NuSMV/nuXmv, UPPAAL, TAPAAL, SPIN/Promela, and Maude.

The thesis, in the vocabulary the bounded-deontics spec already establishes:

- The **object level** is the _letter_ of the law — the mechanics, written as `DO`/`HENCE`/`LEST` choice points.
- The **assertion level** is the _spirit_ of the law — properties written in temporal logic over paths.
- **Verification is the search for the gap between them**: a counterexample to a spirit-level property, expressed in the letter-level model, is a loophole, a race condition, or an impossible requirement.

Two case studies already validate the approach and, between them, motivate the _whole_ portfolio rather than any single tool:

1. **A regulatory race condition.** Formalizing a piece of secondary legislation surfaced a deontic + temporal double-bind: under certain timings, one clause _obliged_ an act while another _prohibited_ it. This is a **timed reachability** counterexample — squarely UPPAAL/TAPAAL territory, and the reason timed tools are not optional.
2. **An insurance payout ambiguity.** Formalizing a payout formula surfaced an arithmetic under-specification that leaked money. This is an **SMT satisfiability** question — Z3 territory.

No single backend answers both. The design problem is therefore not "pick a model checker" but "lower faithfully to many, each chosen by the question it answers."

## Design Principle: Fan-Out, Not a Pipeline

"Lowering" is the right word, but this is **not a linear pipeline to one target**. The backends inhabit genuinely different semantic universes — relational (Alloy), arithmetic/SMT (Z3), temporal-over-state-machines (TLA+, NuSMV), dense-timed (UPPAAL, TAPAAL), rewriting (Maude). It is a **fan-out of semantics-preserving translations**.

What makes the fan-out trustworthy is not any individual translator but the fact that **they all refine one reference semantics**:

> **The single source of truth is an L4 _core IR_ with a pinned semantics.** Each backend is a lowering carrying an explicit _faithfulness obligation_ against that semantics.

The failure mode to avoid: N backends each quietly encoding a slightly different notion of "obligation" or "deadline," disagreeing on a fixture, and leaving the user trusting _none_ of them — strictly worse than having one. Faithfulness is the central engineering risk, not coverage.

```
                          ┌──→ Z3 / SMT           (arithmetic, satisfiability, witnesses)
                          ├──→ Alloy 6            (relational, bounded conflict-finding)
 L4 source → Core IR ─────┼──→ TLA+ / nuXmv       (protocols: safety + liveness)
 (pinned semantics)       ├──→ UPPAAL / TAPAAL    (dense-time deadlines)
                          └──→ SPIN, Maude        (async message-passing; rewriting)
                                   │
                                   └── cross-validation harness asserts agreement
```

## The Backend Portfolio

Choose the backend by the **question class**, not by completeness for its own sake.

| Backend                   | Semantic model                                                 | Answers best                                                              | L4 driver                                                             |
| ------------------------- | -------------------------------------------------------------- | ------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| **Z3 / SMT**              | Quantifier-free theories (LIA/LRA/NIA, datatypes, strings)     | "Is this formula well-defined? Find a satisfying / violating assignment." | Fee tables, payout formulas (insurance leak), totality checks         |
| **Alloy 6**               | Relational FOL, bounded (small-scope) + LTL                    | "Find a small instance where clause A obliges and B forbids."             | Structural invariants; deontic double-bind counterexamples            |
| **TLA+** (TLC / Apalache) | State machines + temporal logic of actions; fairness           | "Safety _and_ liveness of a multi-party protocol."                        | Negotiation, multi-step settlement; "settlement eventually completes" |
| **NuSMV / nuXmv**         | Symbolic (BDD) + SAT/IC3; CTL + LTL; nuXmv adds infinite-state | "Does this finite control-state contract satisfy this CTL/LTL property?"  | Loophole = CTL violation → trace                                      |
| **UPPAAL**                | Networks of timed automata, dense clocks, TCTL                 | "Is the double-bind state reachable within these deadlines?"              | The regulatory race condition; clock-bearing clauses                  |
| **TAPAAL**                | Timed-arc Petri nets, dense time, TCTL                         | Same as UPPAAL, with token/resource-flow concurrency                      | Parties-as-token-flows; resource accounting                           |
| **SPIN / Promela**        | Explicit-state LTL; async processes                            | "Does this message-passing protocol deadlock / violate LTL?"              | Asynchronous offer/acceptance protocols                               |
| **Maude**                 | Rewriting logic; executable semantics                          | Operational reference + reachability/LTL                                  | Candidate _host for the reference semantics itself_                   |

### Three orthogonal axes

The portfolio also partitions along axes that should drive sequencing and UX:

1. **Witness-finding vs proof.** Bounded engines (Alloy, BMC, Z3-sat) return a _counterexample_; unbounded engines (UPPAAL exhaustive reachability, IC3 in nuXmv, Apalache, TLC) attempt a _proof_.
2. **Untimed vs timed.** Only UPPAAL/TAPAAL model dense clocks; everywhere else, deadlines must be faked as step counts (lossy for genuine real-time deadlines).
3. **Bounded vs unbounded** state/scope.

The use cases line up with the witness/proof axis:

| Use case                       | Wants       | Backend bias                                                                         |
| ------------------------------ | ----------- | ------------------------------------------------------------------------------------ |
| Consumer-facing wizards        | **Witness** | "Here is the scenario where you are double-bound" beats a green check; SMT/Alloy/BMC |
| Negotiation / contract testing | **Witness** | Fast counterexamples per draft; SMT/Alloy                                            |
| Rules-as-code / legislation    | **Proof**   | Assurance over all reachable states; UPPAAL/Apalache/IC3                             |

Witnesses are also _more explainable_, which matters because explanation (via the [deontic trace API](../done/DEONTIC-TRACE-API-SPEC.md)) is a first-class deliverable, not an afterthought.

## The Core IR and the Semantic Gap

The IR must capture, with a pinned semantics, everything a backend needs:

| L4 construct                    | IR concept                            | Lowers to                                                                     |
| ------------------------------- | ------------------------------------- | ----------------------------------------------------------------------------- |
| `DO` / `HENCE` / `LEST`         | Choice point with branch outcomes     | State-machine transitions (TLA+, NuSMV); automaton edges (UPPAAL)             |
| `MUST` / `MAY` / `SHANT`        | Deontic-sugared transitions + valence | Same transitions + assertion-level marking                                    |
| `WITHIN` / `BEFORE` (deadlines) | Clock constraints                     | Clocks + invariants/guards (UPPAAL/TAPAAL); step counters (untimed)           |
| `PARTY` (multi-party)           | Concurrent agents                     | Process interleaving (TLA+/SPIN); automata networks (UPPAAL); tokens (TAPAAL) |
| Fee tables, formulas, money     | Arithmetic over LIA/LRA/NIA           | SMT theories (Z3); bounded ints elsewhere                                     |
| Records, enums, parties as data | Algebraic datatypes / relations       | Datatypes (Z3, TLA+); relations (Alloy)                                       |
| Assertion level (LTL/CTL/TCTL)  | Property language                     | Native temporal logic of each backend                                         |

The **assertion language** itself needs first-class L4 syntax (see [BOUNDED-DEONTICS-SPEC.md](../todo/BOUNDED-DEONTICS-SPEC.md) Phase 3) so that the "spirit" can be authored alongside the "letter" and lowered to whichever logic the chosen backend speaks (LTL, CTL, TCTL).

### Worked fragment: the timed double-bind

```l4
-- Object level (the letter): two clauses with deadlines
UPON notice_served
  PARTY operator MUST remediate WITHIN 30 days
    HENCE compliant
    LEST  penalty

UPON assessment_pending
  PARTY operator SHANT remediate UNTIL assessment_complete
    HENCE compliant
    LEST  breach
```

```
-- Assertion level (the spirit): no reachable state simultaneously
-- obliges and forbids the same act
AG ¬( obligation(operator, remediate) ∧ prohibition(operator, remediate) )
```

If `assessment_complete` can lag past day 30, UPPAAL finds a clock valuation reaching the forbidden conjunction — the race condition, returned as a concrete timed trace. An untimed encoding can _miss_ it, because the bug lives in the clock region, not the control state. This is precisely why timed tools are in the portfolio.

## The Crux: Defeasibility

**Every backend listed is classical and monotonic. Law is defeasible.** Governatori's program — priorities, exceptions, contrary-to-duty (CTD) obligations, reparational chains — does not lower natively to Z3, TLA+, or UPPAAL. The Chisholm-paradox family means a naive deontic encoding will report "conflicts" that are artifacts of the encoding, not bugs in the law. **That is the single fastest way to discredit the whole approach.**

Two viable strategies, and the IR must commit to one (or layer both):

1. **Discharge defeasibility in the IR before lowering.** Evaluate the priority/argumentation semantics to a concrete _extension_ — the set of in-force obligations per state — compiling exceptions and overrides into explicit guards. The classical backend then checks a monotonic theory that already reflects the defeasible conclusions.
2. **Stratify.** Keep a non-monotonic layer (ASP — clingo/DLV — which is natively defeasible) for the in-force determination, and hand the resulting per-state obligation set to the classical backend for temporal/arithmetic/timed checking.

A reported conflict is only trustworthy once defeasibility is correctly discharged. The regulatory race condition above is real precisely _because_ it survives that discharge — distinguishing genuine conflicts from encoding artifacts is a core obligation of this work, not a detail.

## Faithfulness and the Cross-Validation Harness

Faithfulness must be **executable**, not argued:

- A corpus of L4 fixtures (drawn from `jl4/examples/` and the case studies) is lowered to **every applicable backend** and each backend's verdict + witness is recorded.
- The harness **asserts cross-backend agreement**: where two backends can answer the same query, they must agree on satisfiability and (up to representation) on the witness. Disagreement is a faithfulness bug in a lowering, surfaced as a test failure.
- This is differential testing across backends, and it slots into the existing golden-file workflow (see `AGENTS.md` §3.1).

The principle generalizes a hard-won lesson: bugs hide in the _contexts you did not enumerate_. The harness enumerates contexts (interleavings, clock regions, data assignments) so the happy path cannot lie.

## Implementation Roadmap

### Phase 0 — Pin the core IR semantics

> **Scope, ruled 2026-09-07 (R-V1).** Phase 0 gates **Phase 2 and after**, not Phase 1. Every item
> below is about obligations, clocks and defeasible priority; none of them is asked by the pure
> decision fragment Phase 1 targets, whose reference semantics already exists and is executable —
> the jl4 evaluator, already the oracle of record for the Catala backend's expected values, the DMN
> engine harnesses and the Blawx s(CASP) comparison (portfolio invariant I2).
>
> **This re-scoping is a deferral, not a cancellation, and it is the one most likely to evaporate.**
> Meng's note on R-V1: _"What I'm worried about is that we will do Phase 1 now and never get around
> to Phase 0. We have to stay true to the vision and not forget it."_ The register in
> §"Deferred obligations" carries it with a trigger; that register is the answer to this worry, and
> deleting an entry from it without discharging the work is the failure mode being guarded against.

- [ ] Define the IR (deontic transitions, clocks, parties, data, assertion language)
- [ ] Pin a reference semantics (candidate: rewriting logic in **Maude**, which can both _host_ the semantics and serve as a backend)
- [ ] Decide the defeasibility strategy (discharge-in-IR vs ASP-stratified) and specify the in-force determination
- [ ] Specify the assertion language surface syntax and its mapping to LTL/CTL/TCTL

### Phase 1 — Z3 / SMT (build first)

- [ ] Lower arithmetic/data fragments (fee tables, payout formulas) to SMT
- [ ] Well-definedness / totality / ambiguity checks (the insurance-leak class)
- [ ] Wire models → counterexamples and UNSAT cores → explanations via the [deontic trace API](../done/DEONTIC-TRACE-API-SPEC.md)
- [ ] Stand up the **cross-validation harness** here, even with one backend

### Phase 2 — Bounded conflict finder (Alloy 6)

- [ ] Lower the relational skeleton + deontic markings
- [ ] Counterexamples to deontic conflict (the double-bind) at small scope
- [ ] Bounded LTL for short temporal counterexamples

### Phase 3 — Timed backends (UPPAAL / TAPAAL)

- [ ] Lower `WITHIN`/`BEFORE`/`UNTIL` to clocks + invariants/guards
- [ ] Reproduce the regulatory race condition as a regression fixture
- [ ] TAPAAL variant for token/resource-flow concurrency

### Phase 4 — Unbounded temporal (TLA+ / Apalache, nuXmv)

- [ ] Lower multi-party protocols; safety + liveness under fairness
- [ ] CTL/LTL assurance for rules-as-code; IC3 / k-induction for infinite-state
- [ ] (Continuity with BOUNDED-DEONTICS Phase 2: SPIN/Promela, Maude)

### Cross-cutting

- [ ] Counterexample → IDE visualization (reuse the trace visualizer)
- [ ] Per-query backend selection heuristic (timed? arithmetic? liveness? → tool)

For the explicit-LTS route, REGULATIVE-LOWERING-SPEC R-L7 orders the emitters TLA+ with NuSMV, then PNML as a picture; Z3 and Alloy are untouched by it.

## Phase 1 rulings — R-V1 to R-V10

**ANSWERED 2026-09-07 by Meng**, off a bench card of ten rulings. Each entry states the ruling, the
measurement that drove it, and — where the answer diverged from the recommendation put to him — what
changed and why. Everything here is scoped to Phase 1 (the pure decision fragment, Z3/SMT); nothing
in it rules anything about the deontic, timed or defeasible layers.

Two facts frame the whole set, both measured against `origin/unstable` on 2026-09-07:

- **Rung 1 already shipped.** `l4 verify` compiles each `BOOLEAN` decision to a canonical
  hash-consed ROBDD and reads unsatisfiability off the constant node
  (`jl4/app/L4/Cli/Verify.hs`, via `L4.Decision.BooleanDecisionQuery`). Its own
  `propositionalBound` statement (`Verify.hs:93-152`) names precisely what Phase 1 must add:
  _"`amount > 5000000` and `amount > 1000000` are two unrelated atoms, so no numeric, interval,
  string or date contradiction is visible"_, and _"a call to another DECIDE is a leaf, not an
  inlined body … in a corpus written as many small named limbs — which is the house style — that is
  most of the corpus."_ Phase 1 is the answer to a limitation the tree already prints to its users.
- **There is no SMT anything in the tree.** No `.cabal` file mentions z3, sbv, simple-smt, cvc5 or
  yices. The only Z3 that runs today runs inside `catala proof`, out of process, via
  `etc/validate-catala.mjs` — and that route is provably incapable of the job: its VC kinds are
  exactly `NoEmptyError | NoOverlappingExceptions` and scope assertions enter as _hypotheses_
  (`conditions.ml:278`, `conditions.mli:36` @ `d37aca74`), the opposite polarity, so user invariants
  cannot be proven on it. That is seam S3's route 2 ceiling, and it is why route 1 exists.

### R-V1 — Phase 0 gates Phase 2, not Phase 1. ANSWERED 2026-09-07, see Phase 0 above.

Build Phase 1 on the pure decision fragment now. **What drove it:** Phase 1's own named drivers in
this document — fee tables, payout formulas, the insurance leak, totality checks — are all inside
that fragment, where the defeasibility crux that motivates Phase 0 has nothing to bite on. The
fragment's reference semantics already exists and is executable.

**Carried worry, recorded verbatim because it is the point:** _"Sounds like doing Calvanese on the
decision logic part. What I'm worried about is that we will do Phase 1 now and never get around to
Phase 0. We have to stay true to the vision and not forget it."_ See §"Deferred obligations" D1.

### R-V2 — v1 proves user properties **and** generated well-definedness obligations, with the call graph unfolded. ANSWERED 2026-09-07.

Division-by-zero, non-total matches and mutually-satisfiable conditions that should be disjoint each
become an obligation with no user input; named decisions lower to solver definitions so the solver
unfolds them. **What drove it:** the insurance leak was found by looking, not by someone writing the
property "this payout formula is unambiguous" — a prover that only answers what it is asked is worth
the questions people think to ask. Unfolding answers the second of `propositionalBound`'s
limitations, the one it says covers most of the corpus.

**Consequence to hold:** unfolding needs a recursion guard. `L4.Catala.Lower`'s `recursionErrors`
already rejects every cycle in the reachable call graph, naming the cycle path — reuse it rather
than writing a second one.

### R-V3 — No new directive. `l4 prove` discharges the `#ASSERT`s that already cannot be decided. ANSWERED 2026-09-07. **Diverges from the recommendation.**

**SUPERSEDED IN PART 2026-10-30** by UNKNOWN-EVALUATION-SPEC U1b (ruled 2026-10-01), by Meng's firing of PECKINGORDER on 2026-10-30.
An undetermined `#ASSERT` exits 1 (`specs/todo/UNKNOWN-EVALUATION-SPEC.md:607`), as implemented at `jl4/app/L4/Cli/Run.hs:164-168`.
The `deferred` outcome below, and its `l4 run` exit-code change, are withdrawn.
R-V3's selection of obligations stands: `l4 prove` discharges the `#ASSERT`s the evaluator cannot decide, and there is no new directive.
The CI coverage check below ("The safety net is CI, not the exit code") was justified by the `deferred` outcome; with that withdrawn its premise no longer holds, and whether it is still wanted is not ruled.
The reword of the non-ground diagnostic is not withdrawn by this, and is not built.
The rest of this section is the 2026-09-07 record, unedited.

An `#ASSERT` whose free variables are section binders is already a universally quantified statement
that the evaluator cannot decide, and the tree already treats it as undecidable-on-purpose. `l4
prove` decides it. **Plus** the half of the recommendation Meng kept: the non-ground `#ASSERT`
diagnostic is reworded to point at `l4 prove` instead of stopping at "assertion could not be
evaluated".

**What drove the divergence.** The recommendation was a new `#PROVE` directive, on explicitness
grounds — a ground test and a theorem are different objects and a reader should see which is which.
Meng's answer: _"why not B, and reword the non-ground ASSERT diagnostic to point at `l4 prove`"_ —
i.e. buy the explicitness with the diagnostic rather than with a keyword. The cost side is
measured and large: a sixth directive is **15 compiler-enforced sites** (lexer keyword map, AST,
parser, typechecker, evaluator, directive filter, layout printer, annotation resolver, NLG
linearizer, DMN call-graph roots, the AND/OR-depth lint, the Relational and Catala lowerings, three
code-lens label tables) plus goldens, plus two that fail **silently**: the TypeScript highlight
token list, and `jl4-service`'s second text-based directive filter, which already disagrees with the
Haskell one about `#TRACE`. B costs none of that.

**The mechanism this rests on, verified 2026-09-07.** A section `GIVEN` is desugared into a 0-ary
`ASSUME` at the head of the section (`L4.Desugar.desugarSectionGivens`) and then discharged into an
ordinary parameter of every definition that reads it (`L4.Discharge`) — but, in that module's own
words, _"'Assumed term' survives only as 'unsupplied at the root', because the root's own reference
to the binder is still the module-level `ASSUME` the desugaring left there."_ A directive is at the
root. So a directive over a section binder is still stuck, which is exactly the handle B needs.

**Load-bearing consequence — one pinned CLI behaviour changes, and only one.** `l4 run` today
**exits non-zero** on a stuck `#ASSERT`: `evalDirectiveFailsRun` maps `Assertion (Errored _)` to
`True` (`jl4/app/L4/Cli/Run.hs:141-162`), a stuck assert reports `Errored (Stuck _)`, and
`jl4/tests-cli/Main.hs` pins it — _"fails the run when an #ASSERT is stuck on a bare assumed
BOOLEAN"_. Under B, a file carrying proof obligations would fail `l4 run`, which would push authors
into keeping obligations in separate files from tests. So B adds a fourth assertion outcome,
**deferred**, distinct from `Holds`/`Fails`/`Errored`.

**Deferred is narrow on purpose. The rule is not "stuck asserts now pass."** Before this ruling, an
`#ASSERT` over an unsupplied binder had no valid reading, so exit 1 was right — it meant the file
was broken. B gives that one shape a valid reading, and nothing else. Therefore:

> An `#ASSERT` is **deferred** if and only if its free variables are unsupplied section binders.
> Every other way of being stuck stays `Errored` and keeps exit 1.

A typo that leaves an assert stuck on something that is not a binder still fails the run, exactly as
today. And a deferred obligation is not thereby excused: it is reported by count on the run, and
`l4 prove` is what discharges it — a mistaken obligation comes back as `refuted` **with a witness**,
which is strictly better news than the exit 1 it used to get. The existing `expectFail` test changes
to expect the deferred outcome; that change is part of the ruling.

**Define deferral syntactically, not by observing a stuck evaluation.** The handle must be _"this
assert's free variables include unsupplied section binders"_ — a property of the module — and **not**
_"evaluation produced `ValAssumed`"_. The two coincide today only because
`L4.Desugar.desugarSectionGivens` leaves a module-level `ASSUME` that `L4.Discharge` does not remove
at the root. That is an implementation detail of a **deprecated** construct (props R0, 2026-09-04),
and a later cleanup of the discharge would silently change which asserts are deferred if the handle
were the evaluation artifact. Reading the binder instead makes B survive `ASSUME`'s retirement.

**What B does not touch.** `REFUSE` is unaffected: `l4 run` already exits 0 on
`Assertion (Refused _)`, deliberately (_"a REFUSAL is not a crash … the two must not be conflated,
which is the whole point of REFUSE"_), and R-V4 keeps a refusal as its own outcome class rather than
a counterexample. `ASSUME` is not entrenched — B rests on the section binder, its supported
successor. The prover itself is purely additive: a new subcommand reading existing syntax, removing
nothing.

**Measured blast radius, and the file that proves the rule discriminates.**
`jl4/examples/ok/assert-raises.l4` already contains both kinds of stuck assert, side by side, and
its golden pins all of them:

| line       | assert                           | why it is stuck                     | under B                           |
| ---------- | -------------------------------- | ----------------------------------- | --------------------------------- |
| 7, 8       | `(1 DIVIDED BY 0) EQUALS 1`      | genuine runtime error, no free vars | **`Errored`, exit 1 — unchanged** |
| 11, 12     | `x EQUALS 1`                     | `x` is the section's `GIVEN` binder | **deferred**                      |
| 21, 22     | `b`                              | `b` is the section's `GIVEN` binder | **deferred**                      |
| 15, 25, 26 | short-circuit and ground asserts | not stuck                           | unchanged                         |

That is the syntactic rule doing exactly the work asked of it: division by zero has no free
variables and stays an error; `x EQUALS 1` has a free variable that is an unsupplied binder and
becomes an obligation. All four deferred asserts are also **refutable** — `x = 2`, `x = 1`,
`b = FALSE`, `b = TRUE` — so `l4 prove` replaces four "could not be evaluated" reports with four
witnesses. Strictly more information than the tree gives today.

The whole measured cost of the change, over `origin/unstable` on 2026-09-07: **one golden**
(`jl4/examples/ok/tests/assert-raises.golden`, where 4 of 9 entries change and the two
division-by-zero entries must **not**), **one CLI test** (`expectFail` on `assert-assumed.l4`
becomes the deferred outcome), and **no corpus file at all** — `assert-raises.golden` is the only
golden in the tree containing the string "assertion could not be evaluated". Re-blessing that
golden without reading it would hide the one thing worth checking, which is that lines 7 and 8 did
not move.

**The safety net is CI, not the exit code.** Since a deferred obligation no longer fails `l4 run`,
something must ensure it is actually discharged rather than accumulating unseen. That is the same
"silently missing" problem `etc/check-corpus-goldens.mjs` was written for, and it takes the same
shape: a check that every corpus file reporting deferred obligations is covered by an `l4 prove`
run. It ships with the prover's first PR, not after it.

**Smallest first test, free.** `jl4/tests-cli/fixtures/assert-assumed.l4` is a section
`GIVEN b IS A BOOLEAN` with `#ASSERT b` and `#ASSERT NOT b`. Under B both become obligations, and
both are **refutable**: `l4 prove` should answer `refuted` with witness `b = FALSE` and `b = TRUE`
respectively. The fixture that documents undecidability becomes the smallest demonstration of
refutation, with no new corpus.

### R-V4 — Consume `analyzeSafety`; each clause becomes a side condition or a named refusal. ANSWERED 2026-09-07.

**What drove it:** the enumeration already exists and is better than one written fresh.
`L4.Dmn.Analysis.analyzeSafety` is exported, clause-coded L1–L12 plus
`PURE`/`REFUSE`/`TOTAL`/`TERMINATES`, and was written for this exact reason (DMN's `null` swallows
partiality into a silent wrong answer). Its best idea is **strictness-position refinement** —
division only counts in strict position, because `IF d EQUALS 0 THEN 0 ELSE n / d` is safe when the
guard and the operation travel together — and `TOTAL` is a **greatest** fixed point over the call
graph's condensation, with the note that a least solution would wrongly reject `sum`/`map`/`filter`.

**Two hazards the ruling inherits, stated so they are not rediscovered.** (1) The exhaustiveness
oracle is **fail-open in three ways and unexported**: it gives up past 128 uncovered cases, reports
no missing arms past 64 suggestions, and suppresses itself on literal or expression patterns.
**Silence is not a totality proof** — read totality through `considerIssues`, which is already
three-valued, never through the absence of a warning. (2) `analyzeSafety`'s own known gap is that
cross-module callees are invisible; that becomes the prover's gap too and belongs in the coverage
line (R-V8).

### R-V5 — Two-oracle discipline, in both directions. ANSWERED 2026-09-07.

On `sat`, replay the model through the jl4 evaluator and report a counterexample only if the
evaluator agrees the property fails there; otherwise report an **encoding defect**, loudly. On
`unsat`, sample ground points and check the encoding against the evaluator pointwise.

**What drove it:** this document asks for the cross-validation harness to be stood up in Phase 1
_"even with one backend"_, and with one backend the second oracle is the evaluator — which is
already the oracle for the Catala backend's expected values, the DMN engine harnesses and the Blawx
comparison. The `sat` half makes counterexamples self-checking for free; the `unsat` half is what
catches a systematically over-constrained encoding, which otherwise proves everything and is never
caught. This also answers this document's own open question on witness translation, for Phase 1: a
model is a concrete input, so the lift back to L4 is an evaluator run, not a translation.

### R-V6 — Emit SMT-LIB2 text; shell to a `z3` subprocess; no Haskell solver dependency. ANSWERED 2026-09-07.

Discovery follows the established ladder: explicit `Z3_EXE` first (a configured path that does not
exist is a hard failure), then `z3 --version` on `PATH`. The CLI is a **requested artifact**, so a
missing solver fails with a named reason, as `l4 trace --format png` does for Graphviz; the CI check
is **optional evidence**, so it prints one `skipped:` line naming what would have been measured and
exits 0, as `etc/validate-catala.mjs` does. Goldens over the emitted SMT-LIB2 run with no solver
installed at all. Keep the emitted text portable — no z3-specific tactics — so cvc5 is a free second
opinion on any `unsat`.

**Prior art answered.** `specs/done/BOOLEAN-MINIMIZATION-SPEC.md` considered and rejected `sbv`:
_"requires external solver (Z3, CVC5), heavier dependency, overkill for pure boolean."_ That
rejection was right for its question — pure boolean minimisation, where BDDs suffice — and does not
reach this one, whose whole point is theory reasoning that BDDs cannot do. Recorded rather than
quietly contradicted.

**Ruled with an exit, per Meng's note:** _"let's record that we go with Plan A first, in future we
want to support Plan B eventually; but if anything goes wrong with Plan A we can pivot to Plan B
quickly. the difference between harness vs emitter should not get in our way."_ So the SMT-LIB2
emitter sits behind an interface narrow enough that an `sbv` implementation is a drop-in — the
pivot is a swap of one module, not a rewrite — and the emitter must not leak subprocess assumptions
into the lowering. See §"Deferred obligations" D3.

**Input widened 2026-10-01 (D1, HOMEBREW; `specs/todo/UNKNOWN-EVALUATION-SPEC.md` §9 D1, §4.2, §4.7.3).**
The lowering's input now includes the evaluator's residual term language (#526 §4.2): the Boolean residual a lifted evaluation leaves at its root, each atom's term, and the guards of its error and give-up leaves as named side conditions.
One lowering from that language to SMT-LIB2 serves both `l4 prove` and the query planner's arithmetic atoms, and the term language is kept close to SMT-LIB2 so that swapping z3 for cvc5 stays a change to this emitter.
Nothing else in this ruling changes.

**A second solver, 2026-11-25 (smucclaw/l4-ide#1098; decided by Claude 2026-11-25, pending Meng's review).**
`l4 prove` gives cvc5 the same script where z3 gives no answer (a timeout, a failure to start, or z3's own `unknown`), when cvc5 is installed: `CVC5_EXE` first, where a set path that does not exist is a hard failure as `Z3_EXE`'s is, even in a run z3 answers completely, then `cvc5` on `PATH`.
A z3 that starts and then prints nothing it can read, a crash among them, is an encoding defect as it was before, and cvc5 is not asked.
The two are asked one after the other, each with the whole `--timeout`, not raced: the two solvers give different models for the same script (on `hash-name.l4`'s, cvc5 gives `x = -1` and z3 `x = 0`), so a race would make the printed counterexample depend on which finished first.
cvc5's answers pass through R-V5's two checks, as z3's do.
For that, cvc5 is run with `--dag-thresh=0`, which makes it print each model value in full: by default it abbreviates a part that occurs twice with `let`, which the model reader does not read, so a counterexample whose two fields held equal records was `unknown` (found by review, 2026-11-25).
Output from cvc5 that cannot be read is no answer, not an encoding defect, so unreadable output from it never turns an `unknown` into a defect; a cvc5 answer the evaluator disagrees with is still one, and z3's output is read as strictly as before.
Strictness goes by the order asked, not by the solver: under `--solver`, whichever solver is asked first is read strictly, and only the one asked second leniently.
That output from cvc5 that cannot be read counts as no answer is ruled by Meng 2026-11-25, as built; his note: "Haha, this is Just False vs Nothing all over again, isn't it? Yes, call it "no answer."" (source: session GM's chat, 2026-11-25T09:15:22Z); the other choices in this note remain decided by Claude, pending his review.
Without cvc5, a run is z3's alone and its report is unchanged, except for one line counting the obligations z3 gave no answer to, printed only when there are any.
`--solver` chooses the solvers and their order, and a solver it names is required.
What drove it: the issue's claim about a rounded product, where z3 4.16.0 gives no answer in 30 s and cvc5 1.4.2 proves the same emitted script in 0.02 to 0.19 s (measured 2026-11-25); and, as the issue reports and not re-measured here, 10 of 5,146 scripts from a public L4 corpus where z3 gives no answer in 150 s and cvc5 says `unsat` in under 0.5 s, and 12 where cvc5 gives up and z3 answers. With z3 asked first and cvc5 after it, an obligation either solver answers within `--timeout` is answered, whichever of the two it is, except where z3's own answer settles the row: a z3 model with a value that is not a rational stays `unknown`, and z3 output that cannot be read stays an encoding defect, and cvc5 is asked about neither.
This uses the ruling's "free second opinion" as a second chance: cvc5 is not asked to confirm z3's `unsat`.
`l4 coverage` and `l4 export catala` still ask z3 alone.

**A tester's constructor written bare, 2026-12-03 (decided by Claude 2026-12-03, pending Meng's review).**
cvc5 1.1.2 refuses a quoted symbol as the index of a constructor tester, `((_ is |l4C_red|) x)`, though SMT-LIB 2.6 §3.3 allows one; z3 4.8.12 reads both spellings (measured 2026-12-03).
So a constructor's symbol is always a simple symbol inside its bars, and the tester writes it without them (`constructorTester` and `bareIfSimple` in `jl4-core/src/L4/Prove/Smt.hs`), which SMT-LIB makes the same symbol.
A constructor's name is spelled by `simpleName`, an injective escape into simple-symbol characters (`pale blue` is `l4C_pale_u20_blue`), and a second constructor of one spelling, the same choice name in two types, is numbered `_2` instead of `#2` (`constructorSymbolFor` in `Lower.hs`).
Declarations keep their bars; the other symbols are spelled as before.

### R-V7 — Encode rounding, modulo and dates exactly; reject transcendentals by name. ANSWERED 2026-09-07.

`BOOLEAN` → `Bool`; `NUMBER` → `Real`, which is **faithful** rather than approximate because L4
numbers are exact rationals (`ValNumber !Rational`) and SMT reals are the rationals; enums and
records → SMT datatypes; optionals → an option datatype; `STRING` → an uninterpreted sort with
equality only; a bodiless `DECLARE T` → an uninterpreted sort, which is what it already is.

**The three places a natural encoding lies, all measured:**

| operation       | L4's semantics                                             | the trap                                                              |
| --------------- | ---------------------------------------------------------- | --------------------------------------------------------------------- |
| `ROUND`         | Haskell `round` — **banker's rounding**, half to even      | not half-up, and not SMT-LIB `to_int`, which is floor                 |
| `MODULO`        | Haskell `mod` — **floor-modulo**, sign follows the divisor | SMT-LIB `mod` is Euclidean, always non-negative — a third convention  |
| `LN`/`SQRT`/`^` | round-trip through `Double` in the evaluator               | not faithfully encodable in any decidable arithmetic → refuse by name |

A payout rule that rounds is the exact shape of the insurance case study, so `B` (refuse everything
subtle) would have excluded the class this was built for.

**Dates: `DATE` → `Int` day serial, exact — but only up to the calendar constructors.** There is no
date arithmetic _operator_ at all; dates convert through integer day serials
(`DATE_SERIAL`/`DATE_FROM_SERIAL`; the serial of `0000-01-01` is -1 and of `0001-01-01` is 365, `dayNumberFromDay` in `EvaluateLazy/Machine.hs`). Comparisons, serial round-trips and day
offsets are therefore exact and linear.

The calendar constructors are **not** in the v1 fragment, and this ruling agrees with
`DATE-LIBRARY-SPEC.md` **R-D14** rather than weakening it. Measured in
`jl4-core/libraries/daydate.l4`: `Date` is defined through
`` `Months since year start to days` ``, which is **recursive** by its own comment ("Recursively add
all days of months that year"), and `` `is leap year` `` goes through `FLOOR (y DIVIDED BY 4)`. So
month and year arithmetic is caught by R-V2's recursion guard and refused by name, landing in
R-V8's `unknown (out of fragment)` — which is exactly the granularity boundary R-D14 draws, reached
from the other side. DateSAT remains the adoption candidate for going past it.

**Two corrections to the August assessment, recorded because they were wrong in my own notes.**
(1) "L4 native dates lack month arithmetic, so the Monat ambiguity is inexpressible by construction"
was **false**: the arithmetic exists as library code, and the ambiguity is expressible. (2) What is
true, and more useful, is that the library already distinguishes two of Monat's three rounding modes
**by name** — `Date` rolls forward on an impossible day, `YMD` `REFUSE`s it, which is the abort
default ESOP 2024 argues for. The semantics were settled before the question was asked; only the
solver coverage is bounded.

**Amendment 2026-12-17 to "Dates" above (decided by Claude 2026-12-16, pending Meng's review; built on the branch `feat/prove-dates`, dated 2026-12-17).**
The paragraphs above are kept as they were written.
This supersedes their first two paragraphs, as far as set out here, and corrects two statements in them.
The claim that calendar arithmetic is "recursive, non-linear" and out of reach was half stale on 2026-12-16: `` `add months` `` (`jl4-core/libraries/daydate.l4:472`) is not recursive.
It uses `DATE_DAY`, `DATE_MONTH`, `DATE_YEAR`, `DATE_FROM_DMY`, `FLOOR`, `MODULO`, the two-argument `` `Days in month` `` (`daydate.l4:380`) and `` `is leap year` `` (`daydate.l4:629`), all of which are in the fragment.
What stays out is `Date` and `YMD`, which go through a day number.

What is in the fragment now:

1. **The sort.** A `DATE` is one SMT datatype of a day, a month and a year, not an `Int` day serial.
   A date inside a record, or returned by a rule, is one term.
2. **No bound on the year.** The evaluator accepts every whole number as a year: `DATE_FROM_DMY 1 1 -5000`, `1 1 0` and `31 12 100000` all evaluate (measured 2026-12-17).
   A bound would turn an assertion that is false only at a year before 1 into a proof, so the encoding bounds none.
3. **Every date the solver chooses is a real one**: an input, or a field of one at any depth, or of either option of a choice (guarded by its constructor's tester): a month from 1 to 12, a day that month has in that year, and the Gregorian leap rule written with SMT-LIB's `mod`, as a `MODULO` by a literal or a name for one is (see the amendment of 2026-12-18 below).
   A date inside a type that contains itself is refused by name.
4. **`DATE_FROM_DMY` is defined only where its three arguments are whole numbers that make a date** (`Machine.hs`, `TernaryDateFromDMY`: `expectWhole`, then `fromGregorianValid`, no clamping).
   A point where it raises is a counterexample, as for division.
   `DATE_DAY`, `DATE_MONTH` and `DATE_YEAR` are the field reads.
   The evaluator stops on a fraction as a type error, not a user error, which the replay counts as raising.
5. **The order of dates is the order by year, month and day**, which is the evaluator's chronological order.
   The comparison of two dates is not a built-in: `__LEQ__` and the other three have overloads at `NUMBER`, `STRING` and `BOOLEAN` only (`TypeCheck/Environment.hs`, `variants`), and the DATE overloads are `daydate.l4:791-813`, each `Day a AT MOST Day b` with `Day` the day number.
   Where both operands of a comparison or an `EQUALS` are exactly the day number of a date (`DATE_SERIAL x`, or a call of a rule whose body is exactly `DATE_SERIAL` of its one parameter), the comparison is lowered as the comparison of the dates.
   The soundness rests on `DATE_SERIAL` being strictly increasing in (year, month, day) order on valid dates, as the number of days since a fixed date is (`dayNumberFromDay`, `L4.Instant`): one day later is one more, so the order of day numbers is the order of the dates, and equal day numbers mean equal triples.
   Only the comparisons `<`, `<=`, `>`, `>=` and `EQUALS` (with `NOT` for "is not", since L4 has no operator for it) are recognised, and only where both operands are the day number of a date; a rule that has the shape of a comparison with another operator in it (a `PLUS` of a day number, a `MINUS` of two) is refused by name.
   This is decided by Claude 2026-12-17, pending Meng's review; the brief took the comparison to be a built-in.
6. **Refused by name**, each with its own reason: a day number read any other way (`DATE_SERIAL`, so also a difference of two dates or a date some days after another, which `daydate.l4:831-867` gives with `PLUS` and `MINUS` once it is imported), `DATE_FROM_SERIAL`, `DATEVALUE`, `TODAY`, `RULES EFFECTIVE DATE`, `DATETIME_DATE`, `DATETIME_FROM_DTZ`, `EVER BETWEEN`, `ALWAYS BETWEEN`, `WHEN LAST`, `WHEN NEXT`, `VALUE AT`, the four `EVAL ... AT` forms and `PERIOD_COUNTED_BY`; and the sorts `TIME` and `DATETIME`.
   `Date` and `YMD` stay refused, and are refused at `DATE_FROM_SERIAL`, the head of `Date`, before the recursion guard is reached (measured 2026-12-17), so the reason a run prints names that, not the recursion.
7. **`l4 coverage` and the Catala witness gate still refuse `DATE`**, so what they report does not move; only `l4 prove` lowers it.
   Superseded for `l4 coverage` by the amendment of 2026-12-19 (`l4 coverage` reads dates), below; the Catala witness gate still refuses `DATE`.
   Its refusal of the two day-number built-ins is superseded for `l4 coverage` by the amendment "`l4 coverage` reads day numbers", below; the gate still refuses them.
8. **A fixed statement.** The serial epoch is not `0001-01-01`: `DATE_SERIAL (DATE_FROM_DMY 1 1 1)` is 365, `1 1 1970` is 719527, and `1 1 0` is -1 (measured 2026-12-17; `dayNumberFromDay` is the days since 1 January of the year 0, less one).
   "There is no date arithmetic operator at all" holds only until `daydate.l4` is imported.

Measurement, z3 4.16.0, 2026-12-17, over the 28 obligation scripts that `--emit-smt` wrote for `dates-calendar`, `dates-cfr`, `dates-records`, `dates-s2` and `dates-s120.l4` in `jl4/tests-cli/fixtures/prove/` as they then stood (assertions and fixtures were added after), on a machine at a load of 65 to 96, so the CPU seconds of z3 are quoted and not the wall time.
The brief expected the proofs about `add months` to settle in under a second, from hand-written queries (Real fields, `to_int` for `FLOOR` and `MODULO`, no year bound).
On the script the lowering writes for `add months` that did not hold when the three fields of a date were Real, with a whole-number claim for each.
"Adding 18 months keeps the order of two dates" (`dates-s120.l4:36`) took 8.4 s of CPU, 15 to 19 s of wall time, over the default timeout of 10 s.
"Adding any number of months never raises the day" (`dates-add-months-input.l4:13`) gave no answer in 60 s.
With the three fields SMT `Int`, and nothing else changed, the first takes 1.5 s of CPU and the second 0.03 s.
All 28 keep their verdict, and two answers of `dates-s120.l4` get slower (the refutation on line 27 from 0.16 s to 1.3 s, the proof on line 33 from 1.2 s to 1.7 s).
So the fields are `Int`.
A solver that gives no answer in `--timeout` seconds leaves an assertion `unknown (timeout after Ns)`, and never proved; the tests pin that with a solver that hangs, since z3 no longer gives no answer on the fixture that used to.
With the three fields Real, writing the leap rule with SMT-LIB's own `mod` while a rule's own `MODULO` was written as `to_int` of a quotient made z3 4.16.0 give no answer in 30 s on "29 February falls only in a year that 4 divides" (`dates-calendar.l4:22`); written as the rule's `MODULO` was, it took 0.05 s.
Since 2026-12-18 both are written with `mod`, where the rule's divisor is a literal or a name for one (below).

**Amendment 2026-12-18 to the measurement above (decided by Claude 2026-12-18, pending Meng's review): z3 4.8.12.**
CI installs z3 from apt, which on Ubuntu 24.04 is 4.8.12, and the measurement above was taken on 4.16.0 only.
(Corrected 2026-12-22: CI installs z3 4.15.4, `etc/z3.pin`, and not the Ubuntu package; the measurements of this amendment on z3 4.8.12 are measurements of that version.)
On the scripts as they then stood, z3 4.8.12 gave no answer in 60 s on `dates-calendar.l4:22` and `:25`, `dates-s120.l4:27`, `:36` and `:39`, and `dates-add-months-input.l4:13`, and took 10.7 s, over the default 10 s, on `dates-records.l4:42` (the arm64 build of Ubuntu's package, run inside an Ubuntu 24.04 container; CI's z3 is amd64).
The lowering now writes a script that reaches a date so that it mixes the arithmetics of Int and Real less:

1. What the script says of dates it says of the Int fields: a date the solver chooses is a real one by the leap rule and month lengths written in Ints (`|l4.validI|`), and two dates are ordered by comparing the fields themselves, not through the casts to Real.
2. A `FLOOR` of a quotient by a whole number and a `MODULO` by one are written with SMT-LIB's `div` and `mod`, by two identities that hold of every real `a` and every whole `k` at least 1: `floor (a / k) = (floor a) div k`, and `a mod k = (a - floor a) + ((floor a) mod k)`. The number must be a literal or a name for one (`` `Months in a year` ``). A script that reaches no date is written as it was.

Both changes are needed, as far as prototypes of each showed, made by rewriting the emitted scripts: with (1) alone six obligation scripts had no answer in 30 s on 4.8.12, and with (2) alone, in a simpler form that is right for whole numbers only and tried on nine of the harder scripts, `dates-s120.l4:36` had none.
Not reached by the rewrite, and unmeasured on 4.8.12: `CEILING` and `ROUND` of a quotient, and a `FLOOR` of a quotient or a `MODULO` whose divisor is not a literal or a name for one (a parameter, a `WHERE` local, an expression such as `2 PLUS 2`, or a chain of more than seven names).
In a script that reaches a date those still go through `to_int` of the quotient (of its negation for `CEILING`, of it plus a half for `ROUND`).
z3 4.16.0 and 4.13.0 answered three tests of divisibility by 4 written so, beside the `mod` of the date declarations, at once: the divisor as `2 PLUS 2`, as a `WHERE` local and as a parameter (measured 2026-12-18).
The encoding is sound as before.
The identities change neither the value of a term nor where it raises, since `to_int` is floor and, for a divisor above zero, SMT-LIB's `div` and `mod` are floor-division and floor-modulo, and the definedness terms are unchanged.
The declarations of a date say the same as before: the same conditions for a real date and the same order by year, month and day, on the same fields.
Because whether a script reaches a date is known only at its end, such an obligation is lowered twice, the second time writing those two forms throughout.
Measured 2026-12-18 on 79 scripts that `--emit-smt` writes for the date fixtures (54 obligations and 25 premises), CPU seconds of z3: 4.8.12 at most 0.13 s, 4.13.0 (an x86_64 build under Rosetta) about 0.5 s at most, 4.16.0 about 2.2 s at most (the refutation on `dates-s120.l4:27`, 0.74 s before), and the three give the same verdict on each; the 66 scripts of the fixtures there were before keep their verdicts on 4.13.0 and 4.16.0, old against new.

An evaluator defect found, and fixed in this change: `DATE_FROM_DMY` took its day and month through `fromInteger` to an `Int`, which wraps modulo 2^64, so `DATE_FROM_DMY 1 18446744073709551617 2020` evaluated, to 1 January 2020 (measured 2026-12-17; the year is an `Integer` and does not wrap).
The lowering says such a call raises, as it does for every month above 12, so a counterexample at one was an `ENCODING DEFECT` or a refutation with a wrong note.
The evaluator now checks the day and the month as the Integers they are before it converts them, so the call raises like 30 February, and the lowering and the evaluator agree there.
It could not have turned into a wrong `proved`: the encoding was the stricter of the two.

**Ruling recorded 2026-12-18, on a proposal about a date window.**
Ruled by Meng, 2026-12-17 13:34Z, on a proposal that the override of a date window be a command-line flag (for example `--horizon-years 200`), which shows in the command and in the printed result:
"Ok record a ruling in favour of that override flag as long as [the session that built date support] doesn't raise an objection."
That session raised none (recorded 2026-12-17 in the session that built date support; Meng's ruling was conditional on this), so the ruling stands.
Nothing bounds the dates `l4 prove` searches today, and no such flag exists.
Decided by Claude 2026-12-18, pending Meng's review: if a bound is ever added, every result obtained under it prints the window, whether or not the flag was given.

**Amendment 2026-12-18 to "Dates" (decided by Claude 2026-12-18, pending Meng's review): day numbers.**
Item 6 of the amendment of 2026-12-17 refused `DATE_SERIAL`, `DATE_FROM_SERIAL`, `Date`, `YMD`, a difference of two dates and a date some days after another.
Those are read now, in any year, with no window and no flag.
The last clause of its item 5 ("a rule that has the shape of a comparison with another operator in it (a `PLUS` of a day number, a `MINUS` of two) is refused by name") is superseded as well: such a rule is read, as a number.
What stays refused by name is the clock, `TODAY`, `RULES EFFECTIVE DATE`, `DATEVALUE`, `DATETIME_DATE`, `DATETIME_FROM_DTZ`, the ledger's time-period questions, the four `EVAL ... AT` forms, `PERIOD_COUNTED_BY`, the sorts `TIME` and `DATETIME`, a date inside a type that contains itself, and `` `Months since year start to days` `` called on its own (recursion); a `Date` that is not the library's is read as written, which is a refusal as recursion where it still reaches that rule (item 6).
`l4 coverage` and the Catala witness gate still refuse `DATE`, and both day-number built-ins with it (`lsNoDates`; for `l4 coverage` this is superseded by the amendment of 2026-12-19, "`l4 coverage` reads dates", below, which splits that flag in two, so that it reads a `DATE` and refuses the two built-ins, and then by the amendment "`l4 coverage` reads day numbers", below, under which it reads the built-ins as well): `l4 coverage` is run on each built-in alone (`dates-coverage-from-serial.l4`, `dates-coverage-serial.l4`), and the gate, which shares the lowering (`lowerAtoms`), is run on a `DATE` and on each built-in (`dates-catala-gate.l4`, `dates-catala-gate-serial.l4`); the export of the second then fails, since the Catala lowering has no counterpart for a day number.

1. **The design is a hybrid.**
   A date stays the triple of three `Int`s, and a day number is introduced only where a rule does day arithmetic.
   Two dates are compared field by field, with no day number, where both operands of a comparison are the day numbers of dates (`dayNumberOperands`, as before).
2. **Two uninterpreted functions.**
   `serialI` takes a date to its day number (an `Int`) and `civil` takes an `Int` to a date.
   `DATE_SERIAL d` is `to_real (serialI d)` and `DATE_FROM_SERIAL s` is `civil (to_int s)`, so a fractional number is floored, as the evaluator's is (`serialToUTCTime`).
   `DATE_FROM_SERIAL` never raises: any whole number is the day number of a date.
3. **What the script states about them (`dayNumberDeclarations`).**
   At each date whose day number is read: it is Hinnant's `days_from_civil` of the date's three fields plus 719527 (written with a table of the days before each month), and, if the date is a real one, `civil (serialI x) = x`.
   At each day number a date is made from: the date is a real one, its day number is that number, and the first equation holds of it.
   Beside each comparison of two dates, in a script that reads a day number anywhere: for two real dates, the order by year, month and day is the order of their day numbers.
4. **Soundness, and why one constant per call would not do.**
   Every one of those statements is true of the evaluator's calendar for every date and every whole number, so interpreting `serialI` as the day number and `civil` as its inverse satisfies a script wherever it states them.
   So a model of the script exists whenever a counterexample does, whichever of the statements are written and wherever; `unsat` proves, whatever the plumbing below does.
   A statement left out can only let the solver choose a date the calendar would not, which the evaluator's replay of a counterexample reports as an `ENCODING DEFECT`, never as a proof.
   The first design, measured by hand on 2026-12-17, was a fresh constant for each `DATE_FROM_SERIAL` with two side assertions.
   Inside the body of a rule that is one constant for every call of the rule, so two calls at different arguments have contradictory facts and every claim about them is "proved".
   The fixtures pin that: a rule of one's own around `DATE_FROM_SERIAL`, and `Date`, each called at two different arguments in one assertion, are refuted when the claim is false and proved when its true counterpart is (`dates-day-arithmetic.l4`), because a function symbol takes one date for each day number and the facts of two arguments are jointly satisfiable.
5. **Where the statements are written.**
   A statement is recorded where a rule reads or makes a day number, in the scope of that rule's body (`inFactScope`), and each rule that has any gets a companion `l4fact_f` over its parameters.
   A call states the companion at its own arguments, a `WHERE` or `LET` puts its group's `let` round the statements its body made, and the goal's statements are one `assert` placed before the goal.
   The question whether the premises of an implication can hold is lowered by the same function, so its script states them too.
   `dates-day-arithmetic.l4:125` has premises that only those statements show cannot hold (the day number 719527 is in 1970, not 2000): its premises script is `unsat` with the `assert` and `sat`, with `s = 719527`, without it (measured on z3 4.16.0), and a test reads both emitted scripts.
   A script that reads no day number is the script it was.
6. **The library's `Date day month year`.**
   Its body is `DATE_FROM_SERIAL` of the day number of 1 January of the year, plus `` `Months since year start to days` ``, plus the day, less one, and that rule calls itself once for each month before the one asked for, which is recursion and refused.
   It is lowered in closed form instead: the date whose day number is that of the first of the month the month number names (past 12 it counts on into the following years, and below 1 it counts back into the years before: month 0 is December of the year before), plus the whole part of the day, less one; where the day is one that month has, that date is the one written.
   The closed form as it was before #1625, when a month below 1 was January of the same year, was checked by the author on 2026-12-18 against a Python model of the library's own recursion on 2,145 combinations (fractional days and months, month 0, negative months, month 13 to 100, years -401 to 2100), and against `l4 run` on 1,320 combinations of day, month and year and 60 with fractions (every one proved); the model and the grids are not kept in the repository, and a reviewer did not rerun them.
   That check does not cover the form after #1625, which counts a month below 1 back into the years before.
   On 2026-12-30 the form after #1625 was checked on 150 pinned dates against a calendar computed apart from L4 (all proved), and by 12 claims of the reviewer's own over a variable month, fractions and a counterexample replayed through the evaluator, all agreeing with `l4 run`.
   It is used only where `Date` and every definition it reaches are the five definitions of `daydate.l4`, which is two checks on each: its printed text is one of `libraryDateDefinitions`, and every name in it, the whole of it (inputs and their types, result type, head and `AKA`, body), is bound to a binder the definition defines itself, to a definition in `decides` (the outermost `Decide`s of the modules) that passes the same checks, or to a builtin on `libraryDateBuiltins`, by unique (`resolvesToKnown`).
   What is compared as text is the printed text of each definition (what each name in it is bound to is the second check, below): a plain natural-language annotation in square brackets (one with no `[`, backtick, double quote or backslash in it, up to its first `]`) is left out, and white space between words is one space; a name between backticks and a string between double quotes are copied exactly, a `[`, a `]` or a run of spaces in a name included (`normalisedText`; the scanner is decided by Claude 2026-12-18, pending Meng's review, over the first version, which dropped across names).
   The first version dropped everything from a `[` to the next `]`, across names, and a refuter hid a changed `Date` that way, behind a `[` in an alias and a `]` in a local's name (`dates-own-daydate/brackets.l4`, which was `proved` and is now refused as recursion).
   The second version dropped to the first `]` after a `[`, and that is not enough: the printer escapes only the `]` in an annotation's text (as `\]`), not a `[`, so an annotation whose text is `a ] + monthDays [ b` prints as `[a \] + monthDays [ b]`.
   That version ended its first drop at the `]` of `\]`, kept `+ monthDays` (annotation text, standing where code is) and began a second drop at the `[` inside the annotation, which took the annotation's own closing `]` with it.
   No type-correct copy was built that exploits this, and none could be ruled out, so the scanner is changed (decided by Claude 2026-12-18, pending Meng's review; found by reading the scanner before the second adversarial pass).
   An annotation is left out only if it is plain: after its `[`, up to the first `]`, there is no `[`, no backtick, no double quote and no backslash; otherwise the `[` stays in the text as a character and what follows is read as text, and a `[` with no `]` after it stays too (`normalisedText`).
   Why the drop cannot hide code now: the printer writes a `[` outside a name and a string only to open an annotation (`inlineNlgOf`), and then writes the annotation's text with every `]` as `\]` (an escape pair already in the text is stepped over, a lone trailing backslash is doubled), a reference to a name as `%name%` (in backticks if the name needs them), and one `]` to close it (`escapeInlineNlgText`).
   So a plain annotation has no `]` in it at all, the first `]` after its `[` is the printer's closing one, and what is left out lies entirely inside that one annotation; an annotation that is not plain is not left out.
   Inside a kept annotation a `[` is read again as an opening, and can leave out a plain stretch up to the first `]` after it; that `]` can only be the closing `]` of the annotation that holds it (an earlier one would be escaped, with a backslash, and the stretch would not be plain), so it leaves out text of that annotation and no more, and the `[` that opened that annotation is still in the text.
   The library's five definitions have annotations of letters, spaces, `%name%` and `/` only (`daydate.l4`), so they are left out and the text matches; any text with an annotation that is not plain has a `[`, a `]` or a backslash that the library's text does not have, so it does not match.
   The cost: a faithful copy whose annotation has a `[`, a backslash, a backtick or a double quote is not recognised, and its `Date` is refused as recursion (`dates-own-daydate/annobracket.l4`, whose copy is the library's text but for such an annotation; the second version read it as the library's and `l4 prove` proved the claim, the third refuses it).
   The second adversarial pass found that the text is not enough, however it is read: two names can print as the same text, and a section `GIVEN` is in no printed text.
   `mixfixHeadKeyword` prints a name whose words begin or end with `_` as its first run of keywords, so `` `y _` `` and `y` both print as `y`; a section `GIVEN y TYPICALLY 1` is a binder that is neither in the printed text nor among the definitions in `decides` that `reach` follows, so a reference written `y` beside a local written `` `y _` `` resolves to the section `GIVEN` while the text reads as the library's.
   Three programs showed it: a copy of the five in the user's own file (`y MODULO 100` read the section `GIVEN`; `l4 run` gives `Date 1 3 100` as 2 March), the same through `Months in a year` (a section `GIVEN` of 13 over `Days in month`, with two readings reaching the 12 so that "all five reached" held), and the same edit made inside `daydate.l4` and reached by `JL4_LIBRARY_PATH`.
   On the head before this change `l4 prove` said `proved`, exit 0, on each, where `l4 run` shows the claim false (rerun 2026-12-18; `dates-own-daydate/capture.l4`, `capturemonths.l4` and `libpath.l4` with a library directory the test edits).
   The only thing that caught any of them was the evaluator's sample check, and only where the claim wrote a number that lands on the difference; that is not a defence.
   **The resolution check (decided by Claude 2026-12-18 after an independent read, pending Meng's review).**
   The text is kept, and not changed: it says what shape a definition has and what it writes at each place, and it cannot say what a name is bound to.
   What it adds is a default-deny check on resolution (`resolvesToKnown`, in `reach`): every name anywhere in a reached definition (`Def` is the defining occurrence the typechecker records, `Ref` a reference with its unique) must be
   (a) one the definition itself defines (every defining occurrence in it: its head and `AKA`, its inputs, and its `WHERE` and `LET` names),
   (b) a definition in `decides`, which is then checked in turn (`decides` is `foldTopLevelDecides` of each module, the outermost `Decide`s: see the relies-on list), or
   (c) a builtin on `libraryDateBuiltins`, matched by unique and never by name;
   and a reference of kind (a) or (b) must also be written as its target is declared (`rawName` equal), so a reading written `y` cannot stand for a binder declared `` `y _` ``.
   Anything else (a section `GIVEN`, an `ASSUME`, a field or a constructor, a name from another module that is not a definition, a builtin that is not listed, a name that did not resolve) means the definition is not the library's.
   `libraryDateBuiltins` is exactly what the five refer to, derived on 2026-12-18 by listing every reference of each of the five that is not its own binder and not in `decides`: the types `NUMBER`, `BOOLEAN`, `DATE`; `FLOOR`, `DATE_SERIAL`, `DATE_FROM_SERIAL`, `DATE_FROM_DMY`; and the operators, which the typechecker resolves to builtins of their own: `PLUS`, `MINUS`, `TIMES`, `DIVIDED BY`, `MODULO`, `LESS THAN` (on numbers), `OR`, `AND`, `NOT`, `EQUALS` (17 uniques; a unit test compares the list with what the recognised five refer to, so a name that is on it and unused fails).
   Why the two checks together fix what every name is bound to: the binders a definition defines are written in its text, once each, and within each of the five they are written under names that are all different and print as they are written (a unit test checks it of each: `Date` with its `AKA` `Days to date`, `day`, `month`, `year`, `jan1serial`, `monthDays`; `Months since year start to days` with `month`, `year`, `m`; `Days in month` with `month`, `year`, `m`, `y`; `is leap year` with `year`, `y`; `Months in a year` with nothing), so a candidate whose text is the library's has binders that print distinct names; every name in it is then exactly the declared name of one of its own binders or of a definition checked in turn, or a builtin by unique; so it is bound to what the library's name is, or the check refuses it.
   The cost: a copy that reads a section `GIVEN` or an `ASSUME` where the library has a definition is not recognised, and nor is one that refers to a builtin the five do not use, or one that writes a name other than as its target is declared, and in each case its `Date` is refused as recursion (`T/t13.l4` of the second pass, the same five with `Days in month` written in mixfix form, was recognised before this change (by the second pass's run) and is refused now, `unknown`, exit 3 (rerun 2026-12-18); its probes `A/a1.l4`, `T/t17a.l4` and `T/t17b.l4`, which spell the local `` `m _` ``, `` `_ m` `` and `` `m _ q _` `` throughout, are recognised still: `proved`, exit 0; `dates-own-daydate/capture.l4`, `capturemonths.l4`); the faithful twins, which write every reading as the binder (`` `y _` `` throughout, with the section `GIVEN` present and read by nothing), are still recognised (`capturefaithful.l4`, `capturemonthsfaithful.l4`).
   **Changed 2026-12-23: a name written as one quoted word is printed as it is written.**
   The printer no longer writes `` `y _` `` as `y`, nor `` `Months in a year _` `` as `Months in a year`, when the name was written as one quoted word (`L4.Print`, the `Name` instance, from main's #1112).
   So the sentence above that says `` `y _` `` and `y` both print as `y` is no longer true of those names, and the faithful twins that wrote every reading as `` `y _` `` or `` `Months in a year _` `` are not recognised: their text is not the library's, so `l4 prove` says `unknown`, exit 3, as it does of any copy whose names are written otherwise (measured 2026-12-23 on the merge of main into unstable: no `Date` recognised in either twin, and the texts of the five that differ are the ones that write the name: `is leap year` with `` `y _` `` for `y` in the first twin, `Months in a year` and `Days in month` with `` `Months in a year _` `` in the second).
   The twins are now written as the library writes them, `capturefaithful.l4` with a local `y` beside the section `GIVEN y` (the local hides it) and `capturemonthsfaithful.l4` with the section `GIVEN` after the five definitions, and both are `proved`.
   The resolution check is still needed, and now has a case of its own at the command line: `capturemonths.l4` is the library's five written as the library writes them, with `Days in month` under a section `GIVEN` of `Months in a year` (13), whose text is the library's for all five (measured: 5 of 5), and it is refused by what its readings are bound to.
   `capture.l4` is refused by its text.
   The second pass tried, among the constructions its handback lists: the local renamed to each spelling that collapses (`` `m _` ``, `` `_ m` ``, `` `m _ q _` ``), a capture by an `ASSUME` and by a section `GIVEN` with no default (no ground truth: the evaluation is stuck), a section `GIVEN FLOOR` (an ambiguity error), an `@desc` before a bracket, a literal of a thousand zeros and a one, and `Days in month` in mixfix form.
   It reasoned and did not run: strings, backslashes and backticks in names, glued annotations, layout, the order of `GIVEN` and head inputs, fields and constructors for locals, `WHERE` and lambda binders, overloads, section-qualified references and generated names.
   Against the scanner that leaves out only a plain annotation it ran `@desc [a] b` on `Days in month` (refused, because the `@desc` token stays in the text) and reasoned the rest (an annotation holding `]`, `[`, a backtick, a double quote or a backslash is not plain, so its `[` is kept: `annobracket.l4`); it built no type-correct exploit of the scanner of the second version, and neither did I.
   What the recognition relies on, each as it is at 2026-12-18 (the lines were read in this change):
   - `mixfixHeadKeyword` prints a name whose words begin or end with `_` as its first run of keywords (`jl4-core/src/L4/Print.hs:422-427`, used at `:438`); only the resolution check tells such names apart.
   - `normalisedDefinition` prints with `prettyLayout` (`Print.hs:36-37`), which does not mark generated names (`markGeneratedNames`, `Print.hs:323`, is applied by the paths that print a module back to source): a name the desugarer made would print as an ordinary one. The five define no such name (a unit test finds every defining occurrence in them a `NormalName`).
   - `@desc` and `@ends-because` text is printed raw, with no escape of `[`, `]`, a backtick, a double quote or a backslash (`Print.hs:735`, `:781-782`, `:815`): safe while the token is kept in the text, which it is, and the library's five have neither.
   - `prettyRatioExact` prints an integer as digits and a number with more than 1000 decimal places as a `Double` (`jl4-core/src/L4/Utils/Ratio.hs:26-31`), so two different such literals can print alike: safe while the five have integer literals only, as they do.
   - Every plain annotation is left out, whatever it annotates; one that came to carry meaning, such as the language tag that the bracket form cannot yet carry (the comment at `Print.hs:1883`), would be left out of the comparison too.
   - The printer writes a square bracket in one place, `inlineNlgOf` (`Print.hs:1891`), and `quoteIfNeeded` (`Print.hs:2363`) puts a name in backticks when it has any character that is not a letter, a digit or an underscore, so a name with a bracket in it is compared exactly.
   - A written name is bound to the builtin of that name unless a binder or a definition of that name is in scope, and those the check sees; builtins are matched by unique and not by the name written beside it, and a section `GIVEN` of a builtin's name is an ambiguity error (second pass, `GIVEN FLOOR`, 2026-12-18).
     The next seven are from the third adversarial pass (its section 5), each re-read at the head `f1b699c9f` in the change that added them (the files at the cited lines are as the pass read them):
   - `decides` is `foldTopLevelDecides` of each module, which is `Optics.foldMapOf Optics.gplate` (`jl4-core/src/L4/Syntax.hs:1054-1063`): the outermost `Decide`s, so any `Decide` that is not inside another one, wherever it sits, and not only those written at the top of a module or a section. Measured on 2026-12-18 with a throwaway unit test: a `Decide` in a section is taken, so is the name that a `LET` binds in a directive (`#EVAL LET lv BE 1 IN lv`), and neither a `WHERE` nor a `LET` local of a rule is (a `Decide` nested in an `ASSUME` or a `DECLARE` would be taken the same way, by the code; none was built). That is harmless today because each one taken is checked like any other, by text and by resolution, and none is in scope of the five, whose references resolve to definitions of their own module or an import.
   - `own` is built from every `Def` in `toList d` (`jl4-core/src/L4/Prove/Lower.hs:985-988`), whether or not the printer writes it. That is sound only while each printer path that drops a name also writes a token that none of the five has: the names in a `FUNCTION FROM` type (`Print.hs:556-561`), a clause group's inputs (`:756-771`, `:876-878`), default-filled named arguments (`:1063-1065`) and a `LET` binding's signature (`:1783-1791`). A printer change that printed a one-clause group as a plain definition, or a `LET` binding as `DECIDE`, would let a `Def` that is not in the text into `own`.
   - The keyword an operator prints as is chosen by raw name, not by unique: `carameliseNode` turns `App n [a, b]` into `a PLUS b` when `rawName (getName n)` is `__PLUS__`, by the table of `builtinBinFunctions` (`jl4-core/src/L4/Desugar.hs:215-224`, `:244-259`), and the function reference itself is not printed. The check matches a builtin by unique alone (`Lower.hs:996`). So it is safe only while the resolver maps each operator's raw name to that operator's unique (`jl4-core/src/L4/TypeCheck.hs:9430-9441` makes the call with the raw name, `jl4-core/src/L4/TypeCheck/Environment.hs:1080-1094` maps the names to uniques) and a user cannot add an overload of the same name at the same type (the third pass's `P/p2f`: "multiple definitions").
   - The evaluator reads no annotation but `annPmSynthetic`, in `consideredClauses` (`jl4-core/src/L4/EvaluateLazy/Machine.hs:3688-3691`, the clause group a `CONSIDER` was generated from); a grep of `jl4-core/src/L4/EvaluateLazy*` for the `ann` lenses finds that and `annDesc` in `EvaluateLazy/GraphViz2.hs:551` and `:572`, which labels a graph and evaluates nothing. An annotation that came to change evaluation would be invisible to both checks: the text check leaves out plain annotations, and `toList` does not enter an `Anno` (`type Anno = Anno_ PosToken Extension`, `Syntax.hs:1579`, has no name parameter).
   - The five's binders have distinct printed names within each definition. Only the unit test (`jl4-core/test/ProveSmtSpec.hs:251`, "defines, in each of the five definitions, names that are all different and print as they are written") checks it, on the `daydate.l4` of the tree; the recognition does not check it at run time, so an edit of `daydate.l4` that gave a `WHERE` local the name of an input would break the argument, and the test is what would show it.
   - `rawName w` of a `Ref` is what the printer writes: `LayoutPrinter Resolved` prints `getActual` (`Print.hs:209-210`), `HasName Resolved` is `getActual` (`jl4-core/src/L4/Names.hs:16-17`) and `getActual (Ref n _ _) = n` (`Syntax.hs:90`). If either printer path changed to `getOriginal`, the check, which compares `rawName w`, and the text, which prints the name, would describe different names.
   - Accepting a copy that spells a name consistently with a trailing `_` (the third pass's `P/c8` and `P/c9`, recognised and harmless) depends on `mixfixHeadKeyword` (`Print.hs:422-438`) and on the raw-name equality in `resolvesToKnown` (`Lower.hs:994-995`) together; removing the equality would bring F1 and F2 back.
     The third pass, on the head `f1b699c9f`, ran 17 probes of the shapes in this list (a binder that is hidden, a reading bound to a top-level definition or a library copy, a user `FLOOR`, a user overload of `PLUS`, an edited `daydate` reached by `JL4_LIBRARY_PATH`, clause groups, mixfix forms, other spellings of `UNLESS` and `BRANCH`); a comparison of `l4 run` on the library's `Date` with its own Python reading of the closed form over 2,464 points (11 days, 16 months and 14 years, with negative, zero and fractional ones and the century years), with 0 differences; and three edge claims about `Date` at a fractional day or month, which `l4 prove` proved and `l4 run` agreed with.
     It found nothing: no definition it built passes both checks and evaluates differently from the library's. That is not a proof; it is the absence of a counterexample in what it tried, and the list above is what the argument rests on and does not itself check.
     All five must be reached: a name that a definition reads and that is no definition at all (`` `Months in a year` `` as an `ASSUME` of a number, where the library has 12) would not be checked by what it is.
     A name or a module would not say what a definition does, and `JL4_LIBRARY_PATH` can supply a different `daydate` (a test runs the same file with an edited copy of the libraries named by the variable, with an unedited copy and with the library compiled in: `libpath.l4`); a copy of the five under another module name is the library's, and one whose annotations are other words still is (`worded.l4`).
     A `Date` that is not the library's is read as it is written, like any rule, and what follows depends on whether it still reaches the recursive rule `` `Months since year start to days` ``.
     A copy with one of the other four definitions changed (`edited.l4`), a name that differs by a space (`spaced.l4`), a `[` and a `]` in two names (`brackets.l4`), or one definition standing in for another (`assumed.l4`), still reaches it and is refused as recursion, by name.
     A `Date` that does not, such as a copy whose `Date` is `DATE_FROM_DMY day month year` (`dmy.l4`) or a three-number `Date` of the user's own in a file with no `daydate` (`own3.l4`), has nothing to refuse and is lowered as written, proved and refuted as the evaluator says; the pages and the `--help` text say what is compared and what follows in each case.
     An edit of `daydate.l4` that changes only an annotation keeps the recognition (`worded.l4`), and the printed text has no comments or source layout in it.
     Single edits of a copy tried by the reviewer on 2026-12-18 (probe files not kept in the repository): five edits (`mut_m1` to `mut_m5`) were each refused as recursion, and the edit of `Date` that drops its call of the rule (`mut_m6`) was read as written.
     The evaluator calls the rule once for each month, and stops with "Stack overflow: Recursion depth of 1000000 exceeded" at `Date 1 1000000 2020` (measured 2026-12-18; month 100000 gives 10353), where the closed form has a value.
     Corrected 2026-12-22: the stop begins at about half a million months and not at a million (a value at `Date 1 498750 2020`, a stack overflow at `Date 1 499999 2020`, measured 2026-12-22; item 7 of the amendment "`l4 coverage` reads day numbers", below).
     `l4 prove` reads `Date` for every month, and the evaluator's stop is not a counterexample: the replay of a solver's answer counts a recursion-depth stop as a limit (`isDepthStop` in `L4.Cli.Prove`, beside the budgets of `isLimitStop`, which is not changed, and which `l4 coverage`, `l4 trace` and `l4 explore` read), so a claim false only at such a month is `unknown` and not an `ENCODING DEFECT`.
     A claim that holds at every month stays `proved`, its own check by the evaluator being made at months it can count to (`dates-big-month.l4`).
     (Decided by Claude 2026-12-18, pending Meng's review: that a stop at the evaluator's recursion depth is a limit and not a counterexample, and so `unknown`, as for a budget.)
     The text says it where the user reads (`proving-assertions.md`, `daydate.md`, the `--help` text).
     An alternative that was not taken, and would remove the recognition: write `` `Months since year start to days` `` in `daydate.l4` without the recursion.
     It changes every trace and export that evaluates `Date`, which a rule author would notice, so it is for a ruling.
7. **A REFUSE of a `DATE`.**
   `YMD` refuses a day, month and year that make no date (for example `YMD: that month has no such day in that year`).
   A refusal is the rule's own answer, neither true nor false, and R-V4 keeps it its own outcome class, so it is a point where the question is not defined, which the lowering says as it says a division by zero (`defined` is false there), but the two are reported differently: a counterexample at a division by zero is `refuted`, with the evaluator agreeing that it raises, and one at a refusal is `unknown`, saying the values and the refusal, and is not reported as `refuted` there.
   If the solver says anything else about a point the evaluator refuses at, that is an `ENCODING DEFECT`, and so is a refusal at a point where a proof is spot-checked.
   Two of the four places this is checked have a test, with a stub solver that says what a defective encoding would (the replay of a counterexample, and the spot check of a proof at a sample point).
   The other two have none: the evaluator refusing at the point a solver gives for the premises of an implication, and at the point a proof's own check of its premises picks.
   Each is reached only after every sample point has evaluated true, and a test of them would need premises that no sample point meets and that refuse where a stub solver says, which is a contrivance this item does not make; they are not covered by a test.
   A refusal in the file being proved was unknown, usually out of fragment, until the amendment of 2026-12-18 to this item ("A REFUSE in a reached rule", below), which reads a `REFUSE` of a sort `l4 prove` reads, in the file being proved or an imported one, as it reads this one.
   The cost is that a claim which holds wherever `YMD` makes a date, and that says nothing of where it does not, is `unknown` and not proved; the premises that make a date (`ISINTEGER`, a month from 1 to 12, a day that month has) prove it.
8. **Measurements**, 2026-12-18, of the scripts that `--emit-smt` writes for each obligation of the fixtures at the head of the branch.
   Each script was run alone, as `z3 -T:60 <script>`, and timed with `/usr/bin/time -p`: the figures are the `user` line, in seconds of CPU time, and a verdict is the first word z3 printed.
   The author took them in the fix round that followed an independent review, which had taken the same measurements on the fixtures at the head before it and found the same verdicts.
   The host's load average was 7 to 22 (other sessions), which inflates times: read the times as bounds and the verdicts as the result, not as benchmarks.
   z3 4.8.12 is Ubuntu 24.04's `4.8.12-3.1build1`, in a container, on arm64; z3 4.16.0 is arm64; z3 4.13.0 and 4.8.9 are x86_64 builds, run under Rosetta.
   Each cell is the longest script, then the sum of the file's scripts.

   | fixtures (scripts)                                                                                 | z3 4.16.0  | z3 4.13.0  | z3 4.8.9   | z3 4.8.12   |
   | -------------------------------------------------------------------------------------------------- | ---------- | ---------- | ---------- | ----------- |
   | `dates-day-numbers.l4` (86)                                                                        | 0.22, 1.97 | 0.27, 3.87 | 0.11, 2.06 | 0.57, 18.55 |
   | `dates-day-arithmetic.l4` (38)                                                                     | 0.55, 0.78 | 0.28, 1.14 | 0.32, 1.03 | 0.38, 6.98  |
   | `dates-calendar.l4`, `dates-order.l4`, `dates-s120.l4` (32)                                        | 2.82, 5.24 | not run    | not run    | 0.18, 0.98  |
   | `dates-add-months-input`, `-cfr`, `-int-arithmetic`, `-records`, `-s2`, `-wrap`, `-big-month` (24) | 0.01, 0.01 | not run    | not run    | 0.20, 0.57  |

   Every script of the two day-number fixtures has the same verdict on all four solvers (the verdict columns, compared with `diff`, do not differ): 40 and 20 are `unsat`, 46 and 18 `sat`, which the tests pin as proved, refuted and `unknown`.
   The scripts of `dates-many-calls.l4`, `dates-own-daydate/dmy.l4` and `own3.l4` settle on z3 4.8.12 in at most 0.30 s each.
   No date fixture of `l4 prove` holds a shape that z3 4.8.12 or z3 4.16.0 does not settle in the default timeout, as the table shows; they are kept out of the fixtures on purpose (decided by Claude 2026-12-18, pending Meng's review): a test of them would wait out the timeout on every run, and what it saw would depend on the solver's version.
   `dates-many-calls.l4` pins the day number in its two false claims for this reason: over every day number, both gave z3 4.8.12 no answer in 60 s, and one took z3 4.16.0 3.1 s.
   Measured by the author earlier on 2026-12-18 and not repeated, so not reproduced in review: a table of single shapes (a `YMD` literal, `Date d m y` with symbolic arguments, a date plus a number of days less the date, and the like), each under 0.4 s on z3 4.8.12 arm64, and a run of the same fixtures under amd64 emulation (at most 1.09 s a script).
   Also measured by the author, with the scripts in the author's session scratch space and not in the repository: 2,004 claims pinned to one point, each with the value `l4 run` gives it (a grid of `Date` over 10 days, 11 months and 12 years, 60 with fractions, `DATE_FROM_SERIAL` at 48 numbers including negative and fractional ones, `DATE_SERIAL` at the first and last day of every month of 24 years), all proved on z3 4.16.0 in 120 s in all, and the 2,004 scripts all `unsat` on z3 4.8.12 (arm64), none over 0.48 s, 398 s in all (the evaluator's check of each proof was run on z3 4.16.0 only).

   The shapes that did not settle, rerun in this round on the probe files of the review (kept in the reviewer's scratch space, not the repository), at `-T:20` on z3 4.8.12 and `-T:60` on z3 4.16.0 and 4.13.0:

   - five refutations over a day count or a date that is itself an input (that `` `the date numbered` n `` differs from `` `the date numbered` (n PLUS 1) ``; that `` `the date after the numbered day` n `` differs from `` `the date numbered` n ``; that `(a PLUS n) MINUS a` is at most 29 for every `n` from 0 to 30; that `the day after a MINUS a` is 2; that `a PLUS n` is at least `b PLUS n` for `a` before `b`): z3 4.8.12 gave no answer to any of the five in 20 s (19.98 to 19.99 s of CPU each), and z3 4.16.0 answered `sat` on each, in 0.06 to 0.80 s.
     The author's earlier split, four with no answer and the fifth in 13.8 s, did not reproduce, in this round or in the review.
   - the third of those with the inputs pinned, on z3 4.8.12: date and count pinned 0.22 s; date pinned, count a whole number from 0 to 30, 0.23 s; count pinned and the date free, no answer at 10 s and at 20 s, and `sat` after 48.4 s of CPU at 60 s in this round's run, and no answer at 10, 30 and 60 s of wall time in the review's (which saw `sat` only after 110 s of CPU, on a busier host) (z3 4.16.0: 0.05 s).
     So a date pinned settles, and a count pinned alone does not, on z3 4.8.12.
   - eight proofs over a free date (`proofs8.l4` of the review; four have a day count that is an input too, two a literal count, 31 and 366, one a second date and one none): z3 4.8.12 settled three in 20 s (0.18 to 0.26 s each) and gave no answer to five; z3 4.16.0 settled seven in 60 s, `(ISINTEGER n) IMPLIES (a PLUS n) MINUS n EQUALS a` among them in 10.8 s (the review: 15.4 s), the other six in 0.00 to 0.04 s, and gave no answer to `DATE_MONTH (a PLUS 31) EQUALS DATE_MONTH a IMPLIES FALSE` in 60 s (59.6 s of CPU; the review: no answer in 60 s); cvc5 1.4.2, through `l4 prove --solver cvc5 --timeout 60`, settled five and gave no answer to that one, to `(a PLUS n) MINUS n EQUALS a` and to `(a PLUS n) PLUS m EQUALS a PLUS (n PLUS m)`.
   - a day count that is twice an input, `(ISINTEGER n) IMPLIES (a PLUS (n TIMES 2)) MINUS a EQUALS n TIMES 2`, and the same with `n PLUS n`: no answer in 60 s on z3 4.16.0 (52.8 and 54.4 s of CPU) or on z3 4.8.12 (60.0 s each), where the same claim with `n PLUS 1` or with `n` settles in 0.00 s on z3 4.16.0 and in 0.2 s on z3 4.8.12.
     The reason for this was not investigated.
   - that 28 February plus a day is in February only in a leap year, with an unpinned year: no answer on z3 4.8.12 in 20 s, nor on z3 4.16.0 in 60 s (59.9 s of CPU); the review found none at `--timeout 150` on z3 4.16.0 either.
     z3 4.13.0 proved it in 24.1 s of CPU here (the review: under 19 s), and cvc5 1.4.2 proved it, with the refutation of its opposite beside it, in 2.5 s of wall time (1.6 s of CPU) through `l4 prove --solver cvc5`.
     The opposite claim (the same premises, `IMPLIES NOT is leap year`, `dates-day-arithmetic.l4:106`; the review called it the converse) is a different claim, and its refutation settles in 0.5 s on z3 4.16.0 and 0.36 s on z3 4.8.12.
     A fact that the date of the day number after another is the next day was not added to the script, though it would give this proof (decided by Claude 2026-12-18, pending Meng's review): its cost on every other script was not measured.
   - the author tried `smt.relevancy=0` on the five refutations above, on z3 4.8.12, earlier on 2026-12-18 (the data is not kept): it made three of them `sat` in 0.2 s and not the other two, so no solver option is passed (decided by Claude 2026-12-18, pending Meng's review).

   Not measured: the arm64 z3 4.16.0 against an amd64 one; any run under a loaded CI host; the unpinned refutations at a longer `--timeout` on z3 4.8.12; the twice-an-input proof on z3 4.8.12 amd64; cvc5 on the two day-number fixtures.

9. **Encodings tried and not taken**, each measured first on hand-written scripts of the shapes above and then on the real ones, z3 4.8.12 unless said.
   The measurements are the author's, of 2026-12-18; the data is in the author's session scratch space and not in the repository.
   The reviewer rechecked the first and the fourth bullet against those logs and did not rerun the others.
   - the day number of a date as a `define-fun` and not an uninterpreted function: every one of 13 shapes written with Hinnant's month arithmetic gave no answer in 10 s, ground ones among them, and 8 of 13 written with the table did (7 of 13 with the form without an era), where the uninterpreted functions, with the facts of that run (before the order and the library `Date` facts of item 3 and 6 were added), left 3 to 5 of 13 unanswered;
   - `civil` written out as Hinnant's `civil_from_days`: 7 of 22 hand-written scripts gave no answer in 10 s and the rest took 8 to 9 s, against 0.66 s; and 20 of 21 real scripts (7 claims, 3 variants) gave no answer in 20 s;
   - the day number of a date bounded by its year (`400 * serial - 146097 * year` between two constants, true of every real date): all 22 hand-written scripts gave no answer in 10 s, trivial ones included;
   - day numbers only, with no triple: 19 of the 38 shapes of the earlier probe timed out at 30 s on 4.16.0;
   - the month arithmetic of Hinnant's `days_from_civil` against a table of the days before each month, with the other facts as now: 9 to 10 s on nearly every one of the 22 shapes against 0.65 to 1.4 s with the table.
     What a variant changed, in the end, was seldom whether a proof was found (those were quick in nearly all) and mostly whether the solver could find a date for a refutation: the first hand-written measurement of 2026-12-17 had only top-level constants, which does not reach a function symbol inside a `define-fun`, nor the model-finding side.

**Amendment 2026-12-18 to item 7 above (RATCHET, the word Meng fired 2026-12-18 at 14:49Z, whose text is the semantics of item 1; the design below is decided by Claude 2026-12-18, pending Meng's review): a REFUSE in a reached rule, of a sort `l4 prove` reads.**

1. **The semantics, as Meng asked for it in RATCHET (the one thing here that is not decided by Claude).**
   A `REFUSE` that the proof reaches is a point at which the assertion is not decided.
   A point at which the evaluator refuses is not reported as a counterexample.
   A claim that holds only where no `REFUSE` is reached has to say so in its premises, or its verdict is `unknown`, naming the point (the wording of item 7 for `YMD`).
2. **What was built.**
   A `REFUSE` of a sort the lowering reads, in each of these positions where the proof reaches it (the whole answer of a rule with or without inputs, a branch of `IF`, `BRANCH` or `CONSIDER`, a `WHERE` or `LET` name that is used, an operand, an argument, a field of a record), in the file being proved and in an imported one, is a term whose definedness is false and whose value is a placeholder of its sort.
   `l4 prove` no longer reports the safety analysis's `REFUSE` finding, or "calls X, which can refuse", as a refusal by name (`refusalsIn`, `L4.Cli.Prove`); every other clause stays as it was, and the analysis, which other commands share, is not changed.
3. **The placeholder.**
   It is a value of the sort that satisfies what the script says of every value of the sort: a real date (1 January of the year 0, which the earlier arm of this item wrote), a record built from placeholders of its fields, an enumeration's first constructor, `false`, `0`, and, for a type that contains itself, the first constructor whose fields need no value of the type.
   It is never observable: it can reach the goal only where the term it stands for is undefined, and the script asks for `defined AND goal`.
4. **How a `REFUSE` learns its sort (decided by Claude 2026-12-18, pending Meng's review).**
   The checker types a `REFUSE` with a fresh variable that its context fixes, and the tree does not keep it, so the lowering cannot ask the checker.
   A `REFUSE` is lowered to a term of a pending sort that joins with any sort: the other arm of an `IF` or `BRANCH`, the other branches of a `CONSIDER`, the other side of an `EQUALS`, the parameter it is passed to, the field it fills, the operand of an operator or a field read, the constructor a pattern names (`TRUE`, `FALSE`, or a constructor of a type the file declares; not `JUST` or `NOTHING`, for which the lowering stops with "out of fragment: the pattern `JUST`", the reason naming the pattern and not the type, whether the subject is a `REFUSE` or a local of a pending sort), and, for a rule whose every branch refuses, the rule's declared result type.
   The positions are examples of one mechanism, which is that the position tells the sort, and not a closed list: the one measured to be refused by name is a `REFUSE` that nothing around it gives a sort to.
   Where it meets a sort it takes that sort's placeholder.
   Where nothing at its own place fixes it (an occurrence of a name that is a `REFUSE` and is compared there only with itself, `REFUSE "a" EQUALS REFUSE "b"`; this is decided for each occurrence, whatever other occurrences of the name say) the lowering stops with "out of fragment: EQUALS between two values whose type cannot be told", and a term of a pending sort that reached a script by a path that does not coerce it is caught by a scan of the finished script and stopped with "a REFUSE or a NOTHING whose type cannot be told from where it is used".
   The scan was reached once, on 2026-12-19, by a local bound to an IF of a REFUSE and a NOTHING (a binding hid the pending symbol from the use that told its type), and that shape is read since (item 4 of the amendment of 2026-12-19, below); no other shape is known to reach it, which is not a proof that none does.
   A script of a file with no `REFUSE` is the script it was: the pending sort is made only by a `REFUSE`.
5. **Laziness is the division by zero's.**
   `defined` is false at a `REFUSE` as at a division by zero, so a `REFUSE` in a branch not taken, in the second operand of `AND`, `OR` or `IMPLIES` that is not evaluated, or in a local that nothing uses, does not make the assertion undefined, by the same terms that already say that of a division (the evaluator reduces a `REFUSE` only where it evaluates it).
   The evaluator's spot check of up to 64 points is the net for a mismatch: a refusal at a point where the script said defined is an `ENCODING DEFECT`, and not a proof.
6. **Verdicts.**
   A solver's model at which a `REFUSE` is reached is replayed, the evaluator refuses there, and the verdict is `unknown` (`EvRefused`, which item 7 added); it is `refuted` only at a point where the evaluator agrees that the assertion is false or raises, and where no `REFUSE` is reached before that.
   `proved` is claimed only where the script is `unsat`, which is to say over the points where the claim is defined.
   No second query is made for a counterexample away from the refusal points, so a claim false somewhere and also refused somewhere may come back `unknown` where a second query would find the false point: that is a follow-up, not built (it would change verdicts to `refuted`).
7. **The fence.**
   `l4 coverage` and the Catala witness gate (`lowerAtoms`) refuse a `REFUSE` as they did, with the reasons they gave (`lsAtoms`, which `lowerAtoms` sets for both; `lsNoDates` was set with it until the amendment of 2026-12-19 on `l4 coverage` reading dates, below); `refuse-coverage.l4` runs three shapes, as eight decisions for `l4 coverage` (seven `NOT COVERED`, one covered) and three `@export` ones for the Catala gate, and the output of the two commands on it is the same before and after.
8. **The limit that a record read whole already has (restated 2026-12-19, after the amendment of 2026-12-19, below).**
   A record, or a `JUST`, whose field or payload can raise or refuse (a division, a `REFUSE`) and that is returned from a rule, passed to one or held in a field of another record, of which the claim reads another field or only the head, is counted as raising or refusing at every read (the header of `L4.Prove.Lower`); the evaluator reads only what the claim reads.
   Where the claim does not keep away from the point at which that part raises or refuses, the line is an `ENCODING DEFECT` (exit 4), the known case, where the evaluator says the claim holds there, `refuted` with a note that the solver counted it as raising where the evaluator finds the claim false there, and `unknown` where the evaluator refuses there (for another reason: `t17.l4:17` of the final re-check); where the claim's premises keep away from that point, the line is `proved` (a reviewer measured on 2026-12-19 that `n GREATER THAN 0 IMPLIES isJust (JUST (100 DIVIDED BY n))` is `proved`, the evaluator agreeing at 15 points).
   It counts more points as undefined than L4 does, so it can cost a verdict; it is meant to be sound, no probe of the adversarial passes found a wrong verdict from it, and that is not a proof that none exists.
   `record-read-whole.l4` pins six shapes: a record a rule returns with a field that divides, one with a field that refuses, a checked record (`IF ... THEN Item ... ELSE REFUSE ...`) a rule returns, a record built in place and passed to a rule, `isJust (JUST (100 DIVIDED BY n))`, and a rule that returns `JUST (100 DIVIDED BY n)` compared with `NOTHING` (the evaluator never reads the payload).
   A refusal in such a field used to be `unknown`, out of fragment; the same shapes with a division in the field were already the defect on the base build.
   Making a call's result carry its fields' definedness would remove it for both; it is not built.
   Where an `IF`, a `BRANCH` or a `CONSIDER` has a `REFUSE` anywhere in one of its arms (the whole arm, or a field of the record it builds) or in a local an arm names, and its arms are otherwise built in place by one constructor, the record is read field by field (item 2 of the amendment of 2026-12-19, below), and does not reach the limit.
   Where the `REFUSE` is reached through a call or through a second local, the syntactic check that finds it does not (`mayRefuse` looks one local deep), so a `BRANCH` or a `CONSIDER` reads the record whole; an `IF` whose two arms are built in place by one constructor was read field by field in the case measured (a field that calls a rule that refuses: `s10-prove.l4:41`, `t17.l4:19` of the final re-check, both `proved`), because an `IF` keeps each field's definedness without that check (item 2 of the amendment of 2026-12-19).
   The shapes that reach the limit are not a closed list: what decides it is whether, where a field is read, the lowering knows which constructor built the record, which it does not for a record from a call, from a field, or from an arm that is not built in place (a reviewer measured an `IF` whose other arm is a rule's answer, a record held in a field of a record built in place, and a `BRANCH` or a `CONSIDER` whose arm names a local that names the `REFUSE`).

**Amendment 2026-12-18 to "optionals → an option datatype" in the first paragraph of R-V7 above (RATCHET; decided by Claude 2026-12-18, pending Meng's review): `MAYBE` of a sort `l4 prove` reads.**

1. **What was built.**
   `MAYBE t`, for a `t` that is a number, a true-or-false value, a date, a choice, a record or a `MAYBE`, is a datatype of two constructors, `NOTHING` and `JUST` of a value of `t`, one datatype for each `t` it is asked of: a `MAYBE NUMBER` and a `MAYBE DATE` are two sorts.
   An input, a field of a record, a rule's answer and an argument can be one.
   `l4 coverage` and the Catala witness gate (`lsAtoms`) refuse it as they did (`maybe-coverage.l4`; their output on it is the same before and after).
2. **The key (decided by Claude 2026-12-18, pending Meng's review).**
   A datatype for an instance has a `Unique` of sort `p`, which no other part of L4 makes (the others in use are `b`, `c`, `d`, `e`, `g`, `h`, `l` and `s`), and the number of the instance; the instances are told apart by what they are instances of (`InstMaybe` of a sort), so two instances are one datatype only if they are of one sort.
   Its symbols are `l4.I` and the number, and a constructor or a selector joins the parts with `_x`, which no `simpleName` ever writes (a name has `_` only as `__` or `_u`): no user symbol, which starts `l4_` or a longer prefix with an underscore, and no other instance's, can be one.
   `maybe.l4` runs a script that reads a `MAYBE NUMBER` and a `MAYBE DATE` and checks that each constructor is declared once.
3. **`NOTHING`, and `JUST` of what.**
   A `NOTHING` is a term of a pending sort, as a `REFUSE` is (item 4 of the amendment above), until the position it is in tells which `MAYBE` it is: the other arm of an `IF`, the other side of an `EQUALS`, the declared type of a rule, of a parameter or of a field.
   A `JUST` of a value of a pending sort (`JUST NOTHING`, `JUST` of a `REFUSE`) has no `t` to be a `MAYBE` of, and is refused by name: "a JUST of a value whose type cannot be told from where it is used".
   A `REFUSE` of a `MAYBE` takes `NOTHING` for its placeholder.
4. **`CONSIDER`, `EQUALS`.**
   A pattern `NOTHING` or `JUST x` matches a subject that is an instance of `MAYBE` ('baseOf'), by the same code as a pattern of a user's type, and a `CONSIDER` with no branch for a constructor is undefined there as any other is.
   `EQUALS` is the lowering of a record's: the same constructor, then the field, one pair at a time, as `l4 run` does (measured 2026-12-18 with `#EVAL`: `JUST 1 EQUALS JUST 1` is TRUE, `JUST 1 EQUALS JUST 2` and `JUST 1 EQUALS NOTHING` are FALSE, and `JUST (1 DIVIDED BY 0) EQUALS NOTHING` is FALSE and does not raise).
5. **From the solver, and to the evaluator.**
   A model value `(just v)` or `nothing` lifts to `JUST v` or `NOTHING`, the constructors the evaluator builds (`TC.justRef`, `TC.nothingRef`), and prints as `JUST OF 2`, which `l4 run` reproduces.
6. **Sample points.**
   `NOTHING` first, then `JUST` of each value the spot check tries for what it holds, within the limit of 64 points.
   Two instances share their constructors' names and uniques, so the number that names a constructor in a point (for the report of a constructor no point used, and for the points kept past the budget) is of the datatype and the constructor, and not of the constructor alone: it was the second, and a point that used `JUST` of one instance would have counted as using `JUST` of the other.
7. **What is inside is well formed.**
   A `JUST` of a date holds a real one, since what the script says of every date the solver chooses is said of a datatype that holds a date, which an instance is (`month is sane` in `maybe.l4`).
8. **The prelude.**
   The prelude's rules over a `MAYBE NUMBER` that are not polymorphic (`AT LEAST` and the other comparisons of two) are lowered as any rule is.
   `isJust`, `fromMaybe` and the rest are defined over `MAYBE a` for any `a`, which `defineDecide` refuses as a polymorphic definition, and were refused by name until the amendment on parametric types, below.
9. **The limit that a record read whole has.**
   A `JUST` holds its value as a record holds a field: a `JUST` that a rule returns or is given is read whole, so a payload that can raise or refuse (`JUST (1 DIVIDED BY n)`) makes the claim undefined where `l4 run` never reads it, and where a rule's `JUST` holds a record with a field that raises or refuses, a read of the record's other field is counted as undefined; the line is the known `ENCODING DEFECT` (restated in item 8 of the first amendment above; `record-read-whole.l4`).

**Amendment 2026-12-18 to the amendment above (RATCHET; decided by Claude 2026-12-18, pending Meng's review): a type of the user's that takes parameters, and a rule defined for any type.**

1. **A type that takes parameters is monomorphised at each instance.**
   `DECLARE Pair a b HAS ...` and `DECLARE Option a IS ONE OF ...` (a record, an enumeration or a synonym) are a datatype for each list of sorts its parameters are given, under the key of the amendment above (`InstApplied` of the type and the sorts), with the parameters replaced by the sorts in the fields' types (`sortOfIn`).
   An instance is registered before its fields are sorted, so an instance that holds itself terminates (a `Tree OF NUMBER` of `Tree OF NUMBER`); nested instances terminate by the same means (`Pair OF (Option OF NUMBER), (Pair OF NUMBER, NUMBER)`).
   Two instances of one type share their constructors' names and uniques (they are the user's), and not their symbols or selectors: `|l4.I1_xF_xPair_xF_xfirst|` and `|l4.I2_xF_xPair_xF_xfirst|` are different (`parametric.l4`, whose first claim reads a `Pair OF NUMBER, BOOLEAN` and a `Pair OF BOOLEAN, NUMBER`; a test counts the selectors of its script).
2. **A constructor is read at the instance its arguments give.**
   Each parameter is the sort of a field of that type, or of an argument of a type that holds it, found by `matchType` from the sorts of the arguments (a pending sort tells nothing).
   A constructor with no fields whose type parameters are not told is a term of the pending sort of its type (`PCtor`, item 3 of the amendment above, which `NOTHING` is the first of), and the position it is in tells the instance; a constructor that has fields and whose arguments leave a parameter untold is refused by name (`parametric-refused.l4`).
3. **A type that would have instances for ever.**
   A type that holds an instance of itself with a bigger parameter at each step (`Bad a` holding `Bad OF (Pair OF a, a)`) is refused by name when a script holds more than 128 instances (`maxInstances`).
   (Decided by Claude 2026-12-18, pending Meng's review: 128, which is far more instances than any file in the repository has and a bound the lowering reaches in a fraction of a second.)
4. **A rule defined for any type is read at each type a call gives it.**
   A rule whose type is `Forall` (`GIVEN a IS A TYPE`: the prelude's `isJust`, `fromMaybe`, and a user's own) was refused by name as "the polymorphic definition".
   A call now finds the sort of each type parameter from the arguments, as item 2 does, and unfolds the rule at those sorts (`defineDecideAt`): a `define-fun` for each, its symbol the rule's own with `#i` and the number of the instance (`escapeName` never writes `#`, which it escapes, so no name's spelling is one).
   A call at two types is two rules (`polymorphic.l4`, whose script for `` `two instances` `` has `|l4_same#i1|` and `|l4_same#i2|`).
   A parameter that no argument tells (`isNothing NOTHING`, or one only the answer holds) is refused by name.
   A rule that calls itself is refused as recursion, as any is, whatever the types; a rule that would have more than 128 instances is refused by name too (this bound is in the code and no fixture reaches it, since 128 types for one rule is not a file anyone writes).
5. **`l4 coverage` and the Catala witness gate.**
   They refuse a type that takes parameters and a call to a rule defined for any type as they did (`lsAtoms`; `parametric-coverage.l4` and `polymorphic-coverage.l4`: the output of both commands on each is the same before and after, with the same words).
6. **What is not read.**
   A constructor with fields whose arguments do not tell the parameters, a `JUST` or `NOTHING` that nothing fixes, and a call to a rule whose types the arguments do not tell, are refused by name.
   Everything that was refused for a list or text stays so: a prelude rule over a list (`listToMaybe`) is refused for the list.
   A record held in a field of an instance has the limit of a record held in a field of another record.

**Amendment 2026-12-19 to the three amendments above (decided by Claude 2026-12-19, pending Meng's review; the findings of two adversarial passes over `1eb0b9f48`, and a sixth fix for a finding of a later pass): six fixes.**

1. **The fence is tested before the environment is looked at.**
   `l4 coverage` builds a `ProveEnv` for every decision, and the first look at its types folds every node of every module.
   A type that takes parameters was looked up before `lsAtoms` was tested, so a decision whose input is one cost `l4 coverage` about 8 times as long as before such a type was read (ten decisions, no `#EVAL`: 1.1 s of CPU time on the base build and 9.1 s on `1eb0b9f48`), and a file of 30 such decisions and 2160 `#EVAL`s that took 26 s of CPU time on the base build was killed at 120 s.
   `sortOfIn` now refuses under `lsAtoms` first, and so does a call to a rule defined for any type (`callDecide`).
   Measured 2026-12-19, CPU time (user) of `l4 coverage --all`: the 10-decision file 1.08 s on the base build and 1.09 s now; the 30-decision file 25.84 s and 26.16 s (real time 39.9 s and 40.2 s), with identical output; three files of 30 decisions with 2000 `#EVAL`s each of a `MAYBE` input (2.34 s, 2.39 s), of a `REFUSE` in a rule (32.17 s, 33.55 s) and of a `Pair` input and a call to a rule for any type (35.26 s, 36.24 s); `l4 export catala` on the same three, 4.95 s and 4.90 s, 36.50 s and 36.75 s, 38.90 s and 39.17 s.
   A test refuses a type that takes parameters under `lowerAtoms` with an environment that fails if it is looked at.
2. **A `REFUSE` arm keeps what the other arm builds.**
   A `REFUSE` that takes the sort of a term built by a known constructor stands in its place as that constructor with its head not reached and no field defined (`deadLike`), so that the join of an `IF`, a `BRANCH` or a `CONSIDER` keeps each field's definedness of the arm that builds (`joinArms`; a `LET` or `WHERE` local keeps it as any local does).
   An `IF` kept it where both arms build one constructor, in each case measured; a `BRANCH` and a `CONSIDER` keep it only where an arm may refuse (a `REFUSE` in an arm, or in a local an arm names: `mayRefuse`), so that the script of a file with no `REFUSE` is the script it was.
   The placeholder the `REFUSE` arm has as a value is never read where its head is not reached.
   `refuse-fields.l4`: an `IF`, a `LET`, a `WHERE`, a `BRANCH` (the refusal last and first), a `CONSIDER`, a record with a `YMD` date field and a choice, each read inside the rule or the claim, are proved where the claim keeps away from the refusal (rows 74 to 82), and the two that do not keep away are `unknown` at the refusal and not the defect (rows 83 and 84, one a defect before); rows 74 to 83 were an `ENCODING DEFECT` on `1eb0b9f48`.
   A record returned from a rule is read whole, as it was.
3. **One placeholder for each datatype with fields, written once.**
   The placeholder of a record was written out at each use, so a `REFUSE` of a record nested 22 levels deep with two fields at each took 1.9 GB (a peak resident size of 1909 MB, the builder's measurement on `1eb0b9f48`; a reviewer measured 1.48 GB there, on a different file of the same shape) and wrote no script ("too large to send to a solver").
   30 levels was not run on `1eb0b9f48`; what was seen is that the cost grew with the size of the type.
   It is now a `define-fun` constant of the preamble that names the constants of its fields (`lsPh`, `lsPhDefs`), and is named where it is used.
   The script for 22 levels is 3,979 characters and for 30 levels 5,131.
   Measured on the head of this branch on 2026-12-19, as the peak resident size of each process (`/usr/bin/time -l`, on a host with a load average of about 33): `l4`'s own process, writing the script (`--emit-smt`), 67.2 MiB at 22 levels and 67.3 MiB at 30; z3, a separate process, 538 MiB at 22 levels (1.2 s of CPU time), which is also the whole `l4 prove` run; the whole `l4 prove` run at 30 levels 1.14 GiB, in z3, which gave no answer in the default 10 s (`unknown (timeout)`); z3 alone given 60 s on the 30-level script gave no answer (8.1 s of CPU time) and peaked at 7.4 GiB (a reviewer measured 5.8 GiB on another run).
   The test pins the size of the script, not the memory of the solver.
4. **A local of a pending sort is read where a use tells its type.**
   The value of a `WHERE` or `LET` local whose term has a pending sort (an IF of a REFUSE and a NOTHING) was bound by a `let` of the group, so the use that told its type rewrote the name and the binding kept the pending symbol, which the scan refused.
   The first version of this fix wrote the value of such a local where it is used (`shareLocal`), so that a local passed to a rule whose parameter is a `MAYBE NUMBER`, or compared with an input that is one, is read as the same expression written in place is: `refuse-local-sort.l4`.
   Its cost was that the value was repeated at each use, which item 6 corrects: the value is bound by name, as any local's is, and the use that tells the type rewrites the value and the bindings it names (`asSort`).
5. **An instance is named from what it is an instance of.**
   The reason for a type that holds itself named it from the user's types, in which an instance is not, and said `?`.
   It now says the declared name and the sorts of the arguments (`Loop OF NUMBER`, `Loop OF (MAYBE OF BOOLEAN)`): `parametric-loop.l4`.
6. **A chain of locals of a pending sort is as long as the chain (decided by Claude 2026-12-19, pending Meng's review; a finding of a later adversarial pass, which found it in the first version of item 4).**
   With the value written at each use, a chain of locals in which each is an IF of the one before, used twice, and a `NOTHING` doubled in size at each local, and a rewrite of the value by the use that told its type walked it as a tree (`refuse-local-chain.l4`).
   Measured by a reviewer on 2026-12-19: 14 locals was proved in 0.97 s of CPU time, 16 was `unknown`, too large to send to a solver, 18 took 2.0 s and 469 MB, and 20 took 7.9 s and 2.16 GB.
   The value is now bound by name, as the value of any local is, and `asSort` rewrites the value of the term and the value of each binding it names, directly or through another, each binding once.
   The check of the size of a script now comes before the scan for a leftover pending symbol, because it stops counting at its limit and the scan does not.
   Measured by the builder on 2026-12-19, as the peak resident size of the process (`/usr/bin/time -l`): 18 locals, before, `unknown` (too large to send to a solver), 1.94 s of CPU time and 577 MiB; after, `proved`, 0.13 s and 68 MiB; the four claims of `refuse-local-chain.l4` (14, 20 and 30 locals proved, and 20 with no premise `unknown` at the refusal), 0.49 s and 75 MiB, scripts of 4,623, 6,303, 9,103 and 6,280 characters.
   A test runs the file in a heap capped at 300 MB, so that a version that doubles at each local stops at once.

**Amendment 2026-12-19 ("`l4 coverage` reads dates") to item 7 of the amendment of 2026-12-17, and to the paragraph before item 1 of the amendment of 2026-12-18 (decided by Claude 2026-12-19, pending Meng's review): `l4 coverage` reads dates.**

1. **What Meng asked for, and what is assumed, not ruled.**
   Requested on 2026-12-19, when Meng typed in the GM session the word whose action is: coverage reading dates and then day numbers as two PRs, the Catala witness gate not included, each with an adversarial pass, an independent review, the full gate and differential tests against the evaluator over dates.
   This change is the first of the two.
   The four defaults are assumed and not ruled: (a) a witness date prints as `DATE_FROM_DMY OF d, m, y`, as `l4 prove` prints a counterexample, and not as the library's `YMD`; (b) year 0 stays among the first candidates (`dateOrder` offers 29 February 2000 and 1 January of year 0 first, as `l4 prove` wants); (c) `DATE_FROM_DMY` does not join the Catala fragment; (d) the exit status of `l4 coverage` is whatever the report's own rule gives once a date is read, and no status is new.
2. **What was built.**
   `lowerAtoms` is asked which dates it may read (`AtomDates`): `AtomsReadDates` for `l4 coverage` and `AtomsRefuseDates` for the Catala witness gate (`ceReadDates` in `CoverEnv`).
   `lsNoDates` (a DATE and `DATE_FROM_DMY`, `DATE_DAY`, `DATE_MONTH`, `DATE_YEAR` are refused by name) is set only for the gate; a second flag, `lsNoDays`, is set for both, and refuses `DATE_SERIAL` and `DATE_FROM_SERIAL` by name and reads the library's `Date` as it is written, so that it is refused at `DATE_FROM_SERIAL`.
   (Replaced on 2026-12-20: `lsNoDays` is set for the gate only, see the amendment "`l4 coverage` reads day numbers", item 2.)
   The built-ins that read the clock, text, the ledger or another time (`dateRefusals`) are refused by name wherever `lsAtoms` is set, as they were.
   Where a date is reached the lowering is made twice, as `lowerAsking` makes it, so that a FLOOR and a MODULO by a literal that come before the first date are written in the Ints; `wfPlan` refuses a DATE inside a type that contains itself; `wellFormed` asserts that every date the solver may choose is a real one; and the dates the rules write (`lsDateLits`) are what the sampler draws from (`obDates`).
   The facts of day numbers (`dayFacts`) are not stated, because no day number is read: a test pins that a script of `l4 coverage` holds none of `l4.serialI`, `l4.serial`, `l4.civil`, `l4.dfcI`, `l4.sdef`, `l4.cdef`, `l4.olemma` and `l4.dmy`.
   (Replaced on 2026-12-20 by the amendment "`l4 coverage` reads day numbers": a script of `l4 coverage` that reaches a day number declares them and states the facts; the test now pins that a script that reaches none holds none of them.)
3. **A finding of the first run, and its fix.**
   (Replaced on 2026-12-20: the refusal by name that this item describes (`ownOperators`, `peOwnOperators`, `readBackOperator`, `guardReadBack`, `refuseOwnOperator`, `lsReadBack`, `AtomForm`) was removed when `l4 coverage` came to read an operator back by identity; see the amendment of that date, below.
   What follows is what was built on 2026-12-19, kept as the record, and it is not the mechanism of the tree.)
   `l4 coverage` takes its cover points from the ladder diagram, which reads a comparison back as its operator (`carameliseNode`), so that the leaf of `d AT LEAST e` over two dates is a `Geq` of two DATEs and no longer the call of `daydate.l4`'s overload that `dayNumberOperands` recognises; it was refused as `arithmetic on a non-NUMBER`, and the decision fell to rung level.
   `compareOp` now orders two DATEs by year, month and day, as the evaluator's `BinOpGeq` and the others do on two `ValDate`, but only where no definition of that operator's name in the file or the modules it imports is harmful, as below.
   The checker's own form of the comparison, the call of the overload, which is what `l4 prove` lowers and what the rungs of `l4 coverage` are, was read already; the branch is reached by the leaves only.
   (Decided by Claude 2026-12-19, pending Meng's review: the branch is not limited to `lowerAtoms`.)
   The reading back forgets which overload the checker chose, by the raw name alone, so a file that does not import `daydate` and defines its own `__GEQ__` over two dates (comparing the years alone, say) had `d AT LEAST e` read as the calendar's order: a combination that its own order realises was reported proved impossible, and a witness did not realise its bucket (found by an adversarial pass over the first version of this change; a decision that had been refused as `DATE` was covered, wrongly, with exit status 0).
   Two further adversarial passes found the same mechanism in other forms, so the fix is stated for the mechanism: where a script reads a date, a comparison or an equality that was read back as the built-in's node is refused, where the lowering reaches it, if the file defines something of that operator's name that is not harmless.
   The operators are all those that `carameliseNode` reads back by name (the keys of `builtinBinFunctions` and `builtinUnaryFunctions`): the orders `__GEQ__`, `__LEQ__`, `__LT__` and `__GT__`, `__EQUALS__`, the arithmetic `__PLUS__`, `__MINUS__`, `__TIMES__`, `__DIVIDE__` and `__MODULO__`, the connectives `__AND__`, `__OR__`, `__IMPLIES__` and `__NOT__`, and `__CONS__`.
   For an order or `__EQUALS__` the definition is judged as below; for each of the others only a defining occurrence that is not a top-level definition counts, since the checker rejects a top-level definition over numbers or truth values as ambiguous with the built-in, a top-level definition for anything else is lowered as the built-in's node and refused there (arithmetic on a non-NUMBER, a non-BOOLEAN condition), and the libraries define `__PLUS__` and `__MINUS__` over `DATE` and over `SET OF a`, and `__MINUS__` over `TIME`, at the top level; a top-level definition of any number of parameters is left alone.
   `ownOperators` (`peOwnOperators`, a field of `ProveEnv`, built once from the modules of the environment, the file and the modules it imports) names those of them for which the environment defines something that is not harmless.
   The types are read only where there is a table of them, the top-level definitions: a top-level definition of two parameters (the type parameters it takes, as in `GIVEN a IS A TYPE`, are not counted) is harmless if one of its two parameters has a declared type that is not a date and cannot be one (a number, a record, `MAYBE NUMBER`, `SET OF a`, a `TIME`), or, for an order, if its body is exactly the same comparison of the day numbers of its two parameters, in order, as the library's `Day a AT LEAST Day b` (the library's four, or a copy of one in the file); there is no such exception for `__EQUALS__`.
   A parameter with no declared type and a type that is not known may be a date; a synonym that takes no arguments counts by what it names (`DECLARE Money IS A NUMBER` and a synonym of a record cannot be one, a synonym of a `DATE` can); a synonym that takes arguments is taken to be possibly a date whatever it stands for (`Const OF DATE`, where `Const` is a `NUMBER`, counts, as do `Id NUMBER` and `Opt NUMBER`).
   Every other defining occurrence of an order or of `__EQUALS__` counts, whatever its type (so does a top-level rule of one parameter or of three), and so does one of any of the names that is not a top-level definition, because its types are not read: the modules are walked (`toList` over each `Module`, which gives every `Resolved` in it, and a `Def` of one of the names is a defining occurrence), so what form binds the name does not matter; a local of a `WHERE` or a `LET`, a function that a lambda or a `WHERE` binds, a rule of no parameters whose value is a function, a parameter and a pattern are each pinned in the tests, and a list of forms is not claimed to be complete.
   The refusal is one helper, `refuseOwnOperator`, reached through `guardReadBack` from `lowerExpr` for any expression that is a node of one of those operators (`readBackOperator`), and from the one place that matches such a node itself and lowers its sides without lowering it: the quotient inside `FLOOR` (`quotientByConstant`, in `lowerBuiltin`).
   So every node that reaches `lowerExpr` is covered, whatever its branch (two dates, the day numbers of two dates, two numbers, truth values), and so is the quotient inside `FLOOR`, by a whole number or by a name for one.
   A `NOT`, `AND`, `OR` or `IMPLIES` that the ladder draws as its structure is never lowered (the leaves below it are), so nothing is refused for it, and its leaves are read as written: a local `__NOT__` in a `WHERE`, with the body `DATE_DAY d EQUALS 31 AND NOT (DATE_MONTH d EQUALS 2)`, was covered at leaf level (`own-local-structure.l4`, which is refused by name since 2026-12-20).
   The bucket claims are about the leaves, and each answer the report prints is the evaluator's on the rule as written.
   The same local `NOT` inside a leaf is refused (`own-local-operators.l4`, the decision with a `LET`-bound `__NOT__`).
   The places in `L4.Prove.Lower`, besides `lowerNode` and `readBackOperator`, that match or build a node of those constructors were read for this.
   `quotientByConstant` matches the quotient, and its caller lowers the sides itself (the one place found that does).
   `ownOperators` matches the four orders in the body of a definition and lowers nothing.
   The table of built-in operators and the case of `NOT` in `lowerBuiltin` build a node and lower it through `lowerExpr`, and `exactValue` builds one to print a model value.
   `L4.Coverage.Rungs` matches `And` and `Not` in the written conditions to split them into rungs, and lowers nothing.
   A match added later that lowers the operands of such a node itself would not be covered; the third adversarial pass found the check missing from the branches for day numbers and from `EQUALS`, and the fourth the quotient inside `FLOOR`, and the enumeration is a reading of the module, not a proof.
   It refuses with ``out of fragment: this file defines its own `__GEQ__` `` (the name of the operator) where `lowerAtoms` is given the leaves of the ladder (`AtomsReadBack`) and the script reads a date (`lsDates`, which the second pass starts with where the first reached one).
   The rungs as the checker wrote them (`AtomsAsWritten`, the rung level of `l4 coverage`) are not refused for it, because in them a call is the call of the definition the checker chose, and a comparison node is the built-in's; a script that reaches no date is what it was.
   The first version of this check matched only the top-level definitions of two parameters, and a second adversarial pass found the other forms (a local of a `WHERE`, a function that a `LET` or a `WHERE` binds, a rule of no parameters whose value is a function).
   A third found that the check was made only in the branch for two DATE operands: a local order of numbers with the leaf `DATE_SERIAL d AT LEAST DATE_SERIAL e` or `Day d AT LEAST Day e` was read as the calendar's, and a local `__EQUALS__` over dates, or over numbers with `DATE_SERIAL d EQUALS DATE_SERIAL e`, as the built-in equality; each reported a combination proved impossible that the evaluator realises, with exit status 0 (the adversarial pass found that the build from before this branch refused a DATE in them, so the reach is new).
   On 2026-12-19 the decision was then covered by its conditions as written, which called the file's definition as it is, so the report said `AT RUNG LEVEL` with that reason and exited 3, or `NOT COVERED` with the name of what is refused (a local function, a function value, a polymorphic definition); the fixtures were `coverage-dates/own-order.l4` (since 2026-12-20 covered at leaf level, exit 0) (four decisions, one for each of the four operators, each in a file that defines all four orders of its own by the years alone), `own-order-forms.l4` (four decisions, one for each operator, with the order written as a local of a `WHERE`, as a function that a `LET` binds, as a top-level definition of no parameters whose value is a function, and as a function that a `WHERE` binds), `own-local-order.l4` (a local order of numbers with `DATE_SERIAL` in a `WHERE` and in a `LET`, and with `Day`) and `own-local-equality.l4` (a local equality of dates in a `WHERE` and in a `LET`, and of numbers with `DATE_SERIAL`); the evaluator shows that each order and equality differs from the calendar's at 1 January and 1 June 2000 or at 1 January 2000 and 2001.
   A file that imports `daydate` and defines an `__GEQ__` over a record is not affected (`own-order-unrelated.l4`), nor is one that imports the prelude, which defines the four orders over `MAYBE NUMBER` and `__EQUALS__` over `SET OF a`, `time` or `datetime`, which define the orders over `TIME` and `DATETIME`; the last case is pinned by `prelude-ladder.l4`, a date ladder and an equality of two dates in a file that imports the prelude and `daydate`, covered at leaf level with exit status 0, because 52 of the 61 files under `jl4/examples` that write `IS A DATE` import the prelude.
   As of 2026-12-19, the pin test of `lowerAtoms` has each of the five operators defined by the library's order of dates, the prelude, `time` and `datetime`, a record, a `DATE` and a `NUMBER`, a `NUMBER` and a `DATE`, a synonym of a `NUMBER` and a synonym of a record (read), and by a top-level rule of two dates, of two parameters with no declared type, of a type variable, of a synonym of a `DATE`, of a synonym applied to arguments (`Id NUMBER`, `Opt NUMBER`, `Const OF DATE`), a local of a `WHERE`, a function that a `LET` binds, a rule of no parameters whose value is a function, a function that a `WHERE` binds, a name that a lambda of another rule binds, a function-typed parameter of another rule, a parameter of another rule and a name that a pattern of another rule binds (refused), except that the checker rejects a top-level `__EQUALS__` over two dates, over untyped parameters, over a type variable, over a synonym of a `DATE` and as a function value as ambiguous with the built-in one, so they are not run for it.
   As of 2026-12-19, a second test has the leaf in each branch (two dates, the day numbers of two dates by `DATE_SERIAL` and by `Day`, two numbers where a date is read elsewhere, for each of `__GEQ__` and `__EQUALS__`) against a local definition, the same without it, the same as written, and a script that reaches no date.
   As of 2026-12-19, a third has a local `__PLUS__`, `__MINUS__`, `__TIMES__`, `__DIVIDE__`, `__MODULO__`, `__AND__`, `__OR__`, `__IMPLIES__` and `__NOT__` in a decision with a date input (refused with the operator's name, read without the local, not refused as written, and a script with no date unchanged), and a fourth has leaves of each of those operators but `__CONS__` (a list is refused whatever the file defines), with the order and the equality of two dates, in a file that imports each of the 24 libraries of `jl4-core/libraries` with `daydate` (read), and `daydate` with the prelude, so that the libraries' top-level definitions are left alone.
   Fixture `coverage-dates/own-local-operators.l4`: a local `__PLUS__` (`a TIMES 10`) in a `WHERE`, and a local `__AND__` (OR) and `__NOT__` (the identity) bound by a `LET`, each in a decision with a date input and each differing from the built-in reading at its own date, the sum at 1 January of year 1, the conjunction at 1 January of year 7 and the negation at 1 January of year 5 (no one date does for all three; `l4 run`); each is `NOT COVERED` with a named reason.
   `l4 prove` of the files that found them gives the same output before and after (they hold no `#ASSERT`, so it has nothing to prove in them).
   The scripts of `lowerAtoms` over the 2,137 decisions of item 5 are the same as before the check was widened to every operator, both as the checker wrote them and with every rung read back by `carameliseExpr`, and the same as the base's with dates refused; only a few of those scripts reach a date, so this compares little of what the check changes, and the tests above are what pins it.
   No file of `jl4/examples` defines a local of any of those names (`ok/overloaded.l4` defines `__PLUS__`, `__MINUS__`, `__TIMES__` and `__DIVIDE__` over a record at the top level, and `ok/connectives-indirect.l4` and `ok/section-given-import-connective-call.l4` name the connectives as values).
   How many files define one of the five names with a definition that is not the library's and may take two dates: none.
   Measured on 2026-12-19 by a search for `__(GEQ|LEQ|LT|GT)__` and for `__EQUALS__` in every `.l4` file of this worktree (2,442), of the Commons checkout (10,884), of the `.l4` files in our two private repositories: the definitions that are not the libraries' are in `jl4/examples/ok/overloaded.l4` and `jl4/examples/not-ok/tc/overloaded-ambiguous.l4` (four orders each, over a record `Vector`, the first among the files compared in item 5 and the second not, because it does not type-check), in `jl4/experiments/thailand-cosmetics/prelude.l4` (a copy of the prelude's four over `MAYBE NUMBER`) and in the fixtures of this change; there is none in Commons or in those two private repositories, `jl4/examples/not-ok/tc/set-equals-ambiguous.l4` names `__EQUALS__` in a comment only, and the search does not tell a definition from a call.
   (Decided by Claude 2026-12-19, pending Meng's review: a refusal by name, from the defining occurrences of the name at any depth, over reading the overload from the checker, which does not keep it in the tree; an occurrence whose types are not read makes the operator own, whatever its type; the refusal in each branch of the lowering of a comparison and of EQUALS where a date is read, though it also refuses a node that sits in the body of a rule that a read-back leaf calls and was not itself read back (the fourth adversarial pass ran a file of that shape and found it refused, and it is not in the tests here); the message names the operator, since a local order of numbers is not an order of dates.
   Also decided by Claude 2026-12-19, pending Meng's review: the test of the parameter types is kept for a top-level definition of two parameters, which a rule that counted every definition would have dropped, because the prelude defines the four orders over `MAYBE NUMBER` and `__EQUALS__` over `SET OF a`, and 52 of the 61 files under `jl4/examples` that write `IS A DATE` import the prelude, so every comparison of dates in them would have been refused.)
4. **What is read, and what is refused by name.**
   Read: the DATE sort (an input, a field of a record, an option of a choice, a rule's parameter or result), `DATE_FROM_DMY`, `DATE_DAY`, `DATE_MONTH`, `DATE_YEAR`, and the order and equality of two dates.
   (Replaced for the day numbers on 2026-12-20 by the amendment "`l4 coverage` reads day numbers": `DATE_SERIAL`, `DATE_FROM_SERIAL`, the library's `Date` and a date some days after another are read, and `YMD` is refused at its `REFUSE`.)
   Refused by name, with the words it had: `DATE_SERIAL` outside the comparison of two dates (the days between two dates reach it), `DATE_FROM_SERIAL` (the library's `Date` and `YMD` and a date some days after another reach it), `TODAY`, `RULES EFFECTIVE DATE`, `DATEVALUE` (named as `STRING` where the text is an input, as `a call to DATEVALUE` where it is a literal), `TIME` and `DATETIME`; a `REFUSE` is refused as the amendment of 2026-12-18 on a `REFUSE` in a reached rule left it, whatever its sort.
   `dates-day-numbers-coverage.l4`, `dates-coverage-from-serial.l4`, `dates-coverage-serial.l4` and `coverage-dates/refused.l4` run each.
   Where `l4 coverage` reached `DATE` first it now reaches the day number, so the reasons of two decisions of `dates-day-numbers-coverage.l4` changed: `is late` from `out of fragment: DATE` to `a call to DATE_SERIAL`, and `is a late day` (through `YMD`) from `out of fragment: DATE` to `a call to DATE_FROM_SERIAL`; `is a late number` read `DATE_SERIAL` before and still does.
5. **The Catala witness gate is what it was, for the 23 files below.**
   (For a file that defines its own operator the export changes since 2026-12-20: item 3 of the amendment of that date.)
   The standard output, standard error and exit status of `l4 export catala` were the same under the build before this change and under this one for 23 files: the 16 of `jl4/examples/catala/`, `dates-catala-gate.l4`, `dates-catala-gate-serial.l4`, the new `dates-catala-gate-order.l4` (a ladder over the order of a date against two dates written as `YMD`), and `refuse-coverage.l4`, `maybe-coverage.l4`, `parametric-coverage.l4` and `polymorphic-coverage.l4` (compared 2026-12-19).
   For 2,137 decisions of 453 files (`jl4/examples/catala/`, `coverage-report/` and `ok/`), the scripts that `lowerAtoms` writes for every combination of the truth values of the rungs, 136 of them lowered and the rest refused or skipped (no rungs, or more than six), were compared with the build before this change: those of `AtomsRefuseDates` are identical in every one, and those of `AtomsReadDates` in every one but 10, each of which reaches a date (measured on the final build of this change).
6. **What was measured against the evaluator.**
   The silent risk is a bucket reported proved impossible that some date realises, and nothing but the solver says so.
   `CliTest.CoverageDates` puts 13 rules of one date input and three or four conditions (the leap day of 1900, 2000, 1600, in year 0 and in the years -1 and -4, the leap rule as `MODULO` of the year, centuries, the order and the equality of two dates, the days of a month) to the evaluator at every date of a sample of 52 years (-4 to 4, and 1596 to 1604, 1896 to 1904, 1996 to 2004, 2010 to 2015, 2022 to 2026 and 2096 to 2100), 46 to 49 s for the 10 examples of `l4 coverage, over a DATE` as that group then was, most of it these 13 rules with their coverage runs (measured 2026-12-19, at a load of about 40), and requires that no bucket proved impossible is realised by any of those dates, that each witness, one the solver found as well (it is marked), realises its own bucket, and that every combination some date realises is a bucket reported witnessed.
   The same check, with every date from 1 January of the year 1 to 31 December 2100 and the years -4 to 0 (768,836 dates, folded by `l4 run`, about 28 s a rule), was run on 38 rules (20 shapes, among them the leap rule written as a call to a rule, 6 of them again as a `BRANCH`, and 12 chosen at random, seed 2, from a pool of 35 conditions): 261 buckets witnessed, 777 witnesses re-evaluated, 127 proved impossible, none undecided; none of the 127 is realised by any date, and each of the 777 witnesses has its own combination.
   That is a test of those rules, and not a proof for every rule.
   The check has teeth: with the 400 clause taken out of the leap rule of `dateDeclarations`, the sampled run reports the bucket of 29 February 1600 proved impossible, which is a silent error, and with the comparison of days made `<=` in `dateLtFn`, it reports an undecided bucket, which is a loud one; the tests of the script catch taking out `wellFormed`, the second pass, `obDates` and `wfPlan`.
   (The mutations of the next paragraph are of the refusal by name, which the amendment of 2026-12-20 removed; the mutations of that amendment are in its item 5.)
   Mutations of the refusal of an operator of the file's own were each run on the code as it stands and put back (2026-12-20), except the three omissions from `readBackOperator` named below, which were run before the `FLOOR` place was added (`readBackOperator` and the test of the other operators have not changed since); each fails a test.
   Leaving `guardReadBack` out of `lowerExpr` fails five `lowerAtoms` examples (the order of the file's own for each of four operators, the pin test, the test of the branches, the test of the other operators and the test of `FLOOR`) and five report examples (`own-order`, `own-order-forms`, `own-local-order`, `own-local-equality` and `own-local-operators`).
   Leaving it out of the `FLOOR` place fails the test of `FLOOR` and the report example `own-local-floor`.
   Dropping `lsDates` from the condition of `refuseOwnOperator` fails the test of the branches and the test of the other operators, in their cases with no date.
   Dropping `lsReadBack` fails the order test, the test of the branches and the test of the other operators.
   Leaving `__EQUALS__` out of the names fails the pin test and the test of the branches, and scanning only the five names fails the test of the other operators and the test of `FLOOR`.
   Counting a top-level definition of one of the other names fails the test of the libraries.
   Limiting the defining occurrences to top-level definitions fails the pin test, the test of the branches, the test of the other operators and the test of `FLOOR`.
   Leaving one operator out of `readBackOperator` (`__PLUS__`, `__NOT__`, `__IMPLIES__`) fails the test of the other operators (run before the `FLOOR` place was added; `readBackOperator` and that test have not changed since).
   Of the parameter types, treating every parameter as not a date fails the pin test and the test of the libraries, treating a parameter with no declared type as not a date fails the pin test, treating a type that is not known as not a date fails the pin test (its case of a type variable), treating every synonym as possibly a date fails the pin test, and counting a synonym that takes arguments by what it stands for fails the pin test.
7. **Eight decisions of the Ofek Hadash corpus (`2e897585`) that `l4 coverage` refused as `out of fragment: DATE`**, from six files, are now covered at leaf level, exit status 0, none undecided, in 7 to 39 s of wall time on a host at a load of about 40 (`--decision`): for example `the 2011 framework allocation on` has 4 cover points, 16 buckets, 8 witnessed and 8 proved impossible.
   The whole file `2011-01-12_framework-agreement_public-sector_tosefet-2011.l4` goes from 31 decisions covered, 12 of the 18 others refused as `DATE`, to 42 covered, none refused as `DATE`, 11 of those 12 covered and the twelfth refused as `MAYBE`; both exit 3, because decisions that read a `STRING`, a `MAYBE` or a `WHERE` are still refused; 76 s of wall time before and 118 s now, at the same load.
8. **What a rule author sees: the exit status (the fourth default).**
   A file that `l4 coverage` exited 3 for because a decision read a date now exits 0, 2 or 3 as its buckets say: 0 where every decision is then covered at leaf level (the fixtures `ladder`, `year-ladder`, `record`, `unread`, `two-dates` and `three-dates` of `coverage-dates/`), 3 where a decision is covered at rung level (`built-date`, whose first decision is) or not at all (`refuse`, `refused`), 2 where a bucket is undecided.
   A decision of 12 conditions is 4,096 buckets and one solver question for each that no candidate realises, bounded by `--timeout` for each: three such decisions took 43 to 48 s, with z3 4.16.0 at a load of about 40, to say 4,083, 4,084 and 4,011 impossible and none undecided (not in the suite).
9. **What was not measured.**
   z3 4.8.12, the solver of the Ubuntu 24.04 package that CI installs, was not available; the 10 examples of `l4 coverage, over a DATE` (the differential is one of them) pass under z3 4.8.9, 4.13.0 and 4.16.0, and the solver's witnesses are scrubbed from the goldens because the model it gives is its own (4.8.9, 4.13.0 and 4.16.0 gave three different dates for the same bucket of `three-dates.l4`).
   (Corrected 2026-12-22: CI installs z3 4.15.4, `etc/z3.pin`, and not the Ubuntu package.)
   Day numbers are not read by `l4 coverage`, so none of their scripts, and none of their timings, is in this change.
   (Replaced on 2026-12-20 by the amendment "`l4 coverage` reads day numbers".)
   The sentence of `--help`, of the report and of the documentation, "An input that no condition reads is tried at one value only (zero, for a number)", is false on the build before this change for a `BOOLEAN` (both values are among the witnesses, in either position among the inputs) and for a `NUMBER` (the numbers the rule mentions), and it is false for a date input whose position lets the other inputs leave room in the eight witnesses of a bucket.
   An input that no condition reads is not tried at a value of its own: the candidates are the product of the inputs' lists with the first input varying fastest (up to 4,096 combinations), and a bucket shows the first eight that realise it, so the unread input takes the values of its candidate list in the order of the inputs, as far as the other inputs leave room.
   It is the sentence that was ruled on after an example run, and it is left as it was, and so is the line of the report that prints it; a ruling on rewording it was owed (Meng ruled it on 2026-12-22, card R1: reworded).
10. **Limits found by the adversarial passes, not fixed here (decided by Claude 2026-12-19, pending Meng's review; the two limits of the guard check were filed as legalese/l4-ide#1126, the others below were not).**
    The first three are in the check that keeps a decision at rung level where a leaf raises at an input where its rung is decided without reaching it (`search`, in `L4.Cli.Coverage`), which is older than this change; reading dates makes them easy to meet, because `DATE_FROM_DMY` of anything computed raises at many inputs (the first of next month in December, 29 February of a year that has none, 31 April).
    First, the check compares, at each candidate input, the value of the rungs with the value of the leaves, and the rungs of a `BRANCH` (each `IF` condition is one) are evaluated as one list, which raises as a whole; so where any rung raises at a candidate the check is not made there: it misses a guard in one arm and a condition that raises in another, and a guard in one arm at an input where another arm raises, even where the guard and the condition that raises are in the same arm.
    Second, it looks at the candidate inputs only, and a date input has 19 fixed dates, the dates the rule writes and one day either side of each, so a guarded input that is none of them is not seen.
    Third, a rule's condition and its first `UNLESS` clause together with any that follow it are rungs of their own (the leaves come from one diagram of the rungs, and a proviso, `c UNLESS d`, and the `d` of `c AND NOT d` where that `AND` is the outermost one (`c` may be an `OR` or an `AND`, if it is in parentheses or on lines of its own: `a OR b AND NOT d` on one line groups as `a OR (b AND NOT d)` and is one rung) are peeled off as rungs, while `a AND b AND NOT d` written out is one rung, because it is grouped `a AND (b AND NOT d)`, and a second `UNLESS` qualifies the first and is not a rung of its own), so they are evaluated in the same list, and a guard in the condition at an input where the `UNLESS` clause raises is not seen either: ``DECIDE `not zero, unless big` x IF NOT (x EQUALS 0) UNLESS 10 DIVIDED BY x GREATER THAN 2`` is covered at leaf level, `T F` and `T T` are reported proved impossible, and the rule answers FALSE at 0, a candidate; the same with a date, `NOT (DATE_MONTH d EQUALS 12) UNLESS DATE_FROM_DMY 1 (DATE_MONTH d PLUS 1) (DATE_YEAR d) GREATER THAN d`, reports `F F`, `T F` and `T T` impossible, and answers FALSE on 31 December 2023 (each run on this build with `l4 coverage` and `l4 run`; the rungs of the three shapes with `UNLESS`, `c AND NOT d` and a plain `AND` were listed by `l4 coverage`, and only the first two split).
    In each case the input where the decision answers belongs to no combination, because another condition has no value there, and where no other input realises a combination in which the deciding condition holds, the report lists it as proved impossible; the number decisions of the base have the same two limits.
    (The next three paragraphs state the limit as it was on 2026-12-19; it is fixed, see the pointer after them.)
    Separately, and older than this change: the ladder diagram reads a call of any built-in operator back by its raw name, so a local definition of `__PLUS__`, `__MINUS__`, `__TIMES__`, `__DIVIDE__`, `__MODULO__`, `__AND__`, `__OR__`, `__IMPLIES__`, `__CONS__`, `__NOT__`, or of an order or `__EQUALS__`, is read as the built-in where no date is read.
    A local `__PLUS__` over numbers (`a TIMES 10`) with the leaf `x PLUS 1 GREATER THAN 5`, a local `__GEQ__` over numbers (`a LESS THAN b`) with the leaf `x AT LEAST 5`, and a local `__EQUALS__` over numbers (`a AT LEAST b`) with the leaf `x EQUALS 3` each report a combination proved impossible that the rule realises, at leaf level with exit status 0 (each run on this build; the adversarial pass found the same on the build from before this branch).
    This change refuses a read-back node of any of those names that the file defines in a form that is not harmless where a date is read and the lowering reaches it, and leaves the scripts that read no date as they were (decided by Claude 2026-12-19, pending Meng's review: not fixed for those; a fix would refuse the node wherever it is read, whatever the sort; legalese/l4-ide#1126 covers the guard limits, not this).
    (Fixed on 2026-12-20 for `l4 coverage`, and the decision of the paragraph above reversed: the diagram reads a call back as the operator only where the call is of the built-in, so a local definition of one of these names is a call whether or not a date is read, and is refused by name; the editor's coverage analysis still reads by spelling, see item 6 of the amendment of that date, below.
    The three limits of the check of `search`, above, are not changed by it.)
    A fix would ask the solver, for each combination reported impossible, whether some input makes the leaves that decide it true or false while another leaf is undefined, and would say so (a question over the definedness of the leaves), and would evaluate the arms of a `BRANCH` lazily, one rung at a time.
    Each of the three limits is now stated in `coverage.md`, in the header of `L4.Cli.Coverage` and, as an added sentence, in the `--help` footer.
    The footer's guard sentence ("A condition inside the result of an arm, or a condition that raises at an input where an earlier condition of its rung already decides it, is not a cover point; the second keeps the decision at rung level") and its sentence that the witnesses do not depend on the solver were left as ruled (TALLYSTICK item 6, CROSSWORD item 3(c)), and each is followed by an added sentence stating the limit.
    The other ruled sentences are left as they are as well: item 3(c) of the ruling of 2026-11-12 (21:59Z) on the standalone report in `specs/todo/CATALA-EXPORT-SPEC.md`, its restatement for the witness gate in the same file, and `doc/exports/catala.md`, which says the same of the gate, whose check is this one.
    A ruling was owed on whether the ruled sentences should be reworded (Meng ruled it on 2026-12-22, card R1: reworded).

**Amendment 2026-12-20 ("`l4 coverage` reads an operator back by identity") to the amendment of 2026-12-19 ("`l4 coverage` reads dates"), and to the limit that its item 10 names for decisions that read no date (decided by Claude 2026-12-20, pending Meng's review; legalese/l4-ide#1133): the ladder diagram reads a call back as an operator only where the call is of the built-in.**

1. **What was wrong, and what was asked for.**
   `l4 coverage` takes its cover points from the ladder diagram, which reads a call of any of 15 names (`builtinBinFunctions` and `builtinUnaryFunctions` in `L4.Desugar`) back as the built-in's node by the spelling of the callee (`carameliseNode`), whichever definition the checker resolved, and forgets which it was.
   The amendment of 2026-12-19 refused such a node by name where a date is read and the file defines something of that name (item 3 above), and left the same defect where no date is read (item 10, legalese/l4-ide#1133).
   Five adversarial passes over the first change each found the mechanism in another form, which is why the root was asked for: read the call by the definition the checker resolved, as `L4.Cycles.binary` already does for the countdown check, and only for `l4 coverage`.
   The measured consequence where no date is read: four decisions with a local `__GEQ__`, `__EQUALS__`, `__PLUS__` or `__DIVIDE__` (`coverage-dates/own-local-no-date.l4`) were covered at leaf level, exit status 0, with combinations reported proved impossible that the rule realises; at 3, 7, 1 and 125 each decision is TRUE where the built-in reading of the same conditions is FALSE (`l4 run`, 2026-12-20).
   Not ruled by Meng: the whole design below is assumed and labelled.
   The second commit, which removes the refusal by name, is the one to revert if that is not wanted: on the merged branch the revert conflicts in `L4/Prove/Lower.hs` and in the header of `own-order.l4` (`merge-tree` at the head of 2026-12-20) and is made by hand, and the documentation commit, which describes the tree after it, is put back by hand.
   The first commit cannot be reverted without the second: reverted alone, the revert conflicts in `Desugar.hs` and in the tests that later commits changed (`merge-tree`, 2026-12-20), and the tree would have neither the refusal by name nor the read-back by identity (by reading, not built).
2. **What was built, in three commits.**
   First, `L4.Desugar.carameliseNodeByUnique` and `carameliseExprByUnique` turn a call into the built-in's node only if the callee's unique is the built-in's, from the checker's own tables (`plusUnique`, `minusUnique`, `timesUnique`, `divideUnique`, `moduloUnique`, `ltUniques`, `leqUniques`, `gtUniques`, `geqUniques`, `andUnique`, `orUnique`, `impliesUnique`, `consUnique`, `equalsUnique`, `notUnique`).
   They are beside `carameliseNode` and `carameliseExpr`, which are unchanged (the recursion of `carameliseExpr` takes a record, `ReadBack`, which holds the node reader and whether an inert text keeps the context the checker gave it, item 8; with `carameliseNode` and no keeping it is the function it was), so the printer, the natural-language generator, the safety check and the editor's ladder read what they did.
   `LSP.L4.Viz.Ladder.VizConfig` has a field `readBackByIdentity`, off by default, set by `withReadBackByIdentity`, kept by `retargetVizConfig`, and `doVisualize` reads the decision's body, and the body of a call expansion, with the reader it names; `L4.Cli.Coverage` sets it.
   A leaf may now hold a call of a definition that is not the built-in, which `lowerAtoms` lowers as any call is: a top-level rule is inlined, a library's overload (the library's order of dates, for one) is lowered by its body, a local definition with parameters is refused by name (``the local definition `__GEQ__` takes parameters``), a call of a function that a `LET` binds is refused as ``a call to `__GEQ__` ``, and a function-typed parameter as `a function-typed value`; a library's overload at TIME is refused with the type (``the type `TIME` ``).
   Second, the refusal by name of the amendment of 2026-12-19 is removed (`ownOperators`, `peOwnOperators`, `readBackOperator`, `guardReadBack`, `refuseOwnOperator`, `lsReadBack`, `AtomForm` and the argument of `lowerAtoms` that took it), because every operator node that `lowerAtoms` meets is now the built-in's and it could only refuse that node because the file defines something of the same name.
   It was not dead: it fired in 28 of 641 files (the 184, the 453 and four fixtures, item 3), each time as a false alarm, so this commit changes reports and is the one to revert if the removal is not wanted; the documentation commit that follows it describes the tree after it.
   Third, the documentation, the comments, the `--help` footer's own added sentences, and this amendment.
3. **What the report does now.**
   A decision that defines a local of an operator's name and calls it is refused by that name whether or not it reads a date (`own-local-no-date.l4`, and 15 names, one decision each, without and with a date: `own-local-no-date-all.l4`, `own-local-date-all.l4`).
   A decision that calls the file's own top-level definition of an operator's name is covered at leaf level, by that definition's body, where it had been covered at rung level with a refusal: a file's own order of dates (`own-order.l4`: the four orders, comparing the years alone), its own `__CONS__` over numbers and its own `__NOT__` over dates (`own-top-level-calls.l4`).
   A `NOT`, `AND`, `OR` or `IMPLIES` that the file defines as a local, or binds with a `LET`, is a call, refused by name, where the built-in one is drawn as the structure of the decision (`own-local-structure.l4`, converted from "covered" to "refused"); one that the file defines at the top level is lowered by its body, as any rule of the file is, except in the shape `c AND NOT d` (item 6) (`own-top-level-calls.l4`: a `__NOT__` over dates).
   One case of a local call is not refused: the diagram keys a call of a local by the body it stands for, so where the same condition is written out earlier in the decision the two are one cover point and the call is not lowered on its own (a reviewer's probe, a decision whose local `__GEQ__` was the equality of two years and whose first leaf was that equality; sound, since it is one proposition).
   Compared with the build before the first commit, on 184 files (the reviewers' reproducers of the five passes and the fixtures of `coverage-dates/`), the first commit left 158 reports byte-identical and changed 26: 13 are a decision that defines a local of an operator's name and calls it, now refused by name where it was covered: 11 read no date in a condition (`d1d`, `d2d`, `d5` and `p1d` in two copies each, `p2f`, `p2g`, and `p3a` for one decision), and two read a date and had the local `NOT` drawn as the structure of the decision (`s15` and `own-local-structure`), 12 are covered at leaf level by the file's own definition (`a15`, `a17`, `a7`, `a7b`, `a8`, `c10a`, `p4a`, `p8a` to `p8e`), and one (`a2`) names the node it is now refused at, since the first node it met is not the one it was.
   At the head, on the same 184 files, 132 are byte-identical and 52 differ: the 26, and the 28 that the second commit changes (two of them, `a2` and `p3a`, are among the 26).
   On the 453 files of `jl4/examples/catala/`, `coverage-report/` and `ok/` (421 decisions listed in the reports) every report is byte-identical.
   Between the first and the second commit, on 641 files (the 184, the 453 and four fixtures that the first commit added), 28 reports differ, each a file that defines something of an operator's name beside a decision that reads two dates, now at leaf level.
   The Catala witness gate (`l4 export catala`: stdout, stderr and exit status) is identical to the build before this change for the 23 files of item 5 above, after the first commit and after the second.
   The gate shares the cover points, so it reads a file's own operator by identity too, and its output changes for a file that defines its own operator: a reviewer's probe, an `@export` decision that uses the file's own `__GEQ__` over a record, exports 307 lines on the build before this change and 443 on this one (2 conditions and 14 witness tests before, 3 and 22 now, checked by hand against the definition by the reviewer).
4. **What was checked against the evaluator.**
   The buckets a report calls witnessed are the evaluator's own; the claim that can be wrong is "proved impossible".
   Each bucket claimed impossible by a report that changed was checked.
   For the 28 files that differ between the first and the second commit, 29 decisions with date inputs were put to the evaluator on a grid of 24 dates for each input (576 pairs, the years 1999 to 2001), with the leaves as the report prints them, and no combination claimed impossible was realised; `own-top-level-calls.l4`, `c10a`, `p4a` and `a15` the same, 5 more decisions.
   Three decisions whose header the script does not read (a `BRANCH`, a `DECIDE`) and one with synonym inputs were checked by hand against the definitions, and so were the buckets claimed impossible in `a17`, `a7`, `a7b`, `a8` and `p8a` to `p8e`, which have a record or a number input.
   The full differential of the amendment of 2026-12-19 (item 6: 38 rules over every date of the years 1 to 2100 and -4 to 0, 768,836 dates) was run on the build of the first commit: 38 rules, 261 buckets witnessed, 777 witnesses re-evaluated, 127 proved impossible, none undecided, no problem, and the count of each of the 38 rules the same as in the earlier run; the sampled differential of `CliTest.CoverageDates` passes on the tree.
   The scripts that `lowerAtoms` writes are not changed for a leaf that holds only built-in operators, since `carameliseExprByUnique` is `carameliseExpr` on it, except for the context of an inert text (item 8) (`CarameliseByUniqueSpec` pins each of the 15 names both ways, and the reports of the 453 files above are identical).
5. **Mutations, each built, run and put back (2026-12-20).**
   (The counts in this item were measured on the tree of the second commit; `LadderReadBackSpec` has 9 examples now, `CarameliseByUniqueSpec` 35 (49 with the 14 of `lowerAtoms`, where this item says 44) and the report group more than 42.)
   Reading by spelling again, `carameliseNodeByUnique = carameliseNode`: 20 of 44 examples of `CarameliseByUniqueSpec` and the `lowerAtoms` group fail, 2 of 7 of `LadderReadBackSpec`, 11 of 42 report examples.
   Dropping `__MODULO__` from the table of uniques: one example fails, `reads __MODULO__ back as the built-in's node` (nothing else does: the built-in's call, left a call, is lowered as the node is, so this mutation is silent in the reports).
   `readBackByIdentity` on by default: three examples of `LadderReadBackSpec` fail (the editor's diagram would change), no report example does.
   `l4 coverage` not setting it: 11 of 42 report examples fail.
   `retargetVizConfig` forgetting it: one example of `LadderReadBackSpec` fails.
   `quotientByConstant` matching a call of any rule spelled `__DIVIDE__` (the earlier build reached this through the diagram's read-back by spelling, and not through this function, which it matched by the built-in's unique as now): one `lowerAtoms` example and one report example (`own-local-floor`) fail.
   A recognition of a call of a definition whose body compares the day numbers of its two parameters in order, read as the calendar's order through `compareOp`, was considered and not built, so there is nothing to mutate: the reports of `ladder`, `year-ladder`, `two-dates`, `three-dates`, `record` and `prelude-ladder` are byte-identical to the earlier build's with the library's overload lowered by its body, through `dayNumberOperands`.
   That is the six fixtures and not every rule over `daydate`: a solver-found witness can move for a rule that compares a date with the library's `__GT__` or `__GEQ__` (two of 42 rules of a reviewer's set, one bucket each; the status of every bucket is the same and each witness is the evaluator's).
   Goldens that do not match the build before the first commit: `own-local-structure`, `own-local-no-date`, `own-local-no-date-all`, `own-top-level-calls`, and from the later commits `own-order`, `rungs-own-connectives` and `inert-text-context`; `own-local-date-all` matched it (the earlier refusal by name caught those 15), and is a pin for the removal.
6. **What is left, and what was not measured.**
   The split of a decision's body into rungs still goes by the spelling of `__AND__` and `__NOT__` (`L4.Coverage.Rungs`: `asAnd`, `asNot`, `isBuiltinNamed`), which the Catala lowering shares and the check of the Catala witness gate reads; it was not changed.
   Shown on 2026-12-20, with a file's own `__AND__` that does not conjoin (true when either operand is) and an own `__NOT__` that is the identity, in decisions of the shape `c AND NOT d` (`rungsOf` splits a BOOLEAN body into a condition and provisos), run with `l4 coverage --all` and `l4 run`, and pinned by `coverage-dates/rungs-own-connectives.l4`: the forms in which such a definition can reach the split are these, and none is covered with a claim.
   A call of a top-level `__AND__` over truth values or over a type variable, of a rule with `AKA` of the name, or of a top-level `__NOT__` over a truth value, is rejected by the checker as ambiguous with the built-in (`check/ambiguous-identifier`), so it does not reach the split; a definition alone is accepted, and so is a lone `__AND__` over a truth value and a number, whose call is the built-in's.
   A function-typed parameter of the decision named `__AND__` is refused (`a function-typed value`).
   A local of a `WHERE` and a lambda of a `LET`, with and without a date in the condition, wrap the body, which `rungsOf` does not split (one rung), and the call is refused by name; the rule as written answers `c OR d` there (and `c OR d OR DATE_YEAR y EQUALS 2000` with the date), at each of the four pairs of truth values.
   A top-level definition over a date or over a record gives rungs that are the dates or the records, which are not BOOLEAN, and the decision is refused (`a ladder condition that is not BOOLEAN`), with and without a date in the decision.
   So what the split by spelling changes is, for the built-in's `AND` and `NOT`, nothing that was not intended (the conditions are the cover points), and for any other definition that the checker admits, whether the decision is covered at all, and then only by refusing it.
   Why a combination cannot be wrongly impossible through the split: a bucket is a combination of the truth values of the leaves, each lowered as written; "proved impossible" is the solver's claim about those leaves alone, and does not depend on how the body was cut into rungs, which only chooses which conditions are leaves; the answer printed for a witnessed bucket is the evaluator's on the rule as written.
   The one place where the rungs are used for a claim is the check in `search` that keeps a decision at rung level where a leaf raises where its rung is decided without reaching it, which is the check of the three limits of item 10 (legalese/l4-ide#1126) and is the same for the built-in's `AND`.
   Before this change the same probes gave a wrong printed claim: the `LET` form read the lambdas as the built-in's `AND` and `NOT` inside its one cover point (the whole `LET` expression, evaluated as the diagram had rewritten it), so the bucket it called FALSE had answers TRUE and FALSE (the rule answers TRUE at `c` FALSE and `d` TRUE, where the rewritten condition is FALSE); a build of the head before this change printed it, and this one refuses it.
   `L4.Viz.GuardedRows.exclusive` recognises a `LESS THAN` with an `AT LEAST` of the same operands as complements only as the built-in's nodes, so a `BRANCH` over two dates, whose comparisons are calls of the library's overloads, is drawn without that simplification, the second row keeping the negation of the first guard (`LadderReadBackSpec` pins `OR(AND(leaf,leaf),AND(leaf,leaf))` read by spelling and `OR(AND(leaf,leaf),AND(NOT(leaf),leaf,leaf))` read by identity, with the same distinct leaves in the same order); the report for such a `BRANCH` over two dates and over two numbers is the one the earlier build gave (`coverage-dates/branch-complements.l4`, compared 2026-12-20), and no report of the 641 files changed for it.
   The editor's coverage analysis (`LSP.L4.Analysis.Coverage`) reads its leaves by spelling (`skeletonOf` calls `carameliseExpr`) and refuses dates, so legalese/l4-ide#1133 is not fixed there (read from the code and its comment, not run).
   A text that is an operand of an `AND` or an `OR` keeps the context the checker gave it in the leaves of `l4 coverage` (item 8); the editor's analysis and the editor's ladder work it out from the tree, as before, and whether a text under a `NOT`, an `IMPLIES` or an `IF` condition (also inside a call's argument) is then read as the evaluator reads it was not examined there.
   The Catala lowering reads a file's own `__OR__` by its spelling (`lowerApp` looks the callee's name up in `builtinOp`; a reviewer's probe exports `if n then …` with `n` a number, which is not Catala), outside `l4 coverage`, the same before this change; it was not changed and is not fixed here (legalese/l4-ide#1142).
   The merge of two leaves into one cover point was tried against this change and found sound: the atom key names a callee by the path of its definition, or by its unique and the name of its module, and reads only locals through, so two leaves with the same text and a different callee are never one cover point (a reviewer's probes: a library's order beside a `LET` or a `WHERE` order that shadows it, both refused; an `AKA` of one rule, whose two calls are merged, which is right since they are one function; re-run 2026-12-20).
   The branch of `compareOp` that orders two DATEs by year, month and day is kept: a built-in comparison of two dates cannot come from the read-back by identity, and that nothing else reaches it is not shown.
   `etc/verify-branch.sh` was not run, z3 4.8.12 (the CI package) was not available, and the editor's ladder was checked by the ladder tests of `jl4-lsp` and the default of the new field, not drawn.
   (Corrected 2026-12-22: CI installs z3 4.15.4, `etc/z3.pin`, and not the Ubuntu package.)
7. **Decisions of this amendment, each by Claude 2026-12-20 and pending Meng's review (assumed, not ruled).**
   A new pair of functions beside `carameliseNode` and `carameliseExpr`, and not a change to them.
   A config field, off by default, and not a second ladder module.
   The removal of the refusal by name, in a commit of its own, though it was not dead.
   The `compareOp` branch for two dates kept.
   The calendar-shape recognition not built.
   The rung split by spelling left as it is.
   An inert text keeps the context the checker gave it in the read-back by identity, and in no other.
   The sentences ruled earlier (the two of the `--help` footer, "An input that no condition reads is tried at one value only (zero, for a number)") left as they were (Meng ruled on rewording them on 2026-12-22, card R1: reworded).

8. **The context of an inert text (found by a review of this change, decided by Claude 2026-12-20, pending Meng's review).**
   A text that is a direct operand of an `AND` or an `OR` is an inert element, and the checker gives it the context of that operator before it resolves the call (`setInertContext` in `L4.TypeCheck`: an `OR`'s text is FALSE, an `AND`'s is TRUE, and a `NOT`, an `IMPLIES` and the condition of an `IF` inherit it).
   The evaluator and `L4.Prove.Lower` read that context.
   The read-back overwrote it with the context it works out from the tree it builds, which is that of an operand of an `AND` or an `OR` and nothing else, so a text under a `NOT`, an `IMPLIES` or the condition of an `IF` inside a leaf, also where that is inside the argument of a call, was read as TRUE.
   Read by spelling, a file's own `__OR__` over a number and a truth value was read back as the built-in's `OR`, and its text got the right context by luck; read by identity the call stays a call, so `n OR "text"` was a cover point whose FALSE bucket was reported proved impossible, where the rule answers FALSE at 0 (`coverage-dates/inert-text-context.l4`).
   The same overwrite gave a wrong "proved impossible" for a text as the condition of an `IF` inside a comparison, and for the `NOT` of a text as the argument of a call, in files with built-in operators only, on the build before this change as well.
   `carameliseExprByUnique` now keeps the context the checker gave an inert text (`ReadBack`, `keepInertContext`); `carameliseExpr`, which the printer, the natural-language generator, the safety check and the editor's ladder use, gives it the context it works out, as it did.
   The report of the fixture calls impossible only combinations that the rule's answers show impossible (checked with `l4 run` for each decision), and `CarameliseByUniqueSpec` pins that the context is the same by both for a text directly under an `OR`, and that the checker's context is kept by identity and worked out by spelling for a text under a `NOT`, as an `IF` condition, under a `NOT` in the argument of a call under an `OR` or an `AND`, and under a `NOT` that is an operand of an `IMPLIES`.
   Not changed: the editor's analysis (`LSP.L4.Analysis.Coverage`) reads its leaves by spelling, so a text under a `NOT`, an `IMPLIES` or an `IF` condition inside one of its leaves (also inside a call's argument) still has no context there, as before.
   The other places where the read-back works out what the checker had decided were read: the context given to the operands of an `IMPLIES`, an `IF` condition, a `BRANCH` guard and a call is the same overwrite, and is cured here by the same keeping; the rest of `carameliseExprWithContext` and its helpers (a `WHERE`, a `LET`, patterns, named arguments, events, regulative forms) pass an expression and its context through as they find them.

**Amendment ("`l4 coverage` reads day numbers", written 2026-12-20) to the amendment of 2026-12-19 ("`l4 coverage` reads dates"), and to the paragraph before item 1 of the amendment of 2026-12-18 on day numbers (decided by Claude 2026-12-20, pending Meng's review): `l4 coverage` reads day numbers.**

This amendment is named by its quoted title, because two amendments are dated 2026-12-20.

1. **What was asked, and what is assumed, not ruled.**
   Requested on 2026-12-19, when Meng typed in the GM session the word whose action is: coverage reading dates and then day numbers as two PRs, the Catala witness gate not included, each with an adversarial pass, an independent review, the full gate and differential tests against the evaluator over dates.
   This change is the second of the two.
   Three defaults are assumed and not ruled: (a) a witness date prints as `DATE_FROM_DMY OF d, m, y`, and a number that the solver chooses prints as a number (`n = 730849.5`); (b) the exit status of `l4 coverage` is the report's own rule (a decision with an undecided bucket gives 2, one not covered or covered at rung level gives 3); (c) a month that the solver chooses and the evaluator cannot count to is reported with the words it already has, and is not relabelled (item 7).
2. **What was built.**
   `lowerAtoms` sets `lsNoDays` from the same flag as `lsNoDates` (`lsNoDays = dates == AtomsRefuseDates`), so `AtomsReadDates` reads a day number and `AtomsRefuseDates` refuses it by name as it did.
   Where a day number is reached, the second pass of the lowering starts with `lsDays` as the first pass left it, as `lowerAsking` does, so that a comparison of two dates lowered before the first day number states `olemma`, and the script asserts the facts recorded at each use (`dayFacts st`, after `wellFormed st`), in `asScript` and in `asUnguarded`.
   `dayNumberDeclarations`, `dayFacts`, `recordFact`, `libraryDate`, `dayNumberOperands` and `compareOp` are the code that `l4 prove` runs, and none of them changed.
   A script of `l4 coverage` that reaches no day number holds none of the symbols that `dayNumberDeclarations` declares (the test of item 2 of the amendment of 2026-12-19 still pins that for a decision of dates alone).
   (Decided by Claude 2026-12-20, pending Meng's review: the flag `AtomDates` keeps its two constructors, over a third for a DATE without day numbers, which no caller would ask; the comment of each constructor and the header of `Lower.hs` say what it reads.)
3. **What is read, and which form is a node of the built-in's and which a call.**
   Read: `DATE_SERIAL` and `DATE_FROM_SERIAL` wherever they stand, the library's `Date` of a day, a month and a year (`libraryDate`, in closed form, which rolls a day or a month outside the month on, a month below 1 back into the year before), and a rule built on them where nothing else in the rule is refused.
   `DATE_SERIAL` and `DATE_FROM_SERIAL` are calls of the built-ins and are lowered by unique in `lowerBuiltin`; they are not among the 15 names that the diagram reads back as nodes.
   A date some days after another or before it, a number of days after a date, and the days between two dates (`__PLUS__` and `__MINUS__` at a date and a number, a number and a date, two dates), and the order of two dates (`__GEQ__`, `__LEQ__`, `__LT__` and `__GT__` at two dates), are calls of the overloads of `daydate.l4`, whose unique is not the built-in's, so the diagram leaves each a call and it is lowered by its body (the script of a decision with `d PLUS n`, `n PLUS d`, `d MINUS n`, `d MINUS e` and `Day d` defines `|l4_____PLUS____|` and `|l4_____MINUS____|`, each at two overloads, and `|l4_Day|` and `|l4_Date|`, as functions; checked 2026-12-20).
   The body of the library's order is `Day a AT LEAST Day b`, a node of the built-in's order over two calls of `Day`, which `dayNumberOperands` reads as the order of the two dates with no day number, and, where a day number is reached elsewhere, with `olemma`.
   A sum, difference or remainder of a day number and a number (`DATE_SERIAL d PLUS 5`, `DATE_SERIAL d MODULO 7`) is a node of the built-in's, over a call of `DATE_SERIAL`.
   The library's `add months` calls `DATE_FROM_DMY` and not a day number, and the script of a decision that calls it holds no symbol of one (checked 2026-12-20).
   A file that defines one of those operators itself, at the same types, has the definition called and lowered by its body when it is a top-level rule, and refused by name when it is a local that takes parameters (``out of fragment: the local definition `__PLUS__` takes parameters``) or a function that a `LET` binds (``out of fragment: a call to `__PLUS__` ``): `own-plus-days.l4` has the file's `__PLUS__` of a date and a number add one day more than it is asked, with no import of the library.
   The report of that fixture calls the combination `(T, T, T)` impossible, which the library's `__PLUS__` realises (31 December 2023 and one day), and the differential of item 4 (the cases `own-plus` and `own-plus-year`, which give the oracle the same definition) agrees with the evaluator on them.
4. **Soundness: the evidence.**
   The silent risk is a bucket reported proved impossible that an input realises, and nothing but the solver says so.
   **The differential test against the evaluator** is the one of the amendment of 2026-12-19, extended: for a decision of one or two inputs (a DATE, a NUMBER, both, or two DATEs) and two to four conditions, `l4 run` folds a `mask` of the conditions over a sweep, and the report must give no bucket proved impossible that the sweep realises, at each witness the combination of its bucket, and each combination the sweep realises as a bucket reported witnessed (an undecided bucket is reported separately: it is loud, and it is not a wrong answer).
   The sweeps are every date of the years 1 to 2100 and -4 to 0 (768,836 dates, folded in chunks of 50 years) for a decision of one date; 148 anchor dates (the 1st and 31st of January, the 28th of February, the 1st of March and the 31st of December of each of 28 years chosen about the centuries, year 0 and the negative years, and the 29th of February where there is one) each with every whole number of days from -400 to 400 for a date and a number; every pair of anchors (the 148, or 31 of them for three of the four decisions) for two dates; runs of day numbers about 12 boundary dates, or of months, days or years in whole or half numbers about the places where the library's `Date` rolls on, for a number; and months from -30 to 30 in halves after the ends of months for `add months`.
   Run on 2026-12-20 on the final build with the script `difftest3.py`, which is held outside the repository (an extension of the check that item 6 of the amendment of 2026-12-19 describes), two processes at a time, with z3 4.16.0: 103 decisions, 1,168 buckets (739 witnessed, 405 proved impossible, 24 undecided), 2,332 witnesses re-evaluated, and 0 problems: no bucket proved impossible that any input of its sweep realises, every witness at its own bucket, every realised combination witnessed or undecided.
   By batch: 33 decisions of numbers, anchors and pairs, 440 buckets (277, 161, 2); 46 decisions of one date over every date, 504 buckets (312, 179, 13); 12 random mixes from a pool of 28 conditions (seed 4), 120 buckets (77, 34, 9); and 12 more (seed 3), 104 buckets (73, 31, 0).
   Six of the date decisions were also run as a `BRANCH` (96 buckets with their `AND` forms, 0 problems).
   Fourteen of the 103 have an undecided bucket (item 7); none has a bucket that is wrong.
   The cost, at a load of 3 to 15 with other jobs on the host, was 13 to 163 s of the evaluator for a decision of one date over every date (20 to 40 s on average over a batch), 0.6 to 5 s for the others, and 0.1 to 60 s of `l4 coverage` for each decision (the long ones are the undecided buckets, each held to its 10 s).
   **In the suite**, `CliTest.CoverageDayNumbers` runs 19 decisions at a sample (the years about each leap day and century, and a subset of the anchors): 240 buckets (143 witnessed, 97 proved impossible), 520 witnesses re-evaluated; with the eight goldens and the pins of items 3 and 7 the group of 11 examples took 53 to 56 s on nye with z3 4.16.0 at a load of 3 to 4 (the differential about 30 s of it, and the pin of item 7 about 19 s).
   **Mutations**, each built, run on the targeted groups (the 14 CLI examples that read a day number, the 18 `lowerAtoms` examples of `jl4-core`, and 18 of the decisions above at a sample) and put back, with `Lower.hs` compared with the saved copy afterwards:
   - Reverting to the build before this change (`lsNoDays` always set, no second-pass `lsDays`, no `dayFacts`): the CLI groups fail 14 of 14 and the core group 4 of 18.
   - Dropping the `cdef` fact that `DATE_FROM_SERIAL` states: the CLI groups fail 4 of 14, the core group 1 of 18, and the differential reports undecided buckets in 7 of 18 decisions and none wrong (a missing fact gives a spurious `sat`, which the replay refuses).
   - Breaking the leap clause of the closed form (`(ite (and (> m 2) (|l4.leap| y)) 1 0)` made `0`): the differential reports a bucket proved impossible that a date realises in 4 of 18 decisions (the silent direction), the CLI groups fail 5 of 14, and the core group fails none, because nothing in it states the closed form.
   - Not asserting `dayFacts`: the CLI groups fail 12 of 14, the core group 3 of 18, and the differential reports undecided buckets in 16 of 18 decisions and none wrong.
   - Dropping `olemma` where `dayNumberOperands` reads two dates and where `compareOp` reads two DATE operands: the core group fails 2 of 18 and the CLI groups and the differential nothing, so at z3 4.16.0 `olemma` is a help to the solver that the reports do not show, and is pinned by its script.
   - Dropping it only where `compareOp` reads two DATE operands: the core example of a hand-made `Geq` node over two dates fails (1 of 18) and nothing else does, because the checker never gives the built-in's order two dates, so only a hand-made node reaches that branch.
   - Giving the second pass no `lsDays`: the core group fails 2 of 18 and nothing else does.
5. **Failing before.**
   The 14 CLI examples above were run against the binary of the build before this change (`L4_BIN`): 14 fail.
   (`one-date-two-paths.l4`, whose first three conditions read no day number, passed on the base until a fourth, `DATE_SERIAL d MODULO 7 EQUALS 0`, was added to it.)
   The three assertions that compared output with a literal `\n` and did not drop `\r` are rewritten with `filter (/= '\r')`, as `CliTest.Catala` does.
6. **Identical where nothing was to change.**
   Of 2,164 decisions of the 433 of 457 files (`jl4/examples/catala/`, `coverage-report/` and `ok/`) that type-check in the harness, 245 are lowered or refused by `lowerAtoms` (under `AtomsReadDates` 147 lowered and 98 refused, under `AtomsRefuseDates` 146 and 99), and the rest are skipped (no rungs, more than six, or a `GIVEN` with no type); for those 245 the scripts that it writes for every combination of the rungs, as written and read back by identity, were compared: under `AtomsRefuseDates`, the reading of the Catala witness gate and of the editor's analysis, they are byte for byte those of the build before this change on every one; under `AtomsReadDates` they are the same on all but three decisions of one file, whose refusal named `DATE_SERIAL` first and now names `TODAY` (the first reason found changed).
   The standard output, standard error and exit status of `l4 export catala` were the same under the build before and under this one for 23 files: the 16 of `jl4/examples/catala/`, `dates-catala-gate.l4`, `dates-catala-gate-serial.l4`, `dates-catala-gate-order.l4`, `refuse-coverage.l4`, `maybe-coverage.l4`, `parametric-coverage.l4` and `polymorphic-coverage.l4`.
   `LSP.L4.Analysis.Coverage` calls `lowerAtoms` with `AtomsRefuseDates` and compiles unchanged.
7. **What is still refused, what is slow, and a mislabel.**
   Still refused: `dateRefusals` (the clock, text read as a date, the ledger's questions and the forms of other times) and the sorts `TIME` and `DATETIME`, by name; and a `REFUSE`, which the library's `YMD` has.
   `l4 coverage` says `out of fragment: this kind of expression` for `YMD`; `YMD` was expected to be read too, which the code does not do, because a `REFUSE` is refused wherever `lsAtoms` is set, which the amendment of 2026-12-18 on a `REFUSE` kept for `l4 coverage` (decided by Claude 2026-12-20, pending Meng's review: left refused, since lifting it is a separate decision; `coverage-dates/refused.l4` keeps `ymd`).
   The sampler offers the dates that a rule writes as `DATE_FROM_DMY` of three whole numbers, and not one that the library's `Date` makes: a ladder written with `Date 1 1 2020` has no candidate at the boundary, and the combination at the boundary is found at another date, by the solver (`date-boundary.l4`, beside the same ladder written as `DATE_FROM_DMY`, whose witnesses are at the boundary).
   A month of the library's `Date` from about 500,000 is where the evaluator stops, at its recursion depth of 1,000,000: the replay of a solver's witness reads that stop as no answer, and the report says `UNDECIDED: the solver's witness for a combination does not realise it in L4 (an encoding defect)`, where `l4 prove` counts it as a limit (`isDepthStop`).
   Corrected 2026-12-22: this item first said "beyond about a million", which was the depth and not the month; the adversarial round of 2026-12-22 found the stop at about half that, and `l4 run` on `DATE_MONTH (Date 1 <m> 2020)`, one `#EVAL` at a time with `--eval-timeout 60` and `--max-eval-memory-mb 1000000`, which did not bind, gave a value at m = 498750 and a stack overflow at m = 499999 (measured 2026-12-22 at a load of 36 to 48: 20 s and 23 s, each at 1.6 GB resident), so the stop lies between them, and the two fit a depth of about two for each month; the round also found values at 200000, 333333, 333334, 450000, 480000, 495000 and 497500 and stack overflows at 500000 and 737798.
   With `--max-eval-memory-mb 3000` both points stopped at the flag and with 20000 the first did, since the flag counts every byte allocated and not what is kept.
   The month that `beyond-a-million-months.l4` needs, more than a million months from 2020, is beyond the stop, so the fixture stands as it is.
   Reproduced on 2026-12-20 with z3 4.16.0, 4.13.0 and 4.8.9 (`beyond-a-million-months.l4`, 18.6 s with each) and pinned by `CliTest.CoverageDayNumbers`; not changed, because `isLimitStop` is read by `l4 coverage`, `l4 prove`, `l4 trace` and `l4 explore`, and changing the replay of a witness in `l4 coverage` is more than a line (decided by Claude 2026-12-20, pending Meng's review).
   Changed 2026-12-22 by item 10: at the default step bound the replay goes over the step bound first and the report names `--max-steps`; with `--max-steps none` the report is the one above, and the test pins both.
   Slow shapes seen, reported undecided (`timeout after 10s`) and never wrong, and kept out of the fixtures: the month of the day after a 29th of February, in a decision that also asks that the date is in February (`d PLUS 1`), and the 1st of a month other than March whose previous day is the 29th (`d MINUS 1`, in a decision that also asks about the month); a date less 365 days compared by its day of the month; the library's `Date` rolled from the 31st by a month added, in a rule of the file; a `CONSIDER` on the month of a date plus 31 days; the month of the library's `Date 29 2 n` where `n` is a year; the year of a date made from a number and the month of the library's `Date` at the same number, in one decision; and a decision of 12 conditions that mixes a day number with the library's `Date` of the same input, which had not finished when it was stopped at 590 s.
   A decision of 12 conditions that are thresholds on day numbers, on dates plus days and on days between two dates took 132 s with z3 4.16.0 at a load of about 3 when it started, and gave 46 witnessed, 4,043 proved impossible and 7 undecided buckets (it is not a fixture).
8. **Real decisions.**
   34 decisions of third-party encodings held outside the repository (a statute on workers' compensation and a corpus of collective agreements and circulars), 31 of which the build before this change refused at `DATE_SERIAL` or `DATE_FROM_SERIAL`, were run with `l4 coverage --decision` under `timeout 120`, two at a time: with this change all 34 are covered at leaf level, exit status 0, none undecided, each in 0 to 5 s (the base: 3 covered, 31 not covered).
   The reports of 4 of the 34 call a combination impossible (2 of 8 combinations, 1 of 4, 8 of 16 and 244 of 256), and the two smallest, which were read by hand, follow from the conditions.
   Run whole, one workers'-compensation file took 47 s under both builds, and 32 of its decisions are covered where 30 were; a circular took 4 s under both, and 8 of its decisions are covered where 4 were, with exit status 0 where it was 3.
9. **What was not measured.**
   z3 4.15.4, the solver that CI installs (`etc/z3.pin`), was not run here: the nine fixtures (the eight reports and the one with a file's own operator) give the same reports under z3 4.16.0 (at a timeout of 2 s and of 10 s), 4.13.0 and 4.8.9, each in 3 s or less, and the witnesses that the solver found are scrubbed from the goldens.
   `etc/verify-branch.sh`, `./doc/test-docs.sh`, `jl4-test`, years beyond 2100 and below -4, and the editor's analysis in a live editor were not run here.
   A limit that `--timeout` does not bound: the evaluator, which replays the candidates, counts the months of the library's `Date` one at a time for each candidate month, and its time and memory limits, `--eval-timeout` and `--max-eval-memory-mb`, are off unless given (the defaults of `--max-steps` and `--max-open` did not stop the first run below before it was killed).
   Measured by the adversarial round of 2026-12-22 on a reproducer held outside the repository, a decision of ``Date 1 `start month` `start year` AT LEAST DATE_FROM_DMY 1 1 2020`` and `salary GREATER THAN 1000000`, with the month, the year and the salary as inputs: killed at 120.5 s and 2.3 GB, where the build before this change refused it in 1.0 s; with 1000 for 1000000, 18.5 s; with the month fixed at 1, 2.4 s.
   The round measured a similar decision, `DATE_MONTH (Date 1 m 2020) EQUALS 2` and `amount GREATER THAN N`, killed at 120.5 s and 2.3 GB for N = 500000 and at 120.6 s and 479 MB for N = 100000, and finished in 28.3 s for N = 20000.
   Re-run on 2026-12-22, one `l4` at a time, under limits and `timeout`, z3 4.16.0, at a load of 34 to 38: with `--eval-timeout 5` the reproducer stopped in 6.0 s at 520 MB resident with `NOT COVERED: the evaluator stopped at a limit at an input it tried`, naming `--eval-timeout`; with `--eval-timeout 5 --max-eval-memory-mb 3000` it stopped in 2.5 s at 186 MB resident, naming `--max-eval-memory-mb`.
   With 10 for 1000000 and the year 2020 left, `--eval-timeout 5` alone gave a covered decision in 34 s at 104 MB resident, and `--eval-timeout 5 --max-eval-memory-mb 3000` stopped it in 1.5 s, so the memory flag, which counts what is allocated, stops a run that finishes without it.
   With every number 10 or less (5 for 2020) the decision was covered in 0.8 s, so a year is enough to make a month input slow; the 1000000 beside it made the round's run last past 120 s, at a different load; with the month fixed at 1 and 1000000 left, 0.6 s.
   One evaluation of `DATE_MONTH (Date 1 498750 2020)` took 20 s and 1.6 GB resident under `l4 run`.
   Not changed in the change that wrote the lines above (decided by Claude 2026-12-22, pending Meng's review): the evaluator's time and memory limits are off by default (`l4 coverage --help`), the candidates' numbers are chosen per sort and not per input (`sampleValues` in `jl4/app/L4/Cli/Coverage.hs`, called once for each free variable with its sort), and the default run is silent until it ends, where a flag stops it and the report names that flag; whether `l4 coverage` should default these limits, or bound the candidates for a month input, was open.
   Settled for the step count by item 10, below, on the same day; the time and memory limits are as they were.
   16 examples of `jl4-lsp-test` (all in `AnalysisRequests`) failed on this host in the run made before `unstable` was merged into the branch, and one of them also failed with the `l4` build before this change; the cause was not found.
10. **A step bound on the candidates, and a probe for the values that go over it (legalese/l4-ide#1173; decided by Claude 2026-12-22, pending Meng's review).**
    `l4 coverage` does not try a candidate that goes over `--max-steps` steps on its own, 100000 unless the flag says otherwise, and `--max-steps none` takes the bound away; 100000 is the figure at which the reproducer below finishes in about 13 s, as it does at 50000.
    It is a step count and not a time or an amount of memory, so that a report does not depend on the load of the machine; `--eval-timeout` and `--max-eval-memory-mb` are as they were, and the other commands keep the evaluator's default of 10,000,000 (the `--help` of `run`, `prove`, `explore`, `trace`, `lts`, `batch`, `verify`, `export`, `export catala` and `check` has the same words as before).
    A batch of candidates had k times the bound for k of them, so that a decision whose every candidate takes fewer steps than the bound never falls back to evaluating them one by one; a candidate over the bound on its own is not tried.
    A candidate in a batch that stayed within k times the bound was tried, whatever it took by itself (the free ride that the adversarial round found, round 8: item 11 gives a batch the bound for all of its candidates together, which ends it).
    A value of an input at which one evaluation of the conditions, with every other input at its first sample value, goes over the bound is heavy (`heavyValues`), and every candidate that holds a heavy value is not tried, whatever the other inputs are.
    The probe is made for a decision of more than one input, and not where the candidates are no more than the points that it would try.
    Why a probe and not only a bound: the cost of the reproducer is the multiplication, one heavy month value times every year and salary candidate, each paid at the bound in each of its evaluations (a bound of 3000 steps alone took 80 s and 70 s of CPU with 486 candidates not tried, and one of 20000 was killed at 120 s), so a bound caps the cost of a candidate and not their number.
    A candidate that is not tried is left out of the evaluation of the leaves and of the rungs alike, so that it is not read as a condition that raises where the rung has a value (the guard of the leaf level, which sends a decision to rung level); the rungs are evaluated only at the candidates where a leaf raises, which is all the guard reads.
    A bucket that no tried candidate realises goes to the solver, and a solver's witness that goes over the bound leaves it UNDECIDED, with the step limit and `--max-steps` named (a witness's answer over the bound is item 11's A); a bucket is proved impossible only by the solver's `unsat`, never because a candidate was not tried (`CliTest.CoverageDayNumbers`, and a mutation that reports a bucket impossible where a candidate was not tried fails the tests).
    A stop of the evaluator that has no candidate to leave out (`--max-open`, and the time and memory limits, which stop the run) is as it was: the decision is NOT COVERED.
    The solver is asked at least once for every combination that no tried candidate realises (a second time where the encoding reads a record cautiously and the first answer is `unsat`), and `--timeout` bounds each question and not their total, so a decision with many conditions can take minutes in the solver whatever the step bound (F3 of item 11, before round 9: 6 conditions 19.8 s, 8 conditions killed at 200 s with 128 s of CPU, at a load of 6 to 10); the bound and the counts of item 12 act only on evaluations that go over the bound, and do not cap the evaluator's total (E1 of item 12).
    Where each stop arises in `Coverage.hs`: any evaluation (`evalExprFor`) reads a stop at the step count as over the bound and throws `LimitStopped` for the others; a batch that stops is tried one by one; a single evaluation over the bound is not tried; the answer at a witness and the replay of a solver's witness over the bound are undecided; `coverTarget` catches the rest.
    The report says it in one sentence, in the decision, in the coverage line and in the JSON (`candidatesNotTried`, in the decision and at the top, with `stepLimit` at the top), only where the count is above 0, so that a run that leaves none out has no such line or clause and no `candidatesNotTried` key (`stepLimit` is also at the top where only a witness was left out: item 12; the sentence had a last clause on the guard check, which item 11's B makes unreachable and removes).
    The decision in the JSON has `stopBudgetSpent`, true, where the search's count of item 11 C was spent, whether or not a candidate was left out for it; item 12 lists every key and says when it is there.
    Measured 2026-12-22 on the build before this change, `--max-steps N`, over the 136 of 635 files of the corpus (`jl4/examples/{catala,coverage-report,ok}`, the `coverage*` fixtures and `prove/dates-*`) in which a candidate is evaluated, a decision changing when it is NOT COVERED at a limit: 12 decisions at N = 3000, 11 at 10000, 9 from 30000 to 300000, 7 at 1,000,000 and 6 at 3,000,000.
    The largest N at which each finite decision still changes: the library-date fixture between 7000 and 10000, `rule-around-date.l4` between 10000 and 15000, `unknown-inputs-lifted.l4` between 20000 and 30000, `factorial.l4` between 300000 and 500000, `is even` of `ladder-helper-calls.l4` between 700000 and 1,000,000, and `beyond-a-million-months.l4` between 1,000,000 and 3,000,000.
    `fib.l4` (two decisions), `ends-because-basic.l4` (three) and `coverage/countdown.l4` (one) change at every N up to 3,000,000, and `countdown.l4` at the 10,000,000 default, which is a runaway recursion.
    So a figure ten times the largest N that changed a report cannot hold: it is at least 10,000,000, which is no bound.
    100000 keeps every finite decision of the corpus that is not a runaway as it is, the most that any of them needed being between 20000 and 30000 (`unknown-inputs-lifted.l4`), a margin of about 3, and cuts the runaways.
    With the new build at the default, the reports of 130 of the 136 files are the same as before after the solver's version and the witnesses that it found are taken out, and the 6 that differ are the runaways: `factorial`, `is even`, `fibNaive` and `fibHelper`, the three decisions of `ends-because-basic.l4`, `countdown` and `beyond a million months`; each becomes covered, with the bucket that needs the runaway candidate UNDECIDED and the step limit named (the answer at a witness, or the replay of a solver's witness, over the bound), in place of a bucket UNDECIDED because the candidate ran to the evaluator's depth stop (`factorial`, `is even`, `fibNaive`, `beyond a million months`) or a decision NOT COVERED at the 10,000,000 limit (`fibHelper`, the three of `ends-because-basic.l4`, `countdown`).
    Wall time over the corpus, two at a time at a load of about 9: the 6 runaway files took 132 s before and 13 s after, and the other 130 took 107 s before and 102 s after.
    The reproducer of #1173 (a month, a year and a salary as inputs, 1000000 in the condition on the salary), `l4 coverage --all` with no flag, at a load of about 8: 13.4 s real, 12.4 s of CPU, covered at leaf level, 4 witnessed, 243 of 729 candidates not tried; at `--max-steps 50000`, 11.3 s.
    Its CPU time at a load of about 70 (the split is of one run, not repeated): at 100000, probes 3.2 s for 3 heavy values, the leaves of the 486 other candidates 10.6 s, the rungs 0 s (no leaf raises), the answers at the witnesses and the solver 0.7 s, and no solver witness replay; at 50000, probes 1.7 s, leaves 10.9 s, answers 0.7 s.
    With 1000 for 1000000 (no candidate goes over the bound): 28.7 s before and 17.0 s after (at a load of about 9), the rungs no longer being evaluated; with the month fixed: 1.6 s before and 0.6 s after.
    Not measured: z3 4.15.4, which CI installs; any host but nye; `jl4-lsp-test`; the editor's own copy of the coverage code (`jl4-lsp/src/LSP/L4/Analysis/Coverage.hs`), which is unchanged and has no step bound.
    The exit status of `l4 coverage --max-steps 1` on `budgets/coverage-steps.l4` is 2 (every candidate not tried, both combinations UNDECIDED), where it was 3 (NOT COVERED); `CliTest.Budgets` pins the new one and the exit-status table of the page, which says 2 for at least one bucket undecided, is still true.
11. **Round 8 of the adversarial pass on item 10: a witness left out, the guard read at rung level, a budget of stops (legalese/l4-ide#1173; decided by Claude 2026-12-22, pending Meng's review; the narrower rule of B and the size of a batch in C are assumed, not ruled).**
    The round found no unsound claim, one regression and two escapes with no flag.
    A. A witness whose answer goes over the bound made the whole bucket UNDECIDED, though other witnesses of it were tried and answered within the bound (a decision with a heavy candidate that rode in its batch: 5 buckets UNDECIDED where the build before #1173 witnessed 6).
    Now the witness is left out of the bucket's list, the bucket is witnessed by the others, and it is undecided only where none is left, with a reason that says which of three cases it is (item 12, W2); the witness left out is not a candidate not tried and is not counted as one (`step-bound-left-out.l4`: `count down`, the answer at -1 never ends, the bucket where `n` is not 0 is witnessed by 1).
    B. The guard check, that no condition raises at an input where an earlier one of its rung decides it, is made at the candidates that are tried.
    A candidate that was left out may have been the one input where a later condition raises, and the leaf level then said that a combination was impossible which the decision answered (`step-bound-hidden-guard.l4`).
    Now, at leaf level, where a candidate was left out and some rung has a condition after its first that may raise, the decision is read at rung level, with a reason that says so, and exits 3.
    The rule asked for was "a rung of more than one condition"; it would read F1 of #1173 at rung level, since the rungs of a decision are only a proviso chain's conditions or the arms of a BRANCH, an IF or a CONSIDER (`L4.Coverage.Rungs.rungsOf`), and any other BOOLEAN body is one rung, so that F1, `A AND B`, is one rung of two conditions.
    So the rule is narrower (assumed, not ruled): the condition after the first must be one that may raise, which is anything but literals, the decision's inputs, AND, OR, NOT, comparisons, PLUS, MINUS and TIMES, and DIVIDED BY a numeric literal other than 0; a call, a date comparison included (it is a call of the library's order), a field access, a date function and MODULO may raise (MODULO was on the list until round 9: U1 of item 12).
    F1 and e2 stay at leaf level, and so did r1 until round 9, when its third condition, a MODULO, came off the list (item 12); g1, g2, g3 and pc1 go to rung level (pc1's later conditions are `DATE_MONTH (Date 1 b 2020) EQUALS 2` and the like, calls), as the build before #1173 read g1, g2 and g3.
    The rule depends on the order of the conditions, and is conservative: F1 with its two conditions swapped, the date comparison last, is read at rung level when candidates are left out (`step-bound-swapped.l4`), and a decision in which none is left out stays at leaf level whatever its conditions (`step-bound-range.l4`, a date range).
    The clause that the report printed, "so the check that no condition raises where an earlier one decides it was not made at them", is unreachable and is gone from the report, the `--help` and the page.
    C. A search of a decision counts the evaluations that went over the bound (a batch, a candidate on its own, the replay of a solver's witness; round 9 counts the probe's and the answers' apart, item 12), and after 8 it tries no more candidates, which are counted as not tried, and replays no more solver witnesses, the combinations being UNDECIDED with "not replayed" and the bound named, never proved impossible (a solver's `unsat` still is: it costs no evaluation).
    The answers at witnesses were counted with these and went on to 16, so that a bucket that a tried candidate realises was still witnessed after the 8th; round 9 gives them a count of their own, because heavy answers in some buckets used it up (W2 of item 12).
    `--max-steps none` has no budget, as before.
    A batch has the bound for all of its candidates together (it had k times it, up to 12.8M steps, 1.7 GB at the evaluator's depth stop) and at most 16 candidates (it was 128): a candidate that goes over the bound on its own cannot be in a batch that stays within it, so none rides free, a batch that fails costs one bound, and a batch of one is a single evaluation, which a solver witness's replay is, so that it is no longer run twice.
    The probe and every evaluation after the budget is spent are as item 10 says.
    Measured 2026-12-22, `l4 coverage --all` with no flag, `/usr/bin/time -l`, one `l4` at a time, z3 4.16.0, at a load of 6 to 10 (wall, CPU, peak resident): F1 14.8 s, 14.3 s, 282 MB (leaf level, 243 of 729 candidates not tried, exit 0, as before); F3 of 6 conditions (one month input, a condition that needs a month of at least 575,761, five cheap ones) 19.8 s, 19.1 s, 311 MB; e2 (the month is `periods TIMES months per period`) 6.0 s, 5.7 s, 213 MB; r1 5.0 s, 4.9 s, 304 MB; pc1 (four month inputs) 7.3 s, 7.2 s, 309 MB; g2 5.0 s, 4.8 s, 309 MB (rung level, exit 3); o2 11.0 s, 10.0 s, 304 MB; p1 6.0 s, 5.7 s, 311 MB (F3 of 6 conditions and r1 are read at rung level since round 9, item 12, and these are their figures at the leaf level).
    In the adversarial round, on the build before this change, F3 of 6 conditions took 82.9 s of wall time (83.7 s of CPU), e2 and pc1 were killed at 120 s (e2 at 1.3 GB), g2 took 1.7 GB and o2 1.6 GB (loads not named).
    F3 of 8 conditions was killed at 200 s (128 s of CPU) at a load of 6 to 10, and is not met: a combination that no tried candidate realises goes to z3 whether or not its witness is replayed (55 of the 64 combinations of F3 of 6 conditions: 19.1 s of CPU, against 0.9 s of user CPU with z3 replaced by a stub that answers nothing, where no witness is replayed either, so the difference is the solver's and the replays' together), and 8 conditions are 256 combinations, 128 of them with the first condition true; the budget stops the replays and the candidates, and not these calls.
    Not built, decided by Claude 2026-12-22, pending Meng's review: not asking the solver for such a combination once the budget is spent, which would make F3 of 8 conditions about 15 s and leave the combinations that z3 would have proved impossible after that UNDECIDED, with no way back but `--max-steps none`; the base build pays the solver too (its F3 of 3 conditions took 76 s, mostly in the evaluator).
    F3 of 6 conditions took 82.9 s in the adversarial round (load not named) and took 19.8 s at the end of round 8; item 12 says what it takes now.
    Over the 136 files of the corpus in which a candidate is evaluated, at the default: 130 give the reports of the build before #1173, and the 6 that differ are the runaways; `factorial`, `is even`, `countdown` of the coverage fixture, `fibNaive` and the three decisions of `ends-because-basic.l4` are now witnessed in both of their buckets (the answer at the runaway input is left out), `fibHelper` has its bucket F UNDECIDED with the step limit named, and `beyond a million months` is as item 10 says; item 10's account of which runaway buckets are UNDECIDED holds only for the last two.
    The CPU time of the 130 is 101 s, against 111 s for the commit before this one, one at a time, measured one after the other at a load of 10 to 54.
    No cheap example pins the size of a batch: with the allowance and the chunk put back to 128, none of the 13 step-bound examples fails.
    Amended 2026-12-30 (legalese/l4-ide#1657; decided by Claude 2026-12-30, pending Meng's review): where the solver's first witness for a combination goes over the bound, the solver is asked once more, with each number held in a window about zero, each number of a record input its own, and the new witness is replayed in L4 as the first was.
    The windows are 16, 64, 256 and so on by fours, up to four times the sum of the numbers the rule writes and 16; the numbers are taken in turn, each at the narrowest width that has a model with the windows before it kept, and a number that has none at any width is left free.
    The number is held whether it is an input or in a field of a record input, to four records deep, and a date is not held.
    The combination is undecided, with the reason that the first witness had (its conditions or its answer went over the bound), where the second witness goes over the bound too, where the solver says unknown or runs out of time in a window, where the count was spent before a window was asked for, and where no number has a window with a model; an `unsat` in a window is never read as the combination being impossible.
    The replay of the second witness is the same replay as the first and is not counted again in the search's count of 8, so each window asked for adds at most one evaluation at the bound to the counts.
    The solver is asked at one level only (`search` returns before its first solver question wherever the leaf level is left, and `ceFallbackOnUndecided`, which would ask at the rung level too, is False in `l4 coverage`), so there are at most 7 windows after a replay and 39 after an answer, and 88 + 7 + 39 = 134 evaluations at the bound in a decision.
12. **Round 9 of the adversarial pass on items 10 and 11: MODULO may raise, a witness left out is said, and the answers and the probe have counts of their own (legalese/l4-ide#1173; decided by Claude 2026-12-22, pending Meng's review; the sizes of the counts, 16 and 40, and the order of the answers are assumed, not ruled).**
    The round found one unsound claim (U1), two wrong reports (W1, W2), a cliff (C1) and an escape that is not fixed (E1); the second claims check found ten wording errors, which are corrected where they stood (items 10 and 11 above, the page, the `--help`, a tutorial and the comments in the code).
    U1. The check that a later condition of a rung cannot raise counted MODULO by a literal other than 0 among the conditions that cannot, and `x MODULO 1` raises at a fractional `x` ("Expected an Integer but got the fractional number"; `5.5 MODULO 2`, `5 MODULO 0.5` and `7.5 MODULO 2.5` raise too).
    Where the candidates at which it raises were left out, the leaf level read the decision as if it did not (`step-bound-modulo.l4`: the decision answers 2 at a month of 1501 and an `x` of 2.5, where `(x MODULO 1) EQUALS 0` raises, and that input belongs to no combination at leaf level).
    MODULO is off the list, whatever it divides, and DIVIDED BY a numeric literal other than 0 is all that is left of the division and the modulo; a divisor that is not a literal (`x DIVIDED BY (1 PLUS 1)`) may raise, and is read at rung level (`step-bound-divided.l4`).
    A division by a literal did not raise in anything tried with `l4 run` on 2026-12-22: a fractional dividend (2.5 DIVIDED BY 2 gave 1.25), a negative one (-7 gave -3.5), a dividend of 61 digits (it gave 500000000000000000000000000000000000000000000000000000000000) and one of 401 digits (by 3 it gave 1.797693134862316e308, a value and no error), a divisor of 0.000001 (7.5 gave 7500000) and one of 361 digits; `5 DIVIDED BY 0` raises ("Division by zero").
    The cut-down of the reproducer (`step-bound-modulo.l4`, 3000 steps) was at leaf level, with 4 combinations witnessed, 8 proved impossible and 4 UNDECIDED, exit 2, and is now at rung level with the reason, 4 witnessed, 4 proved impossible, none undecided, exit 3; a decision where MODULO is the only later condition that may raise (`step-bound-modulo-only.l4`) was at leaf level, exit 0, and is at rung level, exit 3.
    The reproducer itself (the adversarial round's `w1`, 49,000 months) at the default bound: 4 witnessed, 4 proved impossible, none undecided, exit 3, 13.6 s of CPU (38.1 s of wall time at a load of 81), 296 MB; the round measured exit 2, leaf level, 8 proved impossible and 4 UNDECIDED, 6.3 s, before.
    Consequences, measured: F3 of 6 and of 8 conditions (the later conditions are `m MODULO k EQUALS 0`) and r1 (its third condition is `m MODULO 2 EQUALS 1`) are read at rung level where candidates are left out (the figures below are of a second run, not of the page's).
    F3 of 6 conditions: 1 cover point, 2 combinations, 1 witnessed and 1 UNDECIDED (the solver's witness goes over the bound), exit 2, 13.5 s of CPU (19.6 s of wall time at a load of 59), 310 MB; of 8: 13.8 s of CPU (29.2 s, load 66), 309 MB, where it was killed at 200 s at the end of round 8.
    r1: 1 witnessed, 1 UNDECIDED, exit 2, 11.6 s of CPU (18.6 s, load 58), 306 MB, where the leaf level had 3 witnessed, 2 proved impossible and 3 UNDECIDED.
    W1. A witness left out of a bucket for its answer was said nowhere: a row read `L4 answers 99` where the build before #1173 said that the answer differs (99, 100, 101) (`step-bound-answers-vary.l4`; the adversarial round's `d3`).
    Now the row says `, and 5 more inputs whose answer was not worked out (--max-steps)`, the decision says `Inputs left out of witnessed buckets: L4's answer at them was not worked out (it took more than 100000 steps, or 40 answers had already gone over that bound; --max-steps): 12`, the coverage line says `12 inputs left out of witnessed buckets, answers not worked out (--max-steps)`, and the JSON has `witnessesLeftOut` in the bucket, the decision and at the top, only where it is above 0 (`stepLimit` is then at the top too).
    It is said whether or not a candidate was left out and whether or not a count was spent; what it counts is the witnesses, of the at most 8 of a witnessed bucket, whose answer went over the bound or was not worked out after the answers' count was spent; the witnesses of a combination that is undecided because none of them has an answer are in no count, and its row says what became of them (W2).
    The corpus has it in 5 files, the runaways (item 10), where the answer at the runaway input is left out: the reports differ from those of the build before this round by that note and nothing else.
    W2. The answers shared the search's count of 8 (and went on to 16), so heavy answers in some buckets made light buckets UNDECIDED (the adversarial round's `d2`: 2 of 16 combinations witnessed where the build before #1173 witnessed 16; `step-bound-answers-budget.l4`: 4 of 32 where the 16 light ones are all witnessed now).
    Now the answers have a count of their own, 40 (`answerBudget`), and the search's count of 8 counts a batch of candidates, a candidate on its own and the replay of a solver's witness that went over the bound, and nothing else; the probe's count is a third (C1).
    The answers are worked out in three passes: the first witness of each combination that candidates realise, and then the solver's witness of each combination that none realises (one answer each); then, for a combination with no answer yet, its next witnesses one by one until one has an answer; then the rest of the witnesses of every combination.
    A combination is undecided only where none of its witnesses has an answer, and its row says which of three cases it is: `L4's answer at every one of its 3 witnesses takes more than 100000 steps to work out (--max-steps)` where every witness went over the bound (`at its only witness` where there was one); `L4's answer at 2 of its 3 witnesses takes more than 100000 steps to work out, and at the other 1 it was not worked out, 40 answers having gone over the bound (--max-steps)` where some went over and the count was spent before the others were reached; and `not worked out: 40 answers of this decision went over the bound (--max-steps)` where it was spent before the first witness was reached.
    The count can starve light witnesses (round 10, A1, measured on the build of `e1112f34f7` with the count at 32, and again at 40): a decision of 64 combinations whose first witnesses are heavy witnessed 31 and left 33 undecided at 32 (the build before #1173 and `--max-steps none` witnessed 64); at 40 it witnesses all 64, and a variant of 128 combinations (`a3`, a seventh condition) witnessed 39 and left 89 undecided at 40, 7.3 s at a load of about 22, 49 of them with `not worked out: 40 answers ...` and 40 with the second reason.
    This is the cost of a count that bounds the total (decided by Claude 2026-12-22, pending Meng's review: a count of the answers' own, with no ordering that can know which witnesses are light), and the reasons say which case each combination is.
    The solver's witnesses come before the second pass because the combinations in which every witness goes over the bound would otherwise spend the count in the second pass (the first version of this change did that, and `d2` lost a light combination, `F T T F`, to it, which the mutation below that answers them after the second pass puts back).
    What the build before #1173 witnessed and this does not is exactly the combinations all of whose witnesses go over the bound, which item 11 A leaves UNDECIDED: `d2` has 8 of them, those in which `a` is over 30 (`fee 31 0` stops at 100000 steps and does not at 400000, and no candidate has an `a` over 30 and under 31), so it is witnessed in 8 of 16, where the build before #1173 witnessed 16; `d1` has 4, those in which `a` is even and over 98 (`fee 100 0` stops at 100000 steps and does not at 100100, and `fee 99 0` does not stop), so 12 of 16, where that build witnessed 16, and as before this round; L1 (`bonus`, answers of 120,000 to 365,000 steps at 15 of its 16 values of one input) has 3 of 64, 12 witnessed and 49 proved impossible, as before.
    Witnessing them would need a combination to be witnessed by a candidate whose answer is not worked out, which changes the ruling of item 11 A and the shape of the row and the JSON, and is not built.
    The size of the answers' count, one run each at a load of 51 to 72, `d1`, `d2` and L1: at 8, 16, 32 and 64 the combinations witnessed are the same (12, 8 and 12), L1 shows 12, 63, 82 and 82 witnesses (78, 27, 8 and 8 left out) and takes 3.1, 9.8, 14.7 and 14.7 s of CPU; 32 is the smallest at which L1 shows every witness whose answer is within the bound (8 are left out, all over it), and 64 changes nothing for L1; but 33 witnesses of `d2` go over the bound, so at 32 one of its 8 lost combinations had a witness that was not worked out and its row could not say that every one went over, and at 40, the first multiple of the search's 8 above 32, all 8 rows say it (so the count is 40).
    At the default, with the count at 40: `d1` 12 of 16 witnessed, 4 UNDECIDED, exit 2, 2.0 s of CPU (2.1 s of wall time, load 19), 69 MB; `d2` 8 witnessed, 8 UNDECIDED, exit 2, 5.1 s (16.2 s, load 21), 69 MB; `d3` 6 witnessed and 2 proved impossible, exit 0, 2.9 s (3.1 s, load 20), 68 MB, with the note on the 3 rows whose heavy witnesses were left out; L1 12 witnessed, 49 proved impossible, 3 UNDECIDED, exit 2, 10.3 s (11.1 s, load 19), 72 MB; the UNDECIDED rows of the three that have any say that every one of their witnesses goes over the bound.
    Before this round, at a load of 68 to 72: `d1` 12, `d2` 2 (14 UNDECIDED), `d3` 6 with no note, L1 12 (3 UNDECIDED), 12.1 s of CPU.
    Amended 2026-12-30 (legalese/l4-ide#1657; decided by Claude 2026-12-30, pending Meng's review): a solver's witness whose conditions are within the bound and whose answer goes over it is asked for again in a window as item 11 says.
    The second answer is the same answer as the first and is not counted again in the answers' count of 40, and a window is asked for after an answer only where that count was not spent by the first, so at most 39 windows follow an answer.
    C1. The probe shared the search's count, so a decision with nine values of one input over the bound (the adversarial round's `c1`: the reproducer of #1173 with three salary tiers) spent the 8 in the probe and tried no candidate: 0 of 16 combinations witnessed, 8 proved impossible, 8 UNDECIDED "not replayed", 3375 candidates not tried, though light inputs realise 8 of them; 26.3 s of wall time and 10.5 s of CPU at a load of 60.
    Now the probe has a count of its own, 16 (`probeBudget`): the evaluation at the first values, and each value found heavy.
    Past it the probe looks at no more values; the values it did not look at are not tried, are counted with the candidates not tried, and the report says why where some were (`or because the search for the values that go over the bound had already found 16, and did not look at a value in them`); the values it found light are tried, by a search whose count of 8 the probe did not use.
    The note gives each reason only where some candidate was left out for it, and the other two it did not give (the second claims check, finding 8: the clause on the search's count was printed whenever that count was spent, which it was for the 6 candidates of `step-bound-swapped.l4` that went over the bound alone).
    `c1` now: 8 witnessed, 8 proved impossible, none undecided, exit 0, 2025 of 3375 candidates not tried, 46.0 s of CPU (93.4 s of wall time at a load of 78), 312 MB; the cost is the evaluator's, 9 values at the bound in the probe and 1350 light candidates.
    The size of the probe's count: 12, 16 and 24 give that report (47.5, 50.5 and 46.0 s of CPU at loads of 57, 62 and 64), 8 gives the cliff; 16 is the smaller of 2 and 3 times the search's 8 that gives it.
    A decision with more than 16 heavy values of one input has the rest not tried, and says so (`step-bound-tiers-many.l4`: 30 values, 16 found heavy, the light months tried, 4 of 4 combinations witnessed).
    The keys of the JSON for all of this, each present only where it is true or above 0: at the top `candidatesNotTried`, `stepLimit` (where `candidatesNotTried` or `witnessesLeftOut` is there) and `witnessesLeftOut`; in each decision `candidatesNotTried`, `stopBudgetSpent` (the search's count of 8 was spent), `probeBudgetSpent` (the probe's count of 16 was spent, with values it had not looked at) and `witnessesLeftOut`; in each bucket `witnessesLeftOut`.
    The answers' count has no key of its own: its effect is in the buckets (`witnessesLeftOut`, and the reasons of the undecided ones).
    E1. Not fixed.
    The bound and the three counts act only on evaluations that go over the bound, and not on what the evaluator takes in all: a decision whose every candidate stays under the bound can still take minutes (the adversarial round, one `l4` at a time, no flag, load not named for any of the three: 100.1 s with 3 inputs and 3375 candidates that each build one `Date` of at most 2931 months, with 9 solver calls of 0.2 s in all; 117.6 s and 1066 MB with 64 combinations, 27 of them witnessed, whose answers take about 98,000 steps, 38 solver calls of 0.77 s in all; a third decision killed at 120 s).
    The worst case of the counts themselves (round 10, X1): the probe's 16 and the search's 8 at the leaf level, the same again at the rung level, and the answers' 40 are 88 evaluations at the bound, about 0.9 s each in the library's `Date`; `findings/w10-every-count-twice.l4` of the adversarial round, built to spend every count at both levels, took 65.6 s at a load of 8 (the adversary) and 91.6 s of wall time and 71 s of CPU at a load of about 30 (measured 2026-12-22), 317 MB, with 30 solver calls of 2.4 s in all (the adversary's), exit 2.
    `--eval-timeout` and `--max-eval-memory-mb` bound each evaluation, not the run, and a run that reaches one exits 1; no total cap is added.
    A fourth count, added with the check of a later arm that raises (the series of legalese/l4-ide#879 re-applied after this item; `lostBudget`, decided by Claude 2026-12-23, pending Meng's review): it is not a count of evaluations that went over the bound but of the evaluations of that check (L4's answer at an input at which a condition raises, a rung it walks, a condition it compares) that take more than `cheapSteps` (1000) steps, whatever they give; after 8 in one search the check stops and fails at that level, so that the decision is read at rung level, or is not covered where the rungs fail the same way, and an evaluation of 1000 steps or fewer is not counted (it counted the answers that are none until the adversarial pass's X3: the rungs and the compared conditions cost as much).
    The check has a bound of its own, `ceLostBound`: the report's `--max-steps`, so that `none` removes it and the count, and in the Catala gate, which sets no step bound for its searches, 100,000 steps, the figure of the default (the adversarial pass's X2: the gate ran past 120 s and 2.1 GB (the adversarial pass, load not named) on a rule whose answer takes about 10 s and raises at each of 81 inputs, and takes 1.8 s now (load 8 to 12)).
    It was added because the counts above could not stop it: a decision with 2058 of 2401 candidates raising, no candidate agreeing, and an answer that raises after about 85,000 steps at each ran past 120 s with no flag, and 8.7 s and 267 MB with the count (`CATALA-EXPORT-SPEC`, "A standalone report", the paragraph on the step bound).
    The worst case above gains, at each level, up to 8 evaluations at the bound and the one that ends the check, and the evaluations of 1000 steps or fewer that each raising candidate pays for; it was measured with neither.
    The evaluations of 1000 steps or fewer are not counted, so a decision with thousands of raising candidates pays for each of them (K5 of the adversarial pass, no flag, load not named: 62 s against 36 s for the control in `l4 coverage`, and 36.4 s against 4.0 s in `l4 export catala`, for 3,784 raising candidates at each of which five conditions of about 975 steps are evaluated; computed and not measured: about 25,000 steps for a raising candidate at most, and 4,096 candidates about 2.7 minutes at one level).
    Nothing caps the total of the evaluations that stay under the bound, which is legalese/l4-ide#1211, and it is not fixed here (decided by Claude 2026-12-23, pending Meng's review).
    The search at the rung level after the leaf level's costs about as much again as the first, and has counts of its own: the round measured 18.2 s at leaf level and 33.4 s at rung level (load not named) on two decisions that differ only in their last condition (`salary LESS THAN 50000` and `salary LESS THAN same 50000`, a call), and here they took 36.6 s and 68.5 s of CPU at a load of 70 to 73.
    The page and the `--help` say it in the same words.
    The round-8 acceptance at the default, `l4 coverage --all` with no flag, one `l4` at a time, z3 4.16.0, at a load of 40 to 67 (wall time, CPU time, peak resident size): F1 22.8 s, 17.4 s, 291 MB (leaf level, 243 of 729 candidates not tried, 4 witnessed, exit 0); e2 16.0 s, 11.9 s, 311 MB; pc1 16.2 s, 13.1 s, 311 MB and g2 11.5 s, 9.0 s, 310 MB and g3 14.3 s, 10.6 s, 309 MB (rung level, exit 3); o2 18.9 s, 16.3 s, 302 MB; p1 18.7 s, 14.0 s, 308 MB (6 witnessed and 2 UNDECIDED where it had 0 and 8 at the end of round 8).
    The CPU time of F1 and e2 on the build before this round, back to back with this one at a load of 57 to 82, was 17.9 and 18.2 s (F1) and 11.8 and 11.5 s (e2), and on this build 17.1 and 17.9 s and 12.0 and 12.6 s: the same within the noise, and the figures of item 11 (at a load of 6 to 10) are lower for the load.
    Nothing went over 3 GB.
    Over the 136 files of the corpus in which a candidate is evaluated, at the default and under `timeout 300`: 130 give the reports of the build before #1173 and the same 6 differ (the runaways of item 10); the CPU time of the 130 was 115.5 s, against 116.0 s on the build before this round, measured one after the other at a load of 95 to 135 (wall time 237 s against 206 s, which is the load).
    `l4 export catala` of the 22 files of the Catala gate and of `dates-catala-gate-order.l4` is the same on the base build and on this one (standard output, standard error with the program's name taken out, exit status), 23 of 23.
    Mutations of this round, each applied alone and reverted (the 23 examples that the group had then, 25 now: the group "a candidate input that takes more steps than the bound"): MODULO back on the list, 2 fail (`step-bound-modulo.l4` and `step-bound-modulo-only.l4`); the answers sharing the search's count, 4 fail (the new W2 example among them); the probe sharing the search's count, 3 fail; the row clause removed, 1 fails; the decision's line removed, 1 fails; the values that the probe did not look at tried after all, 1 fails; the solver's witnesses answered after the second pass, 1 fails (the W2 example).
    Not measured: z3 4.15.4, which CI installs; any host but nye; `jl4-lsp-test`; the editor's own copy of the coverage code, which has no step bound; the size of a batch (no cheap example pins it, as item 11 says).

### R-V8 — Three verdicts; every `unknown` names its reason; every run ends with a coverage line. ANSWERED 2026-09-07.

`proved` / `refuted` / `unknown (timeout after Ns)`, `unknown (non-linear: product of two
variables)`, `unknown (out of fragment: recursion in \`scale\`)`. The run ends with what it did not
attempt and why, including `analyzeSafety`'s invisible cross-module callees (R-V4).

**What drove it:** house style, not novelty. `#ASSERT` on an unsupplied term already reports
"assertion could not be evaluated" rather than picking a side, and `assert-assumed.l4` exists to pin
that both polarities give the _same_ undecided answer. `l4 verify` prints sixty lines of its own
limits for the same reason — _"an exclusion nobody can size is an exclusion nobody believes."_ The
cautionary datapoint outside the tree is Bedrock's Automated Reasoning checks: **99.4% soundness at
14.9% recall**, abstaining ~85% of the time, with the soundness figure the one that gets quoted.

**This answers this document's open question on scope/bounds discipline, for this backend.**

### R-V9 — Consume in place for the first PR; lift in a follow-up that does nothing else. ANSWERED 2026-09-07.

The prover imports `L4.Dmn.Analysis` and `LSP.L4.Viz.QueryPlan` as they stand; the follow-up PR is a
pure move with no behaviour change.

**Follow-up, the safety half, done by the PR that adds this note (2026-12-03):** the call graph, tiering and `analyzeSafety` moved from `L4.Dmn.Analysis` to `L4.Safety`, with no change in behaviour, and `l4 prove` imports `L4.Safety`.
The name `L4.Safety` is assumed, not ruled; D2 below asks only that the analysis leave the `Dmn` namespace.
`L4.Dmn.Analysis` keeps the DMN population filter and re-exports the rest, so the DMN exporter is unchanged.
The query-plan half (`vizExprToBoolExpr` under `LSP.L4.Viz`) has not moved.
So where R-V4 above and this ruling name `L4.Dmn.Analysis` as the analysis's home, read `L4.Safety`.

**What drove it:** a feature PR that is only a feature, and a rename PR that is only a rename — the
combination is what makes review hard and bisection worse. The second consumer is also what reveals
which parts are genuinely general, so the move is better informed after it exists.

**What is misfiled, for the follow-up to act on.** There is **no** reusable fragment predicate in
the Catala backend — fragment membership there is a side effect of `lowerModule` returning `Right`,
so a prover cannot ask the question without doing the Catala lowering and discarding the answer.
What _is_ general and misfiled: `analyzeSafety`, `considerIssues`, the call graph and
`nonexhaustiveDecides` under `L4.Dmn` (moved to `L4.Safety` on 2026-12-03, see above); `vizExprToBoolExpr` under `LSP.L4.Viz` (already on its third
consumer while living behind an editor namespace); and in `L4.Catala.Lower`, `recursionErrors`,
`reachableFrom`, `mayRaiseL4`, the nullary-binding topological sort, and the batched ranged-error
applicative that reports every refusal at once instead of the first.

**Explicitly not the substrate:** `L4.Relational`. It is DNF-clause-shaped for logic-programming
targets — right for Blawx and PROLEG, wrong for SMT, where the expression structure is what you hand
the solver.

**Meng's note:** _"let's not forget to do the later."_ See §"Deferred obligations" D2.

### R-V10 — The first PR is the prover with Mode A ≡ Mode B as its acceptance test. ANSWERED 2026-09-07.

**What drove it:** the prover's first customer is a debt we have already disclosed, in a document
that names the tool it is waiting for. `CATALA-EXPORT-SPEC.md` §8.4: _"Closing this properly means
emitting an `AgreeAt` over concrete records that calls the real scope, with witnesses derived from
the atoms … **That needs a solver for the witnesses and is not built; saying so is the interim.**"_
The standing grid enumerates all 2ⁿ assignments of the lifted atoms and is **capped at n = 8**; past
256 rows the rule falls back to Mode A with the reason recorded. A solver removes the cap as well as
the sampling. The gate is not hypothetical: it caught a real ladder-direction inversion on a
three-band rate table that `catala typecheck` was green on.

When this lands, `CATALA-EXPORT-SPEC.md` §8.4's disclosed-open item is discharged **in the same PR**
or it is not discharged.

**Built 2026-10-30 in legalese/l4-ide#784 (merged 2026-11-12), as a design: the gate now calls the real emitted scope; executing it needs catala, which runs on nye and in CI's `catala-validate` job when a change touches the `catala` paths filter (Catala 1.3.0).**
`l4 export catala` replaces the grid of each ladder with `#[test]` scopes that call the emitted scope at witness inputs (up to eight per realisable combination of its atoms) and expect L4's value there; z3 only proves the other combinations impossible, or finds a witness the fixed candidates miss.
The grid's cap of 8 does not bind a gated ladder. The measurements (all goldens pass; a flipped consequence that the grid passes now fails; a nine-atom ladder gated) are in CATALA-EXPORT-SPEC §8.4's discharge note, which is the record.
The conditions the gate enumerates are the leaves of the ladder's rungs, so `a OR b` is two; that criterion, its limits and its fallback to rung level are in the same section of CATALA-EXPORT-SPEC.

## Deferred obligations

Three of the Phase 1 rulings buy their speed by deferring something. This register exists because
two of Meng's ruling notes say, in different words, _don't let this evaporate_. An entry leaves this
table only when the work is done or the deferral is explicitly withdrawn — not because it stopped
being convenient.

| id     | what was deferred                                                                          | trigger                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | owed by |
| ------ | ------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------- |
| **D1** | Phase 0 — core IR, reference semantics, defeasibility strategy, assertion-language surface | **The first deontic, timed or defeasible property anyone wants to check.** Phase 2 cannot start without it, except the explicit-LTS route. Triggered 2026-10-24 by the safety property of a check-then-act race. [REGULATIVE-LOWERING-SPEC.md](REGULATIVE-LOWERING-SPEC.md) §3 answers the IR and reference-semantics items for the explicit-LTS route only (its R-L1); they reopen for the symbolic lowering (its D-L1). Defeasibility is still owed (its D-L3, trigger: a priority, an exception or a contrary-to-duty chain); the assertion surface is still owed (its D-L2, trigger: the first property not writable as a boolean decision). | R-V1    |
| **D2** | Lifting `analyzeSafety` and `vizExprToBoolExpr` out of the `Dmn`/`Viz` namespaces          | The PR immediately after the prover's first. It does nothing else. `analyzeSafety` moved to `L4.Safety` on 2026-12-03; `vizExprToBoolExpr` has not moved.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        | R-V9    |
| **D3** | An `sbv`-backed implementation behind the same interface                                   | Hand-rolled SMT-LIB2 emission or model parsing costing more than it saves — pivot, do not endure.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | R-V6    |

**D1 is the one to watch.** It is deferred by a whole phase rather than a PR, it is the only one
whose absence is invisible while Phase 1 works fine, and it is the one Meng flagged in his own
words. A Phase 1 that ships and a Phase 0 that never starts is the failure this register is for.

## Open Questions

- **Backend selection:** automatic (infer from which IR features a query touches) vs explicit annotation?
- **Witness translation:** can a backend counterexample always be lifted back to an L4-level, citation-bearing trace a non-lawyer can read? — **Answered for Phase 1 by R-V5**: an SMT model is a concrete input, so the lift is an evaluator run rather than a translation, and the replay doubles as the confirmation. Open for the backends whose counterexample is a _path_ rather than an assignment. Answered for the explicit-LTS route by REGULATIVE-LOWERING-SPEC §5.4: a state is a path of events, so a counterexample is a `#TRACE`.
- **Scope/bounds discipline:** for bounded engines, how do we communicate "checked up to scope N" honestly (no silent truncation of assurance)? — **Answered for Phase 1 by R-V8**: three verdicts, every `unknown` naming its reason, and a per-run coverage line. Open for the bounded engines, where the honest statement is about scope rather than about theory.
- **Defeasibility round-trip:** if the ASP layer changes the in-force set, must every downstream backend re-run, and how is that cached?

## References

1. Governatori, G. (2005). "Representing Business Contracts in RuleML." _Int. J. Cooperative Information Systems_.
2. Governatori, G. & Rotolo, A. (2006). "Logic of Violations: A Gentzen System for Reasoning with Contrary-to-Duty Obligations." _Australasian J. Logic_.
3. Hvitved, T. (2012). _Contract Formalisation and Modular Implementation of Domain-Specific Languages_. PhD thesis, U. Copenhagen.
4. Jackson, D. (2012). _Software Abstractions: Logic, Language, and Analysis_ (Alloy). MIT Press.
5. Lamport, L. (2002). _Specifying Systems_ (TLA+). Addison-Wesley.
6. Konnov, I., Kukovec, J., Tran, T-H. (2019). "TLA+ Model Checking Made Symbolic" (Apalache). _OOPSLA_.
7. Cavada, R. et al. (2014). "The nuXmv Symbolic Model Checker." _CAV_.
8. Behrmann, G., David, A., Larsen, K.G. (2004). "A Tutorial on Uppaal." _SFM-RT_.
9. David, A. et al. (2012). "TAPAAL 2.0: Integrated Development Environment for Timed-Arc Petri Nets." _TACAS_.
10. Holzmann, G. (2003). _The SPIN Model Checker_. Addison-Wesley.
11. Clavel, M. et al. (2007). _All About Maude — A High-Performance Logical Framework_. Springer.
12. de Moura, L. & Bjørner, N. (2008). "Z3: An Efficient SMT Solver." _TACAS_.
13. Clarke, E., Grumberg, O., Peled, D. (1999). _Model Checking_. MIT Press.
