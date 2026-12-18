import { child, elements, isOn, val, type XmlElement } from './xml.js'

interface Level {
  start: number
  format: string
  text: string | null
  /** `w:lvlRestart`: null restarts after any higher level, 0 never. */
  restart: number | null
  legal: boolean
  style?: string
}

interface Num {
  /** The list definition, whose counters every list using it shares. */
  abstract: string
  /** `w:startOverride` by level: Word's "restart numbering". */
  starts: Map<number, number>
  levels: Map<number, Level>
}

interface Style {
  basedOn?: string
  numId?: string
  ilvl?: number
}

const MAX_LEVELS = 9
/** Bounds no real list comes near, so a file can't make a number huge:
 *  the start of a level, and the length of a level's text and of the
 *  number it gives. */
const MAX_START = 32767
const MAX_LEVEL_TEXT = 64
const MAX_LABEL = 64

/**
 * Word's automatic paragraph numbers (the "1.2" or "(a)" Word draws
 * before a paragraph), computed the way Word counts them: one counter
 * set per list definition, shared by the lists that use it; a list
 * that overrides a level's start restarts that level the first time
 * it uses it; deeper levels restart when a higher one moves on, and
 * a list that starts deeper counts the levels above it as used.
 */
export class Numbering {
  private readonly abstracts = new Map<string, XmlElement>()
  private readonly nums = new Map<string, XmlElement>()
  private readonly styles = new Map<string, Style>()
  private readonly numberingStyles = new Map<string, string>()
  private defaultStyle: string | undefined
  private readonly resolved = new Map<string, Num | null>()
  private readonly styleLists = new Map<string, Style | undefined>()
  private readonly counters = new Map<string, Array<number | undefined>>()
  /** `numId:ilvl` pairs already used. */
  private readonly used = new Set<string>()

  constructor(numbering: XmlElement | null, styles: XmlElement | null) {
    for (const a of numbering ? elements(numbering, 'w:abstractNum') : []) {
      const id = a.attrs['w:abstractNumId']
      if (id !== undefined) this.abstracts.set(id, a)
    }
    for (const n of numbering ? elements(numbering, 'w:num') : []) {
      const id = n.attrs['w:numId']
      if (id !== undefined) this.nums.set(id, n)
    }
    for (const s of styles ? elements(styles, 'w:style') : []) {
      const id = s.attrs['w:styleId']
      if (id === undefined) continue
      const numPr = child(child(s, 'w:pPr'), 'w:numPr')
      const ilvl = val(numPr, 'w:ilvl')
      const style: Style = {
        ...(val(s, 'w:basedOn') !== undefined
          ? { basedOn: val(s, 'w:basedOn') }
          : {}),
        ...(val(numPr, 'w:numId') !== undefined
          ? { numId: val(numPr, 'w:numId') }
          : {}),
        ...(ilvl !== undefined ? { ilvl: toInt(ilvl, 0) } : {}),
      }
      if (s.attrs['w:type'] === 'numbering') {
        if (style.numId !== undefined) {
          this.numberingStyles.set(id, style.numId)
        }
        continue
      }
      this.styles.set(id, style)
      if (s.attrs['w:type'] === 'paragraph' && isTrue(s.attrs['w:default'])) {
        this.defaultStyle = id
      }
    }
  }

  /**
   * The number Word shows before a paragraph with these properties,
   * or '' when it has none; moves the counters on. Call it for every
   * paragraph in document order, empty ones too: Word counts them.
   */
  next(pPr: XmlElement | undefined): string {
    const styleId = val(pPr, 'w:pStyle') ?? this.defaultStyle
    const numPr = child(pPr, 'w:numPr')
    const fromStyle = this.styleNumbering(styleId)
    const numId = val(numPr, 'w:numId') ?? fromStyle?.numId
    if (numId === undefined || numId === '0') return ''
    const num = this.num(numId)
    if (!num) return ''
    const direct = val(numPr, 'w:ilvl')
    let ilvl =
      direct !== undefined
        ? toInt(direct, 0)
        : (fromStyle?.ilvl ?? this.levelForStyle(num, styleId) ?? 0)
    ilvl = Math.min(Math.max(ilvl, 0), MAX_LEVELS - 1)
    const level = this.level(num, ilvl)
    if (!level) return ''

    let counts = this.counters.get(num.abstract)
    if (!counts) {
      counts = new Array<number | undefined>(MAX_LEVELS)
      this.counters.set(num.abstract, counts)
    }
    const first = !this.used.has(`${numId}:${ilvl}`)
    if (first) {
      this.used.add(`${numId}:${ilvl}`)
      if (num.starts.has(ilvl)) counts[ilvl] = undefined
    }
    // A list that starts at a deeper level counts the levels above it
    // as used, at their start values, as Word does.
    for (let higher = 0; higher < ilvl; higher++) {
      counts[higher] ??= this.start(num, higher)
    }
    const current = counts[ilvl]
    counts[ilvl] = current === undefined ? this.start(num, ilvl) : current + 1
    for (let deeper = ilvl + 1; deeper < MAX_LEVELS; deeper++) {
      const restart = this.level(num, deeper)?.restart ?? null
      if (restart === null || (restart > 0 && ilvl <= restart - 1)) {
        counts[deeper] = undefined
      }
    }

    if (level.format === 'bullet') return bullet(level.text)
    if (level.text === null) return ''
    const label = level.text
      .replace(/%([1-9])/g, (_, d: string) => {
        const l = Number(d) - 1
        const def = this.level(num, l)
        if (!def) return ''
        const n = counts[l] ?? 0
        const format =
          level.legal && def.format !== 'none' ? 'decimal' : def.format
        return formatNumber(n, format)
      })
      .trim()
    return label.length > MAX_LABEL
      ? `${label.slice(0, MAX_LABEL - 1)}…`
      : label
  }

  private start(num: Num, ilvl: number): number {
    return num.starts.get(ilvl) ?? this.level(num, ilvl)?.start ?? 0
  }

  private level(num: Num, ilvl: number): Level | undefined {
    return num.levels.get(ilvl)
  }

  /** A paragraph style's list, through the styles it's based on: the
   *  list from the nearest style naming one, the level likewise. */
  private styleNumbering(styleId: string | undefined): Style | undefined {
    if (styleId === undefined) return undefined
    if (this.styleLists.has(styleId)) return this.styleLists.get(styleId)
    const found = this.findStyleNumbering(styleId)
    this.styleLists.set(styleId, found)
    return found
  }

  private findStyleNumbering(styleId: string): Style | undefined {
    const visited = new Set<string>()
    let numId: string | undefined
    let ilvl: number | undefined
    let id: string | undefined = styleId
    while (id !== undefined && !visited.has(id)) {
      visited.add(id)
      const s = this.styles.get(id)
      if (!s) break
      ilvl ??= s.ilvl
      if (s.numId !== undefined) {
        numId = s.numId
        break
      }
      id = s.basedOn
    }
    if (numId === undefined) return undefined
    return { numId, ...(ilvl !== undefined ? { ilvl } : {}) }
  }

  private levelForStyle(
    num: Num,
    styleId: string | undefined
  ): number | undefined {
    if (styleId === undefined) return undefined
    for (const [ilvl, level] of num.levels) {
      if (level.style === styleId) return ilvl
    }
    return undefined
  }

  /** A list with its definition resolved, through numbering styles. */
  private num(numId: string): Num | null {
    const cached = this.resolved.get(numId)
    if (cached !== undefined) return cached
    const el = this.nums.get(numId)
    let abstractId = val(el, 'w:abstractNumId')
    let abstract =
      abstractId === undefined ? undefined : this.abstracts.get(abstractId)
    for (let hops = 0; abstract && hops < 4; hops++) {
      const link = val(abstract, 'w:numStyleLink')
      const linkedNum =
        link === undefined ? undefined : this.numberingStyles.get(link)
      if (linkedNum === undefined) break
      abstractId = val(this.nums.get(linkedNum), 'w:abstractNumId')
      abstract =
        abstractId === undefined ? undefined : this.abstracts.get(abstractId)
    }
    if (!el || !abstract || abstractId === undefined) {
      this.resolved.set(numId, null)
      return null
    }
    const levels = new Map<number, Level>()
    for (const l of elements(abstract, 'w:lvl')) {
      const ilvl = toInt(l.attrs['w:ilvl'], 0)
      if (ilvl >= 0 && ilvl < MAX_LEVELS) levels.set(ilvl, readLevel(l))
    }
    const starts = new Map<number, number>()
    for (const o of elements(el, 'w:lvlOverride')) {
      const ilvl = toInt(o.attrs['w:ilvl'], 0)
      if (ilvl < 0 || ilvl >= MAX_LEVELS) continue
      const replaced = child(o, 'w:lvl')
      if (replaced) levels.set(ilvl, readLevel(replaced))
      const start = val(o, 'w:startOverride')
      if (start !== undefined) starts.set(ilvl, toStart(start))
    }
    const num: Num = { abstract: abstractId, starts, levels }
    this.resolved.set(numId, num)
    return num
  }
}

function readLevel(l: XmlElement): Level {
  // A custom format sits in mc:AlternateContent with a plain fallback.
  const format =
    val(l, 'w:numFmt') ??
    val(child(child(l, 'mc:AlternateContent'), 'mc:Fallback'), 'w:numFmt') ??
    'decimal'
  const restart = val(l, 'w:lvlRestart')
  const style = val(l, 'w:pStyle')
  return {
    start: toStart(val(l, 'w:start')),
    format,
    text: val(l, 'w:lvlText')?.slice(0, MAX_LEVEL_TEXT) ?? null,
    restart: restart === undefined ? null : toInt(restart, 0),
    legal: isOn(l, 'w:isLgl'),
    ...(style !== undefined ? { style } : {}),
  }
}

function bullet(text: string | null): string {
  const t = (text ?? '').trim()
  // Symbol and Wingdings bullets are private-use characters.
  return t === '' || /[-]/.test(t) ? '•' : t
}

/** A counter in one of Word's number formats. */
export function formatNumber(n: number, format: string): string {
  switch (format) {
    case 'none':
      return ''
    case 'decimalZero':
      return n >= 0 && n < 10 ? `0${n}` : String(n)
    case 'upperRoman':
      return roman(n)
    case 'lowerRoman':
      return roman(n).toLowerCase()
    case 'upperLetter':
      return letters(n)
    case 'lowerLetter':
      return letters(n).toLowerCase()
    case 'ordinal':
      return ordinal(n)
    default:
      return String(n)
  }
}

function roman(n: number): string {
  if (n <= 0 || n >= 4000) return String(n)
  const table: Array<[number, string]> = [
    [1000, 'M'],
    [900, 'CM'],
    [500, 'D'],
    [400, 'CD'],
    [100, 'C'],
    [90, 'XC'],
    [50, 'L'],
    [40, 'XL'],
    [10, 'X'],
    [9, 'IX'],
    [5, 'V'],
    [4, 'IV'],
    [1, 'I'],
  ]
  let out = ''
  for (const [v, s] of table) {
    while (n >= v) {
      out += s
      n -= v
    }
  }
  return out
}

/** Word's letters: A…Z, then AA, BB, … ZZ, then AAA; digits past 32
 *  letters, which no real list reaches. */
function letters(n: number): string {
  const times = Math.floor((n - 1) / 26) + 1
  if (n <= 0 || times > 32) return String(n)
  return String.fromCharCode(65 + ((n - 1) % 26)).repeat(times)
}

function ordinal(n: number): string {
  const tens = n % 100
  const suffix =
    tens >= 11 && tens <= 13 ? 'th' : (['th', 'st', 'nd', 'rd'][n % 10] ?? 'th')
  return `${n}${suffix}`
}

function toStart(s: string | undefined): number {
  return Math.min(Math.max(toInt(s, 0), 0), MAX_START)
}

function toInt(s: string | undefined, fallback: number): number {
  if (s === undefined) return fallback
  const n = parseInt(s, 10)
  return Number.isFinite(n) ? n : fallback
}

function isTrue(s: string | undefined): boolean {
  return s !== undefined && /^(1|true|on)$/i.test(s)
}
