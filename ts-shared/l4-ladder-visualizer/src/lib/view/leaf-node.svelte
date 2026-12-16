<!--
  A box: whose it is on a small line, then what it says. Green with a tick when it holds,
  red with a cross when it does not, plain while unknown; faded when its answer no longer
  matters. Its size comes from the layout, which measured the same type faces. A call folded
  to one box is drawn as a stack, with a + that opens it again.
-->
<script lang="ts" module>
  import type { LookBox } from './look.js'
  import type { UBoolValue } from '@repo/ladder-core'

  export type LeafNodeData = LookBox & {
    /** The answer the reader gave; the tick or cross shows only for that. */
    answer: UBoolValue
    canAnswer: boolean
    canUnfold: boolean
  }
</script>

<script lang="ts">
  import type { NodeProps, Node } from '@xyflow/svelte'
  import { ladderActions } from './ladder-context.js'

  let { data }: NodeProps<Node<LeafNodeData, 'leaf'>> = $props()
  const actions = ladderActions()
  const tone = $derived(
    data.value === 'TrueV' ? 'yes' : data.value === 'FalseV' ? 'no' : 'unk'
  )
</script>

<div
  class="leaf {tone}"
  class:moot={data.moot && data.answer === 'UnknownV'}
  class:fixed={!data.canAnswer && !data.folded}
  class:folded={data.folded}
  title={data.label}
  onclick={() => actions.activate(data.id)}
  role="presentation"
>
  {#if data.pre}<div class="pre">{data.pre}</div>{/if}
  {#each data.lines as line, i (i)}<div class="line">{line}</div>{/each}
  {#if data.answer !== 'UnknownV'}
    <svg class="badge" viewBox="-9 -9 18 18" aria-hidden="true">
      <circle r="8" />
      {#if data.answer === 'TrueV'}
        <path d="M-4 0l3 3 5-6" />
      {:else}
        <path d="M-3.5 -3.5l7 7M3.5 -3.5l-7 7" />
      {/if}
    </svg>
  {/if}
  {#if data.canUnfold}
    <button
      type="button"
      class="unfold"
      tabindex="-1"
      title={data.folded ? 'Open it' : 'Unfold its definition'}
      aria-label={data.folded ? 'Open it' : 'Unfold its definition'}
      onclick={(e) => {
        e.stopPropagation()
        actions.unfold(data.id)
      }}
    >
      <svg viewBox="-9 -9 18 18" aria-hidden="true">
        <circle r="8" />
        <path d="M-4 0h8M0 -4v8" />
      </svg>
    </button>
  {/if}
</div>

<style>
  .leaf {
    position: relative;
    box-sizing: border-box;
    width: 100%;
    height: 100%;
    padding: 7.5px 7.5px;
    font-family: var(--ladder-font);
    color: var(--eink);
    background: var(--box);
    border: 1.5px solid var(--boxl);
    border-radius: 7px;
    white-space: nowrap;
    cursor: pointer;
    user-select: none;
    transition:
      opacity 200ms ease,
      background-color 200ms ease,
      border-color 200ms ease;
  }
  .leaf:hover {
    border-width: 2.5px;
    padding: 6.5px;
  }
  .pre {
    font-size: 11px;
    line-height: 14px;
    color: var(--emut);
  }
  .line {
    font-size: 13px;
    line-height: 17px;
  }
  .yes {
    background: var(--yesbg);
    border: 2px solid var(--yes);
    padding: 7px;
  }
  .no {
    background: var(--nobg);
    border: 2px solid var(--no);
    padding: 7px;
  }
  .moot {
    opacity: 0.42;
    border-style: dashed;
  }
  .fixed {
    cursor: default;
  }
  .badge {
    position: absolute;
    right: 4px;
    top: -9px;
    width: 18px;
    height: 18px;
    overflow: visible;
  }
  .badge circle {
    stroke: var(--ed);
    stroke-width: 2;
  }
  .yes .badge circle {
    fill: var(--yes);
  }
  .no .badge circle {
    fill: var(--no);
  }
  .unk .badge circle {
    fill: var(--boxl);
  }
  .badge path {
    fill: none;
    stroke: var(--oncase);
    stroke-width: 2;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  /* a call folded to one box: its rule's boxes are behind it */
  .folded {
    box-shadow:
      3px 3px 0 -1.5px var(--ed),
      3px 3px 0 0 var(--boxl);
  }
  .unfold {
    all: unset;
    position: absolute;
    left: 3px;
    top: -9px;
    width: 18px;
    height: 18px;
    cursor: pointer;
  }
  .unfold svg {
    width: 18px;
    height: 18px;
    overflow: visible;
  }
  .unfold circle {
    fill: var(--ed);
    stroke: var(--case);
    stroke-width: 1.5;
  }
  .unfold path {
    stroke: var(--case);
    stroke-width: 1.6;
  }
  .unfold:focus-visible circle {
    stroke-width: 2.5;
  }
</style>
