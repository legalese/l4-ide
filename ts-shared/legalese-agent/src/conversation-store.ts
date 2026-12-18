import * as path from 'node:path'
import { promises as fs } from 'node:fs'
import type {
  AiConversation,
  AiConversationSummary,
  AiChatMessage,
} from 'jl4-client-rpc'
import type { ConversationStore, Logger } from './ports.js'

/**
 * File-backed local mirror of conversation state for UI restoration.
 * The AI service owns the canonical LLM history; this store is just for
 * rendering and history navigation. Layout under `rootDir` (VS Code:
 * `{globalStorageUri}/ai/conversations`):
 *
 *   {rootDir}/{userKey}/{id}.json              — live
 *   {rootDir}/{userKey}/{id}.deleted-{ms}.json — tombstoned
 *
 * `userKey` scopes local history per credential (api-key hash or
 * user id). When `getUserKey` returns undefined the store is disabled:
 * reads return empty, writes are dropped with a warning. Chat is
 * gated on `isAiUsable()` upstream so this only fires on misuse.
 * Deletion renames; a future cleanup job reaps tombstones.
 */
export class FileConversationStore implements ConversationStore {
  /** Each conversation's last write (see {@link inOrder}). */
  private readonly writes = new Map<string, Promise<void>>()

  constructor(
    private readonly rootDir: string,
    private readonly logger: Logger,
    private readonly getUserKey: () => string | undefined,
    /** Called after a conversation is written or deleted (the history
     *  view refreshes its list). */
    private readonly onChange: (id: string) => void = () => undefined
  ) {}

  /** Per-user subdirectory resolved on every call so user switches
   *  take effect immediately without requiring the store to be
   *  reconstructed. Returns undefined when no credential is available. */
  private baseDir(): string | undefined {
    const key = this.getUserKey()
    if (!key || !/^[a-zA-Z0-9_-]+$/.test(key)) return undefined
    return path.join(this.rootDir, key)
  }

  async list(): Promise<AiConversationSummary[]> {
    const dir = this.baseDir()
    if (!dir) return []
    const files = await this.safeReaddir(dir)
    const summaries: AiConversationSummary[] = []
    for (const f of files) {
      if (!f.endsWith('.json') || f.includes('.deleted-')) continue
      try {
        const raw = await fs.readFile(path.join(dir, f), 'utf-8')
        const conv = JSON.parse(raw) as AiConversation
        summaries.push({
          id: conv.id,
          title: conv.title,
          model: conv.model,
          createdAt: conv.createdAt,
          lastActiveAt: conv.lastActiveAt,
          messageCount: conv.messages.length,
          ...(conv.deploymentId ? { deploymentId: conv.deploymentId } : {}),
          ...(conv.archivedAt ? { archivedAt: conv.archivedAt } : {}),
        })
      } catch (err) {
        this.logger.warn(
          `conv-store: skipping unreadable ${f}: ${err instanceof Error ? err.message : String(err)}`
        )
      }
    }
    // Newest first
    summaries.sort((a, b) => b.lastActiveAt.localeCompare(a.lastActiveAt))
    return summaries
  }

  async load(id: string): Promise<AiConversation | null> {
    if (!isSafeId(id)) return null
    const p = this.filePath(id)
    if (!p) return null
    try {
      const raw = await fs.readFile(p, 'utf-8')
      return JSON.parse(raw) as AiConversation
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code === 'ENOENT') return null
      this.logger.warn(
        `conv-store: load failed for ${id}: ${err instanceof Error ? err.message : String(err)}`
      )
      return null
    }
  }

  async save(conv: AiConversation): Promise<void> {
    if (!isSafeId(conv.id)) {
      throw new Error(`Invalid conversation id: ${conv.id}`)
    }
    const dir = this.baseDir()
    if (!dir) {
      this.logger.warn(
        `conv-store: save dropped for ${conv.id} — no user key (signed out / no api key)`
      )
      return
    }
    await fs.mkdir(dir, { recursive: true })
    const p = path.join(dir, `${conv.id}.json`)
    const tmp = `${p}.tmp-${Math.random().toString(36).slice(2, 10)}`
    try {
      await fs.writeFile(tmp, JSON.stringify(conv))
      await fs.rename(tmp, p)
    } catch (err) {
      await fs.unlink(tmp).catch(() => undefined)
      throw err
    }
    this.onChange(conv.id)
  }

  /** Rename-delete; no unlink. */
  async delete(id: string): Promise<boolean> {
    if (!isSafeId(id)) return false
    const dir = this.baseDir()
    if (!dir) return false
    // In turn, or a write under way would put the file back.
    return this.inOrder(id, async () => {
      const src = path.join(dir, `${id}.json`)
      const dst = path.join(dir, `${id}.deleted-${Date.now()}.json`)
      try {
        await fs.rename(src, dst)
        this.onChange(id)
        return true
      } catch (err) {
        if ((err as NodeJS.ErrnoException).code === 'ENOENT') return false
        this.logger.warn(
          `conv-store: delete failed for ${id}: ${err instanceof Error ? err.message : String(err)}`
        )
        return false
      }
    })
  }

  /**
   * Append messages to an existing conversation (or create a blank one).
   * Keeps lastActiveAt fresh. Callers should batch appends per turn to
   * avoid hammering the disk.
   */
  async appendMessages(
    id: string,
    orgId: string,
    userId: string,
    model: string,
    titleHint: string,
    messages: AiChatMessage[],
    extensionVersion?: string,
    deploymentId?: string,
    apiBaseUrl?: string
  ): Promise<AiConversation> {
    return this.inOrder(id, async () => {
      let conv = await this.load(id)
      const now = new Date().toISOString()
      if (!conv) {
        conv = {
          id,
          orgId,
          userId,
          model,
          title: titleHint.slice(0, 80),
          createdAt: now,
          lastActiveAt: now,
          messages: [],
          ...(extensionVersion ? { extensionVersion } : {}),
          // Deployment binding is stamped once at creation and never
          // rewritten — follow-up turns re-resolve it from here so a
          // reload / history-reopen keeps hitting the same deployment.
          ...(deploymentId ? { deploymentId } : {}),
          ...(apiBaseUrl ? { apiBaseUrl } : {}),
        }
      }
      conv.messages.push(...messages)
      conv.lastActiveAt = now
      // A new prompt brings an archived conversation back.
      if (messages.some((m) => m.role === 'user')) delete conv.archivedAt
      await this.save(conv)
      return conv
    })
  }

  update(id: string, change: (conv: AiConversation) => void): Promise<void> {
    return this.inOrder(id, async () => {
      const conv = await this.load(id)
      if (!conv) return
      change(conv)
      await this.save(conv)
    })
  }

  setTitle(
    id: string,
    title: string,
    opts: { replacing?: string } = {}
  ): Promise<void> {
    return this.inOrder(id, async () => {
      const conv = await this.load(id)
      if (!conv) return
      if (opts.replacing !== undefined && conv.title !== opts.replacing) return
      conv.title = title
      await this.save(conv)
    })
  }

  /** A write reads the whole file and replaces it, so two at once would
   *  lose one of them (a title set while a turn is being saved, say).
   *  A conversation's writes therefore run one at a time. */
  private inOrder<T>(id: string, write: () => Promise<T>): Promise<T> {
    const result = (this.writes.get(id) ?? Promise.resolve()).then(write)
    const settled = result.then(
      () => undefined,
      () => undefined
    )
    this.writes.set(id, settled)
    void settled.then(() => {
      if (this.writes.get(id) === settled) this.writes.delete(id)
    })
    return result
  }

  private filePath(id: string): string | undefined {
    const dir = this.baseDir()
    if (!dir) return undefined
    return path.join(dir, `${id}.json`)
  }

  private async safeReaddir(dir: string): Promise<string[]> {
    try {
      return await fs.readdir(dir)
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code === 'ENOENT') return []
      throw err
    }
  }
}

/** The change that archives a conversation (keeping the first time it
 *  was archived) or brings it back; for {@link ConversationStore.update}. */
export function archiveChange(
  archived: boolean,
  now: Date = new Date()
): (conv: AiConversation) => void {
  return (conv) => {
    if (!archived) delete conv.archivedAt
    else if (!conv.archivedAt) conv.archivedAt = now.toISOString()
  }
}

function isSafeId(id: string): boolean {
  return /^[a-zA-Z0-9_-]+$/.test(id) && id.length < 128
}
