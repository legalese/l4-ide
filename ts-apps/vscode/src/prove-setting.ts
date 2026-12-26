/**
 * `jl4.prove.solver`: which solver the language server asks to prove an
 * `#ASSERT`. The server asks this extension for the `jl4` settings, and is told
 * the value of this one in the user's own settings.
 */
import type { Middleware } from 'vscode-languageclient/node.js'

/** As much of VS Code's configuration of the `jl4` settings as is read here. */
export interface Jl4Settings {
  inspect(key: string): { globalValue?: unknown } | undefined
}

const DEFAULT_SOLVER = 'default'

const isObject = (v: unknown): v is Record<string, unknown> =>
  typeof v === 'object' && v !== null && !Array.isArray(v)

/** The `jl4` settings with the solver that the user chose, or the default. */
export function withUsersSolver(jl4: unknown, usersSolver: unknown): unknown {
  if (!isObject(jl4)) return jl4
  return {
    ...jl4,
    prove: {
      ...(isObject(jl4.prove) ? jl4.prove : {}),
      solver: usersSolver ?? DEFAULT_SOLVER,
    },
  }
}

/**
 * How the server gets the settings. It asks for them when it starts, and again
 * whenever it hears that they have changed. It is told only that, so that every
 * answer goes through `withUsersSolver`.
 */
export function settingsForServer(
  jl4Settings: () => Jl4Settings
): NonNullable<Middleware['workspace']> {
  return {
    configuration: async (params, token, next) => {
      const answer = await next(params, token)
      if (!Array.isArray(answer)) return answer
      const usersSolver = jl4Settings().inspect('prove.solver')?.globalValue
      return answer.map((settings, i) =>
        params.items[i]?.section === 'jl4'
          ? withUsersSolver(settings, usersSolver)
          : settings
      )
    },
    didChangeConfiguration: (_sections, next) => next(undefined),
  }
}
