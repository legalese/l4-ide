# l4 prove

Finds out whether an `#ASSERT` holds for every value, not just the ones you tried. When it does not, you get an example where it fails.

```bash
l4 prove FILE
```

It needs the z3 solver, which comes with the VS Code extension and the install script. If you [built `l4` yourself](README.md#build-from-source), install z3 too.

## Example

An `ASSUME` stands for any value. This file makes two claims about every income, using the tax rule from [l4 coverage](coverage.md):

[tax-bounds.prove.l4](../tax-bounds.prove.l4)

```bash
l4 prove tax-bounds.prove.l4
```

```
l4 prove  tax-bounds.prove.l4

  proved    6:1   #ASSERT `the tax on` `some income` AT LEAST 0
  refuted   7:1   #ASSERT `the tax on` `some income` AT MOST `some income` TIMES 0.3
                  counterexample: `some income` = -5
                  the evaluator agrees: the assertion is FALSE there

  2 #ASSERTs: 1 proved, 1 refuted
  rules from imported files, read without checking them for errors they can raise: `the tax on`
  solver: Z3 version 4.15.4
```

The second claim fails for a negative income. If an income is never negative, say so in the claim: ``#ASSERT `some income` AT LEAST 0 IMPLIES …``.

| Verdict   | What to do                                                                                                    |
| --------- | ------------------------------------------------------------------------------------------------------------- |
| `proved`  | nothing: it holds for every value                                                                             |
| `refuted` | look at the counterexample: is the rule wrong, or the claim?                                                  |
| `unknown` | read the reason: more time may help, or it reads something the solver can't, such as a text, a date or a list |
| `DEFECT`  | don't rely on it, and [report it](https://github.com/legalese/l4-ide/issues): the solver and L4 disagree      |

An `#ASSERT` without an `ASSUME` is simply tested, as `l4 run` does.

## Options

| Option              | What it does                                                                           |
| ------------------- | -------------------------------------------------------------------------------------- |
| `--timeout SECONDS` | how long each solver may take for each claim (10)                                      |
| `--solver NAME`     | `z3` or `cvc5`; give it twice to set the order. Otherwise z3, then cvc5 if you have it |
| `--emit-smt FOLDER` | writes the questions for the solver to files, and stops                                |
| `--json`            | prints the report as JSON                                                              |
| `--color WHEN`      | `auto`, `always` or `never`                                                            |
| `--fixed-now TIME`  | sets the time that `NOW` and `TODAY` use                                               |

## Exit status

| Status | Meaning                                                        |
| ------ | -------------------------------------------------------------- |
| 0      | every claim holds                                              |
| 1      | the file or an option could not be used, or there is no solver |
| 2      | a claim is refuted, or a tested `#ASSERT` fails                |
| 3      | a claim is `unknown`                                           |
| 4      | a `DEFECT`                                                     |

So this deploys only when every claim holds:

```bash
l4 prove rules.l4 && l4 deploy rules.l4
```

## Related pages

- [Prove an assertion for every input](../proving-assertions.md): a full walk-through, how answers are checked, and the limits
- [l4 verify](verify.md) and [l4 coverage](coverage.md): the other two checks
