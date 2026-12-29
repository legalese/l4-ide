/** The view's pure parts: the layout, the verdict circle's wording and arrow-key movement. */
import { describe, expect, it } from 'vitest'
import { nodeValues } from '@repo/ladder-core'
import { LadderModel } from '../lib/model/ladder-model.js'
import {
  look,
  splitBinds,
  splitOwner,
  type LookChip,
  type LookNode,
  type Measure,
} from '../lib/view/look.js'
import { lampOf } from '../lib/view/verdict.js'
import { endsDrag, nextBox } from '../lib/view/nav.js'
import { deps, iid, nm, sickLeave, ubool } from './fixtures.js'

/** Monospaced: 7px a character, 6px in the small faces. */
const mono: Measure = (t, f) =>
  t.length * (f === 'small' || f === 'pre' || f === 'tab' ? 6 : 7)

async function sceneOf(answers: [number, 'TrueV' | 'FalseV'][] = []) {
  const m = new LadderModel(sickLeave, deps)
  for (const [id, v] of answers) m.answer(id, v)
  await m.recompute()
  return look({
    fn: m.drawn,
    values: nodeValues(m.drawn.body, m.valuation),
    moot: m.moot,
    measure: mono,
    lamp: lampOf(m.shownVerdict, m.questionsLeft, m.declined),
  })
}

const labels = (ns: readonly LookNode[]) => ns.map((n) => n.label)
const overlap = (a: LookNode, b: LookNode) =>
  a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h

describe('look', () => {
  it('places every box and case once, inside the picture, none on another', async () => {
    const s = await sceneOf()
    for (const l of [
      'has served 3 months',
      'full-time',
      'part-time',
      'works 2 days a week',
      'has a medical certificate',
      'is away at most 2 days',
    ])
      expect(labels(s.nodes)).toContain(l)
    expect(new Set(s.nodes.map((n) => n.id)).size).toBe(s.nodes.length)
    for (const n of s.nodes) {
      expect(n.x).toBeGreaterThanOrEqual(0)
      expect(n.y).toBeGreaterThanOrEqual(0)
      expect(n.x + n.w).toBeLessThanOrEqual(s.width)
      expect(n.y + n.h).toBeLessThanOrEqual(s.height)
    }
    for (const a of s.nodes)
      for (const b of s.nodes) if (a !== b) expect(overlap(a, b)).toBe(false)
  })

  it('puts each group in a panel headed by what it is', async () => {
    const s = await sceneOf()
    const con = s.panels.find((p) => p.kind === 'con')!
    expect(con.tab).toBe('depends on')
    expect(con.subj).toBe('employment type')
    expect(s.panels.find((p) => p.kind === 'any')?.tab).toBe('any of')
    // every case sits inside its CONSIDER's panel
    for (const c of s.nodes.filter((n) => n.kind === 'chip')) {
      expect(c.x).toBeGreaterThan(con.x)
      expect(c.y).toBeGreaterThan(con.y)
      expect(c.x + c.w).toBeLessThan(con.x + con.w)
      expect(c.y + c.h).toBeLessThan(con.y + con.h)
    }
    expect(s.texts.filter((t) => t.cls === 'op').map((t) => t.text)).toEqual([
      'and',
      'and',
    ])
  })

  it('draws the cases as chips, and fixed results as pills', async () => {
    const s = await sceneOf()
    const chips = s.nodes.filter((n): n is LookChip => n.kind === 'chip')
    expect(chips.map((c) => c.id).sort()).toEqual([5, 7, 9])
    expect(chips.map((c) => c.pattern)).toEqual([
      'full-time',
      'part-time',
      'OTHERWISE',
    ])
    expect(s.pills.map((p) => [p.text, p.tone])).toEqual([
      ['always', 'yes'],
      ['never', 'no'],
    ])
  })

  it('folds the lanes a pick rules out, and shows the pick', async () => {
    const before = await sceneOf()
    const after = await sceneOf([[5, 'TrueV']])
    expect(labels(before.nodes)).toContain('works 2 days a week')
    expect(labels(after.nodes)).not.toContain('works 2 days a week')
    const chips = after.nodes.filter((n): n is LookChip => n.kind === 'chip')
    expect(chips.find((c) => c.id === 5)?.picked).toBe(true)
    expect(chips.filter((c) => c.off).map((c) => c.id)).toEqual([7, 9])
    expect(after.wires.filter((w) => w.off).length).toBeGreaterThan(0)
  })

  it('draws the current as far as it gets, and the verdict in the circle', async () => {
    const open = await sceneOf()
    expect(open.lamp).toMatchObject({ tone: 'unk', label: 'not decided' })
    expect(open.lamp.detail).toMatch(/questions? left/)
    const made = await sceneOf([
      [3, 'TrueV'],
      [5, 'TrueV'],
      [12, 'TrueV'],
    ])
    expect(made.lamp).toMatchObject({ tone: 'yes', label: 'holds' })
    // the last wire, into the circle, carries the current
    expect(made.wires.at(-1)?.on).toBe(true)
    const failed = await sceneOf([[3, 'FalseV']])
    expect(failed.lamp).toMatchObject({ tone: 'no', label: 'does not hold' })
    expect(failed.wires.at(-1)?.on).toBe(false)
  })

  it('a NOT is a panel with a circle on the way out', () => {
    const m = new LadderModel(
      {
        $type: 'FunDecl',
        id: iid(1),
        name: nm('r', 1),
        params: [],
        body: { $type: 'Not', id: iid(2), negand: ubool(3, 10, 'is excluded') },
      },
      deps
    )
    const s = look({
      fn: m.drawn,
      values: nodeValues(m.drawn.body, m.valuation),
      moot: new Set(),
      measure: mono,
      lamp: lampOf(undefined, undefined),
    })
    expect(s.panels.map((p) => [p.kind, p.tab])).toEqual([['not', 'not']])
    expect(s.inverters).toHaveLength(1)
  })
})

describe('splitOwner', () => {
  it('sets a possessive apart on its own line', () => {
    expect(splitOwner("worker's is paid")).toEqual({
      pre: "worker's",
      text: 'is paid',
    })
    expect(splitOwner("(the claim's date) LESS THAN the deadline")).toEqual({
      text: "(the claim's date) LESS THAN the deadline",
    })
    expect(splitOwner('is paid')).toEqual({ text: 'is paid' })
  })
})

describe('splitBinds', () => {
  it('sets the names a case binds apart', () => {
    expect(splitBinds({ pattern: 'JUST c', binds: ['c'], covers: [] })).toEqual(
      {
        pattern: 'JUST',
        binds: 'c',
      }
    )
    expect(splitBinds({ pattern: 'NOTHING', binds: [], covers: [] })).toEqual({
      pattern: 'NOTHING',
      binds: '',
    })
  })
})

describe('lampOf', () => {
  it('says the result in words', () => {
    expect(lampOf('Holds', 0)).toEqual({ tone: 'yes', label: 'holds' })
    expect(lampOf('Fails', 0)).toEqual({ tone: 'no', label: 'does not hold' })
    expect(lampOf('Complies', 0).label).toBe('complies')
    expect(lampOf('InBreach', 0).label).toBe('in breach')
    expect(lampOf('NotApplicable', 0).label).toBe('does not apply')
  })
  it('counts the questions left', () => {
    expect(lampOf('Undetermined', 1)).toEqual({
      tone: 'unk',
      label: 'not decided',
      detail: '1 question left',
    })
    expect(lampOf('Undetermined', 3).detail).toBe('3 questions left')
    expect(lampOf('Undetermined', undefined).detail).toBeUndefined()
  })
  it('a declined rule gives no answer', () => {
    expect(lampOf(undefined, undefined, 'It may refuse.')).toEqual({
      tone: 'unk',
      label: 'no answer',
    })
  })
})

describe('endsDrag', () => {
  const down = { x: 100, y: 100 }
  it('is a click that ends more than a few pixels from where the pointer went down', () => {
    expect(endsDrag(down, { x: 101, y: 99, detail: 1 }, 3)).toBe(false)
    expect(endsDrag(down, { x: 104, y: 100, detail: 1 }, 3)).toBe(true)
    expect(endsDrag(down, { x: 100, y: 96, detail: 1 }, 3)).toBe(true)
    expect(endsDrag(null, { x: 500, y: 500, detail: 1 }, 3)).toBe(false)
  })
  it('is never a click from the keyboard, which has no position', () => {
    // Enter or Space on a button after any use of the pointer: its click is at (0, 0)
    expect(endsDrag(down, { x: 0, y: 0, detail: 0 }, 3)).toBe(false)
  })
})

describe('nextBox', () => {
  const grid = [
    { id: 'a', x: 0, y: 0, width: 10, height: 10 },
    { id: 'b', x: 50, y: 0, width: 10, height: 10 },
    { id: 'c', x: 50, y: 40, width: 10, height: 10 },
    { id: 'd', x: 100, y: 45, width: 10, height: 10 },
  ]
  it('starts at the leftmost box', () => {
    expect(nextBox(grid, undefined, 'right')).toBe('a')
  })
  it('prefers a box in line', () => {
    expect(nextBox(grid, 'a', 'right')).toBe('b')
    expect(nextBox(grid, 'b', 'down')).toBe('c')
    expect(nextBox(grid, 'c', 'right')).toBe('d')
    expect(nextBox(grid, 'c', 'up')).toBe('b')
  })
  it('stays put at the edge', () => {
    expect(nextBox(grid, 'a', 'left')).toBeUndefined()
  })
})

describe('look: the words under the circle', () => {
  it('clear the picture before it', async () => {
    const m = new LadderModel(sickLeave, deps)
    await m.recompute()
    const lamp = {
      tone: 'unk' as const,
      label: 'not decided',
      detail: '12 questions left',
    }
    const s = look({
      fn: m.drawn,
      values: nodeValues(m.drawn.body, m.valuation),
      moot: m.moot,
      measure: mono,
      lamp,
    })
    const right = Math.max(
      ...s.panels.map((p) => p.x + p.w),
      ...s.nodes.map((n) => n.x + n.w)
    )
    expect(s.lamp.x - mono(lamp.detail, 'small') / 2).toBeGreaterThan(right)
    expect(s.lamp.x + mono(lamp.detail, 'small') / 2).toBeLessThanOrEqual(
      s.width
    )
  })
})

describe('splitBinds: a pattern written over several lines', () => {
  it('still sets its names apart', () => {
    expect(
      splitBinds({
        pattern: 'Dependants Pass ageInMonths\n    isRevoked',
        binds: ['ageInMonths', 'isRevoked'],
        covers: [],
      })
    ).toEqual({ pattern: 'Dependants Pass', binds: 'ageInMonths isRevoked' })
  })
})
