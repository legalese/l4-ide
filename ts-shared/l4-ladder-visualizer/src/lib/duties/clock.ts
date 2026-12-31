/**
 * The clock of a contract is a number in L4. What kind of number it is (a date, a time, both,
 * or just a number) is read off the file by the language server; this turns it into text and
 * back, with the serial numbers of DATE_SERIAL, TIME_SERIAL and DATETIME_SERIAL.
 */
import type { DutyClock } from 'jl4-client-rpc'

export type ClockKind = DutyClock['kind']

/** The serial number of 1 January 1970, and a day in milliseconds. */
const EPOCH = 719527
const DAY = 86400000

export const MONTHS = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
] as const

/** The browser's field for each kind of clock. */
export const FIELD: Record<ClockKind, string> = {
  number: 'number',
  date: 'date',
  time: 'time',
  datetime: 'datetime-local',
}

export interface Clock {
  readonly kind: ClockKind
  /** The year the clock starts in, 0 for a clock without one. */
  readonly year: number
  /** A point in time in full. */
  long(v: number): string
  /** The same where its year goes without saying: the year the clock starts in. */
  short(v: number): string
  /** As the browser's field of this kind has it. */
  toField(v: number): string
  /** What was typed in the field: NaN while it is no point in time. */
  fromField(text: string): number
  /** The point in time as a date whose UTC parts are its parts in the file's time zone. */
  local(v: number): Date
  /** Its inverse, from the UTC time in milliseconds. */
  back(ms: number): number
}

const two = (n: number) => String(n).padStart(2, '0')

/** How far a time zone is ahead of UTC at a moment, in milliseconds. */
function offsetOf(zone: string | null): (ms: number) => number {
  if (!zone) return () => 0
  let parts: Intl.DateTimeFormat
  try {
    parts = new Intl.DateTimeFormat('en-GB', {
      timeZone: zone,
      hourCycle: 'h23',
      year: 'numeric',
      month: 'numeric',
      day: 'numeric',
      hour: 'numeric',
      minute: 'numeric',
      second: 'numeric',
    })
  } catch {
    // a zone the browser does not know: shown in UTC
    return () => 0
  }
  return (ms) => {
    const p: Record<string, number> = {}
    for (const x of parts.formatToParts(new Date(ms)))
      p[x.type] = Number(x.value)
    return (
      Date.UTC(p.year!, p.month! - 1, p.day, p.hour, p.minute, p.second) -
      Math.floor(ms / 1000) * 1000
    )
  }
}

export function makeClock(of: DutyClock, start: number): Clock {
  const { kind } = of
  const offset = kind === 'datetime' ? offsetOf(of.zone) : () => 0
  // a time of day is a part of a day, of no day in particular
  const zero = kind === 'time' ? 0 : EPOCH

  const local = (v: number) => {
    const ms = Math.round((v - zero) * 86400) * 1000
    return new Date(ms + offset(ms))
  }
  const back = (ms: number) => zero + (ms - offset(ms - offset(ms))) / DAY

  const plain = (v: number) => String(Math.round(v * 10000) / 10000)
  const hours = (d: Date) =>
    `${two(d.getUTCHours())}:${two(d.getUTCMinutes())}` +
    (d.getUTCSeconds() ? `:${two(d.getUTCSeconds())}` : '')
  const day = (d: Date, year: boolean) =>
    `${d.getUTCDate()} ${MONTHS[d.getUTCMonth()]}` +
    (year ? ` ${d.getUTCFullYear()}` : '')
  const isDay = (v: number) => Math.abs(v - Math.round(v)) < 1e-6

  const dated = kind === 'date' || kind === 'datetime'
  const year = dated ? local(start).getUTCFullYear() : 0

  const written = (v: number, withYear: boolean): string => {
    if (kind === 'number') return plain(v)
    const d = local(v)
    if (kind === 'time') return hours(d)
    return (
      day(d, withYear) +
      (kind === 'datetime' || !isDay(v) ? `, ${hours(d)}` : '')
    )
  }

  return {
    kind,
    year,
    long: (v) => written(v, true),
    short: (v) => written(v, dated && local(v).getUTCFullYear() !== year),
    toField: (v) => {
      if (kind === 'number') return plain(v)
      const d = local(v)
      const iso = d.toISOString()
      const time = iso.slice(11, d.getUTCSeconds() ? 19 : 16)
      if (kind === 'date') return iso.slice(0, 10)
      return kind === 'time' ? time : `${iso.slice(0, 10)}T${time}`
    },
    fromField: (text) => {
      if (!text) return NaN
      if (kind === 'number') return Number(text)
      if (kind === 'time') {
        const [h = NaN, m = NaN, s = 0] = text.split(':').map(Number)
        const at = (h * 3600 + m * 60 + s) / 86400
        // a time of day before the one the clock starts at is on the day after
        return at + Math.floor(start) + (at < (start % 1) - 1e-9 ? 1 : 0)
      }
      return back(
        Date.parse(
          kind === 'date'
            ? `${text}T00:00:00Z`
            : `${text.length === 16 ? `${text}:00` : text}Z`
        )
      )
    },
    local,
    back,
  }
}
