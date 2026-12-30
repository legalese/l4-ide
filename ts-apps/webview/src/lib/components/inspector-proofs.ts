/**
 * When the Inspector re-proves the `#ASSERT`s it tracks.
 *
 * Each check of a file marks its tracked sections. Once the checks stop for
 * `delayMs`, the marked sections are proved, but only while the Inspector is
 * on screen: its tab chosen and the sidebar shown. Sections marked while it
 * is hidden are proved as soon as it shows again. The server answers an
 * `#ASSERT` an edit left as it was from what it proved before, so only an
 * edit to the assertion, or to what it reads, starts a solver. (Axeyum is the
 * exception, where the user's settings have it asked: the server does not keep
 * its answers, so each edit asks it again.)
 */
export class ProofScheduler<K> {
  private readonly due = new Set<K>()
  private timer: ReturnType<typeof setTimeout> | undefined
  private active = false

  constructor(
    private readonly delayMs: number,
    private readonly prove: (key: K) => void
  ) {}

  /** Sections a check of their file has just updated. */
  mark(keys: Iterable<K>): void {
    for (const key of keys) this.due.add(key)
    if (this.active && this.due.size > 0) this.restart()
  }

  /** A section just added: proved at once if the Inspector is on screen. */
  now(key: K): void {
    this.due.add(key)
    if (this.active) this.flush()
  }

  /** A section that is gone. */
  forget(key: K): void {
    this.due.delete(key)
  }

  /** Whether the Inspector is on screen. */
  setActive(active: boolean): void {
    if (active === this.active) return
    this.active = active
    if (active) this.flush()
    else this.stop()
  }

  dispose(): void {
    this.stop()
    this.due.clear()
  }

  private restart(): void {
    this.stop()
    this.timer = setTimeout(() => {
      this.timer = undefined
      this.flush()
    }, this.delayMs)
  }

  private stop(): void {
    if (this.timer !== undefined) clearTimeout(this.timer)
    this.timer = undefined
  }

  private flush(): void {
    this.stop()
    const keys = [...this.due]
    this.due.clear()
    for (const key of keys) this.prove(key)
  }
}

/** Whether a tracked section is an `#ASSERT`, from its source. */
export function isAssertion(body: string): boolean {
  for (const line of body.split(/\r?\n/)) {
    const t = line.trim()
    if (t.length > 0) return /^#ASSERT\b/.test(t)
  }
  return false
}

/** How a verdict colours its section: proved as a pass, refuted and DEFECT
 *  as a failure, partial and unknown as neither, and so vacuous (an older
 *  server's word) and any word this version does not know. */
export function verdictSuccess(verdict: string): boolean | null {
  if (verdict === 'proved') return true
  if (verdict === 'refuted' || verdict === 'DEFECT') return false
  return null
}
