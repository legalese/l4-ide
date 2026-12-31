<!--
  The rule's head as written, in the bar over a graph of it: the editor's font, and the
  colours it gives L4, which the host passes in as --l4-tok-* (from the theme and the user's
  own settings). A Cmd/Ctrl-click shows the rule in its file, as on the Exports tab's cards.
-->
<script lang="ts">
  import { tokenize } from '@repo/l4-highlight'

  interface Props {
    head: string
    /** Show the rule in its file. */
    onreveal?: () => void
  }
  let { head, onreveal }: Props = $props()
  const pieces = $derived(tokenize(head))
</script>

<!-- svelte-ignore a11y_click_events_have_key_events -->
<span
  class="head"
  class:nav={onreveal !== undefined}
  title={head}
  role="presentation"
  onclick={(e) => {
    if ((e.metaKey || e.ctrlKey) && onreveal) onreveal()
  }}
  >{#each pieces as t, i (i)}<span class="tok {t.type ?? ''}">{t.text}</span
    >{/each}</span
>

<style>
  .head {
    font-family: var(--ladder-code-font);
    font-size: var(--vscode-editor-font-size, 13px);
    color: var(--eink);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: pre;
    min-width: 0;
  }
  /* while Cmd or Ctrl is held (`nav-key` on the page, set by the app), the head shows the
     click goes to the rule, as the editor's go-to-definition does */
  :global(:root.nav-key) .head.nav:hover {
    cursor: pointer;
    text-decoration: underline;
  }
  .keyword,
  .directive {
    color: var(--l4-tok-keyword, inherit);
  }
  .variable,
  .identifier {
    color: var(--l4-tok-variable, inherit);
  }
  .string {
    color: var(--l4-tok-string, inherit);
  }
  .number {
    color: var(--l4-tok-number, inherit);
  }
  .operator {
    color: var(--l4-tok-operator, inherit);
  }
</style>
