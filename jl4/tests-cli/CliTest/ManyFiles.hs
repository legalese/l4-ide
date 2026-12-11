-- | Black-box tests for @l4 check@ and @l4 run@ given several files.
--
-- The files share one session, so that a module several of them import is
-- type-checked and evaluated once. What must not change is what each file is
-- told: whether it passes, its results, and its diagnostics are those of a run
-- of that file alone, whatever else is listed and in whatever order. Most
-- examples here are that comparison, so the run of each file alone is the
-- oracle and nothing about the wording of a diagnostic is written down twice.
--
-- One difference is allowed: a warning of import resolution that a session says
-- once ("Module not found", a shadowed or skipped copy of a library) is said
-- under the first file that meets it and not again.
module CliTest.ManyFiles (spec, fixtures) where

import Control.Monad (forM, forM_)
import Data.Aeson (Value (..), eitherDecodeStrict)
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (toList)
import Data.List (isInfixOf, isPrefixOf, partition)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Directory (createDirectoryIfMissing, makeAbsolute)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common

fixtureRoot, dir :: FilePath
fixtureRoot = "tests-cli" </> "fixtures"
dir = fixtureRoot </> "many-files"

here, there :: FilePath -> FilePath
here = (dir </>)
there = (fixtureRoot </>)

-- | Files of one directory, which therefore share one session.
oneDirectory :: [FilePath]
oneDirectory = map here
  [ "passes.l4"
  , "assert-fails.l4"
  -- two files importing a module with a type error
  , "uses-broken-one.l4"
  , "uses-broken-two.l4"
  -- two files importing a module with a warning
  , "uses-warns-one.l4"
  , "uses-warns-two.l4"
  -- a ring of imports, both its files, and one that imports it
  , "uses-ring.l4"
  , "ring-one.l4"
  , "ring-two.l4"
  -- a listed file that another listed file imports
  , "imports-listed.l4"
  , "listed-and-imported.l4"
  -- a module that does not parse, and one that imports it
  , "uses-not-parsing.l4"
  , "not-parsing.l4"
  , "imports-self.l4"
  -- a module that does not exist, imported directly and through another file
  , "imports-nothing-there-two.l4"
  , "imports-nothing-there-one.l4"
  -- a lexer warning in a module and in the file that imports it
  , "uses-nbsp.l4"
  , "shared-nbsp.l4"
  , "shared-broken.l4"
  ]

-- | Two directories with a module of one name each, and a module that only one
-- of them has.
twoDirectories :: [FilePath]
twoDirectories = map here
  [ "dir1" </> "user.l4"
  , "dir2" </> "user.l4"
  , "dir1" </> "only-here.l4"
  , "dir2" </> "wants-only-here.l4"
  , "dir1" </> "same.l4"
  , "dir2" </> "same.l4"
  ]

-- | The fixtures of the other import tests, which are in several directories.
otherImports :: [FilePath]
otherImports = map there
  [ "imports-error" </> "main.l4"
  , "imports-error" </> "broken.l4"
  , "imports-warning" </> "main.l4"
  , "imports-warning" </> "eval.l4"
  , "imports-warning" </> "partial.l4"
  , "imports-syntax" </> "main.l4"
  , "imports-lex" </> "main.l4"
  , "imports-missing" </> "main.l4"
  , "cycle2" </> "dua.l4"
  , "cycle2" </> "dub.l4"
  , "cycle3" </> "outside.l4"
  , "cycle3" </> "cycb.l4"
  , "cycle-eval" </> "outside.l4"
  , "selfimport" </> "solo.l4"
  ]

shadowDir :: FilePath
shadowDir = here "shadow"

fixtures :: [FilePath]
fixtures =
  oneDirectory <> twoDirectories <> otherImports
    <> map (shadowDir </>) ["clash.l4", "uses.l4", "via.l4", "lib" </> "clash.l4"]

-- | One line of @--json@ output.
data Report = Report
  { reportFile        :: String
  , reportOk          :: Bool
  , reportResults     :: Maybe Value
  , reportDiagnostics :: [String]
  } deriving (Eq, Show)

report :: String -> IO Report
report line = case eitherDecodeStrict (TE.encodeUtf8 (T.pack line)) of
  Right (Object o)
    | Just (String file) <- field "file" o
    , Just (Bool ok) <- field "ok" o
    , Just (Array ds) <- field "diagnostics" o ->
        pure Report
          { reportFile = T.unpack file
          , reportOk = ok
          , reportResults = field "results" o
          , reportDiagnostics = [ T.unpack d | String d <- toList ds ]
          }
  other -> fail ("not a report: " <> show other <> "\nline: " <> line)
  where
    field k = KeyMap.lookup (Key.fromString k)

-- | A warning a session says once, however many files meet it.
saidOnce :: String -> Bool
saidOnce = ("Warning | [Import Resolution]" `isPrefixOf`)

type Env = Maybe [(String, String)]

alone :: Env -> Maybe FilePath -> FilePath -> String -> FilePath -> IO (ExitCode, Report)
alone env cwd bin command file = do
  Output code out err <- runL4In cwd env bin [command, "--json", file]
  case lines out of
    [l] -> (,) code <$> report l
    ls  -> fail ("expected one line from " <> file <> ", got " <> show (length ls) <> "\n" <> out <> err)

together :: Env -> Maybe FilePath -> FilePath -> String -> [FilePath] -> IO (ExitCode, [Report])
together env cwd bin command files = do
  Output code out err <- runL4In cwd env bin (command : "--json" : files)
  reports <- mapM report (lines out)
  if length reports == length files
    then pure (code, reports)
    else fail ("expected " <> show (length files) <> " lines, got " <> show (length reports) <> "\n" <> out <> err)

-- | Every file alone, then all of them in the order given and in the reverse
-- order: each file's report is the one it gave alone, and the command succeeds
-- only if each file did.
agreesWithAlone :: Env -> Maybe FilePath -> FilePath -> String -> [FilePath] -> Expectation
agreesWithAlone env cwd bin command files = do
  solo <- forM files \ file -> (,) file <$> alone env cwd bin command file
  forM_ [files, reverse files] \ order -> do
    (code, reports) <- together env cwd bin command order
    map (.reportFile) reports `shouldBe` order
    forM_ (zip order reports) \ (file, got) -> do
      (_, want) <- maybe (fail ("no run of " <> file <> " alone")) pure (lookup file solo)
      let (onceGot, rest) = partition saidOnce got.reportDiagnostics
          (onceWant, restWant) = partition saidOnce want.reportDiagnostics
      -- the file is named in both, so that a failure says which it is
      (file, got.reportOk) `shouldBe` (file, want.reportOk)
      (file, got.reportResults) `shouldBe` (file, want.reportResults)
      (file, rest) `shouldBe` (file, restWant)
      -- a warning said once may be missing here, but none is added
      (file, filter (`notElem` onceWant) onceGot) `shouldBe` (file, [])
    (code == ExitSuccess) `shouldBe` all ((== ExitSuccess) . fst . snd) solo

withLibraryPath :: FilePath -> IO Env
withLibraryPath p = do
  parent <- getEnvironment
  pure (Just (("JL4_LIBRARY_PATH", p) : filter ((/= "JL4_LIBRARY_PATH") . fst) parent))

-- | A time limit of a second, with the count of steps off, so that however fast
-- the machine it is the time that stops a function that never ends.
timeLimit :: [String]
timeLimit = ["--eval-timeout", "1", "--max-steps", "none"]

values :: Report -> [Value]
values r = case r.reportResults of
  Just (Array xs) -> [ v | Object o <- toList xs, Just v <- [KeyMap.lookup (Key.fromString "value") o] ]
  _ -> []

says :: String -> Report -> Bool
says needle r = any (needle `isInfixOf`) r.reportDiagnostics

spec :: FilePath -> Spec
spec bin = describe "l4 check and l4 run with several files" do
  forM_ ["check", "run"] \ command -> describe ("l4 " <> command) do
    it "tells each file of one directory what a run of it alone tells it, in both orders" $
      agreesWithAlone Nothing Nothing bin command oneDirectory

    it "does the same for files of two directories, listed turn about" $
      agreesWithAlone Nothing Nothing bin command twoDirectories

    it "does the same for the files of the other import tests" $
      agreesWithAlone Nothing Nothing bin command otherImports

    it "does the same when the files are given as bare names, from their own directory" $
      agreesWithAlone Nothing (Just dir) bin command
        ["imports-listed.l4", "listed-and-imported.l4", "uses-broken-one.l4", "uses-nbsp.l4"]

    it "does the same when one name starts with ./ and the other does not" $
      agreesWithAlone Nothing (Just dir) bin command
        ["./listed-and-imported.l4", "imports-listed.l4", "./uses-broken-two.l4", "shared-broken.l4"]

    it "does the same when the files are given as absolute paths" do
      files <- mapM (makeAbsolute . here)
        ["listed-and-imported.l4", "imports-listed.l4", "uses-broken-one.l4"]
      agreesWithAlone Nothing Nothing bin command files

    it "does the same when a listed file has the name of a module in JL4_LIBRARY_PATH" do
      env <- withLibraryPath (shadowDir </> "lib")
      agreesWithAlone env Nothing bin command (map (shadowDir </>) ["clash.l4", "uses.l4", "via.l4"])

  it "gives a file the module of its own directory when two directories have one of that name" do
    (_, reports) <- together Nothing Nothing bin "run" (map here ["dir1" </> "user.l4", "dir2" </> "user.l4"])
    map values reports `shouldBe` [[String "1"], [String "2"]]

  it "does not find a module for a file because another listed file's directory has it" do
    (code, reports) <- together Nothing Nothing bin "check" (map here ["dir1" </> "only-here.l4", "dir2" </> "wants-only-here.l4"])
    code `shouldNotBe` ExitSuccess
    map (.reportOk) reports `shouldBe` [True, False]
    reports !! 1 `shouldSatisfy` says "I could not find a module with this name: only-here"

  it "gives an IMPORT the library's module when a listed file has the same name" do
    env <- withLibraryPath (shadowDir </> "lib")
    (code, reports) <- together env Nothing bin "run" (map (shadowDir </>) ["clash.l4", "uses.l4"])
    code `shouldBe` ExitSuccess
    map values reports `shouldBe` [[String "1"], [String "2"]]

  it "still warns of a differing copy of a module when that module is listed before the file that imports it" $
    withSystemTempDirectory "l4-many-files" \ tmp -> do
      let project = tmp </> "project"
          store = tmp </> "data"
      createDirectoryIfMissing True project
      createDirectoryIfMissing True (store </> "jl4" </> "libraries")
      writeFile (store </> "jl4" </> "libraries" </> "house-rules.l4") "`the rule` MEANS 2\n"
      writeFile (project </> "house-rules.l4") "`the rule` MEANS 1\n"
      writeFile (project </> "user.l4") "IMPORT `house-rules`\n\n#EVAL `the rule`\n"
      Output code _ err <- runL4WithXdgHomeIn (Just project) store bin ["check", "house-rules.l4", "user.l4"]
      code `shouldBe` ExitSuccess
      err `shouldSatisfy` ("Multiple differing copies of module `house-rules`" `isInfixOf`)

  it "does not show a file the outcomes and export warnings of a listed file that it imports" do
    (_, reports) <- together Nothing Nothing bin "run" (map here ["listed-and-imported.l4", "imports-listed.l4"])
    case reports of
      [imported, importer] -> do
        -- the imported file has both, so that there is something to leak
        imported `shouldSatisfy` says "cannot be deployed"
        imported `shouldSatisfy` says "assertion failed"
        imported.reportOk `shouldBe` False
        importer `shouldNotSatisfy` says "cannot be deployed"
        importer `shouldNotSatisfy` says "assertion failed"
        importer.reportOk `shouldBe` True
      _ -> expectationFailure ("expected two reports, got " <> show reports)

  it "shows a module's type error under each file that imports it" do
    (_, reports) <- together Nothing Nothing bin "check" (map here ["uses-broken-one.l4", "uses-broken-two.l4", "passes.l4"])
    map (.reportOk) reports `shouldBe` [False, False, True]
    forM_ (take 2 reports) (`shouldSatisfy` says "shared-broken.l4")

  it "fails a file that does not exist and still does the others" do
    let files = [here "passes.l4", here "not-there.l4", here "uses-warns-one.l4"]
    (code, reports) <- together Nothing Nothing bin "run" files
    code `shouldNotBe` ExitSuccess
    map (.reportOk) reports `shouldBe` [True, False, True]
    reports !! 1 `shouldSatisfy` says "does not exist"
    (reports !! 1).reportResults `shouldBe` Just (Array mempty)

  it "prints each file's output under its name, as that file alone prints it, and ends with a count" do
    let files = [here "passes.l4", here "assert-fails.l4"]
    solo <- mapM (\ f -> runL4 bin ["run", f]) files
    Output code out err <- runL4 bin ("run" : files)
    code `shouldBe` ExitFailure 1
    -- carriage returns are dropped on both sides: Windows ends a line with one
    let header f = "== " <> f <> ['\n']
        closing = "l4 run: 1 of 2 files failed: " <> here "assert-fails.l4" <> ['\n']
    filter (/= '\r') out `shouldBe` filter (/= '\r') (concat [ header f <> o.outStdout | (f, o) <- zip files solo ])
    filter (/= '\r') err `shouldBe` filter (/= '\r') (concatMap (.outStderr) solo <> closing)

  it "says that no file failed" do
    Output code _ err <- runL4 bin ["check", here "passes.l4", here "assert-fails.l4"]
    code `shouldBe` ExitSuccess
    map (filter (/= '\r')) (lines err) `shouldSatisfy` (elem "l4 check: 0 of 2 files failed")

  it "takes one file only without the word run, so a mistyped command is still a usage error and nothing is evaluated" do
    Output code out err <- runL4 bin ["chekc", here "passes.l4"]
    code `shouldBe` ExitFailure 1
    out `shouldBe` ""
    err `shouldSatisfy` ("Invalid argument" `isInfixOf`)

  it "stops at a time limit: the files before keep their verdicts, and the file where it happens and every later one fail and say why" do
    let files = [here "passes.l4", there "budgets" </> "never-stops.l4", here "uses-warns-one.l4"]
    Output code out err <- runL4 bin (["run", "--json"] <> timeLimit <> files)
    code `shouldBe` ExitFailure 1
    reports <- mapM report (lines out)
    map (.reportOk) reports `shouldBe` [True, False, False]
    -- the later file says why, in its results or on the error output
    show ((reports !! 2).reportResults) <> err `shouldSatisfy` ("--eval-timeout" `isInfixOf`)

  it "stops the run for a later file in another directory too" do
    let files = [there "budgets" </> "never-stops.l4", here "dir1" </> "user.l4"]
    Output _ out err <- runL4 bin (["run", "--json"] <> timeLimit <> files)
    reports <- mapM report (lines out)
    map (.reportOk) reports `shouldBe` [False, False]
    show ((reports !! 1).reportResults) <> err `shouldSatisfy` ("--eval-timeout" `isInfixOf`)
