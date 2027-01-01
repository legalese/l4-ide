<!--
  What a case of an IF or a BRANCH goes by: its condition as the decision graph draws it, with
  what is known of its boxes. Once the case is taken or not, what is left open no longer matters.
-->
<script lang="ts">
  import type { Measure } from '../view/look.js'
  import Boxes, { type Asking } from './boxes.svelte'
  import { valuesOf, type Boxes as Known, type Guard } from './cases.js'
  import { sceneOf } from './duty-text.js'

  interface Props {
    guard: Guard
    boxes: Known
    /** The contract came to it. */
    lit: boolean
    /** Which case is taken is known. */
    done: boolean
    measure: Measure
    ask?: Asking
  }
  let { guard, boxes, lit, done, measure, ask }: Props = $props()

  const scene = $derived.by(() => {
    const values = valuesOf(guard, boxes)
    const open = !done && values.get(guard.fn.body.id) === 'UnknownV'
    const moot = new Set(
      open
        ? []
        : [...values].filter(([, v]) => v === 'UnknownV').map(([i]) => i)
    )
    return sceneOf(guard.fn, values, { lit, bare: true }, measure, moot)
  })
</script>

<Boxes {scene} {ask} />
