import type { Unique } from '@repo/viz-expr'
import type { UBoolVal } from './type.js'

/**
 * A mapping from Unique to UBoolVal, and the answers given to calls by their atomId.
 *
 * Keyed by a Map, not an array indexed by Unique: the language server numbers what the
 * ladder makes up (a CONSIDER's lanes, boolean calls) from 1000000000, and an array that
 * long is walked one slot at a time.
 */
export class Assignment {
  #subst: Map<Unique, UBoolVal>
  /** A call box answered as a whole (its arguments are not drawn), by the call's atomId. */
  #calls: Map<string, UBoolVal>

  static fromEntries(entries: Array<[Unique, UBoolVal]>) {
    return new Assignment(new Map(entries))
  }

  constructor(
    initial: Map<Unique, UBoolVal> = new Map(),
    calls = new Map<string, UBoolVal>()
  ) {
    this.#subst = initial
    this.#calls = calls
  }

  /** Answer a call as a whole; UnknownV takes the answer back. */
  setCall(atomId: string, value: UBoolVal) {
    if (value.$type === 'UnknownV') this.#calls.delete(atomId)
    else this.#calls.set(atomId, value)
  }

  /** The answer given to a call, if any. */
  getCall(atomId: string): UBoolVal | undefined {
    return this.#calls.get(atomId)
  }

  /** Set binding */
  set(unique: Unique, value: UBoolVal) {
    this.#subst.set(unique, value)
  }

  /** Get binding */
  get(unique: Unique): UBoolVal | undefined {
    return this.#subst.get(unique)
  }

  getUniques(): Array<Unique> {
    return [...this.#subst.keys()]
  }

  getEntries(): Array<[Unique, UBoolVal]> {
    return [...this.#subst.entries()]
  }

  clone() {
    return new Assignment(new Map(this.#subst), new Map(this.#calls))
  }
}
