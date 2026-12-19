import * as path from 'node:path'
import { promises as fs } from 'node:fs'

/** A file's bytes. */
export async function readFileBytes(fsPath: string): Promise<Uint8Array> {
  return new Uint8Array(await fs.readFile(fsPath))
}

/**
 * Write a new file, making its folder if needed. Fails when anything is
 * at the path already, a link included, so it never replaces a file or
 * writes through a link.
 */
export async function createNewFile(
  fsPath: string,
  bytes: Uint8Array
): Promise<void> {
  await fs.mkdir(path.dirname(fsPath), { recursive: true })
  await fs.writeFile(fsPath, bytes, { flag: 'wx' })
}
