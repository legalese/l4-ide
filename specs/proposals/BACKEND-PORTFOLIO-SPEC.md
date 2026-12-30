# Backend Portfolio Specification

_Status: **coordination document, proposal.** Written 2026-08-16 on branch
`mengwong/backend-portfolio`, the day three transpiler bridges (Blawx, Catala, DocAssemble) went
into simultaneous flight alongside the shipped backends. This document owns the **cross-backend
invariants** (§4) and the **census/coverage map** (§2–§3). It does **not** own per-target or
per-family rulings — those stay with their owning specs and are indexed here (§6). Census rows are
dated pointers to owning artifacts, not independent claims: verify state at the pointer, and when
a state changes, update the row in the same PR that changes it._

_**Census refreshed 2026-08-28** against `origin/unstable` and the merged-PR list. All three
bridges that were "in simultaneous flight" the day this was written — Blawx, Catala, DocAssemble —
have since shipped, and their rows said otherwise for over a week: the sentence above was written
but not obeyed. Rows updated in §2.2, §2.3 and §2.4._

> What is built, for a reader who starts from `main` (checked 2026-12-29): [what every export has in common](../as-built/exports.md), and [BPMN, yscript and OpenFisca](../as-built/export-bpmn-yscript-openfisca.md).
> The rows and rules below are of August and September 2026; those found to mislead are marked.

**One-line summary.** No single backend consumes all of L4; the portfolio jointly does — execution
targets take the constitutive core, interaction targets add strings and defaults, reasoning
targets add defeasibility and multiplicity, verification targets are the only consumers of the
regulative and temporal layers jointly, and interchange/documentation targets carry the results to
standards bodies and readers — so L4's role is the hub, each bridge doubles as an
expressive-domain probe, and this document is the map, the shared invariants, and the collision
plan.

**Evidence legend.** **[E]** = read out of the named file/PR at the named date; **[U]** = believed
true, not re-verified here. Tree facts verified against `unstable` at `8af7d332`, 2026-08-16.

**A figure is the highest-risk thing a cell can hold.** Test counts and measurements read as
evidence whether or not anyone re-derived them, and they are the part of a rewritten cell least
likely to be re-run — so stamp every count with where it came from and when, or leave it out. This
is not hypothetical: the DocAssemble row's `l4-cli-test` and `jl4-test` counts survived a full
rewrite of that cell untouched, having been copied from a PR body written while that PR was still
a draft and never updated after its final rebase (corrected 2026-08-28).

---

## 0. Ruling status

| ruling | state                                           | detail                                                                                                                             |
| ------ | ----------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| P1     | **PROPOSED**                                    | this doc owns cross-backend invariants; specs cite it, §4                                                                          |
| P2     | **PROPOSED**                                    | six-family taxonomy, §1.1                                                                                                          |
| P3     | **PROPOSED**                                    | one shared exportable-core definition in code, §5                                                                                  |
| P4     | **PROPOSED**                                    | double-covered seams S1–S5 assigned owners, §7                                                                                     |
| P5     | **PROPOSED**                                    | collision & sequencing protocol, §8                                                                                                |
| V1     | **RULED 2026-10-30, amended 2026-12-02 (cvc5)** | community and enterprise editions (private `legalese/l4-verify` compiled in when present), and the restricted-licence rule, §2.5.1 |

**ANSWERED 2026-12-03.** Meng, typed in the GM session, on three passages of this document: "2. S5 line 447 is technically incorrect now because we have done Lean and F\*, or at least started substantially. why not say that they're in the EE? keep section 3 item 2. re line 250, no need to replace the two codenames; we're deep enough in the internals docs here that it's okay to have weird codenames." Decided by Meng. S5 and the other places that said "future" now say what he said; section 3 item 2 and the "Tool limitations" table are unchanged.

## 1. The thesis

A corporation — and a statute book — is the sum of its rules; the system of record for those rules
must speak to every downstream consumer in that consumer's language. The programme's answer is
hub-and-spoke: L4 is the single formalisation, and each backend is a projection into an ecosystem
that already has users, semantics, and tooling. Three consequences organise this document:

1. **Complementary coverage is the design, not an accident.** Each target family consumes a
   different slice of L4 (§3). The union approaches the whole language; the intersection — the
   _exportable core_ (§5) — is the fragment every execution bridge must handle identically.
2. **Every bridge is an expressive-domain probe.** Each `X-EXPORT-SPEC` maps L4's boundary against
   one neighbour. The asymmetries repeat: two independent targets (Catala's exception DAG, Blawx's
   defeat triples) implement the defeasibility that L4's `SUBJECT-TO-NOTWITHSTANDING-SPEC.md`
   proposes — target-side evidence flowing back into L4 language design (§3.1).
3. **Shared invariants must have one owner.** The architecture pattern, oracle direction, claim
   ladder, and harness posture have been independently restated in at least four documents (§4).
   Restatement is how drift starts; this document takes ownership (P1).

### 1.1 The six families (P2)

| family            | question it answers      | targets                                                                                 |
| ----------------- | ------------------------ | --------------------------------------------------------------------------------------- |
| **execution**     | run the law              | OpenFisca, Catala, MLIR/WASM, Axiom Foundation's RuleSpec (researched 2026-09-09)       |
| **interchange**   | hand the law to a system | DMN, BPMN, JSON schema, Rulemapping's RUML (researched 2026-09-09, unpublished)         |
| **interaction**   | ask the citizen          | DocAssemble, Blawx (front half), web wizards, DataLex/yscript (researched 2026-09-08)   |
| **reasoning**     | query and explain        | swipl, ASP/clingo (s(CASP) dialect), PROLEG, Logical English, ErgoAI (added 2026-09-02) |
| **verification**  | prove or refute the law  | Z3, Alloy, TLA+, NuSMV/nuXmv, UPPAAL, TAPAAL, SPIN, Maude; Lean, F\* (enterprise)       |
| **documentation** | show the law             | Markdown, NLG/TNR round-trip, ladder diagrams, literate weave, state-graph              |

Blawx deliberately straddles interaction and reasoning: its reasoner is s(CASP) (the reasoning
family's dialect) while its value proposition is the ontology/scenario/NLG front end
(interaction). See seam S2.

## 2. Census

States: **SHIPPED** (in-tree, tested), **SPEC** (design PR open), **IN FLIGHT** (session drafting),
**PROPOSED** (family spec exists, no code), **FUTURE** (named, no spec). Rows were written
2026-08-16; the execution, interaction and reasoning rows were re-verified and corrected
2026-08-28, and each now carries its own dates. Rows not touched that day still speak as of
2026-08-16 — check the pointer before relying on one.

### 2.1 Execution

| target                      | state                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | owning artifact                                                                                                 |
| --------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| OpenFisca                   | **SHIPPED** v1 + executed round-trips **[E]**                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | `jl4-core/src/L4/OpenFisca/{IR,Lower,Emit}.hs`; `l4 export openfisca`; `jl4/examples/openfisca/L4-OPENFISCA.md` |
| Catala                      | **SHIPPED** — spec PR #260 merged 2026-08-16 (R1–R11 ANSWERED; R4 REVERSED to Mode-B-primary, `219281c2`); implementation merged as #266 (2026-08-18) and relanded as #296 ("reland the stranded Catala backend", 2026-08-25): `L4.Catala.{IR,Lower,Emit,Equivalence}` + `l4 catala`, validated vs real catala 1.2.1 (typecheck+proof ×8, `clerk test` 64/64, `jl4-test` 2568/0) **[E]**                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         | merged PRs #260, #266, #296; `jl4-core/src/L4/Catala/`; `l4 catala`                                             |
| MLIR / WASM                 | **SHIPPED** in-tree (parity ledger), no caller found; it stays (Meng, 2026-12-30: [what it is for, and what it needs next](../as-built/ladder-and-compiled-backend.md)) **[E]**                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | `jl4-mlir/`                                                                                                     |
| TypeScript / JS             | **FUTURE** — named 2026-09-07, no spec. Driver is deployment model, not language coverage: partners want on-prem, at-scale evaluation via a vendored **library** rather than a call to `jl4-service`. Eight open questions (numbers, layers, strictness, trace, idiom, types, CLI name, distribution) **[E 2026-09-07]**                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         | `specs/roadmap/general-purpose-language-backends.md`                                                            |
| Go                          | **FUTURE** — named 2026-09-07, no spec. Same driver; sequenced second because `DECLARE … IS ONE OF` has no Go sum type (Q6), while `math/big.Rat` gives it exact rationals for free (Q1) **[E 2026-09-07]**                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      | `specs/roadmap/general-purpose-language-backends.md`                                                            |
| RuleSpec (Axiom Foundation) | **FUTURE** — researched 2026-09-09, extended 2026-09-10; verdict: the closest structural match to L4's own design values found in this programme so far — cited, time-aware (`versions[]`/`effective_from` matches L4's own `EVAL … UNDER RULES EFFECTIVE AT` shape), a small boolean/arithmetic YAML expression language, compiled to Rust/WASM by a real, actively-maintained multi-jurisdiction corpus (2,600+ commits on `rulespec-us` alone). Not to be confused with PolicyEngine, which Axiom uses as a validation oracle and which is not itself a new target (`policyengine-core` is "Forked from OpenFisca-Core" **[E]**, so the existing shipped OpenFisca bridge is the relevant starting point, unverified for drift from current upstream). A **bidirectional** differential-exchange idea (mutual sanity-checking against overlapping statutes, prompted by an Axiom-side session) is backlogged separately in `specs/roadmap/future-features.md` | `specs/research/AXIOM-RULESPEC-POLICYENGINE-RESEARCH.md`                                                        |

OpenFisca is the only backend in any family that consumes the **temporal** layer today (dated
`formula_YYYY_MM` overrides lowered from year-guarded `BRANCH`) **[E]**. Catala is the only one
whose numeric model matches L4's exact rationals, which is why its round-trip claims can demand
equality rather than tolerance **[E]** (PR #260).

The two FUTURE rows are the family's first entries distinguished by **deployment model** rather
than by which slice of L4 they consume, which is why they may not belong in this family at all —
see `specs/roadmap/general-purpose-language-backends.md` §6, which raises the taxonomy question
here rather than re-ruling P2 itself. Note
also that for JVM consumers the same need may already be met by `--to=dmn` plus an embedded KIE or
Camunda engine, the arrangement we already run as a harness (`etc/kie/`, `etc/kie-dmn-check/`,
`etc/camunda-dmn-check/`) **[E 2026-09-07]** — so Java is deliberately **not** listed above.

### 2.2 Interchange

| target             | state                                                                                                                                                                                                                                                                                                            | owning artifact                                                                                                                                  |
| ------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| DMN                | **SHIPPED** through Phase 3; BKM Phases 4/5 planned **[E]**                                                                                                                                                                                                                                                      | `jl4-core/src/L4/Dmn/{IR,Lower,Emit,Markdown}.hs`; `l4 export dmn` and `l4 export dmn-md`; `specs/todo/DMN-EXPORT-PROGRAM-MODEL-SPEC.md` (R1–R8) |
| BPMN               | **SHIPPED**; wired to DMN via `businessRuleTask` (PR #198) **[E]**                                                                                                                                                                                                                                               | `jl4-core/src/L4/Bpmn/{IR,Lower,Emit}.hs`, fed by `L4.StateGraph`; `l4 export bpmn`                                                              |
| JSON schema        | **SHIPPED** (service export surface)                                                                                                                                                                                                                                                                             | `jl4-service` (no format of `l4 export`)                                                                                                         |
| LegalRuleML        | **FUTURE** — researched 2026-08-16; verdict: viable as a publication-and-provenance artifact, NOT an interoperability bridge **[E]**                                                                                                                                                                             | `specs/research/LEGALRULEML-RESEARCH.md`                                                                                                         |
| RUML (Rulemapping) | **FUTURE, unpublished** — researched 2026-09-09; Rulemapping Group's own site states RUML "will be published," present tense, not yet: no schema, no example file, no GitHub org found anywhere under the Rulemapping name **[E]**. Revisit once it actually ships rather than building against the announcement | `specs/research/RULEMAPPING-RUML-RESEARCH.md`                                                                                                    |

BPMN is the one shipped consumer of the **regulative** layer: it lowers the deontic state graph
(`L4.StateGraph`) into process XML **[E]** (`jl4/app/L4/Cli/Export.hs:10-11`). Known DMN gaps
(FEEL date lowering, exporter conformance) are tracked in the DMN spec and upstream issues, not
here.

LegalRuleML (OASIS Standard, 2021-08-30) was researched 2026-08-16 —
`specs/research/LEGALRULEML-RESEARCH.md` pins every claim here. The remembered shape partly
survived: it IS the first interchange candidate for the near-empty strata, but as a
**publication-and-provenance artifact, not an interoperability bridge** — every reasoner that
consumed it is dead (Regorous HTTP 410, SPINdle 2017, TC repo frozen 2020-07) and the standard is
deliberately semantics-free. CLEAN mappings **[E]**: directed deontic operators with `Bearer`
slots (`PARTY p MUST`); `SuborderList` = Governatori & Rotolo's ⊗, an exact `LEST` cascade;
`TemporalCharacteristic` in-force/efficacy pins (`EVAL … UNDER RULES EFFECTIVE AT` restated in
the standard's own motivating example); `Alternatives` (the ambiguity register — flagship fit);
`LegalSources`/`Association` with Akoma Ntoso conventions (`@ref`/`@ref-map`). OUT: `WITHIN`
deadlines, `HENCE` success continuations, `RAND`/`ROR`, `#TRACE`, effects. The constitutive core
is relational there, so an emitter sits downstream of #258's `L4.Relational`. Day-one validation
gate verified: stock `xmllint` passes all 30 shipped goldens offline; the honest strongest claim
is schema-valid + conformance-clause-conformant + structurally faithful — there is no round-trip
tier, and any "LegalRuleML support" claim is about a file format, never a running system. Its
`Override` + strength trio is now cited as the third defeasibility prior-art datapoint in
`SUBJECT-TO-NOTWITHSTANDING-SPEC.md`.

### 2.3 Interaction

| target          | state                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | owning artifact                                                                                            |
| --------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| DocAssemble     | **COMPLETE for the specified scope: three milestones shipped, one declined on measurement** — M1 merged 2026-08-16 (#264 spec + #265, first bridge through the seam), then M2 (#267, 2026-08-18) and M4 (#268, 2026-08-19). Gates green at merge, re-run after `unstable` was merged in: `l4-cli-test` **317/0** (83 pending), `jl4-test` **2585/0**, corpus-goldens guard 355 files, headless harness vs `docassemble.base` 1.10.7 — counts supplied 2026-08-28 by the session that owns this bridge; the 272/0 and 2568/0 that stood here until then were the pre-rebase draft counts, carried forward unchecked while the rest of the cell was rewritten. M3 is **DECLINED on its own evidence, not deferred** (#269, merged 2026-08-20): measured over 589 decisions, adaptive info-gain ordering beats declaration order by 3.38% of one question, and a compile-time operand sort captures 100.00% of that (0/138 decisions favour the planner) — most L4 legal decisions are flat AND/OR chains (60/75 at the 2 − 2^−(n−1) closed form). Harness at `jl4/measure/`, re-runnable **[E]** | merged PRs #264, #265, #267, #268, #269; `jl4-core/src/L4/Docassemble/`; `l4 docassemble`                  |
| Blawx           | **SHIPPED, both directions** — spec PR #261 merged 2026-08-16; R1–R14 ANSWERED by Meng, recorded by PR #270 (merged 2026-08-18, which also opened the `DATE-LIBRARY-SPEC.md` ledger). Per R2 the middle-end landed first (#272), then export (#273), the Blockly XML + re-save fixpoint (#277), the P4 showcase ladder (#278), import — `Parse`/`Lift`, `l4 blawx --import` (#279) — and the documentation (#280). Per-phase evidence is inline in §10 of the owning spec. Per R10 generator-quirk fixes go to the `legalese/blawx` fork: five filed (#1–#5, 2026-08-20), none upstreamed to Lexpedite yet **[E]**                                                                                                                                                                                                                                                                                                                                                                                                                                                                             | merged PRs #261, #270, #272, #273, #277, #278, #279, #280; `jl4-core/src/L4/Blawx/`; `l4 blawx [--import]` |
| web wizards     | **SHIPPED** (Housing Act, Reg CF; question-ordering PR #94 v1, #110 v2 priors)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | in-tree                                                                                                    |
| DataLex/yscript | **SHIPPED** on `unstable` since 2026-09-22 (`l4 export yscript`); before that, FUTURE — researched 2026-09-08; verdict: a real, active, AGPL-licensed AustLII "Rules as Code" platform whose `Why?`/`How?`/verbose-trace/Report explanation apparatus and `ylegis` "legislation is code" preprocessor are the strongest overlaps with this project's own isomorphism and audit-trail goals, but whose executable fragment is propositional-only — no records, no regulative layer, no confirmed numeric/date discipline, narrower than any backend in this census. Not a Prolog-family member despite the initial hypothesis: no LP substrate underneath the interpreter, no multiplicity/burden/override construct **[E]**                                                                                                                                                                                                                                                                                                                                                                    | `specs/research/DATALEX-YSCRIPT-RESEARCH.md`                                                               |

DocAssemble is the designated consumer of three L4 assets no other bridge can use: `STRING`
(rejected/elided by Catala, absent from Catala's type system), landed metadata-only `TYPICALLY`
(prefill — the interaction-family analogue of Catala's R10 `context` mapping), and the
explicit/unknown/unasked input-state trichotomy (`specs/todo/RUNTIME-INPUT-STATE-SPEC.md`).

### 2.4 Reasoning

| target                                                       | state                                                                                                                                                                                                                                                                                                                                                                                                                                                                               | owning artifact                                      |
| ------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------- |
| swipl, ASP/clingo (s(CASP)), PROLEG, Logical English, ErgoAI | **s(CASP) SHIPPED (via Blawx); the other four PROPOSED** (ErgoAI added 2026-09-02 as #258's R5, §1.5/§5.5a: defeasible `\overrides` by construction, a fourth SUBJECT-TO datapoint) — #258's shared middle-end `L4.Relational` landed 2026-08-18 (#272), and its first consumer, the Blawx s(CASP) emitter, over 2026-08-19 (`l4 blawx --scasp` dumps the raw program). No swipl, PROLEG or Logical English emitter exists (verified against `origin/unstable`, 2026-08-28) **[E]** | `specs/proposals/LOGIC-PROGRAMMING-BACKENDS-SPEC.md` |

PR #258's load-bearing claim: these are not four transpilers but one missing relational lowering
(ANF + output argument + modes) that, when #258 was written, no code implemented; natural4's
emitters cannot be ported because its IR was already relational **[E]**. Blawx (PR #261)
positions itself as a _fifth consumer_ of `L4.Relational` rather than a fifth lowering, with one
recorded data-representation divergence (seam S2). The regulative layer is explicitly deferred by
#258 §5.6 **[E]**. Update 2026-08-28: the middle-end **landed** — driven by the Blawx session per
Blawx R2, merged as #272 on 2026-08-18 — so the four LP legs' R0 dependency is satisfied, and
Blawx did consume it as a fifth consumer rather than growing a lowering of its own.

### 2.5 Verification

| target                                                                           | state                                                                                                                                        | owning artifact                                                                               |
| -------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| Z3 (`l4 prove`), with cvc5 where z3 gives no answer                              | **SHIPPED** on `unstable`: `l4 prove`, #784, merged 2026-11-12; cvc5, smucclaw/l4-ide#1098 (legalese/l4-ide#876), 2026-11-25 **[E]**         | `specs/proposals/VERIFICATION-BACKEND-LOWERING-SPEC.md`; `jl4/app/L4/Cli/Prove.hs`            |
| Alloy 6, TLA+/Apalache, NuSMV/nuXmv, UPPAAL, TAPAAL, SPIN/Promela, Maude         | **PROPOSED** — fan-out design, phased (after Z3) Alloy → timed → unbounded; which edition each belongs to: §2.5.1, Decisions 1 and 2 **[E]** | `specs/proposals/VERIFICATION-BACKEND-LOWERING-SPEC.md` (elaborates BOUNDED-DEONTICS Phase 2) |
| TLA+ (TLC), NuSMV, mCRL2 (`.aut`), PNML, Graphviz, from the explicit state graph | **SHIPPED** on `unstable`: `l4 explore --emit`, #759, merged 2026-10-27 **[E]**                                                              | `specs/proposals/REGULATIVE-LOWERING-SPEC.md` §6; `jl4-core/src/L4/Lts/Explore/Emit/`         |
| Lean, F\*                                                                        | **ENTERPRISE EDITION** (§2.5.1, Decision 1): done, or at least started substantially (Meng, 2026-12-03); no spec in this repository          | this document, §7 S5                                                                          |
| L4-native: `#CHECK`, exhaustiveness oracle, ROBDD, `l4 state-graph`, `#TRACE`    | **SHIPPED**                                                                                                                                  | in-tree                                                                                       |

The verification family is the **only** family that consumes the regulative and temporal layers
jointly (timed reachability over `DO`/`HENCE`/`LEST` choice points — the letter/spirit gap
search) **[E]**. Its two motivating case studies (the regulatory double-bind, the payout leak) are
the programme's founding war stories.

#### 2.5.1 V1: where verification code lives, and the restricted-licence rule (decision record, 2026-10-30)

**Status: RULED 2026-10-30 by Meng, amended 2026-12-02 (cvc5, below)**, in session explore-verify, on proposals from that session, in two steps the same day.
First: _"let’s close the work as you proposed into l4-verify as a private repo … the apache code that is already in l4-ide can stay there."_
Then, reopening Decision 1 under its own third reopen condition (the open-core boundary redrawn for business reasons): _"we want to reduce the amount of opensource material we expose in the l4-ide repo … when built with l4-verify present we produce an “enterprise edition” that has additional l4 verify/explore outputs"_, and, choosing among three partitions, _"okay, i take your recommendation A"_.

**Amended 2026-12-02 (Meng, session GM, 09:09Z, answering GM's "should cvc5 count as community, with only the cross-check mode enterprise?"):** _"yes, agree on #778 community / cross-check enterprise."_ So cvc5 as the fallback of `l4 prove` (asked where z3 gives no answer, smucclaw/l4-ide#1098, `jl4/app/L4/Cli/Prove.hs:28-34`) is in the community edition, and only a cvc5 cross-check mode (cvc5 asked to confirm z3's answers; not built, and not what #1098 is, `VERIFICATION-BACKEND-LOWERING-SPEC.md:427`) is enterprise.

**This is a decision record, and it is meant to be reopened.**
Each decision below names the facts it rests on and the change that should send us back to it.
Meng, 2026-10-30: _"if any of the packages gain capabilities in future we should reconsider our decisions, not stick to them because “that’s the way we’ve always done it”."_
A decision whose premise has changed is reopened, not defended; the "reopen when" lines are the premises.

**Context.** The facts about external tools come from a docs-only survey on 2026-10-30: project pages, release APIs and source files were read, and nothing was installed or run.
Each fact is a reading of a page on that date, so the source is given beside it; re-read the source before relying on the fact.

##### Decision 1: a community edition and an enterprise edition (partition A)

**The community edition, built from this repository alone, under Apache-2.0:** `l4 verify`; `l4 explore` with the emitters already landed (TLA+, NuSMV, mCRL2 `.aut`, PNML, Graphviz; #759); `l4 prove` with Z3, with cvc5 where z3 gives no answer (the amendment above), and the jl4 evaluator as second oracle (VERIFICATION-BACKEND-LOWERING-SPEC Phase 1); and the cross-validation harness over those emitters, which is the test that they are faithful.
Everything already landed here stays.

**The enterprise edition, built when the private repository `legalese/l4-verify` is present:** every verification backend not built on 2026-10-30 (Promela/Spin, Alloy, Maude, Lean, F\*, a cvc5 cross-check mode of `l4 prove` (not built; the community fallback is not it), the Model Checking Contest tools, Apalache and TAPAAL runs), and the product layer: running every installed checker on a user's rules and comparing verdicts, counterexample explanation for lawyers, LLM-in-the-loop formalisation, capability comparisons, and any hosted service.
The design documents and user documentation for enterprise features live in `l4-verify`, not in this repository's public `specs/` and `doc/`.

What is built, for a reader who starts from `main` (checked 2026-12-30): [your own commands in `l4`](../as-built/extensions-and-proleg.md), part 1.

**Mechanism** (items 1 and 2 landed on 2026-12-03 UTC with legalese/l4-ide#923, the carry of #780, merged as 0dd4bfd8d. Items 3 and 4 are written, on the other side, but neither has yet built against what landed: the private `legalese/l4-verify`, created on 2026-10-30, holds `l4-verify.cabal`, an executable `l4-ee` that is `mainWith` the enterprise extensions with the edition `enterprise` (item 3; shipping it as `l4` in a distribution is not built), and a workflow that builds `l4-ee` against the head of `unstable` every 12 hours (item 4). Until #923 merged on 2026-12-03, that build could not succeed, because `unstable` had no `library l4-cli` for it to link; whether `l4-ee` builds against 0dd4bfd8d is not measured here. Until that merge this line read: on 2026-12-02 `cabal.project` has no `optional-packages:` and #780, the draft that adds the extension hook, is open):

1. `l4`'s command table moves from the `l4` executable's private modules (`jl4/app/L4/Cli/*`, until #923 `other-modules` of `executable l4` in `jl4/jl4.cabal`) into a library with an extension hook, so another package can add verbs and `--emit` targets. The community `l4` is that library with no extensions. **Landed:** the public sublibrary `l4-cli` of `jl4` (`jl4/jl4.cabal:35-37`), whose `L4.Cli.Extensions` (`jl4/app/L4/Cli/Extensions.hs`) says what an extension can add; `executable l4` is `mainWith noExtensions` (`jl4/l4/Main.hs:10`).
2. `cabal.project` gains `optional-packages:` pointing at a gitignored clone of `l4-verify` (the way `etc/go/` holds `l4-pipeline`, `.gitignore:85`, except that `etc/go/` is not built: no tracked build file names it). Measured 2026-10-30 with cabal-install 3.16.0.0 on a two-package scratch project: with the directory absent the plan has only the base package and no error; with it present the plan adds the optional package and its executable. **Landed:** `optional-packages: etc/verify/*.cabal` (`cabal.project:16`), with `/etc/verify/` gitignored (`.gitignore:90`); `AGENTS.md` says how a contributor uses it and how to recover when a package there breaks every cabal command.
3. `l4-verify` provides an executable `l4-ee` (community commands plus its own), shipped as `l4` in the enterprise distribution; `l4 --version` names the edition.
4. Because the enterprise code uses jl4-core internals that have no stable API, a refactor here can break the enterprise build while this repository's CI stays green. So `l4-verify`'s CI builds against every `unstable` head of this repository; that failure is otherwise silent from this side.

**Reasons.**

1. Meng's business reason: expose less open-source material in this repository.
2. The community edition still has to be a real core on its own: two provers (z3, and cvc5 where z3 gives no answer; one prover on 2026-10-30) and five model-checker formats, with a public test of their faithfulness, is a capability a technical reviewer can check; the breadth a due-diligence checklist ticks off is enterprise.
3. Building both editions from one source tree keeps the enterprise code compiling against the same jl4-core, which answers the coupling cost that first argued for keeping all emitters here.

**What the first version of this decision said, and why it changed.** The first ruling of the day kept every emitter and export target here and put only the product layer in `l4-verify`, for three reasons: coupling to jl4-core, public emitters as checkable evidence, and the product layer as the commercial layer. Reason 1 is now answered by building both editions together (mechanism 4 is the price); reason 2 is narrowed to the community edition; reason 3 stands.

**Reopen when** jl4-core publishes a stable, versioned API (enterprise code could then build against releases instead of `unstable`); or an enterprise feature turns out to be needed by open users or by the core's own correctness checks (it then belongs in the community edition); or the cost of mechanism 4 (enterprise breakage found a build later) exceeds what the split saves; or the open-core boundary is redrawn again.

##### Decision 2: the restricted-licence rule

Writing an emitter to a tool's input format is not restricted, so emitters to any format may live here.
A tool whose licence restricts commercial or company use is never run in this repository's CI or shipped artifacts, is documented only here, and is run only in `legalese/l4-verify`, and only after its vendor has confirmed evaluation terms in writing.
Meng deferred the requests for evaluation terms "until the rest of the system is built", so until then these tools are documented only, in both repositories.

**Reasons.** These licences turn on who the user is or what the use is for, not on whether the user has revenue, so "pre-revenue" does not bring Legalese inside them; and every one has an open substitute in the plan.
The readings below are of licence pages on 2026-10-30, not legal advice.

| tool     | licence reading (2026-10-30)                                                                            | open substitute in the plan   | source                                                                    |
| -------- | ------------------------------------------------------------------------------------------------------- | ----------------------------- | ------------------------------------------------------------------------- |
| UPPAAL   | free for "non-commercial applications for academic institutions that deliver academic degrees"          | TAPAAL, IMITATOR (dense time) | https://uppaal.org/downloads/                                             |
| nuXmv    | "for non-commercial or academic purposes"; no modification or redistribution                            | NuSMV                         | https://nuxmv.fbk.eu/license.html                                         |
| CADP     | free licence for universities and public research centres; companies need a commercial licence          | mCRL2                         | https://cadp.inria.fr/ (unreachable 2026-10-30; read via secondary pages) |
| FDR4     | "only freely available for academic teaching and research purposes"                                     | mCRL2                         | https://cocotec.io/fdr/                                                   |
| MathSAT  | "research and evaluation purposes only"; not "in a commercial environment … without written permission" | Z3, cvc5                      | https://mathsat.fbk.eu/download.html                                      |
| Alt-Ergo | default OCamlPro-Non-Commercial-License; a CeCILL-C `-free` release exists                              | Z3, cvc5                      | https://github.com/OCamlPro/alt-ergo                                      |

**Reopen when** a vendor grants written evaluation terms (its tool may then run in `l4-verify`) or relicenses under terms that allow commercial use (it may then run here); or a restricted tool turns out to answer a question none of the open tools can (candidates to watch: nuXmv's SMT-based infinite-state checking, UPPAAL's priced and stochastic timed automata, CADP's LNT toolchain); or an open substitute is abandoned.

##### Tool limitations the current plan rests on

Each row is a fact about a tool's capability on 2026-10-30, the choice made because of it, and the change in the tool that would reopen the choice.
"Ruled" rows were confirmed by Meng on 2026-10-30; "assumed" rows are design choices of the explore-verify session, not ruled, and are expected to be revisited by whoever builds against the tool.

| tool            | limitation (2026-10-30)                                                                                                                                                                                                                                                                                                                                                                                              | choice made because of it                                                                                                                                                                                                                                                                                                                                                                                                                                              | status                                        | reopen when                                                                                              | source                                                                                                        |
| --------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------- | -------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `catala proof`  | checks only `NoEmptyError` and `NoOverlappingExceptions`; scope assertions enter as hypotheses; reports findings with exit 0; its Z3 encoding has no structs                                                                                                                                                                                                                                                         | not an oracle for `l4 prove`; the jl4 evaluator is (R-V5, and VERIFICATION-BACKEND-LOWERING-SPEC.md:217-222)                                                                                                                                                                                                                                                                                                                                                           | ruled                                         | it proves user assertions as goals, encodes structs, and exits non-zero on a finding                     | `compiler/verification/conditions.mli` in CatalaLang/catala; CATALA-EXPORT-SPEC.md:1069-1080                  |
| Apalache        | no `WF`/`SF`/`ENABLED`; checks `Init`/`Next`, not `Spec`; Apalache 0.62.4 also cannot read the community `.tla` as emitted: untyped `VARIABLES` exit 255, and action labels written as strings are read as an uninterpreted type (exit 120 on fixture D3), measured 2026-10-30 by the PROMQUEEN design pass; `--length` below the graph's eccentricity reports `NoError` silently                                    | judges safety properties only, run with `--init --next`; the enterprise edition emits its own typed `<base>.apalache.tla` (integer action index, no strings) and sets `--length` from the graph's eccentricity, with a positive control that must be violated                                                                                                                                                                                                          | ruled (safety only); assumed (the typed file) | its docs list fairness as supported                                                                      | `docs/src/apalache/features.md` in apalache-mc/apalache; `reports/PROMQUEEN-design.md` (explore-verify state) |
| Spin            | fairness is one global weak switch (`pan -f`); none per action                                                                                                                                                                                                                                                                                                                                                       | per-action fairness is written as assumptions inside the LTL property; written as one conjunction of `[]<>` terms per action this is exponential in `spin -a` (3 actions 6.15 s, 4 actions killed at 120 s, measured 2026-10-30), so the assumption is a round-robin observer with a single `[]<>` wrap, still in the LTL property                                                                                                                                     | assumed                                       | Spin documents per-action or per-process fairness                                                        | https://spinroot.com/spin/Man/Pan.html                                                                        |
| NuSMV, nuXmv    | `JUSTICE`/`COMPASSION` are global state predicates, ignored for invariants                                                                                                                                                                                                                                                                                                                                           | every liveness verdict comparison names the fairness notion each tool applied                                                                                                                                                                                                                                                                                                                                                                                          | assumed                                       | the harness's fairness encoding changes                                                                  | NuSMV 2.7 user manual                                                                                         |
| Alloy 6.2.0 CLI | writes txt, md, json, xml only (no pictures); no documented way to select the unbounded-temporal (Electrod) solvers; `-t table` blanks rows (issue #336, fixed only on master)                                                                                                                                                                                                                                       | pictures are drawn by us from the XML or JSON instance; unbounded temporal checks are not relied on                                                                                                                                                                                                                                                                                                                                                                    | assumed                                       | an Alloy release with CLI image output or documented solver selection (no release since 2025-01-09)      | `org.alloytools.alloy.cli/.../CLI.java` on master                                                             |
| TAPAAL GUI      | contacts `versioncheck.tapaal.net` over plain HTTP at every launch with no opt-out; draws nets only in the GUI                                                                                                                                                                                                                                                                                                       | only the engines (`verifypn`) run in automation                                                                                                                                                                                                                                                                                                                                                                                                                        | assumed                                       | an opt-out, or engine-level drawing                                                                      | `VersionChecker.java` in TAPAAL/tapaal-gui                                                                    |
| F\*             | pins Z3 5.3.0 while `l4 prove` (shipped, #784; on 2026-12-02) uses whichever z3 is installed (`Z3_EXE`, else `z3` on `PATH`; `jl4/app/L4/Cli/Prove.hs:24-25`)                                                                                                                                                                                                                                                        | the harness carries two Z3s and every verdict names its Z3                                                                                                                                                                                                                                                                                                                                                                                                             | assumed                                       | F\*'s default Z3 matches the one `l4 prove` uses                                                         | `src/basic/FStarC.Options.fst` in FStarLang/FStar                                                             |
| Lean 4          | `omega` covers linear integer and natural arithmetic only, and L4's `NUMBER` is a rational; core Lean v4.35.0 also ships `Rat` with `grind` instances (`instance : Field Rat`, `src/Init/GrindInstances/Ring/Rat.lean:18`; ordered-module instances, `src/Init/Grind/Ordered/Rat.lean`), read from source 2026-10-30, not yet run; Lean's `1/0 = 0` where L4 raises; Mathlib builds on a release-candidate toolchain | `grind` follows `omega` in the tactic cascade, so linear rational `#ASSERT`s can be proved; every theorem carries a definedness conjunct so a division by zero cannot be proved true; nonlinear `#ASSERT`s are reported unproved rather than importing Mathlib. Revised 2026-10-30: the first version said every rational `#ASSERT` would be reported unproved; LEANCUISINE's design pass found this row's own reopen condition (core gains such a tactic) already met | assumed                                       | `grind` is measured not to close linear rational goals, or Mathlib builds on the stable toolchain we pin | `src/Init/Tactics.lean` and the two files named, in leanprover/lean4 at v4.35.0; Reservoir                    |

### 2.6 Documentation

| target                       | state                              | owning artifact                   |
| ---------------------------- | ---------------------------------- | --------------------------------- |
| Markdown                     | **SHIPPED** (`--to=dmn-md` et al.) | in-tree                           |
| NLG / TNR round-trip         | **BRANCH** (`nlg-roundtrip`)       | `jl4-core/src/L4/Nlg.hs` + branch |
| ladder diagrams              | **SHIPPED** Steps 1–3              | ladder-diagrams-2026 programme    |
| literate weave               | **via Catala** (PR #260 P3)        | CATALA-EXPORT-SPEC §4.9           |
| state-graph / LTS visualiser | **SHIPPED** (`l4 state-graph`)     | in-tree                           |

## 3. The coverage matrix

Columns are representative targets; ✓ = consumes, ◐ = partial/planned, — = out (rejected with
diagnostics where the family has a lowering).

| L4 stratum                                  | OpenFisca          | Catala             | MLIR | DMN | BPMN            | DocAssemble | Blawx/LP               | Verification           |
| ------------------------------------------- | ------------------ | ------------------ | ---- | --- | --------------- | ----------- | ---------------------- | ---------------------- |
| exportable core (§5)                        | ✓                  | ✓                  | ✓    | ✓   | —               | ✓           | ✓                      | ✓                      |
| `STRING` computation                        | ◐                  | —                  | ◐    | ◐   | —               | ✓           | ◐                      | —                      |
| `SET OF`                                    | —                  | ◐ emul.            | —    | —   | —               | —           | ◐                      | ◐                      |
| higher-order / recursion beyond combinators | —                  | —                  | ✓    | —   | —               | —           | —                      | ◐                      |
| `TYPICALLY` metadata                        | —                  | ✓ (R10, `context`) | —    | —   | —               | ✓ (prefill) | ◐ (#abducible)         | ◐ (assumption)         |
| `@desc` parameters/scales                   | ✓                  | ◐                  | —    | —   | —               | —           | —                      | —                      |
| temporal (rule versions, dated)             | ✓ (dated formulas) | —                  | —    | —   | —               | —           | —                      | ✓ (planned)            |
| regulative deontics                         | —                  | —                  | ◐    | —   | ✓ (state graph) | —           | — (#258 §5.6 deferred) | ✓ (planned, the point) |
| `#TRACE` / events                           | —                  | —                  | —    | —   | ◐               | —           | —                      | ✓ (planned)            |
| effects / ledger                            | —                  | —                  | —    | —   | —               | —           | —                      | —                      |

Three observations the matrix makes visible:

1. **The effects/ledger row is empty.** `FETCH`/`POST`/`RECORD`/`COMMIT`/`ATTEST`/`RECALL` stay
   home in every direction; only jl4 itself executes them. That is a considered boundary, not a
   backlog item — external systems consume the _results_ of ledgered evaluation via jl4-service.
2. **Regulative + temporal jointly have exactly one consumer family**, and it is the unbuilt one.
   The verification spec is therefore not one more spoke: it is the only planned externalisation
   of the layers that most distinguish L4 from every neighbour in this census.
3. **Defeasibility evidence flows target→L4.** Catala's exception DAG (PR #260 §5.2) and Blawx's
   defeat triples (PR #261 §1.1/§5.2) are independent, battle-tested implementations of what
   `SUBJECT-TO-NOTWITHSTANDING-SPEC.md` proposes; that spec now carries the consolidated
   prior-art pointer (added in this branch, by request of the Blawx session, to avoid three
   sessions editing one file).

## 4. Shared invariants (owned here — P1)

Per-target specs cite these henceforth instead of restating them. Each was previously stated
independently in at least two of: the OpenFisca doc §6, CATALA-EXPORT-SPEC §7/R7/R9, PR #258
§3.1/§6, VERIFICATION-BACKEND-LOWERING-SPEC's harness section, and the Blawx spec.

- **I1 — Architecture pattern.** A forward bridge is `L4.<Target>.{IR,Lower,Emit}` plus an
  `l4 export FORMAT` subcommand (CLI-SURFACE-SPEC C1, 2026-09-24; this read "a CLI verb (or an
  `l4 export --to=` format for interchange XML)" until then), keyed on `@export` via
  `L4.Export.getExportedFunctions`, with `lowerModule :: Module Resolved -> Either [LowerError] …`
  reporting **all** rejections in one batch, each naming the construct and source range.
  (As built, four exports differ: `dmn` and `bpmn` do not go by `@export`; they, and `docassemble` for a part, report what they cannot carry instead of refusing it; and `openfisca` gives the first fault of each rule, without its place.)
- **I2 — Oracle direction.** `L4.EvaluateLazy` is the reference semantics for every backend.
  Every `#EVAL`/`#ASSERT` in a lowerable module is a free differential test case with a pinned
  expected value. Expected outputs in target-side test harnesses are populated **from L4's
  evaluator**, never by accepting the target's own output (self-acceptance inverts the oracle).
- **I3 — The claim ladder.** Three tiers, always distinguished in docs and PR descriptions:
  _golden_ (regression-stability only), _executed round-trip_ (emitted artifact runs in the real
  target toolchain and agrees with L4 on the test population), _law-validated_ (agreement with an
  independent authority: upstream implementation, published worked example, oracle corpus).
- **I4 — Harness posture.** Target-toolchain validation harnesses run when the toolchain is
  present and skip silently when absent; they are never build dependencies and never required CI
  (since then CI runs the engines for DMN and Catala, and jBPM on the BPMN examples, and a test that cannot run says that it was not exercised)
  (the `etc/validate-dmn.mjs` posture, now also `catala`'s per PR #260 R9).
- **I5 — Naming.** Specs are `specs/todo/<TARGET>-EXPORT-SPEC.md` (family specs live in
  `specs/proposals/`); identifier mangling folds Unicode (DMN R3 precedent) and documents the
  target's lexical-class mapping in the target spec. Mangling must also route around the
  **target's reserved-identifier namespace, vendored as a set** — the measured hazard: any
  emitted attribute whose sanitised name collides with one of docassemble's 83 `DAObject` method
  names (probed live) is silently pre-satisfied by a truthy bound method, wrong verdict, no
  diagnostic (PR #265 adversarial-review finding). Every bridge owes its target the same probe.
- **I6 — Spec form.** Status header in the present tense with a date; `[E]`/`[U]` evidence marks;
  rulings `R1..Rn` with the measurement → ruling → cost → case-against → not-decided template; a
  ruling-status table at §0.
- **I7 — Priority is compiled away only under a disjointness proof.** Ordered first-match
  constructs (`BRANCH`/`CONSIDER`, DMN FIRST hit policy, Catala exception ladders, LP clause
  order) may be flattened to an unordered form (UNIQUE tables, boolean normal form, Catala
  Mode A) only when arm disjointness is proven or the priority is made explicit in the output.
  The shared implementation is `L4.Viz.GuardedRows` (`normaliseGuarded`/`flattenGuarded`),
  already consumed by DMN's FIRST↔proof-gated-UNIQUE duality with `OTHERWISE` →
  `defaultOutputEntry` (`jl4-core/src/L4/Dmn/Lower.hs:1203,20` **[E]**); Catala's Mode A/B gate
  (PR #260 R4) and #258's "the two readings must agree" are the same seam. Surfaced by the
  catala-bridge session from DMN's implementation, 2026-08-16. Executed at scale in that bridge's adversarial review: 24 findings, 0 refuted — including `OTHERWISE`-reordering and elision-vs-record-equality, both instances of shape compiled away without a proof.
- **I8 — Evaluation order is part of the contract.** L4's `AND`/`OR`/`IMPLIES` are lazy; a
  target with strict connectives turns guard-then-use idioms into runtime aborts if lowered
  naively. Re-encode short-circuit connectives as `if`/`then`/`else` in strict targets, and where
  the target evaluates branches eagerly regardless (Catala's default calculus evaluates every
  ladder rung), any rung whose condition can raise must veto the idiomatic form and force the
  conservative encoding (the Catala bridge's "strictness veto", PR #266). Any strict-boolean
  backend — including our own direct C-family emitters — inherits this hazard class.
  Measured 2026-11-25 with catala 1.2.1 (`specs/todo/CATALA-EXPORT-SPEC.md` §6.1): for the ladder of a cascade, Catala reaches a later rung's condition only where no earlier arm applies, but for an `UNLESS` ladder it evaluates a proviso's condition where the base does not hold, so the premise holds for provisos and not for cascades.
- **I9 — No algebraic rewrite without the algebra.** Printers, normalisers and optimisers may
  only apply rewrites the domain's laws actually license. Date addition is non-commutative AND
  non-associative (Monat, ESOP 2024 — who rejected SMT for dates for this reason), so any
  reassociation or reordering of date expressions in any backend or printer is a miscompile.
  This repo has already paid for the boolean cousin of this bug: `prettyConj` dropped a bracket
  and silently changed evaluated answers while every structural test stayed green (l4-ide
  CLAUDE.md §3.2.1). Rewrite passes over non-free algebras carry the burden of proof.
- **I10 — Measure the program you lower, not a normalised cousin.** Several in-tree views
  transform before displaying: `LSP.L4.Viz.Ladder` runs `simplify = cnf . nnf`, so any consumer
  reasoning about evaluation order, cost or pruning over the ladder is reading a _different
  program_ from the one the emitters lower — and CNF distribution can only add demands, so the
  error is one-directional and flatters whatever is being measured (it cost the docassemble M3
  study a wrong headline, 3.58% → 3.38%, caught by adversarial methodology review). Bind every
  measurement and every claim to the exact IR the backend consumes.

## 5. The exportable core (P3)

The intersection fragment every execution/interaction/reasoning bridge consumes: first-order,
non-recursive, total constitutive L4 — records, enums with payloads, `LIST`, `MAYBE`, `BOOLEAN`,
`NUMBER`, `DATE`, `CONSIDER`/`BRANCH`/`IF`/`WHERE`, prelude combinators with literal-lambda
arguments, `@export` entry points over a subject record, `ASSUME`d inputs. Each family then
extends it in its own direction (§3).

**Proposal.** Define fragment membership **once, in code** — working name `L4.Export.Fragment` —
owning reachability from `@export` roots, membership tests, and the batch-diagnostic vocabulary.
Today the OpenFisca lowering implements this privately; PR #260 and PR #261 each specify it again;
PR #258's `L4.Relational` §2.4 specifies its own accept/reject/defunctionalise partition. Three
(soon six) private copies of "what is in the fragment" is exactly the drift §4 exists to prevent —
`L4.Relational` and every `Lower.hs` should _consume_ the shared membership decision and add only
target-specific narrowing. **Cost:** a refactor of shipped OpenFisca code that currently works.
**The case against:** the fragments are _not_ identical per family (DocAssemble keeps `STRING`,
MLIR keeps recursion), so the shared module must express the core plus per-target deltas, which is
more design than three if-statements — and premature abstraction over two shipped + three
in-flight implementations could ossify the wrong boundary. **Not decided:** module name, timing
(before or after the third bridge ships), whether OpenFisca retrofits or grandfathers.

## 6. Ruling cross-index (indexed, not owned)

Analogous per-target rulings, so a session deciding one can see its neighbours. The owning spec is
authoritative; disagreement across a row is fine when the targets genuinely differ, and a drift
bug when they don't.

| concern                 | rulings across the portfolio                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| number lowering         | Catala R2 (decimal-default, money never inferred); OpenFisca (float32, documented caveat); DMN (FEEL number); DocAssemble R6 (`datatype: number`, i.e. Python float — same divergence class as OpenFisca's float32, carried as a per-module Advisory note; `currency` refused outright because docassemble coerces it through `float()`, so it must never carry exact-decimal money). Guidance: exact-by-default, every lossy target documents its loss list.                                                                                          |
| dates                   | Catala R3 (never auto-pick a rounding mode; the Feb-31 three-way divergence); OpenFisca periods; DMN/FEEL date gap (tracked in DMN spec); UPPAAL clocks (verification spec Phase 3). Cross-backend date/duration requirements now accumulate in the `specs/todo/DATE-LIBRARY-SPEC.md` ledger (opened by Blawx R8, PR #270) — add a subsection there; never satisfy a date requirement silently.                                                                                                                                                        |
| name mangling           | DMN R3 (fold, not keep) — adopted portfolio-wide as I5.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `TYPICALLY`             | Catala R10 (`context`); DocAssemble prefill (spec `09ac99f8`); Blawx `#abducible` (PR #261); `RUNTIME-INPUT-STATE-SPEC.md` owns the L4-side trichotomy. Landed carrier: PR #92 (metadata-only), consumed by ordering v2 in #110. VERIFIED GAP (2026-08-18): `collectTypicallyDefaults` reads GIVEN binders + ASSUMEs only — record-field `TYPICALLY` never reaches the ordering priors, and house-style GIVEN-record corpora therefore run prior-free; filed as smucclaw#942 (found by docassemble M3, independently verified at `Ladder.hs:331-342`). |
| `STRING`                | Catala R11 (elide with warning); DocAssemble in-domain (owns the only affirmative STRING ruling).                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| defeasibility           | owned by `SUBJECT-TO-NOTWITHSTANDING-SPEC.md`; evidence: Catala §5.2, Blawx §1.1/§5.2 (see §3.3).                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| exhaustiveness severity | L4's oracle WARNS (`PatternMatchesMissing` via `addWarning`, `TypeCheck.hs:1934` at `8af7d332`) where Catala and DMN-UNIQUE ERROR — export lowerings close the gap (warning-as-error inside the fragment, or explicit arms). `@nonexhaustive` IS on `unstable` since the #256 main-merge (`Lexer.hs:83,444-445` at `8af7d332`; checkouts at `fe8d37d3`-or-earlier lack it): it silences only the missing-branch warning, i.e. author-declared partiality — which lowerings can honour by emitting explicit `impossible` arms (Catala `0dfce71c`).      |
| tests/oracle            | I2/I3 here; instances: OpenFisca `roundtrip_check.py`, Catala R7, #258 §6, Blawx (PR #261).                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| CLI verb surface        | Owned by `CLI-SURFACE-SPEC.md` since 2026-09-24: every target is `l4 export FORMAT`, every importer `l4 import FORMAT` (C1), which answers #258's LP-R11. Until then execution bridges used one verb each.                                                                                                                                                                                                                                                                                                                                             |

## 7. Double-covered seams (P4)

Places where two documents could plausibly own the same design. Proposed owners; each needs
sign-off from both sides' specs in their next revision.

- **S1 — PROLEG.** Covered as #258's fourth leg _and_ by standalone branches
  (`origin/claude/aug2026-proleg`, `origin/mengwong/proleg-scaffold`) with a two-way ambition
  (on 2026-12-30 neither direction is built: [as built, part 2](../as-built/extensions-and-proleg.md)).
  **Proposed:** #258 owns the forward lowering (it is one emitter over `L4.Relational`); the
  PROLEG branches own reverse-direction and scaffold work. Needs a reconciliation note in both.
- **S2 — s(CASP)/Blawx.** #258 §5.2 treats s(CASP) as its ASP dialect; PR #261 consumes s(CASP)
  through the Blawx application. **Resolved by PR #261's own positioning** (fifth consumer, not
  fifth lowering), with one recorded divergence: Blawx lowers records to ontology predicates
  (category + per-field attributes) rather than #258 §2.3's functor terms, because functor terms
  are invisible to Blawx's scenario editor/NLG/ontology API — the reasons to target Blawx at all
  **[E]**. #258 should acknowledge the divergence so its data-representation section doesn't
  read as portfolio-universal.
- **S3 — Z3, two routes.** Direct SMT lowering (verification spec Phase 1) vs. Z3 via Catala's
  proof plugin over emitted code (PR #260 §4.11, P4). **Both stand** — they prove different
  things (L4-level properties vs. emitted-artifact properties); any claim must cite its route. Disclosed-open (Catala spec §8.4): the standing equivalence grid verifies a re-derived rendering, not the emitted text itself; closing that gap needs solver-derived witnesses over the emitted artifact — future work on this seam's emitted-artifact route.
  Updated 2026-08-17 from the catala-bridge session's solver-landscape review (commissioned by
  Meng): the route-2 ceiling is now hard fact — catala-proof's VC kinds are exactly
  `NoEmptyError | NoOverlappingExceptions` and scope assertions enter as _hypotheses_
  (`conditions.ml:278`, `conditions.mli:36` @ `d37aca74`, independently corroborated), so user
  invariants are unprovable on route 2, period. Route 1 has a PROPOSED shape — un-ruled, not a
  commitment: `l4 prove`, reusing `L4.Catala.Lower`'s fragment classification, emitting SMT-LIB2
  text to a z3 subprocess (no Haskell dependency; `NUMBER`→`Real` is faithful since values are
  exact rationals), flagship application proving Mode A ≡ Mode B to close CATALA-EXPORT-SPEC
  §8.4's witness gap. Footnote technologies: CUTECat (ESOP 2025) checks assertions as _goals_ via
  concolic execution, but is an unmerged fork pinned to Catala 0.10.0 with lists and month/year
  dates silently falling back to concrete; DateSAT is the candidate date-encoding fix.
  Corrected 2026-12-29: CUTECat is no longer a fork pinned to Catala 0.10.0.
  It is still not merged, but it is carried on branches of `CatalaLang/catala` itself: `cutecat-refacto` was last committed to on 2026-12-18 and was then 15 commits ahead of `master` and 0 behind (`gh api repos/CatalaLang/catala/compare/master...cutecat-refacto`).
  Whether its handling of lists and of month and year dates has changed there was not checked; the paper (arXiv 2410.18212) says that operations on lists and dates are only partially supported, and that those with no symbolic encoding are evaluated concretely, at the cost of completeness.
  Updated 2026-10-30: route 1 is built on draft PR legalese/l4-ide#784 (`l4 prove`), not yet merged into `unstable`.
  Updated 2026-12-02: #784 merged into `unstable` on 2026-11-12, so route 1 is shipped as `l4 prove`; the two sentences below were re-read on unstable at `ff8a24b01` on 2026-12-02 and still hold; only the line cite moved.
  That PR also closes §8.4's witness gap as a design: `l4 export catala` writes one test scope per realisable combination of a ladder's conditions, calling the real emitted scope with a witness the evaluator checks; z3 only proves combinations impossible or finds a witness when the fixed candidate set has none.
  Running those tests needs catala, which runs on nye and not in CI (`pr-checks.yml:238-243`), so the gap is closed where catala runs and stays open in CI until catala is installed there (legalese/l4-ide#786, an open draft, does that).
  Updated 2026-12-03: the sentence above is out of date. legalese/l4-ide#786 merged as its carry #918 on 2026-12-02, and the `catala-validate` job of `pr-checks.yml` now installs Catala 1.3.0 and runs `node etc/validate-catala.mjs` over the goldens when a change touches the Catala paths, so Catala runs in CI. I did not re-read whether every test of the witness-gap design above is among the goldens that job runs.
- **S4 — prose, two producers.** Logical English (#258, a surface over the Prolog image) vs.
  TNR/NLG round-trip (branch `nlg-roundtrip`). Different fidelity contracts (executable surface
  vs. drafting prose); both stand; cross-cite.
- **S5 — Lean/F\* (enterprise edition).** Meng, 2026-12-03: the Lean and F\* work is "done, or at
  least started substantially", and it belongs to the enterprise edition (§2.5.1, Decision 1),
  whose design documents live with that edition and not in this repository's public `specs/`.
  Two notes stand: Catala's kernel is formalised in F\*, so an indirect L4→Catala→F\* path exists
  in principle **[E]**; and the verification spec's fan-out principle (choose the tool by the
  question) applies — mechanised provers answer _metatheory and deep-correctness_ questions no
  model checker reaches.

## 8. Collision and sequencing protocol (P5)

- **Docs-only spec PRs are parallel-safe** and should stay docs-only (the three bridge specs and
  this document all are).
- **Implementation hotspots:** `jl4/app/L4/Cli/Main.hs` (verb table; it was `jl4/app/Main.hs` before the CLI extension hook), `jl4.cabal`/`jl4-core.cabal`
  (module lists), shared golden directories. The footprint is named precisely (per the
  DocAssemble M1 measurement, 2026-08-16): the **OpenFisca five-edit shape** — Main.hs import,
  `Command` constructor, subparser entry, dispatch arm, `jl4.cabal` other-modules (now the
  `exposed-modules` of `library l4-cli`) — plus three
  `exposed-modules` lines in `jl4-core.cabal`. Every bridge touches the same lines; conflicts are
  trivial and named in advance, and the second and third implementers should expect exactly these
  on rebase. First two implementation PRs: sequence through the
  SEQUENTIAL merge queue with rebases. If a third lands in the same window, that is the forcing
  function for the backend-registration seam already on the backlog
  (extension/plug-in architecture), and the seam PR goes first.
- **Assigned merge order (provisional, 2026-08-16; hardens when P5 is signed off):**
  implementation PRs merge in readiness order — **DocAssemble** (#264 spec → #265 impl) →
  **Catala** (#260 spec → #266 impl) → **Blawx** (gated on #258-R0 or its private-subset
  contingency, plus tier-2 infra). Both finished implementations are stacked on their spec
  PRs; merge each spec first so the implementation enters the queue spec-free.
  Later arrivals rebase over earlier merges. If a third implementation PR is open while two are
  queued, the backend-registration seam goes first and all three rebase onto it.
- **Dependency-direction constraint** (from the DocAssemble spec's M3): `jl4-query-plan` depends
  on `jl4-core`, so a backend in `jl4-core` cannot import the compiled question plan — backends
  wanting it compose in `jl4/app` (the `jl4-wasm` precedent). Bridges consuming question ordering
  (DocAssemble, wizards) inherit this shape; the proposed lift of the duplicated
  `vizExprToBoolExpr` glue into `jl4-query-plan` is owned by the DocAssemble spec.
- **Session mechanics:** each bridge session keeps its spec's status header true and its memory
  file current; this census updates in the same PR as any state change it reports (see the
  status-header charge at the top of this document).
- **Cite pinning:** evidence cites name a commit and are read via `git show <commit>:<path>` —
  never a working tree, including the reference checkout, which may lag or lead (this bit three
  sessions on 2026-08-16 — a correction, a self-audit, and, within hours of this rule being
  written, this document's own §6 row — every one a `fe8d37d3` working-tree read masquerading as
  an `8af7d332` fact).
- **One file, one editor:** cross-cutting files (`SUBJECT-TO-NOTWITHSTANDING-SPEC.md`, this
  document) are edited through the portfolio session while multiple bridge sessions are live, by
  the convention established 2026-08-16 (the Blawx session routed its prior-art pointer here
  rather than editing directly).

## 9. Non-goals

This document does not own per-target rulings (§6 is an index); does not decide L4-side language
changes (defeasibility belongs to SUBJECT-TO, temporal to the TEMPORAL series); does not replace
the two family specs it indexes; and does not schedule the Lean/F\* rows, which are the enterprise
edition's (§2.5.1), beyond naming them.

---

_Programme journal, 2026-08-16: three bridge sessions in simultaneous flight (Blawx → draft
PR #261; Catala → draft PR #260; DocAssemble → spec drafting), coordinated from the portfolio
session that wrote this document. PR #258 (LP family) and the in-tree verification spec predate
them. This paragraph is a snapshot for archaeology, not a live status board — the census above is
the maintained surface._
