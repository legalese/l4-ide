/**
 * What a session is for (`kind` in `session.json`), sent to the AI service
 * with every request beside `X-Legalese-Session`, so it can fit the prompt
 * to the session. The service reads it only from a session's own agent key.
 */
import type { SessionFile } from '@repo/legalese-agent/protocol'

export const SESSION_KIND_HEADER = 'X-Legalese-Session-Kind'

export function purposeHeaders(
  session: Pick<SessionFile, 'kind' | 'options'>
): Record<string, string> {
  return session.kind ? { [SESSION_KIND_HEADER]: session.kind } : {}
}
