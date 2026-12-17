import { describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import {
  DOCX_MEDIA_TYPE,
  DocxError,
  docxToText,
  isDocxAttachment,
  readDocx,
} from '../src/index.js'
import { docxToTextAsync, forFolio } from '../src/docx-browser.js'
import { FolioDoc } from '../src/docx/folio.js'
import { parseXml } from '../src/docx/xml.js'
import { ZipPackage } from '../src/docx/zip.js'
import { docx, lvl, numPr, p, run, zip } from './docx-fixture.js'
import { fixtureDocx } from './review-fixture.js'

const labels = (bytes: Uint8Array): string[] =>
  readDocx(bytes).paragraphs.map((x) => `${x.label}|${x.text}`)

describe('Word paragraph numbers', () => {
  const numbering = [
    // 1: clauses, (a) and (i) items
    `<w:abstractNum w:abstractNumId="1">${lvl(0, 'decimal', '%1.')}${lvl(1, 'decimal', '%1.%2')}${lvl(2, 'lowerLetter', '(%3)')}${lvl(3, 'lowerRoman', '(%4)')}</w:abstractNum>`,
    // 2: letters past Z, a legal level, a level that never restarts
    `<w:abstractNum w:abstractNumId="2"><w:lvl w:ilvl="0"><w:start w:val="26"/><w:numFmt w:val="upperLetter"/><w:lvlText w:val="%1."/></w:lvl>${lvl(1, 'decimal', '%1.%2', '<w:isLgl/>')}${lvl(2, 'decimal', '[%3]', '<w:lvlRestart w:val="0"/>')}</w:abstractNum>`,
    // 3: two decimal levels
    `<w:abstractNum w:abstractNumId="3">${lvl(0, 'decimal', '%1')}${lvl(1, 'decimal', '%1.%2')}</w:abstractNum>`,
    // 4: unnumbered schedule headings over numbered paragraphs
    `<w:abstractNum w:abstractNumId="4">${lvl(0, 'none', '')}${lvl(1, 'decimal', '%2.')}</w:abstractNum>`,
    // 5: bullets, one from the Symbol font
    `<w:abstractNum w:abstractNumId="5">${lvl(0, 'bullet', '')}${lvl(1, 'bullet', 'o')}</w:abstractNum>`,
    '<w:num w:numId="1"><w:abstractNumId w:val="1"/></w:num>',
    '<w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>',
    '<w:num w:numId="3"><w:abstractNumId w:val="1"/><w:lvlOverride w:ilvl="2"><w:startOverride w:val="1"/></w:lvlOverride></w:num>',
    '<w:num w:numId="4"><w:abstractNumId w:val="2"/></w:num>',
    '<w:num w:numId="5"><w:abstractNumId w:val="3"/></w:num>',
    '<w:num w:numId="6"><w:abstractNumId w:val="4"/></w:num>',
    '<w:num w:numId="7"><w:abstractNumId w:val="5"/></w:num>',
  ].join('')
  const styles = [
    '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"/>',
    `<w:style w:type="paragraph" w:styleId="Heading1"><w:basedOn w:val="Normal"/><w:pPr>${numPr(1, 0)}</w:pPr></w:style>`,
    '<w:style w:type="paragraph" w:styleId="Heading2"><w:basedOn w:val="Heading1"/><w:pPr><w:numPr><w:ilvl w:val="1"/></w:numPr></w:pPr></w:style>',
  ].join('')
  const style = (id: string): string => `<w:pStyle w:val="${id}"/>`

  test('counts the way Word does', () => {
    const body = [
      p('Definitions', style('Heading1')),
      p('Terms', numPr(1, 1)),
      p('first', numPr(1, 2)),
      p('second', numPr(1, 2)),
      p('sub', numPr(1, 3)),
      p('', numPr(1, 1)), // empty, but Word counts it
      p('Next', numPr(1, 1)),
      p('shared', numPr(2, 1)), // another list on the same definition
      p('one', numPr(1, 2)),
      p('two', numPr(1, 2)),
      p('restarted', numPr(3, 2)), // overrides the (a) start
      p('continued', numPr(3, 2)),
      p(
        'Not numbered',
        `${style('Heading1')}<w:numPr><w:numId w:val="0"/></w:numPr>`
      ),
      p('Payment', style('Heading1')),
      p('From the style', style('Heading2')),
      p('Plain'),
    ].join('')
    assert.deepEqual(labels(docx({ body, numbering, styles })), [
      '1.|Definitions',
      '1.1|Terms',
      '(a)|first',
      '(b)|second',
      '(i)|sub',
      '1.3|Next',
      '1.4|shared',
      '(a)|one',
      '(b)|two',
      '(a)|restarted',
      '(b)|continued',
      '|Not numbered',
      '2.|Payment',
      '2.1|From the style',
      '|Plain',
    ])
  })

  test('formats, legal numbering and levels that never restart', () => {
    const body = [
      p('Z', numPr(4, 0)),
      p('legal', numPr(4, 1)),
      p('item', numPr(4, 2)),
      p('AA', numPr(4, 0)),
      p('item', numPr(4, 2)),
    ].join('')
    assert.deepEqual(labels(docx({ body, numbering })), [
      'Z.|Z',
      '26.1|legal',
      '[1]|item',
      'AA.|AA',
      '[2]|item',
    ])
  })

  test('a list starting at a deeper level counts the levels above it', () => {
    const body = [
      p('deep', numPr(5, 1)),
      p('top', numPr(5, 0)),
      p('deep again', numPr(5, 1)),
    ].join('')
    assert.deepEqual(labels(docx({ body, numbering })), [
      '1.1|deep',
      '2|top',
      '2.1|deep again',
    ])
  })

  test('an unnumbered level still restarts the levels below it', () => {
    const body = [
      p('Schedule 1', numPr(6, 0)),
      p('a', numPr(6, 1)),
      p('b', numPr(6, 1)),
      p('Schedule 2', numPr(6, 0)),
      p('c', numPr(6, 1)),
    ].join('')
    assert.deepEqual(labels(docx({ body, numbering })), [
      '|Schedule 1',
      '1.|a',
      '2.|b',
      '|Schedule 2',
      '1.|c',
    ])
  })

  test('bullets', () => {
    const body = [p('dot', numPr(7, 0)), p('circle', numPr(7, 1))].join('')
    assert.deepEqual(labels(docx({ body, numbering })), ['•|dot', 'o|circle'])
  })
})

describe('Word document text', () => {
  test('marks tracked changes and skips hidden text', () => {
    const body =
      '<w:p><w:r><w:t xml:space="preserve">Fees are </w:t></w:r>' +
      '<w:ins w:id="1" w:author="Ann"><w:r><w:t xml:space="preserve">net </w:t></w:r></w:ins>' +
      '<w:del w:id="2" w:author="Bob"><w:r><w:delText xml:space="preserve">gross </w:delText></w:r></w:del>' +
      '<w:r><w:t>of tax</w:t></w:r>' +
      '<w:r><w:rPr><w:vanish/></w:rPr><w:t>SECRET</w:t></w:r>' +
      '<w:r><w:t>. By e</w:t><w:noBreakHyphen/><w:t>mail:</w:t><w:tab/><w:t>a&amp;b</w:t></w:r></w:p>'
    const text = docxToText(docx({ body }))
    assert.equal(
      text,
      '[Word document as text: tracked changes by Ann, Bob shown as [+inserted+] and [-deleted-].]\n\n' +
        'Fees are [+net +][-gross -]of tax. By e-mail:\ta&b'
    )
  })

  test('tables, text boxes and equations', () => {
    const cell = (inner: string): string => `<w:tc><w:tcPr/>${inner}</w:tc>`
    const body =
      '<w:tbl><w:tblPr/>' +
      `<w:tr>${cell(p('A1'))}${cell(p('B1'))}</w:tr>` +
      `<w:tr>${cell(p('x') + p('y'))}${cell(p(''))}</w:tr>` +
      `<w:tr>${cell(p(''))}${cell(p(''))}</w:tr>` +
      '</w:tbl>' +
      '<w:p><w:r><w:t>Before the box.</w:t></w:r><w:r><mc:AlternateContent>' +
      `<mc:Choice Requires="wps"><w:drawing><wps:txbx xmlns:wps="urn:wps"><w:txbxContent>${p('Box text')}</w:txbxContent></wps:txbx></w:drawing></mc:Choice>` +
      `<mc:Fallback><w:pict><v:textbox xmlns:v="urn:v"><w:txbxContent>${p('Box text')}</w:txbxContent></v:textbox></w:pict></mc:Fallback>` +
      '</mc:AlternateContent></w:r></w:p>' +
      '<w:p><w:r><w:t xml:space="preserve">Where </w:t></w:r><m:oMath xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"><m:r><m:t>x+1</m:t></m:r></m:oMath></w:p>'
    assert.deepEqual(readDocx(docx({ body })).lines, [
      '| A1 | B1 |',
      '| x / y |  |',
      'Before the box.',
      'Box text',
      'Where x+1',
    ])
  })

  test('numbers footnotes in the order the text refers to them', () => {
    const ref = (id: number): string =>
      `<w:r><w:footnoteReference w:id="${id}"/></w:r>`
    const note = (id: number, text: string, type = ''): string =>
      `<w:footnote w:id="${id}"${type ? ` w:type="${type}"` : ''}><w:p><w:r><w:footnoteRef/></w:r>${run(` ${text}`)}</w:p></w:footnote>`
    const body = `<w:p>${run('See')}${ref(5)}${run(' and')}${ref(2)}${run('.')}</w:p>`
    const footnotes =
      note(-1, '', 'separator') +
      note(0, '', 'continuationSeparator') +
      note(2, 'Second note') +
      note(5, 'First note') +
      note(9, 'Never referred to')
    const text = docxToText(docx({ body, footnotes }))
    assert.equal(
      text,
      '[Word document as text: notes at the end.]\n\n' +
        'See[^1] and[^2].\n\n' +
        'Footnotes:\n[^1] First note\n[^2] Second note'
    )
  })

  test('lists comments with what they are on, replies and resolved', () => {
    const numbering =
      `<w:abstractNum w:abstractNumId="1">${lvl(0, 'decimal', '%1.')}</w:abstractNum>` +
      '<w:num w:numId="1"><w:abstractNumId w:val="1"/></w:num>'
    const body =
      `<w:p><w:pPr>${numPr(1, 0)}</w:pPr>${run('Act with ')}` +
      '<w:commentRangeStart w:id="7"/>' +
      run('due care') +
      '<w:commentRangeEnd w:id="7"/><w:r><w:commentReference w:id="7"/></w:r>' +
      `${run('.')}</w:p>` +
      `<w:p>${run('Unnumbered')}<w:r><w:commentReference w:id="9"/></w:r></w:p>`
    const comment = (
      id: number,
      author: string,
      paraId: string,
      text: string
    ): string =>
      `<w:comment w:id="${id}" w:author="${author}"><w:p w14:paraId="${paraId}"><w:r><w:annotationRef/></w:r>${run(text)}</w:p></w:comment>`
    const comments =
      comment(7, 'Jane', 'AAA00001', 'Which standard?') +
      comment(8, 'Ann', 'AAA00002', 'Good industry practice.') +
      comment(9, 'Bob', 'AAA00003', 'Fine.')
    const commentsExtended =
      '<w15:commentEx w15:paraId="AAA00001" w15:done="1"/>' +
      '<w15:commentEx w15:paraId="AAA00002" w15:paraIdParent="AAA00001" w15:done="0"/>'
    const text = docxToText(
      docx({ body, numbering, comments, commentsExtended })
    )
    assert.equal(
      text,
      '[Word document as text: paragraph numbers as Word shows them; comments at the end.]\n\n' +
        '1. Act with due care.\n' +
        'Unnumbered\n\n' +
        'Comments:\n' +
        '- Jane in 1 on “due care”: Which standard? (resolved)\n' +
        '  - Ann: Good industry practice.\n' +
        '- Bob: Fine.'
    )
  })

  test('reads a document whatever prefix it gives the Word namespace', () => {
    const body = p('Hello', '', 'ns0')
    assert.deepEqual(readDocx(docx({ body, prefix: 'ns0' })).lines, ['Hello'])
  })

  test('reads a UTF-16 document part', () => {
    const xml =
      '<?xml version="1.0" encoding="UTF-16"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Grüße</w:t></w:r></w:p></w:body></w:document>'
    const bytes = zip({
      'word/document.xml': Buffer.concat([
        Buffer.from([0xff, 0xfe]),
        Buffer.from(xml, 'utf16le'),
      ]),
    })
    assert.deepEqual(readDocx(bytes).lines, ['Grüße'])
  })

  test('reads stored (uncompressed) parts', () => {
    const xml =
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Stored</w:t></w:r></w:p></w:body></w:document>'
    const bytes = zip({ 'word/document.xml': xml }, { stored: true })
    assert.deepEqual(readDocx(bytes).lines, ['Stored'])
  })

  test('refuses files it cannot read, with a reason', () => {
    const doc =
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body/></w:document>'
    const cases: Array<[Uint8Array, RegExp]> = [
      [new Uint8Array(Buffer.from('plain text, not a zip')), /not a Word file/],
      [zip({ 'notes.txt': 'x' }), /no document/],
      [zip({ 'word/document.xml': '<w:document><w:body>' }), /malformed/],
      // A part that unpacks to more than it says: refused, not inflated.
      [
        zip(
          { 'word/document.xml': doc },
          { lieAboutSize: 'word/document.xml' }
        ),
        /damaged/,
      ],
    ]
    for (const [bytes, reason] of cases) {
      assert.throws(
        () => docxToText(bytes),
        (err: unknown) => err instanceof DocxError && reason.test(err.message)
      )
    }
  })

  test('knows a Word attachment by its type or its name', () => {
    assert.equal(
      isDocxAttachment({ name: 'a.bin', mediaType: DOCX_MEDIA_TYPE }),
      true
    )
    assert.equal(
      isDocxAttachment({
        name: 'Draft.DOCX',
        mediaType: 'application/octet-stream',
      }),
      true
    )
    assert.equal(
      isDocxAttachment({ name: 'a.pdf', mediaType: 'application/pdf' }),
      false
    )
  })
})

describe('Word files built to exhaust the reader', () => {
  const refuses = (bytes: Uint8Array, reason: RegExp): void => {
    assert.throws(
      () => docxToText(bytes),
      (err: unknown) => err instanceof DocxError && reason.test(err.message)
    )
  }

  test('a huge list start or level text still gives short numbers', () => {
    const numbering = [
      `<w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:start w:val="2000000000"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="(%1)"/></w:lvl></w:abstractNum>`,
      `<w:abstractNum w:abstractNumId="2">${lvl(0, 'upperLetter', '%1')}</w:abstractNum>`,
      `<w:abstractNum w:abstractNumId="3">${lvl(0, 'decimal', `${'x'.repeat(10_000)}%1`)}</w:abstractNum>`,
      '<w:num w:numId="1"><w:abstractNumId w:val="1"/></w:num>',
      '<w:num w:numId="2"><w:abstractNumId w:val="2"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="2000000000"/></w:lvlOverride></w:num>',
      '<w:num w:numId="3"><w:abstractNumId w:val="3"/></w:num>',
    ].join('')
    const body = [
      ...Array.from({ length: 40 }, () => p('Item', numPr(1, 0))),
      p('Override', numPr(2, 0)),
      p('Long', numPr(3, 0)),
    ].join('')
    const paragraphs = readDocx(docx({ body, numbering })).paragraphs
    assert.equal(paragraphs[0]!.label, '(32767)')
    assert.equal(paragraphs[39]!.label, '(32806)')
    assert.equal(paragraphs[40]!.label, '32767')
    assert.equal(paragraphs[41]!.label, 'x'.repeat(64))
  })

  test('letters past 32 of a kind become digits', () => {
    const numbering = [
      `<w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:start w:val="832"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%1"/></w:lvl></w:abstractNum>`,
      '<w:num w:numId="1"><w:abstractNumId w:val="1"/></w:num>',
    ].join('')
    const body = [p('a', numPr(1, 0)), p('b', numPr(1, 0))].join('')
    assert.deepEqual(labels(docx({ body, numbering })), [
      `${'z'.repeat(32)}|a`,
      '833|b',
    ])
  })

  test('refuses a part that unpacks far beyond its size', () => {
    const body = '<w:p/>'.repeat(1_000_000)
    refuses(docx({ body }), /too large to read/)
  })

  test('refuses a part with too many elements, however it is packed', () => {
    const xml = `<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>${'<w:p/>'.repeat(1_000_001)}</w:body></w:document>`
    refuses(
      zip({ 'word/document.xml': xml }, { stored: true }),
      /too large to read/
    )
  })

  test('counts elements across the parts of a file, and nesting', () => {
    const xml = `<a>${'<b/>'.repeat(10)}</a>`
    const budget = { elements: 20 }
    parseXml(xml, budget)
    assert.equal(budget.elements, 9)
    assert.throws(() => parseXml(xml, budget), /too large to read/)
    const deep = `${'<a>'.repeat(101)}${'</a>'.repeat(101)}`
    assert.throws(() => parseXml(deep), /nested too deep/)
    parseXml(`${'<a>'.repeat(100)}${'</a>'.repeat(100)}`)
  })

  test('refuses too many parts, and files over 50 MB', () => {
    const parts: Record<string, string> = {}
    for (let i = 0; i < 4097; i++) parts[`p${i}.xml`] = '<a/>'
    refuses(zip(parts), /too many parts/)
    refuses(new Uint8Array(50 * 1024 * 1024 + 1), /over 50 MB/)
  })

  test('refuses a document type declaration, which Word never writes', () => {
    const xml =
      '<?xml version="1.0"?><!DOCTYPE w:document [<!ENTITY x SYSTEM "file:///etc/passwd">]><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>&x;</w:t></w:r></w:p></w:body></w:document>'
    refuses(zip({ 'word/document.xml': xml }), /document type declaration/)
  })

  test('counts attributes across the parts of a file', () => {
    const budget = { elements: 100, attributes: 5 }
    parseXml('<a x="1" y="2"><b z="3"/></a>', budget)
    assert.equal(budget.attributes, 2)
    assert.throws(
      () => parseXml('<a x="1" y="2"><b z="3"/></a>', budget),
      /too large to read/
    )
  })

  test('comment ranges that never close leave other quotes alone', () => {
    const open = Array.from(
      { length: 3000 },
      (_, i) => `<w:commentRangeStart w:id="${i + 10}"/>`
    ).join('')
    const body =
      `<w:p>${open}${run('with ')}<w:commentRangeStart w:id="1"/>${run('due care')}<w:commentRangeEnd w:id="1"/></w:p>` +
      Array.from({ length: 3000 }, () => p('More text.')).join('')
    const comments = `<w:comment w:id="1" w:author="Ann"><w:p>${run('Which standard?')}</w:p></w:comment>`
    const doc = readDocx(docx({ body, comments }))
    assert.equal(doc.comments[0]!.quote, 'due care')
  })
})

describe('Word files read where there is no Node', () => {
  const W =
    'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
  const T =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
  const rels = (...targets: Array<[string, string]>): string =>
    `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${targets
      .map(
        ([type, target], i) =>
          `<Relationship Id="rId${i + 1}" Type="${T}/${type}" Target="${target}"/>`
      )
      .join('')}</Relationships>`
  const numbered = `<w:document ${W}><w:body>${p('Clause', numPr(1, 0))}</w:body></w:document>`
  const numbering = `<w:numbering ${W}><w:abstractNum w:abstractNumId="1">${lvl(0, 'decimal', '%1.')}</w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="1"/></w:num></w:numbering>`

  test('gives the text Node gives, through a DecompressionStream', async () => {
    const files = [
      fixtureDocx(),
      docx({ body: p('Stored') }),
      zip({ 'word/document.xml': numbered }, { stored: true }),
    ]
    for (const bytes of files) {
      assert.equal(await docxToTextAsync(bytes), docxToText(bytes))
    }
    assert.match(await docxToTextAsync(fixtureDocx()), /^1\.1 /m)
  })

  test('keeps the limits: a part that unpacks beyond its size', async () => {
    const lying = zip(
      { 'word/document.xml': numbered },
      { lieAboutSize: 'word/document.xml' }
    )
    await assert.rejects(
      docxToTextAsync(lying),
      (err: unknown) => err instanceof DocxError && /damaged/.test(err.message)
    )
    const notUnpacked = new ZipPackage(docx({ body: p('x') }), null)
    assert.throws(
      () => notUnpacked.read('word/document.xml'),
      (err: unknown) =>
        err instanceof DocxError && /not unpacked/.test(err.message)
    )
  })

  test('prepares a file for folio, and puts its own encodings back on save', async () => {
    const plain = docx({ body: p('Plain') })
    const same = await forFolio(plain)
    assert.equal(same.docx, plain)
    assert.equal(await same.restore(plain), plain)

    // The fixture's metadata part is UTF-16: folio refuses the file as is.
    const original = fixtureDocx()
    await assert.rejects(FolioDoc.open(original))
    const f = await forFolio(original)
    const folio = await FolioDoc.open(f.docx)
    const saved = await folio.save()
    // Node unpacks to a Buffer, a stored part reads as a Uint8Array.
    const part = (z: ZipPackage, name: string) => new Uint8Array(z.read(name)!)
    const item = (b: Uint8Array) =>
      part(new ZipPackage(b), 'customXml/item1.xml')
    assert.match(new TextDecoder().decode(item(saved)), /encoding="UTF-8"/)
    const restored = await f.restore(saved)
    assert.deepEqual(item(restored), item(original))
    // Everything else is folio's save, unchanged.
    const before = new ZipPackage(saved)
    const after = new ZipPackage(restored)
    assert.deepEqual(after.names, before.names)
    for (const name of before.names) {
      if (name === 'customXml/item1.xml') continue
      assert.deepEqual(part(after, name), part(before, name), name)
    }
    assert.equal(docxToText(restored), docxToText(saved))
  })

  test('finds parts by relative, parent and absolute targets', () => {
    const inWord = zip({
      '_rels/.rels': rels(['officeDocument', '/word/document.xml']),
      'word/document.xml': numbered,
      'word/_rels/document.xml.rels': rels([
        'numbering',
        './../word/./numbering.xml',
      ]),
      'word/numbering.xml': numbering,
    })
    const atRoot = zip({
      '_rels/.rels': rels(['officeDocument', 'main.xml']),
      'main.xml': numbered,
      '_rels/main.xml.rels': rels(['numbering', 'lists/numbering.xml']),
      'lists/numbering.xml': numbering,
    })
    assert.deepEqual(labels(inWord), ['1.|Clause'])
    assert.deepEqual(labels(atRoot), ['1.|Clause'])
  })
})
