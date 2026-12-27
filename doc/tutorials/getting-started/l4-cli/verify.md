# l4 verify

Finds conditions that can never matter in your yes-or-no rules, and requirements that nobody can meet. These often point to a mistake in the text itself.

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

  1 decision checked: 1 finding in 1 decision
  skipped 1 decision that does not return BOOLEAN
  a propositional check: conditions are opaque atoms, so silence is not a proof (see --help)
```

Every student is already exempt, so the age test at line 17, column 27 changes nothing. Did the author mean something else?

[Find gaps and contradictions](../checking-rules.md#l4-verify-conditions-that-cannot-matter) explains each kind of finding.

## What it can't see

It looks only at how conditions are joined with `AND`, `OR` and `NOT`. It does not know that `age > 18` and `age < 16` exclude each other, so "no findings" does not prove that a rule is right. [l4 coverage](coverage.md) does look at the numbers.

## A rule that may refuse

A rule with a `REFUSE` in reach, in it or in a rule it calls, can end in a refusal instead of an answer.
`l4 verify` checks it like any other and marks it `MAY REFUSE`, with each reason, and its "no findings" reads "no findings where it answers".
By default the mark does not change the exit status; `--fail-on-may-refuse` makes it fail the run, as a finding does.
[Find gaps and contradictions](../checking-rules.md#l4-verify-conditions-that-cannot-matter) and [`REFUSE`](../../../reference/control-flow/REFUSE.md#l4-verify) have the details.

## Options

| Option                 | What it does                                                                |
| ---------------------- | --------------------------------------------------------------------------- |
| `--decision NAME`      | checks only this rule; repeat it for more                                   |
| `--json`               | prints the report as JSON                                                   |
| `--color WHEN`         | `auto`, `always` or `never`                                                 |
| `--max-nodes N`        | how large a rule may be before it is skipped (4096)                         |
| `--no-coalesce-atoms`  | treats the same condition in two places as two conditions, which finds less |
| `--fail-on-may-refuse` | exits 2 for a rule that may refuse, as for a finding                        |

## Exit status

| Status | Meaning                                                                     |
| ------ | --------------------------------------------------------------------------- |
| 0      | no findings                                                                 |
| 1      | the file or an option could not be used                                     |
| 2      | at least one finding, or a rule that may refuse with `--fail-on-may-refuse` |

## Related pages

- [Run the checks](../running-checks.md): do the same with Legalese AI
- [l4 coverage](coverage.md) and [l4 prove](prove.md): the other two checks
