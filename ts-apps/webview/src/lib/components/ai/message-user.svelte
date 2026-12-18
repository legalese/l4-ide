<script lang="ts">
  // import CopyButton from './copy-button.svelte'
  import type { UserTurnChip } from '$lib/stores/ai-chat.svelte'
  import type { CloudToolChip } from '$lib/stores/cloud-chat'
  import { splitLeadingBlock } from './leading-block'

  let {
    content,
    chips,
    shouldStick = false,
    userIndex = -1,
    pending = false,
    tools = [],
    onToolSignIn,
    rollback = null,
  }: {
    content: string
    chips?: UserTurnChip[]
    shouldStick?: boolean
    userIndex?: number
    /** True for a user bubble that's still queued in the extension's
     *  inject pipeline (the extension has not yet echoed
     *  `queue-consumed` for it). Renders the bubble at reduced
     *  opacity so the user can see it landed but isn't part of the
     *  active model request yet, and excludes it from the
     *  scroll-sticky header set (the data-pending attribute below
     *  is read by message-list's offset collector). */
    pending?: boolean
    /** Cloud conversations: MCP servers passed to the session (on its
     *  first prompt), as chips after the files. One that needs a
     *  sign-in here is amber, and a click on it signs in. */
    tools?: CloudToolChip[]
    onToolSignIn?: (server: string) => void
    /** Cloud conversations: roll the files back to before this
     *  prompt. A subtle icon in the bubble's top right corner. */
    rollback?: { title: string; onClick: () => void } | null
  } = $props()

  // A block for the model only, at the start of the first prompt,
  // shows as a pill.
  const block = $derived(userIndex === 0 ? splitLeadingBlock(content) : null)
  const text = $derived(block ? block.rest : content)
</script>

{#snippet toolIcon()}
  <svg
    class="chip-icon"
    viewBox="0 0 16 16"
    aria-hidden="true"
    fill="none"
    stroke="currentColor"
    stroke-width="1.4"
    stroke-linejoin="round"
  >
    <path
      d="M10.6 2.2a3.2 3.2 0 0 0-3.1 4.2L2.6 11.3a1.5 1.5 0 0 0 2.1 2.1l4.9-4.9a3.2 3.2 0 0 0 4.2-3.1l-2 2-1.9-.5-.5-1.9z"
    />
  </svg>
{/snippet}

<div
  class="user-row user-message-wrapper"
  class:sticky={shouldStick}
  class:pending
  data-user-index={userIndex}
  data-pending={pending ? 'true' : 'false'}
>
  <div class="user-bubble" class:has-action={!!rollback}>
    {#if rollback}
      <button
        type="button"
        class="rollback-btn"
        title={rollback.title}
        aria-label={rollback.title}
        onclick={rollback.onClick}
      >
        <svg
          viewBox="0 0 16 16"
          aria-hidden="true"
          fill="none"
          stroke="currentColor"
          stroke-width="1.4"
          stroke-linecap="round"
          stroke-linejoin="round"
        >
          <path d="M3.67 6A5 5 0 1 1 3.08 9.37" />
          <path d="M3.4 2.9V6.2H6.7" />
        </svg>
      </button>
    {/if}
    {#if block || (chips && chips.length > 0) || tools.length > 0}
      <!-- Echo the staged-context chips captured at submit time. Same
           mild gray fill / layout as the input strip so the bubble
           reads as "this is what I sent you". -->
      <div class="user-chips" role="list" aria-label="Attached context">
        {#if block}
          <span
            class="user-chip label"
            role="listitem"
            title="Instructions sent with this prompt"
          >
            <span class="chip-name">{block.label}</span>
          </span>
        {/if}
        {#each chips ?? [] as chip, i (i)}
          <span
            class="user-chip"
            role="listitem"
            title={chip.kind === 'active-file' || chip.kind === 'file'
              ? chip.path
              : chip.name}
          >
            <svg
              class="chip-icon"
              viewBox="0 0 16 16"
              aria-hidden="true"
              fill="none"
              stroke="currentColor"
              stroke-width="1.4"
              stroke-linejoin="round"
            >
              {#if chip.kind === 'image'}
                <rect x="2" y="3" width="12" height="10" rx="1.5" />
                <circle cx="6" cy="7" r="1.2" />
                <path d="M14 11l-3.5-3.5L4 13" />
              {:else}
                <!-- Document glyph covers both `pdf` attachments and
                     the `active-file` context chip. -->
                <path d="M4 2h5l3 3v9H4z" />
                <path d="M9 2v3h3" />
              {/if}
            </svg>
            <span class="chip-name">{chip.name}</span>
            {#if chip.kind === 'active-file' && chip.selectionStartLine !== undefined && chip.selectionEndLine !== undefined}
              <!-- Show the 1-based inclusive line range the chip was
                   advertising at send time (e.g. `:1-33`). The model
                   sees the same range in `<editor-context>`. -->
              <span class="chip-range">
                :{chip.selectionStartLine}{chip.selectionEndLine !==
                chip.selectionStartLine
                  ? `-${chip.selectionEndLine}`
                  : ''}
              </span>
            {/if}
          </span>
        {/each}
        {#each tools as tool (tool.name)}
          {#if tool.needsSignIn}
            <span class="chip-slot" role="listitem">
              <button
                type="button"
                class="user-chip tool sign-in"
                disabled={tool.signingIn}
                title={tool.signingIn
                  ? `Signing in to ${tool.name}…`
                  : `Sign in to ${tool.name}: the cloud session can't use its tools until you do`}
                onclick={() => onToolSignIn?.(tool.name)}
              >
                {@render toolIcon()}
                <span class="chip-name">{tool.name}</span>
              </button>
            </span>
          {:else}
            <span
              class="user-chip tool"
              role="listitem"
              title={`MCP server passed to the cloud session: ${tool.name}. Its tools run there without approval.`}
            >
              {@render toolIcon()}
              <span class="chip-name">{tool.name}</span>
            </span>
          {/if}
        {/each}
      </div>
    {/if}
    {#if text}
      <pre class="user-text">{text}</pre>
    {/if}
    <!-- <div class="user-copy">
      <CopyButton getText={() => content} />
    </div> -->
  </div>
</div>

<style>
  .user-row {
    display: flex;
    padding: 16px 0 4px;
  }
  .user-row:first-child {
    padding-top: 0px;
  }
  .user-row.sticky {
    position: sticky;
    padding-top: 0px;
    top: 0px;
    z-index: 10;
  }
  /* Pending injection — the extension hasn't yet echoed
     consumption of this submit. Reads as "queued" rather than
     "sent": dim the bubble + chips so the user can see it landed
     but understand it isn't part of the active model request yet.
     Snaps back to full opacity once `onQueueConsumed` clears the
     pending flag in the store. */
  .user-row.pending .user-bubble {
    opacity: 0.55;
    transition: opacity 0.15s ease-out;
  }
  .user-bubble {
    position: relative;
    flex: 1;
    background: var(--vscode-input-background, rgba(127, 127, 127, 0.12));
    border: 1px solid var(--vscode-widget-border, rgba(127, 127, 127, 0.2));
    border-radius: 10px;
    padding: 8px 10px;
    margin-left: -10px;
    margin-right: -10px;
    box-shadow: 0 0 16px 2px
      var(--vscode-input-background, rgba(127, 127, 127, 0.12));
  }
  /* Cap a non-sticky user bubble at half the chat's visible height
     (`cqh` resolves against the `.message-list` size container) and let
     it scroll internally rather than dominating the whole chat. The
     sticky variant has its own 3-line cap below, so we exclude it. */
  .user-row:not(.sticky) .user-bubble {
    max-height: 50cqh;
    overflow-y: auto;
  }
  .user-text {
    margin: 0;
    white-space: pre-wrap;
    word-break: break-word;
    font-family: inherit;
    font-size: 13px;
    line-height: 1.4;
  }
  /* Chips echoed above the user's text. Same mild-gray fill as the
     input-box staged chips so visually they feel like the same object
     that just got sent. No remove / preview affordances here — this
     is a read-only record of what went along with the message. */
  .user-chips {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
    margin-bottom: 6px;
  }
  .user-chip {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    padding: 2px 8px 2px 6px;
    background: rgba(128, 128, 128, 0.14);
    border-radius: 3px;
    font-size: 11px;
    color: var(--vscode-descriptionForeground);
    max-width: 220px;
  }
  /* Instructions sent with the prompt: a pill with their label. */
  .user-chip.label {
    padding: 2px 8px;
    border-radius: 999px;
  }
  /* MCP servers: like a file chip, without the fill. */
  .user-chip.tool {
    background: transparent;
    padding-left: 2px;
  }
  .chip-slot {
    display: contents;
  }
  /* One that needs a sign-in here: amber, and a button. */
  .user-chip.tool.sign-in {
    border: none;
    font-family: inherit;
    color: var(--vscode-editorWarning-foreground, #cca700);
    cursor: pointer;
  }
  .user-chip.tool.sign-in:hover:not(:disabled) {
    text-decoration: underline;
  }
  .user-chip.tool.sign-in:disabled {
    cursor: default;
    opacity: 0.7;
  }
  .chip-icon {
    width: 12px;
    height: 12px;
    flex-shrink: 0;
  }
  .chip-name {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .chip-range {
    flex-shrink: 0;
    opacity: 0.75;
    font-variant-numeric: tabular-nums;
  }
  /* When the user bubble is stuck to the top of the scroll area, cap
     it at ~3 lines so a long prompt doesn't occlude the assistant
     stream underneath. The fade-mask hints that more text is hidden;
     the unpinned copy below (the full-length original in the flow)
     still renders unclipped. */
  .user-row.sticky .user-text {
    max-height: calc(1.4em * 3);
    overflow: hidden;
    mask-image: linear-gradient(
      to bottom,
      black 0,
      black calc(1.4em * 2.25),
      transparent 100%
    );
    -webkit-mask-image: linear-gradient(
      to bottom,
      black 0,
      black calc(1.4em * 2.25),
      transparent 100%
    );
  }
  /* .user-copy {
    position: absolute;
    top: 2px;
    right: 2px;
  } */
  .user-bubble.has-action {
    padding-right: 30px;
  }
  /* Centred on a one-line bubble (8px padding, a 13px × 1.4 line, 8px
     padding), and as far from the right edge: the icon is as far from
     the top, right and bottom borders. Longer prompts keep it in the
     top right corner. */
  .rollback-btn {
    position: absolute;
    top: calc((16px + 13px * 1.4 - 20px) / 2);
    right: calc((16px + 13px * 1.4 - 20px) / 2);
    display: inline-flex;
    align-items: center;
    justify-content: center;
    width: 20px;
    height: 20px;
    padding: 0;
    border: none;
    border-radius: 3px;
    background: transparent;
    color: var(--vscode-descriptionForeground);
    opacity: 0.6;
    cursor: pointer;
  }
  .user-bubble:hover .rollback-btn,
  .rollback-btn:focus-visible {
    opacity: 1;
  }
  .rollback-btn:hover {
    color: var(--vscode-foreground);
    background: var(
      --vscode-toolbar-hoverBackground,
      rgba(128, 128, 128, 0.15)
    );
  }
  .rollback-btn svg {
    width: 13px;
    height: 13px;
  }
</style>
