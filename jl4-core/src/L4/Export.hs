{-# LANGUAGE CPP #-}
module L4.Export (
  ExportedFunction (..),
  ExportedParam (..),
  DescFlags (..),
  ParsedDesc (..),
  TypeDescMap,
  parseDescText,
  getExportedFunctions,
  expandRequired,
  getDefaultFunction,
  enrichReturnTypes,
  buildTypeDescMap,
  assumesFromModule,
  extractAssumeParamTypes,
  extractAssumeParamResolveds,
  extractImplicitAssumeParams,
  hasTypeInferenceVars,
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
import L4.TypeSynonym (declaresFromModule, expandSynonyms)
import L4.TypeCheck.Environment (contractUnique, maybeUnique)
import L4.Export.Shape (ShapeEnv (..), Unsendable (..), isUnresolved, jsonShape, unsendableHint, unsendableWhat)
import L4.TypeCheck.Types (CheckErrorWithContext(..), CheckError(..), CheckEntity(..), EntityInfo, Severity (..))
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
  }
  deriving stock (Eq, Show, Generic)
#if defined(SERIALISE_ENABLED)
  deriving anyclass (Serialise)
#endif

data DescFlags = DescFlags
  { isDefault :: !Bool
  , isExport :: !Bool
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
  collectSection tdm assumes' (MkSection _ _ _ decls) =
    decls >>= collectDecl tdm assumes'

  collectDecl tdm assumes' = \ case
    Decide _ dec -> maybeToList (buildExportedFunction tdm assumes' dec)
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

-- | The type the type checker inferred for an ASSUME, from how the rest of the
-- file uses it. It is for an ASSUME that is written with no type
-- ('assumeType'), and it may be a type that the checker could not work out. It
-- chooses only which refusal such an ASSUME gets and what advice goes with it
-- ('assumeKind', and in 'checkOneExport' an ASSUME that the body reads): an
-- export that reads one is refused whatever was inferred, and what an export
-- publishes does not read it.
inferredAssumeType :: EntityInfo -> Assume Resolved -> Maybe (Type' Resolved)
inferredAssumeType entInfo (MkAssume _ _ (MkAppForm _ name _ _) _) =
  case Map.lookup (getUnique name) entInfo of
    Just (_, KnownTerm ty _) -> Just ty
    _ -> Nothing

buildExportedFunction
  :: TypeDescMap
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> Maybe ExportedFunction
buildExportedFunction typeDescMap assumes decide@(MkDecide _ tySig appForm _) = do
  desc <- getAnno decide ^. annDesc
  let parsed = parseDescText (getDesc desc)
  guard (parsed.flags.isExport)
  let givenParams = extractParams typeDescMap tySig
      assumedParams = extractAssumedDependencies typeDescMap assumes decide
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
  toParam (MkOptionallyTypedName ann resolved mType) =
    let paramDesc = fmap getDesc (ann ^. annDesc)
        fallbackDesc = mType >>= getTypeDesc typeDescMap
    in ExportedParam
      { paramName = resolvedToText resolved
      , paramType = mType
      , paramDescription = paramDesc <|> fallbackDesc
      , paramRequired = not (isMaybeType mType)
      }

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
  collectSection (MkSection _ _ _ decls) =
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

  collectSection (MkSection _ _ _ decls) =
    decls >>= collectDecl

  collectDecl = \case
    Assume _ assume@(MkAssume _ _ (MkAppForm _ name _ _) _)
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
  goSection (MkSection _ _ _ decls) =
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
assumeTakesInputs (MkAssume _ _ (MkAppForm _ _ args _) _) = not (null args)

-- | The type that an ASSUME is written with: the one after @IS A@, or, when
-- there is none, the one in the @GIVETH@ above it, as
-- @GIVETH A FUNCTION FROM NUMBER TO NUMBER@ above @ASSUME g@ has it. The type
-- checker reads the two as one type ('mergeResultTypeInto' in
-- "L4.TypeCheck"). 'Nothing' when it is written in neither.
assumeType :: Assume Resolved -> Maybe (Type' Resolved)
assumeType (MkAssume _ tySig _ mType) = mType <|> extractReturnType tySig

-- | Is an ASSUME a function, for what an @export may take? It takes inputs of
-- its own ('assumeTakesInputs'), or its type has a function in it, behind a
-- synonym or inside a @MAYBE OF@ too ('isFunctionTypeExpanded').
isFunctionAssume :: Map.Map Unique (Type' Resolved) -> Assume Resolved -> Bool
isFunctionAssume synonyms assume =
  assumeTakesInputs assume || maybe False (isFunctionTypeExpanded synonyms) (assumeType assume)

-- | Collect the 'Unique' of every identifier the expression references —
-- whether it appears as a plain variable (@App _ ref []@) or as a function
-- applied to arguments (@App _ ref [arg, ...]@). This is the single canonical
-- dependency collector for an expression body.
--
-- Upstream callers (e.g. 'extractAssumedDependencies') intersect this set
-- with a pre-filtered map (e.g. 'assumesFromModule' drops function-typed
-- ASSUMEs), so semantic specialization happens at the filter step rather
-- than in the collector itself.
collectReferencedUniques :: Expr Resolved -> Set.Set Unique
collectReferencedUniques =
  foldMapOf (cosmosOf (gplate @(Expr Resolved))) $ \case
    App _ (Ref _ uniq _) _ -> Set.singleton uniq
    _ -> Set.empty

-- | The rules and ASSUMEs that an expression reaches, for 'assumeReach'. It
-- sees every way that an expression can call a rule, which
-- 'collectReferencedUniques' does not: it also takes the name that a call with
-- named arguments is made to (@f WITH x IS 1@, 'AppNamed') and the field of a
-- record projection (@p's age@, 'Proj'), because desugaring turns a computed
-- field into a top-level rule that has the field's name.
--
-- It is a separate function because 'collectReferencedUniques' is also what
-- the service uses to choose the ASSUMEs that it publishes as inputs and binds
-- ('extractAssumeParamResolveds'), and that choice is not changed here.
--
-- It walks with 'cosmosExpr', which finds the same expressions in the same
-- order as @cosmosOf (gplate \@(Expr Resolved))@, and allocates less for it
-- here. Measured on 2026-12-11, before this function walked with 'cosmosExpr':
-- a temporary probe in @jl4-core-test@ (not kept) saw 0.50 MB for each call
-- with @cosmosOf@, for a rule whose body is one name and for one of four nodes
-- alike, and 19 KB on average with 'cosmosExpr' for each of 61 one-line rules;
-- and the check of one export over a chain of 60 rules (the example "pays
-- little for each rule that an export calls" of @ExportReachScaleSpec@, 61
-- calls) allocated 32,688,376 bytes with @cosmosOf@ and 2.0 MiB with
-- 'cosmosExpr'. The same walk in 'collectReferencedUniques', as
-- 'checkOneExport' calls it, costs at most about 21 KB a call, measured in
-- the check of 40 exports that each read an ASSUME against the same check with
-- none, so what a call costs depends on where it is made.
collectReachedUniques :: Expr Resolved -> Set.Set Unique
collectReachedUniques =
  foldMapOf cosmosExpr $ \case
    App _ (Ref _ uniq _) _ -> Set.singleton uniq
    AppNamed _ (Ref _ uniq _) _ _ -> Set.singleton uniq
    Proj _ _ (Ref _ uniq _) -> Set.singleton uniq
    _ -> Set.empty

-- | Extract ASSUME declarations that are referenced by a DECIDE body.
-- Returns ExportedParams for each ASSUME that the function depends on.
extractAssumedDependencies
  :: TypeDescMap
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> [ExportedParam]
extractAssumedDependencies typeDescMap assumes (MkDecide _ _ _ body) =
  let
    referencedUniques = collectReferencedUniques body
    matchingAssumes =
      [ assume
      | (uniq, assume) <- Map.toList assumes
      , Set.member uniq referencedUniques
      ]
  in
    map (assumeToParam typeDescMap) matchingAssumes

-- | Convert an ASSUME declaration to an ExportedParam
assumeToParam :: TypeDescMap -> Assume Resolved -> ExportedParam
assumeToParam typeDescMap assume@(MkAssume ann _ (MkAppForm _ name _ _) _) =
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

-- | Like 'extractAssumeParamTypes' but returns the 'Resolved' name instead of
-- its textual form. Consumers that need to bind the ASSUME in a local scope
-- (e.g. MLIR lowering) need the Resolved so subsequent in-scope references
-- resolve to the local binding.
extractAssumeParamResolveds
  :: Module Resolved
  -> Decide Resolved
  -> [(Resolved, Type' Resolved)]
extractAssumeParamResolveds mod' (MkDecide _ _ _ body) =
  let
    assumes = assumesFromModule mod'
    referencedUniques = collectReferencedUniques body
    matchingAssumes =
      [ assume
      | (uniq, assume) <- Map.toList assumes
      , Set.member uniq referencedUniques
      ]
  in
    mapMaybe assumeToResolvedInfo matchingAssumes
 where
  assumeToResolvedInfo :: Assume Resolved -> Maybe (Resolved, Type' Resolved)
  assumeToResolvedInfo assume@(MkAssume _ _ (MkAppForm _ name _ _) _) =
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
  | MkCheckErrorWithContext{kind = OutOfScopeError name ty _} <- errors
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
  | -- | An ASSUME that an exported rule reaches and cannot be given: the range
    -- of the @\@export@, the rule, the ASSUME, and the rules it is reached
    -- through, outermost first, and what kind of ASSUME it is. No rule: the
    -- exported rule itself reads an ASSUME that an imported module declares.
    ExportAssumeReached (Maybe SrcRange) Resolved Resolved [Resolved] AssumeKind
  | -- | An ASSUME of the module, written with no type (neither after @IS A@ nor
    -- in a @GIVETH@ above it), that the exported rule's own body reads: the
    -- range of the @\@export@, the rule, and the ASSUME. The service would
    -- publish it as a required input with no type and not bind what a request
    -- gives for it, so every read of it fails with an assumed term.
    ExportUntypedAssume (Maybe SrcRange) Resolved Resolved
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
  ExportUntypedAssume r _ _ -> r

-- | The exported rule the error is about.
exportErrorFunction :: ExportError -> Resolved
exportErrorFunction = \case
  ExportUnsendable _ f _ _ -> f
  ExportUntypedGiven _ f _ -> f
  ExportAssumeReached _ f _ _ _ -> f
  ExportUntypedAssume _ f _ -> f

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
  ExportUntypedAssume{} -> True

-- | The stable code of the diagnostic (see @jl4-lsp/DIAGNOSTIC-CODES.md@). A
-- type that has an EVENT or a function inside a record has the code of the
-- EVENT or the function.
exportErrorCode :: ExportError -> Text
exportErrorCode = \case
  ExportUnsendable _ _ site why -> unsendableCode site why
  ExportUntypedGiven{} -> "lint/export-untyped-given"
  ExportAssumeReached{} -> "check/export-assume-reached"
  ExportUntypedAssume{} -> "check/export-assume-untyped-input"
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
hasAbstractType env assumedTypes (MkAssume _ (MkTypeSig _ (MkGivenSig _ given) _) _ _) = go Set.empty
 where
  abstract = assumedTypes <> Set.fromList [getUnique n | MkOptionallyTypedName _ n (Just Type{}) <- given]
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
    EnumDecl _ constructors -> or [go seen t | MkConDecl _ _ fields <- constructors, MkTypedName _ _ t _ <- fields]
    RecordDecl _ _ fields -> or [go seen t | MkTypedName _ _ t _ <- fields]

-- | Does an ASSUME stand for a value of any type: is its whole type a type
-- variable that it quantifies itself, and does it take no inputs? So it was
-- with the prelude's TBD before it was a REFUSE (@GIVEN a IS A TYPE@,
-- @GIVETH AN a@, @ASSUME TBD@), and so it is with @ASSUME x IS FOR ALL a AN a@.
-- No input has every type, so such an ASSUME is a placeholder for what is not
-- written yet, and not an input: it is told to be defined with a REFUSE, which
-- lets the rule deploy and answer wherever it does not reach it.
isPlaceholder :: Assume Resolved -> Bool
isPlaceholder assume@(MkAssume _ (MkTypeSig _ (MkGivenSig _ given) _) _ _) =
  not (assumeTakesInputs assume) && case assumeType assume of
    Just (TyApp _ v []) -> getUnique v `elem` [getUnique n | MkOptionallyTypedName _ n (Just Type{}) <- given]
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
  ExportUntypedAssume _ fn assume ->
    [ quoted fn <> " cannot be deployed, because it reads the ASSUME " <> quoted assume <> ", which has no written type."
    , "A request has to supply it, and nothing says what kind of value to send. Write its type after IS A: ASSUME "
        <> quoted assume <> " IS A <type>."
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
-- each of its inputs (a GIVEN, or an ASSUME of the module that the body reads)
-- and its result must have a JSON form ('jsonShape'). A function, an EVENT, a
-- DEONTIC (a contract rule), a type variable and a type with no shape yet do
-- not, so an @\@export@ of a rule with one is refused, with a warning at the
-- @\@export@, and is not deployed. A GIVEN with no written type is a warning
-- that refuses nothing; an ASSUME with no written type that the body reads is
-- refused ('ExportUntypedAssume').
--
-- An exported rule takes only the ASSUMEs that its own body reads, in its own
-- module. An ASSUME that it reaches through another rule (its own module's or an
-- imported one's), or reads itself but an imported module declares, is refused
-- too. The service binds the ASSUMEs that the exported body references as local
-- declarations around the inlined body of the exported rule
-- ('Backend.Jl4.evaluateDirectAST' in @jl4-service@), and a helper is evaluated
-- in its own defining environment, so its read of one is not bound and the call
-- fails with an assumed term. The modules given are the ones the module
-- imports, transitively.
--
-- This is its own pass, not a part of type checking: the errors of a type check
-- stop the file from evaluating, and a refused @\@export@ is no reason to stop
-- evaluating the contract rules in the same file. The result of a definition
-- with no GIVETH comes from the entity info of the 'ShapeEnv', which must have
-- the final substitution applied.
checkExports :: ShapeEnv -> [Module Resolved] -> Module Resolved -> [ExportError]
checkExports env imported mod' =
  concatMap (checkOneExport env assumes rules allAssumes synonyms) (collectExportedDecides mod')
 where
  assumes = allAssumesFromModule mod'
  allAssumes = Map.unions (map allAssumesFromModule (mod' : imported))
  synonyms = Map.unions (map collectTypeSynonyms (mod' : imported))
  -- Each rule keeps what its body calls, found the first time any export
  -- reaches the rule and shared by every export after that: the rules of the
  -- imported modules are only found when an export reaches them.
  rules = Map.fromList
    [ (getUnique name, MkCalledRule name (collectReachedUniques body))
    | m <- mod' : imported
    , MkDecide _ _ (MkAppForm _ name _ _) body <- allDecidesFromModule m
    ]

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

-- | Collect every DECIDE whose description carries the @export flag.
collectExportedDecides :: Module Resolved -> [Decide Resolved]
collectExportedDecides (MkModule _ _ section) = goSection section
 where
  goSection (MkSection _ _ _ decls) = decls >>= goDecl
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

-- | Like 'assumesFromModule' but WITHOUT the function-type filter, so that
-- 'checkExports' sees every ASSUME.
allAssumesFromModule :: Module Resolved -> Map.Map Unique (Assume Resolved)
allAssumesFromModule (MkModule _ _ section) =
  Map.fromList (collectSection section)
 where
  collectSection (MkSection _ _ _ decls) = decls >>= collectDecl
  collectDecl = \case
    Assume _ assume@(MkAssume _ _ (MkAppForm _ name _ _) _) ->
      [(getUnique name, assume)]
    Section _ sub -> collectSection sub
    _ -> []

-- | Every DECIDE of a module, in sections too.
allDecidesFromModule :: Module Resolved -> [Decide Resolved]
allDecidesFromModule (MkModule _ _ section) = collectSection section
 where
  collectSection (MkSection _ _ _ decls) = decls >>= collectDecl
  collectDecl = \case
    Decide _ d -> [d]
    Section _ sub -> collectSection sub
    _ -> []

-- | A rule that an @export may call: its name, and the names that its body
-- calls ('collectReachedUniques'). The second is not worked out until it is
-- asked for.
data CalledRule = MkCalledRule Resolved (Set.Set Unique)

-- | The ASSUMEs that a rule reaches, each with the rules it reaches it
-- through, outermost first: none for an ASSUME its own body reads. Rules are
-- followed breadth first, so the path is a shortest one, and a rule is followed
-- once. An ASSUME that the body reads and a helper also reads is in the result
-- twice, once with each path.
--
-- It follows a call with named arguments and a computed field as well as a
-- plain call ('collectReachedUniques').
--
-- The rules to follow come with what each calls, which every export that
-- reaches the rule shares ('checkExports'), so that a rule's body is read once
-- for the whole file, and not once for each export that reaches it.
assumeReach
  :: Map.Map Unique CalledRule
  -> Map.Map Unique (Assume Resolved)
  -> Decide Resolved
  -> [(Assume Resolved, [Resolved])]
assumeReach rules allAssumes (MkDecide _ _ (MkAppForm _ self _ _) body) =
  go (Set.singleton (getUnique self)) Set.empty [([], collectReachedUniques body)]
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
  -> Map.Map Unique (Assume Resolved)
  -> Map.Map Unique CalledRule
  -> Map.Map Unique (Assume Resolved)
  -> Map.Map Unique (Type' Resolved)
  -> Decide Resolved
  -> [ExportError]
checkOneExport env assumes rules allAssumes synonyms decide@(MkDecide _ tySig@(MkTypeSig _ (MkGivenSig _ names) _) (MkAppForm _ fnName _ _) body) =
  concat
    [ case mty of
        Nothing -> [ExportUntypedGiven exportAt fnName paramName]
        Just ty -> unsendable (ExportInput paramName) ty
    | MkOptionallyTypedName _ paramName mty <- names
    ]
  ++ concat
    [ if assumeTakesInputs assume
        then [ExportUnsendable exportAt fnName (maybe (ExportAssumedInput paramName) (assumedSite assume paramName) (assumeType assume)) UFunction]
        else case assumeType assume of
          Just ty -> unsendableAssumed assume paramName ty
          Nothing -> untypedAssumed assume paramName
    | (uniq, assume@(MkAssume _ _ (MkAppForm _ paramName _ _) _)) <- Map.toList assumes
    , Set.member uniq bodyReads
    ]
  ++ concat
    [ unsendable ExportResult ty
    | Just ty <- [extractReturnType tySig <|> inferredReturnType env.entities fnName]
    ]
  ++ [ ExportAssumeReached exportAt fnName assumeName via kind
     | (assume@(MkAssume _ _ (MkAppForm _ assumeName _ _) _), via) <- assumeReach rules allAssumes decide
     , not (null via) || getUnique assumeName `Map.notMember` assumes
     , let kind = assumeKind assume
     ]
 where
  exportAt = getAnno decide ^. annDesc >>= rangeOf
  -- What the body names, found once for the export and not once for each ASSUME.
  bodyReads = collectReferencedUniques body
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
  assumedTypes = Set.fromList [getUnique n | MkAssume _ _ (MkAppForm _ n _ _) (Just Type{}) <- Map.elems allAssumes]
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
  -- An ASSUME with no written type that the body reads is refused: the service
  -- would publish it as an input with no type, and would not bind what a request
  -- gives for it. One that the checker infers to be a function is refused as an
  -- input of function type, as one with that type written is.
  untypedAssumed assume paramName
    | Just ty <- inferredAssumeType env.entities assume, isFunctionTypeExpanded synonyms ty =
        [ExportUnsendable exportAt fnName (ExportAssumedInput paramName) UFunction]
    | otherwise = [ExportUntypedAssume exportAt fnName paramName]
  envOfRule = env{typeVariables = Set.fromList [getUnique n | MkOptionallyTypedName _ n (Just Type{}) <- names]}
