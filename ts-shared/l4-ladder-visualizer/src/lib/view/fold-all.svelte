<!-- The button in a graph's bar (see `pane.css`) that folds every call drawn open to one box,
     or opens them all again. -->
<script lang="ts">
  interface Props {
    /** Some are folded: the button opens them. */
    folded: boolean
    ontoggle: () => void
  }
  let { folded, ontoggle }: Props = $props()
  const label = $derived(folded ? 'Expand all' : 'Collapse all')
</script>

<button
  type="button"
  class="l4-bar-icon"
  title={label}
  aria-label={label}
  onclick={ontoggle}
>
  <svg viewBox="0 0 16 16" aria-hidden="true"
    ><path d="M5.5 2.5h7a1 1 0 0 1 1 1v7" /><rect
      x="2.5"
      y="5.5"
      width="8"
      height="8"
      rx="1"
    /><path d={folded ? 'M4.5 9.5h4M6.5 7.5v4' : 'M4.5 9.5h4'} /></svg
  >
</button>
