import { describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import {
  BUILTIN_TOOLS,
  BuiltinTools,
  ToolDispatcher,
  categoriesForCall,
  fixedPermissionPolicy,
  type ResolvedPath,
} from '../src/index.js'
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
import { P, fixtureDocx } from './review-fixture.js'

const ctx = { conversationId: 'conv', turnId: 'turn' }

function session(
  permissions: Parameters<typeof fixedPermissionPolicy>[0] = {}
): {
  ws: MemoryWorkspace
  interaction: RecordingInteraction
  d: ToolDispatcher
  run: (
    name: string,
    args: unknown,
    callId?: string
  ) => ReturnType<ToolDispatcher['run']>
} {
  const ws = new MemoryWorkspace({ 'notes.txt': 'hello' })
  ws.putBytes('drafts/contract.docx', fixtureDocx())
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

describe('docx tools', () => {
  test('are always on, as built-in tools with fs permissions', () => {
    const names = BUILTIN_TOOLS.map((t) => t.function.name)
    assert.ok(names.includes('docx__read'))
    assert.ok(names.includes('docx__review'))
    const { d } = session()
    assert.equal(d.categoryFor('docx__read'), 'fs.read')
    assert.equal(d.categoryFor('docx__review'), 'fs.edit')
    assert.deepEqual(categoriesForCall('docx__review', {}), ['fs.edit'])
  })

  test('docx__read shows numbered paragraphs, notes and comments', async () => {
    const { run } = session()
    const textOut = output(
      await run('docx__read', { path: 'drafts/contract.docx' })
    )
    const lines = textOut.split('\n')
    assert.equal(
      lines[0],
      'drafts/contract.docx: 11 paragraphs, 1 note, 1 comment, 2 tracked changes.'
    )
    assert.ok(lines.includes(`[${P.definitions}] 1. Definitions`), textOut)
    assert.ok(lines.includes(`[${P.onTime}] (a) on time; and`), textOut)
    assert.ok(
      lines.includes(
        `[${P.pay}] 2.1 The Customer shall pay each invoice within 45 days.`
      ),
      textOut
    )

    const found = output(
      await run('docx__read', {
        path: 'drafts/contract.docx',
        search: 'INVOICE',
      })
    )
    assert.match(found, /1 paragraph contains “INVOICE”:\n\[10000008\] 2\.1 /)

    assert.equal(
      output(
        await run('docx__read', {
          path: 'drafts/contract.docx',
          show: 'footnotes',
        })
      ),
      'drafts/contract.docx: notes, read only (the mark shows where the text refers to each):\n[^1] Business days are meant.'
    )
    assert.equal(
      output(
        await run('docx__read', {
          path: 'drafts/contract.docx',
          show: 'comments',
        })
      ),
      `Comments in drafts/contract.docx, as [id]:\n[0] Jane Reviewer on paragraph ${P.dueCare} (1.2(b)), on “due care”: Is this standard defined?`
    )
  })

  test('say so when the host gives them no Word engine', async () => {
    const ws = new MemoryWorkspace({})
    ws.putBytes('a.docx', fixtureDocx())
    const d = new ToolDispatcher({
      logger: silentLogger,
      tools: new BuiltinTools(ws, new FakeL4Language(ws)),
      permissions: fixedPermissionPolicy({}),
      interaction: new RecordingInteraction(),
    })
    const r = await d.run(
      { callId: 'c', name: 'docx__read', argsJson: '{"path":"a.docx"}' },
      ctx
    )
    assert.equal(r.ok, false)
    assert.match((r as { error: string }).error, /no Word tools/)
  })

  test('docx__read refuses what is not a Word file', async () => {
    const { ws, run } = session()
    ws.putBytes('broken.docx', new Uint8Array([1, 2, 3]))
    const notDocx = await run('docx__read', { path: 'notes.txt' })
    assert.equal(notDocx.ok, false)
    assert.match(
      (notDocx as { error: string }).error,
      /notes\.txt is not a Word \(\.docx\) file/
    )
    const broken = await run('docx__read', { path: 'broken.docx' })
    assert.equal(
      (broken as { error: string }).error,
      'broken.docx could not be read: it is not a Word file.'
    )
    const missing = await run('docx__read', { path: 'gone.docx' })
    assert.equal(
      (missing as { error: string }).error,
      'No such file: gone.docx'
    )
  })

  test('fs__read_file sends a Word file to docx__read', async () => {
    const { run } = session()
    const r = await run('fs__read_file', { path: 'drafts/contract.docx' })
    assert.equal(r.ok, false)
    assert.match((r as { error: string }).error, /read it with docx__read/)
  })

  test('docx__review writes a reviewed copy beside the file, never over one', async () => {
    const { ws, d, run } = session()
    const original = ws.getBytes('drafts/contract.docx')
    const args = {
      path: 'drafts/contract.docx',
      findings: [
        {
          paragraph: P.deliver,
          quote: '30 days',
          replace: '20 business days',
          comment: 'Too long.',
        },
        { paragraph: P.services, quote: 'the Schedule', comment: 'Which one?' },
        { paragraph: P.pay, quote: 'not in it', comment: 'Lost.' },
      ],
      comments: [{ id: '0', reply: 'Yes, see 1.1.' }],
    }
    const first = output(await run('docx__review', args, 'r1'))
    assert.equal(
      first,
      [
        'Wrote drafts/contract-reviewed.docx: 1 tracked change and 2 comments by Legalese AI, and 1 reply to comments in the file. drafts/contract.docx is unchanged.',
        'Not placed (to include them, fix them and send every finding again):',
        `- finding 3: the quoted words are not in paragraph ${P.pay}`,
      ].join('\n')
    )
    assert.equal(ws.getBytes('drafts/contract.docx'), original)
    const copy = ws.getBytes('drafts/contract-reviewed.docx')!
    const reread = await readDraft(copy)
    // Old Editor's two, and the replacement's deletion and insertion.
    assert.equal(reread.changes, 4)
    assert.equal(reread.comments.length, 3)
    assert.equal(
      d.resolveFile({
        callId: 'r1',
        name: 'docx__review',
        argsJson: JSON.stringify(args),
      }),
      uriOf(`${ROOT}/drafts/contract-reviewed.docx`)
    )

    // Again: the name is taken, so the copy goes to the next one.
    const second = output(await run('docx__review', args, 'r2'))
    assert.match(
      second,
      /^Wrote drafts\/contract-reviewed-1\.docx: .*\ndrafts\/contract-reviewed\.docx already existed and was not changed, so the copy went to drafts\/contract-reviewed-1\.docx\./
    )
    assert.deepEqual(ws.getBytes('drafts/contract-reviewed.docx'), copy)
    assert.ok(ws.getBytes('drafts/contract-reviewed-1.docx'))

    // An output of its own.
    output(
      await run('docx__review', {
        ...args,
        output: 'out/marked up.docx',
      })
    )
    const parts = readParts(ws.getBytes('out/marked up.docx')!)
    assert.match(
      new TextDecoder().decode(parts.get('word/comments.xml')!),
      /Too long\./
    )
  })

  test('docx__review leaves out numbers typed on inserted paragraphs', async () => {
    const { ws, run } = session()
    const out = output(
      await run('docx__review', {
        path: 'drafts/contract.docx',
        findings: [
          {
            paragraph: P.dueCare,
            insertAfter: '(c) in accordance with applicable law.',
          },
        ],
      })
    )
    assert.match(
      out,
      /the numbers typed at their start were left out: finding 1 \(“\(c\)”\)\./
    )
    ws.putBytes(
      'drafts/check.docx',
      ws.getBytes('drafts/contract-reviewed.docx')!
    )
    const text = output(await run('docx__read', { path: 'drafts/check.docx' }))
    assert.match(text, /\(c\) in accordance with applicable law\./)
    assert.doesNotMatch(text, /\(c\) \(c\)/)
  })

  test('docx__review writes nothing when no finding can be placed', async () => {
    const { ws, run } = session()
    const r = await run('docx__review', {
      path: 'drafts/contract.docx',
      findings: [{ paragraph: 'FFFFFFFF', quote: 'x', comment: 'Nowhere.' }],
    })
    assert.equal(r.ok, false)
    assert.equal(
      (r as { error: string }).error,
      'Nothing written: none of the findings could be placed.\n- finding 1: there is no paragraph FFFFFFFF in the draft'
    )
    assert.equal(ws.getBytes('drafts/contract-reviewed.docx'), undefined)
  })

  test('docx__review checks its findings before reading the file', async () => {
    const { run } = session()
    const error = async (args: unknown) => {
      const r = await run('docx__review', args)
      assert.equal(r.ok, false)
      return (r as { error: string }).error
    }
    assert.equal(
      await error({ path: 'drafts/contract.docx' }),
      'Give findings, or comments to reply to. Nothing written.'
    )
    assert.equal(
      await error({
        path: 'drafts/contract.docx',
        findings: [{ paragraph: P.pay, quote: 'pay' }],
      }),
      'finding 1: give a comment, a replace or an insertAfter. Nothing written.'
    )
    assert.equal(
      await error({
        path: 'drafts/contract.docx',
        findings: [
          { paragraph: P.pay, quote: 'pay', replace: 'x', insertAfter: 'y' },
        ],
      }),
      'finding 1: use replace or insertAfter, not both. Nothing written.'
    )
    assert.equal(
      await error({
        path: 'drafts/contract.docx',
        comments: [{ id: '0' }],
      }),
      'comment 0: give a reply, resolved true, or both. Nothing written.'
    )
    assert.equal(
      await error({
        path: 'drafts/contract.docx',
        output: 'review.txt',
        findings: [{ paragraph: P.pay, comment: 'Hm.' }],
      }),
      'output must name a .docx file. Nothing written.'
    )
  })

  test('docx__review asks before writing where the workspace says to', async () => {
    const { ws, interaction, run } = session()
    ws.requiresWriteApproval = (t: ResolvedPath) =>
      t.relative.startsWith('.vscode/')
    interaction.autoDecision = 'deny'
    const r = await run('docx__review', {
      path: 'drafts/contract.docx',
      output: '.vscode/x.docx',
      findings: [{ paragraph: P.pay, comment: 'Hm.' }],
    })
    assert.equal(r.ok, false)
    assert.equal(interaction.approvalRequests.length, 1)
    assert.equal(ws.getBytes('.vscode/x.docx'), undefined)
  })

  test('docx__review is refused when editing files is', async () => {
    const { run } = session({ 'fs.edit': 'never' })
    const r = await run('docx__review', {
      path: 'drafts/contract.docx',
      findings: [{ paragraph: P.pay, comment: 'Hm.' }],
    })
    assert.equal(r.ok, false)
    assert.equal((r as { code?: string }).code, 'denied')
  })
})
