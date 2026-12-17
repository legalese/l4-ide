import { afterEach, beforeEach, describe, test } from 'node:test'
import { execFileSync } from 'node:child_process'
import * as assert from 'node:assert/strict'
import { mkdir, readFile, symlink, writeFile } from 'node:fs/promises'
import * as path from 'node:path'
import {
  TURN_STATUS_HEADING,
  turnStatusLines,
  type AuthProvider,
  type ChatServiceEvent,
} from '@repo/legalese-agent'
import type { CloudEvent } from '@repo/legalese-agent/protocol'
import { claimDevRun, initSessionFolder, sendCommand } from '../src/dev.js'
import { Fence } from '../src/lease.js'
import { NodeWorkspace } from '../src/node-workspace.js'
import { GitSync } from '../src/git-sync.js'
import { McpServers } from '../src/mcp-servers.js'
import {
  encodeSealed,
  mcpCredentialsContext,
  seal,
} from '@repo/legalese-agent/protocol'
import {
  ReplyCollector,
  Runner,
  type ChainControl,
  type ExitReason,
  type RunnerPlugin,
} from '../src/runner.js'
import {
  FakeAiServer,
  HOST_PATH,
  MemoryLogger,
  SID,
  StubL4,
  chunk,
  metadata,
  readEvents,
  tempDir,
  toolCall,
  waitUntil,
} from './helpers.js'

const auth: AuthProvider = {
  getAiAuthHeaders: async () => ({
    Authorization: 'Bearer sk_test_key_123',
    'X-Legalese-Session': SID,
  }),
  getEffectiveServiceUrl: () => undefined,
}

class FakeChain implements ChainControl {
  started = 0
  ended = 0
  ok = true
  async start(): Promise<boolean> {
    this.started++
    return this.ok
  }
  async end(): Promise<void> {
    this.ended++
  }
  stopTimer(): void {}
}

describe('Runner', () => {
  let root: string
  let sessionDir: string
  let stateDir: string
  let cleanup: () => Promise<void>
  let aiServer: FakeAiServer
  let aiServerUrl: string
  let logger: MemoryLogger
  let chain: FakeChain
  let l4: StubL4
  let run: number

  beforeEach(async () => {
    ;({ dir: root, cleanup } = await tempDir())
    sessionDir = await initSessionFolder(root, SID, 1_000)
    stateDir = path.join(sessionDir, 'state')
    // Run 1, as the Sessions API's start leaves it.
    run = await claimDevRun(root, SID)
    aiServer = new FakeAiServer()
    aiServerUrl = await aiServer.start()
    logger = new MemoryLogger()
    chain = new FakeChain()
    l4 = new StubL4()
  })

  afterEach(async () => {
    await aiServer.stop()
    await cleanup()
  })

  function build(
    opts: {
      idleExitMs?: number
      plugins?: RunnerPlugin[]
      run?: number
      leaseRenewMs?: number
      fence?: Fence
    } = {}
  ): Runner {
    return new Runner({
      sessionId: SID,
      run: opts.run ?? run,
      sessionDir,
      taskId: 'task-1',
      logger,
      auth,
      chain,
      workspace: new NodeWorkspace(path.join(sessionDir, 'repo')),
      l4,
      aiEndpoint: { url: aiServerUrl, local: false },
      plugins: opts.plugins,
      extensionVersion: 'test',
      idleExitMs: opts.idleExitMs ?? 60_000,
      pollMs: 20,
      ...(opts.leaseRenewMs ? { leaseRenewMs: opts.leaseRenewMs } : {}),
      ...(opts.fence ? { fence: opts.fence } : {}),
    })
  }

  const session = async (): Promise<Record<string, unknown>> =>
    JSON.parse(await readFile(path.join(sessionDir, 'session.json'), 'utf8'))
  const lease = async (n = run): Promise<Record<string, unknown>> =>
    JSON.parse(
      await readFile(path.join(stateDir, 'runs', `${n}.lease.json`), 'utf8')
    )
  const types = (events: CloudEvent[]): string[] =>
    events.map((e) =>
      e.type === 'session-state'
        ? `state:${(e as { state: string }).state}`
        : e.type
    )

  test('runs a turn with a tool call, then sleeps when idle', async () => {
    aiServer.scripts.push(
      [
        metadata('conv1'),
        toolCall('call1', 'fs__create_file', { path: 'data/notes/a.l4' }),
        chunk({}, 'tool_calls'),
      ],
      [chunk({ content: 'Done.' }), chunk({}, 'stop')]
    )
    const afterTurns: string[] = []
    const exits: ExitReason[] = []
    const runner = build({
      idleExitMs: 400,
      plugins: [
        {
          name: 'probe',
          afterTurn: async (t) => {
            afterTurns.push(`${t.turnId}:${t.conversationId}:${t.prompt}`)
          },
          beforeExit: async (r) => {
            exits.push(r)
          },
        },
      ],
    })
    const done = runner.run()
    await sendCommand(root, SID, {
      type: 'message',
      turnId: 'turn1',
      text: 'Write a rule',
    })
    const reason = await done
    assert.equal(reason, 'idle')

    // The file landed in the repo (fs__create_file writes a stub).
    assert.ok(
      (
        await readFile(
          path.join(sessionDir, 'repo', 'data', 'notes', 'a.l4'),
          'utf8'
        )
      ).length > 0
    )
    // The AI service saw the session header and the agent key.
    const chats = aiServer.chatRequests()
    assert.equal(chats.length, 2)
    assert.equal(chats[0]!.headers['x-legalese-session'], SID)
    assert.equal(chats[0]!.headers.authorization, 'Bearer sk_test_key_123')
    assert.equal(chats[1]!.body.conversationId, 'conv1')

    const events = await readEvents(stateDir)
    assert.deepEqual(
      events.map((e) => e.seq),
      events.map((_, i) => i + 1)
    )
    assert.deepEqual(types(events), [
      'state:running',
      'user-message',
      'state:busy',
      'started',
      'tool-call',
      'tool-call',
      'tool-call',
      'text-delta',
      'done',
      'state:running',
      'state:sleeping',
    ])
    const toolRows = events.filter((e) => e.type === 'tool-call') as Array<
      CloudEvent & { status: string; name: string }
    >
    assert.deepEqual(
      toolRows.map((e) => [e.name, e.status]),
      [
        ['fs__create_file', 'running'],
        ['fs__create_file', 'running'],
        ['fs__create_file', 'done'],
      ]
    )
    assert.deepEqual(afterTurns, ['turn1:conv1:Write a rule'])
    assert.deepEqual(exits, ['idle'])

    const s = await session()
    assert.equal(s.status, 'sleeping')
    assert.equal(s.conversationId, 'conv1')
    assert.equal(s.title, 'A title')
    assert.ok(((await lease()).expiresAt as number) <= Date.now())
    assert.equal(
      await readFile(path.join(stateDir, 'commands.done'), 'utf8'),
      '1\n'
    )
    assert.equal(chain.started, 1)
    assert.equal(chain.ended, 1)
    assert.equal(l4.disposed, true)
  })

  test('asks the user through events and continues on an answer command', async () => {
    aiServer.scripts.push(
      [
        metadata('conv2'),
        toolCall('ask1', 'meta__ask_user', {
          question: 'Which year?',
          choices: ['2025', '2026'],
        }),
        chunk({}, 'tool_calls'),
      ],
      [chunk({ content: 'Using 2026.' }), chunk({}, 'stop')]
    )
    const runner = build()
    const done = runner.run()
    try {
      await sendCommand(root, SID, {
        type: 'message',
        turnId: 't1',
        text: 'Draft it',
      })
      await waitUntil(
        async () =>
          (await readEvents(stateDir)).some((e) => e.type === 'ask-user'),
        5_000,
        'ask-user'
      )
      // The event and the lease are separate files, each written through its
      // own queue (temp file, fsync, rename) the moment the question is
      // asked, with no order between them: the event can be published while
      // the lease still says `busy`. Wait for the lease, bounded.
      await waitUntil(
        async () => (await lease()).state === 'waiting',
        5_000,
        "the lease to say 'waiting' after the ask-user event"
      )
      const ask = (await readEvents(stateDir)).find(
        (e) => e.type === 'ask-user'
      ) as CloudEvent & {
        callId: string
        turnId: string
        conversationId: string
      }
      assert.deepEqual(
        [ask.callId, ask.turnId, ask.conversationId],
        ['ask1', 't1', 'conv2']
      )
      await sendCommand(root, SID, {
        type: 'answer',
        callId: 'ask1',
        answer: '2026',
      })
      await waitUntil(
        async () => (await readEvents(stateDir)).some((e) => e.type === 'done'),
        5_000,
        'done'
      )
      const toolResult = aiServer.chatRequests()[1]!.body.messages as Array<{
        role: string
        content: string
      }>
      assert.match(toolResult[0]!.content, /2026/)
      await sendCommand(root, SID, { type: 'stop' })
      assert.equal(await done, 'stop')
      const t = types(await readEvents(stateDir))
      assert.ok(t.includes('state:waiting'))
      assert.equal(t.at(-1), 'state:sleeping')
    } finally {
      // Whatever failed above, end the runner before afterEach removes its
      // folder: left running it keeps writing there (ENOENT, reported
      // against a later test or the whole file).
      await runner.shutdown('stop')
      await done.catch(() => undefined)
    }
  })

  test('parks when the key chain ends, keeping queued commands for later', async () => {
    let release!: () => void
    aiServer.hold = new Promise((r) => (release = r))
    aiServer.scripts.push([
      metadata('conv3'),
      chunk({ content: 'hi' }),
      chunk({}, 'stop'),
    ])
    const runner = build()
    const done = runner.run()
    await sendCommand(root, SID, { type: 'message', turnId: 't1', text: 'one' })
    await sendCommand(root, SID, { type: 'message', turnId: 't2', text: 'two' })
    await waitUntil(() => aiServer.requests.length > 0, 5_000, 'first request')
    runner.onChainEnded('chain_forked')
    release()
    assert.equal(await done, 'parked')
    const s = await session()
    assert.equal(s.status, 'parked')
    assert.equal(s.parkedReason, 'chain_forked')
    const events = await readEvents(stateDir)
    assert.ok(
      events.some(
        (e) =>
          e.type === 'auth-required' &&
          (e as { reason: string }).reason === 'chain_forked'
      )
    )
    assert.equal(types(events).at(-1), 'state:parked')
    // t1 started (handled); t2 never did and is redelivered next start.
    assert.equal(
      await readFile(path.join(stateDir, 'commands.done'), 'utf8'),
      '1\n'
    )
    assert.equal(chain.ended, 0)
  })

  test('parks when the key chain ends while idle', async () => {
    const runner = build()
    const done = runner.run()
    await waitUntil(async () => (await readEvents(stateDir)).length > 0)
    runner.onChainEnded('chain_expired')
    assert.equal(await done, 'parked')
    const s = await session()
    assert.equal(s.status, 'parked')
    assert.equal(s.parkedReason, 'chain_expired')
    assert.equal(chain.ended, 0)
  })

  test('SIGTERM aborts the running turn and exits', async () => {
    aiServer.hold = new Promise(() => undefined) // never answers
    const runner = build()
    const done = runner.run()
    await sendCommand(root, SID, {
      type: 'message',
      turnId: 't1',
      text: 'long',
    })
    await waitUntil(() => aiServer.requests.length > 0, 5_000, 'request')
    runner.terminate()
    assert.equal(await done, 'sigterm')
    const events = await readEvents(stateDir)
    const doneEvent = events.find((e) => e.type === 'done') as
      | { finishReason?: string }
      | undefined
    assert.equal(doneEvent?.finishReason, 'aborted')
    assert.equal((await session()).status, 'sleeping')
  })

  test('an older run exits at boot without writing when a newer one exists', async () => {
    const newer = await claimDevRun(root, SID)
    assert.equal(newer, run + 1)
    const before = await lease(run)
    const old = build({ run })
    assert.equal(await old.run(), null)
    assert.deepEqual(await lease(run), before)
    assert.equal(chain.started, 0)
    assert.deepEqual(await readEvents(stateDir), [])
    assert.equal((await session()).status, 'new')
    assert.ok(logger.has('warn', /superseded: run 2 exists/))
    // The newer run starts.
    const current = build({ run: newer })
    const done = current.run()
    await waitUntil(async () => (await lease(newer)).taskId === 'task-1')
    await sendCommand(root, SID, { type: 'stop' })
    assert.equal(await done, 'stop')
  })

  test('superseded mid-turn: stops at once and writes nothing more', async () => {
    let release!: () => void
    aiServer.hold = new Promise((r) => (release = r))
    aiServer.scripts.push([metadata('conv6'), chunk({ content: 'hi' })])
    const runner = build({ leaseRenewMs: 30 })
    const done = runner.run()
    await sendCommand(root, SID, { type: 'message', turnId: 't1', text: 'go' })
    await waitUntil(() => aiServer.requests.length > 0)
    await waitUntil(async () => (await lease()).state === 'busy')
    // A newer run is started (the API passed this one over).
    await claimDevRun(root, SID)
    assert.equal(await done, 'superseded')
    // The stop refuses every write that starts after it. A renewal that had
    // passed the fence just before is already under way (it takes long when
    // the disk is slow) and lands. Take the snapshot once the lease's write
    // queue has drained; nothing new joins it (see 'a write under way when
    // the run is superseded lands' in relay.test.ts).
    await runner.lease['writing'].catch(() => undefined)
    const events = await readEvents(stateDir)
    const leaseAfter = await lease()
    const sessionAfter = await session()
    release()
    await new Promise((r) => setTimeout(r, 200))
    // Nothing was written after the stop: no flush, no final lease, no
    // session.json, no events.
    assert.deepEqual(await readEvents(stateDir), events)
    assert.deepEqual(await lease(), leaseAfter)
    assert.ok((leaseAfter.expiresAt as number) > Date.now())
    assert.deepEqual(await session(), sessionAfter)
    assert.equal(sessionAfter.status, 'running')
    assert.ok(logger.has('error', /superseded: run 2 exists/))
    assert.equal(chain.ended, 1)
  })

  test('the shutdown writes the lease last, then nothing', async () => {
    const order: string[] = []
    class RecordingFence extends Fence {
      override check(what: string): void {
        super.check(what)
        order.push(what)
      }
    }
    const fence = new RecordingFence()
    const runner = build({ fence })
    const done = runner.run()
    await waitUntil(async () => (await lease()).taskId === 'task-1')
    order.length = 0
    await sendCommand(root, SID, { type: 'stop' })
    assert.equal(await done, 'stop')
    assert.equal(order.at(-1), 'lease')
    assert.ok(order.lastIndexOf('session.json') < order.lastIndexOf('lease'))
    assert.ok(order.lastIndexOf('events') < order.lastIndexOf('lease'))
    assert.ok(((await lease()).expiresAt as number) <= Date.now())
    assert.throws(() => fence.check('events'))
  })

  test('a shutdown asked for while the run is starting ends it before it runs', async () => {
    // A SIGTERM that lands after the signal handlers are installed and
    // before run() reaches 'running' finds nothing to stop. The start must
    // then not go on: no events, no session.json update, no key chain, no
    // plugin, no commands, and the lease it wrote is left expired.
    class ShutdownWhileStarting extends Fence {
      onFirstRenewal: (() => void) | undefined
      // run() arms the fence after its checks and before its first lease.
      override renewed(expiresAt: number): void {
        super.renewed(expiresAt)
        const f = this.onFirstRenewal
        this.onFirstRenewal = undefined
        f?.()
      }
    }
    const fence = new ShutdownWhileStarting()
    const calls: string[] = []
    const runner = build({
      fence,
      plugins: [
        {
          name: 'probe',
          start: async () => {
            calls.push('start')
          },
          beforeExit: async () => {
            calls.push('beforeExit')
          },
        },
      ],
    })
    fence.onFirstRenewal = () => void runner.shutdown('sigterm')
    // A queued message: a harness that went on to run would start its turn.
    await sendCommand(root, SID, { type: 'message', turnId: 't1', text: 'go' })
    const done = runner.run()
    try {
      assert.equal(await done, 'sigterm')
      await new Promise((r) => setTimeout(r, 150))
      assert.equal((await session()).status, 'new')
      assert.deepEqual(await readEvents(stateDir), [])
      assert.equal(aiServer.requests.length, 0)
      assert.deepEqual(calls, [])
      assert.equal(chain.started, 0)
      assert.equal(l4.disposed, true)
      const l = await lease()
      assert.equal(l.taskId, 'task-1')
      assert.ok((l.expiresAt as number) <= Date.now())
      assert.throws(() => fence.check('events'))
    } finally {
      // Without the fix the runner is running by now.
      await runner.shutdown('stop')
      await done.catch(() => undefined)
    }
  })

  test('parks at start when the first renewal fails', async () => {
    chain.ok = false
    const calls: string[] = []
    const runner = build({
      plugins: [
        {
          name: 'probe',
          start: async () => {
            calls.push('start')
          },
          beforeExit: async () => {
            calls.push('beforeExit')
          },
        },
      ],
    })
    const done = runner.run()
    // KeyChainAuth calls onEnded from inside start(); the fake doesn't.
    await waitUntil(() => chain.started === 1)
    runner.onChainEnded('invalid_key')
    assert.equal(await done, 'parked')
    assert.equal((await session()).status, 'parked')
    // Plugins that never started aren't asked to clean up.
    assert.deepEqual(calls, [])
  })

  test('hands commands it does not own to plugins, and skips unknown ones', async () => {
    const seen: string[] = []
    const runner = build({
      plugins: [
        {
          name: 'git',
          commands: ['rollback'],
          handleCommand: async (cmd) => {
            seen.push(`${cmd.type}:${cmd.id}`)
          },
        },
      ],
    })
    const done = runner.run()
    await sendCommand(root, SID, { type: 'rollback', turnId: 't0' })
    await sendCommand(root, SID, {
      type: 'mcp-credentials',
      sealed: `v1.${'A'.repeat(43)}.${'B'.repeat(16)}.CC.${'D'.repeat(22)}`,
    })
    await waitUntil(async () => {
      const t = await readFile(
        path.join(stateDir, 'commands.done'),
        'utf8'
      ).catch(() => '')
      return t === '2\n'
    })
    await sendCommand(root, SID, { type: 'stop' })
    assert.equal(await done, 'stop')
    assert.deepEqual(seen, ['rollback:1'])
    assert.ok(logger.has('warn', /mcp-credentials is not supported/))
  })

  test('aborts a queued turn before it starts', async () => {
    let release!: () => void
    aiServer.hold = new Promise((r) => (release = r))
    aiServer.scripts.push([
      metadata('conv4'),
      chunk({ content: 'one' }),
      chunk({}, 'stop'),
    ])
    const runner = build()
    const done = runner.run()
    await sendCommand(root, SID, { type: 'message', turnId: 't1', text: 'one' })
    await sendCommand(root, SID, { type: 'message', turnId: 't2', text: 'two' })
    await waitUntil(() => aiServer.requests.length > 0)
    await sendCommand(root, SID, { type: 'abort', turnId: 't2' })
    await waitUntil(async () =>
      (await readEvents(stateDir)).some(
        (e) =>
          e.type === 'done' &&
          (e as { finishReason: string }).finishReason === 'aborted'
      )
    )
    release()
    await waitUntil(
      async () =>
        (await readFile(path.join(stateDir, 'commands.done'), 'utf8')) === '3\n'
    )
    await sendCommand(root, SID, { type: 'stop' })
    assert.equal(await done, 'stop')
    // Only t1 reached the model.
    assert.equal(aiServer.chatRequests().length, 1)
    const users = (await readEvents(stateDir)).filter(
      (e) => e.type === 'user-message'
    )
    assert.deepEqual(
      users.map((e) => (e as { turnId: string }).turnId),
      ['t1']
    )
  })

  // The turn is off the queue but its plugin hooks still run: an abort
  // in that window used to find nothing to stop, and the turn ran.
  test('aborts a turn taken off the queue before it reaches the model', async () => {
    let release!: () => void
    const hook = new Promise<void>((r) => (release = r))
    let inHook = false
    aiServer.scripts.push([metadata('conv5'), chunk({}, 'stop')])
    const runner = build({
      plugins: [
        {
          name: 'slow',
          beforeTurn: async () => {
            inHook = true
            await hook
            return undefined
          },
        },
      ],
    })
    const done = runner.run()
    await sendCommand(root, SID, { type: 'message', turnId: 't1', text: 'one' })
    await waitUntil(() => inHook)
    await sendCommand(root, SID, { type: 'abort', turnId: 't1' })
    await waitUntil(
      async () =>
        (await readFile(path.join(stateDir, 'commands.done'), 'utf8')) === '2\n'
    )
    release()
    await waitUntil(async () =>
      (await readEvents(stateDir)).some(
        (e) =>
          e.type === 'done' &&
          (e as { finishReason: string }).finishReason === 'aborted'
      )
    )
    await sendCommand(root, SID, { type: 'stop' })
    assert.equal(await done, 'stop')
    assert.equal(aiServer.chatRequests().length, 0)
  })

  test('deletes run without approval; the model recovers from tmp/deleted and keeps notes in tmp', async () => {
    const repo = path.join(sessionDir, 'repo')
    await writeFile(path.join(repo, 'data', 'keep.l4'), 'precious\n')
    aiServer.scripts.push(
      [
        metadata('conv8'),
        toolCall('d1', 'fs__delete_file', { path: 'data/keep.l4' }),
        chunk({}, 'tool_calls'),
      ],
      [
        toolCall('r1', 'fs__read_file', { path: 'tmp/deleted/t-t1/keep.l4' }),
        chunk({}, 'tool_calls'),
      ],
      [
        toolCall('n1', 'fs__create_file', { path: 'tmp/notes/ideas.md' }),
        chunk({}, 'tool_calls'),
      ],
      [chunk({ content: 'Done.' }), chunk({}, 'stop')]
    )
    const runner = build()
    const done = runner.run()
    await sendCommand(root, SID, {
      type: 'message',
      turnId: 't1',
      text: 'oops',
    })
    await waitUntil(async () =>
      (await readEvents(stateDir)).some((e) => e.type === 'done')
    )
    await sendCommand(root, SID, { type: 'stop' })
    assert.equal(await done, 'stop')
    // The standing note rides on the prompt.
    const first = aiServer.chatRequests()[0]!.body.messages as Array<{
      role: string
      content: string
    }>
    assert.match(first.at(-1)!.content, /tmp\/deleted\/t-t1\//)
    assert.match(first.at(-1)!.content, /live in data\//)
    // The delete ran without asking, and was copied first.
    const read = aiServer.chatRequests()[2]!.body.messages as Array<{
      content: string
    }>
    assert.match(read[0]!.content, /precious/)
    const events = await readEvents(stateDir)
    assert.ok(
      !events.some(
        (e) =>
          e.type === 'tool-call' &&
          (e as { status: string }).status === 'pending-approval'
      )
    )
    assert.ok(!types(events).includes('state:waiting'))
    assert.ok(
      (await readFile(path.join(repo, 'tmp', 'notes', 'ideas.md'))).length > 0
    )
  })

  /** Queue a command the way the Sessions API does, internal ones too. */
  async function queueInternal(
    payload: Record<string, unknown>
  ): Promise<void> {
    const seqFile = path.join(stateDir, 'commands.seq')
    const n =
      Number((await readFile(seqFile, 'utf8').catch(() => '0')).trim()) + 1
    await writeFile(
      path.join(stateDir, 'commands', `${n}.json`),
      JSON.stringify({ ...payload, id: n, ts: 1 })
    )
    await writeFile(seqFile, `${n}\n`)
  }

  test('add-files copies a batch into data/, reports it and removes the batch', async () => {
    const batch = '01J9Z3K4M5N6P7Q8R9S0T1V2W5'
    const batchDir = path.join(sessionDir, 'incoming', 'files', batch)
    await mkdir(path.join(batchDir, 'data', 'sub'), { recursive: true })
    await writeFile(path.join(batchDir, 'data', 'new.l4'), 'DECIDE x IS 1\n')
    await writeFile(path.join(batchDir, 'data', 'sub', 'notes.md'), 'notes')
    await writeFile(path.join(sessionDir, 'repo', 'data', 'old.l4'), 'old')
    await writeFile(path.join(batchDir, 'data', 'old.l4'), 'new version')
    await writeFile(path.join(root, 'secret.txt'), 'secret')
    await symlink(
      path.join(root, 'secret.txt'),
      path.join(batchDir, 'data', 'link.txt')
    )
    const runner = build()
    const done = runner.run()
    await queueInternal({
      type: 'add-files',
      batchId: batch,
      files: [
        { path: 'data/new.l4' },
        { path: 'data/sub/notes.md' },
        { path: 'data/old.l4' },
        { path: 'data/link.txt' },
        { path: 'data/missing.l4' },
      ],
    })
    await waitUntil(async () =>
      (await readEvents(stateDir)).some((e) => e.type === 'files-added')
    )
    await sendCommand(root, SID, { type: 'stop' })
    assert.equal(await done, 'stop')
    const repo = path.join(sessionDir, 'repo')
    assert.equal(
      await readFile(path.join(repo, 'data', 'new.l4'), 'utf8'),
      'DECIDE x IS 1\n'
    )
    assert.equal(
      await readFile(path.join(repo, 'data', 'sub', 'notes.md'), 'utf8'),
      'notes'
    )
    assert.equal(
      await readFile(path.join(repo, 'data', 'old.l4'), 'utf8'),
      'new version'
    )
    await assert.rejects(readFile(path.join(repo, 'data', 'link.txt')))
    const ev = (await readEvents(stateDir)).find(
      (e) => e.type === 'files-added'
    ) as {
      batchId: string
      files: Array<{ path: string }>
    }
    assert.equal(ev.batchId, batch)
    assert.deepEqual(
      ev.files.map((f) => f.path),
      ['data/new.l4', 'data/sub/notes.md', 'data/old.l4']
    )
    await assert.rejects(readFile(path.join(batchDir, 'data', 'new.l4')))
  })

  test('message context: the active file and mentions reach the model', async () => {
    aiServer.scripts.push([
      metadata('conv9'),
      chunk({ content: 'ok' }),
      chunk({}, 'stop'),
    ])
    const runner = build()
    const done = runner.run()
    await sendCommand(root, SID, {
      type: 'message',
      turnId: 't1',
      text: 'look at @data/b.l4',
      context: { activeFile: 'data/a.l4', mentions: ['data/b.l4'] },
    })
    await waitUntil(async () =>
      (await readEvents(stateDir)).some((e) => e.type === 'done')
    )
    await sendCommand(root, SID, { type: 'stop' })
    assert.equal(await done, 'stop')
    const msgs = aiServer.chatRequests()[0]!.body.messages as Array<{
      role: string
      content: string
    }>
    // Inline on the user message, so it reaches the model on every turn.
    const user = msgs
      .filter((m) => m.role === 'user')
      .map((m) => m.content)
      .join('\n')
    assert.match(user, /<editor-context>[\s\S]*data\/a\.l4/)
    assert.match(user, /<mention-context>[\s\S]*data\/b\.l4/)
  })

  test('commits each turn and rolls it back through commands (git plugin)', async () => {
    aiServer.scripts.push([
      metadata('conv5'),
      chunk({ content: 'Let me create it.' }),
      toolCall('c1', 'fs__create_file', { path: 'data/rule.l4' }),
      chunk({}, 'tool_calls'),
    ])
    aiServer.scripts.push([chunk({ content: 'Created.' }), chunk({}, 'stop')])
    // The summize model writes titles and commit subjects.
    aiServer.summize = (body) =>
      JSON.stringify(body).includes('Commit subject:')
        ? '"Create the rule file."'
        : 'A title'
    const runner = build({
      plugins: [new GitSync({ PATH: HOST_PATH })],
    })
    const done = runner.run()
    await sendCommand(root, SID, {
      type: 'message',
      turnId: 't1',
      text: 'Create a rule',
    })
    await waitUntil(
      async () =>
        (await readEvents(stateDir)).some((e) => e.type === 'git-committed'),
      10_000,
      'git-committed'
    )
    await sendCommand(root, SID, { type: 'rollback', turnId: 't1' })
    await waitUntil(
      async () =>
        (await readEvents(stateDir)).some((e) => e.type === 'rolled-back'),
      10_000,
      'rolled-back'
    )
    await sendCommand(root, SID, { type: 'stop' })
    assert.equal(await done, 'stop')
    const t = types(await readEvents(stateDir))
    assert.ok(t.indexOf('done') < t.indexOf('git-committed'))
    assert.ok(t.indexOf('git-committed') < t.indexOf('rolled-back'))
    await assert.rejects(
      readFile(path.join(sessionDir, 'repo', 'data', 'rule.l4'))
    )
    assert.ok(
      (await readFile(path.join(stateDir, 'git', 'main.bundle'))).length > 0
    )
    // The commit is labelled with the generated summary, in git and in
    // the event; the rollback names it.
    const committed = (await readEvents(stateDir)).find(
      (e) => e.type === 'git-committed'
    ) as { summary?: string }
    assert.equal(committed.summary, 'Create the rule file')
    const log = execFileSync('git', ['log', '--format=%s', '-2'], {
      cwd: path.join(sessionDir, 'repo'),
      encoding: 'utf8',
      env: { PATH: HOST_PATH },
    }).trim()
    assert.equal(log, 'Roll back: Create the rule file\nCreate the rule file')
    // One stateless request with the session header: the user's own
    // prompt (not the standing note), the final reply (not the interim
    // text before the tool call) and the changed paths.
    const asks = aiServer
      .summizeRequests()
      .filter((r) => JSON.stringify(r.body).includes('Commit subject:'))
    assert.equal(asks.length, 1)
    assert.equal(asks[0]!.headers['x-legalese-session'], SID)
    assert.equal(asks[0]!.body.conversationId, undefined)
    const ask = (asks[0]!.body.messages as Array<{ content: string }>)[1]!
      .content
    assert.match(ask, /User request:\nCreate a rule\n/)
    assert.ok(!ask.includes('cloud-session-note'))
    assert.match(ask, /final reply:\nCreated\.\n/)
    assert.ok(!ask.includes('Let me create it'))
    assert.match(ask, /^A data\/rule\.l4$/m)
  })

  test('publishes the sealing key and uses MCP servers once credentials arrive', async () => {
    const file = path.join(sessionDir, 'session.json')
    const sessionJson = JSON.parse(await readFile(file, 'utf8'))
    sessionJson.mcpServers = [
      { name: 'docs', url: 'https://docs.example.test/mcp' },
    ]
    await writeFile(file, JSON.stringify(sessionJson))
    const mcpFetch = (async (
      _url: string | URL | Request,
      init?: RequestInit
    ) => {
      const body = JSON.parse(String(init?.body)) as {
        id?: number
        method: string
      }
      const result =
        body.method === 'tools/list'
          ? {
              tools: [
                {
                  name: 'lookup',
                  inputSchema: { type: 'object', properties: {} },
                },
              ],
            }
          : body.method === 'tools/call'
            ? { content: [{ type: 'text', text: 'looked up' }] }
            : {}
      return new Response(
        JSON.stringify({ jsonrpc: '2.0', id: body.id, result }),
        {
          headers: { 'Content-Type': 'application/json' },
        }
      )
    }) as typeof fetch
    aiServer.scripts.push(
      [
        metadata('conv7'),
        toolCall('m1', 'vsmcp__docs_lookup', {}),
        chunk({}, 'tool_calls'),
      ],
      [chunk({ content: 'ok' }), chunk({}, 'stop')]
    )
    const runner = build({ plugins: [new McpServers({ fetch: mcpFetch })] })
    const done = runner.run()
    await waitUntil(async () => (await readEvents(stateDir)).length > 0)
    const running = (await readEvents(stateDir))[0] as CloudEvent & {
      publicKey?: string
    }
    assert.equal(running.type, 'session-state')
    assert.match(running.publicKey ?? '', /^[A-Za-z0-9_-]{43}$/)
    await sendCommand(root, SID, {
      type: 'mcp-credentials',
      sealed: encodeSealed(
        seal(
          running.publicKey!,
          JSON.stringify({
            servers: [{ name: 'docs', headers: { Authorization: 'Bearer t' } }],
          }),
          mcpCredentialsContext(SID)
        )
      ),
    })
    await sendCommand(root, SID, {
      type: 'message',
      turnId: 't1',
      text: 'look it up',
    })
    await waitUntil(async () =>
      (await readEvents(stateDir)).some((e) => e.type === 'done')
    )
    await sendCommand(root, SID, { type: 'stop' })
    assert.equal(await done, 'stop')
    const tools = aiServer.chatRequests()[0]!.body.tools as Array<{
      function: { name: string }
    }>
    assert.ok(tools.some((t) => t.function.name === 'vsmcp__docs_lookup'))
    const toolMsg = aiServer.chatRequests()[1]!.body.messages as Array<{
      content: string
    }>
    assert.equal(toolMsg[0]!.content, 'looked up')
    // Busy/running states carry the key too.
    const states = (await readEvents(stateDir)).filter(
      (e) =>
        e.type === 'session-state' && (e as { state: string }).state === 'busy'
    ) as Array<{ publicKey?: string }>
    assert.equal(states[0]?.publicKey, running.publicKey)
  })
})

describe('ReplyCollector', () => {
  test('keeps the text after the last tool call', () => {
    const c = new ReplyCollector()
    c.begin()
    c.observe({ kind: 'text-delta', conversationId: 'c', text: 'Let me ' })
    c.observe({ kind: 'text-delta', conversationId: 'c', text: 'look.' })
    c.observe({
      kind: 'tool-call',
      conversationId: 'c',
      callId: 'x',
      name: 'fs__read_file',
      argsJson: '{}',
      status: 'running',
    })
    // The turn may end on a tool round: the interim text stands in.
    assert.equal(c.final(), 'Let me look.')
    c.observe({ kind: 'text-delta', conversationId: 'c', text: ' Done: ' })
    c.observe({ kind: 'thinking-delta', conversationId: 'c', text: 'hmm' })
    c.observe({ kind: 'text-delta', conversationId: 'c', text: 'two rules.' })
    assert.equal(c.final(), 'Done: two rules.')
    // A queued message starts a new reply.
    c.observe({ kind: 'turn-spawn', conversationId: 'c', subTurnId: 't_q1' })
    c.observe({ kind: 'text-delta', conversationId: 'c', text: 'Also done.' })
    assert.equal(c.final(), 'Also done.')
    c.begin()
    assert.equal(c.final(), '')
  })
})

describe('ReplyCollector', () => {
  const delta = (text: string): ChatServiceEvent => ({
    kind: 'text-delta',
    conversationId: 'c',
    text,
  })

  test('keeps the status of a reply too long to keep whole', () => {
    const c = new ReplyCollector()
    c.begin()
    c.observe(delta('x'.repeat(9_000)))
    c.observe(delta(`\n\n---\n${TURN_STATUS_HEADING}\n- \`a.l4\`: compiles`))
    assert.deepEqual(turnStatusLines(c.final()), ['`a.l4`: compiles'])
  })

  test('does not repeat a status that fits', () => {
    const c = new ReplyCollector()
    c.begin()
    c.observe(
      delta(`Done.\n\n---\n${TURN_STATUS_HEADING}\n- \`a.l4\`: compiles`)
    )
    assert.equal(c.final().split(TURN_STATUS_HEADING).length, 2)
  })
})
