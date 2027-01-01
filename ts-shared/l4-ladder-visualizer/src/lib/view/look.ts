/**
 * Where everything goes. Each group is a panel headed by what it is — "any of", "not",
 * "depends on …" — with its boxes inside; a series reads left to right with "and" between
 * its boxes; a CONSIDER has one lane per case, the case a chip at its start; and the line
 * ends in a circle that says the verdict. The current is drawn green as far as it gets.
 *
 * A call of another rule of the file is drawn open, in a frame named for the call as written;
 * folded, it is one box.
 *
 * Pure: it takes the drawn tree, every node's value, the boxes that no longer matter and a
 * way to measure text, and returns places and sizes. The pane makes the boxes and chips
 * Svelte Flow nodes, and draws the rest as one SVG behind them.
 */
import {
  considerOf,
  lanesOf,
  type And,
  type ChipCase,
  type FunDecl,
  type IRExpr,
  type Inert,
  type Leaf,
  type MemberPhrase,
  type NodeId,
  type Or,
  type UBoolValue,
} from '@repo/ladder-core'

/** The type faces the layout measures with; the stylesheet sets the same ones. */
export type Font =
  | 'text' // a box's label: 13px
  | 'pre' // the owner line above it ("worker's"): 11px
  | 'chip' // a case: 600 12px
  | 'bind' // the names a case binds: 12px
  | 'small' // "and", notes, the cases OTHERWISE covers: 11px
  | 'tab' // a panel's heading: 600 11px
  | 'code' // a call's name, as written: the editor's font, 12px
  | 'subj' // what a CONSIDER depends on: 600 12px
  | 'bold' // who a duty is on: 600 13px
  | 'key' // L4's keywords on a duty: 700 11px

export type Measure = (text: string, font: Font) => number

/** The sizes, in pixels at zoom 1. */
export const LOOK = {
  /** The widest line of a box's label before it wraps. */
  LINE_WIDTH: 196,
  PAD: 9,
  LINE: 17,
  PRE: 14,
  MIN_BOX: 84,
  /** Room on a box's right for its answer badge. */
  BADGE: 12,
  /** Between the boxes of a series. */
  GAP: 34,
  /** Between the rows of a group. */
  ROW_GAP: 10,
  /** A group's margin for its forks. */
  FORK: 26,
  /** A panel's heading. */
  TAB: 24,
  /** A NOT's margin. */
  FRAME: 12,
  /** Between a lane's case and its result. */
  LANE_GAP: 24,
  CHIP_H: 26,
  /** A word of an `elem` call's list: its row, the room kept clear of the wire each side of it,
   *  and the widest it is drawn before it is cut short. */
  WORD_H: 24,
  WORD_PAD: 8,
  WORD_MAX: 196,
  /** A list longer than SHOW items is drawn as its first CUT and "and N more". */
  SHOW: 6,
  CUT: 5,
  MARGIN: 16,
  LAMP_R: 13,
} as const

/** The words of the picture. */
export interface LookWords {
  readonly and: string
  readonly any: string
  readonly not: string
  readonly always: string
  readonly never: string
  readonly if: string
  readonly then: string
  /** Before what a CONSIDER considers. */
  readonly on: string
  /** Over the cases of an IF or a BRANCH. */
  readonly first: string
  /** Beside a case without a branch. */
  readonly missing: string
  /** The cases OTHERWISE covers, when they are too many to name. */
  readonly more: (first: string, others: number) => string
}

const WORDS: LookWords = {
  and: 'and',
  any: 'any of',
  not: 'not',
  always: 'always',
  never: 'never',
  if: 'if',
  then: 'then',
  on: 'depends on',
  first: 'the first that holds',
  missing: 'no branch: evaluation would stop here',
  more: (first, others) => `${first} and ${others} more`,
}

/** L4's own words, for a condition drawn as a part of something else. */
export const L4_WORDS: LookWords = {
  and: 'AND',
  any: 'OR',
  not: 'NOT',
  always: 'TRUE',
  never: 'FALSE',
  if: 'IF',
  then: 'THEN',
  on: 'CONSIDER',
  first: 'BRANCH',
  missing: '',
  more: (first) => `${first}, …`,
}

/** Room after a call's name for the mark that folds it. */
export const FOLD_MARK = 18

/** Room after that for the mark that opens the call's rule in a tab of its own. */
export const OPEN_MARK = 20

/* ------------------------------------------------------------------ output */

export type LookBox = {
  readonly kind: 'leaf'
  readonly id: NodeId
  readonly x: number
  readonly y: number
  readonly w: number
  readonly h: number
  /** Whose it is, set apart on a line above: `worker's`. */
  readonly pre?: string
  readonly lines: readonly string[]
  /** The whole label, for tooltips and screen readers. */
  readonly label: string
  readonly value: UBoolValue
  readonly moot: boolean
  /** A call folded to one box: a click opens it. */
  readonly folded?: boolean
  /** A call of `elem` said as a phrase with its list written out: the box holds the member and
   *  the words, and `w` and `h` take in the items drawn to its right. */
  readonly group?: LookGroup
}

/**
 * The items of a call of `elem`, drawn as words on wires to the right of the box that says
 * "member is one of". They are words, not conditions: no answer of their own, no id. A click
 * anywhere in the group is a click on the box. Places are from the node's top left corner.
 */
export interface LookGroup {
  /** The box with the member and the words. */
  readonly cell: { readonly y: number; readonly w: number; readonly h: number }
  readonly rows: readonly {
    readonly text: string
    readonly x: number
    readonly y: number
    readonly w: number
    /** On the "and N more" row: how many items it stands for. */
    readonly hidden?: number
    /** On the "show fewer" row that ends a long list that has been opened. */
    readonly fewer?: true
  }[]
}

export type LookChip = {
  readonly kind: 'chip'
  readonly id: NodeId
  readonly x: number
  readonly y: number
  readonly w: number
  readonly h: number
  /** The pattern without the names it binds: `JUST`. */
  readonly pattern: string
  /** The names it binds, drawn lighter: `c`. */
  readonly binds: string
  /** For OTHERWISE, the cases it covers, shortened when long. */
  readonly covers: string
  /** Every case OTHERWISE covers, for the tooltip. */
  readonly coversAll: readonly string[]
  readonly label: string
  /** This case is the one taken. */
  readonly picked: boolean
  /** Another case is taken, or this one is ruled out. */
  readonly off: boolean
  /** A case the CONSIDER has no branch for. */
  readonly missing: boolean
  readonly moot: boolean
}

export type LookNode = LookBox | LookChip

export interface LookPanel {
  readonly kind: 'any' | 'not' | 'con' | 'frame'
  readonly id: NodeId
  readonly x: number
  readonly y: number
  readonly w: number
  readonly h: number
  /** The heading: `any of`, `not`, `depends on`. */
  readonly tab: string
  /** For a CONSIDER, what it depends on, in bold after the heading. */
  readonly subj?: string
  readonly moot: boolean
  /** A call drawn open: the heading is the call as written, and a click on it folds it. */
  readonly call?: boolean
  /** For a call, where the mark that folds it goes: the centre's x. */
  readonly foldX?: number
  /** For a call, when its rule can be opened in a tab of its own, where that mark goes. */
  readonly openX?: number
}

export interface LookWire {
  readonly d: string
  /** The current reaches it. */
  readonly on: boolean
  /** It leads to a lane that is not taken. */
  readonly off: boolean
}

export interface LookText {
  readonly x: number
  readonly y: number
  readonly text: string
  readonly cls: 'op' | 'note' | 'missnote' | 'inert'
}

/** A fixed result ("always", "never") or a keyword a lane starts with ("ELSE"). */
export interface LookPill {
  readonly x: number
  readonly y: number
  readonly w: number
  readonly h: number
  readonly text: string
  readonly tone: 'yes' | 'no' | 'kw' | 'miss'
}

export interface LookLamp {
  readonly x: number
  readonly y: number
  readonly r: number
  readonly tone: 'yes' | 'no' | 'unk'
  readonly label: string
  readonly detail?: string
}

export interface LookScene {
  readonly width: number
  readonly height: number
  readonly nodes: readonly LookNode[]
  readonly panels: readonly LookPanel[]
  readonly wires: readonly LookWire[]
  readonly texts: readonly LookText[]
  readonly pills: readonly LookPill[]
  readonly inverters: readonly { readonly x: number; readonly y: number }[]
  readonly source: { readonly x: number; readonly y: number }
  readonly lamp: LookLamp
  /** Drawn as a part of something else: no dot at the start, and a plain dot at the end, or
   *  none (a circle of no size) when its line goes on. */
  readonly small: boolean
}

export interface LookInput {
  readonly fn: FunDecl
  /** Every node's value (`nodeValues`). */
  readonly values: ReadonlyMap<NodeId, UBoolValue>
  /** The boxes whose answer no longer matters. */
  readonly moot: ReadonlySet<NodeId>
  /** The calls folded to one box. */
  readonly folded?: ReadonlySet<NodeId>
  /** The `elem` calls whose long list the reader has opened. */
  readonly expanded?: ReadonlySet<NodeId>
  /** The calls drawn open, each as written (the frame's name); else the call's label. */
  readonly callNames?: ReadonlyMap<NodeId, string>
  /** A call drawn open has a mark that opens its rule in a tab of its own. */
  readonly openable?: boolean
  readonly measure: Measure
  /** What the circle at the end says. */
  readonly lamp: {
    readonly tone: 'yes' | 'no' | 'unk'
    readonly label: string
    readonly detail?: string
  }
  readonly words?: LookWords
  /** Draw it as a part of something else, with little around it, or nothing (`bare`): its line
   *  then starts at its left edge and ends at its right one. `lit` when current arrives. */
  readonly small?: { readonly lit: boolean; readonly bare?: boolean }
}

/* ------------------------------------------------------------------ layout */

interface Base {
  readonly w: number
  readonly h: number
  /** The height of its line, from its top. */
  readonly cy: number
}
interface Placed {
  readonly x: number
  readonly y: number
  readonly L: Lay
}
type Lay = Base &
  (
    | {
        k: 'leaf'
        e: Leaf
        pre?: string
        lines: string[]
        folded?: boolean
        /** What to say in place of the leaf's own label: an `elem` call's phrase. */
        label?: string
        group?: LookGroup
      }
    | { k: 'pill'; e: IRExpr; text: string; tone: LookPill['tone'] }
    | { k: 'inert'; e: Inert; text: string }
    | { k: 'series'; e: IRExpr; kids: Placed[]; ops: string[] }
    | { k: 'any'; e: Or; kids: Placed[]; rails: number[]; tab: string }
    | {
        k: 'frame'
        e: IRExpr
        kid: Placed
        tab: string
        invert: boolean
        call?: boolean
        /** A call's name's width, in the code face. */
        nameW?: number
      }
    | {
        k: 'con'
        e: Or
        lanes: LaneLay[]
        guardW: number
        subj?: string
        tab: string
      }
  )

type LeafLay = Extract<Lay, { k: 'leaf' }>

interface LaneLay {
  readonly lane: And
  readonly guard: GuardLay
  readonly body?: Lay
  readonly note?: string
  readonly picked: boolean
  readonly off: boolean
  readonly missing: boolean
  readonly bw: number
  readonly bh: number
  readonly bcy: number
  rail: number
}

type GuardLay =
  | (Base & {
      g: 'chip'
      e: Leaf
      pattern: string
      binds: string
      covers: string
      coversAll: readonly string[]
    })
  | (Base & { g: 'pill'; text: string; tone: 'kw' | 'miss' })
  | (Base & { g: 'cond'; L: Lay })

const isOperative = (e: IRExpr) => e.$type !== 'InertE'

/** `worker's works at least 20 hours a week` → `worker's` above `works at least 20 hours a week`. */
export function splitOwner(label: string): { pre?: string; text: string } {
  const m = /^([^\s()]+['’]s)\s+(\S.*)$/.exec(label)
  return m ? { pre: m[1]!, text: m[2]! } : { text: label }
}

/**
 * What a call of `elem` says. `left` is the box's text, `items` the words to draw on wires to
 * its right (none when the list is a name or an expression), `whole` the one string for the
 * tooltip, the answer's title and the screen reader: the member, the words, then the items
 * with the drawing's own cut, all of up to SHOW and else the first CUT and "and N more", so
 * that nothing else lists every item of a list that runs to hundreds.
 */
export function phraseText(p: MemberPhrase): {
  left: string
  items: readonly string[]
  whole: string
} {
  const one = (t: string) => t.replace(/\s+/g, ' ').trim()
  const head = `${one(p.member)} ${one(p.words)}`
  const items = (p.items ?? []).map(one)
  const list = p.list ? one(p.list) : undefined
  if (items.length === 0) {
    const left = list ? `${head} ${list}` : head
    return { left, items, whole: left }
  }
  const said =
    items.length > LOOK.SHOW
      ? `${items.slice(0, LOOK.CUT).join(', ')} and ${items.length - LOOK.CUT} more`
      : items.join(', ')
  if (list) {
    const left = `${head} ${list}`
    return { left, items, whole: `${left} (${said})` }
  }
  return { left: head, items, whole: `${head} ${said}` }
}

/** A case's pattern with the names it binds apart: `JUST c` → `JUST` and `c`. */
export function splitBinds(c: ChipCase): { pattern: string; binds: string } {
  const pattern = c.pattern.replace(/\s+/g, ' ').trim()
  const tail = c.binds.join(' ')
  if (c.binds.length && pattern.endsWith(' ' + tail))
    return { pattern: pattern.slice(0, -tail.length - 1), binds: tail }
  return { pattern, binds: '' }
}

export function look(input: LookInput): LookScene {
  const { fn, values, moot, small, measure: tw } = input
  const words = input.words ?? WORDS
  const folded = input.folded ?? new Set<NodeId>()
  const val = (e: IRExpr): UBoolValue => values.get(e.id) ?? 'UnknownV'
  const {
    LINE_WIDTH,
    PAD,
    LINE,
    PRE,
    MIN_BOX,
    BADGE,
    GAP,
    ROW_GAP,
    FORK,
    TAB,
    FRAME,
    LANE_GAP,
    CHIP_H,
    WORD_H,
    WORD_PAD,
    WORD_MAX,
    SHOW,
    CUT,
  } = LOOK
  const MARGIN = small ? 8 : LOOK.MARGIN
  const LAMP_R = small ? 5 : LOOK.LAMP_R

  const wrap = (text: string): string[] => {
    const out: string[] = []
    let cur = ''
    for (const word of text.split(/\s+/).filter(Boolean)) {
      const next = cur ? cur + ' ' + word : word
      if (cur && tw(next, 'text') > LINE_WIDTH) {
        out.push(cur)
        cur = word
      } else cur = next
    }
    if (cur) out.push(cur)
    return out.length ? out : ['']
  }

  const pill = (e: IRExpr, text: string, tone: LookPill['tone']): Lay => ({
    k: 'pill',
    e,
    text,
    tone,
    w: Math.ceil(tw(text, 'chip')) + 28,
    h: CHIP_H,
    cy: CHIP_H / 2,
  })

  const series = (e: IRExpr, items: readonly IRExpr[], op: string): Lay => {
    const ks = items.map(lay)
    if (ks.length === 1) return ks[0]!
    const cy = Math.max(...ks.map((k) => k.cy))
    const below = Math.max(...ks.map((k) => k.h - k.cy))
    let x = 0
    const kids = ks.map((L) => {
      const r = { x, y: cy - L.cy, L }
      x += L.w + GAP
      return r
    })
    // "and" between two boxes, none around a piece of text riding the wire
    const ops = kids
      .slice(1)
      .map((k, i) => (k.L.k === 'inert' || kids[i]!.L.k === 'inert' ? '' : op))
    return { k: 'series', e, kids, ops, w: x - GAP, h: cy + below, cy }
  }

  function lay(e: IRExpr): Lay {
    switch (e.$type) {
      case 'TrueE':
        return pill(e, words.always, 'yes')
      case 'FalseE':
        return pill(e, words.never, 'no')
      case 'UBoolVar':
      case 'App':
        return box(e)
      case 'InertE': {
        const w = Math.ceil(tw(e.text, 'small')) + 12
        return { k: 'inert', e, text: e.text, w, h: 22, cy: 15 }
      }
      case 'And':
        if (e.call && e.args[0]) {
          // folded, one box with the call's label; open, its body in a frame named for it
          if (folded.has(e.id))
            return box({ $type: 'App', id: e.id, label: e.label ?? '' }, true)
          const name = input.callNames?.get(e.id) ?? e.label ?? ''
          return frame(e, lay(e.args[0]), name, false, true)
        }
        return series(e, e.args, words.and)
      case 'Not':
        return frame(e, lay(e.negand), words.not, true)
      case 'Implies': {
        const scope = frame(e.scope, lay(e.scope), words.if, false)
        const req = lay(e.requirement)
        const cy = Math.max(scope.cy, req.cy)
        const below = Math.max(scope.h - scope.cy, req.h - req.cy)
        return {
          k: 'series',
          e,
          kids: [
            { x: 0, y: cy - scope.cy, L: scope },
            { x: scope.w + GAP, y: cy - req.cy, L: req },
          ],
          ops: [words.then],
          w: scope.w + GAP + req.w,
          h: cy + below,
          cy,
        }
      }
      case 'Or':
        return e.consider ? consider(e) : anyOf(e)
    }
  }

  /** `text` cut short, with an ellipsis, to the widest a word is drawn. */
  const clip = (text: string): string => {
    if (tw(text, 'text') <= WORD_MAX) return text
    let lo = 0
    let hi = text.length
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1
      if (tw(text.slice(0, mid) + '…', 'text') <= WORD_MAX) lo = mid
      else hi = mid - 1
    }
    return text.slice(0, lo) + '…'
  }

  function box(e: Leaf, isFolded = false): Lay {
    // Not in a small drawing: what draws one (a duty's condition) draws a box's lines and
    // nothing beside it, so the words of a list would be lost. It says the call's label there.
    const said =
      e.phrase && !isFolded && !small ? phraseText(e.phrase) : undefined
    const { pre, text } = splitOwner(said ? said.left : e.label)
    const lines = wrap(text)
    const wid = Math.max(
      ...lines.map((l) => tw(l, 'text')),
      pre ? tw(pre, 'pre') : 0
    )
    const w = Math.max(MIN_BOX, Math.ceil(wid) + PAD * 2 + BADGE)
    const h = PAD * 2 + (pre ? PRE : 0) + lines.length * LINE
    const one: LeafLay = {
      k: 'leaf',
      e,
      ...(pre ? { pre } : {}),
      lines,
      ...(isFolded ? { folded: true } : {}),
      ...(said ? { label: said.whole } : {}),
      w,
      h,
      cy: h / 2,
    }
    return said && said.items.length ? withItems(one, w, h, said.items) : one
  }

  /**
   * The box with its list to the right: each item a word on a wire of its own, forked from
   * the box and joined again after, as the rows of an "any of" are. The box sits level with
   * the middle of the words, and the group is still the one leaf.
   */
  function withItems(
    one: LeafLay,
    cellW: number,
    cellH: number,
    items: readonly string[]
  ): Lay {
    const long = items.length > SHOW
    const cut = long && !input.expanded?.has(one.e.id)
    const shown = (cut ? items.slice(0, CUT) : items).map(clip)
    const words = shown.map((text) => ({
      text,
      w: Math.ceil(tw(text, 'text')),
    }))
    // a long list ends in a row that opens the rest, or shuts it again
    if (long) {
      const text = cut ? `and ${items.length - CUT} more` : 'show fewer'
      words.push({ text, w: Math.ceil(tw(text, 'small')) + 8 })
    }
    const x = cellW + FORK + WORD_PAD
    const stack = words.length * WORD_H
    const h = Math.max(cellH, stack)
    const top = (h - stack) / 2
    const rows = words.map((word, i) => ({
      ...word,
      x,
      y: top + i * WORD_H,
      ...(long && i === words.length - 1
        ? cut
          ? { hidden: items.length - CUT }
          : { fewer: true as const }
        : {}),
    }))
    const group: LookGroup = {
      cell: { y: (h - cellH) / 2, w: cellW, h: cellH },
      rows,
    }
    const jx = x + Math.max(...words.map((word) => word.w)) + WORD_PAD
    return { ...one, group, w: jx + FORK, h, cy: h / 2 }
  }

  function frame(
    e: IRExpr,
    L: Lay,
    tab: string,
    invert: boolean,
    call = false
  ): Lay {
    const extra = invert ? 18 : 0
    // a call's name is code, with a fold mark after it
    const nameW = call ? Math.ceil(tw(tab, 'code')) : 0
    const marks = FOLD_MARK + (input.openable ? OPEN_MARK : 0)
    const tabW = call ? nameW + 24 + marks : Math.ceil(tw(tab, 'tab')) + 24
    return {
      k: 'frame',
      e,
      tab,
      invert,
      ...(call ? { call, nameW } : {}),
      kid: { x: FRAME, y: TAB, L },
      w: Math.max(L.w + FRAME * 2 + extra, tabW),
      h: TAB + L.h + 10,
      cy: TAB + L.cy,
    }
  }

  function anyOf(e: Or): Lay {
    const heading = e.args[0]?.$type === 'InertE' ? e.args[0].text : undefined
    const items = e.args.filter(isOperative)
    if (items.length === 0)
      return lay({ $type: 'FalseE', id: e.id, label: words.never })
    const ks = items.map(lay)
    const tab = heading ?? words.any
    const iw = Math.max(
      ...ks.map((k) => k.w),
      Math.ceil(tw(tab, 'tab')) + 24 - FORK * 2
    )
    let y = TAB
    const kids = ks.map((L) => {
      const r = { x: FORK + (iw - L.w) / 2, y, L }
      y += L.h + ROW_GAP
      return r
    })
    const rails = kids.map((k) => k.y + k.L.cy)
    return {
      k: 'any',
      e,
      kids,
      rails,
      tab,
      w: iw + FORK * 2,
      h: y - ROW_GAP + 10,
      cy: (rails[0]! + rails[rails.length - 1]!) / 2,
    }
  }

  function guardOf(lane: And): GuardLay {
    const g = lane.args[0]
    if (g && (g.$type === 'UBoolVar' || g.$type === 'App') && g.chip) {
      const c = g.chipCase ?? { pattern: g.label, binds: [], covers: [] }
      const { pattern, binds } = splitBinds(c)
      let covers = c.covers.join(', ')
      if (c.covers.length > 1 && tw(covers, 'small') > 180)
        covers = words.more(c.covers[0]!, c.covers.length - 1)
      const w =
        Math.ceil(
          tw(pattern, 'chip') +
            (binds ? tw(' ' + binds, 'bind') : 0) +
            (covers ? tw(' · ' + covers, 'small') : 0)
        ) + 26
      return {
        g: 'chip',
        e: g,
        pattern,
        binds,
        covers,
        coversAll: c.covers,
        w,
        h: CHIP_H,
        cy: CHIP_H / 2,
      }
    }
    if (!g || g.$type === 'InertE') {
      const text = g?.$type === 'InertE' ? g.text : 'OTHERWISE'
      return {
        g: 'pill',
        text,
        tone: lane.lane === 'missing' ? 'miss' : 'kw',
        w: Math.ceil(tw(text, 'chip')) + 26,
        h: CHIP_H,
        cy: CHIP_H / 2,
      }
    }
    const L = lay(g)
    return { g: 'cond', L, w: L.w, h: L.h, cy: L.cy }
  }

  function consider(e: Or): Lay {
    const pattern = e.consider?.kind !== 'condition'
    const subj =
      pattern && e.consider?.scrutinee ? e.consider.scrutinee : undefined
    const tab = subj ? words.on : words.first
    const headW = subj
      ? tw(tab + ' ', 'tab') + tw(subj, 'subj') + 28
      : tw(tab, 'tab') + 24
    const { outcome } = considerOf(e, values)
    const lanes: LaneLay[] = lanesOf(e).map((lane, i) => {
      const guard = guardOf(lane)
      const missing = lane.lane === 'missing'
      const taken = outcome.taken[i] ?? 'UnknownV'
      const picked = taken === 'TrueV'
      const off = taken === 'FalseV'
      const results = lane.args.slice(1).filter(isOperative)
      let body: Lay | undefined
      let note: string | undefined
      if (missing) note = words.missing
      else if (off) note = ''
      else body = results.length ? series(lane, results, words.and) : undefined
      return {
        lane,
        guard,
        picked,
        off,
        missing,
        ...(body ? { body } : {}),
        ...(note !== undefined ? { note } : {}),
        bw: body ? body.w : Math.ceil(tw(note ?? '', 'small')) + 6,
        bh: body ? body.h : CHIP_H,
        bcy: body ? body.cy : CHIP_H / 2,
        rail: 0,
      }
    })
    const guardW = Math.max(...lanes.map((l) => l.guard.w))
    const bodyW = Math.max(...lanes.map((l) => l.bw))
    let y = TAB + 10
    for (const l of lanes) {
      const top = Math.max(CHIP_H / 2, l.bcy, l.guard.cy)
      const bot = Math.max(CHIP_H / 2, l.bh - l.bcy, l.guard.h - l.guard.cy)
      l.rail = y + top
      y += top + bot + ROW_GAP
    }
    return {
      k: 'con',
      e,
      lanes,
      guardW,
      tab,
      ...(subj ? { subj } : {}),
      w: Math.max(FORK * 2 + guardW + LANE_GAP + bodyW, Math.ceil(headW)),
      h: y - ROW_GAP + 10,
      cy: (lanes[0]!.rail + lanes[lanes.length - 1]!.rail) / 2,
    }
  }

  /* -------------------------------------------------------------- drawing */

  const nodes: LookNode[] = []
  const panels: LookPanel[] = []
  const wires: LookWire[] = []
  const texts: LookText[] = []
  const pills: LookPill[] = []
  const inverters: { x: number; y: number }[] = []
  const r1 = (n: number) => Math.round(n * 10) / 10
  const wire = (d: string, on: boolean, off = false) =>
    wires.push({ d, on, off })
  const fork = (x0: number, y0: number, x1: number, y1: number) =>
    Math.abs(y0 - y1) < 0.5
      ? `M${r1(x0)} ${r1(y0)}H${r1(x1)}`
      : `M${r1(x0)} ${r1(y0)}C${r1((x0 + x1) / 2)} ${r1(y0)} ${r1((x0 + x1) / 2)} ${r1(y1)} ${r1(x1)} ${r1(y1)}`
  /** The same curve, without its move: to continue a path. */
  const join = (x0: number, y0: number, x1: number, y1: number) =>
    fork(x0, y0, x1, y1).replace(/^M[^CH]+/, '')
  const on = (pin: boolean, e: IRExpr) => pin && val(e) === 'TrueV'

  /** Draw `L` at (ox, oy) with current `pin` arriving; says whether current leaves it. */
  function draw(L: Lay, ox: number, oy: number, pin: boolean): boolean {
    switch (L.k) {
      case 'leaf': {
        nodes.push({
          kind: 'leaf',
          id: L.e.id,
          x: r1(ox),
          y: r1(oy),
          w: L.w,
          h: L.h,
          ...(L.pre ? { pre: L.pre } : {}),
          lines: L.lines,
          label: L.label ?? L.e.label,
          value: val(L.e),
          moot: moot.has(L.e.id),
          ...(L.folded ? { folded: true } : {}),
          ...(L.group ? { group: L.group } : {}),
        })
        if (L.group) {
          // The box's right edge to each word, and from each on to the way out. These wires
          // stay grey whatever the answer: a lit wire means its branch holds, and all that an
          // answer says of the list is that the member is one of its items, not each of them.
          // The wire after the join is the parent's, lit as after any other box.
          const y = oy + L.cy
          const x0 = ox + L.group.cell.w
          const jx = ox + L.w - FORK
          for (const r of L.group.rows) {
            const ry = oy + r.y + WORD_H / 2
            wire(
              fork(x0, y, x0 + FORK, ry) + `H${r1(ox + r.x - WORD_PAD)}`,
              false
            )
            wire(
              `M${r1(ox + r.x + r.w + WORD_PAD)} ${r1(ry)}H${r1(jx)}` +
                join(jx, ry, ox + L.w, y),
              false
            )
          }
        }
        return on(pin, L.e)
      }
      case 'pill':
        pills.push({
          x: r1(ox),
          y: r1(oy),
          w: L.w,
          h: L.h,
          text: L.text,
          tone: L.tone,
        })
        return on(pin, L.e)
      case 'inert': {
        const y = oy + L.cy
        wire(`M${r1(ox)} ${r1(y)}H${r1(ox + L.w)}`, pin)
        texts.push({
          x: r1(ox + L.w / 2),
          y: r1(y - 7),
          text: L.text,
          cls: 'inert',
        })
        return pin
      }
      case 'series': {
        let p = pin
        L.kids.forEach((k, i) => {
          const out = draw(k.L, ox + k.x, oy + k.y, p)
          if (i < L.kids.length - 1) {
            const x0 = ox + k.x + k.L.w
            const x1 = ox + L.kids[i + 1]!.x
            const y = oy + L.cy
            wire(`M${r1(x0)} ${r1(y)}H${r1(x1)}`, out)
            const op = L.ops[i]
            if (op)
              texts.push({
                x: r1((x0 + x1) / 2),
                y: r1(y - 7),
                text: op,
                cls: 'op',
              })
          }
          p = out
        })
        return p
      }
      case 'any': {
        const y = oy + L.cy
        panels.push({
          kind: 'any',
          id: L.e.id,
          x: r1(ox),
          y: r1(oy),
          w: L.w,
          h: L.h,
          tab: L.tab,
          moot: moot.has(L.e.id),
        })
        const jx = ox + L.w - FORK
        L.kids.forEach((k, i) => {
          const ry = oy + L.rails[i]!
          const cx0 = ox + k.x
          const cx1 = cx0 + k.L.w
          wire(fork(ox, y, ox + FORK, ry) + `H${r1(cx0)}`, pin)
          const out = draw(k.L, cx0, oy + k.y, pin)
          wire(
            `M${r1(cx1)} ${r1(ry)}H${r1(jx)}` + join(jx, ry, ox + L.w, y),
            out
          )
        })
        return on(pin, L.e)
      }
      case 'frame': {
        const k = L.kid
        const y = oy + L.cy
        const cx0 = ox + k.x
        const cx1 = cx0 + k.L.w
        panels.push({
          kind: L.invert ? 'not' : 'frame',
          id: L.e.id,
          x: r1(ox),
          y: r1(oy),
          w: L.w,
          h: L.h,
          tab: L.tab,
          moot: moot.has(L.e.id),
          ...(L.call
            ? {
                call: true,
                foldX: r1(ox + 10 + (L.nameW ?? 0) + FOLD_MARK / 2 + 4),
                ...(input.openable
                  ? {
                      openX: r1(
                        ox + 10 + (L.nameW ?? 0) + FOLD_MARK + 4 + OPEN_MARK / 2
                      ),
                    }
                  : {}),
              }
            : {}),
        })
        wire(`M${r1(ox)} ${r1(y)}H${r1(cx0)}`, pin)
        const inner = draw(k.L, cx0, oy + k.y, pin)
        if (L.invert) {
          const bx = ox + L.w - 9
          wire(`M${r1(cx1)} ${r1(y)}H${r1(bx - 4)}`, inner)
          const out = on(pin, L.e)
          wire(`M${r1(bx + 4)} ${r1(y)}H${r1(ox + L.w)}`, out)
          inverters.push({ x: r1(bx), y: r1(y) })
          return out
        }
        wire(`M${r1(cx1)} ${r1(y)}H${r1(ox + L.w)}`, inner)
        return inner
      }
      case 'con': {
        const y = oy + L.cy
        const jx = ox + L.w - FORK
        const anyPicked = L.lanes.some((l) => l.picked)
        panels.push({
          kind: 'con',
          id: L.e.id,
          x: r1(ox),
          y: r1(oy),
          w: L.w,
          h: L.h,
          tab: L.tab,
          ...(L.subj ? { subj: L.subj } : {}),
          moot: moot.has(L.e.id) && !anyPicked,
        })
        for (const l of L.lanes) {
          const ry = oy + l.rail
          const cx = ox + FORK
          const bx = cx + L.guardW + LANE_GAP
          wire(fork(ox, y, cx, ry), pin && !l.off, l.off || l.missing)
          const g = l.guard
          const gy = ry - g.cy
          if (g.g === 'chip')
            nodes.push({
              kind: 'chip',
              id: g.e.id,
              x: r1(cx),
              y: r1(gy),
              w: g.w,
              h: g.h,
              pattern: g.pattern,
              binds: g.binds,
              covers: g.covers,
              coversAll: g.coversAll,
              label: g.e.label,
              picked: l.picked,
              off: l.off,
              missing: l.missing,
              moot: moot.has(g.e.id) && !l.picked,
            })
          else if (g.g === 'pill')
            pills.push({
              x: r1(cx),
              y: r1(gy),
              w: g.w,
              h: g.h,
              text: g.text,
              tone: g.tone,
            })
          else draw(g.L, cx, gy, pin)
          const lanePin = pin && l.picked
          if (l.body) {
            wire(`M${r1(cx + g.w)} ${r1(ry)}H${r1(bx)}`, lanePin)
            const out = draw(l.body, bx, ry - l.bcy, lanePin)
            wire(
              `M${r1(bx + l.bw)} ${r1(ry)}H${r1(jx)}` +
                join(jx, ry, ox + L.w, y),
              out
            )
          } else {
            if (l.note)
              texts.push({
                x: r1(bx),
                y: r1(ry + 4),
                text: l.note,
                cls: l.missing ? 'missnote' : 'note',
              })
            if (!l.missing)
              wire(
                `M${r1(cx + g.w + 4)} ${r1(ry)}H${r1(jx)}` +
                  join(jx, ry, ox + L.w, y),
                false,
                true
              )
          }
        }
        return on(pin, L.e)
      }
    }
  }

  const root = lay(fn.body)
  if (small?.bare) {
    draw(root, 0, 0, small.lit)
    return {
      width: root.w,
      height: root.h,
      nodes,
      panels,
      wires,
      texts,
      pills,
      inverters,
      source: { x: 0, y: root.cy },
      lamp: { x: root.w, y: root.cy, r: 0, ...input.lamp },
      small: true,
    }
  }
  const bx = small ? MARGIN + 18 : MARGIN + 30
  const top = small ? MARGIN + 2 : MARGIN + 8
  const y = top + root.cy
  const x0 = small ? MARGIN : MARGIN + 6
  const source = { x: x0, y: r1(y) }
  const lit = small?.lit ?? true
  wire(`M${x0} ${r1(y)}H${bx}`, lit)
  const out = draw(root, bx, top, lit)
  const { lamp } = input
  const labelHalf =
    Math.max(
      tw(lamp.label, 'tab'),
      lamp.detail ? tw(lamp.detail, 'small') : 0
    ) / 2
  // far enough out that the words under the circle clear the last panel
  const lx = bx + root.w + (small ? 23 : Math.max(40, Math.ceil(labelHalf) + 8))
  wire(`M${r1(bx + root.w)} ${r1(y)}H${r1(lx - LAMP_R)}`, out)
  const width = Math.ceil(
    lx + (small ? LAMP_R + 6 : Math.max(LAMP_R + 44, labelHalf + MARGIN))
  )
  const under = small ? LAMP_R : LAMP_R + 18 + (lamp.detail ? 14 : 0)
  const below = Math.max(root.h - root.cy, under)
  const height = Math.ceil(top + root.cy + below + (small ? 10 : MARGIN))
  return {
    width,
    height,
    nodes,
    panels,
    wires,
    texts,
    pills,
    inverters,
    source,
    lamp: { x: r1(lx), y: r1(y), r: LAMP_R, ...lamp },
    small: small !== undefined,
  }
}
