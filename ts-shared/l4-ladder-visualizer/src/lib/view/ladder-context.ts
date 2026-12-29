/** What the node components need from the ladder they are drawn in. */
import { getContext, setContext } from 'svelte'
import type { NodeId } from '@repo/ladder-core'

export interface LadderActions {
  /** A click on a box or a case: a case is picked, a box opens its answers. */
  activate(id: NodeId): void
  /** The + on a box whose definition can be drawn in its place, or on a call folded to one
   *  box: opens it. */
  unfold(id: NodeId): void
  /** A click on the name of a call drawn open: folds it to one box. */
  fold(id: NodeId): void
  /** The last row of a long list of an `elem` call: "and N more" opens the rest, "show fewer"
   *  shuts it again. */
  toggleList(id: NodeId): void
  /** The mark after a call's name, or on a call folded to one box: opens the rule it calls
   *  in a tab of its own. */
  open(id: NodeId): void
}

const KEY = Symbol('l4-ladder')

export function setLadderActions(a: LadderActions): void {
  setContext(KEY, a)
}

export function ladderActions(): LadderActions {
  return getContext<LadderActions>(KEY)
}
