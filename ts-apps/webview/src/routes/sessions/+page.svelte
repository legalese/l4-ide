<script lang="ts">
  // The Legalese AI session history, a view of its own in the primary
  // sidebar. It lists conversations through the chat's requests and asks
  // the extension to open them in the chat (in the L4 sidebar).
  import { onDestroy, onMount } from 'svelte'
  import { Messenger } from 'vscode-messenger-webview'
  import { HOST_EXTENSION } from 'vscode-messenger-common'
  import type { WebviewApi } from 'vscode-webview'
  import {
    AiCloudArchive,
    AiCloudDelete,
    AiCloudSessionList,
    AiConversationArchive,
    AiConversationDelete,
    AiConversationList,
    AiHistoryActivityChanged,
    AiHistoryActivityGet,
    AiHistoryChanged,
    AiHistoryNew,
    AiHistoryOpen,
    AiHistoryVisibility,
    ShowNotification,
    type AiCloudSessionSummary,
    type AiConversationSummary,
    type AiHistoryActivity,
  } from 'jl4-client-rpc'
  import SessionHistory from '$lib/components/ai/session-history.svelte'
  import { mergeHistory, type HistoryEntry } from '$lib/stores/cloud-chat'

  /** Kept by VS Code while the view lives: which sections are open. */
  interface SavedState {
    activeOpen: boolean
    archivedOpen: boolean
  }

  const CLOUD_POLL_MS = 30_000
  const CLOCK_MS = 60_000

  let messenger: Messenger | null = null
  let vsCodeApi: WebviewApi<SavedState> | null = null

  let local = $state<AiConversationSummary[]>([])
  let cloud = $state<AiCloudSessionSummary[]>([])
  let activity = $state<AiHistoryActivity>({
    currentId: null,
    streamingIds: [],
    waitingIds: [],
  })
  let activeOpen = $state(true)
  let archivedOpen = $state(false)
  let visible = $state(true)
  let now = $state(Date.now())

  const items = $derived(mergeHistory(local, cloud))

  // Answers can arrive out of order (a cached list after a fresh one):
  // only the latest request's is kept.
  let localSeq = 0
  let cloudSeq = 0

  async function loadLocal(): Promise<void> {
    if (!messenger) return
    const seq = ++localSeq
    try {
      const res = await messenger.sendRequest(
        AiConversationList,
        HOST_EXTENSION,
        undefined as never
      )
      if (seq === localSeq) local = res.items
    } catch {
      // keep what we have
    }
  }

  async function loadCloud(fresh: boolean): Promise<void> {
    if (!messenger) return
    const seq = ++cloudSeq
    try {
      const res = await messenger.sendRequest(
        AiCloudSessionList,
        HOST_EXTENSION,
        { refresh: fresh }
      )
      if (seq === cloudSeq) cloud = res.items
    } catch {
      // keep what we have
    }
  }

  function notifyError(message: string): void {
    messenger?.sendNotification(ShowNotification, HOST_EXTENSION, {
      type: 'error',
      message,
    })
  }

  function setArchivedHere(item: HistoryEntry, archived: boolean): void {
    if (item.kind === 'cloud') {
      cloud = cloud.map((s) =>
        s.sessionId === item.sessionId ? { ...s, archived } : s
      )
    } else {
      local = local.map((c) => {
        if (c.id !== item.id) return c
        if (archived) return { ...c, archivedAt: new Date().toISOString() }
        // eslint-disable-next-line @typescript-eslint/no-unused-vars
        const { archivedAt, ...rest } = c
        return rest
      })
    }
  }

  async function archive(item: HistoryEntry, archived: boolean): Promise<void> {
    if (!messenger) return
    // Moved at once; put back if the extension refuses.
    setArchivedHere(item, archived)
    let res: { ok: boolean; error?: string }
    try {
      res =
        item.kind === 'cloud'
          ? await messenger.sendRequest(AiCloudArchive, HOST_EXTENSION, {
              sessionId: item.sessionId,
              archived,
            })
          : await messenger.sendRequest(AiConversationArchive, HOST_EXTENSION, {
              id: item.id,
              archived,
            })
    } catch (err) {
      res = { ok: false, error: err instanceof Error ? err.message : '' }
    }
    if (!res.ok) {
      setArchivedHere(item, !archived)
      notifyError(
        res.error ||
          (archived
            ? 'The conversation could not be archived.'
            : 'The conversation could not be unarchived.')
      )
    }
  }

  async function remove(item: HistoryEntry): Promise<void> {
    if (!messenger) return
    // The extension asks first, in a VS Code dialog.
    let res: { ok: boolean; cancelled?: boolean; error?: string }
    try {
      res =
        item.kind === 'cloud'
          ? await messenger.sendRequest(AiCloudDelete, HOST_EXTENSION, {
              sessionId: item.sessionId,
            })
          : await messenger.sendRequest(AiConversationDelete, HOST_EXTENSION, {
              id: item.id,
            })
    } catch (err) {
      res = { ok: false, error: err instanceof Error ? err.message : '' }
    }
    if (res.ok) {
      if (item.kind === 'cloud') {
        cloud = cloud.filter((s) => s.sessionId !== item.sessionId)
      } else {
        local = local.filter((c) => c.id !== item.id)
      }
    } else if (!res.cancelled) {
      notifyError(res.error || 'Deleting the conversation failed.')
    }
  }

  function toggle(section: 'active' | 'archived'): void {
    if (section === 'active') activeOpen = !activeOpen
    else archivedOpen = !archivedOpen
    vsCodeApi?.setState({ activeOpen, archivedOpen })
  }

  let pollTimer: ReturnType<typeof setInterval> | undefined
  let clockTimer: ReturnType<typeof setInterval> | undefined

  onMount(() => {
    // eslint-disable-next-line no-undef
    vsCodeApi = acquireVsCodeApi<SavedState>()
    const saved = vsCodeApi.getState()
    if (saved) {
      activeOpen = saved.activeOpen
      archivedOpen = saved.archivedOpen
    }
    const m = new Messenger(vsCodeApi)
    messenger = m
    m.onNotification(AiHistoryChanged, ({ local: l, cloud: c, fresh }) => {
      if (l) void loadLocal()
      if (c) void loadCloud(!!fresh)
    })
    m.onNotification(AiHistoryActivityChanged, (a) => {
      activity = a
    })
    m.onNotification(AiHistoryVisibility, (v) => {
      visible = v.visible
      if (v.visible) now = Date.now()
    })
    m.start()

    void loadLocal()
    // The cached cloud list at once, then the server's.
    void loadCloud(false).then(() => loadCloud(true))
    void m
      .sendRequest(AiHistoryActivityGet, HOST_EXTENSION, undefined as never)
      .then((a) => (activity = a))
      .catch(() => undefined)

    pollTimer = setInterval(() => {
      if (visible) void loadCloud(true)
    }, CLOUD_POLL_MS)
    clockTimer = setInterval(() => {
      if (visible) now = Date.now()
    }, CLOCK_MS)
  })

  onDestroy(() => {
    clearInterval(pollTimer)
    clearInterval(clockTimer)
  })
</script>

<SessionHistory
  {items}
  currentId={activity.currentId}
  streamingIds={activity.streamingIds}
  waitingIds={activity.waitingIds}
  {now}
  {activeOpen}
  {archivedOpen}
  onToggle={toggle}
  onNew={() =>
    messenger?.sendNotification(
      AiHistoryNew,
      HOST_EXTENSION,
      undefined as never
    )}
  onOpen={(id) =>
    messenger?.sendNotification(AiHistoryOpen, HOST_EXTENSION, { id })}
  onArchive={(item, archived) => void archive(item, archived)}
  onDelete={(item) => void remove(item)}
/>

<style>
  :global(html),
  :global(body) {
    height: 100%;
    margin: 0;
    padding: 0;
    background: var(--vscode-sideBar-background);
  }
</style>
