-- | What @l4 batch@ does with a name in a case that matches no input of the
-- rule (legalese/l4-ide#1390).
--
-- The name used to be ignored in silence, so a case that still sent an input
-- the rule had dropped, or misspelt one, was answered without it and the
-- caller could not tell. Assumed, not ruled, 2026-12-26 (GM, for Meng;
-- decided by Claude, pending Meng's review): with @--presumption hard@ the
-- case is refused, and with soft, where nothing takes a @TYPICALLY@ default,
-- the answer is what it was and the run says on stderr, once for each name
-- and not once for each row, that the name was ignored. Where a default is
-- taken the refusal of review M1 stands as it was.
--
-- The warning never enters stdout, so a file or a pipe receives what it did
-- before: each example compares stdout to the bytes the run gave before this
-- change, measured on a binary built from the commit this was written on
-- top of (5bd23b24a3, 2026-12-26).
module CliTest.UnknownNames (spec, fixtures) where

import Data.Aeson (Value (..), eitherDecode)
import Data.Foldable (toList)
import Data.List (isInfixOf, isPrefixOf)
import qualified Data.ByteString.Lazy.Char8 as BSL8
import qualified Data.Text as T
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Process (readProcessWithExitCode)
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = fixtureDir </> "unknown-names"

removed, misspelt, sendsFactor, sendsFactorYaml, misspeltJson, twoNames, sometimes, labelled, clean, knownSection, nullFactor, emptyObject, zetaAlpha :: FilePath
removed         = dir </> "removed.l4"
misspelt        = dir </> "misspelt.l4"
sendsFactor     = dir </> "sends-factor.json"
sendsFactorYaml = dir </> "sends-factor.yaml"
misspeltJson    = dir </> "misspelt.json"
twoNames        = dir </> "two-names.json"
sometimes       = dir </> "sometimes.json"
labelled        = dir </> "labelled.csv"
clean           = dir </> "clean.json"
knownSection    = dir </> "known-section.json"
nullFactor      = dir </> "null-factor.json"
emptyObject     = dir </> "empty-object.json"
zetaAlpha       = dir </> "zeta-alpha.json"

-- | A section @GIVEN@ with a @TYPICALLY@, and a file whose first row misspells
-- it while leaving it out, and whose second row misspells it while giving it.
sectionRule, sectionTypos :: FilePath
sectionRule  = fixtureDir </> "batch-typically-section.l4"
sectionTypos = fixtureDir </> "batch-typically-typo.json"

fixtures :: [FilePath]
fixtures =
  [ removed, misspelt, sendsFactor, sendsFactorYaml, misspeltJson, twoNames
  , sometimes, labelled, clean, knownSection, nullFactor, emptyObject, zetaAlpha, sectionRule, sectionTypos
  ]

-- | The warnings a run printed, one for each line that says so.
warningsOf :: Output -> [String]
warningsOf out = filter ("l4 batch: warning:" `isPrefixOf`) (lines out.outStderr)

-- | The envelopes of a @--format json@ run.
rowsOf :: Output -> IO [Value]
rowsOf out = case eitherDecode (BSL8.pack out.outStdout) of
  Right (Array rows) -> pure (toList rows)
  other -> do
    expectationFailure ("expected a JSON array on stdout, got " <> show other <> "\nstdout:\n" <> out.outStdout)
    pure []

statusesOf :: [Value] -> [Maybe Value]
statusesOf = map (`objField` "status")

diagnosticsOf :: Value -> [String]
diagnosticsOf env = case objField env "diagnostics" of
  Just (Array ds) -> [ T.unpack d | String d <- toList ds ]
  _ -> []

-- | The text of every diagnostic or error of an envelope, as one string, for
-- looking for a sentence in it.
said :: Value -> String
said env = concat (diagnosticsOf env <> errorsOf)
  where
    errorsOf = case objField env "errors" of
      Just (Array es) -> [ T.unpack e | String e <- toList es ]
      _ -> []

-- | What @l4 batch@ printed for the two inputs of the issue before the change:
-- the removed input still sent is ignored, and so is the misspelt one.
removedAnswer, misspeltAnswer :: String
removedAnswer  = "{\"diagnostics\":[],\"input\":{\"base\":10,\"factor\":2},\"output\":[{\"result\":30,\"trace\":null}],\"presumed\":[],\"status\":\"success\"}\n"
misspeltAnswer = "{\"diagnostics\":[],\"input\":{\"base\":10,\"factro\":2},\"output\":[{\"result\":30,\"trace\":null}],\"presumed\":[\"factor\"],\"status\":\"success\"}\n"

-- | The five rows of 'labelled', as the run printed them before the change.
labelledNdjson :: String
labelledNdjson = concat
  [ "{\"diagnostics\":[],\"input\":{\"base\":" <> base <> ",\"id\":" <> i <> "},\"output\":[{\"result\":" <> result <> ",\"trace\":null}],\"presumed\":[],\"status\":\"success\"}\n"
  | (i, base, result) <- [("1", "10", "30"), ("2", "20", "60"), ("3", "30", "90"), ("4", "40", "120"), ("5", "50", "150")]
  ]

-- | And as @--format csv@ printed them, with the line ends that format uses.
labelledCsv :: String
labelledCsv = concatMap (<> "\r\n")
  [ "input_base,input_id,output,status,presumed,diagnostics"
  , "10,1,\"[{\"\"result\"\":30,\"\"trace\"\":null}]\",success,[],[]"
  , "20,2,\"[{\"\"result\"\":60,\"\"trace\"\":null}]\",success,[],[]"
  , "30,3,\"[{\"\"result\"\":90,\"\"trace\"\":null}]\",success,[],[]"
  , "40,4,\"[{\"\"result\"\":120,\"\"trace\"\":null}]\",success,[],[]"
  , "50,5,\"[{\"\"result\"\":150,\"\"trace\"\":null}]\",success,[],[]"
  ]

spec :: FilePath -> Spec
spec bin = describe "l4 batch, a name that matches no input (legalese/l4-ide#1390)" $ do
  soft bin
  hard bin
  whereADefaultIsTaken bin

soft :: FilePath -> Spec
soft bin = describe "with presumption soft, the answer is what it was and the run warns" $ do
  it "an input the rule no longer has, sent anyway: the answer is the old one, with one warning" $ do
    out <- runL4 bin ["batch", removed, "-i", sendsFactor, "-c"]
    out.outExit `shouldBe` ExitSuccess
    out.outStdout `shouldBe` removedAnswer
    case warningsOf out of
      [w] -> do
        w `shouldSatisfy` ("Unknown field 'factor'. A name that matches no input is ignored" `isInfixOf`)
        w `shouldSatisfy` ("(in row 1)" `isInfixOf`)
        -- nothing in the rule is near it, so no guess is made
        w `shouldNotSatisfy` ("did you mean" `isInfixOf`)
      ws -> expectationFailure ("expected one warning, got " <> show ws)

  it "a misspelt MAYBE input takes its fallback, and the warning names the input it may misspell" $ do
    out <- runL4 bin ["batch", misspelt, "-i", misspeltJson, "-c"]
    out.outExit `shouldBe` ExitSuccess
    out.outStdout `shouldBe` misspeltAnswer
    case warningsOf out of
      [w] -> w `shouldSatisfy` ("Unknown field 'factro' (did you mean 'factor'?). A name that matches no input is ignored" `isInfixOf`)
      ws -> expectationFailure ("expected one warning, got " <> show ws)

  it "a name sent as null counts as sent" $ do
    out <- runL4 bin ["batch", removed, "-i", nullFactor]
    out.outExit `shouldBe` ExitSuccess
    length (warningsOf out) `shouldBe` 1

  it "the same name from a YAML file" $ do
    out <- runL4 bin ["batch", removed, "-i", sendsFactorYaml]
    out.outExit `shouldBe` ExitSuccess
    out.outStdout `shouldBe` removedAnswer
    length (warningsOf out) `shouldBe` 1

  it "a column that labels the rows is one warning for the run, not one for each row, and the rows are as they were" $ do
    out <- runL4 bin ["batch", removed, "-i", labelled]
    out.outExit `shouldBe` ExitSuccess
    out.outStdout `shouldBe` labelledNdjson
    case warningsOf out of
      [w] -> do
        -- a column of a CSV file; a JSON or YAML file's names are fields
        w `shouldSatisfy` ("Unknown column 'id'." `isInfixOf`)
        w `shouldSatisfy` ("(in 5 rows, the first is row 1)" `isInfixOf`)
      ws -> expectationFailure ("expected one warning, got " <> show ws)

  it "in every output format the warning is on stderr only" $ do
    csv <- runL4 bin ["batch", removed, "-i", labelled, "--format", "csv"]
    csv.outStdout `shouldBe` labelledCsv
    length (warningsOf csv) `shouldBe` 1
    json <- runL4 bin ["batch", removed, "-i", labelled, "--format", "json"]
    rows <- rowsOf json
    statusesOf rows `shouldBe` replicate 5 (Just (String "success"))
    json.outStdout `shouldNotSatisfy` ("warning" `isInfixOf`)
    length (warningsOf json) `shouldBe` 1
    yaml <- runL4 bin ["batch", removed, "-i", labelled, "--format", "yaml"]
    yaml.outStdout `shouldNotSatisfy` ("warning" `isInfixOf`)
    length (warningsOf yaml) `shouldBe` 1

  it "counts the rows that sent a name, and says which was the first" $ do
    out <- runL4 bin ["batch", removed, "-i", sometimes]
    out.outExit `shouldBe` ExitSuccess
    case warningsOf out of
      [w] -> w `shouldSatisfy` ("(in 2 rows, the first is row 2)" `isInfixOf`)
      ws -> expectationFailure ("expected one warning, got " <> show ws)

  it "gives one warning for each name, in alphabetical order" $ do
    out <- runL4 bin ["batch", misspelt, "-i", twoNames]
    out.outExit `shouldBe` ExitSuccess
    case warningsOf out of
      [a, b] -> do
        a `shouldSatisfy` ("Unknown field 'colour'." `isInfixOf`)
        b `shouldSatisfy` ("Unknown field 'factro' (did you mean 'factor'?)." `isInfixOf`)
      ws -> expectationFailure ("expected two warnings, got " <> show ws)

  it "reports the names in alphabetical order, whatever order the rows brought them in" $ do
    out <- runL4 bin ["batch", removed, "-i", zetaAlpha]
    out.outExit `shouldBe` ExitSuccess
    case warningsOf out of
      [a, z] -> do
        a `shouldSatisfy` ("Unknown field 'alpha'." `isInfixOf`)
        a `shouldSatisfy` ("(in row 2)" `isInfixOf`)
        z `shouldSatisfy` ("Unknown field 'zeta'." `isInfixOf`)
        z `shouldSatisfy` ("(in 2 rows, the first is row 1)" `isInfixOf`)
      ws -> expectationFailure ("expected two warnings, got " <> show ws)

  -- Where both go to one place, the warning follows the rows: the rows of a
  -- buffered format are flushed before the run says what it ignored.
  it "comes after the rows where stdout and stderr go to one place" $ do
    (code, both, _) <- readProcessWithExitCode "sh"
      (["-c", "exec \"$0\" \"$@\" 2>&1", bin, "batch", removed, "-i", labelled, "--format", "json"]) ""
    code `shouldBe` ExitSuccess
    case reverse (lines both) of
      lastLine : rest -> do
        lastLine `shouldSatisfy` ("l4 batch: warning: Unknown column 'id'." `isPrefixOf`)
        rest `shouldSatisfy` all (not . ("l4 batch: warning:" `isPrefixOf`))
        take 1 (reverse rest) `shouldBe` ["["]
      [] -> expectationFailure "no output"

  -- Where the reader of stdout has gone away (a pipe to a program that has
  -- already exited), the flush before the warning fails with a broken pipe, and
  -- GHC treats an uncaught one on stdout as a success: the run must not end
  -- there, or a batch whose rows failed would exit 0. The status of the first
  -- program of the pipeline is read back.
  it "keeps its exit code where the reader of stdout has gone away" $ do
    (code, _, _) <- readProcessWithExitCode "bash"
      ["-c", "\"$0\" \"$@\" | true; exit ${PIPESTATUS[0]}", bin, "batch", removed, "-i", labelled
      , "--presumption", "hard", "--format", "json"] ""
    code `shouldBe` ExitFailure 1

  it "says nothing where every name is one the rule knows, a section GIVEN included" $ do
    plain <- runL4 bin ["batch", removed, "-i", clean]
    plain.outExit `shouldBe` ExitSuccess
    warningsOf plain `shouldBe` []
    section <- runL4 bin ["batch", sectionRule, "-i", knownSection]
    section.outExit `shouldBe` ExitSuccess
    warningsOf section `shouldBe` []

  it "--validate-only reports it the same way, and the row is still valid" $ do
    out <- runL4 bin ["batch", removed, "-i", labelled, "--validate-only"]
    out.outExit `shouldBe` ExitSuccess
    length (filter ("\"status\":\"valid\"" `isInfixOf`) (lines out.outStdout)) `shouldBe` 5
    case warningsOf out of
      [w] -> w `shouldSatisfy` ("Unknown column 'id'." `isInfixOf`)
      ws -> expectationFailure ("expected one warning, got " <> show ws)

hard :: FilePath -> Spec
hard bin = describe "with --presumption hard, the case is refused" $ do
  it "an input the rule no longer has, sent anyway, is refused by name, and nothing is evaluated" $ do
    out <- runL4 bin ["batch", removed, "-i", sendsFactor, "-c", "--presumption", "hard", "--format", "json"]
    out.outExit `shouldBe` ExitFailure 1
    rows <- rowsOf out
    statusesOf rows `shouldBe` [Just (String "error")]
    map (`objField` "output") rows `shouldBe` [Just Null]
    map said rows `shouldSatisfy` all ("Unknown field 'factor'. Presumption is hard, so a name that matches no input is refused rather than ignored" `isInfixOf`)
    warningsOf out `shouldBe` []

  it "a misspelt input is named, with the input left out in its place" $ do
    out <- runL4 bin ["batch", misspelt, "-i", misspeltJson, "-c", "--presumption", "hard", "--format", "json"]
    out.outExit `shouldBe` ExitFailure 1
    rows <- rowsOf out
    statusesOf rows `shouldBe` [Just (String "error")]
    let sentence = concatMap said rows
    sentence `shouldSatisfy` ("Unknown field 'factro' (did you mean 'factor'?)" `isInfixOf`)
    sentence `shouldSatisfy` ("Missing required field: 'factor'" `isInfixOf`)

  -- --validate-only calls a {} for a MAYBE a type mismatch, though the run
  -- takes it as NOTHING; a refusal must not repeat that
  it "names the unknown name and what is left out, and nothing else --validate-only says" $ do
    out <- runL4 bin ["batch", misspelt, "-i", emptyObject, "-c", "--presumption", "hard", "--format", "json"]
    out.outExit `shouldBe` ExitFailure 1
    rows <- rowsOf out
    statusesOf rows `shouldBe` [Just (String "error"), Just (String "success")]
    case rows of
      first : _ -> diagnosticsOf first `shouldBe`
        [ "Unknown field 'zzz'. Presumption is hard, so a name that matches no input is refused rather than ignored" ]
      [] -> expectationFailure "no rows"
    -- a row with no unknown name is answered, as the run always answered it
    map (`objField` "output") (drop 1 rows) `shouldSatisfy` all (/= Just Null)

  it "every row of a CSV with a label column is refused, and the way out is dropping the column" $ do
    out <- runL4 bin ["batch", removed, "-i", labelled, "-c", "--presumption", "hard", "--format", "json"]
    out.outExit `shouldBe` ExitFailure 1
    rows <- rowsOf out
    statusesOf rows `shouldBe` replicate 5 (Just (String "error"))
    map said rows `shouldSatisfy` all ("Unknown column 'id'. Presumption is hard, so a name that matches no input is refused rather than ignored" `isInfixOf`)
    warningsOf out `shouldBe` []

  it "a name sent as null is refused too" $ do
    out <- runL4 bin ["batch", removed, "-i", nullFactor, "-c", "--presumption", "hard", "--format", "json"]
    out.outExit `shouldBe` ExitFailure 1
    rows <- rowsOf out
    statusesOf rows `shouldBe` [Just (String "error")]
    map said rows `shouldSatisfy` all ("Unknown field 'factor'. Presumption is hard" `isInfixOf`)

  it "--validate-only calls a CSV row with such a column invalid, in the same words" $ do
    out <- runL4 bin ["batch", removed, "-i", labelled, "--presumption", "hard", "--validate-only", "--format", "json", "-c"]
    out.outExit `shouldBe` ExitFailure 1
    rows <- rowsOf out
    statusesOf rows `shouldBe` replicate 5 (Just (String "invalid"))
    map said rows `shouldSatisfy` all ("Unknown column 'id'. Presumption is hard" `isInfixOf`)

  it "--validate-only calls such a row invalid" $ do
    out <- runL4 bin ["batch", removed, "-i", sendsFactor, "--presumption", "hard", "--validate-only", "--format", "json"]
    out.outExit `shouldBe` ExitFailure 1
    rows <- rowsOf out
    statusesOf rows `shouldBe` [Just (String "invalid")]
    map said rows `shouldSatisfy` all ("Unknown field 'factor'. Presumption is hard" `isInfixOf`)

whereADefaultIsTaken :: FilePath -> Spec
whereADefaultIsTaken bin = describe "where a left-out input takes its TYPICALLY default, the refusal of review M1 stands" $ do
  it "refuses the name in its own words, and warns of the name in the row that took no default" $ do
    out <- runL4 bin ["batch", sectionRule, "-i", sectionTypos, "--format", "json", "--continue-on-error"]
    out.outExit `shouldBe` ExitFailure 1
    rows <- rowsOf out
    statusesOf rows `shouldBe` [Just (String "error"), Just (String "success"), Just (String "success")]
    -- not its trailing sentence changed to another's: this is the M1 wording
    case rows of
      first : _ -> diagnosticsOf first `shouldBe`
        [ "Unknown field 'has capasity' (did you mean 'has capacity'?). Something left out beside it takes its TYPICALLY default, so a name that matches nothing is refused rather than ignored, in case it misspells the one left out" ]
      [] -> expectationFailure "no rows"
    -- row 2 gave `has capacity` as well, so nothing took a default there
    case warningsOf out of
      [w] -> do
        w `shouldSatisfy` ("Unknown field 'has capasity' (did you mean 'has capacity'?). A name that matches no input is ignored" `isInfixOf`)
        w `shouldSatisfy` ("(in row 2)" `isInfixOf`)
      ws -> expectationFailure ("expected one warning, got " <> show ws)

  it "--validate-only says the same of each row" $ do
    out <- runL4 bin ["batch", sectionRule, "-i", sectionTypos, "--format", "json", "--validate-only", "--continue-on-error"]
    rows <- rowsOf out
    statusesOf rows `shouldBe` [Just (String "invalid"), Just (String "valid"), Just (String "valid")]
    take 1 (map said rows) `shouldSatisfy` all ("Something left out beside it takes its TYPICALLY default" `isInfixOf`)
    length (warningsOf out) `shouldBe` 1
