# l4 nlg

Writes each `#EVAL`, `#ASSERT` and other directive in a file as a sentence. Use it to let someone else check what your tests claim, or to see whether your [`@nlg`](../../../reference/syntax/nlg.md) wordings read well.

```bash
l4 nlg FILE
```

## Example

[is-late.l4](is-late.l4)

```bash
l4 nlg is-late.l4
```

```
the invoice is late with 45
not the invoice is late with 5
```

There is one line for each directive. It shows what is asked, not the answer; [l4 run](run.md) gives the answers. For the rules themselves, use [l4 render](render.md).

## Options

| Option                | What it does                                                                                     |
| --------------------- | ------------------------------------------------------------------------------------------------ |
| `-o`, `--output FILE` | writes to a file                                                                                 |
| `--lang TAG`          | uses the wordings for a language, such as `--lang he` for `@nlg:he`; the rest keep their default |
| `--fixed-now TIME`    | sets the time that `NOW` and `TODAY` use                                                         |

## Exit status

| Status | Meaning                                   |
| ------ | ----------------------------------------- |
| 0      | the sentences are written                 |
| 1      | the file has an error; nothing is written |

An `IMPORT` that finds no module is different: `l4 nlg` prints the error and its sentences, and exits with status 0.

## Related pages

- [Fix wording with @nlg](../../natural-language-functions/fix-wording-with-nlg.md)
