# l4 run

Checks a file, then shows the result of every `#EVAL` and tests every `#ASSERT`. Use it to try out rules and to run their tests.

```bash
l4 run FILE
```

`l4 FILE` does the same.

## Example

[late-fee.l4](late-fee.l4)

```bash
l4 run late-fee.l4 --trace none
```

```
Evaluation[1] @ late-fee.l4:16:1-25

Result:
  20


Evaluation[2] @ late-fee.l4:17:1-25

Result:
  50


Evaluation[3] @ late-fee.l4:18:1-35

Result:
  assertion satisfied
```

There is one block for each `#EVAL`, `#ASSERT` or other directive, in the order of the file. `16:1-25` is its place: line 16, columns 1 to 25.

An `#ASSERT` is `satisfied` or `failed`, or could not be answered; [What `#ASSERT` reports](../../../reference/syntax/README.md#what-assert-reports) lists the outcomes.

In a terminal you also see a block that starts with `Info |`. It holds the same results, with any warnings and errors, on standard error. Add `2>/dev/null` to see the results only.

## See how an answer was reached

Change `#EVAL` to `#EVALTRACE` and run the file again:

```
Result:
  20


Trace:
  ┌ `late fee` OF 1000, 12
  │┌ `late fee`
  │└ <function>
  ├ BRANCH
  │   IF `days overdue` AT MOST 0 THEN 0
  │   IF `days overdue` AT MOST 30 THEN `invoice amount` TIMES 0.02
  │   OTHERWISE `invoice amount` TIMES 0.05
  ...
  │┌ `days overdue` AT MOST 0
  │└ FALSE
  ...
  │┌ `days overdue` AT MOST 30
  │└ TRUE
  ├ `invoice amount` TIMES 0.02
  └ 20
```

Read it from the top: the question, then each step, then the answer. 12 days is not "at most 0" but it is "at most 30", so the fee is 2%. [`#EVALTRACE`](../../../reference/syntax/README.md#evaltrace) says more, and [l4 trace](trace.md) draws it as a picture.

Under an ordinary `#EVAL`, `l4 run` prints `Trace:` and `(no trace captured; add #EVALTRACE to the directive)`.
That is not a fault in your file: an `#EVAL` gives the answer only.
In the steps, a line reading `<function>` is a rule being looked up by its name.

Only the text output shows traces: `--json` carries none, whatever `--trace` says.

## Use the results in a script

`--json` prints one JSON object. With [jq](https://jqlang.org), to list each result and its place:

```bash
l4 run late-fee.l4 --json 2>/dev/null | jq -r '.results[] | "\(.range)  \(.value)"'
```

```
late-fee.l4:16:1-25  20
late-fee.l4:17:1-25  50
late-fee.l4:18:1-35  true
```

| Key           | What it holds                                                      |
| ------------- | ------------------------------------------------------------------ |
| `ok`          | `true` when the exit status is 0                                   |
| `results`     | one entry for each directive, with its `kind`, `range` and `value` |
| `diagnostics` | the messages, as text                                              |

| `kind`      | `value`                                                                                           |
| ----------- | ------------------------------------------------------------------------------------------------- |
| `value`     | the result, as text                                                                               |
| `assertion` | `true`, `false`, or `null` when it could not be answered; `error` or `refused` says why           |
| `error`     | what went wrong                                                                                   |
| `refused`   | `null`; `reason` says why the rule [refuses to answer](../../../reference/control-flow/REFUSE.md) |

## Options

| Option                | What it does                                                                                                       |
| --------------------- | ------------------------------------------------------------------------------------------------------------------ |
| `--trace none`        | leaves out the `Trace:` part, which also makes a long run faster                                                   |
| `--json`              | prints the results as one JSON object, without traces                                                              |
| `--max-obligations N` | stops a contract that comes to have more than N duties open at once (10000)                                        |
| `--max-memory MB`     | raises or lowers together the limits on very large rules (500); see [Very large rules](README.md#very-large-rules) |
| `--fixed-now TIME`    | sets the time that `NOW` and `TODAY` use, such as `2025-01-31T15:45:30Z`                                           |

It also takes `--max-open`, `--max-steps`, `--eval-timeout` and `--max-eval-memory-mb`: see [Stopping a line that runs too long](run.md#stopping-a-line-that-runs-too-long).

## Exit status

| Status | Meaning                                                                                                                                 |
| ------ | --------------------------------------------------------------------------------------------------------------------------------------- |
| 0      | everything worked                                                                                                                       |
| 1      | the file or an import has an error, an `#ASSERT` failed, a directive hit an error such as a division by zero, or a limit stopped a line |

Warnings do not fail a run, and neither does an `#ASSERT` that a rule refuses to answer. To catch those in CI, also search the output for `assertion refused`.
An `@export` that cannot be published, such as one that takes a function, is a warning, so it doesn't make `l4 run` fail either.

## Stopping a line that runs too long

A rule can be written so that working it out never ends: a function that keeps calling itself, or obligations that keep starting more obligations.
L4 stops any one `#EVAL`, `#ASSERT` or `#TRACE` that takes more than 10,000,000 steps (each function applied, and each contract handed the events, is one step), has more than 10,000 obligations open at once, or would join more than 10,000 failures into one breach. It says which, and names the rule it stopped in and its place (only the place, when that is in a file this one imports, such as the prelude); the [error messages](../../../reference/errors/README.md#it-took-more-than-so-many-steps) page explains each.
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
`--max-memory` is another option: it raises or lowers the limits on [very large rules](README.md#very-large-rules), and stops nothing by itself.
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

## Several files at once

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

## The list headed "Norm log"

If a file asks whether a duty was ever failed or is still outstanding (`EVER FAILED`, `OUTSTANDING` and [the like](../../../reference/regulative/norm-log-read.md)), the result of each `#TRACE` has a list under it, headed `Norm log:`.
It shows the record that the question is answered from: when each duty began (`armed`), and what became of it. It is not an error.

## When there are no results

- **The file, or a file it imports, has an error.** Nothing runs until it is fixed, unless the only error, anywhere in that chain of imports, is an `IMPORT` that finds no module. [An imported module has errors](../../../reference/errors/README.md#import-module-has-errors) helps you find it.
- **A web request failed.** When a `FETCH` or `POST` can't reach its server, no directive in the file shows a result. Keep the ones that make requests in a file of their own.

## Related pages

- [l4 check](check.md): find errors without running anything
- [l4 batch](batch.md): run one rule on many cases
- [Test your rules](../testing-your-rules.md): how to write `#EVAL`, `#ASSERT` and `#TRACE`
