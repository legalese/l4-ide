-- | @l4 prove FILE@: decide, with an SMT solver, the @#ASSERT@s the evaluator
-- cannot.
--
-- An @#ASSERT@ that reads an @ASSUME@ is a statement about every value of it,
-- so evaluation, which needs a value, cannot be relied on to decide it: @l4
-- run@ usually stops with "assertion could not be evaluated ... it is an
-- assumed term" (an @EvalException@ of kind 'Stuck'), and sometimes answers
-- TRUE or FALSE from the value it does not have.
-- This command lowers each such assertion to SMT-LIB2 ("L4.Prove.Lower"),
-- asks a solver whether its negation has a solution, and reports one of
-- three verdicts:
--
-- [@proved@] the negation is unsatisfiable: the assertion holds for every
--   value of what it reads, within the fragment.
-- [@refuted@] the solver found values at which it does not hold, and the
--   evaluator, run at those values, agrees.
-- [@unknown@] with its reason: out of fragment, a timeout, or the solver's own
--   @unknown@.
--
-- and, outside the three, @ENCODING DEFECT@: the solver and the evaluator
-- disagree. That is a bug in this command, and it is reported as one rather
-- than resolved in either oracle's favour: on @sat@, a model at which the
-- evaluator says the assertion holds, or is still stuck on an @ASSUME@ the
-- lowering did not give a value; on @unsat@, a sample point at which it does
-- not hold.
--
-- The solver is a subprocess reading SMT-LIB2 text, never a library:
-- @Z3_EXE@ if set, else the z3 shipped beside @l4@, else @z3@ on @PATH@. A
-- missing solver is a named failure, because the verdicts were the thing
-- asked for.
--
-- Where z3 gives no answer (a timeout, a crash, running out of memory, or its
-- own @unknown@), cvc5 is given the same script, if it is installed:
-- @CVC5_EXE@ if set, else @cvc5@ on @PATH@. A z3 that answers with output it
-- cannot read is an encoding defect, and cvc5 is not asked. cvc5's answers
-- are checked by the evaluator as z3's are; without it, the run is z3's
-- alone. @--solver@ chooses the solvers and their order.
--
-- Each evaluation, of a counterexample or at one of the up to 64 sample points
-- of a proof's check, is given @--timeout@ seconds: one that does not finish is
-- not an answer about the assertion. The evaluator runs in safe mode, so
-- @FETCH@ and @POST@ make no request.
--
-- The report is the one the other analysis commands share,
-- as text or, with @--json@, as JSON.
--
-- The analysis is "LSP.L4.Analysis.Prove", which the language server's
-- @l4/prove@ request runs too; this module is the command around it.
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
import qualified Data.Map.Strict as Map
import Options.Applicative hiding (style)
import System.Directory (createDirectoryIfMissing)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath (takeBaseName, (</>))

import qualified LSP.Core.Shake as Shake
import LSP.L4.Rules (TypeCheckResult (..))
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.EvaluateLazy (EvalConfig (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Prove.Lower (Obligation)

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
    , "           (a division by zero, say), within the fragment below. The"
    , "           evaluator then spot-checks the proof at up to 64 points."
    , "  refuted  the solver found values where it fails, and the evaluator,"
    , "           run at those values, agrees; they are shown."
    , "  unknown  out of the fragment, too large to send to a solver, a"
    , "           timeout, the solver out of memory, or its own unknown."
    , "  DEFECT   the solver and the evaluator disagree: a bug in l4 prove,"
    , "           or one of its documented limits, not a fact about the rules."
    , ""
    , "  The fragment: BOOLEAN, NUMBER (exact rationals), records and"
    , "  enumerations, IF / BRANCH / CONSIDER, arithmetic and comparisons,"
    , "  ROUND / FLOOR / CEILING, WHERE and LET, and calls to other DECIDEs,"
    , "  which are unfolded. STRING, DATE, LIST, MAYBE, recursion, lambdas,"
    , "  transcendental functions, I/O, REFUSE and regulative rules are refused"
    , "  by name. Not attempted: the #ASSERTs of imported files, #ASSERT"
    , "  REFUSED, and a division or CONSIDER that no #ASSERT reads."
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
    , "EXIT STATUS"
    , ""
    , "  0  nothing refuted, unknown or in defect: every obligation proved,"
    , "     and every #ASSERT the evaluator decided came out TRUE or was a"
    , "     REFUSE, the rule's own answer, on which l4 run also exits 0"
    , "  1  the file, an option or a solver could not be used"
    , "  2  an obligation refuted, or an #ASSERT the evaluator found FALSE or"
    , "     that raised"
    , "  3  an obligation unknown, and none of the above"
    , "  4  a DEFECT"
    ]

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data ProveOptions = ProveOptions
  { proveFile     :: FilePath
  , proveTimeout  :: Int
  , proveEmitSmt  :: Maybe FilePath
  , proveSolvers  :: [SolverKind]
    -- ^ as given to @--solver@, in order; empty for the default
  , proveJson     :: Bool
  , proveColor    :: ColorMode
  , proveFixedNow :: FixedNowOpt
  }

proveOptionsParser :: Parser ProveOptions
proveOptionsParser = ProveOptions
  <$> strArgument (metavar "FILE" <> help "Path to the .l4 file")
  <*> option (eitherReader readTimeout)
        ( long "timeout"
       <> metavar "SECONDS"
       <> value 10
       <> showDefault
       <> help "Give each solver, and each evaluator check, this many seconds per obligation (1 to 86400)"
        )
  <*> optional
        ( strOption
            ( long "emit-smt"
           <> metavar "DIR"
           <> help "Write each obligation's SMT-LIB2 script to DIR and stop, without running a solver"
            )
        )
  <*> many
        ( option (eitherReader readSolverKind)
            ( long "solver"
           <> metavar "NAME"
           <> help "Ask this solver, z3 or cvc5; give two to ask the second only where the first has no answer (default: z3, then cvc5 if installed)"
            )
        )
  <*> switch (long "json" <> help "Emit a JSON report instead of text")
  <*> colorOption
  <*> fixedNowParser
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
  evalConfig <- (\c -> c { safeMode = True }) <$> makeEvalConfig opts.proveFixedNow
  style <- if opts.proveJson then pure plainStyle else resolveStyle opts.proveColor
  (errs, diags, res) <- runOneshotWithDiagnostics evalConfig opts.proveFile \nfp -> do
    _ <- Shake.addVirtualFileFromFS nfp
    loadProveInputs (normalizedFilePathToUri nfp)
  -- The evaluator's own diagnostics say "could not be evaluated" for every
  -- obligation, which is the question this command answers, so they are shown
  -- only when the file could not be checked at all.
  case res of
    (Just tc, Just evals, importEnv) | tc.success && not (hasBlockingError diags) -> do
      source <- readSource opts.proveFile
      let inp = ProveInputs
            { evalConfig = evalConfig
            , checked = tc
            , evaluations = evals
            , importEnv = importEnv
            , source = source
            }
          cfg = ProveConfig
            { timeout = opts.proveTimeout
            , solvers = opts.proveSolvers
            , surface = cliSurface
            }
      case opts.proveEmitSmt of
        Just dir -> emitScripts opts dir (obligationsOf (lowerAssertions inp))
        Nothing -> proveModule cfg inp >>= \case
          Left why -> failWith why
          Right report -> do
            let file = Text.pack opts.proveFile
            if opts.proveJson
              then BSL8.putStrLn (Aeson.encode (proveJson file report))
              else Text.putStr (proveText style file report)
            exitWith (proveStatus report)
    _ -> do
      putDiagnostics errs
      failWith (Text.pack opts.proveFile <> " could not be checked, so nothing was proved")

-- | Stop with exit 1 and a message on standard error.
failWith :: Text -> IO a
failWith why = do
  Text.hPutStrLn stderr ("l4 prove: " <> why)
  exitWith (ExitFailure 1)

-- | @--emit-smt@: write each obligation's script and stop.
emitScripts :: ProveOptions -> FilePath -> [(Maybe SrcRange, Obligation)] -> IO ()
emitScripts opts dir obligations = do
  let cannotWrite (e :: IOException) =
        failWith ("cannot write the scripts to " <> Text.pack dir <> ": " <> oneLine (Text.pack (show e)))
  either cannotWrite pure =<< try (createDirectoryIfMissing True dir)
  -- Named by line AND column, since `;` puts two #ASSERTs on one line. A
  -- name this run has already written is a hard failure: a script silently
  -- overwritten is a question a solver never sees.
  let targets = [ (dir </> (takeBaseName opts.proveFile <> "-" <> posOf r <> ".smt2"), r, ob) | (r, ob) <- obligations ]
      clashes = [ f | (f, n) <- Map.toList (Map.fromListWith (+) [ (f, 1 :: Int) | (f, _, _) <- targets ]), n > 1 ]
  unless (null clashes) $
    failWith ("two obligations would be written to the same file, so neither was written: "
              <> Text.intercalate ", " (map Text.pack clashes))
  for_ targets \(f, r, ob) -> do
    either cannotWrite pure =<< try (Text.writeFile f (scriptText r ob))
    Text.putStrLn ("wrote " <> Text.pack f)
  Text.putStrLn (countOf (length targets) "obligation script" <> " written; no solver was run")
 where
  posOf = maybe "0-0" (\rg -> show rg.start.line <> "-" <> show rg.start.column)
