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

## Further reading

For who is formalising law and how, see the list [legal-formalization-resources](https://github.com/legalese/legal-formalization-resources), which Legalese maintains and appears in, and the survey [Comparing formal readings of law](https://github.com/legalese/legal-formalization-resources/blob/main/surveys/comparing-formal-readings-of-law.md#9-neighbours-in-the-proof-assistant-world), whose section 9 covers the Lean projects.

For how to judge a report that a project has found errors in law, see [What to make of reported errors in law](https://claude.ai/artifact/2sbfhE8kxiNcPwjqdRVsbS), a research note from Legalese dated 21 December 2026.
It also links three listings of these projects.
