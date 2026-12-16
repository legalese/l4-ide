<!-- The ladder tab, for a host to mount: see `ladder-pane.svelte`. -->
<script lang="ts">
  import { SvelteFlowProvider } from '@xyflow/svelte'
  import type { LadderModel } from '../model/ladder-model.js'
  import LadderPane from './ladder-pane.svelte'

  interface Props {
    model: LadderModel
    onunfold?: (unique: number) => void
    simplified?: { on: boolean; available?: boolean; toggle: () => void }
  }
  let props: Props = $props()
</script>

<SvelteFlowProvider>
  <LadderPane {...props} />
</SvelteFlowProvider>
