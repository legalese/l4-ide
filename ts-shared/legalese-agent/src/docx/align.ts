import { normText } from './wml.js'

/**
 * Pair two lists of the same document's paragraphs, read by different
 * libraries, by their text in order. Returns, for each entry of `a`, the
 * index in `b` it pairs with (or `undefined`). Entries that don't match
 * exactly are paired by the first 40 characters when they sit between
 * matched neighbours.
 */
export function alignByText(
  a: readonly string[],
  b: readonly string[],
  window = 60
): Array<number | undefined> {
  const ka = a.map(key)
  const kb = b.map(key)
  const out: Array<number | undefined> = new Array(a.length).fill(undefined)
  let i = 0
  let j = 0
  while (i < a.length && j < b.length) {
    if (ka[i] === kb[j]) {
      out[i++] = j++
      continue
    }
    // The nearest exact match ahead, closest first.
    let best: [number, number] | null = null
    for (let d = 1; d <= window && !best; d++) {
      for (let x = 0; x <= d; x++) {
        const ii = i + x
        const jj = j + d - x
        if (
          ii < a.length &&
          jj < b.length &&
          ka[ii] !== '' &&
          ka[ii] === kb[jj]
        ) {
          best = [ii, jj]
          break
        }
      }
    }
    if (best) {
      i = best[0]
      j = best[1]
      continue
    }
    const pa = ka[i]?.slice(0, 40) ?? ''
    if (pa !== '' && pa === kb[j]?.slice(0, 40)) out[i] = j
    i++
    j++
  }
  return out
}

function key(s: string): string {
  return normText(s)
}
