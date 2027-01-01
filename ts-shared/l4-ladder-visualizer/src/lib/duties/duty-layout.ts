/**
 * Where everything of a duty tree goes: HENCE leads to the right of a duty, LEST down from
 * it. What follows on LEST stands as high as it can without touching what follows on HENCE.
 * A RAND or a ROR is a panel with its parts one under another; an IF, a BRANCH or a CONSIDER
 * is a panel with a lane for each case; a call of another rule is a frame named for it, or
 * one box while it is folded. To the right of it all is how the whole contract is FULFILLED,
 * and below its last duty how it is a BREACH, where the file does not write one.
 *
 * The places are the same at every stage of a run, so that going through it moves nothing:
 * `paint` says what a stage changes.
 *
 * Pure: it takes the tree and a way to measure text, and returns places and sizes.
 */
import type { DutyNode, DutyTree } from 'jl4-client-rpc'
import type { Measure } from '../view/look.js'
import {
  cardText,
  endText,
  fill,
  type CardText,
  type EndText,
  type Line,
} from './duty-text.js'
import { displayLabel as plain } from '../model/ladder-model.js'
import {
  childrenOf,
  dutiesOf,
  isEnd,
  roundsOf,
  type NodeOf,
  type Picture,
} from './duty-model.js'

const GAP = {
  /** From a duty to what follows on HENCE, and down to what follows on LEST. */
  X: 84,
  Y: 46,
  /** Where the arrows leave a card: HENCE below its top, LEST right of its left. */
  HENCE: 26,
  LEST: 28,
  /** Between what follows on LEST and anything else. */
  CLEAR: 18,
  /** Inside a panel. */
  PAD: 18,
  /** Between the parts of a RAND or a ROR: the word is in it. */
  PARTS: 32,
  LANES: 26,
  /** The case at the start of a lane, and from it to what it leads to. */
  CASE: 200,
  LANE: 44,
  /** The name over a call's frame. */
  NAME: 42,
  /** The widest an end, or a call that starts again, gets. */
  END: 240,
} as const

/** The ids of the ends that are not written. */
const FULFILLED = -1
const BREACH = -2

export type Side = 'hence' | 'lest'

interface At {
  /** The node of the tree it belongs to. */
  readonly id: number
  readonly x: number
  readonly y: number
  readonly w: number
  readonly h: number
}

export type Item = At &
  (
    | { readonly k: 'card'; readonly card: CardText }
    | { readonly k: 'end'; readonly text: EndText }
    /** A call: folded to one box, of a rule it is inside (it starts again), or not written out. */
    | {
        readonly k: 'box'
        readonly as: 'folded' | 'again' | 'other'
        readonly lines: readonly Line[]
      }
    | {
        readonly k: 'panel'
        readonly as: 'all' | 'any' | 'cases' | 'call'
        /** The call, or what a CONSIDER considers. */
        readonly name: readonly Line[]
      }
    /** RAND or ROR, with a line after it. */
    | { readonly k: 'word'; readonly text: string }
    | {
        readonly k: 'case'
        readonly lane: number
        readonly lines: readonly Line[]
      }
    | {
        readonly k: 'arrow'
        readonly side: Side | number
        readonly down: boolean
      }
    | { readonly k: 'label'; readonly side: Side }
  )

export interface DutyScene {
  readonly w: number
  readonly h: number
  readonly items: readonly Item[]
  /** Every call that can be folded, by the name it keeps across edits. */
  readonly calls: ReadonlyMap<number, string>
  /** Which item shows a duty: its card, or the box of the folded call it is in. */
  readonly shows: ReadonlyMap<number, Item>
  /** The FULFILLED of the whole contract, which is always there, unless it is a BREACH. */
  readonly end: Item | undefined
  /** The BREACH that is not written: of a duty that has no LEST. */
  readonly breach: Item | undefined
}

interface Placed {
  readonly items: Item[]
  /** Where a line into it arrives, from its top. */
  readonly ay: number
}

/** The node that a contract's first row ends with, by way of each HENCE. A FULFILLED after it is
 *  that of the whole contract. */
function lastOf(root: DutyNode): DutyNode {
  let n = root
  while (n.kind === 'duty' && n.hence && n.hence.kind !== 'fulfilled')
    n = n.hence
  return n
}

/** Where the BREACH that is not written goes: below the last node of the first row that can be
 *  breached with no LEST to say so, or of what follows on its LEST. To let a MAY go is none. */
function footOf(root: DutyNode): DutyNode | undefined {
  const rounds = roundsOf(root)
  const been = new Set<DutyNode>()
  const unsaid = (n: DutyNode): boolean => {
    if (been.has(n)) return false
    been.add(n)
    if (n.kind === 'duty' && !n.lest && n.modal !== 'MAY') return true
    if (n.kind === 'again') return unsaid(rounds.get(n.id)!)
    return isEnd(n) || childrenOf(n).some(unsaid)
  }
  const below = (n: DutyNode): DutyNode | undefined => {
    if (n.kind === 'duty' && n.hence) {
      const later = below(n.hence)
      if (later) return later
    }
    let d = n
    while (d.kind === 'duty' && d.lest) d = d.lest
    been.clear()
    return (d.kind === 'duty' ? d.modal !== 'MAY' : unsaid(d)) ? d : undefined
  }
  return below(root)
}

const move = (items: readonly Item[], dx: number, dy: number): Item[] =>
  items.map((i) => ({ ...i, x: i.x + dx, y: i.y + dy }))

const right = (items: readonly Item[]) =>
  items.reduce((m, i) => Math.max(m, i.x + i.w), 0)
const bottom = (items: readonly Item[]) =>
  items.reduce((m, i) => Math.max(m, i.y + i.h), 0)

/** The least distance down, from `from`, at which none of `under` touches any of `over`. */
function clear(
  over: readonly Item[],
  under: readonly Item[],
  from: number
): number {
  const taken: [number, number][] = []
  const gap = GAP.CLEAR
  for (const u of under)
    for (const o of over)
      if (u.x < o.x + o.w + gap && o.x < u.x + u.w + gap)
        taken.push([o.y - gap - u.h - u.y, o.y + o.h + gap - u.y])
  taken.sort((a, b) => a[0] - b[0])
  let y = from
  for (const [lo, hi] of taken) {
    if (y <= lo) break
    if (y < hi) y = hi
  }
  return y
}

/** The name each call keeps while the file is edited: what it calls, and which of those it is. */
function callKeys(root: DutyNode): Map<number, string> {
  const seen = new Map<string, number>()
  const out = new Map<number, string>()
  const go = (n: DutyNode | null): void => {
    if (!n) return
    switch (n.kind) {
      case 'all':
      case 'any':
        return n.parts.forEach(go)
      case 'cases':
        return n.lanes.forEach((l) => go(l.body))
      case 'duty':
        go(n.hence)
        return go(n.lest)
      case 'call': {
        if (!n.body) return
        const k = seen.get(n.name) ?? 0
        seen.set(n.name, k + 1)
        out.set(n.id, `${n.name}#${k}`)
        return go(n.body)
      }
    }
  }
  go(root)
  return out
}

export interface LayoutInput {
  readonly tree: DutyTree
  /** The calls folded to one box, by their keys (`DutyScene.calls`). */
  readonly folded: ReadonlySet<string>
  /** How wide a point in time can get, 0 without a run. */
  readonly when: number
  readonly measure: Measure
}

export function layoutDuties(input: LayoutInput): DutyScene {
  const { tree, folded, when, measure } = input
  const calls = callKeys(tree.root)
  const last = lastOf(tree.root)
  const foot = footOf(tree.root)
  /** The duties in each folded call. */
  const inside = new Map<number, number[]>()

  const called = (n: { name: string; args: string[] }): Line =>
    [
      { text: plain(n.name), as: 'code' as const },
      { text: n.args.map(plain).join(' '), as: 'row' as const },
    ].filter((p) => p.text)

  const box = (
    id: number,
    as: 'folded' | 'again' | 'other',
    text: Line,
    mark: number
  ): Placed => {
    const { lines, w } = fill(text, GAP.END - 26 - mark, measure)
    return {
      items: [
        {
          k: 'box',
          id,
          as,
          lines,
          x: 0,
          y: 0,
          w: w + 26 + mark,
          h: lines.length * 17 + 14,
        },
      ],
      ay: 15,
    }
  }

  const end = (n: NodeOf<'fulfilled'> | NodeOf<'breach'>): Placed => {
    const text = endText(
      n.kind,
      n.kind === 'breach' ? n.by : null,
      n.kind === 'breach' ? n.because : null,
      GAP.END,
      measure
    )
    return {
      items: [{ k: 'end', id: n.id, text, x: 0, y: 0, w: text.w, h: text.h }],
      ay: 14,
    }
  }

  const label = (id: number, side: Side, x: number, y: number): Item => ({
    k: 'label',
    id,
    side,
    x,
    y,
    w: Math.ceil(measure(side, 'bind')),
    h: 16,
  })
  /** The arrow to what follows on HENCE, with its word where it leaves. */
  const hence = (id: number, from: number, to: number): Item[] => {
    const l = label(id, 'hence', 0, GAP.HENCE - 20)
    return [
      {
        k: 'arrow',
        id,
        side: 'hence',
        down: false,
        x: from,
        y: GAP.HENCE,
        w: to - from - 1,
        h: 0,
      },
      { ...l, x: from + Math.round((GAP.X - 8 - l.w) / 2) },
    ]
  }

  /** What follows on LEST, below these items, and the arrow to it from one `h` high. */
  const lest = (id: number, items: readonly Item[], h: number, to: Placed) => {
    const y = clear(items, to.items, h + GAP.Y)
    return [
      {
        k: 'arrow' as const,
        id,
        side: 'lest' as const,
        down: true,
        x: GAP.LEST,
        y: h,
        w: 0,
        h: y - h - 1,
      },
      label(id, 'lest', GAP.LEST + 10, h + 12),
      ...move(to.items, 0, y),
    ]
  }
  const breach = () =>
    end({ kind: 'breach', id: BREACH, by: null, because: null })

  const duty = (n: NodeOf<'duty'>): Placed => {
    const card = cardText(n, n.ladder, when, measure)
    const items: Item[] = [
      { k: 'card', id: n.id, card, x: 0, y: 0, w: card.w, h: card.h },
    ]
    // the last one's goes to the right of everything
    if (n.hence && n !== last) {
      const to = place(n.hence)
      const x = card.w + GAP.X
      items.push(
        ...hence(n.id, card.w, x),
        ...move(to.items, x, GAP.HENCE - to.ay)
      )
    }
    const under = n.lest ? place(n.lest) : n === foot ? breach() : undefined
    if (under) items.push(...lest(n.id, items, card.h, under))
    return { items, ay: GAP.HENCE }
  }

  const group = (n: NodeOf<'all'> | NodeOf<'any'>): Placed => {
    const word = n.kind === 'all' ? 'RAND' : 'ROR'
    const items: Item[] = []
    let y: number = GAP.PAD
    n.parts.forEach((part, i) => {
      if (i) {
        items.push({
          k: 'word',
          id: n.id,
          text: word,
          x: GAP.PAD,
          y: y - 1,
          w: 0,
          h: 16,
        })
        y += GAP.PARTS
      }
      const placed = move(place(part).items, GAP.PAD, y)
      items.push(...placed)
      y = bottom(placed) + 16
    })
    const w = right(items) + GAP.PAD
    return {
      items: [
        panel(n.id, n.kind, w, y + 2),
        ...items.map((i) =>
          i.k === 'word' && i.id === n.id ? { ...i, w: w - GAP.PAD - i.x } : i
        ),
      ],
      ay: GAP.HENCE,
    }
  }

  const cases = (n: NodeOf<'cases'>): Placed => {
    const name: Line[] = n.of
      ? fill(
          [
            { text: 'CONSIDER', as: 'key' },
            { text: plain(n.of), as: 'code' },
          ],
          420,
          measure
        ).lines
      : []
    const items: Item[] = []
    let y = name.length ? 16 + name.length * 17 + 8 : GAP.PAD
    let nameW = 0
    for (const l of name) nameW = Math.max(nameW, fill(l, 1e6, measure).w)
    n.lanes.forEach((lane, i) => {
      const { lines } = fill(
        [
          { text: lane.keyword, as: 'key' },
          ...(lane.condition
            ? [{ text: plain(lane.condition), as: 'row' as const }]
            : []),
        ],
        GAP.CASE - 26,
        measure
      )
      const h = lines.length * 17 + 14
      const to = place(lane.body)
      const mid = Math.max(Math.round(h / 2), to.ay)
      const x = GAP.PAD + GAP.CASE
      const placed: Item[] = [
        {
          k: 'case',
          id: n.id,
          lane: i,
          lines,
          x: GAP.PAD,
          y: y + mid - Math.round(h / 2),
          w: GAP.CASE,
          h,
        },
        {
          k: 'arrow',
          id: n.id,
          side: i,
          down: false,
          x,
          y: y + mid,
          w: GAP.LANE - 1,
          h: 0,
        },
        ...move(to.items, x + GAP.LANE, y + mid - to.ay),
      ]
      items.push(...placed)
      y = bottom(placed) + GAP.LANES
    })
    const w = Math.max(right(items), GAP.PAD + nameW) + GAP.PAD
    return {
      items: [panel(n.id, 'cases', w, y - 8, name), ...items],
      ay: GAP.HENCE,
    }
  }

  const call = (n: NodeOf<'call'>): Placed => {
    if (!n.body) return box(n.id, 'other', called(n), 0)
    if (folded.has(calls.get(n.id)!)) {
      inside.set(
        n.id,
        dutiesOf(n).map((d) => d.id)
      )
      return box(n.id, 'folded', called(n), 22)
    }
    const { lines, w: nameW } = fill(called(n), 1e6, measure)
    const items = move(place(n.body).items, GAP.PAD, GAP.NAME)
    const w = Math.max(right(items) + GAP.PAD, nameW + 70)
    return {
      items: [panel(n.id, 'call', w, bottom(items) + GAP.PAD, lines), ...items],
      ay: GAP.HENCE,
    }
  }

  const panel = (
    id: number,
    as: 'all' | 'any' | 'cases' | 'call',
    w: number,
    h: number,
    name: readonly Line[] = []
  ): Item => ({ k: 'panel', id, as, name, x: 0, y: 0, w, h })

  function place(n: DutyNode): Placed {
    const { items, ay } = placed(n)
    if (n === foot && n.kind !== 'duty')
      items.push(...lest(n.id, items, items[0]!.h, breach()))
    return { items, ay }
  }

  function placed(n: DutyNode): Placed {
    switch (n.kind) {
      case 'duty':
        return duty(n)
      case 'fulfilled':
      case 'breach':
        return end(n)
      case 'all':
      case 'any':
        return group(n)
      case 'cases':
        return cases(n)
      case 'call':
        return call(n)
      case 'again':
        return box(n.id, 'again', called(n), 18)
      case 'other':
        return box(n.id, 'other', [{ text: plain(n.text), as: 'code' }], 0)
    }
  }

  const { items, ay } = place(tree.root)
  if (tree.root.kind !== 'fulfilled' && tree.root.kind !== 'breach') {
    const from = items.find((i) => i.id === last.id)!
    const x = from.x + from.w
    const to = Math.max(x + GAP.X, right(items) + GAP.CLEAR)
    const written = last.kind === 'duty' ? last.hence : null
    const own = end({ kind: 'fulfilled', id: written?.id ?? FULFILLED })
    if (last.kind !== 'breach')
      items.push(...move(hence(last.id, x, to), 0, ay - GAP.HENCE))
    items.push(...move(own.items, to, ay - own.ay))
  }
  // what a first arrow would reach may stand above where it starts
  const top = items.reduce((m, i) => Math.min(m, i.y), 0)
  const all = top < 0 ? move(items, 0, -top) : items
  const shows = new Map<number, Item>()
  for (const i of all)
    if (i.k === 'card') shows.set(i.id, i)
    else if (i.k === 'box')
      for (const d of inside.get(i.id) ?? []) shows.set(d, i)
  const e = all.at(-1)!
  return {
    w: right(all),
    h: bottom(all),
    items: all,
    calls,
    shows,
    end: e.k === 'end' && e.text.as === 'fulfilled' ? e : undefined,
    breach: all.find((i) => i.id === BREACH),
  }
}

/** What a stage of a run changes in the picture. */
export interface Paint {
  /** The nodes the contract did not go to. */
  readonly off: ReadonlySet<number>
  /** The ends it came to. */
  readonly reached: ReadonlySet<number>
  /** The calls and groups with a duty owed inside. */
  readonly live: ReadonlySet<number>
  /** The calls, groups and boxes that a breached contract was breached in. */
  readonly lost: ReadonlySet<number>
  /** Whether it is a breach that no written BREACH says. */
  readonly unsaid: boolean
  /** The lanes of cases it did not take: `node/lane`. */
  readonly shut: ReadonlySet<string>
}

/** `breached`: that is how the contract stands. */
export function paint(root: DutyNode, p: Picture, breached = false): Paint {
  const off = new Set<number>()
  const reached = new Set<number>()
  const live = new Set<number>()
  const lost = new Set<number>()
  const shut = new Set<string>()
  const touched = (n: DutyNode) =>
    dutiesOf(n).some((d) => p.due.has(d.id) || p.marks.has(d.id))

  /** Whether a duty is owed in it. `dark`: the contract did not go here; `came`: it did. */
  const go = (n: DutyNode | null, dark: boolean, came: boolean): boolean => {
    if (!n) return false
    switch (n.kind) {
      case 'fulfilled':
      case 'breach':
        if (dark) off.add(n.id)
        if (came && !dark) reached.add(n.id)
        return false
      case 'duty': {
        const owed = p.due.has(n.id)
        const to = owed ? undefined : p.marks.get(n.id)?.to
        const settled = to !== undefined
        // done with in the round before, it stays as it is
        const out = dark && !owed && !settled
        if (out) off.add(n.id)
        const a = go(n.hence, out || (settled && to !== 'hence'), settled)
        const b = go(n.lest, out || (settled && to !== 'lest'), settled)
        return owed || a || b
      }
      case 'all':
      case 'any':
      case 'cases': {
        if (dark) off.add(n.id)
        const parts = n.kind === 'cases' ? n.lanes.map((l) => l.body) : n.parts
        const lane = n.kind === 'cases' ? p.lanes.get(n.id) : undefined
        // once one alternative is on its way, those that are not are out
        const begun = n.kind === 'any' && parts.some(touched)
        let any = false
        parts.forEach((part, i) => {
          const out = lane !== undefined ? i !== lane : begun && !touched(part)
          if (out && lane !== undefined) shut.add(`${n.id}/${i}`)
          any =
            go(
              part,
              dark || out,
              came && !out && (n.kind !== 'cases' || lane !== undefined)
            ) || any
        })
        if (any) live.add(n.id)
        return any
      }
      case 'call': {
        if (dark) off.add(n.id)
        const any = n.body
          ? go(n.body, dark, came)
          : !dark && p.loose.length > 0 && p.ends.has(n.id)
        if (any) live.add(n.id)
        return any
      }
      default: {
        if (dark) off.add(n.id)
        // what is owed there has no card
        const any = !dark && p.loose.length > 0 && p.ends.has(n.id)
        if (any) live.add(n.id)
        return any
      }
    }
  }
  go(root, false, true)

  /** Whether it was breached here, by what `is` says of a BREACH, a duty or a box. */
  const fell = (
    n: DutyNode | null,
    is: (n: DutyNode) => boolean,
    into: Set<number>
  ): boolean => {
    if (!n) return false
    const on = (n: DutyNode | null) => fell(n, is, into)
    const group = (here: boolean) => {
      if (here) into.add(n.id)
      return here
    }
    switch (n.kind) {
      case 'duty': {
        const to = p.due.has(n.id) ? undefined : p.marks.get(n.id)?.to
        return to === 'breach' ? is(n) : !!to && on(n[to])
      }
      case 'all':
        return group(n.parts.map(on).includes(true))
      case 'any':
        return group(n.parts.length > 0 && !n.parts.map(on).includes(false))
      case 'cases':
        return group(on(n.lanes[p.lanes.get(n.id) ?? -1]?.body ?? null))
      case 'call':
        return group(n.body ? on(n.body) : is(n))
      case 'other':
        return group(is(n))
      default:
        return is(n)
    }
  }
  const written = (n: DutyNode) => n.kind === 'breach' && reached.has(n.id)
  // when no card or end says so it was in a box of what is not written out, which is known when
  // there is but one
  if (
    breached &&
    !fell(root, (n) => n.kind === 'duty' || written(n), lost) &&
    p.ends.size === 1
  )
    fell(root, (n) => p.ends.has(n.id), lost)
  const unsaid = breached && !fell(root, written, new Set())
  return { off, reached, live, lost, shut, unsaid }
}
