<!--
  One box of the ladder: a leaf, a case chip, a folded group or the decision's own name.
  Its size and place come from the layout, and its label is set in the font the layout
  measured, so the text fits exactly. Colour comes from the state (live, dead, unknown);
  a moot box fades.
-->
<script lang="ts" module>
  import type { BoxData } from './scene-to-flow.js'

  export type BoxNodeData = BoxData & {
    moot: boolean
    /** The answer given to this box (a chip's TRUE is a pick). */
    answer: 'TrueV' | 'FalseV' | 'UnknownV'
    canAnswer: boolean
  }
</script>

<script lang="ts">
  import type { NodeProps, Node } from '@xyflow/svelte'
  import { ladderActions } from './ladder-context.js'

  let { data }: NodeProps<Node<BoxNodeData, 'box'>> = $props()
  const actions = ladderActions()
</script>

<div
  class="lad-box role-{data.role} state-{data.state}"
  class:moot={data.moot}
  class:tentative={data.tentative}
  class:picked={data.role === 'chip' && data.answer === 'TrueV'}
  class:fixed={!data.canAnswer && data.role !== 'placeholder'}
  title={data.label}
  onclick={() => actions.activate(data.id)}
  role="presentation"
>
  {#if data.role === 'placeholder'}<span class="caret" aria-hidden="true"
      >▸</span
    >{/if}
  {#if data.lines}
    <span class="lines"
      >{#each data.lines as line, i (i)}<span class="line">{line}</span
        >{/each}</span
    >
  {:else}
    <span class="label">{data.label}</span>
  {/if}
</div>

<style>
  .lad-box {
    box-sizing: border-box;
    width: 100%;
    height: 100%;
    display: flex;
    align-items: center;
    justify-content: center;
    gap: var(--ladder-caret-gap, 8px);
    padding: 0;
    font-family: var(--ladder-font);
    font-size: var(--ladder-font-size);
    line-height: var(--ladder-line-height);
    white-space: nowrap;
    color: var(--ladder-ink);
    background: var(--ladder-box-fill);
    border: 1.5px solid var(--ladder-unknown);
    border-radius: 4px;
    cursor: pointer;
    user-select: none;
    transition:
      opacity 200ms ease,
      background-color 200ms ease,
      border-color 200ms ease;
  }
  .lines {
    display: flex;
    flex-direction: column;
    align-items: center;
  }
  .state-live {
    border-color: var(--ladder-live);
    background: var(--ladder-live-fill);
    border-width: 2.5px;
  }
  .state-dead {
    border-color: var(--ladder-dead);
    background: var(--ladder-dead-fill);
  }
  .role-chip {
    border-radius: 999px;
    border-style: solid;
    font-style: italic;
  }
  .role-chip.picked {
    font-style: normal;
    font-weight: 600;
  }
  .role-placeholder {
    background: var(--ladder-placeholder-fill);
    border-style: dashed;
  }
  .caret {
    color: var(--ladder-muted);
  }
  .tentative {
    border-style: dotted;
  }
  .fixed {
    cursor: default;
  }
  .moot {
    opacity: 0.4;
  }
</style>
