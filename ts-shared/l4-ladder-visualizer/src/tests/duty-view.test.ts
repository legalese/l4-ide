/** The Duty tree tab without a tree: the server's sentence is what the reader sees. */
import { render } from 'svelte/server'
import { describe, expect, it } from 'vitest'
import type { DutyTree } from 'jl4-client-rpc'
import DutyView from '../lib/duties/duty-view.svelte'

const why =
  'The duty tree does not show this contract yet: it uses EVERY (line 12) and UNTIL (line 20).'
const tree: DutyTree = {
  rule: 'the lease',
  title: 'the lease MEANS',
  line: 3,
  file: null,
  clock: { kind: 'number', zone: null },
  root: { id: 0, kind: 'fulfilled' },
  traces: [],
  run: null,
}

/** What the tab has: the words of its note, and whether there is a tree. */
const tab = (tree: DutyTree | null, why?: string) => {
  const { body } = render(DutyView, {
    props: { uri: 'file:///lease.l4', file: 'lease.l4', tree, why },
  })
  const note = /<p class="[^"]*not-drawn[^"]*"[^>]*>(.*?)<\/p>/s.exec(body)?.[1]
  return {
    note: note
      ?.replace(/<!--.*?-->/g, '')
      .replace(/<[^>]*>/g, '')
      .trim(),
    drawn: body.includes('duty-pane'),
  }
}

describe('the Duty tree tab', () => {
  it('shows the sentence of the server as it is, in the place of the tree', () => {
    expect(tab(null, why)).toEqual({ note: why, drawn: false })
  })
  it('says over a tree that it is from before an edit, and why', () => {
    expect(tab(tree, 'the file no longer has this rule')).toEqual({
      note: 'Drawn before the last edit: the file no longer has this rule',
      drawn: true,
    })
  })
  it('says nothing over a tree that is up to date', () => {
    expect(tab(tree)).toEqual({ note: undefined, drawn: true })
  })
})
