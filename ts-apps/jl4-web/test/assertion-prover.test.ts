import assert from 'node:assert/strict'
import { test } from 'node:test'
import {
  AssertionProver,
  mayBeAsserted,
  type Proves,
} from '../src/lib/wasm/assertion-prover'
import { Axeyum } from '../src/lib/wasm/axeyum'
import { axeyumThat, Stub, wait } from './stub'

const source = [
  'GIVEN p IS A NUMBER',
  '`refund for` p MEANS p TIMES 0.9',
  '',
  '  #ASSERT `refund for` price',
  '    AT MOST price',
  '    -- a comment, no part of it',
  '  #ASSERT price AT MOST 1 ; #ASSERT price AT MOST 2',
  '',
  '#EVAL 1',
  '  PLUS 1',
].join('\n')

const range = (from: number, start: number, to: number, end: number) => ({
  start: { line: from, character: start },
  end: { line: to, character: end },
})
const places = [range(3, 2, 4, 17), range(6, 2, 6, 25), range(6, 28, 6, 51)]

/**
 * A stand-in for L4: it asks one question, named after the place, about the
 * assertion that starts there, and says what came back.
 */
function l4({ text = '', of = places } = {}) {
  const calls: string[] = []
  const proves: Proves = {
    provePlaces: async () => (calls.push('places'), of),
    proveAt: async (_source, { line, character }, _name, ask, seconds) => {
      const at = `${line}:${character}`
      calls.push(at)
      const answer = await ask(`question ${at}`, seconds)
      const said = 'ok' in answer ? answer.ok.trim() : answer.error
      return {
        range: of.find(
          ({ start }) => start.line === line && start.character === character
        )!,
        text: `verdict ${at}\n\n${text || said}`,
        settled: 'ok' in answer,
      }
    },
  }
  return { calls, proves }
}
const at = (line: number, character = 3) => ({ line, character })
const unsat = () =>
  axeyumThat((_, say) => say({ answer: { ok: 'unsat\n' } })).axeyum
const signal = new AbortController().signal

test('L4 is asked only about a line that an #ASSERT may reach', async () => {
  assert.deepEqual(
    [0, 1, 3, 4, 5, 6, 8, 9, 99].map((line) => mayBeAsserted(source, line)),
    [false, false, true, true, true, true, false, false, false]
  )
  const { calls, proves } = l4()
  assert.equal(
    await new AssertionProver(proves, unsat()).hover(source, at(1)),
    null
  )
  assert.deepEqual(calls, [])
})

test('each assertion shows its own verdict, and nothing else shows one', async () => {
  const { calls, proves } = l4()
  const prover = new AssertionProver(proves, unsat())
  const shown = async (line: number, character?: number) =>
    (await prover.hover(source, at(line, character)))?.markdown.split('\n')[1]
  assert.equal(await shown(3), 'verdict 3:2')
  assert.equal(await shown(4), 'verdict 3:2')
  // two on a line
  assert.equal(await shown(6), 'verdict 6:2')
  assert.equal(await shown(6, 30), 'verdict 6:28')
  assert.equal(await shown(3), 'verdict 3:2')
  // the edges of one, and past them; and the comment below it
  assert.equal(await shown(3, 2), 'verdict 3:2')
  assert.equal(await shown(4, 17), 'verdict 3:2')
  assert.equal(await shown(3, 1), undefined)
  assert.equal(await shown(4, 18), undefined)
  assert.equal(await shown(5), undefined)
  assert.equal(await shown(6, 26), undefined)
  // twice for the first: the solver was not ready yet
  assert.deepEqual(calls, ['places', '3:2', '3:2', '6:2', '6:28'])
})

test('a verdict is of the text it was found in', async () => {
  const { calls, proves } = l4()
  const prover = new AssertionProver(proves, unsat())
  await prover.hover(source, at(3))
  calls.length = 0
  await prover.hover(source, at(3))
  assert.deepEqual(calls, [])
  await prover.hover(source + '\n', at(3))
  assert.deepEqual(calls, ['places', '3:2'])
})

test('the solver and its version are named, in text that cannot end its block', async () => {
  const { proves } = l4({ text: 'It is about ```x```.' })
  const prover = new AssertionProver(proves, unsat())
  assert.equal(
    (await prover.hover(source, at(3)))?.markdown,
    '````text\nverdict 3:2\nSolver: Axeyum stub 1 (WebAssembly), experimental\n\nIt is about ```x```.\n````'
  )
})

test('no solver is named, or downloaded, where L4 has no question for one', async () => {
  const { axeyum, downloads } = axeyumThat(() => {})
  const undecided = {
    range: places[0]!,
    text: 'undecided\n\nWhy.',
    settled: false,
  }
  const prover = new AssertionProver(
    { ...l4().proves, proveAt: async () => undecided },
    axeyum
  )
  assert.equal(
    (await prover.hover(source, at(3)))?.markdown,
    '```text\nundecided\n\nWhy.\n```'
  )
  assert.equal(downloads(), 0)
})

test('where there is nothing to prove, L4 is asked once a text', async () => {
  const { calls, proves } = l4({ of: [] })
  const prover = new AssertionProver(proves, unsat())
  assert.equal(await prover.hover(source, at(3)), null)
  assert.equal(await prover.hover(source, at(6)), null)
  assert.deepEqual(calls, ['places'])
})

test('what was not settled is asked again', async () => {
  let tries = 0
  const { axeyum } = axeyumThat((_, say) =>
    say({ answer: ++tries === 1 ? { error: 'too hard' } : { ok: 'unsat\n' } })
  )
  const prover = new AssertionProver(l4().proves, axeyum)
  assert.match((await prover.hover(source, at(3)))!.markdown, /too hard/)
  assert.match((await prover.hover(source, at(3)))!.markdown, /unsat/)
})

test('a question waits for the solver to be ready, and is then asked with all its time', async () => {
  let arrive = () => {}
  const here = new Promise<void>((done) => (arrive = done))
  Stub.all = []
  const axeyum = new Axeyum(
    '/x.js',
    () => new Stub((_, say) => say({ answer: { ok: 'unsat\n' } })),
    async () => (await here, {} as WebAssembly.Module)
  )
  const { calls, proves } = l4()
  const prover = new AssertionProver(proves, axeyum)
  const hover = prover.hover(source, at(3))
  await wait(20)
  // one that comes meanwhile waits too
  const other = prover.hover(source, at(3))
  await wait(20)
  assert.deepEqual(calls, ['places', '3:2'])
  arrive()
  assert.match((await hover)!.markdown, /unsat/)
  assert.equal(await other, await hover)
  assert.deepEqual(calls, ['places', '3:2', '3:2'])
})

test('a failed download is said, and tried again at the next hover', async () => {
  let tries = 0
  const axeyum = new Axeyum(
    '/x.js',
    () => new Stub((_, say) => say({ answer: { ok: 'unsat\n' } })),
    async () => {
      if (++tries === 1) throw new Error('offline')
      return {} as WebAssembly.Module
    }
  )
  const prover = new AssertionProver(l4().proves, axeyum)
  assert.equal(
    (await prover.hover(source, at(3)))?.markdown,
    '```text\nverdict 3:2\nSolver: Axeyum, which could not be asked, experimental\n\nAxeyum could not be loaded: offline\n```'
  )
  assert.match((await prover.hover(source, at(3)))!.markdown, /unsat/)
})

test('a second hover on an assertion joins the first, and one on another ends it', async () => {
  const { axeyum } = axeyumThat((script, say) => {
    if (script === 'question 6:2') say({ answer: { ok: 'unsat\n' } })
  })
  await axeyum.load(signal)
  const { calls, proves } = l4()
  const prover = new AssertionProver(proves, axeyum)
  const first = [prover.hover(source, at(3)), prover.hover(source, at(4))]
  await wait(20)
  assert.deepEqual(calls, ['places', '3:2'])
  assert.match((await prover.hover(source, at(6)))!.markdown, /verdict 6:2/)
  assert.deepEqual(await Promise.all(first), [null, null])
  assert.deepEqual(
    Stub.all.map((s) => s.ended),
    [true, false]
  )
  // what was given up was not kept
  calls.length = 0
  void prover.hover(source, at(3))
  await wait(20)
  assert.deepEqual(calls, ['3:2'])
  prover.dispose()
  assert.ok(Stub.all.every((s) => s.ended))
})

test('what is given up while the solver loads is not asked again', async () => {
  const { calls, proves } = l4()
  const axeyum = new Axeyum(
    '/x.js',
    () => new Stub(() => {}, 'silent'),
    async () => ({}) as WebAssembly.Module
  )
  Stub.all = []
  const prover = new AssertionProver(proves, axeyum)
  const hover = prover.hover(source, at(3))
  await wait(20)
  prover.stop()
  assert.equal(await hover, null)
  assert.deepEqual(calls, ['places', '3:2'])
  assert.deepEqual(
    Stub.all.map((s) => s.ended),
    [true]
  )
})

test('the end of the prover ends a solver that waits for a question', async () => {
  const prover = new AssertionProver(l4().proves, unsat())
  await prover.hover(source, at(3))
  assert.equal(Stub.all[0]!.ended, false)
  prover.dispose()
  assert.equal(Stub.all[0]!.ended, true)
})

test('a question that L4 no longer waits for is given up', async () => {
  const { axeyum } = axeyumThat(() => {})
  await axeyum.load(signal)
  const prover = new AssertionProver(
    {
      ...l4().proves,
      proveAt: async (_s, _at, _n, ask) => {
        void ask('question', 5)
        await wait(20)
        return { range: places[0]!, text: 'no verdict', settled: false }
      },
    },
    axeyum
  )
  assert.match((await prover.hover(source, at(3)))!.markdown, /no verdict/)
  assert.equal(Stub.all[0]!.ended, true)
})

test('an edit gives up the work on the old text, and joins none of it', async () => {
  let finish = () => {}
  const slow = new Promise<void>((done) => (finish = done))
  const texts: string[] = []
  const prover = new AssertionProver(
    {
      provePlaces: async () => places,
      proveAt: async (text) => {
        texts.push(text)
        if (texts.length === 1) await slow
        return {
          range: places[0]!,
          text: `of text ${texts.length}`,
          settled: true,
        }
      },
    },
    unsat()
  )
  const first = prover.hover(source, at(3))
  await wait(20)
  const newer = source.replace('0.9', '1.9')
  // the same place in the new text, while the old one is still worked on
  assert.match((await prover.hover(newer, at(3)))!.markdown, /of text 2/)
  finish()
  assert.equal(await first, null)
  assert.match((await prover.hover(newer, at(3)))!.markdown, /of text 2/)
  assert.deepEqual(texts, [source, newer])
})

test('nothing is asked, or downloaded, for a hover that is over before L4 answers', async () => {
  const { axeyum, downloads } = axeyumThat(() => {})
  const { calls, proves } = l4()
  const slowly =
    <A extends unknown[], R>(act: (...args: A) => Promise<R>) =>
    async (...args: A) => (await wait(20), act(...args))
  // an edit while L4 finds the places in the old text
  const edited = new AssertionProver(
    { ...proves, provePlaces: slowly(proves.provePlaces) },
    axeyum
  )
  const old = edited.hover(source, at(3))
  void edited.hover(source + '\n', at(1))
  void edited.hover(source + '\n', at(3))
  assert.equal(await old, null)
  edited.dispose()
  assert.deepEqual(
    calls.filter((call) => call === '3:2'),
    []
  )
  // given up while L4 writes the question
  const givenUp = new AssertionProver(
    { ...proves, proveAt: slowly(proves.proveAt) },
    axeyum
  )
  const hover = givenUp.hover(source, at(3))
  await wait(10)
  givenUp.stop()
  assert.equal(await hover, null)
  assert.equal(downloads(), 0)
})

test('an error in L4 shows nothing, and is not remembered', async (t) => {
  const errors = t.mock.method(console, 'error', () => {})
  let calls = 0
  const trap = async () => {
    calls++
    throw new Error('a trap')
  }
  for (const part of ['provePlaces', 'proveAt'] as const) {
    calls = 0
    errors.mock.resetCalls()
    const prover = new AssertionProver(
      { ...l4().proves, [part]: trap },
      unsat()
    )
    assert.equal(await prover.hover(source, at(3)), null)
    assert.equal(await prover.hover(source, at(3)), null)
    assert.equal(calls, 2)
    assert.equal(errors.mock.callCount(), 2)
  }
})
