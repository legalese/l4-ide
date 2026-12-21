/**
 * Clone links:
 *
 *   vscode://legalese.l4-vscode/clone?url=<git repository>[&branch=<name>][&folder=<path>]
 *
 * clone a repository into a folder the user picks, as `git clone
 * [--branch <name>] <url>` does. With `folder`, only that folder of it: a
 * partial clone (`--filter=blob:none --sparse`) that checks out the
 * top-level files and `folder`. A later link to the same repository adds
 * its folder to that clone (`git sparse-checkout add`).
 *
 * No `vscode` import, so it can be unit-tested.
 */
import { execFile } from 'node:child_process'
import * as fs from 'node:fs/promises'
import * as path from 'node:path'
import { promisify } from 'node:util'

export const CLONE_LINK_PATH = '/clone'

export const BAD_CLONE_LINK_MESSAGE =
  'This clone link is not one this version of the extension can open.'

export interface CloneLink {
  /** The repository: an https URL. */
  url: string
  /** `git clone --branch`. */
  branch?: string
  /** A folder of the repository, `a/b/c`: clone only that. */
  folder?: string
}

/** A folder name: no `.`, `..`, `.git` or leading dash. */
const SEGMENT_RE = /^[A-Za-z0-9_][A-Za-z0-9._-]*$/
const MAX_FOLDER_DEPTH = 10
const BRANCH_RE = /^[A-Za-z0-9_][A-Za-z0-9._/-]*$/

/** What a clone link asks for, or undefined if it isn't one. */
export function parseCloneLink(query: string): CloneLink | undefined {
  const params = new URLSearchParams(query)
  const one = (key: string): string | undefined | null => {
    const all = params.getAll(key)
    return all.length > 1 ? null : (all[0] ?? undefined)
  }
  const url = one('url')
  const branch = one('branch')
  const folder = one('folder')
  if (!url || !isHttpsRepo(url) || branch === null || folder === null) {
    return undefined
  }
  if (branch !== undefined && !isBranch(branch)) return undefined
  if (folder !== undefined && !isFolder(folder)) return undefined
  return {
    url,
    ...(branch ? { branch } : {}),
    ...(folder ? { folder } : {}),
  }
}

function isHttpsRepo(url: string): boolean {
  let u: URL
  try {
    u = new URL(url)
  } catch {
    return false
  }
  return (
    u.protocol === 'https:' &&
    !u.username &&
    !u.password &&
    !u.search &&
    !u.hash &&
    u.pathname.replace(/\/+$/, '') !== ''
  )
}

function isBranch(s: string): boolean {
  return (
    s.length <= 255 &&
    BRANCH_RE.test(s) &&
    !s.includes('..') &&
    !s.includes('//') &&
    !s.endsWith('/') &&
    !s.endsWith('.lock')
  )
}

function isFolder(s: string): boolean {
  const segments = s.split('/')
  return (
    segments.length <= MAX_FOLDER_DEPTH &&
    segments.every((x) => SEGMENT_RE.test(x))
  )
}

/** A repository as people name it: `github.com/legalese/commons`. */
export function repoLabel(url: string): string {
  const key = repoKey(url)
  return key ?? url
}

/** The folder `git clone` would make for the repository: `commons`. */
export function repoFolderName(url: string): string {
  const last = (repoKey(url) ?? '').split('/').pop() ?? ''
  return SEGMENT_RE.test(last) ? last : 'repository'
}

/** Whether two remote URLs name the same repository: https or ssh, with
 *  or without `.git`. */
export function sameRepo(a: string, b: string): boolean {
  const ka = repoKey(a)
  return ka !== undefined && ka === repoKey(b)
}

/** `host/path` without `.git`, lower case. */
function repoKey(url: string): string | undefined {
  const s = url.trim()
  // scp-like ssh: git@github.com:legalese/commons.git
  const scp = /^[^@/:]+@([^:/]+):(.+)$/.exec(s)
  let host: string
  let p: string
  if (scp) {
    host = scp[1]!
    p = scp[2]!
  } else {
    try {
      const u = new URL(s)
      host = u.hostname
      p = u.pathname
    } catch {
      return undefined
    }
  }
  const repo = p
    .replace(/^\/+|\/+$/g, '')
    .replace(/\.git$/, '')
    .toLowerCase()
  return repo ? `${host.toLowerCase()}/${repo}` : undefined
}

// ── A folder of a repository ────────────────────────────────────────

/** A failure whose message is meant for the user as is. */
export class CloneError extends Error {
  constructor(message: string) {
    super(message)
    this.name = 'CloneError'
  }
}

/** Run git in `cwd`; its output, trimmed. */
export type Git = (cwd: string, ...args: string[]) => Promise<string>

const exec = promisify(execFile)

export function gitRunner(gitPath: string): Git {
  return async (cwd, ...args) =>
    (
      await exec(gitPath, args, {
        cwd,
        // Fail rather than wait for a password nobody can type.
        env: { ...process.env, GIT_TERMINAL_PROMPT: '0' },
      })
    ).stdout.trim()
}

/**
 * Put `link.folder` of `link.url` in the clone in `parent`, or in
 * `parent/<repository>`, making a partial clone there if there's none.
 * Returns the clone's folder.
 */
export async function cloneFolder(
  git: Git,
  parent: string,
  link: CloneLink & { folder: string },
  log: (line: string) => void
): Promise<string> {
  const name = repoFolderName(link.url)
  const nested = path.join(parent, name)
  let clone = (await isCloneOf(git, parent, link.url))
    ? parent
    : (await isCloneOf(git, nested, link.url))
      ? nested
      : undefined
  const fresh = !clone
  if (!clone) {
    if (await exists(nested)) {
      throw new CloneError(
        `There’s a folder named “${name}” there already. Choose another folder.`
      )
    }
    log(`clone: ${link.url} into ${nested}`)
    await git(
      parent,
      'clone',
      '--filter=blob:none',
      '--sparse',
      ...(link.branch ? ['--branch', link.branch] : []),
      '--',
      link.url,
      name
    )
    clone = nested
  }
  // A clone that isn't sparse has every folder already.
  const sparse = await git(clone, 'config', '--bool', 'core.sparseCheckout')
    .then((v) => v === 'true')
    .catch(() => false)
  if (sparse) {
    log(`clone: adding ${link.folder} to ${clone}`)
    await git(clone, 'sparse-checkout', 'add', link.folder)
  }
  if (!(await exists(path.join(clone, ...link.folder.split('/'))))) {
    throw new CloneError(
      fresh
        ? `${repoLabel(link.url)} has no folder “${link.folder}”.`
        : `“${link.folder}” isn’t in the clone at ${clone}. If it’s new, pull, then open the link again.`
    )
  }
  return clone
}

/** Whether `dir` is the top of a clone of `url`. */
async function isCloneOf(git: Git, dir: string, url: string): Promise<boolean> {
  try {
    const top = await git(dir, 'rev-parse', '--show-toplevel')
    if ((await fs.realpath(top)) !== (await fs.realpath(dir))) return false
    return sameRepo(await git(dir, 'config', '--get', 'remote.origin.url'), url)
  } catch {
    return false
  }
}

async function exists(p: string): Promise<boolean> {
  return fs.stat(p).then(
    () => true,
    () => false
  )
}

/** git's own last line, when git says why it failed. */
export function gitMessage(err: unknown): string {
  const stderr = (err as { stderr?: unknown })?.stderr
  const last =
    typeof stderr === 'string'
      ? stderr.trim().split('\n').filter(Boolean).pop()
      : undefined
  return last ?? (err instanceof Error ? err.message : String(err))
}
