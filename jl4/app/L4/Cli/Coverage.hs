{-# LANGUAGE PatternSynonyms #-}
-- | Coverage buckets for one decision, backend-neutral: what the Catala
-- witness gate ("L4.Cli.CatalaWitness") and a standalone coverage report both
-- stand on (CATALA-EXPORT-SPEC §8.4; VERIFICATION-BACKEND-LOWERING-SPEC R-V10).
--
-- A __cover point__ is a condition the decision branches on, and a __bucket__
-- is one combination of truth values of all the cover points. The cover points
-- are the /leaves/ of the rungs: the conditions that are not themselves made
-- of @AND@, @OR@ or @NOT@, as the ladder diagram and @l4 verify@ draw them, so
-- @a OR b@ is two cover points and a leaf used in two rungs is one. Each
-- bucket ends up in exactly one of three states:
--
-- * 'Witnessed': at least one input realises it, found among a fixed set of
--   candidates and confirmed by the jl4 evaluator, which also gives the
--   decision's answer there;
-- * 'Impossible': no input realises it, which a solver proved;
-- * 'Undecided': neither, with the reason.
--
-- Two oracles with fixed jobs, and neither is a second semantics of the rule:
--
-- * the jl4 evaluator decides which bucket a candidate input realises, and
--   what the decision answers at a witness;
-- * the solver only proves a bucket impossible, and finds a witness when no
--   candidate realises one (that witness is replayed through the evaluator
--   before it is used, and 'rowFromSolver' says where it came from).
--
-- Candidates come from a fixed set ('sampleValues': each number literal
-- reached in lowering the cover points, the bodies of the rules they call
-- included, one either side of it, and zero; both Booleans; every
-- constructor, over its fields' samples, two levels deep; for a DATE, the
-- dates written as @DATE_FROM_DMY@ in the cover points and in the rules they
-- call, the day either side of each, and a fixed list about leap days, the
-- ends of months and years, and year 0 and before it), combined by
-- 'samplePointsUpTo', every combination up to 'candidateLimit' and a spread
-- past it. A witness found among them does not depend on which solver, or
-- which version of it, is installed; a bucket that no candidate realises
-- takes the solver's model as its witness ('viaSolver'), and that one does,
-- as do the solver's own claims of 'Impossible'.
-- When some parameter's type has no sample within two levels (a record
-- nested three deep), the candidate set is empty, for every parameter, and
-- every witness is the solver's. (Corrected 2026-11-25; this said before
-- that the witnesses never depend on the solver.)
-- Which dates are read is 'ceReadDates': the standalone report reads a DATE and a day
-- number, the Catala witness gate neither.
--
-- __Operators.__ The leaves come from the ladder diagram, which reads a call of an
-- operator (@__GEQ__@, @__PLUS__@, @__AND__@ and the others of the 15 names that
-- 'L4.Desugar.carameliseNode' knows) back as the built-in's node only where the call
-- is of the built-in that the checker resolved ('L4.Desugar.carameliseExprByUnique',
-- asked of the diagram by 'LadderViz.withReadBackByIdentity'), and not by the
-- spelling of the callee (legalese/l4-ide#1133). A definition of the same name (a
-- rule of the file, a local one, a function that a lambda or a LET binds, a library's
-- overload) is a different function, and its call stays a call, lowered as any call
-- is: by the body of a rule of the file or of a library, and refused by name where it
-- is a local definition that takes parameters or a function value. One reading by
-- spelling is left, the split of a decision's body into rungs ('L4.Coverage.Rungs':
-- @asAnd@ and @asNot@ go by the name @__AND__@ and @__NOT__@).
--
-- __Leaf level, and when it is not used.__ The cross over leaves is the
-- finer model, and it is used unless one of these holds, in which case the
-- decision is covered at 'RungLevel' (the rung conditions as written), with
-- the reason in the result:
--
-- * the ladder diagram cannot break the rungs down, or a leaf has no
--   expression to evaluate;
-- * there are more leaves than 'atomLimit';
-- * a leaf raises at an input where its rung is decided without reaching it
--   (@x /= 0 AND 10 / x > 2@ at @x = 0@): that input would land in no leaf
--   bucket, and a cross over leaves that loses a reachable input is worse
--   than a coarser model that keeps it. This is checked at the candidate
--   inputs only, and only where every rung has a value there: the rungs are
--   evaluated as one list, which raises as a whole, so the check misses an
--   input that is not a candidate and a guard in one rung at an input where
--   another rung raises;
-- * a leaf raises at an input where L4 answers, by an earlier arm, and no
--   other candidate, at which every leaf gives a truth value, agrees with
--   that input on the leaves of the rungs L4 evaluates there (each rung up
--   to the one that settles the answer) that give one: no bucket witnessed
--   by a candidate holds the answer at that input, and a solver could prove
--   the buckets that would hold it impossible (see 'lostAnswer'; where the
--   rungs fail the same way, the decision is not covered, and
--   'ucLostAnswer' says so). Only the candidates that were tried are checked
--   this way: an input that is not a candidate and a candidate left out
--   because it goes over the step bound, because a count was spent or
--   because it holds a value that the probe found heavy are not, so a bucket reported
--   'Impossible' may be one that the decision answers at such an input where a
--   condition raises (found by an adversarial pass, 2026-12-19; not fixed: it
--   would need an input where a condition is undefined and the decision still
--   answers, which is a solver question over the definedness of the leaves, and
--   the arms of a BRANCH evaluated lazily). Where a candidate is checked and
--   L4's answer there, a rung or a condition compared goes over the step
--   bound, the check fails at that level, since it is not known whether an answer
--   is lost, and the decision is read at rung level (not covered where the rungs
--   fail the same way) ('couldNotCheck', which says that a condition went over the bound
--   "on its own": a condition that L4 skips at the input, in a rung it reaches,
--   is compared and evaluated alone all the same); and after 'lostBudget' of its
--   evaluations (L4's answer, a rung, a condition compared) that take more than
--   'cheapSteps' steps, whatever they give, the check stops and fails at that
--   level, with the same consequence ('stoppedWhy'). The check has a bound of its own
--   ('ceLostBound'): the report's @--max-steps@, so that @none@ removes it, and
--   in the Catala gate, which has no step bound for its searches,
--   'stepBoundDefault';
-- * the caller asked to fall back when some bucket is undecided
--   ('ceFallbackOnUndecided'), and one is.
module L4.Cli.Coverage
  ( CoverEnv (..)
  , CoverTarget (..)
  , Uncovered (..)
  , Level (..)
  , CoverPoint (..)
  , Row (..)
  , BucketStatus (..)
  , Bucket (..)
  , Cover (..)
  , coverTarget
  , hasUndecided
  , atomLimit
  , perCombination
  , stopBudget
  , probeBudget
  , answerBudget
  , lostBudget
  , cheapSteps
  , stepBoundDefault
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import L4.Annotation (emptyAnno, getAnno, rangeOf)
import L4.Coverage.Rungs (peelProvisos, rungHolding)
import qualified L4.Decision.QueryPlan as QP
import L4.Evaluate.ValueLazy (Environment, NF (..), Value (..))
import L4.EvaluateLazy (EvalConfig (..), EvalDirectiveResult (..), EvalDirectiveValue (..), ReductionOutcome (..), execEvalExprInContextOfModule)
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.EvaluateLazy.Exceptions (Budget (..), EvalException (..), InternalEvalException (..), LimitStopped (..), UserEvalException (..), isLimitStop, prettyEvalException)
import Control.Exception (handle, throwIO)
import L4.Parser.SrcSpan (SrcRange)
import L4.Print (prettyLayout)
import L4.Prove.Lower
import L4.Prove.Smt
import L4.Syntax
import qualified LSP.L4.Rules as Rules
import qualified LSP.L4.Viz.Ladder as LadderViz
import qualified LSP.L4.Viz.QueryPlan as VizQP
import qualified LSP.L4.Viz.VizExpr as VizExpr
import qualified Language.LSP.Protocol.Types as LSP

import L4.Cli.Prove (Solver (..), samplePointsUpTo)

-- | More cover points than this is 2^n buckets too many to decide one by one.
-- Counted in leaves; a decision past it is covered at rung level, and past it
-- there too it is not covered at all. (Ruled, CATALA-EXPORT-SPEC §8.4.)
atomLimit :: Int
atomLimit = 12

-- | At most this many candidate inputs per decision are evaluated.
candidateLimit :: Integer
candidateLimit = 4096

-- | After this many evaluations of one search of a decision that went over the step bound (a batch of candidates, a
-- candidate on its own, a replay of the solver's witness; the replay of that witness in a window is the same replay and is not
-- counted again), the search tries no more candidates and replays no more of the
-- solver's witnesses; what is left is not tried, or undecided, and never impossible. It does not count the evaluations of
-- the probe for heavy values ('probeBudget') or the answers at witnesses ('answerBudget'), each of which has a count of its
-- own. A decision that is read at rung level after the leaf level has two searches, each with counts of its own. 8 is the
-- smaller of 8 and 16 that meets the acceptance of legalese/l4-ide#1173 (decided by Claude 2026-12-22, pending Meng's review).
stopBudget :: Int
stopBudget = 8

-- | After this many evaluations that went over the step bound in the probe for heavy values ('heavyValues': the evaluation
-- at the first values, and each value found heavy), the probe looks at no more values: those it has not looked at are not
-- tried, are counted as not tried, and are never impossible; the values it found light are tried, by a search whose
-- 'stopBudget' the probe did not use. 16 is twice the budget of the search (decided by Claude 2026-12-22, pending Meng's
-- review): 12, 16 and 24 all try the light candidates of a decision with nine heavy values of one input, 8 does not (C1 of
-- item 12 of the amendment "@l4 coverage@ reads day numbers" in VERIFICATION-BACKEND-LOWERING-SPEC), and 16 is the smaller of
-- 2 and 3 times the search's.
probeBudget :: Int
probeBudget = 2 * stopBudget

-- | After this many answers at witnesses that went over the step bound, in one search, no more witnesses' answers are
-- worked out ('answerFirsts', 'answerRest'): the first witness of every bucket, and the solver's witness of each bucket that
-- no candidate realises, come first, then the next witnesses of a bucket with no answer yet, then the rest, so that what is
-- left out is the later witnesses of a bucket before the only one of another. A bucket with no answer worked out is undecided,
-- never impossible. 40 is 5 times the search's count (decided by Claude 2026-12-22, pending Meng's review): at 8, 16, 32 and
-- 64 the adversarial round's L1 (answers over the bound at 15 of the 16 values of one input) shows every witness within the
-- bound from 32 up, and at 32 one of the 8 combinations of the round's d2 that have every witness over the bound (33 witnesses
-- in all) was left with one not worked out, so that its row could not say that every witness went over; from 33 up it can, and
-- 40 is the first multiple of 8 above (W2 of item 12 of the amendment "@l4 coverage@ reads day numbers" in
-- VERIFICATION-BACKEND-LOWERING-SPEC).
answerBudget :: Int
answerBudget = 5 * stopBudget

-- | After this many evaluations of the check of a later arm that raises ('lostAnswer': L4's answer at an input at which a
-- condition raises, a rung it walks, a condition it compares) that took more than 'cheapSteps' steps, whatever they gave, in one
-- search, no more are worked out, and the check fails at that level (the decision is read at rung level, and is not covered
-- where the rungs fail the same way). Each takes at most the bound, so this limits what that
-- check costs, which no other count does: they count evaluations that went over the bound, and these may stay under it
-- (decided by Claude 2026-12-23, pending Meng's review, after two reproducers: a decision with 2058 inputs whose answer
-- raises after about 85,000 steps, which ran past 120 s, and then, since the count began with the answers alone, one with 238
-- inputs at each of which a condition L4 does not evaluate counts 45,000 months, which was killed at 120 s). 8 is the search's
-- count. Where the check has no bound ('ceLostBound'), which is @--max-steps none@ in the standalone report, there is no count.
lostBudget :: Int
lostBudget = stopBudget

-- | An evaluation of the check that takes no more than this many steps is not counted in 'lostBudget'. 1,000 steps take about
-- 5 ms, so 4096 candidates at most under it cost about 20 s for each evaluation that a candidate needs, where the bound itself,
-- 100,000, takes about 0.5 s (measured 2026-12-23: 4 nested calls of a rule of 16,384 steps took 0.4 s).
cheapSteps :: Int
cheapSteps = 1000

-- | With a step bound, a batch of k candidates has min k 'batchAllowance' times the bound for all of them together, and a
-- batch is at most 'batchChunk' candidates (decided by Claude 2026-12-22, pending Meng's review). With 1, a candidate that
-- goes over the bound on its own cannot ride in a batch: the batch goes over and is retried one by one, so a candidate that goes
-- over the bound alone is never tried in a batch, and a batch that fails wastes at most the bound. (Others are not tried too: those
-- that hold a value the probe found heavy or did not look at, and, once the search's count is spent, those that are left.)
batchAllowance, batchChunk :: Int
batchAllowance = 1
batchChunk = 16

-- | At most this many witnesses per bucket, in candidate order. More than one,
-- because the candidates for a number include the literal a condition compares
-- with as well as one either side of it, and only a witness AT the literal
-- shows an edit from @>@ to @>=@ (audit of #784, finding 7). (Assumed, not
-- ruled.)
perCombination :: Int
perCombination = 8

-- | The widths of the windows that 'viaSolver' tries, in turn, for a number input whose solver witness went over the step
-- bound: 16, 64, 256 and so on by fours, up to four times the sum of the numbers the rule writes (and 16), which is the last.
-- The sum is wide enough that a comparison of an input with a sum of the rule's literals still has a witness in the last
-- window, and narrow enough that a combination that needs a number far past anything the rule writes (a month
-- of a million, from a date in the year 100000) has none in any. Narrowest first, because what a step
-- count grows with is the size of a number, and the first width at which the combination has a model is the cheapest by
-- about a factor of four. (Decided by Claude 2026-12-30, pending Meng's review.)
windowWidths :: [Rational] -> [Rational]
windowWidths literals = takeWhile (< top) [ fromInteger (16 * 4 ^ j) | j <- [0 :: Int ..] ] <> [top]
 where
  top = 4 * (16 + sum (map abs literals))

-- | What a coverage run needs from the file it reads.
data CoverEnv ans = CoverEnv
  { ceEval :: EvalConfig
  , ceTc :: Rules.TypeCheckResult
  , ceImportEnv :: Environment
  , ceSolver :: Maybe Solver
  , ceSolverSecs :: Int
  , ceAnswer :: NF -> Maybe ans
    -- ^ how the caller renders the decision's answer at a witness; 'Nothing'
    -- leaves the bucket undecided
  , ceFallbackOnUndecided :: Bool
    -- ^ cover at rung level when the leaf cross leaves any bucket undecided,
    -- for a caller that needs every bucket decided (the Catala gate)
  , ceReadDates :: Bool
    -- ^ read a DATE and a day number ('AtomsReadDates'), which the standalone report
    -- does; the Catala gate does not, because its lowering has no counterpart for the
    -- date a witness is written as (@DATE_FROM_DMY@), or for a day number.
  , ceStepBound :: Maybe Int
    -- ^ the most steps ('maxClosureApplications') one candidate input may take to
    -- evaluate, and a witness's answer, and the replay of a solver's witness; 'Nothing' sets
    -- none, and an evaluation that goes over a limit then stops the decision, as it always
    -- has ('LimitStopped'). With a bound, a batch of candidates has it for all of them together
    -- ('batchAllowance'), a candidate that goes over it on its own is not tried, and neither is one that
    -- holds a value that goes over it ('heavyValues'; see 'cvDropped'). Three counts of evaluations that went over it
    -- stop what they count: the probe's ('probeBudget'), the search's ('stopBudget') and the answers' ('answerBudget').
    -- The standalone report sets it (decided by Claude 2026-12-22, pending Meng's review), the Catala gate does not.
  , ceLostBound :: Maybe Int
    -- ^ the most steps one evaluation of the check of a later arm that raises ('lostAnswer') may take: L4's answer at an input at
    -- which a condition raises, and the rungs and conditions it compares there. 'Nothing' sets none, and the check then has no
    -- first try and no count ('cheapSteps', 'lostBudget'). The standalone report gives it the value of 'ceStepBound', so that
    -- @--max-steps none@ removes it too; the Catala gate, which sets no step bound, gives it 'stepBoundDefault', since this check
    -- works the answer out at every input where a condition raises and no candidate agrees, and its own searches do not (decided
    -- by Claude 2026-12-23, pending Meng's review, after a reproducer, a rule whose answer takes about 960,000 steps and then
    -- raises at each of 81 inputs, that the gate ran past 120 s and 2 GB on).
  }

-- | The default of @--max-steps@, and the bound that the Catala gate gives the check of a later arm that raises.
stepBoundDefault :: Int
stepBoundDefault = 100000

-- | One decision to cover: its rungs, the conditions it branches on.
data CoverTarget = CoverTarget
  { ctName :: Resolved
  , ctDecide :: Decide Resolved
  , ctParams :: [(Resolved, Maybe (Type' Resolved))]
    -- ^ each parameter's binding occurrences, with its declared type
  , ctAppArgs :: [Resolved]
  , ctRungs :: [Expr Resolved]
  , ctReadsAssumes :: Bool
  }

-- | What the cover points are.
data Level
  = LeafLevel
  | RungLevel Text
    -- ^ the rungs as written, and why the leaves could not be used
  deriving stock (Eq, Show)

data CoverPoint = CoverPoint
  { cpExpr :: Expr Resolved
  , cpText :: Text
  , cpAtomId :: Maybe Text
    -- ^ the id @l4 verify@ and the wizard give this leaf; 'Nothing' at rung level
  , cpRange :: Maybe SrcRange
  }

data Row ans = Row
  { rowArgs :: [Expr Resolved]
  , rowArgsText :: [Text]
  , rowAnswer :: ans
  , rowFromSolver :: Bool
  }

data BucketStatus ans
  = Witnessed [Row ans] Int
    -- ^ the rows of the witnesses whose answer was worked out, and how many more witnesses (of the at most
    -- 'perCombination') there were whose answer was not: it went over the step bound, or the answers that did had spent
    -- their 'answerBudget'. 0 where there is no bound.
  | Impossible
  | Undecided Text

data Bucket ans = Bucket
  { bkAssignment :: [Bool]
    -- ^ one truth value per cover point, in order
  , bkStatus :: BucketStatus ans
  }

data Cover ans = Cover
  { cvLevel :: Level
  , cvPoints :: [CoverPoint]
  , cvBuckets :: [Bucket ans]
    -- ^ every combination, the first cover point varying fastest
  , cvDropped :: Int
    -- ^ the candidate inputs not tried, because evaluating one on its own took more
    -- steps than 'ceStepBound', or because it holds a value of an input at which an
    -- evaluation took more ('heavyValues'); 0 where there is no bound. Such a candidate
    -- is no witness and says nothing about a condition, in either evaluation of it, so it
    -- is left out of both. It is never the reason a bucket is 'Impossible': only the
    -- solver's @unsat@ is, and a bucket that no tried candidate realises goes to the
    -- solver as any other does.
  , cvByBudget :: Int
    -- ^ of the 'cvDropped', those that were left out because the search had spent its 'stopBudget' (not evaluated).
  , cvByProbe :: Int
    -- ^ of the 'cvDropped', those that hold a value that the probe did not look at, its 'probeBudget' being spent.
  , cvBudgetSpent :: Bool
    -- ^ the search stopped trying candidates and replaying the solver's witnesses because 'stopBudget' of its evaluations
    -- went over the step bound (the final search: the leaf level's, or the rung level's where that was read after it). Never
    -- the reason for 'Impossible'. The answers at witnesses have a count of their own ('answerBudget'), which this does
    -- not say.
  , cvProbeSpent :: Bool
    -- ^ the probe for heavy values stopped looking at values because 'probeBudget' of its evaluations went over the bound.
  }

hasUndecided :: Cover ans -> Bool
hasUndecided c = or [ True | Bucket _ (Undecided _) <- c.cvBuckets ]

-- | Why the walk over the rungs of 'lostAnswer' stopped: a rung went over the check's bound, or its count was spent.
data Halt = HaltOver Text | HaltSpent

-- | Why a decision is not covered.
data Uncovered = Uncovered
  { ucWhy :: Text
  , ucLostAnswer :: Bool
    -- ^ the leaves, or the rungs, lost an answer: L4 answers at an input
    -- tried, a later condition raises there, and no bucket witnessed by
    -- another input holds that answer ('lostAnswer'). The Catala gate does
    -- not ship a ladder then.
  }

plainly :: Text -> Uncovered
plainly why = Uncovered why False

-- | Cover one decision. 'Left' says why not even the rungs could be covered.
-- An evaluation stopped at a limit other than the step bound (decided by Claude 2026-11-21, pending Meng's review: L2 extension, choice 2)
-- is one such reason: read as "raises", it would drop that input or blame a condition for it. Where there is a step bound, a stop at
-- it leaves that candidate out and counts it ('cvDropped'); without one, it is a reason as well.
coverTarget :: CoverEnv ans -> CoverTarget -> IO (Either Uncovered (Cover ans))
coverTarget ce t =
  handle (\ (LimitStopped why) -> pure (Left (plainly ("the evaluator stopped at a limit at an input it tried: " <> why))))
    (coverTargetWith ce t)

coverTargetWith :: forall ans. CoverEnv ans -> CoverTarget -> IO (Either Uncovered (Cover ans))
coverTargetWith ce t
  | t.ctReadsAssumes = pure (Left (plainly "it reads an ASSUME, which a witness input cannot supply"))
  | otherwise = case traverse paramOf (zip t.ctParams (map Just t.ctAppArgs <> repeat Nothing)) of
      Nothing -> pure (Left (plainly "a parameter has no declared type"))
      Just params -> do
        leaf <- leafLevel params
        case leaf of
          Right c
            | ce.ceFallbackOnUndecided, (why : _) <- [ w | Bucket _ (Undecided w) <- c.cvBuckets ] ->
                rungLevel params ("a combination of the leaves could not be decided: " <> why)
            | otherwise -> pure (Right c)
          -- an answer the leaves lost stays lost if the rungs fail too, whatever their own reason
          Left u -> either (\ u' -> Left (Uncovered u'.ucWhy (u'.ucLostAnswer || u.ucLostAnswer))) Right
                      <$> rungLevel params u.ucWhy
 where
  tc = ce.ceTc
  mods = tc.module' : map (.module') (Rules.transitiveDependencies tc)
  env = mkProveEnv mods (tc.entityInfo <> foldMap (.entityInfo) (Rules.transitiveDependencies tc))

  atomDates = if ce.ceReadDates then AtomsReadDates else AtomsRefuseDates

  paramOf ((given, mty), mapp) = do
    ty <- mty
    let extra = [ a | Just a <- [mapp], getUnique a /= getUnique given ]
    pure (given : extra, ty)

  ---------------------------------------------------------------------------
  -- The two levels
  ---------------------------------------------------------------------------

  rungPoints =
    [ CoverPoint { cpExpr = r, cpText = oneLine (prettyLayout r), cpAtomId = Nothing, cpRange = rangeOf r }
    | r <- t.ctRungs ]

  rungLevel params why
    | length t.ctRungs > atomLimit =
        pure (Left (plainly (tshow (length t.ctRungs) <> " atomic conditions, past the witness gate's limit of " <> tshow atomLimit)))
    -- the rungs are the conditions as the checker wrote them: a call is the call of the definition it chose
    | otherwise = case lowerAtoms env atomDates params t.ctRungs of
        Left w -> pure (Left (plainly w))
        Right space -> do
          (r, tl) <- search params rungPoints space Nothing (map Just [0 ..])
          pure (fmap (\ bs -> mkCover (RungLevel why) rungPoints bs tl) r)

  leafLevel params = case leavesOf of
    Left why -> pure (Left (plainly why))
    Right pts
      | null pts -> pure (Left (plainly "the rungs have no condition to cover"))
      | length pts > atomLimit ->
          pure (Left (plainly (tshow (length pts) <> " leaf conditions, past the limit of " <> tshow atomLimit)))
      -- the leaves are what the ladder diagram read back, an operator as the built-in's node only where the call is of the built-in
      | otherwise -> case lowerAtoms env atomDates params (map (.cpExpr) pts) of
          Left why -> pure (Left (plainly why))
          Right space -> do
            (r, tl) <- search params pts space (Just t.ctRungs) (map (rungHolding t.ctRungs . (.cpExpr)) pts)
            pure (fmap (\ bs -> mkCover LeafLevel pts bs tl) r)

  mkCover lvl pts bs tl = Cover
    { cvLevel = lvl, cvPoints = pts, cvBuckets = bs
    , cvDropped = tl.tlDropped, cvByBudget = tl.tlByBudget, cvByProbe = tl.tlByProbe
    , cvBudgetSpent = tl.tlBudgetSpent, cvProbeSpent = tl.tlProbeSpent }

  ---------------------------------------------------------------------------
  -- Leaves, as the ladder diagram draws them
  ---------------------------------------------------------------------------

  -- One diagram of the rungs joined by AND, so every leaf is keyed in one
  -- numbering (an effectful leaf is keyed by its occurrence, and two diagrams
  -- would both call theirs the first). The AND is only a frame: the leaves
  -- are the same whatever joins the rungs. It takes the annotation of the
  -- first rung, whose type says Boolean, which the diagram insists on.
  leavesOf :: Either Text [CoverPoint]
  leavesOf = case t.ctRungs of
    [] -> Left "the decision has no rung"
    r0 : rest ->
      let joined = foldr1 (And (getAnno r0)) (r0 : rest)
          framed = case t.ctDecide of
            MkDecide ann sig af _ -> MkDecide ann sig af joined
      in case LadderViz.doVisualize framed vizCfg of
          Left err -> Left ("the ladder diagram cannot break the rungs down: " <> LadderViz.prettyPrintVizError err)
          Right (info, vs) ->
            let (_, _, order) = VizQP.vizExprToBoolExpr info.funDecl.body
                ids = QP.atomIdByUnique info.funDecl.fnName.label (VizQP.buildQueryPlanCache info vs)
                point u = case LadderViz.getLeafExpr vs u of
                  Nothing -> Left "a leaf condition has no expression to evaluate"
                  Just e -> Right CoverPoint
                    { cpExpr = e, cpText = oneLine (prettyLayout e)
                    , cpAtomId = Map.lookup u ids, cpRange = rangeOf e }
            in fmap mergeById (traverse point order)

  -- A leaf used twice is one cover point: the first occurrence stands for it.
  mergeById pts = go Set.empty pts
   where
    go _ [] = []
    go seen (p : ps) = case p.cpAtomId of
      Just a | Set.member a seen -> go seen ps
             | otherwise -> p : go (Set.insert a seen) ps
      Nothing -> p : go seen ps

  -- no simplification: a cover point is what the author wrote. An operator is read back by the
  -- definition the checker resolved and not by its spelling, so that a definition of the file's own
  -- is a call and not the built-in (decided by Claude 2026-12-20, pending Meng's review).
  vizCfg = LadderViz.withReadBackByIdentity $ LadderViz.mkVizConfig
    LSP.VersionedTextDocumentIdentifier { LSP._uri = LSP.fromNormalizedUri (moduleUriOf tc.module'), LSP._version = 1 }
    tc.module' tc.substitution False

  moduleUriOf (MkModule _ uri _) = uri

  ---------------------------------------------------------------------------
  -- Candidates, buckets, the solver
  ---------------------------------------------------------------------------

  -- 'Left' for the leaf level's own precondition, 'Just rungs' (every
  -- candidate whose rungs the evaluator decides must still have all its leaves
  -- decided, or the cross would lose an input the rung level keeps), and at either level for an
  -- answer the cross would lose ('lostAnswer'). 'pointRungs' gives the rung each cover point belongs to, where known.
  --
  -- Also the candidates left out because of the step bound ('cvDropped'), which are of
  -- three kinds (decided by Claude 2026-12-22, pending Meng's review). A value of an input at which one
  -- evaluation, with every other input at its first value, goes over the bound is /heavy/ ('heavyValues'),
  -- and every candidate that holds a heavy value is left out without being evaluated: the cost of a
  -- heavy value is paid once, and not once for every combination of the other inputs. A candidate
  -- that is not caught by that, and goes over the bound on its own, is left out too. A candidate that holds a value which
  -- the probe did not look at, its own cap being spent, is left out ('cvByProbe'), and once the search's own budget
  -- is spent the candidates not yet evaluated are ('cvByBudget'). None is a
  -- witness, and none says anything about a condition, so none may be read as a condition that
  -- raises where the rungs have a value (the guard, below). Leaving a candidate out can lose a
  -- witness and so send a bucket to the solver, and never makes one 'Impossible'.
  --
  -- Three counts of evaluations that went over the bound, each with its own cap: the probe's, the search's and the answers'.
  search params pts space guardRungs pointRungs = do
    sb <- newStops stopBudget
    pb <- newStops probeBudget
    ab <- newStops answerBudget
    lb <- newStops lostBudget
    let free = space.asSpace.obFree
        perInput = [ (fv, sampleValues space.asSpace fv.fvSort) | fv <- free ]
        cands = samplePointsUpTo candidateLimit perInput
        vals = map (map snd) cands
        n = length pts
        exprs = map (.cpExpr) pts
    (heavy, unprobed, probeSpent) <- heavyValues pb params exprs perInput (length cands)
    let holds ks c = any (\ (fv, v) -> Set.member (valueKey fv v) ks) c
        held = [ if holds heavy c then Just Dropped else if holds unprobed c then Just Unprobed else Nothing | c <- cands ]
    lightVecs <- atomVectors sb params exprs [ vs | (vs, Nothing) <- zip vals held ]
    let leafVecs = spliceVecs held lightVecs
    -- the guard of the leaf level (see the header): at the candidates only, and a list of rungs raises as a whole.
    -- It can only find a candidate at which a leaf raises, so only the rungs of those are evaluated.
    rungVecs <- case guardRungs of
      Nothing -> pure (map (const NoVec) leafVecs)
      Just rs -> do
        let raising = map (== NoVec) leafVecs
        rvs <- atomVectors sb params rs [ vs | (vs, True) <- zip vals raising ]
        pure (spliceVecs [ if r then Nothing else Just NoVec | r <- raising ] rvs)
    -- why a candidate was left out, if it was: of the reasons it has at the two levels, the first of the three
    let whyOut = [ case mapMaybe whyOf [l, r] of { [] -> Nothing; ws -> Just (minimum ws) } | (l, r) <- zip leafVecs rungVecs ]
        dropped = length (filter isJust whyOut)
        guarded = isJust guardRungs && or [ isVec r && l == NoVec | (r, l) <- zip rungVecs leafVecs ]
        -- the guard looks for an input at which a later condition of a rung raises where an earlier one decides it; a candidate
        -- left out may have been that input, so where one was, and a later condition may raise, the guard cannot be said to hold
        hidden = isJust guardRungs && dropped > 0 && guardMayHide
        tally spent = Tally
          { tlDropped = dropped
          , tlByBudget = length (filter (== Just WhyBudget) whyOut)
          , tlByProbe = length (filter (== Just WhyProbe) whyOut)
          , tlBudgetSpent = spent
          , tlProbeSpent = probeSpent }
    spent <- isSpent sb
    let witnessesOf = Map.map (take perCombination . reverse) $ Map.fromListWith (<>)
          [ (bs, [map snd c]) | (c, Vec bs, Nothing) <- zip3 cands leafVecs whyOut ]
    -- the candidates at which a condition raised, and that were not left out for the step bound (which are not evaluated here:
    -- see 'lostAnswer')
    lost <- if guarded || hidden then pure Nothing
              else lostAnswer lb params pts pointRungs (Map.keys witnessesOf) [ map snd c | (c, NoVec, Nothing) <- zip3 cands leafVecs whyOut ]
    if guarded || hidden
      then pure (Left (plainly (if guarded then guardReason else hiddenReason)), tally spent)
      else case lost of
       Just u -> pure (Left u, tally spent)
       Nothing -> do
        let combos = [ [ odd (k `div` (2 ^ i)) | i <- [0 .. n - 1] ] | k <- [0 .. (2 ^ n :: Integer) - 1] ]
        -- the first witness of every bucket that candidates realise, then the solver's witnesses for the others (which cost one
        -- answer each, and are the first witness of their bucket), then the rest of the witnesses
        firsts <- answerFirsts ab [ (bs, argss) | bs <- combos, Just argss <- [Map.lookup bs witnessesOf] ]
        viaSolvers <- Map.fromList <$> for [ bs | bs <- combos, not (Map.member bs witnessesOf) ] \bs -> do
          Bucket _ st <- viaSolver sb ab params exprs space bs
          pure (bs, st)
        answered <- answerRest ab firsts
        let statuses = Map.union answered viaSolvers
            buckets = [ Bucket bs st | bs <- combos, Just st <- [Map.lookup bs statuses] ]
        spent' <- isSpent sb
        pure (Right buckets, tally spent')

  -- An input at which a condition raises belongs to no bucket, and is left
  -- out of the cross. That loses nothing where L4 gives no answer there
  -- either. Where it does answer, an earlier arm decided the input before
  -- the raising condition was reached, and leaving it out loses nothing
  -- still when another candidate, at which every condition gives true or
  -- false, agrees with it on the conditions L4 evaluates there that give
  -- one: that candidate's bucket is witnessed, and it takes the same arm.
  -- The conditions L4 evaluates are those of each rung up to the one that
  -- settles the answer, found by evaluating the rungs in order at that
  -- input ('rungsReached'): a condition of a later rung is not compared,
  -- and not evaluated, since L4 never reaches it there, and evaluated on its
  -- own it may hold only there or go over the step bound. A cover point whose rung
  -- is not known ('rungHolding' finds none) is compared, which can only
  -- make a decision not covered, never wrongly covered. Where no candidate
  -- agrees, no witnessed bucket holds that answer, and the buckets that
  -- would hold it could be "proved impossible", since the solver's script
  -- asks for every condition to be defined. The first such input, in
  -- candidate order, is named with the first condition that does not give
  -- true or false there; the leaf level then falls back to the rungs, and
  -- where the same holds of the rungs, the decision is not covered. Only
  -- candidates are looked at: an input outside them at which a condition
  -- raises is not seen, and can still leave a bucket wrongly proved
  -- impossible. CROSSWORD 3(c) covers a condition that raises behind an
  -- earlier one within its rung, which the leaf level's guard above
  -- handles; this case, behind an earlier arm, is decided by Claude
  -- 2026-11-25, pending Meng's review.
  --
  -- With the step bound of legalese/l4-ide#1173 (decided by Claude 2026-12-23, pending Meng's review): a candidate left out
  -- because it goes over the bound, or because a count was spent, is not evaluated here, as it is not anywhere (that is the
  -- guard's work, and it does not see a condition behind an earlier arm). Where the check is made at a candidate, a rung, a
  -- condition it compares or L4's answer that goes over the bound is not known, so what it would have decided is not: the
  -- check fails at that level, and the reason names the input and the bound ('couldNotCheck'). The answer is worked out after the
  -- conditions, where no candidate agrees, since an input that another candidate agrees with loses nothing whatever L4 answers
  -- there, and first, whatever agrees, where a rung or a condition goes over the bound, since agreement is not known then; a
  -- condition that L4 skips at the input (the first condition of an OR holds) in a rung that it reaches is compared, and
  -- evaluated alone, all the same, and can go over the bound there: a limit of the check (decided by Claude 2026-12-23, pending
  -- Meng's review), which 'couldNotCheck' says in its words ("on its own");
  -- an input at which L4 raises, or gives no value, has no answer to lose, and is passed over, and a rung or a condition that goes over
  -- the bound at one is not what decides that, so it is not the reason. A stop at a limit other than the step bound is thrown, as
  -- anywhere in the search (see 'coverTarget'), except while finding the condition to name, which L4 does not reach.
  lostAnswer lb params pts pointRungs placed = \case
    [] -> pure Nothing
    vals : rest -> do
      let next = lostAnswer lb params pts pointRungs placed rest
      reached <- rungsReached lb params vals
      case reached of
        Left HaltSpent -> pure (Just (Uncovered (stoppedWhy vals) False))
        Left (HaltOver what) -> unlessNoAnswer vals (Uncovered (couldNotCheck vals what "to evaluate on its own") False) next
        Right rungs -> do
          let compared = [ (j, p) | (j, p, mr) <- zip3 [0 ..] pts pointRungs, maybe True (`elem` rungs) mr ]
          comparedNow <- evalCompared vals compared
          case comparedNow of
            Nothing -> pure (Just (Uncovered (stoppedWhy vals) False))
            Just rs -> case [ "the condition " <> quoted p.cpText | ((_, p), (_, OverSteps)) <- zip compared rs ] of
              what : _ -> unlessNoAnswer vals (Uncovered (couldNotCheck vals what "to evaluate on its own") False) next
              [] -> do
                let agrees bs = and [ b == (bs !! j) | (j, x) <- rs, Just b <- [truthOf x] ]
                if any agrees placed
                  then next
                  else do
                    answer <- checkedEval lb (App emptyAnno t.ctName vals)
                    case answer of
                      Nothing -> pure (Just (Uncovered (stoppedWhy vals) False))
                      Just (Value _) -> do
                        culprit <- firstUntrue params vals pts (Map.fromList rs)
                        pure (Just (Uncovered (lostWhy vals culprit) True))
                      Just OverSteps -> pure (Just (Uncovered (couldNotCheck vals "L4's answer there" "to work out") False))
                      Just _ -> next
   where
    -- the compared conditions at an input, each as an evaluation of the check; 'Nothing' where its count was spent
    evalCompared _ [] = pure (Just [])
    evalCompared vals ((j, p) : more) = do
      m <- checkedEval lb (bindAt params vals p.cpExpr)
      case m of
        Nothing -> pure Nothing
        Just x -> fmap ((j, x) :) <$> evalCompared vals more

    -- where a rung or a condition goes over the bound and so is not known, what it would have decided matters only where L4 answers
    unlessNoAnswer vals why next = do
      answer <- checkedEval lb (App emptyAnno t.ctName vals)
      case answer of
        Nothing -> pure (Just (Uncovered (stoppedWhy vals) False))
        Just (Value _) -> pure (Just why)
        Just OverSteps -> pure (Just why)
        Just _ -> next

  -- An evaluation of the check: L4's answer at an input, a rung, a condition it compares. It is first worked out under
  -- 'cheapSteps' steps, which most are, and only then at the bound, and one that takes more than 'cheapSteps' steps is counted
  -- (see 'lostBudget'), whatever it gives, a value, none or over the bound. 'Nothing': the count is spent, and no more are worked
  -- out. Where the bound is no more than 'cheapSteps', or there is none, there is no first try and no count.
  checkedEval lb e = do
    spent <- isLostSpent lb
    if spent
      then pure Nothing
      else do
        cheap <- case ce.ceLostBound of
          Just b | b > cheapSteps -> Just <$> evalExprUnder (Just cheapSteps) e
          _ -> pure Nothing
        case cheap of
          Just r | not (isOverSteps r) -> pure (Just r)
          _ -> do
            r <- evalLost e
            when (isJust cheap) (noteStop lb)
            pure (Just r)

  -- Why the check stopped before this input: its count was spent.
  stoppedWhy vals =
    "the check that a combination of the conditions holds L4's answer was stopped after " <> tshow lostBudget
      <> " of its evaluations that took more than " <> tshow cheapSteps
      <> " steps each (up to " <> lostStepsText <> ", " <> lostFlag <> "); it was not made" <> maybe "" (" at " <>) (inputsText vals)

  -- Why the check could not be made at an input: what went over the step bound there.
  couldNotCheck vals what verb =
    "the check that a combination of the conditions holds L4's answer could not be made" <> maybe "" (" at " <>) (inputsText vals)
      <> ", because " <> what <> " takes more than " <> lostStepsText <> " " <> verb <> " (" <> lostFlag <> ")"

  -- The rungs L4 evaluates at an input, by index: each up to the first that
  -- settles the answer, which in a cascade is the first that holds, and in a
  -- proviso chain (@c AND NOT d1 AND NOT d2@, whose rungs are @c@, @d1@, @d2@)
  -- is @c@ when it fails, else the first @d@ that holds. One without a truth
  -- value ends the list too, since L4 goes no further. 'Left' says that a rung
  -- goes over the step bound, and which: it is not known whether L4 goes further;
  -- or that the count of the check was spent.
  rungsReached lb params vals = go (0 :: Int) t.ctRungs
   where
    go _ [] = pure (Right [])
    go i (rung : more) = do
      m <- checkedEval lb (bindAt params vals rung)
      case m of
        Nothing -> pure (Left HaltSpent)
        Just x -> case (x, truthOf x) of
          (OverSteps, _) -> pure (Left (HaltOver ("the rung `" <> oneLine (prettyLayout rung) <> "`")))
          (_, Just b) | b == (provisoChain && i == 0) -> fmap (i :) <$> go (i + 1) more
          _ -> pure (Right [i])

  provisoChain = case t.ctDecide of
    MkDecide _ _ _ body -> fmap (uncurry (:)) (peelProvisos body) == Just t.ctRungs

  -- The first cover point that gives no truth value at the input, with what
  -- it gives, from the values already found or evaluated now; one stopped at
  -- a limit, or over the step bound, is passed over, since L4 does not evaluate it there. This only chooses
  -- which condition the reason names, after 'lostAnswer' has found the decision not covered: no cover point that is
  -- compared goes over the bound here (that is 'couldNotCheck'), so one that does is not reached by L4 at this input.
  firstUntrue params vals pts known = go (zip [0 :: Int ..] pts)
   where
    go [] = pure Nothing
    go ((j, p) : more) = do
      x <- case Map.lookup j known of
        Just x -> pure (Just x)
        Nothing -> handle (\ (LimitStopped _) -> pure Nothing) (Just <$> evalLost (bindAt params vals p.cpExpr))
      case x of
        Just OverSteps -> go more
        Just v | isNothing (truthOf v) -> pure (Just (p, v))
        _ -> go more

  lostWhy vals culprit =
    let there = if null vals then "" else " there"
        named = case culprit of
          Just (p, Raised err) -> "the condition " <> quoted p.cpText <> " raises an error" <> there <> " (\"" <> err <> "\")"
          Just (p, _) -> "the condition " <> quoted p.cpText <> " is neither true nor false" <> there
          Nothing -> "its conditions, evaluated together, give no truth values" <> there
    in case inputsText vals of
         Nothing -> "L4 answers, but " <> named <> ", so no combination of the conditions holds that answer"
         Just at -> "L4 answers at " <> at <> ", but " <> named
                    <> ", and no input tried at which every condition is true or false agrees with it on the"
                    <> " conditions L4 reaches there, so no combination of the conditions holds that answer"

  truthOf = \case
    Value (MkNF (ValBool b)) -> Just b
    _ -> Nothing

  -- A condition in backticks; in double ones, with a space inside, when its
  -- text has some already (a called rule's name of more than one word), as
  -- Markdown writes a code span that holds a backtick.
  quoted txt
    | Text.any (== '`') txt = "`` " <> txt <> " ``"
    | otherwise = "`" <> txt <> "`"

  guardReason = "a condition inside a rung raises at an input where an earlier condition of the rung already decides it, so that input would belong to no combination of the separate conditions"
  hiddenReason = "some candidate inputs went over the step bound (--max-steps), and a later condition of a rung may raise (it is more than literals, inputs, AND, OR, NOT, comparisons, PLUS, MINUS, TIMES, and DIVIDED BY a numeric literal other than 0), so the check that no condition raises where an earlier one decides it could not be made at them"

  -- Whether a rung has a condition after its first that may raise (decided by Claude 2026-12-22, pending Meng's review: a
  -- narrower rule than "a rung of more than one condition", assumed, not ruled, so that a decision of one rung that is
  -- an AND of conditions that cannot raise, such as F1 of legalese/l4-ide#1173, stays at leaf level). It depends on the
  -- order: a call in a later condition (a date comparison is one) reads the decision at rung level where a candidate was
  -- left out, and the same conditions with the one that cannot raise last do not; known, and conservative. The conditions of a
  -- rung are in the order of the ladder diagram of the rung alone; one that the diagram cannot break down counts as one
  -- that may raise.
  guardMayHide = or [ maybe True (any (not . cannotRaise) . drop 1) (rungLeaves r) | r <- t.ctRungs ]

  rungLeaves r = case t.ctDecide of
    MkDecide ann sig af _ -> case LadderViz.doVisualize (MkDecide ann sig af r) vizCfg of
      Left _ -> Nothing
      Right (info, vs) ->
        let (_, _, order) = VizQP.vizExprToBoolExpr info.funDecl.body
        in traverse (LadderViz.getLeafExpr vs) order

  -- Conservative: only literals, the decision's own inputs, and the connectives, comparisons and arithmetic of those, with
  -- a division only by a numeric literal that is not 0. Anything else (a call, a field, a date) may raise, and so does MODULO
  -- (@x MODULO 1@ raises at a fractional x: "Expected an Integer but got the fractional number"), by whatever it divides: it
  -- is not on the list (round 9 of legalese/l4-ide#1173, finding U1; decided by Claude 2026-12-22, pending Meng's review).
  -- A division by a literal other than 0 did not raise at a fractional dividend (2.5 by 2), a negative one (-7 by 2), or one of
  -- 401 digits (by 3 it gave 1.797693134862316e308), or by a divisor of 0.000001 or of 361 digits (`l4 run`, 2026-12-22); one by
  -- a sum of literals, or by 0, may.
  cannotRaise = \case
    Lit {} -> True
    App _ r [] -> Set.member (getUnique r) paramUniques
    And _ a b -> both a b
    Or _ a b -> both a b
    Not _ a -> cannotRaise a
    Equals _ a b -> both a b
    Plus _ a b -> both a b
    Minus _ a b -> both a b
    Times _ a b -> both a b
    Leq _ a b -> both a b
    Geq _ a b -> both a b
    Lt _ a b -> both a b
    Gt _ a b -> both a b
    DividedBy _ a (Lit _ (NumericLit _ d)) | d /= 0 -> cannotRaise a
    _ -> False
   where
    both a b = cannotRaise a && cannotRaise b

  paramUniques = Set.fromList (map (getUnique . fst) t.ctParams <> map getUnique t.ctAppArgs)

  -- The values of an input at which one evaluation of the conditions, with every other input at its
  -- first sample value, goes over the step bound. Each is evaluated alone, at the bound, so that a
  -- value that goes over it is found out for what it costs once, and not by the batch it is in. None
  -- where there is no bound, or one input (its candidates are these points), or the candidates
  -- are no more than the points. The first value of an input is not tried: it is in the base point,
  -- and if that goes over the bound nothing is learned about any one input. The probe has a count of its own, 'probeBudget',
  -- of the evaluations that go over the bound, the one at the first values included: once it is spent the probe looks at
  -- no more values, and the values it did not look at are returned apart (the third result says so), to be left out like those
  -- found heavy and counted as not tried; those it found light are tried, by a search whose budget is its own.
  heavyValues pb params exprs perInput nCands
    | isNothing ce.ceStepBound = pure none
    | length perInput < 2 || any (null . snd) perInput = pure none
    | nCands <= length points = pure none
    | otherwise = do
        base <- oneVector pb params exprs firsts
        if base == Dropped
          then pure none
          else probe points Set.empty
   where
    none = (Set.empty, Set.empty, False)
    probe [] heavy = pure (heavy, Set.empty, False)
    probe pts@(((k, _), pt) : rest) heavy = do
      spent <- isSpent pb
      if spent
        then pure (heavy, Set.fromList [ k' | ((k', _), _) <- pts ], True)
        else do
          v <- oneVector pb params exprs pt
          probe rest (if v == Dropped then Set.insert k heavy else heavy)
    firsts = [ v | (_, v : _) <- perInput ]
    points =
      [ ((valueKey fv v, i), [ if j == i then v else w | (j, (_, w : _)) <- zip [0 :: Int ..] perInput ])
      | (i, (fv, _ : vs)) <- zip [0 :: Int ..] perInput, v <- vs ]

  valueKey fv v = (fv.fvSymbol, prettyLayout v)

  -- Three counts of the evaluations of a search that went over the step bound, each with its own cap (decided by Claude
  -- 2026-12-22, pending Meng's review): the probe's ('probeBudget'), the search's own ('stopBudget': a batch of candidates, a
  -- candidate on its own, the replay of a solver's witness) and the answers' ('answerBudget'). Once a count is spent, what it
  -- counts is not tried or not worked out, and so is not impossible: the solver's own unsat still is, which costs no
  -- evaluation. Without a bound there is no budget.
  noteStop :: Stops -> IO ()
  noteStop st = modifyIORef' st.stCount (+ 1)
  isSpent :: Stops -> IO Bool
  isSpent st = case ce.ceStepBound of
    Nothing -> pure False
    Just _ -> (>= st.stCap) <$> readIORef st.stCount
  -- the count of the check of a later arm that raises, which has its own bound ('ceLostBound')
  isLostSpent :: Stops -> IO Bool
  isLostSpent st = case ce.ceLostBound of
    Nothing -> pure False
    Just _ -> (>= st.stCap) <$> readIORef st.stCount
  budgetReason what unit cap = what <> ": " <> tshow cap <> " " <> unit <> " of this decision went over the bound (--max-steps)"

  -- The answers at the witnesses of the buckets that candidates realise, in three passes, so that the answers that go over the
  -- bound, which cost the most, are the last to be worked out (decided by Claude 2026-12-22, pending Meng's review):
  --
  -- 1. the first witness of every bucket ('answerFirsts'), and then the witness of each bucket that only the solver realises
  --    ('viaSolver', which takes one answer too);
  -- 2. for a bucket with no answer worked out yet, its next witnesses one by one, until one is ('answerRest');
  -- 3. the other witnesses of every bucket, in order.
  --
  -- Each is cut off by the answers' own count, 'answerBudget': a witness that goes over the bound is left out of its
  -- bucket, and once the count is spent the witnesses left are not worked out (decided by Claude 2026-12-22, pending Meng's
  -- review). A bucket is undecided only where none of its witnesses has an answer.
  answerFirsts ab buckets = for buckets \(bs, argss) -> case argss of
    [] -> pure (bs, [], [])
    a : rest -> do
      r <- answerAt ab False a
      pure (bs, [r], rest)

  answerRest ab firsts = do
    seconds <- for firsts \(bs, done, rest) ->
      if any isGot done then pure (bs, done, rest) else untilGot ab bs done rest
    thirds <- for seconds \(bs, done, rest) -> do
      more <- for rest (answerAt ab False)
      pure (bs, statusOfAnswers (done <> more))
    pure (Map.fromList thirds)

  untilGot _ bs done [] = pure (bs, done, [])
  untilGot ab bs done (a : rest) = do
    r <- answerAt ab False a
    if isGot r then pure (bs, done <> [r], rest) else untilGot ab bs (done <> [r]) rest

  -- The decision's answer at one witness, within the step bound; not worked out once the answers' count is spent.
  answerAt = answerAtCounting True
  -- 'False' for the answer at a solver's witness that was given again in a window: it is the same answer as that of the first
  -- witness, which was counted, so the answers' count is not spent twice for one combination (decided by Claude 2026-12-30,
  -- pending Meng's review).
  answerAtCounting counting ab fromSolver args = do
    spent <- isSpent ab
    if spent
      then pure Skipped
      else do
        r <- evalExprFor 1 (App emptyAnno t.ctName args)
        case r of
          Value nf | Just a <- ce.ceAnswer nf -> pure (Got Row
            { rowArgs = args
            , rowArgsText = map (oneLine . prettyLayout . exactValue) args
            , rowAnswer = a, rowFromSolver = fromSolver })
          OverSteps -> when counting (noteStop ab) >> pure TooLong
          -- the decision raises an error at this witness (smucclaw/l4-ide#1096): the reason names the error and the input, and a
          -- bucket with such a witness is undecided, as it was. That is not a witness left out for going over the step bound
          Raised err -> pure (Failed ("L4 raises an error" <> maybe "" (" at " <>) (inputsText args) <> ": \"" <> err <> "\""))
          _ -> pure (Failed "L4 produced no Catala-renderable value at a witness")

  paramNames = [ nameToText (getOriginal r) | (r, _) <- t.ctParams ]

  -- The inputs of a witness, named, for a reason; 'Nothing' when the decision has none. A constructor value with more than
  -- one argument is put in parentheses, so that its fields do not read as more inputs.
  inputsText args
    | null args = Nothing
    | otherwise = Just (Text.intercalate ", " [ n <> " = " <> valueText v | (n, v) <- zip paramNames args ])
  valueText v = case exactValue v of
    e@(App _ _ (_ : _ : _)) -> "(" <> oneLine (prettyLayout e) <> ")"
    e -> oneLine (prettyLayout e)

  -- A bucket's status from the answers at its witnesses. A witness whose answer was not worked out is left out of the
  -- bucket's list (decided by Claude 2026-12-22, pending Meng's review), and the bucket is witnessed by the others, with
  -- the number left out; it is undecided only where none is left. Leaving one out is not a candidate not tried, and is not
  -- counted as one.
  -- Where none has an answer the reason says why: every witness went over the bound (the count of them is said, and that it is
  -- every one), or some did and the others were not worked out because the answers' count was spent, or none was reached.
  statusOfAnswers answers = case [ why | Failed why <- answers ] of
    (why : _) -> Undecided why
    [] | got@(_ : _) <- [ r | Got r <- answers ] -> Witnessed got (length (filter isLeftOut answers))
       | tooLong > 0 && notWorked == 0 -> Undecided
           ("L4's answer at " <> (if total == 1 then "its only witness" else "every one of its " <> tshow total <> " witnesses")
             <> " takes more than " <> stepsText <> " to work out (--max-steps)")
       | tooLong > 0 -> Undecided
           ("L4's answer at " <> tshow tooLong <> " of its " <> tshow total <> " witnesses takes more than " <> stepsText
             <> " to work out, and at the other " <> tshow notWorked <> " it was not worked out, " <> tshow answerBudget
             <> " answers having gone over the bound (--max-steps)")
       | otherwise -> Undecided (budgetReason "not worked out" "answers" answerBudget)
   where
    total = length answers
    tooLong = length (filter isTooLong answers)
    notWorked = length [ () | Skipped <- answers ]

  -- A bucket no candidate realises: the solver says it is impossible, or gives
  -- a witness the evaluator must confirm. Where the encoding reads a record
  -- cautiously ('asCautious'), its @unsat@ may rule out an input L4 gives a
  -- value at, so the solver is asked again without definedness, and only an
  -- @unsat@ there is impossible (from main's #938).
  --
  -- A witness that goes over the step bound, in its conditions or in the decision's answer, is not the end: the solver may
  -- choose any number, and the library's Date, say, takes about two steps for each month, so a month of thousands is within
  -- its leave. The solver is asked once more, with each number held in a window about zero (an input that is a number, and each
  -- number in a field of a record input to 'windowDepth' records deep, each its own, and not a date), the narrowest of
  -- 'windowWidths' in which the combination has a model for it (the numbers in turn, each with the windows before it kept, and one
  -- with no model at any width left free), and what it gives there is replayed as the first was: nothing is believed that L4
  -- did not evaluate. An @unsat@ in a window says only that no input lies in it, never that the combination is impossible.
  -- The combination is undecided, with the reason that the first witness had (its conditions or its answer went over the
  -- bound), where the second witness goes over the bound too, where the solver says unknown, fails or runs out of time in a
  -- window (it is not asked again at a wider one), where the count of stops, or for an answer the count of answers, was spent
  -- before a window was asked for, and where no number has a window with a model. A second witness that does not realise the combination is an encoding defect, as the first would be
  -- (decided by Claude 2026-12-30, pending Meng's review).
  viaSolver sb ab params exprs space bs = Bucket bs <$> solveOnce True (space.asScript bs)
   where
    solveOnce withDefinedness script = case ce.ceSolver of
     Nothing -> pure (Undecided "no candidate realises every combination, and no SMT solver was found to decide the rest")
     Just solver -> do
      out <- solver.solverRun ce.ceSolverSecs script
      case out of
        Left why -> pure (Undecided ("the solver could not decide a combination: " <> why))
        Right txt -> case parseSExprs txt of
          Right (answer : rest) -> case readCheckSat answer of
            Just CsUnsat
              | withDefinedness && space.asCautious -> solveOnce False (space.asUnguarded bs)
              | otherwise -> pure Impossible
            Just CsSat | (SList pairs : _) <- rest -> replayModel withDefinedness FirstWitness solver pairs
            _ -> pure (Undecided ("the solver said unknown for a combination" <> maybe "" ("; likely cause: " <>) space.asSpace.obNonLinear))
          _ -> pure (Undecided "unreadable solver output")

    -- The witness of a model, replayed in L4. For the solver's first witness the attempt is 'FirstWitness'; the witness that the
    -- solver gave again in a window is the 'SecondWitness' of it, and carries the status of the first, which is what it is
    -- where the second goes over the bound too. The replay of the second is the same replay as the first and is not counted
    -- in the stops again ('oneVectorCounting'), and nor is its answer in the answers' count ('answerAtCounting'). A window is
    -- asked for where the conditions at the first witness go over the bound, and where they do not and the decision's answer does.
    replayModel withDefinedness attempt solver pairs = do
      let values = Map.fromList [ (Text.dropAround (== '|') s, v) | SList [Atom s, v] <- pairs ]
          lifted = for space.asSpace.obFree \fv ->
            maybe (Left ("no value for " <> fv.fvName)) (first modelErrorText . liftModelValue space.asSpace fv.fvSort)
                  (Map.lookup (Text.dropAround (== '|') fv.fvSymbol) values)
          isFirst = case attempt of { FirstWitness -> True; SecondWitness _ -> False }
          -- where this witness goes over the bound: the first asks for another in a window, if the count of the budget that it
          -- went over is not spent; the second says what the first did
          overTheBound budget firstStatus = case attempt of
            SecondWitness again -> pure again
            FirstWitness -> do
              spentNow <- isSpent budget
              narrower <- if spentNow then pure Nothing else inWindow withDefinedness solver
              maybe (pure firstStatus) (replayModel withDefinedness (SecondWitness firstStatus) solver) narrower
      case lifted of
        Left why -> pure (Undecided why)
        Right args -> do
          spent <- isSpent sb
          if spent
            then pure (Undecided (budgetReason "not replayed" "evaluations" stopBudget))
            else do
              v <- oneVectorCounting isFirst sb params exprs args
              case v of
                Vec bs' | bs' == bs -> do
                  answer <- answerAtCounting isFirst ab True args
                  if isTooLong answer
                    then overTheBound ab (statusOfAnswers [answer])
                    else pure (statusOfAnswers [answer])
                -- never Impossible for this: the solver said sat, and a bound says nothing about L4's answer
                _ | isOutOfReach v -> overTheBound sb tooDear
                _ -> pure (Undecided (if withDefinedness
                  then "the solver's witness for a combination does not realise it in L4 (an encoding defect)"
                  else "ruled out only by reading a record built with a field that may raise as raising whole, which L4 does not"))

    tooDear = Undecided ("the solver's witness for a combination takes more than " <> stepsText <> " to evaluate in L4 (--max-steps), so L4 did not confirm it")

    -- The model of a question with each number held in a window ('asNumbers': an input that is a number, and each number in a field
    -- of a record input, each its own), each in turn at the
    -- narrowest width of 'windowWidths' at which the combination still has a model (the inputs after it left free), and the
    -- windows of those before it kept. An input that has no model at any width is left free, and the search goes on to the
    -- next with the windows and the model that it has. The last model holds every input that got a window in it. Nothing
    -- where no input got one, and where the solver fails or gives up (a failure or an @unknown@ is not tried at a wider
    -- width, nor for the next input, so that a solver that does not decide costs one time limit and not one for each).
    inWindow withDefinedness solver = go [] Nothing space.asNumbers
     where
      go _ model [] = pure model
      go fixed model (sym : more) = do
        found <- firstModel [ fixed <> [(sym, w)] | w <- windowWidths space.asSpace.obLiterals ]
        case found of
          GaveUp -> pure Nothing
          NoModel -> go fixed model more
          Model windows pairs -> go windows (Just pairs) more
      firstModel [] = pure NoModel
      firstModel (windows : wider) = do
        out <- solver.solverRun ce.ceSolverSecs (space.asWithin withDefinedness windows bs)
        case out of
          Right txt | Right (answer : rest) <- parseSExprs txt -> case readCheckSat answer of
            Just CsSat | (SList pairs : _) <- rest -> pure (Model windows pairs)
            Just CsUnsat -> firstModel wider
            _ -> pure GaveUp
          _ -> pure GaveUp

  -- Each candidate's values for the conditions, by the evaluator: 'Nothing'
  -- when one raises (or does not reduce to a Boolean) there. Evaluated in
  -- batches, one module evaluation per batch, and one by one only when a batch
  -- raises.
  -- A batch is one evaluation, so its count is shared by every input in it:
  -- a batch stopped at a limit says nothing about any one of them, and each
  -- is tried on its own instead. With a step bound, a batch has it for all of its
  -- inputs together (so that a decision whose every input needs few steps never falls
  -- back to one by one, and a batch can neither run to the evaluator's depth stop nor
  -- waste millions of steps), batches are at most 'batchChunk' inputs, and an input
  -- that goes over the bound on its own is 'Dropped': with 'batchAllowance' 1 it cannot
  -- be in a batch that stays within the bound, so none is tried that goes over alone.
  -- A batch that goes over the bound is one
  -- stop, and each input that then goes over on its own is another; once the stop
  -- budget is spent the inputs that are left are 'Unreached' without being evaluated.
  atomVectors sb params atoms cands = concat <$> for (chunksOf chunkSize cands) \batch -> do
    spent <- isSpent sb
    if spent
      then pure (map (const Unreached) batch)
      else case batch of
        [c] -> (: []) <$> oneVector sb params atoms c
        _ -> do
          r <- handle (\ (LimitStopped _) -> pure NoValue)
                 (evalExprFor (length batch) (List emptyAnno [ bindAt params c (List emptyAnno atoms) | c <- batch ]))
          case r of
            Value nf | Just rows <- listOf nf, length rows == length batch -> pure (map (maybe NoVec Vec . boolsOf) rows)
            _ -> do
              when (isOverSteps r) (noteStop sb)
              for batch (oneVector sb params atoms)

  chunkSize = maybe 128 (const batchChunk) ce.ceStepBound

  -- One candidate's values, evaluated alone: at the step bound where there is one. Not evaluated (and 'Unreached') once the
  -- count of stops it is given is spent.
  oneVector sb = oneVectorCounting True sb
  -- 'False' for the replay of a solver's witness in a window, which is the same replay as that of the first witness it
  -- stands for, and counts with it: a stop is noted once for each witness replayed, not once for each evaluation, so that
  -- the counts that were reported before a window was asked for are the counts that are (decided by Claude 2026-12-30,
  -- pending Meng's review).
  oneVectorCounting counting sb params atoms c = do
    spent <- isSpent sb
    if spent
      then pure Unreached
      else do
        r1 <- evalExprFor 1 (bindAt params c (List emptyAnno atoms))
        case r1 of
          Value nf -> pure (maybe NoVec Vec (boolsOf nf))
          OverSteps -> when counting (noteStop sb) >> pure Dropped
          Raised _ -> pure NoVec
          NoValue -> pure NoVec

  -- The parameters bound to a candidate's values, around an expression, at
  -- the parameters' own addresses.
  bindAt params vals body =
    LetIn emptyAnno
      [ LocalDecide emptyAnno
          (MkDecide emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing)
                    (MkAppForm emptyAnno r [] Nothing) v)
      | ((rs, _), v) <- zip params vals, r <- rs ]
      body

  -- The evaluation of an expression that is the work of k inputs, at min k 'batchAllowance' times the step bound where
  -- there is one (the bound itself, for any k, as 'batchAllowance' is 1). A stop at the step bound is 'OverSteps' where there is a bound, and any other
  -- stop at a limit ('isLimitStop': time and memory, which stop the run, and the obligations
  -- open) is 'LimitStopped' as it always has been, and stops the decision.
  evalExprFor :: Int -> Expr Resolved -> IO Eval
  evalExprFor k = evalExprUnder (fmap (\ b -> let m = min k batchAllowance in if b > maxBound `div` m then maxBound else m * b) ce.ceStepBound)

  -- The same at a given bound, where there is one (the cheap tier of 'answerHere' runs under a smaller one than the step bound).
  evalExprUnder :: Maybe Int -> Expr Resolved -> IO Eval
  evalExprUnder bound e = do
    let base = ce.ceEval
        cfg = case bound of
          Just n -> base { maxClosureApplications = Just n }
          Nothing -> base
    res <- execEvalExprInContextOfModule cfg tc.entityInfo e (ce.ceImportEnv, tc.module')
    case res of
      Just d
        | Reduction (Reduced nf) <- d.result -> pure (Value nf)
        | Reduction (ReducedErrored exc) <- d.result, isJust bound, isStepStop exc -> pure OverSteps
        | Reduction (ReducedErrored exc) <- d.result, isLimitStop exc ->
            throwIO (LimitStopped (Text.unwords (prettyEvalException exc)))
        -- an internal error of the evaluator, such as the sandbox's refusal of a FETCH, is not one that a rule's author can cause, and
        -- is not a raise ('l4 prove' decides it so, 'evalExprIn'): it gives no value, as it always has; except that DATE_FROM_DMY of
        -- a day, a month or a year that is not a whole number is, since the rule's author can cause it
        | Reduction (ReducedErrored (InternalEvalException ie)) <- d.result, not (isDateFromDmyInteger ie) -> pure NoValue
        -- any other error is a raise: a stop at a limit has been thrown above, and is not "raises". A stack overflow is a raise
        | Reduction (ReducedErrored exc) <- d.result -> pure (Raised (oneLine (Text.unwords (prettyEvalException exc))))
      _ -> pure NoValue

  isDateFromDmyInteger = \case
    RuntimeTypeError msg -> "DATE_FROM_DMY expects integer" `Text.isPrefixOf` msg
    _ -> False

  isStepStop = \case
    UserEvalException (OverBudget (ClosureApplications {})) -> True
    _ -> False

  stepsText = maybe "the step bound" (\ b -> tshow b <> " steps") ce.ceStepBound

  -- The bound of the check of a later arm that raises, and how a reason names where it comes from.
  lostStepsText = maybe "the step bound" (\ b -> tshow b <> " steps") ce.ceLostBound
  lostFlag = if isJust ce.ceStepBound then "--max-steps" else "the Catala export's own bound for this check"

  evalLost :: Expr Resolved -> IO Eval
  evalLost = evalExprUnder ce.ceLostBound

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

-- | The attempt at a solver's witness: the first, or the one that the solver gave again in a window, with the status of the first.
data Attempt ans = FirstWitness | SecondWitness (BucketStatus ans)

-- | What the question of one window of one input came to: a model, none at any width (the input is left free), or the solver
-- failed or gave up.
data WindowAnswer = Model [(Text, Rational)] [SExpr] | NoModel | GaveUp

-- | What a witness's answer came to.
data Answer ans
  = Got (Row ans)
  | TooLong
    -- ^ over the step bound: left out of the bucket
  | Skipped
    -- ^ not worked out, the answers' count of stops being spent: left out of the bucket
  | Failed Text

isGot :: Answer ans -> Bool
isGot = \case
  Got _ -> True
  _ -> False

isLeftOut :: Answer ans -> Bool
isLeftOut = \case
  TooLong -> True
  Skipped -> True
  _ -> False

isTooLong :: Answer ans -> Bool
isTooLong = \case
  TooLong -> True
  _ -> False

isOverSteps :: Eval -> Bool
isOverSteps = \case
  OverSteps -> True
  _ -> False

-- | What the evaluator made of an expression.
data Eval
  = Value NF
  | Raised Text
    -- ^ it raised an error, whose text this is
  | NoValue
    -- ^ it did not reduce to a value, and raised no error: a refusal, or an answer that waits on a value it was not given
  | OverSteps
    -- ^ it went over the step bound ('ceStepBound')

-- | One candidate's values for the conditions.
data Vec
  = Vec [Bool]
  | NoVec
    -- ^ a condition raised there, or did not reduce to a Boolean
  | Dropped
    -- ^ left out: an evaluation of the candidate, alone, went over the step bound, or it holds a value of an input at which
    -- one did (the probe)
  | Unprobed
    -- ^ left out: it holds a value of an input that the probe did not look at, its count of stops being spent
  | Unreached
    -- ^ left out: not evaluated, the count of stops of the search being spent
  deriving stock (Eq)

-- | Why a candidate was left out, in the order of what is said first of it.
data Why = WhyOver | WhyProbe | WhyBudget
  deriving stock (Eq, Ord)

whyOf :: Vec -> Maybe Why
whyOf = \case
  Dropped -> Just WhyOver
  Unprobed -> Just WhyProbe
  Unreached -> Just WhyBudget
  _ -> Nothing

-- | A candidate that was left out, for any reason.
isOutOfReach :: Vec -> Bool
isOutOfReach = isJust . whyOf

-- | What a search left out: the number of candidates, and why, and whether its counts were spent.
data Tally = Tally
  { tlDropped :: Int
  , tlByBudget :: Int
  , tlByProbe :: Int
  , tlBudgetSpent :: Bool
  , tlProbeSpent :: Bool
  }

-- | A count of evaluations that went over the step bound, and the most that may before what it counts stops.
data Stops = Stops
  { stCount :: IORef Int
  , stCap :: Int
  }

newStops :: Int -> IO Stops
newStops cap = (\r -> Stops { stCount = r, stCap = cap }) <$> newIORef 0

-- | The values of the candidates that were evaluated, put back among those that were not: where the entry is 'Just' that
-- value, where it is 'Nothing' the next value of the list.
spliceVecs :: [Maybe Vec] -> [Vec] -> [Vec]
spliceVecs = go
 where
  go [] _ = []
  go (Just v : ms) vs = v : go ms vs
  go (Nothing : ms) (v : vs) = v : go ms vs
  go (Nothing : ms) [] = Unreached : go ms []

isVec :: Vec -> Bool
isVec = \case
  Vec _ -> True
  _ -> False

chunksOf :: Int -> [a] -> [[a]]
chunksOf _ [] = []
chunksOf k xs = let (a, b) = splitAt k xs in a : chunksOf k b

oneLine :: Text -> Text
oneLine = Text.unwords . Text.words

tshow :: Show a => a -> Text
tshow = Text.pack . show
