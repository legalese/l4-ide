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
  conditions about the same input are compared two at a time; no findings is not a proof (see --help)
```

Every student is already exempt, so the age test at line 17, column 27 changes nothing. Did the author mean something else?

[Find gaps and contradictions](../checking-rules.md#l4-verify-conditions-that-cannot-matter) explains each kind of finding.

## What it can't see

It knows that `age > 18` and `age < 16` exclude each other. It compares two conditions at a time, so it can miss a conflict that takes three, and "no findings" does not prove that a rule is right. [l4 coverage](coverage.md) shows every combination.

Comparing numbers, dates and choices takes the z3 solver, which comes with the VS Code extension and the install script. Without it, only the way conditions are joined with `AND`, `OR` and `NOT` is checked, and the report says so.

## Options

| Option                | What it does                                                                |
| --------------------- | --------------------------------------------------------------------------- |
| `--decision NAME`     | checks only this rule; repeat it for more                                   |
| `--json`              | prints the report as JSON                                                   |
| `--color WHEN`        | `auto`, `always` or `never`                                                 |
| `--max-nodes N`       | how large a rule may be before it is skipped (4096)                         |
| `--no-coalesce-atoms` | treats the same condition in two places as two conditions, which finds less |

## Exit status

| Status | Meaning                                                                                               |
| ------ | ----------------------------------------------------------------------------------------------------- |
| 0      | no findings                                                                                           |
| 1      | the file has an error (the rules that don't use it are still checked), or an option could not be used |
| 2      | at least one finding                                                                                  |

## Related pages

- [Run the checks](../running-checks.md): do the same with Legalese AI
- [l4 coverage](coverage.md) and [l4 prove](prove.md): the other two checks
