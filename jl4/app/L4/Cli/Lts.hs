-- | @l4 lts FILE [--steps] [--json] [--contract NAME]... [--all] [--ahead N] [--max-memory MB]@ — for every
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
import Options.Applicative
import System.Exit (ExitCode (..), exitWith)
import System.IO (stderr, stdout)
import Text.Read (readMaybe)

import L4.EvaluateLazy (EvalConfig (..))
import L4.Limits (Limits)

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
  , ltsLimits    :: Limits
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
  <*> limitsOption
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
  evalConfig <- (\c -> c { limits = opts.ltsLimits }) <$> makeEvalConfig opts.ltsFixedNow
  ltsWith opts evalConfig

ltsWith :: LtsOptions -> EvalConfig -> IO ()
ltsWith opts evalConfig = loadForAnalysis evalConfig opts.ltsFile (load evalConfig) >>= \case
  Left errs -> do
    putDiagnostics errs
    stop (Text.pack opts.ltsFile <> " could not be checked, as it cannot be read as L4, so nothing was listed")
  Right (errs, loaded) -> listObligations cfg evalConfig loaded >>= \case
    Left why -> stop ("--contract: " <> why)
    Right report -> do
      noteLeftOut "l4 lts" opts.ltsFile errs report.leftOut
      if opts.ltsJson
        then BL.putStrLn (AesonPretty.encodePretty' jsonConfig (obligationsJson report))
        -- written as @l4 run@ writes its results, so that each newline is a
        -- CR LF on Windows
        else hPutLines stdout (Text.lines (obligationsText report))
      exitWith (if null report.leftOut then ExitSuccess else ExitFailure 1)
 where
  cfg = ObligationsConfig
    { showSteps = opts.ltsSteps, contracts = opts.ltsContracts, everyContract = opts.ltsAll, ahead = opts.ltsAhead, surface = cliSurface }
  stop why = do
    Text.hPutStrLn stderr ("l4 lts: " <> why)
    exitWith (ExitFailure 1)

jsonConfig :: AesonPretty.Config
jsonConfig = AesonPretty.defConfig {AesonPretty.confIndent = AesonPretty.Spaces 2, AesonPretty.confCompare = compare}
