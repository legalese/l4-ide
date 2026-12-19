import { describe, expect, test } from 'vitest'
import {
  adoptTurn,
  applyCloudEvent,
  canCloneOrSync,
  groupHistory,
  isRunningEntry,
  mergeHistory,
  newCloudInfo,
  relativeTime,
  type HistoryEntry,
  rollbackOffer,
  type CloudConversation,
} from './cloud-chat'

const SID = '01K6B8Z6X9Q4M2N7P3R5T8V0WA'
const SHA = 'a'.repeat(40)
const PARENT = 'b'.repeat(40)

function conv(): CloudConversation {
  return {
    turns: [],
    streaming: false,
    activeTurnId: null,
    cloud: newCloudInfo(SID),
  }
}

describe('mergeHistory', () => {
  test('merges local and cloud entries by last activity', () => {
    const entries = mergeHistory(
      [
        {
          id: 'conv-old',
          title: 'Old',
          model: 'm',
          createdAt: '2026-09-01T00:00:00Z',
          lastActiveAt: '2026-09-01T00:00:00Z',
          messageCount: 2,
        },
        {
          id: 'conv-new',
          title: 'New',
          model: 'm',
          createdAt: '2026-09-27T00:00:00Z',
          lastActiveAt: '2026-09-27T00:00:00Z',
          messageCount: 2,
        },
      ],
      [
        {
          sessionId: SID,
          title: '',
          created: Date.parse('2026-09-10T00:00:00Z'),
          lastActivity: Date.parse('2026-09-10T00:00:00Z'),
          state: 'sleeping',
        },
      ]
    )
    expect(entries.map((e) => e.id)).toEqual([
      'conv-new',
      `cloud:${SID}`,
      'conv-old',
    ])
    expect(entries[1]).toMatchObject({
      kind: 'cloud',
      title: 'Cloud session',
      state: 'sleeping',
    })
  })
})

describe('archived conversations', () => {
  test('carry the mark from either list', () => {
    const entries = mergeHistory(
      [
        {
          id: 'conv-a',
          title: 'A',
          model: 'm',
          createdAt: '2026-12-01T00:00:00Z',
          lastActiveAt: '2026-12-01T00:00:00Z',
          messageCount: 2,
          archivedAt: '2026-12-02T00:00:00Z',
        },
        {
          id: 'conv-b',
          title: 'B',
          model: 'm',
          createdAt: '2026-12-01T00:00:00Z',
          lastActiveAt: '2026-12-01T00:00:00Z',
          messageCount: 2,
        },
      ],
      [
        {
          sessionId: SID,
          title: 'C',
          created: 1,
          lastActivity: 2,
          state: 'sleeping',
          archived: true,
        },
      ]
    )
    expect(Object.fromEntries(entries.map((e) => [e.id, e.archived]))).toEqual({
      'conv-a': true,
      'conv-b': false,
      [`cloud:${SID}`]: true,
    })
  })
})

describe('isRunningEntry', () => {
  const local: HistoryEntry = {
    kind: 'local',
    id: 'conv-a',
    title: 'A',
    lastActivity: 0,
    archived: false,
  }
  const cloud = (state: Extract<HistoryEntry, { kind: 'cloud' }>['state']) =>
    ({
      kind: 'cloud',
      id: `cloud:${SID}`,
      sessionId: SID,
      title: 'C',
      lastActivity: 0,
      archived: false,
      state,
    }) as HistoryEntry
  const none = new Set<string>()

  test('a local chat runs while a turn streams or waits for the user', () => {
    expect(isRunningEntry(local, none, none)).toBe(false)
    expect(isRunningEntry(local, new Set(['conv-a']), none)).toBe(true)
    expect(isRunningEntry(local, none, new Set(['conv-a']))).toBe(true)
  })

  test('a cloud session runs while its compute is up', () => {
    for (const state of ['starting', 'running', 'busy', 'waiting'] as const) {
      expect(isRunningEntry(cloud(state), none, none)).toBe(true)
    }
    for (const state of ['sleeping', 'parked'] as const) {
      expect(isRunningEntry(cloud(state), none, none)).toBe(false)
    }
  })
})

describe('groupHistory', () => {
  test('groups by day, then month, in the order given', () => {
    const now = new Date(2026, 11, 14, 15, 0)
    const at = (d: Date, id: string): HistoryEntry => ({
      kind: 'local',
      id,
      title: id,
      lastActivity: d.getTime(),
      archived: false,
    })
    const groups = groupHistory(
      [
        at(new Date(2026, 11, 14, 9, 0), 'today'),
        at(new Date(2026, 11, 13, 22, 0), 'yesterday'),
        at(new Date(2026, 11, 10, 9, 0), 'week'),
        at(new Date(2026, 11, 2, 9, 0), 'month'),
        at(new Date(2026, 9, 5, 9, 0), 'october'),
      ],
      now
    )
    expect(
      groups.map(([label, rows]) => [label, rows.map((r) => r.id)])
    ).toEqual([
      ['Today', ['today']],
      ['Yesterday', ['yesterday']],
      ['Earlier this week', ['week']],
      ['This month', ['month']],
      ['October 2026', ['october']],
    ])
  })
})

describe('relativeTime', () => {
  const NOW = Date.parse('2026-12-13T12:00:00Z')
  test('steps from seconds to days', () => {
    expect(relativeTime(NOW - 30_000, NOW)).toBe('just now')
    expect(relativeTime(NOW - 5 * 60_000, NOW)).toBe('5m ago')
    expect(relativeTime(NOW - 3 * 3_600_000, NOW)).toBe('3h ago')
    expect(relativeTime(NOW - 2 * 86_400_000, NOW)).toBe('2d ago')
  })
  test('gives the day and month after a week, without the year', () => {
    expect(relativeTime(new Date(2026, 8, 26, 12).getTime(), NOW)).toMatch(
      /^26 Sept?$/
    )
    expect(relativeTime(new Date(2025, 5, 3, 9).getTime(), NOW)).toBe('3 Jun')
  })
})

describe('turns this webview did not start', () => {
  test('adoptTurn adds one streaming bubble per turn', () => {
    const c = conv()
    expect(adoptTurn(c, 't1')).toBe(true)
    expect(adoptTurn(c, 't1')).toBe(false)
    expect(c.turns).toHaveLength(1)
    expect(c.turns[0]).toMatchObject({
      role: 'assistant',
      turnId: 't1',
      streaming: true,
    })
    expect(c.streaming).toBe(true)
    expect(c.activeTurnId).toBe('t1')
  })

  test('user-message renders prompts from elsewhere, before their reply', () => {
    const c = conv()
    adoptTurn(c, 't1')
    applyCloudEvent(c, {
      type: 'user-message',
      turnId: 't1',
      text: 'Check clause 4',
      attachments: [
        { name: 'memo.pdf', contentType: 'application/pdf', size: 3 },
      ],
    })
    expect(c.turns.map((t) => t.role)).toEqual(['user', 'assistant'])
    expect(c.turns[0]).toMatchObject({
      content: 'Check clause 4',
      cloudTurnId: 't1',
      chips: [{ kind: 'pdf', name: 'memo.pdf' }],
    })
    // Its own prompts (and repeats) aren't duplicated; an inject into
    // the same turn is appended.
    applyCloudEvent(c, {
      type: 'user-message',
      turnId: 't1',
      text: 'Check clause 4',
      attachments: [],
    })
    applyCloudEvent(c, {
      type: 'user-message',
      turnId: 't1',
      text: 'and clause 5',
      attachments: [],
    })
    expect(c.turns.map((t) => t.content)).toEqual([
      'Check clause 4',
      '',
      'and clause 5',
    ])
    // The list is keyed on the id.
    expect(new Set(c.turns.map((t) => t.id)).size).toBe(c.turns.length)
  })

  test('a replayed turn with two prompts gives each its own id', () => {
    const c = conv()
    for (const text of ['Check clause 4', 'and clause 5', 'and clause 6']) {
      applyCloudEvent(c, {
        type: 'user-message',
        turnId: 't1',
        text,
        attachments: [],
      })
    }
    expect(c.turns.map((t) => [t.id, t.content])).toEqual([
      ['user:t1', 'Check clause 4'],
      ['user:t1:1', 'and clause 5'],
      ['user:t1:2', 'and clause 6'],
    ])
  })

  test('ask-user returns the question', () => {
    expect(
      applyCloudEvent(conv(), {
        type: 'ask-user',
        conversationId: 'c',
        turnId: 't1',
        callId: 'call-2',
        question: 'Which?',
        choices: ['a', 'b'],
      })
    ).toEqual({
      question: { callId: 'call-2', question: 'Which?', choices: ['a', 'b'] },
    })
  })

  test('session state; auth and merge conflicts leave the conversation be', () => {
    const c = conv()
    const before = JSON.stringify(c)
    expect(
      applyCloudEvent(c, { type: 'auth-required', reason: 'chain_expired' })
    ).toEqual({})
    expect(
      applyCloudEvent(c, { type: 'local-merge-conflict', files: ['a.l4'] })
    ).toEqual({})
    expect(JSON.stringify(c)).toBe(before)
    applyCloudEvent(c, { type: 'session-state', state: 'running' })
    expect(c.cloud!.state).toBe('running')
  })
})

describe('rollback offers', () => {
  function withTurns(): CloudConversation {
    const c = conv()
    for (const id of ['t1', 't2']) {
      applyCloudEvent(c, {
        type: 'user-message',
        turnId: id,
        text: id,
        attachments: [],
      })
      adoptTurn(c, id)
      c.turns[c.turns.length - 1]!.streaming = false
      applyCloudEvent(c, {
        type: 'git-committed',
        turnId: id,
        sha: SHA,
        parent: PARENT,
      })
    }
    return c
  }

  test('latest turn: Roll back; earlier: Restore to before this turn', () => {
    const c = withTurns()
    expect(rollbackOffer(c, 3)).toEqual({
      turnId: 't2',
      label: 'Roll back',
      undoesLaterTurns: false,
      undoesLocalSync: false,
    })
    expect(rollbackOffer(c, 1)).toEqual({
      turnId: 't1',
      label: 'Restore to before this turn',
      undoesLaterTurns: true,
      undoesLocalSync: false,
    })
    // A new prompt turns "Roll back" into "Restore …".
    c.turns.push({ id: 'u3', role: 'user', content: 'next' })
    expect(rollbackOffer(c, 3)?.label).toBe('Restore to before this turn')
  })

  test('turns without changes, streaming or rolled back offer nothing', () => {
    const c = withTurns()
    c.turns[3]!.streaming = true
    expect(rollbackOffer(c, 3)).toBeNull()
    expect(rollbackOffer(c, 0)).toBeNull()
    applyCloudEvent(c, { type: 'rolled-back', turnId: 't1', sha: SHA })
    expect(c.turns[1]!.rolledBack).toBe(true)
    expect(c.turns[3]!.rolledBack).toBe(true)
    expect(rollbackOffer(c, 1)).toBeNull()
  })

  test('warns when synced local changes would be undone', () => {
    const c = withTurns()
    applyCloudEvent(c, { type: 'local-merged', sha: SHA })
    expect(rollbackOffer(c, 1)?.undoesLocalSync).toBe(true)
    expect(rollbackOffer(c, 3)?.undoesLocalSync).toBe(true)
  })
})

describe('files added mid-session', () => {
  test('files-added shows under the latest prompt and ends the progress', () => {
    const c = conv()
    c.cloud!.progress = 'adding-files'
    c.cloud!.addingFiles = 2
    applyCloudEvent(c, {
      type: 'user-message',
      turnId: 't1',
      text: 'a',
      attachments: [],
    })
    applyCloudEvent(c, {
      type: 'user-message',
      turnId: 't2',
      text: 'b',
      attachments: [],
    })
    applyCloudEvent(c, {
      type: 'files-added',
      batchId: '01K6B8Z6X9Q4M2N7P3R5T8B000',
      files: [{ path: 'data/a.l4' }, { path: 'data/b/c.md' }],
    })
    expect(c.turns[0]!.filesAdded).toBeUndefined()
    expect(c.turns[1]!.filesAdded).toEqual(['data/a.l4', 'data/b/c.md'])
    expect(c.cloud!.progress).toBeNull()
  })
})

describe('Clone / Sync gating', () => {
  test('only after a git-committed event', () => {
    const c = conv()
    expect(canCloneOrSync(c.cloud)).toBe(false)
    applyCloudEvent(c, { type: 'session-state', state: 'running' })
    expect(canCloneOrSync(c.cloud)).toBe(false)
    applyCloudEvent(c, {
      type: 'git-committed',
      turnId: 't1',
      sha: SHA,
      parent: PARENT,
    })
    expect(canCloneOrSync(c.cloud)).toBe(true)
    expect(canCloneOrSync(newCloudInfo(''))).toBe(false)
  })
})
