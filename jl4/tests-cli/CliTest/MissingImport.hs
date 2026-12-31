-- | Black-box tests for legalese/l4-ide#1485 (old smucclaw/l4-ide#974): a file
-- whose @IMPORT@ names a module that does not exist is refused by every
-- command that reads what a file means, as a file with a type error is: exit 1,
-- the missing module named on the error output, and nothing written to the
-- standard output or to the directory the command was run in, no document and
-- no graph.
--
-- The table is every form of @l4@ that reads a file, run against three files:
-- one that imports a module that does not exist, one that imports a file that
-- imports one, and one that imports a file that does not typecheck. @l4 check@
-- refuses all three. Before the shared check ('LSP.L4.Rules.useCheckedTypeCheck')
-- fifteen of the forms exited 0 on the first, nine of them having written a
-- document beside the error and six having said nothing at all.
--
-- A command that is not in the table fails the example "has a row for every
-- command", so that the next command written is not forgotten. A program that
-- is not a subcommand of @l4@ is not in @l4 --help@, so the table cannot see
-- it: @jl4-schema@ is the one such program that reads a file, and it has its
-- own examples below.
module CliTest.MissingImport (spec, fixtures) where

import Control.Monad (forM_)
import Data.List (isInfixOf, isPrefixOf, sort)
import System.Directory (findExecutable, listDirectory, makeAbsolute)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures"

missingFixture, viaFixture, viaTypeErrorFixture, rowsFixture :: FilePath
missingFixture = dir </> "missing-import.l4"
viaFixture = dir </> "missing-import-via.l4"
viaTypeErrorFixture = dir </> "missing-import-via-type-error.l4"
rowsFixture = dir </> "missing-import-rows.json"

fixtures :: [FilePath]
fixtures = [missingFixture, viaFixture, viaTypeErrorFixture, rowsFixture, dir </> "missingimporthelper.l4", dir </> "typeerrorhelper.l4"]

-- | One form of the command line: how it is written for a file (and the rows
-- file and key file that some forms take), and whether it writes anything to its
-- standard output when it refuses. A form that says why on its standard output
-- (@l4 run --json@ and @l4 list-exports@ in an envelope, @l4 batch@ in the line
-- "Error: type checking failed", @l4 run@, @l4 render@ and @l4 lint@ in what
-- they print of the file) is not asked to be silent; every other form is.
data Form = Form
  { formName :: String
  , formArgs :: FilePath -> FilePath -> FilePath -> [String]
  , formSilentOut :: Bool
  }

-- | A form that is silent on the standard output when it refuses.
silent :: String -> (FilePath -> FilePath -> FilePath -> [String]) -> Form
silent name args = Form name args True

-- | A form that prints a summary or an envelope there.
prints :: String -> (FilePath -> FilePath -> FilePath -> [String]) -> Form
prints name args = Form name args False

-- | Every command of @l4@ that reads a file and works from what it means, with
-- every form of it that the examples below run. @l4 export@ is the formats that
-- @l4 export --help@ lists.
reading :: [(String, [Form])]
reading =
  [ ("run", [prints "run" \f _ _ -> ["run", f], prints "run --json" \f _ _ -> ["run", f, "--json"]])
  , ("check", [silent "check" \f _ _ -> ["check", f]])
  , ("batch", [prints "batch" \f rows _ -> ["batch", f, "-i", rows], prints "batch --validate-only" \f rows _ -> ["batch", f, "-i", rows, "--validate-only"]])
  , ("list-exports", [prints "list-exports" \f _ _ -> ["list-exports", f]])
  , ("trace", [silent "trace" \f _ _ -> ["trace", f]])
  , ("state-graph", [silent "state-graph" \f _ _ -> ["state-graph", f]])
  , ("ontology", [silent "ontology" \f _ _ -> ["ontology", f]])
  , ("render", [prints "render" \f _ _ -> ["render", f, "--format", "text"]])
  , ("nlg", [silent "nlg" \f _ _ -> ["nlg", f]])
  -- lts, verify, prove and coverage print the results for the rest of the file
  -- on standard output, under "left out", and still exit 1.
  , ("lts", [prints "lts" \f _ _ -> ["lts", f]])
  , ("explore", [silent "explore" \f _ _ -> ["explore", f]])
  , ("verify", [prints "verify" \f _ _ -> ["verify", f]])
  , ("prove", [prints "prove" \f _ _ -> ["prove", f]])
  , ("coverage", [prints "coverage" \f _ _ -> ["coverage", f]])
  , ("lint", [prints "lint" \f _ _ -> ["lint", f]])
  , ("deploy", [silent "deploy" \f _ key -> ["deploy", f, "--server", "http://127.0.0.1:9", "--api-key-file", key, "--no-wait"]])
  , ("redeploy", [silent "redeploy" \f _ key -> ["redeploy", f, "--server", "http://127.0.0.1:9", "--api-key-file", key, "--no-wait"]])
  , ("export", [silent ("export " <> fmt) \f _ _ -> ["export", fmt, f] | fmt <- exportFormats])
  ]

-- | The formats of @l4 export@. A format that is added to the command and not
-- here fails the example "has a row for every export format".
exportFormats :: [String]
exportFormats = ["dmn", "dmn-md", "bpmn", "openfisca", "blawx", "catala", "docassemble", "yscript"]

-- | Commands that read the text of a file and not what it means: they do not
-- look up its imports, and so have nothing to refuse.
textOnly :: [String]
textOnly = ["format", "ast"]

-- | Commands that read no L4 file: they convert another notation into L4, talk
-- to a deployment by its name, install a tool or run the language server.
readNoL4File :: [String]
readNoL4File = ["import", "undeploy", "deployments", "install", "lsp"]

-- | The names a help text lists under a heading, one to a line, indented by two
-- spaces: @Available commands:@ in @l4 --help@, @Formats:@ in @l4 export --help@.
listed :: String -> String -> [String]
listed heading helpText =
  [ takeWhile (/= ' ') (drop 2 l)
  | l <- takeWhile (not . null) (drop 1 (dropWhile (not . (heading `isPrefixOf`)) (map (filter (/= '\r')) (lines helpText))))
  , "  " `isPrefixOf` l, not ("   " `isPrefixOf` l) ]

-- | The three files @l4 check@ refuses, with what each does and the module
-- name the error must carry (the type error's has none to name).
scenarios :: [(String, FilePath, Maybe String)]
scenarios =
  [ ("imports a module that does not exist", missingFixture, Just "nosuchmodule")
  , ("imports a file that imports a module that does not exist", viaFixture, Just "nosuchmodule")
  , ("imports a file that does not typecheck", viaTypeErrorFixture, Nothing)
  ]

spec :: FilePath -> Spec
spec bin = describe "a file whose import cannot be used is refused by every command that reads it (legalese/l4-ide#1485)" $ do
  describe "the table" $ do
    it "has a row for every command" $ do
      Output _ helpText _ <- runL4 bin ["--help"]
      let commands = listed "Available commands:" helpText
      commands `shouldSatisfy` (not . null)
      sort commands `shouldBe` sort (map fst reading <> textOnly <> readNoL4File)

    it "has a row for every export format" $ do
      Output _ helpText _ <- runL4 bin ["export", "--help"]
      let formats = listed "Formats:" helpText
      formats `shouldSatisfy` (not . null)
      sort formats `shouldBe` sort exportFormats

  -- the same refusal, for a program `l4 --help` does not list
  forM_ scenarios \ (what, fixture, names) ->
    it ("jl4-schema refuses a file that " <> what <> ", and writes no schema") $
      withSystemTempDirectory "l4-missing-import-schema" \ work -> do
        schema <- findExecutable "jl4-schema" >>= maybe (fail "jl4-schema is not on the PATH: run this with cabal test") pure
        file <- makeAbsolute fixture
        Output code sout serr <- runL4In (Just work) Nothing schema [file]
        code `shouldBe` ExitFailure 1
        sout `shouldBe` ""
        forM_ names \ name -> serr `shouldSatisfy` (name `isInfixOf`)
        listDirectory work >>= (`shouldBe` [])

  forM_ scenarios \ (what, fixture, names) ->
    describe ("a file that " <> what) $ do
      it "is refused by l4 check, which the other commands are held to" $ do
        Output code _ serr <- runL4 bin ["check", fixture]
        code `shouldBe` ExitFailure 1
        forM_ names \ name -> serr `shouldSatisfy` (name `isInfixOf`)

      forM_ (concatMap snd reading) \ form ->
        it ("is refused by l4 " <> form.formName <> ": exit 1, " <> maybe "with an error" (const "naming the module") names) $
          withSystemTempDirectory "l4-missing-import" \ work -> do
            file <- makeAbsolute fixture
            rows <- makeAbsolute rowsFixture
            -- the key file is there for deploy and redeploy, which read it first;
            -- they are pointed at a port nothing listens on, and must refuse
            -- before they get as far as it
            let key = work </> "key"
            writeFile key "unused\n"
            Output code sout serr <- runL4In (Just work) Nothing bin (form.formArgs file rows key)
            code `shouldBe` ExitFailure 1
            (serr <> sout) `shouldSatisfy` (not . null)
            -- deploy and redeploy refuse before they try the server: a clean
            -- file given the same flags fails at the connection instead
            (serr <> sout) `shouldNotSatisfy` ("Could not reach" `isInfixOf`)
            -- named in the error output, or, for a form that says why on its
            -- standard output, in that
            forM_ names \ name -> (serr <> sout) `shouldSatisfy` (name `isInfixOf`)
            forM_ names \ name -> if form.formSilentOut then serr `shouldSatisfy` (name `isInfixOf`) else pure ()
            -- nothing is written: no document on the standard output, and no
            -- file in the directory the command ran in (a graph, a model)
            if form.formSilentOut then sout `shouldBe` "" else pure ()
            listDirectory work >>= (`shouldBe` ["key"])
