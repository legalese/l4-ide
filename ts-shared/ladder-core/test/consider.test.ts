/**
 * CONSIDER drawn as a switch: the rule (`considerOutcome`), the wire adapter's lanes, and
 * what the three-valued reading makes of them (lane values, the verdict).
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  considerOutcome,
  fromVizFunDecl,
  nodeValues,
  stopsFor,
  verdictFor,
} from "../src/index.js";
import type { And, NodeId, Or, UBoolValue } from "../src/index.js";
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

/* ------------------------------------------------------------ where evaluation stops */

// full-time and part-time have a branch; contractor and intern have none
const partialSw: VizConsider = {
  ...sw,
  arms: sw.arms.slice(0, 2),
  missing: ["contractor", "intern"],
};
// ids of its own: the adapter test counts the ids made up here
const hasSigned: VizIRExpr = {
  $type: "UBoolVar",
  id: { id: 9000 },
  name: { unique: 9000, label: "has signed" },
  value: "UnknownV",
  canInline: false,
  atomId: "atom:has signed",
};
const ruleOf = (body: VizIRExpr) => fromVizFunDecl({ ...fun, body }).fn;
const both = (op: "And" | "Or", args: VizIRExpr[]): VizIRExpr =>
  ({ $type: op, id: id(), args }) as VizIRExpr;
const ruledOut: Array<[NodeId, UBoolValue]> = [
  [chipIds[0]!, F],
  [chipIds[1]!, F],
];

test("stops: a CONSIDER with every case it names ruled out stops evaluation", () => {
  const fn = ruleOf(partialSw);
  const open = stopsFor(fn, new Map());
  assert.equal(open.value, U);
  assert.deepEqual(
    open.open.map((c) => c.id),
    [sw.id.id],
  );
  assert.equal(stopsFor(fn, new Map([[chipIds[0]!, T]])).value, F);
  const stop = stopsFor(fn, new Map(ruledOut));
  assert.equal(stop.value, T);
  assert.equal(stop.at?.consider.id, sw.id.id);
  assert.deepEqual(stop.at?.missing, ["contractor", "intern"]);
  // the picture alone counts the lanes with no branch as FALSE
  assert.equal(verdictFor(fn, new Map(ruledOut)), "Fails");
});

test("stops: with one case left out, ruling out the rest is that case", () => {
  const fn = ruleOf({ ...sw, arms: sw.arms.slice(0, 3), missing: ["intern"] });
  const stop = stopsFor(
    fn,
    new Map([...ruledOut, [chipIds[2]!, F]] as Array<[NodeId, UBoolValue]>),
  );
  assert.equal(stop.value, T);
  assert.deepEqual(stop.at?.missing, ["intern"]);
});

test("stops: only when evaluation reaches the CONSIDER, left to right", () => {
  const signedFirst = ruleOf(both("And", [hasSigned, partialSw]));
  const signed = (v: UBoolValue): Array<[NodeId, UBoolValue]> => [
    [hasSigned.id.id, v],
  ];
  // not signed: the AND is FALSE before the CONSIDER is reached
  assert.equal(
    stopsFor(signedFirst, new Map([...signed(F), ...ruledOut])).value,
    F,
  );
  assert.equal(
    stopsFor(signedFirst, new Map([...signed(U), ...ruledOut])).value,
    U,
  );
  assert.equal(
    stopsFor(signedFirst, new Map([...signed(T), ...ruledOut])).value,
    T,
  );
  // the CONSIDER first: it is reached whatever the signing, so FALSE there settles nothing
  const considerFirst = ruleOf(both("And", [partialSw, hasSigned]));
  assert.equal(verdictFor(considerFirst, new Map(signed(F))), "Fails");
  assert.equal(stopsFor(considerFirst, new Map(signed(F))).value, U);
  assert.equal(
    stopsFor(considerFirst, new Map([...signed(F), ...ruledOut])).value,
    T,
  );
  // an OR is left at its first TRUE part
  const orSigned = ruleOf(both("Or", [hasSigned, partialSw]));
  assert.equal(
    stopsFor(orSigned, new Map([...signed(T), ...ruledOut])).value,
    F,
  );
  assert.equal(
    stopsFor(orSigned, new Map([...signed(F), ...ruledOut])).value,
    T,
  );
});

test("stops: a call answered as one box is not looked into", () => {
  const fn = ruleOf(partialSw);
  assert.equal(stopsFor(fn, new Map(ruledOut), new Set([fn.body.id])).value, F);
});

/* ------------------------------------------------------------ the values */

const pick = (i: number): Array<[NodeId, UBoolValue]> =>
  chipIds.map((c, j) => [c, j === i ? T : F]);

test("values: before a case is picked a lane is open unless its result is FALSE, and nothing is decided", () => {
  const v = nodeValues(decoded.fn.body, new Map());
  assert.deepEqual(
    lanes.map((l) => v.get(l.id)),
    [U, U, F, U],
  );
  assert.equal(verdictFor(decoded.fn, new Map()), "Undetermined");
});

test("values: picking a case rules out the other lanes, and its lane decides", () => {
  const v = nodeValues(decoded.fn.body, new Map(pick(1)));
  assert.deepEqual(
    lanes.map((l) => v.get(l.id)),
    [F, U, F, F],
  );
  assert.equal(verdictFor(decoded.fn, new Map(pick(1))), "Undetermined");
  assert.equal(
    verdictFor(decoded.fn, new Map([...pick(1), [worksHours.id.id, T]])),
    "Holds",
  );
  assert.equal(verdictFor(decoded.fn, new Map(pick(2))), "Fails");
  assert.equal(verdictFor(decoded.fn, new Map(pick(0))), "Holds");
});

test("values: in an IF chain a later TRUE condition does not count", () => {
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
  // the second lane is ruled out by the first, though its condition and result hold
  const chainLanes = o.args.filter((a): a is And => a.$type === "And");
  assert.equal(nodeValues(d.fn.body, vals).get(chainLanes[1]!.id), F);
  // with the first condition FALSE the second lane is the one taken
  vals.set(c1.id.id, F);
  assert.equal(verdictFor(d.fn, vals), "Holds");
});
