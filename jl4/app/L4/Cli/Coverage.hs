-- | @l4 coverage FILE@ — the buckets of every decision of a file, with a
-- witness for each one the evaluator can realise and a proof for each one
-- nothing can.
--
-- The analysis is "LSP.L4.Analysis.Coverage", which the language server's
-- @l4/coverage@ request runs too; this module is the command around it.
module L4.Cli.Coverage
  ( CoverageOptions (..)
  , coverageOptionsParser
  , coverageCmd
  , coverageBound
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Options.Applicative hiding (style)
import System.Exit (ExitCode (..), exitWith)

import L4.EvaluateLazy (EvalConfig (..))

import LSP.L4.Analysis.Coverage
import LSP.L4.Analysis.Load (Loaded (..), load)
import LSP.L4.Analysis.Solver (lookForZ3)

import L4.Cli.Common
import L4.Cli.Style

----------------------------------------------------------------------------
-- The honest bound
----------------------------------------------------------------------------

-- | What a run does and does not establish; the @--help@ footer.
coverageBound :: String
coverageBound =
  unlines
    [ "WHAT IT REPORTS"
    , ""
    , "  The cover points of a decision are the separate yes-or-no conditions it"
    , "  branches on, in its answers and its WHERE and LET definitions too: `a OR"
    , "  b' is two, a condition used twice is one, and each WHEN of a CONSIDER is"
    , "  one. A bucket is one combination of what they are: T, F, or - for one"
    , "  that has no value there, as it raises, REFUSEs, or is about something"
    , "  that is not there. Past 12 points those in the answers are left out and"
    , "  named, and if there are still too many, the conditions are taken as"
    , "  they are written. Those in a local definition or a function that has"
    , "  inputs of its own are always left out and named."
    , ""
    , "  witnessed   an input realises the bucket, and the evaluator agrees; the"
    , "              decision's answer there is shown. Inputs come from a fixed"
    , "              set (each number the rule mentions, one either side of it,"
    , "              zero, both truth values, every constructor), at most 8 per"
    , "              bucket."
    , "  impossible  the solver proved no input realises it (its claim alone)"
    , "  UNDECIDED   neither, with the reason; never counted as covered"
    , ""
    , "  Where a condition changes with a number, a date or a time, its edge is"
    , "  shown: the two values next to each other between which it changes. Where"
    , "  it depends on how the rules count a day that a month does not have, such"
    , "  as 31 February, an input at which it does is shown."
    , ""
    , "  NOW, TODAY and CURRENTTIME are inputs like the others, unless --fixed-now"
    , "  gives the time."
    , ""
    , "  An input no condition reads is tried at the same values as any input of"
    , "  the same kind, so the answers can vary with it, and the report names it."
    , "  A call to another rule is one cover point. A rule that calls itself is"
    , "  written out --depth times for the solver, and the report says where more"
    , "  of them may add a bucket with -. A decision is listed as not covered,"
    , "  with every reason, when it reads an ASSUME, performs I/O (FETCH, POST),"
    , "  or has an input with no type."
    , ""
    , "  A part of the file with an error, and what reads it, is left out and"
    , "  named; the rest is still covered."
    , ""
    , "  Every evaluation runs with FETCH and POST disabled, within --timeout"
    , "  seconds (as each solver call does), 1 GiB of allocation and --max-steps"
    , "  steps. Where the"
    , "  decision raises an error, gives a REFUSE, or runs past either, at a"
    , "  witness, that is shown as its answer there."
    , ""
    , "EXIT STATUS"
    , ""
    , "  0  every decision covered by all its conditions, every bucket decided"
    , "  1  the file cannot be read, or part of it has an error (the rest is"
    , "     still reported), --decision names no decision, Z3_EXE names no file,"
    , "     Z3_MEMORY_MB is no number of MB, or --eval-timeout or"
    , "     --max-eval-memory-mb stopped the run"
    , "  2  some bucket undecided, or perhaps missing, or a decision whose"
    , "     conditions an evaluator limit (--max-steps, --max-open) stopped"
    , "  3  none undecided, but some decision covered without some of its"
    , "     conditions, or not at all, or nothing to cover"
    ]

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data CoverageOptions = CoverageOptions
  { covFile      :: FilePath
  , covDecisions :: [Text]
  , covAll       :: Bool
  , covJson      :: Bool
  , covTimeout   :: Int
  , covDepth     :: Int
  , covColor     :: ColorMode
  , covFixedNow  :: FixedNowOpt
  , covLimits    :: EvalLimits
  }

-- | The steps one evaluation may take where @--max-steps@ does not say.
coverageStepBound :: Int
coverageStepBound = 100000

coverageOptionsParser :: Parser CoverageOptions
coverageOptionsParser = CoverageOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file")
  <*> many (fmap Text.pack (strOption
        ( long "decision"
       <> metavar "NAME"
       <> help "Cover only this decision (repeatable; default: every DECIDE that branches on a condition)"
        )))
  <*> switch
        ( long "all"
       <> help "List every witness of every bucket, and every impossible bucket"
        )
  <*> switch (long "json" <> help "Emit a JSON report instead of text")
  <*> option (eitherReader readTimeout)
        ( long "timeout"
       <> metavar "SECONDS"
       <> value 10
       <> showDefault
       <> help "Give each question to the solver, and each evaluation, at most this many seconds (1 to 86400)"
        )
  <*> depthOption
  <*> colorOption
  <*> fixedNowParser
  <*> evalLimitsParserStepsDefault coverageStepBound
        ". Here an evaluation of the conditions that goes over leaves its decision not covered, and a witness whose answer goes over has no answer"
 where
  readTimeout s = case reads s of
    [(n, "")] | n > 0 && n <= 86400 -> Right n
    _ -> Left ("--timeout must be a whole number of seconds between 1 and 86400, not " <> s)


----------------------------------------------------------------------------
-- The command
----------------------------------------------------------------------------

coverageCmd :: CoverageOptions -> IO ()
coverageCmd opts = do
  -- safe mode: FETCH and POST make no request (a decision that reaches one
  -- is not covered, but the file's own directives are evaluated too)
  let limits = opts.covLimits { limitSteps = Just (fromMaybe (Just coverageStepBound) opts.covLimits.limitSteps) }
  evalConfig <- withEvalLimits limits . (\c -> c { safeMode = True }) =<< makeEvalConfig opts.covFixedNow
  guardRunStop "l4 coverage" evalConfig (coverageWith opts evalConfig)

-- | 'coverageCmd' under the limits its flags set.
coverageWith :: CoverageOptions -> EvalConfig -> IO ()
coverageWith opts evalConfig = do
  style <- if opts.covJson then pure plainStyle else resolveStyle opts.covColor
  let stop why = do
        Text.hPutStrLn stderr ("l4 coverage: " <> why)
        exitWith (ExitFailure 1)
      file = Text.pack opts.covFile
      cfg = CoverageConfig
        { decisions = opts.covDecisions
        , showAll = opts.covAll
        , timeout = opts.covTimeout
        , depth = opts.covDepth
          -- past the 1 GiB where --max-eval-memory-mb allows more
        , allocationLimit = maybe evalAllocationLimit
            (\ mb -> max evalAllocationLimit ((fromIntegral mb + 256) * 1024 * 1024)) opts.covLimits.limitMegabytes
        , surface = cliSurface
        }
  source <- readSource opts.covFile
  loadForAnalysis evalConfig opts.covFile (load evalConfig) >>= \case
    Left errs -> do
      putDiagnostics errs
      stop (file <> " could not be checked, as it cannot be read as L4, so nothing was covered")
    Right (errs, loaded) -> do
      noteLeftOut "l4 coverage" opts.covFile errs loaded.leftOut
      case unknownCoverDecisions cfg loaded of
        [] -> pure ()
        unknown -> stop ("no decision named " <> Text.intercalate ", " unknown <> " in " <> file)
      msolver <- lookForZ3 >>= either stop pure
      report <- coverModule cfg CoverageInputs
        { evalConfig = evalConfig, loaded = loaded, solver = msolver, source = source }
      if opts.covJson
        then BSL8.putStrLn (Aeson.encode (coverageJson file report))
        else Text.putStr (coverageText style file report)
      exitWith (coverageStatus report)
