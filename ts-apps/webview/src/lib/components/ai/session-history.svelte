<script lang="ts">
  import {
    groupHistory,
    isRunningEntry,
    relativeTime,
    type HistoryEntry,
  } from '$lib/stores/cloud-chat'
  import ConversationLead from './conversation-lead.svelte'

  // The session history (its own view in the primary sidebar): New
  // session, then Active sessions and Archived sessions, each grouped by day.
  // A row's archive and delete buttons show on hover, except while the
  // conversation runs.
  let {
    items,
    currentId,
    streamingIds,
    waitingIds,
    now,
    activeOpen,
    archivedOpen,
    onToggle,
    onNew,
    onOpen,
    onArchive,
    onDelete,
  }: {
    /** Local and cloud conversations, most recent first. */
    items: HistoryEntry[]
    /** The conversation open in the chat. */
    currentId: string | null
    /** A turn runs in these: crimson dot. */
    streamingIds: string[]
    /** These wait for the user (an approval or a question): amber dot. */
    waitingIds: string[]
    /** Epoch ms the ages are measured from. */
    now: number
    activeOpen: boolean
    archivedOpen: boolean
    onToggle: (section: 'active' | 'archived') => void
    onNew: () => void
    onOpen: (id: string) => void
    onArchive: (item: HistoryEntry, archived: boolean) => void
    onDelete: (item: HistoryEntry) => void
  } = $props()

  const streamingSet = $derived(new Set(streamingIds))
  const waitingSet = $derived(new Set(waitingIds))
  const active = $derived(items.filter((i) => !i.archived))
  const archived = $derived(items.filter((i) => i.archived))
</script>

<div class="session-history">
  <div class="new-row">
    <button type="button" class="new-session" onclick={onNew}>
      <!-- The prompt input's New session icon. -->
      <svg viewBox="0 0 24 24" fill="none" aria-hidden="true">
        <path
          d="M10 4V4C8.13623 4 7.20435 4 6.46927 4.30448C5.48915 4.71046 4.71046 5.48915 4.30448 6.46927C4 7.20435 4 8.13623 4 10V13.6C4 15.8402 4 16.9603 4.43597 17.816C4.81947 18.5686 5.43139 19.1805 6.18404 19.564C7.03968 20 8.15979 20 10.4 20H14C15.8638 20 16.7956 20 17.5307 19.6955C18.5108 19.2895 19.2895 18.5108 19.6955 17.5307C20 16.7956 20 15.8638 20 14V14"
          stroke="currentColor"
          stroke-width="2"
          stroke-linecap="square"
        />
        <path
          d="M12.4393 14.5607L19.5 7.5C20.3284 6.67157 20.3284 5.32843 19.5 4.5C18.6716 3.67157 17.3284 3.67157 16.5 4.5L9.43934 11.5607C9.15804 11.842 9 12.2235 9 12.6213V15H11.3787C11.7765 15 12.158 14.842 12.4393 14.5607Z"
          stroke="currentColor"
          stroke-width="2"
          stroke-linecap="square"
        />
      </svg>
      <span>New session</span>
    </button>
  </div>

  <div class="history-scroll">
    {@render section('active', 'Active sessions', active, activeOpen)}
    {@render section('archived', 'Archived sessions', archived, archivedOpen)}
  </div>
</div>

{#snippet section(
  key: 'active' | 'archived',
  label: string,
  list: HistoryEntry[],
  open: boolean
)}
  <button
    type="button"
    class="section-head"
    aria-expanded={open}
    onclick={() => onToggle(key)}
  >
    <svg class="chevron" class:open viewBox="0 0 16 16" aria-hidden="true">
      <path
        d="M6 4l4 4-4 4"
        fill="none"
        stroke="currentColor"
        stroke-width="1.5"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    <span class="section-label">{label}</span>
    {#if list.length > 0}
      <span class="section-count">{list.length}</span>
    {/if}
  </button>
  {#if open}
    {#if list.length === 0}
      <div class="empty-hint">
        {key === 'active' ? 'No sessions yet.' : 'Nothing archived.'}
      </div>
    {:else}
      {#each groupHistory(list, new Date(now)) as [groupLabel, bucket] (groupLabel)}
        <div class="group-label">{groupLabel}</div>
        {#each bucket as item (item.id)}
          {@render row(item)}
        {/each}
      {/each}
    {/if}
  {/if}
{/snippet}

{#snippet row(item: HistoryEntry)}
  {@const running = isRunningEntry(item, streamingSet, waitingSet)}
  <div
    class="history-row"
    class:active={item.id === currentId}
    class:has-actions={!running}
  >
    <button
      type="button"
      class="row-main"
      onclick={() => onOpen(item.id)}
      title={item.title || 'Untitled'}
    >
      <span class="row-text">
        <span class="row-title">
          <ConversationLead
            {item}
            streaming={streamingSet.has(item.id)}
            waiting={waitingSet.has(item.id)}
          />
          <span class="row-title-text">{item.title || 'Untitled'}</span>
        </span>
        {#if item.kind === 'local' && item.deploymentId}
          <span class="row-subtitle" title="Deployment chat"
            >{item.deploymentId}</span
          >
        {/if}
      </span>
      <span class="row-meta">{relativeTime(item.lastActivity, now)}</span>
    </button>
    {#if !running}
      <div class="row-actions">
        <button
          type="button"
          class="row-action"
          onclick={() => onArchive(item, !item.archived)}
          title={item.archived ? 'Unarchive' : 'Archive'}
          aria-label={item.archived ? 'Unarchive session' : 'Archive session'}
        >
          <svg
            viewBox="0 0 16 16"
            fill="none"
            stroke="currentColor"
            stroke-width="1.2"
            stroke-linejoin="round"
            stroke-linecap="round"
            aria-hidden="true"
          >
            <rect x="2" y="3" width="12" height="3" rx="0.5" />
            <path d="M3 6v6.5a.5.5 0 0 0 .5.5h9a.5.5 0 0 0 .5-.5V6" />
            {#if item.archived}
              <path d="M8 11.5V8M6.5 9.5 8 8l1.5 1.5" />
            {:else}
              <path d="M6.5 8.5h3" />
            {/if}
          </svg>
        </button>
        <button
          type="button"
          class="row-action danger"
          onclick={() => onDelete(item)}
          title={item.kind === 'cloud'
            ? 'Delete cloud session and its files'
            : 'Delete session'}
          aria-label="Delete session"
        >
          <svg
            viewBox="0 0 16 16"
            fill="none"
            stroke="currentColor"
            stroke-width="1.2"
            stroke-linejoin="round"
            stroke-linecap="round"
            aria-hidden="true"
          >
            <path d="M3 4.5h10M6.5 4.5V3h3v1.5" />
            <path d="M4.5 4.5l.6 8.5h5.8l.6-8.5" />
            <path d="M6.8 7v4M9.2 7v4" />
          </svg>
        </button>
      </div>
    {/if}
  </div>
{/snippet}

<style>
  .session-history {
    display: flex;
    flex-direction: column;
    height: 100%;
    min-height: 0;
    color: var(--vscode-foreground);
    font-family: var(--vscode-font-family);
  }
  .new-row {
    padding: 8px 12px 4px;
  }
  .new-session {
    display: flex;
    align-items: center;
    justify-content: center;
    gap: 6px;
    width: 100%;
    padding: 6px 10px;
    font-size: 12px;
    color: var(--vscode-button-secondaryForeground, var(--vscode-foreground));
    background: var(
      --vscode-button-secondaryBackground,
      rgba(128, 128, 128, 0.15)
    );
    /* Crimson, as the webview's other actions; not the theme's
       button.border, which is blue in some (Dark 2026). */
    border: 1px solid #c8376a;
    border-radius: 4px;
    cursor: pointer;
  }
  .new-session:hover {
    background: var(
      --vscode-button-secondaryHoverBackground,
      rgba(128, 128, 128, 0.25)
    );
  }
  /* Focus rings are crimson, as everywhere in the webview (app.css):
     VS Code sets --vscode-focusBorder (blue) on <html> itself, so the
     variable can't be rebranded and isn't used here. */
  .new-session:focus-visible {
    outline: 1px solid #c8376a;
    outline-offset: 1px;
  }
  .new-session svg {
    width: 14px;
    height: 14px;
    flex-shrink: 0;
  }
  .history-scroll {
    flex: 1;
    min-height: 0;
    overflow-y: auto;
    padding: 4px 0 8px;
  }
  .section-head {
    display: flex;
    align-items: center;
    gap: 4px;
    width: 100%;
    padding: 8px 8px 4px;
    background: transparent;
    border: none;
    color: var(--vscode-foreground);
    font-size: 11px;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.04em;
    text-align: left;
    cursor: pointer;
  }
  .section-head:focus-visible {
    outline: 1px solid #c8376a;
    outline-offset: -1px;
  }
  .chevron {
    width: 14px;
    height: 14px;
    flex-shrink: 0;
    color: var(--vscode-descriptionForeground);
    transition: transform 0.1s ease;
  }
  .chevron.open {
    transform: rotate(90deg);
  }
  @media (prefers-reduced-motion: reduce) {
    .chevron {
      transition: none;
    }
  }
  .section-count {
    margin-left: auto;
    font-weight: 400;
    color: var(--vscode-descriptionForeground);
  }
  .empty-hint {
    padding: 8px 12px 8px 26px;
    color: var(--vscode-descriptionForeground);
    font-size: 12px;
  }
  .group-label {
    font-size: 11px;
    color: var(--vscode-descriptionForeground);
    padding: 8px 12px 4px 26px;
  }
  .history-row {
    position: relative;
    display: flex;
    align-items: stretch;
    padding: 0 4px 0 18px;
    margin-bottom: 1px;
    /* Let the row shrink past its content size: a long title would
       otherwise widen the panel and push the buttons off-screen. */
    min-width: 0;
  }
  .history-row.active .row-main {
    background: var(
      --vscode-list-inactiveSelectionBackground,
      rgba(128, 128, 128, 0.2)
    );
  }
  .row-main {
    flex: 1;
    display: flex;
    justify-content: space-between;
    align-items: center;
    gap: 8px;
    background: transparent;
    border: none;
    cursor: pointer;
    text-align: left;
    padding: 6px 8px;
    color: var(--vscode-foreground);
    border-radius: 3px;
    min-width: 0;
  }
  .row-main:hover {
    background: var(--vscode-list-hoverBackground);
  }
  .row-main:focus-visible {
    outline: 1px solid #c8376a;
    outline-offset: -1px;
  }
  .row-text {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 3px;
  }
  .row-title {
    min-width: 0;
    font-size: 12px;
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .row-title-text {
    flex: 1;
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .row-subtitle {
    /* Under the title, past the leading slot (13px) and its gap (6px). */
    padding-left: 19px;
    margin-top: 1px;
    font-size: 10px;
    color: var(--vscode-descriptionForeground);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  /* Wide enough that the two buttons fit over it on hover. */
  .row-meta {
    flex-shrink: 0;
    min-width: 44px;
    text-align: right;
    font-size: 10px;
    color: var(--vscode-descriptionForeground);
  }
  /* The buttons take the age's place while the row is hovered or has
     the keyboard focus. */
  .row-actions {
    position: absolute;
    top: 0;
    bottom: 0;
    right: 10px;
    display: flex;
    align-items: center;
    gap: 2px;
    opacity: 0;
    pointer-events: none;
  }
  .history-row.has-actions:hover .row-actions,
  .history-row.has-actions:focus-within .row-actions {
    opacity: 1;
    pointer-events: auto;
  }
  .history-row.has-actions:hover .row-meta,
  .history-row.has-actions:focus-within .row-meta {
    visibility: hidden;
  }
  .row-action {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    width: 20px;
    height: 20px;
    padding: 0;
    background: transparent;
    border: none;
    border-radius: 3px;
    color: var(--vscode-descriptionForeground);
    cursor: pointer;
  }
  .row-action svg {
    width: 15px;
    height: 15px;
  }
  .row-action:hover {
    color: var(--vscode-foreground);
    background: var(--vscode-toolbar-hoverBackground, rgba(128, 128, 128, 0.2));
  }
  .row-action.danger:hover {
    color: var(--vscode-errorForeground, #d7263d);
  }
  .row-action:focus-visible {
    outline: 1px solid #c8376a;
    outline-offset: -1px;
  }
</style>
