---
name: reviewing-legal-formalizations
description: Reviews a formalization of law or a contract, in any notation (L4, Lean, Prolog, Catala, DMN, OpenFisca, Python, labelled "rules"), for errors of interpretation and logic. It names each fault by class with the words that show it, says who would be treated differently, and re-cuts the passage as L4 that passes `l4 check` (the language server's checks) with tests that tell the two readings apart. Use whenever someone shows a "rules as code" encoding, a labelled legal corpus, a checker's output or a claim that a law has been formalized; asks whether an encoding is faithful or what is wrong with how a passage was modelled; or asks for a sentence of statute or contract to be redone properly in L4, even if the word review is never used.
---

# Reviewing legal formalizations

People have been putting statute into logic since the 1980s, and the same mistakes keep coming back: a "must" that addresses no one given an invented actor, a presumption turned into a fact, a missing fact read as a false one, a period counted from the wrong day.
This skill is the reviewer's side of that: how to see those faults in someone else's formalization, say exactly what is wrong, and write the passage again in L4 so that the fault is easier to see.

It sits on top of two other skills and does not repeat them.

- [`writing-l4-rules`](../../../l4-computational-law/skills/writing-l4-rules/SKILL.md) teaches the language, and its [phrasebook](../../../l4-computational-law/skills/writing-l4-rules/references/source-patterns.md) is keyed on what the source text says.
  Read it when you need a shape.
- [`encoding-a-subject`](../../../l4-computational-law/skills/encoding-a-subject/SKILL.md) is the workflow for encoding a whole body of law and filing it in commons.
  This skill reviews a smaller unit: a passage, a rule, a labelled corpus, a project's claim.

A defect in the law itself is a different job.
If the source sentence looks self-contradictory, report it as a **candidate**, separate from any fault in the formalization, and say which text you read it from.

## The stance

The habits below respond to failures the field has already met; [references/lineage.md](references/lineage.md) lists many of them.

1. **Read the source before the formalization.** A reviewer who reads the encoding first inherits its reading, and then agrees with it for the same reason it is wrong.
2. **Say what a sentence does before saying how to encode it.** The same word does different jobs: a "must" can impose a duty, state a condition, or fix a state of affairs; a "may" can be an eligibility, a permission or a power.
3. **Quote both sides of every claimed fault, and name who is treated differently.** A fault nobody can fall into is a curiosity, not a finding.
4. **Separate an error from a fork.** Where the text allows two readings and the formalization took one without saying so, record both readings and the case that tells them apart. Do not pick one for the author and do not call the other wrong.
5. **Do not take fluency for evidence.** A rule that reads well, a theorem that checks, tests that pass, or a second model that agrees each show something. Say what.
6. **Let the encoding say "the text does not decide this".** An absent fact, an open standard and a norm with no addressee each need an answer that is not a default.
7. **Say what you did not check.**

## The loop

[references/recutting.md](references/recutting.md) has the steps and four worked reviews.
In outline:

1. Segment the source into sentences that do a job, and say what each does.
2. Read the formalization back into English without the source beside you.
3. Set the two side by side, and name each difference with a class from [references/fault-classes.md](references/fault-classes.md).
4. Choose the L4 shape from the job, not from the word.
5. Write nouns first, put each quality on the thing the words attach it to, and keep the source's words and `@ref` in the rules.
6. Write a discriminating example for each fault and each fork.
7. Check the file (below), and break one assertion on purpose to see the check go red.

The examples in `assets/examples/` show shapes. Take every fact, number and rule from the passage under review, not from an example: the example files quote only the sentences they were written for.

## What passing means

**"Passes the language server" means: `l4 check` reports `ok`, no Error and no Warning diagnostic, and with tests, every `#ASSERT` satisfied and none refused.**
`l4 check` runs the same checks as `jl4-lsp`, but its `ok` is true and its exit code is 0 for a file that carries Warning diagnostics (a non-exhaustive `CONSIDER`, a deprecated `ASSUME`).
So neither `ok` nor the exit code is the question; the diagnostics are.
Run the checker in this skill:

```sh
python3 -I assets/passes_lsp.py --run --main FILE.l4
```

- It prints `PASS` or `FAIL` for each file with the counts, and lists up to six Error or Warning diagnostics with their codes.
- `--run` also runs the file and counts assertions satisfied, failed and refused. It fails a file whose run reports a different number of results from the number of `#ASSERT` lines the file has, so a build that prints nothing for them cannot pass.
- `--main` also checks the file with a build of the `main` track, fails the file if either build fails it, and says `READS DIFFERENTLY ON MAIN` if one build passes it and the other does not. It uses the newest cached build; set `L4_MAIN` to test an older one, and say which build you used. It needs a main build in `$L4_MAIN` or cached under `${XDG_CACHE_HOME:-~/.cache}/l4-main/<number>/l4` (the `encoding-a-subject` skill's `fetch-main-l4.sh` puts one there). With none, it says the target is unchecked and exits 2; never report a file as passing on `main` without it.
- `python3 -I assets/passes_lsp.py --selftest` shows that it fails on a type error, on a warning, and on a failed assertion.

The target dialect is `main` unless the brief says `unstable` ([writing-l4-rules, step 0](../../../l4-computational-law/skills/writing-l4-rules/SKILL.md)); say which you checked.
If no `l4` is installed, say so and do not claim that the re-cut passes.
Run a module to completion with `check.sh` of the `encoding-a-subject` skill before calling a whole encoding done: this checker is for a passage.

Two limits.
It does not see a different `#TRACE` outcome between the two tracks, and a passing run shows that the file is well formed and says what its assertions say, not that the assertions are right.
That is what the discriminating examples and a second reading are for.

Keep the re-cut to constructs the brief allows.
`ASSUME` is deprecated, so the examples here use rule `GIVEN` only.

## Two kinds of finding

- **A fault in the formalization.** Report it by class, with the quoted words, who is treated differently, and the re-cut.
- **A candidate fault in the law.** The sentences disagree with each other, or a cross-reference points nowhere.
  Report it separately, name the text you read it from, and say whether that text was an official page or a consolidated copy.
  Several things that look like faults in the law turn out to be a consolidation's error, or a reason the drafting is deliberate; look for that before reporting.

## Reviewing a whole project or labelled corpus

When the object is a corpus (many rules, each with a label) and not a passage:

- **Sample, and say how.** Fix the sampling rule before reading, stratify on cheap text features, keep the reader blind to those features, and report the size of each stratum and sample. A count from a sample is an estimate; say so.
- **Judge the quoted words, not the label.** Ask, for a rule labelled a duty, whether the quoted words alone name a party, an act and a consequence ([fault-classes.md](references/fault-classes.md), F1 and M1); and how often the quote is too short to carry the force the label claims.
- **State what each unit does.** Structure, decisions and arithmetic, or obligations over time, from the published files and not from the description ([M4](references/fault-classes.md#m4-counts-that-claim-coverage)).
- **Name the same-family problem.** Say which model family drafted and which judged ([M6](references/fault-classes.md#m6-a-reviewer-from-the-same-family)).

## Before you publish a review

A review of a living project's work is addressed to its authors first.
Describe faults by class, with statute extracts or constructed examples, unless the user asks you to name the project, and follow the [responsible disclosure notes](https://github.com/legalese/legal-formalization-resources#responsible-disclosure-for-legal-bug-hunts) where a fault is in a law and not in a formalization.
Findings from a private reading do not go into a public skill, issue or page without the word of the person you are working for.

## The report

```text
Passage: <citation, and the words reviewed>
Source read from: <official page or consolidated copy, and when>
What the sentences do: <one phrase each>

Faults in the formalization
- <class id> <name>: "<quoted words from the source>" against "<quoted words from the formalization>".
  Who is treated differently: <...>
Forks (readings the text allows)
- <reading A> / <reading B>; taken: <...>; the case that tells them apart: <...>
Candidate faults in the law (if any)
- <...>, read from <text>

Re-cut (L4, target <main|unstable>)
<code block, or the path of the file>
Check: python3 -I assets/passes_lsp.py --run --main <file> -> <the output line>
Not checked: <list>
```

## What is in this skill

- [references/fault-classes.md](references/fault-classes.md): the classes of fault, each with its tell, who is affected, and the L4 shape.
- [references/recutting.md](references/recutting.md): the steps for re-cutting a passage, and four worked reviews.
- [references/lineage.md](references/lineage.md): what the field has already run into, with the references.
- [assets/passes_lsp.py](assets/passes_lsp.py): the checker.
- [assets/examples/](assets/examples/): the four re-cuts, each a file that passes the checker on `main` (builds 1.7.115 and 1.7.116, measured 2026-12-15) and on a development build of `l4`.
