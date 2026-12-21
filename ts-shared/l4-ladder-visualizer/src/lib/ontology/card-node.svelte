<!--
  A card: a type with its fields or cases, or an actor with what it HAS and its clauses. Its
  size comes from the layout, which measured the same type faces. A click selects it, a
  double click (or a Cmd/Ctrl-click) shows where it is written; on a row, where the row is.
-->
<script lang="ts" module>
  import type { Card } from './ontology-layout.js'

  export type CardNodeData = {
    card: Card
    selected: boolean
    /** The clause selected in it. */
    selectedRow: string | null
    /** A search is on and it does not match. */
    dim: boolean
  }
</script>

<script lang="ts">
  import type { NodeProps, Node } from '@xyflow/svelte'
  import { ontologyActions } from './ontology-context.js'
  import OntologyIcon from './ontology-icon.svelte'
  import TypeText from './type-text.svelte'
  import type { Located, Row } from './ontology-layout.js'

  let { data }: NodeProps<Node<CardNodeData, 'card'>> = $props()
  const actions = ontologyActions()
  const card = $derived(data.card)
  const icon = $derived(
    card.kind === 'actor' ? 'person' : card.badge ? 'enum' : 'type'
  )

  function click(e: MouseEvent, at: Located | null, row?: Row) {
    if (e.metaKey || e.ctrlKey) {
      e.stopPropagation()
      actions.open(at)
      return
    }
    if (row?.kind === 'clause') {
      e.stopPropagation()
      actions.selectRow(card.id, row.key)
    }
  }
  function dblclick(e: MouseEvent, at: Located | null) {
    e.stopPropagation()
    actions.open(at)
  }
</script>

<!-- svelte-ignore a11y_click_events_have_key_events -->
<div
  class="card {card.kind}"
  class:muted={card.muted}
  class:selected={data.selected}
  class:dim={data.dim}
  role="presentation"
  onclick={(e) => {
    if (e.metaKey || e.ctrlKey) actions.open(card.at)
    else actions.select(card.id)
  }}
  ondblclick={(e) => dblclick(e, card.at)}
>
  <div class="head" class:collapsed={card.collapsed}>
    <OntologyIcon name={icon} size={card.kind === 'actor' ? 14 : 13} />
    <span class="title"
      >{card.title}{#if card.params.length}{' '}<span class="kw">OF</span
        >{' '}{card.params.join(', ')}{/if}</span
    >
    {#if card.collapsed}<span class="summary">{card.summary}</span>{/if}
    {#if card.badge}<span class="badge" class:events={card.badge === 'events'}
        >{card.badge}</span
      >{/if}
    {#if card.summary}
      <button
        type="button"
        class="fold"
        aria-expanded={!card.collapsed}
        title={card.collapsed ? 'Expand' : 'Collapse'}
        aria-label="{card.collapsed ? 'Expand' : 'Collapse'} {card.title}"
        onclick={(e) => {
          e.stopPropagation()
          actions.toggle(card.key)
        }}
        ondblclick={(e) => e.stopPropagation()}
      >
        <svg viewBox="0 0 16 16" aria-hidden="true"
          ><path
            d={card.collapsed ? 'M6 3.5 10.5 8 6 12.5' : 'M3.5 6 8 10.5 12.5 6'}
          /></svg
        >
      </button>
    {/if}
  </div>
  {#if !card.collapsed}<div class="body">
      {#each card.rows as r (r.key)}
        <!-- svelte-ignore a11y_click_events_have_key_events -->
        <div
          class="row {r.kind}"
          class:on={data.selectedRow === r.key}
          style:height="{r.h}px"
          role="presentation"
          title={r.kind === 'clause' && r.clauses[0]?.rule
            ? `In ${r.clauses.map((c) => c.rule ?? '').join(', ')}`
            : undefined}
          onclick={(e) => click(e, r.at, r)}
          ondblclick={(e) => dblclick(e, r.at)}
        >
          {#if r.kind === 'field' || r.kind === 'cfield'}
            <span class="name" class:computed={r.computed}>{r.name}</span>
            <span class="ty"><TypeText type={r.type} /></span>
          {:else if r.kind === 'case'}
            <span class="name">{r.name}</span>
          {:else if r.kind === 'synonym'}
            <span class="ty"
              ><span class="kw">IS</span> <TypeText type={r.type} /></span
            >
          {:else if r.kind === 'has'}
            <span class="has">HAS <span class="name">{r.name}</span></span>
            <span class="ty"><TypeText type={r.type} /></span>
          {:else if r.kind === 'clause'}
            <span class="what">
              <b class="pill {r.modal}">{r.modal}</b>
              <span class="name">{r.name}</span>
            </span>
            {#if r.clauses.length > 1}
              <button
                type="button"
                class="count"
                title="Its {r.clauses.length} clauses"
                aria-label="Its {r.clauses.length} clauses"
                onclick={(e) => {
                  e.stopPropagation()
                  actions.listClauses(card.id, r.key)
                }}
                ondblclick={(e) => e.stopPropagation()}
                >×{r.clauses.length}</button
              >
            {:else if r.clauses[0]?.due}
              <span class="due" title="within {r.clauses[0].due}"
                >within {r.clauses[0].due}</span
              >
            {/if}
          {:else if r.kind === 'note'}
            <span class="note">{r.text}</span>
          {/if}
        </div>
      {/each}
    </div>{/if}
</div>

<style>
  .card {
    box-sizing: border-box;
    width: 100%;
    height: 100%;
    display: flex;
    flex-direction: column;
    overflow: hidden;
    background: var(--box);
    border: 1.5px solid var(--boxl);
    border-radius: 7px;
    font-family: var(--ladder-font);
    font-size: 12px;
    line-height: 16px;
    color: var(--eink);
    cursor: default;
    transition: opacity 120ms ease;
  }
  .card.muted {
    border-style: dashed;
    opacity: 0.62;
  }
  .card.selected {
    border-color: var(--eink);
    box-shadow: 0 0 0 1px var(--eink);
  }
  .card.dim {
    opacity: 0.28;
  }
  .head {
    display: flex;
    align-items: center;
    gap: 6px;
    height: 30px;
    flex: none;
    box-sizing: border-box;
    padding: 0 10px;
    border-bottom: 1px solid var(--eline);
    white-space: nowrap;
    color: var(--emut);
  }
  .head.collapsed {
    border-bottom: 0;
  }
  /* What a collapsed card's rows are: 4 fields. */
  .summary {
    flex: none;
    margin-left: 2px;
    font-size: 11px;
    font-weight: 400;
    color: var(--emut);
  }
  /* The chevron that collapses a card, at its heading's right end. */
  .fold {
    flex: none;
    display: grid;
    place-items: center;
    width: 16px;
    height: 16px;
    margin-left: auto;
    margin-right: -3px;
    padding: 0;
    border: 0;
    border-radius: 3px;
    background: none;
    color: var(--emut);
    cursor: pointer;
  }
  .badge + .fold {
    margin-left: 0;
  }
  .fold:hover {
    background: rgba(128, 128, 128, 0.18);
    color: var(--eink);
  }
  .fold:focus-visible {
    outline: 1px solid var(--eink);
    outline-offset: -1px;
  }
  .fold svg {
    width: 12px;
    height: 12px;
    fill: none;
    stroke: currentColor;
    stroke-width: 1.4;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  .actor .head {
    height: 28px;
    color: var(--l4-tok-variable, var(--eink));
  }
  .title {
    overflow: hidden;
    text-overflow: ellipsis;
    font-weight: 600;
    font-size: 12.5px;
    color: var(--l4-tok-identifier, var(--eink));
  }
  /* A type's name, as the code is set: the editor's font, not bold. */
  .card.type .title,
  .synonym .ty {
    font-family: var(--ladder-code-font);
  }
  .card.type .title {
    font-weight: 400;
  }
  .actor .title {
    color: var(--l4-tok-variable, var(--eink));
  }
  .kw {
    color: var(--l4-tok-keyword, var(--eink));
  }
  .badge {
    margin-left: auto;
    flex: none;
    font-size: 9.5px;
    letter-spacing: 0.06em;
    text-transform: uppercase;
    font-weight: 600;
    color: var(--emut);
  }
  .badge.events {
    color: var(--eink);
  }
  .body {
    display: flex;
    flex-direction: column;
    padding: 4px 0;
  }
  .row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex: none;
    box-sizing: border-box;
    margin: 0 4px;
    padding: 0 6px;
    border-radius: 4px;
    white-space: nowrap;
    min-width: 0;
  }
  .row.cfield {
    padding-left: 18px;
  }
  .row.clause {
    cursor: pointer;
  }
  .row.clause:hover {
    background: var(--bar-hover);
  }
  .row.on,
  .row.on:hover {
    background: var(--bar-on);
  }
  .name {
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    color: var(--l4-tok-variable, var(--eink));
  }
  .name.computed {
    font-style: italic;
  }
  .case .name {
    font-weight: 600;
  }
  .ty {
    flex: none;
    font-size: 11px;
  }
  .has {
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    font-size: 11px;
    color: var(--emut);
  }
  .what {
    display: inline-flex;
    align-items: center;
    gap: 7px;
    min-width: 0;
    overflow: hidden;
  }
  .pill {
    flex: none;
    font-size: 9.5px;
    letter-spacing: 0.04em;
    font-weight: 700;
    line-height: 14px;
    padding: 1px 5px;
    border-radius: 4px;
  }
  .pill.MUST {
    color: var(--case);
    background: var(--casebg);
  }
  .pill.MAY {
    color: var(--yes);
    background: var(--yesbg);
  }
  .pill.SHANT {
    color: var(--no);
    background: var(--nobg);
  }
  .pill.DO {
    color: var(--emut);
    background: var(--grp);
  }
  .count {
    flex: none;
    font: inherit;
    font-size: 10.5px;
    font-weight: 600;
    line-height: 15px;
    padding: 0 6px;
    margin: 0;
    color: var(--eink);
    background: transparent;
    border: 1px solid var(--boxl);
    border-radius: 9px;
    cursor: pointer;
  }
  .count:hover {
    background: var(--bar-hover);
  }
  .due {
    max-width: 55%;
    overflow: hidden;
    text-overflow: ellipsis;
    font-size: 11px;
    color: var(--emut);
  }
  .note {
    font-size: 11.5px;
    font-style: italic;
    color: var(--emut);
  }
  @media (prefers-reduced-motion: reduce) {
    .card {
      transition: none;
    }
  }
</style>
