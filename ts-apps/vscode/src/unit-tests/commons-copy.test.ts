import { test, describe, before, after } from 'node:test'
import * as assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import * as fs from 'node:fs'
import * as os from 'node:os'
import * as path from 'node:path'
import { COMMONS_REPO_URL } from '../commons/commons-link.js'
import {
  CommonsError,
  NOT_IN_MAIN_MESSAGE,
  addLawToClone,
  cameLaterMessage,
  canTakeDownload,
  cloneCommons,
  downloadLaw,
  enclosingCommonsClone,
  gitRunner,
  isCommonsClone,
  lawPresent,
  lookupLaw,
  rawUrl,
  resolvesInside,
  treesUrl,
  type Fetch,
} from '../commons/commons-copy.js'

const hasGit = (() => {
  try {
    execFileSync('git', ['--version'], { stdio: 'ignore' })
    return true
  } catch {
    return false
  }
})()

const tmpDirs: string[] = []
function tmp(): string {
  const d = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'commons-')))
  tmpDirs.push(d)
  return d
}
after(() => {
  for (const d of tmpDirs) fs.rmSync(d, { recursive: true, force: true })
})

function write(root: string, rel: string, text = rel): void {
  const p = path.join(root, rel)
  fs.mkdirSync(path.dirname(p), { recursive: true })
  fs.writeFileSync(p, text)
}

describe('resolvesInside', () => {
  test('follows links', async () => {
    const root = tmp()
    const outside = tmp()
    write(root, 'subjects/sg/x/a.l4')
    fs.symlinkSync(outside, path.join(root, 'subjects', 'out'))
    assert.equal(
      await resolvesInside(root, path.join(root, 'subjects/sg/x/a.l4')),
      true
    )
    assert.equal(
      await resolvesInside(root, path.join(root, 'subjects/new/b.l4')),
      true
    )
    assert.equal(
      await resolvesInside(root, path.join(root, 'subjects/out/b.l4')),
      false
    )
    assert.equal(await resolvesInside(root, path.join(root, '../x')), false)
  })
})

describe('Commons clone', { skip: !hasGit && 'git is not installed' }, () => {
  let up: string
  let work: string
  const saved: Record<string, string | undefined> = {}
  const gitEnv: Record<string, string> = {
    GIT_CONFIG_NOSYSTEM: '1',
    GIT_AUTHOR_NAME: 'Test',
    GIT_AUTHOR_EMAIL: 'test@example.com',
    GIT_COMMITTER_NAME: 'Test',
    GIT_COMMITTER_EMAIL: 'test@example.com',
  }
  const sh = (cwd: string, ...args: string[]) =>
    execFileSync('git', args, { cwd, encoding: 'utf8', env: process.env })
  const commitLaw = (law: string) => {
    write(up, `subjects/${law}/subject.json`, '{"display_name":"X"}')
    write(
      up,
      `subjects/${law}/encodings/e1/encoding.json`,
      '{"modules":["a.l4"]}'
    )
    write(up, `subjects/${law}/encodings/e1/a.l4`, '-- a')
    sh(up, 'add', '-A')
    sh(up, 'commit', '-q', '-m', `add ${law}`)
  }

  before(() => {
    up = tmp()
    work = tmp()
    // The clone's https URL is the real one; git is pointed at a local
    // repository instead, and kept away from the user's own config.
    const env = {
      ...gitEnv,
      GIT_CONFIG_GLOBAL: path.join(work, 'gitconfig'),
      GIT_CONFIG_COUNT: '1',
      GIT_CONFIG_KEY_0: `url.file://${up}.insteadOf`,
      GIT_CONFIG_VALUE_0: COMMONS_REPO_URL,
    }
    fs.writeFileSync(env.GIT_CONFIG_GLOBAL, '')
    for (const [k, v] of Object.entries(env)) {
      saved[k] = process.env[k]
      process.env[k] = v
    }
    sh(up, 'init', '-q', '-b', 'main')
    sh(up, 'config', 'uploadpack.allowFilter', 'true')
    sh(up, 'config', 'uploadpack.allowAnySHA1InWant', 'true')
    write(up, 'README.md')
    write(up, 'ENCODING-GUIDE.md')
    sh(up, 'add', '-A')
    sh(up, 'commit', '-q', '-m', 'root')
    commitLaw('sg/a')
    commitLaw('au/wa/b')
  })
  after(() => {
    for (const [k, v] of Object.entries(saved)) {
      if (v === undefined) delete process.env[k]
      else process.env[k] = v
    }
  })

  test('a sparse clone gets one law at a time', async () => {
    const git = gitRunner('git')
    const clone = path.join(work, 'commons')
    await cloneCommons(git, clone)
    assert.equal(await isCommonsClone(git, clone), true)
    assert.ok(fs.existsSync(path.join(clone, 'README.md')))
    assert.equal(await lawPresent(clone, 'sg/a'), false)

    await addLawToClone(git, clone, 'sg/a', 'A')
    assert.equal(await lawPresent(clone, 'sg/a'), true)
    assert.ok(
      fs.existsSync(path.join(clone, 'subjects/sg/a/encodings/e1/a.l4'))
    )
    assert.equal(await lawPresent(clone, 'au/wa/b'), false)

    await addLawToClone(git, clone, 'au/wa/b', 'B')
    assert.equal(await lawPresent(clone, 'au/wa/b'), true)
    assert.equal(await lawPresent(clone, 'sg/a'), true)
  })

  test('a law that came later is fetched onto a clean main', async () => {
    const git = gitRunner('git')
    const clone = path.join(work, 'commons')
    commitLaw('sg/c')
    await addLawToClone(git, clone, 'sg/c', 'C')
    assert.equal(await lawPresent(clone, 'sg/c'), true)
    assert.equal(
      sh(clone, 'rev-parse', 'HEAD').trim(),
      sh(up, 'rev-parse', 'HEAD').trim()
    )
  })

  test('never touches uncommitted work or another branch', async () => {
    const git = gitRunner('git')
    const clone = path.join(work, 'commons')
    commitLaw('sg/d')
    fs.writeFileSync(path.join(clone, 'README.md'), 'my edit')
    await assert.rejects(
      addLawToClone(git, clone, 'sg/d', 'D'),
      (err: unknown) =>
        err instanceof CommonsError && err.message === cameLaterMessage('D')
    )
    assert.equal(
      fs.readFileSync(path.join(clone, 'README.md'), 'utf8'),
      'my edit'
    )
    assert.equal(await lawPresent(clone, 'sg/d'), false)
    sh(clone, 'checkout', '-q', '--', 'README.md')

    sh(clone, 'checkout', '-q', '-b', 'mine')
    await assert.rejects(addLawToClone(git, clone, 'sg/d', 'D'), CommonsError)
    sh(clone, 'checkout', '-q', 'main')
    await addLawToClone(git, clone, 'sg/d', 'D')
    assert.equal(await lawPresent(clone, 'sg/d'), true)
  })

  test('a law that is not in main', async () => {
    const git = gitRunner('git')
    const clone = path.join(work, 'commons')
    await assert.rejects(
      addLawToClone(git, clone, 'sg/nope', 'Nope'),
      (err: unknown) =>
        err instanceof CommonsError && err.message === NOT_IN_MAIN_MESSAGE
    )
  })

  test('what counts as a Commons clone', async () => {
    const git = gitRunner('git')
    const clone = path.join(work, 'commons')
    assert.equal(await isCommonsClone(git, path.join(clone, 'subjects')), false)
    assert.equal(await isCommonsClone(git, work), false)
    assert.equal(await isCommonsClone(git, path.join(work, 'missing')), false)
    assert.equal(
      await enclosingCommonsClone(git, path.join(clone, 'subjects', 'sg')),
      clone
    )
    assert.equal(await enclosingCommonsClone(git, clone), clone)
    assert.equal(await enclosingCommonsClone(git, work), undefined)

    // a fork: origin is the user's, upstream is legalese/commons
    const fork = path.join(work, 'fork')
    fs.mkdirSync(fork)
    sh(fork, 'init', '-q', '-b', 'main')
    sh(fork, 'remote', 'add', 'origin', 'git@github.com:someone/commons.git')
    assert.equal(await isCommonsClone(git, fork), false)
    sh(fork, 'remote', 'add', 'upstream', 'git@github.com:legalese/commons.git')
    assert.equal(await isCommonsClone(git, fork), true)
  })

  test('a clone that is not sparse has the law already', async () => {
    const git = gitRunner('git')
    const full = path.join(work, 'full')
    sh(work, 'clone', '-q', '--', COMMONS_REPO_URL, full)
    await addLawToClone(git, full, 'sg/a', 'A')
    assert.equal(await lawPresent(full, 'sg/a'), true)
    assert.equal(await lawPresent(full, 'au/wa/b'), true)
  })
})

// ── GitHub, faked ─────────────────────────────────────────────────────

const SHA = 'a'.repeat(40)

function fakeGitHub(opts: {
  lawTree?: Record<string, unknown>[] | 404
  failRaw?: string
}): Fetch & { calls: string[] } {
  const calls: string[] = []
  const raw: Record<string, string> = {
    'README.md': 'readme',
    LICENSE: 'licence',
    'subjects/sg/a/subject.json': '{"display_name":"Act A"}',
    'subjects/sg/a/encodings/e1/a.l4': '-- a',
    'subjects/sg/a/encodings/e1/check.sh': '#!/bin/sh',
  }
  const lawTree = opts.lawTree ?? [
    { path: 'subject.json', mode: '100644', type: 'blob', size: 24 },
    { path: 'encodings', mode: '040000', type: 'tree' },
    { path: 'encodings/e1', mode: '040000', type: 'tree' },
    { path: 'encodings/e1/a.l4', mode: '100644', type: 'blob', size: 4 },
    { path: 'encodings/e1/check.sh', mode: '100755', type: 'blob', size: 9 },
    { path: 'encodings/e1/link', mode: '120000', type: 'blob', size: 11 },
    { path: '../escape', mode: '100644', type: 'blob', size: 1 },
  ]
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status })
  const f = (async (input: string | URL | Request) => {
    const url = String(input)
    calls.push(url)
    if (url === 'https://api.github.com/repos/legalese/commons/commits/main') {
      return new Response(SHA)
    }
    for (const ref of ['main', SHA]) {
      if (url === treesUrl(`${ref}:subjects/sg/a`, true)) {
        return lawTree === 404 ? json({}, 404) : json({ tree: lawTree })
      }
      if (url === treesUrl(`${ref}:subjects/sg/nope`, true)) {
        return json({ message: 'Not Found' }, 404)
      }
    }
    if (url === treesUrl(SHA, false)) {
      return json({
        tree: [
          { path: 'README.md', mode: '100644', type: 'blob', size: 6 },
          { path: 'LICENSE', mode: '100644', type: 'blob', size: 7 },
          { path: 'subjects', mode: '040000', type: 'tree' },
        ],
      })
    }
    for (const [p, text] of Object.entries(raw)) {
      if (url === rawUrl(SHA, p) || url === rawUrl('main', p)) {
        if (p === opts.failRaw) return new Response('', { status: 500 })
        return new Response(text)
      }
    }
    return new Response('', { status: 404 })
  }) as Fetch & { calls: string[] }
  f.calls = calls
  return f
}

describe('lookupLaw', () => {
  test('name and size', async () => {
    assert.deepEqual(await lookupLaw('sg/a', fakeGitHub({})), {
      name: 'Act A',
      files: 5,
      bytes: 49,
    })
  })
  test('a law GitHub does not have', async () => {
    assert.deepEqual(await lookupLaw('sg/nope', fakeGitHub({})), {
      missing: true,
    })
  })
  test('nothing when GitHub cannot be reached', async () => {
    const failing = (async () => {
      throw new Error('offline')
    }) as unknown as Fetch
    assert.deepEqual(await lookupLaw('sg/a', failing), {})
  })
})

describe('downloadLaw', () => {
  test('writes the law’s plain files and the root files it lacks', async () => {
    const copy = path.join(tmp(), 'commons')
    assert.equal(await canTakeDownload(copy), true)
    fs.mkdirSync(copy)
    fs.writeFileSync(path.join(copy, 'LICENSE'), 'mine')
    await downloadLaw(copy, 'sg/a', { fetch: fakeGitHub({}) })
    const law = path.join(copy, 'subjects/sg/a')
    assert.equal(
      fs.readFileSync(path.join(law, 'encodings/e1/a.l4'), 'utf8'),
      '-- a'
    )
    assert.equal(fs.existsSync(path.join(law, 'encodings/e1/link')), false)
    assert.equal(fs.existsSync(path.join(copy, 'subjects/sg/escape')), false)
    assert.equal(
      fs.readFileSync(path.join(copy, 'README.md'), 'utf8'),
      'readme'
    )
    assert.equal(fs.readFileSync(path.join(copy, 'LICENSE'), 'utf8'), 'mine')
    if (process.platform !== 'win32') {
      const mode = fs.statSync(path.join(law, 'encodings/e1/check.sh')).mode
      assert.equal(mode & 0o111, 0o111)
    }
    assert.deepEqual(
      fs.readdirSync(copy).filter((n) => n.startsWith('.commons-download-')),
      []
    )
    assert.equal(await canTakeDownload(copy), true)
    // the law is there now; a second download of it is refused
    await assert.rejects(downloadLaw(copy, 'sg/a', { fetch: fakeGitHub({}) }))
  })

  test('a failed file leaves nothing half done', async () => {
    const copy = path.join(tmp(), 'commons')
    await assert.rejects(
      downloadLaw(copy, 'sg/a', {
        fetch: fakeGitHub({ failRaw: 'subjects/sg/a/encodings/e1/a.l4' }),
      })
    )
    assert.equal(await lawPresent(copy, 'sg/a'), false)
    assert.deepEqual(
      fs.readdirSync(copy).filter((n) => n.startsWith('.commons-download-')),
      []
    )
  })

  test('a law that is not in main', async () => {
    const copy = path.join(tmp(), 'commons')
    await assert.rejects(
      downloadLaw(copy, 'sg/a', { fetch: fakeGitHub({ lawTree: 404 }) }),
      (err: unknown) =>
        err instanceof CommonsError && err.message === NOT_IN_MAIN_MESSAGE
    )
  })

  test('a git clone or another folder cannot take a download', async () => {
    const dir = tmp()
    fs.mkdirSync(path.join(dir, '.git'))
    fs.mkdirSync(path.join(dir, 'subjects'))
    assert.equal(await canTakeDownload(dir), false)
    const other = tmp()
    write(other, 'notes.txt')
    assert.equal(await canTakeDownload(other), false)
  })
})
