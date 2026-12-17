import { promises as fs } from 'node:fs'
import * as path from 'node:path'
import {
  TURN_STATUS_HEADING,
  AiClient,
  BuiltinTools,
  ChatService,
  PERMISSION_CATEGORIES,
  ToolDispatcher,
  fixedPermissionPolicy,
  type AiEndpoint,
  type AuthProvider,
  type ChatServiceEvent,
  type L4Language,
  type Logger,
  type PermissionCategory,
  type PermissionValue,
  type ToolProvider,
  type Workspace,
} from '@repo/legalese-agent'
import {
  isRepoDataPath,
  sessionPaths,
  type AgentKeyFailure,
  type CloudCommand,
  type CloudEventPayload,
  type CommandType,
  type SessionState,
} from '@repo/legalese-agent/protocol'
import { loadAttachments } from './attachments.js'
import { CommandReader } from './command-reader.js'
import { SessionConversationStore } from './conversation-store.js'
import { EventLog } from './event-log.js'
import { CloudInteraction } from './interaction.js'
import {
  Fence,
  RunLease,
  SupersededError,
  checkRun,
  type WriteFence,
} from './lease.js'
import {
  DATA_DIR,
  DELETED_DIR,
  NodeWorkspace,
  TMP_DIR,
  uriForPath,
} from './node-workspace.js'
import { SessionJson } from './session-file.js'

/** Idle exit after this long with no running turn and no new command. */
export const IDLE_EXIT_MS = 10 * 60 * 1000
/** `commands.seq` is polled this often. */
export const COMMAND_POLL_MS = 1_000
/** SIGTERM gives 30 s before SIGKILL: the whole shutdown fits in this,
 *  with a margin. */
export const SHUTDOWN_BUDGET_MS = 20_000
/** Kept for the last steps (the key chain, jl4-lsp, session.json, the
 *  event flush, then the lease release, last), each bounded; earlier
 *  steps leave it. */
export const FINAL_STEPS_MS = 9_000
/** How long a parked harness lets the current turn finish its step. */
export const PARK_TURN_GRACE_MS = 60_000
/** How long an exit waits for `POST /auth/agent-token/end`. */
export const CHAIN_END_WAIT_MS = 5_000

/**
 * Cloud tool policy: cloud sessions never ask for tool
 * approval. Every category — file and L4 tools (confined to `repo/`),
 * the l4-rules MCP tools and the user's MCP servers passed at start —
 * runs without a prompt. File changes are backed up per turn and
 * committed, so a turn can be rolled back.
 */
export const CLOUD_PERMISSIONS: Record<PermissionCategory, PermissionValue> =
  Object.fromEntries(
    PERMISSION_CATEGORIES.map((c) => [c, 'always' as const])
  ) as Record<PermissionCategory, PermissionValue>

/** `error`: something nothing handled (main.ts); exit as cleanly as
 *  the budget allows. `superseded`: a newer run exists, or this run's
 *  lease couldn't be kept; stopped (see {@link Runner} for what can
 *  still land after that). */
export type ExitReason =
  | 'idle'
  | 'stop'
  | 'sigterm'
  | 'parked'
  | 'error'
  | 'superseded'

/** What plugins (git sync, MCP servers) get to work with. */
export interface RunnerContext {
  readonly sessionId: string
  /** `/workspace/sessions/<sid>` */
  readonly sessionDir: string
  readonly repoDir: string
  readonly stateDir: string
  readonly logger: Logger
  readonly l4: L4Language
  /** Checked before every write; plugins check it too. */
  readonly fence: WriteFence
  /** Append an event to the log. */
  emit(payload: CloudEventPayload): void
  /** Emit `session-state` for the current state (e.g. after a plugin
   *  changed {@link RunnerPlugin.sessionStateFields}). */
  announceState(): void
  /** Tool sources the dispatcher advertises; plugins may add to it. */
  readonly providers: ToolProvider[]
  /** Files changed behind the language server's back (a merge or a
   *  rollback): absolute paths. */
  filesChanged(fsPaths: string[]): Promise<void>
  /** One stateless call to the AI service's summize model
   *  (`AiClient.summize`): the text, or `null` on any failure or
   *  when `signal` aborts. Never throws. */
  summize(
    messages: Array<{ role: 'system' | 'user'; content: string }>,
    opts?: { signal?: AbortSignal }
  ): Promise<string | null>
}

export interface TurnInfo {
  turnId: string
  /** The user's prompt as sent. */
  prompt: string
  conversationId?: string
  /** The assistant's final reply for the turn (the text after its last
   *  tool call), set once the turn has ended; `''` when it wrote none. */
  reply?: string
}

/**
 * Extension points for later items (git sync, MCP servers). All hooks
 * are optional; errors are logged and don't stop the harness, except in
 * `start`, where they do.
 */
export interface RunnerPlugin {
  readonly name: string
  /** After the lease and before the first command. */
  start?(ctx: RunnerContext): Promise<void>
  /** Extra `session-state` fields (the sealing public key). */
  sessionStateFields?(): { publicKey?: string }
  /** Command types this plugin handles. Types in {@link QUEUED_COMMANDS}
   *  run in the serial work queue (between turns, "when idle"); the
   *  rest run as soon as they're read. */
  readonly commands?: readonly CommandType[]
  handleCommand?(cmd: CloudCommand, ctx: RunnerContext): Promise<void>
  /** Context to prepend to a prompt (e.g. which turns were rolled back). */
  beforeTurn?(turn: TurnInfo, ctx: RunnerContext): Promise<string | undefined>
  /** After a turn finished (commit its changes). */
  afterTurn?(turn: TurnInfo, ctx: RunnerContext): Promise<void>
  /** After an `add-files` batch was copied into `repo/` (commit it).
   *  May return git blob ids by path for the `files-added` event. */
  onFilesAdded?(
    paths: string[],
    ctx: RunnerContext
  ): Promise<Record<string, string> | void>
  /** Before the harness exits (final commit, gc). */
  beforeExit?(reason: ExitReason, ctx: RunnerContext): Promise<void>
}

/** Commands that wait for the agent to be idle. */
export const QUEUED_COMMANDS: ReadonlySet<CommandType> = new Set<CommandType>([
  'message',
  'rollback',
  'apply-bundle',
  'add-files',
])

/** Controls the key chain (absent in `--dev`). */
export interface ChainControl {
  start(): Promise<boolean>
  end(): Promise<void>
  stopTimer(): void
}

export interface RunnerOptions {
  sessionId: string
  /** The run this harness is (`SESSION_RUN`). */
  run: number
  sessionDir: string
  taskId: string
  logger: Logger
  auth: AuthProvider
  chain?: ChainControl
  workspace: Workspace
  l4: L4Language & {
    dispose?(): Promise<void>
    /** Forget open documents and re-read the given files (URIs). */
    resync?(uris: string[]): Promise<void>
  }
  aiEndpoint: AiEndpoint
  /** Built-in extra tool sources (the l4-rules MCP server). */
  providers?: ToolProvider[]
  plugins?: RunnerPlugin[]
  extensionVersion: string
  idleExitMs?: number
  pollMs?: number
  /** Lease renewal interval (tests). */
  leaseRenewMs?: number
  /** The write fence (tests observe it); one is made otherwise. */
  fence?: Fence
  now?: () => number
}

type Phase = 'new' | 'running' | 'stopping' | 'stopped'

/**
 * The cloud harness main loop: check it is the
 * session's current run and keep its lease, renew the key chain,
 * read commands every second, run turns one at a time through the shared
 * {@link ChatService}, append events, and exit after 10 idle minutes, on
 * `stop`, on SIGTERM, or when the chain can't be renewed (parking).
 * Every write goes through one {@link Fence}, checked when the write
 * starts; when it refuses one (a newer run, a lease that couldn't be
 * kept) the runner stops at once and no write that checks the fence
 * starts after that. A write already past the fence can still land:
 * - the lease, `session.json`, `commands.done` and the event log are each
 *   written through a queue, so at most one write of each is under way.
 *   An event batch is checked before its first step, before each segment
 *   append and before `head.json`: an append under way can land, but
 *   `head.json` is then refused;
 * - others pass the fence once, with no queue: for example a workspace
 *   operation (checked per operation), a git child process (checked when
 *   it is spawned; the stop does not kill it), the bundle rename and the
 *   removal of an add-files batch;
 * - one write is not checked at all: the event log's removal of a
 *   leftover next segment when a segment rolls over.
 */
export class Runner {
  readonly events: EventLog
  readonly commands: CommandReader
  readonly lease: RunLease
  readonly fence: Fence
  readonly session: SessionJson
  readonly interaction: CloudInteraction
  readonly providers: ToolProvider[]
  private readonly chat: ChatService
  private readonly plugins: RunnerPlugin[]
  private readonly started = new Set<RunnerPlugin>()
  private readonly ctx: RunnerContext
  private readonly now: () => number
  private readonly idleExitMs: number
  private readonly pollMs: number

  private readonly reply = new ReplyCollector()
  private phase: Phase = 'new'
  private queue: CloudCommand[] = []
  private working: Promise<void> | null = null
  private activeTurn: string | null = null
  /** A turn taken off the queue but not yet handed to the chat service
   *  (attachments, plugin hooks): an abort for it is kept here. */
  private starting: { turnId: string; aborted: boolean } | null = null
  /** Aborted after it was handed over, possibly before the chat service
   *  could take an abort: repeated once it reports `started`. */
  private abortRequested: string | null = null
  private conversationId: string | undefined
  private lastActivity: number
  private pollTimer: NodeJS.Timeout | null = null
  private polling = false
  private exitReason: ExitReason | null = null
  private parkedReason: AgentKeyFailure | undefined
  private stopped!: Promise<ExitReason>
  private resolveStopped!: (r: ExitReason) => void
  /** Why the run was superseded, once it was. */
  private supersededWhy: string | null = null

  constructor(private readonly opts: RunnerOptions) {
    this.now = opts.now ?? Date.now
    this.idleExitMs = opts.idleExitMs ?? IDLE_EXIT_MS
    this.pollMs = opts.pollMs ?? COMMAND_POLL_MS
    this.lastActivity = this.now()
    const stateDir = path.join(opts.sessionDir, 'state')
    const fence = opts.fence ?? new Fence({ now: this.now })
    fence.onViolation = (why) => this.supersede(why)
    this.fence = fence
    this.events = new EventLog(stateDir, opts.logger, { now: this.now, fence })
    this.commands = new CommandReader(stateDir, opts.logger, {
      now: this.now,
      fence,
    })
    this.lease = new RunLease(
      stateDir,
      opts.run,
      opts.taskId,
      fence,
      opts.logger,
      {
        now: this.now,
        ...(opts.leaseRenewMs ? { renewMs: opts.leaseRenewMs } : {}),
        onSuperseded: (why) => this.supersede(why),
      }
    )
    this.session = new SessionJson(opts.sessionDir, fence)
    if (opts.workspace instanceof NodeWorkspace) {
      opts.workspace.setFence(fence)
    }
    this.plugins = opts.plugins ?? []
    this.providers = [...(opts.providers ?? [])]
    this.interaction = new CloudInteraction(
      (p) => this.events.emit(p),
      (waiting) => this.onWaitingChange(waiting)
    )
    const store = new SessionConversationStore({
      onConversation: (id) => this.onConversation(id),
      onTitle: (_id, title) => this.onTitle(title),
    })
    const dispatcher = new ToolDispatcher({
      logger: opts.logger,
      tools: new BuiltinTools(opts.workspace, opts.l4),
      permissions: fixedPermissionPolicy(CLOUD_PERMISSIONS),
      interaction: this.interaction,
      providers: this.providers,
    })
    const aiClient = new AiClient({
      auth: opts.auth,
      logger: opts.logger,
      endpoint: () => opts.aiEndpoint,
    })
    this.interaction.onEvent((event) => {
      this.reply.observe(event)
      if (event.kind === 'started' && event.turnId === this.abortRequested) {
        this.chat.abort(event.turnId)
      }
    })
    this.chat = new ChatService({
      auth: opts.auth,
      store,
      aiClient,
      logger: opts.logger,
      dispatcher,
      interaction: this.interaction,
      l4: opts.l4,
      // The file the user had open when they sent the prompt
      // (`message.context.activeFile`), as the `<editor-context>`.
      editor: {
        describe: (chip) => (chip ? { activeFile: { path: chip.path } } : null),
        activeL4Document: () => null,
      },
      extensionVersion: opts.extensionVersion,
    })
    this.ctx = {
      sessionId: opts.sessionId,
      sessionDir: opts.sessionDir,
      repoDir: path.join(opts.sessionDir, 'repo'),
      stateDir,
      logger: opts.logger,
      l4: opts.l4,
      fence,
      emit: (p) => this.events.emit(p),
      announceState: () => this.announceState(),
      providers: this.providers,
      filesChanged: async (fsPaths) => {
        await opts.l4.resync?.(fsPaths.map((p) => uriForPath(p)))
      },
      summize: (messages, o) => aiClient.summize(messages, o),
    }
    this.stopped = new Promise((r) => (this.resolveStopped = r))
  }

  get context(): RunnerContext {
    return this.ctx
  }

  /**
   * Run until the harness should exit. Resolves with the exit reason, or
   * `null` when this harness isn't the session's current run (a newer
   * run exists, or its lease ran out first): nothing was written.
   */
  async run(): Promise<ExitReason | null> {
    const { logger } = this.opts
    const st = await fs.stat(this.opts.sessionDir).catch(() => null)
    if (!st?.isDirectory()) {
      throw new Error('session folder does not exist')
    }
    const verdict = await checkRun(this.ctx.stateDir, this.opts.run, this.now())
    if (!verdict.ok) {
      logger.warn(`superseded: ${verdict.why}; exiting without writing`)
      return null
    }
    this.fence.renewed(verdict.validUntil)
    await this.lease.start()
    // shutdown() or supersede() ran while this was starting, and found
    // nothing running to stop: don't go on to 'running'.
    if (this.stopRequested()) return this.endBeforeStart()
    this.phase = 'running'
    try {
      await this.events.open()
      await this.commands.open()
      if (this.opts.workspace instanceof NodeWorkspace) {
        await this.opts.workspace.ensureLayout()
      }
      const session = await this.session.read()
      this.conversationId = session.conversationId
      if (this.opts.chain && !(await this.opts.chain.start())) {
        // The chain ended during the first renewal; onChainEnded parks.
        await this.stopped
        return this.exitReason
      }
      await this.session.update({
        status: 'running',
        parkedReason: null,
        lastActivity: this.now(),
      })
      for (const p of this.plugins) {
        if (p.start) await p.start(this.ctx)
        this.started.add(p)
      }
      this.announceState()
      await this.events.flush()
      logger.info(
        `harness running (commands handled ${this.commands.handled}, events ${this.events.lastSeq})`
      )
    } catch (err) {
      logger.error('harness start failed', err)
      await this.finish('stop').catch(() => undefined)
      throw err
    }
    this.pollTimer = setInterval(() => void this.tick(), this.pollMs)
    void this.tick()
    return this.stopped
  }

  /** Whether shutdown() or supersede() ran since the harness was built. */
  private stopRequested(): boolean {
    return this.phase !== 'new'
  }

  /**
   * The start is abandoned: the lease {@link run} wrote is written expired,
   * as a shutdown's last write, and jl4-lsp is stopped. Nothing else was
   * opened or started; the key chain is ended by the caller, as for any
   * early exit. A supersede ends its own run, and writes nothing.
   */
  private async endBeforeStart(): Promise<ExitReason> {
    if (this.supersededWhy === null) {
      this.opts.logger.info(
        `shutting down before the run began (${this.exitReason})`
      )
      await waitFor(
        this.lease
          .release()
          .catch((err) => this.opts.logger.error('lease release failed', err)),
        2_000
      )
      await waitFor(this.opts.l4.dispose?.() ?? Promise.resolve(), 500)
      this.phase = 'stopped'
    }
    return this.stopped
  }

  /**
   * A newer run exists, or this run's lease lapsed: stop at once.
   * No flush, no final lease, no git, no session.json: no write that
   * checks the fence starts after this. Writes already past the fence, and
   * the event log's unchecked rollover removal, can still land (see
   * {@link Runner}). The key chain is ended (a network call) and jl4-lsp
   * stopped.
   */
  private supersede(why: string): void {
    if (this.supersededWhy !== null) return
    this.supersededWhy = why
    this.opts.logger.error(`superseded: ${why}; stopping without writing`)
    this.fence.close()
    this.events.close()
    this.lease.stop()
    if (this.pollTimer) clearInterval(this.pollTimer)
    this.pollTimer = null
    this.opts.chain?.stopTimer()
    this.queue = []
    if (this.starting) this.starting.aborted = true
    if (this.activeTurn) {
      this.interaction.pending.cancelTurn(this.activeTurn)
      this.chat.abort(this.activeTurn)
    }
    this.interaction.pending.cancelAll()
    this.phase = 'stopping'
    this.exitReason = 'superseded'
    void (async () => {
      if (this.opts.chain) await waitFor(this.opts.chain.end(), 1_500)
      await waitFor(this.opts.l4.dispose?.() ?? Promise.resolve(), 500)
      this.phase = 'stopped'
      this.resolveStopped('superseded')
    })()
  }

  /** SIGTERM: exit like an idle exit, within the stop timeout. */
  terminate(): void {
    void this.shutdown('sigterm')
  }

  /** An error nothing handled (main.ts): the normal shutdown, so the
   *  lease, session.json and the key chain are left in order. */
  fail(): Promise<ExitReason> {
    return this.shutdown('error')
  }

  /** The key chain ended (renew refused, or 5xx / network failures
   *  outlasted the retries or the key): park. */
  onChainEnded(reason: AgentKeyFailure): void {
    if (this.phase === 'stopping' || this.phase === 'stopped') return
    this.parkedReason = reason
    this.events.emit({ type: 'auth-required', reason })
    void this.shutdown('parked')
  }

  // ── Main loop ──────────────────────────────────────────────────────

  private async tick(): Promise<void> {
    if (this.polling || this.phase !== 'running') return
    this.polling = true
    try {
      const cmds = await this.commands.poll()
      for (const cmd of cmds) {
        if (this.phase !== 'running') break
        this.lastActivity = this.now()
        await this.dispatch(cmd)
      }
      if (
        this.phase === 'running' &&
        !this.working &&
        this.queue.length === 0 &&
        this.now() - this.lastActivity >= this.idleExitMs
      ) {
        this.opts.logger.info('idle; going to sleep')
        void this.shutdown('idle')
      }
    } catch (err) {
      this.opts.logger.error('command poll failed', err)
    } finally {
      this.polling = false
    }
  }

  private async dispatch(cmd: CloudCommand): Promise<void> {
    const { logger } = this.opts
    logger.info(`command ${cmd.id} ${cmd.type}`)
    if (QUEUED_COMMANDS.has(cmd.type)) {
      this.queue.push(cmd)
      this.drain()
      return
    }
    try {
      switch (cmd.type) {
        case 'inject':
          this.inject(cmd)
          break
        case 'abort':
          this.abort(cmd.turnId)
          break
        case 'answer':
          this.interaction.answer(cmd.callId, cmd.answer)
          break
        case 'stop':
          this.queue = []
          await this.commands.markHandledThrough(cmd.id)
          void this.shutdown('stop')
          return
        default:
          await this.runPluginCommand(cmd)
      }
    } catch (err) {
      logger.error(`command ${cmd.id} ${cmd.type} failed`, err)
    }
    await this.commands.markHandled(cmd.id)
  }

  private inject(cmd: Extract<CloudCommand, { type: 'inject' }>): void {
    const injectionId = cmd.injectionId ?? `inj-${cmd.id}`
    if (this.activeTurn === cmd.turnId) {
      this.events.emit({
        type: 'user-message',
        turnId: cmd.turnId,
        text: cmd.text,
        attachments: [],
      })
      this.chat.inject({
        turnId: cmd.turnId,
        injectionId,
        conversationId: this.conversationId ?? cmd.turnId,
        text: cmd.text,
        mentions: [],
        attachments: [],
        includeActiveFile: false,
      })
      return
    }
    // The turn already ended: run the message as a turn of its own.
    this.events.emit({
      type: 'queue-consumed',
      conversationId: this.conversationId ?? cmd.turnId,
      injectionIds: [injectionId],
    })
    this.queue.push({
      id: cmd.id,
      ts: cmd.ts,
      type: 'message',
      turnId: `${cmd.turnId}.${injectionId}`.slice(0, 128),
      text: cmd.text,
    })
    this.drain()
  }

  private abort(turnId: string): void {
    const queued = this.queue.findIndex(
      (c) => c.type === 'message' && c.turnId === turnId
    )
    if (queued >= 0) {
      const [cmd] = this.queue.splice(queued, 1)
      this.events.emit({
        type: 'done',
        conversationId: this.conversationId ?? turnId,
        finishReason: 'aborted',
      })
      if (cmd) {
        this.commands
          .markHandled(cmd.id)
          .catch((err) =>
            this.opts.logger.error(`command ${cmd.id}: markHandled failed`, err)
          )
      }
      return
    }
    if (this.starting?.turnId === turnId) {
      // Not handed to the chat service yet: it won't be.
      this.starting.aborted = true
      return
    }
    this.interaction.pending.cancelTurn(turnId)
    if (this.activeTurn === turnId) this.abortRequested = turnId
    this.chat.abort(turnId)
  }

  /** Run queued commands one at a time. */
  private drain(): void {
    if (this.working) return
    const next = this.queue.shift()
    if (!next || this.phase !== 'running') return
    this.working = this.runQueued(next)
      .catch((err) =>
        this.opts.logger.error(`command ${next.id} ${next.type} failed`, err)
      )
      .finally(() => {
        this.working = null
        this.lastActivity = this.now()
        this.drain()
      })
  }

  private async runQueued(cmd: CloudCommand): Promise<void> {
    if (cmd.type === 'message') {
      await this.commands.markHandled(cmd.id)
      await this.runTurn(cmd)
      return
    }
    if (cmd.type === 'add-files') {
      try {
        await this.addFiles(cmd)
      } finally {
        await this.commands.markHandled(cmd.id)
      }
      return
    }
    try {
      await this.runPluginCommand(cmd)
    } finally {
      await this.commands.markHandled(cmd.id)
    }
  }

  /**
   * `add-files`: copy `incoming/files/<batchId>/<path>` into
   * `repo/<path>` (under `data/`), let plugins commit it ("Add files from
   * the user"), emit `files-added`, then remove the batch.
   */
  private async addFiles(
    cmd: Extract<CloudCommand, { type: 'add-files' }>
  ): Promise<void> {
    const { logger } = this.opts
    const ws = this.opts.workspace
    // Validates the batch id; relative to the user folder.
    sessionPaths(this.opts.sessionId).incomingFilesBatch(cmd.batchId)
    const batchDir = path.join(
      this.opts.sessionDir,
      'incoming',
      'files',
      cmd.batchId
    )
    if (!(ws instanceof NodeWorkspace)) {
      logger.warn('add-files needs the Node workspace; skipped')
      return
    }
    const added: string[] = []
    for (const f of cmd.files) {
      if (!isRepoDataPath(f.path)) continue
      const source = path.join(batchDir, ...f.path.split('/'))
      // The batch folder is API-written but lives in the user's folder:
      // refuse anything reached through a link.
      const real = await fs.realpath(source).catch(() => null)
      const realBatch = await fs.realpath(batchDir).catch(() => null)
      if (
        !real ||
        !realBatch ||
        real !== path.join(realBatch, ...f.path.split('/'))
      ) {
        logger.warn(
          `add-files ${cmd.batchId}: a file is missing or a link; skipped`
        )
        continue
      }
      try {
        if (await ws.importFile(source, f.path)) added.push(f.path)
      } catch (err) {
        logger.warn(
          `add-files ${cmd.batchId}: copy failed: ${(err as Error).message}`
        )
      }
    }
    let shas: Record<string, string> = {}
    if (added.length > 0) {
      for (const plugin of this.plugins) {
        if (!plugin.onFilesAdded || !this.started.has(plugin)) continue
        try {
          shas = {
            ...shas,
            ...((await plugin.onFilesAdded(added, this.ctx)) ?? {}),
          }
        } catch (err) {
          logger.error(`plugin ${plugin.name} onFilesAdded failed`, err)
        }
      }
    }
    this.events.emit({
      type: 'files-added',
      batchId: cmd.batchId,
      files: added.map((path) =>
        shas[path] ? { path, sha: shas[path] } : { path }
      ),
    })
    this.fence.check('add-files')
    await fs.rm(batchDir, { recursive: true, force: true })
    logger.info(
      `add-files ${cmd.batchId}: ${added.length}/${cmd.files.length} file(s) added`
    )
  }

  private async runPluginCommand(cmd: CloudCommand): Promise<void> {
    const plugin = this.plugins.find((p) => p.commands?.includes(cmd.type))
    if (!plugin?.handleCommand) {
      this.opts.logger.warn(
        `command ${cmd.id}: ${cmd.type} is not supported by this harness; skipped`
      )
      return
    }
    await plugin.handleCommand(cmd, this.ctx)
  }

  private async runTurn(
    cmd: Extract<CloudCommand, { type: 'message' }>
  ): Promise<void> {
    const { logger } = this.opts
    this.starting = { turnId: cmd.turnId, aborted: false }
    const turn: TurnInfo = {
      turnId: cmd.turnId,
      prompt: cmd.text,
      conversationId: this.conversationId,
    }
    const { loaded, missing } = await loadAttachments(
      path.join(this.opts.sessionDir, 'attachments'),
      cmd.attachments ?? []
    )
    if (missing.length > 0) {
      logger.warn(`turn ${cmd.turnId}: ${missing.length} attachment(s) missing`)
    }
    this.events.emit({
      type: 'user-message',
      turnId: cmd.turnId,
      text: cmd.text,
      attachments: loaded.map((a) => a.ref),
    })
    let prefix = ''
    for (const p of this.plugins) {
      if (!p.beforeTurn) continue
      try {
        const extra = await p.beforeTurn(turn, this.ctx)
        if (extra) prefix += extra + '\n\n'
      } catch (err) {
        logger.error(`plugin ${p.name} beforeTurn failed`, err)
      }
    }
    prefix += standingNote(cmd.turnId) + '\n\n'
    this.activeTurn = cmd.turnId
    if (this.opts.workspace instanceof NodeWorkspace) {
      this.opts.workspace.setTurn(cmd.turnId)
    }
    await this.setState('busy', cmd.turnId)
    await this.session
      .update({ lastActivity: this.now() })
      .catch((err) => logger.warn(`session.json update failed: ${String(err)}`))
    const started = this.now()
    // Aborted while it was being prepared (or the harness is stopping).
    const abortedEarly = this.starting?.aborted === true
    this.starting = null
    this.reply.begin()
    try {
      if (abortedEarly) {
        logger.info(`turn ${cmd.turnId} aborted before it started`)
        this.events.emit({
          type: 'done',
          conversationId: this.conversationId ?? cmd.turnId,
          finishReason: 'aborted',
        })
      } else {
        await this.chat.start({
          conversationId: this.conversationId,
          turnId: cmd.turnId,
          text: prefix + cmd.text,
          mentions: (cmd.context?.mentions ?? []).map((label) => ({
            kind: 'file' as const,
            label,
          })),
          attachments: loaded.map((a) => a.attachment),
          includeActiveFile: !!cmd.context?.activeFile,
          ...(cmd.context?.activeFile
            ? {
                activeFile: {
                  path: cmd.context.activeFile,
                  name: path.posix.basename(cmd.context.activeFile),
                },
              }
            : {}),
        })
      }
    } finally {
      this.activeTurn = null
      this.abortRequested = null
      logger.info(`turn ${cmd.turnId} finished in ${this.now() - started} ms`)
    }
    turn.conversationId = this.conversationId
    turn.reply = this.reply.final()
    for (const p of this.plugins) {
      if (!p.afterTurn) continue
      try {
        await p.afterTurn(turn, this.ctx)
      } catch (err) {
        logger.error(`plugin ${p.name} afterTurn failed`, err)
      }
    }
    if (this.opts.workspace instanceof NodeWorkspace) {
      this.opts.workspace.setTurn(null)
    }
    await this.session
      .update({ lastActivity: this.now() })
      .catch((err) => logger.warn(`session.json update failed: ${String(err)}`))
    if (this.phase === 'running') await this.setState('running')
    await this.events.flush()
  }

  // ── State ──────────────────────────────────────────────────────────

  private onConversation(id: string): void {
    if (this.conversationId === id) return
    this.conversationId = id
    this.session
      .update({ conversationId: id })
      .catch((err) =>
        this.opts.logger.warn(`session.json conversationId: ${String(err)}`)
      )
  }

  private onTitle(title: string): void {
    this.session
      .read()
      .then((s) => (s.title ? undefined : this.session.update({ title })))
      .catch((err) =>
        this.opts.logger.warn(`session.json title: ${String(err)}`)
      )
  }

  private onWaitingChange(waiting: boolean): void {
    if (!this.activeTurn || this.phase !== 'running') return
    void this.setState(waiting ? 'waiting' : 'busy', this.activeTurn)
  }

  private async setState(
    state: 'running' | 'busy' | 'waiting',
    turnId?: string
  ): Promise<void> {
    const before = this.lease.current
    try {
      await this.lease.set(state, turnId)
    } catch (err) {
      // Superseded: the runner is stopping already.
      if (err instanceof SupersededError) return
      throw err
    }
    if (before.state !== state) this.announceState()
  }

  private announceState(state?: SessionState): void {
    const s = state ?? this.lease.current.state
    let extra: { publicKey?: string } = {}
    if (s === 'running' || s === 'busy' || s === 'waiting') {
      for (const p of this.plugins) {
        extra = { ...extra, ...(p.sessionStateFields?.() ?? {}) }
      }
    }
    this.events.emit({ type: 'session-state', state: s, ...extra })
  }

  // ── Exit ───────────────────────────────────────────────────────────

  /** Begin an orderly exit (idempotent). */
  async shutdown(reason: ExitReason): Promise<ExitReason> {
    if (this.phase === 'stopping' || this.phase === 'stopped') {
      return this.stopped
    }
    const wasRunning = this.phase === 'running'
    this.phase = 'stopping'
    if (!wasRunning) {
      this.exitReason = reason
      this.resolveStopped(reason)
      return reason
    }
    await this.finish(reason).catch((err) => {
      this.opts.logger.error('shutdown failed', err)
      this.phase = 'stopped'
      this.resolveStopped(reason)
    })
    return this.stopped
  }

  /**
   * The shutdown, within {@link SHUTDOWN_BUDGET_MS} (a parked harness first
   * gives the current turn {@link PARK_TURN_GRACE_MS}; nobody is waiting on
   * it). The running turn and the plugins (git commits what changed) get
   * what is left before {@link FINAL_STEPS_MS}; the last steps — key
   * chain, jl4-lsp, status, events, lease — are each bounded. Releasing
   * the lease is the very last write: nothing is written after it.
   */
  private async finish(reason: ExitReason): Promise<void> {
    const { logger } = this.opts
    this.phase = 'stopping'
    this.exitReason = reason
    logger.info(`shutting down (${reason})`)
    if (this.pollTimer) clearInterval(this.pollTimer)
    this.pollTimer = null
    this.opts.chain?.stopTimer()
    // Nothing new starts; queued commands stay unhandled for the next
    // start (except after `stop`, which cleared them).
    this.queue = []
    if (this.starting) this.starting.aborted = true
    const working = this.working
    if (working && reason === 'parked') {
      // Let the current step finish: model calls fail fast now, so the
      // turn ends on its own; abort it if it doesn't.
      await waitFor(working, PARK_TURN_GRACE_MS)
    }
    const deadline = this.now() + SHUTDOWN_BUDGET_MS
    const left = (reserve: number): number =>
      Math.max(0, deadline - this.now() - reserve)
    if (working) {
      if (this.activeTurn) {
        this.interaction.pending.cancelTurn(this.activeTurn)
        this.chat.abort(this.activeTurn)
      }
      // Leave the plugins at least 4 s to commit.
      await waitFor(working, left(FINAL_STEPS_MS + 4_000))
    }
    this.interaction.pending.cancelAll()
    // Only plugins that started (the chain can end before they do).
    for (const p of this.plugins) {
      if (!p.beforeExit || !this.started.has(p)) continue
      try {
        await waitFor(
          p.beforeExit(reason, this.ctx),
          Math.max(1_000, left(FINAL_STEPS_MS))
        )
      } catch (err) {
        logger.error(`plugin ${p.name} beforeExit failed`, err)
      }
    }
    if (reason !== 'parked' && this.opts.chain) {
      await waitFor(this.opts.chain.end(), 1_500)
    }
    await waitFor(this.opts.l4.dispose?.() ?? Promise.resolve(), 500)
    const status = reason === 'parked' ? 'parked' : 'sleeping'
    await waitFor(
      this.session
        .update({
          status,
          parkedReason:
            reason === 'parked' ? (this.parkedReason ?? 'invalid_key') : null,
          lastActivity: this.now(),
        })
        .catch((err) => logger.error('session.json status update failed', err)),
      2_000
    )
    this.announceState(status)
    await waitFor(
      this.events
        .flush()
        .catch((err) => logger.error('event flush failed', err)),
      3_000
    )
    // Last: after this the harness writes nothing to the session.
    this.events.close()
    await waitFor(
      this.lease
        .release()
        .catch((err) => logger.error('lease release failed', err)),
      2_000
    )
    this.phase = 'stopped'
    logger.info(`stopped (${reason})`)
    this.resolveStopped(reason)
  }
}

/** Wait for `p` at most `ms`; never rejects. */
export function waitFor(p: Promise<unknown>, ms: number): Promise<void> {
  return new Promise((resolve) => {
    const t = setTimeout(resolve, ms)
    p.then(
      () => {
        clearTimeout(t)
        resolve()
      },
      () => {
        clearTimeout(t)
        resolve()
      }
    )
  })
}

/**
 * The standing note about the session layout, sent with every prompt
 * (the core package has no per-turn system-note hook, and the harness
 * doesn't change the core).
 */
export function standingNote(turnId: string): string {
  return (
    `<cloud-session-note>The session files live in ${DATA_DIR}/. ${TMP_DIR}/ is your scratch space for temporary work (notes, drafts, experiments) that shouldn't be in ${DATA_DIR}/; read, create, edit and delete there freely with the fs tools. ` +
    `The L4 tools work on files in both. \`IMPORT name\` finds ${DATA_DIR}/name.l4 first, then name.l4 next to the importing file, so a ${TMP_DIR}/ draft can import ${DATA_DIR}/ modules and its ${TMP_DIR}/ siblings — but a ${TMP_DIR}/ module can't shadow a ${DATA_DIR}/ module of the same name, so give experimental modules their own names. ` +
    `Files you delete from ${DATA_DIR}/ are first copied to ${DELETED_DIR}/t-${turnId}/<path> (this turn) — to restore one, read it there and write it back. ` +
    'Changes from earlier turns can also be undone by the user rolling back a turn.</cloud-session-note>'
  )
}

/** Longest reply text kept per turn (the commit summary reads the start). */
const REPLY_KEEP_CHARS = 8_000

/**
 * Collects the assistant's final reply of a turn from the chat events:
 * the text streamed after the last tool call (text before a tool round
 * is interim narration). If the turn ends on a tool round, the last
 * interim text stands in.
 */
export class ReplyCollector {
  private current = ''
  private previous = ''
  /** The harness's status block. Kept apart because it comes last, so a
   *  long reply would otherwise cut it off. */
  private status = ''

  begin(): void {
    this.current = ''
    this.previous = ''
    this.status = ''
  }

  observe(event: ChatServiceEvent): void {
    if (event.kind === 'text-delta') {
      if (event.text.includes(TURN_STATUS_HEADING)) this.status = event.text
      if (this.current.length < REPLY_KEEP_CHARS) {
        this.current = (this.current + event.text).slice(0, REPLY_KEEP_CHARS)
      }
    } else if (event.kind === 'tool-call' || event.kind === 'turn-spawn') {
      if (this.current.trim()) this.previous = this.current
      this.current = ''
    }
  }

  final(): string {
    const reply = (this.current.trim() || this.previous.trim()).trim()
    return reply.includes(TURN_STATUS_HEADING) ? reply : reply + this.status
  }
}
