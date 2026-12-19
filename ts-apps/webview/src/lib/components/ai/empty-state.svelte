<script lang="ts">
  import { relativeTime, type HistoryEntry } from '$lib/stores/cloud-chat'
  import ConversationLead from './conversation-lead.svelte'

  let {
    onSeed,
    deployment = null,
    recent = [],
    streamingIds = [],
    waitingIds = [],
    onOpen,
  }: {
    /** Invoked with the pre-filled text for the selected seed. The
     * parent drops it into the textarea and triggers the file picker
     * — every seed expects a source document. */
    onSeed: (seed: { prompt: string }) => void
    /** Set when the chat is bound to a deployment ("Use in chat").
     *  In that mode we replace the generic "Get started" seeds with
     *  an info box describing what this deployment is for. */
    deployment?: {
      deploymentId: string
      intendedUse: string
    } | null
    /** The last few conversations, local and cloud, most recent first.
     *  Shown under the seeds; the section is left out when empty. */
    recent?: HistoryEntry[]
    streamingIds?: string[]
    waitingIds?: string[]
    onOpen?: (id: string) => void
  } = $props()

  const streamingSet = $derived(new Set(streamingIds))
  const waitingSet = $derived(new Set(waitingIds))

  // Fallback when the deployment has no "Intended use" metadata set.
  const FALLBACK_INTENDED_USE =
    'Ask questions regarding the rules in this deployment or attach files that should be checked for compliance'

  const intendedUseText = $derived(
    deployment?.intendedUse?.trim()
      ? deployment.intendedUse.trim()
      : FALLBACK_INTENDED_USE
  )

  // Each seed: (1) opens a file picker for the user's source document,
  // (2) drops a pre-crafted prompt into the input so the only thing
  // left for the user to do is click ↑.
  const seeds: Array<{
    label: string
    prompt: string
  }> = [
    {
      label:
        'Auto-formalize my legal draft in L4 to find gaps and inconsistencies',
      prompt:
        'Auto-formalize the attached legal draft in L4 to find gaps and inconsistencies.',
    },
    {
      label: 'Help me solve the attached rules to find a solution for:',
      prompt: 'Help me solve the attached rules to find a solution for: ',
    },
    {
      label: 'Create an MCP L4 compliance toolset for a policy or regulation',
      prompt:
        'Create an MCP L4 compliance toolset for the attached policy or regulation.',
    },
  ]
</script>

<div class="empty-state">
  {#if deployment}
    <div class="deployment-info" role="note">
      <p class="info-heading">Intended use</p>
      <p class="info-body">{intendedUseText}</p>
    </div>
  {:else}
    <p class="empty-heading">Get started</p>
    <div class="seed-buttons">
      {#each seeds as seed}
        <button class="seed-button" type="button" onclick={() => onSeed(seed)}>
          <span class="seed-mark" aria-hidden="true">✦</span>
          <span class="seed-label">{seed.label}</span>
        </button>
      {/each}
    </div>
    {#if recent.length > 0 && onOpen}
      <hr class="section-divider" />
      <p class="empty-heading">Recent</p>
      <div class="recent-list">
        {#each recent as item (item.id)}
          <button
            class="recent-row"
            type="button"
            title={item.title || 'Untitled'}
            onclick={() => onOpen(item.id)}
          >
            <ConversationLead
              {item}
              streaming={streamingSet.has(item.id)}
              waiting={waitingSet.has(item.id)}
            />
            <span class="recent-title">{item.title || 'Untitled'}</span>
            <span class="recent-meta">{relativeTime(item.lastActivity)}</span>
          </button>
        {/each}
      </div>
    {/if}
  {/if}
</div>

<style>
  .empty-state {
    display: flex;
    flex-direction: column;
    align-items: center;
    /* `safe`: on a short sidebar the content starts at the top and
       scrolls, rather than being cut off above. */
    justify-content: safe center;
    gap: 12px;
    flex: 1;
    min-height: 0;
    overflow-y: auto;
    padding: 24px 16px;
  }
  .empty-heading {
    margin: 0;
    color: var(--vscode-descriptionForeground);
    font-size: 12px;
    text-transform: uppercase;
    letter-spacing: 0.06em;
  }
  .deployment-info {
    width: 100%;
    max-width: 320px;
    box-sizing: border-box;
    padding: 14px 16px;
  }
  .info-heading {
    margin: 0 0 8px;
    color: var(--vscode-descriptionForeground);
    font-size: 12px;
    text-transform: uppercase;
    letter-spacing: 0.06em;
  }
  .info-body {
    margin: 0;
    color: var(--vscode-descriptionForeground);
    /* A shade more transparent than the "Intended use" title so the
       heading stays the visual anchor. */
    opacity: 0.75;
    font-size: 13px;
    line-height: 1.5;
    white-space: pre-wrap;
  }
  .seed-buttons {
    display: flex;
    flex-direction: column;
    gap: 8px;
    width: 100%;
    max-width: 320px;
  }
  .seed-button {
    display: flex;
    align-items: flex-start;
    gap: 8px;
    width: 100%;
    text-align: left;
    background: transparent;
    color: var(--vscode-foreground);
    border: 1px solid rgba(128, 128, 128, 0.3);
    border-radius: 4px;
    padding: 10px 12px;
    font-size: 12px;
    line-height: 1.4;
    cursor: pointer;
    transition:
      border-color 0.12s ease-out,
      background-color 0.12s ease-out;
  }
  .seed-mark {
    flex-shrink: 0;
    color: #c8376a;
  }
  .seed-label {
    flex: 1;
  }
  .seed-button:hover {
    background: rgba(128, 128, 128, 0.08);
    border-color: rgba(180, 180, 180, 0.6);
  }
  .seed-button:focus,
  .seed-button:focus-visible {
    outline: none;
    border-color: rgba(200, 200, 200, 0.75);
  }
  /* With the container's 12px gap, 12px of margin leaves 24px of air
     on each side of the line. */
  .section-divider {
    width: 100%;
    max-width: 320px;
    margin: 12px 0;
    border: none;
    border-top: 1px solid rgba(128, 128, 128, 0.2);
  }
  .recent-list {
    display: flex;
    flex-direction: column;
    gap: 2px;
    width: 100%;
    max-width: 320px;
  }
  /* Lighter than the seeds: no border, just the list hover. */
  .recent-row {
    display: flex;
    align-items: center;
    gap: 8px;
    width: 100%;
    min-width: 0;
    text-align: left;
    background: transparent;
    color: var(--vscode-foreground);
    border: 1px solid transparent;
    border-radius: 4px;
    padding: 6px 12px;
    font-size: 12px;
    cursor: pointer;
  }
  .recent-row:hover {
    background: var(--vscode-list-hoverBackground, rgba(128, 128, 128, 0.08));
  }
  .recent-row:focus,
  .recent-row:focus-visible {
    outline: none;
    border-color: rgba(200, 200, 200, 0.75);
  }
  .recent-title {
    flex: 1;
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .recent-meta {
    flex-shrink: 0;
    font-size: 10px;
    color: var(--vscode-descriptionForeground);
  }
</style>
