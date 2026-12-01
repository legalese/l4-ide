/**
 * `ViewSpec.leafWrap`: word-wrap the label of a LEAF box onto several lines (DESIGN §28).
 *
 * A statute's own words make long labels, a box is as wide as its label, and six such boxes
 * in a series draw a picture no laptop screen shows. The option is off unless a caller sets
 * it, and what this file defends is both halves of that sentence:
 *
 *   1. ON: a label wider than `maxTextWidth` breaks at its spaces into at most `maxLines`
 *      lines; no word is ever dropped; a label that will not fit takes `maxLines` lines and a
 *      wider box; one word wider than the cap stays whole. The box is taller by whole lines
 *      and the ports stay on its vertical centre, so a series still runs along one wire and a
 *      stack of rungs of unequal heights does not overlap. Widths and heights come from the
 *      injected `TextMetrics`, the same ones the box has always been sized with.
 *   2. OFF, or set and not reached: a label that fits, a cap nothing reaches, `maxLines` of 1,
 *      and the character grid all draw exactly what they drew before: no `leafWrap` key on a
 *      default ViewSpec, no `lines` or `pitch` key on a text.
 *
 * The widths here are `estimateMetrics`', a character count (7.84 px a character at 14 px),
 * which is exact for these tests and a sketch of a real font; `canvasMetrics` measures the
 * real one in a browser and the layout calls whichever it is given.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  layout,
  estimateMetrics,
  defaultViewSpec,
  monoMetrics,
  ASCII_GEOMETRY,
  PIXEL_GEOMETRY,
  sceneToAscii,
} from "../src/index.js";
import type {
  IRExpr,
  Scene,
  ScenePrim,
  ViewSpec,
  LeafWrap,
  TextMetrics,
  UBoolValue,
  NodeId,
} from "../src/index.js";

type Box = Extract<ScenePrim, { kind: "box" }>;
type Text = Extract<ScenePrim, { kind: "text" }>;
type Wire = Extract<ScenePrim, { kind: "wire" }>;
type Curve = Extract<ScenePrim, { kind: "curve" }>;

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
const or = (id: number, args: IRExpr[]): IRExpr => ({ $type: "Or", id, args });
const not = (id: number, negand: IRExpr): IRExpr => ({
  $type: "Not",
  id,
  negand,
});
const inert = (id: number, text: string): IRExpr => ({
  $type: "InertE",
  context: "InertAnd",
  id,
  text,
});
const T = "TrueV" as UBoolValue;
const val = (...e: [NodeId, UBoolValue][]) => new Map<NodeId, UBoolValue>(e);

const FONT = 14;
const CH = FONT * 0.56; // estimateMetrics: one character
const LINE_H = FONT * 1.4;
const { PAD_X, PAD_Y, GAP_PARALLEL } = PIXEL_GEOMETRY;
const W = (s: string) => estimateMetrics.width(s, FONT);

/** `n` words of six characters: `word00 word01 ...` */
const words = (n: number, from = 0): string =>
  Array.from(
    { length: n },
    (_, i) => `word${String(i + from).padStart(2, "0")}`,
  ).join(" ");

const draw = (
  body: IRExpr,
  vs: Partial<ViewSpec> = {},
  tm: TextMetrics = estimateMetrics,
): Scene =>
  layout({ id: 0, name: "f", params: [], body }, defaultViewSpec(vs), tm);
const wrap = (maxTextWidth: number, maxLines: number): LeafWrap => ({
  maxTextWidth,
  maxLines,
});
const boxes = (s: Scene) =>
  s.prims.filter((p): p is Box => p.kind === "box" && p.role === "leaf");
const texts = (s: Scene) => s.prims.filter((p): p is Text => p.kind === "text");
const wires = (s: Scene) => s.prims.filter((p): p is Wire => p.kind === "wire");
const curves = (s: Scene) =>
  s.prims.filter((p): p is Curve => p.kind === "curve");
const label = (s: Scene, id: number): Text => {
  const t = texts(s).find((q) => q.id === id && q.tag === undefined);
  assert.ok(t, `label of ${id}`);
  return t;
};
const box = (s: Scene, id: number): Box => {
  const b = boxes(s).find((q) => q.id === id);
  assert.ok(b, `box ${id}`);
  return b;
};
const cy = (b: Box) => b.rect.y + b.rect.h / 2;
const near = (a: number, b: number, msg?: string) =>
  assert.ok(Math.abs(a - b) < 1e-6, msg ?? `${a} is not ${b}`);

/* ------------------------------------------------------------ the breaking */

test("a long label breaks at its spaces into lines within maxTextWidth and maxLines", () => {
  const text = words(12); // 12 words of six characters: 650 px on one line
  const s = draw(leaf(1, text), { leafWrap: wrap(220, 4) });
  const t = label(s, 1);
  assert.equal(t.text, text, "the whole label stays in `text`");
  assert.ok(t.lines && t.lines.length >= 2 && t.lines.length <= 4);
  assert.equal(t.lines.join(" "), text, "the lines, joined, are the label");
  for (const l of t.lines) assert.ok(W(l) <= 220, `"${l}" is within 220`);
  assert.equal(t.pitch, LINE_H);
  // three lines of four words: the fewest that fit the cap, as even as the words allow
  assert.deepEqual(t.lines, [words(4), words(4, 4), words(4, 8)]);
  const b = box(s, 1);
  near(b.rect.w, W(words(4)) + 2 * PAD_X, "box = widest line + padding");
  near(b.rect.h, 3 * LINE_H + 2 * PAD_Y, "box is three lines tall");
  near(t.at.x, b.rect.x + b.rect.w / 2, "the block is centred across the box");
  near(t.at.y, cy(b), "and down it");
});

test("the fewest lines that fit are used, and they are even", () => {
  // 7 words of six characters: 7 * 47.04 + 6 * 7.84 = 376 px. Under a 220 cap two lines do
  // (4 + 3 words), so a third is not used even though maxLines allows it.
  const s = draw(leaf(1, words(7)), { leafWrap: wrap(220, 5) });
  assert.deepEqual(label(s, 1).lines, [words(4), words(3, 4)]);
  // five words of unequal length: the line count is the least, and the widest line the
  // narrowest of any split into that many (the brute-force check below does this at scale)
  const t = label(
    draw(leaf(1, "aa bbbbbbbbbbbbbbbbbbbb cc dd eeeeeeeeee"), {
      leafWrap: wrap(160, 4),
    }),
    1,
  );
  assert.equal(t.lines!.join(" "), "aa bbbbbbbbbbbbbbbbbbbb cc dd eeeeeeeeee");
});

test("a label that needs more than maxLines takes maxLines, wider than the cap, and loses no word", () => {
  const text = words(12);
  const s = draw(leaf(1, text), { leafWrap: wrap(100, 3) });
  const t = label(s, 1);
  assert.equal(t.lines!.length, 3, "exactly maxLines lines");
  assert.equal(t.lines!.join(" "), text, "no word dropped");
  assert.ok(!t.lines!.some((l) => l.includes("…") || l.includes("...")));
  const widest = Math.max(...t.lines!.map(W));
  assert.ok(
    widest > 100,
    "the lines are wider than the cap: it could not hold",
  );
  assert.deepEqual(
    t.lines,
    [words(4), words(4, 4), words(4, 8)],
    "and as narrow as three lines of these words can be",
  );
  near(box(s, 1).rect.w, widest + 2 * PAD_X, "the box is as wide as that line");
});

test("one word wider than the cap is never split, and the box is at least as wide as it", () => {
  const long = "x".repeat(60); // 470 px
  const text = `see ${long} for the meaning of the term`;
  const s = draw(leaf(1, text), { leafWrap: wrap(150, 4) });
  const t = label(s, 1);
  assert.ok(t.lines!.includes(long), "the word is whole on its own line");
  assert.equal(t.lines!.join(" "), text);
  assert.ok(t.lines!.length <= 4);
  near(box(s, 1).rect.w, W(long) + 2 * PAD_X);
  // the word may share a line with others, and the box is then wider than the word alone:
  // 100 px of cap, two lines
  const crowded = `${words(5)} ${long} ${words(5, 5)}`;
  const c = draw(leaf(1, crowded), { leafWrap: wrap(100, 2) });
  const cl = label(c, 1).lines!;
  assert.equal(cl.length, 2);
  assert.ok(
    cl.some((l) => l.includes(long)),
    "the word is whole",
  );
  assert.equal(cl.join(" "), crowded);
  assert.ok(
    box(c, 1).rect.w >= W(long) + 2 * PAD_X - 1e-6,
    "at least as wide as the word",
  );
  assert.ok(
    box(c, 1).rect.w > W(long) + 2 * PAD_X + 1,
    "and here wider, for it shares a line",
  );
  // one word, however long, has nowhere to break: drawn as it always was
  const one = draw(leaf(1, long), { leafWrap: wrap(150, 4) });
  assert.equal(label(one, 1).lines, undefined);
  near(box(one, 1).rect.w, W(long) + 2 * PAD_X);
  near(box(one, 1).rect.h, LINE_H + 2 * PAD_Y);
});

test("a no-break space is not a break point, and runs of other white space are one space", () => {
  const nb = "section\u00a011A";
  // a cap that, with an ordinary space, would end a line at "section"
  const text = `the claim under ${nb} is made in civil proceedings`;
  for (const cap of [90, 110, 130, 150, 180]) {
    const ls = label(draw(leaf(1, text), { leafWrap: wrap(cap, 6) }), 1).lines!;
    assert.ok(ls, `cap ${cap}`);
    assert.ok(
      ls.some((l) => l.includes(nb)),
      `section and 11A stay together at ${cap}: ${JSON.stringify(ls)}`,
    );
    assert.equal(ls.join(" "), text, "the no-break space survives");
  }
  // tabs, newlines and runs of spaces are breaks, and are made one space
  const t = label(
    draw(leaf(1, "aaa  bbb\tccc\nddd   eee " + words(8)), {
      leafWrap: wrap(100, 5),
    }),
    1,
  );
  assert.equal(t.lines!.join(" "), "aaa bbb ccc ddd eee " + words(8));
});

test("a label that fits is exactly what it was", () => {
  const text = words(3); // 163 px
  const plain = draw(leaf(1, text));
  const set = draw(leaf(1, text), { leafWrap: wrap(163.5, 4) });
  assert.deepEqual(set, plain);
  // exactly at the cap is not wider than it
  assert.deepEqual(draw(leaf(1, text), { leafWrap: wrap(W(text), 4) }), plain);
  // and one pixel under is
  assert.ok(
    label(draw(leaf(1, text), { leafWrap: wrap(W(text) - 1, 4) }), 1).lines,
  );
});

test("every label keeps every word, under any cap and line count, and two metrics", () => {
  // a proportional font in miniature: narrow i and l, wide m and w, a space a third of an em
  const prop: TextMetrics = {
    width: (t, s) =>
      [...t].reduce(
        (a, c) =>
          a +
          s *
            (c === " "
              ? 0.3
              : "il.,".includes(c)
                ? 0.3
                : "mw".includes(c)
                  ? 0.85
                  : 0.55),
        0,
      ),
    lineHeight: (s) => s * 1.3,
  };
  let seed = 11;
  const rnd = () =>
    (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 2 ** 32;
  const vocab = [
    "the",
    "court",
    "i",
    "mild",
    "wholly",
    "or",
    "partly",
    "of",
    "online",
    "activity",
    "willing",
    "x".repeat(25),
  ];
  let wrapped = 0;
  for (let n = 0; n < 400; n++) {
    const text = Array.from(
      { length: 1 + Math.floor(rnd() * 30) },
      () => vocab[Math.floor(rnd() * vocab.length)]!,
    ).join(" ");
    const cap = 40 + Math.floor(rnd() * 400);
    const maxLines = 1 + Math.floor(rnd() * 5);
    for (const tm of [estimateMetrics, prop]) {
      const s = draw(leaf(1, text), { leafWrap: wrap(cap, maxLines) }, tm);
      const t = label(s, 1);
      const b = box(s, 1);
      assert.equal(t.text, text);
      const ls = t.lines ?? [text];
      assert.equal(ls.join(" "), text, `no word lost: ${text}`);
      assert.ok(ls.length <= Math.max(1, maxLines), "never more than maxLines");
      assert.ok(ls.every((l) => l.length > 0));
      const widest = Math.max(...ls.map((l) => tm.width(l, FONT)));
      near(b.rect.w, widest + 2 * PAD_X, "the box is its widest line");
      near(b.rect.h, tm.lineHeight(FONT) * ls.length + 2 * PAD_Y);
      if (t.lines) wrapped++;
      else
        assert.ok(
          maxLines < 2 || tm.width(text, FONT) <= cap || !/ /.test(text),
        );
    }
  }
  assert.ok(wrapped > 200, `the sweep wrapped ${wrapped} labels`);
});

test("the lines are the narrowest split into that many lines (brute force on small labels)", () => {
  // every way to cut `ws` into exactly n lines, and the widest line of the best
  const best = (ws: string[], n: number): number => {
    if (n === 1) return W(ws.join(" "));
    let b = Infinity;
    for (let i = 1; i <= ws.length - (n - 1); i++)
      b = Math.min(
        b,
        Math.max(W(ws.slice(0, i).join(" ")), best(ws.slice(i), n - 1)),
      );
    return b;
  };
  let seed = 5;
  const rnd = () =>
    (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 2 ** 32;
  let checked = 0;
  for (let n = 0; n < 300; n++) {
    const ws = Array.from({ length: 2 + Math.floor(rnd() * 8) }, () =>
      "a".repeat(1 + Math.floor(rnd() * 14)),
    );
    const cap = 30 + Math.floor(rnd() * 260);
    const maxLines = 2 + Math.floor(rnd() * 3);
    const text = ws.join(" ");
    if (W(text) <= cap) continue;
    // the fewest lines under the cap, or maxLines when none fit
    let want = 2;
    while (want < maxLines && best(ws, Math.min(want, ws.length)) > cap) want++;
    want = Math.min(want, ws.length);
    const t = label(draw(leaf(1, text), { leafWrap: wrap(cap, maxLines) }), 1);
    const got = t.lines!;
    near(
      Math.max(...got.map(W)),
      best(ws, want),
      `widest line of ${text} at ${cap}/${maxLines}`,
    );
    if (best(ws, want) <= cap)
      assert.equal(got.length, want, "the fewest lines that fit");
    checked++;
  }
  assert.ok(checked > 150, `checked ${checked}`);
});

test("a very long label costs a number of width calls about linear in its words", () => {
  // 1,000 words. Measuring every run of words, which this did first, is one call for each
  // of the half a million runs of this label.
  const text = Array.from({ length: 1000 }, (_, i) => `w${i % 97}x`).join(" ");
  for (const w of [
    wrap(220, 4),
    wrap(220, Infinity),
    wrap(0, Infinity),
    wrap(1e5, 4),
  ]) {
    let calls = 0;
    const tm: TextMetrics = {
      width: (t, s) => {
        calls++;
        return estimateMetrics.width(t, s);
      },
      lineHeight: estimateMetrics.lineHeight,
    };
    const t = label(draw(leaf(1, text), { leafWrap: w }, tm), 1);
    assert.equal((t.lines ?? [text]).join(" "), text, JSON.stringify(w));
    assert.ok(
      calls < 30 * 1000,
      `${calls} width calls for ${JSON.stringify(w)}`,
    );
  }
});

test("degenerate options draw what they always drew", () => {
  const body = leaf(1, words(12));
  const plain = draw(body);
  for (const w of [
    wrap(100, 1),
    wrap(100, 0),
    wrap(100, -3),
    wrap(100, NaN),
    wrap(NaN, 4),
  ])
    assert.deepEqual(draw(body, { leafWrap: w }), plain, JSON.stringify(w));
  // a fractional line count is read down
  assert.equal(
    label(draw(body, { leafWrap: wrap(100, 2.9) }), 1).lines!.length,
    2,
  );
});

test("a huge or infinite maxLines, and a cap of zero or below, end, and lose no word", () => {
  const long = words(12);
  for (const text of [
    "a b",
    "see xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx for more",
    long,
  ])
    for (const w of [
      wrap(50, Infinity),
      wrap(50, 1e9),
      wrap(0, Infinity),
      wrap(0, 1e9),
      wrap(-5, Infinity),
      wrap(-1e9, 6),
      wrap(0, 4),
    ]) {
      const t = label(draw(leaf(1, text), { leafWrap: w }), 1);
      const ls = t.lines ?? [text];
      assert.equal(ls.join(" "), text, `${text} under ${JSON.stringify(w)}`);
      assert.ok(
        ls.length <= text.split(" ").length,
        "never more lines than words",
      );
    }
  // a cap nothing can meet puts one word on each line, when the lines allow it
  assert.deepEqual(
    label(draw(leaf(1, "a b c"), { leafWrap: wrap(0, Infinity) }), 1).lines,
    ["a", "b", "c"],
  );
  assert.deepEqual(
    label(draw(leaf(1, "a b c"), { leafWrap: wrap(-5, 2) }), 1).lines?.length,
    2,
  );
});

/* --------------------------------------------------- the box, and its places */

test("a taller box in a series sits on the same wire as its neighbours, whose size is unchanged", () => {
  const s = draw(
    and(1, [leaf(2, "the fee"), leaf(3, words(12)), leaf(4, "was paid")]),
    { leafWrap: wrap(220, 4), valuation: val([2, T], [3, T], [4, T]) },
  );
  const [a, b, c] = [box(s, 2), box(s, 3), box(s, 4)];
  near(a.rect.h, LINE_H + 2 * PAD_Y, "a short box keeps its one-line height");
  near(c.rect.h, LINE_H + 2 * PAD_Y);
  near(b.rect.h, 3 * LINE_H + 2 * PAD_Y);
  near(cy(a), cy(b), "centred on one axis");
  near(cy(b), cy(c));
  // the two connectors are straight and level, and meet the boxes at their middles
  const conn = wires(s).filter((w) => w.role === "rung");
  const between = (from: Box, to: Box) =>
    conn.find(
      (w) =>
        Math.abs(w.path[0]!.x - (from.rect.x + from.rect.w)) < 1e-6 &&
        Math.abs(w.path.at(-1)!.x - to.rect.x) < 1e-6,
    );
  for (const [from, to] of [
    [a, b],
    [b, c],
  ] as const) {
    const w = between(from, to);
    assert.ok(w, "a connector between the two boxes");
    near(w.path[0]!.y, cy(from));
    near(w.path.at(-1)!.y, cy(to));
    near(w.path[0]!.y, w.path.at(-1)!.y, "level");
  }
  // the scene is as tall as the tallest box and its margins
  near(s.size.h, 2 * PIXEL_GEOMETRY.MARGIN + b.rect.h);
});

test("a parallel group stacks boxes of unequal heights without overlap", () => {
  const s = draw(
    or(1, [
      leaf(2, "short"),
      leaf(3, words(12)),
      leaf(4, words(7)),
      leaf(5, "also short"),
      leaf(6, words(20)),
    ]),
    { leafWrap: wrap(200, 4) },
  );
  const bs = boxes(s).sort((p, q) => p.rect.y - q.rect.y);
  assert.equal(bs.length, 5);
  assert.deepEqual(
    bs.map((b) => b.id),
    [2, 3, 4, 5, 6],
    "in source order, top to bottom",
  );
  for (let i = 1; i < bs.length; i++) {
    const gap = bs[i]!.rect.y - (bs[i - 1]!.rect.y + bs[i - 1]!.rect.h);
    assert.ok(
      gap >= GAP_PARALLEL - 1e-6,
      `rung ${i} is ${gap} below the one above`,
    );
  }
  assert.ok(
    new Set(bs.map((b) => b.rect.h.toFixed(1))).size >= 3,
    "unequal heights",
  );
  // each branch's fan reaches its box at the box's own middle, on both sides
  for (const b of bs) {
    const inn = curves(s).find(
      (c) =>
        Math.abs(c.to.x - b.rect.x) < 1e-6 && Math.abs(c.to.y - cy(b)) < 1e-6,
    );
    const out = curves(s).find(
      (c) =>
        Math.abs(c.from.x - (b.rect.x + b.rect.w)) < 1e-6 &&
        Math.abs(c.from.y - cy(b)) < 1e-6,
    );
    assert.ok(inn && out, `box ${b.id} has its two fan curves at its middle`);
  }
  // and the whole stack is inside the picture
  const last = bs.at(-1)!;
  assert.ok(
    last.rect.y + last.rect.h <= s.size.h - PIXEL_GEOMETRY.MARGIN + 1e-6,
  );
});

test("a NOT round a wrapped box keeps its circle on the box's middle", () => {
  const s = draw(not(1, leaf(2, words(12))), {
    leafWrap: wrap(220, 4),
    valuation: val([2, T]),
  });
  const b = box(s, 2);
  assert.equal(b.negated, true);
  assert.ok(b.rect.h > 2 * (LINE_H + 2 * PAD_Y) - 1, "a tall box");
  const g = s.prims.find((p) => p.kind === "glyph" && p.role === "inverter");
  assert.ok(g && g.kind === "glyph");
  near(g.at.y, cy(b), "the circle is on the box's middle");
  const w = wires(s).filter((q) => q.role === "rung");
  for (const q of w)
    for (const p of q.path) near(p.y, cy(b), "every wire is level with it");
  // the small NOT label stays above the box's top edge, whatever its height
  const n = texts(s).find((q) => q.text === "NOT");
  assert.ok(n && n.at.y < b.rect.y);
});

test("a NOT frame round a group holding a wrapped box encloses it", () => {
  const s = draw(not(1, and(2, [leaf(3, "x"), leaf(4, words(12))])), {
    leafWrap: wrap(220, 4),
  });
  const f = s.prims.find((p) => p.kind === "frame");
  assert.ok(f && f.kind === "frame");
  for (const b of boxes(s)) {
    assert.ok(
      b.rect.y >= f.rect.y && b.rect.y + b.rect.h <= f.rect.y + f.rect.h,
    );
    assert.ok(
      b.rect.x >= f.rect.x && b.rect.x + b.rect.w <= f.rect.x + f.rect.w,
    );
  }
});

test("a ghost box, in a wrapped label's place, still carries its tag above its top edge", () => {
  const s = draw(leaf(1, words(12)), {
    leafWrap: wrap(220, 4),
    states: new Map([[1, "eliminable" as const]]),
  });
  const b = box(s, 1);
  const tag = texts(s).find((q) => q.tag === "otiose");
  assert.ok(tag && tag.at.y < b.rect.y);
  assert.ok(label(s, 1).lines);
});

test("only a leaf wraps: a fold's placeholder, the decision's own box and a connective draw as before", () => {
  const long = words(14);
  const body = and(1, [
    and(2, [inert(3, long), leaf(4, "a"), leaf(5, "b")]), // folded: its label is the leading inert
    inert(6, long),
    leaf(7, "c"),
  ]);
  const base = { foldSet: new Set([2]), headAsSink: true };
  const plain = layout(
    { id: 0, name: long, params: [], body },
    defaultViewSpec(base),
    estimateMetrics,
  );
  const set = layout(
    { id: 0, name: long, params: [], body },
    defaultViewSpec({ ...base, leafWrap: wrap(120, 3) }),
    estimateMetrics,
  );
  assert.deepEqual(set, plain, "nothing here is a wrappable leaf label");
  assert.ok(
    set.prims.some((p) => p.kind === "box" && p.role === "placeholder"),
  );
  assert.ok(set.prims.some((p) => p.kind === "box" && p.role === "head"));
});

test("with the series running down the page, wrapped boxes still do not overlap", () => {
  const s = draw(
    and(1, [leaf(2, words(12)), leaf(3, words(9)), leaf(4, "x")]),
    {
      leafWrap: wrap(200, 4),
      orient: "TB",
    },
  );
  const bs = boxes(s);
  assert.equal(bs.length, 3);
  for (let i = 0; i < bs.length; i++)
    for (let j = i + 1; j < bs.length; j++) {
      const [p, q] = [bs[i]!.rect, bs[j]!.rect];
      assert.ok(
        p.x + p.w <= q.x ||
          q.x + q.w <= p.x ||
          p.y + p.h <= q.y ||
          q.y + q.h <= p.y,
        `boxes ${bs[i]!.id} and ${bs[j]!.id} overlap`,
      );
    }
});

/* ------------------------------------------- the option leaves everything else */

test("a default ViewSpec has no leafWrap key, and no scene without the option has a lines or pitch key", () => {
  assert.equal("leafWrap" in defaultViewSpec(), false);
  assert.deepEqual(Object.keys(defaultViewSpec()).sort(), [
    "connectiveStyle",
    "defaults",
    "foldSet",
    "grounding",
    "headAsSink",
    "orient",
    "provenance",
    "respectDefaults",
    "scale",
    "showCurrent",
    "states",
    "theme",
    "valuation",
  ]);
  assert.deepEqual(
    defaultViewSpec({ leafWrap: wrap(200, 3) }).leafWrap,
    wrap(200, 3),
  );
  const s = draw(and(1, [leaf(2, words(30)), leaf(3, "x")]));
  for (const t of texts(s)) {
    assert.equal("lines" in t, false);
    assert.equal("pitch" in t, false);
  }
});

test("the character grid ignores the option", () => {
  const body = and(1, [
    leaf(2, words(12)),
    or(3, [leaf(4, words(9)), leaf(5, "x")]),
  ]);
  const mk = (leafWrap?: LeafWrap) =>
    layout(
      { id: 0, name: "f", params: [], body },
      defaultViewSpec({
        connectiveStyle: "on-wire",
        ...(leafWrap ? { leafWrap } : {}),
      }),
      monoMetrics(),
      ASCII_GEOMETRY,
    );
  const plain = mk();
  const set = mk(wrap(20, 3));
  assert.deepEqual(set, plain);
  assert.equal(sceneToAscii(set), sceneToAscii(plain));
  assert.equal(ASCII_GEOMETRY.LEAF_WRAP, false);
  // the same view in pixels does wrap, so the test above is not vacuous
  assert.ok(texts(draw(body, { leafWrap: wrap(160, 3) })).some((t) => t.lines));
});
