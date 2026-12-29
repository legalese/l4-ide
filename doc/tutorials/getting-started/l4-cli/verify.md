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
l4 verify — propositional consistency of the boolean decision skeleton
file: checking-rules-example.l4
atom coalescing: ON (identical leaves merged by the wizard's stable atomId)

`the tax on`  — NOT ANALYSED: Can only visualize, as a ladder diagram, a DECIDE that returns a boolean.
`is exempt`  (3 atoms, 8 ladder nodes) — 1 finding(s)
    [vacuous-guard] at body.and[1].or[1], written at 17:27
      this alternative is already covered by the ones it is joined with, so it admits nothing new.
      atoms: is a student, is under 25

1 decision(s) analysed, 1 skipped, 1 finding(s).
...
```

Every student is already exempt, so the age test at line 17, column 27 changes nothing. Did the author mean something else?

[Find gaps and contradictions](../checking-rules.md#l4-verify-conditions-that-cannot-matter) explains each kind of finding.

## What it can't see

It looks only at how conditions are joined with `AND`, `OR` and `NOT`. It does not know that `age > 18` and `age < 16` exclude each other, so "no findings" does not prove that a rule is right. [l4 coverage](coverage.md) does look at the numbers.

## Options

| Option                 | What it does                                                                |
| ---------------------- | --------------------------------------------------------------------------- |
| `--decision NAME`      | checks only this rule; repeat it for more                                   |
| `--format FORMAT`      | `text` (the default) or `json`                                              |
| `-o`, `--output FILE`  | writes to a file                                                            |
| `--fail-on-may-refuse` | exits 1 if any rule may refuse                                              |
| `--max-nodes N`        | how large a rule may be before it is skipped (4096)                         |
| `--no-coalesce-atoms`  | treats the same condition in two places as two conditions, which finds less |

It also takes `--fixed-now`, `--max-open`, `--max-steps`, `--eval-timeout` and `--max-eval-memory-mb`.

A rule that may refuse is checked like any other, and marked `MAY REFUSE`. [Find gaps and contradictions](../checking-rules.md#l4-verify-conditions-that-cannot-matter) says more.

## Exit status

| Status | Meaning                                                                                                               |
| ------ | --------------------------------------------------------------------------------------------------------------------- |
| 0      | no findings                                                                                                           |
| 1      | at least one finding, a rule that may refuse under `--fail-on-may-refuse`, or the file or an option could not be used |

## Related pages

- [Run the checks](../running-checks.md): do the same with Legalese AI
- [l4 coverage](coverage.md) and [l4 prove](prove.md): the other two checks
