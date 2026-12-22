import * as vscode from 'vscode'
import { Messenger } from 'vscode-messenger'
import type { WebviewTypeMessageParticipant } from 'vscode-messenger-common'
import {
  AskShowOnLadder,
  GetExportedFunctionsRequestType,
  ShowAskMe,
  WebviewFrontendIsReadyNotification,
  makeLspRelayRequestType,
  type AskMeInfo,
  type ExportedFunctionInfo,
} from 'jl4-client-rpc'
import { PanelManager } from './webview-panel.js'
import type { VSCodeL4LanguageClient } from './vscode-l4-language-client.js'

/** The "Interview" code lens's command: `[verDocId, srcPos, fnName]`. */
export const cmdAskMe = 'l4.askMe'

type VerDocId = AskMeInfo['verDocId']
type SrcPos = AskMeInfo['srcPos']

const askFrontend: WebviewTypeMessageParticipant = {
  type: 'webview',
  webviewType: 'l4Ask',
}

const shown = (name: string) => name.replace(/`/g, '')

/**
 * The Interview tab ("Interview · rule"): one panel, which the "Interview" lens opens on a rule. It asks the
 * language server for the query plan through this extension, and follows the rule's edits.
 */
export class AskMePanel {
  #rule: AskMeInfo | undefined
  #registered: vscode.WebviewPanel | undefined
  #onActive: ((file: vscode.Uri) => void) | undefined
  readonly #panels: PanelManager
  readonly #messenger = new Messenger({ debugLog: false })

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly client: () => VSCodeL4LanguageClient,
    private readonly outputChannel: vscode.OutputChannel,
    /** Open the rule's ladder with these answers. */
    private readonly showOnLadder: (
      verDocId: VerDocId,
      srcPos: SrcPos,
      answers: Record<string, boolean>
    ) => Promise<void>
  ) {
    this.#panels = new PanelManager({
      viewType: askFrontend.webviewType,
      title: 'Interview',
      position: vscode.ViewColumn.Beside,
      htmlSubpath: 'ask',
      onDispose: async () => {
        this.#rule = undefined
        this.#registered = undefined
      },
    })
    this.#messenger.onNotification(WebviewFrontendIsReadyNotification, () =>
      this.#panels.markFrontendAsReady()
    )
    this.#messenger.onRequest(
      makeLspRelayRequestType<object, unknown>(),
      (req) => this.client().sendRequest(req.requestType, req.params)
    )
    this.#messenger.onNotification(AskShowOnLadder, async (msg) => {
      try {
        await this.showOnLadder(msg.verDocId, msg.srcPos, msg.answers)
      } catch (e) {
        this.outputChannel.appendLine(
          `[interview] Decision graph failed: ${e instanceof Error ? e.message : String(e)}`
        )
      }
    })
  }

  /** The "Interview" lens: open the tab on this rule. */
  async open(verDocId: VerDocId, srcPos: SrcPos, fnName: string) {
    const info = await this.#describe(verDocId, srcPos, fnName)
    this.#rule = info
    await this.#panels.render(this.context, vscode.Uri.parse(verDocId.uri))
    const panel = this.#panels.getPanel()
    if (!panel) return
    // The Interview is answered from the keyboard: it takes the focus, from the editor or the
    // sidebar it was opened from. (The decision graph leaves the focus where it is.)
    panel.reveal(undefined, false)
    panel.title = `Interview · ${shown(fnName)}`
    if (this.#registered !== panel) {
      this.#messenger.registerWebviewPanel(panel)
      this.#registered = panel
      panel.onDidChangeViewState(() => {
        const file = this.activeFile()
        if (file) this.#onActive?.(file)
      })
    }
    await this.#panels.getWebviewFrontendIsReadyPromise()
    await this.#messenger.sendRequest(ShowAskMe, askFrontend, info)
  }

  /** The file of the rule the tab is on, while the tab is the active editor. */
  activeFile(): vscode.Uri | undefined {
    const panel = this.#panels.getPanel()
    return panel?.active && this.#rule
      ? vscode.Uri.parse(this.#rule.verDocId.uri)
      : undefined
  }

  /** Tell `f` the rule's file whenever the tab becomes the active editor, so that the
   *  sidebar can keep to that file, as it does to an editor's. */
  onDidBecomeActive(f: (file: vscode.Uri) => void) {
    this.#onActive = f
  }

  #pending: ReturnType<typeof setTimeout> | undefined

  /** An edit of the rule's file: the tab works the route out again, keeping its answers.
   *  Typing sends many edits; only the last one in a short pause counts. */
  documentChanged(verDocId: VerDocId) {
    const rule = this.#rule
    if (!rule || rule.verDocId.uri !== verDocId.uri) return
    if (this.#pending) clearTimeout(this.#pending)
    this.#pending = setTimeout(() => {
      this.#pending = undefined
      void this.#follow(verDocId).catch((e: unknown) =>
        this.outputChannel.appendLine(
          `[interview] Following the edit failed: ${e instanceof Error ? e.message : String(e)}`
        )
      )
    }, 400)
  }

  async #follow(verDocId: VerDocId) {
    const rule = this.#rule
    if (!rule || rule.verDocId.uri !== verDocId.uri) return
    // The rule may have moved: its "Interview" lens says where it is now.
    const lenses =
      (await vscode.commands.executeCommand<vscode.CodeLens[]>(
        'vscode.executeCodeLensProvider',
        vscode.Uri.parse(verDocId.uri)
      )) ?? []
    const lens = lenses.find(
      (l) =>
        l.command?.command === cmdAskMe &&
        l.command.arguments?.[2] === rule.fnName
    )
    const srcPos: SrcPos = lens?.command?.arguments?.[1] ?? rule.srcPos
    const info = await this.#describe(verDocId, srcPos, rule.fnName)
    if (this.#rule?.fnName !== rule.fnName) return
    this.#rule = info
    await this.#messenger.sendRequest(ShowAskMe, askFrontend, info)
  }

  /** The heading: the rule's `@export` text and its parameters' `@desc`. */
  async #describe(
    verDocId: VerDocId,
    srcPos: SrcPos,
    fnName: string
  ): Promise<AskMeInfo> {
    let fn: ExportedFunctionInfo | undefined
    try {
      const r = await this.client().sendRequest(
        GetExportedFunctionsRequestType,
        {
          verDocId,
        }
      )
      const fns = r?.functions ?? []
      fn =
        fns.find((f) => f.srcLine === srcPos.line) ??
        fns.find((f) => shown(f.name) === shown(fnName))
    } catch {
      fn = undefined
    }
    const props = fn?.parameters?.properties ?? {}
    return {
      verDocId,
      srcPos,
      fnName,
      title: fn?.description?.trim() || shown(fnName),
      params: Object.entries(props)
        .filter(([, p]) => p.description?.trim())
        .map(([name, p]) => ({ name, desc: p.description.trim() })),
    }
  }
}
