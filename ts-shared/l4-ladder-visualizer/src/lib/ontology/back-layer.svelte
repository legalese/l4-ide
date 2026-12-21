<!--
  Everything behind the cards, in the graph's own coordinates: the actor frames, the frames
  round each imported file and library, and the edges. An edge of the selected card, and the
  edge from a selected clause to its event, are drawn strong.
-->
<script lang="ts">
  import type { Edge, OntologyScene } from './ontology-layout.js'
  import { ontologyActions } from './ontology-context.js'
  import OntologyIcon from './ontology-icon.svelte'

  interface Props {
    scene: OntologyScene
    /** The selected card, whose edges are drawn strong. */
    selected: string | null
    /** The selected clause's edge to its event. */
    extra: Edge | undefined
  }
  let { scene, selected, extra }: Props = $props()
  const actions = ontologyActions()

  const strong = (e: Edge) =>
    selected !== null &&
    (e.from.card === selected ||
      e.to.card === selected ||
      e.fromFrame === selected)
  const quiet = $derived(scene.edges.filter((e) => !strong(e)))
  const loud = $derived([
    ...scene.edges.filter(strong),
    ...(extra ? [extra] : []),
  ])

  /** The arrow's head at its tip. */
  const head = (e: Edge) => {
    const { x, y, dir } = e.tip
    const b = dir === 'r' ? x - 6 : x + 6
    return `M ${b} ${y - 3.5} L ${x} ${y} L ${b} ${y + 3.5} Z`
  }
</script>

<div class="back" style:width="{scene.width}px" style:height="{scene.height}px">
  {#each scene.frames as f (f.id)}
    <div
      class="frame {f.kind}"
      style:left="{f.x}px"
      style:top="{f.y}px"
      style:width="{f.w}px"
      style:height="{f.h}px"
    ></div>
    <!-- svelte-ignore a11y_click_events_have_key_events -->
    <div
      class="heading {f.kind}"
      class:selected={selected === f.id}
      style:left="{f.x + 10}px"
      style:top="{f.y + 7}px"
      style:max-width="{f.w - 20}px"
      role="presentation"
      title={f.kind === 'actors' ? undefined : f.title}
      onclick={(e) => {
        e.stopPropagation()
        if (e.metaKey || e.ctrlKey) actions.open(f.at)
        else if (f.kind === 'actors') actions.select(f.id)
      }}
      ondblclick={(e) => {
        e.stopPropagation()
        actions.open(f.at)
      }}
    >
      <OntologyIcon
        name={f.kind === 'actors'
          ? 'people'
          : f.kind === 'library'
            ? 'book'
            : 'file'}
        size={f.kind === 'actors' ? 15 : 13}
      />
      <span class="title">{f.title}</span>
      <span class="badge">{f.badge}</span>
    </div>
  {/each}
  <svg
    class="edges"
    width={scene.width}
    height={scene.height}
    viewBox="0 0 {scene.width} {scene.height}"
    aria-hidden="true"
  >
    {#each quiet as e (e.id)}
      <path class="edge" d={e.d} />
      <path class="tip" d={head(e)} />
    {/each}
    {#each loud as e (e.id)}
      <path class="edge strong" d={e.d} />
      <path class="tip strong" d={head(e)} />
    {/each}
  </svg>
</div>

<style>
  .back {
    position: relative;
    font-family: var(--ladder-font);
  }
  .frame {
    position: absolute;
    box-sizing: border-box;
    border-radius: 10px;
  }
  .frame.actors {
    background: var(--grp);
    border: 1px solid var(--eline);
  }
  .frame.import,
  .frame.library {
    border: 1.5px dashed var(--boxl);
  }
  .heading {
    position: absolute;
    display: flex;
    align-items: center;
    gap: 6px;
    height: 18px;
    white-space: nowrap;
    font-size: 12.5px;
    color: var(--emut);
    pointer-events: all;
    cursor: default;
  }
  .heading .title {
    overflow: hidden;
    text-overflow: ellipsis;
    font-weight: 600;
    color: var(--eink);
  }
  .heading.actors .title {
    color: var(--l4-tok-identifier, var(--eink));
    font-family: var(--ladder-code-font);
    font-weight: 400;
  }
  .heading.selected .title {
    text-decoration: underline;
    text-underline-offset: 3px;
  }
  .badge {
    flex: none;
    font-size: 9.5px;
    letter-spacing: 0.06em;
    text-transform: uppercase;
    font-weight: 600;
  }
  .edges {
    position: absolute;
    left: 0;
    top: 0;
    overflow: visible;
    pointer-events: none;
  }
  .edge {
    fill: none;
    stroke: var(--boxl);
    stroke-width: 1.5;
    stroke-linecap: round;
  }
  .tip {
    fill: var(--boxl);
  }
  .edge.strong {
    stroke: var(--eink);
    stroke-width: 2;
  }
  .tip.strong {
    fill: var(--eink);
  }
</style>
