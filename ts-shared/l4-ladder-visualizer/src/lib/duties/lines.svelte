<!-- Text the layout has broken into lines (`duty-text.ts`), each run in its own face. -->
<script lang="ts">
  import type { Snippet } from 'svelte'
  import type { DutyModal } from 'jl4-client-rpc'
  import type { Line } from './duty-text.js'

  interface Props {
    lines: readonly Line[]
    modal?: DutyModal
    /** What stands behind the last line. */
    after?: Snippet
  }
  let { lines, modal, after }: Props = $props()
  const tone = $derived(
    modal === 'MUST'
      ? 'must'
      : modal === 'MAY'
        ? 'may'
        : modal === 'MUST NOT'
          ? 'mustnot'
          : ''
  )
</script>

{#each lines as line, i (i)}<span class="line"
    >{#each line as p, j (j)}{j ? ' ' : ''}<span
        class="{p.as} {p.as === 'modal' ? tone : ''}">{p.text}</span
      >{/each}{#if i === lines.length - 1}{@render after?.()}{/if}</span
  >{/each}

<style>
  .line {
    display: block;
    white-space: pre;
  }
  .name {
    font-size: 13px;
    font-weight: 600;
  }
  .text {
    font-size: 13px;
  }
  .row {
    font-size: 12px;
  }
  .case {
    font-size: 12px;
    font-weight: 600;
  }
  .key {
    font-size: 11px;
    font-weight: 700;
  }
  .code {
    font-family: var(--ladder-code-font);
    font-size: 12px;
    color: var(--l4-tok-variable, var(--case-ink));
  }
  .modal {
    padding: 1px 6px;
    font-size: 11px;
    font-weight: 700;
    border-radius: 4px;
    color: var(--emut);
    background: var(--grp);
  }
  .must {
    color: var(--case-ink);
    background: var(--casebg);
  }
  .may {
    color: var(--yes-ink);
    background: var(--yesbg);
  }
  .mustnot {
    color: var(--no-ink);
    background: var(--nobg);
  }
  /* on a card that is filled in its colour, the modal stands out as a hole in it */
  :global(.duty-card.now) .modal {
    background: var(--ed);
  }
</style>
