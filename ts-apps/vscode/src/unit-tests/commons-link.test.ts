import { test, describe } from 'node:test'
import * as assert from 'node:assert/strict'
import * as path from 'node:path'
import {
  PENDING_OPEN_MAX_AGE_MS,
  asCopyRecord,
  chooseEncodingFile,
  displayNameOf,
  formatBytes,
  formatSize,
  isCommonsRemoteUrl,
  isInside,
  parseCommonsLink,
  pendingOpenApplies,
  tildify,
  treeSize,
} from '../commons/commons-link.js'

describe('parseCommonsLink', () => {
  test('takes a law and an encoding', () => {
    assert.deepEqual(
      parseCommonsLink(
        'law=sg/employment-act-1968&encoding=legalese-sonnet-5.5'
      ),
      { law: 'sg/employment-act-1968', encoding: 'legalese-sonnet-5.5' }
    )
    assert.deepEqual(
      parseCommonsLink(
        'law=sg%2Femployment-act-1968&encoding=baseline-2026-10'
      ),
      { law: 'sg/employment-act-1968', encoding: 'baseline-2026-10' }
    )
  })

  test('the encoding is optional', () => {
    assert.deepEqual(parseCommonsLink('law=eu/FinMont-demo'), {
      law: 'eu/FinMont-demo',
    })
    assert.deepEqual(parseCommonsLink('law=sg/x&encoding='), { law: 'sg/x' })
  })

  test('tolerates a leading subjects/ and up to six segments', () => {
    assert.deepEqual(parseCommonsLink('law=subjects/au/wa/some-act'), {
      law: 'au/wa/some-act',
    })
    assert.deepEqual(parseCommonsLink('law=a/b/c/d/e/f'), {
      law: 'a/b/c/d/e/f',
    })
    assert.deepEqual(
      parseCommonsLink('law=sg/x&encoding=legalese-sonnet-5.5-d4iiiC&utm=1'),
      { law: 'sg/x', encoding: 'legalese-sonnet-5.5-d4iiiC' }
    )
  })

  test('refuses anything else', () => {
    for (const q of [
      '',
      'encoding=x',
      'law=',
      'law=/sg/x',
      'law=sg/x/',
      'law=sg//x',
      'law=sg/../x',
      'law=..',
      'law=sg/.hidden',
      'law=sg/-x',
      'law=sg/x y',
      'law=sg/x+y',
      'law=sg\\x',
      'law=a/b/c/d/e/f/g',
      'law=sg/x&encoding=..',
      'law=sg/x&encoding=a/b',
      'law=sg/x&encoding=.git',
      'law=sg/x&law=sg/y',
      'law=sg/x&encoding=a&encoding=b',
      'law=https://evil.example/x',
      'law=sg/x%00',
      'law=subjects/',
    ]) {
      assert.equal(parseCommonsLink(q), undefined, q)
    }
  })
})

describe('isCommonsRemoteUrl', () => {
  test('accepts github.com/legalese/commons over https and ssh', () => {
    for (const url of [
      'https://github.com/legalese/commons.git',
      'https://github.com/legalese/commons',
      'https://github.com/legalese/commons/',
      'https://GitHub.com/Legalese/Commons.git',
      'https://someone@github.com/legalese/commons.git',
      'git@github.com:legalese/commons.git',
      'git@github.com:legalese/commons',
      'ssh://git@github.com/legalese/commons.git',
      'ssh://git@ssh.github.com:443/legalese/commons.git',
      '  https://github.com/legalese/commons.git\n',
    ]) {
      assert.equal(isCommonsRemoteUrl(url), true, url)
    }
  })

  test('refuses other repositories and hosts', () => {
    for (const url of [
      'https://github.com/someone/commons.git',
      'https://github.com/legalese/commons-fork.git',
      'https://github.com/legalese/commons.git.evil',
      'https://github.com/legalese/l4-ide.git',
      'https://gitlab.com/legalese/commons.git',
      'https://github.com.evil.example/legalese/commons.git',
      'https://evil.example/github.com/legalese/commons.git',
      'git@evil.example:legalese/commons.git',
      'file:///tmp/legalese/commons',
      '/home/me/legalese/commons',
      '',
    ]) {
      assert.equal(isCommonsRemoteUrl(url), false, url)
    }
  })
})

describe('formatSize', () => {
  test('files and bytes, rounded', () => {
    assert.equal(formatSize(113, 3_983_539), '113 files, 4 MB')
    assert.equal(formatSize(1, 512), '1 file, 512 bytes')
    assert.equal(formatSize(2, 1), '2 files, 1 byte')
    assert.equal(formatSize(12, 1_460_000), '12 files, 1.5 MB')
    assert.equal(formatSize(1234, 25_400_000), '1,234 files, 25 MB')
  })

  test('units', () => {
    assert.equal(formatBytes(999), '999 bytes')
    assert.equal(formatBytes(1000), '1 KB')
    assert.equal(formatBytes(45_678), '46 KB')
    assert.equal(formatBytes(999_999), '1 MB')
    assert.equal(formatBytes(2_500_000_000), '2.5 GB')
  })

  test('treeSize counts blobs only', () => {
    assert.deepEqual(
      treeSize([
        { type: 'tree' },
        { type: 'blob', size: 10 },
        { type: 'blob', size: 5 },
        { type: 'commit', size: 99 },
        { type: 'blob' },
      ]),
      { files: 3, bytes: 15 }
    )
  })
})

describe('displayNameOf', () => {
  test('the display name, cleaned', () => {
    assert.equal(
      displayNameOf({ display_name: 'Employment Act 1968' }),
      'Employment Act 1968'
    )
    assert.equal(displayNameOf({ display_name: ' A\nB ' }), 'A B')
    assert.equal(displayNameOf({ display_name: '' }), undefined)
    assert.equal(displayNameOf({ display_name: 3 }), undefined)
    assert.equal(displayNameOf(null), undefined)
    assert.equal(displayNameOf({ display_name: 'x'.repeat(500) })!.length, 120)
  })
})

describe('chooseEncodingFile', () => {
  const has =
    (...names: string[]) =>
    (n: string) =>
      names.includes(n)

  test('a seat module that is not a test', () => {
    const manifest = {
      modules: ['ea-core.l4', 'ea-seat.l4'],
      tests: ['ea-cases-seat.l4', 'ea-tests.l4'],
    }
    assert.equal(
      chooseEncodingFile(
        manifest,
        has('ea-core.l4', 'ea-seat.l4', 'ea-cases-seat.l4', 'NOTES.md')
      ),
      'ea-seat.l4'
    )
    // a seat module listed as a test, or named like one, doesn't count
    assert.equal(
      chooseEncodingFile(
        { modules: ['a.l4', 'seat-tests.l4'], cases: ['b-seat.l4'] },
        has('a.l4', 'seat-tests.l4', 'b-seat.l4')
      ),
      'a.l4'
    )
  })

  test('else the first module, else NOTES.md, else the folder', () => {
    assert.equal(
      chooseEncodingFile(
        { modules: ['ea-employee.l4'], cases: ['ea-cases-employee.l4'] },
        has('ea-employee.l4', 'NOTES.md')
      ),
      'ea-employee.l4'
    )
    assert.equal(
      chooseEncodingFile({ modules: ['gone.l4'] }, has('NOTES.md')),
      'NOTES.md'
    )
    assert.equal(chooseEncodingFile(undefined, has('NOTES.md')), 'NOTES.md')
    assert.equal(chooseEncodingFile({ modules: 'x.l4' }, has()), undefined)
    assert.equal(chooseEncodingFile({}, has()), undefined)
  })

  test('ignores names that leave the folder', () => {
    assert.equal(
      chooseEncodingFile(
        { modules: ['../../x-seat.l4', '/etc/passwd', 'ok.l4'] },
        () => true
      ),
      'ok.l4'
    )
  })
})

describe('isInside', () => {
  const root = path.resolve('/work/commons')
  test('the root and what is under it', () => {
    assert.equal(isInside(root, root), true)
    assert.equal(isInside(root, path.join(root, 'subjects/sg/x')), true)
    assert.equal(isInside(root + path.sep, path.join(root, 'a')), true)
  })
  test('not a sibling or anything outside', () => {
    assert.equal(isInside(root, path.resolve('/work/commons-other')), false)
    assert.equal(isInside(root, path.join(root, '..', 'x')), false)
    assert.equal(isInside(root, path.join(root, 'subjects/../../x')), false)
    assert.equal(isInside(root, path.resolve('/work')), false)
  })
})

describe('tildify', () => {
  const home = path.resolve('/home/me')
  test('shows the home folder as ~', () => {
    assert.equal(
      tildify(path.join(home, 'Sites', 'commons'), home),
      `~${path.sep}Sites${path.sep}commons`
    )
    assert.equal(tildify(home, home), '~')
    assert.equal(
      tildify(path.resolve('/home/meet/x'), home),
      path.resolve('/home/meet/x')
    )
    assert.equal(tildify('/x', ''), '/x')
  })
})

describe('remembered state', () => {
  test('asCopyRecord', () => {
    const p = path.resolve('/w/commons')
    assert.deepEqual(asCopyRecord({ path: p, kind: 'git' }), {
      path: p,
      kind: 'git',
    })
    assert.equal(asCopyRecord({ path: 'rel/commons', kind: 'git' }), undefined)
    assert.equal(asCopyRecord({ path: p, kind: 'zip' }), undefined)
    assert.equal(asCopyRecord(undefined), undefined)
  })

  test('pendingOpenApplies', () => {
    const folder = path.resolve('/w/commons')
    const file = path.join(folder, 'subjects/sg/x/encodings/e/a.l4')
    const now = 1_000_000
    const pending = { folder, file, at: now - 1000 }
    assert.equal(pendingOpenApplies(pending, [folder], now), true)
    assert.equal(pendingOpenApplies(pending, [path.resolve('/w')], now), false)
    assert.equal(pendingOpenApplies(pending, [], now), false)
    assert.equal(
      pendingOpenApplies(
        { ...pending, at: now - PENDING_OPEN_MAX_AGE_MS - 1 },
        [folder],
        now
      ),
      false
    )
    assert.equal(
      pendingOpenApplies(
        { ...pending, file: path.resolve('/etc/passwd') },
        [folder],
        now
      ),
      false
    )
  })
})
