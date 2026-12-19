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

  collectDecl tdm assumes' = \ case
    Decide _ dec -> maybeToList (buildExportedFunction mod' tdm assumes' dec)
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

buildExportedFunction
  :: Module Resolved
  -> TypeDescMap
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> Maybe ExportedFunction
buildExportedFunction mod' typeDescMap assumes decide@(MkDecide _ tySig appForm _) = do
  desc <- getAnno decide ^. annDesc
  let parsed = parseDescText (getDesc desc)
  guard (parsed.flags.isExport)
  let givenParams = extractParams typeDescMap tySig
      assumedParams = extractAssumedDependencies mod' typeDescMap assumes decide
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
-- This includes types that expand to functions via type synonyms.
assumesFromModule :: Module Resolved -> Map.Map Unique (Assume Resolved)
assumesFromModule mod'@(MkModule _ _ section) =
  Map.fromList (collectSection section)
 where
  synonyms = collectTypeSynonyms mod'

  collectSection (MkSection _ _ _ _ decls) =
    decls >>= collectDecl

  collectDecl = \case
    Assume _ assume@(MkAssume _ _ (MkAppForm _ name _ _) mType _mTypically) ->
      case mType of
        Just ty | isFunctionTypeExpanded synonyms ty -> []  -- Skip function-typed ASSUMEs
        _ -> [(getUnique name, assume)]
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

-- | Collect the 'Unique' of every identifier the expression references
-- /directly/ — as a plain variable (@App _ ref []@), a function applied to
-- positional arguments (@App _ ref [arg, ...]@) or to named arguments
-- ('AppNamed'), or the field head of a projection (a computed @MEANS@
-- record field desugars to a top-level selector DECIDE, which must be
-- walked like any other callee). WHERE-locals and lambdas are part of the
-- body expression, so their references are collected too.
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
  foldMapOf (cosmosOf (gplate @(Expr Resolved))) $ \case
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
  go Set.empty . Set.toList . collectReferencedUniques
 where
  go seen [] = seen
  go seen (u : us)
    | Set.member u seen = go seen us
    | otherwise =
        let next = maybe [] (Set.toList . collectReferencedUniques) (Map.lookup u defs)
        in go (Set.insert u seen) (next <> us)

-- | The ASSUMEs (drawn from a pre-filtered map such as 'assumesFromModule')
-- that a DECIDE reads — directly, or through any definition it reaches.
-- Returned in the map's key order (declaration order of the 'Unique's),
-- which is the order every consumer presents them in.
assumesReadBy
  :: Module Resolved
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> [Assume Resolved]
assumesReadBy mod' assumes (MkDecide _ _ _ body) =
  let referencedUniques = transitiveReferencedUniques mod' body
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
  :: Module Resolved
  -> TypeDescMap
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> Set.Set Unique
  -> [ExportedParam]
extractAssumedDependencies mod' typeDescMap assumes decide binders =
  map (assumeToParam typeDescMap binders) (assumesReadBy mod' assumes decide)

-- | Convert an ASSUME declaration to an ExportedParam
assumeToParam :: TypeDescMap -> Set.Set Unique -> Assume Resolved -> ExportedParam
assumeToParam typeDescMap binders (MkAssume ann _ (MkAppForm _ name _ _) mType mTypically) =
  let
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
  assumeToResolvedInfo (MkAssume _ _ (MkAppForm _ name _ _) (Just ty) _mTypically) =
    Just (name, ty)
  assumeToResolvedInfo _ = Nothing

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
  = -- | An input: a GIVEN, or an ASSUME the body reads.
    ExportInput Resolved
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
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

exportErrorRange :: ExportError -> Maybe SrcRange
exportErrorRange = \case
  ExportUnsendable r _ _ _ -> r
  ExportUntypedGiven r _ _ -> r

-- | The exported rule the error is about.
exportErrorFunction :: ExportError -> Resolved
exportErrorFunction = \case
  ExportUnsendable _ f _ _ -> f
  ExportUntypedGiven _ f _ -> f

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

-- | The stable code of the diagnostic (see @jl4-lsp/DIAGNOSTIC-CODES.md@). A
-- type that has an EVENT or a function inside a record has the code of the
-- EVENT or the function.
exportErrorCode :: ExportError -> Text
exportErrorCode = \case
  ExportUnsendable _ _ site why -> unsendableCode site why
  ExportUntypedGiven{} -> "lint/export-untyped-given"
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
      ExportResult -> "check/export-function-result"
    UDeontic -> "check/export-deontic-type"
    UPolymorphic _ -> "check/export-unsupported-type"
    UTypeAsInput -> "check/export-unsupported-type"
    UUnknownType _ -> "check/export-unsupported-type"

prettyExportError :: ExportError -> [Text]
prettyExportError = \case
  ExportUnsendable _ fn site why ->
    [ quoted fn <> " cannot be deployed, because its " <> siteText site <> " is " <> unsendableWhat why <> "."
    , unsendableHint why
    ]
  ExportUntypedGiven _ fn input ->
    [ quoted fn <> " is published with @export, but its input " <> quoted input <> " has no written type."
    , "Write one in the GIVEN, so that the schema says what to send."
    ]
 where
  quoted r = "`" <> resolvedToText r <> "`"
  siteText = \case
    ExportInput n -> "input " <> quoted n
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
-- that refuses nothing.
--
-- This is its own pass, not a part of type checking: the errors of a type check
-- stop the file from evaluating, and a refused @\@export@ is no reason to stop
-- evaluating the contract rules in the same file. The result of a definition
-- with no GIVETH comes from the entity info of the 'ShapeEnv', which must have
-- the final substitution applied.
checkExports :: ShapeEnv -> Module Resolved -> [ExportError]
checkExports env mod' =
  concatMap (checkOneExport env mod' assumes) (collectExportedDecides mod')
 where
  assumes = allAssumesFromModule mod'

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
  in concatMap (checkOneExportInputs mod' synonyms assumes) (collectExportedDecides mod')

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
                          (transitiveReferencedUniquesWith bodies body)
                          importedReaders))
      , Just (importedName, _) <- [Map.lookup u entityInfo]
      ]
 where
  bodies = decideBodiesFromModule mod'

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
      , let reached = transitiveReferencedUniquesWith bodies body
      , (origin, assumed) <-
          [ (AssumedInThisFile, n) | n <- Map.elems (Map.restrictKeys ownValues reached) ]
            <> [ (importedSite a, a.name)
               | a <- Map.elems (Map.unions (Map.elems (Map.restrictKeys imported reached)))
               ]
      ]
 where
  bodies = decideBodiesFromModule mod'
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

checkOneExport
  :: ShapeEnv
  -> Module Resolved
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> [ExportError]
checkOneExport env mod' assumes decide@(MkDecide _ tySig@(MkTypeSig _ (MkGivenSig _ names) _) (MkAppForm _ fnName _ _) _) =
  concat
    [ case mty of
        Nothing -> [ExportUntypedGiven exportAt fnName paramName]
        Just ty -> unsendable (ExportInput paramName) ty
    | MkOptionallyTypedName _ paramName mty _ <- names
    ]
  ++ concat
    [ unsendable (ExportInput paramName) ty
    -- The ASSUMEs are the export's read-set ('assumesReadBy'), so one that a
    -- helper reads is looked at too, and an assumed name's type is read from
    -- either spelling (@IS A …@ or a @GIVETH@), as the type checker's gate
    -- ('validateExportInputs') reads it. An assumed name with inputs on its
    -- head is a rule, which that gate refuses as an error (R-X4), so it is
    -- not looked at again here.
    | MkAssume _ aSig (MkAppForm _ paramName args _) mty _ <- assumesReadBy mod' assumes decide
    , null args
    , Just ty <- [mty <|> extractReturnType aSig]
    ]
  ++ concat
    [ unsendable ExportResult ty
    | Just ty <- [extractReturnType tySig <|> inferredReturnType env.entities fnName]
    ]
 where
  exportAt = getAnno decide ^. annDesc >>= rangeOf
  unsendable site ty = case jsonShape envOfRule ty of
    Left why | not (isUnresolved why) -> [ExportUnsendable exportAt fnName site why]
    _ -> []
  envOfRule = env{typeVariables = Set.fromList [getUnique n | MkOptionallyTypedName _ n (Just Type{}) _ <- names]}

checkOneExportInputs
  :: Module Resolved
  -> Map.Map Unique (Type' Resolved)
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> [CheckErrorWithContext]
checkOneExportInputs mod' synonyms assumes decide@(MkDecide _ tySig (MkAppForm _ fnName _ _) _) =
  checkAssumeArityInputs synonyms readAssumes fnName
  ++ checkAssumeNameClash readAssumes fnName tySig
 where
  readAssumes = assumesReadBy mod' assumes decide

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
-- builds the published parameter list, still filters on the declared type
-- alone, so an app-form @ASSUME@ still contributes a (wrongly typed) field to
-- a schema. That collector is exactly what backlog B rewrites, and a module
-- that reaches it now has to pass this gate first.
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
