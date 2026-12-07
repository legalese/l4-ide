{-# LANGUAGE PatternSynonyms #-}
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
-- @Z3_EXE@ if set, else @z3@ on @PATH@. A missing solver is a named failure,
-- because the verdicts were the thing asked for.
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
-- The report is the one the other analysis commands share ("L4.Cli.Style"),
-- as text or, with @--json@, as JSON.
module L4.Cli.Prove
  ( ProveOptions (..)
  , proveOptionsParser
  , proveCmd
  , proveBound
  , Solver (..)
  , findZ3
  , lookForZ3
  ) where

import Base
import qualified Base.Text as Text
import Control.Exception (IOException, try)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Data.Char (isAlphaNum)
import Data.Either (isRight)
import qualified Data.IntSet as IntSet
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Options.Applicative hiding (style)
import System.Directory (createDirectoryIfMissing, doesFileExist, findExecutablesInDirectories)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath (getSearchPath, takeBaseName, (</>))
import System.Process (readProcessWithExitCode)
import System.Timeout (timeout)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.Annotation (emptyAnno, rangeOf)
import L4.Evaluate.ValueLazy (Environment, NF (..), Value (ValAssumed))
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.EvaluateLazy
  ( AssertionOutcome (..)
  , EvalConfig (..)
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , execEvalExprInContextOfModule
  , prettyAssertionOutcome
  )
import L4.EvaluateLazy.Exceptions (EvalException (..), UserEvalException (..), prettyEvalException, prettyRefusal)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), prettySrcRange)
import L4.Print (prettyLayout)
import L4.Prove.Lower
import L4.Prove.Sample (combineValues)
import L4.Prove.Smt
import qualified L4.Safety as Safety
import L4.Syntax
import qualified L4.TypeCheck as TC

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
    , "  z3 (Z3_EXE, else z3 on PATH) is asked first, with 2048 MB of memory."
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
-- The solver: text in, text out, behind one record
----------------------------------------------------------------------------

data Solver = Solver
  { solverName    :: Text
    -- ^ @z3@ or @cvc5@, as the report names it
  , solverVersion :: Text
  , solverRun     :: Int -> Text -> IO (Either Text Text)
    -- ^ seconds, script; 'Left' names a timeout or a crash
  }

-- | The solvers @l4 prove@ can ask (smucclaw/l4-ide#1098).
data SolverKind = Z3 | Cvc5
  deriving stock (Eq, Show)

kindName :: SolverKind -> Text
kindName = \case
  Z3 -> "z3"
  Cvc5 -> "cvc5"

-- | The variable that names a solver's executable.
kindEnv :: SolverKind -> Text
kindEnv = \case
  Z3 -> "Z3_EXE"
  Cvc5 -> "CVC5_EXE"

-- | How each solver is told to read SMT-LIB2 on standard input. cvc5 1.4.2
-- reads it so, and answers as it does given the script as a file (measured
-- 2026-11-25 on every script of the l4 prove fixtures). @--dag-thresh=0@
-- makes cvc5 print each model value in full: by default it abbreviates a
-- part that occurs twice with @let@, which 'liftModelValue' does not read,
-- so a counterexample whose two fields hold equal records was unknown. On
-- the 26 scripts of the l4 prove fixtures, the flag changes that one model
-- and no other byte of output (measured 2026-11-25).
kindArgs :: SolverKind -> [String]
kindArgs = \case
  Z3 -> ["-smt2", "-in", "-memory:" <> show z3MemoryMB]
  Cvc5 -> ["--lang=smt2", "--dag-thresh=0"]

-- | The memory z3 may use, in megabytes: a question large enough to need more
-- is unknown, "the solver ran out of memory". z3 stops itself at the limit,
-- prints @(error "out of memory")@ and exits with status 101 (measured on
-- z3 4.16.0: with `-memory:8` on a three-line script, and with `-memory:2048`
-- on the question that took z3 past 4 GB in under seven seconds, where it
-- stopped after 2.9 s at a footprint of 2,041 MB).
-- cvc5 is given no limit: no flag for one is known here.
z3MemoryMB :: Int
z3MemoryMB = 2048

-- | z3 at its memory limit prints @(error "out of memory")@, on standard error
-- (and the row reads it there); on standard output is read too. cvc5, when it
-- cannot allocate, dies of @std::bad_alloc@ (status 134, on standard error);
-- that is read as running out of memory too.
outOfMemory :: Text -> Bool
outOfMemory t = Text.isInfixOf "(error \"out of memory\")" t || Text.isInfixOf "std::bad_alloc" t

memoryText :: SolverKind -> Text
memoryText Z3 = "the solver ran out of memory (limit " <> tshow z3MemoryMB <> " MB)"
memoryText Cvc5 = "the solver ran out of memory (l4 prove gives it no limit)"

-- | What to say of a solver that has given no answer, though it ran: it
-- crashed, was killed, stopped at a limit it enforces on itself, or printed
-- nothing. @out@ is what it printed on standard output, @err@ on standard error.
describeExit :: ExitCode -> String -> String -> Text
describeExit code err out =
  "the solver " <> what <> printed <> (if Text.null why then "" else ": " <> why)
 where
  what = case code of
    ExitFailure n | n < 0 -> "was killed by signal " <> tshow (negate n)
                  | otherwise -> "exited with status " <> tshow n
    ExitSuccess -> "exited normally"
  printed | Text.null (Text.strip (Text.pack out)) = " and printed nothing"
          | otherwise = " after printing part of an answer"
  why = Text.take 200 (oneLine (Text.pack err))

-- | Did the solver stop on a signal, or with a status that is neither 0 nor 1?
-- z3 exits 1 after the @(error ...)@ it prints beside an @unsat@ (the script's
-- closing get-value has no model to read, measured on z3 4.16.0), so 0 and 1
-- are statuses of a solver that answered; 101 is its out-of-memory status, and
-- 134 and 139 are an abort and a segmentation fault.
stoppedAbnormally :: ExitCode -> Bool
stoppedAbnormally = \case
  ExitSuccess -> False
  ExitFailure n -> n < 0 || n >= 2

readSolverKind :: String -> Either String SolverKind
readSolverKind = \case
  "z3" -> Right Z3
  "cvc5" -> Right Cvc5
  other -> Left ("unknown solver " <> other <> ": the solvers are z3 and cvc5")

-- | Where a solver is: its variable first (a path that does not exist is a
-- hard failure, 'Left'), then its name on @PATH@ ('Right' 'Nothing' when it
-- is not there).
locateSolver :: SolverKind -> IO (Either Text (Maybe FilePath))
locateSolver k = do
  configured <- lookupEnv (Text.unpack (kindEnv k))
  case configured of
    Just p | not (null p) -> do
      ok <- doesFileExist p
      pure (if ok then Right (Just p) else Left (kindEnv k <> " is set to " <> Text.pack p <> ", which does not exist"))
    _ -> Right <$> onPath (Text.unpack (kindName k))

-- | The first executable of this name in a directory on @PATH@, and nowhere
-- else (with @.exe@ added on Windows). Not 'System.Directory.findExecutable':
-- on Windows that looks in the current directory, and in the one that holds
-- @l4.exe@, before @PATH@, so a @z3.exe@ left in a folder of rules would be
-- run by whoever runs @l4 prove@ there.
onPath :: String -> IO (Maybe FilePath)
onPath name = do
  dirs <- getSearchPath
  listToMaybe <$> findExecutablesInDirectories dirs name

-- | Ask the solver at this path for its version, and wrap it.
openSolver :: SolverKind -> FilePath -> IO (Either Text Solver)
openSolver k exe = do
  r <- try (readProcessWithExitCode exe ["--version"] "")
  case r of
    Left (e :: IOException) -> pure (Left ("could not run " <> Text.pack exe <> ": " <> Text.pack (show e)))
    Right (_, out, _) -> pure $ Right Solver
      { solverName = kindName k
      -- z3 says "Z3 version 4.15.4 - 64 bit"; the word size says nothing here
      , solverVersion = Text.strip (Text.replace " - 64 bit" "" (Text.pack (takeWhile (/= '\n') out)))
      , solverRun = \secs script -> do
          -- the time limit is the driver's, not a solver option: the script
          -- stays portable, and killing the process is solver-agnostic
          res <- timeout (secs * 1000000) (try (readProcessWithExitCode exe (kindArgs k) (Text.unpack script)))
          pure case res of
            Nothing -> Left ("timeout after " <> Text.pack (show secs) <> "s")
            Just (Left (e :: IOException)) -> Left ("the solver failed: " <> Text.pack (show e))
            Just (Right (code, out', err'))
              -- How z3 stopped is read before what it printed, since a solver
              -- that died has not answered, whatever it got as far as printing:
              -- `sat` and then a crash is not a `sat`, `unsat` and then a crash
              -- is not an `unsat`, and part of a model is no model.
              -- For z3, a crash, a status other than 0 and 1, and an exit with
              -- status 0 that prints nothing are each no answer, and the next
              -- solver is asked. This is z3's rule, measured on z3 4.16.0 (it exits 1 after
              -- `unsat`). cvc5's exit statuses are UNMEASURED here, so cvc5 is
              -- read as it was before the rule: a failure status with nothing
              -- printed is no answer, and what is printed is read as it is,
              -- whatever the status (what cannot be read, or says unknown, or
              -- is nothing at status 0, is no answer by 'readReply'). If a real
              -- cvc5 exits with some other status after `unsat`, that is how it
              -- would be answered.
              | outOfMemory (Text.pack err') || outOfMemory (Text.pack out') -> Left (memoryText k)
              | k == Z3, stoppedAbnormally code -> Left (describeExit code err' out')
              | Text.null (Text.strip (Text.pack out')), k == Z3 || code /= ExitSuccess -> Left (describeExit code err' out')
              | otherwise -> Right (Text.pack out')
      }

-- | @Z3_EXE@ first (a path that does not exist is a hard failure), then @z3@
-- on @PATH@.
findZ3 :: IO (Either Text Solver)
findZ3 = locateSolver Z3 >>= \case
  Left why -> pure (Left why)
  Right Nothing -> pure (Left "no SMT solver found: set Z3_EXE or put z3 on PATH")
  Right (Just exe) -> openSolver Z3 exe

-- | 'findZ3' for a command that runs without a solver: 'Right Nothing' when
-- none is found, but a @Z3_EXE@ that names nothing, or a z3 that cannot be
-- run, is still a failure.
lookForZ3 :: IO (Either Text (Maybe Solver))
lookForZ3 = locateSolver Z3 >>= \case
  Left why -> pure (Left why)
  Right Nothing -> pure (Right Nothing)
  Right (Just exe) -> fmap Just <$> openSolver Z3 exe

-- | The solvers a run asks, in order: the first about every obligation, the
-- second only about those the first gave no answer to.
data Chain = Chain
  { chFirst  :: Solver
  , chSecond :: Maybe Second
  }

data Second = Second
  { scGet  :: IO (Either Text Solver)
    -- ^ the solver, found the first time it is needed; 'Left' says why it
    -- cannot be asked, in the words of the report's last line
  , scPeek :: IO (Maybe (Either Text Solver))
    -- ^ what 'scGet' found, without looking
  }

-- | The solvers for @--solver@'s list. Each named solver must be found. With
-- no @--solver@, z3 must be found and cvc5 is optional: it is looked for only
-- once an obligation needs it, so a run z3 answers starts no cvc5, but a
-- @CVC5_EXE@ that names nothing is a hard failure at once, as @Z3_EXE@'s is.
resolveChain :: [SolverKind] -> IO (Either Text Chain)
resolveChain = \case
  [] -> do
    mz3 <- findZ3
    mcvc5 <- locateSolver Cvc5
    case (mz3, mcvc5) of
      (Left why, _) -> pure (Left why)
      (_, Left why) -> pure (Left why)
      (Right z3, Right mexe) -> do
        ref <- newIORef Nothing
        let find' = case mexe of
              Nothing -> pure (Left ("none found (set " <> kindEnv Cvc5 <> " or put cvc5 on PATH)"))
              Just exe -> first (\why -> "none (" <> why <> ")") <$> openSolver Cvc5 exe
            get' = readIORef ref >>= \case
              Just found -> pure found
              Nothing -> do
                found <- find'
                writeIORef ref (Just found)
                pure found
        pure (Right (Chain z3 (Just (Second get' (readIORef ref)))))
  kinds -> do
    found <- traverse named kinds
    pure case sequence found of
      Left why -> Left why
      Right (s : more) -> Right (Chain s (case more of
        (s2 : _) -> Just (Second (pure (Right s2)) (pure (Just (Right s2))))
        [] -> Nothing))
      Right [] -> Left "no solver was named"
 where
  named k = locateSolver k >>= \case
    Left why -> pure (Left why)
    Right Nothing -> pure (Left ("--solver " <> kindName k <> " was asked for, but no " <> kindName k
                                 <> " was found: set " <> kindEnv k <> " or put " <> kindName k <> " on PATH"))
    Right (Just exe) -> openSolver k exe

-- | A solver named twice in @--solver@'s list.
twiceNamed :: [SolverKind] -> Maybe SolverKind
twiceNamed ks = listToMaybe [ k | (k, n) <- [ (k, length (filter (== k) ks)) | k <- nub ks ], n > 1 ]

----------------------------------------------------------------------------
-- Results
----------------------------------------------------------------------------

data Verdict
  = Proved Int [Text] (Maybe [Text])
    -- ^ sample points the evaluator agreed at; the constructors no sample value
    -- could use because every value built with one is too large; and, where the
    -- check stopped adding points because the values given to the evaluator
    -- came to 'sampleBudget' parts, the constructors that no point used
  | Refuted [(Text, Text)] Text -- ^ the counterexample, and what the evaluator said there
  | Unknown Text
  | Defect Text
  | Evaluated Outcome Text     -- ^ not an obligation: the evaluator's own answer, and its message

-- | What the evaluator said about an @#ASSERT@ that reads no @ASSUME@.
data Outcome = OHolds | OFails | OError | ORefused
  deriving stock (Eq)

data Row = Row
  { rowRange  :: Maybe SrcRange
  , rowText   :: Text
  , rowResult :: Verdict
  , rowAsked  :: Maybe Asked
    -- ^ 'Nothing' for an #ASSERT no solver was asked about
  }

-- | The solvers an obligation reached, in the order asked: those that gave no
-- answer, with why, and then the one that answered, if one did, with what it
-- said (@sat@ or @unsat@).
data Asked = Asked
  { askedNoAnswer :: [(Text, Text)]
  , askedBy       :: Maybe (Text, Text)
  }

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
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    mtc <- Shake.use Rules.SuccessfulTypeCheck uri
    -- the imports of a file that did not check cannot be asked for: the rule
    -- behind them fails, and takes the run with it. A file whose imports did
    -- not all check is not evaluated either, so that what the run prints is
    -- their errors, not "could not be evaluated" for every #ASSERT.
    case mtc of
      Just tc | tc.success && tc.importsOk -> do
        meval <- Shake.use Rules.EvaluateLazy uri
        imports <- Rules.dependencyImports uri
        deps <- catMaybes <$> Shake.uses Rules.GetLazyEvaluationDependenciesFile (map (.moduleUri) imports)
        pure (mtc, meval, mconcat (map fst deps))
      _ -> pure (mtc, Nothing, mempty)
  -- The evaluator's own diagnostics say "could not be evaluated" for every
  -- obligation, which is the question this command answers, so they are shown
  -- only when the file could not be checked at all.
  case res of
    (Just tc, Just evals, importEnv) | tc.success && not (hasBlockingError diags) ->
      proveChecked opts style evalConfig tc evals importEnv
    _ -> do
      putDiagnostics errs
      failWith (Text.pack opts.proveFile <> " could not be checked, so nothing was proved")

-- | Stop with exit 1 and a message on standard error.
failWith :: Text -> IO a
failWith why = do
  Text.hPutStrLn stderr ("l4 prove: " <> why)
  exitWith (ExitFailure 1)

proveChecked
  :: ProveOptions -> Style -> EvalConfig -> Rules.TypeCheckResult -> [EvalDirectiveResult] -> Environment -> IO ()
proveChecked opts style evalConfig tc evals importEnv = do
  source <- readSource opts.proveFile
  let deps = Rules.transitiveDependencies tc
      mods = tc.module' : map (.module') deps
      env = mkProveEnv mods (tc.entityInfo <> foldMap (.entityInfo) deps)
      directives = _foldNodeType (: []) tc.module' :: [Directive Resolved]
      asserts = [ (rangeOf ann, e) | Assert ann e <- directives ]
      refusedCount = length [ () | AssertRefused {} <- directives ]
      decideNames = Map.fromList
        [ (getUnique r, nameToText (getOriginal r))
        | m <- mods, MkDecide _ _ (MkAppForm _ r _ _) _ <- foldTopLevelDecides (: []) m ]
      outcomes = Map.fromList [ (r, d.result) | d <- evals, Just r <- [d.range] ]
      safety = safetyIssues tc
      ownDecides = Set.fromList [ getUnique r | MkDecide _ _ (MkAppForm _ r _ _) _ <- foldTopLevelDecides (: []) tc.module' ]
      MkModule _ entryUri _ = tc.module'
      lowered = [ (r, e, classify entryUri env outcomes safety r e) | (r, e) <- asserts ]
  case opts.proveEmitSmt of
    Just dir -> emitScripts opts dir [ (r, ob) | (r, _, Right ob) <- lowered ]
    Nothing -> do
      let needSolver = any (\(_, _, c) -> isRight c) lowered
      mchain <- if needSolver then resolveChain opts.proveSolvers else pure (Left "")
      case mchain of
        Left why | needSolver -> failWith why
        _ -> pure ()
      rows <- for lowered \(r, e, c) -> do
        (v, asked) <- case c of
          Left v -> pure (v, Nothing)
          Right ob -> case mchain of
            Right chain -> fmap Just <$> solve opts evalConfig tc importEnv chain r e ob
            Left _ -> pure (Unknown "no solver", Nothing)
        pure (Row r (assertionText source r e) v asked)
      let crossNames =
            nubOrd [ Map.findWithDefault "?" u decideNames
                   | (_, _, Right ob) <- lowered, u <- Set.toList ob.obReached, not (Set.member u ownDecides) ]
      solvers <- either (const (pure Nothing)) (fmap Just . solverReport rows) mchain
      if opts.proveJson
        then BSL8.putStrLn (Aeson.encode (reportJson opts rows refusedCount crossNames solvers))
        else Text.putStr (render style opts rows refusedCount crossNames solvers)
      exitWith (exitFor rows)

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

-- | An @#ASSERT@ as its author wrote it, on one line, without the keyword;
-- as the pretty-printer gives it when the source cannot be read.
assertionText :: Maybe Text -> Maybe SrcRange -> Expr Resolved -> Text
assertionText source mr e =
  fromMaybe (oneLine (prettyLayout e)) do
    src <- source
    r <- mr
    t <- sourceSnippet src r
    let body = Text.strip (fromMaybe t (Text.stripPrefix "#ASSERT" (Text.stripStart t)))
    guard (not (Text.null body))
    pure body

-- | Is this @#ASSERT@ an obligation, and if so, its lowering.
classify
  :: NormalizedUri -> ProveEnv -> Map SrcRange EvalDirectiveValue -> Map Unique [Safety.SafetyIssue]
  -> Maybe SrcRange -> Expr Resolved -> Either Verdict Obligation
classify entryUri env outcomes safety mr e = case outcome of
  -- An #ASSERT that reads an ASSUME says something about every value the
  -- ASSUME could take, so what the evaluator made of it, with no value, is not
  -- an answer, whatever it is. Usually it stops with 'Stuck' ("it is an assumed
  -- term"). But the evaluator does not stop everywhere: an assumed term that
  -- reaches a ROUND makes it raise a type error, and one that is the scrutinee
  -- of a CONSIDER with an OTHERWISE arm makes it take that arm, so the
  -- assertion comes out TRUE or FALSE as if the ASSUME were a choice that
  -- matches no WHEN. Nor is it Stuck where the ASSUME is on the right of an
  -- EQUALS whose left side is a value (`5 EQUALS x`, `red EQUALS c`): only an
  -- assumed left side is Stuck (Machine.hs:2357), and the right one falls to
  -- the last clause, which reports an equality on types that do not support it
  -- (Machine.hs:2358), a different error (as of 2026-12-03). So the assertion
  -- is an obligation, and the evaluator is
  -- asked again, at values, once the solver has answered. (An assertion that
  -- raises whatever the ASSUMEs are comes back refuted, the evaluator agreeing
  -- that it raises at the point the solver found.)
  Just (Assertion _)
    | not (null reads') -> lowerChecked
  -- An #ASSERT that reads no ASSUME is the evaluator's, and is not proved again.
  Just (Assertion Holds) -> Left (Evaluated OHolds "the evaluator found it TRUE")
  Just (Assertion Fails) -> Left (Evaluated OFails "the evaluator found it FALSE")
  Just (Assertion a@(FailsBecause _)) -> Left (Evaluated OFails (oneLine (prettyAssertionOutcome a)))
  -- a refusal is a designed outcome, exit 0, as under `l4 run`
  Just (Assertion (Refused r)) -> Left (Evaluated ORefused (oneLine (Text.unlines (prettyRefusal r))))
  -- stuck on an ASSUME that the analysis of what the assertion reads did not
  -- find, so the lowering has no value to give it either
  Just (Assertion (Errored (UserEvalException (Stuck a)))) ->
    Left (Unknown ("the evaluator is stuck on `" <> nameToText (getOriginal a)
                   <> "`, which is not among the ASSUMEs this assertion reads"))
  Just (Assertion (Errored exc)) -> Left (Evaluated OError (oneLine (Text.unlines (prettyEvalException exc))))
  Just (Reduction _) -> Left (Unknown "the evaluator reported this #ASSERT as an #EVAL")
  Nothing -> Left (Unknown "the evaluator reported no result for this #ASSERT")
 where
  outcome = mr >>= \r -> Map.lookup r outcomes
  reads' = assumesReadBy env e
  lowerChecked = case lowerObligation env e of
    Left why -> Left (Unknown why)
    Right ob -> case (duplicateDeclarations ob.obCommands, refusalsIn ob <> importedBinders ob) of
      -- a duplicate binder is shadowed silently by the solver, so it is a
      -- defect in this command whatever the solver would answer
      (ds@(_ : _), _) -> Left (Defect ("the emitted script declares " <> Text.intercalate ", " ds <> " twice"))
      (_, why : _) -> Left (Unknown why)
      ([], []) -> Right ob
  -- The replay rebinds the entry module's ASSUMEs only, so a binder another
  -- module declares could not be given its model value: refuse it here
  -- rather than report the replay's failure as an encoding defect.
  importedBinders ob =
    [ "out of fragment: `" <> fv.fvName <> "` is an ASSUME of an imported module"
    | fv <- ob.obFree, fv.fvUnique.moduleUri /= entryUri ]
  -- The safety analysis's clauses are side conditions where the lowering
  -- already encodes them as definedness (division, MODULO, a CONSIDER with no
  -- matching branch, and the TOTAL a caller inherits from one), and named
  -- refusals otherwise: a rule that reaches I/O, a REFUSE or a recursion is
  -- never reported proved.
  refusalsIn ob =
    [ "out of fragment: " <> plainIssue i
    | u <- Set.toList ob.obReached
    , i <- Map.findWithDefault [] u safety
    , i.safClause `notElem` ["L1", "L3", "L4", "TOTAL"]
    ]

-- | What the safety analysis found, in the words of a rule author. The analysis
-- names its clauses by code and its details by the evaluator's exceptions
-- (`L12`, `BlackholeForced`), which mean nothing to a reader of a report; the
-- analysis is shared and keeps those words, so the translation is made here.
-- A clause not listed already reads plainly (an I/O operation, a REFUSE with its
-- author's own sentence, the clock).
plainIssue :: Safety.SafetyIssue -> Text
plainIssue i = case i.safClause of
  "L5" -> "a square root, logarithm or inverse sine or cosine, which has no answer for some inputs"
  "L6" -> "a date or time built from a value that may not make one"
  "L7" -> "an equality between values that hold a function, which L4 cannot compare"
  "L8" -> "a conversion to text of a value that has no text form"
  "L12" -> "the local definitions of a WHERE or LET refer to each other in a circle, so none of them can be worked out"
  "TERMINATES" -> "a rule that calls itself, or another rule that calls it back, and cannot be shown to stop"
  "PURE" | "UserError" `Text.isInfixOf` i.safDetail -> "a JSON decoding, which fails on text that is not valid JSON"
  _ -> i.safDetail

-- | 'Safety.analyzeSafety' over this module, with the checker's own
-- exhaustiveness warnings.
safetyIssues :: Rules.TypeCheckResult -> Map Unique [Safety.SafetyIssue]
safetyIssues tc =
  Safety.analyzeSafety
    Safety.MkSafetyInput
      { Safety.siMissingRanges =
          [ r | e@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternMatchesMissing _)) _) <- tc.infos
              , Just r <- [rangeOf e] ]
      , Safety.siClauseMatrixRanges =
          [ r | e@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternClausesMissing {})) _) <- tc.infos
              , Just r <- [rangeOf e] ]
      , Safety.siSubst = tc.substitution
      , Safety.siUri = uri
      }
    (Safety.buildCallGraph decides)
    decides
 where
  decides = foldTopLevelDecides (: []) tc.module'
  MkModule _ uri _ = tc.module'

----------------------------------------------------------------------------
-- Solving, and the two-oracle check
----------------------------------------------------------------------------

scriptText :: Maybe SrcRange -> Obligation -> Text
scriptText mr ob =
  "; l4 prove: the negation of the #ASSERT at " <> maybe "?" prettySrcRange mr <> "\n"
    <> renderScript ob.obCommands

-- | What a solver's output says about an obligation.
data Reply
  = NoAnswer Text      -- ^ a timeout, a failure to start, @unknown@, and so on
  | Unreadable Text    -- ^ output that cannot be read: an encoding defect
  | GotUnsat
  | GotSat [SExpr]     -- ^ the @get-value@ pairs

-- | Read a solver's output. Strictness goes by the order asked, not by the
-- solver. The first solver asked, z3 unless @--solver@ says otherwise, is
-- read as strictly as z3 was before there was a second (smucclaw/l4-ide#1098):
-- output it cannot read is an encoding defect. A solver asked second is
-- asked only because the first gave no answer, so output from it that cannot
-- be read is no answer either, and never turns an unknown into a defect; only
-- its first expressions need parse, since what follows an @unsat@ is the
-- error a solver prints for the script's @get-value@. An answer from it that
-- the evaluator disagrees with is still a defect.
readReply :: Bool -> Obligation -> Either Text Text -> Reply
readReply strict ob = \case
  Left why -> NoAnswer why
  Right txt ->
    let (exprs, stopped) = parseSExprsPrefix txt
        unreadable why later
          | strict = Unreadable why
          | otherwise = NoAnswer ("could not read its output: " <> later)
        shown = clip (oneLine txt)
    in case (stopped, exprs) of
      -- (what a solver prints about running out of memory never gets here:
      -- 'solverRun' reads standard output and standard error for it first)
      (Just perr, _) | strict -> Unreadable ("could not read the solver's output (" <> perr <> "): " <> oneLine txt)
      (_, answer : rest) -> case readCheckSat answer of
        Just CsUnsat -> GotUnsat
        Just CsUnknown -> NoAnswer (maybe "the solver said unknown" ("the solver said unknown; likely cause: " <>) ob.obNonLinear)
        Just CsSat -> case rest of
          (SList pairs : _) -> GotSat pairs
          _ -> unreadable ("the solver said sat but gave no values: " <> oneLine txt) ("it said sat but gave no values: " <> shown)
        Nothing -> unreadable ("unexpected solver output: " <> oneLine txt) shown
      (Nothing, []) -> unreadable "the solver printed nothing" "it printed nothing"
      (Just perr, []) -> unreadable perr ("(" <> perr <> ") " <> shown)
 where
  clip t = if Text.length t > 300 then Text.take 300 t <> " ..." else t

solve
  :: ProveOptions -> EvalConfig -> Rules.TypeCheckResult -> Environment -> Chain
  -> Maybe SrcRange -> Expr Resolved -> Obligation -> IO (Verdict, Asked)
solve opts evalConfig tc importEnv chain mr e ob = askSolver True chain.chFirst []
 where
  -- Ask one solver; on no answer, the next, with the same script and the
  -- whole --timeout. An obligation no solver answers is unknown for the
  -- first solver's reason, and the report adds the others'.
  askSolver isFirst solver gaveUp = do
    out <- solver.solverRun opts.proveTimeout (scriptText mr ob)
    let answered said v = (v, Asked gaveUp (Just (solver.solverName, said)))
    case readReply isFirst ob out of
      NoAnswer why -> next isFirst (gaveUp <> [(solver.solverName, why)])
      Unreadable why -> pure (answered "output that could not be read" (Defect why))
      GotUnsat -> answered "unsat" <$> sampleCheck
      GotSat pairs -> answered "sat" <$> replay pairs

  next wasFirst gaveUp = case chain.chSecond of
    Just sc | wasFirst -> sc.scGet >>= \case
      Right solver -> askSolver False solver gaveUp
      Left _ -> pure (noVerdict gaveUp)
    _ -> pure (noVerdict gaveUp)

  noVerdict gaveUp = (Unknown (maybe "no solver gave an answer" snd (listToMaybe gaveUp)), Asked gaveUp Nothing)

  replay pairs = do
    let values = Map.fromList [ (unbar s, v) | SList [Atom s, v] <- pairs ]
        unbar = Text.dropAround (== '|')
        lifted = for ob.obFree \fv -> case Map.lookup (unbar fv.fvSymbol) values of
          Nothing -> Left ("the solver gave no value for " <> fv.fvName)
          Just v -> (fv,) <$> liftModelValue ob fv.fvSort v
    case lifted of
      Left why -> pure (Unknown why)
      Right binding -> do
        r <- evalAt binding
        let shown = showPoint binding
            -- what the solver's own model says about the assertion: the script
            -- asks for the two parts of the negated assertion, and the
            -- evaluator has to give the same answer as they do
            said k = case Map.lookup k values of
              Just (Atom "true") -> Just True
              Just (Atom "false") -> Just False
              _ -> Nothing
            says = case (said "l4.defined", said "l4.goal") of
              (Just False, _) -> Just SaysRaises
              (Just True, Just False) -> Just SaysFalse
              (Just True, Just True) -> Just SaysHolds
              _ -> Nothing
            agrees want = maybe True (== want) says
            claim = case says of
              Just SaysRaises -> "raises"
              Just SaysHolds -> "holds"
              _ -> "is FALSE"
            mismatch what = Defect ("the solver says the assertion " <> claim <> " at " <> showBinding shown
                                    <> ", but the evaluator " <> what)
        pure case r of
          -- The assertion fails there, which is what a counterexample is. Where
          -- the solver reached the failure as a raise and L4 reaches it as
          -- FALSE, the encoding was stricter than L4 (a record is read whole,
          -- not field by field, once it is passed to a rule: a documented limit),
          -- which cannot hide a failure, so it is a counterexample with a note.
          -- The reverse, the solver counting it defined where L4 raises, is
          -- an encoding too lenient, which could prove too much: a defect.
          EvFalse | Just SaysHolds <- says -> mismatch "says it is FALSE there"
                  | Just SaysRaises <- says ->
                      Refuted shown "the evaluator agrees: the assertion is FALSE there (the solver counted it as raising: this command reads a record more strictly than L4 does, see the limits)"
                  | otherwise -> Refuted shown "the evaluator agrees: the assertion is FALSE there"
          EvRaised msg | agrees SaysRaises -> Refuted shown ("the evaluator agrees: the assertion raises there: " <> msg)
                       | otherwise -> mismatch ("says it raises there: " <> msg)
          -- Where the solver counted the assertion as undefined, say so: it is
          -- the known case when a record is read whole there, and a bug in this
          -- command when it is not, and the row should let a reader tell which
          -- to look for.
          EvTrue | Just SaysRaises <- says ->
                     Defect ("the solver counted the assertion as undefined at " <> showBinding shown
                             <> ", but the evaluator says it holds there; where a record is read whole this is the known case in the limits, and otherwise a bug in this command")
                 | otherwise ->
                     Defect ("the solver says the assertion fails at " <> showBinding shown
                             <> ", but the evaluator says it holds there")
          EvOther what -> Defect ("the solver says the assertion fails at " <> showBinding shown
                                  <> ", but the evaluator " <> what)
          EvStopped msg -> Unknown ("the solver says the assertion fails at " <> showBinding shown
                                    <> ", but the evaluator " <> msg)

  -- unsat: the encoding says the assertion holds everywhere, so the evaluator
  -- must say TRUE at every point it is asked about. A point where it does not
  -- is an over-constrained encoding, which would otherwise prove everything.
  sampleCheck = do
    let (kept, stoppedEarly) = withinBudget (samplePoints [ (fv, proofSamples ob fv.fvSort) | fv <- ob.obFree ])
        points = [ [ (fv, v.svExpr) | (fv, v) <- p ] | p <- kept ]
        usedCtors = IntSet.unions [ v.svCtors | p <- kept, (_, v) <- p ]
        unused = nubOrd [ n | (no, n) <- usable, not (IntSet.member no usedCtors) ]
    bad <- firstBad Nothing points
    pure case bad of
      -- A proof the evaluator was never asked to check is not a proof: with no
      -- point to ask at, the check would pass with nothing to fail. A type has no
      -- sample value only when its smallest value is too large for the evaluator
      -- ('proofSampleValues'; a type with no value at all is refused earlier).
      Nothing | null points ->
        Unknown ("the smallest value of the type of "
                 <> eachOf [ "`" <> fv.fvName <> "`" | fv <- ob.obFree, null (proofSampleValues ob fv.fvSort) ]
                 <> " is too large for the evaluator to check a proof against, so the proof was not checked")
      -- A proof the budget cut short stays proved, with the row saying so and naming what no point
      -- used, as for a constructor too large to build; the solver's proof
      -- stands, and the check is the spot check it is for every proof.
      Nothing -> Proved (length points) skipped (if stoppedEarly then Just unused else Nothing)
      Just (shown, Right what) -> Defect ("the solver proved it, but at " <> showBinding shown <> " the evaluator " <> what)
      Just (shown, Left msg) -> Unknown ("the solver proved it, but at " <> showBinding shown <> " the evaluator " <> msg)

  -- the constructors left out of the check for size, named in the row
  skipped = nubOrd [ nameToText (getOriginal r) | fv <- ob.obFree, r <- tooLargeConstructors ob fv.fvSort ]

  -- every constructor the sorts of the inputs reach that a sample value can
  -- use, and those a set of points used
  usable =
    [ (Map.findWithDefault (-1) (getUnique r) ctorNumbers, nameToText (getOriginal r))
    | fv <- ob.obFree, r <- usableConstructors ob fv.fvSort ]
  ctorNumbers = constructorNumbers ob

  -- The first point the evaluator disagrees at. A point it did not finish at
  -- is not a disagreement, so the check goes on past it, and reports the
  -- first such point only when no later one disagrees.
  firstBad stop [] = pure (fmap (fmap Left) stop)
  firstBad stop (p : ps) = do
    r <- evalAt p
    let shown = showPoint p
    case r of
      EvTrue -> firstBad stop ps
      EvStopped msg -> firstBad (maybe (Just (shown, msg)) Just stop) ps
      EvFalse -> pure (Just (shown, Right "says it is FALSE"))
      EvRaised msg -> pure (Just (shown, Right ("says it raises: " <> msg)))
      EvOther what -> pure (Just (shown, Right what))

  showPoint p = [ (quoteName fv.fvName, oneLine (prettyLayout (exactValue x))) | (fv, x) <- p ]

  -- Give each ASSUME its value (see 'bindAssumes'), then evaluate the
  -- assertion's expression once against that module, for at most --timeout.
  evalAt binding = do
    let bound = bindAssumes (Map.fromList [ (fv.fvUnique, x) | (fv, x) <- binding ]) tc.module'
    mres <- timeout (opts.proveTimeout * 1000000)
      (execEvalExprInContextOfModule evalConfig tc.entityInfo e (importEnv, bound))
    pure case mres of
      Nothing -> EvStopped ("did not finish within " <> tshow opts.proveTimeout <> "s")
      Just Nothing -> EvOther "returned no result"
      Just (Just d) -> case d.result of
        Reduction (Reduced (MkNF (ValBool True))) -> EvTrue
        Reduction (Reduced (MkNF (ValBool False))) -> EvFalse
        -- Stuck on an ASSUME at a point where every ASSUME the lowering found
        -- has a value: the lowering missed an input. That is a defect in this
        -- command, not an answer about the assertion, and not a raise.
        Reduction (Reduced (MkNF (ValAssumed a))) -> EvOther (stuckOn a)
        Reduction (ReducedErrored (UserEvalException (Stuck a))) -> EvOther (stuckOn a)
        Reduction (Reduced _) -> EvOther "returned a value that is not BOOLEAN"
        -- A defect of the evaluator, which the lowering cannot model and an
        -- assertion cannot be said to raise: only errors a rule's author can
        -- cause (dividing by zero, a CONSIDER with no branch) count as raising.
        Reduction (ReducedErrored exc@(InternalEvalException _)) ->
          EvOther ("hits an internal error there: " <> oneLine (Text.unlines (prettyEvalException exc)))
        Reduction (ReducedErrored exc) -> EvRaised (oneLine (Text.unlines (prettyEvalException exc)))
        Reduction (ReducedRefused r) -> EvOther ("refuses there: " <> oneLine (Text.unlines (prettyRefusal r)))
        Assertion _ -> EvOther "returned an assertion outcome for an expression"
  stuckOn a = "is still stuck on `" <> nameToText (getOriginal a) <> "` there, so this command missed an input"

-- | The module with each @ASSUME@ that has a value in the map replaced by a
-- definition of that name with that value, at the @ASSUME@'s own place.
-- An @ASSUME@ with no value in the map is left as it is, and the evaluator
-- stops there.
bindAssumes :: Map Unique (Expr Resolved) -> Module Resolved -> Module Resolved
bindAssumes values (MkModule ann uri sec) = MkModule ann uri (inSection sec)
 where
  inSection (MkSection a n k decls) = MkSection a n k (map inDecl decls)
  inDecl = \case
    Assume _ (MkAssume _ tySig appForm@(MkAppForm _ r _ _) _)
      | Just x <- Map.lookup (getUnique r) values ->
          Decide emptyAnno (MkDecide emptyAnno tySig appForm x)
    Section a sub -> Section a (inSection sub)
    other -> other

-- | What the evaluator said at one point. 'EvStopped' is a timeout, which is
-- not an answer about the assertion.
data EvalAt = EvTrue | EvFalse | EvRaised Text | EvOther Text | EvStopped Text

-- | What the solver's own values for the two parts of the assertion say about
-- its model: the assertion raises (it is not defined there), is FALSE
-- (defined, and its goal does not hold), or holds (which no model of the
-- negation can say).
data SolverSays = SaysRaises | SaysFalse | SaysHolds
  deriving stock (Eq)

-- | The proof check's points, 'pointLimit' at most: one for each row of
-- 'combineRows', a value of each input at its position in the row.
-- What the points hold, and what is and is not guaranteed of them, is written
-- at "L4.Prove.Sample", which also combines the fields of a record and so is
-- the one combiner of the check.
samplePoints :: [(FreeVar, [SampleValue])] -> [[(FreeVar, SampleValue)]]
samplePoints vars = [ zip (map fst vars) row | row <- combineValues pointLimit (map snd vars) ]

-- | The most points the check asks the evaluator at.
pointLimit :: Int
pointLimit = 64

-- | The points up to the one that takes the parts handed to the evaluator past
-- 'sampleBudget', and whether some were left out. The evaluator takes time in
-- proportion to what it is given: for two records eighteen levels deep, two
-- fields at each level, 64 points took 16.8 s and one point 1.3 s. A check at a
-- few points of a huge record is what the budget leaves.
--
-- Past the budget a point is kept only if it is the first to use some
-- constructor, and small: its parts, with those of every other point kept past
-- the budget, come to at most 'extraBudget'. So the budget never costs a choice
-- an option that is cheap to try (a choice whose first option holds a record of
-- two hundred thousand parts and whose second is a number: the second is still
-- tried), and still bounds what the check costs: a choice of sixteen options,
-- each a record of four hundred thousand parts, is checked at three points, not
-- sixteen. The points are never printed or walked: their sizes and constructors
-- come with the values.
withinBudget :: [[(FreeVar, SampleValue)]] -> ([[(FreeVar, SampleValue)]], Bool)
withinBudget pts = (kept, length kept < length pts)
 where
  kept = go 0 0 IntSet.empty pts
  go :: Int -> Int -> IntSet.IntSet -> [[(FreeVar, SampleValue)]] -> [[(FreeVar, SampleValue)]]
  go _ _ _ [] = []
  go used extra seen (p : ps)
    | used < sampleBudget = keep used extra
    | not (IntSet.null (IntSet.difference ctors seen)), extra + size <= extraBudget = keep used (extra + size)
    | otherwise = go used extra seen ps
   where
    size = sum [ v.svSize | (_, v) <- p ]
    ctors = IntSet.unions [ v.svCtors | (_, v) <- p ]
    keep u e = p : go (u + size) e (IntSet.union seen ctors) ps

-- | The most parts, in all the points of one proof's check, that the evaluator
-- is given before the check stops adding points.
sampleBudget :: Int
sampleBudget = 1000000

-- | The parts that points kept past 'sampleBudget', for using a constructor no
-- earlier point used, may come to in all.
extraBudget :: Int
extraBudget = 100000

-- | "@x@", "each of @x@ and @y@", "each of @x@, @y@ and @z@".
eachOf :: [Text] -> Text
eachOf names = case reverse names of
  [] -> ""
  [one] -> one
  final : revInit -> "each of " <> Text.intercalate ", " (reverse revInit) <> " and " <> final

-- | A name as the author would write it: in backticks unless it is one word.
quoteName :: Text -> Text
quoteName n
  | not (Text.null n) && Text.all (\c -> isAlphaNum c || c == '_' || c == '\'') n = n
  | otherwise = "`" <> n <> "`"

showBinding :: [(Text, Text)] -> Text
showBinding xs = Text.intercalate ", " [ n <> " = " <> v | (n, v) <- xs ]

tshow :: Show a => a -> Text
tshow = Text.pack . show

----------------------------------------------------------------------------
-- The report
----------------------------------------------------------------------------

-- | The solvers a run asked: the first one's version, and the second one's
-- only when an obligation reached it.
data SolverReport = SolverReport
  { srFirst   :: Text
  , srFirstName :: Text
  , srSecond  :: Maybe (Either Text Text)
    -- ^ the second solver's version, or why it could not be asked
  , srReached :: Int
    -- ^ obligations the first solver gave no answer to
  }

solverReport :: [Row] -> Chain -> IO SolverReport
solverReport rows chain = do
  let reached = length [ () | r <- rows, Just a <- [r.rowAsked], not (null a.askedNoAnswer) ]
  secondSolver <- case chain.chSecond of
    Just sc | reached > 0 -> fmap (fmap (fmap (.solverVersion))) sc.scPeek
    _ -> pure Nothing
  pure (SolverReport chain.chFirst.solverVersion chain.chFirst.solverName secondSolver reached)

-- | The verdict word of a row, as both reports name it.
verdictWord :: Verdict -> Text
verdictWord = \case
  Proved {} -> "proved"
  Refuted _ _ -> "refuted"
  Unknown _ -> "unknown"
  Defect _ -> "DEFECT"
  Evaluated o _ -> case o of
    OHolds -> "holds"
    OFails -> "fails"
    OError -> "error"
    ORefused -> "refused"

-- | What a proof's check left out, if anything: constructors too large for
-- any value built with them to be tried, and, where the check stopped adding
-- points at its budget, the constructors no point used.
proofCheckNotes :: [Text] -> Maybe [Text] -> [Text]
proofCheckNotes skipped stopped =
  [ "the check tried no value built with " <> quotedList skipped <> ": each is too large"
  | not (null skipped) ]
  <> case stopped of
       Nothing -> []
       Just unused ->
         [ "the check stopped adding points at a million parts"
             <> (if null unused then "" else "; no point used " <> quotedList unused) ]
 where
  quotedList ns = Text.intercalate ", " [ "`" <> n <> "`" | n <- ns ]

render :: Style -> ProveOptions -> [Row] -> Int -> [Text] -> Maybe SolverReport -> Text
render style opts rows refusedCount crossNames solvers =
  Text.unlines $
    [ bold style "l4 prove" <> "  " <> Text.pack opts.proveFile, "" ]
    <> (if null rows then [ "  " <> dim style "no #ASSERT in this file" ] else concatMap renderRow rows)
    <> [ "" | not (null rows) ]
    <> [ "  " <> summary | not (null rows) ]
    <> map (("  " <>) . dim style) notes
 where
  locWidth = maximum (4 : map (Text.length . showRange . (.rowRange)) rows)
  textWidth = 96
  indent = Text.replicate (2 + 8 + 2 + locWidth + 2) " "

  renderRow r =
    ( "  " <> padRight 8 (paintVerdict r.rowResult (verdictWord r.rowResult))
        <> "  " <> dim style (padRight locWidth (showRange r.rowRange))
        <> "  " <> clipText textWidth ("#ASSERT " <> r.rowText) )
    : map (indent <>) (details r.rowResult <> maybe [] (map (dim style) . attribution r.rowResult) r.rowAsked)

  paintVerdict = \case
    Proved {} -> bold style . green style
    Refuted _ _ -> bold style . red style
    Unknown _ -> yellow style
    Defect _ -> bold style . magenta style
    Evaluated o _ -> case o of
      OHolds -> green style
      OFails -> red style
      OError -> red style
      ORefused -> cyan style

  details = \case
    Proved _ skipped stopped -> map (dim style) (proofCheckNotes skipped stopped)
    Refuted cex said ->
      [ "counterexample: " <> bold style (showBinding cex), dim style said ]
    Unknown why -> [ dim style why ]
    Defect why -> [ "a bug in l4 prove, please report it: " <> why ]
    Evaluated OHolds _ -> []
    Evaluated _ what -> [ dim style what ]

  -- Which solver answered, when it was not the first asked; or, when none
  -- did, the reasons of all but the first, whose reason is the verdict's.
  attribution v a = case (a.askedNoAnswer, a.askedBy) of
    ([], _) -> []
    (gaveUp, Just (by, said)) ->
      [ lead v by said <> " after " <> Text.intercalate "; " [ n <> " gave no answer: " <> why | (n, why) <- gaveUp ] ]
    (_ : later, Nothing) -> [ n <> ", asked next, gave no answer either: " <> why | (n, why) <- later ]
  -- An answer that leaves the verdict unknown (a model the evaluator cannot
  -- be given) settled nothing, so the row says what the solver said, and the
  -- line above it why that is no verdict.
  lead v by said = case v of
    Proved {} -> "proved by " <> by
    Refuted _ _ -> "refuted by " <> by
    Unknown _ -> by <> " said " <> said
    _ -> "answered by " <> by

  summary =
    bold style (countOf (length rows) "#ASSERT") <> ": " <> Text.intercalate ", " parts
  parts =
    [ paint' (tshow n <> " " <> w) | (n, w, paint') <- solverCounts, n > 0 ]
      <> [ dim style (tshow evaluated <> " decided by the evaluator")
             <> (if evalFailed > 0 then " (" <> red style (tshow evalFailed <> if evalFailed == 1 then " fails" else " fail") <> ")" else "")
         | evaluated > 0 ]
  solverCounts =
    [ (proved, "proved", green style), (refuted, "refuted", red style)
    , (unknown, "unknown", yellow style), (defects, "DEFECT", magenta style) ]

  notes =
    [ "skipped: " <> countOf refusedCount "#ASSERT REFUSED" <> " (l4 run checks those)" | refusedCount > 0 ]
    <> [ "rules from imported files, read without checking them for errors they can raise: " <> Text.intercalate ", " (map quote crossNames)
       | not (null crossNames) ]
    <> maybe [] solverLines solvers

  solverLines s =
    ("solver: " <> s.srFirst)
      : case s.srSecond of
          Just (Right v) ->
            [ "second solver: " <> v <> ", asked where " <> s.srFirstName <> " gave no answer: " <> countOf s.srReached "obligation" ]
          Just (Left why) ->
            [ "second solver: " <> why <> ", so " <> countOf s.srReached "obligation" <> " " <> s.srFirstName
                <> " gave no answer to " <> (if s.srReached == 1 then "was" else "were") <> " not retried" ]
          Nothing -> []

  proved = count \case Proved {} -> True; _ -> False
  refuted = count \case Refuted _ _ -> True; _ -> False
  unknown = count \case Unknown _ -> True; _ -> False
  defects = count \case Defect _ -> True; _ -> False
  evaluated = count \case Evaluated _ _ -> True; _ -> False
  evalFailed = count \case Evaluated o _ -> o `elem` [OFails, OError]; _ -> False
  count p = length (filter (p . (.rowResult)) rows)
  quote t = "`" <> t <> "`"

reportJson :: ProveOptions -> [Row] -> Int -> [Text] -> Maybe SolverReport -> Aeson.Value
reportJson opts rows refusedCount crossNames solvers =
  Aeson.object
    [ "file" Aeson..= opts.proveFile
    , "ok" Aeson..= (exitFor rows == ExitSuccess)
    , "assertions" Aeson..= map rowJson rows
    , "refusedAssertionsSkipped" Aeson..= refusedCount
    , "unfoldedFromImports" Aeson..= crossNames
    , "solvers" Aeson..= maybe [] solverJson solvers
    , "summary" Aeson..= Aeson.object
        [ Key.fromText w Aeson..= length [ () | r <- rows, Text.toLower (verdictWord r.rowResult) == w ]
        | w <- ["proved", "refuted", "unknown", "defect", "holds", "fails", "error", "refused"] ]
    ]
 where
  rowJson r =
    Aeson.object $
      [ "range" Aeson..= fmap prettySrcRange r.rowRange
      , "line" Aeson..= fmap (\rg -> rg.start.line) r.rowRange
      , "assertion" Aeson..= r.rowText
      , "verdict" Aeson..= Text.toLower (verdictWord r.rowResult)
      ]
      <> verdictFields r.rowResult
      <> maybe [] askedFields r.rowAsked
  verdictFields = \case
    Proved n skipped stopped ->
      [ "samplePointsChecked" Aeson..= n ]
      <> [ "detail" Aeson..= Text.intercalate "; " ns | let ns = proofCheckNotes skipped stopped, not (null ns) ]
    Refuted cex said ->
      [ "counterexample" Aeson..= Aeson.object [ Key.fromText n Aeson..= v | (n, v) <- cex ]
      , "detail" Aeson..= said ]
    Unknown why -> [ "detail" Aeson..= why ]
    Defect why -> [ "detail" Aeson..= why ]
    Evaluated _ what -> [ "detail" Aeson..= what ]
  askedFields a =
    [ "answeredBy" Aeson..= fmap fst a.askedBy
    , "noAnswerFrom" Aeson..= [ Aeson.object [ "solver" Aeson..= n, "reason" Aeson..= why ] | (n, why) <- a.askedNoAnswer ]
    ]
  solverJson s =
    [ Aeson.object [ "version" Aeson..= s.srFirst, "role" Aeson..= ("first" :: Text) ] ]
    <> case s.srSecond of
         Just (Right v) -> [ Aeson.object [ "version" Aeson..= v, "role" Aeson..= ("second" :: Text), "asked" Aeson..= s.srReached ] ]
         _ -> []

exitFor :: [Row] -> ExitCode
exitFor rows
  | has \case Defect _ -> True; _ -> False = ExitFailure 4
  | has \case Refuted _ _ -> True; _ -> False = ExitFailure 2
  -- an #ASSERT the evaluator itself found FALSE, or that raised, fails the
  -- file as a refutation does, so `l4 prove f && deploy` cannot pass it
  | has \case Evaluated o _ -> o `elem` [OFails, OError]; _ -> False = ExitFailure 2
  | has \case Unknown _ -> True; _ -> False = ExitFailure 3
  | otherwise = ExitSuccess
 where
  has p = any (p . (.rowResult)) rows
