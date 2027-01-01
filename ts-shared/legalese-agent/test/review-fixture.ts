import { zip } from './docx-fixture.js'

const W =
  'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" ' +
  'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" ' +
  'xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml" ' +
  'xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" ' +
  'mc:Ignorable="w14"'

const REL =
  'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
const CT = 'application/vnd.openxmlformats-officedocument.wordprocessingml'

const run = (text: string) =>
  `<w:r><w:t xml:space="preserve">${text}</w:t></w:r>`

const para = (id: string | null, body: string, level?: number) =>
  `<w:p${id ? ` w14:paraId="${id}" w14:textId="77777777"` : ''}>` +
  (level === undefined
    ? ''
    : `<w:pPr><w:numPr><w:ilvl w:val="${level}"/><w:numId w:val="1"/></w:numPr></w:pPr>`) +
  body +
  '</w:p>'

/** Paragraph ids in the fixture. */
export const P = {
  title: '10000001',
  definitions: '10000002',
  services: '10000003',
  deliver: '10000004',
  onTime: '10000005',
  dueCare: '10000006',
  payment: '10000007',
  pay: '10000008',
  fee: '10000009',
  amount: '1000000A',
} as const

const DOCUMENT =
  `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` +
  `<w:document ${W}><w:body>` +
  para(P.title, run('Services Agreement')) +
  para(P.definitions, run('Definitions'), 0) +
  para(
    P.services,
    run('“Services” means the services described in the Schedule.'),
    1
  ) +
  para(
    P.deliver,
    run('The Supplier shall deliver the Services within 30 days.') +
      '<w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:footnoteReference w:id="1"/></w:r>',
    1
  ) +
  para(P.onTime, run('on time; and'), 2) +
  para(
    P.dueCare,
    run('with ') +
      '<w:commentRangeStart w:id="0"/>' +
      run('due care') +
      '<w:commentRangeEnd w:id="0"/>' +
      '<w:r><w:commentReference w:id="0"/></w:r>' +
      run('.'),
    2
  ) +
  para(P.payment, run('Payment'), 0) +
  para(
    P.pay,
    run('The Customer shall pay each invoice within ') +
      '<w:del w:id="11" w:author="Old Editor" w:date="2026-01-02T00:00:00Z"><w:r><w:delText>30</w:delText></w:r></w:del>' +
      '<w:ins w:id="12" w:author="Old Editor" w:date="2026-01-02T00:00:00Z"><w:r><w:t>45</w:t></w:r></w:ins>' +
      run(' days.'),
    1
  ) +
  '<w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/></w:tblPr>' +
  '<w:tblGrid><w:gridCol w:w="4000"/><w:gridCol w:w="4000"/></w:tblGrid><w:tr>' +
  `<w:tc><w:tcPr><w:tcW w:w="4000" w:type="dxa"/></w:tcPr>${para(P.fee, run('Fee'))}</w:tc>` +
  `<w:tc><w:tcPr><w:tcW w:w="4000" w:type="dxa"/></w:tcPr>${para(P.amount, run('USD 1,000'))}</w:tc>` +
  '</w:tr></w:tbl>' +
  para(null, run('Signed by the parties.')) +
  '<w:sectPr><w:pgSz w:w="12240" w:h="15840"/></w:sectPr>' +
  '</w:body></w:document>'

const lvl = (ilvl: number, fmt: string, text: string, indent: number) =>
  `<w:lvl w:ilvl="${ilvl}"><w:start w:val="1"/><w:numFmt w:val="${fmt}"/>` +
  `<w:lvlText w:val="${text}"/><w:lvlJc w:val="left"/>` +
  `<w:pPr><w:ind w:left="${indent}" w:hanging="360"/></w:pPr></w:lvl>`

const NUMBERING =
  `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` +
  `<w:numbering ${W}><w:abstractNum w:abstractNumId="0">` +
  '<w:multiLevelType w:val="multilevel"/>' +
  lvl(0, 'decimal', '%1.', 360) +
  lvl(1, 'decimal', '%1.%2', 720) +
  lvl(2, 'lowerLetter', '(%3)', 1080) +
  '</w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>'

const STYLES =
  `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` +
  `<w:styles ${W}><w:style w:type="paragraph" w:default="1" w:styleId="Normal">` +
  '<w:name w:val="Normal"/></w:style></w:styles>'

const FOOTNOTES =
  `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` +
  `<w:footnotes ${W}>` +
  '<w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>' +
  '<w:footnote w:type="continuationSeparator" w:id="0"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:footnote>' +
  '<w:footnote w:id="1"><w:p><w:r><w:footnoteRef/></w:r>' +
  run(' Business days are meant.') +
  '</w:p></w:footnote></w:footnotes>'

const COMMENTS =
  `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` +
  `<w:comments ${W}><w:comment w:id="0" w:author="Jane Reviewer" w:date="2026-01-03T00:00:00Z" w:initials="JR">` +
  `<w:p w14:paraId="20000001" w14:textId="77777777">${run('Is this standard defined?')}</w:p>` +
  '</w:comment></w:comments>'

const SETTINGS =
  `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` +
  `<w:settings ${W}><w:defaultTabStop w:val="720"/></w:settings>`

const CORE =
  `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` +
  '<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" ' +
  'xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" ' +
  'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">' +
  '<dc:title>Services Agreement</dc:title><dc:creator>Jane Reviewer</dc:creator>' +
  '</cp:coreProperties>'

const CONTENT_TYPES =
  `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` +
  '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
  '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
  '<Default Extension="xml" ContentType="application/xml"/>' +
  `<Override PartName="/word/document.xml" ContentType="${CT}.document.main+xml"/>` +
  `<Override PartName="/word/styles.xml" ContentType="${CT}.styles+xml"/>` +
  `<Override PartName="/word/numbering.xml" ContentType="${CT}.numbering+xml"/>` +
  `<Override PartName="/word/footnotes.xml" ContentType="${CT}.footnotes+xml"/>` +
  `<Override PartName="/word/comments.xml" ContentType="${CT}.comments+xml"/>` +
  `<Override PartName="/word/settings.xml" ContentType="${CT}.settings+xml"/>` +
  '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>' +
  '</Types>'

const ROOT_RELS =
  `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` +
  '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
  `<Relationship Id="rId1" Type="${REL}/officeDocument" Target="word/document.xml"/>` +
  '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>' +
  '</Relationships>'

const DOC_RELS =
  `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` +
  '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
  `<Relationship Id="rId1" Type="${REL}/styles" Target="styles.xml"/>` +
  `<Relationship Id="rId2" Type="${REL}/numbering" Target="numbering.xml"/>` +
  `<Relationship Id="rId3" Type="${REL}/footnotes" Target="footnotes.xml"/>` +
  `<Relationship Id="rId4" Type="${REL}/comments" Target="comments.xml"/>` +
  `<Relationship Id="rId5" Type="${REL}/settings" Target="settings.xml"/>` +
  `<Relationship Id="rId6" Type="${REL}/customXml" Target="../customXml/item1.xml"/>` +
  '</Relationships>'

/** A metadata part in UTF-16, as document-management systems write
 *  it; with a byte order mark unless `mark` is false. */
export function utf16Part(order: 'le' | 'be' = 'le', mark = true): Uint8Array {
  const text =
    (mark ? '\ufeff' : '') +
    '<?xml version="1.0" encoding="utf-16"?><metadata><matter>42</matter></metadata>'
  const out = new Uint8Array(text.length * 2)
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i)
    const [lo, hi] = order === 'le' ? [0, 1] : [1, 0]
    out[i * 2 + lo] = c & 0xff
    out[i * 2 + hi] = c >> 8
  }
  return out
}

/**
 * A small agreement with what review has to cope with: multilevel
 * numbering (1. / 1.1 / (a)), a footnote, another author's comment and
 * tracked change, a table, a paragraph without an id, and a UTF-16 part.
 */
export function fixtureDocx(): Uint8Array {
  return zip({
    '[Content_Types].xml': CONTENT_TYPES,
    '_rels/.rels': ROOT_RELS,
    'docProps/core.xml': CORE,
    'word/document.xml': DOCUMENT,
    'word/_rels/document.xml.rels': DOC_RELS,
    'word/styles.xml': STYLES,
    'word/numbering.xml': NUMBERING,
    'word/footnotes.xml': FOOTNOTES,
    'word/comments.xml': COMMENTS,
    'word/settings.xml': SETTINGS,
    'customXml/item1.xml': utf16Part(),
  })
}
