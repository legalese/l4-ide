/**
 * The NOT circle in the weight look: its FILL is the stroke of the wire drawn INTO the circle
 * and its RING the stroke of the wire drawn OUT of it (Meng, 2026-11-28: "Fill in the
 * incoming wire's colour, Ring in the outgoing wire's. because surrounding = encapsulation =
 * function parens = ring; the inner colour represents the 'inner value' that gets
 * transformed").
 *
 * Every assertion about colour here is made against the strokes of the wires in the SAME
 * emitted SVG, found by where they end and start (a radius to the left and right of the
 * circle's centre), so a circle coloured by a different rule from the wires it sits between
 * would fail. A side with no wire drawn keeps today's colour, and the outline look and the ink
 * theme keep today's circle byte for byte.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  sceneToSvg,
  SCREEN_PALETTE,
  DARK_PALETTE,
  INK_PALETTE,
} from "../src/index.js";
import type { Palette } from "../src/index.js";
import { BUBBLE_R } from "../src/svg.js";
import {
  layout,
  defaultViewSpec,
  estimateMetrics,
  PIXEL_GEOMETRY,
} from "@repo/ladder-core";
import type {
  Scene,
  ScenePrim,
  Flow,
  IRExpr,
  NodeId,
  UBoolValue,
  ViewSpec,
} from "@repo/ladder-core";

const THEMES: readonly (readonly [string, Palette])[] = [
  ["screen", SCREEN_PALETTE],
  ["dark", DARK_PALETTE],
];
const R = 5; // the circle's radius, and how far its wires end and start from its centre

// `svg.ts` imports `@repo/ladder-core` for types only, so its BUBBLE_R is a copy of the
// layout's NOT_R; this is what keeps the two equal (a drift would leave every circle with no
// wire found beside it, so every fill and ring would silently fall back to today's colours).
test("BUBBLE_R is the layout's NOT_R, and the radius this file's other tests assume", () => {
  assert.equal(BUBBLE_R, PIXEL_GEOMETRY.NOT_R);
  assert.equal(R, PIXEL_GEOMETRY.NOT_R);
});
const OUTER = R + 1.5 / 2; // today's outer edge: radius plus half the 1.5 outline

const attrs = (tag: string): Record<string, string> =>
  Object.fromEntries(
    [...tag.matchAll(/ ([\w-]+)="([^"]*)"/g)].map((a) => [a[1]!, a[2]!]),
  );
/** The NOT circles of an SVG: today's (r 5) or the ring look (r 4.55), never the other circles. */
const circles = (svg: string) =>
  [
    ...svg.matchAll(
      /<circle cx="[\d.]+" cy="[\d.]+" r="(?:5|4\.55)" fill="[^"]*" stroke="[^"]*" stroke-width="[\d.]+"\/>/g,
    ),
  ].map((m) => {
    const a = attrs(m[0]);
    return {
      el: m[0],
      cx: Number(a["cx"]),
      cy: Number(a["cy"]),
      r: Number(a["r"]),
      fill: a["fill"]!,
      stroke: a["stroke"]!,
      sw: Number(a["stroke-width"]),
    };
  });
const drawnWires = (svg: string) =>
  [...svg.matchAll(/<polyline class="lad-wire[^>]*\/>/g)].map((m) => {
    const a = attrs(m[0]);
    const pts = a["points"]!.split(" ").map(
      (p) => p.split(",").map(Number) as [number, number],
    );
    return {
      stroke: a["stroke"]!,
      width: Number(a["stroke-width"]),
      first: pts[0]!,
      last: pts[pts.length - 1]!,
    };
  });
const near = (p: [number, number], x: number, y: number) =>
  Math.abs(p[0] - x) < 0.06 && Math.abs(p[1] - y) < 0.06;
/** The one circle, and the strokes of the wire drawn into it and the wire drawn out of it. */
const around = (svg: string) => {
  const cs = circles(svg);
  assert.equal(cs.length, 1, "one NOT circle");
  const c = cs[0]!;
  const ws = drawnWires(svg);
  const win = ws.filter((w) => near(w.last, c.cx - R, c.cy));
  const wout = ws.filter((w) => near(w.first, c.cx + R, c.cy));
  assert.equal(win.length, 1, "one wire into the circle");
  assert.equal(wout.length, 1, "one wire out of it");
  return { c, win: win[0]!, wout: wout[0]! };
};

/* --------------------------------------------------------- one circle, hand-built wires */

const MID = { x: 100, y: 50 };
const glyph = (value?: UBoolValue): ScenePrim => ({
  kind: "glyph",
  at: MID,
  role: "inverter",
  ...(value ? { value } : {}),
});
const wire = (
  path: { x: number; y: number }[],
  flow: Flow | undefined,
): ScenePrim => ({
  kind: "wire",
  path,
  role: "rung",
  state: "inert",
  ...(flow ? { flow } : {}),
});
const wIn = (flow: Flow | undefined) =>
  wire(
    [
      { x: 10, y: MID.y },
      { x: MID.x - R, y: MID.y },
    ],
    flow,
  );
const wOut = (flow: Flow | undefined) =>
  wire(
    [
      { x: MID.x + R, y: MID.y },
      { x: 200, y: MID.y },
    ],
    flow,
  );
const scene = (
  prims: ScenePrim[],
  flags: { complete?: boolean; provisional?: boolean } = {},
): Scene => ({ size: { w: 300, h: 100 }, prims, ...flags });
const todayFill = (pal: Palette, v?: UBoolValue) =>
  v === "TrueV"
    ? pal.inverterTrue
    : v === "FalseV"
      ? pal.inverterFalse
      : pal.inverterFill;
const todays = (pal: Palette, v?: UBoolValue) =>
  `<circle cx="100.0" cy="50.0" r="5" fill="${todayFill(pal, v)}" stroke="${pal.inverterStroke}" stroke-width="1.5"/>`;

for (const [name, pal] of THEMES) {
  const FLOWS: [Flow, Flow][] = [
    ["closed", "closed"],
    ["closed", "streamer"],
    ["streamer", "closed"],
    ["closed", "open"],
    ["open", "closed"],
    ["open", "open"],
  ];
  for (const flags of [
    { complete: true },
    { complete: true, provisional: true },
    {},
  ])
    test(`${name}: the fill is the stroke of the wire in and the ring the stroke of the wire out (${JSON.stringify(flags)})`, () => {
      for (const [fi, fo] of FLOWS) {
        const svg = sceneToSvg(
          scene([glyph("TrueV"), wIn(fi), wOut(fo)], flags),
          pal,
        );
        const { c, win, wout } = around(svg);
        assert.equal(c.fill, win.stroke, `${fi}/${fo}: fill is the wire in`);
        assert.equal(
          c.stroke,
          wout.stroke,
          `${fi}/${fo}: ring is the wire out`,
        );
      }
      // and against the palette's own fields, for the flags in play
      const made = flags.complete
        ? flags.provisional
          ? pal.wireMadeProvisional
          : pal.wireMade
        : pal.wireClosed;
      const svg = sceneToSvg(
        scene([glyph("TrueV"), wIn("closed"), wOut("closed")], flags),
        pal,
      );
      const { c } = around(svg);
      assert.equal(c.fill, made);
      assert.equal(c.stroke, made);
    });

  test(`${name}: the ring is 2.4 px, drawn inside today's outer edge: same centre, same outer radius`, () => {
    const svg = sceneToSvg(
      scene([glyph("TrueV"), wIn("closed"), wOut("closed")], {
        complete: true,
      }),
      pal,
    );
    const { c } = around(svg);
    assert.equal(c.sw, 2.4);
    assert.equal(c.cx, MID.x);
    assert.equal(c.cy, MID.y);
    assert.ok(
      Math.abs(c.r + c.sw / 2 - OUTER) < 0.006,
      `outer radius ${c.r + c.sw / 2}`,
    );
    // today's circle has the same outer edge, so nothing moves or grows
    const t = circles(sceneToSvg(scene([glyph("TrueV")]), pal))[0]!;
    assert.ok(Math.abs(t.r + t.sw / 2 - OUTER) < 0.006);
  });

  test(`${name}: a side with no wire drawn keeps today's colour for that part`, () => {
    for (const v of [undefined, "TrueV", "FalseV"] as const) {
      // only a wire in: today's value fill is replaced, the ring stays the usual outline ink
      const a = around0(
        sceneToSvg(scene([glyph(v), wIn("closed")], { complete: true }), pal),
      );
      assert.equal(a.fill, pal.wireMade, `${v}: fill is the wire in`);
      assert.equal(
        a.stroke,
        pal.inverterStroke,
        `${v}: ring keeps inverterStroke`,
      );
      // only a wire out: the fill stays the value fill
      const b = around0(
        sceneToSvg(scene([glyph(v), wOut("closed")], { complete: true }), pal),
      );
      assert.equal(b.fill, todayFill(pal, v), `${v}: fill keeps the value`);
      assert.equal(b.stroke, pal.wireMade, `${v}: ring is the wire out`);
    }
  });

  test(`${name}: no wire drawn on either side, or no flow on them: today's circle, byte for byte`, () => {
    for (const v of [undefined, "TrueV", "FalseV"] as const) {
      assert.ok(
        sceneToSvg(scene([glyph(v)]), pal).includes(todays(pal, v)),
        `${v}: no wires`,
      );
      assert.ok(
        sceneToSvg(
          scene([glyph(v), wIn(undefined), wOut(undefined)]),
          pal,
        ).includes(todays(pal, v)),
        `${v}: current display off`,
      );
      // wires that end or start somewhere else do not count
      const away = wire(
        [
          { x: 10, y: 50 },
          { x: MID.x - R - 1, y: MID.y },
        ],
        "closed",
      );
      assert.ok(
        sceneToSvg(scene([glyph(v), away]), pal).includes(todays(pal, v)),
        `${v}: stops short`,
      );
    }
  });

  test(`${name}: the outline look keeps today's circle whatever wires run to it`, () => {
    for (const v of [undefined, "TrueV", "FalseV"] as const) {
      const sc = scene([glyph(v), wIn("closed"), wOut("closed")], {
        complete: true,
      });
      assert.ok(
        sceneToSvg(sc, pal, { boxState: "outline" }).includes(todays(pal, v)),
        String(v),
      );
    }
  });
}

/** One NOT circle of any look, parsed. */
const around0 = (svg: string) => around0Of(svg);
const around0Of = (svg: string) => {
  const cs = circles(svg);
  assert.equal(cs.length, 1);
  return cs[0]!;
};

test("the ink theme keeps today's circle by default; asked for the weight look it takes its wires' colours", () => {
  const sc = scene([glyph("FalseV"), wIn("closed"), wOut("closed")], {
    complete: true,
  });
  assert.ok(
    sceneToSvg(sc, INK_PALETTE).includes(todays(INK_PALETTE, "FalseV")),
  );
  assert.ok(sceneToSvg(sc, "ink").includes(todays(INK_PALETTE, "FalseV")));
  const w = around(sceneToSvg(sc, INK_PALETTE, { boxState: "weight" }));
  assert.equal(w.c.fill, INK_PALETTE.wireMade);
  assert.equal(w.c.stroke, INK_PALETTE.wireMade);
});

/* ------------------------------------------------------------------- real layouts */

const leaf = (id: number): IRExpr => ({
  $type: "UBoolVar",
  id,
  label: `l${id}`,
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
const draw = (body: IRExpr, vs: Partial<ViewSpec>): Scene =>
  layout(
    { id: 0, name: "f", params: [], body },
    defaultViewSpec({ showCurrent: true, ...vs }),
    estimateMetrics,
  );
const T = "TrueV" as UBoolValue;
const F = "FalseV" as UBoolValue;
const val = (...e: [NodeId, UBoolValue][]) => new Map<NodeId, UBoolValue>(e);

for (const [name, pal] of THEMES) {
  const follows = (sc: Scene) => {
    const svg = sceneToSvg(sc, pal);
    const { c, win, wout } = around(svg);
    assert.equal(c.fill, win.stroke, "fill is the wire in");
    assert.equal(c.stroke, wout.stroke, "ring is the wire out");
    return { svg, c, win, wout };
  };

  test(`${name}: NOT(FALSE): fill is the false box's colour (the wire in), ring the live wire (the wire out)`, () => {
    const a = leaf(2);
    const r = follows(draw(not(1, a), { valuation: val([2, F]) }));
    assert.equal(r.c.fill, pal.dead);
    assert.equal(r.c.stroke, pal.wireMade);
  });

  test(`${name}: a presumed NOT(FALSE): the circuit rests on a presumption, so the ring is wireMadeProvisional and the fill is still the false box's colour`, () => {
    const a = leaf(2);
    // a REAL presumption: the value comes from `defaults` and its provenance is `default`
    // (a value supplied as an answer, `valuation`, is not one, whatever tag it carries)
    const sc = draw(not(1, a), {
      defaults: val([2, F]),
      provenance: new Map([[2, "default" as const]]),
    });
    assert.equal(sc.complete, true);
    assert.equal(sc.provisional, true, "the making rests on the presumption");
    assert.ok(
      sc.prims.some((q) => q.kind === "box" && q.id === 2 && q.tentative),
      "the leaf is drawn as a presumption",
    );
    const r = follows(sc);
    assert.equal(r.c.fill, pal.dead);
    assert.equal(r.c.stroke, pal.wireMadeProvisional);
    assert.notEqual(r.c.stroke, pal.wireMade);
  });

  test(`${name}: NOT(TRUE): the wire in is lit and the wire out is not, so the ring is the unlit wire's faint grey`, () => {
    const a = leaf(2);
    const r = follows(draw(not(1, a), { valuation: val([2, T]) }));
    assert.equal(
      r.c.fill,
      pal.wireClosed,
      "the lit wire in (the circuit is not made)",
    );
    assert.equal(r.c.stroke, pal.wireOpen, "the unlit wire out");
    assert.equal(r.wout.width < 3, true, "and it is the thin open wire");
  });

  test(`${name}: NOT(UNKNOWN): nothing is lit, so the fill and the ring are the open wire's`, () => {
    const a = leaf(2);
    const r = follows(draw(not(1, a), {}));
    assert.equal(r.c.fill, pal.wireOpen);
    assert.equal(r.c.stroke, pal.wireOpen);
  });

  test(`${name}: NOT(UNKNOWN) the reader has assumed false: the wire out is lit on that assumption, and the ring follows it`, () => {
    const a = leaf(2);
    const sc = draw(not(1, a), { grounding: "closed" });
    const r = follows(sc);
    assert.notEqual(r.c.stroke, pal.wireOpen, "the ring is a lit wire's");
    assert.equal(sc.provisional, true);
    assert.equal(r.c.stroke, pal.wireMadeProvisional);
  });

  test(`${name}: a made circuit and one that does not complete: the wires, and so the circle, change colour`, () => {
    const a = leaf(2),
      b = leaf(4),
      c = leaf(5);
    const made = follows(
      draw(and(1, [a, not(3, b), c]), {
        valuation: val([2, T], [4, F], [5, T]),
      }),
    );
    assert.equal(made.c.fill, pal.dead);
    assert.equal(made.c.stroke, pal.wireMade);
    const unmade = follows(
      draw(and(1, [leaf(12), not(13, leaf(14)), leaf(15)]), {
        valuation: val([12, T], [14, F], [15, F]),
      }),
    );
    assert.equal(unmade.c.fill, pal.dead);
    assert.equal(unmade.c.stroke, pal.wireClosed);
    // upstream blocked: the NOT conducts on its own, so its wire out is a streamer
    const blocked = follows(
      draw(and(1, [leaf(22), not(23, leaf(24))]), {
        valuation: val([22, F], [24, F]),
      }),
    );
    assert.equal(blocked.c.stroke, pal.wireStreamer);
  });

  test(`${name}: a NOT round a group is drawn the same way`, () => {
    const g = and(4, [leaf(5), leaf(6)]);
    const lit = follows(draw(not(1, g), { valuation: val([5, F], [6, T]) }));
    assert.equal(
      lit.c.stroke,
      pal.wireMade,
      "the group is false, so the NOT passes the current on",
    );
    assert.equal(
      lit.c.fill,
      pal.wireOpen,
      "and the wire out of the group into the circle is not lit",
    );
    const stops = follows(
      draw(not(1, and(4, [leaf(5), leaf(6)])), {
        valuation: val([5, T], [6, T]),
      }),
    );
    assert.equal(
      stops.c.stroke,
      pal.wireOpen,
      "the group is true, so the NOT stops it",
    );
    assert.equal(stops.c.fill, pal.wireClosed);
  });

  test(`${name}: current display off: today's circle, byte for byte`, () => {
    const sc = draw(not(1, leaf(2)), {
      valuation: val([2, F]),
      showCurrent: false,
    });
    const svg = sceneToSvg(sc, pal);
    const c = circles(svg)[0]!;
    assert.equal(c.r, 5);
    assert.equal(c.sw, 1.5);
    assert.equal(
      c.fill,
      pal.inverterTrue,
      "the value fill: a false negand makes the NOT true",
    );
    assert.equal(c.stroke, pal.inverterStroke);
  });

  test(`${name}: the outline look keeps today's circle in a real layout`, () => {
    const sc = draw(not(1, leaf(2)), { valuation: val([2, F]) });
    const c = circles(sceneToSvg(sc, pal, { boxState: "outline" }))[0]!;
    assert.deepEqual(
      [c.r, c.sw, c.fill, c.stroke],
      [5, 1.5, pal.inverterTrue, pal.inverterStroke],
    );
  });
}
