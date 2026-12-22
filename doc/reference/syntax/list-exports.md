# Reading a contract's named facts: `l4 list-exports`

An L4 file can name the facts that a reader of the contract looks for: which law governs it, how long it runs, how many days of notice end it.
Mark each one [`@export`](README.md#export) and a program can read it back without understanding the rest of the file.
`l4 list-exports` is that reading.
For each file you give it, it prints one line of JavaScript Object Notation (JSON), a plain-text format that most scripting languages and tools such as [jq](https://jqlang.github.io/jq/) read, and that line lists every function the file marks `@export`, with its name, its description, the kind of thing it gives, the inputs it needs and, for a function that needs none, its value.

## What it is for

A directory of contracts can be treated as a system of record: the contracts are the records, and a script asks all of them the same question ("which law governs you?") and collects the answers.
`l4 list-exports` is the one command that script needs.
It lists the exported functions of many files in one call, and it works out the value of each one that takes no input.

It does not replace [`l4 batch`](../../tutorials/deploying-rules/exporting-rules-for-deployment.md), which runs one function of one file against many rows of input.
Use `l4 list-exports` to find out what a file offers and to read the facts it states outright; use `l4 batch` to run a function that needs input.
Where the L4 file itself comes from is outside this page.

## A first run

The three files in the `contracts-example` directory are invented: [a supply agreement](contracts-example/harbour-supply.l4), [a lease](contracts-example/quayside-lease.l4) and [a licence](contracts-example/lighthouse-licence.l4).
Each exports its facts under the same names.
Here is the supply agreement's fact that needs input:

```l4
@export What a delivery of containers costs
GIVEN containers IS A NUMBER
`price for` containers MEANS 1200 TIMES containers
```

and one that does not:

```l4
@export default Which law governs this agreement
`governing law` MEANS Singapore
```

Run the command on the file:

```sh
l4 list-exports contracts-example/harbour-supply.l4
```

It prints one line.
Read through `jq .`, so that it fits on a page, the line is:

```json
{
  "schema": 1,
  "file": "contracts-example/harbour-supply.l4",
  "ok": true,
  "diagnostics": [],
  "exports": [
    {
      "name": "governing law",
      "description": "Which law governs this agreement",
      "default": true,
      "returns": "Jurisdiction",
      "params": [],
      "status": "success",
      "value": "Singapore"
    },
    {
      "name": "term in months",
      "description": "The number of months the agreement runs",
      "default": false,
      "returns": "NUMBER",
      "params": [],
      "status": "success",
      "value": 36
    },
    {
      "name": "notice period in days",
      "description": "The days of notice that end the agreement",
      "default": false,
      "returns": "NUMBER",
      "params": [],
      "status": "success",
      "value": 60
    },
    {
      "name": "price for",
      "description": "What a delivery of containers costs",
      "default": false,
      "returns": "NUMBER",
      "params": [
        {
          "name": "containers",
          "type": "NUMBER",
          "description": ""
        }
      ],
      "status": "needs input"
    }
  ]
}
```

The function that needs input is listed, with the input it needs, and has no value: its `status` says `needs input`.

## The line of one file

Each file gets one line, in the order the files were given, so `find corpus -type f -name '*.l4' -print0 | sort -z | xargs -0 l4 list-exports` and `jq` work on it ([below](#reading-a-directory-of-contracts) says why the command is written so).

| Key           | What it holds                                                                                                                                                                                                                                                                               |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `schema`      | `1`: the version of this layout.                                                                                                                                                                                                                                                            |
| `file`        | The path as you gave it.                                                                                                                                                                                                                                                                    |
| `ok`          | `true` if the file, and every file it imports, checks (as for `l4 check`); `false` if not or if the file cannot be read.                                                                                                                                                                    |
| `diagnostics` | The messages of the check as text, warnings included, as `l4 check --json` gives them. A notice that a session says once (a library visible in two copies, say) is said under the first file in the call that meets it, so the same file can have a notice in one call and none in another. |
| `exports`     | The file's own exported functions, in the order they are written in the file. Empty for a file that exports nothing, and for a file that does not check (`ok` is `false`).                                                                                                                  |

## One exported function

| Key           | What it holds                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| ------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `name`        | The function's name, as written in the file (backticks left off).                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `description` | The text after `@export` (after `@export default`, for the default). It is `""` if the line has none. A `@desc` line on the same function is not read.                                                                                                                                                                                                                                                                                                                                                     |
| `default`     | `true` for the function marked `@export default`, or, if none is, for the first one in the file.                                                                                                                                                                                                                                                                                                                                                                                                           |
| `returns`     | The kind of thing it gives, as L4 writes it: `NUMBER`, `Jurisdiction`, `LIST OF NUMBER`, `` `Governing law` `` (a name of several words keeps its backticks). `null` if L4 could not work it out.                                                                                                                                                                                                                                                                                                          |
| `params`      | The inputs, each with a `name`, a `type` and a `description` (`""` if the file gives none, as for the function's own). Empty for a function that needs no input. Counts an input the function reads without listing it in its own `GIVEN`: a section [`GIVEN`](section-given.md) or an `ASSUME` of the file itself. An `ASSUME` in a module the file imports is not an input of the function: the export check refuses a function that reaches one, and it is listed as `not exportable`, with the reason. |
| `status`      | What came of it, one of the six in the next table.                                                                                                                                                                                                                                                                                                                                                                                                                                                         |

The keys that follow depend on `status`.

| `status`         | Other keys                                                                                                                                     | What it means                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| ---------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `success`        | `value`; `notes` if the run had something to say.                                                                                              | The function needs no input and gave `value`, in the form `l4 batch FILE -i rows.json -e NAME` prints under `result` when `rows.json` is `[{}]`. `value` can be `null` (a `MAYBE` that is `NOTHING`), so read `status`, not `value`, to know there is an answer.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| `needs input`    | none                                                                                                                                           | It has `params`. There is no `value`, and no key called `value` at all.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `refused`        | `reason`                                                                                                                                       | The rule says [`REFUSE`](../control-flow/REFUSE.md) here: it declines to answer, for the reason given. That is an answer, not a failure.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `error`          | `error` (text); `limit` if a [limit](#limits) stopped it; `evaluated` (`false`) if it was not tried because an earlier export stopped the run. | The evaluation failed (a division by zero, a date that does not exist, a missing `TIMEZONE` for `TODAY`, a name that the file and a module it imports both define, which is ambiguous where it is used, a function written as several clauses with no `GIVEN`, which is ambiguous the same way) or went over a limit. `error` is then what went wrong, in the words of the check or of the evaluation. The other exports of the file are still listed.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| `undetermined`   | `undetermined`, an object with `needs` and `message`.                                                                                          | The rule waits on something that is unknown, as `l4 run` reports an undetermined result.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `not exportable` | `reason` (text, as for `refused`; its lines are joined with a newline).                                                                        | The export check refuses the function because an input or its result has a type with no JSON form: a function, an `EVENT`, a `DEONTIC` (a contract rule), a type variable or a type given as an input (a generic rule), a type with no shape yet, or a result L4 could not work out because the rule has no `GIVETH`, and the same inside a record, a `LIST`, a `MAYBE` or an `EITHER`. It also refuses a function that reaches an `ASSUME` that a module the file imports declares, because nothing supplies that `ASSUME`. It is also why `l4 batch` will not run the function and a deployment leaves it out. It is listed with the reason and not evaluated; a function with such an input is `not exportable` and not `needs input`. A mistake that the export check reports as an error (an input spelled like an `ASSUME` that a helper of the function reads, say) is an error of the file: the file does not check and its line says `"ok": false`. |

## Reading a directory of contracts

The commands below find the files with `find -type f -name '*.l4' -print0` and hand them to `xargs -0` after `sort -z`.
`-print0` and `-0` keep a file name that has a space in it in one piece; without them `Supply Agreement 2026.l4` becomes five names of files that do not exist.
`sort -z` fixes the order, so that two runs print their lines in the same order.
`-type f` leaves symbolic links out: a link in a directory that someone else sent can point at any file on your machine, and `l4` reads the file a link points to as it reads a contract.
For a directory of thousands of files, write `xargs -0 -n 200 l4 list-exports`.
One call keeps what it worked out for every file it was given, so its memory grows with the number of files (measured on 2026-12-21 for copies of one 50-line contract in one directory: about 68 MB for 1 file, 145 MB for 50 and 343 MB for 200), and each run of 200 starts afresh.

Which law governs each contract?

```sh
find contracts-example -type f -name '*.l4' -print0 | sort -z | xargs -0 l4 list-exports \
  | jq -r 'select(.ok) | .file as $f | .exports[]
           | select(.name == "governing law" and .status == "success")
           | [$f, .value] | @tsv'
```

```text
contracts-example/harbour-supply.l4	Singapore
contracts-example/lighthouse-licence.l4	Delaware
contracts-example/quayside-lease.l4	England and Wales
```

Which contracts have no `term in months` at all?

```sh
find contracts-example -type f -name '*.l4' -print0 | sort -z | xargs -0 l4 list-exports \
  | jq -r 'select(.ok and (([.exports[].name] | index("term in months")) | not)) | .file'
```

```text
contracts-example/lighthouse-licence.l4
```

Which files could not be read, or do not check, so that they have been left out of both answers?

```sh
find contracts-example -type f -name '*.l4' -print0 | sort -z | xargs -0 l4 list-exports \
  | jq -r 'select(.ok | not) | .file'
```

That prints nothing for these three files.
Ask this one alongside any question you put to a directory: a file that does not check has no exports, so a question about a fact it states answers "none" for it, which is not the same as "it does not say".

## Agree on names across a corpus

`l4 list-exports` finds a fact by the function's name and nothing else.
L4 does not define a vocabulary for contracts, and this command does not either.
A corpus that is read by a script must use the same name for the same fact, in every file: the example uses `governing law`, `term in months` and `notice period in days`, and a corpus could as well use `forum` or `renewal terms`, but those are names the example happens to choose, not names L4 knows.
The spelling must match exactly: `governing law`, `Governing law` and `governing-law` are three names, and a script that asks for the first does not find the others.
Agree, too, on what the value looks like.
A choice's `value` is the constructor's name alone, so two files that each declare their own `Jurisdiction` both give `"Singapore"`; a record's `value` is keyed by the record's type name, so two files that name the type differently give differently shaped values.
`returns` tells you whether two files spell the type the same way.
A shared file that every contract [imports](README.md#import) is one way to keep the names and types in step.

## What it refuses, and what it leaves alone

- **A file it cannot read** gets a line of its own, with `"ok": false` and the reason in `diagnostics`, and the other files are still done.
- **A file that does not check has no exports in its line.** The line says `"ok": false` with the check's messages and `"exports": []`, and the exit status is 1.
- **A function whose result has no JSON form is listed, not evaluated.** Its `status` is `not exportable` and its `reason` says why.
- **It lists a file's own exports only.** A module the file imports has exports of its own, and they are not listed. Run the command on that module to list them.
- **It does not run a function that needs input.** It lists the inputs. To run the function, use [`l4 batch`](../../tutorials/deploying-rules/exporting-rules-for-deployment.md) with the rows you choose.
- **It does not run the file's own `#EVAL`, `#EVALTRACE`, `#CHECK` or `#ASSERT`.** A `#TRACE` or `#CONTRACT` of the file is kept in the copy that is evaluated and is run, as for `l4 batch`; its result is not shown, it costs steps, and a slow one can set off `--eval-timeout` for the whole command. A module the file imports is evaluated as it is for `l4 run`, and its own `#EVAL` directives run, which can take time.

## Limits

Listing a file evaluates its exports, as `l4 run` does, and evaluates them in safe mode (no network calls); list only files you trust.
An evaluation limit applies to each export that is evaluated, as it does to `l4 run` and `l4 batch`.
The flags are theirs, with the same defaults: `--max-steps` (10000000 steps; `none` removes it), `--max-open` (10000 open obligations), `--eval-timeout SECONDS` and `--max-eval-memory-mb MB` (both off unless given), and `--fixed-now ISO8601` (or the `JL4_FIXED_NOW` environment variable) to pin `NOW` and `TODAY`.
`TODAY` needs the file to declare its `TIMEZONE`, or the function that reads it comes to an `error`.

- **A step or obligation limit stops that export only.** Its line says `"status": "error"` and `"limit": "steps"` (or `"obligations"`, `"breaches"`), and the other exports are evaluated.
- **A time or memory limit stops the run.** Nothing after the export that went over is evaluated: the rest of its file, and every later file in the same command, are listed with `"status": "error"`, `"limit": "time"` (or `"memory"`) and `"evaluated": false` for each function that takes no input. The command says so on its error output, and exits 1. To keep one slow file from silencing the rest of a directory, run the command on each file separately, with `xargs -n 1`.
- **The place a limit message names is in a reprinted copy of the file**, called `FILE.exports.l4` (`FILE.exports.1.l4` and so on, if that name is taken): the lines it gives are the copy's, not the file's, as for `l4 batch`.
- **The memory limit can miss.** It did not stop an export that doubles a text 24 times, to 33 million characters, with `--max-eval-memory-mb 50`: that run peaked at 141 MB and gave the value (measured on 2026-12-21; `l4 run` did the same). Do not take it for a guard against a file you have not read.
- **The functions that take no input of one file are evaluated together,** in one run of a copy of the file. If the copy does not check where one export alone would (a name that the file and an import both define), each export is evaluated in a copy of its own, and the one that does not check says why; the others keep their values. The copy is never named as a file you gave or a file that exists. Files in one directory share the check of the modules they import, as for `l4 check` with several files.

## Exit status

| Exit status | When                                                                                                                                                                                 |
| ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 0           | Every file was read and checks, and no function came to `error` or `undetermined`. A `refused` or `needs input` function does not change it.                                         |
| 1           | A file cannot be read or does not check, or a function came to `error` or `undetermined`, or a time or memory limit stopped the run. The lines of the other files are still printed. |

`xargs` itself exits non-zero if any run of the command exits 1 (the manual of GNU `xargs` says 123; the one that comes with macOS gave 1).
A script that wants the lines whatever the status adds `|| true` after the pipeline's `xargs`, and asks the `jq` question above to see which files failed.

## See also

- [`@export`](README.md#export), the annotation that names a function for this command, `l4 batch` and a deployment.
- [Deploy your rules](../../tutorials/deploying-rules/exporting-rules-for-deployment.md), where `l4 batch` and the other uses of `@export` are described.
- [The section `GIVEN`](section-given.md), an input a function reads without listing it.
