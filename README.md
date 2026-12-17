![L4 Logo](doc/l4.svg)

# L4 with IDE

**L4** is a domain-specific programming language for law by [Legalese](https://legalese.com). It formalizes legal rules and contracts as executable specifications, bringing software engineering rigor to legal drafting and analysis.

This repository contains the L4 compiler, IDE tooling (VS Code extension, LSP, REPL, web editor), and a decision service that exposes L4 rules as REST APIs and MCP tools.

- [Design principles](https://legalese.com/l4/concepts/language-design/principles) — the principles behind L4's design and the style of writing that follows from them
- [Reading like the law](https://legalese.com/l4/concepts/language-design/linguistic-syntax) — how L4 borrows from natural language so that rules read like legal text
- [Definitions and duties](https://legalese.com/l4/concepts/legal-modeling/constitutive-vs-regulative) — constitutive and regulative rules, kept apart in the type system
- [Exceptions and defaults](https://legalese.com/l4/concepts/legal-modeling/default-reasoning) — a general rule followed by exceptions, the law's most common shape
- [How obligations unfold](https://legalese.com/l4/concepts/legal-modeling/regulative-rules) — who must, may or must not do what, by when, and what follows
- [Types as legal categories](https://legalese.com/l4/concepts/type-system/algebraic-types) — why algebraic data types fit legal structure
- [Exhaustiveness](https://legalese.com/l4/concepts/type-system/exhaustiveness) — every case of a determination handled
- [Type theory](https://legalese.com/l4/concepts/type-system/type-theory) — the formal foundations of L4's type system

## What You Get From a Single L4 File

- **REST APIs** — Expose functions as HTTP endpoints with `@export` annotations
- **AI tool integration** — MCP server for Claude, Cursor, and VS Code Copilot; WebMCP for in-browser agents
- **Interactive visualizations** — Ladder diagrams of decisions in the editor, and evaluation traces as GraphViz diagrams
- **Audit-grade explainability** — Any evaluation can return a trace you can follow from the top-level question down to the deciding condition
- **Natural-language text** — `@nlg` wording lets a rule be put into prose, one wording per language (`l4 nlg`)
- **Test suites** — Golden-file tests and assertions
- **Solver checks** — `l4 verify` looks for unsatisfiable rules and dead branches, `l4 prove` asks an SMT solver whether an assertion can fail, and `l4 coverage` lists every combination of conditions a decision has
- **Generated schemas** — OpenAPI 3.0 specs and JSON schemas for integration

## Getting Started

- **Install the VS Code extension:** [L4 Rules-as-code on the Marketplace](https://marketplace.visualstudio.com/items?itemName=Legalese.l4-vscode)
- **Try the web editor:** <https://play.legalese.com/>
- **Get the `l4` command line:** the VS Code extension's **L4: Install L4 CLI** command puts the `l4` that ships with it on your `PATH`
- **Browse encoded law:** [L4 Commons](#l4-commons) — a public corpus of L4 encodings of existing legal text
- **Learn L4:** [Foundation Course](https://legalese.com/l4/courses/foundation) — no prior programming experience required
- **Deploy your L4 projects to Legalese Cloud:** [Deploy your rules](https://legalese.com/l4/tutorials/deploying-rules/exporting-rules-for-deployment) — publish rules as APIs that apps and AI agents can call
- **Full documentation:** [legalese.com/l4](https://legalese.com/l4)

## Releases

This is the stable line.
Stable builds are the VS Code extension, released from `main` under tags named `l4-ide-build-<n>` on this repository's [releases page](https://github.com/legalese/l4-ide/releases).
Platform builds bundle `l4` and `jl4-lsp`, and the same page carries a `jl4-service` binary for Linux x64 and the Claude Code plugin.
Newer work lands first on the `unstable` branch.
Standalone `l4` and `jl4-lsp` archives for Linux x64, macOS Apple Silicon and Windows x64 are built from `unstable`, not from `main`, and published on the [prereleases shelf](https://github.com/legalese/prereleases/releases); they can have features that this branch does not.

## Writing Rules With an AI Coding Assistant

The `writing-l4-rules` skill teaches Claude Code the language: how to write rules, check them with `l4 check` and run them with `l4 run`.
It is the only skill in this repository.
It lives in `plugins/l4-computational-law/` and installs as a Claude Code plugin, as that folder's [README](plugins/l4-computational-law/README.md) explains, and `.claude/skills/` links to it, so it also loads when Claude Code starts in a clone of this repository.
The workflow for encoding a whole Act, regulation or contract is the `encoding-a-subject` skill, which comes with Commons, below.

## L4 Commons

[L4 Commons](https://github.com/legalese/commons) is a public corpus of L4 encodings of existing legal text: statutes, regulations and standard-form contracts.
Each entry carries citations back to its source, scenario tests, and a register of the places where the text can reasonably be read two ways.
At 17 December 2026 it holds 1,216 subjects with at least one L4 encoding, across 16 jurisdiction codes (the EU counts as one), plus contract forms and comparative, doctrinal and religious-law subjects.
That is counted as its README counts: a subject is a directory holding `subject.json`, and it counts once it has an `.l4` file under `encodings/`.
None is yet marked reviewed by a domain expert.
The encodings and tooling are licensed [Apache-2.0](https://github.com/legalese/commons/blob/main/LICENSE), and the legal text each one quotes carries its own terms, recorded per subject.
Commons checks its encodings with the newest main release of `l4`, the one in the current VS Code extension, and its `encoding-a-subject` skill is the workflow for contributing one.

## Repository Layout

**Haskell (Cabal):**

| Package                           | Purpose                                                  |
| --------------------------------- | -------------------------------------------------------- |
| [jl4-core](jl4-core/)             | Core language (parser, typechecker, evaluator)           |
| [jl4](jl4/)                       | CLI tool and JSON schema generator                       |
| [jl4-lsp](jl4-lsp/)               | Language Server Protocol for IDE support                 |
| [jl4-repl](jl4-repl/)             | Interactive REPL                                         |
| [jl4-service](jl4-service/)       | REST API for decision evaluation                         |
| [jl4-query-plan](jl4-query-plan/) | Query planning utilities                                 |
| [jl4-wasm](jl4-wasm/)             | WebAssembly build of L4 for browser/Node.js              |
| [jl4-mlir](jl4-mlir/)             | MLIR/WASM compiler backend: L4 → `.wasm` decision binary |

**TypeScript (npm workspaces + Turborepo):**

| Package                             | Purpose                                    |
| ----------------------------------- | ------------------------------------------ |
| [ts-apps/vscode](ts-apps/vscode/)   | VS Code extension                          |
| [ts-apps/jl4-web](ts-apps/jl4-web/) | Web-based editor (Svelte)                  |
| [ts-shared](ts-shared/)             | Shared libraries (RPC client, visualizers) |

**Documentation:** The language reference, tutorials, courses, and concept guides are published at [legalese.com/l4](https://legalese.com/l4); their source is in [doc/](doc/).

## VS Code Extension

Provides syntax highlighting, type checking, inline evaluation, ladder-diagram views of rules, `@export` previews, deployment management, a built-in Legalese AI chat tab, and an automatically-registered local MCP server for any AI agent that speaks the protocol (Copilot, Claude Code, Cursor, ...). Connects to [Legalese Cloud](https://legalese.cloud) or a self-hosted `jl4-service` instance. See [ts-apps/vscode/README.md](ts-apps/vscode/README.md).

## Building From Source

```bash
cabal build all          # Haskell
npm ci && npm run build  # TypeScript
```

See [AGENTS.md](AGENTS.md) for repository conventions and workflow, and [dev-start.sh](dev-start.sh) for running services locally.

**Requirements:** GHC 9.10.2, Cabal 3.10+, Node.js ≥ 24, and GraphViz (`dot`). Nix users can run `nix-shell nix/shell.nix` for a ready environment.

## The REPL

An interactive Read-Eval-Print Loop for exploring L4 code:

```bash
cabal run jl4-repl -- path/to/file.l4
```

The REPL provides live evaluation, module reloading (`:load`, `:reload`), query planning (`:decides`, `:queryplan`), and trace output (`:trace`, `:traceascii`, `:tracefile`). See [jl4-repl/README.md](jl4-repl/README.md) for the full command list.

## Trace Visualization

The CLI, the REPL and the decision service can each render an L4 evaluation as a GraphViz diagram.
`l4 trace` renders the trace of each `#EVALTRACE` directive in a file:

- **CLI:** `l4 trace myfile.l4 > trace.dot`, then `dot -Tsvg trace.dot > trace.svg` (or `l4 trace myfile.l4 --format svg -o out/` to generate SVG files directly)
- **REPL:** `:trace <expression>`, or `:tracefile traces/session` to capture numbered `.dot` files
- **Decision Service:** `POST /deployments/{id}/functions/{fn}/evaluation?trace=full&graphviz=true`

Install GraphViz with `brew install graphviz` or `apt-get install graphviz` to render PNG/SVG outputs.

## Application Libraries

L4 ships with foundational libraries for building legal and commercial applications:

- [Jurisdiction](https://legalese.com/l4/reference/libraries/jurisdiction) — ISO 3166 country codes, US states, Canadian provinces, EU
- [Currency](https://legalese.com/l4/reference/libraries/currency) — ISO 4217 currency codes with integer minor-unit storage
- [Legal Persons](https://legalese.com/l4/reference/libraries/legal-persons) — individuals, corporations, partnerships, LLCs, trusts
- [Holdings](https://legalese.com/l4/reference/libraries/holdings) — debt and equity ownership: cap tables, vesting, convertible notes and SAFEs, liquidation preferences

## How L4 Compares With Law in Lean

Lean 4 describes itself as "an open-source programming language and proof assistant" ([lean-lang.org](https://lean-lang.org)).
In 2026 a number of projects have used it to put law into machine-checkable form.
Lexifina, whose [global-law](https://github.com/lexifina/global-law) describes itself as "The world's law in git", publishes Lean 4 encodings such as [lean-us-law](https://github.com/lexifina/lean-us-law), which writes the federal law of the United States "in Lean 4, so that a proof checker can check what the text says about itself and find where it fails".
Other projects have followed that approach for other countries: [lean-canadian-law](https://github.com/richardsondx/lean-canadian-law) calls itself "the Canadian version of what Lexifina did for the United States".
The independent [Lean Law Map, a world atlas of law in Lean 4](https://lszoszk.github.io/lean-law-map/) catalogues these projects, and others that model executable rules or legal reasoning in Lean.

The two approaches are built for different jobs.

- **Lean** is a general-purpose proof assistant.
  Its law projects range from whole corpora encoded as structured data, whose cross-references Lean's kernel checks, to Lean models of rules, such as the tax systems in [lean-tax-models](https://github.com/lexifina/lean-tax-models).
- **L4** is a typed, layout-sensitive language for executable legal rules, written to be read by lawyers.
  A rule is run on the facts of a case, and the result can come with a trace; rules can also be drawn as ladder diagrams and put into prose with `@nlg` text.
  L4 has regulative rules with deadlines and consequences (`MUST … WITHIN … HENCE … LEST`) and a decision service that exposes rules as REST and MCP endpoints.

L4's own limits are these.
L4 does not check that an encoding says what its source says: a domain expert reading it against the source turns an encoding from `draft` to `reviewed`, and Commons' `encoding-a-subject` skill says nothing automated substitutes for that.
And `l4 prove` asks an SMT solver whether an assertion can fail; the evaluator replays each counterexample it finds.

For who is formalising law and how, see the list [legal-formalization-resources](https://github.com/legalese/legal-formalization-resources), which Legalese maintains and appears in, and the survey [Comparing formal readings of law](https://github.com/legalese/legal-formalization-resources/blob/main/surveys/comparing-formal-readings-of-law.md#9-neighbours-in-the-proof-assistant-world), whose section 9 covers the Lean projects.

## Real-World Impact

L4 has been piloted with organizations in both public and private sectors:

- **Government regulatory compliance** — encoded secondary legislation to auto-generate citizen-facing web wizards; formal verification discovered a double-bind where contradictory clauses required and prohibited the same action.
- **Insurance policy analysis** — formalized contracts from major global providers, uncovering payout-formula ambiguities linked to significant claims leakage.
- **Legislative drafting** — working with government drafting offices on rules-as-code initiatives.
- **Commercial agreements** — transformed complex fee schedules and payment terms into L4, served via REST for enterprise integration.

## Background Reading

**Published papers.**
All are in SMU's Institutional Knowledge repository (InK):

- Meng Weng Wong, "Rules as code: Seven levels of digitisation", 2020; a report, not a peer-reviewed paper. [SMU InK](https://ink.library.smu.edu.sg/sol_research/3093)
- Guido Governatori and Meng Weng Wong, "Defeasible semantics for L4", 2023. [SMU InK](https://ink.library.smu.edu.sg/cclaw/5)
- Seng Joe Watt, Oliver Goodenough and Meng Weng Wong, "Deontics and time in contracts: An executable semantics for the L4 DSL", JURIX 2023. [SMU InK](https://ink.library.smu.edu.sg/sol_research/4367)
- Avishkar Mahajan, Martin Strecker, Seng Joe Watt and Meng Weng Wong, "Compliance through model checking", WAICOM 2022. [SMU InK](https://ink.library.smu.edu.sg/cclaw/3)
- How Khang Lim, Avishkar Mahajan, Martin Strecker and Meng Weng Wong, "Automating defeasible reasoning in law with answer set programming", 2022. [SMU InK](https://ink.library.smu.edu.sg/cclaw/1)
- Avishkar Mahajan, Martin Strecker and Meng Weng Wong, "User guided abductive proof generation for answer set programming queries", 2022. [SMU InK](https://ink.library.smu.edu.sg/sol_research/3995)
- Aarne Ranta, Inari Listenmaa, Jerrold Soh and Meng Weng Wong, "An end-to-end pipeline from law text to logical formulas", 2022. [SMU InK](https://ink.library.smu.edu.sg/sol_research/4041)
- Inari Listenmaa, Maryam Hanafiah, Regina Cheong and Andreas Källberg, "Towards CNL-based verbalization of computational contracts", 2021. [SMU InK](https://ink.library.smu.edu.sg/cclaw/2)

The [Centre for Computational Law collection (2022-2025) on InK](https://ink.library.smu.edu.sg/cclaw/) lists more, including work that is not about L4.

**Drafts.**
The posts and papers below are drafts, and neither series is published.
Both live on the `unstable` branch, not on `main`.

- The blog is a series of ten draft posts, [blog/posts/](https://github.com/legalese/l4-ide/tree/unstable/blog/posts) (index: [blog/README.md](https://github.com/legalese/l4-ide/blob/unstable/blog/README.md)).
  Each post's front matter says `status: draft`, and each opens by saying it is a draft.
- The papers in preparation are a faceted series about L4, each facet aimed at a different venue, [paper/](https://github.com/legalese/l4-ide/tree/unstable/paper) (index: [paper/README.md](https://github.com/legalese/l4-ide/blob/unstable/paper/README.md)).
  They are work in progress.

**Related thinking.**
Michael Bommarito has written two posts on what it takes to put statutes into executable form:
[what it would mean to compile the law](https://michaelbommarito.com/blog/compiling-the-law/) (7 December 2026) sets out five levels of putting law into a computer, from official source text (his Level 0) to disputed facts, judgment and legal weight (his Level 4), and [what compiling the law actually looks like](https://michaelbommarito.com/blog/what-compiling-the-law-actually-looks-like/) (11 December 2026) is a worked report on compiling Titles 1 to 5 of the US Code.
His "Level 4" and the L4 language share only a name.

## Community

- **[Discord](https://discord.gg/Q7a7NSEdNy)** — chat with the community
- **[GitHub Issues](https://github.com/smucclaw/l4-ide/issues)** — report bugs, request features (this project's issues are filed in `smucclaw/l4-ide`)
- **[Legalese](https://legalese.com)** — professional implementation services

L4 is published under the [Apache-2.0 License](LICENSE).
