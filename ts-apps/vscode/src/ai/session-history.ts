/**
 * The Legalese AI session history: a webview of its own in the primary
 * sidebar, next to the chat in the L4 sidebar. It lists local and cloud
 * conversations through the chat's own requests (`AiConversationList`,
 * `AiCloudSessionList`, rename, archive, delete), which answer any view
 * on the sidebar messenger. What only the chat knows (which conversation
 * is open, which run) comes through here, and so do clicks that open a
 * conversation or start a new one in the chat.
 */
import * as vscode from 'vscode'
import type { Messenger } from 'vscode-messenger'
import type {
  NotificationType,
  WebviewTypeMessageParticipant,
} from 'vscode-messenger-common'
import {
  AiConversationOpen,
  AiConversationRemoved,
  AiConversationStartNew,
  AiHistoryActivityChanged,
  AiHistoryActivityGet,
  AiHistoryChanged,
  AiHistoryNew,
  AiHistoryOpen,
  AiHistoryShow,
  AiHistoryVisibility,
  type AiHistoryActivity,
} from 'jl4-client-rpc'
import { getWebviewContent } from '../webview-panel.js'

export const SESSION_HISTORY_VIEW_TYPE = 'l4.aiSessions'

export const sessionHistoryFrontend: WebviewTypeMessageParticipant = {
  type: 'webview',
  webviewType: SESSION_HISTORY_VIEW_TYPE,
}

/** Which part of the list changed; `fresh` fetches the cloud list from
 *  the server rather than the cache. */
export interface HistoryParts {
  local?: boolean
  cloud?: boolean
  fresh?: boolean
}

/** What the chat and cloud handlers tell the history, and ask it. */
export interface SessionHistoryHooks {
  /** A turn runs in the conversation, or it waits for the user, as the
   *  chat last reported. */
  isRunning(id: string): boolean
  changed(parts: HistoryParts): void
  /** A conversation was deleted: the chat lets go of it. */
  removed(id: string): void
}

/** Changes within this window go out as one. */
const CHANGE_DELAY_MS = 150

export class SessionHistoryProvider
  implements vscode.WebviewViewProvider, SessionHistoryHooks, vscode.Disposable
{
  private view: vscode.WebviewView | undefined
  private activity: AiHistoryActivity = {
    currentId: null,
    streamingIds: [],
    waitingIds: [],
  }
  private pending: HistoryParts | undefined
  private timer: ReturnType<typeof setTimeout> | undefined

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly messenger: Messenger,
    private readonly chat: {
      frontend: WebviewTypeMessageParticipant
      /** Bring the chat to the front, ready for messages. */
      open(): Promise<void>
    }
  ) {
    messenger.onNotification(AiHistoryActivityChanged, (activity) => {
      this.activity = activity
      this.toHistory(AiHistoryActivityChanged, activity)
    })
    messenger.onRequest(AiHistoryActivityGet, () => this.activity)
    messenger.onNotification(AiHistoryOpen, ({ id }) => {
      void this.inChat(() =>
        messenger.sendNotification(AiConversationOpen, chat.frontend, { id })
      )
    })
    messenger.onNotification(AiHistoryNew, () => {
      void this.inChat(() =>
        messenger.sendNotification(
          AiConversationStartNew,
          chat.frontend,
          undefined as never
        )
      )
    })
    messenger.onNotification(AiHistoryShow, () => {
      void vscode.commands.executeCommand(`${SESSION_HISTORY_VIEW_TYPE}.focus`)
    })
  }

  resolveWebviewView(view: vscode.WebviewView): void {
    this.view = view
    view.webview.options = {
      enableScripts: true,
      localResourceRoots: [this.context.extensionUri],
    }
    view.webview.html = getWebviewContent(
      this.context,
      view.webview,
      'sessions'
    )
    this.messenger.registerWebviewView(view)
    view.onDidChangeVisibility(() => {
      this.toHistory(AiHistoryVisibility, { visible: view.visible })
      // Back on screen: what changed meanwhile, the cloud from the server.
      if (view.visible) {
        this.toHistory(AiHistoryChanged, {
          local: true,
          cloud: true,
          fresh: true,
        })
      }
    })
    view.onDidDispose(() => {
      if (this.view === view) this.view = undefined
    })
  }

  isRunning(id: string): boolean {
    return (
      this.activity.streamingIds.includes(id) ||
      this.activity.waitingIds.includes(id)
    )
  }

  changed(parts: HistoryParts): void {
    const p = this.pending ?? {}
    this.pending = {
      local: !!(p.local || parts.local),
      cloud: !!(p.cloud || parts.cloud),
      fresh: !!(p.fresh || parts.fresh),
    }
    if (this.timer) return
    this.timer = setTimeout(() => {
      this.timer = undefined
      const send = this.pending
      this.pending = undefined
      if (!send) return
      const params = {
        local: !!send.local,
        cloud: !!send.cloud,
        ...(send.fresh ? { fresh: true } : {}),
      }
      this.toHistory(AiHistoryChanged, params)
      // The chat's empty state lists recent conversations, archived
      // ones left out; it reads the cache, never the server.
      this.messenger.sendNotification(AiHistoryChanged, this.chat.frontend, {
        local: params.local,
        cloud: params.cloud,
      })
    }, CHANGE_DELAY_MS)
  }

  removed(id: string): void {
    this.messenger.sendNotification(AiConversationRemoved, this.chat.frontend, {
      id,
    })
    this.changed({ local: !id.startsWith('cloud:'), cloud: true })
  }

  dispose(): void {
    if (this.timer) clearTimeout(this.timer)
  }

  private async inChat(send: () => void): Promise<void> {
    await this.chat.open()
    send()
  }

  private toHistory<P>(type: NotificationType<P>, params: P): void {
    if (!this.view) return
    this.messenger.sendNotification(type, sessionHistoryFrontend, params)
  }
}
