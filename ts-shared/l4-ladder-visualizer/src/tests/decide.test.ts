/** Going through a duty tree by hand: what an answer leads to is what L4 says it does. */
import { describe, expect, it } from 'vitest'
import type { IRExpr } from '@repo/viz-expr'
import type { DutyModal, DutyNode } from 'jl4-client-rpc'
import { guardsOf, laneBy, withLane, type Cases } from '../lib/duties/cases.js'
import {
  answer,
  answerBox,
  carried,
  decide,
  goRound,
  NONE,
  placesOf,
  sideOf,
  type Answers,
} from '../lib/duties/decide.js'
import { paint } from '../lib/duties/duty-layout.js'
import { and, guard, or, ubool } from './fixtures.js'

let ids = 0
type Duty = Extract<DutyNode, { kind: 'duty' }>
const duty = (
  action: string,
  more: Partial<Duty> = {},
  modal: DutyModal = 'MUST'
): Duty => ({
  kind: 'duty',
  id: ids++,
  site: ids,
  line: 1,
  file: null,
  party: 'Tenant',
  modal,
  action,
  inputs: [],
  provided: null,
  within: '10',
  ladder: null,
  hence: null,
  lest: null,
  ...more,
})
const breach = (because: string): DutyNode => ({
  kind: 'breach',
  id: ids++,
  by: 'Landlord',
  because,
})
/** What it comes to with these duties done, or not. */
const after = (root: DutyNode, ...said: [Duty, boolean][]) => {
  const t = placesOf(root)
  let a: Answers = NONE
  for (const [d, did] of said) a = answer(t, a, d.id, sideOf(d, did))
  return decide(t, a, said.at(-1)?.[0].id)
}
const owed = (d: ReturnType<typeof after>) => [...d.picture.due.keys()]

describe('deciding a duty', () => {
  it('goes on with the HENCE or the LEST that its modal has for it', () => {
    // done, not done: `consequences.md` has the same table
    const table: [DutyModal, string, string][] = [
      ['MUST', 'fulfilled', 'breached'],
      ['DO', 'fulfilled', 'breached'],
      ['MAY', 'fulfilled', 'fulfilled'],
      ['MUST NOT', 'breached', 'fulfilled'],
    ]
    for (const [modal, did, didNot] of table) {
      const d = duty('pay', {}, modal)
      expect(after(d, [d, true]).as, modal).toBe(did)
      expect(after(d, [d, false]).as, modal).toBe(didNot)
    }
    // who is in breach is the run's to say
    const d = duty('pay')
    expect(after(d, [d, false])).not.toHaveProperty('by')
  })

  it('owes what follows, and says where a written end leaves it', () => {
    const second = duty('deliver', { lest: breach('it came late') })
    const first = duty('pay', { hence: second })
    expect(after(first).as).toBe('open')
    const one = after(first, [first, true])
    expect(owed(one)).toEqual([second.id])
    expect(one.picture.about).toEqual([second.id])
    const end = after(first, [first, true], [second, false])
    expect(end.as).toBe('breached')
    expect(paint(first, end.picture).reached).toEqual(
      new Set([second.lest!.id])
    )
  })

  it('takes an answer further on as what led there, and keeps one that is off the way', () => {
    const third = duty('repair')
    const second = duty('deliver', { lest: third })
    const first = duty('pay', { hence: second })
    const t = placesOf(first)
    const a = answer(t, NONE, third.id, 'hence')
    expect(a.sides).toEqual(
      new Map([
        [first.id, 'hence'],
        [second.id, 'lest'],
        [third.id, 'hence'],
      ])
    )
    expect(decide(t, a).as).toBe('fulfilled')
    // the first is open again: nothing after it counts, until it is back
    const open = answer(t, a, first.id, null)
    expect(decide(t, open).picture.marks.size).toBe(0)
    expect(decide(t, answer(t, open, first.id, 'hence')).as).toBe('fulfilled')
  })
})

describe('cases, and a rule that starts again', () => {
  const loop = () => {
    const again: DutyNode = {
      kind: 'again',
      id: ids++,
      rule: 7,
      name: 'r',
      args: [],
    }
    const pay = duty('pay', { hence: again })
    const done: DutyNode = { kind: 'fulfilled', id: ids++ }
    const cases: DutyNode = {
      kind: 'cases',
      id: ids++,
      of: null,
      lanes: [
        { keyword: 'IF', condition: 'c', ladder: null, body: pay },
        { keyword: 'ELSE', condition: null, ladder: null, body: done },
      ],
    }
    const call: DutyNode = {
      kind: 'call',
      id: ids++,
      rule: 7,
      name: 'r',
      args: [],
      body: cases,
    }
    const before = duty('before', { hence: call })
    return { again, pay, done, cases, before, root: before }
  }

  it('owes nothing of the cases until one is taken', () => {
    const { root, cases, pay, before } = loop()
    const t = placesOf(root)
    expect(owed(decide(t, NONE))).toEqual([before.id])
    expect(owed(decide(t, answer(t, NONE, before.id, 'hence')))).toEqual([])
    expect(owed(decide(t, answer(t, NONE, cases.id, 0)))).toEqual([pay.id])
    const ended = decide(t, answer(t, NONE, cases.id, 1))
    expect(paint(root, ended.picture).shut).toEqual(new Set([`${cases.id}/0`]))
    // a duty in a case takes it
    expect(answer(t, NONE, pay.id, 'hence').lanes.get(cases.id)).toBe(0)
  })

  it('stops where the rule starts again, and goes round without the answers in it', () => {
    const { root, again, pay, cases, before } = loop()
    const t = placesOf(root)
    const a = answer(t, NONE, pay.id, 'hence')
    const d = decide(t, a, pay.id)
    expect(d.as).toBe('open')
    expect(d.again).toEqual(new Set([again.id]))
    expect(d.picture.about).toEqual([again.id])
    const next = goRound(t, a, again.id)
    expect(next.sides).toEqual(new Map([[before.id, 'hence']]))
    expect(next.lanes.has(cases.id)).toBe(false)
  })
})

describe('the boxes of an IF', () => {
  const [a, b, c] = ['a', 'b', 'c'].map((l, i) => ubool(10 + i, i, l)) as [
    IRExpr,
    IRExpr,
    IRExpr,
  ]
  const not = (negand: IRExpr): IRExpr => ({
    $type: 'Not',
    id: { id: 9 },
    negand,
  })
  const ifs = (...conditions: IRExpr[]) => {
    const bodies = [...conditions.map((_, i) => duty(`d${i}`)), duty('else')]
    const root: Cases = {
      kind: 'cases',
      id: ids++,
      of: null,
      lanes: bodies.map((body, i) => ({
        keyword: conditions[i] ? 'IF' : 'ELSE',
        condition: conditions[i] ? `c${i}` : null,
        ladder: conditions[i] ? guard(conditions[i]) : null,
        body,
      })),
    }
    return { root, bodies, t: placesOf(root) }
  }
  const boxes = (a: Answers, id: number) =>
    Object.fromEntries(a.boxes.get(id) ?? [])

  it('take the first case whose condition holds', () => {
    const { root, t } = ifs(and(1, [a, or(2, [b, c])]), not(b))
    const say = (...said: [string, boolean | null][]) =>
      said.reduce(
        (to, [l, v]) => answerBox(t, to, { id: root.id, lane: 0 }, l, v),
        NONE
      )
    const at = (...said: [string, boolean | null][]) => {
      const d = decide(t, say(...said), root.id)
      const shut = paint(root, d.picture).shut
      return [
        d.picture.lanes.get(root.id),
        root.lanes.flatMap((_, i) => (shut.has(`${root.id}/${i}`) ? [i] : [])),
      ]
    }
    expect(at()).toEqual([undefined, []])
    expect(at(['a', true])).toEqual([undefined, []])
    // one answer is for every box that says it: the ELSE cannot be the one any more
    expect(at(['b', false])).toEqual([undefined, [2]])
    expect(at(['b', true])).toEqual([undefined, [1]])
    expect(at(['a', true], ['b', true])).toEqual([0, [1, 2]])
    expect(at(['a', false], ['b', false])).toEqual([1, [0, 2]])
    expect(at(['a', false], ['b', true])).toEqual([2, [0, 1]])
    expect(at(['a', false], ['b', true], ['a', null])).toEqual([undefined, [1]])
  })

  it('follow from a case gone on in, and leave it when they say another', () => {
    const { root, bodies, t } = ifs(and(1, [a, b]), c)
    // a duty in the second case: its condition holds; which of a and b does not is not said
    let now = answer(t, NONE, bodies[1]!.id, 'hence')
    const seen = () =>
      Object.fromEntries(decide(t, now).picture.boxes.get(root.id) ?? [])
    expect(seen()).toEqual({ c: true })
    now = answerBox(t, now, { id: root.id, lane: 0 }, 'a', true)
    expect(now.lanes.get(root.id)).toBe(1)
    expect(seen()).toEqual({ a: true, b: false, c: true })
    // not sure of one: the others stay as they were seen
    const open = answerBox(t, now, { id: root.id, lane: 1 }, 'c', null)
    expect(open.lanes.has(root.id)).toBe(false)
    expect(boxes(open, root.id)).toEqual({ a: true, b: false })
    now = answerBox(t, now, { id: root.id, lane: 0 }, 'b', true)
    expect(now.lanes.has(root.id)).toBe(false)
    expect(decide(t, now).picture.lanes.get(root.id)).toBe(0)
    // and a case that cannot be with what was said starts afresh
    now = answer(t, now, root.id, 2)
    expect(decide(t, now).picture.lanes.get(root.id)).toBe(2)
    expect(seen()).toEqual({ c: false })
    const none = answer(t, now, root.id, null)
    expect([none.lanes.size, none.boxes.size]).toEqual([0, 0])
  })

  it('of a case further on say that the contract came to it', () => {
    const { root, bodies, t } = ifs(a, and(1, [b, c]), c)
    const at = (now: Answers, last = root.id) => {
      const { picture } = decide(t, now, last)
      return [
        picture.lanes.get(root.id),
        Object.fromEntries(picture.boxes.get(root.id) ?? []),
        picture.about,
      ]
    }
    const say = (now: Answers, lane: number, l: string, v: boolean | null) =>
      answerBox(t, now, { id: root.id, lane }, l, v)
    // until the case is known it is about the cases, and then about what follows
    let now = say(NONE, 1, 'b', true)
    expect(at(now)).toEqual([undefined, { a: false, b: true }, [root.id]])
    now = say(now, 0, 'a', true)
    expect(at(now)).toEqual([0, { a: true, b: true }, [bodies[0]!.id]])
    // what was said of the first one goes, of this one it stays
    now = say(now, 1, 'c', true)
    expect(at(now)).toEqual([
      1,
      { a: false, b: true, c: true },
      [bodies[1]!.id],
    ])
    // which of b and c does not hold can stay open
    const two = ifs(and(1, [a, b]), c)
    const on = answerBox(two.t, NONE, { id: two.root.id, lane: 1 }, 'c', true)
    const { picture } = decide(two.t, on)
    expect(picture.lanes.get(two.root.id)).toBe(1)
    // the same box cannot say both: the first case is the one
    const same = ifs(a, and(1, [a, b]))
    const both = answerBox(
      same.t,
      NONE,
      { id: same.root.id, lane: 1 },
      'a',
      true
    )
    expect(decide(same.t, both).picture.lanes.get(same.root.id)).toBe(0)
  })

  it('are the patterns of a CONSIDER too', () => {
    const bodies = [duty('paid'), duty('late'), duty('else')]
    const root: Cases = {
      kind: 'cases',
      id: ids++,
      of: 'status',
      lanes: bodies.map((body, i) => ({
        keyword: i < 2 ? 'WHEN' : 'OTHERWISE',
        condition: ['Paid', 'Late', null][i]!,
        ladder: null,
        body,
      })),
    }
    const first = duty('sign', { hence: root })
    const t = placesOf(first)
    const at = (...said: [number, string, boolean][]) => {
      const a = said.reduce(
        (to, [lane, l, v]) => answerBox(t, to, { id: root.id, lane }, l, v),
        NONE
      )
      // what leads there has happened
      expect(a.sides.get(first.id)).toBe('hence')
      const d = decide(t, a, root.id)
      return [d.picture.lanes.get(root.id), owed(d)]
    }
    expect(at([0, 'Paid', true])).toEqual([0, [bodies[0]!.id]])
    expect(at([0, 'Paid', false])).toEqual([undefined, []])
    expect(at([1, 'Late', true])).toEqual([1, [bodies[1]!.id]])
    expect(at([1, 'Late', false])).toEqual([2, [bodies[2]!.id]])
    // once the duty is done it is about the first WHEN
    const done = answer(t, NONE, first.id, 'hence')
    expect(decide(t, done, first.id).picture.about).toEqual([root.id])
  })

  it('are never said to be what they need not be', () => {
    // every pair of these conditions, every case, and everything that can be known before
    const all = [
      a,
      not(b),
      and(1, [a, b]),
      or(2, [a, not(b)]),
      and(3, [c, or(4, [a, b])]),
    ]
    const names = ['a', 'b', 'c']
    const worlds = [...Array(8).keys()].map(
      (n) => new Map(names.map((l, i) => [l, ((n >> i) & 1) === 1]))
    )
    const some = [...Array(27).keys()].map(
      (n) =>
        new Map(
          names.flatMap((l, i): [string, boolean][] => {
            const v = Math.floor(n / 3 ** i) % 3
            return v === 2 ? [] : [[l, v === 1]]
          })
        )
    )
    for (const one of all)
      for (const two of all) {
        const { root } = ifs(one, two)
        expect(guardsOf(root).map((g) => g === null)).toEqual([
          false,
          false,
          true,
        ])
        for (const known of some)
          for (const lane of [0, 1, 2]) {
            const fit = worlds.filter(
              (w) =>
                laneBy(root, w) === lane &&
                [...known].every(([l, v]) => w.get(l) === v)
            )
            const out = withLane(root, lane, known)
            if (!out) expect(fit).toEqual([])
            else
              for (const w of fit)
                for (const [l, v] of out) expect(w.get(l)).toBe(v)
          }
      }
  })
})

/** `IF c THEN body ELSE FULFILLED`, with one box. */
const ifsOf = (body: DutyNode, says = 'c') => {
  const root: Cases = {
    kind: 'cases',
    id: ids++,
    of: null,
    lanes: [
      {
        keyword: 'IF',
        condition: 'c',
        ladder: guard(ubool(1, 0, says)),
        body,
      },
      {
        keyword: 'ELSE',
        condition: null,
        ladder: null,
        body: { kind: 'fulfilled', id: ids++ },
      },
    ],
  }
  return { root }
}

describe('a condition that evaluation can stop at', () => {
  // `n > 1 AND (CONSIDER c WHEN red THEN ...)`, with no branch for blue
  const stops = 'L4 has no answer for this case: blue'
  const body = and(1, [
    ubool(2, 2, 'n > 1'),
    or(3, [ubool(4, 4, 'red'), ubool(5, 5, stops)]),
  ])
  const cases: Cases = {
    kind: 'cases',
    id: ids++,
    of: null,
    line: 1,
    lanes: [
      {
        keyword: 'IF',
        condition: 'n > 1 AND (CONSIDER c ...)',
        ladder: { ...guard(body), refusals: [{ unique: 5, reason: stops }] },
        body: duty('pay'),
      },
      { keyword: 'ELSE', condition: null, ladder: null, body: duty('sing') },
    ],
  } as Cases

  it('is one box, as the case without a branch takes no answer', () => {
    expect([...guardsOf(cases)[0]!.says.values()]).toEqual([
      'n > 1 AND (CONSIDER c ...)',
    ])
  })

  it('comes to an end where the reader goes on in one of the cases', () => {
    // with `red` answered No, only the case without a branch would be left to make it TRUE
    const first = withLane(cases, 0, new Map([['red', false]]))
    expect(first && laneBy(cases, first)).toBe(0)
    const second = withLane(cases, 1)
    expect(second && laneBy(cases, second)).toBe(1)
  })
})

describe('an edit of the rule', () => {
  it('keeps the answers to what still stands and says the same', () => {
    const rule = (second: string, extra: boolean) => {
      const b = duty(second, { hence: extra ? duty('more') : null })
      const a = duty('pay', { hence: b })
      return { a, b, root: a }
    }
    const was = rule('deliver', false)
    const from = placesOf(was.root)
    const said = answer(from, NONE, was.b.id, 'hence')
    const same = rule('deliver', true)
    expect(carried(from, said, placesOf(same.root)).sides).toEqual(
      new Map([
        [same.a.id, 'hence'],
        [same.b.id, 'hence'],
      ])
    )
    const other = rule('collect', true)
    expect(carried(from, said, placesOf(other.root)).sides).toEqual(
      new Map([[other.a.id, 'hence']])
    )
  })
  it('drops the answers that the new contract does not have', () => {
    const was = duty('pay')
    const from = placesOf(was)
    const no = answer(from, NONE, was.id, 'lest')
    expect(decide(from, no).as).toBe('breached')
    // without its WITHIN it cannot be too late any more
    const now = placesOf(duty('pay', { within: null }))
    expect(carried(from, no, now)).toEqual(NONE)
    expect(
      carried(from, answer(from, NONE, was.id, 'hence'), now).sides.size
    ).toBe(1)
    // what follows is not known any more: no duty keeps its answer, and a box does
    const rule = (within: string | null) => {
      const pay = duty('pay', { within, lest: duty('pay more') })
      const { root } = ifsOf(pay)
      return { pay, root, t: placesOf(root) }
    }
    const [known, not] = [rule('10'), rule(null)]
    const said = answer(known.t, NONE, known.pay.id, 'lest')
    const kept = carried(known.t, said, not.t)
    expect(kept.sides.size).toBe(0)
    expect(kept.lanes).toEqual(new Map([[not.root.id, 0]]))
  })

  it('drops what was said of a box that is not there any more', () => {
    const t = (says: string) => {
      const { root } = ifsOf(duty('pay'), says)
      return { root, t: placesOf(root) }
    }
    const [was, now] = [t('a'), t('b')]
    const said = answerBox(was.t, NONE, { id: was.root.id, lane: 0 }, 'a', true)
    expect(said.boxes.get(was.root.id)).toEqual(new Map([['a', true]]))
    expect(carried(was.t, said, now.t).boxes.size).toBe(0)
  })
})
