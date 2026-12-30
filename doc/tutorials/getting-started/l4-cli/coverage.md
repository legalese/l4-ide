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
- **Check a deadline.** For a condition that depends on a date, the report shows the day it changes, with the day before and the day after. Compare these with what the law says about the last day.

  ```text
  the days around the edge of c1, at the notice = 29 December 2004
    the reply = 27 January 2005  T  gives "in time"
    the reply = 28 January 2005  T  gives "in time"
    the reply = 29 January 2005  F  gives "late"
  ```

- **Decide what a missing day means.** One month after 31 January, or the 18th birthday of someone born on 29 February, is a day that may not exist. `add months` and `add years` take the last day of the month. The report says where taking the next day would change a condition, so that you can check what the law intends.
- **Cover the conditions that are `left out`.** The report names them. It leaves some out when a rule has more than 12, or when they are inside a local definition or function with inputs of its own. Move them to a rule of their own to cover them all.
- **Look at longer lists.** When the report says that a combination may be missing, raise `--depth`.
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
| 2      | a case is `UNDECIDED`, or one may be missing                    |
| 3      | some conditions were left out, or a rule was not covered        |

## Related pages

- [l4 verify](verify.md): find conditions that can never matter
- [l4 prove](prove.md): be sure of a claim
