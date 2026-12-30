# Ladder Diagrams 2026 — Design Document

Status, checked 2026-12-29 against `unstable` 3e958e4345: much of this is built on `unstable`: the layout (`ts-shared/ladder-core`, §5) and the drawing for any web page (`ts-shared/ladder-svg`), which two of the demonstration sites use; for a reader who starts from `main`: [the ladder on any web page](../../as-built/ladder-and-compiled-backend.md).
The editor does not use `ladder-svg`: it draws with the view in `ts-shared/l4-ladder-visualizer`, which is `main`'s but for some lines and has a layout of its own (`look.ts`); from `ladder-core` it takes the tree and its values.
Dagre, which the text below calls current, is in neither tree.
`main` has neither `ladder-svg` nor the layout: its `ladder-core` is the tree, its decoding and its values.

**Status:** Draft v1, written design-first; much of it has since been built. §14 is the status board, and §22, §24's I-b and I-d, §25's "What was built", §26 and §27 each say what shipped; §28 describes the code in the change that adds it.
**Branch:** `mengwong/ladder-diagrams-3` · worktree `~/src/legalese/l4wt/ladder-diagrams-3`
**Author of record:** Meng (design), drafted with Claude
**Supersedes:** the Dagre + SvelteFlow layout path in `ts-shared/l4-ladder-visualizer`

---

## 0. Lineage — what we are refreshing

We have been through three iterations of the AND/OR ("ladder logic") visualizer:

| #                                                              | Stack                                                      | Layout method                                                                                                        | Centers?        |
| -------------------------------------------------------------- | ---------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------- | --------------- |
| 1. Haskell `ladder-diagram` (`insert-ladder-diagram` branch)   | Svelte + npm `ladder-diagram`, fed `RuleNode`/`AndOr` JSON | the library's relay-circuit renderer                                                                                 | n/a — dead IR   |
| 2. **layman** (`~/src/legalese/sandbox/mengwong/layman`)       | Next.js + React Flow                                       | hand-rolled **two-pass recursive**: lay children naively → measure bbox → `pos = (bbox − child)/2` on the cross-axis | ✅ intrinsic    |
| 3. **current in July 2026** (`ts-shared/l4-ladder-visualizer`) | SvelteFlow (xyflow) + **Dagre**                            | general DAG layout; OR-branches sandwiched with invisible source/sink "bundling" nodes                               | ❌ right-aligns |

**Root cause of the right-alignment infelicity (iteration 3):** Dagre is a general layered-graph drawer with no notion of "center this AND/OR nest under its parent." Nesting is faked with invisible bundling nodes. On top of that, `displayers/flow/layout.ts` converts Dagre's center-anchor to SvelteFlow's top-left anchor by subtracting `w/2, h/2` for normal nodes **but skips that shift for bundling nodes** — so group containers sit half a box off from their contents. The code comment already concedes "the anchor positions for the grouping nodes were indeed not being set correctly."

layman does not have this problem because centering is _intrinsic_ to its recursion. The design in `tmp/box model.pdf` is the fully-principled version of layman's idea, and is the north star for 2026.

**What we keep:** the Haskell side (`L4.Viz.Ladder` → `VizExpr.IRExpr`) is **topology-only** — n-ary `And`/`Or`/`Not`/`UBoolVar`/`App`/`InertE` with stable `id` and `atomId`, no geometry. That boundary is correct and stays.

---

## 1. Goals & non-goals

### Goals

- A single layout/render engine that serves **four consumers** (§2) from one source of truth.
- **Natural centering** of nested AND/OR groups down the z-axis (fix the headline infelicity).
- **Print-grade** output: A3 and larger, resolution-independent, Tufte-approved line work.
- Faithful realization of the **BBE box model** (`tmp/box model.pdf`) and the **ladder-logic semantics** (`tmp/ladder logic and or tree visualization.pdf`, 2023-05-21).
- Preserve the existing interactive features the IDE relies on (toggle leaf T/F/U, hover, inline-expr expansion, eval).

### Non-goals (for v1)

- Replacing the Haskell `IRExpr` topology IR. (Boundary stays; we may _extend_ it — §11.)
- Re-deriving the LSP/eval protocol (`l4/evalApp`, `l4/inlineExprs`, `l4/queryPlan`). We consume it.
- General graph layout. This engine is _purpose-built_ for AND/OR trees, not arbitrary DAGs.

---

## 2. Consumers / output targets

The choice of technology is driven by the consumers, not vice-versa.

| Target                   | Context                             | Demands                                                                                   |
| ------------------------ | ----------------------------------- | ----------------------------------------------------------------------------------------- |
| **A. jl4-web**           | SvelteKit web app                   | embed in a Svelte component; interactivity; pan/zoom                                      |
| **B. VS Code extension** | webview (HTML/JS iframe)            | same as A, constrained viewport sizing                                                    |
| **C. Standalone**        | its own web page; embeddable widget | self-contained; no IDE deps; framework-light                                              |
| **D. Print artwork**     | A3+ poster, PDF                     | vector, resolution-independent; precise typography & hairlines; **headless** (no browser) |

A, B, C are all _browsers_ → same substrate. **D is the discriminator.**

---

## 3. Technology decision

### 3.1 Substrate: SVG

Print (target D) forces the choice. SVG is resolution-independent vector, native to all three browser targets, serializes to press-ready PDF at any size, and is the natural medium for Tufte-grade hairline rules and high data-ink ratio.

| Substrate          | A/B/C (browser)   | D (print A3+)                   | Connectors/ports         | Verdict   |
| ------------------ | ----------------- | ------------------------------- | ------------------------ | --------- |
| **SVG**            | native            | vector → PDF, any size          | first-class paths        | ✅ chosen |
| HTML/CSS flex      | auto-centers      | poor print, page-break fiddly   | needs SVG overlay anyway | ✗         |
| Canvas / WebGL     | fast, interactive | **raster — wrong for print**    | manual                   | ✗         |
| SvelteFlow + Dagre | DOM-bound         | not printable, headless-hostile | the current bug source   | ✗         |

### 3.2 The decisive call: a pure, substrate-independent layout core

> **Layout must not depend on DOM/browser text measurement.**

Every prior iteration bound layout to the browser (`node.measured.width`, React Flow measured nodes). That is _exactly_ why none can render headless for print. We invert it:

```
LayoutCore :  IRExpr  ×  TextMetrics  ×  ViewSpec   →   Scene IR
              (topology)  (injected)     (fold set,        (flat & resolved:
                                          eval, scale,      absolute coords, ports,
                                          orient, page?)    connector paths, tagged
                                                            primitives, pre-broken text)
```

`TextMetrics` is **injected** as a strategy:

- **Browser** (A/B/C): Canvas 2D `measureText` (no DOM reflow needed) — or a cached metrics table.
- **Headless/Node** (D): a font-metrics library (`fontkit` / `opentype.js`) loading the _same_ webfont, so screen and print agree to the pixel.
- **Small / Tiny scales**: measurement is constant → no font metrics required at all.

Because the geometry tree is computed analytically (sizes from intrinsic element size + margins, never from reflow), the same core feeds every renderer. This is the "write once, render everywhere" payoff, and it is what box-model.pdf's algebra was designed to enable.

The BBE tree (§5) is the core's _internal_ layout mechanism; what it _emits_ is a **Scene IR** (§4.2) — a flat, resolved, tagged drawing model that both renderers consume without re-deriving geometry. The single config both web and print accept is the **ViewSpec** (§4.3). These two contracts are what keep the renderer overlays thin (§4.1).

### 3.3 Where the core lives: TypeScript

All four consumers are JS-reachable (browsers + Node for headless print). A single TS core feeds all renderers; no divergence between a Haskell print path and a TS web path. Haskell remains topology-only and emits `IRExpr` JSON over the existing LSP/WASM channels.

---

## 4. Architecture overview

One shared base with two thin, _additive_ renderer overlays — the **90 / 10 / 10**
split. The overlays sum past 100% on purpose: they _add_ behaviour to a base that
never forks (§4.1).

```
              ┌────────────────────────────────────────────────────────┐
  Haskell     │  L4.Viz.Ladder → VizExpr.IRExpr   (topology only)       │
              └────────────────────────────┬───────────────────────────┘
                                JSON (LSP/WASM)  ← UNCHANGED boundary
  ViewSpec ──────────────┐                 │
  {foldSet, eval(s),     │   ┌─────────────▼───────────────────────────┐
   scale, orient, page?} └──▶│  @repo/ladder-core    (pure TS, no DOM)  │  ~75%
                             │    IRExpr → BBE tree (align-then-stack)  │
  TextMetrics ──────────────▶│    → SCENE IR  (flat, resolved, tagged)  │
  (injected; font-parity)    └────────────────────┬────────────────────┘
                                                   │  Scene IR — the contract
                             ┌─────────────────────▼───────────────────┐
                             │  @repo/ladder-svg   (shared SVG emit)    │  ~15%
                             │  Scene IR → <rect>/<path>/<text><tspan>  │
                             │  DOM-node sink (browser) │ string (Node) │
                             └────────┬────────────────────────┬────────┘
                                      │                        │
                   ┌──────────────────▼──────┐   ┌─────────────▼──────────────┐
                   │  web overlay        ~10% │   │  print overlay        ~10% │
                   │  events, fold carets,    │   │  page A3/A2…, ink theme,   │
                   │  hover, FLIP transitions │   │  bake ViewSpec, tile,      │
                   │  opt. foreignObject text │   │  SVG string → PDF          │
                   │  viewBox pan/zoom        │   │  (resvg / headless Chrome) │
                   └──────────┬───────────────┘   └────────────────────────────┘
          ┌──────────────────┼──────────────────┐
       jl4-web        VS Code webview      standalone widget
```

Packages (names provisional, §12):

- **`ladder-core`** — IRExpr → BBE → Scene IR. Pure; no DOM, no Svelte. (~75%)
- **`ladder-svg`** — Scene IR → SVG primitives; DOM-node sink (browser) + string sink (headless). Shared by both overlays. (~15%)
- **`ladder-web`** (or fold into `l4-ladder-visualizer`) — Svelte interactive overlay. (~10%)
- **`ladder-print`** — Node CLI: ViewSpec → SVG string → PDF, A3+. (~10%)

### 4.1 Why it sums to 110% — the factoring discipline

The two renderer overlays are not _slices_ of a pie that must total 100; they are
**additive** behaviour on a base that never branches. `ladder-core` and the shared
SVG emit (~90%) are byte-identical for every target. Each overlay then _adds_ a
little — events/animation for web, page-setup/PDF for print. Summing past 100% is
the signature of clean layering; if the overlays summed to _exactly_ 100% it would
mean the core had been forked per target. The two contracts below (Scene IR,
ViewSpec) are what hold the line.

### 4.2 Scene IR — the core → renderer contract

The core does **not** hand renderers a BBE tree; it hands a flat, resolved drawing
model. Every primitive carries absolute coordinates **and** semantic tags, so the
web overlay can attach behaviour and the print overlay can restyle — neither
re-derives geometry:

```ts
type ScenePrim =
  | {
      kind: "box";
      id: NodeId;
      atomId?: AtomId;
      rect: Rect;
      role: "leaf" | "group" | "placeholder";
      state: "live" | "inert" | "dead" | "eliminable";
      folded?: boolean;
      label?: TextRef;
    }
  | {
      kind: "wire";
      from: Port;
      to: Port;
      path: PathSeg[];
      role: "rail" | "rung" | "stub";
      state: ScenePrim["state"];
    }
  | {
      kind: "glyph";
      at: Pt;
      role: "power-terminal" | "inverter" | "changeover";
    }
  | {
      kind: "text";
      id: NodeId;
      lines: TextLine[];
      bbox: Rect; // pre-broken
      anchor: "start" | "middle";
      style: TextStyleRef;
    };
type Scene = { size: Size; prims: ScenePrim[]; viewSpec: ViewSpec };
```

Key points: coordinates are absolute (no nesting to resolve at paint time);
**text is already line-broken** by the core via `TextMetrics`; `id` is positional
(fold state, animation tracking — and the `eliminable` key, §15.2), `atomId` keys
leaf _values_. The Scene IR is the seam that keeps both overlays ~10%.

### 4.3 ViewSpec — the shared "what to draw"

Interactivity is dynamic on web; print needs a _frozen_ configuration. One
serializable record is the input to the core for **both**:

```ts
type ViewSpec = {
  foldSet: Set<NodeId>; // which interior nodes are collapsed
  eval: Record<AtomId, UBoolValue>; // leaf assignment(s); [] = no eval
  overlay?: ViewSpec[]; // multi-panel diff (e.g. two readings)
  scale: "full" | "small" | "tiny";
  orient: "LR" | "TB";
  page?: { size: "A4" | "A3" | "A2" | "A1"; tile?: boolean }; // print only
  theme: "screen" | "ink";
};
```

Payoff: the live web view's state _is_ a ViewSpec — serialize it and hand it to
the print path to **"print exactly what I'm looking at,"** including the two-panel
s 415 diff (`overlay`, §15.3). Print stops being an afterthought; it is "render
this ViewSpec to paper."

### 4.4 Text: `foreignObject` is enhancement-only; font parity

To keep print first-class, the **canonical** text path is SVG `<text>/<tspan>` —
the core pre-breaks lines (§4.2) so screen and paper lay text identically.
`foreignObject` (HTML text: wrapping, a11y, rich inline markup) is a **web-only
progressive enhancement layered over** the tspan path — never the _only_ way text
renders, or print breaks. Corollary: **font parity** — the injected `TextMetrics`
must be backed by the _same_ font file in browser (`measureText`) and Node
(`fontkit`), or line breaks diverge between screen and page. One font asset, two
agreeing metric providers. Colour→ink is a `theme` parameter in the SVG-emit step,
not a second layout.

---

## 5. The BBE layout core (the heart)

Transcribed and formalized from `tmp/box model.pdf`.

### 5.1 Types

A **BBE** is a (BBox, Element). The BBox augments the drawn element with margins and ports:

```
BBox = {
  bbw, bbh         // bounding-box width, height
  bblm, bbtm,      // left, top,
  bbrm, bbbm       // right, bottom margins
  ports: Port[]    // input/output connection points
  protrudeT?, …    // label-parking overflow (PrePost), §5.6
}
Element = drawn content (leaf box, or a compound of child BBEs)
```

**Parked-origin invariant:** the bounding box's top-left is always at local `(0,0)`. The _visible_ element may depart from the origin (pushed in by left/top margins); the bbox never does. This is what makes composition associative.

### 5.2 Margin operators

| op     | meaning                                                  |
| ------ | -------------------------------------------------------- |
| `>>>`  | move element **right**, add left margin, grow bbox       |
| `<<<`  | add **right** margin (element does not move), grow bbox  |
| `\|/`  | move element **down**, add top margin, grow bbox         |
| `/\|\` | add **bottom** margin (element does not move), grow bbox |

### 5.3 Combine = **align, then stack**

To combine sibling BBEs along an axis:

1. **Align.** Find the max extent on the cross-axis (e.g. widest child `bbw=60`). Widen _every_ child's bbox to that max and **re-margin** to locate its element within — for centering, split the slack evenly into left/right (or top/bottom) margins. Centering falls out of the re-margining; no engine fights us.
2. **Stack.** Lay children along the main axis with a fixed gap (e.g. 8). The result is a new BBE whose single bbox contains the compound element.

### 5.4 The compound-nesting invariant (the elegant bit)

When stacking produces a new parent BBE:

- center it by moving its visible elements right by `leftMargin` and expand `bbw` by _both_ left and right margins, **but**
- **set the new BBE's `bblm` and `bbrm` to 0.**

Why: so that when this BBE later nests into a _grandparent_, its ports are computed at the very edges of its bounding box and land in the right place. This is the invariant layman and the Dagre version both lack, and it is what lets nesting compose cleanly down the z-axis.

### 5.5 AND vs OR; orientation

|                           | LR (default)                              | TB                            |
| ------------------------- | ----------------------------------------- | ----------------------------- |
| **AND (`All`)** = series  | stack **horizontally**, center vertically | stack vertically (series)     |
| **OR (`Any`)** = parallel | stack **vertically**, center horizontally | stack horizontally (parallel) |
| leaf                      | upright                                   | rotated 90° CW                |
| "true" line               | on top                                    | on the right                  |
| "false" line              | on the left                               | on top                        |
| parent margins            | left/right                                | top/bottom                    |
| ports default             | top, horizontal-center                    | vertically centered           |

### 5.6 PrePost labels

A disjunctive OR is often surrounded by prose ("if any of the following are true…"). That text needs a parking spot that does not interrupt the flow. Rather than abusing the top margin (breaks invariants), introduce **protrude params** (`protrudeT`, etc.) — an overflow band above/around the bbox reserved for labels. (Open: finalize the protrude model — §13.)

### 5.7 Ports & connectors

- Every BBE has **input/output ports**. Default in LR = "top" (offset from `bbtm` by a default amount) and horizontal "center". Ports may be restyled top/bottom/left/right/middle.
- Explicit port locations are relative to the **element origin** (go right by `bblm`, down by `bbtm`, then adjust by `pl/pt/pr/pb`).
- **Ports sit against the inner element, not the bounding box** — internal margins (`bblm/bbtm/bbrm/bbbm`) are accounted for when drawing connections.
- **Connectors** are drawn at _compound_ time (parent → each child's in/out port), because the child BBEs are absorbed into the parent and would otherwise have no one to draw them. The parent's own connectors sit at the very edges of its bbox — see §5.4 for why `bblm/bbrm=0` matters here.

---

## 6. Ladder-logic semantics (TRUE / FALSE / UNKNOWN)

From the 2023-05-21 sketch. A leaf's state is:

```
type Default = Either (Maybe Bool) (Maybe Bool)
                       └── Left ──┘  └── Right ──┘
   Left  = no user input; fall back to "TYPICALLY yes/no" if a default exists
   Right = user input given (Yes / No / Don't Know)
```

Leaf rendering as a relay contact:

- **known true** → raised bump / closed contact (current flows through)
- **known false** → the dead ink (current stopped); drawn with no break glyph since 2026-11-27, see the ruling in §15.1
- **unknown** → plain pass-through box (grey)

**Ruling (Meng, 2026-11-28, typed in chat), box outline:** on the light and dark looks a box's outline carries its value by weight (variant A of a comparison page): a TRUE box has a border as thick as a live wire (3.4 px, `flowWidth("closed")`), drawn inside the box so nothing moves; an UNKNOWN box keeps the thin 1.5 border it had; a FALSE box has no border; the pale washes stay; the dashed ghost box and call panels are untouched, and dotted presumed-state outlines are kept (a presumed TRUE box is also thick; that is not part of the ruling, see the next paragraph); condition: the ink theme, which the documentation figures use, is left exactly as it was (byte-identical to the emit before this ruling); not adopted: variant B (every box `boxFill`, the border the only carrier) and B with the FALSE wash; note verbatim: "Let's go with A. Commit plan A."; the source page was a private artifact and is not linked.
**Superseded for leaf boxes by the halves ruling below:** a TRUE leaf's thick line is on its top half, not all round, a FALSE leaf under a NOT has a thick line on its bottom half and not none, and a presumed TRUE leaf's thick half is dotted; a folded group still follows this paragraph.

**How the outline is drawn, decided by Claude 2026-11-28, pending Meng's review (not a ruling):** `sceneToSvg(scene, theme, { boxState })` takes `"weight"` or `"outline"`; the default is `"outline"` when the palette is `INK_PALETTE` (the theme name `"ink"` too) and `"weight"` for every other palette, so a caller's own `Palette`, even one spread from `INK_PALETTE`, gets `"weight"`; the thick border is inset so its outer edge is the rect's own; a presumed (TENTATIVE, §22) FALSE box keeps its fine dotted 1.5 border and a presumed TRUE box is thick and dotted with the dots scaled to the stroke; a folded group follows the rule by its value and, while unknown, keeps its own bluish fill; the border keeps its state ink; `ts-shared/ladder-svg/test/fixtures/ink-before-box-weight.json` holds ten scenes and the strings the ink emit returned for them before this ruling, and `border-weight.test.ts` holds the current ink emit to them.
For leaf boxes, this paragraph's statements that a TRUE box has a thick border, that a FALSE box has none (a FALSE leaf under a NOT has a thick bottom half) and that a presumed TRUE box is thick and dotted are superseded by the halves ruling below, and its statement that the border keeps its state ink is superseded for a TRUE leaf by the border-colour ruling below; a folded group still follows this paragraph, and keeps `pal.live` all round.

**Ruled 2026-11-28 (Meng, typed in chat; landed in #901), box outline, halves:** the thick line of a leaf box is drawn on one half of its outline, with nothing on the other half, so that it shows current running through the box.
His request, verbatim: "When a leaf node that is immediately wrapped by a NOT takes a false value, draw a thick line only for the bottom half of the border around the box. When a leaf node that is not immediately wrapped by a NOT takes a true value, draw a thick line only for the top half of the border around the box. Currently the thick line is drawn for both upper and lower halves of the border. This should show current flowing through true nodes, and through not(false) nodes, with a small visual distinction. In the not(false) node the current gets to the not-circle icon and keeps going."
His ruling on the page that showed the other half bare and thin, verbatim: "Box Border Weight: halves: other half bare. in the case of a NOT(false), i note the border colour is red; then there is a short line segment going from the node box to the NOT circle icon, which appears in green. that short line segment is currently thick green. can we make it thick red, please. in the dark theme, colour, the horizontal line segments appear to be a slightly different brightness than the box border. this could be an optical illusion."
Option taken: the other half bare; the thin variant and the `boxHalves` option it needed are not in the code.
What the code does, in the weight look (every palette but `INK_PALETTE`; `{ boxState: "outline" }` and the ink theme are as they were):
a TRUE leaf with no NOT immediately round it has the thick line on its top half, the half above the box's horizontal midline;
a FALSE leaf with a NOT immediately round it has it on its bottom half;
a leaf that blocks current, FALSE with no NOT or TRUE under a NOT, has no thick line: it is bare, or fine-dotted when presumed, in its own ink, and a TRUE leaf under a NOT keeps its green wash;
an UNKNOWN leaf, with or without a NOT, keeps the thin border;
a presumed leaf keeps its dots, so its thick half is dotted and a presumed leaf that blocks keeps its fine dotted border.
`layout` marks a leaf box `negated` when a NOT is drawn immediately round it (the NOT with no scope frame, §21), puts `onward`, the flow past the NOT's bubble, on the wire from that leaf to the bubble, and names the leaf on that wire (`leaf`); `negated` is absent everywhere else, `onward` and `leaf` are absent everywhere else and also when current display is off, and `flow` on that wire is unchanged.
The renderer draws that wire at the stronger of `flow` and `onward`, so the wire that was thin and pale (the leaf is false and does not conduct) is thick (3.4 px, a lit wire's) when the current has arrived at the NOT and 2.3 px (a streamer's) when an earlier box has stopped it; when the leaf is FALSE it is drawn in the box's own border ink, `pal.dead`, as Meng asked.
That ink is the rose-red `#a8483e` on the light look and a light grey, `#c3c9d0`, on the dark look, where `pal.dead` is grey and not red; the wire past the circle keeps the live wire's colour.
Decided by Claude 2026-11-28, pending Meng's review, none of it ruled: a TRUE leaf under a NOT draws bare, with no thick line (his words never cover that case), and keeps its green wash; a folded group keeps the thick line all round; the decision's own box (role `head`) is drawn as a leaf is, halves included; the thick bottom half of a FALSE leaf under a NOT is in the box's own ink, `pal.dead`, as his remark that its border is red implies; a folded group's all-round border keeps `pal.live` (plan A; unsettled); where a streamer wire runs into a TRUE box, the border takes the streamer's slate colour, because he asked for the wire's actual colour; an unanswered leaf the reader has assumed false has its wire lifted but in the live wire's colour, because its box does not say FALSE.
**Ruled 2026-11-28 (Meng, typed in chat; landed in #901), border colour:** his last point, that the dark look's horizontal wires and the box border differ in brightness, was not an optical illusion, and he ruled on a page that showed a TRUE box's border in its state ink and in the wire's colour, verbatim: "a true box's border should use the wire's colour, so the current reads as one colour".
Measured 2026-11-28 from the palettes by relative luminance, the difference was real: border `live` `#4ec97a` 0.448 against the live wire `wireMade` `#7ee39c` 0.618 on the dark look (contrast 1.34:1, the wire brighter), and `#1a7f37` 0.157 against `#0f5c2a` 0.079 on the light look (1.60:1, the wire darker).
What the code does: the thick top half of a TRUE leaf, plain or presumed, is stroked with the stroke of the wire the renderer draws into that box, the wire that ends at the box's in-port, taken from `links.drawn`, which calls `wireStroke` for every wire except the lifted wire out of a FALSE negated leaf, so the two cannot drift.
That is `wireMade` in a made circuit, `wireMadeProvisional` where the making rests on assumptions, `wireClosed` where the circuit is not complete, and `wireStreamer` where the leader has not arrived and the box conducts on its own, unless the wire into it is the open connector of §20, from a leaf box or a NOT that passes nothing into a TRUE leaf drawn as a box (since 2026-11-30 that wire is an open one, and the half is the same slate through the open-wire exception below), and also where section 22 caps a connector at a streamer, which it does for the connectors beside any element of a series that conducts only on a presumption or an assumption (a presumed box, or a group holding one), and for the fan curve into an OR rung that does, so the first box of such an OR rung shows slate whether or not it is the presumed one, and a box fed by such a connector shows slate even in a made circuit (a presumed box that is first in the top-level series and fed by the rail is not capped, and keeps `wireMadeProvisional`); the strongest flow wins if several wires end there.
The one case where the half is not the wire's own stroke is an open wire into the box, decided below.
Where no wire with a flow is drawn into the box (current display off, or nothing ending at its in-port) the half keeps `pal.live`.
The decision's own box does have a wire drawn into it, the rail out of the body, and follows it.
Not changed: the thick bottom half of a FALSE leaf under a NOT and the wire to its NOT (the `dead` ink), the wash, the text ink, the thin UNKNOWN border, a folded group's all-round border (`pal.live`; unsettled), the outline look and the ink theme.
Border contrast against the page and against the box's own fill, computed 2026-11-28 by a script from the palettes (WCAG relative luminance), now for each ink the border can take, light look then dark look:
`live` (before; kept where no wire is drawn into the box) 5.08 and 4.52, then 7.82 and 5.87;
`wireMade` 8.13 and 7.24, then 10.48 and 7.87;
`wireClosed` 17.22 and 15.34, then 13.20 and 9.92;
`wireStreamer` 3.88 and 3.45, then 6.45 and 4.84;
`wireMadeProvisional` 3.16 and 2.82, then 4.02 and 3.02;
`wireOpen` and `wireOpenPanel`, the inks a TRUE box's half no longer takes (decision below), against the box's own fill only, recomputed 2026-11-29 from `palette.ts` with the same formula: `wireOpen` 1.25 on the light look and 1.50 on the dark look, `wireOpenPanel` 2.31 and 1.95, all under the table's lowest figure, 2.82; the half takes `wireStreamer` there instead, 3.45 and 4.84.
What the ruling brings and he did not choose: a TRUE box on a path that does not complete has a border of `wireClosed`, near-black on the light look and near-white on the dark look, and not green; a TRUE box the leader has not reached has the streamer's slate, and so does one whose only wire in is an open one (decision below); and a TRUE box in a circuit that rests on assumptions, other than one fed by a connector that section 22 caps (slate, above), has the muted `wireMadeProvisional` green, whose contrast against the box's own fill is 2.82:1 on the light look, below the 3:1 usually asked of a line that carries meaning.
**Decided by Claude 2026-11-29, pending Meng's review (not a ruling; landed in #901), a TRUE box fed only by an open wire:** an independent code review found that the rule above gave such a box the open wire's own grey.
The case is `implies(a UNKNOWN, b TRUE)` with current shown (`implies(a FALSE, b TRUE)` draws the same open wire into b, because the leader stops at a settled FALSE as it does at an unknown one): the requirement box is TRUE and the one wire into it is open, so its thick half was `wireOpen` (`#d6dadd` on the light look, `#4a4f57` on the dark look) at 3.4 px, a faint bar on the box's own green wash.
Counted 2026-11-29 in the visa and joint call-panel layouts that `box-wire-ink.test.ts` draws, which the test now requires to contain such a box: one to three TRUE boxes in each (2 of the 11, 3 of the 7, 2 of the 5 and 1 of the 4 TRUE boxes that draw a thick half; a TRUE box under a NOT draws none) are fed only by an open wire, there `wireOpenPanel`; the count for the 7 was 2 before the open connector of §20, recounted 2026-11-30 with the test's own layouts, and the other three are unchanged.
An open wire does not mean the circuit is not made: in `OR[AND[q FALSE, OR[AND[y TRUE, z FALSE], w TRUE]], r TRUE]` the circuit is made (through r), and y is TRUE and fed only by an open wire, so it is drawn slate; the test `an open wire does not mean the circuit is unmade` pins it.
What the code does: where the wire into a TRUE leaf is an open one, the test being the wire's flow (`open`) and not its ink, so `wireOpen` and `wireOpenPanel` are both caught, the half takes the stroke of `wireStreamer`, the slate a box that conducts on its own already wears when the leader has not arrived, because an open wire means the leader has not arrived and no box beside this one is closed, which is what that colour already says; since 2026-11-30 an open wire into a TRUE box can also be an unfed connector (§20), whose box is TRUE on its own, and the half is the same slate there.
Its contrast against the box's own fill, 3.45 on the light look and 4.84 on the dark look, is above the table's lowest figure, 2.82 (`wireMadeProvisional` on the light look), where the open inks are below it (list above).
Not changed: the NOT circle, whose fill and ring are the wires' colours as ruled below, so an open wire still gives the open wire's grey there (the rows and the list of faint cases below record it); every other ink in the list above; the outline look and the ink theme.
Pins: `box-wire-ink.test.ts`, "implies(a UNKNOWN, b TRUE)", the hand-built open-wire test (with and without panels) and the open-wire case of `everyHalfFollowsItsWire`.
**Ruled 2026-11-28 (Meng, typed in chat; landed in #901), the NOT circle:** he first said he was "a bit on the fence" about drawing the circle in its wire's colour, "because we do want the NOT circle to illustrate semantics of \"here we reverse the value of what comes in\"", was shown four candidates, and ruled, verbatim: "Fill in the incoming wire's colour, Ring in the outgoing wire's. because surrounding = encapsulation = function parens = ring; the inner colour represents the \"inner value\" that gets transformed".
His reason, in short: the ring surrounds, as function parentheses do, so it is the result; the fill is the inner value that the NOT transforms.
What the code does, in the weight look (every palette but `INK_PALETTE`): the fill of a NOT circle is the stroke of the wire drawn into the circle, and its ring is the stroke of the wire drawn out of it, for every circle the renderer draws, a NOT round a group included.
Both come from `links.drawn`, the one place that says how a wire is stroked, which also draws every wire and gives a TRUE box's half line its colour (except where the wire into the box is open, decided above), so the circle cannot drift from its wires; the wire into the circle of a negated FALSE leaf is the one drawn in `pal.dead`, so that circle's fill is `pal.dead`.
Decided by Claude 2026-11-28, pending Meng's review, not part of his ruling: a side with no wire drawn keeps today's colour for that part (the value fill, `inverterStroke`), and with neither drawn (current display off) the circle is today's element byte for byte, as it is in the outline look and the ink theme.
Decided by Claude 2026-11-28, pending Meng's review, not part of his ruling: the ring is 2.4 px, drawn inside today's outer edge (centre radius 4.55 against 5, so the outer radius, 5.75, and the centre are unchanged and the layout is untouched); the fill disc inside it is 6.7 px across.
Contrast, computed 2026-11-28 by a script from the circles the renderer draws, ring against the page and fill against ring, light look then dark look:
NOT(FALSE) alone and in a made circuit: ring 8.13 and fill 1.42, then ring 10.48 and fill 1.06;
presumed NOT(FALSE), where the circuit rests on the presumption (the value in `defaults` with provenance `default`; recomputed 2026-11-29 from the emitted circle): ring 3.16 and fill 1.81, then ring 4.02 and fill 2.46, both fills above 1.5; an earlier version of this list put presumed NOT(FALSE) with the plain case, but measured it on a value supplied as an answer carrying a `default` tag, which is not a presumption;
NOT(FALSE) in a circuit that does not complete: 17.22 and 3.00, then 13.20 and 1.34;
NOT(FALSE) the current has not reached: 3.88 and 1.48, then 6.45 and 1.53;
NOT(TRUE) and a NOT round a true group: 1.41 and 12.25, then 2.00 and 6.61;
a NOT round a false group: 8.13 and 5.78, then 10.48 and 5.24;
NOT(UNKNOWN): 1.41 and 1.00, then 2.00 and 1.00;
NOT(UNKNOWN) the reader has assumed false: 3.16 and 1.00, then 4.02 and 1.00.
What the ruling brings and he did not choose: where the wire out is not lit, the ring is the open wire's faint grey (1.41:1 against the page on the light look, 2.00:1 on the dark look), and a NOT(UNKNOWN) circle, whose fill is the same grey, is that faint, where today's is a white circle with a dark outline (17.22:1 between fill and outline on the light look); and where the two wires are alike in brightness the fill and the ring read as one disc.
The cases with a fill to ring figure under 1.5:1 are NOT(FALSE) in a made circuit (1.42 on the light look, 1.06 on the dark look), NOT(FALSE) in a circuit that does not complete on the dark look (1.34), NOT(FALSE) the current has not reached on the light look (1.48), and NOT(UNKNOWN), both the plain case and the assumed one (1.00 in both looks).
The pins are `ts-shared/ladder-svg/test/box-halves.test.ts`, `ts-shared/ladder-svg/test/box-wire-ink.test.ts`, `ts-shared/ladder-svg/test/bubble-ink.test.ts`, `ts-shared/ladder-svg/test/border-weight.test.ts` and `ts-shared/ladder-core/test/negated-leaf.test.ts`.

Combinator highlighting: when one branch of an OR is true while siblings are unknown/false, show the circuit **closed over** the true element and **stopped** by false ones. True/false lines are drawn against the _inner_ element (margins-aware), per §5.7.

Combinators: **Leaf, Not, All, Any.** `All [A,B,C]` = series; `Any [A,B,C]` = parallel.

**Sub-ordering within groups (nice-to-have):** the sketch orders children for short-circuit legibility — for `All`, false → true → unknown; for `Any`, true → unknown → false; within a group, by selectivity then source order. This is a _presentation_ reorder, not a tree change. Flag as optional (§13) since it interacts with stable IDs and user expectations about source order.

---

## 7. Scale modes

A single `AAVScale` config drives box sizing; same layout logic, different leaf chrome:

| Scale     | Leaf content                                            | Use                                                 |
| --------- | ------------------------------------------------------- | --------------------------------------------------- |
| **Full**  | boxes grow/shrink to fit free text                      | primary reading view                                |
| **Small** | uniform-size boxes, paragraph numbers ("§12.a.1")       | dense overview                                      |
| **Tiny**  | no labels — just the leaf's `Either (Maybe Bool)` value | **minimap**; mouseover auto-recenters the main view |

Because Small/Tiny are uniform/constant-size, they need **no font metrics** — which also makes them the trivial case for headless print.

---

## 8. Text-measurement strategy (keystone for print)

```
interface TextMetrics {
  measure(text: string, style: TextStyle): { width: number; height: number }
}
```

- **Browser**: Canvas 2D `measureText` against the loaded webfont. No DOM reflow → works before mount, works in a worker.
- **Headless/Node (print)**: `fontkit`/`opentype.js` loading the _same_ font file → identical metrics to the browser.
- **Small/Tiny**: constant metrics; the interface is satisfied by a stub.

This single injection point is the difference between "web-only, like every prior version" and "one engine, four targets including print."

---

## 9. Rendering & interactivity

### SVG renderer (`ladder-svg`)

- Pure function `Geometry → SvgNode` (a small VDOM-ish AST), with two sinks: build real SVG DOM (browser) or serialize to a string (Node).
- Tufte defaults: hairline strokes, restrained palette (green = evaluated leaf, grey = unknown, per the sketch), generous whitespace, no chartjunk, labels typeset not boxed where possible.

### Interactive wrapper (`ladder-svelte`, IDE targets)

- Pan/zoom by manipulating the SVG `viewBox` (no SvelteFlow needed) — or `svg-pan-zoom`.
- Event handlers on leaf `<g>` elements: click to toggle T/F/U; hover tooltip; right-click context menu.
- Wires the existing LSP calls: `l4/evalApp`, `l4/inlineExprs`, `l4/queryPlan`. The `atomId` from `IRExpr` remains the stable handle for binding values back.
- Minimap = a second `ladder-svg` render at Tiny scale sharing the same geometry tree; mouseover recenters the main `viewBox`.

### Memory note

The current code leaks `LirNode`s into a long-lived `LirContext` if not disposed. The pure-core design sidesteps this: geometry trees are plain data, recomputed per render, GC'd normally. The interactive wrapper holds only the current tree + view state.

---

## 10. Print pipeline (A3+, Tufte)

```
IRExpr (fixture or live export)
  → ladder-core (Config{ scale, orientation, page: A3|A2|A1, metrics: fontkit })
  → ladder-svg (string sink)
  → .svg  ──(resvg / rsvg-convert / headless Chrome / Inkscape)──►  .pdf  (press-ready)
```

- Resolution-independent: same geometry, any page size, no pixelation.
- Page fitting: compute geometry, then scale `viewBox` to the printable area with a fixed margin; optionally tile across multiple A3 sheets for very large trees.
- Deliverable for stakeholders: a poster of a real statute/contract's decision logic.

---

## 11. Relationship to existing code

### Keep

- `jl4-core/src/L4/Viz/{Ladder,VizExpr}.hs` — the `IRExpr` topology IR and its JSON.
- The LSP custom protocol (`l4/evalApp`, `l4/inlineExprs`, `l4/queryPlan`) and `atomId` identity.
- The TS `viz-expr` schema package (decode `RenderAsLadderInfo`).

### Replace

- `ts-shared/l4-ladder-visualizer/src/lib/displayers/flow/**` (Dagre + SvelteFlow layout, the bundling-node sandwiching, the anchor hack) → `ladder-core` + `ladder-svg`.
- The `LIR` + algebraic-graphs machinery → the BBE geometry tree (simpler, purpose-built).

### Possibly extend `IRExpr` (decide in §13)

- The current IR carries enough topology, but box-model features may want hints: PrePost label text (for §5.6), explicit leaf default (`Either (Maybe Bool) (Maybe Bool)` vs a bare three-valued `UBoolValue`), and possibly NLG labels. Prefer to derive in TS where possible; extend Haskell only when the data isn't recoverable frontend-side.

### Salvage from prior work

- **layman**: the two-pass measure→center recursion is the proven kernel of §5.3. Port the _idea_, formalized via BBE.
- **`enhance/ladder-expressions` branch**: its use of `L4.ExactPrint` to render `App` nodes with their arguments as leaf text — applicable when we render `App ID Name [IRExpr]` leaves. (The branch's IR is dead; the technique is not.)
- **`insert-ladder-diagram` branch**: nothing structural (dead `RuleNode` IR), but the standalone-app build setup (SvelteKit + Vite, fetch-or-inline JSON polymorphism) is a useful reference for target C.

---

## 12. Package & repo layout

```
ts-shared/
  ladder-core/        # ✅ pure: IRExpr → BBE → Scene IR (§4.2); no DOM; ViewSpec (§4.3)
                      #    + the ASCII and Mermaid text carriers (§24)
  ladder-svg/         # ✅ Scene IR → SVG (string sink; DOM sink when E2 wants one)
                      #    + the demos and the standalone/playground harnesses
  l4-ladder-visualizer/   # ☐ existing pkg, to be slimmed to the web interactive overlay
                          #   (re-exports core/svg; drops Dagre/SvelteFlow layout) — E1
tools/
  ladder-print/       # ☐ Node CLI: (IRExpr, ViewSpec) → A3+ SVG/PDF — F1
```

**The split is done** (G6/E4). The seam between the two packages is the **Scene IR**: `ladder-svg` imports `Scene` from `ladder-core` with `import type` and nothing else, so at runtime the renderer has no dependency on the layout engine at all. Its tests build `Scene` literals by hand — no `layout`, no metrics — which is the property under test as much as the output is: if they ever need `layout` to compile, the seam has leaked.

ASCII and Mermaid stayed in `ladder-core`. They are peers of the SVG emit (all three consume `Scene` and nothing else), but they are string-only carriers for the doc pipeline with no sink to speak of, and pulling them out would buy nothing today. If a third backend ever needs its own package, the precedent is set.

Two latent bugs surfaced the moment `ladder-svg` became the **first cross-package consumer of `ladder-core`** — which is the real argument for splitting _before_ E1 rather than during it:

- **`ladder-core`'s package entry point had never resolved.** `exports` promised `./dist/index.js`; `rootDir: "./"` emitted `dist/src/index.js`. Nothing had ever imported the package, so nothing had ever noticed. Both packages now build via a `tsconfig.build.json` that emits only `src/` (the `@repo/boolean-analysis` convention), while `tsconfig.json` keeps typechecking `demo/`, `test/` and `standalone/`. E1 would have hit this from Svelte, where it would have looked like a Vite problem.
- **The SVG emit had no tests.** Nine now (§25.4 lamps, XML escaping, §20 flow weights, §22-vs-§15 dashes, the `data-*` host contract).

---

## 13. Open decisions

1. ~~**Package split now vs later**~~ — **RESOLVED (G6/E4):** split, and split _before_ the IDE integration. See §12: being the first consumer is what proved `ladder-core` was importable at all.
2. **PrePost / protrude model** — finalize how label bands attach without breaking the parked-origin invariant.
3. **Sub-ordering within groups** (§6) — implement the selectivity reorder, or preserve strict source order? Interacts with stable `atomId` and user mental model.
4. **`IRExpr` extensions** (§11) — what, if anything, must move into Haskell vs be derived in TS. **Leading candidate: a `NamedExpr` wrapper for subtree labels** (§16.1) — the wire IR currently can't name an interior node, which folding wants; `@repo/viz-expr` already stubs it out. Decide whether Haskell populates it from the inlined DECIDE/`Where` name, NLG fills it, or both.
5. **Pan/zoom** — `viewBox` hand-roll vs `svg-pan-zoom` dependency.
6. **SVG→PDF tool** — resvg (fast, Rust, no browser) vs headless Chrome (best CSS/font fidelity) vs Inkscape (designer-grade). _(P0 uses `rsvg-convert` for PNG previews.)_
7. **Interactivity in print?** — none, presumably; but confirm whether an "annotated" print mode (showing a worked T/F/U evaluation) is wanted.

---

## 14. Status board (where are we)

_As of 2026-07-21. **PR [#116](https://github.com/legalese/l4-ide/pull/116) MERGED into
`unstable`** (2026-07-18, `5bde53da`) — it carried the whole branch: the viz-expr adapter,
the IMPLIES seam (§25), the `ladder-svg` split, the R1 spike, and **E1 Steps 1 / 2-metrics
/ 3** (identity + `verdictFor`, `canvasMetrics`, the LIR-free `LadderModel`). PR
[#96](https://github.com/legalese/l4-ide/pull/96) merged earlier. The
`mengwong/ladder-diagrams-3` worktree is now merged + stale (0-ahead / 55-behind unstable);
**E1 Step 4+ resume on a fresh branch off `origin/unstable`.** The one uncrossed seam: the
production IDE still renders Dagre (true in July 2026, not now), so a user still sees the bare-TRUE §25f bug — that is
the gap between built and shipped, and it is exactly E1 Step 4→8._

**✅ Call panels and the NOT output bubble (§27): merged into `unstable` on 2026-10-06 by PR #561 (`e6e037d81`).**
PR #561 also carried `l4 verify`'s call read-through from `feat/verify-beta-reduction`, whose PR #520 was closed in favour of it.
A call can be drawn open in place, in a panel shaded by layer; one click sets every copy of a term; a NOT's bubble shows its output.
Server half `afffcb6e5`, client half `ec7cae39e`, plus a Chromium click fix (`463a8a949`): the controller took pointer capture at `pointerdown`, so Chromium retargeted every click to the host and no box cycled or folded; capture now starts only once a gesture is a pan.
☐ Not built: TB panels, FLIP of a panel's rectangle, panels in the IDE (§27.3).

**✅ P0 — Kernel (DONE).** Pure `IRExpr × TextMetrics × ViewSpec → Scene IR → SVG`,
no DOM (`ts-shared/ladder-core/`, `7136ec92`). Centering thesis proven on the s415
fixture — the Dagre right-alignment is gone. Scene IR (§4.2) + ViewSpec (§4.3)
contracts in place.

**✅ Target C — Standalone interactive page (DONE).** `standalone/` (`a43f8dc0`):
click-to-fold/expand, click-to-cycle T/F/U, reading + connective-style controls,
FLIP animation. `npm run standalone`. _(Not yet driven/screenshot-verified live.)_

**✅ Visual language (DONE, beyond the original plan).** §15 ELIMINABLE don't-care
rung; §16 folding + subtree labels; §17 unboxed inert elements (headings /
connectives / disjunctive-medial / straddle-wire); §18 Bézier fan connectors;
§21 NOT (scope frame + inverter bubble); §22 TYPICALLY defaulted-vs-given
(tentative box + streamer-cap).

**◐ P1 — Semantics (PARTIAL).** ✅ T/F/U valuation + per-node override pins (§19,
`04a8eb47`); ✅ current-flow rendering — leader + streamer "lightning model" (§20,
`3b911701`/`f9d5ffd1`); ✅ **`Either (Maybe Bool)` defaulted-vs-given / TYPICALLY**
(§22 — provenance axis, tentative box, streamer-weight presumption; injected data,
awaiting the viz-expr field once PR #92 lands). ❌ Still open: **Full/Small/Tiny
scales + minimap** (§7); group sub-ordering (§13.3); **predicate leaves / typed
values** (§23 — designed, not built: the membrane, `App`-drawn-open).

**◐ P2 — Live data.** Decode real `RenderAsLadderInfo` from the LSP; render real
statutes. Fixture `cheating-415-poh-yuan-nie.l4` already vendored (§15.4). **A1 done:**
`ts-shared/ladder-core/src/viz-adapter.ts` maps the `@repo/viz-expr` wire IR →
ladder-core `IRExpr` + lifts `valuation` and `provenance` side-channels. ☐ Remaining:
the live LSP transport (A2 — `l4/evalApp` · `l4/inlineExprs` · `l4/queryPlan`) and real
browser `measureText` metrics (A4).

**◐ P3 — IDE integration (E1).** Replace the Dagre path in `l4-ladder-visualizer`; restore
eval/inline interactivity; ship to jl4-web + VS Code. **Steps 1 / 2-metrics / 3 done + merged**
(identity + `verdictFor`, `canvasMetrics`, the LIR-free `LadderModel` that keeps the §25f seam
alive with no `expandImplies`). **☐ Step 4** — the `LadderSvg` Svelte displayer — is next and
is the first browser-dependent step. Full plan: `E1-IDE-INTEGRATION.md`.

**☐ P4 — Print pipeline.** `ladder-print` Node CLI; A3+ PDF; a poster. The
`ViewSpec`→SVG-string seam exists; no CLI/PDF yet. Not started.

**✅ `ladder-svg` package split (DONE — G6/E4).** `@repo/ladder-svg` is its own package,
seamed on the Scene IR (§12). It is the first cross-package consumer of `ladder-core`,
which is how we found out that `ladder-core`'s package entry point had never resolved.

**Cross-cutting open** (see also §13): N-line straddle + trailing `Post` (§17); font
parity for real metrics (§4.4, P0 uses an estimator); `NamedExpr` wrapper for subtree
labels (§13.4). **Landing:** PR [#116](https://github.com/legalese/l4-ide/pull/116) into
`unstable`; re-merge unstable periodically to avoid drift.

---

## 15. Proposed (added this session): rendering ELIMINABILITY — the don't-care rung

**Motivation.** A worked example — Penal Code s 415, _Poh Yuan Nie v PP_ [2022] SGCA 74 — produces a ladder in which one rung is provably _otiose_: under a given reading/fact-context it can **never carry current**. That is the legal doctrine of **surplusage** and the CS notion of **dead code / a don't-care variable** — the same thing. The §6 leaf model (true / false / unknown) cannot express it, yet it is the single most legible thing a ladder can show a lawyer.

### 15.1 A fourth leaf state: ELIMINABLE (don't-care)

Orthogonal to T/F/U:

| state                  | contact                         | meaning                                                                               |
| ---------------------- | ------------------------------- | ------------------------------------------------------------------------------------- |
| known-true             | closed bump                     | current flows                                                                         |
| known-false            | dead ink, no break glyph        | current stopped _here, now_                                                           |
| unknown                | grey passthrough                | value not yet supplied — **may still matter**                                         |
| **eliminable** _(new)_ | ghosted/dashed box, fan and tag | value **cannot matter**: flipping it never changes the output over the region in view |

`eliminable ≠ known-false`: a false leaf could flip and change the result; an eliminable leaf is a don't-care — the function's **Boolean difference** w.r.t. it is identically zero. Render: dashed ghost box and fan, reduced opacity, and the tag "otiose — always open" over the box of a leaf or folded group; no open-contact break (rulings below).

**Ruling (Meng, 2026-11-27, typed in chat), leaf limb:** open-contact break dropped for FALSE leaves (this includes a folded group pinned FALSE, which is drawn as one box and so takes the leaf path); notes verbatim: "i wonder if we can do without the open-contact break; the colour should be sufficient to indicate that the current stops." (typed with a leading "oh. ", dropped here) and, next, "if we need to update the official ladder diagrams codebase to omit the open contacts, please assign that"; condition kept at the time, and ended by the eliminable limb below: an ELIMINABLE rung on an OR fan still drew its ghost break (a leaf, a folded group, a NOT or an IMPLIES), because the ruling was about FALSE.

**Parent-node limb, decided by Claude 2026-11-27, pending Meng's review (not a ruling):** Meng asked, as a question, "Do you reckon we could get rid of open contacts over parent nodes as well?", and the question was taken as a direction the same day, so a dead parent rung (a NOT whose negand is true, or an IMPLIES) draws no break on the OR fan either; revertible alone: restore the dead branch of the fan-site condition in `layout.ts` (`m.state === "dead" && !m.ownBreak`, with `Measured.ownBreak` set by `leafBox`), which leaves the leaf limb as ruled: a dead leaf and a folded group pinned FALSE stay without a break; that revert is no longer a one-branch restore, because the eliminable limb below removed the fan-site emitter whole, so it now means re-adding the emitter for dead rungs.

**Ruling (Meng, 2026-11-27, typed in chat), eliminable limb:** open-contact break dropped for the ELIMINABLE ghost as well, so no scene draws one and the `open-contact` glyph role is gone from `ScenePrim`; note verbatim: "yeah, get rid of the open switch on the eliminable too."

**Ruling (Meng, 2026-11-27, typed in chat), tag spacing:** the OR is spaced out vertically so the ghost's tag does not collide with the medial "or"; note verbatim: "speaking of the eliminable, though, we need to vertically space out the OR so it doesn't collide with the 'otios -- always open'." (his "otios" is the tag text "otiose — always open").

**How the spacing is done, decided by Claude 2026-11-27, pending Meng's review (not a ruling):**
A leaf or folded group in the `eliminable` state reports `Measured.tagBand`, which is `Geometry.TAG_BAND`: how far the ink of its tag reaches above its box.
In pixels that is `TAG_RISE` (its own constant) plus the ascent of the tag's text, and the ascent comes from the one `OTIOSE_TAG_SIZE` that also sets the tag's drawn size; in the ASCII geometry the band is set by rule to two rows.
The OR stack makes room for it.
Under a medial inert the gap above the rung grows by the band and the inert keeps its place, so the tag has the new room to itself.
Under a heading the heading's band grows by the band, mirrored below so the rail stays straight.
An OR with no heading, a series and an IMPLIES rule pass up the band of what sits at their own top edge (a series by what its tallest sibling leaves uncovered, in TB only its first child's; a rule by what its height, at least that of the lamp pair, does not already cover), so a ghost that is the first rung of a nested OR, sits in a series rung, or is in the scope or requirement of a rule, clears the parent's "or" too.
A NOT rung draws no tag and reserves nothing, and a ghost under no connective already has room in the ordinary gap.
The ASCII band is two rows, because an odd count would put a stack's centre between rows.
A scene with no eliminable rung is unchanged: 608 fixtures (600 seeded random trees, in both orientations) give the same `scene.size` and primitives, byte for byte, as at `a61da005e` (the merge of #895).
Not revertible one at a time, because each commit builds on the one before: "ladder: pass the tag band through an IMPLIES rung; draw nothing for an unknown glyph role" conflicts with the commits after it in `layout.ts` and `ghost-tag.test.ts`, and "ladder: pin what the mutations left unpinned; one shared guard against a reinstated break" conflicts with them in `ghost-tag.test.ts`; reverted newest first, starting from the head of the branch, the whole series applies without conflicts (tested on that head, 2026-11-28).
The rule commit also carries the exhaustive glyph renderer in `svg.ts`, the removal of `DESCENT_RATIO` and a comment in `types.ts`, none of which is about the band.

**Tag fit, decided by Claude 2026-11-28, pending Meng's review (not a ruling):**
An eliminable box is at least as wide as its tag, so the tag lies over the box.
Before that, a ghost label under about 12 characters made a box narrower than its 123 px tag (under `estimateMetrics`: 7.84 px a character plus 28), and a fan curve could cross the overhang; the tag band made some of those cases worse, not only left them as they were.
Measured as the gap between the tag's ink and a fan curve, negative meaning overlap: in a sweep of 432 scenes (4 shapes of OR, 9 ghost labels of 1 to 16 characters, 6 neighbour labels, LR and TB; the shapes are in `ghost-tag.test.ts`) the ghost's own curves, each sampled at 201 points, crossed the tag in 112 scenes at `a61da005e` (−5.50 to −0.92) and in 118 at the first tag-band commit (−5.50 to −0.48): 6 of the 118 are new (three scenes, each in LR and TB; +0.46 to +1.89 becoming −1.70 to −0.48), 16 scenes that already overlapped got deeper by more than 0.05 px, and the clearance of the ghost's own curves rose in none of the 432 scenes (at any threshold) and fell by more than 0.05 px in 156; they cross it in none now.
In a fuzz of 1,300 ghost tags in 900 seeded random trees the tag crossed some curve 168 times at `a61da005e`, 170 at the first tag-band commit (9 new: +0.03 to +12.92 becoming −5.37 to −0.95) and 14 now (one new: +12.92 becoming −2.28), and another ghost's tag 12 times at the first tag-band commit and never now.
The cost is that a ghost with a short label is a wide, mostly empty box (four characters: 123 px where it was 59).
Revertible alone: the commit "ladder: widen an eliminable box to its tag", which reverts cleanly on the head (tested 2026-11-28).

Limits, all silent (the scene draws without error), measured under `estimateMetrics` as the gap between two inks in px, negative meaning overlap, in the same 1,300-tag fuzz:
in TB, a series connector passes through the tag of a ghost leaf that is not first in its column, because the wire enters the box from above where the tag is: 246 of 662 TB tags at `a61da005e` (and 3 LR tags), 243 at the first tag-band commit, 239 now; this change does not address it;
a ghost leaf directly under a NOT shares its band with the NOT label (−7.0 px; 71 of the 1,300 tags overlap some NOT label);
the `typically` tag, and the `assumed` tag drawn at the same offset, have the collision the otiose tag had (measured for `typically`: −10.08 px under a medial "or"), left alone so that a scene with no ghost stays identical;
a call panel builds its own measure and does not pass a band up, and a ghost inside a panel has its tag printed over the panel's name ("▾ is creditworthy a"): −11.00 px, the tag's whole height, because the tag's baseline and the name's are the same line (85.0 in the scenes where the panel is first, 152.2 under an "or"); eight scenes (a 23-character ghost alone in the panel, beside another rung, in a series, and under an "or"; LR and TB), identical at `a61da005e`, the first tag-band commit and now;
the geometry of a scene now depends on its states, so the applicants' panel of the s 415 figure is not coordinate-identical to the court's (the deception OR is one band taller and its rungs sit 8.8 px farther from the axis), and §15.3's "one geometry tree under two contexts" holds for the tree and not for the coordinates: the stacking in the `s415-diff.svg` figure is unaffected, but its bytes change, and an overlay of one panel on the other would not line up.

**A decision for later, not made (Claude, 2026-11-28):**
An opt-in `ViewSpec` field, off by default, could reserve the band on every panel of a comparison, so that two readings of one tree share their coordinates; about ten lines and a test, and no existing scene changes.
The other way, reserving the band for every leaf and folded group whether or not it is a ghost, so geometry never depends on state, was measured and rejected, though the numbers depend on the tree generator: on one generator of 600 seeded random trees it makes 105 of 290 LR scenes taller (median +70.3 px among them, at most +298.9) and 98 of 310 TB scenes (median +52.7, at most +263.7), and an independent review's generator gave 293 of 600 LR scenes (median +70.3, at most +334.0) and 299 of 600 TB (median +87.9, at most +421.9), not re-run here; on either, about a third to a half of the scenes grow, by tens of pixels or more, and every existing figure and golden would move.

### 15.2 Source of the flag (both respect the pure-core boundary, §3.2)

- **Annotated** — `ladder-core` takes an `eliminable` map **keyed by node `id`** (positional, _not_ `atomId`: a repeated atom can be live in one rung and otiose in another, and interior `And`/`Or` rungs carry no `atomId`), computed upstream by a minimiser / don't-care prover (Quine–McCluskey / Espresso / a BDD don't-care pass / the Z3 region proof below — cf. the planned boolean-minimization spec, GH issue #638). Just more injected data, like `TextMetrics`. (Leaf **values** stay keyed by `atomId` — toggling a leaf sets it everywhere; only **eliminability** is positional.)
- **Intrinsic** — for small trees, compute it in-core from topology + a partial assignment (cofactor equality per leaf). O(leaves × cases); fine at Small/Tiny.

### 15.3 Minimisation / diff overlay (extends §13.7's "annotated print mode")

Render one geometry tree under two contexts (two interpretations, two fact-assignments, or before/after a minimisation pass) and mark which rungs changed state — especially which went **eliminable**. The headline artifact: two stacked panels of one circuit, the disputed rung live in one and ghosted in the other. (Since 2026-11-27 the two panels are no longer coordinate-identical, because a ghost's tag takes room; see the limits in §15.1.) The visual proof of a surplusage argument — and a strong poster (target D).

Worked SVG + generator (hand-rolled, pre-`ladder-core`): `~/src/legalese/sandbox/mengwong/layman/cheating-415-ladder.{svg,py}`.

### 15.4 A real fixture for P0 / P2

s 415's second limb is a clean, legally-meaningful AND/OR tree — `And[ Or[by-deceiving, dishonest-concealment], intentionally, causes-harm, Or[body, mind, reputation, property] ]` — exercising centering, parallel groups of 2 _and_ 4, and the new eliminable state. Better than a toy. Source of truth: `jl4/ok/inert/cheating-415-poh-yuan-nie.l4` — **now vendored in this branch** (cherry-picked from `poh-yuan-nie` `21b62316`, so the patch is identical and will merge to `unstable` without conflict). Canonical home stays the _Poh Yuan Nie_ work; if it diverges, reconcile on `unstable`. Its Z3 surplusage proof `cheating-415-surplusage.z3.py` (in `~/src/legalese/sandbox/mengwong/layman/`) is exactly the upstream minimiser that would emit the `eliminable` map.

---

## 16. Folding & progressive disclosure

Collapsing an interior `And`/`Or` (or any subtree) into a placeholder, and
expanding it back, is a first-class interaction — and the single best stress test
of the layout core, so P0 builds it in.

- **A fold is a core _input_, not a renderer trick.** A collapsed node lives in
  `ViewSpec.foldSet` (§4.3); the core treats it as a leaf-shaped placeholder and
  re-runs align-then-stack, so everything re-centers with no renderer special-casing.
  That folding "just works" is itself evidence the BBE architecture is right.
- **The placeholder keeps the verdict.** A folded subtree still carries its
  evaluation state — fold the _detail_, keep the _answer_: a collapsed satisfied OR
  renders live ("▸ ANY OF 4 ✓"); collapsed-unknown stays grey; collapsed-eliminable
  shows the ghost (§15). Scene IR marks it `role: 'placeholder'` with the rolled-up
  `state`.
- **Identity across fold/unfold** uses the keys we already have: positional `id`
  tracks structure (fold state + animation), `atomId` keys leaf values. FLIP
  animation is clean because the core yields exact pre/post rects — collapsing
  children scale/fade into the placeholder deterministically.
- **Eliminable ↔ fold are partners.** Surplusage = collapse-by-default: a dead
  subtree folds to a ghosted "otiose — collapsed" placeholder; expand to inspect.
- **Explainability payoff.** Fold to the top-level verdict, then expand only the
  branch that _did the work_ (the live path). "Why TRUE? → expand the satisfied
  OR." Auto-expand-the-deciding-path is a headline feature.
- **Heuristics & persistence.** Auto-fold beyond depth N for large statutes;
  "focus mode" folds siblings; the Tiny minimap (§7) stays fully expanded while the
  main view folds. Fold state persists per node-path across re-eval and sessions.

The s 415 fixture exercises it: fold the whole second limb to its verdict, then
expand just the deception gateway to watch the concealment rung go live (court's
reading) or ghost-and-fold (applicants').

### 16.1 Does the IR need a way to label a subtree?

A folded interior node needs a **name** to show. Three tiers, all worth supporting:

- **Tier 0 — synthesize from structure.** "▸ ALL of 4" / "▸ ANY of 2". Always
  available, no IR change, uninformative. The P0 fallback.
- **Tier 1 — synthesize from children (NLG-lite).** Join child labels: "deceiving
  OR concealment". Fine when shallow; degrades with depth. No IR change.
- **Tier 2 — an explicit subtree label on the IR.** The only way to get a _legible_
  fold like "there is a deception" or "harm to…". **The current wire IR cannot do
  this** — `And`/`Or` carry only `id` + `args`; interior nodes are anonymous, and
  the name is _lost_ at the Haskell boundary when a named DECIDE/`Where` body is
  inlined.

Recommendation: support all three, precedence Tier 2 → 1 → 0. For Tier 2, **do not
fatten `And`/`Or`** (keep them clean n-ary monoids); add an optional **`NamedExpr`
wrapper** `{ name, expr }` — which `@repo/viz-expr` _already stubs out_ (commented,
`viz-expr.ts` ~L198–211, alongside `AppNamed`). Populate it on the Haskell side
from the L4 name the subtree was inlined from, and/or via NLG (cf. the NLG
round-trip work). The core takes a label resolver; absent name → fall to Tier 1/0.
This also supplies the §5.6 PrePost heading text. **P0 already proves it:** the
core honours an optional `label?` on a group, so the `harm` fold renders
"▸ harm to…" not "▸ ANY of 4". Promoting that to the wire IR (`NamedExpr`) is the
durable step — tracked in §13.

**Relation to upstream #630 ("visualizer expansion could use some improvement").**
#630 is the _current-codebase symptom_ this section supersedes. Today expansion is
gated by an ad-hoc `canInline`: it fires only for a boolean `UBoolVar` that resolves
to a **same-file top-level `DECIDE`** (`jl4-core/src/L4/Viz/Ladder.hs:169-173,
380-392`); functions-with-arguments are unsupported (`App appAnno _fn args`,
`Ladder.hs:350`), imported / `WHERE`-bound refs don't expand, and the inlined name
is lost at the Haskell boundary. The 2026 model dissolves all four: fold/expand is a
first-class **core input** (`ViewSpec.foldSet`, §4.3), so _any_ subtree is
expandable without a special-case predicate; **Tier-2 `NamedExpr`** (§16.1) recovers
the lost inline name; and broadening to functions-with-args / imported / `WHERE`-bound
falls out for free. So #630's fix is **"adopt the §16 fold model"**, not another
patch to `canInline` — and #630 is an _enhancement_, not a bug.

The line citations in that paragraph are to the `jl4-core` mirror as it stood when it was written.
On the LSP ladder, which is what the IDE draws, a call with arguments to a same-module rule expands through `l4/inlineExprs` (`WHERE-INLINING-SPEC.md` §9.7), except a call whose arguments are all `BOOLEAN`, which is drawn as a `V.App` with no `canInline` and so offers no expand.
Since PR #561 (merged into `unstable` on 2026-10-06), the LSP sends every such call's expansion, the all-`BOOLEAN` call included, to a client that asks for it, and the standalone playground draws it as a call panel (§27); the IDE's displayers do not ask and draw no panels.
The `jl4-core` mirror does neither.

---

## 17. Unboxed elements (inert content) — PrePost generalized

**The unification.** Four things we treated separately are one primitive:

| surface form                                                   | was                             |
| -------------------------------------------------------------- | ------------------------------- |
| "all of:" / "any of the following" group heading               | PrePost `Pre` on a group        |
| "either … or …" connective between rungs                       | inert string between atoms      |
| inert-style verbatim prose ("as such an officer or employee,") | `InertE` node, context-identity |
| the decoration the box model wanted to "park"                  | §5.6 protrude band              |

All four are **inert text**: the identity of their context (TRUE under AND, FALSE
under OR), so they carry **no current**. A thing that carries no current must not
be a **box** (boxes are operative atoms that open/close the circuit) — it renders
**unboxed**. That is the whole idea.

**PrePost is subsumed into positional `InertE`.** Inert style already places
headings and connectives by _position in the args list_, so we don't carry a
separate PrePost field on the wire IR; "PrePost" survives only as vocabulary:

- **leading** inert run → the group's `Pre` (heading)
- **medial** inert (between operative siblings) → a connective
- **trailing** inert → `Post`

The current IR already has `InertE` (with `InertAnd`/`InertOr` context); we were
about to _box_ it, which was the bug. (`Leaf` no longer includes `InertE`; it is
its own node.)

**Placement (locked, except as noted).**

- **OR heading → above the stack.** Seated in a protrude band (§5.6); P0 mirrors
  the band top+bottom so the stack stays centered and the rail stays straight.
- **"Left of a stack" is not a special case** — express it as a conjunction:
  `inert … (stack)`. In LR a series puts the leading inert to the left for free.
  So no dedicated "left heading" placement is needed.
- **Conjunctive (series) inerts → an unbroken wire, prose above** — the wire stays
  _continuous_ (inert = identity = always conducts, so the line must not break for
  it). This makes inert placement uniform: **all inert text lives above what it
  annotates** — headings above stacks, connectives above wires — one reading rule.
- **Long connectives straddle the wire** (default `connectiveStyle: 'straddle-wire'`,
  _adaptive_): prose wider than ~a box (`STRADDLE_MIN_WIDTH`) word-wraps to two
  width-balanced lines, half above / half below, the wire threading between —
  ~halving the horizontal footprint (which long verbatim inert prose otherwise
  wastes) at the cost of vertical space (which a series has to spare). Short prose
  stays a single line above, so `'straddle-wire'` is a strict superset of
  `'above-wire'`. `'below-wire'` and `'on-wire'` remain toggles; `'on-wire'` is
  discouraged (its gap reads like a contact, which inert never is).
- **Disjunctive medial inert → centered in the inter-rung gap.** An inert _between_
  two OR rungs (e.g. "or") sits unboxed, centered in the gap between the boxes,
  connected to nothing (it carries no current). The gap widens only if the text
  needs the room (`max(GAP_PARALLEL, lineHeight + 8)`) — minimal margin.
- _(Open: N-line straddle for very long statutory clauses; trailing inert as a
  `Post` below a group.)_

**Scene IR / layout.** The `text` prim gains roles `heading` and `connective`
(unboxed, italic, inert ink — no rect, no ports). `measureOr` extracts the leading
inert run as the heading; `measureAnd` measures inert children inline (`inertInline`
gives them left/right ports so the wire connects through). Folding prefers the
explicit label, then the leading inert (the Pre), then synthesizes — so folding the
deception group yields "▸ there is a deception (Expl. 1)".

**The payoff — the diagram _becomes_ the statute.** Boxed = operative predicates;
unboxed = verbatim inert prose. Read together, the rung reads as the section:
_"there is a deception (Expl. 1)" [by deceiving / dishonest concealment] →
intentionally → induces an act or omission that → causes harm → to any person in →
[body / mind / reputation / property]_. The visual form of inert style; the
isomorphism (source ↔ logic ↔ picture) made legible at once. **Proven in P0** —
`demo/s415.ts`, `demo/out/s415-court.svg`.

---

## 18. Connector style — the Bézier fan

Connectors are **cubic Béziers with horizontal tangents**, fanning from a group's
single in-port out to every rung (and converging again at the out-port) — the
Layman / box-model look (Layman sets `sourcePosition: Right` / `targetPosition: Left`
on ReactFlow's default bezier edges; we emit the curves directly). The OR's vertical
bus + right-angle stubs are gone; the organic curves now play against the
**rectilinear** term boxes and the **straight** spine (rails, series links, leads
stay linear). One reading: boxes + spine are rigid structure, curves are flow.

- Scene IR gains `{ kind: 'curve'; from; c1; c2; to }`; `hCurve(from, to, state)`
  builds it (tangent `t = clamp(max(0.6·|dx|, 0.35·|dy|), 22, 60)`); svg emits a
  `<path>` (class `lad-wire`, so it still fades on FLIP).
- An eliminable rung's curves are dashed/ghosted and carry **no break glyph**: Meng
  dropped it for the ghost on 2026-11-27, as he had earlier that day for a dead rung — see
  the rulings in §15.1. **No rung takes a break here, and none anywhere**; a dead rung took
  one at the leaf that actually failed until then (§26.1).
- Curves carry the rung's `state` colour. This bullet used to read "green live / grey
  unknown / ghost dead", which was **wrong in two directions at once** and is corrected
  in §26: `dead` had no colour of its own at all (it fell through to the unknown grey),
  and it is not a ghost either — ghost belongs to `eliminable` (§15.1). Four states,
  four inks: green live / light-grey unknown / **dead** (mild red on screen; see §26.1) / ghost eliminable.

---

## 19. Valuation, override & the gesture split

**Valuation.** `ViewSpec.valuation: Map<NodeId, UBoolValue>` — a _positional_ (by node
id) T/F/U. For a **leaf** it's the atom's value; for a **group** it's an **override /
pin**: the node is treated opaquely with that value and **its children are not
consulted**. Absent ⇒ groups derive from operative children (`nodeValue`, three-valued),
leaves are unknown / constant. Box render state = `vs.states.get(id)` (manual override,
e.g. eliminable) ?? `valueToState(value)`.

**Override, without a witness.** Pinning a group lets you assert _"deception is made
out"_ without committing to which child decides it — the parent is more determined than
its children. (Stance: **override** — the assertion wins; conflicting child values are
subsumed. The consistency-checking alternative is the essay's _contradiction-detector_,
deferred to a later layer.)

**The gesture split.** Every drawable carries an optional `ClickAct` the renderer turns
into a `data-value` / `data-fold` attribute (host-wired):

- **box** (leaf or folded placeholder) → `value`: click cycles U → T → F → U. A folded
  placeholder cycles the _parent's_ override.
- **heading**, **fan connector**, **▸ caret** → `fold`: click folds / expands that group.
  (Clicking a connector folds the group it belongs to; the caret expands a placeholder.)

This makes "value the parent" need no new concept — it's just "click a box," because a
folded subtree _is_ a box. Proven live in `standalone/` and the `s415-interactive`
snapshot: `harm` folded and pinned true renders a green `▸ ANY of 4` while its children
stay unknown.

**Request-side assertion (proposed 2026-10-09, not built).** An override from a request is an _assertion_, and this section is the reference model for it: `presumption-assertion/CONTRACT.md` §2 copies the override semantics above (a group with a value does not consult its children) and `UNKNOWN-EVALUATION-SPEC.md` §5 records the ruling (Meng, 2026-10-09: every named node assertable, `@nonassertable` opts out, `asserted` listed beside `presumed`). What it does not copy is drawing: `dropOpenPanels` (§27.1) and `spreadValue` stay UI rules.

**Next (P1): current flow.** The energization pass (DESIGN discussion): propagate
current from the source — closed paths drawn **thick + dark**, open ones thin + light,
the FALSE break-glyph at the stop (dropped 2026-11-27, §15.1) — so cycling values visibly closes the circuit, and
satisfied-OR siblings ghost as don't-cares. Binary closed/open (UNKNOWN = open) per the
box-model spec.

---

## 20. Current flow — leader + streamer (the lightning model)

Cycling values closes the circuit, drawn by **darkening + thickening** the connectors
(box-model.pdf: _closed over true, stopped by false_). `ViewSpec.showCurrent` gates it
(off ⇒ static/print demos keep state-coloured connectors). Three levels per connector:

| level        | weight·ink        | meaning                                                                                                                                                                                                                         |
| ------------ | ----------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **closed**   | thick, near-black | reached by the **leader** — a closed run _from the source_                                                                                                                                                                      |
| **streamer** | medium, mid-grey  | **local closure** — a conducting element lights its own connectors even with no path to the source yet, except a wire from a leaf box or a NOT that passes nothing, into a TRUE leaf drawn as a box (the open connector, below) |
| **open**     | thin, light       | neither                                                                                                                                                                                                                         |

**Why the streamer (Meng).** A purely source-driven model only shows the leader
descending — it can't reveal that a TRUE leaf nested deep in `harm` is _locally_
closed. The metaphor is lightning: the bolt (leader) reaches down from the cloud while
**ground streamers rise to meet it** — they join in the middle. Showing local regions
of closure lets a reader piece a path across the circuit **without** imposing a
top-down / left-to-right direction of flow. As more atoms go true, streamers grow and
snap to `closed` when the leader arrives.

**Computation** (pure, DESIGN §3.2):

- `nodeValue` → three-valued value; `conducts(n) = value===TRUE` (inert conducts
  trivially; only a TRUE _atom/group_ — `trueConducts` — raises a streamer).
- `energize()` — forward (leader) reachability from the source: a series stops at the
  first non-conductor; an OR's output closes iff some branch conducts. Fills `inE/outE`.
- per connector: `flowFor(leader, local)` → leader ? `closed` : local ? `streamer` :
  `open`. Series link: leader = the upstream child's `outE`; local = either adjacent
  element conducts (but see the open connector, below). OR fan: in-curve leader = OR's
  `inE`, out-curve leader = branch `outE`; local = the branch conducts.

Verified: `s415-streamer` — leader stops at `causes harm`, `body` TRUE streamers its
fan connectors. _(Future: a backward pass from the sink would let streamer + leader
distinguish a genuinely **complete** source-to-sink path from a merely partial one.)_

**The open connector (Meng's request, 2026-11-30).**
Looking at the Box Border Weight page, Meng wrote of the rung that stops, TRUE then NOT(TRUE) then TRUE, verbatim: "there is a brief thin line and then it goes thick again, between the NOT circle and 'the fee was paid'. it might be safe to make that segment just thin all the way through so it doesn't look like current is flowing out of the NOT circle."
The wire out of the circle was two pieces in series: the circle's own stub, an open wire (1.1 px, `wireOpen`), and the connector into the next box, a streamer (2.3 px, the streamer's slate) because that box is TRUE on its own and a conducting element lights its own connectors.
What the code does, in the weight look: `layout` tags that connector `unfed` (a field of the Scene IR wire; its `flow` is still `streamer`), and `drawn` in `svg.ts` draws a tagged wire as an open one, 1.1 px in the open wire's ink (`wireOpen`, or `wireOpenPanel` in a diagram with panels), so the line from the circle to the box is one thin line with no change of width or ink.
The TRUE box keeps its thick top half exactly as it was, the streamer's slate, which it takes from any open wire into a TRUE box (§6, the open-wire exception).
The condition, exactly: the leader has not reached the connector, it is a streamer only because the box it runs into conducts, that box is a plain leaf drawn as a box and TRUE, and the connector comes out of a leaf box or a NOT that passes nothing: a leaf box that is FALSE or unanswered, or a NOT that does not conduct, with at most inert text between that element and the box, whose wire under the text is tagged too.
**Ruled 2026-11-30 (Meng, typed in chat, on the "Box Border Weight" page's rung that stops and its rung that does not complete), the open connector for both cases:** apply the rule to both the NOT-circle case and the plain FALSE-box case: a wire that carries no current is thin all the way to the box, drawn at the open width (1.1 px) in the open wire's own ink from the element that stopped the current to the box, so the box's own slate border is then the only mark of local conduction; condition: the lit case and the presumed case (live current capped to a streamer, §22) are different and stay as they are; his note, verbatim: "i take your recommendation".
Decided by Claude 2026-11-30, pending Meng's review: left unchanged, none of it part of his ruling, listed so a later reader can rule on it:
a connector out of a FALSE or unanswered AND or OR group, a call panel or a fold, into a TRUE leaf, which stays a streamer;
a connector into a TRUE NOT, OR group, AND group or fold, which lights its own wire;
a connector into a leaf that is TRUE only by the reader's assumption, which is drawn unanswered, with no thick half;
a connector out of an unreached TRUE element, which lights its own out-wire (the streamers joining in the middle, above);
an OR's fan curves, the stubs of a call panel, the rail and the seam;
the outline look, the ink theme, and the ASCII carrier, which reads `flow` and not the tag.
A bare group draws no frame, so a nested bare AND is a group source or a group box and is left unchanged, and the flat and nested forms of the same rule can therefore differ: TRUE, FALSE, TRUE, TRUE in one series draws 3.4 3.4 1.1 2.3 1.1, and TRUE, FALSE, AND[TRUE, TRUE] draws 3.4 3.4 2.3 2.3 1.1, at the same scene size (measured 2026-11-30; on `origin/unstable` both drew 2.3 2.3; the fixtures `call-expansions.json` and `may-purchase-alcohol.viz.json` have no AND directly inside an AND).
The alternative, not built: make the source and the next element look through a bare AND that is neither a call nor folded.
Measured 2026-11-30 on 6773 layouts (every layout the two packages' tests draw, plus 6000 generated series rungs): the leader had not reached 5157 streamer connectors, 1207 of them are tagged, and only two shapes are ever tagged, a leaf box that passes nothing into a leaf drawn TRUE and a NOT that passes nothing into a leaf drawn TRUE.
The rest: 1844 come out of an unreached TRUE element, which lights its own out-wire; 1649 come out of an element that passes nothing but run into a NOT that conducts, an AND or OR group or a fold; 358 come out of a group or a fold into a TRUE leaf; 99 run into a leaf that is TRUE only by the reader's assumption.
A call panel is the likeliest next complaint, a judgement and not a measurement: TRUE, a FALSE call panel, TRUE draws 3.4 3.4 3.4 1.1 1.1 2.3 1.1 (the same thin wire and then a streamer), and in a diagram with call panels every open wire, this one included, is drawn in the panel variant of the open ink, `wireOpenPanel`, not `wireOpen`.
Decided by Claude 2026-11-30, pending Meng's review, none of it part of his request or ruling: that the rule is a tag on the wire and applies in the weight look only; that a NOT round a group is a source as well as a NOT round a leaf; that inert text between the element and the box is looked through; that an unanswered leaf is a source, which his recommendation, naming a plain FALSE box, does not say and only the words "passes nothing" cover; that a leaf that is FALSE by a TYPICALLY default is a source and one that is TRUE by a default and drawn as a box is a box; and that a leaf that is true or false only by the reader's assumption is read as it is drawn, so an assumed-FALSE leaf passes nothing and is a source, while an assumed-TRUE leaf is drawn unanswered, is not a box that is tagged and, lighting its own out-wire, is not a source that is tagged.
Pins: `ts-shared/ladder-svg/test/open-connector.test.ts` and `ts-shared/ladder-core/test/unfed-connector.test.ts`.

---

## 21. NOT — scope frame + inverter bubble

`not(complex)` poses two problems a bare `¬` can't: **scope** (is it `not(A and B)`
or `(not A) and B`?) and **inversion in the flow** (a negated region conducts when
its insides are _open_). The grammar:

- **Inverter bubble** — a small open circle on the negated element's **output port**
  (digital-logic convention). The _universal_ NOT mark: identical for leaf and
  complex, so the leaf case stops being special.
- **Scope frame** — for a _complex_ negand, a light dashed rounded enclosure tagged
  **NOT**. It draws the bracket the algebra implies. (A leaf negand gets just a small
  `NOT` tag + the bubble — no frame.)
- **Flip at the bubble.** The negand renders its **own** internal flow (its leaves'
  values, its leader/streamers). The wire _past_ the bubble is energized iff the
  inside is **open**: `not.outE = inE && !conducts(negand)`. You see the current flip
  at the mark.

**Nesting** (`not(x(not(ys)))`) falls out for free — frames within frames, each
NOT's bubble on its own output port at its own level. Two bubbles in series read as
double-inversion (they "cancel"), which is correct and legible. `nodeValue` /
`energize` already recurse through `Not`, so the compounded inversions compute right.

Layout: `measure(Not)` wraps the negand with symmetric padding (port stays centred,
rail straight), emits the frame, a lead in, the negand-output→bubble segment (inside
flow), the bubble, and the bubble→output segment (inverted flow). Scene IR gains a
`frame` prim and an `inverter` glyph.

Verified: `not-nested` — `not(And[registered, not(Or[sat, submitted])])`, leader thick
to the inner bubble, thin between the bubbles, thick past the outer one.

Since 2026-10-05 the bubble is also filled with the NOT's output value, green when the NOT holds and red when it fails, on screen and in dark; in print it is near-black when the NOT holds and light grey when it fails (§27.2, Meng's ruling).
Since #901, that value fill is what is drawn only in print, in the outline look and whenever current display is off: on the light and dark looks with current shown, the circle's fill is the wire into it and its ring the wire out of it (§6, Meng's ruling).

_Alternatives (not chosen): **evaluate-aside** — pull the negand off the main rung as
a sub-circuit driving a normally-closed contact (relay-accurate, more layout); **De
Morgan push-down** — rewrite NOT to the leaves (changes displayed structure; better as
an optional "normalize negation" view)._

### 21a. Normally-closed contacts — the idiom we skipped _(proposed; not built)_

The Mermaid exercise (§24.2) forced a re-read of the two alternatives above, and they were
the right ones. The reasoning, which §21 never made explicit:

**Structural NOT is not needed for expressiveness.** Negation normal form pushes every `¬` down
to the atoms, and a negated atom needs no gate — only a **polarity**. Ground `¬x` as `¬v(x)` and
negation vanishes from the circuit's structure entirely, becoming a property of a _contact_
rather than a thing _between_ contacts. This is not a trick: it is the **normally-closed contact**
`─┤/├─` of IEC 61131-3, the notation this whole diagram descends from. We inherited a ladder
language that already had negation, and drew a scope frame instead.

So the two mechanisms do **different jobs**, and we should ship both:

| Negand                | Render                                                      | Why                                                                                          |
| --------------------- | ----------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| an **atom**           | **normally-closed contact** — the box, with a `/` across it | native, compact, and the reader sees the polarity _on_ the contact                           |
| a **complex subtree** | the §21 **scope frame + inverter bubble**                   | the reader must see the negation's **extent**; that is explanation, not expressive necessity |

And **"normalize negation" (De Morgan to NNF) becomes a real `ViewSpec` toggle**, not a
curiosity — it turns `¬(P) ∨ Q` into a flat disjunction of the ways to comply. That is close
kin to the sentence expander (`sentences.ts`: And = product, Or = union), and answers a
different question than the isomorphic view does: not _"what does the rule say?"_ but _"how may
I comply?"_. Keep the isomorphic view primary — NNF re-expresses the statute's own shape and so
breaks the read-back-against-the-text property that is the ladder's whole point (§0) — but offer
NNF as the second view.

---

## 22. Defaulted vs given — TYPICALLY presumptions

A leaf's value has a **provenance** the ladder should show: did it come from the user
(or real data), or is it riding a **rebuttable presumption** the user hasn't confirmed?
This was L4's **TYPICALLY** — `x IS A BOOLEAN TYPICALLY TRUE`, refused since 2026-12-26 (#1448), so that no L4 sends a presumed value now — and the box-model.pdf's
default model `type Default = Either (Maybe Bool) (Maybe Bool)`, where **`Left` = a
default (system-supplied, no user input)** and **`Right` = user-given**. The four cells
map straight onto render:

| `Default` value  | provenance · value | reads as                                               |
| ---------------- | ------------------ | ------------------------------------------------------ |
| `Left (Just b)`  | `default` · b      | **presumed** b — tentative box, riding TYPICALLY       |
| `Left Nothing`   | — · unknown        | never asked, no default — plain grey (today's UNKNOWN) |
| `Right (Just b)` | `given` · b        | user answered b — solid box                            |
| `Right Nothing`  | `given` · unknown  | user said _don't-know_ — a **confirmed** unknown       |

**Provenance is a third axis** — orthogonal to the T/F/U value (§6) _and_ to the render
`State` (live/eliminable, §15). A leaf can be TRUE-and-presumed, TRUE-and-given,
FALSE-and-presumed… `ViewSpec.provenance: Map<NodeId, Provenance>` (`'given' | 'default'`,
absent ⇒ `given`) carries it — **injected data, keyed by node `id`**, exactly like the
`eliminable`/`states` maps (§15.2) and respecting the same pure-core boundary.

**The visual grammar (three moves, all shipped):**

- **Tentative box.** A `default` leaf renders **fine-dashed** (`1.5 3`, distinct from
  eliminable's coarser `5 4`) with **normal ink** — a presumption, not a ghost — plus a
  small amber **`typically`** tag. Solid box = grounded/given.
- **Streamer-weight closure.** Current flowing _through_ a presumed-true contact is
  capped at **streamer** weight (§20), never full leader-black: `flowFor(…, tentative)`
  degrades a would-be `closed` to `streamer`. A rebuttable presumption closes the circuit
  only **provisionally**. This _reuses_ the lightning model — streamer already means
  "closed, but not (yet) confirmed": by locality (a ground streamer) **or** by provenance
  (a presumption). Both are tentative closure; one channel, two reasons.
- **Defaults-used-vs-not, at a glance.** The box-model.pdf asked to show "defaults being
  used or not." The dashed/amber marks _are_ that view: they highlight exactly the inputs
  still resting on a presumption. Fold to the verdict (§16) and the tentative marks that
  survive answer **"how much of this outcome rests on presumptions?"** When every input is
  `given`, no tentative mark remains — the verdict is fully grounded. Inside one group the
  contrast is legible too (fixture: `mind` presumed → its OR-fan curves go streamer while
  `body`/`reputation`/`property` stay closed-black).

**Wizard tie-in** ([[question-ordering-wizard]]). A presumed-TRUE atom has ≈0 information
gain, so the greedy planner sinks it to the bottom of the ask-order — "don't ask, allow
override" falls out with no special-casing. The ladder is the _picture_ of that: the
tentative leaves are precisely the questions the wizard didn't need to ask. TYPICALLY is
the priors mechanism and the provenance mark at once.

**IR-independence.** `@repo/viz-expr` now **does** carry TYPICALLY: `UBoolVar.typically`
(`optional(NullOr(Boolean))`), threaded end-to-end by the question-ordering v2 work
(PR #110) — one shared wire field, "build once", feeding both the v2 ordering weights
(`typicallyBridge`) and this provenance mark. The core still takes `provenance` as
injected data (no core change); `ts-shared/ladder-core/src/viz-adapter.ts` populates it
on the P2 decode path — a leaf whose `typically` is a concrete boolean (not `null`) is
marked `default`. Same staging as §15.

*Future: (a) **propagate** tentativeness along the leader so a segment *downstream* of a
presumed contact also reads provisional (today only the presumed leaf's own adjacent
connectors cap — local, like §20's streamer); (b) distinguish `Left Nothing` (never
asked) from `Right Nothing` (a confirmed don't-know) — both grey today, but the latter is
a settled fact the wizard should not re-ask.*

**Shipped:** `types.ts` (`Provenance`, `ViewSpec.provenance`, box `tentative?`, text tag
`typically`), `layout.ts` (`presumedConducts`, `flowFor(tentative)` cap, tentative
`leafBox`), `svg.ts` (fine-dash box, amber tag). Verified: `demo/out/s415-defaults.svg`.

---

## 23. Predicate leaves — the membrane between circuit and data

A ladder is a **Boolean** circuit; its atoms conduct or don't. But a boolean atom is
usually a **predicate applied to a typed value** — `age ≥ 18` is `(≥ 18)` applied to
`age : Number = 21`. The **predicate is the membrane** between two worlds: **outside** it,
the boolean circuit (everything opens/closes); **inside** it, typed data (everything is a
value). This generalizes the default model of §22 from `Bool` to any `a` —
`type Default a = Either (Maybe a) (Maybe a)` — because the value under the predicate can
itself be defaulted (`age TYPICALLY 18`) or given.

**Rendering — a leaf with an interior.** A predicate leaf draws as an outer **predicate
band** carrying the leaf's T/F/U (the part that conducts) wrapping an inner **value chip**
— a small typed datum, e.g. `age = 21` set in a quoted/monospace pill. The contact state
(closed/open) _is_ the predicate's verdict on the value; the chip is just data. Sketch:

```
┌── age ≥ 18? ───────┐        the band booleanizes …
│    ┌─────────┐     │        … the chip it wraps
│    │ age = 21│     │        chip = typed value (Default a, §22)
│    └─────────┘     │        band = predicate (the membrane)
└────────────────────┘        band's border colour = T/F/U as usual
```

**The dual of folding.** Folding (§16) _collapses upward_: it hides a subtree of the
circuit behind one boolean placeholder — zoom out to the verdict. A predicate leaf
_expands downward_: it reveals the typed value **below the boolean floor** that feeds the
atom — zoom in to the datum. Same pivot (the leaf = the boolean floor), opposite
direction. "Why is `age ≥ 18` true? → open it → because `age = 21`."

**Not a new node — it's `App`, drawn open.** `@repo/viz-expr` already models these atoms
as **`App { fnName, args }`** — `App(">=", [Var "age", Lit 18])`. Today the core draws an
`App` leaf as one opaque box; a predicate leaf is just _looking inside_ that `App`:
`fnName` → the predicate band, the literal `arg` → the value chip. So §23 is largely a
**rendering** over structure the IR already has, plus value/type metadata (and, for a
defaulted chip, the §22 provenance) on the leaf.

**Why this explains the wizard's Boolean-only wrinkle.** [[question-ordering-wizard]]
notes the trap that `age TYPICALLY 18` is **not** `P(age ≥ 18)` — only a _boolean_
TYPICALLY is an atom prior. The membrane says why: that presumption lives on the value
chip **below** the membrane, while the wizard needs a prior on the boolean atom **above**
it. They're on opposite sides; to turn a value default into an atom prior you'd have to
push the distribution _through_ the predicate (`P(≥18 | age∼18)`). The picture makes the
category error visible.

**Scope.** v1 is a **static sketch** — the chip is display-only, rendered from injected
value/type metadata; live typed-value _editing_ (a real input widget) is a P3 web
affordance. Keep the boolean circuit the load-bearing layer; the membrane is a
progressive-disclosure detail on individual leaves. **Not built** (design captured here;
the `App`-open rendering + a `age = 21 / ≥ 18?` fixture are the next increment).

---

## 24. Embedding ladders in Markdown (GFM) — carriers, and why not Mermaid

**The ask.** `doc/concepts/language-design/logic-not-flowcharts.md` argues that a regulatory
condition is a Boolean predicate, that a flowchart is the wrong picture for it, and that the
ladder diagram is the right one — and then shows _no ladder_. It should. More generally: a
ladder should be able to travel in a README, a PR comment, an issue, a commit message.

### 24.1 The constraint that decides everything: where does the Markdown render?

`doc/` has a `SUMMARY.md` (the mdBook/GitBook convention) but **no `book.toml`** — it is not
built into a site today. It is read **on github.com**. So github.com's renderer is the binding
constraint, and it is a _sanitizing_ renderer. What it permits:

| Mechanism                            | On github.com | Notes                                                                                                                              |
| ------------------------------------ | ------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| Fenced code block                    | ✅ verbatim   | universal — also PR comments, commit messages, terminals, email                                                                    |
| `![](x.svg)` / `<img src>`           | ✅ renders    | already used (`doc/README.md` → `![L4 Logo](./l4.svg)`). Loaded as an image ⇒ **no script, no CSS interaction, no links.** Static. |
| Inline `<svg>…</svg>`                | ❌ stripped   | GitHub's HTML sanitizer. _(verify before building — but the `<img>` route is the right one regardless, for portability)_           |
| ` ```mermaid `                       | ✅ native     | the **only** diagram DSL GitHub renders — and it is **current** Mermaid, not a pin. See §24.2, which corrects this row.            |
| `<picture>` + `prefers-color-scheme` | ✅            | ⇒ ship a light/dark SVG pair (our `theme: 'screen' \| 'ink'` palettes already exist)                                               |
| `<details>` / `<summary>`            | ✅            | ⇒ a poor-man's §16 fold: folded image in the summary, expanded inside                                                              |
| `$$…$$` MathJax                      | ✅            | no TikZ. Dead end for diagrams.                                                                                                    |

### 24.2 Mermaid — the verdict stands, the reasoning was wrong

> **This section was rewritten after an adversarial check** (`tmp/mermaid-planb.md`, which
> replayed GitHub's exact rendering pipeline and rendered candidates rather than reasoning from
> memory). **Two of the three premises the first draft rested on were false.** The conclusion —
> don't do it — survives, but on a different and much stronger argument. Keeping the record of
> the error here, because the first draft's confidence was unearned.

**What was wrong.** ① GitHub does **not** pin an old Mermaid: it renders in a sandboxed
`viewscreen.githubusercontent.com` iframe whose bundle's diagram registry is **identical to
current `mermaid@11.16.0`** (38 detectors), with no diagram-type allowlist. ② GitHub does
**not** sanitize directives: its `secure` list is only
`["secure","securityLevel","startOnLoad","maxTextSize"]`, so `%%{init}%%` / frontmatter
`config:` — including **`themeCSS`** — take effect, and its DOMPurify allowlist passes
`<style>`, so Mermaid's injected CSS survives. ③ And the first draft only tested `flowchart`
and `block-beta`. It never looked at **`railroad-beta`**.

**Railroad-beta is a ladder renderer.** Concatenation = series on one wire; alternation =
stacked rungs fanning off a common node; no arrowheads; power terminals at both ends. And —
this is the part that stings — reading the emitted SVG transforms shows it centres a `choice` on
**the vertical centre of its own bounding box**, with the parent `sequence` aligning to that
axis. That is **§5.3/§5.4 align-then-stack, compositional at arbitrary depth**: the very
property Dagre could not give us, and that this entire kernel was rebuilt to obtain, Mermaid's
railroad renderer already has. A hand-written s415 comes out looking startlingly like
`s415-court.svg`. With `themeCSS` you can further reach state colour, the §15 ghost rung, §22
fine-dashes, unboxed inert prose, and even §20 current-flow stroke weights — perhaps 70%
fidelity, on github.com, today.

**The NOT objection was also wrong** (correction #2 — the second draft claimed railroad "has no
NOT", so `¬P ∨ Q` and hence the material conditional were "structurally undrawable"). Meng:
_"railroad diagrams basically are ladder diagrams modulo a de Morgan treatment of negation."_ He
is right, and there are in fact **two** ways through, both rendered and verified:

1. **Negation normal form.** De Morgan pushes negation down to the atoms:
   `¬(upper ∧ (wall ∨ roof)) ≡ ¬upper ∨ (¬wall ∧ ¬roof)`. Negated atoms are just leaves, which
   railroad draws fine. A.3 comes out as a clean three-rung `choice`. **This is not even a hack:
   a negated atom in IEC 61131-3 ladder logic _is_ a primitive — the NORMALLY-CLOSED CONTACT
   `─┤/├─`.** NNF is the native ladder idiom, and we are the ones not using it (see §21a below).
2. **Factor and fold.** Railroad is a _grammar_ notation: several named rules. Write
   `complies = choice(nonterminal("NOT: A3 covers"), nonterminal("A3 requirement met"))` plus the
   two rules it names, and you get the material conditional at top level, with the antecedent
   folded — which is _exactly_ the L4 factoring, rule for rule. The cost is that the `NOT` is
   then only a **word**: nothing in the picture inverts, so the reader must read the negation
   rather than see it.
3. **Push it into grounding** (Meng again, and this is the general form of ①). A renderer needs no
   negation _primitive_ at all if the leaf carries a **polarity**: ground `¬x` as `¬v(x)` at
   valuation time. Negation then never appears in the circuit's _structure_ — it is a property of
   a contact, not a gate between contacts. Which is, once more, precisely the normally-closed
   contact. Any series/parallel notation whatever is then sufficient.

The right way to say it: **structural NOT is not needed for EXPRESSIVENESS at all** — NNF plus
leaf polarity covers every Boolean function. §21's scope frame earns its keep only for
**EXPLANATION**: showing a reader the _extent_ of a negation over an un-normalised subtree, which
is a presentation service, not an expressive necessity. Worth knowing which of the two we are
selling.

So: **Mermaid CAN draw our ladder.** Capability is no longer the argument, and after being wrong
twice about capability we should stop making capability arguments.

**What actually decides it is PROVENANCE — and it is the document's own thesis.**

> "a diagram is a good _view_ of legal logic and a bad _substrate_ for it… the language is the
> source, the picture is derived."

A hand-written Mermaid ladder in the Markdown is a **second, unverified source of truth.** It is
not derived from the L4; nothing checks it against the L4; it will drift. That is precisely the
inversion `logic-not-flowcharts.md` exists to condemn — and we would be committing it _inside the
document that condemns it_. Note that this objection does not depend on any capability claim, and
so cannot be falsified the way the last two were.

The moment you _generate_ it to prevent drift, you have conceded a build step — whereupon
**§24.3's option I-a strictly dominates**: same build step, zero fidelity loss, plus folding,
current flow, print and dark mode. So Mermaid's single prize (source-in-the-Markdown, no build
step) is collectible only in the form that makes the picture unverifiable.

**Verdict: still don't — but now for a reason about where truth lives, not about what Mermaid can
draw.** The residual capability gaps (no text wrapping for statutory prose, no folding, no
interactivity, no print) are supporting, not decisive.

### 24.2a Correction #3 — and the verdict finally flips. **`I-d`, SHIPPED**

The provenance argument above is sound, and it **only ever killed the _hand-written_ Mermaid
ladder.** Meng: _"surely we can justify building a Mermaid railroad outputter from our ladder
diagrams … or from the AST that generates the ladder diagrams."_ Quite. **Generated, the picture
is derived — which is the thesis, not a violation of it.** The whole objection evaporates.

And the fallback ("once you concede a build step, committed SVG dominates") was too quick. A
generated Mermaid fence beats a committed SVG on things the earlier drafts never weighed:

- it stays **text in the Markdown**, so `git diff` shows a _semantic_ change (`"in a wall"` →
  `"in a window"`), not two hundred lines of path coordinates;
- **no binary** in the repo (cf. the open H1 question);
- **no build tooling at render time** — github.com does the rendering.

SVG still wins on fidelity. But a _documentation figure_ does not need current flow, folding or
interactivity. It needs structure — and railroad has exactly ours.

**Cost: ~180 lines** (`src/mermaid.ts`), because `railroad-beta`'s grammar **is** our IR:

| IRExpr  | railroad        |                                         |
| ------- | --------------- | --------------------------------------- |
| `And`   | `sequence(...)` | series on one wire                      |
| `Or`    | `choice(...)`   | stacked rungs fanning off a common node |
| `Leaf`  | `nonterminal()` | a boxed, operative atom                 |
| `Inert` | `terminal()`    | unboxed grammatical prose (§17)         |
| `Not`   | see §21a        | fold to `NOT <name>`, or De Morgan      |

So it is a **pretty-printer over the same tree that feeds `layout()`**, not a second renderer.

**One real bug, caught only by rendering it.** Inert prose must _not_ survive into a `choice`.
In the ladder an inert child of an OR is a **heading** and carries no current (§17) — but every
child of a railroad `choice` is a live **branch**, so emitting the prose as a rung silently adds
a free pass-through path and makes the disjunction **trivially satisfiable**. Fix: hoist the
leading run in front of the fan (`sequence(terminal("either"), choice(...))`, where it reads as
the drafter's preamble) and drop the medial `"or"` glue, whose job the fan already performs.
Pinned in `test/mermaid.test.ts`. _Look at the render; do not trust the tree._

**Result.** `logic-not-flowcharts.md` now draws its ladder with the **same engine that draws its
flowcharts**, so the only thing differing between the two pictures is the notation — which is
much the strongest form of the argument. The fence is byte-identical to the generator's output,
so it is CI-checkable (regenerate; fail if dirty). The ASCII ladder (I-b) stays, in a
`<details>`, as the second carrier — demonstrating the page's own thesis in the page: **two
pictures, one source, neither of them the truth.**

**Two things to salvage.** (a) Mermaid `flowchart` should go **into** `logic-not-flowcharts.md`
as the exhibit for the _wrong_ picture — GitHub renders it natively, and the rendered GPDO
flowchart shows `permitted` duplicated **three times** and `BAD!!!` twice, which is exactly the
sub-condition duplication the document currently only _asserts_. Let Mermaid do the one thing
Mermaid is genuinely good at: drawing the wrong picture, convincingly. (b) `railroad-beta` is a
free external **oracle** for sanity-checking `ladder-core`'s layout on the AND/OR-only subset.

### 24.3 What to build instead: one Scene IR, many carriers

The architecture already anticipated this. `IRExpr → BBE → Scene IR` with an **injected
`TextMetrics`** and a **swappable renderer** was built for print parity (§4.4); the Scene IR is
the fork point, and each carrier is just another emit.

**I-a. Static SVG — committed, generated, CI-checked.** _(works on github.com today; zero new
rendering tech)_
A `ladder-md` build step scans `doc/**/*.md` for an L4 fence carrying a directive (` ```l4
ladder=window-rule `, or an adjacent `<!-- ladder: … -->`), pipes the L4 through **the bridge we
already have** (`standalone/serve.mjs`: L4 → `jl4-lsp` → `RenderAsLadderInfo.funDecl`), runs
`ladder-core` + `sceneToSvg` **twice** (screen + ink), writes `doc/…/figures/*.svg`, and
injects/refreshes a `<picture>` block after the fence. CI regenerates and fails if the tree is
dirty, so the picture **cannot drift** from the L4.

> The L4 stays the source _in the Markdown_; the SVG is derived and committed. That is the
> document's own thesis — "a diagram is a good _view_ of legal logic and a bad _substrate_ for
> it" — enacted in the build system. And the artifact then works everywhere: github.com, npm,
> VS Code preview, a future site, print.

**I-b. The ASCII ladder — the sleeper. SHIPPED** (`src/ascii.ts`). A fenced code block renders
**verbatim wherever Markdown exists**: github.com, PR comments, commit messages, terminals,
email, `git diff`. A ladder is now **diffable in git** and pasteable anywhere, and
`logic-not-flowcharts.md` finally shows the ladder it argues for — beside the L4 source, one
screen, no image load.

Two translations did the work. **Edges, not glyphs**: cells accumulate a direction mask plus a
weight and resolve to a character at the end, so junctions (`├ ┤ ┬ ┴ ┼`) fall out for free — a
wire meeting a box border yields `┤` unasked. **The Bézier fan becomes a bus**: sampling §18's
curves into characters would be mush, but every curve of one OR shares the group's port, so the
fan is recoverable and we draw the vertical ladder-logic bus the curve always depicted.

The visual language survives: the lightning model (§20) maps to heavy `━┃╋` (closed) / light
`─│┼` (streamer) / dashed `┈┊` (open); §22 presumptions keep their fine dash _and_ their
streamer cap; §15 eliminable rungs keep their coarse dash; §21 NOT keeps its frame and bubble.
T/F/U is **colour** in the SVG and colour cannot survive a code fence, so it moves into the box
as a `✓ / ✗ / ?` marker.

**The enabling change — injectable `Geometry`.** TextMetrics was always injectable but the
kernel's pixel constants were _not_, so §3.2's substrate-independence only half held. A
character grid needs the paddings and gaps on whole cells too, or `round()` sends the same box
to 3 rows in one rung and 4 in the next. So `layout()` now takes a `Geometry` (default
`PIXEL_GEOMETRY` — bit-identical to the old constants; SVG output unchanged). `ASCII_GEOMETRY`
solves for exactness: `box h = lineHeight + 2·PAD_Y = 2 cells` and `stride = box h +
GAP_PARALLEL = 4 cells`, so every subtree height is an _even_ number of cells and BBE's
centering — `(boundingExtent − childExtent)/2` — also lands on a whole cell. Exact all the way
down; asserted in `test/ascii.test.ts`, because silent drift is the failure mode.

(Constraint: wide trees still need §7 Tiny scale or §16 folding to fit a column. The GPDO
window rule comes in at 93 columns.)

**I-c. A real fenced-block plugin.** A `markdown-it`/`remark` plugin that calls `ladder-core`
in-process and inlines the SVG — _interactive_ (fold, T/F/U cycling) on surfaces where **we**
control the renderer: a future docs site, and the **VS Code Markdown preview**, which accepts
markdown-it plugins contributed by an extension (`markdown.markdownItPlugins`) — and we already
ship a VS Code extension. Rode on the §13.1 `ladder-svg` split — **which is now done** (§12).

**Recommendation: I-a + I-b now; I-c with the IDE integration; Mermaid never.**

> **Status.** I-b is **shipped**. I-a (the generate-and-commit SVG build step) is the next
> increment, and it now has everything it needs — the playground bridge already does L4 →
> `jl4-lsp` → `funDecl`, and `sceneToSvg` already takes a theme. I-c waited on the §13.1
> `ladder-svg` split, **which has now landed** (§12), so it is unblocked and rides with E1/E3.
> "Mermaid never" **has now been stress-tested** (§24.2) and survives — but
> the first draft's reasons for it were wrong, and the rewrite records that.
>
> **Outstanding check:** the Mermaid findings come from replaying GitHub's pipeline byte-for-byte
> (its exact bundle, `initialize()` config, DOMPurify allowlist and viewscreen CSS), **not** from
> loading github.com. Before citing any of this in print, paste `tmp/mermaid-planb/honest.mmd`
> into an issue comment and hit Preview.

---

## 25. IMPLIES — the seam between scope and requirement _(proposed; partly built, see "What was built" and "Still open" below)_

**The question (Meng, 2026-07-14):** _"do we draw implication as a new thing, or as a rung that
fits into our current formalisms?"_

> **SCOPE — decided 2026-07-14.** Build **"must be"** only: _material_ implication in
> **constitutive** rules, where the consequent is another **predicate**. **"Must do"** —
> _regulative_ rules, where the consequent is an obligation with a deadline and reparations — is
> a **different visualization problem** (Petri nets, Harel statecharts, DFAs), and §25.5 explains
> why the ladder must stop at its door rather than pretend. The gating conditions of a regulative
> rule look exactly like the work below and are reusable as-is; **the consequent is not.**

### 25.1 The status quo is not neutral, and our own document condemns it

Today the viz IR has no implication node (`IRExpr = And | Or | Not | UBoolVar | App | TrueE |
FalseE | InertE`), so an L4 `P IMPLIES Q` either falls through to an opaque leaf or is rewritten
by `Transform.simplify` into **`NOT P OR Q`** — two parallel rungs, the first negated. That is
what the ladder in `logic-not-flowcharts.md` currently shows.

It is truth-functionally impeccable. It is also **shape-destroying**, and that is exactly the
charge the document levels at flowcharts: _"it says more than the law, and less than the law."_
A statute has a **scope** (does this bite me?) and a **requirement** (then what must I do?), and
those are the first two questions any lawyer asks in that order. `¬P ∨ Q` answers neither. It
offers two escape routes; it inverts the antecedent; and it destroys the asymmetry that _is_ the
legal object. **We are committing a milder version of the flowchart's crime inside the tool we
are selling as the cure.** Truth-preserving, meaning-obscuring. Reject.

So: **`Implies` must be a real IR node.** But — and this is the good news — it need not be a new
_layout_ primitive.

### 25.2 It is not a new thing. It is the thing ladder logic was always drawing.

A real IEC 61131-3 rung is **`[contacts] ────( coil )`**: _if_ the contact network conducts,
_then_ energize the coil. **A rung IS an implication** — antecedent on the left, consequent on
the right. It is a Horn clause with a power rail.

Our diagrams have quietly omitted the right-hand half all along: we draw contact networks strung
between two power terminals, which is only ever the **antecedent**. So implication is not a new
shape; it is the shape we have been declining to finish.

_(Careful with the coil, though. In a **constitutive** rule — our scope — the right-hand side is
another **predicate**, so it is a second contact panel, not an output. The coil-as-**action**
reading belongs to **regulative** rules, and §25.5 explains why we are not drawing those.)_

Note also that Meng drew this correctly in 2021, in the deck that started this: two panels,
_"Every window which… **⇒** must be…"_, each panel a nested Venn/ladder. That design was right.

### 25.3 The drawing: a two-panel seam. **Vacuity is a STATE, not a PATH.**

> **Correction (Meng, 2026-07-14).** The first draft drew the vacuous case as a **bypass rung**
> around the requirement. That is wrong, and not merely ugly. _"The bypass is true but vacuously
> obvious … the compliance state is 'your house has no windows' and any human would write **N/A**
> on the form. If we include the bypass in the circuit we would be accused of pedantry."_
>
> He is right, and the error is a **category** one. A bypass rung makes "the rule never reached
> you" a **co-equal way of complying**, drawn in parallel with actually complying. It is nothing
> of the kind. It is a way of **not being asked**. No form offers _"my house has no windows"_ as a
> compliance option; it greys the section and stamps it **N/A**.
>
> **So the bypass must never be ink.** It exists in the semantics, not in the drawing.

```
     ●──[ SCOPE ]════MUST════▶──[ REQUIREMENT ]──●
        on an upper floor            obscure-glazed
        AND (in a wall               AND (non-opening
        OR in a roof slope)          OR openable parts ≥ 1.7m)
```

**One path.** Two panels — **scope** and **requirement** — joined by a distinguished `⇒` / `MUST`
seam. In BBE this is nearly free: a **series whose connector is a seam glyph rather than a plain
wire**, so align-then-stack is unchanged.

**Flow (§20) is where it earns its keep.** The implication has _three_ outcomes, and the picture
distinguishes them **without drawing a third path**:

| Scope    | Requirement | Reading                      | Render                                                                                                       |
| -------- | ----------- | ---------------------------- | ------------------------------------------------------------------------------------------------------------ |
| **open** | —           | **N/A — the rule never bit** | the seam stamps **`N/A`**; the requirement panel **greys out** and is not evaluated. **No bypass is drawn.** |
| conducts | conducts    | **in scope, and compliant**  | current runs through both panels; seam closed                                                                |
| conducts | open        | **in scope, and IN BREACH**  | current reaches the seam and **stops**; the break is drawn AT the seam                                       |

> **Superseded in part by §25.4.** The two-sink form below does this better still: it needs no
> `N/A` stamp and no greying rule, because **N/A is simply "neither lamp lit"**. Keep §25.3's
> principle — _vacuity is a state, not a path_ — and take §25.4's mechanism.

**Same truth value, different ink.** `#EVAL` returns `TRUE` for a ground-floor window, and that is
correct — the conditional is vacuously true and L4 should not pretend otherwise. But a compliance
report that prints _"✓ complies with A.3"_ for a house with no windows is **telling the truth
misleadingly.** The renderer therefore distinguishes _true because satisfied_ from _true because
unreached_, exactly as §22 distinguishes _given_ from _presumed_ — a **provenance of the verdict**,
orthogonal to its value. The logic is untouched; only the ink changes.

That third row is the whole point: **breach is visible as a break at a named place.** And the
first row is the case Meng's IMPLIES commit says flowcharts lose — _"it is precisely at such
exits that real-world rules-as-code projects lose track of whether 'not covered' was supposed to
mean pass, fail, or undefined."_ Here it is not an unlabelled exit; it is a labelled bypass that
says **why** you are compliant: the rule never reached you.

### 25.4 Two sinks: the green lamp and the red lamp — **and N/A falls out for free**

> **Meng, 2026-07-14:** _"Maybe we can allow a form that treats the coil as a switch in its own
> right: we have one antecedent source on the left of the ladder but two sinks: if the compliance
> consequent is connected then we happy path to the green light. Otherwise we switch to the red
> light."_

This is the right shape, and it **supersedes** the `ViewSpec` polarity toggle the first draft
proposed. It is also, pleasingly, not an invention: it is a **changeover contact** — SPDT, one
pole and two throws — which is native relay-ladder vocabulary. The requirement does not merely
_conduct or not_; it **routes**.

```
                                             ╭──▶ ( ✓ GREEN — complies )
     ●──[ SCOPE ]══MUST══▶──[ REQUIREMENT ]──┤
                                             ╰──▶ ( ✗ RED — in breach )
```

One source on the left. **Two sinks** on the right. The requirement's verdict throws the blade.

**And now count the lamps.** Every outcome the rule has is legible from which lamp is lit, with
no extra ink and — crucially — **no bypass**:

| Scope     | Requirement   | Green   | Red     | Reading                                                           |
| --------- | ------------- | ------- | ------- | ----------------------------------------------------------------- |
| ✗ open    | _not reached_ | dark    | dark    | **N/A** — the rule never bit. The scope is drawn in the dead ink. |
| ? unknown | ?             | dark    | dark    | **undetermined** — nothing is asserted yet                        |
| ✓ closed  | ✓ closed      | **LIT** | dark    | **complies**                                                      |
| ✓ closed  | ✗ open        | dark    | **LIT** | **IN BREACH**                                                     |

This is the whole reason the two-sink form is better than anything above it. §25.3 had to
_special-case_ vacuity — grey the panel, stamp `N/A`. Here **N/A is simply "no current left the
scope"**, and the reader sees exactly _where_ it stopped. Nothing has to be drawn to say it, and
nothing has to be suppressed either. The pedantry problem dissolves rather than being managed.

_(N/A and "undetermined" are both dark lamps, and they are distinguished the same way a lawyer
distinguishes them: by looking at **the ink of the scope**. A scope that is definitively `✗` is drawn
in the dead ink — tested, and it did not bite. A scope that is `?` is grey — not yet asked. Until
2026-11-27 the first also showed a clean open-contact break; the ruling in §15.1 dropped it.)_

**The polarity toggle is no longer needed.** The first draft made the citizen and the Bad Man
read _different diagrams_. They now read the **same** diagram and simply care about different
lamps: the citizen asks _"is green lit?"_, the litigator asks _"can red be lit?"_ — which is a
**reachability query**, and one the verifier can actually discharge. The red lamp is the
white-hat Bad Man's target, drawn.

**And it completes §25.2.** We noted there that our diagrams have only ever drawn the antecedent
half of a rung — contacts strung between two power terminals, with the coil quietly omitted.
Here the coils arrive, and the right-hand side of the ladder finally means something. What was a
second power terminal becomes **two lamps that report the verdict**.

**Cost check — does the requirement appear twice?** No, and this is the point of the changeover.
The naïve encoding is `[Q]──(green)` in parallel with `[¬Q]──(red)`, which duplicates `Q` — the
very sin we charge trees with. The changeover has **one** requirement panel with a **two-way
exit**: current leaves upward if it conducts, downward if it does not. One `Q`, two throws.
(§21a's normally-closed contact is the same idea at atom scale; this is it at panel scale.)

**Where LEST attaches.** For regulative rules (§25.5, not in this build) the red lamp is not a
lamp at all — it is the **doorway**. Breach is where `LEST` hangs: the reparation, the statechart,
the obligation's afterlife. So the two-sink form gives the §25.5 port a natural anchor, and the
constitutive and regulative pictures agree on their skeleton even though only one of them is
ours to draw.

### 25.5 "Must be" vs "must do" — the seam is where the ladder ENDS

Two quite different things hide under the same English word, and the scope decision above turns
on telling them apart:

|             | **"must _be_"** — constitutive                           | **"must _do_"** — regulative                                   |
| ----------- | -------------------------------------------------------- | -------------------------------------------------------------- |
| the MUST is | **characterizing**: it says what a compliant window _is_ | **directive**: it tells a party to _act_, by a deadline        |
| consequent  | another **predicate**                                    | an **obligation**: deadline, fulfilment, breach, reparation    |
| formalism   | Boolean function                                         | a **labelled transition system**                               |
| the picture | a **ladder** (this document)                             | **Harel statechart / Petri net / DFA** (§ the doc's own table) |
| example     | A.3: obscure-glazed and non-opening                      | `PARTY insurer MUST pay WITHIN 30 days HENCE … LEST …`         |

A.3's "must be obscure-glazed" is the **first** kind. There is no process in it, no deadline, no
reparation — a window either satisfies the predicate or it does not. Formalising it as
`covers IMPLIES requirement-met` is therefore not a dodge; it is the honest reading.

**And this is exactly why the coil metaphor must not be pushed.** For a regulative rule the
consequent is not an output you energize. Meng: _"the coil is more than a coil: it's a
whole-ass graph."_ Quite — it is the obligation's entire lifecycle. Drawing that as a coil, or as
anything else the ladder owns, would be **the flowchart's own category error**, committed by us:
flattening a transition system into a picture that cannot hold one. `logic-not-flowcharts.md`
spends two hundred lines saying that decision logic and process are different semantic
categories. The ladder must therefore **stop at the seam.**

So for regulative rules the seam is **not a coil — it is a PORT**: the ladder renders the
**guard** (the conditions under which the obligation arises), which looks exactly like everything
built so far and is **reusable unchanged**, and then hands off. The consequent renders as a
**folded handle** (§16) that opens into a _different view_.

That gives the two formalism boundaries a pleasing symmetry, and they are the same idea twice:

| Boundary             | Opens         | From → To                | Handle                                       |
| -------------------- | ------------- | ------------------------ | -------------------------------------------- |
| **§23 the membrane** | **downward**  | circuit → **typed data** | a predicate leaf opens into its value chip   |
| **§25 the seam**     | **rightward** | circuit → **process**    | a deontic consequent opens into a statechart |

In both, the honest move is the same: **draw the boundary, render a handle, and let the other
formalism take over.** Never pretend the ladder can hold what it cannot.

_(One nicety we keep for the constitutive case: the seam glyph should read `MUST` when the source
said MUST and `⇒` when it did not — §17's argument, applied to the connective. The drafter's
register survives into the picture.)_

### 25.6 The seam in Mermaid: **the bottleneck was right.**

Meng: _"if we just had a convention where we have a `=>` node that looks like a bottleneck
between condition and coil, could we shoehorn into Mermaid?"_ Four encodings were rendered
(`specs/research/mermaid-planb/implies-seam-candidates.mmd`). **Yes — and it is the bottleneck.**

| Encoding                                    | Verdict                                                                                                                                                                                        |
| ------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `choice(NOT P, Q)` — status quo             | **Correct, shapeless.** Antecedent inverted; scope/requirement destroyed. What we ship today; §25.1 rejects it.                                                                                |
| `choice(NOT P, sequence(P, MUST, Q))`       | **Correct, and pedantic.** Draws the vacuous escape as a co-equal rung — the very error §25.3 now forbids — and duplicates `P` to do it. **Rejected.**                                         |
| `sequence(P, MUST, optional(Q))`            | **THE TRAP.** Draws exactly the picture we want and means the opposite: `optional` is an **ungated** bypass, `Q ∨ ⊤`, so it says **the requirement is moot**. Beautiful, and backwards. Never. |
| **`sequence(P, MUST, Q)`** — the bottleneck | **✅ USE THIS.** One path, no bypass ink, and it reads as the statute's own sentence: _"A.3 covers this window — **MUST** — A.3 requirement met."_                                             |

**Is that not alby's OR→AND bug in a new costume?** It is the fair objection, and the answer is
no — for a reason worth being precise about. Under a **strict railroad grammar** a `sequence` is
concatenation, so a purist (or a machine) reads `P ∧ Q` and would call a ground-floor window
non-compliant. But alby's bug was **silent**: nothing in his notation signalled the OR he had
dropped. Here the seam is labelled **`MUST`**, and no English reader parses _"covered — MUST —
compliant"_ as a conjunction. **The word carries the semantics.** A declared connective is not an
accident, and a notation is allowed to have conventions — that is what a notation _is_.

And the vacuous case reads correctly **because the scope is the first thing on the path**: a
ground-floor reader is stopped at the very first box, `A.3 covers this window`, and knows exactly
why. That is **N/A**, legibly — which is the form-filling behaviour §25.3 is modelling. The
residual risk is a machine consuming the figure as a grammar, and the figure is a **view**, not
the source. The L4 is the source. That is the whole thesis.

**What Mermaid still cannot do is the FLOW.** It has no way to grey out the requirement panel and
stamp `N/A`, and no way to break the circuit **at the seam** on breach. Structure it can carry;
state it cannot. Which is exactly the work §25b exists to do in the native renderer.

### 25.7 Work — **constitutive ("must be") ONLY**

- [x] **25a.** Add `Implies` to `VizExpr.IRExpr` (Haskell) + `viz-expr.ts`, and a case in
      `Viz.Ladder.translateExpr` — it used to fall through to `leafFromExpr`. **Stop
      `Transform.simplify` from rewriting it to `NOT P OR Q`** when the ladder is the consumer.
      **DONE.** `translateExpr` now peels the top-level implication off _before_ `simplify` runs and
      simplifies each side on its own, so the seam survives while the panels still get NNF/CNF —
      which is what we actually want, since simplification is a readability win _inside_ a panel and
      a shape-destroyer _across_ the seam. Pinned end-to-end in `jl4/tests/VizImplies.hs`.
- [x] **25b/c/d.** `ladder-core`: the `Implies` IR node, `measureImplies`, three-valued flow, the
      **changeover** (one pole, two throws) into a **green** coil (complies) and a **red** one (in
      breach). **No bypass drawn**; N/A is "neither lamp lit". Emitters: ASCII `(✓)`/`(✗)`/`┿`, SVG
      coils, Mermaid `sequence(P, IMPLIES, Q)` — never `optional()`. **No `ViewSpec.polarity`
      toggle**: the citizen and the Bad Man read the same diagram and watch different lamps.
- [x] **25e.** The seam's glyph, from the source's register. **DONE, but the ambition was defeated
      and the reason is worth keeping.** L4 spells the constitutive conditional two ways (`IMPLIES`
      and `=>`), and we wanted the picture to keep whichever the drafter used. It cannot: the
      typechecker desugars every binop into a function application (`desugarBinOpToFunction` at the
      `Implies` case), and its `annoNoFunName` rebuilds the annotation as two bare holes — destroying
      the concrete-syntax node that held the operator token. The node is _resugared_ back into an
      `Implies` afterwards, so the visualiser does get a real implication; but its annotation carries
      no tokens at all, and the spelling is gone. Recovering it means preserving concrete syntax
      across binop desugaring — a change to every operator in the language, for a cosmetic difference
      between two spellings of ONE operator. Not worth it: rendering `=>` as `IMPLIES` is of a kind
      with rendering `>=` as `≥`, and says nothing the source did not. The wire field stays free-form
      so a future NLG annotation (or a hand-authored scene) can still carry the statute's own words.

- [x] **25f.** The seam in the **wizard**: a `Verdict` on the query plan, and a planner that stops
      short-circuiting the interview when the verdict is not yet settled. See §25f below — the
      short-circuit turned out to BE the bug, not just its symptom.

**Two findings from the build, both worth keeping:**

- **The ink must not outrun the current.** The first cut fed the requirement→changeover wire from
  `scopeOut`, which drew a heavy live wire coming _out of a requirement that did not conduct_ — a
  picture asserting current flowed through a failed contact. It is now fed by the requirement's own
  conduction, so on a breach the current visibly goes in and does not come out, and the red lamp is
  fed from the changeover itself. That is honest: the pole is the rule's supply and the requirement
  merely **actuates** the switch. This compression (one device instead of a `[Q]`/`[/Q]` pair of
  rungs) is exactly what buys us "every atom appears once".
- **The vacuity error recurs one level up, in the wizard. FIXED — see §25f.** And the diagnosis
  above was too kind: it is not only a presentation bug.

**Explicitly NOT in this build** (§25.5): regulative / "must do" rules. The ladder will render
their **guard** — free, since it is the same machinery — and then **stop**, handing the obligation
to a statechart view via a folded handle. Drawing a deontic lifecycle as a coil, or as anything
else the ladder owns, would be the very category error this project exists to name.

### 25f. The seam in the WIZARD — **the short-circuit was the bug**

The finding recorded at §25b–e was that the query planner must not _report_ a vacuous TRUE as
"complies". True, and an under-diagnosis. Fixing it properly turned up something sharper:

> **The classical short-circuit is valid only if you are computing a truth VALUE.** If you are
> computing a **verdict**, a met requirement does **not** settle it — you must still establish the
> scope, because _"the rule never reached you"_ and _"you comply"_ are different answers, and only
> the scope tells them apart.

So the planner did not merely mislabel the vacuous case. Given `requirement = TRUE` and the scope
still unknown, `¬P ∨ Q` restricts to TRUE, the support goes **empty**, and the interview **stops** —
with the one question that would have distinguished N/A from compliance still unasked. It could not
have reported the right answer, because it had thrown away the means of reaching it. A presentation
fix alone would have papered over a planner that stops too early.

**What was built.**

- **`BoolExpr` gains `BImplies`** (`BooleanDecisionQuery.hs`, mirrored in `decision-query.ts`). It
  still compiles into the diagram classically — for settling whether the rule _holds_, `¬P ∨ Q` is
  exactly the proposition — but the two sides are **also kept as roots of their own, in the same
  BDD**. Hash-consing makes that nearly free, and it is the only way to tell the two TRUEs apart.
  `vizExprToBoolExpr` therefore hands the seam over **intact** instead of flattening it on the way in.
- **`Verdict`** — `Undetermined | Holds | Fails | Complies | InBreach | NotApplicable` — on
  `QueryPlanResponse`, on `QueryOutcome`, and so on every impact preview too (a preview that says
  "answer NO and you're compliant" is the same lie, just earlier). `determined` **stays**, unchanged
  and still correct: it is the function's truth value, which the API owes its callers. What changes
  is that the honest field is now the obvious one to switch on, and the note in the response says so.
- **Support is computed against the VERDICT**, not the value: the support of the two _sides_, with
  the requirement's dropped once the scope is settled FALSE (a rule established not to reach you is
  not worth another question). It costs questions in exactly one case — requirement met, scope open —
  and that is the trade, made deliberately: **a shorter interview that ends in the wrong word is not
  a bargain.**
- **Information gain is measured about the verdict**: `H(scope) + P(scope)·H(requirement)`. This is
  not decoration. With the old measure, the moment the function settled, every atom scored **zero**
  and the ranking went blind precisely when the fix needs it to keep working. It also earns
  "ask the scope first" from the arithmetic rather than from a hand-tuned rule — a requirement you
  may never be measured against carries less information about the verdict than the scope that
  decides whether you are measured at all.

**The verdict table is `lampsFor`'s table, deliberately.** Same rows, and the two engines' tests
assert it in the same words. A wizard and a diagram that disagreed about a case would be lying to the
same user, in the same window.

| scope | requirement | `determined` |    `verdict`    |
| :---: | :---------: | :----------: | :-------------: |
|   ✗   |    _any_    |   **TRUE**   | `NotApplicable` |
|   ✓   |      ✓      |     TRUE     |   `Complies`    |
|   ✓   |      ✗      |    FALSE     |   `InBreach`    |
|   ✓   |      ?      |      —       | `Undetermined`  |
|   ?   |      ✓      |   **TRUE**   | `Undetermined`  |
|   ?   |   _else_    |      —       | `Undetermined`  |

The two bold rows are the whole finding. Both are `determined = TRUE`; neither may be shown to a user
as compliance; and the second is the one that used to end the interview.

**Still open — the old visualizer.** `l4-ladder-visualizer` runs `expandImplies` at its single entry
point (§25a), so its LIR has no seam and its partial-eval never sees one. It is therefore _truthful_
— it prints the boolean and claims nothing about compliance — but it cannot draw the two lamps, and
in the IDE that is still the picture a user gets. The fix is not to retrofit a verdict into it; it is
`ladder-core`, which is what this whole project is for.

### 25.8 The N/A note has its own room

When the scope is definitely false and current is shown, the rule draws a sentence to the right of the lamps: "N/A — the rule does not reach this case", or "N/A — on this reading of the unanswered facts" when the reading, not the facts, made the scope false.
`measureImplies` reserves room for it, and only when it will be drawn: the wider of the lamps' own room (`COIL_LABEL`, 74 px, sized for "complies" and "in breach") and the note's, which is a 7 px gap, the sentence at 11 px as the injected text measurer sizes it, and a second 7 px gap.
A rule that draws no note is exactly as wide as before, and so is one whose note is narrower than the lamp labels' room.
The note is decided once, in `naNote`, and `emit` draws the value `measureImplies` reserved for, so the room and the text cannot drift.
Before this the room was a fixed 74 px, so the sentence ran off the right edge of the picture, and, with the rule inside an OR or an AND, through the exit wire or under the next box.
Inside an OR, the check that sends the fan into its bus lanes when a sprung connector would cross a box, frame or panel (the fan of §18) counts the note as solid too, so a sibling rung's connector that would have been drawn through the sentence takes the lanes instead.

Decided by Claude 2026-12-01, pending Meng's review: the second 7 px gap, reserving the room by measuring, and counting the note as solid in the OR's check.
Wrapping the sentence under the lamp would make the picture narrower but change its height and the lamp spacing.
Wrapping it in place, between the lamps, needs no more height (the rule is at least 137 px tall and the lamps leave 62 px between them, room for two 11 px lines), but would still need about half the sentence's width, more than the 67 px the lamp labels leave.
Shortening it would change two wordings that `grounding.test.ts` pins.
None of the three was taken.

What it does and does not do, measured on 2026-12-01 against the unmodified code, by my own differential (two seeds of 17,900 layouts, 5,758 and 5,566 of them drawing a note) and by an independent review's (four seeds of 600 random shapes, 1,481 of them drawing a note):

- **A picture that draws no note does not change**: 12,142 and 12,334 scenes in mine and 919 of 919 in the review's, identical as Scene, six SVG looks and character grid.
- **A scene that draws a note is wider, and an OR's routing can change**: the boxes, text and lamps are the same, but the lane wires and fan curves of an OR differ from the unmodified code's in 85 and 92 of 5,758 and 5,566 scenes (1.5% and 1.7%) in mine, and in 56 of 1,102 (5.1%) in the review's first three seeds (70 of 1,481, 4.7%, with the fourth; 3 of the 56 differ in order only), because the rung that holds the rule is wider.
  The rate depends on how often a generator puts the rule inside an OR.
- **The wider rule moves what sits beside it, and a few connectors cross something new**: in the review's four seeds, scenes in which a connector passes through a box, lamp, tag or label that it did not pass through before: 66 (3 left to right, 63 top to bottom); scenes in which one stops doing so: 232.
  The OR check alone gains none and removes 9.
  This is a different thing from the next two points, which count contacts with the note.
- **No scene has a contact with the note that the unmodified code's scene lacked**: 0 of 5,758 and 0 of 5,566 in mine, and none in the review's, in either orientation.
- **Left to right, a few contacts with the note remain.**
  In the estimator layout 2 of the review's 1,481 note scenes: a connector overlaps the last 2 px and the last 4 px of the sentence, where another rung's connector converges on the note's row (the crossing check samples a connector at 64 points and insets 1 px, so a thin overlap can slip through).
  Laid out with Chrome's Georgia and checked against the italic ink, 3 of the 11 scenes that ever had a connector through the note still touch its last 0 to 5 px, two of them in the italic overhang that the upright measure leaves outside the note's rectangle.
  That is a known limit, and the rectangle is not widened here.
  Before the OR check counted the note, 15 of the 1,481 had a connector through it (10 of the first 1,102); 4 of the 11 laid out in Georgia crossed the middle of the sentence.
- **Top to bottom is not repaired**: the lamps hang off the requirement's out-port, which sits on its last box and not at the right edge of its block, so the picture keeps more room than the note needs (none when the requirement's boxes are equally wide, 11.8 px for the test rule, 0.47 of the requirement's width when its last box is much narrower than its widest), and the lamps and the note can sit on the requirement's own boxes, as before (§28.3).
  In the review's first three seeds 29 of 327 top-to-bottom note scenes (41 with the fourth) have the note touching other ink, all of which the unmodified code's scene also had: 27 on the character grid, where the note covers wire characters, and 2 in pixels (a connector in one, a box in the other).
  It is never short: no note ran past the edge of the picture in those 327.
- **A value click can refit the view.**
  Because the room is reserved only when the note is drawn, a click that makes the scope definitely false widens the picture (908 to 1,039 px for the test rule in Chrome with Georgia), and `LadderController` refits the view on a size change of more than 2%, which drops the reader's zoom and pan although its own comment says a value cycle must not yank the view (read, not run live).
  Reserving the room whenever current reaches the rule would avoid it, at the price of a wider picture for every rule that has a scope.
  The controller is not changed here.

Limits of the measuring.
`canvasMetrics` measures the text upright and the SVG draws it in italics: in Chrome with Georgia at 11 px the advance is 1.4 and 4.2 to 4.3 px wider than measured and the drawn box 1.8 and 4.6 to 4.7 px wider (first and second wording; two Chrome builds), so the second 7 px gap is thin but enough, with 2.3 to 2.4 px to spare at the tightest; that is about 2% of the sentence, so a longer wording or a larger size would use it up.
The lamp labels' own room is not measured: lit "complies" and lit "in breach" (bold, 12 px) leave about 11 and 9 px of their 67 in the same browser and font.

---

## 26. The epistemic knobs — grounding, defaults, and provisionality **(SHIPPED)**

Two things landed together here, and they are the same subject seen from opposite ends: what
the picture says about an atom **nobody answered**, and what it says about one it answered
**false**. §6 and §15.1 always specified both; only one of them was actually drawn.

### 26.1 FALSE was rendering as UNKNOWN — a silent spec violation

`svg.ts` routed render state `dead` to the _unknown_ ink and set `dead === inert` in every
built-in palette, so `p.dead` was never read and a **tested-and-false element emitted
byte-identical SVG to a never-asked one**. Step 4's seam-S8 palette extraction (`e720e3da`)
carried the defect forward faithfully — `DARK_PALETTE`, added there, set `dead` to `inert`'s
grey too, and `palette.test.ts` gained a test _asserting_ the byte-identity as "a
pre-existing fact", with a note to whoever wired the state up. This is that. That contradicted §6 ("known false → gap / open contact" vs
"unknown → plain pass-through box"; as then worded, see §15.1), §15.1's four-state table, and §18's curve-colour bullet —
and it broke something load-bearing: §25.4 distinguished **N/A** from **undetermined** purely
by _where the break was_ ("a scope that is definitively ✗ shows a clean open contact… a scope
that is `?` is grey"; as then worded, see §15.1). With one grey and no break, the two-lamp form had lost its only way to
say which of those a reader was looking at. The ASCII carrier had honoured the design all
along (`✓ / ✗ / ?`, §24.3); the SVG had not.

Now: four states, four inks — green `live` / light-grey `inert` / **`dead`** / ghost
`eliminable`. Determinacy is what the ink tracks: a settled fact is drawn firmly, an open
question faintly, a don't-care fainter still. **On screen `dead` is a mild red** (stroke
`#a8483e`, wash `#f9e6e3`), ruled by Meng 2026-10-05 after seeing it live; it had been dark
slate, with red withheld because red belongs to the breach lamp and a false atom is very often
the _good_ outcome — an exception that did not apply. The mild red keeps that distinction: it
is paler and browner than `coilRed`, so a false box does not read as a breach. Print
(`INK_PALETTE`) and dark (`DARK_PALETTE`) are unchanged.
Since 2026-11-28 (§6) the light and dark looks draw a FALSE box with no border, so that stroke ink shows only on a presumed (dotted) FALSE box and in the ink look and, since #901, on the thick bottom half of a NOT(FALSE) leaf; the wash carries the value.
A dead leaf also drew the §15.1 **open gap** at its own out-port, offset clear of
the box, with `Measured.ownBreak` stopping the OR fan double-reporting the same failure.
That gap was dropped on 2026-11-27 (§15.1): the ink above is now the whole cue, and `ownBreak` and `NOT_BREAK_ROOM` went with it.

### 26.2 `ViewSpec.grounding` — choosing the epistemics, visibly and reversibly

`NEGATION-AS-FAILURE-SPEC.md` calls the default value _"the knob that turns NAF into general
defeasible / default reasoning"_, where flipping it FALSE→TRUE _"is exactly the closed-world /
open-world switch"_. `grounding: 'none' | 'closed' | 'open'` is that knob, mirroring the
library's own `holds` / `presumed` eliminators. Two invariants keep it from degenerating into
a global truth-value hack:

1. **Collapse at the eliminator, never in the data.** `layout` computes the honest Kleene
   values _and_ a second grounded map. Honest values drive **render state** — box ink; grounded
   values drive **conduction** — energize, lamps, `complete`. An assumed atom therefore still
   draws grey, and §25.4's read-off survives.
2. **It defaults for silence; it never overrules speech.** Grounding fills only atoms with no
   stated value. An author who wrote `holds p` here and `presumed q` there has chosen per use
   site, and this knob cannot reach that. (The spec assigns them by polarity — `presumed` for
   permission, `holds` for obligation discharge — which is precisely why one global setting
   can never be the whole answer. The fixture `jl4/examples/ok/inert/grounding-variants.l4`
   opens with a rule whose two atoms want _opposite_ readings, in one conjunction.)

### 26.3 `respectDefaults` — the other axis, and the `Left`/`Right` it needs

Independent of grounding: this is §22's `Left`/`Right`, not its `Just`/`Nothing`. It required
a new `ViewSpec.defaults` map, and that is the substantive lesson. **`provenance` marks a
DECLARATION site** — "this leaf has a TYPICALLY clause" — and stays true whether or not the
presumption is what is currently supplying the value. A first cut withdrew defaults by
deleting valuation entries whose node was marked `provenance: 'default'`, which therefore
deleted **the user's own answer** on any atom the drafter had written a TYPICALLY for; and
since the decode path marked provenance while dropping the payload, that was the _only_ thing
the switch could ever do. `defaults` (the presumed values) now sits under `valuation` (the
answers), an answer always wins, and withdrawing presumptions touches no answer.

**Asserted nodes (proposed 2026-10-09).** A request-side assertion on a node is a `valuation` entry, as a click is; because `provenance` marks a declaration site, the fact that a node was _told_ rather than worked out needs its own mark, a `ViewSpec.asserted: ReadonlySet<NodeId>` (`presumption-assertion/CONTRACT.md` §2), so the renderer can draw an asserted leaf or group as told. Not built.

### 26.4 `Scene.provisional` — "made" and "made out of what" are two questions

A circuit can be complete on atoms nobody answered. `provisional` reports that, and renderers
soften accordingly: a made circuit goes **muted** green rather than the §20 made-green, a lit
lamp goes **hollow and dashed** rather than filled and bold. (A presumed-FALSE break used to take
§22's fine dash too; no break is drawn for a FALSE element since 2026-11-27, §15.1, and the box keeps the dash.) The lamp case is not optional polish — an `Implies` body is never `complete`
(it has two sinks), so the wire treatment can never fire on a _rule_, which is exactly the
diagram where a knob can carry a reader from "undetermined" to a lit IN BREACH lamp with no
new facts.

Detected by **comparison, not by node identity**: provisional iff a node conducts under the
reading but would not conduct on what was actually said. Testing "is this node an assumed or
presumed atom?" is polarity-blind — an assumption under a `NOT` contributes by _not_
conducting, and an unreached seam by its scope not conducting, so neither node is ever in the
assumed set. `naf p MEANS NOT (holds p)` is the canonical NAF shape _and_ the first rule in
our own fixture, and the identity test painted it full made-green while resting on nothing.

### 26.5 Consequences elsewhere

- §20's flow table gains two entries: a `closed` run is near-black, **made** dark green, or
  **made-but-provisional** muted green.
- §22's "streamer means closed-but-not-confirmed, by locality **or** by provenance" becomes
  _one channel, three reasons_ — locality, presumption, and now assumption.
- §22's future-work item (b) — distinguishing `Left Nothing` from `Right Nothing` — remains
  open. `defaults` supplies the `Just`/`Nothing` of the `Left`; a confirmed don't-know is
  still not representable.
- `verdictFor` takes an optional `reading`. Its contract is "says exactly what the ladder
  shows", which is false the moment header and picture evaluate under different epistemics.

---

## 27. Call panels and the NOT output bubble

_Merged into `unstable` on 2026-10-06 by PR #561 (client half `ec7cae39e`, merge commit `e6e037d81`).
Line citations are to the tree at `e6e037d81`._

A call to another rule of the module can be drawn **open, in place**: the server sends the called rule's body with the call's arguments substituted, as the call leaf's `expansion`, and the client draws it inside a **panel** named after the call as written, which folds back to one box.
What the server sends, how its `atomId`s are chosen, and what was measured are in `WHERE-INLINING-SPEC.md` §10; this section is how it is drawn.
It is §16's fold model applied to calls, and it gives a folded call §16.1's Tier 2 label by another route: the panel's name is the call itself, so no `NamedExpr` is needed for it.

### 27.1 Panels

**Ruled by Meng, 2026-10-05**, in chat, on the hand-built page `foldable-ladder.html` (session `ed4dacbb`'s scratchpad): _"Suggest we reverse the color order so the innermost functions are lighter shades. Then the terms start out white. The background of the diagram would be the shade past the darkest group"_.

As built:

- **Shape.** A panel is a filled rounded box measured like the NOT scope frame (§21): padding on every side, a name band at the top mirrored at the bottom so the ports sit on the panel's own axis, and wire stubs from the panel's edge to its contents (`measurePanel`, `ts-shared/ladder-core/src/layout.ts:1092`).
  It is at least as wide as its name.
  The constants are `PANEL_PAD_X`, `PANEL_PAD_Y`, `PANEL_LABEL` and `PANEL_FONT` in `PIXEL_GEOMETRY` (`layout.ts:119-122`) and `ASCII_GEOMETRY` (`ascii.ts:92-95`); the ASCII carrier draws the panel's outline and name.
- **Name.** The call's wire label, prefix-normalised and without backticks, prefixed `▾`: `` `is creditworthy` OF a `` on the wire reads `is creditworthy a` (`callLabel` in `ts-shared/ladder-core/src/viz-adapter.ts`).
  It is not the call as the drafter wrote it; in leaf mode the same call is one box showing its wire label as it is, backticks and `OF` included.
  Clicking the name folds the panel, which is an ordinary `foldSet` fold; folded, it is §16's placeholder, whose `▸` opens it again and whose box takes a value click.
- **Shade, darkest outside.** The innermost panels are `panelNear`, each layer outward is one fixed step darker (the step is `panelNear` → `panelDeep`), and the diagram's backdrop is one step darker than the outermost panel (`panelShade` and `panelBackdrop`, `ladder-svg/src/palette.ts:367-391`).
  A panel `d` levels deep is `panelDepth − 1 − d` steps darker than `panelNear`, where `Scene.panelDepth` counts the panel levels of the whole decision with folds ignored, so folding one panel changes no other panel's shade.
  Rule boxes keep `boxFill`: white on screen, so the terms are the lightest surface on the page.
  On screen the step is 4.5 lightness points from 95, reproducing the approved page (`palette.ts:228-233`); print and dark keep the same order (`palette.ts:266-270`, `:318-326`).
- **Open wire on a shaded backdrop.** The plain open-wire ink nearly disappears on the backdrop, so a diagram with panels draws open wire in `wireOpenPanel`, and a diagram without panels is byte for byte as before.
- **A value on a call is set aside while its panel is open** (`dropOpenPanels`, `layout.ts:1062`).
  A value on a group is an override (§19); on an open panel it would make the circuit conduct through contents that say otherwise, so it holds only while the panel is folded.
  While it holds, current follows it: a folded call or group carrying a value conducts by that value, as a leaf does, and not by its hidden contents (`energize`, `layout.ts:468-520`; fixed 2026-10-06, when a folded call pinned TRUE drew green while the circuit stopped at it, and one pinned FALSE drew red with the circuit made straight through it).
- **One click, every copy.** A click on a term sets, or clears, the value on every box with the same `atomId` and no other (`spreadValue`, also in `viz-adapter.ts`), so the `a` inside `is creditworthy a` and the caller's own `a` change together, and `b`'s copy does not.
  Which boxes share an `atomId` is `WHERE-INLINING-SPEC.md` §10.1's identity rule.
- **Wires stay outside panels they do not enter.** An OR whose branches draw panels routes its fan clear of them (`ladder-core/test/call-panels.test.ts`, "no wire runs through a panel it neither starts nor ends at").

### 27.2 The NOT bubble shows the NOT's output

**Ruled by Meng, 2026-10-05**, in chat: _"When a NOTted term is set to red let’s fill the exit circle with a green and vice versa"_.

As built: the layout puts the NOT's own output value on its inverter glyph, read from the honest three-valued evaluation like box ink and never from a grounding assumption (§26.2), and omits it while unknown (the `Not` branch of `measure` in `ladder-core/src/layout.ts`, where it pushes the `inverter` glyph).
The renderer fills the bubble `inverterTrue` when the NOT is TRUE (its term is FALSE), `inverterFalse` when the NOT is FALSE (its term is TRUE), and the old `inverterFill` while unknown (`prim` in `ladder-svg/src/svg.ts`, the `inverter` role of the `glyph` case).
That is what it draws in print, in the outline look and when no wire is drawn to the circle; on the light and dark looks with current shown the fill is the wire into the circle and the ring the wire out of it (§6, ruled 2026-11-28; landed in #901), and the table below gives the fields of the value fill only.

| palette | `inverterTrue`      | `inverterFalse`                 | source               |
| ------- | ------------------- | ------------------------------- | -------------------- |
| screen  | `#1a7f37`, = `live` | `#a8483e`, §26.1's mild red     | `palette.ts:237-238` |
| dark    | `#4ec97a`, = `live` | `#e0786a`, a red bright on dark | `palette.ts:328-329` |
| ink     | `#222`, solid black | `#a8a8a8`, mid grey             | `palette.ts:274-275` |

They are fields of their own rather than `live` and `dead` because those are text inks: in dark `dead` is a bright grey, not a red, and in print `live` and `dead` (`#222` and `#333`) would make the first two the same dot.

### 27.3 Not built

- **Top-to-bottom orientation.** A panel's stubs follow its contents' ports so none crosses the name band, but TB panels are not designed, and the series zig-zag predates them.
- **FLIP** does not animate a panel's own rectangle.
- **The IDE does not draw panels.** The "Show decision graph" lens does not ask for expansions (`WHERE-INLINING-SPEC.md` §10.3).
  The panels are drawn today by `ts-shared/ladder-svg/standalone/playground.ts`, which `npm run playground` in `ts-shared/ladder-svg` serves (`standalone/serve.mjs`), with three example modules under `standalone/examples/`.

## 28. Wrapping a leaf's label (`ViewSpec.leafWrap`)

_Status: describes the code in the pull request that adds this section; verified 2026-12-01 against that branch (`ladder/leaf-label-wrap`), not against `unstable`._
_Choices made without a ruling are marked "decided by Claude 2026-12-01, pending Meng's review"._

A box is as wide as its label (§5, `leafBox`), and an encoded statute's own words make long labels.
Only connective prose could wrap (§17, `straddle-wire`).
Three pictures of encoded statutes (`pha-s11a.l4`, `ba-s8.l4`, `ba-s12.l4`), drawn with `estimateMetrics` and the `screen` palette, measured 2026-12-01:

| decision (source file)                                                  | boxes | size, no wrapping |
| ----------------------------------------------------------------------- | ----- | ----------------- |
| the court may award enhanced damages under section 11A (`pha-s11a.l4`)  | 6     | 6,038 × 204       |
| the person contravenes section 8(1) by providing a licensable service … | 7     | 5,109 × 301       |
| the Authority may cancel or suspend the licence … under section 12(1)   | 9     | 1,788 × 663       |

The first is an AND chain of six statute-worded conditions, one of them 1,455 px wide, and no laptop screen shows it well.
The measurements were made on a render of each picture's `*.ladder.json` that is byte-identical to the SVG the picture was first drawn from (the SHA-256 recorded in its manifest), so "no wrapping" below is the picture as it was.

### 28.1 The option

`ViewSpec.leafWrap?: { maxTextWidth: number; maxLines: number }`, **absent by default**, in the same options object as `connectiveStyle` and `headAsSink`.
Absent, every scene and every SVG is what it was, byte for byte (§28.4).
`maxTextWidth` is in the units of the injected `TextMetrics`, pixels for the SVG target.

- **What wraps.** The label of a box with role `leaf` whose whole text is wider than `maxTextWidth`.
  A label that fits, a single word, and a `maxLines` below 2 (or not a number) are drawn as they always were.
  A folded group's placeholder, the decision's own box (`headAsSink`), a call panel's name, connective text, the NOT label and the tags above a box do not wrap.
- **Where it breaks.** At spaces, tabs and line breaks only (a no-break space, U+00A0, is not a break point, so `section 11A` typed with one stays together), so no word is split; runs of such white space between two lines become one space.
  The layout uses the fewest lines, at least two and at most `maxLines`, in which every line is within `maxTextWidth`, and then the narrowest line width that still takes that many lines, so a three-line label does not end on a stub of two words.
- **What it costs.** The lines are found by bisection, so the number of `TextMetrics.width` calls grows about with the number of words, not with the square or cube of it: 1,773 calls for a 200-word label (`estimateMetrics`, cap 220, four lines), 10,625 for 1,000 words, 19,310 for 1,700 words (about 10,000 characters, 31 ms).
  The first version measured every run of words, which is 20,105 calls for 200 words and grows with the square of the count.
  Two runs of words whose widths differ by less than a billionth count as the same width, so floating-point noise cannot cost a line.
  Against that first version, with the option set, the Scene was identical on 40,936 layout, setting and metrics combinations under `estimateMetrics`; under a proportional metric 592 of 40,936 differed, every one a tie of that kind (the same widest line to a billionth, the same words, never more lines).
- **When it cannot fit.** A label that needs more than `maxLines` lines takes `maxLines` lines at the narrowest width that holds its words, and its box is wider than `maxTextWidth`.
  No word is dropped and there is no ellipsis.
  A word is never split: one wider than `maxTextWidth` stays whole, and the box is at least as wide as that word (other words may share its line as far as the widest line of the split allows).
- **The box.** Width is the widest line plus `2 × PAD_X`; height is `lines × lineHeight + 2 × PAD_Y`.
  Every width and height comes from the same `TextMetrics` the box was always sized with, one call per candidate line, so the box and its lines cannot disagree.
  Nothing else in the layout changed, because a box's ports are already on its vertical centre and a series, a stack of rungs and a NOT already read each child's `w` and `h`: a series centres on one wire, a stack leaves `GAP_PARALLEL` between rungs of unequal heights, and the NOT frame's bands stay symmetric.
- **In the Scene.** The label stays **one** `text` prim with `text` the whole label.
  When it wrapped it also carries `lines` (top to bottom) and `pitch` (the baseline distance, the metrics' line height); `at` is the box's centre.
  A prim that did not wrap has neither key.
  One prim per label keeps the click target, the FLIP key `label:<id>` and any carrier that reads only `text` as they were.
- **In the SVG.** One `<text>` with one `<tspan x y>` per line, the block centred on the box; `svg.ts` measures and breaks nothing.
  The weight look's thick half and the open connector (§6, §20) find a box by its middle, which is where the layout put the ports, so they meet a taller box unchanged.
  The markup puts no space between the lines, so text selected and copied in a browser joins the last word of one line to the first of the next (checked in headless Chromium on s11A at 220 / 4: `…for astatutory tort…`); the whole label is the `<title>`, the first child of the `<text>`, for a reader of the markup, a screen reader and a hover tooltip.
- **The character grid opts out**: `ASCII_GEOMETRY.LEAF_WRAP` is `false`, as an infinite `STRADDLE_MIN_WIDTH` switches off the wrapping of connectives, because a box there is three rows tall.
  Mermaid reads the `FunDecl`, not the Scene, and never saw labels wrapped.

Decided by Claude 2026-12-01, pending Meng's review: the option lives in `ViewSpec` (every host already passes one; the Scene and the SVG take no new input), and the character grid opts out through `Geometry` because the grid cannot show a second line.
No host in this tree sets the option yet; the three pictures above come from a renderer outside this repository, which has to pass it.

### 28.2 Measured, on the three pictures

Picture size in pixels, width × height, light look, `estimateMetrics`; the first column is the cap `maxTextWidth` / `maxLines`:

| setting | s11A (6 boxes) | s8(1) (7 boxes) | s12(1) (9 boxes) |
| ------- | -------------- | --------------- | ---------------- |
| none    | 6,038 × 204    | 5,109 × 301     | 1,788 × 663      |
| 160 / 3 | 2,542 × 243    | 2,373 × 380     | 910 × 976        |
| 160 / 4 | 2,079 × 262    | 2,091 × 419     | 792 × 1,133      |
| 220 / 3 | 2,542 × 243    | 2,444 × 380     | 910 × 976        |
| 220 / 4 | 2,126 × 262    | 2,209 × 419     | 855 × 1,074      |
| 280 / 3 | 2,542 × 243    | 2,530 × 380     | 973 × 918        |
| 280 / 4 | 2,306 × 243    | 2,365 × 399     | 973 × 1,016      |

**The cap is not what sets the width of s11A.**
Its longest label is about 1,427 px of text, more than three or four lines of 280 px can hold, so in all six settings that label takes `maxLines` lines at the narrowest width that holds it (486 px of text on three lines, 376 on four), and the picture's width follows `maxLines`, not the cap.
More lines help slowly: 280 / 5 gives 2,165 × 258, 280 / 6 gives 2,087 × 278 (nothing needs a seventh line), and 220 / 8 gives 1,828 × 317 with boxes up to 177 px tall.
No setting of this option alone brings the six-condition chain inside a laptop's width.

Decided by Claude 2026-12-01, pending Meng's review: the rule for a label that cannot fit.
The simplest rule, and the one first asked for, is to put the words that do not fit on the last line.
That gives s11A the widths below (computed from the unwrapped scene, because a series is as wide as its boxes added up; same estimator), against 2,079 to 2,542 for the even split above, and one very wide last line in each box:

| setting | rest on the last line | even split |
| ------- | --------------------- | ---------- |
| 160 / 3 | 4,266                 | 2,542      |
| 220 / 3 | 3,757                 | 2,542      |
| 280 / 3 | 3,498                 | 2,542      |
| 160 / 4 | 3,420                 | 2,079      |
| 220 / 4 | 3,028                 | 2,126      |
| 280 / 4 | 3,012                 | 2,306      |

The even split keeps every statement the brief made (never a dropped word, a wider box when the words need it, no ellipsis); it changes only which line carries the surplus.
Reverting to the literal rule is a change to `wrapLabel` alone.

**Read in a browser.**
Each of the 21 pictures above (three decisions, no wrapping and six settings each, light look) was drawn in headless Chromium with the installed Georgia, the font the SVG names, and every line's laid-out width, every box and every pair of lines checked: no line is wider than its box, none leaves the box vertically, no two lines overlap and no line crosses another box.
The estimator over-measures Georgia's lowercase text, by 1.25 to 1.35 times on the 22 labels of the three unwrapped pictures (measured with the browser's own `getComputedTextLength` against the box width less its padding), so these boxes have slack: the tightest wrapped line ends 13 px inside its padding.
The sizes in this section are the estimator's; a host that lays out with `canvasMetrics`, as `LadderController` does by default, measures the real font and draws the same pictures narrower, while one that lays out with the estimator keeps these widths.
Looked at in the PNG at 1:1: s11A at 220 / 4 (the text is centred in each box and the short boxes sit on the same wire as the tall ones) and s12(1) at 220 / 4 (unequal rungs stacked a clean gap apart); the others were checked by the measurements above, not by eye.
With current shown, the thick half of a TRUE box runs from the box's middle up, round and down to its middle, as it does on a short box.

**Where the estimator is not enough.**
`estimateMetrics` is a character count, 0.56 em a character, so it is generous for lowercase Georgia (above) and short for capitals and wide letters such as M and W.
A sample of three labels, one in capitals, one of `WWW MMM …` and one of wide lowercase, clipped in two of three boxes unwrapped (by up to 168 px) and in four of eleven lines wrapped at 220 / 4 (by up to 48 px).
Wrapping does not fix a metrics error, it only shortens the lines it applies to; in a browser `canvasMetrics` measures the real font, and the layout calls whichever `TextMetrics` it is given.

### 28.3 What it does not do

- **A long AND still runs wide.** 2,079 to 2,542 px for the six conditions of s11A is better than 6,038 and still wider than most screens.
  Folding a series into a second row (a serpentine), or letting a reader choose a smaller type, is a separate and larger feature: it changes where ports and wires go, which this change does not.
  Not built.
- **It does not choose `maxLines`.** There is no automatic setting that fits a screen.
- **Top-to-bottom orientation** was checked for overlap only (a test), and §27.3's note that the series zig-zag there still stands.
  A rule with a seam (`IMPLIES`) drawn top to bottom puts a wire end on the side of a box away from the box's middle, and a wrapped box, being taller, shows it more: in 1,996 random top-to-bottom layouts (seed 77), 3 had such an end with wrapping off and 7 with `maxTextWidth: 160, maxLines: 3`, and all 10 were rules with a seam; no layout without one had any.
  The cause, traced on one of the 10: `measureImplies` joins the scope, the seam and the requirement along one horizontal axis at the rule's middle, as in the left-to-right drawing, and the wire to the requirement ends at the requirement block's left edge at that height; the requirement is measured top to bottom, where a series' ports are at its first and last boxes and not at its left edge, so that point lands on the side of whichever box has the block's left edge there (here a wrapped box 20 px below its own middle, the stack's real in-port being a box above).
  The option does not cause it and does not fix it; a rule with a seam is not designed for top to bottom yet.
- **Fold placeholders, the head box, panel names and the OR heading do not wrap**, though each can be as long as a leaf's label.
- **Copy and paste** from a wrapped SVG joins the words at the line ends (§28.1); the title carries the whole label, but a selection does not read it.

### 28.4 How it was checked

- **Default off is byte-identical.**
  The previous build (`unstable` at `b2282fd48`) and this one were run over 10,848 layouts: the 848 that the two packages' test suites draw in pixels with `estimateMetrics` (every `layout()` call they make, recorded on the base tree), 6,000 seeded series rungs and 4,000 seeded random trees (every node kind, both orientations, all four connective styles, every knob, labels of 1 to 40 words).
  The Scene compared equal with `deepStrictEqual`, which sees an `undefined` key that JSON hides, the SVG text of six looks (light, dark and ink, each in the weight and the outline form) matched, and 1,209 ASCII renderings (600 and 600 seeded, and the 9 the tests make) matched: 0 moved.
  A second run, over the 848 and 16,000 random trees of another seed, moved nothing either (16,848 layouts).
  The option set to a cap nothing reaches, and to `maxLines: 1`, left every one of the 10,848 scenes equal too, and the character grid with the option set left 1,209 ASCII renderings equal.
  As a positive control, `maxTextWidth: 120, maxLines: 3` wrapped 31,718 boxes in 4,023 of the layouts.
  Four deliberate changes planted in a copy were each caught: a 0.01 px height on the default path (10,826 scenes), a 0.1 px baseline shift on an unwrapped label (65,088 SVGs), a wrap that ignores the cap (4,087 scenes) and a grid that no longer opts out (596 renderings).
- **Tests.** 20 in `ladder-core/test/leaf-wrap.test.ts` and 10 in `ladder-svg/test/leaf-wrap.test.ts`: the breaking, the overflow, an unbreakable word, an infinite or huge `maxLines` and a cap of zero or below (which used to hang), a no-break space, the bound on width calls for a 1,000-word label, the title carrying the whole label, a fitting label, no word lost under 400 random labels and two metrics, the narrowest split against brute force, heights in a series, a stack of unequal rungs, a NOT round a wrapped box and a NOT frame round a group holding one, a ghost's tag, the leaf-only scope, top-to-bottom, the absence of any stray key, the character grid, the tspans, the weight look's half line, the open connector and FLIP.
  Twenty-one deliberate breaks of the source were made in a copy, against the first 26 tests (the tests added later were each checked against a deliberate break: the hang test fails by timeout on the code it fixes, and the no-break space test, the title test and the width-call bound each fail on a break of what they guard): twenty are caught by these tests, and the twenty-first, dropping the leaf-only guard in `leafBox` alone, is not, because the call site for a folded group also passes no option (the guard is a second lock; with the call site changed too the test fails).

---

## Appendix — source materials

- `tmp/box model.pdf` — the BBE box model (margins, ports, connectors, align-then-stack, the `bblm/bbrm=0` nesting invariant, LR/TB, Full/Small/Tiny scales). Primary spec for §5–§7.
- `tmp/ladder logic and or tree visualization.pdf` (2023-05-21) — ladder-logic metaphor, `Either (Maybe Bool) (Maybe Bool)` default model, Leaf/Not/All/Any combinators, T/F/U leaf rendering, group sub-ordering. Primary spec for §6.
- `~/src/legalese/sandbox/mengwong/layman` — iteration 2; proven two-pass centering recursion.
- `ts-shared/l4-ladder-visualizer` — iteration 3; the code being refreshed.
- `jl4-core/src/L4/Viz/{Ladder,VizExpr}.hs` — the topology IR boundary we keep.
