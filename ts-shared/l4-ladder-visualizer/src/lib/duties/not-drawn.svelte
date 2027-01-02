<!--
  Why there is no duty tree, in the server's own sentence: in the place of the tree, or over one
  that was drawn before the file had the error it has now.
-->
<script lang="ts">
  import '../view/pane.css'

  let { why, over }: { why: string; over: boolean } = $props()
</script>

<p class="l4-pane not-drawn" class:over role="status">
  {#if over}<b>Drawn before the last edit:</b>{/if}
  <span>{why}</span>
</p>

<style>
  .not-drawn {
    flex: none;
    margin: 0;
    padding: 20px;
    font-family: var(--ladder-font);
    font-size: 13px;
    line-height: 1.5;
    color: var(--eink);
    background: var(--ed);
    overflow-wrap: anywhere;
  }
  .over {
    padding: 6px 12px;
    border-bottom: 1px solid var(--vscode-panel-border, var(--eline));
    font-size: 12px;
    color: var(--emut);
  }
</style>
