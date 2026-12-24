/**
 * Axeyum, the solver the editor asks about an #ASSERT, in a worker.
 *
 * Its own time limit is one it looks at between steps, as its documentation
 * says, so a long step can run past it. The limit is kept here: past it, and
 * when a question is given up, the worker is ended and the next question gets
 * a new one. The module is downloaded and compiled once, when it is first
 * needed.
 */

export type AxeyumAnswer = { ok: string } | { error: string }

export type ToWorker =
  | { jsUrl: string; module: WebAssembly.Module }
  | { script: string; ms: number }

export type FromWorker =
  | { revision: string }
  /** the JS or the module did not start */
  | { failed: string }
  /** a proof, as it stands if its certificate is not ready in time */
  | { standing: AxeyumAnswer }
  | { answer: AxeyumAnswer }
  /** Axeyum trapped: a proof that stands is kept, the worker is not */
  | { crashed: string }

export type AxeyumWorker = Pick<
  Worker,
  'postMessage' | 'terminate' | 'onmessage' | 'onerror'
>

const GIVEN_UP = { error: 'the question was given up' }

export class Axeyum {
  /** which Axeyum answers, once one has started */
  version: string | undefined
  /** whether one is here and waits for a question */
  ready = false

  private module: Promise<WebAssembly.Module> | undefined
  private worker: AxeyumWorker | undefined
  private last: Promise<unknown> = Promise.resolve()
  private disposed = false

  constructor(
    private jsUrl: string,
    private newWorker: () => AxeyumWorker,
    private compile: (url: string) => Promise<WebAssembly.Module> = download,
    /** how long a new worker has to say that it is ready */
    private startSeconds = 20
  ) {}

  /**
   * Have a worker ready, with the module, which is downloaded once. Says why
   * there is none, if there is none; the next call tries again.
   */
  load(signal: AbortSignal): Promise<{ error: string } | undefined> {
    return this.inTurn(() => this.start(signal))
  }

  /**
   * What Axeyum says of a script, or why there is no answer. The seconds
   * start when the question is sent: one at a time, to a worker that is ready.
   */
  ask(
    script: string,
    seconds: number,
    signal: AbortSignal
  ): Promise<AxeyumAnswer> {
    return this.inTurn(async () => {
      const missing = await this.start(signal)
      return missing ?? this.send(script, seconds, signal)
    })
  }

  /** End the worker, and answer no more questions. */
  dispose(): void {
    this.disposed = true
    this.end()
  }

  private end(): void {
    this.worker?.terminate()
    this.worker = undefined
    this.ready = false
  }

  /** One thing at a time. */
  private inTurn<T>(act: () => Promise<T>): Promise<T> {
    const done = this.last.then(act)
    this.last = done.catch(() => {})
    return done
  }

  private async start(
    signal: AbortSignal
  ): Promise<{ error: string } | undefined> {
    if (this.ready) return undefined
    const missing = (why: string) => ({
      error: `Axeyum could not be loaded: ${why}`,
    })
    let module: WebAssembly.Module
    try {
      module = await (this.module ??= this.compile(moduleUrl(this.jsUrl)))
    } catch (e) {
      this.module = undefined
      return missing(said(e))
    }
    const load: ToWorker = { jsUrl: this.jsUrl, module }
    const started = await this.talk(load, this.startSeconds, signal, (data) => {
      if ('failed' in data) return { error: data.failed }
      if (!('revision' in data)) return undefined
      this.version = data.revision
      return { ok: '' }
    })
    if ('ok' in started) {
      this.ready = true
      return undefined
    }
    this.end()
    return started === GIVEN_UP ? GIVEN_UP : missing(started.error)
  }

  private async send(
    script: string,
    seconds: number,
    signal: AbortSignal
  ): Promise<AxeyumAnswer> {
    let standing: AxeyumAnswer | undefined
    const question: ToWorker = { script, ms: seconds * 1000 }
    const answer = await this.talk(question, seconds, signal, (data) => {
      if ('standing' in data) standing = data.standing
      return 'answer' in data ? data.answer : undefined
    })
    // a worker that was ended here had a proof, or nothing
    return !this.worker && answer !== GIVEN_UP ? (standing ?? answer) : answer
  }

  /**
   * Send the worker something and wait for what `read` makes of its replies.
   * The worker is ended where it is late, where it fails, and where the
   * question is given up.
   */
  private talk(
    message: ToWorker,
    seconds: number,
    signal: AbortSignal,
    read: (data: FromWorker) => AxeyumAnswer | undefined
  ): Promise<AxeyumAnswer> {
    if (signal.aborted || this.disposed) return Promise.resolve(GIVEN_UP)
    const worker = (this.worker ??= this.newWorker())
    return new Promise((resolve) => {
      const done = (answer: AxeyumAnswer) => {
        clearTimeout(timer)
        signal.removeEventListener('abort', giveUp)
        worker.onmessage = worker.onerror = null
        resolve(answer)
      }
      const stop = (answer: AxeyumAnswer) => {
        this.end()
        done(answer)
      }
      const giveUp = () => stop(GIVEN_UP)
      const timer = setTimeout(
        () => stop({ error: `timeout after ${seconds}s` }),
        seconds * 1000
      )
      signal.addEventListener('abort', giveUp)
      worker.onerror = (e) =>
        stop({ error: `Axeyum crashed: ${e.message || 'no reason given'}` })
      worker.onmessage = ({ data }: MessageEvent<FromWorker>) => {
        // a trap leaves the module in no state to be asked again
        if ('crashed' in data)
          return stop({ error: `Axeyum crashed: ${data.crashed}` })
        const answer = read(data)
        if (answer) done(answer)
      }
      worker.postMessage(message)
    })
  }
}

/** The module is beside the JS, under the name wasm-bindgen gives it. */
export const moduleUrl = (jsUrl: string) => jsUrl.replace(/\.js$/, '_bg.wasm')

const said = (e: unknown) => (e instanceof Error ? e.message : String(e))

async function download(url: string): Promise<WebAssembly.Module> {
  const response = await fetch(url)
  if (!response.ok) throw new Error(`${response.status} for ${url}`)
  return response.headers.get('content-type')?.startsWith('application/wasm')
    ? WebAssembly.compileStreaming(response)
    : WebAssembly.compile(await response.arrayBuffer())
}
