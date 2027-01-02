import type { Font, Measure } from './look.js'

/** Text widths in the type faces the stylesheets use, in the fonts of an element of a pane
 *  (`.l4-pane`). */
export function measureIn(el: HTMLElement): Measure {
  const style = getComputedStyle(el)
  const family = style.fontFamily || 'sans-serif'
  const code =
    style.getPropertyValue('--ladder-code-font').trim() || 'monospace'
  const ctx = document.createElement('canvas').getContext('2d')!
  const faces: Record<Font, string> = {
    text: `13px ${family}`,
    pre: `11px ${family}`,
    chip: `600 12px ${family}`,
    bind: `12px ${family}`,
    small: `11px ${family}`,
    tab: `600 11px ${family}`,
    subj: `600 12px ${family}`,
    code: `12px ${code}`,
    bold: `600 13px ${family}`,
    key: `700 11px ${family}`,
  }
  const cache = new Map<string, number>()
  return (text, font) => {
    const key = `${font}\u0000${text}`
    let w = cache.get(key)
    if (w === undefined) {
      ctx.font = faces[font]
      w = ctx.measureText(text).width
      cache.set(key, w)
    }
    return w
  }
}
