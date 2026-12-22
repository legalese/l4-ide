{-# LANGUAGE CPP #-}
module L4.Export (
  ExportedFunction (..),
  ExportedParam (..),
  ParamSource (..),
  honouredDefault,
  isRequiredInput,
  DescFlags (..),
  ParsedDesc (..),
  TypeDescMap,
  parseDescText,
  getExportedFunctions,
  expandRequired,
  getDefaultFunction,
  enrichReturnTypes,
  enrichParamTypes,
  buildTypeDescMap,
  assumesFromModule,
  assumesReadBy,
  collectReferencedUniques,
  decideBodiesFromModule,
  transitiveReferencedUniques,
  transitiveReferencedUniquesWith,
  AssumeRewrite (..),
  rewriteModuleAssumes,
  extractAssumeParamTypes,
  extractAssumeParamsWithDefaults,
  extractAssumeParamResolveds,
  extractImplicitAssumeParams,
  hasTypeInferenceVars,
  validateExportInputs,
  validateExportImplicitImports,
  validateExportUntypedAssumes,
  untypedAssumeReaders,
  collectExportedDecides,
  checkExports,
  isContractResult,
  ExportError (..),
  ExportSite (..),
  AssumeKind (..),
  exportErrorRange,
  exportErrorFunction,
  exportErrorSeverity,
  isRefusal,
  exportErrorCode,
  withoutRefused,
  refusalsOf,
  prettyExportError,
  isExportedDecide,
  isNonexhaustiveDecide,
  isNonassertableDecide,
) where

import Base

#if defined(SERIALISE_ENABLED)
import Codec.Serialise (Serialise)
#endif
import Control.Applicative ((<|>))
import qualified Base.Text as Text
import Data.Char (isSpace)
import qualified Data.List as List
import qualified Data.Map.Lazy as LazyMap
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import L4.Annotation (getAnno, rangeOf)
import L4.Parser.SrcSpan (SrcRange)
import L4.Syntax
import L4.Names (filterGivenSigTo, getName, isSectionBinderElaboration, sectionGivenNames)
import L4.TypeSynonym (declaresFromModule, expandSynonyms)
import L4.TypeCheck.Environment (contractUnique, maybeUnique)
import L4.Export.Shape (ShapeEnv (..), Unsendable (..), isUnresolved, jsonShape, unsendableHint, unsendableWhat)
import L4.TypeCheck.Types (CheckErrorWithContext(..), CheckError(..), CheckEntity(..), CheckErrorContext(..), EntityInfo, Severity (..), UntypedAssumeSite (..), UntypedAssume (..), UntypedAssumeReaders)
import Optics

type TypeDescMap = Map.Map Unique Text

data ExportedFunction = ExportedFunction
  { exportName :: !Text
  , exportDescription :: !Text
  , exportIsDefault :: !Bool
  , exportParams :: ![ExportedParam]
  , exportReturnType :: !(Maybe (Type' Resolved))
  , exportDecide :: !(Decide Resolved)
  }
  deriving stock (Eq, Show, Generic)
#if defined(SERIALISE_ENABLED)
  deriving anyclass (Serialise)
#endif

data ExportedParam = ExportedParam
  { paramName :: !Text
  , paramType :: !(Maybe (Type' Resolved))
  , paramDescription :: !(Maybe Text)
  , paramRequired :: !Bool
  , paramDefault :: !(Maybe (Expr Resolved)) -- ^ TYPICALLY default value, if declared
  , paramSource :: !ParamSource -- ^ how the input was declared
  }
  deriving stock (Eq, Show, Generic)
#if defined(SERIALISE_ENABLED)
  deriving anyclass (Serialise)
#endif

-- | How an export's input was declared. It decides whether a @TYPICALLY@ on
-- it is a default anything honours yet ('honouredDefault').
data ParamSource
  = GivenInput         -- ^ the export's own @GIVEN@
  | SectionGivenInput  -- ^ a section @GIVEN@ the export reads
  | AssumeInput        -- ^ an @ASSUME@ the export reads
  deriving stock (Eq, Show, Generic)
#if defined(SERIALISE_ENABLED)
  deriving anyclass (Serialise)
#endif

-- | The default a caller may leave this input out for, if any: a @TYPICALLY@
-- on a rule or section @GIVEN@ (W2, W3 of TYPICALLY-ONE-BEHAVIOUR-SPEC.md).
--
-- Not on a written @ASSUME@: @#EVAL@ does not honour that default either
-- (§2, p6), and honouring it is W6 (ruling T2), which lands the schema half
-- after this. Until then it is published as no default, so that the schema,
-- @l4 batch@ and the service agree with @#EVAL@ about it.
honouredDefault :: ExportedParam -> Maybe (Expr Resolved)
honouredDefault p = case p.paramSource of
  AssumeInput -> Nothing
  _           -> p.paramDefault

-- | Whether a request must supply this input while presumption is on (the
-- default, T4): a @MAYBE@ input may be left out and is @NOTHING@, and one
-- with an honoured default may be left out and takes it. With presumption
-- off, every input is required (T1b, T3c).
isRequiredInput :: ExportedParam -> Bool
isRequiredInput p = p.paramRequired && isNothing (honouredDefault p)

data DescFlags = DescFlags
  { isDefault :: !Bool
  , isExport :: !Bool
  , isNonexhaustive :: !Bool
  -- ^ @\@nonexhaustive@: the author declares this definition deliberately partial
  -- (not defined for all inputs; evaluation fails outside its domain), which
  -- silences the non-exhaustive-CONSIDER warning for its body. Redundancy
  -- warnings stay active.
  }
  deriving stock (Eq, Show)

data ParsedDesc = ParsedDesc
  { flags :: !DescFlags
  , description :: !Text
  }
  deriving stock (Eq, Show)

parseDescText :: Text -> ParsedDesc
parseDescText txt =
  let
    trimmed = Text.strip txt
    (flags', remainder) = consumeKeywords trimmed initialFlags
  in
    ParsedDesc
      { flags = flags'
      , description = Text.strip remainder
      }
 where
  initialFlags =
    DescFlags
      { isDefault = False
      , isExport = False
      , isNonexhaustive = False
      }

  consumeKeywords t flagsAcc =
    let current = Text.stripStart t
    in case Text.uncons current of
      Nothing -> (flagsAcc, current)
      Just _ ->
        let (token, rest) = Text.break isSpace current
            restStripped = Text.stripStart rest
        in case Text.toLower token of
          "default" ->
            consumeKeywords
              restStripped
              flagsAcc
                { isDefault = True
                , isExport = True
                }
          "export" ->
            consumeKeywords restStripped flagsAcc{isExport = True}
          "nonexhaustive" ->
            consumeKeywords restStripped flagsAcc{isNonexhaustive = True}
          _ -> (flagsAcc, current)

getExportedFunctions :: Module Resolved -> [ExportedFunction]
getExportedFunctions mod'@(MkModule _ _ section) =
  let typeDescMap = buildTypeDescMap mod'
      assumes = assumesFromModule mod'
      declares = declaresFromModule mod'
      -- An input typed with a synonym for MAYBE may be left out, as the
      -- service's wrapper and the decoder treat it ('maybeSynonymHeads' in
      -- jl4-service), so it is not required.
      expanded ef = ef { exportParams = map (expandRequired declares) ef.exportParams }
      explicitExports = map expanded (collectSection typeDescMap assumes section)
  in case explicitExports of
    -- No explicit exports: return nothing (only explicit @export annotations count)
    [] -> []
    -- Has explicit exports but no default: mark the topmost as default
    _ | not (any (\ef -> ef.exportIsDefault) explicitExports) ->
        case explicitExports of
          (firstExport : rest) -> firstExport { exportIsDefault = True } : rest
    -- Has explicit exports with default: use as-is
    _ -> explicitExports
 where
  collectSection tdm assumes' (MkSection _ _ _ _ decls) =
    decls >>= collectDecl tdm assumes'

  -- What each rule calls, read once for every export of the module.
  calls = callTableFromModule mod'

  collectDecl tdm assumes' = \ case
    Decide _ dec -> maybeToList (buildExportedFunction mod' calls tdm assumes' dec)
    Section _ sub -> collectSection tdm assumes' sub
    _ -> []


getDefaultFunction :: Module Resolved -> Maybe ExportedFunction
getDefaultFunction =
  List.find isDefaultExport . getExportedFunctions
 where
  isDefaultExport ExportedFunction{exportIsDefault = flag} = flag

-- | Fill in missing return types using type-checker entity info.
-- When a DECIDE has no explicit GIVETH, we look up the function's inferred
-- type from 'EntityInfo' and extract the return type from it.
enrichReturnTypes :: EntityInfo -> [ExportedFunction] -> [ExportedFunction]
enrichReturnTypes entInfo = map enrich
 where
  enrich ef
    | Just _ <- ef.exportReturnType = ef  -- already has a return type
    | otherwise =
        let MkDecide _ _ (MkAppForm _ name _ _) _ = ef.exportDecide
        in ef { exportReturnType = inferredReturnType entInfo name }

-- | The return type the type checker inferred for a definition.
inferredReturnType :: EntityInfo -> Resolved -> Maybe (Type' Resolved)
inferredReturnType entInfo name =
  case Map.lookup (getUnique name) entInfo of
    Just (_, KnownTerm ty _) ->
      Just (resultOf ty)
    _ -> Nothing
 where
  -- A generic definition's type is quantified over its type variables, and they
  -- stay in scope for its result.
  resultOf = \case
    Forall ann vars inner -> Forall ann vars (resultOf inner)
    Fun _ _ ret -> ret
    other -> other

-- | Fill in missing parameter types using type-checker entity info — the
-- parameter-side sibling of 'enrichReturnTypes'. A bare-head DECIDE
-- (@DECIDE factorial x IS …@ with no GIVEN) carries no annotated type for
-- its params, but the typechecker still infers one; we look up the
-- function's inferred 'Fun' type and pair its argument types with the
-- params positionally. Only the leading GIVEN\/head params are paired —
-- ASSUME-derived params (appended after them by 'buildExportedFunction')
-- carry their own type signature and the argument list has run out by the
-- time the zip reaches them. Params that already have a type are never
-- overwritten.
enrichParamTypes :: EntityInfo -> [ExportedFunction] -> [ExportedFunction]
enrichParamTypes entInfo = map enrich
 where
  enrich ef
    | all (isJust . (.paramType)) ef.exportParams = ef
    | otherwise =
        let MkDecide _ _ (MkAppForm _ name _ _) _ = ef.exportDecide
        in ef { exportParams = zipFill ef.exportParams (inferArgTypes name) }

  inferArgTypes :: Resolved -> [Type' Resolved]
  inferArgTypes name =
    case Map.lookup (getUnique name) entInfo of
      Just (_, KnownTerm (Fun _ args _) _) ->
        [ty | MkOptionallyNamedType _ _ ty <- args]
      _ -> []

  zipFill ps tys = zipWith fill ps (map Just tys ++ repeat Nothing)

  fill p mty
    | isJust p.paramType = p
    -- An inference variable means the typechecker never pinned the type
    -- down; @{"type":"object"}@ is wrong for a scalar, but an InfVar-derived
    -- schema entry would be a differently-shaped lie. Leave it untyped.
    | Just ty <- mty, not (hasInfVar ty) =
        p { paramType = Just ty
          , paramRequired = not (isMaybeType (Just ty))
          }
    | otherwise = p

  hasInfVar :: Type' Resolved -> Bool
  hasInfVar = \ case
    InfVar {} -> True
    TyApp _ _ tys -> any hasInfVar tys
    Fun _ args ret -> any hasInfVar [ty | MkOptionallyNamedType _ _ ty <- args] || hasInfVar ret
    Forall _ _ ty -> hasInfVar ty
    Type {} -> False

-- | The type the type checker inferred for an ASSUME, from how the rest of the
-- file uses it. It is for an ASSUME that is written with no type
-- ('assumeType'), and it may be a type that the checker could not work out. It
-- chooses only what advice goes with the refusal of an ASSUME that an imported
-- module declares ('assumeKind'): what an export publishes does not read it.
inferredAssumeType :: EntityInfo -> Assume Resolved -> Maybe (Type' Resolved)
inferredAssumeType entInfo (MkAssume _ _ (MkAppForm _ name _ _) _ _) =
  case Map.lookup (getUnique name) entInfo of
    Just (_, KnownTerm ty _) -> Just ty
    _ -> Nothing

buildExportedFunction
  :: Module Resolved
  -> CallTable
  -> TypeDescMap
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> Maybe ExportedFunction
buildExportedFunction mod' calls typeDescMap assumes decide@(MkDecide _ tySig appForm _) = do
  desc <- getAnno decide ^. annDesc
  let parsed = parseDescText (getDesc desc)
  guard (parsed.flags.isExport)
  let givenParams = extractParams typeDescMap tySig
      assumedParams = extractAssumedDependencies calls typeDescMap assumes decide
                        (sectionBinderUniques mod')
  pure
    ExportedFunction
      { exportName = resolvedToText (extractAppFormName appForm)
      , exportDescription = parsed.description
      , exportIsDefault = parsed.flags.isDefault
      , exportParams = givenParams <> assumedParams
      , exportReturnType = extractReturnType tySig
      , exportDecide = decide
      }

extractAppFormName :: AppForm Resolved -> Resolved
extractAppFormName (MkAppForm _ name _ _) = name

extractParams :: TypeDescMap -> TypeSig Resolved -> [ExportedParam]
extractParams typeDescMap (MkTypeSig _ (MkGivenSig _ names) _) =
  fmap toParam names
 where
  toParam (MkOptionallyTypedName ann resolved mType mTypically) =
    let paramDesc = fmap getDesc (ann ^. annDesc)
        fallbackDesc = mType >>= getTypeDesc typeDescMap
    in ExportedParam
      { paramName = resolvedToText resolved
      , paramType = mType
      , paramDescription = paramDesc <|> fallbackDesc
      , paramRequired = not (isMaybeType mType)
      , paramDefault = mTypically
      , paramSource = GivenInput
      }

-- | The ASSUMEs that are a section @GIVEN@'s elaboration
-- ('L4.Desugar.desugarSectionGivens'), as opposed to written ones.
sectionBinderUniques :: Module Resolved -> Set.Set Unique
sectionBinderUniques (MkModule _ _ sect) = go sect
 where
  go (MkSection _ _ _ mgiven decls) =
    Set.fromList
      [ getUnique r
      | d@(Assume _ (MkAssume _ _ (MkAppForm _ r [] _) _ _)) <- decls
      , isSectionBinderElaboration (sectionGivenNames mgiven) d
      ]
    <> foldMap go [ s | Section _ s <- decls ]

extractReturnType :: TypeSig Resolved -> Maybe (Type' Resolved)
extractReturnType (MkTypeSig _ _ giveth) =
  (\(MkGivethSig _ ty) -> ty) <$> giveth

resolvedToText :: Resolved -> Text
resolvedToText =
  rawNameToText . rawName . getActual

buildTypeDescMap :: Module Resolved -> TypeDescMap
buildTypeDescMap (MkModule _ _ section) =
  Map.fromList (collectSection section)
 where
  collectSection (MkSection _ _ _ _ decls) =
    decls >>= collectDecl

  collectDecl = \ case
    Declare _ (MkDeclare ann _ (MkAppForm _ name _ _) _) ->
      case ann ^. annDesc of
        Just desc -> [(getUnique name, getDesc desc)]
        Nothing -> []
    Section _ sub -> collectSection sub
    _ -> []

getTypeDesc :: TypeDescMap -> Type' Resolved -> Maybe Text
getTypeDesc typeDescMap = \ case
  TyApp _ name _ -> Map.lookup (getUnique name) typeDescMap
  _ -> Nothing

-- | Collect all non-function ASSUME declarations from a module.
-- Function-typed ASSUMEs are filtered out per design decision.
-- This includes types that expand to functions via type synonyms, and an
-- ASSUME that takes inputs of its own ('isFunctionAssume').
assumesFromModule :: Module Resolved -> Map.Map Unique (Assume Resolved)
assumesFromModule mod'@(MkModule _ _ section) =
  Map.fromList (collectSection section)
 where
  synonyms = collectTypeSynonyms mod'

  collectSection (MkSection _ _ _ _ decls) =
    decls >>= collectDecl

  collectDecl = \case
    Assume _ assume@(MkAssume _ _ (MkAppForm _ name _ _) _ _)
      | isFunctionAssume synonyms assume -> []  -- Skip function-typed ASSUMEs
      | otherwise -> [(getUnique name, assume)]
    Section _ sub -> collectSection sub
    _ -> []

-- | Collect all type synonym declarations from a module.
-- Returns a map from type name Unique to the underlying type.
collectTypeSynonyms :: Module Resolved -> Map.Map Unique (Type' Resolved)
collectTypeSynonyms (MkModule _ _ section) =
  Map.fromList (goSection section)
 where
  goSection (MkSection _ _ _ _ decls) =
    decls >>= goDecl

  goDecl = \case
    Declare _ (MkDeclare _ _ (MkAppForm _ name _ _) (SynonymDecl _ ty)) ->
      [(getUnique name, ty)]
    Section _ sub -> goSection sub
    _ -> []

-- | Check if a type /contains/ a function type anywhere — expanding type
-- synonyms and recursing into parameterised type constructors
-- (@MAYBE OF (FUNCTION FROM A TO B)@, @LIST OF FUNCTION …@, etc.).
-- @\@export@ cannot accept any such parameter because functions can't be
-- passed over JSON regardless of their wrapper.
isFunctionTypeExpanded :: Map.Map Unique (Type' Resolved) -> Type' Resolved -> Bool
isFunctionTypeExpanded synonyms = go Set.empty
 where
  go visited ty = case ty of
    Fun {} -> True
    Forall _ _ inner -> go visited inner
    TyApp _ name args ->
      let u = getUnique name
          expansion = case Map.lookup u synonyms of
            Just expanded | not (Set.member u visited) ->
              go (Set.insert u visited) expanded
            _ -> False
      in expansion || any (go visited) args
    _ -> False

-- | Does an ASSUME take inputs of its own, as @GIVEN x IS A NUMBER@ above
-- @ASSUME f x IS A NUMBER@ does, or @GIVEN x IS A NUMBER@ and @GIVETH A NUMBER@
-- above @ASSUME h x@? Its written type is then what it answers, and what it is
-- is a function, whatever that type is.
--
-- It looks at the arguments of the app form alone. The type checker copies only
-- the term inputs of the signature there: a @GIVEN a IS A TYPE@ is a type
-- variable that quantifies the ASSUME (@jl4/examples/ok/tbd.l4@), not an input
-- ('L4.TypeCheck.isQuantifier').
assumeTakesInputs :: Assume Resolved -> Bool
assumeTakesInputs (MkAssume _ _ (MkAppForm _ _ args _) _ _) = not (null args)

-- | The type that an ASSUME is written with: the one after @IS A@, or, when
-- there is none, the one in the @GIVETH@ above it, as
-- @GIVETH A FUNCTION FROM NUMBER TO NUMBER@ above @ASSUME g@ has it. The type
-- checker reads the two as one type ('mergeResultTypeInto' in
-- "L4.TypeCheck"). 'Nothing' when it is written in neither.
assumeType :: Assume Resolved -> Maybe (Type' Resolved)
assumeType (MkAssume _ tySig _ mType _) = mType <|> extractReturnType tySig

-- | Is an ASSUME a function, for what an @export may take? It takes inputs of
-- its own ('assumeTakesInputs'), or its type has a function in it, behind a
-- synonym or inside a @MAYBE OF@ too ('isFunctionTypeExpanded').
isFunctionAssume :: Map.Map Unique (Type' Resolved) -> Assume Resolved -> Bool
isFunctionAssume synonyms assume =
  assumeTakesInputs assume || maybe False (isFunctionTypeExpanded synonyms) (assumeType assume)

-- | Collect the 'Unique' of every identifier the expression references
-- /directly/ — as a plain variable (@App _ ref []@), a function applied to
-- positional arguments (@App _ ref [arg, ...]@) or to named arguments
-- ('AppNamed'), or the field head of a projection (a computed @MEANS@
-- record field desugars to a top-level selector DECIDE, which must be
-- walked like any other callee). WHERE-locals and lambdas are part of the
-- body expression, so their references are collected too.
--
-- It walks with 'cosmosExpr', which finds the same expressions in the same
-- order as @cosmosOf (gplate \@(Expr Resolved))@ and allocates less for it.
-- Measured on 2026-12-11 on @main@ (not measured again in the merge of @main@
-- into @unstable@), before the walk was changed there: a temporary
-- probe in @jl4-core-test@ (not kept) saw 0.50 MB for each call with
-- @cosmosOf@, for a rule whose body is one name and for one of four nodes
-- alike, and 19 KB on average with 'cosmosExpr' for each of 61 one-line rules;
-- and the check of one export over a chain of 60 rules (the example "pays
-- little for each rule that an export calls" of @ExportReachScaleSpec@, 61
-- calls) allocated 32,688,376 bytes with @cosmosOf@ and 2.0 MiB with
-- 'cosmosExpr'.
--
-- This is one body deep: it does not follow references into the bodies of
-- the definitions they name. For the read-set of an export — what an
-- evaluation of it will actually demand — use 'transitiveReferencedUniques'.
--
-- Upstream callers intersect this set with a pre-filtered map (e.g.
-- 'assumesFromModule' drops function-typed ASSUMEs), so semantic
-- specialization happens at the filter step rather than in the collector.
collectReferencedUniques :: Expr Resolved -> Set.Set Unique
collectReferencedUniques =
  foldMapOf cosmosExpr $ \case
    App _ r _        -> Set.singleton (getUnique r)
    AppNamed _ r _ _ -> Set.singleton (getUnique r)
    Proj _ _ f       -> Set.singleton (getUnique f)
    _ -> Set.empty

-- | The body of every module-level DECIDE (in any section), keyed by the
-- 'Unique' of the name it defines. This is the call graph's edge table:
-- 'transitiveReferencedUniques' follows a reference into its body.
decideBodiesFromModule :: Module Resolved -> Map.Map Unique (Expr Resolved)
decideBodiesFromModule (MkModule _ _ section) =
  Map.fromList (goSection section)
 where
  goSection (MkSection _ _ _ _ decls) = decls >>= goDecl
  goDecl = \case
    Decide _ (MkDecide _ _ (MkAppForm _ name _ _) body) -> [(getUnique name, body)]
    Section _ sub -> goSection sub
    _ -> []

-- | The transitive read-set of an expression: every 'Unique' it references
-- directly ('collectReferencedUniques'), plus everything referenced by the
-- body of any module-level definition reachable from it through the call
-- graph — so an @\@export@ whose helper reads an ASSUME is charged with
-- that ASSUME. Cycle-safe: recursive and mutually recursive definitions
-- are visited once.
--
-- Callers that want the ASSUMEs an export depends on should go through
-- 'assumesReadBy'; this is the one place that closure is computed, so the
-- schema, the direct evaluator, the batch wrapper and the WASM ABI all
-- agree on what a request must supply.
transitiveReferencedUniques :: Module Resolved -> Expr Resolved -> Set.Set Unique
transitiveReferencedUniques mod' =
  transitiveReferencedUniquesWith (decideBodiesFromModule mod')

-- | 'transitiveReferencedUniques' against an already-built edge table.
--
-- Same closure, same answer; the only difference is that the caller keeps the
-- table. 'L4.Discharge' asks for the read-set of every definition in a module
-- at once, and rebuilding 'decideBodiesFromModule' per definition would make
-- that quadratic in the size of the module.
transitiveReferencedUniquesWith
  :: Map.Map Unique (Expr Resolved) -> Expr Resolved -> Set.Set Unique
transitiveReferencedUniquesWith defs =
  closureOver (maybe Set.empty collectReferencedUniques . (`Map.lookup` defs)) . collectReferencedUniques

-- | Everything that a set of names leads to, given what each name calls: the
-- names themselves, and what the body of each calls, and so on. A name is
-- followed once, so a rule that calls itself, or two that call each other, end.
closureOver :: (Unique -> Set.Set Unique) -> Set.Set Unique -> Set.Set Unique
closureOver callsOf = go Set.empty . Set.toList
 where
  go seen [] = seen
  go seen (u : us)
    | Set.member u seen = go seen us
    | otherwise = go (Set.insert u seen) (Set.toList (callsOf u) <> us)

-- | What the body of each module-level definition names ('collectReferencedUniques'),
-- keyed by the 'Unique' of the definition.
--
-- The entries are worked out when first asked for, and are kept: a closure over
-- the call graph for each of the many exports of one module ('closureOverCalls')
-- reads the body of each rule once, and not once for each export that reaches
-- it. Reading a body costs about 50 KB of allocation (4,960,440 bytes for the
-- 100 rules of 40 exports over a chain of 60, measured on 2026-12-22), and
-- reading again, for each export, the rules that it reaches cost 124 MB for
-- those 40 exports ('assumesReadBy' for all of them, measured the same day).
type CallTable = Map.Map Unique (Set.Set Unique)

-- | The 'CallTable' of the definitions of a module.
callTableFromModule :: Module Resolved -> CallTable
callTableFromModule = LazyMap.map collectReferencedUniques . decideBodiesFromModule

-- | What a set of names leads to, in a 'CallTable'.
closureOverCalls :: CallTable -> Set.Set Unique -> Set.Set Unique
closureOverCalls calls = closureOver (\u -> Map.findWithDefault Set.empty u calls)

-- | The ASSUMEs (drawn from a pre-filtered map such as 'assumesFromModule')
-- that a DECIDE reads — directly, or through any definition it reaches.
-- Returned in the map's key order (declaration order of the 'Unique's),
-- which is the order every consumer presents them in.
assumesReadBy
  :: Module Resolved
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> [Assume Resolved]
assumesReadBy mod' = assumesReadByTable (callTableFromModule mod')

-- | 'assumesReadBy' with the 'CallTable' of the module, which a caller that has
-- many exports to ask about makes once. The table may also hold the rules of the
-- modules that the module imports ('checkExports'): none of them can name an
-- ASSUME of the module, so the answer is the same.
assumesReadByTable
  :: CallTable
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> [Assume Resolved]
assumesReadByTable calls assumes (MkDecide _ _ _ body) =
  assumesReadFrom calls assumes (collectReferencedUniques body)

-- | 'assumesReadByTable' of a rule whose body calls these names
-- ('collectReferencedUniques'), which the caller has found already.
assumesReadFrom
  :: CallTable
  -> Map.Map Unique (Assume Resolved)
  -> Set.Set Unique
  -> [Assume Resolved]
assumesReadFrom calls assumes bodyCalls =
  let referencedUniques = closureOverCalls calls bodyCalls
  in [ assume
     | (uniq, assume) <- Map.toList assumes
     , Set.member uniq referencedUniques
     ]

-- | What 'rewriteModuleAssumes' should do with one module-level ASSUME.
data AssumeRewrite
  = KeepAssume
  | DropAssume
  | ReplaceAssume (TopDecl Resolved)
    -- ^ the ASSUME is gone, and so is its section's @GIVEN@ for it, so
    -- 'L4.Print.prettyLayout' does not re-introduce it
  | BindAssume (TopDecl Resolved)
    -- ^ a section @GIVEN@'s elaboration given a value, still a section
    -- @GIVEN@: its section's heading keeps it, so 'L4.Discharge.dischargeModule'
    -- still makes every rule that reads it a function of it, and an inner
    -- @WITH@ that overrides it for one call still has something to override
    -- (smucclaw/l4-ide#1000). For a module that is evaluated and not printed.

-- | Rewrite every module-level ASSUME (in any section). Used to bind
-- supplied values for ASSUMEs at evaluation time: the evaluator keeps an
-- ASSUME as 'ValAssumed' at its own address in the module environment,
-- which every closure in the module captures, so a @LET@ around a call
-- cannot reach a helper that reads it — but a definition installed at the
-- ASSUME's own address (same 'Resolved', hence same 'Unique') can.
rewriteModuleAssumes
  :: (Assume Resolved -> AssumeRewrite)
  -> Module Resolved
  -> Module Resolved
rewriteModuleAssumes rewrite (MkModule ann uri section) =
  MkModule ann uri (goSection section)
 where
  -- Hold a section's own GIVEN and its elaborations in step (see the invariant
  -- on 'L4.Desugar.desugarSectionGivens'): a parameter whose elaboration was
  -- dropped or replaced is no longer a section binder, and leaving it on the
  -- heading would make 'L4.Print.prettyLayout' re-introduce a binder the caller
  -- has just bound -- which is exactly what @l4 batch@ does, so the wrapper's
  -- definition would then collide with it.
  goSection (MkSection sann name aka mgiven decls) =
    let binders   = sectionGivenNames mgiven
        rewritten = [ (d, goDecl d) | d <- decls ]
        decls'    = [ d' | (_, Just (d', _)) <- rewritten ]
        named fate = [ rawName (getName r)
                     | (d@(Assume _ (MkAssume _ _ (MkAppForm _ r [] _) _ _)), Just (_, f)) <- rewritten
                     , f == fate
                     , isSectionBinderElaboration binders d
                     ]
        kept      = named StillBinder
        valued    = named ValuedBinder
    in MkSection sann name aka (withoutDefaults valued (filterGivenSigTo (kept <> valued) mgiven)) decls'
  -- the declaration that results, and what became of the ASSUME
  goDecl = \case
    decl@(Assume _ assume) -> case rewrite assume of
      KeepAssume          -> Just (decl, StillBinder)
      DropAssume          -> Nothing
      ReplaceAssume decl' -> Just (decl', NotABinder)
      BindAssume decl'    -> Just (decl', ValuedBinder)
    Section sann sub -> Just (Section sann (goSection sub), NotABinder)
    other -> Just (other, NotABinder)
  -- A binder that was given a value no longer has a default: the section's
  -- @TYPICALLY@ is what discharge reports as presumed when the binder is read.
  withoutDefaults names = fmap (\(MkGivenSig gann otns) ->
    MkGivenSig gann
      [ if rawName (getName otn) `elem` names then dropDefault otn else otn | otn <- otns ])
  dropDefault (MkOptionallyTypedName tann r mty _) = MkOptionallyTypedName tann r mty Nothing

-- | What 'rewriteModuleAssumes' made of one declaration.
data Fate
  = NotABinder   -- ^ not an ASSUME, or one that is no longer a section @GIVEN@
  | StillBinder  -- ^ an ASSUME kept as it was
  | ValuedBinder -- ^ given a value ('BindAssume'), and its heading's default dropped
  deriving stock (Eq)

-- | Extract ASSUME declarations that are referenced by a DECIDE body, or by
-- anything it reaches ('assumesReadBy').
-- Returns ExportedParams for each ASSUME that the function depends on.
extractAssumedDependencies
  :: CallTable
  -> TypeDescMap
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> Set.Set Unique
  -> [ExportedParam]
extractAssumedDependencies calls typeDescMap assumes decide binders =
  map (assumeToParam typeDescMap binders) (assumesReadByTable calls assumes decide)

-- | Convert an ASSUME declaration to an ExportedParam
assumeToParam :: TypeDescMap -> Set.Set Unique -> Assume Resolved -> ExportedParam
assumeToParam typeDescMap binders assume@(MkAssume ann _ (MkAppForm _ name _ _) _ mTypically) =
  let
    mType = assumeType assume
    paramDesc = fmap getDesc (ann ^. annDesc)
    fallbackDesc = mType >>= getTypeDesc typeDescMap
  in
    ExportedParam
      { paramName = resolvedToText name
      , paramType = mType
      , paramDescription = paramDesc <|> fallbackDesc
      , paramRequired = not (isMaybeType mType)
      , paramDefault = mTypically
      , paramSource =
          if getUnique name `Set.member` binders then SectionGivenInput else AssumeInput
      }

-- | Decide whether an input is required from its type with synonyms expanded
-- from these declarations. 'getExportedFunctions' has the module's own; a
-- caller that has the imported modules' too, as jl4-service does, applies it
-- again with all of them, so that an input and a record field typed with the
-- same imported synonym are decided alike.
expandRequired :: Map.Map Text (Declare Resolved) -> ExportedParam -> ExportedParam
expandRequired declares p = case p.paramType of
  Just ty -> p { paramRequired = not (isMaybeType (Just (expandSynonyms declares ty))) }
  Nothing -> p

-- | Check if a type annotation is MAYBE (i.e., the parameter is optional).
isMaybeType :: Maybe (Type' Resolved) -> Bool
isMaybeType (Just (TyApp _ name [_inner])) = getUnique name == maybeUnique
isMaybeType _ = False

-- | Extract (name, type) pairs for ASSUME declarations referenced by a DECIDE body.
-- Used by CodeGen to generate LET bindings for ASSUME values.
extractAssumeParamTypes
  :: Module Resolved
  -> Decide Resolved
  -> [(Text, Type' Resolved)]
extractAssumeParamTypes mod' decide =
  [ (resolvedToText r, ty) | (r, ty) <- extractAssumeParamResolveds mod' decide ]

-- | Like 'extractAssumeParamTypes' but also returns the default a request may
-- leave the input out for (a section @GIVEN@'s @TYPICALLY@; a written
-- ASSUME's is not honoured yet, see 'honouredDefault'), and the ASSUME's own
-- @\@desc@ text (if any). Used by the function schema to expose defaults and
-- descriptions to API consumers.
extractAssumeParamsWithDefaults
  :: Module Resolved
  -> Decide Resolved
  -> [(Text, Type' Resolved, Maybe (Expr Resolved), Maybe Text)]
extractAssumeParamsWithDefaults mod' decide =
  mapMaybe assumeInfo (assumesReadBy mod' (assumesFromModule mod') decide)
 where
  binders = sectionBinderUniques mod'
  assumeInfo :: Assume Resolved -> Maybe (Text, Type' Resolved, Maybe (Expr Resolved), Maybe Text)
  assumeInfo (MkAssume ann _ (MkAppForm _ name _ _) (Just ty) mTypically) =
    let honoured = if getUnique name `Set.member` binders then mTypically else Nothing
    in Just (resolvedToText name, ty, honoured, getDesc <$> ann ^. annDesc)
  assumeInfo _ = Nothing

-- | Like 'extractAssumeParamTypes' but returns the 'Resolved' name instead of
-- its textual form. Consumers that need to bind the ASSUME in a local scope
-- (e.g. MLIR lowering) need the Resolved so subsequent in-scope references
-- resolve to the local binding.
extractAssumeParamResolveds
  :: Module Resolved
  -> Decide Resolved
  -> [(Resolved, Type' Resolved)]
extractAssumeParamResolveds mod' decide =
  mapMaybe assumeToResolvedInfo (assumesReadBy mod' (assumesFromModule mod') decide)
 where
  assumeToResolvedInfo :: Assume Resolved -> Maybe (Resolved, Type' Resolved)
  assumeToResolvedInfo assume@(MkAssume _ _ (MkAppForm _ name _ _) _ _) =
    (,) name <$> assumeType assume

-- | Check if a type contains any unresolved inference variables.
-- Types with inference variables cannot be used for implicit ASSUMEs
-- because their concrete type is not yet known.
hasTypeInferenceVars :: Type' Resolved -> Bool
hasTypeInferenceVars = \case
  Type   _ -> False
  TyApp  _ _n ns -> any hasTypeInferenceVars ns
  Fun    _ opts ty -> any hasNamedTypeInferenceVars opts || hasTypeInferenceVars ty
  Forall _ _ ty -> hasTypeInferenceVars ty
  InfVar {} -> True
 where
  hasNamedTypeInferenceVars :: OptionallyNamedType Resolved -> Bool
  hasNamedTypeInferenceVars (MkOptionallyNamedType _ _ ty) = hasTypeInferenceVars ty

-- | Extract implicit ASSUME parameters from type check errors.
-- When a variable is used without declaration, the type checker records an
-- OutOfScopeError with the inferred type. If the type is fully resolved
-- (no inference variables), we can treat this as an implicit ASSUME.
--
-- This enables programs to omit explicit ASSUME declarations when the type
-- can be inferred from usage context.
--
-- Example: `temperature + 0` forces `temperature :: NUMBER`
-- The OutOfScopeError for `temperature` will have type NUMBER, which we
-- can extract as an implicit ASSUME.
--
-- Function-typed errors are dropped: they're produced by overload-resolution
-- branches exploring prelude names like `min`/`max` (the Check monad's
-- 'Alternative' runs both branches of `choose <|> ambiguousTerm` and
-- concatenates errors, so failing branches leak), and function values can't
-- be supplied as JSON inputs anyway, so admitting them as implicit assumes
-- would only pollute every export's parameter schema.
extractImplicitAssumeParams
  :: [CheckErrorWithContext]
  -> [(Text, Type' Resolved)]
extractImplicitAssumeParams errors =
  [ (nameToText name, ty)
  | MkCheckErrorWithContext{kind = OutOfScopeError name ty} <- errors
  , not (hasTypeInferenceVars ty)
  , not (isFunctionType ty)
  ]
  where
    isFunctionType Fun{} = True
    isFunctionType _ = False

-- | Where in an exported rule a type that cannot cross the boundary was found.
data ExportSite
  = -- | An input: a GIVEN.
    ExportInput Resolved
  | -- | An ASSUME that the body reads, which would be an input, and which is to
    -- be defined instead of assumed.
    ExportAssumedInput Resolved
  | -- | An ASSUME that the body reads, which would be an input, whose type is
    -- abstract ('hasAbstractType'): defining it needs another ASSUME, so it is not
    -- told to be defined.
    ExportAssumedAbstract Resolved
  | -- | An ASSUME that the body reads and that stands for a value of any type
    -- ('isPlaceholder'), as the prelude's TBD did before it was a REFUSE: it is
    -- told to be defined with a REFUSE.
    ExportAssumedPlaceholder Resolved
  | ExportResult
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

-- | A problem with an @\@export@, found by 'checkExports'. These are not type
-- errors: the file still type-checks, so its @#EVAL@s still run.
data ExportError
  = -- | The range of the @\@export@, the exported rule, where, and why that type
    -- has no JSON form (see "L4.Export.Shape").
    ExportUnsendable (Maybe SrcRange) Resolved ExportSite Unsendable
  | -- | A GIVEN of an exported rule with no written type: the range of the
    -- @\@export@, the rule, and the input.
    ExportUntypedGiven (Maybe SrcRange) Resolved Resolved
  | -- | An ASSUME that an imported module declares and an exported rule reaches,
    -- so that it cannot be given: the range of the @\@export@, the rule, the
    -- ASSUME, and the rules it is reached through, outermost first, and what
    -- kind of ASSUME it is. No rule: the exported rule itself reads it. (An
    -- ASSUME of the exported rule's own file is an input of the export, however
    -- many rules it is reached through: 'assumesReadBy'.)
    ExportAssumeReached (Maybe SrcRange) Resolved Resolved [Resolved] AssumeKind
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

-- | What an ASSUME that an exported rule reaches is, for the advice that goes
-- with the refusal. The advice is to pass it in as a GIVEN only when a GIVEN of
-- its type would be accepted ('AssumedValue'). It is to define it, with a
-- DECIDE or MEANS, when one would be refused and a value of its type can be
-- written:
--
-- * 'AssumedPlaceholder': it stands for a value of any type ('isPlaceholder'),
--   as the prelude's TBD did before it was a REFUSE. No input has every type,
--   so it is not passed in: the advice is to define it with a REFUSE. This is
--   looked at before anything else.
-- * 'AssumedAbstract': its type is abstract ('hasAbstractType'): it mentions,
--   anywhere, a type variable that its own signature quantifies
--   (@GIVEN a IS A TYPE@ above @ASSUME xs IS A LIST OF a@) or a type that is
--   itself assumed (@ASSUME Colour IS A TYPE@ above @ASSUME c IS A Colour@),
--   whichever reason the type has first. No value of such a type can be written,
--   so defining the ASSUME needs another ASSUME: the advice is to give it a type
--   that can be sent, and then to pass it in. This is looked at next.
-- * 'AssumedFunction': the ASSUME is a function. It takes inputs of its own
--   ('assumeTakesInputs'), or its type has a function in it, behind a synonym or
--   inside a @MAYBE OF@ too: the written type ('assumeType'), or for an ASSUME
--   written with none the one that the checker inferred ('inferredAssumeType').
--   An input of function type is refused ('UFunction'), and 'assumesFromModule'
--   leaves out an ASSUME that 'isFunctionAssume' says is one, by what is written.
-- * 'AssumedUnsendable': it is neither, and 'jsonShape' refuses its type for a
--   reason that is not an unresolved type and, for an inferred type, not that
--   the checker could not work it out: a record with a function in a field, an
--   EVENT, a DEONTIC, a built-in type that has no shape yet. The advice gives
--   the reason in the words of the refusal of an input ('unsendableWhat').
--
-- An ASSUME written with neither a type after @IS A@ nor a @GIVETH@ is advised by
-- the type that the checker inferred for it, when that is worked out, in the same
-- order. When it is not (a name that is only compared with itself), or when it is
-- a type that a GIVEN would accept, it is 'AssumedValue', unless it takes inputs.
data AssumeKind
  = AssumedValue
  | AssumedFunction
  | -- | Not a function, but a GIVEN of its type is refused: why.
    AssumedUnsendable Unsendable
  | -- | Its type is abstract: why.
    AssumedAbstract Unsendable
  | -- | It stands for a value of any type.
    AssumedPlaceholder
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

exportErrorRange :: ExportError -> Maybe SrcRange
exportErrorRange = \case
  ExportUnsendable r _ _ _ -> r
  ExportUntypedGiven r _ _ -> r
  ExportAssumeReached r _ _ _ _ -> r

-- | The exported rule the error is about.
exportErrorFunction :: ExportError -> Resolved
exportErrorFunction = \case
  ExportUnsendable _ f _ _ -> f
  ExportUntypedGiven _ f _ -> f
  ExportAssumeReached _ f _ _ _ -> f

-- | Every finding of the export check is a warning. A refused @\@export@
-- ('isRefusal') is left out of a deployment; the file still checks, runs and
-- deploys its other rules.
exportErrorSeverity :: ExportError -> Severity
exportErrorSeverity _ = SWarn

-- | Does this finding keep its rule from being deployed? A GIVEN with no written
-- type does not: the rule is deployed, and its schema says less.
isRefusal :: ExportError -> Bool
isRefusal = \case
  ExportUnsendable{} -> True
  ExportUntypedGiven{} -> False
  ExportAssumeReached{} -> True

-- | The stable code of the diagnostic (see @jl4-lsp/DIAGNOSTIC-CODES.md@). A
-- type that has an EVENT or a function inside a record has the code of the
-- EVENT or the function.
exportErrorCode :: ExportError -> Text
exportErrorCode = \case
  ExportUnsendable _ _ site why -> unsendableCode site why
  ExportUntypedGiven{} -> "lint/export-untyped-given"
  ExportAssumeReached{} -> "check/export-assume-reached"
 where
  unsendableCode site = \case
    UInField _ _ why -> unsendableCode site why
    UInConstructor _ _ _ why -> unsendableCode site why
    UInArgument _ why -> unsendableCode site why
    UInBuiltin _ why -> unsendableCode site why
    UNotWorkedOut -> "check/export-unsupported-type"
    UUnresolved _ -> "check/export-unsupported-type"
    UEvent -> "check/export-event-type"
    UFunction -> case site of
      ExportInput _ -> "check/export-function-input"
      ExportAssumedInput _ -> "check/export-function-input"
      ExportAssumedAbstract _ -> "check/export-function-input"
      ExportAssumedPlaceholder _ -> "check/export-function-input"
      ExportResult -> "check/export-function-result"
    UDeontic -> "check/export-deontic-type"
    UPolymorphic _ -> "check/export-unsupported-type"
    UTypeAsInput -> "check/export-unsupported-type"
    UUnknownType _ -> "check/export-unsupported-type"

-- | Is it that the checker could not work the type out, whatever the path to it?
isNotWorkedOut :: Unsendable -> Bool
isNotWorkedOut = \case
  UNotWorkedOut -> True
  UInField _ _ why -> isNotWorkedOut why
  UInConstructor _ _ _ why -> isNotWorkedOut why
  UInArgument _ why -> isNotWorkedOut why
  UInBuiltin _ why -> isNotWorkedOut why
  _ -> False

-- | Is the type of an ASSUME abstract: does it mention, anywhere, a type variable
-- that the ASSUME's own signature quantifies (@GIVEN a IS A TYPE@ above
-- @ASSUME xs IS A LIST OF a@), or a type that the module or an import assumes
-- (@ASSUME Colour IS A TYPE@, @ASSUME T x IS A TYPE@)? An ASSUME whose whole
-- type is such a variable is a placeholder ('isPlaceholder'), which is looked
-- at first. No value of such a
-- type can be written, so an ASSUME that mentions one is not told to be defined,
-- which only moves the refusal on to the ASSUME that the definition needs,
-- whichever reason the type has first: a record with a function in one field and
-- a @Colour@ in another is abstract in either order. (A value of a type built
-- from an abstract one, @EMPTY@ for a @LIST OF a@, can be written; the advice to
-- give the ASSUME a type that can be sent still holds.)
--
-- The type is walked, by unique, through the arguments of each type, the
-- functions, and the declarations that it names (each read once, as
-- 'L4.Export.Shape.firstUnsendable' reads them). A declared type's own parameter
-- is a type variable of that declaration and is not one of those uniques.
hasAbstractType :: ShapeEnv -> Set.Set Unique -> Assume Resolved -> Type' Resolved -> Bool
hasAbstractType env assumedTypes (MkAssume _ (MkTypeSig _ (MkGivenSig _ given) _) _ _ _) = go Set.empty
 where
  abstract = assumedTypes <> Set.fromList [getUnique n | MkOptionallyTypedName _ n (Just Type{}) _ <- given]
  go seen = \case
    TyApp _ name args
      | u `Set.member` abstract -> True
      | any (go seen) args -> True
      | u `Set.member` seen -> False
      | Just (MkDeclare _ _ _ body) <- Map.lookup u env.declared -> inBody (Set.insert u seen) body
      | otherwise -> False
      where u = getUnique name
    Fun _ args res -> any (\(MkOptionallyNamedType _ _ t) -> go seen t) args || go seen res
    Forall _ _ t -> go seen t
    _ -> False
  inBody seen = \case
    SynonymDecl _ t -> go seen t
    EnumDecl _ constructors -> or [go seen t | MkConDecl _ _ fields <- constructors, MkTypedName _ _ t _ _ <- fields]
    RecordDecl _ _ fields -> or [go seen t | MkTypedName _ _ t _ _ <- fields]
    -- a bodiless @DECLARE T@ has no value that can be written, as an assumed
    -- type has none
    OpaqueDecl _ -> True

-- | Does an ASSUME stand for a value of any type: is its whole type a type
-- variable that it quantifies itself, and does it take no inputs? So it was
-- with the prelude's TBD before it was a REFUSE (@GIVEN a IS A TYPE@,
-- @GIVETH AN a@, @ASSUME TBD@), and so it is with @ASSUME x IS FOR ALL a AN a@.
-- No input has every type, so such an ASSUME is a placeholder for what is not
-- written yet, and not an input: it is told to be defined with a REFUSE, which
-- lets the rule deploy and answer wherever it does not reach it.
isPlaceholder :: Assume Resolved -> Bool
isPlaceholder assume@(MkAssume _ (MkTypeSig _ (MkGivenSig _ given) _) _ _ _) =
  not (assumeTakesInputs assume) && case assumeType assume of
    Just (TyApp _ v []) -> getUnique v `elem` [getUnique n | MkOptionallyTypedName _ n (Just Type{}) _ <- given]
    Just (Forall _ vs (TyApp _ v [])) -> getUnique v `elem` map getUnique vs
    _ -> False

prettyExportError :: ExportError -> [Text]
prettyExportError = \case
  ExportUnsendable _ fn site why ->
    [ quoted fn <> " cannot be deployed, because its " <> siteText site <> " is " <> unsendableWhat why <> "."
    , case site of
        -- The hint for a GIVEN says what to pass in. An ASSUME is not passed
        -- in, and what is wrong with it is what it is: it is to be defined,
        -- and the rule deploys whenever its result is not refused itself. An
        -- abstract type ('hasAbstractType') has no value to write: what is to
        -- be done is to use a type that can be sent, whichever reason came
        -- first, which is the hint for a type that is not known.
        ExportAssumedInput n -> "Define " <> quoted n <> " with a DECIDE or MEANS instead of assuming it."
        ExportAssumedAbstract _ -> unsendableHint (UUnknownType "")
        ExportAssumedPlaceholder n -> placeholderAdvice n
        _ -> unsendableHint why
    ]
  ExportUntypedGiven _ fn input ->
    [ quoted fn <> " is published with @export, but its input " <> quoted input <> " has no written type."
    , "Write one in the GIVEN, so that the schema says what to send."
    ]
  ExportAssumeReached _ fn assume via kind ->
    [ quoted fn <> " cannot be deployed, because "
        <> (case via of
              [] -> "it reads the ASSUME " <> quoted assume <> ", which an imported module declares."
              _ -> "it reaches the ASSUME " <> quoted assume <> " through " <> Text.intercalate ", then " (map quoted via) <> ".")
    , case kind of
        AssumedValue ->
          assumeSupply <> ". Pass " <> quoted assume <> " in as a GIVEN."
        AssumedFunction ->
          assumeSupply <> "; it does not take a function as an input. Define "
            <> quoted assume <> " with a DECIDE or MEANS instead of assuming it."
        AssumedUnsendable why ->
          assumeSupply <> "; it cannot take " <> quoted assume
            <> " as an input, because it is " <> unsendableWhat why <> ". Define "
            <> quoted assume <> " with a DECIDE or MEANS instead of assuming it."
        AssumedAbstract why ->
          assumeSupply <> "; it cannot take " <> quoted assume
            <> " as an input, because it is " <> unsendableWhat why <> ". Give "
            <> quoted assume <> " a type that can be sent, and pass it in as a GIVEN."
        AssumedPlaceholder ->
          assumeSupply <> "; " <> placeholderAdvice assume
    ]
 where
  quoted r = "`" <> resolvedToText r <> "`"
  placeholderAdvice n =
    quoted n <> " stands for a value of any type, so it is a placeholder and not an input. Define "
      <> quoted n <> " with REFUSE instead of assuming it."
  -- What the first clause of the advice says, and it is true of each way that
  -- an ASSUME is reached: only through another rule; by the body and through
  -- another rule; and by the body, from an imported file. A request gives the
  -- inputs to the body of the exported rule, which reads only the ASSUMEs of
  -- its own file.
  assumeSupply = "An @export supplies an ASSUME only from its own file, and only where its own body reads it"
  siteText = \case
    ExportInput n -> "input " <> quoted n
    ExportAssumedInput n -> "input " <> quoted n
    ExportAssumedAbstract n -> "input " <> quoted n
    ExportAssumedPlaceholder n -> "input " <> quoted n
    ExportResult -> "result"

-- | Is this the type of a contract rule's result: a DEONTIC itself (or
-- PROVISION, which is the same type)? The export check refuses such a rule, as
-- jl4-service cannot run a contract yet, so no deployed function has one.
isContractResult :: Type' Resolved -> Bool
isContractResult = \case
  TyApp _ name [_, _] -> getUnique name == contractUnique
  _ -> False

-- | Check every @\@export@ of a module against what can cross the boundary:
-- each of its inputs (a GIVEN, or an ASSUME of the module that the rule reads,
-- itself or through the definitions it calls: 'assumesReadBy') and its result
-- must have a JSON form ('jsonShape'). A function, an EVENT, a
-- DEONTIC (a contract rule), a type variable and a type with no shape yet do
-- not, so an @\@export@ of a rule with one is refused, with a warning at the
-- @\@export@, and is not deployed. A GIVEN with no written type is a warning
-- that refuses nothing. An ASSUME with no written type that an export reads is
-- refused by the type checker, not here ('validateExportUntypedAssumes').
--
-- An exported rule takes the ASSUMEs of its own module that it reads, itself or
-- through the rules of the module that it calls ('assumesReadBy'). An ASSUME
-- that an imported module declares, and that the rule reads itself or reaches
-- through a rule of an imported module, is refused ('ExportAssumeReached'): the
-- read-set does not cross an @IMPORT@ (R-X3 of @IMPLICIT-PROPS-DESIGN.md@). A
-- section @GIVEN@ of an imported module is left to the type checker, which
-- refuses it as an error ('validateExportImplicitImports'). The
-- service binds the ASSUMEs that the exported body references as local
-- declarations around the inlined body of the exported rule
-- ('Backend.Jl4.evaluateDirectAST' in @jl4-service@), and a rule of an imported
-- module is evaluated in its own defining environment, so its read of one is not
-- bound and the call fails with an assumed term. The modules given are the ones
-- the module imports, transitively.
--
-- This is its own pass, not a part of type checking: the errors of a type check
-- stop the file from evaluating, and a refused @\@export@ is no reason to stop
-- evaluating the contract rules in the same file. The result of a definition
-- with no GIVETH comes from the entity info of the 'ShapeEnv', which must have
-- the final substitution applied.
checkExports :: ShapeEnv -> [Module Resolved] -> Module Resolved -> [ExportError]
checkExports env imported mod' =
  concatMap (checkOneExport env calls assumes rules allAssumes reachable synonyms) (collectExportedDecides mod')
 where
  assumes = allAssumesFromModule mod'
  importedAssumes = Map.unions (map allAssumesFromModule imported)
  allAssumes = importedAssumes <> assumes
  -- The ASSUMEs that 'ExportAssumeReached' is raised for: those of the imported
  -- modules, except a section @GIVEN@'s elaboration there. An export that
  -- reaches one of those through a rule of the import is refused, as an error, by
  -- 'validateExportImplicitImports' in the type checker, so it is not said again
  -- here. Those of the module itself are inputs of the export, whoever reads
  -- them, and are not looked for.
  reachable = importedAssumes `Map.withoutKeys` Set.unions (map sectionBinderUniques imported)
  synonyms = Map.unions (map collectTypeSynonyms (mod' : imported))
  -- Each rule keeps what its body calls, found the first time any export
  -- reaches the rule and shared by every export after that: the rules of the
  -- imported modules are only found when an export reaches them.
  rules = Map.fromList
    [ (getUnique name, MkCalledRule name (collectReferencedUniques body))
    | m <- mod' : imported
    , MkDecide _ _ (MkAppForm _ name _ _) body <- allDecidesFromModule m
    ]
  -- The same, for 'assumesReadFrom', which finds the ASSUMEs of the module that an
  -- export reads: what the rules of the module call, read once whichever of the
  -- two asks first.
  calls = LazyMap.map (\(MkCalledRule _ called) -> called) rules

-- | The exported rules that 'checkExports' does not refuse: the ones that are
-- deployed. Every tool that lists or deploys exports asks this.
withoutRefused :: [ExportError] -> [ExportedFunction] -> [ExportedFunction]
withoutRefused errs = filter \ef ->
  let MkDecide _ _ (MkAppForm _ name _ _) _ = ef.exportDecide
  in getUnique name `Set.notMember` refused
 where
  refused = Set.fromList [getUnique (exportErrorFunction e) | e <- errs, isRefusal e]

-- | Why 'checkExports' refuses this exported rule, if it does.
refusalsOf :: [ExportError] -> ExportedFunction -> [ExportError]
refusalsOf errs ef =
  [ e
  | e <- errs
  , isRefusal e
  , getUnique (exportErrorFunction e) == getUnique name
  ]
 where
  MkDecide _ _ (MkAppForm _ name _ _) _ = ef.exportDecide

-- | The checks on an @\@export@ that stay in the type checker, as errors: an
-- assumed rule with inputs of its own on its head ('ExportAssumeArityInput',
-- R-X4), and a GIVEN spelled the same as an ASSUME the export reads
-- ('ExportAssumeNameClash'). A function-typed or EVENT input or result, which
-- were refused here too, are refused since legalese/l4-ide#779 by
-- 'checkExports', a pass of its own.
validateExportInputs :: Module Resolved -> [CheckErrorWithContext]
validateExportInputs mod' =
  let synonyms = collectTypeSynonyms mod'
      assumes  = allAssumesFromModule mod'
      calls    = callTableFromModule mod'
  in concatMap (checkOneExportInputs calls synonyms assumes) (collectExportedDecides mod')

-- | Refuse an @\@export@ whose read-set crosses an @IMPORT@.
--
-- @importedReaders@ is 'L4.TypeCheck.Types.CheckEnv.importedImplicitReaders':
-- the definitions in imported modules that take section binders as parameters
-- once their own module is discharged. If an export reaches one, three things
-- are true at once and none of them is visible to the writer:
--
-- * the export's JSON schema does not list the imported binder, because the
--   schema is built from the read-set of THIS module (@assumesReadBy@), and
--   'L4.Discharge' does not cross @IMPORT@ — so
--   @l4 batch --validate-only@ answers @{"errors":[],"status":"valid"}@ for a
--   row that provably cannot evaluate;
-- * a value supplied under that name is accepted into the row and silently
--   dropped, because nothing binds it; and
-- * @l4 batch@ could not deliver it even if the schema demanded it. The call
--   it generates names only the section @GIVEN@s that THIS module's read-set
--   ('L4.Discharge.readSets', which does not cross @IMPORT@) says the export
--   reads, so no @WITH@ it writes reaches a reader in the imported module.
--   (Until smucclaw/l4-ide#1000 it supplied a binder by rewriting the module's
--   own source, and 'L4.Print' re-emits the @IMPORT@ verbatim, so the imported
--   module was re-resolved from disk untouched.)
--
-- __Why this refusal comes BEFORE closing the collector over imports.__ Ruled
-- in @IMPLICIT-PROPS-DESIGN.md@ §11.19: closing the collector on its own turns
-- a false green into a demanded-then-silently-ignored parameter, which is worse
-- than the state it replaces. The closure is the ruled END state (R-X3); this
-- is the first move, and it can be deleted when the second lands.
--
-- Gated on @\@export@ deliberately. An ordinary cross-@IMPORT@ call of a reader
-- works — the evaluator binds the callee's own parameters and the imported
-- module's @TYPICALLY@ (or its \"assumed term\") applies, which is what
-- @ok\/section-given-import-call.l4@ pins. It is the export BOUNDARY, where a
-- row of JSON is checked against a schema, that has no way to represent the
-- input.
--
-- One error per export: the first imported reader it reaches. The rest of the
-- chain is reached through that one, and naming all of them would report a
-- single mistake three or four times.
validateExportImplicitImports
  :: Set.Set Unique -> EntityInfo -> Module Resolved -> [CheckErrorWithContext]
validateExportImplicitImports importedReaders entityInfo mod'
  | Set.null importedReaders = []
  | otherwise =
      [ MkCheckErrorWithContext
          { kind    = ImplicitCrossesImport fnName importedName
          , context = WhileCheckingDecide (getActual fnName) None
          }
      | MkDecide _ _ (MkAppForm _ fnName _ _) body <- collectExportedDecides mod'
      , u <- take 1 (Set.toList
                       (Set.intersection
                          (closureOverCalls calls (collectReferencedUniques body))
                          importedReaders))
      , Just (importedName, _) <- [Map.lookup u entityInfo]
      ]
 where
  calls = callTableFromModule mod'

-- | Refuse an @\@export@ that reads an @ASSUME@ with no type written, itself,
-- through a definition it calls, or through an @IMPORT@
-- (smucclaw\/l4-ide#1155). A request would have to supply it, and nothing says
-- what kind of value to send. The type the checker infers from the uses is not
-- published in its place: the author writes the type.
--
-- @imported@ is 'L4.TypeCheck.Types.CheckEnv.importedUntypedAssumeReaders'.
--
-- An @ASSUME@ of this file with inputs on its head is left out, because
-- 'validateExportInputs' already refuses it as a rule (R-X4), with a type or
-- without. That gate does not look across @IMPORT@, so an imported one is
-- reported here.
--
-- One error per export and assumed name, anchored on the exported rule as
-- 'mkExportArityErr' is.
validateExportUntypedAssumes
  :: UntypedAssumeReaders -> Module Resolved -> [CheckErrorWithContext]
validateExportUntypedAssumes imported mod'
  | Map.null ownValues && Map.null imported = []
  | otherwise =
      [ MkCheckErrorWithContext
          { kind    = ExportAssumeUntyped fnName assumed origin
          , context = WhileCheckingDecide (getActual fnName) None
          }
      | MkDecide _ _ (MkAppForm _ fnName _ _) body <- collectExportedDecides mod'
      , let reached = closureOverCalls calls (collectReferencedUniques body)
      , (origin, assumed) <-
          [ (AssumedInThisFile, n) | n <- Map.elems (Map.restrictKeys ownValues reached) ]
            <> [ (importedSite a, a.name)
               | a <- Map.elems (Map.unions (Map.elems (Map.restrictKeys imported reached)))
               ]
      ]
 where
  calls = callTableFromModule mod'
  importedSite a
    | a.takesInputs = AssumedRuleInImportedFile
    | otherwise     = AssumedInImportedFile
  ownValues =
    Map.fromList
      [ (u, getActual name)
      | (u, MkAssume _ _ (MkAppForm _ name [] _) _ _) <- Map.toList (untypedAssumesFromModule mod')
      ]

-- | The @ASSUME@s of a module with no type written, neither @IS A@ on them nor
-- a @GIVETH@ above them, keyed by 'Unique'. A section @GIVEN@ is not one,
-- although it is elaborated to an @ASSUME@: @l4 batch@ supplies one by name
-- whether or not it has a type.
untypedAssumesFromModule :: Module Resolved -> Map.Map Unique (Assume Resolved)
untypedAssumesFromModule mod' =
  Map.filter untyped (allAssumesFromModule mod') `Map.withoutKeys` sectionBinderUniques mod'
 where
  untyped (MkAssume _ sig _ mty _) = isNothing (mty <|> extractReturnType sig)

-- | Each name that reads an @ASSUME@ with no type: such an @ASSUME@ itself, and
-- every definition that reaches one, through this module's definitions or an
-- imported one. @imported@ is the same table for everything this module
-- imports, and is part of the answer, so that a chain of imports carries it all
-- the way out.
--
-- A worklist from the assumed names back through their callers, so that its
-- cost does not grow with the square of the module, and nothing at all is
-- walked when there is no such @ASSUME@.
untypedAssumeReaders :: UntypedAssumeReaders -> Module Resolved -> UntypedAssumeReaders
untypedAssumeReaders imported mod' = spread seeds (Map.keys seeds)
 where
  own =
    Map.fromList
      [ (u, Map.singleton u (MkUntypedAssume (getActual name) (not (null args))))
      | (u, MkAssume _ _ (MkAppForm _ name args _) _ _) <- Map.toList (untypedAssumesFromModule mod')
      ]
  seeds = Map.union own imported
  -- For each name, the definitions of this module whose bodies name it.
  callers =
    Map.fromListWith (<>)
      [ (u, [caller])
      | (caller, body) <- Map.toList (decideBodiesFromModule mod')
      , u <- Set.toList (collectReferencedUniques body)
      ]
  spread known [] = known
  spread known (u : queue) =
    let found = Map.findWithDefault Map.empty u known
        (known', queue') =
          List.foldl' (pass found) (known, queue) (Map.findWithDefault [] u callers)
    in spread known' queue'
  pass found (known, queue) caller =
    let before = Map.findWithDefault Map.empty caller known
        after = Map.union before found
    in if Map.size after == Map.size before
         then (known, queue)
         else (Map.insert caller after known, caller : queue)

-- | Collect every DECIDE whose description carries the @export flag.
collectExportedDecides :: Module Resolved -> [Decide Resolved]
collectExportedDecides (MkModule _ _ section) = goSection section
 where
  goSection (MkSection _ _ _ _ decls) = decls >>= goDecl
  goDecl = \case
    Decide _ d | isExportedDecide d -> [d]
    Section _ sub -> goSection sub
    _ -> []

-- | Is this definition published with @\@export@ (or @\@export default@,
-- or a @\@desc@ that starts @export@ or @default@)? Polymorphic in the pass
-- so the type checker can consult it before resolution.
isExportedDecide :: Decide n -> Bool
isExportedDecide decide =
  case getAnno decide ^. annDesc of
    Just desc -> (parseDescText (getDesc desc)).flags.isExport
    Nothing   -> False

-- | Was this definition marked @\@nonexhaustive@ by its author? See 'DescFlags'.
-- Polymorphic in the pass so the type checker can consult it before
-- resolution.
isNonexhaustiveDecide :: Decide n -> Bool
isNonexhaustiveDecide decide =
  case getAnno decide ^. annDesc of
    Just desc -> (parseDescText (getDesc desc)).flags.isNonexhaustive
    Nothing   -> False

-- | Whether the definition carries @\@nonassertable@ (its own annotation,
-- never read from a @\@desc@): a request may not assert this node
-- (specs/todo/presumption-assertion/CONTRACT.md §6).
isNonassertableDecide :: Decide n -> Bool
isNonassertableDecide decide = isJust (getAnno decide ^. annNonassertable)

-- | Like 'assumesFromModule' but WITHOUT the function-type filter, so that
-- 'checkExports' and 'validateExportInputs' see every ASSUME.
allAssumesFromModule :: Module Resolved -> Map.Map Unique (Assume Resolved)
allAssumesFromModule (MkModule _ _ section) =
  Map.fromList (collectSection section)
 where
  collectSection (MkSection _ _ _ _ decls) = decls >>= collectDecl
  collectDecl = \case
    Assume _ assume@(MkAssume _ _ (MkAppForm _ name _ _) _ _) ->
      [(getUnique name, assume)]
    Section _ sub -> collectSection sub
    _ -> []

-- | Every DECIDE of a module, in sections too.
allDecidesFromModule :: Module Resolved -> [Decide Resolved]
allDecidesFromModule (MkModule _ _ section) = collectSection section
 where
  collectSection (MkSection _ _ _ _ decls) = decls >>= collectDecl
  collectDecl = \case
    Decide _ d -> [d]
    Section _ sub -> collectSection sub
    _ -> []

-- | A rule that an @export may call: its name, and the names that its body
-- calls ('collectReferencedUniques'). The second is not worked out until it is
-- asked for.
data CalledRule = MkCalledRule Resolved (Set.Set Unique)

-- | The ASSUMEs that a rule reaches, each with the rules it reaches it
-- through, outermost first: none for an ASSUME its own body reads. Rules are
-- followed breadth first, so the path is a shortest one, and a rule is followed
-- once. An ASSUME that the body reads and a helper also reads is in the result
-- twice, once with each path.
--
-- It follows a call with named arguments and a computed field as well as a
-- plain call ('collectReferencedUniques').
--
-- The rules to follow come with what each calls, which every export that
-- reaches the rule shares ('checkExports'), so that a rule's body is read once
-- for the whole file, and not once for each export that reaches it. The body of
-- the exported rule itself is given as what it calls, which the caller has
-- found already.
--
-- With no ASSUME to find there is nothing to follow.
assumeReach
  :: Map.Map Unique CalledRule
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> Set.Set Unique
  -> [(Assume Resolved, [Resolved])]
assumeReach rules allAssumes (MkDecide _ _ (MkAppForm _ self _ _) _) bodyCalls
  | Map.null allAssumes = []
  | otherwise = go (Set.singleton (getUnique self)) Set.empty [([], bodyCalls)]
 where
  go _ _ [] = []
  go seen found ((path, calls) : queue) =
    hits ++ go seen' found' (queue ++ next)
   where
    refs = Set.toList calls
    reached =
      [ (u, a)
      | u <- refs
      , Just a <- [Map.lookup u allAssumes]
      ]
    hits = [(a, path) | (u, a) <- reached, (u, null path) `Set.notMember` found]
    found' = found <> Set.fromList [(u, null path) | (u, _) <- reached]
    helpers =
      [ (n, theirCalls)
      | u <- refs
      , u `Set.notMember` seen
      , Just (MkCalledRule n theirCalls) <- [Map.lookup u rules]
      ]
    seen' = seen <> Set.fromList [getUnique n | (n, _) <- helpers]
    next = [(path ++ [n], theirCalls) | (n, theirCalls) <- helpers]

checkOneExport
  :: ShapeEnv
  -> CallTable
  -> Map.Map Unique (Assume Resolved)
  -> Map.Map Unique CalledRule
  -> Map.Map Unique (Assume Resolved)
  -> Map.Map Unique (Assume Resolved)
  -> Map.Map Unique (Type' Resolved)
  -> Decide Resolved
  -> [ExportError]
checkOneExport env calls assumes rules allAssumes reachable synonyms decide@(MkDecide _ tySig@(MkTypeSig _ (MkGivenSig _ names) _) (MkAppForm _ fnName _ _) body) =
  concat
    [ case mty of
        Nothing -> [ExportUntypedGiven exportAt fnName paramName]
        Just ty -> unsendable (ExportInput paramName) ty
    | MkOptionallyTypedName _ paramName mty _ <- names
    ]
  ++ concat
    -- The ASSUMEs are the export's read-set ('assumesReadBy'), so one that a
    -- helper of this file reads is looked at too, and an assumed name's type is
    -- read from either spelling (@IS A …@ or a @GIVETH@), as the type checker's
    -- gate ('validateExportInputs') reads it. An assumed name with inputs on its
    -- head is a rule, which that gate refuses as an error (R-X4), so it is not
    -- looked at again here; one with no type written is refused by the type
    -- checker too ('validateExportUntypedAssumes'), so it is not looked at here.
    [ unsendableAssumed assume paramName ty
    | assume@(MkAssume _ _ (MkAppForm _ paramName args _) _ _) <- assumesReadFrom calls assumes bodyCalls
    , null args
    , Just ty <- [assumeType assume]
    ]
  ++ concat
    [ unsendable ExportResult ty
    | Just ty <- [extractReturnType tySig <|> inferredReturnType env.entities fnName]
    ]
  ++ [ ExportAssumeReached exportAt fnName assumeName via kind
     | (assume@(MkAssume _ _ (MkAppForm _ assumeName _ _) _ _), via) <- assumeReach rules reachable decide bodyCalls
     , let kind = assumeKind assume
     ]
 where
  exportAt = getAnno decide ^. annDesc >>= rangeOf
  -- What the body names, read once for both of the questions that ask it.
  bodyCalls = collectReferencedUniques body
  -- What advice goes with an ASSUME that the rule reaches: "pass it in as a
  -- GIVEN" only when a GIVEN of its type would be accepted, as 'unsendable'
  -- asks it of one.
  assumeKind assume
    | isPlaceholder assume = AssumedPlaceholder
    | Just ty <- adviceType, Left why <- jsonShape envOfRule ty, not (isUnresolved why)
    , hasAbstractType envOfRule assumedTypes assume ty = AssumedAbstract why
    | assumeTakesInputs assume || maybe False (isFunctionTypeExpanded synonyms) adviceType = AssumedFunction
    | Just ty <- adviceType, Left why <- jsonShape envOfRule ty, not (isUnresolved why), not (isNotWorkedOut why) =
        AssumedUnsendable why
    | otherwise = AssumedValue
   where
    -- The written type, and for an ASSUME with none the one the checker inferred.
    -- The inferred one says nothing when the checker could not work it out, and
    -- a value that it infers is advised as a value is.
    adviceType = assumeType assume <|> inferredAssumeType env.entities assume
  unsendable site ty = case jsonShape envOfRule ty of
    Left why | not (isUnresolved why) -> [ExportUnsendable exportAt fnName site why]
    _ -> []
  -- The types that the module and its imports assume.
  assumedTypes = Set.fromList [getUnique n | MkAssume _ _ (MkAppForm _ n _ _) (Just Type{}) _ <- Map.elems allAssumes]
  -- An ASSUME that the body reads is to be defined, unless it is a placeholder
  -- ('isPlaceholder'), and then it is to be defined with a REFUSE, or its type is
  -- abstract ('hasAbstractType'), and then it is to be given a type that can be
  -- sent.
  unsendableAssumed assume paramName ty = case jsonShape envOfRule ty of
    Left why | not (isUnresolved why) ->
      [ExportUnsendable exportAt fnName (assumedSite assume paramName ty) why]
    _ -> []
  assumedSite assume paramName ty
    | isPlaceholder assume = ExportAssumedPlaceholder paramName
    | hasAbstractType envOfRule assumedTypes assume ty = ExportAssumedAbstract paramName
    | otherwise = ExportAssumedInput paramName
  envOfRule = env{typeVariables = Set.fromList [getUnique n | MkOptionallyTypedName _ n (Just Type{}) _ <- names]}

checkOneExportInputs
  :: CallTable
  -> Map.Map Unique (Type' Resolved)
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> [CheckErrorWithContext]
checkOneExportInputs calls synonyms assumes decide@(MkDecide _ tySig (MkAppForm _ fnName _ _) _) =
  checkAssumeArityInputs synonyms readAssumes fnName
  ++ checkAssumeNameClash readAssumes fnName tySig
 where
  readAssumes = assumesReadByTable calls assumes decide

-- | The gate on an @\@export@ed rule's assumed inputs, keyed on the assumed
-- name's ARITY rather than on how its type happens to be spelled.
--
-- An assumed name of arity zero is a /value/ the request supplies. An assumed
-- name of arity one or more is a /rule/, and a JSON request has no way to send
-- one, so an export that reads it can never be invoked. L4 spells that same
-- rule two ways, and until R-X4 they were gated differently:
--
-- > ASSUME `is authorised` IS A FUNCTION FROM Person TO BOOLEAN   -- arrow form
-- >
-- > GIVEN p IS A Person                                           -- app form
-- > ASSUME `is authorised` p IS A BOOLEAN
--
-- The arrow form was refused because its declared type is a 'Fun'. The app
-- form's declared type is @BOOLEAN@ — the inputs are on the head, where the
-- type test could not see them — so it passed @l4 check@ and then failed every
-- @l4 batch@ row on a stuck assumed term, which is worse than the refusal it
-- dodged: the module looks deployable and is not. Both are refused.
--
-- Since legalese/l4-ide#779 the arrow form is refused by 'checkExports', with
-- every other input that has no JSON form: a warning at the @\@export@, and the
-- rule is not deployed. The app form is refused here, as an error, because
-- 'checkExports' reads only an input's type, so this branch refuses the two
-- spellings in two channels, with two codes; @specs\/todo\/IMPLICIT-PROPS-DESIGN.md@
-- §11.21 says what @main@ does and what the next sync decides.
--
-- Ruled R-X4, 2026-09-07 (@specs\/todo\/IMPLICIT-PROPS-DESIGN.md@ §11.20).
-- Teaching the export path to /accept/ an assumed predicate, as an enumerated
-- row of values, is backlogged as B in that ruling; until it lands, an
-- @\@export@ over an assumed predicate is refused rather than mis-served.
--
-- Note what this deliberately does NOT change: 'assumesFromModule', which
-- builds the published parameter list, leaves an app-form @ASSUME@ out
-- ('isFunctionAssume', as @main@ has it since 773b0fb883) instead of
-- publishing it as a (wrongly typed) field of a schema. Teaching the export
-- path to accept one is what backlog B rewrites, and a module that reaches it
-- now has to pass this gate first.
checkAssumeArityInputs
  :: Map.Map Unique (Type' Resolved)
  -> [Assume Resolved]
  -> Resolved
  -> [CheckErrorWithContext]
checkAssumeArityInputs synonyms readAssumes fnName =
  -- An assumed name's result type has TWO spellings and the gate must read
  -- both. @ASSUME f x IS A BOOLEAN@ puts it after @IS A@; @GIVETH A FUNCTION
  -- FROM NUMBER TO NUMBER@ above a bare @ASSUME f@ puts it in the signature and
  -- leaves the @IS A@ slot empty. Reading only the first missed the second
  -- entirely: @jl4/examples/ok/{signatures,tbd}.l4@ are written that way, they
  -- reach the runtime as assumed terms exactly like every other assumed rule,
  -- and an @\@export@ over one used to check clean. Found by an adversarial
  -- refuter on the first build of this gate; see §11.21's "found by review".
  --
  -- Inputs on the head: the app form is authoritative and the declared type
  -- is only the result, so this is the case the type test misses.
  [ mkExportArityErr fnName paramName (assumedArity synonyms args (mty <|> extractReturnType tySig))
  | MkAssume _ tySig (MkAppForm _ paramName args _) mty _mTypically <- readAssumes
  , not (null args)
  ]

-- | How many inputs an assumed name really takes: the arguments written on its
-- app form, plus the arrow spine of its result type.
--
-- Both sources are real and they compose — @ASSUME f x IS A FUNCTION FROM B TO
-- BOOLEAN@ is a rule of two inputs — and 'L4.Relational.Lower.assumeDef'
-- flattens them in this same order. The caller resolves the result type from
-- either spelling (@IS A …@ or a @GIVETH@) before handing it here. Only the
-- count is computed here. It is asked only of a name with inputs on its head;
-- a name whose inputs are all in its type (the arrow form, or a wrapped
-- function such as @MAYBE OF FUNCTION …@, which contributes nothing to the
-- spine) is refused by 'checkExports'.
assumedArity :: Map.Map Unique (Type' Resolved) -> [a] -> Maybe (Type' Resolved) -> Int
assumedArity synonyms args mty = length args + maybe 0 (spine Set.empty) mty
 where
  spine visited = \case
    Fun _ opts result -> length opts + spine visited result
    Forall _ _ inner  -> spine visited inner
    TyApp _ synName _
      | u <- getUnique synName
      , Just expanded <- Map.lookup u synonyms
      , not (Set.member u visited) -> spine (Set.insert u visited) expanded
    _ -> 0

-- | A GIVEN parameter and a read ASSUME that share a name would collapse
-- into one input field of the export's schema (the GIVEN shadows the
-- ASSUME inside the export's own body, but a helper it reaches still reads
-- the module-level ASSUME), so a request could never supply both. Report
-- it rather than let the schema silently merge them.
checkAssumeNameClash
  :: [Assume Resolved]
  -> Resolved
  -> TypeSig Resolved
  -> [CheckErrorWithContext]
checkAssumeNameClash readAssumes fnName (MkTypeSig _ (MkGivenSig _ names) _) =
  [ MkCheckErrorWithContext
      { kind    = ExportAssumeNameClash fnName paramName
      , context = WhileCheckingDecide (getActual fnName) None
      }
  | MkOptionallyTypedName _ paramName _ _ <- names
  , resolvedToText paramName `Set.member` assumeNames
  ]
 where
  assumeNames = Set.fromList
    [ resolvedToText name | MkAssume _ _ (MkAppForm _ name _ _) _ _ <- readAssumes ]

-- | Anchored on the @\@export@ed decision, not on the @ASSUME@: one assumed
-- rule may be read by several exports, and the edit the message asks for
-- (define it, take its subject as an input, or drop the @\@export@) is made at
-- each export in turn.
mkExportArityErr :: Resolved -> Resolved -> Int -> CheckErrorWithContext
mkExportArityErr fnName paramName arity =
  MkCheckErrorWithContext
    { kind    = ExportAssumeArityInput fnName paramName arity
    , context = WhileCheckingDecide (getActual fnName) None
    }
