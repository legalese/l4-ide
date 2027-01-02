<!--
  A condition drawn as the decision graph draws a rule (`look`): a duty's PROVIDED on its card,
  and an IF of more than one box.
-->
<script lang="ts">
  import type { LookScene } from '../view/look.js'
  import LookLayer from '../view/look-layer.svelte'
  import Box, { type Asking } from './box.svelte'

  let { scene, ask }: { scene: LookScene; ask?: Asking } = $props()
</script>

<LookLayer {scene} />
{#each scene.nodes as n (n.id)}
  {#if n.kind === 'leaf'}
    <Box id={n.id} at={n} label={n.label} value={n.value} moot={n.moot} {ask}>
      {#if n.pre}<span class="pre">{n.pre}</span>{/if}
      {#each n.lines as line, i (i)}<span class="line">{line}</span>{/each}
    </Box>
  {:else}
    <div
      class="chip"
      style:left="{n.x}px"
      style:top="{n.y}px"
      style:width="{n.w}px"
      style:height="{n.h}px"
    >
      {n.pattern}{n.binds ? ` ${n.binds}` : ''}{n.covers
        ? ` · ${n.covers}`
        : ''}
    </div>
  {/if}
{/each}

<style>
  .line,
  .pre {
    display: block;
  }
  .pre {
    font-size: 11px;
    line-height: 14px;
    color: var(--emut);
  }
  .chip {
    position: absolute;
    box-sizing: border-box;
    display: flex;
    align-items: center;
    padding: 0 12px;
    font-size: 12px;
    font-weight: 600;
    white-space: pre;
    color: var(--case-ink);
    background: var(--ed);
    border: 1px solid var(--case);
    border-radius: 13px;
  }
</style>
