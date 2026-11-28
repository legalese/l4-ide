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
 * ending at its in-port) keeps `live`. The thick bottom half of a FALSE box under a NOT keeps
 * the `dead` ink; a folded group's all-round border keeps `live` (plan A); the thin UNKNOWN
 * border, the wash and the outline look are unchanged.
 *
 * Every assertion about colour here is made twice: against the palette field it should be,
 * and against the stroke of the wire in the SAME emitted SVG, found by where that wire ends,
 * so a renderer that coloured the box by one rule and the wire by another would fail.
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
  flags: { complete?: boolean; provisional?: boolean } = {},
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
/** The stroke of the wire the SVG draws into a point: the widest one ending there. */
const strokeOfWireInto = (svg: string, p: { x: number; y: number }) => {
  const ends = drawnWires(svg).filter(
    (w) => Math.abs(w.x - p.x) < 0.06 && Math.abs(w.y - p.y) < 0.06,
  );
  assert.ok(ends.length > 0, `no wire ends at ${p.x},${p.y}`);
  return ends.sort((a, b) => b.width - a.width)[0]!.stroke;
};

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

/** Every TRUE top half equals the stroke of the wire the same SVG draws into its box. */
const everyHalfFollowsItsWire = (sc: Scene, pal: Palette) => {
  const svg = sceneToSvg(sc, pal);
  let n = 0;
  for (const p of sc.prims)
    if (
      p.kind === "box" &&
      p.role !== "placeholder" &&
      p.state === "live" &&
      !p.negated
    ) {
      const h = half(svg, String(p.id));
      assert.equal(
        h["stroke"],
        strokeOfWireInto(svg, { x: p.rect.x, y: p.rect.y + p.rect.h / 2 }),
        `box ${p.id}`,
      );
      assert.notEqual(
        h["stroke"],
        pal.live,
        `box ${p.id} found no wire into it`,
      );
      n++;
    }
  return { svg, n };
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
      });
