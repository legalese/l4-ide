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
