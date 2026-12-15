/**
 * CONSIDER drawn as a switch: the rule (`considerOutcome`), the wire adapter's lanes, and
 * what the layout makes of them (values, the verdict, current, ruled-out lanes).
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  considerOutcome,
  defaultViewSpec,
  estimateMetrics,
  fromVizFunDecl,
  layout,
  verdictFor,
} from "../src/index.js";
import type { And, NodeId, Or, Scene, UBoolValue } from "../src/index.js";
import type {
  Consider as VizConsider,
  ConsiderArm,
  FunDecl as VizFunDecl,
  IRExpr as VizIRExpr,
} from "@repo/viz-expr";

const T: UBoolValue = "TrueV";
const F: UBoolValue = "FalseV";
const U: UBoolValue = "UnknownV";

/* ------------------------------------------------------------ the rule */

test("pattern: before any case is picked, the switch is TRUE only if every lane is", () => {
  assert.equal(considerOutcome("pattern", [U, U, U], [T, T, T]).value, T);
  assert.equal(considerOutcome("pattern", [U, U, U], [F, F, F]).value, F);
  assert.equal(considerOutcome("pattern", [U, U, U], [T, F, T]).value, U);
  assert.equal(considerOutcome("pattern", [U, U, U], [T, U, T]).value, U);
});

test("pattern: a picked case decides, and rules out every other lane", () => {
  const o = considerOutcome("pattern", [U, T, U], [F, T, F]);
  assert.deepEqual(o.taken, [F, T, F]);
  assert.deepEqual(o.lanes, [F, T, F]);
  assert.equal(o.value, T);
  // its result unknown: the switch is as unknown as the lane
  assert.equal(considerOutcome("pattern", [F, T, F], [T, U, T]).value, U);
});

test("pattern: the one lane left when the others are ruled out is the one taken", () => {
  const o = considerOutcome("pattern", [F, F, U], [T, T, F]);
  assert.deepEqual(o.taken, [F, F, T]);
  assert.equal(o.value, F);
  // ruling some out narrows the lanes that count
  assert.equal(considerOutcome("pattern", [F, U, U], [F, T, T]).value, T);
});

test("condition: the first condition that holds wins, later ones do not count", () => {
  const o = considerOutcome("condition", [T, T, T], [F, T, T]);
  assert.deepEqual(o.taken, [T, F, F]);
  assert.equal(o.value, F);
  // ELSE passes a TRUE guard: taken when every condition before it is FALSE
  assert.deepEqual(considerOutcome("condition", [F, F, T], [T, T, F]).taken, [
    F,
    F,
    T,
  ]);
  // an unknown first condition leaves both lanes open
  const u = considerOutcome("condition", [U, T], [T, F]);
  assert.deepEqual(u.taken, [U, U]);
  assert.equal(u.value, U);
  assert.equal(considerOutcome("condition", [U, T], [T, T]).value, T);
});

/* ------------------------------------------------------------ the wire */

let next = 100;
const id = () => ({ id: next++ });
let uniq = 1000;
const atom = (label: string): VizIRExpr => ({
  $type: "UBoolVar",
  id: id(),
  name: { unique: uniq++, label },
  value: "UnknownV",
  canInline: false,
  atomId: `atom:${label}`,
});
const TRUE: VizIRExpr = {
  $type: "TrueE",
  id: id(),
  name: { unique: 0, label: "TRUE" },
};
const FALSE: VizIRExpr = {
  $type: "FalseE",
  id: id(),
  name: { unique: 0, label: "FALSE" },
};
const when = (pattern: string, body: VizIRExpr): ConsiderArm => ({
  id: id(),
  name: { unique: uniq++, label: `employment type is ${pattern}` },
  atomId: `lane:${pattern}`,
  guard: { $type: "Pattern", pattern },
  binds: [],
  covers: [],
  body,
});

const worksHours = atom("works at least 20 hours");
const isPaid = atom("is paid");
const sw: VizConsider = {
  $type: "Consider",
  id: id(),
  scrutinee: "worker's employment type",
  arms: [
    when("full-time employee", TRUE),
    when("part-time employee", worksHours),
    when("contractor", FALSE),
    {
      id: id(),
      name: { unique: uniq++, label: "employment type is OTHERWISE" },
      atomId: "lane:otherwise",
      guard: { $type: "Otherwise", keyword: "OTHERWISE" },
      binds: [],
      covers: ["intern"],
      body: isPaid,
    },
  ],
  missing: [],
};
const fun: VizFunDecl = {
  $type: "FunDecl",
  id: id(),
  name: { unique: uniq++, label: "is entitled to paid sick leave" },
  params: [],
  body: sw,
};

const decoded = fromVizFunDecl(fun);
const top = decoded.fn.body as Or;
const lanes = top.args.filter((a): a is And => a.$type === "And");
const chipIds = sw.arms.map((a) => a.id.id);

test("adapter: a CONSIDER becomes a switch with a heading and one lane per arm", () => {
  assert.equal(top.$type, "Or");
  assert.deepEqual(top.consider, {
    kind: "pattern",
    scrutinee: "worker's employment type",
  });
  assert.equal(top.id, sw.id.id);
  const heading = top.args[0]!;
  assert.equal(heading.$type, "InertE");
  assert.equal(
    heading.$type === "InertE" && heading.text,
    "depends on worker's employment type",
  );
  assert.equal(lanes.length, 4);
  assert.ok(lanes.every((l) => l.lane === "arm"));
  const chips = lanes.map((l) => l.args[0]!);
  assert.deepEqual(
    chips.map((c) => c.id),
    chipIds,
  );
  assert.deepEqual(
    chips.map((c) => c.$type !== "InertE" && "label" in c && c.label),
    [
      "full-time employee",
      "part-time employee",
      "contractor",
      "OTHERWISE: intern",
    ],
  );
  assert.ok(chips.every((c) => c.$type === "UBoolVar" && c.chip === true));
  // a constant result says what it means for the case
  assert.deepEqual(
    lanes.map((l) => {
      const r = l.args[1]!;
      return r.$type === "TrueE" || r.$type === "FalseE" ? r.label : r.$type;
    }),
    ["always", "UBoolVar", "never", "UBoolVar"],
  );
});

test("adapter: chips are indexed for picking, by unique and atomId; new ids are fresh", () => {
  assert.deepEqual(decoded.chipsByConsider.get(sw.id.id), chipIds);
  for (const c of chipIds)
    assert.equal(decoded.considerOfChip.get(c), sw.id.id);
  sw.arms.forEach((arm) => {
    assert.equal(decoded.uniqueByNode.get(arm.id.id), arm.name!.unique);
    assert.equal(decoded.atomIdByNode.get(arm.id.id), arm.atomId);
  });
  const ids: NodeId[] = [];
  const walk = (e: typeof top | (typeof top.args)[number]): void => {
    ids.push(e.id);
    if (e.$type === "And" || e.$type === "Or") e.args.forEach(walk);
  };
  walk(top);
  assert.equal(new Set(ids).size, ids.length, "no id is used twice");
  const maxWire = next - 1;
  const minted = ids.filter((i) => i > maxWire);
  assert.equal(minted.length, 5, "a heading and four lanes");
});

test("adapter: cases with no branch get a lane each, FALSE and unpickable", () => {
  const partial = fromVizFunDecl({
    ...fun,
    body: {
      ...sw,
      arms: sw.arms.slice(0, 2),
      missing: ["contractor", "intern"],
    },
  });
  const o = partial.fn.body as Or;
  const missing = o.args.filter(
    (a): a is And => a.$type === "And" && a.lane === "missing",
  );
  assert.equal(missing.length, 2);
  for (const l of missing) {
    const chip = l.args[0]!;
    assert.ok(
      chip.$type === "UBoolVar" && chip.chip && chip.unique === undefined,
    );
    assert.equal(l.args[1]!.$type, "FalseE");
  }
  assert.equal(partial.chipsByConsider.get(sw.id.id)!.length, 2);
  // every lane open, a TRUE lane and a FALSE lane: not decided
  assert.equal(verdictFor(partial.fn, new Map()), "Undetermined");
  // picking full-time decides it; ruling out both real cases leaves only missing ones
  assert.equal(verdictFor(partial.fn, new Map([[chipIds[0]!, T]])), "Holds");
  assert.equal(
    verdictFor(
      partial.fn,
      new Map([
        [chipIds[0]!, F],
        [chipIds[1]!, F],
      ]),
    ),
    "Fails",
  );
});

/* ------------------------------------------------------------ the layout */

const sceneOf = (vals: Array<[NodeId, UBoolValue]>): Scene =>
  layout(
    decoded.fn,
    defaultViewSpec({ valuation: new Map(vals), showCurrent: true }),
    estimateMetrics,
  );
const boxIds = (s: Scene) =>
  s.prims.flatMap((p) => (p.kind === "box" ? [p.id] : []));
const pick = (i: number): Array<[NodeId, UBoolValue]> =>
  chipIds.map((c, j) => [c, j === i ? T : F]);

test("layout: chips are drawn as chips, and every lane is open before a case is picked", () => {
  const s = sceneOf([]);
  const chips = s.prims.filter((p) => p.kind === "box" && p.role === "chip");
  assert.equal(chips.length, 4);
  assert.ok(boxIds(s).includes(worksHours.id.id));
  assert.ok(boxIds(s).includes(isPaid.id.id));
  assert.equal(verdictFor(decoded.fn, new Map()), "Undetermined");
});

test("layout: picking a case folds the other lanes to their chips", () => {
  const s = sceneOf(pick(1));
  const ids = boxIds(s);
  assert.ok(ids.includes(worksHours.id.id), "the picked lane is open");
  assert.ok(!ids.includes(isPaid.id.id), "OTHERWISE folds to its chip");
  for (const c of chipIds) assert.ok(ids.includes(c), "every chip stays");
  assert.equal(verdictFor(decoded.fn, new Map(pick(1))), "Undetermined");
  assert.equal(
    verdictFor(decoded.fn, new Map([...pick(1), [worksHours.id.id, T]])),
    "Holds",
  );
  assert.equal(verdictFor(decoded.fn, new Map(pick(2))), "Fails");
  assert.equal(verdictFor(decoded.fn, new Map(pick(0))), "Holds");
});

test("layout: current runs through the picked lane only", () => {
  const s = sceneOf([...pick(0)]);
  assert.equal(s.complete, true);
  const s2 = sceneOf([...pick(1), [worksHours.id.id, F]]);
  assert.equal(s2.complete, false);
});

test("layout: in an IF chain a later TRUE condition does not carry current", () => {
  const c1 = atom("first");
  const c2 = atom("second");
  const r1 = atom("r1");
  const r2 = atom("r2");
  const chain: VizConsider = {
    $type: "Consider",
    id: id(),
    scrutinee: "",
    arms: [
      {
        id: id(),
        name: null,
        atomId: null,
        guard: { $type: "Condition", condition: c1 },
        binds: [],
        covers: [],
        body: r1,
      },
      {
        id: id(),
        name: null,
        atomId: null,
        guard: { $type: "Condition", condition: c2 },
        binds: [],
        covers: [],
        body: r2,
      },
      {
        id: id(),
        name: null,
        atomId: null,
        guard: { $type: "Otherwise", keyword: "ELSE" },
        binds: [],
        covers: [],
        body: FALSE,
      },
    ],
    missing: [],
  };
  const d = fromVizFunDecl({ ...fun, body: chain });
  const o = d.fn.body as Or;
  assert.equal(o.consider?.kind, "condition");
  const elseLane = o.args.filter((a): a is And => a.$type === "And")[2]!;
  assert.equal(elseLane.args[0]!.$type, "InertE");
  const vals = new Map<NodeId, UBoolValue>([
    [c1.id.id, T],
    [r1.id.id, F],
    [c2.id.id, T],
    [r2.id.id, T],
  ]);
  assert.equal(verdictFor(d.fn, vals), "Fails");
  const s = layout(
    d.fn,
    defaultViewSpec({ valuation: vals, showCurrent: true }),
    estimateMetrics,
  );
  assert.equal(s.complete, false);
  // the second lane is ruled out by the first, so it folds to its condition
  assert.ok(!boxIds(s).includes(r2.id.id));
  // with the first condition FALSE the second lane is the one taken
  vals.set(c1.id.id, F);
  assert.equal(verdictFor(d.fn, vals), "Holds");
});
