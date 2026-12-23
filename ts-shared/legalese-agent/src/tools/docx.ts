import * as path from 'node:path'
import { createDocx, MAX_CREATE_CHARS } from '../docx/create.js'
import type { Draft } from '../docx/draft.js'
import type { DocxEngine } from '../docx/engine.js'
import { sha256 } from '../docx/hash.js'
import { DocxError, MAX_DOCX_BYTES } from '../docx/zip.js'
import { readComments, readNotes, readText } from '../docx/format.js'
import type { CommentAction, Item } from '../docx/writer.js'
import type { ResolvedPath, Workspace } from '../ports.js'
import { MAX_NAME_SUFFIX, numberedPath } from './fs.js'

export { MAX_CREATE_CHARS, MAX_DOCX_BYTES }
/** Findings one review may hold. */
export const MAX_FINDINGS = 500
const MAX_COMMENT = 10_000
const MAX_QUOTE = 2_000
const MAX_TEXT = 20_000

export interface DocxReadArgs {
  path: string
  show?: 'text' | 'footnotes' | 'comments'
  from?: number
  search?: string
}

export interface DocxReviewArgs {
  path: string
  output?: string
  findings?: unknown[]
  comments?: unknown[]
}

export interface DocxCreateArgs {
  path: string
  content: string
}

/** What a review did. `uri` and `relative` name the copy it wrote. */
export interface DocxReviewResult {
  output: string
  relative: string
  uri: string
}

export function isDocxPath(p: string): boolean {
  return /\.docx$/i.test(p)
}

/** Where a review of `source` goes when the call names no `output`:
 *  `contract.docx` → `contract-reviewed.docx`, beside it. */
export function defaultReviewPath(source: string): string {
  const ext = path.extname(source)
  return path.join(
    path.dirname(source),
    `${path.basename(source, ext)}-reviewed${ext || '.docx'}`
  )
}

/** The path a review call asks to write. */
export function reviewOutputPath(args: unknown): string | undefined {
  const a = (args ?? {}) as { path?: unknown; output?: unknown }
  if (typeof a.output === 'string' && a.output !== '') return a.output
  return typeof a.path === 'string' && a.path !== ''
    ? defaultReviewPath(a.path)
    : undefined
}

/** Drafts read lately, by their bytes' hash: reading one takes a while,
 *  and a review usually reads a file and then writes its review. */
export class DraftCache {
  private readonly drafts = new Map<string, Promise<Draft>>()

  constructor(
    readonly engine: DocxEngine | undefined,
    private readonly size = 2
  ) {}

  get(bytes: Uint8Array): Promise<Draft> {
    const key = sha256(bytes)
    let d = this.drafts.get(key)
    if (d) {
      this.drafts.delete(key)
    } else {
      d = engineOf(this).readDraft(bytes)
      d.catch(() => this.drafts.delete(key))
    }
    this.drafts.set(key, d)
    while (this.drafts.size > this.size) {
      this.drafts.delete(this.drafts.keys().next().value as string)
    }
    return d
  }
}

interface DocxToolContext {
  workspace: Workspace
  drafts: DraftCache
}

/** The host's Word engine: without one the Word tools can't run. */
function engineOf(drafts: DraftCache): DocxEngine {
  if (!drafts.engine) {
    throw new Error(
      'Word files cannot be opened here: this host has no Word tools.'
    )
  }
  return drafts.engine
}

async function openDraft(
  ctx: DocxToolContext,
  p: unknown
): Promise<{ r: ResolvedPath; draft: Draft }> {
  if (typeof p !== 'string' || p === '') throw new Error('path is required.')
  const r = ctx.workspace.resolvePath(p)
  if (!isDocxPath(r.fsPath)) {
    throw new Error(
      `${r.relative} is not a Word (.docx) file. Read other files with fs__read_file.`
    )
  }
  const stat = await ctx.workspace.stat(r.fsPath)
  if (!stat?.isFile) throw new Error(`No such file: ${r.relative}`)
  if ((stat.size ?? 0) > MAX_DOCX_BYTES) {
    throw new Error(
      `${r.relative} is too large to open (over ${MAX_DOCX_BYTES / 1024 / 1024} MB).`
    )
  }
  const bytes = await ctx.workspace.readBytes(r.fsPath)
  try {
    return { r, draft: await ctx.drafts.get(bytes) }
  } catch (err) {
    if (err instanceof DocxError) {
      throw new Error(`${r.relative} could not be read: ${err.message}.`)
    }
    throw err
  }
}

/** `docx__read`: a Word file's paragraphs, notes or comments. */
export async function docxRead(
  ctx: DocxToolContext,
  args: DocxReadArgs
): Promise<string> {
  const { r, draft } = await openDraft(ctx, args.path)
  const from =
    typeof args.from === 'number' && Number.isInteger(args.from)
      ? Math.max(1, args.from)
      : 1
  const show = args.show ?? 'text'
  if (show === 'footnotes') return readNotes(r.relative, draft, from)
  if (show === 'comments') return readComments(r.relative, draft)
  if (show !== 'text') {
    throw new Error('show is text, footnotes or comments.')
  }
  const search =
    typeof args.search === 'string' && args.search.trim() !== ''
      ? args.search
      : undefined
  return readText(r.relative, draft, from, search)
}

/** A finding from the model, or why it isn't one. */
export function parseFinding(raw: unknown, n: number): Item | string {
  const id = String(n)
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return `finding ${id} must be an object`
  }
  const r = raw as Record<string, unknown>
  const tooLong = (field: string, max: number) =>
    r[field] !== undefined &&
    (typeof r[field] !== 'string' || (r[field] as string).length > max)
  if (typeof r.paragraph !== 'string' || r.paragraph === '') {
    return `finding ${id}: paragraph is the paragraph's id from docx__read`
  }
  if (tooLong('comment', MAX_COMMENT)) {
    return `finding ${id}: comment must be text, up to ${MAX_COMMENT} characters`
  }
  if (tooLong('quote', MAX_QUOTE)) {
    return `finding ${id}: quote must be a short string`
  }
  if (tooLong('replace', MAX_TEXT)) {
    return `finding ${id}: replace must be a string`
  }
  if (tooLong('insertAfter', MAX_TEXT)) {
    return `finding ${id}: insertAfter must be a string`
  }
  if (r.replace !== undefined && r.insertAfter !== undefined) {
    return `finding ${id}: use replace or insertAfter, not both`
  }
  const comment = typeof r.comment === 'string' ? r.comment.trim() : ''
  if (
    comment === '' &&
    r.replace === undefined &&
    r.insertAfter === undefined
  ) {
    return `finding ${id}: give a comment, a replace or an insertAfter`
  }
  const item: Item = { id, paragraph: r.paragraph, comment }
  if (typeof r.quote === 'string' && r.quote !== '') item.quote = r.quote
  if (typeof r.replace === 'string') item.replace = r.replace
  if (typeof r.insertAfter === 'string') item.insertAfter = r.insertAfter
  return item
}

export function parseCommentAction(raw: unknown): CommentAction | string {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return 'each of comments must be an object'
  }
  const r = raw as Record<string, unknown>
  const id = typeof r.id === 'number' ? String(r.id) : r.id
  if (typeof id !== 'string' || !/^\d{1,12}$/.test(id)) {
    return 'comments[].id is a comment id from docx__read with show "comments"'
  }
  if (
    r.reply !== undefined &&
    (typeof r.reply !== 'string' ||
      r.reply.trim() === '' ||
      r.reply.length > MAX_COMMENT)
  ) {
    return `comment ${id}: reply must be text`
  }
  if (r.resolved !== undefined && typeof r.resolved !== 'boolean') {
    return `comment ${id}: resolved is true or false`
  }
  if (r.reply === undefined && r.resolved !== true) {
    return `comment ${id}: give a reply, resolved true, or both`
  }
  return {
    id,
    ...(typeof r.reply === 'string' ? { reply: r.reply } : {}),
    ...(r.resolved === true ? { resolved: true } : {}),
  }
}

/**
 * `docx__review`: a copy of a Word file with the findings written into
 * it as tracked changes and comments by Legalese AI, saved as a new
 * file. The file itself is never changed, and no existing file is
 * replaced: a taken name gets the first free `-N`.
 */
export async function docxReview(
  ctx: DocxToolContext,
  args: DocxReviewArgs
): Promise<DocxReviewResult> {
  for (const key of ['findings', 'comments'] as const) {
    if (args[key] !== undefined && !Array.isArray(args[key])) {
      throw new Error(`${key} must be a list. Nothing written.`)
    }
  }
  const rawFindings = args.findings ?? []
  if (rawFindings.length > MAX_FINDINGS) {
    throw new Error(
      `A review holds at most ${MAX_FINDINGS} findings. Nothing written.`
    )
  }
  const items: Item[] = []
  for (const [i, raw] of rawFindings.entries()) {
    const item = parseFinding(raw, i + 1)
    if (typeof item === 'string') throw new Error(`${item}. Nothing written.`)
    items.push(item)
  }
  const actions: CommentAction[] = []
  for (const raw of args.comments ?? []) {
    const a = parseCommentAction(raw)
    if (typeof a === 'string') throw new Error(`${a}. Nothing written.`)
    actions.push(a)
  }
  if (items.length === 0 && actions.length === 0) {
    throw new Error('Give findings, or comments to reply to. Nothing written.')
  }
  const out = args.output ?? defaultReviewPath(String(args.path ?? ''))
  if (typeof out !== 'string' || !isDocxPath(out)) {
    throw new Error('output must name a .docx file. Nothing written.')
  }
  // Resolve before the slow part, so a bad path fails at once.
  const wanted = ctx.workspace.resolvePath(out)
  const { r, draft } = await openDraft(ctx, args.path)

  let written
  try {
    written = await engineOf(ctx.drafts).review(draft, items, actions)
  } catch (err) {
    if (err instanceof DocxError) {
      throw new Error(
        `${r.relative} could not be reviewed: ${err.message}. Nothing written.`
      )
    }
    throw err
  }
  const replied = actions.length - written.commentProblems.length
  if (written.placed.length === 0 && replied <= 0) {
    throw new Error(
      [
        'Nothing written: none of the findings could be placed.',
        ...written.unplaced.map((u) => `- finding ${u.item.id}: ${u.reason}`),
        ...written.commentProblems.map((p) => `- ${p}`),
      ].join('\n')
    )
  }
  const problems = written.problems
  if (problems.length > 0) {
    throw new Error(
      [
        'The reviewed copy failed its checks and was not written. Change or leave out the findings named below.',
        ...problems.slice(0, 10).map((p) => `- ${p}`),
      ].join('\n')
    )
  }

  const target = await createNumbered(ctx.workspace, wanted, written.docx)
  const changes = written.placed.filter((p) => p.kind === 'change').length
  const comments = written.placed.filter((p) => p.item.comment !== '').length
  const lines = [
    `Wrote ${target.relative}: ${count(changes, 'tracked change')} and ${count(comments, 'comment')} by Legalese AI${replied > 0 ? `, and ${count(replied, 'reply', 'replies')} to comments in the file` : ''}. ${r.relative} is unchanged.`,
  ]
  if (target.fsPath !== wanted.fsPath) {
    lines.push(
      `${wanted.relative} already existed and was not changed, so the copy went to ${target.relative}.`
    )
  }
  const leftOut = written.placed.filter((p) => p.numbersLeftOut)
  if (leftOut.length > 0) {
    lines.push(
      `Word numbers the paragraphs inserted after a numbered one, so the numbers typed at their start were left out: ${leftOut
        .map(
          (p) =>
            `finding ${p.item.id} (${p.numbersLeftOut!.map((n) => `“${n}”`).join(', ')})`
        )
        .join('; ')}.`
    )
  }
  if (written.unplaced.length > 0) {
    lines.push(
      'Not placed (to include them, fix them and send every finding again):',
      ...written.unplaced.map((u) => `- finding ${u.item.id}: ${u.reason}`)
    )
  }
  if (written.commentProblems.length > 0) {
    lines.push('Not written:', ...written.commentProblems.map((p) => `- ${p}`))
  }
  return {
    output: lines.join('\n'),
    relative: target.relative,
    uri: target.uri,
  }
}

function count(n: number, one: string, many = `${one}s`): string {
  return `${n} ${n === 1 ? one : many}`
}

/**
 * `docx__create`: a new Word file written from Markdown (see
 * `createDocx`), with Word's own styles and list numbering. No
 * existing file is replaced: a taken name gets the first free `-N`.
 */
export async function docxCreate(
  ctx: { workspace: Workspace },
  args: DocxCreateArgs
): Promise<DocxReviewResult> {
  if (typeof args.path !== 'string' || !isDocxPath(args.path)) {
    throw new Error('path must name a .docx file. Nothing written.')
  }
  if (typeof args.content !== 'string' || args.content.trim() === '') {
    throw new Error(
      'content is required: the document, in Markdown. Nothing written.'
    )
  }
  if (args.content.length > MAX_CREATE_CHARS) {
    throw new Error(
      `content is over ${MAX_CREATE_CHARS.toLocaleString('en')} characters. Nothing written.`
    )
  }
  const wanted = ctx.workspace.resolvePath(args.path)
  const made = createDocx(args.content)
  const target = await createNumbered(ctx.workspace, wanted, made.docx)
  const lines = [
    `Wrote ${target.relative}: ${count(made.paragraphs, 'paragraph')}${made.tables > 0 ? ` and ${count(made.tables, 'table')}` : ''}.`,
  ]
  if (target.fsPath !== wanted.fsPath) {
    lines.push(
      `${wanted.relative} already existed and was not changed, so the file went to ${target.relative}.`
    )
  }
  return {
    output: lines.join('\n'),
    relative: target.relative,
    uri: target.uri,
  }
}

/** Create `wanted`, or the first free `-N` name beside it. */
async function createNumbered(
  workspace: Workspace,
  wanted: ResolvedPath,
  bytes: Uint8Array
): Promise<ResolvedPath> {
  for (let n = 0; n <= MAX_NAME_SUFFIX; n++) {
    const target =
      n === 0 ? wanted : workspace.resolvePath(numberedPath(wanted.fsPath, n))
    if (await workspace.stat(target.fsPath)) continue
    try {
      await workspace.createBinaryFile(target, bytes)
      return target
    } catch (err) {
      // Lost a race for the name: try the next one.
      if (await workspace.stat(target.fsPath)) continue
      throw err
    }
  }
  throw new Error(
    `${wanted.relative} and its numbered copies up to -${MAX_NAME_SUFFIX} all exist. Delete the ones you no longer need, or give another output.`
  )
}
