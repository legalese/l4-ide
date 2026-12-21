/** The ontology's layout, on what `l4 ontology` prints for the examples in
 *  jl4/examples/ontology (its golden files). */
import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import type { Ontology } from 'jl4-client-rpc'
import {
  clauseEdge,
  layoutOntology,
  typeText,
  type Card,
  type OntologyMeasure,
  type OntologyScene,
} from '../lib/ontology/ontology-layout.js'

const golden = (name: string): Ontology =>
  JSON.parse(
    readFileSync(
      new URL(
        `../../../../jl4/examples/ontology/tests/${name}.ontology.golden`,
        import.meta.url
      ),
      'utf8'
    )
  ) as Ontology

/** Monospaced: 7px a character, 6px in the small faces. */
const mono: OntologyMeasure = (t, f) =>
  t.length * (f === 'small' || f === 'pill' || f === 'badge' ? 6 : 7)

const lay = (name: string, libraries = false) =>
  layoutOntology({ ontology: golden(name), measure: mono, libraries })

const card = (s: OntologyScene, title: string): Card => {
  const c = s.cards.find((c) => c.title === title)
  if (!c) throw new Error(`no card ${title}`)
  return c
}

const overlap = (a: Card, b: Card) =>
  a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h

describe('ontology layout', () => {
  it('starts at the top-left corner, the actors first', () => {
    const s = lay('escrow')
    const frame = s.frames.find((f) => f.kind === 'actors')!
    expect(frame.title).toBe('Escrow Party')
    expect([frame.x, frame.y]).toEqual([32, 32])
    expect(frame.badge).toBe('actors · 3')
    const actors = s.cards.filter((c) => c.kind === 'actor')
    expect(actors.map((c) => c.title)).toEqual([
      'the buyer',
      'the seller',
      'the escrow agent',
    ])
    for (const a of actors) {
      expect(a.x).toBeGreaterThanOrEqual(frame.x)
      expect(a.x + a.w).toBeLessThanOrEqual(frame.x + frame.w)
      expect(a.y + a.h).toBeLessThanOrEqual(frame.y + frame.h)
    }
  })

  it('puts a type right of what names it, and an imported file last', () => {
    const s = lay('escrow')
    const frame = s.frames.find((f) => f.kind === 'actors')!
    const events = card(s, 'Escrow Action')
    const money = card(s, 'Money')
    expect(events.badge).toBe('events')
    expect(events.x).toBeGreaterThan(frame.x + frame.w)
    const imported = s.frames.find((f) => f.kind === 'import')!
    expect(imported.title).toBe('money.l4')
    expect(money.x).toBeGreaterThan(events.x + events.w)
    expect(money.x).toBeGreaterThanOrEqual(imported.x)
  })

  it('draws an edge from a row that names a type to that type', () => {
    const s = lay('escrow')
    const money = s.cards.find((c) => c.title === 'Money')!
    const fromAmount = s.edges.filter((e) => e.to.card === money.id)
    expect(fromAmount.length).toBe(1)
    const from = s.cards.find((c) => c.id === fromAmount[0]!.from.card)!
    expect(from.title).toBe('Escrow Action')
    // and from the actor frame to the event type its clauses use
    const frame = s.frames.find((f) => f.kind === 'actors')!
    expect(
      s.edges.some(
        (e) =>
          e.fromFrame === frame.id && e.to.card === card(s, 'Escrow Action').id
      )
    ).toBe(true)
  })

  it('lists each actor’s clauses, one row for each modal and event', () => {
    const s = lay('escrow')
    const agent = card(s, 'the escrow agent')
    const clauses = agent.rows.filter((r) => r.kind === 'clause')
    expect(clauses.map((r) => (r.kind === 'clause' ? r.name : ''))).toEqual([
      'release funds to seller',
      'return funds to buyer',
    ])
    expect(
      clauses.every((r) => r.kind === 'clause' && r.modal === 'MUST')
    ).toBe(true)
  })

  it('folds the clauses of one event into one row, and fades an actor with none', () => {
    const s = lay('loan')
    const borrower = card(s, 'the borrower party')
    const pay = borrower.rows.find((r) => r.kind === 'clause')
    expect(pay?.kind === 'clause' && pay.clauses.length).toBe(3)
    expect(borrower.rows[0]!.kind).toBe('has')
    const lender = card(s, 'the lender party')
    expect(lender.muted).toBe(true)
    expect(lender.rows.at(-1)!.kind).toBe('note')
  })

  it('draws a selected clause’s edge to its event’s row', () => {
    const s = lay('escrow')
    const agent = card(s, 'the escrow agent')
    const row = agent.rows.find(
      (r) => r.kind === 'clause' && r.name === 'return funds to buyer'
    )!
    const e = clauseEdge(s, agent.id, row.key)!
    const events = card(s, 'Escrow Action')
    expect(e.to.card).toBe(events.id)
    const target = events.rows.find((r) => r.key === e.to.row)!
    expect(target.kind === 'case' && target.name).toBe('return funds to buyer')
    expect(e.tip.x).toBe(events.x - 1)
    expect(e.tip.y).toBe(events.y + target.y)
  })

  it('shows the libraries only when asked', () => {
    const off = lay('kinds')
    expect(off.frames.some((f) => f.kind === 'library')).toBe(false)
    expect(off.cards.some((c) => c.title === 'PAIR')).toBe(false)
    const on = lay('kinds', true)
    const lib = on.frames.find((f) => f.kind === 'library')!
    expect(lib.title).toBe('prelude')
    expect(on.cards.some((c) => c.title === 'PAIR')).toBe(true)
    expect(on.width).toBeGreaterThan(off.width)
  })

  it('keeps a record of parties in its frame, and draws no edge to itself', () => {
    const s = lay('kinds')
    const frame = s.frames.find((f) => f.kind === 'actors')!
    expect(frame.title).toBe('Tenant')
    const own = s.cards.find((c) => c.id === `${frame.id}.type`)!
    expect(
      own.rows.map((r) => (r.kind === 'field' ? typeText(r.type) : ''))
    ).toContain('MAYBE OF Tenant')
    expect(
      s.edges.some((e) => e.from.card === own.id && e.to.card === frame.id)
    ).toBe(false)
    expect(card(s, 'Box').params).toEqual(['a'])
    const age = card(s, 'Age')
    expect(age.rows[0]!.kind === 'synonym' && typeText(age.rows[0]!.type)).toBe(
      'NUMBER'
    )
  })

  it('collapses a card to its heading, with its rows counted', () => {
    const open = lay('loan')
    const terms = card(open, 'Loan Terms')
    expect(terms.summary).toBe('5 fields')
    expect(card(open, 'Borrower').summary).toBe('2 cases')
    expect(card(open, 'Loan Action').summary).toBe('1 event')
    expect(card(open, 'the borrower party').summary).toBe('1 field · 3 clauses')
    expect(card(open, 'the lender party').summary).toBe('1 field')

    const shut = layoutOntology({
      ontology: golden('loan'),
      measure: mono,
      libraries: false,
      collapsed: new Set([terms.key]),
    })
    const folded = card(shut, 'Loan Terms')
    expect(folded.collapsed).toBe(true)
    expect(folded.h).toBe(33)
    expect(folded.w).toBe(terms.w)
    // Its edge to Penalty Terms leaves from its heading, once.
    const out = shut.edges.filter((e) => e.from.card === folded.id)
    expect(out.map((e) => e.to.card)).toEqual(
      out.map((e) => e.to.card).filter((t, i, a) => a.indexOf(t) === i)
    )
    expect(out.length).toBeGreaterThan(0)
    for (const e of out) {
      expect(e.from.row).toBe('')
      expect(
        e.d.startsWith(`M ${folded.x + folded.w} ${folded.y + folded.headerY} `)
      ).toBe(true)
    }
    // Every other card keeps its place or moves up.
    for (const c of shut.cards) {
      const was = open.cards.find((o) => o.id === c.id)!
      expect(c.x).toBe(was.x)
      expect(c.y).toBeLessThanOrEqual(was.y)
    }
  })

  it('leaves the imported files out when asked', () => {
    const on = lay('escrow')
    const off = layoutOntology({
      ontology: golden('escrow'),
      measure: mono,
      libraries: false,
      imports: false,
    })
    expect(on.frames.some((f) => f.kind === 'import')).toBe(true)
    expect(off.frames.some((f) => f.kind === 'import')).toBe(false)
    expect(off.cards.some((c) => c.title === 'Money')).toBe(false)
    expect(off.width).toBeLessThan(on.width)
  })

  it('never puts one card on another', () => {
    for (const name of ['escrow', 'loan', 'kinds', 'money'])
      for (const [libraries, fold] of [
        [false, false],
        [true, false],
        [true, true],
      ]) {
        const keys = new Set(lay(name, libraries).cards.map((c) => c.key))
        const s = layoutOntology({
          ontology: golden(name),
          measure: mono,
          libraries,
          collapsed: fold ? keys : new Set(),
        })
        for (const [i, a] of s.cards.entries())
          for (const b of s.cards.slice(i + 1))
            expect(overlap(a, b), `${name}: ${a.title} / ${b.title}`).toBe(
              false
            )
        for (const c of s.cards) {
          expect(c.x + c.w).toBeLessThanOrEqual(s.width)
          expect(c.y + c.h).toBeLessThanOrEqual(s.height)
        }
      }
  })
})
