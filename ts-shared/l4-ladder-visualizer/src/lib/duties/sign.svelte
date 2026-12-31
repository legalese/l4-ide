<!-- ✓ done, ✕ missed, ◇ due, and a loop for a rule that starts again. -->
<script lang="ts">
  let { as }: { as: 'yes' | 'no' | 'due' | 'again' } = $props()
</script>

<svg class="sign" viewBox="0 0 12 12" aria-hidden="true">
  {#if as === 'yes'}
    <path d="M2 6.5l2.6 2.6L10 3.5" />
  {:else if as === 'no'}
    <path d="M2.5 2.5l7 7M9.5 2.5l-7 7" />
  {:else if as === 'due'}
    <path d="M6 1.5L10.5 6L6 10.5L1.5 6Z" stroke-width="1.6" />
  {:else}
    <path d="M1.8 6a4.2 4.2 0 1 0 1.5-3.2M1.8 1v2.3h2.4" stroke-width="1.5" />
  {/if}
</svg>

<style>
  .sign {
    display: inline-block;
    width: 12px;
    height: 12px;
    flex: none;
    vertical-align: -1px;
    fill: none;
    stroke: currentColor;
    stroke-width: 2;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
</style>
