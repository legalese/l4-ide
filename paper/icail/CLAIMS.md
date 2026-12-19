# Claims audit for `l4-icail.tex`

This file is the audit trail for the revision of 8 December 2026.
It lists each new or changed factual claim about L4, its tooling, its results or its history, the check that was run where the claim was written, and the outcome.
Paths are relative to the repository root unless they start with `listings/`, which is relative to this directory.
`l4` below is the installed development build described under "The build that was used".
Outcomes are one of: `verified`; `planned, labelled so`; `could not verify, removed`; `could not verify, kept with a marker`.
Rows of 9 December 2026 also use these: `CHECKED` (a claim re-read against its primary source, with the page or line); `done` (a change made, not a claim about L4); `assumed, not ruled` (a choice the author made that Meng did not rule on, and that can be reverted alone); and `resolved by GM's ruling` (an open question closed by a ruling, with the ruling's reason).

## The build that was used

- The tree is `unstable` at `4cb60caa2e` (2026-12-07T03:09:49Z), the commit this branch was taken from.
- The `l4` binary is a cabal install dated 2026-12-07 05:13 +0800; `l4 --version` prints `dev`, so the binary does not name its commit.
- `git log --first-parent -- jl4-core jl4 jl4-lsp jl4-service jl4-query-plan` gives `a3ef4ff584` (2026-12-06T19:52:50Z) as the last change to a compiler path, which is before the binary's date; the only later commit, `4cb60caa2e`, merges a blog post.
- So the binary is at least as new as every compiler source the paper describes, but it was not rebuilt from the worktree for this audit.
- Solvers: `z3` 4.16.0 is installed; `cvc5` is not, so nothing here exercised the second solver.
- No model checker (TLC, NuSMV, mCRL2) was run; what the paper says about them is quoted from the repository's own record.
- One exception, added on 11 December 2026: record update (`BUT WITH`) merged after that commit, and its claims were checked with another build. See "Record update, 11 December 2026".

## How to re-run the checks

- `paper/icail/listings/check.sh [path-to-l4]` runs every listing and probe through `l4 run`, compares exit code, assertion count, error count and the `Result:` blocks with `listings/expected/*.txt`, and checks that every `\lstinputlisting[lastline=N]` in the paper stops two lines above the file's `SCAFFOLD` marker.
- Result on 2026-12-08: 19 files, all `ok`, exit 0. After the move of Appendix A.5 to A.9 on 2026-12-09 the hub has 18 files (`proof-action.l4` went with the move), all `ok`, exit 0; the facet's own `check.sh` is described under "Rulings of 2026-12-09".
- Result on 2026-12-11, with the build of "Record update": 22 files, all `ok`, exit 0. The four new ones are the `record-update*.l4` files; the other 18 give the same results as before.
- The listings in the paper are printed with `\lstinputlisting` from those files, so the printed text is the checked text.
- The appendix prints line ranges of `jl4-proleg/examples/lease.pl` and `jl4-proleg/examples/minor-duress.pl` directly; if those files change, the ranges must be re-read. The ranges of `jl4-proleg/src/L4/Proleg/Burden.hs` and `jl4-proleg/l4/burden.l4` are printed by the facet `paper/burden-of-proof/burden-of-proof.tex` since 2026-12-09.

## Listings and probes

Each line is: file, what it is, command, result.

- `listings/risk.l4`: types and `assess risk` (Section 4); `l4 run`; 3 of 3 assertions satisfied.
- `listings/bna.l4`: Figure "British Nationality Act"; `l4 run`; 4 of 4 assertions satisfied, including two that fail under the other bracketing of `AND`/`OR`.
- `listings/asyndeton.l4`: Figure "Asyndeton"; `l4 run`; 6 of 6 satisfied, including that the inert string changes no answer.
- `listings/ditto.l4`: Figure "Ditto"; `l4 run`; 3 of 3 satisfied. The June figure (a `Deal WITH` record with carets) did not parse (`parse/unexpected-WITH`) and was replaced.
- `listings/mixfix.l4`: Figure "Mixfix"; `l4 run`; 2 of 2 satisfied.
- `listings/nonanswers.l4`: Figure "One rule, three kinds of outcome"; `l4 run`; results `500` with the note that `is a pensioner` took its default, `The model refuses to answer`, and `I could not continue evaluating, because I needed to know the value of income`; exit 1 because of the third.
- `listings/unknowns.l4`: Table "Evaluation with unknown inputs"; `l4 run`; 7 of 7 assertions satisfied and 8 evaluations undetermined, each naming the inputs in the table.
- `listings/sale.l4`: Figure "A two-party sale"; `l4 run`; `FULFILLED`, then the residual `PARTY Buyer MUST payment 100 WITHIN 7 ...`, then a breach by the buyer.
- `listings/lease.l4`: Figure "A lease clause"; `l4 run`; `FULFILLED`, `FULFILLED`, `FULFILLED`, breach by the tenant, and a residual, in the order of the file's five traces.
- `listings/modal.l4`: Table "Continuations by modality"; `l4 run`; results in `listings/expected/modal.txt` match every cell, the `DO` row, the act at the deadline instant, and the residual.
- `listings/every.l4`, `listings/every-noroll.l4`: Section "Quantified obligations"; `l4 run`; `FULFILLED` and `BREACH` with a list; without a list `l4 check` prints `Check succeeded.` and `l4 run` stops with `EVERY has nothing to draw its cast from`.
- `listings/time.l4`: Section "Time over rules"; `l4 run`; 2 of 2 satisfied (`EVAL UNDER RULES EFFECTIVE AT` gives 7 before 2024 and 9 after).
- `listings/verify.l4`: Figure "Two defective rules"; `l4 verify` prints `[unsat] at body` for `is eligible` and `no propositional findings` for `is in the band`, exit 1; `l4 coverage --decision 'is in the band'` prints `T T proved impossible` and three witnessed buckets. The transcript in the figure is abridged from that output.
- `listings/prove.l4`: Figure "An assertion over every value"; `l4 prove` prints `refuted ... counterexample: price = -1 ... the evaluator agrees` and `proved ... (the evaluator agreed at 15 sample points)`, exit 2, solver `Z3 version 4.16.0`.
- `listings/sale-ledger.l4`: Figure "The sale with two record cells"; `l4 explore --always 'nothing is paid before delivery' --reachable 'the buyer has paid' --eventually 'the buyer has paid'` prints `5 states, 7 transitions`, `holds in every one of the 5 states explored`, `holds: reached after 2 events (state s3)`, `unknown (liveness: run the emitted model)`, exit 5. The property as first written (`NOT (elem TRUE paid) OR elem TRUE delivered` on one line) was refused with `check/not-reaches-connective`.
- `l4 explore listings/sale-ledger.l4 ... --emit DIR` wrote `.aut`, `.tla`, `.cfg`, one `.cfg` per property, `.smv`, `.dot` and `.pnml`.
- `l4 state-graph --dominators listings/sale.l4` prints delivery and payment under "Every path to FULFILLED passes through" and "nothing in particular" for BREACH.
- `listings/proleg-modeb.l4`: Figure "Mode-B L4"; `l4 run`; 4 of 4 satisfied.
- `listings/minor-duress.l4`: Figure "First-order PROLEG", L4 part; `l4 run`; 3 of 3 satisfied. The June figure contained `...` and undefined names and did not check; it was rewritten by hand.
- `listings/proof-action.l4`: Appendix A.9; `l4 run`; `FULFILLED` twice, with `Ledger (Plaintiff): RECORD ...` after the first trace only. Moved on 2026-12-09 to `paper/burden-of-proof/listings/proof-action.l4`, with its expected result.
- `jl4-proleg/l4/burden.l4`: Figures "burden.l4" and "lease judgement"; `l4 run`; 4 of 4 assertions satisfied, 0 errors. These figures are in `paper/burden-of-proof/burden-of-proof.tex` since 2026-12-09, and the facet's `listings/check.sh` runs the file.
- `listings/record-update.l4`: Section 4, "Copies"; imports `risk.l4`; `l4 run`; `LowRisk` for the record, `MediumRisk` for the copy, 7 of 7 assertions satisfied.
- `listings/record-update-types.l4`: probe, not printed; `l4 run`; 6 of 6 assertions satisfied.
- `listings/record-update-refused.l4`: probe, not printed; `l4 run`; exit 1 with 8 errors from seven refused uses.
- `listings/record-update-refused-parse.l4`: probe, not printed; `l4 run`; exit 1 with the one parse error.

## Claims in the June text that were wrong or overtaken, and what replaced them

- "Constitutive rules as total functions" (subtitle, abstract, Section 4, conclusion). Check: `doc/concepts/type-system/exhaustiveness.md:168` ("reports incomplete matches as **warnings**"); `jl4-core/src/L4/EvaluateLazy/Exceptions.hs:457` (`maximumClosureApplications = 10_000_000`); a non-exhaustive `CONSIDER` checks with a warning and fails at run time only when the missing case is reached. Outcome: removed; the paper now says the core is not total and that totality is a certificate for particular rules (`jl4-core/src/L4/Safety.hs`).
- "A Hindley-Milner-style type checker". Check: `doc/concepts/type-system/type-theory.md:13-14` says "Hindley-Milner-style" and "Bidirectional type checking"; polymorphism is declared with `IS A TYPE` (`type-theory.md:147`). Outcome: the paper says bidirectional with unification and declared type parameters; "no implicit generalisation" rests on a helper's probe, not re-run here, and is kept with that marker.
- "The type checker is a sound ... oracle". Check: `specs/as-built/tc-soundness.md` records fixed defects and states no theorem; a search of the tree for "progress and preservation", "subject reduction" and "type soundness" finds no proof for L4. Outcome: "sound" removed; the paper says no soundness theorem exists.
- "Every result carries a trace". Check: `jl4-service/README.md:442` (`?trace=full`). Outcome: changed to "can be returned with its trace".
- "Each answer carrying a citation to the deciding rule". Check: `grep -rn -i citation jl4-service/src` finds only the word "elicitation". Outcome: removed; the paper says a response carries the defaults and, on request, the trace, not citations.
- Table of CSL and CSP analogues, including `ROR` as CSP external choice and `WITHIN` as a Timed CSP clock guard. Check: Hvitved's thesis, Fig. 2.2 (grammar), Defs. 2.2.1, 2.2.6, 2.2.10, Ex. 2.3.10, read from the PDF at `https://di.ku.dk/english/research/phd/phd-theses/2011/hvitved12phd.pdf`; `jl4/README.md:1-30`. Outcome: the table was rebuilt against the thesis; the header TODO "re-verify Hvitved/CSL operator correspondence" is done and removed.
- "We borrow from CSL its catalogue of obligations, permissions, and prohibitions". Check: thesis Ex. 2.3.10 ("Prohibitions are not built-in to CSL"); the grammar has one obligation clause. Outcome: corrected; permission, prohibition and explicit breach are stated as L4 departures. Reworded again on 2026-12-09 and CHECKED against the thesis pages (see "CSL: the deontic clauses").
- "Timed CSP and timed automata underlie the regulative layer". Check: a trace with `AT 2.5` and `AT 3.0001` against `WITHIN 3` runs (fulfilled, then breached), so instants are rationals; `specs/todo/BOUNDED-DEONTICS-SPEC.md:5` rules "contract time is discrete" for the explorer's sampling. Outcome: corrected to "a number or a date that advances only at events; no clock variables". Pass 1 wrote "discrete time", which the probe refutes; pass 2 removed it.
- "A deontic-temporal double bind was discovered automatically in live regulation" by the toolchain. Check: `blog/posts/01-race-condition-in-a-law.md` says the model was built by hand in UPPAAL in 2022. Outcome: corrected; the paper says the finding was made by hand with a general-purpose model checker, not with L4. The sentence cites the workshop paper again since 2026-12-09 (see "Rulings of 2026-12-09").
- "The transition relation can be handed to NuSMV, SPIN, TLA+, UPPAAL". Check: `l4 explore --help` and the emitted files (above); no SPIN or UPPAAL emitter in `jl4-core/src/L4/Lts/Explore/Emit/`. Outcome: corrected to TLA+, NuSMV, mCRL2 (Aldebaran), PNML and DOT; SPIN and UPPAAL are stated as not built.
- "Model checking follows from the relational reading". Check: `jl4-core/src/L4/Lts/Explore.hs` builds the graph by replaying the evaluator; `specs/proposals/LOGIC-PROGRAMMING-BACKENDS-SPEC.md:302` ("The regulative layer's relational image is the event calculus ... it is not v1"). Outcome: corrected.
- "A query planner reorders relational goals". Check: `doc/reference/query-planning/README.md:1-3`. Outcome: corrected to what it is, an ordering of interview questions over a binary decision diagram.
- "A static analyzer classifies financial contracts against the ACTUS and FIBO standards". Check: `ls jl4-actus-analyzer` fails; `jl4-core/libraries/actus*.l4` exist. Outcome: removed; the paper says a library encodes part of ACTUS and that nothing for FIBO is in the repository.
- "The web editor at jl4.legalese.com". Check: `README.md:30` names `https://play.legalese.com/`. Outcome: corrected.
- "Once a rule set ... has been proven consistent". Check: `l4 verify --help` ("Silence is not a consistency proof"). Outcome: removed.
- "The LSP and the type checker reject non-exhaustive formalisations outright". Outcome: corrected to "reports missing cases".
- Appendix: "validated by `jl4-cli`"; "the Mode-B emitter is in progress"; "the monad lives in the evaluator"; "L4's multi-axis `TemporalContext` already supplies exactly these stamps". Check: `jl4-proleg/jl4-proleg.cabal:45-49` exposes `Syntax`, `Print`, `Parser`, `Burden` and no translator; the command is `l4`. Outcome: corrected; the appendix says there is no translator and that the L4 was written by hand.
- Appendix: PROLEG has "some 2,500 rules, validated against decades of bar examinations". Outcome: could not verify, removed.
- Appendix: the answer-set column of the correspondence table. Check: no clingo or ASP emitter under `jl4-core/src` or `jl4/app`. Outcome: planned, labelled so. The table is in the facet `paper/burden-of-proof/` since 2026-12-09.
- The 2019 benefits experiment "surfaced miscalculations that the sparse hand-written suite had missed". Check: `blog/posts/01-race-condition-in-a-law.md` (thirteen test cases; the maintainers' fix predates ours by days). Outcome: reworded to say so.

## New claims

### Version and branches

- The stable branch lacks the record, quantified obligations, `lts`, `explore`, `lint` and the exporters, and has `verify`, `prove`, `coverage`. Check: `git cat-file -e origin/main:<path>` for `jl4/app/L4/Cli/{Explore,Lts,Lint,Verify,Prove,Coverage}.hs`, `jl4-core/src/L4/{Relational/IR.hs,Blawx,Catala,Dmn,OpenFisca}`; `origin/main` at `692bb438fb` (2026-12-07). Outcome: verified for those paths; "the record" and "quantified obligations" on `main` rest on a helper's lexer comparison (`TKRecord`, `TKEvery` absent on `main`) and were not re-run.

### Core

- Arithmetic on numbers is exact rational arithmetic, except roots, logarithms, trigonometric functions and fractional powers. Check: `jl4-core/src/L4/Evaluate/ValueLazy.hs:53` (`ValNumber Rational`); `#EVAL (SQRT 2) TIMES (SQRT 2) EQUALS 2` gives `FALSE`. Outcome: verified; pass 1 said "exact rationals" without the exception.
- Default budget of ten million steps; limits on time and memory. Check: `Exceptions.hs:457`; `l4 --help` (`--max-steps`, `--eval-timeout`, `--max-eval-memory-mb`). Outcome: verified.
- Two definitions may share a name at different types. Check: `jl4/examples/ok/tdnr.l4` exists; a helper's probe. Outcome: verified by the corpus file, not re-run.
- A line with `NOT` followed by a connective is refused with both bracketings printed. Check: the `check/not-reaches-connective` error met while writing `listings/sale-ledger.l4`. Outcome: verified.

### Non-answers and defaults

- Over unknowns the connectives are Kleene's strong ones with residual terms; over refusals and errors they are sequential. Check: `listings/unknowns.l4` (`x AND FALSE` and `FALSE AND x` are both `FALSE`; `FALSE AND r` is `FALSE` and `r AND FALSE` refuses). Outcome: verified. The specification's own phrase is "left-sequential strong Kleene with residual values" (`specs/todo/UNKNOWNS-BACKEND-CONTRACT.md:147`), which pass 1 copied and the probe shows to be imprecise for unknowns.
- Three steps built, four parked. Check: `specs/todo/UNKNOWN-EVALUATION-SPEC.md:3-5`. Outcome: verified.
- A refusal cannot be caught; `FALSE AND r` is `FALSE`, `r AND FALSE` refuses. Check: `specs/as-built/refuse.md`; `listings/unknowns.l4`. Outcome: verified.
- A JSON `null` on a `MAYBE` input is read as "there is none". Check: `UNKNOWNS-BACKEND-CONTRACT.md:254`. Outcome: verified as documented; the service was not run.
- `UNLESS` is `AND NOT` and classical. Check: `jl4-core/src/L4/Parser.hs:2753`; `doc/concepts/legal-modeling/default-reasoning.md:120`. Outcome: verified.
- `TYPICALLY` status. Check: `specs/todo/TYPICALLY-DEFAULTS-SPEC.md:3-7`; `listings/nonanswers.l4`. Outcome: verified.
- `SUBJECT TO` and `NOTWITHSTANDING` are not keywords. Check: `grep -c -i 'subject\|notwithstanding' jl4-core/src/L4/Lexer.hs` gives 0; `specs/todo/SUBJECT-TO-NOTWITHSTANDING-SPEC.md:1`. Outcome: planned, labelled so.
- Presumption and assertion is a proposal. Check: `specs/todo/presumption-assertion/CONTRACT.md:3` ("nothing in this document is built"). Outcome: planned, labelled so.

### Regulative layer

- The step rules, the strict deadline comparison and the defaults. Check: `jl4-core/src/L4/EvaluateLazy/Machine.hs:4142-4156, 4313-4327, 3250`; `listings/modal.l4`. Outcome: verified.
- A numeric trace is sorted by time before it is processed. Check: `Machine.hs:9145`. Outcome: verified by the source line; the paper does not state it.
- `ROR` runs its left operand over the whole trace, then the right. Check: `jl4-core/src/L4/EvaluateLazy/SiblingReads.hs:16`. Outcome: verified by the source comment; not probed.
- No obligee. Check: `doc/concepts/legal-modeling/regulative-layer-whole.md:306`. Outcome: verified.
- The record: `RECORD`, `COMMIT`, `RECALL`. Check: `listings/sale-ledger.l4` (official record), `listings/proof-action.l4` (party ledger). Outcome: verified.
- A sibling read that stepping cannot order is refused. Check: `SiblingReads.hs:20-32`. Outcome: verified by the source comment; not probed.
- The temporal context and the rule-effective date. Check: `jl4-core/src/L4/TypeCheck/Environment.hs:80, 144`; `listings/time.l4`. Outcome: verified. "Three axes are in use" rested on a helper's reading of `Machine.hs`; the valid-time and system-time axes were re-run on 2026-12-09 (see fix F12), the rule-effective axis by `listings/time.l4`.
- Versioned provisions are designed, not built. Check: `doc/tutorials/multi-temporal-modeling/multi-temporal-rule-modeling.md:313`. Outcome: planned, labelled so.
- No construct for powers. Check: a helper's `grep -rli hohfeld` over the code directories found only `jl4-proleg/docs/burden-of-proof.md`. Outcome: planned, labelled so.

### Relational reading

- The relational representation and its one emitter. Check: `jl4-core/src/L4/Relational/IR.hs:1-6`; `l4 export --help`. Outcome: verified.
- The exporter negates inputs classically. Check: `jl4/examples/blawx/expected/alcohol.pl` ("epistemics (R5): an input that is neither asserted, denied, nor abducible yields NO MODEL (loud), never a silent false"). Outcome: verified.
- An export of a contract rule is refused. Check: a helper's probe of `l4 export blawx --scasp` on a `DEONTIC` rule. Outcome: kept; not re-run here.

### Verification

- What `verify`, `coverage`, `prove`, `explore`, `lts`, `state-graph` and `lint` do and say of themselves. Check: each command's `--help`; `doc/reference/regulative/explore.md:18, 210, 658, 709, 737, 739`; `doc/concepts/reviewing/proving-assertions.md:103, 258`; the listings above. Outcome: verified.
- On one corpus `verify` found nothing and 66 of 109 decisions were outside the analysis. Check: `doc/concepts/reviewing/reviewing-encoded-law.md:123` (measured 2026-09-29). Outcome: verified as documented.
- The harness of 26 October 2026: 287 checks, mCRL2, TLC, NuSMV, not in CI. Check: `jl4/examples/explore/harness/README.md:48, 144`. Outcome: verified as documented; not re-run.
- z3 is required in CI; cvc5 is not installed there. Check: `.github/workflows/pr-checks.yml:1294`; `jl4/tests-cli/CliTest/Prove.hs:237-251` (per a helper). Outcome: verified for z3; the cvc5 lines were not re-read.
- No emitters for SPIN, UPPAAL, Alloy or Maude, and no proof-assistant export, in the repository. Check: a helper's greps over `jl4*`, `etc`, `.github`. Outcome: verified by those greps; not re-run.

### Implementation and exports

- A contract rule cannot be published as a service function; a contract runs as an instance. Check: `jl4-service/README.md:471, 225-226`. Outcome: verified.
- The compiled backend does not cover contracts or rules that may refuse. Check: `jl4-mlir/README.md:157`; `specs/as-built/refuse.md:74`. Outcome: verified.
- Eight export formats, one import. Check: `l4 export --help`, `l4 import --help`. Outcome: verified.
- "Would rather refuse than lie"; fidelity reports. Check: `doc/exports/README.md:54, 76`. Outcome: verified.
- 441 of 764 DMN files and all 49 BPMN files carried a blocking note on 2026-11-26. Check: `doc/exports/README.md:74`. Outcome: verified as documented.
- 15 Catala examples, 529 tests, Catala 1.3.0, 2026-12-02. Check: `jl4/examples/catala/README.md:12`. Outcome: verified as documented.
- DMN on one engine answers from the catch-all row when an input is missing. Check: `doc/exports/dmn-bpmn.md:444`. Outcome: verified as documented.
- CI jobs for DMN engines, BPMN and Catala. Check: `.github/workflows/pr-checks.yml:320, 722, 1441`. Outcome: verified.
- OpenFisca round trip is opt-in. Check: `jl4/tests-cli/CliTest/OpenFisca.hs:214`. Outcome: verified.
- The service's clock counts seconds and the unit of contract time is undecided. Check: `jl4-service/README.md:243`. Outcome: verified.

### Ingestion and applications

- The replication of Kant et al.: 350 of 350 mechanical items; 0.967 and 0.945. Check: `paper/kant-replication/README.md:133-153, 171-175, 340-344`. Outcome: verified as documented. The same file's parenthesis "49 of the 50 trials' misses" does not reconcile with its table and is not used. The third result of pass 1 (5 of 20 to 14 of 20, the audit of the benchmark) was cut on 2026-12-09 (see "Rulings of 2026-12-09").
- One agent against a pipeline; the encoding with the most assertions departed from the source. Check: `skills/encoding-a-subject/SKILL.md:19-21, 129`. Outcome: verified as documented; the dollar figures in that file have no source in the tree and are not used.
- Some 230 templates of which twelve were dead. Check: `skills/writing-l4-rules/references/gotchas.md:508`. Outcome: verified as documented.
- The public corpus on 5 December 2026: 1,378 encodings, 10,888 `.l4` files, sixteen jurisdictions, 1,376 `draft` and 2 `experimental`, no signed review. Check: a shallow clone of `legalese/commons` at `c04ba022`; `find subjects -name encoding.json | wc -l`; `find subjects -name '*.l4' | wc -l`; `grep -h -o '"status"[^,]*'` over the `encoding.json` files; `find subjects -name HG1.payload.sig | wc -l` gives 0. Outcome: verified. "Sixteen" counts `au br ca ch de eu ie il je jp kr nz sg uk us vn`.
- At least 86 corpus encodings are named for the model that drafted them. Check: in the same clone, the names of the `encodings/<row>` directories that hold an `encoding.json`: 83 are `legalese-sonnet-5.5` and 3 are `legalese-opus-5.5`. Outcome: verified; other rows may also be model-drafted, and the paper says "at least".
- The Housing Act questionnaire. Check: `ts-apps/housing-wizard/README.md:1-8`. Outcome: verified as documented.
- The Jersey Charities case study: 43 Articles, twelve files, 754 assertions, about twenty questions, two that might merit amendment. Check: `paper/case-studies/charities-jersey-2014/README.md:9-22, 816-822`. Outcome: verified as documented; the assertions were not re-run.
- Three of four draft test scenarios fail against the Israeli fee regulations as made. Check: `subjects/il/hvac-work-licensing-2025/README.md` in `legalese/commons`. Outcome: verified as documented; the Hebrew article the README cites was not read.
- The deadline comparison: 71 assertions; `verify` finds nothing. Check: `l4 run jl4/examples/ok/closing-the-loop/fristberechnung.l4` (71 `eval/assertion-passed`, re-run 2026-12-09); `l4 verify` on the same file ("15 decision(s) analysed, 72 skipped, 0 finding(s). 16 further decision(s) nested in a WHERE clause were NOT visited", re-run 2026-12-09). Outcome: verified. The figures "12 of 365 days" and "10 after the weekend rule" were cut on 2026-12-09 (see "Rulings of 2026-12-09"). Pass 2 wrote "72 of its 87 decisions", where 87 is 15 plus 72 and leaves out the 16 nested decisions; the text now gives the three counts.
- The labelling census: twelve scenarios, three laws, agreement in two. Check: `subjects/comparative/ai-content-labelling/encodings/legalese/CENSUS.md` in `legalese/commons`. Outcome: verified.
- The loan-covenant analysis is design only. Check: `specs/todo/DEONTIC-LOAN-COVENANT-MODEL.md:3` ("DESIGN / ANALYSIS only. No source or test changes."). Outcome: planned, labelled so.

## Bibliography

- 45 entries were added in pass 1 and 11 in pass 2 (63 before, 119 after pass 2; `heydari2026` and `grossman1986ownership` were removed on 2026-12-09, and `heydari2026` was restored the same day, so 118), each confirmed against a DOI, publisher, library, anthology or official record, by a checking agent, before it entered `l4-icail.bib`.
- `andersen2006compositional`: the author list was wrong in the June file (Elsman, Larsen) and is corrected to Andersen, Elsborg, Henglein, Simonsen, Stefansen (Crossref, DOI 10.1007/s10009-006-0010-1).
- `kowalski2021logicalenglish`: the authors were wrong in the June file (Kowalski and Datoo) and are corrected to Kowalski, Dávila, Sartor, Calejo (Crossref, DOI 10.1007/978-3-031-35254-6_24); the chapter is dated 2023 and the key was kept.
- `satoh2022proleg` is a slide deck; its year comes from the event page, not the slides.
- `cjeu2025dunbradstreet`, `gdpr2016` and `aiact2024`: the passages relied on (Art. 15(1)(h) GDPR; the operative part of C-203/22; Art. 86 and Recital 12 of Regulation (EU) 2024/1689) were read from the Publications Office copies by the checking agent, not by the author.
- `hvitved2011thesis`: the year was corrected from 2011 to 2012; the key was kept. The title page has no year, and the only date in the thesis is "March 2012", at the end of the Acknowledgements (earlier entries here said "preface"). Re-read on 2026-12-09.
- `schwartz2025`: the article exists (Mishpat, Hevra ve-Tarbut 8, 2025, in Hebrew); its Figure 4 was not read, and the paper attributes the description of it to the encoding's notes.
- `mahajan2022waicom`: confirmed from the institutional repository record; held out of the bibliography on 2026-12-08 and restored on 2026-12-09 after Meng's ruling that it may be cited (see "Rulings of 2026-12-09"). The full text was not read here.
- `kant2025` is an arXiv preprint with no venue. `heydari2026` is an arXiv preprint with no venue; it is cited again since 2026-12-09, as a neutral reference (see "Third-party criticism", fix F1).
- `doesburg2016flint`: the paper is the CALCULEMUS paper; the string "FLINT" was not seen in its listing.
- Details not confirmed and left out of the entries: the article number of `dunfield2021bidirectional`; last pages of `mccarty1977taxman` and `lawsky2017logic` (kept as supplied, unconfirmed); the editors of `nute1994defeasible`.

## Kept with a marker, or carried over unverified

- The pilots of the "Experience" section are carried over from the June text in general terms, with the disclosure TODO left in place.
- The sentence that tied the 2022 model-checking finding to the government-agency pilot was removed from "Experience", because the cited workshop paper names the statute and the two together would identify the counterparty; the citation itself was then held out as well, and restored on 2026-12-09; the pilot sentence stays out, because Meng's ruling covers only the citation.
- "Non-technical stakeholders were able to read and sign off" is reported as an observation, not a measurement.
- The name and citation of the "Legal Data Hunter" project keep their TODO.
- Statements about neighbouring systems in the table of neighbours describe those systems from their own papers and were not checked against their current releases.

## Pass 2: what three cold readers found, and what was done

Three reviewer agents (programming languages, AI and law, formal methods) read the built PDF's text and probed the tree.
The author re-ran or re-read the following before applying them: fractional instants; `AFTER 5 WITHIN 3` (an act at 8 fulfils, an act at 3 is passed over); the order of same-instant events changing the outcome; a `RAND` breach naming both failures ("and the breach names, in order"); `SQRT`; `l4 coverage` reporting `NOT COVERED: out of fragment` for a `DATE` and for a `LIST` input; `l4 explore --max-states 3 --always ...` printing `unknown (the exploration was not complete ...)`; the emitted `.tla` of that run beginning `INCOMPLETE`; `doc/reference/regulative/explore.md:151` (the order of deadlines is in the state), `:269`, `:658`, `:709`; `jl4-core/src/L4/Lts/Explore/Emit/Model.hs:221` (a tick is never fair); `jl4/examples/explore/harness/fixtures.tsv` (three designs and two mutants, all with one `until`) and `README.md:5-10, 48, 133`; the thesis, "the time of breach is determined by the deadline itself"; `.github/workflows/pr-checks.yml:1601` ("Every engine-checked DMN golden -- both engines").
Not re-run by the author, and resting on a reviewer's probe or reading: the performer check on a flat action type; the scope-dependent reading of a pattern name beyond the documentation page cited; that a dead alternative nested in a disjunction goes unreported by `l4 verify` (also stated in its `--help`); the prover's encoding of numbers as reals; the web checks listed under Bibliography.
The corrections below changed a factual statement of pass 1.

- "Time is discrete". Refuted by a probe (above). Outcome: corrected throughout.
- "Strong Kleene in McCarthy's left-to-right order". Check: `listings/unknowns.l4` (`x AND FALSE` is `FALSE`, which a sequential conditional could not give). Outcome: corrected; unknowns are treated symmetrically, refusals and errors sequentially.
- The step rules were stated for every obligation but hold only without `AFTER` or `BEFORE`. Check: a reviewer's probe of `AFTER 5 WITHIN 3`; `doc/reference/regulative/consequences.md`. Outcome: restricted, with a sentence on `AFTER` and `BEFORE`.
- A name in an act pattern is a variable only if nothing of that name is in scope. Check: `doc/reference/regulative/consequences.md:528-545`. Outcome: added as a silent hazard, in the text and in the table of logics.
- "Numbers are exact rationals". Check: a reviewer's probe (`(SQRT 2) TIMES (SQRT 2)` is not 2); `specs/as-built/eval-robustness.md`. Outcome: qualified.
- "Only two commands consult an outside reasoner". Check: `jl4/app/L4/Cli/Catala.hs:58, 112` (`findZ3`). Outcome: corrected to three.
- "Both re-run what the solver says". Outcome: corrected; models are replayed, claims of validity or impossibility are not.
- The type checker "lets one party perform an act declared as another's" was claimed for all contracts. Check: a reviewer's probe on a flat action type. Outcome: removed.
- The explorer "builds every state", is "exact for the states reached", and "decides" safety. Check: `doc/reference/regulative/explore.md:269` ("It does not promise that the graph holds every position the evaluator can reach"). Outcome: corrected to a finite quotient, with the tool's own disclaimers; "holds" is stated as a claim about the explored graph.
- The harness: "three contracts through mCRL2, TLC and NuSMV ... the three checkers' verdicts". Check: `jl4/examples/explore/harness/README.md:5-10, 48`. Outcome: corrected; mCRL2 gives bisimulation only, the verdicts compared are the in-process checker's, TLC's and NuSMV's, and the run was on the build of that date.
- An "encoding defect" is "never a fact about the rules". Outcome: corrected; it may be a real counterexample.
- BPMN "run against the target". Check: `etc/bpmn-kie-baseline.txt:41` ("execution is a NON-GOAL"). Outcome: corrected to validated and compiled, not executed.
- "typed, moded Horn clauses" and "takes Mercury's modes". Check: `specs/proposals/LOGIC-PROGRAMMING-BACKENDS-SPEC.md:256` ("v1 fixes a single mode"). Outcome: corrected to one fixed forward mode.
- "It cannot drift from the rule" (generated prose). Outcome: corrected; contradicted by the paper's own report of dead templates.
- `l4 verify` is silent on the deadline model "because the defect is arithmetic". Check: `l4 verify` on `jl4/examples/ok/closing-the-loop/fristberechnung.l4` (15 analysed, 72 skipped). Outcome: corrected to the measured reason; the cut of 2026-12-09 left the counts and dropped the causal sentence.
- The British Nationality Act figure named its rule `is a British citizen`. Outcome: renamed for the route, with three stated simplifications; Kowalski 1989 cited for the closed-definition problem.
- The ditto figure named its rule `is a qualifying territory`, which is a statutory term with a different definition. Outcome: renamed and captioned as illustrative.
- Logical English "shares the ambition". Check: Kowalski, Dávila and Calejo 2021 (the PDF, read by the checking agent) uses section 1(1) with indentation for precedence and a loan agreement with cure. Outcome: credited as a direct predecessor on the surface.
- Appendix: three positions "by Hohfeld", including liability for the burden of proof. Outcome: corrected; only the duty is Hohfeld's. The passage is in the facet `paper/burden-of-proof/` since 2026-12-09.
- Appendix: the misspelt predicate in the slide deck is "a defeater that can never fire". Check: the slides, read by the checking agent, misspell it consistently in both places. Outcome: corrected, and the scale of PROLEG's rulebase restored with its source (`satoh2022proleg`); pass 1 had removed it as unverifiable.
- Appendix: "sound exactly when stratified"; "the answer-set default negation" cited to Dung. Outcome: "sound when"; the citation removed.
- The GDPR and AI Act sentence asserted an entitlement to a reason. Outcome: rewritten against the texts and the Court of Justice's 2025 judgment.

Reviewer findings recorded and not acted on, for the authors: the monad claims of Appendix A.5 to A.7 (that `MaybeT (Writer [Obligation])` accumulates, that the L4 record has monad operations, that the unit law is exhibited) are challenged and were left as the June text has them apart from the changes above (that text is the facet `paper/burden-of-proof/` since 2026-12-09, and its `README.md` repeats the finding); the pilots and the 2019 experiment remain unpublished and uncheckable; several statutory fragments carry no "as at" date.

## After pass 2: tools outside the open distribution

- By Meng's ruling of 2026-12-08, relayed by GM, Section 10.5 has a paragraph "Outside the open distribution" that names the further assurance tools: a Lean export; a symbolic TLA+ export for TLC and Apalache; and explorer targets for Promela (Spin), Maude, Alloy and Lean. Check: none was possible; the names are as GM relayed them from the sessions that own that work, and the author has not read that tree. Outcome: could not verify, kept with a marker; the paper says they are not evaluated and claims nothing about them.
- The open emitters are on the development branch only. Check: `git cat-file -e origin/main:jl4-core/src/L4/Lts/Explore/Emit.hs` fails; the file exists at `4cb60caa2e`. Outcome: verified.
- The harness result is now attributed in the text as its authors' record, not a run made for the paper.

## Rulings of 2026-12-09

Meng's words, typed in GM at 2026-12-09T11:49:40Z and relayed by GM: "waicom yes. leave out the third party criticism for length. sure, move burden of proof a.5 to a.9 to their own facet. please have a subagent read the hvitved thesis to resolve the primitivity of the deontic modals. then regenerate."

### WAICOM 2022

- The paper may cite Mahajan, Strecker, Watt and Wong, "Compliance through Model Checking", WAICOM 2022. Outcome: `mahajan2022waicom` is back in `l4-icail.bib`; `git diff 1e78ca9232^ -- paper/icail/l4-icail.bib` is empty.
- The sentence at Section 7, "Why the process view matters", cites it again and says "In 2022 ... a statutory notification duty ... obliged to notify and forbidden to do so". Check: `blog/posts/01-race-condition-in-a-law.md` (three automata and one clock in UPPAAL; the individual is notified after the regulator has prohibited it; the model was built by hand). The workshop paper's own text was not read here. Outcome: verified against the blog post only. The wording is that of the text before `1e78ca9232`, apart from the dangling "forbidden to" which now reads "forbidden to do so".
- The paper does not name the Act the workshop paper studies, and the citation alone serves the sentence. The pilot sentence that `1e78ca9232` removed from "Experience" stays out.

### Third-party criticism

- By the ruling, the paper's critical remarks about two named works were cut for length. Outcome: the following are gone from `l4-icail.tex`.
  - About Kant et al. (`kant2025`): the third result of "What has been measured" (the benchmark's policy text omits the insuring clause of its original; 5 of 20 to 14 of 20), the sentence on the study's licensed conclusion, "the pre-registration", and "or put to the benchmark's authors".
  - About Heydari and Leowald (`heydari2026`): the sentence that encoded their four-sentence description beside the Code, with "12 of the 365 possible starting days" and "10 of which survive the Code's weekend rule", the sentence on the limits of that finding, and "The sweep is bounded to one year".
  - In Table 1 the aspect cells of the two companions: "with an audited answer key" became "scored by re-executing each artefact", and "A differential reading of a published deadline algorithm against the German Civil Code" became "Two encodings of the German Civil Code's deadline rules, run over the same inputs and compared".
- What the cut orphaned. `heydari2026` was cited nowhere else in the paper, so its entry was removed from `l4-icail.bib` (`grep -c heydari2026 l4-icail.tex` gives 0; the Japanese file does not cite it). `kant2025` is still cited, to say what the replicated experiment was.
- "350 of 350" stays. Check: it is a result of the replication's first arm (7 mechanical items times 50 trials), and `paper/kant-replication/README.md:151` gives it. It is not a remark about the benchmark. The sentence about sandboxes now says "the arm described here", because the second arm is no longer described. Outcome: assumed, not ruled.
- The two rows of `paper/README.md` for these companions describe what the companions contain, and were not changed by the cut. The branch changed them earlier: commit `64e460ab4d` edited the Kant row (450/450 to 350/350) and added the Closing-the-loop row, and neither edit is part of the cut. Outcome: assumed, not ruled.

### Appendix A.5 to A.9 moved to a facet

- Meng's ruling: "sure, move burden of proof a.5 to a.9 to their own facet". Outcome: the five subsections, with the listing `proof-action.l4` and its expected result, are now `paper/burden-of-proof/` (`burden-of-proof.tex`, `burden-of-proof.bib`, `Makefile`, `listings/`, `README.md`). Appendix A.1 to A.4 stay in the hub, with a pointer subsection A.5 "The burden of proof".
- The hub has no remaining reference to a label that moved. Check: `grep -n 'app:burden\|app:burdenl4\|app:proofaction\|fig:provable\|fig:burdenl4\|fig:burdenlease\|tab:presumption\|tab:correspondence' l4-icail.tex` finds nothing, and `make en` leaves no undefined reference. Outcome: verified.
- The hub's appendix said that the four conclusions of the lease judgement are what the `#ASSERT`s of the Mode-A file check. The hub now says they are what the `#ASSERT`s of the Mode-B file check. Check: `listings/proleg-modeb.l4` has four `#ASSERT`s (`contract end`, `cancellation due to sublease`, `NOT get approval of sublease`, `NOT nonabuse of confidence`) and `listings/check.sh` gives `proleg-modeb.l4 exit 0 asserts 4/4`. Outcome: verified.
- The facet's own `listings/check.sh` gives `proof-action.l4 exit 0 asserts 0/0 errors 0 ok` and `burden.l4 (jl4-proleg) exit 0 asserts 4/4 errors 0 ok`, run on 2026-12-09 with the installed `l4`.
- New sentences in the facet: that `jl4-proleg` has a Haskell burden library with tests. Check: `jl4-proleg/jl4-proleg.cabal` exposes `L4.Proleg.Burden` and has the test suite `jl4-proleg-burden` (`test/Burden.hs`); the suite was not run here. Outcome: verified as present, not run. That there is no translator from PROLEG to L4. Check: the same cabal file's `exposed-modules` are `Syntax`, `Print`, `Parser`, `Burden`. Outcome: verified.
- In the facet the pointers to the hub name its sections by title and not by number (`\hubsec`), so that a renumbering of the hub leaves no stale pointer.
- Bibliography: the facet's `burden-of-proof.bib` holds the twelve entries it cites, copied unchanged from `l4-icail.bib`. `grossman1986ownership` was cited only in the moved text, and neither the hub nor the Japanese file cites it, so it was removed from `l4-icail.bib`. Five more entries are now cited nowhere in the hub and are kept, because `l4-icail-ja.tex`, which is on hold, still cites them: `blackstone1769`, `hayspier1997burdens`, `snodgrass2000temporal`, `uustalu2008comonadic` and `wadler1992essence`.
- Table 1 and `paper/README.md` have a row for the facet, `paper/book/DESIGN.md` section 6 points its "ICAIL PROLEG appendix; the burden monad" row at the directory, and the hub's own README row no longer says "burden appendix". Outcome: done. Pointers elsewhere in the repository to the old appendix are not changed: `specs/done/STATE-AS-LEDGER-SPEC.md:9` cites `paper/l4-icail.tex` section `app:burden`, and `specs/proposals/LOGIC-PROGRAMMING-BACKENDS-SPEC.md:25, 141, 627` cite line numbers of `l4-icail.tex`; all were already stale before the move.

### CSL: the deontic clauses

GM's verdict of 2026-12-09, from a blind reading of the thesis, was applied to Sections 3 and 7 and to the last block of the table of CSL analogues.
Each page below was read again by the author in `~/Dropbox/Documents/papers/hvitved-2012-phd-contract-formalisation.pdf`, converted with `pdftotext`; the printed page is the PDF page minus 16.
Outcome for each: CHECKED.

- The only deontic clause of CSL is the obligation. Check: Fig. 2.2 (p. 41) lists the clauses `fulfilment`, obligation, external choice, internal choice, `and`, `or` and instantiation. The external choice is a clause but not a deontic one: "external choices have no responsible party parameter, since no one has to be blamed in case the deadline expires" (p. 42). Outcome: CHECKED. The paper says "the only deontic clause", not "the only primitive". CSL has no `when` keyword (that is PCSL, Ch. 6); the paper does not use it.
- Permission. Check: p. 42, "permissions in a contractual context are only of interest if they entail new obligations (on counter parties). Hence we model permissions as external choices that trigger new obligations"; p. 43, the sales contract of Fig. 2.3 encodes the permission to return the goods as an external choice whose consequence is that the seller pays back. Outcome: CHECKED. The paper does not extend this to a permission with no consequent obligation.
- Prohibition. Check: p. 42, "Prohibitions can also be modelled as external choices, where the consequence is an unfulfillable obligation on the party who performed the prohibited action"; Ex. 2.3.10 (p. 54), "Prohibitions are not built-in to CSL, yet it is possible to express prohibitions using external choices and obligations"; Fig. 2.10 (p. 55) uses the action kind `Unfulfillable` with the guard `false`. Outcome: CHECKED.
- Breach is not a clause. Check: the grammar has no breach clause; "no further obligations" is `fulfilment` (p. 41); a residue is a clause or a breach of contract (p. 47); "a clause can only be breached by missing a deadline, and the time of breach is determined by the deadline itself" (p. 48). The paper's own cite of Def. 2.2.1 for the verdict is unchanged. Outcome: CHECKED. The paper says a breach is a verdict and arises only when an obligation's deadline passes unmet.
- The trace model beneath CSL. Check: p. 58, "the existing models rely on concepts such as deadlines, deontic modalities and logical formulae, which are all definable within our model". Outcome: CHECKED as a quotation. The paper reports only that remark and does not say the model has no deontic notion at all, which the sentence does not state.
- Wording. The paper says "modelled", "express" and "not constructs of the language", and does not call permission or prohibition primitive or derived.
- The second row of the table maps `MUST` with `LEST` to CSL's external choice, and it stands. Outcome: resolved by GM's ruling of 2026-12-09; no `.tex` change.
  - An external choice has no responsible party, "since no one has to be blamed in case the deadline expires" (thesis p. 42, CHECKED above).
  - L4's `MUST` with an explicit `LEST` behaves the same way: when the deadline lapses the evaluator takes the `LEST` branch and records no breach.
    It attaches a breach only when `LEST` is omitted. Check: `jl4-core/src/L4/EvaluateLazy/ContractFrame.hs:43-46` ("If there's a lest clause, then go on by evaluating the lest clause. If there's no lest clause, we attach all the information we have to a breach and return that instead"). Also run on 2026-12-09 with the installed `l4`: `PARTY Seller MUST delivery WITHIN 3 LEST FULFILLED` on `WAITUNTIL 5` gives `FULFILLED`, and the same rule without `LEST` gives `DEONTIC BREACHED`.
  - The `[breach by p]` in Table "Continuations by modality" is the default for an omitted `LEST`, not what happens when `LEST` is written. A `LEST` that the author writes as `BREACH BY ...` records a breach because the author wrote one.
  - One difference remains and is not blame: on the `LEST` path L4 still resolves the party, to attribute ledger records. Check: `jl4-core/src/L4/EvaluateLazy/ContractFrame.hs:137-141` (the `ResolveParty` frame: "the followup (e.g. a RECORD in a breach reparation) attributed to the real acting party").

## Fixes after the independent review of 2026-12-09

The review is `REVIEW-1.md` in GM's state directory; each fix is its own commit.

- Fix F1, 2026-12-09, from the independent review: the companion `closing-the-loop` is not two encodings of the Code. One arm encodes the Code and the other encodes Heydari and Leowald's four-sentence description. Check: `paper/closing-the-loop/README.md:3-10`; `jl4/examples/ok/closing-the-loop/fristberechnung.l4:579` ("Anhang A — Teil III.A von Heydari & Leowald (2026), rekonstruiert") and `:593`. Outcome: the table cell and the Applications paragraph now say "an encoding of the Code's deadline rules beside an encoding of a published prose description of them", which is neutral. The example no longer claims to be an instance of the paragraph's method (two encodings of the same text, made without sight of each other); it is introduced as a related example. `heydari2026` is cited there as a neutral reference, which is the one use of it that does not criticise it. `paper/README.md` and `paper/closing-the-loop/README.md` already say the same and are unchanged.
- Fix F2, 2026-12-09: the facet stated its monad and identity claims as fact. Check: `jl4-proleg/l4/burden.l4` defines `opposite`, `isTrue`, `prove`, `established`, `unestablished`, `concatObs`, `allTrue`, `anyTrue`, `allObs`, `conj`, `disj`, `notProven`, `flipOne`, `flipAll`, `flipBurden` and `resolve`, and no unit and no bind; `jl4-proleg/test/Burden.hs:22-31` tests the lease judgement, the ledger and `flipBurden` as an involution, and no monad law; `allTrue` of the empty list is `TRUE` and `anyTrue` of it is `FALSE` (`burden.l4:70-84`), and in Haskell `conj` folds with `sequence_` and `disj` with `any isJust` (`Burden.hs:70-78`). Outcome: the facet no longer says "monad operations" or "unit law"; it attributes the presumption to the identity of the fold, and says in Section 1 that the algebra of Sections 3 to 5 is stated and not verified. "Conjunction is accumulating" stays, because `conj` uses `traverse`. The test suite was not run.
- Fix F3, 2026-12-09: the facet said that the regulative layer already descends from the event calculus. Check: `l4-icail.tex:307-308` ("the event calculus is the logical reading of the regulative layer; that reading is designed and not built"), `:897-898`, and the hub's own statement that CSL is the direct ancestor (`:278`). Outcome: the facet now says the hub gives the event calculus as the logical reading of the regulative layer, designed and not built, and that `HoldsAt(f,t)` "would be" `established(f) AS OF t`.
- Fix F4, 2026-12-09: the facet said the evaluator's temporal context already distinguishes valid time from transaction time. Check: `jl4-core/src/L4/TemporalContext.hs:34-37` ("LATENT axis: no reader exists yet" for `tcValidTime`; `tcSystemTime` is read by `TODAY`, `NOW`); the hub's "Time over rules" lists no transaction time; `l4 run listings/proof-action.l4` prints `RECORD ... [party=Plaintiff, source=RECORD, at=2026-12-09T12:32:37Z]`, a stamp of the wall-clock time of the run. Outcome: the facet now says the evaluator carries a valid-time axis and that each `RECORD` entry is stamped with the wall-clock time of the write, and points to "Time over rules". It no longer says the two kinds of time are distinguished. Whether the valid-time axis is "in use" (`l4-icail.tex:850`) is open and not touched here.
- Fix F5, 2026-12-09: the facet said `listings/check.sh` shows the ledger gaining the entry, but `results()` stopped before the `Ledger` block, so the check passed whether or not anything was recorded; and nothing in `proof-action.l4` evaluated the recorded fact. Check: `paper/burden-of-proof/listings/check.sh` now keeps the `Ledger` blocks with the `at=` stamp scrubbed, and `expected/proof-action.txt` was regenerated and read (first trace: `FULFILLED` and a ledger entry; second: `FULFILLED`, no ledger; third: `FULFILLED` and a ledger entry). The third `#TRACE`, in the scaffold, runs `HENCE RECORD ... HENCE IF \`abuse of confidence\` THEN FULFILLED ELSE BREACH BY Plaintiff ...`. A probe in the scratchpad that renamed the recorded cell gave `DEONTIC BREACHED`, so the third trace can fail. Outcome: verified; `check.sh` passes for the facet (`proof-action.l4 ok`, `burden.l4 4/4`).
- Fix F11, 2026-12-09, GM's ruling on the sentence "of which three are in use" in "Time over rules": the sentence said the valid time is in use, while `TemporalContext.hs:34-37` marks `tcValidTime` latent. Check: `jl4-core/src/L4/EvaluateLazy/Machine.hs:2955-2966` defines `readTcValidTime` ("Read by RULES EFFECTIVE DATE as its first fallback when the rule-version axis is unset"), and `:9640-9652` uses it as that fallback; `doc/reference/builtins/README.md:117` lists `EVAL UNDER VALID TIME`; and ``#EVAL `EVAL UNDER VALID TIME` (Date 1 7 2024) `RULES EFFECTIVE DATE` `` gives `DATE OF 1, 7, 2024` on the installed `l4` (run 2026-12-09). Outcome: verified. The sentence now says the valid time can be pinned and, when no rule date is given, is taken as the date the rules are in force; it does not say a rule reads the valid time directly. The source comment at `TemporalContext.hs:34-37` is stale in part and is not ours to change. Not asked, and noted: `Machine.hs:6145` and `:6223-6226` also read the valid time (the provenance stamp of a `RECORD`, and the bounds of a bare `RECALL`, per the comment at `:6207-6214`), so the facet's last paragraph on the bitemporal projection may understate what the evaluator does; that has not been checked against a run and is for GM to rule.
- Fix F12, 2026-12-09, GM's ruling: the hub and the facet understated the record. Check, by a run on the installed `l4` (2026-12-09), `paper/burden-of-proof/listings/recall-bitemporal.l4`, which writes one cell twice, with valid-from 1 January and 1 June 2025, and reads it eight ways. The `Result:` was `LIST JUST OF FALSE, JUST OF TRUE, JUST OF FALSE, JUST OF TRUE, NOTHING, JUST OF TRUE, NOTHING, JUST OF TRUE`: the two writes; FALSE under valid time 1 March 2025 (the entry in force then, although the other was written later, so this is selection and not last-write-wins); TRUE under 1 July; NOTHING under 1 December 2024 (before the first entry); TRUE with no valid time in scope (the last write); NOTHING under `EVAL AS OF SYSTEM TIME` 2020 (it hides both writes); TRUE under 2099. The `Ledger:` block showed `vt=2025-01-01` and `vt=2025-06-01`. The run agrees with the comment at `jl4-core/src/L4/EvaluateLazy/Machine.hs:6207-6214` (and `:6223-6226`), with the selection rule at `jl4-core/src/L4/Evaluate/Ledger.hs:198-228` (greatest valid-from not after the bound among the visible entries; the later write wins a tie), and with `doc/tutorials/multi-temporal-modeling/multi-temporal-rule-modeling.md:325-352`. Outcome: verified for these cases; the check is in the facet's `listings/check.sh` and can fail, since its `expected/recall-bitemporal.txt` holds the result and ledger with the time stamp scrubbed.
  - Hub, Section "The record": says each entry carries the time of its write and a valid-from date, and how `RECALL` reads through the two axes. "Time over rules": says the record is read through the first two axes. Table of logics, row Record: "read on two time axes" moved into the implemented column, and "Supersession on two time axes" removed from the designed column, leaving "A typed schema of cells". What that cell may also have meant, an act of supersession distinct from a fresh `RECORD`, is an open question (`specs/done/STATE-AS-LEDGER-SPEC.md:245`) and not a design, so it is not listed.
  - Facet: the abstract, Section 1 and Section 7 now say that the record reads on two time axes today, and that what is design only is `resolve` as a read of burden-bearing facts from the record (`resolve` folds a ledger it is handed and does not call `RECALL`; `grep RECALL jl4-proleg/l4/burden.l4` finds nothing) and the typed `EnvironmentState` schema (deferred, `STATE-AS-LEDGER-SPEC.md:3`). The wording of fix F4 ("a valid-time axis ... wall-clock stamp") is replaced by the fuller statement. The facet's README says the same.
  - Not probed: `RECALL` of every entry under the two clauses (the comment says the system-time cut applies and the valid-time point does not); a tie on valid-from; how the transaction time is set in the decision service, as against `l4 run`, where it was the wall-clock time of the run.
- Fix F13, 2026-12-09, from the re-check: fix F12 said each `RECORD` entry is stamped with the time of its write. The transaction stamp is one per evaluation. Check: `jl4-core/src/L4/Evaluate/Ledger.hs:84-89` ("the root clock is resolved once per run, so all entries within one run share one `txTime`; transaction ORDER within a run is the log position") and `:203-206` ("`txTime` is a per-run constant"); `jl4-core/src/L4/EvaluateLazy/Machine.hs:2301-2302` (`getEvalTime = asks (.evalTime)`) and `:6144` (`evalNow <- getEvalTime` in `runRecord`); `jl4-core/src/L4/EvaluateLazy.hs:329` and `:1846` (`evalTime = actualTime`, the fixed time if one is set and otherwise the wall clock); and the run of `listings/recall-bitemporal.l4`, whose two ledger rows show one `at=` stamp. Outcome: verified. The hub ("The record" and the row Record of the table of logics) now says there is one stamp for every entry of a run, that within one evaluation `EVAL AS OF SYSTEM TIME` hides all the entries or none, and that a correction within a run is ordered by log position. The facet says the record has the valid-time half of the shape it argues for, that its transaction stamp is per evaluation, and that the `knownAt` axis, and a transaction stamp per entry within a run, are design only; its abstract, Section 1 and README follow. Fix F12's phrase "reads on two time axes" is withdrawn. The facet's `listings/check.sh` now checks that the probe's two ledger rows carry one stamp (it fails if there are not two rows or not one stamp). Nothing is claimed about the decision service, and the question of how it stamps entries kept across requests was not looked at.
- Fix F14, 2026-12-09, from the re-check: the facet said "same elements, same operation, different unit", and that `flipBurden` "exchanges which of the two presumptions each enjoys". The two monoids on `Bool` are `(∨, False)` and `(∧, True)`, so the operations are dual, not the same. `flipBurden` relabels obligations and leaves the truth value alone. Check: `jl4-proleg/src/L4/Proleg/Burden.hs:92-95` (`flipBurden (MaybeT w) = MaybeT (censor (map flip1) w)`, which rewrites only the writer output) and `jl4-proleg/l4/burden.l4:133-136` (`truth IS p's truth`). Outcome: the facet now says "same elements, dual operations, different unit", and the `flipBurden` clause is dropped; the facet does not claim any design for it. The hub says nothing about either.
- Fix F15, 2026-12-09, from the re-check: `paper/burden-of-proof/README.md` still said that the reviewer's challenge to the monad claims "was not acted on". Check: commit `a147b6d832` (fix F2) and the facet's Section 1; `jl4-proleg/l4/burden.l4` defines no unit and no bind; `jl4-proleg/test/Burden.hs:22-31` tests no monad law. Outcome: the README section is retitled and says what F2 and F14 did, what is still unverified (the algebra of Sections 3 to 5, and whether the stack is a lawful monad), and that `conj` and `disj` accumulate by `traverse`.
- Fix F16, 2026-12-09, from the re-check: the header comment of the facet's `listings/check.sh` said "Same script as ../../icail/listings/check.sh". It now says the script is derived from the hub's, with three differences: `results()` keeps the `Ledger` blocks with the `at=` stamp scrubbed (the hub's reads only the `Result` blocks), a block runs `burden.l4`, and a block checks that the two `RECORD`s of `recall-bitemporal.l4` share one transaction stamp. Check: `diff paper/icail/listings/check.sh paper/burden-of-proof/listings/check.sh`. Outcome: done.
- Fix F17, 2026-12-09, from the re-check: the sentence in "Time over rules" listing the three axes in use was one sentence with two nested "which" clauses. It is now two sentences, "...of which three are in use. They are the system time ...; the valid time of the facts, which ...; and the date as at which ...", with the same content. Outcome: done; no claim changed.
- Note N6, 2026-12-09, layout only; no claim changed. The facet's 1.17 pt overfull vbox on its last page is gone after the text changes of fixes F13 to F15, and the facet stays at 5 pages: the fifth page holds the last lines of Section 7 and the references, and bringing it to 4 would have meant cutting claims, so it was left. The same edits had pushed the hub to 27 pages, with 4 lines on the last page and an overfull vbox, so the illustrative clause "so a fact recorded as true from one date and as false from a later one reads differently on either side of the later date" was cut from "The record" and the row Record of the table of logics was shortened to "read by valid time; one transaction stamp per evaluation". The hub is back to 26 pages with no overfull box.

## Record update, 11 December 2026

Added at the author's request, with the removal of `TYPICALLY` decided but not made.
The build: `~/.local/bin/l4`, a cabal install dated 2026-12-11 20:16 +0800, after the merge; `l4 --version` prints `dev`, so the binary does not name its commit, and GM reports that it was built from `unstable` at `2b3f5834b5`.
Each program quoted below is complete; save it as a file and run the command named.

- Record update merged into `unstable` on 11 December 2026 and is not on the stable branch. Check: `git log -1 178234bc5b` ("Merge pull request #995", 2026-12-11T09:23:06Z); `git show origin/main:jl4-core/src/L4/Lexer.hs | grep -c 'TKBut\b'` gives 0 at `origin/main` `d908c38587`, and the same on `origin/unstable` gives 2. Outcome: verified.
- A copy takes the fields that are not written from the original, and the original is unchanged. Check: `listings/record-update.l4`. Outcome: verified.
- What `record-update-refused.l4` is refused for. `check.sh` counts its errors and does not read them, so the codes are recorded here: `l4 run listings/record-update-refused.l4 | grep 'Code:'` gives, in order, `check/update-base-not-record` twice, `check/supplied-computed-field`, `check/unknown-identifier`, `check/update-needs-brackets` three times and `check/missing-named-arguments`. Outcome: verified.
- `BUT WITH` is refused on an enumeration and on a type with several alternatives. Check: `listings/record-update-refused.l4`, cases 1 and 2 (`check/update-base-not-record`). It is accepted on a record, on a type with a single alternative that has fields, and on a record with a type parameter (`listings/record-update-types.l4`). Outcome: verified.
- A computed field cannot be given a value, and the copy computes it afresh. Check: `record-update-refused.l4`, case 3 (`check/supplied-computed-field`); `record-update-types.l4` (`age` goes from 11 to 25 and `adult` from `FALSE` to `TRUE` when only `as at year` is changed). Outcome: verified.
- The checker refuses a line where a comma in or around a `BUT WITH` could belong to either of two records, or where a `BUT WITH` after `OF` could change the input or the result, and in most such cases asks for brackets. Check: `record-update-refused.l4`, cases 4, 5 and 6, are refused with `check/update-needs-brackets`; `record-update-refused-parse.l4` (`Team OF alice BUT WITH age IS 41, "B"`) is refused with `parse/unexpected-string`, whose message does not mention brackets. The first wording, "the checker asks for brackets", was wrong for that case; a fact check of 11 December found it. The sentence is scoped to commas "in or around a `BUT WITH`" because a record written with `WITH` inside another record written with `WITH` is not asked for brackets; that last point is from `specs/todo/RECORD-UPDATE-SPEC.md` §9.1 and was not run. Outcome: verified for these cases.
- A base record fills in nothing that a caller leaves out. Check: `record-update-refused.l4`, case 7 (`check/missing-named-arguments`); and `l4 batch` on the program below with rows `{"note": "x"}` and `{"note": "x", "d": {"age": 70}}` gives `Missing required field 'd' in JSON object` and `Missing required field 'd.accidentCount' in JSON object`. Outcome: verified.

  ```l4
  DECLARE Driver HAS
      age            IS A NUMBER
      accidentCount  IS A NUMBER

  `the usual driver` MEANS Driver WITH age IS 40, accidentCount IS 0

  @export The age of the driver.
  GIVEN d IS A Driver
        note IS A STRING
  GIVETH A NUMBER
  `age of` d note MEANS d's age
  ```

- Nothing reports which fields a copy took from its original. Check: `l4 run` on `listings/record-update.l4` prints no `Notes:` block, where `listings/nonanswers.l4` prints `is a pensioner took its default FALSE`; `l4 batch` on the program below with the row `{"the age": 70}` returns `"presumed":["has a ticket"]`, the input that took its `TYPICALLY` value, and nothing about `accidentCount`, which came from the base. Outcome: verified for `l4 run` and `l4 batch`; the decision service was not run.

  ```l4
  DECLARE Driver HAS
      age            IS A NUMBER
      accidentCount  IS A NUMBER
      hasTickets     IS A BOOLEAN

  `the usual driver` MEANS Driver WITH age IS 40, accidentCount IS 0, hasTickets IS FALSE

  @export The driver at a given age, otherwise the usual driver.
  GIVEN `the age` IS A NUMBER
        `has a ticket` IS A BOOLEAN TYPICALLY FALSE
  GIVETH A Driver
  `a driver aged` MEANS
      `the usual driver` BUT WITH age IS `the age`, hasTickets IS `has a ticket`
  ```

- A trace shows what a copy kept only for a copy made during the traced evaluation; a copy defined under its own name appears as that name. Check: `l4 run` on the program below. The first trace shows `` `the usual driver` BUT WITH age IS n `` and then ``Driver WITH name IS `the usual driver`'s name, age IS n``. The second goes from `` name OF `an older driver` `` to `"unnamed"` and mentions neither `BUT WITH` nor `` `the usual driver` ``. Outcome: verified. The reference page (`doc/reference/types/record-update.md`, "What other tools see") does not make this distinction.

  ```l4
  DECLARE Driver HAS
      name IS A STRING
      age  IS A NUMBER

  `the usual driver` MEANS Driver WITH name IS "unnamed", age IS 40

  GIVEN n IS A NUMBER
  GIVETH A Driver
  `a driver aged` n MEANS `the usual driver` BUT WITH age IS n

  `an older driver` MEANS `the usual driver` BUT WITH age IS 70

  #EVALTRACE (`a driver aged` 70)'s name
  #EVALTRACE `an older driver`'s name
  ```

- `l4 export` treats a copy as the same record written out in full: on the test rules each of the eight formats either wrote identical files for the two or refused both. Check: each format was run on a module with a copy and on the same module with the record written out. `dmn`, `dmn-md` and `catala` wrote byte-identical files for the first program below, and `bpmn` for the second. `openfisca`, `blawx` and `docassemble` refused both forms of the third, and `yscript` both forms of the fourth, each with messages that differ only in column numbers and that name what the format cannot read in a record built inside a rule. Which formats write a file depends on the module: a fact check of 11 December ran the fifth program, where only `dmn` and `dmn-md` wrote files (the same for both forms, up to the file name) and the other six refused both, `catala` because the base record has no `GIVETH`. That is why the paper gives no count for each side. Outcome: verified on these modules, which is not a proof for every module.

  ```l4
  DECLARE Driver HAS
      age            IS A NUMBER
      accidentCount  IS A NUMBER
      hasTickets     IS A BOOLEAN

  GIVEN d IS A Driver
  GIVETH A BOOLEAN
  `is risky` d MEANS
      d's accidentCount GREATER THAN 1 OR d's hasTickets

  @export Whether the driver would be risky with a ticket.
  GIVEN d IS A Driver
  GIVETH A BOOLEAN
  `would be risky with a ticket` d MEANS
      `is risky` (d BUT WITH hasTickets IS TRUE)
  -- written out: `is risky` (Driver WITH age IS d's age, accidentCount IS d's accidentCount, hasTickets IS TRUE)
  ```

  ```l4
  DECLARE Actor IS ONE OF Alice, Bob

  DECLARE Message HAS
    sender    IS AN Actor
    recipient IS AN Actor
    text      IS A STRING

  greeting MEANS Message OF Alice, Bob, "hello"
  farewell MEANS greeting BUT WITH text IS "goodbye"
  -- written out: farewell MEANS Message WITH sender IS greeting's sender, recipient IS greeting's recipient, text IS "goodbye"

  GIVETH DEONTIC Actor Message
  `say goodbye` MEANS PARTY Alice MUST farewell WITHIN 7
  ```

  ```l4
  DECLARE Driver HAS
      age            IS A NUMBER
      accidentCount  IS A NUMBER
      hasTickets     IS A BOOLEAN

  @export Whether the driver would be risky with a ticket.
  GIVEN d IS A Driver
  GIVETH A BOOLEAN
  `would be risky with a ticket` d MEANS
      (d BUT WITH hasTickets IS TRUE)'s accidentCount GREATER THAN 1 OR (d BUT WITH hasTickets IS TRUE)'s hasTickets
  -- written out: each (d BUT WITH hasTickets IS TRUE) becomes
  -- (Driver WITH age IS d's age, accidentCount IS d's accidentCount, hasTickets IS TRUE)
  ```

  ```l4
  DECLARE Driver HAS
      hasTickets     IS A BOOLEAN
      insured        IS A BOOLEAN

  `the usual driver` MEANS Driver WITH hasTickets IS FALSE, insured IS TRUE

  @export Whether the ticketed driver is insured.
  GIVETH A BOOLEAN
  `the ticketed driver is insured` MEANS
      (`the usual driver` BUT WITH hasTickets IS TRUE)'s insured
  -- written out: (Driver WITH hasTickets IS TRUE, insured IS `the usual driver`'s insured)'s insured
  ```

  ```l4
  DECLARE Driver HAS
      age            IS A NUMBER
      accidentCount  IS A NUMBER
      hasTickets     IS A BOOLEAN

  `the usual driver` MEANS Driver WITH age IS 40, accidentCount IS 0, hasTickets IS FALSE

  @export Whether the usual driver with a ticket and given age is risky.
  GIVEN `the age` IS A NUMBER
  GIVETH A BOOLEAN
  `risky at` MEANS
      (`the usual driver` BUT WITH age IS `the age`)'s age GREATER THAN 60
  -- written out: (Driver WITH age IS `the age`, accidentCount IS `the usual driver`'s accidentCount, hasTickets IS `the usual driver`'s hasTickets)'s age GREATER THAN 60
  ```

- Only `TYPICALLY` defaults are reported. Four older sentences said that an evaluation, a response of the decision service or the language reports "defaults", which a reader would now take to cover a value kept from a base record; each says `TYPICALLY` default: in "Exceptions and defaults" ("Every evaluation that relied on ..."), in the account of the decision service ("the list of ... it rested on"), in the limits of the questionnaire ("a response carries the ...") and in the conclusion ("a reported ..."). Check: `grep -n -i 'default\|relied\|rested on\|reliance' l4-icail.tex`, each hit read. Outcome: done.
- `TYPICALLY` is still implemented and is to be removed, by a decision of 10 December 2026. Check: `listings/nonanswers.l4` runs on this build; the decision is recorded in the header of `specs/todo/TYPICALLY-DEFAULTS-SPEC.md` at commit `798b2acb7d`, on the branch `docs/typically-ruled-out` (legalese/l4-ide#994, open on 11 December), and is not yet in the file on `unstable`. Outcome: verified as recorded there.
- The paper presents record update as a way for an author to state default values, beside `TYPICALLY` and not in place of it, and the table of logics lists the removal under "Designed, not built". Outcome: assumed, not ruled.
- The Japanese source and its PDF are not changed, so they do not describe record update. The translation is on hold (the author's decision of 8 December, as relayed by GM), and `paper/README.md` calls the JA file stale by design. The committed `l4-icail-ja.pdf` is an empty file, and was before this change (`git cat-file -s b93b36dc0b:paper/icail/l4-icail-ja.pdf` gives 0). Check: `git diff origin/unstable -- paper/icail/l4-icail-ja.tex paper/icail/l4-icail-ja.pdf` is empty. Outcome: done.
- Length: the hub goes from 26 pages to 27. The last page holds the end of the bibliography. Nothing else was cut to bring it back. Outcome: done.

## The introduction's principles, 11 December 2026

Written from the author's notes of 11 December 2026 on the introduction.
The three commitments are replaced by four principles, because the second commitment restated half of the first.
The build is the one named under "Record update".

- "A new condition with a misspelt name, or with no connective before it, is an error at that line". Check: in `listings/bna.l4`, add the field `` `adopted by a British citizen` IS A BOOLEAN `` to `Person` and one more argument to each assertion, then add one line at the end of the rule. ``        OR p's `adopted by a Britsh citizen` `` gives `check/unknown-identifier` on that line; ``        p's `adopted by a British citizen` `` gives `parse/unexpected-identifier` on that line. Outcome: verified.
- "The same condition indented too little becomes a separate route to citizenship with no message at all, and only a test finds it". Check: the same file with ``  OR p's `adopted by a British citizen` `` (two spaces, where the rule's other conditions start at four or eight): `l4 check` prints no diagnostic and exits 0, and ``#ASSERT NOT `is a British citizen by section 1(1)` (Person OF FALSE, FALSE, FALSE, FALSE, TRUE)`` fails. Outcome: verified. At four spaces, level with the `AND`, the checker warns (`lint/and-or-same-indentation`), so the sentence says "too little" and not "wrongly".
- "The table of logics and the section on ingestion list the places we know of where they do not". Check: the entries marked "(silent)" in the table of logics, and the list "Where model-written L4 goes wrong". Outcome: verified by reading; the claim is about what we list, not that the list is complete.
- The first draft of an encoding is expected to come from a language model. Outcome: stated as an expectation. The corpus is weak support: at least 86 of 1,378 encodings are named for a model, and none has had the signed review that its process asks for.
- Mixfix names in OBJ and Agda. Check: the abstract and introduction of Danielsson and Norell, as reported by a web search on 2026-12-11; volume, pages and DOI from the Chalmers publication record. Outcome: verified at second hand.
- Autoformalisation. Check: the abstract of arXiv:2205.12615 ("the process of automatically translating from natural language mathematics to formal specifications and proofs"). Outcome: verified.
- Tufte's "erase redundant data-ink" and the data-ink ratio. Check: two sets of university course notes that quote the book's list of principles. Outcome: verified at second hand; the book was not opened, so the paper gives no page number and quotes nothing.
- "Review is untested" replaces "Authorability is untested" in the limits, and the proposed user study is now of reviewers, so that both agree with the first principle. Outcome: done; no new claim.

## Main and unstable, 11 December 2026

The author asked for a shorter version paragraph: name the two branches, say which features are on the development branch only, and let everything else be read as being on `main`.
That makes every unmarked sentence about the implementation a claim about `main`, so the features were checked against it.
The marker is a dagger, the macro `\dev`. Choosing a dagger is assumed, not ruled.

The build of `main`: the `l4` in a worktree at `c0e72917f4` (the merge of #978), whose tree was clean; `git diff --name-only c0e72917f4 origin/main -- jl4-core jl4 jl4-lsp jl4-service jl4-query-plan jl4-mlir` is empty at `origin/main` `d908c38587`.
The build of `unstable`: the one named under "Record update".
To repeat before submission: `sh listings/check.sh <an l4 built from main>` and read each difference, then `grep -n '\\dev' l4-icail.tex`.

- The listings on `main`. Of the 18 listings that predate record update, 8 give the paper's results (`asyndeton`, `bna`, `ditto`, `minor-duress`, `mixfix`, `proleg-modeb`, `risk`, `verify`). `modal` and `sale` differ only in the layout of a printed residual. `lease` gives two different verdicts. `every`, `every-noroll`, `sale-ledger`, `nonanswers`, `prove`, `time` and `unknowns` do not check there, because they use quantified obligations, the record, `TYPICALLY`, a section `GIVEN` or the temporal functions. Outcome: each is marked, or explained in Section 7.1.
- The contract evaluator of `main` differs in the ways Section 7.1 lists. Check: `listings/branches.l4` on both builds (late event, unused permission, name in an act pattern, breach of a `RAND`); a `#TRACE` at a `DATE` is refused on `main` ("expected to be of type NUMBER"). Outcome: verified. The list is what the probes found and is not claimed to be complete. The old text said that the stable branch "has the basic deontic constructs", which was true of the constructs and silent about the outcomes.
- Not on `main`, by running it or by its absence from the lexer or the command list: `BUT WITH`, `TYPICALLY`, `AFTER`, `BEFORE`, `EVERY`, `RECORD`, `COMMIT`, `RECALL`, evaluation with unknown inputs (`x AND FALSE` stops with `eval/stuck`), the step, time and memory limits, the temporal functions, `lts`, `explore`, `lint`, `export`, `import`, `state-graph --dominators`. Outcome: marked.
- Not on `main`, by the absence of its files: contract instances in the decision service (`jl4-service/src/Ledger`), the relational representation, `jl4-proleg`, the Housing Act questionnaire (`ts-apps/housing-wizard`), the vendored corpus (`jl4/examples/canon`), and `paper/`. Outcome: marked.
- On `main`, run there: `REFUSE` and `#ASSERT REFUSED`, the refusal of a same-line `NOT` over a connective, clauses, overloading by type, computed fields, exact arithmetic, the exhaustiveness warning, `holds` and `presumed`, `verify`, `coverage`, and `prove` with a name introduced by `ASSUME` (same verdicts as Figure "prove", other layout). Outcome: unmarked.
- On `main`, by the presence of its files or its `--help` only, not run: the query planner, the ladder diagram, `nlg` with a language, `render` to Akoma Ntoso, the WebAssembly build, the MLIR backend, the totality analysis, the decision service with OpenAPI and MCP. Outcome: unmarked; run them before submission.
- Not compared: how `ROR` steps its operands on `main`, and how its service reads a JSON `null`.

## `TYPICALLY` removed from the paper, 11 December 2026

The author's decision of 11 December 2026: "Remove TYPICALLY."
The paper no longer mentions it; it is still in the development branch, whose own removal is a separate piece of work, so entries above that describe it are history and not current claims.

- Figure "nonanswers" has a new listing with no default: `listings/nonanswers.l4` supplies `is a pensioner` in the first two evaluations and leaves it out of the third. Check: `listings/check.sh` (3 of 3 assertions; the third evaluation names `is a pensioner`). Outcome: verified. It needs unknown inputs, so the figure keeps its dagger.
- A rule can supply the value for a fact left out: a `MAYBE` input and `fromMaybe`, and the value can depend on another fact. Check: `listings/absent-fact.l4`, 5 of 5 on the development build and on the `main` build named above. Outcome: verified; unmarked, because it is on both.
- OpenFisca gives every variable a default value. Outcome: the older claim, reworded without the comparison with L4 defaults; not re-checked.
- "A response carries the result, and on request the evaluation trace" drops the list of defaults. Outcome: true on both branches as far as it goes; on the development branch the list is still sent until the removal.

## Independent review of the three changes above, 11 December 2026

A second session read the whole paper against both branches, without being told the authors' reasons.
Its `main` binary was built in a worktree on the branch `carve/export-reach`, whose changes to `main` are in `@export` handling and not in the parser, the type checker or the evaluator.

- Features of the development branch were still unmarked in the abstract, Section 7.2, the opening of Section 10, the limits and the conclusion. Outcome: marked; the abstract names them in a sentence and carries no dagger.
- On `main` the period of a `LEST` is counted from the event that reveals the missed deadline. Check: `listings/branches.l4`, second trace: a duty due at 30, cured at 50 by a `LEST` of 14 days, a clock moved to 40 first; breach on the development build, `FULFILLED` on `main`. Outcome: verified, and added to Section 7.1, which had missed it.
- The totality analysis is called on `main` by the prover (`jl4-lsp/src/LSP/L4/Analysis/Prove.hs` imports `L4.Safety`) and, for want of exporters, by nothing else. Outcome: only "some exporters" is marked.
- A `MAYBE` input may be left out by a caller. Check: `l4 batch` over an `@export` rule whose body is `fromMaybe 14` of that input, with a row that omits it, a row that sends `null` and a row that sends 30, gives 14, 14 and 30 on both builds; `jl4-service/README.md` on `main` says that such an input "may be left out or sent as `null`". In a file, a call that omits it is refused (`check/missing-named-arguments`). Outcome: verified for `l4 batch`; as documented for the service, which was not run.
- A condition indented too little joins everything above it, as an alternative after `OR` and as a further requirement after `AND`, with no message unless it lines up with a connective of the other kind. Check: the edit probes under "The introduction's principles" (an `OR` line), repeated by the reviewer on both builds, and the reviewer's probe with an `AND` line at two spaces: no message, and a birth that qualified before no longer does. Outcome: verified, and now also in Section 5, because the introduction says that the sections it names list the silent failures.
- "A model writes the first draft" has a counterpart in autoformalisation and is not said to come from it, since the citation shows only the first. Outcome: reworded.
- Not adopted: removing the dagger from the table of continuations. On `main` a permission that lapses takes `HENCE` even where a `LEST` is written (`listings/branches.l4`, third trace), so that row of the table is the development branch's.

## `EXACTLY` on the stable branch, 12 December 2026

- On `main` a plain name in an act pattern matches anything, and `EXACTLY` before it compares. Check: a rule `MUST pay (EXACTLY fee)` with `fee` defined as 100 and an event `pay 200` leaves the duty open on both builds, where `MUST pay fee` is `FULFILLED` on `main`. Outcome: verified; Section 7.1 had said that a name "always" binds there. The development branch dropped the need for the marker on 16 September 2026 (#407, #409; `specs/todo/PATTERN-REFERENCE-RULE-SPEC.md`) and still accepts it with a notice.

## Branch details, 12 December 2026

The author's decision of 12 December 2026: "I feel like the paper should not spend too much time disclosing the minutiae of just which feature is on which branch and why; this paper is meant to be read over the next decade so these details will wash out in time. Let's just assume that features from unstable will land in main sooner or later. The dagger is good. But let's leave out the happenstances of each moment's turnings from the text."

- The daggers and the version paragraph stay. The version paragraph now says that what is marked is expected to reach the stable branch in time.
- Removed from the text: the sentence in the abstract that named the development-only features; the list in Section 7.1 of how the stable branch's contract evaluator differs, with the lease as its example, and the `EXACTLY` clause added to it on 12 December; the sentence opening Section 10 on the layout of the stable branch's transcripts; the stable branch's `ASSUME` form in the prover section; the limit "Two branches"; and the sentence naming where the companion papers and design documents are.
- Also changed in that commit: the footnote no longer says on which branch `CLAIMS.md` is.
- Kept or restored after a review of the change, because an unmarked sentence is still a claim about `main`: the dagger on the outcomes in the caption of Figure "lease", two of which differ on `main`; daggers in the abstract on unknown inputs, quantified obligations, the record, the explorer and the translations, which replace the deleted sentence that named them. Outcome: marked.
- Not marked: paths to companion papers and design documents, which are not on `main` either. The version paragraph speaks of what "we describe as working", and a document is not that; marking 13 uses of `\companion` would add the kind of detail the decision removes. Assumed, not ruled.
- The evidence is kept: "Main and unstable" and the review entries above, and `listings/branches.l4`, which is still run by `listings/check.sh`. Sentences above that say "Section 7.1 lists" describe the text as it was before this decision.
