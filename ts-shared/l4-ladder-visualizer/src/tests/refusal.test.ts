/** The boxes that are not questions: a refusal, a constant, plain words of the text
 *  (legalese/l4-ide#1640, #1641). `ladder-truth.test.ts` holds the verdict to the evaluator
 *  on random rules; here are the ways an answer comes in and what the reader is shown. */
import { expect, it } from 'vitest'
import { nodeValues } from '@repo/ladder-core'
import type { FunDecl, IRExpr } from '@repo/viz-expr'
import { Assignment } from '../lib/eval/assignment.js'
import { UnknownVal } from '../lib/eval/type.js'
import { PartialEvalAnalyzer } from '../lib/eval/partial-eval.js'
import { LadderModel } from '../lib/model/ladder-model.js'
import { look } from '../lib/view/look.js'
import { lampOf } from '../lib/view/verdict.js'
import { and, deps, iid, nm, or, trueE, ubool } from './fixtures.js'

const rule = (
  body: IRExpr,
  refusals: FunDecl['refusals'] = undefined
): FunDecl => ({
  $type: 'FunDecl',
  id: iid(1),
  name: nm('f', 1),
  params: [],
  body,
  ...(refusals ? { refusals } : {}),
})
const words = (
  id: number,
  text: string,
  context: 'InertAnd' | 'InertOr'
): IRExpr => ({ $type: 'InertE', id: iid(id), text, context })

/** `REFUSE "not modelled" OR a` */
const refuseFirst = () =>
  new LadderModel(
    rule(or(2, [ubool(3, 10, 'REFUSE "not modelled"'), ubool(4, 11, 'a')]), [
      { unique: 10, reason: 'not modelled' },
    ]),
    deps
  )

it('takes no answer for a refusal, whichever way the answer comes in', () => {
  const m = refuseFirst()
  expect(m.canAnswer(3)).toBe(false)
  expect(m.canAnswer(4)).toBe(true)
  expect(m.setValue(3, 'TrueV')).toBe(false)
  expect(m.cycleValue(3)).toBe(false)
  m.setValueForUnique(10, 'TrueV')
  m.applyAnswers(new Map([['atom-10', 'TrueV']]))
  expect(m.answerOf(3)).toBe('UnknownV')
  expect([...m.answers()]).toEqual([])
})

it('gives no verdict once the rule refuses, and says why', async () => {
  const m = refuseFirst()
  m.setValue(4, 'TrueV')
  await m.recompute()
  expect(m.shownVerdict).toBeUndefined()
  expect(m.refusesWith).toBe('not modelled')
  // L4 never reads `a`, so the group has no value, though one of its parts is TRUE
  expect(m.valuation.get(2)).toBe('UnknownV')
  expect(
    lampOf(m.shownVerdict, 0, undefined, undefined, m.refusesWith)
  ).toEqual({ tone: 'unk', label: 'no answer', detail: 'not modelled' })
})

it('takes no answer for a constant', async () => {
  const m = new LadderModel(rule(and(2, [trueE(3), ubool(4, 11, 'a')])), deps)
  expect(m.canAnswer(3)).toBe(false)
  expect(m.setValue(3, 'FalseV')).toBe(false)
  m.setValue(4, 'TrueV')
  await m.recompute()
  expect(m.shownVerdict).toBe('Holds')
})

it('draws words that count as TRUE as an alternative, and other words as the heading', () => {
  const drawn = (context: 'InertAnd' | 'InertOr') => {
    const m = new LadderModel(
      rule(or(2, [words(3, 'the tenant', context), ubool(4, 11, 'a')])),
      deps
    )
    const scene = look({
      fn: m.drawn,
      values: nodeValues(m.drawn.body, m.valuation),
      moot: new Set(),
      measure: (t) => t.length * 7,
      lamp: lampOf(undefined, undefined),
    })
    return {
      tabs: scene.panels.map((p) => p.tab),
      all: JSON.stringify(scene),
    }
  }
  expect(drawn('InertAnd').tabs).toEqual(['any of'])
  expect(drawn('InertAnd').all).toContain('the tenant')
  expect(drawn('InertOr').tabs).toEqual(['the tenant'])
})

it('settles a rule by its words where a call keeps it from the decision diagram', () => {
  const call: IRExpr = {
    $type: 'App',
    id: iid(3),
    fnName: nm('g', 20),
    args: [ubool(5, 11, 'a')],
    atomId: 'atom-20',
  }
  const left = (e: IRExpr) =>
    new PartialEvalAnalyzer(e).analyze(Assignment.fromEntries([]), {
      result: new UnknownVal(),
      intermediate: new Map(),
      consultedUniques: new Set(),
      shortCircuitedRoots: new Set(),
    })
  const so = (context: 'InertAnd' | 'InertOr') => words(4, 'so', context)
  expect(left(or(2, [so('InertAnd'), call])).restrictedExpr.$type).toBe('TrueE')
  expect(left(or(2, [so('InertAnd'), call])).stillNeeded).toEqual([])
  expect(left(and(2, [so('InertOr'), call])).restrictedExpr.$type).toBe(
    'FalseE'
  )
  expect(left(and(2, [so('InertAnd'), call])).stillNeeded).toEqual([11])
  expect(left(or(2, [so('InertOr'), call])).stillNeeded).toEqual([11])
})
