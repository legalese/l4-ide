<!--
  The ladder tab: a bar with the rule's head and the controls, and the diagram. The line
  ends in a circle that says the verdict.

  `look` places everything; Svelte Flow draws the boxes and the cases as nodes, and pans and
  zooms; the panels, wires and the circle are one SVG behind them. A click on a box answers it
  (a popover with Yes, No and Not sure), a click on a case picks it. Arrow keys move between
  boxes, Y / N / U answer, Enter picks or opens, and ⌘Z / Ctrl+Z takes the last answer back.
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
  import { nodeValues, type NodeId, type UBoolValue } from '@repo/ladder-core'
  import type { LadderModel } from '../model/ladder-model.js'
  import { look, type Font, type LookScene, type Measure } from './look.js'
  import LeafNode from './leaf-node.svelte'
  import ChipNode from './chip-node.svelte'
  import LookLayer from './look-layer.svelte'
  import { setLadderActions } from './ladder-context.js'
  import { lampOf } from './verdict.js'
  import { nextBox, type NavDirection } from './nav.js'

  interface Props {
    model: LadderModel
    /** Unfold a box's definition in place (the backend re-sends the ladder). */
    onunfold?: (unique: number) => void
    /** The host's "Simplified" switch, when it has one. Shown only while it is on or would
     *  change the picture. */
    /** The Simplified switch; `available: false` hides it while it is off. */
    simplified?: { on: boolean; available?: boolean; toggle: () => void }
  }
  let { model, onunfold, simplified }: Props = $props()

  const flow = useSvelteFlow()
  const nodeTypes = { leaf: LeafNode, chip: ChipNode }

  let root: HTMLDivElement | undefined = $state()
  let measure: Measure | undefined = $state()
  /** Bumped after every change to the model, so everything derived from it is redrawn. */
  let version = $state(0)
  let open: NodeId | null = $state(null)
  let focusedId: string | undefined
  /** The reader has panned or zoomed since the picture was last fitted. */
  let moved = false

  const MIN_ZOOM = 0.1
  const nodeId = (id: NodeId) => `n${id}`

  /** Text widths in the type faces the stylesheet uses, in the ladder's own font. */
  function canvasMeasure(family: string): Measure {
    const ctx = document.createElement('canvas').getContext('2d')!
    const faces: Record<Font, string> = {
      text: `13px ${family}`,
      pre: `11px ${family}`,
      chip: `600 12px ${family}`,
      bind: `12px ${family}`,
      small: `11px ${family}`,
      tab: `600 11px ${family}`,
      subj: `600 12px ${family}`,
    }
    const cache = new Map<string, number>()
    return (text, font) => {
      const key = `${font}\u0000${text}`
      let w = cache.get(key)
      if (w === undefined) {
        ctx.font = faces[font]
        w = ctx.measureText(text).width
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

  const lamp = $derived.by(() => {
    void version
    return lampOf(model.shownVerdict, model.questionsLeft, model.declined)
  })

  const scene: LookScene | undefined = $derived.by(() => {
    void version
    if (!measure) return undefined
    return look({
      fn: model.drawn,
      values: nodeValues(model.drawn.body, model.valuation),
      moot: model.moot,
      measure,
      lamp,
    })
  })

  /** The viewport that shows the whole picture, never larger than life. */
  function fitted(): Viewport | undefined {
    const size = canvasSize()
    if (!scene || !size) return undefined
    return getViewportForBounds(
      { x: 0, y: 0, width: scene.width, height: scene.height },
      size.w,
      size.h,
      MIN_ZOOM,
      1,
      '16px'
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

  const canUnfoldIds = $derived.by(() => {
    const out = new Set<NodeId>()
    if (!onunfold) return out
    const walk = (e: (typeof model.drawn)['body']): void => {
      if (e.$type === 'And' || e.$type === 'Or') e.args.forEach(walk)
      else if (e.$type === 'Not') walk(e.negand)
      else if (e.$type === 'Implies') {
        walk(e.scope)
        walk(e.requirement)
      } else if (e.$type !== 'InertE' && e.canInline) out.add(e.id)
    }
    walk(model.drawn.body)
    return out
  })

  let nodes: Node[] = $state.raw([])
  $effect(() => {
    const s = scene
    if (!s) return
    void version
    nodes = s.nodes.map((n): Node => {
      const answer = model.answerOf(n.id)
      const canAnswer = model.canAnswer(n.id)
      const common = {
        id: nodeId(n.id),
        position: { x: n.x, y: n.y },
        width: n.w,
        height: n.h,
        draggable: false,
        selectable: false,
        connectable: false,
        zIndex: 2,
      }
      if (n.kind === 'chip')
        return {
          ...common,
          type: 'chip',
          ariaLabel: `case ${n.label}, ${n.picked ? 'taken' : n.off ? 'ruled out' : 'not answered'}`,
          data: { ...n, canAnswer },
        }
      const said =
        answer === 'TrueV' ? 'yes' : answer === 'FalseV' ? 'no' : 'not answered'
      return {
        ...common,
        type: 'leaf',
        ariaLabel: `${n.label}, ${said}`,
        data: { ...n, answer, canAnswer, canUnfold: canUnfoldIds.has(n.id) },
      }
    })
  })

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
    if (
      model.isChip(id) &&
      model.answerOf(id) !== 'TrueV' &&
      model.canAnswer(id)
    ) {
      answer(id, 'TrueV')
      return
    }
    if (!model.canAnswer(id) && !canUnfoldIds.has(id)) {
      open = null
      return
    }
    open = open === id ? null : id
  }

  function unfold(id: NodeId) {
    const unique = model.decoded.uniqueByNode.get(id)
    open = null
    if (unique !== undefined) onunfold?.(unique)
  }

  setLadderActions({ activate, unfold })

  const openNode = $derived(
    open === null ? undefined : scene?.nodes.find((n) => n.id === open)
  )
  const openAnswer = $derived.by(() => {
    void version
    return open === null ? 'UnknownV' : model.answerOf(open)
  })

  function focusNode(id: string) {
    const el = root?.querySelector<HTMLElement>(
      `.svelte-flow__node[data-id="${CSS.escape(id)}"]`
    )
    el?.focus()
  }

  function focusedNode(): NodeId | undefined {
    const el = (document.activeElement as HTMLElement | null)?.closest?.(
      '.svelte-flow__node'
    )
    const id = el?.getAttribute('data-id') ?? undefined
    focusedId = id
    return id?.startsWith('n') ? Number(id.slice(1)) : undefined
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
      focusedNode()
      const boxes = nodes.map((n) => ({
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
    const id = focusedNode()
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
    !!scene && !!root && scene.width > root.clientWidth * 1.6
  )
  const showSimplified = $derived(
    !!simplified && (simplified.on || simplified.available !== false)
  )
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div
  class="l4-ladder"
  bind:this={root}
  {onkeydown}
  {onpointerdown}
  {onclickcapture}
  {ondblclick}
>
  <div class="bar">
    <span class="head" title={model.head}>{model.head}</span>
    {#if model.declined}
      <span class="declined" title={model.declined}>· no answer</span>
    {/if}
    <span class="spacer"></span>
    {#if showSimplified && simplified}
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
  </div>
  <div class="canvas">
    <span class="sr-only" role="status" aria-live="polite"
      >{lamp.label}{lamp.detail ? `, ${lamp.detail}` : ''}</span
    >
    {#if scene}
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
        onlyRenderVisibleElements={scene.nodes.length > 400}
        proOptions={{ hideAttribution: true }}
        onmovestart={(event) => {
          // Only the reader's own pan or zoom counts; fitting the picture has no event.
          if (event) moved = true
        }}
        onpaneclick={() => (open = null)}
      >
        <ViewportPortal target="back">
          <LookLayer {scene} declined={model.declined} />
        </ViewportPortal>
        <NodeToolbar
          nodeId={open === null ? undefined : nodeId(open)}
          isVisible={open !== null && !!openNode}
          position={Position.Bottom}
          offset={10}
        >
          {#if openNode}
            <div class="popover" role="dialog" aria-label={openNode.label}>
              <div class="title">{openNode.label}</div>
              {#if model.canAnswer(openNode.id)}
                <div class="answers">
                  {#if openNode.kind === 'chip'}
                    <button
                      type="button"
                      aria-pressed={openAnswer === 'TrueV'}
                      onclick={() => answer(openNode.id, 'TrueV')}
                      >This case</button
                    >
                    <button
                      type="button"
                      aria-pressed={openAnswer === 'FalseV'}
                      onclick={() => answer(openNode.id, 'FalseV')}
                      >Not this case</button
                    >
                  {:else}
                    <button
                      type="button"
                      aria-pressed={openAnswer === 'TrueV'}
                      onclick={() => answer(openNode.id, 'TrueV')}
                      >Yes <kbd>Y</kbd></button
                    >
                    <button
                      type="button"
                      aria-pressed={openAnswer === 'FalseV'}
                      onclick={() => answer(openNode.id, 'FalseV')}
                      >No <kbd>N</kbd></button
                    >
                  {/if}
                  <button
                    type="button"
                    aria-pressed={openAnswer === 'UnknownV'}
                    onclick={() => answer(openNode.id, 'UnknownV')}
                    >Not sure</button
                  >
                </div>
              {:else}
                <div class="note">Worked out from the rule's other inputs.</div>
              {/if}
              {#if canUnfoldIds.has(openNode.id)}
                <button
                  type="button"
                  class="link"
                  onclick={() => unfold(openNode.id)}
                  >Unfold its definition</button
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
    <div class="zoom">
      <button
        type="button"
        aria-label="Zoom out"
        onclick={() => void flow.zoomOut({ duration: 150 })}>−</button
      >
      <button type="button" onclick={() => fit(200)}>Fit</button>
      <button
        type="button"
        aria-label="Zoom in"
        onclick={() => void flow.zoomIn({ duration: 150 })}>+</button
      >
    </div>
  </div>
</div>

<style>
  .l4-ladder {
    /* The palette of the preview, light and dark. The editor's own background, text and
       muted colours win where the host has them (VS Code). Nodes use these and never inline
       colours, so a theme change recolours without a re-render. */
    color-scheme: light;
    --ladder-font: var(--vscode-font-family, Inter, system-ui, sans-serif);
    --ed: var(--vscode-editor-background, light-dark(#fff, #1e1e1e));
    --eink: var(--vscode-editor-foreground, light-dark(#1f2328, #d6d6d6));
    --emut: var(--vscode-descriptionForeground, light-dark(#646d76, #9ba2a9));
    --eline: light-dark(#d5d9dd, #3a3d41);
    --box: light-dark(#fff, #262b2f);
    --boxl: light-dark(#8a959d, #6d7880);
    --wire: light-dark(#b3bcc2, #515c63);
    --on: light-dark(#1d9a60, #4cd68f);
    --yes: light-dark(#1d9a60, #4cd68f);
    --yesbg: light-dark(#e5f6ec, #16352a);
    --no: light-dark(#d4432e, #ff8670);
    --nobg: light-dark(#fdebe7, #3b1f1a);
    --case: light-dark(#2d5fc4, #8fb3ff);
    --casebg: light-dark(#eef3fd, #1a2333);
    --grp: light-dark(#f6f8f9, #23272b);
    --oncase: light-dark(#fff, #10141c);

    display: flex;
    flex-direction: column;
    width: 100%;
    height: 100%;
    min-height: 0;
    font-family: var(--ladder-font);
    color: var(--eink);
    background: var(--ed);
  }
  :global(body.vscode-dark) .l4-ladder,
  :global(body.vscode-high-contrast:not(.vscode-high-contrast-light))
    .l4-ladder {
    color-scheme: dark;
  }
  /* Svelte Flow pins its own color-scheme (light by default): take the pane's */
  .l4-ladder :global(.svelte-flow) {
    color-scheme: inherit;
  }
  .bar {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 8px 12px;
    border-bottom: 1px solid var(--vscode-panel-border, var(--eline));
    font-size: 13px;
  }
  .head {
    font-weight: 600;
    font-size: 14px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    min-width: 0;
  }
  .declined {
    color: var(--emut);
    white-space: nowrap;
    cursor: help;
  }
  .spacer {
    flex: 1;
  }
  button {
    font: inherit;
    font-size: 12px;
    color: var(--vscode-button-secondaryForeground, var(--eink));
    background: var(--vscode-button-secondaryBackground, var(--ed));
    border: 1px solid var(--eline);
    border-radius: 6px;
    padding: 3px 10px;
    cursor: pointer;
  }
  button:hover {
    border-color: var(--emut);
  }
  button:focus-visible {
    outline: 2px solid var(--case);
    outline-offset: 2px;
  }
  button:disabled {
    opacity: 0.45;
    cursor: default;
  }
  .toggle {
    display: inline-flex;
    gap: 4px;
    align-items: center;
    color: var(--emut);
    cursor: pointer;
  }
  .canvas {
    position: relative;
    flex: 1;
    min-height: 0;
  }
  .zoom {
    position: absolute;
    right: 10px;
    top: 10px;
    z-index: 5;
    display: flex;
    gap: 4px;
  }
  .zoom button {
    min-width: 30px;
    padding: 3px 8px;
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
    gap: 8px;
    max-width: 300px;
    padding: 12px;
    font-size: 13px;
    background: var(--vscode-editorWidget-background, var(--ed));
    color: var(--vscode-editorWidget-foreground, var(--eink));
    border: 1px solid var(--vscode-editorWidget-border, var(--eline));
    border-radius: 10px;
    box-shadow: 0 10px 30px rgb(0 0 0 / 0.25);
  }
  .popover .title {
    font-weight: 600;
  }
  .popover .answers {
    display: flex;
    gap: 6px;
  }
  .popover .answers button {
    flex: 1;
    padding: 6px 10px;
  }
  .popover button[aria-pressed='true'] {
    background: var(--casebg);
    color: var(--case);
    border-color: var(--case);
    font-weight: 600;
  }
  kbd {
    font:
      10px ui-monospace,
      Menlo,
      monospace;
    color: var(--emut);
    border: 1px solid var(--eline);
    border-radius: 4px;
    padding: 0 3px;
    margin-left: 3px;
  }
  .popover .note {
    color: var(--emut);
  }
  .popover .link {
    border: none;
    background: none;
    padding: 0;
    text-align: left;
    color: var(--case);
    text-decoration: underline;
    text-underline-offset: 3px;
  }
  .l4-ladder :global(.svelte-flow) {
    --xy-background-color: var(--ed);
    background: var(--ed);
  }
  .l4-ladder :global(.svelte-flow__node) {
    transition: transform 300ms ease;
    border-radius: 7px;
  }
  .l4-ladder :global(.svelte-flow__node-chip) {
    border-radius: 13px;
  }
  .l4-ladder :global(.svelte-flow__node:focus-visible) {
    outline: 3px solid var(--case);
    outline-offset: 1px;
  }
  @media (prefers-reduced-motion: reduce) {
    .l4-ladder :global(.svelte-flow__node) {
      transition: none;
    }
  }
</style>
