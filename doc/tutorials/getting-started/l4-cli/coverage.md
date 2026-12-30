# l4 coverage

Lists every case a rule can be in, with an example of each and the rule's answer. Use it to see the cases you did not think to test.

```bash
l4 coverage FILE
```

[Find gaps and contradictions](../checking-rules.md#l4-coverage-every-case-with-an-example) shows a report and how to read it.

It needs the z3 solver, which comes with the VS Code extension and the install script. If you [built `l4` yourself](README.md#build-from-source), install z3 too.

## Common tasks

- **Look at one rule:** `l4 coverage rules.l4 --decision 'the tax on'`
- **Turn a case into a test:** copy its input into an [`#ASSERT`](../testing-your-rules.md), with the answer the law intends.
- **Cover a rule with many conditions.** With more than 12, the report leaves some out and names them. Move a group of conditions to a rule of its own to cover them all.
- **Cover a rule that is `not covered`.** The report says why, and what to change.

## Options

| Option              | What it does                                                |
| ------------------- | ----------------------------------------------------------- |
| `--decision NAME`   | covers only this rule; repeat it for more                   |
| `--all`             | shows every example, where the report would say `(+2 more)` |
| `--depth N`         | how many steps to follow a rule that calls itself (20)      |
| `--timeout SECONDS` | how long the solver may take for each question (10)         |
| `--json`            | prints the report as JSON                                   |
| `--color WHEN`      | `auto`, `always` or `never`                                 |
| `--fixed-now TIME`  | sets the time that `NOW` and `TODAY` use                    |

## Exit status

| Status | Meaning                                                         |
| ------ | --------------------------------------------------------------- |
| 0      | every case is decided                                           |
| 1      | the file has an error, or a file or an option could not be used |
| 2      | a case is `UNDECIDED`                                           |
| 3      | some conditions were left out, or a rule was not covered        |

## Related pages

- [l4 verify](verify.md): find conditions that can never matter
- [l4 prove](prove.md): be sure of a claim
