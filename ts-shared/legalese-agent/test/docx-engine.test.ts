import { after, describe, test } from 'node:test'
import * as assert from 'node:assert/strict'
import { setTimeout as sleep } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { DocxError, WorkerDocxEngine } from '../src/index.js'
import { inProcessDocxEngine } from '../src/docx-engine.js'
import { P, fixtureDocx } from './review-fixture.js'

const script = fileURLToPath(new URL('./docx-worker.js', import.meta.url))
const hog = fileURLToPath(new URL('./docx-worker-hog.js', import.meta.url))

describe('Word engine in a worker', () => {
  const engines: WorkerDocxEngine[] = []
  const engine = (
    ...args: ConstructorParameters<typeof WorkerDocxEngine>
  ): WorkerDocxEngine => {
    const e = new WorkerDocxEngine(...args)
    engines.push(e)
    return e
  }
  after(async () => {
    await Promise.all(engines.map((e) => e.close()))
  })

  test('reads and reviews as it does in process', async () => {
    const worker = engine(script)
    const bytes = fixtureDocx()
    const draft = await worker.readDraft(bytes)
    const here = await inProcessDocxEngine.readDraft(bytes)
    assert.deepEqual(draft.blocks, here.blocks)
    assert.equal(draft.byId.get(P.dueCare), draft.blocks[P_INDEX(draft)])

    const reviewed = await worker.review(
      draft,
      [{ id: '1', paragraph: P.deliver, comment: 'Too long?' }],
      []
    )
    assert.deepEqual(reviewed.problems, [])
    assert.equal(reviewed.placed.length, 1)
    const reread = await inProcessDocxEngine.readDraft(reviewed.docx)
    assert.equal(reread.comments.length, here.comments.length + 1)
  })

  test('says why a file cannot be read', async () => {
    const worker = engine(script)
    await assert.rejects(
      worker.readDraft(new Uint8Array(Buffer.from('not a zip'))),
      (err: unknown) =>
        err instanceof DocxError && /not a Word file/.test(err.message)
    )
  })

  test('running out of memory fails the call, not the caller', async () => {
    const worker = engine(hog, {
      resourceLimits: { maxOldGenerationSizeMb: 32 },
    })
    await assert.rejects(
      worker.readDraft(fixtureDocx()),
      (err: unknown) =>
        err instanceof DocxError && /too large to open/.test(err.message)
    )
  })

  test('stops when idle, and starts again when called', async () => {
    const worker = engine(script, { idleMs: 20 })
    await worker.readDraft(fixtureDocx())
    const running = (): boolean =>
      (worker as unknown as { worker: unknown }).worker !== null
    assert.equal(running(), true)
    await sleep(200)
    assert.equal(running(), false)
    const draft = await worker.readDraft(fixtureDocx())
    assert.ok(draft.blocks.length > 0)
  })
})

function P_INDEX(draft: { blocks: Array<{ id: string }> }): number {
  return draft.blocks.findIndex((b) => b.id === P.dueCare)
}
