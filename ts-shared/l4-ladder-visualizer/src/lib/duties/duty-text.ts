/**
 * The text of a duty, broken into lines and measured: the layout needs its height before it is
 * on the page. Pure.
 */
import {
  fromVizFunDecl,
  nodeValues,
  type FunDecl,
  type NodeId,
  type UBoolValue,
} from '@repo/ladder-core'
import type { FunDecl as VizFunDecl } from '@repo/viz-expr'
import type { DutyClause, DutyFailure, DutyModal } from 'jl4-client-rpc'
import { displayLabel as plain, forDisplay } from '../model/ladder-model.js'
import { sameSpaces, wordsOf } from '../model/one-space.js'
import { guardsOf, isBox, type Cases } from './cases.js'
import {
  L4_WORDS,
  look,
  type Font,
  type LookScene,
  type Measure,
} from '../view/look.js'

/** A run of text in one face. */
export interface Piece {
  readonly text: string
  /** `name`: who a duty is on; `modal` and `key`: L4's keywords; `code`: an identifier or a
   *  value; `text` and `row`: what the author says, on a card and in its rows. */
  readonly as: 'name' | 'modal' | 'key' | 'code' | 'text' | 'row'
}
export type Line = readonly Piece[]

const FACE: Record<Piece['as'], Font> = {
  name: 'bold',
  modal: 'key',
  key: 'key',
  code: 'code',
  text: 'text',
  row: 'bind',
}

export const SIZE = {
  /** A card, and the space around its text (the border in it). */
  CARD: 300,
  PAD_X: 13,
  PAD_TOP: 9,
  PAD_BOTTOM: 10,
  LINE: 18,
  /** A part under a card's head: its keyword with the space above it, and a line under that. */
  KEY: 22,
  ROW: 17,
  /** Between the keyword and a drawn condition. */
  OVER: 5,
  /** Under a drawn condition. */
  AFTER: 4,
  /** Around a modal in its box. */
  MODAL: 12,
} as const

const INNER = SIZE.CARD - SIZE.PAD_X * 2

/** The size of a condition's text next to a decision graph's. */
export const CONDITION_SCALE = 12 / 13

/** Break pieces into lines of at most `width`. */
export function fill(
  pieces: readonly Piece[],
  width: number,
  measure: Measure
): { lines: Line[]; w: number } {
  const wide = (p: Piece) =>
    measure(p.text, FACE[p.as]) + (p.as === 'modal' ? SIZE.MODAL : 0)
  const lines: Piece[][] = []
  let line: Piece[] = []
  let used = 0
  let widest = 0
  const end = () => {
    if (line.length) lines.push(line)
    widest = Math.max(widest, used)
    line = []
    used = 0
  }
  const add = (p: Piece) => {
    const last = line.at(-1)
    const w = wide(p)
    const gap = last ? measure(' ', FACE[last.as === p.as ? p.as : 'text']) : 0
    if (last && used + gap + w > width) {
      end()
      add(p)
      return
    }
    if (w > width && p.text.length > 1 && p.as !== 'modal') {
      // a word longer than the line: as much of it as fits
      let n = p.text.length - 1
      while (n > 1 && wide({ ...p, text: p.text.slice(0, n) }) > width) n--
      line.push({ ...p, text: p.text.slice(0, n) })
      used = width
      end()
      add({ ...p, text: p.text.slice(n) })
      return
    }
    if (last && last.as === p.as && p.as !== 'modal')
      line[line.length - 1] = { ...last, text: `${last.text} ${p.text}` }
    else line.push(p)
    used += gap + w
  }
  for (const p of pieces)
    if (p.as === 'modal') add(p)
    else for (const text of wordsOf(p.text)) add({ text, as: p.as })
  end()
  return { lines, w: Math.ceil(widest) }
}

/** A duty's PROVIDED as its card shows it. */
export type Condition =
  /** Its text, in the row's column. */
  | { readonly as: 'text'; readonly lines: readonly Line[] }
  /** One box, which is all there is to it. */
  | {
      readonly as: 'box'
      readonly id: NodeId
      readonly lines: readonly Line[]
    }
  | {
      readonly as: 'graph'
      readonly fn: FunDecl
      /** Before it was put to anything. */
      readonly scene: LookScene
      /** What it came to can be drawn: a CONSIDER leaves cases out, and would change size. */
      readonly fixed: boolean
    }

export interface CardText {
  readonly w: number
  readonly h: number
  readonly modal: DutyModal
  readonly who: readonly Line[]
  readonly what: readonly Line[]
  readonly provided: Condition | null
  readonly within: readonly Line[]
  /** The card has a row for its deadline and what became of it. */
  readonly timed: boolean
  /** A point in time does not fit after the WITHIN: it goes under it. */
  readonly below: boolean
  /** All in one line, for its name. */
  readonly label: string
}

/** What a condition's boxes came to, as `look` wants it. */
export function conditionScene(
  fn: FunDecl,
  tests: ReadonlyMap<number, boolean> | undefined,
  measure: Measure
): LookScene {
  const values = nodeValues(
    fn.body,
    new Map<NodeId, UBoolValue>(
      [...(tests ?? [])].map(([id, v]) => [id, v ? 'TrueV' : 'FalseV'])
    )
  )
  return sceneOf(fn, values, tests !== undefined, measure)
}

/** A condition drawn as a part of a duty or of an IF; `lit` once it has been come to. */
export function sceneOf(
  fn: FunDecl,
  values: ReadonlyMap<NodeId, UBoolValue>,
  lit: boolean,
  measure: Measure,
  moot: ReadonlySet<NodeId> = new Set()
): LookScene {
  const whole = lit ? (values.get(fn.body.id) ?? 'UnknownV') : 'UnknownV'
  return look({
    fn,
    values,
    moot,
    measure,
    words: L4_WORDS,
    small: { lit },
    lamp: {
      tone: whole === 'TrueV' ? 'yes' : whole === 'FalseV' ? 'no' : 'unk',
      label: '',
    },
  })
}

function conditionOf(
  provided: string,
  ladder: VizFunDecl | null,
  measure: Measure
): Condition {
  if (ladder) {
    // a call is one box: the run says what it came to, not what is in it
    const fn = forDisplay(fromVizFunDecl(ladder).fn)
    const { body } = fn
    if (body.$type === 'UBoolVar' || body.$type === 'App')
      return {
        as: 'box',
        id: body.id,
        lines: fill(
          [{ text: plain(body.label), as: 'row' }],
          INNER - 20,
          measure
        ).lines,
      }
    return {
      as: 'graph',
      fn,
      scene: conditionScene(fn, undefined, measure),
      fixed: !JSON.stringify(body).includes('"consider"'),
    }
  }
  return {
    as: 'text',
    lines: fill([{ text: plain(provided), as: 'row' }], INNER, measure).lines,
  }
}

/** The height of a drawn condition. */
export function conditionHeight(c: Condition): number {
  switch (c.as) {
    case 'text':
      return c.lines.length * SIZE.ROW
    case 'box':
      return c.lines.length * SIZE.ROW + 14
    case 'graph':
      return Math.ceil(c.scene.height * CONDITION_SCALE)
  }
}

/**
 * A duty as a card.
 *
 * @param ladder its PROVIDED as a decision graph; without one it is its text.
 * @param when how wide a point in time can get, 0 for a tree without a run.
 */
export function cardText(
  d: DutyClause,
  ladder: VizFunDecl | null,
  when: number,
  measure: Measure
): CardText {
  const provided =
    d.provided === null ? null : conditionOf(d.provided, ladder, measure)
  const w =
    provided?.as === 'graph'
      ? Math.max(
          SIZE.CARD,
          Math.ceil(provided.scene.width * CONDITION_SCALE) + SIZE.PAD_X * 2
        )
      : SIZE.CARD
  const inner = w - SIZE.PAD_X * 2
  const who = fill(
    [
      { text: plain(d.party), as: 'name' },
      { text: d.modal, as: 'modal' },
    ],
    inner,
    measure
  ).lines
  const what = fill(
    [
      { text: plain(d.action), as: 'text' },
      { text: d.inputs.map(plain).join(' '), as: 'code' },
    ],
    inner,
    measure
  ).lines
  const within =
    d.within === null
      ? { lines: [], w: 0 }
      : fill([{ text: plain(d.within), as: 'row' }], inner, measure)
  const last = within.lines.at(-1)
  const lastWidth = last ? fill(last, inner, measure).w : 0
  const below = when > 0 && lastWidth > 0 && lastWidth + 10 + when > inner
  const timed = when > 0 || within.lines.length > 0
  const h =
    SIZE.PAD_TOP +
    (who.length + what.length) * SIZE.LINE +
    (provided === null
      ? 0
      : provided.as === 'text'
        ? SIZE.KEY + conditionHeight(provided)
        : SIZE.KEY + SIZE.OVER + conditionHeight(provided) + SIZE.AFTER) +
    (timed
      ? SIZE.KEY +
        (Math.max(1, within.lines.length) + (below ? 1 : 0)) * SIZE.ROW
      : 0) +
    SIZE.PAD_BOTTOM
  return {
    w,
    h,
    modal: d.modal,
    who,
    what,
    provided,
    within: within.lines,
    timed,
    below,
    label: [d.party, d.modal, d.action, ...d.inputs].map(plain).join(' '),
  }
}

/** An IF, or a WHEN of a CONSIDER: one box with all of it, or its condition drawn in several. */
export interface TestText {
  readonly w: number
  readonly h: number
  readonly lines: readonly Line[]
  /** The condition before anything is known of it, this far down under the lines. */
  readonly scene: LookScene | null
  readonly under: number
}

/** The widest the text of an IF gets, and the narrowest it is drawn. */
const TEST = { MAX: 280, MIN: 64 } as const

/** A case as a node of the tree. Only the first WHEN says what the CONSIDER considers. */
export function testText(n: Cases, lane: number, measure: Measure): TestText {
  const guard = guardsOf(n)[lane]
  const body = guard?.fn.body
  const says = body && guard.says.get(body.id)
  const of =
    n.of !== null && !lane
      ? fill(
          [
            { text: 'CONSIDER', as: 'key' },
            { text: plain(n.of), as: 'text' },
          ],
          TEST.MAX,
          measure
        )
      : { lines: [], w: 0 }
  const test = fill(
    [
      { text: n.lanes[lane]!.keyword, as: 'key' },
      ...(says ? [{ text: plain(says), as: 'text' as const }] : []),
    ],
    TEST.MAX,
    measure
  )
  const lines = [...of.lines, ...test.lines]
  const w = Math.max(TEST.MIN, Math.max(of.w, test.w) + 22)
  const tall = lines.length * SIZE.ROW
  if (!body || isBox(body))
    return { w, h: tall + 18, lines, scene: null, under: 0 }
  const scene = sceneOf(guard.fn, new Map(), false, measure)
  const under = tall + 8
  return {
    w: Math.max(w, scene.width),
    h: under + scene.height,
    lines,
    scene,
    under,
  }
}

/** What `l4 run` says of a breach that another failure at the same moment may still join. */
export const PROVISIONALLY = 'BREACHED, PROVISIONALLY'

/** A reason, which has no quotes here: a text all the same, with its own spaces. */
const reason = (because: string) => sameSpaces(because.replace(/`/g, '')).trim()

/** A breach on one line, in the words of `l4 run`: each failure that it names, with its own
 *  reason. With more than one, a failure that names nobody says so. */
export function breachText(
  failures: readonly DutyFailure[],
  provisional = false
): string {
  const nobody = failures.length > 1 ? ['BY (nobody named)'] : []
  const named = failures.map((f) =>
    [
      ...(f.by === null ? nobody : [`BY ${plain(f.by)}`]),
      ...(f.because === null ? [] : [`BECAUSE ${reason(f.because)}`]),
    ].join(' ')
  )
  return `${provisional ? `${PROVISIONALLY}:` : 'BREACH'} ${named.join('; ')}`.trim()
}

/** How a contract ends: a pill, with the reason under it. */
export interface EndText {
  readonly as: 'fulfilled' | 'breach'
  readonly head: readonly Line[]
  readonly because: readonly Line[]
  readonly w: number
  readonly h: number
}

export function endText(
  as: EndText['as'],
  by: string | null,
  because: string | null,
  width: number,
  measure: Measure
): EndText {
  const head = fill(
    [
      { text: as === 'fulfilled' ? 'FULFILLED' : 'BREACH', as: 'name' },
      ...(by ? [{ text: `BY ${plain(by)}`, as: 'name' as const }] : []),
    ],
    width - 44,
    measure
  )
  const why = because
    ? fill(
        [
          { text: 'BECAUSE', as: 'key' },
          { text: reason(because), as: 'row' },
        ],
        width - 26,
        measure
      )
    : { lines: [], w: 0 }
  return {
    as,
    head: head.lines,
    because: why.lines,
    w: Math.max(head.w + 44, why.w + 26),
    h:
      head.lines.length * SIZE.LINE +
      why.lines.length * 16 +
      (why.lines.length ? 3 : 0) +
      10,
  }
}
