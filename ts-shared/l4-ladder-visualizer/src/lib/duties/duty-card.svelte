<!--
  A duty: who MUST, MAY or MUST NOT do what, PROVIDED what, and WITHIN when.
-->
<script lang="ts" module>
  /** What has become of a duty: owed, done, missed, or let go. */
  export type Tone = 'now' | 'done' | 'missed' | 'lapsed'

  export interface When {
    readonly text: string
    readonly sign: 'yes' | 'no' | 'due'
    /** It was done then, rather than due. */
    readonly at: boolean
  }
</script>

<script lang="ts">
  import type { Measure } from '../view/look.js'
  import type { CardText } from './duty-text.js'
  import Condition from './condition.svelte'
  import Lines from './lines.svelte'
  import Sign from './sign.svelte'

  interface Props {
    card: CardText
    tone?: Tone
    when?: When
    tests?: ReadonlyMap<number, boolean>
    /** The reader decided it: it has no time, so a mark says what became of it. */
    decided?: boolean
    measure: Measure
  }
  let { card, tone, when, tests, decided, measure }: Props = $props()
</script>

{#snippet moment(w: When)}
  <span class="when {w.sign}"><Sign as={w.sign} /> {w.text}</span>
{/snippet}

<div
  class="duty-card {tone ?? ''}"
  role="group"
  aria-label={card.label}
  style:width="{card.w}px"
  style:min-height="{card.h}px"
>
  {#if decided}
    <span class="badge"><Sign as={tone === 'done' ? 'yes' : 'no'} /></span>
  {/if}
  <div class="head">
    <Lines lines={card.who} modal={card.modal} />
    <Lines lines={card.what} />
  </div>
  {#if card.provided}
    <div class="key">PROVIDED</div>
    {#if card.provided.as === 'text'}
      <div class="row"><Lines lines={card.provided.lines} /></div>
    {:else}
      <div class="drawn">
        <Condition condition={card.provided} {tests} {measure} />
      </div>
    {/if}
  {/if}
  <div class="space"></div>
  {#if card.timed}
    {#if when?.at}
      <div class="key">AT</div>
      <div class="row">{@render moment(when)}</div>
    {:else if card.within.length}
      <div class="key">WITHIN</div>
      <div class="row">
        {#if when && !card.below}
          <Lines lines={card.within}>
            {#snippet after()}
              <span class="behind">{@render moment(when)}</span>
            {/snippet}
          </Lines>
        {:else}
          <Lines lines={card.within} />
          {#if when}{@render moment(when)}{/if}
        {/if}
      </div>
    {/if}
  {/if}
</div>

<style>
  .duty-card {
    position: relative;
    box-sizing: border-box;
    display: flex;
    flex-direction: column;
    height: 100%;
    padding: 8px 12px 9px;
    color: var(--eink);
    background: var(--box);
    border: 1px solid var(--boxl);
    border-radius: 8px;
  }
  .now {
    background: var(--casebg);
    border-color: var(--case);
    box-shadow: inset 0 0 0 1px var(--case);
  }
  .done {
    border-color: var(--yes);
    box-shadow: inset 0 0 0 1px var(--yes);
  }
  .missed {
    border-color: var(--no);
    box-shadow: inset 0 0 0 1px var(--no);
  }
  /* as on a box of the decision graph */
  .badge {
    position: absolute;
    right: 8px;
    top: -9px;
    display: grid;
    place-items: center;
    width: 18px;
    height: 18px;
    border-radius: 50%;
    color: var(--oncase);
    background: var(--boxl);
  }
  .done .badge {
    background: var(--yes);
  }
  .missed .badge {
    background: var(--no);
  }
  .head {
    line-height: 18px;
  }
  .key {
    padding-top: 6px;
    font-size: 11px;
    font-weight: 700;
    line-height: 16px;
    color: var(--emut);
  }
  .drawn {
    margin: 5px 0 4px;
  }
  .row {
    line-height: 17px;
  }
  .space {
    flex: 1;
  }
  .behind {
    display: inline-block;
    margin-left: 10px;
  }
  .when {
    display: block;
    font-size: 12px;
    font-weight: 600;
    white-space: pre;
    color: var(--emut);
  }
  .now .when.due {
    color: var(--case-ink);
  }
  .when.yes {
    color: var(--yes-ink);
  }
  .when.no {
    color: var(--no-ink);
  }
</style>
