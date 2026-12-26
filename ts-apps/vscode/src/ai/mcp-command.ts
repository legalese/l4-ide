/**
 * How the command of a stdio MCP server is given to the shell. No `vscode`
 * import, so unit tests can load it.
 */
import { programOnPath } from '../server-command.js'

/** Some of what Windows' shell runs itself. */
const SHELL_COMMANDS = /^(call|cd|chdir|for|if|pushd|set)$/i

/** A command for the shell, and the environment to run it in. */
export interface ShellCommand {
  command: string
  env: NodeJS.ProcessEnv
}

/**
 * How to run `command` in the shell. On Windows a program that it names is looked
 * up on the PATH, with the endings in PATHEXT (`npx` is `npx.cmd`), and written as
 * its full path in quotation marks. A path stays as it is written, and so does a
 * `%NAME%`. Programs that the shell looks up itself, as in `cmd /c npx`, are looked
 * up on the PATH too. On other systems the command stays as it is written.
 *
 * @throws if the PATH has no program of that name
 */
export function mcpCommand(
  command: string,
  env: NodeJS.ProcessEnv,
  platform: NodeJS.Platform = process.platform
): ShellCommand {
  if (platform !== 'win32') return { command, env }
  const shellEnv = { ...env, NoDefaultCurrentDirectoryInExePath: '1' }

  const [, word = '', rest = ''] = /^\s*("[^"]*"|\S*)(.*)$/s.exec(command) ?? []
  const name = word.replace(/^"(.*)"$/, '$1')
  if (/[\\/%]/.test(name) || SHELL_COMMANDS.test(name))
    return { command, env: shellEnv }

  const endings = (env.PATHEXT || '.COM;.EXE;.BAT;.CMD')
    .split(';')
    .filter((ending) => ending.trim() !== '')
  const program = programOnPath(name, env.PATH ?? '', platform, endings)
  if (program === undefined) throw new Error(`"${name}" is not on the PATH.`)
  return { command: `"${program}"${rest}`, env: shellEnv }
}
