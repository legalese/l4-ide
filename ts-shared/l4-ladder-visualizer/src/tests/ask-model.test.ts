/**
 * AskModel against a small planner written for the test: the sick-leave rule, its worlds
 * enumerated, and the fewest-questions route worked out by brute force. The model must
 * follow the route, send a CONSIDER's answer as bindings for every case, bring a skipped
 * question back last, ask a changed question again, and keep to the count it was promised.
 */
import { describe, expect, it } from 'vitest'
import type {
  QueryAtom,
  QueryPlanDecline,
  QueryPlanResponse,
} from 'jl4-client-rpc'
import {
  AskModel,
  answerText,
  choiceOptions,
  type AskBackend,
  type AskQuestion,
} from '../lib/ask/ask-model.js'

const ATOMS = {
  served: 'atom-10',
  two: 'atom-11',
  cert: 'atom-12',
  short: 'atom-13',
} as const
const LANES = ['atom-20', 'atom-21', 'atom-22'] as const // full-time, part-time, OTHERWISE
type World = {
  served: boolean
  two: boolean
  cert: boolean
  short: boolean
  lane: number
}
type Q = keyof typeof ATOMS | 'case'
const QS: Q[] = ['served', 'case', 'two', 'cert', 'short']

const rule = (w: World) =>
  w.served &&
  (w.lane === 0 ? true : w.lane === 1 ? w.two : false) &&
  (w.cert || w.short)

function worlds(): World[] {
  const out: World[] = []
  for (const served of [true, false])
    for (const two of [true, false])
      for (const cert of [true, false])
        for (const short of [true, false])
          for (const lane of [0, 1, 2])
            out.push({ served, two, cert, short, lane })
  return out
}

type Known = Partial<Record<Q, boolean | number>>

function fromBindings(b: Record<string, boolean>): Known {
  const p: Known = {}
  for (const [k, a] of Object.entries(ATOMS)) if (a in b) p[k as Q] = b[a]
  const picked = LANES.findIndex((l) => b[l] === true)
  if (picked >= 0) p.case = picked
  return p
}

const fits = (w: World, p: Known) =>
  Object.entries(p).every(([k, v]) =>
    k === 'case' ? w.lane === v : w[k as keyof World] === v
  )

function determined(p: Known): boolean | null {
  const vs = new Set(
    worlds()
      .filter((w) => fits(w, p))
      .map(rule)
  )
  return vs.size === 1 ? [...vs][0] : null
}

const answersOf = (q: Q) => (q === 'case' ? [0, 1, 2] : [true, false])

const memo = new Map<string, { worst: number; best: number }>()
function cost(p: Known): { worst: number; best: number } {
  if (determined(p) !== null) return { worst: 0, best: 0 }
  const k = JSON.stringify(Object.entries(p).sort())
  const hit = memo.get(k)
  if (hit) return hit
  let worst = Infinity
  let best = Infinity
  for (const q of QS.filter((q) => !(q in p))) {
    const cs = answersOf(q).map((a) => cost({ ...p, [q]: a }))
    worst = Math.min(worst, 1 + Math.max(...cs.map((c) => c.worst)))
    best = Math.min(best, 1 + Math.min(...cs.map((c) => c.best)))
  }
  const r = { worst, best }
  memo.set(k, r)
  return r
}

const atom = (q: keyof typeof ATOMS): QueryAtom => ({
  unique: 0,
  atomId: ATOMS[q],
  label: q,
})
const CHOICE = {
  choiceId: 4,
  label: 'employment type',
  lanes: LANES.map((atomId, index) => ({
    unique: 20 + index,
    atomId,
    label: ['full-time', 'part-time', 'OTHERWISE'][index],
    index,
  })),
}

function plan(bindings: Record<string, boolean>): QueryPlanResponse {
  const p = fromBindings(bindings)
  const d = determined(p)
  const qs = d === null ? QS.filter((q) => !(q in p)) : []
  let next: Q | undefined
  let pick = { worst: Infinity, best: Infinity }
  for (const q of qs) {
    const cs = answersOf(q).map((a) => cost({ ...p, [q]: a }))
    const w = 1 + Math.max(...cs.map((c) => c.worst))
    const b = 1 + Math.min(...cs.map((c) => c.best))
    if (w < pick.worst || (w === pick.worst && b < pick.best)) {
      next = q
      pick = { worst: w, best: b }
    }
  }
  const ranked: QueryAtom[] = qs.flatMap((q) =>
    q === 'case'
      ? LANES.map((atomId) => ({ unique: 0, atomId, label: atomId }))
      : [atom(q)]
  )
  return {
    determined: d,
    stillNeeded: ranked,
    ranked,
    inputs: [],
    asks: [],
    impact: {},
    impactByAtomId: {},
    note: '',
    choices: qs.includes('case') ? [CHOICE] : [],
    route:
      next === undefined
        ? null
        : {
            next:
              next === 'case'
                ? { kind: 'choice', choiceId: 4 }
                : { kind: 'atom', atom: atom(next) },
            atMost: pick.worst,
            atLeast: pick.best,
            exact: true,
          },
  }
}

const backend: AskBackend = { plan: async (b) => plan(b) }

function asked(m: AskModel): AskQuestion {
  const s = m.state
  if (s.kind !== 'asking') throw new Error(`not asking: ${s.kind}`)
  return s.question
}

describe('AskModel', () => {
  it("asks the route's question, and a CONSIDER as one question with its cases", async () => {
    const m = new AskModel(backend)
    await m.refresh()
    const s = m.state
    expect(s.kind).toBe('asking')
    if (s.kind !== 'asking') return
    expect(s.number).toBe(1)
    expect(s.count?.exact).toBe(true)
    const q = s.question
    const expected = plan({}).route!.next
    if (expected.kind === 'choice') {
      expect(q.kind).toBe('choice')
      if (q.kind === 'choice')
        expect(q.lanes.map((l) => l.label)).toEqual([
          'full-time',
          'part-time',
          'OTHERWISE',
        ])
    } else expect(q.key).toBe(expected.atom.atomId)
  })

  it('answering a CONSIDER binds every case', async () => {
    const m = new AskModel({
      plan: async (b) => {
        const r = plan(b)
        // ask the CONSIDER first
        if (!Object.keys(b).length)
          r.route = { ...r.route!, next: { kind: 'choice', choiceId: 4 } }
        return r
      },
    })
    await m.refresh()
    expect(asked(m).kind).toBe('choice')
    await m.answer(1)
    expect(m.bindings()).toEqual({
      'atom-20': false,
      'atom-21': true,
      'atom-22': false,
    })
    expect(m.answersForLadder().get('atom-21')).toBe('TrueV')
    expect(m.answersForLadder().get('atom-20')).toBe('FalseV')
  })

  it('never needs more questions than it promised, whatever the answers', async () => {
    const first = new AskModel(backend)
    await first.refresh()
    const s0 = first.state
    if (s0.kind !== 'asking') throw new Error('expected a question')
    const promised = s0.count!.atMost
    for (const w of worlds()) {
      const m = new AskModel(backend)
      await m.refresh()
      let n = 0
      while (m.state.kind === 'asking') {
        const q = asked(m)
        const name =
          q.kind === 'choice'
            ? 'case'
            : (Object.keys(ATOMS) as Q[]).find(
                (k) => ATOMS[k as keyof typeof ATOMS] === q.key
              )!
        await m.answer(
          name === 'case' ? w.lane : (w[name as keyof World] as boolean)
        )
        n++
        expect(n).toBeLessThanOrEqual(promised)
      }
      expect(m.state).toEqual({ kind: 'decided', holds: rule(w) })
      expect(m.steps.length).toBe(n)
    }
  })

  it('a skipped question comes back once nothing else is left', async () => {
    const m = new AskModel(backend)
    await m.refresh()
    const skipped = asked(m).key
    m.skip()
    expect(asked(m).key).not.toBe(skipped)
    // answer everything else "yes" / the first case until only the skipped one is left
    for (
      let i = 0;
      i < 10 && m.state.kind === 'asking' && asked(m).key !== skipped;
      i++
    )
      await m.answer(asked(m).kind === 'choice' ? 1 : true)
    if (m.state.kind === 'asking') {
      expect(asked(m).key).toBe(skipped)
      const s = m.state
      expect(s.wasSkipped).toBe(true)
    }
  })

  it('Change asks that question again', async () => {
    const m = new AskModel(backend)
    await m.refresh()
    const q1 = asked(m)
    await m.answer(q1.kind === 'choice' ? 0 : true)
    expect(asked(m).key).not.toBe(q1.key)
    await m.change(q1.key)
    expect(asked(m).key).toBe(q1.key)
    expect(m.steps.length).toBe(0)
    const s = m.state
    expect(s.kind === 'asking' && s.count).toBeFalsy()
  })

  it('an answer that settles the rule ends it', async () => {
    const m = new AskModel({
      plan: async (b) => {
        const r = plan(b)
        if (!Object.keys(b).length)
          r.route = {
            ...r.route!,
            next: { kind: 'atom', atom: atom('served') },
          }
        return r
      },
    })
    await m.refresh()
    expect(asked(m).key).toBe(ATOMS.served)
    await m.answer(false)
    expect(m.state).toEqual({ kind: 'decided', holds: false })
    await m.restart()
    expect(m.steps.length).toBe(0)
    expect(m.state.kind).toBe('asking')
  })

  it('says when the rule is declined', async () => {
    const decline: QueryPlanDecline = {
      kind: 'declined',
      error: 'The rule may refuse to answer.',
      rule: 'r',
      reasons: [],
    }
    const m = new AskModel({ plan: async () => decline })
    await m.refresh()
    expect(m.state).toEqual({
      kind: 'declined',
      sentence: 'The rule may refuse to answer.',
    })
  })

  it('reports a failed plan, and tries again', async () => {
    let fail = true
    const m = new AskModel({
      plan: async (b) => {
        if (fail) throw new Error('no server')
        return plan(b)
      },
    })
    await m.refresh()
    expect(m.state).toEqual({ kind: 'error', message: 'no server' })
    fail = false
    await m.refresh()
    expect(m.state.kind).toBe('asking')
  })

  it('a slow, older plan does not overwrite a newer one', async () => {
    const releases: (() => void)[] = []
    const m = new AskModel({
      plan: (b) =>
        new Promise((resolve) => releases.push(() => resolve(plan(b)))),
    })
    const first = m.refresh()
    const second = m.refresh()
    releases[1]()
    await second
    const after = m.state
    releases[0]()
    await first
    expect(m.state).toBe(after)
  })

  it('tells the view when it changes', async () => {
    const m = new AskModel(backend)
    let calls = 0
    const off = m.subscribe(() => calls++)
    await m.refresh()
    expect(calls).toBe(2) // loading, then the question
    off()
    await m.refresh()
    expect(calls).toBe(2)
  })

  it("offers a CONSIDER's missing cases, and one of them rules every lane out", async () => {
    // The same rule, but the CONSIDER leaves out `intern`.
    const partial: AskBackend = {
      plan: async (b) => {
        const r = plan(b)
        return {
          ...r,
          choices: (r.choices ?? []).map((c) => ({
            ...c,
            missing: ['`intern`'],
          })),
        }
      },
    }
    const m = new AskModel(partial)
    await m.refresh()
    let q = asked(m)
    while (q.kind !== 'choice') {
      await m.answer(true)
      q = asked(m)
    }
    expect(choiceOptions(q)).toEqual([
      'full-time',
      'part-time',
      'OTHERWISE',
      'intern',
    ])
    await m.answer(3)
    const b = m.bindings()
    expect(LANES.map((l) => b[l])).toEqual([false, false, false])
    expect(answerText(m.steps.at(-1)!)).toBe('intern')
  })

  it('never asks an answered question again, though the plan still asks for it', async () => {
    // A plan that has not taken the answer in: the same route every time.
    const deaf: AskBackend = { plan: async () => plan({}) }
    const m = new AskModel(deaf)
    await m.refresh()
    const asked: string[] = []
    for (let i = 0; i < 12 && m.state.kind === 'asking'; i++) {
      const q = m.state.question
      expect(asked).not.toContain(q.key)
      asked.push(q.key)
      await m.answer(q.kind === 'choice' ? 0 : true)
    }
    // every question once, then nothing left to ask
    expect(asked).toHaveLength(QS.length)
    expect(m.state.kind).toBe('stuck')
  })
})
