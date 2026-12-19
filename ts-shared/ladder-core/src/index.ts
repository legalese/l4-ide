/** @repo/ladder-core — the ladder tree the editor draws (`types.ts`), built from the wire
 *  IR (`viz-adapter.ts`), and its three-valued reading (`values.ts`, `consider.ts`). No DOM:
 *  the drawing itself is the visualizer's. */
export * from "./types.js";
export {
  nodeValues,
  lanesOf,
  considerOf,
  verdictFor,
  stopsFor,
} from "./values.js";
export type { Stop } from "./values.js";
export { considerOutcome, and3, not3 } from "./consider.js";
export type { ConsiderKind, ConsiderOutcome } from "./consider.js";
/** The verdict vocabulary is defined once, in `@repo/boolean-analysis`, and re-exported here
 *  so `verdictFor` and the wizard's `queryDecision` name the same values. */
export type { Verdict } from "@repo/boolean-analysis";
export {
  fromVizFunDecl,
  fromVizExpr,
  callLabel,
  spreadValue,
} from "./viz-adapter.js";
export type {
  DecodedViz,
  DecodedIdentity,
  CallMode,
  FromVizOpts,
} from "./viz-adapter.js";
