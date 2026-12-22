{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}
module ExportValidationSpec (spec) where

import Test.Hspec
import Control.Exception (evaluate)
import Data.Aeson (Value (..), decodeStrict)
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (toList)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text
import System.Timeout (timeout)

import L4.API (l4Check)

import L4.API.VirtualFS (VFS, checkWithImports, emptyVFS, vfsFromList)
import L4.Export (AssumeKind (..), ExportError (..), ExportSite (..), assumesFromModule, ExportedFunction(..), ExportedParam(..), checkExports, exportErrorCode, getExportedFunctions, enrichReturnTypes, prettyExportError)
import L4.Export.Shape (JsonField (..), JsonShape (..), Unsendable (..), jsonShape, moduleDeclares, shapeEnvFromDeclares, unsendableWhat)
import L4.Import.Resolution (ResolvedImport (..), TypeCheckWithDepsResult(..))
import L4.Parser.SrcSpan (SrcPos(..), SrcRange(..))
import L4.Print (prettyTypeForDisplay)
import qualified L4.TypeCheck as TC
import L4.Syntax (AppForm (..), Assume (..), getActual, nameToText)
import L4.TypeCheck (prettyCheckErrorWithContext, severity)
import L4.TypeCheck.Types (CheckResult (..), UntypedAssumeSite(..), CheckErrorWithContext(..), CheckError(..), Severity(..))

-- | The problems 'checkExports' finds in a snippet, which may import modules of
-- the VFS (or 'Left' on fatal failure). The types that the snippet's imports
-- declare are known to the check, as they are to the editor and the service
-- (@exportErrorsOf@ of "L4.API", which also asks that the file type-checks;
-- this does not, so that the words of the advice can be read for a file that
-- the type checker refuses as well).
exportProblemsIn :: VFS -> Text -> Either [Text] [ExportError]
exportProblemsIn vfs source =
  case checkWithImports vfs source of
    Left errs -> Left errs
    Right r ->
      let imported = [ri.riTypeChecked.program | ri <- r.tcdResolvedImports]
          declares = foldMap moduleDeclares (r.tcdModule : imported)
      in Right (checkExports (shapeEnvFromDeclares declares r.tcdEntityInfo) imported r.tcdModule)

-- | The problems 'checkExports' finds in a snippet that imports nothing.
exportProblems :: Text -> Either [Text] [ExportError]
exportProblems = exportProblemsIn emptyVFS

-- | The problems 'checkExports' finds in a snippet that imports the module
-- @lib@, the first argument.
exportProblemsWithLib :: Text -> Text -> Either [Text] [ExportError]
exportProblemsWithLib lib = exportProblemsIn (vfsFromList [("lib", lib)])

-- | The words that go with each problem found by 'exportProblemsWithLib'.
wordsWithLib :: Text -> Text -> Either [Text] [[Text]]
wordsWithLib lib = fmap (map prettyExportError) . exportProblemsWithLib lib

-- | The inputs of each @\@export@ of a snippet, as the schema lists them: its
-- GIVENs, then the ASSUMEs of the file that it reads, itself or through the
-- rules that it calls.
exportInputNames :: Text -> Either [Text] [(Text, [Text])]
exportInputNames source =
  case checkWithImports emptyVFS source of
    Left errs -> Left errs
    Right r -> Right
      [ (ef.exportName, map (.paramName) ef.exportParams)
      | ef <- getExportedFunctions r.tcdModule
      ]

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
problems = problemsIn emptyVFS

-- | As 'problems', for a snippet that imports the module @lib@.
problemsWithLib :: Text -> Text -> Either [Text] [Problem]
problemsWithLib lib = problemsIn (vfsFromList [("lib", lib)])

problemsIn :: VFS -> Text -> Either [Text] [Problem]
problemsIn vfs = fmap (map summarise) . exportProblemsIn vfs
 where
  summarise = \case
    ExportUnsendable range fn site why ->
      (line range, nameToText (getActual fn), siteName site, unsendableWhat why)
    ExportUntypedGiven range fn input ->
      (line range, nameToText (getActual fn), Just (nameToText (getActual input)), "no written type")
    ExportAssumeReached range fn assume via _ ->
      ( line range
      , nameToText (getActual fn)
      , Just (nameToText (getActual assume))
      , case via of
          [] -> "an import"
          _ -> "through " <> Text.intercalate " > " [nameToText (getActual v) | v <- via]
      )
  line = fmap (\rg -> rg.start.line)
  siteName = \case
    ExportInput n -> Just (nameToText (getActual n))
    ExportAssumedInput n -> Just (nameToText (getActual n))
    ExportAssumedAbstract n -> Just (nameToText (getActual n))
    ExportAssumedPlaceholder n -> Just (nameToText (getActual n))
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

    -- An ASSUME of the file is an input of an @export that reads it, itself or
    -- through another rule of the file, and the check says nothing. One that an
    -- imported module declares cannot be supplied: an @export that reads it,
    -- itself or through a rule of either file, is refused. An ASSUME with no
    -- written type that an @export reads is a type error in either file, so the
    -- examples of it are below ("an ASSUME written with no type").
    describe "an ASSUME that an export reaches" $ do
      let rateLib = "ASSUME rate IS A NUMBER\n"
          helperOfRate =
            [ "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`helper` n MEANS n TIMES rate"
            , ""
            ]
          -- the ASSUME is in the file, and a helper of the file reads it
          ownSrc exported = Text.unlines (["ASSUME rate IS A NUMBER", ""] ++ helperOfRate ++ exported)
          -- the ASSUME is in the module lib ('rateLib'), and a helper of the file reads it
          viaSrc exported = Text.unlines (["IMPORT lib", ""] ++ helperOfRate ++ exported)

      it "takes an ASSUME of the file that only a helper reads as an input of the export, and says nothing" $ do
        let src = ownSrc
              [ "@export Via"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`via` n MEANS `helper` n"
              ]
        problems src `shouldBe` Right []
        exportInputNames src `shouldBe` Right [("via", ["n", "rate"])]
        noTypeError src

      it "refuses an ASSUME of an imported module that only a helper of the file reads, and names the helper" $ do
        let src = viaSrc
              [ "@export Via"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`via` n MEANS `helper` n"
              ]
        problemsWithLib rateLib src `shouldBe` Right [(Just 7, "via", Just "rate", "through helper")]

      it "takes an ASSUME of the file that the body reads and a helper reads too as one input, and says nothing" $ do
        let src = ownSrc
              [ "@export Both"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`both` n MEANS `helper` n PLUS rate"
              ]
        problems src `shouldBe` Right []
        exportInputNames src `shouldBe` Right [("both", ["n", "rate"])]

      it "refuses an ASSUME of an imported module that the body reads and a helper reads too, once for each way to it" $ do
        let src = viaSrc
              [ "@export Both"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`both` n MEANS `helper` n PLUS rate"
              ]
        problemsWithLib rateLib src `shouldBe` Right
          [ (Just 7, "both", Just "rate", "an import")
          , (Just 7, "both", Just "rate", "through helper")
          ]

      it "names the whole path, outermost first, through a rule of the file and a rule of an import" $ do
        let lib = Text.unlines
              [ "ASSUME rate IS A NUMBER"
              , ""
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`inner` n MEANS n TIMES rate"
              ]
            src = Text.unlines
              [ "IMPORT lib"
              , ""
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`middle` n MEANS `inner` n"
              , ""
              , "@export Top"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`top` n MEANS `middle` n"
              ]
        problemsWithLib lib src `shouldBe` Right [(Just 7, "top", Just "rate", "through middle > inner")]

      it "accepts an ASSUME of the file that only the body reads, and a helper that reads none" $ do
        let src = ownSrc
              [ "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`plain` n MEANS n PLUS 1"
              , ""
              , "@export Direct"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`direct` n MEANS `plain` n PLUS rate"
              ]
        problems src `shouldBe` Right []

      it "does not follow a rule twice, or loop on a rule that calls itself, on its way to an ASSUME of an imported module" $ do
        let src = Text.unlines
              [ "IMPORT lib"
              , ""
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`again` n MEANS IF n EQUALS 0 THEN rate ELSE `again` (n MINUS 1)"
              , ""
              , "@export Loop"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`loop` n MEANS `again` n PLUS `again` n"
              ]
        problemsWithLib rateLib src `shouldBe` Right [(Just 7, "loop", Just "rate", "through again")]

      it "refuses an ASSUME that an imported module declares and the body reads" $ do
        let lib = Text.unlines
              [ "ASSUME rate IS A NUMBER"
              ]
            src = Text.unlines
              [ "IMPORT lib"
              , ""
              , "@export Imported"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`imported` n MEANS n PLUS rate"
              ]
        problemsWithLib lib src `shouldBe` Right [(Just 3, "imported", Just "rate", "an import")]

      it "refuses an ASSUME that an imported helper reads" $ do
        let lib = Text.unlines
              [ "ASSUME rate IS A NUMBER"
              , ""
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`scaled` n MEANS n TIMES rate"
              ]
            src = Text.unlines
              [ "IMPORT lib"
              , ""
              , "@export Scaled again"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`scaled again` n MEANS `scaled` n"
              ]
        problemsWithLib lib src `shouldBe` Right [(Just 3, "scaled again", Just "rate", "through scaled")]

      -- A call with named arguments is a different node of the syntax tree
      -- from a positional call, and a helper called that way reads the ASSUME
      -- all the same.
      it "refuses an ASSUME of an imported module that a helper called with named arguments reads" $ do
        let src = viaSrc
              [ "@export Via named"
              , "GIVEN m IS A NUMBER"
              , "GIVETH A NUMBER"
              , "`via named` m MEANS `helper` WITH n IS m"
              ]
        problemsWithLib rateLib src `shouldBe` Right [(Just 7, "via named", Just "rate", "through helper")]

      -- Desugaring turns a computed field into a rule of the field's name, and
      -- `p's age` is a projection, not a call.
      it "refuses an ASSUME of an imported module that a computed field reads, through the field's name" $ do
        let lib = "ASSUME `as at year` IS A NUMBER\n"
            src = Text.unlines
              [ "IMPORT lib"
              , ""
              , "DECLARE Person HAS"
              , "  `birth year` IS A NUMBER"
              , "  `age` IS A NUMBER"
              , "    MEANS `as at year` - `birth year`"
              , ""
              , "@export Age of"
              , "GIVEN p IS A Person"
              , "GIVETH A NUMBER"
              , "`age of` p MEANS p's `age`"
              ]
        problemsWithLib lib src `shouldBe` Right [(Just 8, "age of", Just "as at year", "through age")]

      -- The prelude's TBD is a REFUSE, not an ASSUME: a rule that reads it has
      -- nothing for the boundary to supply, so the check reports nothing, and the
      -- rule answers wherever the TBD is not reached.
      describe "the prelude's TBD" $ do
        let draft body =
              [ "IMPORT prelude"
              , ""
              ] ++ body ++
              [ "@export Draft"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              ]

        it "is not refused when the exported rule reads it" $ do
          let src = Text.unlines $ draft []
                ++ [ "`draft` n MEANS IF n > 0 THEN n ELSE TBD" ]
          problems src `shouldBe` Right []

        it "is not refused when a helper reads it" $ do
          let src = Text.unlines $ draft
                [ "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`pending` n MEANS IF n > 0 THEN n ELSE TBD"
                , ""
                ]
                ++ [ "`draft` n MEANS `pending` n" ]
          problems src `shouldBe` Right []

        it "is refused when a rule of an imported module that is called TBD is an ASSUME" $ do
          let lib = "ASSUME TBD IS A NUMBER\n"
              src = Text.unlines
                [ "IMPORT lib"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`pending` n MEANS n TIMES TBD"
                , ""
                , "@export Draft"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`draft` n MEANS `pending` n"
                ]
          problemsWithLib lib src `shouldBe` Right [(Just 7, "draft", Just "TBD", "through pending")]

        it "is an input, and no ASSUME is refused, when a rule of the file that is called TBD is an ASSUME that a helper reads" $ do
          let src = Text.unlines
                [ "ASSUME TBD IS A NUMBER"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`pending` n MEANS n TIMES TBD"
                , ""
                , "@export Draft"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`draft` n MEANS `pending` n"
                ]
          problems src `shouldBe` Right []
          exportInputNames src `shouldBe` Right [("draft", ["n", "TBD"])]

      describe "the words of the refusal" $ do
        it "say that the exported rule reads an ASSUME that an imported module declares" $ do
          let lib = "ASSUME rate IS A NUMBER\n"
              src = Text.unlines
                [ "IMPORT lib"
                , ""
                , "@export Imported"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`imported` n MEANS n PLUS rate"
                ]
          fmap (map prettyExportError) (exportProblemsIn (vfsFromList [("lib", lib)]) src) `shouldBe` Right
            [ [ "`imported` cannot be deployed, because it reads the ASSUME `rate`, which an imported module declares."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it. Pass `rate` in as a GIVEN."
              ]
            ]
          fmap (map exportErrorCode) (exportProblemsIn (vfsFromList [("lib", lib)]) src)
            `shouldBe` Right ["check/export-assume-reached"]

        it "are given for each way to it, when the body reads an ASSUME of an imported module and a helper reads it too" $ do
          let lib = Text.unlines
                [ "ASSUME rate IS A NUMBER"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`scaled` n MEANS n TIMES rate"
                ]
              src = Text.unlines
                [ "IMPORT lib"
                , ""
                , "@export Both"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`both` n MEANS `scaled` n PLUS rate"
                ]
          wordsWithLib lib src `shouldBe` Right
            [ [ "`both` cannot be deployed, because it reads the ASSUME `rate`, which an imported module declares."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it. Pass `rate` in as a GIVEN."
              ]
            , [ "`both` cannot be deployed, because it reaches the ASSUME `rate` through `scaled`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it. Pass `rate` in as a GIVEN."
              ]
            ]

        it "name each rule of a path of two, outermost first, joined by \", then \"" $ do
          let lib = Text.unlines
                [ "ASSUME rate IS A NUMBER"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`inner` n MEANS n TIMES rate"
                ]
              src = Text.unlines
                [ "IMPORT lib"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`middle` n MEANS `inner` n"
                , ""
                , "@export Top"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`top` n MEANS `middle` n"
                ]
          wordsWithLib lib src `shouldBe` Right
            [ [ "`top` cannot be deployed, because it reaches the ASSUME `rate` through `middle`, then `inner`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it. Pass `rate` in as a GIVEN."
              ]
            ]

      -- An input of function type is refused too ('UFunction'), so "Pass it in
      -- as a GIVEN" would lead to a second refusal: the advice for a function
      -- is to define it.
      describe "an ASSUME of function type that an imported module declares" $ do
        let defineIt = "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it does not take a function as an input. Define `the test` with a DECIDE or MEANS instead of assuming it."
            -- the module lib declares the ASSUME, and a helper of the file applies it
            libOf declares assumed = Text.unlines (declares ++ ["ASSUME `the test` IS " <> assumed])
            reachedThrough =
              Text.unlines
                [ "IMPORT lib"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A BOOLEAN"
                , "`passes` n MEANS `the test` OF n"
                , ""
                , "@export Apply the test"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A BOOLEAN"
                , "`apply it` n MEANS `passes` n"
                ]
            kindsOf = fmap (map (\case ExportAssumeReached _ _ _ _ k -> Just k; _ -> Nothing))

        it "says to define it, and not to pass it in as a GIVEN, when a helper of the file applies it" $ do
          let lib = libOf [] "A FUNCTION FROM NUMBER TO BOOLEAN"
          problemsWithLib lib reachedThrough `shouldBe` Right [(Just 7, "apply it", Just "the test", "through passes")]
          kindsOf (exportProblemsWithLib lib reachedThrough) `shouldBe` Right [Just AssumedFunction]
          wordsWithLib lib reachedThrough `shouldBe` Right
            [ [ "`apply it` cannot be deployed, because it reaches the ASSUME `the test` through `passes`."
              , defineIt
              ]
            ]

        it "says the same of a function behind a synonym" $ do
          let lib = libOf ["DECLARE `Pred` IS A FUNCTION FROM NUMBER TO BOOLEAN", ""] "A `Pred`"
          kindsOf (exportProblemsWithLib lib reachedThrough) `shouldBe` Right [Just AssumedFunction]

        it "says the same of a function that an imported module declares and the body applies" $ do
          let lib = "ASSUME `the test` IS A FUNCTION FROM NUMBER TO BOOLEAN\n"
              src = Text.unlines
                [ "IMPORT lib"
                , ""
                , "@export Apply the test"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A BOOLEAN"
                , "`apply it` n MEANS `the test` OF n"
                ]
          fmap (map prettyExportError) (exportProblemsIn (vfsFromList [("lib", lib)]) src) `shouldBe` Right
            [ [ "`apply it` cannot be deployed, because it reads the ASSUME `the test`, which an imported module declares."
              , defineIt
              ]
            ]

        it "leaves the advice for a value as it was" $ do
          let lib = Text.unlines
                [ "ASSUME rate IS A NUMBER"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`scaled` n MEANS n TIMES rate"
                ]
          kindsOf (exportProblemsWithLib lib (Text.unlines
            [ "IMPORT lib"
            , ""
            , "@export Scaled again"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`scaled again` n MEANS `scaled` n"
            ])) `shouldBe` Right [Just AssumedValue]

        -- The advice works: the same rule is refused while the function is
        -- assumed, and nothing is refused once it is defined.
        it "as a control, is refused while the function is assumed, and accepted once it is defined" $ do
          let defined = Text.unlines
                [ "GIVEN n IS A NUMBER"
                , "GIVETH A BOOLEAN"
                , "`the test` n MEANS n > 0"
                ]
          problemsWithLib (libOf [] "A FUNCTION FROM NUMBER TO BOOLEAN") reachedThrough
            `shouldBe` Right [(Just 7, "apply it", Just "the test", "through passes")]
          problemsWithLib defined reachedThrough `shouldBe` Right []

      -- The names of the ASSUMEs that a module publishes as inputs, in order.
      let assumeNames m = List.sort [nameToText (getActual n) | MkAssume _ _ (MkAppForm _ n _ _) _ _ <- Map.elems (assumesFromModule m)]

      -- An ASSUME written after a GIVEN, or with an argument in its name
      -- (@GIVEN x IS A NUMBER@, @ASSUME f x IS A NUMBER@), is a function whose
      -- type field holds the result. It is refused as an input exactly as an
      -- ASSUME of function type is, and it is not published as an input.
      describe "an ASSUME with inputs of its own" $ do
        let withF =
              [ "GIVEN x IS A NUMBER"
              , "ASSUME f x IS A NUMBER"
              , ""
              ]
            withH =
              [ "GIVEN x IS A NUMBER"
              , "GIVETH A NUMBER"
              , "ASSUME h x"
              , ""
              ]
            -- No argument is written in its head: the GIVEN above it gives it
            -- its input (jl4/examples/ok/signatures.l4, `GIVEN x IS A BOOLEAN`,
            -- `GIVETH A NUMBER`, `ASSUME h`), and the type checker fills in the
            -- argument.
            withBare =
              [ "GIVEN x IS A NUMBER"
              , "GIVETH A NUMBER"
              , "ASSUME hbare"
              , ""
              ]
            helperOf assumed =
              [ "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "helper n MEANS " <> assumed <> " n"
              , ""
              ]
            exported name body =
              [ "@export Export it"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , name <> " n MEANS " <> body
              ]
            kindsOf = fmap (map (\case ExportAssumeReached _ _ _ _ k -> Just k; _ -> Nothing))
            defineIt name = "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it does not take a function as an input. Define `" <> name <> "` with a DECIDE or MEANS instead of assuming it."

        -- Of the file, it is the type checker that refuses one that an @export
        -- reads (R-X4, "validateExportInputs, app-form ASSUME" below), and the
        -- export check leaves it to the type checker. One that an imported
        -- module declares is the export check's, as an ASSUME of function type
        -- is wherever it is.
        it "is refused by the type checker, and not by the export check, when the file declares it and the body or a helper reads it" $ do
          let direct = Text.unlines (withF ++ exported "directF" "f n")
              viaHelper = Text.unlines (withF ++ helperOf "f" ++ exported "viaF" "helper n")
          exportArityErrors direct `shouldBe` Right [1]
          exportArityErrors viaHelper `shouldBe` Right [1]
          problems direct `shouldBe` Right []
          problems viaHelper `shouldBe` Right []

        it "refuses one that an imported module declares and the body reads, as it refuses an ASSUME of function type" $ do
          let libF = Text.unlines withF
              libG = "ASSUME g IS A FUNCTION FROM NUMBER TO NUMBER\n"
              readsF = Text.unlines ("IMPORT lib" : "" : exported "directF" "f n")
              readsG = Text.unlines ("IMPORT lib" : "" : exported "directG" "g n")
          problemsWithLib libF readsF `shouldBe` Right [(Just 3, "directF", Just "f", "an import")]
          problemsWithLib libG readsG `shouldBe` Right [(Just 3, "directG", Just "g", "an import")]
          kindsOf (exportProblemsWithLib libF readsF) `shouldBe` Right [Just AssumedFunction]
          kindsOf (exportProblemsWithLib libG readsG) `shouldBe` Right [Just AssumedFunction]
          -- The rule applies the function already, so "apply the function inside
          -- the rule" is no advice for an ASSUME: it is to be defined.
          wordsWithLib libF readsF `shouldBe` Right
            [ [ "`directF` cannot be deployed, because it reads the ASSUME `f`, which an imported module declares."
              , defineIt "f"
              ]
            ]
          wordsWithLib libG readsG `shouldBe` Right
            [ [ "`directG` cannot be deployed, because it reads the ASSUME `g`, which an imported module declares."
              , defineIt "g"
              ]
            ]
          fmap (map exportErrorCode) (exportProblemsWithLib libF readsF) `shouldBe` Right ["check/export-assume-reached"]
          fmap (map exportErrorCode) (exportProblemsWithLib libG readsG) `shouldBe` Right ["check/export-assume-reached"]

        it "refuses one with its type in a GIVETH that an imported module declares and the body reads" $ do
          let src = Text.unlines ("IMPORT lib" : "" : exported "directH" "h n")
          problemsWithLib (Text.unlines withH) src `shouldBe` Right [(Just 3, "directH", Just "h", "an import")]

        it "as a control, refuses one that an imported module declares with a GIVEN above it and no argument written in its head, read directly and through a helper" $ do
          let lib = Text.unlines withBare
              direct = Text.unlines ("IMPORT lib" : "" : exported "directB" "hbare n")
              viaHelper = Text.unlines ("IMPORT lib" : "" : helperOf "hbare" ++ exported "viaB" "helper n")
          problemsWithLib lib direct `shouldBe` Right [(Just 3, "directB", Just "hbare", "an import")]
          problemsWithLib lib viaHelper `shouldBe` Right [(Just 7, "viaB", Just "hbare", "through helper")]
          kindsOf (exportProblemsWithLib lib viaHelper) `shouldBe` Right [Just AssumedFunction]

        it "says to define one that an imported module declares when a helper of the file reads it" $ do
          let lib = Text.unlines withF
              src = Text.unlines ("IMPORT lib" : "" : helperOf "f" ++ exported "viaF" "helper n")
          problemsWithLib lib src `shouldBe` Right [(Just 7, "viaF", Just "f", "through helper")]
          kindsOf (exportProblemsWithLib lib src) `shouldBe` Right [Just AssumedFunction]
          wordsWithLib lib src `shouldBe` Right
            [ [ "`viaF` cannot be deployed, because it reaches the ASSUME `f` through `helper`."
              , defineIt "f"
              ]
            ]

        it "says to define one with its type in a GIVETH that an imported module declares when a helper of the file reads it" $ do
          let lib = Text.unlines withH
              src = Text.unlines ("IMPORT lib" : "" : helperOf "h" ++ exported "viaH" "helper n")
          problemsWithLib lib src `shouldBe` Right [(Just 7, "viaH", Just "h", "through helper")]
          kindsOf (exportProblemsWithLib lib src) `shouldBe` Right [Just AssumedFunction]

        it "says to define it when an imported module declares it" $ do
          let lib = Text.unlines withF
              src = Text.unlines ("IMPORT lib" : "" : exported "imported" "f n")
          fmap (map prettyExportError) (exportProblemsIn (vfsFromList [("lib", lib)]) src) `shouldBe` Right
            [ [ "`imported` cannot be deployed, because it reads the ASSUME `f`, which an imported module declares."
              , defineIt "f"
              ]
            ]

        it "is not published as an input: only the ASSUMEs that are values are" $ do
          let src = Text.unlines
                ( [ "ASSUME rate IS A NUMBER", "", "ASSUME g IS A FUNCTION FROM NUMBER TO NUMBER", "" ]
                ++ withF ++ withH )
          fmap (assumeNames . (.tcdModule)) (checkWithImports emptyVFS src) `shouldBe` Right ["rate"]

      -- "Pass it in as a GIVEN" is the advice only for an ASSUME that a GIVEN
      -- of its type would accept: for any other, a GIVEN is refused with the
      -- reason that its type has no shape, and the advice is to define it.
      describe "an ASSUME whose type has no shape" $ do
        let -- the module lib declares the ASSUME and what its type needs, and a
            -- helper of the file reads it
            reachedThrough declares assumed callee =
              ( Text.unlines (declares ++ ["", "ASSUME " <> assumed])
              , Text.unlines
                  [ "IMPORT lib"
                  , ""
                  , "GIVEN n IS A NUMBER"
                  , "GIVETH A NUMBER"
                  , "helper n MEANS " <> callee
                  , ""
                  , "@export Export it"
                  , "GIVEN n IS A NUMBER"
                  , "GIVETH A NUMBER"
                  , "viaX n MEANS helper n"
                  ]
              )
            -- the file declares the ASSUME, and a helper of the file reads it
            ownReachedThrough declares assumed callee =
              Text.unlines $
                declares ++
                [ ""
                , "ASSUME " <> assumed
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "helper n MEANS " <> callee
                , ""
                , "@export Export it"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "viaX n MEANS helper n"
                ]
            wordsOf src = fmap (map prettyExportError) (exportProblems src)
            wordsOfLib (lib, src) = wordsWithLib lib src
            codesOfLib (lib, src) = fmap (map exportErrorCode) (exportProblemsWithLib lib src)
            advice what name = "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it cannot take `" <> name <> "` as an input, because it is " <> what <> ". Define `" <> name <> "` with a DECIDE or MEANS instead of assuming it."
            partiesAndActs = ["DECLARE Party IS ONE OF alice, bob", "DECLARE Act IS ONE OF ping, pong"]

        it "says what is wrong with a record that has a function in a field, and to define it, when an imported module declares the ASSUME and a helper reads it" $ do
          let src = reachedThrough
                [ "DECLARE R HAS g IS A FUNCTION FROM NUMBER TO NUMBER"
                , ""
                , "GIVEN h IS A FUNCTION FROM NUMBER TO NUMBER"
                , "GIVETH A NUMBER"
                , "applyOne h MEANS h 1"
                ]
                "r IS AN R" "applyOne (r's g)"
          wordsOfLib src `shouldBe` Right
            [ [ "`viaX` cannot be deployed, because it reaches the ASSUME `r` through `helper`."
              , advice "of a record type `R` whose field `g` is a function" "r"
              ]
            ]
          codesOfLib src `shouldBe` Right ["check/export-assume-reached"]

        it "says the same of an EVENT" $ do
          let src = reachedThrough
                (partiesAndActs ++ ["", "GIVEN x IS AN EVENT Party Act", "GIVETH A NUMBER", "takesE x MEANS 1"])
                "e IS AN EVENT Party Act" "takesE e"
          wordsOfLib src `shouldBe` Right
            [ [ "`viaX` cannot be deployed, because it reaches the ASSUME `e` through `helper`."
              , advice "an EVENT" "e"
              ]
            ]

        it "says the same of a DEONTIC" $ do
          let src = reachedThrough
                (partiesAndActs ++ ["", "GIVEN x IS A DEONTIC Party Act", "GIVETH A NUMBER", "takesD x MEANS 1"])
                "d IS A DEONTIC Party Act" "takesD d"
          wordsOfLib src `shouldBe` Right
            [ [ "`viaX` cannot be deployed, because it reaches the ASSUME `d` through `helper`."
              , advice "a DEONTIC, a contract rule" "d"
              ]
            ]

        it "keeps the advice to pass in a record that a GIVEN would accept, when an imported module declares it" $ do
          let src = reachedThrough
                [ "DECLARE P HAS age IS A NUMBER", "", "GIVEN q IS A P", "GIVETH A NUMBER", "ageOf q MEANS q's age" ]
                "p IS A P" "ageOf p"
          wordsOfLib src `shouldBe` Right
            [ [ "`viaX` cannot be deployed, because it reaches the ASSUME `p` through `helper`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it. Pass `p` in as a GIVEN."
              ]
            ]

        -- Declared in the file, and read by a helper of the file, it is an input
        -- of the export, and what is wrong with its type is what is wrong with
        -- an input whose type is the same: the words of a read by the body, below.
        it "is refused as an input, in the words of a read by the body, when the file declares it and a helper reads it" $ do
          let fnInRecord = ownReachedThrough
                [ "DECLARE R HAS g IS A FUNCTION FROM NUMBER TO NUMBER"
                , ""
                , "GIVEN h IS A FUNCTION FROM NUMBER TO NUMBER"
                , "GIVETH A NUMBER"
                , "applyOne h MEANS h 1"
                ]
                "r IS AN R" "applyOne (r's g)"
              anEvent = ownReachedThrough
                (partiesAndActs ++ ["", "GIVEN x IS AN EVENT Party Act", "GIVETH A NUMBER", "takesE x MEANS 1"])
                "e IS AN EVENT Party Act" "takesE e"
              aDeontic = ownReachedThrough
                (partiesAndActs ++ ["", "GIVEN x IS A DEONTIC Party Act", "GIVETH A NUMBER", "takesD x MEANS 1"])
                "d IS A DEONTIC Party Act" "takesD d"
          wordsOf fnInRecord `shouldBe` Right
            [ [ "`viaX` cannot be deployed, because its input `r` is of a record type `R` whose field `g` is a function."
              , "Define `r` with a DECIDE or MEANS instead of assuming it."
              ]
            ]
          wordsOf anEvent `shouldBe` Right
            [ [ "`viaX` cannot be deployed, because its input `e` is an EVENT."
              , "Define `e` with a DECIDE or MEANS instead of assuming it."
              ]
            ]
          wordsOf aDeontic `shouldBe` Right
            [ [ "`viaX` cannot be deployed, because its input `d` is a DEONTIC, a contract rule."
              , "Define `d` with a DECIDE or MEANS instead of assuming it."
              ]
            ]

        it "as a control, takes a record that a GIVEN would accept as an input when the file declares it and a helper reads it" $ do
          let src = ownReachedThrough
                [ "DECLARE P HAS age IS A NUMBER", "", "GIVEN q IS A P", "GIVETH A NUMBER", "ageOf q MEANS q's age" ]
                "p IS A P" "ageOf p"
          problems src `shouldBe` Right []
          exportInputNames src `shouldBe` Right [("viaX", ["n", "p"])]

        -- The same ASSUMEs read by the body of the exported rule itself: the
        -- first line is the refusal of a GIVEN of that type. The second is to
        -- define the ASSUME, since an ASSUME is not passed in, whatever the
        -- reason, except for a type that stands for any type (@TBD1@), for
        -- which no definition gives a value of every type and the hint of the
        -- type is given, as a GIVEN of it gets.
        let readDirectly declares assumed call =
              Text.unlines $
                declares ++
                [ ""
                , "ASSUME " <> assumed
                , ""
                , "@export Export it"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "direct n MEANS " <> call
                ]
            define name = "Define `" <> name <> "` with a DECIDE or MEANS instead of assuming it."

        it "says to define a record with a function in a field that the body reads itself" $ do
          let src = readDirectly
                [ "DECLARE R HAS g IS A FUNCTION FROM NUMBER TO NUMBER"
                , ""
                , "GIVEN h IS A FUNCTION FROM NUMBER TO NUMBER"
                , "GIVETH A NUMBER"
                , "applyOne h MEANS h 1"
                ]
                "r IS AN R" "applyOne (r's g)"
          wordsOf src `shouldBe` Right
            [ [ "`direct` cannot be deployed, because its input `r` is of a record type `R` whose field `g` is a function."
              , define "r"
              ]
            ]
          fmap (map exportErrorCode) (exportProblems src) `shouldBe` Right ["check/export-function-input"]

        it "says to define an EVENT that the body reads itself" $ do
          let src = readDirectly
                (partiesAndActs ++ ["", "GIVEN x IS AN EVENT Party Act", "GIVETH A NUMBER", "takesE x MEANS 1"])
                "e IS AN EVENT Party Act" "takesE e"
          wordsOf src `shouldBe` Right
            [ [ "`direct` cannot be deployed, because its input `e` is an EVENT."
              , define "e"
              ]
            ]
          fmap (map exportErrorCode) (exportProblems src) `shouldBe` Right ["check/export-event-type"]

        it "says to define a DEONTIC that the body reads itself" $ do
          let src = readDirectly
                (partiesAndActs ++ ["", "GIVEN x IS A DEONTIC Party Act", "GIVETH A NUMBER", "takesD x MEANS 1"])
                "d IS A DEONTIC Party Act" "takesD d"
          wordsOf src `shouldBe` Right
            [ [ "`direct` cannot be deployed, because its input `d` is a DEONTIC, a contract rule."
              , define "d"
              ]
            ]
          fmap (map exportErrorCode) (exportProblems src) `shouldBe` Right ["check/export-deontic-type"]

        -- Defining the ASSUME is what makes the rule deployable, whenever its
        -- result is not refused itself.
        it "as a control, accepts the rule that reads a DEONTIC once the DEONTIC is defined" $ do
          let src = Text.unlines $
                partiesAndActs ++
                [ ""
                , "GIVETH A DEONTIC Party Act"
                , "d MEANS PARTY alice MUST ping"
                , ""
                , "GIVEN x IS A DEONTIC Party Act"
                , "GIVETH A NUMBER"
                , "takesD x MEANS 1"
                , ""
                , "@export Export it"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "direct n MEANS takesD d"
                ]
          problems src `shouldBe` Right []

        -- The line for the input says to define the ASSUME, which this series
        -- changed (on main it is the hint for a DEONTIC, as the result's is); the
        -- result's line is the hint for a DEONTIC, as it was. The example pins
        -- the two together.
        it "gives a rule that returns a DEONTIC it reads a line for its input and its own for its result" $ do
          let src = Text.unlines $
                partiesAndActs ++
                [ ""
                , "ASSUME d IS A DEONTIC Party Act"
                , ""
                , "@export Contract"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A DEONTIC Party Act"
                , "c n MEANS d"
                ]
          wordsOf src `shouldBe` Right
            [ [ "`c` cannot be deployed, because its input `d` is a DEONTIC, a contract rule."
              , define "d"
              ]
            , [ "`c` cannot be deployed, because its result is a DEONTIC, a contract rule."
              , "Contract rules cannot be deployed yet. Remove the @export; the rule still evaluates in the editor, with its #EVAL and #EVALTRACE."
              ]
            ]

      -- The type of an ASSUME is the one after IS A or, with none, the one in
      -- the GIVETH above it: the type checker reads the two as one. And a
      -- GIVEN that is a type (@GIVEN a IS A TYPE@) quantifies the ASSUME and is
      -- no input of it (jl4/examples/ok/tbd.l4).
      describe "an ASSUME whose type is in a GIVETH" $ do
        let functionAssume =
              [ "GIVETH A FUNCTION FROM NUMBER TO NUMBER"
              , "ASSUME g"
              , ""
              ]
            helperReading name =
              [ "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "helperG n MEANS " <> name <> " n"
              , ""
              ]
            exportOf name body =
              [ "@export Export it"
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , name <> " n MEANS " <> body
              ]
            wordsOf src = fmap (map prettyExportError) (exportProblems src)
            -- the module lib declares the ASSUME, and the file reads it
            importing = ["IMPORT lib", ""]

        it "is refused as an input of function type when the body reads it, and to be defined" $ do
          let src = Text.unlines (functionAssume ++ exportOf "readsG" "g n")
          problems src `shouldBe` Right [(Just 4, "readsG", Just "g", "a function")]
          wordsOf src `shouldBe` Right
            [ [ "`readsG` cannot be deployed, because its input `g` is a function."
              , "Define `g` with a DECIDE or MEANS instead of assuming it."
              ]
            ]

        it "says to define it, and not to pass it in as a GIVEN, when an imported module declares it and a helper reads it" $ do
          let lib = Text.unlines functionAssume
              src = Text.unlines (importing ++ helperReading "g" ++ exportOf "viaG" "helperG n")
          problemsWithLib lib src `shouldBe` Right [(Just 7, "viaG", Just "g", "through helperG")]
          wordsWithLib lib src `shouldBe` Right
            [ [ "`viaG` cannot be deployed, because it reaches the ASSUME `g` through `helperG`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it does not take a function as an input. Define `g` with a DECIDE or MEANS instead of assuming it."
              ]
            ]

        it "is refused as an input of function type, in the words of a read by the body, when the file declares it and a helper reads it" $ do
          let src = Text.unlines (functionAssume ++ helperReading "g" ++ exportOf "viaG" "helperG n")
          problems src `shouldBe` Right [(Just 8, "viaG", Just "g", "a function")]
          wordsOf src `shouldBe` Right
            [ [ "`viaG` cannot be deployed, because its input `g` is a function."
              , "Define `g` with a DECIDE or MEANS instead of assuming it."
              ]
            ]

        it "gives the reason, and says to define it, for a record with a function in a field, when an imported module declares the ASSUME and a helper reads it" $ do
          let lib = Text.unlines
                [ "DECLARE R HAS g IS A FUNCTION FROM NUMBER TO NUMBER"
                , ""
                , "GIVEN h IS A FUNCTION FROM NUMBER TO NUMBER"
                , "GIVETH A NUMBER"
                , "applyOne h MEANS h 1"
                , ""
                , "GIVETH AN R"
                , "ASSUME r"
                ]
              src = Text.unlines
                [ "IMPORT lib"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "helperR n MEANS applyOne (r's g)"
                , ""
                , "@export Export it"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "viaR n MEANS helperR n"
                ]
          wordsWithLib lib src `shouldBe` Right
            [ [ "`viaR` cannot be deployed, because it reaches the ASSUME `r` through `helperR`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it cannot take `r` as an input, because it is of a record type `R` whose field `g` is a function. Define `r` with a DECIDE or MEANS instead of assuming it."
              ]
            ]

        let valueGiveth =
              [ "GIVETH A NUMBER"
              , "ASSUME rate"
              , ""
              ]

        it "is published as an input of that type" $ do
          let direct = Text.unlines (valueGiveth ++ exportOf "readsRate" "n PLUS rate")
          fmap (lookup "rate") (inputShapes direct) `shouldBe` Right (Just (Right JNumber))

        -- These hold whether the type is read from the GIVETH or not: a value of
        -- the file is accepted, read directly or by a helper, and one that an
        -- imported module declares is told to be passed in.
        it "as a control, is accepted when read directly" $ do
          problems (Text.unlines (valueGiveth ++ exportOf "readsRate" "n PLUS rate")) `shouldBe` Right []

        it "as a control, keeps the advice to pass it in when an imported module declares it and a helper reads it" $ do
          let viaHelper = Text.unlines (importing ++ helperReading "rate" ++ exportOf "viaRate" "helperG n")
          wordsWithLib (Text.unlines valueGiveth) viaHelper `shouldBe` Right
            [ [ "`viaRate` cannot be deployed, because it reaches the ASSUME `rate` through `helperG`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it. Pass `rate` in as a GIVEN."
              ]
            ]

        it "as a control, is accepted when the file declares it and a helper reads it" $ do
          let viaHelper = Text.unlines (valueGiveth ++ helperReading "rate" ++ exportOf "viaRate" "helperG n")
          problems viaHelper `shouldBe` Right []
          fmap (lookup "rate") (inputShapes viaHelper) `shouldBe` Right (Just (Right JNumber))

      -- An ASSUME whose whole type is a type variable that it quantifies itself
      -- stands for a value of any type, as the prelude's TBD did before it was
      -- a REFUSE. No input has every type, so it is not told to be passed in or
      -- to be given a type: it is a placeholder, and is told to be a REFUSE.
      describe "an ASSUME that stands for a value of any type" $ do
        let tbd1 =
              [ "GIVEN a IS A TYPE"
              , "GIVETH a"
              , "ASSUME TBD1"
              ]
            tbd2 =
              [ "GIVEN a IS A TYPE"
              , "ASSUME TBD2 IS AN a"
              ]
            readsIt name tbd =
              Text.unlines (tbd ++
                [ ""
                , "@export Export it"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "reads n MEANS " <> name
                ])
            -- the module lib declares the ASSUME, and a helper of the file reads it
            viaHelper name tbd =
              ( Text.unlines tbd
              , Text.unlines
                  [ "IMPORT lib"
                  , ""
                  , "GIVEN n IS A NUMBER"
                  , "GIVETH A NUMBER"
                  , "helperT n MEANS " <> name
                  , ""
                  , "@export Export it"
                  , "GIVEN n IS A NUMBER"
                  , "GIVETH A NUMBER"
                  , "via n MEANS helperT n"
                  ]
              )
            wordsOf src = fmap (map prettyExportError) (exportProblems src)
            wordsOfLib (lib, src) = wordsWithLib lib src
            kindsOf = fmap (map (\case ExportAssumeReached _ _ _ _ k -> Just k; _ -> Nothing))
            placeholder name = "`" <> name <> "` stands for a value of any type, so it is a placeholder and not an input. Define `" <> name <> "` with REFUSE instead of assuming it."
            supply = "An @export supplies an ASSUME only from its own file, and only where its own body reads it; "

        it "is told to be a REFUSE when the exported rule reads it, whether the type is in a GIVETH or after IS A" $ do
          let refusal name =
                [ [ "`reads` cannot be deployed, because its input `" <> name <> "` is of the type `a`."
                  , placeholder name
                  ]
                ]
          wordsOf (readsIt "TBD1" tbd1) `shouldBe` Right (refusal "TBD1")
          wordsOf (readsIt "TBD2" tbd2) `shouldBe` Right (refusal "TBD2")
          fmap (map exportErrorCode) (exportProblems (readsIt "TBD1" tbd1)) `shouldBe` Right ["check/export-unsupported-type"]
          fmap (map exportErrorCode) (exportProblems (readsIt "TBD2" tbd2)) `shouldBe` Right ["check/export-unsupported-type"]

        it "is told to be a REFUSE when an imported module declares it and a helper reads it" $ do
          let refusal name =
                [ [ "`via` cannot be deployed, because it reaches the ASSUME `" <> name <> "` through `helperT`."
                  , supply <> placeholder name
                  ]
                ]
              (lib1, src1) = viaHelper "TBD1" tbd1
          wordsOfLib (viaHelper "TBD1" tbd1) `shouldBe` Right (refusal "TBD1")
          wordsOfLib (viaHelper "TBD2" tbd2) `shouldBe` Right (refusal "TBD2")
          kindsOf (exportProblemsWithLib lib1 src1) `shouldBe` Right [Just AssumedPlaceholder]

        it "is refused as an input, and told to be a REFUSE, when the file declares it and a helper reads it" $ do
          let viaOwnHelper name tbd =
                Text.unlines (tbd ++
                  [ ""
                  , "GIVEN n IS A NUMBER"
                  , "GIVETH A NUMBER"
                  , "helperT n MEANS " <> name
                  , ""
                  , "@export Export it"
                  , "GIVEN n IS A NUMBER"
                  , "GIVETH A NUMBER"
                  , "via n MEANS helperT n"
                  ])
              refusal name =
                [ [ "`via` cannot be deployed, because its input `" <> name <> "` is of the type `a`."
                  , placeholder name
                  ]
                ]
          wordsOf (viaOwnHelper "TBD1" tbd1) `shouldBe` Right (refusal "TBD1")
          wordsOf (viaOwnHelper "TBD2" tbd2) `shouldBe` Right (refusal "TBD2")

        it "is told to be a REFUSE when it holds for all types" $ do
          let src = Text.unlines
                [ "ASSUME anything IS FOR ALL a AN a"
                , ""
                , "@export Read"
                , "GIVETH A NUMBER"
                , "`read it` MEANS 1 + anything"
                ]
          fmap (map (drop 1 . prettyExportError)) (exportProblems src) `shouldBe` Right [[placeholder "anything"]]

        -- A project that has its own copy of a prelude from before TBD was a
        -- REFUSE imports this TBD. The module here is not called prelude,
        -- because the prelude that comes with L4 is found before a module of
        -- the VFS with that name; what the check sees is the same.
        it "is told to be a REFUSE when it is the TBD of an older prelude, read directly or through a helper" $ do
          let oldPrelude = Text.unlines
                [ "-- polymorphic placeholder"
                , "GIVEN"
                , "  a IS A TYPE"
                , "GIVETH AN a"
                , "ASSUME TBD"
                ]
              src = Text.unlines
                [ "IMPORT oldprelude"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`pending` n MEANS IF n > 0 THEN n ELSE TBD"
                , ""
                , "@export Draft"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`draft` n MEANS `pending` n"
                , ""
                , "@export Draft it directly"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`draft it directly` n MEANS IF n > 0 THEN n ELSE TBD"
                ]
          fmap (map prettyExportError) (exportProblemsIn (vfsFromList [("oldprelude", oldPrelude)]) src) `shouldBe` Right
            [ [ "`draft` cannot be deployed, because it reaches the ASSUME `TBD` through `pending`."
              , supply <> placeholder "TBD"
              ]
            , [ "`draft it directly` cannot be deployed, because it reads the ASSUME `TBD`, which an imported module declares."
              , supply <> placeholder "TBD"
              ]
            ]

        it "as a control, is not a placeholder when its type only mentions the variable, and an imported module declares it" $ do
          let lib = Text.unlines
                [ "GIVEN a IS A TYPE"
                , "ASSUME xs IS A LIST OF a"
                ]
              src = Text.unlines
                [ "IMPORT lib"
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "helperT n MEANS"
                , "  CONSIDER xs"
                , "  WHEN EMPTY THEN n"
                , "  WHEN y FOLLOWED BY ys THEN 0"
                , ""
                , "@export Export it"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "via n MEANS helperT n"
                ]
          wordsWithLib lib src `shouldBe` Right
            [ [ "`via` cannot be deployed, because it reaches the ASSUME `xs` through `helperT`."
              , supply <> "it cannot take `xs` as an input, because it is a list whose elements are each of the type `a`. Give `xs` a type that can be sent, and pass it in as a GIVEN."
              ]
            ]

        it "is not left out of the inputs as a function is" $ do
          let src = Text.unlines (tbd1 ++ [""] ++ tbd2)
          fmap (assumeNames . (.tcdModule)) (checkWithImports emptyVFS src) `shouldBe` Right ["TBD1", "TBD2"]

      -- No value can be written of a type that is itself assumed
      -- (@ASSUME Colour IS A TYPE@, @ASSUME T x IS A TYPE@), so an ASSUME of
      -- one cannot be defined either, and defining the next ASSUME that an
      -- attempt needs only moves the refusal on. Such a type has a shape, the
      -- one of a type with nothing in it ('JOpaque'), so an ASSUME of it is an
      -- input of an export that reads it, and one that an imported module
      -- declares is told to be passed in. What is told to be given a type that
      -- can be sent is an ASSUME whose type has no shape for another reason (a
      -- function in a field of a record) and mentions an assumed type as well.
      describe "an ASSUME of an assumed type" $ do
        let readsAssumed declares assumed call =
              Text.unlines $
                declares ++
                [ ""
                , "ASSUME " <> assumed
                , ""
                , "@export Export it"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "direct n MEANS " <> call
                ]
            -- the file declares the ASSUME, and a helper of the file reads it
            viaHelper declares assumed call =
              Text.unlines $
                declares ++
                [ ""
                , "ASSUME " <> assumed
                , ""
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "helper n MEANS " <> call
                , ""
                , "@export Export it"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "via n MEANS helper n"
                ]
            -- the module lib declares the ASSUME, and a helper of the file reads it
            importedViaHelper declares assumed call =
              ( Text.unlines (declares ++ ["", "ASSUME " <> assumed])
              , Text.unlines
                  [ "IMPORT lib"
                  , ""
                  , "GIVEN n IS A NUMBER"
                  , "GIVETH A NUMBER"
                  , "helper n MEANS " <> call
                  , ""
                  , "@export Export it"
                  , "GIVEN n IS A NUMBER"
                  , "GIVETH A NUMBER"
                  , "via n MEANS helper n"
                  ]
              )
            wordsOfLib (lib, src) = wordsWithLib lib src
            colour =
              [ "ASSUME Colour IS A TYPE"
              , ""
              , "GIVEN x IS A Colour"
              , "GIVETH A NUMBER"
              , "score x MEANS 1"
              ]
            constructor =
              [ "GIVEN x IS A TYPE"
              , "ASSUME T x IS A TYPE"
              , ""
              , "GIVEN y IS A T OF NUMBER"
              , "GIVETH A NUMBER"
              , "use y MEANS 1"
              ]
            unknownTypeHint = "Use a NUMBER, BOOLEAN, STRING, DATE, TIME, DATETIME, a LIST or MAYBE of those, or a record or enumeration of them."
            isOpaque = \case Right (JOpaque _) -> True; _ -> False
            -- A record with a field of an assumed type and a field of function
            -- type, in either order: the first reason is a different one in
            -- each, and the ASSUME is abstract in both.
            records =
              [ "ASSUME Colour IS A TYPE"
              , ""
              , "DECLARE FC HAS f IS A FUNCTION FROM NUMBER TO NUMBER"
              , "               col IS A Colour"
              , "DECLARE CF HAS col IS A Colour"
              , "               f IS A FUNCTION FROM NUMBER TO NUMBER"
              , ""
              , "GIVEN x IS AN FC"
              , "GIVETH A NUMBER"
              , "useFC x MEANS 1"
              , "GIVEN x IS A CF"
              , "GIVETH A NUMBER"
              , "useCF x MEANS 1"
              ]
            giveItBecause name why = "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it cannot take `" <> name <> "` as an input, because it is " <> why <> ". Give `" <> name <> "` a type that can be sent, and pass it in as a GIVEN."
            wordsOf src = fmap (map prettyExportError) (exportProblems src)
            passIn name = "An @export supplies an ASSUME only from its own file, and only where its own body reads it. Pass `" <> name <> "` in as a GIVEN."

        it "is an input, and the check says nothing, when the file declares it and the body or a helper reads it, for an assumed type" $ do
          let direct = readsAssumed colour "c IS A Colour" "n + score c"
              throughHelper = viaHelper colour "c IS A Colour" "n + score c"
          problems direct `shouldBe` Right []
          exportInputNames direct `shouldBe` Right [("direct", ["n", "c"])]
          problems throughHelper `shouldBe` Right []
          exportInputNames throughHelper `shouldBe` Right [("via", ["n", "c"])]
          -- the input has the shape that a type with nothing in it has
          fmap (fmap isOpaque . lookup "c") (inputShapes direct) `shouldBe` Right (Just True)

        it "is told to pass it in when an imported module declares it and a helper reads it, for an assumed type" $ do
          wordsOfLib (importedViaHelper colour "c IS A Colour" "n + score c") `shouldBe` Right
            [ [ "`via` cannot be deployed, because it reaches the ASSUME `c` through `helper`."
              , passIn "c"
              ]
            ]

        it "is abstract when its record has a field of function type and a field of an assumed type, in either order (the body reads it)" $ do
          wordsOf (readsAssumed records "fc IS AN FC" "n + useFC fc") `shouldBe` Right
            [ [ "`direct` cannot be deployed, because its input `fc` is of a record type `FC` whose field `f` is a function."
              , unknownTypeHint
              ]
            ]
          wordsOf (readsAssumed records "cf IS A CF" "n + useCF cf") `shouldBe` Right
            [ [ "`direct` cannot be deployed, because its input `cf` is of a record type `CF` whose field `f` is a function."
              , unknownTypeHint
              ]
            ]

        it "is abstract when its record has a field of function type and a field of an assumed type, in either order (an imported module declares it and a helper reads it)" $ do
          wordsOfLib (importedViaHelper records "fc IS AN FC" "n + useFC fc") `shouldBe` Right
            [ [ "`via` cannot be deployed, because it reaches the ASSUME `fc` through `helper`."
              , giveItBecause "fc" "of a record type `FC` whose field `f` is a function"
              ]
            ]
          wordsOfLib (importedViaHelper records "cf IS A CF" "n + useCF cf") `shouldBe` Right
            [ [ "`via` cannot be deployed, because it reaches the ASSUME `cf` through `helper`."
              , giveItBecause "cf" "of a record type `CF` whose field `f` is a function"
              ]
            ]

        it "is an input, and the check says nothing, when the file declares it and the body reads it, for an assumed type constructor" $ do
          let src = readsAssumed constructor "g IS A T OF NUMBER" "n + use g"
          problems src `shouldBe` Right []
          exportInputNames src `shouldBe` Right [("direct", ["n", "g"])]

        it "is told to pass it in when an imported module declares it and a helper reads it, for an assumed type constructor" $ do
          wordsOfLib (importedViaHelper constructor "g IS A T OF NUMBER" "n + use g") `shouldBe` Right
            [ [ "`via` cannot be deployed, because it reaches the ASSUME `g` through `helper`."
              , passIn "g"
              ]
            ]

        -- A function among the arguments of the assumed type is a function in the
        -- type, for the advice.
        it "is told to define it when an imported module declares it and a helper reads it, for an assumed type constructor given a function type" $ do
          let decls =
                [ "GIVEN x IS A TYPE"
                , "ASSUME T x IS A TYPE"
                , ""
                , "GIVEN y IS A T OF (FUNCTION FROM NUMBER TO NUMBER)"
                , "GIVETH A NUMBER"
                , "use y MEANS 1"
                ]
          wordsOfLib (importedViaHelper decls "g IS A T OF (FUNCTION FROM NUMBER TO NUMBER)" "n + use g") `shouldBe` Right
            [ [ "`via` cannot be deployed, because it reaches the ASSUME `g` through `helper`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it does not take a function as an input. Define `g` with a DECIDE or MEANS instead of assuming it."
              ]
            ]

      -- An ASSUME written with neither IS A nor a GIVETH has no type to read.
      -- The type checker infers one from how the file uses it, and the advice
      -- for an ASSUME that an export reaches goes by that type. What is
      -- published for one that an export reads itself is not decided.
      --
      -- An @export that reads one, in either file, is a type error, and the
      -- language server, the deploy and 'L4.API.exportErrorsOf' run the export
      -- check only on a file that type-checks, so no user reads this advice
      -- there. These examples call the export check itself, on a file that the
      -- type checker refuses as well.
      describe "an ASSUME written with no type" $ do
        let -- the module lib declares the ASSUME, and a helper of the file reads it
            reachedThroughWith declares body =
              ( Text.unlines (declares ++ ["ASSUME f"])
              , Text.unlines
                  [ "IMPORT lib"
                  , ""
                  , "GIVEN n IS A NUMBER"
                  , "GIVETH A NUMBER"
                  , "helper n MEANS " <> body
                  , ""
                  , "@export Export it"
                  , "GIVEN n IS A NUMBER"
                  , "GIVETH A NUMBER"
                  , "viaF n MEANS helper n"
                  ]
              )
            reachedThrough = reachedThroughWith []
            kindsOfLib (lib, src) = fmap (map (\case ExportAssumeReached _ _ _ _ k -> Just k; _ -> Nothing)) (exportProblemsWithLib lib src)
            wordsOfLib (lib, src) = wordsWithLib lib src

        it "is told to define it, when an imported module declares it, the checker infers a function and a helper applies it" $ do
          let src = reachedThrough "f n"
          kindsOfLib src `shouldBe` Right [Just AssumedFunction]
          wordsOfLib src `shouldBe` Right
            [ [ "`viaF` cannot be deployed, because it reaches the ASSUME `f` through `helper`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it does not take a function as an input. Define `f` with a DECIDE or MEANS instead of assuming it."
              ]
            ]

        -- The type that the checker infers is used for the advice when it is
        -- worked out. When it is not, as for a name that is only compared with
        -- itself, the advice is that of a value.
        it "is told to pass it in, when an imported module declares it and the checker cannot work out its type" $ do
          let src = reachedThrough "IF f EQUALS f THEN 1 ELSE 0"
          kindsOfLib src `shouldBe` Right [Just AssumedValue]
          wordsOfLib src `shouldBe` Right
            [ [ "`viaF` cannot be deployed, because it reaches the ASSUME `f` through `helper`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it. Pass `f` in as a GIVEN."
              ]
            ]

        -- A type that is worked out is read for the advice, whatever it is: a
        -- GIVEN of it is refused for an EVENT or a DEONTIC too, so "pass it in"
        -- would be refused, and defining the ASSUME is what works.
        it "is told to define it, when an imported module declares it and the checker infers a DEONTIC" $ do
          let src = reachedThroughWith
                [ "DECLARE Party IS ONE OF alice, bob"
                , "DECLARE Act IS ONE OF ping, pong"
                , ""
                , "GIVEN x IS A DEONTIC Party Act"
                , "GIVETH A NUMBER"
                , "takesD x MEANS 1"
                , ""
                ]
                "takesD f"
          wordsOfLib src `shouldBe` Right
            [ [ "`viaF` cannot be deployed, because it reaches the ASSUME `f` through `helper`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it cannot take `f` as an input, because it is a DEONTIC, a contract rule. Define `f` with a DECIDE or MEANS instead of assuming it."
              ]
            ]

        it "is told to define it, when an imported module declares it and the checker infers a record whose first field with no shape is an EVENT" $ do
          let src = reachedThroughWith
                [ "DECLARE Party IS ONE OF alice, bob"
                , "DECLARE Act IS ONE OF ping, pong"
                , "DECLARE R HAS e IS AN EVENT Party Act"
                , "              g IS A FUNCTION FROM NUMBER TO NUMBER"
                , ""
                , "GIVEN x IS AN R"
                , "GIVETH A NUMBER"
                , "takesR x MEANS 1"
                , ""
                ]
                "takesR f"
          wordsOfLib src `shouldBe` Right
            [ [ "`viaF` cannot be deployed, because it reaches the ASSUME `f` through `helper`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it cannot take `f` as an input, because it is of a record type `R` whose field `e` is an EVENT. Define `f` with a DECIDE or MEANS instead of assuming it."
              ]
            ]

        it "as a control, is told to define it, when an imported module declares it and the checker infers a record with a function in a field" $ do
          let src = reachedThroughWith
                [ "DECLARE R HAS g IS A FUNCTION FROM NUMBER TO NUMBER"
                , ""
                , "GIVEN x IS AN R"
                , "GIVETH A NUMBER"
                , "takesR x MEANS 1"
                , ""
                ]
                "takesR f"
          wordsOfLib src `shouldBe` Right
            [ [ "`viaF` cannot be deployed, because it reaches the ASSUME `f` through `helper`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it; it cannot take `f` as an input, because it is of a record type `R` whose field `g` is a function. Define `f` with a DECIDE or MEANS instead of assuming it."
              ]
            ]

        -- Read by the exported rule itself, it would be published as a required
        -- input with no type, and what a request gives for it would not be bound,
        -- so the rule could not answer wherever it reads it.
        let readDirectly body =
              Text.unlines
                [ "ASSUME f"
                , ""
                , "@export Export it"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "readsF n MEANS " <> body
                ]

        -- An ASSUME with no written type that the exported rule reads is a type
        -- error on this branch, not a refusal of the export check: see the tests of
        -- 'validateExportUntypedAssumes' below.

        it "is refused by the type checker, and the export check says nothing, when the exported rule applies it" $ do
          let src = readDirectly "f n"
          untypedAssumeErrors [] src `shouldBe` Right [("readsF", "f", AssumedInThisFile)]
          fmap (Text.isInfixOf "The @export rule `readsF` reads `f`, which is assumed with no type written.") (renderedErrors src)
            `shouldBe` Right True
          problems src `shouldBe` Right []

        it "as a control, is accepted once its type is written" $ do
          let src = Text.unlines
                [ "ASSUME f IS A NUMBER"
                , ""
                , "@export Export it"
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "readsF n MEANS n PLUS f"
                ]
          problems src `shouldBe` Right []

        it "as a control, is told to pass it in, when an imported module declares it and the checker infers a number" $ do
          let src = reachedThrough "n PLUS f"
          kindsOfLib src `shouldBe` Right [Just AssumedValue]
          wordsOfLib src `shouldBe` Right
            [ [ "`viaF` cannot be deployed, because it reaches the ASSUME `f` through `helper`."
              , "An @export supplies an ASSUME only from its own file, and only where its own body reads it. Pass `f` in as a GIVEN."
              ]
            ]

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
