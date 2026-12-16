/**
 * Calls drawn open: a call of another rule of the file carries that rule's body (`expansion`),
 * with the call's arguments in place. The ladder draws it in a frame named for the call as
 * written, works its value out from the body, and can fold it to one box.
 */
import { describe, expect, it } from 'vitest'
import { nodeValues } from '@repo/ladder-core'
import type { FunDecl as VizFunDecl, IRExpr } from '@repo/viz-expr'
import { LadderModel } from '../lib/model/ladder-model.js'
import { look, type Measure } from '../lib/view/look.js'
import { lampOf } from '../lib/view/verdict.js'
import { and, deps, iid, nm, ubool } from './fixtures.js'

const mono: Measure = (t, f) =>
  t.length * (f === 'small' || f === 'pre' || f === 'tab' ? 6 : 7)

/** `` reader `is in good standing` `` opened: its body is two more questions. */
const goodStanding = (id: number): IRExpr => ({
  $type: 'UBoolVar',
  id: iid(id),
  name: nm('reader `is in good standing`', 20),
  value: 'UnknownV',
  canInline: false,
  atomId: 'atom-20',
  expansion: and(id + 1, [
    ubool(id + 2, 40, "reader's `has paid the annual fee`"),
    ubool(id + 3, 41, "reader's `has no late fine`"),
  ]),
})

const CALL = 2
const PAID = 4
const NO_FINE = 5
const OPEN = 6

const readingRoom: VizFunDecl = {
  $type: 'FunDecl',
  id: iid(100),
  name: nm('may enter the reading room', 1),
  params: [nm('reader', 2)],
  head: 'reader `may enter the reading room`',
  line: 12,
  body: and(1, [
    goodStanding(CALL),
    ubool(OPEN, 42, '`the reading room is open`'),
  ]),
}

const mk = () => new LadderModel(readingRoom, deps)

function sceneOf(m: LadderModel, openable = false) {
  return look({
    fn: m.drawn,
    values: nodeValues(m.drawn.body, m.valuation),
    moot: m.moot,
    measure: mono,
    lamp: lampOf(m.shownVerdict, m.questionsLeft, m.declined),
    folded: m.folded,
    callNames: m.calls,
    openable,
  })
}

describe('a call drawn open', () => {
  it('knows the call as written, backticks and all', () => {
    const m = mk()
    expect([...m.calls]).toEqual([[CALL, 'reader `is in good standing`']])
    expect(m.head).toBe('reader `may enter the reading room`')
  })

  it('takes its value from the body it opens to', async () => {
    const m = mk()
    m.setValue(PAID, 'TrueV')
    await m.recompute()
    expect(m.valuation.get(CALL)).toBe('UnknownV')
    m.setValue(NO_FINE, 'TrueV')
    await m.recompute()
    expect(m.valuation.get(CALL)).toBe('TrueV')
    m.setValue(OPEN, 'TrueV')
    await m.recompute()
    expect(m.verdict).toBe('Holds')
  })

  it('is answered through its body; folded, as a whole', () => {
    const m = mk()
    expect(m.canAnswer(PAID)).toBe(true)
    expect(m.canAnswer(CALL)).toBe(false)
    m.toggleFold(CALL)
    expect(m.canAnswer(CALL)).toBe(true)
  })

  it('folded and answered as a whole, takes the answer, not its body', async () => {
    const m = mk()
    m.setValue(PAID, 'FalseV') // the body says no
    m.toggleFold(CALL)
    expect(m.answer(CALL, 'TrueV')).toBe(true)
    m.setValue(OPEN, 'TrueV')
    await m.recompute()
    expect(m.answerOf(CALL)).toBe('TrueV')
    expect(m.valuation.get(CALL)).toBe('TrueV')
    expect(m.verdict).toBe('Holds')
    expect(m.answers().get('atom-20')).toBe('TrueV')

    // opened again, it is answered through its body
    m.toggleFold(CALL)
    await m.recompute()
    expect(m.answerOf(CALL)).toBe('UnknownV')
    expect(m.valuation.get(CALL)).toBe('FalseV')
    expect(m.verdict).toBe('Fails')

    // undo folds it again, with the answer
    m.undo()
    await m.recompute()
    expect(m.isFolded(CALL)).toBe(true)
    expect(m.verdict).toBe('Holds')
  })

  it("takes Ask's answer to the call as a whole: folded, with that answer", async () => {
    const m = mk()
    m.applyAnswers(
      new Map([
        ['atom-20', 'TrueV'],
        ['atom-42', 'TrueV'],
      ])
    )
    await m.recompute()
    expect(m.isFolded(CALL)).toBe(true)
    expect(m.answerOf(CALL)).toBe('TrueV')
    expect(m.verdict).toBe('Holds')
    const s = sceneOf(m)
    const box = s.nodes.find((n) => n.id === CALL)
    expect(box?.kind === 'leaf' && box.folded).toBe(true)
  })

  it('is a frame headed by the call, with the mark that folds it', async () => {
    const m = mk()
    await m.recompute()
    const s = sceneOf(m)
    const frame = s.panels.find((p) => p.call)
    expect(frame?.tab).toBe('reader `is in good standing`')
    expect(frame?.foldX).toBeGreaterThan(frame!.x)
    const inner = s.nodes.filter((n) => n.id === PAID || n.id === NO_FINE)
    expect(inner).toHaveLength(2)
    for (const n of inner) {
      expect(n.x).toBeGreaterThan(frame!.x)
      expect(n.x + n.w).toBeLessThan(frame!.x + frame!.w)
    }
  })

  it('has a mark after the fold mark that opens its rule in its own tab, when the host can', async () => {
    const m = mk()
    await m.recompute()
    const plain = sceneOf(m).panels.find((p) => p.call)!
    expect(plain.openX).toBeUndefined()
    const frame = sceneOf(m, true).panels.find((p) => p.call)!
    expect(frame.openX).toBeGreaterThan(frame.foldX!)
    expect(frame.openX!).toBeLessThan(frame.x + frame.w)
  })

  it('folds to one box, and opens again; undo takes a fold back', async () => {
    const m = mk()
    m.toggleFold(CALL)
    await m.recompute()
    let s = sceneOf(m)
    expect(s.panels.some((p) => p.call)).toBe(false)
    const box = s.nodes.find((n) => n.id === CALL)
    expect(box?.kind === 'leaf' && box.folded).toBe(true)
    expect(s.nodes.some((n) => n.id === PAID)).toBe(false)

    expect(m.undo()).toBe(true)
    s = sceneOf(m)
    expect(s.panels.some((p) => p.call)).toBe(true)
    expect(s.nodes.some((n) => n.id === CALL)).toBe(false)
  })

  it('a folded box still shows the value its body has', async () => {
    const m = mk()
    m.setValue(PAID, 'FalseV')
    m.toggleFold(CALL)
    await m.recompute()
    expect(m.valuation.get(CALL)).toBe('FalseV')
    expect(m.verdict).toBe('Fails')
  })

  it('carries folds to a new drawing of the same rule, by the call as written', () => {
    const before = mk()
    before.toggleFold(CALL)
    const names = before.foldedCalls()
    expect([...names]).toEqual(['reader `is in good standing`'])

    // after an edit the ids are new
    const after = new LadderModel(
      {
        ...readingRoom,
        body: and(10, [
          goodStanding(20),
          ubool(30, 42, '`the reading room is open`'),
        ]),
      },
      deps
    )
    after.applyFolds(names)
    expect(after.isFolded(20)).toBe(true)
    expect(after.canUndo).toBe(false)
  })

  it('folds every call at once, and opens every one, as one step undo takes back', async () => {
    const m = new LadderModel(
      { ...readingRoom, body: and(1, [goodStanding(CALL), goodStanding(10)]) },
      deps
    )
    expect(m.foldAll(true)).toBe(true)
    expect([...m.folded].sort((a, b) => a - b)).toEqual([CALL, 10])
    expect(m.foldAll(true)).toBe(false) // nothing left to fold

    // opened, a call loses its answer as a whole
    m.answer(CALL, 'TrueV')
    expect(m.foldAll(false)).toBe(true)
    expect(m.folded.size).toBe(0)
    expect(m.answerOf(CALL)).toBe('UnknownV')
    expect(m.foldAll(false)).toBe(false)

    // one undo folds both again, with the answer
    m.undo()
    await m.recompute()
    expect(m.folded.size).toBe(2)
    expect(m.answerOf(CALL)).toBe('TrueV')
  })
})
