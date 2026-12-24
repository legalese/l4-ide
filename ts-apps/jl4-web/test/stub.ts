import {
  Axeyum,
  type AxeyumWorker,
  type FromWorker,
  type ToWorker,
} from '../src/lib/wasm/axeyum'

export const wait = (ms: number) => new Promise((done) => setTimeout(done, ms))

/** a signal that nobody aborts */
export const never = () => new AbortController().signal

type Say = (message: FromWorker) => void
export type Reply = (script: string, say: Say, worker: Stub) => void

/** A stand-in for the worker, which answers each question as it is told. */
export class Stub implements AxeyumWorker {
  static all: Stub[] = []
  onmessage: AxeyumWorker['onmessage'] = null
  onerror: AxeyumWorker['onerror'] = null
  asked: [string, number][] = []
  ended = false
  constructor(
    private reply: Reply,
    private start: 'starts' | 'fails' | 'silent' = 'starts'
  ) {
    Stub.all.push(this)
  }
  postMessage(message: ToWorker) {
    const say: Say = (data) =>
      void setTimeout(() => {
        if (!this.ended)
          this.onmessage?.call(null as never, { data } as MessageEvent)
      })
    if ('module' in message) {
      if (this.start === 'starts') say({ revision: 'stub 1' })
      if (this.start === 'fails') say({ failed: 'no such file' })
      return
    }
    this.asked.push([message.script, message.ms])
    this.reply(message.script, say, this)
  }
  fails(message: string) {
    setTimeout(() =>
      this.onerror?.call(null as never, { message } as ErrorEvent)
    )
  }
  terminate() {
    this.ended = true
  }
}

export function axeyumThat(reply: Reply) {
  Stub.all = []
  let downloads = 0
  const axeyum = new Axeyum(
    '/axeyum/l4_axeyum.js',
    () => new Stub(reply),
    async () => (downloads++, {} as WebAssembly.Module)
  )
  return { axeyum, downloads: () => downloads }
}
