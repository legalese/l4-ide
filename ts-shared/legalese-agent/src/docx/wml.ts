/**
 * Small reads of WordprocessingML as a string: the top-level paragraphs
 * of a part, a paragraph's text as accepting or rejecting its tracked
 * changes shows it, and the authors named in a part. The check on every
 * reviewed copy uses them, so they rely on no code of the writer's.
 */

/** `<w:p …>`, `<w:p …/>` or `</w:p>`; not `<w:pPr>` and the like. */
const P_TAG_RE = /<(\/?)w:p(?=[\s>/])[^>]*?(\/?)>/g

export interface Paragraphs {
  /** Each top-level `w:p` element (with any paragraphs nested in it). */
  paras: string[]
  /** The part with each top-level paragraph replaced by `<P/>`. */
  skeleton: string
}

export function topLevelParagraphs(xml: string): Paragraphs {
  const paras: string[] = []
  let skeleton = ''
  let depth = 0
  let start = 0
  let last = 0
  for (const m of xml.matchAll(P_TAG_RE)) {
    const at = m.index
    const closing = m[1] === '/'
    const selfClosing = m[2] === '/'
    if (!closing && selfClosing) {
      if (depth === 0) {
        paras.push(m[0])
        skeleton += xml.slice(last, at) + '<P/>'
        last = at + m[0].length
      }
      continue
    }
    if (!closing) {
      if (depth === 0) start = at
      depth++
      continue
    }
    if (depth === 0) throw new Error('unbalanced paragraph tags')
    depth--
    if (depth === 0) {
      const end = at + m[0].length
      paras.push(xml.slice(start, end))
      skeleton += xml.slice(last, start) + '<P/>'
      last = end
    }
  }
  if (depth !== 0) throw new Error('unbalanced paragraph tags')
  return { paras, skeleton: skeleton + xml.slice(last) }
}

/** Paragraph XML with the paragraph-id attributes Word and folio add. */
export function withoutParaIds(p: string): string {
  return p.replace(/\s+w14:(?:paraId|textId)="[^"]*"/g, '')
}

/** One tag (name, closing, self-closing) or a run of text. */
const TOKEN_RE = /<(\/?)([A-Za-z][\w.-]*:?[\w.-]*)\b[^>]*?(\/?)>|([^<]+)/g

/**
 * The text of a paragraph (and of paragraphs nested in it, in text boxes)
 * as one view of its tracked changes shows it: `accept` leaves out deleted
 * and moved-away text, `reject` inserted and moved-in text. Tabs are
 * `\t`, breaks `\n`; field codes and paragraph properties are left out.
 */
export function paragraphText(
  p: string,
  view: 'accept' | 'reject' = 'accept'
): string {
  // `mc:Fallback` repeats its `mc:Choice` for older readers.
  const skip =
    view === 'accept'
      ? new Set(['w:del', 'w:moveFrom', 'mc:Fallback'])
      : new Set(['w:ins', 'w:moveTo', 'mc:Fallback'])
  let out = ''
  let skipDepth = 0
  let propsDepth = 0
  let inText = 0
  for (const m of p.matchAll(TOKEN_RE)) {
    const text = m[4]
    if (text !== undefined) {
      if (inText > 0 && skipDepth === 0 && propsDepth === 0) {
        out += decodeEntities(text)
      }
      continue
    }
    const closing = m[1] === '/'
    const name = m[2] ?? ''
    const selfClosing = m[3] === '/'
    if (selfClosing) {
      if (skipDepth > 0 || propsDepth > 0) continue
      if (name === 'w:tab' || name === 'w:ptab') out += '\t'
      else if (name === 'w:br' || name === 'w:cr') out += '\n'
      else if (name === 'w:noBreakHyphen') out += '\u2011'
      continue
    }
    const delta = closing ? -1 : 1
    if (skip.has(name)) skipDepth += delta
    else if (name === 'w:pPr' || name === 'w:rPr') propsDepth += delta
    else if (name === 'w:t' || name === 'w:delText') inText += delta
  }
  return out
}

const ENTITY_RE = /&(?:#(\d+)|#x([0-9a-fA-F]+)|(amp|lt|gt|quot|apos));/g
const NAMED: Record<string, string> = {
  amp: '&',
  lt: '<',
  gt: '>',
  quot: '"',
  apos: "'",
}

export function decodeEntities(s: string): string {
  if (!s.includes('&')) return s
  return s.replace(ENTITY_RE, (_, dec?: string, hex?: string, name?: string) =>
    dec
      ? String.fromCodePoint(Number(dec))
      : hex
        ? String.fromCodePoint(parseInt(hex, 16))
        : (NAMED[name ?? ''] ?? '')
  )
}

/**
 * The paragraphs of a part as accepting (or rejecting) every tracked
 * change shows them, each as {@link normText}: a paragraph whose mark
 * that view takes out (a deleted mark when accepting, an inserted one
 * when rejecting) runs on into the next, as in Word.
 */
export function viewParagraphs(
  xml: string,
  view: 'accept' | 'reject'
): string[] {
  const out: string[] = []
  let carry = ''
  for (const p of topLevelParagraphs(xml).paras) {
    const text = carry + paragraphText(p, view)
    if (markRemoved(p, view)) {
      carry = text
      continue
    }
    out.push(normText(text))
    carry = ''
  }
  if (carry !== '') out.push(normText(carry))
  return out
}

const OPEN_P_RE = /^<w:p(?=[\s>/])[^>]*>\s*/
const PPR_RE = /^<w:pPr\b[^>]*?(\/?)>/
const RPR_RE = /<w:rPr\b[^>]*?(\/?)>/

/** Whether a view takes out the paragraph's mark: its own run
 *  properties (the `w:rPr` in its `w:pPr`) record it inserted or
 *  deleted. */
function markRemoved(p: string, view: 'accept' | 'reject'): boolean {
  const open = OPEN_P_RE.exec(p)
  if (!open || open[0].includes('/>')) return false
  const rest = p.slice(open[0].length)
  const pPr = PPR_RE.exec(rest)
  if (!pPr || pPr[1] === '/') return false
  const end = rest.indexOf('</w:pPr>')
  const inside = rest.slice(pPr[0].length, end < 0 ? undefined : end)
  const rPr = RPR_RE.exec(inside)
  if (!rPr || rPr[1] === '/') return false
  let props = inside.slice(rPr.index + rPr[0].length)
  const stop = props.search(/<\/w:rPr>|<w:rPrChange\b/)
  if (stop >= 0) props = props.slice(0, stop)
  return view === 'accept'
    ? /<w:(?:del|moveFrom)\b/.test(props)
    : /<w:(?:ins|moveTo)\b/.test(props)
}

/** Every `w:author` named in a part. */
export function authorsIn(xml: string): Set<string> {
  const out = new Set<string>()
  for (const m of xml.matchAll(/\bw:author\s*=\s*"([^"]*)"/g)) {
    out.add(decodeEntities(m[1] ?? ''))
  }
  return out
}

/**
 * Text as the checks compare it: footnote markers (folio writes `[^n]`)
 * and invisible characters out, a non-breaking hyphen a hyphen, every run
 * of white space one space.
 */
export function normText(s: string): string {
  return s
    .replace(/\[\^e?\d+\]/g, '')
    .replace(/\u2011/g, '-')
    .replace(/[\u200b-\u200f\u2060\ufeff\ue000-\uf8ff\u00ad]/g, '')
    .replace(/[\s\u00a0]+/g, ' ')
    .trim()
}
