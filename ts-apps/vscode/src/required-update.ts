/**
 * The update a user must install: when the extension is a minor or major
 * version behind the VS Code Marketplace, the L4 Tools footer (Legalese
 * Cloud, Deploy) gives way to an "Install now" button. A build behind
 * within the same minor version asks for nothing.
 *
 * It takes functions away, so any doubt means no update is required: the
 * last check decides, a check without an answer lifts it, and so does an
 * install that fails. It is never saved: each start begins without it and
 * asks the Marketplace.
 */
import type { RequiredUpdateStep } from 'jl4-client-rpc'

/** Windows stay open for days, so the Marketplace is asked again. */
const CHECK_EVERY_MS = 60 * 60 * 1000
/** An install that takes longer counts as failed. */
const INSTALL_TIMEOUT_MS = 10 * 60 * 1000

/** What decides whether a published version can be installed here. */
export interface EditorInfo {
  /** VS Code's own version. */
  version: string
  /** As the Marketplace names it, e.g. `darwin-arm64`. */
  platform: string
}

type Version = [major: number, minor: number, patch: number]

/** `1.7.126`, or the lowest version of a range such as `^1.106.0`. */
function parseVersion(text: unknown): Version | undefined {
  const m =
    typeof text === 'string'
      ? /^(?:\^|~|>=)?(\d+)\.(\d+)\.(\d+)/.exec(text)
      : null
  return m ? [Number(m[1]), Number(m[2]), Number(m[3])] : undefined
}

/** Whether `version` has a higher major or minor version than `installed`. */
function isMinorAhead(version: Version, installed: Version): boolean {
  return version[0] === installed[0]
    ? version[1] > installed[1]
    : version[0] > installed[0]
}

function isOlder(a: Version, b: Version): boolean {
  if (a[0] !== b[0]) return a[0] < b[0]
  if (a[1] !== b[1]) return a[1] < b[1]
  return a[2] < b[2]
}

/** The parts used of the Marketplace's answer for one extension. */
interface MarketplaceAnswer {
  versions?: Array<{
    version?: string
    /** Absent when the version runs on every platform. */
    targetPlatform?: string
    properties?: Array<{ key?: string; value?: string }>
  }>
}

/**
 * Whether the Marketplace has a newer minor or major version than
 * `installed`. Only versions that "Install now" would get count: a release
 * (no pre-release), for this platform, that this VS Code can run. Any other
 * would ask for an update the user can't install.
 */
export function isUpdateRequired(
  installed: string,
  answer: unknown,
  editor: EditorInfo
): boolean {
  const own = parseVersion(installed)
  const vscode = parseVersion(editor.version)
  const versions = (answer as MarketplaceAnswer | null)?.versions
  if (!own || !vscode || !Array.isArray(versions)) return false
  return versions.some((v) => {
    const published = parseVersion(v.version)
    if (!published || !isMinorAhead(published, own)) return false
    const property = (key: string) =>
      v.properties?.find((p) => p.key === `Microsoft.VisualStudio.Code.${key}`)
        ?.value
    if (property('PreRelease') === 'true') return false
    const needs = parseVersion(property('Engine'))
    if (!needs || isOlder(vscode, needs)) return false
    const platform = v.targetPlatform ?? 'universal'
    return platform === 'universal' || platform === editor.platform
  })
}

/** What VS Code does for the update. */
export interface UpdateHost {
  /** The version that is running. */
  installed: string
  editor: EditorInfo
  /** The Marketplace's answer for the extension. */
  fetchPublished(): Promise<unknown>
  install(): Promise<void>
  /** The versions of the extension on disk, the running one included. */
  versionsOnDisk(): Promise<string[]>
  reloadWindow(): Promise<void>
  /** The version that was running when the window last reloaded for an
   *  update. Kept across restarts, and only ever used not to ask again. */
  reloadedFrom: {
    get(): string | undefined
    set(version: string | undefined): Promise<void>
  }
  stepChanged(step: RequiredUpdateStep): void
  installFailed(reason: string): void
  log(line: string): void
}

export class RequiredUpdate {
  private current: RequiredUpdateStep = 'none'
  /** From the first "Install now" on, checks no longer change the step. */
  private pressed = false
  private timer: ReturnType<typeof setInterval> | undefined

  constructor(private readonly host: UpdateHost) {}

  get step(): RequiredUpdateStep {
    return this.current
  }

  start(): void {
    const { installed, reloadedFrom, log } = this.host
    const from = reloadedFrom.get()
    if (from === installed) {
      // The update was installed and the window reloaded, yet this version
      // runs again: asking once more would go round in circles.
      log(`[update] ${installed} still runs after an update: not asking`)
      return
    }
    if (from !== undefined) void reloadedFrom.set(undefined)
    void this.check()
    this.timer = setInterval(() => void this.check(), CHECK_EVERY_MS)
  }

  /** Asks the Marketplace, and requires the update or lifts it. */
  async check(): Promise<void> {
    if (this.pressed) return
    let required = false
    try {
      required = isUpdateRequired(
        this.host.installed,
        await this.host.fetchPublished(),
        this.host.editor
      )
    } catch (err) {
      this.host.log(`[update] Check failed: ${reasonOf(err)}`)
    }
    if (!this.pressed) this.setStep(required ? 'required' : 'none')
  }

  /** The footer's button: installs, and once installed reloads the window.
   *  VS Code runs the old version until then. */
  async proceed(): Promise<void> {
    if (this.current === 'installed') {
      try {
        await this.host.reloadedFrom.set(this.host.installed)
      } catch (err) {
        this.host.log(`[update] Not saved: ${reasonOf(err)}`)
      }
      await this.host.reloadWindow()
      return
    }
    if (this.current !== 'required') return
    this.pressed = true
    this.setStep('installing')
    try {
      await withTimeout(this.installNewer(), INSTALL_TIMEOUT_MS)
      this.setStep('installed')
    } catch (err) {
      // No way forward from here, so no block either, until the next start.
      const reason = reasonOf(err)
      this.host.log(`[update] Install failed: ${reason}`)
      this.setStep('none')
      this.host.installFailed(reason)
    }
  }

  dispose(): void {
    clearInterval(this.timer)
  }

  /** Installs, and makes sure a reload has a newer version to start. */
  private async installNewer(): Promise<void> {
    await this.host.install()
    const own = parseVersion(this.host.installed)
    const newer = (await this.host.versionsOnDisk()).some((text) => {
      const version = parseVersion(text)
      return own && version && isMinorAhead(version, own)
    })
    if (!newer) throw new Error('VS Code did not install a newer version.')
  }

  private setStep(step: RequiredUpdateStep): void {
    if (step === this.current) return
    this.host.log(`[update] ${this.host.installed}: ${this.current} → ${step}`)
    this.current = step
    this.host.stepChanged(step)
  }
}

function withTimeout<T>(work: Promise<T>, ms: number): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error('It took too long.')), ms)
  })
  return Promise.race([work, timeout]).finally(() => clearTimeout(timer))
}

function reasonOf(err: unknown): string {
  return err instanceof Error ? err.message : String(err)
}
