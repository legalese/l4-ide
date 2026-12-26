import * as fs from 'node:fs'
import * as path from 'node:path'

/** A program to start as the language server, with its arguments. */
export interface ServerCommand {
  command: string
  args: string[]
}

/**
 * How to start `program` as the language server. `l4` is one when told so
 * (`l4 lsp`). Any other name, such as the `jl4-lsp` of older releases or a
 * wrapper script, is started as it is.
 */
export function serverCommand(program: string): ServerCommand {
  const name = program.split(/[\\/]/).pop() ?? ''
  return { command: program, args: /^l4(\.exe)?$/i.test(name) ? ['lsp'] : [] }
}

/**
 * The program that `jl4.serverExecutablePath` names in the user's own settings,
 * or undefined if it names none. `jl4Settings` is VS Code's configuration of the
 * `jl4` settings. The `globalValue` that it gives is the user's. In a remote
 * window (SSH, WSL, a container) that is the one set for the remote machine.
 */
export function usersServerPath(jl4Settings: {
  inspect(key: string): { globalValue?: unknown } | undefined
}): string | undefined {
  const program = jl4Settings.inspect('serverExecutablePath')?.globalValue
  return typeof program === 'string' && program.trim() !== ''
    ? program
    : undefined
}

/**
 * The language server among the folders of `searchPath` (a PATH): `jl4-lsp`,
 * which every way of installing `l4` has put there, or else `l4`. An `l4` older
 * than `l4 lsp` came with a `jl4-lsp`, so `jl4-lsp` is looked for first.
 */
export function serverOnPath(
  searchPath: string,
  platform: NodeJS.Platform = process.platform
): ServerCommand {
  const suffix = platform === 'win32' ? '.exe' : ''
  const folders = searchPath.split(path.delimiter).filter((f) => f !== '')
  const has = (name: string) =>
    folders.some((folder) => fs.existsSync(path.join(folder, name + suffix)))
  return serverCommand(has('jl4-lsp') ? 'jl4-lsp' : 'l4')
}
