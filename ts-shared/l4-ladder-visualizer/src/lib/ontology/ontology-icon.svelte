<!-- The ontology's icons: a record, a type that is one of its cases, an actor, a type whose
     cases are actors, an imported file, a library. -->
<script lang="ts" module>
  export type IconName = 'type' | 'enum' | 'person' | 'people' | 'file' | 'book'
</script>

<script lang="ts">
  let { name, size = 13 }: { name: IconName; size?: number } = $props()
</script>

<svg
  class="ontology-icon"
  aria-hidden="true"
  width={size}
  height={size}
  viewBox="0 0 16 16"
  fill="none"
  stroke="currentColor"
  stroke-width="1.4"
  stroke-linecap="round"
  stroke-linejoin="round"
>
  {#if name === 'type'}
    <rect x="2.5" y="2.5" width="11" height="11" rx="2" /><path
      d="M2.5 6.5h11"
    />
  {:else if name === 'enum'}
    <circle cx="4" cy="4.5" r="1.3" /><circle cx="4" cy="11.5" r="1.3" /><path
      d="M7.5 4.5h6M7.5 11.5h6"
    />
  {:else if name === 'person'}
    <circle cx="8" cy="5.2" r="2.7" /><path
      d="M2.8 14c.6-2.9 2.7-4.4 5.2-4.4s4.6 1.5 5.2 4.4"
    />
  {:else if name === 'people'}
    <circle cx="5.8" cy="5.5" r="2.3" /><path
      d="M1.6 13.5c.5-2.4 2.2-3.7 4.2-3.7s3.7 1.3 4.2 3.7"
    /><circle cx="11.4" cy="5" r="1.9" /><path
      d="M11.2 8.8c1.7.1 2.9 1.2 3.3 3.2"
    />
  {:else if name === 'file'}
    <path d="M4 1.8h5.2L12.5 5v9.2H4z" /><path d="M9 1.8V5h3.5" />
  {:else}
    <path
      d="M2.5 3.2c2-.8 3.8-.8 5.5.6 1.7-1.4 3.5-1.4 5.5-.6v9.6c-2-.8-3.8-.8-5.5.6-1.7-1.4-3.5-1.4-5.5-.6z"
    /><path d="M8 3.8v9.6" />
  {/if}
</svg>

<style>
  .ontology-icon {
    flex: none;
    display: block;
  }
</style>
