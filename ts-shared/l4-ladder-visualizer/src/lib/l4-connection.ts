import type { InlineExprsRequestParams } from '@repo/viz-expr'
import { makeVizInfoDecoder } from '@repo/viz-expr'
import type { EvalAppResult, LadderBackendApi } from 'jl4-client-rpc'
import {
  EvalAppRequestType,
  EvalAppRequestParams,
  InlineExprsRequestType,
} from 'jl4-client-rpc'

const decodeInlineExprsResult = makeVizInfoDecoder()

/** Higher-level wrapper around functionality provided by the LadderBackendApi (i.e., the Ladder backend and hosting webview).
 * The software design here was inspired by VSCode-Lean's 'EditorConnection' and 'EditorApi'.
 */
export class L4Connection {
  /** `rule`: in a rule's own tab, the rule as drawn, so that the backend answers from its
   *  drawing (`l4/ruleLadder`); else the decision graph's. */
  constructor(
    private readonly api: LadderBackendApi,
    private readonly rule?: string
  ) {}

  // TODO: Think about how we can remove the need for consumers of L4Connection to supply a `verDocId`
  // it feels like something that L4Connection can just get by itself from LadderEnv; or perhaps it can be passed in when L4Connection is created

  /** Initiate the process of inlining exprs with the given Uniques */
  async inlineExprs(
    uniques: InlineExprsRequestParams['uniques'],
    verDocId: InlineExprsRequestParams['verDocId']
  ): Promise<void> {
    const params: InlineExprsRequestParams = {
      uniques,
      verDocId,
      ...(this.rule === undefined ? {} : { rule: this.rule }),
    }
    const renderLadderInfoEither = decodeInlineExprsResult(
      await this.api.sendClientRequest(InlineExprsRequestType, params)
    )
    // TODO: Improve this in the future
    if (renderLadderInfoEither._tag === 'Right') {
      await this.api.updateViz(renderLadderInfoEither.right)
    } else {
      throw new Error('Error: Failed to decode InlineExprsRequestParams')
    }
  }

  /** Evaluate an App with actual arguments on the backend. */
  async evalApp(
    appExpr: EvalAppRequestParams['appExpr'],
    args: EvalAppRequestParams['args'],
    verDocId: EvalAppRequestParams['verDocId']
  ): Promise<EvalAppResult | null> {
    const params: EvalAppRequestParams = {
      appExpr,
      args,
      verDocId,
      ...(this.rule === undefined ? {} : { rule: this.rule }),
    }
    return this.api.sendClientRequest(EvalAppRequestType, params)
  }
}
