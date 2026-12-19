import type { Block, Draft } from './draft.js'
import { normText } from './wml.js'

/** About how much text one `docx__read` call returns. */
export const PAGE_CHARS = 30_000

/** A paragraph as the model reads it: its id, the number Word shows on
 *  it, and its text on one line. */
export function blockLine(b: Block): string {
  const text = oneLine(b.text)
  const number = b.label && !b.typed ? `${b.label} ` : ''
  return `[${b.id}] ${number}${text}`
}

function oneLine(s: string): string {
  return s.replace(/[\s\u00a0]+/g, ' ').trim()
}

function count(n: number, one: string): string {
  return `${n} ${one}${n === 1 ? '' : 's'}`
}

function summaryLine(name: string, d: Draft): string {
  const parts = [count(d.blocks.length, 'paragraph')]
  if (d.notes.length > 0) parts.push(count(d.notes.length, 'note'))
  if (d.comments.length > 0) parts.push(count(d.comments.length, 'comment'))
  if (d.changes > 0) parts.push(count(d.changes, 'tracked change'))
  return `${name}: ${parts.join(', ')}.`
}

export function readText(
  name: string,
  d: Draft,
  from: number,
  search: string | undefined
): string {
  const needle = search ? normText(search).toLowerCase() : null
  const pool = needle
    ? d.blocks.filter((b) => normText(b.text).toLowerCase().includes(needle))
    : d.blocks
  const start = needle ? 0 : Math.max(0, from - 1)
  const lines: string[] = []
  let size = 0
  let i = start
  for (; i < pool.length; i++) {
    const line = blockLine(pool[i]!)
    if (size > 0 && size + line.length > PAGE_CHARS) break
    lines.push(line)
    size += line.length + 1
  }
  const head = summaryLine(name, d)
  if (needle) {
    const shown = i < pool.length ? `; the first ${lines.length} shown` : ''
    return [
      head,
      `${count(pool.length, 'paragraph')} ${pool.length === 1 ? 'contains' : 'contain'} “${search}”${shown}:`,
      ...lines,
    ].join('\n')
  }
  if (lines.length === 0) return `${head}\nNo paragraphs from ${from} on.`
  const first = pool[start]!.n
  const last = pool[i - 1]!.n
  const out = [
    head,
    `Paragraphs ${first}–${last}, as [id] number text (numbers as Word shows them; tracked changes accepted; [^n] marks a note):`,
    ...lines,
  ]
  if (i < pool.length) out.push(`More: docx__read with from ${last + 1}.`)
  return out.join('\n')
}

export function readNotes(name: string, d: Draft, from: number): string {
  if (d.notes.length === 0) return `${name} has no footnotes or endnotes.`
  const start = Math.max(0, from - 1)
  const lines: string[] = []
  let size = 0
  let i = start
  for (; i < d.notes.length; i++) {
    const f = d.notes[i]!
    const line = `${f.mark} ${f.text}`
    if (size > 0 && size + line.length > PAGE_CHARS) break
    lines.push(line)
    size += line.length + 1
  }
  const out = [
    `${name}: notes, read only (the mark shows where the text refers to each):`,
    ...lines,
  ]
  if (i < d.notes.length) {
    out.push(`More: docx__read footnotes with from ${i + 1}.`)
  }
  return out.join('\n')
}

export function readComments(name: string, d: Draft): string {
  if (d.comments.length === 0) return `${name} has no comments.`
  const where = (blockId: string | undefined) => {
    const b = blockId ? d.byId.get(blockId) : undefined
    if (!b) return ''
    return b.clause
      ? ` on paragraph ${b.id} (${b.clause})`
      : ` on paragraph ${b.id}`
  }
  const out = [`Comments in ${name}, as [id]:`]
  for (const c of d.comments) {
    const quote = c.quote ? `, on “${oneLine(c.quote).slice(0, 120)}”` : ''
    const done = c.resolved ? ' (resolved)' : ''
    out.push(
      `[${c.id}] ${c.author}${where(c.blockId)}${quote}${done}: ${oneLine(c.text)}`
    )
    for (const r of c.replies ?? []) {
      out.push(`  [${r.id}] ${r.author}: ${oneLine(r.text)}`)
    }
  }
  return out.join('\n')
}
