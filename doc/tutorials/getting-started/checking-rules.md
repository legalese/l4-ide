# Find gaps and contradictions

`#EVAL` and `#ASSERT` check the examples you write. Three `l4` commands check what you did not think to write an example for. You can also ask Legalese AI to run them, or see `prove`'s verdict in the editor: [Run the checks](running-checks.md) shows how. A fourth, `l4 explore`, does the same for a contract that says who must do what and by when; it has its own section below, and is not part of those shortcuts.

| Command            | What it asks                                                                                              |
| ------------------ | --------------------------------------------------------------------------------------------------------- |
| `l4 verify FILE`   | Does a yes-or-no rule hold a condition that can never matter, or a requirement nobody can meet?           |
| `l4 coverage FILE` | Which combinations of a rule's conditions can happen, and what does the rule give in each?                |
| `l4 prove FILE`    | Does an `#ASSERT` hold for **every** value of the inputs it reads, from a section `GIVEN` or an `ASSUME`? |
| `l4 explore FILE`  | Can a contract reach a position it should never be in, and by which path?                                 |

**Examples:** [checking-rules-example.l4](checking-rules-example.l4) and [tax-bounds.prove.l4](tax-bounds.prove.l4)

**Prerequisites:** [Test your rules](testing-your-rules.md), and the [l4 CLI](l4-cli.md). `l4 coverage` and `l4 prove` need the [z3](https://github.com/Z3Prover/z3) solver. The `l4` that the VS Code extension installs comes with it. Otherwise, `brew install z3`, `apt install z3`, or set `Z3_EXE` to its path.

---

## `l4 verify`: conditions that cannot matter

```
$ l4 verify checking-rules-example.l4
l4 verify — propositional consistency of the boolean decision skeleton
file: checking-rules-example.l4
atom coalescing: ON (identical leaves merged by the wizard's stable atomId)

`the tax on`  — NOT ANALYSED: Can only visualize, as a ladder diagram, a DECIDE that returns a boolean.
`is exempt`  (3 atoms, 8 ladder nodes) — 1 finding(s)
    [vacuous-guard] at body.and[1].or[1], written at 17:27
      this alternative is already covered by the ones it is joined with, so it admits nothing new.
      atoms: is a student, is under 25

1 decision(s) analysed, 1 skipped, 1 finding(s).

WHAT A CLEAN RUN PROVES, AND WHAT IT DOES NOT
...
```

`is a student OR (is a student AND is under 25)` is just `is a student`: the age test changes nothing. Perhaps the author meant something else.
`the tax on` gives a number, not TRUE or FALSE, so `l4 verify` skips it.
The report goes on to say what a clean run proves and what it does not; it is cut short here.

| Finding               | Meaning                                                                                                |
| --------------------- | ------------------------------------------------------------------------------------------------------ |
| `unsat`               | the conditions can never all hold: nobody meets the rule, or two conditions bind at once               |
| `dead-branch`         | an alternative that can never hold where it stands                                                     |
| `vacuous-guard`       | a condition the others already imply, an alternative the others already cover, or a scope nobody is in |
| `unreachable-outcome` | an answer no input gives: the rule holds whatever its conditions, or nobody in scope can meet it       |

`l4 verify` reads only the AND / OR / NOT shape of a rule. It does not know that `age > 18` and `age < 16` cannot both hold, so no finding is not a proof.

## `l4 coverage`: every case, with an example

```
$ l4 coverage checking-rules-example.l4
l4 coverage: checking-rules-example.l4

Decision `the tax on`  (checking-rules-example.l4:3:1-9:45)
  Inputs: the income
  Cover points (2):
    c0  `the income` GREATER THAN 50000  checking-rules-example.l4:7:8-39
    c1  `the income` GREATER THAN 10000  checking-rules-example.l4:8:8-39

  Buckets (4 combinations: 3 witnessed, 1 proved impossible, none undecided):
    c0 c1   status
    F  F    witnessed by 3 inputs; L4 answers 0
          the income = 0 gives 0
    F  T    witnessed by 3 inputs; L4's answer DIFFERS across them: 3 different values (2000.2, 10000, 9999.8)
          the income = 10001 gives 2000.2
          the income = 50000 gives 10000
          the income = 49999 gives 9999.8
    T  F    proved impossible: no input makes these conditions hold together
    T  T    witnessed by 1 input; L4 answers 15000.3
          the income = 50001 gives 15000.3

Decision `is exempt`  (checking-rules-example.l4:11:1-17:61)
...
```

Each condition is a cover point (`c0`, `c1`). Each row is one combination of them:

- **witnessed**: an input that reaches it, and what the rule gives there: an answer, an error, or a `REFUSE` and its reason. Read these to see whether the answers are the ones the law intends.
- **proved impossible**: z3 proved no input reaches it (here: above 50000 but not above 10000).
- **UNDECIDED**: neither; the reason is shown. Never counted as covered.

The report goes on to the file's other decisions, here `is exempt`, and ends with a count of them all.
`--all` lists every witness of every bucket, and every bucket proved impossible, not only the first few. A rule that reads an `ASSUME` is listed as not covered, because a witness cannot supply it; so is any rule `l4 coverage` cannot read, with the reason.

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
l4 prove: tax-bounds.prove.l4
  proved   tax-bounds.prove.l4:6:1-46  #ASSERT (`the tax on` OF `some income`) AT LEAST 0  (the evaluator agreed at 33 sample points)
  refuted  tax-bounds.prove.l4:7:1-67  #ASSERT (`the tax on` OF `some income`) AT MOST (`some income` TIMES 0.3)
      counterexample: some income = -5
      the evaluator agrees: the assertion is FALSE there
coverage: 2 #ASSERT: 0 decided by evaluation, not re-proved; 2 obligations: 1 proved, 1 refuted, 0 unknown
not attempted: well-definedness obligations that no #ASSERT asks for; #ASSERTs in imported files; imported rules followed without the safety check, which reads only this file (`the tax on`)
solver: Z3 version 4.15.4 - 64 bit
```

The second claim fails for a negative income: the rule gives 0, which is more than 30% of -5.

| Verdict           | Meaning                                                                                                      |
| ----------------- | ------------------------------------------------------------------------------------------------------------ |
| `proved`          | holds for every value (and spot-checked by the evaluator)                                                    |
| `refuted`         | fails at the values shown, and the evaluator agrees                                                          |
| `unknown`         | out of reach, with the reason: strings, lists and recursion are not supported, or the solver ran out of time |
| `ENCODING DEFECT` | the solver and the evaluator disagree: a bug in `l4 prove`; please report it                                 |

An `#ASSERT` that reads no section `GIVEN` and no `ASSUME` is decided by the evaluator, and listed as `decided` with its answer. [Prove an assertion for every input](proving-assertions.md) says more: how each answer is checked, the second solver, and the limits.

## `l4 explore`: every position a contract can reach

The three commands above read rules that give an answer. A contract that says who must do what, and by when, is somewhere at every moment, and each thing that happens moves it somewhere else.
`l4 explore FILE` starts the contract at its outset, tries every move from every position it reaches, and stops when no new position turns up.
What you get is the map of those positions and the moves between them, and a coverage line at the end that says how much of the contract the map covers.

Every move is made by running the contract, so the map is what the evaluator does and not a second reading of your rules.
It can answer what one trace cannot: whether any path puts the contract in a place it should never be, and, if one does, which path, printed as a `#TRACE` you can run.

For example, on [lts-list-example.l4](../../reference/regulative/lts-list-example.l4), a sale with a delivery and a payment:

```bash
l4 explore lts-list-example.l4
```

[Every position a contract can reach](../../reference/regulative/explore.md) has the outputs, the options for asking such a question (`--always`, `--reachable`, `--stays` and `--eventually`) and the limits.
`l4 explore` is in the standalone prereleases cut from the `unstable` branch; the stable release does not have it yet (checked on `main` on 21 December 2026).

## In scripts and CI

`l4 coverage` and `l4 prove` take `--json` for a machine-readable report, and `l4 verify` takes `--format json`.

| Exit | `verify`                                                                  | `coverage`                                                                                           | `prove`                                                                                                         |
| ---- | ------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| 0    | no findings                                                               | every case decided                                                                                   | everything proved or holds                                                                                      |
| 1    | findings, a `--decision` naming no rule, or the file could not be checked | the file could not be checked, or an evaluation went past `--eval-timeout` or `--max-eval-memory-mb` | the file could not be checked, no solver, or an evaluation went past `--eval-timeout` or `--max-eval-memory-mb` |
| 2    |                                                                           | a case undecided                                                                                     | a claim refuted or failing                                                                                      |
| 3    |                                                                           | a rule covered only roughly, or not at all                                                           | a claim unknown                                                                                                 |
| 4    |                                                                           |                                                                                                      | an `ENCODING DEFECT`                                                                                            |

A step limit (`--max-steps`) stops only the evaluation it is reached in: `l4 coverage` and `l4 prove` then report that case or claim as not covered or unknown, which on its own gives exit 3.
`l4 COMMAND --help` says exactly what each check does and does not establish.

## Next steps

- [Using the l4 CLI](l4-cli.md): the other commands
- [Manage rules in git and CI](version-control-for-rules.md): run checks on every change
