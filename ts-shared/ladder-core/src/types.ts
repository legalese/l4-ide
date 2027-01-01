/**
 * ladder-core types — the ladder tree the editor draws: a mirror of @repo/viz-expr's
 * IRExpr with labels, CONSIDER lanes and call groups (`viz-adapter.ts` builds it).
 */

/* ----------------------------------------------------------------- input IR */

export type NodeId = number;

/**
 * Semantic identity of a proposition, mirror of viz-expr's `Unique`.
 *
 * Distinct from `NodeId`, and the distinction is load-bearing: `NodeId` is POSITIONAL
 * (every drawn box has its own), while `Unique` is SEMANTIC — two `UBoolVar` leaves that
 * refer to the same proposition share a `Unique` but not a `NodeId`. The IDE's evaluator
 * keys its `Assignment` by `Unique`, so a binding on one occurrence must fan out to every
 * `NodeId` that shares the `Unique` (see `DecodedViz.nodesByUnique`). Get this backwards
 * and one diagram shows the same atom with two different values.
 */
export type Unique = number;

/** Mirror of viz-expr's UBoolValue. */
export type UBoolValue = "TrueV" | "FalseV" | "UnknownV";

/**
 * Provenance of a leaf's value — orthogonal to the T/F/U value AND to
 * the render State. `given` = user-/data-supplied (grounded); `default` = riding a
 * TYPICALLY presumption the user hasn't confirmed (rebuttable, tentative). Models
 * the `Left`/`Right` of `Either (Maybe Bool) (Maybe Bool)`: Left (a default) ⇒
 * `default`, Right (user-given) ⇒ `given`. Absent ⇒ `given`. Only meaningful on
 * leaves (a group's value derives; it is never "presumed").
 */
export type Provenance = "given" | "default";

/** Mirror of viz-expr's `MemberPhrase`. */
export interface MemberPhrase {
  readonly member: string;
  readonly words: string;
  readonly list?: string;
  readonly items?: readonly string[];
}

/** Operative atom — carries current; renders as a BOX. */
export interface Leaf {
  readonly $type: "UBoolVar" | "App" | "TrueE" | "FalseE";
  readonly id: NodeId;
  readonly label: string;
  readonly atomId?: string;
  /**
   * Semantic identity. Set for `UBoolVar` only — the leaves the IDE evaluator
   * addresses by `Unique`. `App` is eval-addressed by `atomId` (via `evalApp`), and
   * `TrueE`/`FalseE` are constants, so neither carries one. The invariant is
   * `leaf.unique !== undefined ⟺ leaf ∈ DecodedViz.nodesByUnique`, which lets a caller
   * read identity off the drawn tree without a side table.
   */
  readonly unique?: Unique;
  /**
   * Whether this atom can be unfolded to its definition (the IDE's `+` button, gated on
   * `inlineExprs`). From the wire `UBoolVar.canInline`; absent on every other leaf kind.
   */
  readonly canInline?: boolean;
  /**
   * A call of the prelude's `elem`, said in words: the member, `is one of`, and the list as
   * written, or its items. A NOTE for the drawing alone: the leaf's label, atom, value and
   * answers are the call's own. From the wire `UBoolVar.phrase`; absent on every other leaf.
   */
  readonly phrase?: MemberPhrase;
  /**
   * A CASE CHIP: the first box of a CONSIDER lane, the proposition "the scrutinee is this
   * case" (`Or.consider`). The reader PICKS a chip rather than answering it: picking one
   * makes the others false, because exactly one case holds. A chip with no `unique` (a case
   * the CONSIDER has no branch for) cannot be picked.
   */
  readonly chip?: true;
  /**
   * A chip's case, in parts, for a renderer that draws them apart: the pattern or keyword as
   * written (`JUST c`, `OTHERWISE`), the names the pattern binds (`c`), and for OTHERWISE the
   * cases it stands for. Set on every chip; `label` keeps the whole case in one string.
   */
  readonly chipCase?: ChipCase;
}

/** The parts of a chip's case (`Leaf.chipCase`). */
export interface ChipCase {
  readonly pattern: string;
  readonly binds: readonly string[];
  readonly covers: readonly string[];
}

/**
 * Inert (grammatical scaffolding) — the identity of its context (TRUE under AND,
 * FALSE under OR), so it carries NO current and renders UNBOXED.
 * This is the one primitive behind PrePost headings, "any of the following",
 * "… or …" connectives, and inert-style verbatim prose. Position decides render:
 * leading inert in an OR -> heading above the stack; inert in a series -> rides
 * the wire (and a leading one lands to the left of the stack for free).
 */
export interface Inert {
  readonly $type: "InertE";
  readonly id: NodeId;
  readonly text: string;
  readonly context: "InertAnd" | "InertOr";
}

/**
 * OPTIONAL human name for a subtree. Today the wire IR has NO such field on And/Or;
 * absent => the core synthesizes a label. When present (e.g. fed from the L4
 * DECIDE/Where name a subtree was inlined from, via a NamedExpr wrapper), folding
 * shows something legible like "there is a deception".
 */
export interface And {
  readonly $type: "And";
  readonly id: NodeId;
  readonly args: readonly IRExpr[];
  readonly label?: string;
  /**
   * This group is a CALL drawn expanded in place (a "call panel"): its one arg is the called
   * rule's body with the call's actual arguments substituted, and `label` is the call's wire
   * label prefix-normalised by `callLabel` (`is creditworthy a`), not the call as the drafter
   * wrote it. Its `id` is the call leaf's own id, so folding it shows the
   * call as the one box it was. Only the adapter's expand mode sets it
   * (`fromVizFunDecl(…, { calls: "expand" })` or `fromVizExpr(…, { calls: "expand" })`);
   * absent everywhere else, which is every tree that existed before it.
   *
   * A value on a call panel (a `valuation` entry under its id) answers the call as a whole;
   * the editor gives one only while the panel is FOLDED, so an open panel is worth what is
   * drawn inside it.
   */
  readonly call?: boolean;
  /**
   * One lane of a CONSIDER (`Or.consider`): `args[0]` is what selects the lane (a case chip,
   * a condition, or the inert ELSE / OTHERWISE keyword of an IF or BRANCH chain) and the
   * rest is the lane's result. `"missing"` marks a case the CONSIDER has no branch for: its
   * result is a FALSE box saying evaluation would stop there.
   */
  readonly lane?: "arm" | "missing";
}

/** What makes an `Or` a CONSIDER (`Or.consider`). */
export interface ConsiderInfo {
  /** `"pattern"`: a CONSIDER whose lanes start with case chips. `"condition"`: an IF or
   *  BRANCH chain whose lanes start with their conditions, the first that holds winning. */
  readonly kind: "pattern" | "condition";
  /** What is looked at, as written; empty for a condition chain. */
  readonly scrutinee: string;
}

export interface Or {
  readonly $type: "Or";
  readonly id: NodeId;
  readonly args: readonly IRExpr[];
  readonly label?: string;
  /**
   * This OR is a CONSIDER drawn as a switch: a leading inert heading, then one `And` per arm
   * with `lane` set. It is NOT an ordinary OR: its lanes exclude each other, the first that
   * is taken decides, and its value follows `considerOutcome` rather than the OR of the lanes.
   */
  readonly consider?: ConsiderInfo;
}

export interface Not {
  readonly $type: "Not";
  readonly id: NodeId;
  readonly negand: IRExpr;
}

/**
 * Material implication — the SEAM between scope and requirement.
 *
 * `P IMPLIES Q` is NOT sugar for `NOT P OR Q`. That expansion is truth-functionally
 * perfect and SHAPE-DESTROYING: a statute has a SCOPE ("does this bite me?") and a
 * REQUIREMENT ("then what must I do?"), those are the first two questions a lawyer
 * asks, and a disjunction of escape routes answers neither. Drawing it that way is
 * the very sin `logic-not-flowcharts.md` convicts flowcharts of, so the ladder gets
 * a real node.
 *
 * Renders as ONE PATH — `[scope] ══MUST══▶ [requirement]` — with **two sinks**:
 * the requirement's verdict throws a CHANGEOVER, lighting a green coil (complies) or
 * a red one (in breach). Vacuity needs no ink at all: if the scope does not conduct,
 * no current leaves it and NEITHER lamp lights. That is N/A, and the reader can see
 * exactly where it stopped.
 *
 * SCOPE (v1): top-level only. A rule *is* an implication; nesting one inside an
 * And/Or is legal but the two-sink form has nowhere to put its lamps, so a nested
 * `Implies` falls back to the `¬P ∨ Q` expansion (see `expandImplies`).
 */
export interface Implies {
  readonly $type: "Implies";
  readonly id: NodeId;
  readonly scope: IRExpr;
  readonly requirement: IRExpr;
  /**
   * The connective AS THE DRAFTER WROTE IT, for the same reason the ladder shows
   * prose verbatim. From real L4 this is `'IMPLIES'` or `'=>'`, the two ways
   * the language spells the constitutive conditional; the picture does not get to
   * invent a register the source did not use. Absent ⇒ the renderer's own '⇒'.
   *
   * Deliberately NOT `'MUST'`: there is no constitutive MUST in L4. MUST is the
   * regulative deontic keyword (`PARTY p MUST …`), whose consequent is a whole
   * transition system rather than a coil — a different diagram entirely.
   */
  readonly seam?: string;
  readonly label?: string;
}

export type IRExpr = Leaf | Inert | And | Or | Not | Implies;

export interface FunDecl {
  readonly id: NodeId;
  readonly name: string;
  readonly params: readonly string[];
  readonly body: IRExpr;
}
