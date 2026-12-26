<script lang="ts">
  import { onMount } from 'svelte'
  import '../style.css'
  import { registerServiceWorker } from '$lib/register-service-worker'
  let { children } = $props()

  onMount(registerServiceWorker)

  /** While Cmd or Ctrl is held, a label a Cmd/Ctrl-click takes to its source shows as a link
   *  (`nav-key` on the page). Mouse events carry the keys too, so a key held while the editor
   *  has focus shows once the mouse moves. */
  function navKey(e: KeyboardEvent | MouseEvent) {
    document.documentElement.classList.toggle('nav-key', e.metaKey || e.ctrlKey)
  }
  function clearNavKey() {
    document.documentElement.classList.remove('nav-key')
  }
</script>

<svelte:window
  onkeydown={navKey}
  onkeyup={navKey}
  onmousemove={navKey}
  onblur={clearNavKey}
/>

{@render children()}
