{-# LANGUAGE PatternSynonyms #-}
-- | The buckets of every decision of a file, with a
-- witness for each one the evaluator can realise and a proof for each one
-- nothing can.
--
-- A __cover point__ is a condition a decision branches on ("L4.Coverage.Rungs"),
-- and a __bucket__ is one combination of what all its cover points are. At an
-- input a condition is TRUE or FALSE, or has no value: it raises there, REFUSEs,
-- or is about something that is not there, as the day of a CONSIDER is that did
-- not match. So every input is in one bucket. @a OR b@ is two cover points and a
-- condition used twice is one. Each bucket ends up in exactly one of three
-- states:
--
-- * witnessed: some input realises it, found among a fixed set of candidates
--   and confirmed by the evaluator, which also gives the decision's answer
--   there;
-- * impossible: no input realises it, which the solver proved;
-- * undecided: neither, with the reason.
--
-- Every combination of TRUE and FALSE is a bucket. One in which some condition
-- has no value is listed if an input realises it: those of the candidates, and
-- then what the solver finds until it proves that there are no more. Where it
-- cannot, a combination that is impossible as it stands may still be hiding an
-- input at which a condition has no value, and is called undecided unless the
-- solver proves that none agrees with it.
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
-- For a condition that a date, a time or a number decides the report also has the
-- two values between which it changes ('edgesOf'); and where the condition counts
-- from a day, those days that share an edge because one of them is a day that not
-- every month has, such as 31 January and a month ('sameEdgeOf'). Of a condition
-- for which there are none that do, it has an input at which it would be another if
-- a day that a month does not have were counted another way ('missingDayOf').
--
-- __More than 'atomLimit' cover points__ are too many to combine. Then those in
-- the decision's answers are left out, and named; and if there are still too
-- many, the decision is covered at rung level, its conditions as written.
--
-- A rule that performs I/O is not covered, and every evaluation runs in safe
-- mode (FETCH and POST make no request), within @--timeout@ and
-- 'evalAllocationLimit'.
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
  , evalAllocationLimit
  ) where

import Base
import Control.Applicative ((<|>))
import Control.Concurrent.Async (mapConcurrently)
import Control.Concurrent.MVar (MVar, modifyMVar, newMVar, withMVar)
import Control.Concurrent.QSem (QSem, newQSem, signalQSem, waitQSem)
import Data.Functor ((<&>))
import Data.Ord (Down (..))
import qualified Base.Text as Text
import Data.Bits (shiftR, xor)
import Data.Word (Word64)
import Control.Exception (Exception, bracket_, evaluate, throwIO, try)
import Data.Int (Int64)
import Data.Time (UTCTime, getCurrentTime)
import qualified Data.Time as Time
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.Types as Aeson (Pair)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import System.Exit (ExitCode (..))

import qualified LSP.L4.Rules as Rules

import L4.Annotation (emptyAnno, rangeOf)
import L4.Coverage.Rungs (Condition (..), LiteralArm (..), Place (..), conditionKey, conditionReads, conditionsOf, inJust, inScope, meaningOf, rungsOf)
import L4.Desugar (carameliseExpr, carameliseExprByUnique)
import L4.Elaborate (elaborateExprs)
import L4.Evaluate.ValueLazy (Environment, NF (..), Value (..))
import L4.EvaluateLazy (EvalConfig (..), EvalDirectiveResult (..), EvalDirectiveValue (..), ReductionOutcome (..), execEvalExprInContextOfModule)
import L4.EvaluateLazy.Exceptions (Refusal (..), isLimitStop, prettyEvalException)
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (extractConstructorFieldNames, prettyLayout, prettyLayoutNF)
import L4.Prove.Lower
import L4.Prove.Smt
import L4.Prove.Values
import L4.Syntax
import qualified L4.TypeCheck as TC
import qualified L4.TypeCheck.Environment as Builtin
import qualified L4.Viz.GuardedRows as GR

import LSP.L4.Analysis.Limits
import LSP.L4.Analysis.Load
import LSP.L4.Analysis.Reason
import LSP.L4.Analysis.Report
import LSP.L4.Analysis.Solver (Solver (..), askingAtOnce, chunksOf)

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
  , allocationLimit :: Int64
    -- ^ what one evaluation may allocate before this gives it up, on top of
    -- whatever limit the evaluator's configuration holds it to
  , surface   :: Surface
  }

defaultCoverageConfig :: Surface -> CoverageConfig
defaultCoverageConfig s = CoverageConfig
  { decisions = []
  , showAll = False
  , timeout = 10
  , depth = defaultDepth
  , allocationLimit = evalAllocationLimit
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
ruleName r = writtenName r.called

-- | Cover the decisions the configuration asks for.
coverModule :: CoverageConfig -> CoverageInputs -> IO CoverageReport
coverModule cfg inp0 = do
  now <- getCurrentTime
  let -- a rule that reads the clock is covered for any time, unless one is given;
      -- what else reads it does so at one time
      inp = inp0 { evalConfig = inp0.evalConfig { evalTime = inp0.evalConfig.evalTime <|> Just now } }
      tc = inp.loaded.checked
      wanted = cfg.decisions
      fields = extractConstructorFieldNames tc.entityInfo
      program = maybe id atTime inp0.evalConfig.evalTime (programOf tc)
  decisions <- newQSem =<< askingAtOnce
  solvers <- newQSem =<< askingAtOnce
  turn <- newMVar ()
  clocks <- newMVar Map.empty
  let ce = CoverEnv
        { ceConfig = cfg
        , ceInputs = inp
        , ceProgram = program
        , ceAnswer = \nf -> oneLine (Text.strip (prettyLayoutNF fields nf))
        , ceSolvers = solvers
        , ceTurn = turn
        , ceClocks = clocks }
  es <- flip mapConcurrently [ r | r <- rulesOf tc, null wanted || any (`isCalled` ruleName r) wanted ] \r -> oneOf decisions do
    (stopped, result) <- case targetOf cfg program r of
      Left why -> pure (False, NotCovered why)
      Right t -> either (second NotCovered) ((False,) . Covered) <$> coverTarget ce t
    pure (Entry (ruleName r) r.range (map (inputName . fst) r.inputs) result stopped)
  let (silent, shown) = partitionEntries (null wanted) es
  pure CoverageReport
    { config = cfg
    , solverVersion = fmap (.solverVersion) inp.solver
    , withoutCondition = length silent
    , entries = shown
    , leftOut = inp.loaded.leftOut
    }

-- | As one of so many at once.
oneOf :: QSem -> IO a -> IO a
oneOf slots = bracket_ (waitQSem slots) (signalQSem slots)

inputName :: Input -> Text
inputName i = maybe "?" (nameToText . getOriginal) (listToMaybe i.inNames)

-- | What a rule branches on, or every reason it cannot be covered.
targetOf :: CoverageConfig -> ProveEnv -> Rule -> Either [Reason] CoverTarget
targetOf cfg program r
  | null conditions, null apart = Left [noCondition]
  | not (null why) = Left why
  | otherwise = Right (CoverTarget r conditions rungs apart)
 where
  -- one that is also written elsewhere is counted there
  (conditions, apart) = List.partition ((< Apart) . (.place)) (nubOrdOn conditionKey (sortOn ((== Apart) . (.place)) (conditionsOf returnsBoolean r.body)))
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
           "give some of them a rule of their own, and cover each" | length rungs > atomLimit, length conditions > atomLimit ]
    <> [ Reason ("every condition is in " <> partWithInputs) Nothing apartAdvice | null conditions ]
  assumed = nubOrd [ maybe "?" nameOfAssume (Map.lookup u program.peAssumes) | u <- assumesReadBy program r.body ]
  nameOfAssume (MkAssume _ _ (MkAppForm _ n _ _) _ _) = nameToText (getOriginal n)
  performsIO = any GR.hasEffectfulNode (reachedBodies program r)
  _ = cfg

-- | 1 when part of the file has an error, whatever the rest came to; else 0
-- when every decision is covered by all its conditions and every bucket
-- decided; 2 when some bucket is undecided; 3 when none is, but some decision
-- is covered without some of its conditions, or by its conditions as written,
-- or not at all, or nothing was.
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
candidateLimit :: Int
candidateLimit = 4096

-- | So many of them are always tried, and show what an input costs: the others
-- are tried as far as 'candidateAllocation' reaches.
candidatesFirst :: Int
candidatesFirst = 512

-- | About what working out the conditions at the candidates may allocate. Not a
-- time, so that the same inputs are tried on every machine.
candidateAllocation :: Int64
candidateAllocation = 4 * 1024 * 1024 * 1024

-- | The same for finding where a decision's conditions change, each of which may
-- have its share of it and what those before it left.
edgeAllocation :: Int64
edgeAllocation = 4 * 1024 * 1024 * 1024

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
-- evaluator's own backstop of a million frames. The evaluations of the example
-- corpus allocate a few MiB each; a recursion of about 180,000 steps reaches
-- the limit.
evalAllocationLimit :: Int64
evalAllocationLimit = 1024 * 1024 * 1024

data CoverEnv = CoverEnv
  { ceConfig  :: CoverageConfig
  , ceInputs  :: CoverageInputs
  , ceProgram :: ProveEnv
  , ceAnswer  :: NF -> Text
  , ceSolvers :: QSem
    -- ^ for the solvers that run at once
  , ceTurn    :: MVar ()
    -- ^ one evaluation at a time, since another's work would use up the time
    -- it has
  , ceClocks  :: MVar (Map.Map UTCTime Environment)
    -- ^ what the imported files come to at each time that was tried, as they may
    -- read the clock too
  }

-- | One decision to cover, and what it branches on.
data CoverTarget = CoverTarget
  { ctRule       :: Rule
  , ctConditions :: [Condition]
    -- ^ each once
  , ctRungs      :: [Condition]
    -- ^ as they are written, without those in an answer
  , ctApart      :: [Condition]
    -- ^ those that are not counted ('Apart')
  }

data Level
  = LeafLevel
  | OutsideAnswers Text
    -- ^ without those in the decision's answers, and why not with them
  | RungLevel Text
    -- ^ ... and as they are written, and why they could not be taken apart
  deriving stock (Eq, Show)

data CoverPoint = CoverPoint
  { cpCondition :: Condition
  , cpReads     :: Set Unique
    -- ^ the names it mentions, itself or through what is around it
  , cpText      :: Text
  , cpRange     :: Maybe SrcRange
  }

-- | What each cover point is at an input, in order: TRUE, FALSE, or without a
-- value.
type Pattern' = [Maybe Bool]

data Row = Row
  { rowArgsText   :: [Text]
  , rowAnswer     :: Answer
  , rowFromSolver :: Bool
  }
  deriving stock (Eq)

-- | Where a condition changes: which one, which input was moved, and the inputs
-- on either side, with what the condition is there.
data Edge = Edge Int Int [(Row, Bool)]

-- | An edge that is the same for several days.
data SameEdge = SameEdge
  { seInput  :: Int
    -- ^ the input they are in
  , seValues :: [[Text]]
    -- ^ what it is for each of them: dates in runs that follow each other, and
    -- each moment by itself, as nothing is known of those between two
  , seEdge   :: Edge
    -- ^ the edge for the first
  , seSameAnswers :: Bool
    -- ^ whether the decision's answers are the same for all of them, too
  }

-- | Where it matters how a day is counted that a month does not have: to which
-- condition, at which inputs, what it is there, and how the rules count it.
data MissingDayAt = MissingDayAt Int [Text] Bool (Set.Set Counted)

-- | An edge as it was found: of which condition, by moving which part of the
-- inputs ('partsOf'), and the inputs just before it.
data Found = Found
  { fdEdge   :: Edge
  , fdPoint  :: CoverPoint
  , fdPart   :: Int
  , fdInputs :: [Expr Resolved]
  }

-- | A date, a time or a number in the inputs ('movable'): its day and the steps in
-- one, if it has a day, the input it is in, and all of them with it moved.
data Part = Part
  { ptDay   :: Down (Maybe (Time.Day, Integer))
  , ptInput :: Int
  , ptMoved :: Integer -> Maybe [Expr Resolved]
  }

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
  { bkAssignment :: Pattern'
  , bkStatus     :: BucketStatus
  }

data Cover = Cover
  { cvLevel   :: Level
  , cvInputs  :: [Text]
    -- ^ what a witness gives a value: the inputs, and NOW or TODAY where the
    -- rule reads the clock and no time was given
  , cvPoints  :: [CoverPoint]
  , cvBuckets :: [Bucket]
    -- ^ every combination of TRUE and FALSE, the first cover point varying
    -- fastest, then those some input realises where one has no value
  , cvEdges   :: [Edge]
  , cvSameEdges :: [SameEdge]
  , cvMissingDay :: Maybe MissingDayAt
    -- ^ of a condition for which no days share an edge
  , cvLeftOut :: [Text]
    -- ^ the conditions in the decision's answers, where they are not covered
  , cvApart   :: [Text]
    -- ^ the conditions left out, as they are in a part with inputs of its own
  , cvMissing :: Maybe Text
    -- ^ why there may be more combinations where a condition has no value
  , cvOpen    :: [Reason]
    -- ^ what the undecided ones, and those that may be missing, depend on that
    -- no solver can work out
  , cvIgnored :: [(Text, Text)]
    -- ^ fields of the inputs that the solver is told nothing of and nothing
    -- here reads
  , cvUnread  :: [Text]
    -- ^ the inputs no cover point mentions: no bucket depends on them, and they
    -- are tried at the values of their sort ('sampleValues'), so the answers
    -- shown can vary with them
  }

-- | Why an evaluation gave no value.
data EvalFailure
  = Raised Text
    -- ^ the rules raised an error (a division by zero, say)
  | RefusedWith Text
    -- ^ the rules gave a REFUSE, with this reason
  | Exhausted Text
    -- ^ it ran past its time or its allocation
  | AtLimit Text
    -- ^ the evaluator stopped it at one of its limits (@--max-steps@ and the
    -- others), which is no answer and is not an error of the rules

-- | The conditions ran past their budget at a candidate: no bucket can be
-- told for that input, so the decision is not covered.
data ConditionsExhausted = ConditionsExhausted
  Bool
  -- ^ whether it was one of the evaluator's limits that stopped them
  Text
  deriving stock (Show)
instance Exception ConditionsExhausted

-- | What one decision has cost so far.
data Spent = Spent
  { solverTimeouts :: IORef Int
  , evalsExhausted :: IORef Int
  , allocated      :: IORef Int64
    -- ^ by its evaluations
  , evalSecs       :: Int
    -- ^ how long each may take
  }

-- | Cover one decision. 'Left' says why not even the rungs could be covered.
coverTarget :: CoverEnv -> CoverTarget -> IO (Either (Bool, [Reason]) Cover)
coverTarget ce t = try (coverTargetWith ce t) <&> \case
  Left (ConditionsExhausted atLimit why) -> Left (atLimit, [Reason ("its conditions " <> why) Nothing (advice atLimit)])
  Right c -> first (False,) c
 where
  advice atLimit
    | atLimit = "raise the limit that stopped it, or remove it with none"
    | otherwise = "raise " <> ce.ceConfig.surface.option "timeout"

coverTargetWith :: CoverEnv -> CoverTarget -> IO (Either [Reason] Cover)
coverTargetWith ce t = do
  spent <- Spent <$> newIORef 0 <*> newIORef 0 <*> newIORef 0 <*> pure secs
  let tooMany = [ tshow (length ps) <> " separate conditions, past the limit of " <> tshow atomLimit | ps <- [points], length ps > atomLimit ]
      attempts lvs = case lvs of
        [] -> \why -> pure (Left [ Reason w Nothing "" | w <- take 1 why ])
        (lv, pts) : more -> \why ->
          if null pts || length pts > atomLimit then attempts more why else
            level (lv (fromMaybe "" (listToMaybe why))) spent pts >>= \case
              Left w -> attempts more (why <> [w])
              Right c -> pure (Right c)
  attempts [(const LeafLevel, points), (OutsideAnswers, outside), (RungLevel, map pointOf t.ctRungs)] tooMany
 where
  tc = ce.ceInputs.loaded.checked
  source = ce.ceInputs.source
  secs = ce.ceConfig.timeout
  zone = clocksOf ce.ceProgram
  params = map fst t.ctRule.inputs

  points = map pointOf t.ctConditions
  outside = if any inAnswerOf points then filter (not . inAnswerOf) points else []
  inAnswerOf p = p.cpCondition.place == InAnswer

  pointOf c = CoverPoint
    { cpCondition = c
    , cpReads = conditionReads c
    , cpText = case (c.literalArm, c.expr) of
        (Just (LiteralArm _ written), Equals _ scrut _) -> exprText source scrut <> " EQUALS " <> exprText source written
        _ -> maybe (exprText source c.expr <> meaning c) patternText c.matches
    , cpRange = (c.literalArm >>= \(LiteralArm arm _) -> arm) <|> rangeOf c.expr <|> (c.matches >>= rangeOf . snd) }
  patternText (scrut, p) = exprText source scrut <> " IS " <> oneLine (prettyLayout p)
  meaning c = maybe "" (\e -> " (" <> clipText 80 (exprText source e) <> ")") (meaningOf c)

  level :: Level -> Spent -> [CoverPoint] -> IO (Either Text Cover)
  level lv spent pts = case lowered lowerAtoms of
    Left why -> pure (Left why)
    Right space -> do
     (buckets, missing, examples) <- search spent pts space (lowered lowerAtomsLoosely)
     edges <- edgesOf spent pts examples
     before <- readIORef spent.allocated
     sameEdges <- catMaybes <$> for (zip [1 ..] edges) (\(n, e) -> sameEdgeOf spent (before + edgeAllocation `div` fromIntegral (length edges) * n) e)
     missingDay <- missingDayOf spent pts [ i | SameEdge { seEdge = Edge i _ _ } <- sameEdges ] (lowered lowerMissingDay)
     pure $ Right Cover
      { cvLevel = lv
      , cvInputs = map inputName params <> [ fv.fvName | fv <- drop (length params) space.asSpace.obFree ]
      , cvPoints = pts
      , cvBuckets = buckets
      , cvEdges = map (.fdEdge) edges
      , cvSameEdges = sameEdges
      , cvMissingDay = missingDay
      , cvLeftOut = [ p.cpText | lv /= LeafLevel, p <- points, inAnswerOf p ]
      , cvApart = map ((.cpText) . pointOf) t.ctApart
      , cvMissing = missing
      , cvOpen = if isJust missing || any (\b -> case b.bkStatus of Undecided _ -> True; _ -> False) buckets then gapReasons ce.ceConfig.surface ce.ceConfig.depth space.asSpace else []
      , cvIgnored = space.asSpace.obIgnored
      , cvUnread = [ inputName i | i <- params, not (any (`Set.member` foldMap (.cpReads) points) (map getUnique i.inNames)) ] }
   where
    lowered how = how ce.ceProgram ce.ceConfig.depth params (nameToText (getOriginal t.ctRule.called)) conditions
    -- a BUT WITH is read as the record it makes, as the program's rules are
    -- ('programOf'); a condition is still shown as it is written
    conditions = elaborateExprs (map (inScope . (.cpCondition)) pts)

  search spent pts space loosely' = do
    let (few, others) = splitAt candidatesFirst (samplePointsUpTo candidateLimit [ sampleValues space.asSpace fv.fvSort | fv <- space.asSpace.obFree ])
        n = length pts
    before <- readIORef spent.allocated
    patterns1 <- patternsAt spent pts few
    cost <- subtract before <$> readIORef spent.allocated
    let more' = take (fromIntegral ((candidateAllocation - cost) `div` max 1 (cost `div` max 1 (fromIntegral (length few))))) others
    (patterns, vals) <- andMore spent pts space (patterns1, few) more'
    let tried' = Map.map (take perCombination . sortOn (not . null . nearerYears zone) . reverse) (Map.fromListWith (<>) (zip patterns (map pure vals)))
        nearer = [ (bs, args') | (bs, args : _) <- Map.toList tried', args' <- nearerYears zone args ]
    readable <- patternsAt spent pts (map snd nearer)
    let tried = Map.unionWith (\new old -> take perCombination (take 1 new <> old)) (Map.fromListWith (flip (<>)) [ (bs, [args]) | ((bs, args), v) <- zip nearer readable, v == bs ]) tried'
        combos = [ [ Just (odd (k `div` (2 ^ i))) | i <- [0 .. n - 1] ] | k <- [0 .. (2 ^ n :: Integer) - 1] ]
    solved <- viaSolver spent pts space loosely' [ bs | bs <- combos, not (Map.member bs tried) ]
    (more, unsure) <- withoutValue spent pts space (filter (any isNothing) (Map.keys tried))
    let reached = Map.map (map (, False)) tried <> Map.map (\args -> [(args, True)]) more
    open <- case unsure of
      Nothing -> pure Map.empty
      Just why -> hiding spent space why (filter (any isNothing) (Map.keys reached)) [ bs | bs <- combos, not (Map.member bs reached), Just (Left Impossible) <- [Map.lookup bs solved] ]
    found <- inEasyValues spent pts space
                [ (bs, r)
                | bs <- combos <> filter (any isNothing) (Map.keys reached)
                , let r = case (Map.lookup bs reached, Map.lookup bs open) of
                        (Just argss, _) -> Right argss
                        (_, Just why) -> Left (Undecided why)
                        _ -> map (, True) <$> Map.findWithDefault (Left (Undecided "not asked")) bs solved ]
    let -- The decision's answers, every bucket's first witness before any
        -- bucket's second: when the give-up count is reached, each bucket
        -- has had its turn.
        jobs = sortOn (\(i, j, _) -> (j, i))
          [ (i, j, args) | (i, (_, Right ws)) <- zip [0 :: Int ..] found, (j, (args, _)) <- zip [0 :: Int ..] ws ]
    answers <- Map.fromList <$> for jobs \(i, j, args) -> ((i, j),) <$> answerAt spent args
    pure $ (, unsure, [ (bs, args, Map.findWithDefault NotEvaluated (i, j) answers) | (i, j, args) <- jobs, j < 3, (bs, _) <- take 1 (drop i found) ])
      [ Bucket bs case r of
          Left status -> status
          Right ws -> Witnessed
            [ Row { rowArgsText = map showValue args
                  , rowAnswer = Map.findWithDefault NotEvaluated (i, j) answers
                  , rowFromSolver = fromSolver }
            | (j, (args, fromSolver)) <- zip [0 :: Int ..] ws ]
      | (i, (bs, r)) <- zip [0 :: Int ..] found ]

  -- The candidates past the first ones, as far as they can change the report.
  -- Where every input is TRUE or FALSE and every condition is made of inputs by
  -- AND, OR, NOT and IMPLIES, no candidate leaves a condition without a value,
  -- and the report keeps the first 'perCombination' of each combination: once
  -- every combination has that many, no later candidate is in the report.
  andMore spent pts space (seen0, vals0) rest
    | all ((== SBool) . (.fvSort)) space.asSpace.obFree && all (ofInputsOnly . (.cpCondition)) pts =
        inBatches seen0 vals0 (chunksOf candidatesFirst rest)
    | otherwise = (\seen -> (seen0 <> seen, vals0 <> rest)) <$> patternsAt spent pts rest
   where
    inBatches seen vals = \case
      batch : more | not (full seen) -> patternsAt spent pts batch >>= \new -> inBatches (seen <> new) (vals <> batch) more
      _ -> pure (seen, vals)
    full seen =
      let counts = Map.fromListWith (+) [ (p, 1 :: Int) | p <- seen ]
       in Map.size counts == 2 ^ length pts && all (>= perCombination) counts
    inputs = Set.fromList (map (.fvUnique) space.asSpace.obFree)
    ofInputsOnly c = null c.around && isNothing c.matches && connectives (carameliseExprByUnique c.expr)
    connectives = \case
      And _ a b -> connectives a && connectives b
      Or _ a b -> connectives a && connectives b
      Implies _ a b -> connectives a && connectives b
      Not _ a -> connectives a
      App _ r [] -> getUnique r `elem` [Builtin.trueUnique, Builtin.falseUnique] || Set.member (getUnique r) inputs
      _ -> False

  -- For each condition, where it changes: from an example of what it is, one
  -- date, time or number after another is moved in steps that double until the
  -- condition is another, and then the two values next to each other are found
  -- between which it changes. Small steps are tried from every example before
  -- larger ones, to find the nearest such place, and those come first that have
  -- the fewest values to move, which are the easiest to read, too. On the way a
  -- value at which the condition has no answer counts as no change, so both ends
  -- are read once more: where one of them is such a value, that is no edge, and
  -- the next one is tried. The first edge is taken; but if the decision's answer is
  -- the same on both sides of it, one where the answer changes too is preferred,
  -- looked for from the examples in which it turns on this condition. Where there is
  -- none, it is looked for from the first example of each other combination, too.
  edgesOf spent pts examples = do
    before <- readIORef spent.allocated
    fmap catMaybes . for (zip [0 ..] pts) $ \(i, p) -> do
      -- how far to go: not where the condition took too long once
      tooFar <- newIORef maxBound
      let (tells, others) = List.partition (turnsOn i) simplest
          those b some = [ args | (bs, args, _) <- some, join (bs !? i) == Just b ]
          chosen b | (ts, os) <- (those b tells, those b others) = take 2 (take 1 ts <> os <> drop 1 ts)
          besides b = filter (`notElem` chosen b) (take 2 (those b (sortedByValues (nubOrdOn (\(bs, _, _) -> bs) examples))))
          from telling some = firstOf [ (powers, b, args) | powers <- [[0 .. 2], [3 .. 7], [8 .. 13], [14 .. 20], [21 .. 32 :: Int]], b <- [True, False]
                                                          , args <- some b ] \(powers, b, args) -> do
            let least = minimum powers
            near <- (least <) <$> readIORef tooFar
            used <- subtract before <$> readIORef spent.allocated
            if not near || used > edgeAllocation `div` fromIntegral (length pts) * (fromIntegral i + 1) then pure Nothing else
              try (edgeFrom telling i p b args powers) >>= either (\(ConditionsExhausted _ _) -> Nothing <$ modifyIORef' tooFar (min least)) pure
      from False chosen >>= maybe (from False besides) (pure . Just) >>= \case
        Just e | not (answerChanges e.fdEdge) -> Just . fromMaybe e <$> from True (\b -> take 3 (those b tells))
        e -> pure e
   where
    simplest = sortedByValues examples
    sortedByValues = sortOn (\(_, args, _) -> length (concatMap (movable zone) args))
    answers = Map.fromListWith (\_ first' -> first') [ (bs, answer) | (bs, _, answer) <- examples ]
    turnsOn i (bs, _, answer) = maybe False (/= answer) (Map.lookup [ if j == i then not <$> x else x | (j, x) <- zip [0 ..] bs ] answers)
    edgeFrom telling i p b args powers = do
      let -- at which of these it is another
          is steps = do
            let (ns, there) = unzip [ (n, args') | (n, Just args') <- zip [0 :: Int ..] steps ]
            was <- patternsAt spent { evalSecs = 1 } [p] there
            let turned = Set.fromList [ n | (n, bs) <- zip ns was, join (listToMaybe bs) == Just (not b) ]
            pure [ Set.member n turned | (n, _) <- zip [0 ..] steps ]
          -- the last date first, and of two the later input: it is usually the
          -- day that is looked at
          ways = take 30 (sortOn (\(_, part) -> (part.ptDay, Down part.ptInput)) (zip [0 ..] (partsOf p args)))
          narrowed step near far
            | abs (far - near) <= 1 = pure (near, far)
            | otherwise = do
                let between = filter (`notElem` [near, far]) (nubOrd [ near + (far - near) * m `quot` 64 | m <- [1 .. 63] ])
                was <- is (map step between)
                let (same, other) = span (not . fst) (zip was between)
                narrowed step (maybe near snd (listToMaybe (reverse same))) (maybe far snd (listToMaybe other))
          tries = [ (way, n) | way <- ways, power <- powers, n <- [2 ^ power, negate (2 ^ power)] ]
      turned <- is [ part.ptMoved n | ((_, part), n) <- tries ]
      firstOf (nubOrdOn (fst . fst) [ try' | (True, try') <- zip turned tries ]) \((j, part), far) -> do
        (near, far') <- narrowed part.ptMoved (far `quot` 2) far
        let ends = catMaybes [ (, v) <$> part.ptMoved n | (n, v) <- sortOn fst [(near, b), (far', not b)] ]
        was <- patternsAt spent { evalSecs = 1 } [p] (map fst ends)
        if map (join . listToMaybe) was /= map (Just . snd) ends then pure Nothing else do
          edge <- edgeAt spent i part.ptInput ends
          pure (Found edge p j (maybe args fst (listToMaybe ends)) <$ guard (not telling || answerChanges edge))

  -- whether the decision's answer is known on both sides, and another
  answerChanges (Edge _ _ rows) = all (isKnown . (.rowAnswer) . fst) rows && length (nubOrdOn (answerKey . fst) rows) > 1
  isKnown = \case { NoAnswer _ -> False; NotEvaluated -> False; _ -> True }

  edgeAt spent i k ends = Edge i k <$> for ends \(args, v) -> (\answer -> (Row (map showValue args) answer True, v)) <$> answerAt spent args

  -- the dates, times and numbers in these inputs that the condition reads
  partsOf p args =
    [ Part day k (fmap (\v -> take k args <> [v] <> drop (k + 1) args) . by)
    | (k, (arg, column)) <- zip [0 ..] (zip args columns), readsColumn p column, (day, by) <- movable zone arg ]

  firstOf xs f = foldr (\x more -> f x >>= maybe more (pure . Just)) (pure Nothing) xs

  -- Where days to count from share an edge because one of them is a day that not
  -- every month has. A month after 28, 29, 30 and 31 January is one day where the
  -- rules take the last of February, and who was born on 29 February comes of age
  -- with those born the day before, or the day after. What the condition is tells
  -- so, however the rules are written.
  --
  -- The edge is looked for from the last day of each month that has 31, and from 29
  -- February, and then whether a day close by has the same one. That is to be so in
  -- four years, or a weekend may be why; and not in the middle of the month too, as
  -- where the rules go by whole weeks or months.
  sameEdgeOf spent atMost found = either (\(ConditionsExhausted _ _) -> Nothing) id <$> try do
    let (goals, others) = List.partition ((== found.fdPart) . fst) dated
        ends = [Just found.fdInputs, moved found.fdPart 0 1 found.fdInputs]
    -- only a date that the edge moves with is one to count from, or to
    (here, there) <- splitAt 2 <$> if null others then pure [] else whatAt (ends <> [ inputs >>= moved x days 0 | (x, _) <- others, days <- [-40, 40], inputs <- ends ])
    let pairs = [ (x, y) | (x, was) <- zip others (chunksOf 4 there), was /= here <> here, y <- goals ]
    -- the day to count from is rather the earlier one
    firstOf (sortOn (fst . snd . fst) (pairs <> [ (y, x) | (x, y) <- pairs ])) \((from, (start, _)), (goal, (_, aDay))) -> do
      let -- this day to count from, and the other as far from it as at the edge that
          -- was found, and so many days and steps more
          at day more steps = moved from (Time.diffDays day start) 0 found.fdInputs >>= moved goal (Time.diffDays day start + more) steps
          -- the edge from each of these days, and the days around it with the same
          edgesFrom days = do
            was <- whatAt [ at day more 0 | day <- days, more <- range ]
            let edges = [ (day, edge) | (day, bs) <- zip days (chunksOf (length range) was), Just vs <- [sequence bs]
                                      , [edge] <- [[ (more, v) | (more, v, v') <- zip3 range vs (drop 1 vs), v /= v' ]] ]
            close <- whatAt [ at (Time.addDays n day) (more - n + k) 0 | (day, (more, _)) <- edges, n <- near, k <- [0, 1] ]
            pure [ (day, edge, [ n | (n, vs) <- zip near (chunksOf 2 bs), vs == [Just v, Just (not v)] ])
                 | ((day, edge@(_, v)), bs) <- zip edges (chunksOf (2 * length near) close) ]
          (year, _, _) = Time.toGregorian start
          leapYears = filter Time.isLeapYear [year ..]
      some <- edgesFrom ([ Time.fromGregorian year m 31 | m <- [1, 3, 5, 7, 8, 10, 12] ] <> [ Time.fromGregorian y 2 29 | y <- take 1 leapYears ])
      firstOf (filter shared some) \(day, (more, v), days) -> do
        let (_, m, d) = Time.toGregorian day
            years = take 4 (if m == 2 then leapYears else [year ..])
            -- the inputs for a day so many days on, at the edge or so many steps after
            around n = at (Time.addDays n day) (more - n)
        sameDays <- edgesFrom [ Time.fromGregorian y m d | y <- drop 1 years ]
        middles <- edgesFrom [ Time.fromGregorian y m 15 | y <- years ]
        if length (filter shared sameDays) == 3 && not (all shared middles)
          then lastBefore v (around (foldr const 0 days)) 0 aDay >>= \case
            Nothing -> pure Nothing
            Just steps -> do
              -- a moment may be before the change for one day and after it for
              -- another that changes on the same day: each is asked at both ends
              both <- chunksOf 2 <$> whatAt [ around n (steps + k) | n <- days, k <- [0, 1] ]
              let alike = [ n | (n, vs) <- zip days both, vs == [Just v, Just (not v)] ]
                  edgeFor n = edgeAt spent i (inputOf goal) (catMaybes [ (, v') <$> around n (steps + k) | (k, v') <- [(0, v), (1, not v)] ])
                  valueOf n = [ showValue x | Just args <- [around n steps], x <- take 1 (drop (inputOf from) args) ]
                  answersAt (Edge _ _ rows) = map ((.rowAnswer) . fst) rows
              if length alike < 2 || 0 `notElem` alike then pure Nothing else do
                edge <- edgeFor (foldr const 0 alike)
                if not (answerChanges edge) then pure Nothing else do
                  others' <- traverse edgeFor (drop 1 alike)
                  pure . Just $ SameEdge
                    { seInput = inputOf from
                    , seValues = map (concatMap valueOf) (if stepsInDay from == 1 then runs alike else map pure alike)
                    , seEdge = edge
                    , seSameAnswers = all ((== answersAt edge) . answersAt) others' }
          else pure Nothing
   where
    p = found.fdPoint
    Edge i _ _ = found.fdEdge
    parts = zip [0 :: Int ..] (partsOf p found.fdInputs)
    dated = [ (part, day) | (part, Part (Down (Just day)) _ _) <- parts ]
    inputOf part = maybe 0 (.ptInput) (lookup part parts)
    stepsInDay part = maybe 1 snd (lookup part dated)
    -- the last step before the condition is no longer this, of two between which
    -- it changes, if it could be asked
    lastBefore v step near' far
      | far - near' <= 1 = pure (Just near')
      | otherwise = do
          let between = filter (> near') (nubOrd [ near' + (far - near') * m `quot` 64 | m <- [1 .. 63] ])
          was <- whatAt (map step between)
          let (same, other) = span ((== Just v) . snd) (zip between was)
          if null was then pure Nothing else
            lastBefore v step (maybe near' fst (listToMaybe (reverse same))) (maybe far fst (listToMaybe other))
    moved part days steps args = case lookup part (zip [0 ..] (partsOf p args)) of
      Just (Part (Down (Just (_, aDay))) _ by) -> by (days * aDay + steps)
      _ -> Nothing
    whatAt cands = do
      used <- readIORef spent.allocated
      maybe (pure []) (fmap (map (join . listToMaybe)) . patternsAt spent { evalSecs = 1 } [p]) (guard (used < atMost) *> sequence cands)
    range = [-5 .. 6]
    near = [-3 .. 3]
    shared (_, _, days) = length days > 1
    runs = foldr (\n rs -> case rs of { (n' : ns) : more | n' == n + 1 -> (n : n' : ns) : more; _ -> [n] : rs }) []

  -- An input at which a condition is not the same where a day that a month does
  -- not have is counted as the first of the next month, if there is one: a condition
  -- that is not among the ones for which days show it already.
  missingDayOf spent pts shown = \case
    Just md | Just solver <- ce.ceInputs.solver -> do
      out <- run solver briefly (renderScript md.mdScript)
      case parseSExprs <$> out of
        Right (Right (answer : SList pairs : _)) | Just CsSat <- readCheckSat answer, Right args <- valuesIn md.mdSpace pairs -> do
          let turns = [ v == Atom "true" | SList [_, v] <- drop (length md.mdSpace.obFree) pairs ]
              said = [ (i, was) | (i, [True, was]) <- zip [0 ..] (chunksOf 2 turns) ]
          was <- patternsAt spent pts [args]
          pure (listToMaybe [ MissingDayAt i (map showValue args) b md.mdCounted | (i, b) <- said, i `notElem` shown, [bs] <- [was], join (bs !? i) == Just b ])
        _ -> pure Nothing
    _ -> pure Nothing

  -- The decision's answer at a witness. An error is an answer too: the bucket
  -- is reached, and what the rules do there is worth seeing.
  answerAt spent args = do
    given <- readIORef spent.evalsExhausted
    if given >= givingUpAfter
      then pure NotEvaluated
      else evalExpr spent (timeIn (zip columns args)) (App emptyAnno t.ctRule.called (zipWith const args params)) >>= \case
        Right nf -> pure (Answer (ce.ceAnswer nf))
        Left (Raised why) -> pure (Raises why)
        Left (RefusedWith why) -> pure (Refuses why)
        Left (Exhausted why) -> noAnswer why
        Left (AtLimit why) -> noAnswer why
   where
    noAnswer why = do
      modifyIORef' spent.evalsExhausted (+ 1)
      pure (NoAnswer why)

  -- The combinations of TRUE and FALSE no candidate realises: the solver says
  -- one is impossible, or gives a witness the evaluator must confirm ('Right').
  -- Where the encoding reads a value cautiously ('obCautious'), it may rule out
  -- an input L4 gives a value at, so what it rules out is asked again, read the
  -- other way: only what is ruled out there too is impossible.
  viaSolver _ _ _ _ [] = pure Map.empty
  viaSolver spent pts space loosely' combos = case ce.ceInputs.solver of
    Nothing -> pure (Map.fromList [ (bs, Left (Undecided "no candidate realises it, and no SMT solver was found (install z3, or set Z3_EXE)")) | bs <- combos ])
    Just _ -> do
      strict <- askAll spent secs space [ (bs, Exactly bs) | bs <- combos ]
      loose <- case loosely' of
        Right space' | space.asSpace.obCautious -> askAll spent secs space' [ (bs, Exactly bs) | (bs, NoInput) <- strict ]
        _ -> pure []
      reached <- confirmed spent pts (strict <> loose)
      let again = Map.fromList loose
      pure $ Map.fromList
        [ (bs, ) case (Map.lookup bs reached, answer, Map.lookup bs again) of
            (Just args, _, _) -> Right [args]
            (_, Unsure why, _) -> Left (Undecided why)
            (_, NoInput, Just (Unsure why)) -> Left (Undecided why)
            (_, NoInput, Just (Input' _ _)) -> Left (Undecided "ruled out only by reading a value built with a part that may raise as raising whole, which L4 does not")
            (_, NoInput, _) -> Left Impossible
            (_, Input' _ _, _)
              | null space.asSpace.obGaps -> Left (Undecided "the solver's witness does not realise this combination in L4 (a bug in l4 coverage; please report it)")
              | otherwise -> Left (Undecided "whether an input realises it depends on what no solver can work out")
        | (bs, answer) <- strict ]

  -- The solver's inputs at which the conditions are what they were asked to be,
  -- in years near today where they still are.
  confirmed spent pts replies = do
    let models = [ (bs, args') | (bs, Input' args _) <- replies, args' <- nearerYears zone args <> [args] ]
    was <- patternsAt spent pts (map snd models)
    pure (Map.fromListWith (\_ first' -> first') [ (bs, args) | ((bs, args), v) <- zip models was, v == bs ])

  -- The solver's inputs once more with values that are easy to read, for those
  -- that are not, where there are such values and it takes no time to find them.
  inEasyValues spent pts space found = case ce.ceInputs.solver of
    Just solver | odd'@(_ : _) <- [ bs | (bs, Right [(args, True)]) <- found, not (all isPlain args) ] -> do
      replies <- concat <$> for (chunksOf 64 odd') (inOneScript solver (100 :: Int) space (inPlainValues space.asSpace) . map Exactly)
      easy <- confirmed spent pts [ (bs, r) | (bs, Right r) <- zip odd' replies ]
      pure [ (bs, maybe r (\args -> Right [(args, True)]) (Map.lookup bs easy)) | (bs, r) <- found ]
    _ -> pure found

  -- What the conditions can be besides, where one has no value: an input for
  -- each such combination the solver finds, and why there may be others.
  withoutValue spent pts space known
    | space.asAlways || isNothing ce.ceInputs.solver = pure (Map.empty, Nothing)
    | otherwise = go (0 :: Int) known Map.empty [] (if space.asSpace.obCautious then Just unread else Nothing)
   where
    -- the solver took an input for one of these combinations, and it is not
    go n seen found doubtful unsure
      | n >= atMost = done (Just ("there are more than " <> tshow atMost <> " ways in which a condition has no value"))
      | otherwise = askAll spent briefly space [((), NoneOf seen)] >>= \case
          [(_, Input' args said)] -> do
            actual <- concat <$> patternsAt spent pts [args]
            go (n + 1) (said : seen) (if actual `elem` known then found else Map.insertWith (\_ old -> old) actual args found)
              (if actual == said then doubtful else said : doubtful) unsure
          [(_, NoInput)] -> done Nothing
          rs -> done (listToMaybe [ why | (_, Unsure why) <- rs ])
     where done why = pure (found, unsure <|> why <|> if all (\p -> p `elem` known || Map.member p found) doubtful then Nothing else Just unread)
    unread = "where a condition has a value could not be worked out in full"
    atMost = 64

  -- Of these impossible combinations, those that an input in no bucket found so
  -- far may agree with, at which a condition has no value: they are not to be
  -- read as impossible.
  hiding spent space why known combos = do
    replies <- askAll spent briefly space [ (bs, WhereGiven (catMaybes bs) known) | bs <- combos ]
    pure (Map.fromList [ (bs, "impossible where every condition has a value; one may have none here, and " <> why) | (bs, reply) <- replies, not (isNo reply) ])
   where isNo = \case NoInput -> True; _ -> False

  -- the seconds for a question about conditions without a value: there can be
  -- many, and what is not known of them leaves the rest of the report as it is
  briefly = max 1 (secs `div` 3)

  -- All of them in a few scripts, since starting a solver takes longer than
  -- most of these questions do, each with a fortieth of the time, so that a
  -- hard one does not keep the others from being asked; and one by one, with all
  -- of the time, those it had no answer to: as many at once as may still run
  -- out of time, which asks the same ones as waiting for each would.
  -- An input that cannot be written in L4 may not be the only one, so that
  -- question is asked again, of inputs that can be.
  askAll :: Spent -> Int -> AtomSpace -> [(k, Meeting)] -> IO [(k, Reply)]
  askAll spent within space questions = case ce.ceInputs.solver of
    Nothing -> pure [ (k, Unsure "no SMT solver was found (install z3, or set Z3_EXE)") | (k, _) <- questions ]
    Just solver -> fmap concat $ for (chunksOf 64 questions) \chunk -> do
      replies <- askThese solver [] (map snd chunk)
      found <- foldM (others solver) (zip (map snd chunk) replies) inOtherValues
      pure (zip (map fst chunk) (map (either Unsure id . snd) found))
   where
    askThese solver besides qs = do
      out <- if length qs <= 1 then pure [] else inOneScript solver (within * 25) space besides qs
      let together = [ if isUnsure r then Nothing else Just r | r <- out ] <> repeat Nothing
      alone <- askEach solver besides [ q | (q, Nothing) <- zip qs together ]
      pure (filledIn together alone)
    others solver known values = do
      again <- askThese solver (values space.asSpace) [ q | (q, Left _) <- known ]
      let (_, found) = List.mapAccumL instead again known
      pure found
    instead (r : again) (q, Left why) = (again, (q, case r of Right (Input' _ _) -> r; _ -> Left why))
    instead again known = (again, known)
    askEach _ _ [] = pure []
    askEach solver besides qs = do
      times <- readIORef spent.solverTimeouts
      let (now, later) = splitAt (givingUpAfter - times) qs
      if null now
        then pure [ Right (Unsure ("not asked: the solver already timed out on " <> tshow times <> " combinations of this decision")) | _ <- qs ]
        else (<>) <$> mapConcurrently (askOne solver besides) now <*> askEach solver besides later
    askOne solver besides q = run solver within (scriptFor space [] besides [q]) >>= \case
      Left why -> do
        when ("timeout" `Text.isPrefixOf` why) (atomicModifyIORef' spent.solverTimeouts (\n -> (n + 1, ())))
        pure (Right (Unsure ("the solver gave no answer: " <> why)))
      Right txt -> pure (fromMaybe (Right (Unsure "the solver's output could not be read")) (listToMaybe (repliesIn space txt)))
    filledIn (Just r : more) alone = r : filledIn more alone
    filledIn (Nothing : more) (r : alone) = r : filledIn more alone
    filledIn _ _ = []
    isUnsure = \case Right (Unsure _) -> True; _ -> False

  -- the questions with so many milliseconds for each, and with this to hold besides
  inOneScript solver millis space besides qs = either (const []) (repliesIn space) <$>
    run solver (2 * secs) (scriptFor space [SList [Atom "set-option", Atom ":timeout", Atom (tshow millis)]] besides qs)

  scriptFor space options besides qs = renderScript space.asSpace.obPreamble <> renderScript (options <> concat [ [SList [Atom "push", Atom "1"]] <> [ SList [Atom "assert", x] | x <- besides ] <> space.asScript q <> [SList [Atom "pop", Atom "1"]] | q <- qs ])

  -- each answer is followed by the values, or by the error of asking for
  -- them where there are none; or why the values cannot be written in L4
  repliesIn space txt = go (either (const []) id (parseSExprs txt))
   where
    go = \case
      answer : rest | Just r <- readCheckSat answer -> case (r, rest) of
        (CsSat, SList pairs : more) -> ((`Input'` patternIn pairs) <$> valuesIn space.asSpace pairs) : go more
        (CsUnsat, more) -> Right NoInput : go (dropError more)
        (CsUnknown, more) -> Right (Unsure ("the solver said unknown" <> maybe "" ("; likely cause: " <>) space.asSpace.obNonLinear)) : go (dropError more)
        _ -> []
      _ -> []
    dropError = \case
      SList (Atom "error" : _) : more -> more
      more -> more
    -- what each condition is there, after the values of the inputs
    patternIn pairs = two (drop (length space.asSpace.obFree) [ v == Atom "true" | SList [_, v] <- pairs ])
     where
      two = \case
        given : value : more -> (if given then Just value else Nothing) : two more
        _ -> []

  -- the script is written before the solver's time starts
  run solver limit text = evaluate text >>= oneOf ce.ceSolvers . solver.solverRun limit

  valuesIn ob pairs =
    let values = Map.fromList [ (Text.dropAround (== '|') name, v) | SList [Atom name, v] <- pairs ]
     in for ob.obFree \fv ->
          maybe (Left ("the solver gave no value for " <> fv.fvName)) (liftModelValue ob fv.fvSort)
                (Map.lookup (Text.dropAround (== '|') fv.fvSymbol) values)

  -- What each condition is at each of these inputs, by the evaluator. Each is
  -- worked out once for each value of the inputs that it reads, in batches, one
  -- module evaluation for each, and a batch in which one has no value by halves.
  -- An input at which one runs past its budget ends the decision's coverage
  -- ('ConditionsExhausted').
  patternsAt :: Spent -> [CoverPoint] -> [[Expr Resolved]] -> IO [Pattern']
  patternsAt spent pts cands = fmap List.transpose . for pts $ \p -> do
    let itsPart c = [ x | x@(_, (i, _)) <- c, readsColumn p i ]
        parts = Map.fromList [ (map fst part, map snd part) | part <- map itsPart numbered ]
        byTime = Map.fromListWith (flip (<>)) [ (timeIn part, [(key, part)]) | (key, part) <- Map.toList parts ]
    at <- fmap (Map.fromList . concat) . for (Map.toList byTime) $ \(now, some) ->
      zip (map fst some) . concat <$> for (chunksOf 128 (map snd some)) (valuesOf now (inJust p.cpCondition))
    pure (map (\c -> join (Map.lookup (map fst (itsPart c)) at)) numbered)
   where
    -- every value with a number of its own, as comparing terms takes long
    numbered = foldr (zipWith (:)) (map (const []) cands)
      [ [ (Map.findWithDefault 0 v numbers, (i, v)) | v <- vs ]
      | (i, vs) <- zip columns (List.transpose cands), let numbers = Map.fromList (zip vs [1 :: Int ..]) ]
    valuesOf now e batch = evalExpr spent now (List emptyAnno [ LetIn emptyAnno (concatMap (uncurry bind) c) e | c <- batch ]) >>= \case
      Right nf | Just vs <- listOf nf, length vs == length batch -> pure (map boolOf vs)
      Left (Exhausted why) -> halted False why
      Left (AtLimit why) -> halted True why
      _ | length batch <= 1 -> pure [ Nothing | _ <- batch ]
        | (xs, ys) <- splitAt (length batch `div` 2) batch -> (<>) <$> valuesOf now e xs <*> valuesOf now e ys

     where
      halted atLimit why
        | [c] <- batch = throwIO (ConditionsExhausted atLimit (why <> " at " <> Text.intercalate ", " [ maybe "the time" inputName i <> " = " <> showValue v | (i, v) <- c ]))
        | otherwise = concat <$> for batch (valuesOf now e . pure)

  -- What a candidate gives a value: the inputs, and then the time, if a rule
  -- reads the clock and none was given.
  columns = map Just params <> [Nothing]
  readsColumn p = maybe True (any ((`Set.member` p.cpReads) . getUnique) . (.inNames))
  timeIn values = listToMaybe [ now | (Nothing, v) <- values, Just now <- [clockAt ce.ceProgram v] ]

  bind i v =
    [ LocalDecide emptyAnno
        (MkDecide emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing)
                  (MkAppForm emptyAnno r [] Nothing) v)
    | r <- maybe [] (.inNames) i ]

  -- One evaluation, within its time and its allocation. The result is forced
  -- inside both, so no work escapes them.
  evalExpr spent now e = do
    let config = maybe id (\time c -> c { evalTime = Just time }) now ce.ceInputs.evalConfig
        allowed = ce.ceConfig.allocationLimit
    imported <- case now of
      Nothing -> pure ce.ceInputs.loaded.importEnv
      Just time -> modifyMVar ce.ceClocks \known -> case Map.lookup time known of
        Just env -> pure (known, env)
        Nothing -> (\env -> (Map.insert time env known, env)) <$> withMVar ce.ceTurn (\_ -> evaluateImports config id tc)
    (res, used) <- withMVar ce.ceTurn \_ -> allocating allowed (fromIntegral spent.evalSecs) $ crashSaid $
      execEvalExprInContextOfModule config tc.entityInfo e (imported, tc.module') >>= evaluate . force
    modifyIORef' spent.allocated (+ used)
    pure case res of
      Left OutOfMemory ->
        Left (Exhausted ("it ran past the " <> tshow (allowed `div` (1024 * 1024 * 1024)) <> " GiB an evaluation may allocate (a recursion with no end?)"))
      Left OutOfTime -> Left (Exhausted ("it did not finish within " <> tshow spent.evalSecs <> "s"))
      Right (Left crash) -> Left (Raised ("the evaluator " <> crash))
      Right (Right Nothing) -> Left (Raised "the evaluator gave no result")
      Right (Right (Just d)) -> case d.result of
        Reduction (Reduced nf) -> Right nf
        Reduction (ReducedErrored exc)
          | isLimitStop exc -> Left (AtLimit ("stopped at a limit: " <> clipText 200 (oneLine (Text.unlines (prettyEvalException exc)))))
          | otherwise -> Left (Raised (clipText 120 (oneLine (Text.unlines (prettyEvalException exc)))))
        Reduction (ReducedRefused why)
          | Just ty <- readsNoValue why.message -> Left (RefusedWith ("it reads a value of the type " <> ty <> ", which there is no way to try"))
          | otherwise -> Left (RefusedWith (clipText 120 (oneLine why.message)))
        Reduction (ReducedUndetermined _) -> Left (Raised "the evaluator waits on an input that was not given")
        Assertion _ -> Left (Raised "the evaluator gave an assertion's result")

  listOf = \case
    MkNF v -> spine v
    Omitted -> Nothing
  spine = \case
    ValNil -> Just []
    ValCons hd (MkNF tl) -> (hd :) <$> spine tl
    _ -> Nothing
  boolOf = \case
    MkNF (ValConstructor _ [MkNF (ValBool b)]) -> Just b
    _ -> Nothing

-- | What a solver says of one bucket.
data Reply
  = NoInput
  | Input' [Expr Resolved] Pattern'
    -- ^ and what the conditions are there, where that was asked
  | Unsure Text

-- | A condition in its author's words where the source can be read, as
-- printed where not.
exprText :: Maybe Text -> Expr Resolved -> Text
exprText source e = oneLine (fromMaybe (prettyLayout (carameliseExpr e)) (source >>= \src -> writtenText src e))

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
  , enStopped :: Bool
    -- ^ one of the evaluator's limits stopped the conditions, so that nothing
    -- is known of the decision: left open, as an undecided bucket is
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
  | any hasUndecided covers || any (.enStopped) es = ExitFailure 2
  | any coarse es = ExitFailure 3
  -- a run that covered nothing is not a complete one
  | null covers = ExitFailure 3
  | otherwise = ExitSuccess
 where
  covers = [ c | Entry { enResult = Covered c } <- es ]
  coarse e = case e.enResult of
    NotCovered _ -> True
    Covered c -> c.cvLevel /= LeafLevel || not (null c.cvApart)

hasUndecided :: Cover -> Bool
hasUndecided c = isJust c.cvMissing || or [ True | Bucket _ (Undecided _) <- c.cvBuckets ]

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
      <> [ "    " <> yellow style ("covered without the conditions in its answers: " <> why) | OutsideAnswers why <- [c.cvLevel] ]
      <> [ "    " <> yellow style "left out: " <> Text.intercalate ", " c.cvLeftOut | not (null c.cvLeftOut) ]
      <> [ "    " <> yellow style ("left out, in " <> partWithInputs <> ": ") <> Text.intercalate ", " c.cvApart | not (null c.cvApart) ]
      <> [ "    " <> dim style ("  " <> apartAdvice) | not (null c.cvApart) ]
      <> [ "    " <> yellow style "not read by any condition below (tried at the same values as any input of the same kind, so the answers below may vary with them): " <> Text.intercalate ", " c.cvUnread
         | not (null c.cvUnread) ]
      <> [ "    " <> dim style (padRight idWidth (pointId i)) <> "  " <> p.cpText
           <> maybe "" (\r -> dim style ("  " <> tshow r.start.line <> ":" <> tshow r.start.column)) p.cpRange
         | (i, p) <- zip [1 :: Int ..] c.cvPoints ]
      <> [ "    " <> dim style (Text.unwords [ padRight idWidth (pointId i) | i <- [1 .. length c.cvPoints] ]) ]
      <> concatMap (bucketLines style cfg shownInputs idWidth) (shownBuckets cfg c)
      <> [ "    " <> dim style (noValueMark <> "  the condition has no value there: it raises, REFUSEs, or is about what is not there") | any (any isNothing . (.bkAssignment)) c.cvBuckets ]
      <> omitted style cfg c
      <> concatMap (edgeLines style c.cvInputs) c.cvEdges
      <> concatMap (sameEdgeLines style c.cvInputs) c.cvSameEdges
      <> [ "    " <> l | Just m <- [c.cvMissingDay], l <- missingDayLines style c.cvInputs m ]
      <> [ "    " <> yellow style ("a combination with " <> noValueMark <> " may be missing: ") <> why | Just why <- [c.cvMissing] ]
      <> [ "    " <> l | not (null c.cvOpen), l <- (if isJust c.cvMissing then "that depends on:" else "what is undecided depends on:") : reasonLines style c.cvOpen ]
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
       in [ if Set.member n pointTexts then Nothing else Just n | n <- c.cvInputs ]
    _ -> map Just e.enParams

-- | What the conditions that are not counted are in, and what to do about it.
partWithInputs, apartAdvice :: Text
partWithInputs = "a local definition or function with inputs of its own"
apartAdvice = "make that a rule of its own to have it covered"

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

-- | What the decision gives at a witness.
gives :: Style -> Row -> Text
gives style r = case r.rowAnswer of
  NotEvaluated -> dim style "not evaluated (the decision ran past its budget too often)"
  Answer a -> dim style "gives " <> a
  Raises e -> dim style "gives " <> red style ("an error: " <> e)
  Refuses why -> dim style "gives " <> cyan style ("a refusal: " <> why)
  NoAnswer why -> dim style "gives " <> yellow style ("no answer: " <> why)

-- | Where a condition changes: what the other inputs are, and then the last
-- value of the one that is moved before the change, and the first after it, with
-- what the condition and the decision are.
edgeLines :: Style -> [Text] -> Edge -> [Text]
edgeLines style params edge@(Edge i k _) =
  ("    " <> dim style "the edge of " <> pointId (i + 1) <> otherInputs style params [k] edge) : edgeRows style params True edge

-- | The same for an edge that several days share. What the decision gives is said
-- only where it is the same for all of them.
sameEdgeLines :: Style -> [Text] -> SameEdge -> [Text]
sameEdgeLines style params same@SameEdge { seEdge = edge@(Edge i k _) } =
  ("    " <> yellow style (pointId (i + 1) <> " changes on the same day for ") <> Text.concat (take 1 (drop same.seInput params)) <> " = " <> listed <> otherInputs style params [same.seInput, k] edge)
    : edgeRows style params same.seSameAnswers edge
 where
  listed = Text.intercalate " and " (map (\case { ds@(a : _ : _ : _) -> a <> " to " <> Text.concat (take 1 (reverse ds)); ds -> Text.intercalate " and " ds }) same.seValues)

-- | What the inputs are at an edge, besides these.
otherInputs :: Style -> [Text] -> [Int] -> Edge -> Text
otherInputs style params but (Edge _ _ rows) = if null others then "" else dim style ", at " <> Text.intercalate ", " others
 where others = [ n <> " = " <> v | (r, _) <- take 1 rows, (j, (n, v)) <- zip [0 ..] (zip params r.rowArgsText), j `notElem` but ]

-- | The input that is moved, what the condition is, and with that what the decision
-- gives.
edgeRows :: Style -> [Text] -> Bool -> Edge -> [Text]
edgeRows style params withAnswers (Edge _ k rows) =
  [ "      " <> padRight width v <> "  " <> (if b then green style "T" else red style "F") <> (if withAnswers then "  " <> gives style r else "") | ((r, b), v) <- zip rows moved ]
 where
  moved = [ n <> " = " <> v | (r, _) <- rows, (n, v) <- take 1 (drop k (zip params r.rowArgsText)) ]
  width = maximum (0 : map Text.length moved)

missingDayLines :: Style -> [Text] -> MissingDayAt -> [Text]
missingDayLines style params (MissingDayAt i args b way) =
  [ yellow style (pointId (i + 1) <> " depends on a day that does not exist") <> ", at " <> Text.intercalate ", " [ n <> " = " <> v | (n, v) <- zip params args ]
  , dim style ("  " <> truth b <> ", as " <> countedAs way <> "; " <> truth (not b) <> ", " <> countedElse way) ]
 where
  truth x = if x then "TRUE" else "FALSE"

-- | TRUE first, then FALSE, then no value.
inOrder :: [Bucket] -> [Bucket]
inOrder = sortOn (map (maybe (2 :: Int) (\b -> if b then 0 else 1)) . (.bkAssignment))

noValueMark :: Text
noValueMark = "–"

shownBuckets :: CoverageConfig -> Cover -> [Bucket]
shownBuckets cfg c = [ b | b <- sorted, keep b ]
 where
  sorted = inOrder c.cvBuckets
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
    "" -> gives style r
    w -> w <> "  " <> gives style r
  row = "    " <> Text.unwords [ padRight idWidth (case x of Just True -> green style "T"; Just False -> red style "F"; Nothing -> yellow style noValueMark) | x <- b.bkAssignment ] <> "   "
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
               <> [ yellow style (tshow rung <> " by conditions as written") | rung > 0 ]
               <> [ yellow style (tshow apart <> " with a condition left out") | apart > 0 ]
               <> [ yellow style (tshow missing <> " with a combination that may be missing") | missing > 0 ]
               <> [ yellow style (tshow partly <> " without the conditions in " <> (if partly == 1 then "its" else "their") <> " answers") | partly > 0 ] )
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
  rung = length [ () | c <- covers, RungLevel _ <- [c.cvLevel] ]
  apart = length [ () | c <- covers, not (null c.cvApart) ]
  missing = length [ () | c <- covers, isJust c.cvMissing ]
  partly = length [ () | c <- covers, OutsideAnswers _ <- [c.cvLevel] ]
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
    , "level" .= (case c.cvLevel of LeafLevel -> "leaf" :: Text; OutsideAnswers _ -> "outside answers"; RungLevel _ -> "rung")
    , "levelReason" .= (case c.cvLevel of LeafLevel -> Nothing; OutsideAnswers why -> Just why; RungLevel why -> Just why)
    , "conditionsLeftOut" .= (c.cvLeftOut <> c.cvApart)
    , "mayBeMissing" .= c.cvMissing
    , "inputs" .= e.enParams
    , "inputsNoConditionReads" .= c.cvUnread
    , "undecidedDependsOn" .= map reasonJson c.cvOpen
    , "ignoredFields" .= [ Aeson.object [ "field" .= f, "type" .= ty ] | (f, ty) <- c.cvIgnored ]
    , "coverPoints" .=
        [ Aeson.object
            [ "id" .= pointId i, "text" .= p.cpText
            , "at" .= fmap (\r -> Aeson.object ["line" .= r.start.line, "column" .= r.start.column]) p.cpRange ]
        | (i, p) <- zip [1 :: Int ..] c.cvPoints ]
    , "buckets" .= [ bucketJson c.cvInputs b | b <- inOrder c.cvBuckets ]
    , "edges" .= [ Aeson.object (edgeJson edge) | edge <- c.cvEdges ]
    , "sameEdges" .=
        [ Aeson.object (("for" .= Aeson.object ["input" .= listToMaybe (drop from c.cvInputs), "values" .= concat days]) : edgeJson edge)
        | SameEdge { seInput = from, seValues = days, seEdge = edge } <- c.cvSameEdges ]
    , "missingDay" .= fmap (\(MissingDayAt i args b way) -> Aeson.object
        [ "coverPoint" .= pointId (i + 1), "inputs" .= inputsJson c.cvInputs args
        , "is" .= b, "otherwise" .= not b
        , "counted" .= [ case w of { LastOfMonth -> "lastOfMonth" :: Text; IntoNextMonth -> "intoNextMonth" } | w <- Set.toList way ] ]) c.cvMissingDay
    ]
   where
    edgeJson (Edge i k rows) =
      [ "coverPoint" .= pointId (i + 1), "input" .= listToMaybe (drop k c.cvInputs)
      , "between" .= [ Aeson.object (("is" .= b) : witnessJson c.cvInputs row) | (row, b) <- rows ] ]

inputsJson :: [Text] -> [Text] -> Aeson.Value
inputsJson params args = Aeson.object [ Key.fromText n .= v | (n, v) <- zip params args ]

witnessJson :: [Text] -> Row -> [Aeson.Pair]
witnessJson params r =
  [ "inputs" .= inputsJson params r.rowArgsText
  , "answer" .= case r.rowAnswer of Answer a -> Just a; _ -> Nothing
  , "error" .= case r.rowAnswer of Raises e -> Just e; _ -> Nothing
  , "refusal" .= case r.rowAnswer of Refuses why -> Just why; _ -> Nothing
  , "noAnswer" .= case r.rowAnswer of NoAnswer why -> Just why; _ -> Nothing
  , "evaluated" .= (r.rowAnswer /= NotEvaluated) ]

bucketJson :: [Text] -> Bucket -> Aeson.Value
bucketJson params b = Aeson.object (("assignment" .= b.bkAssignment) : case b.bkStatus of
  Impossible -> [ "status" .= ("impossible" :: Text) ]
  Undecided why -> [ "status" .= ("undecided" :: Text), "why" .= why ]
  Witnessed rows ->
    [ "status" .= ("witnessed" :: Text)
    , "witnesses" .=
        [ Aeson.object (witnessJson params r <> [ "foundBySolver" .= r.rowFromSolver ])
        | r <- rows ]
    ])

-- | Strip the backticks L4 uses to quote identifiers containing spaces.
stripBackticks :: Text -> Text
stripBackticks t = fromMaybe t (Text.stripPrefix "`" t >>= Text.stripSuffix "`")

tshow :: Show a => a -> Text
tshow = Text.pack . show

-- | At most @limit@ points of the product of the candidate sets: all of it
-- when it is that small, otherwise a spread across it, the same on every run.
-- Each input goes through all its values, in steps of about 0.618 of them,
-- before it has one again, and starts each round at another place, so that two
-- inputs do not go through theirs together.
samplePointsUpTo :: Int -> [[a]] -> [[a]]
samplePointsUpTo limit candidates
  | any null candidates = []
  | total <= toInteger limit = [ pick (mixedRadix k) | k <- [0 .. fromInteger total - 1] ]
  | otherwise = map pick (nubOrd [ [ place j n k | (j, n) <- zip [1 ..] sizes ] | k <- [0 .. limit - 1] ])
 where
  values = map Seq.fromList candidates
  sizes = map Seq.length values
  total = product (map toInteger sizes)
  pick = zipWith Seq.index values
  mixedRadix k = snd (mapAccumL quotRem k sizes)
  place j n k = (k `mod` n * stride n + start (k `div` n) j) `mod` n
  stride n = head' [ s | s <- [max 1 (n * 618 `div` 1000) ..], gcd s n == 1 ]
  head' = foldr const 1
  start r j = if r == 0 then 0 else scrambled (r * 64 + j)
  scrambled x = fromIntegral ((step (step (fromIntegral x * 0x9E3779B97F4A7C15) 30 * 0xBF58476D1CE4E5B9) 27 :: Word64) `div` 4294967296)
  step w by = w `xor` (w `shiftR` by)
