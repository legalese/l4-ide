# l4 prove

Finds out whether an `#ASSERT` holds for every value, not just the ones you tried. When it does not, you get an example where it fails.

```bash
l4 prove FILE
```

It needs the z3 solver, which comes with the VS Code extension and the install script. If you [built `l4` yourself](README.md#build-from-source), install z3 too.

[Prove an assertion for every input](../proving-assertions.md) shows how to write a claim, and what to do with each verdict.

It checks every `#ASSERT` in the file. One that reads no input (an `ASSUME` or a section `GIVEN`) is simply tested, as `l4 run` does, so there `TODAY` is the day you run it.

## Common tasks

- **Check rules that have no `#ASSERT`.** `--all` looks at every rule that takes an input, and finds divisions by zero, missed cases, inputs at which a rule `REFUSE`s, and yes-or-no rules that always give the same answer. It takes longer.

  ```bash
  l4 prove rules.l4 --all
  ```

- **Look further along lists.** Many claims about a list are proved for every length. For the others, `--depth 50` follows the list for 50 steps instead of 20.
- **Work on a file that is not finished.** A rule with an error is left out, with the rules that use it, and named at the top. The rest is still checked.

## Options

| Option                   | What it does                                                                           |
| ------------------------ | -------------------------------------------------------------------------------------- |
| `--all`                  | also checks every rule that has an input, with or without an `#ASSERT`                 |
| `--depth N`              | how many steps to follow a rule that calls itself (20, at most 1000)                   |
| `--timeout SECONDS`      | how long each solver, and each calculation, may take for each claim (10)               |
| `--solver NAME`          | `z3` or `cvc5`; give it twice to set the order. Otherwise z3, then cvc5 if you have it |
| `--emit-smt FOLDER`      | writes the questions for the solver to files, and stops                                |
| `--json`                 | prints the report as JSON                                                              |
| `--color WHEN`           | `auto`, `always` or `never`                                                            |
| `--fixed-now TIME`       | sets the time that `NOW` and `TODAY` use; without it, a proof is about any time        |
| `--max-steps N`          | stops one calculation after this many steps (10,000,000); `none` removes the limit     |
| `--max-open N`           | stops one calculation that has more than this many duties open (10,000)                |
| `--max-memory-mb N`      | stops one calculation that keeps more than this much memory, in MB (2048)              |
| `--eval-timeout S`       | stops a calculation that takes longer than this many seconds; see below                |
| `--max-eval-memory-mb N` | stops a calculation that asks for more than this much memory, in MB; see below         |

The last two options act in two ways.
Where `l4` itself works out an `#ASSERT` that needs no solver, going past one stops the whole run.
Where it only tries a value, to check a proof or to look for a case that breaks a claim, it ends that one calculation and goes on.
A proof that `l4` could not finish checking is reported as unknown, not proved.

## Exit status

| Status | Meaning                                                                                                      |
| ------ | ------------------------------------------------------------------------------------------------------------ |
| 0      | every claim holds                                                                                            |
| 1      | the file has an error, a file or an option could not be used, there is no solver, or a limit stopped the run |
| 2      | a claim is refuted, or a tested `#ASSERT` fails                                                              |
| 3      | a claim is `unknown` or `partial`, for example because a limit stopped its calculation                       |
| 4      | a `DEFECT`: the solver and L4 disagree, so please [report it](https://github.com/legalese/l4-ide/issues)     |

So this deploys only when every claim holds:

```bash
l4 prove rules.l4 && l4 deploy rules.l4
```

A claim that is proved but says nothing about your rules, such as one whose condition can never be true, also exits 0.
The report says so under its line, and in `--json` it is the key `saysNothing`.

## Related pages

- [l4 verify](verify.md): find conditions that can never matter
- [l4 coverage](coverage.md): see every case a rule can be in
