module L4.JsonSchema (
  generateJsonSchema,
  schemaContextFor,
  danglingRefs,
  danglingRefsInJson,
  SchemaRefusal (..),
  RefusalKind (..),
  internalRefusal,
  JsonSchema (..),
  SchemaType (..),
  SchemaContext (..),
  emptyContext,
) where

import Base
import qualified Base.Text as Text
import Data.Aeson (ToJSON (..), (.=))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString as BS
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text.Encoding as TE
import qualified Data.Text.Encoding.Error as TEE
import Data.Word (Word8)

import L4.Export (ExportedFunction (..), ExportedParam (..), honouredDefault, isRequiredInput)
import L4.FunctionSchema (typicallyToJson)
import L4.TypeSynonym (expandSynonymsWith)
import L4.Syntax
import L4.TypeCheck.Environment
  ( booleanUnique, dateUnique, datetimeUnique, listUnique, maybeUnique
  , numberUnique, stringUnique, timeUnique
  )
import L4.TypeCheck.Environment.TH (builtinUri)
import Optics

data JsonSchema = JsonSchema
  { schemaVersion :: !Text
  , schemaTitle :: !Text
  , schemaDescription :: !(Maybe Text)
  , schemaType :: !SchemaType
  , schemaDefs :: !(Map Text SchemaType)
  }
  deriving stock (Eq, Show)

data SchemaType
  = SString !(Maybe Text)
  | SNumber !(Maybe Text)
  | SInteger !(Maybe Text)
  | SBoolean !(Maybe Text)
  | SNull
  | SArray !SchemaType !(Maybe Text)
  | SObject ![(Text, SchemaType, Bool, Maybe Aeson.Value)] !(Maybe Text)
  | SRef !Text !(Maybe Text)
    -- ^ A reference to the definition under this key. The key is the declared
    -- name as it is; it is escaped for the pointer when the schema is written
    -- ('refPointer').
  | SOneOf ![SchemaType] !(Maybe Text)
  | SEnum ![Text] !(Maybe Text)
  | SConst !Text !(Maybe Text)
  | SAnyOf ![SchemaType] !(Maybe Text)
  | SStringFormat !Text !(Maybe Text)
  | SOpaqueNull !Text !(Maybe Text)
    -- ^ @MAYBE T@ where no JSON value is a @T@ (an opaque or @ASSUME@d type):
    -- only @null@ is valid, and the name of @T@ is kept in @x-l4-opaque@.
  | SOpaqueArray !Text !(Maybe Text)
    -- ^ @LIST OF T@ where no JSON value is a @T@: only the empty array is valid.
  deriving stock (Eq, Show)

-- | Whose fault it is that a schema was not written.
data RefusalKind
  = Refused
    -- ^ This export cannot be described, and the message says why: a type
    -- that takes parameters, a type no JSON value can be, two different types
    -- with one name.
  | Internal
    -- ^ The generator reached a state it is built not to reach. It is a bug
    -- in the generator, never a property of the export, and must not be taken
    -- for a refusal: a refusal is blessed into a golden, this is not.
  deriving stock (Eq, Show)

-- | Why a schema was not written: a message that names the input and its type
-- when the kind is 'Refused'.
data SchemaRefusal = SchemaRefusal
  { kind :: !RefusalKind
  , message :: !Text
  }
  deriving stock (Eq, Show)

-- | What the generator knows about the types of a module and of everything it
-- imports. Every declaration is keyed by the 'Unique' of its name, not by the
-- name as it was written: a type reached through a section qualifier or an
-- @AKA@ alias is the one declaration it refers to, and two declarations that
-- share a name stay two.
data SchemaContext = SchemaContext
  { ctxDeclares :: !(Map Unique (Declare Resolved))
  , ctxAssumed :: !(Map Unique Text)
    -- ^ The types named by @ASSUME T IS A TYPE@ (they have no 'Declare'), each
    -- with the name it is declared under.
  , ctxSites :: !(Map Unique [Text])
    -- ^ For each declaration, the names of the sections it sits in, outermost
    -- first. Only refusals read it.
  }
  deriving stock (Show)

emptyContext :: SchemaContext
emptyContext =
  SchemaContext
    { ctxDeclares = Map.empty
    , ctxAssumed = Map.empty
    , ctxSites = Map.empty
    }

-- | The one builder of a 'SchemaContext': the entry module, then the modules
-- it imports (all of them, not only the direct imports).
schemaContextFor :: Module Resolved -> [Module Resolved] -> SchemaContext
schemaContextFor entry dependencies =
  SchemaContext
    { ctxDeclares = Map.fromList [ (u, d) | (u, d, _) <- declared ]
    , ctxAssumed = Map.fromList (concatMap moduleAssumedTypes modules)
    , ctxSites = Map.fromList [ (u, sections) | (u, _, sections) <- declared ]
    }
 where
  modules = entry : dependencies
  declared = concatMap moduleDeclares modules

moduleDeclares :: Module Resolved -> [(Unique, Declare Resolved, [Text])]
moduleDeclares (MkModule _ _ top) = go [] top
 where
  go enclosing (MkSection _ mname _ _ decls) =
    let here = enclosing <> maybe [] (\n -> [originalText n]) mname
     in decls >>= \case
          Declare _ decl@(MkDeclare _ _ (MkAppForm _ name _ _) _) ->
            [(getUnique name, decl, here)]
          Section _ inner -> go here inner
          _ -> []

moduleAssumedTypes :: Module Resolved -> [(Unique, Text)]
moduleAssumedTypes (MkModule _ _ top) = go top
 where
  go (MkSection _ _ _ _ decls) =
    decls >>= \case
      Assume _ assume@(MkAssume _ _ (MkAppForm _ name _ _) _ _)
        | assumesType assume -> [(getUnique name, originalText name)]
      Section _ inner -> go inner
      _ -> []

  -- @ASSUME T IS A TYPE@, or a bare @ASSUME T@ under @GIVETH A TYPE@.
  assumesType (MkAssume _ (MkTypeSig _ _ giveth) _ declared _) = case declared of
    Just (Type _) -> True
    Nothing | Just (MkGivethSig _ (Type _)) <- giveth -> True
    _ -> False

instance ToJSON JsonSchema where
  toJSON schema =
    Aeson.object $
      [ "$schema" .= schema.schemaVersion
      , "title" .= schema.schemaTitle
      ]
        <> maybe [] (\d -> ["description" .= d]) schema.schemaDescription
        <> schemaTypeToFields schema.schemaType
        <> ( if Map.null schema.schemaDefs
              then []
              else ["$defs" .= Map.mapWithKey (\_ v -> schemaTypeToValue v) schema.schemaDefs]
           )

schemaTypeToValue :: SchemaType -> Aeson.Value
schemaTypeToValue st =
  Aeson.object $ schemaTypeToFields st

-- | Render a property schema, attaching a TYPICALLY "default" when present.
propertyToValue :: SchemaType -> Maybe Aeson.Value -> Aeson.Value
propertyToValue st mdef =
  Aeson.object $ schemaTypeToFields st <> maybe [] (\d -> ["default" .= d]) mdef

schemaTypeToFields :: SchemaType -> [(Aeson.Key, Aeson.Value)]
schemaTypeToFields = \case
  SString desc -> typeField "string" <> descField desc
  SNumber desc -> typeField "number" <> descField desc
  SInteger desc -> typeField "integer" <> descField desc
  SBoolean desc -> typeField "boolean" <> descField desc
  SNull -> typeField "null"
  SArray items desc ->
    typeField "array"
      <> ["items" .= schemaTypeToValue items]
      <> descField desc
  SObject props desc ->
    let (propFields, reqFields) =
          foldr
            ( \(name, ty, req, mdef) (ps, rs) ->
                ( (Key.fromText name, propertyToValue ty mdef) : ps
                , if req then name : rs else rs
                )
            )
            ([], [])
            props
     in typeField "object"
          <> ["properties" .= Aeson.Object (KeyMap.fromList propFields)]
          <> (if null reqFields then [] else ["required" .= reqFields])
          <> descField desc
  SRef refName desc ->
    ["$ref" .= refPointer refName]
      <> descField desc
  SOneOf options desc ->
    ["oneOf" .= map schemaTypeToValue options]
      <> descField desc
  SEnum values desc ->
    typeField "string"
      <> ["enum" .= values]
      <> descField desc
  SConst value desc ->
    ["const" .= value]
      <> descField desc
  SAnyOf options desc ->
    ["anyOf" .= map schemaTypeToValue options]
      <> descField desc
  SStringFormat fmt desc ->
    typeField "string"
      <> ["format" .= fmt]
      <> descField desc
  SOpaqueNull name desc ->
    typeField "null"
      <> ["x-l4-opaque" .= name]
      <> descField desc
  SOpaqueArray name desc ->
    typeField "array"
      <> ["maxItems" .= (0 :: Int)]
      <> ["x-l4-opaque" .= name]
      <> descField desc
 where
  typeField :: Text -> [(Aeson.Key, Aeson.Value)]
  typeField t = ["type" .= (t :: Text)]

  descField :: Maybe Text -> [(Aeson.Key, Aeson.Value)]
  descField = maybe [] (\d -> ["description" .= d])

-- | The pointer to a definition. The key is escaped as RFC 6901 requires
-- (@~@ as @~0@, @/@ as @~1@), and then @%@ as @%25@ and @#@ as @%23@. The
-- reason for the last two is PYDANTIC-ROUTE-SPEC D2's, measured by that spec's
-- red team and not re-run here: a raw @%@ stops ajv compiling the schema, and a
-- raw @#@ makes @datamodel-codegen --strict-refs@ exit 2. Every other
-- character is written as it is. The definition itself is keyed by the raw name.
refPointer :: Text -> Text
refPointer key = "#/$defs/" <> Text.concatMap escape key
 where
  escape = \case
    '~' -> "~0"
    '/' -> "~1"
    '%' -> "%25"
    '#' -> "%23"
    c -> Text.singleton c

-- | The key a pointer made by 'refPointer' stands for, if it is one. Written
-- apart from 'refPointer', and strict where it is lenient: after the prefix, a
-- raw @#@, a raw @/@, a @%@ that is not @%25@ or @%23@ and a @~@ that is not
-- @~0@ or @~1@ are not a pointer this module writes, so they stand for no key.
-- A decoder that took each as itself would pass a writer that had stopped
-- escaping, and 'danglingRefs' would never see it.
pointerKey :: Text -> Maybe Text
pointerKey pointer = do
  escaped <- Text.stripPrefix "#/$defs/" pointer
  Text.pack <$> decode (Text.unpack escaped)
 where
  decode :: String -> Maybe String
  decode = \case
    [] -> Just []
    '%' : '2' : '5' : rest -> ('%' :) <$> decode rest
    '%' : '2' : '3' : rest -> ('#' :) <$> decode rest
    '~' : '0' : rest -> ('~' :) <$> decode rest
    '~' : '1' : rest -> ('/' :) <$> decode rest
    '%' : _ -> Nothing
    '#' : _ -> Nothing
    '/' : _ -> Nothing
    '~' : _ -> Nothing
    c : rest -> (c :) <$> decode rest

-- | Every @$ref@ target of the written schema that has no entry in its
-- @$defs@. A schema this module writes has none; the callers assert that, so
-- that a dangling reference can never again be published or blessed.
danglingRefs :: JsonSchema -> [Text]
danglingRefs = danglingRefsInJson . toJSON

-- | 'danglingRefs' for JSON that has been written: a test can hand it a
-- reference as a writer got it wrong.
--
-- It reads the JSON, not the 'SchemaType' it came from, and decodes each
-- target strictly ('pointerKey'), so a reference that was escaped wrongly, or
-- not escaped at all, shows up as a target that no key matches.
danglingRefsInJson :: Aeson.Value -> [Text]
danglingRefsInJson doc =
  nubOrd [ target | target <- refsIn doc, not (resolves target) ]
 where
  keys = case doc of
    Aeson.Object o | Just (Aeson.Object defs) <- KeyMap.lookup "$defs" o ->
      Set.fromList (map Key.toText (KeyMap.keys defs))
    _ -> Set.empty

  resolves target = maybe False (`Set.member` keys) (pointerKey target)

  -- Only where a schema can stand: a property's own name, or a @default@ or a
  -- @const@, are data, not references.
  refsIn :: Aeson.Value -> [Text]
  refsIn = \case
    Aeson.Object o -> concatMap (uncurry refsOf) (KeyMap.toList o)
    _ -> []

  refsOf :: Aeson.Key -> Aeson.Value -> [Text]
  refsOf key value = case (Key.toText key, value) of
    ("$ref", Aeson.String target) -> [target]
    ("properties", Aeson.Object props) -> concatMap refsIn (KeyMap.elems props)
    ("$defs", Aeson.Object defs) -> concatMap refsIn (KeyMap.elems defs)
    ("items", inner) -> refsIn inner
    ("oneOf", Aeson.Array options) -> concatMap refsIn (toList options)
    ("anyOf", Aeson.Array options) -> concatMap refsIn (toList options)
    _ -> []

-- ---------------------------------------------------------------------------
-- The walk: collect, key, render
-- ---------------------------------------------------------------------------

-- | What the walk holds besides the context: the types no JSON value can be.
data SchemaEnv = SchemaEnv
  { envCtx :: !SchemaContext
  , envNoForm :: !(Set Unique)
  }

mkEnv :: SchemaContext -> SchemaEnv
mkEnv ctx = SchemaEnv{envCtx = ctx, envNoForm = noFormTypes ctx}

-- | The schema for the inputs of one exported rule, in three steps: collect the
-- declarations its inputs reach (refusing a type nothing reads correctly, or
-- that no JSON value can be), give each a key over the whole set at once
-- (refusing two different declarations of one name), and render, taking every
-- @$defs@ key and every @$ref@ from that one map.
generateJsonSchema :: SchemaContext -> ExportedFunction -> Either SchemaRefusal JsonSchema
generateJsonSchema ctx export = do
  let env = mkEnv ctx
  reach <- collectReachable env export
  keys <- keyDeclarations env reach
  props <- traverse (renderParam env keys) export.exportParams
  defs <- for (Map.toList reach) \(u, decl) -> case Map.lookup u keys of
    Nothing -> Left (internalRefusal "a reachable declaration has no key")
    Just key -> (\definition -> (key, definition)) <$> renderDeclare env keys decl
  pure
    JsonSchema
      { schemaVersion = "https://json-schema.org/draft/2020-12/schema"
      , schemaTitle = export.exportName
      , schemaDescription =
          if Text.null export.exportDescription
            then Nothing
            else Just export.exportDescription
      , schemaType = SObject props Nothing
      , schemaDefs = Map.fromList defs
      }

-- | The generator's own broken invariant, as opposed to a refusal of the export.
internalRefusal :: Text -> SchemaRefusal
internalRefusal = SchemaRefusal Internal

-- | The declared name: the one at the defining occurrence, whatever way the
-- type was written where it is used.
originalText :: Resolved -> Text
originalText = rawNameToText . rawName . getOriginal

-- | The name as written, qualifier and all; what a field or a constructor is
-- called in JSON.
resolvedToText :: Resolved -> Text
resolvedToText =
  rawNameToText . rawName . getActual

lookupDeclare :: SchemaContext -> Resolved -> Maybe (Declare Resolved)
lookupDeclare ctx ref = Map.lookup (getUnique ref) ctx.ctxDeclares

-- | Is this the builtin MAYBE, or a synonym for it, the types whose schema can
-- be null? Decided from the resolved, synonym-expanded type, as the decoder
-- decides whether a field may be left out: a type a module declares and calls
-- @Optional@ or @Maybe@ is a @$ref@ to that type, which cannot be null, so
-- leaving it out of @required@ would describe an input that may be omitted but
-- not be null.
isMaybeOrOptionalType :: SchemaContext -> Type' Resolved -> Bool
isMaybeOrOptionalType ctx ty = case expandSynonymsWith (lookupDeclare ctx) ty of
  TyApp _ name [_] -> getUnique name == maybeUnique
  _ -> False

-- | The types that have no JSON form: no JSON value is a valid one, whatever
-- the rule does with it. An opaque type (a bodiless @DECLARE@), an @ASSUME T IS
-- A TYPE@ name, a synonym for one, and a record with a required field of one.
-- The least set with those properties, found by adding until nothing is added.
--
-- A choice type with a payload field of such a type is not in it: its
-- alternatives are not read here, and the field is refused where the walk
-- reaches it ('walkField'), as any other position that cannot hold one is.
noFormTypes :: SchemaContext -> Set Unique
noFormTypes ctx = grow start
 where
  start =
    Set.union (Map.keysSet ctx.ctxAssumed) $
      Set.fromList
        [ u | (u, MkDeclare _ _ (MkAppForm _ _ [] _) (OpaqueDecl _)) <- Map.toList ctx.ctxDeclares ]

  grow known =
    let added =
          Set.fromList
            [ u
            | (u, decl) <- Map.toList ctx.ctxDeclares
            , not (Set.member u known)
            , hasNoForm known decl
            ]
     in if Set.null added then known else grow (Set.union known added)

  -- A type with parameters is refused whenever it is applied, so it is never
  -- one that has no form.
  hasNoForm known (MkDeclare _ _ (MkAppForm _ _ params _) typeDecl)
    | not (null params) = False
    | otherwise = case typeDecl of
        OpaqueDecl _ -> True
        SynonymDecl _ body -> typeHasNoForm known body
        RecordDecl _ _ fields -> any (requiredWithNoForm known) fields
        EnumDecl _ _ -> False

  requiredWithNoForm known (MkTypedName _ _ ty mTypically _) =
    isNothing mTypically
      && not (isMaybeOrOptionalType ctx ty)
      && typeHasNoForm known ty

  typeHasNoForm known ty = case expandSynonymsWith (lookupDeclare ctx) ty of
    TyApp _ name [] -> Set.member (getUnique name) known
    _ -> False

-- | A type where it is used.
data Shape
  = ShPrimitive !SchemaType
  | ShList !(Type' Resolved)
  | ShMaybe !(Type' Resolved)
  | ShDeclared !Unique !(Declare Resolved)
    -- ^ A declaration with a JSON form, written as a reference to its definition.
  | ShNoForm !Text
    -- ^ A type no JSON value can be, by its declared name.
  | ShRefused !Text
    -- ^ A type that is not described, and why.

classify :: SchemaEnv -> Type' Resolved -> Shape
classify env ty0 = case expandApplied ty0 of
  Type _ -> ShPrimitive (SString Nothing)
  Fun _ _ retTy -> classify env retTy
  Forall _ _ inner -> classify env inner
  InfVar _ _ _ -> ShPrimitive (SString Nothing)
  TyApp _ name args -> classifyApp env name args
 where
  -- A synonym with arguments is decided by what it stands for, as the decoder
  -- does: its definition would hold the bare parameter. One without is kept
  -- as a reference to its definition, which holds what it stands for.
  expandApplied ty = case ty of
    TyApp _ _ (_ : _) -> expandSynonymsWith (lookupDeclare env.envCtx) ty
    _ -> ty

classifyApp :: SchemaEnv -> Resolved -> [Type' Resolved] -> Shape
classifyApp env name args = case args of
  -- Decide from the resolved type, not from its name. A name says nothing: a
  -- module may declare, or import, its own `Text`, `Date` or `Time`, and each
  -- of those is that record or enum, not a JSON string. The builtins have
  -- uniques of their own, so only they reach these arms.
  [] | unique == numberUnique -> ShPrimitive (SNumber Nothing)
     | unique == stringUnique -> ShPrimitive (SString Nothing)
     | unique == booleanUnique -> ShPrimitive (SBoolean Nothing)
     | unique == dateUnique -> ShPrimitive (SStringFormat "date" Nothing)
     | unique == datetimeUnique -> ShPrimitive (SStringFormat "date-time" Nothing)
     | unique == timeUnique -> ShPrimitive (SStringFormat "time" Nothing)
  [inner]
    | unique == listUnique -> ShList inner
    | unique == maybeUnique -> ShMaybe inner
  -- A type is named by its declaration, not by how this use of it is spelled:
  -- the spelling carries the section qualifier or the @AKA@ alias it was
  -- reached by (@al.Widget@), and the declared name is what a reader of the
  -- schema finds under @$defs@.
  _ -> case Map.lookup unique env.envCtx.ctxDeclares of
    Just decl@(MkDeclare _ _ (MkAppForm _ declared params _) _)
      | not (null params) || not (null args) -> ShRefused (parameterised (originalText declared))
      | Set.member unique env.envNoForm -> ShNoForm (originalText declared)
      | otherwise -> ShDeclared unique decl
    Nothing
      | Just assumed <- Map.lookup unique env.envCtx.ctxAssumed -> ShNoForm assumed
      | not (null args) && builtin -> ShRefused (parameterised written)
      | builtin -> ShRefused ("the type " <> written <> " is built in and has no JSON form")
      | otherwise ->
          ShRefused
            ( "the type " <> written
                <> " has no declaration the schema can describe (a type variable, or a name that is neither declared nor built in)"
            )
 where
  unique = getUnique name
  -- All that is known of a name that has no declaration.
  written = originalText name
  builtin = unique.moduleUri == builtinUri
  parameterised shown =
    "the type " <> shown
      <> " takes type arguments, and none of L4's JSON readers reads such a type correctly, so no schema is written for it"

-- | What a refusal says about a type no JSON value can be.
noFormMessage :: Text -> Text
noFormMessage shown =
  "the type " <> shown
    <> " has no JSON form: no JSON value is a "
    <> shown
    <> ", because it is, or needs, a type declared with no structure (a bodiless DECLARE, or ASSUME ... IS A TYPE)."
    <> " A MAYBE of it can be described, as null, and a LIST OF it, as an empty list; nothing else can"

refuse :: Text -> Text -> SchemaRefusal
refuse path why = SchemaRefusal Refused (path <> ": " <> why)

-- ---------------------------------------------------------------------------
-- Step 1: collect
-- ---------------------------------------------------------------------------

-- | The declarations the export's inputs reach, by 'Unique', refusing on the
-- way. The path names an input and the fields below it (@v.badge@, @v.items[]@).
collectReachable :: SchemaEnv -> ExportedFunction -> Either SchemaRefusal (Map Unique (Declare Resolved))
collectReachable env export =
  foldM
    ( \reach param -> case param.paramType of
        Nothing -> Right reach
        Just ty -> walkType env param.paramName ty reach
    )
    Map.empty
    export.exportParams

walkType :: SchemaEnv -> Text -> Type' Resolved -> Map Unique (Declare Resolved) -> Either SchemaRefusal (Map Unique (Declare Resolved))
walkType env path ty reach = case classify env ty of
  ShPrimitive _ -> Right reach
  ShList inner -> walkCollapsible env (path <> "[]") inner reach
  ShMaybe inner -> walkCollapsible env path inner reach
  ShDeclared u decl
    | Map.member u reach -> Right reach
    | otherwise -> walkDeclare env path decl (Map.insert u decl reach)
  ShNoForm shown -> Left (refuse path (noFormMessage shown))
  ShRefused why -> Left (refuse path why)

-- | The element of a list, or what a MAYBE may hold: a type no JSON value can be
-- is allowed here, because the list can be empty and the MAYBE null.
walkCollapsible :: SchemaEnv -> Text -> Type' Resolved -> Map Unique (Declare Resolved) -> Either SchemaRefusal (Map Unique (Declare Resolved))
walkCollapsible env path inner reach = case classify env inner of
  ShNoForm _ -> Right reach
  _ -> walkType env path inner reach

walkDeclare :: SchemaEnv -> Text -> Declare Resolved -> Map Unique (Declare Resolved) -> Either SchemaRefusal (Map Unique (Declare Resolved))
walkDeclare env path (MkDeclare _ _ _ typeDecl) reach = case typeDecl of
  RecordDecl _ _ fields -> foldM (walkField env path) reach fields
  EnumDecl _ constructors ->
    foldM (\acc (MkConDecl _ _ fields) -> foldM (walkField env path) acc fields) reach constructors
  SynonymDecl _ body -> walkType env path body reach
  OpaqueDecl _ -> Right reach

walkField :: SchemaEnv -> Text -> Map Unique (Declare Resolved) -> TypedName Resolved -> Either SchemaRefusal (Map Unique (Declare Resolved))
walkField env path reach (MkTypedName _ fieldName fieldTy _ _) =
  walkType env (path <> "." <> resolvedToText fieldName) fieldTy reach

-- ---------------------------------------------------------------------------
-- Step 2: key
-- ---------------------------------------------------------------------------

-- | A key for every reachable declaration: its declared name, computed over the
-- whole set so that two different declarations of one name are seen. They are
-- refused, not merged and not renamed: choosing names that keep them apart is a
-- question of identity this generator does not answer.
keyDeclarations :: SchemaEnv -> Map Unique (Declare Resolved) -> Either SchemaRefusal (Map Unique Text)
keyDeclarations env reach =
  case Map.toList (Map.filter ((> 1) . length) byName) of
    [] -> Right (Map.fromList [ (u, name) | (name, [u]) <- Map.toList byName ])
    collisions -> Left (SchemaRefusal Refused (Text.intercalate " " (map collision collisions)))
 where
  byName :: Map Text [Unique]
  byName =
    Map.fromListWith
      (flip (<>))
      [ (declaredName decl, [u]) | (u, decl) <- Map.toList reach ]

  declaredName (MkDeclare _ _ (MkAppForm _ name _ _) _) = originalText name

  collision (name, uniques) =
    "Two or more different types are named " <> name <> " and this export reaches them all: "
      <> Text.intercalate "; " (map describeFile (groupOn fst (sort [ site u | u <- uniques ])))
      <> ". A definition is named by the type's name alone, so one schema cannot hold them."

  describeFile sites = case sites of
    [] -> ""
    (file, _) : _ ->
      file <> " (" <> Text.intercalate ", " [ section | (_, section) <- sites ] <> ")"

  site u =
    ( Text.takeWhileEnd (/= '/') (percentDecode (fromNormalizedUri u.moduleUri).getUri)
    , case Map.findWithDefault [] u env.envCtx.ctxSites of
        [] -> "outside any section"
        sections -> "§ " <> Text.intercalate " > " sections
    )

-- | A URI with its percent-escapes decoded, as UTF-8: a file called
-- @two Länder.l4@ is written @two%20L%C3%A4nder.l4@ in the URI of its module,
-- and a message names the file, not the escape.
percentDecode :: Text -> Text
percentDecode =
  TE.decodeUtf8With TEE.lenientDecode . BS.pack . go . BS.unpack . TE.encodeUtf8
 where
  go :: [Word8] -> [Word8]
  go = \case
    37 : hi : lo : rest
      | Just h <- hexValue hi, Just l <- hexValue lo -> (16 * h + l) : go rest
    byte : rest -> byte : go rest
    [] -> []

  hexValue :: Word8 -> Maybe Word8
  hexValue b
    | b >= 48 && b <= 57 = Just (b - 48)
    | b >= 65 && b <= 70 = Just (b - 55)
    | b >= 97 && b <= 102 = Just (b - 87)
    | otherwise = Nothing

-- ---------------------------------------------------------------------------
-- Step 3: render
-- ---------------------------------------------------------------------------

type Field = (Text, SchemaType, Bool, Maybe Aeson.Value)

renderParam :: SchemaEnv -> Map Unique Text -> ExportedParam -> Either SchemaRefusal Field
renderParam env keys param =
  -- An input with a default a caller may omit is not required (R8; W2 of
  -- TYPICALLY-ONE-BEHAVIOUR-SPEC.md), and its default is published.
  --
  -- Whether the type is MAYBE is decided here, with the synonyms of every
  -- module the export reads, as the service decides it
  -- ('L4.Export.expandRequired'): 'getExportedFunctions' read only the
  -- module's own, so an input typed with an imported synonym for MAYBE would
  -- be required here while a record field of that type is not.
  let mdef = typicallyToJson =<< honouredDefault param
      required = case param.paramType of
        Just ty -> isRequiredInput param{paramRequired = not (isMaybeOrOptionalType env.envCtx ty)}
        Nothing -> isRequiredInput param
   in case param.paramType of
        Nothing -> Right (param.paramName, SString param.paramDescription, required, mdef)
        Just ty -> do
          schema <- renderType env keys ty
          pure (param.paramName, addDescription schema param.paramDescription, required, mdef)

renderType :: SchemaEnv -> Map Unique Text -> Type' Resolved -> Either SchemaRefusal SchemaType
renderType env keys ty = case classify env ty of
  ShPrimitive schema -> Right schema
  ShList inner -> case classify env inner of
    ShNoForm shown -> Right (SOpaqueArray shown Nothing)
    _ -> (\items -> SArray items Nothing) <$> renderType env keys inner
  ShMaybe inner -> case classify env inner of
    ShNoForm shown -> Right (SOpaqueNull shown Nothing)
    _ -> (\held -> SAnyOf [held, SNull] Nothing) <$> renderType env keys inner
  ShDeclared u _ -> case Map.lookup u keys of
    Just key -> Right (SRef key Nothing)
    Nothing -> Left (internalRefusal "a reference has no key")
  ShNoForm shown -> Left (internalRefusal ("the type " <> shown <> " has no JSON form and was not refused"))
  ShRefused why -> Left (internalRefusal ("a refused type was not refused: " <> why))

renderDeclare :: SchemaEnv -> Map Unique Text -> Declare Resolved -> Either SchemaRefusal SchemaType
renderDeclare env keys (MkDeclare ann _ _ typeDecl) =
  let desc = fmap getDesc (ann ^. annDesc)
   in case typeDecl of
        RecordDecl _ _ fields ->
          (\props -> SObject props desc) <$> traverse (renderField env keys) fields
        EnumDecl _ constructors ->
          renderEnum env keys desc constructors
        SynonymDecl _ ty ->
          (\schema -> addDescription schema desc) <$> renderType env keys ty
        OpaqueDecl _ ->
          Left (internalRefusal "an opaque type was given a definition")

renderField :: SchemaEnv -> Map Unique Text -> TypedName Resolved -> Either SchemaRefusal Field
renderField env keys (MkTypedName fieldAnn fieldName fieldTy mTypically _mMeans) = do
  fieldSchema <- renderType env keys fieldTy
  let fieldDesc = fmap getDesc (fieldAnn ^. annDesc)
      -- A field with a TYPICALLY may be left out: the JSON decoders fill it
      -- from this DECLARE (T1b). A payload field's is optional the same way
      -- (L7, ruled 2026-10-12): a construction that leaves it out takes the
      -- default, so a payload that omits it is a valid one.
      isRequired = not (isMaybeOrOptionalType env.envCtx fieldTy) && isNothing mTypically
  pure (resolvedToText fieldName, addDescription fieldSchema fieldDesc, isRequired, typicallyToJson =<< mTypically)

renderEnum :: SchemaEnv -> Map Unique Text -> Maybe Text -> [ConDecl Resolved] -> Either SchemaRefusal SchemaType
renderEnum env keys desc constructors
  | any hasFields constructors = (\options -> SOneOf options desc) <$> traverse option constructors
  | otherwise = Right (SEnum [ resolvedToText name | MkConDecl _ name _ <- constructors ] desc)
 where
  hasFields (MkConDecl _ _ fields) = not (null fields)

  option (MkConDecl _ name fields) = do
    props <- traverse (renderField env keys) fields
    pure (SObject (("tag", SConst (resolvedToText name) Nothing, True, Nothing) : props) Nothing)

addDescription :: SchemaType -> Maybe Text -> SchemaType
addDescription st Nothing = st
addDescription st (Just desc) = case st of
  SRef refName _ -> SRef refName (Just desc)
  SString _ -> SString (Just desc)
  SNumber _ -> SNumber (Just desc)
  SInteger _ -> SInteger (Just desc)
  SBoolean _ -> SBoolean (Just desc)
  SArray items _ -> SArray items (Just desc)
  SObject props _ -> SObject props (Just desc)
  SOneOf opts _ -> SOneOf opts (Just desc)
  SEnum vals _ -> SEnum vals (Just desc)
  SConst val _ -> SConst val (Just desc)
  SAnyOf opts _ -> SAnyOf opts (Just desc)
  SStringFormat fmt _ -> SStringFormat fmt (Just desc)
  SOpaqueNull name _ -> SOpaqueNull name (Just desc)
  SOpaqueArray name _ -> SOpaqueArray name (Just desc)
  SNull -> SNull
