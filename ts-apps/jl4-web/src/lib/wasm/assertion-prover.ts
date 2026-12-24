/**
 * The proof of the #ASSERT under the pointer, as VS Code shows it: asked for
 * by the reader, beside the evaluation, which never calls a solver.
 *
 * L4 writes the question, and L4 decides what the answer is worth: it runs a
 * counterexample through its evaluator before showing it, tries a proof at
 * sample points, and counts no proof of a question it could not put in the
 * form the solver is asked in. That is the engine of
 * `l4 prove --solver axeyum`, so the editor says "proved" only where it does.
 */
import type { Axeyum, AxeyumAnswer } from './axeyum'
import type { Position, Range } from './wasm-bridge'

/** What L4's module does for this. Positions are an editor's. */
export interface Proves {
  /** where there is an assertion that the evaluator does not decide */
  provePlaces(source: string): Promise<Range[]>
  /** the verdict on the assertion at one of those places */
  proveAt(
    source: string,
    at: Position,
    solver: string,
    ask: (script: string, seconds: number) => Promise<AxeyumAnswer>,
    seconds: number
  ): Promise<{ range: Range; text: string; settled: boolean } | null>
}

export interface ProofHover {
  range: Range
  markdown: string
}

// Three questions share it (jl4-core/src/L4/Prove/Restate.hs): with less than
// three seconds one of them is left out.
export const HOVER_SECONDS = 5

export class AssertionProver {
  /** the text last asked about, which the rest is about */
  private source = ''
  private places: Promise<Range[]> | undefined
  /** proofs and counterexamples, by where their assertion starts */
  private known = new Map<string, ProofHover>()
  /** the one assertion being worked on, which a second hover on it joins */
  private running:
    | {
        at: string
        found: Promise<ProofHover | null>
        giveUp: AbortController
      }
    | undefined

  constructor(
    private l4: Proves,
    private axeyum: Axeyum
  ) {}

  /** What to show at a place, or null. */
  async hover(source: string, at: Position): Promise<ProofHover | null> {
    if (!mayBeAsserted(source, at.line)) return null
    try {
      if (source !== this.source) {
        this.stop()
        this.source = source
        this.places = undefined
        this.known.clear()
      }
      const places = await (this.places ??= this.l4.provePlaces(source))
      const place = places.find((range) => within(range, at))
      if (!place || source !== this.source) return null
      return await this.work(source, place)
    } catch (e) {
      // the editor's own hover says the rest
      console.error('[L4] the assertion could not be proved', e)
      if (source === this.source) this.places = undefined
      return null
    }
  }

  /** Give up what is being worked on. */
  stop(): void {
    this.running?.giveUp.abort()
    this.running = undefined
  }

  dispose(): void {
    this.stop()
    this.source = '' // so that a hover still waiting for its places ends there
    this.axeyum.dispose()
  }

  private async work(source: string, place: Range): Promise<ProofHover | null> {
    const at = `${place.start.line}:${place.start.character}`
    const known = this.known.get(at)
    if (known) return known
    if (this.running?.at === at) return this.running.found
    this.stop()
    const giveUp = new AbortController()
    const found = this.prove(source, place.start, giveUp.signal).then(
      (result) => {
        if (giveUp.signal.aborted || !result) return null
        // a timeout or a failed download may not happen again
        if (result.settled) this.known.set(at, result.hover)
        return result.hover
      }
    )
    const running = { at, found, giveUp }
    this.running = running
    try {
      return await found
    } finally {
      if (this.running === running) this.running = undefined
    }
  }

  private async prove(
    source: string,
    at: Position,
    givenUp: AbortSignal
  ): Promise<{ hover: ProofHover; settled: boolean } | null> {
    let asked = false
    let missing: { error: string } | undefined
    const put = async () => {
      // L4 has a limit of its own, and may answer before the solver does
      const answered = new AbortController()
      const stop = () => answered.abort()
      if (givenUp.aborted) return null
      givenUp.addEventListener('abort', stop)
      try {
        return await this.l4.proveAt(
          source,
          at,
          'Axeyum',
          async (script, seconds) => {
            asked = true
            return missing ?? this.axeyum.ask(script, seconds, answered.signal)
          },
          HOVER_SECONDS
        )
      } finally {
        givenUp.removeEventListener('abort', stop)
        stop()
      }
    }
    // The solver is loaded once L4 has a question for it, and the question put
    // again then: L4's clock starts at its first question, and a download
    // would use up the time.
    if (!this.axeyum.ready) missing = { error: 'Axeyum is not loaded yet' }
    let found = await put()
    if (missing && asked && !givenUp.aborted) {
      missing = await this.axeyum.load(givenUp)
      found = await put()
    }
    return (
      found && {
        hover: {
          range: found.range,
          markdown: block(found.text, asked ? this.axeyum.version : null),
        },
        settled: found.settled,
      }
    )
  }
}

/**
 * Whether a line may belong to an #ASSERT. It only saves asking L4, which has
 * to check and run a text to say where its assertions are, about a text in
 * which the reader looks at other things.
 */
export function mayBeAsserted(source: string, line: number): boolean {
  const lines = source.split('\n')
  for (let at = Math.min(line, lines.length - 1); at >= 0; at--) {
    const text = lines[at] ?? ''
    if (text.includes('#ASSERT')) return true
    // another directive or declaration, at the margin, ends the search
    if (/^\S/.test(text)) return false
  }
  return false
}

function within({ start, end }: Range, { line, character }: Position) {
  return (
    (line > start.line ||
      (line === start.line && character >= start.character)) &&
    (line < end.line || (line === end.line && character <= end.character))
  )
}

/**
 * The verdict as plain text, with the solver under its first line: a long
 * hover is cut off at the end. `version` is null where no solver was asked.
 */
function block(text: string, version: string | null | undefined): string {
  const [verdict, ...rest] = text.split('\n\n')
  const solver =
    version === null
      ? ''
      : `\nSolver: ${version ? `Axeyum ${version} (WebAssembly)` : 'Axeyum, which could not be asked'}, experimental`
  const said = [`${verdict}${solver}`, ...rest].join('\n\n')
  // longer than any run of backticks in it: L4's quoted names hold them
  const runs = said.match(/`+/g) ?? []
  const fence = '`'.repeat(Math.max(3, ...runs.map((run) => run.length + 1)))
  return `${fence}text\n${said}\n${fence}`
}
