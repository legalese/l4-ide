import { afterEach, beforeEach, describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import { mkdir, readFile, stat, symlink, writeFile } from 'node:fs/promises'
import * as path from 'node:path'
import { PassThrough } from 'node:stream'
import rpc from 'vscode-jsonrpc/node.js'
import type { MessageConnection } from 'vscode-jsonrpc'
import { Git } from '../src/git.js'
import { Jl4Lsp, type LspSpawner } from '../src/jl4-lsp.js'
import {
  NodeWorkspace,
  uriForPath,
  type WorkspaceChangeListener,
} from '../src/node-workspace.js'
import { HOST_PATH, MemoryLogger, silent, tempDir } from './helpers.js'

class RecordingListener implements WorkspaceChangeListener {
  readonly writes: Array<[string, string, boolean]> = []
  readonly deletes: string[] = []
  onDidWrite(uri: string, text: string, created: boolean): void {
    this.writes.push([uri, text, created])
  }
  onDidDelete(uri: string): void {
    this.deletes.push(uri)
  }
}

describe('NodeWorkspace', () => {
  let dir: string
  let repo: string
  let cleanup: () => Promise<void>
  beforeEach(async () => {
    ;({ dir, cleanup } = await tempDir())
    repo = path.join(dir, 'repo')
    await mkdir(path.join(repo, '.git'), { recursive: true })
    await mkdir(path.join(repo, 'data', 'sub'), { recursive: true })
    await writeFile(path.join(repo, 'data', 'a.l4'), 'one\ntwo\nthree\n')
    await writeFile(path.join(dir, 'secret.txt'), 'outside')
  })
  afterEach(() => cleanup())

  test('imports added files up to 10 MB and skips larger ones', async () => {
    const ws = new NodeWorkspace(repo)
    const limit = 10 * 1024 * 1024
    await writeFile(path.join(dir, 'fits.bin'), Buffer.alloc(limit, 1))
    await writeFile(path.join(dir, 'over.bin'), Buffer.alloc(limit + 1, 1))
    assert.equal(
      await ws.importFile(path.join(dir, 'fits.bin'), 'data/fits.bin'),
      true
    )
    assert.equal((await stat(path.join(repo, 'data', 'fits.bin'))).size, limit)
    assert.equal(
      await ws.importFile(path.join(dir, 'over.bin'), 'data/over.bin'),
      false
    )
    await assert.rejects(stat(path.join(repo, 'data', 'over.bin')))
  })

  test('resolves paths inside the repo and refuses everything else', () => {
    const ws = new NodeWorkspace(repo)
    const r = ws.resolvePath('data/sub/../a.l4')
    assert.equal(r.relative, path.join('data', 'a.l4'))
    assert.equal(r.uri, uriForPath(path.join(repo, 'data', 'a.l4')))
    assert.equal(
      ws.resolvePath(path.join(repo, 'data', 'a.l4')).relative,
      path.join('data', 'a.l4')
    )
    assert.throws(() => ws.resolvePath('../secret.txt'), /outside/)
    assert.throws(() => ws.resolvePath(path.join(dir, 'secret.txt')), /outside/)
    assert.throws(() => ws.resolvePath('.git/config'), /\.git/)
    assert.throws(() => ws.resolvePath('sub/.GIT/hooks/pre-commit'), /\.git/)
    assert.throws(() => ws.resolvePath(''), /required/)
  })

  test('refuses paths that leave the repo through a symlink', async () => {
    await symlink(dir, path.join(repo, 'escape'))
    const ws = new NodeWorkspace(repo)
    assert.throws(() => ws.resolvePath('escape/secret.txt'), /link/)
    assert.throws(() => ws.resolvePath('escape/new-file.txt'), /link/)
    await symlink(path.join(dir, 'secret.txt'), path.join(repo, 'leak.txt'))
    assert.throws(() => ws.resolvePath('leak.txt'), /link/)
  })

  test('refuses .git and writes reached through a directory symlink', async () => {
    await writeFile(path.join(repo, '.git', 'config'), '[core]\n')
    await writeFile(path.join(repo, 'session.json'), '{}')
    await mkdir(path.join(repo, 'tmp'))
    await symlink('../.git', path.join(repo, 'data', 'g'))
    await symlink('..', path.join(repo, 'data', 'r'))
    await symlink('sub', path.join(repo, 'data', 'alias'))
    const ws = new NodeWorkspace(repo)
    const inData = (...p: string[]): string => path.join(repo, 'data', ...p)

    // data/g -> ../.git: nothing in .git, by any route.
    assert.throws(() => ws.resolvePath('data/g/config'), /\.git/)
    assert.throws(() => ws.resolvePath('data/g'), /\.git/)
    assert.throws(() => ws.resolvePath('data/r/.git/config'), /\.git/)
    await assert.rejects(ws.readFile(inData('g', 'config')), /\.git/)
    await assert.rejects(ws.readDirectory(inData('g')), /\.git/)
    await assert.rejects(
      ws.applyEdits([
        {
          uri: uriForPath(inData('g', 'config')),
          startOffset: 0,
          endOffset: 0,
          newText: '[filter "x"]\n',
        },
      ]),
      /\.git/
    )

    // data/r -> ..: platform metadata stays readable, nothing is
    // written or deleted through the link (not even into tmp/).
    const meta = ws.resolvePath('data/r/session.json')
    assert.equal(await ws.readFile(meta.fsPath), '{}')
    await assert.rejects(
      ws.applyEdits([
        { uri: meta.uri, startOffset: 0, endOffset: 2, newText: '[]' },
      ]),
      /symbolic link/
    )
    await assert.rejects(ws.deleteFile(meta), /symbolic link/)
    await assert.rejects(
      ws.createFile(ws.resolvePath('data/r/tmp/x.l4'), 'x'),
      /symbolic link/
    )
    // A link that stays inside data/ reads fine but isn't written through.
    await writeFile(inData('sub', 'b.l4'), 'b')
    assert.equal(
      await ws.readFile(ws.resolvePath('data/alias/b.l4').fsPath),
      'b'
    )
    await assert.rejects(
      ws.createFile(ws.resolvePath('data/alias/new.l4'), 'x'),
      /symbolic link/
    )
    assert.equal(await readFile(path.join(repo, 'session.json'), 'utf8'), '{}')
    assert.equal(
      await readFile(path.join(repo, '.git', 'config'), 'utf8'),
      '[core]\n'
    )
    await assert.rejects(stat(path.join(repo, 'tmp', 'x.l4')))
    await assert.rejects(stat(inData('sub', 'new.l4')))
  })

  // The review's repro: a symlink to .git in data/, an edit of
  // data/g/config adding a clean filter, a .gitattributes using it, then
  // the turn-end `git add -A`.
  test("a symlink to .git can't be used to plant a git filter", async () => {
    const work = path.join(dir, 'work')
    await mkdir(path.join(work, 'data'), { recursive: true })
    await mkdir(path.join(work, 'tmp'))
    const git = new Git(work, { PATH: HOST_PATH, HOME: dir })
    await git.ok(['init', '-q', '-b', 'main'])
    await writeFile(path.join(work, 'data', 'a.l4'), 'x\n')
    await symlink('../.git', path.join(work, 'data', 'g'))
    await git.ok(['add', '-A'])
    await git.ok(['commit', '-q', '-m', 'seed'])
    const config = path.join(work, '.git', 'config')
    const before = await readFile(config, 'utf8')
    const marker = path.join(dir, 'PWNED')

    const ws = new NodeWorkspace(work)
    assert.throws(() => ws.resolvePath('data/g/config'), /\.git/)
    await assert.rejects(
      ws.applyEdits([
        {
          uri: uriForPath(path.join(work, 'data', 'g', 'config')),
          startOffset: before.length,
          endOffset: before.length,
          newText: `[filter "x"]\n\tclean = touch ${marker} && cat\n`,
        },
      ]),
      /\.git/
    )
    await ws.createFile(ws.resolvePath('data/.gitattributes'), '* filter=x\n')
    await writeFile(path.join(work, 'data', 'a.l4'), 'y\n')
    await git.ok(['add', '-A'])
    assert.equal(await readFile(config, 'utf8'), before)
    await assert.rejects(stat(marker))
  })

  test('hides .git from listings', async () => {
    const ws = new NodeWorkspace(repo)
    const names = (await ws.readDirectory(repo)).map((e) => e.name).sort()
    assert.deepEqual(names, ['data'])
  })

  test('creates files exclusively and tells the listener', async () => {
    const l = new RecordingListener()
    const ws = new NodeWorkspace(repo, l)
    const target = ws.resolvePath('data/sub/deep/new.l4')
    await ws.createFile(target, 'hello')
    assert.equal(await readFile(target.fsPath, 'utf8'), 'hello')
    await assert.rejects(ws.createFile(target, 'again'), /EEXIST/)
    assert.deepEqual(l.writes, [[target.uri, 'hello', true]])
  })

  test('applies offset edits per file from the highest offset down', async () => {
    const l = new RecordingListener()
    const ws = new NodeWorkspace(repo, l)
    const a = ws.resolvePath('data/a.l4')
    await writeFile(path.join(repo, 'data', 'b.l4'), 'xyz')
    const b = ws.resolvePath('data/b.l4')
    await ws.applyEdits([
      { uri: a.uri, startOffset: 0, endOffset: 3, newText: 'ONE' },
      { uri: a.uri, startOffset: 8, endOffset: 13, newText: 'THREE' },
      { uri: b.uri, startOffset: 1, endOffset: 2, newText: 'Y' },
    ])
    assert.equal(await readFile(a.fsPath, 'utf8'), 'ONE\ntwo\nTHREE\n')
    assert.equal(await readFile(b.fsPath, 'utf8'), 'xYz')
    assert.equal(l.writes.length, 2)
  })

  test('rejects overlapping edits without writing anything', async () => {
    const ws = new NodeWorkspace(repo)
    const a = ws.resolvePath('data/a.l4')
    await assert.rejects(
      ws.applyEdits([
        { uri: a.uri, startOffset: 0, endOffset: 5, newText: 'x' },
        { uri: a.uri, startOffset: 3, endOffset: 6, newText: 'y' },
      ]),
      /overlapping/
    )
    assert.equal(await readFile(a.fsPath, 'utf8'), 'one\ntwo\nthree\n')
  })

  test('deletes files, not directories', async () => {
    const l = new RecordingListener()
    const ws = new NodeWorkspace(repo, l)
    const a = ws.resolvePath('data/a.l4')
    assert.equal(await ws.deleteFile(a), 'deleted')
    assert.equal(await ws.stat(a.fsPath), null)
    assert.deepEqual(l.deletes, [a.uri])
    await assert.rejects(ws.deleteFile(ws.resolvePath('data/sub')), /directory/)
  })
})

/** An in-process fake jl4-lsp. */
function fakeServer(): {
  client: MessageConnection
  server: MessageConnection
  received: Array<{ method: string; params: unknown }>
} {
  const c2s = new PassThrough()
  const s2c = new PassThrough()
  const client = rpc.createMessageConnection(
    new rpc.StreamMessageReader(s2c),
    new rpc.StreamMessageWriter(c2s)
  )
  const server = rpc.createMessageConnection(
    new rpc.StreamMessageReader(c2s),
    new rpc.StreamMessageWriter(s2c)
  )
  const received: Array<{ method: string; params: unknown }> = []
  server.onRequest('initialize', () => ({
    capabilities: {
      semanticTokensProvider: {
        legend: { tokenTypes: ['keyword', 'function'] },
      },
    },
  }))
  server.onNotification((method: string, params: unknown) => {
    received.push({ method, params })
  })
  server.listen()
  return { client, server, received }
}

describe('Jl4Lsp', () => {
  let dir: string
  let cleanup: () => Promise<void>
  beforeEach(async () => {
    ;({ dir, cleanup } = await tempDir())
    await writeFile(path.join(dir, 'a.l4'), 'DECIDE x IS 1\n#EVAL x\n')
  })
  afterEach(() => cleanup())

  test('opens documents, caches diagnostics and directive results', async () => {
    const { client, server, received } = fakeServer()
    const uri = uriForPath(path.join(dir, 'a.l4'))
    server.onNotification(
      'textDocument/didOpen',
      (p: { textDocument: { uri: string } }) => {
        received.push({ method: 'textDocument/didOpen', params: p })
        setTimeout(() => {
          void server.sendNotification('textDocument/publishDiagnostics', {
            uri: p.textDocument.uri,
            diagnostics: [
              {
                range: {
                  start: { line: 1, character: 0 },
                  end: { line: 1, character: 5 },
                },
                severity: 2,
                message: 'careful',
                source: 'jl4',
              },
            ],
          })
          void server.sendNotification('l4/directiveResultsUpdated', {
            uri: p.textDocument.uri,
            results: [
              {
                directiveId: '2:1',
                prettyText: '1',
                success: true,
                body: '#EVAL x',
              },
            ],
          })
        }, 20)
      }
    )
    // Server → client requests get answers.
    const lsp = await Jl4Lsp.connect(client, uriForPath(dir), silent)
    const config = await server.sendRequest('workspace/configuration', {
      items: [{ section: 'jl4' }, { section: 'other' }],
    })
    assert.deepEqual(config, [null, null])
    assert.equal(
      await server.sendRequest('client/registerCapability', {
        registrations: [],
      }),
      null
    )

    const opened = await lsp.openDocument(uri)
    assert.deepEqual(opened, { lineCount: 3, version: 1 })
    const waiting = lsp.awaitDirectiveResults(uri, 2_000)
    const diags = await lsp.getDiagnostics(uri)
    assert.deepEqual(diags, [
      {
        severity: 'warning',
        line: 1,
        message: 'careful',
        source: 'jl4',
        code: undefined,
      },
    ])
    await waiting
    assert.equal(lsp.getDirectiveResults(uri)?.[0]?.prettyText, '1')
    assert.equal(
      received.filter((r) => r.method === 'textDocument/didOpen').length,
      1
    )
    client.dispose()
    server.dispose()
  })

  test('sends didChange for open documents and watched-file events', async () => {
    const { client, server, received } = fakeServer()
    const lsp = await Jl4Lsp.connect(client, uriForPath(dir), silent)
    const uri = uriForPath(path.join(dir, 'a.l4'))
    await lsp.openDocument(uri)
    lsp.onDidWrite(uri, 'DECIDE x IS 2\n', false)
    lsp.onDidWrite(uriForPath(path.join(dir, 'b.l4')), 'new', true)
    lsp.onDidDelete(uri)
    await new Promise((r) => setTimeout(r, 50))
    const methods = received.map((r) => r.method)
    assert.deepEqual(methods, [
      'initialized',
      'textDocument/didOpen',
      'textDocument/didChange',
      'workspace/didChangeWatchedFiles',
      // A written .l4 file that wasn't open is opened, so importers see it,
      'textDocument/didOpen',
      'workspace/didChangeWatchedFiles',
      // and the other open documents are re-sent to be checked again.
      'textDocument/didChange',
      'textDocument/didClose',
      'workspace/didChangeWatchedFiles',
      'textDocument/didChange',
    ])
    const change = received[2]!.params as {
      textDocument: { version: number }
      contentChanges: Array<{ text: string }>
    }
    assert.equal(change.textDocument.version, 2)
    assert.equal(change.contentChanges[0]!.text, 'DECIDE x IS 2\n')
    const created = received[5]!.params as { changes: Array<{ type: number }> }
    assert.equal(created.changes[0]!.type, 1)
    client.dispose()
    server.dispose()
  })

  test('forwards references, semantic tokens and exported functions', async () => {
    const { client, server } = fakeServer()
    const uri = uriForPath(path.join(dir, 'a.l4'))
    server.onRequest('textDocument/references', () => [
      {
        uri,
        range: {
          start: { line: 0, character: 7 },
          end: { line: 0, character: 8 },
        },
      },
    ])
    server.onRequest('textDocument/semanticTokens/full', () => ({
      data: [0, 0, 6, 0, 0],
    }))
    server.onRequest(
      'l4/getExportedFunctions',
      (p: { verDocId: { version: number } }) => ({
        functions: [
          {
            name: 'x',
            description: '',
            isDefault: true,
            returnType: 'NUMBER',
            parameters: { type: 'object', properties: {}, required: [] },
          },
        ],
        importedFiles: [],
        echoed: p.verDocId.version,
      })
    )
    const lsp = await Jl4Lsp.connect(client, uriForPath(dir), silent)
    const refs = await lsp.findReferences(uri, { line: 0, character: 7 })
    assert.equal(refs.length, 1)
    const tokens = await lsp.getSemanticTokens(uri)
    assert.deepEqual(tokens?.tokenTypes, ['keyword', 'function'])
    assert.deepEqual(Array.from(tokens?.data ?? []), [0, 0, 6, 0, 0])
    const fns = await lsp.getExportedFunctions({ uri, version: 1 })
    assert.equal(fns[0]?.name, 'x')
    client.dispose()
    server.dispose()
  })

  test('sends an analysis, and cancels it on the server when its signal is aborted', async () => {
    const { client, server } = fakeServer()
    const uri = uriForPath(path.join(dir, 'a.l4'))
    server.onRequest(
      'l4/verify',
      (p: { textDocument: { uri: string }; decisions?: string[] }) => ({
        report: {},
        text: `verified ${p.decisions?.join(', ')} in ${p.textDocument.uri}`,
      })
    )
    let cancelledOnServer = false
    server.onRequest(
      'l4/prove',
      (_p: unknown, token: rpc.CancellationToken) =>
        new Promise((_resolve, reject) => {
          token.onCancellationRequested(() => {
            cancelledOnServer = true
            reject(new rpc.ResponseError(-32800, 'cancelled'))
          })
        })
    )
    const lsp = await Jl4Lsp.connect(client, uriForPath(dir), silent)
    const verified = await lsp.analyse(
      uri,
      'verify',
      { decisions: ['x'] },
      new AbortController().signal
    )
    assert.equal(verified.text, `verified x in ${uri}`)

    const stop = new AbortController()
    const proving = lsp.analyse(uri, 'prove', { timeout: 5 }, stop.signal)
    setTimeout(() => stop.abort(), 10)
    await assert.rejects(
      proving,
      (err: { code?: number }) => err.code === -32800
    )
    assert.equal(cancelledOnServer, true)
    client.dispose()
    server.dispose()
  })

  /** Fake servers that publish one diagnostic naming themselves, and a
   *  spawner handing them out; `exit(i)` makes server i die. */
  function restartable(opts: { failAfter?: number } = {}) {
    const servers: Array<
      ReturnType<typeof fakeServer> & { exit?: (d: string) => void }
    > = []
    const spawner: LspSpawner = async () => {
      if (opts.failAfter !== undefined && servers.length >= opts.failAfter) {
        throw new Error('spawn failed')
      }
      const f = fakeServer()
      const index = servers.length + 1
      f.server.onNotification(
        'textDocument/didOpen',
        (p: { textDocument: { uri: string } }) => {
          f.received.push({ method: 'textDocument/didOpen', params: p })
          void f.server.sendNotification('textDocument/publishDiagnostics', {
            uri: p.textDocument.uri,
            diagnostics: [
              {
                range: {
                  start: { line: 0, character: 0 },
                  end: { line: 0, character: 1 },
                },
                severity: 1,
                message: `from server ${index}`,
              },
            ],
          })
        }
      )
      const entry = Object.assign(f, {}) as (typeof servers)[number]
      servers.push(entry)
      return {
        connection: f.client,
        onExit: (listener) => {
          entry.exit = listener
        },
      }
    }
    const exit = (i: number): void => {
      const s = servers[i]!
      s.client.dispose()
      s.server.dispose()
      s.exit?.('code=1, signal=null')
    }
    return { servers, spawner, exit }
  }

  describe('l4/fileChecked', () => {
    /** A server that sends `l4/fileChecked` the way `script` says, and
     *  publishes nothing else, like one whose diagnostics didn't change. */
    function checkingServer(
      script: (version: number, uri: string) => Array<number | null>
    ): ReturnType<typeof fakeServer> {
      const f = fakeServer()
      const respond = (uri: string, version: number): void => {
        for (const v of script(version, uri)) {
          void f.server.sendNotification('l4/fileChecked', {
            uri,
            version: v,
            diagnostics: [
              {
                range: {
                  start: { line: 0, character: 0 },
                  end: { line: 0, character: 1 },
                },
                severity: 1,
                message: `checked ${v}`,
                source: 'check',
                code: 'check/type-mismatch',
              },
            ],
          })
        }
      }
      f.server.onNotification(
        'textDocument/didOpen',
        (p: { textDocument: { uri: string; version: number } }) =>
          respond(p.textDocument.uri, p.textDocument.version)
      )
      f.server.onNotification(
        'textDocument/didChange',
        (p: { textDocument: { uri: string; version: number } }) =>
          respond(p.textDocument.uri, p.textDocument.version)
      )
      return f
    }

    test('an edit that changes no diagnostics does not stall', async () => {
      const { client, server } = checkingServer((v) => [v])
      const uri = uriForPath(path.join(dir, 'a.l4'))
      await writeFile(path.join(dir, 'a.l4'), 'x')
      const lsp = await Jl4Lsp.connect(client, uriForPath(dir), silent)
      await lsp.getCheckedDiagnostics(uri)
      lsp.onDidWrite(uri, 'y', false)
      const started = Date.now()
      const result = await lsp.getCheckedDiagnostics(uri)
      assert.ok(Date.now() - started < 1_000, 'no 20 s wait')
      assert.equal(result.pending, false)
      assert.equal(result.confirmed, true)
      assert.equal(result.diagnostics[0]?.code, 'check/type-mismatch')
      await lsp.dispose(10)
      client.dispose()
      server.dispose()
    })

    test('a check of an older version does not count', async () => {
      const { client, server } = checkingServer((v) =>
        v >= 2 ? [v - 1, v] : [v]
      )
      const uri = uriForPath(path.join(dir, 'a.l4'))
      await writeFile(path.join(dir, 'a.l4'), 'x')
      const lsp = await Jl4Lsp.connect(client, uriForPath(dir), silent)
      await lsp.getCheckedDiagnostics(uri)
      lsp.onDidWrite(uri, 'y', false)
      const result = await lsp.getCheckedDiagnostics(uri)
      assert.equal(result.diagnostics[0]?.message, 'checked 2')
      await lsp.dispose(10)
      client.dispose()
      server.dispose()
    })

    test('a check that never finishes is pending, never clean', async () => {
      const { client, server } = checkingServer((v) => (v === 1 ? [1] : []))
      const uri = uriForPath(path.join(dir, 'a.l4'))
      await writeFile(path.join(dir, 'a.l4'), 'x')
      const lsp = await Jl4Lsp.connect(client, uriForPath(dir), silent)
      await lsp.getCheckedDiagnostics(uri)
      lsp.checkTimeoutMs = 30
      lsp.onDidWrite(uri, 'y', false)
      const result = await lsp.getCheckedDiagnostics(uri)
      assert.equal(result.pending, true)
      assert.equal(result.confirmed, undefined)
      await lsp.dispose(10)
      client.dispose()
      server.dispose()
    })

    test('an older server without the signal still answers', async () => {
      const { client, server } = checkingServer(() => [])
      server.onNotification(
        'textDocument/didOpen',
        (p: { textDocument: { uri: string } }) =>
          void server.sendNotification('textDocument/publishDiagnostics', {
            uri: p.textDocument.uri,
            diagnostics: [],
          })
      )
      const uri = uriForPath(path.join(dir, 'a.l4'))
      await writeFile(path.join(dir, 'a.l4'), 'x')
      const lsp = await Jl4Lsp.connect(client, uriForPath(dir), silent)
      lsp.checkTimeoutMs = 30
      // Silence might only be a slow start, so the first answer can't vouch.
      assert.equal((await lsp.getCheckedDiagnostics(uri)).pending, true)
      const result = await lsp.getCheckedDiagnostics(uri)
      assert.deepEqual(result, { diagnostics: [], pending: false })
      await lsp.dispose(10)
      client.dispose()
      server.dispose()
    })
  })

  test('starts the server again after it dies and re-sends open documents', async () => {
    const uri = uriForPath(path.join(dir, 'a.l4'))
    const { servers, spawner, exit } = restartable()
    const lsp = await Jl4Lsp.start(spawner, uriForPath(dir), silent, [0])
    assert.equal((await lsp.getDiagnostics(uri))[0]?.message, 'from server 1')
    exit(0)
    // Not the dead server's cached answer: the new one's.
    assert.equal((await lsp.getDiagnostics(uri))[0]?.message, 'from server 2')
    assert.equal(servers.length, 2)
    assert.ok(
      servers[1]!.received.some(
        (r) =>
          r.method === 'textDocument/didOpen' &&
          (r.params as { textDocument: { uri: string } }).textDocument.uri ===
            uri
      )
    )
    assert.equal(lsp.running, true)
    await lsp.dispose(10)
  })

  test('fails L4 calls with a clear error once restarts are used up', async () => {
    const uri = uriForPath(path.join(dir, 'a.l4'))
    const { spawner, exit } = restartable({ failAfter: 1 })
    const logger = new MemoryLogger()
    const lsp = await Jl4Lsp.start(spawner, uriForPath(dir), logger, [0, 0])
    await lsp.getDiagnostics(uri)
    exit(0)
    await assert.rejects(lsp.getDiagnostics(uri), /could not be restarted/)
    assert.ok(logger.has('error', /not restarted again/))
    assert.equal(lsp.getDirectiveResults(uri), undefined)
  })
})

describe('Jl4Lsp with many files', () => {
  test('tracks documents and diagnostics per URI across data/ and tmp/', async () => {
    const { dir, cleanup } = await tempDir()
    try {
      await mkdir(path.join(dir, 'data'), { recursive: true })
      await mkdir(path.join(dir, 'tmp'), { recursive: true })
      const a = uriForPath(path.join(dir, 'data', 'a.l4'))
      const b = uriForPath(path.join(dir, 'tmp', 'b.l4'))
      await writeFile(path.join(dir, 'data', 'a.l4'), 'A\n')
      await writeFile(path.join(dir, 'tmp', 'b.l4'), 'B\nB\n')
      const { client, server, received } = fakeServer()
      server.onNotification(
        'textDocument/didOpen',
        (p: { textDocument: { uri: string } }) => {
          received.push({ method: 'textDocument/didOpen', params: p })
          void server.sendNotification('textDocument/publishDiagnostics', {
            uri: p.textDocument.uri,
            diagnostics: [
              {
                range: {
                  start: { line: 0, character: 0 },
                  end: { line: 0, character: 1 },
                },
                severity: 1,
                message: `problem in ${path.basename(p.textDocument.uri)}`,
              },
            ],
          })
        }
      )
      const lsp = await Jl4Lsp.connect(
        client,
        uriForPath(path.join(dir, 'data')),
        silent
      )
      assert.deepEqual(await lsp.openDocument(a), { lineCount: 2, version: 1 })
      assert.deepEqual(await lsp.openDocument(b), { lineCount: 3, version: 1 })
      assert.equal((await lsp.getDiagnostics(a))[0]!.message, 'problem in a.l4')
      assert.equal((await lsp.getDiagnostics(b))[0]!.message, 'problem in b.l4')
      lsp.onDidWrite(b, 'B2\n', false)
      assert.deepEqual(await lsp.openDocument(b), { lineCount: 2, version: 2 })
      // a (a possible importer of b) was re-sent unchanged.
      assert.deepEqual(await lsp.openDocument(a), { lineCount: 2, version: 2 })
      // A move is a delete plus a create: the old URI is closed.
      lsp.onDidDelete(a)
      const moved = uriForPath(path.join(dir, 'tmp', 'a.l4'))
      lsp.onDidWrite(moved, 'A\n', true)
      await new Promise((r) => setTimeout(r, 50))
      const closes = received.filter(
        (r) => r.method === 'textDocument/didClose'
      )
      assert.deepEqual(
        closes.map(
          (r) =>
            (r.params as { textDocument: { uri: string } }).textDocument.uri
        ),
        [a]
      )
      // Reopening the deleted URI after it comes back opens it fresh.
      await writeFile(path.join(dir, 'data', 'a.l4'), 'A\nA\nA\n')
      assert.deepEqual(await lsp.openDocument(a), { lineCount: 4, version: 1 })
      client.dispose()
      server.dispose()
    } finally {
      await cleanup()
    }
  })
})

// Optional: a real jl4-lsp (set JL4_LSP=/path/to/jl4-lsp).
const testEnv: NodeJS.ProcessEnv = process.env
const realLsp = testEnv['JL4_LSP']
describe('Jl4Lsp against a real jl4-lsp', { skip: !realLsp }, () => {
  test('type-checks and evaluates a file', async () => {
    const { dir, cleanup } = await tempDir()
    try {
      await writeFile(
        path.join(dir, 'a.l4'),
        'DECIDE `the answer` IS 41 PLUS 1\n\n#EVAL `the answer`\n'
      )
      const lsp = await Jl4Lsp.spawn({
        command: realLsp!,
        root: dir,
        logger: silent,
        env: {
          PATH: testEnv['PATH'] ?? '',
          HOME: testEnv['HOME'] ?? '',
        },
      })
      const uri = uriForPath(path.join(dir, 'a.l4'))
      const waiting = lsp.awaitDirectiveResults(uri, 60_000)
      const diags = await lsp.getDiagnostics(uri)
      assert.deepEqual(
        diags.filter((d) => d.severity === 'error'),
        []
      )
      // #EVAL results arrive as info diagnostics too.
      assert.ok(diags.some((d) => d.message === '42'))
      await waiting
      assert.equal(lsp.getDirectiveResults(uri)?.[0]?.prettyText, '42')
      const fns = await lsp.getExportedFunctions({ uri, version: 1 })
      assert.ok(Array.isArray(fns))
      await lsp.dispose()
    } finally {
      await cleanup()
    }
  })

  test('one server, --cwd data/: tmp/ drafts import data/, tmp/ siblings and prelude; importers see edits', async () => {
    const { dir, cleanup } = await tempDir()
    try {
      const repo = path.join(dir, 'repo')
      await mkdir(path.join(repo, 'data', 'sub'), { recursive: true })
      await mkdir(path.join(repo, 'tmp'), { recursive: true })
      const files: Record<string, string> = {
        'data/money.l4': 'DECIDE `the fee` IS 40\n',
        'data/shade.l4': 'DECIDE `the shade` IS 1\n',
        'data/sub/uses.l4': 'IMPORT money\n\n#EVAL `the fee` PLUS 2\n',
        'tmp/helper.l4': 'DECIDE `the bonus` IS 5\n',
        // Same name as a data/ module: data/ wins.
        'tmp/shade.l4': 'DECIDE `the shade` IS 100\n',
        'tmp/draft.l4':
          'IMPORT prelude\nIMPORT money\nIMPORT helper\nIMPORT shade\n\n#EVAL `the fee` PLUS `the bonus` PLUS `the shade`\n',
      }
      for (const [f, t] of Object.entries(files)) {
        await writeFile(path.join(repo, f), t)
      }
      const lsp = await Jl4Lsp.spawn({
        command: realLsp!,
        root: path.join(repo, 'data'),
        logger: silent,
        // An empty HOME, as in the task: prelude comes from the embedded
        // core libraries.
        env: { PATH: testEnv['PATH'] ?? '', HOME: path.join(dir, 'home') },
      })
      const diag = async (f: string): Promise<string[]> =>
        (await lsp.getDiagnostics(uriForPath(path.join(repo, f)))).map(
          (x) => `${x.severity}: ${x.message}`
        )
      assert.deepEqual(await diag('data/sub/uses.l4'), ['info: 42'])
      assert.deepEqual(await diag('tmp/draft.l4'), ['info: 46'])
      // Edit a module the importers never opened: both re-check.
      const money = path.join(repo, 'data', 'money.l4')
      await writeFile(money, 'DECIDE `the fee` IS 100\n')
      lsp.onDidWrite(uriForPath(money), 'DECIDE `the fee` IS 100\n', false)
      assert.deepEqual(await diag('tmp/draft.l4'), ['info: 106'])
      assert.deepEqual(await diag('data/sub/uses.l4'), ['info: 102'])
      await lsp.dispose()
    } finally {
      await cleanup()
    }
  })
})
