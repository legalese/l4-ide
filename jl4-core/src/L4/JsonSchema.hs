module L4.JsonSchema (
  generateJsonSchema,
  shapeToJsonSchema,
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
import L4.Export.Shape (JsonConstructor (..), JsonField (..), JsonShape (..), ShapeEnv (..), ShapeName (..), jsonShape, unsendableWhat)
import L4.FunctionSchema (typicallyToJson)
import L4.Syntax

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
    -- ^ Each property: its name, its schema, whether it is required, and its
    -- @TYPICALLY@ default, which is written as its @default@.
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
    -- with no JSON form ('jsonShape'), a type no JSON value can be, two
    -- different types with one name.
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

-- | What the generator knows about the declarations of a module and of
-- everything it imports, besides the 'ShapeEnv' it reads their JSON forms
-- from: where each one sits, which a refusal of two types of one name says.
-- Every declaration is keyed by the 'Unique' of its name, not by the name as
-- it was written: a type reached through a section qualifier or an @AKA@ alias
-- is the one declaration it refers to, and two declarations that share a name
-- stay two.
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
-- The schema: refuse, check the names, render
-- ---------------------------------------------------------------------------

-- | The JSON Schema of an exported rule's inputs, rendered from the shape the
-- export check gives each of their types ('jsonShape'), so an @\@export@ that
-- the check accepts is described as the check sees it (#779). A declared type is
-- written once, under @$defs@, keyed by its declared name, and referred to
-- wherever it is used.
--
-- It is refused ('Refused') when an input's type has no shape, when two
-- different declarations of one name are reached (a definition is keyed by the
-- name alone), and where a type no JSON value can be ('JOpaque') stands where
-- a value must. The 'SchemaContext' says where each declaration sits, for that
-- second message.
generateJsonSchema :: SchemaContext -> ShapeEnv -> ExportedFunction -> Either SchemaRefusal JsonSchema
generateJsonSchema ctx env export = do
  shapes <- traverse shapeOf export.exportParams
  checkNames ctx env [ty | ExportedParam{paramType = Just ty} <- export.exportParams]
  (props, defs) <- runStateT (traverse property shapes) Map.empty
  pure
    JsonSchema
      { schemaVersion = "https://json-schema.org/draft/2020-12/schema"
      , schemaTitle = export.exportName
      , schemaDescription =
          if Text.null export.exportDescription
            then Nothing
            else Just export.exportDescription
      , schemaType = SObject props Nothing
      , schemaDefs = defs
      }
 where
  shapeOf param = case param.paramType of
    Nothing -> Right (param, Nothing)
    Just ty -> case jsonShape env ty of
      Left why ->
        Left $ SchemaRefusal Refused $
          "no schema for the input `" <> param.paramName <> "`, which is " <> unsendableWhat why
      Right shape -> Right (param, Just (collapseOpaque shape))

  -- An input with a default a caller may omit is not required (R8; W2 of
  -- TYPICALLY-ONE-BEHAVIOUR-SPEC.md), and its default is published. One with no
  -- written type is described as a string.
  property (param, Nothing) =
    pure (param.paramName, SString param.paramDescription, isRequiredInput param, defaultOf param)
  property (param, Just shape) = do
    schema <- shapeToJsonSchema param.paramName shape
    pure
      ( param.paramName
      , withDescription param.paramDescription schema
      , isRequiredInput param{paramRequired = not (isOptional shape)}
      , defaultOf param
      )

  defaultOf param = typicallyToJson =<< honouredDefault param

  isOptional = \case
    JOptional _ -> True
    _ -> False

-- | A record with a field that must be given and that no JSON value can be has
-- no JSON value either, so it is a type no JSON value can be, named as itself:
-- a MAYBE of it can only be null, a LIST OF it can only be empty, and it is
-- refused anywhere else. Found from the leaves up, so a record that needs such
-- a record is one too; a record reached again inside itself ('JRecursive') is
-- not counted, so a cycle adds nothing. A choice type's payload field is not
-- counted either: it is refused where the walk reaches it. (unstable's
-- jl4-schema read types so before #779 gave both generators one table; kept,
-- decided by Claude 2026-12-04, pending Meng's review.)
collapseOpaque :: JsonShape -> JsonShape
collapseOpaque = \case
  JArray inner -> JArray (collapseOpaque inner)
  JOptional inner -> JOptional (collapseOpaque inner)
  JEither left right -> JEither (collapseOpaque left) (collapseOpaque right)
  JRecord named fields ->
    let fields' = [f{fieldShape = collapseOpaque f.fieldShape} | f <- fields]
     in if or [f.fieldRequired | f <- fields', JOpaque _ <- [f.fieldShape]]
          then JOpaque named
          else JRecord named fields'
  JTagged named constructors ->
    JTagged named
      [ c{constructorFields = [f{fieldShape = collapseOpaque f.fieldShape} | f <- c.constructorFields]}
      | c <- constructors
      ]
  shape -> shape

-- | The generator's own broken invariant, as opposed to a refusal of the export.
internalRefusal :: Text -> SchemaRefusal
internalRefusal = SchemaRefusal Internal

-- | The declared name: the one at the defining occurrence, whatever way the
-- type was written where it is used.
originalText :: Resolved -> Text
originalText = rawNameToText . rawName . getOriginal

-- | A shape as JSON Schema, with the declared types it reaches added to the
-- @$defs@ it is given. A MAYBE may be @null@. The 'Text' is where the shape
-- sits, the input and the fields below it (@v.badge@, @v.items[]@), for a
-- refusal.
shapeToJsonSchema :: Text -> JsonShape -> StateT (Map Text SchemaType) (Either SchemaRefusal) SchemaType
shapeToJsonSchema path = \case
  JNumber -> pure (SNumber Nothing)
  JString -> pure (SString Nothing)
  JBool -> pure (SBoolean Nothing)
  JDate -> pure (SStringFormat "date" Nothing)
  JTime -> pure (SStringFormat "time" Nothing)
  JDateTime -> pure (SStringFormat "date-time" Nothing)
  -- A type no JSON value can be: a LIST OF it can only be empty, and a MAYBE
  -- of it only null, and it is refused anywhere else.
  JArray (JOpaque named) -> pure (SOpaqueArray (defName named) Nothing)
  JOptional (JOpaque named) -> pure (SOpaqueNull (defName named) Nothing)
  JOpaque named -> lift (Left (refuse path (noFormMessage (defName named))))
  JArray inner -> (`SArray` Nothing) <$> shapeToJsonSchema (path <> "[]") inner
  JOptional inner -> (\s -> SAnyOf [s, SNull] Nothing) <$> shapeToJsonSchema path inner
  JEither left right -> eitherSchema <$> shapeToJsonSchema path left <*> shapeToJsonSchema path right
  JEnum named constructors -> define named (pure (SEnum constructors named.shapeTypeDescription))
  -- A constructor that carries fields is an object with its name as the one
  -- key, {"Card": {"card fee": 2}}, and one that carries none is its name,
  -- "Cash" (the wire-form bench, card J1, option A; HATBOX, Meng,
  -- 2026-11-18). A type that has both is a oneOf of the names and of one object
  -- for each constructor that carries fields (MULLET, Meng, 2026-11-18); one
  -- object for each, with its key required, says that exactly one constructor
  -- is there, which one object with every key optional would not (assumed, not
  -- ruled).
  JTagged named constructors ->
    define named do
      let bare = [c.constructorName | c <- constructors, null c.constructorFields]
      tagged <- for [c | c <- constructors, not (null c.constructorFields)] \c -> do
        props <- traverse property c.constructorFields
        pure (SObject [(c.constructorName, SObject props Nothing, True, Nothing)] Nothing)
      pure $ case [SEnum bare Nothing | not (null bare)] <> tagged of
        [one] -> withDescription named.shapeTypeDescription one
        members -> SOneOf members named.shapeTypeDescription
  JRecord named fields ->
    define named do
      props <- traverse property fields
      pure (SObject props named.shapeTypeDescription)
  -- A record that contains itself refers to its definition. One that contains
  -- itself given a larger type (@Grows OF (LIST OF a)@ in @Grows a@) has a
  -- definition for each size, and no finite schema: past the first, it is an
  -- object, as the service writes it.
  JRecursive named -> do
    let key = defName named
    known <- gets (Map.member key)
    pure (if known then SRef key Nothing else SObject [] Nothing)
 where
  -- A field, with its @desc, and its TYPICALLY as its default: a field with
  -- one may be left out, because the JSON decoders fill it from the DECLARE
  -- (T1b), a payload field's as a record field's (L7, ruled 2026-10-12).
  property f = do
    schema <- shapeToJsonSchema (path <> "." <> f.fieldName) f.fieldShape
    pure (f.fieldName, withDescription f.fieldDescription schema, f.fieldRequired, typicallyToJson =<< f.fieldDefault)

  -- Each declared type is written once. The name is taken before its body is
  -- written, so a type that contains itself refers to itself.
  define named body = do
    let key = defName named
    known <- gets (Map.member key)
    unless known do
      modify' (Map.insert key (SObject [] Nothing))
      schema <- body
      modify' (Map.insert key schema)
    pure (SRef key Nothing)

-- | An EITHER, in the form the encoder writes it: one of @{"LEFT": [v]}@ and
-- @{"RIGHT": [v]}@, the value in an array of one (the wire-form bench, card J3,
-- option B, ruled by Meng on 2026-10-15).
eitherSchema :: SchemaType -> SchemaType -> SchemaType
eitherSchema left right =
  SOneOf
    [ SObject [("LEFT", SArray left Nothing, True, Nothing)] Nothing
    , SObject [("RIGHT", SArray right Nothing, True, Nothing)] Nothing
    ]
    Nothing

-- | The name a declared type has under @$defs@: its own, and for a type with
-- parameters the types it is given, written as they have always been in a key
-- (@Box OF NUMBER@), since each of those has fields of its own. A type it is
-- given that has arguments of its own is written without the brackets that
-- 'L4.Print.prettyLayout' puts round them now (@Box OF LIST OF LIST OF NUMBER@
-- for a @Box@ of @LIST OF (LIST OF NUMBER)@), so that a schema file kept
-- from an earlier version has the keys this writes.
defName :: ShapeName -> Text
defName named = case named.shapeTypeArgs of
  [] -> named.shapeTypeName
  args -> named.shapeTypeName <> " OF " <> Text.intercalate ", " args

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

-- | Two different declarations of one name, both reached from the inputs, are
-- refused, not merged and not renamed: a definition is keyed by the declared
-- name ('defName'), so one schema cannot hold both, and choosing names that
-- keep them apart is a question of identity this generator does not answer.
checkNames :: SchemaContext -> ShapeEnv -> [Type' Resolved] -> Either SchemaRefusal ()
checkNames ctx env tys =
  case Map.toList (Map.filter ((> 1) . length) byName) of
    [] -> Right ()
    collisions -> Left (SchemaRefusal Refused (Text.intercalate " " (map collision collisions)))
 where
  byName :: Map Text [Unique]
  byName =
    Map.fromListWith
      (flip (<>))
      [ (declaredName decl, [u]) | (u, decl) <- Map.toList (reachedDeclarations env tys) ]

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
    , case Map.findWithDefault [] u ctx.ctxSites of
        [] -> "outside any section"
        sections -> "§ " <> Text.intercalate " > " sections
    )

-- | The declarations a list of types reaches through the 'ShapeEnv': the
-- declared types they name, and those named in the fields, constructors,
-- bodies and arguments of those, by 'Unique'.
reachedDeclarations :: ShapeEnv -> [Type' Resolved] -> Map Unique (Declare Resolved)
reachedDeclarations env = foldl' (flip typ) Map.empty
 where
  typ ty acc = case ty of
    TyApp _ name args ->
      let acc' = foldr typ acc args
          u = getUnique name
       in case Map.lookup u env.declared of
            Just d | not (Map.member u acc') -> declaration d (Map.insert u d acc')
            _ -> acc'
    Fun _ args result -> foldr typ (typ result acc) [t | MkOptionallyNamedType _ _ t <- args]
    Forall _ _ inner -> typ inner acc
    _ -> acc

  declaration (MkDeclare _ _ _ body) acc = case body of
    RecordDecl _ _ fields -> foldr typ acc [t | MkTypedName _ _ t _ _ <- fields]
    EnumDecl _ cons -> foldr typ acc [t | MkConDecl _ _ fields <- cons, MkTypedName _ _ t _ _ <- fields]
    SynonymDecl _ t -> typ t acc
    OpaqueDecl _ -> acc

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

withDescription :: Maybe Text -> SchemaType -> SchemaType
withDescription Nothing st = st
withDescription (Just d) st = case st of
  SRef refName _ -> SRef refName (Just d)
  SString _ -> SString (Just d)
  SNumber _ -> SNumber (Just d)
  SInteger _ -> SInteger (Just d)
  SBoolean _ -> SBoolean (Just d)
  SArray items _ -> SArray items (Just d)
  SObject props _ -> SObject props (Just d)
  SOneOf opts _ -> SOneOf opts (Just d)
  SEnum vals _ -> SEnum vals (Just d)
  SConst val _ -> SConst val (Just d)
  SAnyOf opts _ -> SAnyOf opts (Just d)
  SStringFormat fmt _ -> SStringFormat fmt (Just d)
  SOpaqueNull name _ -> SOpaqueNull name (Just d)
  SOpaqueArray name _ -> SOpaqueArray name (Just d)
  SNull -> SNull
