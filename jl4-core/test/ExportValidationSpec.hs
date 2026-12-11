{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}
module ExportValidationSpec (spec) where

import Test.Hspec
import Control.Exception (evaluate)
import Data.Aeson (Value (..), decodeStrict)
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (toList)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text
import System.Timeout (timeout)

import L4.API (l4Check)

import L4.API.VirtualFS (checkWithImports, emptyVFS, vfsFromList)
import L4.Export (ExportError (..), ExportSite (..), ExportedFunction(..), ExportedParam(..), checkExports, exportErrorCode, getExportedFunctions, enrichReturnTypes, prettyExportError)
import L4.Export.Shape (JsonField (..), JsonShape (..), Unsendable (..), jsonShape, moduleDeclares, shapeEnvFromDeclares, unsendableWhat)
import L4.Import.Resolution (TypeCheckWithDepsResult(..))
import L4.Parser.SrcSpan (SrcPos(..), SrcRange(..))
import L4.Print (prettyTypeForDisplay)
import qualified L4.TypeCheck as TC
import L4.Syntax (getActual, nameToText)
import L4.TypeCheck (prettyCheckErrorWithContext, severity)
import L4.TypeCheck.Types (UntypedAssumeSite(..), CheckErrorWithContext(..), CheckError(..), Severity(..))

-- | The problems 'checkExports' finds in a snippet (or 'Left' on fatal failure).
exportProblems :: Text -> Either [Text] [ExportError]
exportProblems source =
  case checkWithImports emptyVFS source of
    Left errs -> Left errs
    Right r -> Right (checkExports (shapeEnvFromDeclares (moduleDeclares r.tcdModule) r.tcdEntityInfo) r.tcdModule)

-- | Run typecheck and return the arity carried by every
-- 'ExportAssumeArityInput' — so a test can assert both how many fired and what
-- each one counted. The names are asserted through 'renderedErrors' instead,
-- which is what a user actually reads.
--
-- Separate from 'exportFnErrors' on purpose: the two constructors are the two
-- spellings of one refusal (R-X4), and a test that counted them together could
-- not tell a widened gate from a reclassified one.
exportArityErrors :: Text -> Either [Text] [Int]
exportArityErrors source =
  case checkWithImports emptyVFS source of
    Left errs -> Left errs
    Right r -> Right
      [ arity
      | MkCheckErrorWithContext{kind = ExportAssumeArityInput _ _ arity} <- r.tcdErrors
      ]

-- | Every 'ExportAssumeUntyped', as the exported rule, the assumed name and
-- which file assumes it. The first argument is the modules that can be imported.
untypedAssumeErrors :: [(Text, Text)] -> Text -> Either [Text] [(Text, Text, UntypedAssumeSite)]
untypedAssumeErrors modules source =
  case checkWithImports (vfsFromList modules) source of
    Left errs -> Left errs
    Right r -> Right
      [ (nameToText (getActual fn), nameToText assumed, origin)
      | MkCheckErrorWithContext{kind = ExportAssumeUntyped fn assumed origin} <- r.tcdErrors
      ]

-- | Every diagnostic the checker would print, as one blob — for asserting on
-- the wording a user actually sees.
renderedErrors :: Text -> Either [Text] Text
renderedErrors = renderedErrorsIn []

-- | 'renderedErrors' for a snippet that imports the given modules.
renderedErrorsIn :: [(Text, Text)] -> Text -> Either [Text] Text
renderedErrorsIn modules source =
  case checkWithImports (vfsFromList modules) source of
    Left errs -> Left errs
    Right r -> Right (Text.unlines (concatMap TC.prettyCheckErrorWithContext r.tcdErrors))

-- | The R-X4 refusals of the arrow spelling, @ASSUME f IS A FUNCTION FROM ...@:
-- since #779 the export check ('checkExports') refuses a function-typed input
-- read by an @\@export@ ("a function"), where the type checker's
-- ExportFunctionTypeInput used to. The app-form spelling stays a checker error
-- ('exportArityErrors').
exportFnErrors :: Text -> Either [Text] [Problem]
exportFnErrors = fmap (filter (\(_, _, _, what) -> what == "a function")) . problems

-- | One problem as the line of the @\@export@ it is reported at, the exported
-- rule, the input (Nothing: the result), and what is wrong. A missing type is
-- "no written type".
type Problem = (Maybe Int, Text, Maybe Text, Text)

problems :: Text -> Either [Text] [Problem]
problems = fmap (map summarise) . exportProblems
 where
  summarise = \case
    ExportUnsendable range fn site why ->
      (line range, nameToText (getActual fn), siteName site, unsendableWhat why)
    ExportUntypedGiven range fn input ->
      (line range, nameToText (getActual fn), Just (nameToText (getActual input)), "no written type")
  line = fmap (\rg -> rg.start.line)
  siteName = \case
    ExportInput n -> Just (nameToText (getActual n))
    ExportResult -> Nothing

-- | The messages of every error (not warning) the type check gives a snippet.
-- A refused @\@export@ is not one of them: the file still type-checks.
errorMessages :: Text -> Either [Text] [Text]
errorMessages source =
  case checkWithImports emptyVFS source of
    Left errs -> Left errs
    Right r -> Right
      [ Text.intercalate " " (prettyCheckErrorWithContext e)
      | e <- r.tcdErrors
      , severity e == SError
      ]

-- | The problems of a snippet, which have this long to be worked out in full. A
-- check that walks every path through nested types does not finish at all at
-- these sizes, so a failure here is a timeout and not a slow suite.
problemsWithin :: Int -> Text -> IO (Either [Text] [Problem])
problemsWithin seconds source = do
  let found = problems source
  timeout (seconds * 1000000) (evaluate (length (show found))) >>= \case
    Just _ -> pure found
    Nothing -> fail ("did not finish within " <> show seconds <> " seconds")

-- | Records nested to a depth, each with two fields of the record below it, so
-- that there are 2^depth paths to the bottom and depth+1 types. The fields are
-- given after those two.
diamond :: Int -> [Text] -> [Text]
diamond depth extraFields =
  "DECLARE L0 HAS v IS A NUMBER"
    : concat
        [ ["DECLARE " <> level i <> " HAS", "  a IS A " <> level (i - 1), "  b IS A " <> level (i - 1)]
        | i <- [1 .. depth]
        ]
    <> extraFields
 where
  level :: Int -> Text
  level i = "L" <> Text.pack (show i)

-- | Types that each take a type and have two fields of the next one down, each
-- field written as the function says. Levels below 0 are not declared.
fanOut :: Int -> (Text -> [Text]) -> [Text]
fanOut depth fields =
  concat
    [ [ "DECLARE " <> level i <> " a HAS"
      , "  l IS A " <> l
      , "  m IS A " <> m
      ]
    | i <- [0 .. depth - 1]
    , [l, m] <- [fields (level (i + 1))]
    ]
    <> ["DECLARE " <> level depth <> " a HAS v IS A NUMBER"]
 where
  level :: Int -> Text
  level i = "T" <> Text.pack (show i)

-- | What @l4_check@ says about a snippet, as (source, severity, message).
l4CheckDiagnostics :: Text -> [(Text, Int, Text)]
l4CheckDiagnostics source =
  case decodeStrict (Text.encodeUtf8 (l4Check source)) of
    Just (Array ds) -> [(s, truncate sev, m) | Object o <- toList ds, Just (String s) <- [KeyMap.lookup "source" o], Just (Number sev) <- [KeyMap.lookup "severity" o], Just (String m) <- [KeyMap.lookup "message" o]]
    _ -> []

-- | The shape of each exported input of a snippet (or 'Left' on fatal failure).
inputShapes :: Text -> Either [Text] [(Text, Either Unsendable JsonShape)]
inputShapes source =
  case checkWithImports emptyVFS source of
    Left errs -> Left errs
    Right r ->
      let env = shapeEnvFromDeclares (moduleDeclares r.tcdModule) r.tcdEntityInfo
      in Right
        [ (p.paramName, maybe (Left (UUnknownType "no type")) (jsonShape env) p.paramType)
        | ef <- getExportedFunctions r.tcdModule
        , p <- ef.exportParams
        ]

-- | Run typecheck on a source snippet and return the exported function
-- names (or 'Left' on fatal failure).
exportedNames :: Text -> Either [Text] [Text]
exportedNames source =
  case checkWithImports emptyVFS source of
    Left errs -> Left errs
    Right r -> Right $ map (.exportName) (getExportedFunctions r.tcdModule)

-- | Run typecheck and return the displayed return type of each export,
-- exactly as the deployed schema / LSP would render it.
exportedReturnTypes :: Text -> Either [Text] [(Text, Text)]
exportedReturnTypes source =
  case checkWithImports emptyVFS source of
    Left errs -> Left errs
    Right r ->
      let exps = enrichReturnTypes r.tcdEntityInfo (getExportedFunctions r.tcdModule)
      in Right
        [ (ef.exportName, maybe "unknown" prettyTypeForDisplay ef.exportReturnType)
        | ef <- exps
        ]

spec :: Spec
spec = do
  describe "@export detection" $ do
    it "detects @export when it sits immediately above the function" $ do
      let src = Text.unlines
            [ "@export Check age"
            , "GIVETH A BOOLEAN"
            , "DECIDE `adult` IF 18 >= 18"
            ]
      exportedNames src `shouldBe` Right ["adult"]

    it "detects @export when followed by @desc rows before the function" $ do
      let src = Text.unlines
            [ "@export Check age"
            , "@desc Some description for the function"
            , "@desc Another description line"
            , "GIVETH A BOOLEAN"
            , "DECIDE `adult` IF 18 >= 18"
            ]
      exportedNames src `shouldBe` Right ["adult"]

    it "detects @export with @desc lines both before and after the export line" $ do
      let src = Text.unlines
            [ "@desc Pre-export description"
            , "@export Check age"
            , "@desc Post-export description"
            , "GIVETH A BOOLEAN"
            , "DECIDE `adult` IF 18 >= 18"
            ]
      exportedNames src `shouldBe` Right ["adult"]

    it "does not treat a plain @desc as an export" $ do
      let src = Text.unlines
            [ "@desc Just a description"
            , "GIVETH A BOOLEAN"
            , "DECIDE `adult` IF 18 >= 18"
            ]
      exportedNames src `shouldBe` Right []

  describe "checkExports" $ do
    let types =
          [ "DECLARE Party IS ONE OF alice, bob"
          , "DECLARE Act IS ONE OF ping, pong"
          , ""
          ]
        noTypeError src = errorMessages src `shouldBe` Right []

    it "refuses a function-typed GIVEN, at the @export" $ do
      let src = Text.unlines
            [ "@export Apply the predicate"
            , "GIVEN `p` IS A FUNCTION FROM BOOLEAN TO BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "DECIDE `fn_given_test` IF `p` OF TRUE"
            ]
      problems src `shouldBe` Right [(Just 1, "fn_given_test", Just "p", "a function")]
      noTypeError src

    it "refuses an ASSUME of function type that the body reads" $ do
      let src = Text.unlines
            [ "ASSUME `pred` IS A FUNCTION FROM BOOLEAN TO BOOLEAN"
            , ""
            , "@export Apply assumed predicate"
            , "GIVETH A BOOLEAN"
            , "DECIDE `fn_assume_test` IF `pred` OF TRUE"
            ]
      problems src `shouldBe` Right [(Just 3, "fn_assume_test", Just "pred", "a function")]
      noTypeError src

    it "accepts value-typed inputs" $ do
      let src = Text.unlines
            [ "ASSUME `age` IS A NUMBER"
            , ""
            , "@export Check age"
            , "GIVETH A BOOLEAN"
            , "DECIDE `adult` IF `age` >= 18"
            ]
      problems src `shouldBe` Right []

    it "ignores a function-typed ASSUME that no export reads" $ do
      let src = Text.unlines
            [ "ASSUME `unused_fn` IS A FUNCTION FROM BOOLEAN TO BOOLEAN"
            , "ASSUME `age` IS A NUMBER"
            , ""
            , "@export Check age"
            , "GIVETH A BOOLEAN"
            , "DECIDE `check_age` IF `age` >= 18"
            ]
      problems src `shouldBe` Right []

    it "ignores function-typed GIVENs on a rule that is not @export" $ do
      let src = Text.unlines
            [ "GIVEN `p` IS A FUNCTION FROM BOOLEAN TO BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "DECIDE `internal_helper` IF `p` OF TRUE"
            ]
      problems src `shouldBe` Right []

    it "refuses a function inside MAYBE OF" $ do
      let src = Text.unlines
            [ "IMPORT prelude"
            , ""
            , "@export With maybe callback"
            , "GIVEN `cb` IS A MAYBE OF FUNCTION FROM BOOLEAN TO BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "DECIDE `fn_maybe_test` IF TRUE"
            ]
      problems src `shouldBe` Right [(Just 3, "fn_maybe_test", Just "cb", "a MAYBE whose value is a function")]

    it "refuses a function named through a type synonym" $ do
      let src = Text.unlines
            [ "DECLARE `Pred` IS A FUNCTION FROM BOOLEAN TO BOOLEAN"
            , ""
            , "@export Via synonym"
            , "GIVEN `p` IS A `Pred`"
            , "GIVETH A BOOLEAN"
            , "DECIDE `fn_syn_test` IF `p` OF TRUE"
            ]
      problems src `shouldBe` Right [(Just 3, "fn_syn_test", Just "p", "a function")]

    describe "EVENT" $ do
      it "refuses an EVENT input, at the @export" $ do
        let src = Text.unlines $ types ++
              [ "@export Who acted"
              , "GIVEN e IS AN EVENT Party Act"
              , "GIVETH A Party"
              , "`who acted` MEANS"
              , "  CONSIDER e"
              , "  WHEN EVENT p a n THEN p"
              ]
        problems src `shouldBe` Right [(Just 4, "who acted", Just "e", "an EVENT")]
        noTypeError src

      it "refuses an EVENT result that is written" $ do
        let src = Text.unlines $ types ++
              [ "@export Make an event"
              , "GIVEN p IS A Party"
              , "GIVETH AN EVENT Party Act"
              , "`make event` MEANS EVENT p ping 0"
              ]
        problems src `shouldBe` Right [(Just 4, "make event", Nothing, "an EVENT")]
        noTypeError src

      it "refuses an EVENT result that is inferred" $ do
        let src = Text.unlines $ types ++
              [ "@export Make an event"
              , "GIVEN p IS A Party"
              , "`make event` MEANS EVENT p ping 0"
              ]
        problems src `shouldBe` Right [(Just 4, "make event", Nothing, "an EVENT")]

      it "refuses an EVENT in a LIST OF, a MAYBE OF, or behind a synonym, or an ASSUME that the body reads" $ do
        let listed = Text.unlines $ types ++
              [ "@export How many"
              , "GIVEN es IS A LIST OF EVENT Party Act"
              , "GIVETH A NUMBER"
              , "`how many` MEANS 0"
              ]
            maybed = Text.unlines $ types ++
              [ "IMPORT prelude"
              , ""
              , "@export Maybe time"
              , "GIVEN m IS A MAYBE OF EVENT Party Act"
              , "GIVETH A NUMBER"
              , "`maybe time` MEANS 0"
              ]
            synonym = Text.unlines $ types ++
              [ "DECLARE Occurrence IS AN EVENT Party Act"
              , ""
              , "@export Who acted"
              , "GIVEN e IS AN Occurrence"
              , "GIVETH A NUMBER"
              , "`who acted` MEANS 0"
              ]
            assumed = Text.unlines $ types ++
              [ "ASSUME e IS AN EVENT Party Act"
              , ""
              , "@export Who acted"
              , "GIVETH A Party"
              , "`who acted` MEANS"
              , "  CONSIDER e"
              , "  WHEN EVENT p a n THEN p"
              ]
        problems listed `shouldBe` Right [(Just 4, "how many", Just "es", "a list whose elements are each an EVENT")]
        problems maybed `shouldBe` Right [(Just 6, "maybe time", Just "m", "a MAYBE whose value is an EVENT")]
        problems synonym `shouldBe` Right [(Just 6, "who acted", Just "e", "an EVENT")]
        problems assumed `shouldBe` Right [(Just 6, "who acted", Just "e", "an EVENT")]

      it "accepts an EVENT that the body builds or reads but the signature does not name" $ do
        let src = Text.unlines $ types ++
              [ "@export Who acted first"
              , "GIVEN p IS A Party"
              , "GIVETH A Party"
              , "`who acted first` MEANS"
              , "  CONSIDER EVENT p ping 0"
              , "  WHEN EVENT q a n THEN q"
              ]
        noTypeError src
        problems src `shouldBe` Right []

      it "accepts an EVENT in a definition that is not @export" $ do
        let src = Text.unlines $ types ++
              [ "GIVEN e IS AN EVENT Party Act"
              , "GIVETH A Party"
              , "`who acted` MEANS"
              , "  CONSIDER e"
              , "  WHEN EVENT p a n THEN p"
              ]
        noTypeError src
        problems src `shouldBe` Right []

      it "accepts a type of the user's own called EVENT" $ do
        let src = Text.unlines
              [ "DECLARE EVENT HAS who IS A STRING"
              , ""
              , "@export Who"
              , "GIVEN e IS AN EVENT"
              , "GIVETH A STRING"
              , "speaker MEANS e's who"
              ]
        noTypeError src
        problems src `shouldBe` Right []

    describe "DEONTIC" $ do
      -- Thomas, 2026-12-02, on main, and card DEON, option B, 2026-12-04, on
      -- unstable (specs/done/DEONTIC-TRACE-API-SPEC.md, "DEON"): jl4-service
      -- cannot run a contract rule, so a DEONTIC is refused wherever it sits,
      -- as the result itself too. This supersedes ROCKINGCHAIR (Meng,
      -- 2026-11-14), which accepted it.
      it "refuses a result that is a DEONTIC, written or inferred, or a PROVISION" $ do
        let src = Text.unlines $ types ++
              [ "@export Duty"
              , "GIVETH A DEONTIC Party Act"
              , "`duty` MEANS PARTY alice MUST ping WITHIN 3"
              , ""
              , "@export Old name"
              , "GIVETH A PROVISION OF Party, Act"
              , "`old name` MEANS PARTY bob MUST pong WITHIN 3"
              , ""
              , "@export Inferred"
              , "`inferred` MEANS PARTY alice MUST ping WITHIN 3"
              , ""
              , "#EVAL `duty`"
              ]
        problems src `shouldBe` Right
          [ (Just 4, "duty", Nothing, "a DEONTIC, a contract rule")
          , (Just 8, "old name", Nothing, "a DEONTIC, a contract rule")
          , (Just 12, "inferred", Nothing, "a DEONTIC, a contract rule")
          ]
        noTypeError src

      it "refuses a MAYBE, a LIST, an EITHER or a synonym of a DEONTIC result" $ do
        let src = Text.unlines $ types ++
              [ "DECLARE Duty IS A DEONTIC Party Act"
              , ""
              , "@export Maybe"
              , "GIVETH A MAYBE (DEONTIC Party Act)"
              , "`maybe` MEANS NOTHING"
              , ""
              , "@export Listed"
              , "GIVETH A LIST OF (DEONTIC Party Act)"
              , "`listed` MEANS LIST (PARTY alice MUST ping WITHIN 3)"
              , ""
              , "@export Either"
              , "GIVETH AN EITHER NUMBER (DEONTIC Party Act)"
              , "`either` MEANS LEFT 1"
              , ""
              , "@export Named"
              , "GIVETH A Duty"
              , "`named` MEANS PARTY alice MUST ping WITHIN 3"
              ]
        problems src `shouldBe` Right
          [ (Just 6, "maybe", Nothing, "a MAYBE whose value is a DEONTIC, a contract rule")
          , (Just 10, "listed", Nothing, "a list whose elements are each a DEONTIC, a contract rule")
          , (Just 14, "either", Nothing, "an EITHER one of whose sides is a DEONTIC, a contract rule")
          , (Just 18, "named", Nothing, "a DEONTIC, a contract rule")
          ]

      it "says that a contract rule cannot be deployed, and to remove the @export" $ do
        let src = Text.unlines $ types ++
              [ "DECLARE Duty IS A DEONTIC Party Act"
              , "DECLARE `Deposit Duty` IS A Duty"
              , "DECLARE `Maybe Duty` IS A MAYBE (DEONTIC Party Act)"
              , ""
              , "@export Named twice"
              , "GIVETH A `Deposit Duty`"
              , "`named twice` MEANS PARTY alice MUST ping WITHIN 3"
              , ""
              , "@export Maybe named"
              , "GIVETH A `Maybe Duty`"
              , "`maybe named` MEANS NOTHING"
              , ""
              , "@export Takes one"
              , "GIVEN d IS A Duty"
              , "GIVETH A NUMBER"
              , "`takes one` MEANS 1"
              ]
            deonticHint = "Contract rules cannot be deployed yet. Remove the @export; the rule still evaluates in the editor, with its #EVAL and #EVALTRACE."
        fmap (map prettyExportError) (exportProblems src) `shouldBe` Right
          [ ["`named twice` cannot be deployed, because its result is a DEONTIC, a contract rule.", deonticHint]
          , ["`maybe named` cannot be deployed, because its result is a MAYBE whose value is a DEONTIC, a contract rule.", deonticHint]
          , ["`takes one` cannot be deployed, because its input `d` is a DEONTIC, a contract rule.", deonticHint]
          ]
        fmap (map exportErrorCode) (exportProblems src) `shouldBe` Right (replicate 3 "check/export-deontic-type")
        noTypeError src

      it "refuses a DEONTIC input" $ do
        let src = Text.unlines $ types ++
              [ "@export Is it breached"
              , "GIVEN d IS A DEONTIC Party Act"
              , "GIVETH A BOOLEAN"
              , "`is breached` MEANS TRUE"
              ]
        problems src `shouldBe` Right [(Just 4, "is breached", Just "d", "a DEONTIC, a contract rule")]

    describe "which types have a shape" $ do
      it "accepts a record, an enumeration, a LIST OF, a MAYBE OF and a DATE" $ do
        let src = Text.unlines $ types ++
              [ "DECLARE Bill HAS"
              , "  amount IS A NUMBER"
              , "  due IS A DATE"
              , "  payer IS A Party"
              , "  notes IS A LIST OF STRING"
              , "  ref IS A MAYBE STRING"
              , ""
              , "@export Owed"
              , "GIVEN b IS A Bill"
              , "GIVETH A BOOLEAN"
              , "owed MEANS b's amount > 0"
              ]
        problems src `shouldBe` Right []
        inputShapes src `shouldBe` Right
          [ ( "b"
            , Right $ JRecord "Bill"
                [ JsonField "amount" JNumber True Nothing Nothing
                , JsonField "due" JDate True Nothing Nothing
                , JsonField "payer" (JEnum "Party" ["alice", "bob"]) True Nothing Nothing
                , JsonField "notes" (JArray JString) True Nothing Nothing
                , JsonField "ref" (JOptional JString) False Nothing Nothing
                ]
            )
          ]

      it "accepts a record that contains itself, and stops there" $ do
        let src = Text.unlines
              [ "DECLARE Tree HAS"
              , "  label IS A STRING"
              , "  kids IS A LIST OF Tree"
              , ""
              , "@export Label"
              , "GIVEN t IS A Tree"
              , "GIVETH A STRING"
              , "label MEANS t's label"
              ]
        problems src `shouldBe` Right []
        inputShapes src `shouldBe` Right
          [ ("t", Right (JRecord "Tree" [JsonField "label" JString True Nothing Nothing, JsonField "kids" (JArray (JRecursive "Tree")) True Nothing Nothing])) ]

      it "refuses a record with a function among its fields, and says which" $ do
        let src = Text.unlines
              [ "DECLARE Rule HAS"
              , "  name IS A STRING"
              , "  test IS A FUNCTION FROM NUMBER TO BOOLEAN"
              , ""
              , "@export Name"
              , "GIVEN r IS A Rule"
              , "GIVETH A STRING"
              , "name MEANS r's name"
              ]
        problems src `shouldBe` Right [(Just 5, "name", Just "r", "of a record type `Rule` whose field `test` is a function")]

      it "accepts an enumeration whose constructors have fields, as published until now" $ do
        let src = Text.unlines
              [ "DECLARE Action IS ONE OF"
              , "  delivery"
              , "  payment HAS amount IS A NUMBER"
              , ""
              , "@export Is it a payment"
              , "GIVEN a IS AN Action"
              , "GIVETH A BOOLEAN"
              , "`is it a payment` MEANS TRUE"
              ]
        problems src `shouldBe` Right []

      it "refuses a constructor with a field of a type that has no shape, and says which" $ do
        let src = Text.unlines $ types ++
              [ "DECLARE Carrier IS ONE OF"
              , "  Settled"
              , "  Owed HAS duty IS A DEONTIC Party Act"
              , "DECLARE Check IS ONE OF"
              , "  Always"
              , "  Test HAS t IS A FUNCTION FROM NUMBER TO BOOLEAN"
              , "DECLARE Log IS ONE OF Empty, Entry HAS events IS A LIST OF (EVENT Party Act)"
              , ""
              , "@export Outcome"
              , "GIVETH A Carrier"
              , "`outcome` MEANS Settled"
              , ""
              , "@export Run the check"
              , "GIVEN c IS A Check"
              , "GIVETH A BOOLEAN"
              , "`run` MEANS TRUE"
              , ""
              , "@export Read the log"
              , "GIVEN l IS A Log"
              , "GIVETH A BOOLEAN"
              , "`read` MEANS TRUE"
              ]
        problems src `shouldBe` Right
          [ (Just 12, "outcome", Nothing, "of a type `Carrier` whose constructor `Owed` has a field `duty` that is a DEONTIC, a contract rule")
          , (Just 16, "run", Just "c", "of a type `Check` whose constructor `Test` has a field `t` that is a function")
          , (Just 21, "read", Just "l", "of a type `Log` whose constructor `Entry` has a field `events` that is a list whose elements are each an EVENT")
          ]
        noTypeError src

      it "accepts a constructor whose fields have shapes, a type that contains itself among them" $ do
        let src = Text.unlines
              [ "DECLARE Chain IS ONE OF End, Link HAS label IS A STRING, rest IS A Chain"
              , "DECLARE Option a IS ONE OF None, Some HAS v IS AN a"
              , ""
              , "@export Length"
              , "GIVEN c IS A Chain"
              , "      o IS AN Option OF NUMBER"
              , "GIVETH A Chain"
              , "`length` MEANS c"
              ]
        problems src `shouldBe` Right []

      it "accepts an EITHER whose two sides have shapes, as published until now" $ do
        let src = Text.unlines
              [ "@export Pick"
              , "GIVEN e IS AN EITHER STRING NUMBER"
              , "GIVETH AN EITHER STRING NUMBER"
              , "pick MEANS e"
              ]
        problems src `shouldBe` Right []

      it "refuses an EITHER with a function on one side" $ do
        let src = Text.unlines
              [ "@export Pick"
              , "GIVEN e IS AN EITHER STRING (FUNCTION FROM NUMBER TO NUMBER)"
              , "GIVETH A BOOLEAN"
              , "pick MEANS TRUE"
              ]
        problems src `shouldBe` Right [(Just 1, "pick", Just "e", "an EITHER one of whose sides is a function")]

      it "warns about a GIVEN with no written type, and does not refuse it" $ do
        let src = Text.unlines
              [ "@export Is positive"
              , "GIVEN n"
              , "GIVETH A BOOLEAN"
              , "`is positive` MEANS n > 0"
              ]
        problems src `shouldBe` Right [(Just 1, "is positive", Just "n", "no written type")]

  -- R-X4, 2026-09-07 (specs/todo/IMPLICIT-PROPS-DESIGN.md §11.20): the gate is
  -- keyed on the assumed name's ARITY, not on how its type is spelled. The
  -- app-form spelling below used to pass `l4 check` and then die on every
  -- `l4 batch` row with a stuck assumed term — a false green, which is worse
  -- than the refusal it dodged.
  describe "validateExportInputs, app-form ASSUME (R-X4)" $ do
    let appFormSrc = Text.unlines
          [ "ASSUME Person IS A TYPE"
          , ""
          , "GIVEN `p` IS A Person"
          , "ASSUME `is authorised` `p` IS A BOOLEAN"
          , ""
          , "@export Whether the person may act"
          , "GIVEN `who` IS A Person"
          , "GIVETH A BOOLEAN"
          , "DECIDE `may act` IF `is authorised` `who`"
          ]

    it "rejects an @export that reads a one-input assumed rule" $
      exportArityErrors appFormSrc `shouldBe` Right [1]

    it "does not misreport it as a function-typed input" $
      -- The declared type IS `BOOLEAN`. Reusing ExportFunctionTypeInput here
      -- would print "has a function type", which is simply false, and is why
      -- R-X4 got its own constructor.
      fmap length (exportFnErrors appFormSrc) `shouldBe` Right 0

    it "names the rule, the export, and the way out" $
      case renderedErrors appFormSrc of
        Left errs -> fail $ "Fatal: " ++ show errs
        Right out -> do
          out `shouldSatisfy` Text.isInfixOf "`is authorised`"
          out `shouldSatisfy` Text.isInfixOf "`may act`"
          out `shouldSatisfy` Text.isInfixOf "1 input"
          out `shouldSatisfy` Text.isInfixOf "remove the @export"

    it "counts a two-input assumed rule as two" $ do
      let src = Text.unlines
            [ "ASSUME Consequence IS A TYPE"
            , ""
            , "GIVEN `c` IS A Consequence"
            , "      `n` IS A NUMBER"
            , "ASSUME `severity exceeds` `c` `n` IS A BOOLEAN"
            , ""
            , "@export Whether it qualifies"
            , "GIVEN `c` IS A Consequence"
            , "GIVETH A BOOLEAN"
            , "DECIDE `qualifies` IF `severity exceeds` `c` 10"
            ]
      exportArityErrors src `shouldBe` Right [2]

    -- Found by an adversarial refuter on the first build of this gate: the
    -- result type has two spellings and the gate read only one.
    it "reads the result type off a GIVETH, not only off IS A" $ do
      -- No term GIVEN, so the app form has no arguments to backfill and the
      -- `IS A` slot is empty — the type lives in the GIVETH alone. This is the
      -- arrow form written the other way round, so it is refused as one; what
      -- must not happen is that it is refused by neither, which is what the
      -- first build of this gate did (it checked clean, then died on every
      -- request with "multiple definitions for the identifier f").
      let src = Text.unlines
            [ "GIVETH A FUNCTION FROM NUMBER TO NUMBER"
            , "ASSUME `f`"
            , ""
            , "@export Apply the assumed rule"
            , "GIVEN `n` IS A NUMBER"
            , "GIVETH A NUMBER"
            , "DECIDE `go` `n` IS `f` `n`"
            ]
      fmap length (exportFnErrors src) `shouldBe` Right 1
      exportArityErrors src `shouldBe` Right []

    it "adds a GIVETH arrow spine to the app-form arity" $ do
      -- One input on the head, one in the GIVETH: the count must be 2, or the
      -- message understates what a request would have to send.
      let src = Text.unlines
            [ "GIVEN `x` IS A NUMBER"
            , "GIVETH A FUNCTION FROM NUMBER TO NUMBER"
            , "ASSUME `f` `x`"
            , ""
            , "@export Apply the assumed rule"
            , "GIVEN `n` IS A NUMBER"
            , "GIVETH A NUMBER"
            , "DECIDE `go` `n` IS `f` `n` 1"
            ]
      exportArityErrors src `shouldBe` Right [2]

    it "still fires when only a helper reads the assumed rule" $ do
      -- The read-set is transitive: moving the ASSUME behind a helper does not
      -- make it supplyable, so it must not make it acceptable either.
      let src = Text.unlines
            [ "ASSUME Person IS A TYPE"
            , ""
            , "GIVEN `p` IS A Person"
            , "ASSUME `is authorised` `p` IS A BOOLEAN"
            , ""
            , "GIVEN `p` IS A Person"
            , "GIVETH A BOOLEAN"
            , "DECIDE `helper` IF `is authorised` `p`"
            , ""
            , "@export Whether the person may act"
            , "GIVEN `who` IS A Person"
            , "GIVETH A BOOLEAN"
            , "DECIDE `may act` IF `helper` `who`"
            ]
      exportArityErrors src `shouldBe` Right [1]

    it "ignores an app-form ASSUME that no export reads" $ do
      let src = Text.unlines
            [ "ASSUME Person IS A TYPE"
            , ""
            , "GIVEN `p` IS A Person"
            , "ASSUME `is authorised` `p` IS A BOOLEAN"
            , ""
            , "ASSUME `age` IS A NUMBER"
            , ""
            , "@export Check age"
            , "GIVETH A BOOLEAN"
            , "DECIDE `adult` IF `age` >= 18"
            ]
      exportArityErrors src `shouldBe` Right []

    it "leaves an app-form ASSUME on a non-@export decision alone" $ do
      let src = Text.unlines
            [ "ASSUME Person IS A TYPE"
            , ""
            , "GIVEN `p` IS A Person"
            , "ASSUME `is authorised` `p` IS A BOOLEAN"
            , ""
            , "GIVEN `who` IS A Person"
            , "GIVETH A BOOLEAN"
            , "DECIDE `internal only` IF `is authorised` `who`"
            ]
      exportArityErrors src `shouldBe` Right []

    it "keeps letting a nullary assumed value through" $ do
      -- The whole point of keying on arity: a nullary ASSUME is a VALUE, and a
      -- request can supply it. Nothing about R-X4 may change that.
      let src = Text.unlines
            [ "ASSUME `person has capacity` IS A BOOLEAN"
            , ""
            , "@export May purchase"
            , "GIVETH A BOOLEAN"
            , "DECIDE `may purchase` IF `person has capacity`"
            ]
      exportArityErrors src `shouldBe` Right []

    it "adds the arrow spine to the app-form arity in a mixed spelling" $ do
      -- `f x` with an arrow RESULT is a rule of two inputs, one written on the
      -- head and one in the type, and the count must add them — otherwise the
      -- message understates what a request would have to send.
      --
      -- The call site below is separately ill-typed, and deliberately left so:
      -- there is no surface syntax that applies an app-form ASSUME and then its
      -- arrow result in one step (`f x y` reports "expects 1 input, given 2";
      -- `f x OF y` and `(f OF x) OF y` do not parse). That is a fact about the
      -- grammar, not about this gate — which reads the DECLARATION, not the
      -- call — so the assertion is on the arity errors alone.
      let src = Text.unlines
            [ "ASSUME Person IS A TYPE"
            , ""
            , "GIVEN `p` IS A Person"
            , "ASSUME `rated` `p` IS A FUNCTION FROM NUMBER TO BOOLEAN"
            , ""
            , "@export Whether the person is rated"
            , "GIVEN `who` IS A Person"
            , "GIVETH A BOOLEAN"
            , "DECIDE `is rated` IF `rated` `who` 3"
            ]
      exportArityErrors src `shouldBe` Right [2]

  describe "validateExportUntypedAssumes (smucclaw/l4-ide#1155)" $ do
    let export name body =
          [ "@export " <> name
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`" <> name <> "` n MEANS " <> body
          , ""
          ]
        source decls = Text.unlines decls

    it "refuses an @export that reads an ASSUME with no type" $
      untypedAssumeErrors [] (source (["ASSUME rate", ""] <> export "f" "n PLUS rate"))
        `shouldBe` Right [("f", "rate", AssumedInThisFile)]

    it "refuses one that reads it only through another rule" $
      untypedAssumeErrors []
        (source (["ASSUME rate", "", "g MEANS rate PLUS 1", "h MEANS g PLUS 1", ""] <> export "f" "n PLUS h"))
        `shouldBe` Right [("f", "rate", AssumedInThisFile)]

    it "follows rules that call each other, and says each name once" $
      untypedAssumeErrors []
        (source
          ( [ "ASSUME rate"
            , ""
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "even n MEANS IF n EQUALS 0 THEN rate ELSE odd (n MINUS 1)"
            , ""
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "odd n MEANS IF n EQUALS 0 THEN rate ELSE even (n MINUS 1)"
            , ""
            ]
              <> export "f" "(even n) PLUS (odd n)"
          ))
        `shouldBe` Right [("f", "rate", AssumedInThisFile)]

    it "asks for the type, as the deprecation warning does, and does not offer the inferred one" $ do
      let rendered = renderedErrors (source (["ASSUME rate", ""] <> export "f" "n PLUS rate"))
      -- the section GIVEN, which is where the warning sends the author, comes first
      rendered `shouldSatisfy` either (const False) (Text.isInfixOf "GIVEN rate IS A <type>")
      rendered `shouldSatisfy` either (const False) (Text.isInfixOf "ASSUME rate IS A <type>")
      rendered `shouldSatisfy` either (const False) \t ->
        Text.length (fst (Text.breakOn "GIVEN rate IS A <type>" t)) < Text.length (fst (Text.breakOn "ASSUME rate IS A <type>" t))
      rendered `shouldSatisfy` either (const False) (not . Text.isInfixOf "IS A NUMBER")

    it "accepts a type written after IS A" $
      untypedAssumeErrors [] (source (["ASSUME rate IS A NUMBER", ""] <> export "f" "n PLUS rate"))
        `shouldBe` Right []

    it "accepts a type written in a GIVETH above the ASSUME" $
      untypedAssumeErrors [] (source (["GIVETH A NUMBER", "ASSUME rate", ""] <> export "f" "n PLUS rate"))
        `shouldBe` Right []

    it "ignores an ASSUME with no type that no @export reads" $
      untypedAssumeErrors [] (source (["ASSUME rate", "", "g MEANS rate PLUS 1", ""] <> export "f" "n PLUS 1"))
        `shouldBe` Right []

    it "leaves a section GIVEN with no type alone" $
      untypedAssumeErrors [] (source (["§ Fees", "    GIVEN rate", ""] <> export "f" "n PLUS rate"))
        `shouldBe` Right []

    it "reports an assumed rule with inputs once, as the arity error" $ do
      let src = source (["ASSUME rate x", ""] <> export "f" "rate n")
      untypedAssumeErrors [] src `shouldBe` Right []
      exportArityErrors src `shouldBe` Right [1]

    let lib = source ["ASSUME rate", "", "g MEANS rate PLUS 1"]

    it "refuses one that reads an imported ASSUME with no type" $
      untypedAssumeErrors [("lib", lib)] (source (["IMPORT lib", ""] <> export "f" "n PLUS rate"))
        `shouldBe` Right [("f", "rate", AssumedInImportedFile)]

    it "refuses one that reads it through an imported rule, two files away" $
      untypedAssumeErrors
        [("lib", lib), ("middle", source ["IMPORT lib", "", "h MEANS g PLUS 1"])]
        (source (["IMPORT middle", ""] <> export "f" "n PLUS h"))
        `shouldBe` Right [("f", "rate", AssumedInImportedFile)]

    it "does not offer an input for an imported assumed rule with inputs" $ do
      -- A rule cannot be an input of the export, so a GIVEN for it would send
      -- the author to a spelling that is refused in its turn.
      let rule = source ["GIVEN x IS A NUMBER", "ASSUME bump x"]
          src = source (["IMPORT lib", ""] <> export "f" "bump n")
      untypedAssumeErrors [("lib", rule)] src
        `shouldBe` Right [("f", "bump", AssumedRuleInImportedFile)]
      let rendered = renderedErrorsIn [("lib", rule)] src
      rendered `shouldSatisfy` either (const False) (Text.isInfixOf "Give it a definition there (DECIDE or MEANS)")
      rendered `shouldSatisfy` either (const False) (not . Text.isInfixOf "GIVEN bump IS A")

    it "ignores an imported ASSUME with no type that no @export reads" $
      untypedAssumeErrors [("lib", lib)] (source (["IMPORT lib", "", "k MEANS g PLUS 1", ""] <> export "f" "n PLUS 1"))
        `shouldBe` Right []

    it "leaves an imported ASSUME that has a type as it was" $
      untypedAssumeErrors
        [("lib", source ["ASSUME rate IS A NUMBER"])]
        (source (["IMPORT lib", ""] <> export "f" "n PLUS rate"))
        `shouldBe` Right []

  describe "the words for a type with no shape" $ do
    it "quotes the names in them" $ do
      unsendableWhat (UUnknownType "Some Type") `shouldBe` "of the type `Some Type`"
      unsendableWhat (UInField "Tax Rule" "rate for" UFunction) `shouldBe` "of a record type `Tax Rule` whose field `rate for` is a function"

  describe "a type reached by many paths" $ do
    let exported ty =
          [ ""
          , "@export Deep"
          , "GIVEN x IS A " <> ty
          , "GIVETH A NUMBER"
          , "`deep rule` MEANS 1"
          ]

    it "checks records whose two fields share a record type, nested 64 levels" $ do
      let src = Text.unlines (diamond 64 (exported "L64"))
      r <- problemsWithin 30 src
      r `shouldBe` Right []
      case inputShapes src of
        Right [("x", Right (JRecord "L64" (JsonField "a" (JRecord "L63" _) True _ _ : _)))] -> pure ()
        other -> expectationFailure (show (fmap (map fst) other))

    it "finds a function in the field after the shared types, 64 levels down" $ do
      let src = Text.unlines $ diamond 64
            [ "DECLARE Top HAS"
            , "  below IS A L64"
            , "  test IS A FUNCTION FROM NUMBER TO BOOLEAN"
            , ""
            , "@export Deep"
            , "GIVEN x IS A Top"
            , "GIVETH A NUMBER"
            , "`deep rule` MEANS 1"
            ]
      r <- problemsWithin 30 src
      r `shouldBe` Right [(Just 198, "deep rule", Just "x", "of a record type `Top` whose field `test` is a function")]

    it "checks 14 records that each have a field of every one of them" $ do
      let names = [Text.pack ("T" <> show i) | i <- [1 .. 14 :: Int]]
          declare n = ("DECLARE " <> n <> " HAS") : ["  f" <> m <> " IS A MAYBE " <> m | m <- names]
          src = Text.unlines (concatMap declare names <> exported "T1")
      r <- problemsWithin 30 src
      r `shouldBe` Right []

    it "says the same of 14 such records with a function in the last, by the path it first meets it" $ do
      let names = [Text.pack ("T" <> show i) | i <- [1 .. 14 :: Int]]
          declare n =
            ("DECLARE " <> n <> " HAS")
              : ["  f" <> m <> " IS A " <> m | m <- names]
              <> ["  test IS A FUNCTION FROM NUMBER TO BOOLEAN" | n == "T14"]
          expected = foldr
            (\(n, m) why -> "of a record type `" <> n <> "` whose field `f" <> m <> "` is " <> why)
            "of a record type `T14` whose field `test` is a function"
            (zip names (drop 1 names))
          src = Text.unlines (concatMap declare names <> exported "T1")
      r <- problemsWithin 30 src
      r `shouldBe` Right [(Just (length (concatMap declare names) + 2), "deep rule", Just "x", expected)]

    it "checks a type that takes a type and passes on twice what it was given, 40 levels" $ do
      let level :: Int -> Text
          level i = "P" <> Text.pack (show i)
          src = Text.unlines $
            "DECLARE P0 a HAS v IS AN a"
              : [ "DECLARE " <> level i <> " a HAS f IS A " <> level (i - 1) <> " OF (EITHER OF a, a)" | i <- [1 .. 40] ]
              <> exported "P40 OF NUMBER"
      r <- problemsWithin 30 src
      r `shouldBe` Right []

    -- The shape of a type in a cycle depends on where it is reached from: what
    -- is cut is what is being expanded on the way to it. A type must not keep
    -- the shape it had on the first path.
    it "gives a record in a cycle the shape it has from where it is reached" $ do
      let src = Text.unlines
            [ "DECLARE Top HAS"
            , "  q IS A Q"
            , "  r IS A R"
            , "DECLARE Q HAS r IS A R"
            , "DECLARE R HAS q IS A Q"
            , ""
            , "@export From the top"
            , "GIVEN x IS A Top"
            , "      y IS A Q"
            , "      z IS A R"
            , "GIVETH A NUMBER"
            , "`from the top` MEANS 1"
            ]
          field n s = JsonField n s True Nothing Nothing
      problems src `shouldBe` Right []
      inputShapes src `shouldBe` Right
        [ ( "x"
          , Right $ JRecord "Top"
              [ field "q" (JRecord "Q" [field "r" (JRecord "R" [field "q" (JRecursive "Q")])])
              , field "r" (JRecord "R" [field "q" (JRecord "Q" [field "r" (JRecursive "R")])])
              ]
          )
        , ("y", Right $ JRecord "Q" [field "r" (JRecord "R" [field "q" (JRecursive "Q")])])
        , ("z", Right $ JRecord "R" [field "q" (JRecord "Q" [field "r" (JRecursive "R")])])
        ]

    it "looks at a function in a record of a cycle, wherever the cycle is entered" $ do
      let src = Text.unlines
            [ "DECLARE P HAS q IS A Q"
            , "DECLARE Q HAS"
            , "  p IS A P"
            , "  test IS A FUNCTION FROM NUMBER TO BOOLEAN"
            , ""
            , "@export From P"
            , "GIVEN x IS A P"
            , "      y IS A Q"
            , "GIVETH A NUMBER"
            , "`from p` MEANS 1"
            ]
      problems src `shouldBe` Right
        [ (Just 6, "from p", Just "x", "of a record type `P` whose field `q` is of a record type `Q` whose field `test` is a function")
        , (Just 6, "from p", Just "y", "of a record type `Q` whose field `test` is a function")
        ]

    it "tells apart two uses of a type that takes a type" $ do
      let src = Text.unlines
            [ "DECLARE Box a HAS v IS AN a"
            , "DECLARE Holder HAS"
            , "  fine IS A Box OF NUMBER"
            , "  bad IS A Box OF (FUNCTION FROM NUMBER TO BOOLEAN)"
            , ""
            , "@export Holds"
            , "GIVEN h IS A Holder"
            , "GIVETH A NUMBER"
            , "`holds` MEANS 1"
            ]
      problems src `shouldBe` Right
        [(Just 6, "holds", Just "h", "of a record type `Holder` whose field `bad` is of the type `Box`, given a function")]

    it "looks inside a type given to itself" $ do
      let src = Text.unlines
            [ "DECLARE Box a HAS v IS AN a"
            , ""
            , "@export Holds"
            , "GIVEN h IS A Box OF (Box OF (FUNCTION FROM NUMBER TO BOOLEAN))"
            , "GIVETH A NUMBER"
            , "`holds` MEANS 1"
            ]
      problems src `shouldBe` Right
        [(Just 3, "holds", Just "h", "of the type `Box`, given the type `Box`, given a function")]

    it "does not fill in a type that passes two different types on, 64 levels" $ do
      let src = Text.unlines (fanOut 64 (\next -> [next <> " OF (LIST OF a)", next <> " OF (MAYBE a)"]) <> exported "T0 OF NUMBER")
      r <- problemsWithin 30 src
      r `shouldBe` Right []

    it "does not fill in a type that passes a function on twice and never uses it, 64 levels" $ do
      let fn = "(FUNCTION FROM NUMBER TO NUMBER)"
          src = Text.unlines (fanOut 64 (\next -> [next <> " OF " <> fn, next <> " OF " <> fn]) <> exported "T0 OF NUMBER")
      r <- problemsWithin 30 src
      case r of
        Right [(_, "deep rule", Just "x", what)] ->
          what `shouldSatisfy` Text.isSuffixOf "whose field `l` is of the type `T64`, given a function"
        other -> expectationFailure (show other)

    it "refuses a parameter given what has no shape, used or not" $ do
      let rule ty =
            [ "DECLARE Party IS ONE OF alice, bob"
            , "DECLARE Unused a HAS n IS A NUMBER"
            , "DECLARE Option a IS ONE OF None, Some HAS v IS AN a"
            , ""
            , "@export Holds"
            , "GIVEN x IS " <> ty
            , "GIVETH A NUMBER"
            , "`holds` MEANS 1"
            ]
          said ty want = problems (Text.unlines (rule ty)) `shouldBe` Right [(Just 5, "holds", Just "x", want)]
      said "AN Unused OF (FUNCTION FROM NUMBER TO NUMBER)" "of the type `Unused`, given a function"
      said "AN Unused OF (EVENT Party Party)" "of the type `Unused`, given an EVENT"
      said "AN Option OF (EVENT Party Party)" "of the type `Option`, given an EVENT"
      said "AN Option OF (FUNCTION FROM NUMBER TO NUMBER)" "of the type `Option`, given a function"
      problems (Text.unlines (rule "AN Unused OF NUMBER")) `shouldBe` Right []
      problems (Text.unlines (rule "AN Option OF Party")) `shouldBe` Right []

    it "names the field and the type that were given it, where the type is used in its own declaration" $ do
      let src = Text.unlines
            [ "DECLARE Node a HAS"
            , "  v IS AN a"
            , "  next IS A MAYBE (Node OF (FUNCTION FROM NUMBER TO NUMBER))"
            , ""
            , "@export Holds"
            , "GIVEN x IS A Node OF NUMBER"
            , "GIVETH A NUMBER"
            , "`holds` MEANS 1"
            ]
      problems src `shouldBe` Right
        [(Just 5, "holds", Just "x", "of a record type `Node` whose field `next` is a MAYBE whose value is of the type `Node`, given a function")]

    it "looks through a synonym that takes a type" $ do
      let src = Text.unlines
            [ "DECLARE Many a IS A LIST OF a"
            , ""
            , "@export Holds"
            , "GIVEN x IS A Many OF (FUNCTION FROM NUMBER TO NUMBER)"
            , "      y IS A Many OF NUMBER"
            , "GIVETH A NUMBER"
            , "`holds` MEANS 1"
            ]
      problems src `shouldBe` Right
        [(Just 3, "holds", Just "x", "of the type `Many`, given a function")]

    it "stops at a type that gives itself a larger type" $ do
      let src = Text.unlines
            [ "DECLARE Grows a HAS"
            , "  v IS AN a"
            , "  next IS A MAYBE (Grows OF (LIST OF a))"
            , ""
            , "@export Grows"
            , "GIVEN g IS A Grows OF NUMBER"
            , "GIVETH A NUMBER"
            , "`grows` MEANS 1"
            ]
      r <- problemsWithin 30 src
      r `shouldBe` Right []

  describe "a generic rule" $ do
    it "says of its input that is a type, and of what uses it, that the rule is generic" $ do
      let src = Text.unlines
            [ "@export Pick"
            , "GIVEN a IS A TYPE"
            , "      `the default` IS AN a"
            , "GIVETH AN a"
            , "`pick the default` MEANS `the default`"
            ]
      problems src `shouldBe` Right
        [ (Just 1, "pick the default", Just "a", "a type, so the rule is generic")
        , (Just 1, "pick the default", Just "the default", "of the type variable `a`, so the rule is generic")
        , (Just 1, "pick the default", Nothing, "of the type variable `a`, so the rule is generic")
        ]

    it "says so of a result it inferred, which is not a function" $ do
      let src = Text.unlines
            [ "@export Same"
            , "GIVEN a IS A TYPE"
            , "      x IS AN a"
            , "`same back` MEANS x"
            ]
      problems src `shouldBe` Right
        [ (Just 1, "same back", Just "a", "a type, so the rule is generic")
        , (Just 1, "same back", Just "x", "of the type variable `a`, so the rule is generic")
        , (Just 1, "same back", Nothing, "of the type variable `a`, so the rule is generic")
        ]

    it "says so through a LIST OF and a record" $ do
      let src = Text.unlines
            [ "DECLARE Box b HAS v IS A b"
            , ""
            , "@export Count"
            , "GIVEN a IS A TYPE"
            , "      xs IS A LIST OF a"
            , "      y IS A Box OF a"
            , "GIVETH A NUMBER"
            , "`count` MEANS 0"
            ]
      problems src `shouldBe` Right
        [ (Just 3, "count", Just "a", "a type, so the rule is generic")
        , (Just 3, "count", Just "xs", "a list whose elements are each of the type variable `a`, so the rule is generic")
        , (Just 3, "count", Just "y", "of the type `Box`, given the type variable `a`, so the rule is generic")
        ]

    it "says so of an ASSUME that holds for all types" $ do
      let src = Text.unlines
            [ "ASSUME anything IS FOR ALL a AN a"
            , ""
            , "@export Read"
            , "GIVETH A NUMBER"
            , "`read it` MEANS 1 + anything"
            ]
      problems src `shouldBe` Right
        [(Just 3, "read it", Just "anything", "of the type variable `a`, so the rule is generic")]

    it "does not call a value input a type variable, when the result comes from it" $ do
      let src = Text.unlines
            [ "@export Same"
            , "GIVEN y"
            , "`same again` MEANS y"
            ]
      problems src `shouldBe` Right
        [ (Just 1, "same again", Just "y", "no written type")
        , (Just 1, "same again", Nothing, "of a type that L4 could not work out from the rule")
        ]

    it "gives each of these messages one line on what to do, and does not list the types to use" $ do
      let src = Text.unlines
            [ "@export Pick"
            , "GIVEN a IS A TYPE"
            , "      `the default` IS AN a"
            , "GIVETH AN a"
            , "`pick the default` MEANS `the default`"
            ]
      case exportProblems src of
        Right errs -> do
          length errs `shouldBe` 3
          map (drop 1 . prettyExportError) errs `shouldSatisfy` all (== ["Write the type it is used at in its GIVEN and GIVETH, or publish a rule that calls it at that type."])
        Left e -> expectationFailure (show e)

    it "names no type that nobody wrote, for a result with none to name" $ do
      let src = Text.unlines
            [ "@export Empty"
            , "`empty` MEANS EMPTY"
            ]
      problems src `shouldBe` Right
        [(Just 1, "empty", Nothing, "a list whose elements are each of a type that L4 could not work out from the rule")]

    it "does not call a rule generic for a record field that is a type" $ do
      let src = Text.unlines
            [ "DECLARE R HAS t IS A TYPE"
            , ""
            , "@export Holds"
            , "GIVEN x IS A R"
            , "GIVETH A NUMBER"
            , "`holds` MEANS 1"
            ]
      problems src `shouldBe` Right
        [(Just 3, "holds", Just "x", "of a record type `R` whose field `t` is of the type `TYPE`")]

  describe "a type that did not resolve" $ do
    -- The error about the name is the one that says what is wrong; "of the type
    -- `Deep`", with a hint to use a NUMBER, would only mislead.
    it "is not called something an @export cannot send, in a record's field" $ do
      let src = Text.unlines
            [ "DECLARE Mid HAS d IS A Deep"
            , ""
            , "@export Holds"
            , "GIVEN x IS A Mid"
            , "GIVETH A NUMBER"
            , "`holds` MEANS 1"
            ]
      problems src `shouldBe` Right []

    it "is not called so, given to a type or written directly" $ do
      let src = Text.unlines
            [ "DECLARE Box a HAS v IS AN a"
            , ""
            , "@export Holds"
            , "GIVEN x IS A Box OF Deep"
            , "      y IS A Deep"
            , "GIVETH A NUMBER"
            , "`holds` MEANS 1"
            ]
      problems src `shouldBe` Right []

    -- An imported module that reads a field as a type given too many arguments
    -- has an error of its own, which the importer is told about.
    it "is not called so, given the wrong number of arguments" $ do
      let src = Text.unlines
            [ "DECLARE Choice IS ONE OF yes, no"
            , "DECLARE Mid HAS d IS A Choice OF NUMBER"
            , ""
            , "@export Holds"
            , "GIVEN x IS A Mid"
            , "GIVETH A NUMBER"
            , "`holds` MEANS 1"
            ]
      problems src `shouldBe` Right []

  describe "l4_check, which the web editor reads" $ do
    let refused what result = Text.unlines $
          [ "DECLARE Party IS ONE OF alice, bob"
          , "DECLARE Act IS ONE OF ping, pong"
          , ""
          , "@export Refused"
          ] <> what <> [result]
    it "reports an EVENT input as l4 check does" $
      l4CheckDiagnostics (refused ["GIVEN e IS AN EVENT Party Act", "GIVETH A NUMBER"] "`refused` MEANS 1")
        `shouldBe` [("export", 2, "`refused` cannot be deployed, because its input `e` is an EVENT.\nTake the party, the action and the time as separate inputs, and build the event inside the rule.")]
    it "reports a function input as l4 check does" $
      l4CheckDiagnostics (refused ["GIVEN test IS A FUNCTION FROM NUMBER TO BOOLEAN", "GIVETH A NUMBER"] "`refused` MEANS 1")
        `shouldBe` [("export", 2, "`refused` cannot be deployed, because its input `test` is a function.\nPass the values the function would work on, and apply the function inside the rule.")]
    it "reports a MAYBE of a DEONTIC result as l4 check does" $
      l4CheckDiagnostics (refused ["GIVETH A MAYBE (DEONTIC Party Act)"] "`refused` MEANS NOTHING")
        `shouldBe` [("export", 2, "`refused` cannot be deployed, because its result is a MAYBE whose value is a DEONTIC, a contract rule.\nContract rules cannot be deployed yet. Remove the @export; the rule still evaluates in the editor, with its #EVAL and #EVALTRACE.")]
    it "reports a DEONTIC result as l4 check does" $
      l4CheckDiagnostics (refused ["GIVETH A DEONTIC Party Act"] "`refused` MEANS PARTY alice MUST ping WITHIN 3")
        `shouldBe` [("export", 2, "`refused` cannot be deployed, because its result is a DEONTIC, a contract rule.\nContract rules cannot be deployed yet. Remove the @export; the rule still evaluates in the editor, with its #EVAL and #EVALTRACE.")]
    it "reports a GIVEN with no written type as a warning" $
      l4CheckDiagnostics (refused ["GIVEN n", "GIVETH A BOOLEAN"] "`refused` MEANS n > 0")
        `shouldBe` [("export", 2, "`refused` is published with @export, but its input `n` has no written type.\nWrite one in the GIVEN, so that the schema says what to send.")]
    it "has nothing to say of an @export that can be sent" $
      l4CheckDiagnostics (refused ["GIVEN p IS A Party", "GIVETH A Party"] "`refused` MEANS p") `shouldBe` []
    it "knows the types of what the file imports" $
      l4CheckDiagnostics (Text.unlines
        [ "IMPORT time"
        , ""
        , "@export Imported"
        , "GIVEN m IS A `Meridiem Indicator`"
        , "GIVETH A NUMBER"
        , "`imported` MEANS 1"
        ]) `shouldBe` []
    it "does not ask what the exports of a file that does not type-check take" $ do
      let ds = l4CheckDiagnostics (refused ["GIVEN e IS AN EVENT Party Act", "GIVETH A NUMBER"] "`refused` MEANS TRUE")
      ds `shouldNotBe` []
      [s | (s, _, _) <- ds] `shouldSatisfy` all (/= "export")

  describe "exported return type display" $ do
    -- A concrete inferred return type renders normally.
    it "renders a concrete inferred return type" $ do
      let src = Text.unlines
            [ "@export Adds one"
            , "GIVEN `x` IS A NUMBER"
            , "`plus one` MEANS `x` + 1"
            ]
      exportedReturnTypes src `shouldBe` Right [("plus one", "NUMBER")]

    -- A genuinely polymorphic inferred return type must normalise residual
    -- inference variables to stable names (a, b, …), never an edit-order
    -- dependent id like "res184" or "A3" that would make the deployed schema
    -- non-deterministic and trip the breaking-change check.
    it "normalises a residual inference variable to a stable type-variable name" $ do
      let src = Text.unlines
            [ "IMPORT prelude"
            , ""
            , "@export Empty list"
            , "`xs` MEANS EMPTY"
            ]
      case exportedReturnTypes src of
        Left errs -> fail $ "Fatal: " ++ show errs
        Right rts -> do
          rts `shouldBe` [("xs", "LIST OF a")]
          -- And crucially: no raw inference-variable id leaks.
          all (not . Text.isInfixOf "res" . snd) rts `shouldBe` True
