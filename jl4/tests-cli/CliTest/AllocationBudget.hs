-- | Allocation budgets: how many bytes @l4@ allocates on four frozen inputs,
-- compared with the figures recorded in
-- @tests-cli\/fixtures\/alloc-budget\/budget.tsv@.
--
-- Bytes allocated, and not seconds, because they hardly depend on how busy the
-- machine is, so the guard does not flake on a shared CI runner and needs no
-- repeats. Other things do move them a little, well inside 'tolerance', so one
-- figure serves every platform. Measured on 2026-12-11 against figures recorded
-- on aarch64 macOS with GHC 9.10.3: other runs of the same binary differed by
-- under 0.02%; the x86_64 Linux build CI made with GHC 9.10.2 by at most 0.6%;
-- and a checkout whose path was about 140 characters longer by at most 1.4%.
--
-- How it can mislead, sorted by whether anyone would notice:
--
-- * Loud: allocation above the budget by more than 'tolerance' fails.
--
-- * Loud: allocation /below/ the budget by more than 'tolerance' fails too, and
--   asks for the new figure to be recorded. Otherwise a later change could give
--   the gain back without anyone seeing it.
--
-- * Silent: a cost that allocates nothing is not measured: time in system
--   calls, in the garbage collector, or in a loop over unboxed numbers. So a
--   change to the GC settings moves no figure here.
--
-- * Silent: a rise smaller than 'tolerance' passes, and several of them add up
--   until one change crosses the line and is blamed for all of them.
--
-- * Silent: nothing is checked on Windows, or in a release build; the examples
--   are pending there ('whyNotHere').
module CliTest.AllocationBudget (spec, fixtures) where

import Control.Monad (forM_, unless)
import Data.Char (isDigit)
import Data.List (intercalate, isPrefixOf, stripPrefix)
import Data.Maybe (listToMaybe)
import System.Directory (makeAbsolute)
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath (splitFileName, (</>))
import qualified System.Info as Info
import System.IO (readFile')
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec
import Text.Printf (printf)

import CliTest.Common

-- | How far a measurement may be from its budget, either way, as a fraction.
tolerance :: Double
tolerance = 0.05

-- | @update@ writes the measured figures into the budget file instead of
-- checking them. @skip@ leaves the examples pending, for a build whose
-- allocation says nothing about the shipped one (profiling, coverage, @-O0@).
modeVariable :: String
modeVariable = "L4_ALLOCATION_BUDGET"

data Case = Case
  { command :: String
  , input :: FilePath
    -- ^ relative to 'budgetDir'; also the key into the budget file
  , covers :: String
  , libraries :: [String]
    -- ^ the libraries the input loads. An edit to one of them moves the figure
    -- with no change to @l4@.
  }

-- | Each input has a folder of its own, because finding an @IMPORT@ lists the
-- importer's folder, so an unrelated file beside an input would move its figure.
cases :: [Case]
cases =
  [ Case "check" "stdlib/stdlib.l4" "loading prelude and daydate" ["prelude", "daydate", "date-compat"]
  , Case "check" "rules/rules.l4" "parsing and type checking ordinary rules" []
  , Case "check" "imports/root.l4" "resolving and checking twenty small modules" []
  , Case "run" "evaluate/evaluate.l4" "evaluating" []
  ]

budgetDir :: FilePath
budgetDir = "tests-cli" </> "fixtures" </> "alloc-budget"

budgetFile :: FilePath
budgetFile = budgetDir </> "budget.tsv"

fixtures :: [FilePath]
fixtures = budgetFile : [budgetDir </> c.input | c <- cases]

spec :: FilePath -> Spec
spec bin = describe "allocation budget" $
  forM_ cases \c ->
    it ("l4 " <> c.command <> " " <> c.input <> " (" <> c.covers <> ") allocates what its budget says") $ do
      mode <- lookupEnv modeVariable
      release <- lookupEnv "L4_BUILD_RELEASE"
      case (whyNotHere mode release, mode) of
        (Just why, _) -> pendingWith why
        (Nothing, Just "update") -> measure bin c >>= record c
        (Nothing, Just other) | not (null other) ->
          expectationFailure (modeVariable <> " is " <> show other <> "; it takes \"update\" or \"skip\"")
        _ -> measure bin c >>= compareWithBudget c

-- | Why the figures are not checked in this run, if they are not, given
-- 'modeVariable' and @L4_BUILD_RELEASE@.
whyNotHere :: Maybe String -> Maybe String -> Maybe String
whyNotHere mode release
  | mode == Just "skip" = Just (modeVariable <> "=skip")
  | Info.os == "mingw32" =
      Just "not measured on Windows, where a checkout can also change the inputs' line endings"
  -- A pull request has already checked the figures; a release is not the place
  -- to stop for them. Only the release workflow sets this variable.
  | maybe False (not . null) release = Just "a release build: pull requests check the allocation budget"
  | otherwise = Nothing

-- | Bytes allocated by one run, as the runtime system of @l4@ counts them.
measure :: FilePath -> Case -> IO Integer
measure bin c = withSystemTempDirectory "l4-alloc-budget" \tmp -> do
  libraries <- makeAbsolute (".." </> "jl4-core" </> "libraries")
  parent <- getEnvironment
  let statsFile = tmp </> "rts-stats.txt"
      -- This checkout's libraries whatever the caller has set, and no GHCRTS:
      -- a developer's runtime flags are not what is being measured.
      childEnv =
        ("JL4_LIBRARY_PATH", libraries)
          : filter ((`notElem` ["JL4_LIBRARY_PATH", "GHCRTS"]) . fst) parent
      -- Run from the input's own folder, so that the paths l4 handles are the
      -- same length in every checkout.
      (dir, file) = splitFileName (budgetDir </> c.input)
      args = [c.command, file, "+RTS", "-t" <> statsFile, "--machine-readable", "-RTS"]
  Output code out err <- runL4In (Just dir) (Just childEnv) bin args
  -- A run that fails early allocates less, which must not read as a speed-up.
  unless (code == ExitSuccess) $
    expectationFailure $
      "l4 " <> unwords args <> " failed with " <> show code
        <> "\n--- stdout ---\n" <> out <> "\n--- stderr ---\n" <> err
  stats <- readFile' statsFile
  case bytesAllocated stats of
    Just n -> pure n
    Nothing -> do
      expectationFailure ("no \"bytes allocated\" in the runtime statistics:\n" <> stats)
      fail "unreachable"

-- | The @bytes allocated@ entry of @+RTS -t --machine-readable@.
bytesAllocated :: String -> Maybe Integer
bytesAllocated stats =
  listToMaybe
    [ read digits
    | line <- lines stats
    , Just rest <- [stripPrefix "(\"bytes allocated\", \"" (dropWhile (`elem` (" [," :: String)) line)]
    , let digits = takeWhile isDigit rest
    , not (null digits)
    ]

compareWithBudget :: Case -> Integer -> IO ()
compareWithBudget c measured = do
  text <- readFile' budgetFile
  case listToMaybe [n | l <- lines text, Just n <- [budgetOn c l]] of
    Nothing ->
      expectationFailure ("no budget for " <> key c <> " in " <> budgetFile <> ".\n" <> howToRecord)
    Just budget -> do
      let change = fromIntegral (measured - budget) / fromIntegral budget :: Double
          summary =
            printf "%s: allocated %s bytes, budget %s, %+.2f%% (limit ±%.0f%%)"
              (key c) (show measured) (show budget) (100 * change) (100 * tolerance)
      putStrLn ("      " <> summary)
      let (amount, advice)
            | change > 0 = ("more", "If that is intended, record the new figure in the same commit.")
            | otherwise = ("less", "Record the new figure in the same commit, so that a later change cannot give the gain back unnoticed.")
          orALibrary
            | null c.libraries = ""
            | otherwise = ", or a library it loads (" <> intercalate ", " c.libraries <> ") has changed"
      unless (abs change <= tolerance) $
        expectationFailure $
          summary <> "\n"
            <> "l4 now does " <> amount <> " work on this input" <> orALibrary <> ". " <> advice <> "\n"
            <> howToRecord

-- | The budget on one line of the budget file, if the line is this case's.
budgetOn :: Case -> String -> Maybe Integer
budgetOn c line
  | "#" `isPrefixOf` line = Nothing
  | otherwise = case words line of
      [cmd, file, n]
        | cmd == c.command, file == c.input, all isDigit n -> Just (read n)
      _ -> Nothing

-- | Replace this case's line in the budget file, or add one.
record :: Case -> Integer -> IO ()
record c measured = do
  ls <- lines <$> readFile' budgetFile
  let row = intercalate "\t" [c.command, c.input, show measured]
      mine l = budgetOn c l /= Nothing
      new
        | any mine ls = [if mine l then row else l | l <- ls]
        | otherwise = ls <> [row]
  writeFile budgetFile (unlines new)
  putStrLn ("      " <> key c <> ": recorded " <> show measured <> " bytes")

key :: Case -> String
key c = c.command <> " " <> c.input

howToRecord :: String
howToRecord =
  "To record: " <> modeVariable
    <> "=update cabal test l4-cli-test --test-options='--match \"allocation budget\"'\n"
    <> "The figures are for cabal's default build (-O1); " <> modeVariable
    <> "=skip for a profiling, coverage or unoptimised build."
