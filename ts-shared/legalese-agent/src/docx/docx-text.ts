import { Numbering } from './numbering.js'
import {
  child,
  decodePart,
  elements,
  isOn,
  MAX_FILE_ELEMENTS,
  parseXml,
  type XmlBudget,
  type XmlElement,
} from './xml.js'
import { DocxError, ZipPackage } from './zip.js'

export { DocxError } from './zip.js'

export const DOCX_MEDIA_TYPE =
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document'

/** A Word (.docx) attachment, by its media type or, failing that, its name. */
export function isDocxAttachment(att: {
  name: string
  mediaType: string
}): boolean {
  return att.mediaType === DOCX_MEDIA_TYPE || /\.docx$/i.test(att.name)
}

/** How an attached Word file reaches the model: its text (`docxToText`),
 *  marked as an attached file. */
export function wordAttachmentText(name: string, body: string): string {
  return `<attached-file name="${name}" mediaType="${DOCX_MEDIA_TYPE}">\n${body}\n</attached-file>`
}

/** Text past which a Word file is refused as an attachment, and past
 *  which it comes with a note: the model reads about 4 characters a
 *  token. */
export const MAX_DOCX_CHARS = 1_000_000
export const SOFT_DOCX_WARN_CHARS = 200_000

export type AttachmentCheck =
  | { ok: true; note?: string }
  | { ok: false; note: string }

/**
 * Whether a Word file whose text is `chars` long can be attached. The
 * model gets its text, not the file, so it is sized by that text.
 */
export function checkWordText(name: string, chars: number): AttachmentCheck {
  const tokens = `about ${Math.max(1, Math.round(chars / 4000))}k tokens`
  if (chars > MAX_DOCX_CHARS) {
    return {
      ok: false,
      note: `${name} is ${tokens} of text — more than fits in the model's context window. Attach a copy with only the part you need.`,
    }
  }
  if (chars > SOFT_DOCX_WARN_CHARS) {
    return {
      ok: true,
      note: `${name} is ${tokens} of text — a large slice of the model's context window. Consider attaching only the part you need if the assistant starts missing detail.`,
    }
  }
  return { ok: true }
}

export interface DocxParagraph {
  /** Word's automatic number, e.g. "1.2" or "(a)"; '' for none. */
  label: string
  text: string
}

export interface DocxNote {
  mark: string
  text: string
}

export interface DocxComment {
  id: string
  author: string
  text: string
  /** The words the comment is on. */
  quote: string
  /** The number of the paragraph it's in, when that has one. */
  at: string
  resolved: boolean
  replies: Array<{ author: string; text: string }>
}

export interface DocxContent {
  /** The body as lines: numbered paragraphs and `| a | b |` table rows. */
  lines: string[]
  /** Every non-empty paragraph, table cells included, in order. */
  paragraphs: DocxParagraph[]
  footnotes: DocxNote[]
  endnotes: DocxNote[]
  comments: DocxComment[]
  /** Authors of the tracked changes; empty when there are none. */
  changeAuthors: string[]
}

const REL = {
  document:
    /\/officeDocument$|^http:\/\/purl\.oclc\.org\/ooxml\/officeDocument\/relationships\/officeDocument$/,
  numbering: /\/numbering$/,
  styles: /\/styles$/,
  footnotes: /\/footnotes$/,
  endnotes: /\/endnotes$/,
  comments: /\/comments$/,
  commentsExtended: /\/commentsExtended$/,
}

const QUOTE_MAX = 200
/** Most text a file may hold, labels and notes included: several
 *  times the longest real contract, far more than a model reads. */
const MAX_TEXT_CHARS = 16_000_000

/** Read a .docx: its text, Word's paragraph numbers, notes and comments.
 *  Takes the file, or its package when that was unpacked ahead. */
export function readDocx(docx: Uint8Array | ZipPackage): DocxContent {
  const zip = docx instanceof ZipPackage ? docx : new ZipPackage(docx)
  const budget: XmlBudget = { elements: MAX_FILE_ELEMENTS }
  const part = (name: string): XmlElement | null => {
    const data = zip.read(name)
    return data ? parseXml(decodePart(data), budget) : null
  }
  const rootRels = relationships(part, '_rels/.rels', '')
  const mainName =
    rootRels.find((r) => REL.document.test(r.type))?.target ??
    'word/document.xml'
  const main = part(mainName)
  if (!main) throw new DocxError('it has no document in it')
  const folder = folderOf(mainName)
  const relsName = partName(
    folder,
    '_rels',
    `${mainName.slice(mainName.lastIndexOf('/') + 1)}.rels`
  )
  const rels = relationships(part, relsName, folder)
  const related = (re: RegExp, fallback: string): XmlElement | null => {
    const target = rels.find((r) => re.test(r.type))?.target
    return part(target ?? partName(folder, fallback))
  }
  const reader = new Reader(
    new Numbering(
      related(REL.numbering, 'numbering.xml'),
      related(REL.styles, 'styles.xml')
    )
  )
  const body = child(main, 'w:body')
  if (!body) throw new DocxError('it has no document body')
  reader.blocks(body, reader.lines)
  return {
    lines: reader.lines,
    paragraphs: reader.paragraphs,
    footnotes: reader.notes(
      related(REL.footnotes, 'footnotes.xml'),
      'footnote'
    ),
    endnotes: reader.notes(related(REL.endnotes, 'endnotes.xml'), 'endnote'),
    comments: reader.comments(
      related(REL.comments, 'comments.xml'),
      related(REL.commentsExtended, 'commentsExtended.xml')
    ),
    changeAuthors: [...reader.changeAuthors],
  }
}

/**
 * A .docx as plain text for a model to read: one line per paragraph
 * with Word's number in front, table rows as `| a | b |`, tracked
 * changes marked inline, then the footnotes and the comments.
 * Throws {@link DocxError} when the file can't be read.
 */
export function docxToText(docx: Uint8Array | ZipPackage): string {
  const doc = readDocx(docx)
  const notes: string[] = []
  if (doc.paragraphs.some((p) => p.label !== '')) {
    notes.push('paragraph numbers as Word shows them')
  }
  if (doc.changeAuthors.length > 0) {
    notes.push(
      `tracked changes by ${doc.changeAuthors.join(', ')} shown as [+inserted+] and [-deleted-]`
    )
  }
  if (doc.footnotes.length + doc.endnotes.length > 0) {
    notes.push('notes at the end')
  }
  if (doc.comments.length > 0) notes.push('comments at the end')
  const out = [
    notes.length > 0
      ? `[Word document as text: ${notes.join('; ')}.]`
      : '[Word document as text.]',
    '',
    ...doc.lines,
  ]
  if (doc.footnotes.length > 0) {
    out.push(
      '',
      'Footnotes:',
      ...doc.footnotes.map((n) => `${n.mark} ${n.text}`)
    )
  }
  if (doc.endnotes.length > 0) {
    out.push('', 'Endnotes:', ...doc.endnotes.map((n) => `${n.mark} ${n.text}`))
  }
  if (doc.comments.length > 0) {
    out.push('', 'Comments:')
    for (const c of doc.comments) {
      const where = [
        c.at ? `in ${c.at.replace(/\.$/, '')}` : '',
        c.quote ? `on “${c.quote}”` : '',
      ].filter(Boolean)
      out.push(
        `- ${c.author}${where.length > 0 ? ` ${where.join(' ')}` : ''}: ${c.text}${c.resolved ? ' (resolved)' : ''}`
      )
      for (const r of c.replies) out.push(`  - ${r.author}: ${r.text}`)
    }
  }
  return out.join('\n')
}

interface Rel {
  type: string
  target: string
}

function relationships(
  part: (name: string) => XmlElement | null,
  name: string,
  base: string
): Rel[] {
  const root = part(name)
  if (!root) return []
  const out: Rel[] = []
  for (const r of elements(root)) {
    const type = r.attrs['Type']
    const target = r.attrs['Target']
    if (!type || !target || r.attrs['TargetMode'] === 'External') continue
    out.push({
      type,
      target: target.startsWith('/') ? target.slice(1) : partName(base, target),
    })
  }
  return out
}

/** The folder a part is in: '' at the package's root. */
function folderOf(name: string): string {
  const slash = name.lastIndexOf('/')
  return slash < 0 ? '' : name.slice(0, slash)
}

/** Path segments joined into a part name, `.` and `..` resolved. */
function partName(...segments: string[]): string {
  const out: string[] = []
  for (const s of segments.join('/').split('/')) {
    if (s === '' || s === '.') continue
    if (s === '..' && out.length > 0 && out[out.length - 1] !== '..') {
      out.pop()
    } else out.push(s)
  }
  return out.join('/')
}

function textOf(el: XmlElement): string {
  return el.children.filter((x) => typeof x === 'string').join('')
}

/** Walks the document in order, numbering paragraphs as it goes. */
class Reader {
  readonly lines: string[] = []
  readonly paragraphs: DocxParagraph[] = []
  readonly changeAuthors = new Set<string>()
  private readonly noteMarks = new Map<string, string>()
  private notesSeen = { footnote: 0, endnote: 0 }
  /** The body's text, kept while a comment's range is open. */
  private readonly said: string[] = []
  /** Comments whose range is open, by where in `said` it starts. */
  private readonly open = new Map<string, number>()
  private readonly quotes = new Map<string, string>()
  private readonly places = new Map<string, string>()
  private label = ''
  private deleted = 0
  /** Reading a note or comment, whose words are in no range. */
  private aside = false
  private chars = 0

  constructor(private readonly numbering: Numbering) {}

  /** Block-level content: paragraphs, tables and their wrappers. */
  blocks(el: XmlElement, out: string[]): void {
    for (const c of elements(el)) {
      switch (c.name) {
        case 'w:p':
          this.paragraph(c, out)
          break
        case 'w:tbl':
          this.table(c, out)
          break
        case 'w:sdt':
          this.blocks(child(c, 'w:sdtContent') ?? c, out)
          break
        case 'w:customXml':
          this.blocks(c, out)
          break
        case 'w:commentRangeStart':
        case 'w:commentRangeEnd':
          this.commentMark(c)
          break
        case 'mc:AlternateContent':
          this.blocks(child(c, 'mc:Choice') ?? c, out)
          break
      }
    }
  }

  private paragraph(p: XmlElement, out: string[]): void {
    const label = this.numbering.next(child(p, 'w:pPr'))
    this.label = label
    this.count(label.length)
    const parts: string[] = []
    const extra: string[] = []
    this.inline(p, parts, extra)
    const text = parts
      .join('')
      .replace(/[ \t]+\n/g, '\n')
      .trim()
    if (text !== '') {
      this.paragraphs.push({ label, text })
      out.push(label ? `${label} ${text}` : text)
    }
    out.push(...extra)
  }

  private table(tbl: XmlElement, out: string[]): void {
    for (const row of this.rows(tbl)) {
      const cells = this.cells(row).map((tc) => {
        const lines: string[] = []
        this.blocks(tc, lines)
        return lines.join(' / ').replace(/\|/g, '\\|').replace(/\n/g, ' ')
      })
      if (cells.some((c) => c !== '')) out.push(`| ${cells.join(' | ')} |`)
    }
  }

  private rows(el: XmlElement): XmlElement[] {
    const out: XmlElement[] = []
    for (const c of elements(el)) {
      if (c.name === 'w:tr') out.push(c)
      else if (c.name === 'w:sdt')
        out.push(...this.rows(child(c, 'w:sdtContent') ?? c))
      else if (c.name === 'w:customXml') out.push(...this.rows(c))
    }
    return out
  }

  private cells(el: XmlElement): XmlElement[] {
    const out: XmlElement[] = []
    for (const c of elements(el)) {
      if (c.name === 'w:tc') out.push(c)
      else if (c.name === 'w:sdt')
        out.push(...this.cells(child(c, 'w:sdtContent') ?? c))
      else if (c.name === 'w:customXml') out.push(...this.cells(c))
    }
    return out
  }

  /** Inline content into `parts`; text boxes go to `extra` as lines. */
  private inline(el: XmlElement, parts: string[], extra: string[] = []): void {
    for (const c of elements(el)) {
      switch (c.name) {
        case 'w:pPr':
        case 'w:rPr':
        case 'w:sectPr':
        case 'mc:Fallback':
          break
        case 'w:r':
          this.run(c, parts, extra)
          break
        case 'w:ins':
        case 'w:moveTo':
          this.change(c, '+', parts, extra)
          break
        case 'w:del':
        case 'w:moveFrom':
          this.change(c, '-', parts, extra)
          break
        case 'w:commentRangeStart':
        case 'w:commentRangeEnd':
          this.commentMark(c)
          break
        case 'm:t':
          this.text(textOf(c), parts)
          break
        case 'w:txbxContent':
          this.blocks(c, extra)
          break
        default:
          this.inline(c, parts, extra)
      }
    }
  }

  /** Where a comment's range starts or ends. */
  private commentMark(c: XmlElement): void {
    const id = c.attrs['w:id']
    if (id === undefined) return
    if (c.name === 'w:commentRangeStart') {
      if (!this.open.has(id)) this.open.set(id, this.said.length)
      this.place(id)
      return
    }
    const from = this.open.get(id)
    if (from === undefined) return
    this.open.delete(id)
    // Enough of the range for the quote, however long the range is.
    let quote = ''
    for (
      let i = from;
      i < this.said.length && quote.length <= QUOTE_MAX * 4;
      i++
    ) {
      quote += this.said[i]
    }
    this.quotes.set(id, quote)
    if (this.open.size === 0) this.said.length = 0
  }

  /** Note the number of the paragraph a comment is in, if it has one. */
  private place(id: string): void {
    if (this.places.has(id)) return
    this.places.set(id, /[0-9A-Za-z]/.test(this.label) ? this.label : '')
  }

  private change(
    el: XmlElement,
    sign: '+' | '-',
    parts: string[],
    extra: string[]
  ): void {
    const author = el.attrs['w:author']
    const inner: string[] = []
    if (sign === '-') this.deleted++
    this.inline(el, inner, extra)
    if (sign === '-') this.deleted--
    const text = inner.join('')
    if (text === '') return
    this.changeAuthors.add(author || 'an unnamed author')
    parts.push(`[${sign}${text}${sign}]`)
  }

  private run(r: XmlElement, parts: string[], extra: string[]): void {
    const rPr = child(r, 'w:rPr')
    if (isOn(rPr, 'w:vanish') || isOn(rPr, 'w:specVanish')) return
    for (const c of elements(r)) {
      switch (c.name) {
        case 'w:t':
        case 'w:delText':
          this.text(textOf(c), parts)
          break
        case 'w:tab':
        case 'w:ptab':
          this.text('\t', parts)
          break
        case 'w:br':
          this.text(
            c.attrs['w:type'] === 'page' || c.attrs['w:type'] === 'column'
              ? ' '
              : '\n',
            parts
          )
          break
        case 'w:cr':
          this.text('\n', parts)
          break
        case 'w:noBreakHyphen':
          this.text('-', parts)
          break
        case 'w:footnoteReference':
        case 'w:endnoteReference': {
          const kind = c.name === 'w:footnoteReference' ? 'footnote' : 'endnote'
          const mark = this.noteMark(kind, c.attrs['w:id'])
          if (mark) parts.push(mark)
          break
        }
        case 'w:commentReference': {
          const id = c.attrs['w:id']
          if (id !== undefined) this.place(id)
          break
        }
        case 'w:drawing':
        case 'w:pict':
        case 'w:object':
        case 'mc:AlternateContent':
          this.inline(c, [], extra)
          break
      }
    }
  }

  private text(s: string, parts: string[]): void {
    this.count(s.length)
    parts.push(s)
    if (this.deleted > 0 || this.aside || this.open.size === 0) return
    if (s !== '') this.said.push(s)
  }

  private count(n: number): void {
    this.chars += n
    if (this.chars > MAX_TEXT_CHARS) {
      throw new DocxError('it has too much text to read')
    }
  }

  private noteMark(
    kind: 'footnote' | 'endnote',
    id: string | undefined
  ): string | null {
    if (id === undefined) return null
    const key = `${kind}:${id}`
    let mark = this.noteMarks.get(key)
    if (!mark) {
      const n = ++this.notesSeen[kind]
      mark = kind === 'footnote' ? `[^${n}]` : `[^e${n}]`
      this.noteMarks.set(key, mark)
    }
    return mark
  }

  /** The notes the body refers to, in the order of their marks. */
  notes(root: XmlElement | null, kind: 'footnote' | 'endnote'): DocxNote[] {
    if (!root) return []
    const out: Array<DocxNote & { order: number }> = []
    for (const note of elements(root, `w:${kind}`)) {
      const mark = this.noteMarks.get(`${kind}:${note.attrs['w:id']}`)
      if (!mark) continue
      const text = this.plain(note)
      if (text !== '') {
        out.push({ mark, text, order: Number(mark.replace(/\D/g, '')) })
      }
    }
    return out
      .sort((a, b) => a.order - b.order)
      .map(({ mark, text }) => ({ mark, text }))
  }

  /** Comments in order, with replies under the comment they answer. */
  comments(
    root: XmlElement | null,
    extended: XmlElement | null
  ): DocxComment[] {
    if (!root) return []
    const ex = new Map<string, { done: boolean; parent?: string }>()
    for (const e of extended ? elements(extended, 'w15:commentEx') : []) {
      const id = e.attrs['w15:paraId']
      if (id === undefined) continue
      const parent = e.attrs['w15:paraIdParent']
      ex.set(id, {
        done: e.attrs['w15:done'] === '1',
        ...(parent !== undefined ? { parent } : {}),
      })
    }
    const byPara = new Map<string, DocxComment>()
    const out: DocxComment[] = []
    for (const c of elements(root, 'w:comment')) {
      const id = c.attrs['w:id'] ?? ''
      const paras = elements(c, 'w:p')
      const paraId = paras[paras.length - 1]?.attrs['w14:paraId']
      const info = paraId === undefined ? undefined : ex.get(paraId)
      const author = c.attrs['w:author'] ?? 'Unknown'
      const text = this.plain(c)
      const parent =
        info?.parent === undefined ? undefined : byPara.get(info.parent)
      if (parent) {
        parent.replies.push({ author, text })
        continue
      }
      const quote = (this.quotes.get(id) ?? '').replace(/\s+/g, ' ').trim()
      const comment: DocxComment = {
        id,
        author,
        text,
        quote:
          quote.length > QUOTE_MAX
            ? `${quote.slice(0, QUOTE_MAX - 1)}…`
            : quote,
        at: this.places.get(id) ?? '',
        resolved: info?.done ?? false,
        replies: [],
      }
      if (paraId !== undefined) byPara.set(paraId, comment)
      out.push(comment)
    }
    return out
  }

  /** A note's or comment's paragraphs as one line, without numbering. */
  private plain(el: XmlElement): string {
    const parts: string[] = []
    this.aside = true
    for (const p of elements(el, 'w:p')) {
      this.inline(p, parts)
      parts.push(' ')
    }
    this.aside = false
    return parts.join('').replace(/\s+/g, ' ').trim()
  }
}
