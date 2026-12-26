/** Which program the extension starts as the language server, and how. */
import assert from 'node:assert/strict'
import * as fs from 'node:fs'
import * as os from 'node:os'
import * as path from 'node:path'
import { describe, test } from 'node:test'

import {
  programOnPath,
  serverCommand,
  serverNamed,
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

/** Calls `act` with a PATH where programs of these names are, and its folders. */
const withFolders = (
  folders: string[][],
  act: (searchPath: string, dirs: string[]) => void
) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'l4-on-path-'))
  try {
    const dirs = folders.map((names, i) => {
      const dir = path.join(root, String(i))
      fs.mkdirSync(dir)
      for (const name of names)
        fs.writeFileSync(path.join(dir, name), '', { mode: 0o755 })
      return dir
    })
    act(dirs.join(path.delimiter), dirs)
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
}

describe('serverOnPath', () => {
  test('takes jl4-lsp before l4, whichever comes first on the PATH', () => {
    withFolders([['l4'], ['jl4-lsp']], (p, dirs) =>
      assert.deepEqual(serverOnPath(p, 'linux'), {
        command: path.join(dirs[1]!, 'jl4-lsp'),
        args: [],
      })
    )
  })

  test('takes l4 where there is no jl4-lsp, the first on the PATH', () => {
    withFolders([[], ['l4'], ['l4']], (p, dirs) =>
      assert.deepEqual(serverOnPath(p, 'linux'), {
        command: path.join(dirs[1]!, 'l4'),
        args: ['lsp'],
      })
    )
  })

  test('takes none where there is neither', () => {
    withFolders([[]], (p) => assert.equal(serverOnPath(p, 'linux'), undefined))
    assert.equal(serverOnPath('', 'linux'), undefined)
  })

  test('looks for .exe files on Windows', () => {
    withFolders([['jl4-lsp.exe', 'l4.exe']], (p, dirs) =>
      assert.deepEqual(serverOnPath(p, 'win32'), {
        command: path.join(dirs[0]!, 'jl4-lsp.exe'),
        args: [],
      })
    )
    withFolders([['jl4-lsp', 'l4.exe']], (p, dirs) =>
      assert.deepEqual(serverOnPath(p, 'win32'), {
        command: path.join(dirs[0]!, 'l4.exe'),
        args: ['lsp'],
      })
    )
  })
})

describe('serverNamed', () => {
  test('looks on the PATH for the name of a program', () => {
    withFolders([['l4.exe', 'my.server.exe', 'my-server', 'l4']], (p, dirs) => {
      const at = (name: string) => path.join(dirs[0]!, name)
      assert.deepEqual(serverNamed('my-server', p, 'linux'), {
        command: at('my-server'),
        args: [],
      })
      for (const name of ['l4', 'l4.exe'])
        assert.deepEqual(serverNamed(name, p, 'win32'), {
          command: at('l4.exe'),
          args: ['lsp'],
        })
      assert.deepEqual(serverNamed('my.server', p, 'win32'), {
        command: at('my.server.exe'),
        args: [],
      })
      assert.equal(serverNamed('jl4-lsp', p, 'linux'), undefined)
    })
  })

  test('takes a path as it is written', () => {
    for (const program of ['/opt/l4/bin/l4', 'C:\\tools\\l4.exe']) {
      assert.deepEqual(serverNamed(program, ''), {
        command: program,
        args: ['lsp'],
      })
    }
  })
})

describe('programOnPath', () => {
  test('gives the full path of a program', () => {
    withFolders([[], [], ['l4'], ['l4']], (_, dirs) => {
      fs.mkdirSync(path.join(dirs[0]!, 'l4'))
      if (process.platform !== 'win32')
        fs.writeFileSync(path.join(dirs[1]!, 'l4'), '', { mode: 0o644 })
      // On Windows this is a full path if the temporary folder is on another drive.
      const relative = path.relative('.', dirs[3]!)
      const searchPath = path.isAbsolute(relative) ? dirs : [relative, ...dirs]
      assert.equal(
        programOnPath('l4', searchPath.join(path.delimiter), 'linux'),
        path.join(dirs[2]!, 'l4')
      )
    })
  })

  test('reads a PATH with quotation marks', () => {
    withFolders([['l4']], (p, dirs) =>
      assert.equal(
        programOnPath('l4', `"${p}"`, 'linux'),
        path.join(dirs[0]!, 'l4')
      )
    )
  })
})
