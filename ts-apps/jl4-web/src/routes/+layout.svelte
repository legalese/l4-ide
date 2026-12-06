<script lang="ts">
  import { onMount } from 'svelte'
  import '../style.css'
  import { registerServiceWorker } from '$lib/register-service-worker'
  let { children } = $props()

  onMount(registerServiceWorker)
</script>

{@render children()}
