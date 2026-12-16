/**
 * The three-valued reading of a ladder tree: every node's value under a valuation, the
 * lanes of a CONSIDER and the outcome over them, and the verdict the picture shows.
 */
import type { IRExpr, FunDecl, NodeId, And, Or, UBoolValue } from "./types.js";
import { considerOutcome, and3 } from "./consider.js";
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
