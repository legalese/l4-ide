/**
 * Word files as text for a host without Node, such as a browser: the
 * text a model reads of an attached .docx, with the same checks. The
 * core entry needs Node, so this one is separate.
 */
import { docxToText } from './docx/docx-text.js'
import { encodingsRestored, utf8Parts } from './docx/encoding.js'
import { DocxError, ZipPackage } from './docx/zip.js'

export {
  DOCX_MEDIA_TYPE,
  checkWordText,
  isDocxAttachment,
  wordAttachmentText,
  type AttachmentCheck,
} from './docx/docx-text.js'
export { DocxError, MAX_DOCX_BYTES } from './docx/zip.js'

/** `docxToText` where the only unzip is the async `DecompressionStream`. */
export async function docxToTextAsync(bytes: Uint8Array): Promise<string> {
  return docxToText(await unpacked(bytes))
}

/** A Word file as folio's editor opens it, and the way back. */
export interface FolioFile {
  /** The file with every XML part that isn't UTF-8 re-encoded, since
   *  folio reads parts as UTF-8 only; the same bytes when there is none. */
  docx: Uint8Array
  /** A file folio saved from `docx`, with each part it left as given
   *  put back in its own encoding. */
  restore(saved: Uint8Array): Promise<Uint8Array>
}

/** Prepares a Word file for folio, which refuses a file with a part in
 *  UTF-16 (document-management systems often write their metadata so). */
export async function forFolio(bytes: Uint8Array): Promise<FolioFile> {
  const zip = await unpacked(bytes)
  const utf8 = utf8Parts(zip)
  if (utf8.size === 0) return { docx: bytes, restore: async (saved) => saved }
  return {
    docx: zip.withParts(utf8),
    restore: async (saved) =>
      encodingsRestored(await unpacked(saved), saved, zip, utf8),
  }
}

/** The package with its markup unpacked, for reading without Node. */
async function unpacked(bytes: Uint8Array): Promise<ZipPackage> {
  const zip = new ZipPackage(bytes, null)
  await zip.unpackMarkup(inflateStream)
  return zip
}

/** A deflated part unpacked by a `DecompressionStream`, refused as soon
 *  as it unpacks to more than the zip says it has. */
async function inflateStream(
  packed: Uint8Array,
  size: number
): Promise<Uint8Array> {
  const stream = new DecompressionStream('deflate-raw')
  const writer = stream.writable.getWriter()
  // Errors surface on the reading side.
  writer.write(packed).catch(() => {})
  writer.close().catch(() => {})
  const reader = stream.readable.getReader()
  const out = new Uint8Array(size)
  let at = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) break
    if (at + value.length > size) {
      await reader.cancel().catch(() => {})
      throw new DocxError('it is not a Word file (the zip is damaged)')
    }
    out.set(value, at)
    at += value.length
  }
  if (at !== size) {
    throw new DocxError('it is not a Word file (the zip is damaged)')
  }
  return out
}
