Status, checked 2026-12-29 against `unstable` 3e958e4345: the words this file is named for are not built: `SUBJECT TO`, `NOTWITHSTANDING`, `DESPITE` and the others of §6.1 are not L4, nor is `APPLIES` (§9), nor a rule switched off by a recorded act (§11).
Built: `l4 lint`, which reports a rule whose citation says "subject to" or "notwithstanding" and whose definition does not carry it out (§12.1), and `UNLESS` at the head of a condition, which means `NOT` (§12.4, §12.5).
`main` has neither.

> The lint as built, for a reader who starts from `main` (checked 2026-12-30): [forgotten "subject to" and "notwithstanding"](../as-built/lint-overrides.md).

> **Status (older; re-audited 2026-08-28; the `Lexer.hs` references and the §12 bullets below updated 2026-12-17):** OPEN — none of the proposed override constructs are implemented.
>
> - `SUBJECT TO`/`NOTWITHSTANDING`/`DESPITE`/`EXCEPT WHEN`/`WITHOUT AFFECTING` are not lexer keywords (the `keywords` table is `jl4-core/src/L4/Lexer.hs:323-423`) and appear nowhere in core; no priority-graph or defeater machinery.
> - Only `UNLESS` exists as a keyword (`Lexer.hs:412`) but without the defeasibility semantics §6.1 proposes, and §12.4 (ANSWERED 2026-12-14) rules that it never gets them: `UNLESS` is strictly `AND NOT`. "Next Steps" items 2-5 remain unstarted.
> - §9 (`APPLIES`, added 2026-08-16) is likewise PROPOSED, not implemented — `APPLIES` is not a lexer keyword, and no per-provision applicability projections are derived anywhere in core.
> - §10 (corpus survey, added 2026-08-28) is a **measurement of existing corpora**, not a proposal; it discharges "Next Steps" item 1 for the read side. The line references above were re-verified on that date; the 2026-07-03 audit's `Lexer.hs:230-299`/`:298` had drifted.
>   They drifted again as the `keywords` table grew, and the two `Lexer.hs` references in the first two bullets were re-checked on 2026-12-17 at `76a8cc3630`: the table is `:323-423` and `UNLESS` is at `:412`.
> - §11 (defeasance by recorded act, added 2026-08-28) is likewise PROPOSED, not implemented — no power/immunity constructs and no ledger-consulting defeasible nodes exist in core.
> - §12 (rulings, added 2026-09-05) opens with the decision of that date, in §12.1 and §12.2.
>   §12.3, §12.4, §12.5 and §12.6 record later ones, listed below.
>   **§12.1 is expressly provisional**: Meng's own note, quoted verbatim at the head of §12.1, says the decision and its related work are temporary and that he expects actual keywords in the long run.
>   What §12.1 ruled is that the **first build is a derivation lint over the existing call graph, not syntax**.
>   It also declined five of §6.1's eight constructs on measurement (§12.4 declined a sixth, `UNLESS` with defeater semantics, and §12.6 undeclined one of the five, output modification, so five are declined now), and §12.2 narrows §10.8 S3.
>   The lint is **built** (2026-10-30, as `l4 lint`, in legalese/l4-ide#785) and is on `unstable`: legalese/l4-ide#931 carried it there and was merged on 2026-12-03, and #785 was closed unmerged on 2026-12-04 (see the status line at §12.1).
> - §12.3 (posed 2026-09-11 as a §11 on a branch, landed here after `unstable` grew its own §11 and §12)
>   records rulings **A1–A5**, the five the corpus survey forces. **All five ANSWERED** — A1–A4 on
>   2026-09-15, A5 on 2026-09-16 — on the APPLIES bench and in chat; the marks are in §12.3.3.
>   Nothing under §12.3 is implemented.
> - §12.4 (**ANSWERED 2026-12-14**) rules that `UNLESS` means `AND NOT` and nothing more, which declines §6.1's "`UNLESS` with defeater semantics", and that a burden-of-proof construct, if L4 takes one on, is a construct of its own (R2).
>   Its R3, a prefix `UNLESS b` that means `NOT b`, is built, and merged into `unstable` in #1079 (2cfcd0df4) on 2026-12-17.
> - §12.5 (the design: a loose `UNLESS` and a tight `NOT`) was planned by Meng by voice on 2026-12-14 and **RULED 2026-12-17**: `NOT` takes Python's placement (SET-OPERATORS-SPEC §18.4, R-NOT-2) and a leading `UNLESS` keeps precedence 1.
>   **What §12.4 and §12.5 build, R3 and the leading `UNLESS` at precedence 1, is built, together with R-NOT-2's tight `NOT`.**
>   Both were merged into `unstable` in #1079 (2cfcd0df4) on 2026-12-17.
>   R1 and R2 build nothing.
> - §12.6 (**ANSWERED 2026-12-15**) undeclines §6.1's output modification, which §12.1 had declined.
> - §13 (added 2026-12-15) is a **measurement of statute text** (§13.1–13.2: 361 passages, labelled by
>   language models of one family and checked by no human) followed by proposals (§13.3–13.7) and
>   five questions for Meng (§13.8), of which Q1, Q4 and Q5 were ruled on 2026-12-15, Q3 was answered
>   the same day (§12.6), and Q2 was ruled on 2026-12-16 (card Q2b, option D). Nothing in it is built; its companion
>   `jl4/experiments/subject-to-semantics.l4` shows the proposals in today's L4.
> - §3.5 (added 2026-12-22) is an **example**, a lease under a tenancy Act, of law overriding contract.
>   It lists what the example asks of a design; it proposes and rules nothing.

> **Prior art from the backend portfolio (added 2026-08-16):** two independently-implemented,
> battle-tested target-side defeasibility mechanisms — and one ratified interchange standard —
> now serve as existence proofs for the
> semantics this spec proposes, surfaced by the transpiler bridges:
>
> - **Catala's `label`/`exception` DAG** over default terms — formalised in F\*, with sibling
>   exceptions conflicting unless prioritised; Catala's own compiler flattens the priority
>   structure into total option-typed code, which is the piggyback route for any Catala→L4
>   import. See `CATALA-EXPORT-SPEC.md` §5.2 (draft PR #260).
> - **Blawx's defeat triples** (`overrules`/`blawx_defeated` over s(CASP)) — override structure
>   survives as data naming which section defeats which, i.e. exception relations without burden
>   attribution. See `BLAWX-EXPORT-SPEC.md` §1.1/§5.2 (draft PR #261).
> - **LegalRuleML's `Override`/`OverrideStatement` with the `StrictStrength`/`DefeasibleStrength`/`Defeater`
>   trio** (OASIS Standard, Core v1.0 §4.2.1, 2021-08-30) — the same strict/defeasible/defeater
>   design §5.2 below describes via Prakken & Sartor, ratified as an international standard with
>   an XML surface syntax and worked through lex specialis/superior/posterior. This proposal is
>   not inventing a mechanism; it is adopting the standardized one. See
>   `specs/research/LEGALRULEML-RESEARCH.md` §B(v).
>
> Consolidated here by the portfolio session per the one-file-one-editor convention
> (`specs/proposals/BACKEND-PORTFOLIO-SPEC.md` §8) while three bridge sessions were live.

# SUBJECT TO / DESPITE / NOTWITHSTANDING: Taxonomic Analysis and Specification

**Status:** Draft
**Author:** Research compilation for L4 language design
**Date:** 2025-01-23
**Revised:** 2026-06-17 — added §2.8–2.9 (override as aspect-oriented _advice_; amendment as homoiconic source rewrite + the modular-verification boundary), §5.5–5.6 (AOP; PROLEG / negation-as-failure), §6.5–6.6 (advice as the organizing principle; relationship to `TYPICALLY`).
**Revised:** 2026-08-16 — added §9 (`APPLIES`: the read side of override — the four-conjunct applicability decomposition, post-weaving semantics, closed-world elaboration and its cliff into homoiconicity, the _-plies_ philology) plus §9 references.
**Revised:** 2026-08-19 — §9.4 corpus quotes upgraded from schematic/paraphrase to verbatim: Companies Act 2006 s 724 replaces the invented two-step example, HRA 1998 s 10(1)(a)/(4) now quoted rather than paraphrased; both verified against legislation.gov.uk (in-browser — direct fetches are bot-walled).
**Revised:** 2026-09-16 — §12.3 records the five rulings the survey forces (A1–A5) as ANSWERED (posed 2026-09-11 as a §11 on a branch; renumbered on landing), each with its downstream forecast and its cost of being wrong, plus a proposed sequencing. §11.1 records that §10.2's lexer-hazard claim was withdrawn on checking the lexer, which weakened the main argument against a keyword; §11.2 adds the option §10.8 omitted — a verdict vocabulary in `jl4-core/libraries` rather than in the language. A1 (does `applies` include the in-force conjunct?) is flagged as the one ruling that does not defer. No ruling is decided; owner is Meng.
**Revised:** 2026-08-28 — added §10, the corpus survey (559 sites across `legalese/canon` and `legalese/l4-ide`): `appl*` is four verbs of which only half are applicability; encoders already hand-roll §9.5's projections; a Boolean `applies` was measured insufficient (a six-member verdict, arrived at by adversarial review); four Acts encode "cannot be applied on this evidence" four incompatible ways; all three R10 escapes have witnesses. Discharges "Next Steps" item 1 for the read side, answers §7.1 and §9.9.1 (which had cited a §8.1 that never existed), and re-verifies the drifted `Lexer.hs` line references.
**Branch:** mengwong/applies-corpus-survey (§10); docs/residual-sidebar (§11, PR #318); mengwong/spec-notwithstanding (original)
**Revised:** 2026-08-28 — added §11 (defeasance by recorded act: the discretionary override — Hohfeldian power/immunity typing, the three strengths of fiat, the ledger as defeater store, the control-effect / intuitionistic reading) plus §11 references. Same-day companions: `doc/concepts/legal-modeling/residual.md` (the residual bridge) and `paper/hohfeld-higher-order/DESIGN.md` (2026-08-28 addendum).
**Revised:** 2026-08-28 (later, same day) — §8.7's prior-art pass **run**; findings in new §11.6.2. The §11.6.1 citations are verified and five are corrected; the claim that the received view "did not go intuitionistic" is **demoted** (iALC; MIND), and the delta narrows to the control-effect join. §8.7 discharged; §11 references extended.
**Revised:** 2026-12-15 — added §13, the write side measured on statute text (361 passages, labelled by language models, adjudicated by one), with proposals that are not ruled: "despite a fact" as a `local` at one of three layers, ordered after-advice, and an override computed by search; plus `jl4/experiments/subject-to-semantics.l4`. Added §12.6: output modification is undeclined (ANSWERED 2026-12-15).
**Revised:** 2026-12-16 — §13.8 records Meng's rulings of 2026-12-15 on Q1 (option C, for a fact selector only), Q4 (option B, with C left open) and Q5 (option B, with C as the channel for solver answers), and §13's status, §13.4, §13.5 and §13.6 now say so; Q2 is marked but its record waits on one question back to Meng. Added §13.9, Q4's option B specified with option C beside it, proposed.
**Revised:** 2026-12-16 — §13.8 records Meng's ruling on card Q2b (option D, "A with provenance"), which replaced card Q2; the status header, §13's status, §12.6, §13.5, §13.8 Q4 and §13.9 now say so.

---

## 1. Introduction

This document catalogues the various uses of `SUBJECT TO`, `DESPITE`, and `NOTWITHSTANDING` in legal texts before proposing a formal semantics for L4. Legal drafters use these terms to express priority relations, exceptions, overrides, and conditional applicability. However, careful examination reveals these keywords serve multiple distinct semantic functions that must be disambiguated for computational purposes.

### 1.1 Motivation

L4 aims to formalize legal rules with mathematical precision. The keywords "subject to," "despite," and "notwithstanding" appear frequently in statutes and contracts, but their semantics are surprisingly complex:

- They establish **priority relations** between conflicting provisions
- They act as **input filters** that modify which cases a rule applies to
- They act as **output modifiers** that transform results under certain conditions
- They create **exception carve-outs** from general rules
- They signal **defeasibility** of conclusions

Without formal treatment, these constructs remain as informal comments in L4 code (as seen in the Singapore Data Protection Act example: `Subject to exceptions` IS A BOOLEAN`). This specification aims to promote them to first-class language constructs.

### 1.2 Key Insight: Directionality

The fundamental distinction between these keywords is **directionality** in document structure:

| Keyword           | Appears In                  | Points To        | Effect                      |
| ----------------- | --------------------------- | ---------------- | --------------------------- |
| `SUBJECT TO`      | Main/subordinate clause     | Exception clause | "I yield to that provision" |
| `NOTWITHSTANDING` | Exception/prevailing clause | Main clause      | "I override that provision" |
| `DESPITE`         | Exception/prevailing clause | Main clause      | Same as NOTWITHSTANDING     |

As noted in drafting literature: "notwithstanding looks back whilst subject to looks forward."

---

## 2. Taxonomy of Usage Patterns

Based on extensive analysis of legal texts, we identify **seven distinct semantic functions** these keywords serve. Each has different computational implications.

### 2.1 Priority Declaration (Pure Precedence)

**Pattern:** Establishing which of two potentially conflicting provisions prevails.

**Examples:**

```
-- SUBJECT TO form (in subordinate clause)
"The licensee may operate during normal business hours,
 SUBJECT TO the restrictions in Section 5."

-- NOTWITHSTANDING form (in prevailing clause)
"NOTWITHSTANDING Section 3, the Director may grant
 extensions in exceptional circumstances."
```

**Semantics:** When provisions A and B both apply to the same facts and yield conflicting conclusions, the priority declaration determines which conclusion holds.

**Computational model:**

```
priority(A, B) = B  -- "A SUBJECT TO B" means B wins conflicts
priority(A, B) = A  -- "A NOTWITHSTANDING B" means A wins conflicts
```

**Legal sources:**

- U.S. Supreme Court in _Cisneros v. Alpine Ridge Group_ (1993): "a 'notwithstanding' clause signals the drafter's intention that the provisions of the 'notwithstanding' section override conflicting provisions."
- Indian courts: Non obstante clauses "perform the function of removing impediments created by other provisions."

### 2.2 Exception/Carve-Out (Scope Limitation)

**Pattern:** Excluding certain cases from the scope of a general rule.

**Examples:**

```
"All employees are entitled to 20 days annual leave,
 SUBJECT TO the exclusions for part-time workers in Schedule 2."

"Vehicles must not exceed 30 mph,
 NOTWITHSTANDING which, emergency vehicles responding to calls
 may exceed this limit."
```

**Semantics:** The exception clause defines a subset of inputs for which the main rule does not apply (or applies differently).

**Computational model:**

```haskell
-- Main rule with exception
rule(x) =
  if exception_applies(x)
  then exception_result(x)  -- or: rule_does_not_apply
  else main_result(x)
```

**Key distinction from Priority:** Priority resolves conflicts between two independently applicable rules. Exception carve-outs prevent the main rule from applying at all to certain cases.

### 2.3 Condition Precedent (Triggering Condition)

**Pattern:** Making rule applicability contingent on another condition being satisfied.

**Examples:**

```
"Payment shall be made within 30 days,
 SUBJECT TO the goods having passed inspection."

"The agreement becomes effective on the Closing Date,
 SUBJECT TO all regulatory approvals having been obtained."
```

**Semantics:** The main obligation only arises if the condition is met. This is not an exception but a prerequisite.

**Computational model:**

```haskell
-- Condition precedent
obligation_exists(x) =
  condition_satisfied(x) && base_obligation_would_apply(x)
```

**Legal doctrine:** Courts distinguish conditions precedent (must happen before duty arises) from conditions subsequent (terminate existing duty). "Subject to" can signal either.

### 2.4 Proviso/Qualification (Output Modification)

**Pattern:** Modifying the conclusion or output of a rule rather than its applicability.

**Examples:**

```
"The tenant may make improvements to the property,
 SUBJECT TO obtaining landlord's written consent."

-- The right exists, but is qualified/constrained

"Benefits shall be paid monthly,
 NOTWITHSTANDING WHICH, the first payment may be pro-rated."
```

**Semantics:** The rule applies and produces a base result, which is then modified by the qualifying clause.

**Computational model:**

```haskell
-- Output modification
final_result(x) = modify(base_result(x), qualification(x))

-- Example: permission with constraint
may_improve(tenant) = Permission {
  action = Improve,
  constraint = RequiresConsent(landlord)
}
```

**Key distinction:** The rule applies; its output is transformed. Compare to Exception (rule doesn't apply) and Priority (rule's output is replaced).

### 2.5 Savings/Preservation Clause (Non-Interference)

**Pattern:** Declaring that a new provision does not affect existing rights or other provisions.

**Examples:**

```
"This Section 12 is SUBJECT TO and shall not limit or restrict
 the rights granted under Section 8."

"NOTWITHSTANDING the foregoing, nothing in this Agreement shall
 be construed to waive Party A's rights under the Master Agreement."
```

**Semantics:** An explicit declaration of non-conflict, preserving co-existence of provisions.

**Computational model:**

```haskell
-- Preservation: both provisions remain in force
-- No priority determination needed; they don't conflict
applies(section_12, x) = ... -- unchanged
applies(section_8, x) = ...  -- also unchanged
```

**Drafting note:** This is often defensive drafting to prevent unintended implied repeal.

### 2.6 Scope/Domain Restriction (Input Filter)

**Pattern:** Narrowing the domain of inputs to which a rule applies.

**Examples:**

```
"For the purposes of this Part,
 'employee' means any person employed under a contract of service,
 SUBJECT TO the exclusions in paragraph (b)."

"This regulation applies to all data controllers,
 NOTWITHSTANDING WHICH, controllers processing fewer than
 5000 records annually are exempt from Section 4."
```

**Semantics:** The rule's input domain is filtered before evaluation.

**Computational model:**

```haskell
-- Domain restriction
rule_applies_to(x) = in_base_domain(x) && not(excluded(x))

-- Or equivalently as a filter:
applicable_inputs = filter (not . excluded) base_domain
```

**Key distinction from Exception:** Input filtering happens before rule evaluation; exceptions can reference the rule's intermediate computations.

### 2.7 Defeasibility Marker (Rebuttable Conclusion)

**Pattern:** Signaling that a conclusion is provisional and may be defeated by new information.

**Examples:**

```
"A child born in the UK to British parents is British,
 SUBJECT TO any determination to the contrary under Section 40."

"The contract shall be deemed valid,
 NOTWITHSTANDING WHICH, either party may challenge validity
 on grounds of fraud or duress."
```

**Semantics:** The conclusion holds by default but can be overridden by defeating conditions discovered later.

**Computational model:**

```haskell
-- Defeasible rule
conclusion(x) =
  if defeating_condition(x)
  then defeated_result(x)
  else default_result(x)

-- With explicit uncertainty
conclusion(x) = Defeasible {
  default = default_result(x),
  defeaters = [defeating_condition_1, defeating_condition_2, ...],
  confidence = provisional
}
```

**Connection to default logic:** This aligns with Reiter's default logic and the notion of non-monotonic reasoning. See L4's existing `doc/default-logic.md`.

### 2.8 Unifying view: every override is _advice_ (B wraps A)

The seven functions in §2.1–2.7 read like seven mechanisms; they are better understood as **seven positions of one mechanism**. In "A `SUBJECT TO` B," B _wraps_ A. Borrowing the vocabulary of aspect-oriented programming (Kiczales et al.), B is **advice** applied at A's **join point**, and the _kind_ of advice determines which face of the taxonomy you see:

| Mode (what B changes)          | Advice kind | `proceed()` behaviour                | Subsumes                                             | Legal reading                                |
| ------------------------------ | ----------- | ------------------------------------ | ---------------------------------------------------- | -------------------------------------------- |
| A's **inputs / applicability** | `before`    | call A with transformed/guarded args | condition precedent (2.3), domain restriction (2.6)  | "subject to approval"; "for the purposes of" |
| A's **output**                 | `after`     | call A, then transform the result    | proviso / qualification (2.4)                        | "subject to obtaining consent"               |
| **whether A runs at all**      | `around`    | may _decline_ to call A              | priority (2.1), exception (2.2), defeasibility (2.7) | "notwithstanding"; "except when"             |
| **nothing** (explicit no-wrap) | identity    | always proceed, change nothing       | savings / preservation (2.5)                         | "without affecting"; "shall not limit"       |

The load-bearing primitive is `around`-advice's **`proceed()`**: B receives A as a _suspended computation_ and decides (a) whether to run it, (b) with what inputs, and (c) what to do with its result. (The OOP gloss is identical — B overrides A's method and may or may not call `super()`.) Everything in §2.1–2.7 is then a special case:

- **"Notwithstanding"** = around-advice that _declines_ `proceed()` — B's result replaces A's entirely.
- **"Subject to … provided that …"** = `before` (guard the input) composed with a **proviso** = `after` (transform the output).
- **Savings clause** = the _identity_ advice — an explicit declaration that B does **not** wrap A, defeating implied override (§4.4).
- **Defeasibility** (2.7) = around-advice whose decision to proceed depends on whether a defeater fired — i.e. NAF / default logic under the hood (§5.3, §5.6).

So the apparent seven collapse to **two boundary transforms (in, out) + one control decision (proceed?)** — the full override lattice. This also closes the loop with the regulative layer: the deontic clause `PARTY p MUST X SUBJECT TO (p SHANT Y) LEST Z` is exactly around-advice that, on the prohibited event Y, refuses `proceed()` and runs the handler Z. The cancellation-scope reading (structured concurrency) and the advice reading are the same construct.

### 2.9 The third mode: modifying A's _internals_ (amendment as homoiconic rewrite)

`before`/`after`/`around` all treat A as a **black box** — they touch only its inputs, its output, and whether it runs. A fourth, strictly more invasive mode modifies A's **internal logic**: _"in section A, the word 'X' shall be construed as 'Y'."_ Computationally this is a **macro / homoiconic source rewrite** — B receives A's _code_ (its AST), not its behaviour, and edits it. This is the exact shape of a **legislative amendment** (a textual/structural change), as distinct from an _override_ (a behavioural interception).

The distinction is a hard design boundary, because it decides whether modular verification survives:

|                | Behavioural override (boundary advice) | Textual amendment (internal rewrite) |
| -------------- | -------------------------------------- | ------------------------------------ |
| What changes   | A's _behaviour_ at runtime             | A's _text_                           |
| A in isolation | still readable / verifiable            | no longer meaningful on its own      |
| Composition    | A and B analysed separately            | must re-analyse the rewritten A′     |
| CS analogue    | decorator / middleware / AOP advice    | macro / quasiquotation / transform   |

**Design rule (the verification boundary).** Boundary advice (`before`/`after`/`around`) is first-class and statically analysable. Internal rewriting is **not** a runtime homoiconic mechanism; it is an explicit **source-to-source transform that _materialises_ a fresh, re-typecheckable `.l4` provision A′.** This mirrors how a _consolidated statute_ publishes the amended text rather than the amendment diff: you keep the full homoiconic power for amendments, but you materialise the result so the amended provision can still be read and verified standalone. (It is the same discipline the PROLEG→L4 transpiler adopts: emit concrete `.l4`, validate by re-running the typechecker — never trust an un-materialised transform.)

---

## 3. Related Legal Principles

### 3.1 Lex Specialis Derogat Generali

The principle that specific law overrides general law. When both apply to the same facts:

```
General rule: All vehicles must stop at red lights.
Specific rule: Emergency vehicles may proceed through red lights when responding.
```

This is an implicit priority relation. `NOTWITHSTANDING` makes it explicit.

### 3.2 Lex Posterior Derogat Priori

Later law overrides earlier law. Relevant when:

- Amendment acts modify existing statutes
- Contract amendments override original terms

### 3.3 Non Obstante (Latin Root)

The Latin term "non obstante" (notwithstanding) has a rich history in statutory interpretation, particularly in Indian and Commonwealth jurisdictions:

- Creates "overriding effect" over conflicting provisions
- Does NOT repeal conflicting provisions; merely displaces them for specific cases
- Must be interpreted in context of statutory purpose
- Cannot "whittle down" the principal provision it modifies

### 3.4 Provisos vs. Exceptions

Legal drafting distinguishes:

| Construct         | Function                     | Position                      |
| ----------------- | ---------------------------- | ----------------------------- |
| **Proviso**       | Qualifies the main provision | Introduced by "provided that" |
| **Exception**     | Carves out cases from scope  | Can appear anywhere           |
| **Saving clause** | Preserves existing rights    | Usually at end                |

A proviso "must be read and understood in conjunction with the main provision" while an exception "operates independently."

### 3.5 Law over contract: a lease and the tenancy Act behind it

**Added 2026-12-22, at Meng's request; an example to design against, not a proposal and not a ruling.**
Meng, 2026-12-22, on putting the same events to many published leases and asking what each lease says and what the local law allows: "Oh this would be a great test of our defeasibility logic support. If only we had better defeasibility logic support. Add a note to the notwithstanding spec saying this is a great example of law overriding contract."

A residential lease is a great example of law overriding contract.
§3.1 and §3.2 rank rules by how specific and how recent they are; here they are ranked by where they come from (_lex superior_), and the ranking is written in the statute.

Three Acts, read on 2026-12-22 in the text that `legalese/commons` holds:

- **Queensland**, Residential Tenancies and Rooming Accommodation Act 2008, s 54, ranks three layers.
  Where a provision of the Act is inconsistent with a term of the agreement, "the provision prevails and the term is void to the extent of the inconsistency" (s 54(1)); where a standard term is inconsistent with a special term, the standard term prevails in the same way (s 54(2)).
  The standard terms are the ones prescribed by regulation (s 55) and the special terms are those that are neither standard nor put in by section 52(1) (s 56), so the order is Act, then standard terms, then special terms.
  Section 52 also puts the Act's duties and entitlements into the agreement as terms, even where the written agreement leaves them out.
- **New Zealand**, Residential Tenancies Act 1986, s 11, is headed "Act generally to apply despite contrary provisions".
  A contrary term is of no effect unless the Act expressly permits it or the Tribunal is satisfied that it should be permitted.
  The override runs one way: a landlord may waive rights or take on more than the Act requires, and a tenant's waiver is of no effect.
- **Western Australia**, Residential Tenancies Act 1987, s 82(1): "Except as provided under this Act", an agreement inconsistent with a provision of the Act is "to that extent void and of no effect".

What the example asks of any design here:

1. **The overridden text does not know that it is overridden.**
   The lease need have no `SUBJECT TO`, and may not mention the Act at all.
   The override is declared only on the winning side, over documents that need not have existed when it was written, so it cannot be an edge that the lease's encoding has to carry.
2. **It covers a whole class of targets.**
   "A term of a residential tenancy agreement" names every term of every such agreement, and not a numbered section.
3. **It may apply only "to the extent of the inconsistency".**
   Queensland says so, and Western Australia says "to that extent"; New Zealand's s 11 states no such limit.
   Where there is that limit, a cap on a fee may cut the fee and leave the clause, which is output modification (§2.4, undeclined in §12.6) and not removal.
4. **Whether two provisions are inconsistent is itself a question.**
   A lease that gives the tenant more than the Act does not conflict with a floor.
   A comparison has to know whether the Act sets a floor, a ceiling, a fixed rule or only a default.
5. **The ranking has layers** (Queensland's three), so one priority between two provisions is not enough.
6. **A tribunal or court can switch the override off** for one case (New Zealand, s 11(1); Western Australia, s 84), which is the recorded act of §11.
7. **Both answers matter to the reader.**
   "The lease says three months' rent" and "the law does not allow it" are each worth reporting, with the section that makes the difference.
   An evaluator that returns only the winning answer loses what the reader came for, so the losing answer needs a name.
   §13.9 names levels of the weave inside one instrument; a lease and an Act are two, which it leaves to `HOMOICONICITY-SPEC.md` R10.

Nothing in this section is built.
Today an encoder can answer the two questions separately and compare the answers with an ordinary rule.
That works for a fixed list of questions, and it does not let the Act's encoding override a lease that was encoded without it.

---

## 4. Problematic Patterns and Ambiguities

### 4.1 Scope Ambiguity

```
"NOTWITHSTANDING anything to the contrary in this Agreement..."
```

What does "anything" include? All provisions? Only provisions in the same Part? The drafter may not have fully enumerated the provisions being overridden.

**Recommendation:** Require explicit references: `NOTWITHSTANDING Section 5.2`

### 4.2 Circular Priority

```
Section A: "NOTWITHSTANDING Section B, ..."
Section B: "NOTWITHSTANDING Section A, ..."
```

Two mutually-overriding provisions create a paradox.

**Computational solution:** Detect cycles in priority graph; flag as error.

### 4.3 Layered Exceptions

```
Rule: All employees get 20 days leave
  Exception 1: Part-time workers get 10 days
    Exception to Exception 1: Part-time workers with 10+ years get 20 days
      Exception to Exception to Exception 1: Unless they declined in writing
```

Deep nesting creates comprehension problems.

**Computational solution:** Flatten to decision tree; verify completeness.

### 4.4 Implicit vs. Explicit Override

Sometimes override is implied by document structure (later provision implicitly overrides earlier). Other times it's explicit. Mixing modes in the same document creates confusion.

### 4.5 The "Despite" Alternative

"Despite" is semantically equivalent to "notwithstanding" but:

- Less formal/legalistic
- Fewer ambiguity issues (not confused with "subject to")
- Preferred by plain language advocates

Both words also take a fact rather than a provision as their object ("notwithstanding that an appeal is pending"), which §1.2's table does not list; §13.2 measures it and §13.4 proposes its semantics.

---

## 5. Comparison with Other Formalisms

### 5.1 Catala

The Catala language (catala-lang.org) handles exceptions with explicit scope labels:

```catala
scope IncomeTax:
  definition tax equals income * 0.20

  exception definition tax under condition
    income < 10000
  equals 0
```

Exceptions are tied to specific definitions, with explicit conditions.

### 5.2 Defeasible Logic

Formal defeasible logic systems (Prakken, Sartor) use:

- Strict rules: `A -> B` (cannot be defeated)
- Defeasible rules: `A => B` (can be defeated)
- Defeaters: `A ~> ~B` (attacks but doesn't establish)
- Priority ordering on rules

### 5.3 Answer Set Programming

ASP handles exceptions through negation as failure:

```prolog
flies(X) :- bird(X), not abnormal(X).
abnormal(X) :- penguin(X).
```

### 5.4 Contract-Specific Languages (CSL, etc.)

Contract specification languages like CSL use temporal operators and explicit breach/fulfillment states rather than override semantics.

### 5.5 Aspect-Oriented Programming (the wrapping model)

AOP (Kiczales et al., 1997; AspectJ) is the most direct computational model for §2.8. _Advice_ (`before` / `after` / `around`) runs at _join points_ selected by a _pointcut_; `around` advice's `proceed()` decides whether and how to invoke the wrapped code. The mapping is exact: the override clause is the advice, the **explicit cross-reference** ("`NOTWITHSTANDING` Section 5.2") is the pointcut selecting A, and "notwithstanding" is `around` advice that declines to `proceed()`. AOP also supplies the cautionary note — unrestricted pointcuts make programs hard to reason about, the analogue of §4.1's "anything to the contrary," which is why §6.5 insists on explicit join-point references.

### 5.6 PROLEG and the negation-as-failure gloss

PROLEG (Satoh et al., JURISIN 2010) is a pointed precedent for how to _surface_ defeasibility. It deliberately **refuses to expose first-class negation-as-failure**; instead a rule carries named exceptions — `H <= B`, `exception(H, E)`, with exceptions-to-exceptions for counter-rebuttals — and the "no applicable exception" step (the NAF) is hidden inside the meta-interpreter. The documented motive is familiarity: "general rule + exceptions" is how _lawyers_ reason; it is equally how _imperative programmers_ read "default behaviour + exception handling," and how _logicians_ read default logic — one construct, three familiar audiences.

The deeper lesson for `SUBJECT TO`: legal negation/override is **never neutral**. `exception(H, E)` is strictly more expressive than `H :- …, not E`, because it also records _who bears the burden_ of establishing the exception (plaintiff proves the rule's facts; defendant the exception; plaintiff the counter-exception) — information that bare NAF erases. So an L4 override construct should be able to **carry the burden allocation**, not just the truth condition. (L4's PROLEG bridge maps `exception(H, E)` → `… AND NOT E` for decision-only fidelity — sound only when the signed dependency graph is **stratified** — and preserves the burden layer separately; see the PROLEG↔L4 transpiler notes and `TYPICALLY-DEFAULTS-SPEC.md` for the presumption side.)

---

## 6. Observations for L4 Language Design

### 6.1 Multiple Constructs Needed

The seven semantic functions identified suggest L4 needs multiple distinct constructs, not a single overloaded keyword:

| Function               | Suggested L4 Construct                                | Disposition (§12.1, 2026-09-05; Defeasibility §12.4, 2026-12-14; Output modification §12.6, 2026-12-15) |
| ---------------------- | ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| Priority declaration   | `SUBJECT TO` / `NOTWITHSTANDING` as explicit priority | **not ready to be spelled**                                                                             |
| Exception carve-out    | `EXCEPT WHEN` clause                                  | **declined on measurement**                                                                             |
| Condition precedent    | `REQUIRES` or `GIVEN THAT`                            | **declined on measurement**                                                                             |
| Output modification    | `QUALIFIED BY` or modifier syntax                     | **undeclined 2026-12-15, §12.6**                                                                        |
| Preservation           | `WITHOUT AFFECTING`                                   | **declined on measurement**                                                                             |
| Domain restriction     | Input type constraints                                | **declined on measurement**                                                                             |
| Defeasibility          | `UNLESS` with defeater semantics                      | **declined 2026-12-14, §12.4**                                                                          |
| Applicability citation | `APPLIES` — reads the woven result (§9)               | separate ruling, not taken                                                                              |

> **Amended 2026-09-05 — see §12.1.** The sentence above ("L4 needs multiple distinct constructs")
> is not what was ruled. **Five of the eight are declined on measurement, none of the remaining
> three is being built as syntax, and the first build is a derivation lint over the call graph that
> adds no construct at all.** The disposition column is the record; read it before quoting the row
> beside it. Meng's note scoping the whole ruling as provisional is at the head of §12.1.
>
> **Added 2026-12-17.** The Defeasibility row's disposition dates from 2026-12-14, after the note above was written: §12.4 declined it, which made six declined. §12.6 undeclined output modification on 2026-12-15 (the next note), so five are declined and three are not (output modification, `SUBJECT TO` / `NOTWITHSTANDING`, and `APPLIES`).

> **Amended 2026-12-15 — see §12.6.** Output modification is undeclined, so four of the five
> declined on 2026-09-05 remain declined.

### 6.2 Reader-Friendliness

Following drafting best practices:

- Prefer `SUBJECT TO` in the subordinate clause (alerts reader to exception)
- Use explicit section references, not "anything to the contrary"
- Consider whether exception or condition precedent is the right model

### 6.3 Composition with Existing L4 Features

L4 already has:

- `CONSIDER` / `WHEN` for conditional logic
- `MEANS` / `DECIDE` for definitions
- Optional/Maybe types for missing information
- `OTHERWISE` for defaults

New constructs should compose naturally with these.

### 6.4 Type-Level Considerations

Override semantics may need type-level representation:

- A "defeasible Boolean" that can be defeated
- A "provisional result" that may be superseded
- Priority annotations on rules

### 6.5 The advice model as the organizing principle

§2.8 suggests L4 should expose override not as seven keywords but as **advice with an explicit kind and an explicit join point**:

```
-- PROPOSED: override as explicit, analysable advice
A SUBJECT TO B            -- around: B may decline to proceed (full override / "notwithstanding")
A PROVIDED THAT g         -- before: guard the input (PROVIDED already exists)
A QUALIFIED BY q          -- after:  transform the output (proviso)
A WITHOUT AFFECTING C     -- identity: explicit non-wrap (savings clause)
```

Each names the **target provision explicitly** (the pointcut), so the override graph is inspectable — directly enabling the acyclicity/completeness checks of §4.2 and Open Question §7.5. Internal amendments are a separate, _materialising_ form (§2.9):

```
-- PROPOSED: textual amendment → emits a fresh, re-typechecked provision A′
AMEND A REPLACING `X` WITH `Y`
```

### 6.6 Relationship to TYPICALLY (defaults are the simplest advice)

A rebuttable presumption (`TYPICALLY`, see `TYPICALLY-DEFAULTS-SPEC.md`) is just the _weakest_ `before`-advice: it supplies a **missing input** before A runs. This unifies the two specs along a single axis of increasing strength:

| Construct                        | Advice kind    | What it touches                        |
| -------------------------------- | -------------- | -------------------------------------- |
| `TYPICALLY v`                    | `before`       | fills an _absent_ input with a default |
| `PROVIDED g`                     | `before`       | _guards_ an input / applicability      |
| `QUALIFIED BY q`                 | `after`        | transforms the _output_                |
| `SUBJECT TO` / `NOTWITHSTANDING` | `around`       | controls _whether A runs_              |
| `AMEND`                          | source rewrite | edits A's _internals_ (materialised)   |

Defaults, provisos, and overrides are therefore not separate features but points on one advice lattice — a single mental model for the whole "subject to" family, with the burden-of-proof attribution (§5.6) as an orthogonal annotation each can carry.

---

## 7. Open Questions

1. **Granularity:** Should override apply to entire rules or individual conclusions? On the read
   side this is **measured** (§10.7): the corpus cites whole Acts, sections, subsections,
   paragraphs, lettered limbs and separate instruments, so projections must attach to every
   labelled node. The write side is not yet measured.

2. **Temporal dynamics:** Can priority change over time? (e.g., grace periods)

3. **Procedural vs. substantive:** Do these keywords affect how rules are evaluated (procedure) or what they mean (substance)?

4. **Explanation generation:** How should evaluation traces explain override decisions?

5. **Verification:** Can we statically verify that override relations are acyclic and complete?

6. **Interoperability:** How do these map to other legal formalization languages?

7. **Applicability reads:** the `APPLIES` read side raises its own set — see §9.9.

---

## 8. Next Steps

1. **Gather corpus examples:** Collect real statutory and contract examples using each pattern —
   **done for the read side, §10** (559 sites across two corpora, 2026-08-28); the write-side
   classification into the seven roles of §2.1-2.7 is still outstanding, for the reason §10.2
   gives. _(2026-12-15: done for statute text, as model labels that no human has checked, in §13.)_
2. **Propose concrete syntax:** Design L4 keyword syntax for each semantic function
3. **Define formal semantics:** Specify evaluation rules precisely
4. **Implement prototype:** Add to L4 parser and evaluator
5. **Test with real documents:** Validate against British Nationality Act, PDPA, etc.
6. **Prototype the read side (§9):** derive per-provision `inScope` / `excluded` / `triggered` / `applies` / `satisfied` projections during elaboration, and pilot them on the Contracts (Rights of Third Parties) Act 2001 (§9.4), whose nine sections exercise every role in the design.
7. **Prior-art verification pass for §11 (research) — RUN 2026-08-28; findings in §11.6.2.** The pass confirmed the §11.6.1 mirror, corrected five citations, demoted the "the received view did not go intuitionistic" claim, and left the control-effect join (§8.7(b)) as the surviving delta. Unresolved paywalled items are listed as dead ends at the end of §11.6.2 and still block the specific citations they name. What was searched: (a) deontic logic / normative systems in constructive type theory, (b) control operators or algebraic effects applied to legal or normative reasoning, (c) LogiKEy (Benzmüller–Parent–van der Torre — expected classical HOL, confirm), (d) Agda/Coq/Lean deontic formalisations, (e) **authorization logics** (§11.6.1: ABLP `says`/speaks-for; `says` as lax modality/monad via DCC and Garg–Abadi; Garg–Pfenning constructive authorization logic; Appel–Felten proof-carrying authorization; Aura; Delegation Logic; SPKI/SDSI; SecPAL/DKAL/Binder), and (f) **database authorization semantics** (Griffiths–Wade 1976; Fagin 1978 revocation correction; SQL-standard `CASCADE`/`RESTRICT`; XACML combining algorithms) — verifying the recalled citations in §11.6.1 and executing its repositioning instruction if they hold. Posture per `paper/hohfeld-higher-order/DESIGN.md`, whose own deep-research pass demoted its headline claim: concede-then-claim must be re-earned here. **It was: the pass demoted one claim and widened another.**

---

## 9. APPLIES: Citing Applicability (the Read Side of Override)

> **Status (2026-08-16):** PROPOSED, not implemented. `APPLIES` is not a lexer keyword (zero
> occurrences in `jl4-core/src/L4/Lexer.hs`), and no per-provision applicability projections are
> derived anywhere in core. Recorded here because this spec's own semantic models already lean on
> an informal `applies(section, x)` meta-predicate (§2.5, §2.6) without ever defining it — and
> because the write side (§2.8, §6.5) and this read side are one machinery that should be designed
> together.

### 9.1 The phenomenon

Legal texts routinely condition one provision on the **applicability of another provision**, cited
by its label:

> "Subsections (2) to (5) apply where proceedings for the enforcement of a term of a contract are
> brought by a third party in reliance on section 2."
> — Contracts (Rights of Third Parties) Act 2001 (Singapore), s 4(1)

This is a mild homoiconicity: `section 2` is a term in the instrument's own domain of discourse,
and _applies_ is a predicate **about a rule**, evaluated against the case at hand. Since L4
renders a constitutive rule as `antecedent IMPLIES consequent`, the tempting one-line expansion is

> "section A.1 applies" ≡ "the antecedent of A.1's `IMPLIES` holds"

That is one of the readings drafters intend — and not the most common one. Getting `APPLIES` right
requires a fuller expansion.

### 9.2 The four-conjunct decomposition

"Provision S applies to case c at time t" decomposes into up to four independently owned tests:

| #   | Conjunct           | Question answered                                                | Owning machinery                                                                       |
| --- | ------------------ | ---------------------------------------------------------------- | -------------------------------------------------------------------------------------- |
| 1   | `inForce S t`      | Is S part of the instrument version in force at t?               | temporal axis: `EVAL … UNDER RULES EFFECTIVE AT` (`TEMPORAL_EVAL_SPEC.md`)             |
| 2   | `inScope S c`      | Does c fall within S's own application provisions?               | von Wright's _condition of application_; explicit "Application" sections               |
| 3   | `NOT excluded S c` | Does no carve-out, override, or disapplication displace S for c? | this spec: §2.1 priority, §2.2 exceptions, §2.6 domain restriction — i.e. woven advice |
| 4   | `triggered S c`    | Does S's operative antecedent hold of c?                         | the `IMPLIES` antecedent                                                               |

Different citation forms mean different prefixes of the conjunction:

| Citation form                                     | Usual meaning                                                      |
| ------------------------------------------------- | ------------------------------------------------------------------ |
| "This section applies where X" (self-declaration) | S _defining_ its own conjunct 2 (often folding conjunct 4 into it) |
| "Where section 5 applies, the person must …"      | conjuncts 1–3 — the operative antecedent is still to come          |
| "if the exemption in section 5 applies"           | all four conjuncts                                                 |
| "section 5 does not apply where Y"                | not a read at all — a **write** to conjunct 3 (§2.2)               |

Conjunct 1 is why _applies_ is inherently time-indexed: a provision has separate temporal
dimensions of existence, force, and applicability (Hernández Marín & Sartor 1999), a separation
the Akoma Ntoso legislative-XML metadata model likewise hard-codes as distinct force / efficacy /
application intervals. L4 already owns this axis through the four `EVAL` pins; `APPLIES` composes
with it rather than re-inventing it.

### 9.3 Post-weaving semantics: APPLIES reads the woven rule

§2.8 models every override as advice woven around a target provision. `APPLIES` must be evaluated
**after weaving**: when CRTPA s 4(1) says "in reliance on section 2", it means section 2 _as
limited by_ s 7's exceptions and s 3's variation regime — never the naked text of s 2.

This yields the duality this section exists to record:

- `SUBJECT TO` / `NOTWITHSTANDING` / `EXCEPT WHEN` / `WITHOUT AFFECTING` (§6.5) are **writes**:
  advice that edits conjuncts 2–3 (or wraps the output).
- `APPLIES` is the **read**: would the woven provision fire on this case?

One machinery, two ends. In advice vocabulary, conjunct 2 is the provision's own `before` guard,
conjunct 3 is the accumulated foreign `around` advice declining to `proceed()`, conjunct 4 is the
body's antecedent, and conjunct 1 selects _which version_ of provision-plus-advice gets woven at
all. It follows that the applicability-citation graph and the override graph of §4.2 are the
_same graph_, sharing one acyclicity/stratification check (§9.6).

### 9.4 Drafters already write the decomposition

The strongest argument that `APPLIES` deserves surface syntax: modern drafting already factors
provisions this way. The standard two-step idiom writes the applicability predicate and the
operative rule as separate subsections — verbatim, Companies Act 2006 (UK) s 724 (Treasury
shares):

> "(1) This section applies where– (a) a limited company makes a purchase of its own shares in
> accordance with Chapter 4, and (b) the purchase is made out of distributable profits. \[…]
> (3) Where this section applies the company may— (a) hold the shares (or any of them), or
> (b) deal with any of them, at any time, in accordance with section 727 or 729."

— in line with drafting guidance (OPC) that the main proposition should not be buried among its
conditions. The same section then reads its own predicate **retrospectively**: treasury shares
are, per s 724(5)(a), shares that "were (or are treated as having been) purchased by it in
circumstances in which this section applies" — an evaluation of `applies` at the past time of
purchase, which is conjunct 1 of §9.2 doing real work (and grist for §9.9.4). Human Rights Act
1998 (UK) s 10 self-declares in the same style — "This section applies if— (a) a provision of
legislation has been declared under section 4 to be incompatible with a Convention right …" —
an applicability condition that cites the _exercise of another section's power_ — and s 10(4)
extends it: "This section also applies where the provision in question is in subordinate
legislation and has been quashed, or declared invalid, by reason of incompatibility with a
Convention right …".

The Singapore Contracts (Rights of Third Parties) Act 2001 exhibits the whole design in nine
sections:

| Provision | Text (abridged)                                                                           | Role in this design                                                |
| --------- | ----------------------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| s 2(1)    | "Subject to the provisions of this Act, a person who is not a party … may … enforce …"    | the operative rule, opening with a global acknowledgment of writes |
| s 4(1)    | "Subsections (2) to (5) apply where proceedings … are brought … in reliance on section 2" | the read: an applicability gate                                    |
| s 5       | "Section 2 does not affect any right of the promisee …"                                   | savings = identity advice (§2.5, §2.8)                             |
| s 7       | "Section 2 does not confer any right … in the case of a contract on a bill of exchange …" | a pure write-side section: serial edits to s 2's exclusion set     |

Two structural observations. First, the citable unit is any labelled node — s 4(1) gates
_subsections_ — so the projections of §9.5 must attach to every structural node, not only `§`
provisions. Second, isomorphic formalization (Bench-Capon & Coenen) wants each of these provisions
represented as its own unit; the derived-projection design gives that for free, since s 7's
clauses remain separate writes rather than being inlined into s 2's text.

### 9.5 Proposed elaboration: derived projections under a closed world

For every labelled provision `S`, the elaborator derives a record of projections:

```l4
-- Conceptually: every labelled provision
§ `S`
GIVEN c IS A Case
DECIDE ...            -- operative rule: triggered c IMPLIES effect c

-- elaborates to derived projections:
--   `S inScope`   : Case -> BOOLEAN   -- its own Application provisions        (conjunct 2)
--   `S excluded`  : Case -> BOOLEAN   -- accumulated from foreign advice:
--                                     --   SUBJECT TO / NOTWITHSTANDING /
--                                     --   EXCEPT WHEN write here              (conjunct 3)
--   `S triggered` : Case -> BOOLEAN   -- the operative antecedent              (conjunct 4)
--   `S applies`   : Case -> BOOLEAN   -- inScope AND NOT excluded AND triggered,
--                                     --   under the version selected by       (conjunct 1)
--   `S satisfied` : Case -> BOOLEAN   -- the compliance projection (§9.8)
```

with a surface citation form along the lines of:

```l4
GIVEN c IS A Case
DECIDE `enhanced duty applies to` c IF
      `Section 2` APPLIES TO c        -- read side: the woven, in-force Section 2
  AND `additional condition` c
```

Design notes:

- **Explicit argument passing.** S's projections are functions of S's `GIVEN`s; the citing site
  supplies them. Implicit capture by name coincidence would be fragile and unhygienic.
- **Projection selection.** Which prefix of the four conjuncts a bare `APPLIES` denotes is open
  (§9.9.1); explicit qualifiers are the conservative default until the corpus survey answers.
- **`satisfied` = complies.** For a constitutive rule, truth of the whole conditional; for a
  regulative rule, absence of violation — the Andersonian reduction (Anderson 1958; Meyer 1988),
  connecting to the deontic status machinery of `HOMOICONICITY-SPEC.md` R1.

**Closed-world elaboration.** Within one instrument the provision universe is closed at compile
time, so every `APPLIES` citation elaborates to ordinary first-order calls — no reification, no
runtime rule registry. Even "anything in this Part" (§4.1) becomes a finite conjunction over known
provisions: §4.1's recommendation of explicit references turns from a prohibition into a
compile-time expansion. Three citation forms fall off this cliff into genuine homoiconicity
(`HOMOICONICITY-SPEC.md` R10):

1. **Open quantification across instruments** — "subject to any other written law" ranges over
   provisions the compiler cannot enumerate.
2. **Application with modification** — "section 5 applies as if the reference to X were a
   reference to Y", and the whole _mutatis mutandis_ genre. This is not a predicate read but a
   rewrite of the reified rule followed by a read of the rewrite. Under the verification boundary
   of §2.9 it is handled as an `AMEND`-style **materialisation**: produce S′, re-typecheck it,
   then read `S′ applies`. Within one instrument this stays static; modifying _another_
   instrument's text requires that instrument's reified AST.
3. **Provisions created or modified at runtime** (`HOMOICONICITY-SPEC.md` R2–R7), whose
   applicability is a query over the runtime registry, not a static call.

### 9.6 Static checks: the applicability graph must be stratified

Quotation of applicability invites paradox:

```
Section A: "This section applies where section B does not apply."
Section B: "This section applies where section A does not apply."
```

This is the non-stratified negation-as-failure shape: no unique model. Because §9.3 makes the
read edges part of the same graph as §4.2's override edges, one compiler pass covers both: build
the provision-citation graph (positive and negative `applies` edges plus advice edges), require
stratification of the negative edges (the same condition §5.6 already imposes on the PROLEG
bridge), and reject or warn on violation. Precedent: Sergot et al.'s British Nationality Act
formalisation ran statutory cross-references through negation as failure and depended on exactly
this discipline; the BNA's own "This section applies to a person who …" style is the two-step
idiom of §9.4.

### 9.7 Prior art

The decomposition is old; the contribution here is wiring it into one language surface.

- **Condition of application as a separate norm component** — von Wright (1963) distinguishes a
  norm's _condition of application_ from its content: conjunct 2 predates us by sixty years.
- **Applicable vs applying** — Hage's Reason-Based Logic (Hage 1996, 1997; Verheij 1996) makes
  precisely the distinction between a rule being _applicable_ (conditions satisfied) and the rule
  _applying_ (consequence attaching), with applicability only a **defeasible reason** for
  application. The gap between the two is where conjunct 3 — and §2.7's defeasibility — lives.
- **Applicability as an object of argument** — Prakken & Sartor (1996) let parties argue about
  whether a rule applies and which rule prevails, making applicability and priority first-class
  moves rather than fixed metadata.
- **Temporal dimensions of validity** — Hernández Marín & Sartor (1999) separate a norm's
  existence, force, and applicability in the event calculus; Akoma Ntoso encodes force / efficacy
  / application as distinct intervals. Conjunct 1.
- **Provisions that modify provisions** — Governatori, Palmirani, Riveret, Rotolo & Sartor (2005)
  and Governatori & Rotolo (2010) give formal semantics for norm modification, abrogation, and
  annulment: the write side taken to its limit, and the formal backdrop for §2.9 and §9.5(2).
- **Mechanised statutory cross-reference** — Sergot et al. (1986) on the BNA is the founding
  precedent for evaluating "applies"-style cross-references computationally.
- **Isomorphism** — Bench-Capon & Coenen (1992): represent each source provision as its own
  knowledge-base unit. Application provisions and exception sections earn their own projections
  (§9.4) precisely on this principle.

### 9.8 Philological note: the _-plies_ family

_Applies_, _implies_, _complies_: the shared tail suggests one Latin root, and for two of the
three it is real. _Apply_ < _applicare_ (_ad_ + _plicare_), **to fold onto** — the rule folded
onto the facts. _Imply_ < _implicare_ (_in_ + _plicare_), **to fold in** — the consequent folded
into the antecedent. But _comply_ is a false member of the club: it descends from _complēre_,
**to fill up** (the root of _complete_), reaching English via Italian _complire_ / Spanish
_cumplir_, and drifted into the _-ply_ spelling by attraction to _ply / pliant_. The near-miss is
semantically perfect: you do not fold an obligation — you **fill** it. Performance fills the hole
in the world that an obligation opens, which is the Andersonian reduction again: to comply is to
stay violation-free.

So the trio maps exactly onto the projections of §9.5:

| Word     | Root                   | Projection                               |
| -------- | ---------------------- | ---------------------------------------- |
| applies  | _applicare_, fold onto | `S applies` — the rule reaches this case |
| implies  | _implicare_, fold in   | the connective inside the rule           |
| complies | _complēre_, fill up    | `S satisfied` — the obligation is filled |

And the evaluator's trace output is the family's fourth member: _explicate_ (_ex_ + _plicare_),
to **unfold**.

### 9.9 Open questions specific to the read side

1. **Default projection:** which prefix of the four conjuncts does a bare `APPLIES` denote?
   **Measured in §10** (2026-08-28), which finds that no single prefix serves and that a Boolean
   return is the wrong shape — see §10.4. The design choice that follows is open, and is being
   taken with Meng as part of the concrete-syntax work (§8 item 2).
2. **Defeasible reads:** Reason-Based Logic says applicability is only a _reason_ for
   application. Should `S APPLIES` return the defeasible Boolean of §6.4 rather than a plain one,
   so a later defeater can rebut the read itself?
3. **Stable labels:** reads must survive renumbering of the cited provision — ties into
   exactprint and the `AMEND` materialisation story (§2.9).
4. **Reading events, not predicates:** HRA s 10 triggers on a declaration _made under_ section 4
   — a read of another provision's **output event** in the regulative trace, not of a static
   predicate. How does `APPLIES` interact with the ledger (`RECORD`/`ATTEST`) and the LTS?
   CA 2006 s 724(5)(a) is the temporal form of the same question: shares "purchased by it in
   circumstances in which this section applies" evaluates `applies` **as of the past purchase**,
   i.e. a conjunct-1-pinned read against the trace.
5. **Cross-instrument reads:** "applies for the purposes of this Act" versus reading another
   instrument entirely — is that an `IMPORT` of the other instrument's projections, pinned to a
   version via conjunct 1?

---

## 10. Corpus survey (measured 2026-08-28)

> **Status:** MEASUREMENT, not a design. Every number below was counted on `legalese/canon`
> @ `2589fdd` (branch `mengwong/drafts`) and `legalese/l4-ide` @ `81f0f752` (`origin/unstable`),
> and every quotation was read in its source file. Nothing here is implemented; §10.8 separates
> what the measurement settles from what it hands to the syntax decision (§8 item 2).

§8 item 1 has asked since January for a corpus of real override and applicability usage, and
§9.9.1 could not be answered without one. This section is that survey. It also discharges §8
item 1 for the read side; the write-side role classification (§2.1–2.7) remains partly open, for
the reason given in §10.2.

### 10.1 What was surveyed

Two corpora, all `.l4` files:

| Corpus                                                               | Files | Files touching the idiom | Matching lines |
| -------------------------------------------------------------------- | ----- | ------------------------ | -------------- |
| `legalese/canon` (`subjects/**`)                                     | 20    | 10                       | 274            |
| `legalese/l4-ide` (`jl4/examples/legal/**`, `paper/case-studies/**`) | 20    | 20                       | 285            |

reproducible with

```bash
grep -rn --include='*.l4' -iE '(subject to|notwithstanding|despite|(section|subsection|paragraph|this [A-Za-z]+) applies|applies (to|where|if|in|for)|does not apply|shall not apply)' <paths>
```

Six jurisdictions are represented (Singapore, Jersey, England & Wales, the United States, and the
Jersey COVID orders' references to the Mental Health (Jersey) Law), across primary legislation,
subordinate legislation, and one federal regulation.

### 10.2 `appl*` is four verbs, and only half of them are applicability

Deduplicating every backtick-quoted L4 identifier containing `appl*` across both corpora gives
**130 distinct names**. Hand-classified, they divide:

| Sense                                                          | Count | Example                                                                    |
| -------------------------------------------------------------- | ----- | -------------------------------------------------------------------------- |
| **applicability read** — does provision P reach case c?        | 64    | `` `s 27 — this section applies to the person` ``                          |
| **applicability write** — another instrument dis/applies P     | 3     | `` `an Order under Article 5(3) disapplies paragraph (2) …` ``             |
| **applicability, epistemically blocked** (§10.5)               | 2     | `` `… not being in evidence, section 4 cannot be applied` ``               |
| _subtotal: applicability_                                      | _69_  |                                                                            |
| **petition** — to apply _to a court or registrar_ for an order | 41    | `` `the guardian may apply to the court under section 7(4)` ``             |
| **appropriation** — to apply _property or funds_ to a purpose  | 15    | `` `apply the remaining property for the preserved charitable purposes` `` |
| **execution** — to apply _a rule or test_ to facts             | 5     | `` `The charity test applied` ``                                           |

**47% of `appl*` identifiers in the corpus have nothing to do with applicability.** The same holds
of the write-side keyword: of the occurrences of "subject to", the majority are the ordinary
predicate ("an issuer _subject to_ a disqualification", "_subject to_ a court order") rather than
the drafting connective ("_subject to_ section 6"), and the two are not lexically separable — the
predicate sense frequently cites a section too ("subject to a disqualification as specified in
section 227.503(a)").

This is the survey's first finding: **`APPLIES` and `SUBJECT TO` are homonyms of high-frequency
corpus vocabulary.** Be precise about what that does and does not threaten.

It is **not** a lexer hazard. Every one of the 130 identifiers is backtick-quoted, and `quoted`
(`jl4-core/src/L4/Lexer.hs:496-499`) consumes everything between backticks as a single `TQuoted`
token — "printable char except backticks" — so a reserved `APPLIES` would not collide with
`` `the guardian may apply to the court under section 7(4)` `` any more than the existing `IF` and
`AND` collide with `` `is adult` ``. A sweep for unquoted `appl*` in both corpora finds it only
inside string literals, `@desc`/`@export` prose and comments, which are equally opaque. (An
earlier draft of this section asserted that "both senses appear inside identifier text that the
parser sees"; that inferred a hazard from a frequency count without reading the lexer, and it is
withdrawn.)

What the homonymy does threaten is narrower, and worth naming exactly:

- **Unquoted mixfix patterns.** A user-defined mixfix that wants the bare word — the corpus does
  not currently have one, but nothing prevents it — would collide, in the manner of
  smucclaw/l4-ide#944 and #948.
- **The prose round-trip.** NLG emits sentences containing "applies" in all four senses; a keyword
  spelled the same way widens the gap between generated prose and source, which the
  legislative-prose work is trying to close.
- **Human ambiguity, which the count does measure.** A reader meeting `APPLIES` in a file where
  47% of nearby `appl*` vocabulary means "petition the court" or "appropriate the funds" has to
  disambiguate every time. That is a readability cost, not a parsing one — but readability is the
  whole point of an isomorphic surface syntax.

### 10.3 Encoders already hand-roll the projections of §9.5

§9.5 proposes deriving `inScope` / `excluded` / `triggered` / `applies` per labelled provision.
Encoders write them by hand today, with the citation baked into a backtick name:

```l4
`s 5(9) — this section applies to the will of this testator` `the case` MEANS …
`s 6(5) — this section applies to the grant` g MEANS …
`s 10(4) — subsection (3) applies to the will of this testator` `the case` MEANS …
`s 27 — this section applies to the person` `the person` MEANS …
`s 35(1) — the saving in section 35(1) applies to this grant` d g MEANS …
`Article 12(4) — a ground in paragraph (1)(a) to (d) applies to the proposed name` c MEANS …
`Article 17(4) — the carve-out applies to the act` g a MEANS …
```

Nobody instructed this; it is what the two-step drafting idiom of §9.4 forces once you try to be
isomorphic. Three of our own encodings contain the source-side idiom verbatim — Guardianship of
Infants Act s 5A(1) "This section applies where —", Charities (Jersey) Law Art 27(1) "Paragraph
(2) applies if the Commissioner believes that -", and Art 10(4) "Paragraph (5) applies if …" —
which, with CA 2006 s 724 and HRA s 10 (§9.4), puts the pattern in four jurisdictions.

The weaving, by contrast, is **not** written down. It is done in the encoder's head and recorded
in a comment. Two witnesses, both from cleanroom encodings whose authors were being careful:

> "The words 'subject to the provisions of this Act' are carried, not dropped: they are why the
> composition below reads s 7(3)'s objection limb and s 10's removal."
> — `guardianship-of-infants-act.l4`

> "The nine rules are mutually exclusive once read together, but the Act does not say so … rule 3
> is expressed 'subject to the rights of the surviving spouse, if any' … BRANCH gives the reading
> its own shape."
> — `sg-isa.l4`

In both, a global `SUBJECT TO` was discharged by manually chasing which other provisions could
bite and hard-wiring the result into a composition or a branch order. The override survives as
prose beside code that no longer contains it — precisely the isomorphism loss
Bench-Capon & Coenen warn against, and precisely what §2.8's advice model exists to avoid.

### 10.4 A Boolean `applies` was measured insufficient — twice, by review

The sharpest result. `intestate-succession-act.l4`'s consumer needed to say what the Act does with
an estate, and arrived — after two rounds of adversarial review — at a **six-member verdict**, not
a Boolean:

```l4
DECLARE `What this corpus can say about the distribution of an estate` IS ONE OF
    `the Intestate Succession Act 1967 governs the distribution, and its rules have been applied`
    `nothing in the Intestate Succession Act 1967 applies to this estate, and no other Act in this corpus distributes it`
    `the Intestate Succession Act 1967 applies to the estate but has no effect on these facts`
    `the deceased was domiciled outside Singapore and left no immovable property here, so section 4(1) sends the distribution of his movable property to the law of his domicile, and no Act in this corpus is that law`
    `the deceased was domiciled in Singapore and was possessed beneficially of no property situated here, so section 4(1) names the law of Singapore and section 5 reaches no property to distribute`
    `the death is not proved to be after 2 June 1967, so section 5 does not reach this estate, and no other Act in this corpus distributes it`
```

The file records why it grew. An earlier three-member draft collapsed the renvoi case and the
pre-commencement case into "applies to the estate but has no effect on these facts" — and the
review found that verdict actively misleading, because it "suggests that other facts might have
produced one, and on those two it is another law that governs."

Mapped onto §9.2, the six members are: all four conjuncts plus effect; conjunct 2 failing at
instrument level; **conjuncts 1–3 holding while the effect is vacuous**; a conjunct-2 read that
_refers out of the corpus entirely_ (renvoi); in-scope with an empty domain; and conjunct 1
unresolved on the evidence. Only the first two are expressible as `applies = TRUE/FALSE`.

Two consequences for §9.9.1. First, **no prefix of the four conjuncts is the right default**,
because the distinctions the corpus needed do not lie along that axis alone — "applies but is
inert" and "applies but refers out" both have conjuncts 1–3 true. Second, and more usefully:
the reason a reader asks whether a section applies is almost always to obtain a **verdict with a
because**, and a bare Boolean discards exactly the part they came for. §9.5's projections remain
the right decomposition; what is now in doubt is the return type of the top-level read.

### 10.5 Four Acts, four incompatible answers to "not on this evidence"

One case (`the Menon will`: age and date of death nowhere in evidence) was put to four Acts in the
same cleanroom corpus. Each encoded the resulting non-application differently:

| Act                      | Encoding of "cannot be applied for want of evidence"                                |
| ------------------------ | ----------------------------------------------------------------------------------- |
| Wills Act                | a named third value: `` `… section 4 cannot be applied` ``                          |
| Probate & Administration | plain `FALSE` — "the s 21(1) bar does not bite and nothing is said about the doubt" |
| Guardianship of Infants  | `NOTHING` (a `MAYBE`), with a named outcome downstream                              |
| Intestate Succession     | a verdict member: `` `the death is not proved to be after 2 June 1967 …` ``         |

The encoder chose consciously each time — the comments argue each choice — which is the point:
four defensible conventions, mutually incomparable, in one corpus by one author in one week.
Applicability-under-uncertainty is a language-level question that the language currently declines
to answer, so it is re-answered per file. This connects the read side to the ladder's
FALSE-vs-UNKNOWN axis (PR #191) and to §6.4's defeasible Boolean.

### 10.6 All three escapes of §9.5 have corpus witnesses

§9.5 routes three constructs to `HOMOICONICITY-SPEC` R10 as beyond closed-world elaboration. Each
occurs in the corpus, and in each the encoder's workaround is visible and lossy:

1. **Open quantification over provisions.** Charities (Jersey) Law Art 18(3): the duties "apply
   despite any contrary provision in the constitution … except to any extent that such provision
   imposes a more onerous duty." Encoded by making the target a value —
   `GIVEN p IS AN Article18ConstitutionalProvision` — i.e. provisions reified as data by hand,
   which is R10 done manually. Note also that this priority is **not static**: which of the two
   provisions wins depends on comparing their strictness, so `priority(A, B) = A` (§2.1) does not
   model it.
2. **Application with modification.** The Jersey COVID orders reach admission "under Article 6, 7
   or 7A **as applied by** Article 14" of the Mental Health Law. Encoded as a string inside an
   enum constructor: the modification is named, not modelled.
3. **Runtime dis/application.** Art 5(3): "The Minister may by Order disapply paragraph (2) in
   relation to any entity or description of entity specified in the Order." Encoded as an input
   boolean on the entity record —
   `` `an Order under Article 5(3) disapplies paragraph (2) in relation to this entity` `` — so the
   Order's own conditions, its scope, and its quantification over "description of entity" are all
   unmodelled, and the user is asked to assert the conclusion.

The spec previously asserted these three escapes analytically. They are now measured, and each has
a named cost.

### 10.7 Granularity: every structural level is cited, and some reads are not Boolean

Answering §7.1 from the data. Reads in the corpus cite, at minimum: a whole Act
(`` `this Act applies to the estate` ``), a section (`` `s 27 — this section applies …` ``), a
subsection (`` `s 10(4) — subsection (3) applies …` ``), a paragraph
(`` `Article 10(4) — paragraph (5) applies` ``), a lettered limb
(`` `a ground in paragraph (1)(a) to (d) applies …` ``), and a separate instrument
(`` `an Order under Article 13(9)(c) applies to the registered charity` ``). §9.4's requirement
that projections attach to **every labelled node, not only `§` provisions**, is confirmed.

Five reads are not Boolean at all but **selectors**, returning which provision governs:

| Name                                            | Returns                                   |
| ----------------------------------------------- | ----------------------------------------- |
| `` `the schedule that applies in` ``            | `"First Schedule"` / `"Second Schedule"`  |
| `` `which limb applies` ``                      | which paragraph of Rule 100(a)(2) governs |
| `` `the law that applies` ``                    | the Act governing the distribution        |
| `` `the provision applied` ``                   | the provision reached                     |
| `` `which part of Rule 501(a)(4) applies to` `` | prose naming the limb and why it excepts  |

The last is worth its own note: its `GIVETH` is a `STRING` of explanation, so the applicability
read and the explanation channel are the same function. That is a hint about what §10.4's "verdict
with a because" should carry.

### 10.8 What this settles, and what it does not

Settled by measurement, and recorded here as the answer to §8 item 1 for the read side:

- **S1.** The two-step drafting idiom is not an English or a UK peculiarity: it is in four
  jurisdictions in our own corpus (§10.3), so `APPLIES` is not a niche construct.
- **S2.** The projections of §9.5 are already being written by hand, at every structural level,
  with the citation encoded in the identifier (§10.3, §10.7). The design does not need to be
  motivated; it needs to be mechanised.
- **S3.** The weaving is _not_ written down — it lives in comments (§10.3). This is the isomorphism
  cost of having no write side, and it grows with every subject encoded.
- **S4.** All three R10 escapes are real and each currently costs modelled content (§10.6).
- **S5.** Applicability-under-uncertainty has no house answer and is being re-invented per file
  (§10.5).

**Not settled, and deliberately left to the concrete-syntax decision (§8 item 2):**

- **Q1.** _ANSWERED 2026-09-15, see §12.3.3 A2 and A3._ The return type of a top-level applicability read: Boolean, the defeasible Boolean of
  §6.4, a three-valued answer, or a verdict-with-reason. §10.4 shows the corpus needed the last of
  these; whether the _language primitive_ should be that rich, or should be Boolean with the
  richness built above it, is a design call.
- **Q2.** _ANSWERED 2026-09-15, see §12.3.3 A4._ How to spell it, given §10.2's homonymy — a keyword, an annotation on the cited label, or
  a derived name in a reserved namespace.
- **Q3.** _ANSWERED 2026-09-16, see §12.3.3 A5._ Whether selector reads (§10.7) are the same construct returning a provision, or a
  different one.

§12.3 restates Q1–Q3 as numbered rulings with their consequences forecast, adds two the survey
exposed that this list did not have, and — since 2026-09-16 — records all five as answered.

## 11. Defeasance by Recorded Act: the Discretionary Override

> Added 2026-08-28, distilled from a design conversation (session `paper-residuals`) building on
> the residual-obligation / residual-control-rights bridge in
> `doc/concepts/legal-modeling/residual.md`. PROPOSED, not implemented — nothing in this section
> exists in core. The paper-facet record of the same material is the 2026-08-28 addendum in
> `paper/hohfeld-higher-order/DESIGN.md`.

### 11.1 The phenomenon: a third defeater source

§2's taxonomy defeats provision A with provision B — rule against rule. §2.9 defeats A by
rewriting its text. There is a third defeater source, pervasive in both private and public law,
in which A yields not to a sibling rule but to **an empowered actor's act**:

- "We reserve the right to modify these terms…" — the unilateral variation clause
- "…unless the Minister otherwise determines"; "the Registrar may waive this requirement"
- "except with the prior written consent of the Lender"
- HRA 1998 s 10 (already quoted verbatim in §9.4): a Minister may by remedial order amend
  primary legislation — a statutory power to defeat statute, triggered by a court's s 4
  declaration
- rulebook-wide exemption powers of the LPA s 34(2) type (see
  `paper/political-economy/SIDEBAR-unauthorised-practice.md`): a dispensation power held but,
  on the record, never exercised

Grammatically these often wear the same `SUBJECT TO` clothing as §2 — §2.7's own first example
("subject to any determination to the contrary under Section 40") is one. Semantically they
differ in kind: **the defeater is not resident in the rulebook.** It is a speech act that may or
may not have happened, performed by an actor the rule names, on grounds the rule constrains.
Call this **defeasance by recorded act**.

### 11.2 The Hohfeldian type: powers and immunities over the advice lattice

`paper/hohfeld-higher-order/DESIGN.md` reads Hohfeld's second-order square as operators over
first-order deontic positions: a power is a `MAY` whose argument is another deontic position.
The discretionary override is that arrow applied to _this spec's_ defeat lattice: the empowered
actor holds a `MAY` over whether A `proceed()`s (§2.8). The adviser is an actor's act rather
than a provision; the advice-kind taxonomy of §2.8 carries over unchanged, and what is new is an
**authorisation index** (who may install the advice) and an **evidence requirement** (the act
must be on the record — §11.4).

The dual constructor is entrenchment, Hohfeld's immunity/disability axis: a savings clause
(§2.5) indexed by _actor_ rather than by provision. Sketch syntax, to be bikeshed:

```
-- around-advice installable by an actor, not a provision
A SUBJECT TO DETERMINATION BY `the Minister` ON GROUNDS OF g

-- disability / entrenchment: the actor-indexed savings clause
A IMMUNE FROM VARIATION BY `the Registrar`
```

So the wrapper is not `Rule -> Rule` but `Power actor grounds procedure -> Rule -> Rule`, with
`Immune actor` as its negation at the same order. The same constructor pair serves private law
("we reserve the right…") and public law (the Minister's determination); the two differ only in
the review standard attached to the exercise (§11.7.2).

### 11.3 The three strengths of fiat

A single "Fiat" mechanism would flatten three legally distinct acts. They differ in what the act
fixes, in scope, in mechanism, and — decisively — in the standard a reviewing court applies:

| strength          | the act fixes                       | advice kind (§2.8)                    | mechanism                                            | scope                   | public-law review                    | private-law review     |
| ----------------- | ----------------------------------- | ------------------------------------- | ---------------------------------------------------- | ----------------------- | ------------------------------------ | ---------------------- |
| **determination** | the _answer_, for one case          | `around`, declining `proceed()`       | ledger event + early return (§11.4–10.5)             | instant case only       | procedural fairness                  | _Braganza_ rationality |
| **variation**     | the _rule_, prospectively           | none — this is §2.9 amendment         | materialised rewrite A′, version-tagged              | class-wide, prospective | vires                                | unfair-terms control   |
| **dispensation**  | _applicability_, for a named person | `before` guard (`UNLESS exempted(p)`) | ledger-backed exemption predicate; rule stays intact | named person(s)         | consistency / legitimate expectation | waiver, estoppel       |

George Clooney's fast-tracked naturalisation decomposes cleanly: a **dispensation** from the
language requirement plus a **determination** of the ultimate question, neither of which
**varies** the Code civil for anyone else.

**Design rule (no flattening).** Three constructs, not one: a flattened `Fiat` erases exactly
the index review needs. The audit trail of a determination records a case; of a variation, a
provision version; of a dispensation, a person.

**Design rule (variation materialises).** Fiat-the-rule is an amendment and takes §2.9's route:
an explicit source-to-source transform materialising a re-typecheckable A′. The varied rule is a
new version along an _authority_ axis exactly parallel to the temporal axis the shipped
`EVAL … UNDER RULES EFFECTIVE AT` machinery (`jl4-core/src/L4/TemporalContext.hs`) already
gives us; evaluation under a variation is evaluation under the version the empowered actor
enacted.

### 11.4 Mechanism: the ledger is the defeater store

A discretionary act is an **event in the state ledger** — machinery L4 already has
(`RECORD`/`COMMIT`/`ATTEST`/`RECALL`; see `skills/writing-l4-rules/references/state-ledger.md`).
A ministerial determination is an `ATTEST`ed official-record entry naming the power exercised,
the grounds asserted, and the content decided. Evaluation of a defeasible node then:

1. `RECALL` the official record for a valid exercise of the governing power over this node and
   these facts;
2. if one exists, return the fiat content, **labelled as fiat** (§11.5's design rule);
3. otherwise fall through to ordinary derivation.

Morally: `ReaderT Ledger (Either Fiat)`. No new runtime state is required; the novelty is (a)
the typed wrapper naming who may write such entries and on what grounds, and (b) the trace
discipline:

**Design rule (provenanced fiat).** A fiat answer is never silent. Its explanation trace cites
the empowering provision, the recorded act (actor, ledger timestamp), and the grounds asserted —
"by determination of the Minister under s 34(2), recorded at t". That is an honest, checkable
citation: explainability survives contact with discretion instead of being embarrassed by it.

**Design rule (invalid exercise is a verdict, not a type error).** An act by an actor without
the power, outside its grounds, or absent from the ledger does not fail silently and is not
unrepresentable — it evaluates to an **invalid exercise**, a first-class outcome. Review needs
to _reason about_ unlawful exercises; a representation that cannot express them cannot check
them.

### 11.5 The intuitionistic reading: discretion as a control effect

Ordinary L4 derivation is constructive: the evaluation trace is a proof term, and an answer
carries the evidence that produced it. A defeasible conclusion that is neither established nor
refuted is the **residual** — the undecided middle; incomplete contract theory calls authority
over that middle a _residual control right_ (`doc/concepts/legal-modeling/residual.md`).

A discretionary power is a **licence to decide the undecided middle**, and its exercise — the
early return with the fiat answer — is, under Curry–Howard, precisely a **control effect**:
Griffin (1990) showed that control operators inhabit the classical axioms (`call/cc` : Peirce's
law). The architecture that falls out:

- the object-language derivation is **intuitionistic** — every answer carries its proof;
- empowered actors are **handlers** (Plotkin–Pretnar) installed above the computation, one per
  institutional layer; §2.8's `proceed()` is the handler's _resume_;
- a handler may resume (the derivation continues; the power lay dormant) or abort with a
  provenanced fiat — a logged, localised application of excluded middle;
- **appeal is the outer handler**: the court's quashing power is a handler over the Minister's
  handler; the institutional hierarchy _is_ the handler stack, and `lift` is an appeal.

Slogan: _fiat is double-negation elimination as an act of state — classical reasoning admitted
into an intuitionistic system only at named points, by named actors, leaving a named trace._

### 11.6 Prior art and the claimed delta

The neighbouring formalisms, and what each lacks for §11's purposes:

- **Jones & Sergot (1996)** — institutional power via the counts-as conditional. Classical
  modal; no proof objects, no exercise semantics.
- **Gelati, Governatori, Rotolo & Sartor (2004)** — declarative power, representation, mandate
  in defeasible logic; **Governatori & Rotolo (2010**, already cited under §9's references**)**
  — abrogation vs annulment, which is the variation/determination distinction operating at the
  rulebook level. Proof-theoretic and constructive-_flavoured_ (a defeasible tag and its
  negation can both fail to be provable — no excluded middle for defeasible conclusions), but
  the proof tags are meta-level annotations, not proof terms: no Curry–Howard content.
- **Prakken & Sartor** argumentation — grounded semantics is a least fixpoint (constructive
  flavour again), but arguments remain meta-level objects.
- **eFLINT (2020)** — executable Hohfeld; operational, not type-theoretic.
- **Catala (§5.1)** — the one neighbour that genuinely went the intuitionistic direction: a
  typed default calculus mechanised in F\*. But its exceptions are static rule-against-rule
  structure — no actor index, no speech-act defeater, no power/immunity layer.
- **LegalRuleML `Override`** — interchange data; no semantics of exercise at all.

The delta this section claims: **actor-indexed defeasance with control-operator semantics and
proof-term provenance** — powers as handlers, fiat as a provenanced classical hole in an
intuitionistic derivation.

> **Amended 2026-08-28 by the §8.7 pass (§11.6.2).** The paragraph above originally read "we
> have not found this move in the legal-logic literature", which was true but was carrying more
> weight than it could bear: _intuitionistic legal reasoning_ and _intuitionistic deontic logic_
> are both **occupied** (iALC; MIND — §11.6.2), and the constructive turn in authorization logic
> is **dated and attributable** (Garg & Pfenning 2006). What the pass did not find is the
> **join**: the _exercise_ of a power as a control effect over a constructive derivation, with
> the actor as handler and the fiat as a provenanced proof term. That join, not intuitionism as
> such, is what §11 may claim — and it must concede the three neighbours by name in the same
> breath. Catala's mechanisation is also narrower than stated below: see correction 4.

#### 11.6.1 The access-control mirror (citations verified 2026-08-28 — corrections in §11.6.2)

Hohfeldian power has a **fifty**-year-old engineering mirror: **database and
distributed-systems authorization**. Meng's instinct — "I'd always thought of Hohfeld power as
akin to an SQL `GRANT`/`REVOKE`" — is not an analogy but a partial occupation of §11's
territory, and it both strengthens and repositions the claimed delta. The correspondences were
recalled from memory on 2026-08-28 and **verified the same day**; the text below has been
rewritten to say what the sources actually say, and §11.6.2 records every correction the pass
forced.

- **The grant graph is the ledger.** System R's authorization mechanism (Griffiths & Wade,
  _TODS_ 1(3) (1976) 242–255) records every `GRANT` as a **timestamped** edge of a directed
  graph — grantor, grantee, privilege — and computes current authority as a view over that
  history: §11.4's defeater store, deployed in 1976. Fagin (_TODS_ 3(3) (1978) 310–319) then
  corrected it, and the _direction_ of the error is the instructive part: Fagin showed by
  example that the original mechanism could **forbid a user from exercising or granting a
  privilege he should have been allowed** — i.e. it over-revoked — and repaired it by admitting
  multiple edges of each type between two nodes, with a correctness proof. Even the database
  community got revocation wrong on the first try, and got it wrong in the over-cascading
  direction: precedent both for §11's care and for the reliance-protecting instinct of the next
  bullet.
- **`REVOKE … CASCADE` vs `RESTRICT` gestures at annulment vs abrogation — but SQL is missing
  the option law actually uses.** The recalled gloss ("unwinds everything derived through it,
  or lets downstream positions stand") is **wrong about `RESTRICT`**, and the correction
  matters. Under the SQL standard, `CASCADE` revokes the dependent privileges too, while
  `RESTRICT` makes the revocation **fail outright** when dependents exist. SQL therefore offers
  _cascade_ or _abort_ — and has **no** operation for law's third answer: revoke the power, yet
  let what was already done under it stand. That third answer is the whole content of the de
  facto officer doctrine, apparent authority, and _omnia praesumuntur rite esse acta_, and it
  is Governatori & Rotolo (2010)'s abrogation as against annulment. So this correspondence
  **widens** the delta instead of narrowing it: the reliance-protecting middle option is a legal
  primitive with no access-control counterpart. The reason is the eager/lazy split — SQL
  validates exercises _eagerly_ at execution time, law validates them _lazily_, on review, after
  reliance has accreted. An eager system can afford cascade-or-abort because nothing has
  accreted yet; a lazy one must represent the questionable act, which is why §11.4's
  invalid-exercise-is-a-verdict rule matters.
- **`WITH GRANT OPTION` is the degenerate tower.** SQL does have second-order power — but only
  as a uniform boolean: the option to re-grant _the same privilege_, a fixed point `μX. Grant(X
∨ p)`, never a free nesting. **The legal tower is generative**: exercising the higher power
  _creates a new rule_, as in `HOMOICONICITY-SPEC.md`'s `GRANT (PARTY parliament MAY GRANT
(PARTY officer MAY REVOKE (PARTY person MAY leave)))` — SQL privileges are atoms drawn from a
  closed vocabulary, whereas Hohfeldian powers range over _rules_, including further powers.
  (SQL's one generative loophole proves the point: granting access to a _view_ is granting a
  rule you authored — but the power to create views is again a flat privilege.) The security
  literature acknowledges the tower only as a **numeric depth parameter** — Delegation Logic
  (Li, Grosof & Feigenbaum, _TISSEC_ 6(1) (2003) 128–171) makes "delegation depth" an explicit
  construct over Datalog, alongside k-out-of-n threshold principals, and SPKI/SDSI reduces it to
  a single delegation bit — never as free higher-order structure over rules. (The threshold
  principals are worth noting for a different reason: they are quorum rules, which law also has,
  and which §11 does not yet type.)
- **Priority precedents.** SQL Server's `DENY` overriding `GRANT` is a hardcoded lex superior;
  XACML's rule- and policy-combining algorithms are §2's priority taxonomy ratified as an OASIS
  access-control standard — a sibling to the LegalRuleML note in this spec's header. There are
  twelve standard operators, and two of them are worth §9's attention rather than §2's:
  `deny-unless-permit` and `permit-unless-deny` are the closed- and open-world defaults of
  §9.5, standardised; `only-one-applicable` is an applicability check of exactly the kind §9.6
  wants to make statically. Roles are offices (powers attach to the office;
  `SET ROLE` is assuming it); `SECURITY DEFINER` functions are acting in official capacity.
- **The intuitionistic square is partially occupied — and the occupier is dated.** The
  authorization-logic line went constructive, but _later_ than the recalled version of this
  bullet implied, and the date is the useful part. The **ABLP** calculus
  (Abadi–Burrows–Lampson–Plotkin, _TOPLAS_ 15(4) (1993) 706–734) supplies `says` and
  `speaks for` but is itself **classical** — Garg & Pfenning describe it as "a classical
  propositional logic with a rich algebra of principals", axiom-based, with a Kripke semantics
  and no proof-theoretic analysis. The constructive turn is **Garg & Pfenning, "Non-Interference
  in Constructive Authorization Logic" (_CSFW_ 19 (2006) 283–296)**, which claims it in terms:
  "to our knowledge, this is the first time that an access control logic has been developed
  constructively". Their motivation is ours — "to understand the meaning of a proposition in
  authorization logic ... requires us to understand its proofs", constructive "to keep evidence
  contained in proofs as direct as possible". They relate their logic to **lax logic**
  (Fairtlough & Mendler) and show `K says A` **forms a strong monad** (Moggi); DCC (Abadi,
  _ICFP_ 2006) supplies the lattice-indexed family of strong monads, and Garg & Abadi
  (_FoSSaCS_ 2008) give a sound and complete translation of `says` into S4. Add
  **proof-carrying authentication** (Appel & Felten, _CCS_ 1999 — note: _authentication_, see
  §11.6.2 correction 1), where the requester literally presents a proof term checked by a small
  kernel, and **Aura** (Jia et al., _ICFP_ 2008), a dependently-typed language for
  _authorization and audit_ built on polymorphic DCC, whose logged evidence terms are §11.4's
  provenanced fiat, almost exactly. Aura is the closest prior art §11 has, and it is a security
  language.

**Repositioning — executed 2026-08-28, the pass having confirmed the above.** The claim is not
"nobody built constructive actor-indexed authority with proof-term provenance" — security did,
in 2006–2008, and Aura did it with proof terms and an audit log. The claim narrows to what
security lacks and law requires: **generative higher-order deontics** (powers over rules, not
over atomic permissions), **lazy validation** with invalid-exercise-as-verdict — sharpened by
the `RESTRICT` correction above, since SQL has _no_ revoke-but-preserve operation at all —
**grounds and review standards** (Wednesbury/_Braganza_) rather than formal validity alone,
**defeasibility interaction** (§5.6 burden), and the **appeal tower as handler stack**. Concede
the logic; claim the law.

One consequence for venue, worth recording where the paper's editor will see it: **Abadi took
this material to DEON itself** — "Variations in Access Control Logic", _DEON_ 2008 (LNCS 5076,
96–109), in a volume edited by van der Meyden and van der Torre. The access-control and deontic
communities have already met, at the venue the Hohfeld facet is considering. A DEON referee will
know the `says` line, so conceding it early is not merely honest but expected.

#### 11.6.2 The verification pass (run 2026-08-28; discharges §8.7 item 7)

Areas (a)–(f) of §8.7 were searched. The pass **confirms the access-control mirror, corrects
five citations, and demotes one claim**: the answer to "did the received view go
intuitionistic?" is no longer a clean no.

**Confirmed** (primary source or authoritative index; ACM abstracts via dblp and author-hosted
copies, see dead ends):

| citation                                                                | verified as                                                                                                              |
| ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| Griffiths & Wade, "An Authorization Mechanism…"                         | _TODS_ 1(3) (Sept 1976) 242–255 — grant graph, timestamped edges, two edge types (with/without grant option)             |
| Fagin, "On an Authorization Mechanism"                                  | _TODS_ 3(3) (Sept 1978) 310–319 — corrects the above; see §11.6.1                                                        |
| Abadi, Burrows, Lampson & Plotkin, "A Calculus for Access Control…"     | _TOPLAS_ **15(4)** (1993) 706–734 (not 15(3), as one index reports)                                                      |
| Garg & Pfenning, "Non-Interference in Constructive Authorization Logic" | _CSFW_ 19 (2006) 283–296 — read in full; quotations in §11.6.1 are from the paper                                        |
| Abadi, "Access Control in a Core Calculus of Dependency"                | _ICFP_ (2006) — DCC's lattice-indexed family of strong monads                                                            |
| Garg & Abadi, "A Modal Deconstruction of Access Control Logics"         | _FoSSaCS_ (2008) — sound and complete translation of `says` into S4                                                      |
| Jia et al., "AURA: A Programming Language for Authorization and Audit"  | _ICFP_ (2008) — polymorphic DCC, dependent types, mechanically verified soundness                                        |
| Li, Grosof & Feigenbaum, "Delegation Logic"                             | _TISSEC_ 6(1) (2003) 128–171 — delegation **depth** and k-out-of-n thresholds as explicit constructs                     |
| XACML combining algorithms                                              | OASIS; twelve standard operators incl. deny-overrides, permit-overrides, first-applicable, only-one-applicable           |
| SQL `REVOKE … CASCADE` / `RESTRICT`                                     | standard semantics confirmed — and they are **not** what §11.6.1 recalled; see correction 3                              |
| Griffin, "A Formulae-as-**Type** Notion of Control"                     | _POPL_ (1990) — singular _type_ in the title; the plural is the usual miscitation                                        |
| Plotkin & Pretnar, "Handlers of Algebraic Effects"                      | _ESOP_ (2009) 80–94                                                                                                      |
| Benzmüller, Parent & van der Torre, LogiKEy                             | _Artificial Intelligence_ 287 (2020) 103348 — **classical** HOL, shallow embeddings in Isabelle/HOL, as §8.7(c) expected |
| eFLINT                                                                  | van Binsbergen, Liu, van Doesburg & van Engers, _GPCE_ (2020) — transition systems + Hohfeld, as §11.6 says              |
| Catala                                                                  | Merigoux, Chataing & Protzenko, _PACMPL_ 5(ICFP) art. 77 (2021) 1–29 — but see correction 4                              |

**Corrected.** Five recalled claims did not survive contact with the sources:

1. **Appel & Felten 1999 is "Proof-Carrying _Authentication_"** (_CCS_ 6 (1999) 52–62), not
   "…Authorization". "Proof-carrying authorization" is the later term of art. Using it as the
   1999 title is a visible slip to a security referee.
2. **ABLP is classical, not constructive.** "The authorization-logic line went constructive" is
   right about the line and wrong about its origin. The constructive turn is **2006**
   (Garg & Pfenning), not 1993, and it must be conceded to them by name — they claim the first
   such logic in terms, and their stated motivation (keep the evidence in the proof) is
   §11.5's.
3. **`REVOKE … RESTRICT` does not "let downstream positions stand"** — it makes the revocation
   _fail_ when dependents exist. SQL offers cascade-or-abort and has **no** revoke-but-preserve
   operation. This _widens_ the delta: law's reliance-protecting middle option has no
   access-control counterpart at all. §11.6.1's bullet is rewritten accordingly.
4. **Catala's F\* result is compiler correctness, not mechanised metatheory.** The ICFP 2021
   abstract claims proofs of "the correctness of its core compilation steps". §11.6 above and
   the Hohfeld addendum both overstated it; the accurate phrase is "compilation correctness
   proven in F\*".
5. **`says`-as-lax-modality is Garg & Pfenning's framing** (relating their logic to lax logic
   after Fairtlough & Mendler, and showing `K says A` forms a strong monad after Moggi). The
   recalled attribution to Abadi/DCC is half right: DCC supplies the lattice-indexed monads, but
   the lax reading should be cited to Garg & Pfenning.

**Demoted — §8.7(a) found prior art the addendum's flat "no" missed.** The Hohfeld facet answers
Meng's "did the received view go intuitionistic?" with _no_. That is untenable as stated:

- **iALC** — Haeusler, de Paiva & Rademaker, "Intuitionistic Description Logic for Legal
  Reasoning" (2011); extended in "On How Kelsenian Jurisprudence and Intuitionistic Logic help
  to avoid Contrary-to-Duty paradoxes in Legal Ontologies" (2018). An intuitionistic `ALC` whose
  motivation is expressly legal: individually valid legal statements as the inhabitants of the
  ontology, intuitionistic negation so that conflict of laws does not explode, and **Kelsen** as
  the jurisprudential warrant — the same Kelsen this facet's lineage runs through. It is
  presented via a **sequent calculus**; the text carries no proof terms, no λ-calculus, no
  Curry–Howard, and no treatment of powers, actors or discretion.
- **MIND** — "Towards an Intuitionistic Deontic Logic Tolerating Conflicting Obligations",
  WoLLIC 2022 (LNCS 13468, ch. 18). A minimal deontic logic on an **intuitionistic** base in
  which obligation and permission are _not_ dual and conflicting obligations do not trivialise
  the norm set; neighbourhood semantics, cut-free sequent calculus. (Authors unresolved — see
  dead ends. Do not cite with guessed authors.)
- **Abadi, "Variations in Access Control Logic", _DEON_ 2008** (LNCS 5076, 96–109), in a volume
  edited by van der Meyden and van der Torre. The access-control and deontic communities have
  already met, at the venue this facet is considering.

So **intuitionistic + legal is occupied, and intuitionistic + deontic is occupied.** The
addendum's answer must be rewritten from "no" to "yes, twice, but not in the way that matters
here" — which is the honest form and, as it happens, the stronger one, because it forces the
claim down onto ground that is actually defensible.

**Not found — the surviving delta (§8.7(b), and the sharpest claim).** Searches for control
operators, continuations, algebraic effects or handlers applied to legal or normative reasoning
returned **nothing**. The two literatures do not touch. The control-operator work is entirely
PL-theoretic; the legal-formalisation work reaches proof theory — sequent calculi (iALC, MIND),
neighbourhood semantics, defeasible proof tags (+∂/−∂), argumentation fixpoints — but never
propositions-as-types. Neither iALC nor MIND nor LogiKEy treats a derivation as a proof _term_,
and none puts an **actor index** on the defeater.

So the defensible residue of §11.5 is **not** "discretion is intuitionistic" — that is taken —
but the conjunction:

> the **exercise** of a discretionary power read as a **control effect** over an otherwise
> constructive derivation, with the empowered actor as the **handler**, the appeal hierarchy as
> the **handler stack**, and the fiat carried as a **provenanced proof term**.

Every half of that is old: intuitionistic legal reasoning (iALC), intuitionistic deontics
(MIND), constructive authority with proof terms (Garg–Pfenning, Aura), control operators as
classical axioms (Griffin), handlers (Plotkin–Pretnar). **The join has not been made.** The join
is what §11 claims, and it concedes all five neighbours in the same breath.

**§8.7(d): no proof-assistant deontic corpus to concede.** No substantial Agda, Coq or Lean
deontic or normative formalisation surfaced. Isabelle/HOL is the vehicle for this area, through
LogiKEy, and it is classical (§8.7(c) confirmed as expected). Catala's F\* is the nearest
dependently-typed neighbour and is a compiler proof (correction 4). **Aura** is the closest
thing anywhere to a dependently-typed, proof-carrying normative language — and it is a security
language, which is precisely §11.6.1's point.

**Dead ends.** Not resolved by this pass; do not assert what they gate until a session with more
reach (or a human at a browser) clears them:

- **`dl.acm.org` returns 403** to this environment. ACM records were verified through dblp and
  author-hosted copies instead of the publisher of record. Nothing above rests on ACM's own
  page.
- **`link.springer.com` auth-walls chapter pages** (303 to `idp.springer.com`). The **authors of
  the MIND paper are therefore unknown to this pass** — venue and content come from syndicated
  abstract text, not the chapter. Cite MIND only after the authors are confirmed.
- **Garg & Abadi (_FoSSaCS_ 2008)** was verified to abstract level only, behind the same wall.
  The S4 translation is confirmed; their internal treatment of lax logic is not, so §11.6.1
  attributes the lax reading to Garg & Pfenning, where it was read directly.
- A search engine reported MIND as **DEON 2023**; the ISBN resolves to **WoLLIC 2022**, and
  dblp's DEON 2023 listing does not contain it. Syndicated venue metadata is not evidence — this
  one would have gone into print wrong.

### 11.7 Open questions specific to discretion

1. **Procedure index.** Many powers are conditional on procedure (consultation, laying before
   Parliament, giving reasons). Is procedure a type index on `Power`, a runtime guard, or both?
2. **Grounds review.** _Braganza_ (private) and Wednesbury/proportionality (public) as
   pluggable review standards over the one `Power` constructor — how much belongs in-language
   versus in the verifier?
3. **The tower.** Powers over powers: the court quashes the Minister; the legislature strips
   the court. Termination/stratification interacts with §4.2 (circular priority) and with the
   planned "Who May Change the Rules" facet (`paper/README.md`) — layered amendment authority
   is this tower at the rulebook level.
4. **Burden interaction (§5.6).** Who must prove the act happened, and who that it was valid?
5. **Notice.** Dispensations for named persons live in the official record; what does a third
   party's evaluation see? (Publicity of the ledger; cf. gazettal practice.)

---

## 12. Rulings

### 12.1 D2 — the first build is a derivation lint, not syntax. RULED 2026-09-05.

> As built: [the rules L1 to L8](../as-built/lint-overrides.md#the-rules).

> **Meng attached a note to this ruling, and it scopes the whole of it. Recorded verbatim:**
>
> > Let’s consider this decision and its related work to be temporary, subject to modification after the Subject-To/Notwithstanding spec gets built out; in the long run I expect actual keywords to define relations but we need to figure out semantics first.

Read every paragraph below inside that scope. Nothing here is a settled answer about how override
should ultimately be spelled; it is a ruling about **what to build first**, taken because the thing
to build first is a measurement, and the measurement is what a syntax ruling would need.

**Ruling (Meng, 2026-09-05, mark `accept` on rulings-bench card `D2-subject-to-syntax`).** Option
2: **derive the override edge from the call graph before designing any syntax for it.** Build a
lint that reads the existing call edges and reports the override relations it finds, using the
`@ref` prose as the oracle — an `@ref` that says "Subject to section 6" over a body that calls no
`s 6…` decision is a **missing conjunct**, and the lint says so. **Zero syntax, zero language
change, zero migration.** Then rule the syntax on what the lint reports.

**This partially answers §8 item 2 ("Propose concrete syntax").** It rules the _first_ build. It
does not rule the syntax, and under Meng's note above it cannot.

**Status: ruled 2026-09-05; BUILT 2026-10-30 as `l4 lint FILE...`, in legalese/l4-ide#785,
carried onto `unstable` by legalese/l4-ide#931, merged 2026-12-03; #785 was closed unmerged on 2026-12-04.** The pass is
`jl4-core/src/L4/Lint/Override.hs`, the verb `jl4/app/L4/Cli/Lint.hs`, the page for readers
`doc/reference/lint/overrides.md`. How it was checked: `jl4-core/test/OverrideLintSpec.hs` and
`jl4/tests-cli/CliTest/Lint.hs`, `etc/verify-branch.sh --quick` green on #785's own branch (for the carry onto `unstable`, see its pull request), and two positive
controls (deleting the `s 6(1)` call from a copy of the witness below gives `lint/missing-conjunct`; deleting
the `s 13(2)` call from a copy of `wills-act.l4` gives `lint/override-unwired`). Run over the canon
mirror it reports 12 mentions and no finding (61 files on #785's branch; 58 on 2026-12-03, after
legalese/l4-ide#911 removed six and #912 added three, with the same 12 mentions); the counts for the other trees are in #785's description, with a summary of the
20-result hand check, and in the carry's pull request, re-taken on its head.

**What §12.1 rules, and what the build chose.** The ruling is the lint and its oracle (the `@ref`
prose and the identifier names); it is silent on how the lint is invoked. These were chosen in the
build. The verb's name is ruled: Meng kept `l4 lint` on 2026-12-03, as a semantic linter that runs
this one check today and that later checks of the same kind can join (the name the draft RFC
`L4-LINT-DESIGN.md`, of 2026-06-29, also proposes, as `l4 lint [--fix]`; the ruling, his words and the
status note are recorded there), and its two findings are coded `lint/missing-conjunct` and
`lint/override-unwired`, in the `lint/` namespace of `l4 check`'s own lint warnings. The rest are
**assumed, not ruled**: the verb's flags (`--all`, `--json`,
`--strict`; advisory by default, exit 0 whenever the lint ran, exit 1 whenever a file could not be
checked); reading the quoted text in the decision's body as a third source (7 of the canon mirror's 12
mentions can be read nowhere else); requiring a provision, written with its number, to be named in the
same clause as the phrase (straight after it, after a few joining words, or up to ten words on after a
description that opens with "the" or "this"); setting aside a decision whose whole body is one string
literal; and accepting a third decision that combines the two sides as a discharge (directly for "subject
to", through helpers for "notwithstanding" and "despite").

**What decided it.** The prior recommendation — add an `@subject-to` annotation — rests on the
premise that the override edge is invisible. **The tree says otherwise.** The witness, read
2026-09-05:

```l4
-- jl4/examples/canon/sg/succession/cleanroom/probate-administration-act.l4:899-901
`s 8(3) — probate may be granted to one or more of the persons so appointed, subject to section 6` d g MEANS
        "Subject to section 6,"
    ... NOT (`s 6(1) — granted to more than 4 persons in respect of the same property` g)
```

"Subject to section 6" is discharged by **calling section 6 and negating it** — a type-checked
call, not a comment and not an annotation. The edge is already data. Three measurements follow, all
taken 2026-09-05:

- **The machine-readable surface already exists.** `181` distinct section-named identifiers of the
  form `` `s N(...) — …` `` occur `1072` times across the six `.l4` files of
  `jl4/examples/legal/sg-succession/cleanroom-2026-08/` (now `jl4/examples/canon/sg/succession/cleanroom/`,
  six `.l4` files; the counts were not re-taken). (The card reported 187 distinct / 991
  occurrences over "the four cleanroom files"; that is a different regex over a different file set,
  and neither figure is load-bearing — what matters is that the population is in the hundreds and
  the calls in the thousands.)
- **An inert annotation adds no checkable content.** Probe, 2026-09-05: a module carrying
  `@ref Nonexistent Imaginary Act 3099 s 42(9)(z) — https://example.invalid/nope` passes
  `l4 check` with **exit 0** and no diagnostic. An `@subject-to` naming a provision that does not
  exist would do the same.
- **The "teeth" the annotation was sold on do not exist.** The claim was that Catala's Mode B
  ladder would give the annotation something to check against. `modeBClauses`
  (`jl4-core/src/L4/Catala/Lower.hs:1356`) derives an **intra-body arm ladder** — its own Haddock
  at `:1342-1355` lists the three shapes it recognises, all of them within one rule's body
  (`c UNLESS d`, a `BRANCH` cascade or `IF`, a `CONSIDER` over literals) — and **not** a
  cross-provision edge. Anything else yields `Nothing`.

**The constructs declined.** Of the eight in §6.1, five were **declined on measurement** on 2026-09-05, and §6.1's table was marked in the same change so that it does not go on listing eight while §12 rules fewer.
A sixth, `UNLESS` with defeaters, was declined on 2026-12-14 (§12.4), and its row in both tables was changed then from "separate ruling, not taken".
One of the five, output modification, was undeclined on 2026-12-15 (§12.6), so five are declined now:

| §6.1 function        | construct                        | disposition                                           |
| -------------------- | -------------------------------- | ----------------------------------------------------- |
| Condition precedent  | `REQUIRES` / `GIVEN THAT`        | **declined 2026-09-05**                               |
| Output modification  | `QUALIFIED BY`                   | declined 2026-09-05; **undeclined 2026-12-15, §12.6** |
| Domain restriction   | input type constraints           | **declined 2026-09-05**                               |
| Exception carve-out  | `EXCEPT WHEN`                    | **declined 2026-09-05**                               |
| Preservation         | `WITHOUT AFFECTING`              | **declined 2026-09-05**                               |
| Defeasibility        | `UNLESS` with defeaters          | **declined 2026-12-14, §12.4**                        |
| Applicability        | `APPLIES` (§9)                   | separate ruling, not taken here                       |
| Priority declaration | `SUBJECT TO` / `NOTWITHSTANDING` | **not ready to be spelled** (below)                   |

**The priority declaration is NOT ready to be spelled**, which is where this ruling departs from
the analysis it was taken from. That analysis proposed spelling it now; its case did not survive
checking. Two of its measurements were inflated; its corpus scope missed 124 lines and 28 files,
including the one shape no static edge can model; and its 17-relation census is unvalidated.

**Blast radius: none. Zero files change, zero syntax, zero breakage.** The mention surface the lint
would report over, re-measured 2026-09-05 and reproducing the card exactly:

```
$ grep -rniE 'subject to|notwithstanding|despite' --include='*.l4' jl4 jl4-core doc paper | wc -l
345          # across 41 files
$ ... same over /Users/mengwong/src/legalese/canon
139          # across 11 files, six of them byte-identical mirrors
```

The 124 lines the prior analysis omitted sit in `paper/case-studies/charities-jersey-2014/` (58
across 7 files), `jl4/experiments/` housing-act (29) and PDPA (8).

**Two shapes are out of reach of ANY static edge, and are recorded as such** so that a later lint
is not written as though it could reach them: **open-class targets** ("notwithstanding any other
provision"), and the **comparative override** at
`paper/case-studies/charities-jersey-2014/part-5-governors.l4:219-241`.

**What a derived edge set unblocks.** Catala labels
(`jl4-core/src/L4/Catala/Lower.hs:1334-1357`), Blawx `overrules`, LegalRuleML `Override`, and the
§4.2/§7.5 acyclicity check — four consumers that today have nothing to consume.

**If a construct is wanted in this pass anyway**, the ruling prefers **option 3** (standardise the
two-layer defeat idiom that already works, as a documented house pattern plus a lint) over **option
4** (the `@subject-to` annotation): the defeat idiom is checked by construction and already runs,
whereas the inert annotation would be believed by four consumers with nothing able to contradict
it.

**What review changed.** The prior analysis recommended the annotation. This ruling declines it, on
the probe above and on `modeBClauses`'s actual scope, and replaces "design the syntax" with "derive
the edge, then rule the syntax on what you find". The five constructs declined on 2026-09-05 were already the
prior analysis's recommendation and were unchanged by review. `§10.8` Q1 and Q3 **stay OPEN** _(true when written; both answered since — §12.3.3)_; §10.9 records
the one correction to §10.8's settled findings.

**Owed, and not done by the author of this change, which has no GitHub write authority:** cross-post
this ruling to smucclaw/l4-ide#640.

---

### 12.2 §10.9 — the write side IS written down: it is discharged by CALL, not by BRANCH order

**Correction to §10.8 S3, recorded 2026-09-05 with §12.1.** S3 says:

> The weaving is _not_ written down — it lives in comments (§10.3). This is the isomorphism cost of
> having no write side, and it grows with every subject encoded.

**That is too strong, and the same witness that decided §12.1 is what narrows it.** At
`probate-administration-act.l4:899-901` the override is discharged by a **type-checked call to the
overriding provision, negated** — ``NOT (`s 6(1) — …` g)`` — conjoined into the overridden
provision's own body. That is the weaving, and it is in the code, not in a comment. It is also not
`BRANCH` order: nothing about the arm sequence carries it.

**S3 narrowed:** _the KIND of the weaving is not written down._ A reader can see **that**
`s 8(3)` consults `s 6(1)`, because the call is there and the type-checker enforces it; what a
reader cannot see is **whether** that call is a priority declaration, a carve-out, a proviso or a
savings clause — §2.1–§2.7's seven roles are indistinguishable at the call site. That is the real
isomorphism cost, and it is what §12.1's lint is a first step against: the lint can find the edge
and can say when the `@ref` prose promises an edge the body does not make, but it cannot classify
the role, and neither can anything else in the tree today.

**The bug class this idiom produces is already documented in the corpus**, which is why the lint
pays for itself: `probate-administration-act.l4:890-896` records an earlier draft of s 8(3) that quoted
its opening words, the antecedent "where more than one person is appointed an executor by a will", in
an inert string and tested only the conjuncts either side of them, so the decision answered `TRUE` of
a sole-executor will — "a subsection reporting itself satisfied where its own opening words do not
reach". _(Corrected 2026-12-02: this paragraph said the quoted words were "Subject to section 6"; the
file says they were the antecedent.)_ An `@ref` promising an override over a body that calls nothing
is the same bug with an override's words in place of an antecedent's, and it is machine-detectable.

**Unchanged:** S1, S2, S4, S5 and the open questions Q1, Q2 and Q3 of §10.8 _(the three questions have since been answered in §12.3.3; S1–S5 are unchanged)_.

### 12.3 The rulings the survey forces, and what each one cost — ANSWERED 2026-09-15/16

> **Status:** posed 2026-09-11 (as `## 11` on branch `mengwong/applies-corpus-survey`, never PR'd; by
> the time it landed `unstable` had its own §11 and §12, so it lives here as §12.3). **All five rulings
> ANSWERED** — A1–A4 marked by Meng on 2026-09-15, A5 on 2026-09-16 — on the APPLIES bench
> (<https://claude.ai/artifact/UTykRduqWbvkR7tqaK7X69>, store `applies-rulings/A1..A5`) and in chat, and
> recorded in §12.3.3 with his words. The recommendations he marked were the GM's, one opinion, no
> adversarial pass — said so on the bench. **Nothing here is implemented**; §12.3.4's sequencing is
> still the proposal for whoever builds it.

#### 12.3.1 What review changed before any ruling was taken

Recorded because it moved the answer, not just the wording. The first draft of §10.2 argued that
the `appl*` homonymy was a **parsing** hazard, citing the mixfix collision traps. That inferred a
hazard from a frequency count without reading the lexer, and it was wrong: backtick-quoted names
are a single opaque token (`Lexer.hs:496-499`), so a reserved word cannot collide with them. The
claim is withdrawn in §10.2 and the three risks that survive checking are named there.

**Consequence for the rulings below:** the homonymy count was the main argument against spelling the
read as a keyword, and it no longer carries that weight. A1-A5 are posed with the corrected version.

#### 12.3.2 A question that was missing: where does the verdict live?

§10.8's Q1 offered a binary — Boolean primitive, or verdict primitive. That framing omitted the
option with the most precedent in this repo. Three places can own an applicability verdict:

| Home             | Mechanism                                                   | Precedent                                                                                        |
| ---------------- | ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------ |
| **userland**     | each encoding declares its own enum                         | the status quo — and §10.5 measures its cost: four Acts, four incompatible conventions, one week |
| **a library**    | one `DECLARE … IS ONE OF` in `jl4-core/libraries`, imported | `hierarchy.l4`, `jurisdiction.l4`, `legal-persons.l4`, the actus vocabulary family               |
| **the language** | a primitive the typechecker and evaluator know about        | none for a domain vocabulary of this kind                                                        |

The library option is absent from §10.8 and should not have been. It buys one shared vocabulary
across subjects — which is what §10.5's finding actually asks for — while leaving the vocabulary
revisable by a version bump rather than a language change.

Second omission: **three-valued applicability needs no new construct.** `MAYBE BOOLEAN` is in the
language, and the Guardianship of Infants encoding already used `NOTHING` for exactly this case
(§10.5). Whatever else is decided, the uncertainty case is expressible today.

#### 12.3.3 The rulings

Stable identifiers, for answering in place. Each says what it decides, what it forecloses, and how
expensive it is to get wrong.

---

**A1. Does the derived `applies` include conjunct 1 (`inForce`)?**
**RULED 2026-09-15 (Meng, `accept`): yes — include `inForce`.** Meng: _"A1: I take your
recommendation."_ The recommendation, with its two conditions, now binding: **(1)** where no pin is
active and a provision carries no commencement data, `inForce` is `TRUE` — written into the derivation,
not left to the evaluator; **(2)** the within-version read (conjuncts 2–4) stays available as its own
named projection. The asymmetry that decided it: an `applies` written as within-version silently
changes meaning the day someone pins a date on that module; one written to include `inForce` never
changes meaning. The word means what a lawyer means by it.
_Subsumes nothing; this ruling was not previously posed._

The only ruling here that does not defer, because it is the one place the read side touches
machinery that has already shipped. The four `EVAL` pins are live
(`TEMPORAL_EVAL_SPEC.md`; `Environment.hs`), and purely-temporal applicability is being hand-written
into the corpus now — Wills Act s 5(9) is nothing but a commencement boundary, and CA 2006
s 724(5)(a) (§9.4) reads `applies` as of a past purchase.

- If **yes**, every read composes with the ambient temporal context for free, and a read under
  `EVAL … UNDER RULES EFFECTIVE AT` means what a lawyer would expect.
- If **no**, `applies` is a within-version predicate and the corpus needs a second, temporal
  predicate beside it permanently.

**Cost of getting it wrong:** every subject encoded before this is settled picks an answer by
accident, and the two answers are not interconvertible after the fact. This is the ruling to take
first even if the rest wait.

---

**A2. Where does the verdict vocabulary live?** _Subsumes §10.8 Q1._
**RULED 2026-09-15 (Meng, `modify`): a canon common-types library — and, sharper, under the
subject.** Meng: _"A2, yes, go ahead with modify; surely any types that belong to a subject should show
up under that subject, not in global libs?"_ So the table below is read with a fourth row the survey
did not pose: **(0)** a type that belongs to one subject lives under that subject in canon; **(1)** only
genuinely cross-subject vocabulary goes in a canon common-types library; **(2)** `jl4-core/libraries`
is the home only for types the compiler computes over — and under A3, applicability is not one of
them. What moved the recommendation off `jl4-core/libraries`, measured 2026-09-15: the requirement
§10.5 states is _one shared vocabulary_, not _shipped with the compiler_; canon is public; a
`jl4-core` library change reaches a user only through a release (main was 1680 commits behind
`unstable` that day) while a canon commit is live at once; and the six members were measured in one
subject. Costs to pay, all measured: canon has no shared-library convention yet
(`docs/directory-conventions.md` shares only `source/` within a subject); the subject that measured
the six members lives in l4-ide (`legal/sg-succession`, now vendored from canon — see
`CANON-REGRESSION-CORPUS-SPEC.md`); a resolution path for a canon-wide library in every rig.
Options and their forecast, per §12.3.2:

| Choice                     | canon growth                                    | the six export backends                                           | verifier / ROBDD                         | NLG                                                      | reversibility       |
| -------------------------- | ----------------------------------------------- | ----------------------------------------------------------------- | ---------------------------------------- | -------------------------------------------------------- | ------------------- |
| Boolean, userland verdicts | re-invented per subject; measured cost in §10.5 | cleanest — every target is Boolean-native                         | cleanest                                 | neutral                                                  | high                |
| Library verdict            | one vocabulary, imported                        | fine — an enum; DMN itemDefinitions already carry enums (PR #175) | unaffected: verify the Boolean conjuncts | gift — corpus verdict members are already full sentences | high (version bump) |
| Language primitive         | one vocabulary, enforced                        | every backend must track vocabulary changes                       | typechecker coupling                     | same                                                     | low                 |

**The honest uncertainty, which argues against the third column.** The six members of §10.4 were
measured in **one subject, succession law**. Two of them — renvoi and empty-domain — may be
conflict-of-laws artefacts rather than general structure. Freezing six members observed once into a
language primitive would repeat, at much greater cost, exactly the over-generalisation §12.3.1
withdrew.

---

**A3. How is applicability-under-uncertainty represented?** _Part of §10.8 Q1._
**RULED 2026-09-15 (Meng, `accept`): `MAYBE BOOLEAN`, no new primitive.** Meng: _"A3: I take your
recommendation."_ Every derived projection is `MAYBE BOOLEAN`; if A2's library carries an
"undetermined on this evidence" member, the library states the mapping `NOTHING ↔ that member` in one
place. _Rebuttable_ (§6.4's defeasance) and _unknown_ stay distinct; the corpus conflates them today.
Nothing is foreclosed — a later primitive could desugar to `MAYBE`; what is fixed is §10.5's
four-spellings problem.
`MAYBE BOOLEAN` (available today, already used for this in the corpus), a three-valued primitive, or
a member of A2's verdict. §10.5 is the evidence that _something_ must be chosen: four Acts in one
corpus chose four different things, each deliberately. Note the tie to the ladder's
FALSE-vs-UNKNOWN axis (PR #191) and to §6.4's defeasible Boolean — a read that can be rebutted and a
read that is unknown are different things, and the corpus conflates them today.

---

**A4. How is the read spelled?** _Subsumes §10.8 Q2. Recommended: defer._
**RULED 2026-09-15 (Meng, `modify`): the label _is_ the read — `` `s 27` p ``. No keyword, no
reification.** Meng: _"I've always preferred the short names like just `s 27`. I thought we might go
higher order but that seems risky."_ Offered two readings — (i) the label supplies the verb, as the
clitic supplies _is_, so the derived projection is named by the node's label alone; (ii) a short label
plus a keyword, `` `s 27` APPLIES TO p `` — he took (i): _"A4, i'd prefer i."_ Both reject the
higher-order forms (`` `s 27`'s `applies` ``, or `applies` taking the provision as a value); R10 stays
the escape hatch. This overrides the deferral recommended below: the spelling is decided, the keyword
is not coming. **Two things owed before it is built:** the four conjunct projections need spellings of
their own (the label alone names the whole read); and a measurement — whether a section heading's
name can double as a function name in the same module without colliding in name resolution.
The GM's position, recorded because Meng asked: neutral-to-supportive.
Keyword (`` `s 27` APPLIES TO p ``), derived projection names (`` `s 27 applies` p ``), a selector on
the label (`` `s 27`'s `applies` p ``), or a stdlib mixfix. §12.3.1 removes the parsing objection to the
first; the residual objections are the NLG round-trip and reader ambiguity.

**Why defer:** the strongest argument for a keyword is readability under isomorphic drafting, and
that argument is best settled by seeing what encoders write once the projections exist. Deriving
names first (§12.3.4) costs nothing that a later keyword would have to undo — the keyword becomes
sugar over names that already work.

---

**A5. Are selector reads the same construct?** _Subsumes §10.8 Q3._
**RULED 2026-09-16 (Meng, `accept`): separate, for now.** Meng: _"I will take your recommendation
for separate for now."_ Selectors are stdlib functions over the per-node Boolean projections, not a
generated family; the two wizard selectors stay hand-written; revisit after the next wizard. The
basis, shown against the five §10.7 sites: two (both wizards — `` `which part of Rule 501(a)(4) applies
to` ``, `` `which limb applies` ``) would gain from a generated `` `which of <parent> applies to` ``;
three would not (`` `the schedule that applies in` `` already returns a field of a richer record; `` `the
law that applies` `` and `` `the provision applied` `` are answer-record fields, the last not even a
label); none would get its prose generated; and the family reading forces an overlap semantic
(`LIST` vs first-match) that the corpus decides per site today, plus a generated enum per parent node
— a mild form of the reification A4 rejected. Nothing forecloses the family reading later: its
selectors are definable over these projections.
§10.7 found five reads that return _which_ provision governs rather than whether one does, two of
them returning explanation prose rather than a label. Either applicability is a family of which the
Boolean read is one member, or selectors are a separate construct that happens to share a verb. The
second reading is cheaper; the first is the one that would let `` `which part of Rule 501(a)(4)
applies to` `` and `` `the schedule that applies in` `` be generated rather than hand-written.

#### 12.3.4 Proposed sequencing, for whoever picks this up

This is a proposal, not a ruling, and deliberately front-loads the reversible work.

1. **Derive the four conjunct projections per labelled node (I1).** Needs no ruling: §10.3 measures
   that encoders already hand-write exactly these, at every structural level (§10.7). Reversible,
   and it gives §9.6's stratification check something to attach to. The pilot named in §8 item 6 —
   Contracts (Rights of Third Parties) Act 2001 — still stands, and the survey adds two better ones:
   Wills Act s 5(9)/s 27 and Charities (Jersey) Art 10(4)/27(1), which already have the hand-rolled
   predicates to diff against.
2. **Take A1**, because the corpus is accumulating reads that assume an answer.
3. ~~**A2 into `jl4-core/libraries`** if the library option is chosen, so subjects converge without the
   language committing.~~ _Overruled by A2's mark (2026-09-15): the verdict vocabulary goes in canon, and
   a type that belongs to one subject lives under that subject. The six-member verdict was measured in
   one subject (succession), so under that rule it lives under `subjects/sg/succession/` until a second
   subject needs it — there is nothing to put in a common library yet, and nothing in `jl4-core`._
4. **A4 and A5 after two more subjects** have used the projections.

The write side (`SUBJECT TO` et al.) is not in this sequence and remains the larger prize: §10.3
measures that weaving currently lives in comments, and three shipped export backends have
defeasibility constructs with nothing in L4 to lower into them.

### 12.4 `UNLESS` means `AND NOT` and nothing more; burden of proof, if it comes, is explicit. ANSWERED 2026-12-14.

> What is built of this section and the next: [`specs/as-built/not-reach.md`](../as-built/not-reach.md), rules B5 to B7.

Meng ruled by voice on 2026-12-14, in a call about the `NOT` precedence question and Commons PRs #97, #106 and #109.
Of this section only R3 is built: the prefix `UNLESS b`, by the commit "parser: a bare UNLESS b means NOT b, with UNLESS's own precedence"; it was merged into `unstable` in #1079 (2cfcd0df4) on 2026-12-17 (SET-OPERATORS-SPEC §18.4.1).
R1 records what `UNLESS` already is and R2 rules out a construct, so neither builds anything.

**R1. `UNLESS` carries no defeasibility.**
`a UNLESS b` means `a AND NOT b`, as `doc/reference/operators/UNLESS.md` and `infixUnless` (`jl4-core/src/L4/Parser.hs`) already have it, and §6.1's "`UNLESS` with defeater semantics" is declined.
No burden of proof, presumption or exception-to-a-default reading attaches to the keyword.
Meng's reasons, in substance: he will not give a single keyword connotations it does not state; C-style and Perl-style languages define `unless` plainly and get away with it; and a lawyer who reads more into it is "making liberal use of their imagination".
Review raised two points against, recorded here and not adopted: in Perl and Ruby `unless` is a conditional ("if not"), not an infix `AND NOT`, so the precedent is close but not exact; and in legal drafting "unless" often allocates the burden of proving the exception to whoever relies on it, so drafters may still need a way to mark that (R2).

Reading by Claude, 2026-12-17, not ruled: none of this bars a backend from rendering `c UNLESS d` as a base rule plus an exception, where its target language has exceptions.
The shipped Catala Mode B does: `modeBClauses` (`jl4-core/src/L4/Catala/Lower.hs:1838`) lists the `c UNLESS d` shape in its Haddock (`:1828-1831`), and a harness checks that both renderings agree on every truth assignment (`CatEqv`, `jl4-core/src/L4/Catala/IR.hs:354`).
Blawx Mode B is specified to do the same for the same shape (`BLAWX-EXPORT-SPEC.md` §4.3, `:451`), and is not built: R6 ships Mode A first (`:1274`), and `jl4-core/src/L4/Blawx/` and `jl4/app/L4/Cli/Blawx.hs` hold no Mode B and no `--idiomatic-defeat` flag (grep, 2026-12-17).
Both are renderings of the one `AND NOT`, chosen by the backend, and not a meaning of the keyword.

**R2. If L4 takes on burden of proof, it does so with a construct of its own.**
A new keyword or directive, not a connotation of `UNLESS`, and not inferred from the shape of a rule.
The theory exists on the PROLEG bridge (`jl4-proleg/docs/burden-of-proof.md`, `L4.Proleg.Burden`).
The library does not have three-valued connectives: `jl4-core/libraries/negation-as-failure.l4` has only `holds`, `naf` and `presumed`, each taking a `MAYBE BOOLEAN` to a `BOOLEAN` (`:16-35`).
`knot`, `kand` and `kor` are a pattern to copy, in `jl4/examples/ok/negation-as-failure-examples.l4:92-118`, and `doc/reference/libraries/negation-as-failure.md:65-66` says they "will not be added" to the library, because the evaluator itself is to carry an unknown input through `AND`, `OR` and `NOT` (#526).
What is missing is the surface construct and a ruling on its spelling.
A burden construct needs "not proven" kept apart from `FALSE`, or it adopts negation as failure everywhere (§5.6).
§5.6's requirement stands: an override construct should be able to carry the burden allocation; that construct is the R2 one, not `UNLESS`.

**R3. `UNLESS` alone means `NOT`.**
Where `UNLESS` is the only Boolean operator, with no left operand, it means `NOT`: `UNLESS b` is `NOT b`.
This is not a special case.
`a UNLESS b` is `a AND NOT b`, and a missing left operand takes the identity of `AND`, which is `TRUE`, just as an empty conjunction is `TRUE` and an empty disjunction `FALSE`; so `UNLESS b` is `TRUE AND NOT b`, which is `NOT b`.
(The burden-of-proof note makes the same move: its §4.2, "the identity is the presumption", is the value a monoid falls back on when nothing is given.
A burden construct under R2 would attach where this `TRUE` stands.)
Before #1079 the parser had only the infix form (`infixUnless`, precedence 1); the prefix form is built, with regression fixtures (`jl4/examples/ok/prefix-unless.l4` and `jl4/examples/not-ok/tc/unless-in-operand-position.l4`), and merged into `unstable` in #1079 (2cfcd0df4) on 2026-12-17.
Its reach is ruled in §12.5: a leading `UNLESS` keeps precedence 1.

### 12.5 The design: a loose `UNLESS`, a tight `NOT`. Planned 2026-12-14; RULED 2026-12-17; BUILT, and merged into `unstable` in #1079 (2cfcd0df4) on 2026-12-17.

**Status (2026-12-17): ruled; built, and merged into `unstable` in #1079 (2cfcd0df4) on 2026-12-17.**
The leading `UNLESS` at precedence 1 is built by the commit "parser: a bare UNLESS b means NOT b, with UNLESS's own precedence" and merged into `unstable` in #1079 (2cfcd0df4) on 2026-12-17, with R-NOT-2 (`SET-OPERATORS-SPEC.md` §18.4.1).
Meng planned this design by voice on 2026-12-14.
On 2026-12-17 he ruled the tight-`NOT` half as R-NOT-2 (`SET-OPERATORS-SPEC.md` §18.4), and ruled with the same trigger word that a leading `UNLESS` keeps precedence 1.
The word was SKINNYJEANS, typed by Meng in the GM session at 2026-12-17T00:42:40Z.
§18.4 records R-NOT-2's four answers and not the `UNLESS` half, so this section is where that half is recorded.
When it was ruled nothing was built: on 2026-12-17 `origin/unstable` (`c9fac6b8ca`) and `origin/main` had only the infix `UNLESS` (`jl4-core/src/L4/Parser.hs`, `infixUnless`), and §18.4 said "None of this is built."
§18.4 says the seven steps are built, and merged in #1079.

**The design.**

- A leading `UNLESS` keeps `UNLESS`'s low precedence, 1, so `UNLESS a AND b` is `NOT (a AND b)`: the negation of a whole group, written at the left margin.
  By the same rule `UNLESS a OR b` is `NOT (a OR b)`.
- `NOT` binds tightly, in Python's placement, so `NOT a AND b` is `(NOT a) AND b`, as most readers take it.
- Together they give both readings a spelling with no special case for a `NOT` at the start of a line, which Meng rejected on 2026-12-14 as confusing and as damage to the parsing rules.

**How this meets what is already recorded.**

- **R-NOT-1** (`SET-OPERATORS-SPEC.md` §18.1, RULED 2026-09-05) declined a tight `NOT`, made `NOT`'s reach a layout scope, and refused the one-line `NOT a AND b`.
  Its reason was that a flip would silently re-mean the group negations the corpus writes on purpose.
  The refusal (§18.3) is built on `main`: #846 put it there (merge `6fb0a08cfc`, 2026-12-05; `jl4-core/src/L4/TypeCheck.hs:194` on `origin/main` calls `detectSameLineNotReach`), and #1079 removed it from `unstable`; `main` has released it since build 114 (tag `l4-ide-build-114`, 2026-12-09).
- **R-NOT-2** (§18.4, RULED 2026-12-17, built, and merged into `unstable` in #1079 (2cfcd0df4) on 2026-12-17) reopens the half that R-NOT-1 declined.
  It gives `NOT` Python's placement: tighter than `AND`, `OR`, `IMPLIES`, `UNLESS`, `RAND` and `ROR`, looser than comparisons.
  Meng's four answers were: Q1 Python's placement; Q2 option (b), a string label directly after `NOT` stays inside its operand (ruled again on 2026-12-20: the label takes a bracket, and its absence is an error; not built, `SET-OPERATORS-SPEC.md` §18.4.2); Q3 a one-release warning for a `NOT` that reached over a deeper-indented connective under the old rule; Q4 met, since #846 put the refusal on `main`.
  Merged in #1079, it retired the one-line refusal on `unstable`, and a `NOT` there no longer reaches over a deeper-indented connective (§18.4, its table and "What would make this true", step 4).
- So this design is R-NOT-2, plus R3, plus the ruling that a leading `UNLESS` keeps precedence 1.
  R3's meaning, `UNLESS b` is `NOT b`, does not depend on R-NOT-2.
  What R-NOT-2 changes is how far `NOT` reaches, and a leading `UNLESS` reaches by its own precedence, whatever `NOT` does.

**Measured 2026-12-14** (text scans, not the parser; a scan can both over-count and under-count, as §18.4 says):

- `legalese/commons` at `c3563529` now holds 10,931 `.l4` files, against 1,009 in §18.4's census.
  `etc/check-not-precedence.mjs --dir .` reports 14 one-line findings in 9 files, the sites legalese/commons#97, #106 and #109 bracket.
  A scan for a `NOT` whose operand reaches a deeper connective on a later line, outside any bracket (§18.4's silent "M" sites), finds 1 candidate, and it is a false hit: `mccpa-minor-cases.l4:329`, where the `NOT`'s operand ends at `THEN`.
  So R-NOT-2's "no silent change in Commons" still holds, on a corpus ten times larger.
- This repository at `60f9d01` (2,297 tracked `.l4` files: `git ls-tree -r -z --name-only 60f9d01`, which also counts two file names that plain `ls-tree` quotes because they are not ASCII): the same scan finds 15 candidates in 13 files.
  §18.4's census was taken at `3bce21d7d`, when the tree held 1,208 `.l4` files, and found 12 sites in 11 files: 10 by the parser, and 2 by a text scan of files that do not parse.
  So the two counts are of different trees and by different instruments, and the difference between 15 and 12 is not explained.
  §18.4 calibrated its scan on the files that do parse: it found 9 of the parser's 10 sites, with 2 false hits, so the scan's error runs both ways.
  The 15 candidates were not read here, so which are real sites, which false hits and which are in files written since is not known.
  A scan of this kind also reads block comments: `jl4/examples/legal/imaginary-alcohol-act.l4:81` is a bare `NOT` with a deeper `AND` group below it, but it sits inside a `{- … -}` quotation of the provision (`:75-87`), and the code at `:91` brackets its operand, so it is not a site.
- 20 lines here begin with `UNLESS`, in 9 files (`git grep` at `60f9d01`, checked 2026-12-17).
  Each follows a line that holds its left operand, so all are infix continuations.
  A prefix form would not touch them, because it would be tried only where an expression starts.
- No compiler could be built or downloaded in the session that measured this, so nothing here was run through `l4`.

---

### 12.6 Output modification is undeclined. ANSWERED 2026-12-15.

Meng, in chat on 2026-12-15 at 14:31 UTC, while §13 was being drafted: "If we need to revise the spec to undecline "output modification", I'm all for it."

Meng's words are conditional ("if we need to").
Asked whether this record should stay ANSWERED or become a proposal, he confirmed it, in chat at 16:14 UTC the same day: "12.6 can stay ANSWERED."
So his words answer §13.8 Q3 (do the passages of §13.5 reopen the construct?), and the condition is taken as met.

**What is ruled.**
§12.1's decline of output modification (§2.4, written `QUALIFIED BY` in §6.5), taken on 2026-09-05, is withdrawn.
Output modification is again a construct to be designed, and the disposition columns of §6.1 and §12.1 say so.

**What is not ruled.**
Its spelling: `QUALIFIED BY` stays a placeholder.
Whether it is built as syntax or first as a check over existing code, as §12.1 chose for priority.
The order of several pieces of advice that modify one result is not part of this ruling; it was ruled on 2026-12-16 under §13.8 Q2.
Meng's note at the head of §12.1 scoped the 2026-09-05 decision and its related work, this decline included, as temporary and subject to modification once this spec is built out, with keywords expected in the long run; it is read here as covering this ruling too.

**Evidence.**
§13.5: four statute passages, found by a text search over the 361 of §13.1, in which one provision takes another provision's amount and changes it; the pilot's readers had no label for that and filed them under `PRIORITY` or `GLOBAL`.
§12.1 says the five constructs it declined "were already the prior analysis's recommendation"; that analysis's measurement for output modification is not recorded in this spec, so no recorded measurement is overturned here.

---

## 13. The write side measured: what statutes do with the phrases, and the semantics that asks for

> **Status: PROPOSED 2026-12-15; Q1, Q4 and Q5 RULED 2026-12-15 and Q2 RULED 2026-12-16 (§13.8); nothing here is built.**
> §13.1–13.2 are a measurement; §13.3–13.7 are proposals, decided by Claude 2026-12-15, pending Meng's review, except where §13.8 records a ruling.
> §13.8 lists the questions that are Meng's: Q1, Q2, Q4 and Q5 are ruled (Q2 on 2026-12-16, on card Q2b), and Q3 is answered (§12.6).
> §13.9, added 2026-12-16, specifies Q4's option B with option C beside it, one of the two courses Meng's note on Q4 offered; it is a proposal.
> Every count below is a label given by language models of one family (Claude), checked by no human and no other family.
> The runnable companion is `jl4/experiments/subject-to-semantics.l4`: invented rules, no new syntax, 17 assertions that `l4 run` checks.

§8 item 1 asked for real examples of each pattern, and §10 measured the read side only.
This section measures the write side on statute text, sorts what it finds into §2's taxonomy, §9 and §11, and proposes semantics for what does not fit.

### 13.1 What was measured, and what it does not show

- **Phrases.** "Subject to", "notwithstanding", "despite", "without prejudice to" and "except as provided in".
- **Stage A, 102 passages:** Singapore 58, United Kingdom 29, India 15, taken from third-party legal-search services (for Singapore, partly from six whole Acts one of them supplied).
- **Stage B, 259 passages:** from source texts deposited in `legalese/commons` at `93cf0547b`: Singapore 87, United Kingdom 33, New Zealand 32, Australia 28, Jersey 27, United States 26, Canada 26.
- **Readers.** Three blind readers per passage (two Sonnet 5.5, one Haiku 5.5), each given the passages in a different order and a codebook whose first seven labels are §2.1–§2.7 and whose next six are usages later work had found.
  Stage B's codebook added one label, `FACT_NO_BAR`, which Stage A's adjudicator had proposed.
- **Labels used below.** The codebook is kept with the passages; in short:
  - `PRIORITY`: one provision prevails over another that is named.
  - `GLOBAL`: the provision prevails over, or yields to, a whole instrument or an open class ("any other law").
  - `CARVE_OUT`: cases are taken out of a rule's scope.
  - `PROVISO`: the rule applies, and the phrase qualifies its result or how a right may be used.
  - `SAVINGS`: the provision says that it does not limit or displace another.
  - `STATUS`: an ordinary predicate ("goods subject to duty"), not a connective.
  - `APPLICABILITY`: part of saying whether, or when, a named provision applies.
  - `ACTOR_ACT`: the rule yields to an act of a named person, such as a determination or consent.
  - `DEFEASIBLE`: a conclusion holds by default and a later finding can displace it.
  - `DYNAMIC_PRIORITY`: which provision prevails is decided by comparing them on the facts.
  - `FACT_NO_BAR`: a stated fact, event or pending step does not stop the rule from operating, and no competing provision is named.
  - `CONDITION_PRECEDENT`, `SCOPE_RESTRICTION`: §2.3 and §2.6.
  - `QUALIFIES_REACH`: the cited provisions change what a right or duty reaches in a class of case, without removing it.
  - `OTHER`: none of these; the adjudicator then names and defines a new category.
- **Adjudication.** Fable 5.2 read every passage on which the three readers were not unanimous, every one any reader called `OTHER`, and a random tenth of the unanimous ones as a control; it changed none of the controls (0 of 18 in Stage B).
- **Agreement, Stage B.** The two Sonnet readers: Cohen's kappa 0.965; each against the Haiku reader: 0.643 and 0.641.
  All three agreed on 183 passages, exactly two on 75, none on 1.
  Stage A, with the three passages that were re-read after a text-cleaning fault was found: 0.907, 0.465 and 0.457; all three agreed on 53 of 102.
- **Not shown.** How often any usage occurs in any statute book (the passages are a sample of convenience, and Singapore was deliberately overweighted); that a label is right in a lawyer's sense; anything about languages other than English.
  A 60-passage set for human readers exists and has not been returned.
- The passages and labels are kept outside this repository.
  Every quotation of statute text below is from a deposit in `legalese/commons` at `93cf0547b`, at the path given.

### 13.2 The counts

Stage B, final labels by phrase:

| phrase                | n   | labels                                                                    |
| --------------------- | --- | ------------------------------------------------------------------------- |
| subject to            | 72  | PRIORITY 34, STATUS 13, PROVISO 12, GLOBAL 8, CARVE_OUT 2, three others 1 |
| notwithstanding       | 70  | PRIORITY 24, FACT_NO_BAR 24, GLOBAL 22                                    |
| despite               | 63  | PRIORITY 32, FACT_NO_BAR 17, GLOBAL 13, DYNAMIC_PRIORITY 1                |
| without prejudice to  | 31  | SAVINGS 31                                                                |
| except as provided in | 23  | PRIORITY 20, APPLICABILITY 2, SCOPE_RESTRICTION 1                         |

All 259: PRIORITY 110, GLOBAL 43, FACT_NO_BAR 41, SAVINGS 31, STATUS 13, PROVISO 12, CARVE_OUT 2, APPLICABILITY 2, and 1 each of CONDITION_PRECEDENT, ACTOR_ACT, DYNAMIC_PRIORITY, DEFEASIBLE and SCOPE_RESTRICTION.
Stage A (102): PRIORITY 31, GLOBAL 19, SAVINGS 16, OTHER 10, STATUS 8, CARVE_OUT 6, APPLICABILITY 5, ACTOR_ACT 3, PROVISO 2, DEFEASIBLE 2.
Nine of Stage A's ten `OTHER` passages are the usage Stage B calls `FACT_NO_BAR`: seven named so by the adjudicator, and two it named `OVERRIDE_OF_FACT` when they were re-read after a text-cleaning fault was corrected.
The tenth is an ordinary concessive inside a description of facts.

What the counts say, read with the passages:

- **"Without prejudice to" did one job:** `SAVINGS` in all 44 passages (13 in Stage A, 31 in Stage B).
- **The other four words each did several.** "Notwithstanding" split three ways almost evenly, so a construct cannot be chosen from the word.
- **Nothing here contradicts §4.5's equivalence of "despite" and "notwithstanding":** in Stage B both take the same three main labels, though similar labels do not show the same meaning.
  What §1.2's table does not list is that both words also take a **fact** as their object, not a provision: "notwithstanding the person’s death", "notwithstanding that the further appeal is pending" (§13.4).
- **`PRIORITY` is not a clean class.**
  At least three of its passages, and one `GLOBAL`, are after-advice on an amount, for which the codebook had no label (§13.5).
- **`STATUS` is not a connective** ("goods subject to duty"), so it needs no override construct.
  `l4 lint` says nothing about "goods subject to duty"; where a `STATUS` phrase does name another Act's section, it lists the mention as `external-instrument` under `--all` and counts it in its summary, which is not a finding.

### 13.3 Every label against the advice model

| label (Stage A / B)                              | home                         | advice kind (§2.8)                      | written today as, or proposed                                               | checked today by                        |
| ------------------------------------------------ | ---------------------------- | --------------------------------------- | --------------------------------------------------------------------------- | --------------------------------------- |
| PRIORITY (31 / 110)                              | §2.1                         | `around`                                | a call to the other provision, negated, written by hand (§12.1's witness)   | `l4 lint`                               |
| GLOBAL (19 / 43)                                 | §2.1 with §4.1's scope       | `around` over a class                   | proposed (§9.5): within one instrument, a conjunction over known provisions | nothing; `l4 lint` reports `open-class` |
| FACT_NO_BAR (9 / 41)                             | none before this             | `local` (§13.4), at one of three layers | §13.4                                                                       | nothing                                 |
| SAVINGS (16 / 31)                                | §2.5                         | identity                                | nothing, or a test that both provisions still apply                         | nothing                                 |
| STATUS (8 / 13)                                  | not a connective             | none                                    | an ordinary predicate                                                       | not needed                              |
| PROVISO (2 / 12)                                 | §2.4                         | `after`, or `before` on a permission    | a conjunct on the permission, or a transformed result                       | nothing                                 |
| CARVE_OUT (6 / 2)                                | §2.2                         | `around` or `before`                    | a negated call                                                              | `l4 lint` ("except as provided in")     |
| APPLICABILITY (5 / 2)                            | §9                           | a read, not advice                      | §9.5's projections (proposed)                                               | nothing                                 |
| ACTOR_ACT (3 / 1)                                | §11                          | `around`, installed by an act           | a ledger `RECALL` (§11.4, proposed)                                         | nothing                                 |
| DEFEASIBLE (2 / 1)                               | §2.7                         | `around`                                | an explicit test; `UNLESS` is not its spelling (§12.4 R1)                   | nothing                                 |
| CONDITION_PRECEDENT (0 / 1)                      | §2.3                         | `before`                                | a conjunct                                                                  | nothing                                 |
| DYNAMIC_PRIORITY (0 / 1)                         | §12.1's comparative override | `around` that reads both results        | a function choosing between two results                                     | out of reach of any static edge         |
| SCOPE_RESTRICTION (0 / 1)                        | §2.6                         | `before`                                | a narrowed input                                                            | nothing                                 |
| after-advice on an amount (no label)             | §2.4                         | `after`                                 | composition: the adjustment applied to the amount beneath it                | nothing                                 |
| concessive (1 in A, 8 filed as FACT_NO_BAR in B) | not a connective             | none                                    | part of a predicate                                                         | not needed                              |

The codebook's `QUALIFIES_REACH` was no passage's final label; readers gave it as a second choice for a few.

### 13.4 "Despite a fact": one idea at three layers

**The proposal.** Meng suggested in discussion (2026-12-15) that "despite X" is Reader's `local`: the rule is evaluated in an environment changed with respect to X.
(In Haskell's Reader monad, `local f m` runs `m` with its environment changed by `f`, and the change does not outlive `m`.)
The 50 passages labelled `FACT_NO_BAR` (9 in Stage A, 41 in Stage B) were sorted by which part of the environment changes.
One reader did the sorting (the author of this section, a Claude model, after seeing the labels).
A second reader, also a Claude model and blind to that sorting, agreed on 44 of the 50 (Cohen's kappa 0.82); its counts are in the column "n, second".
Of the six disagreements, the second reader put four in valid time (two the first reader put in defeaters, one in facts, one in none), one in a provision (where the first reader's own definition also puts it), and one in none.

| layer        | n   | n, second | what changes                                                                                   | in today's L4                                                                                 |
| ------------ | --- | --------- | ---------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| defeaters    | 28  | 24        | a bar that general law, an implication or another provision would raise is dropped             | nothing to drop in a closed-world encoding; the clause becomes a property that can be checked |
| facts        | 7   | 6         | the fact falsifies a condition of the rule itself, and the rule runs with it set the other way | a call with the fact replaced                                                                 |
| rule version | 4   | 4         | the fact is a repeal or a commencement, and the rule keeps the effect it had before            | `EVAL UNDER RULES EFFECTIVE AT`, which ships                                                  |
| valid time   | 1   | 5         | the fact is a later change of circumstances, and the matter is decided as things stood before  | `EVAL UNDER VALID TIME` exists as a clause; not exercised here                                |
| a provision  | 2   | 3         | the fact is another provision's conclusion, so this is `PRIORITY` written as a fact            | a negated call, as for `PRIORITY`                                                             |
| none         | 8   | 8         | an ordinary concessive inside a description; no rule is shielded                               | part of a predicate                                                                           |

Witnesses, quoted from the deposits:

- **Defeaters.** Value Added Tax Act 1994 s 85B(1) (`subjects/uk/value-added-tax-act-1994/registers/source-bundle/ukpga-1994-23.txt`): "Where a party makes a further appeal, notwithstanding that the further appeal is pending, value added tax … shall be payable or repayable in accordance with the determination of the tribunal or court against which the further appeal is made."
  The suspension it denies is not stated in subsection (1), so an encoding of subsection (1) alone has no defeater to drop.
  The rest of the section does hold exceptions while the further appeal is pending.
  Under subsection (3), subsection (1) shall not apply where, on an application by HMRC, the tribunal or court considers it necessary for the protection of the revenue.
  Under subsections (4) to (6), on the original appellant's application and where financial extremity might result, HMRC or the tribunal or court may decide how much is paid or repaid, require security, or stay the requirement to pay or repay.
  Subsection (7) ends all of these when the further appeal is determined.
  So the clause's claim is checkable with those named exceptions set aside: **turning the fact on never turns the conclusion off.**
  The companion file's §2a checks exactly that over every case, and the same check fails on a second encoding that writes the suspension in, which is its positive control.
  The check is one-sided: a rule that never concludes passes it, so §2a also asserts that the rule concludes in a case where the fact holds; and a rule that bars by its own condition (the Newfoundland and Labrador definition below) passes it too, so choosing the layer stays with the encoder.
- **The body may still read the fact.** Social Security (Contributions) (Jersey) Order 1975 (`subjects/je/social-security-contributions-order-1975/registers/source-bundle/ro_6108.txt`): contributions "may be paid notwithstanding the person’s death".
  The death is the rule's own antecedent, so masking the fact would break the rule; only the defeaters keyed on it may go.
  The second reader put this passage in valid time (the entitlement is fixed as it stood immediately before the death); on either reading the death stays in the antecedent.
- **Facts.** Income and Employment Support Act (Newfoundland and Labrador), section 15 (`subjects/ca/nl/income-and-employment-support-act/registers/source-bundle/SNL2002-cI-0.1-selected.txt`): "'live in the province' means physically present in the province, but an applicant or a recipient may, for a purpose prescribed in the regulations, be temporarily absent from the province and, notwithstanding that absence, he or she is still considered to live in the province".
  Here the bar is the definition's own condition, not a separate defeater, so dropping defeaters does not reach it; running the definition with presence set to true does (companion §2b).
- **Rule version.** Interpretation Act 1978 s 19(2) (`subjects/uk/interpretation-act-1978/registers/source-bundle/ukpga-1978-30.txt`): "An Act may continue to be cited by the short title authorised by any enactment notwithstanding the repeal of that enactment."
  That is a `local` on the rule-version axis, and L4 ships it, dynamically scoped by ruling (`TEMPORAL-RULE-VERSION-DESIGN.md` §1.4.3); companion §2c runs it.
- **A provision.** Australian Citizenship Act 2007 (`subjects/au/australian-citizenship-act-2007/registers/source-bundle/C2007A00020.txt`): the Minister may refuse "despite the person being eligible to become an Australian citizen again under subsection 29(2) or (3)".
  The fact is that subsection's conclusion, so the clause is `PRIORITY` over it, and `l4 lint` could check it if the eligibility were encoded.
- **No connective.** High Court of Australia Act 1979, compilation endnote (`subjects/au/high-court-of-australia-act-1979/registers/source-bundle/C2004A02147.txt`): "If, despite the misdescription, the amendment can be given effect as intended, …".
  Nothing is shielded: the sentence states one condition, that the amendment can be given effect as intended, and "despite" only notes that it is misdescribed.

**What follows, proposed.**
Neither "mask the fact" nor "drop the defeaters" covers all the passages alone: masking breaks the Jersey order, and dropping defeaters misses the Newfoundland definition.
Both are `local`, at different layers, and so, proposed, would be "notwithstanding section 3" (drop a named defeater) and "notwithstanding any other law" (drop a class), which §13.8 Q1's condition (ii) leaves with `around` for now.
Seen from the provision that yields, dropping it from the prevailing provision's defeaters is §2.8's `around` declining `proceed()`, which is how §13.3 files `PRIORITY` and `GLOBAL`: one edge seen from its two ends.
Only the 50 fact passages were sorted and run as `local`; the `PRIORITY` and `GLOBAL` passages were not.
So one construct with two parameters, a **selector** (a provision, a class of provisions, or a fact) and a **layer** (the defeaters, the facts, or time, meaning the rule version or the valid time), would cover `PRIORITY`, `GLOBAL`, the fact usages and the repeal savings.
That was put to Meng as §13.8 Q1, and the ruling (2026-12-15) takes it for a fact selector only: one semantic core, `local` at one of the three layers, with spellings later.
For a provision or a class selector, §2.8's `around` stays the stated semantics until a companion section shows a `PRIORITY` and a `GLOBAL` passage elaborating through `local`.
In a closed-world encoding the defeater layer is mostly a checked property rather than a computation, because the bar it drops is usually general law that the encoding does not hold.

### 13.5 After-advice on an amount, and why stacked advice needs an order

The codebook had no label for a provision that takes another provision's amount and changes it, so the readers filed these under `PRIORITY` or `GLOBAL`.
A text search for words that change an amount ("reduced by", "adjusted as", and the like) over all 361 passages found four in Stage B:

- Ontario Regulation 134/98 s 55(1.2) (`subjects/ca/on/ontario-works-act-1997/registers/source-bundle/O.-Reg.-134-98.txt`): "Despite paragraph 7 of subsection (1), the maximum amount payable under that paragraph shall be reduced by any amount paid under paragraph 7 of subsection 44 (1) of Ontario Regulation 222/98 …" (labelled `PRIORITY`).
- South Carolina Code s 12-6-1170(C)(1) (`subjects/us/sc/south-carolina-code-of-laws-title-12-chapter-6-south-carolina/registers/source-bundle/sc-code-title-12-chapter-6-income-tax-act.txt`): "Notwithstanding any other provision of this section, … the deduction allowed by this section must be reduced by the amount the taxpayer deducts pursuant to Section 12-6-1171" (`PRIORITY`).
- California Welfare and Institutions Code (`subjects/us/ca/welfare-and-institutions-code-division-9-part-3-chapter-2/registers/source-bundle/ca-wic-div9-part3-ch2-arts5-6-foster-care-computation-payment-of-aid-2026-10.lines.txt`): "Notwithstanding any other law, the maximum aid payments in effect on July 1, 2009, … shall be reduced by 8 percent" (`GLOBAL`).
- Newfoundland and Labrador Income Tax Act, 2000 (`subjects/ca/nl/income-tax-act-2000/registers/source-bundle/SNL2000-cI-1.1-selected.txt`): "Notwithstanding section 6.1, the amounts referred to in paragraphs (1)(a) to (d) … shall be adjusted as prescribed in that section for the 2022 taxation year" (`PRIORITY`).

A search finds only the wordings it looks for, so four is a floor, not a count.

**One piece of advice is plain composition.**
Meng's example (2026-12-15): A1, "Parking fees are $2 an hour on weekdays and $3 an hour on weekends, subject to rule A2"; A2, "If, on a public holiday, the usual hourly parking fee would be an odd number, then increase it by one dollar."
"The usual hourly parking fee" is A2's name for what §2.8 calls `proceed()`, the result beneath A2, and the woven rule is A2 applied to A1 (companion §1).

**Two pieces of advice on one result need an order, which the text may or may not state.**
Add A3, "A senior pays half the hourly parking fee."
With A2 outermost a senior pays 1.5 on a weekend holiday, and with A3 outermost 2; the two weavings disagree in 2 of the 8 cases, and the companion asserts all of it.
The order also decides whether A2 is defined at all: "odd number" presupposes a whole number, the prelude's `odd 1.5` is an evaluation error rather than `FALSE`, and with A3 beneath A2 the fee A2 reads can be 1.5.
Ruled 2026-12-16 (§13.8 Q2, option D): the compiler chooses no order; the encoding states one, per provision or per result, by a policy line, by a claim that the two commute, or as a search over stated candidates, and marks each order as from the text or as the encoder's choice.
`HOMOICONICITY-SPEC.md` Q3 ("Effect Ordering", written for automatic effects on obligations, in a spec that is itself OPEN) recommends "Require confluence where possible; specify priority for non-confluent cases. Compiler should warn about potential non-confluence."
Neither sets a default order; option D does not prefer confluence where it is possible, takes a stated order and a claim that the two commute as equally good, and marks where each order comes from.
Over finite inputs, commuting is checked by enumeration, as the companion does; over `NUMBER`, `l4 prove` decides it: in a probe it refuted commuting for a surcharge and a halving (fee 3, holiday, senior) and proved that a 0.92 discount and a halving commute for every number, and it refuses `DATE`.
Some statutes state the order themselves: the California Welfare and Institutions Code stacks reductions on one amount and gives each its base, "… as reduced by subdivisions (a) and (b) of Section 11450.01, shall be reduced by 2.7 percent …" (`subjects/us/ca/welfare-and-institutions-code-division-9-part-3-chapter-2/registers/source-bundle/ca-wic-div9-part3-ch2-arts5-6-foster-care-computation-payment-of-aid-2026-10.lines.txt`).
How often the order is left unstated was not measured.

**"Otherwise" reads the result without this provision.**
Drafters write the result without the present provision as "would otherwise", "not otherwise" or "apart from this section":

- State Development Act 2025 (WA) (`subjects/au/wa/state-development-act-2025/registers/source-bundle/mrdoc_49491.txt`): "Subsection (1) applies despite any provision of the designated Act that would otherwise limit the matters to which regard may be had in making the designated decision."
- Maryland Code, Tax–General title 10, subtitle 8 (`subjects/us/md/annotated-code-of-maryland-tax-general-article-title-10-income/registers/source-bundle/tax-general-title-10-subtitle-8-returns.txt`): "a nonresident individual who is not otherwise required to file a return shall file a return if …".
- Protection from Eviction Act 1977 s 4(3) (`subjects/uk/protection-from-eviction-act-1977/registers/source-bundle/ukpga-1977-43.txt`): "Without prejudice to any power of the court apart from this section to postpone the operation or suspend the execution of an order for possession, …".

Inside one instrument a compiler could produce "this result with every advice except this provision's" as an ordinary named function, under the materialising design rule §2.9 sets for amendments (a rule, not a build).
With an order declared, that equals `proceed()` only when this provision is outermost on the result: with A3 outermost, A2's `proceed()` is A1 alone, while every advice except A2's is A3 over A1.
Statutes also name a level by the provision they leave out, which `proceed()` cannot say: the Old Age Security Act (Canada) reads the amount of a full monthly pension "calculated without regard to subsection 7(5)", and IRC s 56(a)(5) reads "the deduction allowable under section 169 (without regard to section 291)".
In the commons deposits at `93cf0547b`, 45 lines in 20 files say "without regard to [sub]section N" and 102 lines in 29 files "apart from [sub]section N" (line counts, not classified; the first with "section" in the singular only; the first has no lines in the Singapore deposits and the second has two, without which it is 100 lines in 27 files); §13.1's five phrases did not include these idioms.
It could instead be evaluated as a `local` over which advice is in force, as `EVAL UNDER RULES EFFECTIVE AT` is over the rule version; that would inherit the limits that pin's ruling lists (it cannot cover a closure's body, an obligation's deadline, or values past its depth), whose warnings are ruled but not built.
The Western Australian section reads another Act, so it is §9.5's first escape and needs `HOMOICONICITY-SPEC.md` R10.
Ruled 2026-12-15 (§13.8 Q4): derived, first-order names for a result without named modifications, produced and materialised by the compiler inside one instrument, with reads across instruments left to R10; the set of modifications in force as a value rules can pass around stays open, not ruled out.

**Output modification is undeclined.**
§12.1 declined `QUALIFIED BY` (output modification) on 2026-09-05, "on measurement", and this spec does not record that measurement.
Meng wrote on 2026-12-15 that if the spec needs revising to undecline it he is "all for it", and confirmed the same day that the record of that, §12.6, stays ANSWERED.

### 13.6 An override computed by search

Meng's second example (2026-12-15), in his words: "Should Pv be true, then the override value of Q shall be computed under parameters given by the least set of changes to the parameters under B1 necessary for Pv to be false. If there are multiple least sets of changes then the override value is the value of Q under the majority of individual override values. If there is no majority then Q remains at its previous value Qv."
B1 is the rules and parameters that give the predicate P its value Pv, and Qv is Q's value under them.

- **What it needs.** P and Q as functions of the parameters (L4 has function values, so within one instrument no reflection over rules is needed); a search over parameter settings for those that make P false and are least changed; a vote over the values Q takes at the winners; and `proceed()` as the fallback, which is Qv.
- **It does not regress.** It fires only where Pv is true, and in every setting it evaluates Q under, P is false, so it does not fire there.
  Where P is already false the least change is no change, so the search alone would return Qv too; the guard is a shortcut, not a defence against regress.
- **Over a finite space, the solver is enumeration.** The companion's §3 runs it in plain L4 over three Booleans: three least changes, Q values 20, 10 and 10, override 10 (the majority, not the first value found); with 10, 20 and 30 there is no majority and Q keeps its value.
- **What the text leaves open, and an encoding must fix:** whether "least" counts changes or compares sets by inclusion; what one change of a `NUMBER` or `DATE` parameter is, since without a measure of distance there is no least one; which parameters may change; and whether the majority is over change sets or over distinct values.
- **Over infinite domains, evaluation does not call a solver** (ruled 2026-12-15, §13.8 Q5).
  The encoding states a measure of distance and bounds that make the search finite, or a solver's answer enters as recorded data with its provenance, which the evaluator checks setting by setting but cannot check to be least or complete.
  L4's `l4 prove` uses an SMT solver, but as a command run beside evaluation, not from inside it, and it gives a verdict on an assertion, not a least change.

### 13.7 Where the verification boundary falls, proposed

§2.9 says `before`, `after` and `around` advice treat the provision they wrap as a black box, and that only amendment needs its code.
Two things in this section need more than a black box:

- dropping "the defeaters keyed on a fact" needs to know which defeaters read the fact, which is a question about the call graph that `l4 lint` already builds;
- "would otherwise" with several pieces of advice needs the advice on one result listed and ordered.

Inside one instrument both could be answered at compile time: the first from the call graph `l4 lint` already builds, the second only once advice is declared, which is what this section proposes.
§9.5 and R10's closing paragraph list three escapes to `HOMOICONICITY-SPEC.md` R10: open quantification across instruments, application with modification (_mutatis mutandis_), and rules created at run time.
The second sits on the line: inside one instrument it is a materialised rewrite, and across instruments it needs R10.
So the boundary that matters is between what the compiler can resolve and what only the run time can, not between a provision's outside and its inside.
That restates §2.9's design rule (materialise, then check again) and widens it from amendments to advice.

### 13.8 Questions for Meng

1. **Q1. One construct or several?** A `local`-shaped construct with a selector (provision, class, fact) and a layer (defeaters, facts, or time), covering `PRIORITY`, `GLOBAL`, the fact usages and repeal savings (§13.4); or a construct per usage.
   **ANSWERED 2026-12-15 (UTC):** card Q1, option C scoped to facts, accepted by Meng (Override Semantics Rulings, <https://claude.ai/artifact/NNoNQybHZPpAeRsVJT9LyK>, collection `l4-override-semantics-1216`): one semantic core, `local` at one of three layers (defeaters, facts, time), for "despite" or "notwithstanding" followed by a fact, with spellings on a later card; conditions: (i) an elaboration target in the spec, not syntax; (ii) for a provision or class selector, §2.8's `around` stays the stated semantics until a companion section shows a `PRIORITY` and a `GLOBAL` passage through `local`, agreeing with the call encoding `l4 lint` reads; (iii) the encoder chooses and records the layer, and the defeater-layer check carries a non-vacuity control (the rule concludes in some case with the fact on); (iv) the valid-time layer stays provisional until a reader from another model family, or a human, settles its count (1 against 5); (v) before any spelling, the spec says how this core relates to `WITH` (R9) and to the `EVAL` pins; (vi) output modification (§12.6) and provisos stay separate, as `after` and `before` advice; Meng's note: "Some surface syntax might be useful for set-theoretic operations like “notwithstanding sections 12, 13, and 14, …”".
   Owed under it: the companion section of (ii); the reader of (iv); the text of (v), before any spelling.
   Condition (iii)'s control is in the companion for its one defeater-layer check (§2a).
   Meng's note is input to the spellings card; it names a set of provisions as the selector, which condition (ii) leaves with `around` for now, so it does not widen the ruling (this reading decided by Claude 2026-12-16, pending Meng's review).
2. **Q2. Must advice on one result be ordered, or shown to commute,** as `HOMOICONICITY-SPEC.md` Q3 recommends for automatic effects (§13.5)?
   **ANSWERED 2026-12-16 (UTC):** card Q2b, option D, chosen by Meng from the card's options without opening its recommendation (Override Semantics Rulings, <https://claude.ai/artifact/NNoNQybHZPpAeRsVJT9LyK>, collection `l4-override-semantics-1216`): "A with provenance: the compiler chooses no order; the encoding states one, per provision or per result, by a policy line that names its rule, its direction and its source, by a claim that the two commute, or as a search over stated candidates; and it marks each order “from the text”, with a citation, or “encoder’s choice, text silent”."; no note.
   Card Q2b replaced card Q2, whose mark (accept, with option B selected, against a printed recommendation of option A, modified) could be recorded as neither; Q2 is retired, and its mark stays in the store.
   Meng's note on Q2: "This is where “Lex posterior” and “Lex specialis” get realized. We count the cardinality of the non-wildcard terms of a pattern-matching: that’s specificity. Ordering gives us posterior. So does date of amendment."
   Under option D the maxims the note names are policies an encoding may state, each naming its rule, its direction and its source, and not orders the compiler applies of its own accord (this reading of the note decided by Claude 2026-12-16, pending Meng's review).
   The card recommended option D with seven further conditions; Meng marked D without opening the recommendation, so they are not part of the ruling, and they stand as the design, decided by Claude 2026-12-16, pending Meng's review:
   (i) two modifications of one result inside one instrument must be ordered by one or more of these, which may combine where a statute declares part of the order and leaves the rest to a search: (a) per provision, as statutes do ("as reduced by …"), or once per result, with the compiler checking that the two agree; (b) by a policy line that names its rule, its direction (which modification is outermost) and its source; (c) by a claim that they commute, checked by enumeration or `l4 prove`, with an evaluation error counting as a disagreement, and reported as an unchecked claim where it cannot be checked (`DATE`, or no answer); or (d) as a search over stated candidates, within Q5's bounds;
   (ii) every stated order, policy and candidate set is marked “from the text” or “encoder’s choice, text silent”, and quotes the words it rests on; a lint lists all of them, for an independent test pass to attack, and for a policy marked “text silent” it lists each pair the policy orders that enumeration or `l4 prove` has not shown to commute;
   (iii) a policy may rank by subsumption or by a count of terms, named as such, and neither ranks a guard that reads the result beneath it;
   (iv) no policy reaches across instruments, which stay with R10;
   (v) composition written by hand stays legal;
   (vi) the requirement is a lint finding first, as §12.1 chose, and the construct refuses once it is built;
   (vii) where the statute is silent, the encoder's order also goes in the fork register, with the other order beside it.
3. **Q3. Do the after-advice passages reopen output modification**, declined on 2026-09-05 (§12.1, §13.5)?
   **ANSWERED 2026-12-15, see §12.6:** output modification is undeclined.
4. **Q4. Is the weave a value the drafter can name** (to write "the fee with all advice except A2"), or something only the compiler sees?
   Ruling A4 (§12.3.3) kept the read side first-order ("I thought we might go higher order but that seems risky"); a derived name, like a section's label, would fit that ruling more easily than a weave passed around as a value.
   **ANSWERED 2026-12-15 (UTC):** card Q4, option B, accepted by Meng (Override Semantics Rulings, <https://claude.ai/artifact/NNoNQybHZPpAeRsVJT9LyK>, collection `l4-override-semantics-1216`): derived, first-order names for a result without named modifications, produced and materialised by the compiler inside one instrument; conditions: (i) an unnamed "otherwise" or "apart from this section" means every other provision's modification on that result, which equals `proceed()` only for the outermost provision, and the compiler flags the phrase in a provision that is not outermost; (ii) a named exclusion ("without regard to subsection 7(5)") gets one derived name per result and set of excluded provisions, spelled on a later card; (iii) B is the single-instrument elaboration of the core Q1 rules, not a second mechanism, and presupposes the declared order of Q2; (iv) reads across instruments stay with R10; Meng's note: "Let’s leave the door open to C in the future. Or do the design work now to spec B vs C and see how the red team feels about it."
   So option C (the set of modifications in force as a value rules can pass around) stays open, and nothing built for B may rule it out (this reading of the note decided by Claude 2026-12-16, pending Meng's review).
   Owed under it: the spellings of (ii); the order (iii) presupposes is the one the encoding states under Q2's ruling (option D).
5. **Q5. May evaluation call a solver** (§13.6 over numbers), or is that left to `l4 prove` beside it?
   **ANSWERED 2026-12-15 (UTC):** card Q5, option B for evaluation with C as the channel for solver answers, accepted by Meng (Override Semantics Rulings, <https://claude.ai/artifact/NNoNQybHZPpAeRsVJT9LyK>, collection `l4-override-semantics-1216`): evaluation does not call a solver, consistent with DU3b, R-V5 and R-V6; conditions: (i) over finite domains a B3-like rule is enumeration in L4, as in the companion; (ii) over numbers or dates the encoding states a measure of distance and bounds that make the search finite, or a solver's answer enters as recorded data (`ATTEST` / `RECALL`, with solver, version and script hash as its provenance), which the evaluator checks setting by setting (each recorded setting makes P false), though it cannot check that the set is least or complete; (iii) a solver-computed least change is not built, and `l4 prove` does not give one; Meng's note: "As proposed: B and C."
   Not built: anything that writes a solver's answer into a run, and, for a recorded solver answer, a typed wrapper like §11.4's and a trace rule like its "a fiat answer is never silent".

Next for the measurement, needing no ruling: a codebook v3 that adds after-advice on an amount, splits `FACT_NO_BAR` by layer, moves concessives out of the connectives, and fixes tie-break rules for the three boundaries on which readers split (`PRIORITY` against `CARVE_OUT`; "this section" as the target; subordinate legislation as the target); and a reader from another model family, or a human, for §13.4's sorting.

### 13.9 Naming a level of the weave: option B specified, with option C beside it

> **Status: PROPOSED 2026-12-16, decided by Claude, pending Meng's review; nothing here is built.**
> Q4 is ruled option B, with option C left open (§13.8); Meng's note on the ruling offered two courses, leaving C open or specifying B and C side by side now and putting them to a red team; this section takes the second.
> The red team ran on 2026-12-16; its findings are folded in, and summarised at the end.
> Its statute quotations are from deposits in `legalese/commons` at `93cf0547b`; its counts are line counts by regular expression, not classified passages.

**The reads to serve.**
Take a result R with a base provision and modifications M1 … Mn on it, in an order (stated by the encoding, §13.8 Q2).
Statutes read R at five kinds of level, and some also make the order a thing to be found from the data:

1. **The result beneath this provision**: `proceed()`, which A2 calls "the usual hourly parking fee" (§13.5).
2. **The result with every modification but this one**: "apart from this section", "would otherwise" (§13.5; condition (i) of Q4).
3. **The result without a named set of provisions.**
   Old Age Security Act (Canada), "calculated without regard to subsection 7(5)"; IRC s 56(a)(5), "(without regard to section 291)" (§13.5).
   The excluded provision need not act on R itself.
   Income Tax Act (Canada) s 18.2(1), in a formula (`subjects/ca/income-tax-act/registers/source-bundle/R.S.C.-1985-c.-1-5th-Supp..txt`), reads "the taxpayer’s taxable income for the year (determined without regard to subsection (2), paragraphs 12(1)(l.2) and 111(1)(a.1) and clause 95(2)(f.11)(ii)(D))", and paragraph 12(1)(l.2) is an amount included in income from a business or property, which taxable income reaches only through the computation of income.
   A read can also combine forms.
   IRC s 23(b)(2)(A) (`subjects/us/internal-revenue-code-of-1986/registers/source-bundle/usc26-ch1-schA-ptIV-sptA-C.txt`) reduces "the amount allowable as a credit under subsection (a) for any taxable year (determined without regard to subsection (c))", by a ratio taken of "the amount so allowable (determined without regard to this paragraph but with regard to paragraph (1))".
   The first parenthetical, read from inside the paragraph that reduces the credit, must mean, if the paragraph is not to read its own result, the credit beneath this paragraph and also without subsection (c); the second writes out "without this paragraph" and names one provision to keep in, which in B, where every provision not excluded is in, changes nothing.
   The set can be written with ranges and gaps, which is the set-theoretic syntax Meng's note on Q1 asks about.
   Taxation (Cross-border Trade) Act 2018 s 9(2) (`subjects/uk/taxation-cross-border-trade-act-2018/registers/source-bundle/ukpga-2018-22.txt`): "The reference here to the customs tariff in its standard form is to the tariff as it has effect without regard to any provision made under any of sections 10 to 15 or section 19(4)."
   Sections 10(5), 12(4) and 19(7) of that Act exclude any provision made under "any of section 9, sections 11 to 15 or section 19(4)", "any of sections 9 to 11, sections 13 to 15 or section 19(4)" and "any of sections 9 to 15".
   The list of powers is ss 9 to 15 and 19(4) (s 8(8)), and each of the four definitions excludes every power in it but its own: read 3, with the set being the whole list less its own power.
   There both R and the excluded set lie outside the Act: the tariff is made by regulations under s 8(1), and so is every provision made under the listed powers.
4. **The result without the provisions that have some effect.**
   Canada Pension Plan s 58(5) (`subjects/ca/canada-pension-plan/registers/source-bundle/R.S.C.-1985-c.-C-8.txt`): the pension "shall be calculated without regard to any provision of the provincial pension plan referred to in that subsection that reduces the pensions of contributors who have reached sixty-five years of age …".
   The set is chosen by what its members do, and its members are in another instrument.
5. **The result without one amendment.**
   42 U.S.C. 402(i) (Social Security Act s 202(i); `subjects/us/social-security-act/registers/source-bundle/usc42-ch7-schII.txt`): "such individual’s primary insurance amount (as determined without regard to the amendments made by section 2201 of the Omnibus Budget Reconciliation Act of 1981, relating to the repeal of the minimum benefit provisions)".
   On its face this removes one set of amendments and keeps every other, so it differs from `EVAL UNDER RULES EFFECTIVE AT` a date before them wherever a later amendment changes the same computation.
6. **The modifications applied in an order the data picks.**
   Income Tax Act 2007 (UK) ss 27(2) and 28(2) (`subjects/uk/income-tax-act-2007/registers/source-bundle/ukpga-2007-3.txt`): "Deduct the tax reductions in the order which will result in the greatest reduction in the taxpayer's liability to income tax for the tax year"; s 25(2) deducts reliefs and allowances "in the way which will result in the greatest reduction".
   Sections 27 and 28 then fix part of the order: s 27(3), "Subsection (2) is subject to subsections (4) to (6)", where (4) and (5) put the reductions under a listed set of provisions in the order of the list and (6) puts two kinds of foreign tax relief after every other; and s 28(3), "subject to subsections (4) and (5)".
   Section 25(2) is likewise made subject to a list of other provisions (s 25(3)).
   Florida Statutes s 196.031(8) (`subjects/us/fl/the-2026-florida-statutes-title-xiv-chapter-196-exemption/registers/source-bundle/fla-stat-ch196.txt`): after two named exemptions, the other homestead exemptions "shall then be applied in the order that results in the lowest taxable value".
   So the order is partly declared and the rest is found by a search over the orders that respect the declared part, as §13.6's least change is found by a search over settings; §13.8 Q2's ruling (option D) admits an order stated as a search over stated candidates; that a declared part and a search for the rest may combine is its design condition (i), not ruled.

Crude counts over the deposits' source texts: "without regard to any (other) provision" 11 lines in 7 files; "without regard to the (or any) amendment(s) (or modification(s)) made by" 6 lines in 4 files; "as if the amendment (or section, provision, subsection) had not been made (or enacted, or in force)" 68 lines in 45 files, one of them in a Singapore deposit (a floor, since the expression admits few determiners and nouns), of which 11 of the first 12 read are transitional provisions keeping the earlier text for earlier cases, like a pin to the day before the amendment.
Of the first count's 11 lines, one is about a contract's terms and one matches "provisional", which leaves 9 about law; 8 of those 9 exclude provisions outside the instrument that holds R (regulations made under a power, another plan, other law), and only one is inside it.

**Option B, as specified here.**

- **Universe.** Inside one compilation the compiler holds, for each result, its base, its modifications, and the constraint on their order: a fixed order, or a rule that finds one (read 6).
- **Two scopes of exclusion.** Reads 1 and 2 remove modifications on R only: read 1 is R without this provision and every one outside it on R, which is `proceed()`, and read 2 is R without this provision on R, as Q4's condition (i) words it ("every other provision's modification on that result").
  Read 3 removes its members wherever they act in R's computation, its call cone: on R itself, and on every result that R's computation calls, transitively, because Income Tax Act (Canada) s 18.2(1) excludes a provision that acts only inside income.
  That the named exclusion reaches the whole cone and the unnamed one only R is decided by Claude 2026-12-16, pending Meng's review; the two agree whenever no member of S acts on a result R calls, as in the Old Age Security Act, whose subsection 7(5) increases the pension itself.
  The compiler derives a cone exclusion by cloning each result in the cone under a name keyed on the result and S, removing the members of S from each clone's modifications, and pointing every call at the clones.
  A combined read such as IRC s 23(b)(2)(A)'s is R without this provision on R and S across the cone.
  Only cited names are derived: one per cited pair of a result and a set, with its cone.
  Q4's condition (iii) asks that B elaborate the core Q1 rules; evaluating R where the members of S are off would be Q1's `local` with a provision as its selector, which Q1's condition (ii) has not yet granted (it keeps provision and class selectors with `around` until a companion section shows them through `local`), so the two rulings meet here, and that companion section is what would join them.
- **Materialised.** Each clone is emitted as ordinary L4, typechecked again, shown in traces and listed.
  Because the clones redirect calls inside the bodies of other results, this is a source-to-source rewrite in §2.9's sense rather than boundary advice, so a derived function is read with the call graph of §13.7, not in isolation.
- **Limits of the specification.** Where the cone passes through a function value, the compiler cannot see which provisions it reaches, so the derivation is refused there; a cone that leaves the instrument is outside B by Q4's ruling (condition (iv)).
  The modifications are output modifications (`after` advice); input modifications (`before`) are not specified here.
- **Sets are spelled, not computed.** Ranges, unions, "every one in this list but this provision", and a comprehension such as "any provision of this Part that …" (as §9.5 expands "anything in this Part") are a spelling over labels the compiler knows, resolved at compile time; the spelling is the later card's, and Meng's note on Q1 is its input.
- **Order found from the data.** Read 6 needs a second kind of derived function: the best order over the known modifications, emitted as an ordinary L4 search over the orders that respect any order the text declares (at most n!), as the companion's §3 does for §13.6's least change.
- **Checks**, each a lint finding or an error, decided when it is built (for the order itself, §13.8 Q2's design condition (vi) proposes a lint finding first and a refusal once the construct is built):
  - (a) a set S none of whose members acts in its scope (R itself for reads 1 and 2, the cone for read 3) is flagged, since excluding it changes nothing and suggests a misread; a member of a range that acts nowhere is not, since ranges are written wide;
  - (b) a modification in R's cone that reads `R without S` while not itself in S reads a result that contains itself, and is refused, by adding these edges to the graph of §9.3 and §9.6 (proposed, not built), which is to be acyclic as well as stratified in its negative edges; the message names the combined form, "without this provision and S", which IRC s 23(b)(2)(A)'s first parenthetical leaves implicit;
  - (c) an unnamed "otherwise" in a provision that is not outermost on its result is flagged (Q4 condition (i));
  - (d) each derived function is concrete, so a presupposition it can break, like A2's "odd" over a halved fee, can be checked for it alone: by enumeration over finite inputs, or by `l4 prove` over `NUMBER`.
- **Read 4** is R10's on its facts, since the members are in a provincial plan.
  Inside one instrument, a set chosen by what its members do is a compile-time class if provisions are marked with what they do; a case-by-case reading (skip a member wherever it lowers the amount) would also skip members that lower it for reasons the text does not name.
- **Read 5** needs the amendment and the text before it in the compilation, since an amendment is a rewrite materialised under §2.9, not advice; an encoding of the consolidated text holds neither.
- **What B cannot do.**
  It cannot exclude members it does not know at compile time: provisions of another instrument, and regulations made later, are R10's (Q4 condition (iv)), and by the counts above that is most of what "without regard to any provision" excludes.
  A known member switched off at run time, such as one suspended by a recorded act, is not this case: that is Q1's core at the defeater layer, a guard on a known node.
  It has no rule that takes the excluded set as an argument; on the passages found inside one instrument each states its own set, so that costs nothing there, and the four standard-form definitions, where one function of a set would help, lie across instruments.

**Option C, as specified here.**

- **New kinds of value**: a set of provisions, and an environment, the provisions in force, under which a computation can be evaluated; that would be Q1's `local` with a provision selector computed from data, a selector Q1's ruling has not yet extended to provisions.
  A weave, the ordered modifications in force on one result, is that environment seen from one result; under the call-cone definition above a weave per result could not say "off in every result it calls", so the value C needs is the environment.
- **Operations**: evaluate a result under an environment; `without` and `only` a set; union, difference and ranges over sets; membership; filtering provisions by a predicate, which serves read 4; and an order found by search, which serves read 6 without a second derived kind.
- **Types.** Every modification in force on R has the type of a modification on R; C must also decide whether removing a provision that acts nowhere in R's computation is an error or does nothing.
- **Evaluation.** Like `EVAL UNDER RULES EFFECTIVE AT`, dynamically scoped, so it inherits the limits §13.5 lists for that pin (a closure's body, an obligation's deadline, values past its depth), whose warnings are ruled but not built; so where B refuses (a function value in the cone), C would evaluate, and could read the provision as still in force with no warning, which is the silent failure B's refusal avoids.
- **What C adds over B inside one compilation**: sets computed from the inputs, and one mechanism where B needs a derived kind per idiom.
- **What C costs.**
  A4 (§12.3.3), ruling how the applicability read is spelled, records that both readings offered "reject the higher-order forms (`` `s 27`'s `applies` ``, or `applies` taking the provision as a value)"; C's sets of provisions are values of that kind used for another read, so C reopens for these reads the question A4 closed for its own, and a label used as a value needs a spelling distinct from the label used as the read A4 ruled.
  Where the excluded set is written out, C folds to B's derived function and keeps B's exact graph; where it is computed from the inputs, check (b) needs a conservative over-approximation (every set the expression could yield) or a run-time check, and the call graph `l4 lint` builds does not see those edges.
  A cycle that escapes both is loud, not a wrong answer: two functions that call each other stop with `eval/too-many-steps` and exit 1 on this branch's build (a probe run 2026-12-16; an older installed build stopped with `eval/stack-overflow`), and the evaluator also has a loop detector (`BlackholeForced`, reported as `eval/infinite-loop`, `jl4-core/src/L4/EvaluateLazy/Exceptions.hs`).
  For a computed set the family of environments is finite (at most 2ⁿ subsets of the known provisions) and can be enumerated or checked on request, but no single function is materialised for a reader, and check (d) must cover the family rather than one function.
  Across instruments, members the compiler cannot enumerate ("any other written law", regulations made later) still need R10, §9.5's first escape; whether a named provision of an imported instrument can be read statically is §9.9's open item 5, which this section does not settle.

**After the red team, as proposed:** build B first.
Inside one compilation, B serves reads 1 and 2 on R, read 3 across the call cone, and read 6 with a search over orders; what C adds there is sets computed from the inputs, for which the red team found no passage inside one instrument, and one mechanism in place of several derived kinds.
C's value would be the environment of provisions in force, Q1's `local` made first-class for provision selectors, which Q1's ruling has not yet reached; across instruments, where most of the counted exclusions sit, both wait on R10.
The call cone and read 6's search were added after the red team, and the two scopes after the review of that rewrite, so none of them has been put to a red team; and whether Q4's condition (iii) is met by an order that is partly declared and partly searched rests on §13.8 Q2's design condition (i), which is not ruled.
A middle course offered to the red team, B with compile-time set arguments, is dropped: on the passages found each site states its own set, and an order is not a set.

**Keeping the door to C open while building B**, proposed:

1. Name each derived function by its result and, for each excluded provision, the scope it is excluded in (on R, or across the cone), so that a later C can read an exclusion across the cone as R evaluated under an environment without those provisions, and an exclusion on R as R's weave less them.
2. Keep, per result, its modifications and the constraint on their order, and per derived function each provision it switches off with that provision's scope, since one read can use both (IRC s 23(b)(2)(A)), so that a later value is built from the same data; derive every name, `proceed()` included, from them.
3. Give a derived function the trace an environment would have: the provisions switched off, and on each result the modifications applied, in order.

One constraint passes to the spelling card: whether a label inside S is quoted, so that a bare label keeps the meaning A4 gave it (the read); the red team on C's side asked to reserve that form now, and the one on B's side held that deciding it now pays part of C's cost in advance.

**Red team, 2026-12-16.**
Two agents (Sonnet 5.5) attacked the first draft of this section, one against B and one arguing C's side, and a third checked its facts; both red teams returned "weakens", and their objections are taken above.
A second review of the rewrite found six more errors, corrected in the same change: the call cone had broken the equality of reads 1 and 2 with `proceed()` (hence the two scopes), the standard-form gloss was inverted, a witness moved to R10 was still offered to B, the Income Tax Act 2007 quotations had dropped the subsections that fix part of the order, the text claimed more of Q1's ruling than it grants, and this paragraph claimed more than had been done.
Against B: B pruned only R's own modifications, which Income Tax Act (Canada) s 18.2(1) shows is wrong; the Taxation (Cross-border Trade) Act, the draft's main witness for read 3, lies across instruments; and check (b) refused IRC s 23(b)(2)(A)'s combined read.
For C: the draft missed read 6, an order found from the data; it rested two of C's costs on rules that say less than it claimed (A4 is about the spelling of the applicability read, and §2.9 asks materialisation of rewriting only); and a cycle C's checks miss fails loudly, not silently.
C's best case, as that red team put it, abridged: statutes compute which provisions are in force, and their order, from the facts; B meets each idiom with a new derived kind, while C is one mechanism, and for written-out sets it folds to B's derived functions, so B becomes C's compile-time fragment.
That red team still found B the right first build, and no passage inside one instrument where the data picks the set of known members and a guard on each member cannot do it.
The checks also corrected the count of standard-form definitions (four, not three) and the reading of the first count (9 lines about law, not 10).

---

## References

### Legal Drafting

- Adams, K. "A Notwithstanding Sideshow." Adams on Contract Drafting. [Link](https://www.adamsdrafting.com/a-notwithstanding-sideshow/)
- Weagree. "Notwithstanding in Contracts." [Link](https://weagree.com/clm/contracts/contract-wording/notwithstanding/)
- UpCounsel. "Notwithstanding Meaning in Law." [Link](https://www.upcounsel.com/notwithstanding-legal-use)
- LawProse. "Lesson #196: Notwithstanding." [Link](https://lawprose.org/lawprose-lesson-196-notwithstanding/)

### Statutory Interpretation

- Congressional Research Service. "Notwithstanding Clauses." [PDF](https://sgp.fas.org/crs/misc/notwith.pdf)
- Capitol Weekly. "The Use of Notwithstanding Clauses in California Legislation." [Link](https://capitolweekly.net/the-use-of-notwithstanding-clauses-in-california-legislation/)
- SCC Times. "Circumscribing Non Obstante Clauses." [Link](https://www.scconline.com/blog/post/2023/06/16/circumscribing-non-obstante-clauses-tracing-the-new-jurisprudence/)
- LawCrust. "Non Obstante Clause in Interpretation of Statutes." [Link](https://lawcrust.com/non-obstante-clause/)

### Defeasibility and Formal Methods

- Stanford Encyclopedia of Philosophy. "Defeasible Reasoning." [Link](https://plato.stanford.edu/entries/reasoning-defeasible/)
- Prakken, H. "The Three Faces of Defeasibility in the Law." _Ratio Juris_ (2004). [Link](https://onlinelibrary.wiley.com/doi/abs/10.1111/j.0952-1917.2004.00259.x)
- NDPR. "Allowing for Exceptions: A Theory of Defences and Defeasibility in Law." [Link](https://ndpr.nd.edu/reviews/allowing-for-exceptions-a-theory-of-defences-and-defeasibility-in-law/)
- Schauer, F. "Is Defeasibility an Essential Property of Law?" [PDF](http://www.horty.umiacs.io/courses/readings/schauer-defeasibility.pdf)

### Legal Principles

- US Legal Forms. "Lex Specialis Derogat Generali." [Link](https://legal-resources.uslegalforms.com/l/lex-specialis-derogat-generali)
- iPleaders. "Non-Obstante Clause." [Link](https://blog.ipleaders.in/all-you-need-to-know-about-non-obstante-clause/)
- LII. "Condition Precedent." [Link](https://www.law.cornell.edu/wex/condition_precedent)

### Aspect-Oriented & Computational Models

- Kiczales, G. et al. "Aspect-Oriented Programming." _ECOOP_ (1997) — advice, pointcuts, `around` / `proceed`.
- AspectJ Programming Guide — `before` / `after` / `around` advice and `proceed()` semantics.
- Gamma, Helm, Johnson, Vlissides. _Design Patterns_ (1994) — the Decorator pattern (object-level wrapping).

### Legal Logic Programming (PROLEG / negation as failure)

- Satoh, K. et al. "PROLEG: An Implementation of the Presupposed Ultimate Fact Theory of Japanese Civil Code by PROLOG Technology." _JURISIN_ (2010). [PDF](https://research.nii.ac.jp/~ksatoh/juris-informatics-papers/jurisin2010-ksatoh.pdf)
- "PROLEG: Practical Legal Reasoning System." _Springer_ (2023). [Link](https://link.springer.com/chapter/10.1007/978-3-031-35254-6_23)
- "Can Legislation Be Made Machine-Readable in PROLEG?" _arXiv_ (2026). [Link](https://arxiv.org/html/2601.01477)

### Applicability of Norms (§9)

- von Wright, G.H. _Norm and Action: A Logical Enquiry_. Routledge & Kegan Paul (1963) — the _condition of application_ as a component of a norm distinct from its content.
- Hage, J. "A Theory of Legal Reasoning and a Logic to Match." _Artificial Intelligence and Law_ 4 (1996) 199–273 — Reason-Based Logic's distinction between a rule being _applicable_ and the rule _applying_.
- Hage, J. _Reasoning with Rules: An Essay on Legal Reasoning and Its Underlying Logic_. Kluwer (1997).
- Verheij, B. _Rules, Reasons, Arguments: Formal Studies of Argumentation and Defeat_. PhD thesis, Universiteit Maastricht (1996).
- Prakken, H. & Sartor, G. "A Dialectical Model of Assessing Conflicting Arguments in Legal Reasoning." _Artificial Intelligence and Law_ 4 (1996) 331–368 — applicability and priority as objects of argument.
- Sergot, M.J., Sadri, F., Kowalski, R.A., Kriwaczek, F., Hammond, P. & Cory, H.T. "The British Nationality Act as a Logic Program." _Communications of the ACM_ 29(5) (1986) 370–386 — mechanised statutory cross-reference; negation as failure over provisions.
- Hernández Marín, R. & Sartor, G. "Time and Norms: A Formalisation in the Event-Calculus." _Proceedings of ICAIL 1999_, 90–100 — separating a norm's existence, force, and applicability in time.
- Palmirani, M. & Vitali, F. "Akoma-Ntoso for Legal Documents." In _Legislative XML for the Semantic Web_, Springer (2011) — force / efficacy / application as distinct metadata intervals.
- Governatori, G., Palmirani, M., Riveret, R., Rotolo, A. & Sartor, G. "Norm Modifications in Defeasible Logic." _JURIX 2005_ — formal semantics for provisions that modify other provisions.
- Governatori, G. & Rotolo, A. "Changing Legal Systems: Legal Abrogation and Annulment in Defeasible Logic." _Logic Journal of the IGPL_ 18(1) (2010) 157–194.
- Bench-Capon, T. & Coenen, F. "Isomorphism and Legal Knowledge Based Systems." _Artificial Intelligence and Law_ 1(1) (1992) 65–86 — one source provision, one representation unit.
- Anderson, A.R. "A Reduction of Deontic Logic to Alethic Modal Logic." _Mind_ 67 (1958) 100–103 — obligation as violation-freedom: the `satisfied` / complies projection.
- Meyer, J.-J.Ch. "A Different Approach to Deontic Logic: Deontic Logic Viewed as a Variant of Dynamic Logic." _Notre Dame Journal of Formal Logic_ 29(1) (1988) — the dynamic-logic form of the Andersonian reduction.

### Statutes and Drafting Guidance Cited in §9

- Contracts (Rights of Third Parties) Act 2001 (Singapore). [SSO](https://sso.agc.gov.sg/Act/CRTPA2001) — s 2 (operative rule), s 4(1) (applicability gate), s 5 (savings), s 7 (write-side "Exceptions" section). Verified against the current revised edition via the lawplain corpus, 2026-08-16.
- Companies Act 2006 (UK), s 724 (Treasury shares). [legislation.gov.uk](https://www.legislation.gov.uk/ukpga/2006/46/section/724) — the two-step idiom verbatim in (1)/(3); (5)(a) reads the applicability predicate retrospectively. Quotes verified against the current revision via legislation.gov.uk, 2026-08-19.
- Human Rights Act 1998 (UK), s 10. [legislation.gov.uk](https://www.legislation.gov.uk/ukpga/1998/42/section/10) — "This section applies if …" self-declaration whose trigger (1)(a) cites a declaration made under s 4; s 10(4) is the "also applies" extension. Quotes verified against the current revision via legislation.gov.uk, 2026-08-19.
- Office of the Parliamentary Counsel (UK). _Drafting Guidance_ (March 2024). [PDF](https://assets.publishing.service.gov.uk/media/660407d091a320001a82b06b/2024.03.19.Drafting-guidance.pdf) — clause structure: conditions versus the main proposition.

### Philology (§9.8)

- Etymonline: [apply](https://www.etymonline.com/word/apply), [imply](https://www.etymonline.com/word/imply), [comply](https://www.etymonline.com/word/comply); OED "comply, v.²" — _apply_ / _imply_ < Latin _plicare_ (fold); _comply_ < Latin _complēre_ (fill up), the _-ply_ spelling by attraction to "ply".

### Discretionary Power and Control (§11)

- Hohfeld, W.N. "Some Fundamental Legal Conceptions as Applied in Judicial Reasoning." _Yale Law Journal_ 23 (1913) 16–59 — the power/liability and immunity/disability axes.
- Jones, A.J.I. & Sergot, M. "A Formal Characterisation of Institutionalised Power." _Journal of the IGPL_ 4(3) (1996) 427–443 — the counts-as conditional.
- Gelati, J., Governatori, G., Rotolo, A. & Sartor, G. "Normative Autonomy and Normative Co-ordination: Declarative Power, Representation, and Mandate." _Artificial Intelligence and Law_ 12 (2004) 53–81.
- Griffin, T. "A Formulae-as-Types Notion of Control." _POPL_ (1990) — `call/cc` inhabits Peirce's law; classical axioms as control operators.
- Plotkin, G. & Pretnar, M. "Handlers of Algebraic Effects." _ESOP_ (2009) — the handler-stack reading of §11.5.
- Merigoux, D., Chataing, N. & Protzenko, J. "Catala: A Programming Language for the Law." _PACMPL_ 5(ICFP) art. 77 (2021) 1–29 — the typed default calculus; **compilation** correctness proven in F\* (§11.6.2 correction 4).
- van Binsbergen, L.T., Liu, L.-C., van Doesburg, R. & van Engers, T. "eFLINT: a Domain-Specific Language for Executable Norm Specifications." _GPCE_ (2020).
- _Braganza v BP Shipping Ltd_ [2015] UKSC 17 — rationality review imported into _contractual_ discretion; the private/public unification of §11.7.2.
- _Associated Provincial Picture Houses Ltd v Wednesbury Corp_ [1948] 1 KB 223.
- Grossman, S. & Hart, O. (1986); Hart, O. & Moore, J. (1990) — residual control rights; full citations and the incomplete-contracts bridge in `doc/concepts/legal-modeling/residual.md`.

#### The access-control mirror and the verification pass (§11.6.1–10.6.2, verified 2026-08-28)

- Griffiths, P.P. & Wade, B.W. "An Authorization Mechanism for a Relational Database System." _ACM TODS_ 1(3) (1976) 242–255 — the grant graph with timestamped edges.
- Fagin, R. "On an Authorization Mechanism." _ACM TODS_ 3(3) (1978) 310–319 — corrects the above; the original could refuse a privilege the holder should have kept.
- Abadi, M., Burrows, M., Lampson, B. & Plotkin, G. "A Calculus for Access Control in Distributed Systems." _ACM TOPLAS_ 15(4) (1993) 706–734 — `says` and `speaks for`; **classical**.
- Garg, D. & Pfenning, F. "Non-Interference in Constructive Authorization Logic." _CSFW_ 19 (2006) 283–296 — the constructive turn, claimed as the first; `says` as lax modality / strong monad.
- Abadi, M. "Access Control in a Core Calculus of Dependency." _ICFP_ (2006) — DCC's lattice-indexed strong monads.
- Garg, D. & Abadi, M. "A Modal Deconstruction of Access Control Logics." _FoSSaCS_ (2008) — `says` translated soundly and completely into S4.
- Abadi, M. "Variations in Access Control Logic." _DEON_ 2008, LNCS 5076, 96–109 — the access-control line presented **at the deontic venue**.
- Appel, A.W. & Felten, E.W. "Proof-Carrying **Authentication**." _ACM CCS_ 6 (1999) 52–62 — note the title (§11.6.2 correction 1).
- Jia, L., Vaughan, J.A., Mazurak, K., Zhao, J., Zarko, L., Schorr, J. & Zdancewic, S. "AURA: A Programming Language for Authorization and Audit." _ICFP_ (2008) — dependently typed, proof-carrying, audit-logging; §11's closest prior art.
- Li, N., Grosof, B.N. & Feigenbaum, J. "Delegation Logic: A Logic-based Approach to Distributed Authorization." _ACM TISSEC_ 6(1) (2003) 128–171 — delegation depth as a numeric parameter; k-out-of-n thresholds.
- Fairtlough, M. & Mendler, M. "Propositional Lax Logic." (cited by Garg & Pfenning for the lax reading of `says`.)
- Moggi, E. "Notions of Computation and Monads." (cited by Garg & Pfenning for `K says A` as a strong monad.)
- OASIS. _eXtensible Access Control Markup Language (XACML) Version 3.0_ — twelve combining algorithms; `deny-unless-permit` / `permit-unless-deny` are §9.5's world defaults, `only-one-applicable` is a §9.6-style check.
- Haeusler, E.H., de Paiva, V. & Rademaker, A. "Intuitionistic Description Logic for Legal Reasoning." (2011); and Haeusler, E.H. & Rademaker, A. "On How Kelsenian Jurisprudence and Intuitionistic Logic help to avoid Contrary-to-Duty paradoxes in Legal Ontologies." arXiv:1803.07543 (2018) — **iALC**; intuitionistic + legal, occupied.
- "Towards an Intuitionistic Deontic Logic Tolerating Conflicting Obligations." _WoLLIC_ 2022, LNCS 13468, ch. 18 — **MIND**; intuitionistic + deontic, occupied. _Authors unverified — Springer auth-wall; see §11.6.2 dead ends._
- Benzmüller, C., Parent, X. & van der Torre, L. "Designing normative theories for ethical and legal reasoning: LogiKEy framework, methodology, and tool support." _Artificial Intelligence_ 287 (2020) 103348 — classical HOL in Isabelle/HOL.

### Related L4 Documentation

- `doc/default-logic.md` - L4's treatment of default reasoning
- `doc/regulative.md` - Regulative rule semantics
- `jl4/experiments/Singapore-Data-Protection-Act.l4` - Example using "subject to" informally
- `specs/todo/TEMPORAL_EVAL_SPEC.md` - the `EVAL … UNDER RULES EFFECTIVE AT` axis (§9.2 conjunct 1)
- `specs/todo/HOMOICONICITY-SPEC.md` - R10 owns the citation forms that escape §9.5's closed world

### Corpus Surveyed (§10)

Measured 2026-08-28. Counts in §10 are reproducible at these commits with the `grep` in §10.1.

- `legalese/canon` @ `2589fdd` (`mengwong/drafts`) — `subjects/sg/{succession,pdpa-2012,penal-code-1871,child-support}`. Chief witnesses: `cleanroom-2026-08/family-cases.l4` (the six-member verdict, §10.4; the four-Act evidence comparison, §10.5), `cleanroom-2026-08/guardianship-of-infants-act.l4` ("carried, not dropped", §10.3; s 5A(1)'s two-step), `cleanroom-2026-08/wills-act.l4` (hand-rolled projections, §10.3).
- `legalese/l4-ide` @ `81f0f752` (`origin/unstable`) — `jl4/examples/legal/**`, `paper/case-studies/**`. Chief witnesses: `charities-jersey-2014/part-3-charity-test.l4` (Art 5(3) runtime disapplication, §10.6), `part-5-governors.l4` (Art 18(3) open quantification and non-static priority, §10.6), `gco-jersey-covid/MHO-as-at-20210115.l4` ("as applied by Article 14", §10.6), `regcf/regcf-wizard.l4` (selector reads, §10.7), `sg-succession/sg-isa.l4` (hand-woven `SUBJECT TO`, §10.3) — **since the canon migration that file
  is `jl4/examples/canon/sg/succession/sg-isa.l4`; the `@ 81f0f752` coordinates above are the state
  when this was measured and are left as the dated record they are**.

---

## Appendix A: Example Corpus (To Be Expanded)

### A.1 Priority Declaration Examples

```
-- From securities regulations
"NOTWITHSTANDING Rule 144, restricted securities may be sold
 pursuant to an effective registration statement."

-- From employment law
"Annual leave entitlement is SUBJECT TO the maximum accrual
 limits in Company Policy 4.2."
```

### A.2 Exception Examples

```
-- From tax code
"All income is taxable, SUBJECT TO the exemptions in Schedule A."

-- From data protection
"Personal data shall not be processed, NOTWITHSTANDING WHICH,
 processing is permitted for the purposes listed in Article 6."
```

### A.3 Condition Precedent Examples

```
-- From contract law
"The purchase shall complete SUBJECT TO satisfactory survey."

-- From regulatory approval
"The merger is SUBJECT TO approval by the Competition Authority."
```

### A.4 Canadian Charter Section 33

The canonical constitutional example:

```
"Parliament or the legislature of a province may expressly declare
 in an Act of Parliament or of the legislature, as the case may be,
 that the Act or a provision thereof shall operate NOTWITHSTANDING
 a provision included in section 2 or sections 7 to 15 of this Charter."
```

This allows legislatures to override certain Charter rights for renewable 5-year periods.
