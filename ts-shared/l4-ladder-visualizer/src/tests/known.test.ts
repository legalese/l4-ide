/**
 * Of which contracts the view says what follows from answers given by hand. Each contract that is
 * not known here is one where the view said something else than `l4 run` before it kept to this.
 */
import { render } from 'svelte/server'
import { describe, expect, it } from 'vitest'
import type { DutyModal, DutyNode, DutyTree } from 'jl4-client-rpc'
import {
  answer,
  answerBox,
  decide,
  goRound,
  NONE,
  placesOf,
  sideOf,
  type Answers,
} from '../lib/duties/decide.js'
import { paint } from '../lib/duties/duty-layout.js'
import { dutiesOf } from '../lib/duties/duty-model.js'
import DutyView from '../lib/duties/duty-view.svelte'
import { knownByHand, notKnown } from '../lib/duties/known.js'

let ids = 0
type Duty = Extract<DutyNode, { kind: 'duty' }>
type Within = number | string | null
/** `PARTY who MUST act WITHIN within`, with the other parts in `more`. */
const duty = (
  who: string,
  modal: DutyModal,
  action: string,
  within: Within,
  more: Partial<Duty> = {}
): Duty => ({
  kind: 'duty',
  id: ids++,
  site: ids,
  line: 1,
  file: null,
  party: who,
  modal,
  action,
  inputs: [],
  provided: null,
  within: within === null ? null : `${within}`,
  ladder: null,
  hence: null,
  lest: null,
  ...more,
})
const group = (kind: 'all' | 'any', ...parts: DutyNode[]): DutyNode => ({
  kind,
  id: ids++,
  parts,
})
const rand = (...parts: DutyNode[]) => group('all', ...parts)
const ror = (...parts: DutyNode[]) => group('any', ...parts)
const fulfilled = (): DutyNode => ({ kind: 'fulfilled', id: ids++ })
const breach = (by: string | null = null): DutyNode => ({
  kind: 'breach',
  id: ids++,
  by,
  because: null,
})
const other = (text: string): DutyNode => ({ kind: 'other', id: ids++, text })
const cases = (
  of: string | null,
  ...lanes: [string | null, DutyNode][]
): DutyNode => ({
  kind: 'cases',
  id: ids++,
  of,
  lanes: lanes.map(([condition, body]) => ({
    keyword: condition === null ? 'ELSE' : of === null ? 'IF' : 'WHEN',
    condition,
    ladder: null,
    body,
  })),
})
const call = (body: DutyNode | null, ...args: string[]): DutyNode => ({
  kind: 'call',
  id: ids++,
  rule: 0,
  name: 'r',
  args,
  body,
})
const again = (...args: string[]): DutyNode => ({
  kind: 'again',
  id: ids++,
  rule: 0,
  name: 'r',
  args,
})

const why = (root: DutyNode) => {
  const known = knownByHand(root)
  return known === 'known' ? known : known.why
}

/** Every answer to each duty, one after another, and what the view then says. */
function saidAfterEach(root: DutyNode) {
  const t = placesOf(root)
  const out = []
  let a: Answers = NONE
  for (const d of dutiesOf(root))
    for (const did of [true, false]) {
      a = answer(t, a, d.id, sideOf(d, did))
      const now = decide(t, a, d.id)
      const { due, marks } = now.picture
      out.push([now.as, due.size, marks.size, now.again.size])
    }
  return out
}

const side = /owed side by side \(RAND\)/
const either = /alternatives \(ROR\)/
const conditions = /more than one condition/
const pay = (more: Partial<Duty> = {}) =>
  duty('Ann', 'MUST', 'pay', 5, { inputs: ['a'], ...more })

const NOT_KNOWN: [string, () => DutyNode, RegExp][] = [
  [
    'a rule that starts again beside a duty that is still owed',
    () =>
      cases(
        null,
        ['n AT LEAST 3', fulfilled()],
        [
          null,
          rand(
            duty('Ann', 'MUST', 'pay', 30),
            duty('Bob', 'MUST', 'd2', 5, { hence: again('n PLUS 1') })
          ),
        ]
      ),
    side,
  ],
  [
    'a LEST of a duty with no WITHIN',
    () =>
      duty('Ann', 'MUST', 'd1', null, { lest: duty('Bob', 'MUST', 'd2', 5) }),
    /“Ann MUST d1” has no WITHIN/,
  ],
  [
    'a HENCE of a MUST NOT with no WITHIN',
    () => duty('Ann', 'MUST NOT', 'd1', null, { hence: fulfilled() }),
    /“Ann MUST NOT d1” has no WITHIN/,
  ],
  [
    'one deed that one duty asks for and another forbids',
    () => rand(duty('Ann', 'MUST', 'd1', 5), duty('Ann', 'MUST NOT', 'd1', 10)),
    side,
  ],
  [
    'one deed that two duties ask for',
    () => rand(duty('Ann', 'MUST', 'd1', 5), duty('Ann', 'MUST', 'd1', 10)),
    side,
  ],
  [
    'a MAY that lapses while the other way is waited for',
    () => ror(duty('Ann', 'MAY', 'd1', 5), duty('Bob', 'MUST', 'd2', 10)),
    either,
  ],
  [
    'a duty whose time is over with that of the other way',
    () => ror(duty('Ann', 'MUST', 'd1', 5), duty('Bob', 'MUST', 'd2', 10)),
    either,
  ],
  [
    'a duty that has no time left once it starts',
    () =>
      duty('Ann', 'MUST', 'd1', 5, {
        lest: cases(
          null,
          ['b', fulfilled()],
          [null, duty('Bob', 'MUST', 'd2', 0)]
        ),
      }),
    /“Bob MUST d2” has no time left \(WITHIN 0\)/,
  ],
  [
    'a rule that starts again with no time left',
    () => call(duty('Ann', 'MAY', 'd1', 0, { lest: again() })),
    /no time left/,
  ],
  [
    'a deadline that may have passed before the duty starts',
    () =>
      duty('Ann', 'MUST', 'd1', 5, {
        hence: duty('Bob', 'MUST', 'd2', '`days left`'),
      }),
    /“WITHIN days left” is not written out as a number/,
  ],
  [
    'the same condition asked twice',
    () =>
      cases(
        null,
        ['b1', cases(null, ['b1', fulfilled()], [null, breach('Ann')])],
        [null, fulfilled()]
      ),
    conditions,
  ],
  [
    'a PROVIDED that a condition after it repeats',
    () =>
      pay({
        provided: 'a AT LEAST 3',
        hence: cases(null, ['a AT LEAST 3', fulfilled()], [null, breach()]),
      }),
    conditions,
  ],
  [
    'an IF after another',
    () =>
      cases(
        null,
        ['n AT LEAST 3', fulfilled()],
        ['n AT LEAST 5', breach()],
        [null, fulfilled()]
      ),
    conditions,
  ],
  [
    'a WHEN that the one before it may cover',
    () => cases('x', ['JUST y', fulfilled()], ['JUST 3', breach()]),
    conditions,
  ],
  [
    'a REFUSE beside a duty',
    () => rand(other('REFUSE "no"'), duty('Ann', 'MUST', 'd1', 5)),
    side,
  ],
  [
    'a REFUSE that the contract comes to',
    () => duty('Ann', 'MUST', 'd1', 5, { hence: other('REFUSE "no"') }),
    /has a REFUSE/,
  ],
  [
    'a REFUSE in a PROVIDED',
    () => pay({ provided: 'REFUSE "no"' }),
    /has a REFUSE/,
  ],
  [
    'a contract that the rule is given',
    () => duty('Ann', 'MUST', 'd1', 5, { hence: other('k') }),
    /does not show what “k” is/,
  ],
  ['a call that is not written out', () => call(null), /too large/],
]

describe('a contract of which it is not known what follows', () => {
  for (const [what, contract, reason] of NOT_KNOWN)
    it(`says so, and nothing of its duties: ${what}`, () => {
      const root = contract()
      expect(why(root)).toMatch(reason)
      for (const said of saidAfterEach(root))
        expect(said).toEqual(['open', 0, 0, 0])
    })

  it('still takes answers to its conditions, and lights no end', () => {
    const inner = cases(null, ['c', fulfilled()], [null, breach()])
    const first = duty('Ann', 'MUST', 'd1', 5, { hence: inner })
    const root = cases(
      null,
      ['b', fulfilled()],
      [null, rand(first, duty('Bob', 'MUST', 'd2', 5))]
    )
    const t = placesOf(root)
    const yes = answerBox(t, NONE, { id: root.id, lane: 0 }, 'b', true)
    const one = decide(t, yes, root.id)
    expect(one.as).toBe('open')
    expect(one.picture.lanes).toEqual(new Map([[root.id, 0]]))
    expect(paint(root, one.picture).shut).toEqual(new Set([`${root.id}/1`]))
    expect(paint(root, one.picture).reached.size).toBe(0)
    // one behind a duty: the cases that lead there are taken, and the duty is not done
    const c = answerBox(t, NONE, { id: inner.id, lane: 0 }, 'c', false)
    const two = decide(t, c, inner.id)
    expect(two.picture.lanes).toEqual(
      new Map([
        [root.id, 1],
        [inner.id, 1],
      ])
    )
    expect(two.picture.marks.size + two.picture.due.size).toBe(0)
    const painted = paint(root, two.picture)
    expect(painted.at.has(inner.id)).toBe(true)
    expect(painted.reached.size).toBe(0)
  })
})

describe('a contract of which it is known', () => {
  it('has one duty at a time, and one condition on a way', () => {
    const known: DutyNode[] = [
      fulfilled(),
      duty('Ann', 'MUST', 'd1', null),
      duty('Ann', 'MAY', 'd1', 0, { hence: duty('Bob', 'MUST', 'd2', 0) }),
      duty('Ann', 'MUST NOT', 'd1', null, {
        lest: duty('Ann', 'MUST', 'd2', 7.5),
      }),
      // a No does not go by the PROVIDED
      pay({
        provided: 'a AT LEAST 3',
        lest: cases(null, ['late', breach('Ann')], [null, fulfilled()]),
      }),
      cases(
        'the colour',
        ['Red', fulfilled()],
        ['`dark blue`', duty('Ann', 'DO', 'd1', 3)],
        [null, breach()]
      ),
    ]
    for (const root of known) expect(why(root)).toBe('known')
  })

  it('may start a rule again: each round asks afresh', () => {
    const next = again('n PLUS 1')
    const d = duty('Ann', 'MUST', 'd1', 5, { lest: next })
    const ask = cases(null, ['n AT LEAST 3', fulfilled()], [null, d])
    const root = call(ask, '0')
    expect(why(root)).toBe('known')
    const t = placesOf(root)
    const no = answer(t, NONE, d.id, 'lest')
    expect(decide(t, no).again).toEqual(new Set([next.id]))
    const round = goRound(t, no, next.id)
    expect(decide(t, round)).toMatchObject({ as: 'open' })
    expect(decide(t, answer(t, round, ask.id, 0)).as).toBe('fulfilled')
  })

  it('does not say who is in breach: a LEST BREACH, or a party that the rule is given', () => {
    for (const d of [
      duty('Ann', 'MUST', 'd1', 5, { lest: breach() }),
      duty('who', 'MUST', 'd1', 5),
    ]) {
      const t = placesOf(d)
      const { as, ...rest } = decide(t, answer(t, NONE, d.id, 'lest'))
      expect(as).toBe('breached')
      expect(Object.keys(rest).sort()).toEqual(['again', 'picture'])
    }
  })
})

describe('the tab', () => {
  const body = (root: DutyNode, run: DutyTree['run'] = null) =>
    render(DutyView, {
      props: {
        uri: 'file:///lease.l4',
        file: 'lease.l4',
        tree: {
          rule: 'r',
          title: 'r MEANS',
          line: 1,
          file: null,
          clock: { kind: 'number', zone: null },
          root,
          traces: [],
          run,
        },
      },
    }).body
  const two = rand(duty('Ann', 'MUST', 'd1', 5), duty('Bob', 'MUST', 'd2', 5))

  it('says in one sentence why, and what to do', () => {
    const reason = why(two)
    expect(notKnown(reason)).toBe(
      'What follows when a duty is done or missed is not shown here, because this contract has duties that are owed side by side (RAND), and one act or one deadline can settle more than one of them; to see what happens with given events, write a #TRACE in the file.'
    )
    expect(body(two)).toContain(notKnown(reason))
  })

  it('does not say it of a contract that is known, nor over a #TRACE', () => {
    const not = 'is not shown here'
    expect(body(duty('Ann', 'MUST', 'd1', 5))).not.toContain(not)
    const run = {
      index: 0,
      line: 9,
      stages: [],
      left: 0,
      failed: null,
      more: false,
    }
    expect(body(two, run)).not.toContain(not)
  })
})
