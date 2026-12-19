import { crc32, deflateRawSync } from 'node:zlib'

/** A zip of the given parts; deflated unless `stored`. */
export function zip(
  parts: Record<string, string | Uint8Array>,
  options: { stored?: boolean; lieAboutSize?: string } = {}
): Uint8Array {
  const local: Buffer[] = []
  const central: Buffer[] = []
  let offset = 0
  for (const [name, content] of Object.entries(parts)) {
    const data = Buffer.from(content)
    const packed = options.stored ? data : deflateRawSync(data)
    const nameBytes = Buffer.from(name)
    const size = name === options.lieAboutSize ? 1 : data.length
    const head = Buffer.alloc(30)
    head.writeUInt32LE(0x04034b50, 0)
    head.writeUInt16LE(20, 4)
    head.writeUInt16LE(options.stored ? 0 : 8, 8)
    head.writeUInt32LE(crc32(data), 14)
    head.writeUInt32LE(packed.length, 18)
    head.writeUInt32LE(size, 22)
    head.writeUInt16LE(nameBytes.length, 26)
    local.push(head, nameBytes, packed)
    const dir = Buffer.alloc(46)
    dir.writeUInt32LE(0x02014b50, 0)
    dir.writeUInt16LE(20, 4)
    dir.writeUInt16LE(20, 6)
    dir.writeUInt16LE(options.stored ? 0 : 8, 10)
    dir.writeUInt32LE(crc32(data), 16)
    dir.writeUInt32LE(packed.length, 20)
    dir.writeUInt32LE(size, 24)
    dir.writeUInt16LE(nameBytes.length, 28)
    dir.writeUInt32LE(offset, 42)
    central.push(dir, nameBytes)
    offset += 30 + nameBytes.length + packed.length
  }
  const dirBytes = Buffer.concat(central)
  const end = Buffer.alloc(22)
  end.writeUInt32LE(0x06054b50, 0)
  end.writeUInt16LE(central.length / 2, 8)
  end.writeUInt16LE(central.length / 2, 10)
  end.writeUInt32LE(dirBytes.length, 12)
  end.writeUInt32LE(offset, 16)
  return new Uint8Array(Buffer.concat([...local, dirBytes, end]))
}

const W = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'
const R = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
const W14 = 'http://schemas.microsoft.com/office/word/2010/wordml'
const W15 = 'http://schemas.microsoft.com/office/word/2012/wordml'
const MC = 'http://schemas.openxmlformats.org/markup-compatibility/2006'

/** The inner XML of the parts a test needs; the rest is filled in. */
export interface DocxParts {
  body: string
  numbering?: string
  styles?: string
  footnotes?: string
  comments?: string
  commentsExtended?: string
  /** The main namespace's prefix, `w` unless a test says otherwise. */
  prefix?: string
}

/** A .docx built from the given parts. */
export function docx(p: DocxParts): Uint8Array {
  const w = p.prefix ?? 'w'
  const ns = `xmlns:${w}="${W}" xmlns:r="${R}" xmlns:w14="${W14}" xmlns:w15="${W15}" xmlns:mc="${MC}"`
  const decl = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
  const rels: string[] = []
  const parts: Record<string, string> = {
    '[Content_Types].xml': `${decl}<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>`,
    '_rels/.rels': `${decl}<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>`,
    'word/document.xml': `${decl}<${w}:document ${ns}><${w}:body>${p.body}</${w}:body></${w}:document>`,
  }
  const add = (
    key: keyof DocxParts,
    file: string,
    root: string,
    type: string
  ): void => {
    const inner = p[key]
    if (inner === undefined) return
    parts[`word/${file}`] =
      `${decl}<w:${root} ${ns.replace(`xmlns:${w}=`, 'xmlns:w=')}>${inner}</w:${root}>`
    rels.push(
      `<Relationship Id="rId${rels.length + 1}" Type="${type}" Target="${file}"/>`
    )
  }
  const T =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
  add('numbering', 'numbering.xml', 'numbering', `${T}/numbering`)
  add('styles', 'styles.xml', 'styles', `${T}/styles`)
  add('footnotes', 'footnotes.xml', 'footnotes', `${T}/footnotes`)
  add('comments', 'comments.xml', 'comments', `${T}/comments`)
  add(
    'commentsExtended',
    'commentsExtended.xml',
    'commentsEx',
    'http://schemas.microsoft.com/office/2011/relationships/commentsExtended'
  )
  parts['word/_rels/document.xml.rels'] =
    `${decl}<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${rels.join('')}</Relationships>`
  return zip(parts)
}

/** A paragraph: `p('text')`, or with paragraph properties. */
export function p(text: string, pPr = '', w = 'w'): string {
  return `<${w}:p>${pPr ? `<${w}:pPr>${pPr}</${w}:pPr>` : ''}${run(text, w)}</${w}:p>`
}

export function run(text: string, w = 'w'): string {
  return text === ''
    ? ''
    : `<${w}:r><${w}:t xml:space="preserve">${text}</${w}:t></${w}:r>`
}

/** Paragraph properties numbering a paragraph directly. */
export function numPr(numId: number, ilvl: number): string {
  return `<w:numPr><w:ilvl w:val="${ilvl}"/><w:numId w:val="${numId}"/></w:numPr>`
}

/** A list level. */
export function lvl(
  ilvl: number,
  format: string,
  text: string,
  extra = ''
): string {
  return `<w:lvl w:ilvl="${ilvl}"><w:start w:val="1"/><w:numFmt w:val="${format}"/>${extra}<w:lvlText w:val="${text}"/></w:lvl>`
}
