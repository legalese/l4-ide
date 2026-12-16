// The Word tools' worker: folio reads and writes Word files here, off
// the extension host's main thread, and is only loaded once a Word tool
// is used. Started by the WorkerDocxEngine made in extension.mts.
import { parentPort } from 'node:worker_threads'
import { serveDocxEngine } from '@repo/legalese-agent/docx-engine'

if (parentPort) serveDocxEngine(parentPort)
