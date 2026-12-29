# Specification: TYPICALLY Keyword for Default Values

Status, checked 2026-12-29 against `unstable` 3e958e4345: removed, and nothing here is to be built.
Since legalese/l4-ide#1448 was merged on 2026-12-26 the checker refuses every `TYPICALLY` (`check/typically-removed`) and every `WITHAL` (`check/withal-removed`), and says what to write instead; the replacements are on the page `doc/reference/types/defaults-without-typically.md`.
`main` has neither word.

> (Older, from here to the end of this block.) Ruled for removal on 2026-12-10, and not yet removed.
> Meng later called this decision a deprecation (2026-12-11).
> `TYPICALLY` was still in `unstable` and in its prereleases on 2026-12-20.
> `main` and the stable releases have no keyword and no type checking for it; `main` carries only TypeScript that reads a `typically` field of the ladder data, and comments and specs that name it (checked 2026-12-20 on `unstable` at `ee213e656` and `main` at `632d1af83`).
> GM proposed on 2026-12-10 to record that `TYPICALLY` is to be removed, and Meng approved it, adding:
> "Let's tag the branches so that we can come back to resume work on TYPICALLY if we ever change our mind.
> But for now let's resolve to build alternative ways to achieve the same way of doing a default.
> There's potentially a lot to unwind -- the typically spec has coupled together with a bunch of other language features Iirc."
> Correcting that the same day: "Sorry not the same way of doing a default but allowing the author to specify default values"
> So what has to be replaced is an author's ability to specify default values, not the way `TYPICALLY` behaves.
> The first alternative, record update (`x BUT WITH field IS value`, `RECORD-UPDATE-SPEC.md`), was merged into `unstable` in legalese/l4-ide#995 on 2026-12-11; the removal of `TYPICALLY` is a later change.
> This supersedes every ruling here and elsewhere that assumes `TYPICALLY` stays, including the 2026-12-09 ruling on payload-field defaults (legalese/l4-ide#990).
> legalese/l4-ide#990 and #809 are not to be merged; #552 and #550, drafts of the same feature, are not to be merged either.
> To resume the work, start from the tags under `archive/typically/`; `archive/typically/unstable-2026-12-10` is `unstable` with the feature as merged.
> 2026-12-26: the reference pages and the authoring skill say "deprecated, to be removed" and teach the replacements (`doc/reference/types/defaults-without-typically.md`); the removal itself followed, in legalese/l4-ide#1448.

**Status (older, before the removal):** PARTIALLY LANDED (re-audited 2026-10-01 on `unstable` at `f9a504b77`; the sentence on W4 and W5 and the code citations in this header were corrected on 2026-12-04, and nothing else in the file was re-audited).
`TYPICALLY` is lexed, parsed and type-checked: literal values only, an explicit type required, rejected on a name that stands for a kind of thing (`checkTypically`, `isTypicallyLiteral`, `checkTypicallyOpt` and `rejectTypicallyOnType` in `jl4-core/src/L4/TypeCheck.hs`; `jl4/examples/ok/typically-basic.l4`).
**On a section `GIVEN` it was operational:** an unsupplied section `GIVEN` took its default, once per evaluation at the root, and an explicit `WITH` wins (`6c25d5771`, 2026-09-05; `fillInDefault` in `jl4-core/src/L4/Discharge.hs`; `doc/reference/types/TYPICALLY.md`).
**On a rule's own `GIVEN` and on a `DECLARE` field it was operational at a named site:** a `WITH` call that leaves the input out, and a `WITH` construction that leaves the field out, take the default (W4 and W5 of `TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2, built 2026-11-17, and merged to `unstable` on 2026-11-24 with #840); a call or construction by position still gives every input.
**An `ASSUME` kept its default without using it** (W6 is deferred), and the PEVAL/PASSERT presumptive evaluation this spec proposes below is not implemented.
Reintroduced by `27cd4770` (`feat(l4): reintroduce TYPICALLY as metadata-only default values`), hardened by `d6aca898`; the December 2025 revert history is retained beneath for the record.
Ruling R8 (`IMPLICIT-PROPS-DESIGN.md` §11.5, 2026-09-04) gives `TYPICALLY` one behaviour everywhere; what remains to build is `TYPICALLY-ONE-BEHAVIOUR-SPEC.md` (PR #525; its status header says what is built).
`CATALA-EXPORT-SPEC.md` R10 operationalises the metadata externally, as Catala `context` variables.
**Related:** `BOOLEAN-MINIMIZATION-SPEC.md`

> **⚠️ HISTORY: FIRST IMPLEMENTATION REVERTED (December 2025)**
>
> An initial full implementation of TYPICALLY was attempted on branch `mengwong/635` but was
> reverted due to a critical heisenbug in the type checker's name disambiguation logic.
>
> **What was implemented:**
>
> - Lexer/Parser support for TYPICALLY keyword
> - AST extensions for storing default values
> - Type checking validation for TYPICALLY expressions
> - PEVAL/PASSERT directives for presumptive evaluation
>
> **What went wrong:**
>
> - The TypeCheck.hs and TypeCheck/Types.hs changes introduced a heisenbug where
>   removing debug `trace` statements caused "internal ambiguity errors" throughout
>   the type checker. The bug was in `dedupByOrigin` / `allSameTermDescriptor` logic
>   added to handle PEVAL wrapper name resolution.
> - Only actual `trace` output (with stderr I/O side effects) prevented the bug -
>   `seq`, `force`, and `unsafePerformIO` without I/O did not work.
>
> **Next steps for fresh implementation:**
>
> - Start fresh from a clean codebase without the buggy TypeCheck changes
> - Consider a simpler approach that doesn't require complex name disambiguation
> - The specification below remains valid as a design document
>
> **Reverted commits:** `6fea6b8e` through `afba20a0` on branch `mengwong/635` > **Reference:** See git history for commit `53f4e718` which bundled the buggy changes

## Executive Summary

Add a `TYPICALLY` keyword to L4 that allows specifying default values for:

1. **DECLARE fields** - default values for record type fields
2. **GIVEN parameters** - default values for function parameters
3. **ASSUME declarations** - default values for assumed external values

These defaults represent **rebuttable presumptions** - they hold unless explicitly overridden by user input.

## Motivation

### Legal Domain: Rebuttable Presumptions

In legal reasoning, many terms carry implicit assumptions:

- A "person" is typically a natural person with mental capacity
- A contract party is typically not under duress
- A transaction is typically at arm's length
- A taxpayer is typically a resident

These are **rebuttable presumptions** - defaults that apply unless proven otherwise. L4 should support this pattern natively.

### UX: Reducing Question Burden

In interactive applications (chatbots, web forms), asking every possible question is tedious. With TYPICALLY:

```
Without TYPICALLY:
  Chatbot: Are you married?
  Chatbot: Do you have spousal approval?
  Chatbot: Are you buying beer only?
  Chatbot: Do you have parental approval?
  Chatbot: Are you legally emancipated?

With TYPICALLY (married TYPICALLY FALSE, etc.):
  Chatbot: How old are you?
  User: 30
  Chatbot: You can purchase alcohol! (assumed unmarried based on typical case)
```

### Formal Verification: Explicit Assumptions

When verifying contracts, TYPICALLY values make assumptions explicit and auditable:

```
Result: TRUE
Assumptions used:
  - has_capacity = TRUE (TYPICALLY)
  - is_under_duress = FALSE (TYPICALLY)
  - is_natural_person = TRUE (TYPICALLY)
```

## Syntax Design

### In DECLARE (Record Type Fields)

```l4
DECLARE Person HAS
  name IS A STRING
  age IS A NUMBER
  has_capacity IS A BOOLEAN TYPICALLY TRUE
  is_natural_person IS A BOOLEAN TYPICALLY TRUE
  is_under_duress IS A BOOLEAN TYPICALLY FALSE
  jurisdiction IS A STRING TYPICALLY "default"
```

### In GIVEN (Function Parameters)

```l4
GIVEN
  buyer IS A Person
  age IS A NUMBER
  married IS A BOOLEAN TYPICALLY FALSE
  has_spousal_approval IS A BOOLEAN TYPICALLY FALSE
  beer_only IS A BOOLEAN TYPICALLY FALSE
  has_parental_approval IS A BOOLEAN TYPICALLY FALSE
  is_emancipated IS A BOOLEAN TYPICALLY FALSE
GIVETH A BOOLEAN
DECIDE `may purchase alcohol` IF ...
```

### In ASSUME (External Declarations)

```l4
ASSUME `person has capacity` IS A BOOLEAN TYPICALLY TRUE
ASSUME `transaction is at arms length` IS A BOOLEAN TYPICALLY TRUE
ASSUME `applicable law` IS A STRING TYPICALLY "Singapore"
```

### Grammar Extension

```ebnf
TypeAnnotation ::= "IS" Article? Type TypicallyClause?

TypicallyClause ::= "TYPICALLY" Literal

Literal ::= BoolLiteral | NumberLiteral | StringLiteral

BoolLiteral ::= "TRUE" | "FALSE"
```

## Semantics (Compile-Time)

### What TYPICALLY Means

At the language level, TYPICALLY is simply **metadata attached to a type annotation**. It declares:

> "If no value is provided at runtime, this default should be used."

The AST stores the default value, and downstream consumers (evaluator, decision service, form generators) decide how to use it.

```haskell
-- Compile-time: TYPICALLY is just an optional literal in the AST
data TypedName n = MkTypedName
  { tnAnno :: Anno
  , tnName :: n
  , tnType :: Type' n
  , tnTypically :: Maybe (Expr n)  -- Nothing = no default, Just = has default
  }
```

### Type Checking

The TYPICALLY value must:

1. Be a **literal** (compile-time constant)
2. Match the declared type

```haskell
-- OK
x IS A BOOLEAN TYPICALLY TRUE
age IS A NUMBER TYPICALLY 18

-- ERROR: type mismatch
x IS A BOOLEAN TYPICALLY 42

-- ERROR: not a literal
x IS A BOOLEAN TYPICALLY (a AND b)
```

### Scope of This Spec

This spec covers **compile-time concerns only**:

- Syntax for declaring TYPICALLY values
- AST representation
- Type checking rules
- Making defaults available to downstream consumers

**Runtime concerns are separate.** How interactive applications track user input states (explicit value vs "I don't know" vs "not yet asked") is covered in `RUNTIME-INPUT-STATE-SPEC.md`.

### Evaluation Semantics (Basic)

The basic evaluation rule is simple:

```haskell
resolveParameter :: Maybe Value -> Maybe Value -> Value
resolveParameter (Just v) _            = v        -- Input provided
resolveParameter Nothing  (Just deflt) = deflt    -- Use TYPICALLY
resolveParameter Nothing  Nothing      = VUnknown -- No input, no default
```

For richer runtime behavior (distinguishing "I don't know" from "not asked"), see `RUNTIME-INPUT-STATE-SPEC.md`.

## Implementation Plan

### Phase 1: Lexer & Parser

**File:** `jl4-core/src/L4/Lexer.hs`

Add TYPICALLY keyword:

```haskell
keywords :: Map Text TKeywords
keywords = Map.fromList
  [ ...
  , ("TYPICALLY", TKTypically)
  ...
  ]
```

**File:** `jl4-core/src/L4/Parser.hs`

Extend type annotation parsing:

```haskell
parseTypicallyClause :: Parser (Maybe (Expr Name))
parseTypicallyClause = optional $ do
  keyword TKTypically
  parseLiteral

parseTypeAnnotation :: Parser (Type' Name, Maybe (Expr Name))
parseTypeAnnotation = do
  keyword TKIs
  optional (keyword TKA <|> keyword TKAn)
  ty <- parseType
  typically <- parseTypicallyClause
  pure (ty, typically)
```

### Phase 2: AST Extension

**File:** `jl4-core/src/L4/Syntax.hs`

Extend relevant AST nodes:

```haskell
-- For DECLARE fields
data TypedName n = MkTypedName
  { tnAnno :: Anno
  , tnName :: n
  , tnType :: Type' n
  , tnTypically :: Maybe (Expr n)  -- NEW: default value
  }

-- For GIVEN parameters (in TypeSig)
data TypeSigItem n = MkTypeSigItem
  { tsiAnno :: Anno
  , tsiName :: n
  , tsiType :: Type' n
  , tsiTypically :: Maybe (Expr n)  -- NEW: default value
  }

-- For ASSUME declarations
data Assume n = MkAssume
  { assumeAnno :: Anno
  , assumeTypeSig :: TypeSig n
  , assumeAppForm :: AppForm n
  , assumeType :: Maybe (Type' n)
  , assumeTypically :: Maybe (Expr n)  -- NEW: default value
  }
```

### Phase 3: Type Checking

**File:** `jl4-core/src/L4/TypeCheck.hs`

Validate TYPICALLY expressions:

```haskell
checkTypically :: Type' Resolved -> Maybe (Expr Name) -> TC (Maybe (Expr Resolved))
checkTypically _ Nothing = pure Nothing
checkTypically expectedTy (Just expr) = do
  (expr', actualTy) <- inferExpr expr
  unify expectedTy actualTy
  -- Ensure it's a literal (compile-time constant)
  unless (isLiteral expr') $
    throwError "TYPICALLY value must be a literal"
  pure (Just expr')
```

### Phase 4: Expose Defaults to Consumers

Make TYPICALLY values accessible to downstream code:

**File:** `jl4-core/src/L4/Syntax.hs` or new module

```haskell
-- Extract all TYPICALLY defaults from a function's type signature
getDefaults :: Decide Resolved -> Map Text (Expr Resolved)
getDefaults decide = Map.fromList
  [ (name, expr)
  | item <- typeSigItems (decideTypeSig decide)
  , Just expr <- [tsiTypically item]
  , let name = tsiName item
  ]
```

This allows the decision service, form generators, and other consumers to query what defaults exist without duplicating parsing logic.

### Phase 5: IDE Support

**File:** `jl4-lsp/src/...`

- Syntax highlighting for TYPICALLY keyword
- Hover information showing default values
- Autocomplete suggesting TYPICALLY after type annotations
- Diagnostics for type mismatches in TYPICALLY values

## Test Cases

### Unit Tests: Parser

```haskell
describe "TYPICALLY parsing" $ do
  it "parses TYPICALLY TRUE in DECLARE" $ do
    parse "DECLARE Foo HAS x IS A BOOLEAN TYPICALLY TRUE"
      `shouldParseTo` Declare ... (Just (Lit True))

  it "parses TYPICALLY FALSE in GIVEN" $ do
    parse "GIVEN x IS A BOOLEAN TYPICALLY FALSE GIVETH ..."
      `shouldParseTo` ...

  it "parses TYPICALLY with numbers" $ do
    parse "DECLARE Foo HAS age IS A NUMBER TYPICALLY 18"
      `shouldParseTo` ...

  it "parses TYPICALLY with strings" $ do
    parse "ASSUME jurisdiction IS A STRING TYPICALLY \"Singapore\""
      `shouldParseTo` ...

  it "rejects TYPICALLY with non-literals" $ do
    parse "DECLARE Foo HAS x IS A BOOLEAN TYPICALLY (a AND b)"
      `shouldFailWith` "TYPICALLY value must be a literal"
```

### Unit Tests: Type Checking

```haskell
describe "TYPICALLY type checking" $ do
  it "accepts matching types" $ do
    typeCheck "DECLARE Foo HAS x IS A BOOLEAN TYPICALLY TRUE"
      `shouldSucceed`

  it "rejects mismatched types" $ do
    typeCheck "DECLARE Foo HAS x IS A BOOLEAN TYPICALLY 42"
      `shouldFailWith` "Expected BOOLEAN, got NUMBER"

  it "rejects non-literal expressions" $ do
    typeCheck "GIVEN x IS A BOOLEAN TYPICALLY (y AND z) ..."
      `shouldFailWith` "TYPICALLY value must be a literal"
```

### Unit Tests: AST Extraction

```haskell
describe "TYPICALLY in AST" $ do
  it "extracts defaults from parsed function" $ do
    let ast = parse [l4|
      GIVEN
        x IS A BOOLEAN TYPICALLY TRUE
        y IS A BOOLEAN TYPICALLY FALSE
        z IS A NUMBER  -- no default
      GIVETH A BOOLEAN
      DECIDE foo IF x AND NOT y
      |]
    getDefaults ast `shouldBe` Map.fromList
      [ ("x", Lit True)
      , ("y", Lit False)
      -- z not present (no TYPICALLY)
      ]

  it "extracts defaults from DECLARE" $ do
    let ast = parse [l4|
      DECLARE Person HAS
        has_capacity IS A BOOLEAN TYPICALLY TRUE
        name IS A STRING  -- no default
      |]
    getFieldDefaults ast `shouldBe` Map.fromList
      [ ("has_capacity", Lit True)
      ]
```

### Golden Tests: Pretty Printing

```haskell
describe "TYPICALLY pretty printing" $ do
  it "round-trips TYPICALLY in GIVEN" $
    goldenPretty "typically_given" [l4|
      GIVEN x IS A BOOLEAN TYPICALLY TRUE
      GIVETH A BOOLEAN
      DECIDE foo IF x
      |]

  it "round-trips TYPICALLY in DECLARE" $
    goldenPretty "typically_declare" [l4|
      DECLARE Person HAS
        has_capacity IS A BOOLEAN TYPICALLY TRUE
        is_under_duress IS A BOOLEAN TYPICALLY FALSE
      |]
```

**Note:** Runtime behavior tests (evaluation with defaults, decision service integration) belong in `RUNTIME-INPUT-STATE-SPEC.md`.

## Edge Cases

### 1. TYPICALLY on Optional Fields

What if a field is `MAYBE T` with TYPICALLY?

```l4
DECLARE Contract HAS
  arbitration_clause IS A MAYBE STRING TYPICALLY NOTHING
```

This means "by default, no arbitration clause" - the TYPICALLY value is `NOTHING`, not a default string.

### 2. TYPICALLY with Complex Types

TYPICALLY should only accept literals, not complex expressions:

```l4
-- OK: literal
DECLARE Foo HAS x IS A NUMBER TYPICALLY 42

-- ERROR: not a literal
DECLARE Foo HAS x IS A NUMBER TYPICALLY (40 + 2)

-- ERROR: not a literal
DECLARE Foo HAS items IS A LIST OF NUMBER TYPICALLY [1, 2, 3]
```

For complex defaults, use a separate definition:

```l4
defaultItems MEANS [1, 2, 3]

GIVEN items IS A LIST OF NUMBER  -- no TYPICALLY, handled in logic
DECIDE foo IF ...
  WHERE items' = IF items == [] THEN defaultItems ELSE items
```

### 3. Nested Record Defaults

When a record field has a record type with its own defaults:

```l4
DECLARE Address HAS
  country IS A STRING TYPICALLY "Singapore"

DECLARE Person HAS
  name IS A STRING
  address IS AN Address  -- No TYPICALLY on the whole address
```

If `Person.address` is provided but `Person.address.country` is omitted, should country default to "Singapore"?

**Recommendation:** Yes, defaults apply at each level independently.

### 4. TYPICALLY and Partial Evaluation

TYPICALLY integrates with Boolean Minimization (see `BOOLEAN-MINIMIZATION-SPEC.md`) and Runtime Input State (see `RUNTIME-INPUT-STATE-SPEC.md`):

- With TYPICALLY, omitted fields can resolve to default values
- This reduces the number of questions the chatbot needs to ask
- The runtime state model distinguishes "not asked" from "I don't know"

The compile-time TYPICALLY value is **metadata**. How it's used at runtime depends on the application's input state model.

### 5. Conflicting Defaults

What if DECLARE and GIVEN both specify TYPICALLY for the same concept?

```l4
DECLARE Person HAS
  age IS A NUMBER TYPICALLY 30

GIVEN p IS A Person
      age IS A NUMBER TYPICALLY 21  -- Different default!
DECIDE ...
```

**Rule:** The innermost (most specific) TYPICALLY wins. Here, the GIVEN's TYPICALLY 21 overrides the DECLARE's TYPICALLY 30 for this function.

### 6. Usual values as odds in the query planner (built on unstable)

The user page `doc/reference/query-planning/README.md` no longer carries the design (review of #809).
The design is `specs/todo/QUESTION-ORDERING-SPEC.md` §3 and §4, whose status header predates the build.
This section records what is built.

What is built, read from the code on unstable at `35aa3bd67` (not re-run):

- A `BOOLEAN` `TYPICALLY TRUE` or `TYPICALLY FALSE` on a rule's own `GIVEN`, or on an `ASSUME`, is collected by `collectTypicallyDefaults` (`jl4-core/src/L4/Viz/Ladder.hs:402-413`) and becomes the prior 0.9 or 0.1 on its atom (`boolPriorsFromBody`, `jl4-core/src/L4/Viz/VizExpr.hs:206-221`); every other atom has 0.5.
  A numeric or string default gives no prior.
- The planner ranks the inputs still needed by expected information gain under those priors, ties broken by the atom's level in the diagram (`rankedVars`, `jl4-query-plan/src/L4/Decision/BooleanDecisionQuery.hs:749-752`).
  So a presumed input is not always asked later: in `presumed AND a` with `presumed` `TYPICALLY FALSE`, asking `presumed` scores higher (worked by hand from the formula, not run), because its likely answer settles the outcome.
  The service, the language server and the WASM build all pass the priors in (`jl4-service/src/Backend/DecisionQueryPlan.hs:245`, `jl4-lsp/src/LSP/L4/Viz/QueryPlan.hs:153`, `jl4-wasm/app/QueryPlanWasm.hs:74`).
  The TypeScript planner takes the same weights from `typicallyBridge` (`ts-shared/viz-expr/viz-expr.ts:524`).
- Pinned end to end by `typicallyOrderingTests` (`jl4-service/test/QueryPlanSpec.hs:494`): `presumed OR a OR b` with `presumed` `TYPICALLY FALSE` asks `presumed` last.
- Whether a section `GIVEN`'s `BOOLEAN` default reaches the planner was not checked.
  The collector reads only the rule's `GIVEN` and the module's `ASSUME`s; `L4.Discharge` adds a section `GIVEN` to the `GIVEN` of each rule that reads it (`jl4-core/src/L4/Discharge.hs:259-262`), so it may reach the collector if the ladder is drawn after that pass, and nothing here checked which.

The ROBDD exists twice, kept in step by hand and with no external BDD library: `ts-shared/boolean-analysis/src/robdd.ts` (ranked by `decision-query.ts`) and `jl4-query-plan/src/L4/Decision/BooleanDecisionQuery.hs` (wrapped by `QueryPlan.hs`).
Bryant (1986) and the difference between variable order and question order are in `QUESTION-ORDERING-SPEC.md` §1 and §9.

## Migration Path

### Backward Compatibility

TYPICALLY is purely additive - existing L4 code without TYPICALLY continues to work exactly as before.

### Incremental Adoption

Teams can add TYPICALLY to their codebase incrementally:

1. Start with most commonly assumed values
2. Add TYPICALLY to ASSUME declarations for external facts
3. Add TYPICALLY to GIVEN for function parameters
4. Add TYPICALLY to DECLARE for record types

## Related Work

- **Prolog's Closed World Assumption:** Unknown facts are assumed false
- **SQL DEFAULT:** Column defaults in database schemas
- **TypeScript's Optional with Default:** `function foo(x: number = 42)`
- **Haskell's Default class:** Type class for default values
- **Legal Presumptions:** Rebuttable presumptions in evidence law

## References

- `doc/default-values.md`: Original conceptual design
- `RUNTIME-INPUT-STATE-SPEC.md`: Four-state runtime model for interactive applications
- `BOOLEAN-MINIMIZATION-SPEC.md`: Integration with partial evaluation
- [Negation as Failure](https://en.wikipedia.org/wiki/Negation_as_failure)
- [Closed-world assumption](https://en.wikipedia.org/wiki/Closed-world_assumption)
- [Default Logic](https://en.wikipedia.org/wiki/Default_logic)
