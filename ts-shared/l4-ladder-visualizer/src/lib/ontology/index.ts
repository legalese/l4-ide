/** The ontology of an L4 file: its types and actors. A separate entry, so that a host can
 *  load it only when its tab is first shown. */
export { default as OntologyView } from './ontology-view.svelte'
export { layoutOntology } from './ontology-layout.js'
export type { OntologyScene, OntologyMeasure } from './ontology-layout.js'
