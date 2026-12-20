import { describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import {
  BuiltinTools,
  ToolDispatcher,
  downloadSource,
  fixedPermissionPolicy,
  isAddress,
  MAX_DOWNLOAD_BYTES,
} from '../src/index.js'
import {
  FakeL4Language,
  MemoryWorkspace,
  RecordingInteraction,
  ROOT,
  silentLogger,
} from './fakes.js'

interface Request {
  url: string
  headers: Record<string, string>
}

/** A fetch answering from `routes` by URL, recording every request. */
function fakeFetch(routes: Record<string, () => Response>): {
  fetch: typeof fetch
  requests: Request[]
} {
  const requests: Request[] = []
  const fetchImpl = (async (
    input: string | URL | globalThis.Request,
    init?: RequestInit
  ) => {
    const url = String(input)
    requests.push({
      url,
      headers: { ...(init?.headers as Record<string, string>) },
    })
    assert.equal(init?.redirect, 'manual')
    const route = routes[url]
    return route ? route() : new Response('missing', { status: 404 })
  }) as typeof fetch
  return { fetch: fetchImpl, requests }
}

const auth = {
  async getAiAuthHeaders(url: string): Promise<Record<string, string>> {
    return { Authorization: `Bearer for ${new URL(url).hostname}` }
  },
}

function session(
  routes: Record<string, () => Response>,
  files: Record<string, string> = {}
) {
  const ws = new MemoryWorkspace(files)
  const l4 = new FakeL4Language(ws)
  const { fetch, requests } = fakeFetch(routes)
  return { ws, requests, tools: new BuiltinTools(ws, l4, { auth, fetch }) }
}

const RAW =
  'https://raw.githubusercontent.com/legalese/commons/main/sg/child-order.l4'
const DEPLOYED =
  'https://acme.legalese.cloud/deployments/child-order/files/rules/main.l4'

describe('downloadSource', () => {
  test('a Commons page or raw link becomes its raw file', () => {
    for (const url of [
      'https://github.com/legalese/commons/blob/main/sg/child-order.l4',
      'https://github.com/Legalese/Commons/raw/main/sg/child-order.l4',
      `${RAW}#L3`,
    ]) {
      const src = downloadSource(url)
      assert.equal(src.kind, 'fetch')
      if (src.kind !== 'fetch') continue
      assert.match(
        src.url,
        /^https:\/\/raw\.githubusercontent\.com\/legalese\/commons\/main\/sg\/child-order\.l4$/i
      )
      assert.equal(src.credentials, false)
    }
  })

  test('a Commons folder is refused with a hint', () => {
    assert.throws(
      () => downloadSource('https://github.com/legalese/commons/tree/main/sg'),
      /is a folder: copy its files one by one/
    )
  })

  test('credentials go only to subdomains of legalese.cloud', () => {
    const cloud = downloadSource(DEPLOYED)
    assert.deepEqual(cloud, { kind: 'fetch', url: DEPLOYED, credentials: true })
    const site = downloadSource('https://legalese.com/l4/example.l4')
    assert.deepEqual(site, {
      kind: 'fetch',
      url: 'https://legalese.com/l4/example.l4',
      credentials: false,
    })
  })

  test('play.legalese.com links give their program', () => {
    assert.deepEqual(downloadSource('https://play.legalese.com/?id=ab-12'), {
      kind: 'fetch',
      url: 'https://play.legalese.com/session?id=ab-12',
      credentials: false,
      json: true,
    })
    assert.deepEqual(
      downloadSource(
        `https://play.legalese.com/#program=${encodeURIComponent('DECIDE x IS 1')}`
      ),
      { kind: 'text', text: 'DECIDE x IS 1' }
    )
    assert.deepEqual(
      downloadSource(
        `https://play.legalese.com/?program=${encodeURIComponent(encodeURIComponent('§ a'))}`
      ),
      { kind: 'text', text: '§ a' }
    )
    assert.throws(
      () => downloadSource('https://play.legalese.com/'),
      /has no program in it/
    )
  })

  test('a play.legalese.com ?url= link downloads from where it links to, if allowed', () => {
    const commons =
      'https://raw.githubusercontent.com/legalese/commons/main/sg/child-order.l4'
    assert.deepEqual(
      downloadSource(
        `https://play.legalese.com/?url=${encodeURIComponent(commons)}`
      ),
      { kind: 'fetch', url: commons, credentials: false }
    )
    assert.throws(
      () =>
        downloadSource(
          `https://play.legalese.com/?url=${encodeURIComponent('https://example.com/a.l4')}`
        ),
      /can't copy from https:\/\/example\.com\/a\.l4/
    )
  })

  test('other sites and unsafe addresses are refused', () => {
    for (const url of [
      'https://example.com/a.l4',
      'https://legalese.com.example.com/a.l4',
      'https://notlegalese.com/a.l4',
      'https://legalese.cloud/auth/session',
      'http://acme.legalese.cloud/deployments/x/files/a.l4',
      'https://acme.legalese.cloud:8443/a.l4',
      'https://user:pw@acme.legalese.cloud/a.l4',
      'https://github.com/someone/else/blob/main/a.l4',
      'https://raw.githubusercontent.com/someone/commons/main/a.l4',
      'file:///etc/passwd',
    ]) {
      assert.throws(() => downloadSource(url), /can't copy from/, url)
    }
  })

  test('only addresses count as addresses', () => {
    assert.equal(isAddress('https://legalese.com/a.l4'), true)
    assert.equal(isAddress(' file:///a'), true)
    assert.equal(isAddress('rules/a.l4'), false)
    assert.equal(isAddress('C:\\rules\\a.l4'), false)
  })
})

describe('fs__copy_file from an address', () => {
  test('downloads a Commons file into a new file, with no credentials', async () => {
    const { ws, requests, tools } = session({
      [RAW]: () => new Response('DECIDE `the child order` IS 1\n'),
    })
    const out = await tools.copyFile({
      from: 'https://github.com/legalese/commons/blob/main/sg/child-order.l4',
      to: 'rules/child-order.l4',
    })
    assert.match(
      out,
      /^Copied https:\/\/github\.com\/legalese\/commons\/blob\/main\/sg\/child-order\.l4 to rules\/child-order\.l4 \(2 lines\)/
    )
    assert.equal(
      ws.files.get(`${ROOT}/rules/child-order.l4`),
      'DECIDE `the child order` IS 1\n'
    )
    assert.deepEqual(requests, [{ url: RAW, headers: {} }])
  })

  test('sends credentials for a deployment file', async () => {
    const { ws, requests, tools } = session({
      [DEPLOYED]: () => new Response('GIVEN x IS A NUMBER\n'),
    })
    await tools.copyFile({ from: DEPLOYED, to: 'main.l4' })
    assert.equal(ws.files.get(`${ROOT}/main.l4`), 'GIVEN x IS A NUMBER\n')
    assert.deepEqual(requests[0]!.headers, {
      Authorization: 'Bearer for acme.legalese.cloud',
    })
  })

  test('a shared play program is unwrapped from its JSON', async () => {
    const { ws, tools } = session({
      'https://play.legalese.com/session?id=ab-12': () =>
        new Response(JSON.stringify('§ `Shared`\nDECIDE y IS 2\n')),
    })
    await tools.copyFile({
      from: 'https://play.legalese.com/?id=ab-12',
      to: 'shared.l4',
    })
    assert.equal(
      ws.files.get(`${ROOT}/shared.l4`),
      '§ `Shared`\nDECIDE y IS 2\n'
    )
  })

  test('follows a redirect to an allowed address, deciding credentials again', async () => {
    const { ws, requests, tools } = session({
      [DEPLOYED]: () =>
        new Response(null, { status: 302, headers: { location: RAW } }),
      [RAW]: () => new Response('DECIDE z IS 3\n'),
    })
    await tools.copyFile({ from: DEPLOYED, to: 'z.l4' })
    assert.equal(ws.files.get(`${ROOT}/z.l4`), 'DECIDE z IS 3\n')
    assert.deepEqual(
      requests.map((r) => [r.url, Object.keys(r.headers).length]),
      [
        [DEPLOYED, 1],
        [RAW, 0],
      ]
    )
  })

  test('refuses a redirect to another site', async () => {
    const { ws, tools } = session({
      [DEPLOYED]: () =>
        new Response(null, {
          status: 301,
          headers: { location: 'https://example.com/x.l4' },
        }),
    })
    await assert.rejects(
      tools.copyFile({ from: DEPLOYED, to: 'x.l4' }),
      /redirected to https:\/\/example\.com\/x\.l4, which fs__copy_file doesn't download from/
    )
    assert.equal(ws.files.size, 0)
  })

  test('an existing target needs overwrite, checked before downloading', async () => {
    const { ws, requests, tools } = session(
      { [RAW]: () => new Response('new\n') },
      { 'a.l4': 'old\n' }
    )
    await assert.rejects(
      tools.copyFile({ from: RAW, to: 'a.l4' }),
      /File already exists: a\.l4\. Set overwrite to replace it\./
    )
    assert.equal(requests.length, 0)
    const out = await tools.copyFile({ from: RAW, to: 'a.l4', overwrite: true })
    assert.match(out, /replaced the existing file/)
    assert.equal(ws.files.get(`${ROOT}/a.l4`), 'new\n')
  })

  test('deleteSource is refused for an address', async () => {
    const { requests, tools } = session({ [RAW]: () => new Response('x') })
    await assert.rejects(
      tools.copyFile({ from: RAW, to: 'a.l4', deleteSource: true }),
      /deleteSource removes a workspace file/
    )
    assert.equal(requests.length, 0)
  })

  test('reports refusals, missing files, binaries and size', async () => {
    const { ws, tools } = session({
      [DEPLOYED]: () => new Response('no', { status: 401 }),
      [RAW]: () =>
        new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04, 0xff, 0x00])),
      'https://legalese.com/big.l4': () =>
        new Response('x', {
          headers: { 'content-length': String(MAX_DOWNLOAD_BYTES + 1) },
        }),
    })
    await assert.rejects(
      tools.copyFile({ from: DEPLOYED, to: 'a.l4' }),
      /refused \(HTTP 401\): the user isn't signed in to Legalese Cloud here/
    )
    await assert.rejects(
      tools.copyFile({ from: 'https://legalese.com/none.l4', to: 'a.l4' }),
      /was not found \(HTTP 404\)/
    )
    await assert.rejects(
      tools.copyFile({ from: RAW, to: 'a.l4' }),
      /is not a text file/
    )
    await assert.rejects(
      tools.copyFile({ from: 'https://legalese.com/big.l4', to: 'a.l4' }),
      /too large to copy/
    )
    assert.equal(ws.files.size, 0)
  })

  test('runs through the dispatcher as an edit of its target', async () => {
    const ws = new MemoryWorkspace({})
    const { fetch } = fakeFetch({
      [RAW]: () => new Response('DECIDE w IS 4\n'),
    })
    const d = new ToolDispatcher({
      logger: silentLogger,
      tools: new BuiltinTools(ws, new FakeL4Language(ws), { fetch }),
      permissions: fixedPermissionPolicy({ 'fs.edit': 'always' }),
      interaction: new RecordingInteraction(),
    })
    const result = await d.run(
      {
        callId: 'c1',
        name: 'fs__copy_file',
        argsJson: JSON.stringify({ from: RAW, to: 'w.l4' }),
      },
      { conversationId: 'conv', turnId: 'turn' }
    )
    assert.equal(result.ok, true)
    assert.equal(ws.files.get(`${ROOT}/w.l4`), 'DECIDE w IS 4\n')
  })
})
