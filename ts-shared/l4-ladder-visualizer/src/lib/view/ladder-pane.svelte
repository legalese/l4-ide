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
  import DeclinedNote from './declined-note.svelte'
  import LookLayer from './look-layer.svelte'
  import ZoomGroup from './zoom-group.svelte'
  import './pane.css'
  import { setLadderActions } from './ladder-context.js'
  import { lampOf } from './verdict.js'
  import { endsDrag, nextBox, type NavDirection } from './nav.js'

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
  /** The long lists of `elem` calls the reader has opened; a new rule closes them. */
  let expanded: ReadonlySet<NodeId> = $state.raw(new Set())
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
      expanded = new Set()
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
      model.stopsAt,
      model.refusesWith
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
      expanded,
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
      // An `elem` call with its items: the node is the box that says the phrase, and its items
      // are drawn beyond it, so that the answer's popover opens under the box, in view however
      // long the list is.
      const cell = n.group?.cell
      return {
        ...common,
        ...(cell
          ? {
              position: { x: n.x, y: n.y + cell.y },
              width: cell.w,
              height: cell.h,
            }
          : {}),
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

  /**
   * "and N more" on a long list opens it, "show fewer" shuts it. The picture grows or shrinks
   * about the middle of the list, so it is moved to keep the list where it was on the screen,
   * and not fitted again: a list of hundreds would shrink everything else to a dot.
   */
  function toggleList(id: NodeId) {
    open = null
    const middle = () => {
      const n = scene?.nodes.find((x) => x.id === id)
      return n ? n.y + n.h / 2 : undefined
    }
    const before = middle()
    const next = new Set(expanded)
    if (!next.delete(id)) next.add(id)
    expanded = next
    const after = middle()
    if (before !== undefined && after !== undefined && after !== before) {
      const v = flow.getViewport()
      void flow.setViewport({ ...v, y: v.y - (after - before) * v.zoom })
    }
    requestAnimationFrame(() => focusNode(nodeId(id)))
  }

  setLadderActions({ activate, unfold, fold, open: openCall, toggleList })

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
    return endsDrag(
      down,
      { x: e.clientX, y: e.clientY, detail: e.detail },
      SLOP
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
  class="l4-ladder l4-pane"
  bind:this={root}
  {onkeydown}
  {onpointerdown}
  {onclickcapture}
  {ondblclick}
>
  <div class="l4-bar">
    <!-- A Cmd/Ctrl-click shows the rule in its file, as on the Exports tab's cards. -->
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
    <span class="l4-bar-spacer"></span>
    {#if showSimplified && simplified}
      <button
        type="button"
        class="l4-bar-text"
        aria-pressed={simplified.on}
        onclick={() => simplified.toggle()}>Simplified</button
      >
    {/if}
    <button
      type="button"
      class="l4-bar-text"
      onclick={() => void change(() => (model.resetBindings(), true))}
      >Reset</button
    >
    <div class="l4-bar-tools" role="toolbar" aria-label="Decision graph">
      {#if model.calls.size > 0}
        <button
          type="button"
          class="l4-bar-icon"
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
        <span class="l4-bar-sep"></span>
      {/if}
      <button
        type="button"
        class="l4-bar-icon"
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
      <span class="l4-bar-sep"></span>
      <ZoomGroup
        onzoomout={() => zoomBy(1 / ZOOM_STEP)}
        onfit={() => fit(200)}
        onzoomin={() => zoomBy(ZOOM_STEP)}
      />
    </div>
  </div>
  {#if model.declined}
    <DeclinedNote sentence={model.declined} />
  {/if}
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
          align={openNode?.kind === 'leaf' && openNode.group
            ? 'start'
            : 'center'}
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
  /* The palette, and the bar's look, are in `pane.css`, shared with the ontology. */
  .l4-ladder {
    display: flex;
    flex-direction: column;
    width: 100%;
    height: 100%;
    min-height: 0;
    font-family: var(--ladder-font);
    color: var(--eink);
    background: var(--ed);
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
