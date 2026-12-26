/**
 * `jl4.serviceUrl` and `jl4.serviceApiKey`, read as a pair. No `vscode`
 * import, so unit tests can load it.
 */

/** A setting's value at each level, as VS Code's `inspect` gives it. */
export interface SettingLevels {
  globalValue?: unknown
  workspaceValue?: unknown
}

export interface ServiceSettings {
  url: string
  apiKey: string
  /** The user has a key, but set for another URL than the workspace's. */
  userKeyWithheld: boolean
}

/**
 * The service URL and the API key that goes with it. The key comes from the
 * settings the URL comes from, so a workspace that names its own server never
 * receives the key in the user's settings. The user's key does go to a
 * workspace's URL when the user's settings name that same URL.
 */
export function pairServiceSettings(
  url: SettingLevels | undefined,
  apiKey: SettingLevels | undefined
): ServiceSettings {
  const userUrl = text(url?.globalValue) ?? ''
  const userKey = text(apiKey?.globalValue) ?? ''
  const workspaceUrl = text(url?.workspaceValue)
  if (workspaceUrl === undefined)
    return { url: userUrl, apiKey: userKey, userKeyWithheld: false }

  const workspaceKey = text(apiKey?.workspaceValue)
  if (workspaceKey !== undefined)
    return { url: workspaceUrl, apiKey: workspaceKey, userKeyWithheld: false }

  const sameUrl =
    withoutTrailingSlash(workspaceUrl) === withoutTrailingSlash(userUrl)
  return {
    url: workspaceUrl,
    apiKey: sameUrl ? userKey : '',
    userKeyWithheld: !sameUrl && userKey !== '',
  }
}

function text(value: unknown): string | undefined {
  return typeof value === 'string' ? value : undefined
}

function withoutTrailingSlash(url: string): string {
  return url.replace(/\/$/, '')
}
