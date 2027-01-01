-- | What the tests of the analysis commands, @l4 prove@, @l4 verify@ and
-- @l4 coverage@, have in common: the checks every one of their reports must
-- pass (colour, and a file it cannot check), and reading a report as JSON.
module CliTest.Report
  ( Runner
  , runner
  , reportSpec
  , fixtures
  , typeErrorFixture
  , parseErrorFixture
  , stripEscapes
  , envWith
  , envWithPath
  , within
  , jsonRun
  , jsonRunWith
  , decodeOrFail
  , field
  , stringValue
  , stringAt
  , intAt
  , arrayAt
  , objectStrings
  , decisionsIn
  , summaryInt
  ) where

import Control.Concurrent (forkIO, killThread)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Exception (onException)
import Control.Monad (unless)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BSL
import Data.Aeson (Value (..), eitherDecode)
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Char (toUpper)
import Data.Foldable (toList)
import Data.List (isInfixOf)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Directory (findExecutable)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import qualified System.Info as Info
import System.IO (hSetBinaryMode)
import System.Process (StdStream (..), proc, waitForProcess, withCreateProcess)
import qualified System.Process as Process
import System.Timeout (timeout)
import Test.Hspec

import CliTest.Common

-- | Run the @l4@ binary with these arguments: 'Nothing' inherits this
-- process's environment, @'Just' env@ replaces it. Gives the exit status,
-- standard output and standard error, with LF newlines on every platform
-- ('unixNewlines').
type Runner = Maybe [(String, String)] -> [String] -> IO (ExitCode, String, String)

runner :: FilePath -> Runner
runner bin menv args = do
  Output code sout serr <- unixOutput <$> runL4WithEnv menv bin args
  pure (code, sout, serr)

typeErrorFixture, parseErrorFixture, unparsedImportFixture, missingImportFixture :: FilePath
typeErrorFixture = fixtureDir </> "typecheck-error.l4"
parseErrorFixture = fixtureDir </> "garbage.l4"
unparsedImportFixture = fixtureDir </> "analysis-imports" </> "unparsed" </> "main.l4"
missingImportFixture = fixtureDir </> "analysis-imports" </> "missing" </> "main.l4"

fixtures :: [FilePath]
fixtures =
  [ typeErrorFixture, parseErrorFixture, unparsedImportFixture, missingImportFixture
  , fixtureDir </> "analysis-imports" </> "unparsed" </> "helper.l4" ]

----------------------------------------------------------------------------
-- What the three commands share: colour, and a file that cannot be checked
----------------------------------------------------------------------------

-- | The report is coloured as a reading aid only: the same words with colour
-- and without it, never in JSON, and by default only on a terminal that
-- wants it (no NO_COLOR, no TERM=dumb).
reportSpec :: FilePath -> String -> FilePath -> String -> Spec
reportSpec bin cmd fixture heading = do
  describe "colour" $ do
    it "colours the report with --color always, even with NO_COLOR set, in the words of --color never" $ do
      env <- envWith [("NO_COLOR", "1")]
      (code, coloured, _) <- run (Just env) [cmd, fixture, "--color", "always"]
      (code', plain, _) <- run Nothing [cmd, fixture, "--color", "never"]
      coloured `shouldSatisfy` ("\ESC[" `isInfixOf`)
      stripEscapes coloured `shouldBe` plain
      code `shouldBe` code'

    it "writes no escape codes with --color never, nor by default when its output is not a terminal" $ do
      (_, plain, _) <- run Nothing [cmd, fixture, "--color", "never"]
      (_, piped, _) <- run Nothing [cmd, fixture]
      plain `shouldNotSatisfy` ("\ESC" `isInfixOf`)
      piped `shouldBe` plain

    it "never colours --json, even with --color always" $ do
      (_, sout, _) <- run Nothing [cmd, "--json", fixture, "--color", "always"]
      sout `shouldNotSatisfy` ("\ESC" `isInfixOf`)
      _ <- decodeOrFail sout
      pure ()

    it "colours a terminal by default, unless NO_COLOR is set to something or TERM is dumb" $
      onTerminal bin \onTty -> do
        parent <- getEnvironment
        let base = [ kv | kv@(k, _) <- parent, k `notElem` ["TERM", "NO_COLOR"] ]
            withTerm term extra = ("TERM", term) : extra <> base
        control <- onTty (withTerm "xterm" []) [cmd, fixture]
        unless (heading `isInfixOf` control) $
          pendingWith ("could not run l4 on a pseudo-terminal here; it printed: " <> show control)
        control `shouldSatisfy` ("\ESC[" `isInfixOf`)
        emptyNoColor <- onTty (withTerm "xterm" [("NO_COLOR", "")]) [cmd, fixture]
        emptyNoColor `shouldSatisfy` ("\ESC[" `isInfixOf`)
        noColor <- onTty (withTerm "xterm" [("NO_COLOR", "1")]) [cmd, fixture]
        noColor `shouldSatisfy` (heading `isInfixOf`)
        noColor `shouldNotSatisfy` ("\ESC[" `isInfixOf`)
        dumb <- onTty (withTerm "dumb" []) [cmd, fixture]
        dumb `shouldSatisfy` (heading `isInfixOf`)
        dumb `shouldNotSatisfy` ("\ESC[" `isInfixOf`)

    it "refuses a --color it does not know, exit 1" $ do
      (code, _, serr) <- run Nothing [cmd, fixture, "--color", "sometimes"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("expected auto, always or never" `isInfixOf`)

  describe "a file it cannot check" $ do
    it "exits 1 on a file that does not type-check, showing why" $
      cannotCheck typeErrorFixture "type-mismatch"

    it "exits 1 on a file that does not parse, showing why" $
      cannotCheck parseErrorFixture "syntax-error"

    -- The file itself checks, but what it imports does not: `l4 check` and
    -- `l4 run` refuse it, and so must each analysis, rather than report on
    -- the file as if the import were not there.
    it "exits 1 on a file that imports a file that does not parse, showing why" $
      cannotCheck unparsedImportFixture "import/module-has-errors"

    it "exits 1 on a file that imports a module that does not exist, showing why" $
      cannotCheck missingImportFixture "import/module-not-found"
 where
  run = runner bin
  cannotCheck file diagnostic = do
    (code, sout, serr) <- run Nothing [cmd, file]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("could not be checked" `isInfixOf`)
    (sout <> serr) `shouldSatisfy` (diagnostic `isInfixOf`)
    serr `shouldNotSatisfy` ("BadDependency" `isInfixOf`)
    -- only why the file could not be checked: nothing was evaluated
    (sout <> serr) `shouldNotSatisfy` ("could not be evaluated" `isInfixOf`)
    (jcode, jout, jerr) <- run Nothing [cmd, "--json", file]
    jcode `shouldBe` ExitFailure 1
    jout `shouldNotSatisfy` ("\"ok\":true" `isInfixOf`)
    jerr `shouldNotSatisfy` ("BadDependency" `isInfixOf`)

-- | Text with its SGR escape codes taken out.
stripEscapes :: String -> String
stripEscapes = \case
  '\ESC' : '[' : rest -> stripEscapes (drop 1 (dropWhile (/= 'm') rest))
  c : rest -> c : stripEscapes rest
  [] -> []

-- | Run the body with a way to run l4 on a pseudo-terminal, with this
-- environment, through @script@: the standard output of what it printed
-- there. Pending where there is no @script@ to do it with.
onTerminal :: FilePath -> (([(String, String)] -> [String] -> IO String) -> IO ()) -> IO ()
onTerminal bin body = do
  mscript <- findExecutable "script"
  case (mscript, Info.os) of
    (Just script, "darwin") -> body (viaScript (\args -> proc script (["-q", "/dev/null", bin] <> args)))
    (Just script, "linux") -> body (viaScript (\args -> proc script ["-qec", unwords (map shellQuote (bin : args)), "/dev/null"]))
    _ -> pendingWith "no `script` here to run l4 on a pseudo-terminal with"
 where
  shellQuote s = "'" <> concatMap (\c -> if c == '\'' then "'\\''" else [c]) s <> "'"
  viaScript mk childEnv args = do
    let cp = (mk args)
          { Process.std_in = CreatePipe, Process.std_out = CreatePipe, Process.std_err = CreatePipe
          , Process.env = Just childEnv }
    result <- timeout (60 * 1000000) $ withCreateProcess cp \_ mout merr ph -> case (mout, merr) of
      (Just hout, Just herr) -> do
        hSetBinaryMode hout True
        hSetBinaryMode herr True
        errVar <- newEmptyMVar
        reader <- forkIO (BS.hGetContents herr >>= putMVar errVar)
        outBytes <- BS.hGetContents hout `onException` killThread reader
        _ <- takeMVar errVar `onException` killThread reader
        _ <- waitForProcess ph
        pure (T.unpack (TE.decodeUtf8Lenient outBytes))
      _ -> pure ""
    maybe (expectationFailure "l4 did not finish within 60 s on a pseudo-terminal" >> pure "") pure result

----------------------------------------------------------------------------
-- Running, and JSON
----------------------------------------------------------------------------

-- | This process's environment with these variables set.
envWith :: [(String, String)] -> IO [(String, String)]
envWith extra = do
  parent <- getEnvironment
  pure (extra <> [ kv | kv@(k, _) <- parent, k `notElem` map fst extra ])

-- | This process's environment, with @PATH@ only this directory and neither
-- solver variable set, so that no solver installed on this machine is found
-- (nor @Z3_MEMORY_MB@, so that z3 gets its usual limit).
-- Names are compared without case, as Windows compares them (its @Path@ is
-- @PATH@).
envWithPath :: FilePath -> IO [(String, String)]
envWithPath path = do
  parent <- getEnvironment
  pure (("PATH", path) : [ kv | kv@(k, _) <- parent, map toUpper k `notElem` ["PATH", "Z3_EXE", "CVC5_EXE", "Z3_MEMORY_MB"] ])

-- | Run, and give up after so many seconds, failing the test: for a command
-- that, when it regresses, never answers at all.
within :: Int -> IO (ExitCode, String, String) -> ((ExitCode, String, String) -> IO ()) -> IO ()
within secs act check = do
  r <- timeout (secs * 1000000) act
  case r of
    Nothing -> expectationFailure ("did not finish within " <> show secs <> " s")
    Just result -> check result

-- | Run and read standard output as a JSON report.
jsonRun :: Runner -> [String] -> IO (ExitCode, Value)
jsonRun run = jsonRunWith run Nothing

jsonRunWith :: Runner -> Maybe [(String, String)] -> [String] -> IO (ExitCode, Value)
jsonRunWith run env args = do
  (code, sout, serr) <- run env args
  case decodeJson sout of
    Right v -> pure (code, v)
    Left e -> do
      expectationFailure ("JSON parse failed: " <> e <> "\nstdout:\n" <> sout <> "\nstderr:\n" <> serr)
      pure (code, Null)

decodeOrFail :: String -> IO Value
decodeOrFail sout = case decodeJson sout of
  Right v -> pure v
  Left e -> do
    expectationFailure ("JSON parse failed: " <> e <> "\nstdout:\n" <> sout)
    pure Null

-- | Decode as UTF-8, not byte by byte: a name in a report can be any text.
decodeJson :: String -> Either String Value
decodeJson = eitherDecode . BSL.fromStrict . TE.encodeUtf8 . T.pack

field :: String -> Value -> Maybe Value
field k = \case
  Object o -> KeyMap.lookup (Key.fromString k) o
  _ -> Nothing

stringValue :: Value -> Maybe String
stringValue = \case
  String t -> Just (T.unpack t)
  _ -> Nothing

stringAt :: String -> Value -> Maybe String
stringAt k v = field k v >>= stringValue

intAt :: String -> Value -> Maybe Int
intAt k v = case field k v of
  Just (Number n) -> Just (round n)
  _ -> Nothing

arrayAt :: String -> Value -> [Value]
arrayAt k v = case field k v of
  Just (Array xs) -> toList xs
  _ -> []

-- | The string members of an object, by name.
objectStrings :: Value -> [(String, String)]
objectStrings = \case
  Object o -> [ (Key.toString k, T.unpack t) | (k, String t) <- KeyMap.toList o ]
  _ -> []

-- | The decisions of an @l4 verify@ or @l4 coverage@ JSON report.
decisionsIn :: Value -> [Value]
decisionsIn = arrayAt "decisions"

summaryInt :: String -> Value -> Maybe Int
summaryInt k env = field "summary" env >>= intAt k
