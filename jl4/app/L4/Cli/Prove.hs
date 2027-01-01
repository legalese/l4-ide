-- | @l4 prove FILE@: decide, with an SMT solver, the @#ASSERT@s the evaluator
-- cannot, and with @--all@ whether every rule answers for every input.
--
-- What it asks, what each verdict means and how the solver and the evaluator
-- check one another is "LSP.L4.Analysis.Prove", which the language server's
-- @l4/prove@ request runs too; this module is the command around it.
-- @--solver@ chooses the solvers and their order. The report is the one the
-- other analysis commands share, as text or, with @--json@, as JSON.
module L4.Cli.Prove
  ( ProveOptions (..)
  , proveOptionsParser
  , proveCmd
  , proveBound
  ) where

import Base
import qualified Base.Text as Text
import Control.Exception (IOException, try)
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy.Char8 as BSL8
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Options.Applicative hiding (style)
import System.Directory (createDirectoryIfMissing)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath (takeBaseName, (</>))

import L4.EvaluateLazy (EvalConfig (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Prove.Lower (Obligation, Search (..), obBounded)

import LSP.L4.Analysis.Load (Loaded (..), load)
import LSP.L4.Analysis.Prove
import LSP.L4.Analysis.Solver (SolverKind, kindName, readSolverKind, twiceNamed)

import L4.Cli.Common
import L4.Cli.Style

----------------------------------------------------------------------------
-- The honest bound
----------------------------------------------------------------------------

-- | What a run does and does not establish; the @--help@ footer.
proveBound :: String
proveBound =
  unlines
    [ "WHAT A VERDICT MEANS"
    , ""
    , "  Every #ASSERT that reads an ASSUME goes to the solver: it says something"
    , "  about every value of the ASSUME, and the evaluator, which has no value,"
    , "  cannot be relied on to say what. Every other #ASSERT is listed with the"
    , "  evaluator's own answer (holds, fails, error, refused) and is not proved"
    , "  again."
    , ""
    , "  proved   no value of what it reads makes it FALSE or makes it RAISE"
    , "           (a division by zero, say). The evaluator then"
    , "           spot-checks the proof at up to 64 points."
    , "           A note is added where the proof says nothing about the rules:"
    , "           the condition before IMPLIES, or after IF where it ends ELSE TRUE,"
    , "           is never TRUE, or the #ASSERT holds whatever the rules it calls"
    , "           answer; or it holds only as the rules count a day that a month does"
    , "           not have, such as 31 February."
    , "  refuted  it fails at the values shown: the evaluator agrees, or found"
    , "           them itself among the ones it tries first."
    , "  partial  proved within the limits the row names (a rule calls itself more"
    , "           often than --depth, or it REFUSEs), with an input past them."
    , "           A rule that walks a list is first tried for every length: where"
    , "           the #ASSERT holds for the empty list, and for one more item"
    , "           whenever it holds without it, it is proved."
    , "  unknown  neither, with every reason and what to change: something no"
    , "           solver can work out, a timeout, or running out of memory."
    , "  DEFECT   the solver and the evaluator disagree: a bug in l4 prove, not a"
    , "           fact about the rules. Please report it."
    , ""
    , "  A rule is written out where it is called: BOOLEAN, NUMBER (exact), DATE,"
    , "  TIME, DATETIME, STRING, MAYBE, LIST, records, enumerations, WHERE and"
    , "  LET, and rules that call themselves, --depth times. In an #ASSERT that"
    , "  reads an ASSUME, NOW, TODAY and CURRENTTIME are any time, or that of"
    , "  --fixed-now; any other #ASSERT is tested at the time of the run. A"
    , "  DATETIME that is given is in the file's TIMEZONE, or in UTC if it sets"
    , "  none. A square root, joined text, FETCH, POST or an obligation may be"
    , "  anything, so an #ASSERT is still proved where it does not depend on one."
    , "  A field no rule reads is ignored, and named. Not attempted: the #ASSERTs"
    , "  of imported files, and #ASSERT REFUSED."
    , ""
    , "  A part of the file with an error, and what reads it, is left out and"
    , "  named; the rest is still decided."
    , ""
    , "SOLVERS"
    , ""
    , "  z3 (Z3_EXE, else the z3 shipped beside l4, else z3 on PATH) is asked"
    , "  first, with 2048 MB of memory. Z3_MEMORY_MB, if set, gives it another"
    , "  limit, in MB."
    , "  Where it gives no answer (a timeout, a crash, running out of memory,"
    , "  or its own unknown), cvc5 (CVC5_EXE, else cvc5 on PATH) is asked the"
    , "  same question, if it is installed. --solver chooses the solvers and"
    , "  their order; a solver it names must be found. Each solver, and each"
    , "  evaluator check, gets --timeout seconds."
    , ""
    , "LIMITS"
    , ""
    , "  Each evaluation is held to --max-steps, --max-open and --max-memory-mb."
    , "  One that goes past them is no answer: the question is unknown, and the"
    , "  others are still decided. --eval-timeout and --max-eval-memory-mb stop"
    , "  the whole run where the evaluator is deciding an #ASSERT. Where it is"
    , "  trying a value, to check a proof or to find a counterexample, they end"
    , "  that evaluation and no other, and a proof it could not finish checking"
    , "  is unknown."
    , ""
    , "EXIT STATUS"
    , ""
    , "  0  nothing refuted, unknown or in defect: every question proved,"
    , "     and every #ASSERT the evaluator decided came out TRUE or was a"
    , "     REFUSE, the rule's own answer, on which l4 run also exits 0"
    , "  1  the file, an option or a solver could not be used, or part of the"
    , "     file has an error (the rest is still reported), or the evaluator,"
    , "     deciding an #ASSERT, went past --eval-timeout or --max-eval-memory-mb"
    , "     (the run stops there)"
    , "  2  something refuted, or an #ASSERT the evaluator found FALSE or that"
    , "     raised"
    , "  3  something unknown or partial, and none of the above"
    , "  4  a DEFECT"
    ]

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data ProveOptions = ProveOptions
  { proveFile     :: FilePath
  , proveTimeout  :: Int
  , proveDepth    :: Int
  , proveAll      :: Bool
  , proveEmitSmt  :: Maybe FilePath
  , proveSolvers  :: [SolverKind]
    -- ^ as given to @--solver@, in order; empty for the default
  , proveSolverFirst :: Bool
  , proveJson     :: Bool
  , proveColor    :: ColorMode
  , proveFixedNow :: FixedNowOpt
  , proveLimits   :: EvalLimits
  , proveMemory   :: Maybe Int
    -- ^ the most memory one evaluation may keep, in megabytes; 'Nothing' for no limit
  }

proveOptionsParser :: Parser ProveOptions
proveOptionsParser = ProveOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file")
  <*> option (eitherReader readTimeout)
        ( long "timeout"
       <> metavar "SECONDS"
       <> value 10
       <> showDefault
       <> help "Give each solver, and each evaluator check, this many seconds per question (1 to 86400)"
        )
  <*> depthOption
  <*> switch (long "all" <> help "Ask about every rule that has an input too, with or without an #ASSERT: does it answer for every input, and does it REFUSE anywhere, and can it be both TRUE and FALSE? (Slower: up to four questions for each rule)")
  <*> optional
        ( strOption
            ( long "emit-smt"
           <> metavar "DIR"
           <> help "Write each question's SMT-LIB2 script to DIR and stop, without running a solver; beside the script of an implication, one ending -premises.smt2 asks whether its condition can ever be TRUE"
            )
        )
  <*> many
        ( option (eitherReader readSolverKind)
            ( long "solver"
           <> metavar "NAME"
           <> help "Ask this solver, z3 or cvc5; give two to ask the second only where the first has no answer (default: z3, then cvc5 if installed)"
            )
        )
  <*> switch (long "solver-first" <> internal <> help "For testing l4 prove: ask the solver before any value is tried")
  <*> switch (long "json" <> help "Emit a JSON report instead of text")
  <*> colorOption
  <*> fixedNowParser
  <*> evalLimitsParser
  <*> memoryLimitParser "Stop any one evaluation that uses more than MB megabytes of memory: an #ASSERT stopped so is unknown, and the others are answered; none removes the limit"
 where
  readTimeout s = case reads s of
    [(n, "")] | n > 0 && n <= 86400 -> Right n
    _ -> Left ("--timeout must be a whole number of seconds between 1 and 86400, not " <> s)


----------------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------------

proveCmd :: ProveOptions -> IO ()
proveCmd opts = do
  for_ (twiceNamed opts.proveSolvers) \k -> failWith ("--solver " <> kindName k <> " is given twice")
  -- safe mode: FETCH and POST make no request, here or in the file's own
  -- directives, since an analysis must not act on the world
  limited <- withEvalLimits opts.proveLimits . (\c -> c { safeMode = True }) =<< makeEvalConfig opts.proveFixedNow
  let evalConfig = limited { directiveMegabytesInUse = opts.proveMemory }
  warnWithoutMemoryStatistics "l4 prove" opts.proveMemory
  guardRunStop "l4 prove" evalConfig (proveWith opts evalConfig)

-- | 'proveCmd' under the limits its flags set.
proveWith :: ProveOptions -> EvalConfig -> IO ()
proveWith opts evalConfig = do
  style <- if opts.proveJson then pure plainStyle else resolveStyle opts.proveColor
  source <- readSource opts.proveFile
  loadForAnalysis evalConfig opts.proveFile (load evalConfig) >>= \case
    Left errs -> do
      putDiagnostics errs
      failWith (Text.pack opts.proveFile <> " could not be checked, as it cannot be read as L4, so nothing was proved")
    Right (errs, loaded) -> do
      noteLeftOut "l4 prove" opts.proveFile errs loaded.leftOut
      let inp = ProveInputs { evalConfig = evalConfig, loaded = loaded, source = source }
          cfg = ProveConfig
            { timeout = opts.proveTimeout
            , depth = opts.proveDepth
            , everyRule = opts.proveAll
            , solvers = opts.proveSolvers
            , solverFirst = opts.proveSolverFirst
              -- the evaluator's own limit, which says what it was working out,
              -- is the one that should stop a runaway
            , memoryCap = maybe (maxBound `div` 2) (\ mb -> (fromIntegral mb + 256) * 1024 * 1024) opts.proveMemory
            , surface = cliSurface
            }
      case opts.proveEmitSmt of
        Just dir -> do
          let lowered = lowerQuestions cfg inp
          emitScripts opts dir (obligationsOf lowered) (conditionScripts cfg inp lowered)
          exitWith (if null loaded.leftOut then ExitSuccess else ExitFailure 1)
        Nothing -> proveModule cfg inp >>= \case
          Left why -> failWith why
          Right report -> do
            let file = Text.pack opts.proveFile
            if opts.proveJson
              then BSL8.putStrLn (Aeson.encode (proveJson file report))
              else Text.putStr (proveText style file report)
            exitWith (proveStatus report)

-- | Stop with exit 1 and a message on standard error.
failWith :: Text -> IO a
failWith why = do
  Text.hPutStrLn stderr ("l4 prove: " <> why)
  exitWith (ExitFailure 1)

-- | @--emit-smt@: write each obligation's script, and beside it, where the
-- assertion has a condition, the script that asks whether it can ever be TRUE
-- (ending @-premises.smt2@), and stop.
emitScripts :: ProveOptions -> FilePath -> [(Maybe SrcRange, Text, Obligation)] -> [(Maybe SrcRange, Text)] -> IO ()
emitScripts opts dir obligations conditions = do
  let cannotWrite (e :: IOException) =
        failWith ("cannot write the scripts to " <> Text.pack dir <> ": " <> oneLine (Text.pack (show e)))
  either cannotWrite pure =<< try (createDirectoryIfMissing True dir)
  -- Named by line AND column, since `;` puts two #ASSERTs on one line. A
  -- name this run has already written is a hard failure: a script silently
  -- overwritten is a question a solver never sees.
  -- An obligation with limits is two questions, the one within them first.
  -- With --all, a rule's questions share its place and are numbered.
  let count seen (r, _, _) = let n = Map.findWithDefault (1 :: Int) r seen in (Map.insert r (n + 1) seen, n)
      nth = snd (List.mapAccumL count Map.empty obligations)
      named r suffix = dir </> (takeBaseName opts.proveFile <> "-" <> posOf r <> suffix <> ".smt2")
      targets =
        [ (named r ((if n > 1 then "-" <> show n else "") <> suffix), scriptText ob search r what)
        | ((r, what, ob), n) <- zip obligations nth
        , (search, suffix) <- if obBounded ob then [(Within, "-within"), (Anywhere, "")] else [(Anywhere, "")] ]
        <> [ (named r "-premises", script) | (r, script) <- conditions ]
      clashes = [ f | (f, n) <- Map.toList (Map.fromListWith (+) [ (f, 1 :: Int) | (f, _) <- targets ]), n > 1 ]
  unless (null clashes) $
    failWith ("two questions would be written to the same file, so neither was written: "
              <> Text.intercalate ", " (map Text.pack clashes))
  for_ targets \(f, script) -> do
    either cannotWrite pure =<< try (Text.writeFile f script)
    Text.putStrLn ("wrote " <> Text.pack f)
  Text.putStrLn (countOf (length targets) "script" <> " written; no solver was run")
 where
  posOf = maybe "0-0" (\rg -> show rg.start.line <> "-" <> show rg.start.column)
