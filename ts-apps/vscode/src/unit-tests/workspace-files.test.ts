import { after, before, describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import {
  mkdtemp,
  readFile,
  realpath,
  rm,
  symlink,
  writeFile,
} from 'node:fs/promises'
import { tmpdir } from 'node:os'
import * as path from 'node:path'
import { createNewFile, readFileBytes } from '../ai/workspace-files.js'

describe('workspace files', () => {
  let root: string

  before(async () => {
    root = await realpath(await mkdtemp(path.join(tmpdir(), 'ws-files-')))
  })
  after(async () => {
    await rm(root, { recursive: true, force: true })
  })

  const bytes = new Uint8Array([0x50, 0x4b, 0x03, 0x04, 0x00, 0xff])

  test('reads a file as bytes', async () => {
    const file = path.join(root, 'read.docx')
    await writeFile(file, bytes)
    assert.deepEqual(await readFileBytes(file), bytes)
  })

  test('creates a new file, making its folder', async () => {
    const file = path.join(root, 'new', 'folder', 'a-reviewed.docx')
    await createNewFile(file, bytes)
    assert.deepEqual(new Uint8Array(await readFile(file)), bytes)
  })

  test('never replaces a file', async () => {
    const file = path.join(root, 'taken.docx')
    await writeFile(file, 'original')
    await assert.rejects(createNewFile(file, bytes), { code: 'EEXIST' })
    assert.equal(await readFile(file, 'utf8'), 'original')
  })

  test('never writes through a link, even one to nothing', async () => {
    const target = path.join(root, 'elsewhere.txt')
    await writeFile(target, 'kept')
    const link = path.join(root, 'link.docx')
    await symlink(target, link)
    await assert.rejects(createNewFile(link, bytes), { code: 'EEXIST' })
    assert.equal(await readFile(target, 'utf8'), 'kept')

    const dangling = path.join(root, 'dangling.docx')
    const missing = path.join(root, 'missing.txt')
    await symlink(missing, dangling)
    await assert.rejects(createNewFile(dangling, bytes), { code: 'EEXIST' })
    await assert.rejects(readFile(missing), { code: 'ENOENT' })
  })
})
