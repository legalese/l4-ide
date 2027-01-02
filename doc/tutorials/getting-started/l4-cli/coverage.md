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
- **Check a limit or a deadline.** Where a condition turns on an amount, a date or a time, the report shows the two values between which it changes. Is the last day still in time? Is "more than" what the law says, or "at least"? If there are values at which the answer changes too, the report shows those.

  ```text
  the edge of c1, at the notice = 15 January 2025
    the reply = 14 February 2025  T  gives "in time"
    the reply = 15 February 2025  F  gives "late"
  ```

- **Decide what a missing day means.** One month after 31 January, or the 18th birthday of someone born on 29 February, is a day that may not exist. Where several days then have the same last day, or the same birthday, the report names them:

  ```text
  c1 changes on the same day for born = 28 February 2000 and 29 February 2000
    the day = 27 February 2018  F  gives "minor"
    the day = 28 February 2018  T  gives "adult"
  ```

  Is that what the law says, or is someone born on 29 February an adult only on 1 March?

  What the rule gives is left out where it is not the same for all of these days.
  Where the report finds no such days, it can still show an example for which it matters how a missing day is counted: `c1 depends on a day that does not exist, at …`.

- **Cover the conditions that are `left out`.** The report names them. It leaves some out when a rule has more than 12, or when they are inside a local definition or function with inputs of its own. Move them to a rule of their own to cover them all.
- **Look at longer lists.** When the report says that a combination may be missing, raise `--depth`.
- **Cover a rule that is `not covered`.** The report says why, and what to change.

## Options

| Option                   | What it does                                                |
| ------------------------ | ----------------------------------------------------------- |
| `--decision NAME`        | covers only this rule; repeat it for more                   |
| `--all`                  | shows every example, where the report would say `(+2 more)` |
| `--depth N`              | how many steps to follow a rule that calls itself (20)      |
| `--timeout SECONDS`      | how long the solver may take for each question (10)         |
| `--json`                 | prints the report as JSON                                   |
| `--color WHEN`           | `auto`, `always` or `never`                                 |
| `--fixed-now TIME`       | sets the time that `NOW` and `TODAY` use; without it, any   |
| `--max-steps N`          | stops one calculation after this many steps (100,000)       |
| `--max-open N`           | stops one that has more than this many duties open (10,000) |
| `--eval-timeout S`       | stops the whole run if one takes longer than this           |
| `--max-eval-memory-mb N` | stops the whole run if one asks for more memory, in MB      |

## Exit status

| Status | Meaning                                                                                     |
| ------ | ------------------------------------------------------------------------------------------- |
| 0      | every case is decided                                                                       |
| 1      | the file has an error, or a file or an option could not be used, or a limit stopped the run |
| 2      | a case is `UNDECIDED`, or one may be missing, or a limit stopped a rule's conditions        |
| 3      | some conditions were left out, or a rule was not covered                                    |

## Related pages

- [l4 verify](verify.md): find conditions that can never matter
- [l4 prove](prove.md): be sure of a claim
