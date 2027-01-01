# Section Lexical Scoping Specification

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: that commit's code and fixtures, and runs of an `l4` built from it.
`main` (run: release 1.7.126) has sections, full names such as `employment.bonus`, and the refusal `check/ambiguous-identifier`.
It lacks B1, B4 and B6: a bare name with two definitions of one type is refused wherever it is read, in its own section too.

A statute says "in this Part, _bonus_ means …", and another Part gives the word another meaning.
So sections may define the same name, and a rule reads the nearest definition.

```l4
bonus MEANS 10

§ employment
bonus MEANS 20

§§ `full time`
pay MEANS 5000 PLUS bonus     -- 5020

§ contractor
fee MEANS 100 PLUS bonus      -- 110
cap MEANS employment.bonus    -- 20
```

### The rules

Fixtures are under `jl4/examples/`; those named by one word are `ok/section-scoping-<word>.l4`.

- B1. A bare name, or an operator, means the definition in its own section, else in the nearest enclosing one, else above the first heading; it may stand below the use (`descendant-rebind`, `forward-ref`).
  This goes type by type (B5).
- B2. If none of these has the type that the use needs, every definition in the file counts: in a sibling or its child, or inside this section.
  One is taken, in silence (`sibling-unique`): with a text `x` at the top, `x PLUS 1` reads a number `x` from any section.
  Two of one type are refused where the name is read (`not-ok/tc/section-scoping-sibling-flat-fallback.l4`): `check/ambiguous-identifier`, or `check/ambiguous-type` for a type.
- B3. Two definitions of one type in one section are refused where the name is read, also by the full name.
  Two headings of one name in the same place are one section.
- B4. The message lists each candidate by its full name (`one.i2.x`).
  A full name begins at an outermost heading: inside `one`, `i2.x` is `check/unknown-identifier`.
  A type has one too (`employment.Post`), which `main` does not know.
- B5. "Nearest" compares only definitions of one type.
  One of another type, in any section, stays a candidate, and the use decides; if it cannot, the name is refused, even in its own section.
  Where `x` is 1 in a section and `"s"` in one inside it, there `x PLUS 1` is 2, and `y MEANS x` is refused unless `y` has a `GIVETH`.
  The standard library needs this for its comparisons.
  A definition below the use, with no `GIVETH`, has no type yet: the nearest one then wins whatever its type.
- B6. A name given inside a rule wins over every definition, in any section or file (`param-not-shadowed`): its inputs, those of a `GIVEN … YIELD`, and the names of a `WHERE`, `LET` or `WHEN`.
  Of two such names, the nearest should win.
  It wins whatever its type: with `x MEANS 2`, `GIVEN x IS A STRING` and `f x MEANS x PLUS 1`, `f "a"` is 3 on `main` and refused here; whether that should stay is open (legalese/l4-ide#1567).
  Only the label after `'s` is spared: with an input `amount`, `amount's amount` reads the field (`projection-label`).
- B7. A definition from another file is neither near nor far.
  If this file, or a second import, defines the name with the same type, the bare name is refused, even in the section that defines it (`not-ok/tc/section-scoping-import-collision.l4`), on `main` too.
  The full name works (`import-qualified`); above the first heading there is none.
- B8. Types are found by B1 and B2.
  What builds or opens a value is not: a record's name in `T WITH …`, the alternatives of an `IS ONE OF`, and fields.
  If two sections each declare `Red`, a bare `Red` is refused in both, unless its type is known (`GIVETH A Shade`).
  The way out is the full name: `a.Red`, `a.R WITH …`, `a.r's amount`.
  `main` lacks the first two, and our message names no section.

### Who decided, and what it needs

The record names Meng as author "with analysis from Claude" (March 2026); its "Decision" marks do not say whose.
"The nearest" in B6 was decided by Claude 2026-12-29, pending Meng's review.
Full names across files follow Meng's ruling of 2026-09-05 (`specs/todo/MODULE-BOUNDARY-SPEC.md` §4).
To rank B8's names is a proposal (`specs/todo/SECTION-RANKING-SPEC.md`).
It needs nothing that `main` lacks.

### What it touches: questions to ask

- Checker: does moving a section change an answer? In ours it can.
- `l4 batch` prints the module and checks it again: does each name still mean the same?

When `main` has a `GIVEN` under a heading, its names follow the same rules (`section-given-*.l4`).

### Known faults

- In a `WHERE` or `LET`, a definition does not find its neighbour (legalese/l4-ide#1585).
  It reads the input of that name, in silence: with `n MEANS m TIMES 10` and `g MEANS n PLUS 1` under `f n m MEANS g`, `f 1 2` is 2 and should be 21.
  If the same section or an import defines the name, it is refused.
- Elsewhere in a rule two inner names of one type are refused; under a heading, a `WHERE` or `LET` name wins over an input (a comment on legalese/l4-ide#1567).
- The label after `'s` is refused if a definition of that name stands below the rule, on `main` too (legalese/l4-ide#1569).
- `Money`, declared as another name for `NUMBER`, counts as another type, and so does each rule with a `GIVEN a IS A TYPE`: the nearest does not win, and the name is refused (legalese/l4-ide#1589).
- The order in the file can decide, where a definition has no `GIVETH` (§12; a comment on legalese/l4-ide#1568).
- A misspelt name can take long to report (legalese/l4-ide#1401).
- If two sections declare one type name, every row of `l4 batch` fails (legalese/l4-ide#1499, its row smucclaw/l4-ide#1037).

### Tests to take

Self-contained: `ok/section-lexical-scoping.l4`, `forward-ref`, `param-not-shadowed`, `sibling-later`, `fun-rebind-below`.
Right on `main` already: `projection-label`, `sibling-unique`, `fun-overload-below-untyped`, `typectx-rebind-order`, `import-qualified`, `ok/cross-section-ref.l4`, and the two under `not-ok/tc/` named above.

With a `GIVEN` under a heading, which `main` lacks: `descendant-rebind`, `sibling-many-conditions`, `not-ok/tc/section-scoping-ambiguous.l4`, `not-ok/tc/section-scoping-sibling-type-mismatch.l4`.

---

From here on: the design record. Where it differs from _What is built_, the first section is right.
In sections 1 to 10, "current" and "today" mean March 2026, before the change; that is still what `main` does.
Their longer examples do not parse on either build, because of lines like `DECIDE y IS A NUMBER`.
Line numbers in the source are those of the day each part was written.

> **Status: DONE** — verified 2026-07 against `origin/unstable`. Implemented and merged
> via PR [smucclaw/l4-ide#50](https://github.com/smucclaw/l4-ide/pull/50) (commits
> `29ace1c8`, `a6ac3e7a`), CI green (Haskell Build & Test: SUCCESS). `resolveTerm'` /
> `resolveType` (`jl4-core/src/L4/TypeCheck/Types.hs`) implement lexical section-proximity
> resolution as specified in §3 (but only among definitions of one type, see §3.3.4 step 4), and the §12 hardening fixes are present
> verbatim with matching regression tests (`jl4/examples/ok/section-scoping-
param-not-shadowed.l4`, `section-scoping-forward-ref.l4`,
> `jl4/examples/not-ok/tc/section-scoping-import-collision.l4`). Resolves
> [smucclaw/l4-ide#85](https://github.com/smucclaw/l4-ide/issues/85).
>
> **Amended 2026-08-03**: §12 carried **three** fixes (A/B/C) when this header was
> written and now carries **four** — FIX A′ was added for
> [smucclaw/l4-ide#930](https://github.com/smucclaw/l4-ide/issues/930), with regression
> test `jl4/examples/ok/section-scoping-projection-label.l4`. The count is corrected here
> rather than left to drift, because a header that says "all three" is how a reader
> concludes a fourth is not real.
>
> **Amended 2026-09-04**: §12 now carries **five** fixes — FIX D closes the descendant /
> later-sibling rebinding defect (a parent's own reference to `x` reported ambiguous because
> a section below it rebound `x`), with regression tests
> `jl4/examples/ok/section-scoping-descendant-rebind.l4`,
> `jl4/examples/ok/section-scoping-sibling-later.l4`,
> `jl4/examples/ok/section-scoping-fun-rebind-below.l4`,
> `jl4/examples/ok/section-scoping-typectx-rebind-order.l4` and
> `jl4/examples/ok/section-scoping-fun-overload-below-untyped.l4`. In the same change §3.3.4 was
> corrected: it said a sibling's binding _must_ be qualified, which the implementation has
> never required — see the dated note there for the rule as shipped — and §10's table row was
> brought into line with it. Ambiguity diagnostics now list each candidate under its
> section-qualified spelling (`a.b.x`), so the reader can see why the candidates are co-equal
> and which spelling disambiguates.
>
> **Amended 2026-09-05**: FIX C's **Residual** is partly discharged — an imported binding's
> section path now crosses the import boundary, so a candidate defined in another module is
> listed under that module's own sections (`Math.Constants.EULER`) instead of bare. FIX C's
> ranking rule is unchanged; only the naming is new. §8 gains open question 6. Both point at
> `specs/todo/MODULE-BOUNDARY-SPEC.md`, which owns the module-boundary question from here on.

**Status:** Implemented (2026-07, PR #50)
**Author:** Meng Wong, with analysis from Claude
**Date:** 2026-03-02
**Branch:** `tier1/section-lexical-scoping` (merged)

---

## 1. Motivation

### 1.1 The Legal Parallel

Legislation routinely uses the phrase "for purposes of this subsection" to define terms
whose scope is limited to the enclosing subsection. Within that subsection, the defined
term is used without qualification -- nobody writes "this subsection's X" every time
they refer to X. Qualification is only needed when referring to a term defined in a
_different_ section.

This convention is the legal equivalent of **lexical scoping** in programming languages.
A variable defined in a block is directly accessible within that block; outer definitions
of the same name are shadowed; cross-scope access requires explicit qualification.

### 1.2 The Problem

Currently, L4's section system generates qualified names for all definitions inside
sections. When the same `RawName` is defined in two different sections, _any_ unqualified
reference to that name -- even from within the same section -- triggers an
`AmbiguousTermError` or `AmbiguousTypeError`. The compiler reports "multiple definitions,
cannot choose" and requires full qualification everywhere.

**Example of current behavior:**

```l4
§ employment
ASSUME `base salary` IS A NUMBER

§ consulting
ASSUME `base salary` IS A NUMBER

DECIDE `total compensation` IS A NUMBER
DECIDE `total compensation` MEANS `base salary` * 1.1
-- ERROR: AmbiguousTermError for `base salary`
-- compiler sees both employment.`base salary` and consulting.`base salary`
-- even though we are inside § consulting
```

The user must write `consulting.`base salary`` to disambiguate, which is redundant and
unnatural since the reference is within the defining section.

### 1.3 The Goal

Unqualified name references should resolve to the **nearest enclosing section's binding
first**, only requiring qualification when accessing names from other sections. This
matches both legal convention and programmer expectations from lexical scoping.

**Desired behavior for the example above:**

```l4
§ consulting
ASSUME `base salary` IS A NUMBER

DECIDE `total compensation` IS A NUMBER
DECIDE `total compensation` MEANS `base salary` * 1.1
-- OK: resolves to consulting.`base salary` (same section, no ambiguity)
```

---

## 2. Current Implementation

### 2.1 How Sections Work Today

The type checker processes sections in a three-phase pipeline:

1. **Phase 1 (Type declarations):** `scanTyDeclSection` scans DECLARE and ASSUME type-level
   declarations. Notably, this phase does NOT call `pushSection` -- it does not track the
   section stack at all.

2. **Phase 2 (Function signatures):** `scanFunSigSection` scans DECIDE and term-level ASSUME
   signatures. This phase DOES call `pushSection` to track the section stack, and calls
   `withQualified` to register both unqualified and qualified name variants.

3. **Phase 3 (Inference):** `inferSection` infers the body of each declaration. It does NOT
   call `pushSection` either.

### 2.2 How Names Are Registered

The function `withQualified` (TypeCheck.hs, line 2045) is responsible for generating
qualified name variants. Given a definition `foo` inside `§ a AKA x`:

```haskell
withQualified :: [Resolved] -> CheckEntity -> Check CheckInfo
withQualified rs ce = do
  sects <- asks (.sectionStack)
  -- generates: ["foo", "a.foo", "x.foo"]
  -- all share the same Unique, pointing to the same entity
```

All variants are added to the flat `Environment` map (`Map RawName [Unique]`). For nested
sections `§ a` > `§§ b`, it generates the Cartesian product of all section name variants.

### 2.3 How Name Resolution Works

When the type checker encounters an unqualified name reference, it calls
`lookupRawNameInEnvironment` which looks up the `RawName` in the flat `Environment` map.
If multiple `Unique`s are found (because the same `RawName` is defined in multiple
sections), it feeds them all into `resolveTerm'` (or `resolveType`), which attempts
type-directed disambiguation via `choose`. If type information cannot distinguish
the candidates, an `AmbiguousTermError` is raised.

**The core issue:** The `Environment` is a flat map with no notion of "current section."
All names from all sections are equally visible, with no preference for the local binding.

### 2.4 How Qualified Name Resolution Works

Qualified names (e.g., `a.foo`) are resolved in the `Proj` case of `inferExpr`. The
expression `a's foo` is parsed as `Proj ann (Var _ a) foo`. The function
`extractProjNameChain` converts this to a `QualifiedName` which is then looked up in the
environment. This path works correctly and is unaffected by this proposal.

---

## 3. Proposed Behavior

### 3.1 Name Resolution Priority

When resolving an unqualified name `x`, the type checker should prefer candidates in
the following priority order:

1. **Same section:** Definitions in the current section (innermost enclosing `§`)
2. **Parent sections:** Definitions in enclosing parent sections, from innermost to outermost
3. **Top level:** Definitions at the module top level (outside any `§`)
4. **Ambiguity error:** If multiple candidates remain at the same priority level after
   filtering, report ambiguity as before

(The build adds a step between 3 and 4: if none of the three has the name, every definition in the file counts, see B2. And the order holds among definitions of one type only, see B5.)

This is standard lexical scoping with shadowing.

### 3.2 Fully Qualified Access Unchanged

Fully qualified names (`a.foo`, `a.b.foo`) bypass this priority system entirely.
They resolve directly via `QualifiedName` lookup and continue to work exactly as today.

### 3.3 Examples

#### 3.3.1 Basic Shadowing

```l4
§ a
ASSUME x IS A BOOLEAN

§ b
ASSUME x IS A NUMBER

DECIDE y IS A NUMBER
DECIDE y MEANS x + 1
-- Resolves: x -> b's x (NUMBER) -- same section preferred
```

#### 3.3.2 Nested Section Access to Parent

```l4
§ a
ASSUME x IS A BOOLEAN

§§ aa
ASSUME y IS A BOOLEAN
DECIDE z IS A BOOLEAN
DECIDE z MEANS x AND y
-- Resolves: x -> a's x (inherited from parent section)
-- Resolves: y -> aa's y (same section)
```

#### 3.3.3 Nested Section Shadowing

```l4
§ a
ASSUME x IS A BOOLEAN

§§ aa
ASSUME x IS A NUMBER
DECIDE y IS A NUMBER
DECIDE y MEANS x + 1
-- Resolves: x -> aa's x (NUMBER) -- inner shadows outer
-- To access outer: a.x
```

#### 3.3.4 Cross-Section Access: Qualification Is Sufficient, and Required Only When the Fallback Is Ambiguous

```l4
§ a
ASSUME x IS A BOOLEAN

§ b
DECIDE y IS A BOOLEAN
DECIDE y MEANS a.x
-- a.x always works (§3.2). Plain x ALSO resolves here: § b has no x of its
-- own and no ancestor with one, so resolution falls back to the flat scope,
-- where a's x is the only candidate.
```

> **Corrected 2026-09-04.** This example originally read "Must qualify: `a.x` (§ a is not a
> parent of § b, it is a sibling)". That overstated the rule: the implementation (PR #50 and
> every version since) has never required qualification for a name defined in only one other
> section, and this correction changes no behaviour — only the text was wrong. The rule as
> shipped (`resolveTermFilteredIn` / `selectByProximity`, `jl4-core/src/L4/TypeCheck/Types.hs`):
>
> 1. **Ancestry first.** Current-module candidates on the reference's own ancestry (same
>    section, then each enclosing section, then top level) are ranked by proximity and only
>    the nearest survive (§3.1, §5.1–§5.3).
> 2. **Flat fallback.** If _no_ current-module candidate lies on the ancestry, every
>    current-module candidate stays viable — siblings, cousins and descendants alike — which is
>    the pre-lexical-scoping behaviour preserved verbatim. A single survivor resolves; several
>    go to type-directed resolution, and if that cannot choose the reference is reported as
>    ambiguous _at the reference_, each candidate listed under its section-qualified spelling
>    (`a.x`, `b.x`).
> 3. **Imports** are never ranked or eliminated by proximity (§5.5, FIX C).
> 4. **Per declared type.** Steps 1–2 run within each group of candidates that share a
>    declared type (`selectByProximityPerType`; another name for a type counts as another
>    type, see _Known faults_): a same-typed nearer binding shadows a farther
>    one, while differently-typed bindings in other sections remain visible as overloads to
>    type-directed resolution. This is a deliberate departure from §5.3 as written, required by
>    the standard library, whose comparison operators are overloaded per type across sibling
>    subsections. The one exception is a candidate whose type is not yet known — a definition
>    further down the file than the reference — which never out-competes an ancestor whose
>    own branch type-checks (FIX D, §12).
>
> So qualification is always _sufficient_ (§3.2) and is _required_ only when step 2 leaves
> more than one same-typed candidate: two sibling sections both defining `x`, referenced from
> somewhere that has neither on its ancestry (§3.3.6, §5.1; regression test
> `jl4/examples/not-ok/tc/section-scoping-sibling-flat-fallback.l4`). The unique-sibling case
> of this example is pinned by `jl4/examples/ok/section-scoping-sibling-unique.l4`.

#### 3.3.5 AKA Aliases Follow Section Membership

```l4
§ a AKA alpha
ASSUME x IS A BOOLEAN

§ b AKA beta
ASSUME x IS A NUMBER

DECIDE y IS A NUMBER
DECIDE y MEANS x + 1
-- Resolves: x -> b's x (same section, NUMBER)
-- Also accessible as: b.x, beta.x, a.x, alpha.x
```

#### 3.3.6 Ambiguity Within Same Section (Error, Unchanged)

```l4
§ a
§§ b
ASSUME x IS A BOOLEAN
§§ c
ASSUME x IS A NUMBER

-- If reference to x appears directly inside § a (not inside §§ b or §§ c):
-- BOTH b.x and c.x are children of § a at the same depth
-- This remains an ambiguity error (must qualify as b.x or c.x)
```

(As built: refused only where the use does not settle the type, or the types are not known yet. `x + 1` directly inside § a takes c's x if both definitions have a `GIVETH` or stand above it, see B5. And the full names are `a.b.x` and `a.c.x`; `b.x` is not found, see B4.)

---

## 4. Implementation Approach

(As designed. The build is nearer to Option B below: the environment is unchanged, and a map beside it, `sectionPaths` in `CheckState`, holds the section path of each definition. The other statements of this section about what "does" and "does not" push a section are of March 2026.)

### 4.1 Core Idea: Annotate Environment Entries with Section Depth

The simplest approach that requires minimal structural change: annotate each `Unique` in
the `Environment` with its section path (the `sectionStack` at the time of registration).
Then, at resolution time, compare the current `sectionStack` against each candidate's
section path to compute a priority score.

### 4.2 Detailed Changes

#### 4.2.1 Extend `Environment` Type (TypeCheck/Types.hs)

**Option A -- Annotated Environment (recommended):**

Add section path information to the environment entries:

```haskell
-- Current:
type Environment = Map RawName [Unique]

-- Proposed:
type Environment = Map RawName [EnvironmentEntry]

data EnvironmentEntry = MkEnvironmentEntry
  { unique      :: !Unique
  , sectionPath :: ![NonEmpty Text]
    -- ^ The sectionStack at the point this name was registered.
    --   Empty list means top-level (no enclosing section).
  }
```

**Option B -- Resolve-time filtering (simpler, less invasive):**

Keep the `Environment` type unchanged. Instead, modify `resolveTerm'` and `resolveType`
to filter/rank candidates using the `sectionStack` from `CheckEnv`. This requires
looking up each candidate's defining section from `EntityInfo` or from a side map.

**Recommendation:** Option A is cleaner because it co-locates the information where it is
needed, but Option B can be implemented as a first step with zero type changes.

#### 4.2.2 Record Section Path at Registration Time

In `withQualified` (TypeCheck.hs, ~line 2045), the `sectionStack` is already available
via `asks (.sectionStack)`. Currently this information is used only to generate qualified
name variants. We additionally need to store it alongside the `Unique` in the environment.

If using Option A, modify `extendEnv` (TypeCheck/Types.hs, ~line 835) to accept and store
the section path.

If using Option B, introduce a new map field in `CheckEnv`:

```haskell
data CheckEnv = MkCheckEnv
  { ...
  , sectionPathOf :: !(Map Unique [NonEmpty Text])
    -- ^ Section path at which each Unique was defined
  }
```

Populate this in `withQualified`.

#### 4.2.3 Prefer Local Bindings at Resolution Time

Modify `resolveTerm'` (TypeCheck.hs, ~line 553) and `resolveType` (~line 888) to rank
candidates before choosing. The ranking function:

```haskell
-- | Compute how "close" a candidate's section path is to the current section.
-- Returns Nothing if the candidate is not in the current section's ancestry.
-- Returns Just 0 for same section, Just 1 for parent, Just 2 for grandparent, etc.
sectionProximity :: [NonEmpty Text] -> [NonEmpty Text] -> Maybe Int
sectionProximity currentPath candidatePath
  | candidatePath `isPrefixOf` currentPath = Just (length currentPath - length candidatePath)
  | otherwise = Nothing
```

The resolution logic becomes:

```haskell
resolveTerm' p n = do
  options <- lookupRawNameInEnvironment (rawName n)
  currentSections <- asks (.sectionStack)
  let candidates = mapMaybe (proc currentSections) options
  case candidates of
    [] -> outOfScope ...
    _  -> do
      -- Group by proximity, prefer closest
      let grouped = groupAndSortByProximity candidates
      case grouped of
        [(_, [single])] -> single          -- unique closest match
        ((_, closest):_)
          | length closest == 1 -> head closest  -- single closest
          | otherwise -> choose closest <|> ambiguousTerm ...
        _ -> ... -- shouldn't happen
```

#### 4.2.4 Propagate Section Stack to All Three Phases

Currently, only `scanFunSigSection` calls `pushSection`. For consistency, both
`scanTyDeclSection` and `inferSection` should also push the section stack. This
ensures that:

- Type declarations (DECLARE) inside sections get correct section paths
- Expression inference knows the current section for resolution priority

**Files to modify:**

- `scanTyDeclSection` (~line 2138): Add `pushSection` call, mirroring `scanFunSigSection`
- `inferSection` (~line 437): Add `pushSection` call

This is also arguably a latent bug fix: currently, DECLARE names inside sections do not
receive qualified name variants because `scanTyDeclSection` skips `pushSection`.

### 4.3 File Summary

| File                                 | Changes                                                                                                                                                                     |
| ------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `jl4-core/src/L4/TypeCheck/Types.hs` | Add section path to `Environment` or `CheckEnv`                                                                                                                             |
| `jl4-core/src/L4/TypeCheck.hs`       | Modify `resolveTerm'`, `resolveType` to prefer local; add `pushSection` to `scanTyDeclSection` and `inferSection`; modify `withQualified`/`extendEnv` to store section path |

---

## 5. Edge Cases and Design Decisions

### 5.1 Sibling Sections at Same Depth

```l4
§ a
  §§ b
  ASSUME x IS A BOOLEAN
  §§ c
  ASSUME x IS A NUMBER

-- Reference to x from directly inside § a (not inside §§ b or §§ c):
-- Both are children at depth 1 relative to § a
-- Neither is "closer" than the other
-- Result: AmbiguousTermError (same as today, but only after filtering out non-ancestors)
```

(As built: only where the use does not settle the type, as at §3.3.6.)

**Decision:** Sibling sections do not shadow each other. Ambiguity among candidates at the
same depth is an error, as it is today.

### 5.2 Top-Level Definitions vs Section Definitions

```l4
ASSUME x IS A BOOLEAN    -- top-level

§ a
ASSUME x IS A NUMBER     -- inside section

DECIDE y IS A NUMBER
DECIDE y MEANS x + 1
-- Inside § a: resolves to a's x (NUMBER, closer)
-- Outside § a: resolves to top-level x (BOOLEAN, the only candidate in scope)
```

**Decision:** Top-level definitions have the lowest priority (section path = `[]`), so
any section-level definition shadows them within that section.
(As built: any section-level definition of the same type, see B5.)

### 5.3 Type-Directed Resolution Interaction

Currently, type-directed resolution via `choose` can disambiguate between candidates with
different types. The section proximity filter should be applied **before** type-directed
resolution, as a first pass. Rationale: section scoping is a lexical property that should
take precedence over type inference. If two candidates are at the same proximity, then
type-directed resolution can still disambiguate among them.

**Decision:** Section proximity filtering happens first; type-directed disambiguation is
the fallback within the same proximity level.
(As designed; the build compares nearness only among definitions of one type, see B5 and §3.3.4 step 4.)

### 5.4 AKA Aliases

AKA aliases on sections create additional qualified name paths but do not change the
section hierarchy. A definition inside `§ a AKA alpha` has section path `[a :| [alpha]]`.
The proximity computation uses the section path structure, not the individual alias names,
so AKA does not create ambiguity.

The `withQualified` function already generates all qualified name variants (using the
Cartesian product of section name aliases). This is unaffected. The change is only to
the unqualified resolution path.

### 5.5 Imports and Cross-Module Sections

Imported names come from other modules and have their own section paths (relative to
their defining module). For cross-module resolution:

**Decision:** Imported names are treated as having an "external" section path that never
matches the current module's section ancestry. They can only be accessed via their
qualified names or via unqualified names that happen to be unique, or that the types settle (B7). This preserves the
current behavior for imports.

### 5.6 Forward References

L4 currently allows forward references within a module (the three-phase pipeline scans
all declarations before inferring bodies). Lexical scoping does not change this: the
proximity filter is based on the section structure, not the textual order of declarations
within a section.

### 5.7 Recursive Definitions

A function can reference itself by its unqualified name. Since it is defined in the same
section as where it is used, it will always be the closest candidate. No change needed.

---

## 6. Backward Compatibility

### 6.1 What Could Break

Existing code that relies on the current flat scoping could theoretically break if:

1. A program has the same name defined in two sections, AND
2. A reference to that name appears inside one of those sections, AND
3. The reference currently resolves successfully via type-directed disambiguation to the
   _other_ section's binding (not the local one)

This scenario is extremely unlikely in practice. It would mean the programmer intentionally
uses a foreign section's binding via type inference while ignoring the identically-named
local binding. If this ever occurs, it would be confusing code that arguably should be
rewritten with explicit qualification.

### 6.2 What Will Not Break

- **Fully qualified references:** All `a.b.x` style references are unaffected.
- **Unambiguous unqualified references:** Names that exist in only one section continue
  to resolve identically.
- **Existing test cases:** The `nested-sections.l4` test defines `a1` in both `§ a` and
  `§ b` but only uses fully qualified references (`a.a1`, `b.a1`). The `#CHECK a3` on
  line 9 (inside `§§§ aaa`) works because `a3` is defined only once. These all continue
  to work.
- **Programs without sections:** Completely unaffected.
- **Programs with sections but no name collisions:** Completely unaffected.

### 6.3 Migration Path

No migration is needed for existing code. The change makes previously-invalid code
(unqualified references that triggered ambiguity errors) become valid. It does not
change the meaning of currently-valid code in any practical scenario (see 6.1).

### 6.4 Golden Test Updates

The existing `nested-sections.golden` should remain unchanged since it uses fully qualified
references. New test cases should be added (see Section 7).

---

## 7. Test Plan

### 7.1 New Test File: `section-lexical-scoping.l4`

```l4
-- Test: section lexical scoping with shadowed names

§ employment
ASSUME `base salary` IS A NUMBER
ASSUME bonus IS A NUMBER

§§ `full time`
ASSUME bonus IS A BOOLEAN  -- shadows employment.bonus within this subsection

-- Within §§ `full time`, unqualified bonus should resolve to BOOLEAN
#CHECK bonus
-- Should be: BOOLEAN

-- Access parent section's `base salary` without qualification
#CHECK `base salary`
-- Should be: NUMBER

§ consulting
ASSUME `base salary` IS A NUMBER
ASSUME `hourly rate` IS A NUMBER

-- Within § consulting, unqualified `base salary` resolves to consulting's definition
#CHECK `base salary`
-- Should be: NUMBER

-- Cross-section access requires qualification
#CHECK employment.`base salary`
-- Should be: NUMBER

-- Top-level after all sections
-- (These require qualified access since we're outside both sections)
#CHECK employment.`base salary`
#CHECK consulting.`hourly rate`
```

### 7.2 New Test File: `section-scoping-not-ok.l4`

```l4
-- Test: ambiguity errors that should still occur

§ a
§§ b
ASSUME x IS A BOOLEAN
§§ c
ASSUME x IS A NUMBER

-- Reference from § a (parent of both §§ b and §§ c):
-- both are equidistant children, should still be ambiguous
-- #CHECK x  -- should produce AmbiguousTermError
```

(Built as `jl4/examples/not-ok/tc/section-scoping-ambiguous.l4`, with the reference written above both subsections.)

### 7.3 Existing Test Preservation

Run `cabal test all` and verify that `nested-sections.golden` and all other golden tests
pass without modification.

---

## 8. Open Questions

1. **Should section scoping apply to types as well as terms?** The current proposal
   modifies both `resolveTerm'` and `resolveType`. Types defined in sections (via DECLARE)
   should follow the same lexical scoping rules. Confirm this is desired.
   (Built so for types. Not for the names that build a value: constructors and record fields, see B8.)

2. **Should `scanTyDeclSection` also push sections?** Currently it does not, which means
   DECLARE names inside sections may not get qualified name variants. This appears to be a
   pre-existing bug. Fixing it as part of this work is recommended but may have separate
   test implications. (Built: it pushes sections, and a type has a full name.)

3. **Performance:** The proximity computation adds a comparison of section path lists at
   each name resolution. For typical programs with shallow nesting (2-3 levels), this is
   negligible. For pathological cases with deeply nested sections, the overhead is bounded
   by O(depth \* candidates). Confirm this is acceptable.
   (It was not the comparison that cost, but the search over candidates not yet settled: §12, FIX D, and legalese/l4-ide#1401.)

4. **IDE impact:** The LSP server uses the same type checker. Section-aware resolution
   will automatically propagate to IDE features (go-to-definition, hover, autocomplete).
   Verify that the `InfoMap` and `ScopeMap` correctly reflect the resolved bindings.

5. **Error message quality:** When a name is resolved via section proximity (shadowing an
   outer definition), should the compiler emit a hint? E.g., "Note: `x` resolves to
   consulting.x; employment.x is shadowed." This is useful but not required for v1.
   (Not built: L4 says nothing when a nearer definition is taken.)

6. **Do sections bound a module as well as scope it?** ANSWERED IN PART 2026-09-05 —
   `specs/todo/MODULE-BOUNDARY-SPEC.md` owns this question and ruling D8. An imported
   binding's section path now crosses the import boundary, so the compiler can name an
   imported definition under the section that defines it (§4 there). Sections still export
   everything — nothing can be made private — and an `IMPORT` written inside a section is
   still not scoped to it. Both stay open there, not here.

---

## 9. Audit-Grade Traceability (Desugaring Step)

(Planned; not built. There is no such pass and no log of which definition was chosen: the checker resolves the name in place, as §12 describes.)

To maintain L4's promise of audit-grade traceability, section-scoped name resolution
should be implemented as an explicit **desugaring step** rather than as implicit behavior
buried in the type checker. The compiler should:

1. **Rewrite** unqualified references to fully qualified names during a desugaring pass,
   using the lexical scoping rules above to determine which binding was chosen.

2. **Log the resolution decision** in the desugared AST or in a side-channel trace,
   recording: the original unqualified name, the resolved qualified name, the section
   path that was searched, and the reason (e.g., "resolved to `Subsection 2`.`age of majority`
   because it is the nearest enclosing section binding").

3. **Expose the trace** to downstream consumers (the evaluation trace, the NLG explainer,
   the IDE hover info) so that a human auditor can see at a glance which binding was
   chosen and why, without having to mentally reconstruct the scoping rules.

This approach means the evaluator never sees unqualified ambiguous names — by the time
evaluation runs, every name has been explicitly qualified. The desugaring log serves as
an audit trail, analogous to how a legal opinion letter would note "the term 'age of
majority' as defined in Subsection 2 of Part VII."

**Implementation note:** This could be integrated into the existing `L4/Desugar.hs`
pipeline, which already handles mixfix resolution and other syntactic transformations.
Add a `ResolveSectionScope` pass that runs after the current desugaring steps.

---

## 10. Summary

| Aspect                    | Current                                              | Proposed                                                                                                   |
| ------------------------- | ---------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| Same-section reference    | Ambiguous if name exists elsewhere                   | Resolves to local binding (of the type the use needs, see B5)                                              |
| Parent-section reference  | Ambiguous if name exists elsewhere                   | Resolves to nearest ancestor                                                                               |
| Cross-section reference   | Flat scope: ambiguous if defined in several sections | Flat fallback only when nothing is on the ancestry; qualify to disambiguate (§3.3.4, corrected 2026-09-04) |
| Fully qualified reference | Works                                                | Works (unchanged)                                                                                          |
| No-collision reference    | Works                                                | Works (unchanged)                                                                                          |
| Backward compatibility    | N/A                                                  | No breakage for well-written code (as expected in March 2026; see §12, FIX A′)                             |

The change brings L4's section scoping in line with both legal drafting convention and
programming language best practices, making unqualified names resolve to the nearest
lexical binding.

---

## 11. References

- Lexical scoping: standard in most modern programming languages (Scheme, Haskell, Python,
  JavaScript, Rust)
- Legal drafting: "For purposes of this subsection" scoping convention
- L4 existing implementation: `jl4-core/src/L4/TypeCheck.hs` (`withQualified`,
  `resolveTerm'`, `resolveType`, `pushSection`), `jl4-core/src/L4/TypeCheck/Types.hs`
  (`CheckEnv`, `Environment`, `sectionStack`)
- Existing test: `jl4/examples/ok/nested-sections.l4`

---

## 12. Hardening fixes (2026-07) and residual notes

Four defects in the initial resolve-time proximity filter were fixed; see the
regression examples for each. (FIX A′ was added 2026-08-03, after the first three; FIX D, 2026-09-04, is a fifth.)

- **FIX A — locals beat sections (`jl4/examples/ok/section-scoping-param-not-shadowed.l4`).**
  Function parameters, `WHERE`/`LET` bindings and pattern variables are lexical LOCALs and
  are absent from `sectionPaths`, which formerly conflated them with top-level and imported
  bindings (all at path `[]`). They are now tracked explicitly in a `Set Unique`
  (`CheckEnv.localBindings`, populated by `extendKnownMany`; section/top-level bindings use
  the non-marking `extendKnownGlobalMany`) and are given ABSOLUTE priority in `resolveTerm'`
  / `resolveType` before any section-proximity ranking.
  (Not so while the definitions of a `WHERE` or `LET` are checked: until then their names count as definitions of the section, legalese/l4-ide#1585. That holds of "a local still shadows every same-named binding" in FIX A′ too.)

- **FIX A′ — a local does not shadow a selector at a projection LABEL
  (`jl4/examples/ok/section-scoping-projection-label.l4`, added 2026-08-03 for
  [smucclaw/l4-ide#930](https://github.com/smucclaw/l4-ide/issues/930)).**
  FIX A's absolute priority was applied at every occurrence of the name, including the `l` of a
  projection `base's l`. `'s` desugars to an application of the label to the base
  (`inferRecordProjection`, `TypeCheck.hs`), so the label is always a function; a local that
  happens to share a field's name is not. `GIVEN amount IS A Money` over a `Money` with an
  `amount` field therefore resolved the label to the parameter and reported
  _"You are trying to apply amount (predefined) of type Money (which is not a function) to 1
  argument here"_ — well-typed-looking source, no hint that a namespace collision was the cause.

  **The rule now asserted.** At an ordinary occurrence a local still shadows every same-named
  binding, unchanged. At a projection-label occurrence
  (`resolveProjectionLabel` / `LocalsSpareSelectors`, `TypeCheck/Types.hs`) the locals-only
  restriction additionally keeps record selectors and data constructors, and ordinary
  type-directed overload resolution decides: the local's non-function type fails `matchFunTy`,
  so the selector wins at the label and the local wins everywhere else.

  Note the issue's title states the precedence backwards. The parameter was not losing to a
  predefined name — it was _winning_, in the one position where it cannot be meant.
  "`amount (predefined)`" is only `prettyResolvedWithRange` rendering a `GIVEN` binder that
  carries no source range on its `getOriginal`; a `WHERE` binding in the same position renders
  "`amount (defined at …)`" and fails identically.

  **Head of an application (2026-12-31, legalese/l4-ide#1567; decided by Claude 2026-12-31,
  pending Meng's review).** A second exception: where the name is written with inputs after it (or
  with `WITH`), an input or local of the name whose own type is written, and is not a function's, is
  no candidate. Every binding of the name from outside stays one (functions, constructors and
  selectors alike), and the choice among them is by type, so two that fit are
  `check/ambiguous-identifier` (`LocalsSpareIfNotApplicable`, `TypeCheck/Types.hs`). Any other input
  or local shadows as before, and so does every local where there are no inputs after the name, or
  where every name written after `WITH` is a section input.

  The test is on the type as written, not as inferred so far: a `WHERE` definition with no `GIVETH`,
  a `LET` definition (where none can be written), a local `ASSUME` (recorded with no type even where
  one is written), an input with no type and a pattern variable count as something that could be
  applied, even where the definition is plainly a number. What is inferred by the time the name is
  met depends on which definition comes first, and on which meaning of another name the checker is
  trying. A rule that went by it changed the answer of a file that loaded (a field's 7 for a local's
  107, `ok/local-two-meanings-beside-field.l4`) and loaded one of two files that differ only in the
  order of two definitions.

  A definition whose type is one of the type variables it declares itself (`GIVETH AN a` under its
  own `GIVEN a IS A TYPE`) is of every type, a function's included, so it also counts as one that
  could be applied (decided by Claude 2026-12-31, pending Meng's review). A variable of the rule
  around it is one fixed type inside that rule, and does not.

  Where a name kept in this way has another meaning outside the rule that could be applied, and the
  module has an error, `check/outside-meaning-not-taken` (severity Information) lists at the name the
  meanings outside the rule and says how to get one. It offers no type of its own: following the
  definitions to find one can take a time exponential in their number. Several of the errors are at another line, which one depends on the order of the
  definitions, and none says why.

  Fixtures, under `jl4/examples/`: `ok/constructor-beside-*.l4`, `ok/function-beside-*.l4`,
  `ok/local-applied-*.l4`, `ok/local-giveth-beside-ctor-*.l4`, `ok/local-two-meanings-*.l4`,
  `ok/local-of-every-type*.l4`, `ok/local-list-of-every-type.l4`, `not-ok/tc/constructor-beside-*.l4`, `not-ok/tc/constructor-and-function-beside-input.l4` and
  `not-ok/tc/local-applied-with-*.l4`.

  **Why not fix it once in `resolveTermFiltered` for every occurrence** (sparing
  selectors/constructors from the locals filter unconditionally, mirroring FIX B's
  value-bindings-on-both-ends restriction): measured on this tree, that turns a bare occurrence
  of such a name into an ambiguity. It breaks `jl4/examples/ok/pattern-matching-wildcard-shadow.l4`
  (a `WHEN active` pattern binder against the same-typed `active` constructor — same `typeKey`,
  so type-direction cannot discriminate), `jl4/experiments/dogs.l4` and
  `jl4/experiments/environmental-quality-review-act-7.l4` (locals named after computed
  selectors): three files broken to fix one. The label-position fix changes exactly one file in
  the tree — `jl4/experiments/patterns_and_idioms.l4`, red → green — with every other diagnostic
  byte-identical across all 726 `.l4` files (`l4 check` sweep, before/after).

  **Re-measured 2026-08-03 with a stronger instrument, and what it cost.** A `l4 check` sweep
  can only see diagnostics, so it cannot see a resolution that silently changes an _answer_. The
  fix was therefore re-measured with a whole-tree `l4 run` sweep (base `16adc022` binary vs the
  branch binary, all 725 `.l4` files present on both sides, full stdout+stderr diffed). Result:
  **exactly the same one file changes**, `patterns_and_idioms.l4`, red → green — the `#EVAL`s
  past the former error now evaluate (25, TRUE, …) and the `__GT__` cascade is gone. Five further
  files differ between any two runs because they make live HTTP calls (UUIDs, AWS trace ids); no
  other file's evaluated output moves. `l4 check` wall time is unchanged on the five
  collision-heaviest files (±0.02s), so the extra candidates do not reopen #929.

  **The over-reach the sweep cannot show, because the tree does not contain it.** FIX A′ is a
  real narrowing of FIX A, and it has a price at the language level even though the corpus does
  not pay it today. A local that IS a function of the selector's exact type at a label used to
  resolve definitely to the local; it is now ambiguous. Measured:

  ```
  DECLARE Money HAS amount IS A NUMBER
  GIVEN amount IS A FUNCTION FROM Money TO NUMBER
        m      IS A Money
  GIVETH A NUMBER
  `via local fn` MEANS m's amount
  ```

  On base `16adc022` this checks and `\`via local fn\` doubler (Money 5)`evaluates to the
local's answer. On this branch it reports "There are multiple definitions for the identifier
amount …`amount (predefined) of type FUNCTION FROM Money TO NUMBER`/`amount (defined at
  …:6:9-15)`" — same `typeKey`, so type-direction cannot discriminate, exactly as in the
`pattern-matching-wildcard-shadow.l4`case above. This is the accepted price of FIX A′ and not
a defect: writing`base's l`when`l` is a local function of the base's type is a genuinely
  ambiguous thing to write, and the workaround (rename, or apply the local prefix-style) is
  local. It is recorded because the "exactly one file changes" measurement is about **this**
  corpus, and a reader who takes it as "this change is free" will be surprised by the first
  higher-order parameter named after a field.

- **FIX B — proximity before type-grouping (`jl4/examples/ok/section-scoping-forward-ref.l4`).**
  A forward reference to a not-yet-inferred un-annotated `DECIDE` has a wildcard (`InfVar`)
  type, so per-type grouping would never compare it by proximity against a same-named
  concrete ancestor. `resolveTerm'` now, before grouping, lets the nearest current-module
  wildcard VALUE-binding ancestor lexically shadow every strictly-farther same-name
  VALUE-binding ancestor regardless of type. This is restricted to VALUE bindings
  (`Computable`/`Local`/`Assumed`) on both ends so that record selectors and data
  constructors — reached through projection/pattern syntax — are neither shadowed by, nor
  act as, a same-named value forward reference (a `WHERE` binding named like a field it
  projects previously broke this).

  **OPEN, not attempted on this branch (2026-09-04) — probe p12.** FIX B does not reach a
  SAME-SECTION forward reference to a `GIVEN`-only function that shadows a same-typed
  top-level one. That case still reports "multiple definitions for the identifier f" on all
  three binaries measured — the pre-branch binary, the withdrawn first cut of FIX D, and the
  binary built from this branch — so FIX D neither fixed nor caused it. The diagnosis is FIX
  B's bare-`InfVar` test for the ANCESTOR side of the wildcard shadowing: a `GIVEN`-only
  function's key is `FUNCTION FROM … TO <infvar>`, not a bare `InfVar`, so the nearer
  binding never qualifies to shadow. Widening it is not a matter of swapping in FIX D's
  `hasInfVarKey`. That is a KEY test, and what this needs is a UNIFIABILITY test: under a
  key test a nearer `Fun [STRING] _` would shadow a farther, differently-typed overload that
  type-direction should have selected — the same regression FIX D's note above records as the
  reason FIX B keeps the bare test. Left open pending that test.

- **FIX C — imports stay ambiguous (`jl4/examples/not-ok/tc/section-scoping-import-collision.l4`).**
  Imported candidates (identified by a differing module URI on the `Unique`) are never
  ranked or eliminated by section proximity: they remain co-equal viable candidates. So an
  import and a local section binding of the same name and type stay a genuine
  `AmbiguousTermError` (spec §5.5), while a nearer current-module section binding still
  correctly shadows a farther current-module (non-import) binding.

  **Residual: PARTLY DISCHARGED 2026-09-05** — `specs/todo/MODULE-BOUNDARY-SPEC.md` §4 owns
  this question from here on.

  FIX C keys "is this an import?" purely on the candidate's module URI, and **that has not
  changed**: cross-module candidates remain co-equal, and the standard-library overload
  resolution that depends on it is untouched. What did change is that `combineOne` in
  `Import/Resolution.hs` now DOES merge `r.sectionPaths` (as does the LSP's
  `unionCheckStates`), so an imported binding can be named under the section that defines it.
  The merged entries are read by `sectionQualified` alone — both proximity readers test the
  module URI **before** they consult the map, so an imported `Unique` never reaches the
  lookup and the ranking behaviour is bit-for-bit as described above.

  The original wording of this residual said imports were "treated as a single flat namespace
  with no notion of _their_ internal section structure when viewed from an importer".
  Measured 2026-09-05, that overstated the hole: **qualified access across modules already
  worked**, through `qualifiedAliases` registering a second environment key that
  `unionImportedCheckEnv` unions across the boundary — `IMPORT math` then
  `#EVAL Math.Constants.EULER` answers on the pre-change binary. What was genuinely missing is
  that the compiler could not **name** that spelling: an ambiguity between an import and a
  local binding listed the imported candidate as bare `EULER`, i.e. spelled exactly like the
  name that was ambiguous. It now lists `Math.Constants.EULER`, a spelling you can paste.

  Still not modelled, and now recorded as undefined rather than merely unimplemented:
  proximity ranking _among bindings imported from different sections of another module_. The
  importer's section stack and the imported module's section tree are unrelated trees, so
  `isPrefixOf` between them has nothing to mean. See MODULE-BOUNDARY-SPEC §3 for the two
  designs that could give it a meaning, neither of which is ruled.

- **FIX D — an off-ancestry binding that is not yet inferred never out-competes an ancestor
  whose own branch type-checks (`jl4/examples/ok/section-scoping-descendant-rebind.l4`,
  `jl4/examples/ok/section-scoping-sibling-later.l4`,
  `jl4/examples/ok/section-scoping-fun-rebind-below.l4`,
  `jl4/examples/ok/section-scoping-typectx-rebind-order.l4`,
  `jl4/examples/ok/section-scoping-fun-overload-below-untyped.l4`; added 2026-09-04).**
  FIX B let a wildcard _ancestor_ shadow farther ancestors. Its complement was missing. A
  same-module VALUE binding that is _off_ the ancestry (in a sibling or a descendant section)
  and whose type still contains an unresolved inference variable — which is every same-named
  definition further down the file at the moment the reference is checked whose signature has
  not fixed its type: an unannotated `DECIDE`, a `DECIDE` with a `GIVEN` but no `GIVETH`, and
  a fully annotated `ASSUME`, whose signature is unified with its declaration only during
  inference — lands in its own `typeKey` group, where `selectByProximity` finds no ancestor
  and falls back to the flat scope. It therefore survived beside a concrete ancestor of the
  same name, and the ancestor's _own_ reference was reported ambiguous:

  ```
  § a
  x MEANS 1
  f MEANS x        -- "multiple definitions for the identifier x": a's x and b's x
  §§ b
  x MEANS 2
  ```

  Moving `§§ b` above the reference made the error vanish (b's `x` was concrete by then,
  shared a's type group, and was dropped as intended), so the meaning of a program depended
  on the textual order of a rebinding that is not even in scope at the reference. The defect
  contradicted §3.1 and §3.3.3 (parent/child), §3.1 (sibling/sibling) and §5.2
  (top-level/section), and was reported by two independent probes as an error "inside the
  first section" — the location of the spurious ambiguity, not of the rebinding.

  **The rule now asserted** (`resolveTermFilteredIn` and `prune`, `TypeCheck/Types.hs`). Such
  a candidate _stays_ a candidate — the flat fallback is what lets `big "hello"` find a
  `STRING` overload of `big` in a later sibling section (§3.3.4 step 4), and whether the
  not-yet-inferred binding is that or a same-typed rebinding cannot be known at the reference
  — but the search branch that chooses it is marked (`CheckState.deferredChoices`), and at the
  forcing point `prune` prefers, among the viable outcomes of a declaration or directive, the
  one that made the fewest such choices, when exactly one did. Ties, and outcome sets in
  which no branch made such a choice, fall through to the ordinary ambiguity rule unchanged.
  The test for "not yet inferred" is `hasInfVarKey` — an inference variable _anywhere_ in the
  type key — not FIX B's bare-`InfVar` test, because a `GIVEN`-only function has key
  `FUNCTION FROM NUMBER TO <infvar>`; FIX B keeps the bare test, since it _shadows_, and a
  nearer `FUNCTION FROM STRING TO _` must not shadow a farther
  `FUNCTION FROM NUMBER TO BOOLEAN` that type-direction would have selected. Imports are
  untouched (no ancestry, fully typed); selectors and constructors are untouched (not value
  bindings), exactly as in FIX B. `resolveType` needs no counterpart: a type's kind is known
  at scan time, so no type candidate is ever a wildcard.

  **Why the decision is made at the forcing point and not at the reference.** Two earlier
  cuts decided at the reference and were withdrawn on measurement. The first _dropped_ the
  not-yet-inferred candidate whenever a value ancestor existed. It fixed the zero-arity probe
  above but left `GIVEN`-only functions ambiguous (bare-`InfVar` test), and it made `x PLUS 1`
  order-dependent: in `§ a / x MEANS "s" / f MEANS x PLUS 1 / §§ b / x MEANS 2` the `NUMBER`
  `x` below was dropped and the reference became a type error, whereas the same `§§ b` placed
  above (concrete, in its own type group) still resolved to 3 — as both orders had before.
  The second cut _deferred_ the candidate, consulting it only if the ancestor's branch did not
  resolve locally, and failed the same probe, because type context can arrive after
  resolution: a bare variable is resolved before its expected type is unified with it, and an
  application before its result type is. Only the forcing point sees the whole declaration.

  **The semantic delta, stated exactly.** One class of program changes meaning: a reference
  for which _both_ the ancestor's branch and the not-yet-inferred off-ancestry branch survive
  the whole declaration. It was ambiguous; it now resolves to the ancestor. Every other
  program is handled byte-for-byte as before, because `deferredChoices` differs between the
  outcomes of a `prune` only when such a branch exists, and `prune` falls through whenever it
  does not.

  **The cost of the marked branches, and how it is kept down (as built 2026-12-25,
  [legalese/l4-ide#1335](https://github.com/legalese/l4-ide/issues/1335); decided by Claude
  2026-12-25, pending Meng's review).** A section's `GIVEN` is elaborated to a 0-ary `ASSUME`
  (`desugarSectionGivens`) that FIX D reads as not yet inferred, so each later section that binds
  `a` again was a marked branch of every use of `a` above it, running the rest of the check, and
  each binds a variable of its own, so no two outcomes were alike and none was merged
  (`mergeAlike`). A claim in the first of five sections that bind `a` and `b` took ten times as
  long for each condition: four conditions allocated 22 GB, five did not finish in 30 s, and a file
  of sixteen such claims about Title 5 of the United States Code took 205 GB, 49 s and 6.3 GB of
  memory (`l4 check`, nye, 2026-12-25). With the same sections above the claim it is 13 MB.
  `pruneAvoidingDeferred` now checks each top-level declaration and directive first without the
  marked branches (`CheckEnv.skipDeferred`, read in `resolveTermFilteredIn`, which still marks the
  other branches as overloads from all of them) and keeps that answer when it is one answer without
  an error that made no marked choice; any other result is discarded for the whole search, as
  before. The first answer is the one `prune` picks from the whole search: every path that took a
  marked branch has made at least one `deferredChoices` more than a path that took none, `prune`
  picks the fewest when exactly one path has the fewest, and the paths that took none are the same,
  in the same states, with and without the marked branches. So the answer and every message are as
  before, and the delta above is unchanged; only a use that does not fit its ancestor (the case FIX
  D exists for, `jl4/examples/not-ok/tc/section-scoping-sibling-type-mismatch.l4`) still runs the
  whole search, and costs as it did. The sub-searches that decide from the whole set of their
  outcomes (`orElse`, `orElseKeepAll`, `speculate`, `quietly`, `speculatively`) run as the whole
  search: the review of this change found four programs in which the first try gave another
  answer through them (`WITHIN d` where a later section binds `d` again, a `TYPICALLY` default
  beside an overloaded rule, an unreachable clause), and the four are fixtures that keep today's
  answer (`section-scoping-sibling-deadline-rebound.l4`, `-deadline-string.l4`,
  `-typically-rival.l4`, `-unreachable-clause.l4`); three of the four answered what FIX D does
  not mean, and are mended as the next paragraph says. It tries twice only in
  a module in which a name bound in a section has another binding of the same spelling in the
  module (`deferralPossible`, found once for the module).

  **A success through a marked branch loses to a success of the next alternative that took none
  (as built 2026-12-25, [legalese/l4-ide#1339](https://github.com/legalese/l4-ide/issues/1339);
  a fault against the rule above, mended without a ruling).** `prune` lets an unmarked success
  beat a marked one, but the sub-searches that choose among alternatives took the first
  success from wherever it came. `WITHIN d` tries NUMBER, then PERIOD (`orElse`): a `d` of the
  rule's own section that is a PERIOD lost to a later section's `d`, not inferred yet, which the
  NUMBER try took, so the rule ran on the later section's deadline (BREACHED where its own `d`
  gives FULFILLED), or the check reported an error at the later `GIVEN` although the rule's own
  `d` fits. A variadic call `Bag OF 1, 2` took the direct application through a later section's
  rule `Bag a b` before the rescue that collects the arguments for the constructor
  (`orElseKeepAll`), a `#TRACE` whose start is a DATE checked as a NUMBER trace through a later
  section's NUMBER start (`speculate`, which asks whether anything fits and counted a success
  through a marked choice), and an unreachable clause (`speculatively`, which restores the state
  and so the count of marked choices) made a reference ambiguous that is not with the rebinding
  above. Now `orElse` and `orElseKeepAll` take the second alternative when the first succeeds only
  through marked choices and the second has a success that took none, `speculatively` keeps each
  outcome's `deferredChoices`, and the start of a `#TRACE` is asked about first through what its
  own section binds (`speculateOwn`) and then, if neither a NUMBER nor a DATE fits so, as before.
  `quietly` reads patterns, whose names are constructors and never marked, and is as it was.
  `speculate` is as it was where a rival overload fits a named site only through a later section's
  `x` (`section-scoping-sibling-typically-rival.l4`, `-typically-rival-given.l4`): the rival took
  away the `TYPICALLY` default of the overload that fits through the section's own `x`, so that the
  call was 100 and not 10, or an error at the later section's `GIVEN`
  ([legalese/l4-ide#1352](https://github.com/legalese/l4-ide/issues/1352)). Counting only a
  success through the section's own bindings in the rival test breaks the flat fallback
  (`-rival-only-later.l4`, where the section's own `x` fits neither overload and both would
  succeed through the later one), so the rival is compared with the callee (`siteTakesNoDefault`):
  a rival that fits only through a later section's binding does not withhold the default of a
  callee that fits through the section's own bindings, and counts as before where the callee
  does not (as built 2026-12-25). The programs that move are the fixtures that kept today's answer
  and the new `section-scoping-sibling-variadic-rule.l4` and `-trace-start.l4`; no other file of the
  repository and no file of Commons moves, measured by tracing each of the decisions over every
  file with a section (the trace fires in none of them).
  The residue above stays: with the rebinding ABOVE the rule (the
  other binding concrete, in a type group of its own, §3.3.4 step 4) `WITHIN d` takes it
  (`section-scoping-sibling-deadline-rebound.l4` with its sections the other way round is
  BREACHED), and `Bag OF 1, 2` takes a concrete `Bag a b` above it, as the plain case of the
  residue says.
  `jl4-core/test/SectionBinderScaleSpec.hs` holds the scale, and
  `jl4/examples/ok/section-scoping-sibling-many-conditions.l4` the shape of the report.

  **The residue, stated because it is order-dependent.** The residue is a reference with no
  type context _that selects between the candidates_, at which the off-ancestry binding is
  still not inferred. Both halves are wider than "the rebinding sits below the reference". A
  type context can be present and simply fail to discriminate; and whether the off-ancestry
  binding is still un-inferred AT THE REFERENCE depends on any earlier declaration that
  already resolved to it, not only on where `§ b` is placed.

  The plain case: `§ a / x MEANS 1 / f MEANS x / § b / x MEANS "s"` resolves `f` to `1` (the
  `STRING` `x` is not yet inferred, so its branch is marked and loses), whereas with `§ b`
  placed first the `STRING` `x` is concrete, sits in its own type group under §3.3.4 step 4,
  and `f` remains ambiguous, as it was before.

  A NON-discriminating type context shows the same asymmetry, so "no type context" understates
  it. Probe r20a, `§ a / x MEANS 1 / f MEANS x EQUALS x / §§ b / x MEANS "s"`, yields `TRUE`;
  probe r20b, the same with `§§ b` above the reference, is ambiguous. An `EQUALS` context is
  present in both and selects neither candidate.

  With the rebinding BELOW the reference in _both_ orders, the order of the REFERENCES
  decides, so `§ b`'s placement is not the only variable. Probe r19a,
  `x MEANS "s" / f MEANS x PLUS 1 / g MEANS x / §§ b / x MEANS 2`, leaves `g` ambiguous:
  `f`'s prune has already fixed `b`'s `x` to `NUMBER`, so that candidate is concrete by the
  time `g` is checked and survives the flat fallback in its own type group. Probe r19b, with
  `g` written before `f`, gives `g` = `"s"` and `f` = `3`.

  All three pairs were ambiguous in both orders before FIX D. Removing the residue means
  marking _concrete_ off-ancestry candidates too, which changes the flat-fallback rule itself
  (§3.3.4 step 2) and is not done here.

  **Measured** (2026-09-04; `l4` built from this branch against the pre-branch binary of
  2026-08-27). Over the twenty-six probes of the independent verification that found the
  first cut wanting, the branch differs from the pre-branch binary in OUTPUT on eight, of
  which exactly four differ in MEANING — p2, p2c, p13 and p3a: the `GIVEN`-only, unannotated
  and sibling function rebindings below the reference, now resolving to the ancestor, and the
  residue above, now `1`. The other four — p12, p3b, p4 and p6 — still report the same
  ambiguity and differ only in the SPELLING of the candidate names, which commit `4357e163`
  made section-qualified. The branch agrees with the pre-branch binary on every
  other, including `x PLUS 1` across a differently-typed rebinding (`3` in both orders, in
  both the descendant and the sibling shape) and a differently-typed unannotated overload in
  a later sibling (still selected by type direction). Ten further probes for type context
  that arrives after resolution — an application whose _result_ type selects the rebinding,
  a projection whose base is the rebinding, two references in one expression, a `WHERE`
  local referring to the rebinding — agree with the pre-branch binary in both orders except
  where both branches survive, which is the stated delta. `l4 check` over every `.l4` under
  `jl4/examples` and `jl4-core/libraries` (515 files: 493 under `jl4/examples` and 22 under
  `jl4-core/libraries`, counted with `find … -name '*.l4' | wc -l`, and including the single
  `.l4` that lives inside a `tests/` directory,
  `jl4/examples/legal/tests/imaginary-alcohol-act.l4`, which the differential list skipped and
  which is identical old vs new) changes on no file that predates the
  branch except the three `not-ok/tc` files whose ambiguity candidates are now
  section-qualified (header note); the remaining differences are files added on this branch
  — the fourth qualified-spelling fixture and the FIX D fixtures, on which the pre-branch
  binary reports the defect. The full `jl4-test` golden suite (2,710 examples) fails on
  exactly the fourteen goldens this change creates or moves — the twelve first-time goldens of
  the three new fixtures, and the two goldens of `section-scoping-descendant-rebind` whose
  source comment grew by two lines — and no other; with those blessed, its section-scoping
  subset (198 examples) passes. `jl4-core-test` 497/497, `jl4-lsp-test` 10/10.
