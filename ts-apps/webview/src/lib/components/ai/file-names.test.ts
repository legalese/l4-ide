import { describe, expect, test } from 'vitest'
import { copiedFileNames, fileNameOf } from 'jl4-client-rpc'

describe('how the chat names files', () => {
  test('a path shows only its file name', () => {
    expect(fileNameOf('subjects/sg/tax/ita-tax.l4')).toBe('ita-tax.l4')
    expect(fileNameOf('/Users/me/rules/ita-tax.l4')).toBe('ita-tax.l4')
    expect(fileNameOf('C:\\rules\\ita-tax.l4')).toBe('ita-tax.l4')
    expect(fileNameOf('ita-tax.l4')).toBe('ita-tax.l4')
  })

  test('a folder shows its own name', () => {
    expect(fileNameOf('subjects/sg/')).toBe('sg')
    expect(fileNameOf('.')).toBe('.')
    expect(fileNameOf('/')).toBe('/')
  })

  test('a web address stays whole', () => {
    const url = 'https://example.com/acts/tax.l4'
    expect(fileNameOf(url)).toBe(url)
    expect(copiedFileNames(url, 'acts/tax.l4')).toBe(`${url} → tax.l4`)
  })

  test('a copy or move names both files, or one that keeps its name', () => {
    expect(copiedFileNames('a/draft.l4', 'a/final.l4')).toBe(
      'draft.l4 → final.l4'
    )
    expect(copiedFileNames('a/tax.l4', 'b/tax.l4')).toBe('tax.l4')
  })
})
