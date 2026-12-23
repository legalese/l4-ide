<!-- The ontology tab, for a host to mount: see `ontology-pane.svelte`. -->
<script lang="ts">
  import { SvelteFlowProvider } from '@xyflow/svelte'
  import type { Ontology } from 'jl4-client-rpc'
  import OntologyPane from './ontology-pane.svelte'

  interface Props {
    ontology: Ontology | undefined
    /** The file it is of: another file starts again at the top-left corner. */
    uri?: string
    /** Why what is shown may be out of date, as a line over the graph. */
    note?: string
    /** Shown while there is no ontology to draw. */
    placeholder?: string
    /** Show where something is written (a 1-based line). */
    onopen?: (at: { uri: string; line: number }) => void
  }
  let props: Props = $props()
</script>

<SvelteFlowProvider>
  <OntologyPane {...props} />
</SvelteFlowProvider>
