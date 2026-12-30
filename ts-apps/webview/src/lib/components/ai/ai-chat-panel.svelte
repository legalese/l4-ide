<script lang="ts">
  import { onDestroy } from 'svelte'
  import type { Messenger } from 'vscode-messenger-webview'
  import { HOST_EXTENSION } from 'vscode-messenger-common'
  import {
    AiActiveFile,
    AiAuthStatus,
    AiChatAskUser,
    AiChatDone,
    AiChatError,
    AiChatQueueConsumed,
    AiChatSeedDraft,
    AiChatStarted,
    AiChatTextDelta,
    AiChatThinkingDelta,
    AiChatTitle,
    AiChatToolActivity,
    AiChatToolCall,
    AiChatTurnSpawn,
    AiUsageUpdate,
    AiCloudConfig,
    AiCloudEvent,
    AiCloudMcpSignInNeeded,
    AiMcpServersChanged,
    AiCloudProgress,
    AiCloudReveal,
    AiCloudState,
    AiCloudViewing,
    AiConversationOpen,
    AiConversationRemoved,
    AiConversationStartNew,
    AiHistoryActivityChanged,
    AiHistoryChanged,
    AiHistoryShow,
    RequestOpenUrl,
    RequestSidebarLogin,
    cloudSessionIdOf,
    type AiChatAttachment,
  } from 'jl4-client-rpc'
  import { createAiChatStore } from '$lib/stores/ai-chat.svelte'
  import { cloudToolChips } from '$lib/stores/cloud-chat'
  import { aiPrefs } from '$lib/stores/ai-prefs.svelte'
  import MessageList from './message-list.svelte'
  import ChatInput from './chat-input.svelte'
  import EmptyState from './empty-state.svelte'
  import type { GetStartedSeed } from './get-started'
  import SettingsPanel from './settings-panel.svelte'
  import DeploymentBanner from './deployment-banner.svelte'
  import CloudGitButton from './cloud-git-button.svelte'
  import ConversationHeader from './conversation-header.svelte'
  import CloudUpsell from '../cloud-upsell.svelte'

  let {
    messenger,
    visible,
    deploymentChatRequest = null,
    refineRequest = null,
  }: {
    messenger: InstanceType<typeof Messenger> | null
    visible: boolean
    /** Set by the sidebar when the user clicks "Use in chat" on a
     *  deployment. The `nonce` makes repeat clicks (same deployment)
     *  re-trigger the effect. */
    deploymentChatRequest?: {
      deploymentId: string
      apiBaseUrl: string
      /** The deployment's "Intended use" metadata, surfaced in the
       *  empty-state of the fresh deployment chat. */
      intendedUse?: string
      nonce: number
    } | null
    /** Set by the Render tab's "Refine with Legalese AI" flow after a
     *  deterministic render: starts a fresh conversation seeded with a
     *  prompt, the L4 source + generated file surfaced as `@`-mention
     *  chips, and (optionally) the drafting-policy file attached, then
     *  submits it. The `nonce` makes repeat refinements re-trigger the
     *  effect. */
    refineRequest?: {
      prompt: string
      attachment: AiChatAttachment | null
      /** Files to reference — shown as chips and passed as file
       *  mentions so the agent can read them via its fs tools. */
      files: Array<{ name: string; path: string }>
      nonce: number
    } | null
  } = $props()

  const store = createAiChatStore(() => messenger)
  aiPrefs.init(() => messenger)

  // Honour a "Use in chat" request from the Deployment tab. Tracking
  // the nonce (not deep-equality) lets the user re-enter the same
  // deployment after closing the banner.
  let lastDeploymentNonce = -1
  $effect(() => {
    const req = deploymentChatRequest
    if (!req || req.nonce === lastDeploymentNonce) return
    lastDeploymentNonce = req.nonce
    store.startDeploymentChat(req.deploymentId, req.apiBaseUrl, req.intendedUse)
  })

  // Honour a "Refine with Legalese AI" request from the Render tab:
  // open a fresh conversation, attach the drafting policy (if any), and
  // submit the seeded prompt so the agent starts reading the files and
  // reworking the document right away. The active-file chip is forced
  // off — the prompt names both files explicitly, so the editor's
  // current file would just be redundant (often duplicate) context.
  let lastRefineNonce = -1
  $effect(() => {
    const req = refineRequest
    if (!req || req.nonce === lastRefineNonce) return
    lastRefineNonce = req.nonce
    store.newConversation()
    store.setIncludeActiveFile(false)
    if (req.attachment) store.attachExternal(req.attachment)
    // File mentions carry the paths to the model (via the extension's
    // <mention-context>); fileChips render them as chips on the bubble.
    const mentions = req.files.map((f) => ({
      kind: 'file' as const,
      label: f.path,
    }))
    void store.send(req.prompt, mentions, { fileChips: req.files })
  })

  // The jl4-service connection is independent of Legalese AI
  // credentials (a self-hosted service does NOT imply AI access).
  // The store defaults `signedIn` to false; the extension fires
  // AiAuthStatus on register so the correct value arrives before the
  // user has a chance to interact.

  let settingsOpen = $state(false)
  let subscribed = false

  function subscribeToMessenger(m: InstanceType<typeof Messenger>): void {
    // vscode-messenger-webview returns the messenger (fluent API) from
    // onNotification, not a Disposable. Subscriptions live for the
    // lifetime of the webview; a reload clears everything.
    m.onNotification(AiChatStarted, (p) => store.onStarted(p))
    m.onNotification(AiChatTextDelta, (p) => store.onTextDelta(p))
    m.onNotification(AiChatThinkingDelta, (p) => store.onThinkingDelta(p))
    m.onNotification(AiChatTitle, (p) => store.onTitle(p))
    m.onNotification(AiChatDone, (p) => store.onDone(p))
    m.onNotification(AiChatError, (p) => store.onError(p))
    m.onNotification(AiChatToolCall, (p) => store.onToolCall(p))
    m.onNotification(AiChatToolActivity, (p) => store.onToolActivity(p))
    m.onNotification(AiChatTurnSpawn, (p) => store.onTurnSpawn(p))
    m.onNotification(AiChatQueueConsumed, (p) => store.onQueueConsumed(p))
    m.onNotification(AiUsageUpdate, (p) => store.onUsageUpdate(p))
    m.onNotification(AiAuthStatus, (p) => store.onAuthStatus(p))
    m.onNotification(AiActiveFile, (p) => store.onActiveFile(p))
    m.onNotification(AiChatAskUser, (p) => store.onAskUser(p))
    m.onNotification(AiChatSeedDraft, (p) => store.seedDraft(p.text))
    // Cloud sessions: config flag, cloud-only events, state,
    // "Run in cloud" progress, and "Open" from a notification.
    m.onNotification(AiCloudConfig, (p) => store.onCloudConfig(p))
    m.onNotification(AiCloudEvent, (p) => store.onCloudEvent(p))
    m.onNotification(AiCloudState, (p) => store.onCloudState(p))
    m.onNotification(AiCloudProgress, (p) => store.onCloudProgress(p))
    m.onNotification(AiCloudMcpSignInNeeded, (p) => store.onCloudMcpSignIn(p))
    m.onNotification(AiMcpServersChanged, (p) => store.onMcpServersChanged(p))
    m.onNotification(AiCloudReveal, (p) => store.onCloudReveal(p))
    // From the session history view (primary sidebar).
    m.onNotification(AiConversationOpen, ({ id }) => {
      if (id !== store.currentId) void store.loadConversation(id)
    })
    m.onNotification(AiConversationStartNew, () => store.newConversation())
    m.onNotification(AiConversationRemoved, ({ id }) =>
      store.onConversationRemoved(id)
    )
    m.onNotification(AiHistoryChanged, ({ local, cloud }) => {
      if (local) void store.refreshHistory()
      if (cloud) void store.refreshCloudHistory(false)
    })
  }

  // Attach handlers as soon as the messenger prop is non-null. An
  // earlier version of this did it in `onMount`, but Svelte runs child
  // `onMount` BEFORE the parent's — at which point the sidebar's
  // +page.svelte hasn't constructed the messenger yet. The effect
  // below re-runs when the prop flips from null to a real Messenger
  // and binds the handlers exactly once.
  $effect(() => {
    if (!messenger || subscribed) return
    subscribeToMessenger(messenger)
    subscribed = true
    void store.refreshHistory()
    void store.refreshDictationStatus()
  })

  // Which cloud session is on screen: only that one starts again by
  // itself when its credentials end mid-turn.
  $effect(() => {
    const sessionId = cloudSessionIdOf(store.currentId)
    messenger?.sendNotification(AiCloudViewing, HOST_EXTENSION, { sessionId })
  })

  onDestroy(() => {
    store.usageUnsubscribe()
  })

  // Subscribe to 30s usage polling only while the tab is visible and
  // we have an open conversation.
  $effect(() => {
    const hasConv = store.current !== null
    if (visible && hasConv && store.signedIn) {
      store.usageSubscribe()
      return () => store.usageUnsubscribe()
    }
  })

  // Mirror of the extension's own guard: a recording doesn't outlive
  // the tab being on screen.
  $effect(() => {
    if (!visible) store.cancelDictation()
  })

  // The history is a view of its own (primary sidebar): the prompt's
  // history button opens it.
  function openHistory(): void {
    messenger?.sendNotification(
      AiHistoryShow,
      HOST_EXTENSION,
      undefined as never
    )
  }

  // The history view shows which conversation is open and which run;
  // only the chat knows. Sent when that changes.
  let lastActivity = ''
  $effect(() => {
    const activity = {
      currentId: store.currentId,
      streamingIds: store.streamingConversationIds,
      waitingIds: store.waitingConversationIds,
    }
    const key = JSON.stringify(activity)
    if (!messenger || key === lastActivity) return
    lastActivity = key
    messenger.sendNotification(
      AiHistoryActivityChanged,
      HOST_EXTENSION,
      activity
    )
  })

  async function onSeedSelect(seed: GetStartedSeed): Promise<void> {
    // Every seed is document-driven: pop the file picker first, and
    // only once a file is attached pre-fill the prompt. Cancelling the
    // picker abandons the seed and leaves the input as it was. The
    // picker accepts text, PDF and Word files. Use `seedDraft` (not
    // `setDraft`) so the chat-input's sync effect picks the change up;
    // plain `setDraft` is reserved for the textarea's oninput so
    // keystrokes don't re-trigger the sync and race with a stale
    // getDraft read.
    const res = await store.pickAttachment('text-or-pdf')
    if (!res.ok) return
    if (!store.mcp) await store.refreshMcpServers()
    const commons =
      !!store.mcp?.allEnabled &&
      store.mcp.servers.some((s) => s.name === 'Legalese Commons' && s.enabled)
    store.seedDraft(seed.prompt, seed.instructions({ commons }))
    // Switch the "attach active file" chip off once a seed document
    // lands. Otherwise the first submit ships BOTH the editor's
    // active file AND the seed document as context — nearly
    // duplicated input that doubles token spend for no extra signal.
    // The user can still toggle it back on if they genuinely want
    // both.
    store.setIncludeActiveFile(false)
  }

  async function onLoadConversation(id: string): Promise<void> {
    await store.loadConversation(id)
  }

  function openSettings(): void {
    settingsOpen = true
  }

  function signIn(): void {
    messenger?.sendNotification(
      RequestSidebarLogin,
      HOST_EXTENSION,
      undefined as never
    )
  }

  // Retry asks the server to run another turn against the existing
  // conversation state — no duplicated user message. The user's
  // original prompt is already persisted on disk from the aborted
  // attempt (the AI service saves the conversation on create, before the
  // stream starts), so the model has everything it needs to produce
  // a fresh response. The store's continueTurn() handles both the
  // happy path (server-assigned conversationId exists → ask the AI service
  // to run another pass against stored history) and the
  // first-turn-error fallback (no id yet → re-send the last user
  // message as a fresh request). It also drops the trailing errored
  // assistant bubble itself, so this handler is just a passthrough.
  function onRetry(): void {
    store.continueTurn()
  }

  const showUnauth = $derived(!store.signedIn)
  const showEmptyState = $derived(store.signedIn && !store.current)
  const showChat = $derived(store.signedIn && store.current !== null)
</script>

<!-- Clone / Sync: in a cloud session's header and on its Files changed
     boxes. -->
{#snippet cloudGitButton()}
  {#if store.current?.cloud}
    <CloudGitButton
      state={store.current.cloud.state}
      git={store.cloudGitStatus}
      ready={store.cloudGitReady}
      busy={store.cloudGitBusy}
      onClick={() => void store.cloudGitAction()}
    />
  {/if}
{/snippet}

<div class="ai-panel">
  {#if showUnauth}
    <!-- Mirrors the Deployments tab signed-out state — both render the
         shared Legalese Cloud promo so the two tabs read the same. -->
    <CloudUpsell context="ai" onSignIn={signIn} />
  {:else}
    {#if showChat && store.current}
      {@const conv = store.current}
      {@const id = conv.id}
      {@const entry = id
        ? store.historyEntries.find((e) => e.id === id)
        : undefined}
      <ConversationHeader
        cloud={conv.cloud ?? null}
        title={store.currentTitle}
        running={conv.streaming}
        waiting={!!(store.pendingApproval || store.pendingQuestion)}
        action={conv.cloud ? cloudGitButton : undefined}
        archived={entry?.archived ?? false}
        onStop={() => void store.stopCloud()}
        onArchive={entry
          ? (archived) => void store.archiveConversation(entry.id, archived)
          : undefined}
        onDelete={() =>
          id ? void store.deleteConversation(id) : store.newConversation()}
        onRename={id
          ? (title) => void store.renameConversation(id, title)
          : undefined}
      />
    {/if}
    {#if showEmptyState}
      <EmptyState
        onSeed={onSeedSelect}
        recent={store.historyEntries.filter((e) => !e.archived).slice(0, 3)}
        streamingIds={store.streamingConversationIds}
        waitingIds={store.waitingConversationIds}
        onOpen={(id) => void onLoadConversation(id)}
        deployment={store.deploymentBinding
          ? {
              deploymentId: store.deploymentBinding.deploymentId,
              intendedUse: store.deploymentBinding.intendedUse ?? '',
            }
          : null}
      />
    {:else if showChat && store.current}
      <MessageList
        turns={store.current.cloud?.loading ? [] : store.current.turns}
        streaming={store.current.streaming}
        pipelineActive={store.pipelineActive}
        pendingApproval={store.pendingApproval}
        pendingQuestion={store.pendingQuestion}
        {messenger}
        {onRetry}
        onApproveTool={(callId, decision) =>
          store.approveTool(callId, decision)}
        onAnswerQuestion={(answer) => store.answerQuestion(answer)}
        onOpenFile={(callId) => store.openFile(callId)}
        onOpenFileDiff={(callId) => store.openFileDiff(callId)}
        filesOpenable={!store.current.cloud}
        filesAction={store.current.cloud ? cloudGitButton : undefined}
        tools={cloudToolChips(store.current.cloud)}
        onToolSignIn={(server) => void store.signInCloudMcp(server)}
        rollbackOfferAt={store.current.cloud
          ? (i) => store.rollbackOfferAt(i)
          : undefined}
        onRollback={(offer) => void store.rollbackCloudTurn(offer)}
      />
    {/if}

    {#if settingsOpen}
      <SettingsPanel {store} onClose={() => (settingsOpen = false)} />
    {/if}

    {#if store.deploymentBinding}
      <DeploymentBanner
        deploymentId={store.deploymentBinding.deploymentId}
        onOpenInBrowser={() => {
          // apiBaseUrl is always https://ai.legalese.cloud/{org}/{dep};
          // the public chat UI is the same path on the chat. subdomain.
          const url = store.deploymentBinding!.apiBaseUrl.replace(
            'https://ai.legalese.cloud',
            'https://chat.legalese.cloud'
          )
          messenger?.sendNotification(RequestOpenUrl, HOST_EXTENSION, { url })
        }}
        onClose={() => store.newConversation()}
      />
    {/if}

    <ChatInput
      {store}
      onNewConversation={() => store.newConversation()}
      onOpenHistory={openHistory}
      onOpenSettings={openSettings}
      disabled={!store.signedIn}
    />
  {/if}
</div>

<style>
  .ai-panel {
    position: relative;
    display: flex;
    flex-direction: column;
    height: 100%;
    min-height: 0;
    box-sizing: border-box;
  }
</style>
