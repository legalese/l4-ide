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
-- Candidates come from a fixed set ('sampleValues': each literal the cover
-- points reach, one either side of it, zero; both Booleans; every
-- constructor; for a DATE, the dates written as @DATE_FROM_DMY@ in the cover
-- points and in the rules they call, the day either side of each, and a fixed list about leap
-- days, the ends of months and years, and year 0 and before it), so the
-- witnesses among them do not depend on which solver, or which version of it,
-- is installed (the solver's own claims of 'Impossible', and the witnesses it
-- finds, do).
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
--   input that is not a candidate, a guard and a condition that raises in
--   different rungs (arms of a BRANCH, or a rule's condition and its UNLESS
--   clauses, the first and those that follow it being one rung), and a guard
--   in one rung at an input where another rung raises. A bucket then reported 'Impossible' may be one that
--   the decision answers at an input where a condition raises (found by an
--   adversarial pass, 2026-12-19; not fixed: it would need an input where a
--   condition is undefined and the decision still answers, which is a solver
--   question over the definedness of the leaves, and the arms of a BRANCH
--   evaluated lazily);
-- * the caller asked to fall back when some bucket is undecided
--   ('ceFallbackOnUndecided'), and one is.
module L4.Cli.Coverage
  ( CoverEnv (..)
  , CoverTarget (..)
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
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import L4.Annotation (emptyAnno, getAnno, rangeOf)
import qualified L4.Decision.QueryPlan as QP
import L4.Evaluate.ValueLazy (Environment, NF (..), Value (..))
import L4.EvaluateLazy (EvalConfig (..), EvalDirectiveResult (..), EvalDirectiveValue (..), ReductionOutcome (..), execEvalExprInContextOfModule)
import L4.EvaluateLazy.Machine (pattern ValBool)
import L4.EvaluateLazy.Exceptions (Budget (..), EvalException (..), LimitStopped (..), UserEvalException (..), isLimitStop, prettyEvalException)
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

-- | At most this many witnesses per bucket, in candidate order. More than one,
-- because the candidates for a number include the literal a condition compares
-- with as well as one either side of it, and only a witness AT the literal
-- shows an edit from @>@ to @>=@ (audit of #784, finding 7). (Assumed, not
-- ruled.)
perCombination :: Int
perCombination = 8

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
    -- has ('LimitStopped'). With a bound, a batch of k candidates has k times it, a
    -- candidate that goes over it on its own is not tried, and neither is one that holds a
    -- value that goes over it ('heavyValues'; see 'cvDropped'). The standalone report
    -- sets it (decided by Claude 2026-12-22, pending Meng's review), the Catala gate does not.
  }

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
  = Witnessed [Row ans]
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
  }

hasUndecided :: Cover ans -> Bool
hasUndecided c = or [ True | Bucket _ (Undecided _) <- c.cvBuckets ]

-- | Cover one decision. 'Left' says why not even the rungs could be covered.
-- An evaluation stopped at a limit other than the step bound (decided by Claude 2026-11-21, pending Meng's review: L2 extension, choice 2)
-- is one such reason: read as "raises", it would drop that input or blame a condition for it. Where there is a step bound, a stop at
-- it leaves that candidate out and counts it ('cvDropped'); without one, it is a reason as well.
coverTarget :: CoverEnv ans -> CoverTarget -> IO (Either Text (Cover ans))
coverTarget ce t =
  handle (\ (LimitStopped why) -> pure (Left ("the evaluator stopped at a limit at an input it tried: " <> why)))
    (coverTargetWith ce t)

coverTargetWith :: forall ans. CoverEnv ans -> CoverTarget -> IO (Either Text (Cover ans))
coverTargetWith ce t
  | t.ctReadsAssumes = pure (Left "it reads an ASSUME, which a witness input cannot supply")
  | otherwise = case traverse paramOf (zip t.ctParams (map Just t.ctAppArgs <> repeat Nothing)) of
      Nothing -> pure (Left "a parameter has no declared type")
      Just params -> do
        leaf <- leafLevel params
        case leaf of
          Right c
            | ce.ceFallbackOnUndecided, (why : _) <- [ w | Bucket _ (Undecided w) <- c.cvBuckets ] ->
                rungLevel params ("a combination of the leaves could not be decided: " <> why)
            | otherwise -> pure (Right c)
          Left why -> rungLevel params why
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
        pure (Left (tshow (length t.ctRungs) <> " atomic conditions, past the witness gate's limit of " <> tshow atomLimit))
    -- the rungs are the conditions as the checker wrote them: a call is the call of the definition it chose
    | otherwise = case lowerAtoms env atomDates params t.ctRungs of
        Left w -> pure (Left w)
        Right space -> do
          (r, dropped) <- search params rungPoints space Nothing
          pure (fmap (\ bs -> Cover (RungLevel why) rungPoints bs dropped) r)

  leafLevel params = case leavesOf of
    Left why -> pure (Left why)
    Right pts
      | null pts -> pure (Left "the rungs have no condition to cover")
      | length pts > atomLimit ->
          pure (Left (tshow (length pts) <> " leaf conditions, past the limit of " <> tshow atomLimit))
      -- the leaves are what the ladder diagram read back, an operator as the built-in's node only where the call is of the built-in
      | otherwise -> case lowerAtoms env atomDates params (map (.cpExpr) pts) of
          Left why -> pure (Left why)
          Right space -> do
            (r, dropped) <- search params pts space (Just t.ctRungs)
            pure (fmap (\ bs -> Cover LeafLevel pts bs dropped) r)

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

  -- 'Left' only for the leaf level's own precondition, 'Just rungs': every
  -- candidate whose rungs the evaluator decides must still have all its leaves
  -- decided, or the cross would lose an input the rung level keeps.
  --
  -- Also the number of candidates left out because of the step bound ('cvDropped'), which are of
  -- two kinds (decided by Claude 2026-12-22, pending Meng's review). A value of an input at which one
  -- evaluation, with every other input at its first value, goes over the bound is /heavy/ ('heavyValues'),
  -- and every candidate that holds a heavy value is left out without being evaluated: the cost of a
  -- heavy value is paid once, and not once for every combination of the other inputs. A candidate
  -- that is not caught by that, and goes over the bound on its own, is left out too. Neither is a
  -- witness, and neither says anything about a condition, so neither may be read as a condition that
  -- raises where the rungs have a value (the guard, below). Leaving a candidate out can lose a
  -- witness and so send a bucket to the solver, and never makes one 'Impossible'.
  search params pts space guardRungs = do
    let free = space.asSpace.obFree
        perInput = [ (fv, sampleValues space.asSpace fv.fvSort) | fv <- free ]
        cands = samplePointsUpTo candidateLimit perInput
        vals = map (map snd) cands
        n = length pts
        exprs = map (.cpExpr) pts
    heavy <- heavyValues params exprs perInput (length cands)
    let held = [ any (\ (fv, v) -> Set.member (valueKey fv v) heavy) c | c <- cands ]
    lightVecs <- atomVectors params exprs [ vs | (vs, False) <- zip vals held ]
    let leafVecs = spliceVecs Dropped (map not held) lightVecs
    -- the guard of the leaf level (see the header): at the candidates only, and a list of rungs raises as a whole.
    -- It can only find a candidate at which a leaf raises, so only the rungs of those are evaluated.
    rungVecs <- case guardRungs of
      Nothing -> pure (map (const NoVec) leafVecs)
      Just rs -> do
        let raising = map (== NoVec) leafVecs
        rvs <- atomVectors params rs [ vs | (vs, True) <- zip vals raising ]
        pure (spliceVecs NoVec raising rvs)
    let overBound = [ l == Dropped || r == Dropped | (l, r) <- zip leafVecs rungVecs ]
        dropped = length (filter id overBound)
        guarded = isJust guardRungs && or [ isVec r && l == NoVec | (r, l) <- zip rungVecs leafVecs ]
    if guarded
      then pure (Left "a condition inside a rung raises at an input where an earlier condition of the rung already decides it, so that input would belong to no combination of the separate conditions", dropped)
      else do
        let witnessesOf = Map.map (take perCombination . reverse) $ Map.fromListWith (<>)
              [ (bs, [map snd c]) | (c, Vec bs, False) <- zip3 cands leafVecs overBound ]
            combos = [ [ odd (k `div` (2 ^ i)) | i <- [0 .. n - 1] ] | k <- [0 .. (2 ^ n :: Integer) - 1] ]
        buckets <- for combos \bs -> case Map.lookup bs witnessesOf of
          Just argss -> Bucket bs <$> witnessed argss False
          Nothing -> viaSolver params exprs space bs
        pure (Right buckets, dropped)

  -- The values of an input at which one evaluation of the conditions, with every other input at its
  -- first sample value, goes over the step bound. Each is evaluated alone, at the bound, so that a
  -- value that goes over it is found out for what it costs once, and not by the batch it is in. None
  -- where there is no bound, or one input (its candidates are these points), or the candidates
  -- are fewer than the points. The first value of an input is not tried: it is in the base point,
  -- and if that goes over the bound nothing is learned about any one input.
  heavyValues params exprs perInput nCands
    | isNothing ce.ceStepBound = pure Set.empty
    | length perInput < 2 || any (null . snd) perInput = pure Set.empty
    | nCands <= length points = pure Set.empty
    | otherwise = do
        base <- oneVector params exprs firsts
        if base == Dropped
          then pure Set.empty
          else do
            vecs <- for points \ (_, pt) -> oneVector params exprs pt
            pure (Set.fromList [ k | (((k, _), _), Dropped) <- zip points vecs ])
   where
    firsts = [ v | (_, v : _) <- perInput ]
    points =
      [ ((valueKey fv v, i), [ if j == i then v else w | (j, (_, w : _)) <- zip [0 :: Int ..] perInput ])
      | (i, (fv, _ : vs)) <- zip [0 :: Int ..] perInput, v <- vs ]

  valueKey fv v = (fv.fvSymbol, prettyLayout v)

  -- The decision's answer at each witness.
  -- A witness whose answer goes over the step bound leaves its bucket undecided: the input is a
  -- witness (its conditions were evaluated within its batch's share of the bound), but L4's answer there is not known.
  witnessed argss fromSolver = do
    rows <- for argss \args -> do
      r <- evalExprFor 1 (App emptyAnno t.ctName args)
      pure case r of
        Value nf | Just a <- ce.ceAnswer nf -> Right Row
          { rowArgs = args
          , rowArgsText = map (oneLine . prettyLayout . exactValue) args
          , rowAnswer = a, rowFromSolver = fromSolver }
        OverSteps -> Left ("L4's answer at a witness takes more than " <> stepsText <> " to work out (--max-steps)")
        _ -> Left "L4 produced no Catala-renderable value at a witness"
    pure case [ why | Left why <- rows ] of
      (why : _) -> Undecided why
      [] -> Witnessed [ r | Right r <- rows ]

  -- A bucket no candidate realises: the solver says it is impossible, or gives
  -- a witness the evaluator must confirm. Where the encoding reads a record
  -- cautiously ('asCautious'), its @unsat@ may rule out an input L4 gives a
  -- value at, so the solver is asked again without definedness, and only an
  -- @unsat@ there is impossible (from main's #938).
  viaSolver params exprs space bs = Bucket bs <$> solveOnce True (space.asScript bs)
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
            Just CsSat | (SList pairs : _) <- rest -> do
              let values = Map.fromList [ (Text.dropAround (== '|') s, v) | SList [Atom s, v] <- pairs ]
                  lifted = for space.asSpace.obFree \fv ->
                    maybe (Left ("no value for " <> fv.fvName)) (first modelErrorText . liftModelValue space.asSpace fv.fvSort)
                          (Map.lookup (Text.dropAround (== '|') fv.fvSymbol) values)
              case lifted of
                Left why -> pure (Undecided why)
                Right args -> do
                  [v] <- atomVectors params exprs [args]
                  case v of
                    Vec bs' | bs' == bs -> witnessed [args] True
                    -- never Impossible for this: the solver said sat, and a bound says nothing about L4's answer
                    Dropped -> pure (Undecided ("the solver's witness for a combination takes more than " <> stepsText <> " to evaluate in L4 (--max-steps), so L4 did not confirm it"))
                    _ -> pure (Undecided (if withDefinedness
                      then "the solver's witness for a combination does not realise it in L4 (an encoding defect)"
                      else "ruled out only by reading a record built with a field that may raise as raising whole, which L4 does not"))
            _ -> pure (Undecided ("the solver said unknown for a combination" <> maybe "" ("; likely cause: " <>) space.asSpace.obNonLinear))
          _ -> pure (Undecided "unreadable solver output")

  -- Each candidate's values for the conditions, by the evaluator: 'Nothing'
  -- when one raises (or does not reduce to a Boolean) there. Evaluated in
  -- batches, one module evaluation per batch, and one by one only when a batch
  -- raises.
  -- A batch is one evaluation, so its count is shared by every input in it:
  -- a batch stopped at a limit says nothing about any one of them, and each
  -- is tried on its own instead. With a step bound, a batch of k inputs has k
  -- times it (so that a decision whose every input needs fewer steps than the
  -- bound never falls back to one by one), and an input that goes over the
  -- bound on its own is 'Dropped'. An input that is in a batch which stays
  -- within k times the bound is not dropped, whatever it took by itself.
  atomVectors params atoms cands = concat <$> for (chunksOf 128 cands) \batch -> do
    r <- handle (\ (LimitStopped _) -> pure NoValue)
           (evalExprFor (length batch) (List emptyAnno [ bindAt params c (List emptyAnno atoms) | c <- batch ]))
    case r of
      Value nf | Just rows <- listOf nf, length rows == length batch -> pure (map (maybe NoVec Vec . boolsOf) rows)
      _ -> for batch (oneVector params atoms)

  -- One candidate's values, evaluated alone: at the step bound where there is one.
  oneVector params atoms c = do
    r1 <- evalExprFor 1 (bindAt params c (List emptyAnno atoms))
    pure case r1 of
      Value nf -> maybe NoVec Vec (boolsOf nf)
      OverSteps -> Dropped
      NoValue -> NoVec

  -- The parameters bound to a candidate's values, around an expression, at
  -- the parameters' own addresses.
  bindAt params vals body =
    LetIn emptyAnno
      [ LocalDecide emptyAnno
          (MkDecide emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing)
                    (MkAppForm emptyAnno r [] Nothing) v)
      | ((rs, _), v) <- zip params vals, r <- rs ]
      body

  -- The evaluation of an expression that is the work of k inputs, at k times the step bound where
  -- there is one. A stop at the step bound is 'OverSteps' where there is a bound, and any other
  -- stop at a limit ('isLimitStop': time and memory, which stop the run, and the obligations
  -- open) is 'LimitStopped' as it always has been, and stops the decision.
  evalExprFor :: Int -> Expr Resolved -> IO Eval
  evalExprFor k e = do
    let base = ce.ceEval
        cfg = case ce.ceStepBound of
          Just b -> base { maxClosureApplications = Just (if b > maxBound `div` k then maxBound else k * b) }
          Nothing -> base
    res <- execEvalExprInContextOfModule cfg tc.entityInfo e (ce.ceImportEnv, tc.module')
    case res of
      Just d
        | Reduction (Reduced nf) <- d.result -> pure (Value nf)
        | Reduction (ReducedErrored exc) <- d.result, isJust ce.ceStepBound, isStepStop exc -> pure OverSteps
        | Reduction (ReducedErrored exc) <- d.result, isLimitStop exc ->
            throwIO (LimitStopped (Text.unwords (prettyEvalException exc)))
      _ -> pure NoValue

  isStepStop = \case
    UserEvalException (OverBudget (ClosureApplications {})) -> True
    _ -> False

  stepsText = maybe "the step bound" (\ b -> tshow b <> " steps") ce.ceStepBound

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

-- | What the evaluator made of an expression.
data Eval
  = Value NF
  | NoValue
    -- ^ it raised, or did not reduce to a value
  | OverSteps
    -- ^ it went over the step bound ('ceStepBound')

-- | One candidate's values for the conditions.
data Vec
  = Vec [Bool]
  | NoVec
    -- ^ a condition raised there, or did not reduce to a Boolean
  | Dropped
    -- ^ an evaluation of the candidate, alone, went over the step bound
  deriving stock (Eq)

-- | The values of the candidates that were evaluated, put back among those that were not: where the flag is
-- set the next value of the list, where it is not the filler.
spliceVecs :: Vec -> [Bool] -> [Vec] -> [Vec]
spliceVecs fill = go
 where
  go [] _ = []
  go (True : fs) (v : vs) = v : go fs vs
  go (True : fs) [] = fill : go fs []
  go (False : fs) vs = fill : go fs vs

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
