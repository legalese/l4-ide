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
  solver: Z3 version 4.15.4
```

The second claim fails for a negative income. If an income is never negative, say so in the claim: ``#ASSERT `some income` AT LEAST 0 IMPLIES …``.

| Verdict   | What to do                                                                                               |
| --------- | -------------------------------------------------------------------------------------------------------- |
| `proved`  | nothing, unless a note says that the proof says nothing about your rules                                 |
| `refuted` | look at the counterexample: is the rule wrong, or the claim?                                             |
| `partial` | it holds within the limits shown; look at the value it does not cover                                    |
| `unknown` | read the reasons: each says what stands in the way, on which line, and what to change                    |
| `DEFECT`  | don't rely on it, and [report it](https://github.com/legalese/l4-ide/issues): the solver and L4 disagree |

An `#ASSERT` without an `ASSUME` is simply tested, as `l4 run` does.

## Common tasks

- **Check rules that have no `#ASSERT`.** `--all` looks at every rule that takes an input, and finds divisions by zero, missed cases, inputs at which a rule `REFUSE`s, and yes-or-no rules that always give the same answer. It takes longer.

  ```bash
  l4 prove rules.l4 --all
  ```

- **Look further along lists.** Many claims about a list are proved for every length. For the others, `--depth 50` follows the list for 50 steps instead of 20.
- **Work on a file that is not finished.** A rule with an error is left out, with the rules that use it, and named at the top. The rest is still checked.

## Options

| Option              | What it does                                                                           |
| ------------------- | -------------------------------------------------------------------------------------- |
| `--all`             | also checks every rule that has an input, with or without an `#ASSERT`                 |
| `--depth N`         | how many steps to follow a rule that calls itself (20, at most 1000)                   |
| `--timeout SECONDS` | how long each solver may take for each claim (10)                                      |
| `--solver NAME`     | `z3` or `cvc5`; give it twice to set the order. Otherwise z3, then cvc5 if you have it |
| `--emit-smt FOLDER` | writes the questions for the solver to files, and stops                                |
| `--json`            | prints the report as JSON                                                              |
| `--color WHEN`      | `auto`, `always` or `never`                                                            |
| `--fixed-now TIME`  | sets the time that `NOW` and `TODAY` use                                               |

## Exit status

| Status | Meaning                                                                             |
| ------ | ----------------------------------------------------------------------------------- |
| 0      | every claim holds                                                                   |
| 1      | the file has an error, a file or an option could not be used, or there is no solver |
| 2      | a claim is refuted, or a tested `#ASSERT` fails                                     |
| 3      | a claim is `unknown` or `partial`                                                   |
| 4      | a `DEFECT`                                                                          |

So this deploys only when every claim holds:

```bash
l4 prove rules.l4 && l4 deploy rules.l4
```

## Related pages

- [Prove an assertion for every input](../proving-assertions.md): a walk-through, claims to start with, and what to do when there is no answer
- [l4 verify](verify.md) and [l4 coverage](coverage.md): the other two checks
