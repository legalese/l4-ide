import { describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import * as os from 'node:os'
import * as path from 'node:path'
import { FileConversationStore, archiveChange } from '../src/index.js'
import { silentLogger } from './fakes.js'

describe('FileConversationStore.setTitle', () => {
  async function storeWith(title: string) {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'conv-store-'))
    const store = new FileConversationStore(dir, silentLogger, () => 'user')
    await store.appendMessages('c1', 'org', 'user', 'model', title, [])
    return { store, done: () => rm(dir, { recursive: true, force: true }) }
  }

  test('a rename replaces the title', async () => {
    const { store, done } = await storeWith('first message')
    await store.setTitle('c1', 'Lease review')
    assert.equal((await store.load('c1'))?.title, 'Lease review')
    await done()
  })

  // The automatic title arrives seconds after the first message: it
  // replaces only the title it was made for, not one the user chose.
  test('an automatic title does not overwrite a rename', async () => {
    const { store, done } = await storeWith('first message')
    await store.setTitle('c1', 'Lease review')
    await store.setTitle('c1', 'Summary of lease', {
      replacing: 'first message',
    })
    assert.equal((await store.load('c1'))?.title, 'Lease review')
    await store.setTitle('c1', 'Better', { replacing: 'Lease review' })
    assert.equal((await store.load('c1'))?.title, 'Better')
    await done()
  })
})

describe('FileConversationStore archiving', () => {
  async function store() {
    const dir = await mkdtemp(path.join(os.tmpdir(), 'conv-store-'))
    const changed: string[] = []
    const s = new FileConversationStore(
      dir,
      silentLogger,
      () => 'user',
      (id) => changed.push(id)
    )
    await s.appendMessages('c1', 'org', 'user', 'model', 'first', [
      { role: 'user', content: 'Is this lease valid?' },
    ])
    return { s, changed, done: () => rm(dir, { recursive: true, force: true }) }
  }

  test('the list carries the archive time, kept when archived again', async () => {
    const { s, done } = await store()
    await s.update('c1', archiveChange(true, new Date('2026-12-01T10:00:00Z')))
    await s.update('c1', archiveChange(true, new Date('2026-12-02T10:00:00Z')))
    assert.equal((await s.list())[0]?.archivedAt, '2026-12-01T10:00:00.000Z')
    await s.update('c1', archiveChange(false))
    assert.equal((await s.list())[0]?.archivedAt, undefined)
    await done()
  })

  test('a new prompt brings it back; an answer alone does not', async () => {
    const { s, done } = await store()
    await s.update('c1', archiveChange(true))
    await s.appendMessages('c1', '', '', '', '', [
      { role: 'assistant', content: 'It is.' },
    ])
    assert.ok((await s.load('c1'))?.archivedAt)
    await s.appendMessages('c1', '', '', '', '', [
      { role: 'user', content: 'And the deposit?' },
    ])
    assert.equal((await s.load('c1'))?.archivedAt, undefined)
    await done()
  })

  test('tells the caller about every write and delete', async () => {
    const { s, changed, done } = await store()
    await s.setTitle('c1', 'Lease review')
    await s.delete('c1')
    assert.deepEqual(changed, ['c1', 'c1', 'c1'])
    await done()
  })
})
