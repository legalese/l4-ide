/**
 * The BBE layout kernel (DESIGN §5): IRExpr × TextMetrics × ViewSpec -> Scene IR.
 *
 * "Align, then stack." AND = series (horizontal, children centered vertically);
 * OR = parallel (vertical, children centered horizontally). Centering is intrinsic
 * to the re-margining — `pos = (boundingExtent - childExtent) / 2` — so no general
 * graph engine ever fights us (the headline fix; DESIGN §0, §5.3).
 *
 * Inert (grammatical scaffolding) renders UNBOXED (DESIGN §17): a leading inert in
 * an OR becomes a HEADING above the stack; an inert in a series RIDES THE WIRE (and
 * a leading one lands to the left of the stack for free). P0 is LR-only.
 */
import type {
  IRExpr,
  FunDecl,
  ViewSpec,
  TextMetrics,
  Scene,
  ScenePrim,
  Pt,
  Rect,
  State,
  NodeId,
  And,
  Or,
  ConnectiveStyle,
  UBoolValue,
  Flow,
  Implies,
  Grounding,
  LeafWrap,
  Orient,
} from "./types.js";
import { considerOutcome, and3 } from "./consider.js";
import type { ConsiderOutcome } from "./consider.js";
import type { Verdict } from "@repo/boolean-analysis";

/**
 * The kernel's geometry, injected (DESIGN §3.2). TextMetrics was always
 * injectable, but these constants were not — so "substrate-independent" only
 * half held: a substrate whose cells are not pixels (a MONOSPACE GRID; §24) needs
 * the paddings and gaps to land on whole cells too, or identical boxes come out
 * different sizes in different rungs. Units are notional pixels for the SVG and
 * notional cells×scale for ASCII; the kernel never cares which.
 */
export interface Geometry {
  PAD_X: number;
  PAD_Y: number;
  GAP_SERIES: number; // horizontal gap between AND siblings
  GAP_PARALLEL: number; // vertical gap between OR siblings
  BUS_PAD: number; // gap between an OR's bus and its child boxes
  INERT_PAD: number; // horizontal breathing room around inline inert text
  LEAD: number; // power-lead length at the far left/right
  MARGIN: number;
  FONT: number;
  CARET_PAD: number; // extra room beside a fold placeholder's ▸
  TAG_RISE: number; // how far above a box its otiose/typically tag sits
  TAG_BAND: number; // room above an ELIMINABLE rung's top edge for its otiose tag (see `Measured.tagBand`)
  HEAD_PAD: number; // an OR heading's band = lineHeight + HEAD_PAD
  HEAD_DROP: number; // …and the heading's baseline nudge inside that band
  NOT_PAD_X: number;
  NOT_PAD_Y: number;
  NOT_LABEL: number;
  NOT_BUBBLE: number; // output room for the inverter bubble
  NOT_R: number; // bubble radius
  CONNECTIVE_GAP: number; // clearance between wire and connective text
  STRADDLE_MIN_WIDTH: number; // only wrap connectives wider than this
  // §25 IMPLIES — the seam, the changeover fork, and the two sinks
  SEAM_W: number; //   room for the MUST / ⇒ connective between the two panels
  FORK_W: number; //   the changeover fan from the requirement to the lamps
  COIL_R: number; //   lamp radius
  COIL_SEP: number; // how far each lamp sits off the axis (green up, red down)
  COIL_LABEL: number; // room to the right of a lamp for "complies" / "in breach"
  // CALL PANELS — a call drawn expanded in place (`And.call`). The NOT scope frame is the
  // template: padding on every side, a name band at the top mirrored at the bottom so the
  // ports stay on the axis, and wire stubs from the panel's edge to its contents.
  PANEL_PAD_X: number; // room left and right of the contents
  PANEL_PAD_Y: number; // room above and below the contents, past the name band
  PANEL_LABEL: number; // the name band at the top (and its mirror at the bottom)
  PANEL_FONT: number; //  the name's type size
  /** `false` on a substrate whose boxes cannot hold a second line of label (the character
   *  grid: a box is three rows tall): `ViewSpec.leafWrap` is then ignored, as an infinite
   *  `STRADDLE_MIN_WIDTH` switches off the wrapping of connectives. Absent means allowed. */
  LEAF_WRAP?: boolean;
}

/** The otiose tag's type size: the one place it is written. `leafBox` sets the tag's `size`
 *  from it, and `PIXEL_GEOMETRY.TAG_BAND` is derived from it, so the room reserved for the
 *  tag cannot drift from the text it holds. */
const OTIOSE_TAG_SIZE = 11;
const OTIOSE_TAG_TEXT = "otiose — always open";
/** How far a line of text's ink rises above its baseline, as a fraction of the type size. */
const ASCENT_RATIO = 0.78;
const PIXEL_TAG_RISE = 9;

/** The pixel geometry the SVG target has always used. */
export const PIXEL_GEOMETRY: Geometry = {
  PAD_X: 14,
  PAD_Y: 10,
  GAP_SERIES: 44,
  GAP_PARALLEL: 26,
  BUS_PAD: 26,
  INERT_PAD: 12,
  LEAD: 40,
  MARGIN: 70,
  FONT: 14,
  CARET_PAD: 8,
  TAG_RISE: PIXEL_TAG_RISE,
  // the tag's baseline rides TAG_RISE above the box and its ink rises ASCENT_RATIO of its
  // size above that baseline: this is how far above the box the tag's ink reaches
  TAG_BAND: PIXEL_TAG_RISE + ASCENT_RATIO * OTIOSE_TAG_SIZE,
  HEAD_PAD: 12,
  HEAD_DROP: 2,
  NOT_PAD_X: 16,
  NOT_PAD_Y: 12,
  NOT_LABEL: 16,
  NOT_BUBBLE: 20,
  NOT_R: 5,
  CONNECTIVE_GAP: 3,
  STRADDLE_MIN_WIDTH: 160,
  SEAM_W: 66,
  FORK_W: 44,
  COIL_R: 9,
  COIL_SEP: 40,
  COIL_LABEL: 74,
  PANEL_PAD_X: 12,
  PANEL_PAD_Y: 8,
  PANEL_LABEL: 16,
  PANEL_FONT: 11,
};

/**
 * Which way the circuit runs (`ViewSpec.orient`, DESIGN §5). LR is the original; TB turns
 * the whole diagram a quarter turn so a series runs DOWN the page — which is what
 * AND-heavy logic wants, since a long conjunction reads as a column and paginates, where
 * horizontally it just runs off the right edge.
 *
 * The reason this is a projection rather than a rewrite: the BBE box model is already
 * axis-symmetric. "Align, then stack" never mentions x or y — a series ACCUMULATES along
 * one axis and CENTRES on the other, and which is which is the only difference between the
 * two orientations. So the measure functions are written in (main, cross) and this maps
 * that pair to a real point at the last moment.
 *
 * LEAVES are the exception and stay in real w/h, because text does not rotate: a box is
 * sized by the label inside it either way. In TB that box's HEIGHT is what accumulates
 * down the column while its WIDTH is what gets centred — which is exactly `main`/`cross`
 * reading the other field.
 */
interface Axis {
  readonly orient: Orient;
  /** Extent along the axis a series accumulates on. */
  main(m: { w: number; h: number }): number;
  /** Extent along the axis a series centres on (and a parallel accumulates on). */
  cross(m: { w: number; h: number }): number;
  /** Rebuild a real {w,h} from a (main, cross) extent pair. */
  size(main: number, cross: number): { w: number; h: number };
  /** Project a (main, cross) coordinate to a real point. */
  pt(main: number, cross: number): Pt;
  mainOf(p: Pt): number;
  crossOf(p: Pt): number;
}

const LR_AXIS: Axis = {
  orient: "LR",
  main: (m) => m.w,
  cross: (m) => m.h,
  size: (main, cross) => ({ w: main, h: cross }),
  pt: (main, cross) => ({ x: main, y: cross }),
  mainOf: (p) => p.x,
  crossOf: (p) => p.y,
};

const TB_AXIS: Axis = {
  orient: "TB",
  main: (m) => m.h,
  cross: (m) => m.w,
  size: (main, cross) => ({ w: cross, h: main }),
  pt: (main, cross) => ({ x: cross, y: main }),
  mainOf: (p) => p.y,
  crossOf: (p) => p.x,
};

const axisFor = (o: Orient): Axis => (o === "TB" ? TB_AXIS : LR_AXIS);

interface Measured {
  w: number;
  h: number;
  state: State; // own state (leaf state, or 'inert' for a group/placeholder/inert)
  /** How far above this box's own top edge something it draws reaches that its `h` does not
   *  include: the otiose tag of an ELIMINABLE leaf or folded group (`Geometry.TAG_BAND`).
   *  An OR stack reads it to keep a connective or heading clear of the tag, and passes it up
   *  when the rung is the first and the stack's own top edge is that rung's. Absent when the
   *  box draws nothing above itself, so a scene with no ghost is measured as it always was. */
  tagBand?: number;
  emit(ox: number, oy: number, out: ScenePrim[]): { inPort: Pt; outPort: Pt };
}

interface Ctx {
  vs: ViewSpec;
  tm: TextMetrics;
  k: Geometry;
  /** LR or TB, as a projection (see `Axis`). */
  axis: Axis;
  /** HONEST three-valued evaluation — what is actually known. Drives RENDER STATE only
   *  (the ink of a box or a wire), so the picture never forges a tested contact out of an
   *  assumption. */
  values: Map<NodeId, UBoolValue>;
  /** The same evaluation READ UNDER `vs.grounding` — unknown atoms collapsed to F or T.
   *  Drives CONDUCTION only (energize, local closure, lamps, `complete`). Identical to
   *  `values` when grounding is 'none'. This split IS the "collapse at the eliminator,
   *  never in the data" rule, made structural. */
  gvalues: Map<NodeId, UBoolValue>;
  /** Atoms whose conducting value is an assumption rather than an answer. */
  assumed: ReadonlySet<NodeId>;
  /** The STRICTEST reading: `valuation` alone — no presumptions, nothing grounded. Only
   *  what was actually said. Anything conducting under `gvalues` but NOT under this is
   *  conducting on something nobody asserted, which is what `provisional` means. */
  strict: Map<NodeId, UBoolValue>;
  em: Map<NodeId, Energ> | null; // energization per node id, when showCurrent
  /** How many EXPANDED call panels enclose the node being measured right now. A panel
   *  records it as its `depth`; `measurePanel` raises it around its contents. */
  panelNest: number;
}

const isOperative = (e: IRExpr): boolean => e.$type !== "InertE";

const valueToState = (v: UBoolValue): State =>
  v === "TrueV" ? "live" : v === "FalseV" ? "dead" : "inert";

/** Render state for a node: manual override (vs.states) wins, else derived from the
 *  evaluated T/F/U value (DESIGN §19). */
function renderState(ctx: Ctx, id: NodeId): State {
  return (
    ctx.vs.states.get(id) ?? valueToState(ctx.values.get(id) ?? "UnknownV")
  );
}

/** Three-valued evaluation with per-node OVERRIDE (pins): a node listed in `val`
 *  takes that value opaquely (children not consulted); otherwise groups derive from
 *  operative children and leaves are unknown / constant. Fills `out` for every id. */
function nodeValue(
  e: IRExpr,
  val: ReadonlyMap<NodeId, UBoolValue>,
  out: Map<NodeId, UBoolValue>,
): UBoolValue {
  let v: UBoolValue;
  if (e.$type === "And" || e.$type === "Or") {
    const kids = e.args
      .map((a) => nodeValue(a, val, out))
      .filter((_, i) => isOperative(e.args[i]));
    if (e.$type === "Or" && e.consider) {
      // A CONSIDER is not the OR of its lanes: one lane is taken (`considerOutcome`). Each
      // lane carries "taken AND its result", which replaces the series value just computed
      // for it, unless the valuation pins the lane itself.
      const sw = considerOf(e, out);
      sw.lanes.forEach((l, i) => {
        if (!val.has(l.id)) out.set(l.id, sw.outcome.lanes[i]!);
      });
      v = val.has(e.id) ? val.get(e.id)! : sw.outcome.value;
    } else if (val.has(e.id)) v = val.get(e.id)!;
    else if (e.$type === "And")
      v = kids.some((k) => k === "FalseV")
        ? "FalseV"
        : kids.every((k) => k === "TrueV")
          ? "TrueV"
          : "UnknownV";
    else
      v = kids.some((k) => k === "TrueV")
        ? "TrueV"
        : kids.every((k) => k === "FalseV")
          ? "FalseV"
          : "UnknownV";
  } else if (e.$type === "Not") {
    const c = nodeValue(e.negand, val, out);
    v = val.has(e.id)
      ? val.get(e.id)!
      : c === "TrueV"
        ? "FalseV"
        : c === "FalseV"
          ? "TrueV"
          : "UnknownV";
  } else if (e.$type === "Implies") {
    // P → Q, three-valued (DESIGN §25). Note it is TRUE when the scope is FALSE —
    // vacuously — and that is correct; L4's #EVAL says so too. The picture, not the
    // logic, is what must distinguish "true because satisfied" from "true because
    // never reached" (§25.3), and it does that with the lamps (§25.4).
    const p = nodeValue(e.scope, val, out);
    const q = nodeValue(e.requirement, val, out);
    v = val.has(e.id)
      ? val.get(e.id)!
      : p === "FalseV" || q === "TrueV"
        ? "TrueV"
        : p === "TrueV" && q === "FalseV"
          ? "FalseV"
          : "UnknownV";
  } else if (e.$type === "InertE") {
    v = "TrueV"; // inert conducts (identity); nominal, excluded from derivation
  } else {
    v = val.has(e.id)
      ? val.get(e.id)!
      : e.$type === "TrueE"
        ? "TrueV"
        : e.$type === "FalseE"
          ? "FalseV"
          : "UnknownV";
  }
  out.set(e.id, v);
  return v;
}

/** Every node's three-valued value under `valuation`, as the picture reads it: a group's
 *  value derives from its children unless the valuation pins it, and a CONSIDER follows
 *  `considerOutcome`. */
export function nodeValues(
  body: IRExpr,
  valuation: ReadonlyMap<NodeId, UBoolValue>,
): Map<NodeId, UBoolValue> {
  const out = new Map<NodeId, UBoolValue>();
  nodeValue(body, valuation, out);
  return out;
}

/** The lanes of a CONSIDER (`Or.consider`), in order. */
export function lanesOf(e: Or): And[] {
  return e.args.filter(
    (a): a is And => a.$type === "And" && a.lane !== undefined,
  );
}

/** What selects a lane: its chip's or condition's value; TRUE for ELSE / OTHERWISE. */
function guardValue(lane: And, values: ReadonlyMap<NodeId, UBoolValue>) {
  const g = lane.args[0];
  return !g || g.$type === "InertE"
    ? "TrueV"
    : (values.get(g.id) ?? "UnknownV");
}

/** What a lane gives when it is taken: its operative boxes after the guard, in series. */
function resultValue(lane: And, values: ReadonlyMap<NodeId, UBoolValue>) {
  return lane.args
    .slice(1)
    .filter(isOperative)
    .reduce<UBoolValue>(
      (acc, a) => and3(acc, values.get(a.id) ?? "UnknownV"),
      "TrueV",
    );
}

/** A CONSIDER's lanes and the outcome over them, read off a map that already holds the
 *  values of every lane's guard and result. */
export function considerOf(
  e: Or,
  values: ReadonlyMap<NodeId, UBoolValue>,
): { lanes: And[]; outcome: ConsiderOutcome } {
  const lanes = lanesOf(e);
  return {
    lanes,
    outcome: considerOutcome(
      e.consider?.kind ?? "pattern",
      lanes.map((l) => guardValue(l, values)),
      lanes.map((l) => resultValue(l, values)),
    ),
  };
}

/** An ATOM — a leaf the reader could actually answer. Grounding reaches these and
 *  nothing else: groups derive, and constants are already settled. */
const isAtom = (e: IRExpr): boolean =>
  e.$type === "UBoolVar" || e.$type === "App";

/** Every node in the tree, once, in source order. */
function allNodes(e: IRExpr, out: IRExpr[] = []): IRExpr[] {
  out.push(e);
  if (e.$type === "And" || e.$type === "Or")
    e.args.forEach((a) => allNodes(a, out));
  else if (e.$type === "Not") allNodes(e.negand, out);
  else if (e.$type === "Implies") {
    allNodes(e.scope, out);
    allNodes(e.requirement, out);
  }
  return out;
}

/**
 * The DEFAULTS axis (`ViewSpec.respectDefaults`, DESIGN §22). Presumptions are LAID UNDER
 * the user's answers, never over them: `defaults` supplies a value only where `valuation`
 * is silent, which is the `Left`/`Right` of the four-cell model doing its actual job.
 *
 * An earlier version of this went the other way — it merged the two and then, when
 * defaults were switched off, deleted every valuation entry whose node was marked
 * `provenance: 'default'`. That is wrong twice over, and dangerously so. `provenance`
 * marks a DECLARATION site ("this leaf has a TYPICALLY clause"), not the origin of the
 * value now sitting on it, so the deletion threw away the USER'S OWN ANSWER on any atom
 * the drafter happened to write a TYPICALLY for. At the time, the adapter marked
 * provenance but supplied no default value at all, which made that the *only* thing the
 * switch could ever do; it now lifts the value into `defaults` as well (`viz-adapter.ts`).
 */
function effectiveValuation(vs: ViewSpec): ReadonlyMap<NodeId, UBoolValue> {
  if (!vs.respectDefaults || vs.defaults.size === 0) return vs.valuation;
  const out = new Map(vs.defaults);
  for (const [id, v] of vs.valuation) out.set(id, v); // an answer always beats a presumption
  return out;
}

/**
 * The GROUNDING axis — the eliminator, applied. Returns a second value map in which
 * every ATOM that the honest evaluation left `UnknownV` reads FALSE (closed world) or
 * TRUE (open world), with groups re-derived from there.
 *
 * A SECOND map, not a mutation of the first, is the whole point: the honest values go on
 * driving render state, so an assumed atom still draws as the unanswered question it is.
 * `grounding: 'none'` returns the honest map itself, so the no-grounding path is not
 * merely equivalent but *identical*.
 */
function groundValues(
  body: IRExpr,
  valuation: ReadonlyMap<NodeId, UBoolValue>,
  honest: Map<NodeId, UBoolValue>,
  grounding: Grounding,
): { values: Map<NodeId, UBoolValue>; assumed: Set<NodeId> } {
  if (grounding === "none") return { values: honest, assumed: new Set() };
  const fill: UBoolValue = grounding === "closed" ? "FalseV" : "TrueV";
  const assumed = new Set<NodeId>();
  const seed = new Map(valuation);
  for (const n of allNodes(body))
    if (isAtom(n) && honest.get(n.id) === "UnknownV") {
      seed.set(n.id, fill);
      assumed.add(n.id);
    }
  const values = new Map<NodeId, UBoolValue>();
  nodeValue(body, seed, values);
  return { values, assumed };
}

/** Which lamp is lit (DESIGN §25.4). The whole verdict, in two booleans.
 *  Neither lit ⇒ **N/A** (the scope did not conduct) or **undetermined** (something
 *  is still `?`). The reader tells those apart by the INK of the scope —
 *  a definitively-false scope is drawn in the dead ink; an unknown one is grey. (There is
 *  no break glyph: Meng ruled 2026-11-27 that the colour is enough.) */
export interface Lamps {
  green: boolean;
  red: boolean;
}
function lampsFor(
  e: Implies,
  values: Map<NodeId, UBoolValue>,
  inE: boolean,
): Lamps {
  const p = values.get(e.scope.id);
  const q = values.get(e.requirement.id);
  const reached = inE && p === "TrueV"; // current actually left the scope panel
  return {
    green: reached && q === "TrueV",
    red: reached && q === "FalseV", // NOT on `?` — an unknown requirement is not a breach
  };
}

/**
 * The verdict for a decision, from its top-level shape and a valuation (§E1/S9, DESIGN §25f).
 *
 * This is the PICTURE's verdict: it reads the same three-valued node values the render draws
 * (`nodeValue`), so it says exactly what the ladder shows. That makes it the right thing for
 * the IDE header, for print, and for any headless context — and it means it can be computed
 * without a BDD engine, which is why it lives in the drawing core and not in `boolean-analysis`.
 *
 *   no seam (body is not an Implies): the function's own value — TrueV `Holds`, FalseV
 *     `Fails`, else `Undetermined`.
 *   seam, scope FALSE:      `NotApplicable`   — the rule never bit; the function is vacuously
 *                                               TRUE, and that TRUE is not compliance.
 *   seam, scope UNKNOWN:    `Undetermined`    — even if the requirement is already met and the
 *                                               function is settled TRUE, we do not know WHICH
 *                                               true it is (N/A vs complies).
 *   seam, scope TRUE + req TRUE:    `Complies`
 *   seam, scope TRUE + req FALSE:   `InBreach`
 *   seam, scope TRUE + req UNKNOWN: `Undetermined`
 *
 * **Relationship to `BooleanDecisionQuery.verdictOf` (the wizard's engine): SOUND, not COMPLETE.**
 * Wherever the picture's Kleene evaluation is determinate, the two agree row-for-row — and the
 * §25f rows are exactly there, so the header never commits the N/A-vs-complies error. They part
 * on ONE thing: `verdictOf` reduces with an ROBDD and so recognises boolean identities across
 * repeated propositions (`a ∨ ¬a` ⇒ TRUE, `a ∧ ¬a` ⇒ FALSE) even while `a` is unknown; `nodeValue`
 * evaluates each occurrence independently and leaves such a subtree `UnknownV`. So on a
 * tautological/contradictory subformula with an unknown atom, `verdictFor` is conservatively
 * `Undetermined` where `verdictOf` would settle. This is SOUND — every *definite* verdict here
 * is correct; the imprecision is always toward `Undetermined`, never toward a wrong Complies /
 * InBreach / NotApplicable — and it is faithful to the grey the ladder actually draws for that
 * unresolved subtree. A caller that needs the sharper reduced verdict (the wizard does, to avoid
 * asking a redundant question) should read it off the query engine; a caller annotating the
 * picture wants this. The boundary is pinned in `verdict.test.ts`.
 *
 * `valuation` is the same map `layout` takes (`ViewSpec.valuation`): positional per-node
 * pins/values, three-valued-evaluated through the tree exactly as the render is.
 *
 * **Pass `reading` whenever the picture beside it has a knob turned.** "Says exactly what
 * the ladder shows" is the whole contract, and it is false the moment the two evaluate under
 * different epistemics: a header reading `Undetermined` above two lit lamps is worse than no
 * header. The fields mirror `ViewSpec` exactly, and omitting `reading` is the honest Kleene
 * default, so existing callers keep their behaviour unchanged.
 */
export function verdictFor(
  fn: FunDecl,
  valuation: ReadonlyMap<NodeId, UBoolValue>,
  reading: {
    grounding?: Grounding;
    defaults?: ReadonlyMap<NodeId, UBoolValue>;
    respectDefaults?: boolean;
  } = {},
): Verdict {
  const { grounding = "none", defaults, respectDefaults = true } = reading;
  let eff = valuation;
  if (respectDefaults && defaults?.size) {
    const merged = new Map(defaults);
    for (const [id, v] of valuation) merged.set(id, v); // an answer beats a presumption
    eff = merged;
  }
  const honest = new Map<NodeId, UBoolValue>();
  nodeValue(fn.body, eff, honest);
  const values = groundValues(fn.body, eff, honest, grounding).values;
  const body = fn.body;
  if (body.$type !== "Implies") {
    const v = values.get(body.id);
    return v === "TrueV" ? "Holds" : v === "FalseV" ? "Fails" : "Undetermined";
  }
  const scope = values.get(body.scope.id);
  if (scope === "FalseV") return "NotApplicable";
  if (scope !== "TrueV") return "Undetermined"; // unknown scope: verdict not settled
  const req = values.get(body.requirement.id);
  return req === "TrueV"
    ? "Complies"
    : req === "FalseV"
      ? "InBreach"
      : "Undetermined";
}

interface Energ {
  inE: boolean;
  outE: boolean;
}

/** Current-flow propagation from the source (DESIGN §20). A node CONDUCTS when its
 *  value is TRUE (inert conducts trivially); energization (current reaches a port)
 *  flows top-down — a series stops at the first non-conducting child; an OR's output
 *  closes iff some branch conducts. Fills `em` for every node id.
 *
 *  `overrides` holds the ids that carry a value of their own in the valuation the layout
 *  reads (after `dropOpenPanels`). An AND or OR among them is an override (DESIGN §19): it
 *  conducts by its own value, as a leaf does, and its children are still energized for
 *  their own entries but do not decide its output. Without this a folded call answered
 *  "as a whole" turned its box green while the circuit followed the hidden contents. */
function energize(
  e: IRExpr,
  inE: boolean,
  values: Map<NodeId, UBoolValue>,
  em: Map<NodeId, Energ>,
  overrides: ReadonlyMap<NodeId, UBoolValue>,
): void {
  const conducts = (n: IRExpr) =>
    n.$type === "InertE" ? true : values.get(n.id) === "TrueV";
  let outE: boolean;
  if (e.$type === "And") {
    let cur = inE;
    for (const a of e.args) {
      energize(a, cur, values, em, overrides);
      cur = em.get(a.id)!.outE; // current after this child (false past the first non-conductor)
    }
    outE = overrides.has(e.id) ? inE && conducts(e) : e.args.length ? cur : inE;
  } else if (e.$type === "Or") {
    let any = false;
    for (const a of e.args) {
      if (a.$type === "InertE") {
        em.set(a.id, { inE, outE: inE });
        continue;
      }
      energize(a, inE, values, em, overrides); // every operative branch sees the OR's input
      // A CONSIDER lane passes current on only when it is the lane taken and gives TRUE:
      // in an IF chain a later condition can be TRUE and still not be the one that counts.
      if (
        e.consider &&
        a.$type === "And" &&
        a.lane &&
        values.get(a.id) !== "TrueV"
      )
        em.set(a.id, { inE: em.get(a.id)!.inE, outE: false });
      if (em.get(a.id)!.outE) any = true;
    }
    outE = inE && (overrides.has(e.id) ? conducts(e) : any);
  } else if (e.$type === "Not") {
    energize(e.negand, inE, values, em, overrides);
    outE = inE && values.get(e.id) === "TrueV";
  } else if (e.$type === "Implies") {
    // The scope sees the rule's own input. The requirement sees current ONLY IF the
    // scope conducts — which is exactly why vacuity needs no bypass: when the scope
    // is open, nothing downstream is energized and NEITHER lamp lights (§25.4).
    energize(e.scope, inE, values, em, overrides);
    energize(e.requirement, em.get(e.scope.id)!.outE, values, em, overrides);
    outE = inE && values.get(e.id) === "TrueV"; // the node's own truth (¬P ∨ Q)
  } else {
    outE = inE && conducts(e);
  }
  em.set(e.id, { inE, outE });
}

/** Does a node contribute LOCAL closure (a real closed contact)? Inert pass-throughs
 *  don't count — only a TRUE atom/group raises a streamer. */
const trueConducts = (vals: Map<NodeId, UBoolValue>, n: IRExpr): boolean =>
  n.$type !== "InertE" && vals.get(n.id) === "TrueV";

/**
 * Is a node a closed contact the user never actually asserted? Two ways to be one, and
 * they get the same ink because they make the same epistemic claim — *this closes the
 * circuit, provisionally*:
 *
 *   - **presumed** (DESIGN §22) — conducting on a TYPICALLY default from the SOURCE;
 *   - **assumed** (`Grounding`) — never answered at all, and conducting because the
 *     READER chose open-world.
 *
 * Both cap their adjacent connectors at streamer weight, which is §20's lightning model
 * doing a third job it already fits: streamer has always meant "closed, but not (yet)
 * confirmed". One channel, three reasons.
 *
 * Detected by COMPARISON rather than by node identity: a node is conducting provisionally
 * iff it conducts under the reading but would NOT conduct on what was actually said.
 *
 * Asking instead "is this node itself an assumed or presumed atom?" — the obvious
 * implementation — is polarity-blind, and silently so. An assumption under a `NOT`
 * contributes by NOT conducting, and an unreached seam contributes by its scope not
 * conducting; neither node is ever in `assumed`, so `naf p = NOT (holds p)` — the
 * canonical negation-as-failure shape, and the first rule in our own fixture — would
 * light the full made-circuit green while resting on nothing at all.
 */
const provisionalConducts = (ctx: Ctx, n: IRExpr): boolean =>
  trueConducts(ctx.gvalues, n) && !trueConducts(ctx.strict, n);

/** An atom or a constant: not a group (folded or not), a NOT, an implication or inert text. */
const isLeafKind = (n: IRExpr): boolean =>
  n.$type !== "And" &&
  n.$type !== "Or" &&
  n.$type !== "Not" &&
  n.$type !== "Implies" &&
  n.$type !== "InertE";

/** A box drawn as a leaf and as TRUE, so that it wears the thick half line that is the mark
 *  of its own local closure. */
const isTrueLeafBox = (ctx: Ctx, n: IRExpr | undefined): boolean =>
  !!n && isLeafKind(n) && renderState(ctx, n.id) === "live";

/** Connector flow (DESIGN §20): reached by the leader -> 'closed'; else local closure
 *  nearby -> 'streamer'; else 'open'. `tentative` (DESIGN §22) caps a would-be
 *  'closed' at 'streamer' — a rebuttable presumption closes the circuit only
 *  provisionally. Returns undefined when current flow is off. */
function flowFor(
  em: Map<NodeId, Energ> | null,
  leader: boolean,
  local: boolean,
  tentative = false,
): Flow | undefined {
  if (!em) return undefined;
  if (leader) return tentative ? "streamer" : "closed";
  return local ? "streamer" : "open";
}

/** Leading run of inert text = the group's Pre / heading. */
function leadingInert(args: readonly IRExpr[]): string | undefined {
  const lead: string[] = [];
  for (const a of args) {
    if (a.$type === "InertE") lead.push(a.text);
    else break;
  }
  return lead.length ? lead.join(" ") : undefined;
}

/** Fold placeholder label: explicit IR label -> leading inert (the Pre) ->
 *  synthesized. The explicit/Pre branches answer "does the IR need a way to label
 *  a subtree?" (DESIGN §16.1). */
function foldLabel(e: And | Or): string {
  const explicit = e.label ?? leadingInert(e.args);
  if (explicit) return explicit;
  const n = e.args.filter(isOperative).length;
  return e.$type === "And" ? `ALL of ${n}` : `ANY of ${n}`;
}

/**
 * Break a leaf's label at its spaces onto at most `wrap.maxLines` lines (DESIGN §28), or
 * `undefined` when it is to be drawn on one line as it always was: it is no wider than
 * `wrap.maxTextWidth`, or it is one word, or `maxLines` is under 2.
 *
 * Every width comes from `tm`, the same metrics the box is sized with, so the box and its
 * lines cannot disagree: the box is the widest line plus the padding. (Under
 * `estimateMetrics` that is a character count; the SVG typesets in a real font, which the
 * browser's `canvasMetrics` measures.)
 *
 * The lines are as even as the words allow. The fewest lines that fit the cap are used, and
 * the cap is then tightened to the narrowest that still takes that many, so a label of three
 * lines' worth does not end on a stub of two words. A label that needs more than `maxLines`
 * lines under the cap takes `maxLines` lines at the narrowest width that holds it: its box
 * is wider than the cap, and no word is dropped. A word is never split, so the box is at
 * least as wide as its widest word, however narrow the cap, and the other words may share its
 * line as far as the widest line of the split allows.
 */
function wrapLabel(
  label: string,
  tm: TextMetrics,
  size: number,
  wrap: LeafWrap,
): string[] | undefined {
  const maxLines = Math.floor(wrap.maxLines);
  if (!(maxLines >= 2) || !(tm.width(label, size) > wrap.maxTextWidth))
    return undefined;
  // ASCII white space only: a no-break space (U+00A0) is not a break point, so `section 11A`
  // typed with one stays together.
  const words = label.split(/[ \t\n\r\f\v]+/).filter(Boolean);
  const m = words.length;
  if (m < 2) return undefined;
  const runs = new Map<number, number>();
  const run = (i: number, j: number): number => {
    const key = i * (m + 1) + j;
    let w = runs.get(key);
    if (w === undefined) {
      w = tm.width(words.slice(i, j).join(" "), size);
      runs.set(key, w);
    }
    return w;
  };
  // Where the line that starts at word `i` ends under a cap: the most words that fit, and
  // at least one. A run is no narrower than a shorter run with the same start, so the end
  // is found by bisection, a handful of widths and not one for every word of the line.
  const reach = (i: number, cap: number): number => {
    if (run(i, m) <= cap) return m;
    let lo = i + 1; // taken, even if that word alone is wider than the cap
    let hi = m; // over the cap
    while (hi - lo > 1) {
      const mid = (lo + hi) >> 1;
      if (run(i, mid) <= cap) lo = mid;
      else hi = mid;
    }
    return lo;
  };
  // Greedy fill under a cap: the fewest lines that hold the words with none wider than
  // the cap, except that a word wider than the cap is a line of its own.
  const fill = (cap: number): [number, number][] => {
    const out: [number, number][] = [];
    for (let i = 0; i < m; ) {
      const j = reach(i, cap);
      out.push([i, j]);
      i = j;
    }
    return out;
  };
  const widest = Math.max(...words.map((_, i) => run(i, i + 1)));
  // No label takes more lines than it has words, so a huge `maxLines` (even Infinity) ends
  // at one word to a line.
  const limit = Math.min(maxLines, m);
  // The fewest lines under the cap, at least two; or `limit` when even that is too many, or
  // when a word is wider than the cap and no line can be.
  let n = limit;
  if (wrap.maxTextWidth >= widest) {
    const k = fill(wrap.maxTextWidth).length;
    if (k <= limit) n = Math.max(2, k);
  }
  // The narrowest cap that still takes `n` lines. `fill` never needs more lines as the cap
  // grows, so bisect between the widest word, the least any cap can be, and the whole label
  // on one line, which takes one line. It stops when the two are a billionth apart, and the
  // lines are those of the wider of them, which are the lines of the narrowest cap itself
  // unless two runs of words differ in width by less than that.
  let lo = widest;
  let hi = run(0, m);
  if (fill(lo).length <= n) hi = lo;
  else
    for (let k = 0; k < 64 && hi - lo > 1e-9 * Math.max(1, hi); k++) {
      const mid = (lo + hi) / 2;
      if (fill(mid).length <= n) hi = mid;
      else lo = mid;
    }
  const lines = fill(hi).map(([i, j]) => words.slice(i, j).join(" "));
  // Guard for a metrics whose widths are not monotone in the words: never more than
  // `maxLines` lines, and the surplus joins the last, so no word goes missing.
  if (lines.length > maxLines)
    lines.splice(
      maxLines - 1,
      lines.length,
      lines.slice(maxLines - 1).join(" "),
    );
  return lines.length > 1 ? lines : undefined;
}

/** The leaf-wrapping option as this layout reads it: the view's, unless the geometry's
 *  substrate cannot hold a second line (`Geometry.LEAF_WRAP`). */
const leafWrapOf = (ctx: Ctx): LeafWrap | undefined =>
  ctx.k.LEAF_WRAP === false ? undefined : ctx.vs.leafWrap;

/** A box for a leaf (click cycles its value) or a folded placeholder (click cycles
 *  the parent's OVERRIDE value; a ▸ caret expands it). DESIGN §19. */
function leafBox(
  id: NodeId,
  label: string,
  state: State,
  role: "leaf" | "placeholder" | "chip",
  tm: TextMetrics,
  k: Geometry,
  tentative = false,
  /** The small line above the box, when the value is not simply a given fact:
   *  a TYPICALLY presumption from the source, or an assumption from the reader. */
  tag?: { text: string; kind: "typically" | "assumed" },
  /** Word-wrap the label of a LEAF (`ViewSpec.leafWrap`); a placeholder never wraps. */
  wrap?: LeafWrap,
): Measured {
  const { FONT, PAD_X, PAD_Y, CARET_PAD, TAG_RISE } = k;
  const caretW = role === "placeholder" ? tm.width("▸", FONT) + CARET_PAD : 0;
  // `lines` is set only when the label wrapped; everything below that reads it is then the
  // old arithmetic with one line replaced by several, so an unwrapped box is as it was.
  const lines =
    wrap && role === "leaf" ? wrapLabel(label, tm, FONT, wrap) : undefined;
  const lineH = tm.lineHeight(FONT);
  const textW = lines
    ? Math.max(...lines.map((l) => tm.width(l, FONT)))
    : tm.width(label, FONT);
  // An eliminable box is at least as wide as its tag. The tag is centred over the box, and
  // a tag wider than the box overhangs it into the lanes where the fan curves arrive and
  // leave, and into the tag of the next ghost along a series.
  const w = Math.max(
    caretW + textW + 2 * PAD_X,
    state === "eliminable" ? tm.width(OTIOSE_TAG_TEXT, OTIOSE_TAG_SIZE) : 0,
  );
  // The ports stay on the box's own vertical centre, which every wire and every neighbour
  // centres on, so a taller box needs nothing else from the series or the stack it is in.
  const h = (lines ? lineH * lines.length : lineH) + 2 * PAD_Y;
  return {
    w,
    h,
    state,
    ...(state === "eliminable" ? { tagBand: k.TAG_BAND } : {}),
    // A known-FALSE leaf stops the circuit, and says so in INK alone: `dead` has its own
    // box stroke and wash, where unknown is the plain grey pass-through. No break glyph is
    // drawn at it (Meng, 2026-11-27: "the colour should be sufficient to indicate that the
    // current stops"); §25.4 tells N/A from undetermined by that ink.
    emit(ox, oy, out) {
      const cy = oy + h / 2;
      out.push({
        kind: "box",
        id,
        rect: { x: ox, y: oy, w, h },
        role,
        state,
        tentative: tentative || undefined,
        act: { t: "value", id },
      });
      if (role === "placeholder")
        out.push({
          kind: "text",
          at: { x: ox + PAD_X, y: cy },
          text: "▸",
          anchor: "middle",
          state,
          tag: "caret",
          act: { t: "fold", id },
        });
      out.push({
        kind: "text",
        at: { x: ox + caretW + (w - caretW) / 2, y: cy },
        text: label,
        anchor: "middle",
        state,
        id,
        // The words are the box for clicking: the label is a sibling of the rect, not a child,
        // so delegation (`closest("[data-value]")`) misses a click on it unless it carries the act.
        act: { t: "value", id },
        // A wrapped label stays ONE text, centred on the box, and says how it breaks.
        ...(lines ? { lines, pitch: lineH } : {}),
      });
      if (state === "eliminable")
        out.push({
          kind: "text",
          at: { x: ox + w / 2, y: oy - TAG_RISE },
          text: OTIOSE_TAG_TEXT,
          anchor: "middle",
          state,
          tag: "otiose",
          size: OTIOSE_TAG_SIZE,
        });
      else if (tag)
        // riding a TYPICALLY presumption (DESIGN §22) or a grounding assumption
        out.push({
          kind: "text",
          at: { x: ox + w / 2, y: oy - TAG_RISE },
          text: tag.text,
          anchor: "middle",
          state,
          tag: tag.kind,
          size: 10,
        });
      return { inPort: { x: ox, y: cy }, outPort: { x: ox + w, y: cy } };
    },
  };
}

/** Inert text rendered UNBOXED, with left/right ports at its vertical center so a
 *  series wire connects through it (DESIGN §17). Two styles:
 *  - 'on-wire':    the series leaves the inert's span as a gap; text sits on the line.
 *  - 'below-wire': the inert draws a continuous wire across its span; text drops below. */
// clearance between the wire and the nearest edge of connective text lives in
// Geometry.CONNECTIVE_GAP — shared by above-wire / below-wire / straddle-wire so
// they all hug the line identically. Ascent/descent are derived from the font.
const ascent = (k: Geometry) => k.FONT * ASCENT_RATIO;
const descent = (k: Geometry) => k.FONT * 0.22;

/** Split inert prose into two width-balanced lines (for 'straddle-wire'). One word
 *  can't split -> single line.
 *
 *  FUTURE: generalize to N balanced lines straddling the wire (≈ N/2 above, N/2
 *  below) so we can set an entire paragraph's worth of verbatim inert prose in a
 *  compact block — e.g. balanceNLines(text, tm, targetWidth). Two lines is enough
 *  for now; the wire would thread the middle line (or the gap between the two
 *  central lines for even N). */
function balanceTwoLines(text: string, tm: TextMetrics, k: Geometry): string[] {
  const words = text.split(/\s+/).filter(Boolean);
  if (words.length < 2) return [text];
  let best = 1;
  let bestDiff = Infinity;
  for (let i = 1; i < words.length; i++) {
    const l = tm.width(words.slice(0, i).join(" "), k.FONT);
    const r = tm.width(words.slice(i).join(" "), k.FONT);
    const diff = Math.abs(l - r);
    if (diff < bestDiff) {
      bestDiff = diff;
      best = i;
    }
  }
  return [words.slice(0, best).join(" "), words.slice(best).join(" ")];
}

function inertInline(
  text: string,
  tm: TextMetrics,
  style: ConnectiveStyle,
  k: Geometry,
): Measured {
  const { FONT, PAD_Y, INERT_PAD, CONNECTIVE_GAP, STRADDLE_MIN_WIDTH } = k;
  const lineH = tm.lineHeight(FONT);

  // 'straddle-wire': long prose wraps to two balanced lines threading the
  // (unbroken) wire; short prose stays a single line above (adaptive — "for long
  // strings", DESIGN §17). So this style is a strict superset of 'above-wire'.
  if (style === "straddle-wire") {
    const singleW = tm.width(text, FONT) + 2 * INERT_PAD;
    const lines =
      singleW > STRADDLE_MIN_WIDTH ? balanceTwoLines(text, tm, k) : [text];
    if (lines.length === 2) {
      const w =
        Math.max(tm.width(lines[0], FONT), tm.width(lines[1], FONT)) +
        2 * INERT_PAD;
      const h = 2 * lineH + 2 * CONNECTIVE_GAP; // tight: the two lines hug the wire
      return {
        w,
        h,
        state: "inert",
        emit(ox, oy, out) {
          // the spine wire under the span is drawn by measureAnd (flow-styled, §20)
          const cy = oy + h / 2;
          const mid = ox + w / 2;
          out.push({
            kind: "text",
            at: { x: mid, y: cy - CONNECTIVE_GAP - descent(k) },
            text: lines[0],
            anchor: "middle",
            state: "inert",
            tag: "connective",
          });
          out.push({
            kind: "text",
            at: { x: mid, y: cy + CONNECTIVE_GAP + ascent(k) },
            text: lines[1],
            anchor: "middle",
            state: "inert",
            tag: "connective",
          });
          return { inPort: { x: ox, y: cy }, outPort: { x: ox + w, y: cy } };
        },
      };
    }
    style = "above-wire"; // single word: nothing to straddle
  }

  const w = tm.width(text, FONT) + 2 * INERT_PAD;
  const h = lineH + 2 * PAD_Y;
  return {
    w,
    h,
    state: "inert",
    emit(ox, oy, out) {
      const cy = oy + h / 2;
      const mid = ox + w / 2;
      if (style === "on-wire") {
        out.push({
          kind: "text",
          at: { x: mid, y: cy },
          text,
          anchor: "middle",
          state: "inert",
          tag: "connective",
        });
      } else {
        // spine wire under the span is drawn by measureAnd (flow-styled, §20)
        const baseline =
          style === "above-wire"
            ? cy - CONNECTIVE_GAP - descent(k)
            : cy + CONNECTIVE_GAP + ascent(k);
        out.push({
          kind: "text",
          at: { x: mid, y: baseline },
          text,
          anchor: "middle",
          state: "inert",
          tag: "connective",
        });
      }
      return { inPort: { x: ox, y: cy }, outPort: { x: ox + w, y: cy } };
    },
  };
}

/** A cubic Bézier connector with horizontal tangents (leaves the source rightward,
 *  enters the target from the left) — the Layman / box-model fan (DESIGN §17a). */
type Curve = Extract<ScenePrim, { kind: "curve" }>;
function hCurve(
  from: Pt,
  to: Pt,
  state: State,
  A: Axis = LR_AXIS,
  reach?: number,
): Curve {
  // Control-point reach = how far the curve stays HORIZONTAL out of each port before it
  // banks toward the bus. A stronger reach reads as a deliberate thrust off the box rather
  // than an immediate diagonal — the fan looks sprung, not slack. The vertical-spread term
  // dominates the fan (rungs far off the axis get more thrust); the cap keeps the tallest
  // fans from overshooting into an S.
  // The reach is along MAIN (the direction the fan travels) and the spread along CROSS,
  // so in TB the curve leaves the port DOWNWARD and banks sideways — the same sprung fan,
  // rotated with everything else.
  const dMain = Math.abs(A.mainOf(to) - A.mainOf(from));
  const dCross = Math.abs(A.crossOf(to) - A.crossOf(from));
  // `reach`, when given, replaces the sprung thrust: a fan that must stay inside its bus
  // lane (an OR with a call panel among its branches) passes half the lane's width.
  const t = reach ?? Math.min(120, Math.max(dMain * 0.75, dCross * 0.55, 30));
  return {
    kind: "curve",
    from,
    c1: A.pt(A.mainOf(from) + t, A.crossOf(from)),
    c2: A.pt(A.mainOf(to) - t, A.crossOf(to)),
    to,
    role: "conn",
    state,
  };
}
function cubicAt(c: Curve, t: number): Pt {
  const u = 1 - t;
  const [a, b, d, e] = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t];
  return {
    x: a * c.from.x + b * c.c1.x + d * c.c2.x + e * c.to.x,
    y: a * c.from.y + b * c.c1.y + d * c.c2.y + e * c.to.y,
  };
}
/** The rectangles a connector must not run through: every drawn box, NOT frame and panel,
 *  and the N/A note beside an IMPLIES rule's lamps (the ink of the sentence as `tm` measures
 *  it: it rises `ASCENT_RATIO` of its size above the baseline, which is the note's `at.y`,
 *  and the rest of the size is its descent). */
function solidRects(prims: ScenePrim[], tm: TextMetrics): Rect[] {
  return prims.flatMap((q): Rect[] => {
    if (q.kind === "box" || q.kind === "frame") return [q.rect];
    if (q.kind === "panel") return [{ x: q.at.x, y: q.at.y, w: q.w, h: q.h }];
    if (q.kind === "text" && q.tag === "note") {
      const size = q.size ?? NOTE_SIZE;
      return [
        {
          x: q.at.x,
          y: q.at.y - ASCENT_RATIO * size,
          w: tm.width(q.text, size),
          h: size,
        },
      ];
    }
    return [];
  });
}
/** Does the curve pass strictly inside any of the rectangles (1px inset, so a curve that
 *  merely touches an edge does not count)? */
function curveCrosses(c: Curve, rects: Rect[]): boolean {
  for (let i = 1; i < 64; i++) {
    const q = cubicAt(c, i / 64);
    for (const r of rects)
      if (
        q.x > r.x + 1 &&
        q.x < r.x + r.w - 1 &&
        q.y > r.y + 1 &&
        q.y < r.y + r.h - 1
      )
        return true;
  }
  return false;
}

function measure(e: IRExpr, ctx: Ctx): Measured {
  const { vs, tm, k } = ctx;

  if (e.$type === "InertE")
    return inertInline(e.text, tm, vs.connectiveStyle, k);

  if (e.$type === "Not") {
    // NOT grammar (DESIGN §21): a scope FRAME round a complex negand (so you can see
    // exactly what's negated) + an inverter BUBBLE on the output. The negand renders
    // its own internal flow; current flips at the bubble (downstream closes iff the
    // inside is open). Nests naturally: not(x(not(ys))) -> frames within frames.
    const inner = measure(e.negand, ctx);
    const complex =
      e.negand.$type === "And" ||
      e.negand.$type === "Or" ||
      e.negand.$type === "Not";
    const NPX = k.NOT_PAD_X;
    const NPY = k.NOT_PAD_Y;
    const LBL = complex ? k.NOT_LABEL : 0;
    const BR = k.NOT_R; // bubble radius
    const BUB = k.NOT_BUBBLE; // output room for the bubble
    const band = LBL + NPY; // symmetric top/bottom so the port stays centred
    const framW = inner.w + 2 * NPX;
    const w = framW + BUB;
    const h = inner.h + 2 * band;
    return {
      w,
      h,
      state: renderState(ctx, e.id),
      emit(ox, oy, out) {
        if (complex)
          out.push({
            kind: "frame",
            rect: { x: ox, y: oy, w: framW, h },
            label: "NOT",
          });
        const at = out.length;
        const p = inner.emit(ox + NPX, oy + band, out);
        const cy = p.inPort.y;
        // A NOT drawn IMMEDIATELY round a leaf (no frame, so `complex` is false) marks that
        // leaf's box `negated`; the negand of a NOT with a frame, and an inert or implication
        // negand, draw no leaf box and mark nothing.
        let negatedLeaf = false;
        if (!complex)
          for (const q of out.slice(at))
            if (q.kind === "box" && q.id === e.negand.id && q.role === "leaf") {
              q.negated = true;
              negatedLeaf = true;
            }
        if (!complex)
          out.push({
            kind: "text",
            at: { x: ox + NPX + inner.w / 2, y: oy + band - 5 },
            text: "NOT",
            anchor: "middle",
            state: "inert",
            tag: "heading",
            size: 11,
            id: e.id,
          });
        const bubbleX = ox + framW;
        // lead in: source-side current reaches the negand
        out.push({
          kind: "wire",
          path: [{ x: ox, y: cy }, p.inPort],
          role: "rung",
          state: "inert",
          flow: flowFor(ctx.em, !!ctx.em?.get(e.id)?.inE, false),
        });
        // what the NOT lets on: the flow of the wire past the bubble (below)
        const onward = flowFor(
          ctx.em,
          !!ctx.em?.get(e.id)?.outE,
          trueConducts(ctx.gvalues, e),
        );
        // negand output up to the bubble (shows the INSIDE's flow)
        out.push({
          kind: "wire",
          path: [p.outPort, { x: bubbleX - BR, y: cy }],
          role: "rung",
          state: "inert",
          flow: flowFor(
            ctx.em,
            !!ctx.em?.get(e.negand.id)?.outE,
            trueConducts(ctx.gvalues, e.negand),
          ),
          // On a negated leaf's wire only: the current the NOT passes on, which a renderer
          // may show arriving at the bubble, and the leaf it comes from. `flow` above is
          // unchanged.
          ...(negatedLeaf && onward ? { onward, leaf: e.negand.id } : {}),
        });
        // The bubble carries the NOT's OUTPUT value so the renderer can fill it (Meng,
        // 2026-10-05): a false negand makes the NOT true, a true one makes it false. Honest
        // values, as for box ink. Omitted while unknown, which keeps every unanswered
        // scene exactly as it was.
        const out3 = ctx.values.get(e.id);
        out.push({
          kind: "glyph",
          at: { x: bubbleX, y: cy },
          role: "inverter",
          ...(out3 === "TrueV" || out3 === "FalseV" ? { value: out3 } : {}),
        });
        // past the bubble = INVERTED (closes iff the inside is open)
        out.push({
          kind: "wire",
          path: [
            { x: bubbleX + BR, y: cy },
            { x: ox + w, y: cy },
          ],
          role: "rung",
          state: "inert",
          flow: onward,
        });
        return { inPort: { x: ox, y: cy }, outPort: { x: ox + w, y: cy } };
      },
    };
  }

  if (e.$type === "Implies") return measureImplies(e, ctx);

  if (e.$type !== "And" && e.$type !== "Or") {
    // Three ways a leaf's conducting value can be something other than a plain given
    // fact, and the tag has to name which — a reader who cannot tell an answer from an
    // assumption cannot audit the verdict.
    // `declared` is a DECLARATION-site fact and stays true whatever the knobs say — it is
    // what earns the tentative dash. `withheld` is the narrower thing: a presumption that
    // exists, was not answered over, and is currently switched off. Saying "typically off"
    // on a leaf whose value the user supplied themselves would be a lie about whose
    // answer it is.
    const declared = vs.provenance.get(e.id) === "default";
    const assumed = ctx.assumed.has(e.id);
    const withheld =
      !vs.respectDefaults && vs.defaults.has(e.id) && !vs.valuation.has(e.id);
    const tag = assumed
      ? {
          text:
            (ctx.gvalues.get(e.id) === "TrueV"
              ? "assumed true"
              : "assumed false") + (withheld ? " (typically off)" : ""),
          kind: "assumed" as const,
        }
      : declared || withheld
        ? {
            text: withheld ? "typically off" : "typically",
            kind: "typically" as const,
          }
        : undefined;
    return leafBox(
      e.id,
      e.label,
      renderState(ctx, e.id),
      e.chip ? "chip" : "leaf",
      tm,
      k,
      declared || assumed || withheld,
      tag,
      leafWrapOf(ctx),
    );
  }

  if (vs.foldSet.has(e.id)) {
    return leafBox(
      e.id,
      foldLabel(e),
      renderState(ctx, e.id),
      "placeholder",
      tm,
      k,
    );
  }

  if (e.$type === "And" && e.call) return measurePanel(e, ctx);
  return e.$type === "And" ? measureAnd(e, ctx) : measureOr(e, ctx);
}

/** Is this node a call panel (a call drawn expanded in place)? */
const isPanel = (e: IRExpr): e is And => e.$type === "And" && e.call === true;

/** The children of a node, whatever its kind. */
function kidsOf(e: IRExpr): readonly IRExpr[] {
  if (e.$type === "And" || e.$type === "Or") return e.args;
  if (e.$type === "Not") return [e.negand];
  if (e.$type === "Implies") return [e.scope, e.requirement];
  return [];
}

/** Does this subtree DRAW a call panel under the current folds? A folded group draws a
 *  placeholder box and nothing inside it. */
function drawsPanel(e: IRExpr, fold: ReadonlySet<NodeId>): boolean {
  if (fold.has(e.id)) return false;
  return isPanel(e) || kidsOf(e).some((k) => drawsPanel(k, fold));
}

/** Every call panel that is NOT folded — it would be drawn open if its ancestors were. */
function openPanelIds(
  e: IRExpr,
  fold: ReadonlySet<NodeId>,
  out: Set<NodeId> = new Set(),
): Set<NodeId> {
  if (isPanel(e) && !fold.has(e.id)) out.add(e.id);
  kidsOf(e).forEach((k) => openPanelIds(k, fold, out));
  return out;
}

/**
 * A valuation without its entries on OPEN call panels. A value on a group is an override
 * (DESIGN §19): the group takes it and its children are not consulted. On a FOLDED panel
 * that is the point — the box is the call as a whole, and the reader can answer it as one.
 * On an OPEN panel it would make the circuit conduct (or not) through a panel whose drawn
 * contents say otherwise, with nothing on the panel to show why. So an override on a panel
 * holds only while the panel is folded: opening it sets the value aside (the contents
 * decide), and folding it again brings it back. Callers may therefore spread a value over
 * every copy of a call, folded or not (`spreadValue`), and the picture stays honest.
 */
function dropOpenPanels(
  val: ReadonlyMap<NodeId, UBoolValue>,
  open: ReadonlySet<NodeId>,
): ReadonlyMap<NodeId, UBoolValue> {
  if (![...open].some((id) => val.has(id))) return val;
  const out = new Map(val);
  open.forEach((id) => out.delete(id));
  return out;
}

/** Levels of call panels in a tree, folds ignored (`Scene.panelDepth`). */
function panelLevels(e: IRExpr): number {
  const below = Math.max(0, ...kidsOf(e).map(panelLevels));
  return isPanel(e) ? below + 1 : below;
}

/**
 * A CALL PANEL — a call drawn expanded in place: the called rule's body, with the call's
 * actual arguments substituted, inside a filled rounded box named after the call as written.
 *
 * Measured like the NOT scope frame (DESIGN §21): padding on every side, a name band at the
 * top, the same band mirrored at the bottom so the ports sit on the panel's own axis (a series
 * joins its children port to port with a straight wire, so an off-centre port would draw a
 * slant), and wire stubs carrying current from the panel's edge to its contents and back.
 * The panel is at least as wide as its name, with the contents centred when the name is wider.
 *
 * Not drawn here: the shade. The panel prim carries `depth` and the scene carries
 * `panelDepth`, and the renderer turns the pair into a colour, so a palette change never
 * needs a re-layout.
 */
function measurePanel(e: And, ctx: Ctx): Measured {
  const { tm, k } = ctx;
  const { PANEL_PAD_X, PANEL_PAD_Y, PANEL_LABEL, PANEL_FONT } = k;
  const depth = ctx.panelNest;
  ctx.panelNest = depth + 1;
  const inner = measureAnd(e, ctx);
  ctx.panelNest = depth;
  const label = e.label ?? foldLabel(e);
  const name = `▾ ${label}`;
  const band = PANEL_LABEL + PANEL_PAD_Y;
  const w = Math.max(
    inner.w + 2 * PANEL_PAD_X,
    tm.width(name, PANEL_FONT) + 2 * PANEL_PAD_X,
  );
  const h = inner.h + 2 * band;
  const TB = ctx.axis.orient === "TB";
  return {
    w,
    h,
    state: inner.state,
    emit(ox, oy, out) {
      out.push({
        kind: "panel",
        id: e.id,
        at: { x: ox, y: oy },
        w,
        h,
        depth,
        label,
      });
      out.push({
        kind: "text",
        at: { x: ox + PANEL_PAD_X, y: oy + PANEL_LABEL - 1 },
        text: name,
        anchor: "start",
        state: "inert",
        tag: "panel",
        size: PANEL_FONT,
        id: e.id,
        act: { t: "fold", id: e.id },
      });
      const ix = ox + (w - inner.w) / 2;
      const p = inner.emit(ix, oy + band, out);
      // The stubs leave the contents the way their ports face: sideways across the padding
      // when a port is on the contents' left or right edge (every LR layout, and an OR in TB,
      // which is still drawn LR), vertically only when it is on the top or bottom edge (a TB
      // series). A vertical stub crosses the name band; TB panels are not designed yet.
      const side = (pt: Pt) =>
        Math.abs(pt.x - ix) < 0.5 || Math.abs(pt.x - (ix + inner.w)) < 0.5;
      const edgeIn: Pt =
        TB && !side(p.inPort)
          ? { x: p.inPort.x, y: oy }
          : { x: ox, y: p.inPort.y };
      const edgeOut: Pt =
        TB && !side(p.outPort)
          ? { x: p.outPort.x, y: oy + h }
          : { x: ox + w, y: p.outPort.y };
      out.push({
        kind: "wire",
        path: [edgeIn, p.inPort],
        role: "rung",
        state: "inert",
        flow: flowFor(ctx.em, !!ctx.em?.get(e.id)?.inE, false),
      });
      out.push({
        kind: "wire",
        path: [p.outPort, edgeOut],
        role: "rung",
        state: "inert",
        flow: flowFor(
          ctx.em,
          !!ctx.em?.get(e.id)?.outE,
          trueConducts(ctx.gvalues, e),
          provisionalConducts(ctx, e),
        ),
      });
      return { inPort: edgeIn, outPort: edgeOut };
    },
  };
}

/** AND: series, children centered vertically. Inert children render inline and
 *  ride the wire; a leading inert thus sits to the LEFT of the next element. */
function measureAnd(e: And, ctx: Ctx): Measured {
  const { GAP_SERIES } = ctx.k;
  const A = ctx.axis;
  const kids = e.args.map((a) => measure(a, ctx));
  // The series ACCUMULATES on main and CENTRES on cross — which axis is which is the
  // whole of the LR/TB difference (DESIGN §5.3, and see `Axis`).
  const crossE = Math.max(...kids.map((m) => A.cross(m)));
  const mainE =
    kids.reduce((s, m) => s + A.main(m), 0) + GAP_SERIES * (kids.length - 1);
  // A child's tag reaches above the series' own top edge when the child's top is that edge:
  // in LR every child is centred on the cross axis, so a shorter one sits (crossE - its
  // height) / 2 below it, and in TB the series runs down and only the first child's top is
  // the series' own. The OR that holds this series as a rung reads the result (`tagBand`).
  const tagBand = Math.max(
    0,
    ...kids.map((m, i) =>
      m.tagBand === undefined
        ? 0
        : A.orient === "TB"
          ? i === 0
            ? m.tagBand
            : 0
          : m.tagBand - (crossE - A.cross(m)) / 2,
    ),
  );
  return {
    ...A.size(mainE, crossE),
    state: "inert",
    ...(tagBand > 0 ? { tagBand } : {}),
    emit(ox, oy, out) {
      const origin = { x: ox, y: oy };
      let mainPos = A.mainOf(origin);
      const crossO = A.crossOf(origin);
      const ports = kids.map((m) => {
        const c = crossO + (crossE - A.cross(m)) / 2; // <-- centered on the cross axis
        const at = A.pt(mainPos, c);
        const p = m.emit(at.x, at.y, out);
        mainPos += A.main(m) + GAP_SERIES;
        return p;
      });
      const fold = { t: "fold", id: e.id } as const;
      const tc = (n: IRExpr | undefined) =>
        n ? trueConducts(ctx.gvalues, n) : false;
      const pc = (n: IRExpr | undefined) =>
        n ? provisionalConducts(ctx, n) : false;
      // The element the wire at slot `i` comes out of, looking back through inert text, which
      // passes a wire on as it finds it.
      const source = (i: number): IRExpr | undefined => {
        for (let j = i; j >= 0; j--)
          if (e.args[j].$type !== "InertE") return e.args[j];
        return undefined;
      };
      // The open connector (DESIGN §20): the leader has not reached the wire, and a streamer
      // would be lit only because the box it runs INTO conducts on its own, while the wire
      // comes out of a box or a NOT that passes nothing (a leaf that is FALSE or unanswered,
      // a NOT that does not conduct). Such a wire carries no current, so it is tagged `unfed`
      // and the weight look draws it open, one open wire from the element that stopped the
      // current to the box; the box's thick line is the one mark of its closure. A wire out
      // of a group, a fold or an implication, a box under a NOT, a group or a fold as the box
      // it runs into, and a box that is not drawn TRUE are left as they were. The caller has
      // checked that the wire is a streamer and the leader has not arrived.
      const unfed = (i: number, next: IRExpr | undefined): boolean => {
        const s = source(i);
        return (
          isTrueLeafBox(ctx, next) &&
          tc(next) &&
          !!s &&
          !tc(s) &&
          (s.$type === "Not" || isLeafKind(s))
        );
      };
      const tag = (
        flow: Flow | undefined,
        leader: boolean,
        i: number,
        next: IRExpr | undefined,
      ) =>
        flow === "streamer" && !leader && unfed(i, next)
          ? { unfed: true as const }
          : {};
      // connectors between consecutive children
      for (let i = 0; i < ports.length - 1; i++) {
        const leader = !!ctx.em?.get(e.args[i].id)?.outE;
        const local = tc(e.args[i]) || tc(e.args[i + 1]);
        const tentative = pc(e.args[i]) || pc(e.args[i + 1]); // adjacent presumption (§22)
        const flow = flowFor(ctx.em, leader, local, tentative);
        out.push({
          kind: "wire",
          path: [ports[i].outPort, ports[i + 1].inPort],
          role: "rung",
          state: "inert",
          act: fold,
          flow,
          ...tag(flow, leader, i, e.args[i + 1]),
        });
      }
      // spine UNDER each inert connective (a pass-through) — same current as its
      // surroundings, so it matches (DESIGN §20). Skipped for 'on-wire' (a real gap).
      if (ctx.vs.connectiveStyle !== "on-wire")
        e.args.forEach((a, i) => {
          if (a.$type !== "InertE") return;
          const leader = !!ctx.em?.get(a.id)?.inE;
          const local = tc(e.args[i - 1]) || tc(e.args[i + 1]);
          const tentative = pc(e.args[i - 1]) || pc(e.args[i + 1]);
          const flow = flowFor(ctx.em, leader, local, tentative);
          out.push({
            kind: "wire",
            path: [ports[i].inPort, ports[i].outPort],
            role: "rung",
            state: "inert",
            act: fold,
            flow,
            ...tag(flow, leader, i - 1, e.args[i + 1]),
          });
        });
      return {
        inPort: ports[0].inPort,
        outPort: ports[ports.length - 1].outPort,
      };
    },
  };
}

/** OR: parallel rungs stacked vertically, each centered horizontally, joined by a
 *  left and right bus. A leading inert run becomes a HEADING above the stack; the
 *  band is mirrored top+bottom so the stack stays centered and the rail stays
 *  straight (a poor-man's protrude band, DESIGN §5.6).
 *
 *  A DISJUNCTIVE MEDIAL inert (an inert BETWEEN two rungs, e.g. "or") just sits
 *  unboxed, centered in the gap between the boxes — the gap only widens if the text
 *  needs the room (DESIGN §17). Not connected to the buses; it carries no current.
 *
 *  A rung that draws a TAG above its box (`Measured.tagBand`: the otiose tag of an
 *  ELIMINABLE leaf) has to keep it clear of what sits above it. Under a medial inert the
 *  gap grows by the tag's band, and the inert stays where it was, centered in the part of
 *  the gap it always had, so the tag has the new room to itself (Meng, 2026-11-27: "we
 *  need to vertically space out the OR so it doesn't collide with the 'otios -- always
 *  open'", "otios" being the tag's text). Under a heading the heading's band grows the
 *  same way. With no connective and no heading the ordinary gap already holds the tag, as
 *  it always did. */
function measureOr(e: Or, ctx: Ctx): Measured {
  const { tm } = ctx;
  const { FONT, INERT_PAD, GAP_PARALLEL, BUS_PAD, HEAD_PAD, HEAD_DROP } = ctx.k;
  const lineH = tm.lineHeight(FONT);
  const head = leadingInert(e.args);
  // drop the leading inert run (the heading); fold the remaining inerts into the
  // gaps between the operative rungs they sit between.
  let start = 0;
  while (start < e.args.length && e.args[start].$type === "InertE") start++;

  const rungs: { node: IRExpr; m: Measured }[] = [];
  const gapLabel: (string | null)[] = []; // gapLabel[k] = inert between rung k and k+1
  let pending: string[] = [];
  // A CONSIDER lane that cannot be the one taken is drawn as what selects it and nothing
  // more: its chip, or its condition. The lane keeps its id, so its wires still read its
  // value; the boxes after the guard are simply not drawn.
  const ruledOut = new Set<NodeId>();
  if (e.consider) {
    const sw = considerOf(e, ctx.values);
    sw.lanes.forEach((l, i) => {
      if (sw.outcome.taken[i] === "FalseV") ruledOut.add(l.id);
    });
  }
  for (const it of e.args.slice(start)) {
    if (it.$type === "InertE") {
      pending.push(it.text);
    } else {
      if (rungs.length >= 1)
        gapLabel.push(pending.length ? pending.join(" ") : null);
      pending = [];
      const shown: IRExpr =
        it.$type === "And" && ruledOut.has(it.id) && it.args.length > 1
          ? { ...it, args: it.args.slice(0, 1) }
          : it;
      rungs.push({ node: it, m: measure(shown, ctx) });
    }
  }
  // (a trailing `pending` after the last rung would be a Post; dropped for now)

  const labelW = (k: number) =>
    gapLabel[k] ? tm.width(gapLabel[k] as string, FONT) + 2 * INERT_PAD : 0;
  const gapH = (k: number) =>
    gapLabel[k] ? Math.max(GAP_PARALLEL, lineH + 8) : GAP_PARALLEL;
  // The tag band of rung `i`, or 0: what it draws above its own top edge.
  const tagOf = (i: number) => rungs[i]?.m.tagBand ?? 0;
  // Extra room under the medial inert in gap `k`, for the tag of the rung below it.
  const tagRoom = (k: number) => (gapLabel[k] ? tagOf(k + 1) : 0);
  const colW = Math.max(
    0,
    ...rungs.map((r) => r.m.w),
    ...gapLabel.map((_, k) => labelW(k)),
  );
  const totalW = colW + 2 * BUS_PAD;
  const stackH =
    rungs.reduce((s, r) => s + r.m.h, 0) +
    gapLabel.reduce((s, _, k) => s + gapH(k) + tagRoom(k), 0);
  // The heading's own band is `headBand`, and the heading is set in it. A first rung that
  // draws a tag adds that tag's band under the heading, mirrored at the bottom like the
  // rest of the band so the stack stays centered.
  const headBand = head ? lineH + HEAD_PAD : 0;
  const band = headBand + (head ? tagOf(0) : 0);
  const h = stackH + 2 * band;
  // A branch that draws a call panel fills its whole row edge to edge, so the sprung fan —
  // which banks across the column on its way to a narrower, centred branch — cuts that
  // panel's corner (measured 2026-10-05: 9.6px into `qualifies by self-employment a` with
  // `has qualifying skills a` folded). Such an OR keeps its fan inside the bus lanes, which
  // no branch enters, and runs a straight stub from the lane to each branch's port. An OR
  // with no panel below it is drawn exactly as before.
  // The same banking cuts plain boxes too, whenever a narrower branch sits beyond a wider
  // one: the dairy's reading of the Oakhurst exemption drew `distribution`'s connector
  // through `packing` and `shipment`, the rung above it (2026-10-07). So emit() also takes
  // the lanes when any sprung curve would cross a box, frame or panel of another branch.
  // An OR whose fan crosses nothing is still drawn exactly as before.
  const panelLanes = rungs.some((r) => drawsPanel(r.node, ctx.vs.foldSet));

  return {
    w: totalW,
    h,
    state: "inert",
    // With no heading, the first rung's top edge is this stack's own, so its tag reaches
    // above the stack and whatever holds the stack has to make room for it.
    ...(!head && tagOf(0) > 0 ? { tagBand: tagOf(0) } : {}),
    emit(ox, oy, out) {
      const leftX = ox; // the OR's in-port: a single point all rungs fan from
      const rightX = ox + totalW; // the out-port, where they converge again
      const top = oy + band;
      const centerY = top + stackH / 2;
      const groupIn: Pt = { x: leftX, y: centerY };
      const groupOut: Pt = { x: rightX, y: centerY };
      let y = top;
      // the leader reaches the fan iff the OR's input is energized (DESIGN §20)
      const leaderIn = !!ctx.em?.get(e.id)?.inE;
      // Place every branch first, each into its own buffer, so the fan can be routed
      // knowing where all of them are; the buffers go out in the old order, so the
      // drawing order (and every scene that does not collide) is unchanged.
      const placed = rungs.map(({ node, m }, i) => {
        const buf: ScenePrim[] = [];
        if (i > 0) {
          const k = i - 1;
          const gh = gapH(k);
          if (gapLabel[k])
            buf.push({
              kind: "text",
              at: { x: ox + totalW / 2, y: y + gh / 2 + 4 },
              text: gapLabel[k] as string,
              anchor: "middle",
              state: "inert",
              tag: "connective",
            });
          y += gh + tagRoom(k);
        }
        const cx = ox + BUS_PAD + (colW - m.w) / 2; // <-- centered horizontally
        const p = m.emit(cx, y, buf);
        y += m.h;
        return { node, m, p, buf, rects: solidRects(buf, tm) };
      });
      const lanes =
        panelLanes ||
        placed.some(({ p }, i) => {
          const others = placed.flatMap((q, j) => (j === i ? [] : q.rects));
          return (
            curveCrosses(hCurve(groupIn, p.inPort, "inert"), others) ||
            curveCrosses(hCurve(p.outPort, groupOut, "inert"), others)
          );
        });
      placed.forEach(({ node, m, p, buf }) => {
        out.push(...buf);
        // organic Bézier fan: group port -> rung port, and back (DESIGN §17a).
        // Clicking a fan curve folds this OR (DESIGN §19).
        const fold = { t: "fold", id: e.id } as const;
        const local = trueConducts(ctx.gvalues, node); // this branch is a closed contact
        const tentative = provisionalConducts(ctx, node); // …on a rebuttable presumption (§22)
        const leaderOut = !!ctx.em?.get(node.id)?.outE;
        const inFlow = flowFor(ctx.em, leaderIn, local, tentative);
        const outFlow = flowFor(ctx.em, leaderOut, local, tentative);
        const laneIn: Pt = { x: leftX + BUS_PAD, y: p.inPort.y };
        const laneOut: Pt = { x: rightX - BUS_PAD, y: p.outPort.y };
        const inCurve = lanes
          ? hCurve(groupIn, laneIn, m.state, LR_AXIS, BUS_PAD / 2)
          : hCurve(groupIn, p.inPort, m.state);
        inCurve.act = fold;
        inCurve.flow = inFlow;
        out.push(inCurve);
        const outCurve = lanes
          ? hCurve(laneOut, groupOut, m.state, LR_AXIS, BUS_PAD / 2)
          : hCurve(p.outPort, groupOut, m.state);
        outCurve.act = fold;
        outCurve.flow = outFlow;
        out.push(outCurve);
        if (lanes && p.inPort.x > laneIn.x)
          out.push({
            kind: "wire",
            path: [laneIn, p.inPort],
            role: "rung",
            state: "inert",
            act: fold,
            flow: inFlow,
          });
        if (lanes && p.outPort.x < laneOut.x)
          out.push({
            kind: "wire",
            path: [p.outPort, laneOut],
            role: "rung",
            state: "inert",
            act: fold,
            flow: outFlow,
          });
        // No break glyph on the fan, whatever the rung's state. A DEAD rung — a false leaf,
        // a folded group pinned false, a NOT whose negand is true — says so in ink (Meng,
        // 2026-11-27: "the colour should be sufficient to indicate that the current
        // stops"): the dead stroke on a box, the filled NOT bubble and, with current shown,
        // an unlit wire out of the rung. An ELIMINABLE rung, a ghost that "cannot matter"
        // (DESIGN §15.1), is the dashed box and fan, with the tag over its box when it is a
        // leaf; Meng ruled the same for it on the same day ("get rid of the open switch on
        // the eliminable too").
      });
      if (head)
        out.push({
          kind: "text",
          at: { x: ox + totalW / 2, y: oy + headBand / 2 + HEAD_DROP },
          text: head,
          anchor: "middle",
          state: "inert",
          tag: "heading",
          size: 12.5,
          id: e.id,
          act: { t: "fold", id: e.id },
        });
      return { inPort: groupIn, outPort: groupOut };
    },
  };
}

/** The type size of the N/A note beside an IMPLIES rule's lamps, and the gap between the
 *  lamp's edge and the note (also kept clear after the note's last character, so the next
 *  thing on the rung's wire does not start on the note's ink). `measureImplies` reserves
 *  room from them and `emit` draws from them, so the two cannot drift. */
const NOTE_SIZE = 11;
const NOTE_GAP = 7;
const NA_NOTE = "N/A — the rule does not reach this case";
/** …said differently when the scope is false only because unanswered atoms were read as
 *  false: still N/A, but N/A on an assumption, and the note must not pass that off as a
 *  finding. */
const NA_NOTE_ON_READING = "N/A — on this reading of the unanswered facts";

/**
 * The N/A note an IMPLIES rule draws beside its lamps, or `undefined` when it draws none.
 *
 * N/A is not a stamp and not a path — it is BOTH LAMPS DARK, with the scope drawn in the
 * dead ink. We only say so in words when current reached the rule and its scope is
 * DEFINITIVELY open under the reading (a `?` scope is merely undetermined, and must not be
 * reported as N/A). Both `measureImplies` (to reserve the room) and its `emit` (to draw)
 * take the note from here.
 */
function naNote(e: Implies, ctx: Ctx): string | undefined {
  const inE = !!ctx.em?.get(e.id)?.inE;
  if (!inE || ctx.gvalues.get(e.scope.id) !== "FalseV") return undefined;
  return ctx.values.get(e.scope.id) === "FalseV" ? NA_NOTE : NA_NOTE_ON_READING;
}

/** IMPLIES — the seam, the changeover, and the two sinks (DESIGN §25).
 *
 * ONE path: `[scope] ══MUST══▶ [requirement]`, then the requirement's verdict throws a
 * CHANGEOVER — one pole, two throws — to a green lamp (complies) or a red one (in
 * breach). There is deliberately NO bypass: when the scope does not conduct, no
 * current leaves it and neither lamp lights. That is N/A, and the reader sees exactly
 * where it stopped. Drawing the vacuous case as a rung would make "the rule never
 * reached you" a co-equal way of COMPLYING, which it is not — it is a way of not
 * being asked (§25.3).
 */
function measureImplies(e: Implies, ctx: Ctx): Measured {
  const { tm, k } = ctx;
  const { FONT, SEAM_W, FORK_W, COIL_R, COIL_SEP, COIL_LABEL } = k;
  const s = measure(e.scope, ctx);
  const r = measure(e.requirement, ctx);
  const seam = e.seam ?? "⇒";

  // The N/A note is the one thing drawn beside the lamps that is not a lamp's label, and it
  // is a sentence: far wider than the COIL_LABEL room, which is sized for "complies" and
  // "in breach". So the room after the lamps is the wider of the two, and the note is
  // reserved ONLY when it will be drawn. `note` is decided here, once, and `emit` below
  // draws exactly this value, so the width reserved and the text drawn cannot drift.
  const note = naNote(e, ctx);
  const lampsW = FORK_W + 2 * COIL_R + COIL_LABEL;
  const noteReach =
    note === undefined
      ? 0
      : FORK_W + 2 * COIL_R + NOTE_GAP + tm.width(note, NOTE_SIZE) + NOTE_GAP;
  const w = s.w + SEAM_W + r.w + Math.max(lampsW, noteReach);
  // tall enough for the widest panel AND for the lamp pair to clear the axis
  const h = Math.max(s.h, r.h, 2 * (COIL_SEP + COIL_R + tm.lineHeight(FONT)));
  // A tag in the scope or the requirement reaches above the rule's own top edge unless the
  // rule is taller than that panel: both are centred on the axis, so a shorter one sits
  // (h - its height) / 2 below the top. The OR that holds this rule as a rung reads the
  // result (`tagBand`), as it does for a series.
  const tagBand = Math.max(
    0,
    ...[s, r].map((m) =>
      m.tagBand === undefined ? 0 : m.tagBand - (h - m.h) / 2,
    ),
  );

  return {
    w,
    h,
    state: renderState(ctx, e.id),
    ...(tagBand > 0 ? { tagBand } : {}),
    emit(ox, oy, out) {
      const cy = oy + h / 2; // the rule's axis
      const sp = s.emit(ox, cy - s.h / 2, out);
      const seamX = ox + s.w;
      const reqX = seamX + SEAM_W;
      const rp = r.emit(reqX, cy - r.h / 2, out);

      const em = ctx.em;
      const inE = !!em?.get(e.id)?.inE;
      const scopeOut = !!em?.get(e.scope.id)?.outE; // did current LEAVE the scope?
      // The lamps report the verdict UNDER THE READING — that is the entire point of a
      // grounding knob. With grounding 'none' these are the honest values unchanged.
      const lamps = lampsFor(e, ctx.gvalues, inE);

      // ── the seam: the drafter's own connective, ON the wire ────────────────────
      // The wire is drawn in TWO segments with a gap, so the connective sits in the
      // line rather than being struck through by it (the 'on-wire' idiom of §17).
      const seamMid = seamX + SEAM_W / 2;
      const gap = tm.width(seam, 12.5) / 2 + 8;
      const seamFlow = flowFor(
        em,
        scopeOut,
        trueConducts(ctx.gvalues, e.scope),
      );
      out.push({
        kind: "wire",
        path: [sp.outPort, { x: seamMid - gap, y: cy }],
        role: "rung",
        state: "inert",
        flow: seamFlow,
      });
      out.push({
        kind: "wire",
        path: [
          { x: seamMid + gap, y: cy },
          { x: reqX, y: cy },
        ],
        role: "rung",
        state: "inert",
        flow: seamFlow,
      });
      out.push({
        kind: "text",
        at: { x: seamMid, y: cy },
        text: seam,
        anchor: "middle",
        state: scopeOut ? "live" : "inert",
        tag: "seam",
        size: 12.5,
        id: e.id,
      });

      // ── the changeover: one pole, two throws (§25.4) ───────────────────────────
      // This segment carries the REQUIREMENT's own conduction, not the scope's. The
      // distinction is not pedantry: feeding it from `scopeOut` would draw a heavy,
      // live wire coming OUT of a requirement that did not conduct — a picture saying
      // current flowed through a failed contact, which is precisely the sort of lie
      // this whole notation exists to refuse. When the requirement fails, current goes
      // in and does not come out, and the changeover — sensing that — throws to red.
      // The red current therefore originates AT the pivot, which is honest: the pole is
      // fed by the rule's own supply and the requirement merely ACTUATES the switch.
      // That compression (one device instead of a `[Q]`/`[/Q]` pair of rungs) is the
      // whole reason the requirement gets drawn once instead of twice.
      const pivotX = rp.outPort.x + FORK_W / 2;
      const coilX = rp.outPort.x + FORK_W + COIL_R;
      out.push({
        kind: "wire",
        path: [rp.outPort, { x: pivotX, y: cy }],
        role: "rung",
        state: "inert",
        flow: flowFor(em, lamps.green, false),
      });
      out.push({ kind: "glyph", at: { x: pivotX, y: cy }, role: "changeover" });

      const throwTo = (dy: number, lit: boolean) => {
        const to = { x: coilX - COIL_R, y: cy + dy };
        const from = { x: pivotX, y: cy };
        const c = hCurve(from, to, "inert");
        c.flow = flowFor(em, lit, false);
        out.push(c);
      };
      throwTo(-COIL_SEP, lamps.green);
      throwTo(COIL_SEP, lamps.red);

      out.push({
        kind: "coil",
        at: { x: coilX, y: cy - COIL_SEP },
        role: "green",
        lit: lamps.green,
        label: "complies",
        id: e.id,
      });
      out.push({
        kind: "coil",
        at: { x: coilX, y: cy + COIL_SEP },
        role: "red",
        lit: lamps.red,
        label: "in breach",
        id: e.id,
      });

      // The N/A note (`naNote` says when), in the room `measureImplies` reserved for it.
      if (note !== undefined)
        out.push({
          kind: "text",
          at: { x: coilX + COIL_R + NOTE_GAP, y: cy },
          text: note,
          anchor: "start",
          state: "inert",
          tag: "note",
          size: NOTE_SIZE,
        });

      return { inPort: sp.inPort, outPort: { x: ox + w, y: cy } };
    },
  };
}

/**
 * The HEAD as a terminal node (`ViewSpec.headAsSink`) — the decision's own name, in a
 * box, sitting between the body and the sink terminal.
 *
 * Why it is worth a node at all. A Layman Allen normalised diagram is read left to right
 * and names BOTH ends: the subject at the left margin, the consequent at the right. Our
 * ladder has always drawn the left end as a power terminal and the right end as another,
 * so the picture said what had to be true and never said what followed — the reader had
 * to carry the rule's name in from the caption. This puts it in the diagram itself.
 *
 * Three properties, each load-bearing:
 *
 *   NO `act`. The head's value is DERIVED — it holds exactly when the body conducts —
 *   so a click that cycled it would be offering to set something that is not settable.
 *   `svg.ts` keys `lad-clickable` off `act`, so omitting it is the whole fix.
 *
 *   NO break glyph. A `dead` head takes the dead ink, as the body does, and nothing
 *   else: no scene draws an open-contact break for any element any more (Meng,
 *   2026-11-27: "the colour should be sufficient to indicate that the current stops").
 *
 *   STATE COMES FROM THE BODY, not from `fn.id`. `values` is filled by walking
 *   `fn.body`, so `fn.id` is simply absent from it; reading state off the body's id is
 *   both correct and the only reading that stays correct if the two id spaces ever
 *   overlap.
 *
 * The label drops L4's backticks — a wire name arrives as `` `theft is robbery` ``
 * (`viz-adapter.ts`: `name: viz.name.label`), and the backticks are that language's
 * quoting for a spaced identifier, not part of the name a reader should see.
 */
function headSink(
  fn: FunDecl,
  ctx: Ctx,
): { label: string; w: number; h: number; state: State } | null {
  const { tm, k } = ctx;
  const label = fn.name.replace(/`/g, "").trim();
  if (label === "") return null;
  return {
    label,
    w: tm.width(label, k.FONT) + 2 * k.PAD_X,
    h: tm.lineHeight(k.FONT) + 2 * k.PAD_Y,
    state: renderState(ctx, fn.body.id),
  };
}

export function layout(
  fn: FunDecl,
  vs: ViewSpec,
  tm: TextMetrics,
  k: Geometry = PIXEL_GEOMETRY,
): Scene {
  const { LEAD, MARGIN } = k;
  const prims: ScenePrim[] = [];
  // Two axes, applied in order, and the order matters: dropping a TYPICALLY default
  // turns its leaf back into an open question, which GROUNDING may then answer. Run
  // them the other way and a stripped default would never be reachable by the knob.
  // An override on an OPEN call panel is set aside (see `dropOpenPanels`).
  const open = openPanelIds(fn.body, vs.foldSet);
  const valuation = dropOpenPanels(effectiveValuation(vs), open);
  const values = new Map<NodeId, UBoolValue>();
  nodeValue(fn.body, valuation, values);
  const { values: gvalues, assumed } = groundValues(
    fn.body,
    valuation,
    values,
    vs.grounding,
  );
  // …and once more on `valuation` ALONE, which is the yardstick `provisionalConducts`
  // measures against. Cheap (one more three-valued walk) and it is the only formulation
  // that catches an assumption contributing through a NOT or through vacuity.
  const strict = new Map<NodeId, UBoolValue>();
  nodeValue(fn.body, dropOpenPanels(vs.valuation, open), strict);
  const em = vs.showCurrent ? new Map<NodeId, Energ>() : null;
  // Current flows under the READING, not under the bare facts — that is what makes the
  // knob visible at all. Render state below still reads `values`.
  if (em) energize(fn.body, true, gvalues, em, valuation);
  const ctx: Ctx = {
    vs,
    tm,
    k,
    axis: axisFor(vs.orient),
    values,
    gvalues,
    assumed,
    strict,
    em,
    panelNest: 0,
  };
  const m = measure(fn.body, ctx);
  const ox = MARGIN + LEAD;
  const oy = MARGIN;
  const { inPort, outPort } = m.emit(ox, oy, prims);
  prims.push({
    kind: "wire",
    path: [{ x: MARGIN, y: inPort.y }, inPort],
    role: "rail",
    state: "inert",
    flow: em ? "closed" : undefined,
  });
  prims.push({
    kind: "glyph",
    at: { x: MARGIN, y: inPort.y },
    role: "power-terminal",
  });

  // An IMPLIES already HAS its sinks — the two lamps (DESIGN §25.4). A right rail and
  // a second power terminal on top of them would draw the same thing twice, and would
  // claim the rule "conducts" past a breach, which it does not. This is where §25.2's
  // observation is paid off: what was a second power terminal BECOMES the two lamps
  // that report the verdict.
  const twoSinks = fn.body.$type === "Implies";
  // The head is drawn only where there IS one sink to put it in front of. An `Implies`
  // body already ends in the two lamps, and those lamps are the consequent (§25.4), so
  // `headAsSink` is deliberately inert there rather than inventing a third terminal.
  const head = !twoSinks && vs.headAsSink ? headSink(fn, ctx) : null;
  let sinkX = ox + m.w + LEAD;
  if (!twoSinks) {
    const railFlow = flowFor(
      em,
      !!em?.get(fn.body.id)?.outE,
      trueConducts(gvalues, fn.body),
      provisionalConducts(ctx, fn.body),
    );
    prims.push({
      kind: "wire",
      path: [outPort, { x: sinkX, y: outPort.y }],
      role: "rail",
      state: "inert",
      flow: railFlow,
    });
    if (head) {
      const hy = outPort.y - head.h / 2;
      prims.push({
        kind: "box",
        id: fn.id,
        rect: { x: sinkX, y: hy, w: head.w, h: head.h },
        role: "head",
        state: head.state,
      });
      prims.push({
        kind: "text",
        at: { x: sinkX + head.w / 2, y: outPort.y },
        text: head.label,
        anchor: "middle",
        state: head.state,
        id: fn.id,
      });
      // The run OUT of the head carries exactly what ran into it — the head is a
      // pass-through, not a gate — so both segments take the body's own flow.
      prims.push({
        kind: "wire",
        path: [
          { x: sinkX + head.w, y: outPort.y },
          { x: sinkX + head.w + LEAD, y: outPort.y },
        ],
        role: "rail",
        state: "inert",
        flow: railFlow,
      });
      sinkX += head.w + LEAD;
    }
    prims.push({
      kind: "glyph",
      at: { x: sinkX, y: outPort.y },
      role: "power-terminal",
    });
  }

  const w =
    ox + m.w + (twoSinks ? 0 : LEAD) + (head ? head.w + LEAD : 0) + MARGIN;
  // The root's `outE` IS the end-to-end answer: `energize` seeds the body with the
  // source rail's current, so the body conducting out means the leader reached the
  // sink. No second pass needed — the forward pass already knows (DESIGN §20 / G1).
  const complete = em ? !twoSinks && !!em.get(fn.body.id)?.outE : undefined;
  // "Made" and "made ON WHAT" are two different questions, and a circuit can be complete
  // entirely on atoms nobody answered. `provisional` is that second answer: some element
  // actually carrying current does so on a presumption or an assumption. Scoped to
  // energized nodes so an untouched presumption elsewhere in the tree does not taint a
  // verdict it played no part in.
  const provisional = em
    ? allNodes(fn.body).some(
        (n) => em.get(n.id)?.outE && provisionalConducts(ctx, n),
      )
    : undefined;
  // The head box is ONE LINE tall and centred on the out-port, so in every tree drawn so
  // far it lands inside the body's own vertical extent. `Math.max` is there for the one
  // shape that could still poke out — a body whose out-port sits at its very bottom edge
  // — and costs nothing when it does not.
  const bottom = head ? Math.max(oy + m.h, outPort.y + head.h / 2) : oy + m.h;
  const panelDepth = panelLevels(fn.body);
  return {
    size: { w, h: bottom + MARGIN },
    prims,
    complete,
    provisional,
    ...(panelDepth > 0 ? { panelDepth } : {}),
  };
}

/** Cheap P0 metrics — proportional-ish estimate; good enough to prove centering.
 *  Swapped for Canvas/fontkit later (font parity, DESIGN §4.4). */
export const estimateMetrics: TextMetrics = {
  width: (t, s) => Math.max(1, t.length) * s * 0.56,
  lineHeight: (s) => s * 1.4,
};
