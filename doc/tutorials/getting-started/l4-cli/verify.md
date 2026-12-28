# l4 verify

Finds conditions that can never matter, cases that are never reached, and requirements that nobody can meet. These often point to a mistake in the text itself.

```bash
l4 verify FILE
```

## Example

[checking-rules-example.l4](../checking-rules-example.l4)

```bash
l4 verify checking-rules-example.l4
```

```
l4 verify  checking-rules-example.l4

  `is exempt`  1 finding
    redundant  17:27  `is a student` AND `is under 25`
                      already covered by the alternatives beside it, so it admits nothing new

  2 decisions checked: 1 finding in 1 decision
  no findings is not a proof (see --help)
```

Every student is already exempt, so the age test at line 17, column 27 changes nothing. Did the author mean something else?

[Find gaps and contradictions](../checking-rules.md#l4-verify-conditions-that-cannot-matter) explains each kind of finding.

## No findings?

That is a good sign, not a proof. `l4 verify` finds numbers, dates and choices that exclude each other, such as `age > 18` and `age < 16`. What it cannot work out, such as the length of a text, it takes to be possible. Use [l4 coverage](coverage.md) to see every combination, and [l4 prove](prove.md) to be sure of a claim.

To compare numbers, dates and choices, `l4 verify` needs the z3 solver, which comes with the VS Code extension and the install script. The report tells you if it is missing.

## Rules that may refuse

The report names each rule that has a `REFUSE` in it, or in a rule it uses:

```
  `may sign` may REFUSE: minors are not covered
```

Is that what the law leaves open, or a part you still have to write? `l4 prove FILE --all` shows an input at which it happens.

## Options

| Option                | What it does                                                                                 |
| --------------------- | -------------------------------------------------------------------------------------------- |
| `--decision NAME`     | checks only this rule; repeat it for more                                                    |
| `--json`              | prints the report as JSON                                                                    |
| `--color WHEN`        | `auto`, `always` or `never`                                                                  |
| `--max-nodes N`       | how large a rule may be before it is skipped (4096)                                          |
| `--effort N`          | how hard z3 tries on each combination of conditions (1); the report says where more may help |
| `--no-coalesce-atoms` | treats the same condition in two places as two conditions, which finds less                  |

## Exit status

| Status | Meaning                                                                                               |
| ------ | ----------------------------------------------------------------------------------------------------- |
| 0      | no findings                                                                                           |
| 1      | the file has an error (the rules that don't use it are still checked), or an option could not be used |
| 2      | at least one finding                                                                                  |

## Related pages

- [Run the checks](../running-checks.md): do the same with Legalese AI
- [l4 coverage](coverage.md) and [l4 prove](prove.md): the other two checks
