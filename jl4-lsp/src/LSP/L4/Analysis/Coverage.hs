{-# LANGUAGE PatternSynonyms #-}
-- | The buckets of every decision of a file, with a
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
-- What the solver is told nothing about (see "L4.Prove.Lower") may have any
-- value to it. So a bucket it calls impossible is, whatever that value is; and
-- where its input is not confirmed, that value may be why, and the report says
-- what it depends on.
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
-- This module is the engine and its two reports, JSON and text, shared by
-- @l4 coverage@ and the language server's @l4/coverage@ request.
module LSP.L4.Analysis.Coverage
  ( CoverageConfig (..)
  , defaultCoverageConfig
  , CoverageInputs (..)
  , CoverageReport (..)
  , coverModule
  , unknownCoverDecisions
  , coverageStatus
  , coverageJson
  , coverageText
  ) where

import Base
import Control.Applicative ((<|>))
import Data.Functor ((<&>))
import qualified Base.Text as Text
import Control.Exception (AllocationLimitExceeded (..), Exception, evaluate, finally, throwIO, try)
import Data.Int (Int64)
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.Aeson.Key as Key
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Exit (ExitCode (..))
import System.Mem (disableAllocationLimit, enableAllocationLimit, setAllocationCounter)
import System.Timeout (timeout)

import qualified LSP.L4.Rules as Rules

import L4.Analysis.Skeleton (SkelOptions (..), atomsOf, skeletonOf)
import qualified L4.Analysis.Skeleton as Skel
import L4.Annotation (emptyAnno, rangeOf)
import L4.Coverage.Rungs (Rung (..), inScope, rungsOf)
import L4.Evaluate.ValueLazy (NF (..), Value (..))
import L4.EvaluateLazy (EvalConfig (..), EvalDirectiveResult (..), EvalDirectiveValue (..), ReductionOutcome (..), execEvalExprInContextOfModule)
import L4.EvaluateLazy.Exceptions (Refusal (..), prettyEvalException)
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (extractConstructorFieldNames, prettyLayout, prettyLayoutNF)
import L4.Prove.Lower
import L4.Prove.Smt
import L4.Prove.Values
import L4.Syntax
import qualified L4.TypeCheck as TC
import qualified L4.Viz.GuardedRows as GR

import LSP.L4.Analysis.Load
import LSP.L4.Analysis.Reason
import LSP.L4.Analysis.Report
import LSP.L4.Analysis.Solver (Solver (..))

----------------------------------------------------------------------------
-- Configuration, inputs and a run
----------------------------------------------------------------------------

data CoverageConfig = CoverageConfig
  { decisions :: [Text]
    -- ^ the decisions to cover, by name; every DECIDE that branches on a
    -- condition when empty
  , showAll   :: Bool
    -- ^ list every witness of every bucket, and every impossible bucket
  , timeout   :: Int
    -- ^ seconds for each solver call and each evaluation
  , depth     :: Int
    -- ^ how often a rule that calls itself is written out for the solver
  , surface   :: Surface
  }

defaultCoverageConfig :: Surface -> CoverageConfig
defaultCoverageConfig s = CoverageConfig
  { decisions = []
  , showAll = False
  , timeout = 10
  , depth = defaultDepth
  , surface = s
  }

-- | What a run reads: the file as loaded, the evaluator's configuration (safe
-- mode is the caller's to set), the solver if one was found, and the text that
-- was checked.
data CoverageInputs = CoverageInputs
  { evalConfig :: EvalConfig
  , loaded     :: Loaded
  , solver     :: Maybe Solver
  , source     :: Maybe Text
  }

data CoverageReport = CoverageReport
  { config           :: CoverageConfig
  , solverVersion    :: Maybe Text
  , withoutCondition :: Int
    -- ^ decisions with no condition to branch on, counted, not listed
  , entries          :: [Entry]
  , leftOut          :: [LeftOut]
  }

-- | The names the configuration asks for that name no decision of the module,
-- those left out included.
unknownCoverDecisions :: CoverageConfig -> Loaded -> [Text]
unknownCoverDecisions cfg loaded = [ n | n <- cfg.decisions, not (any (isCalled n) names) ]
 where
  names = map ruleName (rulesOf loaded.checked) <> map (.name) loaded.leftOut

isCalled :: Text -> Text -> Bool
isCalled n m = n == m || n == stripBackticks m

ruleName :: Rule -> Text
ruleName r = prettyLayout (getOriginal r.called)

-- | Cover the decisions the configuration asks for.
coverModule :: CoverageConfig -> CoverageInputs -> IO CoverageReport
coverModule cfg inp = do
  let tc = inp.loaded.checked
      wanted = cfg.decisions
      fields = extractConstructorFieldNames tc.entityInfo
      program = programOf tc
      ce = CoverEnv
        { ceConfig = cfg
        , ceInputs = inp
        , ceProgram = program
        , ceAnswer = \nf -> oneLine (Text.strip (prettyLayoutNF fields nf)) }
  es <- for [ r | r <- rulesOf tc, null wanted || any (`isCalled` ruleName r) wanted ] \r -> do
    result <- case targetOf cfg program r of
      Left why -> pure (NotCovered why)
      Right rungs -> either NotCovered Covered <$> coverTarget ce (CoverTarget r rungs)
    pure (Entry (ruleName r) r.range (map (inputName . fst) r.inputs) result)
  let (silent, shown) = partitionEntries (null wanted) es
  pure CoverageReport
    { config = cfg
    , solverVersion = fmap (.solverVersion) inp.solver
    , withoutCondition = length silent
    , entries = shown
    , leftOut = inp.loaded.leftOut
    }

inputName :: Input -> Text
inputName i = maybe "?" (nameToText . getOriginal) (listToMaybe i.inNames)

-- | What a rule branches on, or every reason it cannot be covered.
targetOf :: CoverageConfig -> ProveEnv -> Rule -> Either [Reason] [Rung]
targetOf cfg program r
  | null rungs = Left [noCondition]
  | not (null why) = Left why
  | otherwise = Right rungs
 where
  rungs = rungsOf returnsBoolean r.body
  returnsBoolean = case r.returns of
    Just (TyApp _ t []) -> getUnique t == TC.booleanUnique
    _ -> False
  why =
    [ Reason ("it reads the ASSUME " <> Text.intercalate ", " [ "`" <> n <> "`" | n <- assumed ] <> ", which an input cannot supply") Nothing
        "make it a GIVEN of the rule"
    | not (null assumed) ]
    <> [ Reason "it performs I/O (FETCH or POST), which coverage does not run" Nothing "pass what is fetched in as a GIVEN" | performsIO ]
    <> [ Reason ("its input `" <> inputName i <> "` has no type") Nothing "write its type in the GIVEN" | (i, Nothing) <- r.inputs ]
    <> [ Reason (tshow (length rungs) <> " conditions, past the limit of " <> tshow atomLimit) Nothing
           "give some of them a rule of their own, and cover each" | length rungs > atomLimit ]
  assumed = nubOrd [ maybe "?" nameOfAssume (Map.lookup u program.peAssumes) | u <- assumesReadBy program r.body ]
  nameOfAssume (MkAssume _ _ (MkAppForm _ n _ _) _) = nameToText (getOriginal n)
  performsIO = any GR.hasEffectfulNode (reachedBodies program r)
  _ = cfg

-- | The bodies of a rule and of every rule it reads, directly or not.
reachedBodies :: ProveEnv -> Rule -> [Expr Resolved]
reachedBodies program r = go (Set.singleton (getUnique r.called)) [r.body]
 where
  go _ [] = []
  go seen (b : bs) =
    let new = nubOrd [ u | x <- toList b, let u = getUnique x, not (Set.member u seen), Map.member u program.peDecides ]
     in b : go (seen <> Set.fromList new) (bs <> [ e | u <- new, Just (MkDecide _ _ _ e) <- [Map.lookup u program.peDecides] ])

-- | 1 when part of the file has an error, whatever the rest came to; else 0
-- when every decision is covered at leaf level and every bucket decided;
-- 2 when some bucket is undecided; 3 when none is, but some decision is
-- covered only by its conditions as written, or not at all, or nothing was.
coverageStatus :: CoverageReport -> ExitCode
coverageStatus r
  | not (null r.leftOut) = ExitFailure 1
  | otherwise = statusOf r.entries

coverageJson :: Text -> CoverageReport -> Aeson.Value
coverageJson file r = reportJson file r

coverageText :: Style -> Text -> CoverageReport -> Text
coverageText style file r =
  Text.unlines (renderReport style file r)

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
  { ceConfig  :: CoverageConfig
  , ceInputs  :: CoverageInputs
  , ceProgram :: ProveEnv
  , ceAnswer  :: NF -> Text
  }

-- | One decision to cover, and what it branches on.
data CoverTarget = CoverTarget
  { ctRule  :: Rule
  , ctRungs :: [Rung]
  }

data Level
  = LeafLevel
  | RungLevel Text
    -- ^ the rungs as written, and why the leaves could not be used
  deriving stock (Eq, Show)

data CoverPoint = CoverPoint
  { cpExpr  :: Expr Resolved
    -- ^ with the local definitions around it
  , cpReads :: Set Unique
    -- ^ the names it mentions, itself or through those definitions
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
  , cvOpen    :: [Reason]
    -- ^ what the undecided ones depend on that no solver can work out
  , cvIgnored :: [(Text, Text)]
    -- ^ fields of the inputs that the solver is told nothing of and nothing
    -- here reads
  , cvUnread  :: [Text]
    -- ^ the inputs no cover point mentions: they are tried at one value, so
    -- the answer can vary with them where the report shows one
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
coverTarget :: CoverEnv -> CoverTarget -> IO (Either [Reason] Cover)
coverTarget ce t = try (coverTargetWith ce t) <&> \case
  Left (ConditionsExhausted why) -> Left [Reason ("its conditions " <> why) Nothing ("raise " <> ce.ceConfig.surface.option "timeout")]
  Right c -> c

coverTargetWith :: CoverEnv -> CoverTarget -> IO (Either [Reason] Cover)
coverTargetWith ce t
  -- a body made of constants
  | null leaves = pure (Left [noCondition])
  | otherwise = do
      spent <- Spent <$> newIORef 0 <*> newIORef 0
      level LeafLevel spent leaves (Just rungPoints) >>= \case
        Left (Just why) -> level (RungLevel why) spent rungPoints Nothing <&> first (maybe [] (\w -> [Reason w Nothing ""]))
        Left Nothing -> pure (Left [])
        Right c -> pure (Right c)
 where
  tc = ce.ceInputs.loaded.checked
  source = ce.ceInputs.source
  secs = ce.ceConfig.timeout
  params = map fst t.ctRule.inputs

  pointOf r e = CoverPoint (inScope r e) (namesRead r e) (maybe (exprText source e) patternText r.matches) (rangeOf e <|> (r.matches >>= rangeOf . snd))
  patternText (scrut, p) = exprText source scrut <> " IS " <> oneLine (prettyLayout p)
  namesRead r e = go Set.empty (map getUnique (toList e))
   where
    go seen [] = seen
    go seen (u : us)
      | Set.member u seen = go seen us
      | otherwise = go (Set.insert u seen) (maybe [] (map getUnique . toList) (Map.lookup u locals) <> us)
    locals = Map.fromList [ (getUnique n, b) | ds <- r.scope, LocalDecide _ (MkDecide _ _ (MkAppForm _ n _ _) b) <- ds ]
  rungPoints = [ pointOf r r.condition | r <- t.ctRungs ]

  -- The leaves of the rungs, read as the skeleton reads them, a condition used
  -- twice once.
  leaves = map snd . nubOrdOn fst $ concat
    [ case r.matches of
        Just _ -> [ (Left (prettyLayout r.condition), pointOf r r.condition) ]
        Nothing -> [ (Right a.key, pointOf r a.expr) | a <- map snd (atomsOf (skeletonOf (SkelOptions False (ruleName t.ctRule <> tshow i)) r.condition)) ]
    | (i, r) <- zip [0 :: Int ..] t.ctRungs ]

  level :: Level -> Spent -> [CoverPoint] -> Maybe [CoverPoint] -> IO (Either (Maybe Text) Cover)
  level lv spent pts guardRungs
    | length pts > atomLimit =
        pure (Left (Just (tshow (length pts) <> " separate conditions, past the limit of " <> tshow atomLimit)))
    | otherwise = case lowerAtoms ce.ceProgram ce.ceConfig.depth params (nameToText (getOriginal t.ctRule.called)) (map (.cpExpr) pts) of
        Left why -> pure (Left (Just why))
        Right space -> search spent pts space guardRungs <&> \case
          Left why -> Left (Just why)
          Right buckets -> Right Cover
            { cvLevel = lv
            , cvPoints = pts
            , cvBuckets = buckets
            , cvOpen = if any (\b -> case b.bkStatus of Undecided _ -> True; _ -> False) buckets then gapReasons ce.ceConfig.surface ce.ceConfig.depth space.asSpace else []
            , cvIgnored = space.asSpace.obIgnored
            , cvUnread = [ inputName i | i <- params, not (any (`Set.member` foldMap (.cpReads) pts) (map getUnique i.inNames)) ] }

  -- 'Just rungs' is the leaf level's own precondition: every candidate whose
  -- rungs the evaluator decides must still have all its leaves decided, or
  -- the cross would lose an input the rung level keeps.
  search spent pts space guardRungs = do
    let cands = samplePointsUpTo candidateLimit [ (fv, sampleValues space.asSpace fv.fvSort) | fv <- space.asSpace.obFree ]
        vals = map (map snd) cands
        n = length pts
        exprs = map (.cpExpr) pts
    vectors <- atomVectors exprs vals
    guarded <- case guardRungs of
      Nothing -> pure False
      Just rs -> do
        rv <- atomVectors (map (.cpExpr) rs) vals
        pure (or [ isJust r && isNothing l | (r, l) <- zip rv vectors ])
    -- where a condition raises, the decision may still answer, because an
    -- earlier one decided first (a BRANCH guard): no combination holds that
    -- input, and the solver, which needs every condition defined, would call
    -- its combination impossible
    lost <- if guarded then pure Nothing else answeredAtOne [ c | (c, Nothing) <- zip vals vectors ]
    if guarded
      then pure (Left "a condition raises or refuses at an input an earlier condition already decides (a guard), so splitting them would lose that input")
      else case lost of
       Just c -> pure (Left ("a condition raises or refuses at " <> inputsText c
                             <> ", where the decision still answers (a guard decides first), so splitting them would lose that input"))
       Nothing -> do
        let witnessesOf = Map.map (take perCombination . reverse) $ Map.fromListWith (<>)
              [ (bs, [c]) | (c, Just bs) <- zip vals vectors ]
            combos = [ [ odd (k `div` (2 ^ i)) | i <- [0 .. n - 1] ] | k <- [0 .. (2 ^ n :: Integer) - 1] ]
        solved <- viaSolver spent exprs space [ bs | bs <- combos, not (Map.member bs witnessesOf) ]
        let found = [ case Map.lookup bs witnessesOf of
                        Just argss -> Right [ (args, False) | args <- argss ]
                        Nothing -> map (, True) <$> Map.findWithDefault (Left (Undecided "not asked")) bs solved
                    | bs <- combos ]
        -- The decision's answers, every bucket's first witness before any
        -- bucket's second: when the give-up count is reached, each bucket
        -- has had its turn.
            jobs = sortOn (\(i, j, _) -> (j, i))
              [ (i, j, args) | (i, Right ws) <- zip [0 :: Int ..] found, (j, (args, _)) <- zip [0 :: Int ..] ws ]
        answers <- Map.fromList <$> for jobs \(i, j, args) -> ((i, j),) <$> answerAt spent args
        pure $ Right
          [ Bucket bs case r of
              Left status -> status
              Right ws -> Witnessed
                [ Row { rowArgsText = map showValue args
                      , rowAnswer = Map.findWithDefault NotEvaluated (i, j) answers
                      , rowFromSolver = fromSolver }
                | (j, (args, fromSolver)) <- zip [0 :: Int ..] ws ]
          | (i, (bs, r)) <- zip [0 :: Int ..] (zip combos found) ]

  -- The first candidate at which the decision does not raise: it answers,
  -- refuses, or runs past its budget, which may hide an answer.
  answeredAtOne = \case
    [] -> pure Nothing
    c : cs -> evalExpr (App emptyAnno t.ctRule.called c) >>= \case
      Left (Raised _) -> answeredAtOne cs
      _ -> pure (Just c)

  -- The decision's answer at a witness. An error is an answer too: the bucket
  -- is reached, and what the rules do there is worth seeing.
  answerAt spent args = do
    given <- readIORef spent.evalsExhausted
    if given >= givingUpAfter
      then pure NotEvaluated
      else evalExpr (App emptyAnno t.ctRule.called args) >>= \case
        Right nf -> pure (Answer (ce.ceAnswer nf))
        Left (Raised why) -> pure (Raises why)
        Left (RefusedWith why) -> pure (Refuses why)
        Left (Exhausted why) -> do
          modifyIORef' spent.evalsExhausted (+ 1)
          pure (NoAnswer why)

  -- The buckets no candidate realises: the solver says one is impossible, or
  -- gives a witness the evaluator must confirm ('Right'). Where the encoding
  -- reads a value cautiously ('obCautious'), its @unsat@ may rule out an input
  -- L4 gives a value at, so the solver is asked again without definedness: only
  -- an @unsat@ there is impossible.
  viaSolver _ _ _ [] = pure Map.empty
  viaSolver spent exprs space combos = case ce.ceInputs.solver of
    Nothing -> pure (Map.fromList [ (bs, Left (Undecided "no candidate realises it, and no SMT solver was found (install z3, or set Z3_EXE)")) | bs <- combos ])
    Just solver -> do
      strict <- askAll solver True combos
      loose <- if space.asSpace.obCautious then askAll solver False [ bs | (bs, NoInput) <- strict ] else pure []
      let models = [ (bs, args) | (bs, Input' args) <- strict <> loose ]
      confirmed <- atomVectors exprs (map snd models)
      let reached = Map.fromList [ (bs, args) | ((bs, args), Just v) <- zip models confirmed, v == bs ]
          again = Map.fromList loose
      pure $ Map.fromList
        [ (bs, ) case (Map.lookup bs reached, answer, Map.lookup bs again) of
            (Just args, _, _) -> Right [args]
            (_, Unsure why, _) -> Left (Undecided why)
            (_, NoInput, Just (Unsure why)) -> Left (Undecided why)
            (_, NoInput, Just (Input' _)) -> Left (Undecided "ruled out only by reading a value built with a part that may raise as raising whole, which L4 does not")
            (_, NoInput, _) -> Left Impossible
            (_, Input' _, _)
              | null space.asSpace.obGaps -> Left (Undecided "the solver's witness does not realise this combination in L4 (a bug in l4 coverage; please report it)")
              | otherwise -> Left (Undecided "whether an input realises it depends on what no solver can work out")
        | (bs, answer) <- strict ]
   where
    -- All of them in a few scripts, since starting a solver takes longer than
    -- most of these questions do; and one by one those it had no answer to.
    askAll solver strict bss = fmap concat $ for (chunksOf 64 bss) \chunk -> do
      out <- if length chunk == 1 then pure (Left "") else solver.solverRun secs (script strict chunk)
      let together = either (const []) repliesIn out
      for (zip chunk (map Just together <> repeat Nothing)) \(bs, reply) -> (bs,) <$> case reply of
        Just r | not (isUnsure r) -> pure r
        _ -> askOne solver strict bs
    askOne solver strict bs = do
      times <- readIORef spent.solverTimeouts
      if times >= givingUpAfter
        then pure (Unsure ("not asked: the solver already timed out on " <> tshow times <> " combinations of this decision"))
        else solver.solverRun secs (script strict [bs]) >>= \case
          Left why -> do
            when ("timeout" `Text.isPrefixOf` why) (modifyIORef' spent.solverTimeouts (+ 1))
            pure (Unsure ("the solver gave no answer: " <> why))
          Right txt -> pure (fromMaybe (Unsure "the solver's output could not be read") (listToMaybe (repliesIn txt)))
    isUnsure = \case Unsure _ -> True; _ -> False
    script strict bss = preamble <> renderScript (concat [ [SList [Atom "push", Atom "1"]] <> space.asScript strict bs <> [SList [Atom "pop", Atom "1"]] | bs <- bss ])
    preamble = renderScript space.asSpace.obPreamble
    -- each answer is followed by the values, or by the error of asking for
    -- them where there are none
    repliesIn txt = go (either (const []) id (parseSExprs txt))
     where
      go = \case
        answer : rest | Just r <- readCheckSat answer -> case (r, rest) of
          (CsSat, SList pairs : more) -> either Unsure Input' (valuesIn pairs) : go more
          (CsUnsat, more) -> NoInput : go (dropError more)
          (CsUnknown, more) -> Unsure ("the solver said unknown" <> maybe "" ("; likely cause: " <>) space.asSpace.obNonLinear) : go (dropError more)
          _ -> []
        _ -> []
    dropError = \case
      SList (Atom "error" : _) : more -> more
      more -> more
    valuesIn pairs =
      let values = Map.fromList [ (Text.dropAround (== '|') s, v) | SList [Atom s, v] <- pairs ]
       in for space.asSpace.obFree \fv ->
            maybe (Left ("the solver gave no value for " <> fv.fvName)) (liftModelValue space.asSpace fv.fvSort)
                  (Map.lookup (Text.dropAround (== '|') fv.fvSymbol) values)

  -- Each candidate's values for the conditions, by the evaluator: 'Nothing'
  -- when one raises (or does not reduce to a BOOLEAN) there. Evaluated in
  -- batches, one module evaluation per batch, and one by one only when a batch
  -- gives no list of them. A candidate at which they run past their budget
  -- ends the decision's coverage ('ConditionsExhausted').
  atomVectors atoms cands = concat <$> for (chunksOf 128 cands) \batch -> do
    r <- evalExpr (List emptyAnno [ bindAt c (List emptyAnno atoms) | c <- batch ])
    case either (const Nothing) listOf r of
      Just rows | length rows == length batch -> pure (map boolsOf rows)
      _ -> for batch \c -> evalExpr (bindAt c (List emptyAnno atoms)) >>= \case
        Right nf -> pure (boolsOf nf)
        Left (Raised _) -> pure Nothing
        Left (RefusedWith _) -> pure Nothing
        Left (Exhausted why) -> throwIO (ConditionsExhausted (why <> " at " <> inputsText c))

  inputsText vals = Text.intercalate ", " [ inputName i <> " = " <> showValue v | (i, v) <- zip params vals ]

  -- The parameters bound to a candidate's values, around an expression.
  bindAt vals body =
    LetIn emptyAnno
      [ LocalDecide emptyAnno
          (MkDecide emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing)
                    (MkAppForm emptyAnno r [] Nothing) v)
      | (i, v) <- zip params vals, r <- i.inNames ]
      body

  -- One evaluation, within its time and its allocation. The result is forced
  -- inside both, so no work escapes them.
  evalExpr e = do
    res <- try $ withAllocationLimit evalAllocationLimit $ timeout (secs * 1000000) $ crashSaid $
      execEvalExprInContextOfModule ce.ceInputs.evalConfig tc.entityInfo e (ce.ceInputs.loaded.importEnv, tc.module') >>= evaluate . force
    pure case res of
      Left AllocationLimitExceeded ->
        Left (Exhausted "it ran past the 1 GiB an evaluation may allocate (a recursion with no end?)")
      Right Nothing -> Left (Exhausted ("it did not finish within " <> tshow secs <> "s"))
      Right (Just (Left crash)) -> Left (Raised ("the evaluator " <> crash))
      Right (Just (Right Nothing)) -> Left (Raised "the evaluator gave no result")
      Right (Just (Right (Just d))) -> case d.result of
        Reduction (Reduced nf) -> Right nf
        Reduction (ReducedErrored exc) -> Left (Raised (clipText 120 (oneLine (Text.unlines (prettyEvalException exc)))))
        Reduction (ReducedRefused why)
          | Just ty <- readsNoValue why.message -> Left (RefusedWith ("it reads a value of the type " <> ty <> ", which there is no way to try"))
          | otherwise -> Left (RefusedWith (clipText 120 (oneLine why.message)))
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

-- | What a solver says of one bucket.
data Reply
  = NoInput
  | Input' [Expr Resolved]
  | Unsure Text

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
-- Results
----------------------------------------------------------------------------

data Outcome
  = Covered Cover
  | NotCovered [Reason]

data Entry = Entry
  { enName   :: Text
  , enRange  :: Maybe SrcRange
  , enParams :: [Text]
  , enResult :: Outcome
  }

-- | Without @--decision@, a decision with no condition to branch on is not
-- listed one by one (a file's arithmetic helpers would drown the report); it
-- is counted. A decision named by @--decision@ is always listed.
partitionEntries :: Bool -> [Entry] -> ([Entry], [Entry])
partitionEntries unfiltered es
  | unfiltered = partition isNoCondition es
  | otherwise = ([], es)
 where
  isNoCondition e = case e.enResult of
    NotCovered why -> why == [noCondition]
    _ -> False

noCondition :: Reason
noCondition = Reason "it branches on no condition" Nothing ""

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

renderReport :: Style -> Text -> CoverageReport -> [Text]
renderReport style file r =
  [ line | cfg.surface.heading, line <- [ bold style "l4 coverage" <> "  " <> file, "" ] ]
    <> map ("  " <>) (leftOutLines style r.leftOut)
    <> [ "" | not (null r.leftOut) ]
    <> intercalate [""] (map (renderEntry style cfg) covered)
    <> [ "" | not (null covered) ]
    <> notCoveredBlock
    <> [ "  " <> summaryLine style es ]
    <> map (("  " <>) . dim style) notes
 where
  cfg = r.config
  es = r.entries
  silent = r.withoutCondition
  covered = [ e | e@Entry { enResult = Covered _ } <- es ]
  skipped = [ (e, why) | e@Entry { enResult = NotCovered why } <- es ]
  -- one line each, names aligned, so a file of many skipped decisions stays
  -- short
  notCoveredBlock
    | null skipped = []
    | otherwise =
        ("  " <> yellow style "not covered" <> ":")
          : concat
              [ [ "    " <> padRight nameWidth label <> "  " <> reasonLine w | (label, w) <- zip ((bold style e.enName <> at e) : repeat "") why ]
              | (e, why) <- skipped ]
          <> [""]
  reasonLine w = w.what <> (if Text.null w.advice then "" else dim style (": " <> w.advice))
  at e = maybe "" (\rg -> dim style ("  " <> tshow rg.start.line <> ":" <> tshow rg.start.column)) e.enRange
  nameWidth = min 48 (maximum (0 : [ Text.length e.enName + maybe 0 (\rg -> 2 + Text.length (tshow rg.start.line <> ":" <> tshow rg.start.column)) e.enRange | (e, _) <- skipped ]))
  notes =
    [ countOf silent "decision" <> " with no condition to branch on not listed" | silent > 0 ]
      <> maybe [] (: []) (ignoredNote (nubOrd [ f | Entry { enResult = Covered c } <- es, f <- c.cvIgnored ]))
      <> [ "solver: " <> fromMaybe "none found (install z3, or set Z3_EXE)" r.solverVersion ]

renderEntry :: Style -> CoverageConfig -> Entry -> [Text]
renderEntry style cfg e = case e.enResult of
  NotCovered _ -> []
  Covered c ->
    [ "  " <> bold style e.enName <> at <> dim style ("  " <> bucketSummary c) ]
      <> [ "    " <> yellow style "covered by its conditions as written: " <> why | RungLevel why <- [c.cvLevel] ]
      <> [ "    " <> yellow style "not read by any condition, so tried at one value: " <> Text.intercalate ", " c.cvUnread
         | not (null c.cvUnread) ]
      <> [ "    " <> dim style (padRight idWidth (pointId i)) <> "  " <> p.cpText
           <> maybe "" (\r -> dim style ("  " <> tshow r.start.line <> ":" <> tshow r.start.column)) p.cpRange
         | (i, p) <- zip [1 :: Int ..] c.cvPoints ]
      <> [ "    " <> dim style (Text.unwords [ padRight idWidth (pointId i) | i <- [1 .. length c.cvPoints] ]) ]
      <> concatMap (bucketLines style cfg shownInputs idWidth) (shownBuckets cfg c)
      <> omitted style cfg c
      <> [ "    " <> l | not (null c.cvOpen), l <- "what is undecided depends on:" : reasonLines style c.cvOpen ]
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

shownBuckets :: CoverageConfig -> Cover -> [Bucket]
shownBuckets cfg c = [ b | b <- sorted, keep b ]
 where
  sorted = sortOn (map not . (.bkAssignment)) c.cvBuckets
  impossibles = [ b.bkAssignment | b <- sorted, Impossible <- [b.bkStatus] ]
  kept = Set.fromList (take impossibleShown impossibles)
  keep b = case b.bkStatus of
    Impossible -> cfg.showAll || Set.member b.bkAssignment kept
    _ -> True

omitted :: Style -> CoverageConfig -> Cover -> [Text]
omitted style cfg c
  | cfg.showAll || n <= impossibleShown = []
  | otherwise = [ "    " <> dim style ("... and " <> tshow (n - impossibleShown) <> " more impossible (" <> cfg.surface.option "all" <> " lists them)") ]
 where
  n = length [ () | Bucket _ Impossible <- c.cvBuckets ]

bucketLines :: Style -> CoverageConfig -> [Maybe Text] -> Int -> Bucket -> [Text]
bucketLines style cfg params idWidth b = case b.bkStatus of
  Impossible ->
    [ row <> dim style "impossible" ]
  Undecided why ->
    [ row <> yellow style "UNDECIDED" <> "   " <> dim style why ]
  Witnessed rows -> case distinct (map answerKey ran) of
    [_] ->
      (row <> green style "witnessed" <> "   " <> shown (head' ran) <> extra (length rows))
        : [ indent <> shown r | cfg.showAll, r <- rows, r /= head' ran ]
    answers ->
      (row <> green style "witnessed" <> "   " <> yellow style ("answers differ: " <> Text.intercalate ", " (map (clipText 24) (take 3 answers))
         <> (if length answers > 3 then ", ..." else "")))
        : [ indent <> shown r | r <- if cfg.showAll then rows else firstOfEach ran ]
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
  extra n = if n > 1 && not cfg.showAll then dim style ("  (+" <> tshow (n - 1) <> " more)") else ""
  distinct = foldr (\x acc -> x : filter (/= x) acc) []
  firstOfEach rs = take 3 [ r | (k, r) <- zip [0 :: Int ..] rs, answerKey r `notElem` map answerKey (take k rs) ]
  head' = \case
    (r : _) -> r
    [] -> Row [] (Answer "") False
  witnessText r =
    Text.intercalate ", " [ n <> " = " <> v | (Just n, v) <- zip (params <> repeat (Just "_")) r.rowArgsText ]
      <> (if r.rowFromSolver then dim style " (found by the solver)" else "")

summaryLine :: Style -> [Entry] -> Text
summaryLine style es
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

reportJson :: Text -> CoverageReport -> Aeson.Value
reportJson file r = Aeson.object
  [ "file" .= file
  , "ok" .= (coverageStatus r == ExitSuccess)
  , "solver" .= r.solverVersion
  , "depth" .= r.config.depth
  , "decisions" .= map entryJson r.entries
  , "withoutCondition" .= r.withoutCondition
  , "leftOut" .= leftOutJson r.leftOut
  ]

entryJson :: Entry -> Aeson.Value
entryJson e = case e.enResult of
  NotCovered why -> Aeson.object
    [ "name" .= e.enName, "line" .= fmap (\r -> r.start.line) e.enRange, "covered" .= False
    , "why" .= reasonText why, "reasons" .= map reasonJson why ]
  Covered c -> Aeson.object
    [ "name" .= e.enName
    , "line" .= fmap (\r -> r.start.line) e.enRange
    , "covered" .= True
    , "level" .= (case c.cvLevel of LeafLevel -> "leaf" :: Text; RungLevel _ -> "rung")
    , "levelReason" .= (case c.cvLevel of LeafLevel -> Nothing; RungLevel why -> Just why)
    , "inputs" .= e.enParams
    , "inputsNoConditionReads" .= c.cvUnread
    , "undecidedDependsOn" .= map reasonJson c.cvOpen
    , "ignoredFields" .= [ Aeson.object [ "field" .= f, "type" .= ty ] | (f, ty) <- c.cvIgnored ]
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
