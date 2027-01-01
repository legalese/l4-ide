/**
 * A contract gone through by hand: the reader says of a duty that the party did it, or that
 * they did not, and of an IF, a BRANCH or a CONSIDER which case holds, and the tree shows
 * where that leads. No clock and no events: a `#TRACE` has those, and is the evaluator's.
 *
 * What follows is L4's: a MUST, a MAY or a DO that is done goes on with its HENCE and one that
 * is not with its LEST, a MUST NOT the other way round; without them it is FULFILLED, or a
 * BREACH by the party unless it was a MAY. A RAND is breached as soon as one part is, and
 * fulfilled when all are; a ROR is fulfilled as soon as one part is, and breached when all are.
 *
 * A rule that starts again is where the contract then is. Going round it forgets the answers
 * in it.
 *
 * Pure: no DOM, no runes.
 */
import type { DutyNode } from 'jl4-client-rpc'
import {
  childrenOf,
  type Mark,
  type NodeOf,
  type Picture,
} from './duty-model.js'

type Duty = NodeOf<'duty'>
export type Side = 'hence' | 'lest'

/** What the reader said, by node of the tree. An answer to a duty that the contract does not
 *  come to is kept, for when it does. */
export interface Answers {
  readonly sides: ReadonlyMap<number, Side>
  readonly lanes: ReadonlyMap<number, number>
}
export const NONE: Answers = { sides: new Map(), lanes: new Map() }
export const isNone = (a: Answers) => !a.sides.size && !a.lanes.size

/** Where a duty goes on when the party did it (`true`), or did not. */
export const sideOf = (d: Duty, did: boolean): Side =>
  did === (d.modal !== 'MUST NOT') ? 'hence' : 'lest'

/** Without a WITHIN there is no time by which it was not done. */
export const canPass = (d: Duty) => d.within !== null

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
  return { root, nodes, at }
}

/** `a` with this answer to a duty (a side) or to cases (a lane), or without one (`null`). What
 *  has to have happened for the contract to be there is then the answer to what leads to it. */
export function answer(
  t: Places,
  a: Answers,
  id: number,
  to: Side | number | null
): Answers {
  const sides = new Map(a.sides)
  const lanes = new Map(a.lanes)
  const set = (id: number, to: Side | number) =>
    typeof to === 'number' ? lanes.set(id, to) : sides.set(id, to)
  if (to === null) {
    sides.delete(id)
    lanes.delete(id)
  } else {
    for (const s of t.at.get(id)?.way ?? []) set(s.id, s.to)
    set(id, to)
  }
  return { sides, lanes }
}

/** `a` as the rule starts again here: without the answers in that rule. */
export function goRound(t: Places, a: Answers, id: number): Answers {
  const n = t.nodes.get(id)
  if (n?.kind !== 'again') return a
  const call = t.at.get(id)!.calls.findLast((c) => c.rule === n.rule)
  const sides = new Map(a.sides)
  const lanes = new Map(a.lanes)
  const forget = (n: DutyNode): void => {
    sides.delete(n.id)
    lanes.delete(n.id)
    childrenOf(n).forEach(forget)
  }
  forget(call ?? t.root)
  return { sides, lanes }
}

/** The answers after an edit: those to what still stands where it stood, and says the same. */
export function carried(from: Places, a: Answers, to: Places): Answers {
  if (isNone(a) || from === to) return a
  const says = (n: DutyNode | undefined) =>
    n?.kind === 'duty'
      ? `${n.party} ${n.modal} ${n.action}`
      : n?.kind === 'cases'
        ? n.lanes.map((l) => `${l.keyword} ${l.condition}`).join('\n')
        : undefined
  const now = new Map([...to.at].map(([id, p]) => [p.key, id]))
  const move = <T>(m: ReadonlyMap<number, T>): Map<number, T> => {
    const out = new Map<number, T>()
    for (const [id, v] of m) {
      const next = now.get(from.at.get(id)?.key ?? '-')
      const was = says(from.nodes.get(id))
      if (
        next !== undefined &&
        was !== undefined &&
        says(to.nodes.get(next)) === was
      )
        out.set(next, v)
    }
    return out
  }
  return { sides: move(a.sides), lanes: move(a.lanes) }
}

/** Where a contract, or a part of one, stands. */
export interface Standing {
  readonly as: 'open' | 'fulfilled' | 'breached'
  readonly by?: string | null
  readonly because?: string | null
}

export interface Decided extends Standing {
  readonly picture: Picture
  /** The calls that start a rule again, where the contract now is. */
  readonly again: ReadonlySet<number>
}

/** What the answers lead to. `last`: what was answered last, to say what the picture is about. */
export function decide(t: Places, a: Answers, last?: number): Decided {
  const marks = new Map<number, Mark>()
  const lanes = new Map<number, number>()
  const again = new Set<number>()

  /** Where it stands, and the duties owed in it: none once it is settled. */
  type At = Standing & { readonly owed: readonly number[] }
  const settled = (s: Standing): At => ({ ...s, owed: [] })
  const open = (owed: readonly number[]): At => ({ as: 'open', owed })

  const go = (n: DutyNode): At => {
    switch (n.kind) {
      case 'fulfilled':
        return settled({ as: 'fulfilled' })
      case 'breach':
        return settled({ as: 'breached', by: n.by, because: n.because })
      case 'duty': {
        const side = a.sides.get(n.id)
        if (!side) return open([n.id])
        const next = n[side]
        const well = side === 'hence' || n.modal === 'MAY'
        marks.set(n.id, {
          as:
            side === 'hence' ? 'done' : n.modal === 'MAY' ? 'lapsed' : 'missed',
          passed: false,
          to: next || well ? side : 'breach',
        })
        if (next) return go(next)
        return settled(
          well ? { as: 'fulfilled' } : { as: 'breached', by: n.party }
        )
      }
      case 'all': {
        const parts = n.parts.map(go)
        const lost = parts.find((p) => p.as === 'breached')
        if (lost) return settled(lost)
        return parts.every((p) => p.as === 'fulfilled')
          ? settled({ as: 'fulfilled' })
          : open(parts.flatMap((p) => p.owed))
      }
      case 'any': {
        const parts = n.parts.map(go)
        if (parts.some((p) => p.as === 'fulfilled'))
          return settled({ as: 'fulfilled' })
        return parts.length && parts.every((p) => p.as === 'breached')
          ? settled(parts.at(-1)!)
          : open(parts.flatMap((p) => p.owed))
      }
      case 'cases': {
        const lane = a.lanes.get(n.id)
        const body = lane === undefined ? undefined : n.lanes[lane]?.body
        if (!body) return open([])
        lanes.set(n.id, lane!)
        return go(body)
      }
      case 'call':
        return n.body ? go(n.body) : open([])
      case 'again':
        again.add(n.id)
        return open([])
      default:
        return open([])
    }
  }
  const { owed, ...standing } = go(t.root)

  /** What a contract that goes on here comes to first. */
  const first = (n: DutyNode | null | undefined): number[] => {
    if (!n) return []
    if (n.kind === 'all' || n.kind === 'any' || n.kind === 'cases')
      return childrenOf(n).flatMap(first)
    return n.kind === 'call' && n.body ? first(n.body) : [n.id]
  }
  const from = last === undefined ? undefined : t.nodes.get(last)
  const side = from && a.sides.get(from.id)
  const lane = from && a.lanes.get(from.id)
  const about =
    from?.kind === 'duty' && side
      ? first(from[side])
      : from?.kind === 'cases' && lane !== undefined
        ? first(from.lanes[lane]?.body)
        : []
  return {
    ...standing,
    picture: {
      due: new Map(owed.map((id) => [id, null])),
      marks,
      tests: new Map(),
      lanes,
      about: about.length || !from ? about : [from.id],
      loose: [],
      ends: new Set(),
    },
    again,
  }
}
