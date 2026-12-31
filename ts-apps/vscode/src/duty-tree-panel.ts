import * as path from 'path'
import * as vscode from 'vscode'
import { Messenger } from 'vscode-messenger'
import type { WebviewTypeMessageParticipant } from 'vscode-messenger-common'
import {
  DutyTreePick,
  DutyTreeRequestType,
  RequestRevealLocation,
  ShowDutyTree,
  WebviewFrontendIsReadyNotification,
  type DutyTreeTarget,
} from 'jl4-client-rpc'
import { PanelManager } from './webview-panel.js'
import { revealLocation } from './reveal-location.js'
import type { VSCodeL4LanguageClient } from './vscode-l4-language-client.js'

/** The "Duty tree" code lens's command: `[verDocId, target]`. */
export const cmdDutyTree = 'l4.dutyTree'

const dutyFrontend: WebviewTypeMessageParticipant = {
  type: 'webview',
  webviewType: 'l4DutyTree',
}

const shown = (name: string) => name.replace(/`/g, '')
const messageOf = (e: unknown) => (e instanceof Error ? e.message : String(e))

/**
 * The Duty tree tab ("Duty tree · rule"): one panel, which the "Duty tree" lens of a contract
 * rule, or of a `#TRACE`, opens: the rule's is the tree alone, the `#TRACE`'s has its timeline.
 * It follows the file's edits; while the file has an error it keeps the last tree.
 */
export class DutyTreePanel {
  #shown: { uri: string; target: DutyTreeTarget } | undefined
  #registered: vscode.WebviewPanel | undefined
  #onActive: ((file: vscode.Uri) => void) | undefined
  /** The tree asked for last: an answer to an earlier question must not replace it. */
  #asked = 0
  #pending: ReturnType<typeof setTimeout> | undefined
  readonly #panels: PanelManager
  // The tab may be behind another one: it is still brought to the front when the tree is sent,
  // or stays there, following an edit.
  readonly #messenger = new Messenger({
    debugLog: false,
    ignoreHiddenViews: false,
  })

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly client: () => VSCodeL4LanguageClient,
    private readonly outputChannel: vscode.OutputChannel
  ) {
    this.#panels = new PanelManager({
      viewType: dutyFrontend.webviewType,
      title: 'Duty tree',
      position: 'below',
      htmlSubpath: 'duties',
      onDispose: async () => {
        clearTimeout(this.#pending)
        this.#asked++
        this.#shown = undefined
        this.#registered = undefined
      },
    })
    this.#messenger.onNotification(WebviewFrontendIsReadyNotification, () =>
      this.#panels.markFrontendAsReady()
    )
    this.#messenger.onNotification(RequestRevealLocation, (p) =>
      revealLocation(p.uri, p.line)
    )
    this.#messenger.onNotification(DutyTreePick, ({ uri, trace }) => {
      if (this.#shown?.uri !== uri) return
      void this.#show(uri, { ...this.#shown.target, trace })
    })
  }

  /** The "Duty tree" lens: open the tab on this rule, or this `#TRACE`. */
  async open(uri: string, target: DutyTreeTarget) {
    try {
      await this.#show(uri, target)
    } catch (e) {
      this.outputChannel.appendLine(`[duty tree] ${messageOf(e)}`)
      void vscode.window.showWarningMessage(
        `Could not open the duty tree: ${messageOf(e)}`
      )
    }
  }

  async #show(uri: string, target: DutyTreeTarget, edited = false) {
    const asked = ++this.#asked
    const tree = await this.client().sendRequest(DutyTreeRequestType, {
      textDocument: { uri },
      ...target,
    })
    if (asked !== this.#asked || !tree) return
    // an edit leaves the tab where it is: it may be behind the file that is edited
    if (!edited) await this.#panels.render(this.context, vscode.Uri.parse(uri))
    const panel = this.#panels.getPanel()
    if (!panel) return
    if (this.#registered !== panel) {
      this.#messenger.registerWebviewPanel(panel)
      this.#registered = panel
      panel.onDidChangeViewState(() => {
        const file = this.activeFile()
        if (file) this.#onActive?.(file)
      })
    }
    // the rule may be found by its #TRACE; from now on it is followed by its name
    // (and the `#TRACE` by its place, also while an edit has taken it out)
    const trace = tree.run?.index ?? target.trace
    this.#shown = {
      uri,
      target: {
        ...(tree.rule !== null ? { rule: tree.rule } : {}),
        ...(tree.line !== null ? { line: tree.line } : {}),
        ...(trace !== undefined ? { trace } : {}),
      },
    }
    panel.title = `Duty tree · ${shown(tree.rule ?? tree.title)}`
    await this.#panels.getWebviewFrontendIsReadyPromise()
    if (asked !== this.#asked) return
    await this.#messenger.sendRequest(ShowDutyTree, dutyFrontend, {
      uri,
      file: path.posix.basename(vscode.Uri.parse(uri).path),
      tree,
    })
  }

  /** An edit of the file: the tree is drawn again. Typing sends many edits; only the last one
   *  in a short pause counts. */
  documentChanged(verDocId: { uri: string }) {
    if (this.#shown?.uri !== verDocId.uri) return
    clearTimeout(this.#pending)
    this.#pending = setTimeout(() => {
      const now = this.#shown
      if (now?.uri !== verDocId.uri) return
      this.#show(now.uri, now.target, true).catch((e: unknown) =>
        this.outputChannel.appendLine(
          `[duty tree] Following the edit failed: ${messageOf(e)}`
        )
      )
    }, 400)
  }

  /** The file of the tree, while the tab is the active editor. */
  activeFile(): vscode.Uri | undefined {
    return this.#panels.getPanel()?.active && this.#shown
      ? vscode.Uri.parse(this.#shown.uri)
      : undefined
  }

  /** Tell `f` the tree's file whenever the tab becomes the active editor, so that the sidebar
   *  can keep to that file, as it does to an editor's. */
  onDidBecomeActive(f: (file: vscode.Uri) => void) {
    this.#onActive = f
  }

  /** The editor's colours for L4 changed. */
  refreshTokenColors() {
    this.#panels.refreshTokenColors()
  }
}
