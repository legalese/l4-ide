<!--
  Everything the ladder draws that is not a box: rails, rungs and fan curves, NOT frames and
  bubbles, the lamps of a rule with two outcomes, and the free text (group headings,
  connectives, notes). One SVG in scene coordinates, behind the boxes.
-->
<script lang="ts">
  import type { WireLayer } from './scene-to-flow.js'
  import { ladderActions } from './ladder-context.js'

  let {
    layer,
    width,
    height,
  }: { layer: WireLayer; width: number; height: number } = $props()
  const actions = ladderActions()

  const DEPENDS = 'depends on '
  // Inert text sits on its baseline; a label of a box is centred on its line (as ladder-svg).
  const inertTags = new Set([
    'otiose',
    'heading',
    'note',
    'connective',
    'typically',
    'assumed',
  ])
  const dy = (tag: string) => (inertTags.has(tag) ? 0 : 5)
</script>

<svg
  class="lad-layer"
  {width}
  {height}
  viewBox="0 0 {width} {height}"
  aria-hidden="true"
>
  {#each layer.frames as f, i (i)}
    <rect class="frame" x={f.x} y={f.y} width={f.w} height={f.h} rx="10" />
    <text class="frame-label" x={f.x + 11} y={f.y + 15}>{f.label}</text>
  {/each}
  {#each layer.paths as w, i (i)}
    <path class={w.cls} d={w.d} />
  {/each}
  {#each layer.glyphs as g, i (i)}
    {#if g.kind === 'inverter'}
      <circle
        class="inverter"
        class:true={g.value === 'TrueV'}
        class:false={g.value === 'FalseV'}
        cx={g.x}
        cy={g.y}
        r="5"
      />
    {:else}
      <circle
        class="dot"
        cx={g.x}
        cy={g.y}
        r={g.kind === 'terminal' ? 3.5 : 3}
      />
    {/if}
  {/each}
  {#each layer.coils as c, i (i)}
    <circle class="coil {c.role}" class:lit={c.lit} cx={c.x} cy={c.y} r="9" />
    <text class="coil-label {c.role}" class:lit={c.lit} x={c.x + 16} y={c.y + 4}
      >{c.label}</text
    >
  {/each}
  {#each layer.texts as t, i (i)}
    {#if t.act}
      <!-- svelte-ignore a11y_click_events_have_key_events -->
      <text
        class="txt tag-{t.tag} clickable"
        x={t.x}
        y={t.y + dy(t.tag)}
        text-anchor={t.anchor}
        font-size={t.size}
        role="button"
        tabindex="-1"
        onclick={() => t.act && actions.toggleFold(t.act.id)}
        >{#if t.tag === 'heading' && t.text.startsWith(DEPENDS)}{DEPENDS}<tspan
            class="subject">{t.text.slice(DEPENDS.length)}</tspan
          >{:else}{t.text}{/if}</text
      >
    {:else}
      <text
        class="txt tag-{t.tag}"
        x={t.x}
        y={t.y + dy(t.tag)}
        text-anchor={t.anchor}
        font-size={t.size}>{t.text}</text
      >
    {/if}
  {/each}
</svg>

<style>
  .lad-layer {
    position: absolute;
    left: 0;
    top: 0;
    overflow: visible;
    pointer-events: none;
    animation: lad-fade 320ms ease;
  }
  @media (prefers-reduced-motion: reduce) {
    .lad-layer {
      animation: none;
    }
  }
  @keyframes lad-fade {
    from {
      opacity: 0.25;
    }
    to {
      opacity: 1;
    }
  }
  path {
    fill: none;
    stroke: var(--ladder-wire-open);
    stroke-width: 1.5;
  }
  .rail {
    stroke: var(--ladder-rail);
  }
  .flow-streamer {
    stroke: var(--ladder-wire-streamer);
  }
  .flow-closed {
    stroke: var(--ladder-live);
    stroke-width: 2.5;
  }
  .flow-closed.made {
    stroke: var(--ladder-made);
  }
  .unfed {
    stroke: var(--ladder-wire-open);
    stroke-width: 1.5;
  }
  .state-eliminable {
    stroke-dasharray: 5 4;
  }
  .frame {
    fill: none;
    stroke: var(--ladder-frame);
    stroke-width: 1.2;
    stroke-dasharray: 2 4;
  }
  .frame-label {
    font-family: var(--ladder-font);
    font-size: 11px;
    font-style: italic;
    fill: var(--ladder-muted);
  }
  .dot {
    fill: var(--ladder-rail);
  }
  .inverter {
    fill: var(--ladder-bg);
    stroke: var(--ladder-rail);
    stroke-width: 1.5;
  }
  .inverter.true {
    fill: var(--ladder-live-fill);
    stroke: var(--ladder-live);
  }
  .inverter.false {
    fill: var(--ladder-dead-fill);
    stroke: var(--ladder-dead);
  }
  .coil {
    fill: var(--ladder-bg);
    stroke: var(--ladder-wire-open);
    stroke-width: 1.4;
  }
  .coil.green.lit {
    fill: var(--ladder-live);
    stroke: var(--ladder-live);
    stroke-width: 2.6;
  }
  .coil.red.lit {
    fill: var(--ladder-dead);
    stroke: var(--ladder-dead);
    stroke-width: 2.6;
  }
  .coil-label {
    font-family: var(--ladder-font);
    font-size: 12px;
    font-style: italic;
    fill: var(--ladder-muted);
  }
  .coil-label.lit {
    font-style: normal;
    font-weight: 700;
  }
  .coil-label.green.lit {
    fill: var(--ladder-live);
  }
  .coil-label.red.lit {
    fill: var(--ladder-dead);
  }
  .txt {
    font-family: var(--ladder-font);
    fill: var(--ladder-muted);
  }
  .tag-heading,
  .tag-connective,
  .tag-note,
  .tag-otiose,
  .tag-typically,
  .tag-assumed {
    font-style: italic;
  }
  .tag-typically {
    fill: var(--ladder-typically);
  }
  .tag-assumed {
    fill: var(--ladder-assumed);
  }
  .tag-seam,
  .tag-title {
    font-weight: 700;
    fill: var(--ladder-ink);
  }
  .tag-plain {
    fill: var(--ladder-ink);
  }
  .subject {
    font-style: normal;
    font-weight: 600;
    fill: var(--ladder-ink);
  }
  .clickable {
    pointer-events: auto;
    cursor: pointer;
  }
</style>
