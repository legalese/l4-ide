# l4 batch

Runs one rule on many cases and gives you one result for each. Use it to test a rule against past decisions, or to work through a spreadsheet.

```bash
l4 batch FILE --inputs CASES
```

The rule needs [`@export`](../../../reference/syntax/README.md#export) above it. The cases are a `.csv`, `.json` or `.yaml` file.

## Example

The rule is `late fee` in [the example file](README.md#try-it). Its inputs are `invoice amount` and `days overdue`, so those are the column names in `invoices.csv`:

```
invoice amount,days overdue
1000,12
1000,45
2500,0
```

```bash
l4 batch late-fee.l4 --inputs invoices.csv
```

```
{"diagnostics":[],"input":{"days overdue":12,"invoice amount":1000},"output":[{"result":20,"trace":null}],"status":"success"}
{"diagnostics":[],"input":{"days overdue":45,"invoice amount":1000},"output":[{"result":50,"trace":null}],"status":"success"}
{"diagnostics":[],"input":{"days overdue":0,"invoice amount":2500},"output":[{"result":0,"trace":null}],"status":"success"}
```

The same cases in JSON:

```json
[
  { "invoice amount": 1000, "days overdue": 12 },
  { "invoice amount": 1000, "days overdue": 45 },
  { "invoice amount": 2500, "days overdue": 0 }
]
```

## Common tasks

**Check the cases first.** This finds missing and mistyped values without running the rule:

```bash
l4 batch late-fee.l4 --inputs invoices.csv --validate-only --continue-on-error
```

**Run every case, even when some fail.** Without `--continue-on-error`, the run stops at the first case that fails:

```bash
l4 batch late-fee.l4 --inputs invoices.csv --continue-on-error
```

**Get a plain table,** using [jq](https://jqlang.org):

```bash
l4 batch late-fee.l4 --inputs invoices.csv |
  jq -r '[.input["invoice amount"], .input["days overdue"], .output[0].result] | @csv'
```

```
1000,12,20
1000,45,50
2500,0,0
```

**Show only the cases that failed:**

```bash
l4 batch late-fee.l4 --inputs invoices.csv --continue-on-error |
  jq -c 'select(.status == "error") | {input, diagnostics}'
```

**Save a file for a spreadsheet.** The `output` column holds the result as JSON text:

```bash
l4 batch late-fee.l4 --inputs invoices.csv --format csv --output results.csv
```

## Options

| Option                      | What it does                                                                                    |
| --------------------------- | ----------------------------------------------------------------------------------------------- |
| `-i`, `--inputs FILE`       | the cases; `-` reads them from standard input                                                   |
| `--input-format FORMAT`     | `csv`, `json` or `yaml`; needed with `-` or another file extension                              |
| `-e`, `--entrypoint NAME`   | which rule to run; otherwise the `@export default` rule, or the first `@export` in the file     |
| `-c`, `--continue-on-error` | goes on after a case that fails                                                                 |
| `--validate-only`           | checks the cases without running the rule                                                       |
| `-f`, `--format FORMAT`     | `ndjson` (one JSON object on each line, the default), `json`, `csv` or `yaml`                   |
| `-o`, `--output FILE`       | writes the results to a file                                                                    |
| `--max-memory MB`           | how large one rule may get, in memory (500); see [Very large rules](README.md#very-large-rules) |
| `--fixed-now TIME`          | sets the time that `NOW` and `TODAY` use                                                        |

## Read the results

| Key           | What it holds                                                   |
| ------------- | --------------------------------------------------------------- |
| `input`       | the case, as the rule read it                                   |
| `output`      | a list with one `result`, or `null` when there is none          |
| `status`      | `success`, `error` or `refused`                                 |
| `diagnostics` | what went wrong, or why the rule refused; empty for a `success` |

`refused` means that the rule [declined to answer](../../../reference/control-flow/REFUSE.md). That is a result, not an error, so the run goes on.

With `--validate-only`, each line has `input`, a `status` of `valid` or `invalid`, and `errors`.

## Write the values

| Input type                                       | In JSON or YAML                             | In a CSV cell  |
| ------------------------------------------------ | ------------------------------------------- | -------------- |
| `NUMBER`                                         | `1.5`                                       | `1.5`          |
| `BOOLEAN`                                        | `true`                                      | `true`         |
| `STRING`                                         | `"018956"`                                  | `018956`       |
| `DATE`                                           | `"2026-10-13"`                              | `2026-10-13`   |
| `MAYBE`                                          | the value, or `null`, or leave it out       | leave it empty |
| a choice, such as `Yes` from `IS ONE OF Yes, No` | `"Yes"`                                     | `Yes`          |
| a choice with fields, such as `Card`             | `{"Card": {"card fee": 2}}`                 | not possible   |
| a record                                         | its fields: `{"name": "Ann", "age": 30}`    | not possible   |
| a list                                           | `[1, 2, 3]`                                 | not possible   |
| `EITHER`                                         | `{"LEFT": ["late"]}` or `{"RIGHT": [2000]}` | not possible   |

- **An empty CSV cell means "not given".** That is an error, unless the input is a `MAYBE`. To give an empty text, use JSON: `""`.
- **Codes keep their zeros:** `018956` stays as it is when the input is a `STRING`.
- **Choices are spelled exactly,** capitals included: `yes` is not `Yes`.
- **Write dates as year-month-day.** `03/04/2026` is read as 3 April.
- **Results use the same forms,** but a record has its type's name around it: `{"Person": {"name": "Ann", "age": 30}}`.

## Exit status

| Status | Meaning                                                                        |
| ------ | ------------------------------------------------------------------------------ |
| 0      | no case failed; some may be `refused`                                          |
| 1      | a case was an `error` or `invalid`, or the command could not start (see below) |

## When it does not start

The reason is a line that starts with `Error:`. It is on standard output, where the results go, so a script should look at the exit status before it reads the output.

| Message                                | What to do                                                           |
| -------------------------------------- | -------------------------------------------------------------------- |
| `no @export functions found in module` | put `@export` above the rule                                         |
| `no @export function named '…' found`  | check the spelling after `--entrypoint`, and leave out the backticks |
| `type checking failed`                 | fix the rules; [l4 check](check.md) shows the errors                 |
| `failed to parse inputs`               | fix the cases file; for a CSV file, the message names the line       |
| `… cannot be deployed, because …`      | `l4 batch` runs only rules that can be deployed, so not a contract   |

## Good to know

- **`valid` means the rule can read the case,** down to every field of a record and every item of a list. The rule itself is not run, so it can still fail or refuse when you run the case.
- **CSV files must be UTF-8.** In Excel, save as "CSV UTF-8". Any other encoding stops the run at the first letter it can't read.
- **Large runs take time.** Each case checks the rules file again.
- **Every case fails with the same `parse` error?** Then the cause is the rules file. A text used as a condition, such as `a AND "and also" AND b`, does this.

## Related pages

- [l4 run](run.md): run the examples written in the file itself
- [Deploy your rules](../../deploying-rules/exporting-rules-for-deployment.md): `@export`, and calling a rule over the web
