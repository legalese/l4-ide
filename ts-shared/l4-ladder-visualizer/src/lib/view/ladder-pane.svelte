<!--
  The ladder tab: one bar with the verdict, and the diagram. Nothing else.

  `ladder-core` lays the rule out; Svelte Flow draws the boxes as nodes and pans and zooms;
  the wires are one SVG behind them. A click on a box answers it (a popover with Yes, No and
  Not sure), a click on a case chip picks the case, and a click on a folded group opens it.
  Arrow keys move between boxes, Y / N / U answer, Enter picks or opens, and ⌘Z / Ctrl+Z
  takes the last answer back.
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
    type Viewport,
  } from '@xyflow/svelte'
  import { onMount, untrack } from 'svelte'
  import {
    layout,
    PIXEL_GEOMETRY,
    type LeafWrap,
    type NodeId,
    type TextMetrics,
    type UBoolValue,
  } from '@repo/ladder-core'
  import { canvasMetrics } from '@repo/ladder-svg'
  import type { LadderModel } from '../model/ladder-model.js'
  import {
    sceneToFlow,
    boxNodeId,
    type BoxData,
    type FlowScene,
  } from './scene-to-flow.js'
  import BoxNode from './box-node.svelte'
  import PanelNode from './panel-node.svelte'
  import WireLayer from './wire-layer.svelte'
  import { setLadderActions } from './ladder-context.js'
  import { verdictText } from './verdict.js'
  import { nextBox, type NavDirection } from './nav.js'

  interface Props {
    model: LadderModel
    /** Unfold a box's definition in place (the backend re-sends the ladder). */
    onunfold?: (unique: number) => void
    /** The host's "Simplified" switch, when it has one. */
    simplified?: { on: boolean; toggle: () => void }
  }
  let { model, onunfold, simplified }: Props = $props()

  const flow = useSvelteFlow()
  const nodeTypes = { box: BoxNode, panel: PanelNode }
  const LEAF_WRAP: LeafWrap = { maxTextWidth: 260, maxLines: 3 }

  let root: HTMLDivElement | undefined = $state()
  let metrics: TextMetrics | undefined = $state()
  /** Bumped after every change to the model, so everything derived from it is redrawn. */
  let version = $state(0)
  let open: NodeId | null = $state(null)
  let focusedId: string | undefined
  /** The reader has panned or zoomed since the picture was last fitted. */
  let moved = false

  const fontSize = PIXEL_GEOMETRY.FONT
  const MIN_ZOOM = 0.1

  onMount(() => {
    const family = getComputedStyle(root!).fontFamily || 'sans-serif'
    metrics = canvasMetrics({ fontFamily: family })
    // A web font that arrives late changes every width: measure again once fonts are in.
    void document.fonts?.ready.then(() => {
      metrics = canvasMetrics({ fontFamily: family })
    })
    const ro = new ResizeObserver(() => {
      if (!moved) fit()
    })
    ro.observe(root!)
    return () => ro.disconnect()
  })

  // A new model (a new rule, or the same rule after an edit): work it out, then fit it.
  $effect(() => {
    const m = model
    untrack(() => {
      open = null
      moved = false
      void m.recompute().then(() => {
        version++
        requestAnimationFrame(() => fit())
      })
    })
  })

  /**
   * The viewport that shows the whole scene, rails included (fitting the nodes alone would
   * cut the rails off), never larger than life.
   */
  function fitted(): Viewport | undefined {
    const size = canvasSize()
    if (!flowScene || !size) return undefined
    const { w, h } = size
    return getViewportForBounds(
      { x: 0, y: 0, width: flowScene.width, height: flowScene.height },
      w,
      h,
      MIN_ZOOM,
      1,
      '24px'
    )
  }

  function fit(duration = 0) {
    const v = fitted()
    if (!v) return
    moved = false
    void flow.setViewport(v, { duration })
  }

  function canvasSize(): { w: number; h: number } | undefined {
    if (!root) return undefined
    const canvas = root.querySelector<HTMLElement>('.canvas') ?? root
    const w = canvas.clientWidth
    const h = canvas.clientHeight
    return w && h ? { w, h } : undefined
  }

  const flowScene: FlowScene | undefined = $derived.by(() => {
    void version
    if (!metrics) return undefined
    return sceneToFlow(
      layout(model.drawn, model.drawSpec({ leafWrap: LEAF_WRAP }), metrics)
    )
  })

  let nodes: Node[] = $state.raw([])
  $effect(() => {
    const s = flowScene
    if (!s) return
    void version
    const moot = model.moot
    nodes = s.nodes.map((n) => {
      if (n.type !== 'box') return n
      const d = n.data as BoxData
      return {
        ...n,
        ariaLabel: ariaFor(d),
        data: {
          ...d,
          moot: moot.has(d.id),
          answer: model.answerOf(d.id),
          canAnswer: model.canAnswer(d.id),
        },
      }
    })
  })

  const verdict = $derived.by(() => {
    void version
    return verdictText(model.shownVerdict, model.questionsLeft, model.declined)
  })

  function ariaFor(d: BoxData): string {
    const v = model.answerOf(d.id)
    const said = v === 'TrueV' ? 'yes' : v === 'FalseV' ? 'no' : 'not answered'
    if (d.role === 'placeholder') return `${d.label}, folded group`
    if (d.role === 'chip')
      return `case ${d.label}, ${v === 'TrueV' ? 'picked' : said}`
    return `${d.label}, ${said}`
  }

  async function change(f: () => boolean): Promise<void> {
    if (!f()) return
    await model.recompute()
    version++
  }

  function answer(id: NodeId, value: UBoolValue) {
    open = null
    void change(() => model.answer(id, value))
  }

  function activate(id: NodeId) {
    const box = nodes.find((n) => n.id === boxNodeId(id))
    const role = (box?.data as BoxData | undefined)?.role
    if (role === 'placeholder') {
      void change(() => (model.toggleFold(id), true))
      return
    }
    if (
      role === 'chip' &&
      model.answerOf(id) !== 'TrueV' &&
      model.canAnswer(id)
    ) {
      open = null
      answer(id, 'TrueV')
      return
    }
    open = open === id ? null : id
  }

  setLadderActions({
    activate,
    toggleFold: (id) => void change(() => (model.toggleFold(id), true)),
  })

  const openBox = $derived(
    open === null
      ? undefined
      : (nodes.find((n) => n.id === boxNodeId(open!))?.data as
          | (BoxData & { answer: UBoolValue; canAnswer: boolean })
          | undefined)
  )
  const openUnique = $derived(
    open === null ? undefined : model.decoded.uniqueByNode.get(open)
  )
  const openCanUnfold = $derived.by(() => {
    if (open === null || !onunfold) return false
    const leaf = findLeaf(open)
    return leaf?.canInline === true
  })

  function findLeaf(id: NodeId) {
    let found: { canInline?: boolean } | undefined
    const walk = (e: (typeof model.decoded.fn)['body']): void => {
      if (found) return
      if (e.id === id && 'label' in e && e.$type !== 'And' && e.$type !== 'Or')
        found = e as { canInline?: boolean }
      if (e.$type === 'And' || e.$type === 'Or') e.args.forEach(walk)
      else if (e.$type === 'Not') walk(e.negand)
      else if (e.$type === 'Implies') {
        walk(e.scope)
        walk(e.requirement)
      }
    }
    walk(model.decoded.fn.body)
    return found
  }

  function focusNode(id: string) {
    const el = root?.querySelector<HTMLElement>(
      `.svelte-flow__node[data-id="${CSS.escape(id)}"]`
    )
    el?.focus()
  }

  function focusedBox(): NodeId | undefined {
    const el = (document.activeElement as HTMLElement | null)?.closest?.(
      '.svelte-flow__node'
    )
    const id = el?.getAttribute('data-id') ?? undefined
    focusedId = id
    const n = nodes.find((x) => x.id === id)
    return n?.type === 'box' ? (n.data as BoxData).id : undefined
  }

  const ARROWS: Record<string, NavDirection> = {
    ArrowLeft: 'left',
    ArrowRight: 'right',
    ArrowUp: 'up',
    ArrowDown: 'down',
  }

  function onkeydown(e: KeyboardEvent) {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'z') {
      e.preventDefault()
      void change(() => model.undo())
      return
    }
    if (e.key === 'Escape') {
      open = null
      return
    }
    const dir = ARROWS[e.key]
    if (dir) {
      e.preventDefault()
      focusedBox()
      const boxes = nodes
        .filter((n) => n.type === 'box')
        .map((n) => ({
          id: n.id,
          x: n.position.x,
          y: n.position.y,
          width: n.width ?? 0,
          height: n.height ?? 0,
        }))
      const next = nextBox(boxes, focusedId, dir)
      if (next) focusNode(next)
      return
    }
    const id = focusedBox()
    if (id === undefined) return
    const k = e.key.toLowerCase()
    if (k === 'y' || k === 'n' || k === 'u') {
      e.preventDefault()
      answer(id, k === 'y' ? 'TrueV' : k === 'n' ? 'FalseV' : 'UnknownV')
    } else if (e.key === 'Enter' || e.key === ' ') {
      e.preventDefault()
      activate(id)
    }
  }

  // A drag of more than a few pixels is a pan, so a drag that ends on a box does not answer it.
  let down: { x: number; y: number } | null = null
  const SLOP = 3

  function onpointerdown(e: PointerEvent) {
    down = { x: e.clientX, y: e.clientY }
  }
  function wasDrag(e: MouseEvent): boolean {
    return (
      !!down &&
      (Math.abs(e.clientX - down.x) > SLOP ||
        Math.abs(e.clientY - down.y) > SLOP)
    )
  }
  function onclickcapture(e: MouseEvent) {
    if (wasDrag(e)) {
      e.stopPropagation()
      e.preventDefault()
    }
  }

  function ondblclick(e: MouseEvent) {
    const t = e.target as HTMLElement
    if (t.closest('.svelte-flow__node')) return
    fit(200)
  }

  const wide = $derived(
    !!flowScene && !!root && flowScene.width > root.clientWidth * 1.6
  )
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div
  class="l4-ladder"
  bind:this={root}
  style:--ladder-font-size="{fontSize}px"
  style:--ladder-line-height="{fontSize * 1.4}px"
  {onkeydown}
  {onpointerdown}
  {onclickcapture}
  {ondblclick}
>
  <div class="bar" role="status" aria-live="polite">
    <span class="verdict tone-{verdict.tone}">{verdict.text}</span>
    {#if verdict.detail}<span class="detail">· {verdict.detail}</span>{/if}
    <span class="spacer"></span>
    {#if simplified}
      <label class="toggle">
        <input
          type="checkbox"
          checked={simplified.on}
          onchange={() => simplified.toggle()}
        />
        Simplified
      </label>
    {/if}
    <button
      type="button"
      disabled={!model.canUndo}
      onclick={() => void change(() => model.undo())}
      title="Undo (⌘Z / Ctrl+Z)">Undo</button
    >
    <button
      type="button"
      onclick={() => void change(() => (model.resetBindings(), true))}
      >Reset</button
    >
    <span class="zoom">
      <button
        type="button"
        aria-label="Zoom out"
        onclick={() => void flow.zoomOut({ duration: 150 })}>−</button
      >
      <button
        type="button"
        onclick={() => {
          fit(200)
        }}>Fit</button
      >
      <button
        type="button"
        aria-label="Zoom in"
        onclick={() => void flow.zoomIn({ duration: 150 })}>+</button
      >
    </span>
  </div>
  <div class="canvas">
    {#if flowScene}
      <SvelteFlow
        bind:nodes
        edges={[]}
        {nodeTypes}
        initialViewport={fitted() ?? { x: 0, y: 0, zoom: 1 }}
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
        paneDragThreshold={SLOP}
        onlyRenderVisibleElements={flowScene.nodes.length > 400}
        proOptions={{ hideAttribution: true }}
        onmovestart={(event) => {
          // Only the reader's own pan or zoom counts; fitting the picture has no event.
          if (event) moved = true
        }}
        onpaneclick={() => (open = null)}
      >
        <ViewportPortal target="back">
          {#key version}
            <WireLayer
              layer={flowScene.layer}
              width={flowScene.width}
              height={flowScene.height}
            />
          {/key}
        </ViewportPortal>
        <NodeToolbar
          nodeId={open === null ? undefined : boxNodeId(open)}
          isVisible={open !== null && !!openBox}
          position={Position.Bottom}
          offset={8}
        >
          {#if openBox}
            <div class="popover" role="dialog" aria-label={openBox.label}>
              <div class="title">{openBox.label}</div>
              {#if openBox.canAnswer}
                <div class="answers">
                  {#if openBox.role === 'chip'}
                    <button
                      type="button"
                      aria-pressed={openBox.answer === 'TrueV'}
                      onclick={() => answer(openBox.id, 'TrueV')}
                      >This case</button
                    >
                    <button
                      type="button"
                      aria-pressed={openBox.answer === 'FalseV'}
                      onclick={() => answer(openBox.id, 'FalseV')}
                      >Not this case</button
                    >
                  {:else}
                    <button
                      type="button"
                      aria-pressed={openBox.answer === 'TrueV'}
                      onclick={() => answer(openBox.id, 'TrueV')}>Yes</button
                    >
                    <button
                      type="button"
                      aria-pressed={openBox.answer === 'FalseV'}
                      onclick={() => answer(openBox.id, 'FalseV')}>No</button
                    >
                  {/if}
                  <button
                    type="button"
                    aria-pressed={openBox.answer === 'UnknownV'}
                    onclick={() => answer(openBox.id, 'UnknownV')}
                    >Not sure</button
                  >
                </div>
              {:else}
                <div class="note">Worked out from the rule's other inputs.</div>
              {/if}
              {#if openCanUnfold && openUnique !== undefined}
                <button
                  type="button"
                  class="link"
                  onclick={() => {
                    open = null
                    onunfold?.(openUnique)
                  }}>Unfold its definition</button
                >
              {/if}
            </div>
          {/if}
        </NodeToolbar>
        {#if wide}
          <MiniMap pannable zoomable width={160} height={90} />
        {/if}
      </SvelteFlow>
    {/if}
  </div>
</div>

<style>
  .l4-ladder {
    /* The palette: the theme's own colours where the host has them (VS Code), sensible ones
       where it does not. Nodes use these and never inline colours, so a theme change
       recolours without a re-render. */
    --ladder-font: var(--vscode-font-family, system-ui, sans-serif);
    --ladder-bg: var(--vscode-editor-background, #ffffff);
    --ladder-ink: var(--vscode-editor-foreground, #1f2328);
    --ladder-muted: var(--vscode-descriptionForeground, #6e7781);
    --ladder-live: var(--vscode-testing-iconPassed, #1a7f37);
    --ladder-dead: var(--vscode-testing-iconFailed, #c0392b);
    --ladder-unknown: color-mix(
      in srgb,
      var(--ladder-ink) 35%,
      var(--ladder-bg)
    );
    --ladder-box-fill: var(--ladder-bg);
    --ladder-live-fill: color-mix(
      in srgb,
      var(--ladder-live) 14%,
      var(--ladder-bg)
    );
    --ladder-dead-fill: color-mix(
      in srgb,
      var(--ladder-dead) 12%,
      var(--ladder-bg)
    );
    --ladder-placeholder-fill: color-mix(
      in srgb,
      var(--ladder-ink) 6%,
      var(--ladder-bg)
    );
    --ladder-rail: color-mix(in srgb, var(--ladder-ink) 70%, var(--ladder-bg));
    --ladder-wire-open: color-mix(
      in srgb,
      var(--ladder-ink) 22%,
      var(--ladder-bg)
    );
    --ladder-wire-streamer: color-mix(
      in srgb,
      var(--ladder-ink) 45%,
      var(--ladder-bg)
    );
    --ladder-made: color-mix(
      in srgb,
      var(--ladder-live) 80%,
      var(--ladder-ink)
    );
    --ladder-frame: color-mix(in srgb, var(--ladder-ink) 35%, var(--ladder-bg));
    --ladder-panel: color-mix(in srgb, var(--ladder-ink) 7%, var(--ladder-bg));
    --ladder-panel-edge: color-mix(
      in srgb,
      var(--ladder-ink) 12%,
      var(--ladder-bg)
    );
    --ladder-typically: #9a7b34;
    --ladder-assumed: #3f6d8f;
    --ladder-focus: var(--vscode-focusBorder, #0969da);

    display: flex;
    flex-direction: column;
    width: 100%;
    height: 100%;
    min-height: 0;
    font-family: var(--ladder-font);
    color: var(--ladder-ink);
    background: var(--ladder-bg);
  }
  .bar {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 6px 10px;
    border-bottom: 1px solid var(--vscode-panel-border, var(--ladder-wire-open));
    font-size: 13px;
  }
  .verdict {
    font-weight: 600;
  }
  .tone-holds {
    color: var(--ladder-live);
  }
  .tone-fails {
    color: var(--ladder-dead);
  }
  .detail {
    color: var(--ladder-muted);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .spacer {
    flex: 1;
  }
  .bar button,
  .popover button {
    font: inherit;
    font-size: 12px;
    color: var(--vscode-button-secondaryForeground, var(--ladder-ink));
    background: var(--vscode-button-secondaryBackground, transparent);
    border: 1px solid var(--ladder-wire-open);
    border-radius: 4px;
    padding: 2px 8px;
    cursor: pointer;
  }
  .bar button:disabled {
    opacity: 0.45;
    cursor: default;
  }
  .zoom {
    display: inline-flex;
    gap: 2px;
  }
  .toggle {
    display: inline-flex;
    gap: 4px;
    align-items: center;
    color: var(--ladder-muted);
    cursor: pointer;
  }
  .canvas {
    position: relative;
    flex: 1;
    min-height: 0;
  }
  .popover {
    display: flex;
    flex-direction: column;
    gap: 6px;
    max-width: 320px;
    padding: 8px 10px;
    font-size: 12px;
    background: var(--vscode-editorWidget-background, var(--ladder-bg));
    color: var(--vscode-editorWidget-foreground, var(--ladder-ink));
    border: 1px solid var(--vscode-editorWidget-border, var(--ladder-wire-open));
    border-radius: 6px;
    box-shadow: 0 2px 8px rgb(0 0 0 / 0.15);
  }
  .popover .title {
    font-weight: 600;
  }
  .popover .answers {
    display: flex;
    gap: 4px;
  }
  .popover button[aria-pressed='true'] {
    border-color: var(--ladder-focus);
    font-weight: 600;
  }
  .popover .note {
    color: var(--ladder-muted);
  }
  .popover .link {
    border: none;
    background: none;
    padding: 0;
    text-align: left;
    color: var(--vscode-textLink-foreground, #0969da);
  }
  .l4-ladder :global(.svelte-flow) {
    --xy-background-color: var(--ladder-bg);
    background: var(--ladder-bg);
  }
  .l4-ladder :global(.svelte-flow__node) {
    transition: transform 300ms ease;
    border-radius: 4px;
  }
  .l4-ladder :global(.svelte-flow__node:focus-visible) {
    outline: 2px solid var(--ladder-focus);
    outline-offset: 2px;
  }
  .l4-ladder :global(.svelte-flow__node-panel) {
    pointer-events: none;
  }
  @media (prefers-reduced-motion: reduce) {
    .l4-ladder :global(.svelte-flow__node) {
      transition: none;
    }
  }
</style>
