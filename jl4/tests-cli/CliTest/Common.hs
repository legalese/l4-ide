-- | What the black-box tests of the @l4@ CLI have in common: running the
-- binary and reading what it printed, and finding the fixtures.
--
-- Each module under "CliTest" is the tests of one command, and takes the path of
-- the binary that "Main" has found.
module CliTest.Common
  ( Output (..)
  , runL4
  , runL4WithEnv
  , runL4WithEnvExtra
  , runL4In
  , readOutputs
  , readUtf8
  , unixNewlines
  , unixOutput
  , fixtureDir
  , withZ3
  ) where

import Control.Concurrent (forkIO, killThread)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Exception (onException)
import qualified Data.ByteString as BS
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Directory (findExecutable)
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode)
import System.IO (Handle, hClose, hSetBinaryMode)
import System.Process
  ( CreateProcess (..)
  , StdStream (..)
  , proc
  , waitForProcess
  , withCreateProcess
  )
import Test.Hspec

data Output = Output
  { outExit   :: ExitCode
  , outStdout :: String
  , outStderr :: String
  } deriving (Eq, Show)

-- | Run the l4 binary and capture its stdout + stderr.
--
-- Reads both streams as raw bytes and decodes them as UTF-8 leniently,
-- bypassing @readCreateProcessWithExitCode@'s reliance on the system
-- locale encoding. On Windows CI runners the locale is typically CP1252,
-- which rejects the UTF-8 lead bytes (0xC2, 0xE2, …) that @l4.exe@
-- writes for section markers (§) and en/em-dashes in help text — that
-- is the @hGetContents: cannot decode byte sequence starting from 194@
-- failure we saw on the first Windows build.
runL4 :: FilePath -> [String] -> IO Output
runL4 = runL4WithEnv Nothing

-- | Like 'runL4', but run the child process with an explicit environment.
--
-- @Nothing@ inherits the parent environment (the default). @Just env@ replaces
-- it wholesale, which lets a test force a particular library-resolution regime
-- (e.g. dropping @JL4_LIBRARY_PATH@ to exercise the embedded-library fallback)
-- regardless of what CI happens to export into the parent process.
runL4WithEnv :: Maybe [(String, String)] -> FilePath -> [String] -> IO Output
runL4WithEnv = runL4In Nothing

-- | Like 'runL4WithEnv', but also lets a test choose the child's working
-- directory.
--
-- This matters for library resolution: the CLI derives its root directory from
-- @takeDirectory@ of the entry path, so @l4 check main.l4@ run from inside the
-- project (root directory @"."@) exercises a different resolution path than
-- @l4 check some/dir/main.l4@ run from the package root. Every fixture path in
-- this suite carries a directory component, so without this the @"."@ case is
-- never covered — which is how a bare @l4 run total.l4@ lost the stdlib's names
-- (measured on plain main) without a red test.
runL4In :: Maybe FilePath -> Maybe [(String, String)] -> FilePath -> [String] -> IO Output
runL4In mCwd mEnv bin args = do
  let cp = (proc bin args)
        { std_in  = CreatePipe
        , std_out = CreatePipe
        , std_err = CreatePipe
        , env     = mEnv
        , cwd     = mCwd
        }
  -- 'withCreateProcess' terminates the child if this thread is interrupted, by a
  -- 'timeout' round the call or anything else. Without it a child that never
  -- finishes outlives the suite: an old jl4-schema on a long import ring did,
  -- seven times over, with launchd as its parent.
  withCreateProcess cp \mhin mhout mherr ph -> do
    (hin, hout, herr) <- case (mhin, mhout, mherr) of
      (Just i, Just o, Just e) -> pure (i, o, e)
      _ -> fail ("runL4In: no pipes to " <> bin)
    hClose hin
    hSetBinaryMode hout True
    hSetBinaryMode herr True
    (soutBytes, serrBytes) <- readOutputs hout herr
    code <- waitForProcess ph
    pure Output
      { outExit   = code
      , outStdout = T.unpack (TE.decodeUtf8Lenient soutBytes)
      , outStderr = T.unpack (TE.decodeUtf8Lenient serrBytes)
      }

-- | Read a child's stdout and stderr to their ends at the same time. Reading
-- them one after the other deadlocks as soon as the child fills the pipe that
-- isn't being read: it waits for room there, and we wait for it to close the
-- other one. How much a pipe holds differs by platform, so that can pass
-- everywhere but Windows.
readOutputs :: Handle -> Handle -> IO (BS.ByteString, BS.ByteString)
readOutputs hout herr = do
  errVar <- newEmptyMVar
  reader <- forkIO (BS.hGetContents herr >>= putMVar errVar)
  -- If this thread is interrupted, stop the reader too: it holds stderr's lock,
  -- so closing stderr afterwards ('withCreateProcess') would otherwise wait for
  -- an end that never comes when a child ignores SIGTERM or a grandchild holds
  -- the pipe open.
  outBytes <- BS.hGetContents hout `onException` killThread reader
  errBytes <- takeMVar errVar `onException` killThread reader
  pure (outBytes, errBytes)

-- | Run l4 with these variables set over the inherited environment.
runL4WithEnvExtra :: [(String, String)] -> FilePath -> [String] -> IO Output
runL4WithEnvExtra extra bin args = do
  parent <- getEnvironment
  runL4WithEnv (Just (extra <> filter ((`notElem` map fst extra) . fst) parent)) bin args

-- | Text with each CR LF made a LF. On Windows, @l4.exe@ writes a newline as
-- CR LF, so a test that reads whole lines reads them through this to read the
-- same lines there as on Linux and macOS.
unixNewlines :: String -> String
unixNewlines = \case
  '\r' : '\n' : rest -> '\n' : unixNewlines rest
  c : rest -> c : unixNewlines rest
  [] -> []

-- | A run's standard output and standard error through 'unixNewlines'.
unixOutput :: Output -> Output
unixOutput o = o { outStdout = unixNewlines o.outStdout, outStderr = unixNewlines o.outStderr }

-- | Read a file as UTF-8 regardless of the ambient locale, for the same reason
-- as 'runL4': a report is full of typographic quotes and dashes, which a
-- CP1252 Windows runner cannot decode through 'readFile'.
readUtf8 :: FilePath -> IO String
readUtf8 fp = T.unpack . TE.decodeUtf8Lenient <$> BS.readFile fp

----------------------------------------------------------------------------
-- Fixtures
----------------------------------------------------------------------------

fixtureDir :: FilePath
fixtureDir = "tests-cli/fixtures"

----------------------------------------------------------------------------
-- An SMT solver
----------------------------------------------------------------------------

-- | Run the body only when a solver can be found, as @l4 prove@ itself finds
-- one (@Z3_EXE@, then @z3@ on @PATH@).
-- Without one the test is reported PENDING, never passed; with
-- @Z3_CHECK_REQUIRED=1@, which the CI Haskell job sets, a missing solver fails
-- the test instead.
withZ3 :: IO () -> IO ()
withZ3 act = do
  configured <- lookupEnv "Z3_EXE"
  found <- case configured of
    Just p | not (null p) -> pure True
    _ -> maybe False (const True) <$> findExecutable "z3"
  required <- lookupEnv "Z3_CHECK_REQUIRED"
  if found
    then act
    else if required == Just "1"
      then expectationFailure "Z3_CHECK_REQUIRED=1, but no z3 was found (set Z3_EXE or put z3 on PATH)"
      else pendingWith "skipped: z3 not found (set Z3_EXE or put z3 on PATH); no verdict was measured"
