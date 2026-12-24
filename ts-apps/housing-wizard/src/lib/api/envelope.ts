/**
 * The text of an evaluation answer that carries no result, or `undefined` for
 * an answer that does.
 *
 * Two answers carry none. An evaluation that stopped with an error is tagged
 * `Error` (status 422). A rule that declined to answer is tagged `Refused`
 * (status 200: a refusal is an answer, not a failed call, ruled 2026-11-02). In
 * both the text is `contents.contents`: the error's message, or the reason the
 * rule's author wrote.
 */
export function noResultMessage(
  raw: Record<string, unknown>
): string | undefined {
  if (raw.tag !== 'Error' && raw.tag !== 'Refused') return undefined
  const contents =
    typeof raw.contents === 'object' && raw.contents !== null
      ? (raw.contents as Record<string, unknown>)
      : undefined
  if (contents && typeof contents.contents === 'string')
    return contents.contents
  return raw.tag === 'Refused'
    ? 'The rules decline to answer.'
    : 'The rules service reported an error.'
}
