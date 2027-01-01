/**
 * AskModel against a small `l4/ask` written for the test: whether a loan of a rare book is
 * allowed, asked by the loan's fields. The model must send the values given by path (a
 * record's fields one at a time), follow the backend's next question, bring a skipped
 * question back last, ask a changed question again, send the answers to boxes and cases by
 * atomId, and never ask a question it has an answer to.
 */
import { describe, expect, it } from 'vitest'
import type {
  AskQuestion as WireQuestion,
  AskReply,
  AskType,
  QueryPlanDecline,
} from 'jl4-client-rpc'
import {
  AskModel,
  MAX_CASE_BUTTONS,
  answerText,
  caseOptions,
  choiceOptions,
  comingBoxes,
  numberKey,
  valueText,
  yesNoOptions,
  type AskBackend,
  type AskQuestion,
} from '../lib/ask/ask-model.js'

type Input = Extract<WireQuestion, { kind: 'input' }>

const membership: AskType = {
  kind: 'enum',
  cases: ['student', 'staff', 'visitor'],
}

const rare: Input = {
  kind: 'input',
  path: ['loan', 'the book is rare'],
  label: "loan's `the book is rare`",
  type: { kind: 'boolean' },
}
const kind: Input = {
  kind: 'input',
  path: ['loan', 'the borrower', 'membership'],
  label: "loan's `the borrower`'s membership",
  type: membership,
}
const years: Input = {
  kind: 'input',
  path: ['loan', 'the borrower', 'years of membership'],
  label: "loan's `the borrower`'s `years of membership`",
  type: { kind: 'number' },
}
const pass: Input = {
  kind: 'input',
  path: ['loan', 'the borrower', 'holds a guest pass'],
  label: "loan's `the borrower`'s `holds a guest pass`",
  type: { kind: 'boolean' },
}

type Values = Record<string, unknown>

function at(v: Values, path: string[]): unknown {
  let x: unknown = v
  for (const k of path) {
    if (!x || typeof x !== 'object') return undefined
    x = (x as Values)[k]
  }
  return x
}

/** The loan is allowed if the book is not rare, or the borrower is staff, a student of five
 *  years, or a visitor with a guest pass. The next question is the first that still
 *  matters, in the order the rule reads them. */
function loan(values: Values): AskReply {
  const r = at(values, rare.path) as boolean | undefined
  const k = at(values, kind.path) as string | undefined
  const y = at(values, years.path) as number | undefined
  const p = at(values, pass.path) as boolean | undefined
  const settled: Record<string, boolean> = {}
  if (r !== undefined) settled['atom-rare'] = r
  const reply = (
    determined: boolean | null,
    open: WireQuestion[]
  ): AskReply => ({
    determined,
    value: determined,
    next: determined === null ? (open[0] ?? null) : null,
    open: determined === null ? open : [],
    settled,
  })
  if (r === false) return reply(true, [])
  const rest: WireQuestion[] = []
  if (k === undefined) rest.push(kind)
  if (k === undefined || k === 'student') {
    if (y === undefined) rest.push(years)
  }
  if (k === undefined || k === 'visitor') {
    if (p === undefined) rest.push(pass)
  }
  const fromBorrower =
    k === 'staff'
      ? true
      : k === 'student' && y !== undefined
        ? y >= 5
        : k === 'visitor' && p !== undefined
          ? p
          : null
  if (r === true && fromBorrower !== null) return reply(fromBorrower, [])
  return reply(null, r === undefined ? [rare, ...rest] : rest)
}

function backendOf(f: (v: Values, a: Record<string, boolean>) => AskReply) {
  const calls: { values: Values; answers: Record<string, boolean> }[] = []
  const backend: AskBackend = {
    ask: async (values, answers) => {
      calls.push({
        values: structuredClone(values),
        answers: { ...answers },
      })
      return f(values, answers)
    },
  }
  return { calls, backend }
}

function asked(m: AskModel): AskQuestion {
  const s = m.state
  if (s.kind !== 'asking') throw new Error(`not asking: ${s.kind}`)
  return s.question
}

describe('AskModel', () => {
  it('asks the inputs the backend says, and sends them back by path', async () => {
    const { calls, backend } = backendOf(loan)
    const m = new AskModel(backend)
    await m.refresh()
    expect(asked(m).label).toBe("loan's the book is rare")
    expect(asked(m).kind).toBe('input')
    await m.answer(true)
    expect(asked(m).label).toBe("loan's the borrower's membership")
    await m.answer('student')
    expect(asked(m).label).toBe("loan's the borrower's years of membership")
    expect(calls.at(-1)!.values).toEqual({
      loan: {
        'the book is rare': true,
        'the borrower': { membership: 'student' },
      },
    })
    await m.answer(7)
    expect(m.state).toEqual({ kind: 'decided', holds: true })
    expect(m.steps.map(answerText)).toEqual(['Yes', 'student', '7'])
  })

  it('stops as soon as an answer settles the rule', async () => {
    const { backend } = backendOf(loan)
    const m = new AskModel(backend)
    await m.refresh()
    await m.answer(false)
    expect(m.state).toEqual({ kind: 'decided', holds: true })
    expect(m.steps).toHaveLength(1)
  })

  it('counts the other questions that still matter', async () => {
    const { backend } = backendOf(loan)
    const m = new AskModel(backend)
    await m.refresh()
    const s = m.state
    expect(s.kind === 'asking' && s.others).toBe(3)
    await m.answer(true)
    await m.answer('staff')
    expect(m.state).toEqual({ kind: 'decided', holds: true })
  })

  it('brings a skipped question back once nothing else is left', async () => {
    const { backend } = backendOf(loan)
    const m = new AskModel(backend)
    await m.refresh()
    await m.answer(true)
    m.skip() // membership
    expect(asked(m).label).toBe("loan's the borrower's years of membership")
    await m.answer(2)
    expect(asked(m).label).toBe("loan's the borrower's holds a guest pass")
    await m.answer(false)
    const s = m.state
    expect(s.kind === 'asking' && s.wasSkipped).toBe(true)
    expect(asked(m).label).toBe("loan's the borrower's membership")
    await m.answer('visitor')
    expect(m.state).toEqual({ kind: 'decided', holds: false })
  })

  it('asks a changed answer again next, without its value', async () => {
    const { calls, backend } = backendOf(loan)
    const m = new AskModel(backend)
    await m.refresh()
    await m.answer(true)
    await m.answer('student')
    await m.change(m.steps[0].question.key)
    expect(asked(m).label).toBe("loan's the book is rare")
    expect(calls.at(-1)!.values).toEqual({
      loan: { 'the borrower': { membership: 'student' } },
    })
    await m.answer(false)
    expect(m.state).toEqual({ kind: 'decided', holds: true })
  })

  it('asks a changed answer where it stood, and keeps it there', async () => {
    const { backend } = backendOf(loan)
    const m = new AskModel(backend)
    await m.refresh()
    await m.answer(true)
    await m.answer('student')
    await m.change(m.steps[0].question.key)
    expect(m.state).toMatchObject({ kind: 'asking', number: 1 })
    await m.answer(true)
    expect(m.steps.map(answerText)).toEqual(['Yes', 'student'])
    expect(m.state).toMatchObject({ kind: 'asking', number: 3 })
  })

  it('starts again with nothing given', async () => {
    const { calls, backend } = backendOf(loan)
    const m = new AskModel(backend)
    await m.refresh()
    await m.answer(false)
    await m.restart()
    expect(m.steps).toHaveLength(0)
    expect(calls.at(-1)!.values).toEqual({})
    expect(asked(m).label).toBe("loan's the book is rare")
  })

  it('asks a call of elem in the words the decision graph has for it', async () => {
    const phrase = {
      member: "applicant's `nationality`",
      words: 'is one of',
      list: '`ASEAN founders`',
      items: ['Indonesia', 'Malaysia', '`The Philippines`'],
    }
    const box: WireQuestion = {
      kind: 'box',
      atomId: 'atom-elem',
      label: "elem OF (applicant's nationality), `ASEAN founders`",
      phrase,
    }
    const { backend, calls } = backendOf((_, answers) => ({
      determined: answers['atom-elem'] ?? null,
      value: null,
      next: box,
      open: [box],
      settled: {},
    }))
    const m = new AskModel(backend)
    await m.refresh()
    expect(asked(m)).toMatchObject({
      kind: 'box',
      label:
        "applicant's nationality is one of ASEAN founders (Indonesia, Malaysia, The Philippines)",
    })
    await m.answer(true)
    expect(calls.at(-1)!.answers).toEqual({ 'atom-elem': true })
    expect(m.state).toEqual({ kind: 'decided', holds: true })
  })

  it('sends the answers to a box and to a CONSIDER by atomId', async () => {
    const box: WireQuestion = {
      kind: 'box',
      atomId: 'atom-open',
      label: '`the reading room is open`',
    }
    const choice: WireQuestion = {
      kind: 'choice',
      choice: {
        choiceId: 1,
        label: '`the weather`',
        lanes: [
          { unique: 2, atomId: 'lane-b', label: 'rain', index: 1 },
          { unique: 1, atomId: 'lane-a', label: 'sun', index: 0 },
        ],
        missing: ['snow'],
      },
    }
    const { calls, backend } = backendOf((_, answers) => {
      const open = [
        ...('atom-open' in answers ? [] : [box]),
        ...('lane-a' in answers ? [] : [choice]),
      ]
      return {
        determined: open.length ? null : answers['lane-a'] === true,
        value: null,
        next: open[0] ?? null,
        open,
        settled: { 'atom-x': true },
      }
    })
    const m = new AskModel(backend)
    await m.refresh()
    expect(asked(m)).toMatchObject({
      kind: 'box',
      label: 'the reading room is open',
    })
    await m.answer(true)
    const q = asked(m)
    expect(q.kind).toBe('choice')
    if (q.kind !== 'choice') return
    expect(choiceOptions(q)).toEqual(['sun', 'rain', 'snow'])
    await m.answer(2) // snow: every lane false
    expect(calls.at(-1)!.answers).toEqual({
      'atom-open': true,
      'lane-a': false,
      'lane-b': false,
    })
    expect(m.state).toEqual({ kind: 'decided', holds: false })
    expect(Object.fromEntries(m.answersForLadder())).toEqual({
      'atom-x': 'TrueV',
      'atom-open': 'TrueV',
      'lane-a': 'FalseV',
      'lane-b': 'FalseV',
    })
  })

  it('does not ask again what it has an answer to, whatever the backend says', async () => {
    const { backend } = backendOf(() => ({
      determined: null,
      value: null,
      next: rare,
      open: [rare],
      settled: {},
    }))
    const m = new AskModel(backend)
    await m.refresh()
    await m.answer(true)
    expect(m.state).toEqual({ kind: 'stuck', graph: true })
  })

  it('says where evaluation stops for a case the rule leaves out', async () => {
    // the CONSIDER on the membership has no branch for a visitor
    const { backend } = backendOf((values) => {
      const k = at(values, kind.path)
      return {
        determined: null,
        value: null,
        next: k === undefined ? kind : null,
        open: k === undefined ? [kind] : [],
        settled: {},
        stops:
          k === 'visitor'
            ? {
                choiceId: 7,
                label: "loan's `the borrower`'s membership",
                missing: ['visitor'],
              }
            : null,
      }
    })
    const m = new AskModel(backend)
    await m.refresh()
    await m.answer('visitor')
    expect(m.state).toEqual({
      kind: 'stops',
      label: "loan's the borrower's membership",
      missing: ['visitor'],
    })
  })

  it('shows the reason of a REFUSE as the outcome, and asks nothing more', async () => {
    const { backend } = backendOf((v) => ({
      ...loan({}),
      refuses: at(v, rare.path) === true ? 'Rare books are not lent.' : null,
    }))
    const m = new AskModel(backend)
    await m.refresh()
    expect(m.state).toMatchObject({ kind: 'asking' })
    await m.answer(true)
    expect(m.state).toEqual({
      kind: 'refused',
      reason: 'Rare books are not lent.',
    })
  })

  it('shows a decline, and an error', async () => {
    const decline: QueryPlanDecline = {
      kind: 'declined',
      error: 'It may refuse to answer.',
      rule: 'r',
      reasons: [],
    }
    const declined = new AskModel({ ask: async () => decline })
    await declined.refresh()
    expect(declined.state).toEqual({
      kind: 'declined',
      sentence: 'It may refuse to answer.',
    })
    const failing = new AskModel({
      ask: async () => {
        throw new Error('no server')
      },
    })
    await failing.refresh()
    expect(failing.state).toEqual({ kind: 'error', message: 'no server' })
  })

  describe('a rule that works out a value, not yes or no', () => {
    const days: Input = {
      kind: 'input',
      path: ['days late'],
      label: '`days late`',
      type: { kind: 'number' },
    }
    /** The fine: 100 for each day late, none when it came back on time; it cannot be worked
     *  out for a negative number of days, and it reads a rate no input gives past 30. */
    function fine(values: Values): AskReply {
      const d = values['days late'] as number | undefined
      return {
        determined: null,
        value: null,
        next: d === undefined ? days : null,
        open: d === undefined ? [days] : [],
        settled: {},
        graph: false,
        result:
          d === undefined || d < 0 || d > 30
            ? null
            : { value: d === 0 ? null : d * 100 },
        fails: d !== undefined && d < 0 ? 'Division by zero.' : null,
      }
    }

    it('asks what the backend says, then shows the value', async () => {
      const m = new AskModel(backendOf(fine).backend)
      await m.refresh()
      expect(m.state).toMatchObject({ kind: 'asking', estimate: false })
      await m.answer(3)
      expect(m.state).toEqual({ kind: 'result', value: 300 })
    })

    it('says when the questions are only the inputs the rule reads, which may not all matter', async () => {
      const m = new AskModel(
        backendOf((v) => ({ ...fine(v), estimate: true })).backend
      )
      await m.refresh()
      expect(m.state).toMatchObject({ kind: 'asking', estimate: true })
    })

    it('shows a value of none as the answer', async () => {
      const m = new AskModel(backendOf(fine).backend)
      await m.refresh()
      await m.answer(0)
      expect(m.state).toEqual({ kind: 'result', value: null })
    })

    it('says why it cannot be worked out', async () => {
      const m = new AskModel(backendOf(fine).backend)
      await m.refresh()
      await m.answer(-1)
      expect(m.state).toEqual({ kind: 'fails', message: 'Division by zero.' })
    })

    it('has no decision graph to show what is left on', async () => {
      const m = new AskModel(backendOf(fine).backend)
      await m.refresh()
      await m.answer(31)
      expect(m.state).toEqual({ kind: 'stuck', graph: false })
    })
  })

  // In VS Code the language server's refusal comes through the extension's relay as a plain
  // object, which showed as "[object Object]".
  it("shows the message of an error that is not an Error, as VS Code's relay passes it on", async () => {
    const refused = new AskModel({
      ask: () =>
        Promise.reject({
          message:
            'A module this file imports has errors, so nothing is evaluated; the error on its IMPORT names it.',
          data: 'the stack',
        }),
    })
    await refused.refresh()
    expect(refused.state).toEqual({
      kind: 'error',
      message:
        'A module this file imports has errors, so nothing is evaluated; the error on its IMPORT names it.',
    })
  })

  it('a new backend keeps the answers', async () => {
    const first = backendOf(loan)
    const m = new AskModel(first.backend)
    await m.refresh()
    await m.answer(true)
    const second = backendOf(loan)
    await m.setBackend(second.backend)
    expect(second.calls[0].values).toEqual({
      loan: { 'the book is rare': true },
    })
    expect(asked(m).label).toBe("loan's the borrower's membership")
  })
})

describe('valueText', () => {
  it('says each kind of value plainly', () => {
    expect(valueText(true)).toBe('Yes')
    expect(valueText(false)).toBe('No')
    expect(valueText(null)).toBe('None')
    expect(valueText('2026-01-12')).toBe('2026-01-12')
    expect(valueText(12.5)).toBe('12.5')
    expect(valueText([1, 2])).toBe('1, 2')
    expect(valueText({ membership: 'staff', 'holds a guest pass': true })).toBe(
      'membership: staff, holds a guest pass: Yes'
    )
    expect(valueText({ 'ACTUS Other': { isoCode: 'NZD' } })).toBe(
      'ACTUS Other: isoCode: NZD'
    )
  })

  it('says Unsure for a MAYBE of a yes or no given as none, in a record too', () => {
    const maybeYesNo: AskType = { kind: 'maybe', of: { kind: 'boolean' } }
    expect(valueText(null, maybeYesNo)).toBe('Unsure')
    expect(valueText(true, maybeYesNo)).toBe('Yes')
    expect(valueText(null, { kind: 'maybe', of: { kind: 'number' } })).toBe(
      'None'
    )
    expect(
      valueText(
        { 'was warned': null, days: 3 },
        {
          kind: 'record',
          name: 'Notice',
          fields: [
            { name: 'was warned', type: maybeYesNo },
            { name: 'days', type: { kind: 'number' } },
          ],
        }
      )
    ).toBe('was warned: Unsure, days: 3')
  })
})

describe('yesNoOptions', () => {
  it('offers Yes and No for a yes or no, and Unsure, as none, for a MAYBE of one', () => {
    expect(yesNoOptions({ kind: 'boolean' })).toEqual([
      { text: 'Yes', value: true },
      { text: 'No', value: false },
    ])
    expect(yesNoOptions({ kind: 'maybe', of: { kind: 'boolean' } })).toEqual([
      { text: 'Yes', value: true },
      { text: 'No', value: false },
      { text: 'Unsure', value: null },
    ])
    expect(yesNoOptions({ kind: 'maybe', of: { kind: 'number' } })).toBe(
      undefined
    )
    expect(yesNoOptions(membership)).toBe(undefined)
  })
})

describe('caseOptions', () => {
  const students = [
    { text: 'student', value: 'student' },
    { text: 'staff', value: 'staff' },
    { text: 'visitor', value: 'visitor' },
  ]

  it('offers the cases of an enumeration, and None after them in a MAYBE of one', () => {
    expect(caseOptions(membership)).toEqual(students)
    expect(caseOptions({ kind: 'maybe', of: membership })).toEqual([
      ...students,
      { text: 'None', value: null },
    ])
  })

  it('tells the none of a MAYBE apart from a case called None', () => {
    const of: AskType = { kind: 'enum', cases: ['None', 'some'] }
    const maybe: AskType = { kind: 'maybe', of }
    expect(caseOptions(maybe)?.map((c) => c.text)).toEqual([
      'None',
      'some',
      'No value',
    ])
    expect(valueText(null, maybe)).toBe('No value')
    expect(valueText('None', maybe)).toBe('None')
  })

  it('offers a variant its cases, with the fields to fill in for one that has them', () => {
    const fields = [{ name: 'amount', type: { kind: 'number' as const } }]
    expect(
      caseOptions({
        kind: 'variant',
        cases: [
          { name: 'unpaid', fields: [] },
          { name: 'paid', fields },
        ],
      })
    ).toEqual([
      { text: 'unpaid', value: 'unpaid' },
      {
        text: 'paid',
        value: 'paid',
        opens: { kind: 'record', name: 'paid', fields },
      },
    ])
  })

  it('leaves more than 12 cases to the dropdown, not counting None', () => {
    const of = (n: number): AskType => ({
      kind: 'enum',
      cases: Array.from({ length: n }, (_, i) => `case ${i}`),
    })
    expect(MAX_CASE_BUTTONS).toBe(12)
    expect(caseOptions(of(12))).toHaveLength(12)
    expect(caseOptions({ kind: 'maybe', of: of(12) })).toHaveLength(13)
    expect(caseOptions(of(13))).toBeUndefined()
    expect(caseOptions({ kind: 'maybe', of: of(13) })).toBeUndefined()
    expect(
      caseOptions({
        kind: 'variant',
        cases: Array.from({ length: 13 }, (_, i) => ({
          name: `case ${i}`,
          fields: [],
        })),
      })
    ).toBeUndefined()
  })

  it('offers nothing for any other type', () => {
    expect(caseOptions({ kind: 'boolean' })).toBeUndefined()
    expect(caseOptions({ kind: 'number' })).toBeUndefined()
    expect(caseOptions({ kind: 'list', of: membership })).toBeUndefined()
  })
})

describe('comingBoxes', () => {
  it('draws a box for each question to come, up to 5, and counts the rest', () => {
    expect(comingBoxes(0)).toEqual({ boxes: 0, more: 0 })
    expect(comingBoxes(1)).toEqual({ boxes: 1, more: 0 })
    expect(comingBoxes(5)).toEqual({ boxes: 5, more: 0 })
    expect(comingBoxes(12)).toEqual({ boxes: 5, more: 7 })
  })
})

describe('numberKey', () => {
  it('numbers up to nine choices, and none of ten or more', () => {
    expect([0, 8].map((i) => numberKey(i, 9))).toEqual(['1', '9'])
    for (const count of [10, 12, 13])
      expect(numberKey(0, count)).toBeUndefined()
  })
})
