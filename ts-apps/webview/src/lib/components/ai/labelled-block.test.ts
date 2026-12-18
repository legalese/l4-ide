import { describe, expect, test } from 'vitest'
import { splitLabelledBlock } from './labelled-block'

describe('splitLabelledBlock', () => {
  test('a leading block with a label becomes the label and the rest', () => {
    expect(
      splitLabelledBlock(
        '<instructions label="Contract review">\nReview the draft.\nWrite short comments.\n</instructions>\n\nI act for the buyer.'
      )
    ).toEqual({ label: 'Contract review', rest: 'I act for the buyer.' })
  })

  test('whitespace before the block', () => {
    expect(
      splitLabelledBlock('\n  \t<brief label="Brief">\nx\n</brief>\n\nWords.')
    ).toEqual({ label: 'Brief', rest: 'Words.' })
  })

  test('other attributes around the label', () => {
    expect(
      splitLabelledBlock(
        '<brief kind="x" label="Brief" version="2">\nhidden\n</brief>\nWords.'
      )
    ).toEqual({ label: 'Brief', rest: 'Words.' })
  })

  test('the label is unescaped', () => {
    expect(
      splitLabelledBlock(
        '<brief label="Terms &amp; &quot;conditions&quot;">x</brief>Words.'
      )?.label
    ).toBe('Terms & "conditions"')
  })

  test('nothing after the block leaves no words', () => {
    expect(splitLabelledBlock('<brief label="Brief">\nx\n</brief>\n')).toEqual({
      label: 'Brief',
      rest: '',
    })
  })

  test('the words keep their own indentation and line breaks', () => {
    expect(
      splitLabelledBlock('<brief label="Brief">x</brief>\n\n  one\n\ntwo')?.rest
    ).toBe('  one\n\ntwo')
  })

  test('a block without a label is shown as written', () => {
    expect(splitLabelledBlock('<brief>\nx\n</brief>\n\nWords.')).toBeNull()
    expect(splitLabelledBlock('<brief label="  ">x</brief>Words.')).toBeNull()
    expect(
      splitLabelledBlock('<brief data-label="Brief">x</brief>Words.')
    ).toBeNull()
  })

  test('a block that is not first, or not closed, is shown as written', () => {
    expect(
      splitLabelledBlock('Words. <brief label="Brief">x</brief>')
    ).toBeNull()
    expect(
      splitLabelledBlock('\nWords.\n<brief label="Brief">x</brief>')
    ).toBeNull()
    expect(splitLabelledBlock('<brief label="Brief">\nx\nWords.')).toBeNull()
    expect(
      splitLabelledBlock('<brief label="Brief">x</other>Words.')
    ).toBeNull()
  })

  test('plain text and other markup are shown as written', () => {
    expect(splitLabelledBlock('Check clause 5.')).toBeNull()
    expect(splitLabelledBlock('<b>Bold</b> words')).toBeNull()
    expect(splitLabelledBlock('')).toBeNull()
  })
})
