-- | @l4 lts FILE [--steps] [--json] [--contract NAME]... [--all] [--ahead N] [--max-obligations N] [--max-memory MB]
-- [--max-open N|none] [--max-steps N|none] [--eval-timeout S] [--max-eval-memory-mb MB] [--max-memory-mb MB|none]@ — for every
-- @#TRACE@ in the file, what the contract owes after the trace's events,
-- what would discharge it, what would breach it, and the next deadline.
-- A plain list, for a reader who does not program.
--
-- The verb is named for the view it is the first rendering of — the LTS
-- (labelled transition system) of a contract, whose states are the positions
-- a @#TRACE@ can reach and whose transitions are the events — so that a
-- picture, if one is built, lands on the same verb as a format flag rather
-- than as a second command a reader has to know to look for.
--
-- Every answer is the evaluator's: the list is "L4.Lts.List" over
-- "L4.Lts.WhatIf"'s replay, chosen by "LSP.L4.Analysis.Obligations", which the
-- language server's @l4/obligations@ request runs too.
-- Exits 1 on a file that cannot be read, or that has an error (what does not
-- read it is still listed), or an unknown @--contract@, and 0 otherwise, with a
-- note when there is nothing to list.
module L4.Cli.Lts
  ( LtsOptions (..)
  , ltsOptionsParser
  , ltsCmd
  ) where

import qualified Base.Text as Text
import qualified Data.Aeson.Encode.Pretty as AesonPretty
import qualified Data.ByteString.Lazy.Char8 as BL
import Data.Maybe (isJust)
import Options.Applicative
import System.Exit (ExitCode (..), exitWith)
import System.IO (stderr, stdout)
import Text.Read (readMaybe)

import L4.EvaluateLazy (EvalConfig (..), maximumObligations, skipLedgerDisplay)

import LSP.L4.Analysis.Load (load)
import LSP.L4.Analysis.Obligations
import LSP.L4.Analysis.Report (cliSurface)

import L4.Cli.Common

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data LtsOptions = LtsOptions
  { ltsFile      :: FilePath
  , ltsSteps     :: Bool
  , ltsJson      :: Bool
  , ltsContracts :: [Text.Text]
  , ltsAll       :: Bool
  , ltsAhead     :: Int
  , ltsMost      :: Maybe Int
    -- ^ @--max-obligations@, 'Nothing' where not given
  , ltsLimits    :: EvalLimits
  , ltsMaxMemory :: Int
    -- ^ @--max-memory@
  , ltsMemory    :: Maybe Int
    -- ^ @--max-memory-mb@: the most an evaluation may keep, 'Nothing' for no limit (legalese/l4-ide#1433)
  , ltsFixedNow  :: FixedNowOpt
  }

ltsOptionsParser :: Parser LtsOptions
ltsOptionsParser = LtsOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file")
  <*> switch (long "steps" <> help "Also print the step log: what the contract did with each event, in order")
  <*> switch (long "json" <> help "Print the same answers as JSON, one object per trace")
  <*> many (strOption
        ( long "contract"
        <> metavar "NAME"
        <> help "List this rule, at the top level or under a § heading, at its outset (as `#TRACE NAME AT 0 WITH` with no events) instead of the file's own #TRACE directives; repeatable"
        ))
  <*> switch (long "all" <> help "List every contract as it stands before anything has happened too, with or without a #TRACE; one that takes inputs is given sample values (slower)")
  <*> option readAhead
        ( long "ahead"
        <> metavar "N"
        <> value defaults.ahead
        <> showDefault
        <> help "For a contract in progress, look at up to N situations it can still come to, for a way it ends fulfilled and for steps after which it can only end in breach; 0 does not look (more is slower)"
        )
  <*> obligationsOption "--max-open or --max-memory"
  <*> evalLimitsParserObligations ". These steps are units of work, not the entries of the step log that --steps prints"
  <*> maxMemoryOption
  <*> memoryLimitParser "Stop any one evaluation that keeps more than MB megabytes of memory, as one that works out an input that never ends does: what it was working out is listed as not tried, with the evaluator's reason, and the rest is listed; none removes the limit"
  <*> fixedNowParser
 where
  defaults = defaultObligationsConfig cliSurface
  readAhead = eitherReader \s -> case readMaybe s of
    Just n | n >= 0 -> Right n
    _ -> Left ("--ahead must be a whole number that is 0 or more, not " <> s)

----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

ltsCmd :: LtsOptions -> IO ()
ltsCmd opts = do
  limited <- withEvalLimits opts.ltsLimits =<< makeEvalConfig opts.ltsFixedNow
  warnWithoutMemoryStatistics "l4 lts" opts.ltsMemory
  let (most, openMost) = obligationBounds opts
      evalConfig = withMaxMemory opts.ltsMaxMemory (isJust opts.ltsMost || isJust opts.ltsLimits.limitOpen) limited
        { directiveMegabytesInUse = opts.ltsMemory
        , maxObligations = most
        , maxOpenObligations = openMost
        }
  guardRunStop "l4 lts" evalConfig (ltsWith opts evalConfig)

-- | The two limits on obligations in force, which are one number: main's, on what a
-- run leaves open, and the evaluator's, on what one evaluation holds (the second is
-- what stops a replay of a trace, legalese/l4-ide#1075). It is what
-- @--max-obligations@ says; failing that @--max-open@; failing that
-- 'maximumObligations', which @--max-memory@ raises or lowers ('withMaxMemory'). Where both are given, the lower holds, and @--max-open none@
-- with no @--max-obligations@ removes both.
obligationBounds :: LtsOptions -> (Int, Maybe Int)
obligationBounds opts = case (opts.ltsMost, opts.ltsLimits.limitOpen) of
  (Just m, Just (Just n)) -> both (min m n)
  (Just m, _) -> both m
  (Nothing, Just (Just n)) -> both n
  (Nothing, Just Nothing) -> (maxBound, Nothing)
  (Nothing, Nothing) -> both maximumObligations
 where
  both n = (n, Just n)

ltsWith :: LtsOptions -> EvalConfig -> IO ()
ltsWith opts evalConfig = loadForAnalysis silent opts.ltsFile (load silent) >>= \case
  Left errs -> do
    putDiagnostics errs
    stop (Text.pack opts.ltsFile <> " could not be checked, as it cannot be read as L4, so nothing was listed")
  Right (_, loaded) | Just why <- obligationsRefusal loaded -> do
    Text.hPutStrLn stderr why
    exitWith (ExitFailure 1)
  Right (errs, loaded) -> listObligations cfg evalConfig loaded >>= \case
    Left why -> stop ("--contract: " <> why)
    Right report -> do
      noteLeftOut "l4 lts" opts.ltsFile errs report.leftOut
      if opts.ltsJson
        then do
          -- the JSON holds only what was listed; the text names the rest itself
          mapM_ (Text.hPutStrLn stderr . ("l4 lts: " <>)) (unlistedNotes report)
          BL.putStrLn (AesonPretty.encodePretty' jsonConfig (obligationsJson report))
        -- written as @l4 run@ writes its results, so that each newline is a
        -- CR LF on Windows
        else hPutLines stdout (Text.lines (obligationsText report))
      exitWith (if null report.leftOut then ExitSuccess else ExitFailure 1)
 where
  -- what a run records is not printed, so it is not worked out to be shown
  silent = skipLedgerDisplay evalConfig
  cfg = ObligationsConfig
    { showSteps = opts.ltsSteps, contracts = opts.ltsContracts, everyContract = opts.ltsAll, ahead = opts.ltsAhead, surface = cliSurface }
  stop why = do
    Text.hPutStrLn stderr ("l4 lts: " <> why)
    exitWith (ExitFailure 1)

jsonConfig :: AesonPretty.Config
jsonConfig = AesonPretty.defConfig {AesonPretty.confIndent = AesonPretty.Spaces 2, AesonPretty.confCompare = compare}
