/**
 * Ask me: one question at a time, in the order that needs the fewest.
 *
 * The backend's query plan works the route out (`route: true`): the next question, and how
 * many are left at most. This model keeps the answers, sends them back as bindings by
 * atomId, and picks what to show. A CONSIDER is one question whose answers are its cases;
 * answering it binds every case's atom, the chosen one's true and the others false.
 *
 * A skipped question comes back once nothing else is left. "Change" takes an answer back and
 * asks that question next. Framework-free: the view holds one of these and redraws when
 * `subscribe` calls it.
 */
import type {
  QueryAtom,
  QueryChoice,
  QueryPlanDecline,
  QueryPlanResponse,
} from 'jl4-client-rpc'
import type { UBoolValue } from '@repo/ladder-core'
import { displayLabel } from '../model/ladder-model.js'

/** Where the plan comes from: the language server, or the WASM build in the browser. */
export interface AskBackend {
  plan(
    bindings: Record<string, boolean>
  ): Promise<QueryPlanResponse | QueryPlanDecline>
}

export interface AskLane {
  atomId: string
  label: string
}

export type AskQuestion =
  | {
      kind: 'atom'
      /** The atomId: answers survive edits of the file. */
      key: string
      label: string
    }
  | {
      kind: 'choice'
      /** The lanes' atomIds, joined. */
      key: string
      label: string
      lanes: AskLane[]
      /** The cases the CONSIDER leaves out: answering one of them rules every lane out. */
      missing: string[]
    }

/** Yes or no, or the index of the case picked. */
export type AskAnswer = boolean | number

export interface AskStep {
  question: AskQuestion
  answer: AskAnswer
}

/** How many questions are left, this one included. */
export interface AskCount {
  atMost: number
  /** Some answer to this question settles the rule. */
  canEndHere: boolean
  /** False when the backend gave up searching and these are estimates. */
  exact: boolean
}

export type AskState =
  | { kind: 'loading' }
  | { kind: 'error'; message: string }
  | { kind: 'declined'; sentence: string }
  | {
      kind: 'asking'
      question: AskQuestion
      /** Counted from 1. */
      number: number
      /** Undefined when this is not the route's question (skipped, or asked again). */
      count?: AskCount
      /** Asked again although skipped: nothing else is left. */
      wasSkipped: boolean
    }
  | { kind: 'decided'; holds: boolean }
  /** Not decided, and nothing left to ask with yes or no. */
  | { kind: 'stuck' }

function isDecline(
  r: QueryPlanResponse | QueryPlanDecline
): r is QueryPlanDecline {
  return (r as QueryPlanDecline).kind === 'declined'
}

const choiceKey = (c: QueryChoice): string =>
  c.lanes.map((l) => l.atomId).join(' ')

function choiceQuestion(c: QueryChoice): AskQuestion {
  return {
    kind: 'choice',
    key: choiceKey(c),
    label: displayLabel(c.label),
    lanes: [...c.lanes]
      .sort((a, b) => a.index - b.index)
      .map((l) => ({ atomId: l.atomId, label: displayLabel(l.label) })),
    missing: (c.missing ?? []).map(displayLabel),
  }
}

/** A choice's answers, in order: its lanes, then the cases it leaves out. The answer is the
 *  index into this list; one past the lanes binds every lane false. */
export function choiceOptions(
  q: Extract<AskQuestion, { kind: 'choice' }>
): string[] {
  return [...q.lanes.map((l) => l.label), ...q.missing]
}

const atomQuestion = (a: QueryAtom): AskQuestion => ({
  kind: 'atom',
  key: a.atomId,
  label: displayLabel(a.label),
})

/** What an answer says, as the list of answers shows it. */
export function answerText(step: AskStep): string {
  const { question: q, answer } = step
  if (q.kind === 'atom') return answer ? 'Yes' : 'No'
  return choiceOptions(q)[answer as number] ?? ''
}

export class AskModel {
  #backend: AskBackend
  #steps: AskStep[] = []
  #skipped: string[] = []
  #again: string | undefined
  #plan: QueryPlanResponse | undefined
  #state: AskState = { kind: 'loading' }
  #ticket = 0
  #listeners = new Set<() => void>()

  constructor(backend: AskBackend) {
    this.#backend = backend
  }

  get state(): AskState {
    return this.#state
  }

  /** The answers so far, in the order given. */
  get steps(): readonly AskStep[] {
    return this.#steps
  }

  subscribe(f: () => void): () => void {
    this.#listeners.add(f)
    return () => this.#listeners.delete(f)
  }

  #changed(): void {
    for (const f of this.#listeners) f()
  }

  /** A new backend (the file changed): the answers stay, and the route is worked out again. */
  setBackend(backend: AskBackend): Promise<void> {
    this.#backend = backend
    return this.refresh()
  }

  /** The answers as bindings by atomId, as the query plan takes them. */
  bindings(): Record<string, boolean> {
    const out: Record<string, boolean> = {}
    for (const { question: q, answer } of this.#steps) {
      if (q.kind === 'atom') out[q.key] = answer as boolean
      else q.lanes.forEach((l, i) => (out[l.atomId] = i === answer))
    }
    return out
  }

  /** The answers as the ladder takes them over (`LadderModel.applyAnswers`). */
  answersForLadder(): Map<string, UBoolValue> {
    const out = new Map<string, UBoolValue>()
    for (const [atomId, b] of Object.entries(this.bindings()))
      out.set(atomId, b ? 'TrueV' : 'FalseV')
    return out
  }

  async refresh(): Promise<void> {
    const ticket = ++this.#ticket
    this.#state = { kind: 'loading' }
    this.#changed()
    let r: QueryPlanResponse | QueryPlanDecline
    try {
      r = await this.#backend.plan(this.bindings())
    } catch (e) {
      if (ticket !== this.#ticket) return
      this.#plan = undefined
      this.#state = {
        kind: 'error',
        message: e instanceof Error ? e.message : String(e),
      }
      this.#changed()
      return
    }
    if (ticket !== this.#ticket) return
    if (isDecline(r)) {
      this.#plan = undefined
      this.#state = { kind: 'declined', sentence: r.error }
    } else {
      this.#plan = r
      this.#state = this.#pick()
    }
    this.#changed()
  }

  answer(value: AskAnswer): Promise<void> {
    const s = this.#state
    if (s.kind !== 'asking') return Promise.resolve()
    const q = s.question
    this.#steps = this.#steps
      .filter((st) => st.question.key !== q.key)
      .concat({ question: q, answer: value })
    this.#skipped = this.#skipped.filter((k) => k !== q.key)
    this.#again = undefined
    return this.refresh()
  }

  /** Ask something else first; this question comes back once nothing else is left. */
  skip(): void {
    const s = this.#state
    if (s.kind !== 'asking') return
    const k = s.question.key
    this.#skipped = this.#skipped.filter((x) => x !== k).concat(k)
    if (this.#again === k) this.#again = undefined
    this.#state = this.#pick()
    this.#changed()
  }

  /** Take an answer back and ask that question next. */
  change(key: string): Promise<void> {
    if (!this.#steps.some((st) => st.question.key === key))
      return Promise.resolve()
    this.#steps = this.#steps.filter((st) => st.question.key !== key)
    this.#skipped = this.#skipped.filter((k) => k !== key)
    this.#again = key
    return this.refresh()
  }

  restart(): Promise<void> {
    this.#steps = []
    this.#skipped = []
    this.#again = undefined
    return this.refresh()
  }

  /** The questions still open, in the plan's order: each CONSIDER once, at its first case. */
  #open(plan: QueryPlanResponse): AskQuestion[] {
    const choices = plan.choices ?? []
    const choiceOfAtom = new Map<string, QueryChoice>()
    for (const c of choices)
      for (const l of c.lanes) choiceOfAtom.set(l.atomId, c)
    const out: AskQuestion[] = []
    const seen = new Set<string>()
    const add = (q: AskQuestion) => {
      if (seen.has(q.key)) return
      seen.add(q.key)
      out.push(q)
    }
    for (const a of plan.ranked.length ? plan.ranked : plan.stillNeeded) {
      const c = choiceOfAtom.get(a.atomId)
      add(c ? choiceQuestion(c) : atomQuestion(a))
    }
    // A CONSIDER none of whose cases is ranked (each lane is one atom of many) still counts.
    for (const c of choices) add(choiceQuestion(c))
    return out
  }

  #routeQuestion(plan: QueryPlanResponse): AskQuestion | undefined {
    const next = plan.route?.next
    if (!next) return undefined
    if (next.kind === 'atom') {
      const c = (plan.choices ?? []).find((c) =>
        c.lanes.some((l) => l.atomId === next.atom.atomId)
      )
      return c ? choiceQuestion(c) : atomQuestion(next.atom)
    }
    const c = (plan.choices ?? []).find((c) => c.choiceId === next.choiceId)
    return c ? choiceQuestion(c) : undefined
  }

  #pick(): AskState {
    const plan = this.#plan
    if (!plan) return { kind: 'loading' }
    if (plan.determined !== null)
      return { kind: 'decided', holds: plan.determined }
    // A question once answered is never asked again, whatever the plan says: a plan that
    // still lists it has not taken the answer in, and asking again would go round forever.
    const answered = new Set(this.#steps.map((st) => st.question.key))
    const open = this.#open(plan).filter((q) => !answered.has(q.key))
    const routed = this.#routeQuestion(plan)
    const route = routed && !answered.has(routed.key) ? routed : undefined
    const isOpen = (k: string) => open.some((q) => q.key === k)
    const number = this.#steps.length + 1

    const again = this.#again && open.find((q) => q.key === this.#again)
    if (again)
      return { kind: 'asking', question: again, number, wasSkipped: false }

    if (route && !this.#skipped.includes(route.key)) {
      const r = plan.route!
      return {
        kind: 'asking',
        question: route,
        number,
        count: {
          atMost: r.atMost,
          canEndHere: r.atLeast <= 1,
          exact: r.exact,
        },
        wasSkipped: false,
      }
    }
    const fresh = open.find((q) => !this.#skipped.includes(q.key))
    if (fresh)
      return { kind: 'asking', question: fresh, number, wasSkipped: false }
    const back = this.#skipped.find(isOpen)
    if (back)
      return {
        kind: 'asking',
        question: open.find((q) => q.key === back)!,
        number,
        wasSkipped: true,
      }
    if (route)
      return { kind: 'asking', question: route, number, wasSkipped: false }
    return { kind: 'stuck' }
  }
}
