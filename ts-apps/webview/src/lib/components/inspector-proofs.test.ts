import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ProofScheduler, isAssertion, verdictSuccess } from './inspector-proofs'

describe('ProofScheduler', () => {
  let proved: number[]
  let scheduler: ProofScheduler<number>

  beforeEach(() => {
    vi.useFakeTimers()
    proved = []
    scheduler = new ProofScheduler<number>(600, (key) => proved.push(key))
  })

  afterEach(() => {
    scheduler.dispose()
    vi.useRealTimers()
  })

  it('proves what a check marked once the checks stop', () => {
    scheduler.setActive(true)
    scheduler.mark([1, 2])
    vi.advanceTimersByTime(400)
    scheduler.mark([1])
    vi.advanceTimersByTime(400)
    expect(proved).toEqual([])
    vi.advanceTimersByTime(200)
    expect(proved).toEqual([1, 2])
    vi.advanceTimersByTime(5000)
    expect(proved).toEqual([1, 2])
  })

  it('proves nothing while the Inspector is hidden, and what was marked as soon as it shows', () => {
    scheduler.mark([1])
    vi.advanceTimersByTime(5000)
    expect(proved).toEqual([])
    scheduler.setActive(true)
    expect(proved).toEqual([1])
  })

  it('stops a wait when the Inspector is hidden, and proves on showing again', () => {
    scheduler.setActive(true)
    scheduler.mark([1])
    vi.advanceTimersByTime(300)
    scheduler.setActive(false)
    vi.advanceTimersByTime(5000)
    expect(proved).toEqual([])
    scheduler.setActive(true)
    expect(proved).toEqual([1])
  })

  it('proves a section just added at once, if the Inspector is on screen', () => {
    scheduler.now(1)
    expect(proved).toEqual([])
    scheduler.setActive(true)
    expect(proved).toEqual([1])
    scheduler.now(2)
    expect(proved).toEqual([1, 2])
  })

  it('does not prove a section that is gone', () => {
    scheduler.setActive(true)
    scheduler.mark([1, 2])
    scheduler.forget(1)
    vi.advanceTimersByTime(600)
    expect(proved).toEqual([2])
  })
})

describe('isAssertion', () => {
  it('reads the first line that is not blank', () => {
    expect(isAssertion('\n  #ASSERT x EQUALS 1\n')).toBe(true)
    expect(isAssertion('#ASSERT\n  x EQUALS 1')).toBe(true)
    expect(isAssertion('#EVAL x')).toBe(false)
    expect(isAssertion('#ASSERTION x')).toBe(false)
    expect(isAssertion('')).toBe(false)
  })
})

describe('verdictSuccess', () => {
  it('colours proved as a pass, refuted and DEFECT as a failure, unknown as neither', () => {
    expect(verdictSuccess('proved')).toBe(true)
    expect(verdictSuccess('refuted')).toBe(false)
    expect(verdictSuccess('DEFECT')).toBe(false)
    expect(verdictSuccess('unknown')).toBe(null)
    expect(verdictSuccess('vacuous')).toBe(null)
    expect(verdictSuccess('a word of a later server')).toBe(null)
  })
})
