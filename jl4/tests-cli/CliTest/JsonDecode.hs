-- | Black-box tests for smucclaw/l4-ide#1078: JSONDECODE in a position whose
-- type the program fixes only later, by how the result is used.
--
-- The single-module cases are @#ASSERT@s in
-- @examples/ok/jsondecode-inferred-target.l4@. These are the two kinds that
-- an assertion cannot hold: a decode written in an IMPORTED module, and a
-- decode whose JSON does not fit its type, which stops the run. Before the
-- fix the first printed the "reached a CONSIDER" error for @NOTHING@, exit 1,
-- and the other two printed an "Internal error ... Please report this as a
-- bug", exit 1; all three tests fail on a binary built before it (536c95336,
-- measured 2026-11-21).
module CliTest.JsonDecode (spec, fixtures) where

import Control.Monad (forM_)
import Data.List (isInfixOf)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures" </> "jsondecode-1078"

importer, importee, wrongNumber, wrongString :: FilePath
importer = dir </> "main.l4"
importee = dir </> "treelib.l4"
wrongNumber = dir </> "wrong-number.l4"
wrongString = dir </> "wrong-string.l4"

fixtures :: [FilePath]
fixtures =
  [importer, importee, wrongNumber, wrongString]
    <> [ edges </> f
       | f <- [ "unknown-answer.l4", "unknown-answer.json" ] ]

-- | The first line of each result @l4 run@ prints.
results :: String -> [String]
results out = [ l | (prev, l) <- zip ("" : lines out) (lines out), prev == "Result:" ]

spec :: FilePath -> Spec
spec bin = tooLong bin >> unknownAnswers bin >> decodeSpec bin

edges :: FilePath
edges = "tests-cli" </> "fixtures" </> "batch-edges"

-- | An answer that is a fact nobody supplied, whole or inside a record or a
-- list, is a row that waits for it, not a success (legalese/l4-ide#1605).
unknownAnswers :: FilePath -> Spec
unknownAnswers bin = describe "a row whose answer holds a fact nobody supplied" $ do
  forM_ ["interest is due", "interest is due again", "the account", "the flags"] $ \export ->
    forM_ ["ndjson", "json", "csv", "yaml"] $ \format ->
      it ("is undetermined, names what it needs, and exits 1: " <> export <> " as " <> format) $ do
        Output code sout serr <- runL4 bin
          ["batch", edges </> "unknown-answer.l4", "--inputs", edges </> "unknown-answer.json", "--entrypoint", export, "--format", format]
        code `shouldBe` ExitFailure 1
        let out = sout <> serr
        out `shouldSatisfy` ("undetermined" `isInfixOf`)
        out `shouldSatisfy` ("late" `isInfixOf`)
        out `shouldNotSatisfy` ("<assumed:" `isInfixOf`)
        out `shouldNotSatisfy` ("success" `isInfixOf`)
  forM_ ["interest is due at a high rate", "k is over one"] $ \export ->
    it ("is still a success when the known side decides it: " <> export) $ do
      Output code sout serr <- runL4 bin
        ["batch", edges </> "unknown-answer.l4", "--inputs", edges </> "unknown-answer.json", "--entrypoint", export]
      (code, serr) `shouldBe` (ExitSuccess, serr)
      sout `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)

-- | A batch case is decoded by JSONDECODE, so a number in it that is too long
-- to write out in full is refused, by a run and by @--validate-only@, which
-- decodes with the run's decoder (legalese/l4-ide#1559).
tooLong :: FilePath -> Spec
tooLong bin = it "l4 batch refuses a number too long to write out in full, from JSON and from CSV, and so does --validate-only" $
  withSystemTempDirectory "too-long" $ \tmp -> do
    let rules = tmp </> "rules.l4"
    writeFile rules "@export Is it positive\nGIVEN n IS A NUMBER\nGIVETH A BOOLEAN\nbig n MEANS n GREATER THAN 0\n"
    writeFile (tmp </> "cases.json") "[{\"n\": 1e999999999}]"
    writeFile (tmp </> "cases.csv") "n\n1e999999999\n"
    forM_ [(input, extra) | input <- ["cases.json", "cases.csv"], extra <- [[], ["--validate-only"]]] $ \(input, extra) -> do
      Output code sout _ <- runL4 bin (["batch", rules, "--inputs", tmp </> input] <> extra)
      code `shouldBe` ExitFailure 1
      sout `shouldSatisfy` ("at most 1024 zeros or decimal places" `isInfixOf`)

decodeSpec :: FilePath -> Spec
decodeSpec bin = describe "JSONDECODE at a type fixed by how its result is used (smucclaw/l4-ide#1078)" $ do
  it "l4 run decodes into a record in an imported module's CONSIDER, exit 0" $ do
    Output code sout serr <- runL4 bin ["run", importer]
    (code, serr) `shouldBe` (ExitSuccess, serr)
    results sout `shouldBe` ["  2"]

  it "l4 run stops, exit 1, naming the JSON number it expected, when a string is decoded where a NUMBER is used" $ do
    Output code sout serr <- runL4 bin ["run", wrongNumber]
    code `shouldBe` ExitFailure 1
    let out = sout <> serr
    -- the JSON is shown as JSON, as #779 shows it (jsonForMessage)
    out `shouldSatisfy` ("Expected JSON number but got: \"seven\"" `isInfixOf`)
    out `shouldNotSatisfy` ("Internal error" `isInfixOf`)

  it "l4 run stops, exit 1, naming the JSON string it expected, when a number is decoded where a STRING is used" $ do
    Output code sout serr <- runL4 bin ["run", wrongString]
    code `shouldBe` ExitFailure 1
    -- "7\n", not "7.0", is the whole value; '\r' is dropped so that a
    -- Windows line ending does not hide it
    let out = filter (/= '\r') (sout <> serr)
    out `shouldSatisfy` ("Expected JSON string but got: 7\n" `isInfixOf`)
    out `shouldNotSatisfy` ("Internal error" `isInfixOf`)
