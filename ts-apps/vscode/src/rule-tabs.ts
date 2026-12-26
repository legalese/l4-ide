import * as vscode from 'vscode'
import { Schema } from 'effect'
import { Messenger } from 'vscode-messenger'
import type { WebviewIdMessageParticipant } from 'vscode-messenger-common'
import {
  OpenCallInTab,
  RenderRuleTab,
  RequestRevealLocation,
  RuleLadderRequestType,
  ToggleSimplify,
  WebviewFrontendIsReadyNotification,
  makeLspRelayRequestType,
  type OpenCallInTabMessage,
} from 'jl4-client-rpc'
import { RenderAsLadderInfo } from '@repo/viz-expr'
import { getWebviewContent } from './webview-panel.js'
import { getTokenColors } from './theme-colors.js'
import { revealLocation } from './reveal-location.js'
import type { VSCodeL4LanguageClient } from './vscode-l4-language-client.js'

const decode = Schema.decodeUnknownSync(RenderAsLadderInfo)

type VerDocId = { uri: string; version: number }

interface Tab {
  readonly panel: vscode.WebviewPanel
  readonly messenger: Messenger
  readonly webview: WebviewIdMessageParticipant
  readonly ready: Promise<void>
  /** Its rule: the rule's name as drawn, and the document it was last drawn from. */
  readonly name: string
  verDocId: VerDocId
  simplify: boolean
  pending?: ReturnType<typeof setTimeout>
}

const shown = (name: string) => name.replace(/`/g, '')
const keyOf = (uri: string, name: string) => `${uri}\n${name}`
const messageOf = (e: unknown) => (e instanceof Error ? e.message : String(e))

/**
 * Rules' decision graphs in tabs of their own, each opened from a call drawn open in a
 * decision graph (the mark after the call's name). A tab follows its rule's edits, and its
 * requests name the rule, so that the language server answers them from its drawing.
 */
export class RuleTabs {
  readonly #tabs = new Map<string, Tab>()
  #onActive: ((file: vscode.Uri) => void) | undefined

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly client: () => VSCodeL4LanguageClient,
    private readonly outputChannel: vscode.OutputChannel,
    /** Where the decision graph is: a rule's tab opens beside it. */
    private readonly column: () => vscode.ViewColumn | undefined
  ) {}

  /** The rule a call drawn open calls, in a tab of its own; its tab, if it has one. */
  async open(msg: OpenCallInTabMessage): Promise<void> {
    try {
      const info = decode(
        await this.client().sendRequest(RuleLadderRequestType, {
          verDocId: msg.verDocId,
          call: msg.call,
          rule: msg.rule,
          simplify: false,
        })
      )
      const open = this.#tabs.get(
        keyOf(info.verDocId.uri, info.funDecl.name.label)
      )
      if (open) {
        open.panel.reveal(undefined, false)
        return
      }
      await this.#show(this.#create(info), info)
    } catch (e) {
      this.outputChannel.appendLine(`[rule tab] ${messageOf(e)}`)
      void vscode.window.showWarningMessage(
        `Could not open the call in its own tab: ${messageOf(e)}`
      )
    }
  }

  /** An edit: each tab of a rule of that document draws it again. Typing sends many edits;
   *  only the last one in a short pause counts. */
  documentChanged(verDocId: VerDocId) {
    for (const tab of this.#tabs.values()) {
      if (tab.verDocId.uri !== verDocId.uri) continue
      if (tab.pending) clearTimeout(tab.pending)
      tab.pending = setTimeout(() => {
        tab.pending = undefined
        void this.#follow(tab, verDocId)
      }, 300)
    }
  }

  /** The file of the rule whose tab is active, if one is: the sidebar stays on it. */
  activeFile(): vscode.Uri | undefined {
    for (const tab of this.#tabs.values())
      if (tab.panel.active) return vscode.Uri.parse(tab.verDocId.uri)
    return undefined
  }

  /** Called with its rule's file when a tab becomes the active one. */
  onDidBecomeActive(f: (file: vscode.Uri) => void) {
    this.#onActive = f
  }

  /** The editor's colours for L4 changed. */
  refreshTokenColors() {
    const colors = getTokenColors()
    for (const tab of this.#tabs.values())
      void tab.panel.webview.postMessage({ type: 'l4-token-colors', colors })
  }

  #create(info: RenderAsLadderInfo): Tab {
    const name = info.funDecl.name.label
    const panel = vscode.window.createWebviewPanel(
      'l4RuleViz',
      `Decision Graph · ${shown(name)}`,
      { viewColumn: this.column() ?? vscode.ViewColumn.Beside },
      { enableScripts: true, retainContextWhenHidden: true }
    )
    panel.webview.html = getWebviewContent(this.context, panel.webview)
    const messenger = new Messenger({ debugLog: false })
    const webview = messenger.registerWebviewPanel(panel)
    let ready!: () => void
    const tab: Tab = {
      panel,
      messenger,
      webview,
      ready: new Promise<void>((r) => (ready = r)),
      name,
      verDocId: info.verDocId,
      simplify: false,
    }
    panel.onDidChangeViewState(() => {
      if (panel.active) this.#onActive?.(vscode.Uri.parse(tab.verDocId.uri))
    })
    messenger.onNotification(WebviewFrontendIsReadyNotification, () => ready())
    messenger.onRequest(makeLspRelayRequestType<object, unknown>(), (req) =>
      this.client().sendRequest(req.requestType, req.params)
    )
    messenger.onNotification(RequestRevealLocation, (p) =>
      revealLocation(p.uri, p.line)
    )
    messenger.onNotification(ToggleSimplify, (m) => {
      tab.simplify = m.shouldSimplify
      void this.#follow(tab, this.#current(tab.verDocId))
    })
    messenger.onNotification(OpenCallInTab, (m) => this.open(m))
    const key = keyOf(info.verDocId.uri, name)
    panel.onDidDispose(() => {
      if (tab.pending) clearTimeout(tab.pending)
      this.#tabs.delete(key)
      // the server keeps the tab's drawing for its requests until then
      void vscode.commands.executeCommand(
        'l4.resetvisualization',
        info.verDocId.uri,
        name
      )
    })
    this.#tabs.set(key, tab)
    return tab
  }

  async #show(tab: Tab, info: RenderAsLadderInfo) {
    tab.verDocId = info.verDocId
    await tab.ready
    await tab.messenger.sendRequest(RenderRuleTab, tab.webview, info)
  }

  /** The tab's rule drawn again, from this version of its document, by its name. */
  async #follow(tab: Tab, verDocId: VerDocId) {
    try {
      const info = decode(
        await this.client().sendRequest(RuleLadderRequestType, {
          verDocId,
          name: tab.name,
          simplify: tab.simplify,
        })
      )
      if (this.#tabs.get(keyOf(tab.verDocId.uri, tab.name)) !== tab) return
      await this.#show(tab, info)
    } catch (e) {
      this.outputChannel.appendLine(
        `[rule tab] Could not draw ${tab.name} again: ${messageOf(e)}`
      )
    }
  }

  /** The document's current version, if it is open; else the one last drawn from. */
  #current(verDocId: VerDocId): VerDocId {
    const doc = vscode.workspace.textDocuments.find(
      (d) => d.uri.toString() === verDocId.uri
    )
    return doc ? { uri: verDocId.uri, version: doc.version } : verDocId
  }
}
