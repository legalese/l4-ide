# l4 prove

Finds out whether an `#ASSERT` holds for every value, not just the ones you tried. When it does not, you get an example where it fails.

```bash
l4 prove FILE
```

It needs the z3 solver, which comes with the VS Code extension and the install script. If you [built `l4` yourself](README.md#build-from-source), install z3 too.

## Example

An `ASSUME`, or a section `GIVEN`, stands for any value. This file makes two claims about every income, using the tax rule from [l4 coverage](coverage.md):

[tax-bounds.prove.l4](../tax-bounds.prove.l4)

```bash
l4 prove tax-bounds.prove.l4
```

```
l4 prove: tax-bounds.prove.l4
  proved   tax-bounds.prove.l4:6:1-46  #ASSERT (`the tax on` OF `some income`) AT LEAST 0  (the evaluator agreed at 33 sample points)
  refuted  tax-bounds.prove.l4:7:1-67  #ASSERT (`the tax on` OF `some income`) AT MOST (`some income` TIMES 0.3)
      counterexample: some income = -5
      the evaluator agrees: the assertion is FALSE there
coverage: 2 #ASSERT: 0 decided by evaluation, not re-proved; 2 obligations: 1 proved, 1 refuted, 0 unknown
not attempted: well-definedness obligations that no #ASSERT asks for; #ASSERTs in imported files; imported rules followed without the safety check, which reads only this file (`the tax on`)
solver: Z3 version 4.16.0 - 64 bit
```

The second claim fails for a negative income. If an income is never negative, say so in the claim: ``#ASSERT `some income` AT LEAST 0 IMPLIES …``.

| Verdict   | What to do                                                                                                    |
| --------- | ------------------------------------------------------------------------------------------------------------- |
| `proved`  | nothing: it holds for every value                                                                             |
| `refuted` | look at the counterexample: is the rule wrong, or the claim?                                                  |
| `unknown` | read the reason: more time may help, or it reads something the solver can't, such as a text, a date or a list |
| `DEFECT`  | don't rely on it, and [report it](https://github.com/legalese/l4-ide/issues): the solver and L4 disagree      |

An `#ASSERT` that reads neither is simply tested, as `l4 run` does.
A claim of the form `p IMPLIES q` whose premises can never all hold is `proved`, and marked vacuous: check the premises.

## Options

| Option              | What it does                                                                           |
| ------------------- | -------------------------------------------------------------------------------------- |
| `--timeout SECONDS` | how long each solver may take for each claim (10)                                      |
| `--solver NAME`     | `z3` or `cvc5`; give it twice to set the order. Otherwise z3, then cvc5 if you have it |
| `--emit-smt FOLDER` | writes the questions for the solver to files, and stops                                |
| `--json`            | prints one JSON object a line, one for each `#ASSERT`                                  |
| `--fixed-now TIME`  | sets the time that `NOW` and `TODAY` use                                               |

It also takes `--max-open`, `--max-steps`, `--eval-timeout`, `--max-eval-memory-mb` and `--max-memory-mb`.

## Exit status

| Status | Meaning                                                                                  |
| ------ | ---------------------------------------------------------------------------------------- |
| 0      | every claim holds                                                                        |
| 1      | the file or an option could not be used, there is no solver, or a run stopped at a limit |
| 2      | a claim is refuted, or a tested `#ASSERT` fails                                          |
| 3      | a claim is `unknown`                                                                     |
| 4      | a `DEFECT`                                                                               |

So this deploys only when every claim holds:

```bash
l4 prove rules.l4 && l4 deploy rules.l4
```

## Related pages

- [Prove an assertion for every input](../proving-assertions.md): a full walk-through, how answers are checked, and the limits
- [l4 verify](verify.md) and [l4 coverage](coverage.md): the other two checks
