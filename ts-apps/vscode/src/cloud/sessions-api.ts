/**
 * Client for the Sessions API. Every call carries
 * the access token; a 401 refreshes it once and retries. Errors
 * come back as {@link SessionsApiError} with the `{ error }` code.
 *
 * No `vscode` import (unit-tested with a stubbed fetch).
 */
import {
  ProtocolError,
  ULID_RE,
  addFilesRequest,
  addFilesResponse,
  apiError,
  clientCommand,
  createSessionRequest,
  createSessionResponse,
  formatEventsQuery,
  getSessionResponse,
  listSessionsResponse,
  parseEventStream,
  postCommandResponse,
  sessionStateResponse,
  type AddFilesRequest,
  type AddFilesResponse,
  type Check,
  type ClientCommandPayload,
  type CreateSessionRequest,
  type CreateSessionResponse,
  type EventStreamError,
  type EventStreamRequest,
  type EventStreamResponse,
  type GetSessionResponse,
  type ListSessionsResponse,
  type PostCommandResponse,
  type PresignedUpload,
  type SessionState,
} from '@repo/legalese-agent/protocol'
import { isLegaleseCloudUrl } from '../legalese-cloud-url.js'
import type { FetchFn } from './cloud-api.js'

export class SessionsApiError extends Error {
  constructor(
    readonly status: number,
    /** The `{ error }` code, e.g. `too_many_sessions`, `not_found`. */
    readonly code: string,
    message?: string
  ) {
    super(message ?? describeSessionsApiError(status, code))
    this.name = 'SessionsApiError'
  }
}

/** 409 `no_commits_yet` (git before the first turn is committed). */
export const NO_COMMITS_YET_MESSAGE =
  "Available after the first turn: the session's files can be cloned once its first turn has been committed."

/** 404 `not_found`: the session was deleted, or it belongs to another
 *  organisation than the one signed in. Each organisation has its own
 *  cloud sessions, so the API can't tell the two apart. */
export const NOT_FOUND_MESSAGE =
  'This cloud session was not found. It was deleted, or it belongs to another organisation: switch organisation in Legalese Cloud to open it.'

/** A user-facing sentence for a Sessions API error. `code` is a plain
 *  string: servers may send codes this client's protocol doesn't list. */
export function describeSessionsApiError(status: number, code: string): string {
  switch (code) {
    case 'too_many_sessions':
      return 'Too many cloud sessions are running. Stop one and try again.'
    case 'start_failed':
      return 'The cloud session could not start. Try again in a minute.'
    case 'unavailable':
      return 'Cloud sessions are temporarily unavailable. Try again later.'
    case 'not_initialized':
      return 'The cloud session was not set up completely. Start a new one.'
    case 'no_commits_yet':
      return NO_COMMITS_YET_MESSAGE
    case 'invalid_seed':
      return 'The files for the cloud session were rejected.'
    case 'too_large':
      return 'The upload is too large for a cloud session.'
    case 'not_found':
      return NOT_FOUND_MESSAGE
    case 'unauthenticated':
      return 'Sign in to Legalese Cloud to use cloud sessions.'
    case 'forbidden':
      return 'Your account is not allowed to use cloud sessions.'
    case 'session_live':
      return 'The cloud session is running. Stop it before archiving it.'
    default:
      return `Cloud sessions request failed (HTTP ${status}${code ? `, ${code}` : ''}).`
  }
}

/** A base URL that isn't Legalese Cloud (the client refuses it). */
export const CLOUD_API_URL_MESSAGE =
  'Cloud sessions only talk to Legalese Cloud (https://….legalese.cloud).'

/** An id for a URL path: a ULID, as every id the API hands out. */
function pathId(sid: string): string {
  if (!ULID_RE.test(sid)) {
    throw new SessionsApiError(0, 'not_found', NOT_FOUND_MESSAGE)
  }
  return sid
}

export interface SessionsApiDeps {
  /** The Sessions API's base URL; '' = off. */
  baseUrl: () => string
  /** Access token; `force` bypasses the cache. */
  getAccessToken: (opts?: { force?: boolean }) => Promise<string>
  fetch?: FetchFn
}

const REQUEST_TIMEOUT_MS = 30_000
const UPLOAD_TIMEOUT_MS = 10 * 60_000

/** The subset of the client the session manager uses (tests fake it). */
export interface SessionsApi {
  createSession(req: CreateSessionRequest): Promise<CreateSessionResponse>
  upload(target: PresignedUpload, body: Uint8Array): Promise<void>
  initSession(sid: string): Promise<SessionState>
  listSessions(): Promise<ListSessionsResponse>
  getSession(sid: string): Promise<GetSessionResponse>
  startSession(sid: string, agentKey: string): Promise<SessionState>
  postCommand(
    sid: string,
    command: ClientCommandPayload
  ): Promise<PostCommandResponse>
  stopSession(sid: string): Promise<SessionState>
  /** Add files mid-session: pre-signed PUTs for a batch… */
  addFiles(sid: string, req: AddFilesRequest): Promise<AddFilesResponse>
  /** …then queue it for the harness (`add-files`). */
  commitFiles(sid: string, batchId: string): Promise<PostCommandResponse>
  /** `DELETE /sessions/:sid` answers 204 at once (the server cleans up
   *  later), also while the session's task is still running. */
  deleteSession(sid: string): Promise<void>
  /** `PATCH /sessions/:sid`: a new title for the session. */
  renameSession(sid: string, title: string): Promise<void>
  /** `PATCH /sessions/:sid`: archive or unarchive it (409
   *  `session_live` while its state is live). */
  archiveSession(sid: string, archived: boolean): Promise<void>
  getEvents(
    streams: EventStreamRequest[]
  ): Promise<{ streams: Array<EventStreamResponse | EventStreamError> }>
}

export class SessionsApiClient implements SessionsApi {
  private readonly fetchFn: FetchFn

  constructor(private readonly deps: SessionsApiDeps) {
    this.fetchFn = deps.fetch ?? fetch
  }

  /** Base URL without a trailing slash; throws when the feature is off,
   *  or the URL isn't Legalese Cloud: the access token goes only to
   *  `https://*.legalese.cloud`, whatever the setting says. */
  base(): string {
    const url = this.deps.baseUrl().trim().replace(/\/+$/, '')
    if (!url)
      throw new SessionsApiError(
        0,
        'disabled',
        'Cloud sessions are not configured.'
      )
    if (!isLegaleseCloudUrl(url))
      throw new SessionsApiError(0, 'disabled', CLOUD_API_URL_MESSAGE)
    return url
  }

  /** `<Sessions API>/git/<sid>.git`. */
  gitUrl(sid: string): string {
    return `${this.base()}/git/${pathId(sid)}.git`
  }

  private async request<T>(
    method: string,
    path: string,
    check: Check<T> | null,
    body?: unknown
  ): Promise<T> {
    const url = `${this.base()}${path}`
    const send = async (force: boolean): Promise<Response> => {
      const token = await this.deps.getAccessToken({ force })
      return this.fetchFn(url, {
        method,
        headers: {
          Authorization: `Bearer ${token}`,
          ...(body !== undefined ? { 'Content-Type': 'application/json' } : {}),
        },
        body: body !== undefined ? JSON.stringify(body) : undefined,
        signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      })
    }
    let res = await send(false)
    if (res.status === 401) res = await send(true)
    if (!res.ok) {
      let code = ''
      try {
        code = apiError(await res.json(), 'error').error
      } catch {
        // not a JSON error body
      }
      throw new SessionsApiError(res.status, code)
    }
    if (check === null) return undefined as T
    try {
      return check(await res.json(), 'response')
    } catch (err) {
      if (err instanceof ProtocolError || err instanceof SyntaxError) {
        throw new SessionsApiError(
          res.status,
          'bad_response',
          `Unexpected response from the Sessions API (${err.message}).`
        )
      }
      throw err
    }
  }

  async createSession(
    req: CreateSessionRequest
  ): Promise<CreateSessionResponse> {
    return this.request(
      'POST',
      '/sessions',
      createSessionResponse,
      createSessionRequest(req, 'request')
    )
  }

  /** PUT to a pre-signed inbox URL with the headers it came with. */
  async upload(target: PresignedUpload, body: Uint8Array): Promise<void> {
    if (target.maxBytes !== undefined && body.byteLength > target.maxBytes) {
      throw new SessionsApiError(413, 'too_large')
    }
    const res = await this.fetchFn(target.url, {
      method: target.method,
      headers: target.headers,
      body,
      signal: AbortSignal.timeout(UPLOAD_TIMEOUT_MS),
    })
    if (!res.ok) {
      throw new SessionsApiError(
        res.status,
        'upload_failed',
        `Uploading to the cloud session failed (HTTP ${res.status}).`
      )
    }
  }

  async initSession(sid: string): Promise<SessionState> {
    return (
      await this.request(
        'POST',
        `/sessions/${pathId(sid)}/init`,
        sessionStateResponse,
        {}
      )
    ).state
  }

  async listSessions(): Promise<ListSessionsResponse> {
    return this.request('GET', '/sessions', listSessionsResponse)
  }

  async getSession(sid: string): Promise<GetSessionResponse> {
    return this.request('GET', `/sessions/${pathId(sid)}`, getSessionResponse)
  }

  async startSession(sid: string, agentKey: string): Promise<SessionState> {
    return (
      await this.request(
        'POST',
        `/sessions/${pathId(sid)}/start`,
        sessionStateResponse,
        {
          agentKey,
        }
      )
    ).state
  }

  async postCommand(
    sid: string,
    command: ClientCommandPayload
  ): Promise<PostCommandResponse> {
    return this.request(
      'POST',
      `/sessions/${pathId(sid)}/commands`,
      postCommandResponse,
      clientCommand(command, 'command')
    )
  }

  async addFiles(sid: string, req: AddFilesRequest): Promise<AddFilesResponse> {
    return this.request(
      'POST',
      `/sessions/${pathId(sid)}/files`,
      addFilesResponse,
      addFilesRequest(req, 'request')
    )
  }

  async commitFiles(
    sid: string,
    batchId: string
  ): Promise<PostCommandResponse> {
    return this.request(
      'POST',
      `/sessions/${pathId(sid)}/files/${pathId(batchId)}/commit`,
      postCommandResponse
    )
  }

  async stopSession(sid: string): Promise<SessionState> {
    return (
      await this.request(
        'POST',
        `/sessions/${pathId(sid)}/stop`,
        sessionStateResponse,
        {}
      )
    ).state
  }

  async renameSession(sid: string, title: string): Promise<void> {
    await this.request('PATCH', `/sessions/${pathId(sid)}`, null, { title })
  }

  async archiveSession(sid: string, archived: boolean): Promise<void> {
    await this.request('PATCH', `/sessions/${pathId(sid)}`, null, { archived })
  }

  async deleteSession(sid: string): Promise<void> {
    await this.request('DELETE', `/sessions/${pathId(sid)}`, null)
  }

  /**
   * `GET /events` for up to 10 sessions. Invalid events are dropped
   * per session (one bad line mustn't stall the view); a malformed
   * envelope fails the call.
   */
  async getEvents(
    streams: EventStreamRequest[]
  ): Promise<{ streams: Array<EventStreamResponse | EventStreamError> }> {
    const raw = await this.request(
      'GET',
      `/events?${formatEventsQuery(streams)}`,
      (v, path) => {
        // Validate the outer shape only; events are checked leniently.
        const sessions = (v as { sessions?: unknown })?.sessions
        if (!Array.isArray(sessions)) {
          throw new ProtocolError('expected sessions', path)
        }
        return sessions as unknown[]
      }
    )
    return { streams: raw.map((s) => parseEventStream(s).stream) }
  }
}
