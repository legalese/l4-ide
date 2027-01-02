/**
 * LadderModel: the ladder's state, without the old LIR graph.
 *
 * The old renderer built its evaluator and partial-eval from a tree that `expandImplies` had
 * already flattened, so the IMPLIES seam was gone before evaluation and the header could only
 * ever say "evaluates to TRUE", whether the rule was met or never applied. This model feeds the raw wire
 * `FunDecl` to the same `Evaluator` and `PartialEvalAnalyzer` (both carry `Implies` and
 * `Consider` arms), so the seam survives to the verdict, and `look` lays it out instead of
 * Dagre.
 *
 * It is framework-free: no runes. It owns the answers, the folds and their undo history, and
 * derives what the view draws (`moot`, `shownVerdict`, `questionsLeft`, `stopsAt`); the
 * Svelte view holds one and calls `recompute()` after a change. That keeps the logic testable
 * without a browser. A CONSIDER's case chips are answered as one question: picking a case
 * rules the others out (`answer`).
 *
 * A call of a rule of the same file arrives drawn open (`App.expansion`): the rule's body
 * with the call's arguments in place. It is drawn in a frame named for the call, which the
 * reader can fold to one box (`toggleFold`); either way its value is its body's, and its
 * boxes are answered one by one.
 */
import { considerChildren } from '@repo/viz-expr'
import type {
  FunDecl as VizFunDecl,
  IRExpr as VizExpr,
  UBoolVar as VizVar,
  Unique,
  VersionedDocId,
} from '@repo/viz-expr'
import {
  fromVizFunDecl,
  nodeValues,
  stopsFor,
  takesValue,
  verdictFor,
} from '@repo/ladder-core'
import type {
  DecodedViz,
  FunDecl,
  IRExpr,
  NodeId,
  Stop,
  UBoolValue,
  Verdict,
} from '@repo/ladder-core'
import { Assignment } from '../eval/assignment.js'
import { Evaluator } from '../eval/eval.js'
import type { EvalResult } from '../eval/eval.js'
import { PartialEvalAnalyzer } from '../eval/partial-eval.js'
import type { PartialEvalAnalysis } from '../eval/partial-eval.js'
import {
  veExprToEvExpr,
  toUBoolVal,
  toVEBoolValue,
  cycle,
} from '../eval/type.js'
import type { Expr } from '../eval/type.js'
import type { L4Connection } from '../l4-connection.js'

/** Which elicitation cue a box should wear. */
export type ElicitationMark = 'next' | 'needed'

/** A label as the editor shows it: the backticks that quote L4 names go, and a label written
 *  over several lines is shown on one. */
export function displayLabel(label: string): string {
  return label.replace(/`/g, '').replace(/\s+/g, ' ').trim()
}

/** The decoded tree with every label as the editor shows it; ids unchanged. */
function forDisplay(fn: FunDecl): FunDecl {
  const go = (e: IRExpr): IRExpr => {
    switch (e.$type) {
      case 'And':
        return {
          ...e,
          ...(e.label !== undefined ? { label: displayLabel(e.label) } : {}),
          args: e.args.map(go),
        }
      case 'Or':
        return {
          ...e,
          ...(e.label !== undefined ? { label: displayLabel(e.label) } : {}),
          ...(e.consider
            ? {
                consider: {
                  ...e.consider,
                  scrutinee: displayLabel(e.consider.scrutinee),
                },
              }
            : {}),
          args: e.args.map(go),
        }
      case 'Not':
        return { ...e, negand: go(e.negand) }
      case 'Implies':
        return { ...e, scope: go(e.scope), requirement: go(e.requirement) }
      case 'InertE':
        return { ...e, text: displayLabel(e.text) }
      default:
        return {
          ...e,
          label: displayLabel(e.label),
          // A call of `elem` says its words as the label does, without the backticks.
          ...('phrase' in e && e.phrase
            ? {
                phrase: {
                  ...e.phrase,
                  member: displayLabel(e.phrase.member),
                  words: displayLabel(e.phrase.words),
                  ...(e.phrase.list !== undefined
                    ? { list: displayLabel(e.phrase.list) }
                    : {}),
                  ...(e.phrase.items
                    ? { items: e.phrase.items.map(displayLabel) }
                    : {}),
                },
              }
            : {}),
          ...(e.chipCase
            ? {
                chipCase: {
                  pattern: displayLabel(e.chipCase.pattern),
                  binds: e.chipCase.binds.map(displayLabel),
                  covers: e.chipCase.covers.map(displayLabel),
                },
              }
            : {}),
        }
    }
  }
  return { ...fn, name: displayLabel(fn.name), body: go(fn.body) }
}

/** Spaces and line breaks run together: a head written over several lines is shown on one. */
const oneLine = (s: string) => s.replace(/\s+/g, ' ').trim()

/**
 * The rule's head as the bar shows it: as written, backticks and all, its arguments in place
 * (`` a `is before` b ``), or from its name and inputs when the server does not send it.
 */
function headOf(fn: VizFunDecl): string {
  if (fn.head) return oneLine(fn.head)
  const name = oneLine(fn.name.label)
  return fn.params.length
    ? `${name} OF ${fn.params.map((p) => oneLine(p.label)).join(', ')}`
    : name
}

/**
 * The wire body as the evaluator reads it: a call drawn open is its body, under the call's
 * own id (an AND of one), so the frame, and the box it folds to, show the body's value. A
 * call in `whole` (folded, and answered as a whole) is one call box, which the evaluator
 * gives the answer.
 */
function opened(e: VizExpr, whole?: ReadonlySet<NodeId>): VizExpr {
  const go = (x: VizExpr) => opened(x, whole)
  switch (e.$type) {
    case 'UBoolVar':
    case 'App':
      if (e.expansion && whole?.has(e.id.id))
        return {
          $type: 'App',
          id: e.id,
          fnName: e.$type === 'App' ? e.fnName : e.name,
          args: [],
          atomId: e.atomId,
        }
      if (e.expansion)
        return { $type: 'And', id: e.id, args: [go(e.expansion)] }
      return e.$type === 'App' ? { ...e, args: e.args.map(go) } : e
    case 'And':
    case 'Or':
      return { ...e, args: e.args.map(go) }
    case 'Not':
      return { ...e, negand: go(e.negand) }
    case 'Implies':
      return { ...e, scope: go(e.scope), requirement: go(e.requirement) }
    case 'Consider':
      return {
        ...e,
        arms: e.arms.map((arm) => ({
          ...arm,
          guard:
            arm.guard.$type === 'Condition'
              ? { ...arm.guard, condition: go(arm.guard.condition) }
              : arm.guard,
          body: go(arm.body),
        })),
      }
    default:
      return e
  }
}

/** Each call drawn open, by node: the call as written (backticks and all), and its atomId. */
function openCalls(
  e: VizExpr,
  out = new Map<NodeId, { name: string; atomId: string }>()
) {
  switch (e.$type) {
    case 'UBoolVar':
    case 'App':
      if (e.expansion) {
        out.set(e.id.id, {
          name: (e.$type === 'App' ? e.fnName : e.name).label
            .replace(/\s+/g, ' ')
            .trim(),
          atomId: e.atomId,
        })
        openCalls(e.expansion, out)
      }
      if (e.$type === 'App') for (const a of e.args) openCalls(a, out)
      break
    case 'And':
    case 'Or':
      for (const a of e.args) openCalls(a, out)
      break
    case 'Not':
      openCalls(e.negand, out)
      break
    case 'Implies':
      openCalls(e.scope, out)
      openCalls(e.requirement, out)
      break
    case 'Consider':
      for (const c of considerChildren(e)) openCalls(c, out)
      break
  }
  return out
}

interface Snapshot {
  readonly assignment: Assignment
  readonly fold: Set<NodeId>
}

export interface LadderModelDeps {
  /** Needed only for `App` evaluation (`evalApp`) and inlining; unused for a pure-boolean tree. */
  readonly l4Connection: L4Connection
  readonly verDocId: VersionedDocId
}

export class LadderModel {
  /** The decoded ladder tree + identity index + lifted valuation/provenance. */
  readonly decoded: DecodedViz
  /** The RAW wire body — seam intact, never `expandImplies`d. */
  readonly #wireBody: VizExpr
  /** The evaluator's `Expr` and the analyzer, for the calls answered as a whole (`key`). */
  #built: { key: string; expr: Expr; analyzer: PartialEvalAnalyzer } | undefined
  readonly #deps: LadderModelDeps

  #assignment: Assignment
  #foldSet = new Set<NodeId>()
  #evalResult: EvalResult | null = null
  #analysis: PartialEvalAnalysis | null = null
  /** Built once, lazily, by `getLabelForUnique`. */
  #labelByUnique: Map<Unique, string> | null = null
  /** The tree the editor lays out: `decoded.fn` with labels as shown (`displayLabel`). */
  readonly drawn: FunDecl
  /** The rule's head as written, backticks and all, its arguments in place: the bar shows
   *  it as code. */
  readonly head: string
  /** Each case chip's unique, mapped to its CONSIDER, so a CONSIDER counts as one question. */
  readonly #considerByUnique = new Map<Unique, NodeId>()
  #history: Snapshot[] = []
  #declined: string | undefined
  /** Every variable on the wire, a call's arguments included. */
  readonly #wireVars: VizVar[]
  /** The call boxes (`App`), by node, with their atomIds: answered as a whole. */
  readonly #callAtomByNode = new Map<NodeId, string>()
  /** The calls drawn open, by node, each as written: the frame's name. */
  readonly calls: ReadonlyMap<NodeId, string>
  /** The calls drawn open, by node, with their atomIds: folded, one is answered as a whole,
   *  as the query planner asks it. */
  readonly #openedAtomByNode = new Map<NodeId, string>()
  /** The uniques of the leaves that evaluation can only refuse at
   *  (`FunDecl.refusals`): no answer is taken for one, wherever it comes from. */
  readonly #refusing: ReadonlySet<Unique>
  /** The boxes that take no answer (`takesValue`), and the ones that are evaluated as they
   *  stand: every leaf, whose value does not derive from others. */
  readonly #takesNone = new Set<NodeId>()
  readonly #leaves = new Set<NodeId>()

  constructor(funDecl: VizFunDecl, deps: LadderModelDeps) {
    this.decoded = fromVizFunDecl(funDecl, { calls: 'expand' })
    this.drawn = forDisplay(this.decoded.fn)
    this.#refusing = new Set((funDecl.refusals ?? []).map((r) => r.unique))
    for (const n of nodesOf(this.decoded.fn.body)) {
      if (!takesValue(n)) this.#takesNone.add(n.id)
      if (n.$type === 'UBoolVar' || n.$type === 'App') this.#leaves.add(n.id)
    }
    this.head = headOf(funDecl)
    const calls = new Map<NodeId, string>()
    for (const [id, call] of openCalls(funDecl.body)) {
      calls.set(id, call.name)
      this.#openedAtomByNode.set(id, call.atomId)
    }
    this.calls = calls
    this.#wireBody = funDecl.body
    const body = opened(funDecl.body)
    this.#deps = deps
    this.#wireVars = [...varsOf(body)]
    for (const call of callsOf(body))
      this.#callAtomByNode.set(call.id.id, call.atomId)
    this.#assignment = this.#seedAssignment()
    for (const [c, chips] of this.decoded.chipsByConsider)
      for (const chip of chips) {
        const u = this.decoded.uniqueByNode.get(chip)
        if (u !== undefined) this.#considerByUnique.set(u, c)
      }
  }

  /* ------------------------------------------------------ answers, as the reader gives them */

  #remember(): void {
    this.#history.push({
      assignment: this.#assignment.clone(),
      fold: new Set(this.#foldSet),
    })
  }

  /** Is `nodeId` a case chip that can be picked? */
  isChip(nodeId: NodeId): boolean {
    return this.decoded.considerOfChip.has(nodeId)
  }

  /** Can the reader answer this box? (A case with no branch cannot be answered here, nor a
   *  constant, nor a box that evaluation can only refuse at.) A call
   *  box, or a call drawn open and folded, is answered as a whole, as the query planner asks
   *  it; a call drawn open is answered through its body. */
  canAnswer(nodeId: NodeId): boolean {
    if (this.#takesNone.has(nodeId)) return false
    if (this.#openedAtomByNode.has(nodeId)) return this.#foldSet.has(nodeId)
    return (
      this.#uniquesOfProposition(nodeId).length > 0 ||
      this.#callAtomByNode.has(nodeId)
    )
  }

  /** The atomId a call is answered as a whole by, if `nodeId` is a call. */
  #callAtom(nodeId: NodeId): string | undefined {
    return (
      this.#callAtomByNode.get(nodeId) ?? this.#openedAtomByNode.get(nodeId)
    )
  }

  /** The value the reader has given this box, or `UnknownV`. */
  answerOf(nodeId: NodeId): UBoolValue {
    const u = this.#uniquesOfProposition(nodeId)[0]
    if (u === undefined || this.#openedAtomByNode.has(nodeId)) {
      const call = this.#callAtom(nodeId)
      const given =
        call === undefined ? undefined : this.#assignment.getCall(call)
      return given ? toVEBoolValue(given) : 'UnknownV'
    }
    return toVEBoolValue(this.#assignment.get(u) ?? toUBoolVal('UnknownV'))
  }

  /**
   * Answer a box, or a case chip. A chip answered TRUE is a PICK: exactly one case holds, so
   * every other chip of its CONSIDER becomes FALSE. A picked chip answered "not sure" clears
   * the whole pick; any other chip changes alone. Returns whether anything changed; the caller
   * awaits `recompute()`. Undo takes it back.
   */
  answer(nodeId: NodeId, value: UBoolValue): boolean {
    if (!this.canAnswer(nodeId)) return false
    const consider = this.decoded.considerOfChip.get(nodeId)
    if (consider === undefined) {
      if (this.answerOf(nodeId) === value) return false
      this.#remember()
      return this.setValue(nodeId, value)
    }
    this.#remember()
    const chips = this.decoded.chipsByConsider.get(consider) ?? [nodeId]
    if (value === 'TrueV')
      for (const chip of chips)
        this.setValue(chip, chip === nodeId ? 'TrueV' : 'FalseV')
    else if (value === 'UnknownV' && this.answerOf(nodeId) === 'TrueV')
      for (const chip of chips) this.setValue(chip, 'UnknownV')
    else this.setValue(nodeId, value)
    return true
  }

  /** Take back the last answer or fold. */
  undo(): boolean {
    const last = this.#history.pop()
    if (!last) return false
    this.#assignment = last.assignment
    this.#foldSet = last.fold
    return true
  }

  get canUndo(): boolean {
    return this.#history.length > 0
  }

  /** The answers given so far, keyed by atomId: stable across edits of the file, so a new
   *  model for the same rule can take them over (`applyAnswers`). */
  answers(): Map<string, UBoolValue> {
    const out = new Map<string, UBoolValue>()
    for (const [node, atomId] of this.decoded.atomIdByNode) {
      const v = this.answerOf(node)
      if (v !== 'UnknownV') out.set(atomId, v)
    }
    return out
  }

  /** Take over answers by atomId; atoms this rule does not have are ignored. A call drawn
   *  open that is answered as a whole (as Ask asks it) is folded to one box. */
  applyAnswers(answers: ReadonlyMap<string, UBoolValue>): void {
    for (const [atomId, v] of answers)
      for (const node of this.decoded.nodesByAtomId.get(atomId) ?? []) {
        if (v !== 'UnknownV' && this.#openedAtomByNode.has(node))
          this.#foldSet.add(node)
        this.setValue(node, v)
      }
  }

  /** The sentence the query planner gave for declining the rule (it may refuse to answer),
   *  or undefined. While set, the ladder gives no verdict and counts no questions. */
  get declined(): string | undefined {
    return this.#declined
  }

  setDeclined(sentence: string | undefined): void {
    this.#declined = sentence
  }

  /**
   * How many questions are still worth asking: the atoms the result still depends on, with
   * the cases of one CONSIDER counted as one question. Undefined when the rule is declined.
   */
  get questionsLeft(): number | undefined {
    if (this.#declined !== undefined) return undefined
    const a = this.#analysis
    if (!a) return undefined
    const stop = this.#stop()
    if (stop.value === 'TrueV') return 0
    const keys = new Set<string>()
    for (const u of a.stillNeeded) {
      const c = this.#considerByUnique.get(u)
      keys.add(c === undefined ? `u${u}` : `c${c}`)
    }
    // a CONSIDER evaluation may stop at is worth asking, though the rest settles the result
    for (const c of stop.open) keys.add(`c${c.id}`)
    return keys.size
  }

  /**
   * The boxes whose answer can no longer change the result: drawn faded. Positional, like
   * every other id the layout reads. A box is moot when the result never depended on it, or
   * when other answers have settled the part it is in. The chips of a CONSIDER that no longer
   * matters fade with it.
   */
  get moot(): ReadonlySet<NodeId> {
    const out = new Set<NodeId>()
    const a = this.#analysis
    if (!a || this.#declined !== undefined) return out
    for (const [irId, status] of a.nodeRelevance)
      if (status === 'irrelevant' || status === 'short-circuited') {
        out.add(irId.id)
        for (const chip of this.decoded.chipsByConsider.get(irId.id) ?? [])
          out.add(chip)
      }
    for (const c of this.#stop().open) {
      out.delete(c.id)
      for (const chip of this.decoded.chipsByConsider.get(c.id) ?? [])
        out.delete(chip)
    }
    return out
  }

  /**
   * The verdict, unless the rule is declined or evaluation may stop, at a refusal or at a
   * CONSIDER with no branch for the case: once it surely stops there is none, and while it may, a verdict the
   * picture settles is not settled.
   */
  get shownVerdict(): Verdict | undefined {
    if (this.#declined !== undefined) return undefined
    const stop = this.#stop()
    if (stop.value === 'TrueV') return undefined
    if (stop.value === 'UnknownV') return 'Undetermined'
    return this.verdict
  }

  /**
   * Where evaluation stops, once it surely does: the CONSIDER's scrutinee and the cases left
   * that it has no branch for, as the editor shows them. Undefined while it may not, and for
   * a declined rule.
   */
  get stopsAt(): { scrutinee: string; missing: string[] } | undefined {
    if (this.#declined !== undefined) return undefined
    const at = this.#stop().at
    return at
      ? {
          scrutinee: displayLabel(at.consider.consider?.scrutinee ?? ''),
          missing: at.missing.map(displayLabel),
        }
      : undefined
  }

  /** The reason evaluation refuses with, once it surely does on these answers. Undefined
   *  while it may not, and for a declined rule. */
  get refusesWith(): string | undefined {
    if (this.#declined !== undefined) return undefined
    return this.#stop().refusal?.reason
  }

  /** Whether evaluation stops before it has an answer (`stopsFor`), read off the values the
   *  picture draws. */
  #stop(): Stop {
    return stopsFor(this.decoded.fn, this.#given(), this.#answeredWhole())
  }

  /** Seed the per-Unique assignment from the inline per-node values (the decoder's `valuation`).
   *  The assignment must be DENSE — every atom present, defaulting to `UnknownV` — because the
   *  evaluator reads `assignment.get(unique)` unconditionally and a hole would surface downstream
   *  as `undefined.$type` (matching the old LIR's `getInitialValue` seeding). A repeated
   *  proposition has one Unique, so its several positions collapse to one entry — right, since
   *  they are the same atom and share a value. */
  #seedAssignment(): Assignment {
    const entries: Array<[number, ReturnType<typeof toUBoolVal>]> = []
    for (const [nodeId, unique] of this.decoded.uniqueByNode)
      entries.push([
        unique,
        toUBoolVal(this.decoded.valuation.get(nodeId) ?? 'UnknownV'),
      ])
    // A variable used only as a call's argument is not drawn (the call is one box), so the
    // adapter does not index it; the evaluator still evaluates the call's arguments.
    const seeded = new Set(this.decoded.uniqueByNode.values())
    for (const v of this.#wireVars)
      if (!seeded.has(v.name.unique)) {
        seeded.add(v.name.unique)
        entries.push([v.name.unique, toUBoolVal(v.value)])
      }
    return Assignment.fromEntries(entries)
  }

  /* --------------------------------------------------------------- interaction */

  /**
   * The Uniques a click on `nodeId` must bind: those of every node that is the same
   * proposition, i.e. shares the clicked node's `atomId` (`nodesByAtomId`), the rule
   * ladder-core's `spreadValue` applies to a node-keyed valuation in the playground.
   *
   * One Unique is not enough. A plain variable has one Unique wherever it is drawn, but a
   * compound or imported leaf gets a Unique PER OCCURRENCE (WHERE-INLINING-SPEC §9.6): in
   * `may lend jointly`, the two `` `is creditworthy` OF a `` leaves arrive as Uniques 157 and
   * 166 with one atomId (measured 2026-10-06 on this branch's jl4-lsp). Keyed by Unique alone,
   * answering one left its twin unknown.
   *
   * The clicked node's own Unique comes first. A node with no atomId binds its own Unique
   * only; an `App` leaf has no Unique, so unless a copy of it has one the list is empty.
   */
  #uniquesOfProposition(nodeId: NodeId): Unique[] {
    const own = this.decoded.uniqueByNode.get(nodeId)
    const atom = this.decoded.atomIdByNode.get(nodeId)
    const copies =
      atom === undefined
        ? [nodeId]
        : (this.decoded.nodesByAtomId.get(atom) ?? [nodeId])
    const out = own === undefined ? [] : [own]
    for (const n of copies) {
      const u = this.decoded.uniqueByNode.get(n)
      if (u !== undefined && !out.includes(u)) out.push(u)
    }
    return out
  }

  /** Cycle a leaf's value (T→F→U→T) on every copy of its proposition and return whether
   *  anything changed. The next value is read off the clicked node's own Unique (its first).
   *  The caller awaits `recompute()` afterwards. `App` leaves have no Unique (they eval on
   *  the backend), so a click on one is a no-op here; the evaluator asks for its value through `evalApp`. */
  cycleValue(nodeId: NodeId): boolean {
    if (this.#takesNone.has(nodeId)) return false
    const uniques = this.#uniquesOfProposition(nodeId)
    if (uniques.length === 0) return false
    const current = this.#assignment.get(uniques[0]!) ?? toUBoolVal('UnknownV')
    const next = cycle(current)
    for (const u of uniques) this.#assignment.set(u, next)
    return true
  }

  /** Set a leaf to an explicit value, addressed POSITIONALLY — this is the direction a
   *  click on the picture arrives in. The value goes to every Unique of the proposition
   *  (`#uniquesOfProposition`); the evaluator then fans each binding out to every drawn
   *  position that Unique has (R2). */
  setValue(nodeId: NodeId, value: UBoolValue): boolean {
    if (this.#takesNone.has(nodeId)) return false
    const uniques = this.#uniquesOfProposition(nodeId)
    const call = this.#callAtom(nodeId)
    if (
      call !== undefined &&
      (uniques.length === 0 || this.#openedAtomByNode.has(nodeId))
    )
      this.#assignment.setCall(call, toUBoolVal(value))
    else if (uniques.length === 0) return false
    for (const u of uniques) this.#assignment.set(u, toUBoolVal(value))
    return true
  }

  /**
   * Set an atom by `Unique` — the space the sidebar assigns in.
   *
   * NOTE this is deliberately NOT an R2 fan-out over `nodesByUnique`. The assignment is
   * ALREADY Unique-keyed (see `cycleValue` / `setValue` above, which exist precisely to
   * translate the other way), and the evaluator spreads one binding to every drawn position
   * by itself. Writing the same key once per node would be harmless and would tell the next
   * reader something false about how `#assignment` is keyed.
   *
   * An unknown `Unique` is accepted rather than rejected: the assignment is dense over the
   * atoms that exist, and a stray key simply never gets read. One that evaluation can only
   * refuse at takes no value.
   */
  setValueForUnique(unique: Unique, value: UBoolValue): void {
    if (this.#refusing.has(unique)) return
    this.#assignment.set(unique, toUBoolVal(value))
  }

  /**
   * The label to show for an atom, for the sidebar's buckets.
   *
   * The LIR had `#uniqueToLabel` built during graph construction; the decoded tree has no
   * label index — `DecodedViz` carries uniqueByNode / nodesByUnique / atomIdByNode /
   * nodesByAtomId and no labels — so build one lazily off `decoded.fn` and keep it. First
   * drawn position wins, which is not a coin-flip: a repeated proposition has ONE Unique,
   * and the wire gives every occurrence of it the same label.
   *
   * Falls back to `#<unique>` rather than throwing: a Unique can reach here from the
   * analysis for an atom the drawn tree does not contain (an `App`'s arguments, say), and a
   * sidebar row with an ugly name beats a crash.
   */
  getLabelForUnique(unique: Unique): string {
    if (!this.#labelByUnique) {
      const m = new Map<Unique, string>()
      const walk = (e: IRExpr): void => {
        switch (e.$type) {
          case 'And':
          case 'Or':
            e.args.forEach(walk)
            return
          case 'Not':
            walk(e.negand)
            return
          case 'Implies':
            walk(e.scope)
            walk(e.requirement)
            return
          case 'InertE':
            return
          default:
            // `leaf.unique !== undefined ⟺ leaf ∈ nodesByUnique` (ladder-core types.ts) —
            // set for UBoolVar only, which is exactly the set the sidebar can bind.
            if (e.unique !== undefined && !m.has(e.unique))
              m.set(e.unique, e.label)
        }
      }
      walk(this.decoded.fn.body)
      this.#labelByUnique = m
    }
    return this.#labelByUnique.get(unique) ?? `#${unique}`
  }

  /** Fold a call drawn open to one box, or open it again: opened, it is answered through
   *  its body, so an answer to it as a whole goes. Undo takes it back. */
  toggleFold(nodeId: NodeId): void {
    this.#remember()
    if (this.#foldSet.has(nodeId)) {
      this.#foldSet.delete(nodeId)
      const atom = this.#openedAtomByNode.get(nodeId)
      if (atom !== undefined)
        this.#assignment.setCall(atom, toUBoolVal('UnknownV'))
    } else this.#foldSet.add(nodeId)
  }

  /** Fold every call drawn open to one box (`true`), or open every one (`false`), as one
   *  step that undo takes back. Opened, a call loses an answer to it as a whole, as by
   *  `toggleFold`. Returns whether anything changed. */
  foldAll(fold: boolean): boolean {
    const change = [...this.calls.keys()].filter(
      (id) => this.#foldSet.has(id) !== fold
    )
    if (change.length === 0) return false
    this.#remember()
    for (const id of change) {
      if (fold) {
        this.#foldSet.add(id)
        continue
      }
      this.#foldSet.delete(id)
      const atom = this.#openedAtomByNode.get(id)
      if (atom !== undefined)
        this.#assignment.setCall(atom, toUBoolVal('UnknownV'))
    }
    return true
  }

  isFolded(nodeId: NodeId): boolean {
    return this.#foldSet.has(nodeId)
  }

  /** The calls folded to one box. */
  get folded(): ReadonlySet<NodeId> {
    return this.#foldSet
  }

  /** The calls folded to one box, as written: a new model of the same rule, after an edit,
   *  folds the same ones (`applyFolds`). */
  foldedCalls(): Set<string> {
    const out = new Set<string>()
    for (const id of this.#foldSet) {
      const name = this.calls.get(id)
      if (name !== undefined) out.add(name)
    }
    return out
  }

  /** Fold every call of these, as written; not something to undo. */
  applyFolds(names: ReadonlySet<string>): void {
    for (const [id, name] of this.calls)
      if (names.has(name)) this.#foldSet.add(id)
  }

  resetBindings(): void {
    this.#remember()
    this.#assignment = this.#seedAssignment()
    this.#evalResult = null
    this.#analysis = null
  }

  /** Run the evaluator + partial-eval over the current assignment. Async because `App` leaves
   *  round-trip to the backend; a pure-boolean tree resolves without touching it. */
  async recompute(): Promise<void> {
    const { expr, analyzer } = this.#machinery()
    this.#evalResult = await Evaluator.eval(
      this.#deps.l4Connection,
      this.#deps.verDocId,
      expr,
      this.#assignment
    )
    this.#analysis = analyzer.analyze(this.#assignment, this.#evalResult)
  }

  /** The evaluator's tree and the analyzer for the calls answered as a whole now (folded,
   *  with an answer): built again only when those change. */
  #machinery(): { expr: Expr; analyzer: PartialEvalAnalyzer } {
    const whole = this.#answeredWhole()
    const key = [...whole].join(',')
    if (this.#built?.key !== key) {
      const body = opened(this.#wireBody, whole)
      this.#built = {
        key,
        expr: veExprToEvExpr(body),
        analyzer: new PartialEvalAnalyzer(body),
      }
    }
    return this.#built
  }

  /** The calls drawn open that are answered as a whole now: folded, with an answer. */
  #answeredWhole(): Set<NodeId> {
    const whole = new Set<NodeId>()
    for (const [node, atom] of this.#openedAtomByNode)
      if (this.#foldSet.has(node) && this.#assignment.getCall(atom))
        whole.add(node)
    return whole
  }

  /* ------------------------------------------------------------------ readouts */

  /** Positional T/F/U per node, as the picture reads it: the leaves (and the calls answered
   *  as a whole) from the evaluator, and every group by ladder-core's own rule
   *  (`nodeValues`), so that a group where evaluation refuses has no value here either. Before
   *  the first `recompute()`, the leaves have the inline values the decoder lifted. The
   *  picture, the verdict and the lamp all read these, so the view draws them as they are. */
  get valuation(): Map<NodeId, UBoolValue> {
    return nodeValues(this.decoded.fn.body, this.#given())
  }

  /** The values that do not derive from others. The evaluator's `intermediate` is keyed by the
   *  wire `IRId` object (`{ id }`), whose `.id` IS the ladder `NodeId` (`fromVizFunDecl`
   *  preserves it). */
  #given(): Map<NodeId, UBoolValue> {
    if (!this.#evalResult) return new Map(this.decoded.valuation)
    const whole = this.#answeredWhole()
    const out = new Map<NodeId, UBoolValue>()
    for (const [irId, val] of this.#evalResult.intermediate)
      if (this.#leaves.has(irId.id) || whole.has(irId.id))
        out.set(irId.id, toVEBoolValue(val))
    return out
  }

  /**
   * The verdict for the header — NOT the raw truth value, which is TRUE for a rule that never
   * applied. This is the PICTURE's verdict (`verdictFor`, Kleene), so the header says exactly
   * what the ladder draws. It is SOUND: every
   * definite verdict is correct. It is not COMPLETE: on a tautological/contradictory subformula
   * with an unknown atom it is conservatively `Undetermined` where the wizard's ROBDD would
   * settle. That is the right trade for a header sat on the ladder — but if the header ever has
   * to match the wizard EXACTLY, the sharper verdict is available off the query engine when the
   * tree is App-free. Not worth a redundant BDD compile here while nothing shows the two side by
   * side.
   */
  get verdict(): Verdict {
    return verdictFor(this.decoded.fn, this.#given())
  }

  /** Which boxes to mark for elicitation, mapped from the analysis's Unique-space answer to
   *  every drawn position of each atom (`nodesByUnique` — the R2 fan-out earns its keep here).
   *  `next` (most valuable to ask) wins over `needed` when an atom is both. */
  get elicitationMarks(): Map<NodeId, ElicitationMark> {
    const marks = new Map<NodeId, ElicitationMark>()
    if (!this.#analysis) return marks
    const paint = (uniques: readonly number[], mark: ElicitationMark) => {
      for (const u of uniques)
        for (const nodeId of this.decoded.nodesByUnique.get(u) ?? [])
          if (mark === 'next' || !marks.has(nodeId)) marks.set(nodeId, mark)
    }
    // paint 'needed' first, then let 'next' overwrite it
    paint(this.#analysis.stillNeeded, 'needed')
    paint(this.#analysis.ranked, 'needed')
    paint(this.#analysis.next, 'next')
    return marks
  }

  /** The partial-eval analysis. */
  get analysis(): PartialEvalAnalysis | null {
    return this.#analysis
  }

  /** True once the function's value is settled. Note this is NOT the verdict: a settled TRUE
   *  can still be `NotApplicable` (a vacuous TRUE), which is why the header reads `verdict`, not this. */
  get isDetermined(): boolean {
    return this.#analysis?.isDetermined ?? false
  }
}

/** Every node of a ladder tree. */
function* nodesOf(e: IRExpr): Generator<IRExpr> {
  yield e
  if (e.$type === 'And' || e.$type === 'Or')
    for (const a of e.args) yield* nodesOf(a)
  else if (e.$type === 'Not') yield* nodesOf(e.negand)
  else if (e.$type === 'Implies') {
    yield* nodesOf(e.scope)
    yield* nodesOf(e.requirement)
  }
}

/** The variables of a wire expression, in order, a call's arguments included. */
function* varsOf(e: VizExpr): Generator<VizVar> {
  switch (e.$type) {
    case 'UBoolVar':
      yield e
      return
    case 'And':
    case 'Or':
    case 'App':
      for (const a of e.args) yield* varsOf(a)
      return
    case 'Not':
      yield* varsOf(e.negand)
      return
    case 'Implies':
      yield* varsOf(e.scope)
      yield* varsOf(e.requirement)
      return
    case 'Consider':
      for (const c of considerChildren(e)) yield* varsOf(c)
      return
    default:
      return
  }
}

/** The calls of a wire expression, a call's arguments included. */
function* callsOf(e: VizExpr): Generator<Extract<VizExpr, { $type: 'App' }>> {
  switch (e.$type) {
    case 'App':
      yield e
      for (const a of e.args) yield* callsOf(a)
      return
    case 'And':
    case 'Or':
      for (const a of e.args) yield* callsOf(a)
      return
    case 'Not':
      yield* callsOf(e.negand)
      return
    case 'Implies':
      yield* callsOf(e.scope)
      yield* callsOf(e.requirement)
      return
    case 'Consider':
      for (const c of considerChildren(e)) yield* callsOf(c)
      return
    default:
      return
  }
}
