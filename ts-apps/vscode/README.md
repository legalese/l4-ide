# L4 — Rules as Code, in VS Code

**L4 is a programming language and neuro-symbolic tool set for law.** Write contracts, legislation and regulations as rules that a computer can check, run, solve and explain.

Use it with Legalese AI auto-formalization to find [gaps and inconsistencies](https://legalese.com/l4/tutorials/getting-started/checking-rules) in drafts, understand complex relationships in your legal work or create the foundation for advanced compliance tools.

[**Documentation →**](https://legalese.com/l4) &nbsp;·&nbsp; [Foundation Course](https://legalese.com/l4/courses/foundation) &nbsp;·&nbsp; [Legalese Cloud](https://legalese.cloud)

---

## Why L4?

Legal text is full of conditions, exceptions and cross-references, and a draft can contradict itself or leave the case that matters undecided. L4 pairs AI with exact logic: Legalese AI writes the text as L4 rules, and L4 runs them, solves them for an outcome and proves what holds for every input. Where the text has a gap or a contradiction, the checks show it.

This extension puts it all in one install: the editor, Legalese AI for advanced legal auto-formalization, the `l4` CLI, and rule deployment as "Chat with rules", API or MCP.

## What you get

### Legalese AI, in the sidebar

Attach a legal draft, a contract or a regulation, and Legalese AI formalizes it in L4, close to the text. Ask it to find gaps and inconsistencies, solve the rules for an outcome, or prove a property for every input. It edits the files, runs the checks, and tells you what it found and where.

### See your decisions, not just your code

Click _Decision graph_ above any rule and open an interactive ladder diagram that updates as you type. Spot logic errors, walk a stakeholder through an outcome, or just make sense of your own rules at a glance.

Above a regulative rule — `PARTY … MUST … WITHIN … HENCE … LEST …` — the offer is _Show state graph_ instead: a map of every place the rule can be and every action or missed deadline that moves it, drawn in a pane beside the editor and redrawn as you edit.

Click _Duty tree_ above a contract rule to see who must do what, by when, and what follows if they do or don't. Click it above a `#TRACE` to step through the events and see what is owed after each.

### Live result inspector and solving

Annotate rules with `#EVAL`, `#EVALTRACE`, `#CHECK`, `#TRACE`, or `#ASSERT` and watch results update live as you edit. Click _Track result_ in the codelens to pin it to the Inspector tab — no re-running, no extra terminal.

### One-click cloud deploy

Mark a function with `@export`, then deploy from the sidebar. Every deployment becomes a chat with your rules, a REST API with OpenAPI spec, and an AI skill or MCP tool — automatically. Breaking-change detection warns you before you ship an incompatible update.

### Your rules, called by any AI agent

Deployed rules show up as MCP tools that Claude, Cursor, Copilot, and other agents can discover and call. Drop one `<script>` tag onto a webpage and browser-based AI agents can use them too. ([MCP & WebMCP tutorials →](https://legalese.com/l4/tutorials))

### Rich language support

Syntax highlighting, IntelliSense, error diagnostics, go-to-definition, symbol search, hover docs — everything you expect from a modern language extension, powered by the bundled L4 language server.

### Docs in the sidebar

Browse and search the L4 docs without leaving the editor. _Copy into new file_ drops example snippets straight into your project.

---

## Get started

1. **Install** the extension from the VS Code Marketplace.
2. **Open** a file with the `.l4` extension — the language server starts automatically on platform builds.
3. **Hit the L4 icon** in the activity bar, open Legalese AI, and attach a draft to formalize or ask it to write your first rule.

New to L4? Start with the [Foundation Course](https://legalese.com/l4/courses/foundation) or the [Getting Started tutorial](https://legalese.com/l4/tutorials).

## A taste of L4

```l4
DECLARE Person
  HAS name    IS A STRING
      age     IS A NUMBER
      country IS A STRING

GIVEN p IS A Person
GIVETH A BOOLEAN
DECIDE `is adult` p IF p's age >= 18

GIVEN p IS A Person
GIVETH A BOOLEAN
DECIDE `can vote` p IF
  `is adult` p
  AND p's country = "UK"
```

The [Syntax reference](https://legalese.com/l4/reference/syntax) has the full language tour.

## Learn more

- [**L4 Documentation**](https://legalese.com/l4) — courses, tutorials, language reference
- [Foundation Course](https://legalese.com/l4/courses/foundation) and [Advanced Course](https://legalese.com/l4/courses/advanced)
- [Reference: Syntax](https://legalese.com/l4/reference/syntax), [Types](https://legalese.com/l4/reference/types), [Functions](https://legalese.com/l4/reference/functions), [Regulative rules](https://legalese.com/l4/reference/regulative), [Built-ins](https://legalese.com/l4/reference/builtins)
- [Legalese Cloud](https://legalese.cloud) — managed deployment for L4 rules

---

<details>
<summary><strong>Technical reference</strong> — sidebar tabs, MCP, WebMCP, CLI, settings</summary>

### Sidebar tabs

The L4 Tools sidebar (click **L4 Tools** in the status bar) has seven tabs:

- **Legalese AI** — in-editor chat for composing and iterating on L4 rules. The assistant can drive the filesystem, LSP, and MCP tools directly.
- **Docs** — searchable L4 documentation. _Copy into new file_ buttons paste examples into new L4 files.
- **Inspector** — live evaluation results for `#EVAL`, `#EVALTRACE`, `#CHECK`, `#TRACE`, and `#ASSERT` directives. Click _Track result_ above a directive to add it.
- **Render** — the active file written out as a document, updated as you type.
- **Data Model** — the types of the active file and its imports, and each party of its `PARTY` clauses with what it `MUST`, `MAY` or `SHANT` do. Double-click a card to see where it is written.
- **Exports** — exported functions from the active file with their parameter schemas; click _Deploy_ to ship.
- **Deployments** — active deployments with their function schemas ; undeploy with confirmation.

### Decision graph

Open an L4 file with boolean rules, look for the _Decision graph_ codelens above each rule, and click it to open the live ladder-diagram visualisation. Click a box to answer it, and the circle at the end shows the answer so far.

### Duty tree

Open an L4 file with a contract, a rule that gives a `DEONTIC`, and click the _Duty tree_ codelens above the rule. Each duty is a card with its `PARTY`, what they `MUST`, `MAY` or `MUST NOT` do, its `PROVIDED` drawn as a decision graph, and its `WITHIN`. An arrow to the right leads to the `HENCE`, an arrow down to the `LEST`. An `IF` is a box of its own: an arrow to the right leads to the `THEN`, an arrow down to the `ELSE`. The cases of a `BRANCH` or a `CONSIDER` stand one below another in the same way. At the far right is the `FULFILLED` of the whole contract, and below its last duty the `BREACH` of one that has no `LEST`. Each is filled once it is reached.

Click a duty and answer _Yes_ or _No_, or press `Y` or `N`, to see what follows from it. Answer an `IF` or a `WHEN` the same way. _Undo_ and _Reset_ work as in the decision graph.

What follows from a duty is shown only for a contract in which one duty is open at a time and one condition at most decides the way to each end, as only there is it always what `l4 run` gives; `BREACH` is then said without a name.
For any other contract, such as one with a `RAND` or a `ROR`, a sentence above the tree says why, only its conditions take answers, and a `#TRACE` in the file shows what happens with given events.

The tree is drawn again as you edit. When it cannot be drawn, the tab says why in its place.

The tree does not show every kind of contract yet.
A contract is not drawn when it, or a rule it calls, uses one of these: `EVERY`, `UNTIL`, `EXPIRES`, `AFTER`, `BEFORE`, a `WITHIN` with `OF`, `RECORD`, `COMMIT`, `ATTEST`, or something that reads what has happened so far, such as `RECALL`, `EVER FAILED` or `THE DEADLINE`.
A contract that comes out of a function, a record's field or a `JUST` is a box with its text, which says that it is not drawn here; what is owed under it stands above the tree when a `#TRACE` comes to it.
A rule whose `WITHIN` is a calendar period, such as `2 months`, is drawn, but a `#TRACE` of it is not.
The tab then says which of them the contract uses, and on which line.

Click _Duty tree_ above a `#TRACE` to see the same tree with the events of that `#TRACE` on a timeline at the bottom:

- Click the timeline to see in the tree what is owed at that point. _Hide_ folds the timeline up again.
- Use the mouse wheel to zoom, and swipe sideways to scroll.
- _BREACHED, PROVISIONALLY_ above the tree means what it means in `l4 run`: another duty may still turn out to be breached at the same moment.

Cmd+click (Ctrl+click) a card to see where it is written.

### MCP — AI agent integration

The extension starts a local MCP proxy server automatically and registers it with VS Code's built-in MCP system (default port `19415`, configurable via `jl4.mcpPort`). Legalese AI and any external MCP-speaking agent (Cursor, GitHub Copilot, Claude Code, third-party clients) can discover and invoke your deployed L4 functions through it.

The _Add L4 Tools to Claude Code_ dropdown action in the sidebar wires the same MCP endpoint plus the `writing-l4-rules` skill into a local Claude Code installation on demand.

Deployed rules are also accessible via MCP endpoints on the service:

- `POST /.mcp` — all deployments (org-wide)
- `POST /{deployment-id}/.mcp` — scoped to one deployment
- `GET /.well-known/mcp` — MCP discovery metadata

Example MCP client config:

```json
{
  "mcpServers": {
    "l4-rules": {
      "url": "https://your-service/.mcp",
      "headers": {
        "Authorization": "Bearer sk_..."
      }
    }
  }
}
```

### WebMCP — browser AI integration

Add this script tag to your page:

```html
<script src="https://your-service/.webmcp/embed.js"></script>
```

The script registers your L4 functions with the browser's `document.modelContext` API so browser AI agents can call them as tools. Customise via data attributes:

```html
<script
  src="https://your-service/.webmcp/embed.js"
  data-scope="insurance-premium/*,safe-valuation/effective-sale-price"
  data-tools="auto"
  data-api-key="sk_..."
></script>
```

| Attribute      | Description                                                                                       |
| -------------- | ------------------------------------------------------------------------------------------------- |
| `data-scope`   | Filter by deployment/function (e.g. `deploy/*` for all functions, `deploy/fn` for a specific one) |
| `data-tools`   | Comma-separated tool categories: `auto` (default), `rules`, `rule-tools`, `file-tools`, or `all`  |
| `data-api-key` | API key for authenticated access                                                                  |

`data-tools` categories:

- `rules` — one tool per exported rule (direct evaluation)
- `rule-tools` — `search_rules`, `get_rule_schema`, `evaluate_rule` (discovery)
- `file-tools` — `list_files`, `read_file`, `search_identifier`, `search_text`
- `auto` (default) — `rules` if ≤10 functions, otherwise `rule-tools`
- `all` — `rules` + `rule-tools` + `file-tools`

### Cloud Deploy setup

**Legalese Cloud:** no configuration needed. Click _Sign in with Legalese Cloud_ in the sidebar footer to authenticate via browser. (Service provided by Legalese Pte. Ltd. — see [legalese.cloud](https://legalese.cloud).)

**Self-hosted jl4-service:** configure the service URL and API key in VS Code settings:

```json
{
  "jl4.serviceUrl": "http://localhost:8080",
  "jl4.serviceApiKey": "sk_..."
}
```

Set both in the same place, your user settings or the workspace's. If a workspace sets its own `jl4.serviceUrl`, the key in your user settings isn't sent there, so a repository you open can't collect it. To use your own key with a URL your team shares in workspace settings, set that same URL in your user settings too.

### L4 CLI

The extension ships with the `l4` command-line tool for running L4 files, checking rules, deploying them (`l4 deploy`), and other workflows outside the editor.

Run **L4: Install L4 CLI** from the command palette, or accept the prompt the first time you open an L4 project. This installs the bundled `l4` binary onto your PATH:

- **macOS / Linux**: symlinks the binary into `~/.local/bin/l4`. If `~/.local/bin` isn't on your PATH, the extension shows the `export PATH="$HOME/.local/bin:$PATH"` snippet to add to your `~/.zshrc` or `~/.bashrc`.
- **Windows**: copies the exe into `%LOCALAPPDATA%\Programs\l4\l4.exe` and appends that directory to your user PATH via `setx`. Restart open terminals for the change to take effect.

The installer is safe to re-run — each invocation refreshes the symlink or file, so upgrades propagate when you update the extension. The CLI is bundled only in platform-specific builds (macOS ARM64/x64, Linux x64, Windows x64). On the universal build, install manually with `cabal install exe:l4 --overwrite-policy=always`.

Run `l4 --help` for available subcommands.

### Requirements

- VS Code 1.94.0 or higher
- `l4`, which is also the language server (bundled in platform-specific builds)

### Configuration

| Setting                    | Purpose                                                                        |
| -------------------------- | ------------------------------------------------------------------------------ |
| `jl4.serverExecutablePath` | Path to the `l4` to run as the language server (an older `jl4-lsp` works too)  |
| `jl4.trace.server`         | Enable server communication tracing (`off`/`messages`/`verbose`)               |
| `jl4.serviceUrl`           | URL of the jl4-service for deploying rules (leave empty for Legalese Cloud)    |
| `jl4.serviceApiKey`        | API key for authenticating with a self-hosted jl4-service                      |
| `jl4.mcpPort`              | Port for the local MCP proxy server (default: `19415`)                         |
| `legaleseAi.apiKey`        | API key for Legalese AI (used instead of your Legalese Cloud session when set) |

### Custom language server setup

Platform-specific extension builds (macOS ARM64, Windows x64, etc.) bundle `l4` and need no setup. On the universal build, install it from a checkout of this repository:

```bash
cabal install exe:l4 --overwrite-policy=always
```

Or specify the path manually in your user settings. Workspace settings are ignored here, so that opening a repository can't choose which program runs:

```json
{
  "jl4.serverExecutablePath": "/path/to/l4"
}
```

</details>

---

## License

Apache 2.0 — see license file for details.

### Third-party notices

The state-graph pane draws its picture with [Viz.js](https://github.com/mdaines/viz-js) (`@viz-js/viz`, MIT, © Michael Daines), which contains, in object-code form, [Graphviz](https://www.graphviz.org) (Eclipse Public License 1.0) and [Expat](https://libexpat.github.io) (MIT). The Graphviz source is available from graphviz.org; the copyright banner naming all three is preserved at the top of the bundled extension script.
