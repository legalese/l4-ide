/**
 * `unfed`: a series connector that is a streamer for one reason alone, the box it runs into
 * conducts on its own, while it comes out of a box or a NOT that passes nothing (DESIGN §20,
 * "the open connector"). Meng, 2026-11-30, on the wire out of a NOT(TRUE) circle into a TRUE
 * box: "it might be safe to make that segment just thin all the way through so it doesn't look
 * like current is flowing out of the NOT circle"; then, on the same rule for a FALSE box before
 * a TRUE one: "i take your recommendation".
 *
 * The tag is additive: `flow` on that wire is still `streamer`, so a carrier that does not read
 * it draws what it always drew, and a scene with no such wire is exactly what it was. What this
 * file defends:
 *
 *   1. the wire after a NOT that stops the current, or a FALSE or unanswered leaf, into a TRUE
 *      leaf box, carries the tag, and its `flow` is untouched; so does the wire under inert text
 *      between the two;
 *   2. nothing else does: a lit NOT, a NOT that conducts on its own, an unreached TRUE box,
 *      a wire out of a group or a fold, a box that is not a plain TRUE leaf (a NOT, a group, a
 *      fold, an unanswered box, one TRUE only by assumption), a presumed circuit with live
 *      current, and a scene drawn with current display off.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { layout, estimateMetrics, defaultViewSpec } from "../src/index.js";
import type {
  IRExpr,
  Scene,
  ScenePrim,
  NodeId,
  UBoolValue,
  ViewSpec,
} from "../src/index.js";

type Wire = Extract<ScenePrim, { kind: "wire" }>;
const leaf = (id: number): IRExpr => ({
  $type: "UBoolVar",
  id,
  label: `l${id}`,
  atomId: `l${id}`,
});
const and = (id: number, args: IRExpr[]): IRExpr => ({
  $type: "And",
  id,
  args,
});
const or = (id: number, args: IRExpr[]): IRExpr => ({ $type: "Or", id, args });
const not = (id: number, negand: IRExpr): IRExpr => ({
  $type: "Not",
  id,
  negand,
});
const inert = (id: number, text: string): IRExpr => ({
  $type: "InertE",
  context: "InertAnd",
  id,
  text,
});
const T = "TrueV" as UBoolValue;
const F = "FalseV" as UBoolValue;
const val = (...e: [NodeId, UBoolValue][]) => new Map<NodeId, UBoolValue>(e);
const draw = (body: IRExpr, vs: Partial<ViewSpec>): Scene =>
  layout(
    { id: 0, name: "f", params: [], body },
    defaultViewSpec({ showCurrent: true, ...vs }),
    estimateMetrics,
  );
const wires = (s: Scene) => s.prims.filter((q): q is Wire => q.kind === "wire");
const tagged = (s: Scene) => wires(s).filter((w) => w.unfed);

test("TRUE, NOT(TRUE), TRUE: the connector into the last box is tagged, and its flow is still a streamer", () => {
  const sc = draw(and(1, [leaf(2), not(3, leaf(4)), leaf(5)]), {
    valuation: val([2, T], [4, T], [5, T]),
  });
  const u = tagged(sc);
  assert.equal(u.length, 1, "exactly one wire is tagged");
  assert.equal(u[0]!.flow, "streamer", "flow is untouched");
  assert.equal(u[0]!.unfed, true);
  // it continues the NOT's own stub, which is open
  const stub = wires(sc).find(
    (w) =>
      Math.abs(w.path.at(-1)!.x - u[0]!.path[0]!.x) < 0.01 &&
      Math.abs(w.path.at(-1)!.y - u[0]!.path[0]!.y) < 0.01,
  )!;
  assert.equal(stub.flow, "open");
  assert.equal(
    stub.unfed,
    undefined,
    "the stub is not tagged: it is already open",
  );
});

test("inert text between the stopped NOT and the TRUE box: the wire under the text and the connector into the box are both tagged", () => {
  const sc = draw(
    and(1, [leaf(2), not(3, leaf(4)), inert(6, "and"), leaf(5)]),
    {
      valuation: val([2, T], [4, T], [5, T]),
    },
  );
  const u = tagged(sc);
  assert.equal(u.length, 2, "the spine under the text and the connector");
  assert.ok(u.every((w) => w.flow === "streamer"));
});

test("a NOT that passes the current, or conducts on its own, tags nothing", () => {
  // lit: TRUE, NOT(FALSE), TRUE: the leader runs through
  const lit = draw(and(1, [leaf(2), not(3, leaf(4)), leaf(5)]), {
    valuation: val([2, T], [4, F], [5, T]),
  });
  assert.equal(tagged(lit).length, 0);
  // upstream blocked, but the NOT is TRUE on its own: its connector is a streamer for that reason too
  const own = draw(and(1, [leaf(2), not(3, leaf(4)), leaf(5)]), {
    valuation: val([2, F], [4, F], [5, T]),
  });
  assert.equal(tagged(own).length, 0);
  assert.ok(wires(own).some((w) => w.flow === "streamer"));
});

test("a box that is not a plain TRUE leaf is left as it was: unknown, FALSE, a NOT, a group, a fold", () => {
  const vals = (...e: [NodeId, UBoolValue][]) => ({ valuation: val(...e) });
  const after = (next: IRExpr, vs: Partial<ViewSpec>) =>
    tagged(draw(and(1, [leaf(2), not(3, leaf(4)), next]), vs)).length;
  assert.equal(
    after(leaf(5), vals([2, T], [4, T])),
    0,
    "unknown: the wire is open already",
  );
  assert.equal(
    after(leaf(5), vals([2, T], [4, T], [5, F])),
    0,
    "FALSE: open already",
  );
  assert.equal(
    after(not(5, leaf(6)), vals([2, T], [4, T], [6, F])),
    0,
    "a NOT(FALSE) that conducts on its own",
  );
  assert.equal(
    after(and(5, [leaf(6), leaf(7)]), vals([2, T], [4, T], [6, T], [7, T])),
    0,
    "a TRUE group",
  );
  assert.equal(
    after(or(5, [leaf(6), leaf(7)]), vals([2, T], [4, T], [6, T], [7, F])),
    0,
    "a TRUE OR group",
  );
  assert.equal(
    after(and(5, [leaf(6), leaf(7)]), {
      ...vals([2, T], [4, T], [6, T], [7, T]),
      foldSet: new Set([5]),
    }),
    0,
    "a folded TRUE group",
  );
});

test("live current into a presumed box is not tagged", () => {
  const presumed = draw(and(1, [leaf(2), leaf(3)]), {
    valuation: val([2, T]),
    defaults: val([3, T]),
    provenance: new Map([[3, "default" as const]]),
  });
  assert.equal(tagged(presumed).length, 0);
});

test("a box that passes nothing before a TRUE leaf box: FALSE and UNKNOWN leaves are sources, and so is a presumed FALSE one", () => {
  const rung = (vs: Partial<ViewSpec>) =>
    tagged(draw(and(1, [leaf(2), leaf(3), leaf(4)]), vs));
  const falseThen = rung({ valuation: val([2, T], [3, F], [4, T]) });
  assert.equal(falseThen.length, 1);
  assert.equal(falseThen[0]!.flow, "streamer", "flow is untouched");
  assert.equal(rung({ valuation: val([2, T], [4, T]) }).length, 1, "UNKNOWN");
  assert.equal(
    rung({
      valuation: val([2, T], [4, T]),
      defaults: val([3, F]),
      provenance: new Map([[3, "default" as const]]),
    }).length,
    1,
    "a presumed FALSE leaf",
  );
});

test("an unreached TRUE box still lights its own wires: the streamers between two TRUE boxes are not tagged", () => {
  const sc = draw(and(1, [leaf(2), leaf(3), leaf(4)]), {
    valuation: val([2, F], [3, T], [4, T]),
  });
  const u = tagged(sc);
  assert.equal(
    u.length,
    1,
    "only the wire from the FALSE box into the first TRUE box",
  );
  const inert3 = draw(and(1, [leaf(2), leaf(3), inert(9, "and"), leaf(4)]), {
    valuation: val([2, F], [3, T], [4, T]),
  });
  assert.equal(
    tagged(inert3).length,
    1,
    "and not the ones across inert text after a TRUE box",
  );
});

test("not decided, so not tagged: a wire out of a group, a fold or an implication; into a group, a fold, a NOT or an assumed box", () => {
  const g = (id: number) => and(id, [leaf(id + 1), leaf(id + 2)]);
  const count = (body: IRExpr, vs: Partial<ViewSpec>) =>
    tagged(draw(body, vs)).length;
  assert.equal(
    count(and(1, [leaf(2), g(5), leaf(4)]), {
      valuation: val([2, T], [6, F], [7, F], [4, T]),
    }),
    0,
    "a FALSE group as the source",
  );
  assert.equal(
    count(and(1, [leaf(2), g(5), leaf(4)]), {
      valuation: val([2, T], [6, F], [7, F], [4, T]),
      foldSet: new Set([5]),
    }),
    0,
    "a folded group as the source",
  );
  assert.equal(
    count(and(1, [leaf(2), leaf(3), g(5)]), {
      valuation: val([2, T], [3, F], [6, T], [7, T]),
    }),
    0,
    "a TRUE group as the box",
  );
  assert.equal(
    count(and(1, [leaf(2), leaf(3), leaf(4)]), {
      valuation: val([2, T], [3, F]),
      grounding: "open",
    }),
    0,
    "a leaf that is TRUE only by the reader's assumption",
  );
});

test("current display off: no wire has a flow and none is tagged", () => {
  const sc = draw(and(1, [leaf(2), not(3, leaf(4)), leaf(5)]), {
    valuation: val([2, T], [4, T], [5, T]),
    showCurrent: false,
  });
  assert.equal(tagged(sc).length, 0);
  assert.ok(!JSON.stringify(sc).includes("unfed"));
});
