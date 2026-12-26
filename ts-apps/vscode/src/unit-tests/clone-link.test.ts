import { test, describe, before, after } from 'node:test'
import * as assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import * as fs from 'node:fs'
import * as os from 'node:os'
import * as path from 'node:path'
import { pathToFileURL } from 'node:url'
import {
  CloneCancelled,
  CloneError,
  cloneFolder,
  gitRunner,
  parseCloneLink,
  repoFolderName,
  repoLabel,
  sameRepo,
} from '../clone/clone-link.js'

const COMMONS = 'https://github.com/legalese/commons.git'
const q = (params: Record<string, string>) =>
  new URLSearchParams(params).toString()

describe('parseCloneLink', () => {
  test('takes a url, a branch and a folder', () => {
    assert.deepEqual(
      parseCloneLink(
        q({ url: COMMONS, branch: 'main', folder: 'subjects/sg/act-1968' })
      ),
      { url: COMMONS, branch: 'main', folder: 'subjects/sg/act-1968' }
    )
    assert.deepEqual(parseCloneLink(q({ url: COMMONS })), { url: COMMONS })
  })

  test('takes only https URLs without credentials, query or fragment', () => {
    for (const url of [
      'http://github.com/legalese/commons.git',
      'file:///etc',
      'ext::sh -c touch% /tmp/x',
      'git@github.com:legalese/commons.git',
      'https://user:secret@github.com/legalese/commons.git',
      'https://github.com/legalese/commons.git?x=1',
      'https://github.com/',
      '-uhttps://github.com/legalese/commons.git',
    ]) {
      assert.equal(parseCloneLink(q({ url })), undefined, url)
    }
    assert.equal(parseCloneLink(''), undefined)
  })

  test('refuses folders that could leave the repository', () => {
    for (const folder of [
      '',
      '..',
      'subjects/../..',
      '/etc',
      'subjects//sg',
      '.git',
      'subjects/.git/hooks',
      '-x',
      'a\\b',
      'a/b/c/d/e/f/g/h/i/j/k',
    ]) {
      assert.equal(
        parseCloneLink(q({ url: COMMONS, folder })),
        undefined,
        folder
      )
    }
  })

  test('refuses branches git would read as options or refuse', () => {
    for (const branch of ['', '-x', 'a..b', 'a//b', 'a/', 'x.lock', 'a b']) {
      assert.equal(
        parseCloneLink(q({ url: COMMONS, branch })),
        undefined,
        branch
      )
    }
  })

  test('refuses a repeated parameter', () => {
    assert.equal(
      parseCloneLink(`url=${encodeURIComponent(COMMONS)}&folder=a&folder=b`),
      undefined
    )
  })
})

describe('repository names', () => {
  test('label and folder name', () => {
    assert.equal(repoLabel(COMMONS), 'github.com/legalese/commons')
    assert.equal(repoFolderName(COMMONS), 'commons')
    assert.equal(repoFolderName('https://example.com/a/b/'), 'b')
  })

  test('the same repository over https or ssh, with or without .git', () => {
    for (const other of [
      'https://github.com/legalese/commons',
      'https://github.com/Legalese/Commons.git/',
      'git@github.com:legalese/commons.git',
      'ssh://git@github.com/legalese/commons.git',
    ]) {
      assert.ok(sameRepo(COMMONS, other), other)
    }
    assert.ok(!sameRepo(COMMONS, 'https://github.com/legalese/l4-ide.git'))
    assert.ok(!sameRepo(COMMONS, 'https://gitlab.com/legalese/commons.git'))
    assert.ok(!sameRepo(COMMONS, 'not a url'))
  })
})

const hasGit = (() => {
  try {
    execFileSync('git', ['--version'])
    return true
  } catch {
    return false
  }
})()

describe('cloneFolder', { skip: !hasGit && 'git is not installed' }, () => {
  const git = gitRunner('git')
  let tmp: string
  let source: string
  let url: string
  const log = () => {}
  const commit = (files: Record<string, string>) => {
    for (const [name, text] of Object.entries(files)) {
      fs.mkdirSync(path.dirname(path.join(source, name)), { recursive: true })
      fs.writeFileSync(path.join(source, name), text)
    }
    execFileSync('git', ['add', '.'], { cwd: source })
    execFileSync(
      'git',
      ['-c', 'user.name=Test', '-c', 'user.email=test@example.com'].concat([
        'commit',
        '-qm',
        'files',
      ]),
      { cwd: source }
    )
  }
  const has = (...parts: string[]) => fs.existsSync(path.join(...parts))

  before(() => {
    tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'clone-')))
    source = path.join(tmp, 'source', 'laws')
    fs.mkdirSync(source, { recursive: true })
    execFileSync('git', ['init', '-q'], { cwd: source })
    commit({
      'README.md': 'top',
      'subjects/sg/a/rules.l4': 'a',
      'subjects/sg/b/rules.l4': 'b',
      'subjects/nz/c/rules.l4': 'c',
    })
    url = pathToFileURL(source).href
  })
  after(() => fs.rmSync(tmp, { recursive: true, force: true }))

  test('clones only the folder, then adds the next one to that clone', async () => {
    const parent = path.join(tmp, 'work')
    fs.mkdirSync(parent)
    const clone = await cloneFolder(
      git,
      parent,
      { url, folder: 'subjects/sg/a' },
      log
    )
    assert.equal(clone, path.join(parent, 'laws'))
    assert.ok(has(clone, 'README.md'))
    assert.ok(has(clone, 'subjects/sg/a/rules.l4'))
    assert.ok(!has(clone, 'subjects/sg/b'))
    assert.ok(!has(clone, 'subjects/nz'))

    // The same folder picked again: the folder goes into that clone.
    const again = await cloneFolder(
      git,
      parent,
      { url, folder: 'subjects/nz/c' },
      log
    )
    assert.equal(again, clone)
    assert.ok(has(clone, 'subjects/nz/c/rules.l4'))
    assert.ok(has(clone, 'subjects/sg/a/rules.l4'))

    // The clone itself picked.
    assert.equal(
      await cloneFolder(git, clone, { url, folder: 'subjects/sg/b' }, log),
      clone
    )
    assert.ok(has(clone, 'subjects/sg/b/rules.l4'))
  })

  const yes = async () => true
  const commitIn = (dir: string, files: Record<string, string>) => {
    for (const [name, text] of Object.entries(files)) {
      fs.writeFileSync(path.join(dir, name), text)
    }
    execFileSync(
      'git',
      ['-c', 'user.name=Test', '-c', 'user.email=test@example.com'].concat([
        'commit',
        '-qam',
        'mine',
      ]),
      { cwd: dir }
    )
  }

  test('pulls a folder newer than the clone when the user says yes', async () => {
    const parent = path.join(tmp, 'older')
    fs.mkdirSync(parent)
    const clone = await cloneFolder(
      git,
      parent,
      { url, folder: 'subjects/sg/a' },
      log
    )
    commit({ 'subjects/sg/new/rules.l4': 'new' })

    let asked = 0
    await assert.rejects(
      cloneFolder(git, parent, { url, folder: 'subjects/sg/new' }, log, () => {
        asked++
        return Promise.resolve(false)
      }),
      (err) => err instanceof CloneCancelled
    )
    assert.equal(asked, 1)
    assert.ok(!has(clone, 'subjects/sg/new'))

    assert.equal(
      await cloneFolder(
        git,
        parent,
        { url, folder: 'subjects/sg/new' },
        log,
        yes
      ),
      clone
    )
    assert.ok(has(clone, 'subjects/sg/new/rules.l4'))
    assert.ok(has(clone, 'subjects/sg/a/rules.l4'))
  })

  test('asks nothing for a folder the upstream lacks too', async () => {
    const parent = path.join(tmp, 'nowhere')
    fs.mkdirSync(parent)
    await cloneFolder(git, parent, { url, folder: 'subjects/sg/a' }, log)
    await assert.rejects(
      cloneFolder(git, parent, { url, folder: 'subjects/zz' }, log, () =>
        assert.fail('asked')
      ),
      (err) => err instanceof CloneError && /has no folder/.test(err.message)
    )
  })

  test('does not pull over commits of the clone’s own', async () => {
    const parent = path.join(tmp, 'diverged')
    fs.mkdirSync(parent)
    const clone = await cloneFolder(
      git,
      parent,
      { url, folder: 'subjects/sg/a' },
      log
    )
    commitIn(clone, { 'subjects/sg/a/rules.l4': 'mine' })
    commit({ 'subjects/sg/later/rules.l4': 'later' })
    await assert.rejects(
      cloneFolder(git, parent, { url, folder: 'subjects/sg/later' }, log, () =>
        assert.fail('asked')
      ),
      (err) =>
        err instanceof CloneError && /commits of its own/.test(err.message)
    )
    assert.ok(!has(clone, 'subjects/sg/later'))
  })

  test('does not pull over changes the pull would overwrite', async () => {
    const parent = path.join(tmp, 'edited')
    fs.mkdirSync(parent)
    const clone = await cloneFolder(
      git,
      parent,
      { url, folder: 'subjects/sg/a' },
      log
    )
    fs.writeFileSync(path.join(clone, 'subjects/sg/a/rules.l4'), 'edited')
    commit({
      'subjects/sg/a/rules.l4': 'a2',
      'subjects/sg/newest/rules.l4': 'newest',
    })
    await assert.rejects(
      cloneFolder(git, parent, { url, folder: 'subjects/sg/newest' }, log, yes),
      (err) => err instanceof CloneError && /Commit or stash/.test(err.message)
    )
    assert.equal(
      fs.readFileSync(path.join(clone, 'subjects/sg/a/rules.l4'), 'utf8'),
      'edited'
    )
    assert.ok(!has(clone, 'subjects/sg/newest'))
  })

  test('says so when the repository has no such folder', async () => {
    const parent = path.join(tmp, 'missing')
    fs.mkdirSync(parent)
    await assert.rejects(
      cloneFolder(git, parent, { url, folder: 'subjects/xx' }, log),
      (err) => err instanceof CloneError && /has no folder/.test(err.message)
    )
  })

  test('leaves a folder of the same name that is not a clone alone', async () => {
    const parent = path.join(tmp, 'taken')
    fs.mkdirSync(path.join(parent, 'laws'), { recursive: true })
    fs.writeFileSync(path.join(parent, 'laws', 'mine.txt'), 'mine')
    await assert.rejects(
      cloneFolder(git, parent, { url, folder: 'subjects/sg/a' }, log),
      (err) => err instanceof CloneError && /already/.test(err.message)
    )
    assert.deepEqual(fs.readdirSync(path.join(parent, 'laws')), ['mine.txt'])
  })
})
