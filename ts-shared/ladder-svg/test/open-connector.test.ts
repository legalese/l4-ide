/**
 * A wire that carries no current is thin all the way (DESIGN section 20, "an open connector").
 *
 * Meng, looking at the Box Border Weight page, 2026-11-30, on "A rung that stops: TRUE, then
 * NOT(TRUE)": "there is a brief thin line and then it goes thick again, between the NOT circle
 * and 'the fee was paid'. it might be safe to make that segment just thin all the way through so
 * it doesn't look like current is flowing out of the NOT circle."
 *
 * The wire out of the circle was two pieces in series: the circle's own stub, open (1.1 px, the
 * open wire's ink), and then the connector into the next box, a streamer (2.3 px, slate) only
 * because the box it runs into is TRUE on its own. The layout now tags such a connector
 * (`unfed`), and the weight look draws it as an open wire. The box's own thick half is not
 * touched: the open-wire exception already gives a TRUE box fed by an open wire the streamer's
 * slate, which is what it wore before.
 *
 * Every test below draws a real layout and reads the wires off the emitted SVG, in the order
 * they run along the rung, so that a piece that is not named here cannot change unseen.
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
import { layout, defaultViewSpec, estimateMetrics } from "@repo/ladder-core";
import type {
  Scene,
  IRExpr,
  NodeId,
  UBoolValue,
  ViewSpec,
} from "@repo/ladder-core";

const THEMES: readonly (readonly [string, Palette])[] = [
  ["screen", SCREEN_PALETTE],
  ["dark", DARK_PALETTE],
];

const leaf = (id: number, label = `l${id}`): IRExpr => ({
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
const draw = (body: IRExpr, vs: Partial<ViewSpec>): Scene =>
  layout(
    { id: 0, name: "f", params: [], body },
    defaultViewSpec({ showCurrent: true, ...vs }),
    estimateMetrics,
  );

const attrs = (tag: string): Record<string, string> =>
  Object.fromEntries(
    [...tag.matchAll(/ ([\w-]+)="([^"]*)"/g)].map((a) => [a[1]!, a[2]!]),
  );

/** Every straight wire of an SVG, left to right: where it starts and ends, how wide, what ink. */
const wires = (svg: string) =>
  [...svg.matchAll(/<polyline class="lad-wire[^>]*\/>/g)]
    .map((m) => {
      const a = attrs(m[0]);
      const pts = a["points"]!.split(" ").map(
        (p) => p.split(",").map(Number) as [number, number],
      );
      return {
        x0: pts[0]![0],
        x1: pts[pts.length - 1]![0],
        width: Number(a["stroke-width"]),
        ink: a["stroke"]!,
      };
    })
    .sort((p, q) => p.x0 - q.x0);
/** The thick half line of the box with this id. */
const half = (svg: string, id: number) => {
  const m = svg.match(
    new RegExp(`<path class="lad-box-edge" data-for="${id}"[^>]*/>`),
  );
  assert.ok(m, `box ${id} has a half line`);
  const a = attrs(m[0]);
  return { width: Number(a["stroke-width"]), ink: a["stroke"]! };
};

/** What the pieces of a rung should be, named by flow, as a palette draws them. */
type Piece =
  | "made"
  | "made-provisional"
  | "closed"
  | "streamer"
  | "open"
  | "dead";
const WIDTH: Record<Piece, number> = {
  made: 3.4,
  dead: 3.4,
  "made-provisional": 3.4,
  closed: 3.4,
  streamer: 2.3,
  open: 1.1,
};
const inkOf = (pal: Palette, p: Piece) =>
  ({
    made: pal.wireMade,
    dead: pal.dead,
    "made-provisional": pal.wireMadeProvisional,
    closed: pal.wireClosed,
    streamer: pal.wireStreamer,
    open: pal.wireOpen,
  })[p];
const expectPieces = (
  svg: string,
  pal: Palette,
  want: Piece[],
  what: string,
) => {
  const got = wires(svg);
  assert.deepEqual(
    got.map((w) => [w.width, w.ink]),
    want.map((p) => [WIDTH[p], inkOf(pal, p)]),
    `${what}: the wires, left to right (${got.map((w) => `${w.x0}-${w.x1}`).join(", ")})`,
  );
};

// The five rungs of the Box Border Weight page, with its words.
const over18 = leaf(2, "the applicant is over 18");
const watch = leaf(4, "the applicant is on a watchlist");
const fee5 = leaf(5, "the fee was paid");
const notWatch = () => not(3, watch);
const rungTnt = () => and(1, [over18, notWatch(), fee5]);
const stop = () => draw(rungTnt(), { valuation: val([2, T], [4, T], [5, T]) });
const lit = () => draw(rungTnt(), { valuation: val([2, T], [4, F], [5, T]) });
const incomplete = () =>
  draw(
    and(1, [
      over18,
      leaf(3, "the applicant is a resident"),
      leaf(4, "the fee was paid"),
    ]),
    {
      valuation: val([2, T], [3, F], [4, T]),
    },
  );
const presumed = () =>
  draw(and(1, [over18, leaf(3, "the fee was paid")]), {
    valuation: val([2, T]),
    defaults: val([3, T]),
    provenance: new Map([[3, "default" as const]]),
  });

for (const [name, pal] of THEMES) {
  test(`${name}: a rung that stops, TRUE then NOT(TRUE) then TRUE: the wire out of the circle is one thin open wire to the next box`, () => {
    const svg = sceneToSvg(stop(), pal);
    // rail in, connector to the NOT, lead-in, leaf to circle, [stub, connector into the box], rail out
    expectPieces(
      svg,
      pal,
      ["closed", "closed", "closed", "closed", "open", "open", "open"],
      "stop",
    );
    const w = wires(svg);
    const stub = w[4]!;
    const conn = w[5]!;
    assert.equal(stub.x1, conn.x0, "the stub ends where the connector starts");
    assert.equal(stub.width, 1.1);
    assert.equal(conn.width, stub.width, "no change of width");
    assert.equal(conn.ink, stub.ink, "no change of ink");
    assert.equal(conn.ink, pal.wireOpen, "the open wire's own ink");
    // the box keeps the slate half line it had: the streamer's, not the open wire's own grey
    assert.deepEqual(half(svg, 5), { width: 3.4, ink: pal.wireStreamer });
    assert.deepEqual(half(svg, 2), { width: 3.4, ink: pal.wireClosed });
  });

  test(`${name}: the lit rung, TRUE then NOT(FALSE) then TRUE, is unchanged: every piece lit`, () => {
    const svg = sceneToSvg(lit(), pal);
    // the wire out of a FALSE leaf into its NOT is drawn lit in the leaf's own ink (`dead`)
    expectPieces(
      svg,
      pal,
      ["made", "made", "made", "dead", "made", "made", "made"],
      "lit",
    );
    assert.deepEqual(half(svg, 5), { width: 3.4, ink: pal.wireMade });
    assert.deepEqual(half(svg, 2), { width: 3.4, ink: pal.wireMade });
  });

  test(`${name}: the presumed rung is unchanged: live current into a presumed box is capped at a streamer, not thinned`, () => {
    const svg = sceneToSvg(presumed(), pal);
    expectPieces(
      svg,
      pal,
      ["made-provisional", "streamer", "streamer"],
      "presumed",
    );
    assert.deepEqual(half(svg, 3), { width: 3.4, ink: pal.wireStreamer });
  });
}

for (const [name, pal] of THEMES) {
  test(`${name}: the incomplete rung, TRUE, FALSE, TRUE: the connector into the last box is still a streamer (unchanged by the NOT-circle rule)`, () => {
    const svg = sceneToSvg(incomplete(), pal);
    expectPieces(
      svg,
      pal,
      ["closed", "closed", "streamer", "open"],
      "incomplete",
    );
    assert.deepEqual(half(svg, 4), { width: 3.4, ink: pal.wireStreamer });
  });
}

test("the outline look and the ink theme keep the streamer on the connector after a NOT that stops", () => {
  // current display is the same; only the weight look thins the connector
  for (const [name, pal] of THEMES) {
    const svg = sceneToSvg(stop(), pal, { boxState: "outline" });
    const w = wires(svg);
    assert.equal(w[5]!.width, 2.3, `${name}, outline look`);
    assert.equal(w[5]!.ink, pal.wireStreamer, `${name}, outline look`);
  }
  const ink = wires(sceneToSvg(stop(), "ink"));
  assert.equal(ink[5]!.width, 2.3, "ink theme");
  assert.equal(ink[5]!.ink, INK_PALETTE.wireStreamer, "ink theme");
});
