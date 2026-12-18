# reviewing-legal-formalizations

A skill for an AI coding agent (Claude Code) that reviews someone's formalization of law or of a contract, in any notation, and re-cuts the passage in L4.

**Status, 15 December 2026: draft v0.**
It has not been reviewed by a lawyer or by the L4 maintainers, and it has not been used outside the two test rounds described below.

## What it does

Given a formalization (L4, Lean, Prolog, Catala, DMN, OpenFisca, Python, or a corpus of labelled "rules") and the passage it claims to formalize, the skill:

- names each error of interpretation or logic by class, quotes the words of the passage that show it, and says who would be treated differently on what facts;
- separates a fault from a fork, which is a place where the text allows two readings;
- writes the passage again in L4, with tests that tell the two readings apart, and checks that the L4 passes `l4 check` with every assertion satisfied.

[`references/fault-classes.md`](references/fault-classes.md) has 27 classes, such as a must-be read as a must-do, a presumption read as a duty, absence read as falsity, a period counted from the wrong event, and priority words flattened into a condition.
[`references/lineage.md`](references/lineage.md) says where the classes come from, with references.
[`SKILL.md`](SKILL.md) is the skill itself.

## Using it

Install it as a plugin from this repository's marketplace, together with the plugin it builds on:

```
/plugin marketplace add legalese/legal-formalization-resources
/plugin install l4-computational-law@legalese
/plugin install reviewing-legal-formalizations@legalese
```

The [`l4-computational-law` plugin](../../../l4-computational-law/) provides the two skills this one builds on, [`writing-l4-rules`](../../../l4-computational-law/skills/writing-l4-rules/SKILL.md) and [`encoding-a-subject`](../../../l4-computational-law/skills/encoding-a-subject/SKILL.md) (see the [root README](../../../../README.md#agent-skills-and-plugins)).
The agent loads those two skills by name.
The links inside this folder's files point into this repository's copy of that plugin, so they resolve when you read the files in a clone of the repository, and not in an installed copy.

The checker, [`assets/passes_lsp.py`](assets/passes_lsp.py), needs an `l4` binary on the path.
To check against a `main` build as well, give the path in `$L4_MAIN` or cache one under `${XDG_CACHE_HOME:-~/.cache}/l4-main/<number>/l4`; the checker never downloads one, and says so when it finds none.

## What was tested

The expectations for each case were written down before each run; the author recorded their hashes, but those records are not in this repository.
In each round a reviewer model reviewed a flawed formalization once with this skill and once with only the two L4 skills above, and a separate grader scored the reports with the two relabelled A and B.
Every flawed formalization and corpus was constructed for the test: the 120 labelled records came from a naive labelling script written for the test, with the quotes copied from two UK Acts, and the 31 flagged references are the output of a simple pattern matcher run over a UK Act, with an invented post about them.

- **Round 1.** Five passages of the UK Consumer Rights Act 2015. Of 23 expected findings, both configurations had 21 hits, 2 partial and 0 missed.
- **Round 2.** Five cases, run as seven comparisons (two of them on both Sonnet and Haiku): a refund, a community protection notice, a "subject to" qualification, a labelled corpus of 120 records and a claim about 31 "dangling" references. Of 31 expected findings per configuration, with the skill 29 hits and 2 partial, without it 30 hits and 1 partial.
- **L4.** All 22 runs that wrote L4 (10 in round 1, 12 in round 2) produced a file that passes the checker, on `main` and on a development build, with at least two assertions.
- **Testing on `main`.** In these runs reviewers with the skill checked their L4 against a `main` build more often: in 6 of 6 runs that wrote L4 in round 2 and 5 of 5 in round 1, against 1 of 6 and 3 of 5 without it. The skill tells them to.
- **Usage.** In round 2, summed over the 14 runs, 155 requests and 408,000 output tokens with the skill against 160 and 460,000 without. With one run per case, read this as no sign of extra usage, not as a saving.

So the skill has not been shown to find more faults than the two L4 skills alone.

**Limits.**
The faults were planted and fairly obvious, so both configurations reached the ceiling.
There was one run per case.
The reviewers and the graders are models of one family, so agreement among them is weak evidence.
The blinding is partial, because reports written with the skill often cite its class ids.
The records of the two rounds are not in this repository.

## Examples and sources

[`assets/examples/`](assets/examples/) has four re-cuts, each of which passes the checker on `main` 1.7.115 and 1.7.116 and on a development build, measured 15 December 2026.
They quote short extracts of the Anti-social Behaviour, Crime and Policing Act 2014 and the Consumer Rights Act 2015 (UK).
Each file says so, and carries the line "Contains public sector information licensed under the Open Government Licence v3.0."
The words were read on 15 December 2026 from the Legal Data Hunter index's copy of each consolidated Act, not from the official page, and each file says that too.
That copy shows no paragraph labels, so a label such as (a) in a quotation is the author's reading of the order.
Two of the examples need a `main` build of 109 or later.

## Where the canonical copy is

As of 15 December 2026 this folder is the only published copy of the skill.
If another copy is published, this note must be updated in the same change to say which one is canonical.

## Licence

A licence for this folder has not been chosen.
