/**
 * Scene IR -> SVG string (DESIGN §4). Canonical text is <text>/<tspan> so the same
 * emit feeds screen AND print (§4.4). The palette maps state -> ink; no second layout.
 *
 * The `@repo/ladder-core` import below is deliberately `import type`: the Scene IR is a
 * *contract*, not a library, so this backend carries no runtime dependency on the layout
 * engine. (`controller.ts` is the one module in the package that does — see index.ts.)
 *
 * Seam S8: this file contains NO colour literals. Every colour it can emit is a named field
 * of `Palette` (`palette.ts`), and `test/palette.test.ts` scans this source to keep that
 * true.
 *
 * S8 itself was byte-identical to its pre-S8 output. This file is NO LONGER byte-identical
 * to S8's, and deliberately: DESIGN §26.1's fix gives the `dead` state its own ink and wash,
 * where before it fell through to `inert` and a tested-and-false element drew exactly like a
 * never-asked one. Default screen and print output both move. What did NOT change is the
 * shape of the contract — `sceneToSvg(scene)`, `(scene, "screen")` and `(scene,
 * SCREEN_PALETTE)` are still the same string, character for character.
 *
 * A second deliberate move, ruled 2026-11-28 (DESIGN §6): on every palette but `INK_PALETTE`
 * a box's outline carries its value by weight (see `BoxState`), so the default screen and
 * dark output moved again. The ink look did not: it is byte-identical to what it was.
 *
 * A third, ruled the same day after Meng saw the pictures (DESIGN §6): the thick line of a
 * LEAF box is drawn on one half of its outline only, with nothing on the other half, so it
 * reads as current running through the box (see `BoxState`). A fourth, the same day: a TRUE
 * box's thick half is in the colour of the wire into the box (where that wire is an open one
 * the streamer's, a decision of Claude's pending Meng's review: item 3 below). A fifth, the
 * same day: the NOT circle takes its wires' colours, its fill
 * the colour of the wire into it and its ring that of the wire out of it, and the wire from
 * a FALSE negated leaf to its NOT is drawn lit in the box's own ink; these move the default
 * screen and dark output for every NOT drawn with current shown (see `BoxState`).
 */
import type {
  Scene,
  ScenePrim,
  State,
  Theme,
  Flow,
  NodeId,
  Pt,
} from "@repo/ladder-core";
import {
  paletteFor,
  panelShade,
  panelBackdrop,
  INK_PALETTE,
} from "./palette.js";
import type { Palette } from "./palette.js";

// current-flow style (DESIGN §20): closed (leader) thick+dark, streamer (local
// closure) medium, open thin+light.
//
// When the circuit is MADE end to end (`Scene.complete`), a closed run takes `wireMade`
// instead of `wireClosed`, and `wireMadeProvisional` when the making rests on assumptions.
// Width is deliberately unchanged — see those two palette fields for why colour carries it.
const flowStroke = (
  f: Flow,
  p: Palette,
  complete = false,
  provisional = false,
  panels = false,
) =>
  f === "closed"
    ? complete
      ? provisional
        ? p.wireMadeProvisional
        : p.wireMade
      : p.wireClosed
    : f === "streamer"
      ? p.wireStreamer
      : panels
        ? p.wireOpenPanel
        : p.wireOpen;
const flowWidth = (f: Flow) =>
  f === "closed" ? 3.4 : f === "streamer" ? 2.3 : 1.1;

/** How strongly a flow is drawn, for taking the stronger of two. */
const FLOW_RANK: Readonly<Record<Flow, number>> = {
  open: 0,
  streamer: 1,
  closed: 2,
};

/** A box's thin border: every box in the `"outline"` look, and an unknown box in `"weight"`. */
const BOX_STROKE = 1.5;
/** The fine dot a tentative box (§22) is drawn with: dash and gap, at BOX_STROKE wide. */
const TENT_DASH: readonly [number, number] = [1.5, 3];
/** Corner radius of a box. */
const BOX_RX = 7;
/**
 * Radius of a NOT circle, the layout's `NOT_R` (`PIXEL_GEOMETRY.NOT_R` in `@repo/ladder-core`):
 * the wire into the circle ends, and the wire out starts, this far from its centre. This file
 * imports `@repo/ladder-core` for types only, so it cannot read the layout's value; the two
 * are kept equal by the test "BUBBLE_R is the layout's NOT_R" in `test/bubble-ink.test.ts`,
 * which is why this is exported.
 */
export const BUBBLE_R = 5;
/**
 * The ring of a NOT circle in the weight look: 2.4 px, thicker than today's 1.5 px outline
 * because a ring only a pixel and a half wide does not read as a second colour on a circle
 * 11.5 px across. It is drawn inside today's outer edge, so the circle does not grow.
 * Decided by Claude 2026-11-28, pending Meng's review; not part of his ruling on the circle.
 */
const RING_STROKE = 2.4;
/** The border of a TRUE box in the `"weight"` look: as thick as a live current wire, read off the wire. */
const THICK_STROKE = flowWidth("closed");

/**
 * What a box's OUTLINE says about its value. Ruled on 2026-11-28 (DESIGN §6): the light and
 * dark looks draw `"weight"`, and the ink look keeps the outline it had.
 *
 *  - `"weight"`   A folded group (role `placeholder`): TRUE has a border as thick as a lit
 *                 wire all round, UNKNOWN has the thin border it has always had, FALSE has
 *                 none. The pale washes stay, so a FALSE box is still painted (never
 *                 `fill="none"`) and still a click target. A LEAF box is not drawn so: the
 *                 thick line is drawn on one HALF of the outline only (the half above, or
 *                 below, the box's horizontal midline), so that it shows current running
 *                 through the box; the other half has no line. A leaf CONDUCTS when it is
 *                 TRUE with no NOT immediately round it (`box.negated` absent), which takes
 *                 the TOP half, or FALSE with a NOT immediately round it (`box.negated`),
 *                 which the NOT turns into a conductor and which takes the BOTTOM half. A
 *                 leaf that BLOCKS (FALSE with no NOT, TRUE under a NOT) has no thick line:
 *                 it is bare, or fine-dotted when presumed, in its own ink, and a TRUE leaf
 *                 under a NOT keeps its green wash. An UNKNOWN leaf keeps the thin
 *                 border. The decision's own box (role `head`) is drawn exactly as a leaf
 *                 is. The thick half of a TRUE leaf takes the colour of the wire drawn into
 *                 the box (ruled by Meng, 2026-11-28: "a true box's border should use the
 *                 wire's colour, so the current reads as one colour"; see `wireEnds`), except where that
 *                 wire is open, item 3. The
 *                 wire from a negated leaf to its NOT's bubble is drawn at the stronger of
 *                 its own flow and `wire.onward`, so current is seen to reach the bubble and
 *                 keep going; when the leaf is FALSE that wire is in the box's own border
 *                 ink (`dead`), and the wire past the bubble is the live wire's colour.
 *  - `"outline"`  every box has a 1.5 border in its state's ink, over the state's wash: the
 *                 look before 2026-11-28.
 *
 * The default is `"outline"` when the palette is `INK_PALETTE` (so the theme name `"ink"`
 * too) and `"weight"` for every other palette. The test is the palette's identity, so a
 * caller's own `Palette`, even one spread from `INK_PALETTE`, gets `"weight"`; a caller who
 * wants the old look on any palette passes `{ boxState: "outline" }`.
 *
 * The dashed ELIMINABLE ghost box and call panels are drawn as before in both looks, and a
 * presumed value (§22) keeps its dotted outline: a presumed-TRUE leaf has a dotted thick
 * half, a presumed-FALSE one the fine dotted border it had. Decided by Claude 2026-11-28,
 * pending Meng's review, none of it part of the ruling:
 *  1. The thick border is drawn INSIDE the rect (outer edge = the rect's edge), so ports,
 *     layout and `scene.size` are those of the outline look. A centred 3.4 would spill 1.7
 *     into the wires that meet the box.
 *  2. A TENTATIVE (§22) box keeps its fine dots: a presumed-FALSE box would otherwise lose
 *     a cue that it is a presumption (the tag is the other), so it keeps the dotted 1.5
 *     border it had; a presumed-TRUE folded group is thick AND dotted all round, a
 *     presumed-TRUE leaf not under a NOT has a dotted thick half, and a presumed-TRUE leaf
 *     under a NOT has the fine dotted border, in the `live` ink; the dots are scaled with
 *     the stroke.
 *  3. The thick half of a TRUE leaf is `live` only where no wire is drawn into the box, and
 *     where the wire into the box is an OPEN one (the leader has not arrived and nothing
 *     beside the box is closed, or the wire is an unfed connector, DESIGN section 20) it is the streamer's slate, not the open wire's own grey,
 *     which is too faint on the box's wash (the open-wire exception: decided by Claude
 *     2026-11-29, pending Meng's review).
 *     The other lines keep their state ink: the thin UNKNOWN border, the all-round border of
 *     a folded group (plan A, unsettled) and the thick bottom half of a FALSE leaf under a
 *     NOT, which is the `dead` ink, as is the wire from that box to its NOT.
 *  4. A folded placeholder follows the plan-A rule by its value; while unknown it keeps its
 *     bluish `placeholderFill`, which says "this is a fold", not a state.
 *  5. A TRUE leaf under a NOT keeps its own green wash.
 */
export type BoxState = "weight" | "outline";

/** Options on the emit. Every field defaults as its own comment says. */
export interface RenderOpts {
  /** What the box outline says; see `BoxState`. */
  readonly boxState?: BoxState;
}

/**
 * One half of a box's border as an open path of stroke width `sw`: the top half (the top
 * edge, the upper half of each side and the two upper corners) or the bottom half, from
 * the box's horizontal midline round to the midline on the other side. It runs INSET by
 * `sw / 2`, so its outer edge is the rect's own edge whatever `sw` is, and it keeps the
 * outer corner radius (`BOX_RX`, or half the height for a case chip). Both halves of one box start and stop at the same `y`,
 * so two of them, drawn with butt caps, meet at the midline with no gap and no overlap.
 */
function halfPath(
  r: { x: number; y: number; w: number; h: number },
  half: "top" | "bottom",
  sw: number,
  rx: number = BOX_RX,
): string {
  const i = sw / 2;
  const rr = Math.max(0, Math.min(rx - i, r.h / 2 - i, r.w / 2 - i));
  const [x0, x1] = [r.x + i, r.x + r.w - i];
  const [y0, y1] = [r.y + i, r.y + r.h - i];
  const ym = r.y + r.h / 2;
  const f = (n: number) => n.toFixed(2);
  const arc = (x: number, y: number) =>
    `A ${f(rr)} ${f(rr)} 0 0 1 ${f(x)} ${f(y)}`;
  return half === "top"
    ? `M ${f(x0)} ${f(ym)} V ${f(y0 + rr)} ${arc(x0 + rr, y0)} H ${f(x1 - rr)} ${arc(x1, y0 + rr)} V ${f(ym)}`
    : `M ${f(x1)} ${f(ym)} V ${f(y1 - rr)} ${arc(x1 - rr, y1)} H ${f(x0 + rr)} ${arc(x0, y1 - rr)} V ${f(ym)}`;
}

// Four states, four inks. `dead` used to fall through to `p.inert` here, which meant
// `p.dead` was never read at all — the palette entry existed and the renderer ignored it,
// so a tested-and-false element emitted byte-identical SVG to a never-asked one.
const strokeFor = (s: State, p: Palette) =>
  s === "live"
    ? p.live
    : s === "eliminable"
      ? p.ghost
      : s === "dead"
        ? p.dead
        : p.inert;

// …and four interiors. `inert` is the plain box fill (an empty box for an open question)
// and `eliminable` keeps its own; only `live` and `dead` need a wash of their own.
const fillFor = (s: State, p: Palette) =>
  s === "live"
    ? p.liveFill
    : s === "dead"
      ? p.deadFill
      : s === "eliminable"
        ? p.eliminableFill
        : p.boxFill;

/** Compile-time exhaustiveness: a `never` argument means every case was handled; what it
 *  draws, if a hand-built scene gets past the types, is nothing. */
const exhaustive = (_unhandled: never): string => "";

const esc = (t: string) =>
  t.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

/** How a wire or curve is drawn: its flow (what sets its width) and its stroke. */
interface Drawn {
  flow: Flow;
  ink: string;
}
type WireLike = Extract<ScenePrim, { kind: "wire" | "curve" }>;
/**
 * How the drawing finds the wires next to a box or a NOT circle. `drawn` is the one place that
 * says how a wire or curve is stroked: `prim` draws every wire with it, and the box and the
 * circle read their colours off it, so they cannot drift from the wires they sit between (one
 * deliberate exception: a TRUE box fed only by an open wire, see `prim`).
 * `into` and `from` are the wire that ends, or starts, at a port: see `wireEnds`.
 */
interface Links {
  drawn(q: WireLike): Drawn | undefined;
  into(port: Pt): Drawn | undefined;
  from(port: Pt): Drawn | undefined;
}

/**
 * Which drawn wire ENDS, or STARTS, at a point: how a box finds the wire that carries current
 * into it, and a NOT circle the wires it sits between. Every wire and curve of the scene that
 * is drawn in a flow is indexed by its last point (a curve's `to`) and by its first (`from`).
 * A box's in-port is the middle of its left edge, and a circle's two ports are a radius to the
 * left and right of its centre, where the layout joins the wires it draws there (it builds
 * each from the child's own port, so the two are the same number). Only a wire with a flow
 * counts: with current display off no wire has one. When several end (or start) at a point,
 * the strongest flow wins. Returns `undefined` when no such wire is drawn.
 */
function wireEnds(
  prims: readonly ScenePrim[],
  drawn: (q: WireLike) => Drawn | undefined,
): Pick<Links, "into" | "from"> {
  interface At extends Drawn {
    x: number;
    y: number;
  }
  const mk = () => new Map<number, At[]>();
  const ends = mk();
  const starts = mk();
  const add = (m: Map<number, At[]>, pt: Pt, d: Drawn | undefined) => {
    if (!d) return;
    const k = Math.round(pt.x);
    const g = m.get(k);
    const e = { x: pt.x, y: pt.y, ...d };
    if (g) g.push(e);
    else m.set(k, [e]);
  };
  for (const q of prims) {
    if (q.kind === "wire" && q.path.length > 0) {
      const d = drawn(q);
      add(ends, q.path[q.path.length - 1]!, d);
      add(starts, q.path[0]!, d);
    } else if (q.kind === "curve") {
      const d = drawn(q);
      add(ends, q.to, d);
      add(starts, q.from, d);
    }
  }
  const TOL = 0.01;
  const look = (m: Map<number, At[]>) => (port: Pt) => {
    let best: Drawn | undefined;
    for (const k of [
      Math.round(port.x) - 1,
      Math.round(port.x),
      Math.round(port.x) + 1,
    ])
      for (const e of m.get(k) ?? [])
        if (
          Math.abs(e.x - port.x) < TOL &&
          Math.abs(e.y - port.y) < TOL &&
          (!best || FLOW_RANK[e.flow] >= FLOW_RANK[best.flow])
        )
          best = e;
    return best;
  };
  return { into: look(ends), from: look(starts) };
}

function prim(
  p: ScenePrim,
  pal: Palette,
  complete = false,
  provisional = false,
  panelDepth = 0,
  boxState: BoxState,
  links: Links,
): string {
  switch (p.kind) {
    case "panel":
      // A call drawn expanded in place: a filled rounded panel, shaded by layer, darkest
      // outside. Its name is a separate `panel` text prim, which carries the fold act.
      return `<rect class="lad-panel" data-panel="${p.id}" x="${p.at.x.toFixed(1)}" y="${p.at.y.toFixed(1)}" width="${p.w.toFixed(1)}" height="${p.h.toFixed(1)}" rx="12" fill="${panelShade(pal, p.depth, panelDepth)}" stroke="${pal.panelEdge}" stroke-width="1"><title>${esc(p.label)}</title></rect>`;
    case "box": {
      const { x, y, w, h } = p.rect;
      // A CONSIDER's case chip is a pill, as the editor draws it.
      const RX = p.role === "chip" ? +(h / 2).toFixed(1) : BOX_RX;
      const a = ` data-fnid="${p.id}"${actAttr(p.act)} class="lad-box${p.act ? " lad-clickable" : ""}"`;
      if (p.state === "eliminable")
        return `<rect${a} x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${w.toFixed(1)}" height="${h.toFixed(1)}" rx="${RX}" fill="${pal.eliminableFill}" stroke="${pal.ghost}" stroke-width="${BOX_STROKE}" stroke-dasharray="5 4" opacity="0.9"/>`;
      // A folded placeholder keeps its own bluish neutral ONLY while its value is unknown;
      // once it has one, the state wash wins — a fold must not hide the verdict it stands in
      // for, which is the whole point of being able to pin a folded group (§19).
      const fill =
        p.role === "placeholder" && p.state === "inert"
          ? pal.placeholderFill
          : fillFor(p.state, pal);
      if (boxState === "weight" && p.state !== "inert") {
        // A tentative box keeps its fine dots in the weight look, scaled with its stroke.
        const dash = (sw: number) =>
          p.tentative
            ? ` stroke-dasharray="${TENT_DASH.map((v) => +((v * sw) / BOX_STROKE).toFixed(1)).join(" ")}"`
            : "";
        const rect = (
          r: { x: number; y: number; w: number; h: number },
          rx: number,
          rest: string,
        ) =>
          `<rect${a} x="${r.x.toFixed(1)}" y="${r.y.toFixed(1)}" width="${r.w.toFixed(1)}" height="${r.h.toFixed(1)}" rx="${rx}" fill="${fill}"${rest}/>`;
        if (p.role !== "placeholder") {
          // A leaf's thick line is one half of its outline, and the decision's own box (role
          // `head`) is drawn exactly like a leaf. A leaf conducts when it is TRUE
          // with no NOT round it, or FALSE under the NOT drawn immediately round it. One that
          // blocks has no thick line: it is bare, or has the fine dotted border of a
          // presumption, in its own ink (`dead` for a FALSE leaf, `live` for a TRUE leaf
          // under a NOT, which also keeps its green wash).
          const conducts = p.negated ? p.state === "dead" : p.state === "live";
          const ink = strokeFor(p.state, pal);
          if (!conducts)
            return rect(
              p.rect,
              RX,
              p.tentative
                ? ` stroke="${ink}" stroke-width="${BOX_STROKE}"${dash(BOX_STROKE)}`
                : "",
            );
          // the wash is the whole rect and the click target; the line is a sibling on top
          const half = p.negated ? "bottom" : "top";
          // The thick top half of a TRUE box is the current running through it, so it takes
          // the colour of the wire that carries the current INTO the box (Meng, 2026-11-28:
          // "a true box's border should use the wire's colour, so the current reads as one
          // colour"). That is the wire the renderer draws ending at the box's in-port, in
          // the stroke `links.drawn` gives it there, so the two cannot drift, save in the
          // one case below: `wireMade` in a made circuit, `wireMadeProvisional` where the
          // making rests on assumptions, `wireClosed` where the circuit is not complete,
          // `wireStreamer` where the leader has not arrived, the box conducts on its own and the
          // wire into it is a streamer (a wire from a leaf box or a NOT that passes nothing, into
          // a TRUE leaf drawn as a box, is open instead, and the half is then the same slate: see
          // below).
          // A box with no wire drawn into it (current display off, or nothing ending at its
          // in-port) keeps `pal.live`.
          // One exception, decided by Claude 2026-11-29, pending Meng's review (landed in
          // PR 901): where the wire into the box is an OPEN
          // one (flow `open`: the leader has not arrived and nothing beside the box is
          // closed, or the wire is an unfed connector, DESIGN section 20; the circuit may
          // still be made elsewhere) the half takes the streamer's
          // slate and not the open wire's own grey, which against the box's own green wash is
          // 1.25:1 on the light look and 1.50:1 on the dark one (`wireOpenPanel`, in a
          // diagram with panels: 2.31 and 1.95), a bar too faint to read as a line. The test
          // is the wire's flow, not its ink, so both open inks are caught. The streamer's
          // slate is what a box that conducts on its own already wears when the leader has
          // not arrived (DESIGN section 6).
          // The thick bottom half of a FALSE box under a NOT keeps the `dead` ink (decided by
          // Claude, DESIGN section 6; not ruled).
          const into = p.negated ? undefined : links.into({ x, y: y + h / 2 });
          const lineInk = into
            ? into.flow === "open"
              ? flowStroke("streamer", pal)
              : into.ink
            : ink;
          return (
            rect(p.rect, RX, "") +
            `<path class="lad-box-edge" data-for="${p.id}" data-half="${half}" d="${halfPath(p.rect, half, THICK_STROKE, RX)}" fill="none" stroke="${lineInk}" stroke-width="${THICK_STROKE}" stroke-linecap="butt"${dash(THICK_STROKE)} pointer-events="none"/>`
          );
        }
        if (p.state === "live") {
          // TRUE folded group (role `placeholder`; the decision's own box and every leaf
          // went through the halves branch above): a border as thick as a lit wire all
          // round, INSET so the outer edge is the rect's own
          const i = THICK_STROKE / 2;
          return rect(
            { x: x + i, y: y + i, w: w - THICK_STROKE, h: h - THICK_STROKE },
            Math.max(0, RX - i),
            ` stroke="${pal.live}" stroke-width="${THICK_STROKE}"${dash(THICK_STROKE)}`,
          );
        }
        // FALSE: no border — unless it is a presumption, which keeps its fine dots
        return rect(
          p.rect,
          RX,
          p.tentative
            ? ` stroke="${pal.dead}" stroke-width="${BOX_STROKE}"${dash(BOX_STROKE)}`
            : "",
        );
      }
      // UNKNOWN in the weight look, and every state in the outline look: a thin border in the
      // state's ink. tentative (DESIGN §22): fine dots + normal ink — a presumption, not a
      // ghost. Finer dash (1.5 3) distinguishes it from eliminable's coarser dashes (5 4).
      const tent = p.tentative
        ? ` stroke-dasharray="${TENT_DASH.join(" ")}"`
        : "";
      return `<rect${a} x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${w.toFixed(1)}" height="${h.toFixed(1)}" rx="${RX}" fill="${fill}" stroke="${strokeFor(p.state, pal)}" stroke-width="${BOX_STROKE}"${tent}/>`;
    }
    case "wire": {
      const d = p.path
        .map((pt) => `${pt.x.toFixed(1)},${pt.y.toFixed(1)}`)
        .join(" ");
      const cls = `class="lad-wire${p.act ? " lad-clickable" : ""}"${actAttr(p.act)}`;
      const dw = links.drawn(p);
      if (dw)
        return `<polyline ${cls} points="${d}" fill="none" stroke="${dw.ink}" stroke-width="${flowWidth(dw.flow)}"/>`;
      const dash = p.state === "eliminable" ? ' stroke-dasharray="5 4"' : "";
      const col = p.role === "rail" ? pal.rail : strokeFor(p.state, pal);
      const op = p.state === "eliminable" ? ' opacity="0.9"' : "";
      return `<polyline ${cls} points="${d}" fill="none" stroke="${col}" stroke-width="1.5"${dash}${op}/>`;
    }
    case "curve": {
      const d = `M ${p.from.x.toFixed(1)},${p.from.y.toFixed(1)} C ${p.c1.x.toFixed(1)},${p.c1.y.toFixed(1)} ${p.c2.x.toFixed(1)},${p.c2.y.toFixed(1)} ${p.to.x.toFixed(1)},${p.to.y.toFixed(1)}`;
      const cls = `class="lad-wire${p.act ? " lad-clickable" : ""}"${actAttr(p.act)}`;
      const dc = links.drawn(p);
      if (dc)
        return `<path ${cls} d="${d}" fill="none" stroke="${dc.ink}" stroke-width="${flowWidth(dc.flow)}"/>`;
      const dash = p.state === "eliminable" ? ' stroke-dasharray="5 4"' : "";
      const op = p.state === "eliminable" ? ' opacity="0.9"' : "";
      return `<path ${cls} d="${d}" fill="none" stroke="${strokeFor(p.state, pal)}" stroke-width="1.5"${dash}${op}/>`;
    }
    case "coil": {
      // §25.4 — the right-hand half of a rung, which we have never drawn until now.
      // LIT is the whole point: count the lit lamps and you have the verdict. Neither
      // lit ⇒ N/A (the scope did not conduct) or undetermined.
      //
      // A lamp lit under `Scene.provisional` is drawn HOLLOW, in a muted ink, with the
      // label still italic. An `Implies` body is never `complete` — it has two sinks, not
      // one (§25.4) — so the muted-green wire treatment above can never fire on a rule,
      // and a rule is precisely the diagram where a soft verdict matters most: a grounding
      // knob can walk a reader from "undetermined" to a lit IN BREACH lamp with no new
      // facts, and the lamp must not report that in the same voice as a finding.
      const prov = provisional && p.lit;
      const on = p.role === "green" ? pal.coilGreen : pal.coilRed;
      const soft = p.role === "green" ? pal.coilGreenSoft : pal.coilRedSoft;
      const off = pal.coilOff;
      const col = p.lit ? (prov ? soft : on) : off;
      const r = 9;
      return (
        `<circle cx="${p.at.x.toFixed(1)}" cy="${p.at.y.toFixed(1)}" r="${r}" ` +
        `fill="${p.lit && !prov ? col : pal.coilHollow}" stroke="${col}" stroke-width="${p.lit ? 2.6 : 1.4}"` +
        `${prov ? ' stroke-dasharray="1.5 3"' : ""}/>` +
        `<text x="${(p.at.x + r + 7).toFixed(1)}" y="${(p.at.y + 4).toFixed(1)}" ` +
        `font-family="Georgia, serif" font-size="12" fill="${p.lit ? col : off}"` +
        `${p.lit && !prov ? ' font-weight="700"' : ' font-style="italic"'}>${esc(p.label)}</text>`
      );
    }
    case "glyph":
      if (p.role === "changeover")
        // one pole, two throws — the requirement's verdict throws the blade
        return `<circle cx="${p.at.x.toFixed(1)}" cy="${p.at.y.toFixed(1)}" r="3" fill="${pal.glyphDot}"/>`;
      if (p.role === "inverter") {
        // the NOT bubble — sits on the output wire (DESIGN §21), filled with the NOT's
        // OUTPUT value (Meng, 2026-10-05): green when the negand is false, red when it is
        // true, plain while unknown. Its own two fields, not `live`/`dead`, which are TEXT
        // inks and are neither green-and-red in dark nor distinguishable in ink.
        const cx = p.at.x.toFixed(1);
        const cy = p.at.y.toFixed(1);
        const value =
          p.value === "TrueV"
            ? pal.inverterTrue
            : p.value === "FalseV"
              ? pal.inverterFalse
              : pal.inverterFill;
        // In the weight look the circle is drawn in the colours of the wires it sits between
        // (Meng, 2026-11-28: "Fill in the incoming wire's colour, Ring in the outgoing wire's.
        // because surrounding = encapsulation = function parens = ring; the inner colour
        // represents the 'inner value' that gets transformed"): the FILL is the stroke of the
        // wire drawn into the circle, the RING the stroke of the wire drawn out of it, each as
        // `links.drawn` strokes that wire, so they cannot drift. A side with no wire drawn
        // keeps today's colour (the value fill, `inverterStroke`; decided by Claude
        // 2026-11-28, pending Meng's review, not part of his ruling); with neither side drawn
        // (current display off) the circle is today's element, byte for byte, as it is in the
        // outline look and the ink theme.
        const win =
          boxState === "weight"
            ? links.into({ x: p.at.x - BUBBLE_R, y: p.at.y })
            : undefined;
        const wout =
          boxState === "weight"
            ? links.from({ x: p.at.x + BUBBLE_R, y: p.at.y })
            : undefined;
        if (!win && !wout)
          return `<circle cx="${cx}" cy="${cy}" r="${BUBBLE_R}" fill="${value}" stroke="${pal.inverterStroke}" stroke-width="${BOX_STROKE}"/>`;
        // the ring is RING_STROKE wide and drawn INSIDE today's outer edge: the circle's
        // centre and outer radius (BUBBLE_R + BOX_STROKE / 2) are today's
        const rr = +(BUBBLE_R + (BOX_STROKE - RING_STROKE) / 2).toFixed(2);
        return `<circle cx="${cx}" cy="${cy}" r="${rr}" fill="${win ? win.ink : value}" stroke="${wout ? wout.ink : pal.inverterStroke}" stroke-width="${RING_STROKE}"/>`;
      }
      if (p.role === "power-terminal")
        return `<circle cx="${p.at.x.toFixed(1)}" cy="${p.at.y.toFixed(1)}" r="3.5" fill="${pal.rail}"/>`;
      // A role added to `ScenePrim` without a branch here fails `tsc` at this line, and a
      // hand-built scene carrying an unknown role draws nothing, as the ASCII carrier does.
      // It used to fall through to the power terminal's dot.
      return exhaustive(p.role);
    case "frame": {
      const { x, y, w, h } = p.rect;
      return (
        `<rect x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${w.toFixed(1)}" height="${h.toFixed(1)}" rx="10" fill="none" stroke="${pal.frameStroke}" stroke-width="1.2" stroke-dasharray="2 4"/>` +
        `<text x="${(x + 11).toFixed(1)}" y="${(y + 15).toFixed(1)}" font-family="Georgia, serif" font-size="11" fill="${pal.frameLabel}" font-style="italic">${esc(p.label)}</text>`
      );
    }
    case "text": {
      const size = p.size ?? 14;
      if (p.tag === "panel")
        // a panel's name: small, sans, set on the panel's top band
        return `<text data-fnid="${p.id ?? ""}"${actAttr(p.act)}${p.act ? ' class="lad-clickable lad-panel-name"' : ' class="lad-panel-name"'} x="${p.at.x.toFixed(1)}" y="${p.at.y.toFixed(1)}" font-family="IBM Plex Sans, system-ui, sans-serif" font-size="${size}" font-weight="600" fill="${pal.panelLabel}">${esc(p.text)}</text>`;
      const isCaret = p.tag === "caret";
      const inert =
        !isCaret &&
        (p.tag === "otiose" ||
          p.tag === "heading" ||
          p.tag === "note" ||
          p.tag === "connective" ||
          p.tag === "typically" ||
          p.tag === "assumed");
      // 'seam' is deliberately NOT inert: the MUST is the load-bearing connective
      const dy = inert ? 0 : 5; // vertical-center body/caret text
      const italic = inert ? ' font-style="italic"' : "";
      const weight =
        p.tag === "title" || p.tag === "seam" ? ' font-weight="700"' : "";
      // 'typically' (DESIGN §22) reads muted-amber to mark a rebuttable presumption.
      // 'assumed' reads slate-blue, and the two colours are the point: amber is what the
      // SOURCE presumed, blue is what the READER chose to assume. Confusing a drafter's
      // presumption with a viewer's setting is exactly the audit failure to avoid.
      const fill = isCaret
        ? pal.caret
        : p.tag === "seam"
          ? pal.seam
          : p.tag === "typically"
            ? pal.typically
            : p.tag === "assumed"
              ? pal.assumed
              : p.tag === "otiose"
                ? pal.ghost
                : p.state === "live"
                  ? pal.ink
                  : p.tag
                    ? pal.tagInk
                    : pal.ink;
      const a = `${p.id != null ? ` data-fnid="${p.id}"` : ""}${actAttr(p.act)}${p.act ? ' class="lad-clickable"' : ""}`;
      // A label the layout wrapped (`ViewSpec.leafWrap`) stays one <text>, with one <tspan> per
      // line at the pitch the layout measured; the block is centred on `at`, so the first
      // baseline is half the block's height above the middle line's. Nothing is measured or
      // re-broken here. The tspans carry no space between them, so the whole label rides as the
      // element's <title> (first child): a reader of the markup, a screen reader and a hover
      // tooltip get the label as one sentence. A label that did not wrap takes the line below,
      // exactly as before.
      if (p.lines && p.pitch !== undefined) {
        const n = p.lines.length;
        const spans = p.lines
          .map(
            (ln, i) =>
              `<tspan x="${p.at.x.toFixed(1)}" y="${(p.at.y + dy + (i - (n - 1) / 2) * p.pitch!).toFixed(1)}">${esc(ln)}</tspan>`,
          )
          .join("");
        return `<text${a} x="${p.at.x.toFixed(1)}" y="${(p.at.y + dy).toFixed(1)}" font-family="Georgia, serif" font-size="${size}" text-anchor="${p.anchor}" fill="${fill}"${italic}${weight}><title>${esc(p.text)}</title>${spans}</text>`;
      }
      return `<text${a} x="${p.at.x.toFixed(1)}" y="${(p.at.y + dy).toFixed(1)}" font-family="Georgia, serif" font-size="${size}" text-anchor="${p.anchor}" fill="${fill}"${italic}${weight}>${esc(p.text)}</text>`;
    }
  }
}

/** Renders a ClickAct as a data-attr the host wires (data-value / data-fold). */
function actAttr(a?: { t: "value" | "fold"; id: number }): string {
  return a ? ` data-${a.t}="${a.id}"` : "";
}

/**
 * The emit. `theme` takes a built-in name (`"screen"` / `"ink"`) or a caller's own
 * `Palette` — seam S8. `sceneToSvg(scene)` and `sceneToSvg(scene, "screen")` and
 * `sceneToSvg(scene, SCREEN_PALETTE)` are the same string, character for character.
 * `opts.boxState` overrides the box outline the palette would draw (`BoxState`).
 */
export function sceneToSvg(
  scene: Scene,
  theme: Theme | Palette = "screen",
  opts: RenderOpts = {},
): string {
  const pal = paletteFor(theme);
  const boxState =
    opts.boxState ?? (pal === INK_PALETTE ? "outline" : "weight");
  // the negated leaves whose box says FALSE: the wire out of each takes the box's ink
  const deadLeaves = new Set<NodeId>(
    scene.prims.flatMap((p) =>
      p.kind === "box" && p.negated && p.state === "dead" ? [p.id] : [],
    ),
  );
  const { w, h } = scene.size;
  const levels = scene.panelDepth ?? 0;
  // The ONE definition of the colour a flow is stroked in. `drawn` below calls it for every
  // wire except the lifted wire out of a FALSE negated leaf, which it draws in `pal.dead`;
  // `prim` draws every wire with `links.drawn`, and a TRUE box's half line and a NOT circle
  // read the strokes of the wires beside them from it (a TRUE box fed only by an open wire
  // takes the streamer's slate instead, see `prim`).
  const wireStroke = (f: Flow) =>
    flowStroke(f, pal, !!scene.complete, !!scene.provisional, levels > 0);
  // The wire from a negated leaf to its NOT's bubble carries what the NOT passes on, if
  // that is stronger than the leaf's own conduction (the weight look only). When the
  // leaf is FALSE that wire is drawn in the leaf's own border ink, the `dead` ink, so
  // the line out of the box and the thick half of its border are one colour (Meng,
  // 2026-11-28); the wire past the bubble keeps the live wire's colour. The width is the
  // lifted flow's: 3.4 px (a lit wire's) when the current has arrived at the NOT, 2.3 px
  // (a streamer's) when an earlier box has stopped it and the NOT conducts on its own.
  const drawn = (q: WireLike): Drawn | undefined => {
    if (q.kind === "curve")
      return q.flow ? { flow: q.flow, ink: wireStroke(q.flow) } : undefined;
    const lifted =
      boxState === "weight" &&
      q.onward &&
      FLOW_RANK[q.onward] > FLOW_RANK[q.flow ?? "open"]
        ? q.onward
        : undefined;
    // A connector the layout tagged `unfed` (it is a streamer only because the box it runs
    // into conducts on its own, and the wire comes out of a box or a NOT that passes nothing)
    // is drawn as an open wire in the weight look: one open wire from the element that stopped
    // the current to the box, with no change of width or ink between them (Meng, 2026-11-30). The box's own half line keeps the streamer's
    // slate, which it takes from an open wire (the open-wire exception, in `prim`).
    const flow =
      boxState === "weight" && q.unfed && q.flow === "streamer"
        ? "open"
        : (lifted ?? q.flow);
    if (!flow) return undefined;
    return {
      flow,
      ink:
        lifted && q.leaf !== undefined && deadLeaves.has(q.leaf)
          ? pal.dead
          : wireStroke(flow),
    };
  };
  const links: Links = { drawn, ...wireEnds(scene.prims, drawn) };
  // Panels go behind everything, in emit order — and the layout emits an outer panel before
  // anything inside it, so the inner panels land on top of the outer ones.
  const ordered = levels
    ? [
        ...scene.prims.filter((p) => p.kind === "panel"),
        ...scene.prims.filter((p) => p.kind !== "panel"),
      ]
    : scene.prims;
  const body = ordered
    .map((p) =>
      prim(
        p,
        pal,
        !!scene.complete,
        !!scene.provisional,
        levels,
        boxState,
        links,
      ),
    )
    .join("\n");
  return [
    `<svg xmlns="http://www.w3.org/2000/svg" width="${w.toFixed(0)}" height="${h.toFixed(0)}" viewBox="0 0 ${w.toFixed(0)} ${h.toFixed(0)}">`,
    // a diagram with panels sits one step below the outermost panel
    `<rect width="${w.toFixed(0)}" height="${h.toFixed(0)}" fill="${levels ? panelBackdrop(pal, levels) : pal.bg}"/>`,
    body,
    `</svg>`,
  ].join("\n");
}
