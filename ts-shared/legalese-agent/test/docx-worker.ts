// The worker script the engine tests start: the real engine, served.
import { parentPort } from 'node:worker_threads'
import { serveDocxEngine } from '../src/docx-engine.js'

serveDocxEngine(parentPort!)
