import { writeParts } from './package.js'

/**
 * A new Word file from Markdown, as a model writes it: headings,
 * paragraphs, numbered and bulleted lists, tables and page breaks,
 * with Word's own styles, and list numbers that Word keeps itself.
 *
 * Numbered lists nest the way contracts number their clauses:
 * 1. → 1.1 → (a) → (i) → (A) → (I). Each list starts at the number its
 * first item is written with, so a list interrupted by a paragraph
 * goes on with `3.` and starts again with `1.`. Each has a list
 * definition of its own that starts there, rather than a restart on
 * a shared one, which some readers other than Word ignore.
 */

/** Most Markdown one file is made from: many times a long contract. */
export const MAX_CREATE_CHARS = 2_000_000

export interface CreatedDocx {
  docx: Uint8Array
  /** Paragraphs written, table cells included. */
  paragraphs: number
  tables: number
}

type Style = 'Title' | 'Heading1' | 'Heading2' | 'Heading3' | 'Quote'
type Align = 'left' | 'center' | 'right' | undefined

type Block =
  /** `indent`: lined up with the text of a list item at that level. */
  | { kind: 'p'; text: string; style?: Style; indent?: number }
  | { kind: 'item'; text: string; numId: number; level: number }
  | { kind: 'table'; rows: string[][]; header: boolean; align: Align[] }
  | { kind: 'break' }

/** numId and abstractNumId of the bullets; each numbered list gets
 *  the next free one for both. */
const BULLETS = 1
const MAX_LEVEL = 8
/** Word's limit. */
const MAX_COLUMNS = 63
/** A4 less two 1-inch margins, in twentieths of a point. */
const TEXT_WIDTH = 11906 - 2 * 1440

const HEADING = /^ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$/
const RULE = /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/
const ORDERED = /^([ \t]*)(\d{1,9})[.)](?:[ \t]+(.*))?$/
const BULLET = /^([ \t]*)[-*+](?:[ \t]+(.*))?$/
const QUOTE = /^ {0,3}>[ \t]?(.*)$/
const TABLE_ROW = /^ {0,3}\|/
const DELIMITER_ROW =
  /^ {0,3}\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$/

/** Read Markdown into blocks. */
class Reader {
  readonly blocks: Block[] = []
  /** The paragraph or list item still taking lines. */
  private open: { block: Block & { text: string }; lines: string[] } | null =
    null
  /** The list being read: each open level's indent. */
  private list: {
    levels: Array<{ indent: number; level: number }>
    numId: number | null
  } | null = null
  /** A blank line came since the last line read. */
  private blank = false
  private nextNumId = BULLETS + 1
  /** Each numbered list's start, at the level it starts on. */
  readonly starts = new Map<number, { level: number; start: number }>()

  read(markdown: string): void {
    const lines = markdown.split('\n')
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i]!
      if (line.trim() === '') {
        this.close()
        this.blank = true
        continue
      }
      if (TABLE_ROW.test(line)) {
        const rows = [line]
        while (i + 1 < lines.length && TABLE_ROW.test(lines[i + 1]!)) {
          rows.push(lines[++i]!)
        }
        this.endList()
        this.table(rows)
      } else if (HEADING.test(line)) {
        const [, marks, text = ''] = HEADING.exec(line)!
        this.endList()
        const style: Style =
          marks!.length === 1
            ? 'Title'
            : marks!.length === 2
              ? 'Heading1'
              : marks!.length === 3
                ? 'Heading2'
                : 'Heading3'
        this.blocks.push({ kind: 'p', text, style })
      } else if (RULE.test(line)) {
        this.endList()
        this.blocks.push({ kind: 'break' })
      } else if (ORDERED.test(line)) {
        const [, lead, n, text = ''] = ORDERED.exec(line)!
        this.item(width(lead!), Number(n), text)
      } else if (BULLET.test(line)) {
        const [, lead, text = ''] = BULLET.exec(line)!
        this.item(width(lead!), null, text)
      } else if (QUOTE.test(line)) {
        const text = QUOTE.exec(line)![1]!
        if (this.open?.block.kind === 'p' && this.open.block.style === 'Quote')
          this.open.lines.push(text)
        else {
          this.endList()
          this.start({ kind: 'p', text: '', style: 'Quote' }, text)
        }
      } else {
        this.text(line)
      }
      this.blank = false
    }
    this.close()
  }

  private text(line: string): void {
    const indent = width(/^[ \t]*/.exec(line)![0])
    if (this.open && !this.blank) {
      // Goes on with the paragraph or item before it.
      this.open.lines.push(line.trimStart())
      return
    }
    // Indented under a list item: a further paragraph of the deepest
    // one it is indented past.
    const levels = this.list?.levels ?? []
    for (let i = levels.length - 1; i >= 0; i--) {
      if (levels[i]!.indent < indent) {
        this.start(
          { kind: 'p', text: '', indent: levels[i]!.level },
          line.trimStart()
        )
        return
      }
    }
    this.endList()
    this.start({ kind: 'p', text: '' }, line.trimStart())
  }

  private item(indent: number, n: number | null, text: string): void {
    this.close()
    const list = (this.list ??= { levels: [], numId: null })
    const levels = list.levels
    while (levels.length > 0 && levels.at(-1)!.indent > indent) levels.pop()
    let level: number
    const top = levels.at(-1)
    if (!top) {
      level = 0
      levels.push({ indent, level })
    } else if (top.indent === indent) {
      level = top.level
    } else {
      level = Math.min(top.level + 1, MAX_LEVEL)
      levels.push({ indent, level })
    }
    let numId = BULLETS
    if (n !== null) {
      if (list.numId === null) {
        list.numId = this.nextNumId++
        this.starts.set(list.numId, { level, start: n })
      }
      numId = list.numId
    }
    this.start({ kind: 'item', text: '', numId, level }, text)
  }

  private table(lines: string[]): void {
    let rows = lines.map(cells)
    let header = false
    let align: Align[] = []
    if (lines.length >= 2 && DELIMITER_ROW.test(lines[1]!)) {
      header = true
      align = rows[1]!.map((c) =>
        c.startsWith(':') && c.endsWith(':')
          ? 'center'
          : c.endsWith(':')
            ? 'right'
            : c.startsWith(':')
              ? 'left'
              : undefined
      )
      rows = [rows[0]!, ...rows.slice(2)]
    }
    const columns = Math.min(
      MAX_COLUMNS,
      rows.reduce((n, r) => Math.max(n, r.length), 0)
    )
    rows = rows.map((r) =>
      Array.from({ length: columns }, (_, i) => r[i] ?? '')
    )
    this.blocks.push({ kind: 'table', rows, header, align })
  }

  private start(block: Block & { text: string }, first: string): void {
    this.close()
    this.blocks.push(block)
    this.open = { block, lines: [first] }
  }

  /** Finish the open paragraph. */
  private close(): void {
    if (!this.open) return
    this.open.block.text = joinLines(this.open.lines)
    this.open = null
  }

  private endList(): void {
    this.close()
    this.list = null
  }
}

/** Indent width, a tab counting as four spaces. */
function width(lead: string): number {
  let w = 0
  for (const c of lead) w = c === '\t' ? w + 4 - (w % 4) : w + 1
  return w
}

/** A paragraph's lines as one text: a line ending in two spaces or a
 *  backslash breaks the line there (`\n`). */
function joinLines(lines: string[]): string {
  let out = ''
  for (const [i, raw] of lines.entries()) {
    const last = i === lines.length - 1
    const hard = !last && /(?: {2,}|\\)$/.test(raw)
    const line = hard ? raw.replace(/(?: +|\\)$/, '') : raw.trimEnd()
    out += line + (last ? '' : hard ? '\n' : ' ')
  }
  return out
}

/** A table row's cells; `\|` is a pipe inside a cell. */
function cells(line: string): string[] {
  let s = line.trim()
  if (s.startsWith('|')) s = s.slice(1)
  if (s.endsWith('|') && !s.endsWith('\\|')) s = s.slice(0, -1)
  return s.split(/(?<!\\)\|/).map((c) => c.trim())
}

// ---------------------------------------------------------------- text

interface Span {
  text: string
  bold?: boolean
  italic?: boolean
  code?: boolean
  link?: string
}

type Format = Omit<Span, 'text'>

/** Escaped punctuation stands in the private use area while the
 *  markup is read, then comes back as itself. */
const ESCAPED = /\\([!-/:-@[-`{-~])/g
const PRIVATE = /[\ue000-\ue07f]/g

function protect(s: string): string {
  return s
    .replace(PRIVATE, '')
    .replace(ESCAPED, (_, c: string) =>
      String.fromCharCode(0xe000 + c.charCodeAt(0))
    )
}

function restore(s: string): string {
  return s.replace(PRIVATE, (c) =>
    String.fromCharCode(c.charCodeAt(0) - 0xe000)
  )
}

/** Inline markup, earliest first; at the same place, the first listed.
 *  Global, so that a search can start where the last one ended. */
const INLINE: Array<{
  re: RegExp
  apply: (m: RegExpExecArray, f: Format, out: Span[]) => void
}> = [
  {
    re: /`([^`\n]+)`/g,
    apply: (m, f, out) => out.push({ ...f, text: m[1]!, code: true }),
  },
  {
    re: /\[([^\]\n]+)\]\(([^()\s]+)\)/g,
    apply: (m, f, out) => {
      const url = restore(m[2]!)
      if (/^(?:https?:\/\/|mailto:)/i.test(url)) {
        spans(m[1]!, { ...f, link: url }, out)
      } else {
        spans(m[1]!, f, out)
        out.push({ ...f, text: ` (${url})` })
      }
    },
  },
  {
    re: /\*\*\*(?=[^\s*])([^]*?[^\s*])\*\*\*/g,
    apply: (m, f, out) => spans(m[1]!, { ...f, bold: true, italic: true }, out),
  },
  {
    re: /\*\*(?=[^\s*])([^]*?[^\s*])\*\*/g,
    apply: (m, f, out) => spans(m[1]!, { ...f, bold: true }, out),
  },
  {
    re: /(?<![\p{L}\p{N}_])__(?=[^\s_])([^]*?[^\s_])__(?![\p{L}\p{N}_])/gu,
    apply: (m, f, out) => spans(m[1]!, { ...f, bold: true }, out),
  },
  {
    re: /\*(?=[^\s*])([^]*?[^\s*])\*/g,
    apply: (m, f, out) => spans(m[1]!, { ...f, italic: true }, out),
  },
  {
    re: /(?<![\p{L}\p{N}_])_(?=[^\s_])([^]*?[^\s_])_(?![\p{L}\p{N}_])/gu,
    apply: (m, f, out) => spans(m[1]!, { ...f, italic: true }, out),
  },
  {
    re: /<br\s*\/?>/gi,
    apply: (_, f, out) => out.push({ ...f, text: '\n' }),
  },
]

/** Longest paragraph whose inline markup is read; a longer one is
 *  written as it stands. */
const MAX_MARKED_UP = 50_000

/** A paragraph's text as runs of one format each. */
function spans(s: string, f: Format, out: Span[]): Span[] {
  if (s.length > MAX_MARKED_UP) {
    out.push({ ...f, text: s })
    return out
  }
  // Each rule's next match, searched again only once it is passed.
  const next: Array<RegExpExecArray | null | undefined> = []
  let pos = 0
  for (;;) {
    let best = -1
    for (const [i, rule] of INLINE.entries()) {
      let m = next[i]
      if (m === undefined || (m !== null && m.index < pos)) {
        rule.re.lastIndex = pos
        m = next[i] = rule.re.exec(s)
      }
      if (m && (best < 0 || m.index < next[best]!.index)) best = i
    }
    if (best < 0) {
      if (pos < s.length) out.push({ ...f, text: s.slice(pos) })
      return out
    }
    const m = next[best]!
    if (m.index > pos) out.push({ ...f, text: s.slice(pos, m.index) })
    INLINE[best]!.apply(m, f, out)
    pos = m.index + m[0].length
  }
}

/** Characters XML 1.0 can't hold, and lone surrogates. */
const NOT_XML =
  // eslint-disable-next-line no-control-regex -- control characters are what it finds
  /[\u0000-\u0008\u000b\u000c\u000e-\u001f\ufffe\uffff]|[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/g

function esc(s: string): string {
  return s
    .replace(NOT_XML, '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
}

// ---------------------------------------------------------------- XML

const W = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'
const R = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
/** Word 2010's namespace, for paragraph ids, and the markup
 *  compatibility one that lets older readers skip it. */
const W14_NAMESPACES =
  'xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml" mc:Ignorable="w14"'
const DECL = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
const REL_TYPE = `${R}/`

/** Hyperlink targets, as relationships of the document. */
class Links {
  private readonly ids = new Map<string, string>()
  id(url: string): string {
    let id = this.ids.get(url)
    if (!id) {
      id = `rId${100 + this.ids.size}`
      this.ids.set(url, id)
    }
    return id
  }
  rels(): string {
    return [...this.ids]
      .map(
        ([url, id]) =>
          `<Relationship Id="${id}" Type="${REL_TYPE}hyperlink" Target="${esc(url)}" TargetMode="External"/>`
      )
      .join('')
  }
}

function runs(text: string, base: Format, links: Links): string {
  const all = spans(protect(text), base, [])
  let xml = ''
  for (let i = 0; i < all.length; ) {
    const link = all[i]!.link
    let j = i
    let inner = ''
    while (j < all.length && all[j]!.link === link) inner += run(all[j++]!)
    xml += link
      ? `<w:hyperlink r:id="${links.id(link)}" w:history="1">${inner}</w:hyperlink>`
      : inner
    i = j
  }
  return xml
}

function run(s: Span): string {
  const props =
    (s.link ? '<w:rStyle w:val="Hyperlink"/>' : '') +
    (s.code
      ? '<w:rFonts w:ascii="Consolas" w:hAnsi="Consolas" w:cs="Consolas"/>'
      : '') +
    (s.bold ? '<w:b/><w:bCs/>' : '') +
    (s.italic ? '<w:i/><w:iCs/>' : '')
  const rPr = props ? `<w:rPr>${props}</w:rPr>` : ''
  return restore(s.text)
    .split(/(\n|\t)/)
    .filter((part) => part !== '')
    .map((part) =>
      part === '\n'
        ? `<w:r>${rPr}<w:br/></w:r>`
        : part === '\t'
          ? `<w:r>${rPr}<w:tab/></w:r>`
          : // As Word writes it: kept spaces only where they'd be lost.
            `<w:r>${rPr}<w:t${/^\s|\s$/.test(part) ? ' xml:space="preserve"' : ''}>${esc(part)}</w:t></w:r>`
    )
    .join('')
}

function para(pPr: string, body: string): string {
  return `<w:p>${pPr ? `<w:pPr>${pPr}</w:pPr>` : ''}${body}</w:p>`
}

function table(t: Block & { kind: 'table' }, links: Links): string {
  const columns = t.rows[0]?.length ?? 0
  const col = Math.floor(TEXT_WIDTH / Math.max(columns, 1))
  // The borders on the table itself too: not every reader applies a
  // table style.
  const style = t.header ? `<w:tblStyle w:val="TableGrid"/>` : ''
  const borders = t.header ? GRID_BORDERS : ''
  const rows = t.rows
    .map((row, r) => {
      const head = t.header && r === 0
      const cellsXml = row
        .map((text, c) => {
          const align = t.align[c]
          const pPr =
            '<w:pStyle w:val="TableText"/>' +
            (align ? `<w:jc w:val="${align}"/>` : '')
          return `<w:tc><w:tcPr><w:tcW w:w="${col}" w:type="dxa"/></w:tcPr>${para(pPr, runs(text, head ? { bold: true } : {}, links))}</w:tc>`
        })
        .join('')
      return `<w:tr>${head ? '<w:trPr><w:tblHeader/></w:trPr>' : ''}${cellsXml}</w:tr>`
    })
    .join('')
  const grid = Array.from(
    { length: columns },
    () => `<w:gridCol w:w="${col}"/>`
  ).join('')
  return `<w:tbl><w:tblPr>${style}<w:tblW w:w="${col * columns}" w:type="dxa"/>${borders}<w:tblLook w:val="04A0" w:firstRow="1" w:lastRow="0" w:firstColumn="0" w:lastColumn="0" w:noHBand="0" w:noVBand="1"/></w:tblPr><w:tblGrid>${grid}</w:tblGrid>${rows}</w:tbl>`
}

const GRID_BORDERS = `<w:tblBorders>${[
  'top',
  'left',
  'bottom',
  'right',
  'insideH',
  'insideV',
]
  .map(
    (side) => `<w:${side} w:val="single" w:sz="4" w:space="0" w:color="auto"/>`
  )
  .join('')}</w:tblBorders>`

/** Left indent of a list level's text. */
function indentOf(level: number): number {
  return 720 * (level + 1)
}

function body(blocks: Block[], links: Links): string {
  let xml = ''
  let prev: Block['kind'] | null = null
  for (const b of blocks) {
    // Word runs two tables together, and a body may not end in one.
    if (b.kind === 'table' && prev === 'table') xml += para('', '')
    switch (b.kind) {
      case 'p': {
        const pPr =
          (b.style ? `<w:pStyle w:val="${b.style}"/>` : '') +
          (b.indent !== undefined
            ? `<w:ind w:left="${indentOf(b.indent)}"/>`
            : '')
        xml += para(pPr, runs(b.text, {}, links))
        break
      }
      case 'item':
        xml += para(
          `<w:numPr><w:ilvl w:val="${b.level}"/><w:numId w:val="${b.numId}"/></w:numPr>`,
          runs(b.text, {}, links)
        )
        break
      case 'table':
        xml += table(b, links)
        break
      case 'break':
        xml += para('', '<w:r><w:br w:type="page"/></w:r>')
        break
    }
    prev = b.kind
  }
  if (prev === 'table') xml += para('', '')
  return xml
}

const SECTION =
  '<w:sectPr><w:footerReference w:type="default" r:id="rId4"/><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/><w:cols w:space="708"/></w:sectPr>'

/** Clause numbering: format and text of each level. */
const CLAUSE_LEVELS: Array<[string, string]> = [
  ['decimal', '%1.'],
  ['decimal', '%1.%2'],
  ['lowerLetter', '(%3)'],
  ['lowerRoman', '(%4)'],
  ['upperLetter', '(%5)'],
  ['upperRoman', '(%6)'],
  ['decimal', '%7.'],
  ['lowerLetter', '%8.'],
  ['lowerRoman', '%9.'],
]
const BULLET_TEXT = ['•', '–', '•', '–', '•', '–', '•', '–', '•']

function numbering(starts: Map<number, { level: number; start: number }>) {
  const bullets = BULLET_TEXT.map(
    (text, i) =>
      `<w:lvl w:ilvl="${i}"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="${text}"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="${indentOf(i)}" w:hanging="360"/></w:pPr></w:lvl>`
  ).join('')
  const lists = [...starts].map(([id, first]) => {
    const levels = CLAUSE_LEVELS.map(
      ([format, text], i) =>
        `<w:lvl w:ilvl="${i}"><w:start w:val="${i === first.level ? first.start : 1}"/><w:numFmt w:val="${format}"/><w:lvlText w:val="${text}"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="${indentOf(i)}" w:hanging="720"/></w:pPr></w:lvl>`
    ).join('')
    return `<w:abstractNum w:abstractNumId="${id}"><w:multiLevelType w:val="multilevel"/>${levels}</w:abstractNum>`
  })
  const nums = [BULLETS, ...starts.keys()]
    .map(
      (id) => `<w:num w:numId="${id}"><w:abstractNumId w:val="${id}"/></w:num>`
    )
    .join('')
  return `${DECL}<w:numbering xmlns:w="${W}"><w:abstractNum w:abstractNumId="${BULLETS}"><w:multiLevelType w:val="hybridMultilevel"/>${bullets}</w:abstractNum>${lists.join('')}${nums}</w:numbering>`
}

const FONT = 'Times New Roman'

const STYLES = `${DECL}<w:styles xmlns:w="${W}"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="${FONT}" w:hAnsi="${FONT}" w:eastAsia="${FONT}" w:cs="${FONT}"/><w:sz w:val="24"/><w:szCs w:val="24"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="264" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>
<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/><w:pPr><w:jc w:val="both"/></w:pPr></w:style>
<w:style w:type="character" w:default="1" w:styleId="DefaultParagraphFont"><w:name w:val="Default Paragraph Font"/><w:uiPriority w:val="1"/><w:semiHidden/><w:unhideWhenUsed/></w:style>
<w:style w:type="table" w:default="1" w:styleId="TableNormal"><w:name w:val="Normal Table"/><w:uiPriority w:val="99"/><w:semiHidden/><w:unhideWhenUsed/><w:tblPr><w:tblInd w:w="0" w:type="dxa"/><w:tblCellMar><w:top w:w="0" w:type="dxa"/><w:left w:w="108" w:type="dxa"/><w:bottom w:w="0" w:type="dxa"/><w:right w:w="108" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style>
<w:style w:type="numbering" w:default="1" w:styleId="NoList"><w:name w:val="No List"/><w:uiPriority w:val="99"/><w:semiHidden/><w:unhideWhenUsed/></w:style>
<w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="10"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:after="360"/><w:jc w:val="center"/></w:pPr><w:rPr><w:b/><w:bCs/><w:caps/><w:sz w:val="32"/><w:szCs w:val="32"/></w:rPr></w:style>
<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="9"/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="360" w:after="160"/><w:jc w:val="left"/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:bCs/><w:sz w:val="26"/><w:szCs w:val="26"/></w:rPr></w:style>
<w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="9"/><w:unhideWhenUsed/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="240" w:after="120"/><w:jc w:val="left"/><w:outlineLvl w:val="1"/></w:pPr><w:rPr><w:b/><w:bCs/></w:rPr></w:style>
<w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="9"/><w:unhideWhenUsed/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="240" w:after="120"/><w:jc w:val="left"/><w:outlineLvl w:val="2"/></w:pPr><w:rPr><w:b/><w:bCs/><w:i/><w:iCs/></w:rPr></w:style>
<w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="29"/><w:qFormat/><w:pPr><w:ind w:left="720" w:right="720"/></w:pPr><w:rPr><w:i/><w:iCs/></w:rPr></w:style>
<w:style w:type="paragraph" w:styleId="TableText"><w:name w:val="Table Text"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:before="60" w:after="60"/><w:jc w:val="left"/></w:pPr></w:style>
<w:style w:type="paragraph" w:styleId="Footer"><w:name w:val="footer"/><w:basedOn w:val="Normal"/><w:uiPriority w:val="99"/><w:unhideWhenUsed/><w:pPr><w:spacing w:after="0"/><w:jc w:val="center"/></w:pPr><w:rPr><w:sz w:val="20"/><w:szCs w:val="20"/></w:rPr></w:style>
<w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/><w:basedOn w:val="DefaultParagraphFont"/><w:uiPriority w:val="99"/><w:unhideWhenUsed/><w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr></w:style>
<w:style w:type="table" w:styleId="TableGrid"><w:name w:val="Table Grid"/><w:basedOn w:val="TableNormal"/><w:uiPriority w:val="39"/><w:tblPr>${GRID_BORDERS}</w:tblPr></w:style>
</w:styles>`

const SETTINGS = `${DECL}<w:settings xmlns:w="${W}"><w:defaultTabStop w:val="720"/><w:characterSpacingControl w:val="doNotCompress"/><w:compat><w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat></w:settings>`

/** The page number, centred at the foot of each page. */
const FOOTER = `${DECL}<w:ftr xmlns:w="${W}" xmlns:r="${R}"><w:p><w:pPr><w:pStyle w:val="Footer"/><w:jc w:val="center"/></w:pPr><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>1</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p></w:ftr>`

const CONTENT_TYPES = `${DECL}<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/><Override PartName="/word/settings.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml"/><Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>`

const PACKAGE_RELS = `${DECL}<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${REL_TYPE}officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/></Relationships>`

function core(title: string, now: Date): string {
  const when = now.toISOString().replace(/\.\d{3}Z$/, 'Z')
  return `${DECL}<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">${title ? `<dc:title>${esc(title)}</dc:title>` : ''}<dc:creator>Legalese AI</dc:creator><dcterms:created xsi:type="dcterms:W3CDTF">${when}</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">${when}</dcterms:modified></cp:coreProperties>`
}

/** A new .docx from Markdown. */
export function createDocx(
  markdown: string,
  now: Date = new Date()
): CreatedDocx {
  const reader = new Reader()
  reader.read(markdown.replace(/\r\n?/g, '\n'))
  const { blocks, starts } = reader
  const links = new Links()
  const document = `${DECL}<w:document ${W14_NAMESPACES} xmlns:w="${W}" xmlns:r="${R}"><w:body>${withParagraphIds(body(blocks, links))}${SECTION}</w:body></w:document>`
  const documentRels = `${DECL}<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${REL_TYPE}styles" Target="styles.xml"/><Relationship Id="rId2" Type="${REL_TYPE}numbering" Target="numbering.xml"/><Relationship Id="rId3" Type="${REL_TYPE}settings" Target="settings.xml"/><Relationship Id="rId4" Type="${REL_TYPE}footer" Target="footer1.xml"/>${links.rels()}</Relationships>`
  const title = blocks.find(
    (b): b is Block & { kind: 'p' } => b.kind === 'p' && b.style === 'Title'
  )
  const utf8 = (s: string) => new TextEncoder().encode(s)
  const docx = writeParts(
    new Map([
      ['[Content_Types].xml', utf8(CONTENT_TYPES)],
      ['_rels/.rels', utf8(PACKAGE_RELS)],
      ['word/document.xml', utf8(document)],
      ['word/_rels/document.xml.rels', utf8(documentRels)],
      ['word/styles.xml', utf8(STYLES)],
      ['word/numbering.xml', utf8(numbering(starts))],
      ['word/settings.xml', utf8(SETTINGS)],
      ['word/footer1.xml', utf8(FOOTER)],
      ['docProps/core.xml', utf8(core(title ? plain(title.text) : '', now))],
    ])
  )
  let paragraphs = 0
  let tables = 0
  for (const b of blocks) {
    if (b.kind === 'p' || b.kind === 'item') paragraphs++
    if (b.kind === 'table') {
      tables++
      paragraphs += b.rows.length * (b.rows[0]?.length ?? 0)
    }
  }
  return { docx, paragraphs, tables }
}

/** Every paragraph with an id, as Word gives them: the review tools
 *  name paragraphs by it, and would otherwise add their own. */
function withParagraphIds(xml: string): string {
  let n = 0x10000000
  return xml.replace(/<w:p>/g, () => {
    const id = (n++).toString(16).toUpperCase()
    return `<w:p w14:paraId="${id}" w14:textId="${id}">`
  })
}

/** A paragraph's text without its markup. */
function plain(text: string): string {
  return restore(
    spans(protect(text), {}, [])
      .map((s) => s.text)
      .join('')
  )
}
