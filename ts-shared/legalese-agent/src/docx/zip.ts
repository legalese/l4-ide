import type * as zlib from 'node:zlib'

/** A Word file that can't be read, with a reason fit to show. */
export class DocxError extends Error {
  override readonly name = 'DocxError'
}

const MIB = 1024 * 1024

/** The largest Word file read. The limits are folio's, so that a file
 *  one reader takes the other takes too. */
export const MAX_DOCX_BYTES = 50 * MIB
const MAX_ENTRIES = 4096
/** Largest part we unpack, and the most all parts may add up to. */
const MAX_PART_BYTES = 64 * MIB
const MAX_TOTAL_BYTES = 250 * MIB
/** Unpacked bytes per packed byte, above which a part or the whole
 *  file is refused: Word's markup stays under 75:1, while a part
 *  built to fill memory from a small file reaches about 1000:1. Parts
 *  smaller than the grace size are exempt, and so are binary parts
 *  such as images, which can compress that well honestly. */
const MAX_RATIO = 200
const RATIO_GRACE_BYTES = 4 * MIB
const RATIO_BOUNDED = /\.(xml|rels|vml|txt|html?|mhtml?|rtf)$/i

/** Entry names, a leading byte order mark kept as part of the name. */
const UTF8 = new TextDecoder('utf-8', { ignoreBOM: true })

const EOCD = 0x06054b50
const CENTRAL = 0x02014b50
const LOCAL = 0x04034b50

interface Entry {
  method: number
  flags: number
  compressedSize: number
  size: number
  localOffset: number
  crc: number
  time: number
  date: number
  /** The name's bytes as the zip stores them. */
  rawName: Uint8Array
}

/** Unpacks a deflated part to the `size` bytes the zip says it has. */
export type Inflate = (packed: Uint8Array, size: number) => Uint8Array
export type AsyncInflate = (
  packed: Uint8Array,
  size: number
) => Promise<Uint8Array>

/** Node's inflate, taken at run time so that this module loads in a
 *  browser too, where there is none (see `unpackMarkup`). */
const nodeZlib = (
  globalThis as {
    process?: { getBuiltinModule?: (id: string) => unknown }
  }
).process?.getBuiltinModule?.('node:zlib') as typeof zlib | undefined
const nodeInflate: Inflate | null = nodeZlib
  ? (packed, size) =>
      nodeZlib.inflateRawSync(packed, { maxOutputLength: size || 1 })
  : null

/**
 * The parts of a zip package (a .docx is one), read on demand. Part
 * names are matched without regard to case, as the Open Packaging
 * Conventions say. Stored and deflated entries only; no Zip64 or
 * encryption, which Word doesn't write for documents.
 */
export class ZipPackage {
  private readonly buf: Uint8Array
  private readonly view: DataView
  private readonly entries = new Map<string, Entry>()
  /** Every entry, in the zip's order. */
  private readonly list: Entry[] = []
  /** Parts `unpackMarkup` unpacked ahead. */
  private readonly unpacked = new Map<Entry, Uint8Array>()
  /** Every entry's name as the zip spells it, in the zip's order. */
  readonly names: string[] = []
  private total = 0

  /** `inflate` unpacks deflated parts as they are read: Node's, unless
   *  given; null for none, when `unpackMarkup` must unpack them first. */
  constructor(
    bytes: Uint8Array,
    private readonly inflate: Inflate | null = nodeInflate
  ) {
    if (bytes.byteLength > MAX_DOCX_BYTES) {
      throw new DocxError(`it is over ${MAX_DOCX_BYTES / MIB} MB`)
    }
    this.buf = bytes
    this.view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
    try {
      this.readDirectory()
    } catch (err) {
      if (err instanceof DocxError) throw err
      throw new DocxError('it is not a Word file (the zip is damaged)')
    }
  }

  /** The part's bytes, or null when the package has no such part. */
  read(name: string): Uint8Array | null {
    const entry = this.entry(name)
    if (!entry) return null
    // A part may be read more than once; each read counts.
    this.total += entry.size
    if (entry.size > MAX_PART_BYTES || this.total > MAX_TOTAL_BYTES) {
      throw new DocxError('it is too large to read')
    }
    try {
      const data = this.packed(entry)
      let out: Uint8Array
      if (entry.method === 0) out = data.slice()
      else {
        const ahead = this.unpacked.get(entry)
        if (ahead) out = ahead
        else if (this.inflate) out = this.inflate(data, entry.size)
        else throw new DocxError('it has a part that was not unpacked')
      }
      if (out.length !== entry.size) {
        throw new DocxError('it is not a Word file (the zip is damaged)')
      }
      return out
    } catch (err) {
      if (err instanceof DocxError) throw err
      throw new DocxError('it is not a Word file (the zip is damaged)')
    }
  }

  /**
   * Unpacks every deflated markup part (all a reader of the text
   * needs) with an inflate that is async, such as a browser's
   * `DecompressionStream`, so that `read` needs no other.
   */
  async unpackMarkup(inflate: AsyncInflate): Promise<void> {
    for (const [name, entry] of this.entries) {
      if (entry.method !== 8 || !RATIO_BOUNDED.test(name)) continue
      // read refuses these when it gets to them.
      if (entry.flags & 1 || entry.size > MAX_PART_BYTES) continue
      let out: Uint8Array
      try {
        out = await inflate(this.packed(entry), entry.size)
      } catch (err) {
        if (err instanceof DocxError) throw err
        throw new DocxError('it is not a Word file (the zip is damaged)')
      }
      this.unpacked.set(entry, out)
    }
  }

  /**
   * A copy of the package with the parts in `replace` (by name) swapped
   * for new bytes, written stored. Every other entry is copied as the
   * zip stores it, packed bytes and checksum included, so nothing is
   * unpacked or packed again.
   */
  withParts(replace: ReadonlyMap<string, Uint8Array>): Uint8Array {
    const fresh = new Map<Entry, Uint8Array>()
    for (const [name, data] of replace) {
      const entry = this.entry(name)
      if (entry) fresh.set(entry, data)
    }
    const chunks: Uint8Array[] = []
    const central: Uint8Array[] = []
    let offset = 0
    for (const e of this.list) {
      if (e.flags & 1) throw new DocxError('it is encrypted')
      const data = fresh.get(e)
      const body = data ?? this.packed(e)
      const method = data ? 0 : e.method
      const crc = data ? crc32(data) : e.crc
      const size = data ? data.length : e.size
      // Sizes and checksum go in the header, so no data descriptor;
      // only the UTF-8 name flag carries over.
      const flags = e.flags & 0x0800
      const head = new Uint8Array(30 + e.rawName.length)
      const h = new DataView(head.buffer)
      h.setUint32(0, LOCAL, true)
      h.setUint16(4, 20, true)
      h.setUint16(6, flags, true)
      h.setUint16(8, method, true)
      h.setUint16(10, e.time, true)
      h.setUint16(12, e.date, true)
      h.setUint32(14, crc, true)
      h.setUint32(18, body.length, true)
      h.setUint32(22, size, true)
      h.setUint16(26, e.rawName.length, true)
      head.set(e.rawName, 30)
      const dir = new Uint8Array(46 + e.rawName.length)
      const c = new DataView(dir.buffer)
      c.setUint32(0, CENTRAL, true)
      c.setUint16(4, 20, true)
      c.setUint16(6, 20, true)
      c.setUint16(8, flags, true)
      c.setUint16(10, method, true)
      c.setUint16(12, e.time, true)
      c.setUint16(14, e.date, true)
      c.setUint32(16, crc, true)
      c.setUint32(20, body.length, true)
      c.setUint32(24, size, true)
      c.setUint16(28, e.rawName.length, true)
      c.setUint32(42, offset, true)
      dir.set(e.rawName, 46)
      chunks.push(head, body)
      central.push(dir)
      offset += head.length + body.length
    }
    const dirSize = central.reduce((n, d) => n + d.length, 0)
    const end = new Uint8Array(22)
    const v = new DataView(end.buffer)
    v.setUint32(0, EOCD, true)
    v.setUint16(8, this.list.length, true)
    v.setUint16(10, this.list.length, true)
    v.setUint32(12, dirSize, true)
    v.setUint32(16, offset, true)
    return concat([...chunks, ...central, end])
  }

  private entry(name: string): Entry | undefined {
    const entry = this.entries.get(name.replace(/^\//, '').toLowerCase())
    if (entry && entry.flags & 1) throw new DocxError('it is encrypted')
    return entry
  }

  /** The entry's bytes as stored: checked, not unpacked. */
  private packed(entry: Entry): Uint8Array {
    const v = this.view
    if (v.getUint32(entry.localOffset, true) !== LOCAL) {
      throw new DocxError('it is not a Word file (the zip is damaged)')
    }
    if (entry.method !== 0 && entry.method !== 8) {
      throw new DocxError('it uses a compression Word does not')
    }
    const start =
      entry.localOffset +
      30 +
      v.getUint16(entry.localOffset + 26, true) +
      v.getUint16(entry.localOffset + 28, true)
    const end = start + entry.compressedSize
    if (end > this.buf.length) {
      throw new DocxError('it is not a Word file (the zip is damaged)')
    }
    return this.buf.subarray(start, end)
  }

  private readDirectory(): void {
    const b = this.buf
    const v = this.view
    let eocd = -1
    for (let i = b.length - 22; i >= Math.max(0, b.length - 22 - 0xffff); i--) {
      if (v.getUint32(i, true) === EOCD) {
        eocd = i
        break
      }
    }
    if (eocd < 0) throw new DocxError('it is not a Word file')
    const count = v.getUint16(eocd + 10, true)
    const offset = v.getUint32(eocd + 16, true)
    if (count === 0xffff || offset === 0xffffffff) {
      throw new DocxError('it uses a zip format Word does not')
    }
    if (count > MAX_ENTRIES) throw new DocxError('it has too many parts')
    let p = offset
    let total = 0
    for (let n = 0; n < count; n++) {
      if (v.getUint32(p, true) !== CENTRAL) {
        throw new DocxError('it is not a Word file (the zip is damaged)')
      }
      const nameLength = v.getUint16(p + 28, true)
      if (p + 46 + nameLength > b.length) {
        throw new DocxError('it is not a Word file (the zip is damaged)')
      }
      const rawName = b.subarray(p + 46, p + 46 + nameLength)
      const name = UTF8.decode(rawName)
      const entry: Entry = {
        flags: v.getUint16(p + 8, true),
        method: v.getUint16(p + 10, true),
        time: v.getUint16(p + 12, true),
        date: v.getUint16(p + 14, true),
        crc: v.getUint32(p + 16, true),
        compressedSize: v.getUint32(p + 20, true),
        size: v.getUint32(p + 24, true),
        localOffset: v.getUint32(p + 42, true),
        rawName,
      }
      // Refused on what the directory says, before anything is unpacked.
      total += entry.size
      if (total > MAX_TOTAL_BYTES)
        throw new DocxError('it is too large to read')
      if (
        entry.method === 8 &&
        RATIO_BOUNDED.test(name) &&
        tooCompressed(entry.size, entry.compressedSize)
      ) {
        throw new DocxError('it is too large to read')
      }
      this.names.push(name)
      this.list.push(entry)
      this.entries.set(name.toLowerCase(), entry)
      p +=
        46 + nameLength + v.getUint16(p + 30, true) + v.getUint16(p + 32, true)
    }
    if (tooCompressed(total, b.length)) {
      throw new DocxError('it is too large to read')
    }
  }
}

function concat(chunks: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(chunks.reduce((n, c) => n + c.length, 0))
  let at = 0
  for (const c of chunks) {
    out.set(c, at)
    at += c.length
  }
  return out
}

let CRC_TABLE: Uint32Array | null = null

/** The zip's checksum (CRC-32) of `data`. */
export function crc32(data: Uint8Array): number {
  if (!CRC_TABLE) {
    CRC_TABLE = new Uint32Array(256)
    for (let n = 0; n < 256; n++) {
      let c = n
      for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1
      CRC_TABLE[n] = c >>> 0
    }
  }
  let crc = 0xffffffff
  for (let i = 0; i < data.length; i++) {
    crc = CRC_TABLE[(crc ^ data[i]!) & 0xff]! ^ (crc >>> 8)
  }
  return (crc ^ 0xffffffff) >>> 0
}

function tooCompressed(size: number, packed: number): boolean {
  return size > RATIO_GRACE_BYTES && size > packed * MAX_RATIO
}
