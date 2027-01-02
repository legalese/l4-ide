/**
 * A duty tree and its run, as the view reads them.
 *
 * The language server says what is owed at every stage, and what each obligation made of what
 * came between two stages, by where the obligation is written. Here that is followed through
 * the tree, so that each duty drawn knows what became of it: a rule drawn in several places
 * has its duties in each, and one that starts again (a call of a rule it is inside) starts
 * afresh.
 *
 * What is owed is the server's word, always. Following it only decides which of the drawn
 * duties to colour; an obligation with no place in the tree is owed all the same.
 *
 * Pure: no DOM, no runes.
 */
import type {
  DutyInput,
  DutyMove,
  DutyNode,
  DutyOwed,
  DutyOwing,
  DutyRun,
  DutyStage,
  DutyTree,
  DutyWay,
} from 'jl4-client-rpc'
import { displayLabel as plain } from '../model/ladder-model.js'
import { boxesIn, withLane, type Boxes } from './cases.js'

export type NodeOf<K extends DutyNode['kind']> = Extract<DutyNode, { kind: K }>

/** What became of a duty: done, missed (or done where it must not be), or let go. */
export interface Mark {
  readonly as: 'done' | 'missed' | 'lapsed'
  /** When, in a run: a duty that the reader decided has no time. */
  readonly at?: number
  /** By its deadline passing, not by an event. */
  readonly passed: boolean
  /** Where the contract went on from it. */
  readonly to: 'hence' | 'lest' | 'breach'
}

/** The tree at one stage. */
export interface Picture {
  /** The duties owed, each with its deadline; of several at one place, the earliest. */
  readonly due: ReadonlyMap<number, number | null>
  readonly marks: ReadonlyMap<number, Mark>
  /** What each box of a duty's PROVIDED came to when it was last put to an event. */
  readonly tests: ReadonlyMap<number, ReadonlyMap<number, boolean>>
  /** The lane that each IF, BRANCH or CONSIDER the contract came to went on in, when the
   *  duties owed say so. */
  readonly lanes: ReadonlyMap<number, number>
  /** What the boxes of an IF's conditions came to, of each that the contract came to. */
  readonly boxes: ReadonlyMap<number, Boxes>
  /** The duties this stage is about: those it opened, else those it met or put to the test. */
  readonly about: readonly number[]
  /** What is owed with no card that says so: a contract that is worked out, or not written out. */
  readonly loose: readonly DutyOwed[]
  /** The boxes that stand for such a contract, where this one went on. */
  readonly ends: ReadonlySet<number>
  /** Only boxes were answered, by hand: where the contract went is not known, nor how it ends. */
  readonly boxesOnly?: boolean
}

export interface Stage extends DutyStage {
  /** The event was taken by no duty, or by one that it breaks. */
  readonly against: boolean
  readonly picture: Picture
}

/** An event of the run, and the stage it starts. */
export interface EventAt {
  readonly stage: number
  readonly at: number
  readonly party: string | null
  readonly action: string
  readonly inputs: readonly DutyInput[]
  readonly against: boolean
}

export interface DutyModel {
  readonly tree: DutyTree
  readonly run: DutyRun | null
  readonly stages: readonly Stage[]
  readonly events: readonly EventAt[]
  /** Every deadline that is owed at some stage. */
  readonly dues: readonly number[]
}

/** What is owed, one by one, in order. */
export function owedOf(o: DutyOwing | null): DutyOwed[] {
  if (!o) return []
  if ('all' in o) return o.all.flatMap(owedOf)
  if ('any' in o) return o.any.flatMap(owedOf)
  return [o]
}

type Duty = NodeOf<'duty'>

interface Live {
  readonly duty: Duty
  /** No longer owed: an alternative that another one settled, which the evaluator may go on
   *  putting events to. */
  readonly over: boolean
}

/** What each call that starts a rule again starts: the nearest one of that rule it is inside,
 *  else the rule of the tree. */
export function roundsOf(root: DutyNode): ReadonlyMap<number, DutyNode> {
  const out = new Map<number, DutyNode>()
  const go = (
    n: DutyNode,
    inside: readonly { rule: number; body: DutyNode }[]
  ): void => {
    if (n.kind === 'again')
      out.set(n.id, inside.findLast((c) => c.rule === n.rule)?.body ?? root)
    const within =
      n.kind === 'call' && n.body
        ? [...inside, { rule: n.rule, body: n.body }]
        : inside
    childrenOf(n).forEach((c) => go(c, within))
  }
  go(root, [])
  return out
}

/** A box that stands for a contract the tree does not write out. */
export const isEnd = (n: DutyNode) =>
  n.kind === 'other' || (n.kind === 'call' && !n.body)

/** The way through one part of a RAND or a ROR, or on from the lane taken. */
const partOf = (way: DutyWay | undefined, i: number) =>
  Array.isArray(way) ? way[i] : undefined
const laneOf = (way: DutyWay | undefined) =>
  way && !Array.isArray(way) ? way : undefined

export function dutyModel(tree: DutyTree): DutyModel {
  const rounds = roundsOf(tree.root)

  /** Go to where a contract starts, by the way it goes as far as that is known, and through
   *  every case where it is not. A rule that starts again is then gone into only once: that it
   *  starts again at once in several cases would double the work with each round. */
  const enter = (
    n: DutyNode | null,
    way: DutyWay | undefined,
    at: (n: DutyNode) => void,
    been: ReadonlySet<DutyNode> = new Set()
  ): void => {
    if (!n) return
    at(n)
    switch (n.kind) {
      case 'all':
      case 'any':
        return n.parts.forEach((p, i) => enter(p, partOf(way, i), at, been))
      case 'cases': {
        const took = laneOf(way)
        const lane = took && n.lanes[took.lane]
        if (lane) return enter(lane.body, took.then, at, been)
        return n.lanes.forEach((l) => enter(l.body, undefined, at, been))
      }
      case 'call':
        return enter(n.body, way, at, been)
      case 'again': {
        const body = rounds.get(n.id)!
        if (way) return enter(body, way, at, been)
        return been.has(body)
          ? undefined
          : enter(body, undefined, at, new Set([...been, body]))
      }
    }
  }
  /** The duties a contract starts with. Which case of several holds, what is owed says where
   *  the way does not. */
  const starts = (n: DutyNode | null, way?: DutyWay): Duty[] => {
    const out: Duty[] = []
    enter(n, way, (n) => {
      if (n.kind === 'duty') out.push(n)
    })
    return out
  }

  /** Whether a contract that goes on here can come to a box that stands for one. */
  const reaches = (n: DutyNode): boolean => {
    let end = false
    enter(n, undefined, (n) => {
      if (isEnd(n)) end = true
    })
    return end
  }

  /** The parts of the tree that are gone through afresh when a contract goes on here: the rules
   *  that start again. */
  const afresh = (n: DutyNode | null, way?: DutyWay): DutyNode[] => {
    const out = new Set<DutyNode>()
    enter(n, way, (n) => {
      if (n.kind === 'again') out.add(rounds.get(n.id)!)
    })
    return [...out]
  }

  /** What there is to tell the case that holds by: the duties owed, those `done` with since, and
   *  whether something is owed that has no card. */
  interface Told {
    readonly due: Picture['due']
    readonly done: ReadonlySet<number>
    readonly loose: boolean
  }

  /** Which lanes a contract that goes on here takes: as its way says; else the one with a duty
   *  owed, or `done` with since, else the only one that has none. Where several could be the
   *  one, none is said to be. On the way it finds the `ends` that the contract came to. */
  const choose = (
    n: DutyNode | null,
    way: DutyWay | undefined,
    by: Told,
    lanes: Map<number, number>,
    boxes: Map<number, Boxes>,
    ends: Set<number>,
    been: ReadonlySet<DutyNode> = new Set()
  ): void => {
    if (!n) return
    if (isEnd(n)) ends.add(n.id)
    const on = (n: DutyNode, way?: DutyWay, went = been) =>
      choose(n, way, by, lanes, boxes, ends, went)
    switch (n.kind) {
      case 'all':
      case 'any':
        return n.parts.forEach((p, i) => on(p, partOf(way, i)))
      case 'call':
        return n.body ? on(n.body, way) : undefined
      case 'again': {
        const body = rounds.get(n.id)!
        if (way) return on(body, way)
        return been.has(body)
          ? undefined
          : on(body, undefined, new Set([...been, body]))
      }
      case 'cases': {
        lanes.delete(n.id)
        boxes.delete(n.id)
        const go = (i: number, said?: Boxes) => {
          lanes.set(n.id, i)
          boxes.set(n.id, withLane(n, i, said) ?? said ?? new Map())
        }
        const took = laneOf(way)
        if (took && n.lanes[took.lane]) {
          go(took.lane, boxesIn(n, took.tests))
          return on(n.lanes[took.lane]!.body, took.then)
        }
        const all = n.lanes.map((l, i) => {
          const duties = starts(l.body)
          return { i, duties, end: !duties.length && reaches(l.body) }
        })
        // the same duty may be how several start
        const sites = new Set(
          all.flatMap(({ duties }) =>
            duties
              .filter((d) => by.due.has(d.id) || by.done.has(d.id))
              .map((d) => d.site)
          )
        )
        let fit = all.filter((l) => l.duties.some((d) => sites.has(d.site)))
        if (!fit.length) {
          fit = all.filter((l) => !l.duties.length)
          const ended = fit.filter((l) => l.end === by.loose)
          if (ended.length) fit = ended
        }
        if (fit.length !== 1) return
        const { i } = fit[0]!
        go(i)
        return on(n.lanes[i]!.body)
      }
    }
  }

  const follow = (d: Duty, to: Mark['to']) =>
    to === 'hence' ? d.hence : to === 'lest' ? d.lest : null

  /** The duties of a ROR that one part has met, and of a RAND that one part has lost: none of
   *  them is owed any more, though the evaluator may go on about them. */
  const letGo = (
    marks: Picture['marks'],
    lanes: Picture['lanes']
  ): ReadonlySet<number> => {
    const out = new Set<number>()
    /** Whether it is fulfilled, or breached, by what became of its duties. */
    const over = (n: DutyNode | null): boolean | undefined => {
      if (!n) return undefined
      switch (n.kind) {
        case 'fulfilled':
          return true
        case 'breach':
          return false
        case 'duty': {
          const to = marks.get(n.id)?.to
          if (!to) return undefined
          return follow(n, to) ? over(follow(n, to)) : to !== 'breach'
        }
        case 'all':
        case 'any': {
          const parts = n.parts.map(over)
          const one = n.kind === 'any'
          if (parts.includes(one)) {
            for (const d of dutiesOf(n)) out.add(d.id)
            return one
          }
          return parts.every((p) => p === !one) ? !one : undefined
        }
        case 'cases':
          return over(n.lanes[lanes.get(n.id) ?? -1]?.body ?? null)
        case 'call':
          return over(n.body)
        default:
          return undefined
      }
    }
    over(tree.root)
    return out
  }

  interface State extends Picture {
    readonly live: readonly Live[]
  }

  /** Where the contract went on, and the duties done with after that: the one that led there is
   *  not among them, though a rule that starts again may start with it. */
  interface Entry {
    readonly at: DutyNode | null
    readonly way: DutyWay | undefined
    readonly done: Set<number>
  }

  /** Keep of the duties followed those that are owed, matched in order. */
  const settle = (
    live: readonly Live[],
    marks: Map<number, Mark>,
    tests: Map<number, ReadonlyMap<number, boolean>>,
    lanes: Map<number, number>,
    boxes: Map<number, Boxes>,
    entered: readonly Entry[],
    touched: readonly number[],
    opened: ReadonlySet<number>,
    ends: Set<number>,
    s: DutyStage
  ): State => {
    const owed = owedOf(s.owing)
    const gone = letGo(marks, lanes)
    const due = new Map<number, number | null>()
    const kept = new Set<number>()
    const left: DutyOwed[] = []
    let from = 0
    for (const o of owed) {
      const fits = (l: Live, i: number) =>
        !kept.has(i) &&
        !l.over &&
        !gone.has(l.duty.id) &&
        l.duty.site === o.site
      let i = live.findIndex((l, j) => j >= from && fits(l, j))
      if (i < 0) i = live.findIndex(fits)
      if (i < 0) {
        left.push(o)
        continue
      }
      kept.add(i)
      from = i + 1
      const id = live[i]!.duty.id
      const had = due.get(id)
      due.set(id, had == null ? o.due : Math.min(had, o.due ?? had))
    }
    // one card may stand for several, when the evaluator still has the round before
    const lit = new Set([...kept].map((i) => live[i]!.duty.site))
    const loose = left.filter((o) => !lit.has(o.site))
    // what is no longer owed is followed on, unless it only could have been
    const next = live
      .map((l, i) => (kept.has(i) ? l : { ...l, over: true }))
      .filter((l) => due.has(l.duty.id) || !opened.has(l.duty.id))
    const now = [...opened].filter((id) => due.has(id))
    for (const { at, way, done } of entered)
      choose(
        at,
        way,
        { due, done, loose: loose.length > 0 },
        lanes,
        boxes,
        ends
      )
    return {
      live: next,
      due,
      marks,
      tests,
      lanes,
      boxes,
      about: now.length
        ? now
        : loose.length
          ? [...ends]
          : touched.length
            ? touched
            : [...due.keys()],
      loose,
      ends,
    }
  }

  const step = (prev: State, s: DutyStage): State => {
    const marks = new Map(prev.marks)
    const tests = new Map(prev.tests)
    const lanes = new Map(prev.lanes)
    const boxes = new Map(prev.boxes)
    const ends = new Set(prev.ends)
    const moves = [...s.moves]
    const touched: number[] = []
    const opened = new Set<number>()
    const entered: Entry[] = []

    // What the evaluator still puts events to of what is over cannot be told from the log but
    // by how many obligations of a place it speaks of.
    const count = (site: number, f: (l: Live) => boolean) =>
      prev.live.filter((l) => l.duty.site === site && f(l)).length
    const speaks = new Map<number, boolean>()
    const spoken = (l: Live) => {
      if (!l.over) return true
      const { site } = l.duty
      if (!speaks.has(site))
        speaks.set(
          site,
          moves.filter((m) => m.site === site).length >= count(site, () => true)
        )
      return speaks.get(site)!
    }

    const take = (l: Live): Live[] => {
      const m: DutyMove | undefined = moves[0]
      if (!m || m.site !== l.duty.site || !spoken(l)) return [l]
      moves.shift()
      const { duty } = l
      if (l.over) return m.to ? [] : [l]
      const test =
        m.tests &&
        new Map(Object.entries(m.tests).map(([k, v]) => [Number(k), v]))
      if (m.did === 'refused') touched.push(duty.id)
      if (!m.to) {
        if (test) tests.set(duty.id, test)
        return [l]
      }
      touched.push(duty.id)
      const next = follow(duty, m.to)
      for (const e of entered) e.done.add(duty.id)
      const { way } = m
      entered.push({ at: next, way, done: new Set() })
      const forget = (n: DutyNode): void => {
        for (const of of [marks, tests, lanes, boxes, ends]) of.delete(n.id)
        childrenOf(n).forEach(forget)
      }
      afresh(next, way).forEach(forget)
      if (test) tests.set(duty.id, test)
      marks.set(duty.id, {
        as:
          m.to === 'hence'
            ? 'done'
            : duty.modal === 'MAY' && m.to !== 'breach'
              ? 'lapsed'
              : 'missed',
        at: m.at,
        passed: m.did === 'expired',
        to: m.to,
      })
      const after = starts(next, way).map(
        (duty): Live => ({ duty, over: false })
      )
      // the event that only showed that the deadline had passed goes on to what follows
      const on = m.did === 'expired' ? after.flatMap(take) : after
      for (const l of on) if (!l.over) opened.add(l.duty.id)
      return on
    }

    const live: Live[] = []
    for (const l of prev.live) {
      // a line of the log about none of the duties followed is passed over
      while (
        moves[0] &&
        moves[0].site !== l.duty.site &&
        !prev.live.some((x) => x.duty.site === moves[0]!.site)
      )
        moves.shift()
      live.push(...take(l))
    }
    return settle(
      live,
      marks,
      tests,
      lanes,
      boxes,
      entered,
      touched,
      opened,
      ends,
      s
    )
  }

  const stages: Stage[] = []
  const states: State[] = []
  for (const s of tree.run?.stages ?? []) {
    const prev = states[s.since]
    const state =
      s.cause === 'start' || !prev
        ? settle(
            starts(tree.root, s.way).map((duty) => ({ duty, over: false })),
            new Map(),
            new Map(),
            new Map(),
            new Map(),
            [{ at: tree.root, way: s.way, done: new Set() }],
            [],
            new Set(dutiesOf(tree.root).map((d) => d.id)),
            new Set(),
            s
          )
        : step(prev, s)
    states.push(state)
    const { due, marks, tests, lanes, boxes, about, loose, ends } = state
    stages.push({
      ...s,
      against:
        s.cause === 'event' &&
        s.event?.party != null &&
        !s.moves.some((m) => m.did === 'taken' && m.to === 'hence'),
      picture: { due, marks, tests, lanes, boxes, about, loose, ends },
    })
  }

  return {
    tree,
    run: tree.run,
    stages,
    events: stages.flatMap((s, stage) =>
      s.event
        ? [
            {
              stage,
              at: s.at,
              party: s.event.party === null ? null : plain(s.event.party),
              action: plain(s.event.action),
              inputs: s.event.inputs.map((i) => ({
                name: i.name === null ? null : plain(i.name),
                value: plain(i.value),
              })),
              against: s.against,
            },
          ]
        : []
    ),
    dues: [
      ...new Set(
        stages.flatMap((s) =>
          owedOf(s.owing).flatMap((o) => (o.due === null ? [] : [o.due]))
        )
      ),
    ].sort((a, b) => a - b),
  }
}

export function childrenOf(n: DutyNode): DutyNode[] {
  switch (n.kind) {
    case 'all':
    case 'any':
      return n.parts
    case 'cases':
      return n.lanes.map((l) => l.body)
    case 'call':
      return n.body ? [n.body] : []
    case 'duty':
      return [n.hence, n.lest].filter((x) => x !== null)
    default:
      return []
  }
}

/** Every duty drawn under a node. */
export function dutiesOf(n: DutyNode): Duty[] {
  return [
    ...(n.kind === 'duty' ? [n] : []),
    ...childrenOf(n).flatMap((c) => dutiesOf(c)),
  ]
}

type When = Pick<Stage, 'at' | 'cause'>
const begun = (s: When, t: number) =>
  s.cause === 'passed' ? t > s.at + 1e-7 : t >= s.at - 1e-7

/** The stage that holds at a moment: the last one from then or before. */
export function stageAt(stages: readonly When[], t: number): number {
  let r = 0
  stages.forEach((s, i) => {
    if (begun(s, t)) r = i
  })
  return r
}

/** Whether a stage holds at a moment. Of several from the same moment on, each does. */
export function holdsAt(stages: readonly When[], i: number, t: number) {
  const s = stages[i]
  return (
    s !== undefined &&
    begun(s, t) &&
    !stages.slice(i + 1).some((n) => begun(n, t) && n.at > s.at + 1e-7)
  )
}
