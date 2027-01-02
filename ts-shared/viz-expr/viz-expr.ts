import { Schema, Pretty, JSONSchema } from 'effect'
import { VersionedDocId } from './versioned-doc-id.js'

/**********************
      VizExpr IR
************************

The following is pretty much adapted / copied from the interfaces sketched at
https://github.com/legalese/lam4/blob/main/experiments/ide-interfaces/l4extensionprototype/src/interfaces/decisionLogicIRNode.ts

The main difference is that I'm experimenting with using Effect schemas,
in order to get functionality like serialization/deserialization, generation of the corresponding JSON Schemas, and better error messages.

-----------------
  Design intent
-----------------

I framed the visualizer inputs in terms of PL concepts,
as opposed to 'lower-level' graph visualization concepts (e.g. overlaying and connecting nodes),
because my understanding was that Matthew Waddington wanted
the produced components to be things that other legal DSLs can also benefit from.
In particular, he seemed to want something like
a 'L4-lite' intermediate representation whose semantics was mostly confined to propositional logic,
and that other legal DSLs can either compile to (so as, e.g., to use tools whose inputs
are in terms of this intermediate representation)
or extend with their own features.

Furthermore, if the visualizer inputs were framed in terms of, e.g., 'lower-level' graph visualization concepts,
that wouldn't be very different from visualization tools that already exist for visualizing graphs.

The other design goal was to try to come up with something that's simple while still being relatively extensible.
If there are things that do not seem easily extensible, please do not hesitate to point those out.

---------------------------------------
  Relationship to previous prototypes
---------------------------------------
In coming up with the following, I
* looked through all the visualization-related components we've previously done (mathlangvis, Jules' ladder diagram, Meng's layman, vue pure pdpa)
and did a quick personal assessment of their software interfaces, design intents,
and practical pros and cons when it came to re-using them for this usecase.
 (In particular, I've run and played with most of them.)
* also looked at Maryam's https://github.com/Meowyam/lspegs

If it seems like there are aspects of extant work that have not been considered in the following,
it's likely because they are either not needed for the v1 mvp or looked like they'd have other practical disadvantages.
*/

/***************************
  Common types and schemas
****************************/

/*
Note: We need some type declarations, in addition to the Effect schemas,
in order to implement recursive and mutually recursive schemas.
See https://effect.website/docs/schema/advanced-usage/#recursive-schemas
*/

/***********************************************************
        Name
  (a label / 'RawName' and a Unique for equality of exprs)
*************************************************************/

export const Name = Schema.Struct({
  /** Uniques for checking whether, e.g., two UBoolVar IRNodes actually refer to the same proposition.
   *
   * UBoolVar IRNodes that refer to the same proposition can nevertheless differ
   * in virtue of eg having different nlg annotations.  */
  unique: Schema.Number,
  label: Schema.String,
})

export interface Name {
  /** For equality of exprs */
  readonly unique: Unique
  /** The label is what gets displayed in or around the box. */
  readonly label: string
}

export type Unique = number

/*******************************
           IRId
********************************/

/** Stable IDs useful for things like bidirectional synchronization down the road */
export const IRId = Schema.Struct({
  id: Schema.Number,
})

/** Stable IDs useful for things like bidirectional synchronization down the road */
export interface IRId {
  readonly id: number
}

/*****************
  Core IR node
*****************/

export interface IRNode {
  /** Discriminating property for IRNodes */
  readonly $type: string
  /** (Stable) ID for this IRNode */
  readonly id: IRId
}

export const IRNode = Schema.Struct({
  $type: Schema.String,
  id: IRId,
})

/*******************************
     IR node for Ladder viz
********************************/

/** A leaf that evaluation can only refuse at, and the reason it refuses with: a
 *  `REFUSE "…"`, or the bare name of a rule that always refuses. */
export interface LeafRefusal {
  /** The leaf's `name.unique`, which every box of that leaf in the drawing has. */
  readonly unique: Unique
  readonly reason: string
}

export interface FunDecl extends IRNode {
  readonly $type: 'FunDecl'
  readonly name: Name
  readonly params: readonly Name[] // TODO: Will worry about adding type info later
  readonly body: IRExpr
  /** The leaves of `body`, and of the expansions in it, that evaluation can only refuse at.
   *  Such a leaf is not a question: it has no value and takes no answer. Absent when the
   *  drawing has none, and from older servers. */
  readonly refusals?: readonly LeafRefusal[]
  /** The DECIDE's head as written, its arguments in place (`a \`is before\` b`),
   *  on one line; an input only the GIVEN names follows as `OF input`. Absent from older
   *  servers. */
  readonly head?: string
  /** The line the DECIDE starts on (its GIVEN, when it has one), from 1. Absent from older
   *  servers. */
  readonly line?: number
}

/** The Ladder graph visualizer focuses on boolean formulas. */
export type IRExpr =
  | And
  | Or
  | Not
  | Implies
  | UBoolVar
  | TrueE
  | FalseE
  | App
  | InertE
  | Consider

/* Thanks to Andres for pointing out that an n-ary representation would be better for the arguments for And / Or.
It's one of those things that seems obvious in retrospect; to quote
Brent Yorgey: "The set of booleans forms a monoid under conjunction (with identity True), disjunction (with identity False)" */

/**
* Preconditions / assumptions
* - The visualizer assumes that any nested ANDs/ORs have already been 'flattened'.
    E.g., nested exprs like (AND [a (AND [b])]) should have already been rewritten to (AND [a b]).
    This should be done in order to reduce visual clutter in the generated graph; but the visualizer will not do this sort of flattening.
*/
export interface And extends IRNode {
  readonly $type: 'And'
  readonly args: readonly IRExpr[]
}

/**
* Preconditions / assumptions
* - The visualizer assumes that any nested ANDs/ORs have already been 'flattened'.
    E.g., nested exprs like (AND [a (AND [b])]) should have already been rewritten to (AND [a b]).
    This should be done in order to reduce visual clutter in the generated graph; but the visualizer will not do this sort of flattening.
*/
export interface Or extends IRNode {
  readonly $type: 'Or'
  readonly args: readonly IRExpr[]
}

export interface Not extends IRNode {
  readonly $type: 'Not'
  readonly negand: IRExpr
}

/**
 * Material implication — the SEAM between a rule's scope and its requirement.
 *
 * Emphatically NOT sugar for `Not scope Or requirement`. That expansion is
 * truth-functionally perfect and shape-destroying: it discards the scope /
 * requirement split — the first two questions anyone asks of a rule ("does this
 * bite me?", then "so what must be true?") — and, worse, it cannot tell apart the
 * two cases a reader most needs told apart. A window the rule never reached (N/A)
 * and a window that complies BOTH satisfy `NOT P OR Q`. Same value; different ink.
 *
 * Consumers that want only the Boolean FUNCTION (BDD compilation, question
 * ordering) may read it classically and are correct to. Consumers that draw a
 * PICTURE may not; use `expandImplies` if you have no seam of your own.
 */
export interface Implies extends IRNode {
  readonly $type: 'Implies'
  readonly scope: IRExpr
  readonly requirement: IRExpr
  /** The connective AS THE DRAFTER WROTE IT: `'IMPLIES'` or `'=>'`. Like prose,
   *  the operator is shown as written — the picture does not get to invent
   *  a register the source did not use. (Never `'MUST'`: there is no constitutive
   *  MUST in L4. MUST is regulative, and the ladder does not draw those.) */
  readonly seam: string
}

export interface App extends IRNode {
  readonly $type: 'App'
  readonly fnName: Name
  readonly args: readonly IRExpr[]
  /** Stable UUIDv5 derived from function name, atom label, and input refs. */
  readonly atomId: string
  /** The called rule's body with this call's actual arguments substituted (beta reduction).
   *
   *  The editor's drawing can have it: jl4-lsp's `l4.visualize` sends it for a call of a
   *  boolean rule of the module (which drawings carry it is decided in jl4-lsp/src/LSP/L4/);
   *  the service's query plan does not.
   *  This is the CONTRACT the server meets: it must translate the expansion in the
   *  CALLER's context, so its atomIds are in the caller's namespace and a leaf that IS one
   *  of the caller's own leaves carries that leaf's atomId; it must give every node an id fresh across the whole FunDecl (ladder-core's
   *  adapter rejects a repeat); and it must omit the field when the callee is not a rule of
   *  this module, is already being expanded (recursion), or the decision's node budget is
   *  spent. Optional on the wire: a client that ignores it draws the call as one box, as
   *  before. See `UBoolVar.expansion`. */
  readonly expansion?: IRExpr
}

/**
 * A CONSIDER (or an IF / BRANCH chain) whose every result is a BOOLEAN, drawn as a switch:
 * one lane per arm, in source order, and the first arm that matches wins.
 *
 * Each arm is one way the scrutinee can turn out. A `Pattern` arm is a WHEN, an `Otherwise`
 * arm is OTHERWISE or ELSE, and a `Condition` arm is an IF or BRANCH test, whose condition
 * is a ladder of its own. An arm that the reader answers directly carries a `name` (its
 * Unique, so the evaluator can bind it like any other atom) and an `atomId` (so the query
 * plan can take it as a binding): "the scrutinee is this case". A `Condition` arm has
 * neither, because its condition's own atoms are what gets answered.
 *
 * The arms of one CONSIDER exclude each other: exactly one of them is taken. That is why it
 * is a node of its own and not an OR of ANDs, which would let two cases hold at once.
 */
export interface Consider extends IRNode {
  readonly $type: 'Consider'
  /** What is looked at, as written: `worker's employment type`. */
  readonly scrutinee: string
  readonly arms: readonly ConsiderArm[]
  /** Cases with no WHEN and no OTHERWISE, from the exhaustiveness check. Evaluation would
   *  stop on any of them, so they never make the CONSIDER true. */
  readonly missing: readonly string[]
}

export interface ConsiderArm {
  readonly id: IRId
  /** The lane's proposition ("the scrutinee is this case"), or null for a `Condition` arm. */
  readonly name: Name | null
  /** Stable id for the lane's proposition, as for `UBoolVar.atomId`; null for a `Condition` arm. */
  readonly atomId: string | null
  readonly guard: ConsiderGuard
  /** Names the pattern introduces, e.g. `c` in `WHEN JUST c`. */
  readonly binds: readonly string[]
  /** For OTHERWISE / ELSE: the cases it stands for, when the scrutinee's type is known. */
  readonly covers: readonly string[]
  /** The lane's result: a BOOLEAN expression (TRUE and FALSE included). */
  readonly body: IRExpr
}

export type ConsiderGuard =
  | { readonly $type: 'Pattern'; readonly pattern: string }
  | { readonly $type: 'Otherwise'; readonly keyword: string }
  | { readonly $type: 'Condition'; readonly condition: IRExpr }

/** For the original Viz / IRExpr (as opposed to the values that the frontend evaluator uses) */
export type UBoolValue = Schema.Schema.Type<typeof UBoolValue>
export type BoolValue = Schema.Schema.Type<typeof BoolValue>
export type Value = UBoolValue

/** Declared by hand rather than read off the schema, because `expansion` makes it recursive
 *  (the same reason `And`, `Or`, `Not` and `App` are). Keep it in step with the `UBoolVar` schema. */
export interface UBoolVar extends IRNode {
  readonly $type: 'UBoolVar'
  readonly value: UBoolValue
  readonly name: Name
  readonly canInline: boolean
  /** Stable UUIDv5 derived from function name, atom label, and input refs. */
  readonly atomId: string
  /** See the `UBoolVar` schema below. */
  readonly typically?: boolean | null
  /** For a CALL leaf (`canInline: true`, e.g. `` `is creditworthy` OF a ``): the called rule's
   *  body with the actual arguments substituted, in the caller's context. Same contract as
   *  `App.expansion`. Absent on every other leaf. */
  readonly expansion?: IRExpr
  /** See `MemberPhrase`. Absent on every leaf but a call of the prelude's `elem`. */
  readonly phrase?: MemberPhrase
}

/**
 * A NOTE on a leaf that is a call of the prelude's `elem` (`elem member list`): what to say
 * about it, in words taken from the source as written, never evaluated. The leaf's value, its
 * name and its `atomId` are those of the call; the note changes only how it is drawn.
 * `items` is present when the list is written out (in the call, or in the DECIDE of a name);
 * `list` when it is a name or an expression, as written. Only the editor's ladder has it:
 * the one in the service's query plan has the call as it prints.
 */
export interface MemberPhrase {
  /** The first argument, as written, on one line. */
  readonly member: string
  /** What the prelude says between them: `is one of`. */
  readonly words: string
  readonly list?: string
  /** The source text of each item as written (a string keeps its quotes). */
  readonly items?: readonly string[]
}

/** Inert elements are grammatical scaffolding that always evaluate to True */
export type InertE = Schema.Schema.Type<typeof InertE>

/***********************************
  The corresponding Effect Schemas
************************************/

export const IRExpr = Schema.Union(
  Schema.suspend((): Schema.Schema<And> => And),
  Schema.suspend((): Schema.Schema<Or> => Or),
  Schema.suspend((): Schema.Schema<Not> => Not),
  Schema.suspend((): Schema.Schema<Implies> => Implies),
  Schema.suspend((): Schema.Schema<UBoolVar> => UBoolVar),
  Schema.suspend((): Schema.Schema<TrueE> => TrueE),
  Schema.suspend((): Schema.Schema<FalseE> => FalseE),
  Schema.suspend((): Schema.Schema<App> => App),
  Schema.suspend((): Schema.Schema<InertE> => InertE),
  Schema.suspend((): Schema.Schema<Consider> => Consider)
).annotations({ identifier: 'IRExpr' })

export const App = Schema.Struct({
  $type: Schema.tag('App'),
  id: IRId,
  fnName: Name,
  args: Schema.Array(IRExpr),
  /** Stable UUIDv5 derived from function name, atom label, and input refs. */
  atomId: Schema.String,
  /** See `App.expansion` (the interface). Optional, so a reply without it decodes as before. */
  expansion: Schema.optional(
    Schema.suspend((): Schema.Schema<IRExpr> => IRExpr)
  ),
}).annotations({ identifier: 'App' })

// // TODO: Need to look more carefully at L4's NamedExpr
// export const NamedExpr = Schema.Struct({
//   $type: Schema.tag('NamedExpr'),
//   id: IRId,
//   name: Name,
//   expr: IRExpr,
// }).annotations({ identifier: 'NamedExpr' })

// export const AppNamed = Schema.Struct({
//   $type: Schema.tag('AppNamed'),
//   id: IRId,
//   fnName: Name,
//   args: Schema.Array(NamedExpr),
// }).annotations({ identifier: 'AppNamed' })

export const LeafRefusal = Schema.Struct({
  unique: Schema.Number,
  reason: Schema.String,
}).annotations({ identifier: 'LeafRefusal' })

export const FunDecl = Schema.Struct({
  $type: Schema.tag('FunDecl'),
  id: IRId,
  name: Name,
  params: Schema.Array(Name),
  body: IRExpr,
  refusals: Schema.optional(Schema.Array(LeafRefusal)),
  head: Schema.optional(Schema.String),
  line: Schema.optional(Schema.Number),
}).annotations({ identifier: 'FunDecl' })

export const And = Schema.Struct({
  $type: Schema.tag('And'),
  id: IRId,
  args: Schema.Array(IRExpr),
}).annotations({ identifier: 'And' })

export const Or = Schema.Struct({
  $type: Schema.tag('Or'),
  id: IRId,
  args: Schema.Array(IRExpr),
}).annotations({ identifier: 'Or' })

export const Not = Schema.Struct({
  $type: Schema.tag('Not'),
  negand: IRExpr,
  id: IRId,
}).annotations({ identifier: 'Not' })

export const Implies = Schema.Struct({
  $type: Schema.tag('Implies'),
  id: IRId,
  scope: IRExpr,
  requirement: IRExpr,
  seam: Schema.String,
}).annotations({ identifier: 'Implies' })

export const ConsiderGuard: Schema.Schema<ConsiderGuard> = Schema.Union(
  Schema.Struct({ $type: Schema.tag('Pattern'), pattern: Schema.String }),
  Schema.Struct({ $type: Schema.tag('Otherwise'), keyword: Schema.String }),
  Schema.Struct({
    $type: Schema.tag('Condition'),
    condition: Schema.suspend((): Schema.Schema<IRExpr> => IRExpr),
  })
).annotations({ identifier: 'ConsiderGuard' })

export const ConsiderArm: Schema.Schema<ConsiderArm> = Schema.Struct({
  id: IRId,
  name: Schema.NullOr(Name),
  atomId: Schema.NullOr(Schema.String),
  guard: ConsiderGuard,
  binds: Schema.Array(Schema.String),
  covers: Schema.Array(Schema.String),
  body: Schema.suspend((): Schema.Schema<IRExpr> => IRExpr),
}).annotations({ identifier: 'ConsiderArm' })

export const Consider: Schema.Schema<Consider> = Schema.Struct({
  $type: Schema.tag('Consider'),
  id: IRId,
  scrutinee: Schema.String,
  arms: Schema.Array(ConsiderArm),
  missing: Schema.Array(Schema.String),
}).annotations({ identifier: 'Consider' })

/** Every sub-expression a `Consider` holds, conditions first within each arm. */
export function considerChildren(e: Consider): IRExpr[] {
  const out: IRExpr[] = []
  for (const arm of e.arms) {
    if (arm.guard.$type === 'Condition') out.push(arm.guard.condition)
    out.push(arm.body)
  }
  return out
}

export const BoolValue = Schema.Union(
  Schema.Literal('FalseV'),
  Schema.Literal('TrueV')
)
export const UBoolValue = Schema.Union(BoolValue, Schema.Literal('UnknownV'))

export const UBoolVar: Schema.Schema<UBoolVar> = Schema.Struct({
  $type: Schema.tag('UBoolVar'),
  value: UBoolValue,
  id: IRId,
  name: Name,
  canInline: Schema.Boolean,
  /** Stable UUIDv5 derived from function name, atom label, and input refs. */
  atomId: Schema.String,
  /**
   * The atom's BOOLEAN `TYPICALLY` default, if it refers to a boolean binder
   * that declared one (`TRUE`/`FALSE`); otherwise `null`/absent. Populated by
   * the Haskell ladder builder. A rebuttable presumption: drives both the
   * tentative rendering and the question-ordering prior. Only boolean binders
   * contribute — a numeric/string `TYPICALLY` is never a probability over a
   * derived comparison, so it never appears here. See `typicallyBridge`.
   */
  typically: Schema.optional(Schema.NullOr(Schema.Boolean)),
  /** See `UBoolVar.expansion` (the interface). Optional, so a reply without it decodes as before. */
  expansion: Schema.optional(
    Schema.suspend((): Schema.Schema<IRExpr> => IRExpr)
  ),
  /** See `MemberPhrase`. Optional: most leaves have none. */
  phrase: Schema.optional(
    Schema.Struct({
      member: Schema.String,
      words: Schema.String,
      list: Schema.optional(Schema.String),
      items: Schema.optional(Schema.Array(Schema.String)),
    })
  ),
}).annotations({ identifier: 'UBoolVar' })

/** We have an IRId even for bool lits b/c it's useful to be able to associate IRExprs with the Lir nodes that they get translated to */
export const TrueE = Schema.Struct({
  $type: Schema.tag('TrueE'),
  id: IRId,
  name: Name,
}).annotations({ identifier: 'TrueE' })
export type TrueE = Schema.Schema.Type<typeof TrueE>

export const FalseE = Schema.Struct({
  $type: Schema.tag('FalseE'),
  id: IRId,
  name: Name,
}).annotations({ identifier: 'FalseE' })
export type FalseE = Schema.Schema.Type<typeof FalseE>

/**
 * Context for inert elements - determines evaluation value.
 * InertAnd → evaluates to True (identity for AND)
 * InertOr → evaluates to False (identity for OR)
 */
export type InertContext = Schema.Schema.Type<typeof InertContext>
export const InertContext = Schema.Union(
  Schema.Literal('InertAnd'),
  Schema.Literal('InertOr')
).annotations({ identifier: 'InertContext' })

/**
 * Inert elements are grammatical scaffolding that evaluate to the identity
 * for their containing boolean operator (True for AND, False for OR).
 */
export const InertE = Schema.Struct({
  $type: Schema.tag('InertE'),
  id: IRId,
  /** The inert text (grammatical scaffolding) */
  text: Schema.String,
  /** Context determines evaluation: InertAnd→True, InertOr→False */
  context: InertContext,
}).annotations({ identifier: 'InertE' })

/***********************************
  Wrapper / Protocol interfaces
************************************/

/** The payload for RenderAsLadder */
export type RenderAsLadderInfo = Schema.Schema.Type<typeof RenderAsLadderInfo>

export const RenderAsLadderInfo = Schema.Struct({
  verDocId: VersionedDocId,
  funDecl: FunDecl,
  /** Whether the other "Simplified" setting would draw the rule differently, when the
   *  server has checked. The editor offers the switch only then. */
  simplifies: Schema.optional(Schema.Boolean),
}).annotations({ identifier: 'RenderAsLadderInfo' })

/*************************
    Decode
**************************/

export function makeVizInfoDecoder() {
  return Schema.decodeUnknownEither(RenderAsLadderInfo)
}

/***********************************
      Implication, classically
************************************/

/** Largest node id anywhere in the tree — so a rewrite can mint ids that cannot collide. */
function maxNodeId(e: IRExpr): number {
  switch (e.$type) {
    case 'And':
    case 'Or':
      return e.args.reduce((m, a) => Math.max(m, maxNodeId(a)), e.id.id)
    case 'Not':
      return Math.max(e.id.id, maxNodeId(e.negand))
    case 'Implies':
      return Math.max(e.id.id, maxNodeId(e.scope), maxNodeId(e.requirement))
    case 'App':
      return e.args.reduce(
        (m, a) => Math.max(m, maxNodeId(a)),
        e.expansion ? Math.max(e.id.id, maxNodeId(e.expansion)) : e.id.id
      )
    case 'UBoolVar':
      return e.expansion ? Math.max(e.id.id, maxNodeId(e.expansion)) : e.id.id
    case 'Consider':
      return e.arms.reduce(
        (m, arm) =>
          Math.max(
            m,
            arm.id.id,
            maxNodeId(arm.body),
            arm.guard.$type === 'Condition' ? maxNodeId(arm.guard.condition) : 0
          ),
        e.id.id
      )
    default:
      return e.id.id
  }
}

/**
 * Rewrite every `Implies` to its classical equivalent, `NOT scope OR requirement`.
 *
 * This is a LOSSY rewrite, and deliberately so — it is the escape hatch for
 * consumers that have no seam of their own and must render or compile something
 * anyway (chiefly the original ladder visualizer, whose LIR predates `Implies`).
 * What it loses is precisely what the seam is for: after this runs, a rule that
 * never reached the case and a rule the case satisfies are the same TRUE, and no
 * downstream picture can tell them apart. If you are drawing, prefer the seam.
 *
 * Node ids are preserved where they can be (the `Or` inherits the `Implies`' id,
 * which is now free); the one synthesized `Not` per implication gets a fresh id
 * minted past the tree's maximum, so nothing collides with a positional key.
 */
export function expandImplies(expr: IRExpr): IRExpr {
  let next = maxNodeId(expr) + 1
  const fresh = (): IRId => ({ id: next++ })
  const go = (e: IRExpr): IRExpr => {
    switch (e.$type) {
      case 'Implies': {
        const not: Not = {
          $type: 'Not',
          id: fresh(),
          negand: go(e.scope),
        }
        const or: Or = {
          $type: 'Or',
          id: e.id,
          args: [not, go(e.requirement)],
        }
        return or
      }
      case 'And':
        return { ...e, args: e.args.map(go) }
      case 'Or':
        return { ...e, args: e.args.map(go) }
      case 'Not':
        return { ...e, negand: go(e.negand) }
      case 'App':
        return e.expansion
          ? { ...e, args: e.args.map(go), expansion: go(e.expansion) }
          : { ...e, args: e.args.map(go) }
      case 'UBoolVar':
        return e.expansion ? { ...e, expansion: go(e.expansion) } : e
      case 'Consider':
        return {
          ...e,
          arms: e.arms.map((arm) => ({
            ...arm,
            guard:
              arm.guard.$type === 'Condition'
                ? { ...arm.guard, condition: go(arm.guard.condition) }
                : arm.guard,
            body: go(arm.body),
          })),
        }
      default:
        return e
    }
  }
  return go(expr)
}

/***********************************
        TYPICALLY bridge
************************************/

/**
 * Soft prior weights for a boolean atom's `TYPICALLY` presumption (question-
 * ordering spec §4 / §6.1): soft (0.9 / 0.1), not hard (1 / 0), so a presumed
 * atom sinks to the end of the ask-order yet is still asked if it would flip the
 * outcome — safer for high-stakes rules.
 */
export const TYPICALLY_TRUE_WEIGHT = 0.9
export const TYPICALLY_FALSE_WEIGHT = 0.1

/** Structural mirror of ladder-core's `Provenance` (kept local so `@repo/viz-expr`
 *  needs no dependency on `@repo/ladder-core`). */
export type TypicallyProvenance = 'given' | 'default'

export interface TypicallyMaps {
  /**
   * Per-atom prior P(atom = TRUE), keyed by `name.unique`. Only atoms whose
   * binder declared a boolean `TYPICALLY` appear; an absent entry means
   * prior-free (0.5 downstream). Feed straight into `compileDecisionQuery`'s
   * `weights` parameter.
   */
  readonly weights: ReadonlyMap<Unique, number>
  /**
   * Per-node provenance keyed by `id.id` (the positional NodeId). Only nodes
   * riding a `TYPICALLY` presumption are recorded, as `default` (render
   * tentative); everything else is implicitly `given` (absent ⇒ given, matching
   * `ViewSpec.provenance`). Feed into the ladder ViewSpec's `provenance` map.
   */
  readonly provenance: ReadonlyMap<number, TypicallyProvenance>
}

/**
 * The single shared extraction (question-ordering spec §8, "build once, two
 * consumers"): ONE walk over the wire IR reads each `UBoolVar.typically` and
 * produces BOTH the question-ordering weights and the tentative-render
 * provenance. Do not re-derive either map elsewhere — that is the duplication
 * the spec forbids.
 *
 * Only boolean binders contribute a weight (a numeric/string `TYPICALLY` is not
 * a probability over a derived comparison, so the Haskell side never sets
 * `typically` for those — this walk simply trusts that field).
 */
export function typicallyBridge(expr: IRExpr): TypicallyMaps {
  const weights = new Map<Unique, number>()
  const provenance = new Map<number, TypicallyProvenance>()
  const go = (e: IRExpr): void => {
    switch (e.$type) {
      case 'UBoolVar': {
        const t = e.typically
        if (t === true || t === false) {
          weights.set(
            e.name.unique,
            t ? TYPICALLY_TRUE_WEIGHT : TYPICALLY_FALSE_WEIGHT
          )
          provenance.set(e.id.id, 'default')
        }
        return
      }
      case 'Not':
        go(e.negand)
        return
      // The seam is not a barrier: an atom's prior is a fact about the atom, and a
      // rule's atoms live on BOTH sides of the implication.
      case 'Implies':
        go(e.scope)
        go(e.requirement)
        return
      case 'And':
      case 'Or':
        e.args.forEach(go)
        return
      case 'Consider':
        considerChildren(e).forEach(go)
        return
      // App / TrueE / FalseE / InertE carry no atom prior; App is an opaque
      // leaf atom (its args are not decision-query variables).
      // Nor does this walk enter a call's `expansion`: the query's variables are the
      // atoms of the tree as drawn with calls as leaves, and an expansion's atoms are
      // not among them. A consumer that draws expansions takes its priors from
      // ladder-core's `fromVizFunDecl(…, { calls: 'expand' })`, which does read them.
      default:
        return
    }
  }
  go(expr)
  return { weights, provenance }
}

/***********************************
        Examples of usage
************************************/

// Example of how to use Effect to decode an unknown input

// const decode = Schema.decodeUnknownEither(IRExpr)

/** Example of an unknown input */
// const egAtomicPropWalks = {
//   $type: 'UBoolVar',
//   value: 'True',
//   id: { id: 1 },
//   name: { label: 'walks', unique: 2 }
// }

// const result = decode(egAtomicPropWalks)
// console.log(result)

/*************************
    Utils
**************************/

/** See https://effect.website/docs/schema/pretty/ */
export function getLadderIRPrettyPrinter() {
  return Pretty.make(RenderAsLadderInfo)
}

/** Get a JSON Schema version of the RenderAsLadderInfo */
export function exportRenderAsLadderInfoToJSONSchema() {
  return JSON.stringify(JSONSchema.make(RenderAsLadderInfo))
}
// console.log(exportRenderAsLadderInfoToJSONSchema())
