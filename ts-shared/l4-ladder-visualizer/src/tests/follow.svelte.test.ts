/**
 * followAsk, the runes behind the Ask view: a new model is asked for its first question once,
 * an answer asks once more, and the state follows. (Asking the language server again on every
 * change of state kept the Ask tab busy forever.)
 */
import { flushSync } from 'svelte'
import { describe, expect, it } from 'vitest'
import type { QueryAtom, QueryPlanResponse } from 'jl4-client-rpc'
import { AskModel, type AskBackend } from '../lib/ask/ask-model.js'
import { followAsk } from '../lib/ask/follow.svelte.js'

const served: QueryAtom = {
  unique: 1,
  atomId: 'atom-1',
  label: 'has served at least 3 months',
}

/** One question; its answer decides the rule. */
function plan(bindings: Record<string, boolean>): QueryPlanResponse {
  const known = served.atomId in bindings
  return {
    determined: known ? bindings[served.atomId] : null,
    stillNeeded: known ? [] : [served],
    ranked: known ? [] : [served],
    inputs: [],
    asks: [],
    impact: {},
    impactByAtomId: {},
    note: '',
    choices: [],
    route: known
      ? null
      : {
          next: { kind: 'atom', atom: served },
          atMost: 1,
          atLeast: 1,
          exact: true,
        },
  }
}

function counting() {
  const calls: Record<string, boolean>[] = []
  const backend: AskBackend = {
    plan: async (b) => {
      calls.push(b)
      return plan(b)
    },
  }
  return { calls, backend }
}

/** Let the plan's promise and the effects that follow it run. */
async function settle() {
  for (let i = 0; i < 10; i++) {
    await Promise.resolve()
    flushSync()
  }
}

describe('followAsk', () => {
  it('asks for the first question once, and once more per answer', async () => {
    const { calls, backend } = counting()
    const model = new AskModel(backend)
    let seen: string[] = []
    const stop = $effect.root(() => {
      const ask = followAsk(() => model)
      $effect(() => {
        seen = [...seen, ask.state.kind]
      })
    })
    flushSync()
    await settle()
    expect(calls).toHaveLength(1)
    expect(model.state.kind).toBe('asking')
    expect(seen.at(-1)).toBe('asking')

    await model.answer(true)
    await settle()
    expect(calls).toHaveLength(2)
    expect(seen.at(-1)).toBe('decided')
    stop()
  })

  it('a new model is asked once, and the old one is no longer listened to', async () => {
    const a = counting()
    const b = counting()
    let model = $state(new AskModel(a.backend))
    const first = model
    let kinds: string[] = []
    const stop = $effect.root(() => {
      const ask = followAsk(() => model)
      $effect(() => {
        kinds = [...kinds, ask.state.kind]
      })
    })
    flushSync()
    await settle()
    model = new AskModel(b.backend)
    flushSync()
    await settle()
    expect(a.calls).toHaveLength(1)
    expect(b.calls).toHaveLength(1)
    const before = kinds.length
    await first.answer(true)
    await settle()
    expect(kinds.length).toBe(before)
    stop()
  })
})
