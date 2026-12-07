{-# LANGUAGE PatternSynonyms #-}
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
module L4.Cli.Coverage
  ( CoverageOptions (..)
  , coverageOptionsParser
  , coverageCmd
  , coverageBound
  ) where

import Base
import qualified Base.Text as Text
import Control.Exception (AllocationLimitExceeded (..), Exception, evaluate, finally, throwIO, try)
import Data.Int (Int64)
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.Aeson.Key as Key
import qualified Data.ByteString.Lazy.Char8 as BSL8
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Options.Applicative hiding (style)
import System.Exit (ExitCode (..), exitWith)
import System.Mem (disableAllocationLimit, enableAllocationLimit, setAllocationCounter)
import System.Timeout (timeout)

import qualified LSP.Core.Shake as Shake
import qualified LSP.L4.Rules as Rules
import Language.LSP.Protocol.Types (normalizedFilePathToUri)

import L4.Analysis.Skeleton (SkelOptions (..), atomsOf, skeletonOf)
import qualified L4.Analysis.Skeleton as Skel
import L4.Annotation (emptyAnno, rangeOf)
import L4.Coverage.Rungs (rungsOf)
import L4.Evaluate.ValueLazy (Environment, NF (..), Value (..))
import L4.EvaluateLazy (EvalConfig (..), EvalDirectiveResult (..), EvalDirectiveValue (..), ReductionOutcome (..), execEvalExprInContextOfModule)
import L4.EvaluateLazy.Exceptions (Refusal (..), prettyEvalException)
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (extractConstructorFieldNames, prettyLayout, prettyLayoutNF)
import L4.Prove.Lower
import L4.Prove.Smt
import L4.Syntax
import qualified L4.TypeCheck as TC
import qualified L4.Viz.GuardedRows as GR

import L4.Cli.Common
import L4.Cli.Prove (Solver (..), lookForZ3)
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
    , "  1  the file does not type-check, --decision names no decision, or"
    , "     Z3_EXE names no file"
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
-- The engine
----------------------------------------------------------------------------

-- | More cover points than this is 2^n buckets too many to decide one by one.
atomLimit :: Int
atomLimit = 12

-- | At most this many candidate inputs per decision are evaluated.
candidateLimit :: Integer
candidateLimit = 4096

-- | At most this many witnesses per bucket, in candidate order. More than one,
-- because the candidates for a number include the literal a condition compares
-- with as well as one either side of it, and only a witness AT the literal
-- shows an edit from @>@ to @>=@.
perCombination :: Int
perCombination = 8

-- | After this many solver timeouts in one decision, the solver is not asked
-- about the rest of its buckets: 2^12 buckets at 10 s each is half a day.
-- After this many evaluations of a decision that ran past their budget, its
-- other witnesses are not evaluated, for the same reason.
givingUpAfter :: Int
givingUpAfter = 3

-- | What one evaluation may allocate, as well as its @--timeout@. Coverage
-- picks its own inputs, and at one of them a recursive rule can run with no
-- end: a countdown from @-1@ loops forever, and an accumulating helper from
-- @-1@ grows its numbers by gigabytes in seconds, long before the
-- evaluator's own backstop of a million frames. A thread cannot keep more
-- than it allocates, so this bounds the memory as well as the work, and,
-- unlike a time or a memory reading, gives up on the same evaluations on
-- every machine. The evaluations of the example corpus allocate a few MiB
-- each; a recursion of about 180,000 steps reaches the limit.
evalAllocationLimit :: Int64
evalAllocationLimit = 1024 * 1024 * 1024

data CoverEnv = CoverEnv
  { ceEval       :: EvalConfig
  , ceTc         :: Rules.TypeCheckResult
  , ceImportEnv  :: Environment
  , ceSolver     :: Maybe Solver
  , ceSecs       :: Int
  , ceAnswer     :: NF -> Text
  , ceSource     :: Maybe Text
  }

-- | One decision to cover.
data CoverTarget = CoverTarget
  { ctName    :: Resolved
  , ctParams  :: [(Resolved, Maybe (Type' Resolved))]
    -- ^ each parameter's binding occurrence, with its declared type
  , ctAppArgs :: [Resolved]
  , ctRungs   :: [Expr Resolved]
  }

data Level
  = LeafLevel
  | RungLevel Text
    -- ^ the rungs as written, and why the leaves could not be used
  deriving stock (Eq, Show)

data CoverPoint = CoverPoint
  { cpExpr  :: Expr Resolved
  , cpText  :: Text
  , cpRange :: Maybe SrcRange
  }

data Row = Row
  { rowArgsText   :: [Text]
  , rowAnswer     :: Answer
  , rowFromSolver :: Bool
  }
  deriving stock (Eq)

-- | What the decision gives at a witness.
data Answer
  = Answer Text
  | Raises Text
    -- ^ an error the rules raise there, such as a division by zero
  | Refuses Text
    -- ^ the rules REFUSE there, for this reason: a designed outcome
  | NoAnswer Text
    -- ^ the evaluation ran past its budget
  | NotEvaluated
    -- ^ not run: the decision had already run past its budget too often
  deriving stock (Eq)

data BucketStatus
  = Witnessed [Row]
  | Impossible
  | Undecided Text

data Bucket = Bucket
  { bkAssignment :: [Bool]
    -- ^ one truth value per cover point, in order
  , bkStatus     :: BucketStatus
  }

data Cover = Cover
  { cvLevel   :: Level
  , cvPoints  :: [CoverPoint]
  , cvBuckets :: [Bucket]
    -- ^ every combination, the first cover point varying fastest
  }

-- | Why an evaluation gave no value.
data EvalFailure
  = Raised Text
    -- ^ the rules raised an error (a division by zero, say)
  | RefusedWith Text
    -- ^ the rules gave a REFUSE, with this reason
  | Exhausted Text
    -- ^ it ran past its time or its allocation

-- | The conditions ran past their budget at a candidate: no bucket can be
-- told for that input, so the decision is not covered.
newtype ConditionsExhausted = ConditionsExhausted Text
  deriving stock (Show)
instance Exception ConditionsExhausted

-- | The two give-up counters of one decision.
data Spent = Spent
  { solverTimeouts :: IORef Int
  , evalsExhausted :: IORef Int
  }

-- | Cover one decision. 'Left' says why not even the rungs could be covered.
coverTarget :: CoverEnv -> CoverTarget -> IO (Either Text Cover)
coverTarget ce t = do
  r <- try (coverTargetWith ce t)
  pure case r of
    Left (ConditionsExhausted why) -> Left ("its conditions " <> why)
    Right (Left why)
      | Just what <- Text.stripPrefix "out of fragment: " why ->
          Left ("outside what coverage models: " <> what)
    Right c -> c

coverTargetWith :: CoverEnv -> CoverTarget -> IO (Either Text Cover)
coverTargetWith ce t = case traverse paramOf (zip t.ctParams (map Just t.ctAppArgs <> repeat Nothing)) of
  Nothing -> pure (Left "a parameter has no declared type")
  -- a body made of constants (a BOOLEAN decision that is just FALSE)
  Just _ | null leaves -> pure (Left noConditionReason)
  Just params -> do
    timeouts <- Spent <$> newIORef 0 <*> newIORef 0
    leaf <- leafLevel timeouts params
    case leaf of
      Right c -> pure (Right c)
      Left why -> rungLevel timeouts params why
 where
  tc = ce.ceTc
  deps = Rules.transitiveDependencies tc
  env = mkProveEnv (tc.module' : map (.module') deps) (tc.entityInfo <> foldMap (.entityInfo) deps)

  paramOf ((given, mty), mapp) = do
    ty <- mty
    let extra = [ a | Just a <- [mapp], getUnique a /= getUnique given ]
    pure (given : extra, ty)

  rungPoints = [ CoverPoint r (exprText ce.ceSource r) (rangeOf r) | r <- t.ctRungs ]

  rungLevel timeouts params why
    | length t.ctRungs > atomLimit =
        pure (Left (tshow (length t.ctRungs) <> " conditions, past the limit of " <> tshow atomLimit))
    | otherwise = case lowerAtoms env params t.ctRungs of
        Left w -> pure (Left w)
        Right space -> do
          r <- search timeouts params rungPoints space Nothing
          pure (fmap (Cover (RungLevel why) rungPoints) r)

  leafLevel timeouts params
    | length leaves > atomLimit =
        pure (Left (tshow (length leaves) <> " separate conditions, past the limit of " <> tshow atomLimit))
    | otherwise = case lowerAtoms env params (map (.cpExpr) leaves) of
        Left why -> pure (Left why)
        Right space -> do
          r <- search timeouts params leaves space (Just t.ctRungs)
          pure (fmap (Cover LeafLevel leaves) r)

  -- The leaves of the rungs joined by AND, read as the skeleton reads them, a
  -- condition used twice once. The AND is only a frame: the leaves are the
  -- same whatever joins the rungs.
  leaves =
    let joined = foldr1 (And emptyAnno) t.ctRungs
        skel = skeletonOf (SkelOptions False (nameToText (getOriginal t.ctName))) joined
        firstOfEach = nubOrdOn (.key) (map snd (atomsOf skel))
     in [ CoverPoint a.expr (exprText ce.ceSource a.expr) (rangeOf a.expr) | a <- firstOfEach ]

  -- 'Just rungs' is the leaf level's own precondition: every candidate whose
  -- rungs the evaluator decides must still have all its leaves decided, or
  -- the cross would lose an input the rung level keeps.
  search timeouts params pts space guardRungs = do
    let free = space.asSpace.obFree
        cands = samplePointsUpTo candidateLimit [ (fv, sampleValues space.asSpace fv.fvSort) | fv <- free ]
        vals = map (map snd) cands
        n = length pts
        exprs = map (.cpExpr) pts
    vectors <- atomVectors params exprs vals
    guarded <- case guardRungs of
      Nothing -> pure False
      Just rs -> do
        rv <- atomVectors params rs vals
        pure (or [ isJust r && isNothing l | (r, l) <- zip rv vectors ])
    -- where a condition raises, the decision may still answer, because an
    -- earlier one decided first (a BRANCH guard): no combination holds that
    -- input, and the solver, which needs every condition defined, would call
    -- its combination impossible
    lost <- if guarded then pure Nothing else answeredAtOne [ c | (c, Nothing) <- zip vals vectors ]
    if guarded
      then pure (Left "a condition raises or refuses at an input an earlier condition already decides (a guard), so splitting them would lose that input")
      else case lost of
       Just c -> pure (Left ("a condition raises or refuses at " <> inputsText params c
                             <> ", where the decision still answers (a guard decides first), so splitting them would lose that input"))
       Nothing -> do
        let witnessesOf = Map.map (take perCombination . reverse) $ Map.fromListWith (<>)
              [ (bs, [c]) | (c, Just bs) <- zip vals vectors ]
            combos = [ [ odd (k `div` (2 ^ i)) | i <- [0 .. n - 1] ] | k <- [0 .. (2 ^ n :: Integer) - 1] ]
        found <- for combos \bs -> case Map.lookup bs witnessesOf of
          Just argss -> pure (Right [ (args, False) | args <- argss ])
          Nothing -> fmap (map (, True)) <$> viaSolver timeouts params exprs space bs
        -- The decision's answers, every bucket's first witness before any
        -- bucket's second: when the give-up count is reached, each bucket
        -- has had its turn.
        let jobs = sortOn (\(i, j, _) -> (j, i))
              [ (i, j, args) | (i, Right ws) <- zip [0 :: Int ..] found, (j, (args, _)) <- zip [0 :: Int ..] ws ]
        answers <- Map.fromList <$> for jobs \(i, j, args) -> ((i, j),) <$> answerAt timeouts args
        pure $ Right
          [ Bucket bs case r of
              Left status -> status
              Right ws -> Witnessed
                [ Row { rowArgsText = map (oneLine . prettyLayout . exactValue) args
                      , rowAnswer = Map.findWithDefault NotEvaluated (i, j) answers
                      , rowFromSolver = fromSolver }
                | (j, (args, fromSolver)) <- zip [0 :: Int ..] ws ]
          | (i, (bs, r)) <- zip [0 :: Int ..] (zip combos found) ]

  -- The first candidate at which the decision does not raise: it answers,
  -- refuses, or runs past its budget, which may hide an answer.
  answeredAtOne = \case
    [] -> pure Nothing
    c : cs -> evalExpr (App emptyAnno t.ctName c) >>= \case
      Left (Raised _) -> answeredAtOne cs
      _ -> pure (Just c)

  -- The decision's answer at a witness. An error is an answer too: the bucket
  -- is reached, and what the rules do there is worth seeing.
  answerAt spent args = do
    given <- readIORef spent.evalsExhausted
    if given >= givingUpAfter
      then pure NotEvaluated
      else evalExpr (App emptyAnno t.ctName args) >>= \case
        Right nf -> pure (Answer (ce.ceAnswer nf))
        Left (Raised why) -> pure (Raises why)
        Left (RefusedWith why) -> pure (Refuses why)
        Left (Exhausted why) -> do
          modifyIORef' spent.evalsExhausted (+ 1)
          pure (NoAnswer why)

  -- A bucket no candidate realises: the solver says it is impossible, or gives
  -- a witness the evaluator must confirm ('Right'). Where the encoding reads
  -- a record cautiously ('asCautious'), its @unsat@ may rule out an input L4
  -- gives a value at, so the solver is asked again without definedness: only
  -- an @unsat@ there is impossible.
  viaSolver timeouts params exprs space bs = case ce.ceSolver of
    Nothing -> pure (Left (Undecided "no candidate realises it, and no SMT solver was found (install z3, or set Z3_EXE)"))
    Just solver -> do
      strict <- askSolver solver (space.asScript bs)
      case strict of
        Left status -> pure (Left status)
        Right Nothing
          | space.asCautious -> askSolver solver (space.asUnguarded bs) >>= \case
              Left status -> pure (Left status)
              Right Nothing -> pure (Left Impossible)
              Right (Just args) -> confirm args (Undecided "ruled out only by reading a record built with a field that may raise as raising whole, which L4 does not")
          | otherwise -> pure (Left Impossible)
        Right (Just args) -> confirm args (Undecided "the solver's witness does not realise this combination in L4 (a bug in l4 coverage; please report it)")
   where
    confirm args unconfirmed = do
      v <- atomVectors params exprs [args]
      pure if v == [Just bs] then Right [args] else Left unconfirmed
    -- 'Right Nothing' for @unsat@, 'Right (Just args)' for a model
    askSolver solver script = do
      spent <- readIORef timeouts.solverTimeouts
      if spent >= givingUpAfter
        then pure (Left (Undecided ("not asked: the solver already timed out on " <> tshow spent <> " combinations of this decision")))
        else do
          out <- solver.solverRun ce.ceSecs script
          case out of
            Left why -> do
              when ("timeout" `Text.isPrefixOf` why) (modifyIORef' timeouts.solverTimeouts (+ 1))
              pure (Left (Undecided ("the solver gave no answer: " <> why)))
            Right txt -> pure case parseSExprs txt of
              Right (answer : rest) -> case readCheckSat answer of
                Just CsUnsat -> Right Nothing
                Just CsSat | (SList pairs : _) <- rest ->
                  let values = Map.fromList [ (Text.dropAround (== '|') s, v) | SList [Atom s, v] <- pairs ]
                      lifted = for space.asSpace.obFree \fv ->
                        maybe (Left ("the solver gave no value for " <> fv.fvName)) (liftModelValue space.asSpace fv.fvSort)
                              (Map.lookup (Text.dropAround (== '|') fv.fvSymbol) values)
                   in either (Left . Undecided) (Right . Just) lifted
                _ -> Left (Undecided ("the solver said unknown" <> maybe "" ("; likely cause: " <>) space.asSpace.obNonLinear))
              _ -> Left (Undecided "the solver's output could not be read")

  -- Each candidate's values for the conditions, by the evaluator: 'Nothing'
  -- when one raises (or does not reduce to a BOOLEAN) there. Evaluated in
  -- batches, one module evaluation per batch, and one by one only when a batch
  -- gives no list of them. A candidate at which they run past their budget
  -- ends the decision's coverage ('ConditionsExhausted').
  atomVectors params atoms cands = concat <$> for (chunksOf 128 cands) \batch -> do
    r <- evalExpr (List emptyAnno [ bindAt params c (List emptyAnno atoms) | c <- batch ])
    case either (const Nothing) listOf r of
      Just rows | length rows == length batch -> pure (map boolsOf rows)
      _ -> for batch \c -> evalExpr (bindAt params c (List emptyAnno atoms)) >>= \case
        Right nf -> pure (boolsOf nf)
        Left (Raised _) -> pure Nothing
        Left (RefusedWith _) -> pure Nothing
        Left (Exhausted why) -> throwIO (ConditionsExhausted (why <> " at " <> inputsText params c))

  inputsText params vals =
    Text.intercalate ", "
      [ nameToText (getOriginal r) <> " = " <> oneLine (prettyLayout (exactValue v)) | ((r : _, _), v) <- zip params vals ]

  -- The parameters bound to a candidate's values, around an expression.
  bindAt params vals body =
    LetIn emptyAnno
      [ LocalDecide emptyAnno
          (MkDecide emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing)
                    (MkAppForm emptyAnno r [] Nothing) v)
      | ((rs, _), v) <- zip params vals, r <- rs ]
      body

  -- One evaluation, within its time and its allocation. The result is forced
  -- inside both, so no work escapes them.
  evalExpr e = do
    res <- try $ withAllocationLimit evalAllocationLimit $ timeout (ce.ceSecs * 1000000) $
      execEvalExprInContextOfModule ce.ceEval tc.entityInfo e (ce.ceImportEnv, tc.module') >>= evaluate . force
    pure case res of
      Left AllocationLimitExceeded ->
        Left (Exhausted "it ran past the 1 GiB an evaluation may allocate (a recursion with no end?)")
      Right Nothing -> Left (Exhausted ("it did not finish within " <> tshow ce.ceSecs <> "s"))
      Right (Just Nothing) -> Left (Raised "the evaluator gave no result")
      Right (Just (Just d)) -> case d.result of
        Reduction (Reduced nf) -> Right nf
        Reduction (ReducedErrored exc) -> Left (Raised (clipText 120 (oneLine (Text.unlines (prettyEvalException exc)))))
        Reduction (ReducedRefused why) -> Left (RefusedWith (clipText 120 (oneLine why.message)))
        Assertion _ -> Left (Raised "the evaluator gave an assertion's result")

  listOf = \case
    MkNF v -> spine v
    Omitted -> Nothing
  spine = \case
    ValNil -> Just []
    ValCons hd (MkNF tl) -> (hd :) <$> spine tl
    _ -> Nothing
  boolsOf nf = listOf nf >>= traverse \case
    MkNF (ValBool b) -> Just b
    _ -> Nothing

-- | Run with this thread's allocation limited to so many bytes; past it, the
-- thread gets 'AllocationLimitExceeded'.
withAllocationLimit :: Int64 -> IO a -> IO a
withAllocationLimit bytes act = do
  setAllocationCounter bytes
  enableAllocationLimit
  act `finally` disableAllocationLimit

chunksOf :: Int -> [a] -> [[a]]
chunksOf _ [] = []
chunksOf k xs = let (a, b) = splitAt k xs in a : chunksOf k b

-- | A condition in its author's words where the source can be read, as
-- printed where not.
exprText :: Maybe Text -> Expr Resolved -> Text
exprText source e = oneLine (fromMaybe (prettyLayout e) (source >>= \src -> writtenText src e))

----------------------------------------------------------------------------
-- The command
----------------------------------------------------------------------------

data Outcome
  = Covered Cover
  | NotCovered Text

data Entry = Entry
  { enName   :: Text
  , enRange  :: Maybe SrcRange
  , enParams :: [Text]
  , enUnread :: [Text]
    -- ^ the inputs no cover point mentions: they are tried at one value, so
    -- the answer can vary with them where the report shows one
  , enResult :: Outcome
  }

coverageCmd :: CoverageOptions -> IO ()
coverageCmd opts = do
  -- safe mode: FETCH and POST make no request (a decision that reaches one
  -- is not covered, but the file's own directives are evaluated too)
  evalConfig <- (\c -> c { safeMode = True }) <$> makeEvalConfig opts.covFixedNow
  style <- if opts.covJson then pure plainStyle else resolveStyle opts.covColor
  (errs, diags, res) <- runOneshotWithDiagnostics evalConfig opts.covFile \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    mtc <- Shake.use Rules.SuccessfulTypeCheck uri
    -- the imports of a file that did not check cannot be asked for: the rule
    -- behind them fails, and takes the run with it
    case mtc of
      Just tc | tc.success -> do
        imports <- Rules.dependencyImports uri
        deps <- catMaybes <$> Shake.uses Rules.GetLazyEvaluationDependenciesFile (map (.moduleUri) imports)
        pure (mtc, mconcat (map fst deps))
      _ -> pure (mtc, mempty)
  case res of
    (Just tc, importEnv) | tc.success && not (hasBlockingError diags) -> do
      let targets = decideTargets tc
          wanted = opts.covDecisions
          known n = any (\(m, _, _) -> n == m || n == stripBackticks m) targets
          unknown = [ n | n <- wanted, not (known n) ]
      unless (null unknown) $ do
        Text.hPutStrLn stderr ("l4 coverage: no decision named " <> Text.intercalate ", " unknown <> " in " <> Text.pack opts.covFile)
        exitWith (ExitFailure 1)
      let chosen = [ t | t@(n, _, _) <- targets, null wanted || n `elem` wanted || stripBackticks n `elem` wanted ]
      msolver <- lookForZ3 >>= \case
        Left why -> do
          Text.hPutStrLn stderr ("l4 coverage: " <> why)
          exitWith (ExitFailure 1)
        Right found -> pure found
      source <- readSource opts.covFile
      let fields = extractConstructorFieldNames tc.entityInfo
          ce = CoverEnv
            { ceEval = evalConfig
            , ceTc = tc, ceImportEnv = importEnv
            , ceSolver = msolver, ceSecs = opts.covTimeout
            , ceAnswer = \nf -> oneLine (Text.strip (prettyLayoutNF fields nf))
            , ceSource = source }
      entries <- for chosen \(name, rng, mt) -> case mt of
        Left why -> pure (Entry name rng [] [] (NotCovered why))
        Right (params, target) -> do
          r <- coverTarget ce target
          pure (Entry name rng params (either (const []) (unreadBy target) r) (either NotCovered Covered r))
      let (silent, shown) = partitionEntries (null wanted) entries
          solverVersion = fmap (.solverVersion) msolver
      if opts.covJson
        then BSL8.putStrLn (Aeson.encode (reportJson opts solverVersion (length silent) shown))
        else Text.putStr (Text.unlines (renderReport style opts solverVersion (length silent) shown))
      exitWith (statusOf shown)
    _ -> do
      putDiagnostics errs
      Text.hPutStrLn stderr ("l4 coverage: " <> Text.pack opts.covFile <> " could not be checked, so nothing was covered")
      exitWith (ExitFailure 1)

-- | The inputs of a target that none of a cover's points mentions.
unreadBy :: CoverTarget -> Cover -> [Text]
unreadBy t c =
  [ nameToText (getOriginal n) | (n, _) <- t.ctParams, not (Set.member (getUnique n) mentioned) ]
 where
  mentioned = Set.fromList [ getUnique r | p <- c.cvPoints, r <- toList p.cpExpr ]

-- | Without @--decision@, a decision with no condition to branch on is not
-- listed one by one (a file's arithmetic helpers would drown the report); it
-- is counted. A decision named by @--decision@ is always listed.
partitionEntries :: Bool -> [Entry] -> ([Entry], [Entry])
partitionEntries unfiltered es
  | unfiltered = partition isNoCondition es
  | otherwise = ([], es)
 where
  isNoCondition e = case e.enResult of
    NotCovered why -> why == noConditionReason
    _ -> False

noConditionReason :: Text
noConditionReason = "it branches on no condition"

-- | Every top-level DECIDE of the module, by name, with what covering it needs
-- or why it cannot be covered.
decideTargets :: Rules.TypeCheckResult -> [(Text, Maybe SrcRange, Either Text ([Text], CoverTarget))]
decideTargets tc =
  [ (prettyLayout (getOriginal fnRes), rangeOf d, build d)
  | d@(MkDecide _ _ (MkAppForm _ fnRes _ _) _) <- foldTopLevelDecides (: []) tc.module' ]
 where
  mods = tc.module' : map (.module') (Rules.transitiveDependencies tc)
  assumeUniques = Set.fromList
    [ getUnique n | m <- mods, MkAssume _ _ (MkAppForm _ n _ _) _ <- _foldNodeType (: []) m :: [Assume Resolved] ]
  bodies = Map.fromList
    [ (getUnique fn, body) | m <- mods, MkDecide _ _ (MkAppForm _ fn _ _) body <- foldTopLevelDecides (: []) m ]
  refsOf = Map.map (\body -> Set.fromList (map getUnique (toList body))) bodies
  reaches seen [] = seen
  reaches seen (u : us)
    | Set.member u seen = reaches seen us
    | otherwise = reaches (Set.insert u seen) (Set.toList (Map.findWithDefault Set.empty u refsOf) <> us)
  reached fn = reaches Set.empty [getUnique fn]
  readsAssume fn = not (Set.null (Set.intersection assumeUniques (reached fn)))
  performsIO fn = any (\u -> maybe False GR.hasEffectfulNode (Map.lookup u bodies)) (Set.toList (reached fn))

  build (MkDecide _ (MkTypeSig _ (MkGivenSig _ givens) mGiveth) (MkAppForm _ fnRes appArgs _) body) =
    case rungsOf (isBoolean mGiveth) body of
      -- under a WHERE or LET, a BRANCH or IF is not covered (its conditions
      -- can read the local definitions); a body that branches on nothing
      -- there is like any other
      Nothing
        | Just (_ : _) <- rungsOf False (unwrapped body) ->
            Left "it branches under a WHERE or LET, which coverage looks inside only for a BOOLEAN decision"
        | otherwise -> Left noConditionReason
      Just [] -> Left noConditionReason
      Just rungs
        | readsAssume fnRes -> Left "it reads an ASSUME, which a witness input cannot supply"
        | performsIO fnRes -> Left "it performs I/O (FETCH or POST), which coverage does not run"
        | otherwise -> Right
            ( [ nameToText (getOriginal n) | MkOptionallyTypedName _ n _ <- givens ]
            , CoverTarget
                { ctName = fnRes
                , ctParams = [ (n, ty) | MkOptionallyTypedName _ n ty <- givens ]
                , ctAppArgs = appArgs, ctRungs = rungs } )
  isBoolean = \case
    Just (MkGivethSig _ (TyApp _ r [])) -> getUnique r == TC.booleanUnique
    _ -> False
  unwrapped = \case
    Where _ e _ -> unwrapped e
    LetIn _ _ e -> unwrapped e
    e -> e

----------------------------------------------------------------------------
-- Status
----------------------------------------------------------------------------

statusOf :: [Entry] -> ExitCode
statusOf es
  | any hasUndecided covers = ExitFailure 2
  | any coarse es = ExitFailure 3
  -- a run that covered nothing is not a complete one
  | null covers = ExitFailure 3
  | otherwise = ExitSuccess
 where
  covers = [ c | Entry { enResult = Covered c } <- es ]
  coarse e = case e.enResult of
    NotCovered _ -> True
    Covered c -> c.cvLevel /= LeafLevel

hasUndecided :: Cover -> Bool
hasUndecided c = or [ True | Bucket _ (Undecided _) <- c.cvBuckets ]

----------------------------------------------------------------------------
-- The text report
----------------------------------------------------------------------------

-- | Impossible buckets are listed in full only with @--all@: a nine-band rate
-- table has hundreds of them, and they are one claim, not hundreds.
impossibleShown :: Int
impossibleShown = 8

renderReport :: Style -> CoverageOptions -> Maybe Text -> Int -> [Entry] -> [Text]
renderReport style opts solver silent es =
  [ bold style "l4 coverage" <> "  " <> Text.pack opts.covFile, "" ]
    <> intercalate [""] (map (renderEntry style opts) covered)
    <> [ "" | not (null covered) ]
    <> notCoveredBlock
    <> [ "  " <> summaryLine style silent es ]
    <> map (("  " <>) . dim style) notes
 where
  covered = [ e | e@Entry { enResult = Covered _ } <- es ]
  skipped = [ (e, why) | e@Entry { enResult = NotCovered why } <- es ]
  -- one line each, names aligned, so a file of many skipped decisions stays
  -- short
  notCoveredBlock
    | null skipped = []
    | otherwise =
        ("  " <> yellow style "not covered" <> ":")
          : [ "    " <> padRight nameWidth (bold style e.enName <> at e) <> "  " <> why | (e, why) <- skipped ]
          <> [""]
  at e = maybe "" (\r -> dim style ("  " <> tshow r.start.line <> ":" <> tshow r.start.column)) e.enRange
  nameWidth = min 48 (maximum (0 : [ Text.length e.enName + maybe 0 (\r -> 2 + Text.length (tshow r.start.line <> ":" <> tshow r.start.column)) e.enRange | (e, _) <- skipped ]))
  notes =
    [ countOf silent "decision" <> " with no condition to branch on not listed" | silent > 0 ]
      <> [ "solver: " <> fromMaybe "none found (install z3, or set Z3_EXE)" solver ]

renderEntry :: Style -> CoverageOptions -> Entry -> [Text]
renderEntry style opts e = case e.enResult of
  NotCovered _ -> []
  Covered c ->
    [ "  " <> bold style e.enName <> at <> dim style ("  " <> bucketSummary c) ]
      <> [ "    " <> yellow style "covered by its conditions as written: " <> why | RungLevel why <- [c.cvLevel] ]
      <> [ "    " <> yellow style "not read by any condition, so tried at one value: " <> Text.intercalate ", " e.enUnread
         | not (null e.enUnread) ]
      <> [ "    " <> dim style (padRight idWidth (pointId i)) <> "  " <> p.cpText
           <> maybe "" (\r -> dim style ("  " <> tshow r.start.line <> ":" <> tshow r.start.column)) p.cpRange
         | (i, p) <- zip [1 :: Int ..] c.cvPoints ]
      <> [ "    " <> dim style (Text.unwords [ padRight idWidth (pointId i) | i <- [1 .. length c.cvPoints] ]) ]
      <> concatMap (bucketLines style opts shownInputs idWidth) (shownBuckets opts c)
      <> omitted style opts c
 where
  at = maybe "" (\r -> dim style ("  " <> tshow r.start.line <> ":" <> tshow r.start.column)) e.enRange
  idWidth = case e.enResult of
    Covered c -> Text.length (pointId (length c.cvPoints))
    _ -> 2
  -- an input that is itself a cover point is in the T/F columns already, so
  -- a witness does not repeat it
  shownInputs = case e.enResult of
    Covered c ->
      let pointTexts = Set.fromList [ stripBackticks p.cpText | p <- c.cvPoints ]
       in [ if Set.member n pointTexts then Nothing else Just n | n <- e.enParams ]
    _ -> map Just e.enParams

pointId :: Int -> Text
pointId i = "c" <> tshow i

bucketSummary :: Cover -> Text
bucketSummary c =
  countOf (length c.cvBuckets) "bucket" <> ": " <> tshow w <> " witnessed, " <> tshow i <> " impossible"
    <> (if u == 0 then "" else ", " <> tshow u <> " undecided")
    <> (if e == 0 then "" else ", " <> tshow e <> " with an error")
    <> (if n == 0 then "" else ", " <> tshow n <> " with no answer")
 where
  ss = [ b.bkStatus | b <- c.cvBuckets ]
  w = length [ () | Witnessed _ <- ss ]
  i = length [ () | Impossible <- ss ]
  u = length [ () | Undecided _ <- ss ]
  e = length (filter givesError ss)
  n = length (filter givesNoAnswer ss)

-- | A witnessed bucket where the decision raises an error at some witness.
givesError :: BucketStatus -> Bool
givesError = \case
  Witnessed rows -> any (\r -> case r.rowAnswer of Raises _ -> True; _ -> False) rows
  _ -> False

-- | A witnessed bucket where the evaluation ran past its budget at some
-- witness.
givesNoAnswer :: BucketStatus -> Bool
givesNoAnswer = \case
  Witnessed rows -> any (\r -> case r.rowAnswer of NoAnswer _ -> True; _ -> False) rows
  _ -> False

-- | An answer in a list of differing ones: an error is one, whatever it says.
answerKey :: Row -> Text
answerKey r = case r.rowAnswer of
  Answer a -> a
  Raises _ -> "an error"
  Refuses _ -> "a refusal"
  NoAnswer _ -> "no answer"
  NotEvaluated -> "not evaluated"

shownBuckets :: CoverageOptions -> Cover -> [Bucket]
shownBuckets opts c = [ b | b <- sorted, keep b ]
 where
  sorted = sortOn (map not . (.bkAssignment)) c.cvBuckets
  impossibles = [ b.bkAssignment | b <- sorted, Impossible <- [b.bkStatus] ]
  kept = Set.fromList (take impossibleShown impossibles)
  keep b = case b.bkStatus of
    Impossible -> opts.covAll || Set.member b.bkAssignment kept
    _ -> True

omitted :: Style -> CoverageOptions -> Cover -> [Text]
omitted style opts c
  | opts.covAll || n <= impossibleShown = []
  | otherwise = [ "    " <> dim style ("... and " <> tshow (n - impossibleShown) <> " more impossible (--all lists them)") ]
 where
  n = length [ () | Bucket _ Impossible <- c.cvBuckets ]

bucketLines :: Style -> CoverageOptions -> [Maybe Text] -> Int -> Bucket -> [Text]
bucketLines style opts params idWidth b = case b.bkStatus of
  Impossible ->
    [ row <> dim style "impossible" ]
  Undecided why ->
    [ row <> yellow style "UNDECIDED" <> "   " <> dim style why ]
  Witnessed rows -> case distinct (map answerKey ran) of
    [_] ->
      (row <> green style "witnessed" <> "   " <> shown (head' ran) <> extra (length rows))
        : [ indent <> shown r | opts.covAll, r <- rows, r /= head' ran ]
    answers ->
      (row <> green style "witnessed" <> "   " <> yellow style ("answers differ: " <> Text.intercalate ", " (map (clipText 24) (take 3 answers))
         <> (if length answers > 3 then ", ..." else "")))
        : [ indent <> shown r | r <- if opts.covAll then rows else firstOfEach ran ]
   where
    -- a witness that was not run says nothing about the answers, unless
    -- none was
    ran = case [ r | r <- rows, r.rowAnswer /= NotEvaluated ] of
      [] -> rows
      rs -> rs
 where
  -- the witness, then what the decision gives there
  shown r = case witnessText r of
    "" -> gives r
    w -> w <> "  " <> gives r
  gives r = case r.rowAnswer of
    NotEvaluated -> dim style "not evaluated (the decision ran past its budget too often)"
    Answer a -> dim style "gives " <> a
    Raises e -> dim style "gives " <> red style ("an error: " <> e)
    Refuses why -> dim style "gives " <> cyan style ("a refusal: " <> why)
    NoAnswer why -> dim style "gives " <> yellow style ("no answer: " <> why)
  row = "    " <> Text.unwords [ padRight idWidth (if x then green style "T" else red style "F") | x <- b.bkAssignment ] <> "   "
  indent = Text.replicate (4 + length b.bkAssignment * (idWidth + 1) - 1 + 3 + Text.length "witnessed" + 3) " "
  extra n = if n > 1 && not opts.covAll then dim style ("  (+" <> tshow (n - 1) <> " more)") else ""
  distinct = foldr (\x acc -> x : filter (/= x) acc) []
  firstOfEach rs = take 3 [ r | (k, r) <- zip [0 :: Int ..] rs, answerKey r `notElem` map answerKey (take k rs) ]
  head' = \case
    (r : _) -> r
    [] -> Row [] (Answer "") False
  witnessText r =
    Text.intercalate ", " [ n <> " = " <> v | (Just n, v) <- zip (params <> repeat (Just "_")) r.rowArgsText ]
      <> (if r.rowFromSolver then dim style " (found by the solver)" else "")

summaryLine :: Style -> Int -> [Entry] -> Text
summaryLine style _ es
  | null covers = bold style "nothing covered" <> notCovered
  | otherwise =
      bold style (countOf (length covers) "decision" <> " covered") <> ": "
        <> Text.intercalate ", "
             ( [ countOf buckets "bucket" ]
               <> [ green style (tshow witnessed <> " witnessed") ]
               <> [ tshow impossible <> " impossible" | impossible > 0 ]
               <> [ yellow style (tshow undecided <> " undecided") | undecided > 0 ]
               <> [ red style (tshow errors <> " with an error") | errors > 0 ]
               <> [ yellow style (tshow noAnswers <> " with no answer") | noAnswers > 0 ]
               <> [ yellow style (tshow rung <> " by conditions as written") | rung > 0 ] )
        <> notCovered
 where
  covers = [ c | Entry { enResult = Covered c } <- es ]
  statuses = [ b.bkStatus | c <- covers, b <- c.cvBuckets ]
  buckets = length statuses
  witnessed = length [ () | Witnessed _ <- statuses ]
  impossible = length [ () | Impossible <- statuses ]
  undecided = length [ () | Undecided _ <- statuses ]
  errors = length (filter givesError statuses)
  noAnswers = length (filter givesNoAnswer statuses)
  rung = length [ () | c <- covers, c.cvLevel /= LeafLevel ]
  notCovered = case [ e | e@Entry { enResult = NotCovered _ } <- es ] of
    [] -> ""
    ns -> "; " <> yellow style (countOf (length ns) "decision" <> " not covered")

----------------------------------------------------------------------------
-- JSON
----------------------------------------------------------------------------

reportJson :: CoverageOptions -> Maybe Text -> Int -> [Entry] -> Aeson.Value
reportJson opts solver silent es = Aeson.object
  [ "file" .= opts.covFile
  , "ok" .= (statusOf es == ExitSuccess)
  , "solver" .= solver
  , "decisions" .= map entryJson es
  , "withoutCondition" .= silent
  ]

entryJson :: Entry -> Aeson.Value
entryJson e = case e.enResult of
  NotCovered why -> Aeson.object
    [ "name" .= e.enName, "line" .= fmap (\r -> r.start.line) e.enRange, "covered" .= False, "why" .= why ]
  Covered c -> Aeson.object
    [ "name" .= e.enName
    , "line" .= fmap (\r -> r.start.line) e.enRange
    , "covered" .= True
    , "level" .= (case c.cvLevel of LeafLevel -> "leaf" :: Text; RungLevel _ -> "rung")
    , "levelReason" .= (case c.cvLevel of LeafLevel -> Nothing; RungLevel why -> Just why)
    , "inputs" .= e.enParams
    , "inputsNoConditionReads" .= e.enUnread
    , "coverPoints" .=
        [ Aeson.object
            [ "id" .= pointId i, "text" .= p.cpText
            , "at" .= fmap (\r -> Aeson.object ["line" .= r.start.line, "column" .= r.start.column]) p.cpRange ]
        | (i, p) <- zip [1 :: Int ..] c.cvPoints ]
    , "buckets" .= [ bucketJson e.enParams b | b <- sortOn (map not . (.bkAssignment)) c.cvBuckets ]
    ]

bucketJson :: [Text] -> Bucket -> Aeson.Value
bucketJson params b = Aeson.object (("assignment" .= b.bkAssignment) : case b.bkStatus of
  Impossible -> [ "status" .= ("impossible" :: Text) ]
  Undecided why -> [ "status" .= ("undecided" :: Text), "why" .= why ]
  Witnessed rows ->
    [ "status" .= ("witnessed" :: Text)
    , "witnesses" .=
        [ Aeson.object
            [ "inputs" .= Aeson.object [ Key.fromText n .= v | (n, v) <- zip params r.rowArgsText ]
            , "answer" .= case r.rowAnswer of Answer a -> Just a; _ -> Nothing
            , "error" .= case r.rowAnswer of Raises e -> Just e; _ -> Nothing
            , "refusal" .= case r.rowAnswer of Refuses why -> Just why; _ -> Nothing
            , "noAnswer" .= case r.rowAnswer of NoAnswer why -> Just why; _ -> Nothing
            , "evaluated" .= (r.rowAnswer /= NotEvaluated)
            , "foundBySolver" .= r.rowFromSolver ]
        | r <- rows ]
    ])

-- | Strip the backticks L4 uses to quote identifiers containing spaces.
stripBackticks :: Text -> Text
stripBackticks t = fromMaybe t (Text.stripPrefix "`" t >>= Text.stripSuffix "`")

tshow :: Show a => a -> Text
tshow = Text.pack . show

-- | At most @limit@ points of the product of the candidate sets: all of it
-- when it is that small, otherwise a deterministic spread across it.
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
