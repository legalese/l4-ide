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
- **Interactive visualizations** — Ladder diagrams of decisions and state graphs of obligations in the editor, and evaluation traces as GraphViz diagrams
- **Audit-grade explainability** — Any evaluation can return a trace you can follow from the top-level question down to the deciding condition
- **Natural-language text** — `@nlg` wording lets a rule be put into prose, one wording per language (`l4 nlg`)
- **Test suites** — Golden-file tests and assertions
- **Solver checks** — `l4 verify` looks for unsatisfiable rules and dead branches, `l4 prove` asks an SMT solver whether an assertion can fail, and `l4 coverage` lists every combination of conditions a decision has
- **Exports** — DMN, BPMN, OpenFisca, Blawx, Catala, docassemble and yscript (`l4 export --help` lists the formats)
- **Generated schemas** — OpenAPI 3.0 specs and JSON schemas for integration

## Getting Started

- **Install the VS Code extension:** [L4 Rules-as-code on the Marketplace](https://marketplace.visualstudio.com/items?itemName=Legalese.l4-vscode)
- **Try the web editor:** <https://play.legalese.com/>
- **Encode a law or a contract:** [Encoding an Act or a Contract From Scratch](#encoding-an-act-or-a-contract-from-scratch) — prerequisites, and where to get an `l4` binary without building one
- **Browse encoded law:** [L4 Commons](#l4-commons) — a public corpus of L4 encodings of existing legal text
- **Learn L4:** [Foundation Course](https://legalese.com/l4/courses/foundation) — no prior programming experience required
- **Deploy your L4 projects to Legalese Cloud:** [Deploy your rules](https://legalese.com/l4/tutorials/deploying-rules/exporting-rules-for-deployment) — publish rules as APIs that apps and AI agents can call
- **Full documentation:** [legalese.com/l4](https://legalese.com/l4)

## Encoding an Act or a Contract From Scratch

This is the "I have a statute and I want it in L4" path. **The encoding is written by you and an AI coding assistant working together** — there is no script that reads a PDF and emits L4, and this repository does not pretend otherwise. What the repository provides is the language, the checker that tells you the moment you have written something it cannot mean, and — once an encoding exists — a pipeline that carries it out to every projection with a receipt for each one.

### What you need before you start

| #   | prerequisite                                                                 | why                                                                                                                                      |
| --- | ---------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | An `l4` binary                                                               | Every claim you make about the encoding is `l4 check` and `l4 run` telling you so. Without one you are writing text nobody has verified. |
| 2   | [Claude Code](https://claude.com/claude-code) and a clone of this repository | The authoring skills live in `.claude/skills/` and load automatically when Claude Code starts in the clone. Nothing to install.          |
| 3   | The source text                                                              | The statute, regulation or contract, fetched from its authoritative source. Encode from the fetched text, never from memory.             |

Items 4 and 5 — Node.js ≥ 24 and GraphViz (`dot`) — are for the **pipeline**, and you do not need them on day one. They matter once the encoding exists and you want the projections and diagrams. **Claude Code can install any of these for you**; ask it to, rather than working through a toolchain by hand.

### Getting an `l4`: download it

The shortest route, and the one to try first — no Haskell toolchain, no compile:

**[github.com/legalese/prereleases/releases](https://github.com/legalese/prereleases/releases)**

These are standalone `l4` + `jl4-lsp` builds cut from this repository's `unstable` branch. Each archive extracts to a directory containing `l4`, `jl4-lsp`, a `libraries/` copy of the L4 standard library, and a `BUILD-INFO.txt` recording the exact commit it was built from. Every release body carries a copy-paste download, checksum and extract recipe for the three platforms built — `linux-x64`, `darwin-arm64`, `win32-x64`.

Prefer these over the stable line while `unstable` is far ahead of `main`.
At 2026-12-17 it is 4,642 commits ahead (`git rev-list --count origin/main..origin/unstable` measures it).
The stable line is released from `main`, as the VS Code extension: this repository's [releases page](https://github.com/legalese/l4-ide/releases) carries it under tags named `l4-ide-build-<n>`, with platform builds that bundle `l4` and `jl4-lsp`.

Two things to know, because neither is obvious and both bite:

- **The shelf is cut by hand, so it can lag `unstable`.** Publishing is an outward-facing act with no cron behind it. Compare the `commit` line in the release body against the `git log` of your checkout; if the gap matters for what you are encoding, ask for a fresh cut, or build from source.
- **Never point an older binary at a newer standard library.** If the binary predates a prelude annotation your checkout has, the prelude fails to parse and you get a cascade of `could not find a definition` errors that read like a broken encoding and are nothing of the kind. Leave `JL4_LIBRARY_PATH` **unset** and the binary uses its own embedded stdlib, which matches it by construction. Only pin that variable when the binary and the tree are the same commit.

### Getting an `l4`: build it

If you need a binary at your checkout's exact commit, build it:

```bash
cabal build all
export L4=$(cabal list-bin l4)
```

**Requirements:** GHC 9.10.2, Cabal 3.10+. Nix users get a ready environment with `nix-shell nix/shell.nix`, which is the least painful version of this by some distance. Installing a Haskell toolchain from scratch is nobody's idea of a good afternoon — take the download route unless the commit gap genuinely matters.

### The workflow

Start Claude Code in the clone and describe what you want:

```bash
claude

> Here is the Act, at <url>. Encode Part 3 in L4, in the house style,
> with test assertions for each of the worked examples in the schedule.
```

Two skills load on a request of that shape. **`encoding-a-subject`** is the workflow around the L4: a brief that pins scope and deliverables, a coverage table listing every provision before any is encoded, the shared nouns before the rules, tests taken from the source rather than from the code, a self-check that reads diagnostics rather than exit codes (an `l4` built before legalese/l4-ide#518 exits 0 on a failed `#ASSERT`), an independent test pass, and filing the result in [legalese/commons](https://github.com/legalese/commons). **`writing-l4-rules`** carries the language: the house style, the builtin libraries, eleven reference notes on recurring source patterns — definitions and scope, conditions, quantities, dates, duties and powers, presumptions, discretion, text that is not a rule — and the traps a general-purpose model gets wrong unaided.

From there it is the ordinary loop: draft a provision, `l4 check` it, add `#EVAL` assertions for the examples the source itself gives you, run them, and move on. Encode the source's own worked examples first — they are the only tests whose expected answers you did not invent.

### When the encoding exists, the pipeline picks it up

Only once there is an encoding does `etc/go/go.sh` become useful, and this is the right order: the pipeline **validates and projects an encoding**, it does not produce one.
The pipeline is Legalese's private repository `legalese/l4-pipeline`; with access, clone it into `etc/go/` of this checkout, which ignores that directory.
Register your body of law as a subject, and every later stage is scoped to it:

```bash
etc/go/go.sh new-subject sg-tax \
  --citation "Income Tax Act 1947" \
  --source-url "https://sso.agc.gov.sg/Act/ITA1947"

etc/go/go.sh doctor --subject sg-tax     # what will run, and what will not, before spending time
etc/go/go.sh plan   --subject sg-tax     # the declared stages, in order, executing nothing
```

Then, in Claude Code, the whole thing is one line — the name of the law, followed by `go`:

```
> Singapore Income Tax Act: go
```

That phrasing is the trigger for the `running-the-l4-pipeline` skill, which dispatches the driver and supplies the judgements no script can make. It carries the encoding through provenance capture, an amendment sweep, ambiguity forks, an adversarial gate, tests, and out to the projections — stopping at a human gate before anything outward-facing, and writing a hash-chained receipt for every stage. See [reviewing encoded law](doc/concepts/reviewing/reviewing-encoded-law.md) for what that run asks of you and what it hands back.

## L4 Commons

[L4 Commons](https://github.com/legalese/commons) is a public corpus of L4 encodings of existing legal text: statutes, regulations and standard-form contracts.
Each entry carries citations back to its source, scenario tests, and a register of the places where the text can reasonably be read two ways.
At 17 December 2026 it holds 1,216 subjects with at least one L4 encoding, across 16 jurisdiction codes (the EU counts as one), plus contract forms and comparative, doctrinal and religious-law subjects.
That is counted as its README counts: a subject is a directory holding `subject.json`, and it counts once it has an `.l4` file under `encodings/`.
None is yet marked reviewed by a domain expert.
The encodings and tooling are licensed [Apache-2.0](https://github.com/legalese/commons/blob/main/LICENSE), and the legal text each one quotes carries its own terms, recorded per subject.

This repository uses Commons in two ways.
The `encoding-a-subject` skill files its results there.
And `jl4/examples/canon/` holds a pinned mirror of selected Commons subjects, which this repository's tests treat as part of its regression corpus: `etc/canon-pin.json` records which Commons commit the mirror copies, and `etc/sync-canon.mjs` checks and updates it.
The directory keeps the old name: the repository was called `canon` until October 2026.

## Repository Layout

**Haskell (Cabal):**

| Package                             | Purpose                                                  |
| ----------------------------------- | -------------------------------------------------------- |
| [jl4-core](jl4-core/)               | Core language (parser, typechecker, evaluator)           |
| [jl4](jl4/)                         | CLI tool and JSON schema generator                       |
| [jl4-lsp](jl4-lsp/)                 | Language Server Protocol for IDE support                 |
| [jl4-repl](jl4-repl/)               | Interactive REPL                                         |
| [jl4-service](jl4-service/)         | REST API for decision evaluation                         |
| [jl4-websessions](jl4-websessions/) | Session persistence service                              |
| [jl4-query-plan](jl4-query-plan/)   | Query planning utilities                                 |
| [jl4-wasm](jl4-wasm/)               | WebAssembly build of L4 for browser/Node.js              |
| [jl4-mlir](jl4-mlir/)               | MLIR/WASM compiler backend: L4 → `.wasm` decision binary |
| [jl4-proleg](jl4-proleg/)           | Two-way transpiler between canonical PROLEG and L4       |

**TypeScript (npm workspaces + Turborepo):**

| Package                             | Purpose                                    |
| ----------------------------------- | ------------------------------------------ |
| [ts-apps/vscode](ts-apps/vscode/)   | VS Code extension                          |
| [ts-apps/jl4-web](ts-apps/jl4-web/) | Web-based editor (Svelte)                  |
| [ts-shared](ts-shared/)             | Shared libraries (RPC client, visualizers) |

**Documentation:** The language reference, tutorials, courses, and concept guides are published at [legalese.com/l4](https://legalese.com/l4); their source is in [doc/](doc/).

## VS Code Extension

Provides syntax highlighting, type checking, inline evaluation, ladder-diagram and state-graph views of rules, `@export` previews, deployment management, a built-in Legalese AI chat tab, and an automatically-registered local MCP server for any AI agent that speaks the protocol (Copilot, Claude Code, Cursor, ...). Connects to [Legalese Cloud](https://legalese.cloud) or a self-hosted `jl4-service` instance. See [ts-apps/vscode/README.md](ts-apps/vscode/README.md).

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
  L4 has regulative rules with deadlines and consequences (`MUST … WITHIN … HENCE … LEST`), a decision service that exposes rules as REST and MCP endpoints, and exports to other notations.

L4's own limits are these.
L4 does not check that an encoding says what its source says: a domain expert reading it against the source turns an encoding from `draft` to `reviewed`, and the `encoding-a-subject` skill says nothing automated substitutes for that.
And `l4 prove` asks an SMT solver (z3, then cvc5), whose answer is what proves; the evaluator replays each counterexample and spot-checks each proof.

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

- The blog is a series of ten draft posts, [blog/posts/](blog/posts/) (index: [blog/README.md](blog/README.md)).
  Each post's front matter says `status: draft`, and each opens by saying it is a draft.
- The papers in preparation are a faceted series about L4, each facet aimed at a different venue, [paper/](paper/) (index: [paper/README.md](paper/README.md)).
  They are work in progress.

**Related thinking.**
Michael Bommarito has written two posts on what it takes to put statutes into executable form:
[what it would mean to compile the law](https://michaelbommarito.com/blog/compiling-the-law/) (7 December 2026) sets out five levels of putting law into a computer, from official source text (his Level 0) to disputed facts, judgment and legal weight (his Level 4), and [what compiling the law actually looks like](https://michaelbommarito.com/blog/what-compiling-the-law-actually-looks-like/) (11 December 2026) is a worked report on compiling Titles 1 to 5 of the US Code.
His "Level 4" and the L4 language share only a name.

## Community

- **[Discord](https://discord.gg/Q7a7NSEdNy)** — chat with the community
- **[GitHub Issues](https://github.com/smucclaw/l4-ide/issues)** — report bugs, request features (this project's issues are filed in `smucclaw/l4-ide`; see [AGENTS.md](AGENTS.md#1-repositories-branches-and-releases))
- **[Legalese](https://legalese.com)** — professional implementation services

L4 is published under the [Apache-2.0 License](LICENSE).
