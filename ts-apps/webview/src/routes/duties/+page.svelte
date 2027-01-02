<!--
  The Duty tree tab in VS Code, opened by the "Duty tree" code lens of a
  contract rule or of a #TRACE. The extension sends the tree, or why there is none
  (ShowDutyTree), when the tab opens and after every edit.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import {
    DutyTreePick,
    RequestRevealLocation,
    ShowDutyTree,
    WebviewFrontendIsReadyNotification,
    dutyTreeAfter,
    makeRenderAsLadderSuccessResponse,
    type DutyTreeInfo,
    type WebviewFrontendIsReadyMessage,
  } from 'jl4-client-rpc'
  import { Messenger } from 'vscode-messenger-webview'
  import { HOST_EXTENSION } from 'vscode-messenger-common'
  import { DutyView } from 'l4-ladder-visualizer/duties'

  let messenger: Messenger | undefined
  let info: DutyTreeInfo | undefined = $state.raw()

  onMount(() => {
    // eslint-disable-next-line no-undef
    const vsCodeApi = acquireVsCodeApi()
    // The editor's colours for L4, when the theme or the user's own colours change
    window.addEventListener('message', (event) => {
      const msg = event.data
      if (msg?.type === 'l4-token-colors' && msg.colors)
        for (const [key, value] of Object.entries(
          msg.colors as Record<string, string>
        ))
          document.documentElement.style.setProperty(`--l4-tok-${key}`, value)
    })
    messenger = new Messenger(vsCodeApi, { debugLog: false })
    messenger.onRequest(ShowDutyTree, (next: DutyTreeInfo) => {
      info = dutyTreeAfter(info, next)
      return makeRenderAsLadderSuccessResponse()
    })
    messenger.start()
    messenger.sendNotification(
      WebviewFrontendIsReadyNotification,
      HOST_EXTENSION,
      { $type: 'webviewReady' } as WebviewFrontendIsReadyMessage
    )
  })
</script>

<div class="duties">
  {#if info}
    {@const { uri, file, tree, why } = info}
    <DutyView
      {uri}
      {file}
      {tree}
      {why}
      onreveal={(line, at) =>
        messenger?.sendNotification(RequestRevealLocation, HOST_EXTENSION, {
          uri: at,
          line,
        })}
      onpicktrace={(trace) =>
        messenger?.sendNotification(DutyTreePick, HOST_EXTENSION, {
          uri,
          trace,
        })}
    />
  {/if}
</div>

<style>
  .duties {
    height: 100svh;
  }
</style>
