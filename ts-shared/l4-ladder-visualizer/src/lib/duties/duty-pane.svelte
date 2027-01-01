<!--
  The Duty tree tab: a bar with the rule's head and the controls, the tree of its duties, and
  at the foot the timeline of the #TRACE it was opened on, if any (`duty-dock.svelte`). `layoutDuties` places everything
  once; going through the run only recolours it (`paint`), and brings what it is about into view.

  Without a #TRACE the reader decides (`decide.ts`), as on the decision graph: a click on a duty
  asks whether the party did it, a click on a box of an IF whether it holds, a click on a case
  takes it, and a click on a rule that starts again goes round. Y / N / U, the arrow keys and
  ⌘Z / Ctrl+Z are the decision graph's too.
-->
<script module lang="ts">
  import type { DutyTree } from 'jl4-client-rpc'

  export interface Props {
    tree: DutyTree
    /** The file it is of: its name, and where it is. */
    uri: string
    file: string
    /** Show a line of the file, or of one it imports. */
    onreveal?: (line: number, uri: string) => void
    /** Show another #TRACE of the contract. */
    onpicktrace?: (index: number) => void
  }
</script>

<script lang="ts">
  import {
    SvelteFlow,
    ViewportPortal,
    getViewportForBounds,
    useSvelteFlow,
    type Viewport,
  } from '@xyflow/svelte'
  import { onMount, tick, untrack } from 'svelte'
  import type { Measure } from '../view/look.js'
  import { measureIn } from '../view/measure.js'
  import { nextBox, type NavDirection } from '../view/nav.js'
  import FoldAll from '../view/fold-all.svelte'
  import Popover from '../view/popover.svelte'
  import UndoButton from '../view/undo-button.svelte'
  import RuleHead from '../view/rule-head.svelte'
  import ZoomGroup from '../view/zoom-group.svelte'
  import '../view/pane.css'
  import { displayLabel as plain } from '../model/ladder-model.js'
  import AtBox from './at-box.svelte'
  import { guardsOf, type Boxes } from './cases.js'
  import { makeClock } from './clock.js'
  import {
    answer,
    answerBox,
    canPass,
    carried,
    decide,
    goRound,
    isNone,
    NONE,
    placesOf,
    sideOf,
    type Answers,
    type Places,
  } from './decide.js'
  import { layoutDuties, paint, type Item } from './duty-layout.js'
  import {
    dutiesOf,
    dutyModel,
    holdsAt,
    stageAt,
    type NodeOf,
    type Picture,
  } from './duty-model.js'
  import DutyCard, { type Tone, type When } from './duty-card.svelte'
  import DutyDock from './duty-dock.svelte'
  import { sceneOf } from './duty-text.js'
  import EndPill from './end-pill.svelte'
  import Guard from './guard.svelte'
  import Lines from './lines.svelte'
  import Sign from './sign.svelte'

  let { tree, uri, file, onreveal, onpicktrace }: Props = $props()

  const flow = useSvelteFlow()
  const MIN_ZOOM = 0.1
  const ZOOM_STEP = 1.2
  /** Smaller than this a tree cannot be read: it opens on a part of it instead. */
  const READABLE = 0.6
  const START_ZOOM = 0.85

  let root: HTMLDivElement | undefined = $state()
  let measure: Measure | undefined = $state.raw()
  let width = $state(0)
  let height = $state(0)
  let dock = $state(0)
  let folded: ReadonlySet<string> = $state.raw(new Set())
  let picked = $state({ stage: 0, t: 0 })
  let open = $state(false)
  /** The reader has panned or zoomed since the picture was last fitted. */
  let moved = false

  const model = $derived(dutyModel(tree))
  const clock = $derived(makeClock(tree.clock, model.stages[0]?.at ?? 0))
  const stage = $derived(
    Math.max(0, Math.min(picked.stage, model.stages.length - 1))
  )
  const EMPTY: Picture = {
    due: new Map(),
    marks: new Map(),
    tests: new Map(),
    lanes: new Map(),
    boxes: new Map(),
    about: [],
    loose: [],
    ends: new Set(),
  }

  /** A #TRACE says what happened; without one, the reader does. */
  const deciding = $derived(tree.run === null)
  const places = $derived(placesOf(tree.root))
  let answers: Answers = $state.raw(NONE)
  let past: readonly Answers[] = $state.raw([])
  /** What was answered last. */
  let last: number | undefined = $state()
  /** The box whose answers are open, by its name (`boxesOf`). */
  let asked: string | undefined = $state()
  const decided = $derived(
    deciding && !isNone(answers) ? decide(places, answers, last) : undefined
  )

  /** Where the contract stands: as decided, or at the point picked on the timeline. */
  const standing = $derived.by(() => {
    if (decided) return decided
    const s = model.stages[stage]
    return s && { as: s.standing, by: s.by, because: s.because }
  })

  const picture = $derived(
    decided?.picture ?? model.stages[stage]?.picture ?? EMPTY
  )

  /** Room on a card for any point in time of the run. */
  const when = $derived.by(() => {
    const m = measure
    if (!m || !model.stages.length) return 0
    const times = new Set([...model.dues, ...model.stages.map((s) => s.at)])
    let w = 0
    for (const v of times) w = Math.max(w, m(clock.long(v), 'chip'))
    return Math.ceil(w) + 18
  })
  const scene = $derived(
    measure ? layoutDuties({ tree, folded, when, measure }) : undefined
  )
  const look = $derived(paint(tree.root, picture, standing?.as === 'breached'))
  const settled = $derived(!!standing && standing.as !== 'open')
  /** What a breached contract ends in. */
  const breach = $derived(
    standing?.as === 'breached'
      ? [
          'BREACH',
          standing.by && `BY ${plain(standing.by)}`,
          standing.because && `BECAUSE ${plain(standing.because)}`,
        ]
          .filter(Boolean)
          .join(' ')
      : undefined
  )
  const duties = $derived(new Map(dutiesOf(tree.root).map((d) => [d.id, d])))
  const guardAt = (i: { id: number; lane: number }) => {
    const n = places.nodes.get(i.id)
    return n?.kind === 'cases' ? guardsOf(n)[i.lane] : undefined
  }
  const NO_BOXES: Boxes = new Map()
  /** The contract came to these cases, in a run or as decided. */
  const cameTo = (id: number) =>
    (!!decided || tree.run !== null) && look.at.has(id)

  onMount(() => {
    measure = measureIn(root!)
    void document.fonts?.ready.then(() => {
      if (root) measure = measureIn(root)
    })
    void tick().then(() => fit())
  })

  /* ------------------------------------------------------- another tree, or an edit */

  let shown:
    | { uri: string; rule: string | null; trace?: number; places: Places }
    | undefined
  $effect.pre(() => {
    const next = {
      uri,
      rule: tree.rule ?? tree.title,
      trace: tree.run?.index,
      places,
    }
    untrack(() => {
      const same =
        shown !== undefined &&
        shown.uri === next.uri &&
        shown.rule === next.rule
      const { stages } = model
      if (same && shown!.trace === next.trace) {
        // the same run after an edit: where the reader was
        if (!holdsAt(stages, picked.stage, picked.t))
          picked = { stage: stageAt(stages, picked.t), t: picked.t }
      } else {
        // as the run leaves it: what is owed after its last event
        const last = stages.findLastIndex((s) => s.cause !== 'passed')
        picked = { stage: Math.max(0, last), t: stages[last]?.at ?? 0 }
      }
      // the answers stay with what they are about, through an edit of the rule
      const kept = (a: Answers) => carried(shown!.places, a, places)
      answers = same ? kept(answers) : NONE
      past = same ? past.map(kept) : []
      last = asked = undefined
      // a timeline that was not there before starts hidden
      if (!same || shown!.trace === undefined) open = false
      if (!same) {
        folded = new Set()
        moved = false
        if (shown) void tick().then(() => fit())
      } else if (shown!.trace !== next.trace)
        void tick().then(() => (moved ? follow() : fit()))
      shown = next
    })
  })

  /* ---------------------------------------------------------------- pan and zoom */

  /** The tree is seen above the timeline, if there is one. */
  const room = $derived(Math.max(80, height - (model.stages.length ? dock : 0)))

  function fitted(): Viewport | undefined {
    if (!scene || !width || !height) return undefined
    return getViewportForBounds(
      { x: 0, y: 0, width: scene.w, height: scene.h },
      width,
      room,
      MIN_ZOOM,
      1,
      '20px'
    )
  }

  /** Show the whole tree; `all` even when it is then too small to read. */
  function fit(duration = 0, all = false) {
    const v = fitted()
    if (!v) return
    moved = false
    if (all || v.zoom >= READABLE) void flow.setViewport(v, { duration })
    else {
      const start = { x: 20, y: 20, zoom: START_ZOOM }
      void flow.setViewport(seeing(start) ?? start, { duration })
    }
  }

  /** Where a node of the tree is: its card or the folded call it is in, or its box. */
  const boxOf = (id: number) =>
    scene?.shows.get(id) ??
    scene?.items.find((i) => i.id === id && (i.k === 'end' || i.k === 'box'))

  /** What the stage is about. Once the contract is settled that is the end it came to, with
   *  what led there when there is room for both. */
  function subject(zoom: number): readonly Item[] {
    const boxes = picture.about.flatMap((id) => boxOf(id) ?? [])
    const end =
      standing?.as === 'fulfilled'
        ? scene?.end
        : standing?.as === 'breached'
          ? (scene?.items.find(
              (i) =>
                i.k === 'end' &&
                i.text.as === 'breach' &&
                look.reached.has(i.id)
            ) ?? (look.unsaid ? scene?.breach : undefined))
          : undefined
    if (!end) return boxes
    const all = [...boxes, end]
    const span = (from: (b: Item) => number, size: (b: Item) => number) =>
      Math.max(...all.map((b) => from(b) + size(b))) -
      Math.min(...all.map(from))
    const w =
      span(
        (b) => b.x,
        (b) => b.w
      ) * zoom
    const h =
      span(
        (b) => b.y,
        (b) => b.h
      ) * zoom
    return w <= width - 40 && h <= room - 40 ? all : [end]
  }

  type Place = Pick<Item, 'x' | 'y' | 'w' | 'h'>
  /** The view moved so that what the stage is about, or these boxes, are in it; nothing when
   *  they are already. */
  function seeing(
    v: Viewport,
    boxes: readonly Place[] = subject(v.zoom)
  ): Viewport | undefined {
    if (!boxes.length) return undefined
    const x0 = Math.min(...boxes.map((b) => b.x)) * v.zoom
    const x1 = Math.max(...boxes.map((b) => b.x + b.w)) * v.zoom
    const y0 = Math.min(...boxes.map((b) => b.y)) * v.zoom
    const y1 = Math.max(...boxes.map((b) => b.y + b.h)) * v.zoom
    const M = 20
    // one side at a time: in view it stays, else it goes to the middle, or to its start
    // when there is more of it than fits; and not past the edge of a tree that does not fit
    const along = (
      at: number,
      a: number,
      b: number,
      size: number,
      of: number
    ) => {
      if (a + at >= M && b + at <= size - M) return at
      const to = b - a <= size - M * 2 ? size / 2 - (a + b) / 2 : M * 2 - a
      const least = size - M - of * v.zoom
      return least >= M ? to : Math.max(least, Math.min(M, to))
    }
    const x = along(v.x, x0, x1, width, scene!.w)
    const y = along(v.y, y0, y1, room, scene!.h)
    return x === v.x && y === v.y ? undefined : { x, y, zoom: v.zoom }
  }

  function follow(boxes?: readonly Place[]) {
    const v = seeing(flow.getViewport(), boxes)
    if (!v) return
    moved = true
    void flow.setViewport(v, { duration: 300 })
  }

  function zoomBy(factor: number) {
    moved = true
    void flow.setZoom(flow.getZoom() * factor, { duration: 150 })
  }

  $effect(() => {
    void width
    void height
    untrack(() => {
      if (!moved) fit()
    })
  })

  async function pick(to: number, t: number) {
    picked = { stage: to, t }
    open = true
    await tick()
    follow()
  }

  async function setOpen(to: boolean) {
    open = to
    if (!to) return
    await tick()
    follow()
  }

  /* -------------------------------------------------------------------- deciding */

  function change(next: Answers, about?: number) {
    past = [...past, answers]
    answers = next
    last = about
    asked = undefined
    void tick().then(() => follow())
  }
  function undo() {
    const before = past.at(-1)
    if (!before) return
    past = past.slice(0, -1)
    answers = before
    last = asked = undefined
    void tick().then(() => follow())
  }
  /** The party did it, or did not, or (`null`) that is open again. */
  function say(id: number, did: boolean | null) {
    const d = duties.get(id)
    if (!d) return
    if (did === false && !canPass(d)) return
    if (did === saidOf(id)) asked = undefined
    else {
      const to = did === null ? null : sideOf(d, did)
      change(answer(places, answers, id, to), id)
    }
  }
  /** Take this case, or leave the cases open again. */
  function take(id: number, lane: number) {
    const taken = decided?.picture.lanes.get(id) === lane
    change(answer(places, answers, id, taken ? null : lane), id)
  }
  /** Whether a box of an IF's conditions holds, as far as that is known. */
  const holdsIn = (id: number, says: string): boolean | null =>
    picture.boxes.get(id)?.get(says) ?? null
  function sayBox(id: number, says: string, holds: boolean | null) {
    if (holds === holdsIn(id, says)) asked = undefined
    else change(answerBox(places, answers, id, says, holds), id)
  }
  /** What was said of a duty the contract came to. */
  function saidOf(id: number): boolean | null {
    const d = duties.get(id)
    if (!d || !picture.marks.has(id)) return null
    return answers.sides.get(id) === sideOf(d, true)
  }
  /** What can be decided, each with the name it has on the page and where it is: `id` of a
   *  duty, `id/lane` of a case, `id/lane/box` of a box of a case's condition. */
  type Box = { readonly name: string } & Place
  function boxesOf(i: Item): Box[] {
    const { id, x, y, w, h } = i
    if (i.k === 'card') return [{ name: `${id}`, x, y, w, h }]
    if (i.k !== 'case') return []
    const g = i.lines ? undefined : guardAt(i)
    if (!g || !measure) return [{ name: `${id}/${i.lane}`, x, y, w, h }]
    const small = { lit: false, bare: true }
    return sceneOf(g.fn, new Map(), small, measure).nodes.map((n) => ({
      name: `${id}/${i.lane}/${n.id}`,
      x: x + n.x,
      y: y + n.y,
      w: n.w,
      h: n.h,
    }))
  }
  /** What a box asks, what was said of it, and what an answer does. */
  interface Question {
    readonly duty?: NodeOf<'duty'>
    readonly label: string
    readonly was: boolean | null
    readonly canDeny: boolean
    readonly say: (to: boolean | null) => void
  }
  function questionOf(name: string): Question | undefined {
    const [id, lane, box] = name.split('/').map(Number) as [number, ...number[]]
    const duty = duties.get(id)
    if (duty)
      return {
        duty,
        label:
          `${plain(duty.party)} DOES ${plain(duty.action)} ${duty.inputs.map(plain).join(' ')}`.trim(),
        was: saidOf(id),
        canDeny: canPass(duty),
        say: (to) => say(id, to),
      }
    const says =
      lane === undefined || box === undefined
        ? undefined
        : guardAt({ id, lane })?.says.get(box)
    return says === undefined
      ? undefined
      : {
          label: says,
          was: holdsIn(id, says),
          canDeny: true,
          say: (to) => sayBox(id, says, to),
        }
  }
  const question = $derived(asked === undefined ? undefined : questionOf(asked))
  const askedBox = $derived(
    asked === undefined
      ? undefined
      : scene?.items
          .filter((i) => i.id === parseInt(asked!))
          .flatMap(boxesOf)
          .find((b) => b.name === asked)
  )
  const ask = (name: string) => (asked = asked === name ? undefined : name)

  const ARROWS: Record<string, NavDirection> = {
    ArrowLeft: 'left',
    ArrowRight: 'right',
    ArrowUp: 'up',
    ArrowDown: 'down',
  }
  function onkeydown(e: KeyboardEvent) {
    if (!deciding) return
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'z') {
      e.preventDefault()
      undo()
      return
    }
    if (e.metaKey || e.ctrlKey || e.altKey) return
    if (e.key === 'Escape') {
      asked = undefined
      return
    }
    const on = (e.target as HTMLElement).closest<HTMLElement>('[data-box]')
      ?.dataset.box
    const dir = ARROWS[e.key]
    if (dir) {
      e.preventDefault()
      const boxes = (scene?.items ?? []).flatMap(boxesOf)
      const to = nextBox(
        boxes.map((b) => ({ ...b, id: b.name, width: b.w, height: b.h })),
        on,
        dir
      )
      const next = boxes.find((b) => b.name === to)
      if (!next) return
      root
        ?.querySelector<HTMLElement>(`[data-box="${next.name}"]`)
        ?.focus({ preventScroll: true })
      follow([next])
      return
    }
    const name = asked ?? on
    const q = name === undefined ? undefined : questionOf(name)
    if (!q) return
    const k = e.key.toLowerCase()
    if (k === 'y' || k === 'n' || k === 'u') {
      e.preventDefault()
      if (k !== 'n' || q.canDeny) q.say(k === 'u' ? null : k === 'y')
    } else if (
      (e.key === 'Enter' || e.key === ' ') &&
      (e.target as HTMLElement).dataset.box === name
    ) {
      e.preventDefault()
      ask(name!)
    }
  }

  // A drag of more than a few pixels is a pan, so one that ends on a box does not decide it.
  let down: { x: number; y: number } | undefined
  const SLOP = 3
  function onclickcapture(e: MouseEvent) {
    if (
      !e.detail ||
      !down ||
      (Math.abs(e.clientX - down.x) <= SLOP &&
        Math.abs(e.clientY - down.y) <= SLOP)
    )
      return
    e.stopPropagation()
    e.preventDefault()
  }

  /* --------------------------------------------------------------------- folding */

  const anyFolded = $derived(folded.size > 0)
  /** Fold a call to one box, or open it, keeping its corner where it is. */
  async function toggle(id: number) {
    const key = scene?.calls.get(id)
    if (key === undefined) return
    const next = new Set(folded)
    if (!next.delete(key)) next.add(key)
    const at = scene?.items.find((i) => i.id === id)
    folded = next
    await tick()
    const to = scene?.items.find((i) => i.id === id)
    if (!at || !to) return
    const v = flow.getViewport()
    moved = true
    void flow.setViewport({
      x: v.x + (at.x - to.x) * v.zoom,
      y: v.y + (at.y - to.y) * v.zoom,
      zoom: v.zoom,
    })
  }
  async function foldAll() {
    folded = anyFolded ? new Set() : new Set(scene?.calls.values())
    await tick()
    fit(200)
  }

  /* --------------------------------------------------------------------- colours */

  function toneOf(id: number): Tone | undefined {
    return picture.due.has(id) ? 'now' : picture.marks.get(id)?.as
  }
  function whenOf(id: number): When | undefined {
    const due = picture.due.get(id)
    if (due !== undefined)
      return due === null
        ? undefined
        : { text: clock.long(due), sign: 'due', at: false }
    const mark = picture.marks.get(id)
    if (mark?.at === undefined) return undefined
    return {
      text: clock.long(mark.at),
      sign: mark.as === 'done' ? 'yes' : mark.as === 'missed' ? 'no' : 'due',
      at: !mark.passed,
    }
  }
  /** An arrow the contract went along, or one it did not. */
  function wayOf(i: Item & { k: 'arrow' | 'label' }): string {
    const { side } = i
    if (look.off.has(i.id)) return 'off'
    // from a group, a call or a box: only what leads to an end of the contract does
    if (typeof side !== 'number' && !duties.has(i.id)) {
      if (side === 'hence' && standing?.as === 'fulfilled') return 'yes'
      if (side === 'lest' && look.unsaid && look.lost.has(i.id)) return 'no'
      return settled ? 'off' : ''
    }
    if (typeof side === 'number')
      return look.shut.has(`${i.id}/${side}`)
        ? 'off'
        : cameTo(i.id) && picture.lanes.get(i.id) === side
          ? 'yes'
          : ''
    const mark = picture.due.has(i.id) ? undefined : picture.marks.get(i.id)
    if (!mark) return ''
    if ((mark.to === 'breach' ? 'lest' : mark.to) !== side) return 'off'
    return mark.as === 'missed' ? 'no' : 'yes'
  }

  function onduty(e: MouseEvent, id: number) {
    const d = duties.get(id)
    if (e.metaKey || e.ctrlKey) {
      if (d && d.line !== null) onreveal?.(d.line, d.file ?? uri)
    } else if (deciding) ask(`${id}`)
  }
  const said = (id: number) => {
    const s = saidOf(id)
    return s === null ? 'not answered' : s ? 'yes' : 'no'
  }

  const trace = $derived(tree.traces.find((t) => t.index === tree.run?.index))
  const place = (line: number | null | undefined) =>
    line == null ? file : `${file}:${line}`
  /** A case that cannot be the one any more. That an IF's condition does not hold is shown in
   *  its boxes: only what comes after the case taken fades. */
  const isShut = (i: Item & { k: 'case' }) =>
    look.shut.has(`${i.id}/${i.lane}`) &&
    (i.lines !== null || i.lane > (picture.lanes.get(i.id) ?? Infinity))
  const isCall = (id: number) => scene?.calls.has(id) ?? false
  type Panel = Item & { k: 'panel' }
  const panelTone = (p: Panel) =>
    p.as === 'call' && look.live.has(p.id) ? 'live' : ''
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div
  class="l4-pane duty-pane"
  bind:this={root}
  {onkeydown}
  {onclickcapture}
  onpointerdowncapture={(e) => (down = { x: e.clientX, y: e.clientY })}
>
  <div class="l4-bar">
    <RuleHead
      head={tree.title}
      onreveal={tree.line !== null && onreveal
        ? () => onreveal(tree.line!, tree.file ?? uri)
        : undefined}
    />
    <span class="standing" role="status" aria-live="polite">
      {#if standing?.as === 'fulfilled' || breach}
        <!-- to be seen in the tree -->
        <span class="sr-only">{breach ?? 'FULFILLED'}</span>
      {:else}
        {#each picture.loose as o, i (i)}
          <span class="loose"
            >{plain(o.party)}
            <b>{o.modal}</b>
            {plain(o.action)}
            {o.inputs.map(plain).join(' ')}
            {#if o.due !== null}<Sign as="due" />
              {clock.long(o.due)}{/if}</span
          >
        {/each}
      {/if}
    </span>
    <span class="l4-bar-spacer"></span>
    {#if deciding}
      <button
        type="button"
        class="l4-bar-text"
        disabled={isNone(answers)}
        onclick={() => change(NONE)}>Reset</button
      >
    {/if}
    {#if trace && tree.traces.length > 1}
      <select
        class="l4-bar-text trace"
        aria-label="#TRACE"
        title="#TRACE"
        value={trace.index}
        onchange={(e) => {
          onpicktrace?.(Number(e.currentTarget.value))
          // it names the one on screen, until the other one is
          e.currentTarget.value = String(trace.index)
        }}
      >
        {#each tree.traces as t (t.index)}
          <option value={t.index}>{place(t.line)}</option>
        {/each}
      </select>
    {:else if trace && trace.line !== null}
      <button
        type="button"
        class="l4-bar-text"
        title="#TRACE"
        onclick={() => onreveal?.(trace.line!, uri)}>{place(trace.line)}</button
      >
    {/if}
    <div class="l4-bar-tools" role="toolbar" aria-label="Duty tree">
      {#if scene && scene.calls.size > 0}
        <FoldAll folded={anyFolded} ontoggle={() => void foldAll()} />
        <span class="l4-bar-sep"></span>
      {/if}
      {#if deciding}
        <UndoButton disabled={!past.length} onundo={undo} />
        <span class="l4-bar-sep"></span>
      {/if}
      <ZoomGroup
        onzoomout={() => zoomBy(1 / ZOOM_STEP)}
        onfit={() => fit(200, true)}
        onzoomin={() => zoomBy(ZOOM_STEP)}
      />
    </div>
  </div>
  <div class="canvas" bind:clientWidth={width} bind:clientHeight={height}>
    {#if scene && measure && width && height}
      <SvelteFlow
        nodes={[]}
        edges={[]}
        initialViewport={fitted() ?? { x: 20, y: 20, zoom: 1 }}
        minZoom={MIN_ZOOM}
        maxZoom={2.5}
        nodesDraggable={false}
        nodesConnectable={false}
        elementsSelectable={false}
        panOnScroll={true}
        zoomOnScroll={false}
        zoomActivationKey={['Meta', 'Control']}
        zoomOnDoubleClick={false}
        proOptions={{ hideAttribution: true }}
        oninit={() => fit()}
        onmovestart={(event) => {
          // only the reader's own pan or zoom counts; fitting the picture has no event
          if (event) moved = true
        }}
        onpaneclick={() => (asked = undefined)}
      >
        <ViewportPortal target="back">
          <div
            class="tree"
            style:width="{scene.w}px"
            style:height="{scene.h}px"
          >
            {#each scene.items as i, n (n)}
              {#if i.k === 'arrow'}
                {@const way = wayOf(i)}
                <svg
                  class="arrow {way}"
                  class:lest={i.side === 'lest'}
                  aria-hidden="true"
                  style:left="{i.x}px"
                  style:top="{i.y}px"
                >
                  {#if i.down}
                    <path class="shaft" d="M0 0V{i.h - 6}" />
                    <path class="tip" d="M-4.5 {i.h - 8}H4.5L0 {i.h}Z" />
                  {:else}
                    <path class="shaft" d="M0 0H{i.w - 6}" />
                    <path class="tip" d="M{i.w - 8} -4.5V4.5L{i.w} 0Z" />
                  {/if}
                </svg>
              {:else if i.k === 'fork'}
                {@const shut = look.shut.has(`${i.id}/${i.lane}`)}
                <svg
                  class="fork"
                  class:on={cameTo(i.id) && !shut}
                  class:shut
                  class:off={look.off.has(i.id)}
                  aria-hidden="true"
                  style:left="{i.x}px"
                  style:top="{i.y}px"><path d={i.d} /></svg
                >
              {:else if i.k === 'start'}
                <div
                  class="item start"
                  class:on={cameTo(i.id)}
                  class:off={look.off.has(i.id)}
                  style:left="{i.x}px"
                  style:top="{i.y}px"
                ></div>
              {:else}
                <div
                  class="item {i.k}"
                  class:off={i.k === 'label'
                    ? wayOf(i) === 'off'
                    : i === scene.end
                      ? standing?.as === 'breached'
                      : i === scene.breach
                        ? settled && !look.unsaid
                        : look.off.has(i.id) || (i.k === 'case' && isShut(i))}
                  style:left="{i.x}px"
                  style:top="{i.y}px"
                  style:width="{i.w}px"
                  style:height="{i.h}px"
                >
                  {#if i.k === 'card'}
                    <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_tabindex -->
                    <div
                      class="hold"
                      class:deciding
                      role={deciding ? 'button' : 'presentation'}
                      tabindex={deciding ? 0 : undefined}
                      aria-label={deciding
                        ? `${i.card.label}, ${said(i.id)}`
                        : undefined}
                      aria-expanded={deciding ? asked === `${i.id}` : undefined}
                      data-box={i.id}
                      onclick={(e) => onduty(e, i.id)}
                    >
                      <DutyCard
                        card={i.card}
                        tone={toneOf(i.id)}
                        when={whenOf(i.id)}
                        tests={picture.tests.get(i.id)}
                        decided={deciding && picture.marks.has(i.id)}
                        {measure}
                      />
                    </div>
                  {:else if i.k === 'end'}
                    <EndPill
                      text={i.text}
                      reached={standing && i === scene.end
                        ? standing.as === 'fulfilled'
                        : i === scene.breach
                          ? look.unsaid
                          : look.reached.has(i.id)}
                    />
                  {:else if i.k === 'label'}
                    {@const way = wayOf(i)}
                    <span class="way {way === 'off' ? '' : way}">{i.side}</span>
                  {:else if i.k === 'word'}
                    <span class="join">{i.text}</span><span class="rule"></span>
                  {:else if i.k === 'case'}
                    {@const g = i.lines ? undefined : guardAt(i)}
                    {#if g}
                      <Guard
                        guard={g}
                        boxes={picture.boxes.get(i.id) ?? NO_BOXES}
                        lit={cameTo(i.id) && !isShut(i)}
                        done={picture.lanes.has(i.id)}
                        {measure}
                        ask={deciding
                          ? {
                              name: (box) => `${i.id}/${i.lane}/${box}`,
                              open: asked,
                              onask: ask,
                            }
                          : undefined}
                      />
                    {:else if deciding}
                      {@const taken = picture.lanes.get(i.id) === i.lane}
                      <button
                        type="button"
                        class="chip"
                        class:taken
                        aria-pressed={taken}
                        data-box="{i.id}/{i.lane}"
                        onclick={() => take(i.id, i.lane)}
                        ><Lines lines={i.lines ?? []} /></button
                      >
                    {:else}
                      <div
                        class="chip"
                        class:taken={picture.lanes.get(i.id) === i.lane}
                      >
                        <Lines lines={i.lines ?? []} />
                      </div>
                    {/if}
                  {:else if i.k === 'box'}
                    {@const here = decided?.again.has(i.id) ?? false}
                    {@const acts = i.as === 'folded' || here}
                    <svelte:element
                      this={acts ? 'button' : 'div'}
                      type={acts ? 'button' : undefined}
                      role={acts ? undefined : 'presentation'}
                      class="callbox {i.as}"
                      class:live={look.live.has(i.id) || here}
                      class:lost={look.lost.has(i.id)}
                      title={look.lost.has(i.id) ? breach : undefined}
                      aria-expanded={i.as === 'folded' ? false : undefined}
                      onclick={() => {
                        if (i.as === 'folded') void toggle(i.id)
                        else if (here) change(goRound(places, answers, i.id))
                      }}
                    >
                      {#if i.as === 'again'}<Sign as="again" />{/if}
                      <span><Lines lines={i.lines} /></span>
                      {#if i.as === 'folded'}
                        <svg class="fold" viewBox="0 0 16 16" aria-hidden="true"
                          ><circle cx="8" cy="8" r="6.5" /><path
                            d="M5 8h6M8 5v6"
                          /></svg
                        >
                      {/if}
                    </svelte:element>
                  {:else}
                    <div class="group {i.as} {panelTone(i)}"></div>
                    {#if i.as === 'call' && isCall(i.id)}
                      <button
                        type="button"
                        class="heading"
                        aria-expanded="true"
                        onclick={() => void toggle(i.id)}
                      >
                        <span><Lines lines={i.name} /></span>
                        <svg class="fold" viewBox="0 0 16 16" aria-hidden="true"
                          ><circle cx="8" cy="8" r="6.5" /><path
                            d="M5 8h6"
                          /></svg
                        >
                      </button>
                    {:else if i.name.length}
                      <div class="heading">
                        <span><Lines lines={i.name} /></span>
                      </div>
                    {/if}
                  {/if}
                </div>
              {/if}
            {/each}
          </div>
        </ViewportPortal>
        {#if question && askedBox}
          {@const { duty, label, was, canDeny, say } = question}
          <AtBox box={askedBox} {width} {height}>
            <Popover {label}>
              {#snippet title()}
                {#if duty}
                  {@const inputs = duty.inputs.map(plain).join(' ')}
                  {plain(duty.party)} <span class="does">DOES</span>
                  {plain(duty.action)}
                  {#if inputs}<span class="inputs">{inputs}</span>{/if}
                {:else}{label}{/if}
              {/snippet}
              <div class="answers">
                <button
                  type="button"
                  aria-pressed={was === true}
                  onclick={() => say(true)}>Yes <kbd>Y</kbd></button
                >
                {#if canDeny}
                  <button
                    type="button"
                    aria-pressed={was === false}
                    onclick={() => say(false)}>No <kbd>N</kbd></button
                  >
                {/if}
                <button
                  type="button"
                  aria-pressed={was === null}
                  onclick={() => say(null)}>Not sure</button
                >
              </div>
            </Popover>
          </AtBox>
        {/if}
      </SvelteFlow>
      {#if model.stages.length}
        <DutyDock
          {model}
          {clock}
          {measure}
          {width}
          room={height}
          {stage}
          t={picked.t}
          {open}
          onpick={(s, t) => void pick(s, t)}
          onopen={(o) => void setOpen(o)}
          bind:height={dock}
        />
      {:else if tree.run?.failed}
        <div class="failed"><Sign as="no" /> {tree.run.failed}</div>
      {/if}
    {/if}
  </div>
</div>

<style>
  .duty-pane {
    display: flex;
    flex-direction: column;
    width: 100%;
    height: 100%;
    min-height: 0;
    font-family: var(--ladder-font);
    font-size: 13px;
    color: var(--eink);
    background: var(--ed);
    /* text in the colours of the picture, darker than its lines so that it can be read */
    --yes-ink: light-dark(#12673f, #6fe0a6);
    --no-ink: light-dark(#a82c1a, #ff9d8a);
    --case-ink: light-dark(#2450a8, #a5c2ff);
  }
  .canvas {
    position: relative;
    flex: 1;
    min-height: 0;
    overflow: hidden;
  }
  .trace {
    max-width: 260px;
  }
  .trace option {
    color: var(--vscode-dropdown-foreground, var(--eink));
    background: var(--vscode-dropdown-background, var(--ed));
  }
  .trace:hover {
    background: var(--bar-hover);
  }
  .tree {
    position: relative;
    user-select: none;
  }
  .item,
  .arrow {
    position: absolute;
    transition: opacity 200ms ease;
  }
  .off {
    opacity: 0.42;
  }
  .hold {
    height: 100%;
    pointer-events: all;
  }
  :global(:root.nav-key) .hold:hover,
  .hold.deciding {
    cursor: pointer;
  }
  .hold.deciding {
    border-radius: 8px;
  }
  .hold.deciding:hover > :global(.duty-card) {
    outline: 1px solid var(--boxl);
  }
  .hold:focus-visible {
    outline: 3px solid var(--case);
    outline-offset: 1px;
  }
  .does {
    font-size: 11px;
    font-weight: 700;
  }
  .inputs {
    font-family: var(--vscode-editor-font-family, monospace);
    font-size: 12px;
    font-weight: 400;
  }
  .standing {
    min-width: 0;
    overflow: hidden;
    font-size: 12px;
    white-space: nowrap;
    text-overflow: ellipsis;
  }
  .standing b {
    font-weight: 700;
  }
  .loose + .loose {
    margin-left: 16px;
  }
  .sr-only {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  .arrow {
    width: 1px;
    height: 1px;
    overflow: visible;
    fill: none;
    stroke: var(--boxl);
  }
  .shaft {
    stroke-width: 1.75;
    stroke-linecap: round;
  }
  .lest .shaft {
    stroke-dasharray: 5 5;
  }
  .tip {
    stroke: none;
    fill: var(--boxl);
  }
  .arrow.yes {
    stroke: var(--yes);
  }
  .arrow.yes .tip {
    fill: var(--yes);
  }
  .arrow.no {
    stroke: var(--no);
  }
  .arrow.no .tip {
    fill: var(--no);
  }
  .arrow.yes .shaft,
  .arrow.no .shaft {
    stroke-width: 2.5;
  }
  .way {
    font-size: 12px;
    line-height: 16px;
    white-space: nowrap;
    color: var(--emut);
  }
  .way.yes {
    color: var(--yes-ink);
  }
  .way.no {
    color: var(--no-ink);
  }
  .word {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .join {
    font-size: 12px;
    font-weight: 600;
    color: var(--emut);
  }
  .rule {
    flex: 1;
    height: 1px;
    background: var(--eline);
  }
  /* as on the decision graph */
  .fork {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: visible;
    fill: none;
    stroke: var(--wire);
    stroke-width: 2;
    stroke-linecap: round;
    transition: opacity 200ms ease;
  }
  .fork.on {
    z-index: 1;
    stroke: var(--on);
    stroke-width: 3.5;
  }
  .fork.shut {
    stroke-dasharray: 2 5;
    opacity: 0.7;
  }
  .fork.off {
    opacity: 0.42;
  }
  .start {
    z-index: 1;
    width: 10px;
    height: 10px;
    border-radius: 50%;
    background: var(--wire);
  }
  .start.on {
    background: var(--on);
  }
  .case {
    z-index: 2;
  }
  .chip {
    height: 100%;
    box-sizing: border-box;
    padding: 3px 11.5px;
    line-height: 17px;
    color: var(--case);
    background: var(--ed);
    border: 1.5px solid var(--case);
    border-radius: 13px;
  }
  button.chip {
    width: 100%;
    margin: 0;
    font: inherit;
    line-height: 17px;
    text-align: left;
    pointer-events: all;
    cursor: pointer;
  }
  button.chip:hover {
    border-width: 2.5px;
    padding: 2px 10.5px;
  }
  .chip.taken {
    color: var(--oncase);
    background: var(--case);
  }
  .chip.taken :global(*) {
    color: inherit;
  }
  .group {
    height: 100%;
    box-sizing: border-box;
    background: var(--grp);
    border: 1px solid var(--eline);
    border-radius: 10px;
  }
  /* beside the line that comes in */
  .cases + .heading {
    left: 30px;
    top: 14px;
  }
  .group.cases {
    background: var(--casebg);
    border-color: color-mix(in srgb, var(--case) 50%, transparent);
  }
  .group.call {
    background: none;
    border: 1.5px dashed var(--boxl);
  }
  .group.call.live {
    border-color: var(--case);
  }
  .heading {
    position: absolute;
    left: 12px;
    top: 9px;
    display: flex;
    align-items: center;
    gap: 6px;
    margin: 0;
    padding: 3px 6px;
    font: inherit;
    line-height: 17px;
    text-align: left;
    color: inherit;
    background: none;
    border: 0;
    border-radius: 5px;
  }
  button.heading {
    pointer-events: all;
    cursor: pointer;
  }
  button.heading:hover {
    background: var(--bar-hover);
  }
  .fold {
    width: 16px;
    height: 16px;
    flex: none;
    fill: var(--ed);
    stroke: var(--emut);
    stroke-width: 1.3;
    stroke-linecap: round;
  }
  .callbox {
    display: flex;
    align-items: center;
    gap: 6px;
    width: 100%;
    height: 100%;
    box-sizing: border-box;
    margin: 0;
    padding: 6px 12px;
    font: inherit;
    line-height: 17px;
    text-align: left;
    color: inherit;
    background: var(--box);
    border: 1px solid var(--boxl);
    border-radius: 8px;
  }
  .callbox > span {
    flex: 1;
  }
  .callbox.again {
    border-color: var(--case);
  }
  .callbox.again > :global(.sign) {
    color: var(--case-ink);
  }
  .callbox.folded {
    pointer-events: all;
    border-style: dashed;
    cursor: pointer;
  }
  button.callbox.again {
    pointer-events: all;
    cursor: pointer;
  }
  .callbox.again.live {
    background: var(--casebg);
    box-shadow: inset 0 0 0 1px var(--case);
  }
  .callbox.folded:hover {
    border-color: var(--emut);
  }
  .callbox.other.live,
  .callbox.folded.live,
  .callbox.lost {
    background: var(--casebg);
    border: 2px solid var(--case);
    padding: 5px 11px;
  }
  .callbox.lost {
    background: var(--nobg);
    border-color: var(--no);
  }
  button:focus-visible {
    outline: 2px solid var(--case);
    outline-offset: 1px;
  }
  .failed {
    position: absolute;
    left: 12px;
    right: 12px;
    bottom: 12px;
    font-size: 12px;
    color: var(--no-ink);
  }
  @media (prefers-reduced-motion: reduce) {
    .item,
    .arrow {
      transition: none;
    }
  }
</style>
