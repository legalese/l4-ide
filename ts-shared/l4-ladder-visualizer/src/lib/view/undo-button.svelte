<!-- Takes the last answer back: in the bar of the decision graph and of the duty tree. -->
<script lang="ts">
  let { disabled, onundo }: { disabled: boolean; onundo: () => void } = $props()
</script>

<button
  type="button"
  class="l4-bar-icon"
  {disabled}
  onclick={onundo}
  title="Undo (⌘Z / Ctrl+Z)"
  aria-label="Undo"
>
  <svg viewBox="0 0 16 16" aria-hidden="true"
    ><path d="M5.5 3.5 3 6l2.5 2.5" /><path
      d="M3.5 6H10a3 3 0 0 1 0 6H7.5"
    /></svg
  >
</button>
