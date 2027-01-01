import { ExtensionContext, workspace, window } from 'vscode'
import * as vscode from 'vscode'
import { showTimedWarningMessage } from './notifications.js'
import * as path from 'path'
import * as fs from 'fs'
import {
  LanguageClient,
  LanguageClientOptions,
  RevealOutputChannelOn,
  ServerOptions,
} from 'vscode-languageclient/node.js'
import { createConverter as createCodeConverter } from 'vscode-languageclient/lib/common/codeConverter.js'
import type { PanelConfig } from './webview-panel.js'
import { PanelManager } from './webview-panel.js'

import { VSCodeL4LanguageClient } from './vscode-l4-language-client.js'
import { McpProxy, registerL4McpServerDefinitionProvider } from './mcp-proxy.js'
import { registerLanguageModelTools } from './lm-tools.js'
import {
  findBundledCli,
  installL4Cli,
  maybeOfferInstallL4Cli,
} from './install-cli.js'
import {
  serverCommand,
  serverNamed,
  serverOnPath,
  usersServerPath,
  type ServerCommand,
} from './server-command.js'

import { RenderAsLadderInfo, VersionedDocId } from '@repo/viz-expr'
import { Schema } from 'effect'
import type { WebviewTypeMessageParticipant } from 'vscode-messenger-common'
import { Messenger } from 'vscode-messenger'
import {
  RenderAsLadder,
  ApplyLadderAnswers,
  OpenCallInTab,
  WebviewFrontendIsReadyNotification,
  RequestRevealLocation,
  AddInspectorResult,
  SyncInspectorResults,
  ToggleSimplify,
  EvalDirectiveResultRequestType,
  EmbeddedLibraryRequestType,
  GetRequiredUpdate,
  RequiredUpdateChanged,
  RequestRequiredUpdate,
  makeLspRelayRequestType,
  makeL4RpcRequestType,
  isStateGraphResponse,
  stateGraphTargetGone,
  trackSrcPos,
  type DirectiveResult,
  type DutyTreeTarget,
  type SrcPos,
  type StateGraphResponse,
} from 'jl4-client-rpc'
import { cmdRenderResult, cmdStateGraph } from './commands.js'
import { AskMePanel, cmdAskMe } from './ask-panel.js'
import { DutyTreePanel, cmdDutyTree } from './duty-tree-panel.js'
import { RuleTabs } from './rule-tabs.js'
import {
  EMBEDDED_LIBRARY_SCHEME,
  embeddedLibraryProvider,
  l4DocumentSelector,
} from './embedded-library.js'
import { StateGraphPanel } from './state-graph-panel.js'
import {
  SidebarProvider,
  SIDEBAR_WEBVIEW_TYPE,
  sidebarWebviewFrontend,
  initializeSidebarMessenger,
} from './sidebar-provider.js'
import { RequiredUpdate } from './required-update.js'
import { AuthManager } from './auth.js'
import { ServiceClient } from './service-client.js'
import {
  AiClient,
  BuiltinTools,
  WorkerDocxEngine,
  ChatService,
  FileConversationStore,
  McpToolClient,
  ToolDispatcher,
} from '@repo/legalese-agent'
import { AiLogger } from './ai/logger.js'
import { vscodeAiEndpoint } from './ai/ai-endpoint.js'
import { registerChatParticipant } from './chat-participant.js'
import { registerAiChatHandlers } from './ai/register.js'
import {
  SESSION_HISTORY_VIEW_TYPE,
  SessionHistoryProvider,
} from './ai/session-history.js'
import { commandRenameIdentifier } from './ai/rename-command.js'
import { VsCodeMcpTools } from './ai/vscode-mcp.js'
import { WebFetchTools } from './ai/web-fetch-tool.js'
import { vscodeLmTools } from './ai/vscode-lm.js'
import { McpOAuthManager, type McpOAuthCallbackResult } from './ai/mcp-oauth.js'
import { VsCodeWorkspace } from './ai/vscode-workspace.js'
import {
  VsCodeL4Language,
  type WireDiagnostic,
} from './ai/vscode-l4-language.js'
import { VsCodeEditorContext } from './ai/editor-context.js'
import { SettingsPermissionPolicy } from './ai/vscode-permissions.js'
import { WebviewUserInteraction } from './ai/vscode-user-interaction.js'
import {
  cloudSessionsApiUrl,
  createCloudSessions,
} from './cloud/vscode-cloud.js'
import { colorSettings } from './theme-colors.js'
import { revealLocation } from './reveal-location.js'
import { registerCloudHandlers } from './cloud/register-cloud.js'
import { CLONE_LINK_PATH } from './clone/clone-link.js'
import { openCloneLink } from './clone/open-clone-link.js'
import { sessionIdFromGitUrl } from './cloud/git-sync.js'

/***********************************************
     decode for RenderAsLadderInfo
     (aka the payload from lang server)
***********************************************/

const decode = Schema.decodeUnknownSync(RenderAsLadderInfo)

/***************************************
      Language Client
****************************************/

let client: VSCodeL4LanguageClient
const code2ProtocolConverter = createCodeConverter()

/***************************************
       Webview Panel
****************************************/

const PANEL_CONFIG: PanelConfig = {
  viewType: 'l4Viz',
  title: 'Decision Graph',
  position: 'below',
}

const vizWebviewFrontend: WebviewTypeMessageParticipant = {
  type: 'webview',
  webviewType: 'l4Viz',
}

/***************************************
      Set up webview messenger
****************************************/

/** Stored args from the last successful l4.visualize invocation, used for simplify toggle */
let lastVizArgs: unknown[] | null = null

/**
 * The rule the state-graph pane is showing, so `didChange` can redraw it:
 * the document, and where its `DECIDE` starts (1-indexed, the LSP lens's
 * address). The position is moved along by `trackSrcPos` as the document is
 * edited and cleared when an edit swallows it, at which point the pane says
 * it is stale and waits for the next click.
 */
let lastStateGraphTarget: { uri: string; srcPos: SrcPos } | null = null

/**
 * Bumped every time the pane is given a new target (a click) or a refresh is
 * sent for the current one. A refresh captures the value before its request
 * and applies the reply only if nothing has moved on since: an edit's reply
 * arriving after a click on a *different* rule would otherwise overwrite the
 * fresh picture with the old one (the click branch and `didChange` are
 * independent async chains, and the slower one used to win).
 */
let stateGraphGeneration = 0

/** `l4.stateGraph` sent straight to the server, bypassing the command
 *  middleware: the refresh must not re-reveal the pane the way a click does. */
const ExecuteStateGraphRequest = makeL4RpcRequestType<
  { command: string; arguments: unknown[] },
  StateGraphResponse
>('workspace/executeCommand')

/** The decision graph's panel the messenger listens to. Each registration of a panel adds a
 *  listener: registering it on every drawing would have each message handled once more per
 *  drawing, and each Simplified click (handled once per listener, each drawing again)
 *  doubling them. */
let registeredVizPanel: vscode.WebviewPanel | undefined

/** The file of the rule the decision graph's panel draws; the sidebar stays on it while the
 *  panel is the active tab. */
let vizFile: vscode.Uri | undefined
/** Called with that file when the panel becomes the active tab. */
let onDecisionGraphActive: ((file: vscode.Uri) => void) | undefined

function initializeWebviewMessenger(
  outputChannel: vscode.OutputChannel,
  panelManager: PanelManager
) {
  /** Messenger for VSCode extension to communicate with webview */
  const webviewMessenger = new Messenger({ debugLog: true })

  // Set up listeners
  // -- Listen for whether webview frontend has initialized
  webviewMessenger.onNotification(WebviewFrontendIsReadyNotification, () => {
    panelManager.markFrontendAsReady()
    outputChannel.appendLine(`Ext: got frontend is ready notification!`)
  })

  // -- A Cmd/Ctrl-click on the decision graph's head: show the rule in its file
  webviewMessenger.onNotification(RequestRevealLocation, (params) =>
    revealLocation(params.uri, params.line)
  )

  // -- Listen for LSP client relay requests from webview
  // This generic relay handles all custom LSP requests from the webview,
  // including l4/queryPlan, l4/evalApp, l4/inlineExprs, etc.
  webviewMessenger.onRequest(
    makeLspRelayRequestType<object, unknown>(),
    async (clientReqParams) => {
      outputChannel.appendLine(
        `Ext: Received LSP relay request from webview:\n${JSON.stringify(clientReqParams)}`
      )
      const response = await client.sendRequest(
        clientReqParams.requestType,
        clientReqParams.params
      )
      outputChannel.appendLine(
        `Response from server:\n${JSON.stringify(response)}`
      )
      outputChannel.appendLine(
        '--------------------------------------------------'
      )
      return response
    }
  )

  // -- Listen for simplify toggle from webview
  webviewMessenger.onNotification(ToggleSimplify, async (msg) => {
    outputChannel.appendLine(`Ext: Toggle simplify to ${msg.shouldSimplify}`)
    if (lastVizArgs && lastVizArgs.length >= 3) {
      // Replay the last visualization with the new simplify flag
      const newArgs = [...lastVizArgs]
      newArgs[2] = msg.shouldSimplify
      await vscode.commands.executeCommand('l4.visualize', ...newArgs)
    }
  })

  return webviewMessenger
}

/** The document a server command's arguments name: a versioned id, or a URI string. */
function docUriOfArgs(args: unknown[]): vscode.Uri | undefined {
  const a = args[0]
  if (typeof a === 'string') return vscode.Uri.parse(a)
  if (
    a &&
    typeof a === 'object' &&
    typeof (a as { uri?: unknown }).uri === 'string'
  )
    return vscode.Uri.parse((a as { uri: string }).uri)
  return undefined
}

/***************************************
      Find the language server
****************************************/

/**
 * How to start the language server: with the program `jl4.serverExecutablePath`
 * names in the user's own settings, else the `l4` this extension ships, else what
 * is on the PATH. Undefined if there is none.
 */
function findServer(
  context: ExtensionContext,
  outputChannel: vscode.OutputChannel
): ServerCommand | undefined {
  // The PATH is the user's own at run time, not an input of the build.
  // eslint-disable-next-line turbo/no-undeclared-env-vars
  const searchPath = process.env.PATH ?? ''

  const configuredPath = usersServerPath(workspace.getConfiguration('jl4'))
  if (configuredPath) {
    outputChannel.appendLine(
      `[client] Using configured server path: ${configuredPath}`
    )
    return serverNamed(configuredPath, searchPath)
  }

  const bundled = findBundledCli(context.extensionPath, outputChannel)
  if (bundled) return serverCommand(bundled)

  return serverOnPath(searchPath)
}

/***************************************
      Activate
****************************************/

export async function activate(context: ExtensionContext) {
  const langId = 'l4'
  const langName = 'L4'
  const outputChannel: vscode.OutputChannel = window.createOutputChannel(
    langName,
    langId
  )

  const server = findServer(context, outputChannel)
  // If the extension is launched in debug mode then the debug server options are used
  // Otherwise the run options are used
  const serverOptions: ServerOptions = server
    ? { run: server, debug: server }
    : () => Promise.reject(new Error('no language server was found'))

  // Initialize panelManager and webviewMessenger (for ladder visualization)
  const panelManager = new PanelManager(PANEL_CONFIG)
  // The pane the "Show state graph" lens opens (DOT source; see state-graph-panel.ts)
  const stateGraphPanel = new StateGraphPanel(outputChannel)
  const webviewMessenger = initializeWebviewMessenger(
    outputChannel,
    panelManager
  )

  // A call drawn open in a decision graph: the rule it calls, in a tab of its own
  const ruleTabs = new RuleTabs(
    context,
    () => client,
    outputChannel,
    () => panelManager.getPanel()?.viewColumn
  )
  webviewMessenger.onNotification(OpenCallInTab, (msg) => ruleTabs.open(msg))

  // The Interview tab ("Interview" lens). "Decision graph" draws the rule, then hands the ladder
  // the answers.
  const askMePanel = new AskMePanel(
    context,
    () => client,
    outputChannel,
    async (verDocId, srcPos, answers) => {
      const doc = vscode.workspace.textDocuments.find(
        (d) => d.uri.toString() === verDocId.uri
      )
      const current = doc
        ? code2ProtocolConverter.asVersionedTextDocumentIdentifier(doc)
        : verDocId
      await vscode.commands.executeCommand(
        'l4.visualize',
        current,
        srcPos,
        false
      )
      if (!panelManager.getPanel()) return
      await webviewMessenger.sendRequest(
        ApplyLadderAnswers,
        vizWebviewFrontend,
        {
          answers,
        }
      )
    }
  )
  context.subscriptions.push(
    vscode.commands.registerCommand(
      cmdAskMe,
      async (
        verDocId: { uri: string; version: number },
        srcPos: { line: number; column: number },
        fnName: string
      ) => {
        try {
          await askMePanel.open(verDocId, srcPos, fnName)
        } catch (e) {
          outputChannel.appendLine(
            `[interview] Could not open the Interview: ${e instanceof Error ? e.message : String(e)}`
          )
        }
      }
    )
  )

  // The Duty tree tab ("Duty tree" lens of a contract rule and of a #TRACE)
  const dutyTreePanel = new DutyTreePanel(context, () => client, outputChannel)
  context.subscriptions.push(
    vscode.commands.registerCommand(
      cmdDutyTree,
      (verDocId: { uri: string }, target: DutyTreeTarget) =>
        dutyTreePanel.open(verDocId.uri, target)
    )
  )

  // Track open inspector sections so we can push live updates when the file changes.
  // Key: directiveId (e.g. "file:///foo.l4:42:1")
  // Value: info needed to re-request the result from the LSP
  const openInspectorSections = new Map<
    string,
    { uri: string; srcPos: SrcPos; directiveType: string; body: string }
  >()

  // Slice the directive body — the inclusive [start.line .. end.line]
  // source-line range, joined by '\n' — out of `doc`. Falls back to an
  // empty string when the document isn't available. Both `SrcPos`es
  // are 1-indexed; `document.lineAt` is 0-indexed.
  const sliceBody = (
    doc: vscode.TextDocument | undefined,
    range: DirectiveResult['range']
  ): string => {
    if (!doc) return ''
    const start = Math.max(1, range.start.line)
    const end = Math.min(doc.lineCount, range.end.line)
    if (end < start) return ''
    const lines: string[] = []
    for (let ln = start; ln <= end; ln++) {
      lines.push(doc.lineAt(ln - 1).text)
    }
    return lines.join('\n')
  }

  const clientOptions: LanguageClientOptions = {
    documentSelector: l4DocumentSelector(langId),
    diagnosticCollectionName: langName,
    revealOutputChannelOn: RevealOutputChannelOn.Never,
    outputChannel,
    outputChannelName: langName,
    middleware: {
      executeCommand: async (command, args, next) => {
        const editor = vscode.window.activeTextEditor
        // From a webview (the Interview's "Decision graph") no text editor is active: the
        // document is the one the arguments name.
        const docUri = editor?.document.uri ?? docUriOfArgs(args)
        if (docUri) {
          // why do we copy the args via .slice(0)?
          // No clue, the sample does it.
          // Maybe to avoid accidental mutation?
          if (args.length === 0) {
            args = args.slice(0)
            args.push(docUri.toString())
          }

          outputChannel.appendLine('')
          outputChannel.appendLine(
            '<executeCommand>--------------------------------------------------'
          )
          outputChannel.appendLine(`called with args\n${JSON.stringify(args)}`)
          outputChannel.appendLine('')

          const responseFromLangServer: unknown = await next(command, args)

          if (responseFromLangServer === null) {
            outputChannel.appendLine(
              'language server returned null, doing nothing'
            )
            return
          }

          // "Show state graph": the server answered { name, dot }. It is not
          // a ladder payload, so it must not reach the decoder below.
          if (command === cmdStateGraph) {
            if (isStateGraphResponse(responseFromLangServer)) {
              const [verDocId, srcPos] = args as [{ uri: string }, SrcPos]
              lastStateGraphTarget = { uri: verDocId.uri, srcPos }
              stateGraphGeneration++
              await stateGraphPanel.show(
                responseFromLangServer.name,
                responseFromLangServer.dot
              )
            } else {
              outputChannel.appendLine(
                `l4.stateGraph returned no dot: ${JSON.stringify(responseFromLangServer)}`
              )
            }
            outputChannel.appendLine(
              '--------------------------------------------------</executeCommand>'
            )
            return
          }

          outputChannel.appendLine('')
          outputChannel.appendLine(
            `Received command response\n${JSON.stringify(responseFromLangServer)}`
          )
          outputChannel.appendLine('')

          const ladderInfo: RenderAsLadderInfo = decode(responseFromLangServer)
          lastVizArgs = args
          vizFile = vscode.Uri.parse(ladderInfo.verDocId.uri)

          await panelManager.render(context, docUri)
          const panel = panelManager.getPanel()
          if (panel && panel !== registeredVizPanel) {
            webviewMessenger.registerWebviewPanel(panel)
            registeredVizPanel = panel
            panel.onDidChangeViewState(() => {
              if (panel.active && vizFile) onDecisionGraphActive?.(vizFile)
            })
          }
          await panelManager.getWebviewFrontendIsReadyPromise()

          const response = await webviewMessenger.sendRequest(
            RenderAsLadder,
            vizWebviewFrontend,
            ladderInfo
          )
          if (response.$type === 'error') {
            outputChannel.appendLine(`Error in render viz in webview request`)
          } else if (response.$type === 'ok') {
            outputChannel.appendLine(
              `Request to render viz in webview succeeded`
            )
          }
        }

        outputChannel.appendLine(
          '--------------------------------------------------</executeCommand>'
        )
        // TODO: else show pop up to client
      },
      didChange: async (event, next) => {
        // we sent a visualisation command whenever we change any code
        // we do this after invoking the callback to avoid blocking the editor
        // on the command invokation
        await next(event)

        const verDocId: VersionedDocId =
          code2ProtocolConverter.asVersionedTextDocumentIdentifier(
            event.document
          )
        askMePanel.documentChanged(verDocId)
        dutyTreePanel.documentChanged()
        ruleTabs.documentChanged(verDocId)
        await vscode.commands.executeCommand('l4.visualize', verDocId)

        // The state-graph pane redraws too, from the same edit. Its target is
        // a position, so follow the DECIDE through the edit first; if the
        // edit swallowed it, the pane says so and waits for the next click.
        if (
          lastStateGraphTarget &&
          stateGraphPanel.isOpen &&
          lastStateGraphTarget.uri === verDocId.uri
        ) {
          const moved = trackSrcPos(
            lastStateGraphTarget.srcPos,
            event.contentChanges
          )
          if (!moved) {
            lastStateGraphTarget = null
            stateGraphGeneration++ // an in-flight refresh must not undo the notice
            await stateGraphPanel.markStale(
              'The rule this graph was drawn from was edited away. Press "Show state graph" again to redraw.'
            )
            return
          }
          lastStateGraphTarget.srcPos = moved
          const generation = ++stateGraphGeneration
          try {
            const reply = await client.sendRequest(ExecuteStateGraphRequest, {
              command: cmdStateGraph,
              arguments: [verDocId, moved],
            })
            // A click or a later edit has moved the pane on: this reply is
            // for a picture nobody wants any more.
            if (generation !== stateGraphGeneration) return
            if (isStateGraphResponse(reply)) {
              await stateGraphPanel.refresh(reply.name, reply.dot)
            }
          } catch (e) {
            if (generation !== stateGraphGeneration) return
            if (stateGraphTargetGone(e)) {
              // The server refuses when no regulative rule starts there any
              // more (renamed to a non-rule, made boolean, moved past the
              // tracker). Keep the last picture; stop asking until the next click.
              lastStateGraphTarget = null
              await stateGraphPanel.markStale(
                `No state graph at the rule's position after this edit (${
                  e instanceof Error ? e.message : String(e)
                }). Press "Show state graph" again to redraw.`
              )
            } else {
              // "Could not check": the file does not parse or check right
              // now, which is where every edit passes through. Keep the
              // picture and the target; the next edit asks again.
              await stateGraphPanel.markStale(
                'Waiting for the file to parse; this is the rule as it last checked.'
              )
            }
          }
        }
      },
    },
  }

  outputChannel.appendLine(
    server
      ? `[client] Starting server from the client: ${[server.command, ...server.args].join(' ')}`
      : '[client] Found no language server to start'
  )

  // Create the language client and start the client.
  client = new VSCodeL4LanguageClient(
    new LanguageClient(langId, langName, serverOptions, clientOptions)
  )

  // The stdlib jl4-lsp carries inside its binary has no file on disk, and
  // go-to-definition into it answers with a `jl4-embedded:` URI. Serve those
  // read-only, with the text the server itself holds.
  context.subscriptions.push(
    vscode.workspace.registerTextDocumentContentProvider(
      EMBEDDED_LIBRARY_SCHEME,
      embeddedLibraryProvider(
        () => client.start(),
        (uri) => client.sendRequest(EmbeddedLibraryRequestType, { uri })
      )
    )
  )

  // Legalese AI agent-core ports shared by every agent session in this
  // window (@repo/legalese-agent). Each session — the sidebar chat, the
  // @legalese participant, the l4_evaluate LM tool — gets its own
  // BuiltinTools instance on top of these, so their directive
  // snapshots stay independent.
  const aiWorkspace = new VsCodeWorkspace()
  // Word files are read and reviewed in a worker thread, started the
  // first time a Word tool runs and stopped after a minute without one.
  const docxEngine = new WorkerDocxEngine(
    path.join(context.extensionPath, 'out', 'docx-worker.js')
  )
  context.subscriptions.push({ dispose: () => void docxEngine.close() })
  const aiL4Language = new VsCodeL4Language(client)
  const aiPermissions = new SettingsPermissionPolicy()

  // Register the l4.renderResult command
  context.subscriptions.push(
    vscode.commands.registerCommand(
      cmdRenderResult,
      async (
        verDocId: { uri: string; version: number },
        srcPos: SrcPos,
        directiveType: string
      ) => {
        outputChannel.appendLine(
          `[inspector] Track result: ${directiveType} at line ${srcPos.line}`
        )

        try {
          // Send custom LSP request to get the directive result
          const result = await client.sendRequest(
            EvalDirectiveResultRequestType,
            { verDocId, srcPos, directiveType }
          )

          if (!result) {
            outputChannel.appendLine(
              `[inspector] No result returned from server`
            )
            return
          }

          const directiveId = `${verDocId.uri}:${srcPos.line}:${srcPos.column}`
          const editor = vscode.window.activeTextEditor
          // `body` is the directive's full source span — the inclusive
          // [range.start.line .. range.end.line] slice joined by '\n'.
          // The server now returns the directive's `range` on every
          // DirectiveResult, so a multi-line directive surfaces with
          // its full body for inspector matching + later diff.
          const directiveResult = result as DirectiveResult
          const body = sliceBody(editor?.document, directiveResult.range)

          // Track the section so it receives live updates when the file changes
          openInspectorSections.set(directiveId, {
            uri: verDocId.uri,
            srcPos,
            directiveType,
            body,
          })

          // Reveal the sidebar, wait for it to be ready, then switch to inspector
          await sidebarProvider.revealSidebar()
          await sidebarProvider.waitUntilReady()
          sidebarProvider.switchToTab('inspector')

          // Send the result to the inspector via the sidebar messenger
          const response = await sidebarMessenger.sendRequest(
            AddInspectorResult,
            sidebarWebviewFrontend,
            {
              directiveId,
              srcPos,
              result: directiveResult,
              body,
            }
          )

          if (response.$type === 'scrolled') {
            outputChannel.appendLine(`[inspector] Scrolled to existing result`)
          } else {
            outputChannel.appendLine(`[inspector] Added new result section`)
          }
        } catch (err) {
          outputChannel.appendLine(
            `[inspector] Error: ${err instanceof Error ? err.message : String(err)}`
          )
        }
      }
    )
  )

  // Refresh token colors in webviews when the user changes their color theme,
  // or their own token colors
  context.subscriptions.push(
    vscode.window.onDidChangeActiveColorTheme(() => {
      panelManager.refreshTokenColors()
      ruleTabs.refreshTokenColors()
      dutyTreePanel.refreshTokenColors()
    }),
    vscode.workspace.onDidChangeConfiguration((e) => {
      if (colorSettings.some((s) => e.affectsConfiguration(s))) {
        panelManager.refreshTokenColors()
        ruleTabs.refreshTokenColors()
        dutyTreePanel.refreshTokenColors()
      }
    })
  )

  // Initialize auth + service client
  const auth = new AuthManager(context.secrets, outputChannel)
  const serviceClient = new ServiceClient(auth)

  // Start local MCP proxy — always running, returns empty tools when disconnected.
  // `context.globalStorageUri` is `<userDataDir>/globalStorage/<publisher>.<ext>`,
  // so its grandparent is the user data dir that holds `mcp.json`.
  const userDataPath = path.dirname(
    path.dirname(context.globalStorageUri.fsPath)
  )
  const mcpProxy = new McpProxy(
    auth,
    outputChannel,
    // globalState slot kept for call-site compatibility; no persistent
    // Claude-setup flag is stored any more.
    undefined,
    context.extensionUri.fsPath,
    userDataPath
  )
  context.subscriptions.push(mcpProxy)
  // Announce the proxy via the MCP provider API where available (real
  // VS Code >= 1.101); on other hosts start() falls back to writing the
  // user-level mcp.json. Registration order doesn't matter: the
  // provider returns [] until the port is bound, and start() fires the
  // change event that makes the editor re-query.
  const mcpProviderRegistration = registerL4McpServerDefinitionProvider(
    mcpProxy,
    outputChannel
  )
  if (mcpProviderRegistration) {
    context.subscriptions.push(mcpProviderRegistration)
  }
  mcpProxy.start()

  // L4 tools for Copilot agent mode (and any other vscode.lm client).
  context.subscriptions.push(
    registerLanguageModelTools(
      outputChannel,
      new BuiltinTools(aiWorkspace, aiL4Language, { docx: docxEngine })
    )
  )

  // Register the extension's single URI handler. `/mcp-oauth` goes to
  // the MCP OAuth client (created further down — late-bound ref), and
  // only there: it carries a `code` the legalese.cloud login would take
  // for its own. `/cloud-session` is a link to a cloud session (e.g. a
  // "clone" button on a web page), handled by the cloud handlers, also
  // registered further down. `/clone` clones a git repository, or one
  // folder of it; a cloud session's git URL clones as `/cloud-session`
  // does. Everything else is the legalese.cloud login callback.
  const mcpOAuthRef: {
    handleCallback: (uri: vscode.Uri) => Promise<McpOAuthCallbackResult>
  } = { handleCallback: async () => 'unknown' }
  // A link that arrives before the cloud handlers exist waits for them.
  const earlyCloudLinks: vscode.Uri[] = []
  const cloudLinkRef: { open: (uri: vscode.Uri) => Promise<void> } = {
    open: async (uri) => {
      earlyCloudLinks.push(uri)
    },
  }
  context.subscriptions.push(
    vscode.window.registerUriHandler({
      handleUri: (uri: vscode.Uri) => {
        if (uri.path === '/mcp-oauth') {
          void mcpOAuthRef.handleCallback(uri).then((result) => {
            if (result === 'unknown') {
              void vscode.window.showWarningMessage(
                'This MCP sign-in link has expired or was used already. Sign in again from the Legalese AI settings.'
              )
            }
          })
          return
        }
        if (uri.path === '/cloud-session') {
          void cloudLinkRef.open(uri)
          return
        }
        if (uri.path === CLONE_LINK_PATH) {
          const sid = sessionIdFromGitUrl(
            new URLSearchParams(uri.query).get('url') ?? undefined,
            cloudSessionsApiUrl()
          )
          void (sid
            ? cloudLinkRef.open(
                uri.with({
                  path: '/cloud-session',
                  query: `sid=${sid}&action=clone`,
                })
              )
            : openCloneLink(uri, (line) => outputChannel.appendLine(line)))
          return
        }
        void auth.handleAuthCallback(uri)
      },
    })
  )
  context.subscriptions.push(auth)

  // Register the "Install L4 CLI" command (sidebar dropdown + palette).
  context.subscriptions.push(
    vscode.commands.registerCommand('l4.installCli', async () => {
      await installL4Cli(context.extensionPath, outputChannel)
    })
  )

  // Cross-file rename: anchor on the identifier under the cursor,
  // ask the user for a new name, then drive the LSP references
  // provider to substitute every occurrence (including in importing
  // files). Exposed in the editor context menu and command palette
  // for L4 files — see package.json `commands` / `menus` entries.
  context.subscriptions.push(
    vscode.commands.registerCommand('l4.renameIdentifier', async () => {
      await commandRenameIdentifier(
        new BuiltinTools(aiWorkspace, aiL4Language, { docx: docxEngine })
      )
    })
  )

  // Startup offer flow: only the L4 CLI prompt. The Legalese AI
  // integration (MCP + writing-l4-rules skill) is now opt-in via the
  // sidebar dropdown — no implicit startup modal that nudges the user
  // toward another tool.
  void (async () => {
    await maybeOfferInstallL4Cli(context, outputChannel)
  })()

  // Auto-connect on startup (runs in background, doesn't block activation)
  auth.initialize()

  // Initialize sidebar
  const sidebarMessenger = new Messenger({ debugLog: true })
  initializeSidebarMessenger(
    sidebarMessenger,
    client,
    auth,
    serviceClient,
    outputChannel,
    userDataPath,
    (directiveId) => openInspectorSections.delete(directiveId)
  )

  // Legalese AI services — independent from the jl4 service URL flow.
  // The endpoint is hardcoded (see ai-client.ts) and only
  // overridable via the LEGALESE_AI_ENDPOINT env var for local dev.
  const aiLogger = new AiLogger()
  context.subscriptions.push(aiLogger)
  const aiClient = new AiClient({
    auth,
    logger: aiLogger,
    endpoint: vscodeAiEndpoint,
  })

  // `l4.login` is the stable command id the `@legalese` chat participant
  // hands to `stream.button` when the user isn't signed in. The sidebar
  // calls `auth.login()` directly via its own messenger, so before now
  // there was no need for a command form.
  context.subscriptions.push(
    vscode.commands.registerCommand('l4.login', () => auth.login())
  )

  // The session history (primary sidebar). Built before the
  // conversation store, which tells it when a conversation changes; it
  // opens conversations in the L4 sidebar's chat.
  const sessionHistory = new SessionHistoryProvider(context, sidebarMessenger, {
    frontend: sidebarWebviewFrontend,
    open: async () => {
      await sidebarProvider.revealSidebar()
      await sidebarProvider.waitUntilReady()
      sidebarProvider.switchToTab('ai-chat')
    },
  })
  context.subscriptions.push(sessionHistory)

  const aiStore = new FileConversationStore(
    path.join(context.globalStorageUri.fsPath, 'ai', 'conversations'),
    aiLogger,
    () => auth.getUserStorageKey(),
    () => sessionHistory.changed({ local: true })
  )
  // Saved sessions are per user, and the list is empty until the user is
  // known. The history view can open (and start the extension) before
  // sign-in is restored: list again once it is, or when the key changes.
  context.subscriptions.push(
    auth.onDidChange(() =>
      sessionHistory.changed({ local: true, cloud: true, fresh: true })
    ),
    vscode.workspace.onDidChangeConfiguration((e) => {
      if (e.affectsConfiguration('legaleseAi.apiKey')) {
        sessionHistory.changed({ local: true })
      }
    })
  )
  // UserInteraction port for the sidebar chat. The chat service and
  // dispatcher are built before the sidebar messenger, so its outbound
  // channels start as no-ops; registerAiChatHandlers plugs in the
  // webview senders and resolves its pending approvals / questions.
  const aiInteraction = new WebviewUserInteraction()
  const aiMcpClient = new McpToolClient(mcpProxy, aiLogger)
  // OAuth client for protected MCP servers: discovery, dynamic client
  // registration, PKCE browser flow (redirect through the extension's
  // URI handler above), token storage in SecretStorage.
  const mcpOAuth = new McpOAuthManager(
    context.secrets,
    aiLogger,
    `${vscode.env.uriScheme}://${context.extension.id.toLowerCase()}/mcp-oauth`
  )
  mcpOAuthRef.handleCallback = (uri) => mcpOAuth.handleCallback(uri)
  // The extension's own MCP server list (globalState). Every enabled
  // server runs on our own client (http/sse/stdio + OAuth); VS Code's
  // mcp.json is only an import catalog surfaced in the settings UI.
  const vsMcpTools = new VsCodeMcpTools(
    userDataPath,
    aiLogger,
    () => auth.isAiUsable(),
    context.globalState,
    mcpOAuth
  )
  context.subscriptions.push(vsMcpTools)
  // Bust the MCP tool cache when the connection state flips: a newly
  // connected jl4-service might expose a different set of deployed
  // rules than we had cached from the disconnected fallback path.
  // Auth changes also (re)connect the user's enabled MCP servers —
  // this is what makes "toggled-on servers start on login" work.
  context.subscriptions.push(
    auth.onDidChange(() => {
      aiMcpClient.invalidate()
      void vsMcpTools.autoStart()
    })
  )
  // Boot-time pass: connects immediately when a persisted session (or
  // API key) is already usable; otherwise the auth listener above
  // picks it up after login.
  void vsMcpTools.autoStart()

  // Register the `@legalese` chat participant. Tool discovery happens
  // inside the participant via `vscode.lm.tools` + BUILTIN_TOOLS, so no
  // explicit MCP client is wired through here — VS Code's MCP layer
  // surfaces the L4 Rules server (registered in mcp.json) alongside
  // any other tools the user has installed.
  context.subscriptions.push(
    registerChatParticipant({
      auth,
      aiClient,
      logger: aiLogger,
      tools: new BuiltinTools(aiWorkspace, aiL4Language, {
        docx: docxEngine,
        auth,
      }),
      permissions: aiPermissions,
      iconPath: vscode.Uri.joinPath(context.extensionUri, 'static', 'icon.png'),
    })
  )
  const dispatcher = new ToolDispatcher({
    logger: aiLogger,
    tools: new BuiltinTools(aiWorkspace, aiL4Language, {
      docx: docxEngine,
      auth,
    }),
    permissions: aiPermissions,
    interaction: aiInteraction,
    // Deployed rules (l4-rules__*), the user's MCP servers (vsmcp__*),
    // then web fetch through VS Code (web__fetch), advertised after the
    // built-ins in this order. Sidebar only: cloud sessions fetch through
    // the AI service instead.
    providers: [aiMcpClient, vsMcpTools, new WebFetchTools(vscodeLmTools)],
  })
  // Pulled from the extension's own packageJSON so a bumped release
  // (and users running older pre-release builds) are both stamped
  // correctly into the initial conversation context.
  const extensionVersion =
    (context.extension?.packageJSON as { version?: string } | undefined)
      ?.version ?? 'unknown'
  const chatService = new ChatService({
    auth,
    store: aiStore,
    aiClient,
    logger: aiLogger,
    dispatcher,
    interaction: aiInteraction,
    l4: aiL4Language,
    editor: new VsCodeEditorContext(),
    getMethodology: () =>
      vscode.workspace.getConfiguration().get<string>('legaleseAi.methodology'),
    extensionVersion,
  })

  // Cloud sessions: inert until
  // `legaleseAi.cloudSessions.enabled` is on —
  // nothing polls or calls out before a session is started or opened.
  // Their chat events take the same path as the local chat service's.
  const cloudSessions = createCloudSessions({
    auth,
    client,
    mcp: vsMcpTools,
    emitChat: (event) => aiInteraction.emit(event),
    logger: aiLogger,
    storage: context.globalState,
    summarizeTitle: (text) => aiClient.summarizeTitle(text),
  })
  context.subscriptions.push(cloudSessions)

  // Instantiate the sidebar provider BEFORE wiring AI chat handlers
  // so the handlers can subscribe to its visibility event and buffer
  // chat events while the webview is hidden. The provider itself
  // doesn't need the webview resolved to answer isVisible() — it
  // returns false pre-resolve, which is the right default (queue
  // until the view paints).
  const sidebarProvider = new SidebarProvider(
    context,
    sidebarMessenger,
    auth,
    outputChannel
  )

  // A minor or major version behind the Marketplace: the sidebar's footer
  // asks for the update.
  const requiredUpdate = new RequiredUpdate({
    installed: extensionVersion,
    editor: {
      version: vscode.version,
      platform: `${process.platform}-${process.arch}`,
    },
    fetchPublished: async () => {
      const res = await fetch(
        `https://marketplace.visualstudio.com/_apis/public/gallery/vscode/${context.extension.id.replace('.', '/')}/latest`,
        {
          headers: { Accept: 'application/json;api-version=7.2-preview.1' },
          signal: AbortSignal.timeout(15_000),
        }
      )
      if (!res.ok) throw new Error(`HTTP ${res.status}`)
      return res.json()
    },
    install: async () => {
      await vscode.commands.executeCommand(
        'workbench.extensions.installExtension',
        context.extension.id
      )
    },
    // VS Code keeps each version in a folder of its own, side by side:
    // `legalese.l4-vscode-1.7.126`, with the platform after it if it has one.
    versionsOnDisk: async () => {
      const prefix = `${context.extension.id.toLowerCase()}-`
      const folders = await fs.promises.readdir(
        path.dirname(context.extensionPath)
      )
      return folders
        .filter((name) => name.toLowerCase().startsWith(prefix))
        .map((name) => name.slice(prefix.length))
    },
    reloadedFrom: {
      get: () => context.globalState.get<string>('requiredUpdate.reloadedFrom'),
      set: async (version) => {
        await context.globalState.update('requiredUpdate.reloadedFrom', version)
      },
    },
    // Restarting the extension host alone would start the old version again.
    reloadWindow: async () => {
      await vscode.commands.executeCommand('workbench.action.reloadWindow')
    },
    stepChanged: (step) => {
      if (!sidebarProvider.getView()) return
      sidebarMessenger.sendNotification(
        RequiredUpdateChanged,
        sidebarWebviewFrontend,
        { step }
      )
    },
    installFailed: (reason) => {
      const download = 'Download from GitHub'
      void vscode.window
        .showErrorMessage(
          `The L4 Tools update could not be installed: ${reason}`,
          download
        )
        .then((choice) => {
          if (choice !== download) return
          void vscode.env.openExternal(
            vscode.Uri.parse(
              'https://github.com/legalese/l4-ide/releases/latest'
            )
          )
        })
    },
    log: (line) => outputChannel.appendLine(line),
  })
  sidebarMessenger.onRequest(GetRequiredUpdate, () => ({
    step: requiredUpdate.step,
  }))
  sidebarMessenger.onNotification(RequestRequiredUpdate, () => {
    void requiredUpdate.proceed()
  })
  context.subscriptions.push(requiredUpdate)
  // An extension run from source can't be updated from the Marketplace.
  if (context.extensionMode === vscode.ExtensionMode.Production) {
    requiredUpdate.start()
  }

  // The "Show deploy preview" lens: the sidebar's Deploy tab, on that rule's card.
  context.subscriptions.push(
    vscode.commands.registerCommand(
      'l4.showDeployPreview',
      async (_verDocId: unknown, exportName: string) => {
        await sidebarProvider.revealSidebar()
        await sidebarProvider.waitUntilReady()
        sidebarProvider.showDeployPreview(exportName)
      }
    )
  )

  context.subscriptions.push(
    registerAiChatHandlers({
      messenger: sidebarMessenger,
      frontend: sidebarWebviewFrontend,
      auth,
      service: chatService,
      store: aiStore,
      aiClient,
      logger: aiLogger,
      interaction: aiInteraction,
      permissions: aiPermissions,
      dispatcher,
      visibility: sidebarProvider,
      mcp: aiMcpClient,
      vsMcp: vsMcpTools,
      serviceClient,
      extensionPath: context.extensionPath,
      history: sessionHistory,
    })
  )

  const cloudHandlers = registerCloudHandlers({
    messenger: sidebarMessenger,
    frontend: sidebarWebviewFrontend,
    cloud: cloudSessions,
    logger: aiLogger,
    storage: context.globalState,
    account: () => {
      const user = auth.getUserId()
      const org = auth.getCloudOrgSlug()
      return user && org ? `${user}:${org}` : undefined
    },
    visibility: sidebarProvider,
    reveal: async () => {
      await sidebarProvider.revealSidebar()
      await sidebarProvider.waitUntilReady()
      sidebarProvider.switchToTab('ai-chat')
    },
    history: sessionHistory,
  })
  context.subscriptions.push(cloudHandlers)
  cloudLinkRef.open = (uri) => cloudHandlers.openLink(uri)
  for (const uri of earlyCloudLinks.splice(0)) void cloudHandlers.openLink(uri)

  context.subscriptions.push(
    vscode.window.registerWebviewViewProvider(
      SIDEBAR_WEBVIEW_TYPE,
      sidebarProvider,
      { webviewOptions: { retainContextWhenHidden: true } }
    ),
    vscode.window.registerWebviewViewProvider(
      SESSION_HISTORY_VIEW_TYPE,
      sessionHistory,
      { webviewOptions: { retainContextWhenHidden: true } }
    )
  )

  // When the user changes the MCP port in Settings, rebind the proxy
  // on the new port and refresh the sidebar so the displayed port
  // matches. The MCP server is bound at startup and stays put
  // otherwise — without this listener, a setting change wouldn't
  // take effect until the extension is reloaded.
  context.subscriptions.push(
    vscode.workspace.onDidChangeConfiguration(async (e) => {
      if (!e.affectsConfiguration('jl4.mcpPort')) return
      outputChannel.appendLine(
        '[extension] jl4.mcpPort changed — restarting MCP proxy'
      )
      try {
        await mcpProxy.restart()
      } catch (err) {
        outputChannel.appendLine(
          `[extension] MCP proxy restart failed: ${err instanceof Error ? err.message : String(err)}`
        )
      }
      await sidebarProvider.refreshConnectionStatus()
    })
  )

  // Register command to open/focus the L4 sidebar from the editor title bar
  context.subscriptions.push(
    vscode.commands.registerCommand('l4.openSidebar', () => {
      vscode.commands.executeCommand(`${SIDEBAR_WEBVIEW_TYPE}.focus`)
    })
  )

  // "L4 Tools" in the status bar opens the same sidebar. The lowest
  // priority puts it last on the right, just left of the notification bell.
  const statusBarButton = vscode.window.createStatusBarItem(
    'l4.tools',
    vscode.StatusBarAlignment.Right,
    Number.MIN_SAFE_INTEGER
  )
  statusBarButton.name = 'L4 Tools'
  statusBarButton.text = '$(l4-logo) L4 Tools'
  statusBarButton.tooltip = 'Open L4 Tools'
  // Without it, screen readers also read out the icon's name.
  statusBarButton.accessibilityInformation = { label: 'L4 Tools' }
  statusBarButton.command = 'l4.openSidebar'
  statusBarButton.show()
  context.subscriptions.push(statusBarButton)

  // Gear icon in the L4 sidebar title bar → this extension's settings.
  context.subscriptions.push(
    vscode.commands.registerCommand('l4.openExtensionSettings', () => {
      vscode.commands.executeCommand(
        'workbench.action.openSettings',
        '@ext:legalese.l4-vscode'
      )
    })
  )

  // Right-click → "Ask Legalese AI about this". Quotes the editor
  // selection (falls back to the whole file when nothing is
  // selected), reveals the sidebar, switches to the AI tab, and
  // seeds the chat draft so the user can type their question on the
  // next line.
  context.subscriptions.push(
    vscode.commands.registerCommand(
      'legaleseAi.askAboutSelection',
      async () => {
        const editor = vscode.window.activeTextEditor
        if (!editor) {
          vscode.window.showInformationMessage(
            'Open a file first, then select the text you want to ask about.'
          )
          return
        }
        const sel = editor.selection
        const body = sel.isEmpty
          ? editor.document.getText()
          : editor.document.getText(sel)
        const rel = vscode.workspace.asRelativePath(editor.document.uri, false)
        const lang = editor.document.languageId || ''
        const range = sel.isEmpty
          ? ''
          : ` (lines ${sel.start.line + 1}–${sel.end.line + 1})`
        const draft = `About \`${rel}\`${range}:\n\n\`\`\`${lang}\n${body}\n\`\`\`\n\n`
        await sidebarProvider.revealSidebar()
        await sidebarProvider.waitUntilReady()
        sidebarProvider.switchToTab('ai-chat')
        const { AiChatSeedDraft } = await import('jl4-client-rpc')
        sidebarMessenger.sendNotification(
          AiChatSeedDraft,
          sidebarWebviewFrontend,
          { text: draft }
        )
      }
    )
  )

  // Refresh sidebar token colors on theme change (alongside panels), and when
  // the user changes their own token colors
  context.subscriptions.push(
    vscode.window.onDidChangeActiveColorTheme(() => {
      sidebarProvider.refreshTokenColors()
    }),
    vscode.workspace.onDidChangeConfiguration((e) => {
      if (colorSettings.some((s) => e.affectsConfiguration(s)))
        sidebarProvider.refreshTokenColors()
    })
  )

  // Push active L4 file to sidebar when editor changes. A rendered
  // output file (html/xml/json/txt) that sits next to a same-named
  // `.l4` source still has a render target, so we resolve it to that
  // sibling — this keeps the Render tab usable while the user is
  // looking at the generated document, and keeps `activeFileUri` an L4
  // uri for every other consumer (deploy, exported functions, …).
  // The Interview's tab and a decision graph's, which have no text, keep the sidebar on the
  // file of their rule.
  const RENDER_OUTPUT_EXTS = new Set(['.html', '.htm', '.xml', '.json', '.txt'])
  // VS Code may say that no text editor is active just before it says that the Interview's
  // tab is: the sidebar is cleared only if no file has been named a moment later, so that
  // it does not drop the file and take it up again.
  let clearSoon: ReturnType<typeof setTimeout> | undefined
  function showInSidebar(uri: string, version: number) {
    if (clearSoon) clearTimeout(clearSoon)
    clearSoon = undefined
    sidebarProvider.notifyActiveFile(uri, version)
  }
  function clearSidebar() {
    if (clearSoon) clearTimeout(clearSoon)
    clearSoon = setTimeout(() => {
      clearSoon = undefined
      sidebarProvider.clearActiveFile()
    }, 100)
  }
  async function showFileInSidebar(file: vscode.Uri) {
    try {
      const doc = await vscode.workspace.openTextDocument(file)
      showInSidebar(doc.uri.toString(), doc.version)
    } catch {
      clearSidebar()
    }
  }
  askMePanel.onDidBecomeActive((file) => void showFileInSidebar(file))
  dutyTreePanel.onDidBecomeActive((file) => void showFileInSidebar(file))
  onDecisionGraphActive = (file) => void showFileInSidebar(file)
  ruleTabs.onDidBecomeActive((file) => void showFileInSidebar(file))

  async function notifySidebarActiveFile(
    editor: vscode.TextEditor | undefined
  ) {
    const doc = editor?.document
    if (doc && doc.languageId === 'l4') {
      showInSidebar(doc.uri.toString(), doc.version)
      return
    }
    if (doc && doc.uri.scheme === 'file') {
      const ext = path.extname(doc.uri.fsPath).toLowerCase()
      if (RENDER_OUTPUT_EXTS.has(ext)) {
        const base = path.basename(doc.uri.fsPath, ext)
        const sibling = vscode.Uri.file(
          path.join(path.dirname(doc.uri.fsPath), base + '.l4')
        )
        if (fs.existsSync(sibling.fsPath)) {
          try {
            const sibDoc = await vscode.workspace.openTextDocument(sibling)
            showInSidebar(sibDoc.uri.toString(), sibDoc.version)
            return
          } catch {
            // Fall through to clear on any open failure.
          }
        }
      }
    }
    const ruleFile = doc
      ? undefined
      : (askMePanel.activeFile() ??
        dutyTreePanel.activeFile() ??
        (panelManager.getPanel()?.active ? vizFile : undefined) ??
        ruleTabs.activeFile())
    if (ruleFile) {
      await showFileInSidebar(ruleFile)
      return
    }
    clearSidebar()
  }

  // When the sidebar webview first loads, send the current active file
  sidebarMessenger.onNotification(WebviewFrontendIsReadyNotification, () => {
    outputChannel.appendLine('[sidebar] Webview is ready')
    sidebarProvider.markReady()
    notifySidebarActiveFile(vscode.window.activeTextEditor)
    sidebarProvider.refreshTokenColors()
  })

  context.subscriptions.push(
    vscode.window.onDidChangeActiveTextEditor(notifySidebarActiveFile)
  )

  // An error appearing or clearing in the active file, or in a module it
  // imports, changes whether the file can be deployed. The LSP sends no
  // l4/directiveResultsUpdated for a file that fails to typecheck, so the
  // diagnostics are what tell the sidebar to ask again.
  context.subscriptions.push(
    vscode.languages.onDidChangeDiagnostics((e) => {
      if (e.uris.some((u) => u.path.endsWith('.l4'))) {
        sidebarProvider.refreshExportedFunctions()
      }
    })
  )

  // Start the client. This will also launch the server
  try {
    await client.start()
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err)
    outputChannel.appendLine(
      `[client] Couldn't connect to the language server: ${msg}`
    )
    showTimedWarningMessage(
      `Couldn't connect to the L4 language server. L4 language features are unavailable. Install l4 on your PATH, or set jl4.serverExecutablePath in settings.`
    )
    return
  }

  // After evaluation completes, the LSP sends l4/directiveResultsUpdated with all
  // current directive results. Forward them to the inspector webview as SyncInspectorResults.
  // This replaces the old onDidChangeDiagnostics + per-directive request approach,
  // eliminating the race condition where evaluation hadn't completed yet.
  context.subscriptions.push(
    vscode.workspace.onDidCloseTextDocument((doc) => {
      aiL4Language.forgetDocument(doc.uri.toString())
    })
  )
  context.subscriptions.push(
    client.onNotification(
      'l4/fileChecked',
      (params: {
        uri: string
        version: number | null
        diagnostics: WireDiagnostic[]
      }) => {
        aiL4Language.recordFileChecked(
          params.uri,
          params.version ?? null,
          params.diagnostics ?? []
        )
      }
    )
  )
  context.subscriptions.push(
    client.onNotification(
      'l4/directiveResultsUpdated',
      (params: {
        uri: string
        results: Array<{
          directiveId: string
          prettyText: string
          success: boolean | null
          body: string
        }>
      }) => {
        // Mirror the results into the AI tool's cache so a later
        // l4__evaluate call can surface them without a second compile.
        aiL4Language.recordDirectiveResults(params.uri, params.results)

        // Refresh sidebar — the LSP just finished compiling this file,
        // so exported functions may have changed
        const editor = vscode.window.activeTextEditor
        if (editor && editor.document.uri.toString() === params.uri) {
          notifySidebarActiveFile(editor)
        }

        // Only update inspector if the sidebar is open
        if (!sidebarProvider.getView()) return

        // Prepend the URI so directiveIds match the VS Code webview's "uri:line:col" format
        const results = params.results.map((r) => ({
          ...r,
          directiveId: `${params.uri}:${r.directiveId}`,
        }))

        sidebarMessenger.sendNotification(
          SyncInspectorResults,
          sidebarWebviewFrontend,
          {
            uri: params.uri,
            results,
          }
        )
      }
    )
  )
}

export async function deactivate(): Promise<void> {
  if (!client) {
    return undefined
  }
  await client.dispose()
}
