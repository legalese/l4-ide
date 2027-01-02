# l4 verify

Finds conditions that can never matter, cases that are never reached, and requirements that nobody can meet. These often point to a mistake in the text itself.

```bash
l4 verify FILE
```

[Find gaps and contradictions](../checking-rules.md#l4-verify-conditions-that-cannot-matter) shows a report and explains each finding.

It compares numbers, dates and choices with the z3 solver, which comes with the VS Code extension and the install script. The report tells you if it is missing.

## Options

| Option                 | What it does                                                                                 |
| ---------------------- | -------------------------------------------------------------------------------------------- |
| `--decision NAME`      | checks only this rule; repeat it for more                                                    |
| `--json`               | prints the report as JSON                                                                    |
| `--format FMT`         | `text` (the default) or `json`; `--format json` is `--json`                                  |
| `-o`, `--output FILE`  | writes the report to a file instead of the screen                                            |
| `--fail-on-may-refuse` | fails the run if any rule may `REFUSE`                                                       |
| `--fixed-now ISO8601`  | sets what `NOW` and `TODAY` are                                                              |
| `--color WHEN`         | `auto`, `always` or `never`                                                                  |
| `--max-nodes N`        | how large a rule may be before it is skipped (4096)                                          |
| `--effort N`           | how hard z3 tries on each combination of conditions (1); the report says where more may help |
| `--no-coalesce-atoms`  | treats the same condition in two places as two conditions, which finds less                  |

## When two conditions are one

Most findings come from a condition that a rule reads in two places.
`l4 verify` takes the two for one condition only where it is sure that both have the same value all through a run.
It is sure of a condition that is built from the inputs of the rule and its section, fixed values, the usual operators, and rules that use nothing else.
It is not sure of a condition that reads the record or the clock, or that uses something it does not follow, such as a local definition that calls itself.
Nor is it sure of an input that is a function, or holds one, since a function may read the record.
In a rule that writes to the record, or works a part out as if at another time, it is not sure of the inputs either.
Everywhere else it takes an input to be a value: what it says does not cover a caller that passes, as an input, an expression which reads or writes the record when it is worked out.

Such a condition is taken by itself in each place.
That can hide a finding, and never makes a false one.
The report says how many conditions of a rule this is, and `--json` gives the number as `takenAlone`.

## Conditions that keep a rule from an error

A rule can stop with an error, as a division by 0 does, or it can `REFUSE`.

- **When `l4 verify` asks whether a condition can go**, it counts an error or a refusal as an answer of its own, beside `TRUE` and `FALSE`.
  So a condition that keeps a rule from one, such as a test for 0 before a division, is not reported as redundant, even where it changes nothing else.
- **When the report says “where the rule answers”**, it means the inputs at which the rule gives `TRUE` or `FALSE`.
  Of the inputs at which the rule stops with an error or refuses, such a sentence says nothing.

Because of this, a condition that could go is sometimes not reported: one beside a part that may stop with an error, where `l4 verify` cannot tell that it never does, such as a call of an input that is a function, or beside a rule that calls itself, unless that rule only walks along a list.
Nor is a part reported whose place in the file cannot be told.

## Exit status

| Status | Meaning                                                                                                         |
| ------ | --------------------------------------------------------------------------------------------------------------- |
| 0      | no findings                                                                                                     |
| 1      | the file has an error, or an option could not be used, or a rule may `REFUSE` and `--fail-on-may-refuse` is set |
| 2      | at least one finding                                                                                            |

A rule that may `REFUSE` is named in the report, but is not a finding, so it leaves the exit status alone unless `--fail-on-may-refuse` is given. A rule whose only `REFUSE` is the prelude's `TBD`, a rule not yet written, does not fail the run even then. `l4 prove FILE --all` shows an input at which a refusal happens.

## Related pages

- [l4 coverage](coverage.md): see every combination of conditions
- [l4 prove](prove.md): be sure of a claim
