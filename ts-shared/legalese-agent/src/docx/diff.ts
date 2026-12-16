/** A run of the old list (`a`) and the new list (`b`) that differ. */
export interface Hunk {
  /** `a[aStart, aEnd)` became `b[bStart, bEnd)`. */
  aStart: number
  aEnd: number
  bStart: number
  bEnd: number
}

/**
 * The places where two lists differ, by Myers' O(ND) algorithm on whole
 * entries. Returns `null` when they differ in more than `maxEdits`
 * entries, inserted and deleted together.
 */
export function diffLists(
  a: readonly string[],
  b: readonly string[],
  maxEdits = 4000
): Hunk[] | null {
  // Common head and tail first: most of a document is unchanged.
  let head = 0
  while (head < a.length && head < b.length && a[head] === b[head]) head++
  let tail = 0
  while (
    tail < a.length - head &&
    tail < b.length - head &&
    a[a.length - 1 - tail] === b[b.length - 1 - tail]
  ) {
    tail++
  }
  const A = a.slice(head, a.length - tail)
  const B = b.slice(head, b.length - tail)
  const n = A.length
  const m = B.length
  if (n === 0 && m === 0) return []
  const max = Math.min(n + m, maxEdits)
  const offset = max + 1
  let v = new Int32Array(2 * max + 3)
  const trace: Int32Array[] = []
  let found = -1
  for (let d = 0; d <= max && found < 0; d++) {
    trace.push(v.slice())
    const next = v.slice()
    for (let k = -d; k <= d; k += 2) {
      let x: number
      if (
        k === -d ||
        (k !== d && (v[offset + k - 1] ?? 0) < (v[offset + k + 1] ?? 0))
      ) {
        x = v[offset + k + 1] ?? 0
      } else {
        x = (v[offset + k - 1] ?? 0) + 1
      }
      let y = x - k
      while (x < n && y < m && A[x] === B[y]) {
        x++
        y++
      }
      next[offset + k] = x
      if (x >= n && y >= m) {
        found = d
        break
      }
    }
    v = next
  }
  if (found < 0) return null
  trace.push(v)

  // Walk back through the trace to list the edits.
  type Edit = { a: number; b: number; del: boolean }
  const edits: Edit[] = []
  let x = n
  let y = m
  for (let d = found; d > 0; d--) {
    const vd = trace[d] ?? v
    const k = x - y
    let prevK: number
    if (
      k === -d ||
      (k !== d && (vd[offset + k - 1] ?? 0) < (vd[offset + k + 1] ?? 0))
    ) {
      prevK = k + 1
    } else {
      prevK = k - 1
    }
    const prevX = vd[offset + prevK] ?? 0
    const prevY = prevX - prevK
    while (x > prevX && y > prevY) {
      x--
      y--
    }
    if (x === prevX) edits.push({ a: x, b: prevY, del: false })
    else edits.push({ a: prevX, b: y, del: true })
    x = prevX
    y = prevY
  }
  edits.reverse()

  // Group neighbouring edits into hunks.
  const hunks: Hunk[] = []
  for (const e of edits) {
    const aLen = e.del ? 1 : 0
    const bLen = e.del ? 0 : 1
    const last = hunks[hunks.length - 1]
    if (last && last.aEnd === head + e.a && last.bEnd === head + e.b) {
      last.aEnd += aLen
      last.bEnd += bLen
    } else {
      hunks.push({
        aStart: head + e.a,
        aEnd: head + e.a + aLen,
        bStart: head + e.b,
        bEnd: head + e.b + bLen,
      })
    }
  }
  return hunks
}
