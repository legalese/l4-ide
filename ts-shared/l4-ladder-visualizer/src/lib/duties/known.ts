/**
 * Whether what follows from answers given by hand (`decide.ts`) is known, for a contract.
 *
 * What is claimed of a contract that is known: take the answers that the view shows, and any
 * run of the contract in which they are so. A duty answered Yes was done in time, one answered
 * No was not and its deadline has passed, and a condition came to what was said of it. Right
 * after that, `l4 run` gives what the view says: FULFILLED, a BREACH, or the duty that is next.
 *
 * It is a list of what is allowed, and everything else is not known. What it rests on:
 * - One duty is open at a time. So no act is taken by two duties, no deadline passes while
 *   another duty is waited for, and no round of a rule goes on beside the next one.
 * - What follows a deadline that passed belongs to a duty that has one.
 * - Every WITHIN is a number in the text. So none has passed before its duty starts, and one
 *   that starts as another deadline passes still has time, unless it is 0.
 * - One thing at most is asked on the way from the start to an end, a PROVIDED that a Yes goes
 *   by included. So no answer rules out another. Going round a rule forgets the ones before.
 * - Everything that the contract can come to is written out, and none of it is a REFUSE.
 *
 * Not covered, as the tree does not show it: an answer that the contract itself rules out (a
 * Yes to `1 GREATER THAN 2`), and a helper of a condition that gives no value. No run has such
 * an answer.
 *
 * Pure: no DOM, no runes.
 */
import type { DutyNode } from 'jl4-client-rpc'
import { displayLabel as plain } from '../model/ladder-model.js'
import { guardsOf, type Cases } from './cases.js'
import { roundsOf, type NodeOf } from './duty-model.js'

type Duty = NodeOf<'duty'>

/** `why`: the reason it is not, as a part of a sentence. */
export type Known = 'known' | { readonly why: string }

/** What is shown in the place of what follows. */
export const notKnown = (why: string) =>
  `What follows when a duty is done or missed is not shown here, because ${why}; to see what happens with given events, write a #TRACE in the file.`

/** The side of a duty that is gone on with once its deadline has passed. */
const passes = (d: Duty) => (d.modal === 'MUST NOT' ? d.hence : d.lest)
/** The side of a duty that is gone on with once it is done. */
const acts = (d: Duty) => (d.modal === 'MUST NOT' ? d.lest : d.hence)

const NUMBER = /^\d+(\.\d+)?$/
const NAME = /^(`[^`]+`|[\p{L}_][\p{L}\p{N}_']*)$/u
const REFUSE = /\bREFUSE\b/

const short = (s: string) => (s.length > 60 ? `${s.slice(0, 59)}…` : s)
const named = (d: Duty) =>
  `“${short([plain(d.party), d.modal, plain(d.action), ...d.inputs.map(plain)].join(' '))}”`

/** Whether it asks one thing: one IF with one box, or what a value is, of several names. */
function asksOne(n: Cases): boolean {
  const asked = n.lanes.flatMap((l) => l.condition ?? [])
  if (n.of !== null && asked.length > 1)
    return (
      asked.every((a) => NAME.test(a)) && new Set(asked).size === asked.length
    )
  const boxes = guardsOf(n).flatMap((g) => [...(g?.says.values() ?? [])])
  return asked.length <= 1 && new Set(boxes).size <= 1
}

export function knownByHand(root: DutyNode): Known {
  const rounds = roundsOf(root)

  /** The duties that a contract that goes on here can start with. */
  const starts = (
    n: DutyNode | null,
    been: ReadonlySet<DutyNode> = new Set()
  ): readonly Duty[] => {
    if (!n || been.has(n)) return []
    const on = (c: DutyNode | null | undefined) =>
      starts(c ?? null, new Set([...been, n]))
    switch (n.kind) {
      case 'duty':
        return [n]
      case 'all':
      case 'any':
        return n.parts.flatMap(on)
      case 'cases':
        return n.lanes.flatMap((l) => on(l.body))
      case 'call':
        return on(n.body)
      case 'again':
        return on(rounds.get(n.id))
      case 'fulfilled':
      case 'breach':
      case 'other':
        return []
      default:
        return n satisfies never
    }
  }

  const refuses = (texts: readonly (string | null)[]) =>
    texts.some((t) => t !== null && REFUSE.test(t))
      ? 'this contract has a REFUSE, where L4 gives no answer'
      : undefined
  const ASKED =
    'this contract depends on more than one condition, one after another, and an answer to one can rule out an answer to another'

  /** Why not, if something from here on is not allowed. `asked`: a question was asked before. */
  const why = (n: DutyNode | null, asked: boolean): string | undefined => {
    if (!n) return undefined
    switch (n.kind) {
      case 'fulfilled':
      case 'breach':
        return undefined
      case 'all':
        return 'this contract has duties that are owed side by side (RAND), and one act or one deadline can settle more than one of them'
      case 'any':
        return 'this contract has duties that are alternatives (ROR), and one act or one deadline can settle more than one of them'
      case 'duty': {
        const { within } = n
        if (within === null && passes(n))
          return `${named(n)} has no WITHIN, so its time is never over, but the contract says what follows when it is`
        if (within !== null && !NUMBER.test(within))
          return `the time in “WITHIN ${short(plain(within))}” is not written out as a number`
        const late = starts(passes(n)).find(
          (d) => d.within !== null && Number(d.within) === 0
        )
        if (late)
          return `${named(late)} has no time left (WITHIN 0) once the deadline before it has passed`
        const asks = n.provided !== null
        if (asks && asked) return ASKED
        return (
          refuses([n.party, n.action, ...n.inputs, n.provided]) ??
          why(acts(n), asked || asks) ??
          why(passes(n), asked)
        )
      }
      case 'cases': {
        if (asked || !asksOne(n)) return ASKED
        const no = refuses([n.of, ...n.lanes.map((l) => l.condition)])
        if (no) return no
        for (const l of n.lanes) {
          const no = why(l.body, true)
          if (no) return no
        }
        return undefined
      }
      case 'call':
        return (
          refuses(n.args) ??
          (n.body
            ? why(n.body, asked)
            : 'this contract is too large for the tree to write out every rule that it calls')
        )
      case 'again':
        return refuses(n.args)
      case 'other':
        return (
          refuses([n.text]) ??
          `the tree does not show what “${short(plain(n.text))}” is`
        )
      default:
        return n satisfies never
    }
  }
  const no = why(root, false)
  return no === undefined ? 'known' : { why: no }
}
