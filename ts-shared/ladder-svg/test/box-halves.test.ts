/**
 * The thick line on one HALF of a leaf box, in the weight look (the default on every
 * palette but ink): `BoxState` in `src/svg.ts`, DESIGN §6.
 *
 * Meng's tweak of 2026-11-28, ruled the same day with the other half BARE: a TRUE leaf with
 * no NOT immediately round it draws a thick line along the TOP half of its border; a FALSE
 * leaf with a NOT immediately round it draws one along the BOTTOM half; a leaf that blocks
 * current (FALSE, or TRUE under a NOT) draws no thick line, bare or fine-dotted when
 * presumed, in its own ink; UNKNOWN keeps its thin border; and the other half has no line
 * at all. The wire from a negated FALSE leaf to its NOT's bubble is drawn lit, at a lit
 * wire's width and in the box's own `dead` ink, so the current reaches the bubble and keeps
 * going.
 *
 * One assertion per state per palette (light and dark), then the geometry, the thin half
 * being gone, the outline look, the ink palette, the click target and the wire.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  sceneToSvg,
  SCREEN_PALETTE,
  INK_PALETTE,
  DARK_PALETTE,
} from "../src/index.js";
import type { Palette, BoxState } from "../src/index.js";
import { layout, defaultViewSpec, estimateMetrics } from "@repo/ladder-core";
import type { Scene, ScenePrim, State, Flow } from "@repo/ladder-core";

const WEIGHT_THEMES: readonly (readonly [string, Palette])[] = [
  ["screen", SCREEN_PALETTE],
  ["dark", DARK_PALETTE],
];

const RECT = { x: 10, y: 20, w: 100, h: 30 };
const MID = RECT.y + RECT.h / 2;
type BoxPrim = Extract<ScenePrim, { kind: "box" }>;
const scene = (...prims: ScenePrim[]): Scene => ({
  size: { w: 400, h: 200 },
  prims,
});
const box = (state: State, extra: Partial<BoxPrim> = {}): ScenePrim => ({
  kind: "box",
  id: 1,
  rect: RECT,
  role: "leaf",
  state,
  act: { t: "value", id: 1 },
  ...extra,
});
const draw = (p: ScenePrim, pal: Palette, boxState?: BoxState) =>
  sceneToSvg(scene(p), pal, boxState ? { boxState } : {});

const attrs = (tag: string): Record<string, string> =>
  Object.fromEntries(
    [...tag.matchAll(/ ([\w-]+)="([^"]*)"/g)].map((a) => [a[1]!, a[2]!]),
  );
const rectOf = (svg: string) => {
  const m = /<rect data-fnid="1"[^>]*\/>/.exec(svg);
  assert.ok(m, `no box rect in ${svg}`);
  return attrs(m[0]);
};
/** The half lines a box draws beside its rect, by which half they cover. */
const edgesOf = (svg: string) => {
  const out: Record<string, Record<string, string>> = {};
  for (const m of svg.matchAll(/<path class="lad-box-edge"[^>]*\/>/g)) {
    const a = attrs(m[0]);
    assert.ok(!(a["data-half"]! in out), `two ${a["data-half"]} paths`);
    out[a["data-half"]!] = a;
  }
  return out;
};
/** The end points of an absolute M/V/H/A path, as the renderer writes it, and its arc radius. */
const outline = (d: string) => {
  const t = d.split(" ");
  const pts: { x: number; y: number }[] = [];
  let [x, y, rr] = [NaN, NaN, NaN];
  for (let i = 0; i < t.length; ) {
    const c = t[i++]!;
    if (c === "M") (x = +t[i++]!), (y = +t[i++]!);
    else if (c === "V") y = +t[i++]!;
    else if (c === "H") x = +t[i++]!;
    else if (c === "A") (rr = +t[i]!), (i += 5), (x = +t[i++]!), (y = +t[i++]!);
    else assert.fail(`unexpected path command ${c} in ${d}`);
    pts.push({ x, y });
  }
  return { pts, rr };
};

const litWireWidth = (): number =>
  Number(
    /stroke-width="([\d.]+)"/.exec(
      sceneToSvg(
        scene({
          kind: "wire",
          path: [
            { x: 0, y: 5 },
            { x: 50, y: 5 },
          ],
          role: "rung",
          state: "live",
          flow: "closed",
        }),
      ),
    )![1],
  );
const thinBorder = (): number =>
  Number(rectOf(sceneToSvg(scene(box("inert"))))["stroke-width"]);

const inkOf = (s: State, pal: Palette) =>
  ({ live: pal.live, dead: pal.dead, inert: pal.inert, eliminable: pal.ghost })[
    s
  ];

/** The conditions the tweak speaks of: which half is thick, if any. */
const CASES: readonly {
  name: string;
  state: State;
  negated: boolean;
  thick: "top" | "bottom" | null;
}[] = [
  { name: "TRUE", state: "live", negated: false, thick: "top" },
  { name: "FALSE", state: "dead", negated: false, thick: null },
  { name: "NOT(FALSE)", state: "dead", negated: true, thick: "bottom" },
  { name: "NOT(TRUE)", state: "live", negated: true, thick: null },
];
const leaf = (c: (typeof CASES)[number], extra: Partial<BoxPrim> = {}) =>
  box(c.state, { ...(c.negated ? { negated: true as const } : {}), ...extra });

/* ------------------------------------------------------- one assertion per state */

for (const [name, pal] of WEIGHT_THEMES) {
  for (const c of CASES) {
    test(`${name}: ${c.name} ${c.thick ? `has a thick line on its ${c.thick} half only, and nothing on the other half` : "has no thick line: it is bare, or fine-dotted when presumed, in its own ink"}`, () => {
      const svg = draw(leaf(c), pal);
      const e = edgesOf(svg);
      const r = rectOf(svg);
      const wash = c.state === "live" ? pal.liveFill : pal.deadFill;
      assert.equal(r["fill"], wash, "the wash is the state's own, kept");
      assert.equal(r["stroke"], undefined, "the wash rect carries no stroke");
      if (!c.thick) {
        assert.deepEqual(Object.keys(e), [], "no border line at all");
        assert.ok(
          !svg.includes("<path"),
          "the box is one rect and nothing else",
        );
        return;
      }
      assert.deepEqual(Object.keys(e), [c.thick], "one half, the other bare");
      assert.equal(Number(e[c.thick]!["stroke-width"]), litWireWidth());
      assert.equal(e[c.thick]!["stroke"], inkOf(c.state, pal));
    });
  }

  test(`${name}: UNKNOWN, with or without a NOT, is exactly the thin border it has always had`, () => {
    for (const negated of [false, true]) {
      const p = box("inert", negated ? { negated: true } : {});
      assert.equal(draw(p, pal), draw(p, pal, "outline"));
      assert.deepEqual(Object.keys(edgesOf(draw(p, pal))), []);
      const r = rectOf(draw(p, pal));
      assert.equal(Number(r["stroke-width"]), thinBorder());
      assert.equal(r["stroke"], pal.inert);
    }
  });

  test(`${name}: the dashed ghost is untouched, negated or not`, () => {
    for (const negated of [false, true]) {
      const p = box("eliminable", negated ? { negated: true } : {});
      assert.equal(draw(p, pal), draw(p, pal, "outline"));
    }
  });

  test(`${name}: a folded group keeps the thick line all round; the decision's own box is drawn as a leaf`, () => {
    for (const s of ["live", "dead", "inert"] as const) {
      const ph = rectOf(draw(box(s, { role: "placeholder" }), pal));
      if (s === "live")
        assert.equal(Number(ph["stroke-width"]), litWireWidth(), "all round");
      assert.deepEqual(
        Object.keys(edgesOf(draw(box(s, { role: "placeholder" }), pal))),
        [],
        `a folded ${s} group has no half line`,
      );
      // a head box is a leaf that is never negated and never clickable
      const noAct = { act: undefined };
      assert.equal(
        draw(box(s, { role: "head", ...noAct }), pal),
        draw(box(s, { role: "leaf", ...noAct }), pal),
        `head ${s}`,
      );
    }
    assert.deepEqual(
      Object.keys(edgesOf(draw(box("live", { role: "head" }), pal))),
      ["top"],
    );
  });

  test(`${name}: a presumed conducting leaf keeps its dots on the thick half`, () => {
    const k = litWireWidth() / thinBorder();
    for (const c of CASES.filter((x) => x.thick)) {
      const e = edgesOf(draw(leaf(c, { tentative: true }), pal));
      const [dash, gap] =
        e[c.thick!]!["stroke-dasharray"]!.split(" ").map(Number);
      assert.ok(Math.abs(dash! - 1.5 * k) < 0.06, `${c.name} dash ${dash}`);
      assert.ok(Math.abs(gap! - 3 * k) < 0.06, `${c.name} gap ${gap}`);
    }
  });

  test(`${name}: a presumed leaf that blocks keeps its fine dotted border, in its own ink`, () => {
    for (const c of CASES.filter((x) => !x.thick)) {
      const svg = draw(leaf(c, { tentative: true }), pal);
      const r = rectOf(svg);
      assert.deepEqual(Object.keys(edgesOf(svg)), [], c.name);
      assert.equal(r["stroke"], inkOf(c.state, pal), c.name);
      assert.equal(Number(r["stroke-width"]), thinBorder(), c.name);
      assert.equal(r["stroke-dasharray"], "1.5 3", c.name);
    }
    // presumed FALSE with no NOT is the plain-FALSE presumed box of the weight look
    const r = rectOf(draw(box("dead", { tentative: true }), pal));
    assert.equal(r["stroke"], pal.dead);
  });
}

/* ----------------------------------------------------------- the thin half is gone */

test("the thin half is gone: no half line is thin, whatever a caller passes, and the old option does nothing", () => {
  for (const [name, pal] of WEIGHT_THEMES)
    for (const c of CASES.filter((x) => x.thick)) {
      const svg = draw(leaf(c), pal);
      for (const e of Object.values(edgesOf(svg)))
        assert.equal(Number(e["stroke-width"]), litWireWidth(), name);
      // `boxHalves` was removed with the ruling: a caller still passing it gets the same bytes
      for (const stale of ["bare", "thin"])
        assert.equal(
          sceneToSvg(scene(leaf(c)), pal, { boxHalves: stale } as object),
          svg,
          `${name} ${c.name} ${stale}`,
        );
    }
});

/* ----------------------------------------------------------------------- geometry */

for (const [name, pal] of WEIGHT_THEMES)
  test(`${name}: each half starts and stops on the midline, is flush with the rect's edge, and the two halves share their end points`, () => {
    const sw = litWireWidth();
    const ends: Record<string, string> = {};
    for (const c of CASES.filter((x) => x.thick)) {
      const e = edgesOf(draw(leaf(c), pal));
      const { pts, rr } = outline(e[c.thick!]!["d"]!);
      const isTop = c.thick === "top";
      assert.equal(pts[0]!.y, MID, c.name);
      assert.equal(pts[pts.length - 1]!.y, MID, c.name);
      for (const p of pts)
        assert.ok(isTop ? p.y <= MID : p.y >= MID, `${c.name}: ${p.y}`);
      const xs = pts.map((p) => p.x);
      const ys = pts.map((p) => p.y);
      assert.ok(
        Math.abs(Math.min(...xs) - sw / 2 - RECT.x) < 0.006,
        "left edge",
      );
      assert.ok(
        Math.abs(Math.max(...xs) + sw / 2 - (RECT.x + RECT.w)) < 0.006,
        "right edge",
      );
      const far = isTop ? Math.min(...ys) - sw / 2 : Math.max(...ys) + sw / 2;
      assert.ok(
        Math.abs(far - (isTop ? RECT.y : RECT.y + RECT.h)) < 0.006,
        "top or bottom edge",
      );
      assert.ok(Math.abs(rr + sw / 2 - 7) < 0.006, "outer corner radius");
      assert.equal(e[c.thick!]!["stroke-linecap"], "butt");
      ends[c.thick!] = [pts[0], pts[pts.length - 1]]
        .map((p) => `${p!.x},${p!.y}`)
        .sort()
        .join(" ");
    }
    // a top half and a bottom half of the same box meet at the same two points: a TRUE and
    // a NOT(FALSE) leaf at one rect leave no gap and no overlap between them
    assert.equal(ends["top"], ends["bottom"], name);
  });

for (const [name, pal] of WEIGHT_THEMES)
  test(`${name}: a rect that is not 100 x 30, from a real layout, still starts and stops on the midline`, () => {
    const sc = layout(
      {
        id: 0,
        name: "f",
        params: [],
        body: {
          $type: "UBoolVar",
          id: 2,
          label: "a rather longer label than the others",
          atomId: "x",
        },
      },
      defaultViewSpec({ valuation: new Map([[2, "TrueV"]]) }),
      estimateMetrics,
    );
    const b = sc.prims.find((p) => p.kind === "box") as BoxPrim;
    const d = /data-half="top" d="([^"]*)"/.exec(sceneToSvg(sc, pal))![1]!;
    const { pts } = outline(d);
    const mid = (b.rect.y + b.rect.h / 2).toFixed(2);
    assert.equal(pts[0]!.y.toFixed(2), mid);
    assert.equal(pts[pts.length - 1]!.y.toFixed(2), mid);
  });

test("the wash rect is the whole box: the same x, y, width, height and radius as a FALSE box, so the click target and the corners are unchanged", () => {
  for (const [name, pal] of WEIGHT_THEMES) {
    const plain = rectOf(draw(box("dead"), pal));
    for (const c of CASES) {
      const r = rectOf(draw(leaf(c), pal));
      for (const k of ["x", "y", "width", "height", "rx"])
        assert.equal(r[k], plain[k], `${name} ${c.name} ${k}`);
    }
  }
});

/* -------------------------------------------------------------- the click target */

test("the filled rect stays the click target, first on its line; the line is inert", () => {
  for (const [name, pal] of WEIGHT_THEMES) {
    const svg = draw(leaf(CASES[0]!), pal);
    const lines = svg.split("\n");
    assert.equal(
      lines.length,
      draw(leaf(CASES[0]!), pal, "outline").split("\n").length,
      "a box is still one output line",
    );
    const line = lines.find((l) => l.includes('data-fnid="1"'))!;
    assert.ok(line.startsWith('<rect data-fnid="1"'), name);
    const r = rectOf(svg);
    assert.match(r["class"]!, /lad-clickable/);
    assert.equal(r["data-value"], "1");
    assert.ok(r["fill"] && r["fill"] !== "none");
    for (const e of Object.values(edgesOf(svg))) {
      assert.equal(e["pointer-events"], "none");
      assert.equal(e["fill"], "none");
      assert.equal(e["data-for"], "1");
      assert.ok(!("data-fnid" in e), "a line is not a node");
    }
  }
});

/* ------------------------------------------------- the outline look, and ink */

const MIXED: Scene = scene(
  box("live"),
  { ...(box("dead", { negated: true }) as BoxPrim), id: 2 } as ScenePrim,
  { ...(box("live", { negated: true }) as BoxPrim), id: 3 } as ScenePrim,
  { ...(box("dead") as BoxPrim), id: 4 } as ScenePrim,
  { ...(box("inert", { negated: true }) as BoxPrim), id: 5 } as ScenePrim,
  {
    kind: "wire",
    path: [
      { x: 110, y: MID },
      { x: 200, y: MID },
    ],
    role: "rung",
    state: "inert",
    flow: "open",
    onward: "closed",
  },
);
/** The scene as it was before the three fields (`negated`, `onward`, `leaf`) existed. */
const stripped = (sc: Scene): Scene =>
  JSON.parse(
    JSON.stringify(sc, (k, v) =>
      k === "negated" || k === "onward" || k === "leaf" ? undefined : v,
    ),
  );

test('{ boxState: "outline" } draws today\'s look on every palette: the scene fields change nothing', () => {
  for (const pal of [SCREEN_PALETTE, DARK_PALETTE, INK_PALETTE]) {
    const svg = sceneToSvg(MIXED, pal, { boxState: "outline" });
    assert.equal(
      svg,
      sceneToSvg(stripped(MIXED), pal, { boxState: "outline" }),
    );
    assert.ok(!svg.includes("lad-box-edge"));
  }
});

test("the weight look is the default on the light and dark palettes, with the halves in it", () => {
  for (const [, pal] of WEIGHT_THEMES) {
    const svg = sceneToSvg(MIXED, pal);
    assert.equal(svg, sceneToSvg(MIXED, pal, { boxState: "weight" }));
    assert.ok(svg.includes("lad-box-edge"));
  }
});

test("the ink theme keeps the outline look by default, by name or by palette, and still matches the committed fixture", () => {
  const fixture = JSON.parse(
    readFileSync(
      new URL("./fixtures/ink-before-box-weight.json", import.meta.url),
      "utf8",
    ),
  ) as { cases: { name: string; scene: Scene; svg: string }[] };
  assert.ok(fixture.cases.length >= 10);
  for (const c of fixture.cases) {
    assert.equal(sceneToSvg(c.scene, "ink"), c.svg, c.name);
    assert.equal(sceneToSvg(c.scene, INK_PALETTE), c.svg, c.name);
  }
  const svg = sceneToSvg(MIXED, "ink");
  assert.ok(!svg.includes("lad-box-edge"));
  assert.equal(svg, sceneToSvg(stripped(MIXED), "ink"));
});

test('a caller who asks the ink palette for the weight look explicitly gets the halves: they are part of "weight"', () => {
  const svg = sceneToSvg(MIXED, INK_PALETTE, { boxState: "weight" });
  assert.ok(svg.includes("lad-box-edge"));
});

test("a caller's own palette spread from ink is not the ink theme, so it draws the weight look with the halves", () => {
  const mine: Palette = { ...INK_PALETTE };
  assert.ok(sceneToSvg(MIXED, mine).includes("lad-box-edge"));
});

/* --------------------------------------------------------------------------- wire */

const wireScene = (flow: Flow | undefined, onward: Flow | undefined) =>
  scene({
    kind: "wire",
    path: [
      { x: 110, y: MID },
      { x: 200, y: MID },
    ],
    role: "rung",
    state: "inert",
    ...(flow ? { flow } : {}),
    ...(onward ? { onward } : {}),
  });
const wireWidth = (sc: Scene, pal: Palette, opts = {}) =>
  Number(/stroke-width="([\d.]+)"/.exec(sceneToSvg(sc, pal, opts))![1]);

for (const [name, pal] of WEIGHT_THEMES) {
  test(`${name}: the wire from a negated FALSE leaf to its bubble is drawn at a lit wire's width in the weight look, and open in the outline look`, () => {
    const sc = wireScene("open", "closed");
    assert.equal(wireWidth(sc, pal), litWireWidth());
    assert.equal(
      sceneToSvg(sc, pal, { boxState: "outline" }),
      sceneToSvg(wireScene("open", undefined), pal, { boxState: "outline" }),
      "the outline look draws it open, as before",
    );
    assert.ok(
      wireWidth(sc, pal, { boxState: "outline" }) < litWireWidth(),
      "thin",
    );
  });

  test(`${name}: the stronger of the two flows wins; a streamer onward lifts an open wire to a streamer`, () => {
    // NOT(TRUE): the leaf conducts to the bubble (closed) and the NOT passes nothing on
    assert.equal(
      sceneToSvg(wireScene("closed", "open"), pal),
      sceneToSvg(wireScene("closed", undefined), pal),
    );
    // leaf blocks, NOT conducts on local closure only
    assert.equal(
      sceneToSvg(wireScene("open", "streamer"), pal),
      sceneToSvg(wireScene("streamer", undefined), pal),
    );
    // nothing lit either side: unchanged
    assert.equal(
      sceneToSvg(wireScene("open", "open"), pal),
      sceneToSvg(wireScene("open", undefined), pal),
    );
    // current display off: no flow, no change
    assert.equal(
      sceneToSvg(wireScene(undefined, undefined), pal),
      sceneToSvg(wireScene(undefined, undefined), pal, { boxState: "outline" }),
    );
  });
}

test("the scene fields change only the negated box, its wire and the NOT circle the wire runs into: in a real layout every other line is the same bytes", () => {
  const a = { $type: "UBoolVar" as const, id: 2, label: "is a resident" };
  const b = { $type: "UBoolVar" as const, id: 4, label: "is on a watchlist" };
  const c = { $type: "UBoolVar" as const, id: 5, label: "pays the fee" };
  const sc = layout(
    {
      id: 0,
      name: "f",
      params: [],
      body: {
        $type: "And",
        id: 1,
        args: [a, { $type: "Not", id: 3, negand: b }, c],
      },
    },
    defaultViewSpec({
      showCurrent: true,
      valuation: new Map([
        [2, "TrueV"],
        [4, "FalseV"],
        [5, "TrueV"],
      ]),
    }),
    estimateMetrics,
  );
  const before = JSON.stringify(sc);
  const l = sceneToSvg(sc, "screen").split("\n");
  const base = sceneToSvg(stripped(sc), "screen").split("\n");
  assert.equal(l.length, base.length);
  let boxes = 0;
  let wires = 0;
  let circles = 0;
  l.forEach((line, i) => {
    if (line === base[i]) return;
    if (line.startsWith("<rect data-fnid=")) boxes++;
    else if (line.startsWith("<polyline")) wires++;
    else if (line.startsWith('<circle cx="')) circles++;
    else
      assert.fail(
        `line ${i} changed and is neither a box, a wire nor the NOT circle: ${line}`,
      );
  });
  assert.equal(boxes, 1, "the NOT(FALSE) leaf: bottom half instead of nothing");
  assert.equal(wires, 1, "its wire to the bubble, and no other");
  // The NOT circle is drawn in the colours of the wires it sits between (bubble-ink.test.ts),
  // and the wire into it is the one the scene fields change, so its fill changes with it.
  assert.equal(circles, 1, "the NOT circle, whose fill is that wire's stroke");
  assert.equal(
    JSON.stringify(sc),
    before,
    "a render-time choice: no scene is mutated",
  );
});

test("a leaf inside a negated group is not marked by layout, so it follows the plain-leaf rule", () => {
  const a = { $type: "UBoolVar" as const, id: 2, label: "a" };
  const b = { $type: "UBoolVar" as const, id: 3, label: "b" };
  const sc = layout(
    {
      id: 0,
      name: "f",
      params: [],
      body: {
        $type: "Not",
        id: 1,
        negand: { $type: "And", id: 4, args: [a, b] },
      },
    },
    defaultViewSpec({
      showCurrent: true,
      valuation: new Map([
        [2, "TrueV"],
        [3, "FalseV"],
      ]),
    }),
    estimateMetrics,
  );
  const svg = sceneToSvg(sc, "screen");
  // a is TRUE with no NOT immediately round it: top half. b is FALSE with none: no line.
  const halves = [...svg.matchAll(/data-for="(\d+)" data-half="(\w+)"/g)].map(
    (m) => [m[1], m[2]],
  );
  assert.deepEqual(halves, [["2", "top"]]);
});

/* ------------------------------------- the wire out of a NOT(FALSE) box is its border's ink */

const polylines = (svg: string) =>
  [...svg.matchAll(/<polyline[^>]*\/>/g)].map((m) => attrs(m[0]));
/** One negated leaf box (id 1) and the wire that leaves it for the bubble. */
const notLeaf = (
  state: State,
  flow: Flow,
  onward: Flow,
  extra: Partial<BoxPrim> = {},
) =>
  scene(box(state, { negated: true, ...extra }), {
    kind: "wire",
    path: [
      { x: 110, y: MID },
      { x: 200, y: MID },
    ],
    role: "rung",
    state: "inert",
    flow,
    onward,
    leaf: 1,
  });
const flowWire = (flow: Flow, pal: Palette) =>
  polylines(sceneToSvg(wireScene(flow, undefined), pal))[0]!;
const only = (svg: string) => {
  const w = polylines(svg);
  assert.equal(w.length, 1);
  return w[0]!;
};

for (const [name, pal] of WEIGHT_THEMES) {
  test(`${name}: the wire out of a NOT(FALSE) box is thick, in the box's own border ink (dead)`, () => {
    const w = only(sceneToSvg(notLeaf("dead", "open", "closed"), pal));
    assert.equal(w["stroke"], pal.dead);
    assert.equal(Number(w["stroke-width"]), litWireWidth());
    // and that is the ink of the thick half of the same box
    const half = edgesOf(sceneToSvg(notLeaf("dead", "open", "closed"), pal))[
      "bottom"
    ]!;
    assert.equal(w["stroke"], half["stroke"]);
    assert.equal(w["stroke-width"], half["stroke-width"]);
    assert.notEqual(
      w["stroke"],
      flowWire("closed", pal)["stroke"],
      "not the live wire's colour",
    );
  });

  test(`${name}: a presumed NOT(FALSE) box has the same wire`, () => {
    const w = only(
      sceneToSvg(notLeaf("dead", "open", "closed", { tentative: true }), pal),
    );
    assert.equal(w["stroke"], pal.dead);
    assert.equal(Number(w["stroke-width"]), litWireWidth());
  });

  test(`${name}: when the current has not arrived (a streamer), the wire is the dead ink at the streamer's width`, () => {
    const w = only(sceneToSvg(notLeaf("dead", "open", "streamer"), pal));
    assert.equal(w["stroke"], pal.dead);
    assert.equal(
      Number(w["stroke-width"]),
      Number(flowWire("streamer", pal)["stroke-width"]),
    );
  });

  test(`${name}: NOT(TRUE), NOT(UNKNOWN) and an unanswered box assumed false keep the wire they had`, () => {
    // NOT(TRUE): the leaf's own current arrives at the bubble; nothing is lifted
    assert.deepEqual(
      only(sceneToSvg(notLeaf("live", "closed", "open"), pal)),
      flowWire("closed", pal),
    );
    // NOT(UNKNOWN): nothing is lit on either side
    assert.deepEqual(
      only(sceneToSvg(notLeaf("inert", "open", "open"), pal)),
      flowWire("open", pal),
    );
    // an unanswered leaf the reader has assumed FALSE: the NOT conducts on that assumption,
    // so the wire is lifted, but the box does not say FALSE, so it is not in the dead ink
    const w = only(
      sceneToSvg(notLeaf("inert", "open", "closed", { tentative: true }), pal),
    );
    assert.deepEqual(w, flowWire("closed", pal));
    assert.notEqual(w["stroke"], pal.dead);
  });

  test(`${name}: the outline look draws the wire as it always did`, () => {
    const sc = notLeaf("dead", "open", "closed");
    assert.equal(
      sceneToSvg(sc, pal, { boxState: "outline" }),
      sceneToSvg(stripped(sc), pal, { boxState: "outline" }),
    );
  });
}

const realRung = (
  body: (ids: { a: unknown; b: unknown; c: unknown }) => unknown,
  extra: { presumed?: boolean } = {},
) => {
  const a = { $type: "UBoolVar" as const, id: 2, label: "is a resident" };
  const b = { $type: "UBoolVar" as const, id: 4, label: "is on a watchlist" };
  const c = { $type: "UBoolVar" as const, id: 5, label: "pays the fee" };
  return layout(
    { id: 0, name: "f", params: [], body: body({ a, b, c }) as never },
    defaultViewSpec({
      showCurrent: true,
      valuation: new Map([
        [2, "TrueV"],
        [4, "FalseV"],
        [5, "TrueV"],
      ]),
      ...(extra.presumed
        ? { provenance: new Map([[4, "default" as const]]) }
        : {}),
    }),
    estimateMetrics,
  );
};
const rung = ({ a, b, c }: { a: unknown; b: unknown; c: unknown }) => ({
  $type: "And",
  id: 1,
  args: [a, { $type: "Not", id: 3, negand: b }, c],
});

for (const [name, pal] of WEIGHT_THEMES) {
  test(`${name}: in a real layout exactly one wire is in the dead ink: the one out of the NOT(FALSE) box; the wire past the circle keeps the live wire's colour`, () => {
    for (const presumed of [false, true]) {
      const sc = realRung(rung, { presumed });
      const svg = sceneToSvg(sc, pal);
      const dead = polylines(svg).filter((w) => w["stroke"] === pal.dead);
      assert.equal(dead.length, 1, `presumed ${presumed}`);
      assert.equal(Number(dead[0]!["stroke-width"]), litWireWidth());
      // every other wire is what it is without the scene fields
      const base = polylines(sceneToSvg(stripped(sc), pal));
      const now = polylines(svg);
      assert.equal(now.length, base.length);
      assert.equal(
        now.filter((w, i) => JSON.stringify(w) !== JSON.stringify(base[i]))
          .length,
        1,
        "only the one wire out of the box differs",
      );
    }
  });

  test(`${name}: a NOT round a group draws no wire in the dead ink`, () => {
    const sc = realRung(({ a, b, c }) => ({
      $type: "Not",
      id: 1,
      negand: { $type: "And", id: 6, args: [a, b, c] },
    }));
    assert.ok(
      !polylines(sceneToSvg(sc, pal)).some((w) => w["stroke"] === pal.dead),
    );
  });
}
