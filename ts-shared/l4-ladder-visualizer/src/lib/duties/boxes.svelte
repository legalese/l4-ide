<!--
  A condition drawn as the decision graph draws a rule (`look`): on a duty's card its PROVIDED,
  and at the start of a case what the case goes by. A box whose value is known says it. With
  `ask` a click on a box asks for it.
-->
<script lang="ts" module>
  import type { NodeId } from '@repo/ladder-core'

  export interface Asking {
    /** The name a box has on the page. */
    readonly name: (box: NodeId) => string
    /** The one whose answers are open. */
    readonly open: string | undefined
    readonly onask: (name: string) => void
  }
</script>

<script lang="ts">
  import type { LookBox, LookScene } from '../view/look.js'
  import LookLayer from '../view/look-layer.svelte'
  import Sign from './sign.svelte'

  let { scene, ask }: { scene: LookScene; ask?: Asking } = $props()
  const said = (n: LookBox) =>
    n.value === 'TrueV' ? 'yes' : n.value === 'FalseV' ? 'no' : 'not answered'
</script>

<LookLayer {scene} />
{#each scene.nodes as n (n.id)}
  {#if n.kind === 'leaf'}
    {@const name = ask?.name(n.id)}
    <svelte:element
      this={ask ? 'button' : 'div'}
      type={ask ? 'button' : undefined}
      role={ask ? undefined : 'presentation'}
      class="box"
      class:yes={n.value === 'TrueV'}
      class:no={n.value === 'FalseV'}
      class:moot={n.moot}
      style:left="{n.x}px"
      style:top="{n.y}px"
      style:width="{n.w}px"
      style:height="{n.h}px"
      aria-label={ask ? `${n.label}, ${said(n)}` : undefined}
      aria-expanded={ask ? ask.open === name : undefined}
      data-box={name}
      onclick={ask ? () => ask.onask(name!) : undefined}
    >
      {#if n.pre}<span class="pre">{n.pre}</span>{/if}
      {#each n.lines as line, i (i)}<span>{line}</span>{/each}
      {#if n.value !== 'UnknownV'}<span class="badge"
          ><Sign as={n.value === 'TrueV' ? 'yes' : 'no'} /></span
        >{/if}
    </svelte:element>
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
  .box {
    --edge: 1px;
    position: absolute;
    box-sizing: border-box;
    display: block;
    margin: 0;
    padding: calc(9px - var(--edge));
    font: inherit;
    font-size: 13px;
    line-height: 17px;
    text-align: left;
    white-space: nowrap;
    color: inherit;
    background: var(--box);
    border: var(--edge) solid var(--boxl);
    border-radius: 7px;
  }
  /* as on the decision graph */
  button.box {
    --edge: 1.5px;
    pointer-events: all;
    cursor: pointer;
  }
  button.box.yes,
  button.box.no {
    --edge: 2px;
  }
  button.box:hover {
    --edge: 2.5px;
  }
  button.box:focus-visible {
    outline: 3px solid var(--case);
    outline-offset: 1px;
  }
  .box > span {
    display: block;
  }
  .yes {
    background: var(--yesbg);
    border-color: var(--yes);
  }
  .no {
    background: var(--nobg);
    border-color: var(--no);
  }
  .moot {
    opacity: 0.42;
    border-style: dashed;
  }
  .box > .pre {
    font-size: 11px;
    line-height: 14px;
    color: var(--emut);
  }
  .box > .badge {
    position: absolute;
    right: 3px;
    top: -9px;
    display: grid;
    place-items: center;
    width: 16px;
    height: 16px;
    border-radius: 50%;
    color: var(--oncase);
    background: var(--yes);
  }
  .no > .badge {
    background: var(--no);
  }
  .badge :global(.sign) {
    width: 10px;
    height: 10px;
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
