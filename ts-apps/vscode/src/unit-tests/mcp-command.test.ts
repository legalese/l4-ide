/** How the command of a stdio MCP server is given to the shell. */
import * as assert from 'node:assert/strict'
import * as fs from 'node:fs'
import * as os from 'node:os'
import * as path from 'node:path'
import { after, before, describe, test } from 'node:test'

import { mcpCommand } from '../ai/mcp-command.js'

describe('mcpCommand', () => {
  let folder = ''
  let env: NodeJS.ProcessEnv = {}

  before(() => {
    folder = fs.mkdtempSync(path.join(os.tmpdir(), 'mcp command '))
    env = { PATH: folder, PATHEXT: '.exe;.cmd;' }
    for (const name of [
      'npx',
      'npx.cmd',
      'uvx.exe',
      'docker.exe',
      'docker.cmd',
      'cmd.exe',
      'set.exe',
      'python3.12.exe',
      'old.COM',
    ])
      fs.writeFileSync(path.join(folder, name), '', { mode: 0o755 })
  })
  after(() => fs.rmSync(folder, { recursive: true, force: true }))

  const onWindows = (command: string) => mcpCommand(command, env, 'win32')
  const inFolder = (name: string) => `"${path.join(folder, name)}"`

  test('gives a program its full path and its ending on Windows', () => {
    for (const [command, file] of [
      ['npx', 'npx.cmd'],
      ['npx.cmd', 'npx.cmd'],
      ['"npx"', 'npx.cmd'],
      ['uvx', 'uvx.exe'],
      ['docker', 'docker.exe'],
      ['cmd', 'cmd.exe'],
      ['python3.12', 'python3.12.exe'],
    ] as const)
      assert.equal(onWindows(command).command, inFolder(file), command)
  })

  test('keeps the arguments that are written with the command', () => {
    assert.equal(
      onWindows('npx -y @some/mcp-server "a b" %KEY%').command,
      `${inFolder('npx.cmd')} -y @some/mcp-server "a b" %KEY%`
    )
    assert.equal(
      onWindows('cmd /c npx -y server').command,
      `${inFolder('cmd.exe')} /c npx -y server`
    )
  })

  test('leaves a path as it is written', () => {
    for (const command of [
      'C:\\tools\\server.exe',
      '"C:\\Program Files\\server\\server.exe" --stdio',
      '"C:\\Program',
      '.\\server.cmd',
      '%USERPROFILE%\\bin\\uvx.exe',
      '%ComSpec% /c npx',
      'C:/tools/server.exe',
    ])
      assert.equal(onWindows(command).command, command)
  })

  test("leaves the shell's own commands as they are written", () => {
    for (const command of [
      'set',
      'set KEY=value && npx -y server',
      'CD',
      'if exist .env npx server',
      'call',
    ])
      assert.equal(onWindows(command).command, command)
  })

  test('has the shell look programs up on the PATH on Windows', () => {
    for (const command of [
      'cmd /c npx',
      'set KEY=value && npx',
      '.\\server.cmd',
    ])
      assert.deepEqual(onWindows(command).env, {
        ...env,
        NoDefaultCurrentDirectoryInExePath: '1',
      })
    assert.deepEqual(Object.keys(env), ['PATH', 'PATHEXT'])
  })

  test('says which program is not on the PATH', () => {
    for (const command of ['no-such-server', 'no-such-server --stdio'])
      assert.throws(() => onWindows(command), {
        message: '"no-such-server" is not on the PATH.',
      })
    assert.throws(() => mcpCommand('npx', {}, 'win32'))
  })

  test("knows Windows' usual endings where PATHEXT is not set", () => {
    const { command } = mcpCommand('old', { PATH: folder }, 'win32')
    assert.equal(command, inFolder('old.COM'))
  })

  test('changes nothing on other systems', () => {
    for (const command of [
      'npx',
      'no-such-server',
      'KEY=value',
      '~/bin/server',
    ])
      for (const platform of ['darwin', 'linux'] as const) {
        const start = mcpCommand(command, env, platform)
        assert.equal(start.command, command)
        assert.equal(start.env, env)
      }
  })
})
