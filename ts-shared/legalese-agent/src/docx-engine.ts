/**
 * The Word engine that runs folio, kept out of the core entry so that
 * loading the core library doesn't load folio: `inProcessDocxEngine`
 * for a host that runs it where it is, `serveDocxEngine` for the
 * worker script behind a `WorkerDocxEngine`.
 */
import { checkReview } from './docx/check.js'
import { readDraft } from './docx/draft.js'
import type {
  DocxEngine,
  DocxEngineRequest,
  DocxEngineResponse,
  Reviewed,
} from './docx/engine.js'
import { writeReview, type Written } from './docx/writer.js'
import { DocxError } from './docx/zip.js'

export const inProcessDocxEngine: DocxEngine = {
  readDraft,
  async review(draft, items, actions): Promise<Reviewed> {
    let written: Written
    try {
      written = await writeReview(draft, items, actions)
    } catch (err) {
      if (err instanceof DocxError) throw err
      console.error('docx: folio could not write a review:', err)
      throw new DocxError('the review tools could not write a copy of it')
    }
    const replied = actions.length - written.commentProblems.length
    const problems =
      written.placed.length === 0 && replied <= 0
        ? []
        : checkReview({
            draft,
            docx: written.docx,
            placed: written.placed,
            repliedBlocks: written.repliedBlocks,
          })
    return { ...written, problems }
  },
}

/** The end of a worker's channel to the thread that started it. */
export interface DocxEnginePort {
  on(event: 'message', listener: (request: DocxEngineRequest) => void): void
  postMessage(response: DocxEngineResponse): void
}

/** Answer a `WorkerDocxEngine`'s calls with `engine`, in its worker. */
export function serveDocxEngine(
  port: DocxEnginePort,
  engine: DocxEngine = inProcessDocxEngine
): void {
  port.on('message', (request) => {
    const run =
      request.op === 'readDraft'
        ? engine.readDraft(request.bytes)
        : engine.review(request.draft, request.items, request.actions)
    run.then(
      (value) => port.postMessage({ id: request.id, ok: true, value }),
      (err: unknown) => {
        if (!(err instanceof DocxError)) {
          console.error('docx: a Word tool failed:', err)
        }
        port.postMessage({
          id: request.id,
          ok: false,
          error: {
            name: err instanceof Error ? err.name : 'Error',
            message: err instanceof Error ? err.message : String(err),
          },
        })
      }
    )
  })
}

export type { DocxEngine, Reviewed } from './docx/engine.js'
