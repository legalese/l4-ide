import type { App, Consider, IRId } from '@repo/viz-expr'
import { considerOutcome } from '@repo/ladder-core'
import type { UBoolVal, Expr, EvUBoolVar, Not, Or, And } from './type.js'
import {
  TrueVal,
  FalseVal,
  UnknownVal,
  isTrueVal,
  isFalseVal,
  isUnknownVal,
  toVEBoolValue,
  toUBoolVal,
} from './type.js'
import { Assignment } from './assignment.js'
import type { L4Connection } from '$lib/l4-connection.js'
import type { VersionedDocId } from '@repo/viz-expr'
import { match, P } from 'ts-pattern'
import type { Unique } from '@repo/viz-expr'

/**********************************************************
                   Evaluator
**********************************************************/

/*
------------------------------------------
       UI vs. evaln
------------------------------------------
The Evaluator should be using the Assignment and NOT the get/setValue methods on LirNodes,
since the LirNode values are meant to be for the UI
(and hence fall under the purview of the LadderGraphLirNode).

-------------------------------------------
  Implementation: At least two approaches
-------------------------------------------

1. Do eval on the original IRExpr. 
   Apply whatever UI stuff is needed on the Dag<LirId> using the 
   IRId => LirId mapping
   -- eg for incompatible paths, for each IRNode that's false, 
      grey out the corresponding Dag<LirId>

2. Do eval on the Dag<LirId> directly

Ended up going with 2, since the postprocessing of the Dag<LirId> gets a bit involved,
and since 2 might align better with synchronizing with the backend in the future.
*/

export interface EvalResult {
  result: UBoolVal
  intermediate: Map<IRId, UBoolVal>
  /** UBoolVar uniques consulted during evaluation. */
  consultedUniques: Set<Unique>
  /** Expression roots that would be short-circuited in left-to-right semantics. */
  shortCircuitedRoots: Set<IRId>
}

/** Boolean operator evaluator */
export interface LadderEvaluator {
  eval(
    l4connection: L4Connection,
    verDocId: VersionedDocId,
    ladder: Expr,
    assignment: Assignment
  ): Promise<EvalResult>
}

export const Evaluator: LadderEvaluator = {
  async eval(
    l4connection: L4Connection,
    verDocId: VersionedDocId,
    ladder: Expr,
    assignment: Assignment
  ): Promise<EvalResult> {
    async function eval_(
      ladder: Expr,
      intermediate: Map<IRId, UBoolVal>
    ): Promise<EvalResult> {
      return match(ladder)
        .with({ $type: 'TrueE' }, () => {
          const result = new TrueVal()
          const newIntermediate = intermediate.set(ladder.id, result)
          return {
            result,
            intermediate: newIntermediate,
            consultedUniques: new Set<Unique>(),
            shortCircuitedRoots: new Set<IRId>(),
          }
        })
        .with({ $type: 'FalseE' }, () => {
          const result = new FalseVal()
          const newIntermediate = intermediate.set(ladder.id, result)
          return {
            result,
            intermediate: newIntermediate,
            consultedUniques: new Set<Unique>(),
            shortCircuitedRoots: new Set<IRId>(),
          }
        })
        .with({ $type: 'UBoolVar' }, (expr: EvUBoolVar) => {
          // Unseeded means unanswered: unknown, never undefined.
          const result = assignment.get(expr.name.unique) ?? new UnknownVal()
          const newIntermediate = intermediate.set(expr.id, result)
          return {
            result,
            intermediate: newIntermediate,
            consultedUniques: new Set([expr.name.unique]),
            shortCircuitedRoots: new Set<IRId>(),
          }
        })
        .with({ $type: 'Not' }, async (expr: Not) => {
          const child = await eval_(expr.negand, intermediate)
          const negandV = child.result
          const result = match(negandV)
            .with(P.when(isTrueVal), () => new FalseVal())
            .with(P.when(isFalseVal), () => new TrueVal())
            .with(P.when(isUnknownVal), () => new UnknownVal())
            .exhaustive()

          const finalIntermediate = new Map(child.intermediate).set(
            expr.id,
            result
          )

          return {
            result,
            intermediate: finalIntermediate,
            consultedUniques: child.consultedUniques,
            shortCircuitedRoots: child.shortCircuitedRoots,
          }
        })
        .with({ $type: 'Implies' }, async (expr) => {
          // The seam (ladder DESIGN §25). The VALUE is the classical one — three-valued
          // `¬scope ∨ requirement` — and this evaluator returns a value, so that is all
          // it can say. It is the PICTURE that must not stop there: a vacuous TRUE means
          // "the rule never bit", not "complies", and telling those apart is what
          // ladder-core's two lamps are for. Nothing here can recover the distinction,
          // which is exactly why the seam had to become a node rather than sugar.
          const [scope, requirement] = await Promise.all([
            eval_(expr.scope, intermediate),
            eval_(expr.requirement, intermediate),
          ])
          const { result, shortCircuitedRoots } = evalOrChain(
            [negate(scope.result), requirement.result],
            [expr.scope.id, expr.requirement.id]
          )

          const finalIntermediate = combineIntermediates([
            scope.intermediate,
            requirement.intermediate,
          ]).set(expr.id, result)

          return {
            result,
            intermediate: finalIntermediate,
            consultedUniques: unionSets([
              scope.consultedUniques,
              requirement.consultedUniques,
            ]),
            shortCircuitedRoots: unionSets([
              shortCircuitedRoots,
              scope.shortCircuitedRoots,
              requirement.shortCircuitedRoots,
            ]),
          }
        })
        .with({ $type: 'And' }, async (expr: And) => {
          const andResults = await Promise.all(
            expr.args.map((arg) => eval_(arg, intermediate))
          )
          const { result, shortCircuitedRoots } = evalAndChain(
            andResults.map((res) => res.result),
            expr.args.map((arg) => arg.id)
          )

          const finalIntermediate = combineIntermediates(
            andResults.map((res) => res.intermediate)
          ).set(expr.id, result)

          return {
            result,
            intermediate: finalIntermediate,
            consultedUniques: unionSets(
              andResults.map((r) => r.consultedUniques)
            ),
            shortCircuitedRoots: unionSets([
              shortCircuitedRoots,
              ...andResults.map((r) => r.shortCircuitedRoots),
            ]),
          }
        })
        .with({ $type: 'Or' }, async (expr: Or) => {
          const orResults = await Promise.all(
            expr.args.map((arg) => eval_(arg, intermediate))
          )
          const { result, shortCircuitedRoots } = evalOrChain(
            orResults.map((res) => res.result),
            expr.args.map((arg) => arg.id)
          )

          const finalIntermediate = combineIntermediates(
            orResults.map((res) => res.intermediate)
          ).set(expr.id, result)

          return {
            result,
            intermediate: finalIntermediate,
            consultedUniques: unionSets(
              orResults.map((r) => r.consultedUniques)
            ),
            shortCircuitedRoots: unionSets([
              shortCircuitedRoots,
              ...orResults.map((r) => r.shortCircuitedRoots),
            ]),
          }
        })
        .with({ $type: 'App' }, async (expr: App) => {
          // A call the reader answered as a whole: their answer, not the call's.
          const given = assignment.getCall(expr.atomId)
          if (given) {
            return {
              result: given,
              intermediate: intermediate.set(expr.id, given),
              consultedUniques: new Set<Unique>(),
              shortCircuitedRoots: new Set<IRId>(),
            }
          }
          const argResults = await Promise.all(
            expr.args.map((arg) => eval_(arg, intermediate))
          )
          const args = argResults.map((res) => res.result)

          if (args.some(isUnknownVal)) {
            console.log(
              "Currently don't support eval-ing an App with Unknown args: will just return UnknownVal"
            )
            const res = new UnknownVal()
            const finalIntermediate = combineIntermediates(
              argResults.map((res) => res.intermediate)
            ).set(expr.id, res)
            return {
              result: res,
              intermediate: finalIntermediate,
              consultedUniques: unionSets(
                argResults.map((r) => r.consultedUniques)
              ),
              shortCircuitedRoots: unionSets(
                argResults.map((r) => r.shortCircuitedRoots)
              ),
            }
          }
          const argsForApp = args
            .map(toVEBoolValue)
            .filter((a) => a !== 'UnknownV')

          let lspResponse
          try {
            lspResponse = await l4connection.evalApp(
              expr.id,
              argsForApp,
              verDocId
            )
          } catch (err) {
            // A call that refuses has no TRUE or FALSE to give. The rule that
            // makes it may refuse too, so the planner has declined it, and the
            // ladder shows that sentence and gives no answer; the call is
            // unknown, not a problem in evaluating it. So is a call that needs
            // an ASSUMEd term's value: nobody has given it. Any other error
            // stays one.
            if (!isRefusal(err) && !needsAssumedTerm(err)) throw err
            const res = new UnknownVal()
            return {
              result: res,
              intermediate: combineIntermediates(
                argResults.map((r) => r.intermediate)
              ).set(expr.id, res),
              consultedUniques: unionSets(
                argResults.map((r) => r.consultedUniques)
              ),
              shortCircuitedRoots: unionSets(
                argResults.map((r) => r.shortCircuitedRoots)
              ),
            }
          }
          console.log('eval.ts: eval app lspResponse', lspResponse)
          if (!lspResponse) {
            throw new Error(`Problem evaluating App ${expr}`)
          }
          const res = toUBoolVal(lspResponse.value)
          const finalIntermediate = combineIntermediates(
            argResults.map((res) => res.intermediate)
          ).set(expr.id, res)

          return {
            result: res,
            intermediate: finalIntermediate,
            consultedUniques: unionSets(
              argResults.map((r) => r.consultedUniques)
            ),
            shortCircuitedRoots: unionSets(
              argResults.map((r) => r.shortCircuitedRoots)
            ),
          }
        })
        .with({ $type: 'Consider' }, async (expr: Consider) => {
          // A CONSIDER takes one lane (ladder-core's `considerOutcome`, the rule the
          // picture draws). A WHEN or OTHERWISE is selected by its own proposition, the
          // arm's unique, and its value is recorded under the arm's id, which is the id
          // of the chip the ladder draws for it. An IF / BRANCH arm is selected by its
          // condition, and its ELSE by none of the conditions holding.
          const kind = expr.arms.some((a) => a.guard.$type === 'Condition')
            ? 'condition'
            : 'pattern'
          const guards = await Promise.all(
            expr.arms.map(async (arm): Promise<EvalResult | null> => {
              if (arm.guard.$type === 'Condition')
                return eval_(arm.guard.condition, intermediate)
              if (arm.name === null) return null
              const result = assignment.get(arm.name.unique) ?? new UnknownVal()
              intermediate.set(arm.id, result)
              return {
                result,
                intermediate: new Map([[arm.id, result]]),
                consultedUniques: new Set([arm.name.unique]),
                shortCircuitedRoots: new Set<IRId>(),
              }
            })
          )
          const bodies = await Promise.all(
            expr.arms.map((arm) => eval_(arm.body, intermediate))
          )
          const missingGuard = kind === 'condition' ? 'TrueV' : 'UnknownV'
          const outcome = considerOutcome(
            kind,
            [
              ...guards.map((g) => (g ? toVEBoolValue(g.result) : 'TrueV')),
              ...expr.missing.map(() => missingGuard),
            ],
            [
              ...bodies.map((b) => toVEBoolValue(b.result)),
              ...expr.missing.map(() => 'FalseV' as const),
            ]
          )
          const result = toUBoolVal(outcome.value)
          const parts = [...guards.filter((g) => g !== null), ...bodies]
          const finalIntermediate = combineIntermediates(
            parts.map((p) => p.intermediate)
          ).set(expr.id, result)
          // the results of the lanes that cannot be taken are not reached
          const notTaken = expr.arms
            .filter((_, i) => outcome.taken[i] === 'FalseV')
            .map((arm) => arm.body.id)
          return {
            result,
            intermediate: finalIntermediate,
            consultedUniques: unionSets(parts.map((p) => p.consultedUniques)),
            shortCircuitedRoots: unionSets([
              new Set(notTaken),
              ...parts.map((p) => p.shortCircuitedRoots),
            ]),
          }
        })
        .with({ $type: 'InertE' }, (inert) => {
          // Inert elements evaluate to the identity for their containing operator:
          // InertAnd → True (identity for AND), InertOr → False (identity for OR)
          const result =
            inert.context === 'InertAnd' ? new TrueVal() : new FalseVal()
          const newIntermediate = intermediate.set(ladder.id, result)
          return {
            result,
            intermediate: newIntermediate,
            consultedUniques: new Set<Unique>(),
            shortCircuitedRoots: new Set<IRId>(),
          }
        })
        .exhaustive()
    }

    return eval_(ladder, new Map<IRId, UBoolVal>())
  },
}

/***************************
      AndChain, OrChain
****************************/

/** Three-valued negation: unknown stays unknown. (The `Not` arm's rule, reusable.) */
function negate(val: UBoolVal): UBoolVal {
  return match(val)
    .with(P.when(isTrueVal), () => new FalseVal())
    .with(P.when(isFalseVal), () => new TrueVal())
    .with(P.when(isUnknownVal), () => new UnknownVal())
    .exhaustive()
}

/** Whether l4/evalApp answered with a refusal: the language server marks one
 * with `{"kind": "refused"}` in the error's data, and writes it as
 * "The model refuses to answer:" in the message, which is all that reaches a
 * host that relays the error without its data. */
export function isRefusal(err: unknown): boolean {
  if (typeof err !== 'object' || err === null) return false
  const data = (err as { data?: unknown }).data
  if (
    typeof data === 'object' &&
    data !== null &&
    (data as { kind?: unknown }).kind === 'refused'
  )
    return true
  const message = (err as { message?: unknown }).message
  return (
    typeof message === 'string' &&
    message.includes('The model refuses to answer')
  )
}

/** Whether l4/evalApp failed because the call needs the value of an ASSUMEd term (the
 * evaluator is stuck: "… but it is an assumed term."). */
export function needsAssumedTerm(err: unknown): boolean {
  if (typeof err !== 'object' || err === null) return false
  const message = (err as { message?: unknown }).message
  return (
    typeof message === 'string' && message.includes('but it is an assumed term')
  )
}

function evalAndChain(bools: UBoolVal[], ids: IRId[]) {
  const firstFalse = bools.findIndex(isFalseVal)
  if (firstFalse !== -1) {
    return {
      result: new FalseVal(),
      shortCircuitedRoots: new Set(ids.slice(firstFalse + 1)),
    }
  }
  if (bools.every(isTrueVal)) {
    return {
      result: new TrueVal(),
      shortCircuitedRoots: new Set<IRId>(),
    }
  }
  return {
    result: new UnknownVal(),
    shortCircuitedRoots: new Set<IRId>(),
  }
}

function evalOrChain(bools: UBoolVal[], ids: IRId[]) {
  const firstTrue = bools.findIndex(isTrueVal)
  if (firstTrue !== -1) {
    return {
      result: new TrueVal(),
      shortCircuitedRoots: new Set(ids.slice(firstTrue + 1)),
    }
  }
  if (bools.every(isFalseVal)) {
    return {
      result: new FalseVal(),
      shortCircuitedRoots: new Set<IRId>(),
    }
  }
  return {
    result: new UnknownVal(),
    shortCircuitedRoots: new Set<IRId>(),
  }
}

/***************************
      Misc helpers
****************************/

/** Helper to combine multiple intermediate result maps into one */
function combineIntermediates(
  intermediates: Map<IRId, UBoolVal>[]
): Map<IRId, UBoolVal> {
  return new Map(
    intermediates.reduceRight(
      (accEntries, intermediate) => [...intermediate, ...accEntries],
      [] as [IRId, UBoolVal][]
    )
  )
}

function unionSets<T>(sets: ReadonlyArray<ReadonlySet<T>>): Set<T> {
  const out = new Set<T>()
  for (const s of sets) {
    for (const v of s) out.add(v)
  }
  return out
}
