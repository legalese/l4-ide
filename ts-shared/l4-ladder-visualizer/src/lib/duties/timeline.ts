/**
 * Where things stand on the timeline of a run, at a zoom and a scroll position: its events,
 * their names, the deadlines and the marks of the clock.
 *
 * Pure: the clock, the width of the view and a way to measure text go in.
 */
import type { Measure } from '../view/look.js'
import { MONTHS, type Clock } from './clock.js'
import type { DutyModel, EventAt, Stage } from './duty-model.js'
import { fill } from './duty-text.js'

export const LINE = {
  /** The start of the line, from the left edge. */
  LEFT: 24,
  /** Free at the right edge at zoom 1, for the last name: the least it needs (`LEAST`). */
  RIGHT: 221,
  /** A line of a name, and the space around it. */
  NAME: 16,
  /** The widest a name gets before it goes over several lines. */
  WIDEST: 780,
  /** The narrowest it is broken into lines for. */
  LEAST: 200,
  /** How far in the values stand under a name, and a line that goes on from one. */
  IN: 16,
  ON: 12,
  /** The mark in front of a name's line, and the space it takes there. */
  MARK: 14,
  FRONT: 21,
} as const

export interface NameAt {
  /** The event it names, by its place in `events`. */
  readonly event: number
  /** Where the event is on the line. */
  readonly at: number
  /** Where the name starts, and how high over the line. */
  readonly x: number
  readonly y: number
  readonly w: number
  readonly h: number
  /** Where the mark in front of it starts. */
  readonly mark: number
}

export interface Timeline {
  readonly start: number
  /** The last point there is to pick: an event, or when a deadline has passed. */
  readonly end: number
  readonly minZoom: number
  readonly maxZoom: number
  /** The place of a point in time, from the left edge of the line. */
  x(v: number, zoom: number): number
  /** The point in time at a place. */
  at(px: number, zoom: number): number
  /** How wide the line is with what is on it. */
  width(zoom: number): number
  /** The names in view, stacked; those nearest to `at` when they do not all fit in `height`.
   *  The event picked, if any, has its values under its name. */
  names(
    zoom: number,
    scroll: number,
    at: number,
    height: number,
    picked?: number
  ): NameAt[]
  /** One name, which stays at the edge it leaves the view by. */
  name(
    event: number,
    zoom: number,
    scroll: number,
    height: number,
    picked?: boolean
  ): NameAt
  /** How high all the names stand at zoom 1, whichever is picked. */
  readonly height: number
  ticks(zoom: number, scroll: number): { v: number; text: string }[]
}

const MONTH = 30.4
const MINUTE = 1 / 1440

/** Whether the clock of a run counts in whole numbers. */
export const isWhole = (
  kind: Clock['kind'],
  m: Pick<DutyModel, 'stages' | 'dues'>
) =>
  kind !== 'time' &&
  kind !== 'datetime' &&
  [...m.stages.map((s) => s.at), ...m.dues].every(Number.isInteger)

/** When a stage starts to hold: just past a deadline, for one that a passed deadline starts. */
export function stopOf(
  stages: readonly Pick<Stage, 'at' | 'cause'>[],
  i: number,
  whole: boolean,
  kind: Clock['kind']
): number {
  const s = stages[i]!
  if (s.cause !== 'passed') return s.at
  if (whole) return s.at + 1
  const step = kind === 'number' ? 0.01 : MINUTE
  const next = stages[i + 1]
  return next && next.at > s.at
    ? s.at + Math.min(step, (next.at - s.at) / 2)
    : s.at + step
}

export interface TimelineInput {
  readonly clock: Clock
  /** It counts in whole numbers (`isWhole`). */
  readonly whole: boolean
  readonly start: number
  readonly events: readonly EventAt[]
  readonly dues: readonly number[]
  /** When the last stage starts to hold (`stopOf`). */
  readonly until: number
  /** The width of the view. */
  readonly width: number
  readonly measure: Measure
}

export function timeline(input: TimelineInput): Timeline {
  const { clock, whole, start, events, dues, until, width: W, measure } = input
  const { kind } = clock
  const times = events.map((e) => e.at)

  // at zoom 1 the line shows every event, and the deadlines not far beyond the last one; the
  // first deadline when nothing happens after the start
  const after = (some: readonly number[]) =>
    some.filter((v) => v > start + 1e-7)
  const [happened, owed] = [after(times), after(dues)]
  const last = happened.length
    ? Math.max(...happened)
    : owed.length
      ? Math.min(...owed)
      : start + 1
  const span = last - start
  const near = [...times, ...dues].filter((v) => v <= start + span * 1.4)
  const shown = start + (Math.max(last, ...near) - start) * 1.08
  const one = Math.max(whole ? Math.ceil(shown) : shown, start + 1e-6)
  const end = Math.max(one, until, ...dues)

  const base = Math.max(120, W - LINE.LEFT - LINE.RIGHT)
  const per = (zoom: number) => (base / (one - start)) * zoom
  const x = (v: number, zoom: number) => LINE.LEFT + (v - start) * per(zoom)
  const unit = whole || kind === 'number' ? 1 : 1 / 24
  const minZoom = Math.min(
    1,
    Math.max(1, W - LINE.LEFT - 61) / ((end - start) * per(1))
  )
  const maxZoom = Math.max(4, 90 / (per(1) * unit))

  const at = (px: number, zoom: number) => {
    const v = start + (px - LINE.LEFT) / per(zoom)
    const r = Math.min(end, Math.max(start, v))
    if (whole) return Math.round(r)
    if (kind === 'number') return Math.round(r * 100) / 100
    return start + Math.round((r - start) / MINUTE) * MINUTE
  }

  const width = (zoom: number) => Math.ceil(Math.max(W, x(end, zoom) + 60))

  /** A text's width, and what it is made of, to break it into lines when it does not fit. */
  type Text = { w: number; pieces: Parameters<typeof fill>[0] }
  const heads = events.map((e): Text => {
    const who = e.party === null ? '' : `${e.party}  `
    return {
      w: Math.ceil(
        measure(clock.short(e.at), 'chip') +
          measure(`  ${who}${e.action}`, 'bind') +
          (e.party === null ? 0 : measure('DOES', 'key')) +
          18
      ),
      pieces: [
        { text: clock.short(e.at), as: 'row' },
        { text: e.party ?? '', as: 'row' },
        { text: e.party === null ? '' : 'DOES', as: 'key' },
        { text: e.action, as: 'row' },
      ],
    }
  })
  const values = events.map((e) =>
    e.inputs.map(
      (i): Text => ({
        w: Math.ceil(
          (i.name === null
            ? 0
            : measure(`${i.name}  `, 'bind') + measure('IS', 'key')) +
            measure(i.value, 'code') +
            LINE.IN +
            18
        ),
        pieces: [
          { text: i.name ?? '', as: 'row' },
          { text: i.name === null ? '' : 'IS', as: 'key' },
          { text: i.value, as: 'code' },
        ],
      })
    )
  )
  const withWord = Math.ceil(measure(' ', 'bind') + measure('WITH', 'key'))

  /** How big a name is where there is `room` for it, with its values when it is picked. */
  const size = (event: number, room: number, picked: boolean) => {
    const rows = picked ? values[event]! : []
    const head = heads[event]!
    const full = head.w + (rows.length ? withWord : 0)
    const w = Math.min(room, Math.max(full, ...rows.map((r) => r.w)))
    // a little less than there is: the date is bold
    const lines = (t: Text, wide: number, inside: number) =>
      wide <= w ? 1 : fill(t.pieces, w - 18 - inside, measure).lines.length
    const word = { text: 'WITH', as: 'key' } as const
    const n =
      lines(
        rows.length ? { ...head, pieces: [...head.pieces, word] } : head,
        full,
        0
      ) + rows.reduce((m, r) => m + lines(r, r.w, LINE.IN + LINE.ON), 0)
    return { w, h: n * LINE.NAME + 4 }
  }
  const roomAt = (p: number, right: number) =>
    Math.min(LINE.WIDEST, Math.max(LINE.LEAST, right - 16 - p - 5))

  /** Names stack so that none is on another or on another's line: from the right, each as low
   *  as it can be. */
  const stack = (
    list: readonly number[],
    zoom: number,
    right: number,
    picked?: number,
    most = Infinity
  ): { put: NameAt[]; top: number } => {
    const put: NameAt[] = []
    let top = 0
    for (const event of [...list].sort(
      (a, b) => events[b]!.at - events[a]!.at || b - a
    )) {
      const p = x(events[event]!.at, zoom)
      const s = size(event, roomAt(p, right), event === picked)
      const w = s.w
      const h = Math.min(s.h, most)
      const y = put.reduce(
        (m, o) =>
          o.at - LINE.FRONT < p + 5 + w ? Math.max(m, o.y + o.h + 2) : m,
        0
      )
      put.push({ event, at: p, x: p + 5, y, w, h, mark: p + 5 - LINE.FRONT })
      top = Math.max(top, y + h)
    }
    return { put, top }
  }

  const names: Timeline['names'] = (zoom, scroll, t, height, picked) => {
    const lo = scroll - 4
    const hi = scroll + W
    const list = events
      .map((_, i) => i)
      .filter((i) => {
        const p = x(events[i]!.at, zoom)
        return p >= lo && p <= hi - 40
      })
    const of = (some: readonly number[]) =>
      stack(some, zoom, hi, picked, height)
    const all = of(list)
    if (all.top <= height) return all.put
    const p = x(t, zoom)
    const mid = p >= lo && p <= hi ? p : (lo + hi) / 2
    const away = (i: number) => Math.abs(x(events[i]!.at, zoom) - mid)
    const nearest = [...list].sort((a, b) => away(a) - away(b))
    let some = 1
    let many = list.length
    while (many - some > 1) {
      const n = (some + many) >> 1
      if (of(nearest.slice(0, n)).top <= height) some = n
      else many = n
    }
    return of(nearest.slice(0, some)).put
  }

  const name: Timeline['name'] = (
    event,
    zoom,
    scroll,
    height,
    picked = false
  ) => {
    const p = x(events[event]!.at, zoom)
    const room = Math.min(roomAt(p, scroll + W), W - 80)
    const { w, h } = size(event, room, picked)
    const at = Math.max(
      scroll + LINE.FRONT + 3,
      Math.min(p + 5, scroll + W - 16 - w)
    )
    return {
      event,
      at: p,
      x: at,
      y: 0,
      w,
      h: Math.min(h, height),
      mark: at - LINE.FRONT,
    }
  }

  const firstRoom = (i: number) => roomAt(x(events[i]!.at, 1), W)
  const plainHeights = events.map((_, i) => size(i, firstRoom(i), false).h)
  const pickedHeights = events.map((_, i) => size(i, firstRoom(i), true).h)

  const two = (n: number) => String(n).padStart(2, '0')

  const ticks: Timeline['ticks'] = (zoom, scroll) => {
    const out: { v: number; text: string }[] = []
    const u = per(zoom)
    // a view's width on either side, so that scrolling finds them there
    const a = Math.max(start, start + (scroll - W - LINE.LEFT) / u)
    const b = Math.min(end, start + (scroll + 2 * W - LINE.LEFT) / u)
    const dated = kind === 'date' || kind === 'datetime'
    const years = dated && clock.local(b).getUTCFullYear() !== clock.year
    const want = (years ? 92 : 72) / u

    if (dated && want > 14) {
      const step =
        [1, 3, 6, 12, 24, 60, 120].find((m) => m * MONTH >= want) ?? 240
      const d = clock.local(a)
      let m = d.getUTCFullYear() * 12 + d.getUTCMonth()
      m = Math.ceil(m / step) * step
      for (; out.length < 400; m += step) {
        const year = Math.floor(m / 12)
        const v = clock.back(Date.UTC(year, m % 12, 1))
        if (v > b) break
        if (v > start && v >= a)
          out.push({
            v,
            text:
              m % 12
                ? `${MONTHS[m % 12]}${year === clock.year ? '' : ` ${year}`}`
                : String(year),
          })
      }
      return out
    }

    const steps =
      kind === 'number'
        ? [1, 2, 5].flatMap((n) => [n, n * 10, n * 100]).sort((p, q) => p - q)
        : kind === 'date'
          ? [1, 2, 7, 14]
          : [
              1, 5, 15, 30, 60, 120, 180, 360, 720, 1440, 2880, 10080, 20160,
            ].map((n) => n * MINUTE)
    let step = steps.find((s) => s >= want) ?? steps[steps.length - 1]!
    // numbers go on for as long as they like
    while (kind === 'number' && step < want) step *= 10
    let zero = 0
    if (kind === 'date') zero = start
    if (kind === 'datetime') {
      const d = clock.local(start)
      zero = clock.back(
        Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate())
      )
    }
    const first = Math.max(
      Math.ceil((a - zero) / step),
      Math.floor((start - zero) / step) + 1
    )
    for (let k = first; zero + k * step <= b && out.length < 400; k++) {
      const v = zero + k * step
      const d = clock.local(v)
      const clocked = d.getUTCHours() + d.getUTCMinutes() > 0
      out.push({
        v,
        text:
          kind === 'number' || kind === 'date'
            ? clock.short(v)
            : kind === 'time' || (step < 1 && clocked)
              ? `${two(d.getUTCHours())}:${two(d.getUTCMinutes())}`
              : clock.short(v).replace(/, 00:00$/, ''),
      })
    }
    return out
  }

  return {
    start,
    end,
    minZoom,
    maxZoom,
    x,
    at,
    width,
    names,
    name,
    height:
      stack(
        events.map((_, i) => i),
        1,
        W
      ).top + Math.max(0, ...pickedHeights.map((h, i) => h - plainHeights[i]!)),
    ticks,
  }
}
