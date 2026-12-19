import { Worker, type ResourceLimits } from 'node:worker_threads'
import type { Draft } from './draft.js'
import type { CommentAction, Item, Written } from './writer.js'
import { DocxError } from './zip.js'

/** A review as written, with what its checks found wrong. */
export interface Reviewed extends Written {
  /** Empty when the copy passed every check. */
  problems: string[]
}

/**
 * What the Word tools need of folio: reading a file for review and
 * writing a review into a copy. The tools reach folio only through
 * this, so a host that loads the core library doesn't load folio. The
 * in-process engine is `inProcessDocxEngine` from
 * `@repo/legalese-agent/docx-engine`; {@link WorkerDocxEngine} runs it
 * in a worker thread.
 */
export interface DocxEngine {
  /** Throws {@link DocxError} for a file it can't read. */
  readDraft(bytes: Uint8Array): Promise<Draft>
  review(
    draft: Draft,
    items: Item[],
    actions: CommentAction[]
  ): Promise<Reviewed>
}

/** A request to a worker serving an engine, and its answer. */
export type DocxEngineRequest =
  | { id: number; op: 'readDraft'; bytes: Uint8Array }
  | {
      id: number
      op: 'review'
      draft: Draft
      items: Item[]
      actions: CommentAction[]
    }
export type DocxEngineResponse =
  | { id: number; ok: true; value: unknown }
  | { id: number; ok: false; error: { name: string; message: string } }

export interface WorkerDocxEngineOptions {
  /** Memory the worker may use; past it, the call fails and only the
   *  worker stops. */
  resourceLimits?: ResourceLimits
  /** How long an idle worker is kept before it stops, freeing its
   *  memory. */
  idleMs?: number
}

const DEFAULT_LIMITS: ResourceLimits = { maxOldGenerationSizeMb: 4096 }
const DEFAULT_IDLE_MS = 60_000

/**
 * A {@link DocxEngine} in a worker thread, so a large file doesn't hold
 * up the thread that calls it. `script` runs `serveDocxEngine` from
 * `@repo/legalese-agent/docx-engine`. The worker starts on the first
 * call and stops after a while without one.
 */
export class WorkerDocxEngine implements DocxEngine {
  private worker: Worker | null = null
  private nextId = 1
  private readonly pending = new Map<
    number,
    { resolve: (v: unknown) => void; reject: (e: Error) => void }
  >()
  private idle: ReturnType<typeof setTimeout> | null = null

  constructor(
    private readonly script: string,
    private readonly options: WorkerDocxEngineOptions = {}
  ) {}

  readDraft(bytes: Uint8Array): Promise<Draft> {
    return this.send({ op: 'readDraft', bytes }) as Promise<Draft>
  }

  review(
    draft: Draft,
    items: Item[],
    actions: CommentAction[]
  ): Promise<Reviewed> {
    return this.send({
      op: 'review',
      draft,
      items,
      actions,
    }) as Promise<Reviewed>
  }

  /** Stop the worker; a later call starts a new one. */
  async close(): Promise<void> {
    this.clearIdle()
    const worker = this.worker
    this.worker = null
    this.failAll(new Error('The Word tools were stopped.'))
    await worker?.terminate()
  }

  private send(
    request:
      | { op: 'readDraft'; bytes: Uint8Array }
      | {
          op: 'review'
          draft: Draft
          items: Item[]
          actions: CommentAction[]
        }
  ): Promise<unknown> {
    this.clearIdle()
    const worker = this.start()
    const id = this.nextId++
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject })
      worker.postMessage({ id, ...request } satisfies DocxEngineRequest)
    })
  }

  private start(): Worker {
    if (this.worker) return this.worker
    const worker = new Worker(this.script, {
      resourceLimits: this.options.resourceLimits ?? DEFAULT_LIMITS,
    })
    worker.unref()
    worker.on('message', (msg: DocxEngineResponse) => {
      const call = this.pending.get(msg.id)
      if (!call) return
      this.pending.delete(msg.id)
      if (msg.ok) call.resolve(msg.value)
      else call.reject(rebuild(msg.error))
      this.idleIfDone()
    })
    worker.on('error', (err: Error & { code?: string }) => {
      if (this.worker === worker) this.worker = null
      this.failAll(
        err.code === 'ERR_WORKER_OUT_OF_MEMORY'
          ? new DocxError('it is too large to open')
          : new Error(`The Word tools stopped: ${err.message}`)
      )
    })
    worker.on('exit', () => {
      if (this.worker === worker) this.worker = null
      this.failAll(new Error('The Word tools stopped.'))
    })
    this.worker = worker
    return worker
  }

  private failAll(err: Error): void {
    for (const call of this.pending.values()) call.reject(err)
    this.pending.clear()
  }

  private idleIfDone(): void {
    if (this.pending.size > 0) return
    this.clearIdle()
    this.idle = setTimeout(() => {
      this.idle = null
      if (this.pending.size === 0) void this.close()
    }, this.options.idleMs ?? DEFAULT_IDLE_MS)
    this.idle.unref?.()
  }

  private clearIdle(): void {
    if (this.idle) clearTimeout(this.idle)
    this.idle = null
  }
}

/** An error from the worker, as the kind it was where that matters. */
function rebuild(e: { name: string; message: string }): Error {
  if (e.name === 'DocxError') return new DocxError(e.message)
  const err = new Error(e.message)
  err.name = e.name
  return err
}
