/** Small wire-format rules for the tests: App-free, so no backend is ever asked. */
import type {
  ConsiderArm,
  FunDecl as VizFunDecl,
  IRExpr,
  VersionedDocId,
} from '@repo/viz-expr'
import type { L4Connection } from '../lib/l4-connection.js'

export const nm = (label: string, unique: number) => ({ label, unique })
export const iid = (id: number) => ({ id })

export const ubool = (id: number, unique: number, label: string): IRExpr => ({
  $type: 'UBoolVar',
  id: iid(id),
  name: nm(label, unique),
  value: 'UnknownV',
  canInline: false,
  atomId: `atom-${unique}`,
})
export const and = (id: number, args: IRExpr[]): IRExpr => ({
  $type: 'And',
  id: iid(id),
  args,
})
export const or = (id: number, args: IRExpr[]): IRExpr => ({
  $type: 'Or',
  id: iid(id),
  args,
})
export const trueE = (id: number): IRExpr => ({
  $type: 'TrueE',
  id: iid(id),
  name: nm('TRUE', 900 + id),
})
export const falseE = (id: number): IRExpr => ({
  $type: 'FalseE',
  id: iid(id),
  name: nm('FALSE', 900 + id),
})

/** A condition as the language server sends it: a rule of its own. */
export const guard = (body: IRExpr): VizFunDecl => ({
  $type: 'FunDecl',
  id: iid(0),
  name: nm('TRUE', 0),
  params: [],
  body,
})

export const arm = (
  id: number,
  unique: number,
  pattern: string,
  body: IRExpr
): ConsiderArm => ({
  id: iid(id),
  name: nm(`type is ${pattern}`, unique),
  atomId: `atom-${unique}`,
  guard:
    pattern === 'OTHERWISE'
      ? { $type: 'Otherwise', keyword: 'OTHERWISE' }
      : { $type: 'Pattern', pattern },
  binds: [],
  covers: [],
  body,
})

/**
 * served AND (CONSIDER type: full-time → TRUE, part-time → two days, OTHERWISE → FALSE)
 * AND (certificate OR short)
 */
export const sickLeave: VizFunDecl = {
  $type: 'FunDecl',
  id: iid(1),
  name: nm('is entitled to paid sick leave', 1),
  params: [nm('worker', 2)],
  body: and(2, [
    ubool(3, 10, 'has served 3 months'),
    {
      $type: 'Consider',
      id: iid(4),
      scrutinee: 'employment type',
      missing: [],
      arms: [
        arm(5, 20, 'full-time', trueE(6)),
        arm(7, 21, 'part-time', ubool(8, 11, 'works 2 days a week')),
        arm(9, 22, 'OTHERWISE', falseE(10)),
      ],
    },
    or(11, [
      ubool(12, 12, 'has a medical certificate'),
      ubool(13, 13, 'is away at most 2 days'),
    ]),
  ]),
}

/**
 * (CONSIDER type: full-time → TRUE, part-time → two days; no branch for intern)
 * AND certificate. The CONSIDER comes first, so evaluation always reaches it.
 */
export const internLeftOut: VizFunDecl = {
  $type: 'FunDecl',
  id: iid(1),
  name: nm('is entitled to paid sick leave', 1),
  params: [nm('worker', 2)],
  body: and(2, [
    {
      $type: 'Consider',
      id: iid(4),
      scrutinee: 'employment type',
      missing: ['intern'],
      arms: [
        arm(5, 20, 'full-time', trueE(6)),
        arm(7, 21, 'part-time', ubool(8, 11, 'works 2 days a week')),
      ],
    },
    ubool(12, 12, 'has a medical certificate'),
  ]),
}

// never actually invoked (no App leaves); present only to satisfy the constructor.
export const deps = {
  l4Connection: {
    evalApp: () => {
      throw new Error('evalApp must not be called for an App-free tree')
    },
  } as unknown as L4Connection,
  verDocId: {} as VersionedDocId,
}
