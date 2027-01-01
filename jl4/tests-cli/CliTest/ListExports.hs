-- | Black-box tests for @l4 list-exports@: the @\@export@ functions of a file,
-- one JSON line a file, with the value of each one that takes no input.
--
-- The fixtures are in @tests-cli/fixtures/list-exports@, and the goldens of
-- the lines of the ones that check cleanly are in its @expected@ directory.
-- The checker's own wording is not written down here: a file that does not
-- check, an export the export check refuses and an export whose copy does not
-- check are asserted by what the line says about them and not by a golden of
-- the diagnostics.
module CliTest.ListExports (spec, fixtures) where

import Control.Monad (forM, forM_, unless)
import Data.Aeson (Value (..), eitherDecodeStrict)
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (toList)
import Data.List (isInfixOf)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures" </> "list-exports"

-- | The files these tests read, checked before hspec runs anything.
fixtures :: [FilePath]
fixtures = map (dir </>) $
  [ "terms.l4"
  , "fails.l4"
  , "does-not-check.l4"
  , "no-exports.l4"
  , "not-exportable.l4"
  , "steps.l4"
  , "forever.l4"
  , "supplier-terms.l4"
  , "imports-terms.l4"
  , "with-trace.l4"
  , "imported-assume.l4"
  , "imported-assume-lib.l4"
  , "undetermined.l4"
  , "shadowed-name.l4"
  , "shadowed-name-lib.l4"
  , "copy-clash.l4"
  , "copy-clash.l4.exports.l4"
  , "rows-empty.json"
  ] <> [ "expected" </> g | g <- goldens ]

goldens :: [FilePath]
goldens = [ "terms.ndjson", "fails.ndjson", "no-exports.ndjson", "imports-terms.ndjson", "with-trace.ndjson" ]

-- | The clock every run is given, so that @TODAY@ is the same everywhere.
clock :: [String]
clock = ["--fixed-now", "2026-12-21T00:00:00Z"]

-- | Run the command in the fixture directory, so that each @"file"@ of the
-- output is the bare name given and the same on every machine.
listExports :: FilePath -> [String] -> IO Output
listExports bin args = runL4In (Just dir) Nothing bin (["list-exports"] <> clock <> args)

-- | One line of the output, read.
parseLine :: String -> IO Value
parseLine line = case eitherDecodeStrict (TE.encodeUtf8 (T.pack line)) of
  Right v -> pure v
  Left e -> fail ("not JSON: " <> e <> "\nline: " <> line)

field :: String -> Value -> Maybe Value
field k = \ case
  Object o -> KeyMap.lookup (Key.fromString k) o
  _ -> Nothing

-- | The exports of a line, by name.
exportsOf :: Value -> [(String, Value)]
exportsOf line = case field "exports" line of
  Just (Array xs) -> [ (T.unpack n, x) | x <- toList xs, Just (String n) <- [field "name" x] ]
  _ -> []

statusOf :: Value -> Maybe String
statusOf x = case field "status" x of
  Just (String s) -> Just (T.unpack s)
  _ -> Nothing

-- | Run on the given files, expect one line each, and give them with the
-- exit status.
lines' :: FilePath -> [FilePath] -> IO (ExitCode, [Value])
lines' bin = linesWith bin []

-- | 'lines'', with options before the files.
linesWith :: FilePath -> [String] -> [FilePath] -> IO (ExitCode, [Value])
linesWith bin flags files = do
  Output code out err <- listExports bin (flags <> files)
  vs <- mapM parseLine (lines out)
  unless (length vs == length files) $
    expectationFailure ("expected " <> show (length files) <> " lines, got " <> show (length vs) <> "\n" <> out <> err)
  pure (code, vs)

-- | Standard output equal to a golden, and the exit status the claim is
-- about: the exit status is part of it, so it is asserted and not assumed.
expectGoldenLines :: FilePath -> ExitCode -> [FilePath] -> FilePath -> IO ()
expectGoldenLines bin want files golden = do
  Output code out err <- listExports bin files
  expected <- readUtf8 (dir </> "expected" </> golden)
  code `shouldBe` want
  unless (unCrlf out == unCrlf expected) $
    expectationFailure $
      "Output does not match golden " <> golden
        <> "\n(to update: cd jl4/tests-cli/fixtures/list-exports && l4 list-exports "
        <> unwords (clock <> files) <> " > expected/" <> golden <> ")"
        <> "\n--- got ---\n" <> out <> "\n--- golden ---\n" <> expected <> "\n--- stderr ---\n" <> err
 where
  unCrlf = filter (/= '\r')

spec :: FilePath -> Spec
spec bin = describe "l4 list-exports" $ do
  it "lists each export with its name, description, type and, if it takes no input, its value" $
    expectGoldenLines bin ExitSuccess ["terms.l4"] "terms.ndjson"

  it "reports an export whose evaluation fails on that export, and still lists the others, and exits 1" $
    expectGoldenLines bin (ExitFailure 1) ["fails.l4"] "fails.ndjson"

  it "lists a file that checks and exports nothing, with no exports, and exits 0" $
    expectGoldenLines bin ExitSuccess ["no-exports.l4"] "no-exports.ndjson"

  it "lists a file's own exports and not those of a module it imports" $
    expectGoldenLines bin ExitSuccess ["imports-terms.l4"] "imports-terms.ndjson"

  it "gives each export its own value when the file has #TRACE directives before and between them" $
    expectGoldenLines bin ExitSuccess ["with-trace.l4"] "with-trace.ndjson"

  -- An ASSUME that an imported module declares is not an input of an export of
  -- this file, and the export check refuses an @export that reaches one, so
  -- the export is listed with the reason and is not evaluated. It does not come
  -- to undetermined, which is what it did before the check said so.
  it "lists an export that reads an ASSUME an imported module declares as not exportable, with the reason, and exits 0" $ do
    Output code out _ <- listExports bin ["imported-assume.l4"]
    code `shouldBe` ExitSuccess
    line <- parseLine out
    let rate = lookup "rate fact" (exportsOf line)
    (statusOf =<< rate) `shouldBe` Just "not exportable"
    (field "reason" =<< rate) `shouldSatisfy` (\ r -> fmap (isInfixOf "`base rate`" . unText) r == Just True)
    (field "value" =<< rate) `shouldBe` Nothing
    -- the one that does not read it is still a value
    (statusOf =<< lookup "plain fact" (exportsOf line)) `shouldBe` Just "success"

  -- An export that takes no input and waits on an assumption that no input can
  -- supply is undetermined, with what it needs, and fails the run; the export
  -- beside it is still a value.
  it "lists an export that waits on an assumption local to its definition as undetermined, with what it needs, and exits 1" $ do
    (code, [line]) <- lines' bin ["undetermined.l4"]
    code `shouldBe` ExitFailure 1
    field "ok" line `shouldBe` Just (Bool True)
    let waits = lookup "waits" (exportsOf line)
    (statusOf =<< waits) `shouldBe` Just "undetermined"
    (field "needs" =<< field "undetermined" =<< waits) `shouldBe` Just (Array (pure (String "rate")))
    (field "value" =<< waits) `shouldBe` Nothing
    (statusOf =<< lookup "plain" (exportsOf line)) `shouldBe` Just "success"

  -- The same when the answer holds the fact nobody supplied inside it, as a
  -- field of a record or a member of a list: its JSON would have the text
  -- <assumed:late> in the place of the field (legalese/l4-ide#1605).
  it "lists an export whose answer holds an unsupplied fact inside a record or a list as undetermined, not as a value with a marker in it" $ do
    (code, [line]) <- lines' bin ["undetermined.l4"]
    code `shouldBe` ExitFailure 1
    forM_ ["inside a record", "inside a list"] $ \name -> do
      let e = lookup name (exportsOf line)
      (statusOf =<< e) `shouldBe` Just "undetermined"
      (field "needs" =<< field "undetermined" =<< e) `shouldBe` Just (Array (pure (String "late")))
      (field "value" =<< e) `shouldBe` Nothing

  it "lists the other exports of a file when one export's name is ambiguous, and says why for that one" $ do
    (code, [line]) <- lines' bin ["shadowed-name.l4"]
    code `shouldBe` ExitFailure 1
    -- the file checks
    field "ok" line `shouldBe` Just (Bool True)
    let value name = field "value" =<< lookup name (exportsOf line)
    value "first fact" `shouldBe` Just (Number 1)
    value "last fact" `shouldBe` Just (Number 2)
    -- the one export that cannot be done says why, in the checker's words
    let forum = lookup "forum" (exportsOf line)
    (statusOf =<< forum) `shouldBe` Just "error"
    (field "error" =<< forum) `shouldSatisfy` (\ e -> fmap (any (isInfixOf "forum") . strings') e == Just True)

  it "reads a listed file that has the name of the copy of another as itself, in either order" $ do
    forM_ [["copy-clash.l4", "copy-clash.l4.exports.l4"], ["copy-clash.l4.exports.l4", "copy-clash.l4"]] \ files -> do
      (code, ls) <- lines' bin files
      code `shouldBe` ExitSuccess
      [ (field "file" l, map fst (exportsOf l)) | l <- ls ]
        `shouldBe` [ (Just (String (T.pack f)), names) | (f, names) <- zip files (map nameOf files) ]

  it "lists each file its own exports when a file and the module it imports are listed together" $ do
    (code, [importing, imported]) <- lines' bin ["imports-terms.l4", "supplier-terms.l4"]
    code `shouldBe` ExitSuccess
    map fst (exportsOf importing) `shouldBe` ["own fact"]
    map fst (exportsOf imported) `shouldBe` ["supplier fact"]

  it "says what each kind of answer is, so that a script need not guess from the value" $ do
    (code, [line]) <- lines' bin ["terms.l4"]
    code `shouldBe` ExitSuccess
    field "ok" line `shouldBe` Just (Bool True)
    field "schema" line `shouldBe` Just (Number 1)
    let status name = statusOf =<< lookup name (exportsOf line)
    status "governing law" `shouldBe` Just "success"
    status "monthly fee" `shouldBe` Just "needs input"
    status "renewal terms" `shouldBe` Just "refused"
    -- a MAYBE that is NOTHING is a value, JSON null, and not a missing one
    (field "value" =<< lookup "notice period" (exportsOf line)) `shouldBe` Just Null
    status "notice period" `shouldBe` Just "success"
    -- an export that needs input lists its inputs and has no value
    let fee = lookup "monthly fee" (exportsOf line)
    (field "params" =<< fee) `shouldSatisfy` (\ ps -> fmap (length . toList') ps == Just 1)
    (field "value" =<< fee) `shouldBe` Nothing
    -- a param has a description, "" when the file gives none, as an export does
    (field "params" =<< fee) `shouldSatisfy` (\ ps -> fmap (map (field "description") . toList') ps == Just [Just (String "")])
    -- the reason of a refusal is text, as the reason of a function that is not exportable is
    (field "reason" =<< lookup "renewal terms" (exportsOf line)) `shouldSatisfy` isText

  it "gives, for each export that takes no input, the value that l4 batch gives for it" $ do
    (_, [line]) <- lines' bin ["terms.l4"]
    let successes = [ (name, v) | (name, x) <- exportsOf line, statusOf x == Just "success", Just v <- [field "value" x] ]
    -- the claim would be empty if no export of the fixture came to a value
    length successes `shouldSatisfy` (>= 7)
    forM_ successes \ (name, v) -> do
      Output code out err <- runL4In (Just dir) Nothing bin
        (["batch", "terms.l4", "-i", "rows-empty.json", "-e", name] <> clock)
      (name, code) `shouldBe` (name, ExitSuccess)
      row <- parseLine out
      let batched = case field "output" row of
            Just (Array rs) | [r] <- toList rs -> field "result" r
            _ -> Nothing
      (name, batched, err == "") `shouldBe` (name, Just v, True)

  -- The files here have no notice of import resolution to say. One that has
  -- (a library visible in two copies, say) is said under the first file that
  -- meets it, as for l4 check and l4 run with several files, and not again.
  it "gives one line a file, in the order given, and the line each gives alone" $ do
    solo <- forM ["terms.l4", "no-exports.l4", "fails.l4"] \ f -> do
      (_, [l]) <- lines' bin [f]
      pure l
    (_, together) <- lines' bin ["terms.l4", "no-exports.l4", "fails.l4"]
    together `shouldBe` solo
    (_, reversed) <- lines' bin ["fails.l4", "no-exports.l4", "terms.l4"]
    reversed `shouldBe` reverse solo

  it "gives a file that does not check its diagnostics and no exports, exits 1, and still does the other files" $ do
    (code, [bad, good]) <- lines' bin ["does-not-check.l4", "terms.l4"]
    code `shouldBe` ExitFailure 1
    field "file" bad `shouldBe` Just (String "does-not-check.l4")
    field "ok" bad `shouldBe` Just (Bool False)
    field "exports" bad `shouldBe` Just (Array mempty)
    (field "diagnostics" bad) `shouldSatisfy` (\ d -> fmap (not . null . toList') d == Just True)
    field "ok" good `shouldBe` Just (Bool True)
    length (exportsOf good) `shouldSatisfy` (> 0)

  it "gives a file that cannot be read a line of its own, exits 1, and still does the other files" $ do
    (code, [missing, good]) <- lines' bin ["there-is-no-such-file.l4", "no-exports.l4"]
    code `shouldBe` ExitFailure 1
    field "file" missing `shouldBe` Just (String "there-is-no-such-file.l4")
    field "ok" missing `shouldBe` Just (Bool False)
    field "ok" good `shouldBe` Just (Bool True)

  it "lists an export the export check refuses, with the reason, and does not evaluate it" $ do
    (code, [line]) <- lines' bin ["not-exportable.l4"]
    code `shouldBe` ExitSuccess
    let adder = lookup "adder" (exportsOf line)
    (statusOf =<< adder) `shouldBe` Just "not exportable"
    (field "reason" =<< adder) `shouldSatisfy` (\ r -> fmap (isInfixOf "cannot be deployed" . unText) r == Just True)
    (field "reason" =<< adder) `shouldSatisfy` isText
    (field "value" =<< adder) `shouldBe` Nothing
    -- the export beside it is not dropped
    (statusOf =<< lookup "beside it" (exportsOf line)) `shouldBe` Just "success"

  it "stops an export that goes over --max-steps, says which limit on that export, and still lists the others" $ do
    (code, [line]) <- linesWith bin ["--max-steps", "100"] ["steps.l4"]
    code `shouldBe` ExitFailure 1
    let slow = lookup "slow" (exportsOf line)
    (statusOf =<< slow) `shouldBe` Just "error"
    (field "limit" =<< slow) `shouldBe` Just (String "steps")
    (field "value" =<< slow) `shouldBe` Nothing
    (field "value" =<< lookup "quick" (exportsOf line)) `shouldBe` Just (Number 1)
    (field "value" =<< lookup "also quick" (exportsOf line)) `shouldBe` Just (Number 2)
    -- the same file under the default limit gives every value and exits 0
    (code', [line']) <- lines' bin ["steps.l4"]
    code' `shouldBe` ExitSuccess
    (field "value" =<< lookup "slow" (exportsOf line')) `shouldBe` Just (Number 1000)

  it "stops the run at an export that goes over --eval-timeout: nothing after it is evaluated, in that file or the next" $ do
    Output code out err <- listExports bin ["--max-steps", "none", "--eval-timeout", "1", "forever.l4", "no-exports.l4", "terms.l4"]
    code `shouldBe` ExitFailure 1
    [forever, _, terms] <- mapM parseLine (lines out)
    (field "limit" =<< lookup "never" (exportsOf forever)) `shouldBe` Just (String "time")
    -- the one after it in the same file was not evaluated, and says so
    let later = lookup "after" (exportsOf forever)
    (statusOf =<< later) `shouldBe` Just "error"
    (field "evaluated" =<< later) `shouldBe` Just (Bool False)
    -- the next file is still listed, its exports that take no input unevaluated
    (field "ok" terms) `shouldBe` Just (Bool True)
    (statusOf =<< lookup "forum" (exportsOf terms)) `shouldBe` Just "error"
    (statusOf =<< lookup "monthly fee" (exportsOf terms)) `shouldBe` Just "needs input"
    -- and the error output says why the command failed
    err `shouldSatisfy` ("--eval-timeout" `isInfixOf`)

  where
    toList' :: Value -> [Value]
    toList' = \ case
      Array xs -> toList xs
      _ -> []
    strings' :: Value -> [String]
    strings' = \ case
      String s -> [T.unpack s]
      _ -> []
    isText :: Maybe Value -> Bool
    isText = \ case
      Just (String _) -> True
      _ -> False
    unText :: Value -> String
    unText = \ case
      String s -> T.unpack s
      _ -> ""
    -- the names a fixture exports, for the one fixture that is listed by name
    nameOf :: FilePath -> [String]
    nameOf = \ case
      "copy-clash.l4" -> ["x fact"]
      _ -> ["other fact"]
