import {
  makeL4RpcRequestType,
  type ExportedFunctionInfo,
  type RuleLens,
} from 'jl4-client-rpc'

/** The parts of an LSP code lens read here. Lines count from 0. */
export interface LspCodeLens {
  range: { start: { line: number } }
  command?: RuleLens
}

export const CodeLensRequestType = makeL4RpcRequestType<
  { textDocument: { uri: string } },
  LspCodeLens[]
>('textDocument/codeLens')

/** The lenses a card in the Exports tab repeats: the decision graph and the Interview. */
export const isCardLens = (lens: RuleLens): boolean =>
  lens.command === 'l4.visualize' || lens.command === 'l4.askMe'

/**
 * The lenses of one export, from all of its file's.
 *
 * A lens sits on the first line of the rule (its GIVEN), while `srcLine` is the line of the rule's
 * name. What says which rule a lens is for is the "Show deploy preview" lens beside it, which has
 * the export's name. Two exports may share a name: the rule is the nearest one above `srcLine`.
 */
export function cardLenses(
  fn: Pick<ExportedFunctionInfo, 'name' | 'srcLine'>,
  lenses: LspCodeLens[]
): RuleLens[] {
  const ruleLine = lenses
    .filter(
      (l) =>
        l.command?.command === 'l4.showDeployPreview' &&
        l.command.arguments[1] === fn.name &&
        l.range.start.line < (fn.srcLine ?? Infinity)
    )
    .reduce((line, l) => Math.max(line, l.range.start.line), -1)
  return lenses.flatMap((l) =>
    l.range.start.line === ruleLine && l.command && isCardLens(l.command)
      ? [l.command]
      : []
  )
}
