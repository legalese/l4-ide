/** Which solver the language server is told to ask, and by whose choice. */
import assert from 'node:assert/strict'
import { describe, test } from 'node:test'

import { settingsForServer, withUsersSolver } from '../prove-setting.js'

describe('withUsersSolver', () => {
  test('passes on the solver that the user chose', () => {
    assert.deepEqual(
      withUsersSolver({ prove: { solver: 'default' }, mcpPort: 1 }, 'axeyum'),
      { prove: { solver: 'axeyum' }, mcpPort: 1 }
    )
  })

  test('does not pass on one that the user did not choose', () => {
    assert.deepEqual(
      withUsersSolver({ prove: { solver: 'axeyum' }, mcpPort: 1 }, undefined),
      { prove: { solver: 'default' }, mcpPort: 1 }
    )
  })

  test('completes settings of another shape, and leaves alone what is none', () => {
    assert.equal(withUsersSolver(null, 'axeyum'), null)
    assert.deepEqual(withUsersSolver({ prove: 'axeyum' }, undefined), {
      prove: { solver: 'default' },
    })
  })
})

describe('settingsForServer', () => {
  /** What the server is told when it asks for these sections, where VS Code
   *  answers `settings` for each and says this of `prove.solver`. */
  const told = async (
    sections: string[],
    settings: unknown,
    inspected: object | undefined
  ) => {
    const asked: string[] = []
    const { configuration } = settingsForServer(() => ({
      inspect: (key) => {
        asked.push(key)
        return inspected
      },
    }))
    const answer = await configuration!(
      { items: sections.map((section) => ({ section })) },
      undefined as never,
      () => sections.map(() => settings)
    )
    assert.deepEqual(asked, ['prove.solver'])
    return answer
  }

  test('answers with the value in the user’s own settings', async () => {
    const settings = { prove: { solver: 'axeyum' }, mcpPort: 1 }
    assert.deepEqual(
      await told(['jl4'], settings, { defaultValue: 'default' }),
      [{ prove: { solver: 'default' }, mcpPort: 1 }]
    )
    assert.deepEqual(
      await told(
        ['jl4'],
        { prove: { solver: 'default' } },
        { globalValue: 'axeyum' }
      ),
      [{ prove: { solver: 'axeyum' } }]
    )
    assert.deepEqual(await told(['jl4'], settings, undefined), [
      { prove: { solver: 'default' }, mcpPort: 1 },
    ])
  })

  test('leaves other sections as they are', async () => {
    assert.deepEqual(await told(['editor', 'jl4'], {}, undefined), [
      {},
      { prove: { solver: 'default' } },
    ])
  })

  test('tells the server only that something changed, so that it asks', async () => {
    const sent: unknown[] = []
    const { didChangeConfiguration } = settingsForServer(() => {
      throw new Error('no setting is read here')
    })
    await didChangeConfiguration!(['jl4'], async (sections) => {
      sent.push(sections)
    })
    assert.deepEqual(sent, [undefined])
  })
})
