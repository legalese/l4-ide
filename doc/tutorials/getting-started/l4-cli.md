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
  run                      Typecheck and evaluate an L4 file (prints diagnostics
                           + #EVAL results)
  check                    Typecheck an L4 file only (fast path; no evaluation)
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
  deploy                   Deploy an L4 file and its imports as a new deployment
                           (Legalese Cloud, or --server)
  redeploy                 Update an existing deployment; refuses breaking
                           changes unless --force
  undeploy                 Delete a deployment
  deployments              List deployments
  install                  Install a companion tool: `l4 install legalese` (the
                           Legalese Cloud CLI)
  nlg                      Linearize a module's directives to natural-language
                           prose (the .nlg golden payload)
  prove                    Prove or refute the #ASSERTs that read an ASSUME,
                           with an SMT solver
  verify                   Find contradictions, dead branches and redundant
                           conditions in the AND/OR structure of each BOOLEAN
                           DECIDE
  coverage                 List every combination of the conditions each DECIDE
                           branches on, with an input that reaches it or a proof
                           that none does
```

Run `l4 <command> --help` for the options of any subcommand.

### Which build is this?

```bash
l4 --version
```

This prints one line that names the build you are running, so you can say which one you have when you report a problem, or check that an upgrade took:

```
1.6.91 (main, a1b2c3d, 2026-10-14)
```

The line is the release, then in brackets the branch it was built from, the commit, and the day it was built.

A build that someone made from a working copy of the source is not a release, and says just `dev`.

`jl4-lsp --version`, the language server that the editor runs, prints the same line. The server also sends it to the editor as its `serverInfo` when the editor connects, and writes it to its log when it starts.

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

Each `Evaluation[n]` block shows the result of one `#EVAL` (or `#EVALTRACE`), in file order. The `Trace:` line under each result is explained below, in "Seeing how an answer was reached". Results go to standard output; errors and warnings go to standard error.

`l4 run` fails, with a non-zero exit code, when:

- the file, or a file it imports, has an error;
- a directive can't be worked out, such as a `CONSIDER` with no matching branch or a division by zero;
- an `#ASSERT` comes out false.

When a directive can't be worked out or an `#ASSERT` comes out false, the other directives still show their results.
When the file, or a file it imports, has an error, no directive is worked out, unless the only error, anywhere in that chain of imports, is an `IMPORT` that finds no module.
Warnings don't make it fail, and neither does an `#ASSERT` the rules decline to answer with `REFUSE`.
An `@export` that cannot be published, such as one that takes a function, is a warning, so it doesn't make it fail either.

If a `FETCH` or `POST` can't reach its server, `l4 run` fails and shows no results for any directive in the file. To see the other results, move the directives that make requests to a file of their own.

As a convenience, `l4 late-fee.l4` (no subcommand) is shorthand for `l4 run late-fee.l4`.

### Seeing how an answer was reached

Under each result, `l4 run` prints a `Trace:` line.
For an `#EVAL` it says `(no trace captured; add #EVALTRACE to the directive)`: an `#EVAL` gives the answer only.

To see the steps behind an answer, write `#EVALTRACE` instead of `#EVAL`.
Add this line to the end of `late-fee.l4`:

```l4
#EVALTRACE `late fee` `a slightly late invoice`
```

Run the file again.
A third block appears, and its `Trace:` now shows the working.
It is about 40 lines long; here it is shortened to its main steps:

```
Evaluation[3] @ late-fee.l4:29:1-48

Result:
  20


Trace:
  ┌ `late fee` OF `a slightly late invoice`
  …
  ├ IF ((invoice's `days overdue`) AT MOST 0) THEN 0 ELSE (IF ((invoice's `days overdue`) AT MOST 30) THEN ((invoice's amount) TIMES 0.02) ELSE ((invoice's amount) TIMES 0.05))
  …
  │└ FALSE
  ├ IF ((invoice's `days overdue`) AT MOST 30) THEN ((invoice's amount) TIMES 0.02) ELSE ((invoice's amount) TIMES 0.05)
  …
  │└ TRUE
  ├ (invoice's amount) TIMES 0.02
  …
  └ 20
```

The first line is what you asked, and the last line, `└ 20`, is the answer.
Each line starting with `├` is one step: the rule checks whether the invoice is overdue at all (`FALSE`: it is 12 days late), then whether it is 30 days late or less (`TRUE`), and then multiplies the amount by `0.02`.
In the full trace you will also see lines such as `<function>` and `CONSIDER Invoice`: that is L4 looking up a rule and reading a field of the invoice, and you can skip them.
[What `#EVALTRACE` shows](../../reference/syntax/README.md#what-evaltrace-shows) explains traces in more detail.

A long trace takes time and memory to build.
To leave the traces out, add `--trace none`:

```bash
l4 run --trace none late-fee.l4
```

`--json` (below) never includes traces.
To see the steps as a diagram, use `l4 trace`, described further down.

### Machine-readable output

Add `--json` for a single JSON envelope, useful for editors, CI, and other tools:

```bash
l4 run late-fee.l4 --json
```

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

### Pinning the clock

If your rules use `NOW` or `TODAY`, pin the evaluation clock so results are reproducible:

```bash
l4 run --fixed-now 2025-01-31T15:45:30Z myfile.l4
```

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
When a file your file imports has an error, nothing in your file is evaluated; an `IMPORT` that finds no module does not count as one.
`l4 run` and `l4 check` fail, `l4 trace` says that evaluation failed, and `l4 prove`, `l4 coverage` and `l4 batch` refuse the file; each prints the error and exits with status 1.
`l4 render` still writes its document when an imported file has an error, and then exits with status 1. Other commands, such as `l4 nlg`, don't stop on an error in an imported file.
[An imported module has errors](../../reference/errors/README.md#import-module-has-errors) has the details.
Files can't import each other in a ring; [Import cycle](../../reference/errors/README.md#import-cycle) says how to fix one.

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
{"diagnostics":[],"input":{"amount":1000,"days_overdue":12},"output":[{"result":20,"trace":null}],"status":"success"}
{"diagnostics":[],"input":{"amount":1000,"days_overdue":45},"output":[{"result":50,"trace":null}],"status":"success"}
{"diagnostics":[],"input":{"amount":2500,"days_overdue":0},"output":[{"result":0,"trace":null}],"status":"success"}
```

`--inputs` accepts `.json`, `.yaml`, or `.csv` (use `--input-format` when reading from stdin with `-`); `--entrypoint FUNCTION` selects which exported function to run when there is more than one.

In a `result`, a choice that carries data is written as a deployed rule answers it, an object with one key, the choice's name, holding its fields by name, `{"Card": {"card fee": 2}}`, which is the form a parameter of that type is read in, so such a result can be given back as a case.
A record is written the same way, `{"Pair": {"left": 5, "right": 6}}`, while a record parameter is read from its fields alone, `{"left": 5, "right": 6}`.
An `EITHER` is `{"RIGHT": [value]}` or `{"LEFT": [value]}`, a `MAYBE` is its value or `null`, and a choice that carries nothing is its name.

`l4 batch` leaves out a `#TRACE` in the file, as it does every other directive, so `output` holds the exported function's result and nothing else, and a `#TRACE` that fails does not turn a case into an error.
To run a `#TRACE`, use `l4 run`.
An `@export` whose result is a `DEONTIC`, a contract rule, or any type that holds one, is refused, so no line of `l4 batch` carries a breach.

Natural-language names work too: exported functions and parameters written with backticks and spaces (`` `the base rate` ``) are matched by input keys spelled the same way (`"the base rate": 100`).
A value is read as the type its parameter declares, whichever kind of file the case comes from.
A parameter declared as `NUMBER` or `BOOLEAN` that is given as text is read as the number or boolean the text spells: a CSV cell is always text, so a `100` or `true` cell arrives as a number or boolean, and so does `"100"` or `"true"` in a JSON or YAML file.
Text that does not spell one is left as it is, and the line is an error that names the text.
A parameter declared through a synonym, such as `DECLARE Year IS A NUMBER`, is read as the type the synonym stands for, and so is a synonym for a `MAYBE`.
A synonym that takes a type, such as `DECLARE Optional OF a IS A MAYBE a` used as `Optional OF NUMBER`, is not read this way from a CSV cell or from text: a cell `2020` or the text `"2020"` is refused, so give such a parameter a plain number in a JSON file.
Every other kind of parameter keeps a non-blank CSV cell exactly as written, however much it looks like a number or a boolean.
A `STRING` receives `123456`, `018956` and `1.50` as the codes they are, a choice such as `DECLARE Answer IS ONE OF True, False, Unknown` receives the name `True` and not a boolean, and a `DATE` receives `2026-10-13` as text, so a cell that is not a date, such as `20261013`, is an error that names it.
A number given for a `STRING` parameter in a JSON or YAML file is an error, because those files already say which values are strings.
An `EITHER` parameter is read only in the form `{"LEFT": [value]}` or `{"RIGHT": [value]}`, the value in an array of one.
A bare `2000`, an object with both keys, or `{"RIGHT": 2000}` without the array is an error, which names the parameter when it is typed `EITHER` itself, and does not when the `EITHER` is inside a record or a list.
A parameter whose type has a choice that carries data, such as ``DECLARE Payment IS ONE OF Cash, Card HAS `card fee` IS A NUMBER``, is read as the name of a choice that carries nothing, `"Cash"`, or as an object with one key, the choice's name, holding its fields, `{"Card": {"card fee": 2}}`.
The bare name of a choice that carries data, `"Card"`, or its fields without its name, `{"card fee": 2}`, is an error.
A type whose only choice is named like the type, such as ``DECLARE `Deposit Refund` IS ONE OF `Deposit Refund` HAS amount IS A NUMBER``, is a record, and is read from its fields alone, `{"amount": 40}`.
A CSV cell is read as text for these, so it cannot carry an `EITHER` or a choice that carries data: `2000` and `{"RIGHT": [2000]}` in a cell are both errors, and so are `Card` and `{"Card": {"card fee": 2}}`, while a choice that carries nothing, such as `Cash`, can be given in a cell.
Give such parameters in a JSON or YAML file.
A blank CSV cell is not text, for a `STRING` parameter as for any other: an empty cell, a cell holding only spaces and a quoted `""` all leave the fact out, exactly as a column missing from the file does. A fact that has to be given is then missing, which makes the line an error that says `Missing required field` and names it; a `MAYBE` fact is `NOTHING`.
So a line of nothing but empty cells, such as `,,`, is an error when the rules need any fact, and the run stops there unless you pass `--continue-on-error`.
A CSV file cannot carry empty text, or text of only spaces, as a value: to give a fact that value, use a JSON or YAML file (`"note": ""`).
A line with nothing on it, or only spaces or tabs, is not a case at all, while a quoted `""` or `"   "` is a case whose cell is blank.
A byte-order mark at the start of the file, which Excel's CSV UTF-8 export writes, is ignored.
A line with more or fewer cells than the header is refused and counted as an error, and the message gives its line number.
A CSV cell for any other kind of parameter is typed by its content: `true` or `false` (any case) is a boolean, a plain number such as `3.5` is a number (a cell containing `e` or `E` stays text), and anything else is a string.

`--format ndjson|json|csv|yaml` and `--output FILE` choose the result format and destination; the run stops at the first failing row unless you pass `--continue-on-error`, and `--validate-only` checks rows against the function's inputs without evaluating them.

#### What each line says

Every case that is run produces one line, or one item with `--format json` or `yaml`, with four keys:

- `input` is the case as the rules read it: a CSV cell is shown as the number, boolean or text it was read as, and a blank cell that was left out is not shown.
- `output` is what the rules came to for the case: a list holding one `result`, or `null` when no answer could be reached at all.
- `status` says how the case went, as below.
- `diagnostics` is the list of messages for a case that did not succeed, and `[]` for one that did.

`status` is one of three words:

- `success`: the rules gave an answer.
- `error`: the rules could not be run on the case, or raised an error. A fact is missing, a value cannot be read as the type the fact declares, a CSV line has a different number of cells from the header, or the rules themselves failed (the `result` is then an object holding the message); `diagnostics` says which. The batch stops after the first such case unless you pass `--continue-on-error`.
- `refused`: the rules declined to answer the case with a [`REFUSE`](../../reference/control-flow/REFUSE.md), which is not an error. The `result` is then an object holding the reason, `{"refused": {"reason": …}}`, and `diagnostics` gives the reason too. The batch goes on to the next case.

The command exits with status 1 when any case was `error`, and 0 when none was, once every case that was going to run has run.

#### Checking cases without running them

`--validate-only` checks each case against the facts the rules need, and runs nothing. Its lines have three keys, not four: `input`, `status` (`valid` or `invalid`) and `errors`, the list of problems, which is `[]` for a valid case. The command exits with status 1 when any case is `invalid`, and `--continue-on-error` works as it does in a run.

It checks that every fact the rules need, other than a `MAYBE`, is in the case and is not `null`, that a value given for a `NUMBER`, `BOOLEAN` or `STRING` fact, or a `MAYBE` of one, is of that type, counting text that spells a number or a boolean as a run does, and that an `EITHER` fact, or a `MAYBE` of one, is written `{"LEFT": [value]}` or `{"RIGHT": [value]}`: a bare value, or a CSV cell, given for one is `invalid`. A fact declared through a synonym (`DECLARE Year IS A NUMBER`) is judged as the type the synonym stands for, and so is a synonym for a `MAYBE`. A synonym that takes a type (`Optional OF NUMBER`) is not: a case can be `valid` that a run refuses, and `invalid` that a run answers.

**It judges those types only.** For any other type, such as a `DATE`, a list, a record, a list of choices or a choice that carries data, whatever is given is let through, and a bad value fails only when the case is run: `"Card"` for a `Payment` is `valid`, and so is an `EITHER` given in another form inside a record. With this rule:

```l4
@export Echo a date
GIVEN d IS A DATE
GIVETH A DATE
`echo date` MEANS d
```

and the cases `[{"d": "2024-01-15"}, {"d": "not a date"}]`, validation passes both, and a run fails the second:

```
$ l4 batch echo-date.l4 --inputs dates.json --validate-only
{"errors":[],"input":{"d":"2024-01-15"},"status":"valid"}
{"errors":[],"input":{"d":"not a date"},"status":"valid"}

$ l4 batch echo-date.l4 --inputs dates.json --continue-on-error
{"diagnostics":[],"input":{"d":"2024-01-15"},"output":[{"result":"2024-01-15","trace":null}],"status":"success"}
{"diagnostics":["Could not parse date string 'not a date'. Expected format: YYYY-MM-DD"],"input":{"d":"not a date"},"output":[{"result":{"error":"Could not parse date string 'not a date'. Expected format: YYYY-MM-DD\n"},"trace":null}],"status":"error"}
```

So `valid` means a case has the right shape, not that the rules will accept every value in it.

#### What the rules and the file have to be

`l4 batch` does not run your rules file as it stands. It checks the file, prints the checked module back as source with its directives taken out, and for each case adds a small wrapper that reads the case and applies the exported function; then it checks and runs that text. Five things follow.

- **The printed module has to be valid source.** If it is not, every case is an `error` line with the parser's message, and the cause is the rules file and not the cases. One shape that does this is a bare quoted string used as a condition inside a boolean expression, such as `a AND "and also" AND TRUE`.
- **An exported function whose `MAYBE` input is followed by another input cannot be run.** The wrapper it needs is not valid, and every case is an `error` line. Put the `MAYBE` input last.
- **A file that calls a function with its keywords among its inputs cannot be run yet.**
  That is a mixfix function, such as ``a `plus` b`` or `` amount `percent` ``, and the call is what fails: the printed module names the function `_ plus _` or `_ percent`, which it does not define.
  Every case is an `error` line with `"output":null`, and `diagnostics` holds the checker's report on the printed module, which says `I could not find a definition for the identifier` followed by that name.
  Messages about names that have more than one definition may follow it; they come from the same fault.
  It makes no difference which function you run: one such call anywhere in the file, in a function that nothing uses too, fails every case.
  The function can stay as it is defined, and `l4 batch` runs a call that puts its first keyword in front, with all the inputs after it.
  This file gives `3` for the inputs `{"first": 1, "second": 2}`, and every case is an `error` if its last line reads ``first `plus` second``:

  ```l4
  GIVEN a IS A NUMBER, b IS A NUMBER
  GIVETH A NUMBER
  a `plus` b MEANS a + b

  @export Add two numbers
  GIVEN first IS A NUMBER, second IS A NUMBER
  GIVETH A NUMBER
  `total` first second MEANS `plus` first second
  ```

  The same holds for a keyword of several words (`` `is eligible for` person program `` for ``person `is eligible for` program``) and for a keyword after its input (`` `percent` amount `` for `` amount `percent` ``).
  A function with several keywords, such as ``a `added to` b `should equal` c``, is called with its first keyword in front and all its inputs after it: `` `added to` 1 2 3 `` for ``1 `added to` 2 `should equal` 3``.
  Putting both keywords in front, `` `added to should equal` 1 2 3 ``, or the second one among the inputs, does not check.

- **Every case checks the whole module again,** and the modules it imports, so a large rules file with many cases takes time.
- **A CSV file has to be UTF-8** (in Excel, save as "CSV UTF-8"). A file in another encoding stops the command at the first bad byte, with an error message from the Haskell runtime and a backtrace, exit status 1, and no `Error:` line; in the default streaming output, the cases before the bad byte have already run and printed.

#### When the command cannot start

If `l4 batch` cannot read the cases or the rules, it prints no line for any case and exits with status 1. It says why in one plain line that starts `Error:`, on standard output, which is where the case lines go, so a script that reads the output as JSON should look at the exit status before it parses:

- `Error: failed to parse inputs: …` for a cases file that is not valid JSON, YAML or CSV; for a CSV file it names the line, as in ``line 2 of the CSV file is not valid CSV, near `"c` ``, an empty CSV file is said to be empty, and a quote that opens a cell and is never closed is refused at the line where it opens;
- `Error: --input-format is required when the extension can't be inferred (e.g. reading from stdin)`;
- `Error: type checking failed` for rules that do not type-check, with the type errors themselves on standard error;
- `Error: no @export functions found in module`, or `Error: no @export function named 'name' found` when `--entrypoint` names one that is not there.

A cases file or a rules file that does not exist ends the command with the operating system's message on standard error instead.

### `l4 verify`, `l4 coverage` and `l4 prove` — check every case

- `l4 verify myfile.l4` finds conditions that can never matter in a yes-or-no rule.
- `l4 coverage myfile.l4` lists every combination of a rule's conditions, with an input that reaches it and the rule's answer there.
- `l4 prove myfile.l4` proves or refutes each `#ASSERT` that reads an `ASSUME`, with the z3 solver (and cvc5 where z3 gives no answer, if you have it).

See [Find gaps and contradictions](checking-rules.md). [Prove an assertion for every input](proving-assertions.md) covers `l4 prove` in depth.

### `l4 trace` and `l4 state-graph` — visualization

- `l4 trace myfile.l4` draws every `#EVALTRACE` in the file as a diagram, where `l4 run` prints it as text.
  It prints a description of the diagram in GraphViz DOT: GraphViz is a free diagram-drawing program, and DOT is its text format.
  `--format dot|png|svg` chooses the output and `-o DIR` writes one file per `#EVALTRACE` into a directory; PNG and SVG pictures need GraphViz installed.
  If a trace cannot be built (an internal error), its graph says `trace unavailable` and the command exits with status 1.
- `l4 state-graph myfile.l4` extracts the state transition graph of regulative rules (`PARTY ... MUST ...`) as GraphViz DOT.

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

The deployment is named after the file unless you pass `--name`. `l4` runs the same check as `l4 check` on the file first; if it finds an error, nothing is uploaded. Otherwise it uploads the file with the files it imports. An `@export` whose input or result cannot be sent as JSON, that reads an `ASSUME` with no written type, or that reaches an `ASSUME` through another rule or an import, is a warning: the service deploys the file's other rules, and `l4 deploy` lists the rule it left out under `Left out`, with the reason, and still exits with status 0 ([An @export with an input or result that cannot be sent yet](../../reference/errors/README.md#an-export-with-an-input-or-result-that-cannot-be-sent-yet), [An @export that reaches an ASSUME it cannot be given](../../reference/errors/README.md#an-export-that-reaches-an-assume-it-cannot-be-given), [An @export that reads an ASSUME with no written type](../../reference/errors/README.md#an-export-that-reads-an-assume-with-no-written-type)). The standard libraries are not uploaded: a deployment finds `prelude`, `daydate` and the others in the copy built into the service.

| Command            | What it does                                                                                                                                                        |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `l4 deploy FILE`   | Creates a deployment. Refuses if the name is taken.                                                                                                                 |
| `l4 redeploy FILE` | Updates an existing deployment. If the update would break existing integrations (a rule removed, a parameter changed), it is rejected; `--force` applies it anyway. |
| `l4 deployments`   | Lists your organization's deployments.                                                                                                                              |
| `l4 undeploy NAME` | Deletes a deployment after you type its name to confirm. In scripts, pass `--yes`.                                                                                  |

`--json` prints machine-readable results, and `--no-wait` returns as soon as the upload is accepted instead of waiting for it to compile.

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

Useful REPL commands: `:help`, `:load <file>` / `:reload`, `:type <expr>`, `:info <name>` / `:env`, `:decides` and `:queryplan` (query planning), and `:trace` / `:traceascii` / `:tracefile` (evaluation traces). See [jl4-repl's README](https://github.com/legalese/l4-ide/tree/main/jl4-repl) for the full list.

---

## What You Learned

- How to install or build the `l4` binary
- `l4 run` evaluates `#EVAL` directives; `l4 check` typechecks fast for CI
- `--json` gives machine-readable output; `--fixed-now` pins the clock
- `JL4_LIBRARY_PATH` controls where `IMPORT`ed libraries come from
- `format`, `render`, `batch`, `trace`, `state-graph`, and `ast` round out the toolset
- `verify`, `coverage`, and `prove` check every case, not just your examples
- `l4 deploy`, `redeploy`, `deployments`, and `undeploy` manage live APIs on Legalese Cloud or your own jl4-service
- `cabal run jl4-repl` starts an interactive session

---

## Next Steps

- [Testing Your Rules](testing-your-rules.md) — assertions and contract simulation with `#ASSERT` and `#TRACE`
- [Debugging Type Errors](debugging-type-errors.md) — reading and fixing the errors `l4 check` reports
- [Exporting Rules for Deployment](../deploying-rules/exporting-rules-for-deployment.md) — turn a file into a live API
