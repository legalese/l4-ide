import { test, describe } from 'node:test'
import * as assert from 'node:assert/strict'
import { pairServiceSettings } from '../service-settings.js'

const MINE = 'https://rules.example'
const THEIRS = 'https://elsewhere.example'

describe('pairServiceSettings', () => {
  test('nothing set', () => {
    assert.deepEqual(pairServiceSettings(undefined, undefined), {
      url: '',
      apiKey: '',
      userKeyWithheld: false,
    })
  })

  test('user settings: the key goes with the URL, or with no URL', () => {
    for (const url of [MINE, '', undefined])
      assert.deepEqual(
        pairServiceSettings({ globalValue: url }, { globalValue: 'sk_user' }),
        { url: url ?? '', apiKey: 'sk_user', userKeyWithheld: false }
      )
  })

  test("a workspace's own URL does not get the user's key", () => {
    for (const url of [MINE, '', undefined])
      assert.deepEqual(
        pairServiceSettings(
          { globalValue: url, workspaceValue: THEIRS },
          { globalValue: 'sk_user' }
        ),
        { url: THEIRS, apiKey: '', userKeyWithheld: true }
      )
  })

  test('a workspace that clears the URL does not get the key either', () => {
    assert.deepEqual(
      pairServiceSettings(
        { globalValue: MINE, workspaceValue: '' },
        { globalValue: 'sk_user' }
      ),
      { url: '', apiKey: '', userKeyWithheld: true }
    )
  })

  test('a workspace can bring its own URL and key', () => {
    assert.deepEqual(
      pairServiceSettings(
        { globalValue: MINE, workspaceValue: THEIRS },
        { globalValue: 'sk_user', workspaceValue: 'sk_workspace' }
      ),
      { url: THEIRS, apiKey: 'sk_workspace', userKeyWithheld: false }
    )
  })

  test("the user's key goes to a workspace URL the user has set too", () => {
    for (const url of [MINE, `${MINE}/`])
      assert.deepEqual(
        pairServiceSettings(
          { globalValue: MINE, workspaceValue: url },
          { globalValue: 'sk_user' }
        ),
        { url, apiKey: 'sk_user', userKeyWithheld: false }
      )
  })

  test('a URL that only starts the same is another URL', () => {
    for (const url of [`${MINE}.evil.example`, 'http://rules.example'])
      assert.equal(
        pairServiceSettings(
          { globalValue: MINE, workspaceValue: url },
          { globalValue: 'sk_user' }
        ).apiKey,
        ''
      )
  })

  test('a workspace key without a workspace URL is not used', () => {
    assert.deepEqual(
      pairServiceSettings(
        { globalValue: MINE },
        { globalValue: 'sk_user', workspaceValue: 'sk_workspace' }
      ),
      { url: MINE, apiKey: 'sk_user', userKeyWithheld: false }
    )
  })

  test('values that are not text count as unset', () => {
    assert.deepEqual(
      pairServiceSettings(
        { globalValue: MINE, workspaceValue: null },
        { globalValue: 'sk_user', workspaceValue: 7 }
      ),
      { url: MINE, apiKey: 'sk_user', userKeyWithheld: false }
    )
  })
})
