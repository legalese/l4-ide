import { describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import { checkReview } from '../src/docx/check.js'
import { diffLists } from '../src/docx/diff.js'
import { readDraft, typedLabel, type Draft } from '../src/docx/draft.js'
import {
  mainDocumentPart,
  readParts,
  stripFolioMarkup,
  writeParts,
} from '../src/docx/package.js'
import { findQuote } from '../src/docx/quote.js'
import {
  authorsIn,
  normText,
  paragraphText,
  topLevelParagraphs,
  viewParagraphs,
  withoutParaIds,
} from '../src/docx/wml.js'
import {
  finishPackage,
  withoutTypedNumbers,
  writeReview,
  type Item,
} from '../src/docx/writer.js'
import { P, fixtureDocx } from './review-fixture.js'
import { zip } from './docx-fixture.js'
import { DocxError, ZipPackage } from '../src/docx/zip.js'
import { utf8Parts, utf8Xml } from '../src/docx/encoding.js'

const text = (b: Uint8Array) => new TextDecoder().decode(b)
const bytes = (s: string) => new TextEncoder().encode(s)

describe('docx wml', () => {
  test('top-level paragraphs, nested and empty ones included', () => {
    const xml =
      '<w:body><w:p><w:r><w:t>a</w:t></w:r></w:p>' +
      '<w:p><w:r><w:txbxContent><w:p><w:r><w:t>inner</w:t></w:r></w:p></w:txbxContent></w:r></w:p>' +
      '<w:p w14:paraId="1"/><w:tbl><w:tr><w:tc><w:p><w:pPr/></w:p></w:tc></w:tr></w:tbl></w:body>'
    const { paras, skeleton } = topLevelParagraphs(xml)
    assert.equal(paras.length, 4)
    assert.match(paras[1]!, /inner/)
    assert.equal(
      skeleton,
      '<w:body><P/><P/><P/><w:tbl><w:tr><w:tc><P/></w:tc></w:tr></w:tbl></w:body>'
    )
    assert.throws(() => topLevelParagraphs('<w:p><w:p></w:p>'), /unbalanced/)
  })

  test('paragraph text in each view of its tracked changes', () => {
    const p =
      '<w:p><w:pPr><w:rPr><w:ins w:id="1"/></w:rPr></w:pPr>' +
      '<w:r><w:t>Pay in </w:t></w:r>' +
      '<w:del w:id="2"><w:r><w:delText>30</w:delText></w:r></w:del>' +
      '<w:ins w:id="3"><w:r><w:t>45</w:t></w:r></w:ins>' +
      '<w:r><w:tab/><w:t>days &amp; </w:t><w:noBreakHyphen/><w:t>ok</w:t></w:r>' +
      '<w:r><w:instrText> REF x </w:instrText></w:r>' +
      '<mc:AlternateContent><mc:Choice><w:r><w:t>A</w:t></w:r></mc:Choice>' +
      '<mc:Fallback><w:r><w:t>A</w:t></w:r></mc:Fallback></mc:AlternateContent></w:p>'
    assert.equal(paragraphText(p, 'accept'), 'Pay in 45\tdays & \u2011okA')
    assert.equal(paragraphText(p, 'reject'), 'Pay in 30\tdays & \u2011okA')
    assert.equal(normText(' a \tb[^12]\u2011c\u200b '), 'a b-c')
    assert.equal(
      withoutParaIds('<w:p w14:paraId="AB" w14:textId="77777777" w:x="1">'),
      '<w:p w:x="1">'
    )
  })

  test('a paragraph mark a view takes out runs on into the next', () => {
    const para = (mark: string, body: string) =>
      `<w:p><w:pPr><w:jc w:val="left"/><w:rPr>${mark}<w:b/></w:rPr></w:pPr>${body}</w:p>`
    const t = (s: string) => `<w:r><w:t>${s}</w:t></w:r>`
    const xml =
      '<w:body>' +
      para('', t('One.')) +
      // A paragraph inserted whole: gone when rejecting.
      para('<w:ins w:id="1"/>', `<w:ins w:id="2">${t('New.')}</w:ins>`) +
      // Its mark deleted: joins the next when accepting.
      para('<w:del w:id="3"/>', t('Two ')) +
      para('', t('three.')) +
      // A run's own insertion is not the mark's.
      '<w:p><w:pPr><w:rPr/></w:pPr><w:ins w:id="4"><w:r><w:rPr><w:b/></w:rPr><w:t>Four.</w:t></w:r></w:ins></w:p>' +
      '</w:body>'
    assert.deepEqual(viewParagraphs(xml, 'accept'), [
      'One.',
      'New.',
      'Two three.',
      'Four.',
    ])
    assert.deepEqual(viewParagraphs(xml, 'reject'), [
      'One.',
      'Two',
      'three.',
      '',
    ])
  })

  test('authors named in a part', () => {
    const xml =
      '<w:ins w:author="Ann &amp; Co"/><w:del w:author="Bob"/><w:comment w:author="Bob"/>'
    assert.deepEqual([...authorsIn(xml)], ['Ann & Co', 'Bob'])
  })
})

describe('docx package', () => {
  test('parts written and read back, compressed or stored', () => {
    const parts = new Map([
      ['[Content_Types].xml', bytes('<Types/>')],
      ['word/media/image1.png', new Uint8Array([137, 80, 78, 71, 0, 1, 2])],
      ['word/Überblick.xml', bytes('<x>ä</x>')],
      ['empty.xml', new Uint8Array()],
    ])
    const back = readParts(writeParts(parts))
    assert.deepEqual([...back.keys()], [...parts.keys()])
    for (const [name, data] of parts) {
      assert.deepEqual(back.get(name), data, name)
    }
    // The same parts make the same bytes.
    assert.deepEqual(writeParts(parts), writeParts(parts))
  })

  test('XML parts that are not UTF-8 are re-encoded as UTF-8 for folio', () => {
    const utf8 = '<?xml version="1.0" encoding="UTF-8"?><m>Grüße</m>'
    const declared = (enc: string, body: string): string =>
      `<?xml version="1.0" encoding="${enc}"?>${body}`
    // UTF-16 with a byte order mark, either way round, or without one.
    const le = Buffer.from(declared('utf-16', '<m>Grüße</m>'), 'utf16le')
    const be = Buffer.from(le).swap16()
    for (const data of [
      Buffer.concat([Buffer.from([0xff, 0xfe]), le]),
      Buffer.concat([Buffer.from([0xfe, 0xff]), be]),
      le,
      be,
    ]) {
      assert.equal(text(utf8Xml(new Uint8Array(data))!), utf8)
    }
    // A single-byte encoding the declaration names.
    const latin1 = Buffer.from(declared('ISO-8859-1', '<m>Grüße</m>'), 'latin1')
    assert.equal(text(utf8Xml(new Uint8Array(latin1))!), utf8)
    // Already UTF-8, with or without a mark or a declaration: left alone.
    assert.equal(utf8Xml(bytes(utf8)), null)
    assert.equal(utf8Xml(bytes('\ufeff' + utf8)), null)
    assert.equal(utf8Xml(bytes('<m>Grüße</m>')), null)
    // A label that can't be right, or isn't known: left alone.
    assert.equal(utf8Xml(bytes(declared('UTF-16', '<m/>'))), null)
    assert.equal(utf8Xml(bytes(declared('x-unknown', '<m/>'))), null)

    const zipped = new ZipPackage(fixtureDocx())
    const out = utf8Parts(zipped)
    assert.deepEqual([...out.keys()], ['customXml/item1.xml'])
    assert.equal(
      text(out.get('customXml/item1.xml')!),
      '<?xml version="1.0" encoding="UTF-8"?><metadata><matter>42</matter></metadata>'
    )
  })

  test('folio opens the prepared file; every other part stays as stored', async () => {
    const original = fixtureDocx()
    const d = await readDraft(original)
    assert.notEqual(d.prepared, original)
    const before = readParts(original)
    const after = readParts(d.prepared)
    assert.deepEqual([...after.keys()], [...before.keys()])
    for (const [name, data] of before) {
      if (name === 'customXml/item1.xml') continue
      assert.deepEqual(after.get(name), data, name)
    }
    // Packed bytes copied, not packed again: each deflated part's bytes
    // appear in the new file as they were.
    const styles = Buffer.from(packedOf(original, 'word/styles.xml'))
    assert.ok(Buffer.from(d.prepared).includes(styles))
    // A file with nothing to re-encode is opened as it is.
    const plain = zip({ 'word/document.xml': '<w:document/>' })
    assert.equal(
      new ZipPackage(plain).withParts(new Map()).length,
      plain.length
    )
  })

  test('folio markup comes out; text and other attributes stay', () => {
    const xml =
      '<w:document xmlns:w="w" xmlns:folio="urn:stella:folio:review-history:1" mc:Ignorable="w14 folio">' +
      '<w:p mc:Ignorable="folio"><w:ins w:id="1" folio:resolutionJoins="a&gt;b" w:author="X">' +
      '<w:r><w:t>a portfolio: folio:x="1"</w:t></w:r></w:ins></w:p></w:document>'
    assert.equal(
      stripFolioMarkup(xml),
      '<w:document xmlns:w="w" mc:Ignorable="w14">' +
        '<w:p><w:ins w:id="1" w:author="X">' +
        '<w:r><w:t>a portfolio: folio:x="1"</w:t></w:r></w:ins></w:p></w:document>'
    )
  })

  test('the main document part comes from the package relationships', () => {
    const rels = (target: string) =>
      new Map([
        [
          '_rels/.rels',
          bytes(
            `<Relationships><Relationship Id="r" Type="http://x/officeDocument" Target="${target}"/></Relationships>`
          ),
        ],
      ])
    assert.equal(
      mainDocumentPart(rels('/word/document2.xml')),
      'word/document2.xml'
    )
    assert.equal(mainDocumentPart(new Map()), 'word/document.xml')
  })

  test('parts a review may not change go back as they were', () => {
    const original = readParts(fixtureDocx())
    const saved = new Map(original)
    saved.set('word/settings.xml', bytes('<w:settings/>'))
    saved.delete('word/styles.xml')
    saved.set(
      'customXml/item1.xml',
      bytes('<?xml version="1.0" encoding="UTF-8"?><m/>')
    )
    saved.set(
      'word/document.xml',
      bytes('<w:document xmlns:folio="urn:stella:folio:review-history:1"/>')
    )
    const out = readParts(finishPackage(original, writeParts(saved)))
    for (const name of [
      'word/settings.xml',
      'word/styles.xml',
      'customXml/item1.xml',
    ]) {
      assert.deepEqual(out.get(name), original.get(name), name)
    }
    assert.equal(text(out.get('word/document.xml')!), '<w:document/>')
  })
})

describe('docx diff and quotes', () => {
  test('hunks between two lists', () => {
    assert.deepEqual(diffLists(['a', 'b'], ['a', 'b']), [])
    assert.deepEqual(diffLists(['a', 'b', 'c'], ['a', 'x', 'c']), [
      { aStart: 1, aEnd: 2, bStart: 1, bEnd: 2 },
    ])
    assert.deepEqual(diffLists(['a', 'c'], ['a', 'b', 'c']), [
      { aStart: 1, aEnd: 1, bStart: 1, bEnd: 2 },
    ])
    assert.deepEqual(
      diffLists(['a', 'b', 'c', 'd'], ['x', 'b', 'c', 'y', 'd']),
      [
        { aStart: 0, aEnd: 1, bStart: 0, bEnd: 1 },
        { aStart: 3, aEnd: 3, bStart: 3, bEnd: 4 },
      ]
    )
    assert.deepEqual(diffLists([], ['a']), [
      { aStart: 0, aEnd: 0, bStart: 0, bEnd: 1 },
    ])
    assert.equal(diffLists(['a', 'b', 'c'], ['x', 'y', 'z'], 2), null)
  })

  test('the hunks rebuild the new list from the old', () => {
    const a = 'the quick brown fox jumps over the lazy dog'.split(' ')
    const b = 'a quick red fox jumped over the lazy old dog'.split(' ')
    const hunks = diffLists(a, b)!
    const rebuilt: string[] = []
    let i = 0
    for (const h of hunks) {
      rebuilt.push(...a.slice(i, h.aStart), ...b.slice(h.bStart, h.bEnd))
      i = h.aEnd
    }
    rebuilt.push(...a.slice(i))
    assert.deepEqual(rebuilt, b)
  })

  test('exact, loose and ambiguous quotes', () => {
    const para = 'The Supplier’s fee is\tUSD 1,000 – payable “on demand”.'
    assert.deepEqual(findQuote(para, 'fee is'), {
      ok: true,
      text: 'fee is',
      index: 15,
    })
    const loose = findQuote(
      para,
      'Supplier\'s fee is USD 1,000 - payable "on demand"'
    )
    assert.ok(loose.ok)
    assert.equal(
      loose.text,
      'Supplier’s fee is\tUSD 1,000 – payable “on demand”'
    )
    assert.deepEqual(findQuote('a and b and c', 'and'), {
      ok: false,
      reason: 'ambiguous',
      count: 2,
    })
    assert.deepEqual(findQuote(para, 'nothing like it'), {
      ok: false,
      reason: 'missing',
      count: 0,
    })
    assert.equal(findQuote(para, '').ok, false)
  })
})

describe('docx draft', () => {
  test("a file folio refuses gets a reason, not folio's internals", async () => {
    const doc =
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Hi</w:t></w:r></w:p></w:body></w:document>'
    const quiet = console.error
    console.error = () => {}
    try {
      await assert.rejects(
        readDraft(zip({ 'word/document.xml': doc })),
        (err: unknown) =>
          err instanceof DocxError &&
          err.message === 'it has content the review tools cannot open'
      )
    } finally {
      console.error = quiet
    }
  })

  test('typed clause numbers', () => {
    assert.equal(typedLabel('1.\tEvents'), '1.')
    assert.equal(typedLabel('\t(b)\tLiquidity Event.'), '(b)')
    assert.equal(typedLabel('2.1 The Company'), '2.1')
    assert.equal(typedLabel('(iv) the'), '(iv)')
    assert.equal(typedLabel('A. Background'), 'A.')
    assert.equal(typedLabel('3\tTerm'), '3')
    assert.equal(typedLabel('5 June 2014'), null)
    assert.equal(typedLabel('The Company'), null)
  })

  test('reads the fixture: numbers, clauses, footnote, comment, changes', async () => {
    const d = await readDraft(fixtureDocx())
    const rows = d.blocks.map((b) => [b.id, b.label, b.clause])
    assert.deepEqual(rows.slice(0, 8), [
      [P.title, null, null],
      [P.definitions, '1.', '1'],
      [P.services, '1.1', '1.1'],
      [P.deliver, '1.2', '1.2'],
      [P.onTime, '(a)', '1.2(a)'],
      [P.dueCare, '(b)', '1.2(b)'],
      [P.payment, '2.', '2'],
      [P.pay, '2.1', '2.1'],
    ])
    assert.equal(d.blocks.length, 11)
    assert.equal(
      d.byId.get(P.pay)!.text,
      'The Customer shall pay each invoice within 45 days.'
    )
    assert.match(d.byId.get(P.deliver)!.text, /within 30 days\.\[\^1\]$/)
    assert.deepEqual(d.notes, [
      { mark: '[^1]', text: 'Business days are meant.' },
    ])
    assert.equal(d.comments.length, 1)
    assert.equal(d.comments[0]!.author, 'Jane Reviewer')
    assert.equal(d.comments[0]!.blockId, P.dueCare)
    assert.equal(d.changes, 2)
    // The paragraph without an id gets the same one on every read.
    const again = await readDraft(fixtureDocx())
    assert.equal(again.blocks[10]!.id, d.blocks[10]!.id)
  })
})

describe('docx review', () => {
  test('leaves out numbers typed on paragraphs Word will number', () => {
    const auto = (label: string | null) => ({ label, typed: false })
    const cases: Array<[string | null, string, string, string[]]> = [
      [
        '(b)',
        '(c) in accordance with law.',
        'in accordance with law.',
        ['(c)'],
      ],
      ['(b)', '(c) one\n(d) two', 'one\ntwo', ['(c)', '(d)']],
      ['1.2', '1.3 The Supplier', 'The Supplier', ['1.3']],
      ['(iv)', '(v) more', 'more', ['(v)']],
      ['Article 1', 'Article 2 Definitions', 'Definitions', ['Article 2']],
      // Not shaped like the number, or nothing left without it: kept.
      ['Article 1', 'Section 2 applies.', 'Section 2 applies.', []],
      ['(b)', '(including fees) are due.', '(including fees) are due.', []],
      ['1.', '30 days later.', '30 days later.', []],
      ['(b)', '(c)', '(c)', []],
      [null, '(c) unnumbered', '(c) unnumbered', []],
    ]
    for (const [label, text, want, leftOut] of cases) {
      assert.deepEqual(
        withoutTypedNumbers(text, auto(label)),
        { text: want, leftOut },
        `${label} / ${text}`
      )
    }
    // A number typed into the paragraph itself: Word numbers nothing.
    assert.deepEqual(
      withoutTypedNumbers('(c) typed', { label: '(b)', typed: true }),
      { text: '(c) typed', leftOut: [] }
    )
  })

  const items: Item[] = [
    {
      id: '1',
      paragraph: P.deliver,
      quote: '30 days',
      replace: '20 business days',
      comment: 'Too long.',
    },
    {
      id: '2',
      paragraph: P.dueCare,
      insertAfter: 'in line with good industry practice; and\nin writing.',
      comment: 'Add a standard.',
    },
    {
      id: '3',
      paragraph: P.services,
      quote: 'the Schedule',
      comment: 'Which one?',
    },
    { id: '4', paragraph: P.pay, quote: 'not in it', comment: 'Lost.' },
    { id: '5', paragraph: 'FFFFFFFF', quote: 'x', comment: 'Nowhere.' },
  ]

  let draft: Draft | undefined
  const getDraft = async () => (draft ??= await readDraft(fixtureDocx()))

  test('writes changes, comments and replies, and passes the checks', async () => {
    const d = await getDraft()
    const last = d.blocks[10]!
    const all: Item[] = [
      ...items,
      { id: '6', paragraph: last.id, quote: 'parties', comment: 'Name them.' },
      {
        id: '7',
        paragraph: P.title,
        quote: 'Services',
        replace: 'Service',
        comment: '',
      },
    ]
    const w = await writeReview(d, all, [
      { id: '0', reply: 'Yes, see 1.1.', resolved: true },
      { id: '99', reply: 'Nobody here.' },
    ])
    assert.deepEqual(
      w.placed.map((p) => [p.item.id, p.kind]),
      [
        ['1', 'change'],
        ['2', 'change'],
        ['3', 'comment'],
        ['6', 'comment'],
        ['7', 'change'],
      ]
    )
    assert.deepEqual(
      w.unplaced.map((u) => [u.item.id, u.reason]),
      [
        ['4', `the quoted words are not in paragraph ${P.pay}`],
        ['5', 'there is no paragraph FFFFFFFF in the draft'],
      ]
    )
    assert.deepEqual(w.commentProblems, ['there is no comment 99 in the file'])
    assert.deepEqual(
      checkReview({
        draft: d,
        docx: w.docx,
        placed: w.placed,
        repliedBlocks: w.repliedBlocks,
      }),
      []
    )
    const parts = readParts(w.docx)
    const original = readParts(d.original)
    // Untouched parts byte for byte, the UTF-16 one included.
    for (const name of [
      'word/styles.xml',
      'word/numbering.xml',
      'word/footnotes.xml',
      'customXml/item1.xml',
    ]) {
      assert.deepEqual(parts.get(name), original.get(name), name)
    }
    const doc = text(parts.get('word/document.xml')!)
    assert.equal((doc.match(/w:author="Old Editor"/g) ?? []).length, 2)
    assert.doesNotMatch(doc, /folio/)
    const comments = text(parts.get('word/comments.xml')!)
    for (const s of [
      'Is this standard defined?',
      'Too long.',
      'Yes, see 1.1.',
    ]) {
      assert.ok(comments.includes(s), s)
    }
    // Four comments by Legalese AI and the reply; none for the change
    // that came without one.
    assert.equal((comments.match(/w:author="Legalese AI"/g) ?? []).length, 5)
    assert.deepEqual([...authorsIn(comments)].sort(), [
      'Jane Reviewer',
      'Legalese AI',
    ])
    // Jane's comment is marked done.
    assert.match(
      text(parts.get('word/commentsExtended.xml')!),
      /w15:paraId="20000001" w15:done="1"/
    )
  })

  test('two findings in one paragraph, the second quoting the first', async () => {
    const d = await getDraft()
    const w = await writeReview(
      d,
      [
        {
          id: '1',
          paragraph: P.deliver,
          quote: 'Supplier',
          replace: 'Vendor',
          comment: 'Term.',
        },
        {
          id: '2',
          paragraph: P.deliver,
          quote: 'Vendor shall',
          comment: 'New term here.',
        },
        {
          id: '3',
          paragraph: P.deliver,
          quote: 'Supplier',
          comment: 'Gone by now.',
        },
      ],
      []
    )
    assert.deepEqual(
      w.placed.map((p) => p.item.id),
      ['1', '2']
    )
    assert.deepEqual(
      w.unplaced.map((u) => u.item.id),
      ['3']
    )
    assert.deepEqual(
      checkReview({
        draft: d,
        docx: w.docx,
        placed: w.placed,
        repliedBlocks: [],
      }),
      []
    )
  })

  test('the checks catch a copy that differs from the plan', async () => {
    const d = await getDraft()
    const w = await writeReview(d, items.slice(0, 3), [])
    const parts = readParts(w.docx)
    const check = (changed: Map<string, Uint8Array>) =>
      checkReview({
        draft: d,
        docx: writeParts(changed),
        placed: w.placed,
        repliedBlocks: [],
      })

    const untargeted = new Map(parts)
    untargeted.set(
      'word/document.xml',
      bytes(
        text(parts.get('word/document.xml')!).replace('>Payment<', '>Payments<')
      )
    )
    const p1 = check(untargeted)
    assert.ok(
      p1.some((p) => /changed but no finding names it: “Payment”/.test(p)),
      p1.join('\n')
    )
    assert.ok(p1.some((p) => /rejecting every change/.test(p)))

    const extra = new Map(parts)
    extra.set('word/settings.xml', bytes('<w:settings/>'))
    extra.set('word/vbaProject.bin', new Uint8Array([1, 2, 3]))
    const p2 = check(extra)
    assert.ok(p2.includes('part word/settings.xml changed'))
    assert.ok(p2.includes('unexpected new part word/vbaProject.bin'))

    const author = new Map(parts)
    author.set(
      'word/comments.xml',
      bytes(
        text(parts.get('word/comments.xml')!).replace(
          /w:author="Legalese AI"/,
          'w:author="Mallory"'
        )
      )
    )
    assert.ok(
      check(author).includes('unexpected author “Mallory” in word/comments.xml')
    )

    const marked = new Map(parts)
    marked.set(
      'word/document.xml',
      bytes(
        text(parts.get('word/document.xml')!).replace(
          '<w:body>',
          '<w:body mc:Ignorable="folio">'
        )
      )
    )
    assert.ok(check(marked).includes('folio markup left in word/document.xml'))

    const wrongText = checkReview({
      draft: d,
      docx: w.docx,
      placed: w.placed.map((p) =>
        p.item.id === '1' ? { ...p, after: 'Something else entirely.' } : p
      ),
      repliedBlocks: [],
    })
    assert.ok(
      wrongText.some((p) => /accepting every change/.test(p)),
      wrongText.join('\n')
    )
  })
})

/** An entry's bytes as the zip stores them (packed). */
function packedOf(docx: Uint8Array, name: string): Uint8Array {
  const b = Buffer.from(docx)
  for (let p = 0; p + 30 < b.length; ) {
    if (b.readUInt32LE(p) !== 0x04034b50) break
    const size = b.readUInt32LE(p + 18)
    const nameLength = b.readUInt16LE(p + 26)
    const extra = b.readUInt16LE(p + 28)
    const start = p + 30 + nameLength + extra
    if (b.subarray(p + 30, p + 30 + nameLength).toString() === name) {
      return new Uint8Array(b.subarray(start, start + size))
    }
    p = start + size
  }
  throw new Error(`no ${name}`)
}
