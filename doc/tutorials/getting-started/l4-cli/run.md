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

Read it from the top: the question, then each step, then the answer. 12 days is not "at most 0" but it is "at most 30", so the fee is 2%. [What `#EVALTRACE` shows](../../../reference/syntax/README.md#what-evaltrace-shows) says more, and [l4 trace](trace.md) draws it as a picture.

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

| Option             | What it does                                                                                    |
| ------------------ | ----------------------------------------------------------------------------------------------- |
| `--trace none`     | leaves out the `Trace:` part, which also makes a long run faster                                |
| `--json`           | prints the results as one JSON object, without traces                                           |
| `--max-memory MB`  | how large one rule may get, in memory (500); see [Very large rules](README.md#very-large-rules) |
| `--fixed-now TIME` | sets the time that `NOW` and `TODAY` use, such as `2025-01-31T15:45:30Z`                        |

## Exit status

| Status | Meaning                                                                                                         |
| ------ | --------------------------------------------------------------------------------------------------------------- |
| 0      | everything worked                                                                                               |
| 1      | the file or an import has an error, an `#ASSERT` failed, or a directive hit an error such as a division by zero |

Warnings do not fail a run, and neither does an `#ASSERT` that a rule refuses to answer. To catch those in CI, also search the output for `assertion refused`.

## When there are no results

- **The file, or a file it imports, has an error.** Nothing runs until it is fixed. [An imported module has errors](../../../reference/errors/README.md#import-module-has-errors) helps you find it.
- **A web request failed.** When a `FETCH` or `POST` can't reach its server, no directive in the file shows a result. Keep the ones that make requests in a file of their own.

## Related pages

- [l4 check](check.md): find errors without running anything
- [l4 batch](batch.md): run one rule on many cases
- [Test your rules](../testing-your-rules.md): how to write `#EVAL`, `#ASSERT` and `#TRACE`
