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
{"diagnostics":[],"input":{"days overdue":12,"invoice amount":1000},"output":[{"result":20,"trace":null}],"presumed":[],"status":"success"}
{"diagnostics":[],"input":{"days overdue":45,"invoice amount":1000},"output":[{"result":50,"trace":null}],"presumed":[],"status":"success"}
{"diagnostics":[],"input":{"days overdue":0,"invoice amount":2500},"output":[{"result":0,"trace":null}],"presumed":[],"status":"success"}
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

| Option                      | What it does                                                                                                       |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| `-i`, `--inputs FILE`       | the cases; `-` reads them from standard input                                                                      |
| `--input-format FORMAT`     | `csv`, `json` or `yaml`; needed with `-` or another file extension                                                 |
| `-e`, `--entrypoint NAME`   | which rule to run; otherwise the `@export default` rule, or the first `@export` in the file                        |
| `-c`, `--continue-on-error` | goes on after a case that fails                                                                                    |
| `--validate-only`           | checks the cases without running the rule                                                                          |
| `-f`, `--format FORMAT`     | `ndjson` (one JSON object on each line, the default), `json`, `csv` or `yaml`                                      |
| `-o`, `--output FILE`       | writes the results to a file                                                                                       |
| `--max-memory MB`           | raises or lowers together the limits on very large rules (500); see [Very large rules](README.md#very-large-rules) |
| `--fixed-now TIME`          | sets the time that `NOW` and `TODAY` use                                                                           |
| `--presumption MODE`        | `soft` (the default) or `hard`: see [Facts a case leaves out](#facts-a-case-leaves-out)                            |

It also takes `--max-open`, `--max-steps`, `--eval-timeout` and `--max-eval-memory-mb`: see [Stopping a line that runs too long](run.md#stopping-a-line-that-runs-too-long).
A row that goes over a time or memory limit stops the batch, even with `--continue-on-error`.

## How values are read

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

## How results are written

In a `result`, a choice that carries data is written as a deployed rule answers it, an object with one key, the choice's name, holding its fields by name, `{"Card": {"card fee": 2}}`, which is the form a parameter of that type is read in, so such a result can be given back as a case.
A record is written the same way, `{"Pair": {"left": 5, "right": 6}}`, while a record parameter is read from its fields alone, `{"left": 5, "right": 6}`.
An `EITHER` is `{"RIGHT": [value]}` or `{"LEFT": [value]}`, a `MAYBE` is its value or `null`, and a choice that carries nothing is its name.

## Facts a case leaves out

A fact can have a usual value: a rebuttable presumption that holds unless the case says otherwise.
Write the fact as a `MAYBE`, and say in the rule what to use when there is nothing; [Defaults without `TYPICALLY`](../../../reference/types/defaults-without-typically.md) shows the recipes.
When a case leaves a `MAYBE` fact out, `l4 batch` reads it as `NOTHING`, the rule uses the usual value, and the line says so under `presumed`.
`TYPICALLY`, the older way to write a usual value, has been removed from L4 (see [`TYPICALLY`](../../../reference/types/TYPICALLY.md)).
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

- **A fact may be left out wherever it is written**: as a rule's own input, as a field of a record the rule takes as an input, or on a section `GIVEN` (the `GIVEN` indented under the `§` heading, which declares a fact once for every rule in the section; see [The section `GIVEN`](../../../reference/syntax/section-given.md)). A field is listed by its path, such as `lease.grace period`.
  A **record** is a bundle of named facts, such as an invoice with an `amount` and `days overdue`.
- **Leaving the name out of the case is leaving the fact out.** In a CSV file, a blank cell means the same, exactly as a column missing from the file does: an empty cell, a cell holding only spaces, or a quoted `""`. That holds for every kind of fact, a `STRING` included, so CSV cannot carry an empty or all-space text: to pass one, use JSON or YAML, which write a string as a string. So a `MAYBE` fact is `NOTHING`, and any other fact is missing, which makes the line an error that says `Missing required field` and names it. One file can let one row take the usual value while the next row supplies its own. A blank line is not a case, and neither is a line holding only spaces or tabs; a quoted `"   "` is a case whose one cell is empty. A line with more or fewer cells than the header is an error that names its line number, because a cell missing from a short line would otherwise leave a fact out without anyone having said so. A file saved as Excel's "CSV UTF-8", which starts with an invisible byte-order mark, reads the same as one without, and so does a file with Windows line ends.
- **`null` is not leaving it out, except for a `MAYBE` fact.** In JSON and YAML, `null` means _not known_, and a fact that is not known is not left out: the line is an error that names the fact. That holds for every fact that is not a `MAYBE`. In `l4 batch`, `{}` given as a fact's value means the same as `null`, a fact that is a record included, and so does `{}` as an item of a list.
  A `MAYBE` fact given `null`, or `{}`, is `NOTHING`: the rule falls back to its usual value, the line does not list the fact under `presumed`, and `--presumption hard` accepts it.
  The decision service reads a `{}` differently only for a `BOOLEAN` fact at the top level of the request: [its documentation](../../../../jl4-service/README.md#missing-and-uncertain-inputs) sets the two side by side.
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
  A **`WITH` call** is a call that gives a rule's inputs by name, as in `scaled WITH base IS 10`; `WITH` also builds a record (see [`WITH`](../../../reference/functions/WITH.md)).
  A call that gives its inputs by position cannot leave one out: the input is still missing.
  A `MAYBE` input cannot be left out of such a call either: the call says `NOTHING`.
- **A `MAYBE` field that the rules read from JSON text with `JSONDECODE`, where the text leaves it out, is listed too, whether `presumption` is `soft` or `hard`.**
  An entry that begins `JSONDECODE` is a fact the rules took themselves, which the case may have supplied if the JSON text is its own; a `MAYBE` input that a call inside the rules gives as `NOTHING` is not listed.

To see what the rules establish without any usual values, pass `--presumption hard` (the switch is named for the usual value, which is a presumption). Every fact must then be in the case. A line that leaves facts out is an error naming every one of them, and `--validate-only` reports them the same way. That includes a fact the rules would never have read for that case: `l4 batch` checks that every fact is there before it runs the rules, so with `--presumption hard`, `{"is adult": false}` is an error naming `has capacity`, although someone who is not an adult cannot contract whatever their capacity. The switch reaches only what a case can supply: a record the rules decode with `JSONDECODE` still has a `MAYBE` field that the text leaves out filled with `NOTHING`, whether the JSON is written in the rules or is text the case sent, and whether `presumption` is `soft` or `hard` the line lists it under `presumed` as `JSONDECODE <type>: <field>`; the switch does not withdraw it. The default is `--presumption soft`.

`presumed` appears in every output format, on every line that was evaluated, including one that ended in an error. With `--format csv` it is a column holding the same list as compact JSON, `[]` when nothing was presumed; a list rather than names joined by a separator, because a name may itself contain a comma or a semicolon. `--validate-only` does not evaluate the rules, so its lines have no `presumed`.

A rule that overrides a section `GIVEN` for part of a calculation runs under `l4 batch` and gives what `#EVAL` gives.
Take these rules (a section `GIVEN` can no longer carry a usual value; see [Defaults without `TYPICALLY`](../../../reference/types/defaults-without-typically.md#what-has-no-replacement-yet)):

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
- **Two section `GIVEN`s of one name, in a section and in a section inside it, that one rule reaches, are refused.** `#EVAL` answers such a module; `l4 batch` stops with `There are multiple definitions for the identifier r`, even when the rule overrides one of them. `--validate-only` refuses it too, with the checker's errors, because it writes the same input record.

## What each line says

Every case that is run produces one line, or one item with `--format json`, `yaml` or `csv`, with five keys:

- `input` is the case as the rules read it: a CSV cell is shown as the number, boolean or text it was read as, and a blank cell that was left out is not shown.
- `output` is what the rules came to for the case: a list holding one `result`, or `null` when no answer could be reached at all.
- `status` says how the case went, as below.
- `presumed` lists the usual values the answer rests on (see above).
- `diagnostics` is the list of messages for a case that did not succeed, and `[]` for one that did.

`status` is one of four words:

- `success`: the rules gave an answer.
- `error`: the rules could not be run on the case, or raised an error. A fact is missing or `null`, a value cannot be read as the type the fact declares, a CSV line has the wrong number of cells, or the rules themselves failed (the `result` is then an object holding the message); `diagnostics` says which. The batch stops after the first such case unless you pass `--continue-on-error`; a case that goes over a time or memory limit stops it even then ([Stopping a line that runs too long](run.md#stopping-a-line-that-runs-too-long)).
- `undetermined`: the rules need a fact the case does not supply (see [Needed the value of an assumed term](../../../reference/errors/README.md#needed-the-value-of-an-assumed-term)), or the answer holds one, as a whole, as a field of a record or as a member of a list: the `output` then names what is needed under `undetermined`, and never has the text `<assumed:late>` where a boolean, a number or a field should be. The batch carries on.
- `refused`: the rules declined to answer this case, and `diagnostics` says why. That is an answer, not a failure, and the batch carries on. A case turned away before the rules ran is an `error`, not `refused`.

The command exits with status 0 when every case was `success` or `refused`, and 1 when any case was `error` or `undetermined`, once every case that was going to run has run.

## Checking cases without running them

`--validate-only` checks each case against the facts the rules need, and does not evaluate the rules. Its lines have three keys, not five: `input`, `status` (`valid` or `invalid`) and `errors`, the list of problems, which is `[]` for a valid case. The problems are the ones a run reports under `diagnostics`, so `errors` is how a validation line says what `diagnostics` says in a run. A case that could not be read at all, such as a CSV line with the wrong number of cells, is `invalid` here and `error` in a run. The command exits with status 1 when any case is `invalid`, and `--continue-on-error` works as it does in a run.
`valid` says that the case can be read as the rules' inputs, and nothing about what the rules then cost: `--eval-timeout` and `--max-eval-memory-mb` are for the run, so a `valid` case can still go over one when it is run.
`--validate-only` decodes each case and reads none of it out, as a run reads only what its rules use, so a long list that the rules never read does not make a case `invalid` under either.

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

## What the rules and the file have to be

`l4 batch` does not run your rules file as it stands. It checks the file, prints the checked module back as source with its directives taken out, and for each case adds a small wrapper that reads the case and applies the exported function; then it checks and runs that text. Five things follow.

- **The printed module has to be valid source.** If it is not, every case is an `error` line with the parser's message, and the cause is the rules file and not the cases. One shape that does this is a bare quoted string used as a condition inside a boolean expression, such as `a AND "and also" AND TRUE`.
- **An exported function whose `MAYBE` input is followed by another input cannot be run.** The wrapper it needs is not valid, and every case is an `error` line. Put the `MAYBE` input last.
- **An exported function whose input is a record, an enumeration or a list of one may not run when the file declares another type of the same name in a different section.** Whether it fails depends on where the sections fall: the wrapper is added after the printed module, so, as far as the code has been read, it sits in the file's last section and looks the type's name up from there. When it fails, every case that is run is an `error` line (`check/type-mismatch` or `check/ambiguous-type`) and the exit status is 1, and without `--continue-on-error` the run stops at the first. The same file runs under `l4 run`. Give the two types different names.
- **Every case checks the whole module again,** and the modules it imports, so a large rules file with many cases takes time.
- **A CSV file has to be UTF-8** (in Excel, save as "CSV UTF-8"). A file in another encoding stops the command at the first bad byte, with an error message from the Haskell runtime and a backtrace, exit status 1, and no `Error:` line; in the default streaming output, the cases before the bad byte have already run and printed.

## When the command cannot start

If `l4 batch` cannot read the cases or the rules, it prints no line for any case and exits with status 1. It says why in one plain line that starts `Error:`, on standard output, which is where the case lines go, so a script that reads the output as JSON should look at the exit status before it parses:

- `Error: failed to parse inputs: …` for a cases file that is not valid JSON, YAML or CSV; for a CSV file it names the line, as in `` line 2 of the CSV file is not valid CSV, near `"c` ``, an empty CSV file is said to be empty, and a quote that opens a cell and is never closed is refused at the line where it opens;
- `Error: --input-format is required when the extension can't be inferred (e.g. reading from stdin)`;
- `Error: type checking failed` for rules that do not type-check, or that import a file that cannot be used, with the type errors themselves on standard error;
- `Error: no @export functions found in module`, or `Error: no @export function named 'name' found` when `--entrypoint` names one that is not there.

A cases file or a rules file that does not exist ends the command with the operating system's message on standard error instead.

A rule that cannot be deployed, such as a contract, stops the command the same way.

## Related pages

- [l4 run](run.md): run the examples written in the file itself
- [Deploy your rules](../../deploying-rules/exporting-rules-for-deployment.md): `@export`, and calling a rule over the web
