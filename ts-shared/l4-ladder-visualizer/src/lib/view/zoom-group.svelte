<!-- The zoom group at the end of a graph's bar (see `pane.css`): Zoom out, Fit, Zoom in. The
     decision graph and the ontology both draw it, so it reads the same in both. -->
<script lang="ts">
  interface Props {
    onzoomout: () => void
    onfit: () => void
    onzoomin: () => void
  }
  let { onzoomout, onfit, onzoomin }: Props = $props()
</script>

<button
  type="button"
  class="l4-bar-icon"
  title="Zoom out"
  aria-label="Zoom out"
  onclick={onzoomout}
>
  <svg viewBox="0 0 16 16" aria-hidden="true"
    ><circle cx="7" cy="7" r="4.5" /><path
      d="M10.3 10.3 13.5 13.5M5 7h4"
    /></svg
  >
</button>
<button
  type="button"
  class="l4-bar-icon"
  title="Fit the whole graph"
  aria-label="Fit"
  onclick={onfit}
>
  <svg viewBox="0 0 16 16" aria-hidden="true"
    ><path d="M2.5 6V2.5H6M10 2.5h3.5V6M13.5 10v3.5H10M6 13.5H2.5V10" /></svg
  >
</button>
<button
  type="button"
  class="l4-bar-icon"
  title="Zoom in"
  aria-label="Zoom in"
  onclick={onzoomin}
>
  <svg viewBox="0 0 16 16" aria-hidden="true"
    ><circle cx="7" cy="7" r="4.5" /><path
      d="M10.3 10.3 13.5 13.5M5 7h4M7 5v4"
    /></svg
  >
</button>
