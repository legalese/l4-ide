import { test, describe } from 'node:test'
import * as assert from 'node:assert/strict'
import {
  PREINSTALLED_MCP_SERVERS,
  addPreinstalled,
} from '../ai/mcp-preinstalled.js'

const commons = { type: 'http', url: 'https://commons.example/' }
const pre = { Commons: commons }

describe('addPreinstalled', () => {
  test('adds a preinstalled server once', () => {
    const first = addPreinstalled({}, [], pre)
    assert.deepEqual(first.own, { Commons: commons })
    assert.deepEqual(first.added, ['Commons'])
    assert.deepEqual(first.offered, ['Commons'])

    const again = addPreinstalled(first.own, first.offered, pre)
    assert.deepEqual(again.added, [])
    assert.deepEqual(again.own, first.own)
  })

  test('does not bring back a server the user removed', () => {
    const r = addPreinstalled({}, ['Commons'], pre)
    assert.deepEqual(r.own, {})
    assert.deepEqual(r.added, [])
  })

  test('keeps a server of the same name or URL the user has', () => {
    const mine = { type: 'http', url: 'https://mine.example/' }
    const byName = addPreinstalled({ Commons: mine }, [], pre)
    assert.deepEqual(byName.own, { Commons: mine })
    assert.deepEqual(byName.added, [])

    const sameUrl = { type: 'http', url: 'https://Commons.example' }
    const byUrl = addPreinstalled({ mine: sameUrl }, [], pre)
    assert.deepEqual(byUrl.own, { mine: sameUrl })
    assert.deepEqual(byUrl.added, [])
    // Offered all the same: removing theirs doesn't bring ours in later.
    assert.deepEqual(byUrl.offered, ['Commons'])
  })

  test('keeps the user’s other servers', () => {
    const other = { type: 'stdio', command: 'x' }
    const r = addPreinstalled<{ type: string; url?: string; command?: string }>(
      { other },
      [],
      pre
    )
    assert.deepEqual(r.own, { other, Commons: commons })
  })

  test('the Legalese Commons server is preinstalled', () => {
    assert.deepEqual(PREINSTALLED_MCP_SERVERS['Legalese Commons'], {
      type: 'http',
      url: 'https://commons.legalese.workers.dev/',
    })
  })
})
