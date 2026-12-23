{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}
-- | Both schema generators decide from the resolved type, not from its name: a
-- type named like a builtin, declared here or imported, is that type. Both
-- render the shape the export check gives it ('L4.Export.Shape.jsonShape').
module SchemaBuiltinNameSpec (spec) where

import Control.Monad (forM_)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Aeson.Key as Key
import Test.Hspec

import L4.API.VirtualFS (checkWithImports, emptyVFS, vfsFromList)
import L4.Export (ExportedFunction(..), ExportedParam(..), getExportedFunctions)
import L4.Export.Shape (ShapeEnv, moduleDeclares, shapeEnvFromDeclares)
import L4.FunctionSchema (Parameter(..), typeToParameter)
import L4.Import.Resolution (ResolvedImport(..), TypeCheckWithDepsResult(..))
import L4.JsonSchema
  ( JsonSchema(..), RefusalKind(..), SchemaContext(..), SchemaRefusal(..), SchemaType(..)
  , danglingRefs, danglingRefsInJson, generateJsonSchema, internalRefusal, schemaContextFor
  )
import L4.Syntax (Type'(..), getUnique)
import L4.TypeCheck.Types (CheckResult(..))

library :: Text
library = Text.unlines
  [ "DECLARE Text HAS body IS A NUMBER"
  , "DECLARE Time IS ONE OF Morning, Evening"
  ]

importing :: Text
importing = Text.unlines
  [ "IMPORT lib"
  , ""
  , "@export default uses types named like builtins"
  , "GIVEN t IS A Text"
  , "      tm IS A Time"
  , "      d IS A DATE"
  , "GIVETH A NUMBER"
  , "f t tm d MEANS t's body"
  ]

declaring :: Text
declaring = Text.unlines
  [ "DECLARE Text HAS body IS A NUMBER"
  , "DECLARE Date HAS day IS A NUMBER"
  , "DECLARE Time IS ONE OF Morning, Evening"
  , ""
  , "@export default uses types named like builtins"
  , "GIVEN t IS A Text"
  , "      da IS A Date"
  , "      tm IS A Time"
  , "      n IS A NUMBER"
  , "      s IS A STRING"
  , "      b IS A BOOLEAN"
  , "      d IS A DATE"
  , "      ti IS A TIME"
  , "      dt IS A DATETIME"
  , "GIVETH A NUMBER"
  , "f t da tm n s b d ti dt MEANS t's body"
  ]

-- | Record fields typed with a module's own one-argument @Optional@ and
-- @maybe@, and with the prelude's @MAYBE@. Only the last is the builtin.
optionals :: Text
optionals = Text.unlines
  [ "DECLARE Optional a IS ONE OF Absent, Present HAS value IS A a"
  , "DECLARE maybe a HAS v IS A a"
  , "DECLARE Holder HAS"
  , "  o IS AN Optional NUMBER"
  , "  m IS A MAYBE NUMBER"
  , "  w IS A maybe NUMBER"
  , ""
  , "@export default reads a holder"
  , "GIVEN h IS A Holder"
  , "GIVETH A NUMBER"
  , "f h MEANS 1"
  ]

-- | The names of 'optionals', on types that take no parameter. A type a module
-- calls @Optional@ or @maybe@ is that type and not MAYBE, so a field of it is
-- required and cannot be null; only the builtin MAYBE can.
bare :: Text
bare = Text.unlines
  [ "DECLARE Optional IS ONE OF Absent, Present"
  , "DECLARE maybe HAS v IS A NUMBER"
  , "DECLARE Holder HAS"
  , "  o IS AN Optional"
  , "  m IS A MAYBE NUMBER"
  , "  w IS A maybe"
  , ""
  , "@export default reads a holder"
  , "GIVEN h IS A Holder"
  , "GIVETH A NUMBER"
  , "f h MEANS 1"
  ]

-- | Synonyms for MAYBE, with and without an argument, and for LIST, as a
-- record field and as an input. The decoder expands each
-- ('L4.EvaluateLazy.Machine.expandTypeSynonyms'): `ok/schema-synonym-shapes.l4`
-- pins that it accepts null and omission for the first two.
synonyms :: Text
synonyms = Text.unlines
  [ "DECLARE Optional OF a IS A MAYBE a"
  , "DECLARE List OF a IS A LIST OF a"
  , "DECLARE OptNum IS A MAYBE NUMBER"
  , "DECLARE Holder HAS"
  , "  o IS AN Optional NUMBER"
  , "  p IS AN OptNum"
  , "  xs IS A List NUMBER"
  , "  n IS A NUMBER"
  , ""
  , "@export default reads a holder"
  , "GIVEN h IS A Holder"
  , "      extra IS AN Optional NUMBER"
  , "GIVETH A NUMBER"
  , "total h extra MEANS h's n"
  ]

-- | Types the export check accepts that the generators used to describe on
-- their own: an EITHER, a type with parameters used at two types, and a
-- constructor that carries fields.
shapes :: Text
shapes = Text.unlines
  [ "DECLARE Box a HAS"
  , "  @desc What is in the box"
  , "  contents IS AN a"
  , "@desc A shape that carries its size"
  , "DECLARE Figure IS ONE OF Dot, Circle HAS radius IS A NUMBER"
  , ""
  , "@export default takes what the check accepts"
  , "GIVEN e IS AN EITHER STRING NUMBER"
  , "      nb IS A Box NUMBER"
  , "      sb IS A Box STRING"
  , "      f IS A Figure"
  , "GIVETH A NUMBER"
  , "g e nb sb f MEANS 1"
  ]

-- | A type with a parameter, given a type that has arguments of its own.
nestedArgument :: Text
nestedArgument = Text.unlines
  [ "DECLARE Box a HAS contents IS AN a"
  , ""
  , "@export default takes a box of a list of lists"
  , "GIVEN b IS A Box OF (LIST OF (LIST OF NUMBER))"
  , "GIVETH A NUMBER"
  , "f b MEANS 1"
  ]

-- | Synonyms for MAYBE twenty deep, without an argument and with one.
chain :: Text
chain = Text.unlines $
  [ "DECLARE S" <> n k <> " IS AN S" <> n (k + 1) | k <- [1 .. 19 :: Int] ]
  <> [ "DECLARE S20 IS A MAYBE NUMBER" ]
  <> [ "DECLARE A" <> n k <> " OF a IS AN A" <> n (k + 1) <> " a" | k <- [1 .. 19 :: Int] ]
  <> [ "DECLARE A20 OF a IS A MAYBE a"
     , "DECLARE Holder HAS"
     , "  s IS AN S1"
     , "  t IS AN A1 NUMBER"
     , "  n IS A NUMBER"
     , ""
     , "@export default reads a holder"
     , "GIVEN h IS A Holder"
     , "      x IS AN A1 NUMBER"
     , "      y IS AN S1"
     , "GIVETH A NUMBER"
     , "f h x y MEANS h's n"
     ]
 where
  n = Text.pack . show

-- | One type, reached by a section qualifier and by the section's @AKA@ alias.
qualified :: Text
qualified = Text.unlines
  [ "§ Alpha AKA al"
  , "DECLARE Vehicle HAS seats IS A NUMBER"
  , ""
  , "§ Beta"
  , "@export default writes a vehicle two ways"
  , "GIVEN v IS A `Alpha`.Vehicle"
  , "      w IS AN al.Vehicle"
  , "GIVETH A NUMBER"
  , "f v w MEANS v's seats PLUS w's seats"
  ]

-- | A synonym for MAYBE, declared in a module the export's module imports.
optionalLib, usingOptional :: Text
optionalLib = Text.unlines
  [ "DECLARE OptNum IS A MAYBE NUMBER"
  , "DECLARE Holder HAS"
  , "  o IS AN OptNum"
  , "  n IS A NUMBER"
  ]
usingOptional = Text.unlines
  [ "IMPORT lib"
  , ""
  , "@export default reads a holder and an optional number"
  , "GIVEN h IS A Holder"
  , "      x IS AN OptNum"
  , "GIVETH A NUMBER"
  , "f h x MEANS h's n"
  ]

-- | Two modules that each declare @Vehicle@, each used bare inside its own.
alphaLib, betaLib :: Text
alphaLib = Text.unlines
  [ "DECLARE Vehicle HAS seats IS A NUMBER"
  , "DECLARE Garage HAS vehicle IS A Vehicle"
  ]
betaLib = Text.unlines
  [ "DECLARE Vehicle HAS wheels IS A NUMBER"
  , "DECLARE Depot HAS vehicle IS A Vehicle"
  ]

-- | The same, in modules whose names have a space and a non-ASCII letter.
bothVehiclesAbroad :: Text
bothVehiclesAbroad = Text.unlines
  [ "IMPORT `two Länder`"
  , "IMPORT `Österreich`"
  , ""
  , "@export default reaches two different Vehicles"
  , "GIVEN g IS A Garage"
  , "      d IS A Depot"
  , "GIVETH A NUMBER"
  , "f g d MEANS 1"
  ]

-- | The export reaches both of them.
bothVehicles :: Text
bothVehicles = Text.unlines
  [ "IMPORT alpha"
  , "IMPORT beta"
  , ""
  , "@export default reaches two different Vehicles"
  , "GIVEN g IS A Garage"
  , "      d IS A Depot"
  , "GIVETH A NUMBER"
  , "f g d MEANS 1"
  ]

-- | The export reaches only one of them.
oneVehicle :: Text
oneVehicle = Text.unlines
  [ "IMPORT alpha"
  , "IMPORT beta"
  , ""
  , "@export default reaches one Vehicle"
  , "GIVEN g IS A Garage"
  , "GIVETH A NUMBER"
  , "f g MEANS 1"
  ]

-- | Two different @Vehicle@s in two sections of one file.
twoSections :: Text
twoSections = Text.unlines
  [ "§ First"
  , "DECLARE Vehicle HAS seats IS A NUMBER"
  , "DECLARE Garage HAS vehicle IS A Vehicle"
  , ""
  , "§ Second"
  , "DECLARE Vehicle HAS wheels IS A NUMBER"
  , "DECLARE Depot HAS vehicle IS A Vehicle"
  , ""
  , "§ Third"
  , "@export default reaches two different Vehicles"
  , "GIVEN g IS A Garage"
  , "      d IS A Depot"
  , "GIVETH A NUMBER"
  , "f g d MEANS 1"
  ]

-- | A type that reaches another through a module that is not imported by the
-- export's own module.
wheelLib, carLib, driving :: Text
wheelLib = Text.unlines
  [ "DECLARE Wheel HAS size IS A NUMBER"
  ]
carLib = Text.unlines
  [ "IMPORT wheel"
  , "DECLARE Car HAS wheel IS A Wheel"
  ]
driving = Text.unlines
  [ "IMPORT car"
  , ""
  , "@export default drives a car"
  , "GIVEN c IS A Car"
  , "GIVETH A NUMBER"
  , "f c MEANS 1"
  ]

-- | One input of the given type, over the given lines.
inputOf :: [Text] -> Text -> Text
inputOf declarations ty = Text.unlines $
  declarations
    <> [ ""
       , "@export default reads one input"
       , "GIVEN x IS " <> ty
       , "GIVETH A NUMBER"
       , "f x MEANS 1"
       ]

-- | The two spellings of a type with no JSON form.
opaqueSpellings :: [(String, Text)]
opaqueSpellings =
  [ ("a bodiless DECLARE", "DECLARE Widget")
  , ("ASSUME Widget IS A TYPE", "ASSUME Widget IS A TYPE")
  ]

-- | A type with no JSON form, as a record's required field, and then as the
-- element of a list and of a MAYBE.
withWidget :: Text -> Text
withWidget declaration = Text.unlines
  [ declaration
  , "DECLARE Holder HAS w IS A Widget"
  , ""
  , "@export default reads three inputs that no JSON value can fill, or can only leave out"
  , "GIVEN m IS A MAYBE Widget"
  , "      ws IS A LIST OF Widget"
  , "      mh IS A MAYBE Holder"
  , "      mws IS A MAYBE (LIST OF Widget)"
  , "      wms IS A LIST OF (MAYBE Widget)"
  , "GIVETH A NUMBER"
  , "f m ws mh mws wms MEANS 1"
  ]

-- | A type in a section with an alias, used by the section's name and by its alias.
sectioned :: Text -> Text
sectioned declaration = Text.unlines
  [ "§ Alpha AKA al"
  , declaration
  , ""
  , "§ Beta"
  , "@export default reads the type by its section and by its alias"
  , "GIVEN m IS A MAYBE `Alpha`.Widget"
  , "      n IS A LIST OF al.Widget"
  , "GIVETH A NUMBER"
  , "f m n MEANS 1"
  ]

-- | The same type as a required input, written with the alias.
sectionedRequired :: Text -> Text
sectionedRequired declaration = Text.unlines
  [ "§ Alpha AKA al"
  , declaration
  , ""
  , "§ Beta"
  , "@export default reads the type by its alias"
  , "GIVEN x IS A al.Widget"
  , "GIVETH A NUMBER"
  , "f x MEANS 1"
  ]

-- | Types with no JSON form, in a module the export's module imports, under
-- nested sections that have aliases.
nestedLib, usingNested :: Text
nestedLib = Text.unlines
  [ "§ Outer AKA o"
  , "§§ Inner AKA i"
  , "DECLARE Widget"
  , "ASSUME Gizmo IS A TYPE"
  ]
usingNested = Text.unlines
  [ "IMPORT lib"
  , ""
  , "@export default reads the types by every spelling there is"
  , "GIVEN a IS A MAYBE Widget"
  , "      b IS A MAYBE `Outer`.`Inner`.Widget"
  , "      c IS A MAYBE o.i.Widget"
  , "      d IS A MAYBE Gizmo"
  , "      e IS A LIST OF `Outer`.`Inner`.Gizmo"
  , "GIVETH A NUMBER"
  , "f a b c d e MEANS 1"
  ]

-- | A record that contains itself.
selfContaining :: Text
selfContaining = Text.unlines
  [ "DECLARE Loop HAS"
  , "  next IS A Loop"
  , "  n IS A NUMBER"
  , ""
  , "@export default reads a loop"
  , "GIVEN x IS A Loop"
  , "GIVETH A NUMBER"
  , "f x MEANS 1"
  ]

-- | Two records that contain each other, one of them through a MAYBE.
mutuallyContaining :: Text
mutuallyContaining = Text.unlines
  [ "DECLARE Ping HAS"
  , "  pong IS A MAYBE Pong"
  , "DECLARE Pong HAS"
  , "  ping IS A Ping"
  , ""
  , "@export default reads a ping"
  , "GIVEN x IS A Ping"
  , "GIVETH A NUMBER"
  , "f x MEANS 1"
  ]

-- | Records that contain themselves or each other, and need a type with no JSON form.
loopsThatNeedAWidget :: Text -> Text
loopsThatNeedAWidget ty = Text.unlines
  [ "DECLARE Widget"
  , "DECLARE Node HAS"
  , "  next IS A Node"
  , "  w IS A Widget"
  , "DECLARE Left HAS"
  , "  right IS A Right"
  , "  w IS A Widget"
  , "DECLARE Right HAS"
  , "  left IS A Left"
  , ""
  , "@export default reads one input"
  , "GIVEN x IS " <> ty
  , "GIVETH A NUMBER"
  , "f x MEANS 1"
  ]

-- | Names that need escaping in a pointer.
oddNames :: Text
oddNames = Text.unlines
  [ "DECLARE `Rate %` HAS v IS A NUMBER"
  , "DECLARE `Item #` HAS v IS A NUMBER"
  , "DECLARE `a/b~c` HAS v IS A NUMBER"
  , ""
  , "@export default reads three odd names"
  , "GIVEN p IS A `Rate %`"
  , "      q IS AN `Item #`"
  , "      r IS AN `a/b~c`"
  , "GIVETH A NUMBER"
  , "f p q r MEANS 1"
  ]

checked :: [(Text, Text)] -> Text -> TypeCheckWithDepsResult
checked files source =
  case checkWithImports (if null files then emptyVFS else vfsFromList files) source of
    Left errs -> error (show errs)
    Right r -> r

export :: TypeCheckWithDepsResult -> ExportedFunction
export r = case getExportedFunctions r.tcdModule of
  e : _ -> e
  [] -> error "no @export"

-- | What the export check reads types from: the declarations of the module and
-- of the modules it imports. Both generators render the shape it gives.
shapeEnv :: TypeCheckWithDepsResult -> ShapeEnv
shapeEnv r =
  shapeEnvFromDeclares
    (foldMap moduleDeclares (r.tcdModule : map (\i -> i.riTypeChecked.program) r.tcdResolvedImports))
    r.tcdEntityInfo

-- | What the service publishes for one input (jl4-service Compiler.hs).
parameter :: TypeCheckWithDepsResult -> Text -> Parameter
parameter r name =
  case [ p.paramType | p <- (export r).exportParams, p.paramName == name ] of
    Just ty : _ -> either (error . show) id (typeToParameter (shapeEnv r) ty)
    _ -> error ("no typed parameter " <> show name)

-- | The context @jl4-schema@ builds: every declaration of the module and of the
-- modules it imports, by unique.
contextOf :: TypeCheckWithDepsResult -> SchemaContext
contextOf r = schemaContextFor r.tcdModule (map (\i -> i.riTypeChecked.program) r.tcdResolvedImports)

-- | What @jl4-schema@ makes of the export: a schema, or the reason it refuses.
generated :: TypeCheckWithDepsResult -> Either SchemaRefusal JsonSchema
generated r = generateJsonSchema (contextOf r) (shapeEnv r) (export r)

-- | The schema, for an export that is not refused.
schemaOf :: TypeCheckWithDepsResult -> JsonSchema
schemaOf r = case generated r of
  Right schema -> schema
  Left refusal -> error ("refused: " <> Text.unpack refusal.message)

-- | Why @jl4-schema@ refuses the export, for one that is refused.
refusalOf :: TypeCheckWithDepsResult -> Text
refusalOf r = case generated r of
  Left refusal -> refusal.message
  Right schema -> error ("not refused: " <> show (Aeson.toJSON schema))

-- | Whose fault the refusal is.
refusalKindOf :: TypeCheckWithDepsResult -> RefusalKind
refusalKindOf r = case generated r of
  Left refusal -> refusal.kind
  Right schema -> error ("not refused: " <> show (Aeson.toJSON schema))

-- | What @jl4-schema@ writes for one input of the export.
jsonProperty :: TypeCheckWithDepsResult -> Text -> Aeson.Value
jsonProperty r name =
  case Aeson.toJSON (schemaOf r) of
    Aeson.Object top
      | Just (Aeson.Object props) <- KeyMap.lookup "properties" top
      , Just v <- KeyMap.lookup (Key.fromText name) props -> v
    other -> error ("no property " <> show name <> " in " <> show other)

-- | What @jl4-schema@ writes for a definition in @$defs@.
jsonDefinition :: TypeCheckWithDepsResult -> Text -> Aeson.Object
jsonDefinition r name =
  case Aeson.toJSON (schemaOf r) of
    Aeson.Object top
      | Just (Aeson.Object defs) <- KeyMap.lookup "$defs" top
      , Just (Aeson.Object d) <- KeyMap.lookup (Key.fromText name) defs -> d
    other -> error ("no definition " <> show name <> " in " <> show other)

-- | The keys of @$defs@.
definitionNames :: TypeCheckWithDepsResult -> [Text]
definitionNames r = Map.keys (schemaOf r).schemaDefs

-- | Can a value that this schema describes be null? A reference is followed
-- into the definitions of the schema it is in.
nullable :: TypeCheckWithDepsResult -> Aeson.Value -> Bool
nullable r = \ case
  Aeson.Object o
    | Just (Aeson.Array opts) <- KeyMap.lookup "anyOf" o -> any (nullable r) opts
    | Just (Aeson.String "null") <- KeyMap.lookup "type" o -> True
    | Just (Aeson.String ref) <- KeyMap.lookup "$ref" o
    , Just name <- Text.stripPrefix "#/$defs/" ref -> nullable r (Aeson.Object (jsonDefinition r name))
  _ -> False

-- | The required fields of a definition, and the field schemas.
requiredAndFields :: TypeCheckWithDepsResult -> Text -> ([Text], Text -> Aeson.Value)
requiredAndFields r name =
  let d = jsonDefinition r name
      props = case KeyMap.lookup "properties" d of
        Just (Aeson.Object ps) -> ps
        _ -> error "no properties"
      required = case KeyMap.lookup "required" d of
        Just (Aeson.Array rs) -> [ t | Aeson.String t <- foldr (:) [] rs ]
        _ -> []
      field n = case KeyMap.lookup (Key.fromText n) props of
        Just v -> v
        Nothing -> error ("no field " <> show n)
   in (required, field)

jsonType :: Text -> [(Aeson.Key, Aeson.Value)]
jsonType t = [("type", Aeson.String t)]

spec :: Spec
spec = describe "a type named like a builtin" $ do
  describe "L4.FunctionSchema (the service, the LSP, MLIR)" $ do
    it "a declared record is the record" $ do
      let p = parameter (checked [] declaring) "t"
      p.parameterType `shouldBe` "object"
      fmap Map.keys p.parameterProperties `shouldBe` Just ["body"]
      p.parameterFormat `shouldBe` Nothing

    it "a declared record named Date has no date format" $ do
      let p = parameter (checked [] declaring) "da"
      p.parameterType `shouldBe` "object"
      p.parameterFormat `shouldBe` Nothing

    it "a declared enum named Time lists its values" $ do
      let p = parameter (checked [] declaring) "tm"
      p.parameterFormat `shouldBe` Nothing
      p.parameterEnum `shouldBe` ["Morning", "Evening"]

    it "an imported record is the record" $ do
      let p = parameter (checked [("lib", library)] importing) "t"
      p.parameterType `shouldBe` "object"
      fmap Map.keys p.parameterProperties `shouldBe` Just ["body"]

    it "an imported enum named Time lists its values" $ do
      let p = parameter (checked [("lib", library)] importing) "tm"
      p.parameterFormat `shouldBe` Nothing
      p.parameterEnum `shouldBe` ["Morning", "Evening"]

    it "the builtins are still JSON primitives" $ do
      let r = checked [] declaring
          shape n = let p = parameter r n in (p.parameterType, p.parameterFormat)
      shape "n"  `shouldBe` ("number", Nothing)
      shape "s"  `shouldBe` ("string", Nothing)
      shape "b"  `shouldBe` ("boolean", Nothing)
      shape "d"  `shouldBe` ("string", Just "date")
      shape "ti" `shouldBe` ("string", Just "time")
      shape "dt" `shouldBe` ("string", Just "date-time")

  describe "L4.JsonSchema (jl4-schema)" $ do
    it "a declared type is a reference to its definition" $ do
      let r = checked [] declaring
      jsonProperty r "t"  `shouldBe` Aeson.object [("$ref", "#/$defs/Text")]
      jsonProperty r "da" `shouldBe` Aeson.object [("$ref", "#/$defs/Date")]
      jsonProperty r "tm" `shouldBe` Aeson.object [("$ref", "#/$defs/Time")]

    -- It used to be a dangling reference, because jl4-schema's context held
    -- only the module's own declarations. A false primitive would have been
    -- worse; now the definition is there.
    it "an imported type is a reference, never a primitive, and its definition is written" $ do
      let r = checked [("lib", library)] importing
      jsonProperty r "t"  `shouldBe` Aeson.object [("$ref", "#/$defs/Text")]
      jsonProperty r "tm" `shouldBe` Aeson.object [("$ref", "#/$defs/Time")]
      Aeson.Object (jsonDefinition r "Text") `shouldBe` Aeson.object
        [ ("type", "object")
        , ("properties", Aeson.object [("body", Aeson.object (jsonType "number"))])
        , ("required", Aeson.toJSON ["body" :: Text])
        ]
      Aeson.Object (jsonDefinition r "Time") `shouldBe` Aeson.object
        [ ("type", "string")
        , ("enum", Aeson.toJSON ["Morning", "Evening" :: Text])
        ]
      definitionNames r `shouldBe` ["Text", "Time"]
      danglingRefs (schemaOf r) `shouldBe` []

    it "the builtins are still JSON primitives" $ do
      let r = checked [] declaring
          withFormat f = Aeson.object [("format", Aeson.String f), ("type", "string")]
      jsonProperty r "n"  `shouldBe` Aeson.object (jsonType "number")
      jsonProperty r "s"  `shouldBe` Aeson.object (jsonType "string")
      jsonProperty r "b"  `shouldBe` Aeson.object (jsonType "boolean")
      jsonProperty r "d"  `shouldBe` withFormat "date"
      jsonProperty r "ti" `shouldBe` withFormat "time"
      jsonProperty r "dt" `shouldBe` withFormat "date-time"

  describe "a one-argument type named Optional or maybe is required unless it is MAYBE" $ do
    -- Since the sync of main into unstable, jl4-schema describes a type with
    -- parameters by what it is given (`Optional OF NUMBER`), as #779 does; the
    -- refusal of PYDANTIC-ROUTE-SPEC D4 is not carried (decided by Claude
    -- 2026-12-04, pending Meng's review). The names keep their rule on types
    -- that take parameters and on types that take none.
    it "jl4-schema: required holds exactly the fields that cannot be null" $ do
      let r = checked [] bare
          (required, field) = requiredAndFields r "Holder"
      required `shouldBe` ["o", "w"]
      field "o" `shouldBe` Aeson.object [("$ref", "#/$defs/Optional")]
      field "w" `shouldBe` Aeson.object [("$ref", "#/$defs/maybe")]
      field "m" `shouldBe` Aeson.object [("anyOf", Aeson.toJSON [Aeson.object (jsonType "number"), Aeson.object (jsonType "null")])]
      [ n | n <- ["o", "m", "w"], not (nullable r (field n)) ] `shouldBe` required

    it "jl4-schema: a type with a parameter is named with what it is given, and is required unless it is MAYBE" $ do
      let r = checked [] optionals
          (required, field) = requiredAndFields r "Holder"
      required `shouldBe` ["o", "w"]
      -- A type with parameters is named with what it is given: its fields are
      -- those of that type.
      field "o" `shouldBe` Aeson.object [("$ref", "#/$defs/Optional OF NUMBER")]
      field "w" `shouldBe` Aeson.object [("$ref", "#/$defs/maybe OF NUMBER")]
      KeyMap.lookup "properties" (jsonDefinition r "maybe OF NUMBER") `shouldBe` Just (Aeson.object [("v", Aeson.object (jsonType "number"))])
      field "m" `shouldBe` Aeson.object [("anyOf", Aeson.toJSON [Aeson.object (jsonType "number"), Aeson.object (jsonType "null")])]
      [ n | n <- ["o", "m", "w"], not (nullable r (field n)) ] `shouldBe` required

    it "the service: required holds the same fields, and each is its declared type" $ do
      let p = parameter (checked [] optionals) "h"
          props = maybe (error "no properties") id p.parameterProperties
          field n = maybe (error ("no field " <> show n)) id (Map.lookup n props)
      p.parameterRequired `shouldBe` Just ["o", "w"]
      -- a constructor with a field and one without: the names and the tagged
      -- constructor (HATBOX, MULLET)
      fmap (map (\m -> (m.parameterType, m.parameterEnum, fmap Map.keys m.parameterProperties))) (field "o").parameterOneOf
        `shouldBe` Just [("string", ["Absent"], Nothing), ("object", [], Just ["Present"])]
      fmap Map.keys (field "w").parameterProperties `shouldBe` Just ["v"]
      (field "m").parameterType `shouldBe` "number"

  describe "a synonym is decided by what it stands for, as the decoder does" $ do
    it "jl4-schema: a synonym for MAYBE is nullable and not required, and one for LIST is an array of its element" $ do
      let r = checked [] synonyms
          (required, field) = requiredAndFields r "Holder"
          number = Aeson.object (jsonType "number")
      required `shouldBe` ["xs", "n"]
      field "o" `shouldBe` Aeson.object [("anyOf", Aeson.toJSON [number, Aeson.object (jsonType "null")])]
      -- A synonym is written as what it stands for, as the check sees it.
      field "p" `shouldBe` Aeson.object [("anyOf", Aeson.toJSON [number, Aeson.object (jsonType "null")])]
      field "xs" `shouldBe` Aeson.object [("items", number), ("type", "array")]
      [ n | n <- ["o", "p", "xs", "n"], not (nullable r (field n)) ] `shouldBe` required
      jsonProperty r "extra" `shouldBe` Aeson.object [("anyOf", Aeson.toJSON [number, Aeson.object (jsonType "null")])]

    it "the service: the same fields are required, a synonym for MAYBE is its element, and one for LIST an array" $ do
      let r = checked [] synonyms
          p = parameter r "h"
          props = maybe (error "no properties") id p.parameterProperties
          field n = maybe (error ("no field " <> show n)) id (Map.lookup n props)
      p.parameterRequired `shouldBe` Just ["xs", "n"]
      (field "o").parameterType `shouldBe` "number"
      (field "p").parameterType `shouldBe` "number"
      (field "xs").parameterType `shouldBe` "array"
      fmap (.parameterType) (field "xs").parameterItems `shouldBe` Just "number"

    -- The service's `required` for its inputs, and jl4-schema's, come from here.
    it "an input typed with a synonym for MAYBE is not required" $ do
      [ (q.paramName, q.paramRequired) | q <- (export (checked [] synonyms)).exportParams ]
        `shouldBe` [("h", True), ("extra", False)]

    -- They used to stop after 16 steps.
    it "follows a chain of twenty synonyms to its end, in both generators and for inputs" $ do
      let r = checked [] chain
          (required, field) = requiredAndFields r "Holder"
          p = parameter r "h"
          props = maybe (error "no properties") id p.parameterProperties
          svc k = maybe (error ("no field " <> show k)) id (Map.lookup k props)
      required `shouldBe` ["n"]
      [ k | k <- ["s", "t", "n"], not (nullable r (field k)) ] `shouldBe` required
      p.parameterRequired `shouldBe` Just ["n"]
      ((svc "s").parameterType, (svc "t").parameterType) `shouldBe` ("number", "number")
      [ (q.paramName, q.paramRequired) | q <- (export r).exportParams ]
        `shouldBe` [("h", True), ("x", False), ("y", False)]

  describe "the context is every declaration of the import closure, by unique" $ do
    -- PYDANTIC-ROUTE-SPEC A1: the unique on the name a record or a choice type is
    -- declared under is the one a use of the type carries; the walk depends on it.
    it "the unique on a record's or a choice type's name is the one a use of it carries" $ do
      let r = checked [] declaring
          uses = [ getUnique n | q <- (export r).exportParams, q.paramName `elem` ["t", "da", "tm"], Just (TyApp _ n []) <- [q.paramType] ]
      length uses `shouldBe` 3
      [ Map.member u (contextOf r).ctxDeclares | u <- uses ] `shouldBe` [True, True, True]

    it "a § qualifier and an AKA alias each resolve to the definition under the declared name" $ do
      let r = checked [] qualified
      jsonProperty r "v" `shouldBe` Aeson.object [("$ref", "#/$defs/Vehicle")]
      jsonProperty r "w" `shouldBe` Aeson.object [("$ref", "#/$defs/Vehicle")]
      definitionNames r `shouldBe` ["Vehicle"]
      danglingRefs (schemaOf r) `shouldBe` []

    it "a type reached through a module the export's own module does not import is defined" $ do
      let r = checked [("wheel", wheelLib), ("car", carLib)] driving
      definitionNames r `shouldBe` ["Car", "Wheel"]
      danglingRefs (schemaOf r) `shouldBe` []

    it "two modules that each declare Vehicle are fine while the export reaches one" $ do
      let r = checked [("alpha", alphaLib), ("beta", betaLib)] oneVehicle
      definitionNames r `shouldBe` ["Garage", "Vehicle"]
      Aeson.Object (jsonDefinition r "Vehicle") `shouldBe` Aeson.object
        [ ("type", "object")
        , ("properties", Aeson.object [("seats", Aeson.object (jsonType "number"))])
        , ("required", Aeson.toJSON ["seats" :: Text])
        ]

    -- The decoder expands an imported synonym too; so do the field and the input.
    it "an imported synonym for MAYBE is nullable and not required, as a field and as an input" $ do
      let r = checked [("lib", optionalLib)] usingOptional
          (required, field) = requiredAndFields r "Holder"
          schemaRequired = case Aeson.toJSON (schemaOf r) of
            Aeson.Object top | Just (Aeson.Array rs) <- KeyMap.lookup "required" top -> [ t | Aeson.String t <- foldr (:) [] rs ]
            _ -> []
      required `shouldBe` ["n"]
      [ n | n <- ["o", "n"], not (nullable r (field n)) ] `shouldBe` required
      schemaRequired `shouldBe` ["h"]

  describe "two different types with one name, both reached, are refused" $ do
    it "from two files: the type, both file names, and each one's place" $ do
      let message = refusalOf (checked [("alpha", alphaLib), ("beta", betaLib)] bothVehicles)
      message `shouldSatisfy` ("Vehicle" `Text.isInfixOf`)
      message `shouldSatisfy` ("alpha.l4 (outside any section)" `Text.isInfixOf`)
      message `shouldSatisfy` ("beta.l4 (outside any section)" `Text.isInfixOf`)
      -- the file's name, not its path
      message `shouldSatisfy` (not . Text.isInfixOf "project:")

    it "names a file by its name, not by the escapes of its URI" $ do
      let message = refusalOf (checked [("two Länder", alphaLib), ("Österreich", betaLib)] bothVehiclesAbroad)
      message `shouldSatisfy` ("two Länder.l4" `Text.isInfixOf`)
      message `shouldSatisfy` ("Österreich.l4" `Text.isInfixOf`)
      message `shouldSatisfy` (not . Text.isInfixOf "%")

    it "from two sections of one file: the file once, and both section paths" $ do
      let message = refusalOf (checked [] twoSections)
      message `shouldSatisfy` ("Vehicle" `Text.isInfixOf`)
      message `shouldSatisfy` ("main.l4 (§ First, § Second)" `Text.isInfixOf`)
      length (Text.breakOnAll "main.l4" message) `shouldBe` 1

  -- These were refused (PYDANTIC-ROUTE-SPEC D4) until the sync of main into
  -- unstable; each is now a definition named with what it is given, as #779
  -- writes it, and every reference has its definition.
  describe "a type that takes parameters is a definition named with the types it is given" $ do
    let cases =
          [ ("Box OF NUMBER", inputOf ["DECLARE Box a HAS content IS AN a"] "A Box OF NUMBER", "Box OF NUMBER")
          , ("PAIR OF NUMBER, STRING", inputOf ["IMPORT prelude"] "A PAIR OF NUMBER, STRING", "PAIR OF NUMBER, STRING")
          , ("SET OF NUMBER", inputOf ["IMPORT prelude"] "A SET OF NUMBER", "SET OF NUMBER")
          , ("Dictionary OF STRING, NUMBER", inputOf ["IMPORT prelude"] "A Dictionary OF STRING, NUMBER", "Dictionary OF STRING, NUMBER")
          ]
    forM_ cases $ \(label, source, name) ->
      it label $ do
        let r = checked [] source
        jsonProperty r "x" `shouldBe` Aeson.object [("$ref", Aeson.String ("#/$defs/" <> name))]
        danglingRefs (schemaOf r) `shouldBe` []

  describe "a type no JSON value can be" $ do
    forM_ opaqueSpellings $ \(label, declaration) -> describe label $ do
      it "is refused as an input, naming the input and the type" $ do
        let message = refusalOf (checked [] (inputOf [declaration] "A Widget"))
        message `shouldSatisfy` ("x: " `Text.isPrefixOf`)
        message `shouldSatisfy` ("Widget" `Text.isInfixOf`)
        message `shouldSatisfy` ("no JSON form" `Text.isInfixOf`)

      it "makes a record with a required field of it refuse as an input too" $ do
        let source = Text.unlines
              [ declaration
              , "DECLARE Holder HAS w IS A Widget"
              , ""
              , "@export default reads a holder"
              , "GIVEN h IS A Holder"
              , "GIVETH A NUMBER"
              , "f h MEANS 1"
              ]
            message = refusalOf (checked [] source)
        message `shouldSatisfy` ("h: " `Text.isPrefixOf`)
        message `shouldSatisfy` ("Holder" `Text.isInfixOf`)

      it "makes a synonym for it a type with no JSON form too" $ do
        let source = Text.unlines
              [ declaration
              , "DECLARE Gadget IS A Widget"
              , ""
              , "@export default reads a MAYBE of a synonym for a type no JSON value can be"
              , "GIVEN m IS A MAYBE Gadget"
              , "GIVETH A NUMBER"
              , "f m MEANS 1"
              ]
            message = refusalOf (checked [] (inputOf [declaration, "DECLARE Gadget IS A Widget"] "A Gadget"))
        jsonProperty (checked [] source) "m" `shouldBe` Aeson.object [("type", "null"), ("x-l4-opaque", Aeson.String "Gadget")]
        message `shouldSatisfy` ("x: " `Text.isPrefixOf`)
        message `shouldSatisfy` ("Gadget" `Text.isInfixOf`)

      it "a MAYBE of it is null, and a LIST OF it is empty, and neither has a definition" $ do
        let r = checked [] (withWidget declaration)
            opaque n = Aeson.String n
        jsonProperty r "m" `shouldBe` Aeson.object [("type", "null"), ("x-l4-opaque", opaque "Widget")]
        jsonProperty r "ws" `shouldBe` Aeson.object
          [("type", "array"), ("maxItems", Aeson.Number 0), ("x-l4-opaque", opaque "Widget")]
        -- a record that needs one has no JSON form either, and collapses as it does
        jsonProperty r "mh" `shouldBe` Aeson.object [("type", "null"), ("x-l4-opaque", opaque "Holder")]
        -- and the rules compose
        jsonProperty r "mws" `shouldBe` Aeson.object
          [ ( "anyOf"
            , Aeson.toJSON
                [ Aeson.object [("type", "array"), ("maxItems", Aeson.Number 0), ("x-l4-opaque", opaque "Widget")]
                , Aeson.object (jsonType "null")
                ]
            )
          ]
        jsonProperty r "wms" `shouldBe` Aeson.object
          [ ("type", "array")
          , ("items", Aeson.object [("type", "null"), ("x-l4-opaque", opaque "Widget")])
          ]
        definitionNames r `shouldBe` []

    it "a payload field of a choice type that needs one is refused where the walk reaches it" $ do
      let source = Text.unlines
            [ "DECLARE Widget"
            , "DECLARE Cover IS ONE OF Basic, Comprehensive HAS part IS A Widget"
            , ""
            , "@export default reads a cover"
            , "GIVEN c IS A Cover"
            , "GIVETH A NUMBER"
            , "f c MEANS 1"
            ]
          message = refusalOf (checked [] source)
      message `shouldSatisfy` ("c.part: " `Text.isPrefixOf`)
      message `shouldSatisfy` ("Widget" `Text.isInfixOf`)

    -- PYDANTIC-ROUTE-SPEC 8.1 (ASSUMED, the review's question 1): a section
    -- GIVEN t IS A TYPE is elaborated to an ASSUME of a type, so it is read like
    -- one, and named by its declared name.
    it "a section GIVEN t IS A TYPE is a type with no JSON form: a MAYBE of it is null, named t" $ do
      let source = Text.unlines
            [ "§ Things"
            , "    GIVEN t IS A TYPE"
            , ""
            , "@export default reads a MAYBE of the section's type"
            , "GIVEN m IS A MAYBE t"
            , "GIVETH A NUMBER"
            , "f m MEANS 1"
            ]
      jsonProperty (checked [] source) "m" `shouldBe` Aeson.object [("type", "null"), ("x-l4-opaque", Aeson.String "t")]

    it "a type variable is refused" $ do
      let source = Text.unlines
            [ "@export default reads a value of any type"
            , "GIVEN a IS A TYPE"
            , "      x IS AN a"
            , "GIVETH A NUMBER"
            , "f x MEANS 1"
            ]
      -- #779's words: the type input itself is refused first
      refusalOf (checked [] source) `shouldBe` "no schema for the input `a`, which is a type, so the rule is generic"

  describe "a type is named by its declaration, not by the spelling of a use of it" $ do
    forM_ opaqueSpellings $ \(label, declaration) ->
      it ("a type with no JSON form, by its section and by its alias: " <> label) $ do
        let r = checked [] (sectioned declaration)
            opaque = Aeson.String "Widget"
        jsonProperty r "m" `shouldBe` Aeson.object [("type", "null"), ("x-l4-opaque", opaque)]
        jsonProperty r "n" `shouldBe` Aeson.object
          [("type", "array"), ("maxItems", Aeson.Number 0), ("x-l4-opaque", opaque)]
        let message = refusalOf (checked [] (sectionedRequired declaration))
        message `shouldSatisfy` ("x: the type Widget has no JSON form" `Text.isPrefixOf`)
        message `shouldSatisfy` (not . Text.isInfixOf "al.")

    it "an imported type under nested sections, by its bare name, its section path and its aliases" $ do
      let r = checked [("lib", nestedLib)] usingNested
          named n = Aeson.object [("type", "null"), ("x-l4-opaque", Aeson.String n)]
      [ jsonProperty r k | k <- ["a", "b", "c"] ] `shouldBe` replicate 3 (named "Widget")
      jsonProperty r "d" `shouldBe` named "Gizmo"
      jsonProperty r "e" `shouldBe` Aeson.object
        [("type", "array"), ("maxItems", Aeson.Number 0), ("x-l4-opaque", Aeson.String "Gizmo")]

    it "a type that takes parameters, reached through an alias, is named as declared" $ do
      let source = Text.unlines
            [ "§ Alpha AKA al"
            , "DECLARE Box a HAS content IS AN a"
            , ""
            , "§ Beta"
            , "@export default reads a box by its alias"
            , "GIVEN x IS AN al.Box OF NUMBER"
            , "GIVETH A NUMBER"
            , "f x MEANS 1"
            ]
          r = checked [] source
      jsonProperty r "x" `shouldBe` Aeson.object [("$ref", "#/$defs/Box OF NUMBER")]
      definitionNames r `shouldBe` ["Box OF NUMBER"]

  describe "a record that contains itself, or another that contains it" $ do
    it "gets one definition that refers to itself, and no dangling reference" $ do
      let r = checked [] selfContaining
          (required, field) = requiredAndFields r "Loop"
      definitionNames r `shouldBe` ["Loop"]
      required `shouldBe` ["next", "n"]
      field "next" `shouldBe` Aeson.object [("$ref", "#/$defs/Loop")]
      danglingRefs (schemaOf r) `shouldBe` []

    it "two that contain each other get both definitions" $ do
      let r = checked [] mutuallyContaining
      definitionNames r `shouldBe` ["Ping", "Pong"]
      (snd (requiredAndFields r "Pong")) "ping" `shouldBe` Aeson.object [("$ref", "#/$defs/Ping")]
      danglingRefs (schemaOf r) `shouldBe` []

    it "that need a type with no JSON form have none, and finding that out ends" $ do
      let named n = Aeson.object [("type", "null"), ("x-l4-opaque", Aeson.String n)]
      refusalOf (checked [] (loopsThatNeedAWidget "A Node")) `shouldSatisfy` ("x: the type Node has no JSON form" `Text.isPrefixOf`)
      refusalOf (checked [] (loopsThatNeedAWidget "A Right")) `shouldSatisfy` ("x: the type Right has no JSON form" `Text.isPrefixOf`)
      jsonProperty (checked [] (loopsThatNeedAWidget "A MAYBE Node")) "x" `shouldBe` named "Node"
      jsonProperty (checked [] (loopsThatNeedAWidget "A MAYBE Left")) "x" `shouldBe` named "Left"

  describe "a refusal of the export is not the generator's own fault" $ do
    it "a function, a type no JSON value can be and two types of one name are refusals of the export" $ do
      refusalKindOf (checked [] (inputOf [] "A FUNCTION FROM NUMBER TO NUMBER")) `shouldBe` Refused
      refusalKindOf (checked [] (inputOf ["DECLARE Widget"] "A Widget")) `shouldBe` Refused
      refusalKindOf (checked [("alpha", alphaLib), ("beta", betaLib)] bothVehicles) `shouldBe` Refused

    -- jl4-schema exits 4 on this kind, and the golden harness fails on it
    -- instead of blessing it; nothing the language can write reaches it.
    it "the generator's own broken invariant is another kind, and says so" $ do
      let refusal = internalRefusal "a reference has no key"
      refusal.kind `shouldBe` Internal
      refusal.message `shouldBe` "a reference has no key"
      refusal `shouldSatisfy` (/= SchemaRefusal Refused "a reference has no key")

  describe "a reference is escaped, and its definition is not" $ do
    it "% and # in a name are written %25 and %23, and / and ~ as ~1 and ~0, in the reference only" $ do
      let r = checked [] oddNames
      jsonProperty r "p" `shouldBe` Aeson.object [("$ref", "#/$defs/Rate %25")]
      jsonProperty r "q" `shouldBe` Aeson.object [("$ref", "#/$defs/Item %23")]
      jsonProperty r "r" `shouldBe` Aeson.object [("$ref", "#/$defs/a~1b~0c")]
      definitionNames r `shouldBe` ["Item #", "Rate %", "a/b~c"]
      danglingRefs (schemaOf r) `shouldBe` []

    it "danglingRefs names a reference no definition answers, and reads an escape back" $ do
      let schemaWith defs = JsonSchema
            { schemaVersion = "v"
            , schemaTitle = "t"
            , schemaDescription = Nothing
            , schemaType = SObject
                [ ("a", SRef "Nope" Nothing, True, Nothing)
                , ("b", SRef "100%" Nothing, True, Nothing)
                , ("c", SRef "x#y/z~" Nothing, True, Nothing)
                ]
                Nothing
            , schemaDefs = defs
            }
          defined = Map.fromList [ (k, SString Nothing) | k <- ["Nope", "100%", "x#y/z~"] ]
      danglingRefs (schemaWith Map.empty) `shouldBe` ["#/$defs/Nope", "#/$defs/100%25", "#/$defs/x%23y~1z~0"]
      danglingRefs (schemaWith defined) `shouldBe` []
      -- a key that is only almost there is still missing
      danglingRefs (schemaWith (Map.delete "100%" defined)) `shouldBe` ["#/$defs/100%25"]

    -- A writer that stopped escaping must not pass the guard: a decoder that took
    -- a raw character as itself would resolve every one of these.
    it "danglingRefsInJson names a reference that was written without its escape" $ do
      let document refs keys = Aeson.object
            [ ("$defs", Aeson.object [ (Key.fromText k, Aeson.object (jsonType "string")) | k <- keys ])
            , ("properties", Aeson.object [ (Key.fromText ("p" <> Text.pack (show i)), Aeson.object [("$ref", Aeson.String r)]) | (i, r) <- zip [0 :: Int ..] refs ])
            ]
          known = ["Item #", "Rate %", "a/b~c", "plain"]
          escaped = ["#/$defs/Item %23", "#/$defs/Rate %25", "#/$defs/a~1b~0c", "#/$defs/plain"]
          raw = ["#/$defs/Item #", "#/$defs/Rate %", "#/$defs/a/b~c", "#/$defs/Rate %2", "#/$defs/a~2b"]
      danglingRefsInJson (document escaped known) `shouldBe` []
      danglingRefsInJson (document raw known) `shouldBe` raw
      -- the percent sign is escaped once, not twice
      danglingRefsInJson (document ["#/$defs/Rate %2525"] known) `shouldBe` ["#/$defs/Rate %2525"]

  describe "both generators render the shape the export check gives a type" $ do
    -- jl4-schema wrote "$ref": "#/$defs/EITHER" with no $defs, and the service
    -- an object with nothing in it. Both now describe the form the encoder
    -- writes, {"LEFT":[v]} or {"RIGHT":[v]} (wire-form bench, card J3, option B,
    -- ruled 2026-10-15). A Parameter has no oneOf, so the service's says both
    -- keys may be there, and requires neither.
    it "an EITHER is LEFT or RIGHT, each an array of one side, with no dangling reference" $ do
      let r = checked [] shapes
          side key ty = Aeson.object
            [ ("properties", Aeson.object [(key, Aeson.object [("items", Aeson.object [("type", ty)]), ("type", "array")])])
            , ("required", Aeson.toJSON [key])
            , ("type", "object")
            ]
      jsonProperty r "e" `shouldBe` Aeson.object [("oneOf", Aeson.toJSON [side "LEFT" "string", side "RIGHT" "number"])]
      let p = parameter r "e"
          sideOf k = p.parameterProperties >>= Map.lookup k
      p.parameterType `shouldBe` "object"
      p.parameterRequired `shouldBe` Nothing
      fmap (.parameterType) (sideOf "LEFT") `shouldBe` Just "array"
      fmap (.parameterType) (sideOf "LEFT" >>= (.parameterItems)) `shouldBe` Just "string"
      fmap (.parameterType) (sideOf "RIGHT" >>= (.parameterItems)) `shouldBe` Just "number"

    it "a type with parameters has the fields of the type it is given, once for each" $ do
      let r = checked [] shapes
      jsonProperty r "nb" `shouldBe` Aeson.object [("$ref", "#/$defs/Box OF NUMBER")]
      jsonProperty r "sb" `shouldBe` Aeson.object [("$ref", "#/$defs/Box OF STRING")]
      KeyMap.lookup "properties" (jsonDefinition r "Box OF NUMBER")
        `shouldBe` Just (Aeson.object [("contents", Aeson.object [("description", "What is in the box"), ("type", "number")])])
      KeyMap.lookup "properties" (jsonDefinition r "Box OF STRING")
        `shouldBe` Just (Aeson.object [("contents", Aeson.object [("description", "What is in the box"), ("type", "string")])])
      let contents n = (parameter r n).parameterProperties >>= Map.lookup "contents"
      fmap (.parameterType) (contents "nb") `shouldBe` Just "number"
      fmap (.parameterType) (contents "sb") `shouldBe` Just "string"
      (parameter r "nb").parameterL4Type `shouldBe` Just "Box"

    -- The key is the type it is given as it has always been written in a key,
    -- without the brackets that a type argument with arguments of its own has
    -- in 'L4.Print.prettyLayout' now: a schema file kept from an earlier
    -- version has the same keys.
    it "a type with parameters is keyed by the type it is given, without brackets round its arguments" $ do
      let r = checked [] nestedArgument
      jsonProperty r "b" `shouldBe` Aeson.object [("$ref", "#/$defs/Box OF LIST OF LIST OF NUMBER")]
      fmap Aeson.toJSON (KeyMap.lookup "properties" (jsonDefinition r "Box OF LIST OF LIST OF NUMBER"))
        `shouldBe` Just (Aeson.object [("contents", Aeson.object [("items", Aeson.object [("items", Aeson.object [("type", "number")]), ("type", "array")]), ("type", "array")])])
      (parameter r "b").parameterL4Type `shouldBe` Just "Box"

    it "a type that contains itself refers to its definition, and to none that is not there" $ do
      let r = checked [] (Text.unlines
            [ "DECLARE Tree HAS kids IS A LIST OF Tree"
            , "DECLARE Grows a HAS"
            , "  v IS AN a"
            , "  next IS A MAYBE (Grows OF (LIST OF a))"
            , ""
            , "@export default holds both"
            , "GIVEN t IS A Tree"
            , "      g IS A Grows OF NUMBER"
            , "GIVETH A NUMBER"
            , "f t g MEANS 1"
            ])
      KeyMap.lookup "properties" (jsonDefinition r "Tree")
        `shouldBe` Just (Aeson.object [("kids", Aeson.object [("items", Aeson.object [("$ref", "#/$defs/Tree")]), ("type", "array")])])
      KeyMap.lookup "properties" (jsonDefinition r "Grows OF NUMBER")
        `shouldBe` Just (Aeson.object
          [ ("v", Aeson.object (jsonType "number"))
          , ("next", Aeson.object [("anyOf", Aeson.toJSON [Aeson.object [("properties", Aeson.object []), ("type", "object")], Aeson.object (jsonType "null")])])
          ])

    -- A constructor that carries fields is tagged, {"Circle": {"radius": 2}},
    -- and one that carries none is its name, "Dot" (wire-form card J1, option
    -- A; HATBOX). A type with both is a oneOf of the two forms on both
    -- generators (MULLET). A @desc is carried without the space after the
    -- keyword: unstable's getDesc strips it, where main's carries it as written
    -- (decided by Claude 2026-12-04, pending Meng's review).
    it "a type with a constructor that carries fields and one that carries none is a oneOf of names and tagged objects" $ do
      let r = checked [] shapes
          d = jsonDefinition r "Figure"
          circle = Aeson.object
            [ ("properties", Aeson.object [("Circle", Aeson.object
                [ ("properties", Aeson.object [("radius", Aeson.object (jsonType "number"))])
                , ("required", Aeson.toJSON ["radius" :: Text])
                , ("type", "object") ])])
            , ("required", Aeson.toJSON ["Circle" :: Text])
            , ("type", "object") ]
      KeyMap.lookup "oneOf" d `shouldBe` Just (Aeson.toJSON
        [ Aeson.object [("enum", Aeson.toJSON ["Dot" :: Text]), ("type", "string")], circle ])
      KeyMap.lookup "description" d `shouldBe` Just "A shape that carries its size"
      let p = parameter r "f"
      p.parameterType `shouldBe` ""
      p.parameterDescription `shouldBe` "A shape that carries its size"
      p.parameterL4Type `shouldBe` Just "Figure"
      fmap (map (\m -> (m.parameterType, m.parameterEnum, fmap Map.keys m.parameterProperties))) p.parameterOneOf
        `shouldBe` Just [("string", ["Dot"], Nothing), ("object", [], Just ["Circle"])]
      fmap (map (\m -> (.parameterRequired) <$> (Map.lookup "Circle" =<< m.parameterProperties))) p.parameterOneOf
        `shouldBe` Just [Nothing, Just (Just ["radius"])]

    it "a type whose constructors all carry fields is the tagged object alone" $ do
      let r = checked [] (Text.unlines
            [ "DECLARE Cut IS ONE OF"
            , "  Slice HAS width IS A NUMBER"
            , "  Wedge HAS angle IS A NUMBER"
            , "@export cut"
            , "GIVEN c IS A Cut"
            , "GIVETH A NUMBER"
            , "cutting c MEANS 1"
            ])
          p = parameter r "c"
      (p.parameterType, p.parameterOneOf, fmap Map.keys p.parameterProperties) `shouldBe` ("object", Nothing, Just ["Slice", "Wedge"])
      -- no `required`, where a record's object always has one: the service's
      -- compatibility gate reads its keys as alternatives by that
      (p.parameterRequired, (.parameterRequired) <$> (Map.lookup "Slice" =<< p.parameterProperties))
        `shouldBe` (Nothing, Just (Just ["width"]))
      KeyMap.lookup "oneOf" (jsonDefinition r "Cut") `shouldSatisfy` maybe False (\v -> case v of Aeson.Array a -> length a == 2; _ -> False)

    -- One constructor, named like the type, that carries fields is what
    -- DECLARE T HAS declares, to the evaluator, which reads and writes it as a
    -- record: both generators describe it so, its fields alone (assumed, not
    -- ruled; review of #779, 2026-11-19).
    it "a type whose only constructor is named like it is a record, on both generators" $ do
      let r = checked [] (Text.unlines
            [ "DECLARE `Deposit Refund` IS ONE OF"
            , "  `Deposit Refund` HAS amount IS A NUMBER"
            , "@export refund"
            , "GIVEN r IS A `Deposit Refund`"
            , "GIVETH A NUMBER"
            , "refunding r MEANS 1"
            ])
          p = parameter r "r"
      (p.parameterType, p.parameterOneOf, fmap Map.keys p.parameterProperties, p.parameterRequired, p.parameterL4Type)
        `shouldBe` ("object", Nothing, Just ["amount"], Just ["amount"], Just "Deposit Refund")
      KeyMap.lookup "properties" (jsonDefinition r "Deposit Refund")
        `shouldBe` Just (Aeson.object [("amount", Aeson.object (jsonType "number"))])
      KeyMap.lookup "required" (jsonDefinition r "Deposit Refund") `shouldBe` Just (Aeson.toJSON ["amount" :: Text])

    it "an enumeration whose constructors carry nothing is still the names" $ do
      let r = checked [] (Text.unlines
            [ "DECLARE Hue IS ONE OF Red, Blue"
            , "@export hue"
            , "GIVEN h IS A Hue"
            , "GIVETH A Hue"
            , "same h MEANS h"
            ])
          p = parameter r "h"
      (p.parameterType, p.parameterEnum, p.parameterOneOf) `shouldBe` ("string", ["Red", "Blue"], Nothing)
