# Using the l4 CLI

Run, check, render, and deploy L4 files from the command line.

**Prerequisites:** [Install L4 and write your first rule](first-l4-file.md)

---

## What You'll Learn

The `l4` command-line tool is the fastest way to validate and evaluate L4 files outside VS Code — in a terminal, a script, or a CI pipeline. This tutorial tours every subcommand using a small example file you create yourself.

---

## Step 1: Get the Binary

### Option A: With the install script

On macOS (Apple silicon) or Linux (x64 or arm64):

```bash
curl -fsSL https://legalese.com/l4/install.sh | sh
```

This installs `l4` and the `jl4-lsp` language server from the latest release into `~/.local/bin`. If that folder is not on your PATH, the script says so.

### Option B: From the VS Code extension

If you have the [L4 VS Code extension](https://marketplace.visualstudio.com/items?itemName=Legalese.l4-vscode) installed, it ships with a bundled `l4` binary and offers to put it on your PATH ("Install the L4 CLI? This lets you run `l4 run file.l4`, etc. from any terminal."). You can also trigger this any time with the **L4: Install L4 CLI** command from the command palette.

### Option C: Build from source

Clone the [l4-ide repository](https://github.com/legalese/l4-ide) and build with Cabal (requires GHC 9.10.2 and Cabal 3.10+):

```bash
cabal build jl4:l4          # build just the CLI
cabal list-bin jl4:l4       # print the path to the built binary
```

Add the printed path to your PATH, or run it in place. You can also run it through Cabal without installing:

```bash
cabal run l4 -- run myfile.l4
```

### Check it works

```bash
l4 --help
```

```
l4 — the L4 computational-law CLI

Usage: l4 [--version]
          (COMMAND | FILE [--json] [-t|--trace MODE] [--fixed-now ISO8601])

Available commands:
  run                      Typecheck and evaluate L4 files (prints diagnostics +
                           #EVAL results)
  check                    Typecheck L4 files only (fast path; no evaluation)
  format                   Print an L4 file to stdout exactly as written
  ast                      Dump the parsed AST of an L4 file
  batch                    Evaluate an @export function against many input rows
                           (json|yaml|csv in, NDJSON streaming out)
  trace                    Render #EVALTRACE evaluation traces as GraphViz
                           (dot|png|svg)
  state-graph              Extract regulative-rule state transition graphs as
                           GraphViz DOT
  render                   Render an L4 file to a formatted document
                           (html|text|json|plan)
  nlg                      Linearize a module's directives to natural-language
                           prose (the .nlg golden payload)
  lts                      List, for every #TRACE, what is owed now, what would
                           discharge it, what would breach it, and the next
                           deadline
  explore                  Every position a contract can reach, as an explicit
                           labelled transition system, ending in a coverage line
  verify                   Look for unsatisfiable rules, dead branches, vacuous
                           guards and unreachable outcomes in the boolean
                           decision skeleton
  prove                    Prove or refute, with an SMT solver (z3, then cvc5
                           where z3 gives no answer, if it is installed), each
                           #ASSERT the evaluator cannot decide because it reads
                           a section GIVEN
  coverage                 List the buckets of every decision of a file (each
                           combination of its separate conditions), with an
                           input that realises each one and L4's answer there,
                           and the buckets nothing can realise
  export                   Write an L4 module out in another notation: an
                           interchange document, a runnable program, or an
                           interview. Run `l4 export --help` for the formats,
                           `l4 export FORMAT --help` for each one's options
  import                   Read another notation into L4 source. Run `l4 import
                           --help` for the formats
  deploy                   Deploy an L4 file and its imports as a new deployment
                           (Legalese Cloud, or --server)
  redeploy                 Update an existing deployment; refuses breaking
                           changes unless --force
  undeploy                 Delete a deployment
  deployments              List deployments
  install                  Install a companion tool: `l4 install legalese` (the
                           Legalese Cloud CLI)
  lint                     Semantic linter, advisory: it checks what a module
                           means, not its style or layout. Today it runs one
                           check: that the "subject to" and "notwithstanding"
                           phrases a decision cites are honoured by the
                           decisions it calls
  lsp                      Run the language server, which editors start and talk
                           to
```

Run `l4 <command> --help` for the options of any subcommand. The notations L4 can export to are
listed by `l4 export --help`, and each format has its own options: `l4 export dmn --help`.

### Which build is this?

```bash
l4 --version
```

This prints one line that names the build you are running, so you can say which one you have when you report a problem, or check that an upgrade took:

```
1.6.91 (main, a1b2c3d, 2026-10-14)
```

The line is the release, then in brackets the branch it was built from, the commit, and the day it was built. A prerelease from the `unstable` shelf names itself by its tag: `unstable-20261014-8b2f1a0 (unstable, 8b2f1a0, 2026-10-14)`.

A build that someone made from a working copy of the source is not a release, and says just `dev`.

The language server, which the editor runs as `l4 lsp`, prints the same line when it is started under the name `jl4-lsp` and asked for its version: `jl4-lsp --version`. The server also sends it to the editor as its `serverInfo` when the editor connects, and writes it to its log when it starts.

---

## Step 2: Create a File to Work With

Create `late-fee.l4`:

```l4
-- late-fee.l4
-- A small policy: 2% late fee up to 30 days overdue, 5% beyond that.

§ `Late Fee Policy`

DECLARE Invoice
    HAS `amount`       IS A NUMBER
        `days overdue` IS A NUMBER

GIVEN invoice IS AN Invoice
GIVETH A NUMBER
DECIDE `late fee` IS
    IF invoice's `days overdue` AT MOST 0
    THEN 0
    ELSE IF invoice's `days overdue` AT MOST 30
         THEN invoice's `amount` TIMES 0.02
         ELSE invoice's `amount` TIMES 0.05

`a slightly late invoice` MEANS Invoice WITH
    `amount`       IS 1000
    `days overdue` IS 12

`a very late invoice` MEANS Invoice WITH
    `amount`       IS 1000
    `days overdue` IS 45

#EVAL `late fee` `a slightly late invoice`
#EVAL `late fee` `a very late invoice`
```

---

## Step 3: `l4 run` — Evaluate a File

`l4 run` typechecks the file and evaluates every `#EVAL` (and `#EVALTRACE`) directive:

```bash
l4 run late-fee.l4
```

```
Evaluation[1] @ late-fee.l4:27:1-43

Result:
  20


Trace:
  (no trace captured; add #EVALTRACE to the directive)


Evaluation[2] @ late-fee.l4:28:1-39

Result:
  50


Trace:
  (no trace captured; add #EVALTRACE to the directive)
```

Each `Evaluation[n]` block shows the result of one `#EVAL` (or `#EVALTRACE`), in file order, with the source range it came from. The `Trace:` line under each result is explained in the next section. Results go to standard output; errors and warnings, and an information message that repeats each result, go to standard error.

`l4 run` fails, with a non-zero exit code, when:

- the file, or a file it imports, has an error;
- a directive can't be worked out, such as a `CONSIDER` with no matching branch or a division by zero;
- an `#ASSERT` comes out false.

When a directive can't be worked out or an `#ASSERT` comes out false, the other directives still show their results.
When the file, or a file it imports, has an error, no directive is worked out, unless the only error, anywhere in that chain of imports, is an `IMPORT` that finds no module.
Warnings don't make it fail, and neither does an `#ASSERT` the rules decline to answer with `REFUSE`.
An `@export` that cannot be published, such as one that takes a function, is a warning, so it doesn't make it fail either.

As a convenience, `l4 late-fee.l4` (no subcommand) is shorthand for `l4 run late-fee.l4`.

### Seeing how an answer was reached

Under every result, `l4 run` prints a `Trace:` line.
For an ordinary `#EVAL` it says `(no trace captured; add #EVALTRACE to the directive)`.
That is not a fault in your file: an `#EVAL` gives you the answer only, and L4 does not keep a record of the steps.

To see the steps, ask with `#EVALTRACE` instead.
Add one more line to the end of `late-fee.l4`:

```l4
#EVALTRACE `late fee` `a slightly late invoice`
```

Run the file again.
A third block appears, and this time its `Trace:` is the working itself:

```
Evaluation[3] @ late-fee.l4:29:1-48

Result:
  20


Trace:
  ┌ `late fee` OF `a slightly late invoice`
  │┌ `late fee`
  │└ <function>
  ├ IF ((invoice's `days overdue`) AT MOST 0) THEN 0 ELSE (IF ((invoice's `days overdue`) AT MOST 30) THEN ((invoice's amount) TIMES 0.02) ELSE ((invoice's amount) TIMES 0.05))
  │┌ (invoice's `days overdue`) AT MOST 0
  ││┌ invoice's `days overdue`
  ││├ `days overdue` OF invoice
  │││┌ `days overdue`
  │││└ <function>
  ││├ CONSIDER Invoice
  │││   WHEN Invoice amount `days overdue` THEN `days overdue`
  ││├ `days overdue`
  ││└ 12
  │└ FALSE
  ├ IF ((invoice's `days overdue`) AT MOST 30) THEN ((invoice's amount) TIMES 0.02) ELSE ((invoice's amount) TIMES 0.05)
  │┌ (invoice's `days overdue`) AT MOST 30
  ││┌ invoice's `days overdue`
  ││├ `days overdue` OF invoice
  │││┌ `days overdue`
  │││└ <function>
  ││├ CONSIDER Invoice
  │││   WHEN Invoice amount `days overdue` THEN `days overdue`
  ││├ `days overdue`
  ││└ 12
  │└ TRUE
  ├ (invoice's amount) TIMES 0.02
  │┌ invoice's amount
  │├ amount OF invoice
  ││┌ amount
  ││└ <function>
  │├ CONSIDER Invoice
  ││   WHEN Invoice amount `days overdue` THEN amount
  │├ amount
  │└ 1000
  └ 20
```

Read it from the top.
The first line is what you asked.
Each line starting with `├` is one step toward the answer: here the rule first checks whether the invoice is 0 days overdue or fewer (`FALSE`, because it is 12), then whether it is 30 or fewer (`TRUE`), then multiplies the amount, 1000, by `0.02`.
The indented lines beside a step are the smaller questions that step had to settle first.
The last line, `└ 20`, is the answer.

Two kinds of line in it are ones you did not write, and you can pass over both.
A line reading `<function>` is a rule being looked up by its name; what is found is the rule itself, which has no answer of its own until it is given its inputs.
A `CONSIDER Invoice` with a `WHEN Invoice amount …` beneath it is L4 reading one field out of the invoice: it matches the invoice against its list of fields and takes the one it needs.

Traces are on by default.
If a file has many `#EVALTRACE` lines and you want only the results, add `--trace none`:

```bash
l4 run --trace none late-fee.l4
```

Only the text output shows traces: `--json` (below) carries none, whatever `--trace` says.
To see the same working as a diagram, use `l4 trace`, described under "The Other Subcommands" further down.

### Machine-readable output

Add `--json` for a single JSON envelope, useful for editors, CI, and other tools:

```bash
l4 run late-fee.l4 --json
```

With the `#EVALTRACE` line added above, `late-fee.l4` has three directives, so the envelope has three results (without that line it has the first two):

```json
{
  "file": "late-fee.l4",
  "ok": true,
  "diagnostics": ["..."],
  "results": [
    { "kind": "value", "range": "late-fee.l4:27:1-43", "value": "20" },
    { "kind": "value", "range": "late-fee.l4:28:1-39", "value": "50" },
    { "kind": "value", "range": "late-fee.l4:29:1-48", "value": "20" }
  ]
}
```

`"ok"` is `false` when the file has an error or an `#ASSERT` fails.
`"diagnostics"` holds the same text that `l4 run` prints on the error stream, so it is not empty even when everything went well; `"..."` stands for that text.

### Pinning the clock

If your rules use `NOW` or `TODAY`, pin the evaluation clock so results are reproducible:

```bash
l4 run --fixed-now 2025-01-31T15:45:30Z myfile.l4
```

### Stopping a line that runs too long

A rule can be written so that working it out never ends: a function that keeps calling itself, or obligations that keep starting more obligations.
L4 stops any one `#EVAL`, `#ASSERT` or `#TRACE` that takes more than 10,000,000 steps (each function applied, and each contract handed the events, is one step), has more than 10,000 obligations open at once, or would join more than 10,000 failures into one breach. It says which, and names the rule it stopped in and its place (only the place, when that is in a file this one imports, such as the prelude); the [error messages](../../reference/errors/README.md#it-took-more-than-so-many-steps) page explains each.
Those limits count steps, not seconds, so a file stops at the same place on every computer.
They limit how long a line runs, not how much memory it holds: a function that keeps every value it passes along can run out of memory first.
Only the line that went over a count stops: the lines after it still run, and `l4 run` exits with an error; in `l4 batch` that row fails, as a row with any other error does.
The editor counts the same way.
So do the other `l4` commands that work out values (`l4 trace`, `l4 lts`, `l4 explore`, `l4 coverage`, `l4 prove` and `l4 verify`) and the REPL, and each takes the same four flags as `l4 run`; `l4 coverage` has its own default for `--max-steps`, 100,000 steps for one candidate.
None of them reads an answer off a line a limit stopped: `l4 trace` names the stop on its error output and fails, `l4 lts` lists that trace with the stop as its standing, `l4 explore` lists that try as untried, or refuses the contract when it could not work out the outset or a deadline it needed, `l4 coverage` leaves a candidate that a step count stopped untried and counts it, sends a combination that no other candidate realises to the solver, and leaves the decision uncovered and says why after a time or memory stop, and `l4 prove` calls that assertion unknown.
`l4 verify` works out no values, so its limits never fire.
In the REPL a time or memory stop ends only the line that went over, though its message says nothing after it was evaluated: the next line still runs.
A line that collects a trace has 100,000 steps instead, because a trace keeps a record of every step: on one machine 1,000,000 such steps used about 7 GB under `l4 run`.
That is an `#EVALTRACE` under `l4 run` (unless you give it `--trace none`, when it collects none) and `l4 trace` and in the editor, and a `:trace` or `:traceascii` line in the REPL; a plain REPL line has the usual 10,000,000.
Its message says that its limit is the lower one.
`--max-eval-memory-mb` stops a line by the memory it takes.
jl4-service has limits of its own.

To change either count, or turn it off:

```bash
l4 run --max-steps 1000000 --max-open none myfile.l4
```

- `--max-steps N` sets the number of steps, for a line that collects a trace too, and `--max-steps none` removes the limit.
- `--max-open N` sets the number of obligations open at once, and of failures one join may gather, and `--max-open none` removes the limit.

`l4 prove`, `l4 lts` and `l4 explore` have a limit on memory as well, 2048 MB for any one line: `--max-memory-mb N` changes it, and `--max-memory-mb none` removes it.
Like the counts, it stops only the line that went over.
The last two work out some inputs of a contract before any event has made it look at them (a price handed to a rule as the thing to pay, a deadline written as a name), and an input that never ends would hold many gigabytes under the step count alone.
What the limit stops there is listed as not tried by `l4 lts` and left untried by `l4 explore`, with the reason, and the message names the flag; a deadline that is closed, or a start, that never ends refuses the exploration, with the reason.

Two more limits are off unless you ask for them:

```bash
l4 run --eval-timeout 10 --max-eval-memory-mb 500 myfile.l4
```

- `--eval-timeout SECONDS` stops any one line that runs longer than that, by the clock on the wall. The same file can stop on a busy computer and finish on an idle one.
- `--max-eval-memory-mb MB` stops any one line that allocates more than that many megabytes. It counts every byte allocated while working, not only what is kept, so set it well above what the file holds; because what is kept can never be more than what was allocated, it also stops a line before it holds that much.

Either way, the run stops there: that line is reported as an error, each line after it says `I did not evaluate this` and names the line that stopped the run, and `l4 run` exits with an error.
The line that stops the run can be in a file this one imports: L4 works out an imported file's lines too, though `l4 run` prints only this file's, and when no line of this file says so, `l4 run` says on its error output where the run stopped.
In `--json` output, the result of a line that went over a limit carries `"limit"`, which is `"time"`, `"memory"`, `"obligations"`, `"breaches"` or `"steps"`; the result of a line that was not evaluated carries `"limit"` too, with `"evaluated": false`; no other result has either key.
`l4 batch` takes the same four flags; a row that goes over a time or memory limit stops the batch, even with `--continue-on-error`, and the batch says on its error output at which row, and where the run stopped.
An imported file's own lines are worked out with every row, so one of them that goes over a limit stops the batch at row 1.
In `l4 batch`, a place reads like `myfile.l4.batch2.l4:23:1`: it is in the copy of the file that L4 lays out afresh for row 2, so its line numbers are not the file's, though a rule's name is the same in both.

What the limits do not cover: they are checked between steps of the evaluation, so one step that is itself a long calculation (raising a number to a huge power) finishes before it is stopped, and printing the answer comes after the line has finished, outside the limits.

To cap the memory the whole run may hold, whatever it is doing, add `+RTS -M2g -RTS` (or another size) after the other arguments:

```bash
l4 run myfile.l4 +RTS -M2g -RTS
```

This cap is not per line: when the run holds more than that, the whole run stops with `Heap exhausted`, and none of the lines after it run.

---

## Step 4: `l4 check` — Typecheck Without Running

`l4 check` runs the parser and typechecker but skips evaluation entirely, so even files with expensive `#EVAL` bodies check quickly. It is the right command for CI lint jobs and pre-commit hooks:

```bash
l4 check late-fee.l4
```

```
Check succeeded.
```

Exit code `0` means the file is valid L4; non-zero means there were errors (printed as diagnostics).
`--json` and `--fixed-now` work here too.
`l4 check` also checks every file your file imports, so use it as the check in CI for a project of several files.
When a file your file imports has an error, nothing in your file is evaluated; an `IMPORT` that finds no module does not count as one, and `l4 run` still evaluates the rest of such a file, and then exits with status 1.
`l4 run` and `l4 check` fail, `l4 trace` says that evaluation failed, and `l4 lts`, `l4 explore`, `l4 prove`, `l4 coverage`, `l4 nlg`, `l4 export` and `l4 batch` refuse the file, whether the import has an error or finds no module; each prints the error and exits with status 1.
`l4 render` still writes its document, and then exits with status 1.
[An imported module has errors](../../reference/errors/README.md#import-module-has-errors) has the details, and what else does not stop.
Files can't import each other in a ring; [Import cycle](../../reference/errors/README.md#import-cycle) says how to fix one.

### Several files at once

`l4 check` and `l4 run` take as many files as you like.
(The shorthand without a subcommand, `l4 late-fee.l4`, takes one.)

```bash
l4 check late-fee.l4 invoices.l4 interest.l4
```

```
== late-fee.l4
Check succeeded.
== invoices.l4
Check succeeded.
== interest.l4
Check succeeded.
l4 check: 0 of 3 files failed
```

This is much faster than one command per file when the files import the same things.
A file that several of them import is checked once, and `l4 run` works out its `#EVAL` and `#ASSERT` lines once, instead of once for each file that imports it.
It helps most with a large collection of files that all build on the same definitions.

Each file passes or fails, and gets the same results and error messages, as it would if it were the only one:

- The files are done in the order you give them, and each is printed as soon as it is done, under a line `==` with its name.
- Error messages go to the error stream, and the `==` lines do not. If you save the two separately and need to know which file a message came from, use `--json`.
- The last line, on the error stream, says how many files failed and names them.
- The command exits with status `0` only if every file passed.
- A file that does not exist fails, and the others are still done.
- With `--json` there are no `==` lines and no last line: you get one JSON object per line, one for each file, in the same form as for a single file.

What is different when files are done together:

- Only files in the same folder share the work, because where an `IMPORT` is looked for depends on the folder the file is in.
  A library that files in two folders import is checked twice, once for each folder.
- A warning about looking for an imported module, such as a second copy of a library that was passed over, is printed under the first file that meets it and not again. Errors are printed under every file they affect.
- When `--eval-timeout` or `--max-eval-memory-mb` stops an evaluation, nothing more is evaluated, in that file or any after it. Files done before then keep their results. The command still checks the rest of the list, but the file where it happened and every file after it fail, and say why.

---

## Step 5: Libraries and `JL4_LIBRARY_PATH`

When a file says `IMPORT daydate` (or `time`, `currency`, ...), the tools resolve the library module by checking, in order:

1. The `JL4_LIBRARY_PATH` environment variable (user/operator override)
2. The project root directory
3. The directory of the importing file
4. The standard library built into the `l4` you are running
5. The XDG data directory (`~/.local/share/jl4/libraries/`)
6. The libraries bundled with the VS Code extension

At each place the name must match exactly, capital letters included: `IMPORT daydate` finds `daydate.l4`, and `IMPORT dayDate` finds nothing, on every computer.
When the capitals are all that is wrong, the error says which spelling to use; see [Module not found](../../reference/errors/README.md#module-not-found).

When `JL4_LIBRARY_PATH` is set, it takes explicit control: the built-in standard library is skipped. This matters when you work from a source checkout and want the CLI to use the checkout's libraries rather than a previously installed copy:

```bash
JL4_LIBRARY_PATH=jl4-core/libraries l4 run myfile.l4
```

Try it with a file that needs an import. Create `library-tour.l4`:

```l4
-- library-tour.l4
IMPORT daydate

`the closing date` MEANS Date 15 1 2025

#EVAL `the closing date`
```

```bash
l4 run library-tour.l4
```

```
Evaluation[1] @ library-tour.l4:6:1-25

Result:
  DATE OF 15, 1, 2025
```

See the [library reference](../../reference/libraries/README.md) for what each library provides.

---

## Step 6: The Other Subcommands

### `l4 format` — print a file as written

Prints a file to stdout exactly as it is written: the same layout, comments, line endings and spelling of every literal. It does not change the layout. It only parses the file, without type-checking it (use `l4 check` for that); if the file does not parse, it prints the parse errors instead and exits with status 1.

```bash
l4 format late-fee.l4
```

### `l4 render` — a readable document

Renders the rules as a formatted document for non-programmer review:

```bash
l4 render late-fee.l4 --format text
```

```
Late Fee Policy
===============


§ 1  Interpretation

In this document, unless the context otherwise requires:

1. Invoice consists of:
    - amount — number
    - days overdue — number


§ 2  Provisions

1. Late fee is:
    | Condition                                              | Result                      |
    |--------------------------------------------------------|-----------------------------|
    | the invoice's days overdue is at most 0                | 0                           |
    | otherwise, if the invoice's days overdue is at most 30 | the invoice's amount × 0.02 |
    | otherwise                                              | the invoice's amount × 0.05 |
```

Options: `--format html|text|json|plan|akn` (`xml` is accepted as a synonym for `akn`, which emits Akoma Ntoso 3.0), `-o/--output FILE`, `--toc` (table of contents), `--no-number-sections`, `--no-number-clauses`, `--include-unused`, and `--lang SUBTAG` (render the `@nlg:SUBTAG` wordings; in `html` this also sets `<html lang=…>` and, for a right-to-left language, `dir="rtl"`, and in `akn` the language of the FRBR Expression URIs).

With no flags, `l4 render` writes the same document as the VS Code Render tab: sections and clauses numbered, and the file's own rules only. Imported modules still decide how those rules read. Definitions and assumptions open the document as an interpretation section, branches with short results become decision tables, long constant lists move to numbered Schedules at the end, and a citation with a `@ref-map` entry is a link in `html`. `--include-imports` adds the imported rules the document uses, `--include-import NAME` adds those of one module, and `--include-unused` adds everything.

### `l4 nlg` — the directives, as sentences

Writes each `#EVAL`, `#ASSERT` and other directive of a file as one line of prose.
It is the quick way to read what a set of test cases says without running them.
Where a definition has an `@nlg` wording, `l4 nlg` uses it in place of the name.

```l4
GIVEN days_overdue IS A NUMBER
GIVETH A BOOLEAN
DECIDE `is late` @nlg the invoice is late
  IF days_overdue GREATER THAN 30

#EVAL `is late` 45
#EVAL NOT `is late` 5
```

```bash
l4 nlg is-late.l4
```

```
the invoice is late with 45
not the invoice is late with 5
```

`l4 nlg` prints nothing and exits non-zero if the file does not typecheck, rather than writing prose about a module that does not hold together.
Options: `-o/--output FILE` writes to a file instead of standard output, and `--lang SUBTAG` uses the `@nlg:SUBTAG` wordings for the rules that have them (and the module's default wording for those that do not).
See [one encoding, several languages](../natural-language-functions/optimising-natural-language-generation.md#one-encoding-several-languages).

### `l4 batch` — many cases at once

Evaluates one `@export` function against many input rows, streaming one NDJSON result line per row. Given this exported rule:

```l4
@export Calculate the late fee for an overdue invoice
GIVEN amount IS A NUMBER @desc The invoice amount
      days_overdue IS A NUMBER @desc How many days past due
GIVETH A NUMBER
DECIDE fee IS
    IF days_overdue AT MOST 0
    THEN 0
    ELSE IF days_overdue AT MOST 30
         THEN amount TIMES 0.02
         ELSE amount TIMES 0.05
```

and a JSON file of cases (`invoices.json`):

```json
[
  { "amount": 1000, "days_overdue": 12 },
  { "amount": 1000, "days_overdue": 45 },
  { "amount": 2500, "days_overdue": 0 }
]
```

```bash
l4 batch late-fee-export.l4 --inputs invoices.json
```

```
{"diagnostics":[],"input":{"amount":1000,"days_overdue":12},"output":[{"result":20,"trace":null}],"presumed":[],"status":"success"}
{"diagnostics":[],"input":{"amount":1000,"days_overdue":45},"output":[{"result":50,"trace":null}],"presumed":[],"status":"success"}
{"diagnostics":[],"input":{"amount":2500,"days_overdue":0},"output":[{"result":0,"trace":null}],"presumed":[],"status":"success"}
```

`--inputs` accepts `.json`, `.yaml`, or `.csv` (use `--input-format` when reading from stdin with `-`); `--entrypoint FUNCTION` selects which exported function to run when there is more than one.

In a `result`, a choice that carries data is written as a deployed rule answers it, an object with one key, the choice's name, holding its fields by name, `{"Card": {"card fee": 2}}`, which is the form a parameter of that type is read in, so such a result can be given back as a case.
A record is written the same way, `{"Pair": {"left": 5, "right": 6}}`, while a record parameter is read from its fields alone, `{"left": 5, "right": 6}`.
An `EITHER` is `{"RIGHT": [value]}` or `{"LEFT": [value]}`, a `MAYBE` is its value or `null`, and a choice that carries nothing is its name.

Natural-language names work too: exported functions and parameters written with backticks and spaces (`` `the base rate` ``) are matched by input keys spelled the same way (`"the base rate": 100`).
A value is read as the type its parameter declares, whichever kind of file the case comes from.
A parameter declared as `NUMBER` or `BOOLEAN` that is given as text is read as the number or boolean the text spells: a CSV cell is always text, so a `100` or `true` cell arrives as a number or boolean, and so does `"100"` or `"true"` in a JSON or YAML file.
Text that does not spell one is left as it is, and the line is an error that names the text.
A parameter declared through a synonym, such as `DECLARE Year IS A NUMBER`, is read as the type the synonym stands for, and so is a synonym for a `MAYBE`.
A synonym that takes a type, such as `DECLARE Optional OF a IS A MAYBE a` used as `Optional OF NUMBER`, is not read this way from a CSV cell or from text: a cell `2020` or the text `"2020"` is refused, so give such a parameter a plain number in a JSON file.
Every other kind of parameter keeps a non-blank CSV cell exactly as written, however much it looks like a number or a boolean.
A `STRING` receives `123456`, `018956` and `1.50` as the codes they are, a choice such as `DECLARE Answer IS ONE OF True, False, Unknown` receives the name `True` and not a boolean, and a `DATE` receives `2026-10-13` as text, so a cell that is not a date, such as `20261013`, is an error that names it.
An `EITHER` parameter is read only in the form `{"LEFT": [value]}` or `{"RIGHT": [value]}`, the value in an array of one.
A bare `2000`, an object with both keys, or `{"RIGHT": 2000}` without the array is an error, which names the parameter when it is typed `EITHER` itself, and does not when the `EITHER` is inside a record or a list.
A parameter whose type has a choice that carries data, such as ``DECLARE Payment IS ONE OF Cash, Card HAS `card fee` IS A NUMBER``, is read as the name of a choice that carries nothing, `"Cash"`, or as an object with one key, the choice's name, holding its fields, `{"Card": {"card fee": 2}}`.
The bare name of a choice that carries data, `"Card"`, or its fields without its name, `{"card fee": 2}`, is an error.
A type whose only choice is named like the type, such as ``DECLARE `Deposit Refund` IS ONE OF `Deposit Refund` HAS amount IS A NUMBER``, is a record, and is read from its fields alone, `{"amount": 40}`.
A CSV cell is read as text for these, so it cannot carry an `EITHER` or a choice that carries data: `2000` and `{"RIGHT": [2000]}` in a cell are both errors, and so are `Card` and `{"Card": {"card fee": 2}}`, while a choice that carries nothing, such as `Cash`, can be given in a cell.
Give such parameters in a JSON or YAML file.
A blank CSV cell is not text, for a `STRING` parameter as for any other: an empty cell, a cell holding only spaces and a quoted `""` all leave the fact out, exactly as a column missing from the file does (see [Facts a case leaves out](#facts-a-case-leaves-out)). A fact that has to be given is then missing, which makes the line an error that says `Missing required field` and names it; a `MAYBE` fact is `NOTHING`.
So a line of nothing but empty cells, such as `,,`, is an error when the rules need any fact, and the run stops there unless you pass `--continue-on-error`.
A CSV file cannot carry empty text, or text of only spaces, as a value: to give a fact that value, use a JSON or YAML file (`"note": ""`).
A line with nothing on it, or only spaces or tabs, is not a case at all, while a quoted `""` or `"   "` is a case whose cell is blank.
A byte-order mark at the start of the file, which Excel's CSV UTF-8 export writes, is ignored.
A line with more or fewer cells than the header is refused and counted as an error, and the message gives its line number.
A number given for a `STRING` parameter in a JSON or YAML file is an error, because those files already say which values are strings.

A `DATE`, a `TIME` and a `DATETIME` are text in a case and in a result.
A `DATETIME` is read from text that ends in `Z` or an offset from UTC (`2026-01-31T10:30:00Z`, `2026-01-31T18:30:00+0800`), or from the text `jl4-service` answered a DATETIME with until it wrote RFC 3339, a space and `UTC` (`2026-01-31 10:30:00 UTC`), and it takes the `TIMEZONE` of the file (UTC when the file has none).
A result writes a `DATE` as `"2026-01-31"`, a `TIME` as `"10:30:00"` and a `DATETIME` as its instant in UTC, whatever zone it carries, in the RFC 3339 form `"2026-01-31T10:30:00Z"`; a result can be given back as a case.

A fact whose type is a list of choices (`DECLARE Colour IS ONE OF Red, Green, Blue`) is given as the name of one choice, written as text: `"c": "Red"`, or a `Red` cell in a CSV file.
A choice that carries facts of its own, such as `Circle HAS size IS A NUMBER`, is given as an object with the choice's name as its one key, holding its facts: `"s": {"Circle": {"size": 3}}`.
Every one of those facts must be given, because `l4 batch` does not fill one in there.
The choice's name alone, `"s": "Circle"`, is an error that says how to write it.
Anything else given for such a fact, a name that is not one of its choices, a number, or an object in another form, is an error on that line, naming the fact and the forms it accepts:

```
Expected a `Shape` for field 's' written as the name of a constructor that carries no fields (Square) or as {"<constructor>": {its fields}} for one that does (Circle), but got: "Bogus"
```

`--format ndjson|json|csv|yaml` and `--output FILE` choose the result format and destination; the run stops at the first failing row unless you pass `--continue-on-error` (a time or memory limit is different: see [Stopping a line that runs too long](#stopping-a-line-that-runs-too-long)), and `--validate-only` checks rows against the function's inputs without evaluating them.

#### Facts a case leaves out

A fact can have a usual value: a rebuttable presumption that holds unless the case says otherwise.
Write the fact as a `MAYBE`, and say in the rule what to use when there is nothing; [Defaults without `TYPICALLY`](../../reference/types/defaults-without-typically.md) shows the recipes.
When a case leaves a `MAYBE` fact out, `l4 batch` reads it as `NOTHING`, the rule uses the usual value, and the line says so under `presumed`.
`TYPICALLY`, the older way to write a usual value, has been removed from L4 (see [`TYPICALLY`](../../reference/types/TYPICALLY.md)).
This section uses several words for neighbouring things, and the table below says which is which:

| Word           | What it means here                                                                                                                                                                                                                                                               |
| -------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| usual value    | What a rule uses when a fact is left out, written in the rule. A usual value is a rebuttable presumption, a value taken to hold unless a case says otherwise, so "presumption" is also the name of the switch (`--presumption`, `"presumption"`) that turns the presumption off. |
| input          | A name listed after `GIVEN`: something a rule is told.                                                                                                                                                                                                                           |
| fact           | What the caller supplies for an input, or for a field of a record, in a case sent to `l4 batch` or a request sent to the decision service.                                                                                                                                       |
| field          | A named part of a record.                                                                                                                                                                                                                                                        |
| case           | One set of facts: a line or row of the file given to `l4 batch`, or one request (or one entry of a batch request) to the decision service.                                                                                                                                       |
| `presumed`     | The list in an answer of the facts that nobody gave and that the answer used.                                                                                                                                                                                                    |
| refused        | A case or request turned away before the rules ran, with the reason named: `l4 batch` marks the line `status` `error`. The `refused` of `status` means something else: the rules themselves declined to answer (see [What each line says](#what-each-line-says)).                |
| `soft`, `hard` | The two settings of the `presumption` switch. `soft`, the default, lets a `MAYBE` fact a case leaves out be `NOTHING`. `hard` uses no such presumption, so that fact is missing.                                                                                                 |

Take this rule, and three cases:

```l4
@export Can contract
GIVEN `is adult` IS A BOOLEAN
      `has capacity` IS A MAYBE BOOLEAN
GIVETH A BOOLEAN
`can contract` MEANS
  `is adult` AND
    (CONSIDER `has capacity`
       WHEN NOTHING THEN TRUE
       WHEN JUST answer THEN answer)
```

```
$ cat cases.json
[ {"is adult": true}, {"is adult": true, "has capacity": false}, {"is adult": false} ]

$ l4 batch capacity.l4 --inputs cases.json
{"diagnostics":[],"input":{"is adult":true},"output":[{"result":true,"trace":null}],"presumed":["has capacity"],"status":"success"}
{"diagnostics":[],"input":{"has capacity":false,"is adult":true},"output":[{"result":false,"trace":null}],"presumed":[],"status":"success"}
{"diagnostics":[],"input":{"is adult":false},"output":[{"result":false,"trace":null}],"presumed":[],"status":"success"}
```

The first case took the usual value, and the answer rests on it. The second supplied the fact, so nothing was presumed. The third left the fact out too, but `presumed` is empty: someone who is not an adult cannot contract whatever their capacity, so the answer never needed it. `presumed` lists only what the answer actually used.

What counts as leaving a fact out:

- **A fact may be left out wherever it is written**: as a rule's own input, as a field of a record the rule takes as an input, or on a section `GIVEN` (the `GIVEN` indented under the `§` heading, which declares a fact once for every rule in the section; see [The section `GIVEN`](../../reference/syntax/section-given.md)). A field is listed by its path, such as `lease.grace period`.
  A **record** is a bundle of named facts, such as the `Invoice` of Step 2, with an `amount` and `days overdue`.
- **Leaving the name out of the case is leaving the fact out.** In a CSV file, a blank cell means the same, exactly as a column missing from the file does: an empty cell, a cell holding only spaces, or a quoted `""`. That holds for every kind of fact, a `STRING` included, so CSV cannot carry an empty or all-space text: to pass one, use JSON or YAML, which write a string as a string. So a `MAYBE` fact is `NOTHING`, and any other fact is missing, which makes the line an error that says `Missing required field` and names it. One file can let one row take the usual value while the next row supplies its own. A blank line is not a case, and neither is a line holding only spaces or tabs; a quoted `"   "` is a case whose one cell is empty. A line with more or fewer cells than the header is an error that names its line number, because a cell missing from a short line would otherwise leave a fact out without anyone having said so. A file saved as Excel's "CSV UTF-8", which starts with an invisible byte-order mark, reads the same as one without, and so does a file with Windows line ends.
- **`null` is not leaving it out, except for a `MAYBE` fact.** In JSON and YAML, `null` means _not known_, and a fact that is not known is not left out: the line is an error that names the fact. That holds for every fact that is not a `MAYBE`. In `l4 batch`, `{}` given as a fact's value means the same as `null`, a fact that is a record included, and so does `{}` as an item of a list.
  A `MAYBE` fact given `null`, or `{}`, is `NOTHING`: the rule falls back to its usual value, the line does not list the fact under `presumed`, and `--presumption hard` accepts it.
  The decision service reads a `{}` differently only for a `BOOLEAN` fact at the top level of the request: [its documentation](../../../jl4-service/README.md#missing-and-uncertain-inputs) sets the two side by side.
  A whole case `{}` supplies nothing, so every `MAYBE` fact is `NOTHING` and any other fact is missing.
- **A name that matches no fact is warned of, and `--presumption hard` refuses it.**
  The answer is the one it always was: the name is ignored, and the line is the same.
  `l4 batch` now says so on standard error, once for the whole run and not once for each case.
  It prints one line for each such name, after the cases are written, with the number of cases that sent it and the first of them, and the nearest fact when one is close.
  For `{"is adult": true, "has capasity": false}` against the rule above it prints `l4 batch: warning: Unknown field 'has capasity' (did you mean 'has capacity'?). A name that matches no input is ignored, and the answer does not use it. Presumption hard refuses such a name (in row 1)`.
  The line is not part of the output, so a file or a pipe receives exactly what it did before.
  A CSV column that only labels the cases, `id` say, gets one line and not one for every row, and the line calls it a column: `Unknown column 'id'. ...`.
  A JSON or YAML file's names are fields.
  With `--presumption hard` the case is refused instead, because of the name alone, and its diagnostics name it, with any fact the case also leaves out.
  Every row of a CSV with a label column is then refused: without `--continue-on-error` the run stops at the first row, and with it every row is answered with its refusal.
  So drop the column, or run without `hard`.
  The warning is given whatever a row's status, so a row that fails for another reason still has its unknown names reported.
  `--validate-only` says the same: a warning, with the row still valid, and under `hard` an invalid row.
  Only a name at the top of the case is looked at, not a field inside a record.
  A left-out `MAYBE` fact does not make a name an error: `{"is adult": true, "has capasity": false}` is answered, with the warning, and lists `has capacity` under `presumed`, and `--presumption hard` refuses it, naming `has capasity` and the missing `has capacity`.
- **A `MAYBE` fact**, left out, is `NOTHING`, and that is listed under `presumed`: it is a presumption that the case is silent because there is nothing to say.
- **A call inside the file cannot leave a fact out.**
  A **`WITH` call** is a call that gives a rule's inputs by name, as in `scaled WITH base IS 10`; `WITH` also builds a record, as it builds an `Invoice` in Step 2 (see [`WITH`](../../reference/functions/WITH.md)).
  A call that gives its inputs by position cannot leave one out: the input is still missing.
  A `MAYBE` input cannot be left out of such a call either: the call says `NOTHING`.
- **A `MAYBE` field that the rules read from JSON text with `JSONDECODE`, where the text leaves it out, is listed too, whether `presumption` is `soft` or `hard`.**
  An entry that begins `JSONDECODE` is a fact the rules took themselves, which the case may have supplied if the JSON text is its own; a `MAYBE` input that a call inside the rules gives as `NOTHING` is not listed.

To see what the rules establish without any usual values, pass `--presumption hard` (the switch is named for the usual value, which is a presumption). Every fact must then be in the case. A line that leaves facts out is an error naming every one of them, and `--validate-only` reports them the same way. That includes a fact the rules would never have read for that case: `l4 batch` checks that every fact is there before it runs the rules, so with `--presumption hard`, `{"is adult": false}` is an error naming `has capacity`, although someone who is not an adult cannot contract whatever their capacity. The switch reaches only what a case can supply: a record the rules decode with `JSONDECODE` still has a `MAYBE` field that the text leaves out filled with `NOTHING`, whether the JSON is written in the rules or is text the case sent, and whether `presumption` is `soft` or `hard` the line lists it under `presumed` as `JSONDECODE <type>: <field>`; the switch does not withdraw it. The default is `--presumption soft`.

`presumed` appears in every output format, on every line that was evaluated, including one that ended in an error. With `--format csv` it is a column holding the same list as compact JSON, `[]` when nothing was presumed; a list rather than names joined by a separator, because a name may itself contain a comma or a semicolon. `--validate-only` evaluates nothing, so its lines have no `presumed`.

A rule that overrides a section `GIVEN` for part of a calculation runs under `l4 batch` and gives what `#EVAL` gives.
Take these rules (a section `GIVEN` can no longer carry a usual value; see [Defaults without `TYPICALLY`](../../reference/types/defaults-without-typically.md#what-has-no-replacement-yet)):

```l4
§ `Rates`
    GIVEN r IS A NUMBER

GIVETH A NUMBER
inner MEANS r

@export One read takes the rate, one overrides it
GIVEN b IS A NUMBER
GIVETH A NUMBER
outer b MEANS b PLUS inner PLUS (inner WITH r IS 100)
```

If a case gives `outer` the input 0 and supplies `r` as 3, the answer is 103: the first read of `r` takes the case's value, and the second read is the override. `l4 batch` hands a section `GIVEN` to the rules by name, as `#EVAL` does, and replaces with a plain value only a fact the file declared with `ASSUME`. One consequence: a case that supplies a section `GIVEN` the rules never read, because every read of it is overridden, is accepted, and its value changes nothing.

Two limits remain:

- **A section `GIVEN` whose every read is overridden is still read from the case.** With every read of `r` overridden (an `outer` that wraps each of its reads of `inner` in `inner WITH r IS 100`), `#EVAL` never needs a value for it, but a case has to give it one of the right kind. `{"b": 0, "r": 5}` gives the `#EVAL` answer, and `{"b": 0, "r": null}` is refused, naming `r`.
- **Two section `GIVEN`s of one name, in a section and in a section inside it, that one rule reaches, are refused.** `#EVAL` answers such a module; `l4 batch` stops with `There are multiple definitions for the identifier r`, even when the rule overrides one of them. `--validate-only` calls the case valid, which it is not.

#### What each line says

Every case that is run produces one line, or one item with `--format json`, `yaml` or `csv`, with five keys:

- `input` is the case as the rules read it: a CSV cell is shown as the number, boolean or text it was read as, and a blank cell that was left out is not shown.
- `output` is what the rules came to for the case: a list holding one `result`, or `null` when no answer could be reached at all.
- `status` says how the case went, as below.
- `presumed` lists the usual values the answer rests on (see above).
- `diagnostics` is the list of messages for a case that did not succeed, and `[]` for one that did.

`status` is one of four words:

- `success`: the rules gave an answer.
- `error`: the rules could not be run on the case, or raised an error. A fact is missing or `null`, a value cannot be read as the type the fact declares, a CSV line has the wrong number of cells, or the rules themselves failed (the `result` is then an object holding the message); `diagnostics` says which. The batch stops after the first such case unless you pass `--continue-on-error`; a case that goes over a time or memory limit stops it even then ([Stopping a line that runs too long](#stopping-a-line-that-runs-too-long)).
- `undetermined`: the rules need a fact the case does not supply (see [Needed the value of an assumed term](../../reference/errors/README.md#needed-the-value-of-an-assumed-term)). The batch carries on.
- `refused`: the rules declined to answer this case, and `diagnostics` says why. That is an answer, not a failure, and the batch carries on. A case turned away before the rules ran is an `error`, not `refused`.

The command exits with status 0 when every case was `success` or `refused`, and 1 when any case was `error` or `undetermined`, once every case that was going to run has run.

#### Checking cases without running them

`--validate-only` checks each case against the facts the rules need, and does not evaluate the rules. Its lines have three keys, not five: `input`, `status` (`valid` or `invalid`) and `errors`, the list of problems, which is `[]` for a valid case. The problems are the ones a run reports under `diagnostics`, so `errors` is how a validation line says what `diagnostics` says in a run. A case that could not be read at all, such as a CSV line with the wrong number of cells, is `invalid` here and `error` in a run. The command exits with status 1 when any case is `invalid`, and `--continue-on-error` works as it does in a run.

It checks that every fact the rules need is in the case (with `--presumption soft`, a `MAYBE` fact may be left out), that no fact other than a `MAYBE` is `null`, that a value given for a `NUMBER`, `BOOLEAN` or `STRING` fact, or a `MAYBE` of one, is of that type, counting text that spells a number or a boolean as a run does, and that an `EITHER` fact, or a `MAYBE` of one, is written `{"LEFT": [value]}` or `{"RIGHT": [value]}`: a bare value, or a CSV cell, given for one is `invalid`. A fact declared through a synonym (`DECLARE Year IS A NUMBER`) is judged as the type the synonym stands for, and so is a synonym for a `MAYBE`. A synonym that takes a type (`Optional OF NUMBER`) is not: a case can be `invalid` that a run answers.

A case that passes those checks is then decoded as a run decodes it, by the same decoder, so it is `valid` only if a run would get past its facts. A field a record leaves out, and a value of the wrong type inside a record or a list, are `invalid`, and the error is the run's own sentence, for example `Missing required field 'plan.flag' in JSON object`. Because the decoder needs the file's types, the file is checked again for the cases: once for each 64 of them, and not once for each, and the rules are not evaluated. It evaluates none of the directives of the file or of what it imports (`#EVAL`, `#TRACE` and the rest), so a directive that fails or fetches over the network does not fail a case, though it fails a run. The checks before it keep their own sentences.

**It judges those types, and the forms of a choice type.** A fact whose type is a choice (`DECLARE Party IS ONE OF Landlord, Tenant`) must be the name of one of its choices, written as text, or, for a choice that carries facts, an object with its name as the one key (`{"Circle": {"size": 3}}`). A name that is none, the bare name of a choice that carries facts, or a value in another form is `invalid` with the message a run gives: ``Expected a `Party` for field 'p' written as one of the strings "Landlord", "Tenant", the names of its constructors, but got: "Lodger"``. The same is checked for a choice in a record's field, in an element of a list and in a `MAYBE`, and the message names where it sits (`l.guests[1]`).
The facts inside a choice that carries them, and a record's fields, are judged by the decoder that follows these checks: `{"Circle": {}}` is `invalid`, for its missing `size`, in the run's words.
For any other type, such as a `DATE` or a list of numbers, these checks let whatever is given through, and the decoder judges it. With this rule:

```l4
@export Echo a date
GIVEN d IS A DATE
GIVETH A DATE
`echo date` MEANS d
```

and the cases `[{"d": "2024-01-15"}, {"d": "not a date"}]`, validation passes the first and refuses the second, with the sentence a run gives:

```
$ l4 batch echo-date.l4 --inputs dates.json --validate-only
{"errors":[],"input":{"d":"2024-01-15"},"status":"valid"}
{"errors":["Could not parse date string 'not a date'. Expected format: YYYY-MM-DD"],"input":{"d":"not a date"},"status":"invalid"}

$ l4 batch echo-date.l4 --inputs dates.json
{"diagnostics":[],"input":{"d":"2024-01-15"},"output":[{"result":"2024-01-15","trace":null}],"presumed":[],"status":"success"}
{"diagnostics":["Could not parse date string 'not a date'. Expected format: YYYY-MM-DD"],"input":{"d":"not a date"},"output":[{"result":{"error":"Could not parse date string 'not a date'. Expected format: YYYY-MM-DD\n"},"trace":null}],"presumed":[],"status":"error"}
```

So `valid` means that a run would get past the case's facts, not that the rules will accept every value in it.

#### What the rules and the file have to be

`l4 batch` does not run your rules file as it stands. It checks the file, prints the checked module back as source with its directives taken out, and for each case adds a small wrapper that reads the case and applies the exported function; then it checks and runs that text. Five things follow.

- **The printed module has to be valid source.** If it is not, every case is an `error` line with the parser's message, and the cause is the rules file and not the cases. One shape that does this is a bare quoted string used as a condition inside a boolean expression, such as `a AND "and also" AND TRUE`.
- **An exported function whose `MAYBE` input is followed by another input cannot be run.** The wrapper it needs is not valid, and every case is an `error` line. Put the `MAYBE` input last.
- **An exported function whose input is a record, an enumeration or a list of one may not run when the file declares another type of the same name in a different section.** Whether it fails depends on where the sections fall: the wrapper is added after the printed module, so, as far as the code has been read, it sits in the file's last section and looks the type's name up from there. When it fails, every case that is run is an `error` line (`check/type-mismatch` or `check/ambiguous-type`) and the exit status is 1, and without `--continue-on-error` the run stops at the first. The same file runs under `l4 run`. Give the two types different names.
- **Every case checks the whole module again,** and the modules it imports, so a large rules file with many cases takes time.
- **A CSV file has to be UTF-8** (in Excel, save as "CSV UTF-8"). A file in another encoding stops the command at the first bad byte, with an error message from the Haskell runtime and a backtrace, exit status 1, and no `Error:` line; in the default streaming output, the cases before the bad byte have already run and printed.

#### When the command cannot start

If `l4 batch` cannot read the cases or the rules, it prints no line for any case and exits with status 1. It says why in one plain line that starts `Error:`, on standard output, which is where the case lines go, so a script that reads the output as JSON should look at the exit status before it parses:

- `Error: failed to parse inputs: …` for a cases file that is not valid JSON, YAML or CSV; for a CSV file it names the line, as in `` line 2 of the CSV file is not valid CSV, near `"c` ``, an empty CSV file is said to be empty, and a quote that opens a cell and is never closed is refused at the line where it opens;
- `Error: --input-format is required when the extension can't be inferred (e.g. reading from stdin)`;
- `Error: type checking failed` for rules that do not type-check, with the type errors themselves on standard error;
- `Error: no @export functions found in module`, or `Error: no @export function named 'name' found` when `--entrypoint` names one that is not there.

A cases file or a rules file that does not exist ends the command with the operating system's message on standard error instead.

### `l4 verify`, `l4 coverage` and `l4 prove` — check every case

- `l4 verify myfile.l4` finds conditions that can never matter in a yes-or-no rule, and marks a rule that may refuse.
- `l4 coverage myfile.l4` lists every combination of a rule's conditions, with an input that reaches it and the rule's answer there.
- `l4 prove myfile.l4` proves or refutes each `#ASSERT` the evaluator cannot decide because it reads a section `GIVEN` or an `ASSUME`, with the z3 solver (and cvc5 where z3 gives no answer, if you have it).

See [Find gaps and contradictions](checking-rules.md). [Prove an assertion for every input](proving-assertions.md) covers `l4 prove` in depth, and [Proving an assertion: `l4 prove`](../../concepts/reviewing/proving-assertions.md) says what a proof covers and what it leaves out.

### `l4 trace` and `l4 state-graph` — visualization

- `l4 trace myfile.l4` draws every `#EVALTRACE` in the file as a diagram, where `l4 run` prints it as text.
  It prints a description of the diagram in GraphViz DOT: GraphViz is a free diagram-drawing program, and DOT is its text format.
  `--format dot|png|svg` chooses the output and `-o DIR` writes one file per `#EVALTRACE` into a directory; PNG and SVG pictures need GraphViz installed.
  If a trace cannot be built (an internal error), its graph says `trace unavailable` and the command exits with status 1.
- `l4 state-graph myfile.l4` extracts the state transition graph of regulative rules (`PARTY ... MUST ...`) as GraphViz DOT. With `--dominators` it prints, instead, the acts every path to `FULFILLED` and to `BREACH` must pass through; with `--dominators --dot` it keeps the DOT and draws those acts heavy. See [State graph and `--dominators`](../../reference/regulative/STATE-GRAPH.md).
- `l4 lts myfile.l4` reads every `#TRACE` out as a plain list: what is owed now, what would discharge it, what would put someone in breach, and the next deadline (`--steps` for the history, `--json` for a program). See [What is owed now](../../reference/regulative/lts-list.md).

### `l4 lint` — does the encoding keep its "subject to"?

`l4 lint` is L4's semantic linter: it checks what your file means, not its style or layout, and today it runs one check.
`l4 lint myfile.l4` reads the statute's own words in your file (the `@ref` citations, the decision names and the quoted text in the bodies) and checks that a provision that says "subject to section 6" actually asks the decision for section 6.
It prints what it finds and exits 0 whatever it finds; `--strict` makes a finding exit 1.
A file it cannot check (missing, unreadable, or one that `l4 check` would fail, its imports included) is named on standard error and counted in the last line, the other files are still reported, and the command then exits 1 with or without `--strict`, because nothing was verified for that file.
A directory stands for the `.l4` files under it.
See [Does the encoding keep its "subject to"?](../../reference/lint/overrides.md).

### `l4 ast` — the parsed syntax tree

`l4 ast myfile.l4` dumps the parsed AST. You will rarely need it unless you are debugging L4 tooling itself.

---

## Step 7: Deploy as an API

`l4 deploy` turns a file into a live REST API on [Legalese Cloud](https://legalese.cloud), as the VS Code extension's **Deploy** tab does. Only rules marked `@export` become endpoints; [Exporting Rules for Deployment](../deploying-rules/exporting-rules-for-deployment.md) explains how to mark them.

### Sign in

`l4` gets your Legalese Cloud credentials from the `legalese` CLI, so you sign in once and `l4` never stores a token:

```bash
l4 install legalese    # downloads it (checksum-verified) to /usr/local/bin or ~/.local/bin
legalese login         # signs you in through the browser and picks your organization
```

`l4 install legalese` runs on macOS and Linux. Run it again to upgrade.

### Deploy, update, list, remove

```bash
l4 deploy late-fee.l4 --description "Late fees for overdue invoices"
```

```
Deploying 'late-fee' to Legalese Cloud org 'acme' (as you@example.com): late-fee.l4
Compiling…
Deployed 'late-fee' (version 1.0.0) with 1 function:
  fee
API: https://api.legalese.cloud/acme/late-fee
```

The deployment is named after the file unless you pass `--name`. `l4` runs the same check as `l4 check` on the file first; if it finds an error, nothing is uploaded. Otherwise it uploads the file with the files it imports. An `@export` whose input or result cannot be sent as JSON, or that reads an `ASSUME` that an imported file declares, itself or through a rule of that file, is a warning: the service deploys the file's other rules, and `l4 deploy` lists the rule it left out under `Left out`, with the reason, and still exits with status 0 ([An @export with an input or result that cannot be sent yet](../../reference/errors/README.md#an-export-with-an-input-or-result-that-cannot-be-sent-yet), [An @export that reaches an ASSUME it cannot be given](../../reference/errors/README.md#an-export-that-reaches-an-assume-it-cannot-be-given)). The standard libraries are not uploaded: a deployment finds `prelude`, `daydate` and the others in the copy built into the service.

| Command            | What it does                                                                                                                                                        |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `l4 deploy FILE`   | Creates a deployment. Refuses if the name is taken.                                                                                                                 |
| `l4 redeploy FILE` | Updates an existing deployment. If the update would break existing integrations (a rule removed, a parameter changed), it is rejected; `--force` applies it anyway. |
| `l4 deployments`   | Lists your organization's deployments.                                                                                                                              |
| `l4 undeploy NAME` | Deletes a deployment after you type its name to confirm. In scripts, pass `--yes`.                                                                                  |

`--json` prints machine-readable results, and `--no-wait` returns as soon as the upload is accepted instead of waiting for it to compile. With `--no-wait`, the JSON has no `notices` key at all, because the job has not finished and the service has said nothing about it yet.

An update that changes the default of an input, the value a rule uses when a caller leaves that input out, is applied and not blocked. The command lists each change after the deployed functions (an input inside a record is named by its path, `cfg.retries`, and one inside a list of records is written with `[]` for the elements, `jobs[].retries`), and `--json` carries the same list as `notices`. In `--json`, `notices` is `[]` when the service said that no default changed, and `null` when the service did not say, as an older service does not; a script should read `null` as "not reported", not as "nothing changed":

```
Deployed 'late-fee' (version 1.0.1) with 1 function:
  fee
Changed default (reported, not blocking): a caller that leaves it out now gets the new value.
  fee, input grace days: 5 -> 7
```

If the same update also breaks an integration and is rejected, the rejection lists the changed defaults too, except for an input whose type changed: that is reported as the break, and its old and new defaults are not compared. The report covers only a default that is a plain value on both the old and the new version. It does not see a rate or threshold written in the body of a rule, and two numbers that differ only beyond about 16 digits count as equal. See [Manage rules in git and CI](version-control-for-rules.md#redeploy-when-a-merge-changes-a-live-api).

### Your own jl4-service

To deploy to a jl4-service you run yourself, name it with `--server`:

```bash
l4 deploy late-fee.l4 --server http://localhost:8080
```

If it needs an API key, put the key in the `L4_API_KEY` environment variable or in a file passed with `--api-key-file`. `l4` won't send a key over plain `http` to anything but `localhost`.

---

## Step 8: The REPL

For interactive exploration there is a separate REPL executable. From a source checkout:

```bash
cabal run jl4-repl -- late-fee.l4
```

Then evaluate expressions live:

```
> `late fee` `a very late invoice`
50
```

Useful REPL commands: `:help`, `:load <file>` / `:reload`, `:import <lib>` (which adds an `IMPORT` of that module to every line you type after it, without changing your file), `:type <expr>`, `:info <name>` / `:env`, `:decides` and `:queryplan` (query planning), and `:trace` / `:traceascii` / `:tracefile` (evaluation traces). See [jl4-repl's README](https://github.com/legalese/l4-ide/tree/main/jl4-repl) for the full list.
`:load` and `:reload` read the file again from disk, with every file it imports, so a change you save while the REPL runs is seen; `:reset` does the same, and also removes what `:import` added.
Until you use one of them, a line answers from the files as the REPL last read them, so after a change, `:reload` before you ask.
Only a fresh REPL sees a module added where `IMPORT` looks before the one in use, such as a `lib.l4` put in the `JL4_LIBRARY_PATH` folder while the `lib.l4` beside your file is in use (see [How IMPORT finds libraries](../../reference/libraries/resolution.md)).

---

## What You Learned

- How to install or build the `l4` binary
- `l4 run` evaluates `#EVAL` directives; `l4 check` typechecks fast for CI
- Both take [several files at once](#several-files-at-once), and work out what they share only once
- `--json` gives machine-readable output; `--fixed-now` pins the clock
- `JL4_LIBRARY_PATH` controls where `IMPORT`ed libraries come from
- `format`, `render`, `batch`, `trace`, `state-graph`, `lts`, and `ast` round out the toolset; the transpilers (`export`, `openfisca`, `blawx`, `catala`, `docassemble`) are covered under [Exports](../../exports/README.md)
- `verify`, `coverage`, and `prove` check every case, not just your examples
- `l4 deploy`, `redeploy`, `deployments`, and `undeploy` manage live APIs on Legalese Cloud or your own jl4-service
- `cabal run jl4-repl` starts an interactive session

---

## Next Steps

- [Testing Your Rules](testing-your-rules.md) — assertions and contract simulation with `#ASSERT` and `#TRACE`
- [Debugging Type Errors](debugging-type-errors.md) — reading and fixing the errors `l4 check` reports
- [Exporting Rules for Deployment](../deploying-rules/exporting-rules-for-deployment.md) — turn a file into a live API
