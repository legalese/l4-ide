import { DocxError } from './zip.js'

/** An element of a parsed XML part. Text is kept as string children. */
export interface XmlElement {
  name: string
  attrs: Record<string, string>
  children: XmlNode[]
}
export type XmlNode = XmlElement | string

/**
 * Namespaces given a fixed prefix, whatever prefix the file binds them
 * to, so the reader can match `w:p` in any document.
 */
const PREFIXES: Record<string, string> = {
  'http://schemas.openxmlformats.org/wordprocessingml/2006/main': 'w',
  'http://purl.oclc.org/ooxml/wordprocessingml/main': 'w',
  'http://schemas.microsoft.com/office/word/2010/wordml': 'w14',
  'http://schemas.microsoft.com/office/word/2012/wordml': 'w15',
  'http://schemas.openxmlformats.org/markup-compatibility/2006': 'mc',
  'http://schemas.openxmlformats.org/officeDocument/2006/math': 'm',
  'http://schemas.openxmlformats.org/package/2006/relationships': 'rel',
}

const TOKEN =
  /<!--[\s\S]*?-->|<!\[CDATA\[([\s\S]*?)\]\]>|<\?[\s\S]*?\?>|<\/([^\s>]+)\s*>|<([^\s/>!?]+)((?:\s+[^\s=/>]+\s*=\s*(?:"[^"]*"|'[^']*'))*)\s*(\/?)>|([^<]+)/y
const ATTR = /([^\s=]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/g

/** Decode a part's bytes: UTF-8, or UTF-16 when it starts with a BOM. */
export function decodePart(bytes: Uint8Array): string {
  if (bytes[0] === 0xff && bytes[1] === 0xfe) {
    return new TextDecoder('utf-16le').decode(bytes.subarray(2))
  }
  if (bytes[0] === 0xfe && bytes[1] === 0xff) {
    return new TextDecoder('utf-16be').decode(bytes.subarray(2))
  }
  return new TextDecoder('utf-8').decode(bytes)
}

/** Most elements in one part, and in one file; deepest nesting. The
 *  limits are folio's, a few times what real documents use. */
const MAX_PART_ELEMENTS = 1_000_000
export const MAX_FILE_ELEMENTS = 2_500_000
const MAX_PART_ATTRIBUTES = 2_500_000
const MAX_FILE_ATTRIBUTES = 3_000_000
const MAX_DEPTH = 100

/** Elements and attributes a file's parts may still add, shared by its
 *  parts. */
export interface XmlBudget {
  elements: number
  attributes?: number
}

/**
 * Parse an XML part into a tree. Enough for Office parts: elements,
 * attributes, text, CDATA and the five entities plus character
 * references. A part with a document type declaration, which Word
 * never writes, is refused, as are parts with too many elements or
 * attributes or nested too deep, before their tree is built.
 */
export function parseXml(
  xml: string,
  budget: XmlBudget = { elements: MAX_FILE_ELEMENTS }
): XmlElement {
  budget.attributes ??= MAX_FILE_ATTRIBUTES
  let elementsLeft = Math.min(MAX_PART_ELEMENTS, budget.elements)
  let attributesLeft = Math.min(MAX_PART_ATTRIBUTES, budget.attributes)
  const root: XmlElement = { name: '#root', attrs: {}, children: [] }
  const stack: Array<{ el: XmlElement; ns: Map<string, string> }> = [
    { el: root, ns: new Map() },
  ]
  TOKEN.lastIndex = 0
  while (TOKEN.lastIndex < xml.length) {
    const at = TOKEN.lastIndex
    if (xml.startsWith('<!DOCTYPE', at)) {
      throw new DocxError(
        'it has a document type declaration, which Word files never have'
      )
    }
    const m = TOKEN.exec(xml)
    if (!m) throw new DocxError(`it has malformed XML (at ${at})`)
    const top = stack[stack.length - 1]!
    if (m[1] !== undefined) top.el.children.push(m[1])
    else if (m[2] !== undefined) {
      if (stack.length === 1) throw new DocxError('it has malformed XML')
      stack.pop()
    } else if (m[3] !== undefined) {
      if (--elementsLeft < 0) throw new DocxError('it is too large to read')
      budget.elements--
      const raw: Record<string, string> = {}
      let ns = top.ns
      for (const a of (m[4] ?? '').matchAll(ATTR)) {
        if (--attributesLeft < 0) {
          throw new DocxError('it is too large to read')
        }
        budget.attributes--
        const value = decodeEntities(a[2] ?? a[3] ?? '')
        const name = a[1]!
        if (name === 'xmlns' || name.startsWith('xmlns:')) {
          if (ns === top.ns) ns = new Map(top.ns)
          ns.set(name === 'xmlns' ? '' : name.slice(6), value)
        } else raw[name] = value
      }
      const attrs: Record<string, string> = {}
      for (const [name, value] of Object.entries(raw)) {
        attrs[name.includes(':') ? qualify(name, ns, false) : name] = value
      }
      const el: XmlElement = {
        name: qualify(m[3], ns, true),
        attrs,
        children: [],
      }
      top.el.children.push(el)
      if (m[5] !== '/') {
        if (stack.length > MAX_DEPTH) {
          throw new DocxError('it is nested too deep to read')
        }
        stack.push({ el, ns })
      }
    } else if (m[6] !== undefined) {
      if (stack.length > 1) top.el.children.push(decodeEntities(m[6]))
    }
  }
  const doc = root.children.find((c): c is XmlElement => typeof c !== 'string')
  if (!doc || stack.length !== 1) throw new DocxError('it has malformed XML')
  return doc
}

function qualify(
  name: string,
  ns: Map<string, string>,
  element: boolean
): string {
  const colon = name.indexOf(':')
  const prefix = colon < 0 ? '' : name.slice(0, colon)
  if (colon < 0 && !element) return name
  const uri = ns.get(prefix)
  const fixed = uri === undefined ? undefined : PREFIXES[uri]
  if (fixed === undefined) return name
  return `${fixed}:${colon < 0 ? name : name.slice(colon + 1)}`
}

const ENTITIES: Record<string, string> = {
  lt: '<',
  gt: '>',
  amp: '&',
  quot: '"',
  apos: "'",
}

function decodeEntities(s: string): string {
  if (!s.includes('&')) return s
  return s.replace(/&(#x[0-9a-fA-F]+|#\d+|\w+);/g, (whole, e: string) => {
    if (e[0] === '#') {
      const code =
        e[1] === 'x' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10)
      return code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : whole
    }
    return ENTITIES[e] ?? whole
  })
}

/** The element's child elements, optionally only those named `name`. */
export function elements(el: XmlElement, name?: string): XmlElement[] {
  const out: XmlElement[] = []
  for (const c of el.children) {
    if (typeof c !== 'string' && (name === undefined || c.name === name)) {
      out.push(c)
    }
  }
  return out
}

/** The first child element named `name`. */
export function child(
  el: XmlElement | undefined,
  name: string
): XmlElement | undefined {
  if (!el) return undefined
  for (const c of el.children) {
    if (typeof c !== 'string' && c.name === name) return c
  }
  return undefined
}

/** The `w:val` of a child element, e.g. `val(pPr, 'w:pStyle')`. */
export function val(
  el: XmlElement | undefined,
  name: string
): string | undefined {
  return child(el, name)?.attrs['w:val']
}

/** An on/off property such as `w:vanish`: present and not turned off. */
export function isOn(el: XmlElement | undefined, name: string): boolean {
  const c = child(el, name)
  if (!c) return false
  const v = c.attrs['w:val']
  return v === undefined || !/^(0|false|off)$/i.test(v)
}
