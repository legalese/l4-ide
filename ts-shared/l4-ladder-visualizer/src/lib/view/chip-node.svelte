<!--
  A case of a CONSIDER, at the start of its lane. A click picks it; the picked case is
  filled, the others fade. The names it binds are drawn lighter; OTHERWISE says the cases it
  covers. A case with no branch is dashed red and cannot be picked.
-->
<script lang="ts" module>
  import type { LookChip } from './look.js'

  export type ChipNodeData = LookChip & { canAnswer: boolean }
</script>

<script lang="ts">
  import type { NodeProps, Node } from '@xyflow/svelte'
  import { ladderActions } from './ladder-context.js'

  let { data }: NodeProps<Node<ChipNodeData, 'chip'>> = $props()
  const actions = ladderActions()
  const title = $derived(
    data.coversAll.length
      ? `${data.pattern}: ${data.coversAll.join(', ')}`
      : data.binds
        ? `${data.label} (${data.binds} names what this case holds)`
        : data.label
  )
</script>

<div
  class="chip"
  class:on={data.picked}
  class:off={data.off}
  class:miss={data.missing}
  class:moot={data.moot}
  class:fixed={!data.canAnswer}
  {title}
  onclick={() => actions.activate(data.id)}
  role="presentation"
>
  <span class="pat">{data.pattern}</span>{#if data.binds}<span class="bind"
      >{#each data.binds.split(' ') as name, i (i)}&nbsp;<span class="name"
          >{name}</span
        >{/each}</span
    >{/if}{#if data.covers}<span class="cov">&nbsp;·&nbsp;{data.covers}</span
    >{/if}
</div>

<style>
  .chip {
    box-sizing: border-box;
    width: 100%;
    height: 100%;
    padding: 0 11.5px;
    display: flex;
    align-items: center;
    font-family: var(--ladder-font);
    font-size: 12px;
    font-weight: 600;
    line-height: 1;
    white-space: nowrap;
    color: var(--case);
    background: var(--ed);
    border: 1.5px solid var(--case);
    border-radius: 13px;
    cursor: pointer;
    user-select: none;
    transition:
      opacity 200ms ease,
      background-color 200ms ease;
  }
  .chip:hover {
    border-width: 2.5px;
    padding: 0 10.5px;
  }
  .bind {
    font-weight: 400;
  }
  /* each name underlined, not the space before it */
  .bind .name {
    text-decoration: underline dotted;
    text-underline-offset: 3px;
  }
  .cov {
    font-weight: 400;
    font-size: 11px;
  }
  .on {
    background: var(--case);
    color: var(--oncase);
  }
  .off,
  .moot {
    opacity: 0.45;
  }
  .miss {
    background: none;
    color: var(--no);
    border: 1.5px dashed var(--no);
    cursor: default;
  }
  .fixed {
    cursor: default;
  }
</style>
