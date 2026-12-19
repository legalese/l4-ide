import { deflateRawSync } from 'node:zlib'
import { ZipPackage } from './zip.js'

/** A package's parts by name, in the zip's order; folders left out. */
export type Parts = Map<string, Uint8Array>

/** Every part of a package. Throws `DocxError` for a damaged one. */
export function readParts(bytes: Uint8Array): Parts {
  const zip = new ZipPackage(bytes)
  const parts: Parts = new Map()
  for (const name of zip.names) {
    if (name.endsWith('/')) continue
    const data = zip.read(name)
    if (data) parts.set(name, new Uint8Array(data))
  }
  return parts
}

/** Formats that are compressed already: stored as they are. */
const STORED_RE = /\.(png|jpe?g|gif|wdp|jpx|mp3|mp4|zip|docx|xlsx|pptx)$/i

/** A zip of `parts`, in their order. */
export function writeParts(parts: Parts): Uint8Array {
  const chunks: Buffer[] = []
  const central: Buffer[] = []
  let offset = 0
  for (const [name, data] of parts) {
    const nameBytes = Buffer.from(name, 'utf8')
    const stored = STORED_RE.test(name) || data.length === 0
    const body = stored ? Buffer.from(data) : deflateRawSync(data, { level: 6 })
    const crc = crc32(data)
    // Bit 11: the name is UTF-8.
    const flags = /[^\x20-\x7e]/.test(name) ? 0x0800 : 0
    const method = stored ? 0 : 8
    const local = Buffer.alloc(30)
    local.writeUInt32LE(0x04034b50, 0)
    local.writeUInt16LE(20, 4)
    local.writeUInt16LE(flags, 6)
    local.writeUInt16LE(method, 8)
    // Time 00:00, date 1980-01-01: the same bytes for the same parts.
    local.writeUInt16LE(0, 10)
    local.writeUInt16LE(0x21, 12)
    local.writeUInt32LE(crc, 14)
    local.writeUInt32LE(body.length, 18)
    local.writeUInt32LE(data.length, 22)
    local.writeUInt16LE(nameBytes.length, 26)
    local.writeUInt16LE(0, 28)
    const entry = Buffer.alloc(46)
    entry.writeUInt32LE(0x02014b50, 0)
    entry.writeUInt16LE(20, 4)
    entry.writeUInt16LE(20, 6)
    entry.writeUInt16LE(flags, 8)
    entry.writeUInt16LE(method, 10)
    entry.writeUInt16LE(0, 12)
    entry.writeUInt16LE(0x21, 14)
    entry.writeUInt32LE(crc, 16)
    entry.writeUInt32LE(body.length, 20)
    entry.writeUInt32LE(data.length, 24)
    entry.writeUInt16LE(nameBytes.length, 28)
    entry.writeUInt32LE(offset, 42)
    chunks.push(local, nameBytes, body)
    central.push(entry, nameBytes)
    offset += local.length + nameBytes.length + body.length
  }
  const dir = Buffer.concat(central)
  const end = Buffer.alloc(22)
  end.writeUInt32LE(0x06054b50, 0)
  end.writeUInt16LE(parts.size, 8)
  end.writeUInt16LE(parts.size, 10)
  end.writeUInt32LE(dir.length, 12)
  end.writeUInt32LE(offset, 16)
  return new Uint8Array(Buffer.concat([...chunks, dir, end]))
}

let CRC_TABLE: Uint32Array | null = null

function crc32(data: Uint8Array): number {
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

export function sameBytes(a: Uint8Array, b: Uint8Array): boolean {
  return a.length === b.length && Buffer.compare(a, b) === 0
}

const XML_PART_RE = /\.(xml|rels)$/i

/**
 * The parts stored as UTF-16, re-encoded as UTF-8 with their XML
 * declaration to match: folio can't open a UTF-16 part (a
 * document-management system's metadata often is one). Returns the
 * names it changed; `parts` is left as it was.
 */
export function reencodeUtf16(parts: Parts): {
  parts: Parts
  changed: string[]
} {
  const out: Parts = new Map()
  const changed: string[] = []
  for (const [name, data] of parts) {
    const enc = XML_PART_RE.test(name) ? utf16Encoding(data) : null
    if (!enc) {
      out.set(name, data)
      continue
    }
    const text = new TextDecoder(enc).decode(data)
    const fixed = text.replace(
      /^(\s*<\?xml\b[^>]*?\bencoding\s*=\s*)(["'])utf-16(?:le|be)?\2/i,
      '$1$2UTF-8$2'
    )
    out.set(name, new TextEncoder().encode(fixed))
    changed.push(name)
  }
  return { parts: out, changed }
}

function utf16Encoding(d: Uint8Array): 'utf-16le' | 'utf-16be' | null {
  if (d.length < 2) return null
  if (d[0] === 0xff && d[1] === 0xfe) return 'utf-16le'
  if (d[0] === 0xfe && d[1] === 0xff) return 'utf-16be'
  // No byte order mark: "<?" as UTF-16.
  if (d.length >= 4 && d[0] === 0x3c && d[1] === 0 && d[2] === 0x3f) {
    return 'utf-16le'
  }
  if (d.length >= 4 && d[0] === 0 && d[1] === 0x3c && d[3] === 0x3f) {
    return 'utf-16be'
  }
  return null
}

/** A tag, with quoted attribute values that may hold `>`. */
const TAG_RE = /<(?:[^<>"']|"[^"]*"|'[^']*')*>/g
const FOLIO_ATTR_RE = /\s+folio:[A-Za-z_][\w.-]*\s*=\s*(?:"[^"]*"|'[^']*')/g
const FOLIO_XMLNS_RE = /\s+xmlns:folio\s*=\s*(?:"[^"]*"|'[^']*')/g
const IGNORABLE_RE = /(\s+)([\w.-]+:Ignorable)\s*=\s*"([^"]*)"/g

/**
 * Take folio's own markup out of a part: the `folio:*` attributes it
 * writes on its changes, the namespace it declares for them, and the
 * `mc:Ignorable="folio"` it puts on the paragraphs it edits.
 */
export function stripFolioMarkup(xml: string): string {
  if (!xml.includes('folio')) return xml
  return xml.replace(TAG_RE, (tag) =>
    tag.includes('folio')
      ? tag
          .replace(FOLIO_ATTR_RE, '')
          .replace(FOLIO_XMLNS_RE, '')
          .replace(
            IGNORABLE_RE,
            (_all, space: string, name: string, v: string) => {
              const rest = v
                .split(/\s+/)
                .filter((p) => p !== '' && p !== 'folio')
              return rest.length === 0
                ? ''
                : `${space}${name}="${rest.join(' ')}"`
            }
          )
      : tag
  )
}

/** The main document part, from the package relationships. */
export function mainDocumentPart(parts: Parts): string {
  const rels = parts.get('_rels/.rels')
  if (rels) {
    const xml = new TextDecoder().decode(rels)
    for (const m of xml.matchAll(/<Relationship\b[^>]*>/g)) {
      const tag = m[0]
      if (!/Type="[^"]*\/officeDocument"/.test(tag)) continue
      const target = /Target="([^"]+)"/.exec(tag)?.[1]
      if (target) return target.replace(/^\//, '')
    }
  }
  return 'word/document.xml'
}
