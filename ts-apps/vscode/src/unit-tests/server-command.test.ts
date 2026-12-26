/** Which program the extension starts as the language server, and how. */
import assert from 'node:assert/strict'
import * as fs from 'node:fs'
import * as os from 'node:os'
import * as path from 'node:path'
import { describe, test } from 'node:test'

import {
  serverCommand,
  serverOnPath,
  usersServerPath,
} from '../server-command.js'

describe('serverCommand', () => {
  test('starts l4 as `l4 lsp`, wherever it is', () => {
    for (const program of [
      'l4',
      '/ext/bin/darwin-arm64/l4',
      'C:\\ext\\bin\\win32-x64\\l4.exe',
      'C:/tools/L4.EXE',
    ]) {
      assert.deepEqual(serverCommand(program), {
        command: program,
        args: ['lsp'],
      })
    }
  })

  test('starts a jl4-lsp, or a script of any other name, as it is', () => {
    for (const program of [
      'jl4-lsp',
      '/usr/local/bin/jl4-lsp',
      'C:\\tools\\jl4-lsp.exe',
      '/home/me/l4/my-server.sh',
      '/home/me/l4.sh',
    ]) {
      assert.deepEqual(serverCommand(program), { command: program, args: [] })
    }
  })
})

describe('usersServerPath', () => {
  /** The `jl4` settings of someone who set the path to `globalValue`. */
  const settings = (globalValue?: unknown) => ({
    inspect: (key: string) =>
      key === 'serverExecutablePath'
        ? { key: `jl4.${key}`, defaultValue: '', globalValue }
        : undefined,
  })

  test("takes the path in the user's own settings, as it is written", () => {
    for (const program of [
      '/opt/l4/bin/l4',
      'C:\\my tools\\l4.exe',
      'jl4-lsp',
    ]) {
      assert.equal(usersServerPath(settings(program)), program)
    }
  })

  test('takes none where the user has set none, or left it empty', () => {
    for (const unset of [undefined, null, '', '  ']) {
      assert.equal(usersServerPath(settings(unset)), undefined)
    }
    assert.equal(usersServerPath({ inspect: () => undefined }), undefined)
  })
})

describe('serverOnPath', () => {
  const withFolders = (
    folders: string[][],
    act: (searchPath: string) => void
  ) => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'l4-on-path-'))
    try {
      const dirs = folders.map((names, i) => {
        const dir = path.join(root, String(i))
        fs.mkdirSync(dir)
        for (const name of names) fs.writeFileSync(path.join(dir, name), '')
        return dir
      })
      act(dirs.join(path.delimiter))
    } finally {
      fs.rmSync(root, { recursive: true, force: true })
    }
  }
  const jl4Lsp = { command: 'jl4-lsp', args: [] }
  const l4Lsp = { command: 'l4', args: ['lsp'] }

  test('takes jl4-lsp before l4, whichever comes first on the PATH', () => {
    withFolders([['l4'], ['jl4-lsp']], (p) =>
      assert.deepEqual(serverOnPath(p, 'linux'), jl4Lsp)
    )
  })

  test('takes l4 where there is no jl4-lsp, and where there is neither', () => {
    withFolders([['l4']], (p) =>
      assert.deepEqual(serverOnPath(p, 'linux'), l4Lsp)
    )
    withFolders([[]], (p) => assert.deepEqual(serverOnPath(p, 'linux'), l4Lsp))
    assert.deepEqual(serverOnPath('', 'linux'), l4Lsp)
  })

  test('looks for .exe files on Windows', () => {
    withFolders([['jl4-lsp.exe', 'l4.exe']], (p) =>
      assert.deepEqual(serverOnPath(p, 'win32'), jl4Lsp)
    )
    withFolders([['jl4-lsp', 'l4.exe']], (p) =>
      assert.deepEqual(serverOnPath(p, 'win32'), l4Lsp)
    )
  })
})
