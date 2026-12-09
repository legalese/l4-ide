-- | @l4 coverage FILE@ — the buckets of every decision of a file, with a
-- witness for each one the evaluator can realise and a proof for each one
-- nothing can.
--
-- A __cover point__ is a condition a decision branches on, and a __bucket__ is
-- one combination of truth values of all its cover points. The cover points
-- are the /leaves/ of the decision's rungs (an UNLESS chain, a BRANCH or IF,
-- or the body of a BOOLEAN decision): the conditions that are not themselves
-- made of @AND@, @OR@ or @NOT@, as "L4.Analysis.Skeleton" reads them, so
-- @a OR b@ is two cover points and a condition used twice is one. Each bucket
-- ends up in exactly one of three states:
--
-- * witnessed: some input realises it, found among a fixed set of candidates
--   and confirmed by the evaluator, which also gives the decision's answer
--   there;
-- * impossible: no input realises it, which the solver proved;
-- * undecided: neither, with the reason.
--
-- The evaluator decides which bucket a candidate realises and what the
-- decision answers at a witness. The solver only proves a bucket impossible,
-- and finds a witness when no candidate realises one (which the evaluator then
-- replays). Candidates come from a fixed set ('sampleValues'), so the
-- witnesses do not depend on which solver is installed.
--
-- __Leaf level, and when it is not used.__ The cross over leaves is used
-- unless there are more than 'atomLimit' leaves, or a leaf raises at an input
-- where its rung is decided without reaching it (@x /= 0 AND 10 / x > 2@ at
-- @x = 0@), so that input would land in no leaf bucket. Then the decision is
-- covered at rung level, the conditions as written, with the reason.
--
-- Carved from @unstable@. Here the leaves come from "L4.Analysis.Skeleton"
-- rather than the ladder diagram, a rule that performs I/O is not covered,
-- every evaluation runs in safe mode (FETCH and POST make no request) within
-- @--timeout@ and 'evalAllocationLimit', and the report is a table per
-- decision.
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

import qualified LSP.Core.Shake as Shake
import LSP.L4.Rules (TypeCheckResult (..))
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.EvaluateLazy (EvalConfig (..))

import LSP.L4.Analysis.Coverage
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
    , "  The cover points of a decision are the separate yes-or-no conditions in"
    , "  what it branches on (an UNLESS chain, a BRANCH or IF, or the body of a"
    , "  BOOLEAN decision): `a OR b' is two, a condition used twice is one. A"
    , "  bucket is one combination of their truth values: n points, 2^n buckets."
    , "  Past 12 points the decision is covered by its conditions as written."
    , ""
    , "  witnessed   an input realises the bucket, and the evaluator agrees; the"
    , "              decision's answer there is shown. Inputs come from a fixed"
    , "              set (each number the rule mentions, one either side of it,"
    , "              zero, both truth values, every constructor), at most 8 per"
    , "              bucket."
    , "  impossible  the solver proved no input realises it (its claim alone)"
    , "  UNDECIDED   neither, with the reason; never counted as covered"
    , ""
    , "  An input no condition reads is tried at one value only, so where the"
    , "  answer could vary with it the report names it. A call to another rule"
    , "  is one cover point. A decision is listed as not covered, with the"
    , "  reason, when it reads an ASSUME, performs I/O (FETCH, POST), branches"
    , "  under a WHERE or LET (unless it returns BOOLEAN), reads what the"
    , "  solver cannot model (STRING, DATE, LIST, MAYBE, ...), or has a"
    , "  condition that raises at an input an earlier one decides (a guard)."
    , ""
    , "  Every evaluation runs with FETCH and POST disabled, within --timeout"
    , "  seconds (as each solver call does) and 1 GiB of allocation. Where the"
    , "  decision raises an error, gives a REFUSE, or runs past either, at a"
    , "  witness, that is shown as its answer there."
    , ""
    , "EXIT STATUS"
    , ""
    , "  0  every decision covered at leaf level, every bucket decided"
    , "  1  the file does not type-check, --decision names no decision,"
    , "     Z3_EXE names no file, or Z3_MEMORY_MB is no number of MB"
    , "  2  some bucket undecided"
    , "  3  none undecided, but some decision covered only by its conditions as"
    , "     written, or not at all, or nothing to cover"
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
  , covColor     :: ColorMode
  , covFixedNow  :: FixedNowOpt
  }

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
       <> help "Give each solver call, and each evaluation, this many seconds (1 to 86400)"
        )
  <*> colorOption
  <*> fixedNowParser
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
  evalConfig <- (\c -> c { safeMode = True }) <$> makeEvalConfig opts.covFixedNow
  style <- if opts.covJson then pure plainStyle else resolveStyle opts.covColor
  (errs, diags, res) <- runOneshotWithDiagnostics evalConfig opts.covFile \nfp -> do
    _ <- Shake.addVirtualFileFromFS nfp
    loadCoverageInputs (normalizedFilePathToUri nfp)
  case res of
    (Just tc, importEnv) | tc.success && not (hasBlockingError diags) -> do
      let cfg = CoverageConfig
            { decisions = opts.covDecisions
            , showAll = opts.covAll
            , timeout = opts.covTimeout
            , surface = cliSurface
            }
          unknown = unknownCoverDecisions cfg tc
      unless (null unknown) $ do
        Text.hPutStrLn stderr ("l4 coverage: no decision named " <> Text.intercalate ", " unknown <> " in " <> Text.pack opts.covFile)
        exitWith (ExitFailure 1)
      msolver <- lookForZ3 >>= \case
        Left why -> do
          Text.hPutStrLn stderr ("l4 coverage: " <> why)
          exitWith (ExitFailure 1)
        Right found -> pure found
      source <- readSource opts.covFile
      report <- coverModule cfg CoverageInputs
        { evalConfig = evalConfig
        , checked = tc
        , importEnv = importEnv
        , solver = msolver
        , source = source
        }
      let file = Text.pack opts.covFile
      if opts.covJson
        then BSL8.putStrLn (Aeson.encode (coverageJson file report))
        else Text.putStr (coverageText style file report)
      exitWith (coverageStatus report)
    _ -> do
      putDiagnostics errs
      Text.hPutStrLn stderr ("l4 coverage: " <> Text.pack opts.covFile <> " could not be checked, so nothing was covered")
      exitWith (ExitFailure 1)
