# Find gaps and contradictions

`#EVAL` and `#ASSERT` check the examples you write. Three `l4` commands check what you did not think to write an example for. You can also ask Legalese AI to run them, or see `prove`'s verdict in the editor: [Run the checks](running-checks.md) shows how.

| Command            | What it asks                                                                                    |
| ------------------ | ----------------------------------------------------------------------------------------------- |
| `l4 verify FILE`   | Does a rule hold a condition or a case that can never matter, or a requirement nobody can meet? |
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

  2 decisions checked: 1 finding in 1 decision
```

`is a student OR (is a student AND is under 25)` is just `is a student`: the age test changes nothing. Perhaps the author meant something else.

| Finding         | Meaning                                                                            |
| --------------- | ---------------------------------------------------------------------------------- |
| `unsat`         | the conditions can never all hold: nobody meets the rule                           |
| `dead branch`   | an alternative that can never hold where it stands                                 |
| `vacuous`       | a scope nobody is in                                                               |
| `redundant`     | a condition the others already imply                                               |
| `unreachable`   | an answer no input gives                                                           |
| `never reached` | a case no input gets to, such as "65 or over" after a case for everyone 18 or over |

No findings is a good sign, not a proof: what `l4 verify` cannot work out, such as the length of a text, it takes to be possible. It also names each rule that may `REFUSE`, with the reason.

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

- **witnessed**: an input that reaches it, and what the rule gives there. Read these to see whether the answers are the ones the law intends.
- **impossible**: no input reaches it (here: above 50000 but not above 10000).
- **UNDECIDED**: it could not be worked out, and the report says why.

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
  solver: Z3 version 4.15.4
```

The second claim fails for a negative income: the rule gives 0, which is more than 30% of -5.

| Verdict   | Meaning                                                                            |
| --------- | ---------------------------------------------------------------------------------- |
| `proved`  | holds for every value                                                              |
| `refuted` | fails at the values shown                                                          |
| `partial` | holds within the limits shown, with a value they do not cover                      |
| `unknown` | no answer, with the reasons and what to change                                     |
| `DEFECT`  | a bug in `l4 prove`; please [report it](https://github.com/legalese/l4-ide/issues) |

No `#ASSERT` yet? `l4 prove FILE --all` checks every rule for missed cases and errors.

[Prove an assertion for every input](proving-assertions.md) shows which claims to start with, and what to do when there is no answer.

## In scripts and CI

Each command ends with an exit status that a script can test, and takes `--json` for a report that a program can read. A rule with an error does not stop the others: it is named at the top of the report, and the rest is checked.

| Exit | `verify`              | `coverage`                                 | `prove`                             |
| ---- | --------------------- | ------------------------------------------ | ----------------------------------- |
| 0    | no findings           | every case decided                         | everything proved or holds          |
| 1    | the file has an error | the file has an error                      | the file has an error, or no solver |
| 2    | findings              | a case undecided                           | a claim refuted or failing          |
| 3    |                       | a rule covered only roughly, or not at all | a claim unknown or partial          |
| 4    |                       |                                            | a `DEFECT`                          |

## Next steps

- [l4 verify](l4-cli/verify.md), [l4 coverage](l4-cli/coverage.md) and [l4 prove](l4-cli/prove.md): every option of the three commands
- [Manage rules in git and CI](version-control-for-rules.md): run checks on every change
