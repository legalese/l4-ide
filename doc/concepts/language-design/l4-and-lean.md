# L4 and law in Lean

How L4 relates to the projects that put law into Lean 4, and what L4 does not do.

---

## Law in Lean

Lean 4 describes itself as "an open-source programming language and proof assistant" ([lean-lang.org](https://lean-lang.org)).
In 2026 a number of projects have used it to put law into machine-checkable form.

- Lexifina, whose [global-law](https://github.com/lexifina/global-law) describes itself as "The world's law in git", publishes Lean 4 encodings such as [lean-us-law](https://github.com/lexifina/lean-us-law), which writes the federal law of the United States "in Lean 4, so that a proof checker can check what the text says about itself and find where it fails".
- Other projects have followed that approach for other countries: [lean-canadian-law](https://github.com/richardsondx/lean-canadian-law) calls itself "the Canadian version of what Lexifina did for the United States".
- The [Lean Law Map, a world atlas of law in Lean 4](https://lszoszk.github.io/lean-law-map/) catalogues these projects, and others that model executable rules or legal reasoning in Lean.

## Different jobs

The two approaches are built for different jobs.

- **Lean** is a general-purpose proof assistant.
  Its law projects range from whole corpora encoded as structured data, whose cross-references Lean's kernel checks, to Lean models of rules, such as the tax systems in [lean-tax-models](https://github.com/lexifina/lean-tax-models).
- **L4** is a typed, layout-sensitive language for executable legal rules, written to be read by lawyers.
  A rule is run on the facts of a case, and the result can come with a trace; rules can also be drawn as ladder diagrams and put into prose with `@nlg` text.
  L4 has [regulative rules](../legal-modeling/regulative-rules.md) with deadlines and consequences (`MUST … WITHIN … HENCE … LEST`) and a decision service that exposes rules as REST and MCP endpoints.

## L4's limits

- L4 does not check that an encoding says what its source says.
  A domain expert reading it against the source turns an encoding from `draft` to `reviewed`, and the `encoding-a-subject` skill of [L4 Commons](https://github.com/legalese/commons) says nothing automated substitutes for that.
- [`l4 prove`](../../tutorials/getting-started/proving-assertions.md) asks an SMT solver whether an assertion can fail; the evaluator replays each counterexample it finds.

## Judging a report of errors in law

Some of these projects announce that they have found hundreds or thousands of errors in a country's law.
Most such reports do not change anyone's legal position, and the system already has routine ways to tidy up what does.
A publisher issues a correction notice, a clean-up bill sweeps up dead references, courts and agencies read around an obvious slip, and a regulator can decline to enforce a rule that plainly misfires.

A few defects have mattered.
[Legal Zero-Days](https://arxiv.org/html/2508.10050v1) describes the 2017 Australian crisis in which sitting members of parliament were found ineligible under a citizenship clause, and New Zealand's urgent 2013 law to repair police oaths.
The work is to tell the two kinds apart before announcing anything.

The research note [What to make of reported errors in law](https://claude.ai/artifact/2sbfhE8kxiNcPwjqdRVsbS), from Legalese and dated 21 December 2026, proposes three tests.
A finding that fails any of them is a note for the drafting office at most.

1. **Consequence.** A named kind of person is treated differently on stated facts. If nobody's position changes, there is nothing to report.
2. **Not dissolved by interpretation.** No canon of construction, more specific rule, slip rule or regulator's discretion absorbs it, and no design reason explains it. Deliberate vagueness and deliberate asymmetry are not defects.
3. **The formal step earns its place.** The check finds or confirms something that a plain reading by a language model would not, and the report says which detector found it.

The note also lists twelve shapes of defect that can pass all three tests.
It marks three as the place to start:

- Numbers that cannot be meant: a minimum above its maximum, an empty date range, a figure in the wrong unit.
  [Bommarito](https://michaelbommarito.com/blog/compiling-the-law) reports a US tax regulation (26 CFR 1.6038-2(a)(3)) that applies to periods on or after 31 December 1982 and before 31 December 1963, which no date satisfies.
- A power and the appeal ground or defence that refers back to it do not match, and the person appealing is the one affected.
- Procedural deadlock: a duty nobody can fulfil, a duty with no latest day, or two bodies each waiting for the other.

It suggests not leading with tax cliffs and uneven schedules, which are policy; with dangling references where the successor is obvious, because interpretation absorbs them; with contradictions that can both be satisfied; with lists that differ for a reason; or with anything that is an artefact of the parser or the encoding.
In the Swiss figures the note cites, 51 of 365 real errors were substantive.

The twelve shapes are Legalese's analysis for discussion, not a measured ranking, and the note says that only some of them have been tried.

## Further reading

For who is formalising law and how, see the list [legal-formalization-resources](https://github.com/legalese/legal-formalization-resources), which Legalese maintains and appears in, and the survey [Comparing formal readings of law](https://github.com/legalese/legal-formalization-resources/blob/main/surveys/comparing-formal-readings-of-law.md#9-neighbours-in-the-proof-assistant-world), whose section 9 covers the Lean projects.

The research note has the timeline, the Swiss project's figures and the sources behind the section above, and links three listings of these projects.
