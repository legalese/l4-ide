/**
 * A wrapped leaf label in the picture (`ViewSpec.leafWrap`, DESIGN §28).
 *
 * The layout breaks the label and sizes the box; this file defends what the SVG does with the
 * result: one `<text>` per label, one `<tspan>` per line at the pitch the layout measured, the
 * block centred on the box; nothing measured or re-broken here; a label that did not wrap
 * drawn exactly as before; and the pieces that find a box by its geometry, the thick half of
 * the weight look and the open connector of DESIGN §20, still meeting a box that is taller.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  sceneToSvg,
  flipIndex,
  SCREEN_PALETTE,
  DARK_PALETTE,
  INK_PALETTE,
} from "../src/index.js";
import type { Palette } from "../src/index.js";
import {
  layout,
  defaultViewSpec,
  estimateMetrics,
  PIXEL_GEOMETRY,
} from "@repo/ladder-core";
import type {
  Scene,
  ScenePrim,
  IRExpr,
  NodeId,
  UBoolValue,
  ViewSpec,
} from "@repo/ladder-core";

const leaf = (id: number, label: string): IRExpr => ({
  $type: "UBoolVar",
  id,
  label,
  atomId: `l${id}`,
});
const and = (id: number, args: IRExpr[]): IRExpr => ({
  $type: "And",
  id,
  args,
});
const not = (id: number, negand: IRExpr): IRExpr => ({
  $type: "Not",
  id,
  negand,
});
const T = "TrueV" as UBoolValue;
const F = "FalseV" as UBoolValue;
const val = (...e: [NodeId, UBoolValue][]) => new Map<NodeId, UBoolValue>(e);
const words = (n: number, from = 0): string =>
  Array.from(
    { length: n },
    (_, i) => `word${String(i + from).padStart(2, "0")}`,
  ).join(" ");
const WRAP = { maxTextWidth: 220, maxLines: 4 } as const;
const draw = (body: IRExpr, vs: Partial<ViewSpec>): Scene =>
  layout(
    { id: 0, name: "f", params: [], body },
    defaultViewSpec({ showCurrent: true, ...vs }),
    estimateMetrics,
  );
type Box = Extract<ScenePrim, { kind: "box" }>;
const boxOf = (s: Scene, id: number): Box => {
  const b = s.prims.find(
    (p): p is Box => p.kind === "box" && p.role === "leaf" && p.id === id,
  );
  assert.ok(b, `box ${id}`);
  return b;
};

const attrs = (tag: string): Record<string, string> =>
  Object.fromEntries(
    [...tag.matchAll(/ ([\w-]+)="([^"]*)"/g)].map((a) => [a[1]!, a[2]!]),
  );
/** The `<text>` of the box with this id, whole, and its tspans in order. */
const labelOf = (svg: string, id: number) => {
  const m = svg.match(
    new RegExp(`<text data-fnid="${id}"[^>]*>(.*?)</text>`, "s"),
  );
  assert.ok(m, `label of ${id}`);
  const spans = [
    ...m[1]!.matchAll(/<tspan x="([\d.]+)" y="([\d.]+)">(.*?)<\/tspan>/g),
  ].map((t) => ({ x: Number(t[1]), y: Number(t[2]), text: t[3]! }));
  return {
    tag: m[0],
    inner: m[1]!,
    spans,
    attr: attrs(m[0].slice(0, m[0].indexOf(">") + 1)),
  };
};

test("a wrapped label is one text with one tspan per line, centred on the box", () => {
  const text = words(12);
  const s = draw(leaf(1, text), { leafWrap: WRAP });
  const svg = sceneToSvg(s, SCREEN_PALETTE);
  const b = boxOf(s, 1);
  const l = labelOf(svg, 1);
  assert.equal(
    (svg.match(/<text /g) ?? []).length,
    1,
    "one text, not one per line",
  );
  assert.deepEqual(
    l.spans.map((t) => t.text),
    [words(4), words(4, 4), words(4, 8)],
  );
  assert.equal(l.spans.map((t) => t.text).join(" "), text);
  const pitch = estimateMetrics.lineHeight(14);
  for (const t of l.spans)
    assert.equal(t.x, +(b.rect.x + b.rect.w / 2).toFixed(1));
  // the middle line sits where an unwrapped label's one line would: the box's middle plus 5
  const mid = b.rect.y + b.rect.h / 2 + 5;
  assert.ok(
    Math.abs(l.spans[1]!.y - mid) < 0.06,
    `middle baseline ${l.spans[1]!.y} vs ${mid}`,
  );
  assert.ok(Math.abs(l.spans[1]!.y - l.spans[0]!.y - pitch) < 0.11);
  assert.ok(Math.abs(l.spans[2]!.y - l.spans[1]!.y - pitch) < 0.11);
  // every line's ink is inside the rect: baselines no higher than the first line's ascent
  // allows and no lower than the last line's descent
  assert.ok(
    l.spans[0]!.y - 14 * 0.78 > b.rect.y,
    "first line below the top edge",
  );
  assert.ok(
    l.spans[2]!.y + 14 * 0.22 < b.rect.y + b.rect.h,
    "last line above the bottom edge",
  );
  assert.equal(l.attr["text-anchor"], "middle");
  assert.equal(l.attr["data-fnid"], "1");
  assert.equal(
    l.attr["data-value"],
    "1",
    "the words are the click target, as before",
  );
});

test("a wrapped label carries the whole label as one sentence, in a title that comes first", () => {
  const text = "the licensable service & the <fee> " + words(10);
  const s = draw(leaf(1, text), { leafWrap: WRAP });
  const svg = sceneToSvg(s, SCREEN_PALETTE);
  const l = labelOf(svg, 1);
  const title = `<title>${text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")}</title>`;
  assert.ok(l.inner.startsWith(title), "the title is the first child");
  assert.equal(l.inner.split("<title>").length, 2, "and there is one");
  // the lines read as before: the title does not take the place of a tspan
  assert.equal(l.spans.length, 4);
  // in every look
  for (const p of [DARK_PALETTE, INK_PALETTE])
    assert.ok(labelOf(sceneToSvg(s, p), 1).inner.startsWith(title));
  // …and nowhere else: a label that did not wrap has neither tspans nor a title
  const short = sceneToSvg(
    draw(leaf(1, "the fee was paid"), { leafWrap: WRAP }),
    SCREEN_PALETTE,
  );
  assert.ok(!short.includes("<title>") && !short.includes("<tspan"));
  assert.ok(
    !sceneToSvg(draw(leaf(1, text), {}), SCREEN_PALETTE).includes("<title>"),
  );
});

test("each line's width is within the box, by the metrics the layout used", () => {
  const text = words(12);
  const s = draw(leaf(1, text), { leafWrap: WRAP });
  const b = boxOf(s, 1);
  const svg = sceneToSvg(s, SCREEN_PALETTE);
  for (const t of labelOf(svg, 1).spans)
    assert.ok(
      estimateMetrics.width(t.text, 14) <=
        b.rect.w - 2 * PIXEL_GEOMETRY.PAD_X + 1e-6,
    );
});

test("markup in a label is escaped on every line", () => {
  const s = draw(leaf(1, "a < b & c > d " + words(10)), { leafWrap: WRAP });
  const svg = sceneToSvg(s, SCREEN_PALETTE);
  const inner = labelOf(svg, 1).inner;
  assert.ok(inner.includes("a &lt; b &amp; c &gt; d"));
  assert.ok(
    !/<[^t/]/.test(inner.replace(/<\/?tspan[^>]*>/g, "")),
    "no raw markup",
  );
});

test("a label that did not wrap is drawn exactly as it was, in every look", () => {
  const body = and(1, [leaf(2, "the fee"), leaf(3, "was paid")]);
  const vs = { valuation: val([2, T], [3, F]) };
  const plain = draw(body, vs);
  const set = draw(body, { ...vs, leafWrap: WRAP });
  for (const [name, p] of [
    ["screen", SCREEN_PALETTE],
    ["dark", DARK_PALETTE],
    ["ink", INK_PALETTE],
  ] as const) {
    assert.equal(sceneToSvg(set, p), sceneToSvg(plain, p), name);
    assert.ok(!sceneToSvg(set, p).includes("<tspan"), name);
  }
});

test("the ink look and the dark look draw the same lines", () => {
  const s = draw(leaf(1, words(12)), { leafWrap: WRAP });
  const spans = (p: Palette) =>
    labelOf(sceneToSvg(s, p), 1).spans.map((t) => [t.x, t.y, t.text]);
  assert.deepEqual(spans(INK_PALETTE), spans(SCREEN_PALETTE));
  assert.deepEqual(spans(DARK_PALETTE), spans(SCREEN_PALETTE));
});

/* ------------------------------------- the pieces that find a box by its geometry */

test("the thick half of a TRUE box runs from the middle of a taller box, and its wire arrives there", () => {
  const s = draw(and(1, [leaf(2, "the fee"), leaf(3, words(12))]), {
    leafWrap: WRAP,
    valuation: val([2, T], [3, T]),
  });
  const b = boxOf(s, 3);
  const svg = sceneToSvg(s, SCREEN_PALETTE);
  const edge = svg.match(/<path class="lad-box-edge" data-for="3"[^>]*\/>/);
  assert.ok(edge, "the box has its half line");
  const a = attrs(edge[0]);
  assert.equal(a["data-half"], "top");
  const ym = b.rect.y + b.rect.h / 2;
  // `M x1 ym V ...`: it starts at the midline and stays inside the rect
  const start = a["d"]!.match(/^M ([\d.]+) ([\d.]+) V ([\d.]+)/);
  assert.ok(start);
  assert.ok(
    Math.abs(Number(start[2]) - ym) < 0.006,
    `starts at ${start[2]}, middle ${ym}`,
  );
  assert.ok(
    Number(start[3]) < ym && Number(start[3]) > b.rect.y,
    "it runs up the side, inside the rect",
  );
  // the wire into the box ends at that same middle, so the half line takes its ink
  const into = [...svg.matchAll(/<polyline class="lad-wire[^>]*\/>/g)]
    .map((m) => attrs(m[0]))
    .find((w) =>
      w["points"]!.endsWith(`${b.rect.x.toFixed(1)},${ym.toFixed(1)}`),
    );
  assert.ok(into, "a wire ends at the box's in-port");
  assert.equal(a["stroke"], into["stroke"], "the half is the wire's colour");
});

test("a FALSE box under a NOT has its thick half on the lower half of a taller box", () => {
  const s = draw(not(1, leaf(2, words(12))), {
    leafWrap: WRAP,
    valuation: val([2, F]),
  });
  const b = boxOf(s, 2);
  const svg = sceneToSvg(s, SCREEN_PALETTE);
  const edge = svg.match(/<path class="lad-box-edge" data-for="2"[^>]*\/>/);
  assert.ok(edge);
  const a = attrs(edge[0]);
  assert.equal(a["data-half"], "bottom");
  const ym = b.rect.y + b.rect.h / 2;
  const start = a["d"]!.match(/^M ([\d.]+) ([\d.]+) V ([\d.]+)/);
  assert.ok(start && Math.abs(Number(start[2]) - ym) < 0.006);
  assert.ok(Number(start[3]) > ym, "it runs down from the middle");
});

test("the open connector into a taller TRUE box is tagged, ends at its middle, and is drawn open", () => {
  const body = and(1, [
    leaf(2, "the fee"),
    not(3, leaf(4, "x")),
    leaf(5, words(12)),
  ]);
  const vs = { leafWrap: WRAP, valuation: val([2, T], [4, T], [5, T]) };
  const wrapped = draw(body, vs);
  const b = boxOf(wrapped, 5);
  const unfed = wrapped.prims.filter((p) => p.kind === "wire" && p.unfed);
  assert.equal(unfed.length, 1, "exactly the one connector is tagged");
  const u = unfed[0]!;
  assert.ok(u.kind === "wire");
  assert.ok(Math.abs(u.path.at(-1)!.x - b.rect.x) < 1e-6);
  assert.ok(
    Math.abs(u.path.at(-1)!.y - (b.rect.y + b.rect.h / 2)) < 1e-6,
    "at the box's middle",
  );
  // the same rung unwrapped: the same wires in the same inks, and the same half line
  const plain = draw(body, { ...vs, leafWrap: undefined });
  for (const p of [SCREEN_PALETTE, DARK_PALETTE]) {
    const pieces = (sc: Scene) => {
      const svg = sceneToSvg(sc, p);
      const wires = [...svg.matchAll(/<polyline class="lad-wire[^>]*\/>/g)]
        .map((m) => attrs(m[0]))
        .map((a) => [a["stroke"], a["stroke-width"]]);
      const edge = attrs(
        svg.match(/<path class="lad-box-edge" data-for="5"[^>]*\/>/)![0],
      );
      return {
        wires,
        half: [edge["stroke"], edge["stroke-width"], edge["data-half"]],
      };
    };
    assert.deepEqual(pieces(wrapped), pieces(plain));
  }
  // …and the connector itself is the open wire, 1.1 wide
  const svg = sceneToSvg(wrapped, SCREEN_PALETTE);
  const ym = (b.rect.y + b.rect.h / 2).toFixed(1);
  const into = [...svg.matchAll(/<polyline class="lad-wire[^>]*\/>/g)]
    .map((m) => attrs(m[0]))
    .find((w) => w["points"]!.endsWith(`${b.rect.x.toFixed(1)},${ym}`));
  assert.ok(into);
  assert.equal(into["stroke-width"], "1.1");
  assert.equal(into["stroke"], SCREEN_PALETTE.wireOpen);
});

test("a wrapped label moves as one piece when the picture is animated", () => {
  const s = draw(leaf(1, words(12)), { leafWrap: WRAP });
  const idx = flipIndex(s);
  const b = boxOf(s, 1);
  assert.deepEqual(
    [...idx.keys()].sort(),
    ["box:1", "label:1"],
    "one label key, not one per line",
  );
  assert.deepEqual(idx.get("label:1"), {
    x: b.rect.x + b.rect.w / 2,
    y: b.rect.y + b.rect.h / 2,
  });
});
