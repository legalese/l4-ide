import { describe, expect, test } from 'vitest'
import {
  promptWords,
  splitLeadingBlock,
  withLeadingBlock,
} from 'jl4-client-rpc'

describe('splitLeadingBlock', () => {
  test('a leading block becomes its tag name and the rest', () => {
    expect(
      splitLeadingBlock(
        '<instructions>\nReview the draft.\nWrite short comments.\n</instructions>\n\nI act for the buyer.'
      )
    ).toEqual({ label: 'instructions', rest: 'I act for the buyer.' })
  })

  test('a label names it in place of the tag', () => {
    expect(
      splitLeadingBlock(
        '<instructions label="Contract review">\nx\n</instructions>\n\nWords.'
      )
    ).toEqual({ label: 'Contract review', rest: 'Words.' })
  })

  test('whitespace before the block', () => {
    expect(
      splitLeadingBlock('\n  \t<brief label="Brief">\nx\n</brief>\n\nWords.')
    ).toEqual({ label: 'Brief', rest: 'Words.' })
  })

  test('other attributes around the label', () => {
    expect(
      splitLeadingBlock(
        '<brief kind="x" label="Brief" version="2">\nhidden\n</brief>\nWords.'
      )
    ).toEqual({ label: 'Brief', rest: 'Words.' })
  })

  test('an empty label, or none, names it by the tag', () => {
    expect(splitLeadingBlock('<brief label="  ">x</brief>Words.')?.label).toBe(
      'brief'
    )
    expect(
      splitLeadingBlock('<brief data-label="Brief">x</brief>Words.')?.label
    ).toBe('brief')
  })

  test('the label is unescaped', () => {
    expect(
      splitLeadingBlock(
        '<brief label="Terms &amp; &quot;conditions&quot;">x</brief>Words.'
      )?.label
    ).toBe('Terms & "conditions"')
  })

  test('nothing after the block leaves no words', () => {
    expect(splitLeadingBlock('<brief>\nx\n</brief>\n')).toEqual({
      label: 'brief',
      rest: '',
    })
  })

  test('the words keep their own indentation and line breaks', () => {
    expect(splitLeadingBlock('<brief>x</brief>\n\n  one\n\ntwo')?.rest).toBe(
      '  one\n\ntwo'
    )
  })

  test('a block that is not first, or not closed, is shown as written', () => {
    expect(splitLeadingBlock('Words. <brief>x</brief>')).toBeNull()
    expect(splitLeadingBlock('\nWords.\n<brief>x</brief>')).toBeNull()
    expect(splitLeadingBlock('<brief>\nx\nWords.')).toBeNull()
    expect(splitLeadingBlock('<brief>x</other>Words.')).toBeNull()
  })

  test('plain text is shown as written', () => {
    expect(splitLeadingBlock('Check clause 5.')).toBeNull()
    expect(splitLeadingBlock('a < b and c > d')).toBeNull()
    expect(splitLeadingBlock('')).toBeNull()
  })
})

describe('withLeadingBlock', () => {
  test('what it writes is read back', () => {
    const prompt = withLeadingBlock(
      { tag: 'brief', label: 'Terms & "conditions" <1>', text: 'One.\n\nTwo.' },
      'I act for the buyer.\n\nMind clause 5.'
    )
    expect(prompt).toContain('>\nOne.\n\nTwo.\n</brief>\n\n')
    expect(splitLeadingBlock(prompt)).toEqual({
      label: 'Terms & "conditions" <1>',
      rest: 'I act for the buyer.\n\nMind clause 5.',
    })
  })
})

describe('promptWords', () => {
  test("a prompt's words, without the block", () => {
    expect(promptWords('<brief label="B">x</brief>\n\nWords.')).toBe('Words.')
    expect(promptWords('Words.')).toBe('Words.')
  })

  test('the label when there are none', () => {
    expect(promptWords('<brief label="B">x</brief>\n\n')).toBe('B')
  })
})
