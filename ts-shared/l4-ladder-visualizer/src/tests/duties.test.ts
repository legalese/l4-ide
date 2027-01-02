/** The duty tree's pure parts: the clock, the run followed through the tree, the layout, and
 *  the timeline. */
import { describe, expect, it } from 'vitest'
import type { DutyNode, DutyOwed, DutyStage, DutyTree } from 'jl4-client-rpc'
import type { FunDecl as VizFunDecl, UBoolVar } from '@repo/viz-expr'
import { makeClock } from '../lib/duties/clock.js'
import { layoutDuties, paint, type Item } from '../lib/duties/duty-layout.js'
import {
  dutiesOf,
  dutyModel,
  holdsAt,
  stageAt,
} from '../lib/duties/duty-model.js'
import {
  breachText,
  cardText,
  endText,
  fill,
  SIZE,
} from '../lib/duties/duty-text.js'
import { isWhole, LINE, stopOf, timeline } from '../lib/duties/timeline.js'
import type { LookBox, Measure } from '../lib/view/look.js'
import { displayLabel } from '../lib/model/ladder-model.js'
import { and, guard, or, ubool } from './fixtures.js'

/** Monospaced: 7px a character. */
const mono: Measure = (t) => t.length * 7

/* ---------------------------------------------------------------- a small contract */

let ids = 0
const duty = (
  site: number,
  party: string,
  more: Partial<Extract<DutyNode, { kind: 'duty' }>> = {}
): Extract<DutyNode, { kind: 'duty' }> => ({
  kind: 'duty',
  id: ids++,
  site,
  line: site + 1,
  file: null,
  party,
  modal: 'MUST',
  action: `\`do ${site}\``,
  inputs: [],
  provided: null,
  within: '10',
  ladder: null,
  hence: null,
  lest: null,
  ...more,
})
const end = (): DutyNode => ({ kind: 'fulfilled', id: ids++ })
const breach = (): DutyNode => ({
  kind: 'breach',
  id: ids++,
  by: 'Tenant',
  because: 'it was not done',
})
const owes = (site: number, due: number): DutyOwed => ({
  site,
  party: 'x',
  modal: 'MUST',
  action: `do ${site}`,
  inputs: [],
  provided: null,
  within: '10',
  due,
})
const stage = (s: Partial<DutyStage> & { at: number }): DutyStage => ({
  cause: 'event',
  since: 0,
  moves: [],
  standing: 'open',
  owing: null,
  ...(s.cause ? {} : { event: { party: 'x', action: 'do', inputs: [] } }),
  ...s,
})
const treeOf = (root: DutyNode, stages: DutyStage[]): DutyTree => ({
  rule: '`the rule`',
  title: '`the rule`',
  line: 1,
  file: null,
  clock: { kind: 'number', zone: null },
  root,
  traces: [{ index: 0, line: 9 }],
  run: { index: 0, line: 9, stages, left: 0, failed: null, more: false },
})

describe('the clock', () => {
  it('writes and reads each kind of point in time', () => {
    const day = 719527 + Date.UTC(2027, 2, 5) / 864e5
    const date = makeClock({ kind: 'date', zone: null }, day)
    expect(date.long(day)).toBe('5 Mar 2027')
    expect(date.short(day)).toBe('5 Mar')
    expect(date.short(day + 365)).toBe('4 Mar 2028')
    expect(date.fromField(date.toField(day))).toBe(day)

    const both = makeClock({ kind: 'datetime', zone: 'Asia/Singapore' }, day)
    expect(both.long(day)).toBe('5 Mar 2027, 08:00')
    expect(both.toField(day)).toBe('2027-03-05T08:00')
    expect(both.fromField('2027-03-05T08:00')).toBeCloseTo(day, 9)

    const time = makeClock({ kind: 'time', zone: null }, 0.5)
    expect(time.long(0.75)).toBe('18:00')
    // before the start is on the day after
    expect(time.fromField('06:00')).toBeCloseTo(1.25, 9)

    const number = makeClock({ kind: 'number', zone: null }, 0)
    expect(number.long(12.5)).toBe('12.5')
    expect(number.fromField('')).toBeNaN()
  })

  it('keeps to local time over a change of the clocks', () => {
    const c = makeClock({ kind: 'datetime', zone: 'Europe/Amsterdam' }, 740000)
    for (const t of [
      '2027-03-27T23:30',
      '2027-03-28T03:30',
      '2027-10-31T12:00',
    ])
      expect(c.toField(c.fromField(t))).toBe(t)
  })
})

describe('a run followed through the tree', () => {
  it('marks what each duty came to, and what is owed', () => {
    const second = duty(1, 'Landlord', { hence: end() })
    const first = duty(0, 'Tenant', { hence: second, lest: breach() })
    const m = dutyModel(
      treeOf(first, [
        stage({ at: 0, cause: 'start', owing: owes(0, 10) }),
        stage({
          at: 4,
          moves: [{ site: 0, did: 'taken', to: 'hence', at: 4 }],
          owing: owes(1, 14),
        }),
        stage({
          at: 14,
          cause: 'passed',
          since: 1,
          moves: [{ site: 1, did: 'expired', to: 'breach', at: 14 }],
          standing: 'breached',
        }),
      ])
    )
    expect([...m.stages[0]!.picture.due]).toEqual([[first.id, 10]])
    expect([...m.stages[1]!.picture.due]).toEqual([[second.id, 14]])
    expect(m.stages[1]!.picture.marks.get(first.id)).toMatchObject({
      as: 'done',
      to: 'hence',
      passed: false,
    })
    expect(m.stages[2]!.picture.marks.get(second.id)).toMatchObject({
      as: 'missed',
      passed: true,
    })
    expect(m.events.map((e) => e.against)).toEqual([false])
    expect(m.dues).toEqual([10, 14])
    const p = paint(first, m.stages[1]!.picture)
    expect(p.off).toEqual(new Set([first.lest!.id]))
  })

  it('lets go of the other alternatives once one is taken', () => {
    const a = duty(0, 'Tenant', { hence: duty(2, 'Tenant') })
    const b = duty(1, 'Tenant')
    const root: DutyNode = { kind: 'any', id: ids++, parts: [a, b] }
    const m = dutyModel(
      treeOf(root, [
        stage({
          at: 0,
          cause: 'start',
          owing: { any: [owes(0, 10), owes(1, 5)] },
        }),
        stage({
          at: 1,
          moves: [
            { site: 0, did: 'taken', to: 'hence', at: 1 },
            { site: 1, did: 'passed', to: null, at: 1 },
          ],
          owing: owes(2, 11),
        }),
      ])
    )
    expect([...m.stages[1]!.picture.due.keys()]).toEqual([a.hence!.id])
    expect(paint(root, m.stages[1]!.picture).off).toEqual(new Set([b.id]))
  })

  it('owes a rule used twice where it is still owed, not in a ROR that is met', () => {
    // the same obligation in the ROR and beside it
    const inside = duty(0, 'Alice')
    const beside = duty(0, 'Carol')
    const root: DutyNode = {
      kind: 'all',
      id: ids++,
      parts: [
        { kind: 'any', id: ids++, parts: [inside, duty(1, 'Bob')] },
        beside,
      ],
    }
    const m = dutyModel(
      treeOf(root, [
        stage({
          at: 0,
          cause: 'start',
          owing: { all: [{ any: [owes(0, 9), owes(1, 9)] }, owes(0, 9)] },
        }),
        stage({
          at: 1,
          moves: [
            { site: 0, did: 'passed', to: null, at: 1 },
            { site: 1, did: 'taken', to: 'hence', at: 1 },
            { site: 0, did: 'passed', to: null, at: 1 },
          ],
          owing: owes(0, 9),
        }),
      ])
    )
    expect([...m.stages[1]!.picture.due.keys()]).toEqual([beside.id])
  })

  it('starts a rule afresh when it calls itself, and says which case it then took', () => {
    const again: DutyNode = {
      kind: 'again',
      id: ids++,
      rule: 7,
      name: 'r',
      args: [],
    }
    const last = duty(1, 'Owner', { hence: again })
    const first = duty(0, 'Owner', { hence: last })
    const ends = end()
    const root: DutyNode = {
      kind: 'cases',
      id: ids++,
      of: null,
      lanes: [
        { keyword: 'IF', condition: 'c', ladder: null, body: first },
        { keyword: 'ELSE', condition: null, ladder: null, body: ends },
      ],
    }
    const move = (site: number, at: number) => ({
      at,
      moves: [{ site, did: 'taken' as const, to: 'hence' as const, at }],
    })
    const m = dutyModel(
      treeOf(root, [
        stage({ at: 0, cause: 'start', owing: owes(0, 10) }),
        stage({ ...move(0, 1), since: 0, owing: owes(1, 11) }),
        stage({ ...move(1, 2), since: 1, owing: owes(0, 12) }),
        stage({ ...move(0, 3), since: 2, owing: owes(1, 13) }),
        stage({ ...move(1, 4), since: 3, standing: 'fulfilled' }),
      ])
    )
    const [, one, two, , over] = m.stages.map((s) => s.picture)
    expect(one!.marks.has(first.id)).toBe(true)
    // the round before is forgotten but for the duty that led here
    expect([...two!.marks.keys()]).toEqual([last.id])
    expect(two!.lanes.get(root.id)).toBe(0)
    expect(over!.lanes.get(root.id)).toBe(1)
    const p = paint(root, over!)
    expect(p.reached).toEqual(new Set([ends.id]))
    expect(p.shut).toEqual(new Set([`${root.id}/0`]))
    expect(p.off.has(last.id)).toBe(false)
  })

  it('ends a rule of one duty that starts again in the case that has none', () => {
    const only = duty(0, 'Borrower')
    only.hence = { kind: 'again', id: ids++, rule: 7, name: 'r', args: [] }
    const ends = end()
    const root: DutyNode = {
      kind: 'cases',
      id: ids++,
      of: null,
      lanes: [
        { keyword: 'IF', condition: 'c', ladder: null, body: only },
        { keyword: 'ELSE', condition: null, ladder: null, body: ends },
      ],
    }
    const paid = (at: number) => ({
      at,
      moves: [{ site: 0, did: 'taken' as const, to: 'hence' as const, at }],
    })
    const m = dutyModel(
      treeOf(root, [
        stage({ at: 0, cause: 'start', owing: owes(0, 10) }),
        stage({ ...paid(1), since: 0, owing: owes(0, 11) }),
        stage({ ...paid(2), since: 1, standing: 'fulfilled' }),
      ])
    )
    expect(m.stages.map((s) => s.picture.lanes.get(root.id))).toEqual([0, 0, 1])
    const p = paint(root, m.stages[2]!.picture)
    expect(p.reached).toEqual(new Set([ends.id]))
    expect(p.off.has(only.id)).toBe(false)
  })

  /** A call of a rule, and one that starts it again. */
  const call = (rule: number, body: DutyNode | null): DutyNode => ({
    kind: 'call',
    id: ids++,
    rule,
    name: `r${rule}`,
    args: [],
    body,
  })
  const again = (rule: number): DutyNode => ({
    kind: 'again',
    id: ids++,
    rule,
    name: `r${rule}`,
    args: [],
  })
  const cases = (...bodies: DutyNode[]): DutyNode => ({
    kind: 'cases',
    id: ids++,
    of: null,
    lanes: bodies.map((body, i) => ({
      keyword: i < bodies.length - 1 ? 'IF' : 'ELSE',
      condition: i < bodies.length - 1 ? `c${i}` : null,
      ladder: null,
      body,
    })),
  })

  it('goes by the case that holds, where several start with the same duty', () => {
    const [long, short] = [duty(0, 'Buyer'), duty(0, 'Buyer')]
    const root = cases(call(1, long), call(1, short))
    const at = (way?: DutyStage['way']) =>
      dutyModel(
        treeOf(root, [
          stage({ at: 0, cause: 'start', owing: owes(0, 5), way }),
          stage({
            at: 1,
            moves: [{ site: 0, did: 'taken', to: 'hence', at: 1 }],
            standing: 'fulfilled',
          }),
        ])
      ).stages.map((s) => s.picture)
    const [start, paid] = at({ lane: 1, then: null })
    expect([...start!.due.keys()]).toEqual([short.id])
    expect(start!.lanes.get(root.id)).toBe(1)
    expect([...paid!.marks.keys()]).toEqual([short.id])
    expect(paint(root, start!).shut).toEqual(new Set([`${root.id}/0`]))
    // without a word on it, it does not say that one of them does not hold
    expect(at()[0]!.lanes.has(root.id)).toBe(false)
  })

  it('has what the run says of the boxes of an IF, and what follows from the case', () => {
    const root = cases(duty(0, 'Buyer'), duty(1, 'Buyer'), duty(2, 'Buyer'))
    if (root.kind !== 'cases') throw new Error('no cases')
    root.lanes[1]!.ladder = guard(or(1, [ubool(2, 1, 'a'), ubool(3, 2, 'b')]))
    const at = (tests?: Record<string, boolean>[]) =>
      dutyModel(
        treeOf(root, [
          stage({
            at: 0,
            cause: 'start',
            owing: owes(1, 5),
            way: { lane: 1, then: null, ...(tests ? { tests } : {}) },
          }),
        ])
      ).stages[0]!.picture.boxes.get(root.id)
    expect(at([{}, { 2: false, 3: true }])).toEqual(
      new Map([
        ['c0', false],
        ['a', false],
        ['b', true],
      ])
    )
    // which of the two holds does not follow
    expect(at()).toEqual(new Map([['c0', false]]))
  })

  it('takes no longer for a rule that starts again at once in several cases', () => {
    const first = duty(0, 'Buyer')
    const root = cases(first, again(7), again(7), again(7))
    const stages = [
      stage({ at: 0, cause: 'start', owing: owes(0, 5) }),
      stage({
        at: 0,
        cause: 'start',
        owing: owes(0, 5),
        way: { lane: 2, then: { lane: 1, then: { lane: 0, then: null } } },
      }),
    ]
    for (const s of stages) {
      const { picture } = dutyModel(treeOf(root, [s])).stages[0]!
      expect([...picture.due.keys()]).toEqual([first.id])
      expect(picture.lanes.get(root.id)).toBe(s.way ? 0 : undefined)
    }
  })

  it('starts a rule again where it is, when the tree has it in two places', () => {
    const [alice, bob] = [duty(0, 'Alice'), duty(0, 'Bob')]
    alice.hence = again(1)
    bob.hence = again(1)
    const root: DutyNode = {
      kind: 'all',
      id: ids++,
      parts: [call(1, alice), call(1, bob)],
    }
    const m = dutyModel(
      treeOf(root, [
        stage({
          at: 0,
          cause: 'start',
          owing: { all: [owes(0, 5), owes(0, 5)] },
        }),
        stage({
          at: 2,
          moves: [
            { site: 0, did: 'passed', to: null, at: 2 },
            { site: 0, did: 'taken', to: 'hence', at: 2 },
          ],
          owing: { all: [owes(0, 5), owes(0, 7)] },
        }),
      ])
    )
    const { due, marks } = m.stages[1]!.picture
    expect([...due]).toEqual([
      [alice.id, 5],
      [bob.id, 7],
    ])
    expect([...marks.keys()]).toEqual([bob.id])
    // another one of the same place is not said again beside its card
    const three = treeOf(root, [
      stage({
        at: 0,
        cause: 'start',
        owing: { all: [owes(0, 5), owes(0, 5), owes(0, 5)] },
      }),
    ])
    expect(dutyModel(three).stages[0]!.picture.loose).toEqual([])
  })

  it('says what is owed that has no card, and where the contract went on to it', () => {
    const other: DutyNode = { kind: 'other', id: ids++, text: 'foldr both' }
    const first = duty(0, 'Seller', { hence: other })
    const m = dutyModel(
      treeOf(first, [
        stage({ at: 0, cause: 'start', owing: owes(0, 3) }),
        stage({
          at: 1,
          moves: [{ site: 0, did: 'taken', to: 'hence', at: 1 }],
          owing: owes(4, 6),
        }),
        stage({ at: 2, since: 1, standing: 'fulfilled' }),
      ])
    )
    const live = m.stages.map((s) => [
      s.picture.loose.map((o) => o.site),
      [...paint(first, s.picture).live],
    ])
    expect(live).toEqual([
      [[], []],
      [[4], [other.id]],
      [[], []],
    ])
    expect(m.stages[1]!.picture.about).toEqual([other.id])
  })

  it('says in which calls and boxes a contract was breached', () => {
    const call = (name: string, body: DutyNode | null): DutyNode => ({
      kind: 'call',
      id: ids++,
      rule: ids,
      name,
      args: [],
      body,
    })
    const missed = (root: DutyNode, ...sites: number[]) => {
      const m = dutyModel(
        treeOf(root, [
          stage({
            at: 0,
            cause: 'start',
            owing: { all: [0, 1].map((s) => owes(s, 5)) },
          }),
          stage({
            at: 6,
            standing: 'breached',
            moves: sites.map((site) => ({
              site,
              did: 'expired' as const,
              to: 'breach' as const,
              at: 5,
            })),
          }),
        ])
      )
      const { picture } = m.stages[1]!
      // what is missed is no breach while the contract goes on
      expect(paint(root, m.stages[0]!.picture).lost.size).toBe(0)
      return [...paint(root, picture, true).lost]
    }
    // around a duty that was missed, and not around one that was not
    const inner = call('inner', duty(0, 'Tenant'))
    const outer = call('outer', inner)
    const other = call('other', duty(1, 'Tenant'))
    const both: DutyNode = { kind: 'all', id: ids++, parts: [outer, other] }
    expect(missed(both, 0)).toEqual([inner.id, outer.id, both.id])
    // a ROR is breached once each alternative is
    const either: DutyNode = {
      kind: 'any',
      id: ids++,
      parts: [duty(0, 'Tenant'), duty(1, 'Tenant')],
    }
    const any = call('any', either)
    expect(missed(any, 0)).toEqual([])
    expect(missed(any, 0, 1)).toEqual([either.id, any.id])
    // one that is not written out, when nothing else says so
    const box: DutyNode = { kind: 'other', id: ids++, text: 'foldr both' }
    const only = dutyModel(
      treeOf(box, [stage({ at: 0, cause: 'start', standing: 'breached' })])
    ).stages[0]!.picture
    expect([...paint(box, only, true).lost]).toEqual([box.id])
    expect([...paint(box, only).lost]).toEqual([])
  })

  it('knows whether the stage picked still holds after an edit', () => {
    const stages = [0, 5, 10, 20].map((at) => stage({ at }))
    expect(holdsAt(stages, 3, 20)).toBe(true)
    // an event was added before it
    expect(holdsAt(stages, 2, 20)).toBe(false)
    expect(holdsAt(stages, 2, 9)).toBe(false)
    expect(holdsAt(stages, 7, 20)).toBe(false)
    // each of two from the same moment on
    const both = [stage({ at: 0 }), stage({ at: 5 }), stage({ at: 5 })]
    expect([1, 2].map((i) => holdsAt(both, i, 5))).toEqual([true, true])
  })

  it('finds the stage of a moment: a passed deadline holds after it, not at it', () => {
    const { stages } = dutyModel(
      treeOf(duty(0, 'Tenant'), [
        stage({ at: 0, cause: 'start', owing: owes(0, 5) }),
        stage({ at: 5, cause: 'passed', standing: 'breached' }),
        stage({ at: 9, standing: 'breached' }),
      ])
    )
    expect([0, 5, 6, 9, 50].map((t) => stageAt(stages, t))).toEqual([
      0, 0, 1, 2, 2,
    ])
  })
})

describe('the text of a card', () => {
  it('breaks lines at the width, and words that are longer than one', () => {
    const { lines, w } = fill(
      [
        { text: 'aa bb cc', as: 'text' },
        { text: 'x'.repeat(12), as: 'code' },
      ],
      70,
      mono
    )
    const texts = lines.map((l) => l.map((p) => p.text).join(' '))
    expect(texts).toEqual(['aa bb cc', 'xxxxxxxxxx', 'xx'])
    expect(w).toBeLessThanOrEqual(70)
  })

  it('has a point in time behind the last line of a WITHIN, or under it when it is too long', () => {
    const at = (within: string, when = 60) =>
      cardText({ ...owes(0, 5), within }, null, when, mono)
    const short = at('5')
    expect(short.below).toBe(false)
    const long = at('a'.repeat(33))
    expect(long.within).toHaveLength(1)
    expect(long.below).toBe(true)
    expect(long.h).toBe(short.h + SIZE.ROW)
    // behind a short last line, however long the one before it
    const two = at(`${'a'.repeat(33)} ${'b'.repeat(10)}`)
    expect(two.within).toHaveLength(2)
    expect(two.below).toBe(false)
    expect(two.h).toBe(short.h + SIZE.ROW)
  })

  it('draws a call of elem in a PROVIDED as its text, since a card draws no words beside a box', () => {
    // as the language server sends it, with the note that the decision graph draws as words
    const call = 'elem OF currency, (LIST "SGD", "MYR", "BND")'
    const box = (id: number, label: string): UBoolVar => ({
      $type: 'UBoolVar',
      id: { id },
      name: { label, unique: id },
      value: 'UnknownV',
      canInline: false,
      atomId: `atom-${id}`,
    })
    const ladder: VizFunDecl = {
      $type: 'FunDecl',
      id: { id: 1 },
      name: { label: 'TRUE', unique: 5 },
      params: [],
      body: {
        $type: 'And',
        id: { id: 2 },
        args: [
          {
            ...box(3, call),
            phrase: {
              member: 'currency',
              words: 'is one of',
              items: ['"SGD"', '"MYR"', '"BND"'],
            },
          },
          box(4, 'amount AT LEAST 100'),
        ],
      },
    }
    const { provided } = cardText(
      { ...owes(0, 5), provided: `${call} AND amount AT LEAST 100` },
      ladder,
      0,
      mono
    )
    if (provided?.as !== 'graph') throw new Error('not drawn as a graph')
    const leaves = provided.scene.nodes.filter(
      (n): n is LookBox => n.kind === 'leaf'
    )
    // nothing on the card draws a group, so a box that had one would lose its words
    expect(leaves.filter((n) => n.group)).toEqual([])
    expect(leaves.find((n) => n.id === 3)?.lines.join(' ')).toBe(call)
  })
})

describe('a breach in words', () => {
  const late = { by: null, because: 'the goods were late' }
  const bob = { by: '`Bob`', because: null }

  it('gives each party its own reason, and says which names nobody', () => {
    expect(breachText([late, bob])).toBe(
      'BREACH BY (nobody named) BECAUSE the goods were late; BY Bob'
    )
    expect(breachText([bob, { by: 'Cy', because: 'no song' }])).toBe(
      'BREACH BY Bob; BY Cy BECAUSE no song'
    )
  })
  it('says no more of a single one than the run does', () => {
    expect(breachText([late])).toBe('BREACH BECAUSE the goods were late')
    expect(breachText([bob])).toBe('BREACH BY Bob')
    expect(breachText([])).toBe('BREACH')
  })
  it('says PROVISIONALLY in the words of the run', () => {
    expect(breachText([{ by: 'Ann', because: 'shipped' }], true)).toBe(
      'BREACHED, PROVISIONALLY: BY Ann BECAUSE shipped'
    )
  })
})

describe('the spaces of a text', () => {
  it('are kept in quotes, and one anywhere else', () => {
    expect(displayLabel('`a   name`  EQUALS\n  "a  b"')).toBe(
      'a name EQUALS "a  b"'
    )
    expect(displayLabel('"say \\"a  b\\""   c')).toBe('"say \\"a  b\\"" c')
    // a quote in a name opens no text
    expect(displayLabel('`5" pipe`   MEANS  "x"')).toBe('5" pipe MEANS "x"')
  })
  it('stay when the text is set in lines', () => {
    const line = (text: string, width: number) =>
      fill([{ text, as: 'code' }], width, mono).lines.map((l) =>
        l.map((p) => p.text).join(' ')
      )
    expect(line('call "a  b"  c', 1e6)).toEqual(['call "a  b"  c'])
    expect(line('"one two  three"', 90)).toEqual(['"one', 'two  three"'])
  })
  it('stay on a card and in a reason', () => {
    const d = duty(0, 'Ann', { action: 'call', inputs: ['"a  b"'] })
    expect(cardText(d, null, 0, mono).label).toBe('Ann MUST call "a  b"')
    expect(cardText(d, null, 0, mono).what).toEqual([
      [
        { text: 'call', as: 'text' },
        { text: '"a  b"', as: 'code' },
      ],
    ])
    expect(endText('breach', null, 'two  spaces', 300, mono).because).toEqual([
      [
        { text: 'BECAUSE', as: 'key' },
        { text: 'two  spaces', as: 'row' },
      ],
    ])
  })
})

describe('the layout', () => {
  it('says under a contract that is worked out that it is not drawn', () => {
    const words = (text: string) => {
      const { items } = layoutDuties({
        tree: treeOf({ kind: 'other', id: 0, text }, []),
        folded: new Set(),
        when: 0,
        measure: mono,
      })
      const box = items.find((i) => i.k === 'box')!
      return box.k === 'box'
        ? box.lines.map((l) => l.map((p) => p.text).join(' '))
        : []
    }
    expect(words('f OF 3')).toEqual(['f OF 3', 'a contract, not drawn here'])
    expect(words('REFUSE "not said"')).toEqual(['REFUSE "not said"'])
  })

  const tree = () => {
    ids = 0
    const call = (name: string, body: DutyNode): DutyNode => ({
      kind: 'call',
      id: ids++,
      rule: 100 + ids,
      name,
      args: ['1'],
      body,
    })
    const chain = (n: number): DutyNode =>
      n
        ? duty(n, 'Tenant', { hence: chain(n - 1), lest: chain(n - 1) })
        : breach()
    return treeOf(
      {
        kind: 'all',
        id: ids++,
        parts: [
          call('one', chain(3)),
          {
            kind: 'cases',
            id: ids++,
            of: 'x',
            lanes: [
              {
                keyword: 'WHEN',
                condition: 'JUST y',
                ladder: null,
                body: call('two', chain(2)),
              },
              {
                keyword: 'OTHERWISE',
                condition: null,
                ladder: null,
                body: end(),
              },
            ],
          },
        ],
      },
      []
    )
  }

  it('puts no box on another, and everything in the picture', () => {
    const t = tree()
    const s = layoutDuties({
      tree: t,
      folded: new Set(),
      when: 90,
      measure: mono,
    })
    const boxes = s.items.filter((i) =>
      ['card', 'end', 'case', 'label', 'box'].includes(i.k)
    )
    expect(boxes.filter((b) => b.k === 'card')).toHaveLength(10)
    for (const a of boxes) {
      expect(a.x).toBeGreaterThanOrEqual(0)
      expect(a.y).toBeGreaterThanOrEqual(0)
      expect(a.x + a.w).toBeLessThanOrEqual(s.w)
      expect(a.y + a.h).toBeLessThanOrEqual(s.h)
      for (const b of boxes)
        if (a !== b)
          expect(
            a.x < b.x + b.w &&
              b.x < a.x + a.w &&
              a.y < b.y + b.h &&
              b.y < a.y + a.h
          ).toBe(false)
    }
  })

  it('has an IF as a node: THEN to the right of it, ELSE down to the next or to what it says', () => {
    const condition = and(1, [ubool(2, 1, 'a'), or(3, [ubool(4, 2, 'b')])])
    const bodies = [duty(0, 'Tenant'), duty(1, 'Tenant'), breach()]
    const draw = (of: string | null, [one, other]: [string, string]) => {
      const root: DutyNode = {
        kind: 'cases',
        id: ids++,
        of,
        lanes: [
          {
            keyword: one,
            condition: 'a AND b',
            ladder: of === null ? guard(condition) : null,
            body: bodies[0]!,
          },
          { keyword: one, condition: 'c', ladder: null, body: bodies[1]! },
          { keyword: other, condition: null, ladder: null, body: bodies[2]! },
        ],
      }
      const { items } = layoutDuties({
        tree: treeOf(root, []),
        folded: new Set(),
        when: 0,
        measure: mono,
      })
      const tests = items.filter((i) => i.k === 'test')
      const arrow = (lane: number, down: boolean) =>
        items.find(
          (i) =>
            i.k === 'arrow' &&
            i.id === root.id &&
            i.lane === lane &&
            i.down === down
        ) as Item & { k: 'arrow' }
      tests.forEach((t, i) => {
        const on = arrow(i, false)
        expect([on.side, on.x]).toEqual(['then', t.x + t.w])
        const to = items.find((b) => b.id === bodies[i]!.id)!
        expect(to.x).toBe(on.x + on.w + 1)
        const down = arrow(i, true)
        const next =
          tests[i + 1] ?? items.find((b) => b.id === bodies[2]!.id && b !== t)!
        expect([down.y, next.x]).toEqual([t.y + t.h, t.x])
        expect(next.y).toBe(down.y + down.h + 1)
      })
      return {
        tests,
        down: arrow(0, true).side,
        words: tests.map((t) =>
          t.test.lines.map((l) => l.map((p) => p.text).join(' '))
        ),
      }
    }
    const ifs = draw(null, ['IF', 'ELSE'])
    // a condition of several boxes is drawn in them, one box says it all
    expect(ifs.words).toEqual([['IF'], ['IF c']])
    expect(ifs.tests.map((t) => t.test.scene?.nodes.length)).toEqual([
      2,
      undefined,
    ])
    expect(ifs.down).toBe('else')
    const whens = draw('x', ['WHEN', 'OTHERWISE'])
    expect(whens.words).toEqual([['CONSIDER x', 'WHEN a AND b'], ['WHEN c']])
    expect(whens.down).toBe('otherwise')
    // one with no case yet is a box
    const { items } = layoutDuties({
      tree: treeOf({ kind: 'cases', id: ids++, of: 'x', lanes: [] }, []),
      folded: new Set(),
      when: 0,
      measure: mono,
    })
    expect(items.map((i) => i.k)).toEqual(['box', 'arrow', 'label', 'end'])
  })

  it('ends at the far right in the one FULFILLED of the whole contract, written or not', () => {
    const ended = (root: DutyNode) => {
      const { items, end } = layoutDuties({
        tree: treeOf(root, []),
        folded: new Set(),
        when: 0,
        measure: mono,
      })
      for (const i of items)
        if (i !== end && end) expect(i.x + i.w).toBeLessThanOrEqual(end.x)
      const into = items.filter(
        (i) => i.k === 'arrow' && !i.down && end && i.x + i.w + 1 === end.x
      )
      return {
        id: end?.id,
        from: into.map((i) => i.id),
        ends: items.filter((i) => i.k === 'end' && i.text.as === 'fulfilled')
          .length,
      }
    }
    const bare = duty(0, 'Tenant')
    expect(ended(bare)).toEqual({ id: -1, from: [bare.id], ends: 1 })
    const said = end()
    const second = duty(1, 'Tenant', { hence: said })
    const row = duty(0, 'Tenant', { hence: second })
    expect(ended(row)).toEqual({ id: said.id, from: [second.id], ends: 1 })
    // what follows on LEST may be wider
    const lest = duty(1, 'Tenant', { hence: duty(2, 'Tenant') })
    const wide = duty(0, 'Tenant', { hence: end(), lest })
    expect(ended(wide)).toMatchObject({ from: [wide.id], ends: 1 })
    // each part of a RAND has its own
    const all: DutyNode = {
      kind: 'all',
      id: ids++,
      parts: [duty(0, 'Tenant', { hence: end() }), duty(1, 'Tenant')],
    }
    expect(ended(all)).toEqual({ id: -1, from: [all.id], ends: 2 })
    // the first row goes by the first THEN, which may be the end itself
    const ifs = (then: DutyNode): DutyNode => ({
      kind: 'cases',
      id: ids++,
      of: null,
      lanes: [
        { keyword: 'IF', condition: 'c', ladder: null, body: then },
        { keyword: 'ELSE', condition: null, ladder: null, body: lest },
      ],
    })
    const then = duty(0, 'Tenant')
    expect(ended(ifs(then))).toEqual({ id: -1, from: [then.id], ends: 1 })
    const at = end()
    const at1 = ifs(at)
    expect(ended(at1)).toEqual({ id: at.id, from: [at1.id], ends: 1 })
    // a BREACH leads nowhere, and a contract that is one has no other end
    const not = duty(0, 'Tenant', { hence: breach() })
    expect(ended(not)).toEqual({ id: -1, from: [], ends: 1 })
    expect(ended(breach())).toEqual({ id: undefined, from: [], ends: 0 })
    const only = end()
    expect(ended(only)).toEqual({ id: only.id, from: [], ends: 1 })
  })

  it('has one BREACH below the last node that can be breached with no LEST', () => {
    /** The node it is below, by the arrow to it. */
    const below = (root: DutyNode) => {
      const { items, breach } = layoutDuties({
        tree: treeOf(root, []),
        folded: new Set(),
        when: 0,
        measure: mono,
      })
      if (!breach) return undefined
      const into = items.filter(
        (i) =>
          i.k === 'arrow' &&
          i.down &&
          i.y + i.h + 1 === breach.y &&
          i.x > breach.x &&
          i.x < breach.x + breach.w
      )
      expect(into.length).toBe(1)
      for (const i of items)
        if (
          i !== breach &&
          i.k !== 'arrow' &&
          i.x < breach.x + breach.w &&
          i.x + i.w > breach.x
        )
          expect(i.y + i.h <= breach.y || i.y >= breach.y + breach.h).toBe(true)
      return into[0]!.id
    }
    const last = duty(1, 'Tenant', { hence: end() })
    expect(below(duty(0, 'Tenant', { hence: last }))).toBe(last.id)
    // where the last one has a LEST, the one before it that has none
    const said = duty(1, 'Tenant', { lest: breach() })
    const first = duty(0, 'Tenant', { hence: said })
    expect(below(first)).toBe(first.id)
    expect(below(said)).toBeUndefined()
    // what follows on LEST may have none itself
    const fine = duty(1, 'Tenant')
    expect(below(duty(0, 'Tenant', { lest: fine }))).toBe(fine.id)
    // to let a MAY go is no breach
    expect(below(duty(0, 'Tenant', { modal: 'MAY' }))).toBeUndefined()
    // a RAND as a whole, unless each part says so itself
    const part = (lest: DutyNode | null) => duty(0, 'Tenant', { lest })
    const both = (b: DutyNode): DutyNode => ({
      kind: 'all',
      id: ids++,
      parts: [part(breach()), b],
    })
    const open = both(part(null))
    expect(below(open)).toBe(open.id)
    expect(below(both(part(breach())))).toBeUndefined()
    // of an IF the first case that can be, also as what follows on LEST
    const ifs = (then: DutyNode, other: DutyNode): DutyNode => ({
      kind: 'cases',
      id: ids++,
      of: null,
      lanes: [
        { keyword: 'IF', condition: 'c', ladder: null, body: then },
        { keyword: 'ELSE', condition: null, ladder: null, body: other },
      ],
    })
    const [yes, no] = [part(null), part(null)]
    expect(below(ifs(yes, no))).toBe(yes.id)
    expect(below(ifs(part(breach()), no))).toBe(no.id)
    expect(below(part(ifs(end(), no)))).toBe(no.id)
    expect(below(ifs(end(), end()))).toBeUndefined()
    // a rule that starts again is breached in any round
    const round = duty(0, 'Tenant')
    round.hence = { kind: 'again', id: ids++, rule: 7, name: 'r', args: [] }
    expect(below(round)).toBe(round.hence.id)
    expect(below(end())).toBeUndefined()
  })

  it('comes to the BREACH that is not written when no other says so', () => {
    const at = (root: DutyNode, ...sites: number[]) =>
      paint(
        root,
        dutyModel(
          treeOf(root, [
            stage({
              at: 0,
              cause: 'start',
              owing: { all: [0, 1].map((s) => owes(s, 5)) },
            }),
            stage({
              at: 6,
              standing: 'breached',
              moves: sites.map((site) => ({
                site,
                did: 'expired' as const,
                to: dutiesOf(root).find((d) => d.site === site)!.lest
                  ? ('lest' as const)
                  : ('breach' as const),
                at: 5,
              })),
            }),
          ])
        ).stages[1]!.picture,
        true
      ).unsaid
    const parts = [duty(0, 'Tenant', { lest: breach() }), duty(1, 'Tenant')]
    const all: DutyNode = { kind: 'all', id: ids++, parts }
    expect(at(all, 0)).toBe(false)
    expect(at(all, 1)).toBe(true)
    // the one written in a part of a ROR is not that of the ROR
    const any: DutyNode = { kind: 'any', id: ids++, parts }
    expect(at(any, 0, 1)).toBe(true)
  })

  it('folds a call to one box, which then stands for its duties', () => {
    const t = tree()
    const at = (folded: string[]) =>
      layoutDuties({
        tree: t,
        folded: new Set(folded),
        when: 0,
        measure: mono,
      })
    const s = at([])
    expect([...s.calls.values()]).toEqual(['one#0', 'two#0'])
    const f = at(['one#0'])
    expect(f.items.filter((i) => i.k === 'card')).toHaveLength(3)
    expect([...f.shows.values()].filter((i) => i.k === 'box')).toHaveLength(7)
    expect(f.w * f.h).toBeLessThan(s.w * s.h)
  })
})

describe('the timeline', () => {
  const line = (n: number, width = 1000) =>
    timeline({
      clock: makeClock({ kind: 'number', zone: null }, 0),
      whole: true,
      start: 0,
      until: 5001,
      events: Array.from({ length: n }, (_, i) => ({
        stage: i + 1,
        at: (i + 1) * 3,
        party: 'the Contractor',
        action: 'inspect both lifts and deliver the inspection report',
        inputs: [
          { name: 'the number of defects found', value: String(i) },
          { name: null, value: 'TRUE' },
        ],
        against: false,
      })),
      dues: [5, n * 3 + 4, 5000],
      width,
      measure: mono,
    })

  it('shows every event at zoom 1, and zooms out to the last deadline', () => {
    const l = line(20)
    expect(l.x(60, 1)).toBeLessThan(1000)
    // the last name is in view, too
    for (const w of [500, 1000]) {
      const last = line(20, w).names(1, 0, 60, 400, 19)
      for (const n of last) expect(n.x + n.w).toBeLessThanOrEqual(w)
    }
    expect(l.x(5000, 1)).toBeGreaterThan(1000)
    expect(l.x(5000, l.minZoom)).toBeLessThanOrEqual(1000)
    expect(l.at(l.x(33, 2), 2)).toBe(33)
  })

  it('opens on the first deadline when nothing happens after the start', () => {
    for (const [kind, start, events] of [
      ['number', 0, []],
      ['date', 740000, []],
      ['datetime', 740000.375, [740000.375]],
    ] as const) {
      const l = timeline({
        clock: makeClock({ kind, zone: null }, start),
        whole: kind !== 'datetime',
        start,
        until: start + 31,
        events: events.map((at) => ({
          stage: 1,
          at,
          party: 'Buyer',
          action: 'pay',
          inputs: [],
          against: false,
        })),
        dues: [start + 30],
        width: 1000,
        measure: mono,
      })
      expect(l.x(start + 30, 1)).toBeGreaterThan(300)
      expect(l.x(start + 30, 1)).toBeLessThan(1000)
      expect(l.width(1)).toBeLessThan(1200)
    }
  })

  it('goes on to where the last deadline has passed', () => {
    for (const [kind, due] of [
      ['number', 30],
      ['number', 30.5],
      ['date', 740030],
      ['datetime', 740030.375],
    ] as const) {
      const { stages, dues } = dutyModel(
        treeOf(duty(0, 'Buyer'), [
          stage({ at: due - 30, cause: 'start', owing: owes(0, due) }),
          stage({ at: due, cause: 'passed', standing: 'breached' }),
        ])
      )
      const whole = isWhole(kind, { stages, dues })
      const l = timeline({
        clock: makeClock({ kind, zone: null }, due - 30),
        whole,
        start: due - 30,
        until: stopOf(stages, 1, whole, kind),
        events: [],
        dues,
        width: 1000,
        measure: mono,
      })
      expect(stageAt(stages, l.at(1e9, 1))).toBe(1)
      expect(stageAt(stages, due)).toBe(0)
    }
  })

  it('stacks names clear of each other, keeping those nearest to the point picked', () => {
    const l = line(20)
    for (const zoom of [1, 3, 8]) {
      const names = l.names(zoom, 0, 30, 150)
      expect(names.length).toBeGreaterThan(0)
      for (const a of names) {
        expect(a.y + a.h).toBeLessThanOrEqual(150)
        for (const b of names)
          if (a !== b)
            expect(
              a.x < b.x + b.w &&
                b.x < a.x + a.w &&
                a.y < b.y + b.h &&
                b.y < a.y + a.h
            ).toBe(false)
      }
    }
    expect(l.names(1, 0, 30, 60).map((n) => n.event)).toContain(9)
  })

  it('has the values of the event picked under its name, and no other', () => {
    const l = line(20, 1400)
    const at = (picked?: number) =>
      new Map(l.names(4, 0, 9, 400, picked).map((n) => [n.event, n]))
    const [plain, picked] = [at(), at(2)]
    // a line for each of its two values
    expect(picked.get(2)!.h).toBe(plain.get(2)!.h + 32)
    for (const [i, n] of picked) if (i !== 2) expect(n.h).toBe(plain.get(i)!.h)
    expect(l.height).toBeGreaterThanOrEqual(picked.get(2)!.h)
    // more of them than there is room for are scrolled
    expect(l.names(4, 0, 9, 40, 2).map((n) => [n.event, n.h])).toEqual([
      [2, 40],
    ])
  })

  it('has a mark in front of the line of each name, clear of the names', () => {
    const l = line(20)
    const names = l.names(3, 0, 30, 200, 9)
    for (const a of names) {
      expect(a.mark + LINE.MARK).toBeLessThan(a.at)
      for (const b of names)
        if (a !== b && b.y < a.y + a.h && a.y + a.h - 20 < b.y + b.h)
          expect(b.x < a.mark + LINE.MARK && a.mark < b.x + b.w).toBe(false)
    }
  })

  it('keeps the one name in view when its event is scrolled away', () => {
    const l = line(20)
    const n = l.name(0, 8, 3000, 100)
    expect(n.at).toBeLessThan(3000)
    expect(n.x).toBe(3024)
    expect(n.mark).toBeGreaterThanOrEqual(3000)
  })

  it('marks the clock at steps that leave room for their text', () => {
    const l = line(20)
    for (const zoom of [l.minZoom, 1, 5, 40]) {
      const at = l.ticks(zoom, 0).map((k) => l.x(k.v, zoom))
      expect(at.length).toBeGreaterThan(0)
      for (let i = 1; i < at.length; i++)
        expect(at[i]! - at[i - 1]!).toBeGreaterThanOrEqual(71.9)
    }
  })
})
