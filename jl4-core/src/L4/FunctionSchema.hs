{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE OverloadedStrings #-}

module L4.FunctionSchema (
  Parameters (..),
  Parameter (..),
  declaresFromModule,
  typeToParameter,
  shapeToParameter,
  uncheckedParameter,
  parametersFromDecide,
  parametersFromDecideWithErrors,
  typicallyToJson,
) where

import Base
import Data.Aeson (FromJSON, ToJSON, (.:), (.:!), (.:?), (.=), (.!=))
import qualified Data.Aeson as Aeson
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Scientific as Scientific
import qualified Data.Text as Text

import L4.Export (extractAssumeParamsWithDefaults, extractImplicitAssumeParams)
import L4.Export.Shape (JsonConstructor (..), JsonField (..), JsonShape (..), ShapeEnv, ShapeName (..), Unsendable, jsonShape, moduleDeclares, shapeEnvFromDeclares)
import L4.TypeSynonym (declaresFromModule, expandSynonyms)
import L4.Syntax
import L4.TypeCheck.Environment
  ( emptyUnique, falseUnique, maybeUnique, nothingUnique, trueUnique
  )
import L4.TypeCheck.Types (CheckErrorWithContext)
import qualified Optics

data Parameters = MkParameters
  { parameterMap :: Map Text Parameter
  , required :: [Text]
  }
  deriving stock (Show, Read, Ord, Eq, Generic)

data Parameter = Parameter
  { parameterType :: !Text
  , parameterAlias :: !(Maybe Text)
  , parameterFormat :: !(Maybe Text) -- Format hint (e.g., "date" for YYYY-MM-DD, "date-time" for ISO 8601)
  , parameterEnum :: ![Text]
  , parameterDescription :: !Text
  , parameterProperties :: !(Maybe (Map Text Parameter)) -- Nested properties for object types
  , parameterPropertyOrder :: !(Maybe [Text]) -- Field order for object types (declaration order when available)
  , parameterItems :: !(Maybe Parameter) -- Array items schema for array types
  , parameterRequired :: !(Maybe [Text]) -- Required field names for nested object types
  , parameterL4Type :: !(Maybe Text) -- L4 user-declared type name (record/enum) when this node came from a DECLARE; serialised as "x-l4-type"
  , parameterDefault :: !(Maybe Aeson.Value) -- TYPICALLY default value, when one was declared and is representable in JSON
  , parameterOneOf :: !(Maybe [Parameter])
  -- ^ For a type with a constructor that carries fields and one that carries
  -- none, the two forms its value takes: the names of those that carry none
  -- (a string enum) and the others tagged (an object, one key each). Only
  -- such a type has it, and then it has no "type" (MULLET, Meng, 2026-11-18).
  }
  deriving stock (Show, Read, Ord, Eq, Generic)

instance ToJSON Parameters where
  toJSON (MkParameters props reqProps) =
    Aeson.object
      [ "type" .= Aeson.String "object"
      , "properties" .= props
      , "required" .= reqProps
      ]

instance FromJSON Parameters where
  parseJSON = Aeson.withObject "Parameters" $ \o -> do
    _ :: Text <- o .: "type"
    props <- o .: "properties"
    reqProps <- o .: "required"
    pure $ MkParameters props reqProps

instance ToJSON Parameter where
  toJSON p =
    Aeson.object $
      (if Text.null p.parameterType then [] else [ "type" .= p.parameterType ])
        ++ (if Text.null p.parameterDescription then [] else ["description" .= p.parameterDescription])
        ++ case p.parameterAlias of
          Nothing -> []
          Just alias -> ["alias" .= alias]
        ++ case p.parameterEnum of
          [] -> []
          enums -> ["enum" .= enums]
        ++ case p.parameterFormat of
          Nothing -> []
          Just fmt -> ["format" .= fmt]
        ++ case p.parameterProperties of
          Nothing -> []
          Just props -> ["properties" .= props]
        ++ case p.parameterPropertyOrder of
          Nothing -> []
          Just ord -> ["propertyOrder" .= ord]
        ++ case p.parameterItems of
          Nothing -> []
          Just items -> ["items" .= items]
        ++ case p.parameterRequired of
          Nothing -> []
          Just req -> ["required" .= req]
        ++ case p.parameterL4Type of
          Nothing -> []
          Just l4ty -> ["x-l4-type" .= l4ty]
        ++ case p.parameterDefault of
          Nothing -> []
          Just def -> ["default" .= def]
        ++ case p.parameterOneOf of
          Nothing -> []
          Just members -> ["oneOf" .= members]

instance FromJSON Parameter where
  parseJSON = Aeson.withObject "Parameter" $ \p ->
    Parameter
      <$> p .:? "type" .!= ""
      <*> p .:? "alias"
      <*> p .:? "format"
      <*> p .:? "enum" .!= []
      <*> p .:? "description" .!= ""
      <*> p .:? "properties"
      <*> p .:? "propertyOrder"
      <*> p .:? "items"
      <*> p .:? "required"
      <*> p .:? "x-l4-type"
      -- `.:!`, not `.:?`: an explicit null is the default NOTHING (a MAYBE
      -- input), a default like any other. `.:?` reads it as no default, so a
      -- schema read back from the metadata cache would lose it and a changed
      -- NOTHING default would go unreported on redeploy.
      <*> p .:! "default"
      <*> p .:? "oneOf"

-- | The schema of an input or a result: the shape the export check gives its
-- type ('jsonShape'), written out as a 'Parameter'. So an @\@export@ that the
-- check accepts is described as the check sees it, and a type the check gives
-- no shape has no schema: 'Left' says why.
typeToParameter :: ShapeEnv -> Type' Resolved -> Either Unsendable Parameter
typeToParameter env ty = shapeToParameter <$> jsonShape env ty

-- | What a 'Parameter' is for an input the export check did not look at, and
-- that 'typeToParameter' has no schema for: an untyped GIVEN, an input read
-- from a name the module never declared, or a rule that is not exported.
uncheckedParameter :: Parameter
uncheckedParameter = emptyParam "object"

-- | A shape, written out as a 'Parameter'. A 'Parameter' cannot say @null@, so a
-- MAYBE is its inner type, and a record's field that is a MAYBE is not in its
-- @required@. A record is written out on every path to it, and one that is
-- being written out already is its name only.
shapeToParameter :: JsonShape -> Parameter
shapeToParameter = \case
  JNumber -> emptyParam "number"
  JString -> emptyParam "string"
  JBool -> emptyParam "boolean"
  JDate -> (emptyParam "string") {parameterFormat = Just "date"}
  JTime -> (emptyParam "string") {parameterFormat = Just "time"}
  JDateTime -> (emptyParam "string") {parameterFormat = Just "date-time"}
  JEnum named constructors ->
    (emptyParam "string")
      { parameterDescription = Maybe.fromMaybe "" named.shapeTypeDescription
      , parameterEnum = constructors
      , parameterL4Type = Just named.shapeTypeName
      }
  JRecord named fields ->
    (emptyParam "object")
      { parameterDescription = Maybe.fromMaybe "" named.shapeTypeDescription
      , parameterProperties =
          Just $ Map.fromList
            [ (f.fieldName, fieldParam f)
            | f <- fields
            ]
      , parameterPropertyOrder = Just [f.fieldName | f <- fields]
      , parameterRequired = Just [f.fieldName | f <- fields, f.fieldRequired]
      , parameterL4Type = Just named.shapeTypeName
      }
  -- A constructor that carries fields is tagged, {"Card": {"card fee": 2}},
  -- and one that carries none is its name, "Cash" (wire-form card J1, option
  -- A; HATBOX, Meng, 2026-11-18). A type whose constructors all carry fields is
  -- that object alone, one key for each, none required; one that has both is a
  -- oneOf of the names and that object (MULLET, Meng, 2026-11-18). That the
  -- object holds exactly one key is not said, as for an EITHER. It has no
  -- @required@, where a record always has one, and that is how the service's
  -- compatibility gate tells its keys, which are alternatives, from a record's
  -- fields ('Compatibility.isAlternatives' in jl4-service): do not give it one.
  JTagged named constructors ->
    let bare = [c.constructorName | c <- constructors, null c.constructorFields]
        withFields = [c | c <- constructors, not (null c.constructorFields)]
        names = (emptyParam "string") {parameterEnum = bare}
        tagged =
          (emptyParam "object")
            { parameterProperties = Just (Map.fromList [(c.constructorName, recordParam c.constructorFields) | c <- withFields])
            , parameterPropertyOrder = Just [c.constructorName | c <- withFields]
            }
        described q =
          q
            { parameterDescription = Maybe.fromMaybe "" named.shapeTypeDescription
            , parameterL4Type = Just named.shapeTypeName
            }
     in described $
          if null bare
            then tagged
            else (emptyParam "") {parameterOneOf = Just [names, tagged]}
  -- Expansion stops here, to keep the schema finite; the name still lets a
  -- client render the value as @TypeName WITH …@.
  JRecursive named -> (emptyParam "object") {parameterL4Type = Just named.shapeTypeName}
  JArray inner -> (emptyParam "array") {parameterItems = Just (shapeToParameter inner)}
  JOptional inner -> shapeToParameter inner
  JEither left right -> eitherParameter (shapeToParameter left) (shapeToParameter right)
  -- An opaque type has no JSON shape: no fields, no constructors, no
  -- primitive image. A @DECLARE T@ with no body and an @ASSUME T IS A TYPE@
  -- name publish the same parameter, an object, as they did before the
  -- schema was read from 'jsonShape'.
  JOpaque _ -> emptyParam "object"
 where
  -- A field, with its @desc and its TYPICALLY default (T1b).
  fieldParam f = addDefault f.fieldDefault (addDesc f.fieldDescription (shapeToParameter f.fieldShape))
  -- A constructor's fields, as a record's are written.
  recordParam fields =
    (emptyParam "object")
      { parameterProperties =
          Just $ Map.fromList
            [ (f.fieldName, fieldParam f)
            | f <- fields
            ]
      , parameterPropertyOrder = Just [f.fieldName | f <- fields]
      , parameterRequired = Just [f.fieldName | f <- fields, f.fieldRequired]
      }
  addDesc :: Maybe Text -> Parameter -> Parameter
  addDesc Nothing p = p
  addDesc (Just d) p = p {parameterDescription = d}
  addDefault :: Maybe (Expr Resolved) -> Parameter -> Parameter
  addDefault mTypically p = case typicallyToJson =<< mTypically of
    Nothing -> p
    Just v -> p {parameterDefault = Just v}

-- | An EITHER, in the form the encoder writes it: @{"LEFT": [v]}@ or
-- @{"RIGHT": [v]}@, the value in an array of one (the wire-form bench, card J3,
-- option B, ruled by Meng on 2026-10-15). A 'Parameter' has no @oneOf@, and
-- adding one would change the format of the schemas the service stores, so this
-- is an object with both keys, neither required: that it holds exactly one of
-- them is not said.
eitherParameter :: Parameter -> Parameter -> Parameter
eitherParameter left right =
  (emptyParam "object")
    { parameterProperties = Just (Map.fromList [("LEFT", side left), ("RIGHT", side right)])
    , parameterPropertyOrder = Just ["LEFT", "RIGHT"]
    }
 where
  side p = (emptyParam "array") {parameterItems = Just p}

emptyParam :: Text -> Parameter
emptyParam t =
  Parameter
    { parameterType = t
    , parameterAlias = Nothing
    , parameterFormat = Nothing
    , parameterEnum = []
    , parameterDescription = ""
    , parameterProperties = Nothing
    , parameterPropertyOrder = Nothing
    , parameterItems = Nothing
    , parameterRequired = Nothing
    , parameterL4Type = Nothing
    , parameterDefault = Nothing
    , parameterOneOf = Nothing
    }

parametersFromDecide :: Module Resolved -> Decide Resolved -> Parameters
parametersFromDecide resolvedModule decide =
  parametersFromDecideWithErrors resolvedModule decide []

-- | Extract parameters from a DECIDE, including implicit ASSUMEs from type errors.
-- When a variable is used without an explicit ASSUME declaration, but its type
-- can be inferred (e.g., from usage like `temperature + 0`), the type checker
-- records an OutOfScopeError with the inferred type. If that type is fully
-- resolved (no inference variables), we treat it as an implicit ASSUME.
parametersFromDecideWithErrors
  :: Module Resolved
  -> Decide Resolved
  -> [CheckErrorWithContext]
  -> Parameters
parametersFromDecideWithErrors resolvedModule decide@(MkDecide _ (MkTypeSig _ (MkGivenSig _ names) _) _ _) errors =
  let
    declares = declaresFromModule resolvedModule
    env = shapeEnvFromDeclares (moduleDeclares resolvedModule) Map.empty
    -- Any DECIDE, exported or not, so one the export check never looked at.
    schemaOf ty = either (const uncheckedParameter) id (typeToParameter env ty)
    mkOne (MkOptionallyTypedName ann resolved mType mTypically) =
      let
        base =
          maybe uncheckedParameter schemaOf mType
        desc = Maybe.fromMaybe "" (fmap getDesc (ann Optics.^. annDesc))
       in
        (resolvedNameText resolved, base {parameterDescription = desc, parameterAlias = Nothing, parameterDefault = typicallyToJson =<< mTypically})

    -- Extract explicit ASSUME params that this function references
    assumeParams = extractAssumeParamsWithDefaults resolvedModule decide

    -- Extract implicit ASSUME params from OutOfScopeError with resolved types
    implicitParams = extractImplicitAssumeParams errors

    -- An ASSUME's own @desc (mirroring the GIVEN treatment above: the
    -- param's annotation, or blank — never the type's description).
    mkAssumeParam (name, ty, mTypically, mDesc) =
      let base = schemaOf ty
      in (name, base {parameterDescription = Maybe.fromMaybe "" mDesc, parameterAlias = Nothing, parameterDefault = typicallyToJson =<< mTypically})

    givenParamList = map mkOne names
    givenNames = map fst givenParamList
    -- Required as the service publishes it ('L4.Export.isRequiredInput'): an
    -- input with a MAYBE type or a default a request may omit is not.
    requiredGivenParams =
      [ resolvedNameText resolved
      | MkOptionallyTypedName _ resolved mType mTypically <- names
      , not (isMaybeType (expandSynonyms declares <$> mType))
      , Maybe.isNothing mTypically
      ]
    assumeParamList = map mkAssumeParam assumeParams
    -- a section GIVEN with a default ('extractAssumeParamsWithDefaults' gives
    -- a default for no other ASSUME) may be omitted
    defaultedAssumes = [ n | (n, _, Just _, _) <- assumeParams ]
    implicitParamList = map (\ (n, ty) -> mkAssumeParam (n, ty, Nothing, Nothing)) implicitParams

    -- Combine all params, avoiding duplicates (explicit ASSUMEs take precedence)
    allAssumeParams = assumeParamList <> filter (\(n, _) -> n `notElem` map fst assumeParamList) implicitParamList
    -- A read ASSUME spelled like a GIVEN is reported by the type checker
    -- ('L4.Export.validateExportInputs', @ExportAssumeNameClash@). Here the
    -- GIVEN keeps the property: 'Map.fromList' would otherwise let the
    -- ASSUME silently overwrite it (last wins) while `required` listed the
    -- name twice.
    distinctAssumeParams = filter (\(n, _) -> n `notElem` givenNames) allAssumeParams
   in
    MkParameters
      { parameterMap = Map.fromList (givenParamList <> distinctAssumeParams)
      , required = requiredGivenParams
          <> [ n | (n, _) <- distinctAssumeParams, n `notElem` defaultedAssumes ]
      }

-- | Convert a TYPICALLY default value to a JSON value for the function schema.
-- A default is a literal ('L4.TypeCheck.isTypicallyLiteral'): a number, a
-- string, or a nullary constructor. TRUE and FALSE are JSON booleans, NOTHING
-- is null, EMPTY (the empty list) is the empty array, and any other nullary
-- constructor is an enum value, which the wire spells as its name. Anything
-- else yields Nothing (no "default" key emitted).
typicallyToJson :: Expr Resolved -> Maybe Aeson.Value
typicallyToJson = \case
  Lit _ (NumericLit _ r) -> Just (Aeson.Number (Scientific.fromFloatDigits (fromRational r :: Double)))
  Lit _ (StringLit _ t) -> Just (Aeson.String t)
  App _ r [] -> Just (nullaryToJson r)
  _ -> Nothing
 where
  nullaryToJson r
    | getUnique r == trueUnique = Aeson.Bool True
    | getUnique r == falseUnique = Aeson.Bool False
    | getUnique r == nothingUnique = Aeson.Null
    -- an array input's default: the constructor's own name would publish the
    -- text "EMPTY" as the default of a list
    | getUnique r == emptyUnique = Aeson.Array mempty
    -- the constructor's own name, as a request spells the value: a
    -- section-qualified reference (`Light`.Red) is still "Red"
    | otherwise = Aeson.String (unqualifiedRawNameToText (rawName (getActual r)))

-- | Check if a type annotation is MAYBE (i.e., the parameter is optional).
isMaybeType :: Maybe (Type' Resolved) -> Bool
isMaybeType (Just (TyApp _ name [_inner])) = getUnique name == maybeUnique
isMaybeType _ = False

resolvedNameText :: Resolved -> Text
resolvedNameText =
  rawNameToText . rawName . getActual
