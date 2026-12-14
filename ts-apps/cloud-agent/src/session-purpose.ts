/**
 * What a session is for (`kind` and `options` in `session.json`), sent
 * to the AI service with every request beside `X-Legalese-Session`, so it
 * can fit the prompt and the tools to the session. The service reads them
 * only from a session's own agent key.
 */
import type { SessionFile } from '@repo/legalese-agent/protocol'

export const SESSION_KIND_HEADER = 'X-Legalese-Session-Kind'
/** Names of the options that are on (`true`), comma-separated. */
export const SESSION_OPTIONS_HEADER = 'X-Legalese-Session-Options'

export function purposeHeaders(
  session: Pick<SessionFile, 'kind' | 'options'>
): Record<string, string> {
  const headers: Record<string, string> = {}
  if (session.kind) headers[SESSION_KIND_HEADER] = session.kind
  const on = Object.entries(session.options ?? {})
    .filter(([, value]) => value === true)
    .map(([key]) => key)
  if (on.length > 0) headers[SESSION_OPTIONS_HEADER] = on.join(',')
  return headers
}
