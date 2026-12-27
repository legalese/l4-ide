/**
 * A prompt can start with text meant for the model only, in a tag
 * (only at the start: whitespace before it, nothing else):
 *
 *   <instructions label="Contract review">
 *   …
 *   </instructions>
 *
 *   The user's own words.
 *
 * The bubble shows a pill in place of the block, named by its `label`
 * or, without one, by the tag ("instructions"), and the words after it.
 */
export interface LeadingBlock {
  /** The XML tag, such as `review-instructions`. */
  tag: string
  /** What the pill says. */
  label: string
  /** What the model reads. */
  text: string
}

/** A prompt of the block and the user's words. */
export function withLeadingBlock(block: LeadingBlock, words: string): string {
  return `<${block.tag} label="${escape(block.label)}">\n${block.text}\n</${block.tag}>\n\n${words}`
}

export function splitLeadingBlock(
  text: string
): { label: string; rest: string } | null {
  const open = /^\s*<([A-Za-z][\w.-]*)(\s[^>]*)?>/.exec(text)
  if (!open) return null
  const close = `</${open[1]}>`
  const end = text.indexOf(close, open[0].length)
  if (end < 0) return null
  const label = /\slabel="([^"]*)"/.exec(open[2] ?? '')?.[1]?.trim()
  return {
    label: label ? unescape(label) : open[1]!,
    rest: text.slice(end + close.length).replace(/^\s*\n/, ''),
  }
}

/** The user's own words in a prompt, to name a conversation by; the
 *  block's label when it has none. */
export function promptWords(text: string): string {
  const block = splitLeadingBlock(text)
  return block ? block.rest.trim() || block.label : text
}

const ENTITIES: Record<string, string> = {
  amp: '&',
  lt: '<',
  gt: '>',
  quot: '"',
  apos: "'",
}

function unescape(s: string): string {
  return s.replace(/&(amp|lt|gt|quot|apos);/g, (_, e: string) => ENTITIES[e]!)
}

function escape(s: string): string {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
}
