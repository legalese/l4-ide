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
 * The full path of `program`, the first in the folders that `searchPath` (a PATH)
 * gives in full, or undefined if there is none. On Windows `program` may be
 * written without its ending, one of `endings`.
 */
export function programOnPath(
  program: string,
  searchPath: string,
  platform: NodeJS.Platform = process.platform,
  endings: string[] = ['.exe']
): string | undefined {
  const names = platform === 'win32' ? endings.map((e) => program + e) : []
  if (platform !== 'win32' || path.extname(program) !== '')
    names.unshift(program)
  return searchPath
    .split(path.delimiter)
    .map((folder) => folder.replace(/^"(.*)"$/, '$1'))
    .filter((folder) => path.isAbsolute(folder))
    .map((folder) => path.resolve(folder))
    .flatMap((folder) => names.map((name) => path.join(folder, name)))
    .find(isProgram)
}

function isProgram(file: string): boolean {
  try {
    fs.accessSync(file, fs.constants.X_OK)
  } catch {
    return false
  }
  try {
    return fs.statSync(file).isFile()
  } catch (err) {
    // A program from the Microsoft Store can be started but not read.
    return (err as NodeJS.ErrnoException).code === 'EACCES'
  }
}

/**
 * The language server that the user's setting names, by its path or by the name
 * of a program on `searchPath` (a PATH). Undefined if there is none of that name.
 */
export function serverNamed(
  program: string,
  searchPath: string,
  platform: NodeJS.Platform = process.platform
): ServerCommand | undefined {
  const file = /[\\/]/.test(program)
    ? program
    : programOnPath(program, searchPath, platform)
  return file === undefined ? undefined : serverCommand(file)
}

/**
 * The language server among the folders of `searchPath` (a PATH): `jl4-lsp`,
 * which every way of installing `l4` has put there, or else `l4`, by its full
 * path. An `l4` older than `l4 lsp` came with a `jl4-lsp`, so `jl4-lsp` is looked
 * for first. Undefined if there is neither.
 */
export function serverOnPath(
  searchPath: string,
  platform: NodeJS.Platform = process.platform
): ServerCommand | undefined {
  return (
    serverNamed('jl4-lsp', searchPath, platform) ??
    serverNamed('l4', searchPath, platform)
  )
}
