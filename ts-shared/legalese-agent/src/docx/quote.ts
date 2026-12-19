export type QuoteMatch =
  | { ok: true; text: string; index: number }
  | { ok: false; reason: 'missing' | 'ambiguous'; count: number }

/**
 * Where the quoted words are in a paragraph's text: the exact words, or
 * failing that the one place that matches them with any white space for
 * a space and straight or curly quotes and any dash alike (the model reads
 * the text with tabs shown as spaces). The match must be the only one.
 */
export function findQuote(text: string, quote: string): QuoteMatch {
  if (quote === '') return { ok: false, reason: 'missing', count: 0 }
  const exact = occurrences(text, quote)
  if (exact.length === 1) return { ok: true, text: quote, index: exact[0]! }
  if (exact.length > 1) {
    return { ok: false, reason: 'ambiguous', count: exact.length }
  }
  const re = new RegExp(loosePattern(quote.trim()), 'g')
  const found = [...text.matchAll(re)]
  if (found.length === 1) {
    const m = found[0]!
    return { ok: true, text: m[0], index: m.index }
  }
  return found.length > 1
    ? { ok: false, reason: 'ambiguous', count: found.length }
    : { ok: false, reason: 'missing', count: 0 }
}

function occurrences(text: string, part: string): number[] {
  const out: number[] = []
  for (let i = text.indexOf(part); i >= 0; i = text.indexOf(part, i + 1)) {
    out.push(i)
  }
  return out
}

const SPECIAL_RE = /[.*+?^${}()|[\]\\]/g

function loosePattern(quote: string): string {
  let out = ''
  for (const ch of quote) {
    if (/[\s\u00a0]/.test(ch)) {
      if (!out.endsWith('[\\s\\u00a0]+')) out += '[\\s\\u00a0]+'
    } else if (/['\u2018\u2019]/.test(ch)) out += "['\\u2018\\u2019]"
    else if (/["\u201c\u201d]/.test(ch)) out += '["\\u201c\\u201d]'
    else if (/[-\u2010-\u2015]/.test(ch)) out += '[-\\u2010-\\u2015]'
    else out += ch.replace(SPECIAL_RE, '\\$&')
  }
  return out
}
