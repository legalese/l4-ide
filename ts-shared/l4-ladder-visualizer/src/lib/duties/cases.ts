/**
 * The cases of an IF, a BRANCH or a CONSIDER, one after another: the condition of each is drawn
 * in boxes, as on the decision graph, each of which holds or does not (a WHEN is one box), and
 * the first case whose condition holds is the one taken. What is known of the boxes says which
 * case that is; and where the case is known first (the run says it, or the reader went on in
 * it), it says what it can of the boxes.
 *
 * A box goes by what it says: in the conditions of one IF, the same words are the same question.
 *
 * Pure: no DOM, no runes.
 */
import {
  considerOutcome,
  fromVizFunDecl,
  nodeValues,
  type FunDecl,
  type IRExpr,
  type NodeId,
  type UBoolValue,
} from '@repo/ladder-core'
import type { DutyNode } from 'jl4-client-rpc'
import { forDisplay } from '../model/ladder-model.js'

export type Cases = Extract<DutyNode, { kind: 'cases' }>

/** What is known of the boxes of some cases, by what they say. */
export type Boxes = ReadonlyMap<string, boolean>
const NONE: Boxes = new Map()

/** An IF's condition, or a WHEN's pattern, as it is drawn. */
export interface Guard {
  readonly fn: FunDecl
  /** What each of its boxes says. */
  readonly says: ReadonlyMap<NodeId, string>
}

const partsOf = (e: IRExpr): readonly IRExpr[] =>
  e.$type === 'And' || e.$type === 'Or'
    ? e.args.filter((a) => a.$type !== 'InertE')
    : e.$type === 'Not'
      ? [e.negand]
      : e.$type === 'Implies'
        ? [e.scope, e.requirement]
        : []

export const isBox = (e: IRExpr) => e.$type === 'UBoolVar' || e.$type === 'App'

function guardOf(lane: Cases['lanes'][number]): Guard {
  const drawn = lane.ladder && forDisplay(fromVizFunDecl(lane.ladder).fn)
  // what depends on a CONSIDER of its own changes its size with what is known, and a leaf that
  // evaluation stops at (a REFUSE, a case that a CONSIDER has no branch for) takes no answer: a
  // condition with either is one box
  const fixed =
    drawn && !/"(consider|refuses)":/.test(JSON.stringify(drawn.body))
  const fn: FunDecl = fixed
    ? drawn
    : forDisplay({
        id: 0,
        name: '',
        params: [],
        body: { $type: 'App', id: 1, label: lane.condition ?? '' },
      })
  const says = new Map<NodeId, string>()
  const go = (e: IRExpr): void => {
    if (isBox(e) && 'label' in e) says.set(e.id, e.label ?? '')
    partsOf(e).forEach(go)
  }
  go(fn.body)
  return { fn, says }
}

const known = new WeakMap<Cases, readonly (Guard | null)[]>()

/** What each case goes by: none for an ELSE or an OTHERWISE. */
export function guardsOf(n: Cases): readonly (Guard | null)[] {
  let out = known.get(n)
  if (!out) {
    out = n.lanes.map((l) => (l.condition !== null ? guardOf(l) : null))
    known.set(n, out)
  }
  return out
}

/** What a condition's boxes, and all they are in, come to. */
export function valuesOf(g: Guard, boxes: Boxes): Map<NodeId, UBoolValue> {
  const at = new Map<NodeId, UBoolValue>()
  for (const [id, says] of g.says) {
    const v = boxes.get(says)
    if (v !== undefined) at.set(id, v ? 'TrueV' : 'FalseV')
  }
  return nodeValues(g.fn.body, at)
}

/** Whether each case is the one taken, as far as the boxes say. */
function takenBy(n: Cases, boxes: Boxes): readonly UBoolValue[] {
  const holds = guardsOf(n).map((g) =>
    g ? (valuesOf(g, boxes).get(g.fn.body.id) ?? 'UnknownV') : 'TrueV'
  )
  return considerOutcome('condition', holds, holds).taken
}

/** The case that the boxes say is taken. */
export function laneBy(n: Cases, boxes: Boxes = NONE): number | undefined {
  const i = takenBy(n, boxes).indexOf('TrueV')
  return i < 0 ? undefined : i
}

/** The cases that are not taken, by the one that is or by what the boxes say. */
export function shutOf(
  n: Cases,
  lane: number | undefined,
  boxes: Boxes = NONE
): ReadonlySet<number> {
  const out = new Set<number>()
  const taken = takenBy(n, boxes)
  n.lanes.forEach((_, i) => {
    if (lane === undefined ? taken[i] === 'FalseV' : i !== lane) out.add(i)
  })
  return out
}

/** The boxes, with what follows for the others from what these conditions come to. Nothing when
 *  that cannot be with what is known. */
function following(
  n: Cases,
  holds: (lane: number) => boolean | undefined,
  boxes: Boxes
): Boxes | undefined {
  const out = new Map(boxes)
  let fits = true
  let more = true
  const read = (e: IRExpr, g: Guard): UBoolValue =>
    valuesOf({ fn: { ...g.fn, body: e }, says: g.says }, out).get(e.id) ??
    'UnknownV'
  /** `e` comes to `to`. */
  const must = (e: IRExpr, to: boolean, g: Guard): void => {
    const is = read(e, g)
    if (is !== 'UnknownV') {
      if ((is === 'TrueV') !== to) fits = false
      return
    }
    const says = g.says.get(e.id)
    if (says !== undefined) {
      out.set(says, to)
      more = true
      return
    }
    const parts = partsOf(e)
    switch (e.$type) {
      case 'Not':
        return must(e.negand, !to, g)
      case 'And':
      case 'Or': {
        // all of them do, or the only one left does
        const all = (e.$type === 'And') === to
        const open = all
          ? parts
          : parts.filter((p) => read(p, g) === 'UnknownV')
        if (all || open.length === 1) open.forEach((p) => must(p, to, g))
        return
      }
      case 'Implies':
        if (!to) {
          must(e.scope, true, g)
          must(e.requirement, false, g)
        } else if (read(e.scope, g) === 'TrueV') must(e.requirement, true, g)
        else if (read(e.requirement, g) === 'FalseV') must(e.scope, false, g)
        return
    }
  }
  while (more && fits) {
    more = false
    guardsOf(n).forEach((g, i) => {
      const to = holds(i)
      if (g && to !== undefined) must(g.fn.body, to, g)
    })
  }
  return fits ? out : undefined
}

/** The boxes as this case is taken: its condition holds, and those before it do not. */
export const withLane = (n: Cases, lane: number, boxes: Boxes = NONE) =>
  following(n, (i) => (i > lane ? undefined : i === lane), boxes)

/** The boxes as the contract came to this case: those before it do not hold. */
export const cameAs = (n: Cases, lane: number, boxes: Boxes = NONE) =>
  following(n, (i) => (i < lane ? false : undefined), boxes)

/** What a run says of the boxes: for each case, by the boxes' ids. */
export function boxesIn(
  n: Cases,
  tests: readonly Record<string, boolean>[] | undefined
): Boxes {
  const out = new Map<string, boolean>()
  guardsOf(n).forEach((g, i) => {
    for (const [id, v] of Object.entries(tests?.[i] ?? {})) {
      const says = g?.says.get(Number(id))
      if (says !== undefined) out.set(says, v)
    }
  })
  return out
}
