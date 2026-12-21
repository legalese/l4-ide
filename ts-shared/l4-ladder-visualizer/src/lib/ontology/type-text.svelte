<!-- A type as written, in the colours the code gives it: type names (built-in ones too) in
     the type colour, LIST and OF as keywords, commas as operators. The pieces carry their
     own spaces. A type that has a card here is a link to it. -->
<script lang="ts">
  import type { OntologyTypeExpr } from 'jl4-client-rpc'
  import { ontologyActions } from './ontology-context.js'

  let { type }: { type: OntologyTypeExpr } = $props()
  const actions = ontologyActions()
</script>

<span class="type-text"
  >{#each type.pieces as p, i (i)}{#if p.ref && actions.drawn(p.ref)}<button
        type="button"
        class="ref {p.kind}"
        tabindex="-1"
        title="Go to {p.text}"
        onclick={(e) => {
          e.stopPropagation()
          actions.goTo(p.ref!)
        }}
        ondblclick={(e) => e.stopPropagation()}>{p.text}</button
      >{:else}<span class={p.kind}>{p.text}</span>{/if}{/each}</span
>

<style>
  .type-text {
    white-space: nowrap;
    font-family: var(--ladder-code-font);
  }
  .type {
    color: var(--l4-tok-identifier, var(--eink));
  }
  .keyword {
    color: var(--l4-tok-keyword, var(--eink));
  }
  .punct {
    color: var(--l4-tok-operator, var(--emut));
  }
  .ref {
    font: inherit;
    padding: 0;
    margin: 0;
    border: none;
    background: none;
    cursor: pointer;
  }
  .ref:hover {
    text-decoration: underline;
    text-underline-offset: 2px;
  }
</style>
