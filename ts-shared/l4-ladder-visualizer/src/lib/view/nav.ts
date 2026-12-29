/**
 * Arrow-key movement between boxes: the nearest box in the arrow's direction, preferring one
 * in line with the current box. Pure, so it is tested without a browser.
 */
export interface NavBox {
  readonly id: string
  readonly x: number
  readonly y: number
  readonly width: number
  readonly height: number
}

export type NavDirection = 'left' | 'right' | 'up' | 'down'

export function nextBox(
  boxes: readonly NavBox[],
  fromId: string | undefined,
  dir: NavDirection
): string | undefined {
  const from = boxes.find((b) => b.id === fromId)
  if (!from) {
    // nothing focused yet: start at the leftmost box, top first
    const first = [...boxes].sort((a, b) => a.x - b.x || a.y - b.y)[0]
    return first?.id
  }
  const cx = from.x + from.width / 2
  const cy = from.y + from.height / 2
  let best: { id: string; score: number } | undefined
  for (const b of boxes) {
    if (b.id === from.id) continue
    const bx = b.x + b.width / 2
    const by = b.y + b.height / 2
    const along =
      dir === 'right'
        ? bx - cx
        : dir === 'left'
          ? cx - bx
          : dir === 'down'
            ? by - cy
            : cy - by
    if (along <= 1) continue
    const across =
      dir === 'left' || dir === 'right' ? Math.abs(by - cy) : Math.abs(bx - cx)
    const score = along + 2 * across
    if (!best || score < best.score) best = { id: b.id, score }
  }
  return best?.id
}

/**
 * Whether a click ends a drag: the pointer went down more than `slop` pixels away. A click
 * that comes from the keyboard (Enter or Space on a button) has `detail` 0 and no position,
 * so it is never one.
 */
export function endsDrag(
  down: { readonly x: number; readonly y: number } | null,
  click: { readonly x: number; readonly y: number; readonly detail: number },
  slop: number
): boolean {
  if (click.detail === 0) return false
  return (
    !!down &&
    (Math.abs(click.x - down.x) > slop || Math.abs(click.y - down.y) > slop)
  )
}
