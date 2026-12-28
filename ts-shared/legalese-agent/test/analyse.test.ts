import { describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import {
  ANALYSE_MAX_CHARS,
  BUILTIN_TOOLS,
  BuiltinTools,
  ToolDispatcher,
  categoryForTool,
  fixedPermissionPolicy,
  l4Analyse,
} from '../src/index.js'
import {
  FakeL4Language,
  MemoryWorkspace,
  RecordingInteraction,
  responseError,
  silentLogger,
  uriOf,
} from './fakes.js'

function session(): { l4: FakeL4Language; tools: BuiltinTools } {
  const ws = new MemoryWorkspace({ 'rules.l4': 'DECIDE x IS TRUE' })
  const l4 = new FakeL4Language(ws)
  return { l4, tools: new BuiltinTools(ws, l4) }
}

/** An analysis that runs until it is cancelled, then answers as the server
 *  does: RequestCancelled. */
function untilCancelled(_: unknown, __: unknown, signal: AbortSignal) {
  return new Promise<{ text: string }>((_resolve, reject) => {
    signal.addEventListener('abort', () =>
      reject(responseError(-32800, 'cancelled'))
    )
  })
}

describe('l4__analyse', () => {
  test('hands back the report under a header naming the file and analysis', async () => {
    const { l4, tools } = session()
    l4.analysis = async () => ({ text: 'rules.l4: no findings' })
    assert.equal(
      await tools.analyse({ path: 'rules.l4', analysis: 'verify' }),
      '[rules.l4 verify]\nrules.l4: no findings'
    )
    assert.deepEqual(l4.analysesAsked, [
      { uri: uriOf('/ws/rules.l4'), kind: 'verify', options: {} },
    ])
  })

  test('returns the errors instead when the file does not parse, and asks for nothing', async () => {
    const { l4, tools } = session()
    l4.analysis = async () => ({ text: 'report' })
    l4.diagnostics.set(uriOf('/ws/rules.l4'), [
      { severity: 'error', line: 0, message: 'bad', source: 'parser' },
    ])
    const out = await tools.analyse({ path: 'rules.l4', analysis: 'prove' })
    assert.match(
      out,
      /^\[rules\.l4 prove\] not run: the file does not parse, so fix that first\n--- L4 diagnostics: 1 issue \(1 error\) ---\n/
    )
    assert.deepEqual(l4.analysesAsked, [])
  })

  test('runs on a file with a type error, whose report names what it left out', async () => {
    const { l4, tools } = session()
    l4.analysis = async () => ({ text: 'left out: 1 part of the file' })
    l4.diagnostics.set(uriOf('/ws/rules.l4'), [
      { severity: 'error', line: 0, message: 'bad', source: 'check' },
    ])
    assert.equal(
      await tools.analyse({ path: 'rules.l4', analysis: 'prove' }),
      '[rules.l4 prove]\nleft out: 1 part of the file'
    )
  })

  test('says it did not run while the file is still being checked', async () => {
    const { l4, tools } = session()
    l4.analysis = async () => ({ text: 'report' })
    l4.pending.add(uriOf('/ws/rules.l4'))
    const out = await tools.analyse({ path: 'rules.l4', analysis: 'verify' })
    assert.match(
      out,
      /^\[rules\.l4 verify\] not run: the file is still being checked, so call again\n--- L4 diagnostics: pending/
    )
    assert.deepEqual(l4.analysesAsked, [])
  })

  test('runs even where checks fail or cannot be evaluated, which prove is for', async () => {
    const { l4, tools } = session()
    l4.analysis = async () => ({ text: 'report' })
    l4.diagnostics.set(uriOf('/ws/rules.l4'), [
      {
        severity: 'error',
        line: 8,
        message: 'assertion could not be evaluated',
        source: 'eval',
      },
    ])
    assert.equal(
      await tools.analyse({ path: 'rules.l4', analysis: 'prove' }),
      '[rules.l4 prove]\nreport'
    )
  })

  test('sends only the options its analysis reads, and says which it ignored', async () => {
    const { l4, tools } = session()
    l4.analysis = async () => ({ text: 'report' })
    const out = await tools.analyse({
      path: 'rules.l4',
      analysis: 'prove',
      decisions: ['x'],
      all: true,
      timeout: 5,
      depth: 30,
      steps: true,
    })
    assert.equal(
      out,
      '[rules.l4 prove]\n(prove does not take `decisions`, `steps`; ignored)\nreport'
    )
    await tools.analyse({
      path: 'rules.l4',
      analysis: 'coverage',
      decisions: ['x'],
      all: true,
      maxNodes: 10,
    })
    assert.deepEqual(
      l4.analysesAsked.map((a) => a.options),
      [
        { all: true, timeout: 5, depth: 30 },
        { decisions: ['x'], all: true },
      ]
    )
  })

  test("asks for a file's obligations, with the step log when wanted", async () => {
    const { l4, tools } = session()
    l4.analysis = async () => ({
      text: 'Nothing to list: the file has no #TRACE directive.',
    })
    assert.equal(
      await tools.analyse({ path: 'rules.l4', analysis: 'obligations' }),
      '[rules.l4 obligations]\nNothing to list: the file has no #TRACE directive.'
    )
    await tools.analyse({
      path: 'rules.l4',
      analysis: 'obligations',
      steps: true,
    })
    assert.deepEqual(l4.analysesAsked, [
      { uri: uriOf('/ws/rules.l4'), kind: 'obligations', options: {} },
      {
        uri: uriOf('/ws/rules.l4'),
        kind: 'obligations',
        options: { steps: true },
      },
    ])
  })

  test('cuts a long report, and says how to ask for less', async () => {
    const { l4, tools } = session()
    l4.analysis = async () => ({ text: 'x'.repeat(ANALYSE_MAX_CHARS + 10) })
    const out = await tools.analyse({ path: 'rules.l4', analysis: 'verify' })
    assert.match(
      out,
      /\n… 10 more characters not shown\. Run it on fewer decisions \(`decisions`\)\.$/
    )
  })

  test("passes on the server's reason for refusing", async () => {
    const { l4, tools } = session()
    l4.analysis = async () => {
      throw responseError(-32602, 'no decision named y')
    }
    await assert.rejects(
      tools.analyse({ path: 'rules.l4', analysis: 'verify', decisions: ['y'] }),
      /^Error: l4__analyse: no decision named y$/
    )
  })

  test('cancels an analysis that runs past its deadline, and says how to ask for less', async () => {
    const { l4 } = session()
    const ws = new MemoryWorkspace({ 'rules.l4': 'x' })
    l4.analysis = untilCancelled
    const out = await l4Analyse(
      { workspace: ws, l4 },
      { path: 'rules.l4', analysis: 'coverage' },
      undefined,
      20
    )
    assert.equal(
      out,
      '[rules.l4 coverage]\nStopped after 0 s without a report. Run it on fewer decisions (`decisions`), or with a lower `timeout` or `depth`.'
    )
  })

  test('cancels the analysis when the turn is stopped', async () => {
    const { l4, tools } = session()
    l4.analysis = untilCancelled
    const turn = new AbortController()
    const running = tools.analyse(
      { path: 'rules.l4', analysis: 'prove' },
      turn.signal
    )
    setTimeout(() => turn.abort(), 5)
    await assert.rejects(running, /stopped, because the turn was stopped/)
  })

  test('says so on a host without analyses', async () => {
    const { tools } = session()
    await assert.rejects(
      tools.analyse({ path: 'rules.l4', analysis: 'verify' }),
      /analyses are not available here/
    )
  })

  test('is offered to the model, and runs under the evaluate permission', () => {
    const tool = BUILTIN_TOOLS.find((t) => t.function.name === 'l4__analyse')
    assert.ok(tool)
    assert.deepEqual(
      (tool.function.parameters as { required: string[] }).required,
      ['path', 'analysis']
    )
    assert.equal(categoryForTool('l4__analyse'), 'l4.evaluate')
  })

  test("the dispatcher runs it, and stops it with the call's turn", async () => {
    const { l4, tools } = session()
    l4.analysis = untilCancelled
    const dispatcher = new ToolDispatcher({
      logger: silentLogger,
      tools,
      permissions: fixedPermissionPolicy(),
      interaction: new RecordingInteraction(),
    })
    const turn = new AbortController()
    const running = dispatcher.run(
      {
        callId: 'c1',
        name: 'l4__analyse',
        argsJson: '{"path":"rules.l4","analysis":"verify"}',
      },
      { conversationId: 'conv', turnId: 't1', signal: turn.signal }
    )
    setTimeout(() => turn.abort(), 5)
    const result = await running
    assert.equal(result.ok, false)
    assert.match(
      (result as { error: string }).error,
      /stopped, because the turn was stopped/
    )
  })
})
