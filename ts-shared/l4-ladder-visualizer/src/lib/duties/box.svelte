<!--
  A box of a condition, as on the decision graph: once it is known whether it holds, it says so.
  With `ask` a click on it asks.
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
  import type { Snippet } from 'svelte'
  import type { UBoolValue } from '@repo/ladder-core'
  import Sign from './sign.svelte'

  interface Props {
    id: NodeId
    at: {
      readonly x: number
      readonly y: number
      readonly w: number
      readonly h: number
    }
    label: string
    value: UBoolValue
    /** It no longer matters. */
    moot?: boolean
    /** The contract waits for it. */
    now?: boolean
    ask?: Asking
    children: Snippet
  }
  let { id, at, label, value, moot, now, ask, children }: Props = $props()

  const name = $derived(ask?.name(id))
  const said = $derived(
    value === 'TrueV' ? 'yes' : value === 'FalseV' ? 'no' : 'not answered'
  )
</script>

<svelte:element
  this={ask ? 'button' : 'div'}
  type={ask ? 'button' : undefined}
  role={ask ? undefined : 'presentation'}
  class="box"
  class:yes={value === 'TrueV'}
  class:no={value === 'FalseV'}
  class:moot
  class:now
  style:left="{at.x}px"
  style:top="{at.y}px"
  style:width="{at.w}px"
  style:height="{at.h}px"
  aria-label={ask ? `${label}, ${said}` : undefined}
  aria-expanded={ask ? ask.open === name : undefined}
  data-box={name}
  onclick={ask ? () => ask.onask(name!) : undefined}
>
  {@render children()}
  {#if value !== 'UnknownV'}<span class="badge"
      ><Sign as={value === 'TrueV' ? 'yes' : 'no'} /></span
    >{/if}
</svelte:element>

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
  .now {
    background: var(--casebg);
    border-color: var(--case);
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
  .no > .badge {
    background: var(--no);
  }
  .badge :global(.sign) {
    width: 10px;
    height: 10px;
  }
</style>
