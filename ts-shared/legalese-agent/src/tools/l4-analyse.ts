import type {
  L4AnalysisKind,
  L4AnalysisOptions,
  L4Language,
  Workspace,
} from '../ports.js'
import { resolveFileUri } from './fs.js'
import { FILE_LEVEL, formatChecked, l4FileState } from './lsp.js'

/**
 * l4__analyse — run one of the language server's analyses (`l4/verify`,
 * `l4/coverage`, `l4/prove`, `l4/obligations`) on a file and hand the model
 * its text report.
 *
 * It runs only when the model calls it, never after an edit: what an
 * analysis finds is a question about the rules, and often about the text
 * they formalize, to weigh before anything is changed.
 *
 * The file must parse first; otherwise its errors are returned instead. Any
 * other error leaves out only what depends on it, and the report names that.
 * An analysis that runs past {@link ANALYSE_DEADLINE_MS} is cancelled, as is
 * one whose turn is stopped, and the server stops it.
 */

/** Longest an analysis may run before this tool cancels it. */
export const ANALYSE_DEADLINE_MS = 120_000

/** Most characters of a report handed back. */
export const ANALYSE_MAX_CHARS = 16_000

export const ANALYSIS_KINDS: readonly L4AnalysisKind[] = [
  'verify',
  'coverage',
  'prove',
  'obligations',
]

/** The options each analysis reads; any other is left out of the request. */
const OPTIONS_OF: Record<L4AnalysisKind, readonly (keyof L4AnalysisOptions)[]> =
  {
    verify: ['decisions', 'maxNodes'],
    coverage: ['decisions', 'all', 'timeout', 'depth'],
    prove: ['all', 'timeout', 'depth'],
    obligations: ['all', 'steps'],
  }

export interface L4AnalyseContext {
  workspace: Workspace
  l4: L4Language
}

export interface L4AnalyseArgs extends L4AnalysisOptions {
  path: string
  analysis: L4AnalysisKind
}

/** JSON-RPC and LSP error codes the server answers an analysis with. */
const METHOD_NOT_FOUND = -32601
const INVALID_PARAMS = -32602
const REQUEST_FAILED = -32803
const REQUEST_CANCELLED = -32800

/** Why an analysis request failed, from the error the port rejected with. */
export function analysisFailure(
  err: unknown
): 'unsupported' | 'refused' | 'cancelled' | 'other' {
  const code = (err as { code?: unknown } | null)?.code
  if (code === METHOD_NOT_FOUND) return 'unsupported'
  if (code === INVALID_PARAMS || code === REQUEST_FAILED) return 'refused'
  if (code === REQUEST_CANCELLED) return 'cancelled'
  return 'other'
}

export async function l4Analyse(
  ctx: L4AnalyseContext,
  args: L4AnalyseArgs,
  turn?: AbortSignal,
  deadlineMs: number = ANALYSE_DEADLINE_MS
): Promise<string> {
  if (!args.path) throw new Error('l4__analyse: `path` is required')
  if (!ANALYSIS_KINDS.includes(args.analysis)) {
    throw new Error(
      `l4__analyse: \`analysis\` must be one of ${ANALYSIS_KINDS.join(', ')}`
    )
  }
  if (!ctx.l4.analyse) {
    throw new Error('l4__analyse: analyses are not available here')
  }
  const uri = resolveFileUri(ctx.workspace, args.path)
  if (!uri) {
    throw new Error(
      `l4__analyse: cannot resolve path ${args.path}. Only files inside a loaded workspace folder are supported.`
    )
  }
  const header = `[${ctx.workspace.relativePath(uri)} ${args.analysis}]`
  await ctx.l4.openDocument(uri)
  const checked = await ctx.l4.getCheckedDiagnostics(uri).catch(() => null)
  if (checked?.pending) {
    return `${header} not run: the file is still being checked, so call again\n${formatChecked(checked)}`
  }
  if (checked && l4FileState(checked).level === FILE_LEVEL.parseFailure) {
    return `${header} not run: the file does not parse, so fix that first\n${formatChecked(checked)}`
  }

  const { options, unused } = optionsFor(args)
  const note =
    unused.length > 0
      ? `\n(${args.analysis} does not take ${unused.map((u) => `\`${u}\``).join(', ')}; ignored)`
      : ''

  const stop = new AbortController()
  let timedOut = false
  const timer = setTimeout(() => {
    timedOut = true
    stop.abort()
  }, deadlineMs)
  const onTurnStopped = (): void => stop.abort()
  if (turn?.aborted) stop.abort()
  else turn?.addEventListener('abort', onTurnStopped, { once: true })
  try {
    const { text } = await ctx.l4.analyse(
      uri,
      args.analysis,
      options,
      stop.signal
    )
    return `${header}${note}\n${clip(text, args.analysis)}`
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err)
    switch (analysisFailure(err)) {
      case 'cancelled':
        if (timedOut) {
          return `${header}\nStopped after ${Math.round(deadlineMs / 1000)} s without a report. ${NARROWER[args.analysis]}`
        }
        throw new Error('l4__analyse: stopped, because the turn was stopped')
      case 'unsupported':
        throw new Error(
          `l4__analyse: the L4 language server here has no ${args.analysis} analysis`
        )
      case 'refused':
        throw new Error(`l4__analyse: ${message}`)
      default:
        throw err instanceof Error ? err : new Error(message)
    }
  } finally {
    clearTimeout(timer)
    turn?.removeEventListener('abort', onTurnStopped)
  }
}

/** The options this analysis reads, and the names of any given it doesn't. */
function optionsFor(args: L4AnalyseArgs): {
  options: L4AnalysisOptions
  unused: string[]
} {
  const takes = OPTIONS_OF[args.analysis]
  const options: L4AnalysisOptions = {}
  const unused: string[] = []
  for (const key of [
    'decisions',
    'maxNodes',
    'all',
    'timeout',
    'depth',
    'steps',
  ] as const) {
    if (args[key] === undefined) continue
    if (takes.includes(key)) Object.assign(options, { [key]: args[key] })
    else unused.push(key)
  }
  return { options, unused }
}

/** How to ask for less of each analysis. */
const NARROWER: Record<L4AnalysisKind, string> = {
  verify: 'Run it on fewer decisions (`decisions`).',
  coverage:
    'Run it on fewer decisions (`decisions`), or with a lower `timeout` or `depth`.',
  prove: 'Run it without `all`, or with a lower `timeout` or `depth`.',
  obligations: 'Run it without `all`, or on a file with fewer `#TRACE`s.',
}

function clip(text: string, kind: L4AnalysisKind): string {
  if (text.length <= ANALYSE_MAX_CHARS) return text
  const rest = text.length - ANALYSE_MAX_CHARS
  const narrower = kind === 'prove' ? '' : ` ${NARROWER[kind]}`
  return `${text.slice(0, ANALYSE_MAX_CHARS)}\n… ${rest} more characters not shown.${narrower}`
}
