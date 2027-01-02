/**
 * A contract gone through by hand: the reader says of a duty that the party did it, or that
 * they did not, and of the boxes of an IF or a CONSIDER whether each holds, and the tree shows
 * where that leads. No clock and no events: a `#TRACE` has those, and is the evaluator's.
 *
 * That is said only of a contract of which it is known (`known.ts`): one in which one duty is
 * open at a time. What follows is then L4's: a MUST, a MAY or a DO that is done goes on with its
 * HENCE and one that is not with its LEST, a MUST NOT the other way round; without them it is
 * FULFILLED, or a BREACH unless it was a MAY. Who is in breach is not said: the tree has the
 * party as the rule writes it (`the tenant`), and `l4 run` names who that is.
 *
 * Of any other contract only the boxes can be answered, and nothing is said of its duties or of
 * where it stands.
 *
 * A rule that starts again is where the contract then is. Going round it forgets the answers
 * in it.
 *
 * Pure: no DOM, no runes.
 */
import type { DutyNode } from 'jl4-client-rpc'
import {
  cameAs,
  guardsOf,
  laneBy,
  valuesOf,
  withLane,
  type Boxes,
} from './cases.js'
import {
  childrenOf,
  type Mark,
  type NodeOf,
  type Picture,
} from './duty-model.js'
import { knownByHand, type Known } from './known.js'

type Duty = NodeOf<'duty'>
export type Side = 'hence' | 'lest'

/** What the reader said, by node of the tree. An answer to a duty that the contract does not
 *  come to is kept, for when it does. */
export interface Answers {
  readonly sides: ReadonlyMap<number, Side>
  /** The cases gone on in, where the boxes need not say so. */
  readonly lanes: ReadonlyMap<number, number>
  /** The boxes of each IF, BRANCH or CONSIDER. */
  readonly boxes: ReadonlyMap<number, Boxes>
}
export const NONE: Answers = {
  sides: new Map(),
  lanes: new Map(),
  boxes: new Map(),
}
export const isNone = (a: Answers) =>
  !a.sides.size && !a.lanes.size && !a.boxes.size

/** The case that the answers say is taken. */
const laneIn = (a: Answers, n: NodeOf<'cases'>) =>
  a.lanes.get(n.id) ?? laneBy(n, a.boxes.get(n.id))

/** Where a duty goes on when the party did it (`true`), or did not. */
export const sideOf = (d: Duty, did: boolean): Side =>
  did === (d.modal !== 'MUST NOT') ? 'hence' : 'lest'

/** Without a WITHIN there is no time by which it was not done. */
export const canPass = (d: Duty) => d.within !== null

const canBe = (d: Duty, side: Side) => side === sideOf(d, true) || canPass(d)

interface Place {
  /** Where it is in the tree, also after an edit elsewhere in it. */
  readonly key: string
  /** The duties and cases that lead to it, and the way each has to go. */
  readonly way: readonly { readonly id: number; readonly to: Side | number }[]
  /** The calls it is inside, the nearest last. */
  readonly calls: readonly NodeOf<'call'>[]
}

export interface Places {
  readonly root: DutyNode
  readonly nodes: ReadonlyMap<number, DutyNode>
  readonly at: ReadonlyMap<number, Place>
  /** Whether what follows from an answer to a duty is known; if not, duties have no answers. */
  readonly known: Known
}

export function placesOf(root: DutyNode): Places {
  const nodes = new Map<number, DutyNode>()
  const at = new Map<number, Place>()
  const go = (n: DutyNode | null, p: Place): void => {
    if (!n) return
    nodes.set(n.id, n)
    at.set(n.id, p)
    const step = (key: string, to?: Side | number): Place => ({
      ...p,
      key: `${p.key}/${key}`,
      way: to === undefined ? p.way : [...p.way, { id: n.id, to }],
    })
    switch (n.kind) {
      case 'duty':
        go(n.hence, step('hence', 'hence'))
        go(n.lest, step('lest', 'lest'))
        return
      case 'all':
      case 'any':
        return n.parts.forEach((c, i) => go(c, step(`${i}`)))
      case 'cases':
        return n.lanes.forEach((l, i) => go(l.body, step(`${i}`, i)))
      case 'call':
        return go(n.body, { ...step('call'), calls: [...p.calls, n] })
    }
  }
  go(root, { key: '', way: [], calls: [] })
  return { root, nodes, at, known: knownByHand(root) }
}

/** `a`, to be changed. */
const copied = (a: Answers) => ({
  sides: new Map(a.sides),
  lanes: new Map(a.lanes),
  boxes: new Map(a.boxes),
})

/** `a` with this answer to a duty (a side) or to cases (a lane), or without one (`null`). What
 *  has to have happened for the contract to be there is then the answer to what leads to it. A
 *  duty takes no answer where what follows from it is not known. */
export function answer(
  t: Places,
  a: Answers,
  id: number,
  to: Side | number | null
): Answers {
  const out = copied(a)
  const { sides, lanes, boxes } = out
  const set = (id: number, to: Side | number): void => {
    if (typeof to !== 'number') {
      if (t.known === 'known') sides.set(id, to)
      return
    }
    const n = t.nodes.get(id)
    if (n?.kind !== 'cases' || laneIn(out, n) === to) return
    lanes.set(id, to)
    // what was said of the boxes stays, if it can be so in this case
    if (!withLane(n, to, boxes.get(id))) boxes.delete(id)
  }
  if (to === null) {
    sides.delete(id)
    lanes.delete(id)
    boxes.delete(id)
  } else {
    for (const s of t.at.get(id)?.way ?? []) set(s.id, s.to)
    set(id, to)
  }
  return out
}

/** `a` with this said of a box of a case, or nothing (`null`). That the contract came to this
 *  case is then said too: the ones before it do not hold. The case that was gone on in stays,
 *  if it still can be the one. */
export function answerBox(
  t: Places,
  a: Answers,
  { id, lane }: { readonly id: number; readonly lane: number },
  says: string,
  holds: boolean | null
): Answers {
  const n = t.nodes.get(id)
  if (n?.kind !== 'cases') return a
  const from = t.at.get(id)!.way.at(-1)
  const out = copied(from ? answer(t, a, from.id, from.to) : a)
  const went = out.lanes.get(id)
  const was = out.boxes.get(id)
  if (holds === null) {
    // the others stay as they are seen, also those that only followed from the case
    const boxes = new Map(went === undefined ? was : withLane(n, went, was))
    boxes.delete(says)
    out.lanes.delete(id)
    if (boxes.size) out.boxes.set(id, boxes)
    else out.boxes.delete(id)
    return out
  }
  const guards = guardsOf(n)
  const said = new Map(was).set(says, holds)
  /** Without what was said of the cases before it, when that cannot be any more. */
  const afresh = () => {
    const before = new Set(
      guards.slice(0, lane).flatMap((g) => [...(g?.says.values() ?? [])])
    )
    before.delete(says)
    return cameAs(n, lane, new Map([...said].filter(([b]) => !before.has(b))))
  }
  const boxes = cameAs(n, lane, said) ?? afresh() ?? said
  out.boxes.set(id, boxes)
  if (went !== undefined && (went < lane || !withLane(n, went, boxes)))
    out.lanes.delete(id)
  // which box of a case before it does not hold may be open: that this one does is enough
  const g = guards[lane]
  if (
    g &&
    laneBy(n, boxes) === undefined &&
    valuesOf(g, boxes).get(g.fn.body.id) === 'TrueV'
  )
    out.lanes.set(id, lane)
  return out
}

/** `a` as the rule starts again here: without the answers in that rule. */
export function goRound(t: Places, a: Answers, id: number): Answers {
  const n = t.nodes.get(id)
  if (n?.kind !== 'again') return a
  const call = t.at.get(id)!.calls.findLast((c) => c.rule === n.rule)
  const out = copied(a)
  const forget = (n: DutyNode): void => {
    for (const of of [out.sides, out.lanes, out.boxes]) of.delete(n.id)
    childrenOf(n).forEach(forget)
  }
  forget(call ?? t.root)
  return out
}

/** The answers after an edit: those to what still stands where it stood, says the same, and can
 *  still be answered so. */
export function carried(from: Places, a: Answers, to: Places): Answers {
  if (isNone(a) || from === to) return a
  const says = (n: DutyNode | undefined) =>
    n?.kind === 'duty'
      ? `${n.party} ${n.modal} ${n.action}`
      : n?.kind === 'cases'
        ? [n.of, ...n.lanes.map((l) => `${l.keyword} ${l.condition}`)].join(
            '\n'
          )
        : undefined
  const now = new Map([...to.at].map(([id, p]) => [p.key, id]))
  /** `still`: the answer as it can be given to the node that is there now, if it can. */
  const move = <T>(
    m: ReadonlyMap<number, T>,
    still: (n: DutyNode, v: T) => T | undefined
  ): Map<number, T> => {
    const out = new Map<number, T>()
    for (const [id, v] of m) {
      const next = to.nodes.get(now.get(from.at.get(id)?.key ?? '-') ?? -1)
      const was = says(from.nodes.get(id))
      if (!next || was === undefined || says(next) !== was) continue
      const kept = still(next, v)
      if (kept !== undefined) out.set(next.id, kept)
    }
    return out
  }
  return {
    sides: move(a.sides, (n, side) =>
      to.known === 'known' && n.kind === 'duty' && canBe(n, side)
        ? side
        : undefined
    ),
    lanes: move(a.lanes, (_, lane) => lane),
    boxes: move(a.boxes, (n, boxes) => {
      if (n.kind !== 'cases') return undefined
      const has = new Set(
        guardsOf(n).flatMap((g) => [...(g?.says.values() ?? [])])
      )
      const kept = new Map([...boxes].filter(([b]) => has.has(b)))
      return kept.size ? kept : undefined
    }),
  }
}

export interface Decided {
  /** Where the contract stands: `open` also when that is not known. */
  readonly as: 'open' | 'fulfilled' | 'breached'
  readonly picture: Picture
  /** The calls that start a rule again, where the contract now is. */
  readonly again: ReadonlySet<number>
}

/** What the answers lead to. `last`: what was answered last, to say what the picture is about. */
export function decide(t: Places, a: Answers, last?: number): Decided {
  const known = t.known === 'known'
  const due = new Map<number, null>()
  const marks = new Map<number, Mark>()
  const lanes = new Map<number, number>()
  const boxes = new Map<number, Boxes>()
  const again = new Set<number>()

  /** The case that is taken, and what is then known of the boxes. */
  const taken = (n: NodeOf<'cases'>): DutyNode | undefined => {
    const lane = laneIn(a, n)
    const said = a.boxes.get(n.id)
    const body = lane === undefined ? undefined : n.lanes[lane]?.body
    if (body) {
      lanes.set(n.id, lane!)
      boxes.set(n.id, withLane(n, lane!, said) ?? new Map())
    } else if (said) boxes.set(n.id, said)
    return body
  }

  /** Goes the way that the answers say, and says where the contract then stands. */
  const go = (n: DutyNode): Decided['as'] => {
    switch (n.kind) {
      case 'fulfilled':
        return 'fulfilled'
      case 'breach':
        return 'breached'
      case 'duty': {
        const side = a.sides.get(n.id)
        if (!side) {
          due.set(n.id, null)
          return 'open'
        }
        const next = n[side]
        const well = side === 'hence' || n.modal === 'MAY'
        marks.set(n.id, {
          as:
            side === 'hence' ? 'done' : n.modal === 'MAY' ? 'lapsed' : 'missed',
          passed: false,
          to: next || well ? side : 'breach',
        })
        if (next) return go(next)
        return well ? 'fulfilled' : 'breached'
      }
      case 'cases': {
        const body = taken(n)
        return body ? go(body) : 'open'
      }
      case 'call':
        return n.body ? go(n.body) : 'open'
      case 'again':
        again.add(n.id)
        return 'open'
      // not in a contract of which this is known
      case 'all':
      case 'any':
      case 'other':
        return 'open'
      default:
        return n satisfies never
    }
  }
  /** What was said of the boxes, wherever they are. */
  const look = (n: DutyNode): void => {
    if (n.kind !== 'cases') return childrenOf(n).forEach(look)
    const body = taken(n)
    if (body) look(body)
  }
  let as: Decided['as'] = 'open'
  if (known) as = go(t.root)
  else look(t.root)

  /** What a contract that goes on here comes to first. */
  const first = (n: DutyNode | null | undefined): number[] => {
    if (!n) return []
    if (n.kind === 'all' || n.kind === 'any')
      return childrenOf(n).flatMap(first)
    if (n.kind === 'cases') {
      const lane = laneIn(a, n)
      return lane === undefined ? [n.id] : first(n.lanes[lane]?.body)
    }
    return n.kind === 'call' && n.body ? first(n.body) : [n.id]
  }
  const from = last === undefined ? undefined : t.nodes.get(last)
  const side = from && a.sides.get(from.id)
  const about =
    from?.kind === 'duty' && side
      ? first(from[side])
      : from?.kind === 'cases'
        ? first(from)
        : []
  return {
    as,
    picture: {
      due,
      marks,
      tests: new Map(),
      lanes,
      boxes,
      about: about.length || !from ? about : [from.id],
      loose: [],
      ends: new Set(),
      ...(known ? {} : { boxesOnly: true }),
    },
    again,
  }
}
