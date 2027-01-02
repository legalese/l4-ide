<!-- Holds a popover at a box of the tree, at its own size at every zoom: under the box, or over
     it where there is no room, and never outside the view. Inside the flow, whose viewport it
     follows. -->
<script lang="ts">
  import { useViewport } from '@xyflow/svelte'
  import type { Snippet } from 'svelte'

  interface Props {
    box: {
      readonly x: number
      readonly y: number
      readonly w: number
      readonly h: number
    }
    /** The view it stays in. */
    width: number
    height: number
    children: Snippet
  }
  let { box, width, height, children }: Props = $props()

  const GAP = 10
  const EDGE = 8
  const view = useViewport()
  let w = $state(0)
  let h = $state(0)

  const place = $derived.by(() => {
    const { x, y, zoom } = view.current
    const under = y + (box.y + box.h) * zoom + GAP
    const over = y + box.y * zoom - GAP - h
    const keep = (v: number, size: number, all: number) =>
      Math.max(EDGE, Math.min(v, all - size - EDGE))
    return {
      left: keep(x + (box.x + box.w / 2) * zoom - w / 2, w, width),
      top: keep(
        under + h > height - EDGE && over > EDGE ? over : under,
        h,
        height
      ),
    }
  })
</script>

<div
  class="at nopan nowheel"
  bind:offsetWidth={w}
  bind:offsetHeight={h}
  style:left="{place.left}px"
  style:top="{place.top}px"
  style:visibility={w ? undefined : 'hidden'}
>
  {@render children()}
</div>

<style>
  .at {
    position: absolute;
    z-index: 10;
  }
</style>
