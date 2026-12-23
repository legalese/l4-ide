# L4 ladder visualizer

A Svelte library that draws an L4 rule as a ladder diagram and lets you answer its
questions on the picture. VS Code (the _Show decision graph_ code lens) and the web editor
use it. It also holds the _Interview_, which asks a rule's questions one at a time.

![a ladder with a CONSIDER](./images-for-docs/ladder.png)

> **Status, 2026-12-19.** This page describes the renderer as it runs on `main`.
> On `unstable`, since the sync of `main` (legalese/l4-ide#1121), the language server sends it a different tree, and some of what follows does not happen:
> no code lens opens the _Wizard_; a `CONSIDER` arrives as rows, one per case, so there are no case chips, no lanes and no _no answer_ at a case with no branch;
> a call of another rule is a closed box, never a frame drawn open; the header does not show the rule's head as written, and Cmd/Ctrl-click on it does nothing, though holding Cmd or Ctrl still underlines it as if it would;
> and _Simplified_ is always shown, because no server here says whether simplifying would change the drawing.
> The code for all of these is kept for a later port; until then, read the rows of the tables below that mention them as describing `main`.

## Reading a ladder

| On the picture                        | In the rule                                                |
| ------------------------------------- | ---------------------------------------------------------- |
| Boxes in a row, joined by _and_       | `AND`: every box on the wire must hold                     |
| A grey group headed _any of_          | `OR`: one lane must hold                                   |
| A group with a small circle           | `NOT`                                                      |
| A group headed _depends on …_         | `CONSIDER`: one lane per case, each starting with a chip   |
| A group headed _the first that holds_ | `IF … THEN … ELSE` or `BRANCH`                             |
| A group headed _if_ … _then_          | `IMPLIES`                                                  |
| A dashed frame headed by code         | A call of another rule in the file, drawn open             |
| The circle at the end                 | The answer so far: _holds_, _does not hold_, _not decided_ |

When the rule stops at a case a `CONSIDER` has no branch for, the circle says _no answer_.

The header bar shows the rule's head as written, as code, in the editor's colours.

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
