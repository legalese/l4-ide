<script lang="ts">
  import type { HistoryEntry } from '$lib/stores/cloud-chat'
  import CloudStatusIcon from './cloud-status-icon.svelte'

  // The slot in front of a conversation's title, the same width for
  // every row so titles line up: a cloud session's state as its cloud;
  // a local chat's dot (crimson, fading in and out, while a turn runs;
  // amber while it waits for the user), or nothing.
  let {
    item,
    streaming,
    waiting,
  }: {
    item: HistoryEntry
    streaming: boolean
    waiting: boolean
  } = $props()
</script>

<span class="lead">
  {#if item.kind === 'cloud'}
    <CloudStatusIcon state={item.state} size={13} />
  {:else if waiting}
    <span
      class="dot waiting"
      role="img"
      aria-label="Waiting for you"
      title="Waiting for you: an approval or a question"
    ></span>
  {:else if streaming}
    <span
      class="dot streaming"
      role="img"
      aria-label="Running"
      title="A turn is still running in this conversation"
    ></span>
  {/if}
</span>

<style>
  .lead {
    flex-shrink: 0;
    width: 13px;
    display: inline-flex;
    align-items: center;
    justify-content: center;
  }
  .dot {
    width: 7px;
    height: 7px;
    border-radius: 50%;
  }
  /* Same crimson as the sidebar's active-tab underline, so a running
     chat reads as "live" without a label. */
  .dot.streaming {
    background: #c8376a;
    animation: streaming-pulse 1.2s ease-in-out infinite;
  }
  .dot.waiting {
    background: var(--vscode-editorWarning-foreground, #cca700);
  }
  @media (prefers-reduced-motion: reduce) {
    .dot.streaming {
      animation: none;
    }
  }
  @keyframes streaming-pulse {
    0%,
    100% {
      opacity: 0.35;
    }
    50% {
      opacity: 1;
    }
  }
</style>
