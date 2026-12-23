# Mixfix Operators - COMPLETED ✅

> **Superseded.** Mixfix calls are now read by the type checker, from the rules
> in scope: see [MIXFIX-CALLS-RESOLVED-BY-SCOPE-SPEC.md](MIXFIX-CALLS-RESOLVED-BY-SCOPE-SPEC.md).
> What this page says about the parser's hints and passes no longer holds.

## Status: Fully Implemented and Merged

Mixfix operators are now fully implemented in L4, enabling natural language-style function definitions like:

```l4
GIVEN person IS A Person, program IS A Program
GIVETH Bool
_ `is eligible for` _ MEANS
  person's age >= 18 AND ...

-- Call site:
alice `is eligible for` healthcare
```

## Completed Work

### 1. Specification (✅ Complete)

- **File**: `doc/mixfix-operators.md`
- Comprehensive design document covering:
  - Motivation and goals
  - Syntax at definition and call sites
  - Precedence and disambiguation strategy
  - Type checking approach
  - Examples and use cases

### 2. Implementation Plan (✅ Complete)

- **File**: `doc/mixfix-implementation-plan.md`
- Detailed roadmap with:
  - Phase-by-phase breakdown
  - Timeline estimates (~2-3 weeks total)
  - Open questions and design decisions
  - Migration strategy

### 3. Design Simplification (✅ Complete)

- **No lexer changes needed!**
- Underscores (`_`) are purely conceptual - never appear in source code
- Users write `a plus b`, not `_ plus _`
- Pattern extraction works by comparing tokens against GIVEN parameters
- **Status**: ✅ Compiles successfully, all tests pass

## Implementation Phases (All Complete)

### Phase 1: Parser & Scanning ✅

Implemented mixfix pattern extraction and hint registry:

- Added parser mixfix hint pass (commit 4ba6ff97)
- Mixfix chains guarded with hint registry (commit 63269341)
- Pattern matching at call sites
- Type-directed disambiguation

### Phase 2: Postfix Support ✅

Extended mixfix to support postfix operators:

- Bare identifiers for postfix mixfix operators (commit 8269055a)
- Fixed bare mixfix/postfix operators with variables (commit 2a02e44a)
- WHERE-local postfix mixfix support (commit dc96f4c8)
- Updated golden files for postfix tests (commit 405111e4)

### Phase 3: Multiline & Indentation ✅

Added sophisticated multiline support:

- Indentation-aware multiline mixfix (commit 9078de56)
- Proper handling of complex nested patterns
- WHERE vs LET constraints documented (commit 77dbf039)

### Phase 4: Testing ✅

Comprehensive test suite created:

- `jl4/examples/ok/mixfix-basic.l4`
- `jl4/examples/ok/mixfix-multiline.l4`
- `jl4/examples/ok/mixfix-over.l4`
- `jl4/examples/ok/mixfix-with-variables.l4`
- `jl4/examples/ok/nested-where-shadowed-multiword-mixfix.l4`
- `jl4/examples/not-ok/tc/mixfix-wrong-keyword.l4`
- Golden test files added and passing

### Phase 5: Documentation ✅

Comprehensive documentation completed:

- Spec refreshed after postfix fix (commit 13041620)
- WHERE constraint documentation
- This status tracker

## Design Decisions Made

1. **Parameter names in patterns**: Users write `a plus b`, not `_ plus _`
2. **Underscores are conceptual**: Only used internally to represent pattern structure
3. **Pattern extraction via comparison**: Compare AppForm tokens against GIVEN params
4. **No AST/parser changes**: Existing structures already support this
5. **No implicit precedence**: Require parentheses/indentation for disambiguation
6. **Type-directed resolution**: Types help select correct function at call sites
7. **Leverages existing scanning**: Multi-pass infrastructure already in place
8. **A rule's own inputs shadow mixfix words in its body** (smucclaw/l4-ide#1076; decided by Claude 2026-11-22, pending Meng's review).
   Inside a rule, inside each clause of a rule written as clauses, and inside a rule under a `WHERE`, a name that is one of the rule's `GIVEN` inputs is that input and not a word of a mixfix rule.
   So `` `inc` `the day` `` is `inc` applied to the input `the day`, and not a postfix use of the rule ``the day n `days before` s`` on `inc`.
   The parser reads the body with those names in `shadowedWords` of its `MixfixHintRegistry`; the typechecker is unchanged.
   The line that defines a rule already did this (`mixfixRulesWrittenAs`).
   Not covered: names bound by a section `GIVEN`, a `LET`, a `GIVEN ... YIELD` function or a `CONSIDER` pattern, each of which would need the parser to know the binder's scope.
   Taken away: in a rule with an input called `plus`, ``1 `plus` 2`` is no longer a use of the rule ``a `plus` b``, and fails to parse.

## Key Insights from Discussion

1. **Backticks are for whitespace**: All identifiers can use backticks, not just functions
2. **Forward references work**: L4's scanning phase handles this already
3. **TDNR precedent**: L4 already uses type-directed name resolution
4. **Compositional mixfix**: Binary operators compose to create complex patterns

## Example Use Cases

### Infix

```l4
GIVEN a IS A Number, b IS A Number
_ `plus` _ MEANS a + b

3 `plus` 5  -- Result: 8
```

### Postfix

```l4
GIVEN amount IS A Number
_ `percent` MEANS amount / 100

50 `percent`  -- Result: 0.5
```

### Ternary

```l4
GIVEN lower IS A Number, value IS A Number, upper IS A Number
_ `<=` _ `<=` _ MEANS lower <= value AND value <= upper

0 `<=` 5 `<=` 10  -- Result: TRUE
```

### Complex Pattern

```l4
GIVEN person1 IS A Person, person2 IS A Person, child IS A Person
_ `copulated with` _ `to make` _ MEANS ...

alice `copulated with` bob `to make` charlie
```

## Key Commits

Major implementation milestones:

- `9078de56` - Support indentation-aware multiline mixfix
- `4ba6ff97` - Add parser mixfix hint pass
- `63269341` - Guard mixfix chains with hint registry
- `dc96f4c8` - Support WHERE-local postfix mixfix
- `2a02e44a` - Fix bare mixfix/postfix operators with variables
- `8269055a` - Allow bare identifiers for postfix mixfix operators
- `13041620` - Refresh mixfix docs after postfix fix
- `77dbf039` - Document WHERE vs LET constraint for mixfix operators

Merged via:

- PR #707 - mixfix-let-where
- PR #706 - mixfix-nix-fix
- PR #704 - mengwong/multiline-mixfix

## Related Files

Documentation:

- Spec: `doc/dev/specs/done/mixfix-operators.md`
- Implementation Plan: `doc/dev/specs/done/mixfix-implementation-plan.md`
- This Status Tracker: `doc/dev/specs/done/MIXFIX-STATUS.md`

Test Files:

- `jl4/examples/ok/mixfix-basic.l4`
- `jl4/examples/ok/mixfix-multiline.l4`
- `jl4/examples/ok/mixfix-over.l4`
- `jl4/examples/ok/mixfix-with-variables.l4`
- `jl4/examples/ok/nested-where-shadowed-multiword-mixfix.l4`
- `jl4/examples/not-ok/tc/mixfix-wrong-keyword.l4`

Implementation:

- Lexer: `jl4-core/src/L4/Lexer.hs`
- Syntax: `jl4-core/src/L4/Syntax.hs`
- Parser: `jl4-core/src/L4/Parser.hs`
- Type Checker: `jl4-core/src/L4/TypeCheck.hs`

## Summary

Mixfix operators are fully implemented and production-ready. The feature supports:

- Infix, postfix, and arbitrary mixfix patterns
- Multiline indentation-aware syntax
- WHERE-local operators
- Type-directed disambiguation
- Comprehensive error handling
- Full test coverage
