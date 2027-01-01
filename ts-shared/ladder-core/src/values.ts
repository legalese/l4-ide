/**
 * The three-valued reading of a ladder tree, the one every view of the tree uses: what each
 * node is worth under a valuation, where evaluation refuses, the lanes of a CONSIDER and the
 * outcome over them, the verdict the picture shows, and whether evaluation stops before it
 * has an answer.
 */
import type {
  IRExpr,
  FunDecl,
  Inert,
  NodeId,
  And,
  Or,
  UBoolValue,
} from "./types.js";
import { considerOutcome, and3, or3, not3 } from "./consider.js";
import type { ConsiderOutcome } from "./consider.js";
import type { Verdict } from "@repo/boolean-analysis";

/** What plain words of the text count as: FALSE among the alternatives of an OR, TRUE
 *  everywhere else. L4 decides it where the words are written and the wire says which
 *  (`context`), so words that a rewriting has moved into another group keep their value. */
export const inertValue = (e: Inert): UBoolValue =>
  e.context === "InertOr" ? "FalseV" : "TrueV";

/** Words of the text that an OR holds as a heading or an "or" between its alternatives: they
 *  are worth FALSE there, so they decide nothing. Words worth TRUE are an alternative of
 *  their own, which holds. */
export const isConnective = (e: IRExpr): e is Inert =>
  e.$type === "InertE" && e.context === "InertOr";

/** A tree read under a valuation: per node, its value, and whether evaluating it refuses. */
export interface TreeReading {
  readonly values: Map<NodeId, UBoolValue>;
  /** TRUE: evaluating the node refuses. FALSE: it does not. Unknown: that depends on answers
   *  not given yet. A node that refuses, or may, has no value (`UnknownV`). */
  readonly refuses: Map<NodeId, UBoolValue>;
}

/** Everything drawn directly inside a node. */
function partsOf(e: IRExpr): readonly IRExpr[] {
  switch (e.$type) {
    case "And":
    case "Or":
      return e.args;
    case "Not":
      return [e.negand];
    case "Implies":
      return [e.scope, e.requirement];
    default:
      return [];
  }
}

const holdsRefusal = (e: IRExpr): boolean =>
  ("refuses" in e && e.refuses !== undefined) || partsOf(e).some(holdsRefusal);

/**
 * Can this box be given a value? The one rule for what is clickable and for which entries of
 * a valuation count.
 *
 *  - Words of the text and the constants TRUE and FALSE cannot: the source says what they are.
 *  - A leaf that evaluation can only refuse at (`Leaf.refuses`) cannot: no answer is taken
 *    for it, so it is not a question.
 *  - A group can be given a value of its own (a folded group answered as one box) unless a
 *    refusal is inside it: whether evaluation reaches the refusal depends on the answers
 *    inside, which a value for the whole would hide. A call drawn open is different: it is
 *    asked as one box, as the query planner asks it, unless evaluating it can only refuse.
 */
export function takesValue(e: IRExpr): boolean {
  switch (e.$type) {
    case "InertE":
    case "TrueE":
    case "FalseE":
      return false;
    case "UBoolVar":
    case "App":
      return e.refuses === undefined;
    case "And":
      if (e.call) return readTree(e, new Map()).refuses.get(e.id) !== "TrueV";
      return !holdsRefusal(e);
    default:
      return !holdsRefusal(e);
  }
}

/** The value the valuation gives a whole node (a PIN), if it counts: an entry for a node that
 *  takes no value (`takesValue`) is ignored, and `UnknownV` is no answer. */
function pinOf(
  e: IRExpr,
  valuation: ReadonlyMap<NodeId, UBoolValue>,
): UBoolValue | undefined {
  const v = valuation.get(e.id);
  return v === undefined || v === "UnknownV" || !takesValue(e) ? undefined : v;
}

/**
 * Whether evaluating `parts` one after another stops. L4 reads them left to right, and a part
 * is reached only when every part before it leaves the result open: `passes` says, from a
 * part's value, whether evaluation goes on to the next, on TRUE in an AND, on FALSE in an OR.
 * `stops` says whether a part, reached as far as `reach` says, stops.
 */
function seriesStops(
  parts: readonly IRExpr[],
  reach: UBoolValue,
  passes: (v: UBoolValue) => UBoolValue,
  val: (e: IRExpr) => UBoolValue,
  stops: (e: IRExpr, reach: UBoolValue) => UBoolValue,
): UBoolValue {
  let any: UBoolValue = "FalseV";
  for (const part of parts) {
    any = or3(any, stops(part, reach));
    reach = and3(reach, passes(val(part)));
  }
  return any;
}
const onTrue = (v: UBoolValue) => v;

/** Per lane of a CONSIDER, whether evaluation stops in it: in its condition, where evaluation
 *  reaches that, or in its result, where the lane is taken. And whether every lane with a
 *  branch is ruled out. */
function lanesStop(
  lanes: readonly And[],
  outcome: ConsiderOutcome,
  condition: boolean,
  reach: UBoolValue,
  val: (e: IRExpr) => UBoolValue,
  stops: (e: IRExpr, reach: UBoolValue) => UBoolValue,
): { stops: UBoolValue[]; ruledOut: UBoolValue } {
  let noneBefore: UBoolValue = "TrueV";
  let ruledOut: UBoolValue = "TrueV";
  const perLane = lanes.map((lane, i): UBoolValue => {
    if (lane.lane === "missing") return "FalseV";
    const guard = lane.args[0];
    let here: UBoolValue = "FalseV";
    if (condition && guard) {
      here = stops(guard, and3(reach, noneBefore));
      noneBefore = and3(noneBefore, not3(val(guard)));
    }
    const taken = outcome.taken[i] ?? "UnknownV";
    ruledOut = and3(ruledOut, not3(taken));
    return or3(
      here,
      seriesStops(lane.args.slice(1), and3(reach, taken), onTrue, val, stops),
    );
  });
  return { stops: perLane, ruledOut };
}

/** Three-valued evaluation with a value for a whole node where the valuation gives one (a
 *  PIN, `pinOf`): such a node is read opaquely, whatever is inside it. Otherwise a group
 *  derives from its parts, and a leaf is unknown. Fills `out` for every id. */
function readNode(
  e: IRExpr,
  val: ReadonlyMap<NodeId, UBoolValue>,
  out: TreeReading,
): void {
  for (const part of partsOf(e)) readNode(part, val, out);
  const v = (n: IRExpr): UBoolValue => out.values.get(n.id) ?? "UnknownV";
  const r = (n: IRExpr, reach: UBoolValue = "TrueV"): UBoolValue =>
    and3(reach, out.refuses.get(n.id) ?? "FalseV");

  const settle = (n: IRExpr, value: UBoolValue, refuses: UBoolValue) => {
    out.values.set(n.id, refuses === "FalseV" ? value : "UnknownV");
    out.refuses.set(n.id, refuses);
  };

  let value: UBoolValue = "UnknownV";
  let refuses: UBoolValue = "FalseV";
  switch (e.$type) {
    case "InertE":
      value = inertValue(e);
      break;
    case "TrueE":
      value = "TrueV";
      break;
    case "FalseE":
      value = "FalseV";
      break;
    case "And":
      value = e.args.map(v).reduce(and3, "TrueV");
      refuses = seriesStops(e.args, "TrueV", onTrue, v, r);
      break;
    case "Or":
      if (e.consider) {
        // A CONSIDER is not the OR of its lanes: one lane is taken (`considerOutcome`). Each
        // lane carries "taken AND its result", and refuses only where evaluation gets to,
        // which replaces what was just read for it as a series, unless the valuation pins
        // the lane itself.
        const sw = considerOf(e, out.values);
        const { stops } = lanesStop(
          sw.lanes,
          sw.outcome,
          e.consider.kind === "condition",
          "TrueV",
          v,
          r,
        );
        sw.lanes.forEach((l, i) => {
          if (pinOf(l, val) === undefined)
            settle(l, sw.outcome.lanes[i]!, stops[i]!);
        });
        value = sw.outcome.value;
        refuses = stops.reduce(or3, "FalseV");
      } else {
        value = e.args.map(v).reduce(or3, "FalseV");
        refuses = seriesStops(e.args, "TrueV", not3, v, r);
      }
      break;
    case "Not":
      value = not3(v(e.negand));
      refuses = r(e.negand);
      break;
    case "Implies":
      // P → Q, three-valued: TRUE when the scope is FALSE (vacuously), as L4's #EVAL says.
      value = or3(not3(v(e.scope)), v(e.requirement));
      refuses = or3(r(e.scope), r(e.requirement, v(e.scope)));
      break;
    default:
      if (e.refuses !== undefined) refuses = "TrueV";
  }
  const pin = pinOf(e, val);
  if (pin !== undefined) settle(e, pin, "FalseV");
  else settle(e, value, refuses);
}

/** Every node's value and refusal under `valuation` (`TreeReading`). */
export function readTree(
  body: IRExpr,
  valuation: ReadonlyMap<NodeId, UBoolValue>,
): TreeReading {
  const out: TreeReading = { values: new Map(), refuses: new Map() };
  readNode(body, valuation, out);
  return out;
}

/** Every node's three-valued value under `valuation`, as the picture reads it: a group's
 *  value derives from its children unless the valuation pins it, a CONSIDER follows
 *  `considerOutcome`, words of the text count as their place in the rule says
 *  (`inertValue`), and a node where evaluation refuses, or may, has none. */
export function nodeValues(
  body: IRExpr,
  valuation: ReadonlyMap<NodeId, UBoolValue>,
): Map<NodeId, UBoolValue> {
  return readTree(body, valuation).values;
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
  return !g ? "TrueV" : (values.get(g.id) ?? "UnknownV");
}

/** What a lane gives when it is taken: everything after the guard, in series. */
function resultValue(lane: And, values: ReadonlyMap<NodeId, UBoolValue>) {
  return lane.args
    .slice(1)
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

/**
 * The verdict for a decision, read off the same three-valued node values the picture draws,
 * so it says exactly what the ladder shows.
 *
 *   no seam (body is not an Implies): the function's own value — TrueV `Holds`, FalseV
 *     `Fails`, else `Undetermined`.
 *   seam, scope FALSE:              `NotApplicable` — the rule never bit.
 *   seam, scope UNKNOWN:            `Undetermined`  — even if the requirement is met, we do
 *                                                     not know WHICH true it is.
 *   seam, scope TRUE + req TRUE:    `Complies`
 *   seam, scope TRUE + req FALSE:   `InBreach`
 *   seam, scope TRUE + req UNKNOWN: `Undetermined`
 *
 * Sound, not complete, next to `BooleanDecisionQuery.verdictOf`: that one reduces with an
 * ROBDD and settles `a ∨ ¬a` while `a` is unknown; this one evaluates each occurrence on its
 * own and says `Undetermined` there, as the ladder draws it grey. The boundary is pinned in
 * `verdict.test.ts`.
 *
 * Where evaluation refuses, or may refuse on answers not given yet, the verdict is
 * `Undetermined` too: `stopsFor` says which, and with which reason. A case that a CONSIDER
 * has no branch for still counts as FALSE here, so ask `stopsFor` about that first.
 */
export function verdictFor(
  fn: FunDecl,
  valuation: ReadonlyMap<NodeId, UBoolValue>,
): Verdict {
  const values = nodeValues(fn.body, valuation);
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

/** Whether evaluation stops before it has an answer (`stopsFor`). */
export interface Stop {
  /** TRUE: it surely stops. FALSE: it surely does not. Unknown: that depends on answers not
   *  given yet. */
  readonly value: UBoolValue;
  /** Where it stops, once that is sure and it is at a CONSIDER: the CONSIDER and the cases
   *  left that it has no branch for. */
  readonly at?: { readonly consider: Or; readonly missing: readonly string[] };
  /** Where it stops, once that is sure and it is at a refusal: the leaf, and the reason
   *  L4 refuses with. */
  readonly refusal?: { readonly leaf: NodeId; readonly reason: string };
  /** The CONSIDERs it may still stop at, while that depends on answers not given yet. */
  readonly open: readonly Or[];
}

/**
 * Whether evaluation stops under `valuation`, as L4 evaluates: left to right, an AND stops at
 * its first FALSE part and an OR at its first TRUE one, so a part is reached only when every
 * part before it leaves the result open. Two things stop it:
 *
 *  - a leaf it can only refuse at (`Leaf.refuses`). `REFUSE "x" OR a` refuses whatever `a` is;
 *    `a OR REFUSE "x"` is TRUE when `a` is;
 *  - a CONSIDER reached with every case it names ruled out, because it has no branch for the
 *    case at hand. The picture's values (`nodeValues`) count such a lane as FALSE, so
 *    `verdictFor` alone would call the rule failed where the evaluator says no answer.
 *
 * `answeredWhole` names call panels answered as one box: their insides are not evaluated,
 * so they are not looked into.
 */
export function stopsFor(
  fn: FunDecl,
  valuation: ReadonlyMap<NodeId, UBoolValue>,
  answeredWhole: ReadonlySet<NodeId> = new Set(),
): Stop {
  const values = nodeValues(fn.body, valuation);
  const val = (e: IRExpr): UBoolValue => values.get(e.id) ?? "UnknownV";
  let first: Pick<Stop, "at" | "refusal"> | undefined;
  const open: Or[] = [];
  /** How many nodes around the one being read have a value of their own, which the refusals
   *  inside them do not reach. */
  let pinned = 0;

  const considerStops = (e: Or, reach: UBoolValue): UBoolValue => {
    const { lanes, outcome } = considerOf(e, values);
    const inLanes = lanesStop(
      lanes,
      outcome,
      e.consider?.kind === "condition",
      reach,
      val,
      walk,
    );
    const stops = inLanes.stops.reduce(or3, "FalseV");
    const missing = lanes.filter((l) => l.lane === "missing");
    if (missing.length === 0) return stops;
    const here = and3(reach, inLanes.ruledOut);
    if (here === "TrueV")
      first ??= {
        at: {
          consider: e,
          missing: missing
            .filter((l) => outcome.taken[lanes.indexOf(l)] !== "FalseV")
            .map((l) => caseOf(l)),
        },
      };
    if (here === "UnknownV") open.push(e);
    return or3(stops, here);
  };

  const walk = (e: IRExpr, reach: UBoolValue): UBoolValue => {
    if (reach === "FalseV" || answeredWhole.has(e.id)) return "FalseV";
    const pin = pinOf(e, valuation) !== undefined;
    if (pin) pinned++;
    const stops = walkInto(e, reach);
    if (pin) pinned--;
    return stops;
  };

  const walkInto = (e: IRExpr, reach: UBoolValue): UBoolValue => {
    switch (e.$type) {
      case "And":
        return seriesStops(e.args, reach, onTrue, val, walk);
      case "Or":
        return e.consider
          ? considerStops(e, reach)
          : seriesStops(e.args, reach, not3, val, walk);
      case "Not":
        return walk(e.negand, reach);
      case "Implies":
        return or3(
          walk(e.scope, reach),
          walk(e.requirement, and3(reach, val(e.scope))),
        );
      case "UBoolVar":
      case "App":
        if (e.refuses === undefined || pinned > 0) return "FalseV";
        if (reach === "TrueV")
          first ??= { refusal: { leaf: e.id, reason: e.refuses } };
        return reach;
      default:
        return "FalseV";
    }
  };

  const value = walk(fn.body, "TrueV");
  return { value, ...(value === "TrueV" ? first : {}), open };
}

/** The case a lane with no branch stands for, as its chip or keyword says it. */
function caseOf(lane: And): string {
  const g = lane.args[0];
  if (!g) return "";
  if (g.$type === "InertE") return g.text;
  return "label" in g ? (g.label ?? "") : "";
}
