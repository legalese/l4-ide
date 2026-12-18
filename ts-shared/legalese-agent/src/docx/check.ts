import { alignByText } from './align.js'
import { diffLists } from './diff.js'
import type { Draft } from './draft.js'
import { AUTHOR } from './folio.js'
import {
  mainDocumentPart,
  readParts,
  sameBytes,
  type Parts,
} from './package.js'
import {
  authorsIn,
  normText,
  paragraphText,
  topLevelParagraphs,
  viewParagraphs,
  withoutParaIds,
} from './wml.js'
import { reviewParts, type Placement } from './writer.js'

/** Parts a review may add. */
const NEW_PARTS = new Set([
  'word/comments.xml',
  'word/commentsExtended.xml',
  'word/commentsIds.xml',
  'word/commentsExtensible.xml',
  'word/people.xml',
])

/** What the checks need of the original; computed once per draft. */
export interface Baseline {
  parts: Parts
  main: string
  paras: ReturnType<typeof topLevelParagraphs>
  /** Each paragraph's text with all tracked changes rejected. */
  rejected: string[]
  /** … and accepted. */
  accepted: string[]
  /** A paragraph id → its index in `accepted`. */
  acceptedAt: Map<string, number>
  authors: Set<string>
}

const baselines = new WeakMap<Draft, Baseline>()

export function baselineFor(draft: Draft): Baseline {
  let b = baselines.get(draft)
  if (!b) {
    b = makeBaseline(draft)
    baselines.set(draft, b)
  }
  return b
}

function makeBaseline(draft: Draft): Baseline {
  const parts = readParts(draft.original)
  const main = mainDocumentPart(parts)
  const xml = decode(parts.get(main))
  const rejected = viewParagraphs(xml, 'reject')
  const accepted = viewParagraphs(xml, 'accept')
  const pairs = alignByText(
    draft.blocks.map((b) => b.text),
    accepted
  )
  const acceptedAt = new Map<string, number>()
  draft.blocks.forEach((b, i) => {
    const j = pairs[i]
    if (j !== undefined) acceptedAt.set(b.id, j)
  })
  const authors = new Set<string>()
  for (const [name, data] of parts) {
    if (name.endsWith('.xml'))
      for (const a of authorsIn(decode(data))) authors.add(a)
  }
  return {
    parts,
    main,
    paras: topLevelParagraphs(xml),
    rejected,
    accepted,
    acceptedAt,
    authors,
  }
}

function decode(data: Uint8Array | undefined): string {
  return data ? new TextDecoder().decode(data) : ''
}

export interface CheckInput {
  draft: Draft
  docx: Uint8Array
  placed: Placement[]
  /** Paragraphs whose existing comments got a reply. */
  repliedBlocks: string[]
}

/**
 * The checks every reviewed copy passes before it is written. They use
 * none of the writer's code: the package's parts, the paragraphs' XML,
 * and the text of every paragraph with all changes rejected or accepted.
 *
 * - Only the parts a review changes differ from the original; new parts
 *   are comment parts; no folio markup is left in them.
 * - Outside paragraphs the main document is unchanged, and every
 *   paragraph that changed (paragraph ids aside) is one a finding names.
 * - Rejecting every change gives the original's text.
 * - Accepting every change gives the original's text with the findings'
 *   replacements and insertions.
 * - Every author is Legalese AI or was in the draft already.
 *
 * Returns what failed; empty when the copy may be written.
 */
export function checkReview(input: CheckInput): string[] {
  const { draft, docx, placed } = input
  const base = baselineFor(draft)
  const problems: string[] = []
  const out = readParts(docx)
  const mayChange = reviewParts(base.parts)

  for (const [name, data] of out) {
    const before = base.parts.get(name)
    if (!before) {
      if (!NEW_PARTS.has(name)) problems.push(`unexpected new part ${name}`)
    } else if (!mayChange.has(name) && !sameBytes(before, data)) {
      problems.push(`part ${name} changed`)
    }
    if (mayChange.has(name) || NEW_PARTS.has(name)) {
      const xml = decode(data)
      if (
        /urn:stella:folio|<folio:|\sfolio:[\w-]+=|Ignorable="[^"]*\bfolio\b/.test(
          xml
        )
      ) {
        problems.push(`folio markup left in ${name}`)
      }
    }
  }
  for (const name of base.parts.keys()) {
    if (!out.has(name)) problems.push(`part ${name} is missing`)
  }

  const xml = decode(out.get(base.main))
  let paras: ReturnType<typeof topLevelParagraphs>
  try {
    paras = topLevelParagraphs(xml)
  } catch (err) {
    return [...problems, `main document: ${(err as Error).message}`]
  }
  // An inserted paragraph adds a slot next to its neighbour's.
  const slots = (s: string) => s.replace(/(?:<P\/>)+/g, '<P/>')
  if (slots(paras.skeleton) !== slots(base.paras.skeleton)) {
    problems.push('the document changed outside its paragraphs')
  }
  const targeted = new Set<string>()
  for (const p of placed) targeted.add(normText(p.block.text))
  for (const id of input.repliedBlocks) {
    const b = draft.byId.get(id)
    if (b) targeted.add(normText(b.text))
  }
  const hunks = diffLists(
    base.paras.paras.map(withoutParaIds),
    paras.paras.map(withoutParaIds)
  )
  if (hunks === null) {
    problems.push('too many paragraphs changed to check')
  } else {
    for (const h of hunks) {
      for (let i = h.aStart; i < h.aEnd; i++) {
        const text = normText(paragraphText(base.paras.paras[i] ?? ''))
        if (!targeted.has(text)) {
          problems.push(
            `paragraph ${i + 1} changed but no finding names it: “${text.slice(0, 80)}”`
          )
        }
      }
    }
  }

  const rejected = viewParagraphs(xml, 'reject')
  const firstReject = firstDifference(base.rejected, rejected)
  if (firstReject !== null) {
    problems.push(
      `rejecting every change does not give the original: ${firstReject}`
    )
  }
  const expected = expectedAccepted(base, placed, problems)
  if (expected) {
    const accepted = viewParagraphs(xml, 'accept')
    const firstAccept = firstDifference(expected, accepted)
    if (firstAccept !== null) {
      problems.push(
        `accepting every change does not give the expected text: ${firstAccept}`
      )
    }
  }

  for (const [name, data] of out) {
    if (!mayChange.has(name) && !NEW_PARTS.has(name)) continue
    for (const a of authorsIn(decode(data))) {
      if (a !== AUTHOR && !base.authors.has(a)) {
        problems.push(`unexpected author “${a}” in ${name}`)
      }
    }
  }
  return problems
}

function expectedAccepted(
  base: Baseline,
  placed: Placement[],
  problems: string[]
): string[] | null {
  const text = [...base.accepted]
  const inserts = new Map<number, string[]>()
  let ok = true
  for (const p of placed) {
    const at = base.acceptedAt.get(p.block.id)
    if (at === undefined) {
      problems.push(`paragraph ${p.block.id} could not be found to check`)
      ok = false
      continue
    }
    if (p.item.insertAfter !== undefined) {
      const lines = p.item.insertAfter
        .split(/\r?\n/)
        .map(normText)
        .filter((l) => l !== '')
      inserts.set(at, [...(inserts.get(at) ?? []), ...lines])
    } else if (p.kind === 'change') {
      text[at] = normText(p.after)
    }
  }
  if (!ok) return null
  const out: string[] = []
  text.forEach((t, i) => {
    out.push(t)
    out.push(...(inserts.get(i) ?? []))
  })
  return out
}

function firstDifference(want: string[], got: string[]): string | null {
  const n = Math.max(want.length, got.length)
  for (let i = 0; i < n; i++) {
    if (want[i] !== got[i]) {
      const w = want[i] === undefined ? '(none)' : `“${want[i]!.slice(0, 80)}”`
      const g = got[i] === undefined ? '(none)' : `“${got[i]!.slice(0, 80)}”`
      return `paragraph ${i + 1} should read ${w}, reads ${g}`
    }
  }
  return null
}
