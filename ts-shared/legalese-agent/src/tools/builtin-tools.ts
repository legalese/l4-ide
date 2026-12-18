import type { AuthProvider, L4Language, Workspace } from '../ports.js'
import {
  createDirectiveSnapshotStore,
  type DirectiveSnapshotStore,
} from './directive-snapshot.js'
import {
  docxCreate,
  docxRead,
  docxReview,
  DraftCache,
  type DocxCreateArgs,
  type DocxReadArgs,
  type DocxReviewArgs,
  type DocxReviewResult,
} from './docx.js'
import type { DocxEngine } from '../docx/engine.js'
import {
  fsCopyFile,
  fsCopyFileDetailed,
  fsCreateFile,
  fsCreateFileDetailed,
  fsDeleteFile,
  fsEditFile,
  fsEditFileDetailed,
  fsReadFile,
  resolveCurrentContents,
  resolveFileUri,
  type FsCopyArgs,
  type EditSequence,
  type FsCreateArgs,
  type FsCreateResult,
  type FsDeleteArgs,
  type FsEditArgs,
  type FsEditResult,
  type FsReadArgs,
} from './fs.js'
import type { DownloadDeps } from './download.js'
import { l4Analyse, type L4AnalyseArgs } from './l4-analyse.js'
import { l4Evaluate, type L4EvaluateArgs } from './l4-evaluate.js'
import { l4Refactor, type L4RefactorArgs } from './refactor.js'

/** The two directive snapshot stores behind one model's diffs. */
export interface DirectiveSnapshotStores {
  /** `l4__evaluate`'s "what changed since the last evaluate". */
  evaluateStore: DirectiveSnapshotStore
  /** `fs__edit_file`'s "what changed since the last edit". */
  editStore: DirectiveSnapshotStore
}

/** Which conversation a tool call belongs to (from the dispatcher's
 *  `ToolCallContext`). Absent for callers without one. */
export interface ToolSessionContext {
  conversationId?: string
  /** Whether a failed edit may quote the file back (see `FsToolContext`). */
  mayQuoteFile?: boolean
}

/** Conversations whose snapshots are kept; the least recently used
 *  beyond this are dropped (their next call reports everything again). */
export const MAX_SNAPSHOT_CONVERSATIONS = 200

function createStores(): DirectiveSnapshotStores {
  return {
    evaluateStore: createDirectiveSnapshotStore(),
    editStore: createDirectiveSnapshotStore(),
  }
}

/**
 * The built-in fs and L4 tools, bound to one session's workspace and
 * language server.
 *
 * Directive snapshot stores (one for `l4__evaluate`, one for
 * `fs__edit_file`) are keyed by conversation as well as by file, so each
 * conversation's model gets diffs relative to what IT was last told.
 * Calls without a conversation (the rename command, the `l4_evaluate`
 * LM tool, the `@legalese` participant) use this instance's own
 * per-consumer stores. (They all used to share module-level singletons.)
 */
export interface BuiltinToolsOptions {
  /** Runs folio for `docx__read` and `docx__review`; without one they
   *  say Word files can't be opened here. */
  docx?: DocxEngine
  /** Credentials `fs__copy_file` sends to Legalese Cloud when it copies
   *  from an address there; without them only public files copy. */
  auth?: Pick<AuthProvider, 'getAiAuthHeaders'>
  /** For tests; the global `fetch` otherwise. */
  fetch?: typeof fetch
}

export class BuiltinTools {
  /** Stores for calls without a conversation. */
  readonly evaluateStore: DirectiveSnapshotStore
  readonly editStore: DirectiveSnapshotStore
  private readonly byConversation = new Map<string, DirectiveSnapshotStores>()
  /** Word files read lately, for `docx__read` and `docx__review`. */
  private readonly drafts: DraftCache
  private readonly auth?: Pick<AuthProvider, 'getAiAuthHeaders'>
  private readonly fetchImpl?: typeof fetch

  constructor(
    readonly workspace: Workspace,
    readonly l4: L4Language,
    options: BuiltinToolsOptions = {}
  ) {
    this.drafts = new DraftCache(options.docx)
    this.auth = options.auth
    this.fetchImpl = options.fetch
    const own = createStores()
    this.evaluateStore = own.evaluateStore
    this.editStore = own.editStore
  }

  /** The snapshot stores for a conversation (or this instance's own). */
  storesFor(conversationId?: string): DirectiveSnapshotStores {
    if (!conversationId) {
      return { evaluateStore: this.evaluateStore, editStore: this.editStore }
    }
    let stores = this.byConversation.get(conversationId)
    if (stores) {
      // Refresh recency.
      this.byConversation.delete(conversationId)
    } else {
      stores = createStores()
    }
    this.byConversation.set(conversationId, stores)
    while (this.byConversation.size > MAX_SNAPSHOT_CONVERSATIONS) {
      const oldest = this.byConversation.keys().next().value as string
      this.byConversation.delete(oldest)
    }
    return stores
  }

  private withStores(ctx: ToolSessionContext | undefined): {
    workspace: Workspace
    l4: L4Language
    mayQuoteFile: boolean
  } & DirectiveSnapshotStores &
    DownloadDeps {
    return {
      workspace: this.workspace,
      l4: this.l4,
      mayQuoteFile: ctx?.mayQuoteFile === true,
      auth: this.auth,
      fetch: this.fetchImpl,
      ...this.storesFor(ctx?.conversationId),
    }
  }

  readFile(args: FsReadArgs): Promise<string> {
    return fsReadFile(this, args)
  }

  createFile(args: FsCreateArgs, ctx?: ToolSessionContext): Promise<string> {
    return fsCreateFile(this.withStores(ctx), args)
  }

  createFileDetailed(
    args: FsCreateArgs,
    ctx?: ToolSessionContext
  ): Promise<FsCreateResult> {
    return fsCreateFileDetailed(this.withStores(ctx), args)
  }

  editFile(args: FsEditArgs, ctx?: ToolSessionContext): Promise<string> {
    return fsEditFile(this.withStores(ctx), args)
  }

  editFileDetailed(
    args: FsEditArgs,
    ctx?: ToolSessionContext,
    sequence?: EditSequence
  ): Promise<FsEditResult> {
    return fsEditFileDetailed(this.withStores(ctx), args, sequence)
  }

  deleteFile(args: FsDeleteArgs): Promise<string> {
    return fsDeleteFile(this, args)
  }

  copyFile(args: FsCopyArgs, ctx?: ToolSessionContext): Promise<string> {
    return fsCopyFile(this.withStores(ctx), args)
  }

  copyFileDetailed(
    args: FsCopyArgs,
    ctx?: ToolSessionContext
  ): Promise<FsCreateResult> {
    return fsCopyFileDetailed(this.withStores(ctx), args)
  }

  /** `docx__read`. */
  readDocx(args: DocxReadArgs): Promise<string> {
    return docxRead({ workspace: this.workspace, drafts: this.drafts }, args)
  }

  /** `docx__create`; the result names the file it wrote. */
  createDocx(args: DocxCreateArgs): Promise<DocxReviewResult> {
    return docxCreate({ workspace: this.workspace }, args)
  }

  /** `docx__review`; the result names the copy it wrote. */
  reviewDocx(args: DocxReviewArgs): Promise<DocxReviewResult> {
    return docxReview({ workspace: this.workspace, drafts: this.drafts }, args)
  }

  evaluate(args: L4EvaluateArgs, ctx?: ToolSessionContext): Promise<string> {
    return l4Evaluate(this.withStores(ctx), args)
  }

  refactor(args: L4RefactorArgs): Promise<string> {
    return l4Refactor(this, args)
  }

  /** `l4__analyse`; stops when `turn` is aborted. */
  analyse(args: L4AnalyseArgs, turn?: AbortSignal): Promise<string> {
    return l4Analyse(this, args, turn)
  }

  /** Workspace URI for a tool-call path, or null. */
  resolveFileUri(p: string): string | null {
    return resolveFileUri(this.workspace, p)
  }

  /** On-disk contents before a write (`''` when absent). */
  currentContents(p: string): Promise<string> {
    return resolveCurrentContents(this.workspace, p)
  }
}
