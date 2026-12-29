/** The view's pure parts: the layout, the verdict circle's wording and arrow-key movement. */
import { describe, expect, it } from 'vitest'
import { nodeValues } from '@repo/ladder-core'
import type { MemberPhrase, UBoolVar } from '@repo/viz-expr'
import { LadderModel } from '../lib/model/ladder-model.js'
import {
  look,
  phraseText,
  splitBinds,
  splitOwner,
  type LookBox,
  type LookChip,
  type LookNode,
  type Measure,
} from '../lib/view/look.js'
import { lampOf } from '../lib/view/verdict.js'
import { endsDrag, nextBox } from '../lib/view/nav.js'
import { and, deps, iid, nm, or, sickLeave, ubool } from './fixtures.js'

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

/**
 * A call of the prelude's `elem` said as a phrase. The note changes only how the leaf is
 * drawn: the leaf is one box, its answer the call's, and without the note it is drawn as ever.
 */
const elem = (id: number, phrase?: MemberPhrase): UBoolVar => ({
  ...(ubool(id, 50 + id, 'elem nationality list') as UBoolVar),
  ...(phrase ? { phrase } : {}),
})

const nations = ['Singapore', 'Malaysia', 'Brunei']
const k1: MemberPhrase = {
  member: "applicant's nationality",
  words: 'is one of',
  items: nations,
}
const many = (n: number) => Array.from({ length: n }, (_, i) => `item ${i + 1}`)

async function elemScene(
  body: Parameters<typeof and>[1][number],
  opts: {
    answers?: [number, 'TrueV' | 'FalseV'][]
    expanded?: ReadonlySet<number>
  } = {}
) {
  const m = new LadderModel(
    { $type: 'FunDecl', id: iid(1), name: nm('r', 1), params: [], body },
    deps
  )
  for (const [id, v] of opts.answers ?? []) m.answer(id, v)
  await m.recompute()
  return {
    m,
    scene: look({
      fn: m.drawn,
      values: nodeValues(m.drawn.body, m.valuation),
      moot: m.moot,
      ...(opts.expanded ? { expanded: opts.expanded } : {}),
      measure: mono,
      lamp: lampOf(m.shownVerdict, m.questionsLeft, m.declined),
    }),
  }
}

const boxOf = (s: { nodes: readonly LookNode[] }, id: number) =>
  s.nodes.find((n) => n.id === id && n.kind === 'leaf') as LookBox

describe('look: a call of elem said as a phrase', () => {
  it('draws a list written out as one box with its items as words to the right', async () => {
    const { scene: s } = await elemScene(
      and(2, [ubool(3, 10, 'is an adult'), elem(4, k1)])
    )
    // one node for the whole group: the items have no node, no id and no answer of their own
    expect(s.nodes.map((n) => n.id).sort()).toEqual([3, 4])
    const g = boxOf(s, 4)
    expect(g.group?.rows.map((r) => r.text)).toEqual(nations)
    expect(g.group?.rows.every((r) => r.hidden === undefined)).toBe(true)
    expect(g.lines.join(' ')).toBe('nationality is one of')
    expect(g.pre).toBe("applicant's")
    // hover and screen reader: the whole phrase in one string
    expect(g.label).toBe(
      "applicant's nationality is one of Singapore, Malaysia, Brunei"
    )
    // the box sits at the left, level with the middle of the words, all inside the node
    const { cell, rows } = g.group!
    expect(cell.w).toBeLessThan(g.w)
    expect(cell.y + cell.h).toBeLessThanOrEqual(g.h)
    expect(cell.y + cell.h / 2).toBeCloseTo(g.h / 2)
    for (const r of rows) {
      expect(r.x).toBeGreaterThan(cell.w)
      expect(r.x + r.w).toBeLessThan(g.w)
      expect(r.y).toBeGreaterThanOrEqual(0)
      expect(r.y + 24).toBeLessThanOrEqual(g.h)
    }
    // none on another, none outside the picture
    for (const a of s.nodes) {
      expect(a.x + a.w).toBeLessThanOrEqual(s.width)
      expect(a.y + a.h).toBeLessThanOrEqual(s.height)
      for (const b of s.nodes) if (a !== b) expect(overlap(a, b)).toBe(false)
    }
  })

  it('joins the box to the words by forks, in the wires of an "any of"', async () => {
    const { scene: plain } = await elemScene(
      and(2, [ubool(3, 10, 'is an adult'), elem(4)])
    )
    const { scene: s } = await elemScene(
      and(2, [ubool(3, 10, 'is an adult'), elem(4, k1)])
    )
    // each word has a wire in and a wire out, and no other kind of line is added
    expect(s.wires.length - plain.wires.length).toBe(2 * nations.length)
    expect(s.panels).toEqual(plain.panels)
    expect(s.pills).toEqual(plain.pills)
    expect(s.texts.map((t) => t.text)).toEqual(plain.texts.map((t) => t.text))
  })

  it('reads a list that is a name as its name, with the items from its definition', async () => {
    const { scene: s } = await elemScene(
      elem(4, { ...k1, list: 'ASEAN founders' })
    )
    const g = boxOf(s, 4)
    expect(g.lines.join(' ')).toBe('nationality is one of ASEAN founders')
    expect(g.group?.rows.map((r) => r.text)).toEqual(nations)
    expect(g.label).toBe(
      "applicant's nationality is one of ASEAN founders (Singapore, Malaysia, Brunei)"
    )
  })

  it('draws a list that is an input as one box with the phrase only', async () => {
    const { scene: s } = await elemScene(
      elem(4, {
        member: '"smuggling"',
        words: 'is one of',
        list: "applicant's listed offences",
      })
    )
    const g = boxOf(s, 4)
    expect(g.group).toBeUndefined()
    expect(g.pre).toBe(undefined)
    expect(g.lines.join(' ')).toBe(
      '"smuggling" is one of applicant\'s listed offences'
    )
    expect(g.label).toBe(g.lines.join(' '))
    expect(s.wires.length).toBe(2)
  })

  it('shows up to six items, else five and "and N more"; the last row opens the rest and shuts them again', async () => {
    const rowsOf = async (n: number, expanded?: ReadonlySet<number>) =>
      boxOf(
        (
          await elemScene(
            elem(4, { ...k1, items: many(n) }),
            expanded ? { expanded } : {}
          )
        ).scene,
        4
      )
    const six = await rowsOf(6)
    expect(six.group?.rows.map((r) => r.text)).toEqual(many(6))
    expect(six.group?.rows.some((r) => r.hidden || r.fewer)).toBe(false)

    const cut = await rowsOf(7)
    expect(cut.group?.rows.map((r) => r.text)).toEqual([
      ...many(5),
      'and 2 more',
    ])
    expect(cut.group?.rows.map((r) => [r.hidden, r.fewer])).toEqual([
      ...many(5).map(() => [undefined, undefined]),
      [2, undefined],
    ])

    // opened: every item, then a row that shuts the list
    const open = await rowsOf(7, new Set([4]))
    expect(open.group?.rows.map((r) => r.text)).toEqual([
      ...many(7),
      'show fewer',
    ])
    expect(open.group?.rows.map((r) => [r.hidden, r.fewer])).toEqual([
      ...many(7).map(() => [undefined, undefined]),
      [undefined, true],
    ])
    expect(open.h).toBeGreaterThan(cut.h)

    // opened and shut again, it is drawn as it was before it was opened
    const shut = await rowsOf(7, new Set())
    expect(shut).toEqual(cut)

    // another call's list opened opens nothing here
    expect((await rowsOf(7, new Set([99]))).group?.rows).toHaveLength(6)

    // however long the list, shut it is as tall as a list of seven
    expect((await rowsOf(56)).h).toBe(cut.h)
    expect((await rowsOf(56, new Set([4]))).group?.rows).toHaveLength(57)
  })

  it('says the whole phrase in one string that stays short however long the list is', () => {
    const say = (n: number, list?: string) =>
      phraseText({
        member: "applicant's nationality",
        words: 'is one of',
        ...(list ? { list } : {}),
        items: many(n),
      }).whole
    const head = "applicant's nationality is one of"
    expect(say(3)).toBe(`${head} item 1, item 2, item 3`)
    expect(say(6)).toBe(`${head} ${many(6).join(', ')}`)
    expect(say(7)).toBe(`${head} ${many(5).join(', ')} and 2 more`)
    const long = say(56)
    expect(long).toBe(`${head} ${many(5).join(', ')} and 51 more`)
    expect(long.length).toBeLessThan(120)
    expect(long).not.toContain('item 6')
    // a name with its items: the name, then the same cut
    expect(say(56, 'ASEAN founders')).toBe(
      `${head} ASEAN founders (${many(5).join(', ')} and 51 more)`
    )
    expect(say(3, 'ASEAN founders')).toBe(
      `${head} ASEAN founders (item 1, item 2, item 3)`
    )
    // no items: the phrase alone
    expect(
      phraseText({ member: 'x', words: 'is one of', list: 'the names' }).whole
    ).toBe('x is one of the names')
  })

  it("gives the tooltip, the answer's title and the screen reader the same short phrase", async () => {
    const { scene: s } = await elemScene(elem(4, { ...k1, items: many(56) }))
    const g = boxOf(s, 4)
    // the pane's tooltip, its popover title and its aria-label all read this one `label`
    expect(g.label).toBe(phraseText({ ...k1, items: many(56) }).whole)
    expect(g.label.length).toBeLessThan(120)
  })

  it('cuts a long word short, and the tooltip still has it whole', async () => {
    const long = 'x'.repeat(60)
    const { scene: s } = await elemScene(elem(4, { ...k1, items: [long, 'y'] }))
    const g = boxOf(s, 4)
    expect(g.group?.rows[0]?.text.endsWith('…')).toBe(true)
    expect(g.group!.rows[0]!.w).toBeLessThanOrEqual(196)
    expect(g.label).toContain(long)
  })

  it('under a NOT, the group sits inside the marker a negated leaf has', async () => {
    const { scene: s } = await elemScene({
      $type: 'Not',
      id: iid(2),
      negand: elem(3, k1),
    })
    expect(s.panels.map((p) => [p.kind, p.tab])).toEqual([['not', 'not']])
    expect(s.inverters).toHaveLength(1)
    const g = boxOf(s, 3)
    const p = s.panels[0]!
    expect(g.x).toBeGreaterThan(p.x)
    expect(g.x + g.w).toBeLessThan(p.x + p.w)
    expect(g.y).toBeGreaterThan(p.y)
    expect(g.y + g.h).toBeLessThan(p.y + p.h)
  })

  it('sits in an "any of" with the other conditions', async () => {
    const { scene: s } = await elemScene(
      or(2, [ubool(3, 10, 'is an adult'), elem(4, k1)])
    )
    expect(s.panels.map((p) => p.kind)).toEqual(['any'])
    const g = boxOf(s, 4)
    const p = s.panels[0]!
    expect(g.x + g.w).toBeLessThan(p.x + p.w)
    expect(g.y + g.h).toBeLessThan(p.y + p.h)
  })

  it('is answered like any leaf, by the call and not by its words', async () => {
    const { m, scene: s0 } = await elemScene(
      and(2, [ubool(3, 10, 'is an adult'), elem(4, k1)])
    )
    expect(m.canAnswer(4)).toBe(true)
    // the leaf keeps the id, atom and unique the call has without the note
    const { m: m0 } = await elemScene(
      and(2, [ubool(3, 10, 'is an adult'), elem(4)])
    )
    expect(m.decoded.atomIdByNode.get(4)).toBe(m0.decoded.atomIdByNode.get(4))
    expect(m.decoded.uniqueByNode.get(4)).toBe(m0.decoded.uniqueByNode.get(4))
    expect(boxOf(s0, 4).value).toBe('UnknownV')
    const yes = await elemScene(
      and(2, [ubool(3, 10, 'is an adult'), elem(4, k1)]),
      {
        answers: [
          [3, 'TrueV'],
          [4, 'TrueV'],
        ],
      }
    )
    expect(boxOf(yes.scene, 4).value).toBe('TrueV')
    expect(yes.m.answerOf(4)).toBe('TrueV')
  })

  /** The x of every point a wire's path passes through (its M, H and C commands). */
  const xsOf = (d: string): number[] =>
    [...d.matchAll(/([MHC])([^MHC]*)/g)].flatMap(([, cmd, args]) => {
      const n = args!.trim().split(/\s+/).map(Number)
      return cmd === 'H' ? n : n.filter((_, i) => i % 2 === 0)
    })

  /** The wires round the group of leaf 4, sorted by where they lie: into the box, among the
   *  items (the forks, the wires through the words, the joins), and the one that starts at the group's end. */
  async function wiresAround(
    body: Parameters<typeof and>[1][number],
    answers: [number, 'TrueV' | 'FalseV'][]
  ) {
    const { scene } = await elemScene(body, { answers })
    const g = boxOf(scene, 4)
    const lie = scene.wires.map((w) => ({ on: w.on, xs: xsOf(w.d) }))
    const eps = 0.11
    return {
      into: lie.filter((w) => Math.abs(Math.max(...w.xs) - g.x) < eps),
      among: lie.filter(
        (w) =>
          Math.min(...w.xs) > g.x + g.group!.cell.w - eps &&
          Math.max(...w.xs) < g.x + g.w + eps
      ),
      after: lie.filter((w) => Math.abs(w.xs[0]! - (g.x + g.w)) < eps),
    }
  }

  const lit = (ws: readonly { on: boolean }[]) => ws.map((w) => w.on)
  const plainAnd = and(2, [
    ubool(3, 10, 'is an adult'),
    elem(4, k1),
    ubool(5, 11, 'has a pass'),
  ])

  it('keeps the wires among the items grey whatever the answer, and lights the wire after the group when it holds', async () => {
    const yes = await wiresAround(plainAnd, [
      [3, 'TrueV'],
      [4, 'TrueV'],
    ])
    // the forks out of the box, the wires through the words and the joins: 2 for each word
    expect(yes.among).toHaveLength(2 * nations.length)
    expect(lit(yes.among).every((on) => !on)).toBe(true)
    // the wire into the box is lit as for any box; the one after the group, as after any box
    expect(lit(yes.into)).toEqual([true])
    expect(lit(yes.after)).toEqual([true])

    const no = await wiresAround(plainAnd, [
      [3, 'TrueV'],
      [4, 'FalseV'],
    ])
    expect(no.among).toHaveLength(2 * nations.length)
    expect(lit(no.among).every((on) => !on)).toBe(true)
    expect(lit(no.into)).toEqual([true])
    expect(lit(no.after)).toEqual([false])

    // not answered: as before, nothing past the box is lit
    const unanswered = await wiresAround(plainAnd, [[3, 'TrueV']])
    expect(lit(unanswered.among).every((on) => !on)).toBe(true)
    expect(lit(unanswered.into)).toEqual([true])
    expect(lit(unanswered.after)).toEqual([false])
  })

  it('does the same for a list inside an "any of", and for one under a NOT', async () => {
    const inAny = or(2, [
      ubool(3, 10, 'is an adult'),
      elem(4, { ...k1, list: 'ASEAN founders' }),
    ])
    const yes = await wiresAround(inAny, [[4, 'TrueV']])
    expect(lit(yes.among).every((on) => !on)).toBe(true)
    expect(lit(yes.into)).toEqual([true])
    expect(lit(yes.after)).toEqual([true])
    const no = await wiresAround(inAny, [[4, 'FalseV']])
    expect(lit(no.among).every((on) => !on)).toBe(true)
    expect(lit(no.after)).toEqual([false])

    // under a NOT the marker lights as it does for a negated box
    const notted: Parameters<typeof and>[1][number] = {
      $type: 'Not',
      id: iid(2),
      negand: elem(4, k1),
    }
    const yesN = await wiresAround(notted, [[4, 'TrueV']])
    expect(lit(yesN.among).every((on) => !on)).toBe(true)
    expect(lit(yesN.into)).toEqual([true])
    expect(lit(yesN.after)).toEqual([true])
    const noN = await wiresAround(notted, [[4, 'FalseV']])
    expect(lit(noN.among).every((on) => !on)).toBe(true)
    expect(lit(noN.after)).toEqual([false])
  })

  it('draws a leaf without the note exactly as the code before the note drew it', async () => {
    // A worker's box, a NOT, an "any of" and an answer or two. The expected scene below was
    // recorded from `look.ts` as it was on origin/main (b9fc6293b1), before the note existed:
    // one string for the size, then for each node, panel, wire, text, inverter, the start and
    // the circle, with every key.
    const { scene: s } = await elemScene(
      and(2, [
        ubool(3, 10, "worker's pay is weekly"),
        { $type: 'Not', id: iid(4), negand: ubool(5, 11, 'is on probation') },
        or(6, [
          ubool(7, 12, 'has a certificate'),
          ubool(8, 13, 'is away at most 2 days'),
        ]),
      ]),
      {
        answers: [
          [3, 'TrueV'],
          [5, 'FalseV'],
        ],
      }
    )
    expect([
      `${s.width}x${s.height}`,
      ...s.nodes.map((x) => JSON.stringify(x)),
      ...s.panels.map((x) => JSON.stringify(x)),
      ...s.wires.map((x) => JSON.stringify(x)),
      ...s.texts.map((x) => JSON.stringify(x)),
      ...s.pills.map((x) => JSON.stringify(x)),
      ...s.inverters.map((x) => JSON.stringify(x)),
      JSON.stringify(s.source),
      JSON.stringify(s.lamp),
    ]).toEqual([
      '768x154',
      '{"kind":"leaf","id":3,"x":46,"y":63.5,"w":121,"h":49,"pre":"worker\'s","lines":["pay is weekly"],"label":"worker\'s pay is weekly","value":"TrueV","moot":false}',
      '{"kind":"leaf","id":5,"x":213,"y":70.5,"w":135,"h":35,"lines":["is on probation"],"label":"is on probation","value":"FalseV","moot":false}',
      '{"kind":"leaf","id":7,"x":455.5,"y":48,"w":149,"h":35,"lines":["has a certificate"],"label":"has a certificate","value":"UnknownV","moot":false}',
      '{"kind":"leaf","id":8,"x":438,"y":93,"w":184,"h":35,"lines":["is away at most 2 days"],"label":"is away at most 2 days","value":"UnknownV","moot":false}',
      '{"kind":"not","id":4,"x":201,"y":46.5,"w":177,"h":69,"tab":"not","moot":false}',
      '{"kind":"any","id":6,"x":412,"y":24,"w":236,"h":114,"tab":"any of","moot":false}',
      '{"d":"M22 88H46","on":true,"off":false}',
      '{"d":"M167 88H201","on":true,"off":false}',
      '{"d":"M201 88H213","on":true,"off":false}',
      '{"d":"M348 88H365","on":false,"off":false}',
      '{"d":"M373 88H378","on":true,"off":false}',
      '{"d":"M378 88H412","on":true,"off":false}',
      '{"d":"M412 88C425 88 425 65.5 438 65.5H455.5","on":true,"off":false}',
      '{"d":"M604.5 65.5H622C635 65.5 635 88 648 88","on":false,"off":false}',
      '{"d":"M412 88C425 88 425 110.5 438 110.5H438","on":true,"off":false}',
      '{"d":"M622 110.5H622C635 110.5 635 88 648 88","on":false,"off":false}',
      '{"d":"M648 88H691","on":false,"off":false}',
      '{"x":184,"y":81,"text":"and","cls":"op"}',
      '{"x":395,"y":81,"text":"and","cls":"op"}',
      '{"x":369,"y":88}',
      '{"x":22,"y":88}',
      '{"x":704,"y":88,"r":13,"tone":"unk","label":"not decided","detail":"2 questions left"}',
    ])
    // a leaf of `elem` that came without a note keeps its own label
    const { scene: bare } = await elemScene(elem(4))
    expect(boxOf(bare, 4).label).toBe('elem nationality list')
    expect(boxOf(bare, 4)).not.toHaveProperty('group')
  })
})
