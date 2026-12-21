/** What the ontology's cards need from the pane they are drawn in. */
import { getContext, setContext } from 'svelte'
import type { Located } from './ontology-layout.js'

export interface OntologyActions {
  /** A click on a card: selects it, and draws its edges strong. */
  select(card: string): void
  /** A click on a clause: selects it, and draws an edge to its event. */
  selectRow(card: string, row: string): void
  /** A double click, or a Cmd/Ctrl-click: shows where it is written. */
  open(at: Located | null): void
  /** The chevron on a card's heading: hides its rows, or shows them again. */
  toggle(key: string): void
  /** The ×N on a clause: lists its clauses. */
  listClauses(card: string, row: string): void
  /** A click on a type's name: goes to its card. */
  goTo(type: string): void
  /** Whether a type has a card here, to make its name a link. */
  drawn(type: string): boolean
}

const KEY = Symbol('l4-ontology')

export function setOntologyActions(a: OntologyActions): void {
  setContext(KEY, a)
}

export function ontologyActions(): OntologyActions {
  return getContext<OntologyActions>(KEY)
}
