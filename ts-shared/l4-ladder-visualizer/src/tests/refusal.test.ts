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
import { and, arm, deps, iid, nm, or, trueE, ubool } from './fixtures.js'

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

/** A call of a rule of the same file, drawn open. */
const open = (id: number, name: string, expansion: IRExpr): IRExpr => ({
  $type: 'App',
  id: iid(id),
  fnName: nm(name, id),
  args: [ubool(id + 100, 11, 'b')],
  atomId: `atom-${name}`,
  expansion,
})

it('draws no current to the lamp where a call drawn open refuses, or may', async () => {
  // `g b OR c`, where `g b MEANS b AND REFUSE "not modelled"`
  const body = or(2, [
    open(
      3,
      'g b',
      and(5, [ubool(6, 11, 'b'), ubool(7, 20, 'REFUSE "not modelled"')])
    ),
    ubool(8, 12, 'c'),
  ])
  const seen = async (b?: 'TrueV' | 'FalseV') => {
    const m = new LadderModel(
      rule(body, [{ unique: 20, reason: 'not modelled' }]),
      deps
    )
    m.setValue(8, 'TrueV')
    if (b) m.setValue(6, b)
    await m.recompute()
    const lamp = lampOf(
      m.shownVerdict,
      m.questionsLeft,
      m.declined,
      m.stopsAt,
      m.refusesWith
    )
    const made = (values: typeof m.valuation) =>
      look({
        fn: m.drawn,
        values,
        moot: m.moot,
        folded: m.folded,
        callNames: m.calls,
        measure: (t) => t.length * 7,
        lamp,
      }).wires.at(-1)?.on
    // read once more, the values say the same: no value is no answer
    const again = nodeValues(m.drawn.body, m.valuation)
    return {
      wire: [made(m.valuation), made(again)],
      lamp: lamp.label,
      verdict: m.verdict,
    }
  }
  expect(await seen()).toEqual({
    wire: [false, false],
    lamp: 'not decided',
    verdict: 'Undetermined',
  })
  expect(await seen('TrueV')).toEqual({
    wire: [false, false],
    lamp: 'no answer',
    verdict: 'Undetermined',
  })
  expect(await seen('FalseV')).toEqual({
    wire: [true, true],
    lamp: 'holds',
    verdict: 'Holds',
  })
})

it('does not look for a missing case inside a call that is answered as a whole', async () => {
  // `g b`, where `g b` is a CONSIDER with no branch for an intern
  const m = new LadderModel(
    rule(
      open(3, 'g b', {
        $type: 'Consider',
        id: iid(4),
        scrutinee: 'employment type',
        missing: ['intern'],
        arms: [
          arm(5, 20, 'full-time', trueE(6)),
          arm(7, 21, 'part-time', ubool(8, 12, 'works 2 days a week')),
        ],
      })
    ),
    deps
  )
  m.setValue(5, 'FalseV')
  m.setValue(7, 'FalseV')
  await m.recompute()
  expect(m.stopsAt?.missing).toEqual(['intern'])
  expect(m.shownVerdict).toBeUndefined()
  m.toggleFold(3)
  m.setValue(3, 'TrueV')
  await m.recompute()
  expect(m.stopsAt).toBeUndefined()
  expect(m.shownVerdict).toBe('Holds')
})

it('has every value the verdict is read from before the first evaluation', () => {
  const m = new LadderModel(rule(or(2, [trueE(3), ubool(4, 11, 'a')])), deps)
  expect(m.verdict).toBe('Holds')
  expect(m.valuation.get(2)).toBe('TrueV')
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
      values: m.valuation,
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
  const not = (negand: IRExpr): IRExpr => ({ $type: 'Not', id: iid(6), negand })
  expect(left(or(2, [so('InertAnd'), call])).restrictedExpr.$type).toBe('TrueE')
  expect(left(or(2, [so('InertAnd'), call])).stillNeeded).toEqual([])
  expect(left(and(2, [so('InertOr'), call])).restrictedExpr.$type).toBe(
    'FalseE'
  )
  expect(left(and(2, [so('InertAnd'), call])).stillNeeded).toEqual([11])
  expect(left(or(2, [so('InertOr'), call])).stillNeeded).toEqual([11])
  // NOT over words is worth the other value
  expect(left(and(2, [not(so('InertAnd')), call])).restrictedExpr.$type).toBe(
    'FalseE'
  )
  expect(left(or(2, [not(so('InertOr')), call])).restrictedExpr.$type).toBe(
    'TrueE'
  )
})
