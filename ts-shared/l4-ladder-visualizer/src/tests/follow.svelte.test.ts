/**
 * followAsk, the runes behind the Ask view: a new model is asked for its first question once,
 * an answer asks once more, and the state follows. (Asking the language server again on every
 * change of state kept the Ask tab busy forever.)
 */
import { flushSync } from 'svelte'
import { describe, expect, it } from 'vitest'
import type { AskQuestion, AskReply } from 'jl4-client-rpc'
import { AskModel, type AskBackend } from '../lib/ask/ask-model.js'
import { followAsk } from '../lib/ask/follow.svelte.js'

const served: AskQuestion = {
  kind: 'input',
  path: ['employee', 'has served at least 3 months'],
  label: "employee's `has served at least 3 months`",
  type: { kind: 'boolean' },
}

/** One question; its answer decides the rule. */
function reply(values: Record<string, unknown>): AskReply {
  const employee = values.employee as Record<string, boolean> | undefined
  const known = employee?.['has served at least 3 months']
  return {
    determined: known ?? null,
    value: known ?? null,
    next: known === undefined ? served : null,
    open: known === undefined ? [served] : [],
    settled: {},
  }
}

function counting() {
  const calls: Record<string, unknown>[] = []
  const backend: AskBackend = {
    ask: async (values) => {
      calls.push(values)
      return reply(values)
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
