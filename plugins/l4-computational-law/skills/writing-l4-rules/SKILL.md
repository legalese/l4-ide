---
name: writing-l4-rules
description: Writes, checks and deploys L4, a programming language and neuro-symbolic tool set for law, to turn contracts, legislation, regulations and policies into rules a computer can check, run, solve and explain. Use when the user asks to formalise legal text, draft rules with deadlines and consequences, mark functions for deployment with `@export`/`@desc`, run the `l4` CLI (`l4 check`, `l4 run`), or deploy to Legalese Cloud or `jl4-service` (`l4 deploy`).
allowed-tools:
  - Bash(l4 check:*)
  - Bash(l4 run:*)
  - Bash(l4 prove:*)
  - Bash(l4 verify:*)
  - Bash(l4 coverage:*)
  - Bash(l4 --help)
  - Bash(l4 --version)
---

# Writing L4 rules

L4 is a programming language and neuro-symbolic tool set for law. Write contracts, legislation and regulations as rules that a computer can check, run, solve and explain.

This skill is short on purpose: the work loop, the shape of a file, and the traps a first draft falls into. Everything else is in the L4 documentation, which is the authority for the published release. Look a page up before writing syntax you are unsure of, rather than guessing.

## Find the page you need

The documentation has an index at <https://legalese.com/search-index.json>, with one entry per page and per section: `slug`, `title`, `section`, `anchor`, `excerpt` and `keywords`. Every page reads as Markdown at `https://legalese.com/l4/<slug>.md`.

The index is large (about 750 KB), so query it instead of reading it:

```bash
# Every page: slug, title and a one-line summary (about 100 lines)
curl -s https://legalese.com/search-index.json |
  jq -r '.entries[] | select(.section == null) | [.slug, .title, .excerpt] | @tsv'

# The sections about a topic, with the anchor to read
curl -s https://legalese.com/search-index.json |
  jq -r --arg q 'deadline' '.entries[] | select(.section != null)
    | select([.title, .section, .excerpt, (.keywords | join(" "))] | join(" ") | test($q; "i"))
    | "\(.slug).md#\(.anchor)\t\(.section)"'
```

Then read just those pages, for example `curl -s https://legalese.com/l4/reference/regulative/PARTY.md`. Without a shell, start at <https://legalese.com/l4/README.md>; each section's `README.md` lists its pages.

| To look up                                 | Slug                                                       |
| ------------------------------------------ | ---------------------------------------------------------- |
| Every keyword, operator and type           | `reference/GLOSSARY`                                       |
| L4 for someone who knows another language  | `reference/cheat-sheet`                                    |
| An error message and its fix               | `reference/errors`                                         |
| Obligations, deadlines and `#TRACE`        | `reference/regulative`                                     |
| Libraries, and what an `IMPORT` brings in  | `reference/libraries`                                      |
| Every `l4` command                         | `tutorials/getting-started/l4-cli`                         |
| `@export`, `@desc` and deploying           | `tutorials/deploying-rules/exporting-rules-for-deployment` |
| Connecting a deployment to agents and apps | `tutorials/legalese-cloud`                                 |

## Work loop

1. **Read the source.** List its entities and categories (often unstated), its decisions (a yes or no, or an amount) and its duties (who must do what, by when, and what follows a breach).
2. **Model, then write.** Declare the entities with `DECLARE`, write each decision with `DECIDE`, and each duty as a regulative rule.
3. **Keep the source's shape.** One `§` section per section of the source, one condition per clause, in the source's order, so a reader can check the rule against the text.
4. **Check and run until both pass.** Assume the first draft won't.

   ```bash
   l4 check file.l4          # typecheck only
   l4 run file.l4            # typecheck, then every #EVAL and #ASSERT
   l4 run file.l4 --json     # the same, as a machine-readable result
   ```

   `l4 run` exits 1 on a type error or a failed `#ASSERT`. An `#ASSERT` that refuses prints `assertion refused:` and exits 0, so look for that text too. `l4 --help` lists the other commands, among them `verify`, `coverage`, `prove`, `lts`, `render`, `nlg` and `deploy`. For a regulative rule, `l4 lts file.l4` lists, for each `#TRACE`, what is owed now, what would discharge it and what would put someone in breach: see <https://legalese.com/l4/reference/regulative/lts-list.md>. If `l4` is not installed, install it with `curl -fsSL https://legalese.com/l4/install.sh | sh` (macOS on Apple silicon, and Linux): it puts `l4` and `jl4-lsp` in `~/.local/bin`, so run `~/.local/bin/l4` if that folder is not on the PATH. On Windows, the L4 menu in VS Code has **Install L4 CLI**. [scripts/validate.sh](scripts/validate.sh) wraps `l4`.

5. **Test with examples.** Name example cases and check each with `#EVAL` or `#ASSERT`.

## The shape of a file

A decision:

```l4
IMPORT prelude

§ `Eligibility`

DECLARE Applicant HAS
    `age`                   IS A NUMBER
    `is a resident`         IS A BOOLEAN
    `has been disqualified` IS A BOOLEAN

GIVEN applicant IS AN Applicant
GIVETH A BOOLEAN
DECIDE `the applicant is eligible` IF
        applicant's `age` AT LEAST 18
    AND applicant's `is a resident`
    AND NOT applicant's `has been disqualified`

`Alice` MEANS Applicant WITH
    `age`                   IS 30
    `is a resident`         IS TRUE
    `has been disqualified` IS FALSE

#ASSERT `the applicant is eligible` `Alice`
```

A duty, with its parties and actions declared as types:

```l4
DECLARE Party IS ONE OF Seller, Buyer

DECLARE Action IS ONE OF
    `pay` HAS amount IS A NUMBER

GIVEN price IS A NUMBER
GIVETH A DEONTIC Party Action
DECIDE `the buyer pays` IS
    PARTY Buyer
    MUST  `pay` amount PROVIDED amount AT LEAST price
    WITHIN 30
    HENCE FULFILLED
    LEST  BREACH BY Buyer BECAUSE "the buyer did not pay within 30 days"
```

## Traps

Each of these fails or reads wrong in a first draft. The slug after it is the section to read.

- `DECLARE` declares types only. A constant or a function is `name MEANS value` or `DECIDE name IS …`. `reference/types/DECLARE`
- Layout matters. `IF … THEN … ELSE` steps in line by line. In a `BRANCH`, each `IF` and the `OTHERWISE` line up in one column, indented further than `BRANCH`. `reference/control-flow/BRANCH`
- A function has one `GIVEN`. Further inputs follow on the same line after commas, or on the lines below, lined up under the first name. `reference/functions/GIVEN#given`
- `NOT` binds tighter than `AND`, `OR` and `IMPLIES`, so `NOT a AND b` means `(NOT a) AND b`. For the other grouping write `NOT (a AND b)`. `reference/operators/logical#how-far-does-not-reach`
- A field access next to a function's arguments needs brackets, either way round: `f (r's foo)` passes a field to `f`, and `(f r)'s foo` reads a field of what `f` returns. Without brackets, both fail. `reference/errors#field-access-as-an-argument`
- Nothing converts implicitly. Use `TOSTRING`, `TONUMBER`, `TODATE` and the others. `reference/types/coercions`
- `IMPORT` lines come first, and the prelude needs one too: `IMPORT prelude`. A name with a hyphen is backticked: ``IMPORT `excel-date` ``. `reference/libraries#import`
- After `IMPORT daydate`, a date is `Date 15 1 2025` (day, month, year) or `YMD 2025 1 15`. `Date` rolls an impossible date forward; `YMD` refuses it. `TODAY` needs a `TIMEZONE IS "…"` in scope. `reference/libraries/daydate#building-a-date`
- A `DATE` and a `TIME` have no time zone. A `DATETIME` that comes in without one is in the file's `TIMEZONE IS "…"`, or in UTC if there is none, so set it when a rule takes a `DATETIME`. `reference/libraries/timezone#what-the-time-zone-changes`
- `CONCAT` takes its strings after commas, `CONCAT "a", "b"`; it is not written between them. `reference/builtins#text`
- A case the rules leave out is not `FALSE` and not zero. Write `REFUSE "reason"` as a definition of its own, named for what is not encoded, and use that name where the rule needs it. `reference/control-flow/REFUSE`
- A duty's type is `DEONTIC Party Action`. An action is a constructor, applied without `WITH`. Every `LEST BREACH` gets a `BECAUSE "reason"`, and with `SHANT`, doing the action is the breach. `reference/regulative/PARTY`
- A name inside an action can stand for one value or match anything. Read which before you write one, and how to compare with an input or a computed amount. `reference/regulative/consequences`
- `@export` goes directly above the `GIVEN`, never between `GIVETH` and `DECIDE`. Only types with a JSON form cross it: not a function, an `EVENT` or a `DEONTIC`. `reference/errors#an-export-with-an-input-or-result-that-cannot-be-sent-yet`
- An `@export` takes as inputs only the `ASSUME`s that its own body reads from its own file, and each needs a written type. A helper or an imported file that reads an `ASSUME` keeps the rule from deploying: pass the value in as a `GIVEN` to the exported rule and to each rule on the way. `reference/errors#an-export-that-reaches-an-assume-it-cannot-be-given`
- A rule's `@nlg` goes after its name, or between the `GIVEN` block and the `DECIDE`; never above the `GIVEN`. `reference/syntax/nlg#where-to-put-it`

## Write for legal readers

The readers are lawyers and policy writers. Name things in full phrases between backticks, `` `the applicant` `` and `` `has valid identification` ``, not `applicant` or `hasValidID`. A rule should read like the clause it encodes.

## Deploy

Mark each function that callers need with `@export`, and give every input an `@desc`. They are what an AI agent reads in its tool list: the `@export` line tells it whether this is the tool it wants, and each `@desc` tells it what to put in. State units, formats (an ISO 8601 date) and the allowed values of a `STRING`, which are otherwise invisible. A complete example: [assets/example-parking.l4](assets/example-parking.l4).

```bash
l4 install legalese && legalese login     # once: sign in to Legalese Cloud
l4 deploy file.l4 --description "Who uses these rules, and for what"
l4 redeploy file.l4                       # refused if it would break callers
```

A deployment is a live API that people and agents call. Ask the user before deploying under a new name, forcing a breaking redeploy with `--force`, or undeploying. For more than one file, suggest the L4 VS Code extension: its Deploy tab publishes the rules as REST, OpenAPI and MCP in one step, and Legalese AI helps write the `@export` and `@desc` lines.

To call a deployment on a `*.legalese.cloud` host, fetch `/.well-known/oauth-protected-resource` there first to learn the authorization server, then send `Authorization: Bearer <token>`. A function whose name has spaces is also reachable with hyphens, `calculate-premium` for `` `calculate premium` ``.
