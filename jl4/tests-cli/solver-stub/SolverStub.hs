-- | A stand-in for an SMT solver, for the tests of @l4 prove@ (see
-- 'CliTest.Prove.withStubSolvers'). It is not shipped.
--
-- The tests copy it into @DIR/bin@ under the name of the solver it stands in
-- for, @z3@ or @cvc5@ (with @.exe@ on Windows), and write its answer to
-- @DIR/NAME.reply@. Asked for @--version@, it says @stub-NAME version 0@ and
-- adds a line to @DIR/NAME.version@. Asked anything else, it keeps the script
-- it read on standard input in @DIR/NAME.in@, adds it to @DIR/NAME.all@, keeps
-- its arguments in @DIR/NAME.args@, and then answers as @DIR/NAME.reply@ says.
--
-- It is a program, not a shell script, so that the same tests run on Windows.
module Main (main) where

import Control.Concurrent (threadDelay)
import Data.List (find, isInfixOf)
import System.Environment (getArgs, getExecutablePath)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath (takeBaseName, takeDirectory, (</>))
import System.IO

import CliTest.StubReply (StubReply (..))

main :: IO ()
main = do
  exe <- getExecutablePath
  let name = takeBaseName exe
      record ext = takeDirectory (takeDirectory exe) </> (name <> ext)
  mapM_ (`hSetEncoding` utf8) [stdin, stdout, stderr]
  -- the script is kept as it was sent, CR LF and all
  hSetNewlineMode stdin noNewlineTranslation
  args <- getArgs
  case args of
    "--version" : _ -> do
      writeRecord AppendMode (record ".version") "started\n"
      putStrLn ("stub-" <> name <> " version 0")
    _ -> do
      writeRecord WriteMode (record ".args") (unwords args <> "\n")
      script <- getContents'
      writeRecord WriteMode (record ".in") script
      writeRecord AppendMode (record ".all") script
      reply <- withFile (record ".reply") ReadMode \h -> hSetEncoding h utf8 >> hGetContents' h
      answer script (read reply)

-- | Write a record as UTF-8 with LF line endings, on every platform.
writeRecord :: IOMode -> FilePath -> String -> IO ()
writeRecord mode path text = withFile path mode \h -> do
  hSetEncoding h utf8
  hSetNewlineMode h noNewlineTranslation
  hPutStr h text

answer :: String -> StubReply -> IO ()
answer script = \case
  Says out code -> putStrLn out >> exitWithStatus code
  SaysOnStderr err code -> hPutStrLn stderr err >> exitWithStatus code
  SaysBoth out err code -> putStrLn out >> hPutStrLn stderr err >> exitWithStatus code
  Hangs -> threadDelay (60 * 1000000)
  ByPosition cases fallback ->
    answer script (maybe fallback snd (find ((`isInfixOf` script) . fst) cases))

exitWithStatus :: Int -> IO ()
exitWithStatus = \case
  0 -> exitWith ExitSuccess
  n -> exitWith (ExitFailure n)
