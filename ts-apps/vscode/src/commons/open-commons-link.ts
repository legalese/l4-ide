/**
 * Open a law from the Legalese Commons from a link, e.g. an "Open in VS
 * Code" button on a web page. A web page can trigger the link, so nothing
 * is downloaded or written before the user answers a modal dialog.
 *
 * The extension keeps one Commons copy: a sparse clone of legalese/commons
 * that each new law is added to, or, without git, a folder the laws'
 * files are downloaded into.
 */
import * as vscode from 'vscode'
import * as fs from 'node:fs'
import * as os from 'node:os'
import * as path from 'node:path'
import { vscodeGitApi } from '../cloud/vscode-cloud.js'
import {
  BAD_LINK_MESSAGE,
  COMMONS_FOLDER_NAME,
  asCopyRecord,
  asPendingOpen,
  chooseEncodingFile,
  formatSize,
  isInside,
  lawRepoPath,
  parseCommonsLink,
  pendingOpenApplies,
  PENDING_OPEN_MAX_AGE_MS,
  tildify,
  type CommonsCopyRecord,
  type CommonsLink,
  type PendingOpen,
} from './commons-link.js'
import {
  CommonsError,
  GitCommandError,
  NOT_IN_MAIN_MESSAGE,
  addLawToClone,
  canTakeDownload,
  cloneCommons,
  downloadLaw,
  enclosingCommonsClone,
  gitRunner,
  isCommonsClone,
  isDirectory,
  lawFolder,
  lawPresent,
  lookupLaw,
  pathExists,
  resolvesInside,
  type RunGit,
} from './commons-copy.js'

export const COMMONS_COPY_KEY = 'l4.commons.copy'
export const COMMONS_PENDING_OPEN_KEY = 'l4.commons.pendingOpen'

interface Law {
  link: CommonsLink
  name: string
  /** "113 files, 4 MB", when GitHub said. */
  size?: string
}

export interface CommonsLinks extends vscode.Disposable {
  openLink(uri: vscode.Uri): Promise<void>
}

export function registerCommonsLinks(
  context: vscode.ExtensionContext,
  log: (message: string) => void
): CommonsLinks {
  const state = context.globalState
  const home = os.homedir()
  const shown = (p: string) => tildify(p, home)
  let busy = false

  const findGit = async (): Promise<RunGit | undefined> => {
    const result = await vscodeGitApi()
    const gitPath = 'api' in result ? result.api.git?.path : undefined
    return gitPath ? gitRunner(gitPath) : undefined
  }

  /** The remembered copy, if it is still there and still a Commons copy. */
  const rememberedCopy = async (
    git: RunGit | undefined
  ): Promise<CommonsCopyRecord | undefined> => {
    const rec = asCopyRecord(state.get(COMMONS_COPY_KEY))
    if (!rec || !(await isDirectory(rec.path))) return undefined
    if (rec.kind === 'download') {
      return (await isDirectory(path.join(rec.path, 'subjects'))) &&
        !(await pathExists(path.join(rec.path, '.git')))
        ? rec
        : undefined
    }
    if (!git) {
      return (await pathExists(path.join(rec.path, '.git'))) ? rec : undefined
    }
    return (await isCommonsClone(git, rec.path)) ? rec : undefined
  }

  const remember = (rec: CommonsCopyRecord) =>
    state.update(COMMONS_COPY_KEY, {
      path: vscode.Uri.file(rec.path).fsPath,
      kind: rec.kind,
    })

  const sizeText = (law: Law) => (law.size ? ` (${law.size})` : '')

  const showError = (law: Law, err: unknown) => {
    if (err instanceof CommonsError) {
      void vscode.window.showWarningMessage(err.message)
      return
    }
    log(`opening ${lawRepoPath(law.link.law)} failed: ${String(err)}`)
    const detail =
      err instanceof GitCommandError
        ? (err.stderr.trim().split('\n').pop() ?? '')
        : err instanceof Error
          ? err.message
          : String(err)
    void vscode.window.showErrorMessage(
      `Couldn’t get “${law.name}” from the Legalese Commons${detail ? `: ${detail}` : '.'}`
    )
  }

  const withProgress = <T>(
    law: Law,
    task: (report: (message: string) => void) => Promise<T>
  ): Thenable<T> =>
    vscode.window.withProgress(
      {
        location: vscode.ProgressLocation.Notification,
        title: `Getting “${law.name}” from the Legalese Commons`,
      },
      (progress) => task((message) => progress.report({ message }))
    )

  // ── Opening ───────────────────────────────────────────────────────

  /** The file (or folder) to open for the link, inside the copy. */
  const targetIn = async (copy: string, link: CommonsLink): Promise<string> => {
    const lawDir = lawFolder(copy, link.law)
    if (!link.encoding) return lawDir
    const encDir = path.join(lawDir, 'encodings', link.encoding)
    if (!(await isDirectory(encDir))) return lawDir
    let manifest: unknown
    const manifestPath = path.join(encDir, 'encoding.json')
    if (await resolvesInside(copy, manifestPath)) {
      try {
        manifest = JSON.parse(await fs.promises.readFile(manifestPath, 'utf8'))
      } catch {
        // no usable encoding.json: NOTES.md or the folder
      }
    }
    const file = chooseEncodingFile(manifest, (name) => {
      const p = path.join(encDir, name)
      if (!isInside(encDir, p)) return false
      try {
        return fs.statSync(p).isFile()
      } catch {
        return false
      }
    })
    return file ? path.join(encDir, file) : encDir
  }

  const show = async (target: string) => {
    const uri = vscode.Uri.file(target)
    if (!(await isDirectory(target))) {
      await vscode.window.showTextDocument(uri, { preview: false })
    }
    await vscode.commands.executeCommand('revealInExplorer', uri)
  }

  const openInCopy = async (copy: string, law: Law) => {
    if (!(await lawPresent(copy, law.link.law))) {
      throw new CommonsError(
        `${lawRepoPath(law.link.law)} isn’t in ${shown(copy)}. Check the folder’s git status, then open the link again.`
      )
    }
    const target = await targetIn(copy, law.link)
    if (!(await resolvesInside(copy, target))) {
      throw new Error(`${target} is outside ${copy}`)
    }
    const here = (vscode.workspace.workspaceFolders ?? []).some(
      (f) => f.uri.scheme === 'file' && isInside(f.uri.fsPath, target)
    )
    if (here) {
      await show(target)
      return
    }
    const folder = vscode.Uri.file(copy)
    const pending: PendingOpen = {
      folder: folder.fsPath,
      file: vscode.Uri.file(target).fsPath,
      at: Date.now(),
    }
    await state.update(COMMONS_PENDING_OPEN_KEY, pending)
    await vscode.commands.executeCommand('vscode.openFolder', folder, {
      forceNewWindow:
        (vscode.workspace.workspaceFolders?.length ?? 0) > 0 ||
        vscode.workspace.workspaceFile !== undefined,
    })
  }

  /** A file a link asked for before this window opened its folder. */
  const openPending = async () => {
    const pending = asPendingOpen(state.get(COMMONS_PENDING_OPEN_KEY))
    if (!pending) return
    if (Date.now() - pending.at > PENDING_OPEN_MAX_AGE_MS) {
      await state.update(COMMONS_PENDING_OPEN_KEY, undefined)
      return
    }
    const folders = (vscode.workspace.workspaceFolders ?? [])
      .filter((f) => f.uri.scheme === 'file')
      .map((f) => f.uri.fsPath)
    if (!pendingOpenApplies(pending, folders, Date.now())) return
    await state.update(COMMONS_PENDING_OPEN_KEY, undefined)
    if (!(await resolvesInside(pending.folder, pending.file))) return
    if (!(await pathExists(pending.file))) return
    await show(pending.file)
  }

  // ── Getting the law ───────────────────────────────────────────────

  const addToClone = async (clone: string, law: Law, git: RunGit) => {
    await remember({ path: clone, kind: 'git' })
    await withProgress(law, (report) =>
      addLawToClone(git, clone, law.link.law, law.name, report)
    )
    await openInCopy(clone, law)
  }

  const addToDownload = async (copy: string, law: Law) => {
    if (!(await lawPresent(copy, law.link.law))) {
      await withProgress(law, (report) =>
        downloadLaw(copy, law.link.law, {
          onProgress: (done, total) =>
            report(`Downloading ${done} of ${total} files…`),
        })
      )
    }
    await remember({ path: copy, kind: 'download' })
    await openInCopy(copy, law)
  }

  /** Ask for a folder, then clone (or download) into it. */
  const chooseFolder = async (
    law: Law,
    git: RunGit | undefined
  ): Promise<void> => {
    const picked = await vscode.window.showOpenDialog({
      canSelectFolders: true,
      canSelectFiles: false,
      canSelectMany: false,
      openLabel: 'Put It Here',
      title: 'Choose where to put the Legalese Commons folder',
    })
    if (!picked?.[0]) return
    const dir = picked[0].fsPath
    const sub = path.join(dir, COMMONS_FOLDER_NAME)
    // Not awaited: an unanswered notification mustn't hold up other links.
    const refuse = (message: string) => {
      const another = 'Choose Another Folder…'
      void vscode.window.showErrorMessage(message, another).then((choice) => {
        if (choice === another) {
          void exclusive(law, () => chooseFolder(law, git))
        }
      })
    }
    if (git) {
      const clone =
        (await enclosingCommonsClone(git, dir)) ??
        ((await isCommonsClone(git, sub)) ? sub : undefined)
      if (clone) return addToClone(clone, law, git)
      if (await pathExists(sub)) {
        return refuse(
          `${shown(dir)} already has a folder named ${COMMONS_FOLDER_NAME} that isn’t a Commons clone. Choose another folder.`
        )
      }
      await withProgress(law, async (report) => {
        report('Cloning legalese/commons…')
        await cloneCommons(git, sub)
        await remember({ path: sub, kind: 'git' })
        await addLawToClone(git, sub, law.link.law, law.name, report)
      })
      await openInCopy(sub, law)
      return
    }
    if (!(await canTakeDownload(sub))) {
      return refuse(
        (await pathExists(path.join(sub, '.git')))
          ? `${shown(sub)} is a git clone, and git isn’t available in this VS Code to add to it. Choose another folder.`
          : `${shown(dir)} already has a folder named ${COMMONS_FOLDER_NAME} that isn’t a Commons copy. Choose another folder.`
      )
    }
    await addToDownload(sub, law)
  }

  const noGitNote =
    'Git isn’t available in this VS Code, so the law’s files are downloaded instead: that copy runs, but can’t send changes back.'

  /** One law at a time, so two links can't write the same folder. */
  const exclusive = async (law: Law, task: () => Promise<void>) => {
    if (busy) {
      void vscode.window.showInformationMessage(
        'A law from the Legalese Commons is being opened already.'
      )
      return
    }
    busy = true
    try {
      await task()
    } catch (err) {
      showError(law, err)
    } finally {
      busy = false
    }
  }

  const openLink = async (uri: vscode.Uri): Promise<void> => {
    const link = parseCommonsLink(uri.query)
    if (!link) {
      void vscode.window.showWarningMessage(BAD_LINK_MESSAGE)
      return
    }
    const law: Law = { link, name: path.posix.basename(link.law) }
    await exclusive(law, async () => {
      const git = await findGit()
      const copy = await rememberedCopy(git)
      if (copy && (await lawPresent(copy.path, link.law))) {
        await openInCopy(copy.path, law)
        return
      }

      const info = await vscode.window.withProgress(
        {
          location: vscode.ProgressLocation.Window,
          title: 'Looking up the law in the Legalese Commons',
        },
        () => lookupLaw(link.law)
      )
      if (info.missing) {
        void vscode.window.showWarningMessage(NOT_IN_MAIN_MESSAGE)
        return
      }
      if (info.name) law.name = info.name
      if (info.files !== undefined && info.bytes !== undefined) {
        law.size = formatSize(info.files, info.bytes)
      }
      const repoPath = lawRepoPath(link.law)

      if (copy && (copy.kind === 'download' || git)) {
        const add = copy.kind === 'git' ? 'Add to Clone' : 'Add to Copy'
        const another = 'Choose Another Folder…'
        const choice = await vscode.window.showInformationMessage(
          copy.kind === 'git'
            ? `Add “${law.name}” to your Commons clone?`
            : `Add “${law.name}” to your Commons copy?`,
          {
            modal: true,
            detail:
              copy.kind === 'git'
                ? `${shown(copy.path)} already holds legalese/commons. ${repoPath} is added to it${sizeText(law)}.`
                : `${shown(copy.path)} already holds files downloaded from legalese/commons. ${repoPath} is downloaded into it${sizeText(law)}.` +
                  (git ? '' : ` ${noGitNote}`),
          },
          add,
          another
        )
        if (choice === add) {
          if (copy.kind === 'git' && git) await addToClone(copy.path, law, git)
          else await addToDownload(copy.path, law)
        } else if (choice === another) {
          await chooseFolder(law, git)
        }
        return
      }

      const choose = 'Choose Folder…'
      const choice = await vscode.window.showInformationMessage(
        `Open “${law.name}” from the Legalese Commons?`,
        {
          modal: true,
          detail: git
            ? `A link asked to open this law from github.com/legalese/commons. Only ${repoPath} is checked out${sizeText(law)}; the rest of the repository stays on GitHub.`
            : `A link asked to open this law from github.com/legalese/commons. Only ${repoPath} is downloaded${sizeText(law)}; the rest of the repository stays on GitHub. ${noGitNote}`,
        },
        choose
      )
      if (choice !== choose) return
      await chooseFolder(law, git)
    })
  }

  // A link may have opened this window's folder for a file; the focus
  // check covers a window that had the folder open already.
  void openPending().catch((err) => log(`pending open failed: ${String(err)}`))
  const focusSub = vscode.window.onDidChangeWindowState((e) => {
    if (!e.focused) return
    setTimeout(() => {
      void openPending().catch((err) =>
        log(`pending open failed: ${String(err)}`)
      )
    }, 1000)
  })

  return {
    openLink,
    dispose: () => focusSub.dispose(),
  }
}
