import { inflateRawSync } from 'node:zlib'

/** A Word file that can't be read, with a reason fit to show. */
export class DocxError extends Error {
  override readonly name = 'DocxError'
}

/** Largest part we unpack, and the most all parts read may add up to. */
const MAX_PART_BYTES = 64 * 1024 * 1024
const MAX_TOTAL_BYTES = 256 * 1024 * 1024

const EOCD = 0x06054b50
const CENTRAL = 0x02014b50
const LOCAL = 0x04034b50

interface Entry {
  method: number
  flags: number
  compressedSize: number
  size: number
  localOffset: number
}

/**
 * The parts of a zip package (a .docx is one), read on demand. Part
 * names are matched without regard to case, as the Open Packaging
 * Conventions say. Stored and deflated entries only; no Zip64 or
 * encryption, which Word doesn't write for documents.
 */
export class ZipPackage {
  private readonly buf: Buffer
  private readonly entries = new Map<string, Entry>()
  /** Every entry's name as the zip spells it, in the zip's order. */
  readonly names: string[] = []
  private total = 0

  constructor(bytes: Uint8Array) {
    this.buf = Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength)
    try {
      this.readDirectory()
    } catch (err) {
      if (err instanceof DocxError) throw err
      throw new DocxError('it is not a Word file (the zip is damaged)')
    }
  }

  /** The part's bytes, or null when the package has no such part. */
  read(name: string): Buffer | null {
    const entry = this.entries.get(name.replace(/^\//, '').toLowerCase())
    if (!entry) return null
    if (entry.flags & 1) throw new DocxError('it is encrypted')
    this.total += entry.size
    if (entry.size > MAX_PART_BYTES || this.total > MAX_TOTAL_BYTES) {
      throw new DocxError('it is too large to read')
    }
    const b = this.buf
    try {
      if (b.readUInt32LE(entry.localOffset) !== LOCAL) {
        throw new DocxError('it is not a Word file (the zip is damaged)')
      }
      const start =
        entry.localOffset +
        30 +
        b.readUInt16LE(entry.localOffset + 26) +
        b.readUInt16LE(entry.localOffset + 28)
      const end = start + entry.compressedSize
      if (end > b.length) {
        throw new DocxError('it is not a Word file (the zip is damaged)')
      }
      const data = b.subarray(start, end)
      let out: Buffer
      if (entry.method === 0) out = Buffer.from(data)
      else if (entry.method === 8) {
        out = inflateRawSync(data, { maxOutputLength: entry.size || 1 })
      } else throw new DocxError('it uses a compression Word does not')
      if (out.length !== entry.size) {
        throw new DocxError('it is not a Word file (the zip is damaged)')
      }
      return out
    } catch (err) {
      if (err instanceof DocxError) throw err
      throw new DocxError('it is not a Word file (the zip is damaged)')
    }
  }

  private readDirectory(): void {
    const b = this.buf
    let eocd = -1
    for (let i = b.length - 22; i >= Math.max(0, b.length - 22 - 0xffff); i--) {
      if (b.readUInt32LE(i) === EOCD) {
        eocd = i
        break
      }
    }
    if (eocd < 0) throw new DocxError('it is not a Word file')
    const count = b.readUInt16LE(eocd + 10)
    const offset = b.readUInt32LE(eocd + 16)
    if (count === 0xffff || offset === 0xffffffff) {
      throw new DocxError('it uses a zip format Word does not')
    }
    let p = offset
    for (let n = 0; n < count; n++) {
      if (b.readUInt32LE(p) !== CENTRAL) {
        throw new DocxError('it is not a Word file (the zip is damaged)')
      }
      const nameLength = b.readUInt16LE(p + 28)
      const name = b.toString('utf8', p + 46, p + 46 + nameLength)
      this.names.push(name)
      this.entries.set(name.toLowerCase(), {
        flags: b.readUInt16LE(p + 8),
        method: b.readUInt16LE(p + 10),
        compressedSize: b.readUInt32LE(p + 20),
        size: b.readUInt32LE(p + 24),
        localOffset: b.readUInt32LE(p + 42),
      })
      p += 46 + nameLength + b.readUInt16LE(p + 30) + b.readUInt16LE(p + 32)
    }
  }
}
