{-# LANGUAGE GADTs #-}
module L4.EvaluateLazy
( EvalConfig(..)
, resolveEvalConfig
, resolveEvalConfigWithSafeMode
, parseFixedNow
, readFixedNowEnv
, EvalDirectiveResult (..)
, EvalDirectiveValue(..)
, AssertionOutcome(..)
, ReductionOutcome(..)
, EntityInfo
, execEvalModuleWithEnv
, execEvalModuleWithDeonticLog
, execEvalDirectivesThrough
, keepDirectives
, captureDeonticSteps
, execEvalModuleWithJSON
, execEvalExprInContextOfModule
, execEvalExprsInContextOfModule
, evalExprInEnvironment
, prettyEvalException
, prettyRefusal
, refusalMarker
, parseRefusalMarker
, Refusal(..)
, evalDirectiveCode
, evalExceptionCode
, prettyEvalDirectiveResult
, prettyEvalDirectiveResultWithFields
, evalDirectiveResultToJsonWithFields
, prettyAssertionOutcome
, prettyReductionOutcome
, postprocessTrace
, safePostprocessTrace
, tracePostprocessFailed
, traceUnavailable
, parseMaxFrameDepth
)
where

import Base
import qualified Base.Map as Map
import qualified Base.Text as Text
import L4.EvaluateLazy.DeonticStep (DeonticLog (..), DeonticStep, newDeonticLog)
import L4.EvaluateLazy.Machine
import L4.EvaluateLazy.Trace
import L4.Evaluate.ValueLazy
import L4.Evaluate.ValueLazyJSON (nfToJsonWithFieldNames) -- ToJSON instances for NF/Value/ReasonForBreach (batch --json), and the field-named writer
import L4.Parser.SrcSpan (SrcRange)
import L4.Annotation
import L4.Print
import L4.Limits (Limits (..), usualLimits)
import L4.Syntax
import qualified L4.TypeCheck as TypeCheck
import L4.TypeCheck.Types (EntityInfo)
import L4.TemporalContext (initialTemporalContext)
import L4.TracePolicy (TracePolicy)

import Control.Exception (try, evaluate, ErrorCall)
import Data.Time (UTCTime, getCurrentTime)
import qualified Data.Time.Format.ISO8601 as ISO8601
import System.Environment (lookupEnv)
import qualified Data.Aeson as Aeson

-----------------------------------------------------------------------------
-- Configuration for running evaluations.
--
-- The Eval monad itself (and the machine state) lives in
-- 'L4.EvaluateLazy.Machine'; this module provides the high-level driver.
-----------------------------------------------------------------------------

data EvalConfig = EvalConfig
  { evalTime :: !(Maybe UTCTime)
    -- ^ 'Nothing' means use the wall-clock at each evaluation (live mode).
    -- 'Just t' means use a fixed time (for tests / JL4_FIXED_NOW).
  , tracePolicy :: !TracePolicy
  , traceOnlyIn :: !(Maybe NormalizedUri)
    -- ^ 'Nothing', the default, evaluates every module of an import closure
    -- under 'tracePolicy'. @Just uri@ does so for the module at @uri@ alone:
    -- every other module's directives are evaluated all the same, and their
    -- results kept, but collect no trace. A caller that shows the directives
    -- of its entry module and no other's (@l4 run@) sets it to that module, so
    -- that an @#EVALTRACE@ in an imported module costs no more than an @#EVAL@
    -- does. The rules read it where a module is evaluated, 'LSP.L4.Rules'
    -- ('GetLazyEvaluationDependenciesFile'), and nowhere else:
    -- 'execEvalModuleWithEnv' evaluates the module it is given under
    -- 'tracePolicy' whatever this says, so 'L4.API' (which calls it directly
    -- for the module and for each import, and sets no such field) gives every
    -- module the full policy, and so would any new caller that evaluates
    -- modules itself instead of through the rules.
  , traceInDiagnostic :: !Bool
    -- ^ Whether a directive's diagnostic shows its trace after its result.
    -- 'True', the default: the editor shows the trace there. @l4 run@ prints
    -- each trace itself, under @Trace:@, and sets it to 'False', so that the
    -- trace is printed once and not again with the diagnostics. The rules read
    -- it where they turn a directive's result into a diagnostic
    -- ('LSP.L4.Rules', 'EvaluateLazy').
  , safeMode :: !Bool  -- ^ When True, HTTP operations (FETCH/POST) return errors instead of making requests
  , answerInJust :: !Bool
    -- ^ When True, a directive that answers @JUST x@ reads @x@ as deep as a
    -- directive that answers @x@ alone reads it: the JUST takes no level of
    -- the depth. A caller that asks for an answer as @JUST (f args)@, as
    -- @l4 batch@ and jl4-service's generated wrapper do, sets it, so that it
    -- reaches the same depth of the answer as a directive that asks for
    -- @f args@, and gives the same verdict.
  , tracePostprocessor :: [EvalTraceAction] -> EvalTrace
    -- ^ How a directive's trace is built from what the evaluation recorded:
    -- 'postprocessTrace'. A test replaces it with one that fails, to follow
    -- the fallback 'tracePostprocessFailed' out through a surface.
  , memoOperands :: !Bool
    -- ^ 'True', the default: an operand of a RAND or ROR that is the same rule
    -- applied to the same arguments, clock and events as one already applied
    -- is answered from the memo ('L4.EvaluateLazy.Machine.applyOperand').
    -- 'False' applies every operand afresh, as before there was a memo, and
    -- never works out a key. No command line option, service setting or other
    -- surface sets it: a test sets it to compare the answers of the two.
  , limits :: !Limits
    -- ^ Where L4 stops with what can grow without end: 'usualLimits', unless
    -- @--max-memory@ says other ones. The evaluator reads those on obligations
    -- and recursion. The rules, which are given this config, read those on what a
    -- warning lists where they check a module ('LSP.L4.Rules').
  }

resolveEvalConfig :: Maybe UTCTime -> TracePolicy -> IO EvalConfig
resolveEvalConfig mTime tracePolicy = resolveEvalConfigWithSafeMode mTime tracePolicy False

resolveEvalConfigWithSafeMode :: Maybe UTCTime -> TracePolicy -> Bool -> IO EvalConfig
resolveEvalConfigWithSafeMode mTime tracePolicy safe =
  pure (EvalConfig mTime tracePolicy Nothing True safe False postprocessTrace True usualLimits)

-- | Resolve the eval time: use the fixed time if set, otherwise get the wall clock.
resolveEvalTime :: EvalConfig -> IO UTCTime
resolveEvalTime cfg = case cfg.evalTime of
  Just t  -> pure t
  Nothing -> getCurrentTime

parseFixedNow :: Text -> Maybe UTCTime
parseFixedNow = ISO8601.iso8601ParseM . Text.unpack

readFixedNowEnv :: IO (Maybe UTCTime)
readFixedNowEnv = do
  menv <- lookupEnv "JL4_FIXED_NOW"
  pure $ menv >>= parseFixedNow . Text.pack

-- | For the given eval action, enable tracing and accumulate a trace.
--
-- We try to make it so that in principle, nested calls to `captureTrace`
-- will yield the correct result.
--
captureTrace :: Eval a -> Eval (a, [EvalTraceAction])
captureTrace m = do
  mtr <- asks (.evalTrace) -- save old state
  ntr <- liftIO (newIORef mempty)
  r <- local (\ s -> s { evalTrace = Just ntr }) m
  tas <- liftIO (readIORef ntr)
  combine mtr tas -- combine our trace with old trace if it was active
  pure (r, toList tas)
  where
    combine :: Maybe (IORef (DList EvalTraceAction)) -> DList EvalTraceAction -> Eval ()
    combine Nothing   _   = pure ()
    combine (Just tr) tas = liftIO (modifyIORef' tr (<> tas))

runConfig :: Config -> Eval WHNF
runConfig = \ case
  ForwardMachine env expr -> do
    traceEval (Enter expr)
    next <- forwardExpr env expr
    runConfig next
  MatchBranchesMachine generated scrutinee env branches -> do
    next <- matchBranches generated scrutinee env branches
    runConfig next
  MatchPatternMachine r env pat -> do
    next <- matchPattern r env pat
    runConfig next
  BackwardMachine whnf -> do
    traceEval (Exit (Right whnf))
    next <- backward whnf
    runConfig next
  EvalRefMachine r -> do
    traceEval (SetRef r)
    next <- evalRef r
    runConfig next
  DoneMachine whnf ->
    pure whnf

-- | Evaluate an EVAL directive. For this, we evaluate to normal form,
-- not just WHNF.
nfDirective :: EvalDirective -> Eval EvalDirectiveResult
nfDirective (MkEvalDirective r traced assertKind expr env) = do
  -- each directive starts with no memo of applied rules, so what one keeps
  -- alive ends with it
  resetContractMemo
  (v, mt) <-
    if traced
      then second Just <$> do
        captureTrace $ tryEval $ do
          whnf <- runConfig $ ForwardMachine env expr
          nfAnswer whnf
      else fmap (, Nothing) $ tryEval $ do
        whnf <- runConfig $ ForwardMachine env expr
        nfAnswer whnf
  postprocessed <- case mt of
    Nothing      -> pure Nothing
    Just actions -> do
      postprocess <- asks (.tracePostprocessor)
      Just <$> liftIO (safePostprocessTrace postprocess actions)
  let
    -- The root of the trace carries the outcome of the directive's expression.
    -- The trace records the reduction to weak head normal form, so an
    -- exception met only while the answer is read to normal form (a refusal
    -- inside a JUST, or at the end of a list) is not in it, and its root would
    -- show the answer's head as though it were the answer.
    finalTrace = rootCarriesOutcome v <$> postprocessed
    -- ... except the fallback for a trace that could not be built, whose only
    -- content is that it could not be: rewriting it leaves a node with no label
    -- and no reason, which reads as a trace of nothing.
    rootCarriesOutcome (Left exc) t@(Trace l steps (Right _))
      | not (traceUnavailable t) = Trace l steps (Left exc)
    rootCarriesOutcome _ t = t
    v' = case assertKind of
      NotAnAssert -> Reduction
        case v of
          -- A refusal is NOT an evaluation error: the model declined to
          -- answer, and every surface must be able to say so without calling
          -- the program broken.
          Left (RefusalException ref) -> ReducedRefused ref
          Left exc                    -> ReducedErrored exc
          Right nfv                   -> Reduced nfv
      AssertHolds -> Assertion
        case v of
          -- A refusal is a determinate outcome of the assertion, distinct
          -- both from a failure and from an error. '#ASSERT NOT e' where e
          -- refuses lands here too: 'NOT' desugars to an 'IfThenElse' that
          -- forces its scrutinee, so the refusal propagates and BOTH
          -- polarities report "refused" rather than one of them collapsing.
          Left (RefusalException ref) -> Refused ref
          -- An assertion whose expression RAISED is neither satisfied nor
          -- failed: the evaluator could not decide it. Collapsing the
          -- exception into 'False' made '#ASSERT P' and '#ASSERT NOT P'
          -- both report "assertion failed" whenever P raised, so a test
          -- suite could not tell a wrong answer from an error.
          Left exc                    -> Errored exc
          Right (MkNF (ValBool True)) -> Holds
          -- A result that is a bare assumed term did not raise, but it is
          -- no verdict either — neither TRUE nor FALSE. Report it exactly as
          -- the raising polarity does ('#ASSERT NOT b' forces b and raises
          -- 'Stuck'), so both polarities of an '#ASSERT' on an assumed
          -- BOOLEAN agree instead of one of them collapsing to "failed".
          Right (MkNF (ValAssumed a)) -> Errored (UserEvalException (Stuck a))
          Right _                     -> Fails
      AssertRefuses mwanted -> Assertion
        case v of
          Left (RefusalException ref)
            | Just wanted <- mwanted, wanted /= ref.message ->
                FailsBecause
                  ( "expected the refusal " <> quoted wanted
                    <> ", got " <> quoted ref.message )
            | otherwise -> Holds
          -- An error is not a refusal. Conflating them would destroy exactly
          -- the distinction '#ASSERT REFUSED' exists to test.
          Left exc -> Errored exc
          -- Nor is a bare assumed term an answer: it is reported as the plain
          -- '#ASSERT' reports it, as an assertion that could not be decided.
          Right (MkNF (ValAssumed a)) -> Errored (UserEvalException (Stuck a))
          -- A value read only to the depth a directive reads may refuse
          -- below it, so it is no evidence that the expression does not
          -- refuse: the assertion is undecided.
          Right nfv | reachesOmitted nfv -> Errored (UserEvalException ValueTooDeep)
          Right _  -> FailsBecause "expected a refusal, but the expression produced a value"
    quoted t = "\"" <> t <> "\""
  pure (MkEvalDirectiveResult r v' finalTrace)

-- | 'postprocessTrace', guarded so it can never escape an exception: if trace
-- post-processing throws (e.g. a malformed action sequence produced by an
-- unbalanced push/pop), degrade to a one-node fallback trace instead of letting
-- an ErrorCall abort the surrounding evaluation and discard the already-computed
-- #EVAL result. Catches 'ErrorCall' specifically — not 'SomeException'
-- — so asynchronous exceptions (request cancellation, timeouts) still propagate.
--
-- It takes the post-processing to run, normally 'postprocessTrace': no known
-- input makes that fail any more, so a test passes one that does.
safePostprocessTrace :: ([EvalTraceAction] -> EvalTrace) -> [EvalTraceAction] -> IO EvalTrace
safePostprocessTrace postprocess actions = do
  r <- try (evaluate (force (postprocess actions)))
  pure $ case r of
    Right t               -> t
    Left (_ :: ErrorCall) -> tracePostprocessFailed

-- | Fallback substituted for a trace when post-processing it fails. Keeps the
-- directive's result intact and degrades only the trace to a single marker
-- node, instead of letting the failure abort the surrounding evaluation.
tracePostprocessFailed :: EvalTrace
tracePostprocessFailed = Trace Nothing [] (Right (MkNF (ValString traceUnavailableMessage)))

traceUnavailableMessage :: Text
traceUnavailableMessage = "trace unavailable (internal error during trace post-processing)"

-- | Is this the fallback, rather than a trace? A surface that hands the trace to
-- a person has to say so: the fallback is a graph with one node.
traceUnavailable :: EvalTrace -> Bool
traceUnavailable = \ case
  Trace Nothing [] (Right (MkNF (ValString s))) -> s == traceUnavailableMessage
  _ -> False

postprocessTrace :: [EvalTraceAction] -> EvalTrace
postprocessTrace actions =
  let
    labels = collectTraceLabels actions
    splitActions = splitEvalTraceActions actions
    tracedHeap = buildEvalPreTraces splitActions
    mainTrace = case Map.lookup Nothing tracedHeap of
                  Nothing -> err
                  Just t  -> t
    err = error "postprocessTrace: no trace for main value"
    mainPreTrace = either err id mainTrace
    finalTrace = simplifyEvalTrace (buildEvalTrace labels tracedHeap Nothing mainPreTrace)
  in
    finalTrace

data EvalDirectiveResult =
  MkEvalDirectiveResult
    { range  :: Maybe SrcRange -- ^ of the (L)EVAL / DEONTIC directive
    , result :: EvalDirectiveValue
    , trace  :: Maybe EvalTrace
    }
  deriving stock (Generic, Show)
  deriving anyclass NFData

data EvalDirectiveValue =
    Assertion AssertionOutcome
    -- ^ @#ASSERT@ and @#ASSERT REFUSED@.
  | Reduction ReductionOutcome
    -- ^ @#EVAL@ \/ @#EVALTRACE@ \/ @#TRACE@.
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | What an @#ASSERT@ (of either kind) came to.
--
-- A refused assertion is neither satisfied, nor failed, nor an evaluation
-- error. Every consumer must render 'Refused' distinctly: collapsing it into
-- 'Fails' launders a declined answer into a determinate FALSE, and collapsing
-- it into 'Errored' reports a designed outcome as a defect.
data AssertionOutcome
  = Holds
    -- ^ The assertion is satisfied.
  | Fails
    -- ^ The assertion is not satisfied.
  | FailsBecause !Text
    -- ^ Not satisfied, with a specific explanation (what @#ASSERT REFUSED@
    -- reports when the expression produced a value, or refused with a
    -- different reason than the @BECAUSE@ clause named).
  | Refused !Refusal
    -- ^ The expression REFUSED: the model declined to answer.
  | Errored !EvalException
    -- ^ The expression raised before it could be decided.
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | What an @#EVAL@ came to. The refusal arm exists for the same reason as
-- 'AssertionOutcome'\'s: a refusal reaching a surface as an ordinary
-- 'EvalException' is rendered as a crash, which is the wrong answer.
data ReductionOutcome
  = Reduced !NF
  | ReducedRefused !Refusal
  | ReducedErrored !EvalException
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | The stable diagnostic code of a directive's outcome. See
-- 'L4.TypeCheck.Types.checkErrorCode' for what a code promises. A directive
-- that raised has the code of what it raised, an @#ASSERT@ included: that is
-- neither a pass nor a failed verdict.
evalDirectiveCode :: EvalDirectiveValue -> Text
evalDirectiveCode = \ case
  Assertion Holds              -> "eval/assertion-passed"
  Assertion Fails              -> "eval/assertion-failed"
  Assertion (FailsBecause _)   -> "eval/assertion-failed"
  Assertion (Refused _)        -> "eval/refused"
  Assertion (Errored exc)      -> evalExceptionCode exc
  Reduction (Reduced _)        -> "eval/result"
  Reduction (ReducedRefused _) -> "eval/refused"
  Reduction (ReducedErrored exc) -> evalExceptionCode exc

prettyEvalDirectiveValue :: EvalDirectiveValue -> Text
prettyEvalDirectiveValue (Assertion a) = prettyAssertionOutcome a
prettyEvalDirectiveValue (Reduction v) = prettyReductionOutcome v

-- | The outcomes of an @#ASSERT@, as the user sees them. The exception case
-- keeps the exception's own lines verbatim under a header, so the reason
-- (division by zero, an assumed term, a CONSIDER with no matching branch, …)
-- is never lost. Every surface that renders an assertion goes through here.
prettyAssertionOutcome :: AssertionOutcome -> Text
prettyAssertionOutcome Holds            = "assertion satisfied"
prettyAssertionOutcome Fails            = "assertion failed"
prettyAssertionOutcome (FailsBecause t) = "assertion failed: " <> t
prettyAssertionOutcome (Refused r)      =
  Text.unlines ("assertion refused:" : prettyRefusal r)
prettyAssertionOutcome (Errored exc)    =
  Text.unlines ("assertion could not be evaluated:" : prettyEvalException exc)

-- | The outcomes of an @#EVAL@, as the user sees them.
prettyReductionOutcome :: ReductionOutcome -> Text
prettyReductionOutcome (Reduced v)          = prettyLayout v
prettyReductionOutcome (ReducedRefused r)   = Text.unlines (prettyRefusal r)
prettyReductionOutcome (ReducedErrored exc) = Text.unlines (prettyEvalException exc)

-- | Prints the results but not the range of an eval directive, including
-- the trace if present.
--
prettyEvalDirectiveResult :: EvalDirectiveResult -> Text
prettyEvalDirectiveResult (MkEvalDirectiveResult _range res mtrace) =
   prettyEvalDirectiveValue res
   <> case mtrace of
        Nothing -> Text.empty
        Just t  -> "\n─────\n" <> prettyLayout t

-- | Like 'prettyEvalDirectiveResult' but uses named-field syntax (WITH / IS)
-- for constructors whose field names are provided.
prettyEvalDirectiveResultWithFields :: ConstructorFieldNames -> EvalDirectiveResult -> Text
prettyEvalDirectiveResultWithFields fields (MkEvalDirectiveResult _range res mtrace) =
   prettyEvalDirectiveValueWithFields fields res
   <> case mtrace of
        Nothing -> Text.empty
        Just t  -> "\n─────\n" <> prettyLayout t

-- ----------------------------------------------------------------------------
-- ToJSON instances for batch --json output
--
-- `l4 batch` removes a module's #ASSERTs before it runs a row, so a batch row
-- meets only the Reduction arms below; the Assertion arms keep the encoding
-- total.
-- ----------------------------------------------------------------------------

instance Aeson.ToJSON EvalDirectiveResult where
  toJSON (MkEvalDirectiveResult _range res _trace) = Aeson.object
    [ "result" Aeson..= res
    , "trace"  Aeson..= Aeson.Null
    ]

instance Aeson.ToJSON EvalDirectiveValue where
  toJSON (Assertion Holds) = Aeson.object
    [ "type"  Aeson..= ("assertion" :: Text)
    , "value" Aeson..= True
    ]
  toJSON (Assertion Fails) = Aeson.object
    [ "type"  Aeson..= ("assertion" :: Text)
    , "value" Aeson..= False
    ]
  toJSON (Assertion a@(FailsBecause _)) = Aeson.object
    [ "type"  Aeson..= ("assertion" :: Text)
    , "value" Aeson..= False
    , "error" Aeson..= prettyAssertionOutcome a
    ]
  -- Still an assertion (consumers counting them must see it), with a value
  -- that is neither true nor false. A refusal is reported under its own key,
  -- NOT under "error": a consumer that treats every non-boolean assertion as
  -- a broken program is exactly what REFUSE exists to prevent.
  toJSON (Assertion (Refused r)) = Aeson.object
    [ "type"    Aeson..= ("assertion" :: Text)
    , "value"   Aeson..= Aeson.Null
    , "refused" Aeson..= Aeson.object [ "reason" Aeson..= r.message ]
    ]
  toJSON (Assertion a@(Errored _)) = Aeson.object
    [ "type"  Aeson..= ("assertion" :: Text)
    , "value" Aeson..= Aeson.Null
    , "error" Aeson..= prettyAssertionOutcome a
    ]
  toJSON (Reduction (Reduced val)) = Aeson.toJSON val
  toJSON (Reduction (ReducedRefused r)) = Aeson.object
    [ "refused" Aeson..= Aeson.object [ "reason" Aeson..= r.message ]
    ]
  toJSON (Reduction (ReducedErrored exc)) = Aeson.object
    [ "error" Aeson..= Text.unlines (prettyEvalException exc)
    ]

-- | A result as its 'Aeson.ToJSON' instance writes it, except that a value's
-- constructors are written with the names of their fields
-- ('nfToJsonWithFieldNames'): @{"Injury": {"days off work": 3}}@, as
-- jl4-service answers it and reads it as an input, where the instance writes
-- @{"Injury": [3]}@. @l4 batch@ writes its results so (review of #779,
-- 2026-11-20).
evalDirectiveResultToJsonWithFields :: ConstructorFieldNames -> EvalDirectiveResult -> Aeson.Value
evalDirectiveResultToJsonWithFields fields r@(MkEvalDirectiveResult _range res _trace) = case res of
  Reduction (Reduced val) -> Aeson.object
    [ "result" Aeson..= nfToJsonWithFieldNames fields val
    , "trace"  Aeson..= Aeson.Null
    ]
  _ -> Aeson.toJSON r

prettyEvalDirectiveValueWithFields :: ConstructorFieldNames -> EvalDirectiveValue -> Text
prettyEvalDirectiveValueWithFields _fields (Assertion a)                    = prettyAssertionOutcome a
prettyEvalDirectiveValueWithFields _fields (Reduction (ReducedErrored exc)) = Text.unlines (prettyEvalException exc)
prettyEvalDirectiveValueWithFields _fields (Reduction (ReducedRefused r))   = Text.unlines (prettyRefusal r)
prettyEvalDirectiveValueWithFields fields  (Reduction (Reduced v))          = prettyLayoutNF fields v

-- | Evaluate WHNF to NF, with a cutoff (which possibly could be made configurable).
nf :: WHNF -> Eval NF
nf = nfAux maximumStackSize

-- | Whether a normal form stops anywhere at the depth a directive reads,
-- leaving a part of the value unread.
reachesOmitted :: NF -> Bool
reachesOmitted Omitted = True
reachesOmitted (MkNF v) = any reachesOmitted v

-- | The normal form of a directive's answer. Under 'answerInJust' a @JUST x@
-- answer is the caller's envelope, so @x@ is read from the full depth, as a
-- directive that asked for @x@ alone reads it.
nfAnswer :: WHNF -> Eval NF
nfAnswer whnf = do
  wrapped <- getAnswerInJust
  case whnf of
    -- Only a JUST is the caller's envelope; any other constructor of one
    -- field is the rule's, and takes a level as it does without the setting.
    ValConstructor con [r]
      | wrapped, getUnique con == TypeCheck.justUnique -> do
          inner <- runConfig (EvalRefMachine r)
          v <- nf inner
          pure (MkNF (ValConstructor con [v]))
    _ -> nf whnf

nfAux :: Int -> WHNF -> Eval NF
nfAux  d _v | d < 0                  = pure Omitted
nfAux _d (ValNumber i)               = pure (MkNF (ValNumber i))
nfAux _d (ValString s)               = pure (MkNF (ValString s))
nfAux _d (ValDate day)               = pure (MkNF (ValDate day))
nfAux _d (ValTime tod)               = pure (MkNF (ValTime tod))
nfAux _d (ValDateTime utc tz)        = pure (MkNF (ValDateTime utc tz))
nfAux _d ValNil                      = pure (MkNF ValNil)
nfAux  d (ValCons r1 r2)             = do
  v1 <- evalAndNF d r1
  v2 <- evalAndNF d r2
  pure (MkNF (ValCons v1 v2))
nfAux _d (ValClosure givens e env)   = pure (MkNF (ValClosure givens e env))
nfAux _d (ValNullaryBuiltinFun b)    = pure (MkNF (ValNullaryBuiltinFun b))
nfAux d (ValObligation env party act due followup lest) = do
  party' <- traverseAndNF d party
  due' <- traverseAndNF d due
  pure (MkNF (ValObligation env party' act due' followup lest))
nfAux _d (ValUnaryBuiltinFun b)      = pure (MkNF (ValUnaryBuiltinFun b))
nfAux _d (ValBinaryBuiltinFun b)     = pure (MkNF (ValBinaryBuiltinFun b))
nfAux _d (ValTernaryBuiltinFun b)    = pure (MkNF (ValTernaryBuiltinFun b))
nfAux  d (ValPartialTernary b r1)    = do
  v1 <- evalAndNF d r1
  pure (MkNF (ValPartialTernary b v1))
nfAux  d (ValPartialTernary2 b r1 r2) = do
  v1 <- evalAndNF d r1
  v2 <- evalAndNF d r2
  pure (MkNF (ValPartialTernary2 b v1 v2))
nfAux _d (ValUnappliedConstructor n) = pure (MkNF (ValUnappliedConstructor n))
nfAux  d (ValConstructor n rs)       = do
  vs <- traverse (evalAndNF d) rs
  pure (MkNF (ValConstructor n vs))
nfAux _d (ValAssumed n)              = pure (MkNF (ValAssumed n))
nfAux _d (ValEnvironment env)        = pure (MkNF (ValEnvironment env))
nfAux d (ValBreached r')             = do
  r <- case r' of
    DeadlineMissed ev'party ev'act ev'timestamp party act deadline -> do
      ev'party' <- evalAndNF d ev'party
      act' <- evalAndNF d ev'act
      party' <- evalAndNF d party
      pure (DeadlineMissed ev'party' act' ev'timestamp party' act deadline)
    ExplicitBreach mParty mReason -> do
      mParty' <- traverse (evalAndNF d) mParty
      mReason' <- traverse (evalAndNF d) mReason
      pure (ExplicitBreach mParty' mReason')
  pure (MkNF (ValBreached r))
nfAux d (ValROp env op l r) = do
  l' <- traverseAndNF d l
  r' <- traverseAndNF d r
  pure (MkNF (ValROp env op l' r'))

traverseAndNF :: Int -> Either a WHNF -> Eval (Either a (Value NF))
traverseAndNF d = traverse (traverse (evalAndNF d))

evalAndNF :: Int -> Reference -> Eval NF
evalAndNF d r = do
  w <- runConfig (EvalRefMachine r)
  nfAux (d - 1) w

-- | Main entry point.
--
-- Given an initial environment (which is supposed to contain the environment for
-- imported entities), evaluate a module.
--
-- Returns the environment of the entities defined in *this* module, and
-- the results of the (L)EVAL directives in this module.
--
execEvalModuleWithEnv :: EvalConfig -> EntityInfo -> Environment -> Module Resolved -> IO (Environment, [EvalDirectiveResult])
execEvalModuleWithEnv = execEvalModuleWith nfDirective

-- | 'execEvalModuleWithEnv' with the deontic step log on: each directive's
-- result comes with the steps the machine took while it was evaluated. The
-- result half is exactly what 'execEvalModuleWithEnv' gives; the log is
-- off for every other entry point, and a run's result does not depend on it.
execEvalModuleWithDeonticLog :: EvalConfig -> EntityInfo -> Environment -> Module Resolved -> IO (Environment, [(EvalDirectiveResult, [DeonticStep])])
execEvalModuleWithDeonticLog = execEvalModuleWith (captureDeonticSteps . nfDirective)

-- | The module's directives, each evaluated by an action that the caller runs,
-- and can stop: with a time limit, say. One that is stopped leaves the next to
-- start as if it had not run. The caller runs each in a thread of its own,
-- since a value that a thread was stopped working out looks to that thread like
-- one that needs itself.
execEvalDirectivesThrough :: (Maybe SrcRange -> IO EvalDirectiveResult -> IO r) -> EvalConfig -> EntityInfo -> Environment -> Module Resolved -> IO [r]
execEvalDirectivesThrough through evalConfig entityInfo env m =
  snd <$> execEvalModuleWith apart evalConfig entityInfo env m
 where
  apart d@(MkEvalDirective range _ _ _ _) = do
    s <- ask
    liftIO do
      stack <- newIORef emptyStack
      temporalContext <- newIORef =<< readIORef s.temporalContext
      reofferedEvents <- newIORef mempty
      contractMemo <- newIORef emptyContractMemo
      through range (runEval s { stack, temporalContext, reofferedEvents, contractMemo } (nfDirective d))

-- | Run a directive's evaluation with a fresh step log installed, and
-- return the steps it took, newest last. The log is one per call, so
-- directives do not share steps.
captureDeonticSteps :: Eval a -> Eval (a, [DeonticStep])
captureDeonticSteps m = do
  l <- liftIO newDeonticLog
  r <- local (\ s -> s { deonticLog = Just l }) m
  steps <- liftIO (readIORef l.dlSteps)
  pure (r, toList steps)

execEvalModuleWith :: (EvalDirective -> Eval r) -> EvalConfig -> EntityInfo -> Environment -> Module Resolved -> IO (Environment, [r])
execEvalModuleWith runDirective evalConfig entityInfo env m@(MkModule _ moduleUri _) = do
  st0 <- mkInitialEvalState evalConfig entityInfo moduleUri
  r <- try (runEval st0 (evalModuleAndDirectivesWith runDirective env m))
  case r of
    Left exc -> do
      hPutStrLn stderr $ "Eval failure in module: " <> show moduleUri
      traverse_ (hPutStrLn stderr . Text.unpack) (prettyEvalException exc)
      -- exceptions at the top-level are unusual; after all, we don't actually
      -- force any evaluation here, and we catch exceptions for eval directives
      pure (emptyEnvironment, [])
    Right result -> pure result

mkInitialEvalState :: EvalConfig -> EntityInfo -> NormalizedUri -> IO EvalState
mkInitialEvalState evalConfig entityInfo moduleUri = do
  stack     <- newIORef emptyStack
  supply    <- newIORef 0
  actualTime <- resolveEvalTime evalConfig
  let temporalCtx = initialTemporalContext actualTime
  temporalContext <- newIORef temporalCtx
  let evalTrace = Nothing
      deonticLog = Nothing
  reofferedEvents <- newIORef mempty
  contractMemo <- newIORef emptyContractMemo
  maxFrameDepth <- fromMaybe evalConfig.limits.maxFrameDepth <$> readMaxFrameDepthEnv
  pure MkEvalState {moduleUri, stack, supply, evalTrace, deonticLog, entityInfo, evalTime = actualTime, temporalContext, tracePolicy = evalConfig.tracePolicy, safeMode = evalConfig.safeMode, answerInJust = evalConfig.answerInJust, maxFrameDepth, maxObligations = evalConfig.limits.maxObligations, tracePostprocessor = evalConfig.tracePostprocessor, memoOperands = evalConfig.memoOperands, reofferedEvents, contractMemo}

-- | @JL4_MAX_FRAME_DEPTH@, a whole number from 1 to the largest 'Int',
-- replaces the limit of the config ('L4.Limits.maxFrameDepth'). Anything else
-- leaves it.
readMaxFrameDepthEnv :: IO (Maybe Int)
readMaxFrameDepthEnv = (>>= parseMaxFrameDepth) <$> lookupEnv "JL4_MAX_FRAME_DEPTH"

-- | Only ASCII decimal digits, with no leading zero, from 1 to the largest
-- 'Int'. 'readMaybe' alone reads Haskell syntax (@0x12C@, @(300)@, @ 300@),
-- and read as an 'Int', 2^64 + 1 wraps to 1, so the digits are checked first
-- and the number is read as an 'Integer'.
parseMaxFrameDepth :: String -> Maybe Int
parseMaxFrameDepth s = case s of
  c : _ | c /= '0', all (\d -> d >= '0' && d <= '9') s
        , n <- read s :: Integer
        , n <= toInteger (maxBound :: Int) -> Just (fromInteger n)
  _ -> Nothing

-- | Evaluate the module, then run each of its directives as given.
--
-- TODO: This currently allocates the initial environment once per module.
-- This isn't a big deal, but can we somehow do this only once per program,
-- for example by passing this in from the outside?
evalModuleAndDirectivesWith :: (EvalDirective -> Eval r) -> Environment -> Module Resolved -> Eval (Environment, [r])
evalModuleAndDirectivesWith runDirective env m = do
  ienv <- initialEnvironment
  (env', directives) <- evalModule (env <> ienv) m
  results <- traverse runDirective directives
  -- NOTE: We are only returning the new definitions of this module, not any imports.
  -- Depending on future export semantics, this may have to change.
  pure (env', results)

-- | Evaluate module with JSON input bindings for batch processing.
-- JSON keys are matched to ASSUME'd L4 variables by name.
-- The approach: first evaluate the module normally (which pre-allocates References),
-- then write JSON values into the References for ASSUME'd variables.
evalModuleAndDirectivesWithJSON :: Aeson.Value -> Environment -> Module Resolved -> Eval (Environment, [EvalDirectiveResult])
evalModuleAndDirectivesWithJSON json env m = do
  ienv <- initialEnvironment
  (moduleEnv, dirs) <- evalModule (env <> ienv) m
  -- Now write JSON values into the pre-allocated References
  -- The combined environment includes both the initial env and the moduleEnv
  let combinedEnv = moduleEnv <> env <> ienv
  writeJSONToReferences json combinedEnv
  results <- traverse nfDirective dirs
  pure (moduleEnv, results)

execEvalModuleWithJSON :: EvalConfig -> EntityInfo -> Aeson.Value -> Module Resolved -> IO (Environment, [EvalDirectiveResult])
execEvalModuleWithJSON evalConfig entityInfo json m@(MkModule _ moduleUri _) = do
  st0 <- mkInitialEvalState evalConfig entityInfo moduleUri
  r <- try (runEval st0 (evalModuleAndDirectivesWithJSON json emptyEnvironment m))
  case r of
    Left exc -> do
      hPutStrLn stderr $ "Eval failure in module: " <> show moduleUri
      traverse_ (hPutStrLn stderr . Text.unpack) (prettyEvalException exc)
      pure (emptyEnvironment, [])
    Right result -> pure result

{- | Evaluate an expression in the context of a module and initial environment.

Didn't try to cache even more computation with rules,
because the current Rule type seems to
be Uri-focused, and so you'll emd up needing to pretty print and then re-parse.
Also, it's not clear how much caching can actually be done,
given that we won't be re-using the result from this.
 -}
execEvalExprInContextOfModule :: EvalConfig -> EntityInfo -> Expr Resolved -> (Environment, Module Resolved) -> IO (Maybe EvalDirectiveResult)
execEvalExprInContextOfModule evalConfig entityInfo expr (env, m) = do
  let
    evalExprDirective =
      Directive emptyAnno $ LazyEval emptyAnno expr
    -- Didn't make a new module that imported the context module,
    -- because making the import requires a Resolved.
    -- Filter directives recursively (including in nested sections)
    moduleWithoutDirectives = filterDirectivesFromModule m
  (_, res) <- execEvalModuleWithEnv evalConfig entityInfo env (evalExprDirective `prependToModule` moduleWithoutDirectives)
  case res of
    [result] -> pure (Just result)
    _        -> pure Nothing
  where
    prependToModule :: TopDecl Resolved -> Module Resolved -> Module Resolved
    prependToModule newDecl = over moduleTopDecls (newDecl :)

-- | Evaluate an expression to normal form in an environment that an earlier
-- evaluation left behind, as the machine evaluates an expression it meets in
-- that environment ('ForwardMachine'), and not as a directive of a module.
-- It is given the module, and the environment its declarations are evaluated
-- in (its own top-level bindings over its imports'), and the module's
-- @TIMEZONE IS@ declarations are applied first in that environment, as they
-- are while the module is evaluated, so that @TODAY@ and @CURRENTTIME@ mean
-- what they meant there. That is not the environment of the expression: an
-- obligation of a rule from an imported file has the imported file's, which
-- holds neither the zone's name nor the main file's names. What is built in
-- (@TRUE@, say) is known in any of them.
-- The state is made as every entry point makes it, so the configuration and
-- the limits (the frame limit among them) are the module's own. An exception
-- of the evaluator comes back as its message, on one line.
--
-- @L4.Lts.WhatIf@ uses it to work out the party of an obligation in force from
-- the obligation's own environment, so that an act can be built and listed
-- under the party that the machine itself would name.
evalExprInEnvironment :: EvalConfig -> EntityInfo -> Module Resolved -> Environment -> Environment -> Expr Resolved -> IO (Either Text NF)
evalExprInEnvironment evalConfig entityInfo (MkModule ann moduleUri section) docEnv env expr = do
  st0 <- mkInitialEvalState evalConfig entityInfo moduleUri
  let MkSection sann sresolved maka _ = section
      timezones = MkModule ann moduleUri (MkSection sann sresolved maka (timezoneDecls section))
  r <- runEval st0 $ tryEval do
    builtIn <- initialEnvironment
    _ <- evalModule docEnv timezones
    runConfig (ForwardMachine (env <> builtIn) expr) >>= nf
  pure (either (Left . Text.unwords . concatMap Text.words . prettyEvalException) Right r)
  where
    timezoneDecls (MkSection _ _ _ decls) = concatMap timezoneDecl decls
    timezoneDecl = \ case
      d@(Timezone _ _) -> [d]
      Section _ sec    -> timezoneDecls sec
      _                -> []

-- | 'execEvalExprInContextOfModule' for many expressions, in one evaluation
-- of the module: each one's result, in order, or 'Nothing' for all of them
-- when the evaluation did not give one result for each.
execEvalExprsInContextOfModule :: EvalConfig -> EntityInfo -> [Expr Resolved] -> (Environment, Module Resolved) -> IO [Maybe EvalDirectiveResult]
execEvalExprsInContextOfModule _ _ [] _ = pure []
execEvalExprsInContextOfModule evalConfig entityInfo exprs (env, m) = do
  let directives = [ Directive emptyAnno (LazyEval emptyAnno e) | e <- exprs ]
  (_, res) <- execEvalModuleWithEnv evalConfig entityInfo env (over moduleTopDecls (directives <>) (filterDirectivesFromModule m))
  pure $ if length res == length exprs then map Just res else map (const Nothing) exprs

-- | Recursively filter out all Directive nodes from a module (including nested sections)
filterDirectivesFromModule :: Module Resolved -> Module Resolved
filterDirectivesFromModule = keepDirectives (const False)

-- | The module with only those of its directives, in its sections too, that pass
-- the test.
keepDirectives :: (Directive Resolved -> Bool) -> Module Resolved -> Module Resolved
keepDirectives keep (MkModule ann uri top) = MkModule ann uri (inSection top)
  where
    inSection (MkSection sann sresolved maka decls) =
      MkSection sann sresolved maka (mapMaybe filterTopDecl decls)
    filterTopDecl :: TopDecl Resolved -> Maybe (TopDecl Resolved)
    filterTopDecl d@(Directive _ x) = if keep x then Just d else Nothing
    filterTopDecl (Section sann sec) = Just (Section sann (inSection sec))  -- Recurse into sections
    filterTopDecl other = Just other  -- Keep everything else
