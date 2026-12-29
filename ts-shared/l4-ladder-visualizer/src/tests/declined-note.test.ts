/** A declined rule: the ladder gives no verdict, and the panel says why in words it shows. */
import { render } from 'svelte/server'
import { describe, expect, it } from 'vitest'
import { LadderModel } from '../lib/model/ladder-model.js'
import DeclinedNote from '../lib/view/declined-note.svelte'
import LadderView from '../lib/view/ladder-view.svelte'
import { lampOf } from '../lib/view/verdict.js'
import { deps, sickLeave } from './fixtures.js'

/** What the query planner says: core's sentence, as the decline carries it. */
const sentence =
  'No query plan for `has served 3 months`: it may refuse to answer, with the reason "YMD: that month has no such day in that year".'

/** The words a reader sees in the markup: what is left when the tags and their attributes
 *  (a hover title among them) are gone. */
const seen = (html: string) =>
  html
    .replace(/<!--.*?-->/g, '')
    .replace(/<[^>]*>/g, '')
    .replaceAll('&lt;', '<')
    .replaceAll('&amp;', '&')

describe('a declined rule', () => {
  it('shows the sentence of the planner as text, with no verdict and no question count', async () => {
    const m = new LadderModel(sickLeave, deps)
    m.setDeclined(sentence)
    await m.recompute()
    expect(m.shownVerdict).toBeUndefined()
    expect(m.questionsLeft).toBeUndefined()
    expect(lampOf(m.shownVerdict, m.questionsLeft, m.declined).label).toBe(
      'no answer'
    )
    const { body } = render(DeclinedNote, {
      props: { sentence: m.declined as string },
    })
    expect(seen(body)).toBe(sentence)
  })

  // The pane itself, rendered on the server: no layout runs there, but the bar and the note
  // do. The note is its own element, so a sentence that is only a hover title does not count.
  it('is shown by the pane, under the bar, and only for a declined rule', () => {
    const noteOf = (m: LadderModel) =>
      /<p class="declined-note[^"]*"[^>]*>(.*?)<\/p>/s.exec(
        render(LadderView, { props: { model: m } }).body
      )?.[1]
    const declined = new LadderModel(sickLeave, deps)
    declined.setDeclined(sentence)
    expect(noteOf(declined)).toBe(sentence)
    expect(noteOf(new LadderModel(sickLeave, deps))).toBeUndefined()
  })
})
