import { describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import {
  BUILTIN_TOOLS,
  BuiltinTools,
  ToolDispatcher,
  categoriesForCall,
  fixedPermissionPolicy,
  readDocx,
  type ResolvedPath,
} from '../src/index.js'
import { createDocx } from '../src/docx/create.js'
import { readDraft } from '../src/docx/draft.js'
import { inProcessDocxEngine } from '../src/docx-engine.js'
import { readParts } from '../src/docx/package.js'
import {
  FakeL4Language,
  MemoryWorkspace,
  RecordingInteraction,
  silentLogger,
  uriOf,
  ROOT,
} from './fakes.js'

const NOW = new Date('2026-12-16T08:00:00Z')

/** Each paragraph as Word numbers it: `label text`. */
function numbered(markdown: string): string[] {
  return readDocx(createDocx(markdown, NOW).docx).paragraphs.map((p) =>
    p.label ? `${p.label} ${p.text}` : p.text
  )
}

function part(docx: Uint8Array, name: string): string {
  return new TextDecoder().decode(readParts(docx).get(name)!)
}

const CONTRACT = `# Tenancy Agreement

This agreement is made on **10 April 2012**.

1. **Rent and term**
   1. The Landlord lets the Premises.
   2. The Tenant pays rent:
      1. monthly; and
      2. in advance,
         1. by Giro.

   The rent is due on the 1st.
2. **Deposit**
   - two months' rent; and
   - refundable.

A paragraph between.

3. Goes on at three.

Another paragraph.

1. Starts again at one.
2. And counts on.
`

describe('createDocx', () => {
  test('numbers lists the way contracts number clauses', () => {
    assert.deepEqual(numbered(CONTRACT), [
      'Tenancy Agreement',
      'This agreement is made on 10 April 2012.',
      '1. Rent and term',
      '1.1 The Landlord lets the Premises.',
      '1.2 The Tenant pays rent:',
      '(a) monthly; and',
      '(b) in advance,',
      '(i) by Giro.',
      'The rent is due on the 1st.',
      '2. Deposit',
      "– two months' rent; and",
      '– refundable.',
      'A paragraph between.',
      '3. Goes on at three.',
      'Another paragraph.',
      '1. Starts again at one.',
      '2. And counts on.',
    ])
  })

  test('gives each list a definition that starts where it starts', () => {
    const numbering = part(createDocx(CONTRACT, NOW).docx, 'word/numbering.xml')
    // Bullets, and three numbered lists starting at 1, 3 and 1: no
    // restart overrides, which some readers ignore.
    assert.equal(numbering.match(/<w:abstractNum /g)?.length, 4)
    assert.doesNotMatch(numbering, /startOverride/)
    assert.match(
      numbering,
      /<w:abstractNum w:abstractNumId="3">.*?<w:lvl w:ilvl="0"><w:start w:val="3"\/>/
    )
  })

  test('a further paragraph belongs to the item it is indented under', () => {
    const md =
      '1. One\n   1. One one\n\n   More of one.\n\n      More of one one.\n2. Two'
    const doc = createDocx(md, NOW).docx
    assert.deepEqual(numbered(md), [
      '1. One',
      '1.1 One one',
      'More of one.',
      'More of one one.',
      '2. Two',
    ])
    const xml = part(doc, 'word/document.xml')
    assert.match(xml, /<w:ind w:left="720"\/><\/w:pPr><w:r><w:t>More of one\./)
    assert.match(
      xml,
      /<w:ind w:left="1440"\/><\/w:pPr><w:r><w:t>More of one one/
    )
  })

  test('writes bold, italic, links, code and line breaks as Word runs', () => {
    const md =
      '**bold** *italic* _also_ ***both*** `code` [site](https://legalese.com) [other](ftp://x.example) a<br>b\nwith a break  \nhere'
    const doc = createDocx(md, NOW).docx
    const xml = part(doc, 'word/document.xml')
    assert.match(xml, /<w:rPr><w:b\/><w:bCs\/><\/w:rPr><w:t>bold<\/w:t>/)
    assert.match(xml, /<w:rPr><w:i\/><w:iCs\/><\/w:rPr><w:t>italic<\/w:t>/)
    assert.match(xml, /<w:rPr><w:i\/><w:iCs\/><\/w:rPr><w:t>also<\/w:t>/)
    assert.match(xml, /<w:b\/><w:bCs\/><w:i\/><w:iCs\/><\/w:rPr><w:t>both/)
    assert.match(xml, /w:ascii="Consolas"[^]*?<w:t>code<\/w:t>/)
    assert.match(
      xml,
      /<w:hyperlink r:id="rId100" w:history="1"><w:r><w:rPr><w:rStyle w:val="Hyperlink"\/><\/w:rPr><w:t>site<\/w:t>/
    )
    assert.match(
      part(doc, 'word/_rels/document.xml.rels'),
      /Id="rId100" Type="[^"]+\/hyperlink" Target="https:\/\/legalese\.com" TargetMode="External"/
    )
    // Only web and mail links become links.
    assert.doesNotMatch(xml, /ftp:\/\/x\.example"/)
    assert.deepEqual(numbered(md), [
      'bold italic also both code site other (ftp://x.example) a\nb with a break\nhere',
    ])
  })

  test('keeps escaped, unmatched and signature-line characters as text', () => {
    assert.deepEqual(
      numbered(
        '\\*not italic\\* 5 * 3 snake_case_name ________ \\# x < y & "z"\n\n#hashtag'
      ),
      ['*not italic* 5 * 3 snake_case_name ________ # x < y & "z"', '#hashtag']
    )
  })

  test('leaves out characters a Word file cannot hold', () => {
    const doc = createDocx('a\u0001b\u0000c \ud800 d', NOW).docx
    assert.deepEqual(
      readDocx(doc).paragraphs.map((p) => p.text),
      ['abc  d']
    )
  })

  test('writes tables, ruled when they have a header row', () => {
    const md = [
      '| Item | Amount |',
      '|:-----|-------:|',
      '| Rent | S$1,400 |',
      '| Deposit \\| escrow | S$2,800 |',
      '',
      '| Landlord | Tenant |',
      '| ________ | ______ |',
    ].join('\n')
    const made = createDocx(md, NOW)
    assert.equal(made.tables, 2)
    const xml = part(made.docx, 'word/document.xml')
    const [ruled, plain] = xml.split('</w:tbl>')
    assert.match(ruled!, /<w:tblBorders>/)
    assert.match(ruled!, /<w:tblHeader\/>/)
    assert.match(ruled!, /<w:jc w:val="right"\/><\/w:pPr><w:r><w:rPr><w:b\/>/)
    assert.doesNotMatch(plain!, /<w:tblBorders>|<w:tblHeader\/>/)
    assert.deepEqual(readDocx(made.docx).lines, [
      '| Item | Amount |',
      '| Rent | S$1,400 |',
      '| Deposit \\| escrow | S$2,800 |',
      '| Landlord | Tenant |',
      '| ________ | ______ |',
    ])
    // Two tables apart, and a paragraph after the last, as Word needs.
    assert.match(xml, /<\/w:tbl><w:p [^>]*\/?>(?:<\/w:p>)?<w:tbl>/)
    assert.match(xml, /<\/w:tbl><w:p [^>]*\/?>(?:<\/w:p>)?<w:sectPr>/)
  })

  test('starts a new page at ---, and titles the file from #', () => {
    const doc = createDocx(
      '# A <Title>\n\nText.\n\n---\n\n## Schedule',
      NOW
    ).docx
    assert.match(part(doc, 'word/document.xml'), /<w:br w:type="page"\/>/)
    const core = part(doc, 'docProps/core.xml')
    assert.match(core, /<dc:title>A &lt;Title&gt;<\/dc:title>/)
    assert.match(core, /<dc:creator>Legalese AI<\/dc:creator>/)
    assert.match(core, /2026-12-16T08:00:00Z/)
  })

  test('gives every paragraph an id, as Word does', async () => {
    const draft = await readDraft(createDocx(CONTRACT, NOW).docx)
    const ids = draft.blocks.map((b) => b.id)
    assert.equal(ids.length, 17)
    assert.equal(new Set(ids).size, ids.length)
    assert.equal(ids[0], '10000000')
  })
})

const ctx = { conversationId: 'conv', turnId: 'turn' }

function session(
  permissions: Parameters<typeof fixedPermissionPolicy>[0] = {}
) {
  const ws = new MemoryWorkspace({})
  const interaction = new RecordingInteraction()
  const d = new ToolDispatcher({
    logger: silentLogger,
    tools: new BuiltinTools(ws, new FakeL4Language(ws), {
      docx: inProcessDocxEngine,
    }),
    permissions: fixedPermissionPolicy(permissions),
    interaction,
  })
  let n = 0
  const run = (name: string, args: unknown, callId = `c${++n}`) =>
    d.run({ callId, name, argsJson: JSON.stringify(args) }, ctx)
  return { ws, interaction, d, run }
}

const output = (r: Awaited<ReturnType<ToolDispatcher['run']>>): string => {
  assert.ok(r.ok, r.ok ? '' : r.error)
  return r.output
}

describe('docx__create', () => {
  test('is a built-in tool that needs editing files', () => {
    assert.ok(BUILTIN_TOOLS.some((t) => t.function.name === 'docx__create'))
    const { d } = session()
    assert.equal(d.categoryFor('docx__create'), 'fs.edit')
    assert.deepEqual(categoriesForCall('docx__create', {}), ['fs.edit'])
  })

  test('writes a new file, and never over one', async () => {
    const { ws, d, run } = session()
    const args = { path: 'drafts/lease.docx', content: CONTRACT }
    assert.equal(
      output(await run('docx__create', args, 'k1')),
      'Wrote drafts/lease.docx: 17 paragraphs.'
    )
    const first = ws.getBytes('drafts/lease.docx')!
    assert.equal(readDocx(first).paragraphs[2]!.label, '1.')
    assert.equal(
      d.resolveFile({
        callId: 'k1',
        name: 'docx__create',
        argsJson: JSON.stringify(args),
      }),
      uriOf(`${ROOT}/drafts/lease.docx`)
    )

    assert.equal(
      output(
        await run('docx__create', { ...args, content: '| a |\n\nText.' }, 'k2')
      ),
      [
        'Wrote drafts/lease-1.docx: 2 paragraphs and 1 table.',
        'drafts/lease.docx already existed and was not changed, so the file went to drafts/lease-1.docx.',
      ].join('\n')
    )
    assert.equal(ws.getBytes('drafts/lease.docx'), first)
    assert.equal(
      d.resolveFile({
        callId: 'k2',
        name: 'docx__create',
        argsJson: JSON.stringify(args),
      }),
      uriOf(`${ROOT}/drafts/lease-1.docx`)
    )
  })

  test('writes a file the other Word tools read and review', async () => {
    const { ws, run } = session()
    output(await run('docx__create', { path: 'lease.docx', content: CONTRACT }))
    const read = output(await run('docx__read', { path: 'lease.docx' }))
    assert.match(read, /\[10000004\] 1\.2 The Tenant pays rent:/)
    const table = '| Item | Amount |\n|---|---|\n| Rent | S$1,400 |'
    output(await run('docx__create', { path: 'fees.docx', content: table }))

    for (const [file, findings] of [
      [
        'lease.docx',
        [
          {
            paragraph: '10000004',
            quote: 'pays rent',
            replace: 'pays rent monthly',
            comment: 'Say when.',
          },
          { paragraph: '10000005', insertAfter: 'quarterly; or' },
        ],
      ],
      [
        'fees.docx',
        [{ paragraph: '10000002', quote: 'Rent', comment: 'Which?' }],
      ],
    ] as const) {
      assert.match(
        output(await run('docx__review', { path: file, findings })),
        /^Wrote \S+-reviewed\.docx: /
      )
    }
    const reviewed = readDocx(ws.getBytes('lease-reviewed.docx')!)
    assert.ok(
      reviewed.lines.includes('(b) [+quarterly; or+]'),
      reviewed.lines.join('\n')
    )
  })

  test('needs no Word engine', async () => {
    const ws = new MemoryWorkspace({})
    const tools = new BuiltinTools(ws, new FakeL4Language(ws))
    const r = await tools.createDocx({ path: 'a.docx', content: '1. One' })
    assert.equal(r.output, 'Wrote a.docx: 1 paragraph.')
    assert.equal(readDocx(ws.getBytes('a.docx')!).lines[0], '1. One')
  })

  test('refuses what it cannot write', async () => {
    const { ws, run } = session()
    for (const [args, message] of [
      [{ path: 'a.txt', content: 'x' }, /path must name a \.docx file/],
      [{ path: 'a.docx', content: '  \n' }, /content is required/],
      [{ path: 'a.docx' }, /content is required/],
    ] as const) {
      const r = await run('docx__create', args)
      assert.equal(r.ok, false)
      assert.match((r as { error: string }).error, message)
    }
    assert.equal(ws.getBytes('a.docx'), undefined)
  })

  test('fs__create_file sends a Word file to docx__create', async () => {
    const { ws, run } = session()
    const r = await run('fs__create_file', {
      path: 'lease.docx',
      content: '# Lease',
    })
    assert.equal(r.ok, false)
    assert.match((r as { error: string }).error, /write it with docx__create/)
    assert.equal(ws.getBytes('lease.docx'), undefined)
  })

  test('asks before writing where the workspace says to', async () => {
    const { ws, interaction, run } = session()
    ws.requiresWriteApproval = (t: ResolvedPath) =>
      t.relative.startsWith('.vscode/')
    interaction.autoDecision = 'deny'
    const r = await run('docx__create', {
      path: '.vscode/x.docx',
      content: 'Text.',
    })
    assert.equal(r.ok, false)
    assert.equal(interaction.approvalRequests.length, 1)
    assert.equal(ws.getBytes('.vscode/x.docx'), undefined)
  })

  test('is refused when editing files is', async () => {
    const { run } = session({ 'fs.edit': 'never' })
    const r = await run('docx__create', { path: 'a.docx', content: 'Text.' })
    assert.equal(r.ok, false)
    assert.equal((r as { code?: string }).code, 'denied')
  })
})
