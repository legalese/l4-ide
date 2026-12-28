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
l4 coverage  checking-rules-example.l4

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

  1 decision covered: 4 buckets, 3 witnessed, 1 impossible
  solver: Z3 version 4.15.4
```

`c1` and `c2` are the rule's conditions, and each row is one combination of them: `T` for true, `F` for false. Read the answers and ask whether each is the one the law intends. Here, earning 1 more than 50,000 raises the tax from 10,000 to 15,000.30.

[Find gaps and contradictions](../checking-rules.md#l4-coverage-every-case-with-an-example) explains `witnessed`, `impossible` and `UNDECIDED`.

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

| Status | Meaning                                                                 |
| ------ | ----------------------------------------------------------------------- |
| 0      | every case is decided                                                   |
| 1      | the file has an error, or a file or an option could not be used         |
| 2      | a case is `UNDECIDED`                                                   |
| 3      | a rule could be covered only roughly or not at all; the report says why |

- A rule that reads an `ASSUME` or makes a web request is not covered. The report says why, and what to change.
- A rule with an error is left out, with the rules that use it, and named at the top. The rest is still covered.
- A field no rule reads is ignored, and named at the end.

## Related pages

- [Test your rules](../testing-your-rules.md): turn the cases that matter into `#ASSERT`s
- [l4 verify](verify.md) and [l4 prove](prove.md): the other two checks
