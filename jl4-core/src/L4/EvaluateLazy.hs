{-# LANGUAGE GADTs #-}
module L4.EvaluateLazy
( EvalConfig(..)
, NormLogMutant(..)
, AllocationLimit(..)
, resolveEvalConfig
, resolveEvalConfigWithSafeMode
, withCountedBudgets
, skipLedgerDisplay
, EvalLimits (..)
, applyEvalLimits
, withTracedWorkNumber
, withRunStop
, parseFixedNow
, readFixedNowEnv
, EvalDirectiveResult (..)
, DatedDisplay (..)
, TraceClock (..)
, EvalDirectiveValue(..)
, AssertionOutcome(..)
, ReductionOutcome(..)
, EntityInfo
, getTemporalContext
, setTemporalContext
, withEvalClauses
, execEvalModuleWithEnv
, execEvalModuleWithEnvAndImports
, execEvalModuleWithDeonticLog
, placeTimesIn
, execEvalDirectivesThrough
, keepDirectives
, captureDeonticSteps
, execEvalModuleWithJSON
, execEvalExprInContextOfModule
, execEvalExprInContextOfModuleWith
, evalExprInEnvironment
, moduleEnvironment
, RootFills
, Presumed (..)
, PresumedOrigin (..)
, renderPresumedPath
, requestPresumed
, moduleDeclares
, prettyEvalException
, prettyRefusal
, Refusal(..)
, evalDirectiveCode
, evalExceptionCode
, prettyEvalDirectiveResult
, prettyEvalDirectiveResultWithFields
, datedOr
, withNumberClock
, agreedClock
, isDatedResult
, prettyNotes
, defaultNotes
, evalDirectiveResultToJsonWithFields
, failedIfCut
, prettyAssertionOutcome
, prettyReductionOutcome
, prettyUndetermined
, undeterminedJson
, postprocessTrace
, safePostprocessTrace
, tracePostprocessFailed
, traceUnavailable
, parseMaxFrameDepth
, prettyLedger
, prettyShownValue
, ShownValue (..)
, LedgerDisplay (..)
  -- * Ledger substrate (M0). Exposed for the test suite; not part of the
  -- stable public API.
, Eval
, tellEvent
, currentLedger
, currentStore
, runEvalAction
, evalExprForLedger
, evalExprForLedgerWithEnv
, moduleEnvForLedger
, maximumObligations
)
where

import Base
import L4.Discharge (dischargeModuleWith, sectionBinders, Binder (..))
import qualified Base.DList as DList
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Data.IntMap.Lazy as LazyIntMap
import qualified Data.IntMap.Strict as IntMap
import qualified Base.Text as Text
import L4.EvaluateLazy.Machine
import L4.EvaluateLazy.PartyKey (noParties)
import L4.EvaluateLazy.SiblingReads (emptySiblingState)
import L4.EvaluateLazy.DeonticStep (DeonticLog (..), DeonticStep, newDeonticLogWith)
import L4.EvaluateLazy.Trace
import L4.Evaluate.Ledger
  ( EventRoute (..)
  , Ledger
  , LedgerEvent
  , LedgerEvent' (..)
  , LedgerStore
  , LedgerStore' (..)
  , Path
  , Provenance (..)
  , emptyStore
  , droppedMark
  , skipped
  )
import L4.Evaluate.NormLog (prettyNormEntry)
import L4.Evaluate.ReadBudget
import L4.Evaluate.ValueLazy
import L4.Instant (TraceClock (..), dayNumberFromDay, renderInstant, serialToUTCTime)
import L4.Evaluate.ValueLazyJSON (nfToJsonWithFieldNames) -- and the ToJSON instances for NF/Value/ReasonForBreach (batch --json)
import L4.Parser.SrcSpan (SrcRange)
import L4.Annotation
import L4.Print
import L4.Syntax
import qualified L4.TypeCheck as TypeCheck
import L4.TypeCheck.Types (EntityInfo, ListCaps)
import L4.TemporalContext (EvalClause, TemporalContext, applyEvalClauses, initialTemporalContext, noReads)
import L4.TracePolicy (TracePolicy)

import Control.Exception (throwIO, try, evaluate, finally, catch, ErrorCall)
import GHC.IO.Exception (AllocationLimitExceeded (..))
import Data.Int (Int64)
import System.Mem (performMajorGC)
import System.Mem.StableName (StableName, hashStableName, makeStableName)
import GHC.Conc (setAllocationCounter, enableAllocationLimit, disableAllocationLimit)
import Data.Time (UTCTime, getCurrentTime)
import qualified Data.Time as Time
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
  , requestRecord :: !(Maybe Text)
    -- ^ The record type a wrapper decodes the request's arguments into, when
    -- the evaluation has a request (@l4 batch@, the service's wrapper path):
    -- 'L4.Presumption.requestRecordName'. 'Nothing' for @#EVAL@ and @l4 run@,
    -- where every decode is the rules' own. See 'presumeDefaults'.
  , presumeDefaults :: !Bool
    -- ^ T4's presumption switch (TYPICALLY-ONE-BEHAVIOUR-SPEC.md §5), on by
    -- default. Off (\"hard\"): a @TYPICALLY@ default is not used where a
    -- value could be supplied, so a section @GIVEN@ that nothing supplies is
    -- an assumed term and an absent JSON field is a missing one. On
    -- (\"soft\"): defaults apply. @null@ never takes a default either way.
    --
    -- The switch withdraws a default only where a request can supply its
    -- value (T4b): a section @GIVEN@ at the root, and a field of the request's
    -- own decode ('requestRecord'). A decode the rules make of their own
    -- always fills its defaults.
  , allocationLimit :: !(Maybe AllocationLimit)
    -- ^ A cap on what one evaluation may allocate, counted on the thread that
    -- runs it. 'Nothing' (the default) sets none. A caller that evaluates
    -- through a build system (jl4-service's wrapper path, which runs the
    -- module as a Shake rule) must say so here, because GHC's allocation
    -- counter belongs to a thread and the rule runs on another one than the
    -- caller's: a limit set on the caller never sees it.
  , operandsInStep :: !Bool
    -- ^ smucclaw/l4-ide#1069: run a @RAND@'s operands in step, one event at a
    -- time (Note [Operands in step] in "L4.EvaluateLazy.Machine"); on by
    -- default, under every trace policy. 'False' runs every @RAND@ as all of
    -- them ran before, one operand over the whole stream and then the other,
    -- where the sibling-read check refuses what that order gets wrong; it is
    -- there only so that tests can compare the two orders.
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
  , maxOpenObligations :: !(Maybe Int)
    -- ^ smucclaw/l4-ide#1075: the most obligations one directive may have
    -- open at once ('OpenObligations'); 'Nothing' sets no limit. The shared
    -- default ('resolveEvalConfig') sets none; 'withCountedBudgets' sets
    -- 'maximumOpenObligations'.
  , maxClosureApplications :: !(Maybe Int)
    -- ^ the most applications of L4 functions one directive may make
    -- ('ClosureApplications'); 'Nothing' sets no limit. Set as
    -- 'maxOpenObligations' is, to 'maximumClosureApplications'.
  , directiveSeconds :: !(Maybe Int)
    -- ^ the opt-in wall-clock limit on each directive, in seconds
    -- ('TimeLimit'; @--eval-timeout@). 'Nothing' by default.
  , directiveMegabytes :: !(Maybe Int)
    -- ^ the opt-in allocation limit on each directive, in megabytes
    -- ('MemoryLimit'; @--max-eval-memory-mb@). 'Nothing' by default. Unlike
    -- 'allocationLimit', which caps a whole module from outside, this one is
    -- measured from each directive's start; going over it, or over
    -- 'directiveSeconds', stops the run (ruling L2), and no directive after
    -- that one is evaluated.
  , directiveMegabytesInUse :: !(Maybe Int)
    -- ^ the limit on the memory each directive may use, in megabytes
    -- ('MemoryLimit' 'InUse'). 'Nothing' by default, and set by @l4 prove@, @l4 lts@
    -- and @l4 explore@ (@--max-memory-mb@). Going over it stops that directive,
    -- and not the run.
  , runStop :: !(Maybe (IORef (Maybe (Budget, Maybe SrcRange))))
    -- ^ what says the run has stopped, shared by every module evaluated
    -- under this configuration ('withRunStop'), so that a stop in an
    -- imported module's directive stops the importing module's too.
    -- 'Nothing' (the default) gives each module's evaluation its own.
  , maxTracedClosureApplications :: !(Maybe (Maybe Int))
    -- ^ the work number for a directive that collects a trace, where it is
    -- not 'maxClosureApplications' ('withTracedWorkNumber'). 'Nothing' (the
    -- shared default, so jl4-service's) uses 'maxClosureApplications';
    -- @Just Nothing@ sets no limit. 'withCountedBudgets' sets
    -- 'maximumTracedClosureApplications'.
  , normLog :: !Bool
    -- ^ NORM-LOG-SPEC N6: write each norm's fates into the directive's norm
    -- ledger ('L4.Evaluate.Ledger.normLedger'). Off by default, and no
    -- surface turns it on yet (the read side that needs it is a later phase);
    -- a test sets it to read the entries and to prove the writer changes no
    -- answer.
  , normLogMutant :: !NormLogMutant
    -- ^ TEST ONLY. A deliberately wrong writer ('NormLogMutant'): one that
    -- also writes the OFFICIAL ledger, where a drafter's @RECALL@ and the
    -- printed listing see it, or one that evaluates a party nothing has asked
    -- for. It exists so that the test that proves the writer is an observer
    -- can be seen to fail: a differential that passes
    -- for a writer that cannot be wrong proves nothing. Never set outside a test.
  , ledgerDisplay :: !LedgerDisplay
    -- ^ Whether each directive's ledger is also forced for display
    -- ('EvalDirectiveResult.shownLedger'). 'ShowLedger' by default. A
    -- surface that never prints the ledger (jl4-service, the WASM API) says
    -- 'LedgerNotShown' and spares itself the forcing, which can be as
    -- expensive as the recorded value is deep.
  , rorInStep :: !Bool
    -- ^ NORM-LOG-SPEC N17: with 'operandsInStep', run an @ROR@'s
    -- alternatives in step too, dropping one that is breached while another
    -- is live; on by default. 'False' runs every @ROR@ one alternative after
    -- the other, as before N17, while a @RAND@ still runs in step; it is
    -- there only so that tests can compare a @RAND@ in step with one run one
    -- operand after the other, where the @ROR@s around it would otherwise
    -- differ by N17's drop.
  , allowImportsUnderHeadings :: !Bool
    -- ^ 'False', the default: an @IMPORT@ below a @§@ heading is an error,
    -- @import/under-heading@ ('L4.TypeCheck.importsUnderHeadings'). 'True'
    -- leaves that error out of every module the rules check
    -- ('LSP.L4.Rules', where the diagnostics are made), so the module checks
    -- as it did before the error existed: the @IMPORT@ is still not read.
    -- jl4-service sets it when it restores a deployment stored by an earlier
    -- build, which it logs a warning for instead, and when it evaluates a
    -- deployment it has compiled; a new deploy is checked without it, and is
    -- refused.
  , directivesOnlyIn :: !(Maybe NormalizedUri)
    -- ^ 'Nothing', the default, evaluates the directives of every module of an
    -- import closure. @Just uri@ evaluates those of the module at @uri@ alone:
    -- every other module is evaluated for its declarations, and its @#EVAL@,
    -- @#ASSERT@, @#TRACE@ and the other directives are left out, so that
    -- nothing a library does when it is loaded (a @FETCH@, say) is done. A
    -- caller that wants an answer about its entry module and none about what
    -- an import prints sets it (@l4 batch --validate-only@). Read, as
    -- 'traceOnlyIn' is, where a module is evaluated, 'LSP.L4.Rules'
    -- ('GetLazyEvaluationDependenciesFile'), and nowhere else.
  , readWholeAnswer :: !Bool
    -- ^ 'False', the default: an answer is read as far as it is shown, a list
    -- to 'displayListCells' elements. 'True' is for a caller that hands the
    -- answer on to a program (@l4 batch@, @l4 list-exports@, jl4-service): a
    -- list is read to 'maximumListCells' elements, and 'failedIfCut' makes an
    -- answer that went past the limit an error that names it
    -- (legalese/l4-ide#1485, smucclaw/l4-ide#1005).
  , maxObligations :: !Int
    -- ^ How many obligations of a contract may be in force at once:
    -- 'maximumObligations', unless @--max-obligations@ or @--max-memory@ says
    -- another.
  , maxFrames :: !Int
    -- ^ How deep calls may go: 'maximumFrameDepth', unless @--max-memory@ says
    -- another. @JL4_MAX_FRAME_DEPTH@ wins over both.
  , listCaps :: !ListCaps
    -- ^ How many missing branches a warning lists: 'TypeCheck.usualListCaps',
    -- unless @--max-memory@ says others. Read where a module is checked
    -- ('LSP.L4.Rules').
  }

-- | Whether a directive's ledger is forced to normal form for display.
-- Which surfaces skip it is assumed, not ruled: the ones that never print
-- a ledger row.
data LedgerDisplay = ShowLedger | LedgerNotShown
  deriving stock (Eq, Show, Generic)

-- | For a surface that never shows a ledger row (the REPL's --verbose log
-- aside, which lists each result): no row is forced for display, so a recorded value the program never needed costs
-- nothing there, as before card LED. The ledger itself is unchanged. Decided
-- by Claude 2026-12-02, pending Meng's review, by the rule the commit that
-- added 'LedgerDisplay' assumed (the surfaces that never print a ledger row
-- skip the pass), for surfaces that rule had not reached: the rest of
-- jl4-service, its ledger service, the REPL, and @l4 explore@ and @l4 lts@:
-- their explorer, which evaluates once per state, and the session that
-- evaluates their imports.
skipLedgerDisplay :: EvalConfig -> EvalConfig
skipLedgerDisplay cfg = cfg {ledgerDisplay = LedgerNotShown}

-- | A cap, in bytes, on what an evaluation may allocate.
-- Exceeding it raises 'AllocationLimitExceeded' out of the evaluation, and
-- sets 'exceeded' first: a build system catches the exception on its own
-- thread and reports it as a diagnostic, so the caller reads the flag to
-- learn that it was this limit.
data AllocationLimit = MkAllocationLimit
  { bytes :: !Int64
  , exceeded :: !(IORef Bool)
  }

resolveEvalConfig :: Maybe UTCTime -> TracePolicy -> IO EvalConfig
resolveEvalConfig mTime tracePolicy = resolveEvalConfigWithSafeMode mTime tracePolicy False

-- | The shared configuration, which every caller starts from: no counted
-- budget, and no time or memory limit on a directive. jl4-service, which
-- sets its own limits on each request, evaluates under it as it did before
-- the budgets existed.
resolveEvalConfigWithSafeMode :: Maybe UTCTime -> TracePolicy -> Bool -> IO EvalConfig
resolveEvalConfigWithSafeMode mTime tracePolicy safe =
  pure (EvalConfig mTime tracePolicy Nothing True safe Nothing True Nothing True False postprocessTrace Nothing Nothing Nothing Nothing Nothing Nothing Nothing False NoMutant ShowLedger True False Nothing False maximumObligations maximumFrameDepth TypeCheck.usualListCaps)

-- | The counted budgets at their defaults: what every @l4@ command that
-- evaluates, the REPL and the editor (jl4-lsp, and the browser's through
-- "L4.API") evaluate under. Ruling L2 of the Recursion Limits bench
-- (2026-11-20) puts the count on by default in @l4 run@, @l4 batch@ and the
-- editor, and Meng's ruling of 2026-11-21 in the other commands and the REPL; it
-- is set in their configuration rather than the shared one, so that
-- jl4-service is unchanged. A flag changes it ('applyEvalLimits'). A
-- directive that collects a trace has a lower work number of its own,
-- 'maximumTracedClosureApplications' (decided by Claude 2026-11-21, pending Meng's
-- review).
withCountedBudgets :: EvalConfig -> EvalConfig
withCountedBudgets cfg = cfg
  { maxOpenObligations = Just maximumOpenObligations
  , maxClosureApplications = Just maximumClosureApplications
  , maxTracedClosureApplications = Just (Just maximumTracedClosureApplications)
  }

-- | The limits a command or the REPL was given on its command line
-- (@--max-open@, @--max-steps@, @--eval-timeout@, @--max-eval-memory-mb@).
data EvalLimits = EvalLimits
  { limitOpen      :: Maybe (Maybe Int)
    -- ^ @--max-open@: 'Nothing' keeps the default, @Just Nothing@ is @none@
  , limitSteps     :: Maybe (Maybe Int)
    -- ^ @--max-steps@, read the same way
  , limitSeconds   :: Maybe Int
  , limitMegabytes :: Maybe Int
  }

-- | A work number of its own for a directive that collects a trace. A trace
-- holds about 10 KB a step (measured 2026-11-21: 10.6 GB at 1,000,000 steps),
-- so 'withCountedBudgets' gives such a directive a lower number than one
-- that collects none. 'Nothing' takes 'maxClosureApplications'.
withTracedWorkNumber :: Maybe (Maybe Int) -> EvalConfig -> EvalConfig
withTracedWorkNumber n cfg = cfg {maxTracedClosureApplications = n}

-- | The counted budgets at their defaults, then whatever the flags say.
-- @--max-steps@ sets the traced work number too, so that it is one number.
-- This sets no run stop: a command that runs once adds one ('withRunStop');
-- the REPL does not, so that a stop ends only the line that went over.
applyEvalLimits :: EvalLimits -> EvalConfig -> EvalConfig
applyEvalLimits lims cfg0 = cfg
  { maxOpenObligations     = fromMaybe cfg.maxOpenObligations lims.limitOpen
  , maxClosureApplications = fromMaybe cfg.maxClosureApplications lims.limitSteps
  , maxTracedClosureApplications = maybe cfg.maxTracedClosureApplications (const Nothing) lims.limitSteps
  , directiveSeconds       = lims.limitSeconds
  , directiveMegabytes     = lims.limitMegabytes
  }
  where
    cfg = withCountedBudgets cfg0

-- | One run: a time or memory stop in any module evaluated under the
-- configuration this returns, an import's directive included, stops every
-- directive after it, in that module and in the modules after it. For one
-- invocation of an @l4@ command; a configuration that lives longer
-- (an editor's, a service's) must not carry one, or one stop would refuse
-- everything evaluated after it.
withRunStop :: EvalConfig -> IO EvalConfig
withRunStop cfg = do
  ref <- newIORef Nothing
  pure cfg {runStop = Just ref}

-- | Resolve the eval time: use the fixed time if set, otherwise get the wall clock.
resolveEvalTime :: EvalConfig -> IO UTCTime
resolveEvalTime cfg = case cfg.evalTime of
  Just t  -> pure t
  Nothing -> getCurrentTime

-- | The time that the program is told it is, by @JL4_FIXED_NOW@ or @--fixed-now@.
-- A second 60 is the second after it, as in the text of a DATETIME.
parseFixedNow :: Text -> Maybe UTCTime
parseFixedNow = fmap momentAfterSecond60 . ISO8601.iso8601ParseM . Text.unpack

readFixedNowEnv :: IO (Maybe UTCTime)
readFixedNowEnv = do
  menv <- lookupEnv "JL4_FIXED_NOW"
  pure $ menv >>= parseFixedNow . Text.pack

-- | The previous temporal context is restored afterwards.
setTemporalContext :: TemporalContext -> Eval ()
setTemporalContext = putTemporalContext

-----------------------------------------------------------------------------
-- STATE-AS-LEDGER: test seams over the ledger ops defined in
-- 'L4.EvaluateLazy.Machine'. The real ledger logic lives in Machine.hs (so the
-- backward frame arms can reach it without an import cycle); these thin
-- wrappers keep the historical names the test suite imports.
-----------------------------------------------------------------------------

-- | Append an event to the acting party's own ledger (a @RECORD@). Kept for the
-- test seam and any caller that knows it wants the own ledger.
tellEvent :: LedgerEvent -> Eval ()
tellEvent = tellEventRouted RouteOwn

-- | Read the current ledger as seen by a @RECALL@ (the current party's own log).
-- Retained name for the test suite / public API.
currentLedger :: Eval Ledger
currentLedger = currentLedgerEval

-- | Read the whole per-party store (own ledgers + official record). Used by
-- 'nfDirective' to capture the full state and by the test suite.
currentStore :: Eval LedgerStore
currentStore = readEvalRef (.envLedger)

-- | Run an action with a freshly-empty ledger, restoring the caller's ledger
-- afterwards. This is what guarantees ledger isolation between top-level
-- directives: each #EVAL / #ASSERT / #TRACE evaluates against its own empty
-- event log, so assignments cannot leak from one directive into the next.
--
-- We follow the same save/swap/restore idiom as 'captureTrace' and
-- 'withEvalClauses': swap in a fresh IORef via 'local' for the duration of the
-- action. Because we hand the action a brand-new IORef, the caller's ledger is
-- left completely untouched, even on exceptions.
withFreshLedger :: Eval a -> Eval a
withFreshLedger m = do
  fresh      <- liftIO (newIORef emptyStore)
  freshParty <- liftIO (newIORef Nothing)
  freshNotes <- liftIO (newIORef mempty)
  freshPresumed <- liftIO (newIORef emptyPresumedLog)
  freshWritten <- liftIO (newIORef Map.empty)
  freshReadThunks <- liftIO (newIORef Map.empty)
  freshSiblings <- liftIO (newIORef emptySiblingState)
  freshStarts <- liftIO (newIORef IntMap.empty)
  freshMuted <- liftIO (newIORef 0)
  -- the run's notes ('tellNote') are per directive for the same reason the
  -- ledger is: a note belongs to the directive whose value it qualifies; so
  -- does a default it forced ('EvalState.presumed'), and so does what the
  -- sibling-read check has logged of the ledger's reads and writes
  local (\s -> s { envLedger = fresh, currentParty = freshParty, notes = freshNotes, presumed = freshPresumed, writtenThunks = freshWritten, readThunks = freshReadThunks, siblings = freshSiblings, siblingStarts = freshStarts, traceMuted = freshMuted }) m

-- | Apply runtime EVAL clauses for the duration of an action,
-- restoring the previous temporal context afterwards.
withEvalClauses :: [EvalClause] -> Eval a -> Eval a
withEvalClauses clauses action = do
  original <- getTemporalContext
  setTemporalContext (applyEvalClauses clauses original)
  result <- tryEval action
  setTemporalContext original
  either (liftIO . throwIO) pure result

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

-- | The module's directives, each evaluated by an action that the caller runs,
-- and can stop: with a time limit, say. One that is stopped leaves the next to
-- start as if it had not run. The caller runs each in a thread of its own,
-- since a value that a thread was stopped working out looks to that thread like
-- one that needs itself.
execEvalDirectivesThrough :: (Maybe SrcRange -> IO EvalDirectiveResult -> IO r) -> EvalConfig -> EntityInfo -> Environment -> Module Resolved -> IO [r]
execEvalDirectivesThrough through evalConfig entityInfo env m =
  snd <$> execEvalModuleWith apart evalConfig entityInfo env m
 where
  apart d@(MkEvalDirective range _ _ _ _ _) = do
    s <- ask
    liftIO do
      stack <- newIORef emptyStack
      temporalContext <- newIORef =<< readIORef s.temporalContext
      reofferedEvents <- newIORef mempty
      through range (runEval s { stack, temporalContext, reofferedEvents } (nfDirective evalConfig.ledgerDisplay d))

-- | LTS-VISUALISER §4.3 (P2b): run an action with the deontic step log ON,
-- and return the steps it logged, oldest-first.
--
-- Modelled on 'captureTrace', with one deliberate difference: a nested
-- capture gets a FRESH log and does not merge into the enclosing one. The
-- log carries per-site activation counters and an @EVERY@ cast register
-- beside the steps, and two captures sharing those would number the same
-- site twice. Nothing nests captures today; if something must, it should
-- capture once at the outermost directive.
captureDeonticSteps :: Eval a -> Eval (a, [DeonticStep])
captureDeonticSteps m = do
  normOn <- asks (.normLog)
  l <- liftIO (newDeonticLogWith True normOn)
  r <- local (\ s -> s { deonticLog = Just l }) m
  flushArmedFinal l
  steps <- liftIO (readIORef l.dlSteps)
  pure (r, toList steps)

runConfig :: Config -> Eval WHNF
runConfig = \ case
  DoneMachine whnf ->
    pure whnf
  config -> do
    -- UNKNOWN-EVALUATION-SPEC §4.5: every step counts once the counter has
    -- started, and none before
    tickUnknownSteps
    -- smucclaw/l4-ide#1075: and the opt-in time and allocation limits
    tickLimits
    -- and against the display budget while a ledger row is being forced
    -- for display (LED)
    tickDisplaySteps
    runConfigStep config

runConfigStep :: Config -> Eval WHNF
runConfigStep = \ case
  ForwardMachine env expr -> do
    traceEval (Enter expr)
    -- A REFUSE is looked at here, and not in 'forwardExpr': an @ROR@ run in
    -- step may hold the refusal (card S1, 'raiseOrHold'), and a call in
    -- 'forwardExpr' that can return, where the one it had cannot, makes
    -- every evaluation allocate 7 percent more (measured on a program with no
    -- compound at all: GHC's demand analysis reads a branch that cannot
    -- return as using everything).
    next <- case expr of
      Refuse _ (Lit _ (StringLit _ txt)) -> raiseOrHold (RefusalException (MkRefusal txt))
      _                                  -> forwardExpr env expr
    runConfig next
  MatchBranchesMachine generated scrutinee env branches -> do
    next <- matchBranches generated scrutinee env branches
    runConfig next
  MatchPatternMachine r env pat -> do
    next <- matchPattern r env pat
    runConfig next
  BackwardMachine whnf -> do
    traceFrameExit (Exit (Right whnf))
    next <- backward whnf
    runConfig next
  EvalRefMachine r -> do
    -- W8: a default being forced for the first time is an event of its own,
    -- and it comes before the force it belongs to, in the caller's trace
    traceDefaultForce r
    traceEval (SetRef r)
    next <- evalRef r
    runConfig next
  DoneMachine whnf ->
    pure whnf

-- | Evaluate an EVAL directive. For this, we evaluate to normal form,
-- not just WHNF.
nfDirective :: LedgerDisplay -> EvalDirective -> Eval EvalDirectiveResult
nfDirective disp d = fst <$> nfDirectiveWith disp False d

-- | 'nfDirective', optionally with the deontic step log captured for the
-- directive (P2b). The log is switched on around the evaluation only — the
-- normal-form pass runs inside it too, because forcing the residual can run
-- nothing regulative — and it is off again before the ledger is snapshotted.
-- With the flag off this IS 'nfDirective': the same code path, an empty list.
nfDirectiveWith :: LedgerDisplay -> Bool -> EvalDirective -> Eval (EvalDirectiveResult, [DeonticStep])
nfDirectiveWith disp withSteps (MkEvalDirective r traced assertKind expr env clk) = withFreshLedger $ local (\ st -> st {traceClock = clk}) $ do
  -- T6: open a fresh, directive-local context-read span. (Exceptional
  -- unwinding closes spans as it pops UpdateThunk frames — see
  -- 'unwindFrame' — but a successful directive legitimately leaves its own
  -- reads in the root accumulator; spans are directive-local, so clear it.)
  _ <- swapCtxReads noReads
  -- UNKNOWN-EVALUATION-SPEC §4.5 (C4): the step counter starts afresh, and
  -- stopped, for every directive.
  resetUnknownSteps
  -- smucclaw/l4-ide#1075: and so do the budgets
  resetBudget
  -- Snapshot the ambient temporal context and restore it unconditionally
  -- after the directive. 'unwindFrame' already restores saved contexts
  -- frame by frame during exceptional unwinding; this directive boundary is
  -- the belt-and-braces layer guaranteeing that no temporal override active
  -- during THIS directive can leak into subsequent directives, whatever the
  -- unwind path.
  ambientCtx <- getTemporalContext
  -- smucclaw/l4-ide#1075, ruling L2: after a time or memory stop nothing is
  -- evaluated, so nothing is traced either: a trace with no step in it is
  -- one the trace builder cannot read (review of 2026-11-21)
  stopped <- runStoppedAt
  ((v, mt), steps) <- case stopped of
    Just (b, at) -> pure ((Left (UserEvalException (NotEvaluated b at)), Nothing), [])
    Nothing -> captureSteps $
      if traced
        then second Just <$> withTracedWorkLimit do
          captureTrace $ tryEval $ do
            whnf <- runConfig . ForwardMachine env =<< inTimeOrder clk env expr
            answered *> nfAnswer whnf
        else fmap (, Nothing) $ tryEval $ do
          whnf <- runConfig . ForwardMachine env =<< inTimeOrder clk env expr
          answered *> nfAnswer whnf
  -- smucclaw/l4-ide#1075, ruling L2: going over the opt-in time or memory
  -- limit stops the run, so every directive after this one is refused
  case v of
    Left (UserEvalException (OverBudget b)) | stopsTheRun b -> noteRunStopped b r
    -- What this one held is garbage now, and is not to be counted as what the
    -- next one starts with, which may be of another evaluation: each point at
    -- which `l4 prove` checks a proof is one.
    Left (UserEvalException (OverBudget (MemoryLimit InUse _))) -> liftIO performMajorGC
    _ -> pure ()
  -- T6: restore the ambient temporal context unconditionally after the
  -- directive (belt-and-braces; independent of the ledger/trace snapshots below).
  putTemporalContext ambientCtx
  postprocessed <- case mt of
    Nothing      -> pure Nothing
    Just actions -> do
      postprocess <- asks (.tracePostprocessor)
      Just <$> liftIO (safePostprocessTrace postprocess actions)
  -- STATE-AS-LEDGER M2/M4: snapshot the per-directive ledger STORE (per-party
  -- own ledgers + the official record) BEFORE 'withFreshLedger' restores the
  -- caller's (empty) store and discards this one. This is the directive's whole
  -- event log — the RECORD 'Assign's per party plus the COMMIT/ATTEST 'Assign's
  -- in the official record. D5 (keep-on-breach) falls out for free: 'tellEvent'
  -- is an append and 'ValBreached' does not roll back, so any pre-breach
  -- 'Assign' is already in here.
  directiveLedger <- currentStore
  -- likewise the notes the run raised while producing this value (R-X6's
  -- early act, the empty window): read before the fresh ref is discarded
  directiveNotes <- map (\ (MkNote t) -> t) . toList <$> readEvalRef (.notes)
  -- and the defaults it forced (W8's event), for the same reason, each with its
  -- value as it stands: a default that was forced is evaluated by now, and
  -- 'peekNF' forces nothing, so reading it cannot change what the directive did
  loggedDefaults <- presumedEvents <$> readEvalRef (.presumed)
  valuedDefaults <- for loggedDefaults \ (p, rf) ->
    (p,) <$> (peekWHNF rf >>= traverse peekNF)
  let
    directivePresumed = [ p { valueText = defaultValueText <$> mnf } | (p, mnf) <- valuedDefaults ]
  reached <- reachedUnknowns
  let
    -- What a directive that could not be decided waits on
    -- (UNKNOWN-EVALUATION-SPEC §4.7.4, build step 3): a 'Stuck' names it,
    -- and running out of steps names every input that reached a §4.3 site.
    stuckOnExc = \ case
      UserEvalException (Stuck ns)    -> Just ns
      UserEvalException RanOutOfSteps -> nonEmpty reached
      _                               -> Nothing
    -- The root of the trace carries the outcome of the directive's expression.
    -- The trace records the reduction to weak head normal form, so an
    -- exception met only while the answer is read to normal form (a refusal
    -- inside a JUST, or at the end of a list) is not in it, and its root would
    -- show the answer's head as though it were the answer.
    finalTrace = rootCarriesOutcome v <$> postprocessed
    -- ... except the fallback for a trace that could not be built, whose only
    -- content is that it could not be: rewriting it leaves a node with no label
    -- and no reason, which reads as a trace of nothing.
    rootCarriesOutcome (Left exc) t@(Trace l steps' (Right _))
      | not (traceUnavailable t) = Trace l steps' (Left exc)
    rootCarriesOutcome _ t = t
    -- a trace cut off before it reached a default's step still shows the default,
    -- except the fallback for a trace that could not be built: it stays the
    -- fallback, which 'traceUnavailable' and @l4 trace@'s exit status read
    shownTrace = completeShown <$> finalTrace
    completeShown t = if traceUnavailable t then t else completeDefaults valuedDefaults t
    v' = case assertKind of
      NotAnAssert -> Reduction
        case v of
          -- A refusal is NOT an evaluation error: the model declined to
          -- answer, and every surface must be able to say so without calling
          -- the program broken.
          Left (RefusalException ref) -> ReducedRefused ref
          -- Not an error either: a result not yet known, the undetermined
          -- outcome of the default report.
          Left exc | Just ns <- stuckOnExc exc -> ReducedUndetermined ns
          Left exc                    -> ReducedErrored exc
          -- A result that is a bare assumed term is no value (row 52), and
          -- neither is one that holds any term but a bare input (decided by
          -- Claude overnight 2026-10-02, pending Meng's review; §8 step 3):
          -- each was Stuck before the lift, and is undetermined, naming what
          -- it waits on. One whose only terms are bare inputs below its root
          -- prints as the value it is, @LIST n, 6@ (C4, row 60).
          Right nfv | Just ns <- resultUnknowns nfv -> ReducedUndetermined ns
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
          -- suite could not tell a wrong answer from an error. One that
          -- could not be decided for want of an input is undetermined.
          Left exc | Just ns <- stuckOnExc exc -> Undetermined ns
          Left exc                    -> Errored exc
          Right (MkNF (ValBool True)) -> Holds
          -- A result that is an unknown did not raise, but it is no verdict
          -- either — neither TRUE nor FALSE: a bare assumed term, or a
          -- residual such as @x AND y@ (§4.12 rows 23, 24). Report it as the
          -- raising polarity does ('#ASSERT NOT b' forces b and is Stuck), so
          -- both polarities of an '#ASSERT' agree instead of one of them
          -- collapsing to "failed".
          Right nfv | Just ns <- resultUnknowns nfv -> Undetermined ns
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
          Left exc | Just ns <- stuckOnExc exc -> Undetermined ns
          Left exc -> Errored exc
          -- An unknown is no value, and the assertion cannot say what it
          -- would have refused or not: a bare assumed term, or a residual
          -- such as @x AND y@, makes the assertion one that could not be
          -- decided, naming what it waits on, as '#ASSERT' reports it
          -- (legalese/l4-ide#1609; this replaces the ruling of row 72,
          -- "failed", which said that the expression produced a value; it
          -- produced none. Decided by Claude 2026-12-30, pending Meng's
          -- review; @main@ does the same for a bare assumed term).
          Right nfv | Just ns <- resultUnknowns nfv -> Undetermined ns
          -- A value, or a residual that names no unknown, does not refuse:
          -- before build step 5, no residual holds a refusal.
          -- A value read only to the depth a directive reads may refuse
          -- below it, so it is no evidence that the expression does not
          -- refuse: the assertion is undecided (main, #762).
          Right nfv | Just cut <- cutOf nfv -> Errored case cut of
            CutDepth  -> UserEvalException ValueTooDeep
            CutList n -> UserEvalException (UserError (listCutUndecided n))
          Right _  -> FailsBecause "expected a refusal, but the expression produced a value"
    quoted t = "\"" <> t <> "\""
  let
    -- a dated trace whose events are out of date order is refused, whatever
    -- its run gave, unless the run already stopped on an error of its own
    -- (the same refusal, raised where an obligation looked at the event):
    -- the refusal that then replaces the result ('orderRefusal', below)
    refusalFor why = case v' of
      Reduction outcome | not (isErrored outcome) -> Just (UserEvalException (UserError why))
      _ -> Nothing
    isErrored = \ case
      ReducedErrored _ -> True
      _                -> False
  -- Time Units U4 (D5): a dated trace's result also carries a copy for the
  -- text printers, its residual's edges made absolute. Built after
  -- everything above has been read, so nothing it does reaches the result.
  (datedPart, startNote, refusedOrder) <- case clk of
    -- a number trace has no dates to show, but its residual says where its
    -- clock stands ('numberTraceClock'; legalese/l4-ide#1135)
    NumberClock -> do
      clockAt <- case v' of
        Reduction (Reduced nfv) -> numberTraceClock nfv >>= \ clocks -> pure case agreedClock clocks of
          Nothing        -> Nothing
          Just (Just c)  -> Just c
          -- no obligation's clock was read: a trace with no event stands at
          -- its start, which is what @l4 lts@ says of it too, and nothing
          -- else says a clock. Parts that stand at different clocks have no
          -- one line to say it in
          Just Nothing | all isNothing clocks -> startOfTraceWithoutEvents expr
                       | otherwise            -> Nothing
        _ -> pure Nothing
      pure ((\ c -> MkDatedDisplay Nothing (Just c) True) <$> clockAt, [], Nothing)
    DatedClock  -> do
      -- the unknown-step counter (C4) is put back once this block is done,
      -- as the notes are inside it: the ledger's display pass
      -- below reads that counter, and must find it as the run left it, not
      -- started or spent by this block (review of the merge with the shown
      -- ledger, 2026-12-03)
      unknownStepsRef <- asks (.unknownSteps)
      unknownSteps0 <- liftIO (readIORef unknownStepsRef)
      -- and so is the defaults log, once it has been read. A @TYPICALLY@
      -- default first forced below is named in a note of its own when what
      -- forced it shows the reader a date: an obligation of the residual
      -- with an edge made a date ('datedDisplayResidual'), or a date-order
      -- refusal that replaces the result (every default its walk of the
      -- stamps forced). What an obligation left in days, or an order check
      -- that finds the events in order, forced is taken back out of the log
      -- ('takeBackPresumed'), so a later read of the same default names it.
      -- None is added to the run's ('directivePresumed', read above), which
      -- lists what the run read (decided by Claude 2026-12-03, pending
      -- Meng's review). Two limits, both rare: a default the start reads
      -- is named when any date is shown, one that does not count from the
      -- start included (a BEFORE date), since every obligation reads its
      -- clock; and one an obligation left in days reached through a value
      -- a later, dated, obligation then reads already worked out (a WHERE
      -- that adds to it) is not named, silently.
      presumedRef   <- asks (.presumed)
      presumedAtRun <- liftIO (readIORef presumedRef)
      startAt <- datedStartSerial env expr
      presumedAtStart <- liftIO (readIORef presumedRef)
      -- a run a limit stopped is not checked: its own error is the result
      -- whatever the check found, and the check would spend more of what
      -- ran out
      outOfOrder <- case v of
        Left (UserEvalException (OverBudget _))     -> pure Nothing
        Left (UserEvalException (NotEvaluated _ _)) -> pure Nothing
        Left (UserEvalException RanOutOfSteps)      -> pure Nothing
        _ -> datedOrderRefusal env expr startAt
      let refusalShown = isJust (outOfOrder >>= refusalFor)
      unless refusalShown (takeBackPresumed presumedAtStart)
      (shown, clockAt, unread, datedAnEdge) <- case v' of
        Reduction (Reduced nfv) | isNothing outOfOrder -> datedDisplayResidual nfv
        _ -> pure (Nothing, Nothing, Nothing, False)
      presumedAtDisplay <- liftIO (readIORef presumedRef)
      liftIO (writeIORef unknownStepsRef unknownSteps0)
      liftIO (writeIORef presumedRef presumedAtRun)
      let -- the log only grows ('tellPresumed'), so a step's defaults are
          -- what follows the log as it stood before the step; what was taken
          -- back is no longer there
          forcedBetween before after = drop (length (presumedEvents before)) (presumedEvents after)
          shownDefaults =
               [ d | refusalShown || datedAnEdge, d <- forcedBetween presumedAtRun presumedAtStart ]
            <> forcedBetween presumedAtStart presumedAtDisplay
      forDates <- for shownDefaults \ (p, rf) ->
        (\ mnf -> p { valueText = defaultValueText <$> mnf }) <$> (peekWHNF rf >>= traverse peekNF)
      putTemporalContext ambientCtx
      let latest = case catMaybes [startAt, clockAt] of
            [] -> Nothing
            cs -> Just (maximum cs)
      pure (Just (MkDatedDisplay shown latest False), maybe [] (pure . unknownStartNote) unread <> map datedDefaultNote forDates, outOfOrder)
  let
    orderRefusal = refusedOrder >>= refusalFor
    v'' = maybe v' (Reduction . ReducedErrored) orderRefusal
    -- and a traced directive's root says so, in place of whatever the run's
    -- root said, a refusal or a result not yet known included, as the result
    -- does (decided by Claude 2026-12-03, pending Meng's review), with the
    -- defaults the run took completed onto it, as on any other trace
    -- ('shownTrace'). The REPL's :trace and :traceascii trace every
    -- directive of a loaded file, a #TRACE among them.
    finalTrace' = case orderRefusal of
      Just exc -> completeShown . rootSays exc <$> postprocessed
      Nothing  -> shownTrace
    rootSays exc = \ case
      t@(Trace l steps' _) | not (traceUnavailable t) -> Trace l steps' (Left exc)
      t -> t
  -- The ledger as the reader will see it: every stored value forced to
  -- normal form, for display only. A RECORD stores its value at WHNF, so a
  -- constructor's fields and a list's cells are still heap references at the
  -- write, and a reference prints as @&n\@file@. This pass runs LAST, after
  -- the verdict, the trace, the deontic steps, the notes, the presumed log
  -- and the reached inputs have all been taken: forcing can raise, refuse,
  -- take a default, start the unknown-step counter, or even append a row
  -- (a RECORD nested in a recorded value), and none of that may reach the
  -- directive's result. The appended row would land in the live store, not
  -- in the snapshot traversed here, and the store is discarded on exit.
  --
  -- Each row is forced under the temporal context its write was made in
  -- ('Provenance.writeCtx'), not the directive's root context: a part of the
  -- value that reads the context (a @RECALL@ of a dated cell, a @TODAY@)
  -- was written to mean what it means there. Forced at the root, a row
  -- written under @EVAL UNDER VALID TIME d@ showed a @RECALL@ as of today
  -- while the same @#EVAL@ returned the value as of @d@ — a quiet wrong
  -- answer, measured on @ok/ledger/record-temporal-context.l4@.
  shownLedger <- case disp of
    LedgerNotShown -> pure Nothing
    ShowLedger     -> Just <$> showStore directiveLedger
  pure (MkEvalDirectiveResult r v'' finalTrace' directiveLedger (directiveNotes <> startNote) directivePresumed shownLedger datedPart, steps)
  where
    -- no step is the run's own from here on ('dsOwn')
    answered = asks (.deonticLog) >>= traverse_ \ l -> liftIO (writeIORef l.dlAnswered True)
    showStore :: LedgerStore -> Eval (LedgerStore' ShownValue)
    showStore store =
      MkLedgerStore
        <$> traverse (traverse showEvent) store.ownLedgers
        <*> traverse showEvent store.officialLedger
        <*> traverse showEvent store.normLedger
        <*> pure store.nextSerial
        <*> pure store.reachedBy
        <*> pure store.dropped
        <*> pure store.hidden

    -- Per row, so that one field that cannot be evaluated hides its own
    -- row's value and nothing else. The catch is at the directive boundary,
    -- after the verdict is fixed: nothing resumes evaluation with a value in
    -- a refusal's place (see 'refuseWith'). The context the row was written
    -- under is in force for the row and restored after it whether the force
    -- returned or raised; 'tryEval' turns the raise into a value here, so
    -- the restore is unconditional.
    --
    -- Each row has its own step budget, 'maximumDisplaySteps' (LED, ruled
    -- 2026-10-24: showing the ledger must not change whether a run ends).
    -- A recorded value the program never forced may not terminate, and the
    -- directive's own verdict is already in hand; a row whose value takes
    -- more steps than the budget prints the budget wording in its value
    -- column and the run goes on to the next row. The budget is a separate
    -- counter from the directive's unknown-step counter (C4), but not one
    -- that replaces it: once that counter has started, in the directive or
    -- while the ledger is shown (it restarts for each directive, not for each
    -- row, and a dated trace's display copy, worked out just before this
    -- pass, puts it back as it found it), every step of this pass ticks it as
    -- well. It never counts down past zero, so once it has run out, in the
    -- directive or in a row, every later row that takes a step shows that in
    -- its value column instead.
    --
    -- The row is forced outside ruling L2's counted budgets
    -- ('tryOutsideCountedBudgets'; decided by Claude 2026-12-02, pending Meng's
    -- review): its work is not counted against the directive's open or work
    -- number and cannot raise their stops; the display budget bounds a row in
    -- their place. The opt-in time and memory limits stay on, measured from
    -- the directive's start; going over one here shows in the row, in words
    -- of its own ('prettyShownValue', which says which rows), and does not
    -- stop the run.
    showEvent :: LedgerEvent -> Eval (LedgerEvent' ShownValue)
    showEvent (Assign path v prov) = do
      ambient <- getTemporalContext
      putTemporalContext prov.writeCtx
      startDisplayBudget
      shown <- either Unshown Shown <$> tryOutsideCountedBudgets (nf v)
      stopDisplayBudget
      putTemporalContext ambient
      pure (Assign path shown prov)
    -- A norm log fate holds no recorded value: nothing to force.
    showEvent (Fate e) = pure (Fate e)

    captureSteps :: Eval a -> Eval (a, [DeonticStep])
    captureSteps m
      | withSteps = captureDeonticSteps m
      | otherwise = asks (.normLog) >>= \ case
          False -> (, []) <$> m
          -- the norm log writer alone: a log that keeps no steps and writes
          -- fates (NORM-LOG-SPEC N6)
          True  -> do
            l <- liftIO (newDeonticLogWith False True)
            v <- local (\ st -> st {deonticLog = Just l}) m
            flushArmedFinal l
            pure (v, [])

-- | What a directive's result waits on, if it is not a value
-- (UNKNOWN-EVALUATION-SPEC §4.7.4, build step 3): a result that is itself an
-- unknown input, or that holds any term but a bare input anywhere inside it.
-- Then every unknown in it is named, bare inputs included, in the order they
-- occur. A result whose only unknowns are bare inputs below its root, such as
-- @LIST n, 6@, is a value (C4, row 60).
resultUnknowns :: NF -> Maybe (NonEmpty Term)
resultUnknowns = \ case
  MkNF (ValAssumed r ty) -> Just (TInput r ty :| [])
  nfv
    | holdsTerm nfv -> nonEmpty (nubTerms (unknownsIn nfv))
    | otherwise     -> Nothing
  where
    holdsTerm = \ case
      MkNF (ValTerm _) -> True
      MkNF v           -> any holdsTerm (toList v)
      Omitted          -> False
    unknownsIn = \ case
      MkNF (ValTerm t)       -> termNames t
      MkNF (ValAssumed r ty) -> [TInput r ty]
      MkNF v                 -> concatMap unknownsIn (toList v)
      Omitted                -> []
    nubTerms = foldr (\ x acc -> x : filter (/= x) acc) []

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
    mainPreTrace = hangUnplacedDefaults actions tracedHeap (either err id mainTrace)
    finalTrace = simplifyEvalTrace (buildEvalTrace labels tracedHeap Nothing mainPreTrace)
  in
    finalTrace

data EvalDirectiveResult =
  MkEvalDirectiveResult
    { range  :: Maybe SrcRange -- ^ of the (L)EVAL / DEONTIC directive
    , result :: EvalDirectiveValue
    , trace  :: Maybe EvalTrace
    , ledger :: !LedgerStore
      -- ^ STATE-AS-LEDGER M2/M4: the event store this directive produced (each
      -- party's own RECORD 'Assign's plus the official COMMIT/ATTEST 'Assign's),
      -- captured before 'withFreshLedger' discarded the per-directive store.
      -- Newest-last within each ledger. Empty for a directive that wrote nothing
      -- (pure reads / ordinary expressions) — rendered as nothing in that case
      -- so reads do not clutter the output. The values are the machine's own
      -- 'WHNF's, whose fields are heap references: inspect them, but print
      -- 'shownLedger'.
    , notes :: ![Text]
      -- ^ what the run REPORTED without failing while producing the value
      -- ('L4.EvaluateLazy.Machine.tellNote'; EVERY-EACH-QUANTIFIER-SPEC
      -- §5.1.2, 2026-09-16): an act before its window opened (R-X6, a
      -- nullity the run must not swallow), an explicitly anchored window a
      -- run found empty. In the order raised. Empty for almost every
      -- directive, and rendered as nothing then, so no older output moves.
    , presumed :: ![Presumed]
      -- ^ The @TYPICALLY@ defaults the run actually forced while producing
      -- the value, in the order forced: W8's \"took its default\" event
      -- (TYPICALLY-ONE-BEHAVIOUR-SPEC.md §4 W8, §5 T6). The trace shows the
      -- same events ('TraceDefault'); a plain directive says them in its
      -- @NOTE:@ lines ('defaultNotes'), each with its value ('Presumed.valueText',
      -- read when the directive ended), and @l4 batch@ and @jl4-service@ turn
      -- the list into their @presumed@ list.
    , shownLedger :: !(Maybe (LedgerStore' ShownValue))
      -- ^ 'ledger' as the reader sees it: the same rows, each value forced to
      -- normal form (or the reason it could not be) while the directive's
      -- heap was still alive, under the temporal context of its own write.
      -- This is what every printer renders; a 'WHNF' prints its fields as
      -- @&n\@file@ references, which is what the reader used to see for any
      -- RECORD of a record or a list. 'Nothing' when the run was told not to
      -- force it ('EvalConfig.ledgerDisplay'), on a surface that prints no
      -- ledger; the printers here then print none.
    , dated :: !(Maybe DatedDisplay)
      -- ^ 'Just' for a dated @#TRACE@ (one whose start is a DATE, Time Units
      -- card U4, accepted by Meng 2026-12-02): the text printers then print
      -- every instant of the result as a date ('L4.Instant.renderInstant').
      -- 'Just' as well, with 'displayNumberTrace' set and nothing to print as
      -- a date, for a number trace's residual whose clock the printers say
      -- beside it (legalese/l4-ide#1135): ask 'isDatedResult' whether a
      -- result is a dated trace's, and not whether this is a 'Just'.
      -- 'Nothing' for every other directive, whose output is as it was: a
      -- result that is not a residual of a number trace. An @#EVAL@ of an
      -- @EVALTRACE@ written out is a number trace's residual too, and says its
      -- clock the same way.
      -- 'result' is the machine's value either way, so @l4 lts@ and every
      -- JSON encoder read the same numbers as before.
    }
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | The events of a @#TRACE@ that starts at a number, in the order of what
-- their times are, when a time is written as anything but a literal number: a
-- name, a sum. The machine runs a trace's events in time order, and orders the
-- times that are literals before anything has run
-- ('L4.EvaluateLazy.Machine.contractToEvalDirective'); it leaves a trace with
-- one of the others as it is written, and this puts every event of it, the
-- literal ones too, where its time says, so that a name stands where the number
-- it is would stand, and events at one time keep the order they are written in
-- (decided by Claude 2026-12-24, pending Meng's review; legalese/l4-ide#1325).
-- A @WAITUNTIL@ stays where it is written. Only the run of an authored
-- @#TRACE@ is put in order: an @EVALTRACE@ that is written out, with its own
-- events, runs them as they are written. A dated trace is not put in order
-- either: its events run as written, and one dated before the one above it is
-- refused.
--
-- Each time is worked out before any event runs, so the run may never reach the
-- event it belongs to, and it is therefore worked out on its own terms
-- ('workOutTime'): outside the directive's counted budgets, under a bound of its
-- own, with no effect performed and no trace, note or default left behind. A
-- time that fails, or goes over its own bound, or performs an effect, is not
-- worked out: its event keeps its place in the order written, as a @WAITUNTIL@
-- does, and the machine works the time out itself if it reaches the event, under
-- the directive's own budgets. A time that is worked out is handed to the
-- machine as the number it came to, so the machine does not work it out again;
-- one whose working out raised a note or took a default is left as written
-- (after the note is put back), so that the run raises it only if it reaches the
-- event. Going over the opt-in time or memory limit while a time is worked out
-- stops the run, as it would have if the machine had reached the event.
inTimeOrder :: TraceClock -> Environment -> Expr Resolved -> Eval (Expr Resolved)
inTimeOrder clk env = \ case
  App ann f [contract, start, List listAnn events]
    | clk == NumberClock
    , getUnique f == TypeCheck.evalContractUnique
    , isNothing (rangeOf ann), isNothing (rangeOf listAnn)
    , any namedEvent events -> do
        placed <- for events placeOf
        pure (App ann f [contract, start, List listAnn (eventsInRunOrder placed)])
  other -> pure other
  where
    -- the event as the machine is to meet it, with the time it is placed by
    -- ('eventTimeExpr' says which events are placed)
    placeOf e = case eventTimeExpr e of
      Nothing -> pure (Nothing, e)
      Just at -> case literalTime at of
        Just r -> pure (Just r, e)
        Nothing -> workOutTime env at >>= pure . \ case
          Nothing         -> (Nothing, e)
          Just (r, True)  -> (Just r, withEventTime e (Lit emptyAnno (NumericLit emptyAnno r)))
          Just (r, False) -> (Just r, e)

-- | The times that 'inTimeOrder' would place events by, worked out from outside
-- a run: what @l4 explore@ and @l4 lts@ put the events of a trace in order by,
-- so that they take them in the order the run does (legalese/l4-ide#1348), and
-- what @l4 lts@ and the note under @l4 run@'s result read an event's time as
-- for the clock, wherever it is written as a name or a computation
-- (legalese/l4-ide#1349). Each time is worked out as the run works it out
-- ('workOutTime'), in the module's own environment and on the configuration the
-- caller runs under, so a time the run cannot place before its events (it
-- fails, goes over its own bound, needs an effect or a ledger) is not placed
-- here either. The module is the one the times are written in, taken to carry
-- exactly one directive, which is never asked for an answer: it is the place the
-- times are worked out in. The opt-in time and memory limits of the
-- configuration apply to the working out, as they do to the run's: the limit
-- clock is started before the first time, and going over one stops the run, as
-- it does when the run works the time out ('settleTime'). 'Nothing' for a time
-- that is not placed, or that could not be tried.
placeTimesIn :: EvalConfig -> EntityInfo -> Environment -> Module Resolved -> [Expr Resolved] -> IO [Maybe Rational]
placeTimesIn cfg entityInfo env m times = do
  (_, rs) <- execEvalModuleWith (\ (MkEvalDirective _ _ _ _ denv _) -> resetBudget *> for times (place denv)) cfg entityInfo env m
  pure case rs of
    placed : _ | length placed == length times -> placed
    _ -> map (const Nothing) times
  where
    place denv at = runStoppedAt >>= \ case
      Just _ -> pure Nothing
      Nothing -> tryEval (workOutTime denv at) >>= settleTime at >>= pure . \ case
        Just (Just (r, _)) -> Just r
        _                  -> Nothing

-- | What a time worked out from outside a run came to ('placeTimesIn'): the
-- value, or 'Nothing' for a time that is not worked out (it failed, went over
-- the bound 'maximumTimeSteps' puts on it, or needed what is not allowed).
-- Going over the opt-in time or memory limit is more than that: it stops the
-- run, as it does when the machine meets a directive that goes over it
-- ('noteRunStopped'), so that the command says which limit it was and every
-- time after it is left unworked. 'placeTimesIn' used to read such a time as
-- one that was not placed and leave the stop to the next evaluation that went
-- over the limit (legalese/l4-ide#1349; decided by Claude 2026-12-25, pending
-- Meng's review).
settleTime :: Expr Resolved -> Either EvalException a -> Eval (Maybe a)
settleTime at = \ case
  Right v -> pure (Just v)
  Left (UserEvalException (OverBudget b)) | stopsTheRun b -> Nothing <$ noteRunStopped b (rangeOf at)
  Left _ -> pure Nothing

-- | A time that is not a literal, worked out before its event is reached
-- ('inTimeOrder'): what it comes to, and whether the machine is handed that
-- number in its place. 'Nothing' for a time that does not come to a number.
--
-- It is worked out the way the ledger display forces a row
-- ('L4.EvaluateLazy.nfDirectiveWith'), because it is work the directive's verdict
-- does not depend on: outside the counted budgets ('tryOutsideCountedBudgets'),
-- so it neither spends the directive's open and work numbers nor raises their
-- stops, and under a step budget of its own ('maximumTimeSteps'), which a time
-- that does not end goes over. No effect is performed in it
-- ('whileWorkingOutEarly'), and the trace, the notes and the defaults it took
-- are left as they were: a default is marked a default again
-- ('takeBackPresumed'), so that the machine's own working out of the time
-- reports it. The opt-in time and memory limits stay on, and going over one is
-- raised again here, so that it stops the run ('stopsTheRun').
workOutTime :: Environment -> Expr Resolved -> Eval (Maybe (Rational, Bool))
workOutTime env at = do
  notesRef <- asks (.notes)
  notes0 <- liftIO (readIORef notesRef)
  presumed0 <- readEvalRef (.presumed)
  mutedRef <- asks (.traceMuted)
  muted0 <- liftIO (readIORef mutedRef)
  liftIO (writeIORef mutedRef (muted0 + 1))
  startDisplayBudgetOf maximumTimeSteps
  r <- tryOutsideCountedBudgets (whileWorkingOutEarly (runConfig (ForwardMachine env at)))
  stopDisplayBudget
  liftIO (writeIORef mutedRef muted0)
  notes1 <- liftIO (readIORef notesRef)
  presumed1 <- readEvalRef (.presumed)
  let raised = length notes1 /= length notes0 || length (presumedEvents presumed1) /= length (presumedEvents presumed0)
      putBack = liftIO (writeIORef notesRef notes0) *> takeBackPresumed presumed0
  case r of
    Left e@(UserEvalException (OverBudget b)) | stopsTheRun b -> liftIO (throwIO e)
    Right (ValNumber n) -> do
      when raised putBack
      pure (Just (n, not raised))
    _ -> do
      when raised putBack
      pure Nothing

-- | A dated trace's start, as the day serial the machine ran it on: the
-- directive's expression is the run of the contract ('contractToEvalDirective'),
-- whose start is already lowered with DATE_SERIAL. Evaluated afresh, after
-- the directive's own run, with the notes it raises put back as they were
-- (a @TYPICALLY@ default it forces is the caller's to name, 'nfDirectiveWith').
-- 'Nothing' when it cannot be worked out (a section
-- GIVEN has no value when a trace runs), or for any other expression.
datedStartSerial :: Environment -> Expr Resolved -> Eval (Maybe Rational)
datedStartSerial env = \ case
  App _ f [_, start, _] | getUnique f == TypeCheck.evalContractUnique -> do
    notesRef <- asks (.notes)
    notes0   <- liftIO (readIORef notesRef)
    r <- tryEval (runConfig (ForwardMachine env start))
    liftIO (writeIORef notesRef notes0)
    pure case r of
      Right w -> either (const Nothing) Just (anchorInstant w)
      Left _  -> Nothing
  _ -> pure Nothing

-- | A dated trace's event list checked as a whole, after the run: each
-- stamp must be no earlier than the start and than the stamp written before
-- it ('outOfDateOrder' when one is). The machine refuses such an event where
-- an obligation looks at it; this catches one that no obligation looks at,
-- written after the contract has ended (review of U4, 2026-12-03). The list
-- is the run's own, already lowered to day serials, evaluated afresh with
-- the notes it raises put back (a default it forces is the caller's to
-- name). A stamp that cannot be worked
-- out ends the check there, without a refusal, as does a start that cannot
-- be ('Nothing'); 'Nothing' for any other expression.
datedOrderRefusal :: Environment -> Expr Resolved -> Maybe Rational -> Eval (Maybe Text)
datedOrderRefusal env e startAt = case (e, startAt) of
  (App _ f [_, _, evs], Just start) | getUnique f == TypeCheck.evalContractUnique -> do
    notesRef <- asks (.notes)
    notes0   <- liftIO (readIORef notesRef)
    r <- tryEval (runConfig (ForwardMachine env evs)) >>= \ case
      Right w -> walk start w
      Left _  -> pure Nothing
    liftIO (writeIORef notesRef notes0)
    pure r
  _ -> pure Nothing
  where
    walk :: Rational -> WHNF -> Eval (Maybe Text)
    walk clockAt = \ case
      ValCons hd tl -> stampOf hd >>= \ case
        Nothing -> pure Nothing
        Just stamp
          | Just why <- outOfDateOrderRefusal stamp clockAt -> pure (Just why)
          | otherwise -> forceRef tl >>= maybe (pure Nothing) (walk stamp)
      _ -> pure Nothing
    stampOf :: Reference -> Eval (Maybe Rational)
    stampOf ref = forceRef ref >>= \ case
      Just (ValEvent _ _ t) -> forceRef t >>= pure . \ case
        Just w -> either (const Nothing) Just (anchorInstant w)
        Nothing -> Nothing
      _ -> pure Nothing
    forceRef :: Reference -> Eval (Maybe WHNF)
    forceRef ref = either (const Nothing) Just <$> tryEval (runConfig (EvalRefMachine ref))

-- | A @TYPICALLY@ default that only working out a dated trace's dates read,
-- for a step that shows the reader a date ('nfDirectiveWith'): the line a
-- default the run took has ('defaultNoteText'), and what it was read for.
datedDefaultNote :: Presumed -> Text
datedDefaultNote p = defaultNoteText p <> ", to work out a date shown above"

-- | The note a dated trace's result carries when an obligation's clock could
-- not be read ('datedDisplayResidual'), so that a residual printed in days
-- from an unknown start says why it shows no dates (Time Units U4; decided
-- by Claude 2026-12-03, pending Meng's review).
unknownStartNote :: Text -> Text
unknownStartNote why =
  "This #TRACE starts at a date that could not be worked out here, so a"
  <> " deadline in its result that counts from that start is printed as the"
  <> " days it counts, not as a date: " <> why

-- | What printing a dated trace's result needs beyond the value itself.
data DatedDisplay = MkDatedDisplay
  { displayResidual :: Maybe NF
    -- ^ a copy of the residual for display only, its deadlines and openings
    -- made absolute dates ('datedDisplayResidual'); 'Nothing' when the result
    -- is not a residual, or no copy could be built, and the residual then
    -- prints as the machine left it
  , displayClock :: Maybe Rational
    -- ^ the latest of the trace's start ('datedStartSerial') and the clocks
    -- the residual's obligations stand at, as the machine bound them
    -- ('L4.EvaluateLazy.Machine.lifecycleClockUnique'): the stamp of the last
    -- event an obligation looked at. @l4 lts@ reads the start from here,
    -- which is not a literal on a dated trace, whatever the result's shape (a
    -- FULFILLED has no obligation to read it from; review of U4, 2026-12-03).
    -- 'Nothing' only when neither could be worked out: the start reads what
    -- a run does not supply, and no event dated an obligation
  , displayNumberTrace :: Bool
    -- ^ 'True' for a NUMBER trace's residual (legalese/l4-ide#1135): there is
    -- no display copy, and 'displayClock' is the clock the residual stands
    -- at, for the line 'datedOr' prints beside it. A reader that takes a
    -- 'Just' here to mean a dated trace must test this first
    -- ('L4.Lts.WhatIf.positionFrom' does)
  }
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | A ledger row's value as the reader sees it: the stored value in normal
-- form, or the exception that forcing it for display raised. The row's
-- write happened either way — the value is the machine's, this is only how
-- far the printer could follow it — and the directive's own verdict was
-- settled before the attempt ('nfDirectiveWith').
data ShownValue =
    Shown NF
  | Unshown EvalException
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
-- Four outcomes, not two, and the fourth is the point of @REFUSE@: a refused
-- assertion is neither satisfied, nor failed, nor an evaluation error. Every
-- consumer must render all four distinctly — collapsing 'Refused' into 'Fails'
-- launders a declined answer into a determinate FALSE, and collapsing it into
-- 'Errored' reports a designed outcome as a defect.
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
  | Undetermined !(NonEmpty Term)
    -- ^ The expression could not be decided for want of these inputs
    -- (UNKNOWN-EVALUATION-SPEC §4.7.4); rendered as a 'Stuck' always was.
  deriving stock (Generic, Show)
  deriving anyclass NFData

-- | What an @#EVAL@ came to. The refusal arm exists for the same reason as
-- 'AssertionOutcome'\'s: a refusal reaching a surface as an ordinary
-- 'EvalException' is rendered as a crash, which is the wrong answer.
data ReductionOutcome
  = Reduced !NF
  | ReducedRefused !Refusal
  | ReducedErrored !EvalException
  | ReducedUndetermined !(NonEmpty Term)
    -- ^ The result is not known: it waits on these inputs, each once, in the
    -- order evaluation reached them (UNKNOWN-EVALUATION-SPEC §4.7.4, the
    -- default report). Rendered exactly as a 'Stuck' always was, since that
    -- is what the default report shows; not an error.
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
  -- an undetermined outcome is what a Stuck used to be, and reads as one
  Assertion (Undetermined _)   -> "eval/stuck"
  Reduction (ReducedUndetermined _) -> "eval/stuck"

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
prettyAssertionOutcome (Undetermined ns) =
  Text.unlines ("assertion could not be evaluated:" : prettyUndetermined ns)

-- | What an undetermined result says: the default report, which is the
-- 'Stuck' message it always was, naming every input it waits on
-- (UNKNOWN-EVALUATION-SPEC §4.7.4).
prettyUndetermined :: NonEmpty Term -> [Text]
prettyUndetermined ns = prettyEvalException (UserEvalException (Stuck ns))

-- | The outcomes of an @#EVAL@, as the user sees them.
prettyReductionOutcome :: ReductionOutcome -> Text
prettyReductionOutcome (Reduced v)          = prettyLayout v
prettyReductionOutcome (ReducedRefused r)   = Text.unlines (prettyRefusal r)
prettyReductionOutcome (ReducedErrored exc) = Text.unlines (prettyEvalException exc)
prettyReductionOutcome (ReducedUndetermined ns) =
  Text.unlines (prettyUndetermined ns)

-- | STATE-AS-LEDGER M2/M4: render the per-party store a directive produced, as
-- labelled sections. Returns the empty 'Text' when the directive wrote nothing,
-- so that pure reads / ordinary expressions are not cluttered.
--
-- Each non-empty own ledger renders as a @Ledger (<party>):@ block (the
-- anonymous own ledger, from a top-level @RECORD@, renders as a bare @Ledger:@
-- block), and a non-empty official record renders as an @Official record:@
-- block. One row per 'Assign', oldest-first (each ledger is newest-last as a
-- 'DList', and 'toList' yields oldest-first — the order the writes happened):
--
-- > Ledger (Alice):
-- >   RECORD `freezing point of water` IS 273.15   [party=Alice, source=RECORD, at=...]
-- > Official record:
-- >   COMMIT `fp` IS 273.15   [party=Court, source=COMMIT, at=...]
prettyLedger :: LedgerStore' ShownValue -> Text
prettyLedger store =
  Text.concat (ownBlocks <> [officialBlock, normBlock])
  where
    ownBlocks =
      [ renderBlock (ownHeader party) led
      | (party, led) <- Map.toList store.ownLedgers
      , not (null (DList.toList led))
      ]
    officialBlock = renderBlock "Official record" store.officialLedger
    -- NORM-LOG-SPEC N5: the machine's own record, printed only when the
    -- writer wrote something, so nothing changes while it is off
    normBlock = renderBlock "Norm log" store.normLedger

    -- The anonymous own ledger (top-level RECORD, empty party key) has no party
    -- name, so it renders as a bare "Ledger:" header.
    ownHeader party
      | Text.null party = "Ledger"
      | otherwise       = "Ledger (" <> party <> ")"

    renderBlock header led =
      case DList.toList led of
        []     -> Text.empty
        events -> "\n" <> header <> ":\n" <> Text.intercalate "\n" (map line events)

    -- NORM-LOG-SPEC N18: every entry is listed, and one a plain RECALL skips
    -- says so
    line e = case e of
      Assign _ _ prov | skipped store prov -> prettyLedgerEvent e <> droppedMark
      _                                    -> prettyLedgerEvent e

prettyLedgerEvent :: LedgerEvent' ShownValue -> Text
prettyLedgerEvent (Fate e) = prettyNormEntry e
prettyLedgerEvent (Assign path val prov) =
  "  " <> verb <> " " <> renderPath path <> " IS " <> prettyShownValue val
    <> "   " <> renderProvenance prov
  where
    -- The provenance source distinguishes RECORD (own ledger) from
    -- COMMIT/ATTEST (official record: an ATTEST is stored with source
    -- COMMIT) and from ADVISE (a recipient-qualified RECORD, in the
    -- recipient's ledger); echo it as the surface verb. Such a write printed
    -- as RECORD until NORM-LOG-SPEC N5 (#868), which showed the actor
    -- asserting a fact in its own ledger when it had written into someone
    -- else's; #868 printed it as NOTIFY, and Meng's ruling of 2026-12-15
    -- (NORM-LOG-SPEC N5) renamed that label ADVISE, so that NOTIFY stays free
    -- to name a notifying action.
    verb = case prov.source of
      "COMMIT" -> "COMMIT"
      "ADVISE" -> "ADVISE"
      _        -> "RECORD"

-- | The value column of a ledger row. A value that could not be forced for
-- display says so in the angle-bracket form the printer uses for anything
-- that is not a printable value (@<function>@, @<environment>@), with the
-- reason on the same line so the row stays one line. A refusal is named as
-- one, as every other surface names it: it is not an error.
prettyShownValue :: ShownValue -> Text
prettyShownValue = \ case
  Shown v                        -> prettyLayout v
  Unshown (RefusalException ref) -> "<refused: " <> ref.message <> ">"
  -- The row's own budget ran out (LED): say so in the row's own words, so
  -- a reader can tell a value that could not be shown from one that could
  -- not be computed.
  Unshown (UserEvalException DisplayBudgetExhausted) ->
    "<could not be evaluated: showing this value took more than "
      <> Text.pack (show maximumDisplaySteps) <> " steps>"
  -- A time or memory limit stops the run only from the directive's own
  -- result. Both are measured from the start of the directive, the display
  -- pass included ('resetBudget' runs once per directive), and read every
  -- 'limitCheckInterval' steps. So once one has run out, in the directive,
  -- in an earlier row or in this one, the first row to reach a reading after
  -- that fails, and so does every later row of the same ledger that runs long
  -- enough to reach one, while a shorter row still shows. The next directive
  -- starts both afresh. The row says only that the limit had run out by the
  -- time its value was shown: whether the run stopped is for the directive's
  -- own result to say, and a limit that runs out while the ledger is shown
  -- does not stop it (decided by Claude 2026-12-02, pending Meng's review).
  Unshown (UserEvalException (OverBudget b@(TimeLimit _))) ->
    "<could not be evaluated: the time limit, " <> limitText b <> ", had run out by the time this value was shown>"
  Unshown (UserEvalException (OverBudget b@(MemoryLimit _ _))) ->
    "<could not be evaluated: the memory limit, " <> limitText b <> ", had run out by the time this value was shown>"
  Unshown exc                    ->
    "<could not be evaluated: " <> Text.unwords (map Text.strip (prettyEvalException exc)) <> ">"

-- | Render a cell 'Path' back to its backtick surface form, e.g.
-- @`freezing point of water`@. M1/M1.5 cells are single-segment; nested
-- segments (a later milestone) join with @'s@ to mirror the genitive read.
renderPath :: Path -> Text
renderPath segs = Text.intercalate "'s " (map (\s -> "`" <> s <> "`") segs)

renderProvenance :: Provenance -> Text
renderProvenance prov =
  "[" <> Text.intercalate ", " (catMaybes [partyField, sourceField, atField, vtField]) <> "]"
  where
    partyField  = if Text.null prov.party then Nothing else Just ("party=" <> prov.party)
    sourceField = Just ("source=" <> prov.source)
    -- the transaction stamp, rendered exactly as the pre-bitemporal free-form
    -- position was (ISO-8601 of the root eval clock) — goldens are stable
    atField     = Just ("at=" <> formatUTCTimeIso prov.txTime)
    -- the valid-from stamp appears ONLY when a fact time was explicitly
    -- asserted at the write (an enclosing EVAL UNDER VALID TIME); a
    -- contemporaneous write renders as before
    vtField     = ("vt=" <>) . Text.pack . ISO8601.iso8601Show <$> prov.vtFrom

-- | Prints the results but not the range of an eval directive, including
-- the trace if present, and the ledger section if the directive wrote anything.
--
prettyEvalDirectiveResult :: EvalDirectiveResult -> Text
prettyEvalDirectiveResult (MkEvalDirectiveResult _range res mtrace _ledger ns presumed shown dated) =
   datedOr prettyEvalDirectiveValue dated res
   <> prettyNotes ns
   <> prettyNotes (defaultNotes mtrace presumed)
   <> foldMap prettyLedger shown
   <> case mtrace of
        Nothing -> Text.empty
        Just t  -> "\n─────\n" <> prettyLayout t

-- | Like 'prettyEvalDirectiveResult' but uses named-field syntax (WITH / IS)
-- for constructors whose field names are provided.
prettyEvalDirectiveResultWithFields :: ConstructorFieldNames -> EvalDirectiveResult -> Text
prettyEvalDirectiveResultWithFields fields (MkEvalDirectiveResult _range res mtrace _ledger ns presumed shown dated) =
   datedOr (prettyEvalDirectiveValueWithFields fields) dated res
   <> prettyNotes ns
   <> prettyNotes (defaultNotes mtrace presumed)
   <> foldMap prettyLedger shown
   <> case mtrace of
        Nothing -> Text.empty
        Just t  -> "\n─────\n" <> prettyLayout t

-- | A dated trace's value as 'L4.Print.prettyDatedNF' prints it, from the
-- display copy its result carries (Time Units U4); any other value as the
-- given printer prints it, except that a breach, or a residual of two parts
-- that may hold one, is printed as 'L4.Print.prettyNFText' prints it. Both
-- say when a declared breach took effect (@BREACH BY Tenant BECAUSE "rent
-- unpaid" AT 30@, smucclaw/l4-ide#1167, ruled by Meng 2026-12-15: the instant
-- goes in the text output).
--
-- Every text surface calls this, so @l4 run@'s text, the editor message and
-- @l4 run@'s diagnostics on standard error agree, and so does the REPL, which
-- makes the same two calls. @l4 run --json@'s @value@ and the state keys of
-- @l4 explore@ do not, and keep the instant out.
datedOr :: (EvalDirectiveValue -> Text) -> Maybe DatedDisplay -> EvalDirectiveValue -> Text
datedOr plain dated res = case dated of
  Just MkDatedDisplay {displayResidual = Just shown} -> prettyDatedNF shown
  _ -> withNumberClock dated case res of
    Reduction (Reduced v) | carriesBreach v -> prettyNFText v
    _ -> plain res

-- | Whether a directive's result is a dated trace's, which its text printers
-- print as dates. A number trace's result can carry a 'DatedDisplay' too, only
-- for the line that says where its clock stands ('displayNumberTrace'), and is
-- not a dated trace's.
isDatedResult :: Maybe DatedDisplay -> Bool
isDatedResult = maybe False (not . (.displayNumberTrace))

-- | A number trace's residual counts its deadlines from the clock and the
-- text does not say where it stands, so a line follows the value, as @l4 lts@
-- says it ("the clock stands at 1"; legalese/l4-ide#1135, item 3 of Meng's
-- ruling of 2026-12-15). The line is a @NOTE:@ line inside the value's own
-- block, as the goldens and the editor print a run's notes; @l4 run@'s own
-- text puts a run's notes in a @Notes:@ block of their own, without the
-- prefix, and that block is the other place the line could have gone (decided
-- by Claude 2026-12-21, pending Meng's review). Every text surface that prints
-- a value itself, as the REPL does, adds it with this.
withNumberClock :: Maybe DatedDisplay -> Text -> Text
withNumberClock dated t = case dated of
  Just MkDatedDisplay {displayNumberTrace = True, displayClock = Just c} ->
    t <> "\nNOTE: the clock stands at " <> renderInstant NumberClock c
  _ -> t

-- | The run's notes, one @NOTE:@ line each after the value; nothing when
-- there are none (the usual case), so no older output moves.
prettyNotes :: [Text] -> Text
prettyNotes = foldMap (\ n -> "\nNOTE: " <> n)

-- | W11 (TYPICALLY-ONE-BEHAVIOUR-SPEC.md §4.4): a directive that took a
-- @TYPICALLY@ default says so beside its value, one line for each default that
-- took effect, with its value and where it was declared ('defaultNoteText'):
--
-- > 6
-- > NOTE: the rate took its default 3 (declared at rates.l4:2:44-45)
--
-- R8: "Every directive and trace output names each parameter that took its
-- default", and its example is "alpha took its default 10". A traced directive
-- has the event in its trace already, so it is not said twice; a default its
-- trace does not show (one that failed to post-process, which leaves no step to
-- hang an event on) is still said here.
defaultNotes :: Maybe EvalTrace -> [Presumed] -> [Text]
defaultNotes mtrace presumed = defaultNoteText <$> untracedDefaults mtrace presumed

-- | A default's value for the line that names it: on one line, as the printer
-- gives it everywhere else, with what was still unevaluated shown as @…@.
defaultValueText :: NF -> Text
defaultValueText = Text.intercalate " " . map Text.strip . Text.lines . prettyLayout

-- ----------------------------------------------------------------------------
-- ToJSON instances for batch --json output
--
-- `l4 batch` removes a module's #ASSERTs before it runs a row, so a batch row
-- meets only the Reduction arms below; the Assertion arms keep the encoding
-- total.
-- ----------------------------------------------------------------------------

instance Aeson.ToJSON EvalDirectiveResult where
  toJSON (MkEvalDirectiveResult _range res _trace _ledger ns _presumed _shown _dated) = Aeson.object $
    [ "result" Aeson..= res
    , "trace"  Aeson..= Aeson.Null
    ]
    -- the run's notes, only when there are any, so the object of a
    -- directive with none is unchanged
    <> [ "notes" Aeson..= ns | not (null ns) ]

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
  -- Still an assertion, as in @l4 run --json@, with a null value and what it
  -- waits on under "undetermined": not an "error", which it is not
  -- ('undeterminedJson').
  toJSON v@(Assertion (Undetermined _)) = Aeson.object
    [ "type"         Aeson..= ("assertion" :: Text)
    , "value"        Aeson..= Aeson.Null
    , "undetermined" Aeson..= undeterminedJson v
    ]
  toJSON (Reduction (Reduced val)) = Aeson.toJSON val
  toJSON (Reduction (ReducedRefused r)) = Aeson.object
    [ "refused" Aeson..= Aeson.object [ "reason" Aeson..= r.message ]
    ]
  toJSON (Reduction (ReducedErrored exc)) = Aeson.object
    [ "error" Aeson..= Text.unlines (prettyEvalException exc)
    ]
  -- Under its own key, as a refusal is: neither a value nor an error.
  toJSON v@(Reduction (ReducedUndetermined _)) = Aeson.object
    [ "undetermined" Aeson..= undeterminedJson v
    ]

-- | What an undetermined result waits on, as every JSON surface reports it
-- (UNKNOWN-EVALUATION-SPEC §4.7.4): @{"needs": [...], "message": "..."}@,
-- the inputs each once, in the order evaluation reached them, and the
-- default report's text. 'Nothing' for any other result. @l4 run --json@,
-- the JSON above and the API's result objects all carry this one object.
undeterminedJson :: EvalDirectiveValue -> Maybe Aeson.Value
undeterminedJson = \ case
  Assertion a@(Undetermined ns)        -> Just (needsAnd ns (prettyAssertionOutcome a))
  Reduction o@(ReducedUndetermined ns) -> Just (needsAnd ns (prettyReductionOutcome o))
  _                                    -> Nothing
  where
    needsAnd ns message = Aeson.object
      [ "needs"   Aeson..= map termNeedText (toList ns)
      , "message" Aeson..= message
      ]

-- | A result as its 'Aeson.ToJSON' instance writes it, except that a value's
-- constructors are written with the names of their fields
-- ('nfToJsonWithFieldNames'): @{"Injury": {"days off work": 3}}@, as
-- jl4-service answers it and reads it as an input, where the instance writes
-- @{"Injury": [3]}@. @l4 batch@ writes its results so (review of #779,
-- 2026-11-20).
evalDirectiveResultToJsonWithFields :: ConstructorFieldNames -> EvalDirectiveResult -> Aeson.Value
evalDirectiveResultToJsonWithFields fields r0 = case res of
  Reduction (Reduced val) -> Aeson.object $
    [ "result" Aeson..= nfToJsonWithFieldNames fields val
    , "trace"  Aeson..= Aeson.Null
    ]
    -- the run's notes, as the 'Aeson.ToJSON' instance writes them
    <> [ "notes" Aeson..= ns | not (null ns) ]
  _ -> Aeson.toJSON r
  where
    r@(MkEvalDirectiveResult _range res _trace _ledger ns _presumed _shown _dated) = failedIfCut r0

-- | A result whose answer stops short of the value ('cutOf': a list of more
-- than the list length limit it was read to, or a value nested more than
-- 'maximumStackSize' levels) as the error that names the limit.
--
-- It is for a caller that hands the answer on to a program: @l4 batch@,
-- @l4 list-exports@ and the decision service ('readWholeAnswer', which reads
-- each list to 'maximumListCells'). What lies past a limit is
-- 'Omitted', and a JSON writer that met it wrote @null@, which a program reads
-- as data, and the call succeeded (smucclaw/l4-ide#1005). @l4 run@ and the
-- editor's inspector do not need it: they show the cut answer to a person, who
-- reads the @...@ at the end for what it is, and the inspector's structured
-- value marks what is cut as @{"$omitted": true}@, which is not data.
failedIfCut :: EvalDirectiveResult -> EvalDirectiveResult
failedIfCut = failedIfCutBy cutOf

failedIfCutBy :: (NF -> Maybe Cut) -> EvalDirectiveResult -> EvalDirectiveResult
failedIfCutBy cut r = case r.result of
  Reduction (Reduced val)
    | Just c <- cut val ->
        r { result = Reduction (ReducedErrored (UserEvalException (UserError (cutMessage c)))) }
  _ -> r

prettyEvalDirectiveValueWithFields :: ConstructorFieldNames -> EvalDirectiveValue -> Text
prettyEvalDirectiveValueWithFields _fields (Assertion a)                    = prettyAssertionOutcome a
prettyEvalDirectiveValueWithFields _fields (Reduction (ReducedErrored exc)) = Text.unlines (prettyEvalException exc)
prettyEvalDirectiveValueWithFields _fields (Reduction (ReducedRefused r))   = Text.unlines (prettyRefusal r)
prettyEvalDirectiveValueWithFields _fields (Reduction o@(ReducedUndetermined _)) = prettyReductionOutcome o
prettyEvalDirectiveValueWithFields fields  (Reduction (Reduced v))          = prettyLayoutNF fields v

-- | Where a NUMBER trace's residual's clock stands (legalese/l4-ide#1135): the
-- clock each obligation of the residual kept when the event stream ran out
-- ('L4.EvaluateLazy.Machine.lifecycleClockUnique'), which is the stamp of the
-- last event that obligation looked at, and which its @WITHIN@ and @AFTER@ now
-- count from. Read without forcing anything, so the run cannot change by being
-- printed: a clock no event forced is not read.
--
-- One for each obligation, 'Nothing' for a clock that was not read; none for a
-- result that is not a residual of obligations (a fulfilled contract, a
-- breach, a number). 'agreedClock' says whether they are one reading.
numberTraceClock :: NF -> Eval [Maybe Rational]
numberTraceClock residual = case residual of
  MkNF v -> go [] v
  _      -> pure []
  where
    -- the clocks found so far are carried, so that a compound nested to the
    -- left costs no more than one nested to the right
    go :: [Maybe Rational] -> Value NF -> Eval [Maybe Rational]
    go acc = \ case
      ValObligation env _ _ _ _ _ _ -> case Map.lookup lifecycleClockUnique env of
        Just clockRef -> peekWHNF clockRef >>= \ case
          Just (ValNumber t) -> pure (Just t : acc)
          _                  -> pure (Nothing : acc)
        Nothing -> pure (Nothing : acc)
      ValROp _ _ l r -> do
        acc' <- either (const (pure acc)) (go acc) r
        either (const (pure acc')) (go acc') l
      _ -> pure acc

-- | One reading of the clock from the clocks of a residual's obligations, one
-- each: the clock they all stand at. A single line says where the clock
-- stands, so it is said only when every obligation agrees on it; a residual
-- whose obligations stand at different clocks, or one of whose clocks was not
-- read, says none, which is the output a number trace had before
-- legalese/l4-ide#1135.
--
-- Every case measured agreed (a @RAND@ of a @LEST@ continuation and a live
-- obligation, an @AFTER@ window not yet open, a @HENCE@ continuation, each
-- with a tick after the event that entered it): for each obligation's own
-- @WITHIN@ (and @AFTER@) the printed clock plus the printed number was what
-- @l4 lts@ calls "due by", as the test over
-- @jl4/tests-cli/fixtures/number-trace-clock/clock-parts.l4@ reads. That sum
-- is not the instant of a @WITHIN@ written @OF@ an anchor, which counts from
-- the anchor, nor of one inside a @HENCE@ or @LEST@ not yet entered, which
-- counts from where it is entered. The clocks disagree where a call that
-- starts late and takes no event leaves a duty of an earlier call, which
-- stands where that call ended, beside a new one (legalese/l4-ide#1273).
-- 'Nothing' for no obligation at all.
agreedClock :: [Maybe Rational] -> Maybe (Maybe Rational)
agreedClock = \ case
  [] -> Nothing
  c@(Just _) : cs | all (== c) cs -> Just c
  _ -> Just Nothing

-- | The start of a number trace that has no event, as @l4 lts@ says it
-- ("before anything has happened, the clock stands at 3"). Read from the
-- directive's expression as the checker built it ('contractToEvalDirective'),
-- and not evaluated: a trace whose event list is empty and whose start is a
-- number written out. A start that is a name, a sum or anything else that
-- would have to be evaluated says no clock, as before #1135; evaluating it
-- here would force whatever it reads (a @TYPICALLY@ default among them) after
-- the run's notes were read. 'Nothing' for any other expression.
startOfTraceWithoutEvents :: Expr Resolved -> Maybe Rational
startOfTraceWithoutEvents = \ case
  App _ f [_, Lit _ (NumericLit _ start), List _ []] | getUnique f == TypeCheck.evalContractUnique -> Just start
  _ -> Nothing

-- | A dated trace's residual for display (Time Units card U4, accepted by
-- Meng 2026-12-02, D5 of its design): the same value, each obligation's
-- edges made the absolute instants they stand for, a @DATE@ for a whole day
-- and a UTC @DATETIME@ otherwise, for 'L4.Print.prettyDatedNF' to print.
--
-- The machine keeps each edge as a number relative to the obligation's
-- clock once the obligation has looked at an event, and as its source form
-- before that ('L4.Evaluate.ValueLazy.ValObligation'), and the residual
-- carries its own clock only on a dated directive
-- ('L4.EvaluateLazy.Machine.lifecycleClockUnique', bound at @Contract1@).
-- Each edge is worked out with the machine's own sums, cited per case; a
-- source form is evaluated in the obligation's own environment, as the
-- machine evaluates it at its first event (@Contract4@ to @Contract5@).
--
-- Partly sandboxed: the notes an evaluation here raises are put back as
-- they were (a @TYPICALLY@ default it forces is the caller's to name, and
-- to take back out of the log), any exception it meets leaves that edge
-- as the machine left it, and the caller reads the directive's ledger,
-- notes, defaults and trace before calling this. Two effects are NOT undone
-- here: the step counters tick (the caller, 'nfDirectiveWith', puts the
-- unknown-step counter back, which the ledger's display pass reads next, and
-- the budgets are reset per directive), and a thunk in the
-- obligation's environment that an edge forces stays forced, holding the
-- value any later reader of that environment would compute. A residual with
-- no clock is returned as it is. 'Nothing' for anything but a residual or
-- a breach (@FULFILLED@, a value the normal form did not reach), which then
-- prints exactly as on any other directive, named fields and all
-- ('prettyLayoutNF').
--
-- Beside the copy, the latest clock any obligation of the residual stands
-- at ('DatedDisplay.displayClock'), read after the edges, which have forced
-- each clock already, and inside the same sandbox; and, when an
-- obligation's clock could not be read at all, why not. That happens when
-- the start cannot be worked out (a section GIVEN has no value when a trace
-- runs) and no event forced it, so the run did not stop: the obligation
-- then prints as the machine left it, relative, and the caller says why in
-- a note ('unknownStartNote'), so the fallback is not silent. And whether
-- any edge was made a date. A @TYPICALLY@ default an obligation forced is
-- taken back out of the log when none of its edges is made a date
-- ('takeBackPresumed'), so what is left is named ('nfDirectiveWith').
datedDisplayResidual :: NF -> Eval (Maybe NF, Maybe Rational, Maybe Text, Bool)
datedDisplayResidual = \ case
  MkNF v | datedShape v -> do
    notesRef <- asks (.notes)
    notes0   <- liftIO (readIORef notesRef)
    unreadRef <- liftIO (newIORef Nothing)
    datedRef  <- liftIO (newIORef False)
    shown <- displayValue unreadRef datedRef v
    clockAt <- latestClock v
    unread <- liftIO (readIORef unreadRef)
    datedAnEdge <- liftIO (readIORef datedRef)
    liftIO (writeIORef notesRef notes0)
    pure (Just (MkNF shown), clockAt, unread, datedAnEdge)
  _ -> pure (Nothing, Nothing, Nothing, False)
  where
    latestClock :: Value NF -> Eval (Maybe Rational)
    latestClock = \ case
      ValObligation env _ _ _ _ _ _
        | Just clockRef <- Map.lookup lifecycleClockUnique env -> instantOfRef clockRef
      ValROp _ _ l r -> do
        a <- either (const (pure Nothing)) latestClock l
        b <- either (const (pure Nothing)) latestClock r
        pure (maximumMay (catMaybes [a, b]))
      _ -> pure Nothing
    maximumMay = \ case
      [] -> Nothing
      xs -> Just (maximum xs)

    datedShape = \ case
      ValObligation {} -> True
      ValROp {}        -> True
      ValBreached {}   -> True
      _                -> False

    displayValue :: IORef (Maybe Text) -> IORef Bool -> Value NF -> Eval (Value NF)
    displayValue unreadRef datedRef = \ case
      ValObligation env p a o t f l
        | Just clockRef <- Map.lookup lifecycleClockUnique env -> do
            -- the defaults this obligation forces are named only if one of
            -- its edges is made a date ('nfDirectiveWith')
            presumedRef  <- asks (.presumed)
            presumedHere <- liftIO (readIORef presumedRef)
            -- the clock, or why it cannot be read: then only an edge that
            -- needs no clock (a BEFORE date, an AFTER date) can be dated
            known <- instantOfRefWhy clockRef
            let clock = either (const Nothing) Just known
            opening <- openingAt env clock o
            closing <- closingAt env clock o opening t
            -- both edges, or neither: a dated edge beside one the machine
            -- left relative (or one written in the source, which may count
            -- from the other) would read as a window it is not
            case (opening, closing) of
              (Just open, Just close) -> do
                let toOpen = case open of
                      -- the window opens later than the clock: still to
                      -- open, which the machine prints as an AFTER
                      -- ('relOpening': only while @open > stamp@). With no
                      -- clock no event has been looked at, so it is to open
                      Just at | maybe True (at >) clock -> Just at
                      _ -> Nothing
                    o' = case toOpen of
                      Just at -> Right (Just (instantValue at))
                      -- open already, or no AFTER at all
                      Nothing -> case o of
                        Left Nothing -> o
                        _            -> Right Nothing
                    t' = maybe t (Right . instantValue) close
                if isJust toOpen || isJust close
                  then liftIO (writeIORef datedRef True)
                  else takeBackPresumed presumedHere
                pure (ValObligation env p a o' t' f l)
              _ -> do
                takeBackPresumed presumedHere
                -- an edge stays counted from a clock that cannot be read
                for_ (either Just (const Nothing) known) \ why ->
                  liftIO (modifyIORef' unreadRef (Just . fromMaybe why))
                pure (ValObligation env p a o t f l)
      ValROp env op l r -> ValROp env op <$> traverse (displayValue unreadRef datedRef) l <*> traverse (displayValue unreadRef datedRef) r
      v -> pure v

    -- The opening's absolute instant: @Just Nothing@ when there is no
    -- @AFTER@ or the window has opened, 'Nothing' when it cannot be worked
    -- out here.
    openingAt :: Environment -> Maybe Rational -> Either (Maybe (Opening Resolved)) (Maybe (Value NF)) -> Eval (Maybe (Maybe Rational))
    openingAt env clock = \ case
      Left Nothing  -> pure (Just Nothing)
      Right Nothing -> pure (Just Nothing)
      -- after an event: the time still to run until it opens, from the clock
      -- ('relOpening')
      Right (Just (ValNumber untilOpen)) -> pure (Just . (+ untilOpen) <$> clock)
      Right (Just _) -> pure Nothing
      -- before any event: as @Contract4o@ resolves it, a NUMBER offset from
      -- its anchor or from the clock (the arming, since no event has been
      -- looked at), a DATE as the instant itself, a calendar period by its
      -- last day, counted from the day of that anchor or clock
      Left (Just (MkOpening _ offset mAnchor)) -> do
        base <- maybe (pure clock) (anchorAt env) mAnchor
        evalIn env offset >>= \ case
          Just (ValNumber d) -> pure (Just . (+ d) <$> base)
          Just w@(ValDate _) -> pure (Just <$> either (const Nothing) Just (anchorInstant w))
          Just w | isPeriodValue w -> maybe (pure Nothing) (fmap (fmap Just) . periodLastDayFrom w) base
          _ -> pure Nothing

    -- The closing edge's absolute instant: @Just Nothing@ when there is no
    -- closing edge, 'Nothing' when it cannot be worked out here.
    closingAt
      :: Environment -> Maybe Rational
      -> Either (Maybe (Opening Resolved)) (Maybe (Value NF))
      -> Maybe (Maybe Rational)
      -> Either (Maybe (Deadline Resolved)) (Value NF)
      -> Eval (Maybe (Maybe Rational))
    closingAt env clock o opening = \ case
      -- after an event: the REMAINING due, from the clock, or from the
      -- opening while the window is still to open ('relativeDue' at
      -- @Contract5@; the next scrutiny adds it back to the same instant)
      Right (ValNumber due) -> pure $ case o of
        Right (Just (ValNumber untilOpen)) -> Just . (+ (untilOpen + due)) <$> clock
        Right (Just _)                     -> Nothing
        _                                  -> Just . (+ due) <$> clock
      Right _ -> pure Nothing
      Left Nothing -> pure (Just Nothing)
      -- before any event, as @Contract5@ resolves it: an anchored WITHIN from
      -- its anchor (@Contract4b@); a bare one from the opening when there is
      -- an AFTER (re-anchor, R-X5 as amended) and from the clock otherwise; a
      -- DATE is the instant itself; a calendar period is its last day,
      -- counted from the day of that origin
      Left (Just (MkDeadline _ duration mAnchor)) -> do
        origin <- case mAnchor of
          Just anchor -> anchorAt env anchor
          Nothing -> pure case opening of
            Just (Just open) -> Just open
            Just Nothing     -> clock
            Nothing          -> Nothing
        evalIn env duration >>= \ case
          Just (ValNumber d) -> pure (Just . (+ d) <$> origin)
          Just w@(ValDate _) -> pure (Just <$> either (const Nothing) Just (anchorInstant w))
          Just w | isPeriodValue w -> maybe (pure Nothing) (fmap (fmap Just) . periodLastDayFrom w) origin
          _ -> pure Nothing
      Left (Just (MkBefore _ e)) -> evalIn env e >>= \ case
        Just w@(ValDate _) -> pure (Just <$> either (const Nothing) Just (anchorInstant w))
        _ -> pure Nothing

    -- An anchor's instant, as @Contract4b@ resolves it ('resolveAnchor'): a
    -- lifecycle position from the obligation's own environment (THE ARMING is
    -- always there: 'withOwnArming'), an @OF e@ by evaluating @e@ there,
    -- either lowered by 'anchorInstant'.
    anchorAt :: Environment -> Anchor Resolved -> Eval (Maybe Rational)
    anchorAt env = \ case
      AnchorJoin _     -> maybe (pure Nothing) instantOfRef (lifecycleOf env >>= (.join))
      AnchorDeadline _ -> maybe (pure Nothing) instantOfRef (lifecycleOf env >>= (.deadline))
      AnchorArming _   -> maybe (pure Nothing) instantOfRef ((.armed) <$> lifecycleOf env)
      AnchorAt _ e     -> evalIn env e >>= pure . \ case
        Just w -> either (const Nothing) Just (anchorInstant w)
        Nothing -> Nothing

    instantOfRef :: Reference -> Eval (Maybe Rational)
    instantOfRef r = either (const Nothing) Just <$> instantOfRefWhy r

    -- the same, with the reason when it cannot be read, as the run would
    -- have said it, on one line
    instantOfRefWhy :: Reference -> Eval (Either Text Rational)
    instantOfRefWhy r = tryEval (runConfig (EvalRefMachine r)) >>= pure . \ case
      Right w  -> anchorInstant w
      Left exc -> Left (Text.unwords (concatMap Text.words (prettyEvalException exc)))

    evalIn :: Environment -> Expr Resolved -> Eval (Maybe WHNF)
    evalIn env e = either (const Nothing) Just <$> tryEval (runConfig (ForwardMachine env e))

    -- A calendar period's last day, counted from the day the instant falls
    -- on, as the machine counts it at an edge ('countPeriodFrom'); 'Nothing'
    -- when it cannot be worked out here.
    periodLastDayFrom :: WHNF -> Rational -> Eval (Maybe Rational)
    periodLastDayFrom w t =
      tryEval (countPeriodFrom w (Time.utctDay (serialToUTCTime t)) >>= runConfig) >>= pure . \ case
        Right (ValDate d) -> Just (fromInteger (dayNumberFromDay d))
        _ -> Nothing

    -- an absolute instant as a value the printer recognises: a DATE for a
    -- whole day, a UTC DATETIME otherwise
    instantValue :: Rational -> Value NF
    instantValue r
      | r == fromInteger (floor r) = ValDate (Time.utctDay (serialToUTCTime r))
      | otherwise                  = ValDateTime (serialToUTCTime r) "UTC"

-- | Evaluate WHNF to NF, to the limits of 'getReadBudget': 'maximumStackSize'
-- levels of nesting, and as many cells of each list as the reading allows
-- ('maximumListCells' for a caller that hands the answer on, and
-- 'displayListCells' for one that shows it). What lies past either is
-- 'Omitted'.
nf :: WHNF -> Eval NF
nf whnf = do
  budget <- getReadBudget
  count <- liftIO (newIORef 0)
  nfAux budget { tally = Just count } whnf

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

nfAux :: ReadBudget -> WHNF -> Eval NF
nfAux  d _v | exhausted d            = pure Omitted
nfAux  d (ValCons _ _) | not (consRead d) = pure Omitted
nfAux _d (ValNumber i)               = pure (MkNF (ValNumber i))
nfAux _d (ValString s)               = pure (MkNF (ValString s))
nfAux _d (ValDate day)               = pure (MkNF (ValDate day))
nfAux _d (ValTime tod)               = pure (MkNF (ValTime tod))
nfAux _d (ValDateTime utc tz)        = pure (MkNF (ValDateTime utc tz))
nfAux _d ValNil                      = pure (MkNF ValNil)
nfAux  d (ValCons r1 r2)             = nfCells d r1 r2
nfAux _d (ValClosure givens e env)   = pure (MkNF (ValClosure givens e env))
nfAux _d (ValNullaryBuiltinFun b)    = pure (MkNF (ValNullaryBuiltinFun b))
nfAux d (ValObligation env party act opens due followup lest) = do
  party' <- traverseAndNF d party
  opens' <- traverse (traverse (traverse (evalAndNF d))) opens
  due' <- traverseAndNF d due
  pure (MkNF (ValObligation env party' act opens' due' followup lest))
nfAux _d (ValUnaryBuiltinFun b)      = pure (MkNF (ValUnaryBuiltinFun b))
nfAux _d (ValBinaryBuiltinFun b)     = pure (MkNF (ValBinaryBuiltinFun b))
nfAux _d (ValConnective c)           = pure (MkNF (ValConnective c))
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
nfAux _d (ValAssumed n ty)           = pure (MkNF (ValAssumed n ty))
nfAux _d (ValTerm t)                 = pure (MkNF (ValTerm t))
nfAux _d (ValEnvironment env)        = pure (MkNF (ValEnvironment env))
nfAux d (ValBreached r')             = do
  -- Every reference inside the breach — the revealing event's party and
  -- action, and each failure's party and BECAUSE — is forced to normal form;
  -- the 'Traversable' instances of 'ReasonForBreach', 'Blame' and 'Failure'
  -- reach all of them.
  r <- traverse (evalAndNF d) r'
  pure (MkNF (ValBreached r))
-- the answer alone, here and in a compound's operands: what still runs beside
-- it is for the machine, which goes on with it when the value is applied to
-- more events ('ValHeld')
nfAux d (ValHeld answer _)           = nfAux d answer
nfAux d (ValGroup shown _)           = nfAux d shown
nfAux d (ValROp env op l r) = do
  l' <- traverseAndNF d (answerOnly <$> l)
  r' <- traverseAndNF d (answerOnly <$> r)
  pure (MkNF (ValROp env op l' r'))
-- An armed-but-unrun EVERY holds only syntax and its arming environment, so
-- there is nothing under it to force to normal form.
nfAux _ (ValQuantified env d) = pure (MkNF (ValQuantified env d))

traverseAndNF :: ReadBudget -> Either a WHNF -> Eval (Either a (Value NF))
traverseAndNF d = traverse (traverse (evalAndNF d))

-- | A part of a value, one level in.
evalAndNF :: ReadBudget -> Reference -> Eval NF
evalAndNF d = evalAndNFWith (belowLevel d)

-- | A part of a value, read with the budget it has.
evalAndNFWith :: ReadBudget -> Reference -> Eval NF
evalAndNFWith d r = do
  w <- runConfig (EvalRefMachine r)
  nfAux d w

-- | A list, read cell by cell. Each element is one level in and has the whole
-- list length limit for any list of its own; the rest of the list after a cell
-- is not a level, it is the next cell ('nextCell'), so that a list is as long
-- as its limit allows and no longer, whatever it holds.
-- It is a loop and not a recursion, so a long list is no depth to the Haskell
-- stack either. An element is worked out before the rest of the list is, as
-- it was when each cell was a level, so that a refusal or an error in an
-- element is found before one further on.
--
-- Where the cells run out, the rest of the list is 'Omitted' ('cutOf' reads
-- that as the list limit and nothing else).
nfCells :: ReadBudget -> Reference -> Reference -> Eval NF
nfCells d0 h0 t0 = go d0 h0 t0 []
  where
    go d h t acc = do
      spendCell d
      x <- evalAndNFWith (cellElement d) h
      w <- runConfig (EvalRefMachine t)
      let d' = nextCell d
      case w of
        ValCons h' t' | consRead d' -> go d' h' t' (x : acc)
        _ -> do
          end <- nfAux d' w
          pure (foldl' (\rest y -> MkNF (ValCons y rest)) end (x : acc))

-- | A cell of a list is read: counted against all the lists of the answer
-- ('totalListCells'). An answer with more than that many is not read at all,
-- and the directive fails with the sentence that says so: one list of endless
-- lists would otherwise be read to the limit for each of them.
spendCell :: ReadBudget -> Eval ()
spendCell d = do
  tooMany <- liftIO (countCell d)
  when tooMany $
    raiseException (UserEvalException (UserError (tallyMessage d)))

-- | Main entry point.
--
-- Given an initial environment (which is supposed to contain the environment for
-- imported entities), evaluate a module.
--
-- Returns the environment of the entities defined in *this* module, and
-- the results of the (L)EVAL directives in this module.
--
execEvalModuleWithEnv :: EvalConfig -> EntityInfo -> Environment -> Module Resolved -> IO (Environment, [EvalDirectiveResult])
execEvalModuleWithEnv evalConfig = execEvalModuleWith (nfDirective evalConfig.ledgerDisplay) evalConfig

-- | LTS-VISUALISER §4.3 (P2b): 'execEvalModuleWithEnv' with the deontic step
-- log switched on for every directive, returning each directive's steps
-- beside its result. The result half is exactly what 'execEvalModuleWithEnv'
-- returns — the log changes nothing the machine computes — and the steps
-- are oldest-first. A @#TRACE@ is where the steps come from; a plain
-- @#EVAL@ of a non-regulative expression logs none.
--
-- This is the library seam P2c (the marking and the enabled set) and P2a′
-- (the list) build on; it is deliberately not a CLI.
execEvalModuleWithDeonticLog :: EvalConfig -> EntityInfo -> Environment -> Module Resolved -> IO (Environment, [(EvalDirectiveResult, [DeonticStep])])
execEvalModuleWithDeonticLog evalConfig = execEvalModuleWith (nfDirectiveWith evalConfig.ledgerDisplay True) evalConfig

execEvalModuleWith :: (EvalDirective -> Eval r) -> EvalConfig -> EntityInfo -> Environment -> Module Resolved -> IO (Environment, [r])
execEvalModuleWith = execEvalModuleWithDefaults noRootFills []

-- | 'execEvalModuleWithEnv', also told the @DECLARE@s of the modules @m@
-- imports, so that the JSON decoder fills an absent field of a record
-- declared in one of them from its @DECLARE@ (T1b), as it does for a record
-- declared in @m@ itself. @l4 batch@ and the service's wrapper path decode
-- their inputs this way.
execEvalModuleWithEnvAndImports :: EvalConfig -> EntityInfo -> Environment -> [Declare Resolved] -> Module Resolved -> IO (Environment, [EvalDirectiveResult])
execEvalModuleWithEnvAndImports evalConfig entityInfo env imported =
  execEvalModuleWithDefaults noRootFills imported (nfDirective evalConfig.ledgerDisplay) evalConfig entityInfo env

-- | Definitions a caller filled with a @TYPICALLY@ default at the root, keyed
-- by the 'Unique' of the 0-ary definition holding the default. Forcing one
-- reports it ('L4.EvaluateLazy.Machine.Presumed').
type RootFills = Map Unique Presumed

noRootFills :: RootFills
noRootFills = Map.empty

execEvalModuleWithDefaults :: RootFills -> [Declare Resolved] -> (EvalDirective -> Eval r) -> EvalConfig -> EntityInfo -> Environment -> Module Resolved -> IO (Environment, [r])
execEvalModuleWithDefaults rootFills imported runDirective evalConfig entityInfo env m0@(MkModule _ moduleUri _) = do
  -- Discharge is a property of EVALUATION, not of the checked module: the
  -- checker's job is to say the program is well formed, and this pass says what
  -- an implicit input means when it is run. Doing it here rather than in
  -- 'L4.TypeCheck' keeps the module the LSP hovers over, the printers re-emit
  -- and the backends lower exactly the module the author wrote.
  --
  -- With presumption off (T4), discharge fills no section binder's default, so
  -- one that nothing supplies stays an assumed term.
  let m = dischargeModuleWith evalConfig.presumeDefaults m0
  -- NORM-LOG-SPEC N6's fallback, with N4b: a module that reads the norm log
  -- switches the writer on, so its reads see the fates written so far. A read
  -- in an IMPORTED module is seen by the mark that module's environment carries
  -- ('normLogImportedUnique'), which this evaluation passes on to the module that imports
  -- it; if a read runs with the writer off it refuses by name (the machine's 'finishNormRead').
  let readsNormLog = moduleReadsNormLog m0 || Map.member normLogImportedUnique env
  st0 <- mkInitialEvalStateWith readsNormLog evalConfig entityInfo moduleUri
  let st = (withDefaultsKnown evalConfig rootFills m0 imported st0) {budgetRules = moduleRules m0}
  r <- try (withAllocationLimit evalConfig.allocationLimit (runEval st (evalModuleAndDirectivesWith runDirective env m)))
  case r of
    Left exc -> do
      hPutStrLn stderr $ "Eval failure in module: " <> show moduleUri
      traverse_ (hPutStrLn stderr . Text.unpack) (prettyEvalException exc)
      -- exceptions at the top-level are unusual; after all, we don't actually
      -- force any evaluation here, and we catch exceptions for eval directives
      pure (emptyEnvironment, [])
    Right (moduleEnv, results)
      | readsNormLog -> do
          mark <- MkReference (MkAddress moduleUri (-1)) <$> newIORef (WHNF (ValNumber 0))
          pure (Map.insert normLogImportedUnique mark moduleEnv, results)
      | otherwise -> pure (moduleEnv, results)

-- | Run an action under an allocation cap on the current thread, and switch
-- the cap off again however the action ends.
withAllocationLimit :: Maybe AllocationLimit -> IO a -> IO a
withAllocationLimit Nothing act = act
withAllocationLimit (Just limit) act =
  (setAllocationCounter limit.bytes >> enableAllocationLimit >> act)
    `catch` (\AllocationLimitExceeded -> writeIORef limit.exceeded True >> throwIO AllocationLimitExceeded)
    `finally` disableAllocationLimit

mkInitialEvalState :: EvalConfig -> EntityInfo -> NormalizedUri -> IO EvalState
mkInitialEvalState = mkInitialEvalStateWith False

-- | The same, with the norm-log writer forced on when the module being run
-- reads the norm log (NORM-LOG-SPEC N6's fallback, with N4b). Written as an
-- argument and not as an update of the configuration, because @normLog@ is a
-- field of both 'EvalConfig' and 'EvalState'.
mkInitialEvalStateWith :: Bool -> EvalConfig -> EntityInfo -> NormalizedUri -> IO EvalState
mkInitialEvalStateWith readsNormLog evalConfig entityInfo moduleUri = do
  stack     <- newIORef emptyStack
  supply    <- newIORef 0
  actualTime <- resolveEvalTime evalConfig
  let temporalCtx = initialTemporalContext actualTime
  temporalContext <- newIORef temporalCtx
  ctxReads <- newIORef noReads
  let evalTrace = Nothing
  reofferedEvents <- newIORef mempty
  envLedger    <- newIORef emptyStore
  currentParty <- newIORef Nothing
  parties      <- newIORef noParties
  siblings     <- newIORef emptySiblingState
  siblingStarts <- newIORef IntMap.empty
  traceMuted   <- newIORef 0
  notes        <- newIORef mempty
  -- P2b: off by default (R5); 'captureDeonticSteps' installs one per directive
  let deonticLog = Nothing
  -- UNKNOWN-EVALUATION-SPEC §4.5: stopped until a directive's first term
  unknownSteps   <- newIORef (-1)
  unknownReached <- newIORef []
  -- smucclaw/l4-ide#1075: reset per directive ('resetBudget'). The clock
  -- reads nothing until then: a step taken outside any directive is under
  -- no time or allocation limit, rather than measured from zero, which
  -- would stop it at once.
  armings      <- newIORef 0
  closes       <- newIORef 0
  applications <- newIORef 0
  limitClock   <- newIORef (MkLimitClock maxBound 0 0 (MkKept 0 maxBound))
  runStopped   <- maybe (newIORef Nothing) pure evalConfig.runStop
  -- LED: the display pass's own budget, stopped until it forces a row
  displaySteps   <- newIORef (-1)
  presumable <- newIORef IntMap.empty
  writtenThunks <- newIORef Map.empty
  readThunks <- newIORef Map.empty
  laterParts <- newIORef Map.empty
  recordedParts <- newIORef Set.empty
  moment     <- newIORef Nothing
  sidesClash <- newIORef False
  afresh     <- newIORef Map.empty
  instantSupply <- newIORef 0
  presumed   <- newIORef emptyPresumedLog
  maxFrameDepth <- fromMaybe evalConfig.maxFrames <$> readMaxFrameDepthEnv
  pure MkEvalState
    { moduleUri, stack, supply, instantSupply, traceClock = NumberClock, evalTrace, envLedger, currentParty, parties, siblings, siblingStarts, traceMuted, entityInfo
    , operandsInStep = evalConfig.operandsInStep
    , rorInStep = evalConfig.rorInStep
    , normLog = readsNormLog || evalConfig.normLog
    , normLogMutant = evalConfig.normLogMutant
    , normLogForce = \ env e -> do
        fresh <- liftIO (newIORef emptyStack)
        void (local (\ st -> st {stack = fresh}) (runConfig (ForwardMachine env e)))
    , evalBeside = \ rf -> do
        fresh <- liftIO (newIORef emptyStack)
        local (\ st -> st {stack = fresh}) (runConfig (EvalRefMachine rf))
    , evalTime = actualTime, temporalContext, ctxReads
    , tracePolicy = evalConfig.tracePolicy, safeMode = evalConfig.safeMode
    , reofferedEvents, notes, unknownSteps, displaySteps, unknownReached, deonticLog
    , armings, closes, applications
    , openLimit = evalConfig.maxOpenObligations
    , applicationLimit = evalConfig.maxClosureApplications
    , tracedApplicationLimit = fromMaybe evalConfig.maxClosureApplications evalConfig.maxTracedClosureApplications
    , usualApplicationLimit = Nothing
    , directiveLimits = case (evalConfig.directiveSeconds, evalConfig.directiveMegabytes, evalConfig.directiveMegabytesInUse) of
        (Nothing, Nothing, Nothing) -> Nothing
        (secs, mbs, held)           -> Just MkDirectiveLimits {seconds = secs, megabytes = mbs, megabytesInUse = held}
    , limitClock
    , budgetRules = []
    , runStopped
    , earlyWork = False
    , presume = evalConfig.presumeDefaults
    , requestRecord = evalConfig.requestRecord
      -- filled by 'withDefaultsKnown' for a module run
    , presumableDefs = Map.empty, writtenThunks, readThunks, laterParts, recordedParts, moment, sidesClash, afresh, presumable, recordDefaults = Map.empty, recordOwners = Map.empty, presumed
    , answerInJust = evalConfig.answerInJust, maxFrameDepth
    , readWholeAnswer = evalConfig.readWholeAnswer
    , maxObligations = evalConfig.maxObligations
    , tracePostprocessor = evalConfig.tracePostprocessor
    }

-- | @JL4_MAX_FRAME_DEPTH@, a whole number from 1 to the largest 'Int',
-- replaces the configuration's 'maxFrames'. Anything else leaves it.
readMaxFrameDepthEnv :: IO (Maybe Int)
readMaxFrameDepthEnv = (>>= parseMaxFrameDepth) <$> lookupEnv "JL4_MAX_FRAME_DEPTH"

-- | The digits of 'parseWholeNumber'.
parseMaxFrameDepth :: String -> Maybe Int
parseMaxFrameDepth = parseWholeNumber

-- | Tell a run where defaults come from: the section binders of the evaluated
-- module whose default discharge fills (when presumption is on), the caller's
-- own root fills, and the field defaults of every record the module and the
-- given @DECLARE@s (its imports') declare.
withDefaultsKnown :: EvalConfig -> RootFills -> Module Resolved -> [Declare Resolved] -> EvalState -> EvalState
withDefaultsKnown evalConfig rootFills m imported st =
  st { presumableDefs = binderDefaults <> rootFills
     , recordDefaults = recordFieldDefaults (moduleDeclares m <> imported)
     , recordOwners = declaredOwners m
     }
 where
  binderDefaults
    | evalConfig.presumeDefaults =
      Map.fromList
        [ ( u
          , MkPresumed
              { path       = [rawNameToText (rawName (getActual b.resolved))]
              , declaredAt = rangeOf d
              , origin     = FromSectionBinder
              , valueText  = Nothing
              }
          )
        | (u, b) <- Map.toList (sectionBinders m)
        , Just d <- [b.typically]
        ]
    | otherwise = Map.empty

-- | Every @DECLARE@ in a module, in any section.
moduleDeclares :: Module Resolved -> [Declare Resolved]
moduleDeclares (MkModule _ _ sect) = goSection sect
 where
  goSection (MkSection _ _ _ _ decls) = decls >>= goDecl
  goDecl = \ case
    Declare _ d -> [d]
    Section _ s -> goSection s
    _ -> []

-- | The record types a module declares under a section heading, each with the
-- name a decode the rules make reports for it ('EvalState.recordOwners'): the
-- declared name behind the headings it sits under, written and quoted as the
-- owner of a @WITH@ default is, by the same two functions
-- ('TypeCheck.qualifiedOwner', 'presumedOwner'). Keyed by the type's 'Unique'.
-- A type at the top of the module is left out, and is named as it always was.
-- Only the module itself is walked: the @DECLARE@s of its imports arrive as a
-- flat list that has lost its headings.
declaredOwners :: Module Resolved -> Map Unique Text
declaredOwners (MkModule _ _ sect) = Map.fromList (goSection [] sect)
 where
  goSection heads (MkSection _ mname _ _ decls) =
    let heads' = heads <> [ rawNameToText (rawName (getActual n)) | Just n <- [mname] ]
    in decls >>= goDecl heads'
  goDecl heads = \ case
    Declare _ (MkDeclare _ _ (MkAppForm _ tyName _ _) _)
      | not (null heads) ->
          [ ( getUnique tyName
            , presumedOwner (rawName (TypeCheck.qualifiedOwner heads (getOriginal tyName))) ) ]
    Section _ s -> goSection heads s
    _ -> []

-- | The field defaults of every record among some @DECLARE@s, keyed by the
-- record type's 'Unique', then by field name. Only fields with a @TYPICALLY@
-- appear.
recordFieldDefaults :: [Declare Resolved] -> Map Unique (Map Text (Expr Resolved))
recordFieldDefaults decls = Map.fromList
  [ (getUnique tyName, ds)
  | MkDeclare _ _ (MkAppForm _ tyName _ _) (RecordDecl _ _ fields) <- decls
  , let ds = Map.fromList
               [ (rawNameToText (rawName (getActual fn)), d)
               | MkTypedName _ fn _ (Just d) _ <- fields ]
  , not (Map.null ds)
  ]

-- | The @presumed@ list of a request's answer (T6), from the events its
-- evaluation forced: each as the input's name, or the path to a field below
-- it. Shared by @l4 batch@ and the service.
--
-- Two kinds of event are listed. The request's own (T6b): a section binder's
-- or a root fill's for an input the function takes, and one from the request's
-- own decode. And the rules' own, which no request owns and the answer rests
-- on: a decode the RULES made, and a default a named application took (below).
-- Any other event is not listed.
--
-- A decode the RULES made, of JSON written in the rules or of text the
-- request sent, is not the request's, and its defaults are listed in both
-- presumption modes (O1 condition 3, DECODERRING, ruled 2026-10-11): the switch reaches
-- the request's own decode only, and the answer rests on them (T4b: "rests on
-- presumed x"). It is written @JSONDECODE T: path@, naming the record the rules
-- decoded as it is declared: behind the section headings it sits under, as a
-- @WITH@ default's owner is ('EvalState.recordOwners'), whichever way the
-- decode site wrote the type. A record declared under a heading in an imported
-- module is named bare.
--
-- A default a named application of the rules took (W4, W5) is a default no
-- request could supply, and the answer rests on it just the same. It is listed
-- in BOTH modes, as @WITH rule: input@ (O1, ruled
-- 2026-10-11): R8 asks that every output name each parameter that took
-- its default, and T4b that the mark cover every default that took effect,
-- wherever filled. T6b's "keeps only those whose binder or JSON path is part of
-- the request" is read, for these sites, as keeping the request's own inputs
-- apart from the callee's, which the @WITH rule:@ prefix does: the binder of an
-- input a rule leaves out at its own call is part of no request, and an entry
-- for it is not an input's name. The trace still carries every event.
--
-- @fieldName@ maps a wrapper's own field name back to the input's (the service
-- suffixes them, 'Backend.CodeGen.inputFieldName').
requestPresumed :: (Text -> Text) -> Set Text -> [Presumed] -> [Text]
requestPresumed fieldName inputs events =
  nubOrd (mapMaybe entry events)
 where
  entry p = case (p.origin, p.path) of
    (FromDecode _, _) -> Just (presumedName fieldName p)
    -- A default a named application of the RULES took (W4, W5): no request
    -- could supply it, so the switch does not withdraw it and the answer
    -- rests on it, in either mode. Its binder is the callee's, not an input of
    -- the request, so it must not fall through to the case below, where a
    -- binder that shares an input's spelling would be listed as that input.
    -- Written @WITH scaled: rate@ (the application, then the input), as a
    -- rules' own decode is written @JSONDECODE T: path@ ('presumedName').
    (FromNamedApp _, _) -> Just (presumedName fieldName p)
    (_, n : _)
      | fieldName n `Set.member` inputs -> Just (presumedName fieldName p)
    _ -> Nothing

-- | Build a minimal 'EvalState' and run an 'Eval' action against it, catching
-- evaluation exceptions at the boundary.
--
-- This is a test seam for exercising the ledger substrate (and other 'Eval'
-- effects) end-to-end through the monad, without standing up a full module
-- evaluation. Like the real entry points, it initializes the ledger EMPTY
-- (routed through 'mkInitialEvalState', so there is a single construction site).
--
-- Not part of the stable public API; exposed for the test suite only.
runEvalAction :: EvalConfig -> Eval a -> IO (Either EvalException a)
runEvalAction evalConfig action = do
  st0 <- mkInitialEvalState evalConfig mempty (toNormalizedUri (Uri "test:runEvalAction"))
  try (runEval st0 action)

-- | Forward-evaluate a single 'Expr Resolved' to 'WHNF' in the empty
-- environment, as an 'Eval' action. This is the test seam that lets the
-- ledger-write path (M1 @RECORD@/@COMMIT@/@ATTEST@) be exercised end-to-end:
-- run this, then observe the ledger with 'currentLedger' in the same action.
--
-- Not part of the stable public API; exposed for the test suite only.
evalExprForLedger :: Expr Resolved -> Eval WHNF
evalExprForLedger expr = runConfig (ForwardMachine emptyEnvironment expr)

-- | As 'evalExprForLedger', but evaluate the expression against a SUPPLIED
-- environment (so a directive expr that references a top-level binding — e.g. a
-- party constructor named in an ADVISE @RECORD q's …@ recipient — resolves at
-- runtime). The companion 'moduleEnvForLedger' builds such an environment from a
-- module. Like 'evalExprForLedger', this does NOT wrap the evaluation in
-- 'withFreshLedger', so a sequence of these in ONE 'runEvalAction' shares one
-- ledger — the seam a cross-party WRITE/READ test needs.
--
-- Not part of the stable public API; exposed for the test suite only.
evalExprForLedgerWithEnv :: Environment -> Expr Resolved -> Eval WHNF
evalExprForLedgerWithEnv env expr = runConfig (ForwardMachine env expr)

-- | Build the runtime environment a module's directives evaluate against (the
-- module's top-level bindings combined with the initial/prelude environment),
-- WITHOUT running any directive. Used with 'evalExprForLedgerWithEnv' so a test
-- can sequence several directive exprs against one shared ledger while still
-- resolving top-level references (constructors, defs).
--
-- Not part of the stable public API; exposed for the test suite only.
moduleEnvForLedger :: Environment -> Module Resolved -> Eval Environment
moduleEnvForLedger env m = do
  ienv <- initialEnvironment
  let baseEnv = env <> ienv
  (moduleEnv, _directives) <- evalModule baseEnv m
  pure (moduleEnv <> baseEnv)

-- TODO: This currently allocates the initial environment once per module.
-- This isn't a big deal, but can we somehow do this only once per program,
-- for example by passing this in from the outside?
evalModuleAndDirectivesWith :: (EvalDirective -> Eval r) -> Environment -> Module Resolved -> Eval (Environment, [r])
evalModuleAndDirectivesWith runDirective env m = do
  ienv <- initialEnvironment
  let baseEnv = env <> ienv
  -- First pass: get env' (the module's exported bindings) and the directives,
  -- in order.
  (env', directives0) <- evalModule baseEnv m
  -- STATE-AS-LEDGER CAF ISOLATION: each directive gets its OWN heap, of the
  -- module's top-level definitions AND of the imports' ('forEachDirectiveFreshHeap'),
  -- so a nullary definition that is forced (and memoized in its Reference IORef)
  -- in directive N is Unevaluated again in directive N+1. This is the heap
  -- analog of 'withFreshLedger': an effectful read (RECALL) inside a CAF is
  -- re-run against that directive's own (isolated) ledger instead of returning a
  -- value cached from whichever directive forced it first. The imports' heap
  -- 'env' is only ever COPIED, never forced: it is kept by the host between
  -- evaluations (jl4-lsp's Shake cache), and an evaluation that forced it would
  -- leave its answers to the next one (smucclaw/l4-ide#1116).
  results <- forEachDirectiveFreshHeap (\_ -> pure ()) runDirective env baseEnv m directives0
  -- NOTE: We are only returning the new definitions of this module, not any imports.
  -- Depending on future export semantics, this may have to change.
  pure (env', results)

-- | Run every directive of a module against its OWN freshly-allocated heap: its
-- own top-level definitions, and a copy of the imports' ('freshImportsHeap').
-- We re-run 'evalModule' once per directive, over that directive's copy of the
-- imports: each pass re-'preAllocate's a fresh set of top-level References (all
-- 'Unevaluated') and re-writes the body thunks into them, then we normal-form
-- just that directive, over THAT pass's environment.
--
-- The pass is over the module's rules alone. A directive names no rule and
-- allocates nothing, so what the first pass made of it differs from what a later
-- one would only in its environment, which is replaced here. Walking all the
-- directives again for each of them took 20 s of a file of 8,000 @#ASSERT@s
-- (measured 2026-12-28).
--
-- Why this is correct and minimal:
--   * Top-level definitions are stored as shared 'Reference' IORefs that the lazy
--     evaluator overwrites in place to 'WHNF' on first force (standard
--     lazy-sharing memoization). That memoization is unsound for a nullary def
--     whose body performs an effectful read ('RECALL'), because its WHNF is not a
--     pure function of the source — it depends on the per-directive ledger that
--     'withFreshLedger' (correctly) resets. Re-thunking discards the stale WHNF.
--   * That holds for a definition of an IMPORTED file as much as for one of the
--     module's own: the imports' environment is allocated once per process (one
--     per imported file, in jl4-lsp's Shake cache) and shared by every
--     evaluation in it, so a directive that forced an imported rule left its
--     answer to every later directive, and to every later evaluation of the
--     file. Each directive therefore takes its own copy of the imports' heap
--     and forces only that; the originals stay as they were allocated, unforced.
--   * 'evalModule' forces nothing (it only allocates References and writes
--     thunks), so re-running it per directive is side-effect-free except for heap
--     allocation and supply/address bumps. A constant is worked out again by
--     each directive that reads it, at whatever it costs, imported or not:
--     the price of a constant grows with the number of directives that read it.
--   * 'nfDirective' still wraps each evaluation in 'withFreshLedger', so ledger
--     isolation is unchanged.
--
-- The @prepare@ hook lets a caller (the JSON entry point) write extra bindings
-- (ASSUME'd variables) into each fresh pass's combined environment before the
-- directive is evaluated.
forEachDirectiveFreshHeap
  :: (Environment -> Eval ())     -- ^ per-pass preparation over the fresh combined env (e.g. JSON writes)
  -> (EvalDirective -> Eval r)    -- ^ how to run one directive ('nfDirective', or its step-logging form)
  -> Environment                  -- ^ the imports' environment, allocated once and never forced here: each directive gets its own copy
  -> Environment                  -- ^ base env (imports <> initial environment), allocated once
  -> Module Resolved
  -> [EvalDirective]              -- ^ the module's directives, as the first pass made them
  -> Eval [r]
forEachDirectiveFreshHeap _ _ _ _ _ [] = pure []
forEachDirectiveFreshHeap prepare runDirective importsEnv baseEnv m directives = do
  original <- readImportsHeap importsEnv
  let rules = filterDirectivesFromModule m
  for directives \ (MkEvalDirective r traced assertKind expr _ clk) -> do
    -- this directive's copy of the imports' heap, over the rest of the base env
    directiveBase <- (<> baseEnv) <$> freshImportsHeap original
    (moduleEnv, _) <- evalModule directiveBase rules  -- fresh preAllocate => fresh IORefs => Unevaluated CAFs
    let env = moduleEnv <> directiveBase
    prepare env
    runDirective (MkEvalDirective r traced assertKind expr env clk)

-- | A copy of the imports' heap for ONE directive: a new 'Reference', at the
-- same 'Address' and over a new cell, for every one that evaluation can
-- overwrite, each closing over the copies.
--
-- The imports' environment is one heap per imported file, allocated when the
-- file is evaluated and kept by the host (jl4-lsp's Shake cache) for every
-- later evaluation. A directive that forced an imported rule with no inputs
-- overwrote its Reference with the answer, and every later directive, and
-- every later evaluation of the file, was served that answer instead of reading
-- its own ledger (smucclaw/l4-ide#1116).
--
-- What is copied, from the thunk the cell held when 'readImportsHeap' read it:
--
--   * 'Unevaluated': a new 'Unevaluated', its thread marks empty (the original
--     may be under evaluation by another thread, the copy is not);
--   * 'WHNFWhen': a new 'Unevaluated' of its expression, its cached answer
--     dropped (a copy starts as the rule was before anything forced it);
--   * a 'WHNF' closure: a new closure of the same code. One over an empty
--     environment is left as it is: it reaches no Reference but its arguments,
--     so it has no state to be isolated from (a record's selectors);
--   * an imported @ASSUME@ ('ValAssumed'): a new cell holding the same value,
--     so that the JSON hook of 'forEachDirectiveFreshHeap' ('prepare', which
--     overwrites the cell of an assumed name) writes into the copy and never
--     into the host's original. The copy is made on every host, for every
--     directive of a module whose imports declare an @ASSUME@ or a section
--     @GIVEN@ (which "L4.Desugar" turns into an @ASSUME@). What it guards
--     against is not reachable today: the hook's one caller,
--     'execEvalModuleWithJSON', has no imports to copy;
--   * any other 'WHNF' (a constructor, a builtin) is left shared. A value the
--     evaluator has finished, such as a list or an obligation, can name
--     References that a later force would overwrite; leaving it shared is safe
--     only because nothing forces the originals, so none of them is one unless
--     a host forced the environment by another route ('evalExprForLedgerWithEnv').
--
-- Each copy closes over the copies, not over the originals: its environment is
-- the copies laid over the one it had. All of one file's top-level thunks close
-- over the same environment value, so there is one such environment for each
-- imported file, and each names everything that file can see. Building them all
-- costs the number of files times the names each sees, so each is built only
-- when a rule of its file is first read, once for the directive: the new cells
-- hold their thunks unbuilt. Built for every directive up front, as they were at
-- first, they made @l4 run@ take 50 to 100 ms for each @#ASSERT@ of a test file
-- that imports 273 files (measured 2026-12-28). What every directive
-- still pays for is one new cell for each imported name that evaluation can
-- overwrite.
--
-- The tables that a directive builds are counted in its own allocation, as the
-- rest of its work is ('resetBudget'). While they were built up front they were
-- not, so a directive close to @--max-eval-memory-mb@ can stop where it did not
-- before 2026-12-28.
--
-- The originals are only read here, so a host's environment stays as it was
-- allocated. That holds for rules whose every free name is in the environment
-- given, which is what a host builds: the imports' own definitions and those of
-- what they import ('LSP.L4.Rules.evaluateOn'). A name outside it is looked up
-- where the rule was allocated, and reaches the original.
--
-- Ruled by Meng 2026-11-26 (CLEANSLATE): every @#EVAL@, @#TRACE@ and
-- jl4-service request reads an imported rule afresh, as it reads the file's
-- own, with no opt-out for the service (smucclaw/l4-ide#1116).
freshImportsHeap :: ImportsHeap -> Eval Environment
freshImportsHeap original
  | Map.null original.cells = pure Map.empty
  | otherwise = liftIO $ fixIO \ fresh -> do
      -- lazy in the environments, and so is each cell in its thunk: 'fresh' is
      -- not looked at before every copy exists
      let environments = LazyIntMap.map (fresh <>) original.environments
      for original.cells \ cell -> do
        pointer <- newIORef (cell.thunk environments)
        pure $! MkReference cell.address pointer

-- | The imports' heap as 'freshImportsHeap' copies it, read from the originals
-- once for all the directives of a module.
data ImportsHeap = MkImportsHeap
  { cells        :: !(Map Unique ImportsCell)
    -- ^ the references that evaluation can overwrite
  , environments :: !(IntMap.IntMap Environment)
    -- ^ the distinct environments that they close over
  }

data ImportsCell = MkImportsCell
  { address :: !Address
  , thunk   :: IntMap.IntMap Environment -> Thunk
    -- ^ what a copy holds, given a copy of each of the environments
  }

-- | Read the originals. Two environments are the same if they are the same heap
-- object ('StableName'): a miss costs a second build, never a wrong answer.
readImportsHeap :: Environment -> Eval ImportsHeap
readImportsHeap imports = liftIO do
  -- the environments met so far: by hash, and by the number given to each
  known  <- newIORef (IntMap.empty :: IntMap.IntMap [(StableName Environment, Int)])
  met    <- newIORef IntMap.empty
  let numberOf env' = do
        name <- makeStableName $! env'
        let hash = hashStableName name
        same <- IntMap.findWithDefault [] hash <$> readIORef known
        case lookup name same of
          Just k  -> pure k
          Nothing -> do
            k <- IntMap.size <$> readIORef met
            modifyIORef' known (IntMap.insertWith (<>) hash [(name, k)])
            modifyIORef' met (IntMap.insert k env')
            pure k
      closingOver env' build = do
        k <- numberOf env'
        pure (Just (\ copies -> build (copies IntMap.! k)))
      copied = \ case
        Unevaluated _ e env'  -> closingOver env' (Unevaluated Set.empty e)
        WHNFWhen _ _ e env'   -> closingOver env' (Unevaluated Set.empty e)
        WHNF (ValClosure g e env')
          | not (Map.null env') -> closingOver env' (WHNF . ValClosure g e)
        WHNF v@ValAssumed{}   -> pure (Just (const (WHNF v)))
        WHNF _                -> pure Nothing
  cells <- for imports \ rf ->
    fmap (MkImportsCell rf.address) <$> (copied =<< readIORef rf.pointer)
  MkImportsHeap (Map.mapMaybe id cells) <$> readIORef met

-- | Evaluate module with JSON input bindings for batch processing.
-- JSON keys are matched to ASSUME'd L4 variables by name.
-- The approach: first evaluate the module normally (which pre-allocates References),
-- then write JSON values into the References for ASSUME'd variables.
--
-- Nothing calls this, or 'execEvalModuleWithJSON' (searched 2026-11-26, every
-- @*.hs@ outside @dist-newstyle@): @l4 batch@ evaluates each row through
-- 'LSP.L4.Rules.evaluateOn', once per row, and not through here. Since
-- 'execEvalModuleWithJSON' hands it no imports, 'freshImportsHeap' copies nothing
-- for it, and its @prepare@ hook has not been run over an imports' heap.
evalModuleAndDirectivesWithJSON :: LedgerDisplay -> Aeson.Value -> Environment -> Module Resolved -> Eval (Environment, [EvalDirectiveResult])
evalModuleAndDirectivesWithJSON disp json env m = do
  ienv <- initialEnvironment
  let baseEnv = env <> ienv
  -- First pass: get moduleEnv (exports) and the directives, in order.
  (moduleEnv, dirs0) <- evalModule baseEnv m
  -- Same CAF-isolation rebuild as 'evalModuleAndDirectivesWith', but the per-pass
  -- 'prepare' hook re-applies the JSON ASSUME bindings to EACH fresh heap's
  -- combined environment — otherwise the freshly re-thunked References would lack
  -- the JSON-provided values.
  results <- forEachDirectiveFreshHeap (writeJSONToReferences json) (nfDirective disp) env baseEnv m dirs0
  pure (moduleEnv, results)

-- | No caller: see 'evalModuleAndDirectivesWithJSON'. It passes no imports.
execEvalModuleWithJSON :: EvalConfig -> EntityInfo -> Aeson.Value -> Module Resolved -> IO (Environment, [EvalDirectiveResult])
execEvalModuleWithJSON evalConfig entityInfo json m0@(MkModule _ moduleUri _) = do
  -- The batch entry point this was written for: the JSON is written into the
  -- module-level References, which are the ROOT of the evaluation, so
  -- discharge and a JSON supply compose — a
  -- definition reads its binder through its own parameter, and the value that
  -- parameter is handed at the root is the one the request supplied.
  let m = dischargeModuleWith evalConfig.presumeDefaults m0
  -- the writer is on when the module reads the norm log, as in 'execEvalModuleWithDefaults'
  -- (review of P2b, second review: this had the writer off, and nothing calls it)
  st0 <- mkInitialEvalStateWith (moduleReadsNormLog m0) evalConfig entityInfo moduleUri
  let st = (withDefaultsKnown evalConfig noRootFills m0 [] st0) {budgetRules = moduleRules m0}
  r <- try (runEval st (evalModuleAndDirectivesWithJSON evalConfig.ledgerDisplay json emptyEnvironment m))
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
execEvalExprInContextOfModule evalConfig entityInfo =
  execEvalExprInContextOfModuleWith evalConfig entityInfo noRootFills []

-- | 'execEvalExprInContextOfModule' with the caller's root fills (definitions
-- it added to the module, each holding a default it filled for an input the
-- request left out) and the modules whose record field defaults the JSON
-- decoder should know beside the module's own.
execEvalExprInContextOfModuleWith :: EvalConfig -> EntityInfo -> RootFills -> [Declare Resolved] -> Expr Resolved -> (Environment, Module Resolved) -> IO (Maybe EvalDirectiveResult)
execEvalExprInContextOfModuleWith evalConfig entityInfo rootFills imported expr (env, m) = do
  let
    evalExprDirective =
      Directive emptyAnno $ LazyEval emptyAnno expr
    -- Didn't make a new module that imported the context module,
    -- because making the import requires a Resolved.
    -- Filter directives recursively (including in nested sections)
    moduleWithoutDirectives = filterDirectivesFromModule m
  (_, res) <- execEvalModuleWithDefaults rootFills imported (nfDirective evalConfig.ledgerDisplay) evalConfig entityInfo env (evalExprDirective `prependToModule` moduleWithoutDirectives)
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
-- in ('moduleEnvironment'), and the module's @TIMEZONE IS@ declarations are
-- applied first in that environment, as they are while the module is
-- evaluated, so that @TODAY@ and @CURRENTTIME@ mean what they meant there.
-- That is not the environment of the expression: an obligation of a rule from
-- an imported file has the imported file's, which holds neither the zone's name
-- nor the main file's names. What is built in (@TRUE@, say) is known in any of
-- them.
--
-- The state is made as every entry point makes it, so the configuration and the
-- limits are the module's own. It is a state with an empty ledger and an empty
-- norm log, outside any run: an expression that reads either does not see here
-- what the run that left the environment had. An exception of the evaluator, a
-- refusal among them, comes back as its message, on one line.
evalExprInEnvironment :: EvalConfig -> EntityInfo -> Module Resolved -> Environment -> Environment -> Expr Resolved -> IO (Either Text NF)
evalExprInEnvironment evalConfig entityInfo (MkModule ann moduleUri section) docEnv env expr = do
  st0 <- mkInitialEvalState evalConfig entityInfo moduleUri
  let MkSection sann sresolved maka _ _ = section
      timezones = MkModule ann moduleUri (MkSection sann sresolved maka Nothing (timezoneDecls section))
  r <- runEval st0 $ tryEval do
    resetBudget
    builtIn <- initialEnvironment
    _ <- evalModule docEnv timezones
    runConfig (ForwardMachine (env <> builtIn) expr) >>= nf
  pure (either (Left . Text.unwords . concatMap Text.words . prettyEvalException) Right r)
  where
    timezoneDecls (MkSection _ _ _ _ decls) = concatMap timezoneDecl decls
    timezoneDecl = \ case
      d@(Timezone _ _) -> [d]
      Section _ sec    -> timezoneDecls sec
      _                -> []

-- | The environment a module's declarations are evaluated in: its own top-level
-- bindings over its imports' and what is built in, for 'evalExprInEnvironment'.
-- The imports' heap is copied ('freshImportsHeap'), so that what is worked out in
-- it leaves no answer in the one the host keeps. Nothing is forced here.
moduleEnvironment :: EvalConfig -> EntityInfo -> Environment -> Module Resolved -> IO Environment
moduleEnvironment evalConfig entityInfo imports m@(MkModule _ moduleUri _) = do
  st0 <- mkInitialEvalState evalConfig entityInfo moduleUri
  runEval st0 do
    builtIn <- initialEnvironment
    copied <- readImportsHeap imports >>= freshImportsHeap
    let base = copied <> imports <> builtIn
    (own, _) <- evalModule base (dischargeModuleWith evalConfig.presumeDefaults (filterDirectivesFromModule m))
    pure (own <> base)

-- | Recursively filter out all Directive nodes from a module (including nested sections)
filterDirectivesFromModule :: Module Resolved -> Module Resolved
filterDirectivesFromModule = keepDirectives (const False)

-- | The module with only those of its directives, in its sections too, that pass
-- the test.
keepDirectives :: (Directive Resolved -> Bool) -> Module Resolved -> Module Resolved
keepDirectives keep (MkModule ann uri top) = MkModule ann uri (inSection top)
  where
    inSection (MkSection sann sresolved maka mgiven decls) =
      MkSection sann sresolved maka mgiven (mapMaybe filterTopDecl decls)
    filterTopDecl :: TopDecl Resolved -> Maybe (TopDecl Resolved)
    filterTopDecl d@(Directive _ x) = if keep x then Just d else Nothing
    filterTopDecl (Section sann sec) = Just (Section sann (inSection sec))  -- Recurse into sections
    filterTopDecl other = Just other  -- Keep everything else
