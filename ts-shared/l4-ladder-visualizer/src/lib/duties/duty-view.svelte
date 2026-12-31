<!-- The Duty tree tab, for a host to mount: see `duty-pane.svelte`. -->
<script lang="ts">
  import { SvelteFlowProvider } from '@xyflow/svelte'
  import DutyPane, { type Props } from './duty-pane.svelte'

  let props: Props = $props()
</script>

<SvelteFlowProvider>
  <DutyPane {...props} />
</SvelteFlowProvider>
