/**
 * What the picture says is what L4 says (legalese/l4-ide#1641, #1640).
 *
 * `fixtures/ladder-truth.jsonl` is written and checked by `jl4-service/test/LadderTruthSpec.hs`:
 * one random rule a line, with the ladder the service draws for it and, for every set of
 * answers to its inputs, what each leaf of the ladder is worth and what the evaluator said.
 * Here the same answers are put to the picture: to `verdictFor` and `stopsFor`, to the Scene
 * that `layout` draws, and to what is clickable in it.
 *
 * Set `LADDER_TRUTH_FILE` to read another file, such as a longer one the Haskell test wrote.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import type { FunDecl as VizFunDecl } from "@repo/viz-expr";
import {
  defaultViewSpec,
  estimateMetrics,
  fromVizFunDecl,
  layout,
  stopsFor,
  takesValue,
  verdictFor,
} from "../src/index.js";
import type {
  DecodedViz,
  IRExpr,
  NodeId,
  Scene,
  UBoolValue,
  Verdict,
} from "../src/index.js";

interface Line {
  readonly rule: string;
  readonly atoms: readonly string[];
  /** The answers, one letter an input; the leaves' values, one letter an atom (`-`: none);
   *  and what L4 says: `T`, `F`, or the reason it refuses with. */
  readonly cases: readonly (readonly [string, string, string])[];
  readonly ladder: VizFunDecl;
}

const file =
  process.env.LADDER_TRUTH_FILE ??
  new URL("./fixtures/ladder-truth.jsonl", import.meta.url);
const lines: Line[] = readFileSync(file, "utf8")
  .split("\n")
  .filter((l) => l !== "")
  .map((l) => JSON.parse(l) as Line);

const valueOf = (c: string | undefined): UBoolValue =>
  c === "T" ? "TrueV" : c === "F" ? "FalseV" : "UnknownV";

/** Every node of a tree. */
function nodesOf(e: IRExpr): IRExpr[] {
  const inside =
    e.$type === "And" || e.$type === "Or"
      ? e.args
      : e.$type === "Not"
        ? [e.negand]
        : e.$type === "Implies"
          ? [e.scope, e.requirement]
          : [];
  return [e, ...inside.flatMap(nodesOf)];
}

/** A valuation from one letter an atom, each put on every box of that atom. */
function valuationOf(
  line: Line,
  d: DecodedViz,
  letters: string,
): Map<NodeId, UBoolValue> {
  const out = new Map<NodeId, UBoolValue>();
  line.atoms.forEach((atom, i) => {
    const v = valueOf(letters[i]);
    if (v === "UnknownV") return;
    for (const node of d.nodesByAtomId.get(atom) ?? []) out.set(node, v);
  });
  return out;
}

/** The letters that several cases agree on, atom by atom; the rest are unknown. */
const agreed = (cases: Line["cases"]): string =>
  [...cases[0]![1]]
    .map((c, i) => (cases.every((k) => k[1][i] === c) ? c : "?"))
    .join("");

/** The cases, grouped by what is still known when the inputs in `hidden` are not given. */
function groups(line: Line, hidden: (i: number) => boolean): Line["cases"][] {
  const by = new Map<string, [string, string, string][]>();
  for (const c of line.cases) {
    const key = [...c[0]].map((x, i) => (hidden(i) ? "?" : x)).join("");
    const g = by.get(key) ?? [];
    g.push([...c]);
    by.set(key, g);
  }
  return [...by.values()];
}

/** The value a verdict stands for, or undefined for `Undetermined`. */
const truth: Record<Verdict, "T" | "F" | undefined> = {
  Holds: "T",
  Complies: "T",
  NotApplicable: "T",
  Fails: "F",
  InBreach: "F",
  Undetermined: undefined,
} as Record<Verdict, "T" | "F" | undefined>;

const draw = (d: DecodedViz, valuation: Map<NodeId, UBoolValue>): Scene =>
  layout(
    d.fn,
    defaultViewSpec({ valuation, showCurrent: true }),
    estimateMetrics,
  );

const lit = (s: Scene, role: "green" | "red") =>
  s.prims.some((p) => p.kind === "coil" && p.role === role && p.lit);

/** What is wrong with the picture under these answers, when L4 says `said` for each way of
 *  giving the rest. */
function faultOf(
  d: DecodedViz,
  valuation: Map<NodeId, UBoolValue>,
  said: readonly string[],
): string | undefined {
  const verdict = verdictFor(d.fn, valuation);
  const stop = stopsFor(d.fn, valuation);
  const refuses = said.map((s) => s !== "T" && s !== "F");
  const v = truth[verdict];
  if (v !== undefined && said.some((s) => s !== v))
    return `the verdict is ${verdict}`;
  if (stop.value === "TrueV" && !refuses.every(Boolean))
    return "stopsFor says it refuses";
  if (stop.value === "FalseV" && refuses.some(Boolean))
    return "stopsFor says it does not refuse";
  if (stop.value === "TrueV" && said.some((s) => s !== stop.refusal?.reason))
    return `stopsFor gives the reason ${stop.refusal?.reason}`;
  if (said.length === 1 && v === undefined && stop.value !== "TrueV")
    return `every answer is given and the verdict is ${verdict}`;
  const scene = draw(d, valuation);
  if (d.fn.body.$type === "Implies") {
    if (lit(scene, "green") !== (verdict === "Complies"))
      return `the green lamp disagrees with ${verdict}`;
    if (lit(scene, "red") !== (verdict === "InBreach"))
      return `the red lamp disagrees with ${verdict}`;
  } else if (scene.complete !== (verdict === "Holds"))
    return `the wire is ${scene.complete ? "closed" : "open"} and the verdict is ${verdict}`;
  return undefined;
}

/** The first fault of each rule, and a count: a failure shows a few whole ones. */
function report(faults: string[], rules: number): void {
  assert.equal(
    faults.length,
    0,
    `${faults.length} of ${rules} rules:\n${faults.slice(0, 3).join("\n")}`,
  );
}

test("on every full set of answers the picture says what L4 says", () => {
  const faults: string[] = [];
  for (const line of lines) {
    const d = fromVizFunDecl(line.ladder);
    for (const [given, leaves, said] of line.cases) {
      const fault = faultOf(d, valuationOf(line, d, leaves), [said]);
      if (fault) {
        faults.push(`${line.rule}  on ${given} L4 says ${said}; ${fault}`);
        break;
      }
    }
  }
  report(faults, lines.length);
});

test("on some of the answers the picture says only what L4 says whatever the rest are", () => {
  const faults: string[] = [];
  rules: for (const line of lines) {
    const d = fromVizFunDecl(line.ladder);
    const n = line.cases[0]![0].length;
    const masks = [() => true];
    for (let k = 0; k < n; k++)
      masks.push(
        (i?: number) => i === k,
        (i?: number) => i !== k,
      );
    for (const hidden of masks as ((i: number) => boolean)[])
      for (const g of groups(line, hidden)) {
        const known = agreed(g);
        const said = [...new Set(g.map((c) => c[2]))];
        const many =
          said.length === 1 && g.length > 1 ? [said[0]!, said[0]!] : said;
        const fault = faultOf(d, valuationOf(line, d, known), many);
        if (fault) {
          faults.push(
            `${line.rule}  with ${g[0]![0]} and the like L4 says ${said.join(" or ")}; ${fault}`,
          );
          continue rules;
        }
      }
  }
  report(faults, lines.length);
});

test("a constant and a refusal take no answer, and nothing offers to give one", () => {
  let constants = 0;
  let refusals = 0;
  for (const line of lines) {
    const d = fromVizFunDecl(line.ladder);
    const fixed = nodesOf(d.fn.body).filter(
      (e) =>
        e.$type === "TrueE" ||
        e.$type === "FalseE" ||
        ("refuses" in e && e.refuses !== undefined),
    );
    for (const e of fixed) {
      if ("refuses" in e && e.refuses !== undefined) refusals++;
      else constants++;
      assert.equal(takesValue(e), false);
    }
    const ids = new Set(fixed.map((e) => e.id));
    const plain = valuationOf(line, d, line.cases[0]![1]);
    for (const v of ["TrueV", "FalseV"] as const) {
      const forced = new Map(plain);
      ids.forEach((id) => forced.set(id, v));
      assert.equal(
        verdictFor(d.fn, forced),
        verdictFor(d.fn, plain),
        line.rule,
      );
      assert.deepEqual(draw(d, forced), draw(d, plain), line.rule);
    }
    for (const p of draw(d, plain).prims)
      if ("id" in p && p.id !== undefined && ids.has(p.id))
        assert.equal("act" in p ? p.act : undefined, undefined, line.rule);
  }
  assert.ok(constants > 0 && refusals > 0, "the fixture has both");
});
