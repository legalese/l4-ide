/**
 * MCP servers Legalese AI comes with. Each is added to the user's own
 * server list once, switched on, and is theirs from then on like a
 * server they added: they can switch it off or remove it, and a removed
 * one stays removed.
 *
 * No `vscode` import, so it can be unit-tested.
 */

/** A server entry: the same shape as VS Code's mcp.json entries. */
export type PreinstalledEntry = {
  type: 'http'
  url: string
}

export const PREINSTALLED_MCP_SERVERS: Readonly<
  Record<string, PreinstalledEntry>
> = {
  // Open rules-as-code encodings of laws: legalese.com/commons
  'Legalese Commons': {
    type: 'http',
    url: 'https://commons.legalese.workers.dev/',
  },
}

/**
 * The server list with the preinstalled servers not offered before, and
 * the names offered so far. A server whose name or URL is in the list
 * already is not added again.
 */
export function addPreinstalled<
  E extends { url?: unknown; [key: string]: unknown },
>(
  own: Readonly<Record<string, E>>,
  offered: readonly string[],
  preinstalled: Readonly<Record<string, E>>
): { own: Record<string, E>; offered: string[]; added: string[] } {
  const urls = new Set(
    Object.values(own)
      .map((e) => (typeof e.url === 'string' ? sameUrl(e.url) : undefined))
      .filter((u) => u !== undefined)
  )
  const next = { ...own }
  const done = new Set(offered)
  const added: string[] = []
  for (const [name, entry] of Object.entries(preinstalled)) {
    if (done.has(name)) continue
    done.add(name)
    if (next[name]) continue
    if (typeof entry.url === 'string' && urls.has(sameUrl(entry.url))) continue
    next[name] = entry
    added.push(name)
  }
  return { own: next, offered: [...done].sort(), added }
}

function sameUrl(url: string): string {
  return url.trim().replace(/\/+$/, '').toLowerCase()
}
