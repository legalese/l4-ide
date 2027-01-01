<!--
  A duty's PROVIDED on its card, drawn as the decision graph draws a rule (`look`), in L4's own
  words and a little smaller. Once it has been put to an event, its boxes say what they came to.
-->
<script lang="ts">
  import type { Measure } from '../view/look.js'
  import LookLayer from '../view/look-layer.svelte'
  import {
    CONDITION_SCALE,
    conditionScene,
    type Condition,
  } from './duty-text.js'
  import Lines from './lines.svelte'
  import Sign from './sign.svelte'

  interface Props {
    condition: Exclude<Condition, { as: 'text' }>
    tests?: ReadonlyMap<number, boolean>
    measure: Measure
  }
  let { condition: c, tests, measure }: Props = $props()

  const scene = $derived(
    c.as === 'graph'
      ? tests && c.fixed
        ? conditionScene(c.fn, tests, measure)
        : c.scene
      : undefined
  )
  const one = $derived(c.as === 'box' ? tests?.get(c.id) : undefined)
</script>

{#snippet badge(value: boolean)}
  <span class="badge"><Sign as={value ? 'yes' : 'no'} /></span>
{/snippet}

{#if c.as === 'box'}
  <div class="box one" class:yes={one === true} class:no={one === false}>
    <Lines lines={c.lines} />
    {#if one !== undefined}{@render badge(one)}{/if}
  </div>
{:else if scene}
  <div
    class="tray"
    style:width="{scene.width * CONDITION_SCALE}px"
    style:height="{scene.height * CONDITION_SCALE}px"
  >
    <div
      class="graph"
      style:width="{scene.width}px"
      style:height="{scene.height}px"
      style:transform="scale({CONDITION_SCALE})"
    >
      <LookLayer {scene} />
      {#each scene.nodes as n (n.id)}
        {#if n.kind === 'leaf'}
          <div
            class="box"
            class:yes={n.value === 'TrueV'}
            class:no={n.value === 'FalseV'}
            style:left="{n.x}px"
            style:top="{n.y}px"
            style:width="{n.w}px"
            style:height="{n.h}px"
          >
            {#if n.pre}<div class="pre">{n.pre}</div>{/if}
            {#each n.lines as line, i (i)}<div>{line}</div>{/each}
            {#if n.value !== 'UnknownV'}{@render badge(
                n.value === 'TrueV'
              )}{/if}
          </div>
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
    </div>
  </div>
{/if}

<style>
  .tray {
    border-radius: 6px;
    background: var(--grp);
  }
  :global(.duty-card.now) .tray {
    background: var(--ed);
  }
  .graph {
    position: relative;
    transform-origin: 0 0;
  }
  .graph > :global(svg.look) {
    position: absolute;
    left: 0;
    top: 0;
  }
  .box {
    position: absolute;
    box-sizing: border-box;
    padding: 8px;
    font-size: 13px;
    line-height: 17px;
    white-space: nowrap;
    background: var(--box);
    border: 1px solid var(--boxl);
    border-radius: 7px;
  }
  .one {
    position: relative;
    padding: 6px 9px;
  }
  .yes {
    background: var(--yesbg);
    border-color: var(--yes);
  }
  .no {
    background: var(--nobg);
    border-color: var(--no);
  }
  .pre {
    font-size: 11px;
    line-height: 14px;
    color: var(--emut);
  }
  .badge {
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
  .no .badge {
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
