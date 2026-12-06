/**
 * A TRUE box's thick top half takes the colour of the WIRE that carries the current into the
 * box, not the `live` ink (Meng, 2026-11-28, DESIGN §6: "a true box's border should use the
 * wire's colour, so the current reads as one colour").
 *
 * "The wire into the box" is the wire the renderer draws that ends at the box's in-port, the
 * middle of its left edge, and the colour is that wire's own stroke, from the one function
 * that strokes wires. So a made circuit gives `wireMade`, a made circuit resting on
 * assumptions `wireMadeProvisional`, an incomplete one `wireClosed`, and a box the leader has
 * not reached `wireStreamer`. A box with no wire drawn into it (current display off, nothing
 * ending at its in-port) keeps `live`. One exception, decided by Claude 2026-11-29, pending
 * Meng's review (landed in #901): where the wire into the
 * box is an OPEN one (the leader has not arrived and nothing beside the box is closed, or the wire is an unfed
 * connector, DESIGN section 20) the
 * half is the streamer's slate and not the open wire's own grey, which is too faint on the
 * box's wash. The thick bottom half of a FALSE box under a NOT keeps
 * the `dead` ink; a folded group's all-round border keeps `live` (plan A); the thin UNKNOWN
 * border, the wash and the outline look are unchanged.
 *
 * Every assertion about colour here is made twice: against the palette field it should be,
 * and against the stroke of the wire in the SAME emitted SVG, found by where that wire ends,
 * so a renderer that coloured the box by one rule and the wire by another would fail. The
 * open-wire exception is the one place the two differ, and its tests say so.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import type { FunDecl as VizFunDecl } from "@repo/viz-expr";
import {
  sceneToSvg,
  SCREEN_PALETTE,
  DARK_PALETTE,
  INK_PALETTE,
} from "../src/index.js";
import type { Palette } from "../src/index.js";
import {
  layout,
  defaultViewSpec,
  estimateMetrics,
  fromVizFunDecl,
} from "@repo/ladder-core";
import type {
  Scene,
  ScenePrim,
  State,
  Flow,
  FunDecl,
  IRExpr,
  NodeId,
  UBoolValue,
  ViewSpec,
} from "@repo/ladder-core";

const THEMES: readonly (readonly [string, Palette])[] = [
  ["screen", SCREEN_PALETTE],
  ["dark", DARK_PALETTE],
];

const RECT = { x: 100, y: 20, w: 100, h: 30 };
const IN = { x: RECT.x, y: RECT.y + RECT.h / 2 };
type BoxPrim = Extract<ScenePrim, { kind: "box" }>;
const box = (state: State, extra: Partial<BoxPrim> = {}): ScenePrim => ({
  kind: "box",
  id: 1,
  rect: RECT,
  role: "leaf",
  state,
  act: { t: "value", id: 1 },
  ...extra,
});
const wireFrom = (
  path: { x: number; y: number }[],
  flow: Flow | undefined,
): ScenePrim => ({
  kind: "wire",
  path,
  role: "rung",
  state: "inert",
  ...(flow ? { flow } : {}),
});
const wireInto = (
  flow: Flow | undefined,
  from = { x: 10, y: IN.y },
): ScenePrim => wireFrom([from, IN], flow);
const scene = (
  prims: ScenePrim[],
  flags: {
    complete?: boolean;
    provisional?: boolean;
    panelDepth?: number;
  } = {},
): Scene => ({ size: { w: 400, h: 200 }, prims, ...flags });

const attrs = (tag: string): Record<string, string> =>
  Object.fromEntries(
    [...tag.matchAll(/ ([\w-]+)="([^"]*)"/g)].map((a) => [a[1]!, a[2]!]),
  );
const half = (svg: string, id = "1") => {
  const m = new RegExp(
    `<path class="lad-box-edge" data-for="${id}"[^>]*/>`,
  ).exec(svg);
  assert.ok(m, `no half line for box ${id}`);
  return attrs(m[0]);
};
const rectOf = (svg: string, id = "1") => {
  const m = new RegExp(`<rect data-fnid="${id}"[^>]*/>`).exec(svg);
  assert.ok(m, `no rect for box ${id}`);
  return attrs(m[0]);
};
/** The wires and curves of an emitted SVG, with where each one ends. */
const drawnWires = (svg: string) =>
  [...svg.matchAll(/<(?:polyline|path) class="lad-wire[^>]*\/>/g)].map((m) => {
    const a = attrs(m[0]);
    const end = a["points"]
      ? a["points"].split(" ").pop()!
      : a["d"]!.split(" ").pop()!;
    const [x, y] = end.split(",").map(Number) as [number, number];
    return { stroke: a["stroke"]!, width: Number(a["stroke-width"]), x, y };
  });
/** The wire the SVG draws into a point: the widest one ending there. */
const wireDrawnInto = (svg: string, p: { x: number; y: number }) => {
  const ends = drawnWires(svg).filter(
    (w) => Math.abs(w.x - p.x) < 0.06 && Math.abs(w.y - p.y) < 0.06,
  );
  assert.ok(ends.length > 0, `no wire ends at ${p.x},${p.y}`);
  return ends.sort((a, b) => b.width - a.width)[0]!;
};
/** The stroke of the wire the SVG draws into a point. */
const strokeOfWireInto = (svg: string, p: { x: number; y: number }) =>
  wireDrawnInto(svg, p).stroke;
/**
 * An open wire is drawn at 1.1 px, a streamer at 2.3 and a closed wire at 3.4, so a wire under
 * 2 px is an open one. (A wire with no flow is drawn at 1.5, also under 2; the callers go on
 * to assert the open wires' own inks, so such a wire would fail there and not pass silently.)
 */
const isOpenWire = (w: { width: number }) => w.width < 2;

/* ----------------------------------------------------------- one box, one wire into it */

for (const [name, pal] of THEMES) {
  const cases: readonly [
    string,
    Flow,
    { complete?: boolean; provisional?: boolean },
    string,
  ][] = [
    ["a made circuit", "closed", { complete: true }, pal.wireMade],
    [
      "a made circuit resting on assumptions",
      "closed",
      { complete: true, provisional: true },
      pal.wireMadeProvisional,
    ],
    ["an incomplete circuit", "closed", {}, pal.wireClosed],
    ["a box the leader has not reached", "streamer", {}, pal.wireStreamer],
  ];
  for (const [what, flow, flags, ink] of cases)
    for (const tentative of [false, true])
      test(`${name}: in ${what}, a ${tentative ? "presumed " : ""}TRUE box's half line is the stroke of the wire into it`, () => {
        const svg = sceneToSvg(
          scene(
            [box("live", tentative ? { tentative: true } : {}), wireInto(flow)],
            flags,
          ),
          pal,
        );
        const h = half(svg);
        assert.equal(h["stroke"], ink, "the palette's own field");
        assert.equal(
          h["stroke"],
          strokeOfWireInto(svg, IN),
          "and the drawn wire's stroke",
        );
        assert.notEqual(h["stroke"], pal.live, "not the state ink");
        assert.equal(h["data-half"], "top");
        // only the colour moved: the thick width, and the dots of a presumption
        assert.equal(
          Number(h["stroke-width"]),
          drawnWires(sceneToSvg(scene([wireInto("closed")]), pal))[0]!.width,
        );
        assert.equal(Boolean(h["stroke-dasharray"]), tentative);
      });

  test(`${name}: a curve into the box counts as the wire into it, and the strongest of several wins`, () => {
    const curve: ScenePrim = {
      kind: "curve",
      from: { x: 10, y: 5 },
      c1: { x: 50, y: 5 },
      c2: { x: 60, y: IN.y },
      to: IN,
      role: "conn",
      state: "inert",
      flow: "closed",
    };
    const svg = sceneToSvg(
      scene([box("live"), curve], { complete: true }),
      pal,
    );
    assert.equal(half(svg)["stroke"], pal.wireMade);
    assert.equal(half(svg)["stroke"], strokeOfWireInto(svg, IN));
    const both = sceneToSvg(
      scene([box("live"), wireInto("streamer"), curve], { complete: true }),
      pal,
    );
    assert.equal(half(both)["stroke"], pal.wireMade, "closed beats a streamer");
  });

  test(`${name}: with no wire drawn into the box, the half line keeps the live ink`, () => {
    const live = pal.live;
    // nothing at all
    assert.equal(half(sceneToSvg(scene([box("live")]), pal))["stroke"], live);
    // current display off: the wire has no flow
    assert.equal(
      half(sceneToSvg(scene([box("live"), wireInto(undefined)]), pal))[
        "stroke"
      ],
      live,
    );
    // a wire that ends a pixel short of the in-port, one that starts there, and one at the out-port
    const short = wireFrom(
      [
        { x: 10, y: IN.y },
        { x: IN.x - 1, y: IN.y },
      ],
      "closed",
    );
    const starts = wireFrom([IN, { x: 300, y: IN.y }], "closed");
    for (const w of [short, starts])
      assert.equal(
        half(sceneToSvg(scene([box("live"), w], { complete: true }), pal))[
          "stroke"
        ],
        live,
      );
  });

  test(`${name}: the decision's own box follows the wire into it, as a leaf does`, () => {
    const svg = sceneToSvg(
      scene(
        [box("live", { role: "head", act: undefined }), wireInto("closed")],
        { complete: true },
      ),
      pal,
    );
    assert.equal(half(svg)["stroke"], pal.wireMade);
    assert.equal(
      half(
        sceneToSvg(scene([box("live", { role: "head", act: undefined })]), pal),
      )["stroke"],
      pal.live,
    );
  });

  test(`${name}: what does not change: the NOT(FALSE) half and wire, a folded group, UNKNOWN, a blocking box, the wash`, () => {
    const w = wireInto("closed");
    const flags = { complete: true };
    // FALSE under a NOT: the bottom half stays in the dead ink although a wire runs into it
    const nf = sceneToSvg(
      scene([box("dead", { negated: true }), w], flags),
      pal,
    );
    assert.equal(half(nf)["stroke"], pal.dead);
    assert.equal(half(nf)["data-half"], "bottom");
    // a folded group keeps plan A: thick all round, in the live ink
    const ph = sceneToSvg(
      scene([box("live", { role: "placeholder" }), w], flags),
      pal,
    );
    assert.equal(rectOf(ph)["stroke"], pal.live);
    assert.ok(!ph.includes("lad-box-edge"));
    // UNKNOWN keeps the thin border in the inert ink
    const un = sceneToSvg(scene([box("inert"), w], flags), pal);
    assert.equal(rectOf(un)["stroke"], pal.inert);
    // a TRUE box under a NOT blocks: no half line; a presumed one keeps its dots in the live ink
    const nt = sceneToSvg(
      scene([box("live", { negated: true, tentative: true }), w], flags),
      pal,
    );
    assert.ok(!nt.includes("lad-box-edge"));
    assert.equal(rectOf(nt)["stroke"], pal.live);
    // the wash is the state's own whatever the line's colour
    assert.equal(
      rectOf(sceneToSvg(scene([box("live"), w], flags), pal))["fill"],
      pal.liveFill,
    );
  });

  test(`${name}: the outline look is unchanged: the border is the live ink whatever wire runs into the box`, () => {
    const sc = scene([box("live"), wireInto("closed")], { complete: true });
    const svg = sceneToSvg(sc, pal, { boxState: "outline" });
    assert.equal(rectOf(svg)["stroke"], pal.live);
    assert.ok(!svg.includes("lad-box-edge"));
  });
}

test("the ink theme is unchanged: it keeps the outline look, and asked for weight it follows its own wire", () => {
  const sc = scene([box("live"), wireInto("closed")], { complete: true });
  assert.equal(rectOf(sceneToSvg(sc, INK_PALETTE))["stroke"], INK_PALETTE.live);
  const w = sceneToSvg(sc, INK_PALETTE, { boxState: "weight" });
  assert.equal(half(w)["stroke"], INK_PALETTE.wireMade);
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
const or = (id: number, args: IRExpr[]): IRExpr => ({ $type: "Or", id, args });
const draw = (body: IRExpr, vs: Partial<ViewSpec>): Scene =>
  layout(
    { id: 0, name: "f", params: [], body },
    defaultViewSpec({ showCurrent: true, ...vs }),
    estimateMetrics,
  );
const T = "TrueV" as UBoolValue;
const F = "FalseV" as UBoolValue;
const val = (...e: [NodeId, UBoolValue][]) => new Map<NodeId, UBoolValue>(e);
/** A REAL presumption on these leaves: the value from `defaults`, provenance `default`. */
const presumedAt = (...ids: NodeId[]) => ({
  defaults: val(...ids.map((i): [NodeId, UBoolValue] => [i, T])),
  provenance: new Map(ids.map((i) => [i, "default" as const])),
});

/* ------------------------------------------- a TRUE box fed only by an OPEN wire */

/** WCAG 2 relative luminance and contrast ratio of two `#rrggbb` colours. */
const luminance = (hex: string) => {
  const n = parseInt(hex.slice(1), 16);
  const lin = (c: number) => {
    const v = c / 255;
    return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
  };
  return (
    0.2126 * lin((n >> 16) & 255) +
    0.7152 * lin((n >> 8) & 255) +
    0.0722 * lin(n & 255)
  );
};
const contrast = (a: string, b: string) => {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x) as [
    number,
    number,
  ];
  return (hi + 0.05) / (lo + 0.05);
};
const round2 = (n: number) => Math.round(n * 100) / 100;

for (const [name, pal] of THEMES) {
  // DESIGN §6's floor: the lowest contrast, against the box's own wash, of the other inks a
  // TRUE box's half line takes from a wire (`live` where no wire is drawn into the box
  // included). The streamer's slate is left out of it, so that clearing it says something.
  const floor = Math.min(
    ...[pal.live, pal.wireMade, pal.wireClosed, pal.wireMadeProvisional].map(
      (ink) => contrast(ink, pal.liveFill),
    ),
  );
  const floorInk = [
    pal.live,
    pal.wireMade,
    pal.wireClosed,
    pal.wireMadeProvisional,
  ].reduce((lo, ink) =>
    contrast(ink, pal.liveFill) < contrast(lo, pal.liveFill) ? ink : lo,
  );

  test(`${name}: the contrast floor against the box's own wash is wireMadeProvisional's, as DESIGN §6 records; the streamer is above it and the open wires are below it`, () => {
    assert.equal(floorInk, pal.wireMadeProvisional);
    assert.equal(round2(floor), name === "screen" ? 2.82 : 3.02);
    assert.ok(contrast(pal.wireStreamer, pal.liveFill) >= floor);
    assert.equal(
      round2(contrast(pal.wireStreamer, pal.liveFill)),
      name === "screen" ? 3.45 : 4.84,
    );
    // why the open wire is not used: both of its inks are under the floor on this look
    assert.ok(contrast(pal.wireOpen, pal.liveFill) < floor);
    assert.ok(contrast(pal.wireOpenPanel, pal.liveFill) < floor);
    assert.deepEqual(
      [pal.wireOpen, pal.wireOpenPanel].map((ink) =>
        round2(contrast(ink, pal.liveFill)),
      ),
      name === "screen" ? [1.25, 2.31] : [1.5, 1.95],
    );
  });

  test(`${name}: implies(a UNKNOWN, b TRUE): the TRUE requirement box is fed only by an open wire, and its half line is the streamer's slate, not the open wire's grey`, () => {
    const sc = draw(
      {
        $type: "Implies",
        id: 1,
        scope: leaf(2),
        requirement: leaf(3),
        seam: "IMPLIES",
      },
      { valuation: val([3, T]) },
    );
    const svg = sceneToSvg(sc, pal);
    const b = sc.prims.find((q) => q.kind === "box" && q.id === 3) as BoxPrim;
    assert.equal(b.state, "live");
    // the instrument ran: the wire drawn into the box is the thin open one
    const w = wireDrawnInto(svg, { x: b.rect.x, y: b.rect.y + b.rect.h / 2 });
    assert.equal(w.stroke, pal.wireOpen);
    assert.ok(isOpenWire(w), `the wire into the box is ${w.width} px`);
    // and the half line is the streamer's
    const h = half(svg, "3");
    assert.equal(h["stroke"], pal.wireStreamer);
    assert.notEqual(h["stroke"], pal.wireOpen);
    assert.equal(Number(h["stroke-width"]), 3.4, "still the thick width");
    assert.equal(h["data-half"], "top");
    assert.ok(contrast(h["stroke"]!, pal.liveFill) >= floor);
    // the wash is unchanged
    assert.equal(rectOf(svg, "3")["fill"], pal.liveFill);
  });

  test(`${name}: implies(a TRUE, b TRUE): the same box under a closed wire is unchanged: wireClosed, as the circuit is not made`, () => {
    const sc = draw(
      {
        $type: "Implies",
        id: 1,
        scope: leaf(2),
        requirement: leaf(3),
        seam: "IMPLIES",
      },
      { valuation: val([2, T], [3, T]) },
    );
    const svg = sceneToSvg(sc, pal);
    for (const id of ["2", "3"]) {
      const b = sc.prims.find(
        (q) => q.kind === "box" && String(q.id) === id,
      ) as BoxPrim;
      const w = wireDrawnInto(svg, { x: b.rect.x, y: b.rect.y + b.rect.h / 2 });
      assert.ok(!isOpenWire(w), `box ${id}: a lit wire runs into it`);
      assert.equal(half(svg, id)["stroke"], w.stroke, `box ${id}`);
      assert.equal(half(svg, id)["stroke"], pal.wireClosed, `box ${id}`);
    }
    // and in a made circuit (an AND of two TRUE boxes) the half is wireMade, as it was
    const made = draw(and(1, [leaf(2), leaf(3)]), {
      valuation: val([2, T], [3, T]),
    });
    assert.equal(made.complete, true);
    const msvg = sceneToSvg(made, pal);
    for (const id of ["2", "3"]) {
      const b = made.prims.find(
        (q) => q.kind === "box" && String(q.id) === id,
      ) as BoxPrim;
      const w = wireDrawnInto(msvg, {
        x: b.rect.x,
        y: b.rect.y + b.rect.h / 2,
      });
      assert.ok(!isOpenWire(w), `box ${id}: a lit wire runs into it`);
      assert.equal(half(msvg, id)["stroke"], pal.wireMade, `box ${id}`);
    }
  });

  test(`${name}: an open wire into a TRUE box, hand-built: the half is the streamer's slate, plain or presumed, with or without panels`, () => {
    for (const tentative of [false, true]) {
      // no panels: the wire is `wireOpen`
      const plain = sceneToSvg(
        scene([
          box("live", tentative ? { tentative: true } : {}),
          wireInto("open"),
        ]),
        pal,
      );
      assert.equal(strokeOfWireInto(plain, IN), pal.wireOpen);
      assert.equal(half(plain)["stroke"], pal.wireStreamer);
      assert.equal(Boolean(half(plain)["stroke-dasharray"]), tentative);
      // panels drawn: the wire is `wireOpenPanel`, and the half is still the streamer's
      const panelled = sceneToSvg(
        scene(
          [box("live", tentative ? { tentative: true } : {}), wireInto("open")],
          { panelDepth: 1 },
        ),
        pal,
      );
      assert.equal(strokeOfWireInto(panelled, IN), pal.wireOpenPanel);
      assert.equal(half(panelled)["stroke"], pal.wireStreamer);
      assert.equal(Boolean(half(panelled)["stroke-dasharray"]), tentative);
    }
  });

  test(`${name}: a closed or streamer wire is followed as before, and the strongest of an open and a closed wire wins`, () => {
    for (const [flow, ink] of [
      ["closed", pal.wireClosed],
      ["streamer", pal.wireStreamer],
    ] as const)
      assert.equal(
        half(sceneToSvg(scene([box("live"), wireInto(flow)]), pal))["stroke"],
        ink,
      );
    const both = sceneToSvg(
      scene([box("live"), wireInto("open"), wireInto("closed")], {
        complete: true,
      }),
      pal,
    );
    assert.equal(half(both)["stroke"], pal.wireMade);
  });

  test(`${name}: an open wire does not mean the circuit is unmade: implies(a FALSE, b TRUE) draws the same open wire into b, and in a made circuit a TRUE box can be fed only by an open wire`, () => {
    const boxOf = (sc: Scene, id: NodeId) =>
      sc.prims.find((q) => q.kind === "box" && q.id === id) as BoxPrim;
    const fedBy = (sc: Scene, svg: string, id: NodeId) => {
      const b = boxOf(sc, id);
      return wireDrawnInto(svg, { x: b.rect.x, y: b.rect.y + b.rect.h / 2 });
    };
    // the leader stops at a settled FALSE as it does at an unknown: the same open wire
    const imp = draw(
      {
        $type: "Implies",
        id: 1,
        scope: leaf(2),
        requirement: leaf(3),
        seam: "IMPLIES",
      },
      { valuation: val([2, F], [3, T]) },
    );
    const isvg = sceneToSvg(imp, pal);
    assert.ok(isOpenWire(fedBy(imp, isvg, 3)));
    assert.equal(half(isvg, "3")["stroke"], pal.wireStreamer);
    // OR[AND[q FALSE, OR[AND[y TRUE, z FALSE], w TRUE]], r TRUE]: made through r, and y (7) is
    // TRUE yet fed only by an open wire; w (9) is fed by a streamer, and follows it
    const sc = draw(
      or(1, [
        and(2, [leaf(5), or(3, [and(4, [leaf(7), leaf(8)]), leaf(9)])]),
        leaf(10),
      ]),
      { valuation: val([5, F], [7, T], [8, F], [9, T], [10, T]) },
    );
    assert.equal(sc.complete, true, "the circuit is made");
    const svg = sceneToSvg(sc, pal);
    assert.ok(isOpenWire(fedBy(sc, svg, 7)), "y is fed by an open wire");
    assert.equal(half(svg, "7")["stroke"], pal.wireStreamer);
    assert.equal(half(svg, "9")["stroke"], fedBy(sc, svg, 9).stroke);
    assert.equal(half(svg, "10")["stroke"], pal.wireMade);
  });

  test(`${name}: the open-wire case leaves the other lines alone: NOT(FALSE), a folded group, the thin UNKNOWN border, a blocking box, the outline look`, () => {
    const w = wireInto("open");
    // FALSE under a NOT keeps the dead ink; the open wire does not matter to it
    const nf = sceneToSvg(scene([box("dead", { negated: true }), w]), pal);
    assert.equal(half(nf)["stroke"], pal.dead);
    // a folded group keeps `live` all round
    const ph = sceneToSvg(
      scene([box("live", { role: "placeholder" }), w]),
      pal,
    );
    assert.equal(rectOf(ph)["stroke"], pal.live);
    // UNKNOWN keeps the thin inert border
    const un = sceneToSvg(scene([box("inert"), w]), pal);
    assert.equal(rectOf(un)["stroke"], pal.inert);
    // the outline look has no half line, so no streamer ink either
    const ol = sceneToSvg(scene([box("live"), w]), pal, {
      boxState: "outline",
    });
    assert.equal(rectOf(ol)["stroke"], pal.live);
    assert.ok(!ol.includes("lad-box-edge"));
  });
}

test("the ink theme asked for the weight look: a TRUE box fed by an open wire takes the streamer's ink too", () => {
  const w = sceneToSvg(scene([box("live"), wireInto("open")]), INK_PALETTE, {
    boxState: "weight",
  });
  assert.equal(half(w)["stroke"], INK_PALETTE.wireStreamer);
  // and by default the ink theme keeps the outline look, with no half line
  assert.ok(
    !sceneToSvg(scene([box("live"), wireInto("open")]), INK_PALETTE).includes(
      "lad-box-edge",
    ),
  );
});

/**
 * Every TRUE top half equals the stroke of the wire the same SVG draws into its box, with the
 * one exception DESIGN §6 records (decided by Claude 2026-11-29, pending Meng's review): where
 * that wire is an OPEN one, the half is the streamer's slate. `opened` counts those boxes.
 */
const everyHalfFollowsItsWire = (sc: Scene, pal: Palette) => {
  const svg = sceneToSvg(sc, pal);
  let n = 0;
  let opened = 0;
  for (const p of sc.prims)
    if (
      p.kind === "box" &&
      p.role !== "placeholder" &&
      p.state === "live" &&
      !p.negated
    ) {
      const h = half(svg, String(p.id));
      const w = wireDrawnInto(svg, { x: p.rect.x, y: p.rect.y + p.rect.h / 2 });
      if (isOpenWire(w)) {
        assert.ok(
          w.stroke === pal.wireOpen || w.stroke === pal.wireOpenPanel,
          `box ${p.id}: a thin wire into it is an open wire`,
        );
        assert.equal(h["stroke"], pal.wireStreamer, `box ${p.id} (open wire)`);
        opened++;
      } else assert.equal(h["stroke"], w.stroke, `box ${p.id}`);
      assert.notEqual(
        h["stroke"],
        pal.live,
        `box ${p.id} found no wire into it`,
      );
      n++;
    }
  return { svg, n, opened };
};

for (const [name, pal] of THEMES) {
  test(`${name}: a made circuit: every TRUE box in a series and in an OR fan is wireMade`, () => {
    const series = draw(and(1, [leaf(2), leaf(3), leaf(4)]), {
      valuation: val([2, T], [3, T], [4, T]),
    });
    const r = everyHalfFollowsItsWire(series, pal);
    assert.equal(r.n, 3);
    assert.equal(series.complete, true);
    for (const id of ["2", "3", "4"])
      assert.equal(half(r.svg, id)["stroke"], pal.wireMade);
    const fan = draw(or(1, [leaf(2), leaf(3), leaf(4)]), {
      valuation: val([2, T], [3, F], [4, T]),
    });
    const f = everyHalfFollowsItsWire(fan, pal);
    assert.equal(f.n, 2);
    assert.equal(half(f.svg, "2")["stroke"], pal.wireMade);
  });

  test(`${name}: an incomplete circuit: the box before the stop is wireClosed, a TRUE box past it is wireStreamer`, () => {
    const sc = draw(and(1, [leaf(2), leaf(3), leaf(4)]), {
      valuation: val([2, T], [3, F], [4, T]),
    });
    assert.notEqual(sc.complete, true);
    const r = everyHalfFollowsItsWire(sc, pal);
    assert.equal(r.n, 2);
    assert.equal(half(r.svg, "2")["stroke"], pal.wireClosed);
    assert.equal(half(r.svg, "4")["stroke"], pal.wireStreamer);
  });

  test(`${name}: a presumed TRUE box follows its wire: the circuit rests on a presumption (wireMadeProvisional), and the connector into the presumed box is capped at a streamer (wireStreamer)`, () => {
    const a = leaf(2);
    const b = leaf(3);
    const sc = draw(and(1, [a, b]), {
      valuation: val([2, T]),
      defaults: val([3, T]),
      provenance: new Map([[3, "default" as const]]),
    });
    assert.equal(sc.complete, true);
    assert.equal(sc.provisional, true, "the making rests on the presumption");
    const r = everyHalfFollowsItsWire(sc, pal);
    assert.equal(r.n, 2);
    // the rail into the first box is a closed wire in a provisional circuit; the connector
    // between a box and a presumed one is capped at a streamer by the layout (DESIGN §22)
    assert.equal(half(r.svg, "2")["stroke"], pal.wireMadeProvisional);
    assert.equal(half(r.svg, "3")["stroke"], pal.wireStreamer);
    assert.ok(
      half(r.svg, "3")["stroke-dasharray"],
      "and the presumed box keeps its dots",
    );
  });

  test(`${name}: what section 22 caps is the connector beside a presumed box, not the box: first on its rung and fed by the rail it keeps wireMadeProvisional, and the box after it is wireStreamer; in an OR the fan curve into it is capped`, () => {
    // series, presumed box first: the rail into it is not capped, the connector after it is
    const first = draw(and(1, [leaf(2), leaf(3)]), {
      valuation: val([3, T]),
      ...presumedAt(2),
    });
    assert.equal(first.provisional, true);
    const f = everyHalfFollowsItsWire(first, pal);
    assert.equal(half(f.svg, "2")["stroke"], pal.wireMadeProvisional);
    assert.equal(half(f.svg, "3")["stroke"], pal.wireStreamer);
    // OR: the fan curve into the presumed box is capped, the one into the other TRUE box is not
    const fan = draw(or(1, [leaf(2), leaf(3), leaf(4)]), {
      valuation: val([3, T], [4, F]),
      ...presumedAt(2),
    });
    const o = everyHalfFollowsItsWire(fan, pal);
    assert.equal(half(o.svg, "2")["stroke"], pal.wireStreamer);
    assert.equal(half(o.svg, "3")["stroke"], pal.wireMadeProvisional);
  });

  test(`${name}: section 22 caps wider than the presumed box's own neighbours: any element of a series that conducts only on a presumption, a group holding one included, and the fan curve into an OR rung that does`, () => {
    // OR[AND[a TRUE, p presumed], c FALSE]: a is not presumed, but the rung rests on a
    // presumption, so the fan curve into it is capped and it draws slate, as p does
    const fan = draw(or(1, [and(2, [leaf(3), leaf(4)]), leaf(5)]), {
      valuation: val([3, T], [5, F]),
      ...presumedAt(4),
    });
    assert.equal(fan.provisional, true);
    const a = everyHalfFollowsItsWire(fan, pal);
    assert.equal(half(a.svg, "3")["stroke"], pal.wireStreamer);
    assert.equal(half(a.svg, "4")["stroke"], pal.wireStreamer);
    // AND[OR[AND[a TRUE, p presumed], c], d TRUE]: d follows a group that rests on a
    // presumption, so the connector into it is capped and it draws slate
    const after = draw(
      and(1, [or(2, [and(3, [leaf(4), leaf(5)]), leaf(6)]), leaf(7)]),
      { valuation: val([4, T], [7, T]), ...presumedAt(5) },
    );
    assert.equal(after.provisional, true);
    const b = everyHalfFollowsItsWire(after, pal);
    assert.equal(half(b.svg, "7")["stroke"], pal.wireStreamer);
  });

  test(`${name}: current display off: no wire has a flow, so every TRUE half line keeps the live ink`, () => {
    const sc = draw(and(1, [leaf(2), leaf(3)]), {
      valuation: val([2, T], [3, T]),
      showCurrent: false,
    });
    const svg = sceneToSvg(sc, pal);
    for (const id of ["2", "3"])
      assert.equal(half(svg, id)["stroke"], pal.live);
  });

  test(`${name}: the decision's own box, drawn after the body, takes the wire into it`, () => {
    const sc = draw(leaf(2), { valuation: val([2, T]), headAsSink: true });
    const svg = sceneToSvg(sc, pal);
    const headBox = sc.prims.find(
      (p) => p.kind === "box" && p.role === "head",
    ) as BoxPrim;
    assert.ok(headBox, "a head box was drawn");
    const h = half(svg, String(headBox.id));
    assert.equal(
      h["stroke"],
      strokeOfWireInto(svg, {
        x: headBox.rect.x,
        y: headBox.rect.y + headBox.rect.h / 2,
      }),
    );
    assert.equal(h["stroke"], pal.wireMade);
  });

  test(`${name}: NOT(FALSE) in a rung: its bottom half and the wire to the circle stay dead, the TRUE boxes around it are wireMade`, () => {
    const a = leaf(2);
    const b = leaf(4);
    const c = leaf(5);
    const sc = draw(and(1, [a, { $type: "Not", id: 3, negand: b }, c]), {
      valuation: val([2, T], [4, F], [5, T]),
    });
    const svg = sceneToSvg(sc, pal);
    assert.equal(half(svg, "2")["stroke"], pal.wireMade);
    assert.equal(half(svg, "5")["stroke"], pal.wireMade);
    assert.equal(half(svg, "4")["stroke"], pal.dead);
    assert.equal(half(svg, "4")["data-half"], "bottom");
    assert.equal(
      drawnWires(svg).filter((w) => w.stroke === pal.dead).length,
      1,
    );
  });
}

/* ---------------------------------------------------- real call panels and OR lanes */

const CAP = JSON.parse(
  readFileSync(
    new URL(
      "../../ladder-core/test/fixtures/call-expansions.json",
      import.meta.url,
    ),
    "utf8",
  ),
) as { modules: Record<string, { funDecls: VizFunDecl[] }> };
const decode = (mod: string, name: string) => {
  const f = CAP.modules[mod]!.funDecls.find(
    (d) => d.name.label.replace(/`/g, "") === name,
  );
  assert.ok(f, `${mod}: no FunDecl ${name}`);
  return fromVizFunDecl(f, { calls: "expand" }).fn as FunDecl;
};
const leavesOf = (e: IRExpr): NodeId[] =>
  e.$type === "And" || e.$type === "Or"
    ? e.args.flatMap(leavesOf)
    : e.$type === "Not"
      ? leavesOf(e.negand)
      : e.$type === "Implies"
        ? [...leavesOf(e.scope), ...leavesOf(e.requirement)]
        : e.$type === "InertE"
          ? []
          : [e.id];

for (const [name, pal] of THEMES)
  for (const [mod, rule] of [
    ["visa", "may be granted a work visa"],
    ["joint", "may lend jointly"],
  ] as const)
    for (const pattern of ["all TRUE", "alternating"] as const)
      test(`${name}: ${mod} (call panels, OR fans${mod === "joint" ? ", lanes" : ""}), ${pattern}: every TRUE box finds the wire drawn into it and takes its stroke`, () => {
        const fn = decode(mod, rule);
        const ids = leavesOf(fn.body);
        const valuation = val(
          ...ids.map((id, i): [NodeId, UBoolValue] => [
            id,
            pattern === "all TRUE" || i % 3 !== 1 ? T : F,
          ]),
        );
        const sc = layout(
          fn,
          defaultViewSpec({ showCurrent: true, valuation }),
          estimateMetrics,
        );
        assert.ok(
          sc.prims.some((p) => p.kind === "panel"),
          "panels are drawn",
        );
        const r = everyHalfFollowsItsWire(sc, pal);
        assert.ok(r.n >= 3, `${r.n} TRUE boxes checked`);
        // in these call-panel layouts some TRUE box is fed only by an open wire (the panel
        // variant, `wireOpenPanel`), so the open-wire exception is exercised, not skipped
        assert.ok(
          r.opened >= 1,
          "a TRUE box fed only by an open wire is checked",
        );
      });
