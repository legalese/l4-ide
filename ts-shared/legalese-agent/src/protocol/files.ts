/**
 * Files in a session folder.
 *
 *   sessions/<sid>/
 *     session.json                  SessionFile          (Sessions API creates; harness updates)
 *     repo/                         git root: the model's workspace root
 *       data/                       the session files (seed lands here; jl4-lsp --cwd)
 *       tmp/                        the model's scratch space (committed like the rest)
 *         deleted/t-<turnId>/<path> copies of data/ files the agent deleted in a turn
 *       <anything else>             platform metadata files; read-only to the model
 *     attachments/<name>            prompt attachments
 *     incoming/files/<batchId>/<path>  files added mid-session (Sessions API; outside repo/;
 *                                   <path> is repo-relative, under data/)
 *     state/runs/<n>.json           RunRecordFile        (Sessions API `start`; exclusive create)
 *     state/runs/<n>.lease.json     RunLeaseFile         (Sessions API as `starting`, then run n's
 *                                   harness; temp file + rename)
 *     state/runs.seq                latest run number    (Sessions API; the harness ignores it)
 *     state/head.json               HeadFile             (harness; temp file + rename)
 *     state/events/<n>.jsonl        CloudEvent lines     (harness; append)
 *     state/commands.seq            decimal integer      (Sessions API)
 *     state/commands/<n>.json       CloudCommand         (Sessions API; exclusive create)
 *     state/git/main.bundle         bundle of main       (harness)
 *     state/git/incoming/<ulid>.bundle                   (Sessions API; exclusive create;
 *                                   the harness deletes it once merged or refused)
 *     state/init.json, state/stop-requested.json, state/git/local.json
 *                                   Sessions API bookkeeping; the harness ignores them
 *
 * Readers only open known names built from validated parts; they never
 * list directories.
 */
import {
  FILE_NAME_RE,
  OPAQUE_ID_RE,
  ULID_RE,
  epochMs,
  mcpServerConfig,
  opaqueId,
  seedBase,
  sessionId,
  type McpServerConfig,
  type SeedBase,
} from './common.js'
import {
  ProtocolError,
  arr,
  int,
  literal,
  obj,
  optional,
  str,
  type Check,
} from './validate.js'

// ── session.json ──────────────────────────────────────────────────────

/**
 * What `session.json` says about the session's lifecycle. The state the
 * user sees is derived; only `parked` here changes it.
 *
 * - `new`      — written by `POST /sessions`; no harness has run yet
 * - `running`  — a harness runs the session (written by the harness)
 * - `sleeping` — the harness exited after the idle timeout or a stop
 * - `parked`   — the key chain couldn't be renewed; needs a new chain
 */
export type SessionFileStatus = 'new' | 'running' | 'sleeping' | 'parked'

/** Why a session is parked or needs auth (renew errors). */
export type AgentKeyFailure = 'invalid_key' | 'chain_expired' | 'chain_forked'

export const AGENT_KEY_FAILURES: readonly AgentKeyFailure[] = [
  'invalid_key',
  'chain_expired',
  'chain_forked',
]

export interface SessionFile {
  sessionId: string
  /** User id of the owner. */
  ownerUserId: string
  /** Organisation of the owner at creation, when known
   *  (`null` in the file reads as absent). */
  orgId?: string
  title: string
  /** Epoch ms. */
  created: number
  /** Epoch ms of the last command or turn activity. */
  lastActivity: number
  /** AI service conversation id, set once the first turn gets one. The
   *  Sessions API writes `null` until then, which reads as absent. */
  conversationId?: string
  status: SessionFileStatus
  /** Set with `status: 'parked'`. */
  parkedReason?: AgentKeyFailure
  /** The user's HTTP/SSE MCP servers — names and URLs only. */
  mcpServers: McpServerConfig[]
  /** Where the seed came from locally; later files map through
   *  it on any machine. */
  seedBase?: SeedBase
  /** What the session is for, as the client that created it said
   *  (e.g. `debug`, a draft review). A chat has none. */
  kind?: string
  /** Switches for the session's kind, set by that client. */
  options?: SessionOptions
}

export const SESSION_TITLE_MAX = 200

/** A session kind: lower-case letters, digits and hyphens. */
export const SESSION_KIND_RE = /^[a-z][a-z0-9-]{0,31}$/

/** Switches a client sets for a session of its kind: at most 16, each a
 *  boolean or a string of up to 200 characters. */
export type SessionOptions = Record<string, boolean | string>

export const SESSION_OPTION_KEY_RE = /^[a-z][A-Za-z0-9]{0,31}$/
const SESSION_OPTIONS_MAX = 16
const SESSION_OPTION_VALUE_MAX = 200

/** The session's kind, or undefined when it isn't one. The task can
 *  rewrite `session.json`, so a bad value is left out, not an error. */
const sessionKind: Check<string | undefined> = (v) =>
  typeof v === 'string' && SESSION_KIND_RE.test(v) ? v : undefined

/** The session's options, or undefined when they aren't valid. */
function hasControlCharacter(s: string): boolean {
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i)
    if (c < 0x20 || c === 0x7f) return true
  }
  return false
}

const sessionOptions: Check<SessionOptions | undefined> = (v) => {
  if (typeof v !== 'object' || v === null || Array.isArray(v)) return undefined
  const entries = Object.entries(v as Record<string, unknown>)
  if (entries.length > SESSION_OPTIONS_MAX) return undefined
  const out: SessionOptions = {}
  for (const [key, value] of entries) {
    // No underscore in the pattern, so `__proto__` never gets here.
    if (!SESSION_OPTION_KEY_RE.test(key)) return undefined
    if (typeof value === 'boolean') out[key] = value
    else if (
      typeof value === 'string' &&
      value.length <= SESSION_OPTION_VALUE_MAX &&
      !hasControlCharacter(value)
    ) {
      out[key] = value
    } else return undefined
  }
  return Object.keys(out).length > 0 ? out : undefined
}

export const sessionFile: Check<SessionFile> = obj({
  sessionId,
  ownerUserId: str({ min: 1, max: 128 }),
  orgId: optional(str({ min: 1, max: 128 })),
  title: str({ max: SESSION_TITLE_MAX }),
  created: epochMs,
  lastActivity: epochMs,
  conversationId: optional(opaqueId),
  status: literal('new', 'running', 'sleeping', 'parked'),
  parkedReason: optional(
    literal('invalid_key', 'chain_expired', 'chain_forked')
  ),
  seedBase: optional(seedBase),
  kind: optional(sessionKind),
  options: optional(sessionOptions),
  mcpServers: (v, path) => {
    const servers = arr(mcpServerConfig, { max: 32 })(v, path)
    const seen = new Set<string>()
    for (const s of servers) {
      if (seen.has(s.name)) {
        throw new ProtocolError(`duplicate MCP server name ${s.name}`, path)
      }
      seen.add(s.name)
    }
    return servers
  },
})

// ── state/runs/: who runs a session ────────────────────────────

/** A run number: 1, 2, … (as in `runs/<n>.json`, `SESSION_RUN`). */
export const RUN_RE = /^[1-9][0-9]{0,8}$/
export const isRunNumber = (v: unknown): v is number =>
  typeof v === 'number' && Number.isSafeInteger(v) && v >= 1 && v <= 999_999_999

/**
 * `state/runs/<n>.json`: created by the Sessions API's `start` with
 * exclusive create, so one start wins each number; never changed while
 * the session exists. The latest run is the session's only writer.
 */
export interface RunRecordFile {
  run: number
  /** Epoch ms. */
  createdAt: number
}

export type RunLeaseState = 'starting' | 'running' | 'busy' | 'waiting'

/**
 * `state/runs/<n>.lease.json`: written by the Sessions API as `starting`
 * when it creates run n, then by run n's harness every 30 s with 90 s
 * validity (temp file + rename), and expired when that run ends (or
 * when starting the task fails).
 */
export interface RunLeaseFile {
  run: number
  /** Task id (`dev-…` in --dev mode; `sessions-api` while starting). */
  taskId: string
  /** `starting` is written by the Sessions API only. */
  state: RunLeaseState
  /** The running turn, while `busy` or `waiting` (`waiting` = a
   *  pending `ask-user` question). */
  turnId?: string
  /** Epoch ms; the lease is dead after this. */
  expiresAt: number
}

/** How long a started run counts as `starting` before its harness writes. */
export const START_GRACE_MS = 3 * 60 * 1000
/** The harness's lease validity and renewal interval. */
export const LEASE_TTL_MS = 90_000
export const LEASE_RENEW_MS = 30_000
/** `taskId` in a lease the Sessions API writes (a run not yet taken over). */
export const API_LEASE_TASK_ID = 'sessions-api'

const runNumber: Check<number> = int({ min: 1, max: 999_999_999 })

export const runRecordFile: Check<RunRecordFile> = obj({
  run: runNumber,
  createdAt: epochMs,
})

export const runLeaseFile: Check<RunLeaseFile> = obj({
  run: runNumber,
  taskId: str({ min: 1, max: 128, pattern: /^[A-Za-z0-9_.:/-]+$/ }),
  state: literal('starting', 'running', 'busy', 'waiting'),
  turnId: optional(opaqueId),
  expiresAt: epochMs,
})

export function isLeaseLive(lease: RunLeaseFile, now = Date.now()): boolean {
  return lease.expiresAt > now
}

// ── state/head.json and events ────────────────────────────────────────

/** The harness starts a new event segment past this size. */
export const EVENT_SEGMENT_MAX_BYTES = 1024 * 1024

/** Event segments are `state/events/<n>.jsonl`, numbered from 1. */
export const FIRST_EVENT_SEGMENT = 1

/** Where the event log ends: segment `n` has `length` bytes. Absent
 *  until the harness writes its first event. */
export interface HeadFile {
  segment: number
  length: number
}

export const headFile: Check<HeadFile> = obj({
  segment: int({ min: FIRST_EVENT_SEGMENT, max: 1_000_000 }),
  length: int({ min: 0, max: 64 * 1024 * 1024 }),
})

/**
 * An event cursor, `<segment>:<byteOffset>`. `0` (segment 0,
 * before the first segment) reads from the start: `GET /events?s=<sid>:0`.
 */
export interface EventCursor {
  segment: number
  offset: number
}

export const CURSOR_START: EventCursor = { segment: 0, offset: 0 }

export function formatCursor(c: EventCursor): string {
  return c.segment === 0 && c.offset === 0 ? '0' : `${c.segment}:${c.offset}`
}

/** Parse a cursor; `null` when malformed. */
export function parseCursor(text: string): EventCursor | null {
  const m = /^(\d{1,7})(?::(\d{1,9}))?$/.exec(text)
  if (!m) return null
  return {
    segment: Number(m[1]),
    offset: m[2] === undefined ? 0 : Number(m[2]),
  }
}

// ── state/commands.seq ────────────────────────────────────────────────

/** `commands.seq` holds the highest command number issued, as a
 *  decimal integer and a newline. Commands are numbered from 1. */
export function formatCommandSeq(n: number): string {
  if (!Number.isSafeInteger(n) || n < 0) throw new Error('invalid sequence')
  return `${n}\n`
}

/** Parse `commands.seq`; `null` when malformed. A missing file means 0. */
export function parseCommandSeq(text: string): number | null {
  const m = /^\s*(\d{1,12})\s*$/.exec(text)
  return m ? Number(m[1]) : null
}

// ── Paths ─────────────────────────────────────────────────────────────

const BUNDLE_NAME_RE = new RegExp(`^${ULID_RE.source.slice(1, -1)}\\.bundle$`)

export function isIncomingBundleName(name: unknown): name is string {
  return typeof name === 'string' && BUNDLE_NAME_RE.test(name)
}

function nonNegInt(n: number, what: string): number {
  if (!Number.isSafeInteger(n) || n < 0) throw new Error(`invalid ${what}`)
  return n
}

function runNum(n: number): number {
  if (!isRunNumber(n)) throw new Error('invalid run number')
  return n
}

/**
 * Paths of a session's files, relative to the user's folder (the
 * access-point root, `/workspace` in the task). Every part is validated,
 * so the result never escapes `sessions/<sid>/`.
 */
// ── Repository layout ────────────────────────────────────────────────

/** Directories at the root of `repo/`, relative to it (the model's
 *  workspace root). */
export const REPO_DATA_DIR = 'data'
export const REPO_TMP_DIR = 'tmp'
export const REPO_DELETED_DIR = 'tmp/deleted'

/** Repo-root directories the model may write in. Everything else at the
 *  repo root (files or directories) is platform metadata, read-only to
 *  the model. */
export const MODEL_WRITABLE_REPO_DIRS: readonly string[] = [
  REPO_DATA_DIR,
  REPO_TMP_DIR,
]

/** Validate a relative path (`/`-separated, no `.`/`..`/empty parts). */
function relativePath(p: string, what: string): string {
  const parts = p.split('/')
  if (
    p.length === 0 ||
    p.length > 4096 ||
    p.includes('\0') ||
    parts.some((x) => x === '' || x === '.' || x === '..')
  ) {
    throw new Error(`invalid ${what}`)
  }
  return p
}

/** Where a deleted `data/` file is copied, relative to `repo/`:
 *  `tmp/deleted/t-<turnId>/<path under data/>`. */
export function deletedCopyPath(turnId: string, pathUnderData: string): string {
  if (!OPAQUE_ID_RE.test(turnId)) throw new Error('invalid turn id')
  return `${REPO_DELETED_DIR}/t-${turnId}/${relativePath(pathUnderData, 'path under data/')}`
}

/**
 * May the model write at `pathInRepo` (relative to `repo/`, `/`-separated,
 * optional leading `./`)? True only for paths strictly inside `data/` or
 * `tmp/`; false for the directories themselves, anything else at the repo
 * root, absolute paths and paths with `.`/`..`/empty segments.
 */
export function isModelWritableRepoPath(pathInRepo: string): boolean {
  const parts = pathInRepo.replace(/^(?:\.\/)+/, '').split('/')
  if (parts.length < 2) return false
  if (
    parts.some((x) => x === '' || x === '.' || x === '..' || x.includes('\0'))
  ) {
    return false
  }
  return MODEL_WRITABLE_REPO_DIRS.includes(parts[0]!)
}

/** Validated repo-relative path (`/`-separated, no `.`/`..`/empty
 *  segments, each ≤ 255 chars, ≤ 1024 total). Throws. */
export function repoRelativePath(p: string, what = 'path'): string {
  const parts = p.split('/')
  if (
    p.length === 0 ||
    p.length > 1024 ||
    parts.some(
      (x) =>
        x === '' ||
        x === '.' ||
        x === '..' ||
        x.length > 255 ||
        /[\0\r\n\\]/.test(x)
    )
  ) {
    throw new Error(`invalid ${what}`)
  }
  return p
}

/** Is `p` a valid repo-relative path strictly inside `data/` (e.g.
 *  `data/rules/tax.l4`)? Files added mid-session must be. */
export function isRepoDataPath(p: unknown): p is string {
  if (typeof p !== 'string') return false
  try {
    repoRelativePath(p)
  } catch {
    return false
  }
  const parts = p.split('/')
  return parts.length >= 2 && parts[0] === REPO_DATA_DIR
}

export function sessionPaths(sid: string): {
  dir: string
  sessionJson: string
  /** Git root and the model's workspace root. */
  repo: string
  /** `repo/data/`: the session files (seed target, jl4-lsp `--cwd`). */
  repoData: string
  /** `repo/tmp/`: the model's scratch space. */
  repoTmp: string
  /** `repo/tmp/deleted/`: copies of deleted `data/` files. */
  repoDeleted: string
  /** `repo/tmp/deleted/t-<turnId>/<path under data/>`. */
  deletedCopy: (turnId: string, pathUnderData: string) => string
  attachments: string
  attachment: (name: string) => string
  state: string
  /** `state/runs/`, and run n's record and lease in it. */
  runs: string
  runRecord: (n: number) => string
  runLease: (n: number) => string
  /** `state/runs.seq`: the Sessions API's latest-run pointer. */
  runsSeq: string
  head: string
  eventSegment: (n: number) => string
  commandSeq: string
  command: (n: number) => string
  mainBundle: string
  /** Sessions API-owned bookkeeping; the harness ignores these. */
  initMarker: string
  stopRequested: string
  gitLocal: string
  incomingBundle: (name: string) => string
  /** `incoming/files/`: API-owned staging for files added mid-session
   *  (outside `repo/`). */
  incomingFiles: string
  /** `incoming/files/<batchId>/` */
  incomingFilesBatch: (batchId: string) => string
  /** `incoming/files/<batchId>/<path>`, `path` repo-relative under `data/`. */
  incomingFile: (batchId: string, path: string) => string
} {
  if (!ULID_RE.test(sid)) throw new Error('invalid session id')
  const dir = `sessions/${sid}`
  const state = `${dir}/state`
  return {
    dir,
    sessionJson: `${dir}/session.json`,
    repo: `${dir}/repo`,
    repoData: `${dir}/repo/${REPO_DATA_DIR}`,
    repoTmp: `${dir}/repo/${REPO_TMP_DIR}`,
    repoDeleted: `${dir}/repo/${REPO_DELETED_DIR}`,
    deletedCopy: (turnId, pathUnderData) =>
      `${dir}/repo/${deletedCopyPath(turnId, pathUnderData)}`,
    attachments: `${dir}/attachments`,
    attachment: (name) => {
      if (!FILE_NAME_RE.test(name)) {
        throw new Error('invalid attachment name')
      }
      return `${dir}/attachments/${name}`
    },
    state,
    runs: `${state}/runs`,
    runRecord: (n) => `${state}/runs/${runNum(n)}.json`,
    runLease: (n) => `${state}/runs/${runNum(n)}.lease.json`,
    runsSeq: `${state}/runs.seq`,
    head: `${state}/head.json`,
    eventSegment: (n) => `${state}/events/${nonNegInt(n, 'segment')}.jsonl`,
    commandSeq: `${state}/commands.seq`,
    command: (n) => `${state}/commands/${nonNegInt(n, 'command number')}.json`,
    mainBundle: `${state}/git/main.bundle`,
    initMarker: `${state}/init.json`,
    stopRequested: `${state}/stop-requested.json`,
    gitLocal: `${state}/git/local.json`,
    incomingFiles: `${dir}/incoming/files`,
    incomingFilesBatch: (batchId) => {
      if (!ULID_RE.test(batchId)) throw new Error('invalid batch id')
      return `${dir}/incoming/files/${batchId}`
    },
    incomingFile: (batchId, path) => {
      if (!ULID_RE.test(batchId)) throw new Error('invalid batch id')
      if (!isRepoDataPath(path)) throw new Error('invalid path under data/')
      return `${dir}/incoming/files/${batchId}/${path}`
    },
    incomingBundle: (name) => {
      if (!isIncomingBundleName(name)) throw new Error('invalid bundle name')
      return `${state}/git/incoming/${name}`
    },
  }
}

/** Parse `session.json` text (throws {@link ProtocolError}). */
export function parseSessionFile(text: string): SessionFile {
  return sessionFile(parseJsonText(text), 'session.json')
}

/** `runs/<n>.json` for run `n` (throws {@link ProtocolError}, also when
 *  it names another run). */
export function parseRunRecordFile(text: string, n: number): RunRecordFile {
  const r = runRecordFile(parseJsonText(text), `runs/${n}.json`)
  if (r.run !== n)
    throw new ProtocolError(`run ${r.run}, not ${n}`, `runs/${n}.json`)
  return r
}

/** `runs/<n>.lease.json` for run `n` (throws {@link ProtocolError}, also
 *  when it names another run). */
export function parseRunLeaseFile(text: string, n: number): RunLeaseFile {
  const l = runLeaseFile(parseJsonText(text), `runs/${n}.lease.json`)
  if (l.run !== n) {
    throw new ProtocolError(`run ${l.run}, not ${n}`, `runs/${n}.lease.json`)
  }
  return l
}

export function parseHeadFile(text: string): HeadFile {
  return headFile(parseJsonText(text), 'head.json')
}

export function parseJsonText(text: string): unknown {
  try {
    return JSON.parse(text) as unknown
  } catch {
    throw new ProtocolError('not valid JSON', '')
  }
}
