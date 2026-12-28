import { describe, expect, it } from 'vitest'
import { declinedMessage, noResultMessage } from './envelope'

describe('noResultMessage', () => {
  it('gives the message of an evaluation that stopped with an error', () => {
    expect(
      noResultMessage({
        tag: 'Error',
        contents: { tag: 'InterpreterError', contents: 'Parameter x: missing' },
      })
    ).toBe('Parameter x: missing')
  })

  it('gives the reason of a rule that refused: a refusal is an answer with no result', () => {
    expect(
      noResultMessage({
        tag: 'Refused',
        contents: {
          tag: 'EvaluatorRefused',
          contents: 'this schedule is not encoded for years before 2000',
          presumed: [],
        },
        report: 'default',
      })
    ).toBe('this schedule is not encoded for years before 2000')
  })

  it('still reads a refusal tagged Error, as the service wrote one before', () => {
    expect(
      noResultMessage({
        tag: 'Error',
        contents: { tag: 'EvaluatorRefused', contents: 'not modelled' },
      })
    ).toBe('not modelled')
  })

  it('says something when the text is missing', () => {
    expect(noResultMessage({ tag: 'Error' })).toBe(
      'The rules service reported an error.'
    )
    expect(noResultMessage({ tag: 'Refused', contents: {} })).toBe(
      'The rules decline to answer.'
    )
  })

  it('has nothing to say about an answer', () => {
    expect(
      noResultMessage({
        tag: 'SimpleResponse',
        contents: { result: { value: true }, presumed: [] },
      })
    ).toBeUndefined()
  })
})

describe('declinedMessage', () => {
  const sentence =
    'No query plan for `can this company raise`: it may refuse to answer, with the reason "YMD: that month has no such day in that year".'

  it('gives the service’s own sentence for a rule that may refuse, not a generic error', () => {
    expect(
      declinedMessage({
        error: sentence,
        kind: 'declined',
        rule: '`can this company raise`',
        reasons: ['YMD: that month has no such day in that year'],
      })
    ).toBe(sentence)
  })

  it('gives nothing for a plan, an error envelope, or an error that is not a decline', () => {
    expect(
      declinedMessage({ verdict: 'Undetermined', ranked: [] })
    ).toBeUndefined()
    expect(
      declinedMessage({ tag: 'Error', contents: { contents: 'x' } })
    ).toBeUndefined()
    expect(declinedMessage({ error: 'too big to draw' })).toBeUndefined()
    expect(declinedMessage({ kind: 'declined' })).toBeUndefined()
  })
})
