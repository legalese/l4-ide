import { describe, expect, it } from 'vitest'
import { noResultMessage } from './envelope'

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
