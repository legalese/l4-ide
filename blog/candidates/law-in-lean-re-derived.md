---
title: "Four law-in-Lean projects, re-derived with Python, z3 and L4"
status: draft
date: 2026-12-14
facet: formal-methods-in-law
words: 1840
license: CC-BY-NC-4.0
sources_checked: "figures read from our reimplementation repository's READMEs and results files on 2026-12-14, and the date reruns of 2026-12-18 from its commits a82b959 and abb22ce; the projects read at the commits named in Sources; no persona critique"
---

**STATUS 2026-12-14: DRAFT. Written by Claude, and published as a candidate at Meng's direction on 14 December 2026.
It is a report of one run, not yet shaped as a post under `blog/STYLE.md`, so it lives in `blog/candidates/`.
An independent review checked its figures against our records before publication, and its corrections are applied; no persona critique or live fact-check of the seven projects has been run.
The projects' authors have not been contacted.**

# Four law-in-Lean projects, re-derived with Python, z3 and L4

_Epistemic status: one run per project, by AI agents, scored against a sheet we wrote ourselves. Read it as a measurement with stated limits, not a study._

## Why we did this

In December 2026 a wave of public projects put national law into Lean, the proof assistant, and several reported defects in legislation: references to sections that do not exist, provisions repealed out from under the text that cites them, deadlines that have passed.
We wanted to know how those defects were found: by Lean, or by the scripts and readings around it.
And we wanted to know two more things.
Could the same published findings be reproduced with a plain script, an SMT solver and L4, the open-source language for law that we build?
And what, if anything, does a solver or L4 add?

## What we did

- We chose four targets covering seven projects: Semantica, which compares formal readings of a provision; lean-canadian-law; three Polish projects (mateuszkardas/polish-law-lean, nomystria-polskie-prawo-lean and lean-pl-konstytucja); and two Turkish ones (lean-turkish-law and lean-tr-law).
- We read each project's published repository and write-ups, and wrote down what it had found and how.
  We did not run, build or copy any of their code.
- Before writing any code we froze a score sheet: for each project, the published findings a reimplementation must re-find, and the known false positives it must not report.
- One agent per target then built a reimplementation from that description alone: Python for extraction, z3 4.16 and L4's `l4 prove` for proof, and L4 for the rule models.
- Source data: Justice Canada's XML (official consolidations, in both languages).
  For Poland, nomystria's published conversion of the statute text, with metadata from the official ELI API for four rows; for Turkey, the data published by eonurk/TR-law and lean-turkish-law's published citation graph.
  These are copies, not the official gazette, so every Polish and Turkish result below rests on a copy; we label these CORPUS-ONLY.

## What found the defects in the originals

In all seven projects, every reported defect came from a script or a reading, by a person or a language model.
Lean then re-checked the script's output, mostly by `decide` over data the script generated.
A few genuine universal proofs exist, about rule models (tax, benefits) or about a project's own checker; none reports a defect in the law.

## Results against the frozen score sheet

| project                               | re-found                                                                                                                                        | notes                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| ------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Semantica                             | 22 of 22 test rows, on outcome and witness                                                                                                      | plus 684 of 684 grid rows, 6 of 6 certificates, 23 of 23 packs and traps; one pattern check of 64 timed out and is reported as unsupported, never as verified                                                                                                                                                                                                                                                                                          |
| Canada                                | 9 of 10 confirmed findings; 7 of 8 false positives avoided, 1 not built                                                                         | the miss (French rows of the Trademarks Act) we attribute, by our own model, to another instrument; three of the nine (the 31 external links listed as not in the index) are re-found only under the study's model of them, as the links resolve by file name (below); totals close to theirs (internal faults 85 against 101; tombstone-only 149 and duplicates 6, equal; definition references 12,334, equal, definition faults 5,553 against 5,631) |
| Poland, polish-law-lean (CORPUS-ONLY) | 10 of 12 by script, 1 by reading, 1 not run (needed EU data); 1 of its withdrawn items reported, a false positive                               | one row, a gap between voltage bands, was found by a z3 sweep over 67 band ladders and confirmed by `l4 prove` with the counterexample 50 V                                                                                                                                                                                                                                                                                                            |
| Poland, nomystria (CORPUS-ONLY)       | rows 1 to 7; of row 9, one half (the same band gap as the polish-law-lean row) by the sweep and `l4 prove`, the other by reading                | row 8 is reported under one project's rule and not under the other's, as the two projects disagree on it                                                                                                                                                                                                                                                                                                                                               |
| Poland, Constitution (CORPUS-ONLY)    | the four expired-deadline rows, with the period parsed from the words; one more row by reading; the negative control (no dead references)       | missed: one row's second half and one whole row; one row not run                                                                                                                                                                                                                                                                                                                                                                                       |
| Turkey (CORPUS-ONLY)                  | the citation linter re-found 9 of 11 must-flag items on eonurk/TR-law's data (2 not in that data), and 11 of 11 on lean-turkish-law's own graph | on that graph it also flagged 9 of 11 must-not-flag cases, with that project's own sample precision (4 genuine of the 13 flags its filter kept); lean-tr-law's 13 annulment collisions were not run (no gazette corpus), and the timing class we built decided 8 of 13; no full corpus text is published, so full-corpus classes were not run                                                                                                          |

Each reimplementation took one agent between about 28 and 71 minutes and between about 108k and 173k output tokens, counted from the agents' transcripts.
The four study agents that wrote the specifications took another 36k to 56k output tokens each.

## What the solver and L4 added

- **The half of the check Lean left out (Canada).**
  The Lean project proves that each reference its script calls resolved really is in the target list; it does not prove that a reference called dangling is absent.
  We generated one z3 file per instrument proving every fault target absent: 5,874 files, plus one for external references, all unsat.
  The whole Canada pipeline, extraction included, runs in about 100 seconds; z3 alone takes about 21 seconds.
- **The same certificates in L4.**
  First, 78 L4 modules for the score-sheet and reported instruments: 44,276 assertions, all true, with planted negative controls caught.
  Then the whole corpus: one L4 module per instrument plus one for external references, 5,875 modules and 324,606 assertions, all true, with no failures or timeouts, and three planted false assertions each caught.
  It took 1,074.5 seconds of wall time at six jobs on a heavily loaded machine (at most about a minute and 389 MB for any one module), against 21.2 seconds for z3 on the same instruments at a load of about 5: L4 took about 50 times as long, without accounting for the load during its run, which a later re-run put at about 1.44 times at the median.
  It covers every claim class the z3 files make except the 10,066 "no other duplicate" claims, 1,280 of the modules assert nothing, and like z3 it certifies against the extracted lists, not the extraction itself.
- **Properties of rule models, proved for all inputs by `l4 prove`:**
  - Canada Workers Benefit, of our encoding (which leaves out indexation): 7 properties, including that the phase-outs never stack.
  - Turkey, of our own calculators (CORPUS-ONLY): net income never falls as income rises; the juvenile sentence caps; inheritance shares sum to one.
  - Poland: the Constitution's amendment procedure's vote thresholds, with constants mined from the copy's text (CORPUS-ONLY).
  - Semantica's core, whether two formal readings of a provision agree on every case, and a case that separates them if not, runs on L4 with a harness of about 1,850 lines of Python; 20 of its 22 test rows are decided by `l4 prove`.
- **Two facts about one list (Canada):** the 31 external links listed as not in the index are certified both absent from the index and present among the corpus's file names, as regulations filed under the section of the Act that enacted them.

## Where L4 fell short

- `l4 prove` reported a vacuous proof (premises that can never hold) as proved.
  It is fixed in L4's `unstable` branch (legalese/l4-ide#1024, merged on 14 December 2026, first in the unstable prerelease `unstable-20261214-7c8a28c`).
- `l4 prove` refused DATE, STRING and LIST (STRING and LIST still are), so deadline and lookup properties were checked by evaluation on examples, not proved; two Turkish date properties came back unknown (CORPUS-ONLY).
  It reads date inputs, and dates built from a day, month and year, from the unstable prerelease `unstable-20261218-06ddf83` (legalese/l4-ide#1089, merged on 18 December 2026).
  Rerun on that prerelease the same day, the milder-law rule over offence and judgment dates is proved, once our calculator wrote one date with `DATE_FROM_DMY` instead of `YMD`; the court deadline was still unknown, because its rule adds days to a date, reads a list of holidays, converts dates to day numbers and searches with a rule that calls itself, all then outside the prover's fragment.
  The next prerelease, `unstable-20261218-cd9a20f` (legalese/l4-ide#1110), reads a date plus or minus days, `YMD` and day numbers; rerun with `l4` built from its commit, no verdict changed, and the original `YMD` date proves the milder-law rule too.
  The court deadline is still unknown: the prover names only the first refusal it meets, the calendar passed as a function, and the rule also reads a list of holidays, searches with a rule that calls itself and reaches a library refusal of a number, which the prover reads only for a date.
- `l4 check` only type-checks: a false `#ASSERT` passes it with exit 0 (`l4 run` catches it).
- Smaller frictions: `l4 batch` prints fractions as floats, the prover's report drops brackets in `NOT (...)`, a section variable's name leaks through IMPORT, and some syntax (`ELSE IF` on a new line, multi-line `#ASSERT`, record update) is missing or awkward.

## What we think it shows

- The structural layer of law (does each reference resolve) is script work, cheap in any proof language.
  It produces candidates whose precision is low: a 30-item reading of our Polish candidates looked plausibly right in about half, and one Turkish project's own sample found 4 genuine of 13 (both CORPUS-ONLY).
  So each finding still needs a person to read it against the official text.
- The layer the wave barely touched, what a person is owed and when someone must act, costs tokens and review in any language, and it is where a proof tool earns its keep.
- So the useful division of labor is a cheap structural sweep over a whole statute book as triage, with full encodings spent where someone needs an answer.

## Limits

- One run per project, by agents; the score sheet was written by the same session that commissioned the builds, from its own reading of each project.
- Polish and Turkish results rest on third-party copies (CORPUS-ONLY).
- Candidates we found beyond the score sheet are kept private and unverified, and are not reported here.
- The reimplementation code is in a local repository, not yet public, and has not been reviewed by anyone outside the session that built it.

## Sources

- Semantica: https://github.com/richardsondx/semantica, read at `3287d72`
- lean-canadian-law: https://github.com/richardsondx/lean-canadian-law, read at `1b9767c0da`
- polish-law-lean: https://github.com/mateuszkardas/polish-law-lean, read at `410ffb0917`
- nomystria-polskie-prawo-lean: https://github.com/michalasobczak/nomystria-polskie-prawo-lean, read at `fcf5a9f53d`
- lean-pl-konstytucja: https://github.com/tajo48/lean-pl-konstytucja, read at `8025f5e965`
- lean-turkish-law: https://github.com/mfurkanakinci/lean-turkish-law, read at `217b8fcea7`
- lean-tr-law: https://github.com/pCwOrM/lean-tr-law, read at `613ce8d6d3`
- TR-law, the data lean-tr-law imports: https://github.com/eonurk/TR-law, read at `8c3f98f`
- Justice Canada's consolidated Acts and regulations, XML: https://laws-lois.justice.gc.ca
- The vacuous-proof fix: https://github.com/legalese/l4-ide/pull/1024
- Dates in `l4 prove`: https://github.com/legalese/l4-ide/pull/1089 and https://github.com/legalese/l4-ide/pull/1110

The work reported here was done in December 2026, after the funded programme ended, and builds on L4 and the methods developed under the Research Programme in Computational Law at Singapore Management University's Centre for Computational Law (January 2020 to June 2025). That earlier work's acknowledgement reads: "This research is supported by the National Research Foundation (NRF), Singapore, under its Industry Alignment Fund – Pre-Positioning Programme, as the Research Programme in Computational Law. Any opinions, findings and conclusions or recommendations expressed in this material are those of the author(s) and do not reflect the views of National Research Foundation, Singapore."
