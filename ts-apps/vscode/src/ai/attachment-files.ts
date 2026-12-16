import {
  DOCX_MEDIA_TYPE,
  MAX_DOCX_BYTES,
  docxToText,
} from '@repo/legalese-agent'

/** Text past which a Word file is refused, and past which it comes
 *  with a note: the model reads about 4 characters a token. */
export const MAX_DOCX_CHARS = 1_000_000
export const SOFT_DOCX_WARN_CHARS = 200_000

export type AttachmentCheck =
  | { ok: true; note?: string }
  | { ok: false; note: string }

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
  let chars: number
  try {
    chars = docxToText(bytes).length
  } catch (err) {
    return {
      ok: false,
      note: `Could not read ${name}: ${err instanceof Error ? err.message : String(err)}.`,
    }
  }
  const tokens = `about ${Math.max(1, Math.round(chars / 4000))}k tokens`
  if (chars > MAX_DOCX_CHARS) {
    return {
      ok: false,
      note: `${name} is ${tokens} of text — more than fits in the model's context window. Attach a copy with only the part you need.`,
    }
  }
  if (chars > SOFT_DOCX_WARN_CHARS) {
    return {
      ok: true,
      note: `${name} is ${tokens} of text — a large slice of the model's context window. Consider attaching only the part you need if the assistant starts missing detail.`,
    }
  }
  return { ok: true }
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
