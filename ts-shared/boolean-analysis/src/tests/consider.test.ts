import { describe, expect, it } from 'vitest'
import { compileDecisionQuery, considerVars } from '../decision-query.js'
import type { Consider, ConsiderArm, IRExpr } from '@repo/viz-expr'

let next = 1
const atom = (unique: number, label: string): IRExpr => ({
  $type: 'UBoolVar',
  id: { id: next++ },
  name: { unique, label },
  value: 'UnknownV',
  canInline: false,
  atomId: `atom-${unique}`,
})
const TRUE: IRExpr = {
  $type: 'TrueE',
  id: { id: next++ },
  name: { unique: 0, label: 'TRUE' },
}
const FALSE: IRExpr = {
  $type: 'FalseE',
  id: { id: next++ },
  name: { unique: 0, label: 'FALSE' },
}
const when = (unique: number, pattern: string, body: IRExpr): ConsiderArm => ({
  id: { id: next++ },
  name: { unique, label: `kind is ${pattern}` },
  atomId: `lane-${unique}`,
  guard: { $type: 'Pattern', pattern },
  binds: [],
  covers: [],
  body,
})
const otherwise = (unique: number, body: IRExpr): ConsiderArm => ({
  id: { id: next++ },
  name: { unique, label: 'kind is OTHERWISE' },
  atomId: `lane-${unique}`,
  guard: { $type: 'Otherwise', keyword: 'OTHERWISE' },
  binds: [],
  covers: [],
  body,
})
const consider = (arms: ConsiderArm[], missing: string[] = []): Consider => ({
  $type: 'Consider',
  id: { id: next++ },
  scrutinee: 'kind',
  arms,
  missing,
})

describe('CONSIDER in the decision diagram', () => {
  it('asks one variable per WHEN, but not OTHERWISE nor the last WHEN of an exhaustive one', () => {
    const withOtherwise = consider([
      when(1, 'a', TRUE),
      when(2, 'b', FALSE),
      otherwise(3, TRUE),
    ])
    expect(considerVars(withOtherwise)).toEqual([1, 2])
    const exhaustive = consider([
      when(1, 'a', TRUE),
      when(2, 'b', FALSE),
      when(3, 'c', TRUE),
    ])
    expect(considerVars(exhaustive)).toEqual([1, 2])
    const partial = consider([when(1, 'a', TRUE), when(2, 'b', FALSE)], ['c'])
    expect(considerVars(partial)).toEqual([1, 2])
  })

  it('is TRUE before any case is known when every lane is TRUE', () => {
    const c = consider([
      when(1, 'a', TRUE),
      when(2, 'b', TRUE),
      when(3, 'c', TRUE),
    ])
    const q = compileDecisionQuery(c).query(new Map())
    expect(q.determined).toBe(true)
    expect(q.support).toEqual([])
  })

  it('a case with no branch is FALSE, so it keeps the result open', () => {
    const c = consider([when(1, 'a', TRUE), when(2, 'b', TRUE)], ['c'])
    const q = compileDecisionQuery(c).query(new Map())
    expect(q.determined).toBe(null)
    expect(new Set(q.support)).toEqual(new Set([1, 2]))
    expect(
      compileDecisionQuery(c).query(
        new Map([
          [1, false],
          [2, false],
        ])
      ).determined
    ).toBe(false)
  })

  it('picks the first case that holds; a later TRUE case cannot also count', () => {
    const y = atom(10, 'y')
    const c = consider([
      when(1, 'a', FALSE),
      when(2, 'b', y),
      otherwise(3, TRUE),
    ])
    const compiled = compileDecisionQuery(c)
    expect(compiled.query(new Map([[1, true]])).determined).toBe(false)
    expect(
      compiled.query(
        new Map([
          [1, true],
          [2, true],
          [10, true],
        ])
      ).determined
    ).toBe(false)
    expect(
      compiled.query(
        new Map([
          [1, false],
          [2, true],
          [10, true],
        ])
      ).determined
    ).toBe(true)
    // OTHERWISE: neither WHEN holds
    expect(
      compiled.query(
        new Map([
          [1, false],
          [2, false],
        ])
      ).determined
    ).toBe(true)
    // the lane's own condition is only needed once its case is picked
    expect(compiled.query(new Map([[2, true]])).support).toContain(1)
    expect(
      compiled.query(
        new Map([
          [1, false],
          [2, false],
        ])
      ).support
    ).not.toContain(10)
  })

  it('reads IF / BRANCH as the first condition that holds', () => {
    const c1 = atom(20, 'c1')
    const c2 = atom(21, 'c2')
    const r = atom(22, 'r')
    const chain: Consider = {
      $type: 'Consider',
      id: { id: next++ },
      scrutinee: '',
      arms: [
        {
          id: { id: next++ },
          name: null,
          atomId: null,
          guard: { $type: 'Condition', condition: c1 },
          binds: [],
          covers: [],
          body: FALSE,
        },
        {
          id: { id: next++ },
          name: null,
          atomId: null,
          guard: { $type: 'Condition', condition: c2 },
          binds: [],
          covers: [],
          body: r,
        },
        {
          id: { id: next++ },
          name: null,
          atomId: null,
          guard: { $type: 'Otherwise', keyword: 'ELSE' },
          binds: [],
          covers: [],
          body: TRUE,
        },
      ],
      missing: [],
    }
    const compiled = compileDecisionQuery(chain)
    expect(compiled.varOrder).toEqual([20, 21, 22])
    expect(compiled.query(new Map([[20, true]])).determined).toBe(false)
    expect(
      compiled.query(
        new Map([
          [20, false],
          [21, false],
        ])
      ).determined
    ).toBe(true)
    expect(
      compiled.query(
        new Map([
          [20, false],
          [21, true],
          [22, false],
        ])
      ).determined
    ).toBe(false)
  })
})
