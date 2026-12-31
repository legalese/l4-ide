<!-- What opens at a box that is clicked: what the box says, and the answers it can be given. The
     decision graph and the duty tree both open it, so an answer is given the same way in both. -->
<script lang="ts">
  import type { Snippet } from 'svelte'

  interface Props {
    label: string
    /** The label as it is shown, when it is more than text. */
    title?: Snippet
    children: Snippet
  }
  let { label, title, children }: Props = $props()
</script>

<div class="popover" role="dialog" aria-label={label}>
  <div class="title">
    {#if title}{@render title()}{:else}{label}{/if}
  </div>
  {@render children()}
</div>

<style>
  .popover {
    display: flex;
    flex-direction: column;
    gap: 8px;
    max-width: 300px;
    padding: 12px;
    font-size: 13px;
    background: var(--vscode-editorWidget-background, var(--ed));
    color: var(--vscode-editorWidget-foreground, var(--eink));
    border: 1px solid var(--vscode-editorWidget-border, var(--eline));
    border-radius: 10px;
    box-shadow: 0 10px 30px rgb(0 0 0 / 0.25);
  }
  .title {
    font-weight: 600;
  }
  .popover :global(button) {
    font: inherit;
    font-size: 12px;
    color: var(--vscode-button-secondaryForeground, var(--eink));
    background: var(--vscode-button-secondaryBackground, var(--ed));
    border: 1px solid var(--eline);
    border-radius: 6px;
    padding: 3px 10px;
    cursor: pointer;
  }
  .popover :global(button:hover) {
    border-color: var(--emut);
  }
  .popover :global(button:focus-visible) {
    outline: 2px solid var(--case);
    outline-offset: 2px;
  }
  .popover :global(.answers) {
    display: flex;
    gap: 6px;
  }
  .popover :global(.answers button) {
    flex: 1;
    padding: 6px 10px;
    white-space: nowrap;
  }
  .popover :global(button[aria-pressed='true']) {
    background: var(--casebg);
    color: var(--case);
    border-color: var(--case);
    font-weight: 600;
  }
  .popover :global(kbd) {
    font:
      10px ui-monospace,
      Menlo,
      monospace;
    color: var(--emut);
    border: 1px solid var(--eline);
    border-radius: 4px;
    padding: 0 3px;
    margin-left: 3px;
  }
  .popover :global(.note) {
    color: var(--emut);
  }
  .popover :global(.link) {
    border: none;
    background: none;
    padding: 0;
    text-align: left;
    color: var(--case);
    text-decoration: underline;
    text-underline-offset: 3px;
  }
</style>
