# The parity hunt — session log & reviewer's guide

A narrative companion to the key `mlir-review` commits below. The commit messages
say _what_ each fix does; this says _why the bugs existed_, _how they were found_,
_what was tried and rejected_, and _what is still open_. Read this first, then the
commits.

The counts below are of June and July 2026 and were not all measured again; the state in December 2026, for a reader who starts from `main`, is in [the compiled backend](../specs/as-built/ladder-and-compiled-backend.md).
Since October 2026 no answer is "byte-identical", because the service adds a field (`presumed`) that this backend does not; the values are equal.

| commit     | what                                                                                                           |
| ---------- | -------------------------------------------------------------------------------------------------------------- |
| `7c61c21f` | the hunt: curated `cases.json` across the corpus                                                               |
| `b2ac28f3` | Finding 2 — DATE-operand arithmetic crash (ABI split)                                                          |
| `692e0f0b` | same-arity overload collision (`Weekday of`)                                                                   |
| `a68195f2` | call-graph diagnostic propagation → prelude `go` collision                                                     |
| `8e33fbdc` | Finding 1 — bare-head param enrichment (fixes `factorial`)                                                     |
| `62f5f909` | bundle-wide L4 type map (clears #6; `is-a-weekday` compiles)                                                   |
| (lanes)    | three adversarial-workflow lanes, merged: #7 str-ordering + NUL, #8 fail-closed deontic, #10 EITHER `CONSIDER` |
| `198a1a38` | code-point STRINGLENGTH/INDEXOF/CHARAT/SUBSTRING (clears #12)                                                  |

Findings + matrices: [`coverage-report/PARITY-COVERAGE.md`](./coverage-report/PARITY-COVERAGE.md).
Per-item fix tracker: [`../specs/todo/mlir-parity-fixes.md`](../specs/todo/mlir-parity-fixes.md).

---

## Status ledger — fixed vs. open

Three states, because two would blur the most important distinction in this branch.
**🟡 is not 🔴 and it is not ✅**: the silent wrong answer is gone (the backend now
_refuses_ and routes to the jl4-service fallback, so a caller still gets the **right
answer**), but the backend still can't compile the construct natively. A 🟡 is safe to
ship; a 🔴 is not.

- ✅ **FIXED** — the WASM backend now computes the correct answer.
- 🟡 **FAIL-LOUD** — silent-wrong eliminated; correctly refuses (`supported: false`) and
  routes to fallback. Capability gap still open.
- 🔴 **OPEN** — still silently wrong, or untested.

| #   | Bug                                                                                                          | State | Where                                      | Guarded by                                                                                               |
| --- | ------------------------------------------------------------------------------------------------------------ | ----- | ------------------------------------------ | -------------------------------------------------------------------------------------------------------- |
| 1   | **DATE operand in `PLUS`/`MINUS`** → wasm crash (ABI split)                                                  | ✅    | `b2ac28f3` `lowerRatBinop`                 | `datetime-probe.cases.json` — **CI Tier-2**                                                              |
| 2   | **Same-arity top-level overloads** collapse → wrong body (`Weekday of`)                                      | ✅    | `692e0f0b` `symbolFor`                     | Haskell `same-arity overloads → distinct symbols`                                                        |
| 3   | **Lifted local helpers collapse** → `sum [2,3,4] == 3` **in the prelude**                                    | ✅    | `a68195f2` `localSymbolFor`                | `list-probe.cases.json` — **CI Tier-2** (+ Haskell)                                                      |
| 4   | **`emittedBodies` false self-collision** (untraced + `$trace` re-emit)                                       | ✅    | `a68195f2`                                 | Haskell (would spuriously refuse the corpus)                                                             |
| 5   | **Unsupported helper never reached its caller** (diagnostics discarded)                                      | ✅    | `a68195f2` `propagateDiagnostics`          | Haskell `unsupported helper → caller unsupported`                                                        |
| 6   | **`is-a-weekday`** — helper-result NUMBER comparison unclassifiable                                          | ✅    | `62f5f909` `funcL4Types`                   | `datetime-probe.cases.json` — **CI Tier-2** (+ Haskell)                                                  |
| 7   | **`britishcitizen5`** — ordered comparison on STRING-typed dates                                             | ✅    | `__l4_str_cmp` + synonym unfolding         | `britishcitizen5.cases.json` (5 cells) + `str-ordering-probe` — **CI Tier-2 candidate** (+ Haskell + JS) |
| 8   | **`ceo-performance-award`** — deontic, refuses; now differentially tested                                    | 🟡    | refuses honestly (2 real gaps)             | harness (refused-unsupported) + `.cases.json.pending` + Haskell                                          |
| 9   | **`factorial`** — bare-head param typed `{"type":"object"}` → returns `1`                                    | ✅    | `enrichParamTypes` (Export.hs)             | `desc.cases.json` — **CI Tier-2** (+ Haskell)                                                            |
| 10  | **`orchestrator` helpers** — `CONSIDER` ctor `RIGHT`/`LEFT` (EITHER) unresolved                              | ✅    | `either-consider` LEFT/RIGHT lowering      | `either-probe.cases.json` — **CI Tier-2** (+ Haskell)                                                    |
| 11  | **`mixfix-garden-path::tax-on`** — _exported_ same-arity collision                                           | 🟡    | **by design** (see below)                  | Haskell `overload collision → supported:false`                                                           |
| 12  | **STRINGLENGTH/INDEXOF/CHARAT/SUBSTRING** — UTF-16 code-unit semantics; SUBSTRING read arg 3 as an end index | ✅    | `198a1a38` (runtime code-point conversion) | `str-index-probe.cases.json` (+ JS unit tests)                                                           |
| 13  | **The reference moved and we didn't** — backticked constructor names, `"NOTHING"`, `{"JUST":[x]}`            | ✅    | `exprToDeonticParty` + runtime MAYBE wire  | 14 sweep cells (`test`, `deontic-{sale,seatbelt,breach}`) + JS unit test                                 |

**There are no remaining 🔴s.** Post-merge (all three lanes on the rebased branch) +
the #12 fix, the boards stand at:

- **CI Tier-2**: **97 byte-identical, 0 refused** (`test` 30 + `datetime-probe` 14 +
  `list-probe` 12 + `either-probe` 15 + `desc` 4 + `deontic-sale` 12 +
  `deontic-seatbelt` 7 + `deontic-breach` 3).
- **Extended sweep** (coverage.json corpus + list/either probes + the four
  coverage-report probes): **227 byte-identical, 0 differs, 0 wasm-error, 5 honest
  refusals** — `ceo-performance-award` (unextractable deontic, #8),
  `mixfix-garden-path::tax-on` (by design, #11), `orchestrator::evaluateClaim`
  (IO `POST` + unmarshallable return), and `provided-probe`/`deadline-probe`
  (fail-closed deontic extraction, pinned refusals). Haskell suite 47/47; JS runtime
  unit suite 89/89.

Every known divergence either computes correctly or refuses
honestly and routes to the fallback. (That claim is bounded by the corpus and the
curated cases — the thesis below explains why "no known reds" and "no reds" are
different statements.)

**#11 is deliberate, not a to-do.** An `@export`ed same-arity collision is genuinely
ambiguous at the JSON API (the caller cannot say which overload it meant), so it stays
`markUnsupported` on purpose. Disambiguating it would also desync `Schema.wasmSymbol`.

### The capability gaps behind the 🟡s

Each 🟡 refuses because of exactly one missing capability. None of them is a
correctness bug any more — they are unimplemented features that the backend now has the
good manners to admit to.

- ~~**Bundle-wide L4 return-type map** → clears #6.~~ **Done** (`62f5f909`): the
  typechecker's substituted `EntityInfo` is projected to `funcL4Types` (checked type per
  `Unique`, bundle-wide), and `classifyOperand` resolves any `App` operand through the
  callee's result type — guarded by `classifyGroundType`, which trusts only builtin
  scalar heads so a polymorphic return slot (a tyvar is syntactically a nullary `TyApp`)
  can never classify as a raw-f64 comparison key.
- **A string-ordering runtime builtin** → clears #7.
- **~~Event-shaped deontic `cases.json`~~ → #8 was BOTH a test gap and a code gap.**
  Investigated (see "Ledger #8 resolved" below): `ceo-performance-award`'s exported
  `Eligible Service Requirement` refuses for **two** real reasons, not a missing test.
  (a) call-graph propagation from helper `Musk In Eligible Service` (an enum-EQUALS on a
  record projection whose type the lowering can't resolve — ledger-#6 family), and,
  more fundamentally, (b) `extractDeonticContract` returns `Nothing` because
  `exprToGuard` can't represent an **IF guard that is a helper-call application**
  (`Forfeiture Applies award state`) and `deontonToContract` **silently drops the
  action's `PROVIDED` guard**. Interpreting it would risk a wrong answer, so it MUST
  keep refusing. The lane's fix makes that refusal **loud and structural** at
  schema-build time (a deontic function with a null contract is now `supported:false`),
  closing a latent `supported:true`-with-null-contract landmine; curated
  branch-crossing cases are validated against jl4-service and parked in
  `jl4/examples/legal/ceo-performance-award.cases.json.pending` to gate the future fix.
- ~~**`CONSIDER` constructor resolution for `RIGHT`/`LEFT`** → clears #10.~~ **Done**
  (branch `mlir-fix/either-consider`): `EITHER a b` is a payload-CARRYING builtin ADT
  (prelude: `x IS AN EITHER a b`), not a nullary enum, so `testPatternTy` refused its
  `RIGHT`/`LEFT` constructor patterns ("could not be resolved to an enum tag"). Fix
  represents `EITHER` exactly like `MAYBE` — a 2-slot `[tag, payload]` record, `LEFT`
  tagged `0.0`, `RIGHT` `1.0` — and wires `LEFT`/`RIGHT` through the three CONSIDER
  choke points: construction (`lowerExpr` App, mirroring `JUST`), tag test
  (`testPatternTy`, `RIGHT`≡`JUST`-tag, `LEFT`≡`NOTHING`-tag), and payload bind
  (`bindPatternTy`, slot 1). The arity-1 string dispatch fires **only** for the builtin:
  a user-declared `LEFT`/`RIGHT` constructor is caught earlier by `lookupRecordFields`/
  `lookupEnumTag`. `orchestrator`'s four helpers (`isViolation`, `getConfidence`,
  `getAllTests`, `extractText`) now compile cleanly; `evaluateClaim` **still refuses**,
  but its reason chain is now purely the legitimate IO one (`depends on
'callClaudeWithKey' … POST (IO) not supported`) — the 18 `RIGHT`/`LEFT` enum-tag
  diagnostics are gone. Guarded by `either-probe.cases.json` (**15/15 byte-identical**,
  branch-crossing LEFT/RIGHT + payloads distinct from tags; NUMBER/STRING/BOOLEAN/LIST
  payloads + a nested CONSIDER mirroring `extractText`) and the Haskell test
  `EITHER CONSIDER → supported dispatch`.
- **#10 shadow hardening** (same branch, post-refutation): the original #10
  claimed the arity-1 `LEFT`/`RIGHT` string dispatch could fire only for the
  builtin because "a user-declared constructor would be caught earlier by
  `lookupRecordFields`/`lookupEnumTag`". That lookup-first ordering existed only
  in the CONSTRUCTION path (`lowerExpr`), **not** in `testPatternTy`/
  `bindPatternTy`, which checked the string name FIRST. So a user
  `DECLARE Rev IS ONE OF RIGHT HAS rv …; LEFT HAS lv …` destructured in a
  CONSIDER read the user's bare-tag value through the builtin `[tag, payload]`
  slot layout → **silent wrong at `supported:true`** (jl4-service
  `rev-dispatch(5)=1005`; buggy WASM `-995`). Fix: (1) `isUserConstructor`
  gives user records/enums priority over the builtin JUST/NOTHING/LEFT/RIGHT/
  EMPTY string cases in `testPatternTy` **and** `bindPatternTy`, mirroring
  construction; (2) because construction lowers an enum-with-data / record
  constructor to a **bare tag with no payload slot** (the `lookupEnumTag` arm
  discards its argument), destructuring one in a CONSIDER is fundamentally
  unsound, so any arity ≥ 1 user constructor pattern now **REFUSES**
  (`supported:false` → routes to the reference evaluator) rather than compute.
  Nullary user-enum patterns (arity 0) are untouched and still dispatch by tag.
  No existing fixture uses enum-with-data, so the full corpus is unchanged
  (**104 byte-identical, 0 differs**). Guarded by the Haskell test
  `user LEFT/RIGHT enum → supported:false` and the committed adversarial
  fixtures `either-shadow.l4` / `either-shadow2.l4` (kept out of the gated
  corpus — they refuse entirely, which is the correct outcome).
- **#10 shadow re-verification** (post-second-refutation): re-ran the exact
  refutation repros against HEAD `b07cc082`. `either-shadow::rev-dispatch`
  and `either-shadow2::thing-dispatch` now both **refused-unsupported**
  (route to the reference evaluator → correct answer 1005/1042), no longer a
  `differs`. `either-probe` (15/15) and the genuine-EITHER adversarial suite
  `either-adv.l4` (order-swap, payload-compared-after-bind, payload==tag-const,
  nested EITHER-of-EITHER; all branch-crossing) are **byte-identical**. Haskell
  `cabal test jl4-mlir` = **35/35**. The assigned blocker is resolved.
- ✅ **RESOLVED — enum-with-data ABI return silent-wrong (pre-existing, NOT
  ledger #10, fixed fail-closed in this lane).** The probe `either-ret.l4`
  (`GIVETH A Rev` where `Rev IS ONE OF RIGHT HAS rv …; LEFT HAS lv …`, returned
  across the ABI) was a `differs` at `supported:true`: jl4-service returns
  `{RIGHT:{rv:5}}`, WASM returned the bare tag `0`. Root cause is the
  CONSTRUCTION `lookupEnumTag` arm (`Lower.hs` ~1849–1851) that lowers an
  enum-with-data constructor to a bare f64 tag, **discarding the payload** —
  this arm dates to the initial jl4-mlir commit `13dd5419` (Apr 2026) and is
  UNCHANGED by ledger #10. A Lo/Hi-named control reproduces the identical
  `differs`, so the divergence is **name-agnostic** (not a LEFT/RIGHT collision)
  and affects ALL enum-with-data returns. **Fix:** the earlier "blocked because
  `EnumInfo` can't distinguish enum-with-data from nullary" claim was wrong — no
  `EnumInfo` change is needed. **First cut (commit `8ab7b531`) was REFUTED as
  too narrow** — it keyed the refusal on the _syntactic_ GIVETH head type
  (`givethTypeName`/`isDataEnum` in `lowerDecide`), which misses every
  enum-with-data that is not the bare written return type: a RECORD field of
  enum-with-data (`Wrapper HAS inner IS A Rev`), a `MAYBE`/`LIST OF`
  enum-with-data, and an INFERRED return with no `GIVETH` at all — all four
  crossed the ABI at `supported:true` and lost their payload (raw pointer bits
  / `{"JUST":[0]}` / bare tag).
  **Corrected fix (this pass) raises the guard to the altitude where it is
  actually decidable — `buildExport` in `Schema.hs`.** The JS runtime decodes a
  WASM return either from `returnSchema` (records/enums/lists/optionals whose
  parts are all decodable) or, for a plain scalar, from the display `returnType`
  string. `typeToRetSchema` **already** returns `Nothing` for an enum-with-data
  and propagates that `Nothing` up through any enclosing record/list/optional.
  So the guard is now: a non-deontic `@export` whose (Forall/Fun-peeled)
  `exportReturnType` yields `typeToRetSchema = Nothing` ships `supported:false`
  with `unmarshallableReturnReason`. This keys on the ENRICHED return type, so
  inferred returns and nested enum-with-data are all caught. The old
  `dataEnums`/`isDataEnum`/`givethTypeName`/`dataEnumReturnReason` machinery is
  **removed** (fully subsumed). **Nullary-enum returns, scalar records, and
  lists of scalars/nullary-enums are UNTOUCHED** (they still produce a schema)
  and stay byte-identical (Colour/Pair/NUMBER/`LIST Colour` controls all verified
  `supported:true`). Fixtures `either-ret-record`, `either-ret-maybe`,
  `either-ret-inferred` capture the four refuted probes; all refuse. Guarded by
  four Haskell tests (the original `enum-with-data return` plus record-of /
  MAYBE / inferred variants); `cabal test jl4-mlir` = **39/39**. Fixtures parity
  (`test/fixtures/*.l4`) = **122 byte-identical, 7 refused, 0 differs, 0
  wasm-error — PARITY OK**. (The 3 refusal fixtures' `*.cases.json`, which
  curated compute-inputs for functions that correctly refuse, were removed —
  they tripped the corpus-collapse guard by design.)

---

## The thesis

**Compile-coverage overstates readiness.** The sweep in `coverage-report/FINDINGS.md`
asks "does this file lower cleanly?" (`supported: true`). Drop-in replacement asks a
strictly stronger question: "does it return _jl4-service's answer_?" Every bug below
lived in a file the sweep rated **`clean`**. A function can lower cleanly, report
`supported: true`, and be wrong.

**The adversary is trivial-input masking.** The harness auto-generates arguments when
a file has no curated `cases.json` (number→`1`, bool→`true`, string→`"x"`, enum[0]).
Those defaults land _precisely_ on the values where broken code coincides with correct
code. This is not a coincidence — it is a selection effect, and it recurred in **every
single** bug:

| bug                  | what masked it                                                                                        |
| -------------------- | ----------------------------------------------------------------------------------------------------- |
| `factorial`          | `factorial 0 == factorial 1 == 1`; the backend returns `1` for _all_ x                                |
| DATE arithmetic      | a date param generates to `"x"`, which jl4-service _also_ rejects → looked like a benign `both-error` |
| prelude `sum`        | `sum [1,1,1] == count [1,1,1] == 3` — the broken body agrees on 1s                                    |
| `is British citizen` | the one generated input happened to expect the FALSE the broken helper always returns                 |

**Methodological consequence:** a green parity matrix means nothing without
branch-crossing curated inputs. Every `cases.json` added in this branch deliberately
picks values that separate the branches — and `list-probe.cases.json` carries a comment
saying so, because the obvious "simplify the test data" cleanup would silently
re-hide the bug.

---

## Two root causes, four manifestations

The four bugs are not four independent defects. They collapse to **two** root causes.

### Root cause A — the f64 ABI erases types (Finding 2)

Everything crosses the wasm boundary as `f64`, but an `f64` means different things in
different subsystems: a NUMBER is a **rational-pool handle** (an _index_, not a value);
a DATE is a **raw day-serial** (a value). `lowerRatBinop` lowered `PLUS`/`MINUS` on
_any_ operands to the generic rational ops, which unbox their args — so a date serial
got used as a pool index. `ratPool.get(serial) → undefined → .num` → crash.

The fix bridges the two representations (`__l4_date_serial` / `__l4_date_from_serial`),
which is why it has to know that `date − date` is a NUMBER (a day count) while
`date + n` is a DATE. Comparison needed no fix: DATE → `arith.cmpf` on the raw serial
is already correct.

### Root cause B — symbols are mangled by **arity only** (Findings 3 + the overload bug)

`dedupAndSynthExterns` mangles a function to `name__$arity`. Two _different_ functions
that share a name and an arity therefore collapse onto **one wasm symbol**; the dedup
keeps the first body and silently drops the rest. This one root cause produced **three**
distinct manifestations, which is why it's worth naming:

1. **Top-level ad-hoc overloads** (`692e0f0b`). `daydate`'s `Weekday of` has NUMBER and
   DATE overloads, both arity 1. They collapsed; the NUMBER body (`days MOD 7`) ran on a
   raw-serial date → `is-a-weekday` crashed.
2. **Lambda-lifted local helpers** (`a68195f2`) — _by far the worst_. Local helper names
   are **scoped in L4 but flat once lifted** to a top-level `func.func`. The prelude
   defines **ten** separate recursive helpers named `go`. Every arity-2 one became the
   bare symbol `go`; `count`'s body won. So the **standard library's `sum` returned the
   list length** (`sum [2,3,4]` → `3`) and `product` returned length+1 — at
   `supported: true`.
3. **A false positive in the collision detector itself.** `emittedBodies` keyed on
   `(symbol, arity)`, but a lifted helper legitimately reaches `lowerDecide` _twice_
   (once for the untraced body, once for the `$trace` clone). It reported that benign
   re-emission as a collision _with itself_.

The unified fix: the typechecker already gives every definition a distinct `Unique`, and
a `Ref` shares its `Def`'s unique. So **disambiguate by `Unique`, not by name** —
`symbolFor` / `localSymbolFor` / `emittedBodies` all key on it, and definition + every
call site agree automatically.

---

## Finding 3 is really about a _broken feedback path_

Worth dwelling on, because it's the most transferable lesson.

The backend **already knew** about manifestations (2) and (3), and about
`britishcitizen5`. It raised the diagnostics. It then **threw them away**:
`markUnsupported` keys a diagnostic on the _enclosing_ function, but
`Schema.applyDiagnostics` only downgrades entries in `bundleExports`. A helper is not an
export — so the diagnostic was dropped, the exported caller stayed `supported: true`,
and the helper's fail-closed `0.0`/FALSE surfaced as a **wrong answer** instead of a
refusal.

That is worse than not detecting the bug at all: a refusal routes to the fallback and
the user still gets a correct answer, whereas a dropped diagnostic converts a caught
bug into a silent one. **A detector whose output is discarded is not a detector.** Any
future `markUnsupported`-style mechanism should be checked for a live path all the way
to something the user can observe.

---

## Things I tried that did **not** pan out (don't redo these)

- **Hypothesis: `ASSUME` / implicit-`ASSUME` params share the `factorial` bug.** I
  predicted the schema would mis-type them too. **Refuted** — 18/18 byte-identical at
  threshold-crossing inputs (`assume-as-given.cases.json`,
  `implicit-assume-test.cases.json`). `factorial` is specifically the **bare-head
  positional param** path (`DECIDE foo x IS` with no `GIVEN`), the only such example in
  the corpus. Its scope is narrow; don't go looking for an "untyped param" iceberg.
- **Design trap: suffixing symbols with the `Unique`'s `Int`.** Tempting, but
  `Unique.unique :: Int` is only unique _per module_ (there's a separate `moduleUri`
  field), so two modules could collide on the suffix. Used a **per-group index**
  (`__ov0`, `__ov1`) / a **monotonic counter** (`__loc0`, `__loc1`) instead.
- **Design trap: disambiguating exported overloads too.** `Schema.wasmSymbol` computes
  export symbols _independently_ and knows nothing about mangling — renaming an export
  would desync the schema from the wasm. Groups containing an `@export` member are
  therefore left colliding and stay `markUnsupported` (an exported same-arity collision
  is genuinely ambiguous at the JSON API anyway). This is also why the pre-existing
  `testOverloadCollisionUnsupported` still passes unchanged.
- **`d MODULO 7` on a DATE** is a jl4-core _type error_ — the library always bridges via
  `DATE_SERIAL`/`Day`. So the MODULO-boxing path in the date fix is unreachable from
  valid L4. Don't "fix" it.

---

## The one number that went _down_, on purpose

`byte-identical` **130 → 128**. Those two cells are `britishcitizen5::is-British-citizen`,
which now **refuses**. It stores dates as STRINGs and compares them with `GREATER THAN`
in a helper; there is no string-ordering builtin, so that helper was already flagged and
returning a hardcoded FALSE. The export shipped on top of it and was byte-identical only
because the single generated input happened to expect FALSE.

**A truthful refusal beats a lucky right answer** — a refusal routes to the fallback
evaluator and the user gets the right answer anyway. Do not read this as a regression,
and do not "recover" those two cells by reverting propagation.

---

## Still open — in priority order

See the status ledger at the top for the full picture; this is the recommended order of
attack.

1. ~~🔴 **`factorial`** (ledger #9)~~ — **✅ FIXED** by `enrichParamTypes` (L4.Export),
   the parameter-side sibling of `enrichReturnTypes`: a bare-head param with no GIVEN gets
   its type from the typechecker's inferred `Fun` type (positional zip against the leading
   given/head params; ASSUME-appended params are untouched; `InfVar`-containing types are
   left alone rather than baked into the schema as a differently-shaped lie). Schema now
   says `{"type":"number"}`, `marshalArg` builds a real rational handle, `factorial 5 =
120`. `desc.l4` is now in the **CI Tier-2 corpus**; its former-xfail `desc.cases.json`
   is 4/4 byte-identical. With this, **no known silent wrong answers remain**.
2. ~~🟡 **Bundle-wide L4 return-type map** (clears ledger #6)~~ — **✅ FIXED** by
   `funcL4Types` (`62f5f909`): the typechecker's substituted `EntityInfo`, projected to
   a `Map Unique (Type' Resolved)` covering every known term across the bundle.
   `classifyOperand` resolves an `App` operand through the callee's result type
   (`resultTypeAtArity`: saturated `Fun` → its return; partial application refuses),
   classified by `classifyGroundType` — a closed set of builtin scalar heads
   (NUMBER/STRING/BOOLEAN/DATE/TIME), because an entity's recorded type is the
   definition's _generic_ type and a type-variable return slot must not be trusted as a
   raw-f64 comparison key (that would be a silent wrong answer on `LIST OF a -> a`
   helpers at NUMBER instantiations; the rewritten Haskell test
   `tyvar-return cmp → supported:false` pins this). `is-a-weekday` now compiles
   natively: 3/3 byte-identical on branch-crossing dates (Mon/Sat/Sun) newly added to
   `datetime-probe.cases.json` (CI Tier-2). Tier-2 65+1 → **68+0**; extended corpus
   130+6 → **133 byte-identical, 5 refused**. Enum/record helper results still refuse
   (conservative) — widen `classifyGroundType` only with a way to tell a tyvar from a
   nullary type constructor.
3. ~~🟡 **String-ordering runtime builtin** (clears ledger #7)~~ — **✅ FIXED**.
   `__l4_str_cmp` (runtime, `jl4-runtime.mjs`) compares pooled strings
   lexicographically by Unicode **code point** — iterating `codePointAt`, NOT
   JS-native `<` (which orders UTF-16 code **units** and disagrees for
   astral-plane chars). Declared in `Runtime/Builtins.hs`; `lowerCmp`'s
   `CmpString` ordered arm now routes through it and re-applies the source
   predicate against `0.0`, exactly like `CmpNumber`/`__l4_rat_cmp`. The
   reference was pinned empirically first: jl4-service returns
   `"banana" > "apple" = true` even for a param typed `DECLARE Date IS A STRING`
   — i.e. it does **string** comparison and ignores the schema's `format:date`
   hint. The unicode trap (`"😀"` U+1F600 vs `""` U+E000 → code-point `+1`,
   code-unit `-1`) is pinned by both JS unit tests and the differential gate
   (`str-ordering-probe.cases.json`).

   Wiring `str_cmp` **exposed two latent bugs** that had been masked while
   `britishcitizen5` refused wholesale (a refusal routes to the fallback; a
   compiled export does not):

   - **Marshalling.** jl4-core's `typeToParameter` matches primitive type
     **names** (`date`) before consulting the declares table, so a userland
     `DECLARE Date IS A STRING` was schema'd `format:date` and the runtime's
     `marshalArg` parsed the input into a DATE **serial** — which `str_cmp`
     then read as a garbage pointer. Fixed WASM-side in `Schema.hs`
     (`unfoldSynonymType`): a `SynonymDecl` param is resolved to its underlying
     type **before** `typeToParameter` runs, so `Date` → `{"type":"string"}`
     and `marshalArg` writes a real string. Genuine builtin DATE is not a
     `SynonymDecl`, so it keeps `format:date` + serial marshalling
     (datetime-probe stays byte-identical).
   - **Classification.** The lowering **erases** synonym decls, so a comparison
     operand recovered from `bindingL4Types` arrived as an opaque `TyApp Place`
     head and `classifyL4Type` mis-read it as `CmpOther` → a raw `arith.cmpf`
     on string **pointers** (`"Gibraltar" == "Gibraltar"` → FALSE; also a
     latent handle-compare bug for NUMBER synonyms). Fixed with a
     `typeSynonyms` map on `LowerState` (`collectTypeSynonyms`) that
     `classifyOperand` unfolds through before classifying: `Place`/`Date`
     → STRING → `CmpString` → `__l4_str_eq`/`__l4_str_cmp`.

   Result: all **5** curated `britishcitizen5::is-British-citizen` cells (born
   before / **exactly on** / after each of the two date thresholds, UK and
   Gibraltar qualifying-territory paths) are byte-identical; Tier-2 stays 68+0.

4. ✅ **Ledger #8 investigated + honest-refusal fix landed** (see below) —
   `ceo-performance-award` is now differentially exercised by the harness (it refuses)
   and by a Haskell regression test; its two real gaps are documented and gated by
   `ceo-performance-award.cases.json.pending`.

### Ledger #8 resolved — `ceo-performance-award::Eligible Service Requirement`

**It was a code gap, not (only) a test gap.** The extended corpus flagged this export as
`refused-unsupported`, contradicting the coverage.json "clean". Root cause, established by
compiling the file and reading the emitted `.schema.json`:

1. **Incidental** — call-graph propagation from helper `Musk In Eligible Service`, which
   does `award state's Musk Service Status EQUALS Chief Executive Officer` (enum EQUALS on
   a record projection). `classifyOperand` can't resolve the projection's type, so
   `lowerCmp` refuses (ledger-#6 family, correct fail-closed). This is what currently
   downgrades the export.
2. **Fundamental** — `extractDeonticContract` (`Schema.hs`) returns `Nothing`, so the
   export has `isDeontic:true` but **no `deonticContract` tree**. Reasons: the top-level
   `IF` guard is a **helper-call application** (`Forfeiture Applies award state`) that
   `exprToGuard` doesn't represent (it handles only operators / projections / nullary
   vars → `Nothing`), and the maintain-service action carries a **`PROVIDED` guard** that
   `deontonToContract` **silently drops** (it never reads `action.provided`). Either would
   make an interpreted answer wrong.

Because interpreting this contract would risk a **silent wrong answer** (dropped `PROVIDED`
guard), the function MUST keep refusing — this is Outcome B under the refuse-vs-silent-wrong
bias. **The lane's change makes the refusal loud and structural** instead of an incidental,
maskable side-effect: `mkFunctionExport` now sets `supported:false` with a clear
DEONTIC-extraction reason whenever `isDeontic && deonticContract == Nothing`, and
`applyDiagnostics` **preserves** that reason (prepends it) rather than overwriting it with
the lowering diagnostics. This closes a latent landmine — had someone fixed gap (1) alone,
the export would otherwise have flipped to `supported:true` with a null contract and thrown
only at evaluate time.

Verification: `cabal test jl4-mlir` 34/34 (new: `deontic unextractable contract →
supported:false`). The 3 deontic fixtures (sale/seatbelt/breach) still extract non-null
contracts and stay `supported:true`. Harness (`--port 9931`) over
`ceo-performance-award + deontic-sale + deontic-seatbelt + deontic-breach`:
**8 byte-identical, 1 refused-unsupported, PARITY OK (0 parityFails).** Branch-crossing
cases (all three top-level branches: MUST-maintain / MAY-vest-immediately / MUST-forfeit)
were validated live against jl4-service and parked in
`jl4/examples/legal/ceo-performance-award.cases.json.pending` — **not** a live
`.cases.json`, because a curated cell for a refusing function would trip the harness's
partial-corpus-collapse guard. A full future fix (represent helper-call IF guards + carry
`PROVIDED`/`EXACTLY`) should additionally add fielded-action fulfilled/breach sequences —
but note those need a jl4-service events-codegen fix too: `CodeGen.hs:431`
(`fnLiteralToL4ExprWithType`) can't encode a sum-type-with-fields action
(`maintain eligible service status <Service Status>`), rendering it as the invalid
`Award Action WITH <ctor> IS …`.

### Ledger #12 — the out-of-lane silent-wrong: index-carrying string builtins

Found by a lane's hunter but outside every lane's scope, and left standing at the
merge as the last known 🔴-class defect — fixed in `198a1a38` rather than shipped.
The four index-carrying string intrinsics (`__l4_string_length`, `__l4_index_of`,
`__l4_char_at`, `__l4_substring`) used JS-native string ops, which count UTF-16
code **units**; jl4-service is `Data.Text`, which counts Unicode code **points**.
Every astral-plane character (≥ U+10000 — any emoji) made the two silently disagree
at `supported:true`: `STRINGLENGTH "😀"` returned 2, `INDEXOF`/`CHARAT` reported
unit offsets (CHARAT could return **half a surrogate pair**), and slicing could cut
an emoji in two. `SUBSTRING` was worse — it read its third argument as an end index
(JS `.substring` semantics) where the reference is
`Text.take len (Text.drop start s)`: wrong for any `start > 0` on **pure ASCII**
(`SUBSTRING "hello" 1 3` → `"el"`, service says `"ell"`). All four now convert
through code points; `str-index-probe.{l4,cases.json}` pins the whole matrix
(26/26 byte-identical) alongside intrinsic-level JS unit tests.

### Ledger #13 — the reference moved while the lane was away

Found by re-running the sweep after merging ~6 weeks of `unstable` into the lane.
The merge compiled clean, every Haskell suite passed, and the sweep still came
back **213 byte-identical / 14 differs** against a board that had read 227/0.

The merge changed **no file under `jl4-mlir/`**. `a9caf2f6` (PR #162) changed
`jl4-service`, and `jl4-service` **is** the reference. Three deliberate changes,
for the reason that commit states outright — _"It was handing out a schema its
responses fail."_

| surface          | before (what we still emitted) | after (the reference today) |
| ---------------- | ------------------------------ | --------------------------- |
| constructor name | `` `the seller` ``             | `the seller`                |
| `MAYBE` empty    | `"NOTHING"`                    | `null`                      |
| `MAYBE` present  | `{"JUST":["x"]}`               | `"x"`                       |

Each is a **silent wrong answer at `supported: true`** — the exact failure this
whole lane exists to eliminate — and the backtick one is worse than cosmetic: the
service declares the un-backticked spelling in its own `returnSchema` enum, so a
caller validating our response against our own schema would reject it. `"NOTHING"`
is the same bug as ledger #12 in a different coat: a value indistinguishable from
a genuine string answer, which is precisely what `MAYBE STRING` exists to prevent.

**The party/action asymmetry is deliberate — do not "clean it up".**
_(Retired 2026-10-13: the reference now spells the action plain too; see the dated
note at the end of this ledger entry. The text below is what was true, and what
the sweep measured, until then.)_ On the same
wire object the reference spelled the party plain and the action backticked:

```json
{ "OBLIGATION": { "party": "the seller", "action": "`deliver the goods`" } }
```

They came from different places. The party is evaluated to a constructor VALUE
and printed by `Backend.Jl4.constructorText`; the action is an unevaluated `Name`
printed by `prettyLayout` (`jl4-service`'s `serializeRAction`, as `ValueLazyJSON`'s
`obligationAction .= prettyLayout action` still does). Both
spellings were measured byte-identical against a live service. Harmonising them
in this backend alone — in either direction — re-breaks half the cells: that is
what the warning meant, and it is a statement about copying the reference, not a
ruling that the reference should spell one name two ways.

**And a literal party splits the same way a parameter party already did.**
_(Also retired 2026-10-13, below.)_ The
sweep only revealed this on the second pass, by _reversing_ the two remaining
failures: unobserved (empty event stream), the reference printed the unevaluated
expression and the backticks survived; observed, it printed the constructor value
and they did not. The comment at that site used to assert literal parties "print
identically either way" — true before `a9caf2f6`, false after, and believed until
the harness contradicted it. `deonticSourceSpelling` reconstructed the source form
rather than storing both spellings in the schema.

Restored: **227 byte-identical, 0 differs, 5 honest refusals, `PARITY OK`**, with
the trace sub-matrix at 62/165 — the figure this document already predicted.

The general lesson for this lane: **a backend whose correctness is defined
differentially has no such thing as a quiet merge.** `cabal build` and every
golden in the repo were green while three wire surfaces were wrong, because
nothing in the Haskell test suite compares us to the reference — only the sweep
does. Re-run the sweep after every resync, not after every `jl4-mlir` change.

**2026-10-13 — the reference stopped spelling one name two ways, and this backend
followed.** `jl4-service` printed `OBLIGATION.party`, `OBLIGATION.action`,
`BREACH.obligationAction` and `BREACH.failures[].action` with `prettyLayout` (L4
source, so a name with a space came back in backticks), beside `eventParty`,
`eventAction` and `obligatedParty` from `constructorText` (the plain name). A client
that asked whether the party who acted was the party who was obliged, by comparing
`eventParty` with `party`, got a false no for `the seller`. The service now spells a
bare party or action name plain in all of them (`Backend.Jl4.partyText`,
`actionText`; an action name the rule does not declare, a binder, is a bare name too;
an action that carries a value, an action given by a `GIVEN`, or a party that is
more than a name, is still rule source). The warning above is best read as not to harmonise this
backend alone.

| field                                                                      | reference before          | reference now       |
| -------------------------------------------------------------------------- | ------------------------- | ------------------- |
| `OBLIGATION.party`                                                         | `` `the seller` ``        | `the seller`        |
| `OBLIGATION.action`, `BREACH.obligationAction`, `BREACH.failures[].action` | `` `deliver the goods` `` | `deliver the goods` |

This backend changed with it: `patternToDeonticExpr` bakes a bare action as its plain
name, and `deonticObligationToWire` no longer re-adds backticks to an unobserved
literal party (`deonticSourceSpelling` is gone). The schema now tags a bare name
apart from rule source with a sibling key of the obligation (`partyKind` /
`actionKind` = `"name"`, `DEName`); `party` and `action` stay plain strings, so a
runtime that predates the key reads the bundle correctly. The trace's source text
backticks a tagged spaced name and leaves `pay 100` alone; a bundle compiled
before the key holds none, and the runtime prints its literals as given. The
party of an explicit `BREACH BY` is told the same way, by a `byKind` key on the
breach node: the answer's `party` stays plain, and the trace's source text
backticks the tagged name as it does an obligation's.
Measured on the CI Tier-2 corpus
(`pr-checks.yml`, `jl4-mlir-parity-full`, 9 files): unstable service and unstable
backend, **120 comparisons, 0 differs**; fixed service and unstable backend, **109
and 11 differs**, exactly the four fields in the table above (11 cells, 10
distinct (service, WASM) pairs: 8 cells in `deontic-sale`, 3 in `deontic-seatbelt`);
fixed service and this backend, **120 comparisons, 0 differs, `PARITY OK`**. Every
one of the 120 is classified `value-equal`, not `byte-identical`, before and after:
the service's envelope carries `contents.presumed` and `wrapEvaluationEnvelope`
does not write it, so the bytes differ whatever the answer. The 227 board of
`coverage-report/PARITY-COVERAGE.md` is stale for that reason, and this re-measure
covered 9 of its 38 files. CI runs this sweep only when `jl4-mlir/**` changes, and with
`continue-on-error: true`, so a red one would not have blocked the service change.

### Out-of-lane asymmetries — noted, triaged, not chased

Catalogued during the lanes' hunts; none is a silent wrong answer at
`supported:true`. Tracked with detail in
[`../specs/todo/mlir-parity-fixes.md`](../specs/todo/mlir-parity-fixes.md):

- **Lone surrogate in input JSON** — service 400s; WASM substitutes U+FFFD and
  answers. Loud-vs-lossy input-validation gap, not a computed divergence.
- **Fractional NUMBER as string index** — reference floors; WASM's `numToInt`
  throws loudly. Fail-loud, never wrong.
- **Empty-needle `REPLACE`** — `Data.Text.replace` errors on an empty needle
  (service 5xx); JS `split/join` intersperses. Divergent error-shape, service errors
  first.
- **`trace=full` NUL rendering** — trace envelopes differ on embedded NUL; the
  trace sub-matrix is not a gate (62/165 trace-identical is expected, the JS trace
  pool is a one-node stub).
- **§-section first-export drop** — explained and gone (2027-01-02, legalese/l4-ide#1747).
  It had nothing to do with the `§`: the probes wrote `@export` between the `GIVETH`
  and the `DECIDE`, where it went to the next rule, so the first rule was never
  exported. An `@export` goes above the `GIVEN`; in the other place it now draws a
  warning. The two string probes are written that way and have lost their sacrificial
  export. Checked with `l4 list-exports`; the harness was not run again.
- **Invalid-enum event party (deontic)** — service 422s an event whose party fails
  enum validation; the WASM interpreter fabricates a residual OBLIGATION. The one
  remaining fabricate-vs-refuse gap in the deontic path.
- **Scalar-name-colliding user types** — a user `DECLARE` whose name collides with
  a scalar builtin confuses schema typing (pre-existing, service-side too).

### 2026-09-15 — the blame list added four keys to the breach wire; harness NOT re-run

`legalese/l4-ide` `every/blame-set` (R-T3, EVERY-EACH-QUANTIFIER-SPEC §6.1) made a breach carry a
non-empty list of FAILURES, each with its own detail (per-entry detail and no dedup RULED the same
day, applied by the adversarial pass). jl4-service's `serializeBreachReason` now emits, beside the
scalars (which describe the anchoring failure; `obligatedParty` used to be dropped), the arrays
`obligatedParties` / `parties` (every party named, in order, with duplicates), `failures` (one
object per failed obligation) and `anchor` (the anchor's index). The runtime mirrors all of them
(`deonticBreachToWire`, `deonticEvaluatedParty`): this runtime models one obligation at a time, so
its arrays are always the singleton of the scalar's failure and `anchor` is 0, and `obligatedParty`
is rendered as the reference renders an EVALUATED party (record tagged with its type name;
constructor plain), because the reference normalises the breach before serializing it. An
`explicit` breach naming nobody has `parties: []` (not `null`). The pure unit tests
(`jl4-runtime.test.mjs`, 89 pass) pin the new shape; **the full differential harness was not run
on that branch** — it runs in CI only on `jl4-mlir/**` changes and is advisory — so the
`deontic-seatbelt` deadline-missed cell is the first thing to re-check on the next sweep. If it
differs, the likely cause is the obligated-party rendering, not the arrays.

## What a reviewer should actually check

- The propagation is **sound but conservative**: it flags an export that _transitively_
  reaches _any_ diagnosed function. It cannot know that a collided symbol happened to
  resolve to the _right_ body for _this_ caller. That's why fixing the collisions (which
  removes the diagnostics at the source) was a **prerequisite** for propagation — without
  it, `test.l4`'s `order-total` inherited a phantom refusal through the merged `go` node.
  Verify the ordering holds: no collision ⇒ no diagnostic ⇒ no refusal.
- `propagateDiagnostics` BFSes the **reversed** call graph with a visited set, so
  self-recursion and mutual recursion terminate. A function that is its own ancestor does
  not get a propagated copy of its own reason.
- The guard is real: `list-probe` is **12/12 byte-identical** here and **7/12 differs on
  the pre-fix build**. If you want to see the bug, `git stash` `Lower.hs` and re-run it.
