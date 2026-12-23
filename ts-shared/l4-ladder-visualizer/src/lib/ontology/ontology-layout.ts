/**
 * Where everything in the ontology goes, left to right from the top-left corner, at zoom 1.
 *
 * The file's actor types are frames in the first column, one card per actor (each case of
 * the type, and each party written otherwise) listing its clauses. Its other types are cards,
 * each a column to the right of the furthest card that refers to it, so references read
 * left to right. The types of each file it imports, and of each library (when shown), follow
 * in a framed column of their own. Edges go from the row that names a type to that type's
 * card; a selected clause also gets an edge to its event.
 *
 * Pure: it takes a way to measure text and returns places and sizes; the pane draws them.
 */
import type {
  Ontology,
  OntologyActor,
  OntologyActorType,
  OntologyClause,
  OntologyField,
  OntologyModal,
  OntologyPiece,
  OntologyType,
  OntologyTypeExpr,
} from 'jl4-client-rpc'

/** The type faces the layout measures with; the stylesheet sets the same ones. */
export type OntologyFont =
  | 'title' // a card's or frame's heading: 600 12.5px
  | 'codeTitle' // a type's name in a heading: 12.5px, in the editor's font
  | 'code' // a type in a row: 11px, in the editor's font
  | 'text' // a row: 12px
  | 'small' // a type, a deadline, HAS: 11px
  | 'case' // a case of a type: 600 12px
  | 'pill' // MUST, MAY …: 700 9.5px
  | 'badge' // EVENTS, ONE OF …: 600 9.5px, upper case

export type OntologyMeasure = (text: string, font: OntologyFont) => number

/** The sizes, in pixels at zoom 1. */
export const SIZES = {
  /** Round the graph on the right and at the foot. */
  MARGIN: 16,
  /** Above the graph and left of it. */
  INSET: 32,
  COLUMN_GAP: 64,
  CARD_GAP: 16,
  /** Between the actor cards in a frame. */
  ACTOR_GAP: 8,
  HEADER: 30,
  ACTOR_HEADER: 28,
  BORDER: 1.5,
  PAD: 4,
  ROW: {
    field: 22,
    case: 24,
    cfield: 22,
    synonym: 22,
    has: 22,
    clause: 26,
    note: 22,
  },
  MIN_CARD: 160,
  MAX_CARD: 540,
  /** A frame's heading, and its padding round the cards. */
  FRAME_HEAD: 38,
  FRAME_PAD: 10,
  GROUP_HEAD: 34,
} as const

export type RowKind = keyof typeof SIZES.ROW

export interface Located {
  uri: string
  line: number | null
}

interface RowBase {
  /** Unique in its card. */
  key: string
  /** Its middle, from the top of the card. */
  y: number
  h: number
  /** Where it is written. */
  at: Located | null
}

export type Row =
  | (RowBase & {
      kind: 'field' | 'cfield'
      name: string
      type: OntologyTypeExpr
      computed: boolean
    })
  | (RowBase & { kind: 'case'; name: string })
  | (RowBase & { kind: 'synonym'; type: OntologyTypeExpr })
  | (RowBase & { kind: 'has'; name: string; type: OntologyTypeExpr })
  | (RowBase & {
      kind: 'clause'
      modal: OntologyModal
      name: string
      /** The case of the event type it names, when the file declares it. */
      event: string | null
      eventType: string | null
      /** Every clause of this actor with this modal and event. */
      clauses: OntologyClause[]
    })
  | (RowBase & { kind: 'note'; text: string })

/** A row before it is placed. */
type RowSpec = Row extends infer R
  ? R extends Row
    ? Omit<R, 'y' | 'h'>
    : never
  : never

export type CardBadge = 'events' | 'one of' | null

export interface Card {
  /** The node's id: a type's id (t3), or an actor's (a1.2). */
  id: string
  /** What stays the same across edits, to remember that it is collapsed: its file and name. */
  key: string
  kind: 'type' | 'actor'
  x: number
  y: number
  w: number
  h: number
  title: string
  /** A type's parameters, after its name: Box OF a. */
  params: string[]
  badge: CardBadge
  rows: Row[]
  /** What its rows are, counted, as its heading shows when it is collapsed: 4 fields. Empty
   *  when it cannot collapse. */
  summary: string
  /** Its rows are hidden: it is its heading. */
  collapsed: boolean
  /** An actor with no clause. */
  muted: boolean
  at: Located | null
  /** What a search matches against. */
  words: string[]
  /** The middle of its heading, from its top. */
  headerY: number
  /** Which column it is in, to route its edges. */
  column: number
}

export interface Frame {
  /** An actor type's id, or a module's URI. */
  id: string
  kind: 'actors' | 'import' | 'library'
  x: number
  y: number
  w: number
  h: number
  title: string
  badge: string
  at: Located | null
}

export interface Edge {
  id: string
  /** The card and row it leaves from. */
  from: { card: string; row: string }
  /** The card it goes to, at its heading, or at a row of it. */
  to: { card: string; row?: string }
  kind: 'ref' | 'event'
  /** From an actor frame to an event type its clauses use. */
  fromFrame?: string
  d: string
  /** The arrow's tip and the direction it arrives in, for its head. */
  tip: { x: number; y: number; dir: 'r' | 'l' }
}

export interface OntologyScene {
  cards: Card[]
  frames: Frame[]
  /** Edges drawn always: a row naming a type, to that type. */
  edges: Edge[]
  width: number
  height: number
  /** A type's id → the card or frame that draws it. */
  anchors: Map<string, Anchor>
}

export interface Anchor {
  x: number
  y: number
  w: number
  h: number
  /** Where an edge to it arrives, from the top. */
  headerY: number
  /** Which column it is in, to route an edge to it. */
  column: number
}

export interface LayoutInput {
  ontology: Ontology
  measure: OntologyMeasure
  /** Draw the libraries' types too. */
  libraries: boolean
  /** Draw the types of the files it imports too (true when left out). */
  imports?: boolean
  /** The keys of the cards whose rows are hidden. */
  collapsed?: ReadonlySet<string>
}

const clamp = (v: number, lo: number, hi: number) =>
  Math.max(lo, Math.min(hi, v))

/** A type as written: its pieces, spaces and commas included. */
export function typeText(t: OntologyTypeExpr): string {
  return t.pieces.map((p) => p.text).join('')
}

/** The types a type, field or synonym refers to. */
const refsOf = (t: OntologyTypeExpr | null): string[] =>
  t ? t.pieces.flatMap((p: OntologyPiece) => (p.ref ? [p.ref] : [])) : []

/** The rows of a type's card. */
function typeRows(t: OntologyType): RowSpec[] {
  const at = (line: number | null): Located => ({ uri: t.module, line })
  if (t.kind === 'synonym' && t.synonym)
    return [{ key: 'syn', kind: 'synonym', type: t.synonym, at: at(t.line) }]
  if (t.kind === 'enum')
    return t.cases.flatMap((c) => [
      { key: c.id, kind: 'case' as const, name: c.name, at: at(c.line) },
      ...c.fields.map((f, i) => ({
        key: `${c.id}.${i}`,
        kind: 'cfield' as const,
        name: f.name,
        type: f.type,
        computed: f.computed,
        at: at(f.line),
      })),
    ])
  return t.fields.map((f, i) => ({
    key: `f${i}`,
    kind: 'field' as const,
    name: f.name,
    type: f.type,
    computed: f.computed,
    at: at(f.line),
  }))
}

/** The rows of an actor's card: what it HAS, then its clauses, one row for each modal and
 *  event, in the order they are first written. */
function actorRows(a: OntologyActor, typeUri: string): RowSpec[] {
  const has = a.fields.map((f: OntologyField, i) => ({
    key: `h${i}`,
    kind: 'has' as const,
    name: f.name,
    type: f.type,
    at: { uri: typeUri, line: f.line },
  }))
  const groups = new Map<string, OntologyClause[]>()
  for (const c of a.clauses) {
    const k = `${c.modal}\u0000${c.event ?? c.eventName}`
    const g = groups.get(k)
    if (g) g.push(c)
    else groups.set(k, [c])
  }
  const clauses = [...groups.values()].map((cs, i) => {
    const c = cs[0]!
    return {
      key: `c${i}`,
      kind: 'clause' as const,
      modal: c.modal,
      name: c.eventName,
      event: c.event,
      eventType: c.eventType,
      clauses: cs,
      at: { uri: c.module, line: c.line },
    }
  })
  if (clauses.length === 0 && a.case !== null)
    return [
      ...has,
      { key: 'none', kind: 'note' as const, text: 'No clauses', at: null },
    ]
  return [...has, ...clauses]
}

/** How wide a row wants to be. */
function rowWidth(r: RowSpec, m: OntologyMeasure): number {
  const typeW = (t: OntologyTypeExpr) => m(typeText(t), 'code')
  const inner = 4 * 2 + 6 * 2 // the row's margin and padding
  switch (r.kind) {
    case 'field':
      return inner + m(r.name, 'text') + 8 + typeW(r.type)
    case 'cfield':
      return inner + 12 + m(r.name, 'text') + 8 + typeW(r.type)
    case 'case':
      return inner + m(r.name, 'case')
    case 'synonym':
      return inner + m('IS ', 'code') + typeW(r.type)
    case 'has':
      return inner + m('HAS ', 'small') + m(r.name, 'small') + 8 + typeW(r.type)
    case 'clause': {
      const pill = m(r.modal, 'pill') + 10
      const due = r.clauses[0]!.due
      const right =
        r.clauses.length > 1
          ? m(`×${r.clauses.length}`, 'small') + 14
          : due
            ? m(`within ${due}`, 'small')
            : 0
      return inner + pill + 7 + m(r.name, 'text') + (right ? 8 + right : 0)
    }
    case 'note':
      return inner + m(r.text, 'small')
  }
}

function headerWidth(
  title: string,
  params: string[],
  badge: string | null,
  summary: string,
  font: OntologyFont,
  m: OntologyMeasure
): number {
  const name = params.length ? `${title} OF ${params.join(', ')}` : title
  return (
    SIZES.BORDER * 2 +
    10 * 2 +
    14 +
    6 +
    m(name, font) +
    (badge ? 12 + m(badge.toUpperCase(), 'badge') : 0) +
    // Its count when collapsed, and the chevron that collapses it.
    (summary ? 8 + m(summary, 'small') + 6 + 16 : 0)
  )
}

const counted = (n: number, one: string) => `${n} ${one}${n === 1 ? '' : 's'}`

/** A card's rows, counted, for its heading when it is collapsed; empty when there is nothing
 *  to hide (a synonym's one line, or an actor with no clauses). */
function summaryOf(rows: RowSpec[], badge: CardBadge): string {
  const n = (k: RowSpec['kind']) => rows.filter((r) => r.kind === k).length
  const parts: string[] = []
  const fields = n('field') + n('has')
  if (fields) parts.push(counted(fields, 'field'))
  if (n('case'))
    parts.push(counted(n('case'), badge === 'events' ? 'event' : 'case'))
  const clauses = rows.reduce(
    (s, r) => s + (r.kind === 'clause' ? r.clauses.length : 0),
    0
  )
  if (clauses) parts.push(counted(clauses, 'clause'))
  return parts.join(' · ')
}

/** Places the rows of a card from its top, and returns its height. */
function placeRows(
  rows: RowSpec[],
  header: number
): {
  rows: Row[]
  h: number
} {
  let y = SIZES.BORDER + header + SIZES.PAD
  const out = rows.map((r) => {
    const h = SIZES.ROW[r.kind]
    const row = { ...r, y: y + h / 2, h } as Row
    y += h
    return row
  })
  return { rows: out, h: Math.round(y + SIZES.PAD + SIZES.BORDER) }
}

/** A card, sized, at 0,0. */
function makeCard(
  id: string,
  kind: Card['kind'],
  title: string,
  params: string[],
  badge: CardBadge,
  rows: RowSpec[],
  at: Located | null,
  muted: boolean,
  m: OntologyMeasure,
  { key, collapsed }: { key: string; collapsed: ReadonlySet<string> }
): Card {
  const header = kind === 'actor' ? SIZES.ACTOR_HEADER : SIZES.HEADER
  const placed = placeRows(rows, header)
  const summary = summaryOf(rows, badge)
  const folded = summary !== '' && collapsed.has(key)
  // As wide collapsed as not, so that collapsing moves nothing sideways.
  const w = Math.ceil(
    clamp(
      Math.max(
        headerWidth(
          title,
          params,
          badge,
          summary,
          kind === 'actor' ? 'title' : 'codeTitle',
          m
        ),
        ...rows.map((r) => rowWidth(r, m) + SIZES.BORDER * 2)
      ),
      SIZES.MIN_CARD,
      SIZES.MAX_CARD
    )
  )
  const words = [
    title,
    ...rows.flatMap((r) =>
      'name' in r ? [r.name] : r.kind === 'synonym' ? [typeText(r.type)] : []
    ),
  ]
  return {
    id,
    key,
    kind,
    x: 0,
    y: 0,
    w,
    h: folded ? Math.round(SIZES.BORDER * 2 + header) : placed.h,
    title,
    params,
    badge,
    rows: placed.rows,
    summary,
    collapsed: folded,
    muted,
    at,
    words,
    headerY: SIZES.BORDER + header / 2,
    column: 0,
  }
}

const typeBadge = (t: OntologyType): CardBadge =>
  t.events ? 'events' : t.kind === 'enum' ? 'one of' : null

/** The refs of everything a type's card names. */
function typeRefs(t: OntologyType): string[] {
  return [
    ...refsOf(t.synonym),
    ...t.fields.flatMap((f) => refsOf(f.type)),
    ...t.cases.flatMap((c) => c.fields.flatMap((f) => refsOf(f.type))),
  ]
}

/** A unit of the root's columns: an actor frame, or a type's card. */
interface Unit {
  id: string
  /** The type ids it names. */
  refs: string[]
  /** It must start a row of references (an actor frame). */
  source: boolean
  /** The cards it holds. */
  cards: Card[]
  w: number
  h: number
  /** Puts it, and what it holds, with its top-left corner at x, y. */
  place(x: number, y: number): void
}

/**
 * Columns for the root's units: each one column right of the furthest unit that names it,
 * a reference back (a cycle) ignored; then each column ordered by where what names it sits.
 */
function columnsOf(units: Unit[]): Unit[][] {
  const byId = new Map(units.map((u) => [u.id, u]))
  const order = new Map(units.map((u, i) => [u.id, i]))
  const out = new Map<string, string[]>()
  for (const u of units)
    out.set(
      u.id,
      [...new Set(u.refs)].filter(
        (r) => r !== u.id && byId.has(r) && !byId.get(r)!.source
      )
    )
  // Drop the references that close a cycle: a depth-first walk in declaration order.
  const state = new Map<string, 'open' | 'done'>()
  const forward = new Map<string, string[]>()
  const walk = (id: string) => {
    state.set(id, 'open')
    const keep: string[] = []
    for (const r of out.get(id)!) {
      const s = state.get(r)
      if (s === 'open') continue
      keep.push(r)
      if (s === undefined) walk(r)
    }
    forward.set(id, keep)
    state.set(id, 'done')
  }
  const named = new Set([...out.values()].flat())
  for (const u of units) if (!named.has(u.id) && !state.has(u.id)) walk(u.id)
  for (const u of units) if (!state.has(u.id)) walk(u.id)

  // Longest path from the sources, in a topological order.
  const indeg = new Map(units.map((u) => [u.id, 0]))
  for (const rs of forward.values())
    for (const r of rs) indeg.set(r, indeg.get(r)! + 1)
  const rank = new Map(units.map((u) => [u.id, 0]))
  const queue = units.filter((u) => indeg.get(u.id) === 0).map((u) => u.id)
  while (queue.length) {
    const id = queue.shift()!
    for (const r of forward.get(id)!) {
      rank.set(r, Math.max(rank.get(r)!, rank.get(id)! + 1))
      indeg.set(r, indeg.get(r)! - 1)
      if (indeg.get(r) === 0) queue.push(r)
    }
  }

  const columns: Unit[][] = []
  for (const u of units) (columns[rank.get(u.id)!] ??= []).push(u)
  // Order each column by the mean place of what names it in the columns before.
  const place = new Map<string, number>()
  columns.forEach((col, ci) => {
    if (ci > 0) {
      const named = (u: Unit) => {
        const ps: number[] = []
        for (const [from, rs] of forward)
          if (rs.includes(u.id) && place.has(from)) ps.push(place.get(from)!)
        return ps.length
          ? ps.reduce((a, b) => a + b, 0) / ps.length
          : Number.POSITIVE_INFINITY
      }
      const key = new Map(col.map((u) => [u.id, named(u)]))
      col.sort(
        (a, b) =>
          key.get(a.id)! - key.get(b.id)! || order.get(a.id)! - order.get(b.id)!
      )
    }
    col.forEach((u, i) => place.set(u.id, i))
  })
  return columns.filter((c) => c && c.length > 0)
}

export function layoutOntology({
  ontology,
  measure: m,
  libraries,
  imports = true,
  collapsed = new Set(),
}: LayoutInput): OntologyScene {
  const root = ontology.modules.find((mod) => mod.role === 'root')
  const typeById = new Map(ontology.types.map((t) => [t.id, t]))
  const actorTypes = new Map(
    ontology.actors.map((a: OntologyActorType) => [a.type, a])
  )

  const cards: Card[] = []
  const frames: Frame[] = []
  const anchors = new Map<string, Anchor>()

  // The root's units: its actor frames, then its other types.
  const units: Unit[] = []
  ontology.actors.forEach((at, ai) => {
    const t = typeById.get(at.type)
    if (!t) return
    const inner: Card[] = []
    // A record's own fields, for a record of parties.
    if (t.kind !== 'enum' && typeRows(t).length > 0)
      inner.push(
        makeCard(
          t.id + '.type',
          'type',
          t.name,
          t.params,
          null,
          typeRows(t),
          { uri: t.module, line: t.line },
          false,
          m,
          { key: `${t.module}#${t.name}`, collapsed }
        )
      )
    at.actors.forEach((a, i) => {
      const caseLine =
        t.cases.find((c) => c.id === a.case)?.line ?? a.clauses[0]?.line ?? null
      const caseUri =
        a.case !== null ? t.module : (a.clauses[0]?.module ?? t.module)
      inner.push(
        makeCard(
          `a${ai + 1}.${i + 1}`,
          'actor',
          a.name,
          [],
          null,
          actorRows(a, t.module),
          { uri: caseUri, line: caseLine },
          a.clauses.length === 0,
          m,
          { key: `${t.module}#${t.name}#${a.name}`, collapsed }
        )
      )
    })
    if (inner.length === 0) return
    // A search for the actor type finds its actors.
    for (const c of inner) if (c.kind === 'actor') c.words.push(t.name)
    const iw = Math.max(...inner.map((c) => c.w))
    const titleW =
      m(t.name, 'codeTitle') + m(`ACTORS · ${at.actors.length}`, 'badge') + 50
    const w = Math.ceil(Math.max(iw + SIZES.FRAME_PAD * 2, titleW))
    for (const c of inner) c.w = w - SIZES.FRAME_PAD * 2
    const h =
      SIZES.FRAME_HEAD +
      inner.reduce((s, c) => s + c.h, 0) +
      SIZES.ACTOR_GAP * (inner.length - 1) +
      SIZES.FRAME_PAD
    const refs = [
      ...typeRefs(t),
      ...at.actors.flatMap((a) => [
        ...a.fields.flatMap((f) => refsOf(f.type)),
        ...a.clauses.flatMap((c) => (c.eventType ? [c.eventType] : [])),
      ]),
    ]
    const frame: Frame = {
      id: t.id,
      kind: 'actors',
      x: 0,
      y: 0,
      w,
      h,
      title: t.name,
      badge: `actors · ${at.actors.length}`,
      at: { uri: t.module, line: t.line },
    }
    units.push({
      id: t.id,
      refs,
      source: true,
      cards: inner,
      w,
      h,
      place(x, y) {
        frame.x = x
        frame.y = y
        let cy = y + SIZES.FRAME_HEAD
        for (const c of inner) {
          c.x = x + SIZES.FRAME_PAD
          c.y = cy
          cy += c.h + SIZES.ACTOR_GAP
        }
      },
    })
    frames.push(frame)
    cards.push(...inner)
    anchors.set(t.id, {
      x: 0,
      y: 0,
      w,
      h,
      headerY: 7 + 9,
      column: 0,
    })
  })

  const rootTypes = ontology.types.filter(
    (t) => t.module === root?.uri && !actorTypes.has(t.id)
  )
  for (const t of rootTypes) {
    const card = makeCard(
      t.id,
      'type',
      t.name,
      t.params,
      typeBadge(t),
      typeRows(t),
      { uri: t.module, line: t.line },
      false,
      m,
      { key: `${t.module}#${t.name}`, collapsed }
    )
    cards.push(card)
    units.push({
      id: t.id,
      refs: typeRefs(t),
      source: false,
      cards: [card],
      w: card.w,
      h: card.h,
      place(x, y) {
        card.x = x
        card.y = y
      },
    })
  }

  // The root's columns, then a column for each imported file and each library.
  let x: number = SIZES.INSET
  let bottom: number = SIZES.INSET
  let column = 0
  const unitIds = new Set(units.map((u) => u.id))
  for (const col of columnsOf(units)) {
    const w = Math.max(...col.map((u) => u.w))
    let y = SIZES.INSET
    for (const u of col) {
      u.place(x, y)
      for (const c of u.cards) c.column = column
      const a = anchors.get(u.id)
      if (a) Object.assign(a, { x, y, column })
      y += u.h + SIZES.CARD_GAP
    }
    bottom = Math.max(bottom, y - SIZES.CARD_GAP)
    x += w + SIZES.COLUMN_GAP
    column++
  }

  for (const mod of ontology.modules) {
    if (mod.role === 'root') continue
    if (mod.role === 'library' && !libraries) continue
    if (mod.role === 'import' && !imports) continue
    const ts = ontology.types.filter(
      (t) => t.module === mod.uri && !unitIds.has(t.id)
    )
    if (ts.length === 0) continue
    const inner = ts.map((t) =>
      makeCard(
        t.id,
        'type',
        t.name,
        t.params,
        typeBadge(t),
        typeRows(t),
        { uri: t.module, line: t.line },
        false,
        m,
        { key: `${t.module}#${t.name}`, collapsed }
      )
    )
    const badge = mod.role === 'library' ? 'library' : 'imported'
    const titleW = m(mod.label, 'title') + m(badge.toUpperCase(), 'badge') + 50
    const w = Math.ceil(
      Math.max(Math.max(...inner.map((c) => c.w)) + SIZES.FRAME_PAD * 2, titleW)
    )
    let y = SIZES.INSET + SIZES.GROUP_HEAD
    for (const c of inner) {
      c.x = x + SIZES.FRAME_PAD
      c.y = y
      c.w = w - SIZES.FRAME_PAD * 2
      c.column = column
      y += c.h + SIZES.CARD_GAP
    }
    const h = y - SIZES.CARD_GAP + 12 - SIZES.INSET
    frames.push({
      id: mod.uri,
      kind: mod.role === 'library' ? 'library' : 'import',
      x,
      y: SIZES.INSET,
      w,
      h,
      title: mod.label,
      badge,
      at: { uri: mod.uri, line: 1 },
    })
    cards.push(...inner)
    bottom = Math.max(bottom, SIZES.INSET + h)
    x += w + SIZES.COLUMN_GAP
    column++
  }

  for (const c of cards) {
    if (c.kind !== 'type' || c.id.endsWith('.type')) continue
    anchors.set(c.id, {
      x: c.x,
      y: c.y,
      w: c.w,
      h: c.h,
      headerY: c.headerY,
      column: c.column,
    })
  }

  // The edges: from each row that names a type drawn here, to that type; from a collapsed
  // card's heading, once for each type its rows name.
  const edges: Edge[] = []
  for (const c of cards) {
    const sent = new Set<string>()
    for (const r of c.rows) {
      const t =
        r.kind === 'field' ||
        r.kind === 'cfield' ||
        r.kind === 'has' ||
        r.kind === 'synonym'
          ? r.type
          : null
      if (!t) continue
      for (const ref of new Set(refsOf(t))) {
        const to = anchors.get(ref)
        const own = c.id === ref || c.id === ref + '.type'
        if (!to || own) continue
        if (c.collapsed && sent.has(ref)) continue
        sent.add(ref)
        const row = c.collapsed ? '' : r.key
        edges.push(
          edgeBetween(
            c.collapsed ? `${c.id}->${ref}` : `${c.id}/${r.key}->${ref}`,
            { card: c.id, row },
            { card: ref },
            'ref',
            {
              x: c.x,
              y: c.y + (c.collapsed ? c.headerY : r.y),
              w: c.w,
              column: c.column,
            },
            { ...to, y: to.y + to.headerY }
          )
        )
      }
    }
  }
  // From each actor frame to the event types its clauses use: the clauses themselves link
  // when selected.
  for (const f of frames) {
    if (f.kind !== 'actors') continue
    const at = actorTypes.get(f.id)
    if (!at) continue
    const events = new Set(
      at.actors.flatMap((a) =>
        a.clauses.flatMap((c) => (c.eventType ? [c.eventType] : []))
      )
    )
    const fa = anchors.get(f.id)!
    for (const ev of events) {
      const to = anchors.get(ev)
      if (!to) continue
      edges.push({
        ...edgeBetween(
          `${f.id}=>${ev}`,
          { card: f.id, row: '' },
          { card: ev },
          'ref',
          { x: f.x, y: f.y + fa.headerY, w: f.w, column: fa.column },
          { ...to, y: to.y + to.headerY }
        ),
        fromFrame: f.id,
      })
    }
  }

  const right = Math.max(
    x - SIZES.COLUMN_GAP,
    ...cards.map((c) => c.x + c.w),
    SIZES.MARGIN
  )
  return {
    cards,
    frames,
    edges,
    width: Math.ceil(right + SIZES.MARGIN),
    height: Math.ceil(
      Math.max(bottom, ...frames.map((f) => f.y + f.h)) + SIZES.MARGIN
    ),
    anchors,
  }
}

/**
 * An edge between two places: a row's side to a card's heading, as a curve that leaves and
 * arrives level. Right of it: out the row's right side, into the card's left. In the same
 * column: out the left side and back in. Left of it: out the left, into the card's right.
 */
export function edgeBetween(
  id: string,
  from: Edge['from'],
  to: Edge['to'],
  kind: Edge['kind'],
  a: { x: number; y: number; w: number; column: number },
  b: { x: number; y: number; w: number; column: number }
): Edge {
  let x1: number, x2: number, d1: 1 | -1, d2: 1 | -1
  if (b.column > a.column) {
    x1 = a.x + a.w
    d1 = 1
    x2 = b.x - 1
    d2 = 1
  } else if (b.column === a.column) {
    x1 = a.x
    d1 = -1
    x2 = b.x - 1
    d2 = 1
  } else {
    x1 = a.x
    d1 = -1
    x2 = b.x + b.w + 1
    d2 = -1
  }
  const y1 = a.y
  const y2 = b.y
  const head = 3
  const ex = x2 - d2 * head
  const reach = Math.max(
    26,
    0.42 * Math.abs(x2 - x1),
    b.column === a.column ? 0.18 * Math.abs(y2 - y1) : 0
  )
  const r = (n: number) => Math.round(n * 10) / 10
  const d =
    `M ${r(x1)} ${r(y1)} C ${r(x1 + d1 * reach)} ${r(y1)} ` +
    `${r(ex - d2 * reach)} ${r(y2)} ${r(ex)} ${r(y2)}`
  return {
    id,
    from,
    to,
    kind,
    d,
    tip: { x: x2, y: y2, dir: d2 > 0 ? 'r' : 'l' },
  }
}

/** The edge from a selected clause to its event's row in its event type's card. */
export function clauseEdge(
  scene: OntologyScene,
  cardId: string,
  rowKey: string
): Edge | undefined {
  const c = scene.cards.find((c) => c.id === cardId)
  const r = c?.rows.find((r) => r.key === rowKey)
  if (!c || c.collapsed || !r || r.kind !== 'clause' || !r.eventType)
    return undefined
  const target = scene.cards.find((t) => t.id === r.eventType)
  // Its event's row, unless the event type's card is collapsed: then its heading.
  const tr = target?.collapsed
    ? undefined
    : target?.rows.find((t) => t.key === r.event)
  if (!target) return undefined
  const ca = { x: c.x, y: c.y + r.y, w: c.w, column: c.column }
  const ta = {
    x: target.x,
    y: target.y + (tr ? tr.y : target.headerY),
    w: target.w,
    column: target.column,
  }
  return edgeBetween(
    `${cardId}/${rowKey}=>${r.eventType}`,
    { card: cardId, row: rowKey },
    { card: target.id, row: tr?.key },
    'event',
    ca,
    ta
  )
}
