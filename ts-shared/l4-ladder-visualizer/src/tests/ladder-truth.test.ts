/**
 * What the editor's ladder says is what L4 says: the rules of
 * `ladder-core/test/fixtures/ladder-truth.jsonl` (written by `jl4-service`'s
 * `LadderTruthSpec`), answered through the model, whose evaluator is this package's own.
 * Set `LADDER_TRUTH_FILE` to read another file of them.
 */
import { readFileSync } from 'node:fs'
import { expect, test } from 'vitest'
import type { FunDecl } from '@repo/viz-expr'
import { LadderModel } from '../lib/model/ladder-model.js'
import type { LadderModelDeps } from '../lib/model/ladder-model.js'

interface Line {
  rule: string
  atoms: string[]
  cases: [string, string, string][]
  ladder: FunDecl
}
const lines = readFileSync(
  // set by hand for a longer run, so no cached result depends on it
  // eslint-disable-next-line turbo/no-undeclared-env-vars
  process.env.LADDER_TRUTH_FILE ??
    new URL(
      '../../../ladder-core/test/fixtures/ladder-truth.jsonl',
      import.meta.url
    ),
  'utf8'
)
  .split('\n')
  .filter((l) => l !== '')
  .map((l) => JSON.parse(l) as Line)

const deps = {} as LadderModelDeps
const truth: Record<string, string> = {
  Holds: 'T',
  Complies: 'T',
  NotApplicable: 'T',
  Fails: 'F',
  InBreach: 'F',
}

test('the verdict of the editor is what L4 says, and a refusal is no question', async () => {
  const faults: string[] = []
  for (const line of lines)
    for (const [given, leaves, said] of line.cases) {
      const model = new LadderModel(line.ladder, deps)
      const answers = new Map(
        line.atoms.map((a, i) => [
          a,
          // an answer for a leaf that has no value is offered too, and must not be taken
          leaves[i] === 'F' ? ('FalseV' as const) : ('TrueV' as const),
        ])
      )
      model.applyAnswers(answers)
      await model.recompute()
      const verdict = model.shownVerdict
      const says =
        verdict === undefined ? model.refusesWith : (truth[verdict] ?? verdict)
      const asked = line.atoms.some(
        (a, i) =>
          leaves[i] === '-' &&
          (model.decoded.nodesByAtomId.get(a) ?? []).some((n) =>
            model.canAnswer(n)
          )
      )
      if (says !== said || asked) {
        faults.push(
          `${line.rule}  on ${given} L4 says ${said}, the editor ${says}${asked ? ', and a refusal can be answered' : ''}`
        )
        break
      }
    }
  expect(faults.slice(0, 3)).toEqual([])
}, 60_000)
