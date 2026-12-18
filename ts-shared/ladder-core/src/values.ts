/**
 * The three-valued reading of a ladder tree: every node's value under a valuation, the
 * lanes of a CONSIDER and the outcome over them, the verdict the picture shows, and whether
 * evaluation stops at a case a CONSIDER has no branch for.
 */
import type { IRExpr, FunDecl, NodeId, And, Or, UBoolValue } from "./types.js";
import { considerOutcome, and3, not3 } from "./consider.js";
import type { ConsiderOutcome } from "./consider.js";
import type { Verdict } from "@repo/boolean-analysis";

const isOperative = (e: IRExpr): boolean => e.$type !== "InertE";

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
    // P → Q, three-valued: TRUE when the scope is FALSE (vacuously), as L4's #EVAL says.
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
 * own and says `Undetermined` there, as the ladder draws it grey. Every definite verdict here
 * is right. The boundary is pinned in `verdict.test.ts`.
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

const or3 = (a: UBoolValue, b: UBoolValue): UBoolValue =>
  a === "TrueV" || b === "TrueV"
    ? "TrueV"
    : a === "FalseV" && b === "FalseV"
      ? "FalseV"
      : "UnknownV";

/** Whether evaluation stops at a CONSIDER with no branch for the case at hand (`stopsFor`). */
export interface Stop {
  /** TRUE: it surely stops. FALSE: it surely does not. Unknown: that depends on answers not
   *  given yet. */
  readonly value: UBoolValue;
  /** Where it stops, once that is sure: the CONSIDER and the cases left that it has no
   *  branch for. */
  readonly at?: { readonly consider: Or; readonly missing: readonly string[] };
  /** The CONSIDERs it may still stop at, while that depends on answers not given yet. */
  readonly open: readonly Or[];
}

/**
 * Whether evaluation stops under `valuation`, as L4 evaluates: left to right, an AND stops at
 * its first FALSE part and an OR at its first TRUE one, so a part is reached only when every
 * part before it leaves the result open. A CONSIDER reached with every case it names ruled
 * out stops the evaluation, because it has no branch for the case at hand. The picture's
 * values (`nodeValues`) count such a lane as FALSE, so `verdictFor` alone would call the rule
 * failed where the evaluator says no answer.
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
  let at: Stop["at"];
  const open: Or[] = [];

  /** Does evaluating `parts` one after another stop? `passes` says, from a part's value,
   *  whether evaluation goes on to the next part: on TRUE in an AND, on FALSE in an OR. */
  const series = (
    parts: readonly IRExpr[],
    reach: UBoolValue,
    passes: (v: UBoolValue) => UBoolValue,
  ): UBoolValue => {
    let stops: UBoolValue = "FalseV";
    for (const part of parts.filter(isOperative)) {
      stops = or3(stops, walk(part, reach));
      reach = and3(reach, passes(val(part)));
    }
    return stops;
  };
  const onTrue = (v: UBoolValue) => v;

  const considerStops = (e: Or, reach: UBoolValue): UBoolValue => {
    const { lanes, outcome } = considerOf(e, values);
    const condition = e.consider?.kind === "condition";
    let stops: UBoolValue = "FalseV";
    let noneBefore: UBoolValue = "TrueV";
    let ruledOut: UBoolValue = "TrueV";
    lanes.forEach((lane, i) => {
      if (lane.lane === "missing") return;
      const guard = lane.args[0];
      if (condition && guard && isOperative(guard)) {
        stops = or3(stops, walk(guard, and3(reach, noneBefore)));
        noneBefore = and3(noneBefore, not3(val(guard)));
      }
      const taken = outcome.taken[i] ?? "UnknownV";
      stops = or3(
        stops,
        series(lane.args.slice(1), and3(reach, taken), onTrue),
      );
      ruledOut = and3(ruledOut, not3(taken));
    });
    const missing = lanes.filter((l) => l.lane === "missing");
    if (missing.length === 0) return stops;
    const here = and3(reach, ruledOut);
    if (here === "TrueV" && at === undefined)
      at = {
        consider: e,
        missing: missing
          .filter((l) => outcome.taken[lanes.indexOf(l)] !== "FalseV")
          .map((l) => caseOf(l)),
      };
    if (here === "UnknownV") open.push(e);
    return or3(stops, here);
  };

  const walk = (e: IRExpr, reach: UBoolValue): UBoolValue => {
    if (reach === "FalseV" || answeredWhole.has(e.id)) return "FalseV";
    switch (e.$type) {
      case "And":
        return series(e.args, reach, onTrue);
      case "Or":
        return e.consider
          ? considerStops(e, reach)
          : series(e.args, reach, not3);
      case "Not":
        return walk(e.negand, reach);
      case "Implies":
        return or3(
          walk(e.scope, reach),
          walk(e.requirement, and3(reach, val(e.scope))),
        );
      default:
        return "FalseV";
    }
  };

  const value = walk(fn.body, "TrueV");
  return { value, ...(value === "TrueV" && at ? { at } : {}), open };
}

/** The case a lane with no branch stands for, as its chip or keyword says it. */
function caseOf(lane: And): string {
  const g = lane.args[0];
  if (!g) return "";
  if (g.$type === "InertE") return g.text;
  return "label" in g ? (g.label ?? "") : "";
}
