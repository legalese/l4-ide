<script lang="ts">
  /**
   * Why the rule gives no verdict and no list of questions: the sentence the query planner
   * gave for declining it (the rule may refuse to answer). It is text in the panel, under the
   * bar, and not only a hover title, so that a reader who is looking at the drawing is told
   * why it has no answer. The Wizard says the same sentence under "This rule is not answered
   * here".
   */
  let { sentence }: { sentence: string } = $props()
</script>

<p class="declined-note" role="note">{sentence}</p>

<style>
  .declined-note {
    flex: none;
    margin: 0;
    padding: 6px 12px;
    border-bottom: 1px solid var(--vscode-panel-border, var(--eline));
    font-size: 12px;
    line-height: 1.4;
    color: var(--vscode-descriptionForeground, var(--emut));
    overflow-wrap: anywhere;
  }
</style>
