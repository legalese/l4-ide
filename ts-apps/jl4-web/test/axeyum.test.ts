import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Axeyum, moduleUrl } from '../src/lib/wasm/axeyum'
import { axeyumThat, never, Stub, wait } from './stub'

const signal = never()

test('nothing is downloaded before it is asked for, and then once', async () => {
  const { axeyum, downloads } = axeyumThat((_, say) =>
    say({ answer: { ok: 'sat\n' } })
  )
  assert.equal(downloads(), 0)
  assert.equal(axeyum.ready, false)
  assert.equal(axeyum.version, undefined)
  assert.deepEqual(await axeyum.ask('a', 5, signal), { ok: 'sat\n' })
  assert.deepEqual(await axeyum.ask('b', 2, signal), { ok: 'sat\n' })
  assert.equal(downloads(), 1)
  assert.equal(axeyum.ready, true)
  assert.equal(axeyum.version, 'stub 1')
  assert.deepEqual(
    Stub.all.map((s) => s.asked),
    [
      [
        ['a', 5000],
        ['b', 2000],
      ],
    ]
  )
  assert.equal(moduleUrl('/a/l4_axeyum.js'), '/a/l4_axeyum_bg.wasm')
})

test('a solver that runs past its limit is ended, and the next question gets a new one', async () => {
  const { axeyum, downloads } = axeyumThat((script, say) => {
    if (script !== 'hard') say({ answer: { ok: 'sat\n' } })
  })
  assert.deepEqual(await axeyum.ask('hard', 0.05, signal), {
    error: 'timeout after 0.05s',
  })
  assert.equal(Stub.all[0]!.ended, true)
  assert.deepEqual(await axeyum.ask('easy', 5, signal), { ok: 'sat\n' })
  assert.equal(Stub.all.length, 2)
  assert.equal(downloads(), 1)
})

test('questions go one at a time, each with its own answer', async () => {
  const { axeyum } = axeyumThat((script, say) =>
    setTimeout(
      () => say({ answer: { ok: script } }),
      script === 'slow' ? 40 : 0
    )
  )
  assert.deepEqual(
    await Promise.all(['slow', 'quick'].map((s) => axeyum.ask(s, 5, signal))),
    [{ ok: 'slow' }, { ok: 'quick' }]
  )
  assert.equal(Stub.all.length, 1)
})

const proof = { ok: 'unsat\n; note: none was ready\n' }

test('a proof stands without its certificate where that is late or crashes', async () => {
  const late = axeyumThat((_, say) => say({ standing: proof })).axeyum
  assert.deepEqual(await late.ask('a', 0.05, signal), proof)
  const crashes = axeyumThat((_, say) => {
    say({ standing: proof })
    say({ crashed: 'unreachable' })
  }).axeyum
  assert.deepEqual(await crashes.ask('a', 5, signal), proof)
  assert.equal(Stub.all[0]!.ended, true)
})

test('a certificate that Axeyum turns down leaves no proof standing', async () => {
  const { axeyum } = axeyumThat((_, say) => {
    say({ standing: proof })
    say({ answer: { error: 'CERTIFICATE REJECTED' } })
  })
  assert.deepEqual(await axeyum.ask('a', 5, signal), {
    error: 'CERTIFICATE REJECTED',
  })
})

test('a solver that crashed is not asked again', async () => {
  const { axeyum } = axeyumThat((script, say, worker) => {
    if (script === 'trap') say({ crashed: 'unreachable' })
    else if (script === 'error') worker.fails('out of memory')
    else say({ answer: { ok: 'sat\n' } })
  })
  assert.deepEqual(await axeyum.ask('trap', 5, signal), {
    error: 'Axeyum crashed: unreachable',
  })
  assert.deepEqual(await axeyum.ask('error', 5, signal), {
    error: 'Axeyum crashed: out of memory',
  })
  assert.deepEqual(await axeyum.ask('fine', 5, signal), { ok: 'sat\n' })
  assert.deepEqual(
    Stub.all.map((s) => s.ended),
    [true, true, false]
  )
})

test('a question that is given up ends the solver, and one that waits is never sent', async () => {
  const { axeyum } = axeyumThat(() => {})
  const cancel = new AbortController()
  const first = axeyum.ask('first', 5, cancel.signal)
  const second = axeyum.ask('second', 5, cancel.signal)
  await wait(20)
  cancel.abort()
  const givenUp = { error: 'the question was given up' }
  assert.deepEqual([await first, await second], [givenUp, givenUp])
  assert.deepEqual(
    Stub.all.map((s) => [s.asked.map(([script]) => script), s.ended]),
    [[['first'], true]]
  )
})

test('it can be made ready before a question, and is not ready once it was ended', async () => {
  const { axeyum } = axeyumThat((script, say) => {
    if (script !== 'hard') say({ answer: { ok: 'sat\n' } })
  })
  const loading = axeyum.load(signal)
  assert.equal(axeyum.ready, false)
  assert.equal(await loading, undefined)
  assert.equal(axeyum.ready, true)
  assert.deepEqual(Stub.all[0]!.asked, [])
  await axeyum.ask('hard', 0.05, signal)
  assert.equal(axeyum.ready, false)
  assert.equal(await axeyum.load(signal), undefined)
  assert.equal(Stub.all.length, 2)
})

test('it is not ready before the worker says so', async () => {
  const axeyum = new Axeyum(
    '/x.js',
    () => new Stub(() => {}, 'silent'),
    async () => ({}) as WebAssembly.Module
  )
  void axeyum.load(signal)
  await wait(20)
  assert.equal(axeyum.ready, false)
  axeyum.dispose()
})

test('a load that is given up leaves alone the worker of the next one', async () => {
  const { axeyum } = axeyumThat((_, say) => say({ answer: { ok: 'sat\n' } }))
  const cancel = new AbortController()
  const first = axeyum.load(cancel.signal)
  const second = axeyum.load(signal)
  await wait(0)
  cancel.abort()
  await first
  assert.equal(await second, undefined)
  assert.equal(axeyum.ready, true)
  assert.equal(Stub.all.at(-1)!.ended, false)
})

test('nothing is started after the end', async () => {
  const { axeyum } = axeyumThat((_, say) => say({ answer: { ok: 'sat\n' } }))
  await axeyum.ask('a', 5, signal)
  axeyum.dispose()
  assert.equal(Stub.all[0]!.ended, true)
  assert.ok('error' in (await axeyum.ask('b', 5, signal)))
  assert.equal(Stub.all.length, 1)
})

test('a download that fails is no answer, and is tried again', async () => {
  let tries = 0
  const axeyum = new Axeyum(
    '/x.js',
    () => new Stub((_, say) => say({ answer: { ok: 'sat\n' } })),
    async () => {
      if (++tries === 1) throw new Error('404')
      return {} as WebAssembly.Module
    }
  )
  assert.deepEqual(await axeyum.ask('a', 5, signal), {
    error: 'Axeyum could not be loaded: 404',
  })
  assert.deepEqual(await axeyum.ask('a', 5, signal), { ok: 'sat\n' })
})

test('a worker that does not start is ended, whether it says so or not', async () => {
  for (const [start, why] of [
    ['fails', 'no such file'],
    ['silent', 'timeout after 0.05s'],
  ] as const) {
    Stub.all = []
    const axeyum = new Axeyum(
      '/x.js',
      () => new Stub(() => {}, start),
      async () => ({}) as WebAssembly.Module,
      0.05
    )
    for (const count of [1, 2]) {
      assert.deepEqual(await axeyum.ask('a', 5, signal), {
        error: `Axeyum could not be loaded: ${why}`,
      })
      assert.equal(Stub.all.length, count)
      assert.ok(Stub.all.every((s) => s.ended))
    }
  }
})
