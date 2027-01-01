/**
 * The Interview: the rule's inputs, one at a time, in the order that settles the rule soonest.
 *
 * The backend (`l4/ask`) takes the values given so far, works out every condition they settle,
 * and says which question its query plan asks next, and which still matter. A question is an
 * input of the rule or a field of one, asked by its type; or, where a condition reads
 * something no input gives, the condition itself, yes or no, or a CONSIDER by its cases.
 *
 * A rule that works out a value, not yes or no, has no decision graph: the backend works it
 * out with what is given, asks next the input its query plan says settles the value soonest,
 * and gives the value once evaluation stops at no input.
 *
 * A skipped question comes back once nothing else is left. "Change" takes an answer back and
 * asks that question next; answered again, it takes its old place among the answers.
 * Framework-free: the view holds one of these and redraws when `subscribe` calls it.
 */
import type {
  AskQuestion as WireQuestion,
  AskReply,
  AskType,
  QueryPlanDecline,
} from 'jl4-client-rpc'
import type { UBoolValue } from '@repo/ladder-core'
import { displayLabel, displayPhrase } from '../model/ladder-model.js'
import { phraseText } from '../view/look.js'

export type { AskType }

/** Where the answers come from: the language server, or the WASM build in the browser. */
export interface AskBackend {
  ask(
    values: Record<string, unknown>,
    answers: Record<string, boolean>
  ): Promise<AskReply | QueryPlanDecline>
}

export interface AskLane {
  atomId: string
  label: string
}

export type AskQuestion =
  | {
      kind: 'input'
      /** The path, joined: answers survive edits of the file. */
      key: string
      label: string
      /** The input's name, then the fields read. */
      path: string[]
      type: AskType
    }
  | {
      kind: 'box'
      /** The atomId. */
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

/** An input's value as JSON; yes or no for a box; the index of the case picked. */
export type AskAnswer = unknown

export interface AskStep {
  question: AskQuestion
  answer: AskAnswer
}

export type AskState =
  | { kind: 'loading' }
  | { kind: 'error'; message: string }
  | { kind: 'declined'; sentence: string }
  | {
      kind: 'asking'
      question: AskQuestion
      /** Its place among the answers, counted from 1: after them all, or, for a changed
       *  answer's question, where that answer stood. */
      number: number
      /** The other questions whose answers still matter; for an estimate, that may still
       *  matter. */
      others: number
      /** Asked again although skipped: nothing else is left. */
      wasSkipped: boolean
      /** The questions are the inputs the rule reads, not the ones its plan says matter. */
      estimate: boolean
    }
  | { kind: 'decided'; holds: boolean }
  /** A rule that works out a value: the value, as an input of its type is written. */
  | { kind: 'result'; value: unknown }
  /** A rule that works out a value cannot be worked out with what is given. */
  | { kind: 'fails'; message: string }
  /** What is given leads to a REFUSE: the rule's outcome is its reason. */
  | { kind: 'refused'; reason: string }
  /** Evaluation stops at a CONSIDER with no WHEN for the case given. */
  | { kind: 'stops'; label: string; missing: string[] }
  /** Not decided, and nothing left that can be asked here. */
  | { kind: 'stuck'; graph: boolean }

function isDecline(r: AskReply | QueryPlanDecline): r is QueryPlanDecline {
  return (r as QueryPlanDecline).kind === 'declined'
}

/** What a failed `ask` says. In VS Code the language server's error reaches the Interview tab through
 *  the extension's relay, which passes it on as a plain `{ message }`, not an `Error`. */
function errorMessage(e: unknown): string {
  if (e instanceof Error) return e.message
  if (
    typeof e === 'object' &&
    e !== null &&
    typeof (e as { message?: unknown }).message === 'string'
  )
    return (e as { message: string }).message
  return String(e)
}

const pathKey = (path: string[]): string => 'input:' + path.join('\u001f')

function question(q: WireQuestion): AskQuestion {
  switch (q.kind) {
    case 'input':
      return {
        kind: 'input',
        key: pathKey(q.path),
        label: displayLabel(q.label),
        path: q.path,
        type: q.type,
      }
    case 'box':
      return {
        kind: 'box',
        key: 'box:' + q.atomId,
        // a call of `elem` is asked in the words its box has in the decision graph
        label: q.phrase
          ? phraseText(displayPhrase(q.phrase)).whole
          : displayLabel(q.label),
      }
    case 'choice': {
      const c = q.choice
      return {
        kind: 'choice',
        key: 'choice:' + c.lanes.map((l) => l.atomId).join(' '),
        label: displayLabel(c.label),
        lanes: [...c.lanes]
          .sort((a, b) => a.index - b.index)
          .map((l) => ({ atomId: l.atomId, label: displayLabel(l.label) })),
        missing: (c.missing ?? []).map(displayLabel),
      }
    }
  }
}

/** A choice's answers, in order: its lanes, then the cases it leaves out. The answer is the
 *  index into this list; one past the lanes binds every lane false. */
export function choiceOptions(
  q: Extract<AskQuestion, { kind: 'choice' }>
): string[] {
  return [...q.lanes.map((l) => l.label), ...q.missing]
}

/** The answers a yes or no is picked from: Yes and No, and for a MAYBE of one, Unsure too,
 *  which is none (`null`). Undefined for any other type. */
export function yesNoOptions(
  type: AskType
): { text: string; value: boolean | null }[] | undefined {
  const yesNo = [
    { text: 'Yes', value: true },
    { text: 'No', value: false },
  ]
  if (type.kind === 'boolean') return yesNo
  if (type.kind === 'maybe' && type.of.kind === 'boolean')
    return [...yesNo, { text: 'Unsure', value: null }]
  return undefined
}

/** With more cases than this, one is picked from a dropdown and given with Answer. A
 *  dropdown that answered when its selection changes would answer by accident for somebody
 *  moving through it with the arrow keys. */
export const MAX_CASE_BUTTONS = 12

export interface CaseOption {
  text: string
  /** The answer it gives; none (`null`) for a MAYBE's None. */
  value: string | null
  /** A case with fields answers nothing yet: these are filled in first. */
  opens?: Extract<AskType, { kind: 'record' }>
}

/** The key that presses the i-th of `count` choices, counted from 0: its number. With ten or
 *  more there are none, as somebody typing "12" would answer the first case. */
export function numberKey(i: number, count: number): string | undefined {
  return count < 10 ? String(i + 1) : undefined
}

/** What a MAYBE given as none reads as: "None", unless a case of the enumeration is called
 *  that too, which would make two buttons, and two answers, that read the same. */
export function noneText(type: AskType): string {
  return type.kind === 'maybe' &&
    type.of.kind === 'enum' &&
    type.of.cases.includes('None')
    ? 'No value'
    : 'None'
}

/** The answers a case is picked from, one button each: an enumeration's cases, and in a
 *  MAYBE of one, None after them; a type's cases that may have fields. Undefined for any
 *  other type, and for more than `MAX_CASE_BUTTONS` cases. */
export function caseOptions(type: AskType): CaseOption[] | undefined {
  const t = type.kind === 'maybe' ? type.of : type
  let cases: CaseOption[]
  if (t.kind === 'enum') cases = t.cases.map((c) => ({ text: c, value: c }))
  else if (type.kind === 'variant')
    cases = type.cases.map(({ name, fields }) => ({
      text: name,
      value: name,
      ...(fields.length
        ? { opens: { kind: 'record' as const, name, fields } }
        : {}),
    }))
  else return undefined
  if (cases.length === 0 || cases.length > MAX_CASE_BUTTONS) return undefined
  return type.kind === 'maybe'
    ? [...cases, { text: noneText(type), value: null }]
    : cases
}

/** How many of the questions still to come are drawn as boxes. */
export const MAX_COMING_BOXES = 5

/** The boxes drawn for the questions that still matter, and how many more there are. A rule
 *  with many inputs would otherwise end in a column of empty boxes much taller than the
 *  Interview, which says no more than a number does. */
export function comingBoxes(others: number): { boxes: number; more: number } {
  const boxes = Math.min(others, MAX_COMING_BOXES)
  return { boxes, more: others - boxes }
}

/** A value as the list of answers shows it. */
export function valueText(v: unknown, type?: AskType): string {
  if (v === null || v === undefined)
    return type?.kind === 'maybe' && type.of.kind === 'boolean'
      ? 'Unsure'
      : type
        ? noneText(type)
        : 'None'
  if (type?.kind === 'maybe') return valueText(v, type.of)
  if (typeof v === 'boolean') return v ? 'Yes' : 'No'
  if (typeof v === 'number' || typeof v === 'string') return String(v)
  if (Array.isArray(v))
    return v.length
      ? v
          .map((x) => valueText(x, type?.kind === 'list' ? type.of : undefined))
          .join(', ')
      : 'None'
  if (typeof v === 'object') {
    const fields = type?.kind === 'record' ? type.fields : []
    return Object.entries(v as Record<string, unknown>)
      .map(
        ([k, x]) =>
          `${k}: ${valueText(x, fields.find((f) => f.name === k)?.type)}`
      )
      .join(', ')
  }
  return String(v)
}

/** What an answer says, as the list of answers shows it. */
export function answerText(step: AskStep): string {
  const { question: q, answer } = step
  if (q.kind === 'input') return valueText(answer, q.type)
  if (q.kind === 'box') return answer ? 'Yes' : 'No'
  return choiceOptions(q)[answer as number] ?? ''
}

/** Put a value at a path of an object of values, making the records on the way. */
function setPath(
  into: Record<string, unknown>,
  path: string[],
  v: unknown
): void {
  const [head, ...rest] = path
  if (head === undefined) return
  if (rest.length === 0) {
    into[head] = v
    return
  }
  const inner = into[head]
  const record =
    inner && typeof inner === 'object' && !Array.isArray(inner)
      ? (inner as Record<string, unknown>)
      : {}
  into[head] = record
  setPath(record, rest, v)
}

export class AskModel {
  #backend: AskBackend
  #steps: AskStep[] = []
  #skipped: string[] = []
  /** The question whose answer was taken back, and where that answer stood. */
  #again: { key: string; at: number } | undefined
  #reply: AskReply | undefined
  #state: AskState = { kind: 'loading' }
  #ticket = 0
  #listeners = new Set<() => void>()

  constructor(backend: AskBackend) {
    this.#backend = backend
  }

  get state(): AskState {
    return this.#state
  }

  /** The answers so far, in the order given; a changed one keeps its place. */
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

  /** A new backend (the file changed): the answers stay, and the next question is worked
   *  out again. */
  setBackend(backend: AskBackend): Promise<void> {
    this.#backend = backend
    return this.refresh()
  }

  /** The inputs given, by name, as `l4/ask` takes them. */
  values(): Record<string, unknown> {
    const out: Record<string, unknown> = {}
    for (const { question: q, answer } of this.#steps)
      if (q.kind === 'input') setPath(out, q.path, answer)
    return out
  }

  /** The answers to boxes and cases, by atomId. */
  answers(): Record<string, boolean> {
    const out: Record<string, boolean> = {}
    for (const { question: q, answer } of this.#steps) {
      if (q.kind === 'box') out[q.key.slice('box:'.length)] = answer as boolean
      else if (q.kind === 'choice')
        q.lanes.forEach((l, i) => (out[l.atomId] = i === answer))
    }
    return out
  }

  /** What the answers settle, as the ladder takes it over (`LadderModel.applyAnswers`). */
  answersForLadder(): Map<string, UBoolValue> {
    const out = new Map<string, UBoolValue>()
    const settled = { ...(this.#reply?.settled ?? {}), ...this.answers() }
    for (const [atomId, b] of Object.entries(settled))
      out.set(atomId, b ? 'TrueV' : 'FalseV')
    return out
  }

  async refresh(): Promise<void> {
    const ticket = ++this.#ticket
    this.#state = { kind: 'loading' }
    this.#changed()
    let r: AskReply | QueryPlanDecline
    try {
      r = await this.#backend.ask(this.values(), this.answers())
    } catch (e) {
      if (ticket !== this.#ticket) return
      this.#reply = undefined
      this.#state = { kind: 'error', message: errorMessage(e) }
      this.#changed()
      return
    }
    if (ticket !== this.#ticket) return
    if (isDecline(r)) {
      this.#reply = undefined
      this.#state = { kind: 'declined', sentence: r.error }
    } else {
      this.#reply = r
      this.#state = this.#pick()
    }
    this.#changed()
  }

  answer(value: AskAnswer): Promise<void> {
    const s = this.#state
    if (s.kind !== 'asking') return Promise.resolve()
    const q = s.question
    const others = this.#steps.filter((st) => st.question.key !== q.key)
    const at = this.#again?.key === q.key ? this.#again.at : others.length
    this.#steps = [
      ...others.slice(0, at),
      { question: q, answer: value },
      ...others.slice(at),
    ]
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
    if (this.#again?.key === k) this.#again = undefined
    this.#state = this.#pick()
    this.#changed()
  }

  /** Take an answer back and ask that question next. */
  change(key: string): Promise<void> {
    const at = this.#steps.findIndex((st) => st.question.key === key)
    if (at < 0) return Promise.resolve()
    this.#steps = this.#steps.filter((st) => st.question.key !== key)
    this.#skipped = this.#skipped.filter((k) => k !== key)
    this.#again = { key, at }
    return this.refresh()
  }

  restart(): Promise<void> {
    this.#steps = []
    this.#skipped = []
    this.#again = undefined
    return this.refresh()
  }

  #pick(): AskState {
    const reply = this.#reply
    if (!reply) return { kind: 'loading' }
    if (reply.determined !== null)
      return { kind: 'decided', holds: reply.determined }
    if (reply.result) return { kind: 'result', value: reply.result.value }
    if (reply.fails) return { kind: 'fails', message: reply.fails }
    if (reply.refuses) return { kind: 'refused', reason: reply.refuses }
    if (reply.stops)
      return {
        kind: 'stops',
        label: displayLabel(reply.stops.label),
        missing: reply.stops.missing.map(displayLabel),
      }
    // A question once answered is never asked again, whatever the reply says: asking again
    // would go round forever.
    const answered = new Set(this.#steps.map((st) => st.question.key))
    const open = reply.open.map(question).filter((q) => !answered.has(q.key))
    const routed = reply.next ? question(reply.next) : undefined
    const route = routed && !answered.has(routed.key) ? routed : undefined
    const place = (q: AskQuestion) =>
      this.#again?.key === q.key
        ? Math.min(this.#again.at, this.#steps.length)
        : this.#steps.length
    // a server from before rules that work out a value were asked: every rule it asks has one
    const graph = reply.graph !== false
    const estimate = reply.estimate === true
    const asking = (q: AskQuestion, wasSkipped = false): AskState => ({
      kind: 'asking',
      question: q,
      number: place(q) + 1,
      others: open.filter((o) => o.key !== q.key).length,
      wasSkipped,
      estimate,
    })

    const again = open.find((q) => q.key === this.#again?.key)
    if (again) return asking(again)
    if (route && !this.#skipped.includes(route.key)) return asking(route)
    const fresh = open.find((q) => !this.#skipped.includes(q.key))
    if (fresh) return asking(fresh)
    const back = this.#skipped
      .map((k) => open.find((q) => q.key === k))
      .find((q) => q !== undefined)
    if (back) return asking(back, true)
    if (route) return asking(route)
    return { kind: 'stuck', graph }
  }
}
