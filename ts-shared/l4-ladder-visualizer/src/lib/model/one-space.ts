/**
 * White space in L4's text as it is shown. Pure.
 *
 * A label can be written over several lines and is shown on one, with one space for any white
 * space. What stands in quotes is a text, and its spaces are a part of it: "a  b" is not "a b".
 */

/** A name in backticks, or a text in quotes. */
const QUOTED = /(`[^`]*`|"(?:[^"\\]|\\[^])*")/

/** A text on one line, with its spaces. */
export const sameSpaces = (text: string): string =>
  text.replace(/\s*[\n\r\t]\s*/g, ' ')

/** Do this to a label, but for the texts in quotes in it. */
const outsideTexts = (label: string, change: (part: string) => string) =>
  label
    .split(QUOTED)
    .map((part) => (/^"[^]*"$/.test(part) ? sameSpaces(part) : change(part)))
    .join('')
    .trim()

/** With one space for any white space. */
export const oneSpace = (label: string): string =>
  outsideTexts(label, (part) => part.replace(/\s+/g, ' '))

/** A label as the editor shows it: on one line too, and the backticks that quote L4 names go. */
export const displayLabel = (label: string): string =>
  outsideTexts(label, (part) => part.replace(/`/g, '').replace(/\s+/g, ' '))

/** What can be set in lines and joined with one space: a word, or several with more than one
 *  space between them, which are only left in a text. */
export const wordsOf = (text: string): string[] =>
  text.match(/\S+(?:\s{2,}\S+)*/g) ?? []
