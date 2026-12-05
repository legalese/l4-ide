{-# LANGUAGE PatternSynonyms #-}
-- | @l4 prove FILE@ — decide, with an SMT solver, the @#ASSERT@s the evaluator
-- cannot.
--
-- An @#ASSERT@ that reads an @ASSUME@ is a statement about every value of it,
-- so evaluation, which needs a value, cannot decide it. This command lowers
-- each such assertion to SMT-LIB2 ("L4.Prove.Lower"), asks a solver whether
-- its negation has a solution, and reports one of three verdicts:
--
-- [@proved@] the negation is unsatisfiable: the assertion holds for every
--   value of what it reads, within the fragment.
-- [@refuted@] the solver found values at which it does not hold, and the
--   evaluator, run at those values, agrees.
-- [@unknown@] with its reason: out of fragment, a timeout, or the solver's own
--   @unknown@.
--
-- and, outside the three, @DEFECT@: the solver and the evaluator disagree.
-- That is a bug in this command, and it is reported as one rather than
-- resolved in either oracle's favour: on @sat@, a model at which the evaluator
-- says the assertion holds; on @unsat@, a sample point at which it does not.
--
-- The solver is a subprocess reading SMT-LIB2 text, never a library:
-- @Z3_EXE@ if set, else @z3@ on @PATH@. A missing solver is a named failure,
-- because the verdicts were the thing asked for. Where z3 gives no answer (a
-- timeout, a failure to start, or its own @unknown@), cvc5 is given the same
-- script, if it is installed: @CVC5_EXE@ if set, else @cvc5@ on @PATH@.
-- @--solver@ chooses the solvers and their order.
--
-- Carved from @unstable@. What differs: an obligation is an @#ASSERT@ that
-- reads an @ASSUME@ (main's evaluator reports one as stuck on it), as there are
-- no section @GIVEN@s here; there are no evaluation budgets, so every
-- evaluator check runs under the @--timeout@; and the report is the one the
-- other analysis commands share ("L4.Cli.Style").
module L4.Cli.Prove
  ( ProveOptions (..)
  , proveOptionsParser
  , proveCmd
  , proveBound
  , samplePointsUpTo
  , Solver (..)
  , findZ3
  , lookForZ3
  ) where

import Base
import qualified Base.Text as Text
import Control.Exception (IOException, try)
import Data.Char (isAlphaNum)
import Data.Either (isRight)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.ByteString.Lazy.Char8 as BSL8
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Options.Applicative hiding (style)
import System.Directory (createDirectoryIfMissing, doesFileExist, findExecutable)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath (takeBaseName, (</>))
import System.Process (readProcessWithExitCode)
import System.Timeout (timeout)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.Annotation (rangeOf)
import L4.Evaluate.ValueLazy (Environment, NF (..))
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
import qualified L4.Prove.Safety as Safety
import L4.Prove.Smt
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
    , "  Only an #ASSERT the evaluator cannot decide goes to the solver: one that"
    , "  reads an ASSUME, and so says something about every value of it. Every"
    , "  other #ASSERT is listed with the evaluator's own answer (holds, fails,"
    , "  error, refused) and is not proved again."
    , ""
    , "  proved   no value of what it reads makes it FALSE or makes it RAISE"
    , "           (a division by zero, say), within the fragment below. The"
    , "           evaluator then spot-checks the proof at up to 64 points."
    , "  refuted  the solver found values where it fails, and the evaluator,"
    , "           run at those values, agrees; they are shown."
    , "  unknown  out of the fragment, a timeout, or the solver's own unknown."
    , "  DEFECT   the solver and the evaluator disagree: a bug in l4 prove,"
    , "           not a fact about the rules. Please report it."
    , ""
    , "  The fragment: BOOLEAN, NUMBER (exact rationals), records and"
    , "  enumerations, IF / BRANCH / CONSIDER, arithmetic and comparisons,"
    , "  ROUND / FLOOR / CEILING, and calls to other DECIDEs, which are"
    , "  unfolded. STRING, DATE, LIST, MAYBE, recursion, lambdas,"
    , "  transcendental functions and regulative rules are refused by name."
    , "  The #ASSERTs of imported files and #ASSERT REFUSED are not attempted."
    , ""
    , "SOLVERS"
    , ""
    , "  z3 (Z3_EXE, else z3 on PATH) is asked first. Where it gives no answer,"
    , "  cvc5 (CVC5_EXE, else cvc5 on PATH) is asked the same question, if it"
    , "  is installed. --solver chooses the solvers and their order; a solver"
    , "  it names must be found. Each solver, and each evaluator check, gets"
    , "  --timeout seconds."
    , ""
    , "EXIT STATUS"
    , ""
    , "  0  every obligation proved, and no #ASSERT failed"
    , "  1  the file, an option or a solver could not be used"
    , "  2  an obligation refuted, or an #ASSERT that fails or raises"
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
       <> help "Give each solver, and each evaluator check, this long per obligation"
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

-- | How each solver is told to read SMT-LIB2 on standard input.
-- @--dag-thresh=0@ makes cvc5 print each model value in full: by default it
-- abbreviates a part that occurs twice with @let@, which 'liftModelValue'
-- does not read.
kindArgs :: SolverKind -> [String]
kindArgs = \case
  Z3 -> ["-smt2", "-in"]
  Cvc5 -> ["--lang=smt2", "--dag-thresh=0"]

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
    _ -> Right <$> findExecutable (Text.unpack (kindName k))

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
            -- the exit status is not read: z3 exits 1 after a right unsat,
            -- for the get-value that follows it, and what a solver that
            -- crashed or refused the script printed is read as any reply is
            -- ('readReply'), strictly from the first solver
            Just (Right (_, out', _)) -> Right (Text.pack out')
      }

-- | @Z3_EXE@ first (a path that does not exist is a hard failure), then @z3@
-- on @PATH@.
findZ3 :: IO (Either Text Solver)
findZ3 = locateSolver Z3 >>= \case
  Left why -> pure (Left why)
  Right Nothing -> pure (Left "no SMT solver found: install z3, or set Z3_EXE to its path")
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
    -- cannot be asked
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
              Nothing -> pure (Left "not installed")
              Just exe -> openSolver Cvc5 exe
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
                                 <> " was found: install it, or set " <> kindEnv k <> " to its path"))
    Right (Just exe) -> openSolver k exe

-- | A solver named twice in @--solver@'s list.
twiceNamed :: [SolverKind] -> Maybe SolverKind
twiceNamed ks = listToMaybe [ k | (k, n) <- [ (k, length (filter (== k) ks)) | k <- nub ks ], n > 1 ]

----------------------------------------------------------------------------
-- Results
----------------------------------------------------------------------------

data Verdict
  = Proved Int                  -- ^ sample points the evaluator agreed at
  | Refuted [(Text, Text)] Text -- ^ the counterexample, and what the evaluator said there
  | Unknown Text
  | Defect Text
  | Evaluated Outcome Text      -- ^ not an obligation: the evaluator's own answer, and its message

-- | What the evaluator said about an @#ASSERT@ it could decide.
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
    -- behind them fails, and takes the run with it
    case mtc of
      Just tc | tc.success -> do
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
  Just (Assertion Holds) -> Left (Evaluated OHolds "the evaluator found it TRUE")
  Just (Assertion Fails) -> Left (Evaluated OFails "the evaluator found it FALSE")
  Just (Assertion a@(FailsBecause _)) -> Left (Evaluated OFails (oneLine (prettyAssertionOutcome a)))
  -- a refusal is a designed outcome, exit 0, as under `l4 run`
  Just (Assertion (Refused r)) -> Left (Evaluated ORefused (oneLine (Text.unlines (prettyRefusal r))))
  -- Stuck on an ASSUME: the evaluator is waiting for an input, which is the
  -- question this command answers.
  Just (Assertion (Errored (UserEvalException (Stuck _))))
    | null reads' -> Left (Unknown "the evaluator could not decide it, and it reads no ASSUME of this file")
    | otherwise -> lowerChecked
  -- Any other error is the evaluator's answer, whatever the assertion reads,
  -- so it is not re-proved.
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
  -- rather than report the replay's failure as a defect.
  importedBinders ob =
    [ "out of fragment: `" <> fv.fvName <> "` is an ASSUME of an imported file"
    | fv <- ob.obFree, fv.fvUnique.moduleUri /= entryUri ]
  -- The safety analysis's clauses are side conditions where the lowering
  -- already encodes them as definedness (division, MODULO, a CONSIDER with no
  -- matching branch, and the TOTAL a caller inherits from one), and named
  -- refusals otherwise.
  refusalsIn ob =
    [ "out of fragment (" <> i.safClause <> "): " <> i.safDetail
    | u <- Set.toList ob.obReached
    , i <- Map.findWithDefault [] u safety
    , i.safClause `notElem` ["L1", "L3", "L4", "TOTAL"]
    ]

-- | 'Safety.analyzeSafety' over this module, with the checker's own
-- exhaustiveness warnings.
safetyIssues :: Rules.TypeCheckResult -> Map Unique [Safety.SafetyIssue]
safetyIssues tc =
  Safety.analyzeSafety
    Safety.MkSafetyInput
      { Safety.siMissingRanges =
          [ r | w@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternMatchesMissing _)) _) <- tc.infos
              , Just r <- [rangeOf w] ]
      , Safety.siClauseMatrixRanges =
          [ r | w@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternClausesMissing {})) _) <- tc.infos
              , Just r <- [rangeOf w] ]
      , Safety.siNonexhaustive = Set.empty
      , Safety.siEnumFields = Map.empty
      , Safety.siComponentTypes = Map.empty
      , Safety.siSubst = tc.substitution
      , Safety.siUri = uri
      }
    (Safety.buildCallGraph decides (_foldNodeType (: []) tc.module') [])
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
  | Unreadable Text    -- ^ output that cannot be read: a defect
  | GotUnsat
  | GotSat [SExpr]     -- ^ the @get-value@ pairs

-- | Read a solver's output. The first solver asked is read strictly: output
-- it cannot read is a defect. A solver asked second is asked only because the
-- first gave no answer, so output from it that cannot be read is no answer
-- either; only its first expressions need parse, since what follows an
-- @unsat@ is the error a solver prints for the script's @get-value@.
readReply :: Bool -> Obligation -> Either Text Text -> Reply
readReply strict ob = \case
  Left why -> NoAnswer why
  Right txt ->
    let (exprs, stopped) = parseSExprsPrefix txt
        unreadable why later
          | strict = Unreadable why
          | otherwise = NoAnswer ("could not read its output: " <> later)
        shown = clipText 300 (oneLine txt)
    in case (stopped, exprs) of
      (Just perr, _) | strict -> Unreadable ("could not read the solver's output (" <> perr <> "): " <> shown)
      (_, answer : rest) -> case readCheckSat answer of
        Just CsUnsat -> GotUnsat
        Just CsUnknown -> NoAnswer (maybe "the solver said unknown" ("the solver said unknown; likely cause: " <>) ob.obNonLinear)
        Just CsSat -> case rest of
          (SList pairs : _) -> GotSat pairs
          _ -> unreadable ("the solver said sat but gave no values: " <> shown) ("it said sat but gave no values: " <> shown)
        Nothing -> unreadable ("unexpected solver output: " <> shown) shown
      (Nothing, []) -> unreadable "the solver printed nothing" "it printed nothing"
      (Just perr, []) -> unreadable perr ("(" <> perr <> ") " <> shown)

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
        pure case r of
          EvFalse -> Refuted shown "the evaluator agrees: the assertion is FALSE there"
          EvRaised msg -> Refuted shown ("the evaluator agrees: the assertion raises there: " <> msg)
          EvTrue -> Defect ("the solver says the assertion fails at " <> showBinding shown
                            <> ", but the evaluator says it holds there")
          EvOther what -> Defect ("the solver says the assertion fails at " <> showBinding shown
                                  <> ", but the evaluator " <> what)
          EvStopped msg -> Unknown ("the solver says the assertion fails at " <> showBinding shown
                                    <> ", but the evaluator " <> msg)

  -- unsat: the encoding says the assertion holds everywhere, so the evaluator
  -- must say TRUE at every point it is asked about. A point where it does not
  -- is an over-constrained encoding, which would otherwise prove everything.
  sampleCheck = do
    let points = samplePoints [ (fv, proofSampleValues ob fv.fvSort) | fv <- ob.obFree ]
    bad <- firstBad Nothing points
    pure case bad of
      Nothing -> Proved (length points)
      Just (shown, Right what) -> Defect ("the solver proved it, but at " <> showBinding shown <> " the evaluator " <> what)
      Just (shown, Left msg) -> Unknown ("the solver proved it, but at " <> showBinding shown <> " the evaluator " <> msg)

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

  -- Bind each ASSUME to its value by replacing it with a definition of the
  -- same name, then evaluate the assertion's expression once against that
  -- module. Main has no evaluation budgets, so the check is bounded by time.
  evalAt binding = do
    let byUnique = Map.fromList [ (fv.fvUnique, x) | (fv, x) <- binding ]
    mres <- timeout (opts.proveTimeout * 1000000)
      (execEvalExprInContextOfModule evalConfig tc.entityInfo e (importEnv, bindAssumes byUnique tc.module'))
    pure case mres of
      Nothing -> EvStopped ("did not finish within " <> tshow opts.proveTimeout <> "s")
      Just Nothing -> EvOther "returned no result"
      Just (Just d) -> case d.result of
        Reduction (Reduced (MkNF (ValBool True))) -> EvTrue
        Reduction (Reduced (MkNF (ValBool False))) -> EvFalse
        Reduction (Reduced _) -> EvOther "returned a value that is not BOOLEAN"
        Reduction (ReducedErrored (UserEvalException (Stuck _))) ->
          EvOther "still cannot decide it there, so the lowering missed an input"
        Reduction (ReducedErrored exc) -> EvRaised (oneLine (Text.unlines (prettyEvalException exc)))
        Reduction (ReducedRefused r) -> EvOther ("refuses there: " <> oneLine (Text.unlines (prettyRefusal r)))
        Assertion _ -> EvOther "returned an assertion outcome for an expression"

-- | Replace each ASSUME whose unique is bound with a DECIDE of the same name
-- whose body is the value, in every section of the module.
bindAssumes :: Map Unique (Expr Resolved) -> Module Resolved -> Module Resolved
bindAssumes byUnique (MkModule ann uri sec) = MkModule ann uri (goSection sec)
 where
  goSection (MkSection a n aka decls) = MkSection a n aka (map goDecl decls)
  goDecl = \case
    Assume a (MkAssume a' sig appForm@(MkAppForm _ r _ _) _)
      | Just x <- Map.lookup (getUnique r) byUnique -> Decide a (MkDecide a' sig appForm x)
    Section a s -> Section a (goSection s)
    other -> other

-- | What the evaluator said at one point. 'EvStopped' is a timeout, which is
-- not an answer about the assertion.
data EvalAt = EvTrue | EvFalse | EvRaised Text | EvOther Text | EvStopped Text

-- | The proof check's points: all of the product when it is at most 64;
-- otherwise first one point per position of the longest sample list, each
-- variable taking its own k-th value (so every sample value of every variable
-- appears at least once, the fractions that 'proofSampleValues' puts first
-- among them), then a deterministic spread, up to 64 in all.
samplePoints :: [(FreeVar, [Expr Resolved])] -> [[(FreeVar, Expr Resolved)]]
samplePoints vars
  | any (null . snd) vars = []
  | product [ toInteger (length xs) | (_, xs) <- vars ] <= 64 = samplePointsUpTo 64 vars
  | otherwise = take 64 (nubOrdOn key (diagonal <> samplePointsUpTo 64 vars))
 where
  diagonal =
    [ [ (fv, xs !! (k `mod` length xs)) | (fv, xs) <- vars ]
    | k <- [0 .. maximum [ length xs | (_, xs) <- vars ] - 1] ]
  key = map (prettyLayout . snd)

-- | At most @limit@ points of the product of the sample sets: all of it when
-- it is that small, otherwise a deterministic spread across it.
samplePointsUpTo :: Integer -> [(a, [Expr Resolved])] -> [[(a, Expr Resolved)]]
samplePointsUpTo limit vars
  | any (null . snd) vars = []
  | total <= limit = [ pick (mixedRadix k) | k <- [0 .. total - 1] ]
  | otherwise = nubOrdOn (map (prettyLayout . snd)) [ pick (spread k) | k <- [0 .. limit - 1] ]
 where
  sizes = [ toInteger (length xs) | (_, xs) <- vars ]
  total = product sizes
  pick ixs = [ (fv, xs !! fromInteger i) | ((fv, xs), i) <- zip vars ixs ]
  mixedRadix k = snd (mapAccumL (\q n -> (q `div` n, q `mod` n)) k sizes)
  spread k = [ (k * 7919 + toInteger j * 104729 + (k * k * 31)) `mod` n | (j, n) <- zip [0 :: Int ..] sizes ]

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
  pure (SolverReport chain.chFirst.solverVersion secondSolver reached)

-- | The verdict word of a row, as both reports name it.
verdictWord :: Verdict -> Text
verdictWord = \case
  Proved _ -> "proved"
  Refuted _ _ -> "refuted"
  Unknown _ -> "unknown"
  Defect _ -> "DEFECT"
  Evaluated o _ -> case o of
    OHolds -> "holds"
    OFails -> "fails"
    OError -> "error"
    ORefused -> "refused"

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
    Proved _ -> bold style . green style
    Refuted _ _ -> bold style . red style
    Unknown _ -> yellow style
    Defect _ -> bold style . magenta style
    Evaluated o _ -> case o of
      OHolds -> green style
      OFails -> red style
      OError -> red style
      ORefused -> cyan style

  details = \case
    Proved _ -> []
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
      [ lead v by said <> " after " <> Text.intercalate "; " [ n <> " gave no answer (" <> why <> ")" | (n, why) <- gaveUp ] ]
    (_ : later, Nothing) -> [ n <> " gave no answer either: " <> why | (n, why) <- later ]
  lead v by said = case v of
    Proved _ -> "proved by " <> by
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
          Just (Right v) -> [ "second solver: " <> v <> ", asked about " <> countOf s.srReached "obligation" <> " the first gave no answer to" ]
          Just (Left why) -> [ "second solver: cvc5 " <> why <> ", so " <> countOf s.srReached "obligation" <> " stayed unanswered" ]
          Nothing -> []

  proved = count \case Proved _ -> True; _ -> False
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
    Proved n -> [ "samplePointsChecked" Aeson..= n ]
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
