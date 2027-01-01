import { describe, expect, test } from 'vitest'
import { splitLeadingBlock, withLeadingBlock } from 'jl4-client-rpc'
import { GET_STARTED } from './get-started'

describe('the Get started buttons', () => {
  test('each sends its instructions in a tag of its own', () => {
    const blocks = GET_STARTED.map((s) => s.instructions({ commons: false }))
    expect(blocks.map((b) => [b.tag, b.label])).toEqual([
      ['review-instructions', 'Legalese Debug (beta)'],
      ['solve-instructions', 'Rule Solver'],
      ['toolset-instructions', 'Compliance Toolset'],
    ])
  })

  test('the user sees the label and their own words', () => {
    for (const seed of GET_STARTED) {
      const block = seed.instructions({ commons: true })
      expect(splitLeadingBlock(withLeadingBlock(block, seed.prompt))).toEqual({
        label: block.label,
        rest: seed.prompt,
      })
    }
  })

  test('the review names Commons only when it is connected', () => {
    const review = GET_STARTED[0]!.instructions
    expect(review({ commons: true }).text).toContain('Legalese Commons')
    expect(review({ commons: false }).text).not.toContain('Commons')
    expect(review({ commons: true }).text.match(/^\d+\. /gm)).toHaveLength(12)
  })
})
