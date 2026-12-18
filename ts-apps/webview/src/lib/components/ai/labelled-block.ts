/**
 * A prompt can start with text meant for the model only, in a tag with
 * a `label` (only at the start: whitespace before it, nothing else):
 *
 *   <instructions label="Contract review">
 *   …
 *   </instructions>
 *
 *   The user's own words.
 *
 * The bubble shows the label as a chip in place of the block, and the
 * words after it.
 */
export function splitLabelledBlock(
  text: string
): { label: string; rest: string } | null {
  const open = /^\s*<([A-Za-z][\w.-]*)(\s[^>]*)?>/.exec(text)
  if (!open) return null
  const label = /\slabel="([^"]*)"/.exec(open[2] ?? '')?.[1]
  if (!label?.trim()) return null
  const close = `</${open[1]}>`
  const end = text.indexOf(close, open[0].length)
  if (end < 0) return null
  return {
    label: unescape(label.trim()),
    rest: text.slice(end + close.length).replace(/^\s*\n/, ''),
  }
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
