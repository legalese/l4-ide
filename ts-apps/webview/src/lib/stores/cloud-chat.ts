/**
 * Cloud-conversation logic of the AI chat store, kept
 * free of Svelte runes so it can be unit-tested: history merging,
 * cloud-only events, adopting turns this webview didn't start, and
 * which turns offer a rollback.
 *
 * Functions mutate the conversation objects they're given; the store
 * passes its `$state` proxies, so the UI updates.
 */
import {
  isLiveCloudState,
  type AiCloudEventPayload,
  type AiCloudSessionState,
  type AiCloudSessionSummary,
  type AiConversationSummary,
} from 'jl4-client-rpc'

/** Cloud state of a conversation shown in the chat. */
export interface CloudConversationInfo {
  /** '' until "Run in cloud" has created the session. */
  sessionId: string
  state: AiCloudSessionState | 'gone'
  /** Start progress of "Run in cloud", or files being added before a
   *  later prompt; null otherwise. */
  progress: 'uploading' | 'starting' | 'adding-files' | null
  /** With `progress: 'adding-files'`: how many. */
  addingFiles: number
  /** `turns.length` when each `local-merged` arrived: local changes
   *  merged after turn N sit at indices greater than N. */
  localMergesAt: number[]
  /** A `git-committed` event was seen (live or replayed): the session
   *  has files to clone. */
  committed: boolean
  /** MCP servers passed at the start (their tools run without
   *  approval in the cloud); chips on the first prompt. */
  mcpServers: string[]
  /** Those that need a sign-in in this window first (amber chips). */
  mcpSignIn: string[]
  /** The one whose sign-in runs. */
  mcpSigningIn: string | null
  /** An opened session whose log is still being replayed: its state
   *  isn't known yet (replayed states are the log's, not the
   *  session's). */
  loading: boolean
}

/** An MCP server's chip on a cloud session's first prompt. */
export interface CloudToolChip {
  name: string
  /** It needs a sign-in in this window: amber, and a click signs in. */
  needsSignIn: boolean
  signingIn: boolean
}

/** The chips for a conversation's MCP servers. */
export function cloudToolChips(
  info: CloudConversationInfo | undefined
): CloudToolChip[] {
  return (info?.mcpServers ?? []).map((name) => ({
    name,
    needsSignIn: info!.mcpSignIn.includes(name),
    signingIn: info!.mcpSigningIn === name,
  }))
}

/** The part of a rendered turn this module reads and writes. */
export interface CloudTurn {
  id: string
  role: 'user' | 'assistant'
  content: string
  turnId?: string
  streaming?: boolean
  blocks?: unknown[]
  chips?: Array<{ kind: string; name: string; path?: string }>
  /** User turns: the turn id the prompt was sent as. */
  cloudTurnId?: string
  /** Assistant turns: the commit the harness made for this turn. */
  cloudCommit?: { sha: string; parent: string }
  /** Assistant turns: its file changes were rolled back. */
  rolledBack?: boolean
  /** User turns: files added to the session for this prompt. */
  filesAdded?: string[]
}

export interface CloudConversation {
  turns: CloudTurn[]
  streaming: boolean
  activeTurnId: string | null
  cloud?: CloudConversationInfo
}

export function newCloudInfo(
  sessionId: string,
  state: CloudConversationInfo['state'] = 'sleeping'
): CloudConversationInfo {
  return {
    sessionId,
    state,
    progress: null,
    addingFiles: 0,
    localMergesAt: [],
    mcpServers: [],
    mcpSignIn: [],
    mcpSigningIn: null,
    committed: false,
    loading: false,
  }
}

// ── History ───────────────────────────────────────────────────

export type HistoryEntry =
  | {
      kind: 'local'
      id: string
      title: string
      lastActivity: number
      archived: boolean
      deploymentId?: string
    }
  | {
      kind: 'cloud'
      /** `cloud:<sessionId>` */
      id: string
      sessionId: string
      title: string
      lastActivity: number
      archived: boolean
      state: AiCloudSessionState
    }

/** Local and cloud conversations, most recently active first. */
export function mergeHistory(
  local: AiConversationSummary[],
  cloud: AiCloudSessionSummary[]
): HistoryEntry[] {
  const entries: HistoryEntry[] = [
    ...local.map(
      (c): HistoryEntry => ({
        kind: 'local',
        id: c.id,
        title: c.title,
        lastActivity: Date.parse(c.lastActiveAt) || 0,
        archived: !!c.archivedAt,
        ...(c.deploymentId ? { deploymentId: c.deploymentId } : {}),
      })
    ),
    ...cloud.map(
      (s): HistoryEntry => ({
        kind: 'cloud',
        id: `cloud:${s.sessionId}`,
        sessionId: s.sessionId,
        title: s.title || 'Cloud session',
        lastActivity: s.lastActivity,
        archived: !!s.archived,
        state: s.state,
      })
    ),
  ]
  return entries.sort((a, b) => b.lastActivity - a.lastActivity)
}

/** A conversation that runs: a turn in progress or waiting for the user,
 *  or a cloud session whose compute is up. It can be neither archived
 *  nor deleted from the history. */
export function isRunningEntry(
  item: HistoryEntry,
  streaming: ReadonlySet<string>,
  waiting: ReadonlySet<string>
): boolean {
  return (
    streaming.has(item.id) ||
    waiting.has(item.id) ||
    (item.kind === 'cloud' && isLiveCloudState(item.state))
  )
}

const monthLabel = new Intl.DateTimeFormat('en', {
  month: 'long',
  year: 'numeric',
})

/** Today, Yesterday, Earlier this week, This month (the calendar month),
 *  then one group per month: "September 2026". */
export function historyGroupLabel(ms: number, now: Date = new Date()): string {
  const d = new Date(ms)
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate())
  const yesterday = new Date(today.getTime() - 86_400_000)
  if (d >= today) return 'Today'
  if (d >= yesterday) return 'Yesterday'
  if (now.getTime() - d.getTime() < 7 * 86_400_000) return 'Earlier this week'
  if (d >= new Date(now.getFullYear(), now.getMonth(), 1)) return 'This month'
  return monthLabel.format(d)
}

/** Rows under their group labels, in the order given. */
export function groupHistory(
  items: HistoryEntry[],
  now: Date = new Date()
): Array<[string, HistoryEntry[]]> {
  const groups = new Map<string, HistoryEntry[]>()
  for (const item of items) {
    const key = historyGroupLabel(item.lastActivity, now)
    let bucket = groups.get(key)
    if (!bucket) {
      bucket = []
      groups.set(key, bucket)
    }
    bucket.push(item)
  }
  return [...groups.entries()]
}

const dayMonth = new Intl.DateTimeFormat('en-GB', {
  day: 'numeric',
  month: 'short',
})

/** A history row's age: "just now", "5m ago", "3h ago", "2d ago", then
 *  the day and month ("26 Sept"). No year: the group heading above an
 *  older row names it ("September 2026"). */
export function relativeTime(ms: number, now: number = Date.now()): string {
  const diff = Math.floor((now - ms) / 1000)
  if (diff < 60) return 'just now'
  if (diff < 3600) return `${Math.floor(diff / 60)}m ago`
  if (diff < 86_400) return `${Math.floor(diff / 3600)}h ago`
  if (diff < 604_800) return `${Math.floor(diff / 86_400)}d ago`
  return dayMonth.format(ms)
}

// ── Turns this webview didn't start ───────────────────────────────────

function newId(prefix: string): string {
  return `${prefix}:${Date.now()}:${Math.random().toString(36).slice(2, 8)}`
}

/**
 * Make sure a streaming assistant bubble exists for `turnId` (a turn
 * started elsewhere: another window, a replay, the cloud harness).
 * Returns true when one was added.
 */
export function adoptTurn(conv: CloudConversation, turnId: string): boolean {
  if (conv.turns.some((t) => t.role === 'assistant' && t.turnId === turnId)) {
    return false
  }
  for (const t of conv.turns) {
    if (t.role === 'assistant') t.streaming = false
  }
  conv.turns.push({
    id: newId('asst'),
    turnId,
    role: 'assistant',
    content: '',
    streaming: true,
    blocks: [],
  })
  conv.streaming = true
  conv.activeTurnId = turnId
  return true
}

/** The assistant turn of cloud turn `turnId`. */
function assistantOf(
  conv: CloudConversation,
  turnId: string
): CloudTurn | undefined {
  return conv.turns.find((t) => t.role === 'assistant' && t.turnId === turnId)
}

/**
 * Apply a cloud-only event to a conversation. Returns a question to
 * surface for `ask-user`.
 */
export function applyCloudEvent(
  conv: CloudConversation,
  event: AiCloudEventPayload
): { question?: { callId: string; question: string; choices?: string[] } } {
  const info = (conv.cloud ??= newCloudInfo(''))
  switch (event.type) {
    case 'user-message': {
      // Prompts this webview sent carry their turn id already (a
      // message and any injects into the same turn share it).
      const sameTurn = conv.turns.filter(
        (t) => t.role === 'user' && t.cloudTurnId === event.turnId
      )
      if (sameTurn.some((t) => t.content === event.text)) return {}
      // A turn can have more than one prompt (one sent while it ran):
      // each needs its own id, as the list is keyed on it.
      let id = `user:${event.turnId}`
      for (let n = 1; conv.turns.some((t) => t.id === id); n++) {
        id = `user:${event.turnId}:${n}`
      }
      const user: CloudTurn = {
        id,
        role: 'user',
        content: event.text,
        cloudTurnId: event.turnId,
        ...(event.attachments.length > 0
          ? {
              chips: event.attachments.map((a) => ({
                kind: a.contentType === 'application/pdf' ? 'pdf' : 'image',
                name: a.name,
              })),
            }
          : {}),
      }
      // The turn's first prompt goes before its reply, which may be
      // there already (chat and cloud events can arrive out of order).
      const at =
        sameTurn.length === 0
          ? conv.turns.findIndex(
              (t) => t.role === 'assistant' && t.turnId === event.turnId
            )
          : -1
      if (at >= 0) conv.turns.splice(at, 0, user)
      else conv.turns.push(user)
      return {}
    }
    case 'ask-user':
      return {
        question: {
          callId: event.callId,
          question: event.question,
          ...(event.choices ? { choices: event.choices } : {}),
        },
      }
    case 'session-state':
      info.state = event.state
      if (event.state === 'running' || event.state === 'busy') {
        info.progress = null
      }
      return {}
    case 'git-committed': {
      info.committed = true
      const turn = assistantOf(conv, event.turnId)
      if (turn) turn.cloudCommit = { sha: event.sha, parent: event.parent }
      return {}
    }
    case 'rolled-back': {
      // Restoring to before turn N undoes N and everything after it.
      const at = conv.turns.findIndex(
        (t) => t.role === 'assistant' && t.turnId === event.turnId
      )
      if (at < 0) return {}
      for (const t of conv.turns.slice(at)) {
        if (t.role === 'assistant' && t.cloudCommit) t.rolledBack = true
      }
      info.localMergesAt = info.localMergesAt.filter((i) => i <= at)
      return {}
    }
    case 'local-merged':
      info.localMergesAt.push(conv.turns.length)
      return {}
    case 'files-added': {
      // Shown under the prompt they were added for: the latest one.
      const prompt = [...conv.turns].reverse().find((t) => t.role === 'user')
      if (prompt) {
        const paths = event.files.map((f) => f.path)
        prompt.filesAdded = [
          ...new Set([...(prompt.filesAdded ?? []), ...paths]),
        ]
      }
      if (info.progress === 'adding-files') info.progress = null
      return {}
    }
    case 'local-merge-conflict':
    case 'auth-required':
      // A conflict is a VS Code notification; an ended key chain starts
      // the session again, and MCP servers needing a sign-in arrive on
      // their own (the extension knows whether it could answer).
      return {}
  }
}

// ── Rollback ───────────────────────────────────────────────────

export interface RollbackOffer {
  turnId: string
  /** "Roll back" on the latest turn; "Restore to before this turn"
   *  on earlier ones. */
  label: 'Roll back' | 'Restore to before this turn'
  undoesLaterTurns: boolean
  undoesLocalSync: boolean
}

/**
 * The rollback offer for the assistant turn at `index`, or null. A
 * completed turn that changed files (has a commit) and wasn't rolled
 * back qualifies. The most recent such turn gets "Roll back" until the
 * user sends the next prompt; earlier ones "Restore to before this turn".
 */
export function rollbackOffer(
  conv: CloudConversation,
  index: number
): RollbackOffer | null {
  if (!conv.cloud?.sessionId) return null
  const turn = conv.turns[index]
  if (
    !turn ||
    turn.role !== 'assistant' ||
    !turn.turnId ||
    !turn.cloudCommit ||
    turn.rolledBack ||
    turn.streaming
  ) {
    return null
  }
  const later = conv.turns.slice(index + 1)
  const promptSentSince = later.some((t) => t.role === 'user')
  const undoesLaterTurns = later.some(
    (t) => t.role === 'assistant' && t.cloudCommit && !t.rolledBack
  )
  return {
    turnId: turn.turnId,
    label: promptSentSince ? 'Restore to before this turn' : 'Roll back',
    undoesLaterTurns,
    undoesLocalSync: conv.cloud.localMergesAt.some((i) => i > index),
  }
}

/** Why the prompt field's Clone / Sync button is disabled. */
export const CLONE_NOT_READY = 'Available after the first turn'

/** Clone / Sync is offered once the session's first turn is committed. */
export function canCloneOrSync(
  info: CloudConversationInfo | undefined
): boolean {
  return !!info?.sessionId && info.committed
}
