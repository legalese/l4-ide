/** What the node components need from the ladder they are drawn in. */
import { getContext, setContext } from 'svelte'
import type { NodeId } from '@repo/ladder-core'

export interface LadderActions {
  /** A click on a box: a chip is picked, a folded group unfolds, a leaf opens its popover. */
  activate(id: NodeId): void
  /** A click on a heading or a panel's name: fold or unfold that group. */
  toggleFold(id: NodeId): void
}

const KEY = Symbol('l4-ladder')

export function setLadderActions(a: LadderActions): void {
  setContext(KEY, a)
}

export function ladderActions(): LadderActions {
  return getContext<LadderActions>(KEY)
}
