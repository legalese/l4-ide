<!--
  The ladder tab: a bar with the rule's head and the controls, and the diagram. The line
  ends in a circle that says the verdict.

  `look` places everything; Svelte Flow draws the boxes and the cases as nodes, and pans and
  zooms; the panels, wires and the circle are one SVG behind them. A click on a box answers it
  (a popover with Yes, No and Not sure), a click on a case picks it. Arrow keys move between
  boxes, Y / N / U answer, Enter picks or opens, and ⌘Z / Ctrl+Z takes the last answer back.
  A call of another rule of the file is drawn open: a click on its name folds it to one box,
  a click on that box opens it again; a button in the bar opens or folds them all. The head is the rule as written, coloured as the editor
  colours it; a Cmd/Ctrl-click on it shows the rule in its file.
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
  import { tokenize } from '@repo/l4-highlight'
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
    /** Show the rule in its file: a Cmd/Ctrl-click on the head. */
    onreveal?: () => void
    /** Open the rule a call drawn open calls in a tab of its own, by the call's box. */
    onopencall?: (call: NodeId) => void
  }
  let { model, onunfold, simplified, onreveal, onopencall }: Props = $props()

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
  /** How far a zoom button zooms, as Svelte Flow's own buttons do. */
  const ZOOM_STEP = 1.2
  const nodeId = (id: NodeId) => `n${id}`

  /** Text widths in the type faces the stylesheet uses, in the ladder's own font. */
  function canvasMeasure(family: string, code: string): Measure {
    const ctx = document.createElement('canvas').getContext('2d')!
    const faces: Record<Font, string> = {
      text: `13px ${family}`,
      pre: `11px ${family}`,
      chip: `600 12px ${family}`,
      bind: `12px ${family}`,
      small: `11px ${family}`,
      tab: `600 11px ${family}`,
      subj: `600 12px ${family}`,
      code: `12px ${code}`,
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
    const style = getComputedStyle(root!)
    const family = style.fontFamily || 'sans-serif'
    const code =
      style.getPropertyValue('--ladder-code-font').trim() || 'monospace'
    measure = canvasMeasure(family, code)
    // A web font that arrives late changes every width: measure again once fonts are in.
    void document.fonts?.ready.then(() => {
      measure = canvasMeasure(family, code)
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
    return lampOf(
      model.shownVerdict,
      model.questionsLeft,
      model.declined,
      model.stopsAt
    )
  })

  const scene: LookScene | undefined = $derived.by(() => {
    void version
    if (!measure) return undefined
    return look({
      fn: model.drawn,
      values: nodeValues(model.drawn.body, model.valuation),
      moot: model.moot,
      folded: model.folded,
      callNames: model.calls,
      openable: onopencall !== undefined,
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

  /**
   * Zoom in or out by a step, about the middle of the view. It is the reader's own zoom, so a
   * resize no longer fits the picture again. Svelte Flow's `zoomIn` and `zoomOut` would do
   * nothing here: `useSvelteFlow` inside a `SvelteFlowProvider` hands them out bound to the
   * store from before the flow mounted, which has no pan and zoom yet. `setZoom` reads the
   * store when it is called, as `setViewport` (`fit`) does.
   */
  function zoomBy(factor: number) {
    moved = true
    void flow.setZoom(flow.getZoom() * factor, { duration: 150 })
  }

  function canvasSize(): { w: number; h: number } | undefined {
    if (!root) return undefined
    const canvas = root.querySelector<HTMLElement>('.canvas') ?? root
    const w = canvas.clientWidth
    const h = canvas.clientHeight
    return w && h ? { w, h } : undefined
  }

  /** The boxes with a + : a call folded to one box, and, when the host can draw a
   *  definition in place, a name whose definition it can draw. */
  const canUnfoldIds = $derived.by(() => {
    void version
    const out = new Set<NodeId>()
    for (const id of model.folded) if (model.calls.has(id)) out.add(id)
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

  /** Fold a call drawn open to one box, or open it again: then worked out again, since
   *  opening a call drops an answer to it as a whole. */
  function refold(id: NodeId) {
    open = null
    model.toggleFold(id)
    version++
    void change(() => true)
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
    if (model.calls.has(id)) {
      if (model.isFolded(id)) refold(id)
      return
    }
    const unique = model.decoded.uniqueByNode.get(id)
    open = null
    if (unique !== undefined) onunfold?.(unique)
  }

  function fold(id: NodeId) {
    if (model.calls.has(id) && !model.isFolded(id)) refold(id)
  }

  /** A call drawn open is folded to one box: the bar's button then opens them all, else it
   *  folds them all. */
  const anyFolded = $derived.by(() => {
    void version
    return [...model.calls.keys()].some((id) => model.isFolded(id))
  })

  /** Fold every call drawn open (`true`), or open every one (`false`), as one step undo
   *  takes back; the picture is fitted again unless the reader has panned or zoomed. */
  function foldAll(fold: boolean) {
    open = null
    if (!model.foldAll(fold)) return
    version++
    void change(() => true).then(() => {
      if (!moved) requestAnimationFrame(() => fit(200))
    })
  }

  function openCall(id: NodeId) {
    if (!model.calls.has(id)) return
    open = null
    onopencall?.(id)
  }

  setLadderActions({ activate, unfold, fold, open: openCall })

  const headPieces = $derived(tokenize(model.head))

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
    <!-- A Cmd/Ctrl-click shows the rule in its file, as on the Deploy tab's cards. -->
    <!-- svelte-ignore a11y_click_events_have_key_events -->
    <span
      class="head"
      class:nav={onreveal !== undefined}
      title={model.head}
      role="presentation"
      onclick={(e) => {
        if ((e.metaKey || e.ctrlKey) && onreveal) onreveal()
      }}
      >{#each headPieces as t, i (i)}<span class="tok {t.type ?? ''}"
          >{t.text}</span
        >{/each}</span
    >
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
        <span class="check" aria-hidden="true"
          >{#if simplified.on}<svg viewBox="0 0 16 16"
              ><path d="M3.5 8.5l3 3 6-7" /></svg
            >{/if}</span
        >
        Simplified
      </label>
    {/if}
    <button
      type="button"
      class="text"
      onclick={() => void change(() => (model.resetBindings(), true))}
      >Reset</button
    >
    <div class="tools" role="toolbar" aria-label="Decision graph">
      {#if model.calls.size > 0}
        <button
          type="button"
          class="icon"
          title={anyFolded ? 'Expand all' : 'Collapse all'}
          aria-label={anyFolded ? 'Expand all' : 'Collapse all'}
          onclick={() => foldAll(!anyFolded)}
        >
          <svg viewBox="0 0 16 16" aria-hidden="true"
            ><path d="M5.5 2.5h7a1 1 0 0 1 1 1v7" /><rect
              x="2.5"
              y="5.5"
              width="8"
              height="8"
              rx="1"
            /><path
              d={anyFolded ? 'M4.5 9.5h4M6.5 7.5v4' : 'M4.5 9.5h4'}
            /></svg
          >
        </button>
        <span class="sep"></span>
      {/if}
      <button
        type="button"
        class="icon"
        disabled={!model.canUndo}
        onclick={() => void change(() => model.undo())}
        title="Undo (⌘Z / Ctrl+Z)"
        aria-label="Undo"
      >
        <svg viewBox="0 0 16 16" aria-hidden="true"
          ><path d="M5.5 3.5 3 6l2.5 2.5" /><path
            d="M3.5 6H10a3 3 0 0 1 0 6H7.5"
          /></svg
        >
      </button>
      <span class="sep"></span>
      <button
        type="button"
        class="icon"
        title="Zoom out"
        aria-label="Zoom out"
        onclick={() => zoomBy(1 / ZOOM_STEP)}
      >
        <svg viewBox="0 0 16 16" aria-hidden="true"
          ><circle cx="7" cy="7" r="4.5" /><path
            d="M10.3 10.3 13.5 13.5M5 7h4"
          /></svg
        >
      </button>
      <button
        type="button"
        class="icon"
        title="Fit the whole graph"
        aria-label="Fit"
        onclick={() => fit(200)}
      >
        <svg viewBox="0 0 16 16" aria-hidden="true"
          ><path
            d="M2.5 6V2.5H6M10 2.5h3.5V6M13.5 10v3.5H10M6 13.5H2.5V10"
          /></svg
        >
      </button>
      <button
        type="button"
        class="icon"
        title="Zoom in"
        aria-label="Zoom in"
        onclick={() => zoomBy(ZOOM_STEP)}
      >
        <svg viewBox="0 0 16 16" aria-hidden="true"
          ><circle cx="7" cy="7" r="4.5" /><path
            d="M10.3 10.3 13.5 13.5M5 7h4M7 5v4"
          /></svg
        >
      </button>
    </div>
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
                  >{model.calls.has(openNode.id)
                    ? 'Open it'
                    : 'Unfold its definition'}</button
                >
              {/if}
              {#if onopencall && model.calls.has(openNode.id)}
                <button
                  type="button"
                  class="link"
                  onclick={() => openCall(openNode.id)}
                  >Open in its own tab</button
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
    /* The palette of the preview, light and dark. The editor's own background, text and
       muted colours win where the host has them (VS Code). Nodes use these and never inline
       colours, so a theme change recolours without a re-render. */
    color-scheme: light;
    --ladder-font: var(--vscode-font-family, Inter, system-ui, sans-serif);
    --ladder-code-font: var(
      --vscode-editor-font-family,
      ui-monospace,
      SFMono-Regular,
      Menlo,
      Consolas,
      monospace
    );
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
    padding: 6px 8px 6px 12px;
    border-bottom: 1px solid var(--vscode-panel-border, var(--eline));
    font-size: 13px;
  }
  /* The head as written, as code: the editor's font, and the colours it gives L4, which
     the host passes in as --l4-tok-* (from the theme and the user's own settings). */
  .head {
    font-family: var(--ladder-code-font);
    font-size: var(--vscode-editor-font-size, 13px);
    color: var(--eink);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: pre;
    min-width: 0;
  }
  /* while Cmd or Ctrl is held (`nav-key` on the page, set by the app), the head shows the
     click goes to the rule, as the editor's go-to-definition does */
  :global(:root.nav-key) .head.nav:hover {
    cursor: pointer;
    text-decoration: underline;
  }
  .head .keyword,
  .head .directive {
    color: var(--l4-tok-keyword, inherit);
  }
  .head .variable,
  .head .identifier {
    color: var(--l4-tok-variable, inherit);
  }
  .head .string {
    color: var(--l4-tok-string, inherit);
  }
  .head .number {
    color: var(--l4-tok-number, inherit);
  }
  .head .operator {
    color: var(--l4-tok-operator, inherit);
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
  /* The bar's controls, as VS Code draws its own: a secondary button, icon buttons in a
     toolbar, a checkbox. The button's text takes the icons' colour beside it. */
  .bar .text {
    font-size: 13px;
    line-height: 18px;
    padding: 1px 9px;
    border: 1px solid
      var(
        --vscode-button-secondaryBorder,
        var(--vscode-input-border, var(--eline))
      );
    border-radius: 2px;
    color: var(--vscode-icon-foreground, var(--eink));
    background: var(
      --vscode-button-secondaryBackground,
      color-mix(in srgb, currentColor 10%, transparent)
    );
  }
  .bar .text:hover {
    background: var(
      --vscode-button-secondaryHoverBackground,
      color-mix(in srgb, currentColor 16%, transparent)
    );
  }
  .tools {
    display: flex;
    align-items: center;
    gap: 2px;
  }
  .sep {
    width: 1px;
    height: 16px;
    margin: 0 4px;
    background: var(--vscode-panel-border, var(--eline));
  }
  .bar .icon {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    width: 22px;
    height: 22px;
    padding: 0;
    border: none;
    border-radius: 5px;
    color: var(--vscode-icon-foreground, var(--eink));
    background: transparent;
  }
  .bar .icon:hover:not(:disabled) {
    background: var(
      --vscode-toolbar-hoverBackground,
      color-mix(in srgb, currentColor 14%, transparent)
    );
  }
  .bar .icon:disabled {
    opacity: 0.4;
  }
  .bar button:focus-visible {
    outline: 1px solid var(--vscode-focusBorder, var(--case));
    outline-offset: -1px;
  }
  .icon svg {
    width: 16px;
    height: 16px;
    fill: none;
    stroke: currentColor;
    stroke-width: 1.2;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  .toggle {
    position: relative;
    display: inline-flex;
    gap: 6px;
    align-items: center;
    color: var(--vscode-foreground, var(--eink));
    cursor: pointer;
    user-select: none;
  }
  .toggle input {
    position: absolute;
    opacity: 0;
    width: 1px;
    height: 1px;
    margin: 0;
  }
  .check {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    width: 16px;
    height: 16px;
    box-sizing: border-box;
    border: 1px solid var(--vscode-checkbox-border, var(--boxl));
    border-radius: 3px;
    background: var(--vscode-checkbox-background, var(--ed));
    color: var(--vscode-checkbox-foreground, var(--eink));
  }
  .check svg {
    width: 14px;
    height: 14px;
    fill: none;
    stroke: currentColor;
    stroke-width: 1.6;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  .toggle input:focus-visible + .check {
    outline: 1px solid var(--vscode-focusBorder, var(--case));
    outline-offset: 1px;
  }
  .canvas {
    position: relative;
    flex: 1;
    min-height: 0;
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
