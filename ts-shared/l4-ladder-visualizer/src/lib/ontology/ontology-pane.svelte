<!--
  The ontology of an L4 file: its types and actors, and those of the files it imports, laid
  out left to right from the top-left corner at 100%. The bar over it is the decision graph's:
  a search box where the graph's name would be, a Libraries toggle when the file imports a
  library, and the same zoom group. A card's double click (or Cmd/Ctrl-click) shows where it
  is written, through `onopen`.
-->
<script lang="ts">
  import {
    SvelteFlow,
    ViewportPortal,
    NodeToolbar,
    MiniMap,
    Position,
    useSvelteFlow,
    getViewportForBounds,
    type Node,
  } from '@xyflow/svelte'
  import { onMount, untrack } from 'svelte'
  import type { Ontology } from 'jl4-client-rpc'
  import ZoomGroup from '../view/zoom-group.svelte'
  import '../view/pane.css'
  import CardNode, { type CardNodeData } from './card-node.svelte'
  import BackLayer from './back-layer.svelte'
  import {
    clauseEdge,
    layoutOntology,
    type Located,
    type OntologyFont,
    type OntologyMeasure,
  } from './ontology-layout.js'
  import { setOntologyActions } from './ontology-context.js'

  interface Props {
    ontology: Ontology | undefined
    /** The file it is of: another file starts again at the top-left corner, at 100%. */
    uri?: string
    /** Why what is shown may be out of date, as a line over the graph. */
    note?: string
    /** Shown while there is no ontology to draw. */
    placeholder?: string
    /** Show where something is written. */
    onopen?: (at: { uri: string; line: number }) => void
  }
  let { ontology, uri, note, placeholder, onopen }: Props = $props()

  const flow = useSvelteFlow()
  const nodeTypes = { card: CardNode }
  const MIN_ZOOM = 0.1
  /** How far a zoom button zooms, as in the decision graph. */
  const ZOOM_STEP = 1.2

  let root: HTMLDivElement | undefined = $state()
  let canvas: HTMLDivElement | undefined = $state()
  let canvasWidth = $state(0)
  let measure: OntologyMeasure | undefined = $state()
  let libraries = $state(false)
  let query = $state('')
  let selected = $state<string | null>(null)
  let selectedRow = $state<{ card: string; row: string } | null>(null)
  let listing = $state<{ card: string; row: string } | null>(null)
  /** The match Enter went to last. */
  let matchAt = -1

  /** Text widths in the type faces the cards use, in the pane's own font. */
  function canvasMeasure(family: string): OntologyMeasure {
    const ctx = document.createElement('canvas').getContext('2d')!
    const faces: Record<OntologyFont, string> = {
      title: `600 12.5px ${family}`,
      text: `12px ${family}`,
      small: `11px ${family}`,
      case: `600 12px ${family}`,
      pill: `700 9.5px ${family}`,
      badge: `600 9.5px ${family}`,
    }
    /** The letter spacing the stylesheet adds, which the canvas does not. */
    const spacing: Partial<Record<OntologyFont, number>> = {
      pill: 0.38,
      badge: 0.57,
    }
    const cache = new Map<string, number>()
    return (text, font) => {
      const key = `${font}\u0000${text}`
      let w = cache.get(key)
      if (w === undefined) {
        ctx.font = faces[font]
        w = ctx.measureText(text).width + (spacing[font] ?? 0) * text.length
        cache.set(key, w)
      }
      return w
    }
  }

  onMount(() => {
    const family = getComputedStyle(root!).fontFamily || 'sans-serif'
    measure = canvasMeasure(family)
    // A web font that arrives late changes every width: measure again once fonts are in.
    void document.fonts?.ready.then(() => {
      measure = canvasMeasure(family)
    })
    const ro = new ResizeObserver(() => {
      canvasWidth = canvas?.clientWidth ?? 0
    })
    ro.observe(root!)
    return () => ro.disconnect()
  })

  const hasLibraries = $derived(
    !!ontology &&
      ontology.modules.some(
        (m) =>
          m.role === 'library' && ontology.types.some((t) => t.module === m.uri)
      )
  )

  const scene = $derived(
    ontology && measure
      ? layoutOntology({ ontology, measure, libraries })
      : undefined
  )

  const needle = $derived(query.trim().toLowerCase())
  const matches = $derived(
    scene && needle
      ? scene.cards.filter((c) =>
          c.words.some((w) => w.toLowerCase().includes(needle))
        )
      : []
  )

  // Another file: start again at the top-left corner, at 100%.
  let shownUri: string | undefined
  $effect(() => {
    const u = uri
    untrack(() => {
      if (u === shownUri) return
      shownUri = u
      selected = null
      selectedRow = null
      listing = null
      matchAt = -1
      void flow.setViewport({ x: 0, y: 0, zoom: 1 })
    })
  })

  // What was selected may be gone after an edit.
  $effect(() => {
    const s = scene
    untrack(() => {
      if (!s) return
      const ids = new Set([
        ...s.cards.map((c) => c.id),
        ...s.frames.map((f) => f.id),
      ])
      if (selected !== null && !ids.has(selected)) selected = null
      if (selectedRow && !ids.has(selectedRow.card)) selectedRow = null
      if (listing && !ids.has(listing.card)) listing = null
    })
  })

  let nodes: Node[] = $state.raw([])
  $effect(() => {
    const s = scene
    if (!s) {
      nodes = []
      return
    }
    const hit = needle ? new Set(matches.map((c) => c.id)) : null
    nodes = s.cards.map(
      (c): Node<CardNodeData> => ({
        id: c.id,
        type: 'card',
        position: { x: c.x, y: c.y },
        width: c.w,
        height: c.h,
        draggable: false,
        selectable: false,
        connectable: false,
        zIndex: 2,
        ariaLabel:
          c.kind === 'actor'
            ? `${c.title}, actor`
            : `${c.title}${c.badge ? `, ${c.badge}` : ''}`,
        data: {
          card: c,
          selected: selected === c.id,
          selectedRow: selectedRow?.card === c.id ? selectedRow.row : null,
          dim: hit !== null && !hit.has(c.id),
        },
      })
    )
  })

  const extra = $derived(
    scene && selectedRow
      ? clauseEdge(scene, selectedRow.card, selectedRow.row)
      : undefined
  )

  const listed = $derived.by(() => {
    if (!scene || !listing) return undefined
    const { card, row } = listing
    const r = scene.cards
      .find((c) => c.id === card)
      ?.rows.find((r) => r.key === row)
    return r?.kind === 'clause' ? r : undefined
  })

  function canvasSize(): { w: number; h: number } | undefined {
    const w = canvas?.clientWidth ?? 0
    const h = canvas?.clientHeight ?? 0
    return w && h ? { w, h } : undefined
  }

  /** The whole graph in view, never larger than life. */
  function fit() {
    const size = canvasSize()
    if (!scene || !size) return
    const v = getViewportForBounds(
      { x: 0, y: 0, width: scene.width, height: scene.height },
      size.w,
      size.h,
      MIN_ZOOM,
      1,
      0
    )
    void flow.setViewport(v, { duration: 200 })
  }

  /** Zoom in or out by a step, about the middle of the view, as the decision graph does. */
  function zoomBy(factor: number) {
    void flow.setZoom(flow.getZoom() * factor, { duration: 150 })
  }

  /** Bring a card or frame into view, its top-left corner first when it is tall. */
  function reveal(id: string) {
    if (!scene) return
    const c = scene.cards.find((c) => c.id === id)
    const box = c ?? scene.frames.find((f) => f.id === id)
    const size = canvasSize()
    if (!box || !size) return
    const zoom = flow.getZoom()
    const h = Math.min(box.h, size.h / zoom - 32)
    void flow.setCenter(box.x + box.w / 2, box.y + h / 2, {
      zoom,
      duration: 200,
    })
  }

  function open(at: Located | null) {
    if (at && at.line !== null) onopen?.({ uri: at.uri, line: at.line })
  }

  setOntologyActions({
    select(card) {
      selected = card
      selectedRow = null
      listing = null
    },
    selectRow(card, row) {
      selected = card
      selectedRow = { card, row }
      listing = null
    },
    open,
    listClauses(card, row) {
      selected = card
      selectedRow = { card, row }
      listing =
        listing?.card === card && listing.row === row ? null : { card, row }
    },
    goTo(type) {
      selected = type
      selectedRow = null
      listing = null
      reveal(type)
    },
    drawn(type) {
      return !!scene?.anchors.has(type)
    },
  })

  function onsearchkey(e: KeyboardEvent) {
    if (e.key === 'Escape') {
      query = ''
      matchAt = -1
    } else if (e.key === 'Enter' && matches.length > 0) {
      e.preventDefault()
      const n = matches.length
      matchAt = e.shiftKey
        ? matchAt <= 0
          ? n - 1
          : matchAt - 1
        : (matchAt + 1) % n
      const c = matches[matchAt]!
      selected = c.id
      selectedRow = null
      listing = null
      reveal(c.id)
    }
  }

  /** Enter on a card that has the keyboard's focus shows where it is written. */
  function onkeydown(e: KeyboardEvent) {
    if (e.key !== 'Enter') return
    const el = (e.target as HTMLElement).closest<HTMLElement>(
      '.svelte-flow__node'
    )
    const id = el?.dataset.id
    const c = id ? scene?.cards.find((c) => c.id === id) : undefined
    if (c) {
      e.preventDefault()
      open(c.at)
    }
  }

  const wide = $derived(!!scene && scene.width > canvasWidth * 1.6)
  const searchStatus = $derived(
    needle
      ? matches.length === 1
        ? '1 match'
        : `${matches.length} matches`
      : ''
  )
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div class="l4-ontology l4-pane" bind:this={root} {onkeydown}>
  <div class="l4-bar">
    <input
      class="l4-bar-search"
      type="search"
      placeholder="Search types and actors..."
      aria-label="Search types and actors"
      spellcheck="false"
      autocomplete="off"
      bind:value={query}
      oninput={() => (matchAt = -1)}
      onkeydown={onsearchkey}
    />
    <span class="l4-bar-spacer"></span>
    {#if hasLibraries}
      <button
        type="button"
        class="l4-bar-text"
        aria-pressed={libraries}
        title={libraries ? 'Hide the libraries' : 'Show the libraries'}
        onclick={() => (libraries = !libraries)}>Libraries</button
      >
    {/if}
    <div class="l4-bar-tools" role="toolbar" aria-label="Ontology">
      <ZoomGroup
        onzoomout={() => zoomBy(1 / ZOOM_STEP)}
        onfit={fit}
        onzoomin={() => zoomBy(ZOOM_STEP)}
      />
    </div>
  </div>
  {#if note}
    <div class="note" role="status">{note}</div>
  {/if}
  <div class="canvas" bind:this={canvas}>
    <span class="sr-only" role="status" aria-live="polite">{searchStatus}</span>
    {#if scene && scene.cards.length > 0}
      <SvelteFlow
        bind:nodes
        edges={[]}
        {nodeTypes}
        initialViewport={{ x: 0, y: 0, zoom: 1 }}
        minZoom={MIN_ZOOM}
        maxZoom={2.5}
        nodesDraggable={false}
        nodesConnectable={false}
        elementsSelectable={false}
        nodesFocusable={true}
        edgesFocusable={false}
        panOnScroll={true}
        zoomOnScroll={false}
        zoomActivationKey={['Meta', 'Control']}
        zoomOnDoubleClick={false}
        onlyRenderVisibleElements={scene.cards.length > 300}
        proOptions={{ hideAttribution: true }}
        onpaneclick={() => {
          selected = null
          selectedRow = null
          listing = null
        }}
      >
        <ViewportPortal target="back">
          <BackLayer {scene} {selected} {extra} />
        </ViewportPortal>
        <NodeToolbar
          nodeId={listing?.card}
          isVisible={!!listed}
          position={Position.Bottom}
          align="start"
          offset={8}
        >
          {#if listed}
            <div
              class="popover"
              role="dialog"
              aria-label="{listed.modal} {listed.name}"
            >
              <div class="ptitle">
                <b class="pill {listed.modal}">{listed.modal}</b>
                <span class="pname">{listed.name}</span>
              </div>
              {#each listed.clauses as c, i (i)}
                <button
                  type="button"
                  class="clause"
                  title="Show it in its file"
                  onclick={() => open({ uri: c.module, line: c.line })}
                >
                  <span class="rule">{c.rule ?? 'A clause'}</span>
                  {#if c.due}<span class="due">within {c.due}</span>{/if}
                </button>
              {/each}
            </div>
          {/if}
        </NodeToolbar>
        {#if wide}
          <MiniMap pannable zoomable width={160} height={90} />
        {/if}
      </SvelteFlow>
    {:else if scene}
      <p class="empty">No types, and no PARTY clauses, in this file.</p>
    {:else if placeholder}
      <p class="empty">{placeholder}</p>
    {/if}
  </div>
</div>

<style>
  .l4-ontology {
    display: flex;
    flex-direction: column;
    width: 100%;
    height: 100%;
    min-height: 0;
    font-family: var(--ladder-font);
    color: var(--eink);
    background: var(--ed);
  }
  .note {
    flex: none;
    padding: 5px 12px;
    font-size: 12px;
    color: var(--emut);
    border-bottom: 1px solid var(--vscode-panel-border, var(--eline));
  }
  .canvas {
    position: relative;
    flex: 1;
    min-height: 0;
  }
  .empty {
    margin: 0;
    padding: 24px 16px;
    font-size: 13px;
    color: var(--emut);
  }
  .sr-only {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  .popover {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 200px;
    max-width: 340px;
    padding: 8px;
    font-size: 12px;
    background: var(--vscode-editorWidget-background, var(--ed));
    color: var(--vscode-editorWidget-foreground, var(--eink));
    border: 1px solid var(--vscode-editorWidget-border, var(--eline));
    border-radius: 8px;
    box-shadow: 0 10px 30px rgb(0 0 0 / 0.25);
  }
  .ptitle {
    display: flex;
    align-items: center;
    gap: 7px;
    padding: 2px 6px 6px;
  }
  .pname {
    font-weight: 600;
    color: var(--l4-tok-variable, var(--eink));
  }
  .pill {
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
  .clause {
    display: flex;
    justify-content: space-between;
    gap: 12px;
    padding: 4px 6px;
    font: inherit;
    text-align: left;
    color: inherit;
    background: transparent;
    border: 1px solid transparent;
    border-radius: 5px;
    cursor: pointer;
  }
  .clause:hover {
    background: var(--bar-hover);
  }
  .clause:focus-visible {
    outline: 1px solid var(--bar-focus);
    outline-offset: -1px;
  }
  .rule {
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    color: var(--l4-tok-variable, var(--eink));
  }
  .due {
    flex: none;
    max-width: 50%;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    color: var(--emut);
    font-size: 11px;
  }
  .l4-ontology :global(.svelte-flow__node) {
    border-radius: 7px;
  }
  .l4-ontology :global(.svelte-flow__node:focus-visible) {
    outline: 1px solid var(--bar-focus);
    outline-offset: 2px;
  }
</style>
