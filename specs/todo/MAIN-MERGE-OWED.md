# What the next merge of main owes

Status (2026-12-29): owed to the next merge of main into unstable. Each row is main's work that this merge recorded as merged but did not take.

This merge changes no answer of `prove`, `coverage`, `verify`, `lts` or `explore`.
A later `git merge` will not bring these changes again, so each row says how the next merge ports main's work.

## Step A1: main up to 2904830e59 (legalese/l4-ide#1413 and #1410)

This section supersedes the table in the message of the merge commit for #1410.

| File                                        | What main has that unstable did not take                                                             | What the next merge does                                                                                                                                                                                                             |
| ------------------------------------------- | ---------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `jl4-lsp/src/LSP/L4/Analysis/Verify.hs`     | `verify` counts the contracts among what it skipped and says what lists them.                        | Port main's change by hand into unstable's file: in the note on decisions skipped as not BOOLEAN, count the contracts and say what lists them. Keep `--fail-on-may-refuse` and the may-refuse marks.                                 |
| `jl4-lsp/src/LSP/L4/Analysis/Report.hs`     | `Surface.contractsReader`, which only that note reads.                                               | Port main's change by hand: add `contractsReader` to unstable's `Surface`. Keep `startSeconds`.                                                                                                                                      |
| `jl4/app/L4/Cli/Lts.hs`                     | `renderReports`, its message for a file with no `#TRACE`, and the platform's line ends on stdout.    | Put main's `renderReports` and `hPutLines` into unstable's file. Keep its refusal of a file that reads the norm log, `closedInWith` over imports, `--max-steps`, `--max-memory-mb`, `skipLedgerDisplay` and `useEvaluableTypeCheck`. |
| `jl4-core/src/L4/Lts/WhatIf.hs`             | `valueIn` for an act's operand. Unstable's own (legalese/l4-ide#1415) keeps the ledger literal-only. | Do not replace the file whole. Unstable's ledger works out no operand, which is #1415's own choice; card S4 of the Explore Deadline Rulings (`lexipedia-superset/LTS-VISUALISER.md`) rules the same for deadlines only.              |
| `jl4/examples/lts/act-input.l4`             | A header comment written for main's list.                                                            | Follows `WhatIf.hs`.                                                                                                                                                                                                                 |
| `jl4/examples/lts/expected/act-input.json`  | The answers of main's `WhatIf.hs`.                                                                   | Follows `WhatIf.hs`.                                                                                                                                                                                                                 |
| `jl4/examples/lts/expected/act-input.txt`   | The answers of main's `WhatIf.hs`.                                                                   | Follows `WhatIf.hs`.                                                                                                                                                                                                                 |
| `jl4/tests/LtsList.hs`                      | Nothing but shorter comments and case definitions.                                                   | Keep unstable's cases.                                                                                                                                                                                                               |
| `jl4-core/test/LtsWhatIfSpec.hs`            | Cases numbered 16, which unstable has as its cases 19.                                               | Follows `WhatIf.hs`.                                                                                                                                                                                                                 |
| `doc/reference/regulative/lts-list.md`      | Main's wording of how an act's inputs are worked out.                                                | Follows `WhatIf.hs`.                                                                                                                                                                                                                 |
| `jl4/tests-cli/CliTest/Lts.hs`              | Not on unstable. Main edited one case, the message for a file with no `#TRACE`.                      | Port that case into unstable's tests of `l4 lts`, with the change to `Cli/Lts.hs`.                                                                                                                                                   |
| `jl4/tests-cli/CliTest/Verify.hs`           | Not on unstable. Main added one case, the note that counts contracts.                                | Port that case into unstable's tests of `l4 verify`, with the change to `Verify.hs`.                                                                                                                                                 |
| `jl4/tests-agreement/Agreement/Analyses.hs` | Not on unstable. Main adds `l4/obligations`.                                                         | Port it if unstable ever takes the directory.                                                                                                                                                                                        |
| `jl4/tests-agreement/Agreement/Registry.hs` | Not on unstable. Main adds `l4/obligations`.                                                         | Port it if unstable ever takes the directory.                                                                                                                                                                                        |

## Step A2: main up to 6dfc879b74 (legalese/l4-ide#1414, #1360 and #1402)

Nothing is owed for #1414 or #1402: unstable already has both changes, and its own files are kept.

None of #1360 is taken.
Its shorter pages leave out what unstable's pages document and main's do not, such as `AFTER`, `BEFORE` and `EVERY`.
The next merge takes none of main's pages whole; it edits unstable's by hand.
The one file it may take whole is `party-example.l4`, together with main's deletion of the three example files.

| File                                                                                                        | What main has that unstable did not take                                                                                                                                                    | What the next merge does                                                                                                                                                                                                  |
| ----------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `doc/reference/regulative/consequences.md`                                                                  | A shorter page, with plainer summaries and tables, and sentences that are not true of unstable (listed below the table).                                                                    | Keep unstable's page. Summaries may be added by hand, as set out below.                                                                                                                                                   |
| `doc/reference/regulative/lts-list.md`                                                                      | A shorter page titled "Tracking regulative state".                                                                                                                                          | Keep unstable's page. Do not copy main's sentence on how missed alternatives share an entry, or its sentence that a broken prohibition with its own `LEST BREACH` has no `missed`: neither is true of unstable as worded. |
| `doc/reference/SUMMARY.md`, `regulative/{README,DEONTIC}.md`                                                | The new title as link text.                                                                                                                                                                 | Follows the title of `lts-list.md`.                                                                                                                                                                                       |
| `doc/courses/foundation/module-6-regulative.md`, `doc/tutorials/getting-started/{l4-cli,running-checks}.md` | The new title as link text.                                                                                                                                                                 | Follows the title of `lts-list.md`.                                                                                                                                                                                       |
| `doc/reference/errors/README.md`                                                                            | Two links to headings of main's `consequences.md`. The table of three error messages is older than #1360, and main had it before; its first row quotes a message unstable does not produce. | The links follow `consequences.md`. If the table is ported, its first row must quote unstable's message, which ends "ends the rule."                                                                                      |
| `doc/reference/regulative/party-example.l4`, `PARTY.md`                                                     | One example file, on a loan, for `PARTY`, `MUST`, `MAY`, `SHANT` and `DO`.                                                                                                                  | Take it if the other three example files can go.                                                                                                                                                                          |
| `doc/reference/regulative/{must,may,shant}-example.l4`                                                      | Deletes them.                                                                                                                                                                               | Before deleting, deal with every file that cites them (listed below the table).                                                                                                                                           |

### Sentences of main's `consequences.md` that are not true of unstable

- "A deadline cannot be a fixed date": unstable has `BEFORE` and `WITHIN n OF` a date.
- "A rule without `WITHIN` has no deadline": `BEFORE` gives one, and so does an `EVERY` rule's `ONCE` or `UPON EACH` line.
- The table "Start of a deadline", read as a general rule: an anchored `WITHIN` counts from its anchor, and beside `AFTER` a bare `WITHIN` counts from the opening of the window.
- Which side a breach names: unstable does not follow "`RAND` names the left side and `ROR` the right".
- Open duties "are joined by `AND` for `RAND`, and by `OR` for `ROR`": unstable prints `RAND` and `ROR`, and says where the clock stands.
- Duties "can be in another order than in the rule": unstable keeps the written order.
- "A rule that restarts itself after a missed deadline needs a `WITHIN` above 0": `WITHIN 5 OF 0` also stalls.
- Writing the next input the same way to avoid repeated duties: unstable does not merge them.
- A name in an action can be used "after `HENCE`": not after the `HENCE` of a `SHANT`.
- "A `WITHIN` after an inner rule always belongs to the inner rule": it is refused if the inner rule already has one.

### What of #1360's `consequences.md` could still be taken

The table of where a deadline starts (for a plain `WITHIN`), most of "Time and units", the table of names in an action, the summary of nested rules, the `RAND` and `ROR` table, the passages on `FULFILLED`, `BREACH`, `PROVIDED` and `EXACTLY`, and the seven `l4` examples.
Each needs unstable's exceptions beside it.
The price is a hand edit that keeps every heading of unstable's page, because 33 links in `doc/` and `skills/` point at 14 headings that main's page lacks, and that keeps the page's records of rulings and its measured figures.

### Files that cite `must-example.l4`, `may-example.l4` or `shant-example.l4`

- `jl4/tests-cli/CliTest/Explore.hs` runs `must-example.l4`.
- `doc/reference/regulative/PARTY.md` links to them.
- `doc/reference/regulative/explore.md` records a measurement on `must-example.l4`.
- `jl4-core/test/LtsWhatIfSpec.hs` names `shant-example.l4` in a comment.
- `jl4-mlir/coverage-report/coverage.json` lists all three, and `jl4-mlir/scripts/coverage-sweep.py` generates it.
- `specs/todo/lexipedia-superset/LTS-VISUALISER.md` names `shant-example.l4`.
- `blog/posts/04-what-the-compiler-checks.md` names them.
- Unstable changed a comment in `may-example.l4`, whose point must not be lost with the file.
