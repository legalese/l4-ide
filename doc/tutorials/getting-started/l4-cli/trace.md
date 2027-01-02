# l4 trace

Draws how a rule reached its answer. Use it when the text from [l4 run](run.md#see-how-an-answer-was-reached) is hard to follow, or to show the reasoning to someone else.

```bash
l4 trace FILE --format svg --output-dir FOLDER
```

It draws each `#EVALTRACE` in the file.

## Example

1. Install [Graphviz](https://graphviz.org/download/), a free program that draws the picture: `brew install graphviz` or `apt install graphviz`.
2. In [the example file](README.md#try-it), change the first `#EVAL` to `#EVALTRACE`.
3. Run:

   ```bash
   l4 trace late-fee.l4 --format svg --output-dir traces
   ```

4. Open `traces/late-fee-eval1.svg` in a browser.

The number in the name counts every directive in the file, so `eval1` is the first one. Beside each picture is a `.dot` file, the same drawing as text.

## Options

| Option                      | What it does                                                                                                       |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| `--format FORMAT`           | `svg`, `png`, or `dot`, the drawing as text, which needs no Graphviz (the default)                                 |
| `-o`, `--output-dir FOLDER` | writes one file for each `#EVALTRACE`; `svg` and `png` need it                                                     |
| `--optimize`                | leaves out steps that only look up a rule, for a smaller picture                                                   |
| `--no-deduplicate-bindings` | draws a value again each time it is used                                                                           |
| `--max-memory MB`           | raises or lowers together the limits on very large rules (500); see [Very large rules](README.md#very-large-rules) |
| `--fixed-now TIME`          | sets the time that `NOW` and `TODAY` use                                                                           |

It also takes `--max-open`, `--max-steps`, `--eval-timeout` and `--max-eval-memory-mb`: see [Stopping a line that runs too long](run.md#stopping-a-line-that-runs-too-long).

## Exit status

| Status | Meaning                                                                                                 |
| ------ | ------------------------------------------------------------------------------------------------------- |
| 0      | done; without an `#EVALTRACE` in the file, there is nothing to draw                                     |
| 1      | the file has an error, a file it imports cannot be used, or Graphviz is missing (`could not run 'dot'`) |

If a trace cannot be built (an internal error), its graph says `trace unavailable` and the command exits with status 1.

## Related pages

- [`#EVALTRACE`](../../../reference/syntax/README.md#evaltrace): how to read the steps
- [l4 state-graph](state-graph.md): draw a contract instead of an answer
