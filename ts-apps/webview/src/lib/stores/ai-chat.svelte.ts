import type { Messenger } from 'vscode-messenger-webview'
import { HOST_EXTENSION } from 'vscode-messenger-common'
import {
  AiChatAbort,
  AiChatAnswerUser,
  AiChatApproveTool,
  AiChatInject,
  AiChatPickAttachment,
  AiChatPreviewAttachment,
  AiChatStart,
  AiConversationArchive,
  AiConversationDelete,
  AiConversationRename,
  AiConversationList,
  AiConversationLoad,
  AiDictationCancel,
  AiDictationStart,
  AiDictationStatus,
  AiDictationStop,
  AiFileOpen,
  AiFileOpenDiff,
  AiGetActiveFileSelection,
  AiMcpAllSetEnabled,
  AiMcpServerAction,
  AiMcpServerAdd,
  AiMcpServerImport,
  AiMcpServerSetEnabled,
  AiMcpServersGet,
  AiMcpToolSetEnabled,
  AiMentionSearch,
  AiPermissionsGet,
  AiPermissionsSet,
  AiUsageSubscribe,
  AiUsageUnsubscribe,
  AiCloudArchive,
  AiCloudCommand,
  AiCloudDelete,
  AiCloudGitAction,
  AiCloudGitStatusRequest,
  AiCloudMcpSignIn,
  AiCloudOpen,
  AiCloudRename,
  AiCloudRollback,
  AiCloudRun,
  AiCloudSessionList,
  AiCloudStop,
  cloudConversationId,
  cloudSessionIdOf,
  type AiCloudCommandPayload,
  type AiCloudEventPayload,
  type AiCloudGitStatus,
  type AiCloudSessionState,
  type AiCloudSessionSummary,
  type AiCloudStartPhase,
  type AiChatAttachment,
  type AiMcpServersState,
  type LeadingBlock,
  type AiConversation,
  type AiConversationSummary,
  type AiChatMessage,
  type AiChatStartParams,
  type AiMentionCandidate,
  type AiPermissionCategory,
  type AiPermissionValue,
  ShowNotification,
  mergeSources,
  sourcesLabel,
} from 'jl4-client-rpc'
import {
  adoptTurn,
  applyCloudEvent,
  canCloneOrSync,
  mergeHistory,
  newCloudInfo,
  rollbackOffer,
  type CloudConversationInfo,
  type HistoryEntry,
  type RollbackOffer,
} from '$lib/stores/cloud-chat'

export interface PendingQuestion {
  callId: string
  question: string
  choices?: string[]
}

export interface ActiveFileInfo {
  /** Editor basename, e.g. "insurance-premium.l4". Null when no file is
   *  open. */
  name: string | null
  /** Workspace-relative path (or absolute if outside every workspace
   *  folder). Null when no file is open. */
  path: string | null
  inWorkspace: boolean
}

/**
 * A single turn that's either already stored in the conversation
 * history (role user/assistant/tool) or a transient "in-flight"
 * assistant bubble that the UI is currently streaming into.
 */
export interface RenderedTurn {
  id: string
  /** Client-generated per-turn id used for abort correlation. Present
   * on assistant turns so Stop can cancel the right in-flight request
   * even before the server assigns a conversationId. Absent on user
   * turns (nothing to cancel). */
  turnId?: string
  /** For user turns submitted DURING an in-flight pipeline (the
   *  inject path): the webview-minted id we shipped in the
   *  AiChatInject notification. The store keeps the matching entry
   *  in `conv.queuedInjections` until the extension echoes the id
   *  back via `queue-consumed`; the bubble renders greyed-out and
   *  is excluded from the scroll-sticky set while the entry is
   *  live. Absent on the initial user turn of a sub-turn (those go
   *  straight into the request, never queued) and on assistant
   *  turns. */
  injectionId?: string
  role: 'user' | 'assistant'
  /** Concatenated assistant text for retry / copy / persistence. For
   * display the UI iterates `blocks` instead, which preserves the
   * interleaving of text and tool calls as they arrived. */
  content: string
  /** True while tokens are still streaming into this bubble. */
  streaming?: boolean
  /** Populated on failure; the bubble shows it as an error footer. */
  error?: { message: string; code?: string }
  /** Chronological render log of what the model emitted on this turn.
   *  A text block grows as tokens arrive; a new tool-call block opens
   *  when the model invokes a tool; once the tool result lands, the
   *  next delta opens a fresh text block. Only populated on assistant
   *  turns. */
  blocks?: AssistantBlock[]
  /** Chips shown at the top of a user message — the attachments and
   *  (if enabled) the active file that went with this turn's request.
   *  Set once at submit time from the staged state in the chat input;
   *  never mutated afterwards. Only populated on user turns. */
  chips?: UserTurnChip[]
  /** Per-turn token totals from the server's terminal chunk, surfaced
   *  on the assistant bubble as a small badge so users can see
   *  expensive turns + catch quota drift before the 429. */
  usage?: { promptTokens: number; completionTokens: number }
  /** Cloud conversations, user turns: the turn id the prompt was sent
   *  as (matches the harness's `user-message` echo). */
  cloudTurnId?: string
  /** Cloud conversations, assistant turns: the commit the harness
   *  made for this turn's file changes. */
  cloudCommit?: { sha: string; parent: string }
  /** Cloud conversations, assistant turns: the changes were rolled
   *  back; the turn renders dimmed. */
  rolledBack?: boolean
  /** Cloud conversations, user turns: files added to the session for
   *  this prompt (`data/…` paths, from `files-added`). */
  filesAdded?: string[]
}

/** A chip echoed at the top of a user message — mirrors what was
 *  staged in the chat input at submit time: PDF / image attachments
 *  and (when the active-file toggle was on) the active editor file.
 *  Kept minimal because these are UI-only badges, not re-usable
 *  payloads. The optional selection range on `active-file` is the
 *  range the chip was advertising at send time (1-based, inclusive). */
export type UserTurnChip =
  | { kind: 'image' | 'pdf'; name: string }
  | {
      kind: 'active-file'
      name: string
      path: string
      selectionStartLine?: number
      selectionEndLine?: number
    }
  // A referenced workspace file (an `@`-mention surfaced as a chip),
  // e.g. the Render tab's L4 source + generated document.
  | { kind: 'file'; name: string; path: string }

export type AssistantBlock =
  | { kind: 'text'; text: string }
  | { kind: 'tool-call'; call: RenderedToolCall }
  | { kind: 'tool-activity'; activity: RenderedToolActivity }
  | { kind: 'thinking'; text: string }

export interface RenderedToolActivity {
  /** Keyed tool name (server-side, e.g. `search_l4_docs`). */
  tool: string
  /** Most recent status across the merged run — `done`/`error` stick. */
  status: 'running' | 'done' | 'error'
  /** Bold action prefix the row shows in front of `message`. Stamped
   *  by the AI service ("L4 Deployments", "Compacting...", "Legalesing...").
   *  Absent for activities emitted by older servers — the row
   *  falls back to a default label. */
  label?: string
  /** Most recent message; prior messages of the same run are dropped
   *  once the next one arrives. */
  message: string
  /** Verbatim model-supplied arguments — present only for inspectable
   *  server tools that wrap an L4 rule evaluation. Drives the L4 Rule
   *  card render (see {@link ruleKey}). */
  input?: unknown
  /** Verbatim tool result, set once the run reaches `done`. */
  output?: unknown
  /** Deployed L4 function name when the activity wraps a rule. */
  ruleId?: string
  /** Deployment the rule lives in, when scoped. */
  deploymentId?: string
  /** Error detail when status is `error`. */
  error?: string
  /** Identity of the rule run, used to merge a `running → done`
   *  burst into ONE mutating row (mirrors how tool-call rows update
   *  by callId). Set only for rule activities; `undefined` for plain
   *  status activities, which keep the legacy tool+message dedupe. */
  ruleKey?: string
  /** URL citations carried by a synthetic `web_search` activity. The
   *  message-assistant component aggregates these across the turn and
   *  renders them as the "Sources:" section of the review card. */
  sources?: Array<{ url: string; title?: string }>
}

/** Identify an L4-rule tool activity and compute its merge key + the
 *  deployed function name. Returns null for non-rule activities (plain
 *  status tickers like `search_l4_docs`), which keep the minimal row.
 *
 *  Two shapes carry a rule:
 *    - direct MCP rule descriptors → `ruleId` is set by the AI service.
 *    - the generic `evaluate_rule` tool → rule name lives in
 *      `input.function_name` (the server can't know it statically).
 *  Both must also carry `input` so there's something to render. */
function ruleActivityIdentity(a: {
  tool: string
  ruleId?: string
  input?: unknown
}): { ruleKey: string; ruleName: string } | null {
  const fromInput =
    a.input && typeof a.input === 'object'
      ? (a.input as { function_name?: unknown }).function_name
      : undefined
  const ruleName =
    a.ruleId ?? (typeof fromInput === 'string' ? fromInput : undefined)
  if (!ruleName) return null
  return { ruleKey: `${a.tool}::${ruleName}`, ruleName }
}

export interface RenderedToolCall {
  callId: string
  name: string
  argsJson: string
  status: 'pending-approval' | 'running' | 'done' | 'error'
  result?: string
  error?: string
  /** Set when this row is projected from a server-side L4-rule
   *  activity: lets the render-meta lookup resolve the schema
   *  straight from the deployment instead of the IDE MCP map. */
  deploymentId?: string
  ruleFnName?: string
  /** While pending approval: false when "Always accept" would save
   *  nothing, so the bar leaves it out. */
  alwaysAllow?: boolean
  /** False for an edit from before a reload: the text it replaced is
   *  gone, so it opens the file instead of a diff. */
  hasDiff?: boolean
}

interface ConversationState {
  /** Server-assigned id once the `started` event lands; null before. */
  id: string | null
  /** Title from the last save (or the first user message until summize returns). */
  title: string | null
  /** Ordered list of message turns in the order they should render. */
  turns: RenderedTurn[]
  /** True while an in-flight stream is attached to this conversation. */
  streaming: boolean
  /** Active turnId for any in-flight stream. Drives the inject path:
   *  when the user submits while `streaming` is true, the new
   *  message rides on this id rather than starting a fresh
   *  `AiChatStart`. Null between turns. */
  activeTurnId: string | null
  /** Set when this conversation is bound to a deployment ("Use in
   *  chat"). Mirrors the persisted `AiConversation` fields so the
   *  banner survives a history reopen and follow-up turns keep the
   *  binding. */
  deploymentId?: string
  apiBaseUrl?: string
  /** The deployment's "Intended use" text (its metadata
   *  `description`). Not persisted to disk — only carried in-memory
   *  so a fresh deployment chat's empty-state can show it. Reopened
   *  conversations already have messages, so the empty-state (and
   *  thus this field) is irrelevant for them. */
  intendedUse?: string
  /** Pending user-message injections — one entry per `AiChatInject`
   *  the webview has dispatched but the extension has not yet
   *  echoed back via `queue-consumed`. Each entry carries the
   *  injection's id (the correlation key the extension echoes) and
   *  the corresponding user-bubble id (so we can grey out / unstyle
   *  the matching turn). Length drives the `pipelineActive` gate
   *  and the scroll-sticky exclusion set. The whole array clears on
   *  `abort()` and on `onError()` since both reasons halt the
   *  pipeline server-side. */
  queuedInjections: Array<{ injectionId: string; userTurnId: string }>
  /** Set on cloud conversations (id `cloud:<sessionId>`), and on the
   *  pending buffer of a "Run in cloud" start. */
  cloud?: CloudConversationInfo
}

/** Parse `_meta.blocks` saved by chat-service into the webview's
 *  AssistantBlock shape. Returns null if the meta has no blocks. Shapes
 *  that don't match are dropped so a partially-written history entry
 *  still renders as text. */
function extractPersistedBlocks(
  meta: unknown,
  diffs: ReadonlySet<string>
): AssistantBlock[] | null {
  if (!meta || typeof meta !== 'object') return null
  const raw = (meta as { blocks?: unknown }).blocks
  if (!Array.isArray(raw) || raw.length === 0) return null
  const out: AssistantBlock[] = []
  for (const b of raw as Array<Record<string, unknown>>) {
    if (b.kind === 'text' && typeof b.text === 'string') {
      out.push({ kind: 'text', text: b.text })
    } else if (
      b.kind === 'tool-call' &&
      typeof b.callId === 'string' &&
      typeof b.name === 'string' &&
      typeof b.argsJson === 'string'
    ) {
      const status =
        b.status === 'done' || b.status === 'error' ? b.status : 'done'
      out.push({
        kind: 'tool-call',
        call: {
          callId: b.callId,
          name: b.name,
          argsJson: b.argsJson,
          status,
          hasDiff: diffs.has(b.callId),
          result: typeof b.result === 'string' ? b.result : undefined,
          error: typeof b.error === 'string' ? b.error : undefined,
          ruleFnName:
            typeof b.ruleFnName === 'string' ? b.ruleFnName : undefined,
          deploymentId:
            typeof b.deploymentId === 'string' ? b.deploymentId : undefined,
        },
      })
    } else if (
      b.kind === 'tool-activity' &&
      typeof b.tool === 'string' &&
      typeof b.ruleId === 'string' &&
      typeof b.ruleKey === 'string'
    ) {
      // Persisted L4-rule activity. `ruleKey` being present is what
      // routes it back through <ToolCallRow> on render (same gate as
      // a live rule activity). Non-terminal statuses coerce to `done`
      // — same rule as tool-call blocks above; a Stop'd eval was
      // already rewritten to `error` at persist time
      // (markStoppedToolCalls), so anything still `running` here is a
      // crash-truncated transcript, best shown as a settled card
      // rather than a row that pulsates forever.
      const status =
        b.status === 'done' || b.status === 'error' ? b.status : 'done'
      out.push({
        kind: 'tool-activity',
        activity: {
          tool: b.tool,
          status,
          message: typeof b.message === 'string' ? b.message : '',
          input: b.input,
          output: b.output,
          ruleId: b.ruleId,
          deploymentId:
            typeof b.deploymentId === 'string' ? b.deploymentId : undefined,
          error: typeof b.error === 'string' ? b.error : undefined,
          ruleKey: b.ruleKey,
        },
      })
    } else if (b.kind === 'tool-activity' && b.tool === 'web_search') {
      // Persisted web-search activity. No rule fields — the only
      // payload that needs to survive a reload is the citations list;
      // the dot itself is rendered as the standard plain status row.
      const status =
        b.status === 'done' || b.status === 'error' ? b.status : 'done'
      const sources = Array.isArray(b.sources)
        ? (b.sources as Array<{ url?: unknown; title?: unknown }>)
            .filter(
              (s) =>
                s && typeof s.url === 'string' && (s.url as string).length > 0
            )
            .map((s) => ({
              url: s.url as string,
              ...(typeof s.title === 'string' ? { title: s.title } : {}),
            }))
        : undefined
      out.push({
        kind: 'tool-activity',
        activity: {
          tool: 'web_search',
          status,
          label: 'Web search',
          message: typeof b.message === 'string' ? b.message : '',
          sources,
        },
      })
    }
  }
  return out.length > 0 ? out : null
}

/**
 * Rune-backed store for the AI tab. Exposes reactive state (current
 * conversation, history list, token usage) and the actions needed to
 * drive the UI. One instance per webview.
 */
export function createAiChatStore(
  getMessenger: () => Messenger | null
): AiChatStore {
  // Server-assigned id of the conversation the user is currently
  // viewing, or null when they're composing a fresh chat that hasn't
  // received its id from the AI service yet. Only ever holds real server
  // ids — the not-yet-started state lives in `pendingConversation`
  // below.
  let currentId = $state<string | null>(null)
  // Plain-object bag (not Map). Svelte 5's `$state` deep-proxies object
  // properties, so nested mutations (`conv.streaming = false`) reliably
  // notify reactive reads. Reactive Map does not proxy values returned
  // from .get(), which made `$derived(store.current?.streaming)` go
  // stale after abort. Only keyed by real server ids — see
  // `pendingConversation` for the buffer used between local submit and
  // `AiChatStarted`.
  const conversations = $state<Record<string, ConversationState>>({})
  // Buffer for a conversation whose first turn is in flight but
  // hasn't been assigned a server id yet. Holds the user bubble and
  // the streaming assistant placeholder; `onStarted` promotes it into
  // `conversations[realId]` and clears the slot. At most one of these
  // can exist; `newConversation()` wipes it. Decoupling the
  // pre-started state from `conversations` keeps the latter clean of
  // sentinels and lets every event handler look up by real id without
  // a magic-string fallback.
  let pendingConversation = $state<ConversationState | null>(null)
  let history = $state<AiConversationSummary[]>([])
  let usedToday = $state<number>(0)
  let dailyLimit = $state<number>(0)
  let blockOnOverage = $state<boolean>(false)
  // Voice dictation. `dictationAvailable` stays false until the host
  // confirms it can record; the input renders no dictation UI before
  // that, or ever where it can't (e.g. a remote workspace).
  let dictationAvailable = $state<boolean>(false)
  let dictationMaxSeconds = $state<number>(120)
  let dictationPhase = $state<DictationPhase>('idle')
  let signedIn = $state<boolean>(false)
  // Active deployment binding ("Use in chat" from the Deployment tab).
  // Single source of truth for the deployment banner and for stamping
  // the binding onto the first `AiChatStart` of the conversation.
  // Set by `startDeploymentChat` / restored by `loadConversation`;
  // cleared by `newConversation` (closing the banner opens a fresh
  // chat against the default endpoint again).
  let deploymentBinding = $state<{
    deploymentId: string
    apiBaseUrl: string
    /** Deployment "Intended use" text, shown in the empty-state of a
     *  fresh deployment chat. May be empty — the UI falls back to a
     *  generic prompt then. */
    intendedUse?: string
  } | null>(null)
  const draftsByConv = $state<Record<string, string>>({})
  // Draft for the not-yet-started conversation. Mirrors
  // `pendingConversation`'s lifecycle: lives while the user is
  // composing for a fresh chat, gets cleared by a successful submit
  // or by `newConversation()`. Keeping it out of `draftsByConv`
  // means the map only ever holds drafts keyed by real server ids.
  let pendingDraft = $state<string>('')
  // Instructions a "Get started" button put with that draft, sent ahead
  // of the user's words. They live and go with it.
  let pendingInstructions = $state<LeadingBlock | null>(null)
  // Version counter bumped whenever an *external* caller (Get Started
  // seed button, right-click "Ask Legalese AI about this" command, the
  // AiChatSeedDraft host notification) writes the draft via
  // `seedDraft`. Chat-input watches this alongside `currentId` to
  // decide when to resync its local `text` binding from the store.
  // Keeping the counter separate from `setDraft` (which the textarea's
  // own oninput calls) means keystrokes never retrigger the sync and
  // can't race with a stale getDraft() read.
  let draftSeedVersion = $state<number>(0)
  let activeFile = $state<ActiveFileInfo>({
    name: null,
    path: null,
    inWorkspace: false,
  })
  // Whether the active file's `<editor-context>` block should be
  // appended to the next send. Persists across conversations — a
  // user who toggles it off wants it off for subsequent prompts too,
  // until they toggle it back on.
  let includeActiveFile = $state<boolean>(true)
  // Pending meta__ask_user questions awaiting an answer, keyed by the
  // conversationId the call belongs to. Scoped per-conversation so
  // switching chats via the history panel doesn't surface another
  // conversation's card against the wrong turns. `currentId`'s entry
  // is surfaced via `pendingQuestion`.
  const pendingQuestionsByConv = $state<Record<string, PendingQuestion>>({})
  // Also track which conversationId originated a given callId so
  // answerQuestion / skip paths can find the right bucket even when
  // the user has navigated away from the originating chat.
  const pendingQuestionConvByCallId = $state<Record<string, string>>({})
  // Attachments the user has staged for the next send. Cleared after a
  // successful dispatch (mirrors the stagedMentions flow). PDFs and
  // images only; the extension refuses spreadsheets.
  let stagedAttachments = $state<AiChatAttachment[]>([])
  // Cloud sessions, behind `legaleseAi.cloudSessions.enabled`
  // — the extension says whether it's on (AiCloudConfig).
  let cloudEnabled = $state<boolean>(false)
  let cloudHistory = $state<AiCloudSessionSummary[]>([])
  const cloudGit = $state<Record<string, AiCloudGitStatus>>({})

  function ensureCurrent(): ConversationState {
    if (currentId) return conversations[currentId]!
    if (!pendingConversation) {
      pendingConversation = {
        id: null,
        title: null,
        turns: [],
        streaming: false,
        activeTurnId: null,
        queuedInjections: [],
        // Mirror the active deployment binding onto the in-memory
        // state at creation. Without this the binding lives only on
        // the persisted disk doc, so re-opening this conversation
        // from history while it's still cached (the common same-
        // session case) hits `syncDeploymentBinding(cached)` with
        // an unbound state and silently drops the banner + endpoint
        // routing. The object is promoted as-is into
        // `conversations[id]` by `onStarted`, so stamping it here
        // carries it through for the whole conversation lifetime.
        ...(deploymentBinding
          ? {
              deploymentId: deploymentBinding.deploymentId,
              apiBaseUrl: deploymentBinding.apiBaseUrl,
              ...(deploymentBinding.intendedUse
                ? { intendedUse: deploymentBinding.intendedUse }
                : {}),
            }
          : {}),
      }
    }
    return pendingConversation
  }

  function getConversation(): ConversationState | null {
    if (currentId) return conversations[currentId] ?? null
    return pendingConversation
  }

  /** Clear the draft for whichever conversation the user is currently
   *  composing in — established (keyed in draftsByConv) or pending
   *  (the standalone slot). Called after a successful submit. */
  function clearCurrentDraft(): void {
    if (currentId) delete draftsByConv[currentId]
    else {
      pendingDraft = ''
      pendingInstructions = null
    }
  }

  async function refreshHistory(): Promise<void> {
    const m = getMessenger()
    if (!m) return
    try {
      const res = await m.sendRequest(
        AiConversationList,
        HOST_EXTENSION,
        undefined as never
      )
      history = res.items
    } catch {
      // ignore
    }
  }

  async function loadConversation(id: string): Promise<void> {
    const cloudSid = cloudSessionIdOf(id)
    if (cloudSid) return loadCloudConversation(cloudSid)
    const m = getMessenger()
    if (!m) return
    // If we already have an in-memory state for this conversation,
    // prefer it over whatever is on disk. Two reasons:
    //   1. A stream might still be attached — the in-flight text /
    //      tool-call deltas live in memory only; replacing with the
    //      disk snapshot would clobber the live turn and freeze the
    //      UI for the rest of the stream.
    //   2. Even after a turn completes, the disk snapshot isn't
    //      authoritative for the in-memory `blocks` shape (the chat
    //      service writes it via `persistAssistantTurn` at
    //      end-of-turn; the extension-host's event log is richer in
    //      the meantime). Using the in-memory state keeps the
    //      rendered history consistent with what the user saw while
    //      the turn was running.
    // Only when we have no in-memory state at all do we fetch from
    // disk — that covers app restarts and conversations authored on
    // another machine.
    const cached = conversations[id]
    if (cached) {
      currentId = id
      includeActiveFile = false
      syncDeploymentBinding(cached)
      return
    }
    try {
      const res = await m.sendRequest(AiConversationLoad, HOST_EXTENSION, {
        id,
      })
      const conv = res.conversation
      if (!conv) return
      const diffs = new Set(res.diffs)
      const state: ConversationState = {
        id: conv.id,
        title: conv.title,
        turns: conv.messages
          .filter((m) => m.role === 'user' || m.role === 'assistant')
          .map((m, i) => {
            const content = typeof m.content === 'string' ? m.content : ''
            const turn: RenderedTurn = {
              id: `${conv.id}:${i}`,
              role: m.role as 'user' | 'assistant',
              content,
            }
            if (m.role === 'assistant') {
              const persisted = extractPersistedBlocks(m._meta, diffs)
              if (persisted) turn.blocks = persisted
              else if (content) turn.blocks = [{ kind: 'text', text: content }]
            }
            return turn
          }),
        streaming: false,
        activeTurnId: null,
        queuedInjections: [],
        ...(conv.deploymentId ? { deploymentId: conv.deploymentId } : {}),
        ...(conv.apiBaseUrl ? { apiBaseUrl: conv.apiBaseUrl } : {}),
      }
      conversations[conv.id] = state
      currentId = conv.id
      // Loading an existing conversation is not a fresh start — default
      // to off so a follow-up turn doesn't silently re-ship the file.
      includeActiveFile = false
      syncDeploymentBinding(state)
    } catch {
      // ignore
    }
  }

  /** The current conversation's name for its header: its title, else
   *  the history's. */
  function currentTitle(): string {
    const conv = getConversation()
    if (!conv) return ''
    return (
      conv.title ||
      history.find((h) => h.id === conv.id)?.title ||
      'New session'
    )
  }

  /** Rename a conversation: shown at once, put back if it fails. */
  async function renameConversation(id: string, title: string): Promise<void> {
    const next = title.trim().slice(0, 80)
    const m = getMessenger()
    if (!m || !next) return
    const conv = conversations[id]
    const cloudSid = cloudSessionIdOf(id)
    if (cloudSid) {
      const item = cloudHistory.find((s) => s.sessionId === cloudSid)
      const before = conv?.title ?? null
      const beforeItem = item?.title
      if (conv) conv.title = next
      if (item) item.title = next
      let res: { ok: boolean; error?: string } = { ok: false }
      try {
        res = await m.sendRequest(AiCloudRename, HOST_EXTENSION, {
          sessionId: cloudSid,
          title: next,
        })
      } catch (err) {
        res = { ok: false, error: err instanceof Error ? err.message : '' }
      }
      if (!res.ok) {
        if (conv) conv.title = before
        if (item && beforeItem !== undefined) item.title = beforeItem
        notifyCloudError(res.error || 'Renaming the cloud session failed.')
      }
      return
    }
    if (conv) conv.title = next
    const item = history.find((h) => h.id === id)
    if (item) item.title = next
    try {
      const res = await m.sendRequest(AiConversationRename, HOST_EXTENSION, {
        id,
        title: next,
      })
      if (!res.ok) await refreshHistory()
    } catch {
      await refreshHistory()
    }
  }

  /** Archive a conversation, or bring it back to the active ones.
   *  Archiving the open conversation puts it away: a new one shows. */
  async function archiveConversation(
    id: string,
    archived: boolean
  ): Promise<void> {
    const m = getMessenger()
    if (!m) return
    const cloudSid = cloudSessionIdOf(id)
    let res: { ok: boolean; error?: string }
    try {
      res = cloudSid
        ? await m.sendRequest(AiCloudArchive, HOST_EXTENSION, {
            sessionId: cloudSid,
            archived,
          })
        : await m.sendRequest(AiConversationArchive, HOST_EXTENSION, {
            id,
            archived,
          })
    } catch (err) {
      res = { ok: false, error: err instanceof Error ? err.message : '' }
    }
    if (!res.ok) {
      notifyCloudError(
        res.error ||
          (archived
            ? 'The session could not be archived.'
            : 'The session could not be unarchived.')
      )
      return
    }
    if (cloudSid) {
      cloudHistory = cloudHistory.map((s) =>
        s.sessionId === cloudSid ? { ...s, archived } : s
      )
    } else {
      history = history.map((c) => {
        if (c.id !== id) return c
        if (archived) return { ...c, archivedAt: new Date().toISOString() }
        // eslint-disable-next-line @typescript-eslint/no-unused-vars
        const { archivedAt, ...rest } = c
        return rest
      })
    }
    if (archived && currentId === id) newConversation()
  }

  /** A conversation was deleted, here or from the history view: let go
   *  of it. */
  function onConversationRemoved(id: string): void {
    const cloudSid = cloudSessionIdOf(id)
    if (cloudSid) {
      cloudHistory = cloudHistory.filter((s) => s.sessionId !== cloudSid)
    } else {
      history = history.filter((c) => c.id !== id)
    }
    delete conversations[id]
    if (currentId === id) currentId = null
  }

  async function deleteConversation(id: string): Promise<void> {
    const m = getMessenger()
    if (!m) return
    const cloudSid = cloudSessionIdOf(id)
    if (cloudSid) {
      let res: { ok: boolean; error?: string; cancelled?: boolean } = {
        ok: false,
      }
      try {
        res = await m.sendRequest(AiCloudDelete, HOST_EXTENSION, {
          sessionId: cloudSid,
        })
      } catch (err) {
        res = { ok: false, error: err instanceof Error ? err.message : '' }
      }
      if (!res.ok) {
        if (!res.cancelled) {
          notifyCloudError(res.error || 'Deleting the cloud session failed.')
        }
        return
      }
      cloudHistory = cloudHistory.filter((s) => s.sessionId !== cloudSid)
      delete conversations[id]
      if (currentId === id) currentId = null
      return
    }
    try {
      const res = await m.sendRequest(AiConversationDelete, HOST_EXTENSION, {
        id,
      })
      if (res.cancelled) return
    } catch {
      // ignore
    }
    delete conversations[id]
    if (currentId === id) currentId = null
    await refreshHistory()
  }

  /** Align the active deployment binding with the conversation the
   *  user just switched to: a deployment-bound conversation re-arms
   *  the banner + endpoint routing; a normal one clears it (so the
   *  next turn goes to the default endpoint). */
  function syncDeploymentBinding(state: ConversationState): void {
    deploymentBinding =
      state.deploymentId && state.apiBaseUrl
        ? {
            deploymentId: state.deploymentId,
            apiBaseUrl: state.apiBaseUrl,
            ...(state.intendedUse ? { intendedUse: state.intendedUse } : {}),
          }
        : null
  }

  /** Start a fresh conversation bound to a deployment. The binding is
   *  sent on the first `AiChatStart` and persisted on the conversation
   *  doc; closing the banner (`newConversation`) drops it.
   *  `intendedUse` is the deployment's metadata description — shown in
   *  the empty-state until the first message is sent. */
  function startDeploymentChat(
    deploymentId: string,
    apiBaseUrl: string,
    intendedUse?: string
  ): void {
    newConversation()
    deploymentBinding = {
      deploymentId,
      apiBaseUrl,
      ...(intendedUse ? { intendedUse } : {}),
    }
    // `newConversation()` defaults the active-file attach on; a
    // deployment passthrough chat can't use IDE context, so clear it
    // so no other UI reads a stale "attached" state.
    includeActiveFile = false
  }

  function newConversation(): void {
    currentId = null
    pendingConversation = null
    deploymentBinding = null
    // Intentionally leave `pendingDraft` alone — original behavior:
    // an unsent draft survives a "new chat" click (mirrors the way
    // `draftsByConv['__new__']` used to persist across deletions of
    // the conversations bucket). A successful submit clears it via
    // `clearCurrentDraft()`.
    // Fresh conversation → default to attaching the editor file with
    // the first message.
    includeActiveFile = true
  }

  async function send(
    text: string,
    mentions: AiChatStartParams['mentions'] = [],
    opts: { fileChips?: Array<{ name: string; path: string }> } = {}
  ): Promise<void> {
    const m = getMessenger()
    if (!m || !text.trim()) return
    const conv = ensureCurrent()
    if (conv.cloud) {
      // A cloud conversation: prompts become commands to its session;
      // a "Run in cloud" start that failed before the session existed
      // starts again.
      if (!conv.cloud.sessionId) {
        // Still being created: one start at a time.
        if (conv.streaming) return
        return sendCloud(text, mentions)
      }
      return sendToCloudSession(conv, text, mentions)
    }

    // A deployment-bound chat is a plain passthrough to the
    // deployment's model — it has no IDE tools and the extension
    // strips editor context for it anyway. Force the active-file
    // attachment off here so the user bubble shows no file chip and
    // nothing (chip, snapshot, or `includeActiveFile` flag) is sent.
    const wasIncludingActiveFile = includeActiveFile && !deploymentBinding

    // Fire a one-shot request to learn the freshest active-file
    // state (including the current selection range) so the user
    // bubble's chip can render `:start-end` if the user had text
    // selected at submit time. Falls back to the cached chip state
    // if the round-trip fails. Skipped entirely when the active-
    // file chip toggle is off this turn.
    let chipPath: string | null = null
    let chipName: string | null = null
    let chipSelection: { startLine: number; endLine: number } | undefined
    if (wasIncludingActiveFile) {
      try {
        const fresh = await m.sendRequest(
          AiGetActiveFileSelection,
          HOST_EXTENSION,
          undefined as never
        )
        chipPath = fresh.path
        chipName = fresh.name
        chipSelection = fresh.selection
      } catch {
        chipPath = activeFile.path
        chipName = activeFile.name
      }
    }

    // Snapshot the staged-context chips — attachments + (when the
    // chip was on) the active file — so the user message can echo
    // what actually went to the model. Plain objects to dodge the
    // $state-proxy postMessage clone issue elsewhere.
    const turnChips: UserTurnChip[] = []
    for (const att of stagedAttachments) {
      turnChips.push({ kind: att.kind, name: att.name })
    }
    // Referenced-file chips (e.g. the Render tab's source + generated
    // document). The matching `@`-mentions carry the paths to the model;
    // these chips are the human-visible echo of them.
    for (const fc of opts.fileChips ?? []) {
      turnChips.push({ kind: 'file', name: fc.name, path: fc.path })
    }
    if (chipName && chipPath) {
      turnChips.push({
        kind: 'active-file',
        name: chipName,
        path: chipPath,
        ...(chipSelection
          ? {
              selectionStartLine: chipSelection.startLine,
              selectionEndLine: chipSelection.endLine,
            }
          : {}),
      })
    }
    const mentionsPlain = mentions.map((m) => ({
      kind: m.kind,
      label: m.label,
    }))
    const attachmentsPlain: AiChatAttachment[] = stagedAttachments.map((a) => ({
      kind: a.kind,
      name: a.name,
      mediaType: a.mediaType,
      dataBase64: a.dataBase64,
    }))
    const activeFileSnapshot =
      chipName && chipPath ? { name: chipName, path: chipPath } : undefined

    // Drop any trailing errored assistant turns so a fresh user
    // submit doesn't get sandwiched under a stale error footer.
    // Forward progress (a new send) is the user's signal that
    // they've moved on from the failure; keeping the bubble would
    // just clutter the chat.
    dropTrailingErroredAssistantTurns(conv)

    // Always push the user bubble immediately for instant visual
    // feedback. The chips snapshot persists with the turn so
    // re-renders never drift from what the user submitted. We mint
    // the user-turn id up front so a queued submit can correlate
    // the bubble with its pending injection (greyed-out style +
    // sticky-scroll exclusion until the extension echoes consumption).
    const userTurnId = `user:${Date.now()}:${Math.random().toString(36).slice(2, 8)}`
    const isInject = conv.streaming && !!conv.activeTurnId
    const injectionId = isInject
      ? `inj_${Date.now()}_${Math.random().toString(36).slice(2, 10)}`
      : undefined
    conv.turns.push({
      id: userTurnId,
      role: 'user',
      content: text,
      ...(turnChips.length > 0 ? { chips: turnChips } : {}),
      ...(injectionId ? { injectionId } : {}),
    })

    // Mid-turn submit: we already have a streaming assistant bubble
    // attached to `activeTurnId`. Hand the new message off to the
    // extension's inject queue rather than starting a fresh turn.
    // The chat-service routes it as either follow-up `role:'user'`
    // after the next tool round or as the seed for a new sub-turn
    // once the model finishes naturally — see `ChatService.start()`.
    // No new assistant placeholder yet: if the extension folds the
    // message into a tool round, the existing bubble keeps growing;
    // if it spawns a sub-turn, the `turn-spawn` event will tell us
    // to mount one.
    if (isInject && injectionId) {
      const conversationIdForInject = conv.id ?? ''
      conv.queuedInjections.push({ injectionId, userTurnId })
      try {
        m.sendNotification(AiChatInject, HOST_EXTENSION, {
          turnId: conv.activeTurnId!,
          injectionId,
          conversationId: conversationIdForInject,
          text,
          mentions: mentionsPlain,
          attachments: attachmentsPlain,
          includeActiveFile: wasIncludingActiveFile,
          ...(activeFileSnapshot ? { activeFile: activeFileSnapshot } : {}),
        })
        if (wasIncludingActiveFile) includeActiveFile = false
        stagedAttachments = []
        console.log('[ai-chat] dispatched AiChatInject', {
          turnId: conv.activeTurnId,
          injectionId,
          textLen: text.length,
          queuedLen: conv.queuedInjections.length,
        })
      } catch (err) {
        // Failed dispatch: roll back the pending entry and clear
        // the bubble's injectionId so it renders in the normal
        // "consumed" style. The user can resubmit; the bubble
        // itself stays so they can copy from it.
        conv.queuedInjections = conv.queuedInjections.filter(
          (q) => q.injectionId !== injectionId
        )
        const tail = conv.turns[conv.turns.length - 1]
        if (tail && tail.id === userTurnId) tail.injectionId = undefined
        console.error('[ai-chat] sendNotification(AiChatInject) threw', err)
      }
      clearCurrentDraft()
      if (currentId) clearPendingQuestionFor(currentId)
      return
    }

    // Fresh turn (no active stream): freeze any pulsating tool-call
    // / tool-activity dots on prior turns of this conversation.
    // Usually the prior assistant turn has already settled, but if
    // the user fires a new turn before the previous stream's
    // terminal `done` reached us (disconnect + reattach window)
    // those rows would otherwise pulse forever next to the new
    // bubble.
    for (const t of conv.turns) cancelInflightToolCalls(t)
    const turnId = `turn_${Date.now()}_${Math.random().toString(36).slice(2, 10)}`
    conv.turns.push({
      id: `asst:${Date.now()}:${Math.random().toString(36).slice(2, 8)}`,
      turnId,
      role: 'assistant',
      content: '',
      streaming: true,
      blocks: [],
    })
    conv.streaming = true
    conv.activeTurnId = turnId

    const conversationId = conv.id ?? undefined
    try {
      m.sendNotification(AiChatStart, HOST_EXTENSION, {
        conversationId,
        turnId,
        text,
        mentions: mentionsPlain,
        attachments: attachmentsPlain,
        includeActiveFile: wasIncludingActiveFile,
        ...(activeFileSnapshot ? { activeFile: activeFileSnapshot } : {}),
        // Deployment binding: sent on every turn of a "Use in chat"
        // conversation. The extension also self-heals it from the
        // persisted doc on follow-ups, but sending it keeps a brand-
        // new (not-yet-persisted) conversation's first turn correct.
        ...(deploymentBinding
          ? {
              deploymentId: deploymentBinding.deploymentId,
              apiBaseUrl: deploymentBinding.apiBaseUrl,
            }
          : {}),
      })
      // Attaching the active file is one-shot: once this turn's
      // <editor-context> is in flight, flip the toggle off so the
      // next turn defaults to "no file" unless the user opts in
      // again. Matches Cursor / Claude Code "@file" semantics.
      if (wasIncludingActiveFile) includeActiveFile = false
      // Attachments are one-shot too — they were mine, they're yours now.
      stagedAttachments = []
      console.log('[ai-chat] dispatched AiChatStart', {
        turnId,
        conversationId,
        textLen: text.length,
      })
    } catch (err) {
      console.error('[ai-chat] sendNotification(AiChatStart) threw', err)
      const last = conv.turns[conv.turns.length - 1]
      if (last && last.role === 'assistant') {
        last.streaming = false
        last.error = {
          message: err instanceof Error ? err.message : String(err),
          code: 'send_failed',
        }
      }
      conv.streaming = false
      conv.activeTurnId = null
      return
    }

    clearCurrentDraft()
    // A brand-new turn supersedes any still-open meta__ask_user card
    // for *this* conversation. Cards on other conversations keep their
    // pending state — the user may flip back to answer them.
    if (currentId) clearPendingQuestionFor(currentId)
  }

  /** Drop any trailing assistant turns whose only outcome was an
   *  error. Called by `send()` and `continueTurn()` so forward
   *  progress (a new submit / a retry) clears the prior failure
   *  bubble instead of leaving it hanging above the new exchange.
   *  Conservative: stops as soon as we hit a non-errored or
   *  non-assistant turn so a successful response further back
   *  stays put. */
  function dropTrailingErroredAssistantTurns(conv: ConversationState): void {
    while (conv.turns.length > 0) {
      const tail = conv.turns[conv.turns.length - 1]!
      if (tail.role !== 'assistant') break
      if (!tail.error) break
      conv.turns.pop()
    }
  }

  /**
   * Retry the last turn *without* re-posting the user message. The
   * server persisted the user's original turn on first-request
   * create, so asking it to run another pass against that existing
   * history gets us a fresh assistant response without duplicating
   * the prompt. Used by the ErrorBubble "Retry" button.
   *
   * Caller should first strip any errored assistant bubbles from
   * `conv.turns` — we only append a new streaming placeholder and
   * dispatch AiChatStart with `continueTurn: true`.
   */
  function continueTurn(): void {
    const m = getMessenger()
    const conv = getConversation()
    if (!m || !conv) return

    // Cloud: there's no "run again" command; re-send the last prompt
    // as a new turn (after dropping the failed reply).
    if (conv.cloud) {
      const last = [...conv.turns].reverse().find((t) => t.role === 'user')
      if (!last?.content.trim()) return
      dropTrailingErroredAssistantTurns(conv)
      if (!conv.cloud.sessionId) {
        conv.turns = conv.turns.filter((t) => t.id !== last.id)
      }
      void send(last.content)
      return
    }

    // No server-assigned conversationId yet → the very first turn
    // failed before the AI service emitted its `metadata` SSE frame, so
    // there is no on-disk history to resume against. Fall back to
    // re-sending the last user message as a fresh request — same
    // effect as the user retyping it. Without this fallback Retry
    // silently no-ops, which is the bug the user hit when the AI service
    // crashed on their first prompt.
    if (!conv.id) {
      const lastUserTurn = [...conv.turns]
        .reverse()
        .find((t) => t.role === 'user')
      if (!lastUserTurn || !lastUserTurn.content.trim()) return
      // Drop trailing errored assistant bubble(s) so the resend lands
      // a fresh user→assistant pair instead of being sandwiched under
      // a stale error.
      while (
        conv.turns.length > 0 &&
        conv.turns[conv.turns.length - 1]!.role === 'assistant'
      ) {
        conv.turns.pop()
      }
      // Drop the user turn — send() will re-append it. Routing
      // through send() keeps the chips / mentions / attachments
      // path consistent and avoids duplicating the AiChatStart
      // construction here. Chips re-derive from current staging,
      // which is the closest we can get to the original send.
      const text = lastUserTurn.content
      conv.turns = conv.turns.filter((t) => t.id !== lastUserTurn.id)
      void send(text)
      return
    }

    // Freeze any pulsating tool blocks left over on prior turns
    // before pushing a fresh assistant bubble — same rationale as in
    // send(). Also drop trailing errored assistant turns so the
    // retry's new bubble doesn't sit under the stale failure.
    for (const t of conv.turns) cancelInflightToolCalls(t)
    dropTrailingErroredAssistantTurns(conv)
    const turnId = `turn_${Date.now()}_${Math.random().toString(36).slice(2, 10)}`
    conv.turns.push({
      id: `asst:${Date.now()}:${Math.random().toString(36).slice(2, 8)}`,
      turnId,
      role: 'assistant',
      content: '',
      streaming: true,
      blocks: [],
    })
    conv.streaming = true
    conv.activeTurnId = turnId
    try {
      m.sendNotification(AiChatStart, HOST_EXTENSION, {
        conversationId: conv.id,
        turnId,
        // Empty text + empty attachments / mentions — the extension
        // side's `continueTurn` branch in assembleMessages skips the
        // user role entirely so the server just runs another pass
        // against the conversation's on-disk history.
        text: '',
        mentions: [],
        attachments: [],
        continueTurn: true,
        ...(deploymentBinding
          ? {
              deploymentId: deploymentBinding.deploymentId,
              apiBaseUrl: deploymentBinding.apiBaseUrl,
            }
          : {}),
      })
    } catch (err) {
      const last = conv.turns[conv.turns.length - 1]
      if (last && last.role === 'assistant') {
        last.streaming = false
        last.error = {
          message: err instanceof Error ? err.message : String(err),
          code: 'send_failed',
        }
      }
      conv.streaming = false
      conv.activeTurnId = null
    }
    // A retry supersedes any pending meta__ask_user card attached
    // to this conversation — mirrors the `send()` path.
    if (currentId) clearPendingQuestionFor(currentId)
  }

  function abort(): void {
    const m = getMessenger()
    if (!m) return
    const conv = getConversation()
    if (!conv) return
    // Abort by the per-turn id the webview generated at send time.
    // Prefer the conv-level activeTurnId because mid-turn injects
    // can leave the streaming assistant turn somewhere other than
    // the tail of conv.turns (a queued user bubble lives after it).
    // Fall back to scanning for the streaming assistant if the
    // active id was never recorded — covers the rare race where
    // the user clicks Stop between send() and the activeTurnId
    // assignment.
    const turnId =
      conv.activeTurnId ??
      conv.turns.find((t) => t.role === 'assistant' && t.streaming)?.turnId ??
      null
    if (!turnId) return
    if (conv.cloud?.sessionId) {
      void cloudCommand(conv, { type: 'abort', turnId })
    } else {
      m.sendNotification(AiChatAbort, HOST_EXTENSION, { turnId })
    }
    // Flip local streaming state right away. If the extension's
    // `done` event races or never arrives, the UI still unlocks.
    for (const t of conv.turns) {
      if (t.role !== 'assistant') continue
      if (!t.streaming) continue
      t.streaming = false
      cancelInflightToolCalls(t)
    }
    conv.streaming = false
    conv.activeTurnId = null
    // Stop also wipes any user messages queued in the extension's
    // inject pipeline — the chat-service drops them when its abort
    // signal trips. Clear the local pending list so the
    // pipeline-active gate releases immediately and any greyed-out
    // user bubbles pop back to their normal style.
    if (conv.queuedInjections.length > 0) {
      const cancelled = new Set(conv.queuedInjections.map((q) => q.userTurnId))
      for (const t of conv.turns) {
        if (t.role === 'user' && cancelled.has(t.id)) t.injectionId = undefined
      }
      conv.queuedInjections = []
    }
    if (currentId) clearPendingQuestionFor(currentId)
  }

  /** Mark any tool-call blocks on `turn` that are still in flight
   *  (`running` / `pending-approval`) as errored with a "Stopped"
   *  message. Called by abort() and by send() / retry when a new
   *  turn supersedes the prior one without a clean terminal `done`.
   *
   *  Why mutate status here (rather than gate the pulse with CSS the
   *  way `tool-activity` rows do): a tool-call that didn't resolve
   *  before the turn ended IS in a failure state semantically — the
   *  call never came back. Flipping to `error` swaps the row from
   *  the in-flight dot variant to the chevron card with a "Stopped"
   *  footer the user can read; the dot animation stops as a
   *  side-effect of the layout switch. tool-activity rows are
   *  inert ticker labels with no failure UX, so they freeze via
   *  CSS only (see `.assistant-bubble.is-streaming` rule in
   *  message-assistant.svelte) and keep their last status text. */
  function cancelInflightToolCalls(turn: RenderedTurn): void {
    if (!turn.blocks) return
    for (const b of turn.blocks) {
      if (b.kind !== 'tool-call') continue
      if (b.call.status === 'running' || b.call.status === 'pending-approval') {
        b.call.status = 'error'
        b.call.error = b.call.error ?? 'Stopped'
      }
    }
  }

  /** Drop any pending meta__ask_user card attached to `convId`.
   *  Used by abort / new-turn / answer paths that supersede the
   *  prior question. */
  function clearPendingQuestionFor(convId: string): void {
    const existing = pendingQuestionsByConv[convId]
    if (!existing) return
    delete pendingQuestionsByConv[convId]
    if (pendingQuestionConvByCallId[existing.callId] === convId) {
      delete pendingQuestionConvByCallId[existing.callId]
    }
  }

  // ── Event handlers, invoked by the webview's message pump.
  function onStarted(params: {
    conversationId: string
    turnId: string
    model: string
  }): void {
    // Promote the pre-started buffer into a real conversation, but
    // ONLY when the started event matches the buffer's turnId. This
    // is the load-bearing check that closes the rapid-fire race: if
    // the user submitted conv #1, hit new-chat, then submitted conv
    // #2, there are two distinct turnIds in flight. Conv #1's
    // `started` (carrying turnId_1) arrives while `pendingConversation`
    // already holds conv #2's buffer (activeTurnId === turnId_2) — the
    // mismatch sends conv #1's started through the else branch, where
    // it lands as a fresh empty entry (visible via history). Conv
    // #2's `started` later matches and migrates correctly.
    if (
      pendingConversation &&
      !pendingConversation.id &&
      pendingConversation.activeTurnId === params.turnId
    ) {
      // Only advance `currentId` if the user is still looking at the
      // fresh-chat view (currentId === null) — if they've switched
      // to a different chat while this one was resolving its id (e.g.
      // via the history panel), leave their view alone. Moving
      // currentId would yank their UI to the just-started
      // conversation mid-read.
      pendingConversation.id = params.conversationId
      conversations[params.conversationId] = pendingConversation
      if (currentId === null) currentId = params.conversationId
      pendingConversation = null
    } else if (!conversations[params.conversationId]) {
      conversations[params.conversationId] = {
        id: params.conversationId,
        title: null,
        turns: [],
        streaming: true,
        activeTurnId: null,
        queuedInjections: [],
        // Race fallback (started/turnId mismatch): the pending
        // buffer wasn't promoted, so seed the binding straight off
        // the active deployment state — same reason as
        // `ensureCurrent`, keeps the cached-reopen path bound.
        ...(deploymentBinding
          ? {
              deploymentId: deploymentBinding.deploymentId,
              apiBaseUrl: deploymentBinding.apiBaseUrl,
              ...(deploymentBinding.intendedUse
                ? { intendedUse: deploymentBinding.intendedUse }
                : {}),
            }
          : {}),
      }
    }
    // A turn this webview didn't start (another window, a cloud
    // session's replay or its harness): give it a bubble, or its
    // deltas would have nowhere to go.
    const started = conversations[params.conversationId]
    if (started) adoptTurn(started, params.turnId)
  }

  /** A queued user message has spawned a fresh sub-turn under the
   *  same conversation. Mount a new streaming assistant placeholder
   *  for the sub-turn so subsequent text-deltas / tool-calls route
   *  to it. The user bubble(s) for this sub-turn were already
   *  pushed into conv.turns at send-time; this just adds the
   *  assistant placeholder above which they sit.
   *
   *  Note: `conv.activeTurnId` deliberately stays pinned to the
   *  pipeline's root turnId — that's the abort handle the
   *  chat-service registered with its AbortController, and
   *  sub-turn ids are NOT in the extension's active map. The
   *  placeholder's own `turnId` field gets the sub-turn id for
   *  debugging only. */
  function onTurnSpawn(params: {
    conversationId: string
    subTurnId: string
  }): void {
    const conv = conversations[params.conversationId]
    if (!conv) return
    // Freeze any pulsating dots on prior assistant turns now that a
    // new sub-turn is taking over. The previous sub-turn already
    // received its own `done`, so its `streaming` flag is off — but
    // its trailing tool-activity rows would otherwise stay
    // animation-eligible until something appended after them.
    for (const t of conv.turns) {
      if (t.role === 'assistant') t.streaming = false
    }
    conv.turns.push({
      id: `asst:${Date.now()}:${Math.random().toString(36).slice(2, 8)}`,
      turnId: params.subTurnId,
      role: 'assistant',
      content: '',
      streaming: true,
      blocks: [],
    })
    conv.streaming = true
  }

  /** The extension has folded the listed `injectionIds` into the
   *  pipeline. Remove the matching entries from `queuedInjections`
   *  (so `pipelineActive` releases once everything has been
   *  consumed) and clear the `injectionId` field on each
   *  corresponding user bubble so it stops rendering greyed-out and
   *  becomes eligible for scroll-stickiness.
   *
   *  Stale ids (already removed by abort/error, or never enqueued —
   *  shouldn't happen but cheap to defend against) are silently
   *  ignored. */
  function onQueueConsumed(params: {
    conversationId: string
    injectionIds: string[]
  }): void {
    const conv = conversations[params.conversationId]
    if (!conv) return
    if (!params.injectionIds || params.injectionIds.length === 0) return
    const consumed = new Set(params.injectionIds)
    const consumedTurnIds = new Set<string>()
    conv.queuedInjections = conv.queuedInjections.filter((q) => {
      if (!consumed.has(q.injectionId)) return true
      consumedTurnIds.add(q.userTurnId)
      return false
    })
    if (consumedTurnIds.size > 0) {
      for (const t of conv.turns) {
        if (t.role === 'user' && consumedTurnIds.has(t.id)) {
          t.injectionId = undefined
        }
      }
    }
  }

  function onTextDelta(params: { conversationId: string; text: string }): void {
    const conv = conversations[params.conversationId]
    if (!conv) return
    // Target the most recent streaming assistant turn, not blindly
    // the tail — mid-turn injects leave queued user bubbles after
    // the in-flight assistant, and we need to keep streaming text
    // into the assistant turn that owns the active stream.
    const turn =
      findLastStreamingAssistant(conv) ??
      // Fallback: the tail-only logic still works for
      // disconnect+reattach paths where `streaming` got reset by
      // an early `done` but more text-deltas arrived afterward.
      (conv.turns[conv.turns.length - 1]?.role === 'assistant'
        ? conv.turns[conv.turns.length - 1]
        : null)
    if (!turn || turn.role !== 'assistant') return
    turn.content += params.text
    if (!turn.blocks) turn.blocks = []
    const lastBlock = turn.blocks[turn.blocks.length - 1]
    if (lastBlock && lastBlock.kind === 'text') {
      lastBlock.text += params.text
    } else {
      turn.blocks.push({ kind: 'text', text: params.text })
    }
  }

  function onDone(params: {
    conversationId: string
    finishReason: string
    usage?: { promptTokens: number; completionTokens: number }
  }): void {
    const conv = conversations[params.conversationId]
    if (!conv) return
    // Find the streaming assistant turn — usually the tail, but
    // mid-turn injects can leave queued user bubbles after it. Walk
    // backwards so we settle the most recent one in flight.
    const streamingTurn = findLastStreamingAssistant(conv)
    if (streamingTurn) {
      streamingTurn.streaming = false
      // Stash per-turn token totals on the assistant bubble so the
      // renderer can show a small "• 1.2k tokens" badge. Helps the
      // user see which turns are expensive and catches quota drift
      // before the 429. `usage` is undefined on tool-call pauses
      // (no terminal chunk yet) and on early errors. The badge
      // itself is gated on the conversation-level pipelineActive
      // flag in message-assistant.svelte so it stays hidden until
      // every queued follow-up has been consumed.
      if (params.usage) {
        streamingTurn.usage = params.usage
      }
    }
    // Pipeline `streaming` only flips off when there are no more
    // queued user messages waiting to spawn a follow-up sub-turn.
    // The chat-service's `turn-spawn` event will set it back to
    // true if more work is incoming.
    if (conv.queuedInjections.length === 0) {
      conv.streaming = false
      conv.activeTurnId = null
    }
    // A finished cloud turn has no open question left (matters when
    // replaying a log that contains answered questions).
    if (conv.cloud) clearPendingQuestionFor(params.conversationId)
    void refreshHistory()
  }

  function onError(params: {
    conversationId: string
    message: string
    code?: string
  }): void {
    // Route by real conversation id, falling back to the pre-started
    // buffer when the first turn errored before `AiChatStarted`
    // could land (the extension emits the turnId as a placeholder
    // conversationId in that race — neither key matches a real entry).
    const conv =
      conversations[params.conversationId] ?? pendingConversation ?? null
    if (!conv) return
    const streamingTurn = findLastStreamingAssistant(conv)
    if (streamingTurn) {
      streamingTurn.streaming = false
      streamingTurn.error = { message: params.message, code: params.code }
    }
    // An error halts the whole pipeline — the chat-service exits
    // start() without draining further queued messages — so clear
    // the pending list. The corresponding user bubbles stay on
    // screen (un-greyed, with their injectionId cleared) so the
    // user can copy from them or resubmit.
    conv.streaming = false
    conv.activeTurnId = null
    if (conv.queuedInjections.length > 0) {
      const cancelled = new Set(conv.queuedInjections.map((q) => q.userTurnId))
      for (const t of conv.turns) {
        if (t.role === 'user' && cancelled.has(t.id)) t.injectionId = undefined
      }
      conv.queuedInjections = []
    }
  }

  /** Find the most recent assistant turn that's still streaming.
   *  Walks back from the tail because mid-turn injects can leave
   *  queued user bubbles after the in-flight assistant. Returns
   *  null if nothing's currently streaming. */
  function findLastStreamingAssistant(
    conv: ConversationState
  ): RenderedTurn | null {
    for (let i = conv.turns.length - 1; i >= 0; i--) {
      const t = conv.turns[i]!
      if (t.role !== 'assistant') continue
      if (t.streaming) return t
    }
    return null
  }

  function onThinkingDelta(params: {
    conversationId: string
    text: string
  }): void {
    if (!params.conversationId) return
    const conv = conversations[params.conversationId]
    if (!conv) return
    const turn =
      findLastStreamingAssistant(conv) ??
      (conv.turns[conv.turns.length - 1]?.role === 'assistant'
        ? conv.turns[conv.turns.length - 1]
        : null)
    if (!turn || turn.role !== 'assistant') return
    if (!turn.blocks) turn.blocks = []
    // Merge consecutive thinking deltas into one block so the whole
    // reasoning stream reads as a single collapsible panel instead of
    // a row per token.
    const tail = turn.blocks[turn.blocks.length - 1]
    if (tail && tail.kind === 'thinking') {
      tail.text += params.text
      return
    }
    turn.blocks.push({ kind: 'thinking', text: params.text })
  }

  /** A new conversation's generated name. A name the user gave it
   *  meanwhile stays. */
  function onTitle(params: { conversationId: string; title: string }): void {
    const conv = conversations[params.conversationId]
    if (!conv || conv.title) return
    conv.title = params.title
    const item = history.find((h) => h.id === params.conversationId)
    if (item) item.title = params.title
  }

  function onToolActivity(params: {
    conversationId: string
    tool: string
    status: 'running' | 'done' | 'error'
    label?: string
    message: string
    input?: unknown
    output?: unknown
    ruleId?: string
    deploymentId?: string
    error?: string
    sources?: Array<{ url: string; title?: string }>
  }): void {
    // Route strictly by conversationId. Falling back to `currentId`
    // crosstalks multiple concurrent streams into whichever chat the
    // user has open. The extension is now expected to always populate
    // `conversationId` — an empty value here means a bug upstream,
    // better to drop the event than misroute it.
    if (!params.conversationId) return
    const conv = conversations[params.conversationId]
    if (!conv) return
    const turn =
      findLastStreamingAssistant(conv) ??
      (conv.turns[conv.turns.length - 1]?.role === 'assistant'
        ? conv.turns[conv.turns.length - 1]
        : null)
    if (!turn || turn.role !== 'assistant') return
    if (!turn.blocks) turn.blocks = []

    // L4-rule activities (the AI service ran a deployed rule on the
    // server) merge `running → done` into a SINGLE mutating row so
    // they read exactly like a client-side rule tool-call: the row
    // appears pulsating the moment the call lands, then swaps to the
    // expandable INPUT/OUTPUT card in place when the result arrives.
    // Matched by rule identity rather than tool+message because the
    // running and done messages differ (describeStart vs
    // describeDone) — message-based dedupe would split them into two
    // rows. We scan all blocks (not just the tail): a rule eval can
    // interleave with text deltas, so the running row is rarely the
    // immediate predecessor of its own done event.
    const ruleIdentity = ruleActivityIdentity(params)
    if (ruleIdentity) {
      for (let i = turn.blocks.length - 1; i >= 0; i--) {
        const b = turn.blocks[i]
        if (
          b.kind === 'tool-activity' &&
          b.activity.ruleKey === ruleIdentity.ruleKey &&
          b.activity.status === 'running'
        ) {
          // Update in place. `input` may arrive on the running event
          // already; keep whichever is non-undefined so a done event
          // that omits it doesn't blank the card.
          b.activity.status = params.status
          b.activity.message = params.message
          if (params.label !== undefined) b.activity.label = params.label
          if (params.input !== undefined) b.activity.input = params.input
          if (params.output !== undefined) b.activity.output = params.output
          if (params.deploymentId) b.activity.deploymentId = params.deploymentId
          if (params.error !== undefined) b.activity.error = params.error
          return
        }
      }
      turn.blocks.push({
        kind: 'tool-activity',
        activity: {
          tool: params.tool,
          status: params.status,
          label: params.label,
          message: params.message,
          input: params.input,
          output: params.output,
          ruleId: ruleIdentity.ruleName,
          deploymentId: params.deploymentId,
          error: params.error,
          ruleKey: ruleIdentity.ruleKey,
        },
      })
      return
    }

    // Web-search activities merge by tool name (not by message) so
    // the initial empty-message running event and the final "N sources"
    // done event collapse into ONE row. Without this branch the
    // generic dedupe below would split them (different `message`),
    // showing two web-search rows for a single search burst.
    if (params.tool === 'web_search') {
      for (let i = turn.blocks.length - 1; i >= 0; i--) {
        const b = turn.blocks[i]
        if (b.kind === 'tool-activity' && b.activity.tool === 'web_search') {
          b.activity.status = params.status
          if (params.message) b.activity.message = params.message
          if (params.label !== undefined) b.activity.label = params.label
          // One activity per response of the turn (a pause for client
          // tools starts a new one): add to the citations, don't replace.
          if (params.sources !== undefined) {
            b.activity.sources = mergeSources(
              b.activity.sources,
              params.sources
            )
            b.activity.message = sourcesLabel(b.activity.sources!.length)
          }
          if (params.error !== undefined) b.activity.error = params.error
          return
        }
      }
      turn.blocks.push({
        kind: 'tool-activity',
        activity: {
          tool: 'web_search',
          status: params.status,
          label: params.label,
          message: params.message,
          sources: params.sources,
          error: params.error,
        },
      })
      return
    }

    // Status updates:
    //   - Same tool + same message as the tail → treat as a status
    //     update on the existing block (don't push a new row). This
    //     is what swallows a `running → running → done` burst that
    //     keeps re-emitting the same status text. A failed block stays
    //     failed: what follows it is a new attempt.
    //   - Same tool but a new message → the activity is reporting
    //     real progress, so push a new row even if the previous one
    //     is still "running" (it effectively terminates when the next
    //     message arrives).
    //
    // Which rows are worth showing isn't decided here: the bubble
    // leaves out a row that repeats the one above it (`omittedBlocks`).
    const tail = turn.blocks[turn.blocks.length - 1]
    if (
      tail &&
      tail.kind === 'tool-activity' &&
      tail.activity.tool === params.tool &&
      tail.activity.message === params.message &&
      tail.activity.status !== 'error'
    ) {
      tail.activity.status = params.status
      return
    }
    turn.blocks.push({
      kind: 'tool-activity',
      activity: {
        tool: params.tool,
        status: params.status,
        label: params.label,
        message: params.message,
      },
    })
  }

  function onToolCall(params: {
    conversationId: string
    callId: string
    name: string
    argsJson: string
    status: 'pending-approval' | 'running' | 'done' | 'error'
    result?: string
    errorMessage?: string
    /** Original L4 function name (with spaces) for `l4-rules__*` calls;
     *  threaded through from the MCP target map so the row displays
     *  the unsanitised name. */
    ruleFnName?: string
    /** Deployment id parsed from the MCP description trailer. */
    deploymentId?: string
    alwaysAllow?: boolean
  }): void {
    if (
      (params.status === 'done' || params.status === 'error') &&
      pendingQuestionConvByCallId[params.callId]
    ) {
      clearPendingQuestionFor(pendingQuestionConvByCallId[params.callId]!)
    }
    // Status updates for an EXISTING tool call must merge into the
    // block wherever it already lives — not just the latest turn or
    // the named conversation. When the user submits a new message
    // while a tool was awaiting approval, the old assistant turn is
    // no longer the tail; when the dispatcher fires
    // `notifyStatus('error')` before the SSE `tool-call` event has
    // populated callArgs, the conversationId field is empty. Both
    // cases need to find the existing block by callId regardless of
    // its location, otherwise the row gets stuck at its initial
    // status (e.g. "running" → never flips to "error" → pulsating dot
    // never becomes the expandable error card).
    const updateBlock = (block: AssistantBlock): boolean => {
      if (block.kind !== 'tool-call') return false
      if (block.call.callId !== params.callId) return false
      const c = block.call
      c.status = params.status
      if (params.result !== undefined) c.result = params.result
      if (params.errorMessage !== undefined) c.error = params.errorMessage
      if (params.name) c.name = params.name
      if (params.argsJson) c.argsJson = params.argsJson
      if (params.ruleFnName !== undefined) c.ruleFnName = params.ruleFnName
      if (params.deploymentId !== undefined)
        c.deploymentId = params.deploymentId
      if (params.alwaysAllow !== undefined) c.alwaysAllow = params.alwaysAllow
      return true
    }

    // Fast path: the conversation we were told about. Scan all turns,
    // not just the tail.
    if (params.conversationId) {
      const conv = conversations[params.conversationId]
      if (conv) {
        for (const turn of conv.turns) {
          if (turn.role !== 'assistant' || !turn.blocks) continue
          if (turn.blocks.some(updateBlock)) return
        }
      }
    }

    // Fallback: scan every loaded conversation for the block. Picks
    // up late dispatcher status updates whose conversationId field
    // was empty (callArgs not yet populated when notifyStatus fired).
    for (const id in conversations) {
      const conv = conversations[id]
      for (const turn of conv.turns) {
        if (turn.role !== 'assistant' || !turn.blocks) continue
        if (turn.blocks.some(updateBlock)) return
      }
    }

    // No existing block — this is a brand-new tool call, so it must
    // attach to the streaming assistant turn of the named
    // conversation. Walk backwards to find it (mid-turn injects
    // can leave queued user bubbles after the in-flight assistant
    // so the tail isn't always the right target). Without a
    // conversationId or any streaming assistant, the event arrived
    // out of band; drop it rather than spawn an orphan row.
    if (!params.conversationId) return
    const conv = conversations[params.conversationId]
    if (!conv || !conv.turns.length) return
    const target =
      findLastStreamingAssistant(conv) ??
      (conv.turns[conv.turns.length - 1]?.role === 'assistant'
        ? conv.turns[conv.turns.length - 1]!
        : null)
    if (!target || target.role !== 'assistant') return
    if (!target.blocks) target.blocks = []
    target.blocks.push({
      kind: 'tool-call',
      call: {
        callId: params.callId,
        name: params.name,
        argsJson: params.argsJson,
        status: params.status,
        result: params.result,
        error: params.errorMessage,
        ...(params.ruleFnName !== undefined
          ? { ruleFnName: params.ruleFnName }
          : {}),
        ...(params.deploymentId !== undefined
          ? { deploymentId: params.deploymentId }
          : {}),
        ...(params.alwaysAllow !== undefined
          ? { alwaysAllow: params.alwaysAllow }
          : {}),
      },
    })
  }

  function approveTool(
    callId: string,
    decision: 'allow' | 'deny' | 'alwaysAllow'
  ): void {
    // Local chats only: cloud sessions never ask for tool approval.
    const m = getMessenger()
    m?.sendNotification(AiChatApproveTool, HOST_EXTENSION, {
      callId,
      decision,
    })
  }

  function openFileDiff(callId: string): void {
    const m = getMessenger()
    m?.sendNotification(AiFileOpenDiff, HOST_EXTENSION, { callId })
  }

  function openFile(callId: string): void {
    const m = getMessenger()
    m?.sendNotification(AiFileOpen, HOST_EXTENSION, { callId })
  }

  /** First tool call in the current conversation that's awaiting user
   *  approval, or null if none. The bottom action bar reads this so
   *  it can surface Accept/Reject buttons in place of the spinner. */
  function getPendingApproval(): RenderedToolCall | null {
    const conv = getConversation()
    return conv ? pendingApprovalIn(conv) : null
  }

  function pendingApprovalIn(conv: ConversationState): RenderedToolCall | null {
    // Cloud sessions never ask for tool approval.
    if (conv.cloud) return null
    for (const turn of conv.turns) {
      if (turn.role !== 'assistant' || !turn.blocks) continue
      for (const block of turn.blocks) {
        if (
          block.kind === 'tool-call' &&
          block.call.status === 'pending-approval'
        ) {
          return block.call
        }
      }
    }
    return null
  }

  function onUsageUpdate(params: {
    used: number
    limit: number
    blockOnOverage: boolean
  }): void {
    usedToday = params.used
    dailyLimit = params.limit
    blockOnOverage = params.blockOnOverage
  }

  function onAuthStatus(params: { signedIn: boolean }): void {
    const prevSignedIn = signedIn
    signedIn = params.signedIn
    // Auth flips (sign in, sign out, user swap) invalidate the cached
    // history list — it was scoped to the previous user's on-disk
    // folder. Drop any currently-loaded conversation too: if it
    // belonged to the previous user it would now 404 on reload, and
    // leaving its rendered messages on screen under a different
    // identity is exactly the cross-user leak we're guarding against.
    //
    // Reset to a fresh-chat view explicitly — clearing only
    // `currentId` would leave a stale `pendingConversation` buffer or
    // an active `deploymentBinding` ("Use in chat") in place, so the
    // panel would still render the previous session's deployment
    // banner / empty-state after signing back in. Also wipe the
    // in-memory conversation cache so a stale id never resurfaces.
    if (prevSignedIn !== params.signedIn) {
      newConversation()
      for (const k of Object.keys(conversations)) delete conversations[k]
      for (const k of Object.keys(pendingQuestionsByConv))
        delete pendingQuestionsByConv[k]
      for (const k of Object.keys(pendingQuestionConvByCallId))
        delete pendingQuestionConvByCallId[k]
      void refreshHistory()
      // The usage tracker is per-user too. Clear it on the auth flip so
      // the previous account's token count doesn't linger under the new
      // identity until the next usage poll (up to 30s away). The poll
      // repopulates it with the new user's real figures.
      usedToday = 0
      dailyLimit = 0
      blockOnOverage = false
      cloudHistory = []
      for (const k of Object.keys(cloudGit)) delete cloudGit[k]
      if (params.signedIn && cloudEnabled) void refreshCloudHistory(true)
    }
  }

  function onActiveFile(params: {
    uri: string | null
    name: string | null
    path: string | null
    inWorkspace: boolean
  }): void {
    activeFile = {
      name: params.name,
      path: params.path,
      inWorkspace: params.inWorkspace,
    }
  }

  function toggleIncludeActiveFile(): void {
    includeActiveFile = !includeActiveFile
  }

  /** Force the "attach active file" chip on or off. Used by the Get
   *  Started seed flows to switch the chip *off* once a document
   *  attachment lands — otherwise the user accidentally ships both
   *  their current editor file AND the seed document, doubling up
   *  the context budget for nearly the same information. */
  function setIncludeActiveFile(value: boolean): void {
    includeActiveFile = value
  }

  function onAskUser(params: {
    conversationId: string
    callId: string
    question: string
    choices?: string[]
  }): void {
    // Route strictly by the conversation the call belongs to. The
    // extension populates `conversationId` from its callArgs map, so
    // an empty value signals a bug upstream — drop the event rather
    // than attach the card to an unrelated chat. If the user has
    // flipped conversations, the card will materialize as soon as
    // they navigate back.
    if (!params.conversationId) return
    pendingQuestionsByConv[params.conversationId] = {
      callId: params.callId,
      question: params.question,
      choices: params.choices,
    }
    pendingQuestionConvByCallId[params.callId] = params.conversationId
  }

  function answerQuestion(answer: string): void {
    // Answer the card attached to the *currently-viewed* conversation
    // — the same one `pendingQuestion` surfaces to MessageList. If
    // the user is looking at a different chat, there's no card on
    // screen, so answering via this path is a no-op.
    if (!currentId) return
    const q = pendingQuestionsByConv[currentId]
    if (!q) return
    clearPendingQuestionFor(currentId)
    const conv = conversations[currentId]
    if (conv?.cloud?.sessionId) {
      void cloudCommand(conv, { type: 'answer', callId: q.callId, answer })
      return
    }
    const m = getMessenger()
    m?.sendNotification(AiChatAnswerUser, HOST_EXTENSION, {
      callId: q.callId,
      answer,
    })
  }

  function usageSubscribe(): void {
    const m = getMessenger()
    m?.sendNotification(AiUsageSubscribe, HOST_EXTENSION, undefined as never)
  }

  function usageUnsubscribe(): void {
    const m = getMessenger()
    m?.sendNotification(AiUsageUnsubscribe, HOST_EXTENSION, undefined as never)
  }

  function setDraft(text: string): void {
    if (currentId) draftsByConv[currentId] = text
    else pendingDraft = text
  }

  /**
   * Write the draft from an external source (seed button, right-click
   * command, host notification) and bump `draftSeedVersion` so the
   * chat-input effect picks it up on the next tick. Use this instead
   * of `setDraft` whenever the caller is NOT the textarea's own
   * oninput — `setDraft` skips the version bump specifically to keep
   * keystrokes off the sync path.
   *
   * `instructions` go with the first prompt of a new conversation only;
   * a draft without them drops those of the draft it replaces.
   */
  function seedDraft(text: string, instructions?: LeadingBlock): void {
    if (currentId) draftsByConv[currentId] = text
    else {
      pendingDraft = text
      pendingInstructions = instructions ?? null
    }
    draftSeedVersion++
  }

  function removeInstructions(): void {
    pendingInstructions = null
  }

  function getDraft(): string {
    if (currentId) return draftsByConv[currentId] ?? ''
    return pendingDraft
  }

  /** Stage an attachment the caller already assembled (e.g. the Render
   *  tab's saved drafting-policy file), rather than going through the
   *  native picker. Mirrors what {@link pickAttachment} does on success. */
  function attachExternal(att: AiChatAttachment): void {
    stagedAttachments = [...stagedAttachments, att]
  }

  async function getPermissions(): Promise<
    Record<AiPermissionCategory, AiPermissionValue>
  > {
    const m = getMessenger()
    const empty = {
      'fs.read': 'always',
      'fs.edit': 'always',
      'fs.move': 'ask',
      'fs.delete': 'always',
      'l4.evaluate': 'always',
      'l4.refactor': 'always',
      'mcp.l4Rules': 'always',
      'mcp.vscode': 'ask',
      'web.fetch': 'always',
      'meta.askUser': 'always',
    } as Record<AiPermissionCategory, AiPermissionValue>
    if (!m) return empty
    try {
      const res = await m.sendRequest(
        AiPermissionsGet,
        HOST_EXTENSION,
        undefined as never
      )
      return res.values
    } catch {
      return empty
    }
  }

  function setPermission(
    category: AiPermissionCategory,
    value: AiPermissionValue
  ): void {
    const m = getMessenger()
    m?.sendNotification(AiPermissionsSet, HOST_EXTENSION, { category, value })
  }

  /** The MCP servers section's state, pushed by the extension on every
   *  change ({@link onMcpServersChanged}); null until first loaded. */
  let mcp = $state<AiMcpServersState | null>(null)

  async function refreshMcpServers(): Promise<void> {
    const m = getMessenger()
    if (!m) return
    try {
      mcp = await m.sendRequest(
        AiMcpServersGet,
        HOST_EXTENSION,
        undefined as never
      )
    } catch {
      // keep the last state
    }
  }

  function onMcpServersChanged(state: AiMcpServersState): void {
    mcp = state
  }

  /** "Import from VS Code…": a pick list in VS Code. */
  async function importMcpServers(): Promise<void> {
    const m = getMessenger()
    if (!m) return
    try {
      await m.sendRequest(AiMcpServerImport, HOST_EXTENSION, undefined as never)
    } catch {
      // the extension reports failures as notifications
    }
  }

  function setMcpAllEnabled(enabled: boolean): void {
    if (mcp) mcp.allEnabled = enabled
    getMessenger()?.sendNotification(AiMcpAllSetEnabled, HOST_EXTENSION, {
      enabled,
    })
  }

  function setMcpServerEnabled(id: string, enabled: boolean): void {
    // Shown at once; the extension's push brings the connect's outcome.
    const server = mcp?.servers.find((s) => s.id === id)
    if (server) {
      server.enabled = enabled
      server.status = enabled ? 'connecting' : 'stopped'
    }
    getMessenger()?.sendNotification(AiMcpServerSetEnabled, HOST_EXTENSION, {
      id,
      enabled,
    })
  }

  /** `connect`: Sign in / retry / Reconnect; `remove` asks first. The
   *  outcome arrives as a pushed state, failures as notifications. */
  async function mcpServerAction(
    id: string,
    action: 'connect' | 'remove'
  ): Promise<void> {
    const m = getMessenger()
    if (!m) return
    try {
      await m.sendRequest(AiMcpServerAction, HOST_EXTENSION, { id, action })
    } catch {
      // the extension reports failures as notifications
    }
  }

  function setMcpToolEnabled(
    serverId: string,
    toolName: string,
    enabled: boolean
  ): void {
    const tool = mcp?.servers
      .find((s) => s.id === serverId)
      ?.tools.find((t) => t.name === toolName)
    if (tool) tool.enabled = enabled
    getMessenger()?.sendNotification(AiMcpToolSetEnabled, HOST_EXTENSION, {
      serverId,
      toolName,
      enabled,
    })
  }

  /** Add a server; true once it is added (it then connects in the
   *  background). A name in use asks in a VS Code dialog. */
  async function addMcpServer(input: {
    name: string
    transport: 'http' | 'sse' | 'stdio'
    url?: string
    command?: string
    bearerToken?: string
  }): Promise<boolean> {
    const m = getMessenger()
    if (!m) return false
    try {
      return (await m.sendRequest(AiMcpServerAdd, HOST_EXTENSION, input)).ok
    } catch {
      return false
    }
  }

  /** Pop the extension's native file picker for an attachment. Returns
   *  `{ ok: true }` when the staged list gained a file, or `{ ok: false,
   *   note }` when the user cancelled / the file was rejected (too big,
   *  unsupported type, etc.) so callers can surface a friendly note. */
  async function pickAttachment(
    accept: 'any' | 'text-or-pdf' | 'spreadsheet'
  ): Promise<{ ok: boolean; note?: string }> {
    const m = getMessenger()
    if (!m) return { ok: false }
    try {
      const res = await m.sendRequest(AiChatPickAttachment, HOST_EXTENSION, {
        accept,
      })
      if (res.attachment) {
        stagedAttachments = [...stagedAttachments, res.attachment]
        return { ok: true }
      }
      return { ok: false, note: res.note }
    } catch (err) {
      return {
        ok: false,
        note: err instanceof Error ? err.message : String(err),
      }
    }
  }

  /** Ask the host whether it can record from a microphone. */
  async function refreshDictationStatus(): Promise<void> {
    const m = getMessenger()
    if (!m) return
    try {
      const res = await m.sendRequest(
        AiDictationStatus,
        HOST_EXTENSION,
        undefined as never
      )
      dictationAvailable = res?.available === true
      if (res?.maxSeconds) dictationMaxSeconds = res.maxSeconds
    } catch {
      dictationAvailable = false
    }
  }

  /** Start recording. `{ ok: false, note }` carries a reason to show
   *  the user (no microphone, permission denied, …). */
  async function startDictation(): Promise<{ ok: boolean; note?: string }> {
    const m = getMessenger()
    if (!m || dictationPhase !== 'idle') return { ok: false }
    dictationPhase = 'starting'
    try {
      const res = await m.sendRequest(
        AiDictationStart,
        HOST_EXTENSION,
        undefined as never
      )
      if (res?.error) {
        dictationPhase = 'idle'
        return { ok: false, note: res.error }
      }
      dictationPhase = 'recording'
      return { ok: true }
    } catch (err) {
      dictationPhase = 'idle'
      return {
        ok: false,
        note: err instanceof Error ? err.message : String(err),
      }
    }
  }

  /** Stop recording and transcribe. Resolves with the transcript
   *  (empty when nothing intelligible was said) or a `note` explaining
   *  why there isn't one. No-op unless a recording is running. */
  async function stopDictation(): Promise<{ text?: string; note?: string }> {
    const m = getMessenger()
    if (!m || dictationPhase !== 'recording') return {}
    dictationPhase = 'transcribing'
    try {
      // A deployment-bound chat's dictation is metered against that
      // deployment, same as its turns.
      const res = await m.sendRequest(AiDictationStop, HOST_EXTENSION, {
        ...(deploymentBinding
          ? { apiBaseUrl: deploymentBinding.apiBaseUrl }
          : {}),
      })
      if (res?.error) return { note: res.error }
      return { text: res?.text ?? '' }
    } catch (err) {
      return { note: err instanceof Error ? err.message : String(err) }
    } finally {
      dictationPhase = 'idle'
    }
  }

  /** Stop recording and discard the clip. */
  function cancelDictation(): void {
    if (dictationPhase !== 'recording') return
    const m = getMessenger()
    m?.sendNotification(AiDictationCancel, HOST_EXTENSION, undefined as never)
    dictationPhase = 'idle'
  }

  function removeAttachment(index: number): void {
    stagedAttachments = stagedAttachments.filter((_, i) => i !== index)
  }

  function previewAttachment(att: AiChatAttachment): void {
    const m = getMessenger()
    m?.sendNotification(AiChatPreviewAttachment, HOST_EXTENSION, {
      name: att.name,
      mediaType: att.mediaType,
      dataBase64: att.dataBase64,
    })
  }

  async function searchMentions(query: string): Promise<AiMentionCandidate[]> {
    const m = getMessenger()
    if (!m) return []
    try {
      const res = await m.sendRequest(AiMentionSearch, HOST_EXTENSION, {
        query,
      })
      return res.items
    } catch {
      return []
    }
  }

  // ── Cloud sessions ─────────────────────────────────

  function newTurnId(): string {
    return `turn_${Date.now()}_${Math.random().toString(36).slice(2, 10)}`
  }

  function newBubbleId(prefix: string): string {
    return `${prefix}:${Date.now()}:${Math.random().toString(36).slice(2, 8)}`
  }

  /** Send a command to a conversation's session; failures show in the
   *  cloud banner (and on the reply bubble for a new prompt). */
  async function cloudCommand(
    conv: ConversationState,
    command: AiCloudCommandPayload
  ): Promise<boolean> {
    const m = getMessenger()
    const sessionId = conv.cloud?.sessionId
    if (!m || !sessionId) return false
    let res: { ok: boolean; error?: string; state?: AiCloudSessionState }
    try {
      res = await m.sendRequest(AiCloudCommand, HOST_EXTENSION, {
        sessionId,
        command,
      })
    } catch (err) {
      res = { ok: false, error: err instanceof Error ? err.message : '' }
    }
    if (!conv.cloud) return res.ok
    if (conv.cloud.progress === 'adding-files') conv.cloud.progress = null
    if (res.ok) {
      if (res.state) conv.cloud.state = res.state
      return true
    }
    const error = res.error || 'The cloud session did not accept that.'
    if (command.type === 'message') {
      // A message that wasn't taken ends its turn with the error, as a
      // local chat's failed turn does.
      const reply = conv.turns.find(
        (t) => t.role === 'assistant' && t.turnId === command.turnId
      )
      if (reply) {
        reply.streaming = false
        reply.error = { message: error, code: 'cloud_command' }
      }
      conv.streaming = false
      conv.activeTurnId = null
    } else {
      notifyCloudError(error)
    }
    return false
  }

  /** A prompt in an existing cloud conversation: a `message`
   *  command, or `inject` while a turn runs. */
  function sendToCloudSession(
    conv: ConversationState,
    text: string,
    mentions: AiChatStartParams['mentions'] = []
  ): void {
    if (stagedAttachments.length > 0) {
      notifyCloudError(
        'Attachments can only be added when a cloud session starts.'
      )
      return
    }
    // The prompt's @-mentioned files (and the active file, when its
    // chip is on) are added to the session first.
    const withFile =
      includeActiveFile && activeFile.path && activeFile.name
        ? { name: activeFile.name, path: activeFile.path }
        : undefined
    const refs = {
      mentions: mentions.map((x) => ({ kind: x.kind, label: x.label })),
      includeActiveFile: !!withFile,
      ...(withFile ? { activeFile: withFile } : {}),
    }
    const chips: UserTurnChip[] = withFile
      ? [{ kind: 'active-file', ...withFile }]
      : []
    if (withFile) includeActiveFile = false
    dropTrailingErroredAssistantTurns(conv)
    const userTurnId = newBubbleId('user')
    if (conv.streaming && conv.activeTurnId) {
      const injectionId = `inj_${Date.now()}_${Math.random().toString(36).slice(2, 10)}`
      conv.turns.push({
        id: userTurnId,
        role: 'user',
        content: text,
        injectionId,
        cloudTurnId: conv.activeTurnId,
        ...(chips.length > 0 ? { chips } : {}),
      })
      conv.queuedInjections.push({ injectionId, userTurnId })
      void cloudCommand(conv, {
        type: 'inject',
        turnId: conv.activeTurnId,
        injectionId,
        text,
        ...refs,
      }).then((ok) => {
        if (ok) return
        conv.queuedInjections = conv.queuedInjections.filter(
          (q) => q.injectionId !== injectionId
        )
        const bubble = conv.turns.find((t) => t.id === userTurnId)
        if (bubble) bubble.injectionId = undefined
      })
    } else {
      for (const t of conv.turns) cancelInflightToolCalls(t)
      const turnId = newTurnId()
      conv.turns.push({
        id: userTurnId,
        role: 'user',
        content: text,
        cloudTurnId: turnId,
        ...(chips.length > 0 ? { chips } : {}),
      })
      conv.turns.push({
        id: newBubbleId('asst'),
        turnId,
        role: 'assistant',
        content: '',
        streaming: true,
        blocks: [],
      })
      conv.streaming = true
      conv.activeTurnId = turnId
      void cloudCommand(conv, { type: 'message', turnId, text, ...refs })
    }
    clearCurrentDraft()
    if (currentId) clearPendingQuestionFor(currentId)
  }

  /** Whether "Run in cloud" applies: a fresh chat (or a cloud start
   *  that failed before its session existed). */
  function canRunInCloud(): boolean {
    if (!cloudEnabled || deploymentBinding) return false
    if (currentId) return false
    const conv = pendingConversation
    return !conv || conv.turns.length === 0 || (!!conv.cloud && !conv.streaming)
  }

  /** "Run in cloud": start a new cloud session with this
   *  prompt. The extension gathers the files, creates and starts the
   *  session, and reports progress; the conversation is keyed
   *  `cloud:<sessionId>` once the session exists. */
  async function sendCloud(
    text: string,
    mentions: AiChatStartParams['mentions'] = []
  ): Promise<void> {
    const m = getMessenger()
    if (!m || !text.trim() || !cloudEnabled) return
    if (currentId) newConversation()
    const conv = ensureCurrent()
    const cloud = (conv.cloud ??= newCloudInfo('', 'starting'))
    cloud.progress = 'uploading'
    dropTrailingErroredAssistantTurns(conv)
    const withFile =
      includeActiveFile && activeFile.path && activeFile.name
        ? { name: activeFile.name, path: activeFile.path }
        : undefined
    const turnId = newTurnId()
    const chips: UserTurnChip[] = stagedAttachments.map((a) => ({
      kind: a.kind,
      name: a.name,
    }))
    if (withFile) chips.push({ kind: 'active-file', ...withFile })
    conv.turns.push({
      id: newBubbleId('user'),
      role: 'user',
      content: text,
      cloudTurnId: turnId,
      ...(chips.length > 0 ? { chips } : {}),
    })
    conv.turns.push({
      id: newBubbleId('asst'),
      turnId,
      role: 'assistant',
      content: '',
      streaming: true,
      blocks: [],
    })
    conv.streaming = true
    conv.activeTurnId = turnId
    m.sendNotification(AiCloudRun, HOST_EXTENSION, {
      turnId,
      text,
      mentions: mentions.map((x) => ({ kind: x.kind, label: x.label })),
      attachments: stagedAttachments.map((a) => ({
        kind: a.kind,
        name: a.name,
        mediaType: a.mediaType,
        dataBase64: a.dataBase64,
      })),
      includeActiveFile: !!withFile,
      ...(withFile ? { activeFile: withFile } : {}),
    })
    stagedAttachments = []
    if (withFile) includeActiveFile = false
    clearCurrentDraft()
  }

  function onCloudProgress(params: {
    turnId: string
    sessionId?: string
    phase: AiCloudStartPhase
    error?: string
    mcpServers?: string[]
    fileCount?: number
    title?: string
  }): void {
    const conv =
      pendingConversation?.activeTurnId === params.turnId
        ? pendingConversation
        : params.sessionId
          ? conversations[cloudConversationId(params.sessionId)]
          : Object.values(conversations).find(
              (c) => c.activeTurnId === params.turnId
            )
    if (!conv?.cloud) return
    if (params.sessionId && !conv.cloud.sessionId) {
      // The session exists: key the conversation by it.
      const key = cloudConversationId(params.sessionId)
      conv.id = key
      conv.cloud.sessionId = params.sessionId
      conversations[key] = conv
      if (pendingConversation === conv) {
        pendingConversation = null
        if (currentId === null) currentId = key
      }
    }
    if (params.mcpServers) conv.cloud.mcpServers = params.mcpServers
    if (params.title) conv.title = params.title
    if (params.phase === 'error') {
      conv.cloud.progress = null
      const reply = conv.turns.find(
        (t) => t.role === 'assistant' && t.turnId === params.turnId
      )
      if (reply) {
        reply.streaming = false
        reply.error = {
          message: params.error || 'The cloud session could not start.',
          code: 'cloud_start',
        }
      }
      conv.streaming = false
      conv.activeTurnId = null
      return
    }
    if (params.phase === 'adding-files') {
      conv.cloud.progress = 'adding-files'
      conv.cloud.addingFiles = params.fileCount ?? 0
      return
    }
    conv.cloud.progress = params.phase === 'ready' ? null : params.phase
    if (params.phase === 'starting') conv.cloud.state = 'starting'
    if (params.phase === 'ready') void refreshCloudHistory(true)
  }

  /** Open a cloud conversation: its event log is replayed from the
   *  start, and polling continues while it runs. */
  async function loadCloudConversation(sessionId: string): Promise<void> {
    const m = getMessenger()
    if (!m) return
    const key = cloudConversationId(sessionId)
    const summary = cloudHistory.find((s) => s.sessionId === sessionId)
    // Always rebuild from the log: the replay would otherwise add to
    // what is already on screen.
    conversations[key] = {
      id: key,
      title: summary?.title ?? null,
      turns: [],
      streaming: false,
      activeTurnId: null,
      queuedInjections: [],
      cloud: {
        ...newCloudInfo(sessionId, summary?.state ?? 'sleeping'),
        loading: true,
      },
    }
    clearPendingQuestionFor(key)
    currentId = key
    includeActiveFile = false
    deploymentBinding = null
    let res: {
      ok: boolean
      error?: string
      state?: AiCloudSessionState
      title?: string
      mcpServers?: string[]
      mcpSignIn?: string[]
    }
    try {
      res = await m.sendRequest(AiCloudOpen, HOST_EXTENSION, { sessionId })
    } catch (err) {
      res = { ok: false, error: err instanceof Error ? err.message : '' }
    }
    const conv = conversations[key]
    if (!conv?.cloud) return
    conv.cloud.loading = false
    if (res.ok) {
      if (res.state) conv.cloud.state = res.state
      if (res.title) conv.title = res.title
      if (res.mcpServers) conv.cloud.mcpServers = res.mcpServers
      if (res.mcpSignIn) conv.cloud.mcpSignIn = res.mcpSignIn
    } else {
      notifyCloudError(res.error || 'Could not open the cloud session.')
    }
    void refreshCloudGit(sessionId)
  }

  function onCloudConfig(params: { enabled: boolean }): void {
    cloudEnabled = params.enabled
    if (cloudEnabled) void refreshCloudHistory(false)
  }

  function updateCloudHistoryState(
    sessionId: string,
    state: AiCloudSessionState
  ): void {
    const row = cloudHistory.find((s) => s.sessionId === sessionId)
    if (row) row.state = state
  }

  function onCloudEvent(params: {
    conversationId: string
    sessionId: string
    replay: boolean
    event: AiCloudEventPayload
  }): void {
    const { event } = params
    // A replayed state is the log's, not the session's.
    if (event.type === 'session-state' && !params.replay) {
      updateCloudHistoryState(params.sessionId, event.state)
    }
    const conv = conversations[params.conversationId]
    if (!conv) return
    const { question } = applyCloudEvent(conv, event)
    if (question)
      onAskUser({ conversationId: params.conversationId, ...question })
    if (
      event.type === 'git-committed' ||
      event.type === 'rolled-back' ||
      event.type === 'local-merged'
    ) {
      void refreshCloudGit(params.sessionId)
    }
  }

  function onCloudState(params: {
    sessionId: string
    state: AiCloudSessionState | 'gone'
  }): void {
    const conv = conversations[cloudConversationId(params.sessionId)]
    if (params.state === 'gone') {
      cloudHistory = cloudHistory.filter(
        (s) => s.sessionId !== params.sessionId
      )
      if (conv?.cloud) {
        conv.cloud.state = 'gone'
        // Not found: deleted, or of another organisation than the one
        // signed in (the Sessions API keeps each organisation's apart).
        notifyCloudError(
          'This cloud session was not found. It was deleted, or it belongs to another organisation: switch organisation in Legalese Cloud to open it.'
        )
      }
      return
    }
    updateCloudHistoryState(params.sessionId, params.state)
    if (conv?.cloud) conv.cloud.state = params.state
  }

  /** The cloud part of the history: cached first, then fresh. */
  async function refreshCloudHistory(refresh: boolean): Promise<void> {
    const m = getMessenger()
    if (!m || !cloudEnabled) return
    try {
      if (!refresh || cloudHistory.length === 0) {
        const cached = await m.sendRequest(AiCloudSessionList, HOST_EXTENSION, {
          refresh: false,
        })
        cloudHistory = cached.items
      }
      if (refresh) {
        const fresh = await m.sendRequest(AiCloudSessionList, HOST_EXTENSION, {
          refresh: true,
        })
        cloudHistory = fresh.items
      }
    } catch {
      // keep what we have
    }
  }

  /** Rollback / restore for the assistant turn at `index`. */
  function rollbackOfferAt(index: number): RollbackOffer | null {
    const conv = getConversation()
    return conv ? rollbackOffer(conv, index) : null
  }

  /** A failed cloud action, as a VS Code notification (the chat isn't
   *  the place for it). */
  function notifyCloudError(message: string): void {
    getMessenger()?.sendNotification(ShowNotification, HOST_EXTENSION, {
      type: 'error',
      message,
    })
  }

  async function rollbackCloudTurn(offer: RollbackOffer): Promise<void> {
    const m = getMessenger()
    const conv = getConversation()
    const sessionId = conv?.cloud?.sessionId
    if (!m || !conv?.cloud || !sessionId) return
    try {
      const res = await m.sendRequest(AiCloudRollback, HOST_EXTENSION, {
        sessionId,
        turnId: offer.turnId,
        undoesLaterTurns: offer.undoesLaterTurns,
        undoesLocalSync: offer.undoesLocalSync,
      })
      if (!res.ok && !res.cancelled) {
        notifyCloudError(res.error || 'The rollback was not accepted.')
      }
    } catch (err) {
      notifyCloudError(err instanceof Error ? err.message : 'Rollback failed.')
    }
  }

  async function stopCloud(): Promise<void> {
    const m = getMessenger()
    const conv = getConversation()
    const sessionId = conv?.cloud?.sessionId
    if (!m || !conv?.cloud || !sessionId) return
    try {
      const res = await m.sendRequest(AiCloudStop, HOST_EXTENSION, {
        sessionId,
      })
      if (res.ok) {
        if (res.state) conv.cloud.state = res.state
      } else {
        notifyCloudError(res.error || 'Could not stop the session.')
      }
    } catch (err) {
      notifyCloudError(err instanceof Error ? err.message : 'Stop failed.')
    }
  }

  /** Sign in to an MCP server of the current cloud session (an amber
   *  chip); the extension then sends the session the new
   *  credentials and reports the servers still needing one. */
  async function signInCloudMcp(server: string): Promise<void> {
    const m = getMessenger()
    const cloud = getConversation()?.cloud
    if (!m || !cloud?.sessionId || cloud.mcpSigningIn) return
    cloud.mcpSigningIn = server
    try {
      const res = await m.sendRequest(AiCloudMcpSignIn, HOST_EXTENSION, {
        sessionId: cloud.sessionId,
        server,
      })
      if (!res.ok) {
        notifyCloudError(res.error || `Signing in to ${server} failed.`)
      }
    } catch (err) {
      notifyCloudError(
        err instanceof Error ? err.message : `Signing in to ${server} failed.`
      )
    } finally {
      cloud.mcpSigningIn = null
    }
  }

  function onCloudMcpSignIn(params: {
    sessionId: string
    servers: string[]
  }): void {
    const conv = conversations[cloudConversationId(params.sessionId)]
    if (conv?.cloud) conv.cloud.mcpSignIn = params.servers
  }

  async function refreshCloudGit(sessionId: string): Promise<void> {
    const m = getMessenger()
    if (!m || !cloudEnabled) return
    try {
      cloudGit[sessionId] = await m.sendRequest(
        AiCloudGitStatusRequest,
        HOST_EXTENSION,
        { sessionId }
      )
    } catch {
      // leave the last status
    }
  }

  /** The prompt field's Clone / Sync button. */
  /** The session whose Clone / Sync is running: one at a time, and its
   *  buttons (header, Files changed boxes) show it. */
  let cloudGitBusySession = $state<string | null>(null)

  async function cloudGitAction(): Promise<void> {
    const m = getMessenger()
    const conv = getConversation()
    const sessionId = conv?.cloud?.sessionId
    if (!m || !conv?.cloud || !sessionId) return
    // The button is disabled until then.
    if (!canCloneOrSync(conv.cloud) || cloudGitBusySession) return
    const status = cloudGit[sessionId]
    const action = status?.kind === 'cloned' ? 'sync' : 'clone'
    cloudGitBusySession = sessionId
    try {
      const res = await m.sendRequest(AiCloudGitAction, HOST_EXTENSION, {
        sessionId,
        action,
      })
      cloudGit[sessionId] = res.status
      if (res.error) notifyCloudError(res.error)
    } catch (err) {
      notifyCloudError(err instanceof Error ? err.message : 'Git failed.')
    } finally {
      cloudGitBusySession = null
    }
  }

  function onCloudReveal(params: { sessionId: string }): void {
    void loadConversation(cloudConversationId(params.sessionId))
  }

  return {
    // Reactive state exposed for components.
    get currentId() {
      return currentId
    },
    get current() {
      return getConversation()
    },
    get history() {
      return history
    },
    get usedToday() {
      return usedToday
    },
    get dailyLimit() {
      return dailyLimit
    },
    get blockOnOverage() {
      return blockOnOverage
    },
    get signedIn() {
      return signedIn
    },
    get deploymentBinding() {
      return deploymentBinding
    },
    get activeFile() {
      return activeFile
    },
    get includeActiveFile() {
      return includeActiveFile
    },
    get pendingQuestion() {
      // Surface only the card for the *current* conversation so the
      // user never sees a question belonging to a different chat they
      // flipped through. Other conversations' cards stay in the
      // bucket and re-appear when the user navigates back.
      if (!currentId) return null
      return pendingQuestionsByConv[currentId] ?? null
    },
    /** True while the current conversation has either an in-flight
     *  stream OR queued user messages still waiting to be folded
     *  into the model request. Drives the per-turn usage badge and
     *  the "Files changed" review card on completed assistant
     *  bubbles — both stay hidden until the whole pipeline settles
     *  so the user doesn't see a "turn complete" badge in the
     *  middle of a multi-message exchange. */
    get pipelineActive() {
      const conv = getConversation()
      if (!conv) return false
      return conv.streaming || conv.queuedInjections.length > 0
    },
    /** Ids of conversations with an in-flight stream. The history
     *  panel renders a spinner on these rows so the user can see at
     *  a glance that a chat is still burning tokens even when it
     *  isn't the currently-focused one — defence against silent
     *  "ghost session" token spend. */
    get streamingConversationIds() {
      const ids: string[] = []
      for (const key of Object.keys(conversations)) {
        const conv = conversations[key]
        if (!conv) continue
        if (conv.streaming && conv.id) ids.push(conv.id)
      }
      return ids
    },
    /** Local conversations waiting for the user: a tool approval or a
     *  `meta__ask_user` question. (A cloud session shows it through its
     *  state.) */
    get waitingConversationIds() {
      const ids: string[] = []
      for (const [key, conv] of Object.entries(conversations)) {
        if (!conv?.id || conv.cloud) continue
        const asking =
          !!pendingQuestionsByConv[key] || !!pendingQuestionsByConv[conv.id]
        if (asking || pendingApprovalIn(conv)) ids.push(conv.id)
      }
      return ids
    },
    get stagedAttachments() {
      return stagedAttachments
    },
    get cloudEnabled() {
      return cloudEnabled
    },
    /** Local and cloud conversations, most recent first. */
    get historyEntries(): HistoryEntry[] {
      return mergeHistory(history, cloudEnabled ? cloudHistory : [])
    },
    get canRunInCloud() {
      return canRunInCloud()
    },
    /** Clone / Sync is available: the first turn is committed. */
    get cloudGitBusy(): boolean {
      const sid = getConversation()?.cloud?.sessionId
      return !!sid && cloudGitBusySession === sid
    },
    get cloudGitReady(): boolean {
      return canCloneOrSync(getConversation()?.cloud)
    },
    /** Clone / Sync state of the current cloud conversation. */
    get cloudGitStatus(): AiCloudGitStatus | null {
      const sid = getConversation()?.cloud?.sessionId
      return sid ? (cloudGit[sid] ?? null) : null
    },
    sendCloud,
    refreshCloudHistory,
    rollbackOfferAt,
    rollbackCloudTurn,
    stopCloud,
    signInCloudMcp,
    onCloudMcpSignIn,
    cloudGitAction,
    onCloudConfig,
    onCloudEvent,
    onCloudState,
    onCloudProgress,
    onCloudReveal,
    pickAttachment,
    removeAttachment,
    previewAttachment,
    get dictationAvailable() {
      return dictationAvailable
    },
    get dictationMaxSeconds() {
      return dictationMaxSeconds
    },
    get dictationPhase() {
      return dictationPhase
    },
    refreshDictationStatus,
    startDictation,
    stopDictation,
    cancelDictation,
    toggleIncludeActiveFile,
    setIncludeActiveFile,
    answerQuestion,
    getPermissions,
    setPermission,
    get mcp() {
      return mcp
    },
    refreshMcpServers,
    onMcpServersChanged,
    importMcpServers,
    setMcpServerEnabled,
    setMcpAllEnabled,
    mcpServerAction,
    setMcpToolEnabled,
    addMcpServer,
    // Actions.
    refreshHistory,
    loadConversation,
    deleteConversation,
    archiveConversation,
    onConversationRemoved,
    renameConversation,
    get currentTitle() {
      return currentTitle()
    },
    newConversation,
    startDeploymentChat,
    send,
    continueTurn,
    abort,
    usageSubscribe,
    usageUnsubscribe,
    setDraft,
    seedDraft,
    removeInstructions,
    getDraft,
    get stagedInstructions() {
      return currentId || deploymentBinding ? null : pendingInstructions
    },
    attachExternal,
    get draftSeedVersion() {
      return draftSeedVersion
    },
    searchMentions,
    approveTool,
    openFileDiff,
    openFile,
    get pendingApproval() {
      return getPendingApproval()
    },
    // Event handlers — wired into the messenger from the top-level panel.
    onStarted,
    onTextDelta,
    onThinkingDelta,
    onTitle,
    onDone,
    onError,
    onToolCall,
    onToolActivity,
    onTurnSpawn,
    onQueueConsumed,
    onUsageUpdate,
    onAuthStatus,
    onActiveFile,
    onAskUser,
  }
}

/** Where a dictation is in its life: `starting` covers the moment
 *  between the click and the microphone going live. */
export type DictationPhase = 'idle' | 'starting' | 'recording' | 'transcribing'

export type AiChatStore = {
  readonly currentId: string | null
  readonly current: ConversationState | null
  readonly history: AiConversationSummary[]
  readonly usedToday: number
  readonly dailyLimit: number
  readonly blockOnOverage: boolean
  readonly signedIn: boolean
  readonly deploymentBinding: {
    deploymentId: string
    apiBaseUrl: string
    intendedUse?: string
  } | null
  readonly activeFile: ActiveFileInfo
  readonly includeActiveFile: boolean
  readonly pendingQuestion: PendingQuestion | null
  readonly pipelineActive: boolean
  readonly streamingConversationIds: string[]
  readonly waitingConversationIds: string[]
  toggleIncludeActiveFile: () => void
  setIncludeActiveFile: (value: boolean) => void
  answerQuestion: (answer: string) => void
  readonly stagedAttachments: AiChatAttachment[]
  readonly cloudEnabled: boolean
  readonly historyEntries: HistoryEntry[]
  readonly canRunInCloud: boolean
  readonly cloudGitStatus: AiCloudGitStatus | null
  readonly cloudGitReady: boolean
  readonly cloudGitBusy: boolean
  sendCloud: (
    text: string,
    mentions?: AiChatStartParams['mentions']
  ) => Promise<void>
  refreshCloudHistory: (refresh: boolean) => Promise<void>
  rollbackOfferAt: (index: number) => RollbackOffer | null
  rollbackCloudTurn: (offer: RollbackOffer) => Promise<void>
  stopCloud: () => Promise<void>
  signInCloudMcp: (server: string) => Promise<void>
  onCloudMcpSignIn: (params: { sessionId: string; servers: string[] }) => void
  cloudGitAction: () => Promise<void>
  onCloudConfig: (params: { enabled: boolean }) => void
  onCloudEvent: (params: {
    conversationId: string
    sessionId: string
    replay: boolean
    event: AiCloudEventPayload
  }) => void
  onCloudState: (params: {
    sessionId: string
    state: AiCloudSessionState | 'gone'
  }) => void
  onCloudProgress: (params: {
    turnId: string
    sessionId?: string
    phase: AiCloudStartPhase
    error?: string
    mcpServers?: string[]
    fileCount?: number
    title?: string
  }) => void
  onCloudReveal: (params: { sessionId: string }) => void
  pickAttachment: (
    accept: 'any' | 'text-or-pdf' | 'spreadsheet'
  ) => Promise<{ ok: boolean; note?: string }>
  removeAttachment: (index: number) => void
  previewAttachment: (att: AiChatAttachment) => void
  readonly dictationAvailable: boolean
  readonly dictationMaxSeconds: number
  readonly dictationPhase: DictationPhase
  refreshDictationStatus: () => Promise<void>
  startDictation: () => Promise<{ ok: boolean; note?: string }>
  stopDictation: () => Promise<{ text?: string; note?: string }>
  cancelDictation: () => void
  getPermissions: () => Promise<Record<AiPermissionCategory, AiPermissionValue>>
  setPermission: (
    category: AiPermissionCategory,
    value: AiPermissionValue
  ) => void
  readonly mcp: AiMcpServersState | null
  refreshMcpServers: () => Promise<void>
  onMcpServersChanged: (state: AiMcpServersState) => void
  importMcpServers: () => Promise<void>
  setMcpServerEnabled: (id: string, enabled: boolean) => void
  setMcpAllEnabled: (enabled: boolean) => void
  mcpServerAction: (id: string, action: 'connect' | 'remove') => Promise<void>
  setMcpToolEnabled: (
    serverId: string,
    toolName: string,
    enabled: boolean
  ) => void
  addMcpServer: (input: {
    name: string
    transport: 'http' | 'sse' | 'stdio'
    url?: string
    command?: string
    bearerToken?: string
  }) => Promise<boolean>
  refreshHistory: () => Promise<void>
  loadConversation: (id: string) => Promise<void>
  deleteConversation: (id: string) => Promise<void>
  archiveConversation: (id: string, archived: boolean) => Promise<void>
  onConversationRemoved: (id: string) => void
  renameConversation: (id: string, title: string) => Promise<void>
  readonly currentTitle: string
  newConversation: () => void
  startDeploymentChat: (
    deploymentId: string,
    apiBaseUrl: string,
    intendedUse?: string
  ) => void
  send: (
    text: string,
    mentions?: AiChatStartParams['mentions'],
    opts?: { fileChips?: Array<{ name: string; path: string }> }
  ) => Promise<void>
  continueTurn: () => void
  abort: () => void
  usageSubscribe: () => void
  usageUnsubscribe: () => void
  setDraft: (text: string) => void
  seedDraft: (text: string, instructions?: LeadingBlock) => void
  removeInstructions: () => void
  getDraft: () => string
  /** Instructions that go ahead of the next prompt, if any. */
  readonly stagedInstructions: LeadingBlock | null
  attachExternal: (att: AiChatAttachment) => void
  readonly draftSeedVersion: number
  searchMentions: (query: string) => Promise<AiMentionCandidate[]>
  approveTool: (
    callId: string,
    decision: 'allow' | 'deny' | 'alwaysAllow'
  ) => void
  openFileDiff: (callId: string) => void
  openFile: (callId: string) => void
  readonly pendingApproval: RenderedToolCall | null
  onStarted: (params: {
    conversationId: string
    turnId: string
    model: string
  }) => void
  onTextDelta: (params: { conversationId: string; text: string }) => void
  onThinkingDelta: (params: { conversationId: string; text: string }) => void
  onTitle: (params: { conversationId: string; title: string }) => void
  onDone: (params: {
    conversationId: string
    finishReason: string
    usage?: { promptTokens: number; completionTokens: number }
  }) => void
  onError: (params: {
    conversationId: string
    message: string
    code?: string
  }) => void
  onToolCall: (params: {
    conversationId: string
    callId: string
    name: string
    argsJson: string
    status: 'pending-approval' | 'running' | 'done' | 'error'
    result?: string
    errorMessage?: string
    ruleFnName?: string
    deploymentId?: string
    alwaysAllow?: boolean
  }) => void
  onToolActivity: (params: {
    conversationId: string
    tool: string
    status: 'running' | 'done' | 'error'
    label?: string
    message: string
    input?: unknown
    output?: unknown
    ruleId?: string
    deploymentId?: string
    error?: string
  }) => void
  onTurnSpawn: (params: { conversationId: string; subTurnId: string }) => void
  onQueueConsumed: (params: {
    conversationId: string
    injectionIds: string[]
  }) => void
  onUsageUpdate: (params: {
    used: number
    limit: number
    blockOnOverage: boolean
  }) => void
  onAuthStatus: (params: { signedIn: boolean }) => void
  onActiveFile: (params: {
    uri: string | null
    name: string | null
    path: string | null
    inWorkspace: boolean
  }) => void
  onAskUser: (params: {
    conversationId: string
    callId: string
    question: string
    choices?: string[]
  }) => void
}

// Satisfy the TypeScript import of the standard-library shape we
// construct above.
export type { AiConversation, AiChatMessage }
export type { HistoryEntry, RollbackOffer, CloudConversationInfo }
