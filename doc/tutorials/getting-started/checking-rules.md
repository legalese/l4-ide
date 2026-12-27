# Find gaps and contradictions

`#EVAL` and `#ASSERT` check the examples you write. Three `l4` commands check what you did not think to write an example for. You can also ask Legalese AI to run them, or see `prove`'s verdict in the editor: [Run the checks](running-checks.md) shows how.

| Command            | What it asks                                                                                    |
| ------------------ | ----------------------------------------------------------------------------------------------- |
| `l4 verify FILE`   | Does a yes-or-no rule hold a condition that can never matter, or a requirement nobody can meet? |
| `l4 coverage FILE` | Which combinations of a rule's conditions can happen, and what does the rule give in each?      |
| `l4 prove FILE`    | Does an `#ASSERT` hold for **every** value of the `ASSUME`s it reads?                           |

**Examples:** [checking-rules-example.l4](checking-rules-example.l4) and [tax-bounds.prove.l4](tax-bounds.prove.l4)

**Prerequisites:** [Test your rules](testing-your-rules.md), and the [l4 CLI](l4-cli/README.md). `l4 coverage` and `l4 prove` need the [z3](https://github.com/Z3Prover/z3) solver. The `l4` that the VS Code extension installs comes with it. Otherwise, `brew install z3`, `apt install z3`, or set `Z3_EXE` to its path.

---

## `l4 verify`: conditions that cannot matter

```
$ l4 verify checking-rules-example.l4
l4 verify  checking-rules-example.l4

  `is exempt`  1 finding
    redundant  17:27  `is a student` AND `is under 25`
                      already covered by the alternatives beside it, so it admits nothing new

  1 decision checked: 1 finding in 1 decision
```

`is a student OR (is a student AND is under 25)` is just `is a student`: the age test changes nothing. Perhaps the author meant something else.

| Finding       | Meaning                                                  |
| ------------- | -------------------------------------------------------- |
| `unsat`       | the conditions can never all hold: nobody meets the rule |
| `dead branch` | an alternative that can never hold where it stands       |
| `vacuous`     | a scope nobody is in                                     |
| `redundant`   | a condition the others already imply                     |
| `unreachable` | an answer no input gives                                 |

`l4 verify` reads only the AND / OR / NOT shape of a rule. It does not know that `age > 18` and `age < 16` cannot both hold, so no finding is not a proof.

A rule that may refuse is checked like any other, and **marked**.
If a `REFUSE` is written in a rule, or in a rule it calls, the rule can end in a refusal instead of an answer, and "no findings" would say nothing of that.
So the rule's line says `MAY REFUSE`, lists each reason, and reads "no findings where it answers".
A rule that `l4 verify` skips, such as one that does not return TRUE or FALSE, is marked too if it may refuse.
A rule that writes a date with `YMD` may refuse too, because `YMD` refuses an out-of-range month or day.
By default a marked rule does not change the exit status; `l4 verify --fail-on-may-refuse` makes it exit 2, as a finding does.
The prelude's `TBD`, the placeholder for a rule not yet written, is warned of and does not mark the rule.
[`REFUSE`](../../reference/control-flow/REFUSE.md#l4-verify) has the details.

## `l4 coverage`: every case, with an example

```
$ l4 coverage checking-rules-example.l4
  `the tax on`  3:1  4 buckets: 3 witnessed, 1 impossible
    c1  `the income` GREATER THAN 50000  7:8
    c2  `the income` GREATER THAN 10000  8:8
    c1 c2
    T  T    witnessed   the income = 50001  gives 15000.3
    T  F    impossible
    F  T    witnessed   answers differ: 2000.2, 10000, 9999.8
                        the income = 10001  gives 2000.2
                        the income = 50000  gives 10000
                        the income = 49999  gives 9999.8
    F  F    witnessed   the income = 0  gives 0  (+2 more)
```

Each condition is a cover point (`c1`, `c2`). Each row is one combination of them:

- **witnessed**: an input that reaches it, and what the rule gives there: an answer, an error, or a `REFUSE` and its reason. Read these to see whether the answers are the ones the law intends.
- **impossible**: z3 proved no input reaches it (here: above 50000 but not above 10000).
- **UNDECIDED**: neither; the reason is shown. Never counted as covered.

`--all` lists every witness. A rule that reads an `ASSUME`, uses `FETCH` or `POST`, or reads strings or dates is listed as not covered, with the reason.

## `l4 prove`: true for every value

An `#ASSERT` that reads an `ASSUME` is a claim about every value of it:

```l4
ASSUME `some income` IS A NUMBER

#ASSERT `the tax on` `some income` AT LEAST 0
#ASSERT `the tax on` `some income` AT MOST `some income` TIMES 0.3
```

`l4 run` cannot decide such a claim: it needs a value. `l4 prove` asks z3:

```
$ l4 prove tax-bounds.prove.l4
l4 prove  tax-bounds.prove.l4

  proved    6:1   #ASSERT `the tax on` `some income` AT LEAST 0
  refuted   7:1   #ASSERT `the tax on` `some income` AT MOST `some income` TIMES 0.3
                  counterexample: `some income` = -5
                  the evaluator agrees: the assertion is FALSE there

  2 #ASSERTs: 1 proved, 1 refuted
  rules from imported files, read without checking them for errors they can raise: `the tax on`
  solver: Z3 version 4.15.4
```

The second claim fails for a negative income: the rule gives 0, which is more than 30% of -5.

| Verdict   | Meaning                                                                              |
| --------- | ------------------------------------------------------------------------------------ |
| `proved`  | holds for every value (and spot-checked by the evaluator)                            |
| `refuted` | fails at the values shown, and the evaluator agrees                                  |
| `unknown` | out of reach, with the reason: strings, dates, lists and recursion are not supported |
| `DEFECT`  | the solver and the evaluator disagree: a bug in `l4 prove`; please report it         |

An `#ASSERT` that reads no `ASSUME` is listed with the evaluator's own answer. [Prove an assertion for every input](proving-assertions.md) says more: how each answer is checked, the second solver, and the limits.

## In scripts and CI

All three take `--json` for a machine-readable report, and `--color always|never|auto`. Colour is on only in a terminal, and off when `NO_COLOR` is set.

| Exit | `verify`                                                                       | `coverage`                                 | `prove`                                     |
| ---- | ------------------------------------------------------------------------------ | ------------------------------------------ | ------------------------------------------- |
| 0    | no findings; a rule that may refuse is marked, and passes unless asked to fail | every case decided                         | everything proved or holds                  |
| 1    | the file could not be checked                                                  | the file could not be checked              | the file could not be checked, or no solver |
| 2    | findings, or a rule that may refuse with `--fail-on-may-refuse`                | a case undecided                           | a claim refuted or failing                  |
| 3    |                                                                                | a rule covered only roughly, or not at all | a claim unknown                             |
| 4    |                                                                                |                                            | a `DEFECT`                                  |

`l4 COMMAND --help` says exactly what each check does and does not establish.

## Next steps

- [l4 verify](l4-cli/verify.md), [l4 coverage](l4-cli/coverage.md) and [l4 prove](l4-cli/prove.md): every option of the three commands
- [Manage rules in git and CI](version-control-for-rules.md): run checks on every change
