import { FolioDocxReviewer } from '@stll/folio-core/server'
import {
  createReviewerBridge,
  executeFolioToolCallUntyped,
} from '@stll/folio-agents'

/** Author of every change and comment the review writes. */
export const AUTHOR = 'Legalese AI'

/** The operations the review sends to `suggest_changes`: folio leaves
 *  comments out by default, for models, which have `add_comment`. */
const TOOL_OPTIONS = {
  suggestChanges: {
    operationTypes: ['replaceInBlock', 'insertAfterBlock', 'commentOnBlock'],
  },
} as Parameters<typeof executeFolioToolCallUntyped>[3]

export interface FolioBlock {
  blockId: string
  text: string
  blockTextHash: string
  kind: string
  displayLabel?: string
  headingLevel?: number
  listReference?: { numId: number; level: number }
}

export interface FolioComment {
  id: string
  author: string
  text: string
  resolved: boolean
  blockId?: string
  quote?: string
  replies: Array<{ id: string; author: string; text: string }>
}

/** One open document, through folio's agent tools. */
export class FolioDoc {
  private constructor(
    readonly reviewer: FolioDocxReviewer,
    private readonly bridge: ReturnType<typeof createReviewerBridge>
  ) {}

  static async open(bytes: Uint8Array): Promise<FolioDoc> {
    const ab = bytes.buffer.slice(
      bytes.byteOffset,
      bytes.byteOffset + bytes.byteLength
    ) as ArrayBuffer
    const reviewer = await FolioDocxReviewer.fromBuffer(ab, { author: AUTHOR })
    return new FolioDoc(reviewer, createReviewerBridge(reviewer))
  }

  /** Run one of folio's agent tools; throws on a refused call. */
  call(name: string, args: unknown): unknown {
    const res = executeFolioToolCallUntyped(
      name,
      args,
      this.bridge,
      TOOL_OPTIONS
    ) as {
      ok: boolean
      result?: unknown
      error?: unknown
    }
    if (!res.ok) {
      throw new FolioCallError(name, res.error)
    }
    return res.result
  }

  blocks(): FolioBlock[] {
    const res = this.call('read_document', {})
    if (!Array.isArray(res)) throw new Error('read_document: not a list')
    return (res as FolioBlock[]).filter(
      (b) => b.kind !== 'diagnostic' && typeof b.blockId === 'string'
    )
  }

  comments(): FolioComment[] {
    const res = this.call('read_comments', {})
    return Array.isArray(res) ? (res as FolioComment[]) : []
  }

  /** Tracked changes already in the document. */
  changeCount(): number {
    return this.reviewer.getChanges().length
  }

  async save(): Promise<Uint8Array> {
    const saved = await this.reviewer.save({ repack: 'allow' })
    if (!('buffer' in saved) || !saved.buffer) {
      throw new Error(`folio could not save the document (${saved.type})`)
    }
    return new Uint8Array(saved.buffer)
  }
}

export class FolioCallError extends Error {
  constructor(
    readonly tool: string,
    readonly detail: unknown
  ) {
    super(`${tool} failed: ${describe(detail)}`)
    this.name = 'FolioCallError'
  }
}

function describe(detail: unknown): string {
  if (detail && typeof detail === 'object') {
    const d = detail as { message?: unknown; code?: unknown }
    if (typeof d.message === 'string') return d.message
    if (typeof d.code === 'string') return d.code
  }
  return JSON.stringify(detail)?.slice(0, 300) ?? String(detail)
}
