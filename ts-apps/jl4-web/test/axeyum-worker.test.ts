import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { FromWorker, ToWorker } from '../src/lib/wasm/axeyum'

// The worker itself, with this file's global scope in the place of a worker's
const said: FromWorker[] = []
const scope = {
  postMessage: (message: FromWorker) => said.push(message),
  onmessage: null as
    | ((event: { data: ToWorker }) => Promise<void> | void)
    | null,
}
;(globalThis as { self?: unknown }).self = scope

/** The JS that wasm-bindgen would write, whose solver does as the script says. */
const glue = `data:text/javascript,${encodeURIComponent(`
  export const initSync = ({ module }) => { if (module.bad) throw new Error('bad module') }
  export const revision = () => 'glue 1'
  export const late = () => 'none was ready'
  const trap = () => { throw new WebAssembly.RuntimeError('unreachable') }
  export const solve = (script) => {
    if (script === 'sat') return 'sat\\n((x 1))\\n'
    if (script === 'too hard') throw 'a reason'
    if (script === 'trap') trap()
    return 'unsat\\n'
  }
  export const certify = (script, ms) => {
    if (!(ms > 0 && ms <= 1000)) throw new Error('no time was given')
    if (script === 'rejected') throw 'CERTIFICATE REJECTED'
    if (script === 'certificate traps') trap()
    return 'a certificate'
  }
`)}`

async function tell(message: ToWorker): Promise<FromWorker[]> {
  said.length = 0
  await scope.onmessage!({ data: message })
  return [...said]
}
const ask = (script: string) => tell({ script, ms: 1000 })
const good = {} as WebAssembly.Module

test('the worker answers for the solver, and reports what goes wrong', async () => {
  await import('../src/lib/wasm/axeyum.worker')

  const missing = await tell({ jsUrl: 'data:text/javascript,(', module: good })
  assert.equal(missing.length, 1)
  assert.ok('failed' in missing[0]!)
  assert.deepEqual(
    await tell({ jsUrl: glue, module: { bad: true } as never }),
    [{ failed: 'bad module' }]
  )
  assert.deepEqual(await ask('sat'), [
    { answer: { error: 'Axeyum was not loaded' } },
  ])

  assert.deepEqual(await tell({ jsUrl: glue, module: good }), [
    { revision: 'glue 1' },
  ])
  assert.deepEqual(await ask('sat'), [{ answer: { ok: 'sat\n((x 1))\n' } }])
  assert.deepEqual(await ask('too hard'), [{ answer: { error: 'a reason' } }])
  assert.deepEqual(await ask('trap'), [{ crashed: 'unreachable' }])

  const standing = { standing: { ok: 'unsat\n; note: none was ready\n' } }
  assert.deepEqual(await ask('proof'), [
    standing,
    { answer: { ok: 'unsat\n; note: a certificate\n' } },
  ])
  assert.deepEqual(await ask('rejected'), [
    standing,
    { answer: { error: 'CERTIFICATE REJECTED' } },
  ])
  assert.deepEqual(await ask('certificate traps'), [
    standing,
    { crashed: 'unreachable' },
  ])
})
