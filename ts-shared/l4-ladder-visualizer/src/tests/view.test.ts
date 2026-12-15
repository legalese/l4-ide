/** The view's pure parts: the Svelte Flow adapter, the verdict wording and arrow-key movement. */
import { describe, expect, it } from 'vitest'
import { layout, monoMetrics } from '@repo/ladder-core'
import { LadderModel } from '../lib/model/ladder-model.js'
import { sceneToFlow, type BoxData } from '../lib/view/scene-to-flow.js'
import { verdictText } from '../lib/view/verdict.js'
import { nextBox } from '../lib/view/nav.js'
import { deps, sickLeave } from './fixtures.js'

async function flowOf(answers: [number, 'TrueV' | 'FalseV'][] = []) {
  const m = new LadderModel(sickLeave, deps)
  for (const [id, v] of answers) m.answer(id, v)
  await m.recompute()
  return sceneToFlow(layout(m.drawn, m.drawSpec(), monoMetrics()))
}

const boxes = (f: Awaited<ReturnType<typeof flowOf>>) =>
  f.nodes.filter((n) => n.type === 'box').map((n) => n.data as BoxData)

describe('sceneToFlow', () => {
  it('makes one node per box, with its label, and fits them in the scene', async () => {
    const f = await flowOf()
    const bs = boxes(f)
    const labels = bs.map((b) => b.label)
    for (const l of [
      'has served 3 months',
      'full-time',
      'part-time',
      'works 2 days a week',
      'has a medical certificate',
      'is away at most 2 days',
    ])
      expect(labels).toContain(l)
    for (const n of f.nodes) {
      expect(n.position.x).toBeGreaterThanOrEqual(0)
      expect(n.position.y).toBeGreaterThanOrEqual(0)
      expect(n.position.x + (n.width ?? 0)).toBeLessThanOrEqual(f.width + 0.5)
      expect(n.position.y + (n.height ?? 0)).toBeLessThanOrEqual(f.height + 0.5)
    }
    expect(new Set(f.nodes.map((n) => n.id)).size).toBe(f.nodes.length)
  })

  it('draws the cases as chips', async () => {
    const f = await flowOf()
    const chips = boxes(f).filter((b) => b.role === 'chip')
    expect(chips.map((c) => c.id).sort()).toEqual([5, 7, 9])
    expect(f.layer.texts.some((t) => t.text.startsWith('depends on'))).toBe(
      true
    )
  })

  it('folds the lanes a pick rules out', async () => {
    const before = boxes(await flowOf()).map((b) => b.label)
    const after = boxes(await flowOf([[5, 'TrueV']])).map((b) => b.label)
    expect(before).toContain('works 2 days a week')
    expect(after).not.toContain('works 2 days a week')
    expect(after).toContain('part-time')
  })

  it('marks the made circuit', async () => {
    const f = await flowOf([
      [3, 'TrueV'],
      [5, 'TrueV'],
      [12, 'TrueV'],
    ])
    expect(f.complete).toBe(true)
    expect(f.layer.paths.some((p) => p.cls.includes('made'))).toBe(true)
  })
})

describe('verdictText', () => {
  it('says the result in words', () => {
    expect(verdictText('Holds', 0).text).toBe('Holds')
    expect(verdictText('Fails', 0).text).toBe('Does not hold')
    expect(verdictText('Complies', 0).text).toBe('Complies')
    expect(verdictText('InBreach', 0).text).toBe('In breach')
    expect(verdictText('NotApplicable', 0).text).toBe('Does not apply')
  })
  it('counts the questions left', () => {
    expect(verdictText('Undetermined', 1)).toEqual({
      text: 'Not decided',
      detail: '1 question left',
      tone: 'open',
    })
    expect(verdictText('Undetermined', 3).detail).toBe('3 questions left')
    expect(verdictText('Undetermined', undefined).detail).toBeUndefined()
  })
  it('a declined rule gives no answer, and says why', () => {
    expect(verdictText(undefined, undefined, 'It may refuse.')).toEqual({
      text: 'No answer',
      detail: 'It may refuse.',
      tone: 'declined',
    })
  })
})

describe('nextBox', () => {
  const grid = [
    { id: 'a', x: 0, y: 0, width: 10, height: 10 },
    { id: 'b', x: 50, y: 0, width: 10, height: 10 },
    { id: 'c', x: 50, y: 40, width: 10, height: 10 },
    { id: 'd', x: 100, y: 45, width: 10, height: 10 },
  ]
  it('starts at the leftmost box', () => {
    expect(nextBox(grid, undefined, 'right')).toBe('a')
  })
  it('prefers a box in line', () => {
    expect(nextBox(grid, 'a', 'right')).toBe('b')
    expect(nextBox(grid, 'b', 'down')).toBe('c')
    expect(nextBox(grid, 'c', 'right')).toBe('d')
    expect(nextBox(grid, 'c', 'up')).toBe('b')
  })
  it('stays put at the edge', () => {
    expect(nextBox(grid, 'a', 'left')).toBeUndefined()
  })
})
