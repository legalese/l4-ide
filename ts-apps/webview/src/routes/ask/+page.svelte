<!--
  The Interview tab in VS Code ("Interview · rule"), opened by the "Interview" code lens. The extension sends
  the rule (ShowAskMe) when the tab opens and after every edit; the next question (`l4/ask`)
  comes back through the extension's language client.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import {
    AskRequestType,
    AskShowOnLadder,
    ShowAskMe,
    WebviewFrontendIsReadyNotification,
    makeLspRelayRequestType,
    makeRenderAsLadderSuccessResponse,
    type AskMeInfo,
    type WebviewFrontendIsReadyMessage,
  } from 'jl4-client-rpc'
  import { Messenger } from 'vscode-messenger-webview'
  import { HOST_EXTENSION } from 'vscode-messenger-common'
  import { AskModel, AskView, type AskBackend } from 'l4-ladder-visualizer'

  let messenger: Messenger | undefined
  let info: AskMeInfo | undefined = $state.raw()
  let model: AskModel | undefined = $state.raw()

  function backendFor(i: AskMeInfo): AskBackend {
    return {
      ask: async (values, answers) => {
        const r = await messenger!.sendRequest(
          makeLspRelayRequestType<object, unknown>(),
          HOST_EXTENSION,
          {
            requestType: AskRequestType,
            params: {
              fnName: i.fnName,
              values,
              answers,
              verDocId: i.verDocId,
              srcPos: i.srcPos,
            },
          }
        )
        if (!r)
          throw new Error('The language server gave no question for this rule.')
        return r as Awaited<ReturnType<AskBackend['ask']>>
      },
    }
  }

  function receive(next: AskMeInfo) {
    const sameRule =
      model !== undefined &&
      info !== undefined &&
      info.verDocId.uri === next.verDocId.uri &&
      info.fnName === next.fnName
    info = next
    // The same rule after an edit keeps its answers; another rule starts afresh.
    if (sameRule) void model!.setBackend(backendFor(next))
    else model = new AskModel(backendFor(next))
  }

  onMount(() => {
    // eslint-disable-next-line no-undef
    const vsCodeApi = acquireVsCodeApi()
    messenger = new Messenger(vsCodeApi, { debugLog: true })
    messenger.onRequest(ShowAskMe, (next: AskMeInfo) => {
      receive(next)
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

<div class="ask-panel">
  {#if model && info}
    {@const i = info}
    {#key model}
      <AskView
        {model}
        title={i.title}
        params={i.params}
        onshowladder={(answers) =>
          messenger?.sendNotification(AskShowOnLadder, HOST_EXTENSION, {
            verDocId: i.verDocId,
            srcPos: i.srcPos,
            answers: Object.fromEntries(
              [...answers].map(([k, v]) => [k, v === 'TrueV'])
            ),
          })}
      />
    {/key}
  {/if}
</div>

<style>
  .ask-panel {
    height: 100svh;
  }
</style>
