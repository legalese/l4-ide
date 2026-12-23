import * as vscode from 'vscode'

/**
 * Ask for a folder and clone into it, then offer to open the clone: in a
 * new window, or added to this window's workspace. False if the user
 * cancelled.
 */
export async function cloneIntoPickedFolder(
  title: string,
  clone: (parent: vscode.Uri) => Promise<vscode.Uri>,
  done: (folder: vscode.Uri) => string
): Promise<boolean> {
  const picked = await vscode.window.showOpenDialog({
    canSelectFolders: true,
    canSelectFiles: false,
    canSelectMany: false,
    openLabel: 'Clone here',
    title,
  })
  if (!picked?.[0]) return false
  const folder = await clone(picked[0])
  void (async () => {
    const open = 'Open Folder'
    const add = 'Add to Workspace'
    const choice = await vscode.window.showInformationMessage(
      done(folder),
      open,
      add
    )
    if (choice === open) {
      await vscode.commands.executeCommand('vscode.openFolder', folder, {
        forceNewWindow: true,
      })
    } else if (choice === add) {
      vscode.workspace.updateWorkspaceFolders(
        vscode.workspace.workspaceFolders?.length ?? 0,
        0,
        { uri: folder }
      )
    }
  })()
  return true
}
