/**
 * The Commons copy on disk: a sparse git clone of legalese/commons that
 * gets one law's folder at a time, or, without git, the law's files
 * downloaded from GitHub. No `vscode` import, so it can be unit-tested.
 */
import { execFile } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import * as fs from 'node:fs/promises'
import * as path from 'node:path'
import {
  COMMONS_BRANCH,
  COMMONS_REPO,
  COMMONS_REPO_URL,
  displayNameOf,
  isCommonsRemoteUrl,
  isInside,
  lawRepoPath,
  treeSize,
} from './commons-link.js'

export const NOT_IN_MAIN_MESSAGE =
  "This law isn't in legalese/commons main any more; it may have moved."

export function cameLaterMessage(name: string): string {
  return `“${name}” came to the Commons after your copy was made. Commit or stash your changes, update main, then open the link again.`
}

export function mainDivergedMessage(name: string): string {
  return `“${name}” came to the Commons after your copy was made, and your main has commits that aren't in legalese/commons main. Update main, then open the link again.`
}

/** An error whose message is meant for the user as is. */
export class CommonsError extends Error {
  constructor(message: string) {
    super(message)
    this.name = 'CommonsError'
  }
}

// ── Files ─────────────────────────────────────────────────────────────

export async function isDirectory(p: string): Promise<boolean> {
  try {
    return (await fs.stat(p)).isDirectory()
  } catch {
    return false
  }
}

export async function pathExists(p: string): Promise<boolean> {
  try {
    await fs.lstat(p)
    return true
  } catch {
    return false
  }
}

/** The law's folder in a copy. */
export function lawFolder(copy: string, law: string): string {
  return path.join(copy, 'subjects', ...law.split('/'))
}

export async function lawPresent(copy: string, law: string): Promise<boolean> {
  return isDirectory(lawFolder(copy, law))
}

/** Whether `target`, with links followed, is inside `root`. A target
 *  that doesn't exist yet is checked through its nearest existing parent. */
export async function resolvesInside(
  root: string,
  target: string
): Promise<boolean> {
  if (!isInside(root, target)) return false
  let realRoot: string
  try {
    realRoot = await fs.realpath(root)
  } catch {
    return false
  }
  let probe = path.resolve(target)
  let rest = ''
  for (;;) {
    try {
      const real = await fs.realpath(probe)
      return isInside(realRoot, path.join(real, rest))
    } catch {
      const parent = path.dirname(probe)
      if (parent === probe) return false
      rest = path.join(path.basename(probe), rest)
      probe = parent
    }
  }
}

async function samePath(a: string, b: string): Promise<boolean> {
  try {
    const [ra, rb] = await Promise.all([fs.realpath(a), fs.realpath(b)])
    const norm = (p: string) =>
      process.platform === 'win32' || process.platform === 'darwin'
        ? path.resolve(p).toLowerCase()
        : path.resolve(p)
    return norm(ra) === norm(rb)
  } catch {
    return false
  }
}

// ── Git ───────────────────────────────────────────────────────────────

export class GitCommandError extends Error {
  constructor(
    readonly args: readonly string[],
    readonly stderr: string
  ) {
    super(`git ${args.join(' ')} failed: ${stderr.trim()}`)
    this.name = 'GitCommandError'
  }
}

export type RunGit = (
  args: string[],
  opts?: { cwd?: string; timeoutMs?: number }
) => Promise<string>

/** Run `git` (no shell, no prompts); resolves with its stdout. */
export function gitRunner(gitPath: string): RunGit {
  const env: NodeJS.ProcessEnv = { ...process.env, GIT_TERMINAL_PROMPT: '0' }
  delete env.GIT_DIR
  delete env.GIT_WORK_TREE
  delete env.GIT_INDEX_FILE
  return (args, opts) =>
    new Promise((resolve, reject) => {
      execFile(
        gitPath,
        args,
        {
          cwd: opts?.cwd,
          env,
          timeout: opts?.timeoutMs ?? 60_000,
          maxBuffer: 16 * 1024 * 1024,
          windowsHide: true,
        },
        (err, stdout, stderr) => {
          if (err) reject(new GitCommandError(args, String(stderr || err)))
          else resolve(String(stdout))
        }
      )
    })
}

const LONG_GIT_MS = 10 * 60_000

/** The name of a remote of `dir` that points at legalese/commons:
 *  `origin`, else `upstream`, else the first. */
export async function commonsRemote(
  git: RunGit,
  dir: string
): Promise<string | undefined> {
  let out: string
  try {
    out = await git([
      '-C',
      dir,
      'config',
      '--get-regexp',
      '^remote\\..*\\.url$',
    ])
  } catch {
    return undefined
  }
  const names: string[] = []
  for (const line of out.split('\n')) {
    const m = /^remote\.(.+)\.url\s+(.*)$/.exec(line.trim())
    if (m && isCommonsRemoteUrl(m[2]!)) names.push(m[1]!)
  }
  return (
    names.find((n) => n === 'origin') ??
    names.find((n) => n === 'upstream') ??
    names[0]
  )
}

/** A git work tree root with a remote that points at legalese/commons. */
export async function isCommonsClone(
  git: RunGit,
  dir: string
): Promise<boolean> {
  if (!(await isDirectory(dir))) return false
  let top: string
  try {
    top = (await git(['-C', dir, 'rev-parse', '--show-toplevel'])).trim()
  } catch {
    return false
  }
  if (!top || !(await samePath(top, dir))) return false
  return (await commonsRemote(git, dir)) !== undefined
}

/** The Commons clone `dir` is, or is inside. */
export async function enclosingCommonsClone(
  git: RunGit,
  dir: string
): Promise<string | undefined> {
  if (!(await isDirectory(dir))) return undefined
  let top: string
  try {
    top = (await git(['-C', dir, 'rev-parse', '--show-toplevel'])).trim()
  } catch {
    return undefined
  }
  if (!top) return undefined
  const root = path.resolve(top)
  return (await isCommonsClone(git, root)) ? root : undefined
}

async function isSparse(git: RunGit, clone: string): Promise<boolean> {
  try {
    const v = await git([
      '-C',
      clone,
      'config',
      '--bool',
      '--get',
      'core.sparseCheckout',
    ])
    return v.trim() === 'true'
  } catch {
    return false
  }
}

/** Whether `rev` has a folder at `repoPath`. */
async function hasFolderAt(
  git: RunGit,
  clone: string,
  rev: string,
  repoPath: string
): Promise<boolean> {
  try {
    const out = await git([
      '-C',
      clone,
      'ls-tree',
      '--full-tree',
      rev,
      '--',
      repoPath,
    ])
    return out
      .split('\n')
      .some(
        (l) => /^040000 tree [0-9a-f]+\t/.test(l) && l.endsWith(`\t${repoPath}`)
      )
  } catch {
    return false
  }
}

/** `git clone --filter=blob:none --sparse` of legalese/commons into
 *  `dest`: full history, only the root files checked out. */
export async function cloneCommons(git: RunGit, dest: string): Promise<void> {
  await git(
    ['clone', '--filter=blob:none', '--sparse', '--', COMMONS_REPO_URL, dest],
    { cwd: path.dirname(dest), timeoutMs: LONG_GIT_MS }
  )
}

/**
 * Check out the law's folder in a Commons clone. A law that came after
 * the clone's HEAD is fetched from main and fast-forwarded to, but only
 * on a clean `main`: the user's work is never touched.
 */
export async function addLawToClone(
  git: RunGit,
  clone: string,
  law: string,
  name: string,
  onStep?: (message: string) => void
): Promise<void> {
  const repoPath = lawRepoPath(law)
  const sparse = await isSparse(git, clone)
  const checkout = async () => {
    // A clone that isn't sparse has every folder already.
    if (!sparse) return
    onStep?.(`Checking out ${repoPath}…`)
    await git(['-C', clone, 'sparse-checkout', 'add', repoPath], {
      timeoutMs: LONG_GIT_MS,
    })
  }
  if (await hasFolderAt(git, clone, 'HEAD', repoPath)) {
    await checkout()
    return
  }
  const remote = await commonsRemote(git, clone)
  if (!remote) throw new CommonsError(NOT_IN_MAIN_MESSAGE)
  onStep?.(`Fetching ${COMMONS_REPO} ${COMMONS_BRANCH}…`)
  await git(['-C', clone, 'fetch', '--', remote, COMMONS_BRANCH], {
    timeoutMs: LONG_GIT_MS,
  })
  if (!(await hasFolderAt(git, clone, 'FETCH_HEAD', repoPath))) {
    throw new CommonsError(NOT_IN_MAIN_MESSAGE)
  }
  const status = await git(['-C', clone, 'status', '--porcelain'])
  let branch = ''
  try {
    branch = (
      await git(['-C', clone, 'symbolic-ref', '--quiet', '--short', 'HEAD'])
    ).trim()
  } catch {
    // detached HEAD
  }
  if (status.trim() !== '' || branch !== COMMONS_BRANCH) {
    throw new CommonsError(cameLaterMessage(name))
  }
  try {
    await git(['-C', clone, 'merge', '--ff-only', 'FETCH_HEAD'], {
      timeoutMs: LONG_GIT_MS,
    })
  } catch {
    throw new CommonsError(mainDivergedMessage(name))
  }
  await checkout()
}

// ── GitHub ────────────────────────────────────────────────────────────

export type Fetch = typeof fetch

const API = `https://api.github.com/repos/${COMMONS_REPO}`
const RAW = `https://raw.githubusercontent.com/${COMMONS_REPO}`
const API_HEADERS = {
  Accept: 'application/vnd.github+json',
  'X-GitHub-Api-Version': '2022-11-28',
  'User-Agent': 'l4-vscode',
}

export const LOOKUP_TIMEOUT_MS = 8_000

const encodePath = (p: string) => p.split('/').map(encodeURIComponent).join('/')

export function treesUrl(treeish: string, recursive: boolean): string {
  return `${API}/git/trees/${encodePath(treeish)}${recursive ? '?recursive=1' : ''}`
}

export function rawUrl(ref: string, repoPath: string): string {
  return `${RAW}/${encodeURIComponent(ref)}/${encodePath(repoPath)}`
}

interface TreeEntry {
  path?: unknown
  mode?: unknown
  type?: unknown
  size?: unknown
}

async function getTree(
  fetchFn: Fetch,
  treeish: string,
  recursive: boolean,
  signal?: AbortSignal
): Promise<{ status: number; tree?: TreeEntry[]; truncated?: boolean }> {
  const res = await fetchFn(treesUrl(treeish, recursive), {
    headers: API_HEADERS,
    signal,
  })
  if (!res.ok) return { status: res.status }
  const body = (await res.json()) as { tree?: unknown; truncated?: unknown }
  const tree = Array.isArray(body.tree) ? (body.tree as TreeEntry[]) : []
  return { status: res.status, tree, truncated: body.truncated === true }
}

export interface LawInfo {
  /** From the law's `subject.json`. */
  name?: string
  files?: number
  bytes?: number
  /** GitHub said main has no such folder. */
  missing?: boolean
}

/** The law's name and size from GitHub, best effort. */
export async function lookupLaw(
  law: string,
  fetchFn: Fetch = fetch,
  timeoutMs = LOOKUP_TIMEOUT_MS
): Promise<LawInfo> {
  const signal = AbortSignal.timeout(timeoutMs)
  const repoPath = lawRepoPath(law)
  const [name, tree] = await Promise.all([
    (async () => {
      const res = await fetchFn(
        rawUrl(COMMONS_BRANCH, `${repoPath}/subject.json`),
        { headers: { 'User-Agent': API_HEADERS['User-Agent'] }, signal }
      )
      return res.ok ? displayNameOf(await res.json()) : undefined
    })().catch(() => undefined),
    getTree(fetchFn, `${COMMONS_BRANCH}:${repoPath}`, true, signal).catch(
      () => undefined
    ),
  ])
  const info: LawInfo = {}
  if (name) info.name = name
  if (tree?.status === 404) info.missing = true
  if (tree?.tree && !tree.truncated) Object.assign(info, treeSize(tree.tree))
  return info
}

async function resolveMain(fetchFn: Fetch): Promise<string> {
  const res = await fetchFn(`${API}/commits/${COMMONS_BRANCH}`, {
    headers: { ...API_HEADERS, Accept: 'application/vnd.github.sha' },
    signal: AbortSignal.timeout(30_000),
  })
  const sha = res.ok ? (await res.text()).trim() : ''
  if (!/^[0-9a-f]{40}$/.test(sha)) {
    throw new Error(
      `couldn't find ${COMMONS_REPO} ${COMMONS_BRANCH} (${res.status})`
    )
  }
  return sha
}

/** The tree entries to write: plain files with a safe relative path. */
function writableBlobs(
  tree: TreeEntry[]
): Array<{ path: string; executable: boolean }> {
  const out: Array<{ path: string; executable: boolean }> = []
  for (const e of tree) {
    if (e.type !== 'blob' || typeof e.path !== 'string') continue
    // Leave out links (120000) and anything else that isn't a plain file.
    if (e.mode !== '100644' && e.mode !== '100755') continue
    const segments = e.path.split('/')
    if (
      segments.some(
        (s) =>
          s === '' ||
          s === '.' ||
          s === '..' ||
          /[\\:]/.test(s) ||
          s.includes('\0')
      )
    ) {
      continue
    }
    out.push({ path: e.path, executable: e.mode === '100755' })
  }
  return out
}

/** Whether `dir` can take a download: missing, empty, or an earlier
 *  download (a `subjects` folder and no `.git`). */
export async function canTakeDownload(dir: string): Promise<boolean> {
  if (!(await pathExists(dir))) return true
  if (!(await isDirectory(dir))) return false
  if (await pathExists(path.join(dir, '.git'))) return false
  if (await isDirectory(path.join(dir, 'subjects'))) return true
  return (await fs.readdir(dir)).length === 0
}

const DOWNLOAD_PARALLEL = 8

/**
 * Without git: download the law's folder, at the commit main points at,
 * into `<copy>/subjects/<law>`, plus the repository's root files the
 * copy doesn't have yet (licence, readme). The law's files go to a
 * temporary folder first and are moved into place once all are there.
 */
export async function downloadLaw(
  copy: string,
  law: string,
  opts: {
    fetch?: Fetch
    onProgress?: (done: number, total: number) => void
  } = {}
): Promise<void> {
  const fetchFn = opts.fetch ?? fetch
  const repoPath = lawRepoPath(law)
  const sha = await resolveMain(fetchFn)
  const [lawTree, rootTree] = await Promise.all([
    getTree(fetchFn, `${sha}:${repoPath}`, true, AbortSignal.timeout(30_000)),
    getTree(fetchFn, sha, false, AbortSignal.timeout(30_000)),
  ])
  if (lawTree.status === 404) throw new CommonsError(NOT_IN_MAIN_MESSAGE)
  if (!lawTree.tree) {
    throw new Error(`GitHub didn't list ${repoPath} (${lawTree.status})`)
  }
  if (lawTree.truncated) {
    throw new Error(`${repoPath} has too many files to download without git`)
  }
  const files = writableBlobs(lawTree.tree)
  const rootFiles = writableBlobs(rootTree.tree ?? []).filter(
    (f) => !f.path.includes('/')
  )

  await fs.mkdir(copy, { recursive: true })
  const dest = lawFolder(copy, law)
  if (!(await resolvesInside(copy, dest))) {
    throw new Error(`${repoPath} would land outside ${copy}`)
  }
  if (await pathExists(dest)) {
    throw new Error(`${dest} is there already`)
  }
  const tmp = path.join(
    copy,
    `.commons-download-${randomBytes(6).toString('hex')}`
  )
  await fs.mkdir(tmp)
  try {
    const fetchFile = async (
      from: string,
      to: string,
      executable: boolean,
      exclusive: boolean
    ) => {
      const res = await fetchFn(rawUrl(sha, from), {
        headers: { 'User-Agent': API_HEADERS['User-Agent'] },
        signal: AbortSignal.timeout(120_000),
      })
      if (!res.ok) throw new Error(`couldn't download ${from} (${res.status})`)
      const bytes = Buffer.from(await res.arrayBuffer())
      await fs.mkdir(path.dirname(to), { recursive: true })
      if (!(await resolvesInside(copy, path.dirname(to)))) {
        throw new Error(`${from} would land outside ${copy}`)
      }
      await fs.writeFile(to, bytes, {
        flag: exclusive ? 'wx' : 'w',
        mode: executable ? 0o755 : 0o644,
      })
    }

    let done = 0
    opts.onProgress?.(done, files.length)
    let next = 0
    // On the first failure the others stop, and all have stopped before
    // the temporary folder is removed.
    let failed: { err: unknown } | undefined
    const worker = async () => {
      while (!failed && next < files.length) {
        const f = files[next++]!
        try {
          await fetchFile(
            `${repoPath}/${f.path}`,
            path.join(tmp, ...f.path.split('/')),
            f.executable,
            false
          )
        } catch (err) {
          failed ??= { err }
          return
        }
        opts.onProgress?.(++done, files.length)
      }
    }
    await Promise.all(
      Array.from({ length: Math.min(DOWNLOAD_PARALLEL, files.length) }, worker)
    )
    if (failed) throw failed.err

    for (const f of rootFiles) {
      const to = path.join(copy, f.path)
      if (await pathExists(to)) continue
      try {
        await fetchFile(f.path, to, f.executable, true)
      } catch {
        // The root files are a courtesy; the law runs without them.
      }
    }

    await fs.mkdir(path.dirname(dest), { recursive: true })
    if (!(await resolvesInside(copy, path.dirname(dest)))) {
      throw new Error(`${repoPath} would land outside ${copy}`)
    }
    await fs.rename(tmp, dest)
  } finally {
    await fs.rm(tmp, { recursive: true, force: true })
  }
}
