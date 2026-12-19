// Where `fs__copy_file` may copy from besides the workspace: a file in
// the Legalese Commons repository or on a Legalese site. The file goes
// straight into the workspace without passing through the model, so a
// working copy of L4 found elsewhere costs no tokens.

import type { AuthProvider } from '../ports.js'

/** What a download needs from the host. */
export interface DownloadDeps {
  /** Credentials for Legalese Cloud. Without them only public files
   *  download. */
  auth?: Pick<AuthProvider, 'getAiAuthHeaders'>
  /** For tests; the global `fetch` otherwise. */
  fetch?: typeof fetch
}

/** Largest file a download takes. */
export const MAX_DOWNLOAD_BYTES = 10 * 1024 * 1024
export const DOWNLOAD_TIMEOUT_MS = 60_000
const MAX_REDIRECTS = 5

const ALLOWED =
  'only from github.com/legalese/commons, legalese.com and its subdomains, and subdomains of legalese.cloud'

/** Whether a copy's `from` is an address rather than a workspace path. */
export function isAddress(from: string): boolean {
  return /^[a-z][a-z0-9+.-]*:\/\//i.test(from.trim())
}

/** Where a download comes from: an address to fetch, or a program a
 *  play.legalese.com link carries itself. */
export type DownloadSource =
  | {
      kind: 'fetch'
      url: string
      /** Send the user's Legalese Cloud credentials. */
      credentials: boolean
      /** The body is a JSON string: a shared play.legalese.com program. */
      json?: boolean
    }
  | { kind: 'text'; text: string }

function inDomain(host: string, domain: string): boolean {
  return host === domain || host.endsWith(`.${domain}`)
}

function refused(url: string): Error {
  return new Error(
    `fs__copy_file can't copy from ${url}: it downloads ${ALLOWED}.`
  )
}

/**
 * Where `raw` may be downloaded from, or an error saying why it can't be.
 * https only, on the default port, without a user name or password.
 * Credentials go only to legalese.cloud's subdomains (deployments, the API
 * host); the bare legalese.cloud serves sign-in and gets nothing.
 */
export function downloadSource(raw: string): DownloadSource {
  let u: URL
  try {
    u = new URL(raw.trim())
  } catch {
    throw new Error(`fs__copy_file: not an address: ${raw}`)
  }
  if (u.protocol !== 'https:' || u.username || u.password || u.port) {
    throw refused(raw)
  }
  const host = u.hostname.toLowerCase()
  const noHash = `${u.origin}${u.pathname}${u.search}`

  if (host === 'github.com' || host === 'www.github.com') {
    const m = /^\/legalese\/commons\/(blob|raw|tree)\/(.+)$/i.exec(u.pathname)
    if (!m) throw refused(raw)
    if (m[1]!.toLowerCase() === 'tree') {
      throw new Error(`${raw} is a folder: copy its files one by one.`)
    }
    return {
      kind: 'fetch',
      url: `https://raw.githubusercontent.com/legalese/commons/${m[2]}`,
      credentials: false,
    }
  }
  if (host === 'raw.githubusercontent.com') {
    if (!/^\/legalese\/commons\/[^/]/i.test(u.pathname)) throw refused(raw)
    return {
      kind: 'fetch',
      url: `${u.origin}${u.pathname}`,
      credentials: false,
    }
  }
  if (host !== 'legalese.cloud' && inDomain(host, 'legalese.cloud')) {
    return { kind: 'fetch', url: noHash, credentials: true }
  }
  if (inDomain(host, 'legalese.com')) {
    if (
      host === 'play.legalese.com' &&
      (u.pathname === '/' || u.pathname === '')
    ) {
      return playSource(u, raw)
    }
    return { kind: 'fetch', url: noHash, credentials: false }
  }
  throw refused(raw)
}

/** The program a play.legalese.com link opens with, read as the editor
 *  reads it: a `#program=` fragment, else `?program=`, else the file `?url=`
 *  links to (if a download may come from there), else the shared program
 *  `?id=` names. */
function playSource(u: URL, raw: string): DownloadSource {
  const decode = (s: string): string => {
    try {
      return decodeURIComponent(s)
    } catch {
      throw new Error(`The program in ${raw} isn't encoded properly.`)
    }
  }
  const fragment = /^#program=(.*)$/s.exec(u.hash)?.[1]
  if (fragment !== undefined) return { kind: 'text', text: decode(fragment) }
  const program = u.searchParams.get('program')
  if (program) return { kind: 'text', text: decode(program) }
  const linked = u.searchParams.get('url')
  if (linked) return downloadSource(linked)
  const id = u.searchParams.get('id')
  if (id) {
    return {
      kind: 'fetch',
      url: `https://play.legalese.com/session?id=${encodeURIComponent(id)}`,
      credentials: false,
      json: true,
    }
  }
  throw new Error(
    `${raw} has no program in it: a shared link has \`?id=\`, \`?url=\`, \`?program=\` or \`#program=\`.`
  )
}

function statusError(status: number, url: string, credentials: boolean): Error {
  if (status === 401 || status === 403) {
    return new Error(
      credentials
        ? `${url} was refused (HTTP ${status}): the user isn't signed in to Legalese Cloud here, or their account may not read it.`
        : `${url} was refused (HTTP ${status}).`
    )
  }
  if (status === 404) return new Error(`${url} was not found (HTTP 404).`)
  return new Error(`${url} failed (HTTP ${status}).`)
}

function tooLarge(url: string): Error {
  return new Error(
    `${url} is larger than ${MAX_DOWNLOAD_BYTES / (1024 * 1024)} MB, too large to copy.`
  )
}

async function readCapped(res: Response, url: string): Promise<Uint8Array> {
  const length = Number(res.headers.get('content-length'))
  if (length > MAX_DOWNLOAD_BYTES) throw tooLarge(url)
  if (!res.body) {
    const bytes = new Uint8Array(await res.arrayBuffer())
    if (bytes.length > MAX_DOWNLOAD_BYTES) throw tooLarge(url)
    return bytes
  }
  const reader = res.body.getReader()
  const parts: Uint8Array[] = []
  let size = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) break
    size += value.length
    if (size > MAX_DOWNLOAD_BYTES) {
      await reader.cancel().catch(() => {})
      throw tooLarge(url)
    }
    parts.push(value)
  }
  const bytes = new Uint8Array(size)
  let at = 0
  for (const p of parts) {
    bytes.set(p, at)
    at += p.length
  }
  return bytes
}

/**
 * The text of the file at `raw`. Redirects are followed only to addresses
 * a download may come from, and each hop's credentials are decided again.
 * A file that isn't UTF-8 text is refused, as a workspace copy refuses it.
 */
export async function downloadText(
  deps: DownloadDeps,
  raw: string
): Promise<string> {
  const doFetch = deps.fetch ?? globalThis.fetch
  const signal = AbortSignal.timeout(DOWNLOAD_TIMEOUT_MS)
  let src = downloadSource(raw)
  for (let hop = 0; ; hop++) {
    if (src.kind === 'text') return src.text
    const headers = src.credentials
      ? ((await deps.auth?.getAiAuthHeaders(src.url)) ?? {})
      : {}
    let res: Response
    try {
      res = await doFetch(src.url, { headers, redirect: 'manual', signal })
    } catch (err) {
      const why = err instanceof Error ? err.message : String(err)
      throw new Error(`${src.url} couldn't be downloaded: ${why}`)
    }
    const location = res.headers.get('location')
    if (res.status >= 300 && res.status < 400 && location) {
      if (hop >= MAX_REDIRECTS) {
        throw new Error(`${src.url} redirected too many times.`)
      }
      const here = src.url
      const next = new URL(location, here).href
      try {
        src = downloadSource(next)
      } catch {
        throw new Error(
          `${here} redirected to ${next}, which fs__copy_file doesn't download from.`
        )
      }
      continue
    }
    // A browser hides where a redirect goes.
    if (res.type === 'opaqueredirect') {
      throw new Error(
        `${src.url} redirects elsewhere, which can't be followed here.`
      )
    }
    if (!res.ok) throw statusError(res.status, src.url, src.credentials)
    const bytes = await readCapped(res, src.url)
    let text: string
    try {
      text = new TextDecoder('utf-8', { fatal: true }).decode(bytes)
    } catch {
      throw new Error(`${raw} is not a text file.`)
    }
    if (text.includes('\u0000')) throw new Error(`${raw} is not a text file.`)
    if (!src.json) return text
    try {
      const program: unknown = JSON.parse(text)
      if (typeof program === 'string') return program
    } catch {
      // Reported below.
    }
    throw new Error(`${src.url} didn't return a program.`)
  }
}
