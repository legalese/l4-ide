/**
 * PROPOSED, NOT LANDED: the thick border on one HALF of a conducting leaf
 * (`sceneToSvg(scene, theme, { boxHalves })`, `BoxHalves` in `src/svg.ts`).
 *
 * Meng's tweak of 2026-11-28, as read by Claude (the reading is pending his review): a
 * TRUE leaf with no NOT immediately round it draws a thick line along the TOP half of its
 * border; a FALSE leaf with a NOT immediately round it draws one along the BOTTOM half; a
 * leaf that blocks current (FALSE, or TRUE under a NOT) draws no thick line and is shown
 * the way a FALSE box is in the weight look; UNKNOWN keeps its thin border. The half that
 * is not thick is bare (`"bare"`) or the thin border (`"thin"`). The wire from a negated
 * FALSE leaf to its NOT's bubble is drawn live, so the current reaches the bubble and
 * keeps going.
 *
 * One assertion per state per option per palette (light and dark), then the geometry at
 * the join, the default, the ink palette, the click target and the wire.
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
import type { Palette, BoxHalves, BoxState } from "../src/index.js";
import { layout, defaultViewSpec, estimateMetrics } from "@repo/ladder-core";
import type { Scene, ScenePrim, State, Flow } from "@repo/ladder-core";

const WEIGHT_THEMES: readonly (readonly [string, Palette])[] = [
  ["screen", SCREEN_PALETTE],
  ["dark", DARK_PALETTE],
];
const OPTIONS: readonly BoxHalves[] = ["bare", "thin"];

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
const draw = (
  p: ScenePrim,
  pal: Palette,
  boxHalves?: BoxHalves,
  boxState?: BoxState,
) =>
  sceneToSvg(scene(p), pal, {
    ...(boxHalves ? { boxHalves } : {}),
    ...(boxState ? { boxState } : {}),
  });

const attrs = (tag: string): Record<string, string> =>
  Object.fromEntries(
    [...tag.matchAll(/ ([\w-]+)="([^"]*)"/g)].map((a) => [a[1]!, a[2]!]),
  );
const rectOf = (svg: string) => {
  const m = /<rect data-fnid="1"[^>]*\/>/.exec(svg);
  assert.ok(m, `no box rect in ${svg}`);
  return attrs(m[0]);
};
/** The border lines the halves emit, by which half they cover. */
const edgesOf = (svg: string) => {
  const out: Record<string, Record<string, string>> = {};
  for (const m of svg.matchAll(/<path class="lad-box-edge"[^>]*\/>/g)) {
    const a = attrs(m[0]);
    assert.ok(!(a["data-half"]! in out), `two ${a["data-half"]} paths`);
    out[a["data-half"]!] = a;
  }
  return out;
};
/** The end points of an absolute M/V/H/A path, as the renderer writes it. */
const vertices = (d: string) => {
  const t = d.split(" ");
  const pts: { x: number; y: number }[] = [];
  let x = NaN;
  let y = NaN;
  for (let i = 0; i < t.length; ) {
    const c = t[i++]!;
    if (c === "M") (x = +t[i++]!), (y = +t[i++]!);
    else if (c === "V") y = +t[i++]!;
    else if (c === "H") x = +t[i++]!;
    else if (c === "A") (i += 5), (x = +t[i++]!), (y = +t[i++]!);
    else assert.fail(`unexpected path command ${c} in ${d}`);
    pts.push({ x, y });
  }
  return pts;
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

/** The six conditions the tweak speaks of: which half is thick, if any. */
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

/* ----------------------------------------------- one assertion per state per option */

for (const [name, pal] of WEIGHT_THEMES)
  for (const opt of OPTIONS) {
    for (const c of CASES) {
      test(`${name} ${opt}: ${c.name} ${c.thick ? `is thick on the ${c.thick} half only` : "has no thick line, and is drawn as a FALSE box is"}`, () => {
        const svg = draw(leaf(c), pal, opt);
        const e = edgesOf(svg);
        const r = rectOf(svg);
        const wash = c.state === "live" ? pal.liveFill : pal.deadFill;
        assert.equal(r["fill"], wash, "the wash is the state's own, kept");
        assert.equal(r["stroke"], undefined, "the wash rect carries no stroke");
        if (!c.thick) {
          assert.deepEqual(Object.keys(e), [], "no border line at all");
          // identical to the FALSE box of the weight look, bytes and all, bar the wash
          assert.equal(
            svg,
            draw(box(c.state, c.negated ? { negated: true } : {}), pal, "bare"),
            "the same under bare and thin",
          );
          if (c.state === "dead")
            assert.equal(
              svg,
              draw(box("dead"), pal, undefined, "weight"),
              "FALSE is byte-identical to the weight look",
            );
          return;
        }
        const other = c.thick === "top" ? "bottom" : "top";
        assert.equal(Number(e[c.thick]!["stroke-width"]), litWireWidth());
        assert.equal(e[c.thick]!["stroke"], inkOf(c.state, pal));
        if (opt === "bare")
          assert.deepEqual(Object.keys(e), [c.thick], "the other half is bare");
        else {
          assert.deepEqual(Object.keys(e).sort(), ["bottom", "top"]);
          assert.equal(Number(e[other]!["stroke-width"]), thinBorder());
          assert.equal(e[other]!["stroke"], inkOf(c.state, pal));
        }
      });
    }

    test(`${name} ${opt}: UNKNOWN, with or without a NOT, is exactly the thin border it has always had`, () => {
      for (const negated of [false, true]) {
        const p = box("inert", negated ? { negated: true } : {});
        assert.equal(draw(p, pal, opt), draw(p, pal, undefined, "weight"));
        assert.deepEqual(Object.keys(edgesOf(draw(p, pal, opt))), []);
        const r = rectOf(draw(p, pal, opt));
        assert.equal(Number(r["stroke-width"]), thinBorder());
        assert.equal(r["stroke"], pal.inert);
      }
    });

    test(`${name} ${opt}: the dashed ghost is untouched, negated or not`, () => {
      for (const negated of [false, true]) {
        const p = box("eliminable", negated ? { negated: true } : {});
        assert.equal(draw(p, pal, opt), draw(p, pal, undefined, "weight"));
      }
    });

    test(`${name} ${opt}: a folded group and the decision's own box keep plan A, thick all round`, () => {
      for (const role of ["placeholder", "head"] as const)
        for (const s of ["live", "dead", "inert"] as const) {
          const p = box(s, { role, negated: true });
          assert.equal(
            draw(p, pal, opt),
            draw(p, pal, undefined, "weight"),
            `${role} ${s}`,
          );
        }
    });
  }

/* -------------------------------------------------------------------- presumptions */

for (const [name, pal] of WEIGHT_THEMES)
  for (const opt of OPTIONS) {
    test(`${name} ${opt}: a presumed conducting leaf keeps its dots, on the thick half and on the thin half`, () => {
      const k = litWireWidth() / thinBorder();
      for (const c of CASES.filter((x) => x.thick)) {
        const e = edgesOf(draw(leaf(c, { tentative: true }), pal, opt));
        const [dash, gap] =
          e[c.thick!]!["stroke-dasharray"]!.split(" ").map(Number);
        assert.ok(Math.abs(dash! - 1.5 * k) < 0.06, `${c.name} dash ${dash}`);
        assert.ok(Math.abs(gap! - 3 * k) < 0.06, `${c.name} gap ${gap}`);
        if (opt === "thin") {
          const other = c.thick === "top" ? "bottom" : "top";
          assert.equal(e[other]!["stroke-dasharray"], "1.5 3");
        }
      }
    });

    test(`${name} ${opt}: a presumed leaf that blocks keeps its fine dotted border, in its own ink`, () => {
      for (const c of CASES.filter((x) => !x.thick)) {
        const svg = draw(leaf(c, { tentative: true }), pal, opt);
        const r = rectOf(svg);
        assert.deepEqual(Object.keys(edgesOf(svg)), [], c.name);
        assert.equal(r["stroke"], inkOf(c.state, pal), c.name);
        assert.equal(Number(r["stroke-width"]), thinBorder(), c.name);
        assert.equal(r["stroke-dasharray"], "1.5 3", c.name);
      }
      // presumed FALSE with no NOT is byte-for-byte the weight look's presumed FALSE
      const p = box("dead", { tentative: true });
      assert.equal(draw(p, pal, opt), draw(p, pal, undefined, "weight"));
    });
  }

/* ----------------------------------------------------------------------- geometry */

for (const [name, pal] of WEIGHT_THEMES)
  test(`${name}: the halves meet at the midline with no gap, no overlap and no notch`, () => {
    const sw = litWireWidth();
    const thin = thinBorder();
    for (const c of CASES.filter((x) => x.thick)) {
      const e = edgesOf(draw(leaf(c), pal, "thin"));
      const otherHalf = c.thick === "top" ? "bottom" : "top";
      const halves = [
        { pts: vertices(e[c.thick!]!["d"]!), w: sw, isTop: c.thick === "top" },
        {
          pts: vertices(e[otherHalf]!["d"]!),
          w: thin,
          isTop: c.thick !== "top",
        },
      ];
      for (const { pts, w, isTop } of halves) {
        // each half starts and stops ON the midline, at the same y
        assert.equal(pts[0]!.y, MID, c.name);
        assert.equal(pts[pts.length - 1]!.y, MID, c.name);
        // the top half is wholly above the midline and the bottom half wholly below it
        for (const p of pts)
          assert.ok(isTop ? p.y <= MID : p.y >= MID, `${c.name}: ${p.y}`);
        // the outer edge of EACH half is the rect's own edge, whatever its width: flush,
        // so the step at the join is the stroke width changing and nothing else
        const xs = pts.map((p) => p.x);
        const ys = pts.map((p) => p.y);
        assert.ok(
          Math.abs(Math.min(...xs) - w / 2 - RECT.x) < 0.006,
          "left edge",
        );
        assert.ok(
          Math.abs(Math.max(...xs) + w / 2 - (RECT.x + RECT.w)) < 0.006,
          "right edge",
        );
        const far = isTop ? Math.min(...ys) - w / 2 : Math.max(...ys) + w / 2;
        assert.ok(
          Math.abs(far - (isTop ? RECT.y : RECT.y + RECT.h)) < 0.006,
          "top or bottom edge",
        );
      }
      assert.equal(
        e[c.thick!]!["d"]!.split(" ")[2],
        e[otherHalf]!["d"]!.split(" ")[2],
        "the midline, written the same way on both",
      );
      // butt caps, so a half stops at the midline and does not poke past it
      for (const h of [e["top"]!, e["bottom"]!])
        assert.equal(h["stroke-linecap"], "butt");
    }
  });

for (const [name, pal] of WEIGHT_THEMES)
  test(`${name}: the thin half also meets the thick one when both are the same box size as a real layout`, () => {
    // a rect that is not 100 x 30, from a real layout, with text-measured size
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
    const e = (h: "top" | "bottom") =>
      vertices(
        new RegExp(`data-half="${h}" d="([^"]*)"`).exec(
          sceneToSvg(sc, pal, { boxHalves: "thin" }),
        )![1]!,
      );
    const mid = (b.rect.y + b.rect.h / 2).toFixed(2);
    for (const h of ["top", "bottom"] as const) {
      const v = e(h);
      assert.equal(v[0]!.y.toFixed(2), mid);
      assert.equal(v[v.length - 1]!.y.toFixed(2), mid);
    }
  });

test("the wash rect is the whole box: the same x, y, width, height and radius as a FALSE box, so the click target and the corners are unchanged", () => {
  for (const [name, pal] of WEIGHT_THEMES)
    for (const opt of OPTIONS) {
      const plain = rectOf(draw(box("dead"), pal));
      for (const c of CASES) {
        const r = rectOf(draw(leaf(c), pal, opt));
        for (const k of ["x", "y", "width", "height", "rx"])
          assert.equal(r[k], plain[k], `${name} ${opt} ${c.name} ${k}`);
      }
    }
});

/* -------------------------------------------------------------- the click target */

test("the filled rect stays the click target, first on its line; the lines are inert", () => {
  for (const [name, pal] of WEIGHT_THEMES)
    for (const opt of OPTIONS) {
      const lines = draw(leaf(CASES[0]!), pal, opt).split("\n");
      assert.equal(
        lines.length,
        draw(leaf(CASES[0]!), pal, undefined, "weight").split("\n").length,
        "a box is still one output line",
      );
      const line = lines.find((l) => l.includes('data-fnid="1"'))!;
      assert.ok(line.startsWith('<rect data-fnid="1"'), `${name} ${opt}`);
      const r = rectOf(draw(leaf(CASES[0]!), pal, opt));
      assert.match(r["class"]!, /lad-clickable/);
      assert.equal(r["data-value"], "1");
      assert.ok(r["fill"] && r["fill"] !== "none");
      for (const e of Object.values(edgesOf(draw(leaf(CASES[0]!), pal, opt)))) {
        assert.equal(e["pointer-events"], "none");
        assert.equal(e["fill"], "none");
        assert.equal(e["data-for"], "1");
        assert.ok(!("data-fnid" in e), "a line is not a node");
      }
    }
});

/* ------------------------------------------------------------ the default and ink */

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

test("with no boxHalves the output is today's, bytes and all, whatever the scene carries", () => {
  for (const pal of [SCREEN_PALETTE, DARK_PALETTE, INK_PALETTE]) {
    assert.equal(sceneToSvg(MIXED, pal), sceneToSvg(MIXED, pal, {}));
    assert.equal(
      sceneToSvg(MIXED, pal, { boxState: "weight" }),
      sceneToSvg(MIXED, pal, { boxState: "weight", boxHalves: undefined }),
    );
  }
  // and today's is the plan-A emit: no edge line and no live wire anywhere
  for (const pal of [SCREEN_PALETTE, DARK_PALETTE]) {
    const svg = sceneToSvg(MIXED, pal);
    assert.ok(!svg.includes("lad-box-edge"));
    assert.ok(!svg.includes("onward"));
  }
});

test("boxHalves does nothing under the outline look: bytes identical, on every palette", () => {
  for (const pal of [SCREEN_PALETTE, DARK_PALETTE, INK_PALETTE])
    for (const opt of OPTIONS)
      assert.equal(
        sceneToSvg(MIXED, pal, { boxState: "outline", boxHalves: opt }),
        sceneToSvg(MIXED, pal, { boxState: "outline" }),
      );
});

test("the ink theme ignores boxHalves by default, by name or by palette, and still matches the committed fixture", () => {
  const fixture = JSON.parse(
    readFileSync(
      new URL("./fixtures/ink-before-box-weight.json", import.meta.url),
      "utf8",
    ),
  ) as { cases: { name: string; scene: Scene; svg: string }[] };
  assert.ok(fixture.cases.length >= 10);
  for (const c of fixture.cases)
    for (const opt of OPTIONS) {
      assert.equal(
        sceneToSvg(c.scene, "ink", { boxHalves: opt }),
        c.svg,
        c.name,
      );
      assert.equal(
        sceneToSvg(c.scene, INK_PALETTE, { boxHalves: opt }),
        c.svg,
        c.name,
      );
    }
  for (const opt of OPTIONS)
    assert.equal(
      sceneToSvg(MIXED, "ink", { boxHalves: opt }),
      sceneToSvg(MIXED, "ink"),
    );
});

test("a caller who asks the ink palette for the weight look explicitly gets the halves too: boxHalves follows the resolved look", () => {
  for (const opt of OPTIONS) {
    const svg = sceneToSvg(MIXED, INK_PALETTE, {
      boxState: "weight",
      boxHalves: opt,
    });
    assert.ok(svg.includes("lad-box-edge"));
    assert.notEqual(
      svg,
      sceneToSvg(MIXED, INK_PALETTE, { boxState: "weight" }),
    );
  }
});

test("a caller's own palette spread from ink is not the ink theme, so boxHalves applies to it", () => {
  const mine: Palette = { ...INK_PALETTE };
  assert.ok(
    sceneToSvg(MIXED, mine, { boxHalves: "bare" }).includes("lad-box-edge"),
  );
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
const wireInk = (sc: Scene, pal: Palette, opts = {}) =>
  /polyline[^>]* stroke="([^"]+)"/.exec(sceneToSvg(sc, pal, opts))![1];

for (const [name, pal] of WEIGHT_THEMES) {
  test(`${name}: the wire from a negated FALSE leaf to its bubble is drawn live with a half, and open without`, () => {
    const sc = wireScene("open", "closed");
    const live = wireScene("closed", undefined);
    for (const opt of OPTIONS) {
      assert.equal(
        sceneToSvg(sc, pal, { boxHalves: opt }),
        sceneToSvg(live, pal, { boxHalves: opt }),
        "drawn exactly as a lit wire",
      );
      assert.equal(wireWidth(sc, pal, { boxHalves: opt }), litWireWidth());
    }
    // without the option: untouched, still the open (thin) wire
    assert.equal(
      wireWidth(sc, pal),
      wireWidth(wireScene("open", undefined), pal),
    );
    assert.equal(
      sceneToSvg(sc, pal),
      sceneToSvg(wireScene("open", undefined), pal),
    );
  });

  test(`${name}: the stronger of the two flows wins; a streamer onward lifts an open wire to a streamer`, () => {
    const o = { boxHalves: "bare" as const };
    // NOT(TRUE): the leaf conducts to the bubble (closed) and the NOT passes nothing on
    assert.equal(
      sceneToSvg(wireScene("closed", "open"), pal, o),
      sceneToSvg(wireScene("closed", undefined), pal, o),
    );
    // leaf blocks, NOT conducts on local closure only
    assert.equal(
      sceneToSvg(wireScene("open", "streamer"), pal, o),
      sceneToSvg(wireScene("streamer", undefined), pal, o),
    );
    // nothing lit either side: unchanged
    assert.equal(
      sceneToSvg(wireScene("open", "open"), pal, o),
      sceneToSvg(wireScene("open", undefined), pal, o),
    );
    // current display off: no flow, no change
    assert.equal(
      sceneToSvg(wireScene(undefined, undefined), pal, o),
      sceneToSvg(wireScene(undefined, undefined), pal),
    );
  });
}

test("only the one wire changes: in a real layout, with a half, every line but the boxes and that wire is today's", () => {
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
  const base = sceneToSvg(sc, "screen").split("\n");
  for (const opt of OPTIONS) {
    const l = sceneToSvg(sc, "screen", { boxHalves: opt }).split("\n");
    assert.equal(l.length, base.length);
    let boxes = 0;
    let wires = 0;
    l.forEach((line, i) => {
      if (line === base[i]) return;
      if (line.startsWith("<rect data-fnid=")) boxes++;
      else if (line.startsWith("<polyline")) wires++;
      else
        assert.fail(
          `line ${i} changed and is neither a box nor a wire: ${line}`,
        );
    });
    assert.equal(boxes, 3, "TRUE, NOT(FALSE) and TRUE all draw halves now");
    assert.equal(
      wires,
      1,
      "the NOT(FALSE) leaf's wire to its bubble, and no other",
    );
  }
  assert.equal(
    JSON.stringify(sc),
    before,
    "a render-time choice: no scene is mutated",
  );
});

test("a negated leaf deep inside a group is not marked by layout, so with a half it is the plain-leaf rule", () => {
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
  const svg = sceneToSvg(sc, "screen", { boxHalves: "thin" });
  // a is TRUE with no NOT immediately round it: top half. b is FALSE with none: no line.
  const halves = [...svg.matchAll(/data-for="(\d+)" data-half="(\w+)"/g)].map(
    (m) => [m[1], m[2]],
  );
  assert.deepEqual(halves.sort(), [
    ["2", "bottom"],
    ["2", "top"],
  ]);
});
