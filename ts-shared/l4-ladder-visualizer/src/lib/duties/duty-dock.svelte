<!--
  The timeline of a run, at the foot of the duty tree, which shows what is owed at the point in
  time picked on it. Hidden, it is the line with the one name that led there. A click anywhere on
  it picks that point and opens it: every name there is room for, and a field for the point.

  The wheel zooms the line around the pointer, a sideways swipe (or Shift and the wheel) scrolls
  it. On the point itself: the arrow keys move it, + - and 0 zoom, Enter opens.
-->
<script lang="ts">
  import { slide } from 'svelte/transition'
  import { displayLabel } from '../model/ladder-model.js'
  import type { Measure } from '../view/look.js'
  import { FIELD, type Clock } from './clock.js'
  import { owedOf, stageAt, type DutyModel } from './duty-model.js'
  import { isWhole, LINE, stopOf, timeline } from './timeline.js'
  import Sign from './sign.svelte'

  interface Props {
    model: DutyModel
    clock: Clock
    measure: Measure
    /** The size of the pane it is in. */
    width: number
    room: number
    /** The stage shown, and the point in time picked in it. */
    stage: number
    t: number
    open: boolean
    onpick: (stage: number, t: number) => void
    onopen: (open: boolean) => void
    /** How much of the pane it takes. */
    height?: number
  }
  let {
    model,
    clock,
    measure,
    width,
    room,
    stage,
    t,
    open,
    onpick,
    onopen,
    height = $bindable(0),
  }: Props = $props()

  /** Under the names: the line, the clock and the deadlines. */
  const FOOT = 60
  const BAR = 35
  const CLOSED = 98

  const stages = $derived(model.stages)
  const now = $derived(stages[stage]!)
  const whole = $derived(isWhole(clock.kind, model))
  const line = $derived(
    timeline({
      clock,
      whole,
      start: stages[0]!.at,
      events: model.events,
      dues: model.dues,
      until: stopOf(stages, stages.length - 1, whole, clock.kind),
      width,
      measure,
    })
  )

  let zoom = $state(1)
  let scroll = $state(0)
  let lane: HTMLDivElement | undefined = $state()
  /** Where to scroll to once the line has its new width. */
  let want: number | null = null
  const z = $derived(Math.max(line.minZoom, Math.min(line.maxZoom, zoom)))

  /** Room for all the names, with the values of the one picked; the tree keeps the most of it. */
  const namesHeight = $derived(
    Math.max(22, Math.min(line.height, 220, room * 0.3))
  )

  /* ------------------------------------------------------------------- the names */

  const picked = (i: number) =>
    model.events[i]!.stage === stage && Math.abs(model.events[i]!.at - t) < 1e-7
  const ledHere = $derived(model.events.findLastIndex((e) => e.stage <= stage))
  const names = $derived(
    open
      ? line.names(
          z,
          scroll,
          t,
          namesHeight,
          ledHere >= 0 && picked(ledHere) ? ledHere : undefined
        )
      : ledHere < 0
        ? []
        : [
            line.name(
              ledHere,
              z,
              scroll,
              Math.max(20, room * 0.3),
              picked(ledHere)
            ),
          ]
  )

  const strip = $derived(
    open
      ? 14 + namesHeight + 10 + FOOT
      : Math.max(CLOSED, FOOT + 10 + (names[0]?.h ?? 0) + 8)
  )
  $effect(() => {
    height = strip + (open ? BAR : 0)
  })

  /* ---------------------------------------------------------------- moving in time */

  const stop = (i: number) => stopOf(stages, i, whole, clock.kind)
  const later = $derived(t > stop(stage) + 1e-7)
  const before = $derived(later ? stage : stage - 1)

  function pick(i: number, v: number, follow = true) {
    onpick(i, v)
    if (follow) glide(v)
  }
  const pickAt = (v: number, follow = false) =>
    pick(stageAt(stages, v), v, follow)

  let draft: string | null = $state(null)
  const field = $derived(draft ?? clock.toField(t))
  function jump(text: string) {
    draft = text
    const v = clock.fromField(text)
    // far enough for any contract, and no further than a date can be written
    if (v >= line.start - 1e-7 && v < line.start + 4e6)
      pickAt(model.run?.more ? Math.min(v, line.end) : v, true)
  }

  /* -------------------------------------------------------------- zoom and scroll */

  const left = () => want ?? lane?.scrollLeft ?? 0
  const clampLeft = (v: number, zoom: number) =>
    Math.max(0, Math.min(line.width(zoom) - width, v))

  $effect(() => {
    void line.width(z)
    if (want === null || !lane) return
    lane.scrollLeft = want
    want = null
  })

  function zoomTo(next: number, px: number) {
    const to = Math.max(line.minZoom, Math.min(line.maxZoom, next))
    const v = line.start + (left() + px - LINE.LEFT) / unit(z)
    scrollTo(clampLeft(LINE.LEFT + (v - line.start) * unit(to) - px, to), to)
  }
  function scrollTo(left: number, to: number) {
    scroll = left
    // the line has its new width only after this
    if (to !== z || !lane) want = left
    else {
      want = null
      lane.scrollLeft = left
    }
    zoom = to
  }
  const unit = (zoom: number) => line.x(line.start + 1, zoom) - LINE.LEFT
  /** Where the point picked is in the view, or the middle when it is not in it. */
  const held = () => {
    const p = line.x(Math.min(t, line.end), z) - left()
    return p > 0 && p < width ? p : width / 2
  }

  /** Scroll until a point in time is in view, when it is not. */
  function glide(v: number) {
    if (!lane) return
    const p = line.x(Math.min(v, line.end), z)
    const s = left()
    if (p > s + 40 && p < s + width - 160) return
    lane.scrollTo({
      left: clampLeft(p - width / 2, z),
      behavior: still() ? 'auto' : 'smooth',
    })
  }
  const still = () => matchMedia('(prefers-reduced-motion: reduce)').matches

  function onwheel(e: WheelEvent) {
    // a name that there is not enough room for, with its values
    const name = (e.target as HTMLElement).closest('.name')
    if (name && !e.ctrlKey && name.scrollHeight > name.clientHeight + 1) return
    // sideways the browser scrolls it
    if (!e.ctrlKey && Math.abs(e.deltaX) > Math.abs(e.deltaY)) return
    e.preventDefault()
    if (e.shiftKey && !e.ctrlKey) {
      lane!.scrollLeft += e.deltaY
      return
    }
    const by = e.deltaY * (e.deltaMode === 1 ? 16 : 1)
    const dy = Math.max(-120, Math.min(120, by))
    zoomTo(
      z * Math.exp(-dy * (e.ctrlKey ? 0.01 : 0.003)),
      e.clientX - lane!.getBoundingClientRect().left
    )
  }
  // a handler that may keep the page from scrolling has to be attached by hand
  $effect(() => {
    const el = lane
    if (!el) return
    el.addEventListener('wheel', onwheel, { passive: false })
    return () => el.removeEventListener('wheel', onwheel)
  })

  let settling: ReturnType<typeof setTimeout> | undefined
  /** Which names show depends on where the line is scrolled to. While they all show they
   *  are worked out once it comes to rest, so that they do not jump under the pointer. */
  function onscroll() {
    const s = lane!.scrollLeft
    clearTimeout(settling)
    if (!open || Math.abs(s - scroll) > width * 0.7) scroll = s
    else settling = setTimeout(() => (scroll = lane?.scrollLeft ?? 0), 80)
  }

  /* ------------------------------------------------------------------- the line */

  const x = (v: number) => line.x(Math.min(v, line.end), z)
  const seen = (v: number) => {
    const p = line.x(v, z)
    return p > scroll - width && p < scroll + 2 * width
  }
  const lastEvent = $derived(
    model.events.reduce((m, e) => Math.max(m, e.at), line.start)
  )
  const ticks = $derived(line.ticks(z, scroll))
  const dots = $derived(
    model.events
      .map((e, i) => ({ e, i }))
      .filter(({ e }) => seen(e.at) && Math.abs(x(e.at) - x(t)) > 11)
  )
  /** So close that the dots would touch. */
  const tight = $derived(
    model.events.some((e, i) => {
      const o = model.events[i - 1]
      return o && e.at > o.at && line.x(e.at, z) - line.x(o.at, z) < 15
    })
  )
  const dues = $derived(
    [
      ...new Set(
        owedOf(now.owing).flatMap((o) => (o.due === null ? [] : [o.due]))
      ),
    ].sort((a, b) => a - b)
  )
  /** The next deadline to the right of what is in view. */
  const beyond = $derived(
    open ? dues.find((d) => line.x(d, z) > scroll + width - 20) : undefined
  )
  const marks = $derived.by(() => {
    const written = new Set(ticks.map((k) => k.text))
    let edge = -Infinity
    return dues.filter(seen).map((d) => {
      const text = clock.short(d)
      const p = line.x(d, z)
      const clear =
        open &&
        !written.has(text) &&
        p - edge > 84 &&
        !(
          beyond !== undefined &&
          p > scroll + width - 190 &&
          p < scroll + width
        )
      if (clear) edge = p
      return { p, text: clear ? text : '' }
    })
  })

  /** What the evaluator says of what comes after the last stage. */
  const trouble = $derived(model.run?.failed ?? undefined)
  /** There is more to come than is worked out. */
  const cut = $derived(model.run?.more === true && trouble === undefined)

  function onlineclick(e: MouseEvent) {
    if ((e.target as HTMLElement).closest('button, [role="slider"]')) return
    const el = lane!
    pickAt(
      line.at(el.scrollLeft + e.clientX - el.getBoundingClientRect().left, z)
    )
  }

  let dragged = false
  function ondrag(e: PointerEvent) {
    const thumb = e.currentTarget as HTMLElement
    if (!thumb.hasPointerCapture(e.pointerId)) return
    dragged = true
    const el = lane!
    pickAt(
      line.at(el.scrollLeft + e.clientX - el.getBoundingClientRect().left, z)
    )
  }

  function onkey(e: KeyboardEvent) {
    if (e.metaKey || e.ctrlKey || e.altKey) return
    const step =
      { ArrowRight: 1, ArrowUp: 1, ArrowLeft: -1, ArrowDown: -1 }[e.key] ?? 0
    const by = { '+': 1.5, '=': 1.5, '-': 1 / 1.5 }[e.key]
    if (step) {
      const unit = whole || clock.kind === 'number' ? 1 : 1 / 96
      pickAt(Math.min(line.end, Math.max(line.start, t + step * unit)), true)
    } else if (by) zoomTo(z * by, held())
    else if (e.key === '0') scrollTo(0, 1)
    else if (e.key === 'Enter' || e.key === ' ') onopen(true)
    else return
    e.preventDefault()
  }

  const px = (n: number) => `${n.toFixed(1)}px`
  const eventName = (i: number) => {
    const e = model.events[i]!
    return [clock.long(e.at), e.party && `${e.party} DOES`, e.action]
      .filter(Boolean)
      .join(' ')
  }
</script>

<section
  class="dock"
  class:open
  aria-label="State at {clock.long(t)}"
  style:width="{width}px"
>
  {#if open}
    <div transition:slide={{ duration: still() ? 0 : 200 }}>
      <div class="l4-bar">
        <label class="at" for="duty-at">State at</label>
        <input
          id="duty-at"
          class="field {clock.kind}"
          type={FIELD[clock.kind]}
          step={clock.kind === 'number'
            ? 'any'
            : clock.kind === 'date'
              ? 1
              : field.split(':').length > 2
                ? 1
                : 60}
          min={clock.toField(line.start)}
          value={field}
          oninput={(e) => jump(e.currentTarget.value)}
          onblur={() => (draft = null)}
          onkeydown={(e) => {
            if (e.key === 'Enter') e.currentTarget.blur()
          }}
        />
        <div class="l4-bar-tools">
          <button
            type="button"
            class="l4-bar-icon"
            title="Previous"
            aria-label="Previous"
            disabled={before < 0}
            onclick={() => pick(before, stop(before))}
          >
            <svg viewBox="0 0 16 16" aria-hidden="true"
              ><path d="M9.5 4 5.5 8l4 4" /></svg
            >
          </button>
          <button
            type="button"
            class="l4-bar-icon"
            title="Next"
            aria-label="Next"
            disabled={stage + 1 >= stages.length}
            onclick={() => pick(stage + 1, stop(stage + 1))}
          >
            <svg viewBox="0 0 16 16" aria-hidden="true"
              ><path d="M6.5 4l4 4-4 4" /></svg
            >
          </button>
        </div>
        <span class="l4-bar-spacer"></span>
        <button type="button" class="l4-bar-text" onclick={() => onopen(false)}
          >Hide<svg viewBox="0 0 16 16" aria-hidden="true"
            ><path d="M4 6.5l4 4 4-4" /></svg
          ></button
        >
      </div>
    </div>
  {/if}
  <!-- the point itself is a slider, and every event a button: the line is for the mouse -->
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
  <div class="strip" style:height="{strip}px" onclick={onlineclick}>
    <div class="lane" bind:this={lane} {onscroll}>
      <div class="line" style:width="{line.width(z)}px" style:--foot="{FOOT}px">
        <div
          class="rail"
          style:left="{LINE.LEFT}px"
          style:width={px(x(lastEvent) - LINE.LEFT)}
        ></div>
        <div
          class="rail ahead"
          style:left={px(x(lastEvent))}
          style:width={px(x(line.end) - x(lastEvent))}
        ></div>
        <div
          class="rail gone"
          style:left="{LINE.LEFT}px"
          style:width={px(x(t) - LINE.LEFT)}
        ></div>
        {#each ticks as k (k.v)}
          <div class="tick" style:left={px(line.x(k.v, z))}></div>
          <div class="clock" style:left={px(line.x(k.v, z))}>{k.text}</div>
        {/each}
        {#each names as n (n.event)}
          {@const e = model.events[n.event]!}
          {@const on = picked(n.event)}
          <div
            class="lead"
            class:on
            class:later={e.stage > stage}
            style:left={px(n.at)}
            style:height="{n.y + n.h + 10}px"
          ></div>
          <button
            type="button"
            class="name"
            class:on
            class:later={e.stage > stage}
            aria-pressed={on}
            style:left={px(n.x)}
            style:bottom="{FOOT + 10 + n.y}px"
            style:width="{n.w}px"
            style:height="{n.h}px"
            onclick={() => pick(e.stage, e.at, !open)}
            ><b>{clock.short(e.at)}</b>&nbsp; {#if e.party !== null}{e.party}
              <span class="does">DOES</span>{/if}
            {e.action}
            {#if on && e.inputs.length}<span class="does">WITH</span>
              {#each e.inputs as input, i (i)}
                <span
                  class="value"
                  style:padding-left="{LINE.IN + LINE.ON}px"
                  style:text-indent="-{LINE.ON}px"
                  >{#if input.name !== null}{input.name}
                    <span class="does">IS</span>{/if}
                  <span class="inputs">{input.value}</span></span
                >
              {/each}
            {/if}</button
          >
          {#if e.party !== null}
            <button
              type="button"
              class="mark"
              class:against={e.against}
              class:later={e.stage > stage}
              tabindex="-1"
              aria-hidden="true"
              style:left={px(n.mark)}
              style:bottom="{FOOT + 10 + n.y + n.h - LINE.MARK - 3}px"
              style:width="{LINE.MARK}px"
              style:height="{LINE.MARK}px"
              onclick={() => pick(e.stage, e.at, !open)}
              ><Sign as={e.against ? 'no' : 'yes'} /></button
            >
          {/if}
        {/each}
        {#each marks as d, i (i)}
          <div class="due" style:left={px(d.p)}></div>
          <div class="due-at" style:left={px(d.p)}>{d.text}</div>
        {/each}
        {#each dots as { e, i } (i)}
          <button
            type="button"
            class="dot"
            class:tight
            class:later={e.stage > stage}
            class:against={e.against}
            aria-label={eventName(i)}
            title={eventName(i)}
            style:left={px(x(e.at))}
            onclick={() => pick(e.stage, e.at, false)}><span></span></button
          >
        {/each}
        <div
          class="thumb"
          role="slider"
          tabindex="0"
          aria-label="State at"
          aria-valuemin={line.start}
          aria-valuemax={line.end}
          aria-valuenow={Math.min(t, line.end)}
          aria-valuetext={clock.long(t)}
          style:left={px(x(t))}
          onkeydown={onkey}
          onpointerdown={(e) => {
            dragged = false
            e.currentTarget.setPointerCapture(e.pointerId)
          }}
          onpointermove={ondrag}
          onclick={() => {
            if (!dragged) onopen(true)
          }}
        ></div>
      </div>
    </div>
    {#if trouble !== undefined || beyond !== undefined || cut}
      <div class="l4-bar notes">
        {#if trouble !== undefined}
          <span class="trouble" title={trouble}
            ><Sign as="no" /> {displayLabel(trouble)}</span
          >
        {/if}
        {#if cut}<span title="{clock.long(stages.at(-1)!.at)} …">…</span>{/if}
        {#if beyond !== undefined}
          {@const d = beyond}
          <button
            type="button"
            class="l4-bar-text beyond"
            onclick={() => glide(d)}
            ><Sign as="due" />&nbsp;{clock.short(d)}<svg
              viewBox="0 0 16 16"
              aria-hidden="true"><path d="M6.5 4l4 4-4 4" /></svg
            ></button
          >
        {/if}
      </div>
    {/if}
  </div>
</section>

<style>
  .dock {
    position: absolute;
    left: 0;
    bottom: 0;
    z-index: 6;
  }
  .open {
    background: var(--ed);
    box-shadow:
      0 -1px 0 var(--vscode-panel-border, var(--eline)),
      0 -6px 20px rgb(0 0 0 / 0.12);
  }
  .at {
    font-weight: 600;
    white-space: nowrap;
  }
  .field {
    height: 26px;
    box-sizing: border-box;
    margin: 0;
    padding: 0 6px;
    font: inherit;
    color: var(--vscode-input-foreground, var(--eink));
    background: var(--vscode-input-background, var(--box));
    border: 1px solid var(--vscode-input-border, var(--eline));
    border-radius: 3px;
    outline: none;
  }
  .field:focus {
    border-color: var(--vscode-foreground, var(--eink));
  }
  .field:invalid {
    border-color: var(--no);
  }
  .number {
    width: 90px;
  }
  .date {
    width: 126px;
  }
  .time {
    width: 106px;
  }
  .datetime {
    width: 190px;
  }
  .l4-bar-text svg {
    width: 16px;
    height: 16px;
    flex: none;
    margin-left: 4px;
    fill: none;
    stroke: currentColor;
    stroke-width: 1.2;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  .strip {
    position: relative;
    overflow: hidden;
    cursor: pointer;
    background: linear-gradient(transparent, var(--ed) 24px, var(--grp));
    transition: height 200ms ease;
  }
  .open .strip {
    background: linear-gradient(var(--ed), var(--grp) 85%);
  }
  .lane {
    position: absolute;
    inset: 0;
    overflow: auto hidden;
    scrollbar-width: none;
  }
  .open .lane {
    scrollbar-width: thin;
    scrollbar-color: var(--wire) transparent;
  }
  .line {
    position: relative;
    height: 100%;
    font-size: 12px;
    line-height: 16px;
  }
  .rail {
    position: absolute;
    bottom: calc(var(--foot) - 2px);
    height: 3px;
    border-radius: 2px;
    background: var(--wire);
  }
  .ahead {
    height: 0;
    border-top: 3px dotted var(--wire);
    background: none;
  }
  .gone {
    background: var(--case);
  }
  .tick {
    position: absolute;
    bottom: calc(var(--foot) - 13px);
    width: 1px;
    height: 6px;
    background: var(--boxl);
  }
  .clock {
    position: absolute;
    bottom: calc(var(--foot) - 29px);
    transform: translateX(-50%);
    font-size: 11px;
    line-height: 14px;
    white-space: nowrap;
    color: var(--emut);
  }
  .lead {
    position: absolute;
    bottom: var(--foot);
    width: 1px;
    background: var(--boxl);
  }
  .lead.on {
    width: 2px;
    background: var(--case);
  }
  .lead.later {
    opacity: 0.35;
  }
  .name {
    position: absolute;
    box-sizing: border-box;
    margin: 0;
    padding: 2px 6px;
    overflow: hidden auto;
    scrollbar-width: thin;
    font: inherit;
    text-align: left;
    color: var(--eink);
    background: transparent;
    border: 0;
    border-radius: 4px;
    cursor: pointer;
  }
  .name:hover {
    background: var(--bar-hover);
  }
  .name:focus-visible {
    outline: 1px solid var(--bar-focus);
    outline-offset: -1px;
  }
  .name.later {
    color: var(--emut);
  }
  .name.on {
    color: var(--oncase);
    background: var(--case);
  }
  .name b {
    font-weight: 600;
  }
  .does {
    font-size: 11px;
    font-weight: 700;
  }
  .inputs {
    font-family: var(--ladder-code-font);
    white-space: pre-wrap;
    color: var(--l4-tok-variable, var(--case-ink));
  }
  .on .inputs {
    color: inherit;
  }
  .value {
    display: block;
  }
  /* in front of the line that goes up to the name, and over any other's that passes there */
  .mark {
    position: absolute;
    z-index: 1;
    display: flex;
    align-items: center;
    justify-content: center;
    margin: 0;
    padding: 0;
    color: var(--yes-ink);
    background: var(--ed);
    border: 0;
    border-radius: 50%;
    cursor: pointer;
  }
  .mark.against {
    color: var(--no-ink);
  }
  .mark.later {
    color: var(--emut);
  }
  .due {
    position: absolute;
    bottom: calc(var(--foot) - 5px);
    width: 10px;
    height: 10px;
    margin-left: -5px;
    box-sizing: border-box;
    transform: rotate(45deg);
    background: var(--ed);
    border: 2px solid var(--case);
  }
  .due-at {
    position: absolute;
    bottom: calc(var(--foot) - 46px);
    transform: translateX(-50%);
    font-weight: 600;
    white-space: nowrap;
    color: var(--case-ink);
  }
  .dot {
    position: absolute;
    bottom: calc(var(--foot) - 12px);
    display: flex;
    align-items: center;
    justify-content: center;
    width: 24px;
    height: 24px;
    margin: 0;
    padding: 0;
    transform: translateX(-50%);
    background: transparent;
    border: 0;
    cursor: pointer;
  }
  .dot span {
    width: 12px;
    height: 12px;
    box-sizing: border-box;
    border-radius: 50%;
    background: var(--yes);
    border: 2px solid var(--yes);
  }
  .dot.tight {
    width: 10px;
  }
  .dot.tight span {
    width: 8px;
    height: 8px;
  }
  /* one that went wrong is never under its neighbours */
  .dot.against {
    z-index: 1;
  }
  .dot.against span {
    background: var(--ed);
    border-color: var(--no);
  }
  .dot.later span {
    background: var(--ed);
    border-color: var(--boxl);
  }
  .dot:focus-visible {
    outline: 1px solid var(--bar-focus);
  }
  .thumb {
    position: absolute;
    bottom: calc(var(--foot) - 10px);
    width: 20px;
    height: 20px;
    margin-left: -10px;
    box-sizing: border-box;
    border-radius: 50%;
    background: var(--case);
    border: 3px solid var(--ed);
    box-shadow: 0 0 0 2px var(--case);
    outline: none;
    cursor: grab;
    touch-action: none;
  }
  .thumb:active {
    cursor: grabbing;
  }
  .thumb:focus-visible {
    box-shadow:
      0 0 0 2px var(--case),
      0 0 0 6px color-mix(in srgb, var(--case) 33%, transparent);
  }
  .notes {
    position: absolute;
    right: 0;
    bottom: 6px;
    max-width: 60%;
    height: 26px;
    border: 0;
    cursor: default;
    background: linear-gradient(to right, transparent, var(--grp) 12px);
  }
  .trouble {
    overflow: hidden;
    font-size: 12px;
    text-overflow: ellipsis;
    white-space: nowrap;
    color: var(--no-ink);
  }
  .l4-bar .beyond {
    font-size: 12px;
    font-weight: 600;
    color: var(--case-ink);
  }
  @media (prefers-reduced-motion: reduce) {
    .strip {
      transition: none;
    }
  }
</style>
