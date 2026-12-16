/** The WIRE path for the seam (DESIGN §25a).
 *
 * §25b–d built the seam inside ladder-core, from hand-made nodes. This pins the part
 * that makes it reachable from real L4: an `Implies` arriving over the wire from the
 * Haskell ladder builder must land as a REAL `Implies` in the tree — read as a scope and
 * a requirement — and not as the `NOT scope OR requirement` that every other consumer of
 * the wire IR is entitled to flatten it into.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { expandImplies } from "@repo/viz-expr";
import type {
  FunDecl as VizFunDecl,
  IRExpr as VizIRExpr,
  Implies as VizImplies,
} from "@repo/viz-expr";
import { fromVizFunDecl, verdictFor } from "../src/index.js";
import type { NodeId, UBoolValue } from "../src/index.js";

/* A wire tree shaped like the real thing: `covers IMPLIES requirement-met`. */
const v = (id: number, label: string, value: UBoolValue): VizIRExpr => ({
  $type: "UBoolVar",
  id: { id },
  name: { unique: id, label },
  value,
  canInline: false,
  atomId: `atom-${id}`,
});

const wire = (upper: UBoolValue, glazed: UBoolValue): VizImplies => ({
  $type: "Implies",
  id: { id: 1 },
  scope: v(2, "on an upper floor", upper),
  requirement: v(3, "obscure-glazed", glazed),
  seam: "IMPLIES",
});

const fnOf = (body: VizIRExpr): VizFunDecl => ({
  $type: "FunDecl",
  id: { id: 100 },
  name: { unique: 100, label: "window complies with A.3" },
  params: [],
  body,
});

const verdictOf = (body: VizIRExpr) => {
  const { fn, valuation } = fromVizFunDecl(fnOf(body));
  return verdictFor(fn, valuation);
};

test("an Implies from the wire survives into the tree as a seam", () => {
  const { fn } = fromVizFunDecl(fnOf(wire("TrueV", "TrueV")));
  assert.equal(fn.body.$type, "Implies");
  assert.equal(
    fn.body.$type === "Implies" && fn.body.seam,
    "IMPLIES",
    "the drafter's spelling rides the wire",
  );
  assert.equal(verdictOf(wire("TrueV", "TrueV")), "Complies");
  assert.equal(verdictOf(wire("TrueV", "FalseV")), "InBreach");
});

test("the wire preserves the N/A case the classical expansion destroys", () => {
  // scope FALSE. `NOT P OR Q` is TRUE here — so any consumer that expanded the seam
  // would have to call this "complies". The seam reads it as N/A.
  assert.equal(verdictOf(wire("FalseV", "FalseV")), "NotApplicable");
});

test("valuation is lifted from BOTH sides of the seam", () => {
  // The seam is not a barrier to the side-channels. If `convert` failed to recurse
  // into scope/requirement, the leaves would arrive value-free and the verdicts above
  // would stay undetermined — which is why they are load-bearing here too.
  const { valuation } = fromVizFunDecl(fnOf(wire("TrueV", "FalseV")));
  assert.equal(valuation.get(2 as NodeId), "TrueV");
  assert.equal(valuation.get(3 as NodeId), "FalseV");
});

test("expandImplies is the LOSSY escape hatch, and mints non-colliding ids", () => {
  // For consumers with no seam (the original visualizer's LIR). It must produce
  // `NOT scope OR requirement`, reusing the Implies' id for the Or and minting a
  // fresh id for the Not — ids are POSITIONAL keys, so a collision is a real bug.
  const out = expandImplies(wire("TrueV", "TrueV"));
  assert.equal(out.$type, "Or");
  if (out.$type !== "Or") return;
  assert.equal(out.id.id, 1, "the Or inherits the (now-free) Implies id");
  const [not, req] = out.args;
  assert.equal(not.$type, "Not");
  assert.equal(req.$type, "UBoolVar");

  const ids = new Set<number>();
  const walk = (e: VizIRExpr): void => {
    assert.ok(
      !ids.has(e.id.id),
      `duplicate node id ${e.id.id} after expansion`,
    );
    ids.add(e.id.id);
    if (e.$type === "Not") walk(e.negand);
    else if (e.$type === "Or" || e.$type === "And") e.args.forEach(walk);
  };
  walk(out);

  // …and the loss is exactly the thing §25 exists to prevent: after this rewrite the
  // vacuous case is indistinguishable from compliance. Nothing downstream can recover it.
});
