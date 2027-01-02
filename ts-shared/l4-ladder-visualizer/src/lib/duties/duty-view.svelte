<!-- The Duty tree tab, for a host to mount: the tree (`duty-pane.svelte`), or `why` there is none. -->
<script lang="ts">
  import { SvelteFlowProvider } from '@xyflow/svelte'
  import DutyPane, { type Props } from './duty-pane.svelte'
  import NotDrawn from './not-drawn.svelte'

  let {
    tree,
    why,
    ...rest
  }: Omit<Props, 'tree'> & { tree: Props['tree'] | null; why?: string } =
    $props()
</script>

<div class="duty-view">
  {#if why}<NotDrawn {why} over={tree !== null} />{/if}
  {#if tree}
    <div class="drawn">
      <SvelteFlowProvider>
        <DutyPane {tree} {...rest} />
      </SvelteFlowProvider>
    </div>
  {/if}
</div>

<style>
  .duty-view {
    display: flex;
    flex-direction: column;
    height: 100%;
  }
  .drawn {
    flex: 1;
    min-height: 0;
  }
</style>
