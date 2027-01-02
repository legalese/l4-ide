<!--
  A duty's PROVIDED on its card, drawn as the decision graph draws a rule (`look`), in L4's own
  words and a little smaller. Once it has been put to an event, its boxes say what they came to.
-->
<script lang="ts">
  import type { Measure } from '../view/look.js'
  import Boxes from './boxes.svelte'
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

{#if c.as === 'box'}
  <div class="one" class:yes={one === true} class:no={one === false}>
    <Lines lines={c.lines} />
    {#if one !== undefined}<span class="badge"
        ><Sign as={one ? 'yes' : 'no'} /></span
      >{/if}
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
      <Boxes {scene} />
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
  .one {
    position: relative;
    box-sizing: border-box;
    padding: 6px 9px;
    font-size: 13px;
    line-height: 17px;
    white-space: nowrap;
    background: var(--box);
    border: 1px solid var(--boxl);
    border-radius: 7px;
  }
  .yes {
    background: var(--yesbg);
    border-color: var(--yes);
  }
  .no {
    background: var(--nobg);
    border-color: var(--no);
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
</style>
