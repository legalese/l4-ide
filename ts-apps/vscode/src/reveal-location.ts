import * as vscode from 'vscode'

/**
 * Show a line of a file: in the editor already showing the file, else in a text editor's
 * group rather than the webview's own, opening the file if it is closed.
 *
 * @param line from 1
 */
export async function revealLocation(uri: string, line: number): Promise<void> {
  const doc =
    vscode.workspace.textDocuments.find((d) => d.uri.toString() === uri) ??
    (await vscode.workspace.openTextDocument(vscode.Uri.parse(uri)))
  const at = Math.max(0, line - 1)
  const range = new vscode.Range(at, 0, at, 0)
  const shown =
    vscode.window.visibleTextEditors.find(
      (e) => e.document.uri.toString() === uri
    ) ?? vscode.window.visibleTextEditors[0]
  const editor = await vscode.window.showTextDocument(doc, {
    selection: range,
    preserveFocus: false,
    ...(shown?.viewColumn ? { viewColumn: shown.viewColumn } : {}),
  })
  editor.revealRange(
    range,
    vscode.TextEditorRevealType.InCenterIfOutsideViewport
  )
}
