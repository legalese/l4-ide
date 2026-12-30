import { test, describe } from 'node:test'
import * as assert from 'node:assert/strict'
import type { RequiredUpdateStep } from 'jl4-client-rpc'
import {
  RequiredUpdate,
  isUpdateRequired,
  type UpdateHost,
} from '../required-update.js'

const editor = { version: '1.151.1', platform: 'darwin-arm64' }

/** The Marketplace's answer, with one published version. */
function published(
  version: string,
  extra: { targetPlatform?: string; engine?: string; preRelease?: boolean } = {}
) {
  const key = (k: string) => `Microsoft.VisualStudio.Code.${k}`
  return {
    versions: [
      {
        version,
        ...(extra.targetPlatform
          ? { targetPlatform: extra.targetPlatform }
          : {}),
        properties: [
          { key: key('Engine'), value: extra.engine ?? '^1.106.0' },
          ...(extra.preRelease
            ? [{ key: key('PreRelease'), value: 'true' }]
            : []),
        ],
      },
    ],
  }
}

describe('isUpdateRequired', () => {
  const required = (installed: string, answer: unknown) =>
    isUpdateRequired(installed, answer, editor)

  test('a newer minor or major version is required', () => {
    assert.equal(required('1.7.126', published('1.8.130')), true)
    assert.equal(required('1.7.126', published('2.0.1')), true)
    // Compared as numbers, not as text.
    assert.equal(required('1.9.1', published('1.10.0')), true)
  })

  test('a newer build of the same minor version is not', () => {
    assert.equal(required('1.7.100', published('1.7.126')), false)
    assert.equal(required('1.7.126', published('1.7.126')), false)
  })

  test('a version ahead of the Marketplace is left alone', () => {
    assert.equal(required('1.8.0', published('1.7.126')), false)
    assert.equal(required('2.0.0', published('1.9.0')), false)
  })

  test('only versions that can be installed here count', () => {
    const on = (targetPlatform: string) =>
      required('1.7.1', published('1.8.0', { targetPlatform }))
    assert.equal(on('darwin-arm64'), true)
    assert.equal(on('universal'), true)
    assert.equal(on('win32-x64'), false)
    assert.equal(
      required('1.7.1', published('1.8.0', { engine: '^1.152.0' })),
      false
    )
    // This VS Code is 1.151.1.
    assert.equal(
      required('1.7.1', published('1.8.0', { engine: '^1.151.2' })),
      false
    )
    assert.equal(
      required('1.7.1', published('1.8.0', { engine: '^1.151.1' })),
      true
    )
    assert.equal(
      required('1.7.1', published('1.8.0', { engine: 'soon' })),
      false
    )
    assert.equal(
      required('1.7.1', published('1.8.0', { preRelease: true })),
      false
    )
  })

  test('an answer that says nothing requires nothing', () => {
    for (const answer of [null, undefined, 'blocked', {}, { versions: [{}] }]) {
      assert.equal(required('1.7.1', answer), false)
    }
    assert.equal(required('unknown', published('1.8.0')), false)
  })
})

/** VS Code with 1.7.126 running, and 1.8.0 on the Marketplace. */
function setup(over: Partial<UpdateHost> = {}, saved?: string) {
  const steps: RequiredUpdateStep[] = []
  const failures: string[] = []
  const calls = { fetch: 0, install: 0, reload: 0 }
  const disk = ['1.7.126-darwin-arm64']
  const state = { market: published('1.8.0') as unknown, saved }
  const update = new RequiredUpdate({
    installed: '1.7.126',
    editor,
    fetchPublished: async () => {
      calls.fetch++
      if (state.market instanceof Error) throw state.market
      return state.market
    },
    install: async () => {
      calls.install++
      disk.push('1.8.0-darwin-arm64')
    },
    versionsOnDisk: async () => disk,
    reloadWindow: async () => {
      calls.reload++
    },
    reloadedFrom: {
      get: () => state.saved,
      set: async (version) => {
        state.saved = version
      },
    },
    stepChanged: (step) => steps.push(step),
    installFailed: (reason) => failures.push(reason),
    log: () => undefined,
    ...over,
  })
  return { update, steps, failures, calls, state }
}

const settled = () => new Promise((resolve) => setImmediate(resolve))

describe('RequiredUpdate', () => {
  test('installs on the first click and reloads on the second', async () => {
    const { update, steps, calls } = setup()
    await update.check()
    assert.equal(update.step, 'required')
    await update.proceed()
    assert.equal(calls.install, 1)
    assert.equal(calls.reload, 0)
    await update.proceed()
    assert.equal(calls.install, 1)
    assert.equal(calls.reload, 1)
    assert.deepEqual(steps, ['required', 'installing', 'installed'])
  })

  test('a click while installing does nothing', async () => {
    let done = () => {}
    let installs = 0
    const { update, calls } = setup({
      install: () => {
        installs++
        return new Promise<void>((resolve) => (done = resolve))
      },
      versionsOnDisk: async () => ['1.7.126', '1.8.0'],
    })
    await update.check()
    const first = update.proceed()
    await update.proceed()
    done()
    await first
    assert.equal(installs, 1)
    assert.equal(calls.reload, 0)
    assert.equal(update.step, 'installed')
  })

  test('every start asks the Marketplace, whatever it said before', async () => {
    const before = setup()
    before.update.start()
    await settled()
    before.update.dispose()
    assert.equal(before.update.step, 'required')
    // Nothing was saved.
    assert.equal(before.state.saved, undefined)

    const after = setup({}, before.state.saved)
    after.state.market = published('1.7.127')
    assert.equal(after.update.step, 'none')
    after.update.start()
    await settled()
    after.update.dispose()
    assert.equal(after.calls.fetch, 1)
    assert.equal(after.update.step, 'none')
    assert.deepEqual(after.steps, [])
  })

  test('is lifted when the new version is taken back', async () => {
    const { update, steps, state } = setup()
    await update.check()
    state.market = published('1.7.127')
    await update.check()
    assert.deepEqual(steps, ['required', 'none'])
  })

  test('is lifted while the Marketplace is out of reach', async () => {
    const { update, steps, calls, state } = setup()
    state.market = new Error('offline')
    await update.check()
    await update.proceed()
    assert.deepEqual(steps, [])
    assert.equal(calls.install, 0)

    state.market = published('1.8.0')
    await update.check()
    state.market = new Error('offline')
    await update.check()
    assert.deepEqual(steps, ['required', 'none'])
  })

  test('a failed install says why and lifts it until the next start', async () => {
    const { update, steps, failures } = setup({
      install: async () => {
        throw new Error('no space left')
      },
    })
    await update.check()
    await update.proceed()
    await update.check()
    assert.deepEqual(steps, ['required', 'installing', 'none'])
    assert.deepEqual(failures, ['no space left'])
  })

  test('an install that brings nothing newer counts as failed', async () => {
    const { update, steps, failures } = setup({ install: async () => {} })
    await update.check()
    await update.proceed()
    assert.deepEqual(steps, ['required', 'installing', 'none'])
    assert.equal(failures.length, 1)
  })

  test('an install that never ends counts as failed', async (t) => {
    t.mock.timers.enable({ apis: ['setTimeout'] })
    const { update, failures } = setup({ install: () => new Promise(() => {}) })
    await update.check()
    const pressed = update.proceed()
    assert.equal(update.step, 'installing')
    t.mock.timers.tick(10 * 60 * 1000)
    await pressed
    assert.equal(update.step, 'none')
    assert.equal(failures.length, 1)
  })

  test('a check that answers after the click changes nothing', async () => {
    let answer: (market: unknown) => void = () => {}
    const { update, steps } = setup({
      fetchPublished: () => new Promise((resolve) => (answer = resolve)),
    })
    const first = update.check()
    answer(published('1.8.0'))
    await first
    const late = update.check()
    await update.proceed()
    answer(published('1.7.127'))
    await late
    assert.deepEqual(steps, ['required', 'installing', 'installed'])
  })

  test('reloads even when that cannot be saved', async () => {
    const { update, calls } = setup({
      reloadedFrom: {
        get: () => undefined,
        set: async () => {
          throw new Error('read-only')
        },
      },
    })
    await update.check()
    await update.proceed()
    await update.proceed()
    assert.equal(calls.reload, 1)
  })

  test('does not ask again when a reload did not bring the update', async () => {
    const before = setup()
    await before.update.check()
    await before.update.proceed()
    await before.update.proceed()
    assert.equal(before.state.saved, '1.7.126')

    // The old version starts again: no second round.
    const same = setup({}, before.state.saved)
    same.update.start()
    await settled()
    assert.equal(same.calls.fetch, 0)
    assert.equal(same.update.step, 'none')

    // The new version starts: forgotten, so going back to the old one asks.
    const next = setup({ installed: '1.8.0' }, before.state.saved)
    next.update.start()
    await settled()
    next.update.dispose()
    assert.equal(next.update.step, 'none')
    assert.equal(next.state.saved, undefined)
  })
})
