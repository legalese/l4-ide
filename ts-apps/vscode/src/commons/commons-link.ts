/**
 * Links that open a law from the Legalese Commons (github.com/legalese/commons):
 *
 *   vscode://legalese.l4-vscode/commons?law=<path under subjects/>&encoding=<folder>
 *
 * Pure helpers (no `vscode`, no I/O) so they can be unit-tested.
 */
import * as path from 'node:path'

/** The URI handler path. */
export const COMMONS_LINK_PATH = '/commons'
export const COMMONS_REPO = 'legalese/commons'
export const COMMONS_REPO_URL = 'https://github.com/legalese/commons.git'
export const COMMONS_BRANCH = 'main'
/** Name of the folder a new clone or download gets. */
export const COMMONS_FOLDER_NAME = 'commons'

export const MAX_LAW_SEGMENTS = 6
const SEGMENT_RE = /^[A-Za-z0-9][A-Za-z0-9._-]*$/

export const BAD_LINK_MESSAGE =
  'This Legalese Commons link is not one this version of the extension can open.'

export interface CommonsLink {
  /** The law's folder under `subjects/`, e.g. `sg/employment-act-1968`. */
  law: string
  /** An encoding folder under the law's `encodings/`. */
  encoding?: string
}

export function isValidSegment(s: string): boolean {
  return SEGMENT_RE.test(s)
}

/** The law and encoding a link's query asks for, or undefined if the
 *  link isn't one we open. */
export function parseCommonsLink(query: string): CommonsLink | undefined {
  const params = new URLSearchParams(query)
  const laws = params.getAll('law')
  const encodings = params.getAll('encoding')
  if (laws.length !== 1 || encodings.length > 1) return undefined
  let law = laws[0]!
  if (law.startsWith('subjects/')) law = law.slice('subjects/'.length)
  const segments = law.split('/')
  if (
    segments.length < 1 ||
    segments.length > MAX_LAW_SEGMENTS ||
    !segments.every(isValidSegment)
  ) {
    return undefined
  }
  const encoding = encodings[0]
  if (encoding === undefined || encoding === '') return { law }
  if (!isValidSegment(encoding)) return undefined
  return { law, encoding }
}

/** The law's path in the repository: `subjects/<law>`. */
export function lawRepoPath(law: string): string {
  return `subjects/${law}`
}

/** Whether a git remote URL points at github.com/legalese/commons
 *  (https or ssh, with or without `.git`). */
export function isCommonsRemoteUrl(url: string): boolean {
  const u = url.trim()
  const repo = String.raw`legalese/commons(?:\.git)?/?$`
  const forms = [
    // https://github.com/legalese/commons(.git), maybe with a user
    String.raw`^(?:https?|git)://(?:[^@/]+@)?(?:www\.)?github\.com(?::\d+)?/`,
    // ssh://git@github.com/legalese/commons.git
    String.raw`^(?:git\+)?ssh://(?:[^@/]+@)?(?:ssh\.)?github\.com(?::\d+)?/`,
    // git@github.com:legalese/commons.git
    String.raw`^(?:[^@/:]+@)?github\.com:/?`,
  ]
  return forms.some((f) => new RegExp(f + repo, 'i').test(u))
}

/** "113 files, 4 MB" */
export function formatSize(files: number, bytes: number): string {
  const count = `${files.toLocaleString('en-US')} ${files === 1 ? 'file' : 'files'}`
  return `${count}, ${formatBytes(bytes)}`
}

export function formatBytes(bytes: number): string {
  if (bytes < 1000) return `${bytes} ${bytes === 1 ? 'byte' : 'bytes'}`
  const units = ['KB', 'MB', 'GB']
  let value = bytes / 1000
  let unit = 0
  while (value >= 999.5 && unit < units.length - 1) {
    value /= 1000
    unit++
  }
  const shown =
    value < 9.95
      ? value.toFixed(1).replace(/\.0$/, '')
      : String(Math.round(value))
  return `${shown} ${units[unit]}`
}

/** Number of files and their total size in a GitHub trees API listing. */
export function treeSize(
  entries: ReadonlyArray<{ type?: unknown; size?: unknown }>
): { files: number; bytes: number } {
  let files = 0
  let bytes = 0
  for (const e of entries) {
    if (e.type !== 'blob') continue
    files++
    if (typeof e.size === 'number' && e.size > 0) bytes += e.size
  }
  return { files, bytes }
}

/** A law's display name from its `subject.json`, if it has a usable one. */
export function displayNameOf(subject: unknown): string | undefined {
  if (!subject || typeof subject !== 'object') return undefined
  const name = (subject as { display_name?: unknown }).display_name
  if (typeof name !== 'string') return undefined
  // eslint-disable-next-line no-control-regex
  const clean = name.replace(/[\u0000-\u001f\u007f]+/g, ' ').trim()
  if (!clean) return undefined
  return clean.length > 120 ? `${clean.slice(0, 119)}…` : clean
}

/**
 * The file to open in an encoding, from its `encoding.json`: a module
 * with `seat` in its name that isn't a test, else the first module, else
 * `NOTES.md`. Undefined means the encoding folder itself. `exists` says
 * whether a name (relative to the encoding folder) is a file there.
 */
export function chooseEncodingFile(
  manifest: unknown,
  exists: (name: string) => boolean
): string | undefined {
  const m =
    manifest && typeof manifest === 'object'
      ? (manifest as Record<string, unknown>)
      : {}
  const names = (v: unknown): string[] =>
    Array.isArray(v)
      ? v.filter(
          (s): s is string =>
            typeof s === 'string' &&
            s !== '' &&
            !path.isAbsolute(s) &&
            !s.split(/[\\/]/).includes('..')
        )
      : []
  const modules = names(m.modules)
  const tests = new Set([...names(m.tests), ...names(m.cases)])
  const isTest = (s: string) =>
    tests.has(s) || /(^|[-_.])(tests?|cases)([-_.]|$)/i.test(path.basename(s))
  const seat = modules.find(
    (s) => /seat/i.test(path.basename(s)) && !isTest(s) && exists(s)
  )
  if (seat) return seat
  const first = modules.find((s) => exists(s))
  if (first) return first
  if (exists('NOTES.md')) return 'NOTES.md'
  return undefined
}

/** Whether `target` is `root` or inside it (both resolved first). */
export function isInside(root: string, target: string): boolean {
  const r = path.resolve(root)
  const t = path.resolve(target)
  if (t === r) return true
  return t.startsWith(r.endsWith(path.sep) ? r : r + path.sep)
}

/** A path with the home folder shown as `~`. */
export function tildify(p: string, home: string): string {
  if (!home) return p
  if (p === home) return '~'
  const h = home.endsWith(path.sep) ? home : home + path.sep
  return p.startsWith(h) ? `~${path.sep}${p.slice(h.length)}` : p
}

/** What the extension remembers about the Commons copy it made or used. */
export interface CommonsCopyRecord {
  path: string
  kind: 'git' | 'download'
}

export function asCopyRecord(v: unknown): CommonsCopyRecord | undefined {
  if (!v || typeof v !== 'object') return undefined
  const r = v as Record<string, unknown>
  if (typeof r.path !== 'string' || !path.isAbsolute(r.path)) return undefined
  if (r.kind !== 'git' && r.kind !== 'download') return undefined
  return { path: r.path, kind: r.kind }
}

/** A file to open once the window showing `folder` starts. */
export interface PendingOpen {
  folder: string
  file: string
  at: number
}

export const PENDING_OPEN_MAX_AGE_MS = 2 * 60 * 1000

export function asPendingOpen(v: unknown): PendingOpen | undefined {
  if (!v || typeof v !== 'object') return undefined
  const r = v as Record<string, unknown>
  if (
    typeof r.folder !== 'string' ||
    typeof r.file !== 'string' ||
    typeof r.at !== 'number'
  ) {
    return undefined
  }
  return { folder: r.folder, file: r.file, at: r.at }
}

/** Whether a pending open is for one of these folders and still fresh. */
export function pendingOpenApplies(
  pending: PendingOpen,
  workspaceFolders: readonly string[],
  now: number
): boolean {
  if (now - pending.at > PENDING_OPEN_MAX_AGE_MS || now < pending.at) {
    return false
  }
  const folder = path.resolve(pending.folder)
  return (
    workspaceFolders.some((f) => path.resolve(f) === folder) &&
    isInside(folder, pending.file)
  )
}
