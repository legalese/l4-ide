import {
  DOCX_MEDIA_TYPE,
  MAX_DOCX_BYTES,
  checkWordText,
  docxToText,
  type AttachmentCheck,
} from '@repo/legalese-agent'

/**
 * Whether a Word file can be attached. The model gets its text, not
 * the file, so it is sized by that text; the byte cap is only the
 * reader's own.
 */
export function checkWordAttachment(
  name: string,
  bytes: Uint8Array
): AttachmentCheck {
  if (bytes.byteLength > MAX_DOCX_BYTES) {
    return {
      ok: false,
      note: `${name} is ${megabytes(bytes.byteLength)} MB — Word files are capped at ${megabytes(MAX_DOCX_BYTES)} MB. Attach a copy with only the part you need.`,
    }
  }
  try {
    return checkWordText(name, docxToText(bytes).length)
  } catch (err) {
    return {
      ok: false,
      note: `Could not read ${name}: ${err instanceof Error ? err.message : String(err)}.`,
    }
  }
}

/**
 * The name a previewed attachment is saved under: its own last path
 * segment, ending in the extension of the type it was checked as, so
 * the app that opens it is chosen for that type and not by its name.
 */
export function previewFileName(name: string, mediaType: string): string {
  const base = name.split(/[\\/]/).pop()?.trim() || 'attachment'
  const ext =
    mediaType === DOCX_MEDIA_TYPE
      ? '.docx'
      : mediaType === 'application/pdf'
        ? '.pdf'
        : ''
  return ext && !base.toLowerCase().endsWith(ext) ? `${base}${ext}` : base
}

function megabytes(n: number): string {
  const mb = n / 1024 / 1024
  return Number.isInteger(mb) ? String(mb) : mb.toFixed(1)
}
