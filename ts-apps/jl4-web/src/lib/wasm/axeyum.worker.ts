/// <reference lib="webworker" />
/**
 * One Axeyum in a worker of its own, so that the editor stays usable while it
 * searches and can stop it. It is given the compiled module, and then one
 * question at a time.
 */
import type { AxeyumAnswer, FromWorker, ToWorker } from './axeyum'

interface AxeyumGlue {
  initSync(options: { module: WebAssembly.Module }): unknown
  solve(script: string, ms: number): string
  certify(script: string, ms: number): string
  /** the note for a proof whose certificate was not ready in time */
  late(): string
  revision(): string
}

const scope = self as unknown as DedicatedWorkerGlobalScope
const say = (message: FromWorker) => scope.postMessage(message)
let axeyum: AxeyumGlue | undefined

scope.onmessage = async ({ data }: MessageEvent<ToWorker>) => {
  if ('script' in data) return answer(data.script, data.ms)
  // An error in here would reach nobody: a promise that fails in a worker is
  // no `error` event on the page.
  try {
    const glue: AxeyumGlue = await import(/* @vite-ignore */ data.jsUrl)
    glue.initSync({ module: data.module })
    axeyum = glue
    say({ revision: glue.revision() })
  } catch (e) {
    say({ failed: said(e) })
  }
}

function answer(script: string, ms: number): void {
  if (!axeyum) return say({ answer: { error: 'Axeyum was not loaded' } })
  const { solve, certify, late } = axeyum
  const ends = performance.now() + ms
  let found: string
  try {
    found = solve(script, ms)
  } catch (e) {
    // a string is Axeyum's own reason; anything else is a trap
    return typeof e === 'string'
      ? say({ answer: { error: e } })
      : say({ crashed: said(e) })
  }
  if (!found.startsWith('unsat')) return say({ answer: { ok: found } })
  // The certificate can take far longer than the proof, so the proof stands
  // without one where it is not ready in time.
  const proved = (note: string): AxeyumAnswer => ({
    ok: `${found}; note: ${note}\n`,
  })
  say({ standing: proved(late()) })
  try {
    const left = Math.max(1, ends - performance.now())
    say({ answer: proved(certify(script, left)) })
  } catch (e) {
    // a string is a certificate that Axeyum's own checker turned down, which is
    // no answer; a trap leaves the proof standing without one
    if (typeof e === 'string') say({ answer: { error: e } })
    else say({ crashed: said(e) })
  }
}

const said = (e: unknown) => (e instanceof Error ? e.message : String(e))
