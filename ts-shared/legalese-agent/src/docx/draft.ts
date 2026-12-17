import { alignByText } from './align.js'
import { readDocx, type DocxNote } from './docx-text.js'
import { FolioDoc, type FolioComment } from './folio.js'
import { sha256 } from './hash.js'
import { utf8Parts } from './encoding.js'
import { DocxError, ZipPackage } from './zip.js'

export { sha256 }

export interface Block {
  /** folio's block id: the paragraph's `w14:paraId`. */
  id: string
  /** Position in reading order, from 1. */
  n: number
  /** The number Word shows on the paragraph (`2.1`, `(a)`), or one typed
   *  at the start of its text; `null` for none or a bullet. */
  label: string | null
  /** `label` is typed into `text`, not Word's numbering. */
  typed: boolean
  /** Where the paragraph sits: its own number joined to those above it
   *  (`1.2(a)`), or the nearest number before it. */
  clause: string | null
  /** The text with tracked changes accepted; `[^n]` marks a footnote. */
  text: string
}

/** A Word file read for review. */
export interface Draft {
  sha256: string
  /** The file, byte for byte. */
  original: Uint8Array
  /** What folio opens: the file with any XML part that isn't UTF-8
   *  re-encoded, every other part as stored. */
  prepared: Uint8Array
  blocks: Block[]
  byId: Map<string, Block>
  /** Footnotes, then endnotes. */
  notes: DocxNote[]
  comments: FolioComment[]
  /** Tracked changes already in the file. */
  changes: number
}

/**
 * Read a Word file for review: folio's paragraphs (the ids a review
 * names them by, and their text), with the numbers Word shows on them,
 * numbers typed into the text where Word has none, the footnotes and
 * the comments. Throws `DocxError` for a file that isn't one.
 */
export async function readDraft(original: Uint8Array): Promise<Draft> {
  const doc = readDocx(original)
  const zip = new ZipPackage(original)
  const utf8 = utf8Parts(zip)
  const prepared = utf8.size > 0 ? zip.withParts(utf8) : original

  // A file our reader takes but folio refuses gets our kind of reason,
  // not folio's internals.
  let fBlocks, comments, changes
  try {
    const folio = await FolioDoc.open(prepared)
    fBlocks = folio.blocks()
    comments = folio.comments()
    changes = folio.changeCount()
  } catch (err) {
    console.error('docx: folio could not open a file:', err)
    throw new DocxError('it has content the review tools cannot open')
  }

  // Our paragraphs carry Word's numbers; pair them with folio's by text.
  const ours = doc.paragraphs.map((p) => ({
    label: p.label.trim() || null,
    text: acceptedText(p.text),
  }))
  const pairs = alignByText(
    fBlocks.map((b) => b.text),
    ours.map((p) => p.text)
  )
  const blocks: Block[] = fBlocks.map((b, i) => {
    const j = pairs[i]
    const fLabel =
      b.listReference && b.displayLabel && !isBullet(b.displayLabel)
        ? b.displayLabel.trim()
        : null
    // folio's own number only for a paragraph the two lists didn't pair.
    let label = j === undefined ? fLabel : (ours[j]?.label ?? null)
    let typed = false
    if (!label) {
      const t = typedLabel(b.text)
      if (t) {
        label = t
        typed = true
      }
    }
    return {
      id: b.blockId,
      n: i + 1,
      label: label && !isBullet(label) ? label : null,
      typed,
      clause: null,
      text: b.text,
    }
  })
  assignClauses(
    blocks,
    fBlocks.map((b) => b.listReference?.level ?? null)
  )
  return {
    sha256: sha256(original),
    original,
    prepared,
    blocks,
    byId: new Map(blocks.map((b) => [b.id, b])),
    notes: [...doc.footnotes, ...doc.endnotes],
    comments,
    changes,
  }
}

/** Our text with its tracked changes accepted: `[-gone-]` out,
 *  `[+new+]` kept. */
function acceptedText(text: string): string {
  return text
    .replace(/\[-[\s\S]*?-\]/g, '')
    .replace(/\[\+([\s\S]*?)\+\]/g, '$1')
}

export function isBullet(label: string): boolean {
  return !/[0-9A-Za-zÀ-ɏ]/.test(label)
}

/** A clause number typed at the start of a paragraph: `1.`, `2.1`, `3`
 *  before a tab, `(a)`, `(iv)`, `A.`, `IV.`. A bare number before a
 *  space is left alone ("5 June 2014"). */
const TYPED_RE =
  /^\s*(\d+(?:\.\d+)+\.?|\d+\.|\d+(?=\t)|[IVXLC]+\.|[A-Z]\.|\((?:[a-z]{1,2}|[ivxlc]{1,6}|[A-Z]{1,2}|\d{1,3})\))(?=[\s\u00a0]|$)/

export function typedLabel(text: string): string | null {
  const m = TYPED_RE.exec(text)
  return m?.[1] ?? null
}

/**
 * The clause each paragraph belongs to. A numbered paragraph's number is
 * joined to the numbers above it at shallower list levels (`1.2` and
 * `(a)` make `1.2(a)`; `1.3.1` already holds `1.3`); any other paragraph
 * takes the clause before it.
 */
export function assignClauses(
  blocks: Block[],
  levels: Array<number | null>
): void {
  // Word's numbering nests by list level; typed numbers by their style.
  const auto: Array<string | undefined> = []
  const typed: Array<string | undefined> = []
  let current: string | null = null
  blocks.forEach((b, i) => {
    if (b.label) {
      const level = b.typed ? typedLevel(b.label, typed) : (levels[i] ?? null)
      const stack = b.typed ? typed : auto
      if (level === null) {
        stack.length = 0
        stack[0] = b.label
      } else {
        stack.length = level
        stack[level] = b.label
      }
      current = joinLabels(stack)
    }
    b.clause = current
  })
}

/** Nesting of a typed number by its style: a named or lettered heading
 *  (`Section 2`, `A.`), `1.`, `(a)`, `(i)`, `(A)`, `(1)`. */
function typedLevel(label: string, stack: Array<string | undefined>): number {
  if (/^\d/.test(label)) return 1
  const paren = /^\(([^)]+)\)$/.exec(label)?.[1]
  if (paren === undefined) return 0
  if (/^\d+$/.test(paren)) return 5
  if (/^[A-Z]+$/.test(paren)) return 4
  if (/^[ivxlc]+$/.test(paren)) {
    // `(i)` after `(h)` is a letter, not a Roman one.
    const before = /^\(([a-z]+)\)$/.exec(stack[2] ?? '')?.[1]
    const next = before?.length === 1 ? nextLetter(before) : undefined
    if (paren.length === 1 && next === paren) return 2
    return 3
  }
  return 2
}

function nextLetter(c: string): string {
  return String.fromCharCode(c.charCodeAt(0) + 1)
}

function joinLabels(stack: Array<string | undefined>): string {
  let out = ''
  for (const label of stack) {
    if (!label) continue
    const bare = label.replace(/\.$/, '')
    if (!out) out = bare
    else if (bare.startsWith(out)) out = bare
    else if (/^\(/.test(bare)) out += bare
    else if (/^[A-Za-z]{2,}/.test(bare)) out = bare
    else if (/^\d/.test(bare) && /\d$/.test(out)) out = bare
    else out = `${out}.${bare}`
  }
  return out
}
