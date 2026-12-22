import * as vscode from 'vscode'
import type { Messenger } from 'vscode-messenger'
import type { WebviewTypeMessageParticipant } from 'vscode-messenger-common'
import {
  cloudSessionIdOf,
  fileNameOf,
  AiActiveFile,
  AiAuthStatus,
  AiChatAbort,
  AiChatAnswerUser,
  AiChatApproveTool,
  AiChatAskUser,
  AiChatDone,
  AiChatError,
  AiChatInject,
  AiChatPickAttachment,
  AiChatPreviewAttachment,
  AiChatQueueConsumed,
  AiChatStart,
  AiChatStarted,
  AiChatTextDelta,
  AiChatThinkingDelta,
  AiChatTitle,
  AiChatToolActivity,
  AiChatToolCall,
  AiChatTurnSpawn,
  AiConversationArchive,
  AiConversationDelete,
  AiConversationList,
  AiConversationLoad,
  AiConversationNew,
  AiConversationRename,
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
  AiMcpServersChanged,
  AiMcpServersGet,
  type AiMcpServersState,
  AiMcpToolSetEnabled,
  AiMentionSearch,
  AiPermissionsGet,
  AiPermissionsSet,
  AiPreferencesGet,
  AiPreferencesSet,
  AiToolRenderMeta,
  AiUsageSubscribe,
  AiUsageUnsubscribe,
  AiUsageUpdate,
  GenerateSidebarIntendedUse,
  WebviewFrontendIsReadyNotification,
  type AiChatAttachment,
  type AiMentionCandidate,
  type AiPermissionCategory,
  type AiPermissionValue,
} from 'jl4-client-rpc'
import * as nodePath from 'path'
import * as os from 'os'
import { promises as fsPromises } from 'fs'
import {
  AiError,
  DOCX_MEDIA_TYPE,
  MCP_L4_RULES_PREFIX,
  archiveChange,
  categoriesForCall,
  proposedChange,
  savedToolCalls,
  type AiClient,
  type AppliedEditSnapshot,
  type ChatService,
  type ChatServiceEvent,
  type ConversationStore,
  type McpToolClient,
  type PermissionCategory,
  type PermissionPolicy,
  type ToolDispatcher,
} from '@repo/legalese-agent'
import type { AuthManager } from '../auth.js'
import type { ServiceClient } from '../service-client.js'
import { isLocalMode } from './ai-endpoint.js'
import type { AiLogger } from './logger.js'
import { DeploymentVersionCache } from './deployment-version-cache.js'
import {
  DICTATION_MAX_SECONDS,
  DictationError,
  DictationRecorder,
} from './dictation.js'
import type { VsCodeMcpTools } from './vscode-mcp.js'
import type { SessionHistoryHooks } from './session-history.js'
import type { WebviewUserInteraction } from './vscode-user-interaction.js'
import { checkWordAttachment, previewFileName } from './attachment-files.js'

/**
 * Wire every AI-chat RPC into the sidebar messenger. Called after
 * `initializeSidebarMessenger` — the two sets of handlers live on the
 * same Messenger instance; there's no collision since their methods
 * don't overlap.
 */
/** Minimal adapter the sidebar provider implements so this module
 *  can decide whether to post events to the webview now or queue
 *  them until the user flips back. Typed narrowly so tests can
 *  swap in a stub without pulling in a whole mock WebviewView. */
export interface WebviewVisibilityAdapter {
  isVisible(): boolean
  onDidChangeVisibility: vscode.Event<boolean>
}

export function registerAiChatHandlers(deps: {
  messenger: Messenger
  frontend: WebviewTypeMessageParticipant
  auth: AuthManager
  service: ChatService
  store: ConversationStore
  /** Stateless one-shot LLM calls (summize). Used here to draft the
   *  deployment "Intended use" text from the exported function schemas. */
  aiClient: AiClient
  logger: AiLogger
  /** The chat service's UserInteraction port. We plug the webview
   *  senders into its sinks, and resolve / cancel its pending
   *  approvals and questions from webview messages. */
  interaction: WebviewUserInteraction
  /** Settings-backed permission policy (sidebar settings section,
   *  "always allow"). */
  permissions: PermissionPolicy
  /** Used to recover pre-edit snapshots for the applied-diff viewer. */
  dispatcher: ToolDispatcher
  /** Sidebar webview visibility. When the user switches activity-bar
   *  items, the chat stream keeps running in the extension host but
   *  `webview.postMessage` calls land on a hidden view that may or
   *  may not replay them to the DOM. We instead buffer chat events
   *  here and flush on the next visible-transition so the UI catches
   *  up to the live conversation state. */
  visibility: WebviewVisibilityAdapter
  /** MCP client — used by the chat-side render-meta lookup to resolve
   *  a sanitized tool name back to its `(deployId, fnName)` pair. */
  mcp: McpToolClient
  /** VS Code MCP servers — backs the sidebar's "MCP servers" settings
   *  section (list / toggle / add). */
  vsMcp: VsCodeMcpTools
  /** REST client for jl4-service — used to fetch the function-schema
   *  endpoint (`/deployments/{id}/functions/{fn}`) for chat tool-call
   *  rendering. */
  serviceClient: ServiceClient
  /** `ExtensionContext.extensionPath` — locates the bundled dictation
   *  recorder (worker script + native audio module). */
  extensionPath: string
  /** The session history view: whether a conversation runs, and that
   *  one was deleted. */
  history: SessionHistoryHooks
}): vscode.Disposable {
  const {
    messenger,
    frontend,
    auth,
    service,
    store,
    aiClient,
    logger,
    interaction,
    permissions,
    extensionPath,
    dispatcher,
    visibility,
    mcp,
    vsMcp,
    serviceClient,
    history,
  } = deps
  logger.info(
    'registerAiChatHandlers: installing handlers on sidebar messenger'
  )

  /** Latest argsJson keyed by tool-call id, captured when the
   *  dispatcher asks the UI for approval. Used by `file/openDiff` to
   *  render the proposed contents for fs__create_file /
   *  fs__edit_file, AND by `toolStatusChannel.emit` to route status
   *  updates back to the right conversation — without the stored
   *  conversationId here, follow-up status pushes ship with an empty
   *  id and the webview would otherwise fall back to the user's
   *  currently-focused conversation (which breaks when several chats
   *  stream concurrently). Loading a conversation adds its `saved`
   *  calls, so their files still open after a reload. */
  type CallMeta = {
    name: string
    argsJson: string
    conversationId: string
    result?: string
    saved?: boolean
  }
  const callArgs = new Map<string, CallMeta>()

  /** Per-conversation set of "tool activity has fired this turn".
   *  Used to suppress `thinking-delta` events that arrive AFTER tool
   *  activity in non-local mode — production models emit
   *  reasoning blocks between every tool round, which clutters the
   *  chat log without adding insight (the model has already chosen
   *  its next move by the time the user reads the reasoning). Local
   *  mode keeps every reasoning block since that's what dev mode is
   *  for: inspecting the model end-to-end. Reset on `started`,
   *  `done`, or `error` so the next turn starts clean. Tool-activity
   *  dedupe in the webview store remains intact because suppressed
   *  thinking blocks never reach it. */
  const seenToolActivity = new Set<string>()

  /** The categories a call asks for: what "Always accept" turns on.
   *  Empty when it asks for another reason (a path the workspace wants
   *  confirmed), in which case the button would save nothing. */
  const askingCategories = (
    name: string,
    argsJson: string
  ): PermissionCategory[] =>
    categoriesForCall(name, argsOf(argsJson)).filter(
      (c) => permissions.getPermission(c) === 'ask'
    )

  // ── Forward chat service events to the webview as typed notifications.
  //
  // `sendNow` does the actual postMessage. When the webview is
  // hidden (user switched activity-bar items, tab, etc.) we route
  // the event into `buffer.push` instead — vscode.Webview#postMessage
  // on a hidden view can silently drop in practice even with
  // retainContextWhenHidden, and a turn that streams dozens of
  // deltas while hidden otherwise strands them in limbo until the
  // next event manages to land. Buffering + flush-on-visible is the
  // fix that matches what the plan doc §12/Phase-1 calls for.
  const sendNow = (event: ChatServiceEvent): void => {
    switch (event.kind) {
      case 'started':
        seenToolActivity.delete(event.conversationId)
        messenger.sendNotification(AiChatStarted, frontend, {
          conversationId: event.conversationId,
          turnId: event.turnId,
          model: event.model,
        })
        break
      case 'text-delta':
        messenger.sendNotification(AiChatTextDelta, frontend, {
          conversationId: event.conversationId,
          text: event.text,
        })
        break
      case 'thinking-delta':
        // Reasoning / "extended thinking" deltas forwarded untouched
        // to the webview. The store accumulates consecutive frames
        // into one `thinking` block that renders as a
        // collapsed-by-default "Thinking…" toggle in
        // message-assistant.svelte.
        //
        // Suppress when we've already seen tool activity this turn
        // and we're talking to the production service — keeps the chat log
        // focused on actions taken instead of running commentary
        // between tool rounds. Local mode (dev) bypasses the gate so
        // operators can inspect every reasoning chunk end-to-end.
        if (seenToolActivity.has(event.conversationId) && !isLocalMode()) {
          break
        }
        messenger.sendNotification(AiChatThinkingDelta, frontend, {
          conversationId: event.conversationId,
          text: event.text,
        })
        break
      case 'title':
        messenger.sendNotification(AiChatTitle, frontend, {
          conversationId: event.conversationId,
          title: event.title,
        })
        break
      case 'done':
        seenToolActivity.delete(event.conversationId)
        messenger.sendNotification(AiChatDone, frontend, {
          conversationId: event.conversationId,
          finishReason: event.finishReason,
          usage: event.usage,
        })
        break
      case 'error':
        seenToolActivity.delete(event.conversationId)
        messenger.sendNotification(AiChatError, frontend, {
          conversationId: event.conversationId,
          message: event.message,
          code: event.code,
        })
        break
      case 'tool-activity':
        logger.debug(
          `tool_activity ${event.status} ${event.tool}: ${event.message}`
        )
        seenToolActivity.add(event.conversationId)
        messenger.sendNotification(AiChatToolActivity, frontend, {
          conversationId: event.conversationId,
          tool: event.tool,
          status: event.status,
          label: event.label,
          message: event.message,
          input: event.input,
          output: event.output,
          ruleId: event.ruleId,
          deploymentId: event.deploymentId,
          error: event.error,
          sources: event.sources,
        })
        break
      case 'tool-call':
        seenToolActivity.add(event.conversationId)
        messenger.sendNotification(AiChatToolCall, frontend, {
          conversationId: event.conversationId,
          callId: event.callId,
          name: event.name,
          argsJson: event.argsJson,
          status: event.status,
          result: event.result,
          errorMessage: event.error,
          ruleFnName: event.ruleFnName,
          deploymentId: event.deploymentId,
          ...(event.status === 'pending-approval'
            ? {
                alwaysAllow:
                  askingCategories(event.name, event.argsJson).length > 0,
              }
            : {}),
        })
        break
      case 'turn-spawn':
        // A queued user message spawned a follow-up sub-turn under
        // the same conversation. Reset per-turn flags so the next
        // sub-turn's reasoning blocks aren't pre-suppressed by the
        // prior one's tool activity.
        seenToolActivity.delete(event.conversationId)
        messenger.sendNotification(AiChatTurnSpawn, frontend, {
          conversationId: event.conversationId,
          subTurnId: event.subTurnId,
        })
        break
      case 'queue-consumed':
        messenger.sendNotification(AiChatQueueConsumed, frontend, {
          conversationId: event.conversationId,
          injectionIds: event.injectionIds,
        })
        break
    }
  }
  const buffer = new ChatEventBuffer(logger)
  const emit = (event: ChatServiceEvent): void => {
    // Populate callArgs eagerly — BEFORE the visibility branch — so
    // the dispatcher's later notifyStatus events (which read this map
    // to resolve conversationId / name / argsJson for AiChatToolCall)
    // never see an empty map even when the SSE event itself is sitting
    // in the visibility buffer waiting to be flushed.
    if (event.kind === 'tool-call') {
      callArgs.set(event.callId, {
        name: event.name,
        argsJson: event.argsJson,
        conversationId: event.conversationId,
      })
    }
    if (!visibility.isVisible()) {
      buffer.push(event)
      return
    }
    sendNow(event)
  }
  interaction.emitSink = emit
  // Drain on the visible-transition. Subscribing unconditionally
  // (not only on `visible=true`) is cheap and avoids a window where
  // a rapid hidden→visible→hidden sequence leaves events stuck.
  const visibilitySub = visibility.onDidChangeVisibility((visible) => {
    if (!visible) return
    const pending = buffer.flush()
    if (pending.length === 0) return
    logger.info(
      `webview became visible — replaying ${pending.length} buffered chat event(s)`
    )
    for (const ev of pending) sendNow(ev)
  })

  // The dispatcher emits status updates through this channel so we
  // can forward them to the webview as AiChatToolCall notifications
  // with matching callId. One tool call may fire multiple updates
  // (running → done) — the webview merges by callId.
  interaction.askSink = (callId, question, choices) => {
    // Carry the conversationId so the webview can attach the question
    // card to the right conversation even if the user has flipped to a
    // different one in the history panel while the tool call was in
    // flight. callArgs is populated in the `emit` handler above when
    // the tool-call SSE frame lands, so by the time the dispatcher
    // reaches this ask path we always have the mapping.
    const meta = callArgs.get(callId)
    messenger.sendNotification(AiChatAskUser, frontend, {
      conversationId: meta?.conversationId ?? '',
      callId,
      question,
      choices,
    })
  }

  interaction.statusSink = (callId, status, detail) => {
    // Route through the same buffered emitter the chat-service uses
    // so dispatcher-side status updates (running → done / error) are
    // visibility-aware. Going direct via messenger.sendNotification
    // here causes the failure update to drop silently when the
    // webview is hidden, leaving the row stuck on its initial
    // "running" state once the webview becomes visible again — the
    // pulsating-dot-never-flips-to-expandable bug.
    const meta = callArgs.get(callId)
    emit({
      kind: 'tool-call',
      conversationId: meta?.conversationId ?? '',
      callId,
      name: meta?.name ?? '',
      argsJson: meta?.argsJson ?? '{}',
      status,
      result: detail?.result,
      error: detail?.error,
    })
  }

  /** Deny outstanding approvals and skip outstanding meta__ask_user
   *  questions in ONE conversation — the user's implicit "no" to any
   *  tool request still on screen there when they send a new message.
   *  Other conversations' pending interactions are left alone. */
  const cancelPendingInConversation = (
    conversationId: string | undefined,
    reason: string
  ): void => {
    if (!conversationId) return
    const n = interaction.pending.cancelConversation(conversationId)
    if (n > 0) {
      logger.info(
        `cancelled ${n} pending approval(s)/question(s) in ${conversationId} (${reason})`
      )
    }
  }

  // ── Webview → extension handlers.
  // NB: sync handler — vscode-messenger calls the handler and forgets
  // about the return value, so there's no benefit to `async` here, and
  // it rules out any chance that an uncaught rejection inside the body
  // silently swallows the registration.
  messenger.onNotification(AiChatStart, (params) => {
    try {
      logger.info(
        `chat/start received (turn=${params?.turnId ?? '?'}, conv=${params?.conversationId ?? '<new>'}, textLen=${params?.text?.length ?? 0}, mentions=${params?.mentions?.length ?? 0})`
      )
    } catch (logErr) {
      logger.error('chat/start log-line failed', logErr)
    }
    // Any pending approval from a previous turn in this conversation is
    // implicitly rejected when the user starts a new one there.
    cancelPendingInConversation(params?.conversationId, 'new message')
    void service.start(params).catch((err) => {
      logger.error('chat/start failed', err)
    })
  })

  messenger.onNotification(AiChatAbort, ({ turnId }) => {
    logger.info(`chat/abort received (turn=${turnId})`)
    // Resolve this turn's pending approvals as 'deny' (and questions as
    // skipped) so the dispatcher can unblock and the outer loop can
    // observe the abort signal.
    const n = interaction.pending.cancelTurn(turnId)
    if (n > 0) {
      logger.info(`cancelled ${n} pending approval(s)/question(s) (abort)`)
    }
    service.abort(turnId)
  })

  // Mid-turn user message: append to the in-flight turn's queue.
  // The chat-service routes it as either follow-up role:user after a
  // tool round, or as the seed for a fresh sub-turn once the model
  // finishes naturally — see ChatService.start() for the routing
  // logic. The user bubble is already on screen (the webview
  // pushed it at send-time for instant feedback); this notification
  // just tells the extension where to plug the text into the model
  // request.
  messenger.onNotification(AiChatInject, (params) => {
    logger.info(
      `chat/inject received (turn=${params?.turnId ?? '?'}, conv=${params?.conversationId ?? '?'}, textLen=${params?.text?.length ?? 0})`
    )
    service.inject(params)
  })

  // Webview posts the user's answer to a meta__ask_user question.
  // Empty `answer` = skip (the dispatcher treats this as "use your
  // best guess" per the tool contract).
  messenger.onNotification(AiChatAnswerUser, ({ callId, answer }) => {
    if (!interaction.pending.answer(callId, answer ?? '')) {
      logger.warn(`meta__ask_user: no pending question for ${callId}`)
    }
  })

  // Tool approval: resolve the pending promise the dispatcher is
  // waiting on. `alwaysAllow` also bumps the permission setting to
  // `always` so subsequent calls in the same category run unattended.
  messenger.onNotification(AiChatApproveTool, ({ callId, decision }) => {
    logger.info(`tool/approve received (call=${callId}, decision=${decision})`)
    // Persist the "always" bump FIRST — before the resolver lookup —
    // so it takes effect even when the click lands before the
    // dispatcher registered its resolver. callArgs is populated when
    // the tool-call frame streams in, so meta is available by the time
    // any button exists to click.
    if (decision === 'alwaysAllow') {
      const meta = callArgs.get(callId)
      if (meta) {
        // The categories that asked. A move asks for moves, not
        // deletes, so allowing it leaves deletes guarded.
        for (const category of askingCategories(meta.name, meta.argsJson)) {
          void (
            permissions.setPermission?.(category, 'always') ?? Promise.resolve()
          ).catch((err) =>
            logger.warn(
              `tool/approve: failed to persist always-allow for ${category}: ${err instanceof Error ? err.message : String(err)}`
            )
          )
        }
      } else {
        logger.warn(`tool/approve: no callArgs meta for ${callId}`)
      }
    }
    const resolved: 'allow' | 'deny' = decision === 'deny' ? 'deny' : 'allow'
    // The webview shows the buttons as soon as the tool-call frame
    // streams in, but the dispatcher registers its resolver only when
    // it dispatches that call (after the stream ends, and sequentially
    // per call). `decide` stashes such an early decision so
    // requestApproval can consume it instead of prompting into the void.
    if (
      !interaction.pending.decide(
        callId,
        resolved,
        callArgs.get(callId)?.conversationId
      )
    ) {
      logger.info(`tool/approve: stashed early decision for ${callId}`)
    }
  })

  /** Open the file a call names, or say that it can't be found: a saved
   *  conversation can outlive its files, or belong to another folder. */
  const openTarget = async (callId: string, meta: CallMeta): Promise<void> => {
    const uri = dispatcher.resolveFile({ callId, ...meta })
    const target = uri ? vscode.Uri.parse(uri) : null
    const stat = target
      ? await vscode.workspace.fs.stat(target).then(
          (s) => s,
          () => null
        )
      : null
    if (!target || !stat) {
      const a = argsOf(meta.argsJson) as { path?: string; to?: string } | null
      const name = fileNameOf(target?.path ?? a?.to ?? a?.path ?? 'The file')
      void vscode.window.showWarningMessage(
        `${name} can't be found. It may have been moved or deleted, or it isn't in the folder you have open.`
      )
      return
    }
    // A Word file opens in Word (or whatever opens it here).
    if (/\.docx$/i.test(target.fsPath)) {
      await vscode.env.openExternal(target)
      return
    }
    // A folder read or search has no editor to open.
    const opens =
      stat.type & vscode.FileType.Directory ? 'revealInExplorer' : 'vscode.open'
    await vscode.commands.executeCommand(opens, target)
  }

  // Plain open — for fs__read_file, fs__create_file and the docx tools.
  // Shows the current on-disk file in the editor, or for a write that
  // hasn't run yet, what it would write.
  messenger.onNotification(AiFileOpen, async ({ callId }) => {
    const meta = callArgs.get(callId)
    // A cloud session's paths name files in the cloud, not here (the
    // webview renders them as plain text).
    if (!meta || cloudSessionIdOf(meta.conversationId)) return
    try {
      // Still waiting for approval: show what would be written, which
      // may be a file that doesn't exist yet.
      const proposed =
        meta.saved || dispatcher.snapshotFor(callId)
          ? null
          : proposedChange(meta.name, argsOf(meta.argsJson))
      if (proposed) {
        const doc = await vscode.workspace.openTextDocument({
          content: proposed.text,
          language: proposed.language,
        })
        await vscode.window.showTextDocument(doc, { preview: true })
        return
      }
      await openTarget(callId, meta)
    } catch (err) {
      logger.warn(
        `file/open failed: ${err instanceof Error ? err.message : String(err)}`
      )
    }
  })

  // Applied-diff view — for fs__edit_file and (post-run) fs__create_file.
  // Uses the pre-run snapshot the dispatcher captured so the diff
  // reflects the actual delta the tool wrote to disk, not a
  // speculative preview.
  messenger.onNotification(AiFileOpenDiff, async ({ callId }) => {
    if (cloudSessionIdOf(callArgs.get(callId)?.conversationId)) return
    const snapshot = dispatcher.snapshotFor(callId)
    const meta = callArgs.get(callId)
    try {
      // Without a snapshot (the tool didn't run yet, or ran before a
      // reload) there's no diff to show: open the file.
      if (snapshot) await openAppliedDiff(snapshot)
      else if (meta) await openTarget(callId, meta)
    } catch (err) {
      logger.warn(
        `file/openDiff failed: ${err instanceof Error ? err.message : String(err)}`
      )
    }
  })

  messenger.onRequest(AiConversationList, async () => {
    const items = await store.list()
    return { items }
  })

  messenger.onRequest(AiConversationLoad, async ({ id }) => {
    const conversation = await store.load(id)
    const calls = conversation ? savedToolCalls(conversation) : []
    for (const { callId, name, argsJson, result } of calls) {
      if (callArgs.has(callId)) continue
      callArgs.set(callId, {
        name,
        argsJson,
        conversationId: id,
        result,
        saved: true,
      })
    }
    return {
      conversation,
      diffs: calls
        .map((c) => c.callId)
        .filter((callId) => dispatcher.snapshotFor(callId)),
    }
  })

  messenger.onRequest(AiConversationRename, async ({ id, title }) => {
    const next = title.trim().slice(0, 80)
    if (!next) return { ok: false }
    try {
      await store.setTitle(id, next)
      return { ok: true }
    } catch (err) {
      logger.warn(
        `conversations/rename failed: ${err instanceof Error ? err.message : String(err)}`
      )
      return { ok: false }
    }
  })
  messenger.onRequest(AiConversationDelete, async ({ id }) => {
    if (history.isRunning(id)) {
      void vscode.window.showWarningMessage(
        'A turn is still running in this session. Stop it before deleting it.'
      )
      return { ok: false, cancelled: true }
    }
    const del = 'Delete'
    const choice = await vscode.window.showWarningMessage(
      'Delete this session?',
      { modal: true, detail: "It can't be restored." },
      del
    )
    if (choice !== del) return { ok: false, cancelled: true }
    const localOk = await store.delete(id)
    // Server-side delete is best-effort; the UI doesn't block on it.
    void deleteServerConversation(aiClient, id, logger)
    if (localOk) history.removed(id)
    return { ok: localOk }
  })

  messenger.onRequest(AiConversationArchive, async ({ id, archived }) => {
    if (archived && history.isRunning(id)) {
      return {
        ok: false,
        error:
          'A turn is still running in this session. Stop it before archiving it.',
      }
    }
    try {
      await store.update(id, archiveChange(archived))
      return { ok: true }
    } catch (err) {
      logger.warn(
        `conversations/archive failed: ${err instanceof Error ? err.message : String(err)}`
      )
      return { ok: false, error: 'The session could not be archived.' }
    }
  })

  // Draft the deployment "Intended use" text from the exported function
  // schemas. AI-gated like the chat tab: without a usable Legalese Cloud
  // session (or AI api key) we surface a sign-in nudge here rather than
  // round-tripping a failure the webview would have to translate.
  messenger.onRequest(GenerateSidebarIntendedUse, async ({ functions }) => {
    if (!auth.isAiUsable()) {
      void vscode.window.showInformationMessage(
        'Sign in with Legalese Cloud to use this feature'
      )
      return { notSignedIn: true as const }
    }
    try {
      const text = await aiClient.describeIntendedUse(
        JSON.stringify(functions, null, 2)
      )
      if (!text) {
        return {
          error: 'Could not generate a description. Please try again.',
        }
      }
      return { text }
    } catch (err) {
      logger.warn(
        `describeIntendedUse failed: ${err instanceof Error ? err.message : String(err)}`
      )
      return { error: err instanceof Error ? err.message : String(err) }
    }
  })

  messenger.onNotification(AiConversationNew, () => {
    // No-op in extension today — the webview owns "new conversation"
    // state. Reserved for future server-side cleanup hooks.
  })

  const ALL_PERMISSION_CATEGORIES: PermissionCategory[] = [
    'fs.read',
    'fs.edit',
    'fs.move',
    'fs.delete',
    'l4.evaluate',
    'l4.refactor',
    'mcp.l4Rules',
    'mcp.vscode',
    'web.fetch',
    'meta.askUser',
  ]
  messenger.onRequest(AiPermissionsGet, async () => {
    const values: Record<AiPermissionCategory, AiPermissionValue> = {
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
    }
    for (const cat of ALL_PERMISSION_CATEGORIES) {
      values[cat as AiPermissionCategory] = permissions.getPermission(
        cat
      ) as AiPermissionValue
    }
    return { values }
  })
  messenger.onNotification(AiPermissionsSet, ({ category, value }) => {
    void (
      permissions.setPermission?.(
        category as PermissionCategory,
        value as 'never' | 'ask' | 'always'
      ) ?? Promise.resolve()
    ).catch((err) =>
      logger.warn(
        `permissions/set: ${category}=${value} failed: ${err instanceof Error ? err.message : String(err)}`
      )
    )
  })

  // ── MCP servers (sidebar settings section) ──────────────────────
  // States only: why something failed is a VS Code notification
  // (vscode-mcp.ts), never text in the sidebar.
  const mcpState = (): AiMcpServersState => {
    try {
      return {
        servers: vsMcp.listServers(),
        candidates: vsMcp.listCandidates(),
        allEnabled: vsMcp.allEnabled(),
      }
    } catch (err) {
      logger.warn(
        `mcp-servers/get failed: ${err instanceof Error ? err.message : String(err)}`
      )
      return { servers: [], candidates: [], allEnabled: true }
    }
  }
  messenger.onRequest(AiMcpServersGet, async () => mcpState())
  // Push every change; a burst (connect start + end) sends once.
  let mcpPush: ReturnType<typeof setTimeout> | undefined
  const mcpChangeSub = vsMcp.onDidChange(() => {
    if (mcpPush) return
    mcpPush = setTimeout(() => {
      mcpPush = undefined
      messenger.sendNotification(AiMcpServersChanged, frontend, mcpState())
    }, 50)
  })
  messenger.onRequest(AiMcpServerImport, async () => {
    try {
      await vsMcp.importFromVsCode()
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err)
      logger.warn(`mcp-servers/import failed: ${msg}`)
      void vscode.window.showErrorMessage(
        `Importing MCP servers failed: ${msg}`
      )
    }
  })
  messenger.onNotification(AiMcpAllSetEnabled, ({ enabled }) => {
    void vsMcp
      .setAllEnabled(enabled)
      .catch((err) =>
        logger.warn(
          `mcp-servers/setAllEnabled: ${enabled} failed: ${err instanceof Error ? err.message : String(err)}`
        )
      )
  })
  messenger.onNotification(AiMcpServerSetEnabled, ({ id, enabled }) => {
    void vsMcp
      .setEnabled(id, enabled)
      .catch((err) =>
        logger.warn(
          `mcp-servers/setEnabled: ${id}=${enabled} failed: ${err instanceof Error ? err.message : String(err)}`
        )
      )
  })
  messenger.onRequest(AiMcpServerAction, async ({ id, action }) => {
    try {
      await vsMcp.runAction(id, action)
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err)
      logger.warn(`mcp-servers/action ${action} ${id} failed: ${msg}`)
      void vscode.window.showErrorMessage(`MCP server action failed: ${msg}`)
    }
  })
  messenger.onNotification(
    AiMcpToolSetEnabled,
    ({ serverId, toolName, enabled }) => {
      void vsMcp
        .setToolEnabled(serverId, toolName, enabled)
        .catch((err) =>
          logger.warn(
            `mcp-servers/setToolEnabled: ${serverId}/${toolName}=${enabled} failed: ${err instanceof Error ? err.message : String(err)}`
          )
        )
    }
  )
  messenger.onRequest(AiMcpServerAdd, async (input) => {
    try {
      const res = await vsMcp.addServer(input)
      if (res.ok) {
        logger.info(`mcp-servers/add: added "${input.name}"`)
      } else if (res.error) {
        void vscode.window.showErrorMessage(res.error)
      }
      return { ok: res.ok, ...(res.cancelled ? { cancelled: true } : {}) }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err)
      logger.warn(`mcp-servers/add failed: ${msg}`)
      void vscode.window.showErrorMessage(
        `Adding the MCP server failed: ${msg}`
      )
      return { ok: false }
    }
  })

  // VSCode config keys for each chat-panel preference. New entries:
  // add a key here, a field in the AiPreferences interface, and a
  // default in the webview's AiPrefs store.
  const PREF_KEYS = {
    showReasoning: 'legaleseAi.showReasoning',
    methodology: 'legaleseAi.methodology',
  } as const
  messenger.onRequest(AiPreferencesGet, () => {
    const cfg = vscode.workspace.getConfiguration()
    return {
      values: {
        showReasoning: cfg.get<boolean>(PREF_KEYS.showReasoning) === true,
        methodology: cfg.get<string>(PREF_KEYS.methodology) ?? '',
      },
    }
  })
  messenger.onNotification(AiPreferencesSet, ({ values }) => {
    const cfg = vscode.workspace.getConfiguration()
    for (const [key, value] of Object.entries(values)) {
      const settingKey = PREF_KEYS[key as keyof typeof PREF_KEYS]
      if (!settingKey) continue
      void cfg
        .update(settingKey, value, vscode.ConfigurationTarget.Global)
        .then(undefined, (err) =>
          logger.warn(
            `prefs/set: ${settingKey}=${String(value)} failed: ${err instanceof Error ? err.message : String(err)}`
          )
        )
    }
  })

  messenger.onRequest(AiChatPickAttachment, async ({ accept }) => {
    return handlePickAttachment(accept)
  })

  messenger.onNotification(
    AiChatPreviewAttachment,
    async ({ name, mediaType, dataBase64 }) => {
      try {
        await previewAttachment({ name, mediaType, dataBase64 }, logger)
      } catch (err) {
        logger.warn(
          `attachment/preview failed: ${err instanceof Error ? err.message : String(err)}`
        )
      }
    }
  )

  // Function-schema cache for chat tool-call rendering. The chat
  // expand panel asks for the schema of a rule's inputs/outputs so it
  // can render JSON args back into L4 syntax. We hit
  // `/deployments/{id}/functions/{fn}` once per deployment version
  // and cache the result; the deploymentVersion changes whenever the
  // user re-deploys the same id, so the cache invalidates naturally.
  type RenderMeta = {
    parameters: import('jl4-client-rpc').FunctionParameter
    returnSchema?: import('jl4-client-rpc').FunctionParameter
  }
  const renderMetaCache = new Map<
    string,
    { version: string; meta: RenderMeta }
  >()
  // In-flight dedup so N concurrent rows for the same rule collapse to
  // one upstream `getDeploymentStatus` + `getFunctionSchema` pair. All
  // callers await the same promise and resolve together.
  type RenderMetaResult =
    | {
        kind: 'meta'
        parameters: RenderMeta['parameters']
        returnSchema?: RenderMeta['returnSchema']
      }
    | { kind: 'unavailable' }
  const renderMetaInFlight = new Map<string, Promise<RenderMetaResult>>()
  // The deployment version behind the cache above, checked at most once a
  // minute per deployment: otherwise every rule row in a conversation asks
  // for the deployment's status, though the cached schema answers them all.
  const deploymentVersions = new DeploymentVersionCache(async (deployId) => {
    const status = await serviceClient.getDeploymentStatus(deployId)
    return (status.metadata as { version?: string } | undefined)?.version ?? ''
  })
  // Fetch + cache one function's schema, keyed by (deployId, fnName)
  // and invalidated on redeploy via the deployment version SHA. Shared
  // by both the MCP-target path and the direct deployment path.
  async function resolveRenderMeta(
    deployId: string,
    fnName: string,
    logLabel: string
  ): Promise<RenderMetaResult> {
    const cacheKey = `${deployId}/${fnName}`
    const existing = renderMetaInFlight.get(cacheKey)
    if (existing) return existing
    const work = (async (): Promise<RenderMetaResult> => {
      try {
        const version = await deploymentVersions.version(deployId)
        const cached = renderMetaCache.get(cacheKey)
        if (cached && cached.version === version) {
          return { kind: 'meta' as const, ...cached.meta }
        }
        const summary = (await serviceClient.getFunctionSchema(
          deployId,
          fnName
        )) as {
          parameters?: import('jl4-client-rpc').FunctionParameter
          returnSchema?: import('jl4-client-rpc').FunctionParameter
        }
        if (!summary.parameters) return { kind: 'unavailable' as const }
        const meta: RenderMeta = {
          parameters: summary.parameters,
          returnSchema: summary.returnSchema,
        }
        renderMetaCache.set(cacheKey, { version, meta })
        return { kind: 'meta' as const, ...meta }
      } catch (err) {
        logger.warn(
          `aiToolRenderMeta(${logLabel}) failed: ${err instanceof Error ? err.message : String(err)}`
        )
        return { kind: 'unavailable' as const }
      }
    })()
    renderMetaInFlight.set(cacheKey, work)
    try {
      return await work
    } finally {
      renderMetaInFlight.delete(cacheKey)
    }
  }

  messenger.onRequest(
    AiToolRenderMeta,
    async ({ toolName, deploymentId, fnName }) => {
      if (!toolName.startsWith(MCP_L4_RULES_PREFIX)) {
        return { kind: 'unavailable' as const }
      }
      // Server-side rule activities (deployment passthrough chats)
      // hand us the deployment + L4 function name directly. Resolve
      // from there — the IDE's MCP target map is keyed by sanitized
      // names and need not even cover the cloud deployment the chat
      // is bound to.
      if (deploymentId && fnName) {
        return resolveRenderMeta(deploymentId, fnName, toolName)
      }
      // Client-side rule calls: reverse the sanitized tool name to a
      // (deployId, fnName) via the MCP target map. Make sure
      // listTools() has populated it (cheap when warm, ≤3s).
      await mcp.listTools().catch(() => undefined)
      const target = mcp.getToolTarget(toolName)
      if (!target) return { kind: 'unavailable' as const }
      return resolveRenderMeta(target.deployId, target.fnName, toolName)
    }
  )

  messenger.onRequest(AiMentionSearch, async ({ query }) => {
    const items = await searchMentions(query)
    return { items }
  })

  // ── Voice dictation ────────────────────────────────────────────────
  // The webview can't open a microphone, so it asks us to record. Only
  // offered in a local desktop window: in a remote workspace (SSH, WSL,
  // dev container, Codespaces) this code runs on the remote machine,
  // which has no microphone to listen to, and the webview then shows no
  // dictation UI at all.
  const dictation = new DictationRecorder({
    extensionPath,
    log: (m) => logger.info(m),
  })
  const dictationAvailable =
    vscode.env.remoteName === undefined &&
    vscode.env.uiKind === vscode.UIKind.Desktop &&
    dictation.isSupported()

  messenger.onRequest(AiDictationStatus, () => ({
    available: dictationAvailable,
    maxSeconds: DICTATION_MAX_SECONDS,
  }))

  messenger.onRequest(AiDictationStart, async () => {
    if (!dictationAvailable) {
      return { error: 'Dictation isn’t available.' }
    }
    try {
      // A recording orphaned by a webview reload must not block the
      // next one.
      dictation.cancel()
      await dictation.start()
      return {}
    } catch (err) {
      return { error: dictationErrorMessage(err, logger) }
    }
  })

  messenger.onRequest(AiDictationStop, async ({ apiBaseUrl }) => {
    try {
      const wav = await dictation.stop()
      const text = await aiClient.transcribe(wav, apiBaseUrl)
      return { text }
    } catch (err) {
      return { error: dictationErrorMessage(err, logger) }
    }
  })

  messenger.onNotification(AiDictationCancel, () => {
    dictation.cancel()
  })

  // Never keep listening where the user can't see the recording
  // indicator: switching away from the chat drops an in-progress clip.
  const dictationVisibilitySub = visibility.onDidChangeVisibility((visible) => {
    if (!visible) dictation.cancel()
  })

  // Usage polling. Subscribing starts a 30s timer that hits
  // /v1/usage and forwards the result to the webview. The server
  // caches the result briefly, so a 30s cadence
  // is cheap and catches bursts quickly enough for the gauge UX.
  let usageTimer: NodeJS.Timeout | undefined
  messenger.onNotification(AiUsageSubscribe, () => {
    if (usageTimer) return
    const tick = (): void =>
      void fetchUsage(aiClient, logger).then((u) => {
        if (u) {
          messenger.sendNotification(AiUsageUpdate, frontend, u)
        }
      })
    tick()
    usageTimer = setInterval(tick, 30_000)
  })
  messenger.onNotification(AiUsageUnsubscribe, () => {
    if (usageTimer) {
      clearInterval(usageTimer)
      usageTimer = undefined
    }
  })

  // ── Proposed-content virtual scheme for diff previews. ─────────────
  // When the user cmd+clicks a filename inside a file-tool row, we want
  // VSCode's diff editor to compare the real on-disk file against the
  // proposal the model staged. Since the proposal only lives in memory,
  // we expose it via a TextDocumentContentProvider under a dedicated
  // scheme (`l4-ai-proposed:`). The path encodes a short nonce that
  // keys into `proposedByNonce` below.
  const proposedByNonce = new Map<string, string>()
  let nonceCounter = 0
  const proposedProvider: vscode.TextDocumentContentProvider = {
    provideTextDocumentContent(uri) {
      // Nonce is the first path segment (see openAppliedDiff below).
      // An earlier version dropped it at the end of the filename and
      // then tried to recover it via split('/').pop() — which matches
      // the entire filename, so the lookup missed and the "before"
      // side came back empty, making the diff show the whole file as
      // added.
      const parts = uri.path.split('/').filter(Boolean)
      const nonce = parts[0]
      return (nonce && proposedByNonce.get(nonce)) ?? ''
    },
  }
  const schemeReg = vscode.workspace.registerTextDocumentContentProvider(
    'l4-ai-proposed',
    proposedProvider
  )

  async function openAppliedDiff(snapshot: AppliedEditSnapshot): Promise<void> {
    // "Before" side: the virtual doc holds the pre-edit snapshot so
    // VSCode's diff gutter paints red/green against the now-current
    // on-disk file.
    const nonce = `${snapshot.callId}-${++nonceCounter}`
    proposedByNonce.set(nonce, snapshot.before)
    const beforeUri = vscode.Uri.parse(
      `l4-ai-proposed:/${nonce}/${snapshot.relativePath}`
    )
    await vscode.commands.executeCommand(
      'vscode.diff',
      beforeUri,
      vscode.Uri.parse(snapshot.uri),
      `Legalese AI — ${snapshot.relativePath}`
    )
  }

  // Push auth status whenever something that affects AI credentials
  // changes. The "signed in" criterion is deliberately narrow: only a
  // verified Legalese Cloud session OR a configured `legaleseAi.apiKey`
  // counts. A self-hosted jl4-service connection does NOT imply Legalese
  // AI access, so we don't unlock the AI tab just because the deploy
  // panel happens to be connected to localhost.
  const pushAuthStatus = (): void => {
    messenger.sendNotification(AiAuthStatus, frontend, {
      signedIn: auth.isAiUsable(),
    })
  }
  // Kick off a connection-state verify so cloudUserId gets populated
  // (or cleared) before we push, but don't gate the push on `connected`.
  void auth.getConnectionState().then(() => pushAuthStatus())
  const authSub = auth.onDidChange(() => pushAuthStatus())
  const aiKeyConfigSub = vscode.workspace.onDidChangeConfiguration((e) => {
    if (e.affectsConfiguration('legaleseAi.apiKey')) pushAuthStatus()
  })

  // Identify the active editor file for the chat-input's "include
  // this file" chip: workspace-relative path, basename, workspace
  // membership. Pushed on tab / visible-editor changes.
  const activeFileIdentity = (
    editor: vscode.TextEditor | undefined
  ): {
    uri: string | null
    name: string | null
    path: string | null
    inWorkspace: boolean
  } => {
    if (!editor) {
      return { uri: null, name: null, path: null, inWorkspace: false }
    }
    const uri = editor.document.uri
    const folder = vscode.workspace.getWorkspaceFolder(uri)
    const inWorkspace = !!folder
    const relOrAbs = inWorkspace
      ? vscode.workspace.asRelativePath(uri, false)
      : uri.fsPath
    return {
      uri: uri.toString(),
      name: nodePath.basename(uri.fsPath),
      path: relOrAbs,
      inWorkspace,
    }
  }
  const pushActiveFile = (editor: vscode.TextEditor | undefined): void => {
    messenger.sendNotification(
      AiActiveFile,
      frontend,
      activeFileIdentity(editor)
    )
  }
  pushActiveFile(vscode.window.activeTextEditor)
  const activeFileSub = vscode.window.onDidChangeActiveTextEditor((e) =>
    pushActiveFile(e)
  )
  // Belt-and-suspenders: onDidChangeActiveTextEditor is meant to fire
  // with undefined when the last editor closes, but in practice the
  // chip sometimes lingers. Re-sync on any visible-editor change so
  // the chip clears as soon as the tab is gone.
  const visibleFileSub = vscode.window.onDidChangeVisibleTextEditors(() =>
    pushActiveFile(vscode.window.activeTextEditor)
  )
  // Note: we deliberately do NOT subscribe to onDidChangeTextEditorSelection.
  // It would fire on every cursor move (10–30 events/sec while typing) just
  // to keep the webview's cached `activeFile.selection` warm. Instead the
  // chat input fires a one-shot AiGetActiveFileSelection request at submit
  // time (handler below) — the webview gets the freshest range exactly when
  // it needs it, with zero polling between submits.

  messenger.onRequest(AiGetActiveFileSelection, async () => {
    const editor = vscode.window.activeTextEditor
    const base = activeFileIdentity(editor)
    if (!editor || editor.selection.isEmpty) return base
    return {
      ...base,
      selection: {
        startLine: editor.selection.start.line + 1,
        endLine: editor.selection.end.line + 1,
      },
    }
  })

  // Resend the initial snapshot (active file + auth status) on every
  // webview-ready signal. The first push above runs at extension
  // activation — long before the webview has called
  // `acquireVsCodeApi` / wired its `onNotification` hooks — so the
  // notification is queued against nothing and lost. Without this
  // replay, opening the AI tab cold shows no "attach active file"
  // chip until the user switches editor tabs. The sidebar's Deploy
  // tab already uses the same replay-on-ready pattern in
  // extension.mts; this brings the AI chat into line.
  const readySub = messenger.onNotification(
    WebviewFrontendIsReadyNotification,
    () => {
      pushActiveFile(vscode.window.activeTextEditor)
      void auth.getConnectionState().then(pushAuthStatus)
    }
  )

  return {
    dispose(): void {
      if (usageTimer) clearInterval(usageTimer)
      dictation.cancel()
      dictationVisibilitySub.dispose()
      mcpChangeSub.dispose()
      if (mcpPush) clearTimeout(mcpPush)
      authSub.dispose()
      aiKeyConfigSub.dispose()
      activeFileSub.dispose()
      visibleFileSub.dispose()
      schemeReg.dispose()
      visibilitySub.dispose()
      buffer.drop()
      // vscode-messenger's onNotification returns the messenger
      // itself (fluent), not a Disposable. The registration lives
      // for the extension's lifetime; nothing to free here. Kept
      // referenced so the closure doesn't get GCed prematurely.
      void readySub
    },
  }
}

/**
 * Queue of chat-service events accumulated while the sidebar
 * webview is hidden. Coalesces:
 *
 *   - Consecutive `text-delta` / `thinking-delta` frames for the
 *     same conversation → one concatenated frame. Otherwise a turn
 *     that streams thousands of tokens while hidden fills the
 *     buffer with one entry per token.
 *   - `tool-call` updates keyed by callId → the latest status wins.
 *     We only care about the final state when replaying; the
 *     webview's store merges by callId anyway, so showing the
 *     full progression adds no information.
 *
 * `tool-activity`, `started`, `done`, and `error` are kept
 * verbatim — their ordering carries meaning (e.g. `done` after
 * the last text-delta is what flips the streaming spinner off).
 *
 * A hard cap on buffer length (`MAX_ENTRIES`) guards against an
 * unbounded chat running against a long-hidden webview.
 */
export class ChatEventBuffer {
  private static readonly MAX_ENTRIES = 5000
  private events: ChatServiceEvent[] = []

  constructor(private readonly logger: AiLogger) {}

  push(event: ChatServiceEvent): void {
    if (event.kind === 'text-delta') {
      const tail = this.events[this.events.length - 1]
      if (
        tail &&
        tail.kind === 'text-delta' &&
        tail.conversationId === event.conversationId
      ) {
        tail.text += event.text
        return
      }
    }
    if (event.kind === 'thinking-delta') {
      const tail = this.events[this.events.length - 1]
      if (
        tail &&
        tail.kind === 'thinking-delta' &&
        tail.conversationId === event.conversationId
      ) {
        tail.text += event.text
        return
      }
    }
    if (event.kind === 'tool-call') {
      const idx = this.events.findIndex(
        (e) => e.kind === 'tool-call' && e.callId === event.callId
      )
      if (idx >= 0) {
        this.events[idx] = event
        return
      }
    }
    this.events.push(event)
    if (this.events.length > ChatEventBuffer.MAX_ENTRIES) {
      // Drop the oldest to cap memory; in the extremely unlikely
      // case the user keeps the sidebar hidden through > MAX_ENTRIES
      // distinct events, the webview will see a truncated replay —
      // still better than either dropping everything or blowing
      // out the process.
      this.events.shift()
      this.logger.warn(
        `ChatEventBuffer exceeded ${ChatEventBuffer.MAX_ENTRIES}; dropping oldest event`
      )
    }
  }

  flush(): ChatServiceEvent[] {
    const out = this.events
    this.events = []
    return out
  }

  drop(): void {
    this.events = []
  }
}

/**
 * Best-effort DELETE /v1/conversations/{id} on the AI service. Errors are
 * logged but never surfaced — the UI already treats local delete as the
 * source of truth for display.
 */
/** Handle an `AiChatPickAttachment` request: pop VSCode's native open
 *  dialog with a filter appropriate for the requested accept mode,
 *  read the chosen file, and return its bytes as a base64-encoded
 *  `AiChatAttachment`.
 *
 *  Size caps are tighter than the providers' hard network limits
 *  because the real bottleneck is the model's context window, not the
 *  upload size:
 *   - Images: a 5 MB per-image hard cap.
 *   - PDFs: hard cap 10 MB (providers accept up to 32 MB / 100 pages,
 *     but at ~1500–3000 tokens per page a 100-page PDF fills or blows through a 200k context).
 *     A soft warning fires past 2 MB to nudge the user toward
 *     splitting.
 *   - Word files: the model reads their text, so they're sized by it
 *     (about 4 characters a token): a soft warning past ~50k tokens,
 *     refused past ~250k. */
const MAX_IMAGE_BYTES = 5 * 1024 * 1024
const MAX_PDF_BYTES = 10 * 1024 * 1024
const SOFT_PDF_WARN_BYTES = 2 * 1024 * 1024

const IMAGE_EXTENSIONS = ['png', 'jpg', 'jpeg', 'webp', 'gif']

// Office formats Legalese AI can't read (Word .docx it can). We still
// let the user *pick* one (so they don't get stuck wondering why their
// file is greyed out in the dialog) but we reject it after-the-fact
// with a note nudging them to export to PDF first. The seed picker
// passes through here when the user clicks the spreadsheet seed.
const OFFICE_EXTENSIONS = ['xlsx', 'xls', 'doc', 'pptx', 'ppt']

function mediaTypeForExtension(ext: string): string | null {
  switch (ext.toLowerCase()) {
    case 'png':
      return 'image/png'
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg'
    case 'webp':
      return 'image/webp'
    case 'gif':
      return 'image/gif'
    case 'pdf':
      return 'application/pdf'
    // Word: sent to the model as its text, paragraph numbers included
    // (chat-service converts it).
    case 'docx':
      return DOCX_MEDIA_TYPE
    // Text-inlineable formats. The `text-or-pdf` picker advertises
    // these as valid choices for the Get Started seed flows (policy
    // doc, BRS, contract, …). chat-service.assembleMessages inlines
    // any text-adjacent mediaType as a `<attached-file>`-wrapped
    // content part — providers' `file` blocks only accept PDFs, so
    // anything else has to ride in the text channel.
    case 'txt':
    case 'log':
      return 'text/plain'
    case 'md':
    case 'markdown':
      return 'text/markdown'
    case 'csv':
      return 'text/csv'
    case 'tsv':
      return 'text/tab-separated-values'
    case 'json':
      return 'application/json'
    case 'yaml':
    case 'yml':
      return 'application/x-yaml'
    case 'xml':
      return 'application/xml'
    case 'html':
    case 'htm':
      return 'text/html'
    // L4 source. Not an IANA type; the inline-text path in
    // chat-service classifies by `text/` prefix, so use `text/plain`
    // and let the filename attribute in the <attached-file> wrapper
    // tell the model it's L4.
    case 'l4':
      return 'text/plain'
    default:
      return null
  }
}

/** Turn a dictation failure into the short line the chat input shows
 *  above the mic. Kept deliberately plain — no addresses, status codes
 *  or advice the user can't act on; the specifics go to the log. */
function dictationErrorMessage(err: unknown, logger: AiLogger): string {
  const message = err instanceof Error ? err.message : String(err)
  const detail = err instanceof DictationError ? err.detail : undefined
  logger.warn(`dictation: ${detail ?? message}`)
  if (err instanceof DictationError) return message
  if (err instanceof AiError) {
    if (err.code === 'network_error') return 'Couldn’t reach the AI service.'
    if (err.status === 429) return 'Daily limit reached.'
    if (err.status === 413) return 'Keep it short.'
    if (err.status === 401 || err.status === 403) {
      return 'Sign in to use dictation.'
    }
  }
  return 'Couldn’t transcribe that.'
}

async function handlePickAttachment(
  accept: 'any' | 'text-or-pdf' | 'spreadsheet'
): Promise<{ attachment: AiChatAttachment | null; note?: string }> {
  // The "spreadsheet" seed lets the user *try* to pick an Office file —
  // the picker shows .xlsx/.docx/.pptx alongside PDF/text so it isn't
  // greyed out. We surface the "export to PDF first" nudge only after
  // they actually choose one of those formats; PDFs and text files go
  // through unchanged.
  const TEXT_LIKE_EXTENSIONS = [
    'txt',
    'log',
    'md',
    'markdown',
    'csv',
    'tsv',
    'json',
    'yaml',
    'yml',
    'xml',
    'html',
    'htm',
    'l4',
  ]
  const filters: Record<string, string[]> =
    accept === 'text-or-pdf'
      ? { 'Text, PDF or Word': ['pdf', 'docx', ...TEXT_LIKE_EXTENSIONS] }
      : accept === 'spreadsheet'
        ? {
            'Document or PDF': [
              'pdf',
              'docx',
              ...TEXT_LIKE_EXTENSIONS,
              ...OFFICE_EXTENSIONS,
            ],
          }
        : {
            // `any` is the paperclip button in chat-input. Offers the
            // full set of supported attachables — images + PDF + any
            // text-adjacent source (L4, YAML, CSV, markdown, …).
            // Previously this filter was just images + PDF, so users
            // couldn't attach their .l4 / .txt files through the
            // paperclip even though chat-service's inline-text path
            // already knew how to ship them.
            Attachable: [
              ...IMAGE_EXTENSIONS,
              'pdf',
              'docx',
              ...TEXT_LIKE_EXTENSIONS,
            ],
          }

  const uris = await vscode.window.showOpenDialog({
    canSelectFiles: true,
    canSelectFolders: false,
    canSelectMany: false,
    filters,
    openLabel: 'Attach',
  })
  if (!uris || uris.length === 0) return { attachment: null }
  const uri = uris[0]!
  const name = nodePath.basename(uri.fsPath)
  const ext = (name.split('.').pop() ?? '').toLowerCase()
  if (OFFICE_EXTENSIONS.includes(ext)) {
    return {
      attachment: null,
      note: 'Legalese AI can’t read Excel, PowerPoint or old .doc Word files. Export to PDF (or save Word files as .docx) first, then attach that.',
    }
  }
  const mediaType = mediaTypeForExtension(ext)
  if (!mediaType) {
    return {
      attachment: null,
      note: `Unsupported attachment type ".${ext}". Supported: images, PDF.`,
    }
  }
  let buf: Buffer
  try {
    buf = await fsPromises.readFile(uri.fsPath)
  } catch (err) {
    return {
      attachment: null,
      note: `Could not read file: ${err instanceof Error ? err.message : String(err)}`,
    }
  }
  // Route any non-image extension through the 'pdf' bucket so
  // chat-service assembleMessages ships it as a file content part
  // (text/plain, text/markdown, application/pdf all translate 1:1
  // to the provider's document block shape). Only bitmap images
  // still use image_url parts. The `pdf` kind name is a legacy
  // misnomer; intent is "file document".
  const isImage = IMAGE_EXTENSIONS.includes(ext)
  const kind: AiChatAttachment['kind'] = isImage ? 'image' : 'pdf'
  let softNote: string | undefined
  if (mediaType === DOCX_MEDIA_TYPE) {
    // The model gets the text, so a Word file is checked and sized by it.
    const checked = checkWordAttachment(name, buf)
    if (!checked.ok) return { attachment: null, note: checked.note }
    softNote = checked.note
  } else {
    const cap = kind === 'pdf' ? MAX_PDF_BYTES : MAX_IMAGE_BYTES
    const sizeMb = (buf.byteLength / 1024 / 1024).toFixed(1)
    if (buf.byteLength > cap) {
      const capMb = cap / 1024 / 1024
      return {
        attachment: null,
        note:
          kind === 'pdf'
            ? `${name} is ${sizeMb} MB — PDFs are capped at ${capMb} MB here so they don't blow through the model's context window. Split or compress first.`
            : `${name} is ${sizeMb} MB — images are capped at ${capMb} MB. Resize or recompress first.`,
      }
    }
    // Soft warning: big PDF still fits the hard cap but will chew up a
    // meaningful slice of the context budget. Warn once; user can ignore.
    if (kind === 'pdf' && buf.byteLength > SOFT_PDF_WARN_BYTES) {
      softNote = `${name} is ${sizeMb} MB — at ~1.5–3k tokens per PDF page this can eat a large slice of the model's context window. Consider splitting the document if the assistant starts missing detail.`
    }
  }
  return {
    attachment: {
      kind,
      name,
      mediaType,
      dataBase64: buf.toString('base64'),
    },
    ...(softNote ? { note: softNote } : {}),
  }
}

/** Drop the attachment bytes into a temp file so VSCode / the OS can
 *  open them. Images go straight through `vscode.open` (VSCode has a
 *  native image viewer). PDFs try `vscode.open` too — it succeeds when
 *  a PDF custom editor like `tomoki1207.pdf` is installed — and fall
 *  back to `env.openExternal` so the user at least gets Preview /
 *  Acrobat when it isn't. Word files go to the OS default app. */
async function previewAttachment(
  att: { name: string; mediaType: string; dataBase64: string },
  logger: AiLogger
): Promise<void> {
  const dir = nodePath.join(os.tmpdir(), 'legalese-ai-previews')
  await fsPromises.mkdir(dir, { recursive: true })
  // Prefix with the epoch millis so repeated previews don't fight over
  // the same filename (and the OS viewer doesn't silently reuse a
  // cached open).
  const target = nodePath.join(
    dir,
    `${Date.now()}-${previewFileName(att.name, att.mediaType)}`
  )
  await fsPromises.writeFile(target, Buffer.from(att.dataBase64, 'base64'))
  const uri = vscode.Uri.file(target)
  const isPdf = att.mediaType === 'application/pdf'
  const hasPdfEditor = !!vscode.extensions.getExtension('tomoki1207.pdf')
  if (att.mediaType === DOCX_MEDIA_TYPE) {
    // VS Code has no Word viewer; open it in the OS default app.
    await vscode.env.openExternal(uri)
    logger.info(`attachment/preview: opened ${att.name} externally`)
    return
  }
  if (isPdf && !hasPdfEditor) {
    // No inline PDF editor — open externally. vscode.open on a raw PDF
    // URI without a registered custom editor shows the "binary file"
    // warning, which is worse UX than the OS default viewer.
    await vscode.env.openExternal(uri)
    logger.info(
      `attachment/preview: opened ${att.name} externally (install tomoki1207.pdf for in-editor PDFs)`
    )
    return
  }
  try {
    await vscode.commands.executeCommand('vscode.open', uri)
  } catch (err) {
    logger.warn(
      `attachment/preview: vscode.open failed, falling back to external: ${err instanceof Error ? err.message : String(err)}`
    )
    await vscode.env.openExternal(uri)
  }
}

/** A tool call's arguments, or null when they don't parse. */
function argsOf(json: string): unknown {
  try {
    return json.trim() ? JSON.parse(json) : {}
  } catch {
    return null
  }
}

async function deleteServerConversation(
  aiClient: AiClient,
  id: string,
  logger: AiLogger
): Promise<void> {
  try {
    const headers = await aiClient.getAuthHeaders()
    const res = await fetch(
      `${aiClient.getEndpoint().url}/v1/conversations/${id}`,
      {
        method: 'DELETE',
        headers,
      }
    )
    if (!res.ok && res.status !== 404) {
      logger.warn(`server delete returned ${res.status}`)
    }
  } catch (err) {
    logger.warn(
      `server delete failed: ${err instanceof Error ? err.message : String(err)}`
    )
  }
}

/**
 * Phase 1 mention search: workspace files + the active file's selection
 * marker. Symbol/export suggestions land with LSP integration later.
 */
async function searchMentions(query: string): Promise<AiMentionCandidate[]> {
  const vscodeModule = await import('vscode')
  const items: AiMentionCandidate[] = []
  const editor = vscodeModule.window.activeTextEditor
  if (editor && !editor.selection.isEmpty) {
    items.push({ kind: 'selection', label: '@selection', target: '' })
  }
  const pattern = query ? `**/*${query}*` : '**/*.l4'
  try {
    const files = await vscodeModule.workspace.findFiles(
      pattern,
      '**/node_modules/**',
      50
    )
    for (const uri of files) {
      items.push({
        kind: 'file',
        label: vscodeModule.workspace.asRelativePath(uri, false),
        target: uri.toString(),
      })
    }
  } catch {
    // ignore
  }
  return items
}

/**
 * GET /v1/usage on the AI service. Returns the calling org's
 * current-day token total, effective daily limit, and whether
 * blockOnOverage is set. Failures return null — the webview's
 * gauge gracefully sits at zero rather than disrupting the chat
 * UI when the poller hits a transient 5xx or a 401 during auth
 * refresh.
 */
async function fetchUsage(
  aiClient: AiClient,
  logger: AiLogger
): Promise<{
  used: number
  limit: number
  blockOnOverage: boolean
} | null> {
  try {
    const headers = await aiClient.getAuthHeaders()
    if (!headers.Authorization) return null
    const res = await fetch(`${aiClient.getEndpoint().url}/v1/usage`, {
      method: 'GET',
      headers,
      signal: AbortSignal.timeout(8000),
    })
    if (!res.ok) {
      logger.debug(`fetchUsage: ${res.status} ${res.statusText}`)
      return null
    }
    const body = (await res.json()) as {
      used?: number
      limit?: number
      blockOnOverage?: boolean
    }
    if (typeof body.used !== 'number' || typeof body.limit !== 'number') {
      return null
    }
    return {
      used: body.used,
      limit: body.limit,
      blockOnOverage: !!body.blockOnOverage,
    }
  } catch (err) {
    logger.debug(
      `fetchUsage failed: ${err instanceof Error ? err.message : String(err)}`
    )
    return null
  }
}
