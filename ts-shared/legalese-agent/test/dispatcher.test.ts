import { describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import {
  BUILTIN_TOOLS,
  BuiltinTools,
  PendingInteractions,
  ToolDispatcher,
  fixedPermissionPolicy,
  savedToolCalls,
  type ToolProvider,
} from '../src/index.js'
import {
  FakeL4Language,
  MemoryWorkspace,
  RecordingInteraction,
  silentLogger,
} from './fakes.js'

const ctxA = { conversationId: 'conv-a', turnId: 'turn-a' }
const ctxB = { conversationId: 'conv-b', turnId: 'turn-b' }

function dispatcher(
  opts: {
    files?: Record<string, string>
    permissions?: Parameters<typeof fixedPermissionPolicy>[0]
    providers?: ToolProvider[]
  } = {}
): {
  ws: MemoryWorkspace
  interaction: RecordingInteraction
  dispatcher: ToolDispatcher
} {
  const ws = new MemoryWorkspace(opts.files ?? {})
  const interaction = new RecordingInteraction()
  return {
    ws,
    interaction,
    dispatcher: new ToolDispatcher({
      logger: silentLogger,
      tools: new BuiltinTools(ws, new FakeL4Language(ws)),
      permissions: fixedPermissionPolicy(opts.permissions),
      interaction,
      providers: opts.providers,
    }),
  }
}

describe('ToolDispatcher', () => {
  test('runs an allowed tool and reports status with its context', async () => {
    const { dispatcher: d, interaction } = dispatcher({
      files: { 'a.txt': 'hello' },
    })
    const result = await d.run(
      { callId: 'c1', name: 'fs__read_file', argsJson: '{"path":"a.txt"}' },
      ctxA
    )
    assert.deepEqual(result, { ok: true, output: '[a.txt 1-1/1]\nhello' })
    assert.deepEqual(
      interaction.statuses.map((s) => [s.status, s.ctx.conversationId]),
      [
        ['running', 'conv-a'],
        ['done', 'conv-a'],
      ]
    )
  })

  test('refuses a category set to never', async () => {
    const { dispatcher: d } = dispatcher({
      permissions: { 'fs.read': 'never' },
    })
    const result = await d.run(
      { callId: 'c1', name: 'fs__read_file', argsJson: '{"path":"a"}' },
      ctxA
    )
    assert.equal(result.ok, false)
    assert.equal((result as { code?: string }).code, 'denied')
  })

  test('runs a move, snapshots and opens its target', async () => {
    const { ws, dispatcher: d } = dispatcher({
      files: { 'tmp/a.txt': 'new', 'a.txt': 'old' },
      // Moves: allowed here, asked by default.
      permissions: { 'fs.move': 'always' },
    })
    assert.equal(d.categoryFor('fs__copy_file'), 'fs.edit')
    const call = {
      callId: 'c1',
      name: 'fs__copy_file',
      argsJson:
        '{"from":"tmp/a.txt","to":"a.txt","overwrite":true,"deleteSource":true}',
    }
    const result = await d.run(call, ctxA)
    assert.equal(result.ok, true)
    assert.equal(ws.get('a.txt'), 'new')
    // The applied-diff view's "before" side is the replaced target.
    assert.equal(d.snapshotFor('c1')?.before, 'old')
    assert.equal(d.resolveFile(call), 'file:///ws/a.txt')
  })

  // A copy creates (and with overwrite replaces), a move also removes
  // its source: each needs what it does.
  test('a copy or move needs the permissions of what it does', async () => {
    const move = {
      callId: 'c1',
      name: 'fs__copy_file',
      argsJson: '{"from":"a.txt","to":"b.txt","deleteSource":true}',
    }
    // Moves ask by default.
    const asked = dispatcher({ files: { 'a.txt': 'x' } })
    asked.interaction.autoDecision = 'deny'
    assert.equal(
      asked.dispatcher.permissionFor(move.name, move.argsJson),
      'ask'
    )
    assert.equal((await asked.dispatcher.run(move, ctxA)).ok, false)
    assert.deepEqual(asked.interaction.approvalRequests, [
      { callId: 'c1', ctx: ctxA },
    ])
    assert.equal(asked.ws.get('a.txt'), 'x')

    // Allowing moves doesn't allow deletes, and deletes that ask don't
    // make a move ask.
    const moves = dispatcher({
      files: { 'a.txt': 'x' },
      permissions: { 'fs.move': 'always' },
    })
    assert.equal(moves.dispatcher.permissionFor('fs__delete_file'), 'ask')
    assert.equal((await moves.dispatcher.run(move, ctxA)).ok, true)
    assert.deepEqual(moves.interaction.approvalRequests, [])
    assert.equal(moves.ws.get('b.txt'), 'x')
    assert.equal(moves.ws.get('a.txt'), undefined)

    // Allowing deletes doesn't allow moves.
    const deletes = dispatcher({
      files: { 'a.txt': 'x' },
      permissions: { 'fs.delete': 'always' },
    })
    assert.equal(
      deletes.dispatcher.permissionFor(move.name, move.argsJson),
      'ask'
    )

    const noMoves = dispatcher({
      files: { 'a.txt': 'x' },
      permissions: { 'fs.move': 'never' },
    })
    const refused = await noMoves.dispatcher.run(move, ctxA)
    assert.equal((refused as { code?: string }).code, 'denied')
    assert.match((refused as { error: string }).error, /"fs\.move"/)

    // A move removes a file: with deletes off it doesn't run, even
    // when moves are allowed.
    const noDeletes = dispatcher({
      files: { 'a.txt': 'x' },
      permissions: { 'fs.delete': 'never', 'fs.move': 'always' },
    })
    const denied = await noDeletes.dispatcher.run(move, ctxA)
    assert.equal((denied as { code?: string }).code, 'denied')
    assert.match((denied as { error: string }).error, /"fs\.delete"/)
    assert.equal(noDeletes.ws.get('a.txt'), 'x')

    // A copy writes a file: with edits off it doesn't run.
    const noEdits = dispatcher({
      files: { 'a.txt': 'x' },
      permissions: { 'fs.edit': 'never' },
    })
    const copy = { ...move, argsJson: '{"from":"a.txt","to":"b.txt"}' }
    assert.equal(
      ((await noEdits.dispatcher.run(copy, ctxA)) as { code?: string }).code,
      'denied'
    )
    assert.equal(noEdits.ws.get('b.txt'), undefined)
  })

  test('asks before deleting (the default) and honours a deny', async () => {
    const {
      ws,
      dispatcher: d,
      interaction,
    } = dispatcher({
      files: { 'a.txt': 'x' },
    })
    interaction.autoDecision = 'deny'
    const result = await d.run(
      { callId: 'c1', name: 'fs__delete_file', argsJson: '{"path":"a.txt"}' },
      ctxB
    )
    assert.equal(result.ok, false)
    assert.deepEqual(interaction.approvalRequests, [
      { callId: 'c1', ctx: ctxB },
    ])
    assert.equal(ws.get('a.txt'), 'x')
  })

  test('snapshots files before a mutating tool runs', async () => {
    const { dispatcher: d } = dispatcher({ files: { 'a.txt': 'before' } })
    await d.run(
      {
        callId: 'c1',
        name: 'fs__edit_file',
        argsJson: '{"path":"a.txt","old":"before","new":"after"}',
      },
      ctxA
    )
    assert.equal(d.snapshotFor('c1')?.before, 'before')
    assert.equal(d.snapshotFor('c1')?.relativePath, 'a.txt')
  })

  // After a reload the dispatcher has only what the conversation saved.
  test("a saved call's file still resolves", () => {
    const { dispatcher: d } = dispatcher()
    const file = (name: string, args: object, result?: string) =>
      d.resolveFile({
        callId: 'old',
        name,
        argsJson: JSON.stringify(args),
        result,
      })
    const path = 'rules/tax.l4'
    assert.equal(file('fs__read_file', { path }), 'file:///ws/rules/tax.l4')
    assert.equal(file('fs__edit_file', { path }), 'file:///ws/rules/tax.l4')
    assert.equal(
      file('fs__create_file', { path }, 'Created rules/tax.l4 (3 lines)'),
      'file:///ws/rules/tax.l4'
    )
    // The name it asked for was taken.
    assert.equal(
      file(
        'fs__create_file',
        { path },
        'Created rules/tax-1.l4 (3 lines). rules/tax.l4 already existed and was not changed.'
      ),
      'file:///ws/rules/tax-1.l4'
    )
    assert.equal(
      file(
        'docx__review',
        { path: 'lease.docx' },
        'Wrote lease-reviewed.docx: 2 tracked changes. lease.docx is unchanged.'
      ),
      'file:///ws/lease-reviewed.docx'
    )
    // The source isn't the file a failed review wrote.
    assert.equal(file('docx__review', { path: 'lease.docx' }), null)
  })

  test('a create names the file its own result says it wrote', async () => {
    const { dispatcher: d } = dispatcher({ files: { 'a.txt': 'taken' } })
    const call = {
      callId: 'c1',
      name: 'fs__create_file',
      argsJson: '{"path":"a.txt","content":"new"}',
    }
    const run = await d.run(call, ctxA)
    const result = run.ok ? run.output : ''
    const live = d.resolveFile(call)
    assert.notEqual(live, 'file:///ws/a.txt')
    assert.equal(dispatcher().dispatcher.resolveFile({ ...call, result }), live)
  })

  test('the tool calls saved with a conversation', () => {
    const call = {
      kind: 'tool-call',
      callId: 'c1',
      name: 'fs__read_file',
      argsJson: '{"path":"a.txt"}',
      status: 'done',
    }
    const conversation = {
      messages: [
        { role: 'user', content: 'Read a.txt' },
        {
          role: 'assistant',
          content: 'Done.',
          _meta: { blocks: [call, { kind: 'text', text: 'Done.' }] },
        },
      ],
    } as unknown as Parameters<typeof savedToolCalls>[0]
    assert.deepEqual(savedToolCalls(conversation), [call])
  })

  test('advertises provider tools after the built-ins and routes by prefix', async () => {
    const calls: string[] = []
    const provider: ToolProvider = {
      prefix: 'l4-rules__',
      listTools: async () => [
        {
          type: 'function',
          function: { name: 'l4-rules__tax', parameters: { type: 'object' } },
        },
      ],
      callTool: async (name, args) => {
        calls.push(`${name} ${args}`)
        return 'rule result'
      },
      getToolTarget: () => ({ deployId: 'dep', fnName: 'tax' }),
    }
    const broken: ToolProvider = {
      prefix: 'vsmcp__',
      listTools: () => {
        throw new Error('down')
      },
      callTool: async () => '',
    }
    const { dispatcher: d } = dispatcher({ providers: [provider, broken] })
    const tools = await d.listTools()
    assert.equal(tools.length, BUILTIN_TOOLS.length + 1)
    assert.equal(tools.at(-1)?.function.name, 'l4-rules__tax')
    assert.deepEqual(d.getToolTarget('l4-rules__tax'), {
      deployId: 'dep',
      fnName: 'tax',
    })
    const result = await d.run(
      { callId: 'c1', name: 'l4-rules__tax', argsJson: '{"x":1}' },
      ctxA
    )
    assert.deepEqual(result, { ok: true, output: 'rule result' })
    assert.deepEqual(calls, ['l4-rules__tax {"x":1}'])
  })

  test('web fetch runs by default and obeys its own permission', async () => {
    const fetched: string[] = []
    const web: ToolProvider = {
      prefix: 'web__',
      listTools: () => [],
      callTool: async (_name, args) => {
        fetched.push(args)
        return 'page'
      },
    }
    const call = {
      callId: 'c1',
      name: 'web__fetch',
      argsJson: '{"url":"https://example.com"}',
    }
    const allowed = dispatcher({ providers: [web] })
    assert.equal(allowed.dispatcher.categoryFor(call.name), 'web.fetch')
    assert.deepEqual(await allowed.dispatcher.run(call, ctxA), {
      ok: true,
      output: 'page',
    })

    const refused = dispatcher({
      providers: [web],
      permissions: { 'web.fetch': 'never' },
    })
    const result = await refused.dispatcher.run(call, ctxA)
    assert.equal((result as { code?: string }).code, 'denied')
    assert.equal(fetched.length, 1)
  })

  test('unknown tools are refused', async () => {
    const { dispatcher: d } = dispatcher()
    const result = await d.run(
      { callId: 'c1', name: 'nope__x', argsJson: '{}' },
      ctxA
    )
    assert.equal((result as { code?: string }).code, 'unknown_tool')
  })
})

describe('PendingInteractions', () => {
  test('a new message in one conversation leaves the other conversation waiting', async () => {
    const p = new PendingInteractions()
    const a = p.requestApproval('call-a', ctxA)
    const b = p.requestApproval('call-b', ctxB)
    const q = p.askUser('q-a', ctxA)

    assert.equal(p.cancelConversation('conv-a'), 2)
    assert.equal(await a, 'deny')
    assert.equal(await q, '')
    assert.equal(p.pendingApprovalCount(), 1)

    assert.equal(p.decide('call-b', 'allow'), true)
    assert.equal(await b, 'allow')
  })

  test('stopping a turn only cancels that turn', async () => {
    const p = new PendingInteractions()
    const a = p.requestApproval('call-a', ctxA)
    p.requestApproval('call-b', ctxB)
    assert.equal(p.cancelTurn('turn-a'), 1)
    assert.equal(await a, 'deny')
    assert.equal(p.contextFor('call-b')?.turnId, 'turn-b')
  })

  test('early decisions are consumed by the later request', async () => {
    const p = new PendingInteractions()
    assert.equal(p.decide('call-a', 'allow', 'conv-a'), false)
    assert.equal(await p.requestApproval('call-a', ctxA), 'allow')
  })

  test('early decisions of a cancelled conversation are dropped', async () => {
    const p = new PendingInteractions()
    p.decide('call-a', 'allow', 'conv-a')
    p.decide('call-b', 'allow', 'conv-b')
    p.cancelConversation('conv-a')
    assert.equal(await p.requestApproval('call-b', ctxB), 'allow')
    const a = p.requestApproval('call-a', ctxA)
    assert.equal(p.pendingApprovalCount(), 1)
    p.decide('call-a', 'deny')
    assert.equal(await a, 'deny')
  })
})
