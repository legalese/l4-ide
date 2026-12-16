import type { Block, Draft } from './draft.js'
import { FolioDoc } from './folio.js'
import {
  mainDocumentPart,
  readParts,
  sameBytes,
  stripFolioMarkup,
  writeParts,
  type Parts,
} from './package.js'
import { findQuote } from './quote.js'

/** One finding of the review, as the model sends it. */
export interface Item {
  /** Its number in the call, from 1: how results name it. */
  id: string
  /** The paragraph's id from `docx__read`. */
  paragraph: string
  /** The exact words the finding is about. */
  quote?: string
  /** The commentary: becomes the Word comment; '' for none. */
  comment: string
  /** New wording for the quoted words: a tracked change. */
  replace?: string
  /** New paragraphs (one per line) after this one: a tracked insertion. */
  insertAfter?: string
}

/** A reply to a comment already in the file, or its resolution. */
export interface CommentAction {
  id: string
  reply?: string
  resolved?: boolean
}

export interface Placement {
  item: Item
  block: Block
  kind: 'change' | 'comment'
  /** The words as they are in the paragraph, for a replacement or a
   *  comment on part of it. */
  find?: string
  /** The paragraph's text once every change to it is accepted. */
  after: string
  commentId?: string
  /** Numbers typed at the start of inserted paragraphs and left out,
   *  because Word numbers those paragraphs itself. */
  numbersLeftOut?: string[]
}

export interface Unplaced {
  item: Item
  block?: Block
  reason: string
}

export interface Written {
  docx: Uint8Array
  placed: Placement[]
  unplaced: Unplaced[]
  /** Replies or resolutions that could not be written. */
  commentProblems: string[]
  /** Paragraphs whose comments got a reply (they change in the XML). */
  repliedBlocks: string[]
}

/** Operations per `suggest_changes` call (folio's limit). */
const OPS_PER_CALL = 50
/** Rebuilds after folio refuses an operation the plan let through. */
const MAX_PASSES = 3

/**
 * Write the review into a copy of the draft: every item, applied to the
 * original, and the replies to its own comments. An item folio can't
 * place is left out and reported; the copy is then rebuilt without it,
 * so what is written is exactly the plan.
 */
export async function writeReview(
  draft: Draft,
  items: Item[],
  actions: CommentAction[]
): Promise<Written> {
  const refused = new Map<string, string>()
  for (let pass = 1; ; pass++) {
    const planned = plan(draft, items, refused)
    const doc = await FolioDoc.open(draft.prepared)
    const result = applyOps(doc, planned.placed)
    if (result.skipped.size > 0 && pass < MAX_PASSES) {
      for (const [id, reason] of result.skipped) refused.set(id, reason)
      continue
    }
    for (const [id, reason] of result.skipped) {
      const p = planned.placed.find((x) => x.item.id === id)
      if (p) planned.unplaced.push({ item: p.item, block: p.block, reason })
    }
    const placed = planned.placed.filter((p) => !result.skipped.has(p.item.id))
    for (const p of placed) p.commentId = result.commentIds.get(p.item.id)
    const commentProblems: string[] = []
    const repliedBlocks: string[] = []
    for (const a of actions) {
      const c = draft.comments.find((x) => x.id === a.id)
      if (!c) {
        commentProblems.push(`there is no comment ${a.id} in the file`)
        continue
      }
      if (a.reply !== undefined && c.blockId) repliedBlocks.push(c.blockId)
      writeAction(doc, a, commentProblems)
    }
    const saved = await doc.save()
    return {
      docx: finishPackage(readParts(draft.original), saved),
      placed,
      unplaced: planned.unplaced,
      commentProblems,
      repliedBlocks,
    }
  }
}

interface Plan {
  placed: Placement[]
  unplaced: Unplaced[]
}

/** Check each item against the paragraph it names, as earlier items in
 *  the same paragraph leave it. */
function plan(draft: Draft, items: Item[], refused: Map<string, string>): Plan {
  const placed: Placement[] = []
  const unplaced: Unplaced[] = []
  const current = new Map<string, string>()
  for (const item of items) {
    const block = draft.byId.get(item.paragraph)
    if (!block) {
      unplaced.push({
        item,
        reason: `there is no paragraph ${item.paragraph} in the draft`,
      })
      continue
    }
    const prior = refused.get(item.id)
    if (prior !== undefined) {
      unplaced.push({ item, block, reason: prior })
      continue
    }
    const text = current.get(block.id) ?? block.text
    if (item.insertAfter !== undefined) {
      if (lines(item.insertAfter).length === 0) {
        unplaced.push({ item, block, reason: 'insertAfter has no text' })
        continue
      }
      const { text: inserted, leftOut } = withoutTypedNumbers(
        item.insertAfter,
        block
      )
      placed.push({
        item: { ...item, insertAfter: inserted },
        block,
        kind: 'change',
        after: text,
        ...(leftOut.length > 0 ? { numbersLeftOut: leftOut } : {}),
      })
      continue
    }
    let find: string | undefined
    if (item.quote !== undefined && item.quote !== '') {
      const m = findQuote(text, item.quote)
      if (!m.ok) {
        unplaced.push({
          item,
          block,
          reason:
            m.reason === 'ambiguous'
              ? `the quoted words appear ${m.count} times in paragraph ${block.id}; quote more of them`
              : `the quoted words are not in paragraph ${block.id}`,
        })
        continue
      }
      find = m.text
    }
    if (item.replace !== undefined) {
      if (find === undefined) {
        unplaced.push({ item, block, reason: 'a replacement needs a quote' })
        continue
      }
      if (item.replace === find) {
        unplaced.push({
          item,
          block,
          reason: 'the replacement is the same as the quoted words',
        })
        continue
      }
      const at = text.indexOf(find)
      const after =
        text.slice(0, at) + item.replace + text.slice(at + find.length)
      current.set(block.id, after)
      placed.push({ item, block, kind: 'change', find, after })
      continue
    }
    placed.push({ item, block, kind: 'comment', find, after: text })
  }
  // A paragraph's final text is what later checks compare against.
  for (const p of placed) p.after = current.get(p.block.id) ?? p.after
  return { placed, unplaced }
}

function lines(text: string): string[] {
  return text.split(/\r?\n/).filter((l) => l.trim() !== '')
}

/**
 * Paragraphs inserted after one Word numbers are numbered by Word too,
 * so a number typed at the start of one would show twice ("(c) (c)").
 * Leave out such a number: one shaped like the paragraph's own.
 */
export function withoutTypedNumbers(
  text: string,
  block: Pick<Block, 'label' | 'typed'>
): { text: string; leftOut: string[] } {
  const shape =
    block.label !== null && !block.typed ? numberShape(block.label) : null
  if (!shape) return { text, leftOut: [] }
  const leftOut: string[] = []
  const out = lines(text).map((line) => {
    const m = shape.exec(line.trimStart())
    const rest = m ? line.trimStart().slice(m[0].length).trimStart() : ''
    if (!m || rest === '') return line
    leftOut.push(m[0])
    return rest
  })
  return { text: out.join('\n'), leftOut }
}

/** A pattern for numbers shaped like `label`: its digits and counting
 *  letters (`b`, `bb`, roman numerals) stand for any, the rest is
 *  literal. Null when the label has no counter. */
function numberShape(label: string): RegExp | null {
  let counters = 0
  const src = (label.match(/\d+|[A-Za-z]+|\s+|[^\dA-Za-z\s]+/g) ?? []).map(
    (t) => {
      if (/^\d+$/.test(t)) {
        counters++
        return '\\d+'
      }
      if (/^\s+$/.test(t)) return '\\s+'
      if (/^([A-Za-z])\1*$|^[ivxlcdm]+$|^[IVXLCDM]+$/.test(t)) {
        counters++
        return t === t.toLowerCase() ? '[a-z]{1,6}' : '[A-Z]{1,6}'
      }
      return t.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
    }
  )
  return counters > 0 ? new RegExp(`^${src.join('')}(?=\\s)`) : null
}

interface Applied {
  skipped: Map<string, string>
  commentIds: Map<string, string>
}

function applyOps(doc: FolioDoc, placed: Placement[]): Applied {
  const ops = placed.map(toOp)
  // Insertions after the same paragraph go in reverse, each right after
  // it, so they read in the order the items came.
  const order = ops.map((_, i) => i)
  const anchorsSeen = new Map<string, number[]>()
  placed.forEach((p, i) => {
    if (p.item.insertAfter === undefined) return
    const list = anchorsSeen.get(p.block.id) ?? []
    list.push(i)
    anchorsSeen.set(p.block.id, list)
  })
  for (const list of anchorsSeen.values()) {
    const reversed = [...list].reverse()
    list.forEach((slot, k) => (order[slot] = reversed[k]!))
  }
  const ordered = order.map((i) => ops[i]!)

  const skipped = new Map<string, string>()
  const commentIds = new Map<string, string>()
  const record = (res: OpsResult, idFor: (operationId: string) => string) => {
    for (const s of res.skipped ?? []) skipped.set(idFor(s.id), s.reason)
    for (const r of res.receipts ?? []) {
      const c = r.affected?.find((a) => a.type === 'comment')
      if (c?.commentId !== undefined) {
        commentIds.set(idFor(r.operationId), String(c.commentId))
      }
    }
  }
  // Every item goes to `suggest_changes`, in batches and in the items'
  // order. A comment alone is a `commentOnBlock` there: one
  // `add_comment` call each costs seconds in a long document. A batch
  // is read before any of it applies, so a comment on a paragraph the
  // batch already changes starts the next batch, and quotes the
  // paragraph as those changes left it.
  let batch: Record<string, unknown>[] = []
  let touched = new Set<unknown>()
  const flush = () => {
    if (batch.length === 0) return
    const res = doc.call('suggest_changes', { operations: batch }) as OpsResult
    record(res, (id) => id)
    batch = []
    touched = new Set()
  }
  for (const op of ordered) {
    if (
      batch.length === OPS_PER_CALL ||
      (op.type === 'commentOnBlock' && touched.has(op.blockId))
    ) {
      flush()
    }
    batch.push(op)
    // A comment leaves the text as it is.
    if (op.type !== 'commentOnBlock') touched.add(op.blockId)
  }
  flush()
  return { skipped, commentIds }
}

interface OpsResult {
  skipped?: Array<{ id: string; reason: string }>
  receipts?: Array<{
    operationId: string
    affected?: Array<{ type: string; commentId?: number | string }>
  }>
}

function toOp(p: Placement): Record<string, unknown> {
  const { item, block } = p
  // A change may come without a comment.
  const comment = item.comment !== '' ? { comment: { text: item.comment } } : {}
  if (item.insertAfter !== undefined) {
    return {
      id: item.id,
      type: 'insertAfterBlock',
      blockId: block.id,
      text: lines(item.insertAfter).join('\n'),
      inheritFormatting: true,
      formattingScope: 'allParagraphs',
      ...comment,
    }
  }
  if (p.kind === 'change') {
    return {
      id: item.id,
      type: 'replaceInBlock',
      blockId: block.id,
      find: p.find,
      replace: item.replace,
      ...comment,
    }
  }
  return {
    id: item.id,
    type: 'commentOnBlock',
    blockId: block.id,
    ...(p.find !== undefined ? { quote: p.find } : {}),
    comment: { text: item.comment },
  }
}

function writeAction(
  doc: FolioDoc,
  a: CommentAction,
  problems: string[]
): void {
  try {
    if (a.reply !== undefined) {
      doc.call('reply_comment', { commentId: a.id, text: a.reply })
    }
    if (a.resolved) doc.call('resolve_comment', { commentId: a.id })
  } catch (err) {
    problems.push(`comment ${a.id}: ${(err as Error).message}`)
  }
}

/** Parts a review may change, besides the main document and its
 *  relationships. */
const REVIEW_PARTS = [
  '[Content_Types].xml',
  'docProps/core.xml',
  'word/comments.xml',
  'word/commentsExtended.xml',
  'word/commentsIds.xml',
  'word/commentsExtensible.xml',
  'word/people.xml',
]

export function reviewParts(original: Parts): Set<string> {
  const main = mainDocumentPart(original)
  const slash = main.lastIndexOf('/')
  const rels = `${main.slice(0, slash + 1)}_rels/${main.slice(slash + 1)}.rels`
  return new Set([...REVIEW_PARTS, main, rels])
}

/**
 * The saved package as we write it: folio's own markup taken out of the
 * parts a review changes, and every other part exactly as in the original
 * (folio drops an attached template's link, and the parts re-encoded for
 * it go back to their own encoding).
 */
export function finishPackage(original: Parts, saved: Uint8Array): Uint8Array {
  const out = readParts(saved)
  const mayChange = reviewParts(original)
  const decoder = new TextDecoder()
  const encoder = new TextEncoder()
  for (const [name, data] of out) {
    if (mayChange.has(name)) {
      if (/\.(xml|rels)$/.test(name)) {
        const xml = decoder.decode(data)
        const clean = stripFolioMarkup(xml)
        if (clean !== xml) out.set(name, encoder.encode(clean))
      }
      continue
    }
    const before = original.get(name)
    if (before && !sameBytes(before, data)) out.set(name, before)
  }
  for (const [name, data] of original) {
    if (!out.has(name)) out.set(name, data)
  }
  return writeParts(out)
}
