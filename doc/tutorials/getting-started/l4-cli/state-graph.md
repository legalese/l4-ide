# l4 state-graph

Draws the paths a contract can take: from the start, through each duty and missed deadline, to fulfilled or breach. Use it to check a contract's structure at a glance.

```bash
l4 state-graph FILE
```

## Example

[lts-list-example.l4](../../../reference/regulative/lts-list-example.l4)

The command prints the drawing as text. To make a picture of it, install [Graphviz](https://graphviz.org/download/) (`brew install graphviz` or `apt install graphviz`), then:

```bash
l4 state-graph lts-list-example.l4 | dot -Tsvg > sale.svg
```

Open `sale.svg` in a browser. This is what it shows:

| From                          | If                       | Then                          |
| ----------------------------- | ------------------------ | ----------------------------- |
| the start                     | Seller delivers within 3 | Buyer must pay                |
| the start                     | the deadline passes      | **Breach**                    |
| Buyer must pay                | Buyer pays within 7      | **Fulfilled**                 |
| Buyer must pay                | the deadline passes      | Buyer must pay the late price |
| Buyer must pay the late price | Buyer pays within 14     | **Fulfilled**                 |
| Buyer must pay the late price | the deadline passes      | **Breach**                    |

Green arrows are duties that are done; red dashed arrows, marked `timeout`, are deadlines that pass.

A file with several contracts gives one drawing for each. Save the text first, and Graphviz makes a numbered picture of every one:

```bash
l4 state-graph contracts.l4 > contracts.dot
dot -Tsvg -O contracts.dot
```

## A contract that can be ended

A part that [`UNTIL` or `EXPIRES`](../../../reference/regulative/UNTIL.md) can end is drawn as an oval marked `UNTIL: RUNS, AND CAN BE ENDED` (or `EXPIRES`, or both).
One arrow without words leads into the part, and there is one more for each way it can end, such as `the last day is over: 100`.
What is still owed after the end, because of an earlier failure, is not drawn.
A rule that is only a [lasting duty](../../../reference/libraries/lasting.md) has no drawing. If the file has no other rule for a contract, the command says `No regulative rules found in module` and exits 1.

## The acts every path needs

`--dominators` prints, instead of the drawing, the acts every path to `FULFILLED` and to `BREACH` must pass through.
With `--dominators --dot` it keeps the drawing and draws those acts heavy; `--all-states` answers for every state.
See [State graph and `--dominators`](../../../reference/regulative/STATE-GRAPH.md).

## Exit status

| Status | Meaning                                                                                                                      |
| ------ | ---------------------------------------------------------------------------------------------------------------------------- |
| 0      | the drawing is written                                                                                                       |
| 1      | the file has an error, a file it imports cannot be used, or the file has no contract (`No regulative rules found in module`) |

## Related pages

- [l4 lts](lts.md): where a contract stands after what has happened
- [l4 explore](explore.md): every position a contract can reach when it is run
- [l4 trace](trace.md): draw how one answer was reached
