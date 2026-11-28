/**
 * A NOT drawn IMMEDIATELY round a leaf marks that leaf (`box.negated`), puts the flow of
 * what the NOT passes on (`wire.onward`) on the wire from the leaf to the bubble, and names
 * that leaf on the wire (`wire.leaf`).
 *
 * The three fields are additive and are set on that one case only. What this file defends,
 * in the order it would be dearest to find out later:
 *
 *   1. A scene with no NOT round a leaf is the scene it was: none of the three keys appears
 *      anywhere.
 *   2. "Immediately" is the NOT's own structure, not geometry: a leaf inside a negated
 *      AND / OR, a folded group under a NOT and a NOT over a NOT's negand are not marked,
 *      and the inner NOT of a double negation marks its own leaf.
 *   3. `flow` on the leaf-to-bubble wire is untouched (a false leaf under a NOT still
 *      draws it `open`); `onward` is the flow of the wire past the bubble.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { layout, estimateMetrics, defaultViewSpec } from "../src/index.js";
import type {
  FunDecl,
  IRExpr,
  Scene,
  ScenePrim,
  NodeId,
  UBoolValue,
  ViewSpec,
} from "../src/index.js";

type Box = Extract<ScenePrim, { kind: "box" }>;
type Wire = Extract<ScenePrim, { kind: "wire" }>;

let c = 100;
const nid = () => ++c;
const leaf = (label: string): IRExpr => ({
  $type: "UBoolVar",
  id: nid(),
  label,
  atomId: label,
});
const and = (args: IRExpr[], label?: string): IRExpr => ({
  $type: "And",
  id: nid(),
  args,
  ...(label ? { label } : {}),
});
const or = (args: IRExpr[]): IRExpr => ({ $type: "Or", id: nid(), args });
const not = (negand: IRExpr): IRExpr => ({ $type: "Not", id: nid(), negand });
const fn = (body: IRExpr): FunDecl => ({
  id: nid(),
  name: "f",
  params: [],
  body,
});
const draw = (f: FunDecl, vs: Partial<ViewSpec> = {}): Scene =>
  layout(f, defaultViewSpec({ showCurrent: true, ...vs }), estimateMetrics);
const boxes = (s: Scene) => s.prims.filter((q): q is Box => q.kind === "box");
const wires = (s: Scene) => s.prims.filter((q): q is Wire => q.kind === "wire");
const boxOf = (s: Scene, id: NodeId) => boxes(s).find((b) => b.id === id)!;
/** The wire that leaves a box at its right-edge midline: the leaf's output wire. */
const outWire = (s: Scene, b: Box) =>
  wires(s).find(
    (w) =>
      w.path[0]!.x === b.rect.x + b.rect.w &&
      w.path[0]!.y === b.rect.y + b.rect.h / 2,
  )!;
/** The wire that leaves the bubble: what the NOT passes on. */
const pastBubble = (s: Scene) => {
  const g = s.prims.find(
    (q) => q.kind === "glyph" && q.role === "inverter",
  ) as Extract<ScenePrim, { kind: "glyph" }>;
  return wires(s).find(
    (w) => w.path[0]!.x > g.at.x && w.path[0]!.y === g.at.y,
  )!;
};
const v = (...e: [NodeId, UBoolValue][]) => new Map<NodeId, UBoolValue>(e);

test("a NOT drawn immediately round a leaf marks that leaf, and nothing else", () => {
  const a = leaf("a");
  const b = leaf("b");
  const s = draw(fn(and([not(a), b])), { valuation: v([a.id, "FalseV"]) });
  assert.equal(boxOf(s, a.id).negated, true);
  assert.equal(boxOf(s, b.id).negated, undefined);
  assert.ok(!("negated" in boxOf(s, b.id)), "absent, not false");
  assert.equal(boxes(s).filter((x) => x.negated).length, 1);
});

test("a scene with no NOT round a leaf carries none of the three keys: it is the scene it was", () => {
  const a = leaf("a");
  const b = leaf("b");
  const c2 = leaf("c");
  const plain = and([a, or([b, c2])]);
  for (const showCurrent of [true, false]) {
    const s = draw(fn(plain), {
      showCurrent,
      valuation: v([a.id, "TrueV"], [b.id, "FalseV"]),
    });
    const json = JSON.stringify(s);
    assert.ok(!json.includes("negated"), `showCurrent ${showCurrent}`);
    assert.ok(!json.includes("onward"), `showCurrent ${showCurrent}`);
    // `"leaf":` as a key; `"role":"leaf"` is a value and does not match
    assert.ok(!json.includes('"leaf":'), `showCurrent ${showCurrent}`);
  }
});

test("a leaf inside a negated AND or OR is not 'immediately' wrapped, and neither is the group", () => {
  const a = leaf("a");
  const b = leaf("b");
  const c2 = leaf("c");
  for (const body of [
    not(and([a, b])),
    not(or([a, b])),
    not(not(and([a, c2]))),
  ]) {
    const s = draw(fn(body), { valuation: v([a.id, "FalseV"]) });
    assert.equal(boxes(s).filter((x) => x.negated).length, 0);
    assert.ok(!JSON.stringify(s).includes("onward"));
  }
});

test("a folded group under a NOT is a placeholder, not a leaf: not marked", () => {
  const g = and([leaf("x"), leaf("y")], "a group");
  const s = draw(fn(not(g)), {
    foldSet: new Set([g.id]),
    valuation: v([g.id, "FalseV"]),
  });
  const ph = boxOf(s, g.id);
  assert.equal(ph.role, "placeholder");
  assert.equal(ph.negated, undefined);
  assert.ok(!JSON.stringify(s).includes("onward"));
});

test("in a double negation the INNER NOT marks its own leaf; the outer NOT marks nothing", () => {
  const a = leaf("a");
  const s = draw(fn(not(not(a))), { valuation: v([a.id, "FalseV"]) });
  assert.equal(boxOf(s, a.id).negated, true);
  assert.equal(boxes(s).filter((x) => x.negated).length, 1);
  const withOnward = wires(s).filter((w) => w.onward !== undefined);
  assert.equal(withOnward.length, 1, "only the inner NOT's leaf wire");
  assert.equal(
    withOnward[0]!.path[0]!.x,
    boxOf(s, a.id).rect.x + boxOf(s, a.id).rect.w,
  );
});

test("the leaf-to-bubble wire keeps its own flow; `onward` is the flow past the bubble", () => {
  const a = leaf("a");
  const f = fn(not(a));
  const at = (val?: UBoolValue) => {
    const s = draw(f, { valuation: new Map(val ? [[a.id, val]] : []) });
    const w = outWire(s, boxOf(s, a.id));
    return { s, w, past: pastBubble(s) };
  };
  // FALSE under a NOT: the leaf blocks (its wire is open) but the NOT conducts
  const F = at("FalseV");
  assert.equal(F.w.flow, "open");
  assert.equal(F.w.onward, "closed");
  assert.equal(F.past.flow, "closed", "past the bubble is what `onward` says");
  // TRUE under a NOT: the leaf conducts and arrives at the bubble, which blocks
  const T = at("TrueV");
  assert.equal(T.w.flow, "closed");
  assert.equal(T.w.onward, "open");
  assert.equal(T.past.flow, "open");
  // UNKNOWN: nothing is lit on either side
  const U = at();
  assert.equal(U.w.flow, "open");
  assert.equal(U.w.onward, "open");
  for (const r of [F, T, U])
    assert.equal(r.w.onward, r.past.flow, "onward IS the flow past the bubble");
});

test("with current display off there is no flow, so no `onward`; the leaf is still marked", () => {
  const a = leaf("a");
  const s = draw(fn(not(a)), {
    showCurrent: false,
    valuation: v([a.id, "FalseV"]),
  });
  assert.equal(boxOf(s, a.id).negated, true);
  assert.ok(!JSON.stringify(s).includes("onward"));
  assert.equal(outWire(s, boxOf(s, a.id)).flow, undefined);
});

test("`onward` is the flow the NOT draws past its bubble: a streamer when the leader has not arrived, closed when it has", () => {
  const a = leaf("a");
  const b = leaf("b");
  // a FALSE leaf upstream stops the leader, so the NOT(b) is not reached; it still
  // conducts by its own value, which lights its connectors locally (DESIGN 20: streamer)
  const s = draw(fn(and([a, not(b)])), {
    valuation: v([a.id, "FalseV"], [b.id, "FalseV"]),
  });
  assert.equal(boxOf(s, b.id).negated, true);
  assert.equal(outWire(s, boxOf(s, b.id)).onward, "streamer");
  assert.equal(pastBubble(s).flow, "streamer");
  // and with the upstream leaf TRUE the leader arrives and the same NOT passes it on
  const s2 = draw(fn(and([a, not(b)])), {
    valuation: v([a.id, "TrueV"], [b.id, "FalseV"]),
  });
  assert.equal(outWire(s2, boxOf(s2, b.id)).onward, "closed");
});

test("the ASCII carrier ignores all three fields", async () => {
  const { sceneToAscii, monoMetrics, ASCII_GEOMETRY } = await import(
    "../src/index.js"
  );
  const a = leaf("a");
  const f = fn(not(a));
  const vs = defaultViewSpec({
    showCurrent: true,
    valuation: v([a.id, "FalseV"]),
  });
  const s = layout(f, vs, monoMetrics(), ASCII_GEOMETRY);
  assert.equal(boxOf(s, a.id).negated, true);
  const strip = (x: Scene): Scene =>
    JSON.parse(
      JSON.stringify(x, (k, val) =>
        k === "negated" || k === "onward" || k === "leaf" ? undefined : val,
      ),
    );
  assert.equal(sceneToAscii(s), sceneToAscii(strip(s)));
});

test("`leaf` names the negated leaf on the wire that carries `onward`, and appears nowhere else", () => {
  const a = leaf("a");
  const b = leaf("b");
  const s = draw(fn(and([not(a), not(b), leaf("c")])), {
    valuation: v([a.id, "FalseV"], [b.id, "TrueV"]),
  });
  const carrying = wires(s).filter((w) => w.onward !== undefined);
  assert.equal(carrying.length, 2, "one wire per negated leaf");
  for (const w of carrying) {
    const owner = boxes(s).find((x) => x.negated && outWire(s, x) === w);
    assert.ok(owner, "the wire leaves a negated box");
    assert.equal(w.leaf, owner.id, "and `leaf` is that box's id");
  }
  for (const w of wires(s).filter((x) => x.onward === undefined))
    assert.ok(!("leaf" in w), "no `leaf` without `onward`");
  assert.ok(
    !JSON.stringify(draw(fn(and([leaf("p"), leaf("q")])))).includes('"leaf":'),
  );
});
