/**
 * Word files as text for a host without Node, such as a browser: the
 * text a model reads of an attached .docx, with the same checks. The
 * core entry needs Node, so this one is separate.
 */
import { docxToText } from './docx/docx-text.js'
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
  const zip = new ZipPackage(bytes, null)
  await zip.unpackMarkup(inflateStream)
  return docxToText(zip)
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
