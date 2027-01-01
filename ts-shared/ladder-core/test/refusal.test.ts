/**
 * The leaves that are not questions: a refusal, a constant, and plain words of the text
 * (legalese/l4-ide#1640, #1641). The rules here are small ones, written out by hand;
 * `ladder-truth.test.ts` holds the same picture to the evaluator on random ones.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import type {
  FunDecl as VizFunDecl,
  IRExpr as VizIRExpr,
} from "@repo/viz-expr";
import {
  defaultViewSpec,
  estimateMetrics,
  expandSentences,
  fromVizFunDecl,
  layout,
  nodeValues,
  stopsFor,
  takesValue,
  toMermaidRailroad,
  verdictFor,
} from "../src/index.js";
import type {
  And,
  FunDecl,
  IRExpr,
  Leaf,
  NodeId,
  Or,
  ScenePrim,
  UBoolValue,
  ViewSpec,
} from "../src/index.js";

const T = "TrueV" as const;
const F = "FalseV" as const;
const U = "UnknownV" as const;

let next = 1;
const leaf = (label: string): Leaf => ({
  $type: "UBoolVar",
  id: next++,
  label,
});
const refuse = (reason: string): Leaf => ({
  ...leaf(`REFUSE "${reason}"`),
  refuses: reason,
});
const words = (text: string, context: "InertAnd" | "InertOr"): IRExpr => ({
  $type: "InertE",
  id: next++,
  text,
  context,
});
const all = (...args: IRExpr[]): And => ({ $type: "And", id: next++, args });
const any = (...args: IRExpr[]): Or => ({ $type: "Or", id: next++, args });
const not = (negand: IRExpr): IRExpr => ({ $type: "Not", id: next++, negand });
const rule = (body: IRExpr): FunDecl => ({
  id: 0,
  name: "f",
  params: [],
  body,
});
const given = (...xs: [IRExpr, UBoolValue][]): Map<NodeId, UBoolValue> =>
  new Map(xs.map(([e, v]) => [e.id, v]));
const draw = (fn: FunDecl, view: Partial<ViewSpec> = {}) =>
  layout(fn, defaultViewSpec({ showCurrent: true, ...view }), estimateMetrics);
const boxOf = (prims: readonly ScenePrim[], e: IRExpr) =>
  prims.find((p) => p.kind === "box" && p.id === e.id) as
    | Extract<ScenePrim, { kind: "box" }>
    | undefined;
/** The flow of the curve that leaves the box at its right edge. */
const flowOutOf = (prims: readonly ScenePrim[], e: IRExpr) => {
  const r = boxOf(prims, e)!.rect;
  const c = prims.find(
    (p) =>
      p.kind === "curve" &&
      p.from.x === r.x + r.w &&
      p.from.y === r.y + r.h / 2,
  );
  return c?.kind === "curve" ? c.flow : undefined;
};

test("a refusal before an alternative stops the rule; after one that holds it is not reached", () => {
  const a = leaf("a");
  const no = refuse("not modelled");
  const before = rule(any(no, a));
  assert.equal(verdictFor(before, given([a, T])), "Undetermined");
  assert.deepEqual(stopsFor(before, given([a, T])), {
    value: T,
    refusal: { leaf: no.id, reason: "not modelled" },
    open: [],
  });
  const after = rule(any(a, no));
  assert.equal(verdictFor(after, given([a, T])), "Holds");
  assert.equal(stopsFor(after, given([a, T])).value, F);
  assert.equal(stopsFor(after, given([a, F])).refusal?.reason, "not modelled");
});

test("a refusal that may be reached leaves the verdict open, whatever settles the rest", () => {
  const a = leaf("a");
  const b = leaf("b");
  const fn = rule(any(all(b, refuse("not modelled")), a));
  assert.equal(verdictFor(fn, given([a, T])), "Undetermined");
  assert.equal(stopsFor(fn, given([a, T])).value, U);
  assert.equal(stopsFor(fn, given([a, T])).refusal, undefined);
  assert.equal(verdictFor(fn, given([a, T], [b, F])), "Holds");
});

test("what is required is reached only where the rule applies", () => {
  const a = leaf("a");
  const fn = rule({
    $type: "Implies",
    id: next++,
    scope: a,
    requirement: refuse("not modelled"),
  });
  assert.equal(verdictFor(fn, given([a, F])), "NotApplicable");
  assert.equal(nodeValues(fn.body, given([a, F])).get(fn.body.id), T);
  assert.equal(stopsFor(fn, given([a, F])).value, F);
  assert.equal(verdictFor(fn, given([a, T])), "Undetermined");
  assert.equal(stopsFor(fn, given([a, T])).refusal?.reason, "not modelled");
  assert.equal(stopsFor(fn, given()).value, U);
});

test("the first refusal reached is the one that is named", () => {
  const a = leaf("a");
  const fn = rule(all(any(a, refuse("first")), refuse("second")));
  assert.equal(stopsFor(fn, given([a, F])).refusal?.reason, "first");
  assert.equal(stopsFor(fn, given([a, T])).refusal?.reason, "second");
});

test("an answer given for a refusal counts for nothing, and its box offers none", () => {
  const a = leaf("a");
  const no = refuse("not modelled");
  const fn = rule(all(a, no));
  for (const v of [T, F]) {
    assert.equal(verdictFor(fn, given([a, T], [no, v])), "Undetermined");
    assert.equal(
      draw(fn, { valuation: given([a, T], [no, v]) }).complete,
      false,
    );
  }
  const { prims } = draw(fn);
  assert.deepEqual(boxOf(prims, a)?.act, { t: "value", id: a.id });
  assert.equal(boxOf(prims, no)?.act, undefined);
  assert.ok(
    prims.every(
      (p) => p.kind !== "text" || p.id !== no.id || p.act === undefined,
    ),
  );
});

test("no current is drawn past a refusal, nor into the branches after it", () => {
  const a = leaf("a");
  const fn = rule(any(refuse("not modelled"), a));
  const scene = draw(fn, { valuation: given([a, T]) });
  assert.equal(scene.complete, false);
  assert.notEqual(flowOutOf(scene.prims, a), "closed");
  const after = rule(any(a, refuse("not modelled")));
  const made = draw(after, { valuation: given([a, T]) });
  assert.equal(made.complete, true);
  assert.equal(flowOutOf(made.prims, a), "closed");
});

test("an assumption about what is not answered reaches no refusal", () => {
  const no = refuse("not modelled");
  for (const grounding of ["open", "closed"] as const) {
    const scene = draw(rule(any(no)), { grounding });
    assert.equal(scene.complete, false);
    assert.ok(
      !scene.prims.some((p) => p.kind === "text" && p.tag === "assumed"),
    );
  }
});

test("a folded group with a refusal inside opens when clicked, and takes no value", () => {
  const a = leaf("a");
  const g = all(a, refuse("not modelled"));
  const plain = all(leaf("b"), leaf("c"));
  const fn = rule(any(g, plain));
  assert.equal(takesValue(g), false);
  assert.equal(takesValue(plain), true);
  const { prims } = draw(fn, { foldSet: new Set([g.id, plain.id]) });
  assert.deepEqual(boxOf(prims, g)?.act, { t: "fold", id: g.id });
  assert.deepEqual(boxOf(prims, plain)?.act, { t: "value", id: plain.id });
  assert.equal(verdictFor(fn, given([g, T])), "Undetermined");
});

test("a call drawn open is asked as one box unless evaluating it can only refuse", () => {
  const call = (body: IRExpr): And => ({ ...all(body), call: true });
  const sometimes = call(all(leaf("a"), refuse("not modelled")));
  const surely = call(refuse("not modelled"));
  assert.equal(takesValue(sometimes), true);
  assert.equal(takesValue(surely), false);
  assert.equal(verdictFor(rule(sometimes), given([sometimes, T])), "Holds");
  assert.equal(stopsFor(rule(sometimes), given([sometimes, T])).value, F);
  assert.equal(verdictFor(rule(surely), given([surely, T])), "Undetermined");
});

test("a constant is not clickable and a valuation does not change it", () => {
  const yes: Leaf = { $type: "TrueE", id: next++, label: "TRUE" };
  const fn = rule(yes);
  assert.equal(verdictFor(fn, given([yes, F])), "Holds");
  const scene = draw(fn, { valuation: given([yes, F]) });
  assert.equal(scene.complete, true);
  assert.equal(boxOf(scene.prims, yes)?.state, "live");
  assert.equal(boxOf(scene.prims, yes)?.act, undefined);
});

test("words of the text count as they do where they were written", () => {
  const a = leaf("a");
  // `("the tenant" AND a) OR …` multiplied out: the words are worth TRUE among alternatives
  const moved = any(words("the tenant", "InertAnd"), a);
  assert.equal(verdictFor(rule(moved), given([a, F])), "Holds");
  // … and a heading or an "or" between alternatives is worth FALSE
  const heading = any(words("any of", "InertOr"), a, words("or", "InertOr"));
  assert.equal(verdictFor(rule(heading), given([a, F])), "Fails");
  assert.equal(nodeValues(any(words("or", "InertOr")), new Map()).size, 2);
  assert.equal(
    verdictFor(rule(any(words("or", "InertOr"))), new Map()),
    "Fails",
  );
  assert.equal(
    verdictFor(rule(not(all(words("the tenant", "InertAnd")))), new Map()),
    "Fails",
  );
  // words that hold are reached before a refusal written after them
  const then = rule(
    any(words("the tenant", "InertAnd"), refuse("not modelled")),
  );
  assert.equal(verdictFor(then, new Map()), "Holds");
});

test("an OR that holds by its words is drawn with them on a wire that conducts", () => {
  const a = leaf("a");
  const fn = rule(any(words("the tenant", "InertAnd"), a));
  const scene = draw(fn, { valuation: given([a, F]) });
  assert.equal(scene.complete, true);
  const text = scene.prims.find(
    (p) => p.kind === "text" && p.text === "the tenant",
  );
  assert.ok(text?.kind === "text" && text.tag !== "heading");
  const closed = scene.prims.filter(
    (p) => p.kind === "curve" && p.flow === "closed",
  );
  // into both branches, and out of the words alone
  assert.equal(closed.length, 3);
  assert.match(toMermaidRailroad(fn).toString(), /choice\(/);
  assert.equal(expandSentences(fn).length, 2);
});

const wire = (
  body: VizIRExpr,
  refusals?: VizFunDecl["refusals"],
): VizFunDecl => ({
  $type: "FunDecl",
  id: { id: 1 },
  name: { unique: 1, label: "f" },
  params: [],
  body,
  ...(refusals ? { refusals } : {}),
});

test("the wire names the leaves that refuse, and an older wire names none", () => {
  const box: VizIRExpr = {
    $type: "UBoolVar",
    id: { id: 2 },
    name: { unique: 20, label: 'REFUSE "not modelled"' },
    value: "UnknownV",
    canInline: false,
    atomId: "x",
  };
  const told = fromVizFunDecl(
    wire(box, [{ unique: 20, reason: "not modelled" }]),
  );
  assert.equal((told.fn.body as Leaf).refuses, "not modelled");
  const older = fromVizFunDecl(wire(box));
  assert.ok(!("refuses" in older.fn.body));
});
