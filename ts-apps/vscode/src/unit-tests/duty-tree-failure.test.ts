/** What the Duty tree tab shows when the server draws no tree: its sentence, and not the tree
 *  of a contract that the file no longer says. */
import { test, describe } from 'node:test'
import * as assert from 'node:assert/strict'
import {
  dutyTreeAfter,
  type DutyTree,
  type DutyTreeFailure,
  type DutyTreeInfo,
} from 'jl4-client-rpc'
import { notDrawn } from '../duty-tree-failure.js'

const at = { uri: 'file:///lease.l4', file: 'lease.l4' }
const tree: DutyTree = {
  rule: '`the lease`',
  title: '`the lease` MEANS',
  line: 3,
  file: null,
  clock: { kind: 'number', zone: null },
  root: { id: 0, kind: 'fulfilled' },
  traces: [],
  run: null,
}
const drawn: DutyTreeInfo = { ...at, tree }

/** An error of the language server, as the client has it. */
const failed = (message: string, data?: DutyTreeFailure) =>
  Object.assign(new Error(message), { code: -32803, data })
const refusal =
  'The duty tree does not show this contract yet: it uses EVERY (line 12).'
const unread = failed('the file no longer has this rule', { unread: true })

/** What the tab shows after `e`, when it showed `now`. */
const after = (now: DutyTreeInfo | undefined, e: unknown, edited: boolean) =>
  dutyTreeAfter(now, { ...at, ...notDrawn(e, edited) })

describe('a duty tree that is not drawn', () => {
  test('a contract that cannot be shown: the sentence of the server, and no tree', () => {
    for (const edited of [false, true])
      for (const now of [undefined, drawn]) {
        const shown = after(now, failed(refusal), edited)
        assert.equal(shown.tree, null)
        assert.equal(shown.why, refusal)
      }
  })

  test('an edit that leaves the rule unread: the tree stays, with the sentence', () => {
    const shown = after(drawn, unread, true)
    assert.equal(shown.tree, tree)
    assert.equal(shown.why, unread.message)
    // another such edit, and then one that can be read
    assert.equal(after(shown, unread, true).tree, tree)
    assert.deepEqual(dutyTreeAfter(shown, drawn), drawn)
  })

  test('a tree that is gone does not come back with an error in the file', () => {
    const gone = after(drawn, failed(refusal), true)
    const shown = after(gone, unread, true)
    assert.equal(shown.tree, null)
    assert.equal(shown.why, unread.message)
  })

  test('a rule asked for by its lens is not answered with the tree of another', () => {
    assert.equal(after(drawn, unread, false).tree, null)
  })

  test('a failure that says nothing of itself leaves no tree', () => {
    for (const e of [
      failed('Internal error'),
      new Error('x'),
      'gone',
      undefined,
    ])
      assert.equal(after(drawn, e, true).tree, null)
  })
})
