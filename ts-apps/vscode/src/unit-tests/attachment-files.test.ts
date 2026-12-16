import { describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import { crc32 } from 'node:zlib'
import { DOCX_MEDIA_TYPE } from '@repo/legalese-agent'
import {
  MAX_DOCX_CHARS,
  SOFT_DOCX_WARN_CHARS,
  checkWordAttachment,
  previewFileName,
} from '../ai/attachment-files.js'

/** A Word file of one paragraph per entry, as a stored zip. */
function wordFile(paragraphs: string[]): Uint8Array {
  const xml = `<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>${paragraphs
    .map((t) => `<w:p><w:r><w:t>${t}</w:t></w:r></w:p>`)
    .join('')}</w:body></w:document>`
  const name = Buffer.from('word/document.xml')
  const data = Buffer.from(xml)
  const head = Buffer.alloc(30)
  head.writeUInt32LE(0x04034b50, 0)
  head.writeUInt16LE(20, 4)
  head.writeUInt32LE(crc32(data), 14)
  head.writeUInt32LE(data.length, 18)
  head.writeUInt32LE(data.length, 22)
  head.writeUInt16LE(name.length, 26)
  const dir = Buffer.alloc(46)
  dir.writeUInt32LE(0x02014b50, 0)
  dir.writeUInt16LE(20, 4)
  dir.writeUInt16LE(20, 6)
  dir.writeUInt32LE(crc32(data), 16)
  dir.writeUInt32LE(data.length, 20)
  dir.writeUInt32LE(data.length, 24)
  dir.writeUInt16LE(name.length, 28)
  const end = Buffer.alloc(22)
  end.writeUInt32LE(0x06054b50, 0)
  end.writeUInt16LE(1, 8)
  end.writeUInt16LE(1, 10)
  end.writeUInt32LE(46 + name.length, 12)
  end.writeUInt32LE(30 + name.length + data.length, 16)
  return new Uint8Array(Buffer.concat([head, name, data, dir, name, end]))
}

describe('Word attachments', () => {
  test('a readable file is attached without a note', () => {
    assert.deepEqual(checkWordAttachment('a.docx', wordFile(['Hello.'])), {
      ok: true,
    })
  })

  test('a long file is attached with a note, a longer one refused', () => {
    const long = checkWordAttachment(
      'long.docx',
      wordFile(['x'.repeat(SOFT_DOCX_WARN_CHARS + 1)])
    )
    assert.equal(long.ok, true)
    assert.match(long.note ?? '', /long\.docx is about \d+k tokens of text/)
    const tooLong = checkWordAttachment(
      'huge.docx',
      wordFile(['x'.repeat(MAX_DOCX_CHARS + 1)])
    )
    assert.equal(tooLong.ok, false)
    assert.match(tooLong.note, /more than fits in the model's context window/)
  })

  test('a file that is not Word says why', () => {
    const r = checkWordAttachment(
      'fake.docx',
      new Uint8Array(Buffer.from('not a zip'))
    )
    assert.equal(r.ok, false)
    assert.match(r.note, /^Could not read fake\.docx: it is not a Word file/)
  })

  test('a file over 50 MB is refused as a Word file, not a PDF', () => {
    const r = checkWordAttachment(
      'big.docx',
      new Uint8Array(50 * 1024 * 1024 + 1)
    )
    assert.equal(r.ok, false)
    assert.match(
      r.note,
      /^big\.docx is 50\.0 MB — Word files are capped at 50 MB/
    )
    assert.doesNotMatch(r.note, /PDF/)
  })
})

describe('preview file names', () => {
  test('end in the extension of the type the attachment was checked as', () => {
    assert.equal(previewFileName('Draft.docx', DOCX_MEDIA_TYPE), 'Draft.docx')
    assert.equal(
      previewFileName('run.command', DOCX_MEDIA_TYPE),
      'run.command.docx'
    )
    assert.equal(previewFileName('scan.PDF', 'application/pdf'), 'scan.PDF')
    assert.equal(previewFileName('scan.app', 'application/pdf'), 'scan.app.pdf')
    assert.equal(previewFileName('photo.png', 'image/png'), 'photo.png')
  })

  test('keep only the last part of a path', () => {
    assert.equal(
      previewFileName('../../../.zshrc', DOCX_MEDIA_TYPE),
      '.zshrc.docx'
    )
    assert.equal(previewFileName('..\\..\\x.docx', DOCX_MEDIA_TYPE), 'x.docx')
    assert.equal(previewFileName('dir/', 'text/plain'), 'attachment')
  })
})
