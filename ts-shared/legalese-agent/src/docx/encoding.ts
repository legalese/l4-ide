/**
 * XML parts that aren't UTF-8, re-encoded as UTF-8 for folio. folio reads
 * every part as UTF-8 and refuses the whole file over one it can't read;
 * document-management systems often write their metadata part in UTF-16.
 * Node-free, so a browser can prepare a file for folio's editor too.
 */
import type { ZipPackage } from './zip.js'

const XML_PART_RE = /\.(xml|rels)$/i
const DECLARATION_RE = /^(\s*<\?xml\b[^>]*?\bencoding\s*=\s*)(["'])[^"']*\2/i

/**
 * The part as UTF-8, its declaration saying so; null when it is UTF-8
 * already or in an encoding this can't read. The encoding is found as
 * XML says: a byte order mark, else the declaration's `encoding`.
 */
export function utf8Xml(data: Uint8Array): Uint8Array | null {
  const encoding = encodingOf(data)
  if (!encoding) return null
  let text: string
  try {
    text = new TextDecoder(encoding, { fatal: true }).decode(data)
  } catch {
    return null
  }
  return new TextEncoder().encode(text.replace(DECLARATION_RE, '$1$2UTF-8$2'))
}

function encodingOf(d: Uint8Array): string | null {
  if (d[0] === 0xef && d[1] === 0xbb && d[2] === 0xbf) return null
  if (d[0] === 0xff && d[1] === 0xfe) return 'utf-16le'
  if (d[0] === 0xfe && d[1] === 0xff) return 'utf-16be'
  // No byte order mark: "<?" in UTF-16.
  if (d[0] === 0x3c && d[1] === 0 && d[2] === 0x3f && d[3] === 0) {
    return 'utf-16le'
  }
  if (d[0] === 0 && d[1] === 0x3c && d[2] === 0 && d[3] === 0x3f) {
    return 'utf-16be'
  }
  // An encoding that keeps ASCII as ASCII: the declaration names it.
  const head = String.fromCharCode(...d.subarray(0, 200))
  const m = /^\s*<\?xml\b[^>]*?\bencoding\s*=\s*["']([\w.:-]+)["']/.exec(head)
  const label = m?.[1]?.toLowerCase()
  if (!label || label === 'utf-8' || label === 'utf8') return null
  // A two- or four-byte encoding would have shown above; the label is wrong.
  if (/^(utf-?16|utf-?32|ucs-?[24]|unicode)/.test(label)) return null
  return label
}

/**
 * The package's XML parts that aren't UTF-8, as UTF-8 (`utf8Xml`), by
 * name. Markup must be readable from `zip` (unpacked, without Node).
 */
export function utf8Parts(zip: ZipPackage): Map<string, Uint8Array> {
  const out = new Map<string, Uint8Array>()
  for (const name of zip.names) {
    if (!XML_PART_RE.test(name)) continue
    const data = zip.read(name)
    const fixed = data && utf8Xml(data)
    if (fixed) out.set(name, fixed)
  }
  return out
}

/**
 * A file folio saved from one `utf8Parts` prepared: each re-encoded part
 * folio wrote back as it was given goes back to the bytes `original` has,
 * so the save changes only what was edited. `saved` must be readable as
 * `utf8Parts` needs.
 */
export function encodingsRestored(
  saved: ZipPackage,
  savedBytes: Uint8Array,
  original: ZipPackage,
  utf8: ReadonlyMap<string, Uint8Array>
): Uint8Array {
  const back = new Map<string, Uint8Array>()
  for (const [name, fixed] of utf8) {
    const now = saved.read(name)
    const before = original.read(name)
    if (now && before && sameBytes(now, fixed)) back.set(name, before)
  }
  return back.size > 0 ? saved.withParts(back) : savedBytes
}

function sameBytes(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false
  return true
}
