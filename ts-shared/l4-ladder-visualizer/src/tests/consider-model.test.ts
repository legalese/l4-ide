/** LadderModel with a CONSIDER: picking a case, undo, answers by atomId, moot boxes, declining. */
import { describe, expect, it } from 'vitest'
import type { UBoolValue } from '@repo/ladder-core'
import { LadderModel } from '../lib/model/ladder-model.js'
import { lampOf } from '../lib/view/verdict.js'
import { deps, internLeftOut, sickLeave } from './fixtures.js'

// ids in the fixture
const SERVED = 3
const FULL = 5
const PART = 7
const OTHER = 9
const CERT = 12

async function model() {
  const m = new LadderModel(sickLeave, deps)
  await m.recompute()
  return m
}

describe('LadderModel: CONSIDER', () => {
  it('knows its case chips', async () => {
    const m = await model()
    expect([FULL, PART, OTHER].map((c) => m.isChip(c))).toEqual([
      true,
      true,
      true,
    ])
    expect(m.isChip(SERVED)).toBe(false)
  })

  it('counts a CONSIDER as one question', async () => {
    const m = await model()
    // served, the CONSIDER, the part-time condition, certificate, short absence
    expect(m.questionsLeft).toBe(5)
  })

  it('picking a case rules the others out', async () => {
    const m = await model()
    expect(m.answer(PART, 'TrueV')).toBe(true)
    await m.recompute()
    expect([FULL, PART, OTHER].map((c) => m.answerOf(c))).toEqual([
      'FalseV',
      'TrueV',
      'FalseV',
    ])
    expect(m.answers()).toEqual(
      new Map([
        ['atom-20', 'FalseV'],
        ['atom-21', 'TrueV'],
        ['atom-22', 'FalseV'],
      ])
    )
  })

  it('"not sure" on the picked case clears the pick', async () => {
    const m = await model()
    m.answer(FULL, 'TrueV')
    m.answer(FULL, 'UnknownV')
    await m.recompute()
    expect([FULL, PART, OTHER].map((c) => m.answerOf(c))).toEqual([
      'UnknownV',
      'UnknownV',
      'UnknownV',
    ])
  })

  it('decides through the picked lane', async () => {
    const m = await model()
    m.answer(SERVED, 'TrueV')
    m.answer(FULL, 'TrueV')
    m.answer(CERT, 'TrueV')
    await m.recompute()
    expect(m.shownVerdict).toBe('Holds')
    expect(m.questionsLeft).toBe(0)
  })

  it('OTHERWISE leads to FALSE', async () => {
    const m = await model()
    m.answer(OTHER, 'TrueV')
    await m.recompute()
    expect(m.shownVerdict).toBe('Fails')
  })

  it('undo takes the last answer back', async () => {
    const m = await model()
    expect(m.canUndo).toBe(false)
    m.answer(SERVED, 'TrueV')
    m.answer(PART, 'TrueV')
    expect(m.undo()).toBe(true)
    await m.recompute()
    expect(m.answerOf(PART)).toBe('UnknownV')
    expect(m.answerOf(FULL)).toBe('UnknownV')
    expect(m.answerOf(SERVED)).toBe('TrueV')
    expect(m.undo()).toBe(true)
    expect(m.canUndo).toBe(false)
  })

  it('an answer that changes nothing is not an undo step', async () => {
    const m = await model()
    m.answer(SERVED, 'TrueV')
    expect(m.answer(SERVED, 'TrueV')).toBe(false)
    m.undo()
    expect(m.canUndo).toBe(false)
  })

  it('fades what can no longer matter', async () => {
    const m = await model()
    m.answer(SERVED, 'FalseV')
    await m.recompute()
    expect(m.shownVerdict).toBe('Fails')
    expect(m.moot.has(CERT)).toBe(true)
    expect(m.moot.has(PART)).toBe(true)
    expect(m.moot.has(SERVED)).toBe(false)
  })

  it('a new model for the same rule takes the answers over', async () => {
    const a = await model()
    a.answer(SERVED, 'TrueV')
    a.answer(FULL, 'TrueV')
    a.answer(CERT, 'TrueV')
    const b = new LadderModel(sickLeave, deps)
    b.applyAnswers(a.answers())
    await b.recompute()
    expect(b.shownVerdict).toBe('Holds')
  })

  it('a declined rule gives no verdict and counts no questions', async () => {
    const m = await model()
    m.setDeclined('the rule may refuse to answer')
    expect(m.shownVerdict).toBeUndefined()
    expect(m.questionsLeft).toBeUndefined()
    expect(m.moot.size).toBe(0)
  })
})

describe('LadderModel: a case the CONSIDER has no branch for', () => {
  async function leftOut(answers: Array<[string, UBoolValue]>) {
    const m = new LadderModel(internLeftOut, deps)
    m.applyAnswers(new Map(answers))
    await m.recompute()
    return m
  }
  const lamp = (m: LadderModel) =>
    lampOf(m.shownVerdict, m.questionsLeft, m.declined, m.stopsAt)

  it('says evaluation stops there, as the Interview does', async () => {
    // the Interview hands over every case it names as FALSE
    const m = await leftOut([
      ['atom-20', 'FalseV'],
      ['atom-21', 'FalseV'],
    ])
    expect(m.verdict).toBe('Fails')
    expect(m.stopsAt).toEqual({
      scrutinee: 'employment type',
      missing: ['intern'],
    })
    expect(m.shownVerdict).toBeUndefined()
    expect(m.questionsLeft).toBe(0)
    expect(lamp(m)).toEqual({
      tone: 'unk',
      label: 'no answer',
      detail: 'no branch for intern',
    })
  })

  it('settles nothing on a FALSE after the CONSIDER, which is reached first', async () => {
    const m = await leftOut([['atom-12', 'FalseV']])
    expect(m.verdict).toBe('Fails')
    expect(m.stopsAt).toBeUndefined()
    expect(m.shownVerdict).toBe('Undetermined')
    // the CONSIDER is still worth asking, and is not faded
    expect(m.questionsLeft).toBe(1)
    expect(m.moot.has(5)).toBe(false)
    expect(lamp(m).label).toBe('not decided')
  })

  it('decides as before once a case with a branch is picked', async () => {
    const m = await leftOut([
      ['atom-20', 'TrueV'],
      ['atom-21', 'FalseV'],
      ['atom-12', 'TrueV'],
    ])
    expect(m.stopsAt).toBeUndefined()
    expect(m.shownVerdict).toBe('Holds')
  })
})
