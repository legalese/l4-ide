/** The N/A note beside an IMPLIES rule's lamps, in the picture (DESIGN §25.4, §25.8).
 *
 * `ladder-core/test/na-note.test.ts` defends the layout: the room reserved for the note, and
 * that nothing else is moved when no note is drawn. This file defends what the SVG does with
 * it, in every look: the `viewBox` is wide enough for the whole sentence from the x the
 * layout gave it and at the font-size the emit sets, the six looks agree on that width (a look
 * changes ink, never room), and a picture without a note keeps the width it always had.
 * The sentence is measured here with the estimator, the layout's own ruler, so these tests
 * show that the emitted viewBox, x and size follow the Scene; that the real font (Georgia,
 * italic) fits was read in a browser, not here.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  sceneToSvg,
  SCREEN_PALETTE,
  DARK_PALETTE,
  INK_PALETTE,
} from "../src/index.js";
import {
  layout,
  defaultViewSpec,
  estimateMetrics,
  PIXEL_GEOMETRY,
} from "@repo/ladder-core";
import type { IRExpr, NodeId, Scene, UBoolValue } from "@repo/ladder-core";

const T = "TrueV" as UBoolValue;
const F = "FalseV" as UBoolValue;
// the gap after the note's last character, decided by Claude 2026-12-01, pending Meng's review
const NOTE_GAP = 7;

let c = 0;
const nid = () => ++c;
const leaf = (label: string): IRExpr => ({
  $type: "UBoolVar",
  id: nid(),
  label,
  atomId: label,
});
const and = (args: IRExpr[], label?: string): IRExpr => ({
  $type: "And",
  id: nid(),
  args,
  label,
});

const mkRule = () => {
  const upper = leaf("upper floor");
  const side = leaf("side elevation");
  const glazed = leaf("obscure-glazed");
  const shut = leaf("non-opening");
  const rule: IRExpr = {
    $type: "Implies",
    id: nid(),
    scope: and([upper, side], "A.3 covers"),
    requirement: and([glazed, shut], "A.3 requirement met"),
    seam: "IMPLIES",
  };
  return {
    rule,
    upper: upper.id,
    side: side.id,
    glazed: glazed.id,
    shut: shut.id,
  };
};

const draw = (
  body: IRExpr,
  vals: [NodeId, UBoolValue][],
  grounding: "none" | "closed" = "none",
): Scene =>
  layout(
    { id: nid(), name: "f", params: [], body },
    defaultViewSpec({
      valuation: new Map(vals),
      showCurrent: true,
      grounding,
    }),
    estimateMetrics,
  );

const LOOKS = [
  { name: "screen", pal: SCREEN_PALETTE },
  { name: "dark", pal: DARK_PALETTE },
  { name: "ink", pal: INK_PALETTE },
].flatMap((p) =>
  (["weight", "outline"] as const).map((boxState) => ({
    name: `${p.name}/${boxState}`,
    pal: p.pal,
    boxState,
  })),
);

const viewBoxW = (svg: string): number => {
  const m = /viewBox="0 0 (\d+) (\d+)"/.exec(svg);
  assert.ok(m, "an svg has a viewBox");
  return Number(m[1]);
};
/** the note as the SVG draws it: where it starts, and how far its text reaches */
const noteIn = (svg: string) => {
  const m =
    /<text[^>]* x="([\d.]+)"[^>]*font-size="(\d+)"[^>]*>(N\/A — [^<]*)<\/text>/.exec(
      svg,
    );
  assert.ok(m, "the note is in the svg");
  const x = Number(m[1]);
  const size = Number(m[2]);
  return {
    x,
    size,
    text: m[3]!,
    reach: x + estimateMetrics.width(m[3]!, size),
  };
};

for (const [name, texts] of [
  ["definitely out of scope", "N/A — the rule does not reach this case"],
  [
    "on this reading of the unanswered facts",
    "N/A — on this reading of the unanswered facts",
  ],
] as const) {
  test(`${name}: the whole note is inside the viewBox in every look, with the margin after it`, () => {
    const r = mkRule();
    const s =
      name === "definitely out of scope"
        ? draw(r.rule, [
            [r.upper, F],
            [r.side, T],
          ])
        : draw(
            r.rule,
            [
              [r.glazed, T],
              [r.shut, T],
            ],
            "closed",
          );
    const widths = new Set<number>();
    for (const look of LOOKS) {
      const svg = sceneToSvg(s, look.pal, { boxState: look.boxState });
      const n = noteIn(svg);
      assert.equal(n.text, texts, look.name);
      assert.equal(n.size, 11, look.name);
      const w = viewBoxW(svg);
      widths.add(w);
      assert.ok(
        n.reach + NOTE_GAP + PIXEL_GEOMETRY.MARGIN <= w + 0.5,
        `${look.name}: the note reaches ${n.reach}, the picture is ${w} wide`,
      );
    }
    assert.equal(widths.size, 1, "the looks agree on the width");
  });
}

test("a picture that draws no note is as wide as it was before, in every look", () => {
  const r = mkRule();
  const quiet = draw(r.rule, [
    [r.glazed, T],
    [r.shut, T],
  ]);
  for (const look of LOOKS) {
    const svg = sceneToSvg(quiet, look.pal, { boxState: look.boxState });
    assert.doesNotMatch(svg, /N\/A/, look.name);
    // measured on `unstable` before the note's room was reserved
    assert.equal(viewBoxW(svg), 974, look.name);
  }
});

test("in an AND, the note is clear of the next box's left edge in the picture", () => {
  const r = mkRule();
  const after = leaf("filed on time");
  const s = draw(and([r.rule, after], "whole rule"), [
    [r.upper, F],
    [r.side, T],
  ]);
  const next = s.prims.find((p) => p.kind === "box" && p.id === after.id);
  assert.ok(next && next.kind === "box");
  for (const look of LOOKS) {
    const svg = sceneToSvg(s, look.pal, { boxState: look.boxState });
    assert.ok(
      noteIn(svg).reach + NOTE_GAP <= next.rect.x + 0.5,
      `${look.name}: the note reaches ${noteIn(svg).reach}, the next box starts at ${next.rect.x}`,
    );
  }
});
