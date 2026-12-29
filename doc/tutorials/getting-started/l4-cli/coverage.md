# l4 coverage

Lists every case a rule can be in, with an example of each and the rule's answer. Use it to see the cases you did not think to test.

```bash
l4 coverage FILE
```

It needs the z3 solver, which comes with the VS Code extension and the install script. If you [built `l4` yourself](README.md#build-from-source), install z3 too.

## Example

[checking-rules-example.l4](../checking-rules-example.l4)

```bash
l4 coverage checking-rules-example.l4 --decision 'the tax on'
```

```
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
...
```

`c0` and `c1` are the rule's conditions, and each row is one combination of them: `T` for true, `F` for false. Read the answers and ask whether each is the one the law intends. Here, earning 1 more than 50,000 raises the tax from 10,000 to 15,000.30.

[Find gaps and contradictions](../checking-rules.md#l4-coverage-every-case-with-an-example) explains `witnessed`, `proved impossible` and `UNDECIDED`.

## Options

| Option              | What it does                                        |
| ------------------- | --------------------------------------------------- |
| `--decision NAME`   | covers only this rule; repeat it for more           |
| `--all`             | shows every example, not only the first few         |
| `--timeout SECONDS` | how long the solver may take for each question (10) |
| `--json`            | prints the report as JSON                           |
| `--fixed-now TIME`  | sets the time that `NOW` and `TODAY` use            |

It also takes `--max-open`, `--max-steps` (here 100,000 steps for one candidate input), `--eval-timeout` and `--max-eval-memory-mb`.

## Exit status

| Status | Meaning                                                                                                |
| ------ | ------------------------------------------------------------------------------------------------------ |
| 0      | every case is decided                                                                                  |
| 1      | the file or an option could not be used, or `--eval-timeout` or `--max-eval-memory-mb` stopped the run |
| 2      | a case is `UNDECIDED`                                                                                  |
| 3      | none undecided, but a rule could be covered only roughly or not at all; the report says why            |

A rule that reads an `ASSUME` is not covered, and neither is one that reads the clock, or works on text, lists or a `MAYBE`.

## Related pages

- [Test your rules](../testing-your-rules.md): turn the cases that matter into `#ASSERT`s
- [l4 verify](verify.md) and [l4 prove](prove.md): the other two checks
