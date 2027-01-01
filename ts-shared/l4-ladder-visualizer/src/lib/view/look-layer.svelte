<!--
  Everything behind the boxes, as one SVG in the ladder's own coordinates: the group panels
  and their headings, the wires (green where the current reaches), "and", the fixed results,
  the NOT circles, and the circle at the end that says the verdict.
-->
<script lang="ts">
  import { tokenize, type L4Piece } from '@repo/l4-highlight'
  import type { LookScene } from './look.js'
  import { ladderActions } from './ladder-context.js'

  let { scene, declined }: { scene: LookScene; declined?: string } = $props()
  const lamp = $derived(scene.lamp)
  const actions = ladderActions()

  /** A call's name, as the editor colours it. */
  const pieces = (text: string): L4Piece[] => tokenize(text)
</script>

<svg
  class="look"
  width={scene.width}
  height={scene.height}
  viewBox="0 0 {scene.width} {scene.height}"
  aria-hidden="true"
>
  {#each scene.panels as p, i (i)}
    <rect
      class="grp {p.kind}"
      class:call={p.call}
      class:moot={p.moot}
      x={p.x}
      y={p.y}
      width={p.w}
      height={p.h}
      rx="10"
    />
    {#if p.call}
      <!-- svelte-ignore a11y_click_events_have_key_events -->
      <g class="calltab" role="presentation" onclick={() => actions.fold(p.id)}>
        <title>Fold to one box</title>
        <rect class="hit" x={p.x} y={p.y} width={p.w} height={22} />
        <text class="code" x={p.x + 10} y={p.y + 16}
          >{#each pieces(p.tab) as t, j (j)}<tspan class="tok {t.type ?? ''}"
              >{t.text}</tspan
            >{/each}</text
        >
        {#if p.foldX !== undefined}
          <g class="mark" transform="translate({p.foldX} {p.y + 12})">
            <circle r="6" />
            <path d="M-3 0h6" />
          </g>
        {/if}
      </g>
      {#if p.openX !== undefined}
        <!-- svelte-ignore a11y_click_events_have_key_events -->
        <g
          class="opentab"
          role="presentation"
          transform="translate({p.openX} {p.y + 12})"
          onclick={() => actions.open(p.id)}
        >
          <title>Open in its own tab</title>
          <rect class="hit" x="-9" y="-9" width="18" height="18" />
          <path d="M0 -5h5v5M5 -5l-6 6M-1 -3.5h-4v8.5h8.5v-4" />
        </g>
      {/if}
    {:else}
      <text
        class="tab"
        x={p.x + (p.kind === 'con' ? 12 : 10)}
        y={p.y + (p.kind === 'con' ? 17 : 16)}
        >{p.tab}{#if p.subj}{' '}<tspan class="subj">{p.subj}</tspan>{/if}</text
      >
    {/if}
  {/each}
  {#each scene.wires as w, i (i)}
    <path class="w" class:on={w.on} class:off={w.off} d={w.d} />
  {/each}
  {#each scene.pills as p, i (i)}
    <g class="pill {p.tone}">
      <rect x={p.x} y={p.y} width={p.w} height={p.h} rx="13" />
      <text
        x={p.x + (p.tone === 'yes' || p.tone === 'no' ? 14 : 13)}
        y={p.y + 17}>{p.text}</text
      >
    </g>
  {/each}
  {#each scene.texts as t, i (i)}
    <text class={t.cls} x={t.x} y={t.y}>{t.text}</text>
  {/each}
  {#each scene.inverters as v, i (i)}
    <circle class="inv" cx={v.x} cy={v.y} r="4" />
  {/each}
  {#if !scene.small}
    <circle class="src" cx={scene.source.x} cy={scene.source.y} r="5" />
  {/if}
  {#if lamp.r}<g class="lamp {lamp.tone}">
      {#if declined}<title>{declined}</title>{/if}
      <circle cx={lamp.x} cy={lamp.y} r={lamp.r} />
      {#if scene.small}
        <!-- the dot itself says it -->
      {:else if lamp.tone === 'yes'}
        <path d="M{lamp.x - 5} {lamp.y}l3.5 3.5 6.5-7" />
      {:else if lamp.tone === 'no'}
        <path
          d="M{lamp.x - 4.5} {lamp.y - 4.5}l9 9M{lamp.x + 4.5} {lamp.y -
            4.5}l-9 9"
        />
      {:else}
        <path d="M{lamp.x - 4} {lamp.y}h8" />
      {/if}
      {#if lamp.label}
        <text class="lampt" x={lamp.x} y={lamp.y + lamp.r + 15}
          >{lamp.label}</text
        >
      {/if}
      {#if lamp.detail}
        <text class="lampd" x={lamp.x} y={lamp.y + lamp.r + 29}
          >{lamp.detail}</text
        >
      {/if}
    </g>{/if}
</svg>

<style>
  .look {
    display: block;
    overflow: visible;
    font-family: var(--ladder-font);
  }
  text {
    font-size: 13px;
    fill: var(--eink);
  }
  .tab {
    font-size: 11px;
    font-weight: 600;
    fill: var(--emut);
  }
  .subj {
    font-size: 12px;
    font-weight: 600;
    fill: var(--eink);
  }
  .op,
  .inert {
    font-size: 11px;
    fill: var(--emut);
    text-anchor: middle;
  }
  .note {
    font-size: 11px;
    font-style: italic;
    fill: var(--emut);
  }
  .missnote {
    font-size: 11px;
    fill: var(--no);
  }
  .grp {
    fill: var(--grp);
    stroke: var(--eline);
  }
  .grp.con {
    fill: var(--casebg);
    stroke: var(--case);
    stroke-opacity: 0.45;
  }
  .grp.frame {
    fill: none;
    stroke: var(--case);
    stroke-dasharray: 5 4;
  }
  .grp.frame.call {
    stroke: var(--boxl);
    stroke-opacity: 0.6;
    stroke-dasharray: 6 3;
  }
  .grp.moot {
    opacity: 0.5;
  }
  /* A call's name is code: the editor's font, and its colours for L4. */
  .calltab {
    pointer-events: all;
    cursor: pointer;
  }
  .calltab .hit {
    fill: transparent;
  }
  .code {
    font-family: var(--ladder-code-font);
    font-size: 12px;
    fill: var(--eink);
    white-space: pre;
  }
  .tok.keyword,
  .tok.directive {
    fill: var(--l4-tok-keyword, var(--eink));
  }
  .tok.variable,
  .tok.identifier {
    fill: var(--l4-tok-variable, var(--eink));
  }
  .tok.string {
    fill: var(--l4-tok-string, var(--eink));
  }
  .tok.number {
    fill: var(--l4-tok-number, var(--eink));
  }
  .tok.operator {
    fill: var(--l4-tok-operator, var(--eink));
  }
  .tok.comment {
    fill: var(--l4-tok-comment, var(--emut));
  }
  .mark circle {
    fill: var(--ed);
    stroke: var(--boxl);
    stroke-width: 1.2;
  }
  .mark path {
    stroke: var(--eink);
    stroke-width: 1.4;
    stroke-linecap: round;
  }
  .calltab:hover .mark circle {
    stroke: var(--eink);
  }
  .opentab {
    pointer-events: all;
    cursor: pointer;
  }
  .opentab .hit {
    fill: transparent;
  }
  .opentab path {
    fill: none;
    stroke: var(--emut);
    stroke-width: 1.4;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  .opentab:hover path {
    stroke: var(--eink);
  }
  .w {
    fill: none;
    stroke: var(--wire);
    stroke-width: 2;
    stroke-linecap: round;
  }
  .w.on {
    stroke: var(--on);
    stroke-width: 3.5;
  }
  .w.off {
    stroke-dasharray: 2 5;
    opacity: 0.7;
  }
  .pill rect {
    fill: var(--ed);
    stroke: var(--case);
    stroke-width: 1.5;
  }
  .pill text {
    font-size: 12px;
    font-weight: 600;
    fill: var(--case);
  }
  .pill.yes rect {
    fill: var(--yesbg);
    stroke: var(--yes);
  }
  .pill.yes text {
    fill: var(--yes);
  }
  .pill.no rect {
    fill: var(--nobg);
    stroke: var(--no);
  }
  .pill.no text {
    fill: var(--no);
  }
  .pill.miss rect {
    fill: none;
    stroke: var(--no);
    stroke-dasharray: 4 3;
  }
  .pill.miss text {
    fill: var(--no);
  }
  .inv {
    fill: var(--ed);
    stroke: var(--eink);
    stroke-width: 1.5;
  }
  .src {
    fill: var(--on);
  }
  .lamp circle {
    fill: var(--box);
    stroke: var(--boxl);
    stroke-width: 2;
  }
  .lamp.yes circle {
    fill: var(--yes);
    stroke: var(--yes);
  }
  .lamp.no circle {
    fill: var(--no);
    stroke: var(--no);
  }
  .lamp path {
    fill: none;
    stroke: var(--oncase);
    stroke-width: 2.4;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  .lamp.unk path {
    stroke: var(--emut);
  }
  .lampt {
    font-size: 11px;
    font-weight: 600;
    fill: var(--emut);
    text-anchor: middle;
  }
  .lamp.yes .lampt {
    fill: var(--yes);
  }
  .lamp.no .lampt {
    fill: var(--no);
  }
  .lampd {
    font-size: 11px;
    fill: var(--emut);
    text-anchor: middle;
  }
</style>
