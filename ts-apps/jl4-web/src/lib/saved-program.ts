// The program last edited in this browser, so closing the editor doesn't lose
// it: the next visit opens it again. With several editor tabs open, the last
// edit wins.

const KEY = 'l4-editor-program'

export function loadSavedProgram(): string | undefined {
  try {
    const program = localStorage.getItem(KEY)
    return program?.trim() ? program : undefined
  } catch {
    // Storage blocked by the browser's settings
    return undefined
  }
}

export function saveProgram(program: string): void {
  try {
    localStorage.setItem(KEY, program)
  } catch (error) {
    console.warn(`Could not save the program in this browser: ${error}`)
  }
}
