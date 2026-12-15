<!-- A call drawn open in place: the called rule's body sits inside, the name on top folds it. -->
<script lang="ts">
  import type { NodeProps, Node } from '@xyflow/svelte'
  import type { PanelData } from './scene-to-flow.js'
  import { ladderActions } from './ladder-context.js'

  let { data }: NodeProps<Node<PanelData, 'panel'>> = $props()
  const actions = ladderActions()
  const shade = $derived(
    data.levels <= 1 ? 1 : 1 - data.depth / Math.max(1, data.levels - 1)
  )
</script>

<div class="lad-panel" style:--shade={shade}>
  <button
    class="name"
    type="button"
    tabindex="-1"
    onclick={() => actions.toggleFold(data.id)}>{data.label}</button
  >
</div>

<style>
  .lad-panel {
    box-sizing: border-box;
    width: 100%;
    height: 100%;
    border-radius: 10px;
    background: color-mix(
      in srgb,
      var(--ladder-panel) calc(var(--shade) * 100%),
      transparent
    );
    border: 1px solid var(--ladder-panel-edge);
    pointer-events: none;
  }
  .name {
    all: unset;
    pointer-events: auto;
    position: absolute;
    left: 10px;
    top: 2px;
    font-family: var(--ladder-font);
    font-size: 11px;
    font-weight: 600;
    color: var(--ladder-muted);
    cursor: pointer;
  }
</style>
