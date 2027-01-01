<!--
  An IF, or a WHEN of a CONSIDER, as a node of the tree: a box that holds or does not, or, when
  there is more to its condition, the condition as the decision graph draws it. Once the case is
  taken or not, what is left open in it no longer matters.
-->
<script lang="ts">
  import type { NodeId } from '@repo/ladder-core'
  import type { Measure } from '../view/look.js'
  import Box, { type Asking } from './box.svelte'
  import Boxes from './boxes.svelte'
  import { valuesOf, type Boxes as Known, type Guard } from './cases.js'
  import { sceneOf, type TestText } from './duty-text.js'
  import Lines from './lines.svelte'

  interface Props {
    test: TestText
    guard: Guard | null
    boxes: Known
    /** The contract came to it. */
    lit: boolean
    /** The contract waits for it. */
    now: boolean
    /** Which case is taken is known. */
    done: boolean
    measure: Measure
    ask?: Asking
  }
  let { test, guard, boxes, lit, now, done, measure, ask }: Props = $props()

  const body = $derived(guard?.fn.body.id ?? -1)
  const values = $derived(guard ? valuesOf(guard, boxes) : undefined)
  const value = $derived(values?.get(body) ?? 'UnknownV')
  const scene = $derived.by(() => {
    if (!test.scene || !guard || !values) return undefined
    const moot = new Set<NodeId>()
    if (lit && (done || value !== 'UnknownV'))
      for (const [id, v] of values) if (v === 'UnknownV') moot.add(id)
    return sceneOf(guard.fn, values, lit, measure, moot)
  })
</script>

{#if scene}
  <div class="test" class:now>
    <div class="head"><Lines lines={test.lines} /></div>
    <div class="drawn" style:top="{test.under}px"><Boxes {scene} {ask} /></div>
  </div>
{:else}
  <Box
    id={body}
    at={{ x: 0, y: 0, w: test.w, h: test.h }}
    label={test.lines.map((l) => l.map((p) => p.text).join(' ')).join(' ')}
    {value}
    {now}
    ask={guard ? ask : undefined}
  >
    <Lines lines={test.lines} />
  </Box>
{/if}

<style>
  .test {
    position: relative;
    height: 100%;
    box-sizing: border-box;
    background: var(--grp);
    border-radius: 8px;
    box-shadow: inset 0 0 0 1px var(--boxl);
  }
  .now {
    background: var(--casebg);
    box-shadow: inset 0 0 0 1.5px var(--case);
  }
  .head {
    padding: 8px 10px 0;
    line-height: 17px;
  }
  .drawn {
    position: absolute;
    left: 0;
  }
  .drawn > :global(svg.look) {
    position: absolute;
    left: 0;
    top: 0;
  }
</style>
