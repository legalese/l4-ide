-- | Black-box tests for legalese/l4-ide#1485 (old smucclaw/l4-ide#1009):
-- @l4 batch --validate-only@ calls a row valid exactly when the real run gets
-- past decoding its inputs, and says why in the run's own words, because after
-- the export's schema check it decodes the row with the decoder the run uses.
-- (It evaluates none of the file's own directives, so a directive that fails
-- fails the run and not the validation.)
--
-- Before that, the schema check was the whole of it, and it is lenient on what
-- it cannot judge: a record's fields, the cells of a list. So @{"plan":{}}@,
-- @{"plan":{"amount":200}}@ and @{"plan":{"amount":"four","flag":true}}@ were
-- all "valid" and the run refused each. On the files of the corpus that have an
-- @export, the run refused 1,296 of 1,318 generated rows and validation called
-- 464 of those valid, more than a third of them.
module CliTest.ValidateOnly (spec, fixtures) where

import Control.Monad (forM_)
import Data.Aeson (Value (..), eitherDecodeStrict)
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (toList)
import Data.List (intercalate, isInfixOf)
import Data.Time.Clock (diffUTCTime, getCurrentTime)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common

fixture :: FilePath
fixture = "tests-cli" </> "fixtures" </> "validate-only-nested.l4"

directivesFixture :: FilePath
directivesFixture = "tests-cli" </> "fixtures" </> "validate-only-directives.l4"

importsFixture :: FilePath
importsFixture = "tests-cli" </> "fixtures" </> "validate-only-imports.l4"

libFixture :: FilePath
libFixture = "tests-cli" </> "fixtures" </> "validateonlylib.l4"

twiceFixture :: FilePath
twiceFixture = "tests-cli" </> "fixtures" </> "validate-only-section-given-twice.l4"

fixtures :: [FilePath]
fixtures = [fixture, directivesFixture, importsFixture, libFixture, twiceFixture]

-- | One row to send to an export: the export's entry name, the row as JSON
-- text, whether the run is expected to accept it, and whether validation is
-- expected to say why in the run's own words. A top-level input that the
-- export's schema can judge by itself (a missing number, a string for a
-- number) keeps the schema check's wording ("Type mismatch for field ..."),
-- which callers and tests already read: the verdict is the run's either way,
-- and the words are the run's only for what the decoder alone found.
data Case = Case String String Bool Bool

cases :: [Case]
cases =
  [ Case "is big" "{\"plan\":{\"amount\":200,\"flag\":true}}" True True
  , Case "is big" "{\"plan\":{}}" False True
  , Case "is big" "{\"plan\":{\"amount\":200}}" False True
  , Case "is big" "{\"plan\":{\"amount\":\"four\",\"flag\":true}}" False True
  , Case "is big" "{\"plan\":\"big\"}" False True
  , Case "there are plans" "{\"plans\":[{\"amount\":1,\"flag\":true}]}" True True
  , Case "there are plans" "{\"plans\":[]}" True True
  , Case "there are plans" "{\"plans\":[{\"amount\":\"x\",\"flag\":true}]}" False True
  , Case "there are plans" "{\"plans\":[{\"amount\":1}]}" False True
  , Case "there are plans" "{\"plans\":\"no\"}" False True
  -- an ASSUME the export reads is an input too
  , Case "scale" "{\"n\":2,\"rate\":3}" True True
  , Case "scale" "{\"n\":2,\"rate\":\"three\"}" False False
  , Case "scale" "{\"n\":2}" False False
  ]

-- | The lines of a batch's standard output, each an object.
rowsOf :: String -> [KeyMap.KeyMap Value]
rowsOf out = [ o | l <- lines out, Right (Object o) <- [eitherDecodeStrict (TE.encodeUtf8 (T.pack l))] ]

field :: String -> KeyMap.KeyMap Value -> Maybe Value
field k = KeyMap.lookup (Key.fromString k)

texts :: Maybe Value -> [String]
texts (Just (Array xs)) = [ T.unpack t | String t <- toList xs ]
texts _ = []

spec :: FilePath -> Spec
spec bin = describe "l4 batch --validate-only calls a row valid exactly when the run's decoder accepts it (legalese/l4-ide#1485)" $ do
  -- the rows of a batch are decoded a chunk at a time, in one program for the
  -- chunk: each keeps its own verdict, across the chunk's boundary too
  it "gives each row of a long batch its own verdict" $
    withSystemTempDirectory "l4-validate-only" \ work -> do
      let rows = work </> "rows.json"
          row i | even i = "{\"plan\":{\"amount\":" <> show i <> ",\"flag\":true}}"
                | i `mod` 3 == 0 = "{\"plan\":{\"amount\":" <> show i <> "}}"
                | otherwise = "{\"plan\":{}}"
          n = 150 :: Int
      writeFile rows ("[" <> intercalate "," (map row [1 .. n]) <> "]")
      val <- runL4 bin ["batch", fixture, "-e", "is big", "-i", rows, "-c", "--validate-only"]
      let statuses = [ field "status" o | o <- rowsOf val.outStdout ]
          expected = [ Just (String (if even i then "valid" else "invalid")) | i <- [1 .. n] ]
      statuses `shouldBe` expected
      -- and the same when the lines are held back to be written as one array
      buffered <- runL4 bin ["batch", fixture, "-e", "is big", "-i", rows, "-c", "--validate-only", "--format", "json"]
      case eitherDecodeStrict (TE.encodeUtf8 (T.pack buffered.outStdout)) of
        Right (Array xs) -> [ field "status" o | Object o <- toList xs ] `shouldBe` expected
        other -> expectationFailure ("expected one array of lines, got " <> show (fmap (const ()) other))

  -- validation evaluates nothing of the file's own: a #TRACE that fetches and
  -- fails neither makes the request nor fails the row
  it "does not evaluate the file's own directives" $
    withSystemTempDirectory "l4-validate-only" \ work -> do
      let rows = work </> "rows.json"
      writeFile rows "[{\"a\":1},{\"a\":\"one\"}]"
      val <- runL4 bin ["batch", directivesFixture, "-e", "f", "-i", rows, "-c", "--validate-only"]
      map (field "status") (rowsOf val.outStdout) `shouldBe` [Just (String "valid"), Just (String "invalid")]
      (val.outStdout <> val.outStderr) `shouldNotSatisfy` ("HttpException" `isInfixOf`)

  -- ... nor of the directives of what it imports: a library that fetches when
  -- it is loaded would otherwise make every chunk of rows wait for the request
  -- (the address is not routed, so a request would wait for half a minute and
  -- more; on a machine that refuses it at once this example cannot fail)
  it "does not evaluate the directives of an import" $
    withSystemTempDirectory "l4-validate-only" \ work -> do
      let rows = work </> "rows.json"
      writeFile rows "[{\"a\":1},{\"a\":2}]"
      started <- getCurrentTime
      val <- runL4 bin ["batch", importsFixture, "-e", "g", "-i", rows, "-c", "--validate-only"]
      finished <- getCurrentTime
      map (field "status") (rowsOf val.outStdout) `shouldBe` [Just (String "valid"), Just (String "valid")]
      (diffUTCTime finished started < 20) `shouldBe` True

  -- --validate-only writes the input record that a run writes, so a module
  -- whose record does not check (two section GIVENs of one name, one reached
  -- from the other's section) refuses the case with the checker's errors, in
  -- a run and here (legalese/l4-ide#1559, the batch guide's list of what is
  -- refused)
  it "refuses a case for two section GIVENs of one name that one rule reaches, as the run does" $
    withSystemTempDirectory "l4-validate-only" \ work -> do
      let rows = work </> "rows.json"
      writeFile rows "[{\"b\":0,\"r\":5}]"
      run <- runL4 bin ["batch", twiceFixture, "-e", "outer", "-i", rows, "-c"]
      val <- runL4 bin ["batch", twiceFixture, "-e", "outer", "-i", rows, "-c", "--validate-only"]
      map (field "status") (rowsOf run.outStdout) `shouldBe` [Just (String "error")]
      map (field "status") (rowsOf val.outStdout) `shouldBe` [Just (String "invalid")]
      (run.outExit, val.outExit) `shouldBe` (ExitFailure 1, ExitFailure 1)
      let said = any ("There are multiple definitions for the identifier" `isInfixOf`)
      said (concatMap (texts . field "diagnostics") (rowsOf run.outStdout)) `shouldBe` True
      said (concatMap (texts . field "errors") (rowsOf val.outStdout)) `shouldBe` True

  -- validation decodes a row and reads none of it out, so a long list that the
  -- rule never reads does not make it go over a memory limit that the run stays
  -- under, and a bad row after it is still reported (legalese/l4-ide#1559)
  it "does not count the reading out of a long list against --max-eval-memory-mb, so it says what the run says" $
    withSystemTempDirectory "l4-validate-only" \ work -> do
      let rules = work </> "rules.l4"
          rows = work </> "rows.json"
          long = "[" <> intercalate "," (map show [1 .. 3000 :: Int]) <> "]"
      writeFile rules "IMPORT prelude\n\n@export default Maybe add up\nGIVEN wanted IS A BOOLEAN\n      prices IS A LIST OF NUMBER\nGIVETH A NUMBER\n`add up` MEANS IF wanted THEN sum prices ELSE 0\n"
      writeFile rows ("[{\"wanted\":false,\"prices\":" <> long <> "},{\"wanted\":false,\"prices\":[\"x\"]},{\"wanted\":true,\"prices\":[1,2]}]")
      let args extra = ["batch", rules, "-i", rows, "-c", "--max-eval-memory-mb", "5"] <> extra
      run <- runL4 bin (args [])
      val <- runL4 bin (args ["--validate-only"])
      map (field "status") (rowsOf run.outStdout) `shouldBe` [Just (String "success"), Just (String "error"), Just (String "success")]
      map (field "status") (rowsOf val.outStdout) `shouldBe` [Just (String "valid"), Just (String "invalid"), Just (String "valid")]
      val.outStderr `shouldNotSatisfy` ("stopped at row" `isInfixOf`)

  -- `valid` says the case can be read as the rule's inputs, and nothing of what
  -- the rule then costs: the limits are the run's, so a valid case can still
  -- stop the run at one (legalese/l4-ide#1559)
  it "calls a case valid that then goes over --max-eval-memory-mb when it is run" $
    withSystemTempDirectory "l4-validate-only" \ work -> do
      let rules = work </> "rules.l4"
          rows = work </> "rows.json"
          long = "[" <> intercalate "," (replicate 100000 "7") <> "]"
      writeFile rules "IMPORT prelude\n\n@export default Add up\nGIVEN prices IS A LIST OF NUMBER\nGIVETH A NUMBER\n`add up` MEANS sum prices\n"
      writeFile rows ("[{\"prices\":" <> long <> "}]")
      let args extra = ["batch", rules, "-i", rows, "--max-eval-memory-mb", "1"] <> extra
      val <- runL4 bin (args ["--validate-only"])
      run <- runL4 bin (args [])
      map (field "status") (rowsOf val.outStdout) `shouldBe` [Just (String "valid")]
      val.outExit `shouldBe` ExitSuccess
      map (field "status") (rowsOf run.outStdout) `shouldBe` [Just (String "error")]
      run.outStderr `shouldSatisfy` ("stopped at row 1" `isInfixOf`)

  forM_ cases \ (Case entry row accepted sameWords) ->
    it ((if accepted then "accepts " else if sameWords then "refuses, with the run's own words, " else "refuses ") <> row <> " for " <> entry) $
      checkRow bin entry row accepted sameWords

  -- an answer is shown to a person as far as 201 cells of a list, but the decoder
  -- reads a value whole: a bad cell of a longer list, past what the evaluator
  -- shows, is refused as it is in the run, for a list and for a list in a record
  forM_ longCases \ (name, entry, row, accepted) ->
    it name (checkRow bin entry row accepted True)

-- | Run a row through the export and through @--validate-only@: the verdicts
-- agree, and so do the reasons.
checkRow :: FilePath -> String -> String -> Bool -> Bool -> IO ()
checkRow bin entry row accepted sameWords =
  withSystemTempDirectory "l4-validate-only" \ work -> do
    let rows = work </> "rows.json"
    writeFile rows ("[" <> row <> "]")
    run <- runL4 bin ["batch", fixture, "-e", entry, "-i", rows, "-c"]
    val <- runL4 bin ["batch", fixture, "-e", entry, "-i", rows, "-c", "--validate-only"]
    case (rowsOf run.outStdout, rowsOf val.outStdout) of
      ([ran], [checked]) -> do
        -- the run itself decides what the row should be called
        (field "status" ran == Just (String "error")) `shouldBe` not accepted
        field "status" checked `shouldBe` Just (String (if accepted then "valid" else "invalid"))
        val.outExit `shouldBe` (if accepted then ExitSuccess else ExitFailure 1)
        -- the same reasons: what the run says went wrong is among what
        -- validation says
        if sameWords
          then forM_ (texts (field "diagnostics" ran)) \ why ->
            texts (field "errors" checked) `shouldSatisfy` (any (why `isInfixOf`))
          else pure ()
      (r, v) -> expectationFailure ("expected one row from each, got " <> show (length r) <> " and " <> show (length v))

-- | A list of 250 plans, the one at the given place (counting from 1) with
-- a field of the wrong kind, as JSON text.
longPlans :: Maybe Int -> String
longPlans bad = "[" <> intercalate "," (map plan [1 .. 250 :: Int]) <> "]"
  where
    plan i
      | Just i == bad = "{\"amount\":\"four\",\"flag\":true}"
      | otherwise = "{\"amount\":" <> show i <> ",\"flag\":true}"

-- | Rows with a long list: the list is an input itself, or a field of a record.
-- A bad cell comes at 250, past the 201 cells that the evaluator shows.
longCases :: [(String, String, String, Bool)]
longCases =
  [ ("accepts a list of 250 plans", "there are plans", "{\"plans\":" <> longPlans Nothing <> "}", True)
  , ("refuses a list of 250 plans whose 250th is wrong", "there are plans", "{\"plans\":" <> longPlans (Just 250) <> "}", False)
  , ("refuses a list of 250 plans whose 202nd is wrong", "there are plans", "{\"plans\":" <> longPlans (Just 202) <> "}", False)
  , ("accepts a record with a list of 250 plans", "folder has plans", record Nothing, True)
  , ("refuses a record with a list of 250 plans whose 250th is wrong", "folder has plans", record (Just 250), False)
  ]
  where
    record bad = "{\"folder\":{\"label\":\"f\",\"plans\":" <> longPlans bad <> "}}"
