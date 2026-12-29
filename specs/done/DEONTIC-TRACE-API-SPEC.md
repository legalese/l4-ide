# Deontic Evaluation via the Existing `/evaluation` Endpoint

Status, checked 2026-12-29 against `unstable` 3e958e4345: built, and then removed, on `unstable` (2026-12-05) and on `main`: a request no longer takes `startTime` and `events`, and a contract rule marked `@export` is refused (`check/export-deontic-type`).
In a file `#TRACE` runs a contract against events, on both.
On `unstable` the service can keep a running contract instead: `../proposals/OPERATIONAL-LOWERING-SPEC.md` §3.

**Status (older):** Proposal
**Date:** 2026-02-22
**Related:** [JL4-SERVICE-SPEC](../done/JL4-SERVICE-SPEC.md), [STATE-GRAPH-REST-API-IMPLEMENTATION](../done/STATE-GRAPH-REST-API-IMPLEMENTATION.md), [BOUNDED-DEONTICS-SPEC](../todo/BOUNDED-DEONTICS-SPEC.md)

---

## Motivation

### Current Behaviour

The jl4-service exposes L4 functions as REST APIs. For constitutive rules (`DECIDE`), the `/evaluation` endpoint works well: pass arguments in, get a result out.

For **regulative rules** (deontic — `PARTY x MUST/MAY/SHANT/DO y`), the service offered in February 2026:

- **State graphs** (`GET .../state-graphs`) — static GraphViz visualization of the contract automaton
- **Evaluation** (`POST .../evaluation`) — but this **rejects** deontic return values with `"#EVAL produced obligation."` ([jl4-service/src/Backend/Jl4.hs:623](../../jl4-service/src/Backend/Jl4.hs))

There is **no way** to submit a sequence of events ("PARTY X DOES Y AT time T") via the REST API and receive the resulting contract state (FULFILLED, BREACH, or residual obligation).

### The Gap

L4's core already supports stateless deontic evaluation via the `EVALTRACE` builtin:

```
EVALTRACE : FORALL party action.
    DEONTIC party action          -- the contract
    -> NUMBER                     -- start time
    -> LIST (EVENT party action)  -- event stream
    -> DEONTIC party action       -- resulting state
```

This is used in `.l4` source files via the `#TRACE` directive:

```l4
#TRACE `the sale contract` AT 1 WITH
  PARTY `the seller` DOES `deliver the goods` AT 5
  PARTY `the buyer`  DOES `pay the invoice`   AT 20
-- Result: FULFILLED
```

The language can do this. The REST layer cannot.

### Desired Outcome

API consumers can:

1. Call the **existing `/evaluation` endpoint** with optional `startTime` and `events` fields to evaluate deontic functions
2. Receive a structured JSON response indicating the contract state: `FULFILLED`, `BREACH` (with reason), or a **residual obligation** (the "next step" the contract is waiting for)
3. Call `/evaluation` on a deontic function **without events** to get the initial obligation (what the contract expects first)
4. Use this for contract simulation, compliance checking, and what-if analysis — all statelessly

---

## Proposed Design

### No New Endpoint

Extend the existing `POST /deployments/{id}/functions/{fn}/evaluation` with two optional fields: `startTime` and `events`. The endpoint behaviour is determined by the function's return type and the presence of these fields:

| Return type                        | `events` present | Behaviour                                                                        |
| ---------------------------------- | ---------------- | -------------------------------------------------------------------------------- |
| Non-deontic (BOOLEAN, STRING, ...) | No               | Existing behaviour (unchanged)                                                   |
| Non-deontic                        | Yes              | **400 Bad Request** — events only apply to deontic functions                     |
| DEONTIC                            | No               | Evaluate and return the **initial obligation** (what the contract expects first) |
| DEONTIC                            | Yes              | Evaluate with `EVALTRACE`, return resulting contract state                       |

### Request Schema

The existing `FnArguments` type gains two optional fields:

```json
{
  "arguments": {
    "patron": { "NaturalPerson": { "name": "John Doe" } },
    "company": { "Restaurant": { "name": "EatAtJoes, Inc." } },
    "symtab": {
      "Symbol Table": {
        "bill": 0,
        "beers": 0,
        "potatoes": 0,
        "log": ["", "nothing has happened yet"]
      }
    }
  },
  "startTime": 1,
  "events": [
    {
      "party": { "NaturalPerson": { "name": "John Doe" } },
      "action": { "order": { "itemName": "beer", "quantity": 1 } },
      "at": 2
    },
    {
      "party": { "NaturalPerson": { "name": "John Doe" } },
      "action": { "order": { "itemName": "potato", "quantity": 1 } },
      "at": 12
    },
    {
      "party": { "NaturalPerson": { "name": "John Doe" } },
      "action": { "getBill": {} },
      "at": 20
    },
    {
      "party": { "Restaurant": { "name": "EatAtJoes, Inc." } },
      "action": { "showBill": { "amount": 12 } },
      "at": 30
    },
    {
      "party": { "NaturalPerson": { "name": "John Doe" } },
      "action": { "pay": { "amount": 12 } },
      "at": 40
    }
  ]
}
```

#### New Fields on `FnArguments`

| Field       | Type     | Required | Description                                                            |
| ----------- | -------- | -------- | ---------------------------------------------------------------------- |
| `startTime` | `number` | No       | Start time for contract evaluation. Required when `events` is present. |
| `events`    | `array`  | No       | Ordered list of events to replay against the contract.                 |

#### Event Object

| Field    | Type     | Required | Description                                                      |
| -------- | -------- | -------- | ---------------------------------------------------------------- |
| `party`  | `value`  | Yes      | The acting party, serialized matching the function's Party type  |
| `action` | `value`  | Yes      | The action taken, serialized matching the function's Action type |
| `at`     | `number` | Yes      | The timestamp when this event occurred                           |

### Response Schema

The response uses the **existing `ResponseWithReason` structure** — deontic results are serialized as structured `FnLiteral` values in `result`, just like any other return type.

#### Case 1: FULFILLED

```json
{
  "result": {
    "value": "FULFILLED"
  },
  "reasoning": { "payload": { ... } },
  "graphviz": null
}
```

#### Case 2: BREACH

```json
{
  "result": {
    "value": {
      "BREACH": {
        "reason": "deadline_missed",
        "party": { "NaturalPerson": { "name": "John Doe" } },
        "action": "pay",
        "deadline": 10,
        "timestamp": 400
      }
    }
  },
  "reasoning": { "payload": { ... } },
  "graphviz": null
}
```

#### Case 3: Residual Obligation (contract still in progress)

```json
{
  "result": {
    "value": {
      "OBLIGATION": {
        "party": { "NaturalPerson": { "name": "John Doe" } },
        "modal": "MUST",
        "action": { "pay": { "amount": 12 } },
        "deadline": 10
      }
    }
  },
  "reasoning": { "payload": { ... } },
  "graphviz": null
}
```

#### Case 4: No events, deontic function — initial obligation

```json
{
  "result": {
    "value": {
      "OBLIGATION": {
        "party": { "NaturalPerson": { "name": "John Doe" } },
        "modal": "MUST",
        "action": { "order": { "itemName": "beer", "quantity": 1 } },
        "deadline": 10
      }
    }
  },
  "reasoning": { "payload": { ... } },
  "graphviz": null
}
```

This is the "show me the first thing this contract expects" case. The function is evaluated with its arguments but no events, so `EVALTRACE` is called with an empty event list (or the function is directly evaluated, producing the unevaluated obligation value). The result is the contract's initial state — what the first party must/may/shant do.

#### Why This Response Shape Works

- **Consistent**: Same `ResponseWithReason` envelope for all function types. Callers inspect `result.value` to determine the result type, just as they would for any other function.
- **Self-describing**: The outer key (`"FULFILLED"`, `"BREACH"`, `"OBLIGATION"`) tells you the contract state. No new response types or endpoints.
- **Backward-compatible**: Non-deontic functions continue to return `{ "result": { "value": true } }` etc. No change.

---

## Implementation Plan

### Phase 1: Extend `/evaluation` for Deontic Functions

**Approach:** Add optional `startTime`/`events` to `FnArguments`, generate an `EVALTRACE` wrapper when present, and lift the `ValObligation` rejection in `nfToFnLiteral` to serialize deontic results as `FnLiteral`.

#### Step 1.1: Extend `FnArguments` with Optional Fields

**File:** `jl4-service/src/Backend/Api.hs`

```haskell
data FnArguments = FnArguments
  { fnEvalBackend :: Maybe EvalBackend
  , fnArguments :: Map Text (Maybe FnLiteral)
  , startTime   :: Maybe Scientific            -- NEW: optional start time for deontic eval
  , events      :: Maybe [TraceEvent]          -- NEW: optional event list for deontic eval
  }
  deriving stock (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | A single event for deontic trace evaluation
data TraceEvent = TraceEvent
  { party  :: FnLiteral    -- Party value (matches function's Party type)
  , action :: FnLiteral    -- Action value (matches function's Action type)
  , at     :: Scientific   -- Timestamp
  }
  deriving stock (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON)
```

Because `startTime` and `events` are `Maybe`, existing callers sending `{ "arguments": { ... } }` continue to work — the new fields default to `Nothing`.

#### Step 1.2: Detect Deontic Functions

When a function has return type `DEONTIC party action`, extract the party and action type parameters. This information is needed to validate requests and generate correct wrapper code.

**File:** `jl4-service/src/Backend/Jl4.hs`

```haskell
-- | Check if a function returns a DEONTIC type.
-- Returns the party and action type if so.
isDeonticReturn :: Decide Resolved -> Maybe (Type' Resolved, Type' Resolved)
isDeonticReturn (MkDecide _ (MkTypeSig _ _ (Just retType)) _ _) =
  case retType of
    TyApp _ name [partyTy, actionTy]
      | getUnique name == contractUnique -> Just (partyTy, actionTy)
    _ -> Nothing
isDeonticReturn _ = Nothing
```

#### Step 1.3: Branching Logic in the Handler

**File:** `jl4-service/src/DataPlane.hs`

The existing `evalFunctionHandler` checks the combination of return type and event presence:

```haskell
evalFunctionHandler deployId fnName mTraceHeader mTraceParam mGraphViz fnArgs = do
  (fns, _meta) <- requireDeploymentReady deployId
  vf <- requireFunction fns fnName

  let hasEvents = isJust fnArgs.events
      isDeontic = case vf.fnCompiled of
        Just compiled -> isJust (isDeonticReturn compiled.compiledDecide)
        Nothing -> False

  case (isDeontic, hasEvents) of
    -- Non-deontic, no events: existing path (unchanged)
    (False, False) ->
      runEvaluatorFor vf fnArgs.fnEvalBackend (Map.toList fnArgs.fnArguments)
        Nothing mTraceHeader mTraceParam mGraphViz

    -- Non-deontic with events: error
    (False, True) ->
      throwError err400 { errBody = "startTime and events are only valid for functions returning DEONTIC" }

    -- Deontic with events: EVALTRACE wrapper
    (True, True) ->
      runDeonticEvaluator vf fnArgs mTraceHeader mTraceParam mGraphViz

    -- Deontic without events: evaluate and return initial obligation
    (True, False) ->
      runDeonticEvaluator vf (fnArgs { events = Just [], startTime = Just 0 }) mTraceHeader mTraceParam mGraphViz
```

For the "no events, deontic" case: we call `EVALTRACE` with an empty event list and `startTime = 0`. This produces the unevaluated initial obligation — exactly what the contract expects first.

#### Step 1.4: Deontic Evaluator

**File:** `jl4-service/src/DataPlane.hs` — new function

```haskell
-- | Evaluate a deontic function with events via EVALTRACE
runDeonticEvaluator
  :: ValidatedFunction
  -> FnArguments      -- contains startTime and events
  -> Maybe Text       -- X-L4-Trace header
  -> Maybe TraceLevel -- ?trace= query param
  -> Maybe Bool       -- ?graphviz= query param
  -> AppM SimpleResponse
runDeonticEvaluator vf fnArgs mTraceHeader mTraceParam mGraphViz = do
  compiled <- case vf.fnCompiled of
    Nothing -> throwError err500 { errBody = "No compiled module" }
    Just c -> pure c

  let traceLevel = determineTraceLevel mTraceHeader mTraceParam
      includeGraphViz = traceLevel == TraceFull && Maybe.fromMaybe False mGraphViz
      startTime = Maybe.fromMaybe 0 fnArgs.startTime
      eventList = Maybe.fromMaybe [] fnArgs.events

  -- Generate wrapper code that calls EVALTRACE
  wrapper <- case generateDeonticWrapper vf.fnImpl.name compiled fnArgs.fnArguments startTime eventList traceLevel of
    Left err -> throwError err400 { errBody = textToLBS err }
    Right code -> pure code

  -- Evaluate using existing infrastructure
  evaluationResult <- timeoutAction $
    evaluateWrapperInContext ... wrapper compiled

  -- Handle result (deontic values now serializable)
  case evaluationResult of
    ...
```

#### Step 1.5: Code Generation for Deontic Wrapper

**File:** `jl4-service/src/Backend/CodeGen.hs` — new function

```haskell
-- | Generate L4 wrapper for deontic evaluation with events.
-- Produces code that calls EVALTRACE within an #EVAL directive.
generateDeonticWrapper
  :: Text                         -- ^ Target function name
  -> [(Text, Type' Resolved)]     -- ^ GIVEN parameter names and types
  -> [(Text, Type' Resolved)]     -- ^ ASSUME parameter names and types
  -> Aeson.Value                  -- ^ Input arguments as JSON object
  -> Scientific                   -- ^ Start time
  -> [TraceEvent]                 -- ^ Events (may be empty for initial state)
  -> TraceLevel                   -- ^ Whether to generate EVAL or EVALTRACE
  -> Either Text GeneratedCode
```

This composes the existing argument-decoding logic with the new EVALTRACE call. The generated wrapper looks like:

```l4
-- ========== GENERATED DEONTIC WRAPPER ==========
DECLARE InputArgs HAS
  `patron (input)` IS A MAYBE Actor
, `company (input)` IS A MAYBE Actor
, `symtab (input)` IS A MAYBE `Symbol Table`

GIVEN jsn IS A STRING
GIVETH AN EITHER STRING InputArgs
decodeArgs jsn MEANS JSONDECODE jsn

DECIDE inputJson IS "{ ... escaped JSON ... }"

-- Event party/action decoders (one pair of DECLARE + decode per event)
DECLARE EventParty1 HAS `p (ev)` IS A MAYBE Actor
DECIDE ep1Json IS "{ ... }"
-- ...repeat for each event...

#EVAL
  CONSIDER decodeArgs inputJson
    WHEN RIGHT args THEN
      CONSIDER args's `patron (input)`
        WHEN JUST patron THEN
          CONSIDER args's `company (input)`
            WHEN JUST company THEN
              CONSIDER args's `symtab (input)`
                WHEN JUST symtab THEN
                  JUST (EVALTRACE
                    (`order beer` patron company symtab)
                    1
                    (LIST
                      EVENT ep1 ea1 2
                    , EVENT ep2 ea2 12
                    , ...
                    ))
                WHEN NOTHING THEN NOTHING
            WHEN NOTHING THEN NOTHING
        WHEN NOTHING THEN NOTHING
    WHEN LEFT error THEN NOTHING
```

**Key insight:** The wrapper uses `#EVAL` (not `#TRACE`) and calls the `EVALTRACE` builtin function directly. This is exactly what the `#TRACE` directive desugars to internally — see `contractToEvalDirective` in [Machine.hs:2177-2179](../../jl4-core/src/L4/EvaluateLazy/Machine.hs):

```haskell
contractToEvalDirective contract t evs =
  pure $ App emptyAnno TypeCheck.evalContractRef [contract, t, evListExpr]
```

For the **empty events case** (initial obligation), the generated code simply evaluates `EVALTRACE contract 0 (LIST)` — which returns the contract itself as a `ValObligation`, representing the first obligation.

#### Step 1.6: Serialize Deontic Results to `FnLiteral`

Currently `nfToFnLiteral` in `Jl4.hs:616-626` throws on `ValObligation`, `ValBreached`, and `ValROp`. We replace these error cases with proper serialization:

**File:** `jl4-service/src/Backend/Jl4.hs`

```haskell
nfToFnLiteral ei = \case
  ...
  -- FULFILLED terminal → string "FULFILLED"
  Eval.ValConstructor r []
    | isFulfilled r -> pure $ FnLitString "FULFILLED"

  -- BREACH → structured object
  Eval.ValBreached reason -> do
    breachLit <- breachToFnLiteral ei reason
    pure $ FnObject [("BREACH", breachLit)]

  -- Residual obligation → structured object
  Eval.ValObligation _env party action _hence _henceExpr _lestExpr -> do
    obligLit <- obligationToFnLiteral ei party action
    pure $ FnObject [("OBLIGATION", obligLit)]

  -- Regulative AND/OR → structured object
  Eval.ValROp _env op left right -> do
    -- Phase 1: serialize first obligation
    -- Phase 2: serialize full tree
    ...

  Eval.ValEnvironment{} -> throwError $ InterpreterError "#EVAL produced environment."
  ...
```

Where the helper functions produce:

```haskell
-- | Serialize breach reason to FnLiteral
breachToFnLiteral :: EntityInfo -> ReasonForBreach NF -> ExceptT EvaluatorError IO FnLiteral
breachToFnLiteral ei = \case
  DeadlineMissed party action deadline eventParty eventAction eventTime ->
    FnObject
      [ ("reason", FnLitString "deadline_missed")
      , ("party", partyLit)
      , ("action", actionLit)
      , ("deadline", FnLitDouble $ fromRational deadline)
      , ("timestamp", FnLitDouble $ fromRational eventTime)
      ]
  ExplicitBreach mParty mReason ->
    FnObject
      [ ("reason", FnLitString "explicit")
      , ("party", maybe FnUnknown id partyLit)
      ]

-- | Serialize obligation to FnLiteral
obligationToFnLiteral :: EntityInfo -> Either RExpr (Value a) -> RAction Resolved -> ExceptT EvaluatorError IO FnLiteral
obligationToFnLiteral ei party action =
  FnObject
    [ ("party", partyLit)
    , ("modal", FnLitString $ modalToText action.modal)
    , ("action", actionLit)
    , ("deadline", deadlineLit)
    ]

modalToText :: DeonticModal -> Text
modalToText = \case
  DMust    -> "MUST"
  DMay     -> "MAY"
  DMustNot -> "SHANT"
  DDo      -> "DO"
```

#### Step 1.7: Validation

The handler validates:

1. **Events without startTime** → `400 "startTime is required when events are provided"`
2. **Events on non-deontic function** → `400 "startTime and events are only valid for functions returning DEONTIC"`
3. **startTime without events on non-deontic function** → same 400

No validation is needed for:

- Empty event list — allowed (returns initial obligation)
- Event timestamp ordering — L4's evaluator handles this naturally (unmatched events are simply skipped)

---

### Phase 2: Rich Obligation Serialization

Phase 1 returns minimal obligation info. Phase 2 adds:

- **Nested obligations** — when `ValROp` (RAND/ROR) composes multiple obligations, return the full tree:

  ```json
  {
    "result": {
      "value": {
        "OBLIGATION": {
          "operator": "AND",
          "children": [
            { "party": "seller", "modal": "MUST", "action": "deliver" },
            { "party": "buyer", "modal": "MUST", "action": "provide address" }
          ]
        }
      }
    }
  }
  ```

- **HENCE/LEST preview** — include the consequence clauses so the caller knows what happens on compliance/breach without inspecting the source

- **Deadline context** — for `WITHIN` clauses, compute the absolute deadline from start time + relative deadline, not just the relative value

---

### Phase 3: Event Discovery Endpoint

Add a single new endpoint that tells callers what events the contract is currently expecting:

```
GET /deployments/{id}/functions/{fn}/expected-events
```

Response:

```json
{
  "expectedEvents": [
    {
      "party": { "type": "Actor", "description": "the patron" },
      "action": {
        "type": "Action",
        "pattern": "order",
        "fields": { "itemName": "STRING", "quantity": "NUMBER" }
      },
      "modal": "MUST",
      "deadline": 10
    }
  ]
}
```

This uses the state graph extraction combined with the current position to determine what events could advance the contract.

---

## Files to Modify

| File                                 | Change                                                                                                                                                                                                           |
| ------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `jl4-service/src/Backend/Api.hs`     | Add `TraceEvent` type; add `startTime` and `events` fields to `FnArguments`                                                                                                                                      |
| `jl4-service/src/Backend/CodeGen.hs` | Add `generateDeonticWrapper` function                                                                                                                                                                            |
| `jl4-service/src/Backend/Jl4.hs`     | Add `isDeonticReturn`; replace `ValObligation`/`ValBreached`/`ValROp` error cases in `nfToFnLiteral` with proper serialization; add helper functions `breachToFnLiteral`, `obligationToFnLiteral`, `modalToText` |
| `jl4-service/src/DataPlane.hs`       | Add branching logic in `evalFunctionHandler`; add `runDeonticEvaluator`                                                                                                                                          |
| `jl4-service/src/Schema.hs`          | Add `ToSchema TraceEvent`                                                                                                                                                                                        |

### No New Files Required

The implementation fits entirely within the existing jl4-service module structure.

### Test Files

| File                                  | Purpose                                                                 |
| ------------------------------------- | ----------------------------------------------------------------------- |
| `jl4-service/test/IntegrationSpec.hs` | Add deontic evaluation integration tests                                |
| `jl4-service/test/TestData.hs`        | Add/extend test L4 source with deontic rules suitable for trace testing |

---

## Testing Plan

### Unit Tests

1. **`generateDeonticWrapper` produces valid L4 code** — for various event/argument combinations, verify the generated wrapper parses and typechecks
2. **`nfToFnLiteral` handles deontic values** — FULFILLED, BREACH (deadline missed, explicit), obligation, RAND/ROR compositions
3. **Event JSON roundtrip** — verify `TraceEvent` serializes/deserializes correctly for various party/action shapes (nullary constructors, constructors with fields)
4. **`FnArguments` backward compatibility** — verify that requests without `startTime`/`events` still parse correctly (fields are optional)

### Integration Tests

Using the `restaurant1.l4` example (adapted for test data):

1. **All events present → FULFILLED**

   ```
   POST /evaluation with all 5 events → { "result": { "value": "FULFILLED" } }
   ```

2. **Missing final event → OBLIGATION (residual)**

   ```
   POST /evaluation with 4 events (no pay) → { "result": { "value": { "OBLIGATION": { "party": ..., "modal": "MUST", "action": "pay ..." } } } }
   ```

3. **Late event → BREACH**

   ```
   POST /evaluation with pay AT 400 (exceeds WITHIN 10) → { "result": { "value": { "BREACH": { ... } } } }
   ```

4. **Wrong amount → OBLIGATION (unmatched action)**

   ```
   POST /evaluation with pay 11 instead of 12 → { "result": { "value": { "OBLIGATION": { ... } } } }
   ```

5. **Empty events → initial OBLIGATION**

   ```
   POST /evaluation with events: [] → { "result": { "value": { "OBLIGATION": { "party": ..., "modal": "MUST", "action": "order beer ..." } } } }
   ```

6. **No events field at all, deontic function → initial OBLIGATION**

   ```
   POST /evaluation without events field → same as empty events (initial obligation)
   ```

7. **Events on non-deontic function → 400 error**
   ```
   POST /evaluation with events on a BOOLEAN function → 400 "startTime and events are only valid for functions returning DEONTIC"
   ```

Using the `saleContractJL4` test data already in `TestData.hs`:

8. **Simple sale contract: deliver + pay → FULFILLED**
9. **Simple sale contract: deliver only → residual OBLIGATION for buyer**
10. **Simple sale contract: no events within deadline → BREACH**

### Trace Output Tests

11. **With `?trace=full`** — verify reasoning tree is populated for deontic evaluation
12. **With `?trace=full&graphviz=true`** — verify DOT output is included

### Backward Compatibility Tests

13. **Existing non-deontic evaluation** — verify all existing integration tests continue to pass unchanged
14. **Request without new fields** — verify `{ "arguments": { ... } }` without `startTime`/`events` works exactly as before

---

## Backward Compatibility

- **No breaking changes** — `startTime` and `events` are optional fields that default to `Nothing`
- Existing callers sending `{ "arguments": { ... } }` are completely unaffected
- The `/evaluation` endpoint, the `/evaluation/batch` endpoint, and all other endpoints remain unchanged in their existing behaviour
- The `/state-graphs` endpoints are unaffected

---

## Open Questions

### Q1: How to serialize party/action constructors in events?

**Option A (Proposed):** Use the same JSON format as `FnLiteral` — constructors become `{ "ConstructorName": { "field1": value1 } }` or `{ "ConstructorName": {} }` for nullary. This matches the existing `/evaluation` input format.

**Option B:** A flat string-based format like `"NaturalPerson \"John\""` matching L4 syntax. Simpler but harder to generate programmatically.

**Recommendation:** Option A — consistent with existing API conventions.

### Q2: Should we support EVALTRACE as a code-generation wrapper or as native evaluation?

**Option A (Proposed):** Code generation. Generate L4 source with `EVALTRACE` call, evaluate via `evaluateWrapperInContext`. This reuses all existing infrastructure and handles JSONDECODE of arguments naturally.

**Option B:** Native evaluation. Add a direct evaluation path in `Backend.Jl4` that constructs `ValObligation` and `ValEvent` values programmatically, then invokes the evaluator. More efficient but requires deep integration with the evaluation machinery.

**Recommendation:** Option A for Phase 1 — faster to implement, proven pattern. Option B can be explored in a future optimization pass if performance matters.

### Q3: What if the function has both GIVEN params and returns DEONTIC?

This is the common case (see `restaurant1.l4` — the contract functions take `patron`, `company`, `symtab` as GIVEN parameters). The wrapper must:

1. Decode `arguments` into the GIVEN parameter types (existing logic)
2. Construct the function call with those arguments
3. Wrap the function call in `EVALTRACE ... startTime events`

This is handled by composing the existing `generateEvalWrapper` logic with the new deontic wrapper generation.

### Q4: Maximum event list size?

**No longer has a surface since card DEON (2026-12-04): the service runs no contract rule; see [DEON](#deon-the-service-has-no-contract-path-2026-12-04) below.**

Deontic evaluation is held to the same limits, `--eval-timeout` and `--max-eval-memory-mb`, on every surface: `DeonticTrace.runDeonticLimited` runs it under `EvalLimits.withEvalLimits`, as the other evaluations run (`timeoutAction`, which this answer used to name, was replaced by it). Long event lists will hit these limits naturally. No additional limit is proposed for Phase 1.

### Q5: Should batch evaluation support events too?

Not in Phase 1. The `/evaluation/batch` endpoint evaluates the same function across multiple input cases. Adding events would mean each batch case could have different event lists, which significantly complicates the request schema. If needed, this can be added later.

**No longer has a surface since card DEON (2026-12-04); see [DEON](#deon-the-service-has-no-contract-path-2026-12-04) below.** **Since 2026-10-26 the service does take a trace per batch case** (`jl4-service/src/DataPlane.hs`, `runDeonticBatchCase`), and MCP `tools/call` and its task path take one too; all three call `DeonticTrace.runDeonticLimited`, the path `/evaluation` takes.
A case carries its own `startTime` and `events` among its attributes.
Before this, a batch case and an MCP call to a `DEONTIC` function dropped both fields without an error and answered the contract's initial obligation.
**Assumed, not ruled:** a case or a call with no `startTime`, or no `events`, is refused with the message `/evaluation` gives, instead of being answered with the initial obligation.
**Assumed, not ruled:** over MCP the record fields of an event's `party` and `action` are read as `tools/list` spells them (sanitized) and mapped back to the rule's names, as an input's are, and a name that is not a sanitized one is read as sent; on `/evaluation` and in a batch the names are read as sent.
**Assumed, not ruled:** a batch case whose evaluation raises an exception of the service's own, which is neither a limit nor something the case said, is an `@error` that says the case could not be evaluated, and the cases beside it are answered; the exception is in the service log and not in the answer.

### Q6: What schema does the service publish for the answer of a function that returns `DEONTIC`?

**No longer has a surface since card DEON (2026-12-04): the service runs no contract rule; see [DEON](#deon-the-service-has-no-contract-path-2026-12-04) below.**

**ANSWERED 2026-10-26 (Meng, in conversation), option A, with one condition; see below.**

**What is published today** (read from the code on `unstable` at `63254397f`, not run):

- `jl4-service/src/Compiler.hs` leaves the structured return schema unset for a function that returns `DEONTIC` (the comment there calls it "the simulation envelope").
  A client that reads the schema, such as an MCP client or the editor's AI tools, learns nothing about the shape of the answer.
- The serializer (`valueToFnLiteral` in `jl4-service/src/Backend/Jl4.hs`) writes the answer under `result.value` as one of:
  - the string `FULFILLED`;
  - `{"BREACH": {…}}`, whose `reason` is `deadline_missed` or `explicit`;
  - `{"OBLIGATION": {"party", "modal", "action", "deadline"}}`, with an `opens` field when the obligation has an opening edge still to reach;
  - `{"AND": [a, b]}` or `{"OR": [a, b]}` for `RAND` and `ROR`, each operand an answer of this kind, or its printed source while it is unevaluated;
  - `{"EVERY": "<source>"}` for an armed `EVERY` that has not run.
- `deadline` is the printed deadline expression while the obligation has not been evaluated, `null` when there is none, and the evaluated value once there is one.

**Ruled:**

1. The published schema describes the answer as the service emits it.
   It does not reshape it, because clients already read these keys.
   It is a `oneOf` with one alternative per shape above.
2. Core produces it, in `L4.FunctionSchema`, where the other return schemas are built.
   OpenAPI, the function endpoint, MCP and the editor's tools then read the same schema.
3. `party` and `action` are enums of the declared names when the party and action types are enums, and strings otherwise.
4. `deadline` is declared as a string, a number or `null`, as emitted.
   Making it always a number is a separate wire change and is not ruled here.
5. This is ruled apart from any change to the return schema of an `EVENT` answer.
   Neither depends on the other.

**Condition (Meng, verbatim):** "we may optionally not want to return the residual contract because certain runtimes may say that some clients don't have a right to know the contract details -- it's a black box to them."

What the condition means for the schema, and what it leaves open:

- The schema a runtime publishes describes what that runtime returns to that client.
  Where the residual is withheld, the schema does not list it as required and then leave it empty.
  Whether the withheld parts are optional in one shared schema or absent from a smaller one is not ruled.
- The residual is, as the service emits it today, the fields of an `OBLIGATION`, the operands of an `AND` or `OR` (printed as rule source while unevaluated), and, with a trace, the reasoning tree and the GraphViz source, which are rule source (`jl4-service/README.md`, "Rule source stays L4").
- Not ruled: who decides (the deployment, the client or the request), what the setting is called, what a client that may not see the contract receives instead, and whether `FULFILLED` and `BREACH` stay visible to it.
- The service already hides whole parts of itself per endpoint: the MCP endpoint's `Visibility` switches functions, evaluation and file browsing.
  It does not hide part of an answer, so it is a precedent for the mechanism and not for this.

**Assumed, not ruled:**

- Whatever is withheld is withheld in one place that REST, batch and MCP share, so that the verdict cannot differ between surfaces and only the detail does (the principle of 2026-10-24: core owns the meaning, surfaces report it).
  That place is `DeonticTrace.presentDeonticOutcome`, the identity today.
  Evaluation answers and their errors pass through it, because `DeonticTrace.runDeonticLimited` applies it to the whole outcome of a replay, on `/evaluation`, on MCP `tools/call` and its task path, and in a batch case.
  `GET .../state-graphs` and the source-browse tools (`list_files`, `read_file`, `search_identifier`, `search_text`) also expose a contract's structure and are outside it, so a setting that withholds the contract has to gate them too.
- A shape the serializer gains adds an alternative to the schema in the same change.

**Phase 2 above** proposes `{"OBLIGATION": {"operator": …, "children": […]}}` for `RAND` and `ROR`.
The service emits `{"AND": [a, b]}` and `{"OR": [a, b]}`.
This ruling publishes what is emitted; moving to Phase 2's form is a wire change and needs its own ruling.

### Q7: Is a function whose return type is written `PROVISION OF` a `DEONTIC` function?

**Superseded: card DEON, option B, no note, 2026-12-04, bench https://claude.ai/artifact/AwhqqAi3H2G2DoH1jkihzn collection gm-court-1203; see [DEON](#deon-the-service-has-no-contract-path-2026-12-04) below for what survives.**

**ANSWERED 2026-10-26 (Meng, in conversation).**

Meng, verbatim: "i'd be in favour of fixing the PROVISION synonym as well. should be easy, right? We can look at the AST?"

**What was true before** (read from the code on `unstable` at `65adfc2de`; the tests added with this ruling run it):

- The compiler tells a `DEONTIC` function by its type: `isDeonticType` (`jl4-service/src/Backend/CodeGen.hs`) compares the type constructor's unique, and `PROVISION` resolves to the same unique (`jl4-core/src/L4/TypeCheck/Environment.hs`, "Deprecated alias for DEONTIC").
  So a `PROVISION OF` function already got `startTime` and `events` parameters, and `/evaluation` replayed it.
- Four other tests of "is this `DEONTIC`" disagreed with that.
  MCP `tools/list` and `tools/call` tested the display name of the return type for the prefix `DEONTIC`, so a `PROVISION OF` function was listed as an ordinary tool with a flat schema.
  The WebMCP page tested the same prefix, for a tool's schema, for the shape of its arguments and for whether it sends a trace.
  The explorer tested the display name for equality with `DEONTIC`, on the page and in its script.
  `/evaluation` tested for parameters named `startTime` and `events`, inline in `evalFunctionHandler` (`DataPlane.hs:246-247` on `unstable` at `65adfc2de`); `DeonticTrace.isDeonticFunction` is what replaced it, and did not exist before this change.

**Ruled:**

1. Every surface asks the type-based flag (`Function.isDeontic`, and `fsIsDeontic` on the summary the metadata cache holds): `/evaluation`, `tools/list`, `tools/call`, the MCP task path, batch, the explorer and the WebMCP page.
2. A function that is not `DEONTIC` and has inputs named `startTime` and `events` is an ordinary function.
   This is a behaviour change: `/evaluation` used to take it for a `DEONTIC` one, because it read the parameter names, and asked it for a trace.
3. **Ruled 2026-10-26 (Meng, in conversation):** "Please go ahead and fix both the editor's outline view and the VS Code sidebar stripping the trace fields for provision." "Every surface" in 1 now includes the editor's outline view (`LSP.L4.DocumentSymbols`: a contract is an event, by its type for a top-level rule; a rule local to another is decided by its regulative body alone, `DEONTIC` and `PROVISION OF` alike, because `entityInfo` gave no type to the one local rule measured, which had a `GIVEN` and a `GIVETH`; `ProvisionEditorSpec` pins what the outline does with a local rule today) and the deploy sidebar's schema diff (it strips `startTime` and `events` when `isDeontic` says so, from the language server's summary of the local function and from the deployed function's summary, both decided by the type; the display name is read only for a deployment stored without the flag).
   One change goes beyond `PROVISION OF`: the language server's `isDeontic` was true for any return type with `DEONTIC` anywhere in its upper-cased display name, so a `LIST OF DEONTIC ...` or a type called `NonDeonticRule` read as deontic; it is now false for those, as the service decides it, from the type.

**Assumed, not ruled:** a metadata-cache entry written before the cache held `isDeontic` reads the flag from the display name of the return type, `DEONTIC` or `PROVISION OF`; a recompile replaces that with the type's own answer.
The deploy sidebar reads the display name the same way for a deployed function's summary that has no flag (`isDeonticFunction` in `ts-shared/jl4-client-rpc/deontic-envelope.ts`), and nowhere else in the editor (searched `ts-apps`, `ts-shared` and `jl4-lsp` for the prefix).

### Q8: What does a trace sent to a function that does not return `DEONTIC` do?

**No longer has a surface since card DEON (2026-12-04): the service runs no contract rule; see [DEON](#deon-the-service-has-no-contract-path-2026-12-04) below.**

**ANSWERED 2026-10-26 (Meng, in conversation).**

Meng, verbatim: "trace going to non-DEONTIC should error."

**What was true before:** `/evaluation` answered `400` with `startTime and events are only valid for functions returning DEONTIC`.
MCP `tools/call`, the MCP task path and a batch case dropped the fields and answered as if they had not been sent.

**Ruled:** it is an error on every surface, with `/evaluation`'s message, in each surface's usual form: a `400`, an error result (`isError`) and an `@error` on that batch case, the cases beside it answered.

**Assumed, not ruled:**

- On MCP and in a batch the trace and the inputs share a level, so a field is a trace only when it is named `startTime` or `events` and is not one of the function's inputs.
- A `null` is a field left out, as it is on `/evaluation`.
- An `arguments` on a function that is not `DEONTIC` is left out unless the function has an input of that name, which is then an input as any other (found in review, 2026-10-27: MCP left it out always, so such an input was never read there, and the tool listed it as required and then called it missing).
  The `DEONTIC` branches are as they were.

**Known limit:** a `DEONTIC` function with an input of its own called `arguments`.
The tool's schema nests the inputs under `arguments`, so on MCP that input is sent as `{"arguments": {"arguments": ...}}`, which is read.
A call that sends the inputs flat, which is read for a `DEONTIC` function with no `arguments` object, loses it, because `buildMcpCall` leaves a top-level `arguments` out of a flat read, and one that sends it as an object is taken for the envelope.
Read from `buildMcpCall`, not run.

## DEON: the service has no contract path (2026-12-04)

card DEON, option B, no note, 2026-12-04, bench https://claude.ai/artifact/AwhqqAi3H2G2DoH1jkihzn collection gm-court-1203.

Option B as the card printed it: "`unstable` follows `main` and drops the service's contract path."

**Records:**

- Supersedes ROCKINGCHAIR (Meng, 2026-11-14; quoted in `specs/as-built/export-boundary.md`, "Revisit"): card DEON, option B, no note, 2026-12-04, bench https://claude.ai/artifact/AwhqqAi3H2G2DoH1jkihzn collection gm-court-1203.
- Supersedes Meng's answer to Q7 (2026-10-26): card DEON, option B, no note, 2026-12-04, bench https://claude.ai/artifact/AwhqqAi3H2G2DoH1jkihzn collection gm-court-1203.
- CLEDGER, accept A, 2026-12-05, no note: the rejection stays; one ledger sentence in the service's whole-rejection message only when every refused export is a bare contract result, README to match; before this sync is queued a stored deployment with live instances must replay after a PUT without the @export, else the question returns to Meng; asked again when the ledger is proposed for main. Bench https://claude.ai/artifact/AwhqqAi3H2G2DoH1jkihzn, gm-court-1203.
  What review changed (review of the sync, 2026-12-05): the sentence is also left out when the ledger would refuse the deployment's instances, as it does a bundle with two `.l4` files that no other imports, because for such a bundle the sentence is false; whether it applies is asked of `ledgerDeployment` (`jl4-service/src/Ledger.hs`) itself.

**What B does on `unstable`** (the sync of `main` into `unstable`, 2026-12-05):

- `main`'s export check refuses a `DEONTIC` wherever it sits, the result itself included (`check/export-deontic-type`; `specs/as-built/export-boundary.md`), so a contract rule is not deployed.
- The service's contract path is removed as `main` removed it: `DeonticTrace`, the `startTime` and `events` request fields and parameters, `isDeontic` in a function's metadata, the contract branches of the MCP tool schema and argument reading, the WebMCP page, `openapi.json` and the explorer, and the deploy sidebar's stripping of `startTime` and `events` (`deontic-envelope.ts`).
- `l4 batch` refuses a contract entrypoint, as it refuses any export the check refuses.

**Ruled behaviour that no longer has a surface:** the trace per batch case and per MCP call (Q5's addendum), the published schema of a contract's answer (Q6), the refusal of a trace sent to a rule that is not a contract (Q8), card O4's interim refusal of an event's record that leaves out a defaulted field and the published event schema (legalese/l4-ide#840; `specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md`, O4), and the defaults shown in a replay's trace (legalese/l4-ide#936).
The card's printed cost of B read: "stray `startTime` or `events` are ignored, against your 'should error'."

**Decided by Claude 2026-12-05, pending Meng's review:**

- A `startTime` or `events` sent to a rule with no input of that name is what any unknown key is on that surface: `/evaluation` reads only `arguments`, `presumption` and `evalBackend` from its body, and MCP and a batch case read it as an argument the rule does not have, ignored unless an input left out takes its default, and then refused naming the nearest input (review M1).
  `jl4-service/test/IntegrationSpec.hs` pins both.
- An MCP call that wraps an ordinary rule's inputs in an `arguments` object is still refused, saying where the inputs go, as it was on `unstable` before DEON (assumed, not ruled, legalese/l4-ide#840); `main` has no such refusal. Only its message changed: it no longer says the nesting is for a contract.
- What survives of Q7 is item 3's outline view, which reads the type to show a contract as an event (`LSP.L4.DocumentSymbols`, `jl4-lsp/test/ProvisionEditorSpec.hs`): it is not on the service's path.
- `wrapperTrace` (`jl4-service/src/Backend/Jl4.hs`) stays: every evaluation through the generated wrapper uses it, not only a replay.

---

## Example: Full API Walkthrough

### 1. Deploy the restaurant contract

```bash
zip -r restaurant.zip restaurant1.l4 prelude.l4
curl -X POST http://localhost:8080/deployments \
  -F "sources=@restaurant.zip" -F "id=restaurant"
```

### 2. List functions (discover deontic functions)

```bash
curl http://localhost:8080/deployments/restaurant/functions
# [{ "name": "order beer", "description": "patron orders a beer" }, ...]
```

### 3. View the state graph

```bash
curl http://localhost:8080/deployments/restaurant/functions/order%20beer/state-graphs
# { "graphs": [{ "graphName": "patron orders a beer" }] }
```

### 4. Get the initial obligation (no events)

```bash
curl -X POST \
  'http://localhost:8080/deployments/restaurant/functions/order%20beer/evaluation' \
  -H 'Content-Type: application/json' \
  -d '{
    "arguments": {
      "patron": { "NaturalPerson": { "name": "John Doe" } },
      "company": { "Restaurant": { "name": "EatAtJoes, Inc." } },
      "symtab": { "Symbol Table": { "bill": 0, "beers": 0, "potatoes": 0, "log": ["", "nothing has happened yet"] } }
    }
  }'
```

Response — what the contract expects first:

```json
{
  "result": {
    "value": {
      "OBLIGATION": {
        "party": { "NaturalPerson": { "name": "John Doe" } },
        "modal": "MUST",
        "action": { "order": { "itemName": "beer", "quantity": 1 } },
        "deadline": 10
      }
    }
  },
  "reasoning": { "payload": {} },
  "graphviz": null
}
```

### 5. Evaluate the contract with all events

```bash
curl -X POST \
  'http://localhost:8080/deployments/restaurant/functions/order%20beer/evaluation?trace=full' \
  -H 'Content-Type: application/json' \
  -d '{
    "arguments": {
      "patron": { "NaturalPerson": { "name": "John Doe" } },
      "company": { "Restaurant": { "name": "EatAtJoes, Inc." } },
      "symtab": { "Symbol Table": { "bill": 0, "beers": 0, "potatoes": 0, "log": ["", "nothing has happened yet"] } }
    },
    "startTime": 1,
    "events": [
      { "party": { "NaturalPerson": { "name": "John Doe" } },
        "action": { "order": { "itemName": "beer", "quantity": 1 } }, "at": 2 },
      { "party": { "NaturalPerson": { "name": "John Doe" } },
        "action": { "order": { "itemName": "potato", "quantity": 1 } }, "at": 12 },
      { "party": { "NaturalPerson": { "name": "John Doe" } },
        "action": { "getBill": {} }, "at": 20 },
      { "party": { "Restaurant": { "name": "EatAtJoes, Inc." } },
        "action": { "showBill": { "amount": 12 } }, "at": 30 },
      { "party": { "NaturalPerson": { "name": "John Doe" } },
        "action": { "pay": { "amount": 12 } }, "at": 40 }
    ]
  }'
```

Response:

```json
{
  "result": {
    "value": "FULFILLED"
  },
  "reasoning": { "payload": { ... } },
  "graphviz": { "dot": "digraph { ... }" }
}
```

### 6. What if the patron doesn't pay?

Same call but remove the last event:

```json
{
  "result": {
    "value": {
      "OBLIGATION": {
        "party": { "NaturalPerson": { "name": "John Doe" } },
        "modal": "MUST",
        "action": { "pay": { "amount": 12 } },
        "deadline": 10
      }
    }
  },
  "reasoning": { "payload": { ... } }
}
```

### 7. What if the patron pays late?

Change last event to `"at": 400`:

```json
{
  "result": {
    "value": {
      "BREACH": {
        "reason": "deadline_missed",
        "party": { "NaturalPerson": { "name": "John Doe" } },
        "action": "pay",
        "deadline": 10,
        "timestamp": 400
      }
    }
  },
  "reasoning": { "payload": { ... } }
}
```
