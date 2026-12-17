/**
 * An AskModel as runes, for the Ask view: the state and the answers so far, kept up to date.
 * A new model is listened to and asked for its first question once.
 */
import { untrack } from 'svelte'
import type { AskModel, AskState, AskStep } from './ask-model.js'

export interface FollowedAsk {
  readonly state: AskState
  readonly steps: readonly AskStep[]
}

export function followAsk(model: () => AskModel): FollowedAsk {
  let version = $state(0)
  $effect(() => {
    const m = model()
    // The model tells its listeners straight away, inside refresh(). Untracked, so that
    // reading `version` there does not make this effect run again on every change, and ask
    // the language server again each time.
    return untrack(() => {
      const off = m.subscribe(() => version++)
      void m.refresh()
      return off
    })
  })
  return {
    get state() {
      void version
      return model().state
    },
    get steps() {
      void version
      return model().steps
    },
  }
}
