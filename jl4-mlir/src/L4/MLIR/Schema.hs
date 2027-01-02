{-# LANGUAGE OverloadedStrings #-}

-- | Function schema emission for compiled L4 WASM modules.
--
-- A compiled @.wasm@ bundle is only useful to an external caller if
-- they know (a) what L4 functions are exported, (b) what parameter
-- names/types each function expects, and (c) how those JSON property
-- names map back to the WASM symbol table.
--
-- This module produces a sidecar @.schema.json@ file with *exactly*
-- the same parameter schema format the jl4-service HTTP API uses. A
-- compiled WASM module can therefore be dropped into any system that
-- already talks to jl4-service — the input/output JSON format is
-- identical.
--
-- Canonical sanitization and DEONTIC parameter injection match
-- @jl4-service/src/Shared.hs@ and @jl4-service/src/Compiler.hs@.
module L4.MLIR.Schema
  ( -- * Schema bundle
    WasmBundle (..)
  , isDeonticType
  , FunctionExport (..)
  , StateGraphExport (..)
  , TraceMeta (..)
  , TraceNode (..)
  , bundleExports
  , DeonticExpr (..)
  , patternToDeonticExpr
  , applyDiagnostics
  , collectTraceNodes
  , lookupTypeAt
  , exprDisambiguator
  , TraceRangeKey

    -- * Name sanitization (must match jl4-service)
  , sanitizePropertyName
  , sanitizeFunctionName
  , sanitizeWasmSymbol
  , sharedNameSymbols
  , allModuleDecides
  , isBuiltin
  , builtinName

    -- * JSON emission
  , encodeBundle
  , writeBundleFile
  ) where

import Control.Applicative ((<|>))
import Data.Aeson ((.=), (.:), (.:?), (.!=))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.ByteString.Lazy as LBS
import Data.Char (isAlphaNum)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.List (sortOn)
import Data.Maybe (fromMaybe, isJust, isNothing, mapMaybe, maybeToList)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text

import L4.Elaborate (elaborateUpdates)
import L4.Syntax
  ( Module(..), Resolved, Type'(..), Declare(..)
  , Assume(..), Decide(..)
  , AppForm(..)
  , Expr(..), Branch(..), GuardedExpr(..), NamedExpr(..)
  , TypeDecl(..), TypedName(..), ConDecl(..)
  , Info(..)
  , Section(..), TopDecl(..), LocalDecl(..)
  , TypeSig(..), GivenSig(..), GivethSig(..), OptionallyTypedName(..)
  , Pattern(..), BranchLhs(..)
  , Deonton(..), Deadline(..), Subject(..), RAction(..), DeonticModal(..)
  , Lit(..)
  , rawName, rawNameToText, getActual, Unique(..), getUnique
  , singlePartyLest
  )
import L4.Annotation (HasSrcRange, rangeOf)
import L4.Parser.SrcSpan (SrcRange(..))
import L4.TypeCheck.Types (InfoMap, EntityInfo)
import L4.TypeCheck.Environment (eitherUnique)
import L4.TypeCheck.Environment.TH (builtinUri)
import qualified L4.Utils.IntervalMap as IV
import L4.Export (ExportedFunction(..), ExportedParam(..), checkExports, getExportedFunctions, enrichReturnTypes, enrichParamTypes, isContractResult, isExportedDecide, withoutRefused)
import L4.Refusal (refusalReasons)
import qualified L4.Print as Print
import L4.StateGraph
  ( extractStateGraphs
  , StateGraph(..)
  )
import L4.StateGraph.Dot (stateGraphToDot, defaultStateGraphOptions)
import L4.FunctionSchema
  ( Parameters(..), Parameter(..), typeToParameter, uncheckedParameter
  )
import L4.TypeCheck.Environment (andUnique, falseUnique, impliesUnique, notUnique, orUnique, trueUnique)
import L4.Export.Shape (moduleDeclares, recordLikeConstructor, shapeEnvFromDeclares)

-- ---------------------------------------------------------------------------
-- Bundle types
-- ---------------------------------------------------------------------------

-- | The declared types of a module and of its imports. Two modules may each
-- declare a type of one name, so a type is found by its own 'Unique'.
type Declares = Map Unique (Declare Resolved)

declaresByUnique :: [Module Resolved] -> Declares
declaresByUnique modules = Map.fromList
  [ (getUnique name, d) | d@(MkDeclare _ _ (MkAppForm _ name _ _) _) <- foldMap moduleDeclares modules ]

-- | One exported L4 function in the compiled WASM module.
--
-- @apiName@ is the sanitized name that external callers use in JSON
-- (spaces → hyphens, collapsed, stripped). @wasmSymbol@ is the actual
-- C-style symbol exported from the @.wasm@ binary (alphanumeric +
-- underscore only, since wasm-ld names must be valid linker symbols).
data FunctionExport = FunctionExport
  { apiName     :: !Text
  , wasmSymbol  :: !Text
  , description :: !Text
  , parameters  :: !Parameters
  , returnType  :: !Text           -- ^ Display string (e.g., "NUMBER", "BOOLEAN", "DEONTIC")
  , returnSchema :: !(Maybe RetSchema)
    -- ^ Structured return-type schema. Mirrors what 'TraceNode.tnReturnSchema'
    -- already supplies per subexpression, but lifted to the function level so
    -- the JS runtime can unmarshal record-typed returns (pointer-to-struct in
    -- the wasm ABI) without re-deriving the layout. 'Nothing' when the
    -- return type wasn't recoverable (scalar/deontic still go through the
    -- legacy @returnType@ display string).
  , isDeontic   :: !Bool
  , paramOrder  :: ![Text]         -- ^ API names in declaration order (for positional marshal)
  , supported   :: !Bool           -- ^ Can the WASM module faithfully evaluate this function?
  , unsupportedReason :: !(Maybe Text)
    -- ^ When 'supported' is 'False', why — e.g. the body contains a
    -- regulative/deontic/IO construct the backend can't compile. The
    -- proxy routes such functions to a fallback evaluator instead of
    -- calling the WASM. 'Nothing' (and @supported = True@) is the
    -- normal, fully-compilable case.
  , traceMeta   :: !(Maybe TraceMeta)
    -- ^ M5 slice 2A: pre-rendered 'L4.Print.prettyLayout' strings the
    -- runtime needs to synthesise a 'Reasoning' tree at @?trace=full@
    -- time. The runtime never re-runs the pretty-printer; everything
    -- byte-identity-relevant is baked here at compile time. 'Nothing'
    -- for unsupported functions and any function we can't pretty-print.
  , deonticContract :: !(Maybe DeonticContract)
    -- ^ M6: serialized regulative contract tree. Populated when
    -- 'isDeontic' is true; the runtime's deontic interpreter walks
    -- this against the @events@ stream to produce
    -- FULFILLED / OBLIGATION / BREACH without invoking the wasm
    -- body. 'Nothing' for non-deontic functions.
  }

-- | M6: pre-baked regulative contract tree, walked by the runtime's
-- JS deontic interpreter against the @events@ stream supplied at
-- request time. Mirrors the AST 'Deonton' / 'Breach' / @Fulfilled@
-- shapes, but pre-renders party / action / deadline expressions as
-- 'L4.Print.prettyLayout' strings so the runtime never re-runs the
-- pretty-printer.
data DeonticContract
  = DCObligation
      { dcParty    :: !DeonticExpr    -- ^ party value (literal text or param ref)
      , dcAction   :: !DeonticExpr    -- ^ action value (literal text or param ref)
      , dcModal    :: !Text           -- ^ @"MUST"@ | @"MAY"@ | @"MUSTNOT"@ | @"DO"@
      , dcDeadline :: !(Maybe Text)   -- ^ pretty-printed deadline expression (e.g. @"14"@)
      , dcHence    :: !(Maybe DeonticContract)
      , dcLest     :: !(Maybe DeonticContract)
      }
  | DCFulfilled
  | DCBreach
      { dcBreachBy      :: !(Maybe DeonticExpr)
        -- ^ the party of @BREACH BY@: a bare name ('DEName') or rule source
        -- ('DELiteral'), told apart as an obligation's party is
      , dcBreachBecause :: !(Maybe Text)
      }
  | DCIfThenElse
      { dcCond  :: !DeonticGuard
      , dcThen  :: !DeonticContract
      , dcElse  :: !DeonticContract
      }
  deriving stock (Eq, Show)

-- | A party or an action in the contract tree: a bare name ('DEName' \"the
-- seller\"), pre-rendered rule source ('DELiteral' \"say \\\"pay\\\"\"), or a
-- reference to a GIVEN parameter ('DEParam' \"driver\"). The JS runtime
-- resolves DEParam against the request's @arguments@ bag at evaluation time,
-- giving record-typed parties their actual value (which the wire envelope then
-- tags with the record type name).
--
-- The name and the source are told apart so that the runtime can print the
-- trace's source text as L4: a name with a space is backticked there, source
-- text is printed as given. On the wire both are the same bare string, so a
-- runtime that does not know the difference reads a bundle correctly; the
-- difference travels in a sibling key of the obligation, @partyKind@ \/
-- @actionKind@ = @"name"@, which such a runtime ignores. A bundle compiled
-- before the key existed has none, and the runtime prints its literals as
-- given. The party of an explicit @BREACH BY@ is told the same way, in the
-- breach's @byKind@.
data DeonticExpr
  = DEName    !Text
  | DELiteral !Text
  | DEParam   !Text
  deriving stock (Eq, Show)

-- | Minimal evaluable AST for IF guards inside deontic contracts.
-- Walked by the JS runtime against the request's @arguments@ bag.
-- Covers @<recordParam>'s <field> EQUALS <literal>@, the only shape
-- the M6 corpus exercises today; new constructors land here as
-- fixtures need them.
data DeonticGuard
  = DGEquals !DeonticGuard !DeonticGuard
  | DGProj   !DeonticGuard !Text   -- ^ record-field projection
  | DGVar    !Text                 -- ^ parameter reference
  | DGLitNum !Double               -- ^ numeric literal
  | DGLitStr !Text                 -- ^ string literal
  | DGLitBool !Bool                -- ^ boolean literal
  | DGAnd    !DeonticGuard !DeonticGuard
  | DGOr     !DeonticGuard !DeonticGuard
  | DGNot    !DeonticGuard
  | DGLt     !DeonticGuard !DeonticGuard
  | DGGt     !DeonticGuard !DeonticGuard
  | DGLeq    !DeonticGuard !DeonticGuard
  | DGGeq    !DeonticGuard !DeonticGuard
  deriving stock (Eq, Show)

-- | Per-function pretty-printed strings for the M5 trace tree. These
-- mirror what 'L4.Print.prettyLayout' would emit on the corresponding
-- 'Expr' / 'Name' on jl4-service's interpreter side, so we can match
-- 'traceToReasoning' output byte-for-byte without re-implementing the
-- pretty-printer in JavaScript.
data TraceMeta = TraceMeta
  { tmFnNamePretty  :: !Text   -- ^ Function name with backticks if needed (e.g. @\`is eligible\`@).
  , tmBodyPretty    :: !Text   -- ^ Pretty-printed function body — the source the trace shows.
  , tmParamPretties :: ![Text] -- ^ Pretty-printed parameter references, in declaration order.
  , tmNodes         :: ![TraceNode] -- ^ M5 slice 2C — per-subexpression trace metadata, indexed by 'tnId'.
  , tmFnValueNodeId :: !Int
    -- ^ M5 slice 4A — id of the synthetic "fn-value" trace node (the
    -- one rendered as @Result: \<function\>@ in jl4-service). The
    -- instrumented @<fn>$trace@ codegen emits a single
    -- @__l4_trace_enter(this id)@ / @__l4_trace_exit(0, 4)@ pair at the
    -- function entry, so every call site — top-level or nested — gets
    -- the fn-value as a sibling of the body trace, matching
    -- @traceToReasoning@'s @[arg-evals, fn-value, body]@ shape.
  }

-- | One trace-tree node's compile-time metadata. The lowering's
-- @<fn>$trace@ variant calls @__l4_trace_enter(tnId)@ and
-- @__l4_trace_exit(box, tnResultKind)@ around each traceable subexpression
-- in pre-order traversal; the runtime uses these to build the Reasoning
-- tree, looking up 'tnExampleCode' for each node by ID.
--
-- 'tnResultKind' matches the kind constants in @renderTraceResult@ in
-- @runtime/jl4-runtime.mjs@:
--   0 = NUMBER (rational handle) ; 1 = BOOLEAN (0/1) ;
--   2 = STRING (f64-boxed pointer) ; 3 = OTHER (best-effort).
data TraceNode = TraceNode
  { tnId          :: !Int
  , tnExampleCode :: !Text
  , tnResultKind  :: !Int
  , tnSpecial     :: !(Maybe Text)
    -- ^ M5 slice 4A — flags that ask the runtime to reshape a node's
    -- sub-tree to match jl4-service's @traceToReasoning@.
    --
    --   * @\"AND\"@, @\"OR\"@, @\"IMPLIES\"@ — the built-in connectives.
    --     jl4-core evaluates their right operand only when the left does
    --     not decide (UNKNOWN-EVALUATION-SPEC §4.4), while the eager wasm
    --     codegen may emit both operand frames, so the runtime drops the
    --     rhs child when the lhs decided: FALSE for AND and IMPLIES, TRUE
    --     for OR. The connectives are frames, not closures, so there is no
    --     @IF@ sub-tree to synthesise.
    --   * @\"FN_VALUE\"@ — synthetic fn-value frame emitted at the
    --     start of every @<fn>$trace@; renders as @Result: \<function\>@.
    --   * @\"PROJ\"@ (M5 slice 4G) — property selector @record's
    --     field@; the runtime synthesises a 4-level @field OF record@ /
    --     fn-value / @CONSIDER … THEN field@ / bound-var sub-tree
    --     matching jl4-core's desugaring of @Proj@.
    --
    -- 'Nothing' for ordinary expressions (no desugar injection needed).
  , tnProj        :: !(Maybe ProjData)
    -- ^ M5 slice 4G — pre-baked strings the runtime needs to render
    -- the @Proj@ desugar sub-tree. Only set when 'tnSpecial' is @Just
    -- \"PROJ\"@.
  , tnReturnSchema :: !(Maybe RetSchema)
    -- ^ M5 — minimal type tree describing this subexpression's result.
    -- Lets the runtime walk wasm memory and reconstruct compound
    -- results (LIST, MAYBE, records) the body allocates inline —
    -- without this, the trace shows a raw pointer like @5.494e-321@.
    -- Only populated when 'tnResultKind' is 3 (compound / @OTHER@);
    -- 'Nothing' otherwise to keep the per-node JSON compact.
    --
    -- Wraps the 'Parameter' shape in an explicit @RSMaybe@ constructor
    -- because the standard @typeToParameter@ collapses @MAYBE T@ to
    -- @T@ (the JSON-schema-style \"optional field\" convention), but
    -- the runtime needs to know whether to decode a MAYBE block or a
    -- bare scalar.
  , tnBindingLabel :: !(Maybe Text)
    -- ^ M5 — when set, this node wraps a @WHERE@ / @LET IN@ binding's
    -- evaluation. The runtime prepends the label to the trace
    -- node's @exampleCode@ array (so the wire shape becomes
    -- @[\"income\", \"taxable income OF tp\"]@), matching jl4-core's
    -- @labelExample (Just resolved)@ in @traceToReasoning@.
  }

-- | M5 — minimal return-type tree the runtime walker consumes to
-- decode wasm-allocated compound results into JS values. Mirrors the
-- pieces of @Parameter@ that affect layout, plus an explicit
-- 'RSMaybe' wrapper that @typeToParameter@ otherwise collapses away.
--
-- Layout the runtime expects at the pointer:
--   * @RSScalar t@      — the raw f64 IS the value (decoded by kind).
--   * @RSMaybe inner@   — 16 bytes: tag (8B, 0 = NOTHING) + payload (8B).
--   * @RSList items@    — cons cells: { item (8B), tail (8B) }, NULL = end.
--   * @RSRecord ord f@  — @length ord * 8@ bytes; field @ord[i]@ lives at
--                         offset @i*8@; type per @lookup ord[i] f@.
data RetSchema
  = RSScalar !Text                         -- ^ "number", "boolean", "string", "date", "time", "datetime"
  | RSEnum !Text ![Text]                   -- ^ JSON type + enum members
  | RSMaybe !RetSchema
  | RSList !RetSchema
  | RSRecord !Text ![Text] !(Map Text RetSchema)
    -- ^ record type-name, field order, per-field schema

-- | M5 slice 4G — every @Proj@ trace node carries the strings its
-- desugared sub-tree needs. All of them are computed at compile time
-- via @Print.prettyLayout@ + a walk of the record type's declared
-- field list, so the runtime never has to re-pretty-print anything.
data ProjData = ProjData
  { pdAppForm     :: !Text   -- ^ e.g. @\"attendees OF order\"@
  , pdFieldName   :: !Text   -- ^ e.g. @\"attendees\"@ or @\"\`event capacity\`\"@
  , pdConsiderEx  :: !Text   -- ^ pre-baked CONSIDER body — multi-line indented form jl4-core emits
  }

-- | Complete schema for a compiled @.wasm@ module.
data WasmBundle = WasmBundle
  { bundleWasmFile :: !Text        -- ^ Relative path to the .wasm binary
  , bundleVersion  :: !Text        -- ^ Content-derived version hash
  , bundleExports  :: ![FunctionExport]
  , bundleStateGraphs :: ![StateGraphExport]
    -- ^ Precomputed state graphs for the module (M3). Empty unless the
    -- module has regulative rules.
  , bundleHelpers :: ![(Text, TraceMeta)]
    -- ^ M5 — TraceMeta for every non-@export'd 'Decide' that the
    -- lowering still emits a @<fn>$trace@ variant for. The runtime's
    -- per-frame node lookup keys off @wasmSymbol@; without this map,
    -- nested calls from an exported function into a helper resolve
    -- their node IDs against the caller's table and render garbage.
    -- Key is the helper's sanitized wasm symbol; the order is the
    -- module's source order so the JSON is stable across builds.
  }

-- | A precomputed state graph, baked into the schema at compile time.
--
-- State graphs are a pure function of the regulative structure of the
-- AST, so we extract and render them (including the Graphviz DOT) here
-- — byte-identical to what jl4-service produces at request time via
-- @StateGraph.stateGraphToDot defaultStateGraphOptions@ — and the proxy
-- serves the @state-graphs@ routes straight from this, with no runtime
-- evaluation. State graphs are module-level (keyed by their own name),
-- exactly as jl4-service treats them.
data StateGraphExport = StateGraphExport
  { sgeName :: !Text   -- ^ Graph name (= jl4-service's @StateGraphInfo.graphName@)
  , sgeDot  :: !Text   -- ^ Graphviz DOT, byte-identical to the service's single-graph route
  }

-- ---------------------------------------------------------------------------
-- Name sanitization — must match jl4-service exactly
-- ---------------------------------------------------------------------------

-- | Sanitize a property name for use as a JSON property key.
-- Matches jl4-service\/src\/Shared.hs exactly.
sanitizePropertyName :: Text -> Text
sanitizePropertyName name =
  let s = Text.map (\c -> if isAlphaNum c || c == '_' || c == '.' || c == '-' then c else '-') name
      s' = collapseHyphens $ Text.dropWhile (== '-') $ Text.dropWhileEnd (== '-') s
  in if Text.null s' then "_unnamed" else s'
 where
  collapseHyphens t =
    let collapsed = Text.replace "--" "-" t
    in if collapsed == t then t else collapseHyphens collapsed

-- | Sanitize a function name for use as an API/HTTP identifier.
-- Same rule as property names (spaces → hyphens, collapsed).
sanitizeFunctionName :: Text -> Text
sanitizeFunctionName = sanitizePropertyName

-- | Sanitize a name for use as a WASM export symbol (@func.func \@name@).
-- WASM/LLVM linker symbols must be C identifiers: alphanumeric + underscore,
-- not starting with a digit. We replace the sanitized property name's
-- hyphens with underscores to produce a valid symbol.
sanitizeWasmSymbol :: Text -> Text
sanitizeWasmSymbol name =
  let sanitized = sanitizePropertyName name
      withUnderscores = Text.map (\c -> if c == '-' || c == '.' then '_' else c) sanitized
  in if Text.null withUnderscores
       then "_unnamed"
       else case Text.uncons withUnderscores of
         Just (c, _) | not (isAlphaNum c) && c /= '_' -> "_" <> withUnderscores
         Just (c, _) | c >= '0' && c <= '9' -> "_" <> withUnderscores
         _ -> withUnderscores

-- ---------------------------------------------------------------------------
-- Bundle construction from a resolved L4 module
-- ---------------------------------------------------------------------------

-- | Build the schema bundle for all @\@export@\-ed functions in a module.
-- The bundle is then serialized to disk as @.schema.json@.
--
-- 'InfoMap' is threaded in to seed M5's per-subexpression trace metadata
-- ('TraceMeta.tmNodes') — its result-kind classification queries each
-- expression's type at request-pretty-printing time. Older call sites
-- that don't have an 'InfoMap' should use 'bundleExportsNoInfo' (which
-- passes 'Map.empty') and accept best-effort syntactic result kinds.
bundleExports
  :: Text
  -> Text
  -> InfoMap
  -> EntityInfo
    -- ^ Typechecker's entity-info map. Used by 'enrichReturnTypes' to
    -- fill in @exportReturnType@ for @MEANS@ / @DECIDE … IS@ decides
    -- that have no explicit @GIVETH@ — without this the schema's
    -- 'returnType' falls back to @"unknown"@ and the runtime unmarshals
    -- a NUMBER return as its raw f64 bit-pattern (e.g.
    -- @squared 1@ → @5e-324@ instead of @1@).
  -> Module Resolved
  -> [Module Resolved]
  -> WasmBundle
bundleExports wasmPath version infoMap entInfo resolvedModule0 depModules0 =
  -- Merge DECLAREs from imported modules so record/enum types defined in
  -- IMPORTed files are visible when expanding parameter schemas.
  --
  -- A record update is elaborated first, as the lowering does
  -- (RECORD-UPDATE-SPEC R3.1).
  let resolvedModule = elaborateUpdates resolvedModule0
      depModules = map elaborateUpdates depModules0
      declares = declaresByUnique (resolvedModule : depModules)
      -- 'enrichParamTypes' fills bare-head params (@DECIDE factorial x IS@,
      -- no GIVEN) from the typechecker's inferred Fun type. Without it the
      -- param schema defaults to {"type":"object"}, marshalArg turns the
      -- JSON number into a struct pointer of 0.0, and 0.0 as a rational-pool
      -- handle aliases the interned literal 0 — so factorial returned 1 for
      -- EVERY input, silently.
      -- A rule the export check refuses is left out, as jl4-service leaves it
      -- out of a deployment ('withoutRefused').
      shapeEnv = shapeEnvFromDeclares (foldMap moduleDeclares (resolvedModule : depModules)) entInfo
      exports  = withoutRefused (checkExports shapeEnv depModules resolvedModule)
                   (enrichParamTypes entInfo
                     (enrichReturnTypes entInfo (getExportedFunctions resolvedModule)))
      -- Whether evaluating a definition may reach a REFUSE, following the
      -- names it calls through this module and every module it imports.
      mayRefuse = not . Set.null . refusalReasons (resolvedModule : depModules)
      stateGraphs =
        [ StateGraphExport sg.sgName (stateGraphToDot defaultStateGraphOptions sg)
        -- The diagrams are drawn from the module as written, as the decision
        -- service draws them.
        | sg <- extractStateGraphs resolvedModule0
        ]
      exportedSymbols = Set.fromList
        [ sanitizeWasmSymbol ef.exportName | ef <- exports ]
      -- Walk dependency modules (e.g. the prelude) too — they contribute
      -- helpers that the main module's body can call, and the lowering
      -- emits @<fn>$trace@ for each. Main-module decides take precedence
      -- on key collision (later entries overwrite earlier in the Map).
      --
      -- Known limitation: prelude helpers that share a source name
      -- (e.g. several WHERE-local @go@ functions across @count@,
      -- @foldr@, @foldl@, @reverse@, @sum@) collide under their
      -- sanitized symbol. The wasm side disambiguates via arity
      -- mangling after closure conversion (so the body's call site
      -- and the func.func definition agree on @go__2@/@go__3@); the
      -- schema can't replicate that without rerunning the lift, so
      -- the runtime will pick whichever helper was last in source
      -- order for the colliding key. Worst case: a helper's trace
      -- renders with another helper's text — text-only divergence
      -- past byte ~1500 in tickets-available / waitlist-position.
      -- Pair each Decide with its POST-CLOSURE arity (= the SSA arity
      -- Lower.hs's @lowerLocalDecl@ assigns after closure conversion).
      -- The lowering's @dedupAndSynthExterns@ mangles overloaded names
      -- by this exact arity; mirroring it here lets the schema build a
      -- @helperTraceMeta@ key the runtime can disambiguate on.
      --
      -- The checker's types are the main module's and are found by their place,
      -- which does not name the file, so an import's helper is given none.
      allHelperDecideArities =
        [ (IV.empty, d) | m <- depModules, d <- collectAllDecidesWithArity m ]
        ++ [ (infoMap, d) | d <- collectAllDecidesWithArity resolvedModule ]
      symbols = sharedNameSymbols resolvedModule depModules
      helperDecides =
        [ (sym, types, d)
        | (types, (d@(MkDecide _ _ (MkAppForm _ headRes _ _) _), arity)) <- allHelperDecideArities
        , let bareSym = Map.findWithDefault (decideWasmSymbol d) (getUnique headRes) symbols
              -- Always-mangle convention. Lower.hs's
              -- @__l4_trace_enter_fn@ uses the same key shape so the
              -- runtime's @nodesByFn@ lookup matches per-helper, even
              -- when several Decides share a sanitized source name
              -- (e.g. the prelude's @go@ in @foldr@'s WHERE versus
              -- @count@'s WHERE — different post-closure arities, so
              -- different mangled keys).
              sym = bareSym <> "__" <> Text.pack (show arity)
        , not (Set.member bareSym exportedSymbols)
        ]
      -- Function name → GIVETH type, gathered across every @Decide@ in
      -- the module + its deps. Used by 'collectTraceNodes' to classify
      -- the result kind of a call @App f args@ when 'infoMap' has no
      -- entry — happens for prelude bodies whose source ranges aren't
      -- in the main module's typechecker info.
      allFnDecides =
        concatMap collectAllDecides depModules
        ++ collectAllDecides resolvedModule
        ++ map (.exportDecide) exports
      fnReturnTypes :: Map Unique (Type' Resolved)
      fnReturnTypes = Map.fromListWith (\_new old -> old)
        [ (getUnique headRes, retTy)
        | MkDecide _ (MkTypeSig _ _ (Just (MkGivethSig _ retTy))) appF _ <- allFnDecides
        , let MkAppForm _ headRes _ _ = appF
        ]
      -- Decides with no @GIVETH@: their inferred return type defaults
      -- to NUMBER in the Lowering ('retType' falls back to
      -- 'l4BoolType' when the typeSig has no giveth, but most prelude
      -- helpers without a GIVETH are number-shaped — count's @go@,
      -- @at@'s recursive helper, etc.). Mirror that default here so
      -- a call into these helpers renders as kind 0 instead of an
      -- unrenderable raw-pointer kind 3.
      unannotatedFns :: Set.Set Unique
      unannotatedFns = Set.fromList
        [ getUnique headRes
        | MkDecide _ (MkTypeSig _ _ Nothing) appF _ <- allFnDecides
        , let MkAppForm _ headRes _ _ = appF
        ]
      -- 'Map.fromList' keeps the LAST entry per key, but the wasm
      -- side's 'registerDependencyModule' / 'lowerDecide' dedup keeps
      -- the FIRST: a second @Decide@ with a sanitized name that's
      -- already in 'funcSigs' gets skipped. Mirror that so the schema's
      -- metadata for a colliding helper (e.g. the two @max@s — one
      -- NUMBER, one MAYBE NUMBER) describes whichever wasm function
      -- actually runs, not the one whose definition came later.
      -- Match Lower.hs's @dedupByName@ semantics. The @s.functions@
      -- list is accumulated newest-first by @lowerDecide@ but
      -- @lowerModuleWithDepsInfo@ reverses it before
      -- @dedupAndSynthExterns@ sees it, so @dedupByName@ scans in
      -- source-chronological order keeping the FIRST occurrence
      -- per mangled name. Mirror by keeping the FIRST helperDecide
      -- per (mangled) key. Combined with @hasFunParam@ filtering
      -- (Lower skips Decides whose signature has a function-typed
      -- param), this matches which @go__N@ body actually exists
      -- at the wasm side.
      helperMetas =
        Map.toList $ Map.fromListWith (\_new old -> old)
          [ (sym, buildTraceMetaFromDecide types declares fnReturnTypes unannotatedFns [] d)
          | (sym, types, d) <- helperDecides
          ]
  in WasmBundle
       { bundleWasmFile = wasmPath
       , bundleVersion  = version
       , bundleExports  = map (buildExport mayRefuse infoMap declares fnReturnTypes unannotatedFns) exports
       , bundleStateGraphs = stateGraphs
       , bundleHelpers     = helperMetas
       }

-- | M5 — every 'Decide' in the module tree, paired with its
-- "post-closure arity" — the SSA-level arity Lower.hs's
-- 'lowerLocalDecl' would assign after closure conversion. Top-level
-- Decides have arity equal to their source param count (no captures).
-- Nested @WHERE@ / @LET IN@ locals add captures: free vars in the
-- body that resolve to a binding visible at the local's definition
-- point (= the parent function's params + ancestors' params +
-- previously-defined siblings).
--
-- This matches the arity Lower's @dedupAndSynthExterns@ uses to
-- mangle overloaded names, so the schema can build the same
-- @helperTraceMeta@ key the runtime's @__l4_trace_enter_fn@ pushes.
collectAllDecidesWithArity :: Module Resolved -> [(Decide Resolved, Int)]
collectAllDecidesWithArity (MkModule _ _ section) = goSection topNames section
  where
    topNames = Set.fromList
      [ rawNameToText (rawName (getActual h))
      | d <- topLevelDecides
      , let MkDecide _ _ (MkAppForm _ h _ _) _ = d
      ]
    topLevelDecides = goSectionTop section
      where
        goSectionTop (MkSection _ _ _ _ decls) = concatMap goDeclTop decls
        goDeclTop = \case
          Decide _ d  -> [d]
          Section _ s -> goSectionTop s
          _           -> []

    goSection :: Set.Set Text -> Section Resolved -> [(Decide Resolved, Int)]
    goSection scope (MkSection _ _ _ _ decls) = concatMap (goDecl scope) decls

    goDecl :: Set.Set Text -> TopDecl Resolved -> [(Decide Resolved, Int)]
    goDecl scope = \case
      Decide _ d
        | hasFunParam d ->
            -- Skip: this Decide is registered as an extern by Lower
            -- and its WHERE locals never become wasm functions.
            []
        | otherwise ->
            let arity = decideArity scope d
            in (d, arity) : goDecideBody scope d
      Section _ s -> goSection scope s
      _           -> []

    -- Mirror Lower's @sigHasFunctionParam@ check — Decides with
    -- a function-typed parameter are NEVER lowered as a body in the
    -- wasm output (Lower's @registerDependencyModule@ calls
    -- @registerExternDecide@ for them). Their nested @WHERE@ helpers
    -- never become wasm functions either, since Lower never enters
    -- the body. Schema must skip them too — otherwise
    -- @helperTraceMeta@ describes helpers that don't exist at the
    -- wasm level and runtime lookups for the wasm helpers that DO
    -- exist (e.g. @count@'s @go__2@) land on the wrong entry
    -- (foldr's @go@, also at the schema's arity 2 — though only
    -- because Lower's @freeVarsOfExpr@ doesn't catch @cons@ as a
    -- captured variable in @cons OF x, go xs@).
    hasFunParam :: Decide Resolved -> Bool
    hasFunParam (MkDecide _ (MkTypeSig _ (MkGivenSig _ ps) _) _ _) =
      any optionallyTypedParamIsFun ps

    optionallyTypedParamIsFun :: OptionallyTypedName Resolved -> Bool
    optionallyTypedParamIsFun (MkOptionallyTypedName _ _ mty _) =
      case mty of
        Just ty -> isFunctionType ty
        Nothing -> False

    isFunctionType :: Type' Resolved -> Bool
    isFunctionType = \case
      Fun{}      -> True
      Forall _ _ inner -> isFunctionType inner
      _          -> False

    -- Captures-aware arity for a Decide: source params + free vars in
    -- the body that're visible in @scope@ (excluding the Decide's own
    -- params, top-level names, and its own name for recursion).
    decideArity :: Set.Set Text -> Decide Resolved -> Int
    decideArity scope (MkDecide _ _ (MkAppForm _ headRes params _) body) =
      let paramSet = Set.fromList (map (rawNameToText . rawName . getActual) params)
          selfName = rawNameToText (rawName (getActual headRes))
          -- Include top-level names in the "bound" set passed to
          -- 'freeVarsOfExpr' so a reference to another top-level
          -- Decide (e.g. @single brackets@ inside @brackets for
          -- status@'s body) doesn't show up as a free variable and
          -- get miscounted as a captured closure parameter. Lower's
          -- @lowerLocalDecl@ does the same: @knownTopLevels@ is
          -- folded into the bound set before captures are computed.
          freeInBody = freeVarsOfExpr body
            (paramSet <> Set.singleton selfName <> topNames)
          captures = Set.toList (Set.intersection freeInBody scope)
      in length params + length captures

    goDecideBody :: Set.Set Text -> Decide Resolved -> [(Decide Resolved, Int)]
    goDecideBody scope (MkDecide _ _ (MkAppForm _ _ params _) body) =
      let paramSet = Set.fromList (map (rawNameToText . rawName . getActual) params)
          innerScope = scope <> paramSet
      in goExpr innerScope body

    goExpr :: Set.Set Text -> Expr Resolved -> [(Decide Resolved, Int)]
    goExpr scope e = case e of
      Where _ b locals    -> goExpr scope b ++ goLocals scope locals
      LetIn _ locals b    -> goLocals scope locals ++ goExpr scope b
      App _ _ args        -> concatMap (goExpr scope) args
      AppNamed _ _ ns _   -> concatMap (\(MkNamedExpr _ _ ex) -> goExpr scope ex) ns
      And _ a b           -> goExpr scope a ++ goExpr scope b
      Or _ a b            -> goExpr scope a ++ goExpr scope b
      RAnd _ a b          -> goExpr scope a ++ goExpr scope b
      ROr _ a b           -> goExpr scope a ++ goExpr scope b
      Implies _ a b       -> goExpr scope a ++ goExpr scope b
      Equals _ a b        -> goExpr scope a ++ goExpr scope b
      Not _ a             -> goExpr scope a
      Plus _ a b          -> goExpr scope a ++ goExpr scope b
      Minus _ a b         -> goExpr scope a ++ goExpr scope b
      Times _ a b         -> goExpr scope a ++ goExpr scope b
      DividedBy _ a b     -> goExpr scope a ++ goExpr scope b
      Modulo _ a b        -> goExpr scope a ++ goExpr scope b
      Cons _ a b          -> goExpr scope a ++ goExpr scope b
      Leq _ a b           -> goExpr scope a ++ goExpr scope b
      Geq _ a b           -> goExpr scope a ++ goExpr scope b
      Lt _ a b            -> goExpr scope a ++ goExpr scope b
      Gt _ a b            -> goExpr scope a ++ goExpr scope b
      Proj _ r _          -> goExpr scope r
      IfThenElse _ c t f  -> goExpr scope c ++ goExpr scope t ++ goExpr scope f
      MultiWayIf _ gs e2  ->
        goExpr scope e2 ++ concatMap (\(MkGuardedExpr _ g b) -> goExpr scope g ++ goExpr scope b) gs
      Consider _ scr brs  ->
        goExpr scope scr ++ concatMap (\(MkBranch _ _ b) -> goExpr scope b) brs
      Lam _ _ b           -> goExpr scope b
      List _ es           -> concatMap (goExpr scope) es
      _                   -> []

    goLocals :: Set.Set Text -> [LocalDecl Resolved] -> [(Decide Resolved, Int)]
    goLocals _ [] = []
    goLocals scope (l:ls) = case l of
      LocalDecide _ d ->
        let arity = decideArity scope d
            selfName = case d of
              MkDecide _ _ (MkAppForm _ h _ _) _ ->
                rawNameToText (rawName (getActual h))
            scopeWithSelf = Set.insert selfName scope
        in (d, arity) : goDecideBody scope d ++ goLocals scopeWithSelf ls
      LocalAssume _ _ -> goLocals scope ls

-- Kept for back-compat with callers that don't need arity info —
-- they should migrate to 'collectAllDecidesWithArity'.
collectAllDecides :: Module Resolved -> [Decide Resolved]
collectAllDecides m = map fst (collectAllDecidesWithArity m)

-- Mirror of 'Lower.freeVarsOfExpr' — kept verbatim so Schema and
-- Lower agree on which variables a body captures. (Lower can't
-- export this without inducing an import cycle: Lower already
-- imports Schema for the bundle types.)
freeVarsOfExpr :: Expr Resolved -> Set.Set Text -> Set.Set Text
freeVarsOfExpr expr0 bound0 = go bound0 expr0
  where
    go bound = \case
      App _ n [] ->
        let nm = rawNameToText (rawName (getActual n))
        in if nm `Set.member` bound
             then Set.empty
             else Set.singleton nm
      App _ _ args -> Set.unions (map (go bound) args)
      AppNamed _ _ named _ ->
        Set.unions [go bound e | MkNamedExpr _ _ e <- named]
      And _ a b        -> Set.union (go bound a) (go bound b)
      Or _ a b         -> Set.union (go bound a) (go bound b)
      RAnd _ a b       -> Set.union (go bound a) (go bound b)
      ROr _ a b        -> Set.union (go bound a) (go bound b)
      Implies _ a b    -> Set.union (go bound a) (go bound b)
      Equals _ a b     -> Set.union (go bound a) (go bound b)
      Not _ a          -> go bound a
      Plus _ a b       -> Set.union (go bound a) (go bound b)
      Minus _ a b      -> Set.union (go bound a) (go bound b)
      Times _ a b      -> Set.union (go bound a) (go bound b)
      DividedBy _ a b  -> Set.union (go bound a) (go bound b)
      Modulo _ a b     -> Set.union (go bound a) (go bound b)
      Cons _ a b       -> Set.union (go bound a) (go bound b)
      Leq _ a b        -> Set.union (go bound a) (go bound b)
      Geq _ a b        -> Set.union (go bound a) (go bound b)
      Lt _ a b         -> Set.union (go bound a) (go bound b)
      Gt _ a b         -> Set.union (go bound a) (go bound b)
      Proj _ r _       -> go bound r
      IfThenElse _ c t e -> Set.unions [go bound c, go bound t, go bound e]
      MultiWayIf _ guards e -> Set.unions (go bound e : [Set.union (go bound g) (go bound b) | MkGuardedExpr _ g b <- guards])
      Consider _ s branches ->
        Set.union (go bound s) $ Set.unions
          [ go (bound <> patternBindNames p) b | MkBranch _ (When _ p) b <- branches ]
          <> Set.unions [ go bound b | MkBranch _ (Otherwise _) b <- branches ]
      Where _ b locals ->
        let (newBound, localFrees) = foldl stepLocal (bound, Set.empty) locals
        in Set.union (go newBound b) localFrees
      LetIn _ locals b ->
        let (newBound, localFrees) = foldl stepLocal (bound, Set.empty) locals
        in Set.union (go newBound b) localFrees
      Percent _ a   -> go bound a
      List _ xs     -> Set.unions (map (go bound) xs)
      Concat _ xs   -> Set.unions (map (go bound) xs)
      AsString _ a  -> go bound a
      Lam _ (MkGivenSig _ lamParams) b ->
        go (bound <> Set.fromList [rawNameToText (rawName (getActual p)) | MkOptionallyTypedName _ p _ _ <- lamParams]) b
      _ -> Set.empty

    stepLocal (bnd, frees) (LocalDecide _ (MkDecide _ _ af bdy)) =
      let MkAppForm _ h ps _ = af
          nm = rawNameToText (rawName (getActual h))
          inner = go (bnd <> Set.fromList (map (rawNameToText . rawName . getActual) ps)) bdy
      in (Set.insert nm bnd, frees <> inner)
    stepLocal (bnd, frees) (LocalAssume _ _) = (bnd, frees)

    patternBindNames :: Pattern Resolved -> Set.Set Text
    patternBindNames = \case
      PatVar _ n -> Set.singleton (rawNameToText (rawName (getActual n)))
      PatApp _ _ pats -> Set.unions (map patternBindNames pats)
      PatCons _ h t -> Set.union (patternBindNames h) (patternBindNames t)
      _ -> Set.empty

-- | A name that the language itself defines, and no file.
isBuiltin :: Resolved -> Bool
isBuiltin r = (getUnique r).moduleUri == builtinUri

-- | The name of a built-in, and nothing for a name that a file defines, which
-- may be spelled the same: a file may declare a type @Date@ of its own.
builtinName :: Resolved -> Text
builtinName r
  | isBuiltin r = rawNameToText (rawName (getActual r))
  | otherwise   = ""

-- | Every DECIDE in a module, descending into nested sections.
allModuleDecides :: Module Resolved -> [Decide Resolved]
allModuleDecides m = [ d | Decide _ d <- allTopDecls m ]

-- | Every top-level declaration in a module, descending into nested sections.
allTopDecls :: Module Resolved -> [TopDecl Resolved]
allTopDecls (MkModule _ _ section0) = goSection section0
  where
    goSection (MkSection _ _ _ _ decls) = concatMap goDecl decls
    goDecl = \case
      Section _ s -> goSection s
      d           -> [d]

-- | A WASM symbol of its own (@name__ovN@) for each rule and each @ASSUME@ that
-- would otherwise have the symbol of another one, keyed by its 'Unique', which
-- every reference to it carries.
--
-- A rule's symbol is its name, and the number of its inputs where a name is used
-- with more than one ('dedupAndSynthExterns'), which does not tell apart two
-- rules that the checker does: those of two files or of two sections, and those
-- whose inputs are of other types. A name that the main module exports stays
-- with the exported rule, since callers find it by that, and everything else of
-- that name gets another. Two exported rules of one name keep it both, and are
-- refused.
sharedNameSymbols :: Module Resolved -> [Module Resolved] -> Map Unique Text
sharedNameSymbols mainModule deps = Map.fromList
  [ (u, name <> "__ov" <> Text.pack (show (i :: Int)))
  | (name, members) <- Map.toList (Map.fromListWith (flip (<>)) named)
  , let others = Map.fromList [ (u, arity) | (u, arity) <- members, u `Set.notMember` exported ]
        groups
          | Map.size others < length members = [members]
          | otherwise = Map.elems (Map.fromListWith (flip (<>)) [ (arity, [(u, arity)]) | (u, arity) <- members ])
  , sharing <- groups
  , length sharing > 1
  , (i, u) <- zip [0 ..] (filter (`Map.member` others) (map fst sharing))
  ]
  where
    exported = Set.fromList
      [ getUnique h | d@(MkDecide _ _ (MkAppForm _ h _ _) _) <- allModuleDecides mainModule, isExportedDecide d ]
    named =
      [ (sanitizeWasmSymbol (rawNameToText (rawName (getActual h))), [(getUnique h, arity)])
      | (h, arity) <- concatMap (mapMaybe headOf . allTopDecls) (mainModule : deps)
      ]
    headOf = \case
      Decide _ (MkDecide _ _ (MkAppForm _ h params _) _) -> Just (h, length params)
      Assume _ (MkAssume _ _ (MkAppForm _ h params _) _ _) -> Just (h, length params)
      _ -> Nothing

decideWasmSymbol :: Decide Resolved -> Text
decideWasmSymbol (MkDecide _ _ (MkAppForm _ headRes _ _) _) =
  sanitizeWasmSymbol (rawNameToText (rawName (getActual headRes)))

buildExport :: (Decide Resolved -> Bool) -> InfoMap -> Declares -> Map Unique (Type' Resolved) -> Set.Set Unique -> ExportedFunction -> FunctionExport
buildExport mayRefuse infoMap declares fnReturnTypes unannotatedFns ef =
  let name        = ef.exportName
      isDeonticFn = case ef.exportReturnType of
        Just ty -> isDeonticType ty
        Nothing -> False

      -- Build the parameter map. Keys stay in their original L4 form
      -- (spaces, backticks, etc.) exactly like jl4-service does, so
      -- @remapArguments@ can translate sanitized incoming keys back to
      -- original ones at request time.
      baseParams  = buildParamsFromExported declares ef.exportParams
      paramsWithDeontic = if isDeonticFn
        then addDeonticParameters ef.exportReturnType baseParams
        else baseParams

      -- Parameter order in declaration order, using *original* L4 names.
      paramOrder_ = map (.paramName) ef.exportParams
                 ++ (if isDeonticFn then ["startTime", "events"] else [])
      -- M5 slice 2A: bake the pretty-printed strings the runtime needs
      -- to synthesise a 'Reasoning' tree on @?trace=full@. We pretty-print
      -- the function's name, body, and parameter references via the same
      -- 'L4.Print.prettyLayout' jl4-service uses, so the trace strings
      -- match byte-for-byte. Slice 2A populates the outer shell; slice 2B
      -- adds per-subexpression node IDs alongside.
      traceMeta_ = buildTraceMeta infoMap declares fnReturnTypes unannotatedFns ef
      -- M6: extract the regulative contract structure for deontic
      -- functions so the runtime's JS interpreter can walk it against
      -- the @events@ stream. Non-deontic / non-Regulative bodies
      -- get 'Nothing' and the WASM path stays authoritative.
      deonticContract_ = if isDeonticFn
        then extractDeonticContract (`Set.member` Set.fromList (map (.paramName) ef.exportParams)) ef.exportDecide
        else Nothing
      -- Structured return-type schema (records / enums / scalars / lists),
      -- used by the JS runtime to unmarshal record-typed returns. Falls back
      -- to 'Nothing' for shapes we can't recover, in which case the runtime
      -- uses the display 'returnType' string for primitive unmarshaling.
      returnSchema_ = ef.exportReturnType >>= typeToRetSchema declares Set.empty
      -- A DEONTIC function whose body we could NOT reduce to a
      -- 'DeonticContract' tree has no interpretable representation on the
      -- WASM side: the compiled wasm body is only a @0.0@ placeholder (the
      -- real evaluation is the JS interpreter walking @deonticContract@),
      -- so a null tree would make the runtime's null-contract guard throw
      -- at evaluate time rather than at schema-build time. Worse, if the
      -- (unrelated) lowering diagnostic that currently downgrades such a
      -- function were ever fixed, 'applyDiagnostics' would leave it at
      -- @supported: true@ with a null contract — a silent landmine. Refuse
      -- loudly and structurally here instead, so the caller is routed to
      -- the jl4-service fallback (the reference) rather than a wasm module
      -- that cannot evaluate the contract. Extraction ('extractDeonticContract'
      -- / 'deontonToContract') returns 'Nothing' — fail-closed — for any
      -- construct that would otherwise be lost in translation and produce a
      -- silent wrong answer: an IF guard that is a helper-call application
      -- ('exprToGuard' only handles operators/projections/nullary vars); an
      -- action carrying a PROVIDED guard (which the runtime never evaluates);
      -- a non-literal deadline (only a numeric literal survives the runtime's
      -- @Number(deadline)@ — a computed one becomes NaN and never lapses); or a
      -- present-but-unextractable HENCE/LEST continuation. Refusing is the
      -- correct (right-answer-preserving) outcome, per the refuse-vs-silent-wrong
      -- bias.
      deonticExtractionFailed = isDeonticFn && isNothing deonticContract_

      -- Fail-closed ABI guard (the enum-with-data refusal, raised to the
      -- altitude where it is actually decidable). The JS runtime unmarshals a
      -- WASM return one of two ways: from 'returnSchema' (records / enums /
      -- lists / optionals whose parts are all decodable), or — for a plain
      -- scalar — from the display 'returnType' string. A return type that is
      -- NEITHER has no faithful decoding: e.g. an enum-with-data
      -- (@ONE OF … HAS …@), or any record / list / optional that transitively
      -- contains one, for which 'typeToRetSchema' returns 'Nothing'. The WASM
      -- side lowers such constructors to a bare tag / pointer f64, so serving
      -- the raw return at @supported:true@ silently drops the payload (Iron
      -- Rule 2 — the cardinal sin). Refuse instead, so the export ships
      -- @supported:false@ and routes to the reference evaluator. This subsumes
      -- the older syntactic-GIVETH guard, which keyed on the written return
      -- type and thus missed inferred returns (no GIVETH) and enum-with-data
      -- nested inside a record / list / optional head. Peeling Forall / Fun
      -- mirrors 'returnTypeDisplay', so an inferred scalar return arriving
      -- Fun-wrapped is still recognised as a scalar and stays supported.
      -- Exemptions: deontic returns (decoded via 'deonticContract' — and
      -- guarded separately by 'deonticExtractionFailed' above) and an
      -- unknown return type (@exportReturnType = Nothing@ — behaviour
      -- unchanged; we cannot decide what we cannot see).
      -- A return whose schema the production decoder cannot walk is
      -- unmarshallable. 'typeToRetSchema = Nothing' covers enum-with-data
      -- and anything transitively containing it. An 'RSList' anywhere in an
      -- OTHERWISE-decodable schema is ALSO unmarshallable: the production
      -- decoder 'unmarshalWithSchema' (jl4-runtime.mjs) has no list case —
      -- it returns @undefined@ for @kind:"list"@, so a LIST-OF-scalar return
      -- falls through to a raw-scalar decode (ships the f64 pointer bits) and
      -- a record's list field decodes to @null@, silently dropping the list
      -- (Iron Rule 2 — the cardinal sin). Refuse both so they route to the
      -- reference evaluator. (The trace walker 'walkWasmValue' DOES decode
      -- lists, so we leave 'typeToRetSchema'/'returnSchema' list-aware for
      -- trace purposes and gate only here, at the serving-decodability
      -- altitude.)
      unmarshallableReturn = case peelReturnType <$> ef.exportReturnType of
        Just ty
          | not isDeonticFn
          , retUndecodable (typeToRetSchema declares Set.empty ty)
          -> Just (unmarshallableReturnReason (returnTypeDisplay (Just ty)))
        _ -> Nothing

      -- A REFUSE has no WASM image: the compiled module cannot stop with a
      -- reason. So an export from which evaluation may reach a REFUSE is
      -- marked unsupported here, and the WASM backend does not run it: the
      -- runtime's 'invokeFunction' declines it, and so does @jl4-mlir run@,
      -- each naming this reason and sending the caller to jl4-service,
      -- which raises the refusal. The REFUSE may be written in the export's
      -- body, in any clause of a regulative rule, or in a definition the body
      -- names, in this module or in one it imports ('refusalReasons'). The
      -- lowering marks only a REFUSE in the body it lowers, so a REFUSE
      -- reached through a called definition needs this mark.
      refuseInBody = mayRefuse ef.exportDecide

      -- The schema-build refusal guards: a REFUSE first; the other two
      -- compose disjointly: the deontic-extraction guard fires only when
      -- 'isDeonticFn', the unmarshallable-return guard only when not.
      ownReason
        | refuseInBody = Just refuseUnsupportedReason
        | deonticExtractionFailed =
            Just "DEONTIC contract could not be extracted to a schema tree the \
                   \runtime interpreter can walk: the regulative body uses a \
                   \construct the extractor does not represent (e.g. an IF guard \
                   \that is a helper-call application, an action carrying a \
                   \PROVIDED guard, a non-literal deadline that would evaluate to \
                   \NaN in the runtime, or an unextractable HENCE/LEST branch). \
                   \Interpreting it would risk a wrong answer, so the WASM backend \
                   \refuses and routes to the jl4-service fallback."
        | Just reason <- unmarshallableReturn = Just reason
        | otherwise = Nothing
      -- The lowering has no image of an EITHER: it lowers neither LEFT nor
      -- RIGHT, and a pattern on one matches every value, and the runtime
      -- reads no {"LEFT": [v]} or {"RIGHT": [v]} input. So an export with an
      -- EITHER in an input or its result, at any depth, is marked
      -- unsupported, as a REFUSE is, and is evaluated by jl4-service, which
      -- reads and writes that form.
      eitherInSignature = signatureHasEither declares ef
      -- Nor does its runtime read or write a constructor that carries data in
      -- the tagged form, {"Card": {its fields}} (wire-form card J1, option A;
      -- HATBOX), nor the oneOf of a type that has both kinds of constructor
      -- (MULLET): such an export is marked unsupported too (assumed, not
      -- ruled).
      taggedInSignature = signatureHas (\n d -> isTaggedDecl d && not (isRecordLikeDecl n d)) declares ef
      -- A type whose only constructor is named like it and carries fields is a
      -- record on every other surface, its fields alone, and its own reason
      -- says so. The lowering does not take it for one: measured on
      -- 2026-11-20, with the mark removed, the runtime stopped on such an
      -- input ("Cannot read properties of undefined") and answered 0 for such
      -- a result, where a record declared HAS answers both. So it stays
      -- unsupported (assumed, not ruled; review of #779, 2026-11-20).
      recordLikeInSignature = signatureHas isRecordLikeDecl declares ef
      unsupportedReasons =
        maybeToList ownReason
          <> [ eitherUnsupportedReason | eitherInSignature ]
          <> [ taggedUnsupportedReason | taggedInSignature ]
          <> [ recordLikeUnsupportedReason | recordLikeInSignature ]
          <> [ maybeInsideUnsupportedReason | inputHasMaybeInside declares ef ]
  in FunctionExport
       { apiName     = sanitizeFunctionName name
       , wasmSymbol  = sanitizeWasmSymbol name
       , description = Text.strip ef.exportDescription
       , parameters  = paramsWithDeontic
       , returnType  = returnTypeDisplay ef.exportReturnType
       , returnSchema = returnSchema_
       , isDeontic   = isDeonticFn
       , paramOrder  = paramOrder_
       -- Assume compilable unless a schema-build guard above already
       -- refused (evaluation may reach a REFUSE, DEONTIC extraction failure,
       -- an unmarshallable ABI return, or an EITHER or a constructor that
       -- carries data in the signature); 'applyDiagnostics' additionally
       -- downgrades functions the lowering flagged as unsupported (that pass
       -- only ever downgrades, never re-upgrades).
       , supported   = null unsupportedReasons
       , unsupportedReason =
           if null unsupportedReasons then Nothing else Just (Text.intercalate "; " unsupportedReasons)
       , traceMeta   = Just traceMeta_
       , deonticContract = deonticContract_
       }

-- | Why an export from which evaluation may reach a REFUSE is unsupported.
refuseUnsupportedReason :: Text
refuseUnsupportedReason = "REFUSE is not supported by the WASM backend"

-- | Why an export with an EITHER in an input or its result is unsupported.
eitherUnsupportedReason :: Text
eitherUnsupportedReason = "EITHER in an input or the result is not supported by the WASM backend"

-- | Why an export with a constructor that carries data in an input or the
-- result is unsupported.
taggedUnsupportedReason :: Text
taggedUnsupportedReason = "a constructor that carries data, in an input or the result, is not supported by the WASM backend"

-- | Why an export with a type whose only constructor is named like it and
-- carries fields, in an input or the result, is unsupported.
recordLikeUnsupportedReason :: Text
recordLikeUnsupportedReason = "a type whose only constructor is named like it and carries fields, read as a record, in an input or the result, is not supported by the WASM backend"

-- | Why an export with a MAYBE inside a LIST or a MAYBE, in an input, is
-- unsupported: the schema keeps a MAYBE only as an input or a field that may be
-- left out, so the runtime would store the inner one as if it were no MAYBE.
maybeInsideUnsupportedReason :: Text
maybeInsideUnsupportedReason = "a MAYBE inside a LIST or a MAYBE, in an input, is not supported by the WASM backend"

-- | A type whose only constructor is named like it and carries fields
-- ('recordLikeConstructor'), given the type's name.
isRecordLikeDecl :: Text -> TypeDecl Resolved -> Bool
isRecordLikeDecl typeName decl = isJust (recordLikeConstructor typeName decl)

-- | A type declared with a constructor that carries fields.
isTaggedDecl :: TypeDecl Resolved -> Bool
isTaggedDecl = \case
  EnumDecl _ cons -> any (\(MkConDecl _ _ fs) -> not (null fs)) cons
  _ -> False

-- | Does an input or the result of this export hold an EITHER, at any depth:
-- in a LIST, a MAYBE, a type's argument, a record's field, a constructor's
-- field, or behind a synonym? A declared type is looked at once, so a record
-- that contains itself ends the walk.
signatureHasEither :: Declares -> ExportedFunction -> Bool
signatureHasEither = signatureHasType (\name _ -> getUnique name == eitherUnique) (\_ _ -> False)

-- | Does an input hold a MAYBE inside a LIST or a MAYBE, at any depth?
inputHasMaybeInside :: Declares -> ExportedFunction -> Bool
inputHasMaybeInside declares ef = signatureHasType holdsMaybe (\_ _ -> False) declares ef { exportReturnType = Nothing }
  where
    holdsMaybe name args = builtinName name `elem` ["LIST", "MAYBE"] && any isMaybe args
    isMaybe = \case
      TyApp _ name _
        | builtinName name == "MAYBE" -> True
        | Just (MkDeclare _ _ _ (SynonymDecl _ body)) <- Map.lookup (getUnique name) declares -> isMaybe body
      _ -> False

-- | Does an input or the result of this export reach a declared type of which
-- this is true, at any depth, as 'signatureHasEither' walks?
signatureHas :: (Text -> TypeDecl Resolved -> Bool) -> Declares -> ExportedFunction -> Bool
signatureHas = signatureHasType (\_ _ -> False)

-- | The walk of 'signatureHasEither' and 'signatureHas': a built-in type by
-- its name and its arguments, a declared type by its name and its declaration.
signatureHasType :: (Resolved -> [Type' Resolved] -> Bool) -> (Text -> TypeDecl Resolved -> Bool) -> Declares -> ExportedFunction -> Bool
signatureHasType builtin declared declares ef =
  any (go Set.empty) (mapMaybe (.paramType) ef.exportParams <> maybeToList ef.exportReturnType)
  where
    go :: Set.Set Unique -> Type' Resolved -> Bool
    go seen = \case
      TyApp _ name args
        | builtin name args -> True
        | any (go seen) args -> True
        | otherwise ->
            not (Set.member (getUnique name) seen) && case Map.lookup (getUnique name) declares of
                 Just (MkDeclare _ _ _ decl) ->
                   declared (rawNameToText (rawName (getActual name))) decl || inDecl (Set.insert (getUnique name) seen) decl
                 Nothing -> False
      Forall _ _ inner -> go seen inner
      _ -> False
    inDecl seen = \case
      RecordDecl _ _ fields -> or [ go seen t | MkTypedName _ _ t _ _ <- fields ]
      EnumDecl _ cons -> or [ go seen t | MkConDecl _ _ fs <- cons, MkTypedName _ _ t _ _ <- fs ]
      SynonymDecl _ body -> go seen body
      OpaqueDecl _ -> False

-- | M6: walk a 'Decide' body to extract a 'DeonticContract' tree.
-- The body is a 'Regulative' wrapping a 'Deonton' record; the
-- 'hence' / 'lest' fields are nested expressions that themselves
-- are either further 'Regulative's, a bare @FULFILLED@ (parses to
-- @App _ "FULFILLED" []@), or a 'Breach'. Anything else returns
-- 'Nothing' so the runtime falls back to a generic error.
--
-- The first argument says whether a name is one of the export's parameters,
-- which tells an action that names an input from one that names something else.
extractDeonticContract :: (Text -> Bool) -> Decide Resolved -> Maybe DeonticContract
extractDeonticContract inputs (MkDecide _ _ _ body) = exprToContract inputs body

exprToContract :: (Text -> Bool) -> Expr Resolved -> Maybe DeonticContract
exprToContract inputs = \case
  Regulative _ deonton -> deontonToContract inputs deonton
  -- The JS interpreter does not end a running part, so the export falls back.
  Ended{} -> Nothing
  Breach _ mBy mBec ->
    Just (DCBreach (partyDeonticExpr <$> mBy) (Print.prettyLayout <$> mBec))
  App _ headRes []
    | rawNameToText (rawName (getActual headRes)) `elem` ["Fulfilled", "FULFILLED"] ->
        Just DCFulfilled
  -- IF guards inside a deontic body. The interpreter evaluates 'cond'
  -- against the request's @arguments@ and walks the chosen branch.
  IfThenElse _ cond thenE elseE -> do
    cond' <- exprToGuard cond
    then' <- exprToContract inputs thenE
    else' <- exprToContract inputs elseE
    Just (DCIfThenElse cond' then' else')
  _ -> Nothing

-- | Reduce a 'Deonton' to a 'DCObligation', or 'Nothing' when the
-- obligation carries structure the WASM runtime cannot faithfully
-- interpret. Each of these would otherwise ship @supported: true@ and
-- produce a silent wrong answer, so we fail closed here; the
-- schema-level 'deonticExtractionFailed' guard then refuses the whole
-- export and routes the caller to the jl4-service fallback (the
-- reference). The lossy cases:
--
--   * a PROVIDED guard on the action. The runtime never evaluates it
--     (jl4-core gates the action on @fromMaybe trueExpr act.provided@),
--     so silently dropping it would flip obligations that the guard
--     should have made inert.
--   * a deadline that is not a numeric literal. 'dcDeadline' is only a
--     pretty-printed string and the runtime does @Number(deadline)@,
--     which is NaN for any computed/aliased deadline (e.g.
--     @WITHIN \`Deadline Days\`@). NaN makes every @at > deadline@ test
--     false, so no obligation ever lapses — a FULFILLED where the
--     reference says BREACH.
--   * a HENCE / LEST continuation that is present but itself
--     unextractable. Binding with '>>=' would silently drop such a
--     branch; 'traverse' instead fails the whole obligation, so a
--     continuation we cannot represent refuses rather than vanishes.
deontonToContract :: (Text -> Bool) -> Deonton Resolved -> Maybe DeonticContract
deontonToContract inputs deonton = do
  -- Refuse actions carrying a PROVIDED guard (would be dropped).
  case deonton.action.provided of
    Just _  -> Nothing
    Nothing -> Just ()
  -- A ban with an UNTIL of its own would lose it.
  case deonton.until of { Just _ -> Nothing; Nothing -> Just () }
  -- Only a literal numeric deadline round-trips through Number();
  -- anything computed pretty-prints to a non-numeric string → NaN.
  -- An anchored deadline (@WITHIN d OF …@, EVERY-EACH-QUANTIFIER-SPEC
  -- §5.1.1) has no WASM counterpart either, so it fails closed with the rest.
  dcDeadline_ <- case deonton.due of
    Nothing                                             -> Just Nothing
    Just (MkDeadline _ e@(Lit _ (NumericLit{})) Nothing) -> Just (Just (Print.prettyLayout e))
    Just _                                              -> Nothing
  -- The window's opening edge (@AFTER …@, EVERY-EACH-QUANTIFIER-SPEC §5.1.2,
  -- 2026-09-16) has no WASM counterpart: fail closed rather than export a
  -- window without the edge that keeps an early act from counting.
  case deonton.opens of
    Nothing -> Just ()
    Just _  -> Nothing
  -- Fail closed on a present-but-unextractable HENCE / LEST branch.
  dcHence_ <- traverse (exprToContract inputs) deonton.hence
  -- A plain @LEST BREACH@ on a MUST or DO is read as no LEST, as the evaluator
  -- reads it ('singlePartyLest', smucclaw/l4-ide#1141), so the runtime's
  -- deadline-missed breach would name the party as jl4-service's does. (A
  -- DEONTIC result is left out of the schema today, so this tree reaches no
  -- runtime yet; this keeps the two from parting if it is let in.)
  dcLest_  <- traverse (exprToContract inputs) (singlePartyLest deonton.action.modal deonton.lest)
  -- Fail closed on a quantified subject (@EVERY …@): the WASM runtime binds
  -- one party per obligation and has no barrier (EVERY-EACH-QUANTIFIER-SPEC).
  partyE <- case deonton.subject of
    Party _ p -> Just p
    Every{}   -> Nothing
  Just DCObligation
    { dcParty    = exprToDeonticParty partyE
    , dcAction   = patternToDeonticExpr inputs (deonton.action.action)
    , dcModal    = modalToText deonton.action.modal
    , dcDeadline = dcDeadline_
    , dcHence    = dcHence_
    , dcLest     = dcLest_
    }

-- | Classify a party expression as either a parameter reference (so the
-- runtime can resolve it against the request's @arguments@ bag) or a literal
-- name.
--
-- A bare party name ('DEName') is rendered with its PLAIN name, not 'Print.prettyLayout'.
-- prettyLayout emits L4 /source/, so a multi-word party comes back
-- backtick-quoted; jl4-service renders a party as a constructor name through
-- @Backend.Jl4.constructorText@ (@rawNameToText . rawName . getActual@), which
-- carries no backticks, whether the party is an evaluated value
-- (@eventParty@, @obligatedParty@) or the unevaluated expression of an
-- OBLIGATION (@Backend.Jl4.partyText@). Emitting @\`the seller\`@ where the
-- reference says @the seller@ is a wrong answer at @supported: true@, and it
-- is the shape a caller compares against the @enum@ the service declares in
-- its own @returnSchema@.
--
-- The ACTION is spelled the same way ('patternToDeonticExpr'). Until
-- 2026-10-13 it was not: jl4-service printed the action with prettyLayout,
-- backticks included, beside a plain party, and this backend copied that
-- asymmetry because the parity harness measured it. A client comparing
-- @eventParty@ with @party@ got a false mismatch for a name with a space in
-- it, so jl4-service now spells both plain and this backend follows it.
exprToDeonticParty :: Expr Resolved -> DeonticExpr
exprToDeonticParty e = case e of
  App _ headRes [] ->
    let nm = rawNameToText (rawName (getActual headRes))
    in if isLikelyParam nm then DEParam nm else DEName nm
  _ -> DELiteral (Print.prettyLayout e)

-- | The party of an explicit @BREACH BY@: jl4-service answers it as the
-- constructor name (@Backend.Jl4.constructorText@), without backticks, not as
-- the rule source 'Print.prettyLayout' emits, so a bare name is baked plain
-- ('DEName') and the runtime backticks it again where it prints source text.
-- An expression that is more than a name stays rule source ('DELiteral'). See
-- 'exprToDeonticParty' for why this is not 'Print.prettyLayout'.
partyDeonticExpr :: Expr Resolved -> DeonticExpr
partyDeonticExpr e = case e of
  App _ headRes [] -> DEName (rawNameToText (rawName (getActual headRes)))
  _                -> DELiteral (Print.prettyLayout e)

-- | Pattern variant: 'PatVar' is the param-ref shape; a bare action name is
-- its PLAIN name, as @Backend.Jl4.actionText@ spells it; everything else (an
-- action that carries a value, @say "pay"@) collapses to its rule source, as
-- the command line prints an action ('Print.printActionPattern'), so that a
-- pinned name or expression in an argument reads @pay price@ and
-- @pay (price PLUS 50)@, as @Backend.Jl4.actionText@ spells them.
--
-- A pinned name, a 'PatExpr' whose expression is a bare name, is what the
-- checker makes of an action head that names something in scope (a name in an
-- action refers to what it names). When that is an input of the export, it is a
-- parameter reference, which the runtime resolves against the request's
-- @arguments@, as it does a 'PatVar'; an author-written @EXACTLY name@ is the
-- same pinned name. When it is anything else, a value defined in the file, say,
-- it is rule source: the runtime looks a parameter reference up in the arguments
-- and would never find it there. The first argument is the names of the
-- export's parameters, as a test of a name.
patternToDeonticExpr :: (Text -> Bool) -> Pattern Resolved -> DeonticExpr
patternToDeonticExpr inputs p = case p of
  PatVar _ n ->
    let nm = rawNameToText (rawName (getActual n))
    in if isLikelyParam nm then DEParam nm else DEName nm
  PatApp _ n [] -> DEName (rawNameToText (rawName (getActual n)))
  PatExpr _ (App _ n []) | inputs (rawNameToText (rawName (getActual n))) ->
    DEParam (rawNameToText (rawName (getActual n)))
  _ -> DELiteral (Print.docText (Print.printActionPattern p))

-- | Heuristic: a bare lowercase identifier without surrounding
-- backticks is likely a GIVEN-param ref ("driver", "car"); anything
-- backticked or starting with an uppercase letter is a literal
-- (a ONE-OF constructor like @\`the seller\`@ or @\`Single\`@).
-- Keeps the classifier simple — the schema's @parameters.properties@
-- list could disambiguate exactly, but adding that wiring is a
-- larger refactor than the M6 corpus needs today.
isLikelyParam :: Text -> Bool
isLikelyParam t =
  not (Text.null t) && not (Text.any (`elem` ['`', ' ']) t)
    && not (Text.head t `elem` ['A'..'Z'])

-- | Walk an Expr into a 'DeonticGuard' (the minimal evaluable AST
-- the runtime interprets at request time). Returns 'Nothing' for
-- shapes the JS evaluator doesn't support yet — the contract
-- extractor then returns 'Nothing' overall, so the runtime falls
-- back to its standard 'DeonticInputError' / unsupported handling.
exprToGuard :: Expr Resolved -> Maybe DeonticGuard
exprToGuard = \case
  -- Direct AST shapes (Equals / And / Or / etc.).
  Equals _ a b -> DGEquals <$> exprToGuard a <*> exprToGuard b
  And    _ a b -> DGAnd    <$> exprToGuard a <*> exprToGuard b
  Or     _ a b -> DGOr     <$> exprToGuard a <*> exprToGuard b
  Lt     _ a b -> DGLt     <$> exprToGuard a <*> exprToGuard b
  Gt     _ a b -> DGGt     <$> exprToGuard a <*> exprToGuard b
  Leq    _ a b -> DGLeq    <$> exprToGuard a <*> exprToGuard b
  Geq    _ a b -> DGGeq    <$> exprToGuard a <*> exprToGuard b
  Not    _ a   -> DGNot    <$> exprToGuard a
  Proj   _ inner fieldRes -> do
    inner' <- exprToGuard inner
    let fname = rawNameToText (rawName (getActual fieldRes))
    pure (DGProj inner' fname)
  App _ headRes [] ->
    let nm = rawNameToText (rawName (getActual headRes))
    in Just (DGVar nm)
  Lit _ lit -> Just (litToGuard lit)
  -- Some operators desugar to @App "__OP__"@ rather than the direct
  -- AST node depending on parser context. Handle the same set
  -- transparently so the contract walker doesn't care which form
  -- the typechecker leaves the AST in.
  App _ headRes args ->
    case (rawNameToText (rawName (getActual headRes)), args) of
      ("__EQUALS__", [a, b]) -> DGEquals <$> exprToGuard a <*> exprToGuard b
      ("__AND__",    [a, b]) -> DGAnd    <$> exprToGuard a <*> exprToGuard b
      ("__OR__",     [a, b]) -> DGOr     <$> exprToGuard a <*> exprToGuard b
      ("__LT__",     [a, b]) -> DGLt     <$> exprToGuard a <*> exprToGuard b
      ("__GT__",     [a, b]) -> DGGt     <$> exprToGuard a <*> exprToGuard b
      ("__LEQ__",    [a, b]) -> DGLeq    <$> exprToGuard a <*> exprToGuard b
      ("__GEQ__",    [a, b]) -> DGGeq    <$> exprToGuard a <*> exprToGuard b
      ("__NOT__",    [a])    -> DGNot    <$> exprToGuard a
      _ -> Nothing
  _ -> Nothing

litToGuard :: Lit -> DeonticGuard
litToGuard = \case
  NumericLit _ r -> DGLitNum (realToFrac r)
  StringLit  _ s -> DGLitStr s

modalToText :: DeonticModal -> Text
modalToText = \case
  DMust    -> "MUST"
  DMay     -> "MAY"
  DMustNot -> "MUSTNOT"
  DDo      -> "DO"

-- | Build the pretty-printed strings the M5 trace tree needs.
-- For deontic / unsupported functions we still populate this — the JSON
-- consumer can ignore it. Body extraction goes through the 'Decide' AST:
-- 'MkDecide _ _ appForm body' — we just pull out @body@.
buildTraceMeta :: InfoMap -> Declares -> Map Unique (Type' Resolved) -> Set.Set Unique -> ExportedFunction -> TraceMeta
buildTraceMeta infoMap declares fnReturnTypes unannotatedFns ef =
  let paramPs = [ p.paramName | p <- ef.exportParams ]
  in buildTraceMetaFromDecide infoMap declares fnReturnTypes unannotatedFns paramPs ef.exportDecide

-- | TraceMeta for a 'Decide' without an enclosing 'ExportedFunction'.
-- Used for non-@export'd helpers (WHERE/LET locals and top-level helpers)
-- so the runtime can resolve node IDs against the helper's own table
-- when an instrumented body calls into it. Pretty-prints param names off
-- the source AppForm — closure-converted variants share the same head
-- name, so the wasmSymbol agrees with what the lowering emits.
buildTraceMetaFromDecide
  :: InfoMap
  -> Declares
  -> Map Unique (Type' Resolved)
    -- ^ Function → GIVETH type, for App-call kind classification.
  -> Set.Set Unique
    -- ^ The @Decide@s lacking GIVETH; passed through to
    -- 'collectTraceNodes' so calls into them default to NUMBER.
  -> [Text]               -- ^ Pretty-printed param names; @[]@ asks us to derive them from the AppForm.
  -> Decide Resolved
  -> TraceMeta
buildTraceMetaFromDecide infoMap declares fnReturnTypes unannotatedFns paramHint (MkDecide _ typeSig appForm body) =
  let MkAppForm _ headRes paramRes _ = appForm
      fnNameP = Print.prettyLayout headRes
      bodyP   = Print.prettyLayout body
      paramPs = case paramHint of
        [] -> map Print.prettyLayout paramRes
        ps -> ps
      -- Param name → source-level L4 type. Lets 'collectTraceNodes'
      -- classify a Var reference (App with no args) by its declared
      -- type — useful inside prelude bodies whose ranges aren't in
      -- 'infoMap', so 'lookupTypeAt' on the Var returns Nothing and
      -- the syntactic fallback can't tell NUMBER from anything else.
      paramTypeMap =
        let MkTypeSig _ (MkGivenSig _ ps) _ = typeSig
        in Map.fromList
             [ (getUnique n, ty)
             | MkOptionallyTypedName _ n (Just ty) _ <- ps
             ]
      unannotatedParamSet =
        let MkTypeSig _ (MkGivenSig _ ps) _ = typeSig
        in Set.fromList
             [ getUnique n
             | MkOptionallyTypedName _ n Nothing _ <- ps
             ]
      (bodyNodes, _rangeMap) = collectTraceNodes infoMap declares paramTypeMap fnReturnTypes unannotatedParamSet unannotatedFns body
      fnValueId   = length bodyNodes
      fnValueNode = TraceNode
        { tnId          = fnValueId
        , tnExampleCode = fnNameP
        , tnResultKind  = 4
        , tnSpecial     = Just "FN_VALUE"
        , tnProj        = Nothing
        , tnReturnSchema = Nothing
        , tnBindingLabel = Nothing
        }
      nodes = bodyNodes ++ [fnValueNode]
  in TraceMeta
       { tmFnNamePretty  = fnNameP
       , tmBodyPretty    = bodyP
       , tmParamPretties = paramPs
       , tmNodes         = nodes
       , tmFnValueNodeId = fnValueId
       }

-- | Walk a function body in pre-order, allocating a 'TraceNode' for each
-- traceable subexpression. Skips 'Lit' and zero-argument @App@ (the
-- 'Var' pattern) — both are dropped by jl4-service's @simplifyEvalTrace@.
-- The walk is deterministic and stable across calls, so the lowering
-- (which re-runs it to emit @__l4_trace_enter(id)@ in '<fn>$trace') and
-- the schema (which uses 'tnExampleCode' at request time) agree on IDs.
--
-- Returns @(nodesInIdOrder, rangeMap)@ where @rangeMap[range]@ is the
-- @(id, resultKind)@ for the expression at that source range.
collectTraceNodes
  :: InfoMap
  -> Declares
  -> Map Unique (Type' Resolved)
    -- ^ Source-level L4 type per param. Used to classify a
    -- @Var@ reference (App with no args) by its declared type when
    -- 'infoMap' has no exact-range entry — common inside prelude
    -- bodies. Pass 'Map.empty' from call sites that don't have a
    -- function context (the lowering's IDs-only walk).
  -> Map Unique (Type' Resolved)
    -- ^ Source-level L4 return type per @Decide@ in the module
    -- (and dependencies). Used to classify the result kind of a call
    -- @App f args@ when 'infoMap' has no exact-range entry — same
    -- coverage gap as @paramTypes@ but for @taxable income tp@,
    -- @max 0 x@, etc. The lowering passes the same map so its
    -- @rangeMap@-driven trace-exit kinds agree with the schema's.
  -> Set.Set Unique
    -- ^ The un-annotated local parameters of the current
    -- @Decide@. The Lowering ('paramToMLIR') defaults these to
    -- NUMBER; mirror that here so a force-traced @Var@ leaf inside
    -- a prelude helper (e.g. @acc@ in @go acc l MEANS …@) renders
    -- as a NUMBER instead of an unrenderable kind-3 pointer.
  -> Set.Set Unique
    -- ^ The @Decide@s whose 'TypeSig' has no GIVETH. Acts as
    -- the function-level analogue of 'unannotatedParams': calls
    -- into these helpers default to NUMBER kind, matching the
    -- Lowering's @paramToMLIR@ / @retType@ defaults. Without this,
    -- @count@'s @go OF …@ leaf renders as kind 3 and the runtime
    -- reads the NUMBER handle as a raw pointer.
  -> Expr Resolved
  -> ([TraceNode], Map TraceRangeKey (Int, Int))
collectTraceNodes infoMap declares paramTypes fnReturnTypes unannotatedParams unannotatedFns rootExpr =
  let (nodes, rangeMap, _next) = goE False 0 [] Map.empty rootExpr
  -- Sort by 'tnId' rather than relying on a single 'reverse'. The
  -- chainLocals path allocates a binding-wrapper node AFTER walking
  -- its rhs, so the raw accumulator no longer round-trips to
  -- id-sorted order under a simple reverse — and the runtime indexes
  -- @traceMeta.nodes@ by @id@, so any out-of-order entry would make
  -- a frame's @lookupNode@ pick up the wrong text.
  in (sortOn (.tnId) nodes, rangeMap)
  where
    -- | Decide whether a particular @Expr@ shape gets a trace node at
    -- all. Mirrors jl4-service's @simplifyEvalTrace@ pruning: leaf
    -- expressions (literals, variable references) are dropped — UNLESS
    -- the caller passes @forced=True@ (e.g. for @IfThenElse@ branches,
    -- where jl4-core traces even a bare @Lit 0@ as the taken-branch
    -- leaf).
    traceable :: Expr Resolved -> Bool
    traceable Lit{}        = False
    traceable (App _ _ []) = False   -- this is the 'Var' pattern
    traceable _            = True

    -- | Best-effort result-kind classification. Uses the InfoMap to
    -- resolve App/AppNamed/IfThenElse etc.; falls back to syntactic
    -- shape for the cases the InfoMap can't pin down.
    --
    -- M5 — for @Proj record field@, the result kind is the field's
    -- declared type, looked up directly via the parent record's
    -- DECLARE. We default to this BEFORE the InfoMap path so we never
    -- end up with kind=3 (compound) on a NUMBER field just because
    -- the typechecker didn't index that particular Proj's source range
    -- — without it, the trace renders \"Result: 0\" instead of the
    -- actual value (the runtime tried ratUnbox on the raw f64 zero).
    resultKindOf :: Expr Resolved -> Int
    resultKindOf (Proj _ recordExpr fieldRes) =
      -- For a property selector we know the field's declared type
      -- statically; prefer that over the InfoMap. The typechecker's
      -- range index sometimes attaches the surrounding expression's
      -- type to the inner Proj's range (or nothing at all), which
      -- otherwise leaves us with kind=3 on a NUMBER field and the
      -- runtime then renders \"Result: 0\" instead of the value.
      projFieldKind recordExpr fieldRes
    resultKindOf e =
      -- Try syntactic cases first — they're authoritative for
      -- operator-shaped expressions whose result type is fixed by the
      -- AST shape (Plus → NUMBER, Geq → BOOLEAN, …). The InfoMap
      -- often doesn't have an exact-range entry for these (especially
      -- inside the prelude, where 'infoMap' is keyed off the main
      -- module's ranges), and even when it does, the type sometimes
      -- comes back as an unresolved polymorphic variable that
      -- 'kindFromL4Type' can't name and that defaults to kind 3.
      case e of
        Plus{}      -> 0
        Minus{}     -> 0
        Times{}     -> 0
        DividedBy{} -> 0
        Modulo{}    -> 0
        Percent{}   -> 0
        Equals{}    -> 1
        Lt{}        -> 1
        Gt{}        -> 1
        Leq{}       -> 1
        Geq{}       -> 1
        And{}       -> 1
        Or{}        -> 1
        Not{}       -> 1
        Implies{}   -> 1
        Concat{}    -> 2
        AsString{}  -> 2
        -- An IF / multi-way-if / CONSIDER expression's result kind is
        -- the kind of its branches. Recurse so the schema picks up
        -- NUMBER (etc.) for the IF in @max@'s body — without this it
        -- defaults to kind=3 via the InfoMap fallback (which has no
        -- entry for prelude expressions) and the runtime renders the
        -- IF's f64 result as a raw pointer.
        IfThenElse _ _ t _ -> resultKindOf t
        MultiWayIf _ ((MkGuardedExpr _ _ t) : _) _ -> resultKindOf t
        MultiWayIf _ [] e1 -> resultKindOf e1
        Consider _ _ (MkBranch _ _ b : _) -> resultKindOf b
        Where  _ x _ -> resultKindOf x
        LetIn  _ _ x -> resultKindOf x
        -- jl4-core desugars infix operators to @App "__OP__"@; we
        -- pattern-match the operator name so the result kind matches
        -- the syntactic Plus/Minus/Geq cases above.
        App _ headRes [] ->
          -- A bare Var reference. Try the per-fn param-type map first
          -- (set by 'buildTraceMetaFromDecide' from the function's
          -- 'TypeSig') so a force-traced Var inside an IF branch gets
          -- the right kind even when the typechecker's 'InfoMap' has
          -- no exact-range entry — common inside prelude bodies.
          let u = getUnique headRes
          in case Map.lookup u paramTypes of
            Just ty -> kindFromL4Type ty
            Nothing -> case lookupTypeAt infoMap e of
              Just ty -> kindFromL4Type ty
              Nothing -> case Map.lookup u fnReturnTypes of
                Just ty -> kindFromL4Type ty
                Nothing
                  | u `Set.member` unannotatedParams -> 0
                  | otherwise -> 3
        App _ headRes _ -> case rawNameToText (rawName (getActual headRes)) of
          "__PLUS__"   -> 0
          "__MINUS__"  -> 0
          "__TIMES__"  -> 0
          "__DIVIDE__" -> 0
          "__MODULO__" -> 0
          "__EQUALS__" -> 1
          "__LT__"     -> 1
          "__GT__"     -> 1
          "__LEQ__"    -> 1
          "__GEQ__"    -> 1
          "__AND__"    -> 1
          "__OR__"     -> 1
          "__IMPLIES__" -> 1
          "__NOT__"    -> 1
          -- Try the per-fn return-type map FIRST. The typechecker
          -- sometimes attaches an unresolved polymorphic-instance
          -- type to the call's range that 'kindFromL4Type' can't
          -- map and that defaults to kind 3 — but the Decide's
          -- GIVETH is concrete and tells us exactly what comes back.
          _ -> case Map.lookup (getUnique headRes) fnReturnTypes of
            Just ty -> kindFromL4Type ty
            Nothing -> case lookupTypeAt infoMap e of
              Just ty -> kindFromL4Type ty
              Nothing
                | getUnique headRes `Set.member` unannotatedFns -> 0
                | otherwise -> 3
        _ -> case lookupTypeAt infoMap e of
          Just ty -> kindFromL4Type ty
          Nothing -> 3

    -- Look up the declared type of @fieldRes@ inside the record that
    -- @recordExpr@ resolves to, and translate to a trace-result kind.
    -- Falls back to kind 3 (compound / @OTHER@) when we can't find the
    -- field — the runtime then renders the result via the
    -- valueByPtr / walkWasmValue path.
    projFieldKind :: Expr Resolved -> Resolved -> Int
    projFieldKind recordExpr fieldRes = fromMaybe 3 $ do
      typeName <- recordTypeName recordExpr
      MkDeclare _ _ _ td <- Map.lookup (getUnique typeName) declares
      case td of
        RecordDecl _ _ fields ->
          let fname = rawNameToText (rawName (getActual fieldRes))
          in case [ ty | MkTypedName _ fn ty _ _ <- fields
                       , rawNameToText (rawName (getActual fn)) == fname
                       ] of
               (ty:_) -> Just (kindFromL4Type ty)
               []     -> Nothing
        _ -> Nothing

    -- Recursive pre-order walk. The @acc@ list grows with newest nodes
    -- prepended (we reverse at the end) so we don't pay for @++@. The
    -- @forced@ flag turns off the @traceable@ check — callers (e.g.
    -- 'foldExprChildren''s @IfThenElse@ branch) use this to instrument
    -- Lit/Var children that jl4-core traces verbatim.
    goE
      :: Bool
      -> Int
      -> [TraceNode]
      -> Map TraceRangeKey (Int, Int)
      -> Expr Resolved
      -> ([TraceNode], Map TraceRangeKey (Int, Int), Int)
    goE forced next acc rmap e
      | not forced && not (traceable e) =
          -- Still recurse, but don't allocate an ID for this node.
          foldExprChildren goE next acc rmap e
      | otherwise =
          let kind = resultKindOf e
              text = Print.prettyLayout e
              special = specialOf e
              proj = projDataOf e
              -- Only attach a return schema for compound (kind=3) nodes —
              -- that's where the runtime renderer needs to walk wasm
              -- memory. Scalars carry their value in the result f64
              -- directly and don't need it.
              retSchema = if kind == 3
                then
                  let primary = lookupTypeAt infoMap e >>= typeToRetSchema declares Set.empty
                      fromFn = case e of
                        -- For an @App@ (with or without args) whose range
                        -- isn't in 'InfoMap' (common for prelude helpers
                        -- and out-of-module Decides), fall back to the
                        -- bundle-wide function return-type map. Without
                        -- this, a force-traced helper-call leaf carries
                        -- kind 3 but no schema, so the runtime can't walk
                        -- the result pointer and falls back to the raw
                        -- f64 bit pattern (e.g. @7.273e-321@).
                        App _ headRes _ ->
                          Map.lookup (getUnique headRes) fnReturnTypes >>= typeToRetSchema declares Set.empty
                        _ -> Nothing
                  in primary <|> fromFn
                else Nothing
              node = TraceNode
                { tnId = next
                , tnExampleCode = text
                , tnResultKind = kind
                , tnSpecial = special
                , tnProj = proj
                , tnReturnSchema = retSchema
                , tnBindingLabel = Nothing
                }
              acc' = node : acc
              -- Key the rangeMap by '(SrcRange, exprDisambiguator)' so
              -- two AST nodes sharing a 'SrcRange' but with different
              -- shapes (e.g. @NOT P@ and the inner @P@ in
              -- @loan is approved@) get distinct entries. Without this
              -- the inner node clobbers the outer (or vice versa) and
              -- Lower's wrapper looks up the wrong nodeId.
              rmap' = case rangeOf e of
                Just rng -> Map.insert (rng, exprDisambiguator e) (next, kind) rmap
                Nothing  -> rmap
          in foldExprChildren goE (next + 1) acc' rmap' e

    -- | Recognise the few shapes whose trace nodes the runtime must
    -- reshape to match @traceToReasoning@.
    specialOf :: Expr Resolved -> Maybe Text
    specialOf (And _ _ _) = Just "AND"
    specialOf (Or _ _ _)  = Just "OR"
    specialOf (Implies _ _ _) = Just "IMPLIES"
    specialOf (Proj _ _ _) = Just "PROJ"
    specialOf (App _ headRes _) =
      case rawNameToText (rawName (getActual headRes)) of
        "__AND__"     -> Just "AND"
        "__OR__"      -> Just "OR"
        "__IMPLIES__" -> Just "IMPLIES"
        _             -> Nothing
    specialOf _ = Nothing

    -- | M5 slice 4G — for @Proj record fieldRes@ expressions, bake
    -- the three pre-rendered strings the runtime needs to synthesise
    -- jl4-core's property-selector CONSIDER desugar sub-tree:
    --
    --   * @appForm@ — @\"<field> OF <recordPretty>\"@
    --     (record wrapped in parens if it's itself compound — e.g.
    --     a nested @Proj@ — to match jl4-core's @parensIfNeeded@).
    --   * @fieldName@ — the field's source-form text with backticks
    --     when needed (e.g. @\"\`bankruptcy history\`\"@).
    --   * @considerEx@ — the multi-line indented
    --     @CONSIDER <Type> WHEN <Type> <f1>\\n<indent><f2>… THEN <field>@.
    --
    -- Returns @Nothing@ when we can't resolve the record's type or
    -- find its field list (e.g. a Proj whose record is a function
    -- call result we haven't typed) — the runtime then falls back to
    -- a no-op (no synthesised children).
    projDataOf :: Expr Resolved -> Maybe ProjData
    projDataOf (Proj _ recordExpr fieldRes) = do
      let fieldName = Print.prettyLayout fieldRes
          recordPretty = recordPrettyForApp recordExpr
          appForm = fieldName <> " OF " <> recordPretty
      typeName <- recordTypeName recordExpr
      let fieldList = recordFieldNames typeName
          typeText  = rawNameToText (rawName (getActual typeName))
      pure ProjData
        { pdAppForm    = appForm
        , pdFieldName  = fieldName
        , pdConsiderEx = considerExampleCode typeText fieldList fieldName
        }
    projDataOf _ = Nothing

    -- Pretty-print the record sub-expression with parens iff it's a
    -- compound that would need them as an `OF` argument. Mirrors
    -- jl4-core's `parensIfNeeded` for the few shapes the test corpus
    -- exercises (Var ⟶ bare, Proj ⟶ wrapped, App-with-args ⟶ wrapped).
    recordPrettyForApp :: Expr Resolved -> Text
    recordPrettyForApp e = case e of
      App _ _ []  -> Print.prettyLayout e  -- Var pattern, bare
      _           -> "(" <> Print.prettyLayout e <> ")"

    -- Resolve the L4 type name of a record-typed expression via the
    -- typechecker's InfoMap (`LoanRequest`).
    recordTypeName :: Expr Resolved -> Maybe Resolved
    recordTypeName e = do
      ty <- lookupTypeAt infoMap e
      case ty of
        TyApp _ n _ -> Just n
        _           -> Nothing

    -- Look up a type's field names in declaration order, with each
    -- name pre-formatted via Print.prettyLayout (so multi-word
    -- names get backticks). Handles both RecordDecl and the
    -- single-constructor ConDecl form jl4 uses for record-like
    -- enums.
    recordFieldNames :: Resolved -> [Text]
    recordFieldNames typeName =
      case Map.lookup (getUnique typeName) declares of
        Just (MkDeclare _ _ _ (RecordDecl _ _ fields)) ->
          [ Print.prettyLayout n | MkTypedName _ n _ _ _ <- fields ]
        Just (MkDeclare _ _ _ (EnumDecl _ cons)) ->
          case [ fields
               | MkConDecl _ conName fields <- cons
               , rawNameToText (rawName (getActual conName)) == rawNameToText (rawName (getActual typeName))
               ] of
            (fields:_) -> [ Print.prettyLayout n | MkTypedName _ n _ _ _ <- fields ]
            []         -> []
        _ -> []

    -- Build the CONSIDER body string in jl4-core's exact format:
    -- @CONSIDER <Ty> WHEN <Ty> <f1>\\n<indent><f2>\\n... THEN <selectedField>@.
    -- @indent@ is the column where @<f1>@ starts so the field column
    -- aligns under the pattern's first field.
    considerExampleCode :: Text -> [Text] -> Text -> Text
    considerExampleCode typeName fields selectedField =
      let prefix = "CONSIDER " <> typeName <> " WHEN " <> typeName <> " "
          -- Empirically jl4-core indents subsequent field lines to
          -- @prefix.length + 1@ (one column past the first field's
          -- start column). Matches its `prettyprinter` use of
          -- `align`/`hang` which lands the next line at column+1.
          indent = Text.replicate (Text.length prefix + 1) " "
          body = case fields of
            []        -> ""
            (f0:rest) -> f0 <> mconcat [ "\n" <> indent <> r | r <- rest ]
      in prefix <> body <> " THEN " <> selectedField

    -- | Recurse into the children of @e@. We deliberately don't use
    -- 'Foldable' so each 'Expr' constructor pattern is explicit —
    -- when a new shape is added to jl4-core, the compile error here
    -- forces us to think about whether it deserves a trace node.
    foldExprChildren
      :: (Bool -> Int -> [TraceNode] -> Map TraceRangeKey (Int, Int) -> Expr Resolved
          -> ([TraceNode], Map TraceRangeKey (Int, Int), Int))
      -> Int
      -> [TraceNode]
      -> Map TraceRangeKey (Int, Int)
      -> Expr Resolved
      -> ([TraceNode], Map TraceRangeKey (Int, Int), Int)
    foldExprChildren k n a r expr = case expr of
      And        _ a' b   -> connective2 k n a r a' b
      Or         _ a' b   -> connective2 k n a r a' b
      RAnd       _ a' b   -> chain2 k n a r a' b
      ROr        _ a' b   -> chain2 k n a r a' b
      Implies    _ a' b   -> connective2 k n a r a' b
      Equals     _ a' b   -> chain2 k n a r a' b
      Not        _ x      -> k (isVariable x) n a r x
      Plus       _ a' b   -> chain2 k n a r a' b
      Minus      _ a' b   -> chain2 k n a r a' b
      Times      _ a' b   -> chain2 k n a r a' b
      DividedBy  _ a' b   -> chain2 k n a r a' b
      Modulo     _ a' b   -> chain2 k n a r a' b
      Cons       _ a' b   -> chain2 k n a r a' b
      Leq        _ a' b   -> chain2 k n a r a' b
      Geq        _ a' b   -> chain2 k n a r a' b
      Lt         _ a' b   -> chain2 k n a r a' b
      Gt         _ a' b   -> chain2 k n a r a' b
      Proj       _ x _    -> k False n a r x
      Lam        _ _ body -> k False n a r body
      App        _ f [a', b]
        | getUnique f `elem` [andUnique, orUnique, impliesUnique]
                          -> connective2 k n a r a' b
      App        _ f [x]
        | getUnique f == notUnique
                          -> k (isVariable x) n a r x
      App        _ _ xs   -> chainList k n a r xs
      AppNamed   _ _ ns _ -> chainList k n a r [e' | MkNamedExpr _ _ e' <- ns]
      -- Not reached: 'L4.Elaborate.elaborateUpdates' turns every update into a
      -- total 'AppNamed' before this backend is handed the module
      -- (RECORD-UPDATE-SPEC R3.1). Folded like one anyway, base first, so that
      -- if the module ever arrives unelaborated the trace is short, not wrong.
      Update     _ b ns _ -> chainList k n a r (b : [e' | MkNamedExpr _ _ e' <- ns])
      -- A checked tree has no phrase: the checker read each into its calls.
      Phrase     _ xs     -> chainList k n a r xs
      -- M5 slice 4A: IF branches are *force*-traceable — jl4-core's
      -- `simplifyEvalTrace` doesn't drop the taken-branch leaf even
      -- when it's a Lit (e.g. the `ELSE 0` in calculate-bonus's body).
      IfThenElse _ c t el ->
        let (a1, r1, n1) = k False n  a  r  c
            (a2, r2, n2) = k True  n1 a1 r1 t
        in              k True  n2 a2 r2 el
      MultiWayIf _ gs el  ->
        let after = chainList k n a r [c | MkGuardedExpr _ c _ <- gs]
            (a1, r1, n1) = after
            after2 = chainList k n1 a1 r1 [b | MkGuardedExpr _ _ b <- gs]
            (a2, r2, n2) = after2
        in k False n2 a2 r2 el
      Consider   _ s br   ->
        let (a1, r1, n1) = k False n a r s
        in foldBranches k n1 a1 r1 br
      Lit{}                  -> (a, r, n)
      Percent    _ x         -> k False n a r x
      List       _ xs        -> chainList k n a r xs
      -- M5 — for each zero-arg @WHERE@/@LET IN@ binding, allocate a
      -- wrapper trace node + recurse through its rhs. The wrapper is
      -- what jl4-core's @traceToReasoning@ renders as
      -- @{exampleCode: [\"income\", \"taxable income OF tp\"], …}@;
      -- without it our trace collapses the binding's evaluation into
      -- the parent Where's children, missing svc's structural
      -- separation between bindings and the inner body. Multi-arg
      -- locals are lambda-lifted to separate @<fn>$trace@ functions
      -- so they don't need a wrapper here.
      Where      _ x lds     ->
        let (a1, r1, n1) = chainLocals k n a r lds
        in k False n1 a1 r1 x
      LetIn      _ lds x     ->
        let (a1, r1, n1) = chainLocals k n a r lds
        in k False n1 a1 r1 x
      Concat     _ xs        -> chainList k n a r xs
      AsString   _ x         -> k False n a r x
      Regulative{}           -> (a, r, n)   -- not lowered to compiled wasm
      Ended{}                -> (a, r, n)
      Event{}                -> (a, r, n)
      Fetch{}                -> (a, r, n)
      Env{}                  -> (a, r, n)
      Post{}                 -> (a, r, n)
      Record{}               -> (a, r, n)
      ReadCell{}             -> (a, r, n)
      ReadNorm{}             -> (a, r, n)
      Breach{}               -> (a, r, n)
      -- A refusal has no trace children: it stops evaluation.
      Refuse{}               -> (a, r, n)
      Inert{}                -> (a, r, n)
      Lifecycle{}            -> (a, r, n)

    -- M5 — force-trace a CONSIDER branch body when it's a 'Lit' or
    -- a bare @Var@ ('App' with no args). The Lit case gives the
    -- taken-branch leaf its literal text (e.g. @0.199 :: Result: 0.199@
    -- for @WHEN Uninsurable THEN 0.199@). The Var case lets the trace
    -- show the helper's call site as a single leaf with the actual
    -- evaluated value — matching jl4-core, which renders e.g.
    -- @\`single brackets\` :: Result: LIST TaxBracket OF 0, …@ at the
    -- selected @CONSIDER@ branch without expanding the helper body.
    -- The Lowering pairs this with a non-tracing call (so the helper's
    -- body events don't double up under the force-traced wrapper).
    foldBranches _ n a r []     = (a, r, n)
    foldBranches k n a r (b:bs) =
      let (a1, r1, n1) = case b of
            MkBranch _ _ body -> case body of
              Lit{}      -> k True  n a r body
              App _ _ [] -> k True  n a r body
              _          -> k False n a r body
      in foldBranches k n1 a1 r1 bs

    chain2 k n a r x y =
      let (a1, r1, n1) = k False n  a  r  x
      in              k False n1 a1 r1 y

    -- UNKNOWN-EVALUATION-SPEC §8 step 2 — jl4-core evaluates a built-in
    -- connective's left operand as a child of the connective, so a
    -- variable shows in its trace while a TRUE or FALSE constructor is
    -- pruned as trivial, and its right operand, when it is needed, in
    -- tail position, as a step of its own that is never pruned. Force-
    -- trace the operands the same way.
    connective2 k n a r x y =
      let (a1, r1, n1) = k (isVariable x) n a r x
      in              k True n1 a1 r1 y

    -- A bare name that is not the TRUE or FALSE constructor.
    isVariable :: Expr Resolved -> Bool
    isVariable (App _ v []) = getUnique v `notElem` [trueUnique, falseUnique]
    isVariable _            = False
    chainList _ n a r []     = (a, r, n)
    chainList k n a r (x:xs) =
      let (a1, r1, n1) = k False n a r x
      in chainList k n1 a1 r1 xs

    -- Walk a list of @LocalDecl@s, allocating one binding-wrapper
    -- trace node per zero-arg @LocalDecide@ (the wrapper's
    -- @bindingLabel@ + rhs prettyLayout match jl4-core's
    -- @labelExample@ + body-expr pretty), then recursing through the
    -- rhs to allocate IDs for its sub-expressions. The wrapper's
    -- range is keyed off the @Decide@'s annotation in @rangeMap@ so
    -- the lowering can look up the wrapper ID at emit time. Multi-arg
    -- locals are skipped: they get lambda-lifted to top-level
    -- functions whose own @<fn>$trace@ does the bracketing.
    chainLocals _ n a r [] = (a, r, n)
    chainLocals k n a r (l:ls) = case l of
      LocalDecide _ decide@(MkDecide _ _ (MkAppForm _ headRes params _) rhs) ->
        case params of
          (_:_) ->
            -- Multi-arg local: lambda-lifted to a separate <fn>$trace
            -- function so its bracketing happens at the call site, not
            -- here.
            chainLocals k n a r ls
          [] ->
            let label = Print.prettyLayout headRes
                rhsPretty = Print.prettyLayout rhs
                -- Use the rhs's own kind classifier. Same path the
                -- inner expressions go through when goE recurses, so
                -- when the runtime walks rhs into its helper $trace
                -- the kinds line up.
                rhsKind = resultKindOf rhs
                rhsSchema =
                  let primaryR = lookupTypeAt infoMap rhs >>= typeToRetSchema declares Set.empty
                      -- Mirror 'goE''s @App@ fallback: when the InfoMap
                      -- has no entry for the rhs's range, look up the
                      -- App head's GIVETH type so the wrapper carries a
                      -- schema the runtime can walk.
                      fromFnR = case rhs of
                        App _ rhsHead _ ->
                          Map.lookup (getUnique rhsHead) fnReturnTypes >>= typeToRetSchema declares Set.empty
                        _ -> Nothing
                  in primaryR <|> fromFnR
                wrapperNode = TraceNode
                  { tnId          = n
                  , tnExampleCode = rhsPretty
                  , tnResultKind  = rhsKind
                  , tnSpecial     = Nothing
                  , tnProj        = Nothing
                  , tnReturnSchema = rhsSchema
                  , tnBindingLabel = Just label
                  }
                a0 = wrapperNode : a
                -- WHERE-binding wrappers use 'Nothing' as the
                -- disambiguator — a Decide's range encompasses the
                -- whole binding ("name IS rhs"), so it can't collide
                -- with an inner Expr's range. Lower's 'lowerLocalDecl'
                -- looks up by the same '(rng, Nothing)' key.
                r0 = case rangeOf decide of
                  Just rng -> Map.insert (rng, Nothing) (n, rhsKind) r
                  Nothing  -> r
                -- Recurse into the rhs's CHILDREN (via foldExprChildren,
                -- not goE) so any Proj / IF / Cmp expressions nested in
                -- the rhs get their own trace nodes — needed for slice 4G's
                -- Proj synthesis on @brackets for status (tp's filing
                -- status)@ etc. We deliberately skip allocating a node
                -- for the rhs's OUTER App: the wrapper's enter/exit
                -- already brackets the call site, and an extra outer node
                -- would re-nest the helper's $trace events one level too
                -- deep.
                (a1, r1, n1) = foldExprChildren goE (n + 1) a0 r0 rhs
            in chainLocals k n1 a1 r1 ls
      _ -> chainLocals k n a r ls

-- | M5 — convert an L4 result type to a runtime-walker schema.
-- Preserves @MAYBE@ wrapping (which @typeToParameter@ strips), and
-- expands declared record types into a field-ordered field map so
-- the runtime can decode struct memory without consulting any
-- module-level declares table at request time. @Nothing@ for shapes
-- the walker doesn't yet handle (e.g. function types) — the runtime
-- then falls back to the raw-pointer rendering.
typeToRetSchema
  :: Declares
  -> Set.Set Unique
  -> Type' Resolved
  -> Maybe RetSchema
typeToRetSchema declares visited ty0 = case unfoldSynonymType declares ty0 of
  TyApp _ name [] -> scalarOrRecord name
  TyApp _ name [inner] ->
    let lo = Text.toLower (builtinName name)
    in if lo `elem` ["list", "listof"]
         then RSList <$> typeToRetSchema declares visited inner
         else if lo `elem` ["maybe", "optional"]
           then RSMaybe <$> typeToRetSchema declares visited inner
           else scalarOrRecord name
  TyApp _ name _  -> scalarOrRecord name
  Forall _ _ inner -> typeToRetSchema declares visited inner
  _ -> Nothing
  where
    scalarOrRecord :: Resolved -> Maybe RetSchema
    scalarOrRecord nameRes =
      case Text.toLower (builtinName nameRes) of
        "number"   -> Just (RSScalar "number")
        "int"      -> Just (RSScalar "number")
        "integer"  -> Just (RSScalar "number")
        "boolean"  -> Just (RSScalar "boolean")
        "bool"     -> Just (RSScalar "boolean")
        "string"   -> Just (RSScalar "string")
        "text"     -> Just (RSScalar "string")
        "date"     -> Just (RSScalar "date")
        "time"     -> Just (RSScalar "time")
        "datetime" -> Just (RSScalar "datetime")
        _ ->
          if Set.member (getUnique nameRes) visited
            then Nothing
            else case Map.lookup (getUnique nameRes) declares of
              Just (MkDeclare _ _ _ (RecordDecl _ _ fields)) ->
                buildRecord nameRes
                  [ (rawNameToText (rawName (getActual fieldName)), fieldTy)
                  | MkTypedName _ fieldName fieldTy _ _ <- fields
                  ]
              Just (MkDeclare _ _ _ (EnumDecl _ cons)) ->
                let conNames = [ rawNameToText (rawName (getActual conName))
                               | MkConDecl _ conName _ <- cons
                               ]
                in if all (\(MkConDecl _ _ fs) -> null fs) cons
                  then Just (RSEnum "string" conNames)
                  else Nothing  -- record-like enums: not yet decodable
              _ -> Nothing
    buildRecord :: Resolved -> [(Text, Type' Resolved)] -> Maybe RetSchema
    buildRecord nameRes fields =
      let visited' = Set.insert (getUnique nameRes) visited
          go = mapM (\(fn, ft) -> do
                       sub <- typeToRetSchema declares visited' ft
                       pure (fn, sub)) fields
      in case go of
           Just pairs -> Just (RSRecord (rawNameToText (rawName (getActual nameRes))) (map fst pairs) (Map.fromList pairs))
           Nothing    -> Nothing

-- | Look up the L4 type of an expression at a given source range via
-- the typechecker's 'InfoMap'. Mirrors the strategy used by
-- 'Lower.typeOfExpr': only accept an EXACT range match so we don't pick
-- up a containing expression's type by mistake.
-- | Composite key used by the trace 'rangeMap' built by
-- 'collectTraceNodes'. A bare 'SrcRange' would clobber two AST nodes
-- that share a range but have different shapes (e.g. @NOT P@ and the
-- inner @P@ in @loan is approved@'s body); pairing the range with
-- 'exprDisambiguator' gives them distinct entries so Lower's wrapper
-- can look up each by its own AST shape.
type TraceRangeKey = (SrcRange, Maybe Text)

-- | Per-constructor tag used as the disambiguator half of
-- 'TraceRangeKey'. Returns 'Nothing' for shapes that aren't traced
-- (or for callers that look up by 'rangeOf decide', which never
-- collides with an inner expression). The Schema's @goE@ insertions
-- and Lower's wrapper lookups MUST use this same function so the two
-- walks produce a matching rangeMap.
exprDisambiguator :: Expr Resolved -> Maybe Text
exprDisambiguator = \case
  And{}        -> Just "And"
  Or{}         -> Just "Or"
  RAnd{}       -> Just "RAnd"
  ROr{}        -> Just "ROr"
  Implies{}    -> Just "Implies"
  Equals{}     -> Just "Equals"
  Not{}        -> Just "Not"
  Plus{}       -> Just "Plus"
  Minus{}      -> Just "Minus"
  Times{}      -> Just "Times"
  DividedBy{}  -> Just "DividedBy"
  Modulo{}     -> Just "Modulo"
  Cons{}       -> Just "Cons"
  Leq{}        -> Just "Leq"
  Geq{}        -> Just "Geq"
  Lt{}         -> Just "Lt"
  Gt{}         -> Just "Gt"
  Proj{}       -> Just "Proj"
  Lam{}        -> Just "Lam"
  -- The built-in connectives as calls, which is how type checking leaves
  -- them, get the surface forms' tags: @NOT p@ shares its 'SrcRange' with
  -- @p@ when @p@ is a name, and with @p AND q@ in @NOT (p AND q)@, so under
  -- one "App" tag the operand's entry overwrote the connective's and its
  -- trace frame opened under the operand's node. A NOT's tag also carries
  -- its operand's, because in @NOT (NOT p)@ all three share one range.
  App _ f [x]
    | getUnique f == notUnique                    -> Just ("Not(" <> fromMaybe "" (exprDisambiguator x) <> ")")
  App _ f [_, _]
    | getUnique f == andUnique                    -> Just "And"
    | getUnique f == orUnique                     -> Just "Or"
    | getUnique f == impliesUnique                -> Just "Implies"
  App{}        -> Just "App"
  AppNamed{}   -> Just "AppNamed"
  IfThenElse{} -> Just "IfThenElse"
  MultiWayIf{} -> Just "MultiWayIf"
  Consider{}   -> Just "Consider"
  Where{}      -> Just "Where"
  LetIn{}      -> Just "LetIn"
  Percent{}    -> Just "Percent"
  List{}       -> Just "List"
  Concat{}     -> Just "Concat"
  AsString{}   -> Just "AsString"
  Lit{}        -> Just "Lit"
  _            -> Nothing

lookupTypeAt :: HasSrcRange e => InfoMap -> e -> Maybe (Type' Resolved)
lookupTypeAt info e = case rangeOf e of
  Nothing -> Nothing
  Just range ->
    case [ ty
         | (iv, TypeInfo ty _) <- IV.search range.start info
         , IV.intervalLow iv == range.start
         , IV.intervalHigh iv == range.end
         ] of
      (ty:_) -> Just ty
      []     -> Nothing
  where
    _ = ()  -- 'TypeInfo' comes from 'L4.Syntax' via the wildcard 'Info(..)' import above.

-- | Result kind byte from an L4 type. Matches @renderTraceResult@'s
-- kind switch in @runtime/jl4-runtime.mjs@.
kindFromL4Type :: Type' Resolved -> Int
kindFromL4Type t = case t of
  TyApp _ n _
    | builtinName n `elem` ["NUMBER", "number"]   -> 0
    | builtinName n `elem` ["BOOLEAN", "boolean"] -> 1
    | builtinName n `elem` ["STRING", "string"]   -> 2
  _ -> 3

-- ---------------------------------------------------------------------------
-- Diagnostics — mark functions the lowering couldn't faithfully compile
-- ---------------------------------------------------------------------------

-- | Downgrade schema exports according to per-function lowering
-- diagnostics, keyed by sanitized WASM symbol name (matching
-- 'wasmSymbol'). A flagged function stays in the schema — so the proxy
-- still sees it exists and can serve its read-only metadata — but
-- @supported = False@ tells the proxy to route evaluation to a fallback
-- engine rather than the WASM module, which cannot evaluate it
-- correctly. Functions absent from the map are left untouched. A reason
-- 'buildExport' already gave (a REFUSE) is kept, ahead of the lowering's.
applyDiagnostics :: Map Text [Text] -> WasmBundle -> WasmBundle
applyDiagnostics diags wb =
  wb { bundleExports = map mark wb.bundleExports }
  where
    mark fe = case Map.lookup fe.wasmSymbol diags of
      Nothing      -> fe
      Just reasons -> fe
        { supported = False
        -- Preserve any refusal reason already set at schema-build time
        -- (e.g. the DEONTIC-extraction guard in 'mkFunctionExport'); the
        -- lowering diagnostics are additional, not a replacement, so the
        -- caller sees the full picture rather than only the last cause.
        , unsupportedReason =
            Just (Text.intercalate "; " (uniq (maybeToList fe.unsupportedReason ++ reasons)))
        }
    -- De-duplicate while preserving first-seen order.
    uniq = go Set.empty
      where
        go _ [] = []
        go seen (r : rs)
          | r `Set.member` seen = go seen rs
          | otherwise           = r : go (Set.insert r seen) rs

-- | Convert an ExportedParam to a FunctionSchema Parameter entry.
buildParamsFromExported :: Declares -> [ExportedParam] -> Parameters
buildParamsFromExported declares params =
  let entries =
        [ (p.paramName, paramToParameter declares p)
        | p <- params
        ]
      required = [p.paramName | p <- params, p.paramRequired]
  in MkParameters
       { parameterMap = Map.fromList entries
       , required     = required
       }

paramToParameter :: Declares -> ExportedParam -> Parameter
paramToParameter declares p =
  let base = case p.paramType of
        Nothing -> emptyParam "object"
        -- 'bundleExports' leaves out a rule the export check refuses, so every
        -- input here has a shape.
        Just ty -> either (const uncheckedParameter) id
          (typeToParameter (shapeEnvFromDeclares (Map.elems declares) Map.empty) (unfoldSynonymType declares ty))
  in base
       { parameterAlias       = Nothing
       , parameterDescription = maybe "" Text.strip p.paramDescription
       }

-- | Resolve a userland type SYNONYM to its underlying type before handing
-- it to jl4-core's 'typeToParameter'.
--
-- 'typeToParameter' matches primitive type NAMES (@date@, @time@,
-- @number@, …) /before/ consulting the declares table, so a userland
-- @DECLARE Date IS A STRING@ — whose name collides with the builtin DATE —
-- is schema'd as @{"type":"string","format":"date"}@ and the runtime's
-- @marshalArg@ then parses the input into a DATE serial. But jl4-core
-- evaluates that value as a plain STRING (the synonym is transparent), and
-- the reference service compares it lexicographically. Before ledger #7
-- this only manifested as a refusal (ordered STRING comparison was
-- unsupported); now that such comparisons lower through @__l4_str_cmp@, the
-- serial-vs-string mismatch would be a silent WRONG answer
-- (@britishcitizen5@ stores dates as @DECLARE Date IS A STRING@).
--
-- Unfolding the synonym here yields the true underlying type (@Date@ →
-- STRING), so the WASM schema, its @marshalArg@, and the @__l4_str_cmp@
-- lowering all agree with the reference. The genuine builtin DATE is /not/
-- a 'SynonymDecl' in the declares map, so it is left untouched and keeps
-- its @format:date@ serial marshalling. Non-colliding synonyms already
-- resolve identically through 'typeToParameter''s own 'declareToParameter'
-- recursion, so this only changes the primitive-name-colliding cases.
-- Cycle-guarded via a visited set.
unfoldSynonymType :: Declares -> Type' Resolved -> Type' Resolved
unfoldSynonymType declares = go Set.empty
  where
    go visited ty = case ty of
      TyApp _ name []
        | not (Set.member (getUnique name) visited)
        , Just (MkDeclare _ _ _ (SynonymDecl _ inner)) <- Map.lookup (getUnique name) declares
        -> go (Set.insert (getUnique name) visited) inner
      _ -> ty

emptyParam :: Text -> Parameter
emptyParam t = Parameter
  { parameterType          = t
  , parameterAlias         = Nothing
  , parameterFormat        = Nothing
  , parameterEnum          = []
  , parameterDescription   = ""
  , parameterProperties    = Nothing
  , parameterPropertyOrder = Nothing
  , parameterItems         = Nothing
  , parameterRequired      = Nothing
  , parameterL4Type        = Nothing
  , parameterDefault       = Nothing
  , parameterOneOf         = Nothing
  }


-- ---------------------------------------------------------------------------
-- DEONTIC parameter injection — mirrors jl4-service/src/Compiler.hs
-- ---------------------------------------------------------------------------

-- | Is this a DEONTIC (contract) return type ('isContractResult')? The export
-- check refuses such a rule, so 'bundleExports' never sees one.
isDeonticType :: Type' Resolved -> Bool
isDeonticType = isContractResult

-- | For DEONTIC-returning functions, the HTTP API injects two extra
-- parameters: @startTime@ (number) and @events@ (array of
-- @{party, action, at}@ objects). We must add these to the schema
-- for compatibility with the service.
addDeonticParameters :: Maybe (Type' Resolved) -> Parameters -> Parameters
addDeonticParameters mReturnType (MkParameters props req) =
  let (partyParam, actionParam) = case mReturnType of
        Just (TyApp _ _ [partyTy, actionTy]) ->
          ( (genericDeonticParam "The party performing the action") { parameterType = paramTypeOf partyTy }
          , (genericDeonticParam "The action performed")             { parameterType = paramTypeOf actionTy }
          )
        _ ->
          ( genericDeonticParam "The party performing the action"
          , genericDeonticParam "The action performed"
          )
      startTimeParam = (emptyParam "number")
        { parameterDescription = "Start time for contract simulation" }
      eventsParam = (emptyParam "array")
        { parameterDescription = "Events for contract simulation (each: {party, action, at})"
        , parameterItems = Just $ (emptyParam "object")
            { parameterDescription = "A trace event"
            , parameterProperties = Just $ Map.fromList
                [ ("party", partyParam)
                , ("action", actionParam)
                , ("at", (emptyParam "number") { parameterDescription = "Timestamp" })
                ]
            , parameterPropertyOrder = Just ["party", "action", "at"]
            , parameterRequired = Just ["party", "action", "at"]
            }
        }
  in MkParameters
       { parameterMap = props
           <> Map.fromList [("startTime", startTimeParam), ("events", eventsParam)]
       , required = req <> ["startTime", "events"]
       }
  where
    paramTypeOf ty = case ty of
      TyApp _ n _ -> case Text.toLower (rawNameToText (rawName (getActual n))) of
        "number"  -> "number"
        "boolean" -> "boolean"
        "bool"    -> "boolean"
        "string"  -> "string"
        "text"    -> "string"
        _         -> "object"
      _ -> "object"

genericDeonticParam :: Text -> Parameter
genericDeonticParam desc = (emptyParam "object") { parameterDescription = desc }

-- ---------------------------------------------------------------------------
-- Return-type display
-- ---------------------------------------------------------------------------

-- | Peel the wrappers an inferred return type arrives in — a 'Forall'
-- (typechecker generalisation) or a residual 'Fun' return (partial
-- application) — down to the underlying return type. Mirrors the peeling
-- in 'returnTypeDisplay' so the fail-closed ABI guard in 'buildExport'
-- sees the same core type the display string does (e.g. a scalar hidden
-- under a 'Fun' stays recognised as a scalar and is not refused).
peelReturnType :: Type' Resolved -> Type' Resolved
peelReturnType (Forall _ _ inner) = peelReturnType inner
peelReturnType (Fun _ _ ret)      = peelReturnType ret
peelReturnType ty                 = ty

-- | Whether a return schema is UNdecodable by the production runtime
-- decoder ('unmarshalWithSchema' in jl4-runtime.mjs), used by the
-- fail-closed ABI guard in 'buildExport'. 'Nothing' (enum-with-data and
-- anything transitively containing it) is undecodable; so is any schema
-- with an 'RSList' anywhere, because that decoder has no list case and
-- silently drops the list (returns raw pointer bits / @null@). Keep this in
-- lockstep with the runtime's decode capabilities.
retUndecodable :: Maybe RetSchema -> Bool
retUndecodable Nothing  = True
retUndecodable (Just s) = retSchemaHasList s

-- | Does a return schema contain an 'RSList' at any depth (top level, inside
-- a MAYBE, or in a record field)? The production return decoder cannot walk
-- lists, so such a return must not ship @supported:true@.
retSchemaHasList :: RetSchema -> Bool
retSchemaHasList = \case
  RSList _         -> True
  RSMaybe inner    -> retSchemaHasList inner
  RSRecord _ _ fs  -> any retSchemaHasList (Map.elems fs)
  RSEnum _ _       -> False
  RSScalar _       -> False

-- | Diagnostic for an @\@export@ whose return type cannot be marshalled
-- across the WASM ABI (see the guard in 'buildExport').
unmarshallableReturnReason :: Text -> Text
unmarshallableReturnReason disp =
  "export return type " <> disp <> " cannot be marshalled across the WASM "
    <> "ABI: it is a list, or an enum-with-data, or a record / list / "
    <> "optional transitively containing one — shapes the production runtime "
    <> "decoder cannot walk (an enum-with-data lowers to a bare tag / "
    <> "pointer; a list has no decoder case), so the WASM return would "
    <> "silently lose the payload"

returnTypeDisplay :: Maybe (Type' Resolved) -> Text
returnTypeDisplay Nothing = "unknown"
returnTypeDisplay (Just ty)
  | isDeonticType ty = "DEONTIC"
  | otherwise = case ty of
      TyApp _ n args ->
        let nameText = Text.toUpper (rawNameToText (rawName (getActual n)))
         in if null args
              then nameText
              else nameText <> " " <> Text.intercalate " " (map (returnTypeDisplay . Just) args)
      -- Inferred types from the typechecker (used by 'enrichReturnTypes'
      -- for @MEANS@ / @DECIDE … IS@ decides without an explicit @GIVETH@)
      -- arrive wrapped in 'Forall' or as a residual 'Fun' return — peel
      -- them so the JSON carries the underlying scalar name (e.g.
      -- @"NUMBER"@) the runtime needs to pick the right unmarshaller.
      Forall _ _ inner -> returnTypeDisplay (Just inner)
      Fun _ _ ret      -> returnTypeDisplay (Just ret)
      _ -> "TYPE"

-- ---------------------------------------------------------------------------
-- JSON serialization
-- ---------------------------------------------------------------------------

instance Aeson.ToJSON FunctionExport where
  toJSON fe = Aeson.object $
    [ "name"        .= fe.apiName
    , "wasmSymbol"  .= fe.wasmSymbol
    , "description" .= fe.description
    , "parameters"  .= fe.parameters
    , "returnType"  .= fe.returnType
    , "isDeontic"   .= fe.isDeontic
    , "paramOrder"  .= fe.paramOrder
    , "supported"   .= fe.supported
    , "unsupportedReason" .= fe.unsupportedReason
    , "traceMeta"   .= fe.traceMeta
    ] ++ maybe [] (\rs -> ["returnSchema" .= rs]) fe.returnSchema
      ++ maybe [] (\dc -> ["deonticContract" .= dc]) fe.deonticContract

instance Aeson.FromJSON FunctionExport where
  parseJSON = Aeson.withObject "FunctionExport" $ \o -> FunctionExport
    <$> o .: "name"
    <*> o .: "wasmSymbol"
    <*> o .:? "description" .!= ""
    <*> o .: "parameters"
    <*> o .:? "returnType"  .!= "unknown"
    <*> o .:? "returnSchema"
    <*> o .:? "isDeontic"   .!= False
    <*> o .:? "paramOrder"  .!= []
    <*> o .:? "supported"   .!= True
    <*> o .:? "unsupportedReason"
    <*> o .:? "traceMeta"
    <*> o .:? "deonticContract"

-- | JSON shape mirrors the runtime's expected interpreter input.
--   { "kind": "OBLIGATION", "party": <DeonticExpr>, "action": <DeonticExpr>,
--     "modal": "MUST", "deadline": "14",
--     "hence": <DeonticContract|null>, "lest": <DeonticContract|null> }
--   { "kind": "FULFILLED" }
--   { "kind": "BREACH", "by": <string|null>, "because": <string|null> }
--   (plus "byKind": "name" beside a "by" that is a bare name, as an obligation's
--   "partyKind" does)
--   { "kind": "IF", "cond": <DeonticGuard>,
--     "then": <DeonticContract>, "else": <DeonticContract> }
instance Aeson.ToJSON DeonticContract where
  toJSON DCFulfilled = Aeson.object ["kind" .= ("FULFILLED" :: Text)]
  toJSON (DCBreach mBy mBec) = Aeson.object $
    [ "kind"    .= ("BREACH" :: Text)
    , "by"      .= mBy
    , "because" .= mBec
    ]
    <> [ "byKind" .= ("name" :: Text) | Just DEName{} <- [mBy] ]
  toJSON o@DCObligation{} = Aeson.object $
    [ "kind"     .= ("OBLIGATION" :: Text)
    , "party"    .= o.dcParty
    , "action"   .= o.dcAction
    , "modal"    .= o.dcModal
    , "deadline" .= o.dcDeadline
    , "hence"    .= o.dcHence
    , "lest"     .= o.dcLest
    ]
    <> [ "partyKind"  .= ("name" :: Text) | DEName{} <- [o.dcParty] ]
    <> [ "actionKind" .= ("name" :: Text) | DEName{} <- [o.dcAction] ]
  toJSON o@DCIfThenElse{} = Aeson.object
    [ "kind" .= ("IF" :: Text)
    , "cond" .= o.dcCond
    , "then" .= o.dcThen
    , "else" .= o.dcElse
    ]

instance Aeson.FromJSON DeonticContract where
  parseJSON = Aeson.withObject "DeonticContract" $ \o -> do
    kind <- o .: "kind"
    case (kind :: Text) of
      "FULFILLED" -> pure DCFulfilled
      "BREACH"    -> DCBreach
        <$> (fmap . tagName <$> o .:? "byKind" <*> o .:? "by")
        <*> o .:? "because"
      "OBLIGATION" -> DCObligation
        <$> (tagName <$> o .:? "partyKind" <*> o .: "party")
        <*> (tagName <$> o .:? "actionKind" <*> o .: "action")
        <*> o .: "modal"
        <*> o .:? "deadline"
        <*> o .:? "hence"
        <*> o .:? "lest"
      "IF" -> DCIfThenElse
        <$> o .: "cond"
        <*> o .: "then"
        <*> o .: "else"
      _ -> fail ("unknown DeonticContract kind: " ++ Text.unpack kind)

-- | DeonticExpr ⇄ JSON: a name or source as a bare string, a param ref as
-- '{"param": "<name>"}'. The runtime branches on @typeof@. A name is the same
-- string as source; 'DeonticContract' says which in a sibling key.
instance Aeson.ToJSON DeonticExpr where
  toJSON (DEName    t) = Aeson.toJSON t
  toJSON (DELiteral t) = Aeson.toJSON t
  toJSON (DEParam   t) = Aeson.object ["param" .= t]

instance Aeson.FromJSON DeonticExpr where
  parseJSON v = case v of
    Aeson.String t -> pure (DELiteral t)
    Aeson.Object o -> DEParam <$> o .: "param"
    _ -> fail "DeonticExpr: expected string (literal) or {param: name}"

-- | Apply a sibling @partyKind@ \/ @actionKind@ key to the expression it
-- describes: @"name"@ makes a literal a bare name.
tagName :: Maybe Text -> DeonticExpr -> DeonticExpr
tagName (Just "name") (DELiteral t) = DEName t
tagName _             e             = e

-- | DeonticGuard ⇄ JSON: tagged-record form, mirroring DeonticContract.
instance Aeson.ToJSON DeonticGuard where
  toJSON = \case
    DGLitNum n  -> Aeson.object ["kind" .= ("lit"  :: Text), "type" .= ("number"  :: Text), "value" .= n]
    DGLitStr s  -> Aeson.object ["kind" .= ("lit"  :: Text), "type" .= ("string"  :: Text), "value" .= s]
    DGLitBool b -> Aeson.object ["kind" .= ("lit"  :: Text), "type" .= ("boolean" :: Text), "value" .= b]
    DGVar n     -> Aeson.object ["kind" .= ("var"  :: Text), "name"  .= n]
    DGProj inner field -> Aeson.object ["kind" .= ("proj" :: Text), "expr" .= inner, "field" .= field]
    DGEquals a b -> binOp "eq"  a b
    DGAnd    a b -> binOp "and" a b
    DGOr     a b -> binOp "or"  a b
    DGLt     a b -> binOp "lt"  a b
    DGGt     a b -> binOp "gt"  a b
    DGLeq    a b -> binOp "leq" a b
    DGGeq    a b -> binOp "geq" a b
    DGNot    a   -> Aeson.object ["kind" .= ("not" :: Text), "expr" .= a]
   where
    binOp op a b = Aeson.object ["kind" .= (op :: Text), "lhs" .= a, "rhs" .= b]

instance Aeson.FromJSON DeonticGuard where
  parseJSON = Aeson.withObject "DeonticGuard" $ \o -> do
    kind <- o .: "kind"
    case (kind :: Text) of
      "lit" -> do
        ty <- o .: "type"
        case (ty :: Text) of
          "number"  -> DGLitNum  <$> o .: "value"
          "string"  -> DGLitStr  <$> o .: "value"
          "boolean" -> DGLitBool <$> o .: "value"
          _ -> fail ("unknown DeonticGuard lit type: " ++ Text.unpack ty)
      "var"  -> DGVar  <$> o .: "name"
      "proj" -> DGProj <$> o .: "expr" <*> o .: "field"
      "eq"   -> DGEquals <$> o .: "lhs" <*> o .: "rhs"
      "and"  -> DGAnd    <$> o .: "lhs" <*> o .: "rhs"
      "or"   -> DGOr     <$> o .: "lhs" <*> o .: "rhs"
      "lt"   -> DGLt     <$> o .: "lhs" <*> o .: "rhs"
      "gt"   -> DGGt     <$> o .: "lhs" <*> o .: "rhs"
      "leq"  -> DGLeq    <$> o .: "lhs" <*> o .: "rhs"
      "geq"  -> DGGeq    <$> o .: "lhs" <*> o .: "rhs"
      "not"  -> DGNot    <$> o .: "expr"
      _ -> fail ("unknown DeonticGuard kind: " ++ Text.unpack kind)

instance Aeson.ToJSON TraceMeta where
  toJSON tm = Aeson.object
    [ "fnName"           .= tm.tmFnNamePretty
    , "body"             .= tm.tmBodyPretty
    , "params"           .= tm.tmParamPretties
    , "nodes"            .= tm.tmNodes
    , "fnValueNodeId"    .= tm.tmFnValueNodeId
    ]

instance Aeson.FromJSON TraceMeta where
  parseJSON = Aeson.withObject "TraceMeta" $ \o -> TraceMeta
    <$> o .: "fnName"
    <*> o .: "body"
    <*> o .:? "params" .!= []
    <*> o .:? "nodes"  .!= []
    <*> o .:? "fnValueNodeId" .!= 0

instance Aeson.ToJSON TraceNode where
  toJSON tn = Aeson.object $
    [ "id"          .= tn.tnId
    , "exampleCode" .= tn.tnExampleCode
    , "resultKind"  .= tn.tnResultKind
    ]
    ++ maybe [] (\s -> ["special" .= s]) tn.tnSpecial
    ++ maybe [] (\p -> ["proj" .= p]) tn.tnProj
    ++ maybe [] (\s -> ["returnSchema" .= s]) tn.tnReturnSchema
    ++ maybe [] (\l -> ["bindingLabel" .= l]) tn.tnBindingLabel

instance Aeson.FromJSON TraceNode where
  parseJSON = Aeson.withObject "TraceNode" $ \o -> TraceNode
    <$> o .: "id"
    <*> o .: "exampleCode"
    <*> o .:? "resultKind" .!= 3
    <*> o .:? "special"
    <*> o .:? "proj"
    <*> o .:? "returnSchema"
    <*> o .:? "bindingLabel"

instance Aeson.ToJSON ProjData where
  toJSON pd = Aeson.object
    [ "appForm"    .= pd.pdAppForm
    , "fieldName"  .= pd.pdFieldName
    , "considerEx" .= pd.pdConsiderEx
    ]

instance Aeson.FromJSON ProjData where
  parseJSON = Aeson.withObject "ProjData" $ \o -> ProjData
    <$> o .: "appForm"
    <*> o .: "fieldName"
    <*> o .: "considerEx"

instance Aeson.ToJSON RetSchema where
  toJSON s = case s of
    RSScalar t -> Aeson.object ["kind" .= ("scalar" :: Text), "type" .= t]
    RSEnum t vs -> Aeson.object ["kind" .= ("enum" :: Text), "type" .= t, "values" .= vs]
    RSMaybe inner -> Aeson.object ["kind" .= ("maybe" :: Text), "inner" .= inner]
    RSList items -> Aeson.object ["kind" .= ("list" :: Text), "items" .= items]
    RSRecord name fieldsOrder fieldMap -> Aeson.object
      [ "kind" .= ("record" :: Text)
      , "name" .= name
      , "fieldOrder" .= fieldsOrder
      , "fields" .= Aeson.object
          [ (Aeson.Key.fromText fn, Aeson.toJSON fs)
          | fn <- fieldsOrder
          , Just fs <- [Map.lookup fn fieldMap]
          ]
      ]

instance Aeson.FromJSON RetSchema where
  parseJSON = Aeson.withObject "RetSchema" $ \o -> do
    kind :: Text <- o .: "kind"
    case kind of
      "scalar" -> RSScalar <$> o .: "type"
      "enum"   -> RSEnum  <$> o .: "type" <*> o .: "values"
      "maybe"  -> RSMaybe <$> o .: "inner"
      "list"   -> RSList  <$> o .: "items"
      "record" -> do
        name <- o .: "name"
        order_ <- o .: "fieldOrder"
        fieldsObj :: Map Text RetSchema <- o .: "fields"
        pure (RSRecord name order_ fieldsObj)
      _ -> fail ("unknown RetSchema kind: " <> Text.unpack kind)

instance Aeson.ToJSON StateGraphExport where
  toJSON sge = Aeson.object
    [ "name" .= sge.sgeName
    , "dot"  .= sge.sgeDot
    ]

instance Aeson.ToJSON WasmBundle where
  toJSON wb = Aeson.object
    [ "wasmFile" .= wb.bundleWasmFile
    , "version"  .= wb.bundleVersion
    , "functions" .= Aeson.object
        [ (Aeson.Key.fromText fe.apiName, Aeson.toJSON fe)
        | fe <- wb.bundleExports
        ]
    , "stateGraphs" .= wb.bundleStateGraphs
    , "helperTraceMeta" .= Aeson.object
        [ (Aeson.Key.fromText sym, Aeson.toJSON tm)
        | (sym, tm) <- wb.bundleHelpers
        ]
    ]

encodeBundle :: WasmBundle -> LBS.ByteString
encodeBundle = Aeson.encode

writeBundleFile :: FilePath -> WasmBundle -> IO ()
writeBundleFile path bundle = LBS.writeFile path (encodeBundle bundle)
