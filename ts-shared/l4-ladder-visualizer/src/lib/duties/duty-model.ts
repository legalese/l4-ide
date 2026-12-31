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
} from 'jl4-client-rpc'
import { displayLabel as plain } from '../model/ladder-model.js'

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
  /** The duties this stage is about: those it opened, else those it met or put to the test. */
  readonly about: readonly number[]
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

export function dutyModel(tree: DutyTree): DutyModel {
  const calls = new Map<number, DutyNode>()
  const index = (n: DutyNode | null): void => {
    if (!n) return
    if (n.kind === 'call' && n.body && !calls.has(n.rule))
      calls.set(n.rule, n.body)
    childrenOf(n).forEach(index)
  }
  index(tree.root)

  /** What a call that starts again starts: a rule it is inside, else the rule of the tree. */
  const bodyOf = (rule: number) => calls.get(rule) ?? tree.root

  /** The duties a contract starts with. Which case of several holds, what is owed says. */
  const starts = (n: DutyNode | null, depth = 0): Duty[] => {
    if (!n || depth > 60) return []
    switch (n.kind) {
      case 'duty':
        return [n]
      case 'all':
      case 'any':
        return n.parts.flatMap((p) => starts(p, depth + 1))
      case 'cases':
        return n.lanes.flatMap((l) => starts(l.body, depth + 1))
      case 'call':
        return starts(n.body, depth + 1)
      case 'again':
        return starts(bodyOf(n.rule), depth + 1)
      default:
        return []
    }
  }

  /** The duties whose marks go when a contract goes on here: those of a rule that starts again. */
  const afresh = (n: DutyNode | null): number[] => {
    if (!n) return []
    switch (n.kind) {
      case 'all':
      case 'any':
        return n.parts.flatMap(afresh)
      case 'cases':
        return n.lanes.flatMap((l) => afresh(l.body))
      case 'call':
        return afresh(n.body)
      case 'again':
        return dutiesOf(bodyOf(n.rule)).map((d) => d.id)
      default:
        return []
    }
  }

  /** Which lanes a contract that goes on here takes: the one with a duty owed, or `done` with
   *  since, else the only one that has none. */
  const choose = (
    n: DutyNode | null,
    due: Picture['due'],
    done: ReadonlySet<number>,
    lanes: Map<number, number>,
    depth = 0
  ): void => {
    if (!n || depth > 60) return
    switch (n.kind) {
      case 'all':
      case 'any':
        return n.parts.forEach((p) => choose(p, due, done, lanes, depth + 1))
      case 'call':
        return choose(n.body, due, done, lanes, depth + 1)
      case 'again':
        return choose(bodyOf(n.rule), due, done, lanes, depth + 1)
      case 'cases': {
        const first = n.lanes.map((l) => starts(l.body))
        let i = first.findIndex((ds) =>
          ds.some((d) => due.has(d.id) || done.has(d.id))
        )
        if (i < 0 && first.filter((ds) => !ds.length).length === 1)
          i = first.findIndex((ds) => !ds.length)
        lanes.delete(n.id)
        if (i < 0) return
        lanes.set(n.id, i)
        return choose(n.lanes[i]!.body, due, done, lanes, depth + 1)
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
    readonly done: Set<number>
  }

  /** Keep of the duties followed those that are owed, matched in order. */
  const settle = (
    live: readonly Live[],
    marks: Map<number, Mark>,
    tests: Map<number, ReadonlyMap<number, boolean>>,
    lanes: Map<number, number>,
    entered: readonly Entry[],
    touched: readonly number[],
    opened: ReadonlySet<number>,
    s: DutyStage
  ): State => {
    const owed = owedOf(s.owing)
    const gone = letGo(marks, lanes)
    const due = new Map<number, number | null>()
    const kept = new Set<number>()
    let from = 0
    for (const o of owed) {
      const fits = (l: Live, i: number) =>
        !kept.has(i) &&
        !l.over &&
        !gone.has(l.duty.id) &&
        l.duty.site === o.site
      let i = live.findIndex((l, j) => j >= from && fits(l, j))
      if (i < 0) i = live.findIndex(fits)
      if (i < 0) continue
      kept.add(i)
      from = i + 1
      const id = live[i]!.duty.id
      const had = due.get(id)
      due.set(id, had == null ? o.due : Math.min(had, o.due ?? had))
    }
    // what is no longer owed is followed on, unless it only could have been
    const next = live
      .map((l, i) => (kept.has(i) ? l : { ...l, over: true }))
      .filter((l) => due.has(l.duty.id) || !opened.has(l.duty.id))
    const now = [...opened].filter((id) => due.has(id))
    for (const e of entered) choose(e.at, due, e.done, lanes)
    return {
      live: next,
      due,
      marks,
      tests,
      lanes,
      about: now.length ? now : touched.length ? touched : [...due.keys()],
    }
  }

  const step = (prev: State, s: DutyStage): State => {
    const marks = new Map(prev.marks)
    const tests = new Map(prev.tests)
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
      entered.push({ at: next, done: new Set() })
      for (const id of afresh(next)) {
        marks.delete(id)
        tests.delete(id)
      }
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
      const after = starts(next).map((duty): Live => ({ duty, over: false }))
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
      new Map(prev.lanes),
      entered,
      touched,
      opened,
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
            starts(tree.root).map((duty) => ({ duty, over: false })),
            new Map(),
            new Map(),
            new Map(),
            [{ at: tree.root, done: new Set() }],
            [],
            new Set(dutiesOf(tree.root).map((d) => d.id)),
            s
          )
        : step(prev, s)
    states.push(state)
    const { due, marks, tests, lanes, about } = state
    stages.push({
      ...s,
      against:
        s.cause === 'event' &&
        s.event?.party != null &&
        !s.moves.some((m) => m.did === 'taken' && m.to === 'hence'),
      picture: { due, marks, tests, lanes, about },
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

/** The stage that holds at a moment: the last one from then or before. */
export function stageAt(stages: readonly Stage[], t: number): number {
  let r = 0
  stages.forEach((s, i) => {
    if (s.cause === 'passed' ? t > s.at + 1e-7 : t >= s.at - 1e-7) r = i
  })
  return r
}
