/**
 * Seam **S8** — the palette contract (E1-IDE-INTEGRATION.md:58).
 *
 * S8's complaint is that the colours are BAKED: `svg.ts` carried a seven-field `Palette` and
 * then hard-coded nineteen more colours as inline literals — at fourteen SITES, since
 * `svg.ts:41` carried three and `:59`, `:90` and `:113` two apiece — so "a widget pasted into a host
 * page whose colours we do not control reads as a foreign white rectangle"
 * (EMBEDDABLE.md §2). This file closes the contract half of that seam: every colour the emit
 * can produce is a named field, the palette is a PARAMETER of `sceneToSvg`, and
 * `DARK_PALETTE` is the second implementation that proves the parameter is real.
 *
 * What is deliberately NOT here, and why:
 *
 *   • **CSS custom properties.** Emitting `fill="var(--l4-box)"` would let a host restyle
 *     without a re-render, but E1-IDE-INTEGRATION.md:102 gives theming to **Step 2** with an
 *     explicit "keep default output byte-identical" constraint, and the doc-figure carriers
 *     under `jl4/examples/legal/regcf/figures/` are committed. Step 2's, not Step 4's.
 *   • **`theme: "auto"`.** EMBEDDABLE.md R8. A host that knows its own theme passes a
 *     `Palette`; sniffing `prefers-color-scheme` is the CSS-variable work above.
 *   • **The `--vscode-*` binding.** That is Step 5's file (the webview), not this package's.
 *
 * `Theme` in `ladder-core/src/types.ts` is deliberately NOT widened — it stays exactly
 * `"screen" | "ink"`, and `ViewSpec.theme` is untouched. A third look is reached by passing a
 * `Palette`, not by adding a string, which keeps every ladder-core golden and the layout
 * kernel out of the blast radius.
 */
import type { Theme } from "@repo/ladder-core";

/**
 * Every colour the SVG emit can produce — 40 fields, and `test/palette.test.ts` pins that
 * count because three specs quote it. The first seven were already a `Palette` in `svg.ts`;
 * nineteen more were inline literals, and the comment on each says where it was baked. The
 * next seven arrived with the FALSE-vs-UNKNOWN fix and the state washes, and the last seven
 * with call panels and the filled NOT bubble; both groups are marked.
 *
 * All of them are required. An optional field would let a caller hand over a half-palette
 * and silently inherit a light-theme literal into a dark diagram, which is precisely the
 * failure S8 describes.
 */
export interface Palette {
  /* --- the original seven (svg.ts:10-18) --- */
  /** A box/text that carries current. */
  live: string;
  /** A box/text that does not — an atom nobody has answered. */
  inert: string;
  /**
   * A box/text that was tested and came out FALSE. Was equal to `inert` in every built-in
   * and never read by the emit at all, which is the defect DESIGN §6/§15.1/§18 describe:
   * a false atom and an unanswered one produced byte-identical SVG. §25.4 tells N/A from
   * undetermined purely by that contrast, so the two-lamp form had lost its only way to
   * say which a reader was looking at.
   */
  dead: string;
  /** Eliminable (DESIGN §15) — a rung that cannot matter. */
  ghost: string;
  /** The power rails. */
  rail: string;
  /** Body text. */
  ink: string;
  /** The backdrop rect. */
  bg: string;

  /* --- lifted out of inline literals, cited at their former sites --- */
  /** Fill of an eliminable box (was svg.ts:58). */
  eliminableFill: string;
  /** Fill of an ordinary box (was svg.ts:59). */
  boxFill: string;
  /** Fill of a folded group's placeholder box (was svg.ts:59). */
  placeholderFill: string;
  /** Connector reached by the leader (was svg.ts:41-42). */
  wireClosed: string;
  /** Connector closed locally but not yet reached (was svg.ts:41-42). */
  wireStreamer: string;
  /** Connector carrying nothing (was svg.ts:41-42). */
  wireOpen: string;
  /** A lit "complies" coil (was svg.ts:90). */
  coilGreen: string;
  /** A lit "in breach" coil (was svg.ts:90). */
  coilRed: string;
  /** An unlit coil's ring and label (was svg.ts:91). */
  coilOff: string;
  /** The inside of an unlit coil (was svg.ts:96). */
  coilHollow: string;
  /** The changeover pivot dot (was svg.ts:105). */
  glyphDot: string;
  /**
   * Inside of the NOT bubble while its output is unknown (was svg.ts:113). In the weight look
   * with current shown the bubble is drawn in its wires' colours instead (`svg.ts`, DESIGN §6);
   * this, `inverterTrue`, `inverterFalse` and `inverterStroke` are what print, the outline look
   * and a diagram with current display off draw, and what a side with no wire drawn keeps.
   */
  inverterFill: string;
  /** Ring of the NOT bubble (was svg.ts:113); see `inverterFill`. */
  inverterStroke: string;
  /** A fold frame's dashed outline (was svg.ts:118). */
  frameStroke: string;
  /** A fold frame's caption (was svg.ts:119). */
  frameLabel: string;
  /** The ▸ fold caret (was svg.ts:138). */
  caret: string;
  /** The MUST / ⇒ seam connective (was svg.ts:141). */
  seam: string;
  /** A TYPICALLY presumption's muted amber (was svg.ts:143). */
  typically: string;
  /** Tagged (non-body) text that is not otherwise special-cased (was svg.ts:149). */
  tagInk: string;

  /* --- the state washes and the made-circuit inks (new; no former site) ---
   *
   * A 1.5px border was the whole of a box's state signal, and once a wide diagram is scaled
   * to fit a phone that border is sub-pixel: the ladder reads as a row of identical white
   * boxes and tapping one to cycle unknown → true → false looks like it did nothing. These
   * put the signal on an AREA instead of an outline, which survives any scale. They are pale
   * enough that Georgia-on-white body text loses no contrast, and the ink theme keeps their
   * ordering in greyscale so print and a mono laser still separate them.
   *
   * `inert` and `eliminable` do not need their own wash: they are `boxFill` and
   * `eliminableFill`, which is why there are two fields here and not four. */
  /** Interior of a box that carries current. */
  liveFill: string;
  /** Interior of a box that was tested and came out false. */
  deadFill: string;
  /**
   * A closed run on a circuit that is MADE end to end (`Scene.complete`). The difference
   * between "current has reached here" and "this circuit conducts, source to sink" is the
   * most legible thing the picture can say, and colour says it without changing the weight
   * the eye already reads as live.
   */
  wireMade: string;
  /**
   * A made circuit resting on assumptions (`Scene.provisional`). The reader is still told
   * the circuit conducts, but not in the same voice as one made of answered facts:
   * suppressing the green would hide a real result, and giving it the full green would let
   * an all-assumed path pass for a finding.
   */
  wireMadeProvisional: string;
  /** A lit "complies" coil under `Scene.provisional`. */
  coilGreenSoft: string;
  /** A lit "in breach" coil under `Scene.provisional`. */
  coilRedSoft: string;
  /**
   * Text tagged `assumed` — an atom the READER chose to assume via the grounding knob. Kept
   * distinct from `typically`, which is what the SOURCE presumed: confusing a drafter's
   * presumption with a viewer's setting is exactly the audit failure to avoid.
   */
  assumed: string;

  /* --- call panels and the NOT bubble's value (new; no former site) ---
   *
   * A call drawn expanded in place sits in a filled rounded panel, and panels are shaded by
   * layer, DARKEST OUTSIDE (Meng, 2026-10-05): the backdrop is one step darker than the
   * outermost panel, each panel inside is a step lighter, the innermost are the lightest, and
   * rule boxes keep `boxFill`. The innermost panel is `panelNear` and every layer outward is
   * one FIXED step darker, the step being `panelNear` → `panelDeep`, as on the approved page
   * (scratchpad `ladder/live3.ts`: `STEP = 4.5` lightness points from `LIGHTEST = 95`).
   * `panelShade` counts the steps against `Scene.panelDepth`, so the scale is the whole
   * decision's and folding a panel changes no one's shade. */
  /** The innermost panels — the light end of the scale. Below `boxFill` in every built-in,
   *  so a term stays the lightest surface on the page. */
  panelNear: string;
  /** ONE STEP darker than `panelNear`: the backdrop of a decision with one level of panels.
   *  Each further level outward is another step of the same size (`panelShade`). */
  panelDeep: string;
  /** A panel's hairline edge. */
  panelEdge: string;
  /** A panel's name. */
  panelLabel: string;
  /**
   * `wireOpen` in a diagram that has panels. The plain open-wire ink is chosen against a
   * white page and all but disappears on the shaded backdrop (screen: `#d6dadd` on `#d2dbe5`,
   * measured in the 2026-10-05 render), which is why the approved page overrode it. A field of
   * its own keeps every diagram without panels byte-for-byte as it was.
   */
  wireOpenPanel: string;
  /**
   * The NOT bubble when the NOT's OUTPUT is TRUE — its negand is false (Meng, 2026-10-05:
   * "filled green when the negated term is false"). Unknown keeps `inverterFill`.
   */
  inverterTrue: string;
  /**
   * The NOT bubble when the NOT's OUTPUT is FALSE — its negand is true ("filled red when the
   * negated term is true"). A field of its own rather than `dead`, because `dead` is the ink
   * of settled-false TEXT, and in the dark palette that is a bright grey, not a red.
   */
  inverterFalse: string;
}

/**
 * The default. Every value carried over from S8 is the literal that stood at its cited site,
 * verbatim. The exception is `dead`, which is no longer `inert`'s grey — see the field.
 *
 * Determinacy is what the leaf inks track: a settled fact is drawn FIRMLY, an open question
 * FAINTLY (light grey), a don't-care fainter still (`ghost`). On screen a settled-false atom
 * is a MILD red (Meng, 2026-10-05; it had been dark slate). The mildness is the point: the
 * saturated reds stay with the breach lamp (`coilRed`), and a false atom is very often the
 * good outcome (an exception that did not apply), so it must not read as an alarm. The print
 * (`INK_PALETTE`) and dark palettes are unchanged: dark slate and bright grey respectively.
 */
export const SCREEN_PALETTE: Palette = {
  live: "#1a7f37",
  inert: "#9aa0a6",
  dead: "#a8483e",
  ghost: "#b9bdc2",
  rail: "#3a3a3a",
  ink: "#222",
  bg: "#ffffff",
  eliminableFill: "#f6f7f8",
  boxFill: "#ffffff",
  placeholderFill: "#eef1f6",
  wireClosed: "#1b1b1b",
  wireStreamer: "#7c828a",
  wireOpen: "#d6dadd",
  coilGreen: "#1a7f37",
  coilRed: "#c0392b",
  coilOff: "#c9ced3",
  coilHollow: "#ffffff",
  glyphDot: "#3a3a3a",
  inverterFill: "#ffffff",
  inverterStroke: "#1b1b1b",
  frameStroke: "#b3b7bb",
  frameLabel: "#8a9096",
  caret: "#7a7f85",
  seam: "#1b1b1b",
  typically: "#9a7b34",
  tagInk: "#555",
  liveFill: "#e8f5ec", // pale green — carries current
  deadFill: "#f9e6e3", // pale rose — tested and came out false
  wireMade: "#0f5c2a", // dark green — a completed source→sink path
  wireMadeProvisional: "#5f9e77", // muted green — completed, but on presumptions
  coilGreenSoft: "#5f9e77",
  coilRedSoft: "#cd8b84",
  assumed: "#3f6d8f",
  // Reproduces the approved page (scratchpad ladder/live3.ts): hsl(212 26% L) with the
  // innermost panel at L 95 and each layer out 4.5 darker, so `panelDeep` is L 90.5. Stepping
  // in RGB is exact here, because for L above 50 at fixed hue and saturation every channel is
  // linear in L (to within the hex rounding of the two ends: one unit at two steps).
  panelNear: "#eff2f6",
  panelDeep: "#e0e6ed",
  panelEdge: "#fafbfc",
  panelLabel: "#34414d",
  wireOpenPanel: "#98a2ac", // the approved page's override (live3.ts)
  inverterTrue: "#1a7f37", // = live: the NOT conducts
  inverterFalse: "#a8483e", // = dead, the mild red of a settled-false box
};

/**
 * The print look. Eight overrides: the six `svg.ts` applied before S8, plus the two state
 * washes. Print drops hue but keeps the washes' ORDERING, so they still separate the states
 * in greyscale and on a mono laser.
 *
 * `inert` moved from `#555` to `#777` to open a gap for `dead` at `#333`. Under the old
 * palette `dead` WAS `#555` — the same ink as `inert`, which is the defect; three
 * determinacy levels need three separations, and `#555`/`#555`/`#999` only had two.
 *
 * **Known wart, preserved deliberately.** It inherits the chromatic `coilGreen`/`coilRed`
 * (and now their soft variants), so a lit coil prints in colour even in the "ink" theme. It
 * did that before S8 too, because those literals never went through the palette at all.
 * Fixing it is Step 2's business — recorded in S8's row.
 */
export const INK_PALETTE: Palette = {
  ...SCREEN_PALETTE,
  live: "#222",
  inert: "#777",
  dead: "#333",
  ghost: "#999",
  rail: "#222",
  ink: "#111",
  liveFill: "#ededed",
  deadFill: "#e0e0e0",
  // Greyscale panels, same ordering: darkest outside, lightest in, boxes white.
  panelNear: "#f3f3f3",
  panelDeep: "#e7e7e7",
  panelEdge: "#fbfbfb",
  panelLabel: "#333",
  wireOpenPanel: "#a0a0a0",
  // Print has no green and red, so the bubble's three readings are three greys far apart:
  // solid black for a NOT that holds, a mid grey for one that fails, white while unknown.
  // `live`/`dead` (#222/#333) would have made the first two the same dot.
  inverterTrue: "#222",
  inverterFalse: "#a8a8a8",
};

/**
 * A dark look — S8's row names exactly this case ("a white-filled SVG is unreadable in a
 * dark theme"). It exists because a contract with one implementation is not a contract: it
 * is what proves the parameter is load-bearing, and it is what Track E imports today rather
 * than waiting for Step 2's CSS variables.
 */
export const DARK_PALETTE: Palette = {
  live: "#4ec97a",
  inert: "#8b9096",
  // Determinacy runs the other way against a dark backdrop: firm means BRIGHTER, so the
  // settled-false ink sits between `inert` and `ink` rather than below `inert`.
  dead: "#c3c9d0",
  ghost: "#5a6068",
  rail: "#b9bdc2",
  ink: "#e6e6e6",
  bg: "#1e1f22",
  eliminableFill: "#24262a",
  boxFill: "#26282c",
  placeholderFill: "#2f333a",
  wireClosed: "#e6e6e6",
  wireStreamer: "#9aa3ad",
  wireOpen: "#4a4f57",
  coilGreen: "#4ec97a",
  coilRed: "#f0715e",
  coilOff: "#4a4f57",
  coilHollow: "#1e1f22",
  glyphDot: "#c9ced3",
  inverterFill: "#1e1f22",
  inverterStroke: "#e6e6e6",
  frameStroke: "#4a4f57",
  frameLabel: "#8b9096",
  caret: "#9aa3ad",
  seam: "#e6e6e6",
  typically: "#d6b56a",
  tagInk: "#a8adb3",
  liveFill: "#1f3a2a",
  deadFill: "#2c3138",
  wireMade: "#7ee39c",
  wireMadeProvisional: "#3f8c5c",
  coilGreenSoft: "#2f7d4e",
  coilRedSoft: "#a34f42",
  assumed: "#7fb0d4",
  // Darkest outside here too: the innermost panel sits just below `boxFill` (#26282c) and
  // each layer out steps darker, so the order backdrop < outer < inner < box holds as on
  // screen, and rule boxes still read as the surface the panels are cut from.
  panelNear: "#212327",
  panelDeep: "#1a1c20",
  panelEdge: "#3a4048",
  panelLabel: "#c3c9d0",
  wireOpenPanel: "#5a6068",
  inverterTrue: "#4ec97a", // = live
  inverterFalse: "#e0786a", // a mild red bright enough to read on the dark panels
};

/* ------------------------------------------------------------------------------------
 * END OF PALETTES — no colour literal may appear below this line, and none may appear in
 * `svg.ts` at all. `test/palette.test.ts` scans both files for that and fails if a colour
 * gets re-baked, which is the only durable way to keep this seam closed.
 * ---------------------------------------------------------------------------------- */

/** `#rgb` or `#rrggbb` → [r, g, b]; anything else → null (a caller's palette may hold a
 *  named colour, which this cannot mix). */
function rgbOf(c: string): [number, number, number] | null {
  const m = /^#([0-9a-f]{3}|[0-9a-f]{6})$/i.exec(c.trim());
  if (!m) return null;
  const h =
    m[1].length === 3
      ? m[1]
          .split("")
          .map((d) => d + d)
          .join("")
      : m[1];
  return [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16)) as [
    number,
    number,
    number,
  ];
}

/**
 * The fill of a call panel at `depth` (0 = outermost; -1 = the backdrop) in a decision with
 * `levels` levels of panels (`Scene.panelDepth`). The innermost layer (`depth = levels - 1`)
 * is `panelNear`, and each layer outward is one more fixed step (`panelNear` → `panelDeep`)
 * darker, clamped to the channel range. So the step is the same in a one-level decision and
 * a five-level one, as on the approved page, and only the backdrop moves with `levels`.
 *
 * A palette whose two ends are not hex colours cannot be stepped, and gets `panelNear` for
 * every panel (and `panelDeep` for the backdrop) rather than an invented colour.
 */
export function panelShade(
  pal: Palette,
  depth: number,
  levels: number,
): string {
  const near = rgbOf(pal.panelNear);
  const deep = rgbOf(pal.panelDeep);
  if (!near || !deep || levels < 1)
    return depth < 0 ? pal.panelDeep : pal.panelNear;
  const steps = Math.max(0, levels - 1 - depth);
  return (
    "#" +
    near
      .map((v, i) =>
        Math.min(255, Math.max(0, Math.round(v + (deep[i]! - v) * steps)))
          .toString(16)
          .padStart(2, "0"),
      )
      .join("")
  );
}

/** The backdrop of a diagram with `levels` levels of panels: one step below the outermost. */
export const panelBackdrop = (pal: Palette, levels: number): string =>
  panelShade(pal, -1, levels);

/** Resolve the `theme` option: a built-in name, or a caller's own `Palette` passed through. */
export const paletteFor = (t: Theme | Palette): Palette =>
  typeof t === "string" ? (t === "ink" ? INK_PALETTE : SCREEN_PALETTE) : t;
