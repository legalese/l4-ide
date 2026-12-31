/** Going through a duty tree by hand: what an answer leads to is what L4 says it does. */
import { describe, expect, it } from 'vitest'
import type { DutyModal, DutyNode } from 'jl4-client-rpc'
import {
  answer,
  carried,
  decide,
  goRound,
  NONE,
  placesOf,
  sideOf,
  type Answers,
} from '../lib/duties/decide.js'
import { paint } from '../lib/duties/duty-layout.js'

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
const all = (...parts: DutyNode[]): DutyNode => ({
  kind: 'all',
  id: ids++,
  parts,
})
const any = (...parts: DutyNode[]): DutyNode => ({
  kind: 'any',
  id: ids++,
  parts,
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
    const d = duty('pay')
    expect(after(d, [d, false])).toMatchObject({ by: 'Tenant' })
  })

  it('owes what follows, and says where a written end leaves it', () => {
    const second = duty('deliver', { lest: breach('it came late') })
    const first = duty('pay', { hence: second })
    expect(after(first).as).toBe('open')
    const one = after(first, [first, true])
    expect(owed(one)).toEqual([second.id])
    expect(one.picture.about).toEqual([second.id])
    expect(after(first, [first, true], [second, false])).toMatchObject({
      as: 'breached',
      by: 'Landlord',
      because: 'it came late',
    })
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

describe('RAND and ROR', () => {
  it('RAND: breached as soon as one is, fulfilled when all are', () => {
    const [a, b] = [duty('a'), duty('b')]
    const root = all(a, b)
    expect(after(root, [a, true]).as).toBe('open')
    expect(owed(after(root, [a, true]))).toEqual([b.id])
    expect(after(root, [a, true], [b, true]).as).toBe('fulfilled')
    const lost = after(root, [a, false])
    expect(lost.as).toBe('breached')
    expect(owed(lost)).toEqual([])
  })

  it('ROR: fulfilled as soon as one is, breached when all are', () => {
    const [a, b] = [duty('a'), duty('b')]
    const root = any(a, b)
    const won = after(root, [a, true])
    expect(won.as).toBe('fulfilled')
    expect(owed(won)).toEqual([])
    // the other one is out
    expect(paint(root, won.picture).off).toEqual(new Set([b.id]))
    expect(owed(after(root, [a, false]))).toEqual([b.id])
    expect(after(root, [a, false], [b, false]).as).toBe('breached')
  })

  it('ROR: an alternative that goes on leaves the other one owed', () => {
    const next = duty('next')
    const [a, b] = [duty('a', { hence: next }), duty('b')]
    expect(owed(after(any(a, b), [a, true]))).toEqual([next.id, b.id])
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
        { keyword: 'IF', condition: 'c', body: pay },
        { keyword: 'ELSE', condition: null, body: done },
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
    const other = duty('other')
    return { again, pay, done, cases, other, root: all(call, other) }
  }

  it('owes nothing of the cases until one is taken', () => {
    const { root, cases, pay, other } = loop()
    const t = placesOf(root)
    expect(owed(decide(t, NONE))).toEqual([other.id])
    expect(owed(decide(t, answer(t, NONE, cases.id, 0)))).toEqual([
      pay.id,
      other.id,
    ])
    const ended = decide(t, answer(t, NONE, cases.id, 1))
    expect(paint(root, ended.picture).shut).toEqual(new Set([`${cases.id}/0`]))
    // a duty in a case takes it
    expect(answer(t, NONE, pay.id, 'hence').lanes.get(cases.id)).toBe(0)
  })

  it('stops where the rule starts again, and goes round without the answers in it', () => {
    const { root, again, pay, cases, other } = loop()
    const t = placesOf(root)
    let a = answer(t, NONE, other.id, 'hence')
    a = answer(t, a, pay.id, 'hence')
    const d = decide(t, a, pay.id)
    expect(d.as).toBe('open')
    expect(d.again).toEqual(new Set([again.id]))
    expect(d.picture.about).toEqual([again.id])
    const next = goRound(t, a, again.id)
    expect(next.sides).toEqual(new Map([[other.id, 'hence']]))
    expect(next.lanes.has(cases.id)).toBe(false)
  })
})

describe('an edit of the rule', () => {
  it('keeps the answers to what still stands and says the same', () => {
    const rule = (second: string, extra: boolean) => {
      const b = duty(second)
      const a = duty('pay', { hence: b })
      return { a, b, root: all(a, ...(extra ? [duty('more')] : [])) }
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
})
