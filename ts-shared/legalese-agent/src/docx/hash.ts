import { createHash } from 'node:crypto'

export function sha256(b: Uint8Array): string {
  return createHash('sha256').update(b).digest('hex')
}
