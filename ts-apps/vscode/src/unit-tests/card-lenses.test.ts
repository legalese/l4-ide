/** Which of a file's code lenses go on an export's card in the Exports tab. */
import { test } from 'node:test'
import * as assert from 'node:assert/strict'
import { cardLenses, type LspCodeLens } from '../card-lenses.js'

/** The lenses above one rule, as jl4-lsp sends them: all on the rule's first line (from 1). */
const above = (line: number, commands: [string, string?][]): LspCodeLens[] =>
  commands.map(([command, exportName]) => ({
    range: { start: { line: line - 1 } },
    command: {
      title: command,
      command,
      arguments: [{ uri: 'file:///a.l4', version: 1 }, exportName ?? { line }],
    },
  }))

const preview = 'l4.showDeployPreview'
const graph = 'l4.visualize'
const interview = 'l4.askMe'

const shown = (fn: { name: string; srcLine?: number }, lenses: LspCodeLens[]) =>
  cardLenses(fn, lenses).map((l) => [l.command, l.arguments[1]])

test('a rule whose name is below its GIVEN gets its own lenses, without the deploy preview', () => {
  const lenses = [
    ...above(1, [[graph]]), // not exported
    ...above(5, [[preview, 'may vote'], [graph], [interview]]),
    ...above(20, [[preview, 'the fee'], [interview]]),
  ]
  assert.deepEqual(shown({ name: 'may vote', srcLine: 9 }, lenses), [
    [graph, { line: 5 }],
    [interview, { line: 5 }],
  ])
  assert.deepEqual(shown({ name: 'the fee', srcLine: 21 }, lenses), [
    [interview, { line: 20 }],
  ])
})

test('of two exports with one name, each gets the lenses nearest above it', () => {
  const lenses = [
    ...above(1, [[preview, 'may vote'], [graph]]),
    ...above(10, [[preview, 'may vote'], [graph]]),
  ]
  assert.deepEqual(shown({ name: 'may vote', srcLine: 3 }, lenses), [
    [graph, { line: 1 }],
  ])
  assert.deepEqual(shown({ name: 'may vote', srcLine: 12 }, lenses), [
    [graph, { line: 10 }],
  ])
})

test('no lenses: a file with errors, or a rule the deploy leaves out', () => {
  assert.deepEqual(shown({ name: 'may vote', srcLine: 3 }, []), [])
  assert.deepEqual(
    shown({ name: 'may vote', srcLine: 3 }, above(1, [[graph]])),
    []
  )
})
