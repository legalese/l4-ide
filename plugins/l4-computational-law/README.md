# L4 Computational Law Plugin for Claude Code

L4 is a programming language and neuro-symbolic tool set for law. Write contracts, legislation and regulations as rules that a computer can check, run, solve and explain.

This Claude Code plugin teaches Claude to write L4 rules and deploy them as live REST APIs, MCP tools, and WebMCP agents via [Legalese Cloud](https://legalese.cloud).

## Features

- **L4 authoring skill** — expert guidance for formalising legal text as typed decision functions and regulative rules (`MUST` / `MAY` / `SHANT` / `DO`, with deadlines, `HENCE` / `LEST` consequences, and `BREACH` semantics).
- **Review skill** — `reviewing-legal-formalizations` reviews a formalization of law or a contract in any notation (L4, Lean, Prolog, Catala, DMN, Python, labelled rules), names each fault by class with the words that show it, and re-cuts the passage in L4 with tests that tell the readings apart.
- **Deploy to Legalese Cloud** — annotate functions with `@export` and `@desc`, deploy from the VS Code extension's Deploy tab, and your rules are instantly available as:
  - **REST** endpoints (`POST /deployments/{id}/functions/{fn}/evaluation`)
  - **MCP** JSON-RPC 2.0 tools for LLM agent tool-use (`POST /deployments/{id}/.mcp`)
  - **WebMCP** tools for browser AI agents (`<script src="/.webmcp/embed.js">`)
  - **OpenAPI 3.0** schemas (`GET /deployments/{id}/openapi.json`)
  - **Query planning** for interactive questionnaires that only ask inputs that still matter
  - **Audit-grade execution traces** (`?trace=full&graphviz=true` on any evaluation)
- **The L4 documentation on demand** — the skill stays short and looks up the page it needs in the [documentation index](https://legalese.com/search-index.json), then reads that page from [legalese.com/l4](https://legalese.com/l4/).

## Installation

### Via Marketplace (recommended)

1. Add the Legalese marketplace:
   ```
   claude plugin marketplace add legalese/l4-ide --sparse .claude-plugin
   ```
2. Install the plugin:
   ```
   claude plugin install l4-computational-law@legalese
   ```

`--sparse` keeps the download small: Claude Code fetches the marketplace catalog and this plugin's folder, not the whole repository. Inside Claude Code, `/plugin marketplace add legalese/l4-ide` also works, but downloads more.

Once installed, Claude Code loads the `writing-l4-rules` and `reviewing-legal-formalizations` skills when a task calls for them.

The plugin also gives Claude Code the `l4` command and the L4 language server, from its `bin/` folder. The first time `l4` runs, it installs `l4` and `jl4-lsp` into `~/.local/bin` with the [installer](https://legalese.com/l4/install.sh), on macOS (Apple silicon) and Linux. The language server starts once `jl4-lsp` is installed, and reports type errors in the `.l4` files Claude writes.

## Usage

The skill activates when you:

- Ask to formalise legal text, contracts, policies, or regulations
- Work with `.l4` files
- Ask about computational law, obligations/deadlines, or deploying L4 rules as APIs or agent tools

### Example prompts

- "Formalise this insurance policy clause in L4"
- "Draft an L4 rule for a 30-day payment obligation with breach reparation"
- "Model this statute as L4 with `#TRACE` test cases"
- "Export this decision function and deploy it to Legalese Cloud"
- "Turn this eligibility checklist into an MCP tool my agent can call"
- "Is this Lean encoding of section 22 faithful to the Act?" (the review skill)

## What is L4?

L4 is a statically-typed, pure-functional language designed for legal drafting:

- **Layout-sensitive** like Python
- **Haskell-style algebraic data types** for modelling legal ontologies
- **Backtick identifiers** that read like prose: `` `the applicant qualifies for benefits` ``
- **Regulative rules** with deadlines and reparations: `MUST … WITHIN 30 … HENCE … LEST BREACH`
- **`@export` / `@desc` annotations** that publish typed functions to REST, MCP, and OpenAPI with LLM-friendly parameter descriptions

Canonical documentation lives at <https://legalese.com/l4/>.

### Example: an exported decision function

```l4
@desc Given the day of the week, a flag about whether it's a public holiday, and prevailing weather conditions, calculate the cost of parking.
@export default Calculate the cost of parking
GIVEN
  day_of_week       IS A NUMBER  @desc the day of the week (1 = Monday, ..., 7 = Sunday)
  is_public_holiday IS A BOOLEAN @desc whether it is a public holiday
  current_weather   IS A STRING  @desc Current weather conditions. Possible values are: fair, rain, snow
GIVETH A NUMBER
DECIDE `Parking cost` IS ...
```

The `@desc` on each parameter flows into the generated OpenAPI schema and the MCP tool's `inputSchema`, so downstream LLMs know exactly how to construct a valid call. See the full working file at [skills/writing-l4-rules/assets/example-parking.l4](skills/writing-l4-rules/assets/example-parking.l4).

## Deployment with Legalese Cloud

[Legalese Cloud](https://legalese.cloud) is the managed hosting service for L4 rule bundles. One deployment gives you every interface at once — REST, MCP, WebMCP, OpenAPI, query planning, and traces — all backed by the same type-checked source.

Each organisation gets a subdomain (`https://{org-slug}.legalese.cloud`), OAuth-protected endpoints, handled compilation, and one-click deployment from the VS Code extension's Deploy tab. Discovery starts at:

```
https://{org-slug}.legalese.cloud/.well-known/oauth-protected-resource
```

You can also self-host with `jl4-service` — the API surface is identical, so client code is portable between self-hosted and managed deployments.

## Validation

Validate `.l4` files locally with the `l4` CLI:

```bash
# Fast typecheck (use for CI / pre-commit)
l4 check path/to/file.l4

# Full typecheck + evaluate #EVAL directives
l4 run path/to/file.l4

# From a Haskell checkout (no installed binary)
cabal run l4 -- run path/to/file.l4
```

Outside Claude Code, install `l4` with `curl -fsSL https://legalese.com/l4/install.sh | sh`. A wrapper script ships inside the skill at [skills/writing-l4-rules/scripts/validate.sh](skills/writing-l4-rules/scripts/validate.sh).

## Documentation

Inside the plugin:

- [skills/writing-l4-rules/SKILL.md](skills/writing-l4-rules/SKILL.md) — the work loop, the shape of an L4 file, the traps a first draft falls into, and how to find the right documentation page
- [skills/reviewing-legal-formalizations/SKILL.md](skills/reviewing-legal-formalizations/SKILL.md) — reviewing a formalization: the classes of fault, re-cutting a passage in L4, and the checker; its [README](skills/reviewing-legal-formalizations/README.md) says what was tested

External:

- **Start here:** <https://legalese.com/l4/README.md>
- **Glossary:** <https://legalese.com/l4/reference/GLOSSARY.md>
- **Cheat sheet:** <https://legalese.com/l4/reference/cheat-sheet.md>
- **Regulative rules reference:** <https://legalese.com/l4/reference/regulative.md>
- **Libraries:** <https://legalese.com/l4/reference/libraries.md>
- **Legalese Cloud:** <https://legalese.cloud>

## Support

- **Documentation:** <https://legalese.com/l4/>
- **Issues:** <https://github.com/legalese/l4-ide/issues>
- **Email:** hello@legalese.com
- **Website:** <https://legalese.com>

## License

Apache 2.0

## Credits

Developed by Legalese Pte. Ltd. in Singapore
