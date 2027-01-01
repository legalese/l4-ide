/**
 * The CONSIDER rule: which lane of a switch is taken, and what the switch is worth.
 *
 * One function, used by everything that evaluates a CONSIDER three-valued: `nodeValues`
 * (so the picture), `verdictFor` (so the header) and the IDE's evaluator. The
 * decision diagram in `@repo/boolean-analysis` reads the same switch as a first-match chain,
 * which gives the same answers on every complete assignment.
 *
 * A CONSIDER takes exactly one lane. The lanes are the arms in source order, then the cases
 * it has no branch for (`And.lane === "missing"`), whose result is FALSE. Evaluation itself
 * stops at such a case; `stopsFor` says when it does.
 *
 *  - `"pattern"` (CONSIDER … WHEN …): a lane is taken when its chip is TRUE. The chips
 *    exclude each other, so one TRUE chip rules out every other lane, and when every lane
 *    but one is ruled out, the one left is taken: that is how OTHERWISE, and the last WHEN
 *    of an exhaustive CONSIDER, are decided without being asked.
 *  - `"condition"` (IF / BRANCH): the first lane whose condition is TRUE is taken. A lane is
 *    taken when its condition is TRUE and every condition before it is FALSE. ELSE and
 *    OTHERWISE pass a TRUE guard.
 *
 * The value: the result of the taken lane once one is known; before that, TRUE if every lane
 * that could still be taken gives TRUE, FALSE if every one gives FALSE, otherwise unknown.
 */
import type { UBoolValue } from "./types.js";

export type ConsiderKind = "pattern" | "condition";

export interface ConsiderOutcome {
  /** Per lane: is it the lane taken? */
  readonly taken: readonly UBoolValue[];
  /** Per lane: taken AND its result, the value the lane carries out of the switch. */
  readonly lanes: readonly UBoolValue[];
  /** The CONSIDER's value. */
  readonly value: UBoolValue;
}

export const and3 = (a: UBoolValue, b: UBoolValue): UBoolValue =>
  a === "FalseV" || b === "FalseV"
    ? "FalseV"
    : a === "TrueV" && b === "TrueV"
      ? "TrueV"
      : "UnknownV";

export const or3 = (a: UBoolValue, b: UBoolValue): UBoolValue =>
  a === "TrueV" || b === "TrueV"
    ? "TrueV"
    : a === "FalseV" && b === "FalseV"
      ? "FalseV"
      : "UnknownV";

export const not3 = (a: UBoolValue): UBoolValue =>
  a === "TrueV" ? "FalseV" : a === "FalseV" ? "TrueV" : "UnknownV";

/**
 * @param guards per lane, the chip's value (`"pattern"`) or the condition's (`"condition"`).
 * @param results per lane, the value of what the lane gives when taken.
 */
export function considerOutcome(
  kind: ConsiderKind,
  guards: readonly UBoolValue[],
  results: readonly UBoolValue[],
): ConsiderOutcome {
  const taken = kind === "condition" ? firstTrue(guards) : oneOf(guards);
  const lanes = taken.map((t, i) => and3(t, results[i] ?? "UnknownV"));
  const chosen = taken.indexOf("TrueV");
  let value: UBoolValue;
  if (chosen >= 0) value = results[chosen] ?? "UnknownV";
  else {
    const open = results.filter((_, i) => taken[i] !== "FalseV");
    value =
      open.length === 0 || open.every((r) => r === "FalseV")
        ? "FalseV"
        : open.every((r) => r === "TrueV")
          ? "TrueV"
          : "UnknownV";
  }
  return { taken, lanes, value };
}

/** IF / BRANCH: lane i is taken iff its guard holds and no guard before it does. */
function firstTrue(guards: readonly UBoolValue[]): UBoolValue[] {
  let noneBefore: UBoolValue = "TrueV";
  return guards.map((g) => {
    const t = and3(g, noneBefore);
    noneBefore = and3(noneBefore, not3(g));
    return t;
  });
}

/** CONSIDER: exactly one chip holds. */
function oneOf(guards: readonly UBoolValue[]): UBoolValue[] {
  const first = guards.indexOf("TrueV");
  if (first >= 0)
    return guards.map((_, i) => (i === first ? "TrueV" : "FalseV"));
  const open = guards.filter((g) => g !== "FalseV").length;
  return guards.map((g) =>
    g === "FalseV" ? "FalseV" : open === 1 ? "TrueV" : "UnknownV",
  );
}
