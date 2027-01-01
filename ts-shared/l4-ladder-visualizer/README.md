# L4 ladder visualizer

A Svelte library that draws an L4 rule as a ladder diagram and lets you answer its
questions on the picture. VS Code (the _Decision graph_ code lens) and the web editor
use it. It also holds the _Interview_, which asks a rule's questions one at a time.

![a ladder with a CONSIDER](./images-for-docs/ladder.png)

## Reading a ladder

| On the picture                           | In the rule                                                |
| ---------------------------------------- | ---------------------------------------------------------- |
| Boxes in a row, joined by _and_          | `AND`: every box on the wire must hold                     |
| A grey group headed _any of_             | `OR`: one lane must hold                                   |
| A group with a small circle              | `NOT`                                                      |
| A group headed _depends on …_            | `CONSIDER`: one lane per case, each starting with a chip   |
| A group headed _the first that holds_    | `IF … THEN … ELSE` or `BRANCH`                             |
| A group headed _if_ … _then_             | `IMPLIES`                                                  |
| A dashed frame headed by code            | A call of another rule in the file, drawn open             |
| A box with words fanned out to its right | `elem member list`: the member is one of the words         |
| The circle at the end                    | The answer so far: _holds_, _does not hold_, _not decided_ |

When the rule stops at a case a `CONSIDER` has no branch for, the circle says _no answer_.

The header bar shows the rule's head as written, as code, in the editor's colours.

### Is one of a list

A call of the prelude's `elem` (`elem member list`, which reads "member is one of list") is one box.
The box holds the member and the words _is one of_.
When the server sends the items of the list (written out in the call, or in the `DECIDE name IS LIST …` the call names), the items stand to the right of the box, each on a wire of its own.
The items are words taken from the source as written, and are never evaluated.
They have no answers of their own: a click anywhere on the group answers the box, as it does for any other box.
The wires among the items stay grey whatever the answer, because a lit wire means its branch holds and the answer says only that the member is one of the items.
The wire after the group is lit when the box holds, as after any other box.
A list that is an input, a field, worked out or defined in a `WHERE` is not drawn out: the box shows its name, as in `"smuggling" is one of applicant's listed offences`.
A list of more than six items shows its first five and _and N more_.
Click it, or press Enter or Space on it, to show the rest; a last row, _show fewer_, shuts the list again.
The picture is not fitted again when a list opens or shuts: it is moved to keep the list where it was on the screen.
Hover text, the title of the answer's popover, the screen-reader label and the _Interview_'s question give the phrase on one line, with the same cut: the member, the words, then all of up to six items, or the first five and _and N more_.
Under `NOT` the group sits inside the group with the small circle.
The server sends this as an optional `phrase` on the leaf (`UBoolVar.phrase` in `@repo/viz-expr`) and on a box the _Interview_ asks, a note on what to say: the box keeps its label, its atom and its answers.
A leaf without a `phrase` shows its label.
Only the editor's ladder carries the `phrase`; the ladder in `jl4-service`'s query plan does not.

A duty's condition on its card in the duty tree is not drawn this way: the card shows the call as its label, because it draws nothing beside a box.

## Using it

- Click a box (or press Enter on it) to answer Yes, No or Not sure. A green wire runs as far
  as the answers carry; boxes that no longer matter fade.
- Click a case chip to pick it. The other cases fold away.
- Click a frame's name to fold the call to one box. Folded, it is answered as a whole, as
  the _Interview_ asks it; `+` on it opens it again.
- `+` on a box unfolds its definition.
- Cmd/Ctrl-click the header to go to the rule in its file.
- Reset, Undo and the zoom buttons are in the header bar. Arrow keys move between boxes.
- _Simplified_ appears only when simplifying would change the drawing.

## How it fits together

```
jl4-lsp (l4.visualize)  →  FunDecl (@repo/viz-expr)
  →  LadderModel   answers, values, verdict, what is moot     (model/ladder-model.ts)
  →  look()        a pure layout: boxes, chips, groups, wires  (view/look.ts)
  →  LadderPane    Svelte Flow draws the boxes and chips, an SVG layer the rest
```

- `model/` keeps the answers, the undo stack and the verdict. It evaluates booleans here
  and asks the server for anything else (`L4Connection`).
- `view/look.ts` has no DOM: give it the tree, the values and a text measure, and it
  returns positions. The tests run it with a fixed-width measure.
- `view/ladder-pane.svelte` turns the layout into Svelte Flow nodes
  (`leaf-node.svelte`, `chip-node.svelte`) and draws groups and wires in
  `look-layer.svelte`.
- `ask/` is the _Interview_: the server's query plan picks the next question.
- The tree, its decoding from the wire and its three-valued reading come from
  `@repo/ladder-core`.

## Commands

```bash
npm run dev    # a sample rule at http://localhost:5173
npm test       # vitest
npm run check  # svelte-check
```

Build from the repository root (`npm run build`) after changing a package this one uses.

## Using it in another app

Add a Svelte app under `ts-apps/` and import from this package, as
[the VS Code webview](../../ts-apps/webview/src/routes/+page.svelte) does. The
[demo route](./src/routes/+page.svelte) shows a hard-coded rule with a mock backend.

## License

Apache License 2.0
