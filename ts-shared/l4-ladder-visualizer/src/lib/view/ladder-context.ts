/** What the node components need from the ladder they are drawn in. */
import { getContext, setContext } from 'svelte'
import type { NodeId } from '@repo/ladder-core'

export interface LadderActions {
  /** A click on a box or a case: a case is picked, a box opens its answers. */
  activate(id: NodeId): void
  /** The + on a box whose definition can be drawn in its place. */
  unfold(id: NodeId): void
}

const KEY = Symbol('l4-ladder')

export function setLadderActions(a: LadderActions): void {
  setContext(KEY, a)
}

export function ladderActions(): LadderActions {
  return getContext<LadderActions>(KEY)
}
