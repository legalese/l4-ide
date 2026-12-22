/**
 * Open a clone link (see clone-link.ts): confirm, pick a folder, clone,
 * offer to open the clone. A whole repository is cloned through VS Code's
 * Git extension; one folder of it with the git that extension runs. A web
 * page can open such a link, so nothing is fetched or written before the
 * user says yes.
 */
import * as vscode from 'vscode'
import { vscodeGitApi } from '../cloud/vscode-cloud.js'
import { cloneIntoPickedFolder } from '../clone-into-picked-folder.js'
import {
  BAD_CLONE_LINK_MESSAGE,
  CloneCancelled,
  CloneError,
  cloneFolder,
  gitMessage,
  gitRunner,
  parseCloneLink,
  repoLabel,
} from './clone-link.js'

export async function openCloneLink(
  uri: vscode.Uri,
  log: (line: string) => void
): Promise<void> {
  const link = parseCloneLink(uri.query)
  if (!link) {
    void vscode.window.showWarningMessage(BAD_CLONE_LINK_MESSAGE)
    return
  }
  const { folder, branch } = link
  const repo = repoLabel(link.url)
  const what = folder ? `“${folder}” from ${repo}` : repo
  try {
    const gitApi = await vscodeGitApi()
    if ('unavailable' in gitApi) throw new CloneError(gitApi.unavailable)
    const { api } = gitApi

    const choose = 'Choose Folder…'
    const choice = await vscode.window.showInformationMessage(
      `Clone ${what}?`,
      {
        modal: true,
        detail: folder
          ? `A link asked to clone this folder of ${link.url}, with the repository’s history and top-level files, into a folder you choose. To add it to an earlier clone of the repository, choose that clone or the folder it is in.`
          : `A link asked to clone ${link.url} into a folder you choose.`,
      },
      choose
    )
    if (choice !== choose) return

    await cloneIntoPickedFolder(
      `Choose where to put ${repo}`,
      async (parent) => {
        if (folder) {
          const git = gitRunner(api.git?.path ?? 'git')
          const clone = await vscode.window.withProgress(
            {
              location: vscode.ProgressLocation.Notification,
              title: `Cloning ${what}…`,
            },
            () =>
              cloneFolder(
                git,
                parent.fsPath,
                { ...link, folder },
                log,
                async (clone, branchName) => {
                  const pull = `Pull ${branchName}`
                  const answer = await vscode.window.showInformationMessage(
                    `“${folder}” was added after your clone. Pull ${branchName} and add it?`,
                    {
                      modal: true,
                      detail: `Pulling brings your clone at ${clone} up to date with ${repo}. Your own changes stay.`,
                    },
                    pull
                  )
                  return answer === pull
                }
              )
          )
          return vscode.Uri.file(clone)
        }
        const clone = await api.clone(vscode.Uri.parse(link.url), {
          parentPath: parent,
          postCloneAction: 'none',
          ...(branch ? { ref: branch } : {}),
        })
        if (!clone) throw new CloneError(`Cloning ${repo} was cancelled.`)
        return clone
      },
      (clone) =>
        folder
          ? `“${folder}” is in your clone of ${repo} at ${clone.fsPath}.`
          : `Cloned ${repo} to ${clone.fsPath}.`
    )
  } catch (err) {
    if (err instanceof CloneCancelled) return
    log(`clone: ${link.url} ${folder ?? ''} failed: ${gitMessage(err)}`)
    void vscode.window.showErrorMessage(
      err instanceof CloneError
        ? err.message
        : `Couldn’t clone ${what}: ${gitMessage(err)}`
    )
  }
}
