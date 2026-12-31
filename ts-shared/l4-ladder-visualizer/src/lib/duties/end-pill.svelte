<!-- How a contract ends: FULFILLED, or BREACH with whom it is BY and BECAUSE of what. -->
<script lang="ts">
  import type { EndText } from './duty-text.js'
  import Lines from './lines.svelte'
  import Sign from './sign.svelte'

  let { text, reached = false }: { text: EndText; reached?: boolean } = $props()
</script>

<div
  class="end {text.as}"
  class:reached
  class:tall={text.h > 28}
  style:width="{text.w}px"
  style:min-height="{text.h}px"
>
  <div class="head">
    <Sign as={text.as === 'fulfilled' ? 'yes' : 'no'} />
    <div><Lines lines={text.head} /></div>
  </div>
  {#if text.because.length}
    <div class="because"><Lines lines={text.because} /></div>
  {/if}
</div>

<style>
  .end {
    box-sizing: border-box;
    padding: 4px 12px;
    border: 1px solid var(--yes);
    border-radius: 14px;
    color: var(--yes-ink);
    background: var(--yesbg);
  }
  .breach {
    border-color: var(--no);
    color: var(--no-ink);
    background: var(--nobg);
  }
  .tall {
    border-radius: 10px;
  }
  /* where the contract came to: filled, as the badge of a duty that was decided */
  .reached {
    color: var(--oncase);
    background: var(--yes-ink);
    border-color: var(--yes-ink);
  }
  .breach.reached {
    background: var(--no-ink);
    border-color: var(--no-ink);
  }
  .head {
    display: flex;
    gap: 6px;
    line-height: 18px;
  }
  .head > :global(.sign) {
    margin-top: 3px;
  }
  .because {
    line-height: 16px;
  }
</style>
