<!--
  The ladder panel in VS Code. The extension sends a rule's ladder (RenderAsLadder), after the
  code lens and after every edit; answers given so far carry over to the new ladder by atomId.
  The same page is a rule's own tab, opened from a call drawn open (RenderRuleTab): its
  requests then name the rule, so that the server answers from that rule's drawing.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import type { RenderAsLadderInfo } from '@repo/viz-expr'
  import { LadderApiForWebview } from '$lib/ladder-api-for-webview'
  import {
    RenderAsLadder,
    RenderRuleTab,
    OpenCallInTab,
    ApplyLadderAnswers,
    ToggleSimplify,
    QueryPlanRequestType,
    makeRenderAsLadderSuccessResponse,
    WebviewFrontendIsReadyNotification,
    RequestRevealLocation,
    type WebviewFrontendIsReadyMessage,
    type LadderBackendApi,
  } from 'jl4-client-rpc'
  import { Messenger } from 'vscode-messenger-webview'
  import { HOST_EXTENSION } from 'vscode-messenger-common'
  import {
    LadderModel,
    LadderView,
    L4Connection,
    type UBoolValue,
  } from 'l4-ladder-visualizer'

  let messenger: Messenger | undefined
  let backendApi: LadderBackendApi | undefined
  let model: LadderModel | undefined = $state.raw()
  let info: RenderAsLadderInfo | undefined
  let simplified = $state(false)
  /** Whether the other Simplified setting draws this rule differently (the server checks). */
  let simplifies: boolean | undefined = $state()
  let error: string | undefined = $state()
  /** In a rule's own tab: the rule's requests name it. */
  let ownTab = false
  const ruleOf = (i: RenderAsLadderInfo | undefined) =>
    ownTab && i ? i.funDecl.name.label : undefined

  /** The drawing shown last: a slower one asked for before it must not replace it. */
  let shown = 0

  /** A rule's ladder, with the answers given so far when it is the same rule. */
  async function show(
    next: RenderAsLadderInfo,
    answers?: ReadonlyMap<string, UBoolValue>
  ): Promise<void> {
    const seq = ++shown
    const sameRule =
      info !== undefined &&
      info.verDocId.uri === next.verDocId.uri &&
      info.funDecl.name.label === next.funDecl.name.label
    const carried = answers ?? (sameRule ? model?.answers() : undefined)
    const folds = sameRule ? model?.foldedCalls() : undefined
    const m = new LadderModel(next.funDecl, {
      l4Connection: new L4Connection(backendApi!, ruleOf(next)),
      verDocId: next.verDocId,
    })
    if (carried) m.applyAnswers(carried)
    if (folds) m.applyFolds(folds)
    m.setDeclined(await declineOf(next))
    if (seq !== shown) return
    info = next
    simplifies = next.simplifies
    model = m
    error = undefined
  }

  /** The planner declines a rule that may refuse to answer: the ladder then gives no verdict. */
  async function declineOf(
    next: RenderAsLadderInfo
  ): Promise<string | undefined> {
    try {
      const r = await backendApi!.sendClientRequest(QueryPlanRequestType, {
        fnName: next.funDecl.name.label,
        bindings: {},
        verDocId: next.verDocId,
        rule: ruleOf(next),
      })
      return r && 'kind' in r && r.kind === 'declined' ? r.error : undefined
    } catch {
      return undefined
    }
  }

  /** Show the rule in its file (a Cmd/Ctrl-click on the head). */
  function reveal() {
    const line = info?.funDecl.line
    if (!info || line === undefined) return
    messenger?.sendNotification(RequestRevealLocation, HOST_EXTENSION, {
      uri: info.verDocId.uri,
      line,
    })
  }

  function toggleSimplify() {
    simplified = !simplified
    messenger?.sendNotification(ToggleSimplify, HOST_EXTENSION, {
      shouldSimplify: simplified,
    })
  }

  /** Open the rule a call drawn open calls in a tab of its own. */
  function openCall(call: number) {
    if (!info) return
    messenger?.sendNotification(OpenCallInTab, HOST_EXTENSION, {
      verDocId: info.verDocId,
      call,
      rule: ruleOf(info),
    })
  }

  function unfold(unique: number) {
    if (!info || !backendApi) return
    void new L4Connection(backendApi, ruleOf(info))
      .inlineExprs([unique], info.verDocId)
      .catch((e: unknown) => {
        error = e instanceof Error ? e.message : String(e)
      })
  }

  // acquireVsCodeApi must not be looked up during prerendering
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
    messenger = new Messenger(vsCodeApi, { debugLog: true })
    backendApi = new LadderApiForWebview(messenger, (next) => show(next))

    messenger.onRequest(RenderAsLadder, async (next: RenderAsLadderInfo) => {
      await show(next)
      return makeRenderAsLadderSuccessResponse()
    })
    messenger.onRequest(RenderRuleTab, async (next: RenderAsLadderInfo) => {
      ownTab = true
      await show(next)
      return makeRenderAsLadderSuccessResponse()
    })
    messenger.onRequest(ApplyLadderAnswers, async ({ answers }) => {
      if (info) {
        const map = new Map<string, UBoolValue>(
          Object.entries(answers).map(([k, b]) => [k, b ? 'TrueV' : 'FalseV'])
        )
        await show(info, map)
      }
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

<div class="ladder-panel">
  {#if model}
    <LadderView
      {model}
      onunfold={unfold}
      onreveal={reveal}
      onopencall={openCall}
      simplified={{
        on: simplified,
        available: simplifies,
        toggle: toggleSimplify,
      }}
    />
  {:else}
    <p class="waiting">Loading the decision graph…</p>
  {/if}
  {#if error}
    <p class="error" role="alert">{error}</p>
  {/if}
</div>

<style>
  .ladder-panel {
    position: relative;
    height: 100svh;
  }
  .waiting {
    margin: 12px;
    font-family: var(--vscode-font-family, sans-serif);
    color: var(--vscode-descriptionForeground);
  }
  .error {
    position: absolute;
    bottom: 8px;
    left: 8px;
    margin: 0;
    font-family: var(--vscode-font-family, sans-serif);
    font-size: 12px;
    color: var(--vscode-errorForeground, #c0392b);
  }
</style>
