{-# LANGUAGE CPP #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE ViewPatterns #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE GADTs #-}
module L4.EvaluateLazy.Machine
( Frame
, module L4.EvaluateLazy.Exceptions
, Machine
, Eval
, EvalState (..)
, NormLogMutant (..)
, Stack (..)
, emptyStack
, runEval
, tryEval
, whileWorkingOutEarly
, traceEval
, traceFrameExit
, traceDefaultForce
, raiseException
, raiseOrHold
-- * The step counter and the unknowns a directive reached (UNKNOWN-EVALUATION-SPEC §4.5, build step 3)
, tickUnknownSteps
, resetUnknownSteps
, resetBudget
, withTracedWorkLimit
, tryOutsideCountedBudgets
, budgetSpent
, moduleRules
-- * NORM-LOG-SPEC N18: the thunks a ledger write came through (exported for their test)
, allocateValue
, registerWritten
, lookupWritten
, forgetWritten
, registerRead
, lookupRead
, runStoppedAt
, noteRunStopped
, tickLimits
, DirectiveLimits (..)
, LimitClock (..)
, Kept (..)
, tickDisplaySteps
, startDisplayBudget
, startDisplayBudgetOf
, stopDisplayBudget
, reachedUnknowns
, unknownNames
, withPoppedFrame
, newUnique
, getTemporalContext
, putTemporalContext
, swapCtxReads
, getEvalTime
, getModuleUri
, getSafeMode
, formatUTCTimeIso
, getAnswerInJust
, getReadBudget
-- * The string parsers TODATE and TOTIME use, and the reader of a DATETIME from
-- text that TODATETIME, JSONDECODE and DATETIME_FROM_TEXT use, for callers that
-- must agree with them (jl4-service names the input one of them refused, and
-- refuses at once the text that no document's zone would read).
, parseDateText
, parseTimeText
, readDatetimeText
, readDatetime
-- * STATE-AS-LEDGER substrate. Exposed for the test suite and the high-level
-- driver in 'L4.EvaluateLazy'; not part of the stable public API.
, tellEventRouted
-- * How far the sides of an ROR may be run on alone in one directive ('askAlone')
, maximumAsideSteps
-- * The deontic step log (LTS-VISUALISER §4.3, P2b). 'tellDeonticStep' is
-- the write; the capture lives in 'L4.EvaluateLazy'.
, tellDeonticStep
, flushArmedFinal
, partyKeyWHNF
-- * What the marking (LTS-VISUALISER §4.2a, P2c) needs to read a residual:
-- the barrier sentinels' names and the FULFILLED view.
, keptFor
, joinCheckpointName
, joinFailpointName
, pattern ValFulfilled
-- * What the what-if (LTS-VISUALISER §2.4: no second semantics) needs to
-- read an anchored deadline (R-Q7B/C) off a residual without re-deriving it:
-- the lifecycle an environment carries, and the anchor's lowering.
, lifecycleOf
, anchorInstant
-- and a calendar period's last day (Time Units U1), counted as the machine
-- counts it at an edge
, isPeriodValue
, countPeriodFrom
, lifecycleClockUnique
, lifecycleArmedUnique
, lifecycleActorUnique
, lifecycleGroupWithinUnique
, lifecycleGroupFromUnique
, lifecycleGroupDeadlineUnique
, lifecycleOutlastsGroupUnique
, datedClockGuard
, outOfDateOrder
, outOfDateOrderRefusal
, sortByStablePinned
, eventsInRunOrder
, eventTimeExpr
, literalTime
, eventAtKey
, namedEvent
, withEventTime
, pattern ValEvent
, Lifecycle (..)
, currentLedgerEval
, partyLedgerEval
, officialLedgerEval
, readEvalRef
, Note (..)
, tellNote
, Presumed (..)
, PresumedOrigin (..)
, PresumedLog
, presumedOwner
, emptyPresumedLog
, presumedEvents
, takeBackPresumed
, peekWHNF
, peekNF
, renderPresumedPath
-- * The string readers JSONDECODE reads a DATE and a TIME with, and those
-- jl4-service's direct path reads a DATE and a TIME with, which read forms
-- JSONDECODE refuses. A DATETIME is read by the one reader 'readDatetimeText'
-- everywhere, and the direct path reads one through DATETIME_FROM_TEXT.
, jsonDateText
, directDateText
, jsonTimeText
, directTimeText
-- * A JSON value in an error message, as JSONDECODE's errors write it.
, jsonForMessage
, Config (..)
, forwardExpr
, matchBranches
, matchPattern
, backward
, EvalDirective (..)
, AssertKind (..)
, evalModule
, initialEnvironment
, evalRef
, emptyEnvironment
, boolView
, pattern ValBool
, builtinConnective
-- * Constants exposed for the eager evaluator
, builtinBinOps
, writeJSONToReferences
)
where

import Base
import qualified Base.DList as DList
import qualified Data.List as List
import qualified Base.Text as Text
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Data.IntMap.Strict as IntMap
import qualified Data.IntSet as IntSet
import Data.Sequence (Seq)
import qualified Data.Sequence as Seq
import Data.IntMap.Strict (IntMap)
import Control.Concurrent
import System.Environment (lookupEnv)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BSL
import qualified Data.Text.Encoding as TE
#ifdef HTTP_ENABLED
import           Network.HTTP.Req ((=:))
import qualified Network.HTTP.Req as Req
import qualified Data.ByteString.Lazy.Char8 as LBS
#endif
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.Vector as Vector
import qualified Data.Text.Read as TR
import qualified Data.Char as Char
import Data.Fixed (Pico)
import Data.Time (UTCTime)
import qualified Data.Time as Time
import Data.Time.LocalTime (TimeOfDay(..), LocalTime(..), timeToTimeOfDay, timeOfDayToTime)
import qualified Data.Time.Format as TimeFormat
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Data.Time.Format.ISO8601 (iso8601Show)
import qualified Data.Time.Zones as TZ
import L4.Cycles (isLastingLibrary)
import L4.Annotation
import qualified L4.Elaborate as Elaborate
import L4.Evaluate.Ledger
  ( EventRoute (..)
  , Ledger
  , LedgerEvent, LedgerEvent' (..)
  , LedgerStore, LedgerStore' (..)
  , Provenance (..)
  , anonymousParty
  , readCellBitemporal
  , readCellAllBitemporal
  , storeAppendNorm
  , storeAppendOfficial
  , storeAppendOwn
  , storeOwnLedger
  , storeTakeSerial
  , storeVersion
  , storeReach
  , storeDropSeen
  , Settle (stSeen)
  , skippedAt
  , pathsOf
  , plainView
  , storeEntries
  , passesThrough
  , Path
  )
import L4.Evaluate.Operators
import L4.Evaluate.ReadBudget
import L4.Evaluate.ValueLazy
import L4.TemporalContext (CtxReads (..), EvalClause (..), LedgerNow (..), LedgerReadKey, ReadObs (..), TemporalContext (..), applyEvalClauses, hasReads, noReads, validFor)
import Control.Applicative ((<|>))
import Data.Ord (comparing)
import qualified Optics
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), prettySrcRangeM)
import L4.Print hiding (tryLoadTZPure, formatDateTimeIso)
import L4.Syntax
import qualified L4.TypeCheck as TypeCheck
import L4.TypeCheck.Types (EntityInfo)
import L4.EvaluateLazy.ContractFrame
import L4.EvaluateLazy.Endings
import L4.Evaluate.NormLog
import L4.Evaluate.NormLog.Read (BearerPattern (..), answerReadWith, readPattern)
import qualified L4.Evaluate.NormLog.Read as NormRead
import L4.EvaluateLazy.DeonticStep hiding (Branch)
import L4.EvaluateLazy.Fates
import qualified L4.EvaluateLazy.DeonticStep as DS
import L4.EvaluateLazy.Exceptions
import L4.EvaluateLazy.PartyKey hiding (undecided)
import qualified L4.EvaluateLazy.PartyKey as PartyKey
import L4.EvaluateLazy.SiblingReads
import qualified L4.Lint.SiblingReads as Lint
import L4.EvaluateLazy.Trace (EvalTrace, EvalTraceAction (..), Presumed (..), PresumedKey, PresumedOrigin (..), presumedKey, renderPresumedPath)
import L4.Presumption
import L4.TypeSynonym (substituteTypeParams)
import L4.TypeCheck.Unify (synonymExpansionFuel)
import L4.TracePolicy (TracePolicy)
import qualified L4.TracePolicy as TracePolicy
import L4.Utils.Calendar (calendarDay)
import L4.Utils.Ratio
import L4.Instant (TraceClock (..), dayNumberFromDay, isDatedStart, renderInstant, secondsPerDay, serialToUTCTime)
import Text.Read (readMaybe)
import System.IO.Unsafe (unsafePerformIO)
import Control.Exception (SomeException, catch, fromException, throwIO, uninterruptibleMask_)
import Data.Int (Int64)
import Data.Word (Word64)
import GHC.Stats (GCDetails (..), RTSStats (..), getRTSStats, getRTSStatsEnabled)
import System.Mem (performMajorGC)
import GHC.Clock (getMonotonicTime)
import GHC.Conc (getAllocationCounter, setAllocationCounter)
import qualified Control.Exception

-- | The right operand of a built-in connective, kept until the left has said
-- whether it is needed: an expression, from a call written as @a AND b@, or
-- a reference, from a call through a variable holding the connective.
data ConnRight
  = ConnRightExpr (Expr Resolved) Environment
  | ConnRightRef Reference
  deriving stock Show

data Frame =
    BinOp1 BinOp {- -} (Expr Resolved) Environment
  | BinOp2 BinOp WHNF {- -}
  | Post1 {- -} (Expr Resolved) (Expr Resolved) Environment
  | Post2 WHNF {- -} (Expr Resolved) Environment
  | Post3 WHNF WHNF {- -}
  -- STATE-AS-LEDGER: RECORD/COMMIT/ATTEST (+ the ADVISE recipient). When a
  -- @RECORD q's <cell> IS <v>@ carries a recipient qualifier, we evaluate the
  -- recipient FIRST (mirroring 'ReadCell2'): 'Record0' holds the still-unevaluated
  -- cell + value exprs, the env, isOfficial, and the M5 HENCE while the recipient
  -- party expr evaluates; on its WHNF we key via 'keyParty' and thread that
  -- recipient key through the rest of the write.
  --
  -- 'Record1' waits for the cell to evaluate (holds the still-unevaluated value
  -- expr, its env, isOfficial, the M5 HENCE, and the resolved recipient key —
  -- 'Nothing' for a bare own write, @Just rk@ for an ADVISE write); 'Record2'
  -- waits for the value (holds the evaluated cell WHNF, isOfficial, the HENCE,
  -- the env, and the recipient key). The 'Maybe (Expr Resolved)' is the M5 HENCE:
  -- 'Nothing' is M1 expression use (the write returns its value); @Just k@ makes
  -- the write an event-free deontic step (after 'tellEvent', forward
  -- @[time, events]@ to @k@). The 'Maybe Text' is the ADVISE recipient key.
  | Record0 {- -} (Expr Resolved) (Expr Resolved) Environment Bool (Maybe (Expr Resolved)) (Maybe SrcRange)
  | Record1 {- -} (Expr Resolved) Environment Bool (Maybe (Expr Resolved)) (Maybe Text) (Maybe SrcRange)
  | Record2 WHNF {- -} Bool Environment (Maybe (Expr Resolved)) (Maybe Text) (Maybe SrcRange)
  -- (The trailing 'Maybe SrcRange' on the three Record and the two ReadCell
  -- frames is the site, for the sibling-read check's messages,
  -- 'L4.EvaluateLazy.SiblingReads'.)
  -- STATE-AS-LEDGER M1.5 / M4.5: RECALL. 'ReadCell1' waits for the CELL to
  -- evaluate to a 'WHNF'; it carries the optional party-qualifier expr (still
  -- unevaluated), the isOfficial flag, and the env to evaluate the qualifier in.
  -- Once the cell is in hand we branch on the qualifier:
  --   * isOfficial          -> read the OFFICIAL ledger, finish.
  --   * Just partyExpr       -> push 'ReadCell2' (holding the cell WHNF) and
  --                             forward-eval the party expr; on its value we key
  --                             via 'keyParty' and read that party's ledger.
  --   * Nothing (default)    -> read the CURRENT party's own ledger, finish.
  -- The 'RecallMode' (last-write-wins vs collect-all, approach B) is carried
  -- through to 'finishRead' so the read folds the chosen ledger into either a
  -- MAYBE (last) or a LIST (all).
  | ReadCell1 {- -} (Maybe (Expr Resolved)) Bool RecallMode Environment (Maybe SrcRange)
  -- 'ReadCell2' waits for the PARTY qualifier to evaluate; it carries the
  -- already-evaluated cell WHNF and the 'RecallMode' so 'finishRead' can complete
  -- the read against the named party's own ledger. The mode MUST be threaded here
  -- too: the cross-party branch pushes 'ReadCell2' before reaching 'finishRead',
  -- so without it @RECALL ALL <party>'s@ would silently fall back to last-write-wins.
  | ReadCell2 WHNF RecallMode {- -} (Maybe SrcRange)
  -- NORM-LOG-SPEC N4b (built by Claude 2026-11-24, pending Meng's review): a
  -- read of the norm log. 'ReadNorm1' waits for the instant it is asked at
  -- (its @AS OF@, or @THE TIME OF THE ACTION@), holding the rest of the read; 'ReadNorm2'
  -- waits for the bearer's party, holding the instant. Neither forces
  -- anything the read does not name.
  | ReadNorm1 ReadWord (Maybe (Expr Resolved)) DeonticModal Resolved ReadBranch Environment (Maybe SrcRange)
  | ReadNorm2 ReadWord Rational DeonticModal Resolved ReadBranch (Maybe SrcRange)
  -- 'ReadNorm3' waits for the arming clock of a norm the writer has not yet
  -- written (a root norm's clock is forced at its first event), holding the
  -- whole read; it asks again, so every such clock is forced before the log
  -- is read (R14).
  | ReadNorm3 ReadWord Rational BearerPattern DeonticModal Resolved ReadBranch (Maybe SrcRange)
  -- Review of P2b, B2 and S2: closes a contract run that started at the top
  -- ('beginNormRun'). Carries whether the enclosing force span had read the
  -- norm log before the run began: the reads the run made are its own, and
  -- the run's value does not depend on them ('endNormRun').
  | EndNormRun Bool
  -- legalese/l4-ide#1162: a ledger is filed under a party's whole value, so what is
  -- left of the party is evaluated before the read or the write goes on: the party,
  -- the parts still to look at, how many more it may have, and what goes on.
  | WholeParty WHNF [Reference] !Int KeyUse
  -- STATE-AS-LEDGER M4: restore the acting party once a HENCE/LEST body (and its
  -- App1 continuation) has fully evaluated. Pushed by 'continueWithFollowup'
  -- BEFORE the followup runs (so it is processed LAST, after the whole subtree),
  -- mirroring the 'EvalAsOfSystemTime2' save/restore-frame idiom. Carries the
  -- party to restore TO (the enclosing party, or Nothing at the outer level).
  --
  -- The 'Bool' is the deontic step log's (P2b, R6\/S3): 'True' when this
  -- hand-off pushed a join onto the log's re-look scope ('enterRelookScope',
  -- from 'barrierStateLest' only, and only with the log on), so that the
  -- same frame pops it — on the success path and when unwinding — and the
  -- scope's extent is exactly the continuation's. 'False' everywhere else,
  -- and the frame then touches the log not at all; with the log off it is
  -- always 'False'. No extra frame, so the stack is the same in both modes.
  | RestoreCurrentParty (Maybe WHNF) Bool
  -- smucclaw/l4-ide#1069: restore the sibling-read check's operand path and
  -- clock once a compound (and the frames it pushed) has evaluated. Pushed
  -- beneath the compound's 'RBinOp1', so it runs after the 'RBinOp2' or the
  -- @ROR@ short-circuit has combined the operands.
  | RestoreSibling OperandPath Clock [Host]
  -- a part of a recorded value has been worked out as of the moment of the record: back
  -- to now ('goBackTo')
  | EndAsOf Return
  -- smucclaw/l4-ide#1069: restore the sibling-read check's 'ssBehind' once
  -- what follows a barrier, which can take again events the compounds around
  -- it have taken, has evaluated ('takenBefore').
  | RestoreBehind Int
  -- smucclaw/l4-ide#1069, NORM-LOG-SPEC N10's option A: a @RAND@ whose
  -- operands take the trace one event at a time. It sits on the stack beneath
  -- the operand that is running, or beneath the force of the compound's own
  -- stream, and holds the operands that are waiting for the next event. See
  -- Note [Operands in step] and 'startCompound'.
  | Lockstep LockstepFrame
  | App1 {- -} [Reference] (Maybe (Type' Resolved)) -- Added type for type-directed builtins
  -- smucclaw/l4-ide#1118: the 'App1' of an operand of a compound, which gives
  -- the operand the time and the events. It is applied exactly as an 'App1'
  -- is ('asApp1'). It is a frame of its own because the two mean different
  -- things to a reference evaluated above them: above an 'App1' the reference
  -- is the function being called, above this one it is the operand being
  -- evaluated ('topFrameAppliesArguments').
  | App1Operand {- -} [Reference] (Maybe (Type' Resolved))
  | IfThenElse1 {- -} (Expr Resolved) (Expr Resolved) Environment
  | ConnectiveLeft Connective (Maybe ConnRight) {- -}
    -- ^ the left operand of a built-in connective (NOT's only one) is being
    -- evaluated; the right operand is still to come, if there is one
  | ConnectiveRight Connective Term {- -}
    -- ^ the right operand of a connective whose left operand is the term
    -- (UNKNOWN-EVALUATION-SPEC §4.3): combined with it by the connective's
    -- table, and the frame through which an error, a refusal or running out
    -- of steps in the right operand unwinds as 'Stuck' (§8 step 3)
  | ConsiderWhen1 (Maybe PmSynthetic) Reference {- -} (Expr Resolved) [Branch Resolved] Environment
  | PatNil0
  | PatCons0 (Pattern Resolved) Environment (Pattern Resolved)
  | PatCons1 {- -} Reference Environment (Pattern Resolved)
  | PatCons2 Environment {- -}
  | PatLit0 Environment (Expr Resolved) -- env, literal
  | PatLit1 WHNF -- the scrutinee
  | PatLit2
  | PatApp0 Resolved Environment [Pattern Resolved]
  | PatApp1 Environment [Environment] {- -} [(Reference, Pattern Resolved)]
    -- ^ The FIRST field is the AMBIENT environment the whole pattern is being
    -- matched in; the second accumulates the binding environments the
    -- sub-patterns have produced so far. Keeping them apart is load-bearing:
    -- an @EXACTLY e@ sub-pattern evaluates @e@, and it must do so where the
    -- pattern was written, not where the previous sub-pattern's bindings
    -- live. 'PatCons0'\/'PatCons1' already carry the ambient environment this
    -- way; 'PatApp1' did not, which is why @Pay (EXACTLY t) (EXACTLY theLandlord)@
    -- reported @theLandlord is not in scope@ while
    -- @Pay (EXACTLY theLandlord) payee@ worked.
  | EqConstructor1 (Maybe Term) {- -} Reference [(Reference, Reference)]
  | EqConstructor2 (Maybe Term) WHNF {- -} [(Reference, Reference)]
  | EqConstructor3 (Maybe Term) {- -} [(Reference, Reference)]
    -- ^ the 'Maybe Term' in the three is what the components compared so far
    -- came to when one of them was a term: the equalities are combined left
    -- to right by the @AND@ table (§8 step 3)
  | UnaryBuiltin0 UnaryBuiltinFun (Maybe (Type' Resolved)) -- Added type for type-directed decoding
  | BinBuiltin1 BinOp Reference
  | BinBuiltin2 BinOp WHNF
  -- Ternary builtin frames: accumulate evaluated args
  | TernaryBuiltin1 TernaryBuiltinFun Reference Reference  -- evaluating 1st arg, has refs to 2nd and 3rd
  | TernaryBuiltin2 TernaryBuiltinFun WHNF Reference       -- has 1st arg value, evaluating 2nd, has ref to 3rd
  | TernaryBuiltin3 TernaryBuiltinFun WHNF WHNF            -- has 1st and 2nd arg values, evaluating 3rd
  -- Temporal context scoping for EVAL AS OF SYSTEM TIME
  | EvalAsOfSystemTime1 Reference Environment
  | EvalAsOfSystemTime2 TemporalContext
  -- Temporal context scoping for EVAL UNDER VALID TIME
  | EvalUnderValidTime1 Reference Environment
  | EvalUnderValidTime2 TemporalContext
  -- Temporal context scoping for rules effective time
  | EvalUnderRulesEffectiveAt1 Reference Environment
  | EvalUnderRulesEffectiveAt2 TemporalContext
  -- Temporal context scoping for rules encoded time
  | EvalUnderRulesEncodedAt1 Reference Environment
  | EvalUnderRulesEncodedAt2 TemporalContext
  -- Temporal iteration frames
  | EverBetweenFrame TemporalContext WHNF Time.Day Time.Day Integer
  | AlwaysBetweenFrame TemporalContext WHNF Time.Day Time.Day Integer
  | WhenLastFrame TemporalContext WHNF Time.Day
  | WhenNextFrame TemporalContext WHNF Time.Day Time.Day
  | ValueAtFrame TemporalContext
  -- Deep pinning (smucclaw/l4-ide#934): see 'startDeepPin'
  | DeepPinRestore TemporalContext
  | DeepPinStep !ReadBudget !(Set Address) [(ReadBudget, Reference)] WHNF
  | UpdateThunk Reference !CtxReads !(Maybe (CtxReads, WHNF))
    -- ^ write-back frame for a thunk force; carries the ENCLOSING span's
    -- saved read accumulator, merged back in 'backward' (T6), plus the
    -- displaced 'WHNFWhen' cache (fingerprint, value) when this force
    -- re-forces a stale context-dependent cache — so an aborted force can
    -- put the still-fingerprint-guarded cache back ('unwindFrame')
  | ContractFrame ContractFrame
  | ConcatFrame [WHNF] {- -} [Expr Resolved] Environment -- accumulated values, remaining exprs, env
  | AsStringFrame -- AsString frame
  | ToStringDate1 Reference Reference -- evaluating DATE day, have month & year refs
  | ToStringDate2 Rational Reference  -- have day, evaluating month, have year ref
  | ToStringDate3 Rational Rational   -- have day & month, evaluating year
  | JsonEncodeListFrame [Text] {- -} Reference Bool -- accumulated JSON strings, tail reference, expecting_tail (True = next value is tail, False = next value is element)
  | JsonEncodeNestedFrame [Text] {- -} Reference -- accumulated JSON strings, tail reference (waiting for element encoding to complete)
  | JsonEncodeConstructorFrame [(Text, Text)] Text [(Text, Reference)] -- accumulated (fieldName, encodedJson) pairs, current field name, remaining (fieldName, fieldRef) pairs to encode
  | JsonEncodeArrayOfOneFrame -- the JSON just encoded goes in an array of one value, @[x]@ (the value of an EITHER's side)
  deriving stock Show

-- | A @RAND@ whose operands run in step (smucclaw/l4-ide#1069; NORM-LOG-SPEC
-- N10's option A): every operand takes event n of the compound's stream
-- before any operand takes event n+1, as Hvitved's reduction semantics
-- reduces both conjuncts of @c1 and c2@ on one event (thesis Fig. 2.8,
-- p. 49) and his monitor feeds a specification one event at a time (§2.3.6,
-- p. 52). See 'startLockstep'.
--
-- What changes as it runs is strict: a field left as a thunk would hold the frame
-- it was worked out from, and that one the frame before it, for every step of a
-- long run.
data LockstepFrame = MkLockstepFrame
  { lsGate    :: !Int
    -- ^ the number every gate of this compound carries ('mintGate'), so a
    -- forced gate finds this frame on the stack
  , lsScope   :: !Int
    -- ^ the sibling-read check's scope for this application of the compound: the
    -- same number, unless an earlier run left the compound open ('reopenScope')
  , lsOp      :: RBinOp
  , lsAlts    :: [MaybeEvaluated]
    -- ^ the operands as they were applied, for what an alternative that refused
    -- could still have written ('registerUnrun'): the slot of a running or
    -- waiting operand no longer holds its expression
  , lsEnv     :: Environment
  , lsSite    :: Maybe SrcRange
    -- ^ where the compound is in the source ('operandsSite')
  , lsTime    :: Reference
    -- ^ the compound's own time, every operand's first clock
  , lsClocks  :: [Reference]
    -- ^ the clocks its operands start from ('startClocks')
  , lsType    :: Maybe (Type' Resolved)
  , lsStream  :: Reference
    -- ^ the part of the compound's stream no operand has been handed yet
  , lsSlots   :: !(Seq OperandSlot)
    -- ^ the operands, left first; a sequence, because a barrier has as many as it
    -- has members and changes one of them at a time ('slotsOf')
  , lsRunning :: !(Maybe Int)
    -- ^ the operand running above this frame; 'Nothing' while the frame is
    -- forcing 'lsStream'
  , lsRound   :: ![Int]
    -- ^ the operands still to be started, or still to be handed the current
    -- cell, in order
  , lsCell    :: !(Maybe (Maybe Reference))
    -- ^ the cell this round hands out: 'Nothing' before the first event,
    -- @Just (Just e)@ the event @e@, @Just Nothing@ the end of the stream
  , lsTurn    :: !(Maybe Turn)
    -- ^ whose turn it is in this round: 'Nothing' while the cell is being
    -- handed out ('nextTurn')
  , lsAsking  :: !(Maybe Turn)
    -- ^ the turn this compound waits for, in the compound it is a side of
    -- ('awaitTurn')
  , lsReached :: !(Maybe Rational)
    -- ^ the instant up to which every deadline has lapsed on every side that
    -- could, before this round or in it: the last event's, then each lapse's
  , lsLeave   :: !(Maybe Leave)
    -- ^ how far the running side can go without coming back here, in a turn that
    -- lets deadlines lapse ('leaveFor')
  , lsTaken   :: !Int
    -- ^ how many events have been handed out
  , lsHead    :: !(Maybe (Reference, Reference))
    -- ^ under an evaluation trace, the event and the rest of the stream while
    -- the frame forces the event, outside every operand ('lockstepReturn')
  , lsBase    :: DynState
    -- ^ the dynamic state the compound was applied under
  , lsEvents  :: Reference
    -- ^ the compound's whole stream, as it was applied ('provisionalAt')
  , lsDropped :: ![(Int, Int)]
    -- ^ an @ROR@'s alternatives dropped because they were breached while
    -- another was still live (NORM-LOG-SPEC N17), each with the number of
    -- events handed out when it was dropped
  , lsHeld    :: ![(Int, Int)]
    -- ^ an @ROR@'s alternatives read as lost when they paused in this round,
    -- while another might still be open, each with the number of its waiting
    -- obligations no longer counted as open ('lockstepPause'); settled at
    -- the end of the round ('readLostAlternatives')
  , lsGroup   :: Maybe BarrierStepFrame
    -- ^ the operands are the members of an @EVERY … ONCE ALL HAVE@, in roll
    -- order, and this is what it knows of them ('groupSettle'). 'lsOp' is
    -- then 'ValRAnd', which is how such a group is lost
  , lsRest    :: !(Maybe Reference)
    -- ^ the gate the running member's stream ends in, in a group: a member
    -- that has finished hands on what follows its last event, so the gate is
    -- then linked to the group's own stream ('linkGate')
  , lsTelling :: !(Maybe Signal)
    -- ^ what the sides of an @UNTIL@'s part are told at the next turn, which is
    -- not the event in hand ('Told')
  , lsAsked :: !(Maybe Rational)
    -- ^ the last day on which the part was told that what has no date is due
  , lsClosing :: !(Maybe Closing)
    -- ^ an @UNTIL@ whose closing act has come
  , lsOver :: !Bool
    -- ^ the part of an @UNTIL@ that this is in has ended, and the event in hand is not
    -- for it: a group's own deadline is not looked at again
  , lsAllLost :: !Bool
    -- ^ an @ROR@ whose every alternative it has not dropped was lost at the
    -- end of its last round ('readLostAlternatives'), read by 'lostIn' when
    -- the @ROR@ waits inside another, so that a chain of nested @ROR@s is
    -- not walked again at every level
  }
  deriving stock Show

-- | A closing act: what follows it, with its environment, and the time and the
-- events that it is applied to.
data Closing = MkClosing
  { closeEnv :: Environment
  , follows  :: Maybe RExpr
  , at       :: Reference
  , after    :: Reference
  , closedBy :: Maybe WHNF
  , how      :: HowEnded
  , asked    :: Bool
    -- ^ what has no date has been told of the last day
  , shownBy  :: Maybe Rational
    -- ^ when the event in hand happened, which is after the last day that it shows is over
  , dayAhead :: Bool
    -- ^ a last day that something follows was still to come, so the part was not over
    -- even if all in it was done
  }
  deriving stock Show

-- | By an act, because its last day is over, or not at all, because that day was over
-- before the part began.
data HowEnded = ByAct | ByDay !Rational | NeverBegan !Rational
  deriving stock Show

lastDayOf :: HowEnded -> Maybe Rational
lastDayOf = \ case { ByDay day -> Just day; _ -> Nothing }

-- | What a side of an @ROR@ did at a deadline, kept for the note that says what its
-- lapse took with it ('rorExitNote'): the obligation's place in the source, who owed
-- it and what, the instant, and the modal.
data RorLapse = MkRorLapse
  { rlSite     :: !(Maybe SrcRange)
  , rlParty    :: !Owing
  , rlAct      :: !Text
  , rlDeadline :: !Rational
  , rlModal    :: !DeonticModal
  }
  deriving stock Show

-- | Who owes an obligation, as far as the run has worked it out ('sayWho').
data Owing
  = OwedBy !Environment !(Expr Resolved)
  | OwedByValue !WHNF
  | OwedByRef !Reference
  deriving stock Show

-- | What one side of an @ROR@ has done: the last time it lapsed unused and so was
-- fulfilled (a permission nobody used, a ban that was kept), and what failed in it, the
-- latest first.
data RorSide = MkRorSide
  { rsUnused :: !(Maybe RorLapse)
  , rsFailed :: ![Failed]
  }
  deriving stock Show

-- | A duty that was missed, or a ban that was broken ('noteFailed').
data Failed = MkFailed
  { fdWhat   :: !RorLapse
  , fdAt     :: !Rational
    -- ^ when the failure took effect
  , fdLest   :: !(Maybe RExpr)
  , fdLedTo  :: !(Maybe Reference)
    -- ^ what @THE DEADLINE@ is in its @LEST@: made for this failure alone, so what has it
    -- was started by it
  , fdAfter  :: !(Maybe Reference)
    -- ^ what @THE DEADLINE@ is where the obligation itself was written
  , fdInside :: ![Int]
    -- ^ the @ROR@s it is in, by 'lsScope'
  }
  deriving stock Show

-- | A run beside the run ('askAlone'), which leaves nothing behind.
data Aside = MkAside
  { asideChanged :: !(IORef [(Reference, Thunk)])
    -- ^ what every thunk it wrote held before, the latest write first ('pokeThunk')
  , asideFailed  :: !(IORef [Failed])
    -- ^ what failed in it, the latest first
  , asideRor     :: !(IORef Bool)
    -- ^ whether an @ROR@ began in it
  , asideTerms   :: ![Int]
    -- ^ the @UNTIL@s and @EXPIRES@s that the side is in, by 'lsGate': what follows the end
    -- of one is not the side's, and does not start ('closePart')
  , asideEnd     :: !(Maybe Reference)
    -- ^ the end of the events that the side is handed: what waits on others is in a run of
    -- its own ('waitsIn')
  }

-- | One operand of a 'LockstepFrame'.
data OperandSlot
  = SlotPending MaybeEvaluated
    -- ^ not started yet
  | SlotRunning
    -- ^ running above the frame
  | SlotPaused PausedOperand
    -- ^ waiting for the next cell of the stream
  | SlotDone WHNF
    -- ^ finished: a verdict, or the residual it left when its stream ended
  | SlotRefused Refusal
    -- ^ an alternative of an @ROR@ that refused, and is held: it takes no more
    -- events, a fulfilled alternative outweighs it at any event, and it is the
    -- answer only if no other alternative is fulfilled (card S1;
    -- 'holdRefusal', 'lockstepSettle')
  deriving stock Show

-- | An operand that waits: the frames it had pushed above the compound's
-- frame, top first, what it waits for, and the dynamic state it had.
data PausedOperand = MkPausedOperand
  { poFrames :: [Frame]
  , poFor    :: WaitsFor
  , poDyn    :: DynState
  }
  deriving stock Show

-- | What a paused operand waits for.
data WaitsFor
  = NextEvent Reference
    -- ^ the next event: the gate it forced ('mintGate')
  | ItsTurn Turn WHNF (Maybe Reference)
    -- ^ its turn with the event it has ('awaitTurn'); the value to go on with
    -- then, and the frame's 'lsRest' as it was
  deriving stock Show

-- | What a side of an in-step compound does next with an event it has been
-- handed (Note [One event, one instant at a time]).
data Turn
  = Lapse !Rational
    -- ^ a deadline that the event has passed lapses, at this instant
  | Act
    -- ^ the event is looked at as an act
  deriving stock (Eq, Show)

-- | The deadlines that one side of an in-step compound can let lapse on its own,
-- because nothing on any other side comes between them.
data Leave = MkLeave
  { before :: !(Maybe Rational)
    -- ^ those before this instant, when another side has something to lapse then
  , watched :: !Bool
    -- ^ an @ROR@ around it has another side open, and has to know when this one
    -- is lost ('lostIn')
  }
  deriving stock Show

-- | What waits for a party's ledger to be known ('WholeParty').
data KeyUse
  = KeyRecipient (Expr Resolved) (Expr Resolved) Environment Bool (Maybe (Expr Resolved)) (Maybe SrcRange)
    -- ^ an @ADVISE@ of this party: the cell, the value and the rest of 'Record0'
  | KeyRead WHNF RecallMode (Maybe SrcRange)
    -- ^ a @RECALL@ of this party's cell
  | KeyOwnRead WHNF RecallMode (Maybe SrcRange)
    -- ^ a @RECALL@ that names nobody, while this party acts
  | KeyOwnWrite WHNF WHNF Environment (Maybe (Expr Resolved)) (Maybe SrcRange)
    -- ^ this party's own @RECORD@: the cell, the value and the rest of 'Record2'
  | KeyBearers [WHNF] ReadWord Rational BearerPattern DeonticModal Resolved ReadBranch (Maybe SrcRange)
    -- ^ the bearers of the norms of the log that the machine has forced and not worked out,
    -- which a read works out before it is answered, one after the other ('readNormForcing')
  | KeyNormRead ReadWord Rational DeonticModal Resolved ReadBranch (Maybe SrcRange)
    -- ^ a read of the norm log that asks about this party: the rest of 'ReadNorm2'.
    -- The party is keyed as the log keys a bearer ('peekBearer'), and nobody is registered
  deriving stock Show

-- | The machine's dynamic state that frames save and restore around a
-- stretch of evaluation, and so that an operand paused between events takes
-- with it: the acting party, the temporal context, the deontic log's
-- re-look scope, and the sibling-read check's operand path, clock and the runs
-- of other contracts it is in ('Host').
data DynState = MkDynState
  { dyParty    :: Maybe WHNF
  , dyTemporal :: TemporalContext
  , dyRelook   :: Maybe [Maybe SrcRange]
  , dyPath     :: OperandPath
  , dyClock    :: Clock
  , dyHosts    :: [Host]
  , dyBehind   :: Int
  , dyMuted    :: Int
    -- ^ 'traceMuted': one more than the compound's own while an operand runs
  }
  deriving stock Show

-- ----------------------------------------------------------------------------
-- The evaluation monad.
--
-- This used to be a defunctionalized free monad ('Machine' as a GADT with a
-- 'Bind' constructor) interpreted into an @ExceptT EvalException (ReaderT
-- EvalState IO)@ stack. That double interpretation dominated evaluation
-- allocation (every machine step allocated GADT nodes, interpreter closures
-- and 'Either' results, and it kept GHC from inlining the primitives).
-- It is now a plain reader-over-IO monad: exceptions are thrown as
-- synchronous IO exceptions ('EvalException' has an 'Exception' instance)
-- and caught at directive boundaries via 'tryEval'.
-- ----------------------------------------------------------------------------

-- | The deliberately wrong writers of the observer test (NORM-LOG-SPEC N6).
-- A differential that can only pass proves nothing, so each of these makes
-- the writer do something an observer must not, and the test that the
-- writer is an observer is shown to fail on it. Never set outside a test.
data NormLogMutant
  = NoMutant
  | MutantOfficial
    -- ^ every fate also appends to the OFFICIAL ledger, where @RECALL@ and
    -- the printed listing see it
  | MutantForce
    -- ^ a norm's party, when it is still an unevaluated expression, is
    -- evaluated when the norm is armed, which the machine does not do
    -- (O1): a party that cannot be evaluated then fails a run that did
    -- not need it
  deriving stock (Eq, Show)

data EvalState =
  MkEvalState
    { moduleUri  :: !NormalizedUri
    , stack      :: !(IORef Stack)
    , supply     :: !(IORef Int)   -- used for uniques and addresses
    , instantSupply :: !(IORef Int)
                                     -- ^ how many instant carriers (@THE TIME OF THE ACTION@, one per
                                     -- guard evaluation) this evaluation has made; the
                                     -- next one's index in 'instantCarrierAddress'
    , traceClock :: !TraceClock
                                     -- ^ the clock of the directive being evaluated: a dated
                                     -- @#TRACE@ (Time Units U4) prints its instants as dates
                                     -- ('instantRenderer'); set per directive by
                                     -- 'L4.EvaluateLazy.nfDirectiveWith'
    , evalTrace  :: !(Maybe (IORef (DList EvalTraceAction)))
    , envLedger  :: !(IORef LedgerStore) -- append-only event store (M0 substrate, M4
                                         -- per-party + official record); always collected
                                         -- (non-optional, unlike evalTrace)
    , parties :: !(IORef Parties)
                                     -- ^ the parties whose ledger has been looked up
                                     -- ('PartyKey')
    , currentParty :: !(IORef (Maybe WHNF))
                                     -- ^ M4: the party whose deontic HENCE/LEST we are
                                     -- currently inside, so a RECORD fired there routes to
                                     -- that party's own ledger. 'Nothing' = no enclosing
                                     -- party (a top-level RECORD), routed to the anonymous
                                     -- own ledger. Set/restored around 'continueWithFollowup'.
    , siblings :: !(IORef SiblingState)
                                     -- ^ smucclaw/l4-ide#1069: the sibling-read check's
                                     -- state (the compound operand the evaluation is in,
                                     -- the contract clock, and every read and write made
                                     -- inside an operand), per directive like the ledger.
                                     -- See 'L4.EvaluateLazy.SiblingReads'.
    , siblingStarts :: !(IORef (IntMap Reference))
                                     -- ^ the time of each compound that started while
                                     -- its time was still a thunk, by scope, until it is
                                     -- found evaluated ('siblingCheck')
    , rorSides :: !(IORef (IntMap (IntMap RorSide)))
                                     -- ^ what an @ROR@ run in step has seen its sides do at a
                                     -- deadline, by the compound's gate and the side's
                                     -- number, for the note that says what a side that
                                     -- lapsed unused took with it ('rorExitNote'). The
                                     -- entries of an @ROR@ go when it is fulfilled, and
                                     -- the rest when the directive ends
    , aside :: !(Maybe Aside)
                                     -- ^ set while a side of an @ROR@ is run on alone, to
                                     -- see how it would end ('askAlone')
    , asideSteps :: !(IORef Int)
                                     -- ^ how many machine steps this directive may still
                                     -- take in such runs ('maximumAsideSteps')
    , asideAllowance :: !Int
                                     -- ^ what 'asideSteps' is at the start of a directive: a
                                     -- tenth where the caller has set any limit on time or
                                     -- memory, the service's on the clock among them, which
                                     -- 'uncharged' cannot give back
    , askSides :: !Bool
                                     -- ^ does anybody read the notes of this evaluation? The
                                     -- step log's do not ('L4.EvaluateLazy.nfDirectiveWith'),
                                     -- and then no side of an @ROR@ is run on alone
    , readsLedger :: Bool
                                     -- ^ does the program read the ledger anywhere? Worked
                                     -- out only when a note on an @ROR@ asks, and True where
                                     -- nobody has looked ('noteUnused')
    , normLog :: !Bool
                                     -- ^ NORM-LOG-SPEC N6: the norm log writer is on for this
                                     -- evaluation ('L4.EvaluateLazy.EvalConfig'); read by
                                     -- the directive driver, which then installs a log that
                                     -- writes fates
    , normLogMutant :: !NormLogMutant
                                     -- ^ TEST ONLY: see 'L4.EvaluateLazy.EvalConfig'
    , normLogForce :: !(Environment -> Expr Resolved -> Eval ())
                                     -- ^ TEST ONLY: evaluates an expression on a stack of
                                     -- its own; what 'MutantForce' calls. Set by the
                                     -- directive driver, which is where 'runConfig' is
    , runBeside :: !(Stack -> Machine Config -> Eval WHNF)
                                     -- ^ runs the machine on a stack of its own: for the
                                     -- parts of a recorded value ('wholeRecord'), and for a
                                     -- side of an @ROR@ ('askAlone'). Set by the directive
                                     -- driver, which is where 'runConfig' is
    , laterParts :: !(IORef (Map.Map Address LaterPart))
                                     -- ^ the parts of recorded values that were not worked
                                     -- out when the record was made ('laterPart')
    , recordedParts :: !(IORef (Set.Set Address))
                                     -- ^ what is of a record's moment, with everything in
                                     -- it: a later record that holds it need not look
    , moment :: !(IORef (Maybe Moment))
                                     -- ^ the moment a part of a recorded value is being
                                     -- worked out as of; 'Nothing' at all other times, when
                                     -- a read is of 'envLedger' ('readStore')
    , afresh :: !(IORef (Map.Map Address Reference))
                                     -- ^ while a part is worked out as of a moment: names
                                     -- that are being worked out now, and are worked out
                                     -- again as of then ('evalRef')
    , sidesClash :: !(IORef Bool)    -- ^ has 'siblingCheck' refused? For 'wholeRecord'
    , operandsInStep :: !Bool
                                     -- ^ smucclaw/l4-ide#1069: run a @RAND@'s operands in
                                     -- step (Note [Operands in step]). 'False' only to
                                     -- compare with the order every @RAND@ had before,
                                     -- one operand over the whole stream and then the
                                     -- other ('L4.EvaluateLazy.EvalConfig').
    , rorInStep :: !Bool
                                     -- ^ NORM-LOG-SPEC N17: with 'operandsInStep', an
                                     -- @ROR@ runs in step too. 'False' only to compare
                                     -- a @RAND@ in step with one run one operand after
                                     -- the other ('L4.EvaluateLazy.EvalConfig').
    , traceMuted :: !(IORef Int)
                                     -- ^ while above 0, 'traceEval' records nothing: an
                                     -- operand of an in-step compound is running, whose
                                     -- frames the trace builder cannot nest (Note
                                     -- [Operands in step]). Saved and restored with the
                                     -- rest of the dynamic state ('DynState').
    , entityInfo :: !EntityInfo    -- type information for constructors/records
    , evalTime   :: !UTCTime
    , temporalContext :: !(IORef TemporalContext)
    , ctxReads   :: !(IORef CtxReads)
      -- ^ temporal-context observations made since entering the innermost
      -- in-flight thunk-force span (T6). Single-threaded within a run
      -- (EvalState is constructed per run); cross-run sharing is handled at
      -- cache-serve time via 'validFor'.
    , tracePolicy :: !TracePolicy  -- controls trace collection and output
    , safeMode   :: !Bool          -- when True, HTTP operations return errors
    , reofferedEvents :: !(IORef (Map Address Reoffered))
      -- ^ the EVENT copies an expiring obligation has re-offered to its
      -- HENCE/LEST continuation, each keyed by its store address and
      -- carrying its 'Reoffered' mark: the latest deadline it has revealed
      -- the expiry of, and how many hand-offs in a row failed to pass it
      -- (see the Contract5 expiry NOTE in 'backwardContractFrame'). The
      -- mark never withholds an event from a layer; it only lets the
      -- machine refuse a chain whose deadlines have stopped advancing,
      -- loudly, instead of walking it forever.
    , notes :: !(IORef (DList Note))
      -- ^ what the run wants REPORTED without failing: a non-fatal note,
      -- appended by 'tellNote', collected per directive (swapped fresh by
      -- 'L4.EvaluateLazy.withFreshLedger', read back into the directive's
      -- result beside the ledger) and printed after the value. The first
      -- occupant is R-X6's early act (EVERY-EACH-QUANTIFIER-SPEC §5.1.2,
      -- 2026-09-16): an act before its window opened is a nullity, and a
      -- silent nullity is how a party loses a deadline it believed it had
      -- met; the second is the empty window a run reveals. Nothing here is
      -- an error: the value stands.
    , unknownSteps :: !(IORef Int)
      -- ^ UNKNOWN-EVALUATION-SPEC §4.5's step counter (C4): negative until a
      -- site of §4.3's table first receives a term in this directive, then
      -- the machine steps still allowed. Reset per directive.
    , armings :: !(IORef Int)
      -- ^ smucclaw/l4-ide#1075: the obligations this directive has armed
      -- ('noteArming'). Reset per directive.
    , closes :: !(IORef Int)
      -- ^ the armed obligations this directive has closed: handed on to a
      -- HENCE or LEST, breached with no LEST ('noteClose'), or thrown away
      -- still waiting when the compound or barrier holding them was decided
      -- ('noteDropped'). @armings - closes@ is the number open: Note [What
      -- the open count counts]. Kept apart from 'armings' so that a missed
      -- close shows as a count that grows with the trace.
    , applications :: !(IORef Int)
      -- ^ the work this directive has done: applications of L4 functions
      -- ('noteApplication') and deontic hand-offs ('noteHandoff'), in one
      -- total. Reset per directive.
    , openLimit :: !(Maybe Int)
      -- ^ the open number: the most obligations a directive may have open
      -- at once ('OpenObligations'), and the most failures one join may
      -- gather ('JoinedBreaches'); 'Nothing' sets no limit
    , applicationLimit :: !(Maybe Int)
      -- ^ the work number: the most function applications and deontic
      -- hand-offs a directive may make, in all ('ClosureApplications');
      -- 'Nothing' sets no limit
    , tracedApplicationLimit :: !(Maybe Int)
      -- ^ the work number for a directive that collects a trace, which
      -- 'withTracedWorkLimit' puts in 'applicationLimit''s place. The same
      -- as 'applicationLimit' unless the configuration says otherwise
      -- ('L4.EvaluateLazy.withTracedWorkNumber')
    , usualApplicationLimit :: !(Maybe (Maybe Int))
      -- ^ while a directive that collects a trace runs under a work number
      -- of its own that is not the usual one ('withTracedWorkLimit'), the
      -- usual one, which its stop's message names; 'Nothing' otherwise
    , budgetRules :: [(SrcRange, Text)]
      -- ^ the module's own definitions, each with its name: what a budget
      -- that goes over names its site by ('budgetSite'). Lazy, so it is
      -- built only for a directive that goes over. Empty where the caller
      -- has no module ('runEvalAction').
    , runStopped :: !(IORef (Maybe (Budget, Maybe SrcRange)))
      -- ^ set when a directive goes over the opt-in time or memory limit,
      -- which stops the run (ruling L2): the limit, and that directive.
      -- Every later directive is refused ('runStoppedAt'). The caller's
      -- ('EvalConfig.runStop') where it gives one, so that it spans every
      -- module of the run, imports included; otherwise this module's own.
    , earlyWork :: !Bool
      -- ^ a time that a trace's events are to be put in order by is being worked
      -- out before any event of the trace runs ('whileWorkingOutEarly'): an
      -- effect on the outside world, a ledger write and a ledger read are not
      -- made then ('refuseWhileWorkingOutEarly'), because the run may never
      -- reach the event that time belongs to, and the ledger is not yet what it
      -- will be when it does. 'False' everywhere else
    , directiveLimits :: !(Maybe DirectiveLimits)
      -- ^ the time and memory limits on each directive (@--eval-timeout@,
      -- @--max-eval-memory-mb@, and @--max-memory-mb@ of @l4 prove@, @l4 lts@ and @l4 explore@); 'Nothing'
      -- when none is set, and then 'tickLimits' costs one field read per step
    , limitClock :: !(IORef LimitClock)
      -- ^ where this directive's time and allocation started, and how many
      -- steps until 'tickLimits' next reads them. Reset per directive.
    , displaySteps :: !(IORef Int)
      -- ^ the display pass's own step budget (LED, 2026-10-24): negative
      -- while no ledger row is being forced for display, then the machine
      -- steps the current row may still take. Started and stopped per row
      -- by 'L4.EvaluateLazy.nfDirectiveWith'; running out raises
      -- 'DisplayBudgetExhausted', which that pass catches for the row.
    , unknownReached :: !(IORef [Term])
      -- ^ every input, or field of one, that reached a §4.3 site in this
      -- directive, first first: what a directive that runs out of steps is
      -- Stuck on (§8 step 3). Reset per directive.
    , deonticLog :: !(Maybe DeonticLog)
      -- ^ LTS-VISUALISER §4.3 (P2b): the deontic step log, OPTIONAL and off
      -- by default exactly as 'evalTrace' is (ruling R5, §8). 'Nothing' means
      -- no call site computes anything; 'L4.EvaluateLazy.captureDeonticSteps'
      -- installs one for the duration of a directive.
    , presume :: !Bool
      -- ^ T4's presumption switch (TYPICALLY-ONE-BEHAVIOUR-SPEC.md §5): when
      -- False, a @TYPICALLY@ default is not used where a value can be
      -- supplied, so an absent input is absent with no default. Read by the
      -- JSON decoder for the REQUEST's decode only ('requestRecord'); discharge
      -- reads the same flag from the 'EvalConfig'.
    , requestRecord :: !(Maybe Text)
      -- ^ The record type the request's arguments are decoded into, when the
      -- evaluation has a request ('L4.Presumption.requestRecordName'). A
      -- decode at that type is the request's: the switch above reaches it, and
      -- its defaults are reported as the request's. Any other decode is the
      -- rules' own: it always fills its defaults, because no request can
      -- supply them (T4b).
    , presumableDefs :: !(Map Unique Presumed)
      -- ^ The module-level 0-ary definitions that ARE a default: a section
      -- binder's @TYPICALLY@, which 'L4.Discharge' turns into a definition,
      -- and any default a caller filled at the root. Static for the run.
      -- 'evalDecide' registers each one's reference in 'presumable'.
    , writtenThunks :: !(IORef (Map.Map Address (IORef Thunk, IntSet.IntSet)))
                                     -- ^ NORM-LOG-SPEC N18: the thunks whose
                                     -- force made, or was served, a ledger
                                     -- write inside an @ROR@'s alternative, with
                                     -- the writes' serials, by address: the
                                     -- module too, because each module's
                                     -- addresses count from 0 ('noteReach');
                                     -- per directive
    , readThunks :: !(IORef (Map.Map Address (IORef Thunk, Map.Map LedgerReadKey (Maybe SrcRange))))
                                     -- ^ legalese/l4-ide#1264: the thunks whose
                                     -- force made, or was served, a ledger
                                     -- read, with each read and where its
                                     -- @RECALL@ is, by address as
                                     -- 'writtenThunks' is ('noteReach' shows
                                     -- a later serve of the value to the check
                                     -- on two sides); per directive
    , presumable :: !(IORef (IntMap (IORef Thunk, Presumed)))
      -- ^ References whose first force means a default took effect. Filled
      -- by 'evalDecide' (from 'presumableDefs') and by the JSON decoder (a
      -- field it filled from its @DECLARE@); drained by 'evalRef', which
      -- reports each one once, in 'presumed', the first time it is forced.
      --
      -- Keyed by the address's number, and confirmed by the reference's own
      -- pointer: an address is unique only within the run that minted it, and
      -- a reference from another run (the service's cached import environment
      -- holds the main module's compile-time references, numbered like this
      -- run's) must never match. 'snapshotRef' re-registers a copy it makes.
      -- Each run gets its own registry ('L4.EvaluateLazy' builds a fresh
      -- 'EvalState' per evaluation), so concurrent requests share none of it.
      --
      -- Known gap: a reader that peeks at a thunk without 'evalRef' ('peekWHNF',
      -- 'peekNF', 'peekName') sees a decoder-filled default, which is a value
      -- from birth, without reporting it. The peeks feed only the deontic log and
      -- a note's wording: the answer forces an event's party and action.
    , recordDefaults :: Map Unique (Map Text (Expr Resolved))
      -- ^ Each record type's field defaults, keyed by the type's 'Unique' and
      -- then by field name, from the @DECLARE@s of the evaluated module and of
      -- whatever modules the caller passed beside it. The JSON decoder fills an
      -- absent field from here (T1b). Static for the run, and deliberately
      -- lazy: only a run that decodes JSON pays for walking the modules.
    , recordOwners :: Map Unique Text
      -- ^ How a decode the rules make names a record type that is declared
      -- under a section heading in the evaluated module: the type's declared
      -- name behind its headings, spelled and quoted as the owner of a @WITH@
      -- default is ('presumedOwner'), keyed by the type's 'Unique'. It is what
      -- @JSONDECODE T: path@ in @presumed@ names, whatever spelling the decode
      -- site used for the type. A type declared at the top of the module, or
      -- in an imported module, is not here and is named as the site spelled it
      -- (decision O6, assumed: the headings of an imported module do not
      -- reach the evaluator). Static for the run, and lazy like 'recordDefaults'.
    , presumed :: !(IORef PresumedLog)
      -- ^ The defaults that took effect during this directive, in the order
      -- they were forced: W8's \"took its default\" event. Per directive,
      -- like 'notes' (swapped fresh by 'L4.EvaluateLazy.withFreshLedger').
    , answerInJust :: !Bool        -- see 'L4.EvaluateLazy.EvalConfig'
    , readWholeAnswer :: !Bool     -- see 'L4.EvaluateLazy.EvalConfig'
    , maxFrameDepth :: !Int        -- see 'maximumFrameDepth'
    , tracePostprocessor :: [EvalTraceAction] -> EvalTrace  -- see 'L4.EvaluateLazy.EvalConfig'
    }

-- | 'EvalState.presumed': the events in the order forced, and the ones seen,
-- so that a repeat is dropped without rescanning the list.
data PresumedLog = MkPresumedLog
  { events :: !(DList (Presumed, Reference))
    -- ^ Each default with the reference whose force reported it, so that its
    -- value can be read when the directive ends ('peekNF': a default is a thunk
    -- when it is registered, and has its value only once it has been forced).
  , seen   :: !(Set PresumedKey)
  }

emptyPresumedLog :: PresumedLog
emptyPresumedLog = MkPresumedLog mempty Set.empty

presumedEvents :: PresumedLog -> [(Presumed, Reference)]
presumedEvents l = DList.toList l.events

-- | How the owner of a default reads in a @presumed@ entry: the way L4 writes
-- the name in source ('L4.Print.quoteIfNeeded'), so that an entry can be split
-- back into its parts and two different names do not print alike. A name
-- behind the headings it is declared under is spelled as L4 spells a qualified
-- name in an ambiguity error and when it prints source: each part that L4
-- would write in backticks has them, so a heading with a space or a dot
-- (@Part 1. Fees@) stays one part. A name with no heading in front of it is
-- quoted the same way, so a top-level rule called @Pricing.scaled@ prints as
-- @`Pricing.scaled`@ and not as the rule @scaled@ under @§ Pricing@.
-- Two declarations with the same name under the same sections print the same
-- entry: the entry names the sections, not the file, so the same name in two
-- imported files shares one, and a @WHERE@ or @LET@ local, which is named
-- bare, shares one with a top-level rule of that name.
-- Assumed, not ruled: card O6 (ruled 2026-10-11) says the headings are named,
-- and not how they are quoted.
presumedOwner :: RawName -> Text
presumedOwner = \ case
  q@QualifiedName{} -> prettyLayout q
  other             -> quoteIfNeeded (rawNameToText other)

-- | Report a default that took effect ('EvalState.presumed'), once.
tellPresumed :: Presumed -> Reference -> Eval ()
tellPresumed p rf = do
  psRef <- asks (.presumed)
  liftIO $ modifyIORef' psRef \ l ->
    let key = presumedKey p
    in if key `Set.member` l.seen
         then l
         else MkPresumedLog (l.events `DList.snoc` (p, rf)) (Set.insert key l.seen)

-- | Take the defaults reported since an earlier reading of the log back out
-- of it, and mark each one a default again ('registerPresumable'), so that
-- the next force of the same reference reports it: 'notePresumedForce' runs
-- on every force ('evalRef'), an evaluated reference included. The log only
-- grows ('tellPresumed'), so what was reported since is what follows that
-- reading, and the registry is left as it stood at that reading for those
-- references. For a caller that forced defaults for something it then does
-- not show (Time Units U4: an edge of a dated trace left in days,
-- 'L4.EvaluateLazy.nfDirectiveWith').
takeBackPresumed :: PresumedLog -> Eval ()
takeBackPresumed before = do
  psRef <- asks (.presumed)
  after <- liftIO (readIORef psRef)
  liftIO (writeIORef psRef before)
  for_ (drop (length (presumedEvents before)) (presumedEvents after)) \ (p, rf) ->
    registerPresumable rf p

-- | Mark a reference as a default, so that forcing it reports one.
registerPresumable :: Reference -> Presumed -> Eval ()
registerPresumable rf p = do
  pRef <- asks (.presumable)
  liftIO $ modifyIORef' pRef (IntMap.insert (addressNumber rf.address) (rf.pointer, p))

-- | The default a reference was registered as, if it is one not yet forced.
-- The pointer comparison is what makes a number from another run harmless.
lookupPresumable :: Reference -> Eval (Maybe Presumed)
lookupPresumable rf = do
  m <- readEvalRef (.presumable)
  pure $ case IntMap.lookup (addressNumber rf.address) m of
    Just (ptr, p) | ptr == rf.pointer -> Just p
    _                                 -> Nothing

addressNumber :: Address -> Int
addressNumber (MkAddress _ i) = i

-- | W8: if this reference is a default nobody has forced yet, record that in
-- the trace, as the event 'TookDefault'. Called by the machine immediately
-- before it records the force itself ('SetRef'), which is what puts the event
-- in the trace of whatever needed the value (Note [Defaults in the trace]).
--
-- It only looks: the log ('notePresumedForce') is updated by 'evalRef' as
-- the force happens, and both see the same registry and the same log, so the
-- trace has an event for exactly the defaults the log lists. With tracing off
-- this costs one read of the trace switch.
traceDefaultForce :: Reference -> Eval ()
traceDefaultForce rf = do
  tracing <- isJust <$> asks (.evalTrace)
  when tracing $
    lookupPresumable rf >>= traverse_ \ p -> do
      -- once per default, as in the log: a pinned copy of a default
      -- ('snapshotRef') is another reference to the same one
      l <- readEvalRef (.presumed)
      unless (presumedKey p `Set.member` l.seen) $
        traceEval (TookDefault p rf)

-- | Called on every force ('evalRef'): if the reference is a default nobody
-- has forced yet, report it. The map is empty for almost every run, and the
-- 'IntMap.null' test is all such a run pays.
notePresumedForce :: Reference -> Eval ()
notePresumedForce rf = do
  pRef <- asks (.presumable)
  m <- liftIO (readIORef pRef)
  unless (IntMap.null m) $
    for_ (IntMap.lookup (addressNumber rf.address) m) \ (ptr, p) ->
      when (ptr == rf.pointer) do
        liftIO $ modifyIORef' pRef (IntMap.delete (addressNumber rf.address))
        tellPresumed p rf

-- | NORM-LOG-SPEC N18: remember a thunk whose force made, or was served,
-- ledger writes inside an @ROR@'s alternative. A written force is cached as a
-- plain 'WHNF', so without this a later evaluation served its value would
-- leave no trace of having reached the writes.
registerWritten :: Reference -> IntSet.IntSet -> Eval ()
registerWritten rf writes = do
  wRef <- asks (.writtenThunks)
  liftIO $ modifyIORef' wRef (Map.insert rf.address (rf.pointer, writes))

-- | A thunk whose latest force saw no tracked write: it was re-forced under
-- another temporal context, and what it was registered with is stale.
forgetWritten :: Reference -> Eval ()
forgetWritten rf = do
  -- the pointer comparison 'lookupWritten' makes: an address is unique only
  -- within the run that made it
  known <- lookupWritten rf
  for_ known \ _ -> do
    wRef <- asks (.writtenThunks)
    liftIO (modifyIORef' wRef (Map.delete rf.address))

lookupWritten :: Reference -> Eval (Maybe IntSet.IntSet)
lookupWritten rf = do
  m <- readEvalRef (.writtenThunks)
  pure $ case Map.lookup rf.address m of
    Just (ptr, writes) | ptr == rf.pointer -> Just writes
    _                                      -> Nothing

-- | legalese/l4-ide#1264: remember a thunk that holds a ledger read and is
-- cached as a plain 'WHNF', which has no fingerprint to keep the reads on:
-- a force that also wrote (never re-forced, so that the write fires once), or
-- one that only used such a thunk. A thunk cached as a 'WHNFWhen' keeps its
-- reads in its fingerprint ('crLedgerReads'), and its serve sites show them.
-- Either way a value served from its cache makes no read of its own, and the
-- check on two sides sees reads only when they are made, so without this a
-- name's second use on the other side of a @RAND@ or @ROR@ was never checked.
registerRead :: Reference -> Map.Map LedgerReadKey (Maybe SrcRange) -> Eval ()
registerRead rf rds = do
  rRef <- asks (.readThunks)
  liftIO $ modifyIORef' rRef (Map.insert rf.address (rf.pointer, rds))

-- | The 'UpdateThunk' arm's use of 'registerRead': a force that ends as a plain
-- 'WHNF' and made, or was served, ledger reads.
registerReads :: Reference -> CtxReads -> Eval ()
registerReads rf mine = unless (Map.null mine.crLedgerReads) (registerRead rf mine.crLedgerReads)

-- | The reads a plain-'WHNF' thunk was registered with. The pointer
-- comparison is the one 'lookupWritten' makes: an address is unique only
-- within the run that made it.
lookupRead :: Reference -> Eval (Maybe (Map.Map LedgerReadKey (Maybe SrcRange)))
lookupRead rf = do
  m <- readEvalRef (.readThunks)
  pure $ case Map.lookup rf.address m of
    Just (ptr, rds) | ptr == rf.pointer -> Just rds
    _                                   -> Nothing

-- | A ledger read as the check on two sides keys it.
readKeyOf :: LedgerKey -> Text -> Bool -> LedgerReadKey
readKeyOf key cell readAll = (case key of { OfficialKey -> Nothing; OwnKey p -> Just p }, cell, readAll)

-- | Show the check on two sides the reads a served value stands for, as the
-- operand now evaluating, so that a use served from the cache is checked as
-- the @RECALL@ written in its place would be (legalese/l4-ide#1264). Reads
-- are logged as they are made, in 'finishRead'; this is the same check, with
-- the same place, for a read that is not made again because nothing it saw
-- has changed. A key is the first one that was made: of two reads of one
-- cell in a value, the place named in a refusal is the earlier one's.
replayReads :: Map.Map LedgerReadKey (Maybe SrcRange) -> Eval ()
replayReads rds = unless (Map.null rds) do
  store <- readEvalRef (.envLedger)
  for_ (Map.toList rds) \ ((owner, cell, readAll), site) ->
    siblingCheck (checkRead (maybe OfficialKey OwnKey owner) cell readAll (skippedAt store) site)

-- | Called where 'evalRef' serves a value it already has: if that value came
-- with ledger writes, the operand evaluating now has reached them (N18), and
-- so has any thunk it is forcing. The maps ('writtenThunks', 'readThunks') are
-- empty for almost every run, and the 'Map.null' tests are all such a run pays.
-- What is worked out as of an earlier 'Moment' reaches nothing now.
noteReach :: Reference -> Eval ()
noteReach rf = readEvalRef (.moment) >>= \ case
  Just _  -> pure ()
  Nothing -> noteReachNow rf

noteReachNow :: Reference -> Eval ()
noteReachNow rf = do
  m <- readEvalRef (.writtenThunks)
  unless (Map.null m) $
    lookupWritten rf >>= traverse_ \ writes -> do
      path <- currentOperand
      store <- asks (.envLedger)
      before <- liftIO (readIORef store)
      liftIO (modifyIORef' store (storeReach path writes))
      siblings <- asks (.siblings)
      liftIO (modifyIORef' siblings traceHere)
      -- N18 (CURTAINCALL): a reach from a side that was not dropped brings a
      -- hidden record back
      st <- readEvalRef (.siblings)
      when (inCompound st && not (IntMap.null before.hidden)) do
        after <- liftIO (readIORef store)
        let back = [ viewKey party cell
                   | (party, cell) <- IntMap.elems (IntMap.difference (IntMap.restrictKeys before.hidden writes) after.hidden) ]
        unless (null back) $
          siblingCheck (registerChange Returned st.ssClock back)
      noteCtxRead noReads {crWrites = writes}
  -- legalese/l4-ide#1264: and if it came with ledger reads (a plain 'WHNF'
  -- that holds some: the others are shown at their serve sites), the operand
  -- evaluating now has made them again
  rm <- readEvalRef (.readThunks)
  unless (Map.null rm) $
    lookupRead rf >>= traverse_ \ rds -> do
      replayReads rds
      noteCtxRead noReads {crLedgerReads = rds}

-- | A note the run reports beside a directive's value ('EvalState.notes').
-- Plain text: rendered where it is raised, from what the machine has in
-- hand at that point ('peekNF' for a party).
newtype Note = MkNote Text
  deriving stock (Show, Eq, Generic)
  deriving anyclass NFData

-- | Report something without failing (see 'EvalState.notes'). A note is
-- reported ONCE per directive: raising the same sentence again — the same
-- party, act and instants — adds nothing a reader can use, and a @LEST@
-- chain that re-arms the same empty window a thousand times before the
-- stall guard refuses it ('stalledChainRefusal') would otherwise print the
-- note a thousand times beside the refusal (adversarial pass of
-- 2026-09-16, F4: 1001 copies, 354 KB). The key is the SENTENCE, which
-- names the party, the act pattern and the instants — not the obligation
-- that raised it, nor the event. So two obligations that render the same
-- sentence share one note: the two operands of a @RAND@ with one party,
-- act and window, two members of an @EVERY@ roll that names one party
-- twice, or two events at one stamp on one obligation (round 2, R2-2). A
-- reader is told the fact once; the count is not carried. Keying on the
-- raising frame instead would bring F4's thousand copies back, since the
-- re-armed window is a fresh frame each time; keying on the source
-- position would separate the @RAND@ case only. Whether multiplicity
-- belongs in the note is a ruling, not taken here.
tellNote :: Text -> Eval ()
tellNote t = do
  notesRef <- asks (.notes)
  liftIO $ modifyIORef' notesRef \ ns ->
    if MkNote t `elem` DList.toList ns then ns else ns `DList.snoc` MkNote t

-- | How this directive prints an instant on its contract's clock: a number,
-- or, on a dated trace (Time Units U4), a date with its weekday
-- ('L4.Instant.renderInstant'). A NUMBER @EVALTRACE@ evaluated inside a
-- dated @#TRACE@'s contract would have its instants printed as dates too:
-- the clock is the directive's, not the inner trace's.
instantRenderer :: Eval (Rational -> Text)
instantRenderer = renderInstant <$> asks (.traceClock)

data Stack =
  MkStack
    { size   :: !Int
    , frames :: [Frame]
    }
  deriving stock (Generic, Show)

emptyStack :: Stack
emptyStack = MkStack 0 []

newtype Eval a = MkEval (EvalState -> IO a)
  deriving (Functor, Applicative, Monad, MonadReader EvalState, MonadIO)
    via ReaderT EvalState IO

-- | What a part of a recorded value is worked out as of: the ledgers and their version,
-- who was acting, and the temporal context ('wholeRecord').
data Moment = MkMoment
  { ledger  :: !LedgerStore
  , version :: !Int
  , party   :: !(Maybe WHNF)
  , context :: !TemporalContext
  , record  :: !Text          -- ^ the record, as a message names it
  , inSide  :: !Bool          -- ^ did a side of a compound make it?
  }
  deriving stock Show

-- | A part of a recorded value that was not worked out when the record was made.
data LaterPart
  = AsOf Reference Moment
  | Fails EvalException

-- | Where the evaluation was when it went back to a 'Moment'.
data Return = MkReturn
  { rtMoment  :: !(Maybe Moment)
  , rtParty   :: !(Maybe WHNF)
  , rtContext :: !TemporalContext
  , rtPath    :: !OperandPath
  , rtClock   :: !Clock
  , rtHosts   :: ![Host]
  , rtAfresh  :: !(Map.Map Address Reference)
  }
  deriving stock Show

-- | The historical name of the evaluation monad; the machine code below is
-- written against this alias.
type Machine = Eval

-- | Run an evaluation. An exception that is not an 'EvalException' (a time or
-- allocation limit, a cancelled thread, a Haskell crash) leaves the frame
-- stack as it was, because only 'raiseException' unwinds it; so the frames
-- still on it are unwound here, and a thunk whose force was interrupted gets
-- its blackhole mark back ('unwindFrame'). Thunks of imported modules outlived
-- the run, and a mark left on one made the next run on the same thread report
-- an infinite loop (smucclaw/l4-ide#1020). A directive now forces a copy of
-- them ('L4.EvaluateLazy.forEachDirectiveFreshHeap', smucclaw/l4-ide#1116), so
-- the mark lands on a copy; the unwinding stays for a force that reaches a heap
-- some other way, such as 'L4.EvaluateLazy.evalExprForLedgerWithEnv'.
--
-- The unwinding is uninterruptible, so a second exception cannot cut it
-- short, and it is cheap for the same reason: one walk over the frame list,
-- touching only the frames that restore state, with no trace entry and no
-- write to the stack per frame.
-- It also runs with the allocation counter lifted. After an allocation limit
-- is hit, the RTS re-arms it with a grace of about 100 KB and raises again
-- for every further 100 KB; the unwinding allocates, those raises wait for the
-- end of the mask, and they would land outside whatever catches the limit
-- (a dropped connection, where the limit should have been a 500). The counter
-- is put back as it was, so what the caller reads from it is unchanged.
runEval :: EvalState -> Eval a -> IO a
runEval s (MkEval f) = f s `catch` \(e :: SomeException) -> do
  case fromException e of
    Just (_ :: EvalException) -> pure ()
    Nothing -> uninterruptibleMask_ do
      counter <- getAllocationCounter
      setAllocationCounter maxBound
      frames <- (.frames) <$> readIORef s.stack
      writeIORef s.stack emptyStack
      let MkEval unwind = traverse_ unwindFrame frames in unwind s
      setAllocationCounter counter
  throwIO e

-- | Catch evaluation exceptions (used at directive boundaries).
tryEval :: Eval a -> Eval (Either EvalException a)
tryEval (MkEval f) = MkEval \s -> Control.Exception.try (f s)

nextSupply :: Eval Int
nextSupply = do
  supplyRef <- asks (.supply)
  liftIO do
    i <- readIORef supplyRef
    writeIORef supplyRef $! i + 1
    pure i

newUnique :: Eval Unique
newUnique = do
  i <- nextSupply
  u <- asks (.moduleUri)
  pure (MkUnique 'e' i u)

newAddress :: Eval Address
newAddress = do
  i <- nextSupply
  u <- asks (.moduleUri)
  pure (MkAddress u i)

traceEval :: EvalTraceAction -> Eval ()
traceEval ta = do
  mtr <- asks (.evalTrace)
  case mtr of
    Nothing -> pure ()
    Just tr -> do
      mref <- asks (.traceMuted)
      liftIO do
        muted <- readIORef mref
        when (muted == 0) (modifyIORef' tr (`DList.snoc` ta))

-----------------------------------------------------------------------------
-- The deontic step log (LTS-VISUALISER §4.3, amended by §4.9; P2b).
--
-- Modelled on 'traceEval': an optional IORef in the reader env, newest-last.
-- Every call site goes through 'whenDeonticLog', so with the log off the
-- machine computes nothing for it; what it does do is carry state it never
-- reads — a lazy 'NormKey' through the contract frames, @ev'reoffered@ past
-- @Contract5@ (the only frame that consults it), @ev'relooked@ (always
-- 'False' when off) beside it, a @pending@ step (always 'Nothing' when off)
-- on 'ResolvePartyFrame', and a 'False' on every 'RestoreCurrentParty'
-- frame. The types are in "L4.EvaluateLazy.DeonticStep".
-----------------------------------------------------------------------------

-- | Run a log-side action only when the log is on. The action receives the
-- log so it can also bump the counters the key needs.
whenDeonticLog :: (DeonticLog -> Eval ()) -> Eval ()
whenDeonticLog k = asks (.deonticLog) >>= maybe (pure ()) k

-- | Append a step to the log, if there is one. The write; the read is
-- 'L4.EvaluateLazy.captureDeonticSteps'.
tellDeonticStep :: DeonticStep -> Eval ()
tellDeonticStep step = whenDeonticLog \ l -> logStep l step

logStep :: DeonticLog -> DeonticStep -> Eval ()
logStep = logStepAt currentOperand

-- | 'logStep' with where to ask for the operand path the step's fates are
-- tagged with (N18), for a step that is logged from somewhere else than where
-- it was decided: a compound's join ('joinedStep'). Asked only when a fate is
-- written.
logStepAt :: Eval OperandPath -> DeonticLog -> DeonticStep -> Eval ()
logStepAt askPath l step = do
  when l.dlKeepSteps do
    own <- inOwnRun step.dsOutcome
    liftIO (modifyIORef' l.dlSteps (`DList.snoc` step {dsOwn = own}))
  when l.dlWriteFates do
    -- a step that writes no fate (a look, such as the Waiting step a norm logs
    -- when its events run out) has nothing to put the waiting 'Armed' rows
    -- before, so it does not walk them: an EVERY of N members traced with no
    -- events logs N such steps, and each walked all N (review of P1, cost)
    case fatesOfStep step of
      []    -> pure ()
      fates -> do
        flushArmed l
        path <- askPath
        for_ fates (tellFate . writtenOn path)

-- | Was this step taken by the run that the directive asks for, and not by one
-- whose answer that run needs ('dsOwn')? Then nothing on the stack waits for a
-- value: there are only the compounds the run is in, what is put back after
-- them, and the 'Contract11' that an act taken leaves behind.
--
-- A declared @BREACH@ is a value, and its step is logged where it is evaluated,
-- which is before it is given the time and the events. So there the wait for the
-- contract itself comes first on the stack.
--
-- Once the answer is known, what is still worked out is worked out to print it,
-- and no step of that is the run's own ('dlAnswered').
inOwnRun :: StepOutcome -> Eval Bool
inOwnRun outcome = do
  stack <- liftIO . readIORef =<< asks (.stack)
  answered <- maybe (pure False) (liftIO . readIORef . (.dlAnswered)) =<< asks (.deonticLog)
  pure $ not answered && all goesOn case outcome of
    Breached _ -> asContract (dropWhile goesOn stack.frames)
    _          -> stack.frames
  where
    goesOn f = passesOnFrame f || case f of
      Lockstep {}                   -> True
      ContractFrame RBinOp1 {}      -> True
      ContractFrame RBinOp2 {}      -> True
      _                             -> restoresTemporal f
    asContract = \ case
      ContractFrame Handoff {} : fs -> asContract (dropWhile goesOn fs)
      App1 {} : fs                  -> fs
      App1Operand {} : fs           -> fs
      fs                            -> fs

-- | NORM-LOG-SPEC N1/N13: a norm met its event stream, and nothing has
-- happened to it yet. If its arming clock has been forced the entry is
-- written now; if not (a root norm's clock is forced at its first event, and
-- the writer never forces) it waits in 'dlPendingArmed' for 'flushArmed'.
--
-- @handoff@ is the stamp of the event that revealed the hand-off which armed
-- the norm, when one did (N3, review of P1 W2): the norm took effect at the
-- hand-off clock and was seen on that event, which for a @LEST@ is later.
tellArmed :: DeonticLog -> NormKey -> Reference -> Maybe Rational -> Eval ()
tellArmed l norm time handoff = unless (norm.nkAside || norm.nkPower) do
  at <- peekClock time
  -- N18: the path is taken where the norm is armed, not where a waiting row
  -- is written, which may be while another operand runs
  path <- currentOperand
  case at of
    Just _  -> flushArmed l >> tellFate (writtenOn path (armedEntry norm at handoff))
    Nothing -> liftIO (modifyIORef' l.dlPendingArmed ((norm, time, handoff, path) :))

-- | Write the pending 'Armed' entries whose clock has been forced since,
-- oldest first, and keep the rest. The list is held newest first, so arming a
-- norm is constant time (review of P1, cost).
flushArmed :: DeonticLog -> Eval ()
flushArmed l = do
  pending <- liftIO (readIORef l.dlPendingArmed)
  -- nothing is rebuilt unless some clock has been forced since
  ready <- anyClockForced pending
  when ready do
    liftIO (writeIORef l.dlPendingArmed [])
    results <- for (reverse pending) \ (norm, time, handoff, path) -> do
      at <- peekClock time
      case at of
        Just _  -> Nothing <$ tellFate (writtenOn path (armedEntry norm at handoff))
        Nothing -> pure (Just (norm, time, handoff, path))
    liftIO (modifyIORef' l.dlPendingArmed (reverse (catMaybes results) <>))

-- | Has any of the waiting rows' clocks been forced? Peeks, allocates nothing
-- that outlives the walk.
anyClockForced :: [(NormKey, Reference, Maybe Rational, [(Int, Int)])] -> Eval Bool
anyClockForced = go
  where
    go [] = pure False
    go ((_, time, _, _) : rest) = do
      at <- peekClock time
      case at of
        Just _  -> pure True
        Nothing -> go rest

-- | At the end of a directive: write what is still pending with the clock
-- as far as it is known, which for a norm that never saw an event is 'Nothing'.
flushArmedFinal :: DeonticLog -> Eval ()
flushArmedFinal l = do
  flushArmed l
  pending <- liftIO (readIORef l.dlPendingArmed)
  liftIO (writeIORef l.dlPendingArmed [])
  for_ (reverse pending) \ (norm, _, handoff, path) -> tellFate (writtenOn path (armedEntry norm Nothing handoff))
  when l.dlWriteFates (completeBearers l)

-- | What one norm's entries know of its party, every one of them says: an entry written
-- before the machine had worked the party out (the armed one, as a rule) is given the party
-- that a later entry of the same norm carries, so that the listing names the party once, and
-- not once as written and once as the party it is. The run's own entries only, as the
-- reads see them. A norm that no entry knows the party of stays as it was.
completeBearers :: DeonticLog -> Eval ()
completeBearers l = do
  start <- liftIO (readIORef l.dlRunStart)
  parties <- liftIO (readIORef l.dlParties)
  learned <- Map.fromList . catMaybes <$> traverse (\ (key, v) -> fmap ((,) key . KnownBearer) <$> peekBearer v) (Map.toList parties)
  store <- asks (.envLedger)
  liftIO $ modifyIORef' store \ s ->
    let (before, run) = splitAt start (toList s.normLedger)
        keyOf r = (r.nrSite, r.nrActivation)
        known = Map.union learned $ Map.fromListWith (\ _ old -> old)
          [ (keyOf r, b) | Fate e <- run, Just r <- [e.neNorm], b@(KnownBearer _) <- [e.neBearer] ]
        unknown = \ case { KnownBearer _ -> False; WrittenBearer _ -> True; UnknownBearer -> True; NobodyBearer -> False }
        fill = \ case
          Fate e -> Fate e
            { neBearer = case e.neNorm >>= (`Map.lookup` known) . keyOf of
                Just b | unknown e.neBearer -> b
                _                           -> e.neBearer
            , neOrigin = fmap (\ o -> case Map.lookup (keyOf o.noParent) known of
                Just b | unknown o.noParentBearer -> o {noParentBearer = b}
                _                                 -> o) e.neOrigin }
          other -> other
    in if Map.null known then s else s { normLedger = DList.fromList (before <> map fill run) }

-- | The operand path the machine is on now: which operands of which
-- compounds, innermost first (the sibling-read check's 'ssPath', which
-- every compound opens and restores as it runs its operands, in step or one
-- after the other). N18 tags every ledger entry with it.
currentOperand :: Eval OperandPath
currentOperand = do
  st <- readEvalRef (.siblings)
  pure $! st.ssPath

writtenOn :: OperandPath -> NormEntry -> NormEntry
writtenOn path e = e {neOperand = path}

-- | Append a fate to the norm ledger (NORM-LOG-SPEC N5). Unlike a drafter's
-- write it does not poison the force span ('noteLedgerWrite') and does not
-- refuse under an unknown: the writer is an observer, and a fate is written
-- exactly where the machine has already decided it, so re-forcing a thunk
-- never re-writes one.
tellFate :: NormEntry -> Eval ()
tellFate e = do
  -- an entry written inside an operand is a write to the norm log, which a
  -- read on a sibling may or may not have seen ('checkNormWrite'); the cell is
  -- the entry's action, which is what a read matches a norm by. The check
  -- comes first, so an entry that is refused is not in the log
  -- (a compound's outcome has no action: it is a write that a read of any of the
  -- norms inside the compound can depend on, so it is filed under 'joinCell')
  -- the instant from which a read can see the entry is the instant it was observed:
  -- the reader counts an entry from the first event that showed it, and never from the
  -- instant it took effect (a failure took effect at its deadline and was shown by a
  -- later event; a read at the deadline does not see it, and is not decided by it)
  let seen = e.neObserved
  case e.neActionHead of
    Just cell -> siblingCheck (checkNormWrite (e.neFate == FateArmed) (isNothing e.neOrigin) False False cell seen e.neEffective Nothing)
    Nothing | NormRead.isJoinOutcome e.neFate ->
      -- the fulfilment of an @ROR@ run in step settled a choice (it carries the instant of the
      -- event that showed it) and dropped a side, which four words leave out from then on
      siblingCheckWith True (checkNormWrite False False (case e.neFate of { FateJoinedBreached _ -> True; _ -> False }) (e.neFate == FateJoinedFulfilled JoinOr && isJust e.neObserved) joinCell seen e.neEffective Nothing)
    Nothing -> pure ()
  store <- asks (.envLedger)
  liftIO (modifyIORef' store (storeAppendNorm e))
  -- the deliberately wrong writer of the observer test: it also writes where
  -- a drafter's read and the printed listing can see it
  mutant <- asks (.normLogMutant)
  when (mutant == MutantOfficial) do
    now <- asks (.evalTime)
    here <- getTemporalContext
    let prov = MkProvenance {party = "", source = "COMMIT", txTime = now, vtFrom = Nothing, writeCtx = here, operand = e.neOperand, serial = -1}
    liftIO (modifyIORef' store (storeAppendOfficial (Assign ["norm log"] (ValNumber 1) prov)))

-- | A lifecycle with its parent link replaced. A constructor call, because
-- a record update on @origin@ is ambiguous: 'CheckTiming' and 'Presumed' have
-- a field of that name too.
withOrigin :: Lifecycle -> Maybe Reference -> Lifecycle
withOrigin lc o = MkLifecycle {standing = lc.standing, join = lc.join, deadline = lc.deadline, armed = lc.armed, origin = o}

-- | N8: register the norm a hand-off hands off from, and return the
-- reference the continuation's environment binds ('lifecycleOriginUnique').
-- 'Nothing' unless the norm log writer is on.
handoffOrigin :: NormKey -> OriginBranch -> Maybe Rational -> Eval (Maybe Reference)
handoffOrigin norm = registerOrigin (normBearerOf norm) norm

-- | The same for an @EVERY@ join, which has no party: a bare @BREACH@ under
-- a barrier names nobody (N7 rule 2).
handoffOriginJoin :: NormKey -> OriginBranch -> Maybe Rational -> Eval (Maybe Reference)
handoffOriginJoin = registerOrigin NobodyBearer

-- | The key a hand-off's carrier holds: the log's epoch above the 40th bit
-- and the entry's number below. A continuation shared from another evaluation
-- carries another epoch, and 'decodeOrigin' refuses it (review of P1, W1).
originKey :: DeonticLog -> Int -> Rational
originKey l n = fromIntegral l.dlEpoch * 1099511627776 + fromIntegral n

registerOrigin :: NormBearer -> NormKey -> OriginBranch -> Maybe Rational -> Eval (Maybe Reference)
registerOrigin bearer norm branch observed = asks (.deonticLog) >>= \ case
  Just l | l.dlWriteFates ->
    Just <$> newCarrier l MkNormOrigin
      { noParent = normRefOf norm, noParentModal = norm.nkModal
      , noParentBearer = bearer, noBranch = branch } observed
  _ -> pure Nothing

-- | Register a parent link, with the stamp of the event that revealed the
-- hand-off, and make the reference a continuation's environment binds for it.
newCarrier :: DeonticLog -> NormOrigin -> Maybe Rational -> Eval Reference
newCarrier l origin observed = do
  n <- liftIO (atomicModifyIORef' l.dlOrigins \ m -> let k = Map.size m in (Map.insert k (origin, observed) m, k))
  -- Not 'allocateValue': that takes the next address from the evaluation's
  -- supply, and every printed party key that holds an unforced field names
  -- its address, so a writer that allocated would change what a ledger
  -- listing prints (found by the forced-on jl4-test run on
  -- ok/every/run-lifecycle-values.l4). A negative address cannot clash.
  uri <- asks (.moduleUri)
  address <- maybe (userException (UserError "the norm log made more parent-link carriers than an evaluation can number")) pure
    (originCarrierAddress n)
  pointer <- liftIO (newIORef (WHNF (ValNumber (originKey l n))))
  pure (MkReference (MkAddress uri address) pointer)

-- | The environment a residual obligation keeps when its events run out. The
-- parent link stays, because the residual descends from the same hand-off
-- wherever it is armed again; the stamp of the event that revealed the
-- hand-off does not, because it is an instant of the trace the hand-off
-- happened in. Armed again in another trace, the norm is seen where it is
-- armed, and not at an instant that trace may not have: a norm a @LEST@
-- armed at 3, revealed at 5, and re-traced from 9 was written effective 9 and
-- observed 5 ('NormLogSpec' "W2b"). Unchanged when the writer is off, or when
-- no hand-off armed the norm.
withoutHandoffStamp :: Environment -> Eval Environment
withoutHandoffStamp env = asks (.deonticLog) >>= \ case
  Just l | l.dlWriteFates, Just carrier <- Map.lookup lifecycleOriginUnique env ->
    decodeOrigin l carrier >>= \ case
      Just (origin, Just _) -> do
        carrier' <- newCarrier l origin Nothing
        pure (Map.insert lifecycleOriginUnique carrier' env)
      _ -> pure env
  _ -> pure env

-- | The reference @THE TIME OF THE ACTION@ reads inside a guard: the stamp of the event
-- being matched, already evaluated. Like the norm log's parent link, it takes
-- no address from the evaluation's supply, because every printed party key
-- that holds an unforced field names its address, and a guard that does not
-- mention @THE TIME OF THE ACTION@ must print what it printed before. The address is the
-- next of the instant carriers' half of the negative 32-bit range, counted per
-- evaluation, so nothing that keys on an address can mistake it for another
-- reference of the same evaluation ('instantCarrierAddress' says why).
instantCarrier :: WHNF -> Eval Reference
instantCarrier = carrierOf . WHNF

-- | 'instantCarrier', for a value that is not worked out yet.
carrierOf :: Thunk -> Eval Reference
carrierOf thunk = do
  uri <- asks (.moduleUri)
  counter <- asks (.instantSupply)
  k <- liftIO (atomicModifyIORef' counter \ c -> (c + 1, c))
  address <- maybe (userException (UserError "an evaluation read THE TIME OF THE ACTION in more guards than it can number")) pure
    (instantCarrierAddress k)
  pointer <- liftIO (newIORef thunk)
  pure (MkReference (MkAddress uri address) pointer)

-- | The origin a continuation's environment carries, if the writer is on and
-- a hand-off bound one ('lifecycleOriginUnique').
originFromEnv :: DeonticLog -> Environment -> Eval (Maybe NormOrigin)
originFromEnv l env = fmap fst <$> handoffFromEnv l env

-- | The same with the stamp of the event that revealed the hand-off.
handoffFromEnv :: DeonticLog -> Environment -> Eval (Maybe (NormOrigin, Maybe Rational))
handoffFromEnv l env = maybe (pure Nothing) (decodeOrigin l) (Map.lookup lifecycleOriginUnique env)

-- | Read a carrier back. A key made by another evaluation's log (a residual
-- defined in an imported module is shared between directives, and carries
-- the key its first evaluation made) is dropped, not looked up: the number
-- it holds means something else in this log's table (review of P1, W1).
decodeOrigin :: DeonticLog -> Reference -> Eval (Maybe (NormOrigin, Maybe Rational))
decodeOrigin l rf = peekWHNF rf >>= \ case
  Just (ValNumber k)
    | let (e, n) = truncate k `quotRem` (1099511627776 :: Integer)
    , e == fromIntegral l.dlEpoch -> liftIO (Map.lookup (fromIntegral n) <$> readIORef l.dlOrigins)
  _ -> pure Nothing

-- | N7 rule 2: a declared @BREACH@ about to be stamped remembers the
-- hand-off that reached it, until 'tellBreached' reads it. Set when the
-- continuation has evaluated to the breach and nothing can run between that
-- and the stamping, so no other operand's hand-off can intervene.
setBreachOrigin :: Maybe Reference -> Eval ()
setBreachOrigin mref = whenDeonticLog \ l -> when l.dlWriteFates do
  origin <- maybe (pure Nothing) (decodeOrigin l) mref
  liftIO (writeIORef l.dlBreachOrigin (fst <$> origin))

-- | Write the fate of a declared @BREACH@ each time a continuation reaches
-- it (N7 rule 1), with the instants SEESAW stamped on it. Peeks and never
-- forces.
tellBreached :: ReasonForBreach Reference -> Maybe Rational -> Maybe Rational -> Eval ()
tellBreached reason effective observed = whenDeonticLog \ l -> when l.dlWriteFates do
  -- a norm armed before this breach was reached, whose clock the stamping
  -- has just forced, is written first (review of P1, W4)
  flushArmed l
  summary <- breachSummary reason
  origin <- liftIO (atomicModifyIORef' l.dlBreachOrigin \ o -> (Nothing, o))
  let named = case drop summary.bsAnchor summary.bsFailures of
        DeclaredSummary n _ _ : _ -> n
        _                       -> NobodyNamed
  path <- currentOperand
  tellFate (writtenOn path (breachedEntry origin named effective observed))

-- | Log a step that ROUTES control (a 'Matched' or 'Expired'), filling in
-- §4.9's join progress from the norm's membership: a barrier member's
-- 'ToHence' satisfies one arm (and bumps the arm count), a fork member's
-- continuation runs on its own. The join's own release is NOT recorded here;
-- see 'JoinProgress'.
tellRoutedStep :: NormKey -> DS.Branch -> DeonticStep -> Eval ()
tellRoutedStep norm branch step = whenDeonticLog \ l -> do
  progress <- case (norm.nkMember, branch) of
    (Just m, ToHence) | isBarrier m.moJoin -> do
      n <- liftIO (bumpCounter l.dlJoinDone m.moJoinSite)
      pure (Just (MemberSatisfied n m.moTotal))
    (Just m, b) | m.moJoin == Fork, b /= ToBreach ->
      pure (Just (ForkContinued m.moIndex m.moTotal))
    _ -> pure Nothing
  logStep l step {dsNorm = Just norm, dsJoin = progress}

-- | Increment a per-key counter and return the new count (from 1).
bumpCounter :: Ord k => IORef (Map k Int) -> k -> IO Int
bumpCounter counter k = atomicModifyIORef' counter \ m ->
  let n = Map.findWithDefault 0 k m + 1 in (Map.insert k n m, n)

-- | Read a reference WITHOUT forcing it. The log must never change what the
-- machine evaluates, so anything it reports about an unforced thunk is
-- 'Nothing'.
peekWHNF :: Reference -> Eval (Maybe WHNF)
peekWHNF rf = liftIO (readIORef rf.pointer) >>= pure . \ case
  WHNF v            -> Just v
  WHNFWhen _ v _ _  -> Just v
  Unevaluated {}    -> Nothing

-- | Card S2 of the Semantics Rulings bench (2026-12-15), condition 1: a
-- compound's breach is provisional when it could still grow, that is when an
-- operand is still open or was itself provisional (@candidate@), and no
-- event of the stream is later than the breach's effective instant, which
-- is CSL's test for a potential verdict as the ruling's record cites it. Nor
-- is it provisional when everything that could still fail stands at a clock
-- later than that instant ('Span'): then it is the rest of a contract that an
-- earlier call ran past it ('ValHeld'), and this call's stream need not hold a
-- later event. The
-- mark is conservative: an open operand that cannot fail at that instant
-- still marks it. A breach that came to light after it took effect was
-- revealed by a later event, so it is settled without reading the stream.
-- The stream is read without forcing anything. At a compound's combination
-- every operand has run to the end of the stream, so the cells and the
-- stamps an operand looked at are evaluated; where a breach value meets a
-- further stream, the cells may not be. A stamp nobody evaluated counts as
-- not later, so the answer errs towards provisional (assumed, not ruled).
provisionalAt :: Maybe Span -> Bool -> ReasonForBreach Reference -> Eval (ReasonForBreach Reference)
provisionalAt mspan candidate reason = do
  let blame = breachBlame reason
  p <- case (candidate, breachEffective blame, breachObserved blame) of
    (True, Just e, Just o) | o <= e -> not <$> maybe (pure False) (pastBy e) mspan
    _ -> pure False
  pure (withProvisional p reason)
  where
    pastBy e (MkSpan clocks events) = do
      stand <- traverse peekWHNF clocks
      if not (null stand) && and [ case c of { Just (ValNumber t) -> t > e; _ -> False } | c <- stand ]
        then pure True
        else anyStampAfter e events

-- | Has the breach's instant passed, so that no failure still to come can
-- share it ('provisionalAt')? The span is the time and the events of the
-- compound that reads the breach.
settledBy :: Maybe Span -> ReasonForBreach Reference -> Eval Bool
settledBy mspan r = not . isProvisional <$> provisionalAt mspan True r

-- | An in-step compound's own time and events, for 'provisionalAt'.
lockstepSpan :: LockstepFrame -> Maybe Span
lockstepSpan ls = Just (MkSpan ls.lsClocks ls.lsEvents)

-- | The clocks a compound's operands start from: the time it is given, and
-- for a duty that an earlier run left waiting in it the clock that run left it
-- at, which that time may be later than ('ResumeDuty').
startClocks :: Reference -> [MaybeEvaluated] -> [Reference]
startClocks time operands = time : concat [ clocksIn v | Right v <- operands ]

-- | The clock each obligation left waiting in a value stands at.
clocksIn :: WHNF -> [Reference]
clocksIn = \ case
  ValObligation env _ _ _ _ _ _ -> maybeToList (Map.lookup lifecycleClockUnique env)
  ValROp _ _ l r                -> concat [ clocksIn v | Right v <- [l, r] ]
  ValHeld _ whole               -> clocksIn whole
  ValGroup _ grp              -> concatMap clocksIn grp.left
  _                             -> []

-- | The span as the operands see it that have run and can still fail, those
-- that wait and those whose breach is provisional. What is left waiting in one
-- stands at clocks of its own. With nothing left waiting in it, one that is
-- open stands where the compound started, and one that is provisional has seen
-- no later event, which a late start does not make up for: only an event can.
standingAt :: [WHNF] -> Maybe Span -> Maybe Span
standingAt operands = fmap \ s -> s {spanClocks = maybe [] concat (traverse (clocksOf s) operands)}
  where
    clocksOf s v = case clocksIn v of
      [] | ValBreached r <- shownValue v, isProvisional r -> Nothing
         | otherwise -> Just s.spanClocks
      clocks -> Just clocks

-- | Does an evaluated event of a stream carry a stamp later than @e@? Read
-- without forcing anything, and stops at the first such event.
anyStampAfter :: Rational -> Reference -> Eval Bool
anyStampAfter e = go
  where
    go r = peekWHNF r >>= \ case
      Just (ValCons ev rest) -> do
        later <- peekWHNF ev >>= \ case
          Just (ValEvent _ _ tr) -> peekWHNF tr >>= \ case
            Just (ValNumber t) -> pure (t > e)
            _                  -> pure False
          _ -> pure False
        if later then pure True else go rest
      _ -> pure False

-- | Is this value a duty: an obligation, a compound of duties, a group, or what
-- one has come to (fulfilled, breached, or held with what still runs)? A name
-- that stands for one is a step of a contract ('evalRef', the @UpdateThunk@
-- arm of 'backward').
isDutyValue :: WHNF -> Bool
isDutyValue = \ case
  ValObligation {} -> True
  ValROp {}        -> True
  ValQuantified {} -> True
  ValFulfilled     -> True
  ValBreached {}   -> True
  ValHeld {}       -> True
  ValGroup {}      -> True
  _                -> False

-- | Is an operand's value still open: neither fulfilled nor breached?
stillOpen :: WHNF -> Bool
stillOpen v = case shownValue v of
  ValFulfilled  -> False
  ValBreached _ -> False
  _             -> True

-- | Does anything in a compound's value still wait for an event? Unlike
-- 'stillOpen' this looks past the answer: a breached @RAND@'s other side may
-- be waiting still, and a 'ValHeld' is only built when something is.
stillRuns :: WHNF -> Bool
stillRuns = \ case
  ValFulfilled      -> False
  ValBreached _     -> False
  ValROp _ _ l r    -> either (const True) stillRuns l || either (const True) stillRuns r
  _                 -> True

-- | A compound's answer, with the compound itself beside it when something in
-- it still runs ('ValHeld'), so that applying the answer to more events goes
-- on with everything one run over all the events would have gone on with:
-- card S2 of the Semantics Rulings bench, option A ("failures revealed later
-- still join its list"), across calls as within one (legalese/l4-ide#1260).
-- The breach is not needed to go on: worked out again from the operands it
-- comes out the same, because later events only add later failures.
--
-- An answer that is a waiting barrier stays the group ('ValGroup'), because
-- there is a case in which the answer is what goes on ('ResumeHeld').
heldBeside :: WHNF -> WHNF -> WHNF
heldBeside answer whole
  | stillRuns whole = ValHeld kept whole
  | otherwise       = shownValue answer
  where
    kept = case answer of
      ValHeld shown _ -> shown
      _               -> answer

-- | Where the clock of the run that left this compound stood when its events
-- ended ('lifecycleClockUnique'). Every obligation left waiting in it keeps the
-- same one, unless a call that started late and took no event left a duty of an
-- earlier call beside a new one; the first that is found will do for what is
-- asked here.
--
-- 'Left' in a compound that has since been handed off to as another rule's
-- continuation ('rearmed'), 'Right' in one that only goes on.
clockLeft :: WHNF -> Maybe (Either Reference Reference)
clockLeft = \ case
  ValObligation env _ _ _ _ _ _ -> (Right <$> Map.lookup lifecycleClockUnique env) <|> (Left <$> Map.lookup lifecyclePausedUnique env)
  ValROp _ _ l r                -> listToMaybe (mapMaybe clockLeft [ v | Right v <- [l, r] ])
  ValHeld _ whole               -> clockLeft whole
  ValGroup _ grp              -> (Left <$> grp.paused) <|> listToMaybe (mapMaybe clockLeft grp.left)
  _                             -> Nothing

-- | Is this start before the clock an earlier run stopped at?
startsBefore :: WHNF -> WHNF -> Bool
startsBefore (ValNumber start) (ValNumber ended) = start < ended
startsBefore _ _                                 = False

-- | A run cannot go on from before the point the contract has reached: the
-- events up to there have been taken, and which duties are left, and since
-- when, is what they made it. The ruling on a later start
-- (legalese/l4-ide#1273) does not speak of this one (assumed, not ruled).
--
-- Nor can a call that starts at a date go on from one that counted in plain
-- numbers: its deadlines would be dates in the first years of the calendar. The
-- machine cannot tell such a number from a day's, so on a dated trace it
-- refuses a clock before about the year 1000 for a start after it. Both can be
-- before it, in a run in plain numbers that a guard of the trace makes.
checkResumption :: WHNF -> WHNF -> Eval ()
checkResumption start ended = do
  traceClock <- asks (.traceClock)
  case (start, ended) of
    (ValNumber t, ValNumber n) | traceClock == DatedClock, t >= 365000, n < 365000 -> userException $ UserError $ Text.unwords
      [ "This contract goes on from an earlier call that counted in plain numbers and ended at " <> prettyRatio n <> ", and this trace counts in dates."
      , "Write the dates of the earlier call with DATE_SERIAL." ]
    _ -> pure ()
  when (startsBefore start ended) do
    inst <- instantRenderer
    let at = \ case { ValNumber t -> inst t; v -> prettyLayout v }
    userException $ UserError $ Text.unwords
      [ "This contract goes on from an earlier call that ended at " <> at ended <> ", and it cannot start again at " <> at start <> ", which is before that."
      , "Start it at " <> at ended <> " or later: its deadlines stay where they are." ]

-- | Does this anchor name an instant of the calendar or the trace, and not
-- a position in the life of an obligation?
namesInstant :: Anchor Resolved -> Bool
namesInstant = \ case
  AnchorAt _ e -> namesNoLifecycle e
  _            -> False

-- | Is this expression free of positions in the life of an obligation? A date
-- worked out from THE ARMING is no date of its own.
namesNoLifecycle :: Expr Resolved -> Bool
namesNoLifecycle e = null [ () | Lifecycle {} <- Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved))) e ]

-- | An obligation meets its stream: at the time it is given, its first clock
-- unless an earlier run left it waiting, when its clock is where that run's
-- stood. The time it is given is what the logs and the sibling-read check see.
armObligation :: Reference -> Reference -> Reference -> WHNF -> Machine Config
armObligation time clock events = \ case
  ValObligation env0 party act opens due followup lest -> do
    -- what an earlier run that left this obligation waiting said about it
    -- ('leaveResidual') is this obligation's alone: its HENCE and LEST
    -- are evaluated in 'env', and must not take it for their own
    let env   = foldr Map.delete env0 [lifecycleResumedUnique, lifecycleArmedUnique, lifecycleClockUnique, lifecyclePausedUnique, lifecycleFixedDueUnique, lifecycleFixedOpenUnique, lifecycleActorUnique, lifecycleKeptUnique]
        armed = Map.findWithDefault time lifecycleArmedUnique env0
    -- P2b: this is the ENTRY into the obligation's site — the activation
    -- the step log's key counts. Lazy when the log is off.
    norm <- armNormKey (isJust (endsPart followup) || isNotice followup) (isCount lest || isLate followup) env0 party act
    fixed <- fixedLeft env0
    noteHandoff (rangeOf act)
    noteArming act
    -- NORM-LOG-SPEC N1/N13: the norm has met its stream and nothing has
    -- happened to it; the entry an "outstanding" read is made through
    whenDeonticLog \ l -> when (l.dlWriteFates && Map.notMember lifecycleKeptUnique env0) do
      handoff <- handoffFromEnv l env
      tellArmed l norm time (handoff >>= snd)
      -- the wrong writer of 'MutantForce': evaluate a party nothing
      -- has asked for yet
      forcing <- asks (.normLogMutant)
      when (forcing == MutantForce) do
        hook <- asks (.normLogForce)
        for_ (either Just (const Nothing) party) (hook env)
    -- smucclaw/l4-ide#1069: the sibling-read check's clock is the arming
    -- time until an event is taken
    noteClock time
    -- this is the arming point: the clock now is what THE ARMING will
    -- name in this obligation's continuation (R-Q7B), so keep it —
    -- 'time' itself advances with every scrutinised event; no event has
    -- been taken from the stream yet. An obligation an earlier run left
    -- waiting was armed then, and not now ('leaveResidual')
    pushFrame (ContractFrame (Contract1 ScrutinizeEvents {seen = 0, env = withOwnArming armed env, time = clock, ..}))
    continueRef events
  v -> internalException $ RuntimeTypeError $
    "expected an obligation to arm but found: " <> prettyLayout v

-- | Does a breach carry card S2's provisional mark?
isProvisional :: ReasonForBreach a -> Bool
isProvisional r = (breachBlame r).provisional

-- P2b: an 'RBinOp2' reduction, logged as a 'Joined' step. The compound
-- is not a norm instance, so the step carries no key (see 'dsNorm').
--
-- The note carries what the norm log's entry for the compound needs
-- (review of P1, W3): which application of which compound this is, the
-- hand-off that armed it, and, for a breach, SEESAW's two instants.
joinedStep :: Int -> Environment -> RBinOp -> JoinResult -> (Maybe Rational, Maybe Rational) -> Maybe Side -> Bool -> Eval ()
joinedStep scope env op result (effective, observed) winner tieBreak = whenDeonticLog \ l -> do
  (entry, origin) <- if l.dlWriteFates
    then (,) <$> liftIO (Map.lookup scope <$> readIORef l.dlCompounds) <*> originFromEnv l env
    else pure (Nothing, Nothing)
  let site = (\ (self, _, _) -> self) <$> entry
      enclosing = maybe [] (\ (_, encl, _) -> encl) entry
  -- N18: the compound's own entry belongs outside the compound. The path is
  -- the one it started on, because the join of a compound whose operands run
  -- one after the other is logged while the machine is still on an operand
  logStepAt (maybe currentOperand (\ (_, _, started) -> pure started) entry) l MkDeonticStep
    { dsOwn = True, dsClock = Nothing, dsEvent = Nothing, dsScrutiny = NoEvent, dsNorm = Nothing
    , dsOutcome = Joined op MkJoinNote
        { jnResult = result, jnRef = site, jnOrigin = origin, jnEnclosing = enclosing
        , jnEffective = if l.dlWriteFates then effective else Nothing
        , jnObserved = if l.dlWriteFates then observed else Nothing
        , jnWinner = winner, jnTieBreak = tieBreak }
    , dsJoin = Nothing, dsEffective = Nothing, dsObserved = Nothing }

-- | The contract clock held in a reference, if it has been forced.
peekClock :: Reference -> Eval (Maybe Rational)
peekClock rf = peekWHNF rf >>= \ case
  Just (ValNumber t) -> pure (Just t)
  Just v             -> Nothing <$ datedClockGuard "a clock the machine peeked at" v
  Nothing            -> pure Nothing

-- | The stamp of an event, if it has been worked out.
peekStamp :: Reference -> Eval (Maybe Rational)
peekStamp e = peekWHNF e >>= \ case
  Just (ValEvent _ _ t) -> peekClock t
  _                     -> pure Nothing

-- | The refusal for an event of a dated trace written after one that is later,
-- or before the trace's start: 'Nothing' when the stamp is no earlier than the
-- clock it follows. The machine, the check after the run
-- ('L4.EvaluateLazy.datedOrderRefusal') and @l4 explore --from-trace@ all ask
-- it, so that they refuse the same events in the same words.
outOfDateOrderRefusal :: Rational -> Rational -> Maybe Text
outOfDateOrderRefusal stamp clockAt
  | stamp < clockAt = Just (outOfDateOrder stamp clockAt)
  | otherwise = Nothing

-- | The refusal of a dated trace's event written after a later one (Time
-- Units U4): its stamp, and the clock it falls before. Raised where an
-- obligation looks at the event (@Contract4@), and, for an event no
-- obligation looks at, by the check of the whole list after the run
-- ('L4.EvaluateLazy.datedOrderRefusal').
--
-- A stamp before the year 1000 is no contract's date: it is almost always
-- an @EVENT@ built outside the trace with a small number as its time, which
-- a dated trace reads as a day serial, so the refusal says how to write it.
outOfDateOrder :: Rational -> Rational -> Text
outOfDateOrder stamp clockAt =
  "This #TRACE's events must be written in date order: an event at "
  <> renderInstant DatedClock stamp <> " is written after "
  <> renderInstant DatedClock clockAt <> ", the trace's start or an event before it."
  <> (if stamp < firstPlausibleDay
        then " An event this early is usually an EVENT built outside the #TRACE with a number as its time,"
             <> " which a #TRACE that starts at a date reads as a day number: write that time as DATE_SERIAL (YMD year month day)."
        else "")
  where
    firstPlausibleDay = fromInteger (dayNumberFromDay (Time.fromGregorian 1000 1 1))

-- | Time Units U4 (D5a): on a dated trace every clock and every stamp inside
-- the machine is a day serial, because the trace's start, stamps and
-- WAITUNTILs are lowered where the trace is built ('contractToEvalDirective').
-- A DATE or DATETIME found where a clock should be means a stamp escaped
-- that lowering on a trace already recognised as dated, and the sites that
-- skip a clock that is not a number would otherwise print a wrong answer
-- with no error; so on a dated directive it is refused loudly. It cannot
-- catch a LOST marker: a trace whose start the checker did not mark is a
-- number trace here, and the guard does nothing (the corpus goldens are the
-- signal for that; see 'L4.Instant.isDatedStart'). On a number trace this
-- does nothing, and those sites skip it exactly as before.
datedClockGuard :: Text -> WHNF -> Eval ()
datedClockGuard site v = do
  clock <- asks (.traceClock)
  let isDate = case v of
        ValDate _       -> True
        ValDateTime _ _ -> True
        _               -> False
  when (clock == DatedClock && isDate) $
    internalException $ RuntimeTypeError $
      site <> " is a date, not a day serial, on a #TRACE that starts at a DATE:"
      <> " the trace was not lowered to day serials where it was built (Time Units U4)."
      <> " This is a defect in L4, not in the program."

-- | The event at the head of a stream, when it is a copy RE-OFFERED to a
-- continuation (Contract5's expiry: the event that revealed a missed
-- deadline, or a kept SHANT's discharge) — its party, action and stamp.
-- Peeked, never forced: a re-offered copy is allocated as a value, so a head
-- that is still a thunk is not one.
revealingEvent :: Reference -> Eval (Maybe (Reference, Reference, Rational))
revealingEvent evs = peekWHNF evs >>= \ case
  Just (ValCons hd _) -> isReoffered hd >>= \ case
    Nothing -> pure Nothing
    Just _  -> peekWHNF hd >>= \ case
      Just (ValEvent p a tR) -> fmap (p, a,) <$> peekClock tR
      _                      -> pure Nothing
  _ -> pure Nothing

-- | A breach whose declared failures have no timing yet, given one (SEESAW,
-- spec §6.1.2). When nothing in it had a timing — one @BREACH@, naming one
-- party or a list — every entry now took effect at the one instant, so
-- every entry is decisive; otherwise the decisive entries stay as they were.
restamp :: Timing Reference -> ReasonForBreach Reference -> ReasonForBreach Reference
restamp t reason = breachOf $
  if allUntimed then filled {alsoDecisive = filter (/= anchorIndex filled) [0 .. length (blameList filled) - 1]}
  else filled
  where
    blame = breachBlame reason
    filled = fillDeclaredTiming t blame
    allUntimed = all (isNothing . failureTiming) (blameList blame)

-- | A breach's two instants along its operand tree (SEESAW rule 2): the
-- effective instant of its anchor, and the earliest observation among its
-- decisive failures. What a compound's or a barrier's own norm log entry
-- carries.
breachInstants :: ReasonForBreach a -> (Maybe Rational, Maybe Rational)
breachInstants r = let b = breachBlame r in (breachEffective b, breachObserved b)

-- | A fulfilment carries no time (NORM-LOG-SPEC 6.2, N1: not built).
noInstants :: (Maybe Rational, Maybe Rational)
noInstants = (Nothing, Nothing)

-- | The action of a forced action reference, if forced.
peekAction :: Reference -> Eval (Maybe Text)
peekAction rf = fmap prettyLayout <$> peekWHNF rf

-- | The action of a forced action reference printed from its normal form, if every
-- field of it has been forced too: what 'peekWholeNF' reads, without forcing anything.
peekActionNF :: Reference -> Eval (Maybe Text)
peekActionNF rf = peekWHNF rf >>= \ case
  Nothing -> pure Nothing
  Just w  -> fmap prettyLayout <$> peekWholeNFWithin actionPartsLimit w

-- | How many parts of an action the log reads to write it by its values: some thousands,
-- as a list of a few thousand numbers is read, and a value that shares itself is not
-- walked to the end (legalese/l4-ide#1436).
actionPartsLimit :: Int
actionPartsLimit = 20_000

-- | A forced value read through to normal form WITHOUT forcing anything:
-- every reference under it is peeked, and the answer is 'Nothing' as soon
-- as one is still a thunk. This is what lets the log carry a party in the
-- form the list compares bearers by ('peekName') while keeping to the
-- rule that it never changes what the machine evaluates. The depth cutoff
-- mirrors 'nfAux''s: a cyclic value would otherwise loop.
--
-- Not 'peekNF', which is the partial reading a diagnostic's wording wants
-- (an unevaluated part prints as @…@); this one is all-or-nothing, because
-- a name with an @…@ in it compares equal to nothing.
peekWholeNF :: WHNF -> Eval (Maybe (Value NF))
peekWholeNF = go maximumStackSize
  where
    go d v
      | d < 0     = pure Nothing
      | otherwise = sequenceA <$> traverse (field d) v
    field d rf = peekWHNF rf >>= \ case
      Nothing -> pure Nothing
      Just w  -> fmap MkNF <$> go (d - 1) w

-- | 'peekWholeNF' that looks at no more than this many parts of the value and answers
-- 'Nothing' past it, which is the safe answer (the caller then has the printed text with
-- a heap address, and says so). A value that shares itself, a pair of two equal references
-- nested 25 deep, is 25 parts in memory and 2^25 for a walk that keeps no memory of what it
-- has seen, which is all this one is; an action can hold a list or a record, where a party
-- is small (legalese/l4-ide#1436).
peekWholeNFWithin :: Int -> WHNF -> Eval (Maybe (Value NF))
peekWholeNFWithin budget w0 = do
  left <- liftIO (newIORef budget)
  let go d v
        | d < 0     = pure Nothing
        | otherwise = do
            n <- liftIO (atomicModifyIORef' left \ k -> (k - 1, k))
            if n <= 0 then pure Nothing else sequenceA <$> traverse (field d) v
      field d rf = peekWHNF rf >>= \ case
        Nothing -> pure Nothing
        Just w  -> fmap MkNF <$> go (d - 1) w
  go maximumStackSize w0

-- | The party as "L4.Lts.Marking" renders a live norm's bearer: the
-- 'prettyLayout' of its @Value NF@, so that a step's 'nkBearerName' and a
-- 'LiveNorm''s @lnBearer@ compare by equality. 'Nothing' unless every
-- field has been forced; see 'peekWholeNF'.
peekName :: WHNF -> Eval (Maybe Text)
peekName v = fmap prettyLayout <$> peekWholeNF v

-- | The text the norm log keeps for a party that is a norm's bearer: the party's
-- 'partyKey' (the key of its ledger), made from the whole value, so that a party has
-- one text however it was reached. 'Nothing' unless every field has been forced, and
-- never a text that holds a heap address; peeks, never forces. 'wholeParty' makes the
-- text a read asks about the same way.
peekBearer :: WHNF -> Eval (Maybe Text)
peekBearer v = fmap partyKey <$> peekWholeNF v

-- | The event key for a scrutiny, from the pieces the frame holds. The
-- stamp is always in hand (it is what the deadline was compared with);
-- the party is passed when the frame holds it forced, and is then keyed
-- as the ledger keys it and, if its fields are forced too, named as the
-- list names it.
eventKeyAt :: Rational -> Maybe WHNF -> Reference -> Eval EventKey
eventKeyAt stamp mParty actRef = do
  action <- peekAction actRef
  actionNF <- peekActionNF actRef
  name <- maybe (pure Nothing) peekName mParty
  pure MkEventKey
    { ekStamp = stamp, ekParty = partyKeyWHNF <$> mParty, ekPartyName = name, ekAction = action, ekActionNF = actionNF }

-- | The scrutiny an event-bearing step reports (§4.4): a re-offered event's
-- second look is always 'Reoffered'; otherwise the site says. The arguments
-- are the frame's @ev'reoffered@ — the mark a re-offered copy carries, or
-- 'Nothing' for a fresh event (spec §5.2.1; the mark's payload is the
-- machine's business, and the log reads only whether there is one) — and
-- its @ev'relooked@, the state layer's mark ('relookAt'; R6\/S3). Either
-- makes the look a second one.
scrutinyOf :: Maybe mark -> Bool -> Scrutiny -> Scrutiny
scrutinyOf reoffered relooked s = if isJust reoffered || relooked then Reoffered else s

-- | The state layer's re-offer mark, read at 'Contract1' for the event just
-- taken off the stream (R6\/S3, 2026-09-19; 'DeonticLog.dlMemberLooks'), with the
-- log on: a look is a re-look iff a barrier's member has looked at the cell
-- ('memberLooked') and the machine is inside the hand-off to that barrier's
-- state-layer @LEST@ ('dlRelookScope'). Peeks nothing; the address is the
-- reference's own.
relookAt :: Reference -> Eval Bool
relookAt e = asks (.deonticLog) >>= \ case
  Nothing -> pure False
  Just l  -> liftIO do
    scope <- readIORef l.dlRelookScope
    looks <- readIORef l.dlMemberLooks
    pure (any (\ j -> Set.member (j, e.address) looks) scope)

-- | A member of a barrier looks at the event its barrier has handed out: say so
-- under its join, for 'relookAt'. One that does not look, because the event comes
-- after the group's deadline ('lookAt'), says nothing.
memberLooked :: NormKey -> Machine ()
memberLooked norm = asks (.deonticLog) >>= traverse_ \ l -> case norm.nkMember of
  Just m | isBarrier m.moJoin -> runningCompound >>= traverse_ \ ls ->
    for_ (join ls.lsCell) \ e -> liftIO (modifyIORef' l.dlMemberLooks (Set.insert (m.moJoinSite, e.address)))
  _ -> pure ()

-- | The nearest compound on the stack that runs its operands in step: a barrier,
-- when one of its members asks.
runningCompound :: Machine (Maybe LockstepFrame)
runningCompound = do
  stack <- liftIO . readIORef =<< asks (.stack)
  pure (listToMaybe [ ls | Lockstep ls <- stack.frames ])

-- | Enter a join's state-layer @LEST@ hand-off, for the log: push the join
-- onto the re-look scope. Returns whether it did (only with the log on), so
-- the 'RestoreCurrentParty' frame of the same hand-off knows to
-- 'leaveRelookScope'.
enterRelookScope :: Maybe SrcRange -> Eval Bool
enterRelookScope j = asks (.deonticLog) >>= \ case
  Nothing -> pure False
  Just l  -> liftIO (modifyIORef' l.dlRelookScope (j :)) >> pure True

-- | Leave the innermost state-layer @LEST@ hand-off (see 'enterRelookScope').
-- Only ever called for a push that happened, so the scope is non-empty;
-- an empty one is left empty rather than made an error, since the log is
-- not allowed to stop the machine.
leaveRelookScope :: Eval ()
leaveRelookScope = whenDeonticLog \ l -> liftIO (modifyIORef' l.dlRelookScope (drop 1))

-- | The key an obligation is armed with when it meets its event stream (the
-- @App1@ arm below). With the log off this is a lazy record that nothing
-- forces; with it on, the site's activation counter is bumped and the cast
-- register consulted for §4.9's per-member identity.
armNormKey :: Bool -> Bool -> Environment -> MaybeEvaluated -> RAction Resolved -> Eval NormKey
armNormKey isPower isAside env party act = do
  mlog <- asks (.deonticLog)
  let site   = rangeOf act
      arrived = either (const Nothing) (Just . memberKey) party
      -- the party as written: syntax, so rendering it forces nothing (O1).
      -- A party that arrived as a value (an EVERY member) has no written
      -- form here, and its bearer is known anyway.
      source = either (Just . prettyLayout) (const Nothing) party
  -- the entry an earlier run left waiting and this one goes on with
  left <- maybe (pure Nothing) (\ l -> resumedFrom l env) mlog
  -- what an ending in this run has kept is the norm it was
  let kept = if Map.member lifecycleKeptUnique env then left else Nothing
      resumes = if isJust kept then Nothing else left
  (activation, member, name, constant, bearerKey) <- case mlog of
    Nothing -> pure (0, Nothing, Nothing, Nothing, Nothing)
    Just l  -> do
      n <- maybe (liftIO (bumpCounter l.dlActivations site)) pure kept
      -- a party that arrived as a value (an EVERY member) is kept for a read to work out, as
      -- one the machine meets is ('naming')
      for_ (either (const Nothing) Just party) \ p -> when l.dlWriteFates $
        liftIO (modifyIORef' l.dlParties (Map.insert (site, n) p))
      m <- case arrived of
        Nothing -> pure Nothing
        Just b  -> liftIO (Map.lookup (site, b) <$> readIORef l.dlMembers)
      -- a party written as a constructor that takes nothing is a value from
      -- the start, which the environment already holds: read only with the
      -- log on, peeked and never forced, so that what the machine does is
      -- unchanged. The member lookup above stays on the party as it arrived
      constant <- either (peekConstant env) (const (pure Nothing)) party
      -- the name is known at arming only if something before this point
      -- happened to force the party's fields; usually nothing has, and the
      -- name is first learned at Contract8 ('naming'). A constructor that
      -- takes nothing has its key from the line above, and its name is
      -- learned there too
      nm <- either (const (pure Nothing)) peekName party
      -- the text of the party as a whole value, if all of it is in hand; a party that
      -- arrived with its fields not worked out has none until the machine works them out
      key <- maybe (either (const (pure Nothing)) peekBearer party) peekBearer constant
      pure (n, m, nm, constant, key)
  let bearer = maybe arrived (Just . partyKeyWHNF) constant
      -- a party known as a value has no use for its written form
      source' = if isJust constant then Nothing else source
  -- N8: the norm whose hand-off armed this one, when the writer is on
  origin <- case mlog of
    Just l | l.dlWriteFates -> originFromEnv l env
    _                       -> pure Nothing
  -- where the operands this norm is armed inside are written (only with the log on)
  sides <- case mlog of
    Just _  -> sidesNow
    Nothing -> pure []
  -- a norm that goes on from one an earlier run left waiting means this run
  -- does not have the record of that run, whichever evaluation left it
  for_ mlog \ l -> when (Map.member lifecycleResumedUnique env && Map.notMember lifecycleKeptUnique env) $
    liftIO (modifyIORef' l.dlResumedRun \ prior -> if isJust resumes then (if prior == ResumedElsewhere then prior else ResumedHere) else ResumedElsewhere)
  -- N13 (P2): the compounds whose operand this norm is armed inside, and for
  -- a member of an @EVERY ... ONCE@ barrier, the barrier itself: it is not an
  -- AND or an OR, so no scope names it, and when it fails it leaves its other
  -- members armed
  enclosing <- case mlog of
    Just l | l.dlWriteFates -> case member of
      Just m | isBarrier m.moJoin -> (m.moJoinRef :) <$> enclosingNow l
      _                           -> enclosingNow l
    _ -> pure []
  pure MkNormKey
    { nkSite = site, nkActivation = activation, nkBearer = bearer, nkBearerKey = bearerKey, nkBearerName = name
    , nkBearerSource = source', nkModal = act.modal, nkMember = member
    , nkAction = Just (prettyLayout act.action), nkOrigin = origin
    , nkActionHead = actionHeadOf act.action, nkSides = sides, nkEnclosing = enclosing, nkResumes = resumes, nkPower = isPower, nkAside = isAside }

-- | The value of a party written as a constructor that takes nothing, when the
-- environment already holds it evaluated. Peeked, never forced. A name that is
-- bound to such a value, an input of the rule or a @MEANS@, is not read: its
-- value is first learned where the machine reads the party.
peekConstant :: Environment -> RExpr -> Eval (Maybe WHNF)
peekConstant env = \ case
  App _ n [] | Just rf <- lookupTerm env n -> do
    info <- getEntityInfo
    case Map.lookup (getUnique n) info of
      Just (_, TypeCheck.KnownTerm _ Constructor) ->
        peekWHNF rf >>= pure . \ case
          Just v@(ValConstructor _ []) -> Just v
          _                            -> Nothing
      _ -> pure Nothing
  _ -> pure Nothing

-- | What an obligation still waiting when its events run out keeps, for a run
-- that applies it to more events (@EVALTRACE@ on what an earlier @EVALTRACE@
-- returned): when it was armed, so that @THE ARMING@ and the instant of a
-- missed deadline are what one run over all the events gives; and, with the
-- step log on, its own activation there, so that a reader of the log can tell
-- that its 'Waiting' step is not where the contract now stands ('nkResumes').
-- And the edges of its window that are dates ('Fixed'), for a contract that
-- reuses it.
leaveResidual :: NormKey -> Reference -> Fixed -> Environment -> Eval Environment
leaveResidual norm armedAt fixed env = do
  resumed <- asks (.deonticLog) >>= traverse \ l -> instantCarrier (ValNumber (originKey l norm.nkActivation))
  due  <- traverse (instantCarrier . ValNumber) fixed.fixedDue
  open <- traverse (instantCarrier . ValNumber) fixed.fixedOpen
  actor <- getCurrentParty >>= traverse instantCarrier
  let keep u = maybe id (Map.insert u)
  pure ( keep lifecycleResumedUnique resumed . keep lifecycleFixedDueUnique due . keep lifecycleFixedOpenUnique open . keep lifecycleActorUnique actor
       $ Map.insert lifecycleArmedUnique armedAt env )

-- | The acting party 'leaveResidual' kept.
actorLeft :: Environment -> Eval (Maybe WHNF)
actorLeft env = maybe (pure Nothing) peekWHNF (Map.lookup lifecycleActorUnique env)

-- | Go on as this party: a call that goes on from an earlier one is where that
-- one was, and a bare @RECALL@ in what still waits reads the ledger it would
-- have read then (legalese/l4-ide#1260, case 4). The party of whoever called is
-- put back when the value is there.
actingAs :: Maybe WHNF -> Machine ()
actingAs party = do
  mOriginal <- getCurrentParty
  putCurrentParty party
  pushFrame (RestoreCurrentParty mOriginal False)

-- | The dates 'leaveResidual' kept.
fixedLeft :: Environment -> Eval Fixed
fixedLeft env = MkFixed <$> at lifecycleFixedDueUnique <*> at lifecycleFixedOpenUnique
  where
    at u = maybe (pure Nothing) peekClock (Map.lookup u env)

-- | The activation 'leaveResidual' kept, if this evaluation's own log counted
-- it: a residual shared from another evaluation carries another epoch.
resumedFrom :: DeonticLog -> Environment -> Eval (Maybe Int)
resumedFrom l env = case Map.lookup lifecycleResumedUnique env of
  Nothing -> pure Nothing
  Just rf -> peekWHNF rf >>= \ case
    Just (ValNumber k)
      | let (e, n) = truncate k `quotRem` (1099511627776 :: Integer)
      , e == fromIntegral l.dlEpoch -> pure (Just (fromIntegral n))
    _ -> pure Nothing

-- | The constructor an action pattern names: what a read of the norm log
-- matches the action on (NORM-LOG-SPEC N2, P2). Read from the syntax, not
-- from the printed action.
actionHeadOf :: Pattern Resolved -> Maybe Text
actionHeadOf = \ case
  PatApp _ n _ -> Just (nameToText (getOriginal n))
  _            -> Nothing

-- | Where the operands the evaluation is inside are written, innermost first: for each
-- compound on the operand path, the place of the operand on the side the path takes.
-- Reads and writes nothing, and forces nothing.
sidesNow :: Eval [Maybe SrcRange]
sidesNow = do
  st <- readEvalRef (.siblings)
  pure [ if side == 0 then sc.scLeftAt else sc.scRightAt
       | (scope, side) <- st.ssPath
       , Just sc <- [IntMap.lookup scope st.ssScopes] ]

-- | The compounds the evaluation is inside an operand of, innermost first,
-- as the norm log names them (NORM-LOG-SPEC N13, P2): the sibling check's own
-- scope path, whose head is the innermost scope, looked up in the writer's
-- table of the compounds it has seen start. The table keeps each compound's
-- own chain, so the answer is one lookup and shares its tail. Reads and
-- writes nothing else, and forces nothing.
enclosingNow :: DeonticLog -> Eval [NormRef]
enclosingNow l = do
  sref <- asks (.siblings)
  st <- liftIO (readIORef sref)
  case st.ssPath of
    (scope, _) : _ -> maybe [] (\ (self, encl, _) -> self : encl) . Map.lookup scope <$> liftIO (readIORef l.dlCompounds)
    []             -> pure []

-- | Refresh a key's bearer once the machine has forced the party to WHNF.
-- Pure and lazy, so the log-off path pays nothing for it.
bearing :: WHNF -> NormKey -> NormKey
bearing v k = k {nkBearer = Just (partyKeyWHNF v)}

-- | Refresh a key's bearer AND the two texts made from the whole party, its
-- key in the norm log and its comparable name, at a site where the
-- machine has (or may have) forced the party's fields: after the party
-- equality, and at 'ResolveParty'. The two are peeked, never forced, and one
-- already known is kept if this peek finds a thunk. With the log off this is
-- 'bearing': nothing reads them.
naming :: WHNF -> NormKey -> Eval NormKey
naming v k = asks (.deonticLog) >>= \ case
  Nothing -> pure (bearing v k)
  Just _  -> do
    whole <- peekWholeNF v
    -- what a read works out if the party is not whole yet
    whenDeonticLog \ l -> when l.dlWriteFates $
      liftIO (modifyIORef' l.dlParties (Map.insert (k.nkSite, k.nkActivation) v))
    pure (bearing v k)
      { nkBearerKey = (partyKey <$> whole) `mplus` k.nkBearerKey
      , nkBearerName = (prettyLayout <$> whole) `mplus` k.nkBearerName }

-- | The site an @EVERY@'s join steps are keyed by: the join line when there
-- is one, else the whole rule.
joinSiteOf :: Deonton Resolved -> Maybe SrcRange
joinSiteOf d = maybe (rangeOf d) rangeOf d.join

-- | The join's own key, made when the quantified obligation is armed
-- ('startRollCall'); it is what the barrier's 'JoinReleased' /
-- 'JoinExpired' / 'JoinFailed' steps carry.
armJoinKey :: Maybe Int -> Environment -> Deonton Resolved -> Eval NormKey
armJoinKey kept env d = do
  mlog <- asks (.deonticLog)
  let site = joinSiteOf d
  activation <- case mlog of
    Nothing -> pure 0
    Just l  -> maybe (liftIO (bumpCounter l.dlActivations site)) pure kept
  origin <- case mlog of
    Just l | l.dlWriteFates -> originFromEnv l env
    _                       -> pure Nothing
  enclosing <- case mlog of
    Just l | l.dlWriteFates -> enclosingNow l
    _                       -> pure []
  pure MkNormKey
    { nkSite = site, nkActivation = activation, nkBearer = Nothing, nkBearerKey = Nothing, nkBearerName = Nothing
    , nkBearerSource = Nothing, nkModal = d.action.modal, nkMember = Nothing
    , nkAction = Nothing, nkOrigin = origin, nkActionHead = Nothing, nkSides = [], nkEnclosing = enclosing, nkResumes = Nothing, nkPower = False, nkAside = False }

-- | Register an @EVERY@'s cast, so each member's obligation can find its
-- membership when it is armed ('armNormKey'). A barrier's arm count starts
-- at zero here.
registerCast :: QuantCtx -> JoinKind -> [CastMember] -> Eval ()
registerCast ctx kind members = whenDeonticLog \ l -> liftIO do
  let site  = rangeOf ctx.deonton.action
      jsite = joinSiteOf ctx.deonton
      total = length members
      entries =
        [ ((site, memberKey mval), MkMemberOf {moJoin = kind, moIndex = i, moTotal = total, moJoinSite = jsite, moJoinRef = normRefOf ctx.norm})
        | (i, (_, mval)) <- zip [1 ..] members ]
  modifyIORef' l.dlMembers (\ m -> foldl' (\ acc (k, v) -> Map.insert k v acc) m entries)
  modifyIORef' l.dlJoinDone (Map.insert jsite 0)

-- | The blame a breach value carries, as far as it has been forced: the
-- anchor's party, stamp and deadline as the headline, and every failure the
-- breach names (R-T3) in order, the anchor among them. Nothing is forced.
breachSummary :: ReasonForBreach Reference -> Eval BreachSummary
breachSummary reason = do
  let blame = breachBlame reason
  failures <- traverse failureSummary (toList (blameList blame))
  (party, name, deadline) <- case blame.anchor of
    MissedDeadline partyR _ d _ -> (\ (p, n) -> (p, n, Just d)) <$> blameOf partyR
    DeclaredBreach mParty _ _   -> (\ (p, n) -> (p, n, Nothing)) <$> maybe (pure (Nothing, Nothing)) blameOf mParty
  pure MkBreachSummary
    { bsBlame = party
    , bsBlameName = name
    , bsStamp = case reason of
        DeadlineMissed _ _ stamp _ -> Just stamp
        ExplicitBreach _           -> Nothing
    , bsDeadline = deadline
    , bsFailures = failures
    , bsAnchor = anchorIndex blame
    , bsSite = Nothing
    }
  where
    -- the anchor's key and, if the fields are forced too, the name the list
    -- compares bearers by; both peeked, never forced
    blameOf rf = peekWHNF rf >>= \ case
      Nothing -> pure (Nothing, Nothing)
      Just v  -> (Just (partyKeyWHNF v),) <$> peekName v
    peekParty rf = fmap partyKeyWHNF <$> peekWHNF rf
    failureSummary = \ case
      MissedDeadline partyR act d _ -> do
        party <- peekParty partyR
        pure (MissedSummary party (prettyLayout act) d)
      DeclaredBreach mParty mReason _ -> do
        -- whether BY named anyone is known without forcing; who, only if forced
        party <- maybe (pure NobodyNamed) (fmap PartyNamed . peekParty) mParty
        why <- maybe (pure Nothing) peekReason mReason
        pure (DeclaredSummary party why (isJust mReason && isNothing why))
    -- a @BECAUSE@ that is a text written out is read as it is written, evaluated or
    -- not: reading it evaluates nothing, and a log that holds the reason only when
    -- something happened to evaluate it gave two histories one entry when they
    -- declared different reasons (legalese/l4-ide#1225, case 3)
    peekReason rf = liftIO (readIORef rf.pointer) >>= pure . \ case
      WHNF (ValString t)                      -> Just t
      WHNFWhen _ (ValString t) _ _            -> Just t
      -- one that stands in a source, or that a TYPICALLY default filled in: the placeholder
      -- a recorded part holds for a reader that evaluates nothing ('laterPart') is neither
      Unevaluated _ e@(Lit a (StringLit _ t)) _ | isJust (rangeOf a) || isJust (exprDefaultFill e) -> Just t
      _                                       -> Nothing

-- | Construct a declared breach (@BREACH [BY …] [BECAUSE …]@) and log it
-- (P2b): the log's 'Breached' step, with no norm — a terminal is not an
-- obligation — and no clock, the expression arm having none in hand. The
-- blame is peeked, never forced. The step says where the @BREACH@ was written
-- ('bsSite'), so that two failures declared in two places are two failures to
-- whoever reads the log, whatever they print (legalese/l4-ide#1377).
declareBreach :: Maybe SrcRange -> ReasonForBreach Reference -> Machine Config
declareBreach site reason = do
  whenDeonticLog \ l -> do
    summary <- breachSummary reason
    logStep l MkDeonticStep
      { dsOwn = True, dsClock = Nothing, dsEvent = Nothing, dsScrutiny = NoEvent, dsNorm = Nothing
      , dsOutcome = Breached summary {bsSite = site}, dsJoin = Nothing, dsEffective = Nothing, dsObserved = Nothing }
  continueBackward (ValBreached reason)

-- | A step with no event and no join progress, for the sites that have
-- neither.
plainStep :: Maybe Rational -> Maybe EventKey -> Scrutiny -> NormKey -> StepOutcome -> DeonticStep
plainStep clock ev scrutiny norm outcome = MkDeonticStep
  { dsOwn = True, dsClock = clock, dsEvent = ev, dsScrutiny = scrutiny
  , dsNorm = Just norm, dsOutcome = outcome, dsJoin = Nothing, dsEffective = Nothing, dsObserved = Nothing }

-- | Throw an evaluation exception: unwind the stack frame by frame (so an
-- active trace records the pops, mirroring the historical behaviour),
-- interpreting the state-restoring frames along the way ('unwindFrame'),
-- and then throw an IO exception.
--
-- Each frame is popped and unwound under 'uninterruptibleMask_', as one step.
-- An allocation limit or a timeout that landed between the pop and
-- 'unwindFrame' lost the frame: 'runEval' only unwinds the frames still on the
-- stack, so an 'UpdateThunk' popped but not yet unwound left its thunk
-- blackholed, which for an imported thunk was smucclaw/l4-ide#1020 again (a
-- directive now forces a copy of one, smucclaw/l4-ide#1116, and the same holds
-- of a heap a host forces directly).
-- Between frames the mask is off, so a limit landing there finds the next
-- frame still on the stack, and 'runEval' unwinds it. The mask is only on this
-- exception path, so evaluation that raises nothing pays nothing.
raiseException :: EvalException -> Eval a
raiseException e0 = loop e0
 where
  -- 'Exit' before every 'Pop', as when this called itself once per frame:
  -- the trace builder closes a node on 'Pop' and drops one without a result.
  -- Neither touches a frame, so both stay outside the mask.
  -- What a frame turns the exception into ('rewriteUnwinding') goes on to the
  -- next frame, so the exception thrown at the bottom is the rewritten one.
  loop e = do
    traceFrameExit (Exit (Left e))
    r <- case unwindOne e of MkEval g -> MkEval (uninterruptibleMask_ . g)
    case r of
      Nothing -> liftIO (Control.Exception.throwIO e)
      Just e' -> loop e'
  unwindOne e = withPoppedFrame \ case
    Nothing -> pure Nothing
    Just f  -> unwindFrame f >> pure (Just (rewriteUnwinding f e))

-- | Refuse as 'refuseWith' does, unless an @ROR@ run in step is waiting for the
-- alternative that is running (card S1): it holds the refusal for that
-- alternative, and the machine goes on with the others ('holdRefusal'). The
-- driver calls it for a @REFUSE@ expression ('L4.EvaluateLazy.runConfigStep',
-- and not 'forwardExpr', which keeps a call that cannot return; see there),
-- and 'lockstepSettle' for an @ROR@ whose alternatives are all refused. A
-- refusal kept from the working out of a time ('Fails') is not held: it is
-- no alternative's.
raiseOrHold :: EvalException -> Machine Config
raiseOrHold e = case e of
  RefusalException r -> do
    stack <- liftIO . readIORef =<< asks (.stack)
    case heldBy stack.frames of
      Just (above, ls, i) -> holdRefusal above ls i r
      Nothing             -> raiseException e
  _ -> raiseException e

-- | The frame of the @ROR@ that holds a refusal raised now, with the frames
-- above it, innermost first, and the alternative that was running: the first
-- frame of an @ROR@ run in step, with an alternative running and no barrier,
-- that the refusal reaches as a refusal. A frame that turns it into 'Stuck' on
-- the way ('rewriteUnwinding') is not one it passes: it is not a refusal then,
-- and is not held. A refusal that reaches any other frame of a compound, or the
-- frame of an @ROR@ while it forces its stream, unwinds on as before.
heldBy :: [Frame] -> Maybe ([Frame], LockstepFrame, Int)
heldBy = go []
  where
    go above = \ case
      []     -> Nothing
      f : fs
        | Lockstep ls <- f, Just i <- ls.lsRunning, ValROr <- ls.lsOp, isNothing ls.lsGroup -> Just (reverse above, ls, i)
        | isJust (speculativeLeft f) -> Nothing
        | otherwise -> go (f : above) fs

-- | An @ROR@ run in step holds the refusal of the alternative that was running:
-- its frames above the @ROR@'s have been unwound as an exception unwinds them
-- ('raiseException': every frame is popped with an 'Exit' before its 'Pop', and
-- unwound under 'uninterruptibleMask_'), the obligations that waited in them are
-- no longer open, and the @ROR@ goes on with its slot refused.
holdRefusal :: [Frame] -> LockstepFrame -> Int -> Refusal -> Machine Config
holdRefusal above ls i r = do
  let e = RefusalException r
      -- one frame, as 'raiseException' unwinds it
      popOne :: Eval Int
      popOne = do
        traceEval (Exit (Left e))
        case withPoppedFrame (\ case
               Nothing -> pure 0
               Just f  -> unwindFrame f >> pure (openIn f)) of
          MkEval g -> MkEval (uninterruptibleMask_ . g)
  open <- sum <$> traverse (const popOne) above
  -- the @ROR@'s own frame: popped like the others, and not unwound
  traceEval (Exit (Left e))
  withPoppedFrame \ _ -> pure ()
  when (open > 0) do
    closedRef <- asks (.closes)
    liftIO (modifyIORef' closedRef (+ open))
  lockstepNext ls {lsRunning = Nothing, lsSlots = setSlot i (SlotRefused r) ls.lsSlots}

-- | The obligations armed and not yet handed on, breached or let go that a
-- frame holds, for the ones an unwinding drops: the frame of an obligation that
-- is being looked at or waits for an event (every contract frame that is one
-- obligation's scrutiny, from 'Contract1' to 'Contract10'), and what the paused
-- operands of a compound in step hold. The obligation of a 'PROVIDED' or a
-- deadline that is being worked out is one of them, which 'waitingIn' does not
-- count.
openIn :: Frame -> Int
openIn = \ case
  ContractFrame c | scrutiny c -> 1
  Lockstep inner -> sum [ waitingIn po.poFrames | SlotPaused po <- slotsOf inner ]
  _ -> 0
  where
    scrutiny = \ case
      Contract1 {}   -> True
      Contract2 {}   -> True
      Contract3 {}   -> True
      Contract4 {}   -> True
      Contract4b {}  -> True
      Contract4o {}  -> True
      Contract4oa {} -> True
      Contract5 {}   -> True
      Contract5b {}  -> True
      Contract5c {}  -> True
      Contract6 {}   -> True
      Contract7 {}   -> True
      Contract8 {}   -> True
      Contract9 {}   -> True
      Contract10 {}  -> True
      _              -> False

-- | What an exception becomes as it unwinds through a frame. Only the frames
-- that hold a term on the left of what is still being evaluated change it
-- (UNKNOWN-EVALUATION-SPEC §8 step 3): an error, a refusal or running out of
-- steps there becomes 'Stuck' naming the left's inputs, and the right's too
-- if it was itself 'Stuck'. The two-valued run would have stopped at the left
-- operand, Stuck on those inputs, so this is that answer, naming every input
-- it waits on (U7b) rather than the first. Until build step 5 builds the
-- guarded leaves this is U13's interim for a refusal, and assumed, not ruled,
-- for the other two. It rewrites the exception; it never catches it and
-- resumes. A built-in's 'RuntimeTypeError', which is how one reports an
-- argument it cannot take (FETCH of a string that is no https URL), is
-- rewritten the same way; the machine's own invariant failures, the other
-- internal errors, propagate as they are. So does a budget (smucclaw/l4-ide#1075):
-- going over one stops the directive whatever it was evaluating, and ruling L2
-- of the Recursion Limits bench makes the hit an error on that directive that
-- names the limit, so it is never turned into 'Stuck'. Rewritten, a time or
-- memory hit under @x AND …@ with @x@ unknown read as "needs x", and did not
-- stop the run (review of 2026-11-21).
rewriteUnwinding :: Frame -> EvalException -> EvalException
rewriteUnwinding f e = case speculativeLeft f of
  Nothing -> e
  Just p  -> case e of
    UserEvalException (OverBudget _)     -> e
    UserEvalException (NotEvaluated _ _) -> e
    UserEvalException (Stuck ns) -> stuckException (termNames p <> toList ns)
    UserEvalException _          -> stuckException (termNames p)
    RefusalException _           -> stuckException (termNames p)
    InternalEvalException (RuntimeTypeError _) -> stuckException (termNames p)
    InternalEvalException _      -> e
  where
    stuckException ns = case nubTerms ns of
      (n : rest) -> UserEvalException (Stuck (n :| rest))
      []         -> e

-- | The term on the left of a frame through which what is being evaluated is
-- speculative (§8 step 3): the right operand of a connective whose left is a
-- term, or the remaining fields of a structural equality that has already
-- met one. The two-valued run would have stopped at that term, so what is
-- evaluated under such a frame is evaluated only because the term might
-- turn out to need it.
speculativeLeft :: Frame -> Maybe Term
speculativeLeft = \ case
  ConnectiveRight _ p    -> Just p
  EqConstructor1 acc _ _ -> acc
  EqConstructor2 acc _ _ -> acc
  EqConstructor3 acc _   -> acc
  _                      -> Nothing

-- | An effect on the outside world, a ledger write, an HTTP request or a
-- read of the process environment, does not happen under a speculative
-- frame ('speculativeLeft'): the two-valued run would not have reached it
-- unless the term on that frame's left came out so. It is Stuck on that
-- term's inputs instead, which unwinding through the frame reports as it
-- reports any error there.
--
-- Nor does one happen while a time is worked out before the events of its trace
-- run ('refuseWhileWorkingOutEarly').
refuseEffectUnderUnknown :: Eval ()
refuseEffectUnderUnknown = do
  refuseWhileWorkingOutEarly
  stack <- liftIO . readIORef =<< asks (.stack)
  case mapMaybe speculativeLeft stack.frames of
    p : _ -> stuckOn (termNamesNE p)
    []    -> pure ()

-- | A request, or a read of the process environment, is made neither there nor in a run
-- beside the run ('askAlone'), which only asks what would happen.
refuseOutside :: Eval ()
refuseOutside = do
  refuseEffectUnderUnknown
  beside <- asks (isJust . (.aside))
  when beside $ userException (UserError "this is an effect on the outside world, and it is not made to see how a side of an ROR would end")

-- | Run an action as the working out of a time before the events of its trace
-- run: no effect is performed in it and the ledger is neither written nor read
-- ('refuseWhileWorkingOutEarly').
whileWorkingOutEarly :: Eval a -> Eval a
whileWorkingOutEarly (MkEval f) = MkEval \ s -> f s {earlyWork = True}

-- | Refuse, while a time is worked out before the events of its trace run
-- ('whileWorkingOutEarly'), what the run may not do for a time it may never
-- reach: a request sent, a variable read or a record written is one the program
-- did not ask for, and a record read is not what the run will read at the
-- event, since the ledger holds nothing yet that the run has written. The time
-- is then not worked out, and the run works it out itself if it reaches the
-- event. Every outside effect and every write calls it through
-- 'refuseEffectUnderUnknown'; every read of the ledger calls it itself.
refuseWhileWorkingOutEarly :: Eval ()
refuseWhileWorkingOutEarly = do
  early <- asks (.earlyWork)
  when early $ userException $ UserError
    "this is an effect on the outside world or a use of a ledger, and it is not made while a time is worked out before its event is reached"

-- | Each term once, first occurrence first.
nubTerms :: [Term] -> [Term]
nubTerms = foldr (\ x acc -> x : filter (/= x) acc) []

-- | Interpret the state-restoring effects of a frame while unwinding on an
-- exception. Most frames are pure control flow and need nothing, but:
--
--   * frames that saved a 'TemporalContext' to restore in 'backward' must
--     restore it during unwinding too — otherwise an exception raised inside
--     an @EVAL AS OF SYSTEM TIME@ \/ @EVAL UNDER VALID TIME@ \/ iterator
--     scope leaves the override in the ambient context (and, post-T6, lets
--     subsequent forces cache values under the leaked context);
--
--   * 'UpdateThunk' frames must close their read span (mirroring the
--     success path in 'backward') and return the thunk to a re-forcible
--     state — otherwise the blackhole mark left by the aborted force makes
--     every later force of the thunk report a bogus infinite loop;
--
--   * 'RestoreCurrentParty' frames must restore the acting party (mirroring
--     the success path in 'backward') — otherwise an exception raised inside
--     a HENCE\/LEST body leaves 'currentParty' pointing at that body's party,
--     and any later ledger write against the same 'EvalState' is attributed
--     to the wrong party. (Today every 'EvalException' aborts its whole
--     directive and 'withFreshLedger' hands the next directive a fresh
--     'currentParty' ref, so this is defense in depth; it becomes load-
--     bearing the moment anything catches an 'EvalException' and resumes
--     evaluation mid-directive.)
--
-- The remaining frames are pure control flow. They are enumerated explicitly
-- (no wildcard) so that adding a state-restoring 'Frame' constructor without
-- deciding its unwind behavior is a compile-time error
-- (@-Wincomplete-patterns@ + @-Werror@), not a silent state leak — the
-- missing 'RestoreCurrentParty' arm was exactly such a leak.
unwindFrame :: Frame -> Eval ()
unwindFrame = \ case
  EvalAsOfSystemTime2 originalCtx        -> putTemporalContext originalCtx
  EvalUnderValidTime2 originalCtx        -> putTemporalContext originalCtx
  EvalUnderRulesEffectiveAt2 originalCtx -> putTemporalContext originalCtx
  EvalUnderRulesEncodedAt2 originalCtx   -> putTemporalContext originalCtx
  EverBetweenFrame originalCtx _ _ _ _   -> putTemporalContext originalCtx
  AlwaysBetweenFrame originalCtx _ _ _ _ -> putTemporalContext originalCtx
  WhenLastFrame originalCtx _ _          -> putTemporalContext originalCtx
  WhenNextFrame originalCtx _ _ _        -> putTemporalContext originalCtx
  ValueAtFrame originalCtx               -> putTemporalContext originalCtx
  DeepPinRestore originalCtx             -> putTemporalContext originalCtx
  RestoreCurrentParty mOriginal scoped   -> do
    putCurrentParty mOriginal
    when scoped leaveRelookScope
  RestoreSibling path clock hosts        -> restoreSibling path clock hosts
  EndAsOf back                           -> comeBack back
  RestoreBehind n                        -> restoreBehind n
  EndNormRun _                           -> whenDeonticLog \ l -> liftIO (writeIORef l.dlRunDepth 0)
  Lockstep ls                            -> unwindLockstep ls
  UpdateThunk rf saved displaced         -> do
    -- Close this force's read span exactly as the success path does (the
    -- reads made before the abort soundly over-approximate the enclosing
    -- span's dependencies), then undo the blackhole.
    mine <- swapCtxReads noReads
    noteCtxRead (saved <> mine)
    restoreThunkOnUnwind rf displaced
  -- pure control flow from here on: nothing to restore
  BinOp1 {}                     -> pure ()
  BinOp2 {}                     -> pure ()
  Post1 {}                      -> pure ()
  Post2 {}                      -> pure ()
  Post3 {}                      -> pure ()
  Record0 {}                    -> pure ()
  Record1 {}                    -> pure ()
  Record2 {}                    -> pure ()
  ReadCell1 {}                  -> pure ()
  ReadCell2 {}                  -> pure ()
  ReadNorm1 {}                  -> pure ()
  ReadNorm2 {}                  -> pure ()
  ReadNorm3 {}                  -> pure ()
  WholeParty {}                 -> pure ()
  App1 {}                       -> pure ()
  App1Operand {}                -> pure ()
  ConnectiveLeft {}             -> pure ()
  ConnectiveRight {}            -> pure ()
  IfThenElse1 {}                -> pure ()
  ConsiderWhen1 {}              -> pure ()
  PatNil0 {}                    -> pure ()
  PatCons0 {}                   -> pure ()
  PatCons1 {}                   -> pure ()
  PatCons2 {}                   -> pure ()
  PatLit0 {}                    -> pure ()
  PatLit1 {}                    -> pure ()
  PatLit2 {}                    -> pure ()
  PatApp0 {}                    -> pure ()
  PatApp1 {}                    -> pure ()
  EqConstructor1 {}             -> pure ()
  EqConstructor2 {}             -> pure ()
  EqConstructor3 {}             -> pure ()
  UnaryBuiltin0 {}              -> pure ()
  BinBuiltin1 {}                -> pure ()
  BinBuiltin2 {}                -> pure ()
  TernaryBuiltin1 {}            -> pure ()
  TernaryBuiltin2 {}            -> pure ()
  TernaryBuiltin3 {}            -> pure ()
  EvalAsOfSystemTime1 {}        -> pure ()
  EvalUnderValidTime1 {}        -> pure ()
  EvalUnderRulesEffectiveAt1 {} -> pure ()
  EvalUnderRulesEncodedAt1 {}   -> pure ()
  -- The pinned context is restored by the 'DeepPinRestore' frame sitting
  -- underneath every 'DeepPinStep', so the step frames themselves are pure
  -- control flow (an abort mid-traversal unwinds through both).
  DeepPinStep {}                -> pure ()
  -- ContractFrame sub-frames (Contract1..11, RBinOp1/2, ResolveParty) carry
  -- only continuation data (WHNFs/envs/refs), never saved global state; the
  -- party set around a followup is restored by 'RestoreCurrentParty' above.
  ContractFrame {}              -> pure ()
  ConcatFrame {}                -> pure ()
  AsStringFrame {}              -> pure ()
  ToStringDate1 {}              -> pure ()
  ToStringDate2 {}              -> pure ()
  ToStringDate3 {}              -> pure ()
  JsonEncodeListFrame {}        -> pure ()
  JsonEncodeNestedFrame {}      -> pure ()
  JsonEncodeConstructorFrame {} -> pure ()
  JsonEncodeArrayOfOneFrame {}  -> pure ()

-- | Return an aborted force's thunk to a re-forcible state. If the force had
-- displaced a stale 'WHNFWhen' cache, put the cache back: it is still
-- fingerprint-guarded, so it can only ever be served under contexts it is
-- valid for (and a later force under the original context then correctly
-- serves the cached value). Otherwise just clear our blackhole mark.
-- Mirrors the keep-theirs policy of 'updateThunkToWHNFWhen': if the thunk is
-- no longer 'Unevaluated' (another thread completed it) or our mark is gone,
-- keep what is there.
restoreThunkOnUnwind :: Reference -> Maybe (CtxReads, WHNF) -> Eval ()
restoreThunkOnUnwind rf displaced =
  pokeThunk rf \tid -> \ case
    thunk@(Unevaluated tids e env)
      | tid `Set.member` tids ->
          case displaced of
            Just (fp, v) -> (WHNFWhen fp v e env, ())
            Nothing      -> (Unevaluated (Set.delete tid tids) e env, ())
      | otherwise -> (thunk, ())
    other -> (other, ())

internalException :: InternalEvalException -> Eval a
internalException = raiseException . InternalEvalException

userException :: UserEvalException -> Eval a
userException = raiseException . UserEvalException

stuckOnAssumed :: Resolved -> Maybe (Type' Resolved) -> Eval a
stuckOnAssumed assumedResolved ty = userException (Stuck (TInput assumedResolved ty :| []))

-- | A site of §4.3's table has received a term: start the step counter if
-- it has not started in this directive (C4), and note the inputs the term
-- reads.
noteTerm :: Term -> Eval ()
noteTerm t = do
  stepsRef <- asks (.unknownSteps)
  steps <- liftIO (readIORef stepsRef)
  when (steps < 0) (liftIO (writeIORef stepsRef maximumUnknownSteps))
  reachedRef <- asks (.unknownReached)
  liftIO (modifyIORef' reachedRef (\ ns -> ns <> filter (`notElem` ns) (termNames t)))

-- | One machine step: counted once the counter has started, and running out
-- raises 'RanOutOfSteps' (§4.5).
tickUnknownSteps :: Eval ()
tickUnknownSteps = do
  stepsRef <- asks (.unknownSteps)
  steps <- liftIO (readIORef stepsRef)
  if steps < 0
    then pure ()
    else if steps == 0
      then userException RanOutOfSteps
      else liftIO (writeIORef stepsRef (steps - 1))
{-# INLINE tickUnknownSteps #-}

-- | One machine step against the display budget: counted only while a
-- ledger row is being forced for display, and running out raises
-- 'DisplayBudgetExhausted' (LED, 2026-10-24).
tickDisplaySteps :: Eval ()
tickDisplaySteps = do
  stepsRef <- asks (.displaySteps)
  steps <- liftIO (readIORef stepsRef)
  if steps < 0
    then pure ()
    else if steps == 0
      then userException DisplayBudgetExhausted
      else liftIO (writeIORef stepsRef (steps - 1))
{-# INLINE tickDisplaySteps #-}

-- | Give the next display force a full budget of 'maximumDisplaySteps'.
startDisplayBudget :: Eval ()
startDisplayBudget = startDisplayBudgetOf maximumDisplaySteps

-- | Give the next force a budget of this many steps, counted as the display
-- budget is: running out raises 'DisplayBudgetExhausted'.
startDisplayBudgetOf :: Int -> Eval ()
startDisplayBudgetOf n = do
  stepsRef <- asks (.displaySteps)
  liftIO (writeIORef stepsRef n)

-- | Stop counting against the display budget.
stopDisplayBudget :: Eval ()
stopDisplayBudget = do
  stepsRef <- asks (.displaySteps)
  liftIO (writeIORef stepsRef (-1))

-- | Start a directive with the counter stopped and nothing reached.
resetUnknownSteps :: Eval ()
resetUnknownSteps = do
  stepsRef <- asks (.unknownSteps)
  liftIO (writeIORef stepsRef (-1))
  reachedRef <- asks (.unknownReached)
  liftIO (writeIORef reachedRef [])

-- | smucclaw/l4-ide#1075: an obligation meets its events. Counted, and
-- stopped with 'OpenObligations' when more are open than the limit allows.
-- The count is of what the machine does, so the stop falls at the same
-- place on every machine and under every load.
noteArming :: RAction Resolved -> Eval ()
noteArming act = do
  armedRef <- asks (.armings)
  armed <- liftIO (readIORef armedRef)
  let armed' = armed + 1
  liftIO (writeIORef armedRef armed')
  asks (.openLimit) >>= traverse_ \ limit -> do
    closed <- liftIO . readIORef =<< asks (.closes)
    when (armed' - closed > limit) $ do
      site <- budgetSite (rangeOf act)
      userException (OverBudget (OpenObligations limit site))

-- | An armed obligation is handed on to its HENCE or LEST, or breached
-- with no LEST to go to: it is no longer open.
noteClose :: Eval ()
noteClose = do
  closedRef <- asks (.closes)
  liftIO (modifyIORef' closedRef (+ 1))

-- | A compound or a barrier is decided, and throws away a residual that was
-- still waiting: every obligation in it is no longer open.
noteDropped :: [WHNF] -> Eval ()
noteDropped residuals = case sum (map heldObligations residuals) of
  0 -> pure ()
  n -> do
    closedRef <- asks (.closes)
    liftIO (modifyIORef' closedRef (+ n))

-- | The armed obligations a residual still holds: one for each obligation
-- waiting at the end of its events, through the operands of a compound that
-- was waiting on both. A breach or a fulfilment counts for none, also when a
-- compound is kept beside it ('ValHeld').
heldObligations :: WHNF -> Int
heldObligations = \ case
  ValObligation {} -> 1
  ValROp _ _ l r -> held l + held r
  -- the answer's alone: what is kept beside it was closed when it was
  -- decided (Note [What the open count counts])
  ValHeld answer _ -> heldObligations answer
  ValGroup shown _ -> heldObligations shown
  _ -> 0
  where
    held = either (const 0) heldObligations

-- Note [What the open count counts]
-- ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
-- smucclaw/l4-ide#1075. Every arming ('noteArming', in 'App1') starts one
-- chain of contract frames for one obligation, and the chain ends in one of:
-- a hand-off to its HENCE or LEST ('continueWithFollowup'), a breach with no
-- LEST (the two 'DeadlineMissed' sites), the end of its events (the 'ValNil'
-- residual in 'Contract1'), or an exception, which ends the directive and
-- with it the count. The first two close it ('noteClose').
--
-- An obligation waiting at the end of its events is NOT closed there: it
-- stays open for as long as the residual holding it is kept, because that is
-- what a runaway piles up when the operands do not run in step. An @ROR@
-- runs its left operand to the end of the events before it starts its right
-- one ('startCompound'), so @x MEANS (Bob MUST never) ROR (Carol MUST tick
-- WITHIN 1 LEST (x ROR x))@ doubles its waiting residuals every unit of time
-- with one or two obligations meeting events at any moment; counted this
-- way it stops at the limit (measured: 100,000 open, 3 s). Closed at the end
-- of its events instead, it never counts more than one open, and runs until
-- memory runs out (measured on a build that did that: a 3 GB heap exhausted
-- after 77 s, and the run's output lost with it).
--
-- So a residual that is thrown away must be closed where it is thrown away
-- ('noteDropped'). That happens in exactly two places: a compound decided by
-- one operand while the other was still waiting ('RBinOp2': an @RAND@ one
-- side of which is breached, an @ROR@ one side of which is fulfilled), and a
-- barrier that fails or lapses while members are still waiting
-- ('barrierFinish'). Until they closed it, an @RAND@ breached on one side
-- under a repeating @LEST@ added one open obligation per round, and a trace
-- of 100,010 rounds stopped for no reason (measured on the commit before
-- this one). The state layer's missed @ONCE … WITHIN@ ('barrierStateMissed')
-- is reached only once every member has completed, so it drops nothing.
--
-- Since card S2's option A is built across calls (legalese/l4-ide#1260), those
-- two places keep the residual beside the breach instead of throwing it away
-- ('ValHeld'), and still close it: nothing in this run will offer it another
-- event, and a run that applies the value to more events arms it, and counts
-- it, again. So the count, and where it stops a run, are what they were for
-- one call; a later call now counts the duties it goes on with.
--
-- Known over-count, which errs towards stopping: a residual that L4 code
-- applies to more events (EVALTRACE in a fold) is armed again while its first
-- arming is still counted, because the machine does not know the value it
-- applies is a residual. No path inside the machine re-applies one.

-- | A function written in L4 is applied to its arguments. Counted, and
-- stopped with 'ClosureApplications' past the limit: a function that calls
-- itself with new inputs pushes no frame, so nothing else stops it.
--
-- The site is the function's body, or, where the body has no place in the
-- source, its @GIVEN@, or else the first part of the body that has one: the
-- body of a definition written as clauses is a generated @CONSIDER@ or @LET@
-- with no place, and so is its @GIVEN@, but each clause's own body has one.
-- A closure with none of these, such as a record field's selector, is not
-- where the hit is reported: past the limit, the count goes on to the next
-- application that has a place, which is the next function written in L4 to
-- be applied (not necessarily the one that read the field), and stops at
-- 'rangelessSlack' past the limit at the latest, so that a run of such
-- closures still stops: closures with no place can take the count past the
-- limit by at most the slack.
noteApplication :: GivenSig Resolved -> Expr Resolved -> Eval ()
noteApplication givens body = noteWork (rangeOf body <|> rangeOf givens <|> firstPlaceIn body)
{-# INLINE noteApplication #-}

-- | A contract value meets its events: an obligation is armed, an EVERY
-- calls its roll, a RAND or ROR starts on its operands, or a FULFILLED or a
-- breach is handed on. Counted with the applications, in the same total
-- (L2's numbers, ruled by Meng 2026-11-21: the WORK number is function applications
-- plus deontic hand-offs). A HENCE that leads back to itself through a
-- shared value hands off without applying any function, so the
-- applications alone never see it: @d MEANS e RAND e@ over a shared
-- FULFILLED doubles the hand-offs at each level with one application in all
-- (measured: 4,194,303 hand-offs in 3.4 s at 22 levels). The place is the
-- action, the EVERY, or the compound's operands; a FULFILLED or a breach has
-- none, and is reported as an application with none is.
noteHandoff :: Maybe SrcRange -> Eval ()
noteHandoff = noteWork
{-# INLINE noteHandoff #-}

-- | Run with the work number for a directive that collects a trace: a trace
-- holds about 10 KB a step, so it has a lower number by default
-- ('tracedApplicationLimit'; decided by Claude 2026-11-21, pending Meng's review). Where that number is not the
-- usual one, the usual one is kept for the stop's message.
withTracedWorkLimit :: Eval a -> Eval a
withTracedWorkLimit (MkEval f) = MkEval \ s -> f s
  { applicationLimit = s.tracedApplicationLimit
  , usualApplicationLimit = if s.tracedApplicationLimit == s.applicationLimit then Nothing else Just s.applicationLimit
  }

-- | Force a ledger row for display outside ruling L2's counted budgets
-- (smucclaw/l4-ide#1075), caught as 'tryEval' catches. Decided by Claude
-- 2026-12-02, pending Meng's review, under card LED (showing the ledger
-- must not change whether a run ends): the display pass forces values the
-- program may never have forced, after the directive's verdict is fixed, so
-- its work is not the directive's. With the open and work numbers off, no
-- force raises 'OpenObligations', 'JoinedBreaches' or
-- 'ClosureApplications'; the display budget ('startDisplayBudget') bounds it
-- instead. The counters are put back as they were, raise or not, so they go
-- on counting the directive's work only. The opt-in time and memory limits
-- ('tickLimits') are left on: going over one here is caught like any other
-- raise and shown in the row, and only the directive's own result can stop the
-- run ('L4.EvaluateLazy.nfDirectiveWith').
tryOutsideCountedBudgets :: Eval a -> Eval (Either EvalException a)
tryOutsideCountedBudgets m = do
  refs <- traverse asks [(.armings), (.closes), (.applications)]
  saved <- liftIO (traverse readIORef refs)
  r <- tryEval (uncounted m)
  liftIO (zipWithM_ writeIORef refs saved)
  pure r
  where
    uncounted (MkEval f) = MkEval \ s -> f s
      { openLimit = Nothing
      , applicationLimit = Nothing
      , usualApplicationLimit = Nothing
      }

-- | One step of work, at a place in the source when it has one: counted,
-- and stopped with 'ClosureApplications' past the limit. The place is read
-- only past the limit.
noteWork :: Maybe SrcRange -> Eval ()
noteWork place = do
  appliedRef <- asks (.applications)
  applied <- liftIO (readIORef appliedRef)
  let applied' = applied + 1
  liftIO (writeIORef appliedRef applied')
  asks (.applicationLimit) >>= traverse_ \ limit ->
    when (applied' > limit) $
      when (isJust place || applied' > limit + rangelessSlack) $ do
        site <- budgetSite place
        usual <- asks (.usualApplicationLimit)
        userException (OverBudget (ClosureApplications limit site usual))
{-# INLINE noteWork #-}

-- | Where a RAND or an ROR is in the source, as its operands place it: the
-- first operand still an expression. One already a value has no place.
operandsSite :: MaybeEvaluated -> MaybeEvaluated -> Maybe SrcRange
operandsSite l r = placeOf l <|> placeOf r
  where
    placeOf = either rangeOf (const Nothing)

-- | A RAND, an ROR or a barrier joins the breaches of its parts into one
-- list of failures: stopped with 'JoinedBreaches' when that list would be
-- longer than the open number (L2's numbers, ruled by Meng 2026-11-21, amending L5:
-- the list is bounded by L2's open number). A list is a level, not a total,
-- so a long run of small joins never adds up to a stop; but a breach that is
-- shared, and joined with itself again and again, doubles its list at each
-- join with no new work, so nothing else bounds it: @d MEANS c RAND c@ over
-- a shared BREACH gives 32,768 failures from one built (measured,
-- 2026-11-21). Each part is counted only as far as the limit, so a join
-- costs no more than the limit to check.
noteJoin :: Maybe SrcRange -> [Blame a] -> Eval ()
noteJoin place blames = asks (.openLimit) >>= traverse_ \ limit ->
  when (sum (map (length . take (limit + 1) . toList . blameList) blames) > limit) $ do
    site <- budgetSite place
    userException (OverBudget (JoinedBreaches limit site))

-- | The first part of an expression, itself included, that has a place in
-- the source. Read only past the limit, so its walk costs nothing before.
firstPlaceIn :: Expr Resolved -> Maybe SrcRange
firstPlaceIn = listToMaybe . mapMaybe rangeOf . Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved)))

-- | How far past the limit on applications the count may go while it looks
-- for an application with a place in the source ('noteApplication').
rangelessSlack :: Int
rangelessSlack = 1_000

-- | A budget's site, with the name of the module's own definition it is in
-- (ruling L2: the hit names the rule). A site in an imported module, or in
-- none, keeps only its place in the source.
budgetSite :: Maybe SrcRange -> Eval BudgetSite
budgetSite mRange = do
  rules <- asks (.budgetRules)
  pure MkBudgetSite
    { siteRange = mRange
    , siteRule = mRange >>= \ r -> innermost [ (d, name) | (d, name) <- rules, d `encloses` r ]
    }
  where
    -- the definitions that hold a site nest (overloads split from one run
    -- of clauses keep the run's range on the first), so the innermost, the
    -- one that starts last, is the one the site is in
    innermost = \ case
      [] -> Nothing
      ds -> Just (snd (maximumBy (comparing (\ (d, _) -> d.start)) ds))
    -- 'SrcPos' orders by line, then column
    encloses :: SrcRange -> SrcRange -> Bool
    encloses d r = d.moduleUri == r.moduleUri && d.start <= r.start && r.end <= d.end

-- | Every definition of a module, at any depth of its sections, with its
-- name as the source writes it, without the @\@nlg@ text a head may carry
-- ('bareName'). Definitions may nest ('budgetSite' takes the innermost).
moduleRules :: Module Resolved -> [(SrcRange, Text)]
moduleRules (MkModule _ _ top) = inSection top
  where
    inSection (MkSection _ _ _ _ decls) = concatMap inDecl decls
    inDecl = \ case
      Decide _ d@(MkDecide _ _ (MkAppForm _ name _ _) _)
        | Just r <- rangeOf d -> [(r, docText (bareName name))]
      Section _ sec -> inSection sec
      _ -> []

-- | Whether an earlier directive stopped the run, and if so on which limit
-- and where: the directive boundary refuses the next one without starting
-- it, so that it records no trace ('L4.EvaluateLazy.nfDirectiveWith').
runStoppedAt :: Eval (Maybe (Budget, Maybe SrcRange))
runStoppedAt = liftIO . readIORef =<< asks (.runStopped)

-- | A directive went over a limit that stops the run: remember which, and
-- where, for the directives after it.
noteRunStopped :: Budget -> Maybe SrcRange -> Eval ()
noteRunStopped b at = do
  stoppedRef <- asks (.runStopped)
  liftIO (writeIORef stoppedRef (Just (b, at)))

-- | Start a directive with nothing armed, closed or applied, and its time
-- and allocation counted from now.
resetBudget :: Eval ()
resetBudget = do
  for_ [(.armings), (.closes), (.applications)] \ field -> do
    counter <- asks field
    liftIO (writeIORef counter 0)
  clockRef <- asks (.limitClock)
  limitInUse <- asks ((>>= (.megabytesInUse)) . (.directiveLimits))
  liftIO do
    now <- getMonotonicTime
    allocation <- getAllocationCounter
    kept <- case limitInUse of
      Nothing -> pure (MkKept 0 maxBound)
      Just limit -> do
        seems <- memoryHeld
        exact <- readIORef lastExactHeld
        -- what the last collection held counts the garbage of the evaluations before this one
        -- among the older data, so an evaluation that starts from it may keep that much more than the
        -- limit says. Where it is more than a quarter of the allowance above the last figure that
        -- a major collection gave, find out what is held; below that the figure is near enough, and
        -- a run of small evaluations pays no collection (legalese/l4-ide#1433)
        held <- if seems > exact + halfOf limit `div` 4
          then do
            performMajorGC
            now' <- memoryHeld
            writeIORef lastExactHeld now'
            pure now'
          else pure seems
        pure (MkKept held (held + halfOf limit))
    writeIORef clockRef (MkLimitClock limitCheckInterval now allocation kept)

-- | The limits on one directive: wall-clock seconds, megabytes allocated, and
-- megabytes in use. Unlike the counted budgets, none falls at the same place on
-- every run: the time depends on the machine and its load, the allocation and
-- the memory in use on the compiler, and the last also on when it is looked at.
data DirectiveLimits = MkDirectiveLimits
  { seconds :: !(Maybe Int)
  , megabytes :: !(Maybe Int)
  , megabytesInUse :: !(Maybe Int)
  }

-- | Steps left until the next check, the monotonic time and the thread's
-- allocation counter when the directive started, and what is known of the
-- memory it keeps.
data LimitClock = MkLimitClock !Int !Double !Int64 !Kept

-- | For 'InUse', in bytes: what the program held when the directive started, and
-- how much it may seem to hold before it is worth finding out exactly.
data Kept = MkKept { atStart :: !Word64, lookAt :: !Word64 }

-- | What the last collection made on purpose found held, in bytes ('resetBudget',
-- 'tickLimits'): the figure that a start is compared with, kept for the process.
{-# NOINLINE lastExactHeld #-}
lastExactHeld :: IORef Word64
lastExactHeld = unsafePerformIO (newIORef 0)

-- | What the program held at its last garbage collection, in bytes. After a minor
-- one that includes garbage among the older data, which only a major one finds.
-- 0 in a program that keeps no such statistics (one not started with @+RTS -T@,
-- which @l4@ is): there this limit is not kept.
memoryHeld :: IO Word64
memoryHeld = getRTSStatsEnabled >>= \ case
  True -> (.gcdetails_live_bytes) . gc <$> getRTSStats
  False -> pure 0

-- | What may be held under a limit of this many megabytes in use: half of it,
-- in bytes, since the garbage collector copies what it keeps.
halfOf :: Int -> Word64
halfOf limit = fromIntegral limit * 524_288

-- | How many machine steps pass between two readings of the clock and the
-- allocation counter: a step takes about a microsecond, so a few
-- milliseconds.
limitCheckInterval :: Int
limitCheckInterval = 4_096

-- | One machine step under these limits: every 'limitCheckInterval'
-- steps, stop the directive if it has run longer or allocated more than
-- its limit. The stop is an ordinary evaluation exception, so the stack
-- unwinds as for any other; for the opt-in limits the directive boundary then
-- stops the run, and no directive after it is evaluated (ruling L2). What is
-- kept is found out exactly, by a major collection, only when it may be too
-- much, and after that not before it has grown by as much again. The allocation is
-- read from the counter of the thread that runs the machine, which is the
-- thread doing the work, whichever thread the caller is on (#1018). A step
-- that runs one long Haskell computation (a huge power of a number) is not
-- interrupted until it ends.
tickLimits :: Eval ()
tickLimits = asks (.directiveLimits) >>= traverse_ \ lims -> do
  clockRef <- asks (.limitClock)
  MkLimitClock left started allocation kept <- liftIO (readIORef clockRef)
  if left > 0
    then liftIO (writeIORef clockRef (MkLimitClock (left - 1) started allocation kept))
    else do
      let resumeWith = liftIO . writeIORef clockRef . MkLimitClock limitCheckInterval started allocation
      resumeWith kept
      for_ lims.seconds \ limit -> do
        now <- liftIO getMonotonicTime
        when (now - started > fromIntegral limit) $
          userException (OverBudget (TimeLimit limit))
      for_ lims.megabytes \ limit -> do
        remaining <- liftIO getAllocationCounter
        when (allocation - remaining > fromIntegral limit * 1_048_576) $
          userException (OverBudget (MemoryLimit Allocated limit))
      for_ lims.megabytesInUse \ limit -> do
        seems <- liftIO memoryHeld
        when (seems > kept.lookAt) do
          held <- liftIO (performMajorGC *> memoryHeld)
          liftIO (writeIORef lastExactHeld held)
          if held > kept.atStart + halfOf limit
            then userException (OverBudget (MemoryLimit InUse limit))
            else resumeWith kept {lookAt = held + halfOf limit}
{-# INLINE tickLimits #-}

-- | What this directive has spent so far: obligations armed, obligations
-- closed, and function applications.
budgetSpent :: Eval (Int, Int, Int)
budgetSpent = do
  let readCounter field = liftIO . readIORef =<< asks field
  (,,) <$> readCounter (.armings) <*> readCounter (.closes) <*> readCounter (.applications)

-- | The inputs that reached a §4.3 site in this directive.
reachedUnknowns :: Eval [Term]
reachedUnknowns = liftIO . readIORef =<< asks (.unknownReached)

-- | Stuck on what an unknown value waits on.
stuckOn :: NonEmpty Term -> Eval a
stuckOn = userException . Stuck

-- | The names an unknown value waits on: the input itself, or every input
-- (and field of one) a term reads. 'Nothing' for a determined value.
unknownNames :: WHNF -> Maybe (NonEmpty Term)
unknownNames = \ case
  ValAssumed r ty -> Just (TInput r ty :| [])
  ValTerm t       -> case termNames t of
    (n : rest) -> Just (n :| rest)
    []         -> Nothing
  _               -> Nothing

-- | The term an unknown value is: an input, or a term. 'Nothing' for a
-- determined value.
unknownTerm :: WHNF -> Maybe Term
unknownTerm = \ case
  ValAssumed r ty -> Just (TInput r ty)
  ValTerm t       -> Just t
  _               -> Nothing

-- | The value a term is: a bare input stays the input it always was.
termValue :: Term -> WHNF
termValue = \ case
  TInput r ty -> ValAssumed r ty
  t           -> ValTerm t

-- | REFUSE: stop evaluation with the author's reason.
--
-- UNCATCHABLE, and that is the point. 'tryEval' is the only @try@ over an
-- 'EvalException' anywhere in the tree, and it is used only at the directive
-- boundary ('L4.EvaluateLazy.nfDirective', including its display-only pass
-- over the ledger AFTER the verdict is fixed, which turns a refusal into the
-- text of a refusal and never into a value) and in @withEvalClauses@ (which
-- rethrows). There is no user-facing catch construct, and A REFUSAL IS NEVER
-- TURNED INTO A VALUE: not by a CONSIDER arm, not by a boolean connective, not
-- by a WHERE\/LET binding. One frame does observe a refusal as it unwinds: the
-- right operand of a connective whose left operand is unknown
-- ('ConnectiveRight', and structural equality's 'EqConstructor' frames) turns
-- it into 'Stuck' on that left operand ('rewriteUnwinding';
-- UNKNOWN-EVALUATION-SPEC U13's interim), which is still no value and still
-- ends the directive. THIS IS AN INVARIANT, not an accident of the current
-- code: a static refusal analysis is only sound while it holds. A frame may
-- observe a refusal; nothing may resume evaluation with a value in its place.
-- Anything that adds a second @try@ (a TRY\/RECOVER construct, a service-level
-- resume) breaks it, and would also have to reckon with 'unwindFrame'\'s
-- docstring.
--
-- One thing now holds a refusal and goes on (NORM-LOG-SPEC §6.1, card S1): an
-- @ROR@ run in step, for the alternative it came from ('holdRefusal'). That is
-- no value either: the alternative is unwound as an exception unwinds it, what
-- the @ROR@ keeps is a slot that refused ('SlotRefused'), and the evaluation
-- that goes on is the other alternatives', never one with something in the
-- refusal's place. The refusal is the answer unless another alternative is
-- fulfilled, and the run then ends as it does for any refusal; or unless
-- another is still owed when the events end, and the answer is then what is
-- left of the @ROR@, with the refusal kept beside it as the expression
-- @REFUSE "reason"@, unevaluated ('refusedAlternative', S1's condition (3)):
-- no value either, so the invariant is not crossed. The catch is
-- 'raiseOrHold', which looks for the @ROR@ among the frames and catches
-- nothing; a refusal that is not held, or an error, still ends the
-- directive.
refuseWith :: Refusal -> Machine Config
refuseWith = raiseOrHold . RefusalException

pushFrame :: Frame -> Eval ()
pushFrame frame = do
  stackRef <- asks (.stack)
  limit <- asks (.maxFrameDepth)
  s <- liftIO (readIORef stackRef)
  if s.size >= limit
    then userException (StackOverflow limit)
    else do
      -- Emit the trace `Push` only once the frame is actually pushed. If we
      -- recorded it before the overflow check, a StackOverflow would leave a
      -- dangling Push (M Pushes / M+1 Pops) that later unbalances trace
      -- post-processing and crashes it.
      traceEval Push
      liftIO (writeIORef stackRef (MkStack (s.size + 1) (frame : s.frames)))

-- | 'pushFrame' for a frame the trace must not see: the run boundary of the
-- norm log ('EndNormRun'). Review of P2b, third gate: with the writer on, that
-- frame's 'Push', its 'Exit' and its 'Pop' moved the line a trace shows for an
-- operand of RAND or ROR that raises (the shapes of
-- @ok/trace-exception-in-operand.l4@, smucclaw/l4-ide#1118), which the writer
-- must never do: it is an observer. 'traceFrameExit' is the other half.
pushFrameUntraced :: Frame -> Eval ()
pushFrameUntraced frame = do
  stackRef <- asks (.stack)
  limit <- asks (.maxFrameDepth)
  s <- liftIO (readIORef stackRef)
  if s.size >= limit
    then userException (StackOverflow limit)
    else liftIO (writeIORef stackRef (MkStack (s.size + 1) (frame : s.frames)))

-- | 'traceEval' of an action that closes the frame on top of the stack, an
-- 'Exit' or a 'Pop', except for a frame pushed by 'pushFrameUntraced': the
-- trace sees the stack as if that frame were not on it. The stack is looked at
-- only while a trace is being recorded, so a run that records none pays
-- nothing. The one other @traceEval Pop@ ('forceIt', @notForced@) takes off the
-- 'UpdateThunk' frame pushed on the line before it, which is never an
-- 'EndNormRun', so it does not use this.
traceFrameExit :: EvalTraceAction -> Eval ()
traceFrameExit ta = do
  mtr <- asks (.evalTrace)
  case mtr of
    Nothing -> pure ()
    Just _  -> do
      stackRef <- asks (.stack)
      s <- liftIO (readIORef stackRef)
      case s.frames of
        EndNormRun {} : _ -> pure ()
        _                 -> traceEval ta

-- | Pops a stack frame (if any are left) and calls the continuation on it.
withPoppedFrame :: (Maybe Frame -> Eval a) -> Eval a
withPoppedFrame k = do
  traceFrameExit Pop
  stackRef <- asks (.stack)
  s <- liftIO (readIORef stackRef)
  case s.frames of
    []       -> k Nothing
    (f : fs) -> do
      liftIO (writeIORef stackRef (MkStack (s.size - 1) fs))
      k (Just f)
{-# INLINE withPoppedFrame #-}

-- | 'withPoppedFrame' for 'backward', which leaves an 'UpdateThunk' frame on
-- the stack for its own arm to drop once the thunk has its value. With the
-- frame popped first, an asynchronous exception between the pop and the write
-- left the thunk's blackhole mark with no frame to undo it
-- (smucclaw/l4-ide#1020); left on the stack, the frame restores the thunk if
-- the exception comes before the write, and 'restoreThunkOnUnwind' keeps the
-- value if it comes after.
withPoppedFrameKeepingUpdate :: (Maybe Frame -> Eval a) -> Eval a
withPoppedFrameKeepingUpdate k = do
  traceFrameExit Pop
  stackRef <- asks (.stack)
  s <- liftIO (readIORef stackRef)
  case s.frames of
    []       -> k Nothing
    (f : fs) -> do
      case f of
        UpdateThunk {} -> pure ()
        _              -> liftIO (writeIORef stackRef (MkStack (s.size - 1) fs))
      k (Just f)
{-# INLINE withPoppedFrameKeepingUpdate #-}

-- | Set the displaced cache of the 'UpdateThunk' frame on top of the stack.
setTopDisplaced :: (CtxReads, WHNF) -> Eval ()
setTopDisplaced d = do
  stackRef <- asks (.stack)
  liftIO (modifyIORef' stackRef \s -> case s.frames of
    UpdateThunk rf saved _ : fs -> MkStack s.size (UpdateThunk rf saved (Just d) : fs)
    _                           -> s)

-- | Drop the frame on top of the stack, which the caller has just read.
dropTopFrame :: Eval ()
dropTopFrame = do
  stackRef <- asks (.stack)
  liftIO (modifyIORef' stackRef \s -> case s.frames of
    []       -> s
    (_ : fs) -> MkStack (s.size - 1) fs)

getEvalTime :: Eval UTCTime
getEvalTime = asks (.evalTime)

getTracePolicy :: Eval TracePolicy
getTracePolicy = asks (.tracePolicy)

getSafeMode :: Eval Bool
getSafeMode = asks (.safeMode)

getAnswerInJust :: Eval Bool
getAnswerInJust = asks (.answerInJust)

-- | The budget an answer is read with: the whole list length limit for a
-- caller that hands the answer on, the shown one for every other
-- ('L4.EvaluateLazy.EvalConfig.readWholeAnswer'). The deep pin does not use it:
-- it reads to 'wholeReadBudget' ('pinKids').
getReadBudget :: Eval ReadBudget
getReadBudget = do
  whole <- asks (.readWholeAnswer)
  pure (if whole then wholeReadBudget else displayReadBudget)

getEntityInfo :: Eval EntityInfo
getEntityInfo = asks (.entityInfo)

getModuleUri :: Eval NormalizedUri
getModuleUri = asks (.moduleUri)

-- | Raw access to the temporal context — reserved for frame save\/restore
-- plumbing and cache validation. READER CONTRACT (T6): any code that lets an
-- axis's value influence a computed RESULT must instead go through the
-- @readTc*@ helpers below so the observation is recorded into the current
-- force span; a raw read that affects a result silently reintroduces the
-- stale-thunk bug. When adding a reader for a currently-latent axis
-- (tcValidTime etc.), add the corresponding field to 'CtxReads', an
-- instrumented reader, and flip the @temporal-under-valid-time-latent@
-- golden.
getTemporalContext :: Eval TemporalContext
getTemporalContext = do
  r <- asks (.temporalContext)
  liftIO (readIORef r)

putTemporalContext :: TemporalContext -> Eval ()
putTemporalContext ctx = do
  r <- asks (.temporalContext)
  liftIO (writeIORef r ctx)

-- | Record that an EVENT value (identified by its store address) is a copy
-- re-offered to a HENCE/LEST continuation, with its 'Reoffered' mark. See
-- the Contract5 expiry NOTE in 'backwardContractFrame'.
markReoffered :: Reference -> Reoffered -> Eval ()
markReoffered rf mark = do
  r <- asks (.reofferedEvents)
  liftIO (modifyIORef' r (Map.insert rf.address mark))

-- | Is this EVENT value a re-offered copy, and if so what is its mark?
-- (see 'markReoffered')
isReoffered :: Reference -> Eval (Maybe Reoffered)
isReoffered rf = do
  r <- asks (.reofferedEvents)
  liftIO (Map.lookup rf.address <$> readIORef r)

-- | How many hand-offs in a row a re-offered event may make to a
-- continuation whose deadline is no later than one it has already revealed
-- the expiry of, before the machine refuses the chain as one that cannot
-- end ('stalledChainRefusal'). Deliberately generous: a stalled layer costs
-- about a microsecond, and the number decides only how soon an ill-founded
-- chain is reported, not whether — a chain of DISTINCT layers is finite by
-- its syntax and never comes near it. See the Contract5 expiry NOTE.
maximumStalledReoffers :: Int
maximumStalledReoffers = 1_000

-- | What the machine says when a re-offered event has walked
-- 'maximumStalledReoffers' continuations in a row without the deadline
-- advancing: a continuation that names itself (or reaches itself) and is
-- already past its deadline when it is entered — a LEST, or a kept SHANT's
-- HENCE, with a non-positive @WITHIN@ (each counts from the missed deadline,
-- floored at the arming: 'clockR', and for the SHANT card A3 of 2026-10-09),
-- or an anchored deadline no later than the one just missed. Measured
-- 2026-11-20: @x MEANS PARTY Alice MUST NOT tick WITHIN 0 HENCE x@ on
-- @WAIT UNTIL 5@ is refused here (deadlines never past 0), as @MUST tick
-- WITHIN 0 LEST x@ is; with @WITHIN 1@ it runs to a value.
stalledChainRefusal :: (Rational -> Text) -> Rational -> Rational -> Text
stalledChainRefusal inst highWater stamp = Text.unwords
  [ "A chain of HENCE or LEST continuations has stalled: the event at " <> inst stamp
  , "has been handed on " <> Text.textShow maximumStalledReoffers <> " times in a row to"
  , "continuations whose deadlines never advanced past " <> inst highWater <> ","
  , "a deadline it had already revealed the expiry of, so no continuation this"
  , "chain reaches can ever be open to it. A continuation that names itself and"
  , "is already past its deadline when it is entered - a negative WITHIN, a"
  , "WITHIN 0 in a LEST or in the HENCE of a SHANT that was kept, or an"
  , "anchored deadline no later than the one just"
  , "missed - is such a chain. Give it a positive WITHIN, anchor it later than"
  , "the missed deadline, or end the chain with BREACH."
  , "(EVERY-EACH-QUANTIFIER-SPEC section 5.2.1.)"
  ]

-----------------------------------------------------------------------------
-- STATE-AS-LEDGER: the ledger operations as direct 'Eval' actions.
--
-- These used to be 'Machine' GADT constructors (TellEvent, CurrentLedger,
-- PartyLedger, OfficialLedger, GetCurrentParty, PutCurrentParty) dispatched by
-- 'interpMachine'. On the direct-Eval evaluator they are plain functions that
-- read/write the two 'EvalState' IORef fields ('envLedger', 'currentParty').
-- They live here (not in EvaluateLazy.hs) so 'runRecord'/'finishRead'/the
-- backward frame arms can call them without an import cycle.
-----------------------------------------------------------------------------

-- | Read an IORef-typed 'EvalState' field. (origin/main has no generic
-- readRef/writeRef helper, so we provide small local ones.)
readEvalRef :: (EvalState -> IORef a) -> Eval a
readEvalRef f = asks f >>= liftIO . readIORef

-- | Write an IORef-typed 'EvalState' field.
writeEvalRef :: (EvalState -> IORef a) -> a -> Eval ()
writeEvalRef f !x = asks f >>= liftIO . flip writeIORef x

-- | Append an event to the appropriate ledger (M4 routing).
--
-- A @RECORD@ ('RouteOwn') lands in the /current acting party's/ own ledger
-- (keyed by 'currentParty', defaulting to 'anonymousParty' at top level). A
-- @COMMIT@/@ATTEST@ ('RouteOfficial') lands in the shared official record.
-- Modeled on 'traceEval', but non-optional: every write is recorded, newest-last.
tellEventRouted :: EventRoute -> LedgerEvent -> Eval ()
tellEventRouted route ev = do
  refuseEffectUnderUnknown
  noteLedgerWrite -- a write POISONS the current force span (T6+ledger): write-once
  case route of
    RouteOfficial ->
      changeStore (storeAppendOfficial ev)
    RouteOwn -> do
      party <- actingKey
      changeStore (storeAppendOwn party ev)
    -- ADVISE (a recipient-qualified RECORD; first called NOTIFY v1): the acting
    -- party performs the write, but the event lands in the NAMED recipient's
    -- own ledger (keyed by 'keyParty', the same key a cross-party @RECALL@
    -- reads). 'storeAppendOwn' already takes a 'Text' key — we simply pass the
    -- recipient key instead of the acting party.
    RouteNotify recipientKey ->
      changeStore (storeAppendOwn recipientKey ev)

-- | Review of P2b, B1: note the event stamp a guard is about to be matched
-- at, so the horizon of a read reaches it (the entry for the event is not
-- written until the event is decided).
noteHorizon :: WHNF -> Eval ()
noteHorizon = \ case
  ValNumber t -> whenDeonticLog \ l -> when l.dlWriteFates $
    liftIO (modifyIORef' l.dlHorizon (Just . maybe t (max t)))
  _ -> pure ()

-- | Note that a guard is matched at an event of this stamp, by the address of the event stream at
-- that event (its acts can be the same constant, its position cannot): two events at one stamp
-- share it ('dlEventStamps'; legalese/l4-ide#1456).
noteEventAt :: WHNF -> Reference -> Eval ()
noteEventAt time stream = case time of
  ValNumber t -> whenDeonticLog \ l -> when l.dlWriteFates $
    liftIO (modifyIORef' l.dlEventStamps (Map.insertWith Set.union t (Set.singleton stream.address)))
  _ -> pure ()

-- | Review of P2b, B2 and S2: a contract value applied to its time and events
-- while no run is on the stack starts a run. The run's reads see the norms
-- the run writes from here on (not those of an earlier run in the same
-- directive), and 'EndNormRun' closes it. An operand or a continuation is
-- applied inside a run, at depth 1, and starts nothing.
beginNormRun :: WHNF -> [Reference] -> Eval ()
beginNormRun val rs = when (startsRun val) $ whenDeonticLog \ l -> when l.dlWriteFates do
  depth <- liftIO (readIORef l.dlRunDepth)
  when (depth == 0) do
    -- review of P2b, second review, finding 1: the run before this one has
    -- ended, and a root norm of it that saw no event is still waiting for its
    -- clock (the writer never forces one). Written now, as the end of the
    -- directive writes it, it is in the log before this run's window begins;
    -- left waiting, this run's first read forced and wrote it inside the
    -- window, and the read counted another run's norm
    flushArmedFinal l
    liftIO (writeIORef l.dlRunDepth 1)
    store <- readEvalRef (.envLedger)
    liftIO (writeIORef l.dlRunStart (length (toList store.normLedger)))
    liftIO (writeIORef l.dlResumedRun FreshRun)
    liftIO (writeIORef l.dlHorizon Nothing)
    accRef <- asks (.ctxReads)
    before <- liftIO ((.crNormRead) <$> readIORef accRef)
    -- not 'pushFrame': the trace does not see this frame ('pushFrameUntraced')
    pushFrameUntraced (EndNormRun before)
  where
    startsRun = \ case
      ValObligation {} -> twoArgs
      ValQuantified {} -> twoArgs
      ValROp {}        -> twoArgs
      _                -> False
    twoArgs = length rs == 2

-- | The run is over: the entries it wrote that were waiting for a clock are
-- written, the next run starts at depth 0, and the force span that holds the
-- run is no longer marked as having read the norm log, because the run's
-- value is a function of the contract, the time and the events, not of the
-- log it read as it ran (a marked span was never cached, and a run asked
-- twice ran twice and wrote every fate twice: review of P2b, S2).
endNormRun :: Bool -> Eval ()
endNormRun before = do
  whenDeonticLog \ l -> when l.dlWriteFates do
    flushArmed l
    liftIO (writeIORef l.dlRunDepth 0)
  accRef <- asks (.ctxReads)
  liftIO (modifyIORef' accRef \ r -> r { crNormRead = before })

-- | NORM-LOG-SPEC N4b: before the log is read, write what the writer holds
-- back, forcing the arming clock of every norm whose @Armed@ entry still waits
-- for it. The writer never forces ('tellArmed'), and a root norm's clock is
-- forced when its first event is taken: after the event's own time is
-- evaluated, and before any guard of the event is. So a read in a guard needs
-- only the flush (R14), and a read in the event's time needs the forcing
-- (R16); either would otherwise see a log without the norm and answer "no".
-- A read is the one place that may force: its answer is the log as it is now.
readNormForcing :: ReadWord -> Rational -> BearerPattern -> DeonticModal -> Resolved -> ReadBranch -> Maybe SrcRange -> Machine Config
readNormForcing word d who modal con branch site = do
  mlog <- asks (.deonticLog)
  case mlog of
    -- the parties of the norms that the machine forced and did not work out: a read asks
    -- whose a norm is, and a party the log knows only as written cannot be told from
    -- another. The log never forces; the read is the place that may
    Just l | l.dlWriteFates -> do
      parties <- liftIO (readIORef l.dlParties)
      stuck <- filterM (fmap isNothing . peekBearer) (Map.elems parties)
      bearersWorkedOut stuck word d who modal con branch site
    _ -> readNormClocks word d who modal con branch site

-- | Work out the parties of norms of the log one after the other, then go on with the read.
bearersWorkedOut :: [WHNF] -> ReadWord -> Rational -> BearerPattern -> DeonticModal -> Resolved -> ReadBranch -> Maybe SrcRange -> Machine Config
bearersWorkedOut todo word d who modal con branch site = case todo of
  []     -> readNormClocks word d who modal con branch site
  p : ps -> keyParty p (KeyBearers ps word d who modal con branch site)

isBearers :: KeyUse -> Bool
isBearers = \ case { KeyBearers {} -> True; _ -> False }

readNormClocks :: ReadWord -> Rational -> BearerPattern -> DeonticModal -> Resolved -> ReadBranch -> Maybe SrcRange -> Machine Config
readNormClocks word d who modal con branch site = do
  mlog <- asks (.deonticLog)
  case mlog of
    Just l | l.dlWriteFates -> do
      pending <- liftIO (readIORef l.dlPendingArmed)
      unforced <- firstUnforced (reverse pending)
      case unforced of
        Just time -> do
          pushFrame (ReadNorm3 word d who modal con branch site)
          continueRef time
        Nothing -> flushArmed l >> finishNormRead word d who modal con branch site
    _ -> finishNormRead word d who modal con branch site
  where
    firstUnforced [] = pure Nothing
    firstUnforced ((_, time, _, _) : rest) = peekWHNF time >>= \ case
      Nothing -> pure (Just time)
      Just _  -> firstUnforced rest

-- | Finish a read of the norm log (NORM-LOG-SPEC N4b): the pure reader over
-- the entries written so far, as at the instant. A read is only meaningful
-- when the writer is on, so a run that reaches one without it says so, by
-- name, instead of answering "nothing is outstanding" from an empty log (the
-- checker's switch, 'L4.EvaluateLazy.moduleReadsNormLog', is the first line
-- of defence; this is the second). A refusal of the reader (a party the
-- machine never forced, an entry with no instant) is a run-time error naming
-- the norm, never a smaller answer (N7 rule 4).
finishNormRead :: ReadWord -> Rational -> BearerPattern -> DeonticModal -> Resolved -> ReadBranch -> Maybe SrcRange -> Machine Config
finishNormRead word d who modal con branch site = do
  mlog <- asks (.deonticLog)
  case mlog of
    Just l | l.dlWriteFates -> do
      -- the value of a read depends on the norm log as it is now, and the log
      -- grows between two guards at one instant: a thunk that holds a read
      -- must not be served at a later guard (R12; 'crNormRead' vetoes 'validFor')
      noteCtxRead noReads { crNormRead = True }
      -- every entry of a norm says the party that any of them, or the machine, knows
      completeBearers l
      -- a read inside an operand of RAND, ROR or EVERY is answered from the
      -- log as the operands left it at earlier events, deadlines settled
      -- first (NORM-LOG-SPEC N20), and refused by name where a sibling's entry
      -- at the same event could decide it (N19): the check on two sides, as
      -- for a RECALL ('checkNormRead'; STATES, condition 5, 2026-12-26)
      store <- readEvalRef (.envLedger)
      -- review of P2b, B2: the entries of this run only; a second run in one
      -- directive (EVALTRACE twice) has its own norms
      start <- liftIO (readIORef l.dlRunStart)
      let entries = [ e | Fate e <- drop start (toList store.normLedger) ]
          pat = readPattern who modal (nameToText (getOriginal con)) branch
          acts = nameToText (getOriginal con)
      -- a run that goes on from an earlier one (the residual of an @EVALTRACE@ applied to
      -- more events) does not have that run's record, and a read whose answer could turn
      -- on it is refused, not answered "no" (NORM-LOG-SPEC N11: a run keeps its own record;
      -- the GM session's decision of 2026-12-26, pending Meng's review, on the treaty cut in two calls). The answer could turn on
      -- it where the earlier record holds a norm the read matches by action and modal.
      resumed <- liftIO (readIORef l.dlResumedRun)
      let before = [ e | Fate e <- take start (toList store.normLedger), NormRead.shapeMatches pat e ]
      -- a residual another evaluation left has its record nowhere in this log: nothing can say
      -- whether the answer turns on it, so every read is refused
      when (resumed == ResumedElsewhere) $ userException $ UserError $
        "a norm-log read (" <> readWordText word <> ") cannot be answered: this run goes on from a contract that another evaluation left, whose record this evaluation does not have, "
        <> "so what the read says could turn on it. Each run keeps its own record (NORM-LOG-SPEC N11): ask the whole trace in one run."
      when (resumed == ResumedHere && not (null before)) $ userException $ UserError $
        "a norm-log read (" <> readWordText word <> ") cannot be answered: this run goes on from an earlier one, whose record it does not have, and that record holds "
        <> Text.pack (show (length before)) <> (if length before == 1 then " entry for `" else " entries for `") <> acts <> "` that the read matches, so what it says could turn on " <> (if length before == 1 then "it. " else "them. ")
        <> "Each run keeps its own record (NORM-LOG-SPEC N11): ask the whole trace in one run, or read where only this run's norms matter."
      -- an ending line asks about the part it ends, and a side of that which has not
      -- started has written nothing
      unseen <- unseenInPart (const True)
      when unseen $ userException $ UserError $
        "a norm-log read (" <> readWordText word <> ") cannot be answered: it is asked in a line that ends a part of the contract, and an AND or OR in that part runs one side after the other,"
        <> " because a side could read an input that nobody supplied, so the record does not have the second side yet. Supply the input."
      -- filed under each action the answer depends on (review of 2026-12-26, F1)
      -- a read at an event whose stamp another event shares cannot tell a decision of the
      -- other from one of its own (legalese/l4-ide#1456): the check refuses where it could
      -- matter, by name
      tieStamp <- do
        h <- liftIO (readIORef l.dlHorizon)
        stamps <- liftIO (readIORef l.dlEventStamps)
        pure (maybe False (\ t -> maybe False ((> 1) . Set.size) (Map.lookup t stamps)) h)
      -- a compound's outcome can change the answer of only three words (four, for the fulfilment of an ROR that settled a choice: 'settles'), and only of a read that
      -- matches a norm of the log: a read that matches none says "no" whatever any compound
      -- decided (#1450, remedy 1), so it is no read of a compound's outcome. What a sibling
      -- arms or fails is still checked, in the cell of the action the read names
      let couldMatch = NormRead.patternCouldMatch pat entries
          sensitive = word `elem` [ReadOutstanding, ReadUncured, ReadRepaired] && couldMatch
          -- no test reaches what 'settles' turns on (see 'checkNormWrite'); it is kept because it can only refuse
          settles = word `elem` [ReadOutstanding, ReadEverFailed, ReadUncured, ReadRepaired] && couldMatch
      for_ (NormRead.readCells word pat entries) \ cell ->
        siblingCheck (checkNormRead acts cell d sensitive settles tieStamp site)
      -- review of P2b, B1: an instant the run has not reached is not in the
      -- log yet. The latest instant the run has been at is the later of the
      -- entries' and the event a guard is being matched at
      stamp <- liftIO (readIORef l.dlHorizon)
      let horizon = case catMaybes [stamp, NormRead.readHorizon entries] of
            [] -> Nothing
            ts -> Just (maximum ts)
      when (maybe True (d >) horizon) $ userException $ UserError $
        "a norm-log read (" <> readWordText word <> ") cannot be answered: " <> NormRead.prettyRefusal (NormRead.FutureInstant d horizon)
      let drops = [ NormRead.MkDrop sc i st.stSeen | ((sc, i), st) <- Map.toList store.dropped ]
      case answerReadWith drops word d pat entries of
        Left r  -> userException (UserError ("a norm-log read (" <> readWordText word <> ") cannot be answered: " <> NormRead.prettyRefusal r))
        Right b -> continueBackward (ValBool b)
    _ -> readEvalRef (.moment) >>= \ case
      -- worked out again as of a record, after the run: the log of the run is not there
      Just _  -> userException (UserError ("a norm-log read (" <> readWordText word <> ") is in a value that a record holds, and the value was not worked out when the record was made"
        <> " (its first " <> Text.textShow recordingSteps <> " steps were not enough), so the question is asked now, after the run, when there is no norm log to read."
        <> " Ask the question where the record is made, or earlier in the run."))
      Nothing -> userException (UserError ("a norm-log read (" <> readWordText word <> ") ran with the norm log switched off, so it would see no norms"))

-- | Read the /current acting party's/ own ledger (M1.5 @RECALL@ semantics).
currentLedgerEval :: Eval Ledger
currentLedgerEval = do
  refuseWhileWorkingOutEarly
  noteLedgerRead -- a RECALL marks the span as a ledger READ: snapshot per scope
  party <- actingKey
  noteBareLedgerRead party
  storeOwnLedger party <$> readStore

-- | Read a NAMED party's own ledger (M4.5 cross-party @RECALL@).
partyLedgerEval :: Text -> Eval Ledger
partyLedgerEval key = do
  refuseWhileWorkingOutEarly
  noteLedgerRead -- see 'currentLedgerEval'
  storeOwnLedger key <$> readStore

-- | Read the shared official record (M4.5 @RECALL OFFICIAL's@).
officialLedgerEval :: Eval Ledger
officialLedgerEval = do
  refuseWhileWorkingOutEarly
  noteLedgerRead -- see 'currentLedgerEval'
  (.officialLedger) <$> readStore

-- | The ledgers as a read sees them: as they are, or as they were at the moment that a
-- part of a recorded value is being worked out as of.
readStore :: Eval LedgerStore
readStore = maybe (readEvalRef (.envLedger)) (pure . (.ledger)) =<< readEvalRef (.moment)

-- | Their version, for a cached value that holds a read.
readVersion :: Eval Int
readVersion = maybe (storeVersion <$> readEvalRef (.envLedger)) (pure . (.version)) =<< readEvalRef (.moment)

-- | Write to the ledgers. Not from a part of a recorded value that is worked out later:
-- its record would be made at that moment, and land after those that were made since.
changeStore :: (LedgerStore -> LedgerStore) -> Eval ()
changeStore f = readEvalRef (.moment) >>= \ case
  Just m  -> userException (UserError (recordsLate m.record))
  Nothing -> asks (.envLedger) >>= \ store -> liftIO (modifyIORef' store f)

-- | The party whose HENCE/LEST we are currently inside (M4): as it was handed over,
-- or, once a read or a write of its own ledger has needed it, its key ('keyParty').
getCurrentParty :: Eval (Maybe WHNF)
getCurrentParty = readEvalRef (.currentParty)

-- | Set the current acting party (M4); restored via a 'RestoreCurrentParty' frame.
putCurrentParty :: Maybe WHNF -> Eval ()
putCurrentParty = writeEvalRef (.currentParty)

-- | The key of the acting party's own ledger, if it has been worked out; until then
-- a text that is no ledger's key, for it holds the addresses of the party's fields.
actingKey :: Eval Text
actingKey = maybe anonymousParty partyKeyWHNF <$> getCurrentParty

-- | Work out the acting party's key if all of it has been evaluated, so that a value
-- which holds a bare @RECALL@ is known to be this party's ('ledgerNow').
keyActing :: Eval ()
keyActing = getCurrentParty >>= \ case
  Nothing             -> pure ()
  Just (ValString _)  -> pure ()
  Just party          -> liftIO (readWhole party) >>= traverse_ \ whole -> unless (hasNoEquality whole) $
    putCurrentParty . Just . ValString =<< registerParty whole

-- | The key of a party that has been evaluated, which is known from here on.
registerParty :: Value NF -> Eval Text
registerParty whole = do
  key <- (`partyKeyIn` whole) <$> readEvalRef (.parties)
  known <- asks (.parties)
  liftIO (modifyIORef' known (knownParty key whole))
  pure key

-- | The acting party as a record's provenance names it, evaluating nothing: a part
-- that has not been evaluated prints as @…@.
actingName :: Eval Text
actingName = getCurrentParty >>= \ case
  Nothing            -> pure anonymousParty
  Just (ValString t) -> pure t
  Just v             -> peekNF v >>= pure . \ case
    MkNF w  -> partyKey w
    Omitted -> partyKeyWHNF v

-- ----------------------------------------------------------------------------
-- Whose ledger (legalese/l4-ide#1162; 'L4.EvaluateLazy.PartyKey')
-- ----------------------------------------------------------------------------

-- | Work out the key of a party's ledger, and go on. What of the party has not been
-- evaluated is evaluated first, so a party that cannot be worked out stops the read or
-- the write, and is not given a ledger of its own that nobody finds again. A party with
-- no parts, as most are, takes no step.
keyParty :: WHNF -> KeyUse -> Machine Config
keyParty party = wholeParty party (toList party) maximumPartyParts

wholeParty :: WHNF -> [Reference] -> Int -> KeyUse -> Machine Config
wholeParty party todo left next = case todo of
  _ | left <= 0 -> userException $ UserError
        ("I cannot tell whose record this is: the party has more than " <> Text.textShow maximumPartyParts <> " parts.")
  [] -> do
    whole <- liftIO (readWhole party) >>= maybe (internalException (RuntimeTypeError "a party was not evaluated whole")) pure
    when (hasNoEquality whole && not (isBearers next)) $ userException $ UserError $ Text.unwords
      [ case next of { KeyNormRead {} -> "I cannot tell which party this is:"; _ -> "I cannot tell whose record this is:" }
      , "the party,", partyKey whole <> ","
      , "holds a value that EQUALS cannot compare, such as a function." ]
    case next of
      -- the text the log keeps for a bearer is made from the whole party the same way
      -- ('peekBearer'), and a question registers nobody: no ledger is the party's
      KeyNormRead word d modal con branch site -> readNormForcing word d (BearerIs (partyKey whole)) modal con branch site
      KeyBearers rest word d who modal con branch site -> bearersWorkedOut rest word d who modal con branch site
      _ -> do
        key <- registerParty whole
        keyKnown key next
  r : rest -> readThunk r >>= \ case
    WHNF v -> wholeParty party (toList v <> rest) (left - 1) next
    _      -> do
      pushFrame (WholeParty party rest (left - 1) next)
      continueRef r

-- | Go on with what waited for the key.
keyKnown :: Text -> KeyUse -> Machine Config
keyKnown key = \ case
  KeyRecipient cell valExpr env isOfficial mHence site -> do
    pushFrame (Record1 valExpr env isOfficial mHence (Just key) site)
    continueExpr env cell
  KeyRead cellVal mode site -> do
    ledger <- partyLedgerEval key
    finishRead mode cellVal (OwnKey key) site ledger
  KeyOwnRead cellVal mode site -> do
    acting
    ledger <- currentLedgerEval
    finishRead mode cellVal (OwnKey key) site ledger
  KeyOwnWrite cellVal val env mHence site -> do
    acting
    runRecord cellVal val False env mHence Nothing site
  KeyNormRead word d modal con branch site -> readNormForcing word d (BearerIs key) modal con branch site
  KeyBearers rest word d who modal con branch site -> bearersWorkedOut rest word d who modal con branch site
  where
    -- the next read or write of this party finds the key
    acting = putCurrentParty (Just (ValString key))

-- | A read of one party's ledger, where another's might be the same party's: a part
-- that nobody supplied decides it. The read then waits on that part, as @EQUALS@ does,
-- and does not answer as if they were two. A party that is only a name nobody gave a
-- value, such as a section's @GIVEN tenant@, keeps the ledger of its name, and two
-- names are two parties, as they always were (both: decided by Claude 2026-12-25,
-- pending Meng's review).
checkWhoseCell :: Text -> LedgerStore -> Path -> Machine ()
checkWhoseCell key store cell = do
  ps <- readEvalRef (.parties)
  when ps.unsure $
    for_ (nonEmpty (nubTerms (concat (mapMaybe (alike ps) (Map.toList store.ownLedgers))))) stuckOn
  where
    alike ps (other, led)
      | other == key || Text.null other || Text.null key = Nothing
      | not (any (\ case { Assign path _ _ -> path == cell; _ -> False }) led) = Nothing
      | otherwise = concatMap waitsOn <$> mightBeSame (formOf key ps) (formOf other ps)

-- | The inputs an unknown value waits on.
waitsOn :: Value NF -> [Term]
waitsOn = \ case
  ValAssumed r ty -> [TInput r ty]
  ValTerm t       -> termNames t
  _               -> []

-- ----------------------------------------------------------------------------
-- The sibling-read check (smucclaw/l4-ide#1069; 'L4.EvaluateLazy.SiblingReads').
--
-- The machine keeps, beside the ledger, which compound operand the evaluation
-- is in and the contract instant it is at, and asks the check at every ledger
-- read and write made inside an operand. Outside every compound nothing is
-- logged and nothing is compared.

-- | One step of the check: refuse on a 'Left', else keep the new state.
siblingCheck :: ((Rational -> Text) -> SiblingState -> Either Text SiblingState) -> Eval ()
siblingCheck = siblingCheckWith False

-- | 'siblingCheck', also when the write is made outside every compound: a
-- compound's outcome is written there when the outermost compound decides, and the
-- reads made inside compounds before it was written are what it is compared with.
siblingCheckWith :: Bool -> ((Rational -> Text) -> SiblingState -> Either Text SiblingState) -> Eval ()
siblingCheckWith outsideToo stepIt = do
  sref <- asks (.siblings)
  st0 <- liftIO (readIORef sref)
  when (outsideToo || inCompound st0) do
    -- a compound time that was a thunk may have been evaluated since, by an
    -- event the operands scanned: read it now, so that what was logged at the
    -- compound's start gets its instant
    tref <- asks (.siblingStarts)
    pending <- liftIO (readIORef tref)
    known <- for (IntMap.toList pending) \ (s, t) -> fmap (s,) <$> peekClock t
    let found = catMaybes known
        st = foldl' (\ acc (s, c) -> startKnown s c acc) st0 found
    unless (null found) $
      liftIO (writeIORef tref (foldl' (flip IntMap.delete) pending (map fst found)))
    -- a refusal prints its instants on the directive's clock (Time Units
    -- U4): as dates on a dated trace
    inst <- instantRenderer
    case stepIt inst st of
      Left msg  -> writeEvalRef (.sidesClash) True >> userException (UserError msg)
      Right st' -> liftIO (writeIORef sref st')

-- | The contract instant the evaluation is now at, when it is inside a
-- compound's operand: an event's stamp, a hand-off's clock, or the time an
-- obligation was armed at. A clock that is still a thunk is left as it was:
-- the check never forces anything here.
noteClock :: Reference -> Eval ()
noteClock t = do
  sref <- asks (.siblings)
  st <- liftIO (readIORef sref)
  when (inCompound st) do
    mclock <- peekClock t
    for_ mclock \ c -> liftIO (writeIORef sref st {ssClock = At c})

-- | 'noteClock' for a clock already forced.
noteClockWHNF :: WHNF -> Eval ()
noteClockWHNF = \ case
  ValNumber c -> do
    sref <- asks (.siblings)
    liftIO (modifyIORef' sref \ st -> if inCompound st then st {ssClock = At c} else st)
  v -> datedClockGuard "the sibling-read check's clock" v

-- | Walk everything reachable from an @ROR@ alternative, its expression or
-- residual, and every definition, closure, continuation and argument
-- reachable from it through the heap, without forcing anything (an unforced
-- thunk is read as its expression), calling the first function on every
-- expression and the second on every value met. The walk ends once the test
-- given says that it has found what it was for.
--
-- A residual's right operand is walked before its left. A contract that
-- re-arms itself in the right side of an @ROR@ leaves, call after call, a
-- longer chain of residuals nested to the right, with the rule it re-arms
-- itself through at the far end: that way round a test that the rule
-- satisfies costs one look per link, and not the walk of every side that was
-- lost on the way.
walkReachable :: Eval Bool -> Environment -> MaybeEvaluated -> (Expr Resolved -> Eval ()) -> (WHNF -> Eval ()) -> Eval ()
walkReachable enough env0 alt onExpr onVal = do
  seen <- liftIO (newIORef Set.empty)
  let unlessFound act = enough >>= \ found -> unless found act
      goExpr env e = unlessFound do
        onExpr e
        for_ (Lint.namesIn e) \ u -> for_ (Map.lookup u env) goRef
      goRef rf = unlessFound do
        visited <- liftIO (readIORef seen)
        unless (Set.member rf.address visited) do
          liftIO (writeIORef seen (Set.insert rf.address visited))
          liftIO (readIORef rf.pointer) >>= \ case
            Unevaluated _ e env  -> goExpr env e
            WHNFWhen _ v e env   -> goExpr env e >> goVal v
            WHNF v               -> goVal v
      goVal v = unlessFound do
        onVal v
        case v of
          ValClosure _ body env -> goExpr env body
          ValObligation env _ act _ _ followup lest -> do
            traverse_ (goExpr env) (Lint.actionExprs act)
            goExpr env followup
            traverse_ (goExpr env) lest
          ValROp env _ l r -> for_ [r, l] (either (goExpr env) goVal)
          ValHeld _ whole -> goVal whole
          ValGroup _ grp -> do
            traverse_ (goExpr grp.env) (Lint.deontonExprs grp.rule)
            traverse_ goVal grp.left
          ValQuantified env d -> traverse_ (goExpr env) (Lint.deontonExprs d)
          _ -> pure ()
        -- the references a value holds (list cells, constructor fields,
        -- partial applications, an obligation's evaluated parts). A compound's
        -- are its sides', which have been walked
        case v of
          ValROp {}  -> pure ()
          ValHeld {} -> pure ()
          _          -> unlessFound (traverse_ goRef (toList v))
  either (goExpr env0) goVal alt

-- | Every record an @ROR@ alternative the machine did not run could have
-- made: the @RECORD@s, @COMMIT@s and @ADVISE@s in its expression or residual,
-- and in everything reachable from it ('walkReachable'). Over-approximates,
-- as reachability does: a record behind a branch the alternative would never
-- take still counts.
possibleWrites :: Environment -> MaybeEvaluated -> Eval [PossibleWrite]
possibleWrites env0 alt = do
  found <- liftIO (newIORef Set.empty)
  walkReachable (pure False) env0 alt
    (\ e -> liftIO $ modifyIORef' found (Set.union (Set.fromList
      [ MkPossibleWrite official cell site verb | (official, cell, site, verb) <- Lint.writeSitesIn e ])))
    (\ _ -> pure ())
  Set.toList <$> liftIO (readIORef found)

-- | Should an @ROR@ alternative keep the @ROR@ off the in-step path
-- (NORM-LOG-SPEC N17)? Yes if anything reachable from it could read an input
-- that is not known: the order an undetermined alternative takes (card S1, and
-- UNKNOWN-EVALUATION-SPEC U14, which is proposed, not landed) is not built, and
-- in step the run would end at the event where the input is read, where one
-- after the other a fulfilled left alternative answers first. An alternative
-- that could refuse does not hold the @ROR@ back since card S1's held refusal
-- was built ('holdRefusal'), and nor does one that could write a record: a
-- plain @RECALL@ skips what a dropped alternative wrote (N18, 'plainView').
-- Over-approximates, as 'walkReachable' does.
heldBackFromStep :: Environment -> MaybeEvaluated -> Eval Bool
heldBackFromStep env0 alt = do
  hit <- liftIO (newIORef False)
  let flag b = when b (liftIO (writeIORef hit True))
  walkReachable (liftIO (readIORef hit)) env0 alt
    (\ _ -> pure ())
    (\ v -> flag (case v of
                    ValAssumed {} -> True
                    ValTerm {}    -> True
                    _             -> False))
  liftIO (readIORef hit)

-- | Back to the operand path and clock a compound was applied under.
restoreSibling :: OperandPath -> Clock -> [Host] -> Eval ()
restoreSibling path clock hosts = do
  sref <- asks (.siblings)
  liftIO (modifyIORef' sref \ st -> st {ssPath = path, ssClock = clock, ssHosts = hosts})

-- | @EVALTRACE@ begins a run inside a side of a compound. The run has a clock of
-- its own: put back the side's when it has ended, or what the side does next
-- would be ordered by the instant at which the run ended (legalese/l4-ide#1318).
--
-- If the side needs the run for a value, as in a @COMMIT@, or for a condition, as
-- in a @PROVIDED@, what the run reads and records is made, as the other side sees
-- it, when the side needs it ('beginInnerRun'; legalese/l4-ide#1332). If the
-- side goes on with what the run leaves, the run is the side's own past, and keeps
-- its instants.
enterInnerRun :: Machine ()
enterInnerRun = do
  st <- readEvalRef (.siblings)
  when (inCompound st) do
    stack <- liftIO . readIORef =<< asks (.stack)
    pushFrame (RestoreSibling st.ssPath st.ssClock st.ssHosts)
    unless (goneOnWith stack.frames) do
      sref <- asks (.siblings)
      liftIO (modifyIORef' sref beginInnerRun)
  where
    -- the value is the contract that a side is about to run on a time and events
    goneOnWith frames = case dropWhile (\ f -> passesOnFrame f || restoresTemporal f) frames of
      App1 {} : _                  -> True
      App1Operand {} : _           -> True
      ContractFrame Handoff {} : _ -> True
      _                            -> False

-- | Put back the sibling-read check's 'ssBehind' ('RestoreBehind').
restoreBehind :: Int -> Eval ()
restoreBehind n = do
  sref <- asks (.siblings)
  liftIO (modifyIORef' sref \ st -> st {ssBehind = n})

-- | Where an operand of a compound is written, for telling its side from another's
-- ('nkSides'). Not for an operand that arrived as a value.
operandAt :: MaybeEvaluated -> Maybe SrcRange
operandAt = \ case
  Left e -> rangeOf e
  Right _ -> Nothing

-- | How a message names one operand of a compound: the rule it names, the
-- line it is written on, or, for an @EVERY@'s member, the member.
operandLabel :: Text -> MaybeEvaluated -> Text
operandLabel side = \ case
  Left (App _ r []) -> backquoted (prettyLayout r)
  Left (Var _ r)    -> backquoted (prettyLayout r)
  Left e | Just rng <- rangeOf e -> "the " <> side <> " side (line " <> Text.textShow (lineOf rng) <> ")"
  Right (ValObligation _ (Right p) _ _ _ _ _) -> partyKeyWHNF p <> "'s obligation"
  _ -> "the " <> side <> " side"
  where
    -- a rule's name as written, always quoted, so it never starts a sentence bare
    backquoted t = if "`" `Text.isPrefixOf` t then t else "`" <> t <> "`"

-- | A compound ('ValROp') meets its @[time, events]@: open a scope for the
-- sibling-read check at the compound's own time, then run the left operand
-- over the events; 'RBinOp1' runs the right one over the same events, and
-- 'RestoreSibling' closes the scope once 'RBinOp2' has combined them.
--
-- The time is read, never forced: forcing it here changed what @l4 explore@
-- could see of a compound whose time nothing else forces (measured on
-- @jl4/examples/ok/every/run-after.l4@), and the check must change nothing
-- for operands that do not read each other's records. While the time is
-- still a thunk, an access at the compound's start is logged against the
-- start ('StartOf'), and 'siblingCheck' fills in the instant once something
-- else has evaluated the time; an access whose instant is never known counts
-- as simultaneous with every other, so the check errs towards refusing.
--
-- A @RAND@ applied to a time and a stream runs its operands in step
-- ('lockstepNext'), with or without an evaluation trace. So does an @ROR@
-- (NORM-LOG-SPEC N17), unless an alternative holds it back by reading an
-- input that is not known ('heldBackFromStep').
startCompound :: Environment -> RBinOp -> MaybeEvaluated -> MaybeEvaluated -> [Reference] -> Maybe (Type' Resolved) -> Machine Config
startCompound env0 op rexpr1 rexpr2 rs appType = do
  clock <- case rs of
    t : _ -> peekClock t
    []    -> pure Nothing
  stepOn <- asks (.operandsInStep)
  sref <- asks (.siblings)
  outer <- liftIO (readIORef sref)
  -- a compound an earlier run left open, which goes on as it ran then
  let known = do
        mark <- Map.lookup lifecycleScopeUnique env0
        (s, sc) <- knownScope mark outer
        pure (mark, s, sc.scLockstep)
  -- NORM-LOG-SPEC N17: an ROR runs in step too, unless an alternative could
  -- read an unknown input ('heldBackFromStep')
  rorInStep <- case (op, rs) of
    _ | Just (_, _, stepped) <- known -> pure stepped
    (ValROr, [_, _]) | stepOn -> asks (.rorInStep) >>= \ case
      False -> pure False
      True  -> heldBackFromStep env0 rexpr2 >>= \ case
        True  -> pure False
        False -> not <$> heldBackFromStep env0 rexpr1
    _                         -> pure False
  let opText = case op of
        ValRAnd -> "RAND"
        ValROr  -> "ROR"
        _       -> "UNTIL"
      inStep = case (op, rs) of
        (ValRAnd, [_, _]) -> stepOn
        (ValROr, [_, _])  -> rorInStep
        (ValRUntil, [_, _]) -> True
        _                 -> False
      fork = case rexpr1 of
        Right ValObligation {} -> True
        _                      -> False
      ((begun, scope), opened) = case known of
        Just (mark, s, _) -> reopenScope mark s clock outer
        Nothing ->
          let (s, st) = openScope (MkScope opText (operandLabel "left" rexpr1) (operandLabel "right" rexpr2) (operandAt rexpr1) (operandAt rexpr2) fork inStep) clock outer
          in ((s, s), st)
      env = Map.delete lifecycleKeptUnique (Map.delete lifecycleScopeUnique env0)
      -- one that an ending in this run has kept is the compound it was
      sameOne = isJust known && Map.member lifecycleKeptUnique env0
      -- an UNTIL's part comes first, then each of its closing lines
      sides = case op of
        ValRUntil -> rexpr1 : closingLines rexpr2
        _         -> [rexpr1, rexpr2]
      closingLines = \ case
        Left (ROr _ a b)                -> closingLines (Left a) <> closingLines (Left b)
        Right (ValROp _ ValROr a b)     -> closingLines a <> closingLines b
        Left (Ended _ ends _ shared)    -> Left <$> endingLines ends shared
        w                               -> [w]
      outerPath = outer.ssPath
      rsite = operandsSite rexpr1 rexpr2
  liftIO (writeIORef sref opened)
  -- NORM-LOG-SPEC N8 (review of P1, W3c): which application of which compound
  -- this is, for the entry its join will write. The site is the one the
  -- machine already keeps for the compound ('rsite', 'operandsSite'): the
  -- place of its first operand that is still an expression
  whenDeonticLog \ l -> when (l.dlWriteFates && not sameOne) do
    n <- liftIO (bumpCounter l.dlActivations rsite)
    -- the compounds this one is an operand of: the path as it stood before
    -- this compound opened its own scope, innermost first
    enclosing <- case outerPath of
      (s, _) : _ -> maybe [] (\ (self, encl, _) -> self : encl) . Map.lookup s <$> liftIO (readIORef l.dlCompounds)
      []         -> pure []
    liftIO (modifyIORef' l.dlCompounds (Map.insert scope (MkNormRef {nrSite = rsite, nrActivation = n}, enclosing, outerPath)))
  case (clock, rs) of
    (Nothing, t : _) -> do
      tref <- asks (.siblingStarts)
      liftIO (modifyIORef' tref (IntMap.insert begun t))
    _ -> pure ()
  pushFrame (RestoreSibling outerPath outer.ssClock outer.ssHosts)
  case rs of
    [time, events] | inStep -> do
      liftIO (modifyIORef' sref (addStep scope))
      when (op == ValROr) $ asks (.aside) >>= traverse_ \ a -> liftIO (writeIORef a.asideRor True)
      dyn0 <- captureDyn
      lockstepNext MkLockstepFrame
        { lsGate = begun, lsScope = scope, lsOp = op, lsAlts = sides, lsEnv = if op == ValRUntil then numbered scope time env else env, lsSite = rsite, lsTime = time, lsClocks = startClocks time [rexpr1, rexpr2], lsType = appType
        , lsStream = events, lsSlots = Seq.fromList (SlotPending <$> sides)
        , lsRunning = Nothing, lsRound = if op == ValRUntil then [1 .. length sides - 1] <> [0] else [0 .. length sides - 1], lsCell = Nothing, lsTurn = Nothing, lsAsking = Nothing, lsReached = Nothing, lsLeave = Nothing, lsTaken = 0, lsHead = Nothing
        , lsBase = dyn0 {dyPath = outerPath, dyClock = outer.ssClock}, lsEvents = events, lsDropped = [], lsHeld = [], lsGroup = Nothing, lsRest = Nothing, lsTelling = Nothing, lsAsked = Nothing, lsClosing = Nothing, lsOver = False, lsAllLost = False }
    _ -> do
      -- make sure to reassemble the operation after returning
      pushFrame $ ContractFrame $ RBinOp1 MkRBinOp1 {args = rs, clocks = concat [ startClocks t [rexpr1, rexpr2] | t <- take 1 rs ], ..}
      -- apply the arguments of the left hand expression to the
      -- expression
      pushFrame (App1Operand rs appType)
      -- R-Q7B: the operand is handed off here, exactly as a HENCE's
      -- value is, so a continuation that arrives as a VALUE inside a
      -- compound anchors to the obligation the compound is attached
      -- to ('operandHandoff').
      operandHandoff env rexpr1
      maybeEvaluate (operandEnv env) rexpr1 -- TODO: build application

-- ----------------------------------------------------------------------------
-- Operands in step (smucclaw/l4-ide#1069; NORM-LOG-SPEC N10, option A).
--
-- Note [Operands in step]
-- ~~~~~~~~~~~~~~~~~~~~~~~
--
-- A @RAND@ used to run its left operand over the whole stream, then its right
-- operand over the same stream. Each operand shares one ledger with the
-- other, so a @RECALL@ on one side saw every record the other side would ever
-- make, or none of them, whatever their instants (smucclaw/l4-ide#1069). In
-- Hvitved's CSL, which the contract evaluator follows, @c1 and c2@ reduces
-- BOTH conjuncts on each event and combines the residues (thesis Fig. 2.8,
-- p. 49), and the monitor feeds the specification one event at a time
-- (§2.3.6, p. 52). That is what the machine now does, without changing what a
-- residual is: each operand is a suspended stretch of the machine's stack.
--
-- * Each operand is applied, not to the compound's stream, but to a GATE: a
--   thunk whose expression is a variable no environment binds, minted by
--   'mintGate' with a unique of sort @g@ that carries the compound's number.
-- * When the operand forces its gate (it wants the next event), 'forwardExpr'
--   meets that variable and calls 'lockstepPause', which cuts the stack at the
--   compound's 'Lockstep' frame, stores the frames above it and the dynamic
--   state frames would otherwise restore ('DynState'), and goes on with the
--   next operand ('lockstepNext').
-- * When every operand is paused or finished, the frame forces the next cell
--   of the real stream and hands it to each paused operand in turn, left
--   first, as @e@ consed onto a fresh gate (or the end of the stream),
--   writing the cell into the operand's old gate so that its stream becomes
--   an ordinary list, and putting its frames back.
-- * When every operand has finished, the two values are combined by the same
--   'RBinOp2' arms as before.
--
-- So every operand takes event n before any takes event n+1, and within one
-- event every deadline that it shows has passed lapses, in every operand and in
-- the order of the instants, before any operand looks at the event as an act
-- (Note [One event, one instant at a time]; NORM-LOG-SPEC N20). A record is in
-- the ledger for every read the other side makes at a later instant or from the
-- next event on; at one instant the left side runs first. That is not all of
-- goal A as NORM-LOG-SPEC rules it (2026-10-26): N19 has a match not see what a
-- sibling records while matching the same event, which would take a snapshot of
-- the ledger. The sibling-read check stays as the backstop for what this cannot
-- order (two accesses at one instant while the sides take one event), and it
-- knows which step each access was made in ('addStep'), so two events with one
-- stamp are ordered as the trace orders them.
--
-- An @ROR@ runs in step too (NORM-LOG-SPEC N17, ruled 2026-10-26; S2 build
-- PR 3a): every alternative steps on every event, one that is breached while
-- another is live is dropped, and the first fulfilled one settles the choice,
-- checked at the end of each round so that every alternative has taken the
-- event first (card S1, condition 1; 'lockstepNext'). An alternative that is
-- an @RAND@ already lost and settled is read as breached at the end of the
-- round, while another alternative is still open, and otherwise runs on
-- (card S4, condition (3); 'readLostAlternatives').
--
-- An alternative that refuses is held (card S1, built in two steps; the first
-- is 'holdRefusal'): it takes no more events, and the others go on. A
-- fulfilled alternative outweighs it at any event, so the refusal is never
-- seen; with none fulfilled and none still owed when the events end, the
-- refusal is the answer, once no alternative is waiting ('lockstepSettle'); with
-- one still owed, the answer is what is left of the @ROR@, with the refusal
-- kept beside it ('refusedAlternative', card S1's condition (3), the second
-- step). An error or a loop in any alternative is reported at once, at the
-- event where it happens, whichever alternative is written first. Not built:
-- the order an undetermined alternative takes (U14, proposed). Not in step, and so left to the check: an @ROR@ with an
-- alternative that could read an unknown input ('heldBackFromStep'). Such an
-- @ROR@ records no dropped alternative, so a @RECALL@ sees what both sides
-- wrote. N17's merging of identical alternatives is not built either (its
-- fallback, option A).
--
-- So do the members of an @EVERY … ONCE ALL HAVE@ (S2 build PR 3b): they are
-- the operands, however many, and 'groupSettle' decides at the end of each
-- round. A member makes no record, so they have no scope of their own in the
-- sibling-read check.
--
-- Under an evaluation trace (@#EVALTRACE@, the REPL, a service request for
-- a full trace) a @RAND@ runs in step too, so every surface gives one
-- answer. The trace builder ("L4.EvaluateLazy.Trace") reads the frame pushes
-- and pops as one nested tree, and a paused operand's frames leave and come
-- back unpopped, so the trace records nothing while an operand runs
-- ('traceMuted', saved in 'DynState'): the compound appears in the trace with
-- its stream and its value, and without its operands' steps. Before
-- 2026-11-13 a traced @RAND@ ran one operand after the other, which the
-- sibling-read check refused where in step answers.
-- An @ROR@'s right operand, and what follows a barrier when its events start
-- before the one just taken ('takenBefore'), go over events an in-step
-- compound around them has already taken, so their accesses carry no count
-- for that compound ('takenOn', 'RestoreBehind').
--
-- Nothing about an operand that does not read the other's records depends on
-- the schedule: its run is a function of the trace and of the ledger as it
-- was when the compound was applied, so its verdict, its breach instant and
-- its blamed parties are what they were, and 'RBinOp2' combines them as
-- before (Hvitved's Corollary 2.3.7, p. 52). What moves is the order of the
-- ledger's entries, of notes and of the deontic step log, now the order of
-- the events.
--
-- What a paused operand must not hold: an 'UpdateThunk' for a thunk another
-- operand can force, which would read as a loop there. Its gate's own
-- 'UpdateThunk' is dropped when it pauses, and the gate is written when it
-- resumes; any other thunk still being forced when the gate is reached has a
-- value that depends on the gate, which only this operand can reach, so it
-- is this operand's own.

-- | A gate for an operand of the compound numbered @g@ ('lsGate').
mintGate :: Int -> Machine Reference
mintGate g = do
  uri <- getModuleUri
  let gate = Def (MkUnique 'g' g uri) (MkName emptyAnno (NormalName "the next event"))
  fst <$> allocateRecursive (Var emptyAnno gate) (const emptyEnvironment)

-- | Make a gate that nobody waits at any more stand for a stream.
linkGate :: Reference -> Reference -> Machine ()
linkGate gate stream = do
  uri <- getModuleUri
  let rest = Def (MkUnique 'r' 0 uri) (MkName emptyAnno (NormalName "the events that follow"))
  updateThunk gate (Unevaluated Set.empty (Var emptyAnno rest) (Map.singleton (getUnique rest) stream))

-- | Is this the variable of a gate ('mintGate')?
isGate :: Resolved -> Bool
isGate r = (getUnique r).sort == 'g'

-- | Is this the variable by which a gate stands for another stream ('linkGate')?
isLink :: Resolved -> Bool
isLink r = (getUnique r).sort == 'r'

-- | The dynamic state as it is now.
captureDyn :: Eval DynState
captureDyn = do
  party <- getCurrentParty
  tc <- getTemporalContext
  relook <- asks (.deonticLog) >>= traverse \ l -> liftIO (readIORef l.dlRelookScope)
  st <- readEvalRef (.siblings)
  muted <- readEvalRef (.traceMuted)
  pure (MkDynState party tc relook st.ssPath st.ssClock st.ssHosts st.ssBehind muted)

-- | Put a dynamic state back.
setDyn :: DynState -> Eval ()
setDyn d = do
  putCurrentParty d.dyParty
  putTemporalContext d.dyTemporal
  asks (.deonticLog) >>= traverse_ \ l -> for_ d.dyRelook (liftIO . writeIORef l.dlRelookScope)
  restoreSibling d.dyPath d.dyClock d.dyHosts
  restoreBehind d.dyBehind
  mref <- asks (.traceMuted)
  liftIO (writeIORef mref d.dyMuted)

-- | The next step of an in-step compound: start or resume the next operand
-- of the round; when the round is over, take the next cell of the stream if
-- an operand is waiting for one; when none is, combine the operands' values.
lockstepNext :: LockstepFrame -> Machine Config
lockstepNext ls = case ls.lsRound of
  [] | isJust ls.lsTelling -> lockstepNext ls {lsTelling = Nothing}
  [] | Just closing <- ls.lsClosing -> endPart ls closing
  -- before the first event no alternative has an event to take, so an ROR
  -- with an alternative already fulfilled settles before the next one is
  -- started (card S1's condition 1 is about events); otherwise
  -- @FULFILLED ROR loopy@, with @loopy@ that ROR itself, would start loopy
  -- for ever
  _ : _
    | ValROr <- ls.lsOp
    , Nothing <- ls.lsCell
    , any (\ case { SlotDone ValFulfilled -> True; _ -> False }) (slotsOf ls) ->
        lockstepNext ls {lsRound = []}
  i : is -> do
    leave <- if null is then leaveOf ls i else pure Nothing
    let running = ls
          { lsRound = is, lsRunning = Just i, lsLeave = leave, lsSlots = setSlot i SlotRunning ls.lsSlots }
    case Seq.lookup i ls.lsSlots of
      Just (SlotPending (Right member)) | isJust ls.lsGroup -> do
        setDyn ls.lsBase {dyMuted = ls.lsBase.dyMuted + 1}
        gate <- mintGate ls.lsGate
        pushFrame (Lockstep running {lsRest = Just gate})
        pushFrame (App1 [ls.lsTime, gate] Nothing)
        continueBackward member
      Just (SlotPending rexpr) -> do
        -- the compound's own time is the operand's first clock, as it was for
        -- the right operand before ('RBinOp1'); an earlier operand may have
        -- forced it by now
        clock <- peekClock ls.lsTime
        let start = ls.lsBase
        -- the operand's dynamic state goes in first, so that the trace is
        -- muted for everything the operand does, its gate and frames included
        setDyn start {dyPath = (ls.lsScope, i) : start.dyPath, dyClock = maybe (StartOf ls.lsGate) At clock, dyMuted = start.dyMuted + 1}
        gate <- mintGate ls.lsGate
        pushFrame (Lockstep running)
        pushFrame (App1Operand [ls.lsTime, gate] ls.lsType)
        -- R-Q7B: the operand is handed off here, exactly as a HENCE's value
        -- is ('operandHandoff')
        --
        -- what is owed for a failure before the part began is not, in the part,
        -- owed for a failure of the part
        let partEnv
              | ls.lsOp /= ValRUntil = ls.lsEnv
              | i == 0 = Map.insert (endingUnique 'm' (endingOf ls)) ls.lsTime (withMarks 'i' Map.empty ls.lsEnv)
              | otherwise = withMarks 'i' Map.empty ls.lsEnv
        case (lifecycleOf partEnv, rexpr) of
          (Nothing, Left _) | ls.lsOp == ValRUntil, i == 0 ->
            pushFrame (ContractFrame (Handoff SamePlace (Just MkLifecycle {standing = standingIn partEnv, join = Nothing, deadline = Nothing, armed = ls.lsTime, origin = Nothing})))
          _ -> operandHandoff partEnv rexpr
        maybeEvaluate (operandEnv partEnv) rexpr
      Just (SlotPaused po) -> do
        setDyn po.poDyn
        (val, rest) <- case (po.poFor, ls.lsCell) of
          (ItsTurn _ val rest, _) -> pure (val, rest)
          (NextEvent waited, Just (Just e)) -> do
            gate <- mintGate ls.lsGate
            let cell = ValCons e gate
            updateThunkToWHNF waited cell
            pure (cell, Just gate)
          (NextEvent waited, _) -> do
            updateThunkToWHNF waited ValNil
            pure (ValNil, Nothing)
        pushFrame (Lockstep running {lsRest = rest})
        traverse_ pushFrame (reverse po.poFrames)
        for_ ls.lsTelling \ signal -> case po.poFor of
          ItsTurn {} -> pushFrame (ContractFrame (Told signal))
          _          -> pure ()
        continueBackward val
      _ -> lockstepNext ls {lsRound = is}
  [] -> do
    -- how far this has gone counts for the compound it is a side of, too
    for_ ls.lsTurn \ case
      Lapse now -> turnOwner ls.lsStream >>= traverse_ \ g -> onOwner g \ _ outer -> pure (Just (hasReached now outer))
      Act       -> pure ()
    turn <- nextTurn ls
    reached <- maybe (startOfCompound ls) (pure . Just) ls.lsReached
    let taken d = case ls.lsTurn of
          Just (Lapse now) -> d <= now
          _                -> False
    case turn of
      -- more to lapse on a side at the instant that is being taken
      _ | Just now <- ls.lsTurn, any taken (lapsesOf ls) -> takeTurn ls now
      -- and before anything is decided at an instant that was reached before
      Just (Lapse d) | not (taken d), maybe False (d <=) reached -> askTurn ls (Lapse d)
      _ | Just step <- ls.lsGroup -> groupSettle ls step
        | otherwise               -> readLostAlternatives ls >>= lockstepSettle

-- Note [One event, one instant at a time]
-- ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
--
-- An event shows how late it is, and with that, on every side of a compound,
-- which deadlines have passed. Those lapsed when they passed, and not when the
-- event came (Meng, 2026-12-22, legalese/l4-ide#1200: a choice is settled when it
-- happens, not when someone notices; NORM-LOG-SPEC N10 and N20: every deadline is
-- settled before an event is matched, in the order of the instants). So a round
-- has turns:
--
-- * The cell is handed out: each side takes it as far as its first deadline that
--   the event has passed, or as far as looking at the event as an act, and
--   waits there ('awaitTurn'). Every deadline has then been worked out, against
--   the records there were before the event.
-- * The earliest deadline lapses, on every side that has one at that instant,
--   with what follows from it until that waits in its turn. Then the compound is
--   looked at as at the end of a round: an @ROR@ with a fulfilled side is
--   settled, at that instant, and its other side never sees the event. Then the
--   next one.
-- * When no deadline is left that the event has passed, each side looks at the
--   event as an act, left first.
--
-- So an event that nobody acts on ('WAITUNTIL'), put anywhere into the trace,
-- changes nothing: it only does early some of the turns of the event after it.
--
-- A compound that is a side of another waits in its turn for the earliest of
-- its own sides ('askTurn'). Which compound a side waits in is told by the rest
-- of its events, which is that compound's gate ('turnOwner'): a side can run
-- another contract, over events of its own, and that waits for nobody. An @ROR@
-- that is not run in step goes over the events with one side after the other,
-- and only the last one it was handed has a gate after it.
--
-- The deadline on an @EVERY@'s @ONCE@ line is an instant like the members' own.

-- | What the sides of an in-step compound that have the event wait for, the
-- first of it: the earliest instant at which something lapses, or, when nothing
-- does, looking at the event as an act. 'Nothing' when every side is done with it.
nextTurn :: LockstepFrame -> Machine (Maybe Turn)
nextTurn ls = do
  -- a barrier that no member of is still waiting is over
  ofGroup <- case ls.lsGroup of
    Just step | not ls.lsOver, not (null (pausedSlots ls.lsSlots)) -> fmap (.failsAt) <$> groupLateBy ls step
    _                                               -> pure Nothing
  pure case maybeToList ofGroup <> lapsesOf ls of
    d : ds -> Just (Lapse (foldl' min d ds))
    [] | Act `elem` turnsOf ls -> Just Act
       | otherwise             -> Nothing

-- | What each side of an in-step compound that waits for its turn waits for.
turnsOf :: LockstepFrame -> [Turn]
turnsOf ls = [ t | SlotPaused MkPausedOperand {poFor = ItsTurn t _ _} <- slotsOf ls ]

-- | The instants at which something is to lapse on a side.
lapsesOf :: LockstepFrame -> [Rational]
lapsesOf ls = [ d | Lapse d <- turnsOf ls ]

-- | The sides whose turn it is take it.
takeTurn :: LockstepFrame -> Turn -> Machine Config
takeTurn ls (Lapse now)
  -- a last day is over: first what has no date is due on it, then what lapses on
  -- it, and what comes of that and has no date never starts
  | ls.lsOp == ValRUntil, ls.lsAsked /= Just now
  , SlotPaused MkPausedOperand {poFor = ItsTurn {}} : closings <- slotsOf ls
  , counts@(_ : _) <- concat [ countsDue now po | SlotPaused po <- closings ] = do
      -- a day that was over when it was named ends nothing, and nothing is due on it
      inTime <- for counts \ f -> case f.dueNow of
        Just was -> do
          deadline <- closingInstant f was
          maybe True (<= deadline) <$> peekClock f.armed
        Nothing -> pure True
      if or inTime
        then do
          newStep ls
          lockstepNext ls {lsAsked = Just now, lsTurn = Just Act, lsAsking = Nothing, lsReached = Just now, lsRound = [0], lsTelling = Just (DueBy now (endingOf ls))}
        else turnTaken ls (Lapse now)
takeTurn ls turn = turnTaken ls turn

turnTaken :: LockstepFrame -> Turn -> Machine Config
turnTaken ls turn = do
  unless (ls.lsTurn == Just turn) (newStep ls)
  lockstepNext ls
   { lsTurn = Just turn
   , lsAsking = Nothing
   , lsReached = case turn of { Lapse now -> Just now; Act -> ls.lsReached }
   , lsRound = closingFirst [ i | (i, SlotPaused MkPausedOperand {poFor = ItsTurn t _ _}) <- zip [0 ..] (slotsOf ls), due t ] }
  where
    due t = case (t, turn) of
      (Lapse d, Lapse now) -> d <= now
      _                    -> t == turn
    -- the closing lines of an UNTIL look at an act before its part does
    closingFirst is = case (ls.lsOp, turn) of
      (ValRUntil, Act) -> filter (> 0) is <> filter (== 0) is
      -- and all that is due in the part by a last day lapses before it is over
      (ValRUntil, Lapse _) | 0 `elem` is -> [0]
      _                -> is

-- | The sides of an in-step compound go on: with a new event, or with their next
-- turn with the one they have. What they read and record from here on comes after
-- what they did before.
newStep :: LockstepFrame -> Eval ()
newStep ls = asks (.siblings) >>= \ sref -> liftIO (modifyIORef' sref (addStep ls.lsScope))

-- | Take this turn, once it has come in the compound this one is a side of.
askTurn :: LockstepFrame -> Turn -> Machine Config
askTurn ls turn = turnOwner ls.lsStream >>= \ case
  Nothing -> takeTurn ls turn
  Just g  -> leaveFor g [Lockstep ls] turn >>= \ case
    True  -> takeTurn ls turn
    False -> do
      setDyn ls.lsBase
      pushFrame (Lockstep ls {lsRunning = Nothing, lsAsking = Just turn})
      pauseForTurn g turn ValNil

-- | An obligation has an event in hand, and @events@ after it. Do this once its
-- turn has come: at once, or, in a compound whose sides run in step, by the
-- frame @later@, which is handed @val@.
awaitTurn :: Reference -> Turn -> WHNF -> ContractFrame -> Machine Config -> Machine Config
awaitTurn events turn val later now = turnOwner events >>= \ case
  Nothing -> now
  Just g  -> leaveFor g [] turn >>= \ case
    True  -> now
    False -> do
      pushFrame (ContractFrame later)
      pauseForTurn g turn val

-- | How far the side @i@, the last to go in this turn, can go without coming back
-- ('Leave'). A chain of compounds each of which starts in a @LEST@ of the one
-- before it would otherwise be gone through from the outermost in for every
-- deadline that one late event has passed.
leaveOf :: LockstepFrame -> Int -> Machine (Maybe Leave)
leaveOf ls i = case ls.lsTurn of
  -- a last day may be in an ending line, and what has no date in the part is due on it
  _ | ls.lsOp == ValRUntil, i > 0 || isJust ls.lsClosing -> pure Nothing
  Just (Lapse _) | isNothing ls.lsGroup -> around >>= \ case
    Nothing    -> pure Nothing
    Just outer -> do
      ends <- overAt outer
      pure (if ends then Nothing else Just (within outer))
  _ -> pure Nothing
  where
    others = [ (j, sl) | (j, sl) <- zip [0 ..] (slotsOf ls), j /= i, j `notElem` map fst ls.lsDropped ]
    next = [ d | (_, SlotPaused MkPausedOperand {poFor = ItsTurn (Lapse d) _ _}) <- others ]
    within outer = MkLeave
      { before = if null upTo then Nothing else Just $! minimum upTo
      , watched = outer.watched || (ls.lsOp == ValROr && not (null others)) }
      where
        upTo = maybeToList outer.before <> next
    -- at the end of this instant the compound is over, or drops another side, or
    -- the ROR around it has to know that it is lost
    overAt outer = case ls.lsOp of
      ValROr
        | or [ True | (_, SlotDone ValFulfilled) <- others ] -> pure True
        | otherwise -> or <$> sequence [ lostIn po.poFrames | (_, SlotPaused po) <- others ]
      ValRUntil -> pure outer.watched
      ValRAnd
        | not outer.watched -> pure False
        | or [ True | (_, SlotDone (shownValue -> ValBreached _)) <- others ] -> pure True
        | otherwise -> or <$> sequence [ lostIn po.poFrames | (_, SlotPaused po) <- others ]
    around = turnOwner ls.lsStream >>= \ case
      Nothing -> pure (Just MkLeave {before = Nothing, watched = False})
      Just g  -> do
        s <- liftIO . readIORef =<< asks (.stack)
        pure (listToMaybe [ outer.lsLeave | Lockstep outer <- s.frames, outer.lsGate == g ] & join)

-- | May the running side of the compound numbered @g@ take this turn without
-- coming back? @asker@ is the side's own frame, if it is a compound.
leaveFor :: Int -> [Frame] -> Turn -> Machine Bool
leaveFor g asker = \ case
  Act     -> pure False
  Lapse d -> onOwner g \ segment ls -> case ls.lsLeave of
    Just leave | maybe True (d <) leave.before -> do
      lost <- if leave.watched then lostIn (asker <> segment) else pure False
      pure (if lost then Nothing else Just (hasReached d ls))
    _ -> pure Nothing

-- | Every deadline up to this instant has lapsed on the running side of this
-- compound, and none is left on another.
hasReached :: Rational -> LockstepFrame -> LockstepFrame
hasReached now ls = case ls.lsTurn of
  Just (Lapse d) | d < now, isJust ls.lsLeave -> ls {lsTurn = Just (Lapse now), lsReached = Just now}
  _                                           -> ls

-- | Look at the compound numbered @g@, given the frames above it, and change it if
-- there is something to change.
onOwner :: Int -> ([Frame] -> LockstepFrame -> Machine (Maybe LockstepFrame)) -> Machine Bool
onOwner g f = do
  stackRef <- asks (.stack)
  s <- liftIO (readIORef stackRef)
  case break (ownsGate g) s.frames of
    (segment, Lockstep ls : under) -> f segment ls >>= \ case
      Nothing  -> pure False
      Just ls' -> True <$ liftIO (writeIORef stackRef (MkStack s.size (segment <> (Lockstep ls' : under))))
    _ -> pure False

-- | Is this the frame of the in-step compound numbered @g@?
ownsGate :: Int -> Frame -> Bool
ownsGate g = \ case
  Lockstep ls -> ls.lsGate == g
  _           -> False

-- | The number of the in-step compound that hands out these events and has none
-- handed out after the one before them, if there is one.
turnOwner :: Reference -> Eval (Maybe Int)
turnOwner events = liftIO (readIORef events.pointer) >>= \ case
  Unevaluated _ (Var _ n) env
    | isGate n -> pure (Just (getUnique n).unique)
    | isLink n, Just stream <- Map.lookup (getUnique n) env -> turnOwner stream
  _ -> pure Nothing

-- | When the compound started, as far as that is known: its own time, and the
-- clocks of what an earlier run left waiting in it.
startOfCompound :: LockstepFrame -> Eval (Maybe Rational)
startOfCompound ls = do
  clocks <- catMaybes <$> traverse peekClock ls.lsClocks
  pure case clocks of
    []     -> Nothing
    c : cs -> Just (foldl' max c cs)

-- | The end of a turn of an in-step compound: settle, drop, combine, go on with
-- the next turn, or take the next cell of the stream.
lockstepSettle :: LockstepFrame -> Machine Config
lockstepSettle ls = case () of
  _
    | ValRUntil <- ls.lsOp -> untilSettle ls
    -- NORM-LOG-SPEC N17, checked when every alternative has taken the event
    -- (card S1, condition 1): a fulfilled alternative settles the ROR
    | ValROr <- ls.lsOp
    , fulfilled@(_ : _) <- [ i | (i, SlotDone ValFulfilled) <- zip [0 ..] (slotsOf ls) ] -> do
        let others = [ (i, sl) | (i, sl) <- zip [0 ..] (slotsOf ls), i `notElem` fulfilled, i `notElem` map fst ls.lsDropped ]
        -- before the drops, which unwind what the note reads
        rorExitNote ls fulfilled
        for_ others \ case
          (_, SlotPaused po) -> dropPaused po
          (_, SlotDone v)    -> noteDropped [v]
          _                  -> pure ()
        -- after the drops, which unwind state-restoring frames of their own
        setDyn ls.lsBase
        -- smucclaw/l4-ide#1069: an alternative never started, because one
        -- before it was fulfilled before the first event, is held to the
        -- check as the operand-major short cut holds it ('RBinOp1')
        for_ [ (i, rexpr) | (i, SlotPending rexpr) <- others ] \ (i, rexpr) -> registerUnrunOf ls i False rexpr
        -- and so is one that refused, for what it could have written had it
        -- not (card S1, condition (2)): its refusal is held, and what it never
        -- got to do is unknown
        let refused = [ i | (i, SlotRefused _) <- others ]
        for_ refused \ i -> for_ (take 1 (drop i ls.lsAlts)) (registerUnrunOf ls i True)
        seenAt <- rorSettled ls (map fst others <> map fst ls.lsDropped)
        -- with a refusal held at or before this event, which alternative would
        -- have settled the choice first is not known (card S1, condition (2)),
        -- so the join does not say which part decided
        -- the fulfilment carries the instant of the event that showed the settle as its
        -- observed instant ('stSeen'), where that is known, so that a read as at an instant
        -- can say whether the choice had settled yet (#1450, remedy 4)
        joinedStep ls.lsScope ls.lsEnv ls.lsOp JoinFulfilled (Nothing, seenAt)
          (if null refused then Just (case fulfilled of [0] -> LeftSide; [1] -> RightSide; _ -> BothSides) else Nothing) False
        continueBackward ValFulfilled
    -- a breached alternative, while another is still waiting, is dropped
    | ValROr <- ls.lsOp
    , not (null (pausedSlots ls.lsSlots))
    , i : _ <- [ i | (i, SlotDone (shownValue -> ValBreached _)) <- zip [0 ..] (slotsOf ls), i `notElem` map fst ls.lsDropped ] ->
        lockstepNext ls {lsDropped = (i, ls.lsTaken) : ls.lsDropped}
    -- every alternative done, one of them dropped: the survivor is the
    -- answer, unless it is a breach that took effect no later than the
    -- dropped one's. An alternative can be lost before it is known to be
    -- (an RAND whose breach waits in a nested compound, 'settledRandIn'),
    -- so the survivor's breach may turn out to be earlier than the one
    -- dropped; the ROR was then lost when the dropped alternative was
    -- (SEESAW: an ROR is lost at the later of its alternatives' instants),
    -- and the two are combined below as any two breached alternatives are
    | ValROr <- ls.lsOp
    , null (pausedSlots ls.lsSlots)
    , not (null ls.lsDropped)
    , [(k, SlotDone v)] <- [ (i, sl) | (i, sl) <- zip [0 :: Int ..] (slotsOf ls), i `notElem` map fst ls.lsDropped ]
    , survivorDecides v [ r | (i, SlotDone (shownValue -> ValBreached r)) <- zip [0 ..] (slotsOf ls), i `elem` map fst ls.lsDropped ] -> do
        setDyn ls.lsBase
        -- the ROR is lost with its survivor: logged as the 'RBinOp2' arms
        -- log a compound breach, decided by the survivor alone
        case shownValue v of
          ValBreached r -> whenDeonticLog \ _ -> do
            summary <- breachSummary r
            joinedStep ls.lsScope ls.lsEnv ls.lsOp (JoinBreached summary) (breachInstants r)
              (Just (if k == 0 then LeftSide else RightSide)) False
          -- still open when the stream ended: logged as 'RBinOp2' logs an
          -- open compound. Nothing has won, so no settle is recorded and
          -- what the failed side wrote stays visible (RAINDELAY)
          _ -> joinedStep ls.lsScope ls.lsEnv ls.lsOp JoinPending noInstants Nothing False
        continueBackward =<< rorSurvivor ls v
    -- every alternative done at the end of the stream, one breached and the
    -- other still waiting: the breached one is left out of the answer, and
    -- nothing has won, so no settle is recorded (RAINDELAY)
    | ValROr <- ls.lsOp
    , null ls.lsDropped
    , [SlotDone v1, SlotDone v2] <- slotsOf ls
    , Just survivor <- case (shownValue v1, shownValue v2) of
        (ValBreached _, _) | stillOpen v2 -> Just v2
        (_, ValBreached _) | stillOpen v1 -> Just v1
        _                                 -> Nothing -> do
        setDyn ls.lsBase
        joinedStep ls.lsScope ls.lsEnv ls.lsOp JoinPending noInstants Nothing False
        continueBackward =<< rorSurvivor ls survivor
    -- an alternative that refused is held while another may still be fulfilled
    -- (card S1); when none is waiting and none is fulfilled, every other
    -- alternative is breached or has run out of events still owed, and the
    -- refusal is the answer, the first one written when several refused. An
    -- alternative still owed beside it, when the events end, is kept beside
    -- it: the answer is the residual, which holds the refusal as an
    -- alternative (card S1, condition (3); 'refusedAlternative')
    | ValROr <- ls.lsOp
    , null (pausedSlots ls.lsSlots)
    , r : _ <- [ r | SlotRefused r <- slotsOf ls ] -> do
        setDyn ls.lsBase
        let owed = [ () | SlotDone v <- slotsOf ls, stillOpen v ]
            kept = flip map (slotsOf ls) \ case
              SlotRefused rf -> Just (refusedAlternative rf)
              SlotDone v     -> Just (Right v)
              _              -> Nothing
        case (owed, sequence kept) of
          (_ : _, Just [l, rr]) -> do
            -- nothing has won, so no settle is recorded, and what the refused
            -- alternative recorded stays visible (as for an ROR that ends with
            -- a side failed and the other still waiting, RAINDELAY)
            joinedStep ls.lsScope ls.lsEnv ls.lsOp JoinPending noInstants Nothing False
            continueBackward =<< leftOpenWith ls.lsScope ls.lsEnv ls.lsOp l rr
          _ -> refuseWith r
    | not (null (pausedSlots ls.lsSlots)) -> lockstepGoOn ls
    | [SlotDone v1, SlotDone v2] <- slotsOf ls -> do
        setDyn ls.lsBase
        pushFrame (ContractFrame (RBinOp2 MkRBinOp2 {op = ls.lsOp, rval1 = v1, env = ls.lsEnv, scope = ls.lsScope, rsite = ls.lsSite, appliedTo = lockstepSpan ls}))
        continueBackward v2
    | otherwise -> internalException $ RuntimeTypeError
        "an in-step compound ended its round with an operand neither waiting nor finished"

-- | An alternative of an @ROR@ that settled without it, or that refused and was
-- held: what it could have recorded is held to the sibling-read check, as it
-- holds an alternative that is not run ('registerUnrun').
registerUnrunOf :: LockstepFrame -> Int -> Bool -> MaybeEvaluated -> Machine ()
registerUnrunOf ls side refused rexpr = do
  writes <- possibleWrites ls.lsEnv rexpr
  unless (null writes) do
    start <- peekClock ls.lsTime
    -- the path the machine is on is the other alternative's
    restoreSibling ((ls.lsScope, 1 - side) : ls.lsBase.dyPath) ls.lsBase.dyClock ls.lsBase.dyHosts
    siblingCheck (registerUnrun ls.lsScope side refused ls.lsBase.dyPath (maybe (StartOf ls.lsGate) At start) writes)
    setDyn ls.lsBase

-- | The end of a turn of an @UNTIL@ (UNTIL-SPEC §2): the part's answer is the
-- answer, unless it is a breach, which stands beside what a closing act would
-- still lead to.
untilSettle :: LockstepFrame -> Machine Config
untilSettle ls = case slotsOf ls of
  SlotDone part : closings
    -- a last day comes whether or not all has been done before it
    | ValFulfilled <- shownValue part, or [ countsDown po.poFrames | SlotPaused po <- closings ] -> lockstepGoOn ls
    | ValFulfilled <- shownValue part, not (or [ hasCount v | SlotDone v <- closings ]) -> do
        noteOwnEnd ls closings
        for_ closings \ case
          SlotPaused po -> dropPaused po
          SlotDone v    -> noteDropped [v]
          _             -> pure ()
        setDyn ls.lsBase
        continueBackward ValFulfilled
    | null (pausedSlots ls.lsSlots) -> do
        setDyn ls.lsBase
        case [ v | SlotDone v <- closings, stillOpen v ] of
          []     -> continueBackward part
          w : ws -> do
            let lines' = foldl' (\ a b -> ValROp ls.lsEnv ValROr (Right a) (Right b)) w ws
            whole <- leftOpen ls.lsScope ls.lsEnv ls.lsOp part lines'
            let waits = case shownValue part of { ValFulfilled -> any hasCount (w : ws); _ -> stillOpen part }
            continueBackward (if waits then whole else heldBeside part whole)
  _ -> lockstepGoOn ls

-- | The instant of the closing edge, forced. A NUMBER is a duration: unanchored and with
-- no AFTER, it counts from the obligation's clock — its arming, on this
-- first evaluation — and after that evaluation it is the REMAINING due
-- relative to the clock, so the same sum holds. Anchored (@WITHIN d OF
-- …@, R-Q7) it is ABSOLUTE, the anchor's instant plus @d@, which may
-- already be in the past at arming; then this very event reveals the
-- expiry, which is right and not an error. Beside an AFTER, a bare
-- WITHIN counts from the instant the window opens ('origin' is that
-- instant: R-X5 as amended, re-anchor). A DATE is a @BEFORE@: the
-- instant itself, lowered by its serial ('lowerInstant' refuses a clock
-- that is not on that scale).
closingInstant :: CheckTiming -> WHNF -> Machine Rational
closingInstant CheckTiming {time, origin, armed} = \ case
  ValNumber due' -> do
    time' <- case time of
      ValNumber t -> pure t
      v -> internalException $ RuntimeTypeError $ "expected a NUMBER as the clock but got: " <> prettyLayout v
    pure (fromMaybe time' origin + due')
  v@(ValDate _) -> lowerInstant "BEFORE" armed v
  -- a duration that is not known (a section GIVEN with no value): say
  -- what the run waits on, as an unknown elsewhere does
  v | Just ns <- unknownNames v -> stuckOn ns
  v -> typeMismatch [v] "the deadline" $
    "expected a NUMBER or a DATE as the closing edge but got: " <> prettyLayout v

-- | The last days on this side that are over at this instant.
countsDue :: Rational -> PausedOperand -> [CheckTiming]
countsDue now po = case (po.poFor, po.poFrames) of
  (ItsTurn (Lapse d) _ _, ContractFrame (Contract5b f) : _) -> [ f | d <= now, isCount f.lest ]
  (ItsTurn {}, frames) -> concat [ countsDue now p | Lockstep ls <- frames, SlotPaused p <- slotsOf ls ]
  _ -> []

-- | Is a last day running here that something follows? It comes whether or not all
-- has been done before it. The frames are those of a closing line.
countsDown :: [Frame] -> Bool
countsDown = any \ case
  Lockstep ls -> or [ countsDown po.poFrames | SlotPaused po <- slotsOf ls ] || or [ hasCount v | SlotDone v <- slotsOf ls ]
  ContractFrame (Contract1 f)  -> followedDay f.lest
  ContractFrame (Contract5b f) -> followedDay f.lest
  ContractFrame (Contract5c f) -> followedDay f.look.lest
  _ -> False

hasCount :: WHNF -> Bool
hasCount = \ case
  ValObligation _ _ _ _ _ _ lest -> followedDay lest
  ValROp _ _ l r -> either (const False) hasCount l || either (const False) hasCount r
  ValHeld _ v -> hasCount v
  _ -> False

followedDay :: Maybe RExpr -> Bool
followedDay lest = isJust (somethingOf =<< snd =<< countKind =<< lest)

-- | The part has done all that was in it, and what would have followed its ending
-- does not start: say so.
noteOwnEnd :: LockstepFrame -> [OperandSlot] -> Machine ()
noteOwnEnd _ closings = when (or [ any leadsOn po.poFrames | SlotPaused po <- closings ]) do
  tellNote doneBefore
  where
    leadsOn = \ case
      ContractFrame (Contract1 f)  -> led f.followup || isNotice f.followup
      ContractFrame (Contract5c f) -> led f.look.followup || isNotice f.look.followup
      ContractFrame (Contract5b f) -> led f.followup || isNotice f.followup
      _ -> False
    led = maybe False (not . ofTheLibrary) . (somethingOf =<<) . join . endsPart

doneBefore :: Text
doneBefore = "All that an UNTIL or EXPIRES could end was done before the ending came, so it is over, and what would have followed the ending does not start."

-- | Does what follows an ending stand in the library of lasting duties? An author who
-- calls it wrote no @UNTIL@, so a note about that one would only puzzle (LASTING-DUTIES-SPEC).
ofTheLibrary :: RExpr -> Bool
ofTheLibrary e = case rangeOf e of
  Just rng -> isLastingLibrary rng.moduleUri
  Nothing  -> False

-- | A deadline that can lie before the duty that has it was entered: a date, or a time
-- counted from something other than that.
mayBeOver :: Deadline n -> Bool
mayBeOver = \ case
  MkDeadline _ _ anchor -> isJust anchor
  MkBefore {}           -> True

-- | Is this a duty that nobody can do, because it is written @PROVIDED FALSE@?
nobodyCan :: RAction Resolved -> Bool
nobodyCan act = case act.provided of
  Just (App _ r []) -> getUnique r == TypeCheck.falseUnique
  _                 -> False

-- | What follows an ending, unless that is nothing.
somethingOf :: RExpr -> Maybe RExpr
somethingOf = \ case
  App _ r [] | getUnique r == TypeCheck.fulfilUnique -> Nothing
  e -> Just e

-- | An act has matched a closing line, whose next step is now applied to this time
-- and these events: end the part.
closePart :: Environment -> Maybe RExpr -> Reference -> Reference -> HowEnded -> Machine Config
closePart closeEnv follows' at after how = do
  stackRef <- asks (.stack)
  s <- liftIO (readIORef stackRef)
  case break isEnding s.frames of
    (segment, Lockstep ls : under) | isJust ls.lsRunning -> do
      closedBy <- getCurrentParty
      liftIO (writeIORef stackRef (MkStack (s.size - 1 - length segment) under))
      traverse_ unwindFrame segment
      for_ (zip [0 :: Int ..] (slotsOf ls)) \ case
        (j, SlotPaused po) | j > 0 -> dropPaused po
        _                          -> pure ()
      shownBy <- maybe (pure Nothing) peekStamp (join ls.lsCell)
      -- of a term that a side run on alone is in, only the end is asked for ('askAlone')
      around <- asks (maybe [] (.asideTerms) . (.aside))
      let follows = if ls.lsGate `elem` around then Nothing else follows'
          slots = Seq.mapWithIndex (\ j sl -> if j > 0 then SlotDone ValFulfilled else sl) ls.lsSlots
      lockstepNext ls {lsRunning = Nothing, lsRound = [], lsSlots = slots, lsClosing = Just MkClosing {closeEnv, follows, at, after, closedBy, how, shownBy, asked = not (or [ any begunNow po.poFrames | SlotPaused po <- take 1 (slotsOf ls) ]), dayAhead = or [ countsDown po.poFrames | SlotPaused po <- drop 1 (slotsOf ls) ]}}
    _ -> internalException $ RuntimeTypeError "a closing line outside its UNTIL"
  where
    -- the second side of an ROR that runs one after the other, begun because the first
    -- was lost on the last day itself: it was not there to be told of it
    begunNow = \ case
      ContractFrame (RBinOp2 MkRBinOp2 {op = ValROr, rval1 = shownValue -> ValBreached reason}) -> isJust (lastDayOf how) && fst (breachInstants reason) == lastDayOf how
      Lockstep inner -> or [ any begunNow po.poFrames | SlotPaused po <- slotsOf inner ]
      _              -> False
    -- the compound of which this is an ending line. The UNTIL of a withdrawal
    -- may stand between, and has the count as its part
    isEnding = \ case
      Lockstep ls -> ls.lsOp == ValRUntil && maybe False (> 0) ls.lsRunning
      _           -> False

-- | The part of an @UNTIL@ passes over the closing act and is told that no more
-- events come. Of what it still waits for, what is owed for an earlier failure is
-- kept, beside what follows; the rest is dropped.
endPart :: LockstepFrame -> Closing -> Machine Config
endPart ls closing = case Seq.lookup 0 ls.lsSlots of
  -- the last day is the deadline of whatever has none, and what that leads to on
  -- the day itself is due too
  Just (SlotPaused MkPausedOperand {poFor = ItsTurn {}}) | isJust (lastDayOf closing.how), not closing.asked ->
    lockstepNext ls {lsRound = [0], lsTurn = Just Act, lsTelling = (\ day -> DueBy day (endingOf ls)) <$> (lastDayOf closing.how), lsClosing = Just closing {asked = True}}
  Just (SlotPaused MkPausedOperand {poFor = ItsTurn (Lapse d) _ _}) | Just day <- (lastDayOf closing.how), d <= day ->
    lockstepNext ls {lsRound = [0], lsTurn = Just (Lapse d), lsClosing = Just closing {asked = False}}
  Just (SlotPaused MkPausedOperand {poFor = ItsTurn {}}) | Just day <- (lastDayOf closing.how) -> lockstepNext ls {lsRound = [0], lsTurn = Just Act, lsTelling = Just (OverOn day)}
  Just (SlotPaused MkPausedOperand {poFor = ItsTurn turn _ _}) -> do
    act <- peekClock closing.at
    lockstepNext case turn of
      -- a side that starts only now has yet to miss what it missed before the act
      Lapse d | maybe False (d <) act -> ls {lsRound = [0], lsTurn = Just turn}
      _                               -> ls {lsRound = [0], lsTelling = Just PassOver}
  Just (SlotPaused po) -> do
    whenDeonticLog \ l -> liftIO (modifyIORef' l.dlEnding (Just . maybe (endingOf ls, []) (first (const (endingOf ls)))))
    -- a side that starts only now has been asked nothing yet
    frames <- lateSides po.poFrames
    lockstepNext ls {lsSlots = setSlot 0 (SlotPaused po {poFrames = frames}) ls.lsSlots, lsRound = [0], lsTelling = Nothing, lsCell = Just Nothing, lsClosing = Just closing {asked = False}}
  _ | NeverBegan _ <- closing.how -> do
    setDyn ls.lsBase
    continueBackward ValFulfilled
  -- the second side of an ROR that runs one after the other was done before the act,
  -- which is known only now
  Just (SlotDone part) | ByAct <- closing.how, ValFulfilled <- shownValue part, not closing.dayAhead -> do
    setDyn ls.lsBase
    tellDropped closing.at closing.shownBy
    linkGate closing.after ls.lsStream
    when (maybe False (not . ofTheLibrary) (somethingOf =<< closing.follows)) (tellNote doneBefore)
    setDyn ls.lsBase
    continueBackward ValFulfilled
  Just (SlotDone part) -> do
    setDyn ls.lsBase
    tellDropped closing.at closing.shownBy
    -- what is kept is armed again below, for the events after this one
    noteDropped [part]
    if isNothing (lastDayOf closing.how)
      then linkGate closing.after ls.lsStream
      else peekWHNF closing.after >>= \ case
        Just (ValCons _ rest) -> linkGate rest ls.lsStream
        _                     -> pure ()
    now <- peekClock closing.at
    let left = keptFrom (endingOf ls) closing.at part
        stands = standingIn closing.closeEnv
        goesOn = if isDead stands then Nothing else somethingOf =<< closing.follows
    for_ now (noteEnded closing part left)
    when (isDead stands) $ for_ closing.follows (noteNotStarted stands closing.at)
    -- nobody's act brought a last day: what follows it is written where the contract
    -- itself writes
    when (isNothing (lastDayOf closing.how)) (actingAs closing.closedBy)
    noteClock closing.at
    pushFrame (App1 [closing.at, closing.after] Nothing)
    case (left, goesOn) of
      (_, Nothing) -> continueBackward (fromMaybe ValFulfilled left)
      (Just v, Just next) -> continueBackward (ValROp followEnv ValRAnd (Left next) (Right v))
      (Nothing, Just next) -> do
        operandHandoff followEnv (Left next)
        continueExpr (operandEnv followEnv) next
  _ -> internalException $ RuntimeTypeError "an UNTIL ended without its part"
  where
    followEnv = closing.closeEnv

-- | The part is about to be told that no more events come, and it may hold a compound
-- that runs one side after the other, with the second still to start. That side goes
-- over the same events, and with the last of them it has to ask for its turn, as the
-- first did, and be told what the first was told: so the events after that one are
-- behind a gate of its own.
lateSides :: [Frame] -> Machine [Frame]
lateSides = traverse \ frame -> case frame of
  ContractFrame (RBinOp1 MkRBinOp1 {args = [_, events]}) -> frame <$ ownGate events
  Lockstep ls | any starts [ f | SlotPaused po <- slotsOf ls, f <- po.poFrames ] -> do
    slots <- for ls.lsSlots \ case
      SlotPaused po -> (\ fs -> SlotPaused po {poFrames = fs}) <$> lateSides po.poFrames
      sl            -> pure sl
    stream <- turnOwner ls.lsStream >>= maybe (pure ls.lsStream) mintGate
    pure (Lockstep ls {lsSlots = slots, lsStream = stream})
  _ -> pure frame
  where
    starts = \ case
      ContractFrame RBinOp1 {} -> True
      Lockstep ls              -> or [ any starts po.poFrames | SlotPaused po <- slotsOf ls ]
      _                        -> False
    ownGate cell = peekWHNF cell >>= \ case
      Just (ValCons e rest) -> turnOwner rest >>= \ case
        Just g  -> updateThunkToWHNF cell . ValCons e =<< mintGate g
        Nothing -> ownGate rest
      _ -> pure ()

-- | Write in the step log what an ending dropped, at the instant of the ending and as
-- shown by the event in hand (its time is the second argument). All of it comes after whatever the ending lines read, so
-- it is written as the act of the whole @UNTIL@ and not of a side of it: a read in an
-- ending line is no read beside a sibling's write (NORM-LOG-SPEC N19). The dynamic state
-- is the compound's.
tellDropped :: Reference -> Maybe Rational -> Machine ()
tellDropped at' shownBy = whenDeonticLog \ l -> do
  inPart <- liftIO (readIORef l.dlEnding)
  liftIO (writeIORef l.dlEnding Nothing)
  let dropped = reverse (maybe [] snd inPart)
  unless (null dropped) do
    noteClock at'
    at <- peekClock at'
    for_ dropped \ norm -> logStep l (plainStep at Nothing NoEvent norm DroppedByEnd) {dsEffective = at, dsObserved = shownBy <|> at}

-- | A notice ends nothing if all in the part was done before it. The second side of an
-- @ROR@ that runs one side after the other has not been looked at yet, so there the run
-- cannot tell, and says so (UNTIL-SPEC §8, item 5).
noteUnseenSide :: Reference -> Machine ()
noteUnseenSide time = do
  unseen <- unseenInPart (== ValROr)
  when unseen do
    at <- peekClock time
    inst <- instantRenderer
    tellNote $ "The notice" <> foldMap (\ t -> " at " <> inst t) at <> " is taken to count, and that may be wrong: an ROR in the part it is to end runs one side after the other,"
      <> " because a side could read an input that nobody supplied, and L4 has not looked at the second side yet."
      <> " If all of that side was done before the notice, the part was over and the notice ends nothing. Supply the input to be sure."

-- | Is an ending line running now, over a part that holds a compound of this kind which
-- runs one side after the other and has not started the second?
unseenInPart :: (RBinOp -> Bool) -> Machine Bool
unseenInPart kind = do
  stack <- liftIO . readIORef =<< asks (.stack)
  pure (or [ any unseen po.poFrames | Lockstep ls <- stack.frames, ls.lsOp == ValRUntil, maybe False (> 0) ls.lsRunning, SlotPaused po <- take 1 (slotsOf ls) ])
  where
    unseen = \ case
      ContractFrame (RBinOp1 MkRBinOp1 {op}) -> kind op
      Lockstep ls -> or [ any unseen po.poFrames | SlotPaused po <- slotsOf ls ]
      _ -> False

-- | What is kept of a part that is ended, given what it still waits for: a breach,
-- and what is owed for an earlier failure ('Standing').
keptFrom :: Int -> Reference -> WHNF -> Maybe WHNF
keptFrom c at' = \ case
  v@(ValBreached _) -> Just v
  ValObligation env party act opens due followup lest | owed env -> Just (ValObligation (ended env) party act opens due followup lest)
  ValQuantified env d | owed env -> Just (ValQuantified (ended env) d)
  ValGroup shown grp | owed grp.env -> Just (ValGroup shown (keptGroup at' grp))
  -- an ROR that is lost is a breach, whatever still waits in it
  ValHeld answer (ValROp _ ValROr _ _) | not (stillOpen answer) -> Just answer
  -- a breach by one of a group stands, whoever still waits in it
  ValHeld answer whole@(ValGroup _ _) | not (stillOpen answer) -> Just (maybe answer (ValHeld answer) (keptFrom c at' whole))
  ValHeld _ whole -> keptFrom c at' whole
  -- a remedy with an ending of its own is kept with it
  ValROp env ValRUntil part closings -> case side part of
    Just v | owed env -> Just (ValROp (ended env) ValRUntil (Right v) (either Left (Right . afterTheEnd at') closings))
    kept -> kept
  ValROp env ValRAnd l r -> joined env ValRAnd (side' env l) (side' env r)
  -- a side of an ROR that is lost while the other is open is no breach
  ValROp env ValROr l r -> joined env ValROr (open env l) (open env r)
  _ -> Nothing
  where
    owed = Map.member (endingUnique 'o' c)
    ended = keptAt at'
    side = either (const Nothing) (keptFrom c at')
    -- a side that has not begun, or that has refused, goes with its compound
    side' env = either (\ e -> if owed env then Just (Left e) else Nothing) (fmap Right . keptFrom c at')
    open env s = if either (const False) (not . stillOpen) s then Nothing else side' env s
    joined env op l r = case (l, r) of
      (Just a, Just b)          -> Just (ValROp (ended env) op a b)
      (Just (Right v), Nothing) -> Just v
      (Nothing, Just (Right v)) -> Just v
      -- an expression is no value: beside FULFILLED it is all that is left
      (Just a, Nothing)         -> Just (ValROp (ended env) ValRAnd a (Right ValFulfilled))
      (Nothing, Just b)         -> Just (ValROp (ended env) ValRAnd (Right ValFulfilled) b)
      (Nothing, Nothing)        -> Nothing

keptAt :: Reference -> Environment -> Environment
keptAt at' = Map.insert lifecycleKeptUnique at' . Map.insert lifecycleEndedUnique at'

keptGroup :: Reference -> Group -> Group
keptGroup at' MkGroup {env, left, ..} = MkGroup {env = keptAt at' env, left = member' <$> left, ..}
  where
    member' = \ case
      ValObligation e party act opens due followup lest -> ValObligation (Map.insert lifecycleKeptUnique at' e) party act opens due followup lest
      v -> v

-- | The ending lines of a remedy that is kept go on after the end.
afterTheEnd :: Reference -> WHNF -> WHNF
afterTheEnd at' = go
  where
    mark = keptAt at'
    go = \ case
      ValObligation env party act opens due followup lest -> ValObligation (mark env) party act opens due followup lest
      ValQuantified env d -> ValQuantified (mark env) d
      ValGroup shown grp -> ValGroup (go shown) (keptGroup at' grp)
      ValHeld answer whole -> ValHeld answer (go whole)
      ValROp env op l r -> ValROp (mark env) op (go <$> l) (go <$> r)
      v -> v

-- | Say what an act ended: which duties are dropped, and which stay owed.
noteEnded :: Closing -> WHNF -> Maybe WHNF -> Rational -> Machine ()
noteEnded closing part left now = do
  inst <- instantRenderer
  let described = \ case
        ValObligation env party act opens due followup lest
          | isCount lest || isLate followup || nobodyCan act -> pure []
          | otherwise -> do
              who <- either (partyNamed env) (fmap prettyLayout . peekNF) party
              what <- withValues env act
              -- while the window has still to open, its end counts from the opening
              let pending = case opens of
                    Right (Just (ValNumber o)) -> o
                    _                          -> 0
                  by = case due of
                    Right (ValNumber n) -> ", due by " <> inst (now + pending + n)
                    _                   -> ""
              pure [(act.modal `elem` [DMust, DDo], "PARTY " <> who <> " " <> Text.strip (prettyLayout what) <> by)]
        ValHeld _ whole   -> described whole
        ValROp _ ValRUntil l _ -> side l
        ValROp _ _ l r    -> (<>) <$> side l <*> side r
        ValGroup shown _  -> described shown
        _                 -> pure []
      side = either (const (pure [])) described
  every <- described part
  kept <- maybe (pure []) described left
  -- a ban or a permission that stops has nothing unfinished in it
  let dropped = [ d | (True, d) <- every List.\\ kept ]
  unless (null dropped && null kept) $ tellNote $ (if isJust (lastDayOf closing.how) then "The last day, " <> inst now <> ", is over." else "The part under UNTIL ended at " <> inst now <> ".")
    <> (if null dropped then "" else " Ended unfinished: " <> Text.intercalate "; " dropped <> ".")
    <> (if null kept then "" else " Kept, for an earlier failure: " <> Text.intercalate "; " (map snd kept) <> ".")

-- | A party that is still an expression: by its value where it is a name that has one, and
-- otherwise as it is written.
partyNamed :: Environment -> Expr Resolved -> Eval Text
partyNamed env e = case e of
  App _ r [] | Just rf <- lookupTerm env r -> peekWHNF rf >>= \ case
    -- a value with a part that nothing has needed yet is better called by its name
    Just v | all (const False) v -> prettyLayout <$> peekNF v
           | otherwise -> maybe (prettyLayout e) prettyLayout <$> liftIO (readWhole v)
    Nothing -> pure (prettyLayout e)
  _ -> pure (prettyLayout e)

-- | An act with the values in it that its environment already holds, where they are
-- numbers, strings or plain names: @provide month 3@, and not @provide month n@.
withValues :: Environment -> RAction Resolved -> Eval (RAction Resolved)
withValues env act = Optics.traverseOf (Optics.gplate @(Expr Resolved)) (Optics.transformMOf (Optics.gplate @(Expr Resolved)) written) act
  where
    binders = [ getUnique r | PatVar _ r <- Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Pattern Resolved))) act.action ]
    written = \ case
      e@(App ann r []) | getUnique r `notElem` binders, Just rf <- lookupTerm env r -> flip fmap (peekWHNF rf) \ case
        Just (ValNumber n)         -> Lit ann (NumericLit ann n)
        Just (ValString t)         -> Lit ann (StringLit ann t)
        Just (ValConstructor c []) -> App ann c []
        _                          -> e
      e -> pure e

-- | An in-step compound with a side that waits, and nothing decided: the next
-- turn, or the next cell of the stream.
lockstepGoOn :: LockstepFrame -> Machine Config
lockstepGoOn ls = nextTurn ls >>= \ case
  Just turn -> askTurn ls turn
  Nothing   -> do
    setDyn ls.lsBase
    pushFrame (Lockstep ls {lsRunning = Nothing})
    continueRef ls.lsStream

-- | What an @ROR@ answers when its events end with one side lost and @v@, the
-- other side's value, its answer: @v@, with the whole @ROR@ beside it
-- ('ValHeld') when @v@ still waits and the lost side's instant has not passed
-- yet. Only then can the lost side matter again: if @v@ is lost at that same
-- instant, both are blamed (card S4, condition (2)), and what the lost side
-- still waits on may join its list. Once the instant has passed the lost side
-- is let go, as it is within one run ('readLostAlternatives', N17), unless it has
-- read or recorded something: what it recorded is skipped once the other side is
-- fulfilled (N18, RAINDELAY), and that can come in a later call
-- (legalese/l4-ide#1260).
rorSurvivor :: LockstepFrame -> WHNF -> Eval WHNF
rorSurvivor ls v
  | stillOpen v
  , [SlotDone v1, SlotDone v2] <- slotsOf ls
  , let lost = [ r | ValBreached r <- [shownValue v1, shownValue v2] ] = do
      st <- readEvalRef (.siblings)
      let traced = or [ (ls.lsScope, i) `Set.member` st.ssTraced | (i, shownValue -> ValBreached _) <- [(0, v1), (1, v2)] ]
      letGo <- if traced then pure False else and <$> for lost (settledBy (standingAt [v] (lockstepSpan ls)))
      if letGo
        then pure v
        else heldBeside (plain v) <$> leftOpen ls.lsScope ls.lsEnv ls.lsOp v1 v2
  | otherwise = pure v
  where
    -- 'v' is in the compound too, with all that is held in it. Holding that
    -- twice would double what a walk has to look at with every such 'ROR' in
    -- the next
    plain = \ case
      ValHeld answer _  -> answer
      ValROp env op l r -> ValROp env op (plain <$> l) (plain <$> r)
      other             -> other

-- | A compound that stands open when its events run out, as a value, with the
-- mark by which a run that applies it to more events knows it again
-- ('reopenScope').
leftOpen :: Int -> Environment -> RBinOp -> WHNF -> WHNF -> Eval WHNF
leftOpen scope env op l r = leftOpenWith scope env op (Right l) (Right r)

-- | 'leftOpen' for operands that need not be values: an alternative that
-- refused is kept as the expression that refuses ('refusedAlternative').
leftOpenWith :: Int -> Environment -> RBinOp -> MaybeEvaluated -> MaybeEvaluated -> Eval WHNF
leftOpenWith scope env op l r = do
  mark <- instantCarrier (ValNumber (fromIntegral scope))
  sref <- asks (.siblings)
  liftIO (modifyIORef' sref (leaveScope mark scope))
  pure (ValROp (Map.insert lifecycleScopeUnique mark env) op l r)

-- | What an alternative that refused is, in the residual of an @ROR@ whose
-- events ended with it held and another alternative still owed (card S1,
-- condition (3)): the expression @REFUSE "reason"@, unevaluated. A run that
-- applies the residual to more events starts it again, and it refuses at once
-- and is held again, so a run cut in two answers as one run does. It is no
-- value: a refusal is never turned into one.
refusedAlternative :: Refusal -> MaybeEvaluated
refusedAlternative r = Left (Refuse emptyAnno (Lit emptyAnno (StringLit emptyAnno r.message)))

-- | A compound inside the part of an @UNTIL@ that waits for its turn is told what
-- the part is told, and hands it to its own sides.
lockstepTold :: LockstepFrame -> Signal -> Machine Config
lockstepTold ls signal = lockstepNext ls {lsAsking = Nothing, lsTurn = Just Act, lsTelling = Just signal, lsRound = holding, lsOver = isOver}
  where
    isOver = case signal of { DueBy {} -> False; _ -> True }
    -- the sides that have the event in hand
    holding = [ i | (i, SlotPaused MkPausedOperand {poFor = ItsTurn {}}) <- zip [0 ..] (slotsOf ls) ]

-- | The frame of an in-step compound gets a value: the operand that was
-- running has finished, or the next cell of the stream has arrived.
lockstepReturn :: LockstepFrame -> WHNF -> Machine Config
lockstepReturn ls val = case ls.lsRunning of
  Just i | Just step <- ls.lsGroup -> do
    for_ ls.lsRest \ gate -> linkGate gate ls.lsStream
    memberDone ls {lsRunning = Nothing, lsRest = Nothing} step {current = i} val
  Just i -> lockstepNext ls {lsRunning = Nothing, lsSlots = setSlot i (SlotDone val) ls.lsSlots}
  Nothing | Just turn <- ls.lsAsking -> takeTurn ls turn
  Nothing | Just (e, rest) <- ls.lsHead -> handOut e rest
  Nothing -> case val of
    ValCons e rest -> do
      tracing <- asks (isJust . (.evalTrace))
      if tracing
        then do
          -- the operands run with the trace muted (Note [Operands in step]),
          -- so the event is forced here, where the trace records it beside
          -- the stream it came from; an operand forces it anyway when it
          -- takes it, so this moves the force and adds none
          pushFrame (Lockstep ls {lsHead = Just (e, rest)})
          continueRef e
        else handOut e rest
    ValNil ->
      lockstepNext ls {lsCell = Just Nothing, lsTurn = Nothing, lsRound = pausedSlots ls.lsSlots}
    _ -> internalException $ RuntimeTypeError $
      "expected a list of events but found: " <> prettyLayout val
  where
    -- a barrier's own deadline is worked out before its members see the first
    -- event, because none of them takes one that comes after it ('pastGroup')
    handOut _ _
      | Just step <- ls.lsGroup
      , GroupDeadlineUnread <- step.within
      , Just d <- joinStateDue step.ctx = do
          setDyn ls.lsBase {dyMuted = ls.lsBase.dyMuted + 1}
          pushFrame (Lockstep ls {lsHead = Nothing})
          readGroupDeadline step.ctx Nothing d
    handOut e rest = do
      let n = ls.lsTaken + 1
      newStep ls
      -- everything has lapsed that the event before this one had passed
      before <- maybe (pure Nothing) peekStamp (join ls.lsCell)
      lockstepNext ls {lsHead = Nothing, lsStream = rest, lsCell = Just (Just e), lsTurn = Nothing, lsReached = before <|> ls.lsReached, lsTaken = n, lsRound = pausedSlots ls.lsSlots}

-- | An operand forced the gate of the compound numbered @g@: store it, with
-- the frames it pushed above the compound's frame, and go on.
lockstepPause :: Int -> Machine Config
lockstepPause g = do
  stackRef <- asks (.stack)
  s <- liftIO (readIORef stackRef)
  case s.frames of
    UpdateThunk gateRef saved _ : framesAbove -> do
      -- the gate's force is not finished: its read span closes as an
      -- unforced thunk's does, and the gate is written when it resumes
      void (swapCtxReads saved)
      pauseOperand g (s.size - 1) framesAbove (const (NextEvent gateRef))
    _ -> internalException $ RuntimeTypeError
      "the next event of an in-step compound was asked for outside a thunk"

-- | An operand of the compound numbered @g@ waits for its turn with the event it
-- has ('awaitTurn'), and is handed @val@ then.
pauseForTurn :: Int -> Turn -> WHNF -> Machine Config
pauseForTurn g turn val = do
  s <- liftIO . readIORef =<< asks (.stack)
  pauseOperand g s.size s.frames (ItsTurn turn val . (.lsRest))

-- | Store the running operand of the compound numbered @g@, with the frames it
-- has pushed above the compound's frame, and go on. The stack is given.
pauseOperand :: Int -> Int -> [Frame] -> (LockstepFrame -> WaitsFor) -> Machine Config
pauseOperand g size frames waitsFor =
      case break (ownsGate g) frames of
        (segment, Lockstep ls : framesBelow) | Just i <- ls.lsRunning -> do
          stackRef <- asks (.stack)
          liftIO (writeIORef stackRef (MkStack (size - 1 - length segment) framesBelow))
          dyn <- captureDyn
          let po = MkPausedOperand {poFrames = segment, poFor = waitsFor ls, poDyn = dyn}
          -- an ROR alternative that is an RAND already lost is read as such
          -- at the end of the round ('readLostAlternatives'), when it is
          -- known whether another alternative is still open. If another
          -- might be, its waiting obligations stop counting as open now,
          -- before the next alternative takes the event: that alternative
          -- may re-arm the ROR, as a LEST does, and one event that passes
          -- many deadlines would otherwise hold one more of them open per
          -- level (BudgetSpec, "a residual thrown away is no longer open")
          let maybeOpen j = j /= i && j `notElem` map fst ls.lsDropped && j `notElem` map fst ls.lsHeld
                && case Seq.lookup j ls.lsSlots of { Just (SlotDone (shownValue -> ValBreached _)) -> False; Just (SlotRefused _) -> False; _ -> True }
          held <- case ls.lsOp of
            ValROr | any maybeOpen [0 .. Seq.length ls.lsSlots - 1] -> lostIn segment >>= \ case
              True -> do
                let n = waitingIn segment
                closedRef <- asks (.closes)
                liftIO (modifyIORef' closedRef (+ n))
                pure [(i, n)]
              False -> pure []
            _ -> pure []
          lockstepNext ls {lsRunning = Nothing, lsSlots = setSlot i (SlotPaused po) ls.lsSlots, lsHeld = held <> ls.lsHeld}
        _ -> internalException $ RuntimeTypeError
          "an operand asked for the next event of a compound that is not waiting for it"

-- | Unwinding through an in-step compound: the paused operands are unwound as
-- if they were on the stack, and their gates are made forcible again.
unwindLockstep :: LockstepFrame -> Eval ()
unwindLockstep ls = do
  for_ (slotsOf ls) \ case
    SlotPaused po -> unwindPaused po
    _             -> pure ()
  setDyn ls.lsBase

-- | At the end of an @ROR@'s round, each waiting alternative that is an
-- @RAND@ already lost and settled ('settledRandIn') is read as breached, and
-- its waiting part dropped, but only while another alternative is still
-- open (waiting, and not lost: 'lostIn'), or another was fulfilled in this
-- round, which settles the choice anyway. The breached alternative can then
-- be dropped beside the open one (N17). When no other alternative is open,
-- every lost alternative keeps running its waiting part, so that its later
-- failures join its list as card S2 (option A) has them join any @RAND@'s,
-- and the @ROR@'s breach comes from 'RBinOp2' when they end (card S4 of the
-- Semantics Rulings bench, option C, condition (3); NORM-LOG-SPEC §6.1).
-- Read at the end of the round rather than when the alternative pauses,
-- because only then is it known whether the alternatives after it are open.
readLostAlternatives :: LockstepFrame -> Machine LockstepFrame
readLostAlternatives ls
  | ValROr <- ls.lsOp = do
      let waiting = [ (i, po) | (i, SlotPaused po) <- zip [0 :: Int ..] (slotsOf ls), i `notElem` map fst ls.lsDropped ]
      flags <- for waiting \ (i, po) -> (i, po,) <$> lostIn po.poFrames
      let open = [ i | (i, _, False) <- flags ]
          settles = or [ True | SlotDone ValFulfilled <- slotsOf ls ]
          done = [ v | (i, SlotDone v) <- zip [0 :: Int ..] (slotsOf ls), i `notElem` map fst ls.lsDropped ]
      -- asked only if no other is open: where the compound stands is worked out
      -- from everything left waiting in it ('startClocks')
      doneLost <- if null open then for done \ v -> case shownValue v of
        ValBreached r -> settledBy (lockstepSpan ls) r
        _             -> pure False
        else pure []
      let allLost = null open && and doneLost
      -- the breaches are read only for the alternatives that are dropped:
      -- reading one walks the whole compound, which would be done again at
      -- every level of a chain of nested RORs
      lost <- if null open && not settles
        then pure []
        else fmap catMaybes $ for [ (i, po) | (i, po, True) <- flags ] \ (i, po) ->
          fmap (\ (r, logs) -> (i, po, r, logs)) <$> settledRandIn po.poFrames
      -- an alternative held when it paused and not dropped now, because no
      -- other is open or its breach cannot be read, counts as open again
      let restored = sum [ n | (i, n) <- ls.lsHeld, i `notElem` [ j | (j, _, _, _) <- lost ] ]
      when (restored > 0) do
        closedRef <- asks (.closes)
        liftIO (modifyIORef' closedRef (subtract restored))
      if null lost
        then pure ls {lsHeld = [], lsAllLost = allLost}
        else do
          for_ lost \ (i, po, _, logs) -> do
            logs
            -- one held when it paused is no longer counted as open already
            if i `elem` map fst ls.lsHeld then unwindPaused po else dropPaused po
          -- after the drops, which unwind state-restoring frames of their own
          setDyn ls.lsBase
          pure ls {lsSlots = foldr (\ (i, _, r, _) -> setSlot i (SlotDone (ValBreached r))) ls.lsSlots lost, lsHeld = [], lsAllLost = False}
  | otherwise = pure ls

-- | Is a waiting alternative lost, whatever it does later? An @RAND@ run in
-- step is, once one of its operands is (a breach an event later than its
-- instant has passed, or a waiting operand that is lost); an @ROR@ run in
-- step is, once every alternative it has not dropped is, as it found at the
-- end of its last round ('lsAllLost'). Anything else,
-- a plain waiting obligation or a compound run one operand after the other,
-- is read as not lost (assumed, not ruled). It says only whether the
-- alternative can still be fulfilled; 'settledRandIn' reads the breach.
lostIn :: [Frame] -> Eval Bool
lostIn frames = case dropWhile passesOnFrame frames of
  Lockstep top : under | all passesOnFrame under -> lostFrame top
  _ -> pure False
  where
    lostFrame ls = case ls.lsOp of
      _ | Just step <- ls.lsGroup -> anyM (settledBy (lockstepSpan ls)) (groupBreaches step)
      ValROr  -> pure ls.lsAllLost
      ValRAnd -> anyM slotLost (slotsOf ls)
      _       -> anyM slotLost (take 1 (slotsOf ls))
      where
        slotLost = \ case
          SlotDone (shownValue -> ValBreached r) -> settledBy (lockstepSpan ls) r
          SlotPaused po -> lostIn po.poFrames
          _ -> pure False
    anyM f = \ case
      []     -> pure False
      x : xs -> f x >>= \ b -> if b then pure True else anyM f xs

-- | Does an @ROR@'s surviving alternative's value stand alone, beside the
-- breaches of the alternatives it dropped? Yes unless it is a breach that
-- took effect no later than one of theirs ('lockstepNext').
survivorDecides :: WHNF -> [ReasonForBreach Reference] -> Bool
survivorDecides v dropped = case shownValue v of
  ValBreached rs -> all (\ rd -> laterThan (breachEffective (breachBlame rs)) (breachEffective (breachBlame rd))) dropped
  _              -> True
  where
    laterThan (Just a) (Just b) = a > b
    laterThan _ _               = False

-- | An @ROR@ alternative that was waiting for the next event is dropped
-- (NORM-LOG-SPEC N17): its frames are unwound as an exception would unwind
-- them, its gate is made forcible again, and the obligations it was waiting
-- on are closed ('noteDropped' for a residual; Note [What the open count
-- counts]).
dropPaused :: PausedOperand -> Eval ()
dropPaused po = do
  let n = waitingIn po.poFrames
  when (n > 0) do
    closedRef <- asks (.closes)
    liftIO (modifyIORef' closedRef (+ n))
  unwindPaused po

-- | Unwind a waiting operand's frames and make its gate forcible again,
-- leaving the open count alone ('dropPaused' closes its obligations first).
unwindPaused :: PausedOperand -> Eval ()
unwindPaused po = do
  traverse_ unwindFrame po.poFrames
  case po.poFor of
    NextEvent gate -> restoreThunkOnUnwind gate Nothing
    ItsTurn {}     -> pure ()

-- | An @ROR@ alternative that is waiting at the end of a round, read as
-- lost ('readLostAlternatives'): if it is an @RAND@ run
-- in step that is already lost, because one of its operands (or of the
-- @RAND@s run in step inside them) is breached, and an event later than
-- the @RAND@'s breach instant has been handed out ('provisionalAt'), the
-- @RAND@ is lost whatever its waiting operands do later, and its breach is
-- what it would answer when its stream ended: the earliest of its operands'
-- breaches, both named on a tie ('combineBlame', as the 'RBinOp2' arms
-- combine them). A waiting plain obligation cannot change that, because any
-- breach it has later takes effect after the event that settled this one.
-- Each such @RAND@'s 'Joined' step, as those arms log it, comes back beside
-- the breach, for the caller to log if it reads the alternative as lost.
-- Anything else is read as waiting: an @RAND@ whose breach is still
-- provisional, one with no breach yet, and one with a waiting operand that
-- cannot be read (a compound run one operand after the other, a barrier, an
-- @ROR@ in step with every alternative lost), which is not looked into
-- (assumed, not ruled). An @ROR@ in step inside a waiting operand is read
-- as not lost while one of its alternatives holds no breach ('rorOpenIn').
-- Card S2 (option A) lets a settled @RAND@'s later failures join its breach,
-- and puts a later error beside it; reading it early here gives that up,
-- which is why it is done only to drop it beside an alternative still open.
--
-- This is the S2 build's "an ROR reads a settled verdict as breached", built
-- before the rest of card S2's option A ('heldBeside'): without it an @ROR@ that
-- re-arms itself in one alternative, beside an @RAND@ with an operand that
-- never ends in the other, keeps one more obligation open per round
-- (BudgetSpec, "a residual thrown away is no longer open"). Between the
-- @RAND@ and the @ROR@, and between nested @RAND@s, may be only the frames
-- that pass a value on unchanged, restoring state as they go
-- ('UpdateThunk', 'RestoreSibling', 'RestoreBehind', 'RestoreCurrentParty';
-- unwound by 'dropPaused').
settledRandIn :: [Frame] -> Eval (Maybe (ReasonForBreach Reference, Eval ()))
settledRandIn frames = case dropWhile passesOnFrame frames of
  Lockstep top : under
    | all passesOn under -> breachIn top >>= \ case
        Just (Just (r, logs)) -> do
          r' <- provisionalAt (lockstepSpan top) True r
          if isProvisional r'
            then pure Nothing
            else pure (Just (r', sequence_ logs))
        _ -> pure Nothing
  _ -> pure Nothing
  where
    breachIn ls = case ls.lsOp of
      _ | Just step <- ls.lsGroup -> groupBreachIn ls step
      ValRAnd -> randBreachIn ls
      ValROr  -> rorBreachIn ls
      -- an UNTIL is lost as its part is
      _       -> case Seq.lookup 0 ls.lsSlots of
        Just (SlotDone (shownValue -> ValBreached r)) -> pure (Just (Just (r, [])))
        Just (SlotDone _)                             -> pure (Just Nothing)
        Just (SlotPaused po)                          -> pausedBreachIn po
        _                                             -> pure Nothing
    -- a barrier with no LEST is lost as a RAND of its members is
    -- ('barrierFinish'); one with a LEST has no member that is breached
    groupBreachIn ls step = do
      readable <- for (slotsOf ls) \ case
        SlotDone _ -> pure True
        SlotPaused po -> flip fmap (pausedBreachIn po) \ case
          Just Nothing -> True
          _            -> False
        _ -> pure False
      pure if and readable
        then Just $ flip fmap (nonEmpty (groupBreaches step)) \ failed ->
          let blames  = breachBlame <$> failed
              verdict = breachOf (combineAll blames)
          in (verdict, [noteJoin (rangeOf step.ctx.deonton) (toList blames), tellGroupLost step verdict])
        else Nothing
    -- 'Nothing' when it cannot be told; @Just Nothing@ when nothing in the
    -- RAND is breached yet; otherwise its breach so far, with the steps to
    -- log, innermost first, if it is read as settled
    randBreachIn :: LockstepFrame -> Eval (Maybe (Maybe (ReasonForBreach Reference, [Eval ()])))
    randBreachIn ls = do
      perSlot <- for (slotsOf ls) \ case
        SlotDone (shownValue -> ValBreached r) -> pure (Just (Just (r, [])))
        SlotDone _ -> pure (Just Nothing)
        SlotPaused po -> pausedBreachIn po
        _ -> pure Nothing
      case sequence perSlot of
        Just [Nothing, Nothing] -> pure (Just Nothing)
        Just [Just (r, logs), Nothing] -> pure (Just (Just (r, logs <> [joined ls r LeftSide])))
        Just [Nothing, Just (r, logs)] -> pure (Just (Just (r, logs <> [joined ls r RightSide])))
        Just [Just (r1, logs1), Just (r2, logs2)] -> do
          let (decider, blame) = combineBlame ValRAnd (breachBlame r1) (breachBlame r2)
              chosen = breachOf blame
              side = case decider of
                LeftDecides  -> LeftSide
                RightDecides -> RightSide
                BothDecide   -> BothSides
          pure (Just (Just (chosen, logs1 <> logs2 <> [noteJoin ls.lsSite [breachBlame r1, breachBlame r2], joined ls chosen side])))
        _ -> pure Nothing
    -- what a waiting operand holds, read as 'randBreachIn' reads a RAND
    pausedBreachIn :: PausedOperand -> Eval (Maybe (Maybe (ReasonForBreach Reference, [Eval ()])))
    pausedBreachIn po = case dropWhile passesOnFrame po.poFrames of
      Lockstep inner : under
        | all passesOn under -> case inner.lsOp of
            ValRAnd -> breachIn inner
            -- walked once: an ROR that found every alternative lost at the
            -- end of its last round ('lsAllLost') is read for its breach,
            -- any other for an open alternative; walking it both ways would
            -- double the work at every level of nested RORs
            ValROr
              | inner.lsAllLost -> rorBreachIn inner
              | otherwise       -> rorOpenIn inner
            _ -> breachIn inner
      fs | all plainWait fs -> pure (Just Nothing)
      _ -> pure Nothing
    -- an ROR run in step inside a waiting operand: not lost yet if one of
    -- its alternatives still in play holds no breach, because that
    -- alternative can only be lost after the event just handed out, and an
    -- ROR is lost at the later of its alternatives' instants; anything else
    -- (every alternative lost, or one that cannot be read) cannot be told
    rorOpenIn :: LockstepFrame -> Eval (Maybe (Maybe (ReasonForBreach Reference, [Eval ()])))
    rorOpenIn inner = do
      open <- for [ sl | (j, sl) <- zip [0 :: Int ..] (slotsOf inner), j `notElem` map fst inner.lsDropped ] \ case
        SlotDone v | stillOpen v -> pure True
        SlotPaused po -> flip fmap (pausedBreachIn po) \ case
          Just Nothing -> True
          _            -> False
        _ -> pure False
      pure (if or open then Just Nothing else Nothing)
    -- an ROR run in step whose every alternative, dropped ones included,
    -- holds a breach that can be read: lost, with the breach the
    -- 'RBinOp2' arms and 'survivorDecides' would give when it ended (the
    -- alternatives whose failure took effect last; card S4), and its own
    -- 'Joined' step after theirs. So an ROR nested in an ROR's alternative,
    -- whose own alternatives all run on because none of them is open (card
    -- S4, condition (3)), is dropped beside an outer alternative that is
    -- open, as an ROR of three would drop it; anything else cannot be told
    rorBreachIn :: LockstepFrame -> Eval (Maybe (Maybe (ReasonForBreach Reference, [Eval ()])))
    rorBreachIn ls = do
      perSlot <- for (slotsOf ls) \ case
        SlotDone (shownValue -> ValBreached r) -> pure (Just (r, []))
        SlotPaused po -> flip fmap (pausedBreachIn po) \ case
          Just (Just x) -> Just x
          _             -> Nothing
        _ -> pure Nothing
      case sequence perSlot of
        Just [(r1, logs1), (r2, logs2)] -> do
          let (decider, blame) = combineBlame ValROr (breachBlame r1) (breachBlame r2)
              chosen = breachOf blame
              side = case decider of
                LeftDecides  -> LeftSide
                RightDecides -> RightSide
                BothDecide   -> BothSides
          pure (Just (Just (chosen, logs1 <> logs2 <> [noteJoin ls.lsSite [blame], joined ls chosen side])))
        _ -> pure Nothing
    joined ls r side = whenDeonticLog \ _ -> do
      summary <- breachSummary r
      joinedStep ls.lsScope ls.lsEnv ls.lsOp (JoinBreached summary) (breachInstants r) (Just side) False
    passesOn = passesOnFrame
    -- the frames of a plain obligation waiting for its next event
    plainWait f = waitsForEvent f || passesOn f

-- | A frame that passes a value on unchanged, restoring state as it goes
-- ('settledRandIn', 'lostIn'; unwound by 'dropPaused'). One is on top where what
-- follows a barrier waits: the gate its members waited at, which now stands for
-- the events that follow ('linkGate'). And the 'Contract11' of an act that was taken
-- stays below what its @HENCE@ goes on with, where only a match that fails looks at
-- it: a side that has taken an act is read as any other (legalese/l4-ide#1337).
passesOnFrame :: Frame -> Bool
passesOnFrame = \ case
  UpdateThunk {}         -> True
  RestoreSibling {}      -> True
  RestoreBehind {}       -> True
  RestoreCurrentParty {} -> True
  ContractFrame Contract11 {} -> True
  _                      -> False

-- | A frame that puts back the temporal context after an @EVAL AS OF@ or
-- @EVAL UNDER@, and passes the value on.
restoresTemporal :: Frame -> Bool
restoresTemporal = \ case
  EvalAsOfSystemTime2 {}        -> True
  EvalUnderValidTime2 {}        -> True
  EvalUnderRulesEffectiveAt2 {} -> True
  EvalUnderRulesEncodedAt2 {}   -> True
  _                             -> False

-- | The obligations a paused operand's frames are waiting on: one for each
-- obligation scrutinising its events ('Contract1'), and, through a compound
-- inside it that runs in step, those of its own paused operands.
waitingIn :: [Frame] -> Int
waitingIn = sum . map \ case
  Lockstep inner -> sum [ waitingIn po.poFrames | SlotPaused po <- slotsOf inner ]
  f | waitsForEvent f -> 1
    | otherwise       -> 0

-- | Is this the frame of an obligation that waits, for its next event or for its
-- turn with the one it has?
waitsForEvent :: Frame -> Bool
waitsForEvent = \ case
  ContractFrame Contract1 {}  -> True
  ContractFrame Contract5b {} -> True
  ContractFrame Contract5c {} -> True
  _                           -> False

-- | An @ROR@ run in step settles (NORM-LOG-SPEC N17), and drops these
-- alternatives. It is called only when a
-- fulfilled alternative settles the choice, and records the dropped
-- alternatives with the log position and the instant of the settle, not of each
-- drop (N18): the deadline that lapsed, or the stamp of the act. From here a plain @RECALL@ skips what they wrote ('plainView').
-- An @ROR@ that ends breached records none, so what its sides recorded stays
-- visible (ruled, PARTICIPATIONTROPHY, NORM-LOG-SPEC §6.1); and so does one
-- whose stream ends with a side failed and the other still waiting, until a
-- side wins (ruled, RAINDELAY). The cells whose view changes are handed to the
-- sibling-read check ('registerChange'): every cell with a write that a
-- dropped alternative made or was served, so that the answer does not turn on
-- which side reached a shared name first.
rorSettled :: LockstepFrame -> [Int] -> Eval (Maybe Rational)
rorSettled ls alternatives = do
  (stamp, when') <- case (ls.lsTurn, ls.lsCell) of
    (Just (Lapse d), _) -> pure (Just d, At d)
    (_, Just (Just e))  -> (\ stamp -> (stamp, maybe Unclocked At stamp)) <$> peekStamp e
    -- before the first event: the compound's own clock
    (_, Nothing)        -> (Nothing,) . (.ssClock) <$> readEvalRef (.siblings)
    (_, Just Nothing)   -> pure (Nothing, Unclocked)
  storeRef <- asks (.envLedger)
  store <- liftIO (readIORef storeRef)
  let pairs = [ (ls.lsScope, i) | i <- alternatives ]
      touched = Set.toList (Set.fromList
        [ viewKey party path
        | (party, path, prov) <- storeEntries store
        , any (passesThrough pairs) (pathsOf store prov) ])
  -- the event that showed the settle: the act itself, or the event that passed the deadline
  seen <- case ls.lsCell of
    Just (Just e) -> peekStamp e
    _             -> pure Nothing
  liftIO (writeIORef storeRef (storeDropSeen stamp seen pairs store))
  -- outside every compound there is no sibling to tell, and the list of cells
  -- is not built ('storeDrop' makes its own pass over the ledger either way)
  st <- readEvalRef (.siblings)
  when (inCompound st && not (null touched)) $
    siblingCheck (registerChange Settled when' touched)
  pure seen

-- | What a side of an @ROR@ that lapsed unused took with it.
--
-- An @ROR@ is fulfilled when one of its sides is, and a permission that nobody
-- used, or a ban that was kept, is fulfilled when its time is over. Where the other
-- side would end in a breach on its own with nothing more done, its failure falls
-- away with the @ROR@, and the author may not have meant that (@lint/exit-by-ror@
-- says so at @l4 check@, for the one shape it can read). The run sees the thing
-- itself, and says so beside the answer: it changes no value, no exit status and no
-- other note.
--
-- Whether the other side would end in a breach is not read off what is written there,
-- which has to be worked out (a @LEST@, a term that ends first, a duty with no day): the
-- machine is asked, by running that side on alone ('askAlone').
--
-- Three cases, by what the other side has done when the @ROR@ is fulfilled: its duty
-- is still open; its duty was missed before the permission lapsed; or it was missed
-- and the remedy that follows ('LEST') is still running. The record is made where
-- an obligation's time is over ('noteLapse') or a ban is broken ('noteFailed'), and read
-- where the @ROR@ settles ('rorExitNote').
data Fallen duty
  = FallenOpen duty
    -- ^ its duty was still open
  | FallenMissed duty
    -- ^ its duty was missed, and nothing that followed it was still open
  | FallenRemedy duty duty
    -- ^ its duty was missed, and the remedy that follows it was still open
  deriving stock (Functor, Foldable, Traversable)

-- | A duty that fell away: who owes it, what, by when, and where it is written.
data FallenDuty who = MkFallenDuty {owing :: who, ask :: !Text, by :: !Rational, site :: !(Maybe SrcRange)}
  deriving stock (Functor, Foldable, Traversable)

-- | How many frames from the top of the stack are looked at for the @ROR@ a lapse is in.
-- A chain of @LEST@s that names itself leaves a frame for each layer, and a lapse in each
-- would otherwise read the whole stack: the cost of the note must not grow with the
-- depth. An @ROR@ further down than this is not told of the lapse, and says nothing; nor
-- does one in compounds that go further down than this, whose terms are not all seen.
maximumRorScan :: Int
maximumRorScan = 512

-- | How many machine steps a side of an @ROR@ may take alone ('askAlone'). A duty that
-- lapses takes some tens. A side that is not done by then, such as a @LEST@ that
-- arms itself again for ever, is one that is not known to end in a breach: no note.
maximumAskSteps :: Int
maximumAskSteps = 10000

-- | How many such steps one directive may take in all, and a tenth of it where the caller
-- has set a limit on its time or memory. Past it no further side is asked, and one note
-- says so ('askAlone').
maximumAsideSteps :: Int
maximumAsideSteps = 2000000

-- | An obligation's time is over, inside a side of an @ROR@: keep what a note at
-- the settle of the @ROR@ will want. A permission that lapses with no @LEST@ written
-- and a ban that was kept with nothing after it are fulfilled by it; a duty that
-- is missed is a failure of its side. A permission with a @LEST@ written
-- (@LEST FULFILLED@ included: then the lapse is meant) and a ban with a
-- consequence of its own are kept by nothing here. The first reference is what
-- @THE DEADLINE@ will be in the @LEST@, and the second the events that follow.
noteLapse :: RAction Resolved -> MaybeEvaluated -> Maybe RExpr -> RExpr -> Environment -> Rational -> Reference -> Rational -> Reference -> Eval ()
noteLapse act party lest followup env deadline deadlineRef effective events = case act.modal of
  DMay     | isNothing lest -> unused
           | otherwise -> pure ()
  DMustNot | isNothing (somethingOf followup) -> unused
           | otherwise -> pure ()
  _ -> noteFailed act party lest env deadline (Just deadlineRef) effective events
  where
    unused = noteUnused env events (lapseOf act party env effective)

-- | A side of an @ROR@ is fulfilled by this lapse. Only where the permission or the ban is
-- the whole of the side, by its name or under an @IF@ too, and not where it is in a term,
-- in another compound, or comes after another obligation in it. There a side can have
-- done something before the lapse that the other side reads, or have something to do after
-- it, and the note was false (three readings of 2026-12-31). The events are those that
-- follow, for what lapsed.
--
-- Nor is there a note in a program that asks the norm log what became of a duty, or that
-- reads the ledger: what the other side did can turn on this very permission, or on what
-- its side recorded.
noteUnused :: Environment -> Reference -> RorLapse -> Eval ()
noteUnused env events lapse = do
  wanted <- asks (\ st -> st.askSides && isNothing st.aside && not st.normLog)
  when wanted $ uncharged $ unlessM (asks (.readsLedger)) do
    (around, _) <- waitsIn events
    recordRor [ (ls.lsGate, i) | ls <- take 1 around, ValROr <- [ls.lsOp], isNothing ls.lsGroup, Just i <- [ls.lsRunning], isWhole ls ] \ s -> s {rsUnused = Just lapse}
  where
    -- a step that follows another in the side has a @THE JOIN@ or a @THE DEADLINE@ from it,
    -- and the first has what the whole @ROR@ has
    isWhole ls = and [ at anchor env == at anchor ls.lsEnv | anchor <- [lifecycleJoinUnique, lifecycleDeadlineUnique] ]
    at anchor = fmap (.pointer) . Map.lookup anchor

-- | A duty is missed, or a ban is broken, in a side of an @ROR@ or in one that is run on
-- alone. It is a failure of every side that it is in, whatever compound is between, but
-- not of one that only asks how a contract of its own goes (@EVALTRACE@).
noteFailed :: RAction Resolved -> MaybeEvaluated -> Maybe RExpr -> Environment -> Rational -> Maybe Reference -> Rational -> Reference -> Eval ()
noteFailed act party lest env deadline fdLedTo fdAt events = do
  wanted <- asks (\ st -> st.askSides && not st.normLog)
  when wanted $ uncharged $ unlessM (asks (.readsLedger)) do
    (compounds, end) <- waitsIn events
    let around = [ (ls, i) | ls <- compounds, ValROr <- [ls.lsOp], isNothing ls.lsGroup, Just i <- [ls.lsRunning] ]
        failed = MkFailed {fdWhat = lapseOf act party env deadline, fdLest = lest, fdAfter = Map.lookup lifecycleDeadlineUnique env, fdInside = [ ls.lsScope | (ls, _) <- around ], ..}
    asks (.aside) >>= \ case
      Just a  -> when (isJust end && fmap (.pointer) end == fmap (.pointer) a.asideEnd) $
        liftIO (modifyIORef' a.asideFailed (failed :))
      Nothing -> recordRor [ (ls.lsGate, i) | (ls, i) <- around ] \ s -> s {rsFailed = failed : s.rsFailed}

-- | The compounds run in step that hand out these events, innermost first, among the first
-- 'maximumRorScan' frames, and the end of the stream where it is known. An obligation in a
-- contract run inside a side, over events of its own, is in none of that side's compounds.
waitsIn :: Reference -> Eval ([LockstepFrame], Maybe Reference)
waitsIn events0 = do
  stack <- liftIO . readIORef =<< asks (.stack)
  go (take maximumRorScan stack.frames) (maximumRorScan :: Int) events0
  where
    go frames fuel events = liftIO (readIORef events.pointer) >>= \ case
      _ | fuel <= 0 -> pure ([], Nothing)
      WHNF (ValCons _ rest) -> go frames (fuel - 1) rest
      WHNF ValNil           -> pure ([], Just events)
      _ -> turnOwner events >>= \ case
        Nothing -> linked events >>= maybe (pure ([], Nothing)) (go frames (fuel - 1))
        Just g  -> case dropWhile (not . ownsGate g) frames of
          Lockstep ls : under -> first (ls :) <$> go under (fuel - 1) ls.lsStream
          _                   -> pure ([], Nothing)
    -- a gate that stands for the events that follow ('linkGate')
    linked events = readThunk events >>= pure . \ case
      Unevaluated _ (Var _ n) env | isLink n -> Map.lookup (getUnique n) env
      _                                      -> Nothing

-- | An obligation, as the note will say it.
lapseOf :: RAction Resolved -> MaybeEvaluated -> Environment -> Rational -> RorLapse
lapseOf act party env at = MkRorLapse
  { rlSite = rangeOf act, rlParty = either (OwedBy env) OwedByValue party, rlAct = actionText act, rlDeadline = at
  , rlModal = act.modal }

-- | Do this for a note, at no cost to the directive: neither the time it takes nor what it
-- allocates counts towards a limit that the caller has set, so a note cannot turn an answer
-- into a stop.
uncharged :: Eval a -> Eval a
uncharged (MkEval run) = MkEval \ s -> do
  started <- getMonotonicTime
  allocation <- getAllocationCounter
  setAllocationCounter maxBound
  run s `Control.Exception.finally` do
    setAllocationCounter allocation
    ended <- getMonotonicTime
    modifyIORef' s.limitClock \ (MkLimitClock n began atFirst kept) -> MkLimitClock n (began + (ended - started)) atFirst kept

unlessM :: Monad m => m Bool -> m () -> m ()
unlessM asked act = asked >>= \ yes -> unless yes act

-- | Does an @ROR@ wait among these frames ('fallenAway')?
holdsRor :: [Frame] -> Bool
holdsRor frames = or
  [ (ls.lsOp == ValROr && isNothing ls.lsGroup) || or [ holdsRor po.poFrames | SlotPaused po <- slotsOf ls ]
  | Lockstep ls <- frames ]

-- | Change what is kept of each of these sides of an @ROR@.
recordRor :: [(Int, Int)] -> (RorSide -> RorSide) -> Eval ()
recordRor [] _ = pure ()
recordRor sides f = do
  sidesRef <- asks (.rorSides)
  liftIO (modifyIORef' sidesRef \ m -> foldl' bump m sides)
  where
    bump acc (g, i) = IntMap.alter (\ inner -> Just (IntMap.alter (Just . f . fromMaybe (MkRorSide Nothing [])) i (fromMaybe IntMap.empty inner))) g acc

-- | The text of what an obligation asks: @deliver@, @pay amount@.
actionText :: RAction Resolved -> Text
actionText act = Text.strip (docText (printActionPattern act.action))

-- | A party as the note says it, which is as an answer prints it: worked out whole, in a
-- run beside the run ('runAside'), since the run itself may never have needed it. A party
-- that cannot be worked out so is named as it was written.
sayWho :: Owing -> Eval Text
sayWho = \ case
  OwedByValue v -> said (pure (DoneMachine v)) (prettyLayout <$> peekNF v)
  OwedBy env e  -> said (continueExpr env e) (partyNamed env e)
  OwedByRef rf  -> said (continueRef rf) (readThunk rf >>= \ case
    Unevaluated _ e env -> partyNamed env e
    WHNF v              -> prettyLayout <$> peekNF v
    WHNFWhen _ v _ _    -> prettyLayout <$> peekNF v)
  where
    said start written = do
      (result, _, _) <- runAside [] Nothing (start `besideFrom` emptyStack >>= whole 0)
      Text.unwords . Text.words <$> either (const written) (pure . prettyLayout) result
    whole depth v
      | depth >= (8 :: Int) = pure Omitted
      | otherwise = MkNF <$> traverse (\ rf -> continueRef rf `besideFrom` emptyStack >>= whole (depth + 1)) v

-- | Run the machine from here on this stack, apart from the one that is running.
besideFrom :: Machine Config -> Stack -> Eval WHNF
besideFrom start stk = asks (.runBeside) >>= \ run -> run stk start

-- | An @ROR@ run in step is fulfilled. If a lapse at this very instant fulfilled it, say
-- what fell away with it, when a duty did. Silent where anything else settled it, and where
-- the other side would not have ended in a breach.
rorExitNote :: LockstepFrame -> [Int] -> Eval ()
rorExitNote ls fulfilled = asks (.aside) >>= \ case
  -- what failed in an ROR that is fulfilled is no failure of a side around it
  Just a  -> liftIO (modifyIORef' a.asideFailed (filter notInThis))
  Nothing -> do
    sidesRef <- asks (.rorSides)
    kept <- liftIO (readIORef sidesRef)
    unless (IntMap.null kept) $ uncharged do
      stack <- liftIO . readIORef =<< asks (.stack)
      let now = case ls.lsTurn of { Just (Lapse d) -> Just d; _ -> Nothing }
          around = [ outer.lsGate | Lockstep outer <- take maximumRorScan stack.frames, ValROr <- [outer.lsOp] ]
          forget = IntMap.map \ s -> if all notInThis s.rsFailed then s else s {rsFailed = filter notInThis s.rsFailed}
          -- all that failed in it is kept for its own sides too, so mostly there is nothing
          -- to forget, and the lists of the sides around it are not gone through
          failedHere = any (any (not . null . (.rsFailed))) (IntMap.lookup ls.lsGate kept)
      liftIO (writeIORef sidesRef $! foldl' (flip (IntMap.adjust forget)) (IntMap.delete ls.lsGate kept) (if failedHere then around else []))
      -- an @ROR@ settles in the turn in which a side is fulfilled, so a lapse of that side
      -- at that instant, the last one, is what fulfilled it ('noteLapse' keeps no lapse that
      -- a @LEST@ or a @HENCE@ of its own followed)
      for_ (IntMap.lookup ls.lsGate kept) \ sides ->
        case [ l | i <- fulfilled, Just s <- [IntMap.lookup i sides], Just l <- [s.rsUnused], Just l.rlDeadline == now ] of
          lapse : _ -> do
            fallen <- concat <$> for (zip [0 :: Int ..] (slotsOf ls)) \ (j, sl) ->
              if j `elem` fulfilled then pure [] else fallenAway ls j sl (maybe [] (reverse . (.rsFailed)) (IntMap.lookup j sides))
            unless (null fallen) do
              inst <- instantRenderer
              -- three are named, and the rest are counted ('rorExitSentence')
              named <- traverse (traverse (traverse sayWho)) (take 3 fallen)
              said <- liftIO (Control.Exception.evaluate (rorExitSentence inst ls.lsSite lapse named (length fallen - length named)))
              tellNote said
          [] -> pure ()
  where
    notInThis f = ls.lsScope `notElem` f.fdInside

-- | What a side that did not fulfil the @ROR@ loses with it, if it would end in a
-- breach on its own. Given what has failed in it so far, the first failure first.
--
-- Nothing is named where the side has an @ROR@ of its own that is not fulfilled yet, or that
-- begins after this: a duty missed in one of its sides may be no part of the breach.
fallenAway :: LockstepFrame -> Int -> OperandSlot -> [Failed] -> Eval [Fallen (FallenDuty Owing)]
fallenAway ls j slot before = case slot of
  _ | any ((/= Just ls.lsScope) . listToMaybe . (.fdInside)) before -> pure []
  SlotPaused po | holdsRor po.poFrames -> pure []
  SlotPaused _ -> maybe [] (\ (r, later) -> fallenFrom r before later) <$> askAlone ls j
  SlotDone (shownValue -> ValBreached r)
    | fallen@(_ : _) <- fallenFrom r before [] -> pure fallen
    -- it was lost in an earlier call, from whose answer this one goes on: there is no record
    -- of it here, and what the breach says was missed is all that is known
    | null before -> pure
        [ FallenMissed (MkFallenDuty (OwedByRef p) (actionText act) d (rangeOf act))
        | MissedDeadline p act d _ <- toList (blameList (breachBlame r)), act.modal `elem` [DMust, DDo] ]
  _ -> pure []

-- | The duties of a side that ends in this breach, given what had failed in it when the
-- @ROR@ was fulfilled and what fails after that, alone, each in the order it happened.
-- Of each failure that nothing answers, the first duty that led to it is named: the first
-- that was missed, and the first that was still open.
fallenFrom :: ReasonForBreach Reference -> [Failed] -> [Failed] -> [Fallen (FallenDuty Owing)]
fallenFrom r before later = once [] [] (List.sortOn asWritten ends)
  where
    -- each failure with its number and whether the @ROR@ was still open then
    numbered' = zip [0 :: Int ..] (map (True,) before <> map (False,) later)
    is (Just a) (Just b) = a.pointer == b.pointer
    is _ _               = False
    -- the failure whose @LEST@ this one is of
    parentOf (_, (_, f)) = listToMaybe [ p | p@(_, (_, g)) <- numbered', g.fdLedTo `is` f.fdAfter ]
    line x = go (length numbered') [x] x
      where go n acc y = case parentOf y of { Just p | n > 0 -> go (n - 1) (p : acc) p; _ -> acc }
    unanswered = [ x | x@(_, (_, f)) <- numbered', not (any (\ (_, (_, g)) -> f.fdLedTo `is` g.fdAfter) numbered'), isBreach f ]
    -- what is written after it, if anything, is no obligation that failed; so it is a breach
    -- only if that is one, or if the side's own breach says so
    isBreach f = case f.fdLest of
      Nothing        -> True
      Just Breach {} -> True
      Just _         -> or [ sameAs f b | b <- toList (blameList (breachBlame r)) ]
    sameAs f = \ case
      MissedDeadline _ act d _      -> rangeOf act == f.fdWhat.rlSite && d == f.fdWhat.rlDeadline
      DeclaredBreach _ _ (Just t)   -> t.effective == f.fdAt
      DeclaredBreach _ _ Nothing    -> False
    -- those in which no duty was missed, a broken ban with none before it, name nothing
    ends = [ e | x <- unanswered, let e = (listToMaybe (dutiesOf True x), listToMaybe (dutiesOf False x)), isJust (fst e <|> snd e) ]
    dutiesOf was x = [ (n, MkFallenDuty f.fdWhat.rlParty f.fdWhat.rlAct f.fdWhat.rlDeadline f.fdWhat.rlSite) | (n, (w, f)) <- line x, w == was, f.fdWhat.rlModal `elem` [DMust, DDo] ]
    once missed open = \ case
      [] -> []
      (m, o) : rest ->
        let m' = [ x | x <- toList m, fst x `notElem` missed ]
            o' = [ x | x <- toList o, fst x `notElem` open ]
            here = case (m', o') of
              ([(_, a)], [(_, b)]) -> [FallenRemedy a b]
              ([(_, a)], _)        -> [FallenMissed a]
              (_, [(_, b)])        -> [FallenOpen b]
              _                    -> []
        in here <> once (map fst m' <> missed) (map fst o' <> open) rest
    asWritten (m, o) = (place (m <|> o), place o)
    place x = (.start) <$> ((.site) . snd =<< x)

-- | Would this side of an @ROR@ end in a breach on its own, with nothing more done? If so,
-- the breach, and what fails on the way to it, the first failure first.
--
-- The side is run on from where it stands, by the machine itself and in the terms it is
-- in: the @ROR@'s frame is put back as an @AND@ whose other side is done, on a stack that
-- holds nothing below it but the @UNTIL@s and @EXPIRES@s around it. The event in hand is
-- taken as one that nobody acts in, and after it comes one more of that kind, later than
-- any deadline. What an act before the lapse did in that side counts: a duty that was
-- performed is not missed again.
--
-- The run beside the run leaves nothing behind. It has copies of all that the machine
-- writes to (the ledger, the norm log, the notes and the rest), what it writes into
-- thunks is put back, its work is not counted as the directive's, and it makes no
-- request and reads no variable of the process ('refuseOutside').
--
-- 'Nothing' where it does not end in a breach, and where that is not known: the side asks
-- for such a request, turns on an unknown input, has an error, or is not done in
-- 'maximumAskSteps'; or it asks what became of a duty (@EVER FAILED@), since the norm log
-- has in it what the side that fulfilled the @ROR@ did.
askAlone :: LockstepFrame -> Int -> Eval (Maybe (ReasonForBreach Reference, [Failed]))
askAlone ls j = do
  stepsRef <- asks (.asideSteps)
  steps <- liftIO (readIORef stepsRef)
  stack <- liftIO . readIORef =<< asks (.stack)
  terms <- if steps > 0 then termsAround (take maximumRorScan stack.frames) ls.lsStream else Nothing <$ tellNote
    ( "More RORs were fulfilled by a side in which nobody acted, and L4 did not look at what fell away with them: "
    <> "it had spent all the steps it may on the ones before." )
  flip (maybe (pure Nothing)) terms \ around -> do
    nobody <- allocateValue ValNeverMatchesParty
    nothing <- allocateValue ValNeverMatchesAct
    late <- allocateValue (ValNumber afterEveryDeadline)
    event <- allocateValue (ValEvent nobody nothing late)
    end <- allocateValue ValNil
    lastly <- allocateValue (ValCons event end)
    let quiet = quietly nobody nothing
        -- each is handed its events by the next one out, and the outermost by the stream
        linked = \ case
          []         -> pure (lastly, [])
          f : outer  -> do
            (stream, outer') <- linked outer
            gate <- mintGate f.lsGate
            pure (gate, Lockstep f {lsSlots = quiet <$> f.lsSlots, lsStream = stream} : outer')
    (result, failed, _) <- runAside (map (.lsGate) around) (Just end) do
      answer <- (`besideFrom` emptyStack) do
        (stream, outer) <- linked around
        traverse_ pushFrame (reverse outer)
        lockstepNext ls
          { lsOp = ValRAnd, lsStream = stream, lsRound = [], lsRunning = Nothing, lsDropped = [], lsHeld = [], lsAllLost = False
          , lsSlots = Seq.mapWithIndex (\ i sl -> if i == j then quiet sl else SlotDone ValFulfilled) ls.lsSlots }
      reads' <- readEvalRef (.ctxReads)
      ror <- asks (.aside) >>= maybe (pure False) (liftIO . readIORef . (.asideRor))
      pure (answer, reads'.crNormRead || ror)
    pure case result of
      Right (shownValue -> ValBreached r, False) -> Just (r, reverse failed)
      _                                          -> Nothing
  where
    -- the terms whose events these are, innermost first; 'Nothing' if they go further down
    -- than was looked
    termsAround frames events = turnOwner events >>= \ case
      Nothing -> pure (Just [])
      Just g  -> case dropWhile (not . ownsGate g) frames of
        Lockstep f : under -> fmap ([ f | f.lsOp == ValRUntil, f.lsRunning == Just 0 ] <>) <$> termsAround under f.lsStream
        _                  -> pure Nothing

-- | An instant later than any deadline a contract could have, on a clock of days or of
-- seconds.
afterEveryDeadline :: Rational
afterEveryDeadline = 10 ^ (15 :: Int)

-- | What waits here with an event in hand has one in which this party does this act.
quietly :: Reference -> Reference -> OperandSlot -> OperandSlot
quietly who what = \ case
  SlotPaused po -> SlotPaused po {poFrames = frame <$> po.poFrames}
  sl            -> sl
  where
    frame = \ case
      ContractFrame (Contract5b CheckTiming {ev'party = _, ev'act = _, ..}) ->
        ContractFrame (Contract5b CheckTiming {ev'party = who, ev'act = what, ..})
      ContractFrame (Contract5c LookAtEvent {look = PartyWHNF {ev'party = _, ev'act = _, ..}, party, late}) ->
        ContractFrame (Contract5c LookAtEvent {look = PartyWHNF {ev'party = who, ev'act = what, ..}, party, late})
      Lockstep inner -> Lockstep inner {lsSlots = quietly who what <$> inner.lsSlots}
      f -> f

-- | Do this beside the run, within 'maximumAskSteps' and what is left of
-- 'maximumAsideSteps', and leave nothing behind: every cell the evaluation writes to is a
-- copy for as long, but for the two that only number what is new, and every thunk is put
-- back as it was. The gates are those of the terms the side is in ('asideTerms'), and the
-- reference is the end of its events. Comes back with what failed on the way, the latest
-- first, and with how many steps it took.
--
-- It ends early at a limit that the caller has set on the directive's time, and what it
-- took of that and of the memory is not the directive's ('uncharged').
runAside :: [Int] -> Maybe Reference -> Eval a -> Eval (Either EvalException a, [Failed], Int)
runAside asideTerms asideEnd act = do
  stepsRef <- asks (.asideSteps)
  total <- liftIO (readIORef stepsRef)
  let steps = min total maximumAskSteps
  s <- MkEval pure
  asideChanged <- liftIO (newIORef [])
  asideFailed <- liftIO (newIORef [])
  asideRor <- liftIO (newIORef False)
  copied <- liftIO do
    envLedger <- copy s.envLedger
    parties <- copy s.parties
    currentParty <- copy s.currentParty
    siblings <- copy s.siblings
    siblingStarts <- copy s.siblingStarts
    rorSides <- newIORef IntMap.empty
    laterParts <- copy s.laterParts
    recordedParts <- copy s.recordedParts
    moment <- copy s.moment
    afresh <- copy s.afresh
    sidesClash <- copy s.sidesClash
    traceMuted <- copy s.traceMuted
    temporalContext <- copy s.temporalContext
    ctxReads <- newIORef noReads
    reofferedEvents <- copy s.reofferedEvents
    notes <- newIORef mempty
    unknownSteps <- copy s.unknownSteps
    unknownReached <- copy s.unknownReached
    armings <- copy s.armings
    closes <- copy s.closes
    applications <- copy s.applications
    runStopped <- copy s.runStopped
    limitClock <- copy s.limitClock
    displaySteps <- newIORef steps
    deonticLog <- traverse copyDeonticLog s.deonticLog
    writtenThunks <- copy s.writtenThunks
    readThunks <- copy s.readThunks
    presumable <- copy s.presumable
    presumed <- copy s.presumed
    pure s
      { envLedger, parties, currentParty, siblings, siblingStarts, rorSides, laterParts, recordedParts, moment, afresh, sidesClash
      , traceMuted, temporalContext, ctxReads, reofferedEvents, notes, unknownSteps, unknownReached, armings, closes, applications
      , runStopped, limitClock, displaySteps, deonticLog, writtenThunks, readThunks, presumable, presumed
      , evalTrace = Nothing, openLimit = Nothing, applicationLimit = Nothing, usualApplicationLimit = Nothing
      , aside = Just MkAside {..} }
  let MkEval run = tryEval act
  liftIO do
    result <- run copied `Control.Exception.finally` putBack asideChanged
    failed <- readIORef asideFailed
    left <- readIORef copied.displaySteps
    let used = steps - max 0 left
    writeIORef stepsRef (total - used)
    pure (result, failed, used)
  where
    copy :: IORef a -> IO (IORef a)
    copy cell = readIORef cell >>= newIORef
    -- the latest write first, so that what a thunk held before the first is what stays. Of
    -- the threads that were working it out only this one's mark is put back: another's may
    -- be done with it by now, and would take its own mark for a loop
    putBack changed = do
      tid <- myThreadId
      readIORef changed >>= traverse_ \ (rf, before) -> atomicWriteIORef rf.pointer case before of
        Unevaluated tids e env -> Unevaluated (Set.filter (== tid) tids) e env
        done                   -> done

-- | The note's sentence: the @ROR@, the instant, the side that fulfilled it, and
-- the duties that fell away with the other, in the order they are written, and how many
-- more there are.
rorExitSentence :: (Rational -> Text) -> Maybe SrcRange -> RorLapse -> [Fallen (FallenDuty Text)] -> Int -> Text
rorExitSentence inst rorSite lapse fallen more = Text.unwords
  [ "The ROR" <> atLine rorSite <> " was fulfilled at " <> closed (inst lapse.rlDeadline) <> how <> ","
  , "so " <> joinWith (map describe fallen) <> (if more > 0 then " and " <> Text.textShow more <> " more" else "") <> " fell away with it;"
  , "on its own, with nothing more done, that side of the ROR would end in a breach." ]
  where
    -- a date with its weekday has a comma of its own, and the sentence goes on after it
    closed t = if "," `Text.isInfixOf` t then t <> "," else t
    atLine = foldMap \ r -> " at line " <> Text.textShow r.start.line
    inLine = foldMap \ r -> " (line " <> Text.textShow r.start.line <> ")"
    how | lapse.rlModal == DMustNot = " by a ban" <> atLine lapse.rlSite <> " that was kept"
        | otherwise                 = " by a permission" <> atLine lapse.rlSite <> " that nobody used"
    duty d = "the duty of " <> d.owing <> " to " <> d.ask <> " by " <> inst d.by <> inLine d.site
    describe = \ case
      FallenOpen d     -> duty d
      FallenMissed m   -> missed m <> ","
      FallenRemedy m d -> closed (missed m) <> " and whose remedy, " <> duty d <> ", was still open,"
    missed m = duty m <> ", which was missed at " <> inst m.by
    -- a description that ends in a comma has its relative clause closed, and needs no
    -- comma of the list's own
    joinWith = \ case
      []     -> ""
      [x]    -> x
      x : xs -> x <> (case xs of { [_] | more == 0 -> " and "; _ | "," `Text.isSuffixOf` x -> " "; _ -> ", " }) <> joinWith xs

-- | A cell as the sibling-read check names it: the ledger it is in, a party's
-- own or ('Nothing') the official record, and its name.
viewKey :: Maybe Text -> Path -> (LedgerKey, Text)
viewKey party path = (maybe OfficialKey OwnKey party, Text.intercalate "'s " path)

setSlot :: Int -> OperandSlot -> Seq OperandSlot -> Seq OperandSlot
setSlot = Seq.update

-- | The operands of a compound run in step, left first.
slotsOf :: LockstepFrame -> [OperandSlot]
slotsOf ls = toList ls.lsSlots

pausedSlots :: Seq OperandSlot -> [Int]
pausedSlots xs = [ i | (i, SlotPaused _) <- zip [0 ..] (toList xs) ]

-- ----------------------------------------------------------------------------
-- Per-force context-read tracking (T6).
--
-- Value-affecting reads of the temporal context MUST go through the readTc*
-- helpers below so the observation lands in the current force span's
-- accumulator (see the READER CONTRACT on 'TemporalContext').
-- ----------------------------------------------------------------------------

-- | Merge an observation into the current force span's accumulator.
noteCtxRead :: CtxReads -> Eval ()
noteCtxRead r = do
  accRef <- asks (.ctxReads)
  liftIO (modifyIORef' accRef (<> r))

-- | STATE-AS-LEDGER write-poison bit (see 'crLedgerWrite'): record that the
-- current force span APPENDED to the ledger (a RECORD\/COMMIT\/ATTEST\/ADVISE).
-- A force so marked must never be cached as a 'WHNFWhen' — a re-force would
-- replay the write (double-append) — so the @UpdateThunk@ arm of 'backward'
-- caches it as a plain 'WHNF' (snapshot at first force: the write fires
-- exactly once) instead. Rides the 'ctxReads' accumulator so it inherits the
-- span save\/merge discipline (including exceptional unwind) for free.
noteLedgerWrite :: Eval ()
noteLedgerWrite = noteCtxRead noReads { crLedgerWrite = True }

-- | STATE-AS-LEDGER read marker (see 'crLedgerRead'): record that the current
-- force span READ the ledger (a RECALL). Read-only ledger forces stay
-- 'WHNFWhen'-cacheable on their observed temporal axes — snapshot per
-- temporal scope (smucclaw\/l4-ide#914 §2B) — and on the ledger's version
-- when they read it (NORM-LOG-SPEC N12, option D): an unchanged context and
-- an unchanged ledger re-serve the first-force value, a changed context or
-- a ledger that has since been written re-forces against the current ledger.
noteLedgerRead :: Eval ()
noteLedgerRead = do
  version <- readVersion
  noteCtxRead noReads { crLedgerRead = True, crLedgerVersion = ReadEq version }

-- | A bare @RECALL@ reads the acting party's own record, so the party is part
-- of what the read depends on ('crLedgerParty').
noteBareLedgerRead :: Text -> Eval ()
noteBareLedgerRead party = noteCtxRead noReads { crLedgerParty = ReadEq party }

-- | The ledger's version and the acting party, now.
ledgerNow :: Eval LedgerNow
ledgerNow = do
  version <- readVersion
  party <- actingKey
  pure (MkLedgerNow version party)

-- | Install a new accumulator, returning the previous one. Used to open a
-- fresh span at the start of a thunk force (and to reset residue at
-- directive boundaries).
swapCtxReads :: CtxReads -> Eval CtxReads
swapCtxReads new = do
  accRef <- asks (.ctxReads)
  liftIO do
    old <- readIORef accRef
    writeIORef accRef $! new
    pure old

-- | Instrumented reader for 'tcSystemTime' (see READER CONTRACT).
readTcSystemTime :: Eval UTCTime
readTcSystemTime = do
  tc <- getTemporalContext
  noteCtxRead noReads { crSystemTime = ReadEq tc.tcSystemTime }
  pure tc.tcSystemTime

-- | Instrumented reader for 'tcDocumentTimezone' (see READER CONTRACT).
-- Records the raw 'Maybe' (pre-defaulting): a read that falls back to
-- @\"Etc\/UTC\"@ is still an observation of the axis being 'Nothing'.
readTcDocumentTimezone :: Eval (Maybe Text)
readTcDocumentTimezone = do
  tc <- getTemporalContext
  noteCtxRead noReads { crDocumentTimezone = ReadEq tc.tcDocumentTimezone }
  pure tc.tcDocumentTimezone

-- | Instrumented reader for 'tcRuleValidTime' (see READER CONTRACT).
-- Records the raw 'Maybe' (pre-fallback): a RULES EFFECTIVE DATE that falls
-- back to the localized current day is still an observation of the axis
-- being 'Nothing' (and the fallback's own system-time\/timezone reads are
-- recorded by the instrumented readers it goes through).
readTcRuleValidTime :: Eval (Maybe Time.Day)
readTcRuleValidTime = do
  tc <- getTemporalContext
  noteCtxRead noReads { crRuleValidTime = ReadEq tc.tcRuleValidTime }
  pure tc.tcRuleValidTime

-- | Instrumented reader for 'tcValidTime' (see READER CONTRACT).
-- The fact/valid-time axis. Read by RULES EFFECTIVE DATE as its first
-- fallback when the rule-version axis is unset (option (b): with no
-- rule-version pinned, law-time tracks fact-time — consistent with the
-- interval builtins, which stamp @[UnderValidTime d, UnderRulesEffectiveAt d]@
-- together per stepped day). Recorded raw (pre-fallback) so a later force
-- under a changed valid-time invalidates the cache.
readTcValidTime :: Eval (Maybe Time.Day)
readTcValidTime = do
  tc <- getTemporalContext
  noteCtxRead noReads { crValidTime = ReadEq tc.tcValidTime }
  pure tc.tcValidTime

-- | Atomically inspect-and-update a thunk. The update function additionally
-- receives the current thread id (for blackhole bookkeeping).
pokeThunk :: Reference -> (ThreadId -> Thunk -> (Thunk, a)) -> Eval a
pokeThunk rf k = asks (.aside) >>= \ beside -> liftIO do
  for_ beside \ a -> do
    before <- readIORef rf.pointer
    modifyIORef' a.asideChanged ((rf, before) :)
  tid <- myThreadId
  atomicModifyIORef' rf.pointer (k tid)

readThunk :: Reference -> Eval Thunk
readThunk rf = liftIO (readIORef rf.pointer)

-- | allocateRecursive a recursive thunk: the environment may refer back to the
-- freshly created reference. The reference does not escape before it is
-- filled in, so a plain write suffices.
allocateRecursive :: Expr Resolved -> (Reference -> Environment) -> Eval (Reference, Environment)
allocateRecursive expr env = do
  address <- newAddress
  pointer <- liftIO (newIORef (WHNF ValNil)) -- placeholder, overwritten below before rf escapes
  let rf = MkReference address pointer
      env' = env rf
  liftIO (writeIORef pointer (Unevaluated Set.empty expr env'))
  traceEval (Alloc expr rf)
  pure (rf, env')

allocateValue :: WHNF -> Eval Reference
allocateValue whnf = do
  address <- newAddress
  pointer <- liftIO (newIORef (WHNF whnf))
  -- we don't trace this because it is used for allocating values in the
  -- initial environment which would be misleading in the trace
  pure (MkReference address pointer)

-- | allocateRecursive a blackhole that will be filled in later (used for mutually
-- recursive bindings). Forcing it before it is written is an error.
preAllocateRef :: Resolved -> Eval (Unique, Reference)
preAllocateRef r = do
  address <- newAddress
  rf <- liftIO do
    tid <- myThreadId
    pointer <- newIORef (Unevaluated (Set.singleton tid) (error "blackhole") Map.empty)
    pure (MkReference address pointer)
  traceEval (AllocPre r rf)
  pure (getUnique r, rf)

data Config
  = ForwardMachine Environment (Expr Resolved)
  | MatchBranchesMachine (Maybe PmSynthetic) Reference Environment [Branch Resolved]
    -- ^ the group, when the CONSIDER was generated from a multi-clause
    -- definition's clauses, or the reading of a field (see 'noBranchFor')
  | MatchPatternMachine Reference Environment (Pattern Resolved)
  | BackwardMachine WHNF
  | EvalRefMachine Reference
  | DoneMachine WHNF

-- Smart constructors for the next machine configuration. These used to be
-- pattern synonyms over the defunctionalized 'Machine' GADT.

continueExpr :: Environment -> Expr Resolved -> Machine Config
continueExpr env e = pure (ForwardMachine env e)
{-# INLINE continueExpr #-}

continueBranches :: Maybe PmSynthetic -> Reference -> Environment -> [Branch Resolved] -> Machine Config
continueBranches g r env e = pure (MatchBranchesMachine g r env e)
{-# INLINE continueBranches #-}

continuePattern :: Reference -> Environment -> Pattern Resolved -> Machine Config
continuePattern r env pat = pure (MatchPatternMachine r env pat)
{-# INLINE continuePattern #-}

continueBackward :: WHNF -> Machine Config
continueBackward whnf = pure (BackwardMachine whnf)
{-# INLINE continueBackward #-}

continueRef :: Reference -> Machine Config
continueRef r = pure (EvalRefMachine r)
{-# INLINE continueRef #-}

continueDone :: WHNF -> Machine Config
continueDone whnf = pure (DoneMachine whnf)
{-# INLINE continueDone #-}


forwardExpr :: Environment -> Expr Resolved -> Machine Config
forwardExpr env = \ case
  RAnd _ann e1 e2 -> continueBackward (ValROp env ValRAnd (Left e1) (Left e2))
  -- an ending line, as 'endingLines' writes it
  App _ann f [part, closing] | f `sameResolved` untilRef -> continueBackward (ValROp env ValRUntil (Left part) (Left closing))
  App _ann f [] | any (sameResolved f) [anyoneRef, nobodyRef] -> continueBackward (ValConstructor f [])
  ROr  _ann e1 e2 -> continueBackward (ValROp env ValROr (Left e1) (Left e2))
  -- The surface connectives do not survive type checking (it rewrites them to
  -- applications of the built-ins, below), but should one reach here it gets
  -- the same frames.
  And  _ann e1 e2 -> connective env ConnAnd e1 (Just e2)
  Or   _ann e1 e2 -> connective env ConnOr e1 (Just e2)
  Implies _ann e1 e2 -> connective env ConnImplies e1 (Just e2)
  Not _ann e -> connective env ConnNot e Nothing
  Equals _ann e1 e2 -> do
    pushFrame (BinOp1 BinOpEquals e2 env)
    continueExpr env e1
  Plus _ann e1 e2 -> do
    pushFrame (BinOp1 BinOpPlus e2 env)
    continueExpr env e1
  Minus _ann e1 e2 -> do
    pushFrame (BinOp1 BinOpMinus e2 env)
    continueExpr env e1
  Times _ann e1 e2 -> do
    pushFrame (BinOp1 BinOpTimes e2 env)
    continueExpr env e1
  DividedBy _ann e1 e2 -> do
    pushFrame (BinOp1 BinOpDividedBy e2 env)
    continueExpr env e1
  Modulo _ann e1 e2 -> do
    pushFrame (BinOp1 BinOpModulo e2 env)
    continueExpr env e1
  Leq _ann e1 e2 -> do
    pushFrame (BinOp1 BinOpLeq e2 env)
    continueExpr env e1
  Geq _ann e1 e2 -> do
    pushFrame (BinOp1 BinOpGeq e2 env)
    continueExpr env e1
  Lt _ann e1 e2 -> do
    pushFrame (BinOp1 BinOpLt e2 env)
    continueExpr env e1
  Gt _ann e1 e2 -> do
    pushFrame (BinOp1 BinOpGt e2 env)
    continueExpr env e1
  Proj _ann e l ->
    continueExpr env (App emptyAnno l [e]) -- we desugar projection to plain function application
  -- an operand of an in-step compound wants the next event (Note [Operands in step])
  Var _ann n | isGate n -> lockstepPause (getUnique n).unique
  Var ann n -> do -- still problematic: similarity / overlap between this and App with no args
    -- Auto-apply a discharged import only in VALUE position. The App case above
    -- fetches the function it is about to apply by re-entering here, and
    -- applying it twice would hand the caller the RESULT where it expects a
    -- function: measured, that took @legal/promissory-note.l4@ and
    -- @legal/regcf/regcf.l4@ red with "expected a function but found:
    -- Money OF ...". An argument is never in this position -- arguments are
    -- allocated, not forwarded -- so an 'App1' carrying arguments on top of the
    -- stack means this reference is the function of that application.
    --
    -- An operand of RAND or ROR is evaluated above an application too: the
    -- compound's own, which gives the operand the time and the events. That one
    -- is an 'App1Operand', not an 'App1', so it is not this reference's call
    -- and an imported rule that reads a section GIVEN and returns a contract is
    -- applied to its own cell here before it is handed them (smucclaw/l4-ide#1118;
    -- as an 'App1' it stopped with "given signatures' values' lengths do not
    -- match"). A reference under an IF, a CONSIDER, a WHERE or a LET that is
    -- itself the operand is reached with that frame still on top, or, inside a
    -- HENCE or a LEST, with the hand-off frame ('operandHandoff') on top, which
    -- is not a call either.
    beingApplied <- topFrameAppliesArguments
    -- A bare JSONDECODE in value position, passed as a function, decodes at
    -- the type its own reference was checked at ('jsonDecodeTargetOfReference').
    target <- if beingApplied then pure Nothing else jsonDecodeTargetOfReference ann n
    case target of
      Just ty -> continueBackward (ValUnaryBuiltinFun (UnaryJsonDecodeAt ty))
      Nothing -> do
        r <- expectTerm env n
        if beingApplied then continueRef r else autoApplyDischargedImport r
  Cons _ann e1 e2 -> do
    rf1 <- allocate_ e1 env
    rf2 <- allocate_ e2 env
    continueBackward (ValCons rf1 rf2)
  Lam _ann givens e ->
    continueBackward (ValClosure givens e env)
  App _ann n [] ->
    expectTerm env n >>= autoApplyDischargedImport
  App ann n es@(_ : _) -> do
    -- Handle temporal context override: EVAL AS OF SYSTEM TIME <serial> <thunk>
    -- The second argument is evaluated under the mutated temporal context.
    case getUnique n of
      uniq | uniq == TypeCheck.evalAsOfSystemTimeUnique
           , [dateExpr, thunkExpr] <- es -> do
               thunkRef <- allocate_ thunkExpr env
               pushFrame (EvalAsOfSystemTime1 thunkRef env)
               continueExpr env dateExpr
      uniq | uniq == TypeCheck.evalUnderValidTimeUnique
           , [dateExpr, thunkExpr] <- es -> do
               thunkRef <- allocate_ thunkExpr env
               pushFrame (EvalUnderValidTime1 thunkRef env)
               continueExpr env dateExpr
      uniq | uniq == TypeCheck.evalUnderRulesEffectiveAtUnique
           , [dateExpr, thunkExpr] <- es -> do
               thunkRef <- allocate_ thunkExpr env
               pushFrame (EvalUnderRulesEffectiveAt1 thunkRef env)
               continueExpr env dateExpr
      uniq | uniq == TypeCheck.evalUnderRulesEncodedAtUnique
           , [dateExpr, thunkExpr] <- es -> do
               thunkRef <- allocate_ thunkExpr env
               pushFrame (EvalUnderRulesEncodedAt1 thunkRef env)
               continueExpr env dateExpr
      -- A built-in connective called by name: its operands are evaluated in
      -- its frames, as expressions, so that each shows in a trace under its
      -- own source text ('connective').
      uniq | Just conn <- builtinConnective uniq
           , Just (left, right) <- connectiveOperands conn es ->
               connective env conn left right
      _ -> do
        let expectedType = case getAnno ann of
              Anno {extra = Extension {resolvedInfo = Just (TypeInfo ty _)}} -> Just ty
              _ -> Nothing
        rs <- traverse (allocateArgument env) es
        -- An argument the checker added from a TYPICALLY default
        -- ('DefaultFill') reports itself when it is first forced, like every
        -- other default that takes effect ('registerPresumable'). It has a
        -- cell of its own ('allocateArgument'), so what is registered is this
        -- default and nothing else.
        for_ (zip es rs) \ (e, rf) ->
          for_ (exprDefaultFill e) \ fill ->
            registerPresumable rf MkPresumed
              { path       = [rawNameToText fill.binder]
              , declaredAt = fill.declaredAt
              , origin     = FromNamedApp (presumedOwner fill.owner)
              , valueText  = Nothing
              }
        when (getUnique n == ranContractUnique) enterInnerRun
        pushFrame (App1 rs expectedType)
        -- Re-enter as a 'Var'. That extra 'ForwardMachine' step is what the
        -- evaluation tracer records as the function being entered, so short-
        -- circuiting it here silently drops a line from every #EVALTRACE (five
        -- goldens, measured). 'forwardExpr'\'s Var case knows not to
        -- auto-apply while this 'App1' is on top of the stack.
        continueExpr env (Var emptyAnno n)
  AppNamed ann n [] _ ->
    continueExpr env (App ann n [])
  AppNamed _ann _n _nes Nothing ->
    internalException $ RuntimeTypeError
      "named application where the order of arguments is not resolved"
  AppNamed _ann n _nes (Just order)
    | any (< 0) order ->
    -- A negative entry marks a named argument that supplies a SECTION BINDER
    -- rather than one of the callee's declared parameters (see 'AppNamed' in
    -- "L4.Syntax"). 'L4.Discharge.dischargeModule' rewrites every such site
    -- into a plain application; one reaching here means the module skipped
    -- that pass, and sorting the entry into argument position would silently
    -- pass the override to the WRONG parameter.
    internalException $ RuntimeTypeError $
      "named application supplying an implicit input reached the evaluator undischarged: "
      <> prettyLayout (TypeCheck.getName n)
      <> " ("
      <> Text.pack (show (length (filter (< 0) order)))
      <> " implicit argument(s)). This is a compiler bug:"
      <> " L4.Discharge.dischargeModule must run before evaluation."
  -- The checker reads every phrase as the calls it makes, and refuses one
  -- it cannot read.
  Phrase {} ->
    internalException $ RuntimeTypeError
      "a phrase the type checker did not read"
  AppNamed ann n nes (Just order) ->
    let
     -- move expressions into order, drop names
      es = (\ (MkNamedExpr _ _ e) -> e) . snd <$> sortOn fst (zip order nes)
    in
      continueExpr env (App ann n es)
  e@Update{} -> do
    -- A record update (RECORD-UPDATE-SPEC R3.1) is expanded into the
    -- construction it means when the machine reaches it, as a multi-way IF is.
    unique <- newUnique
    case Elaborate.construction "_updateBase" unique e of
      Just built -> continueExpr env built
      Nothing -> internalException $ RuntimeTypeError
        "a record update the type checker did not resolve reached the evaluator"
  IfThenElse _ann e1 e2 e3 -> do
    pushFrame (IfThenElse1 e2 e3 env)
    continueExpr env e1
  MultiWayIf _ann es e -> continueExpr env $ desugarMultiWayIf es e
    where
    desugarMultiWayIf :: [GuardedExpr Resolved] -> Expr Resolved -> Expr Resolved
    desugarMultiWayIf [] o = o
    desugarMultiWayIf (MkGuardedExpr _ann c f : es') o = IfThenElse emptyAnno c f $ desugarMultiWayIf es' o
  Consider ann e branches -> do
    rf <- allocate_ e env
    continueBranches (view annPmSynthetic ann) rf env branches
  Lit _ann lit -> do
    rval <- runLit lit
    continueBackward rval
  Percent _ann e -> do
    pushFrame (UnaryBuiltin0 UnaryPercent Nothing)
    continueExpr env e
  List _ann [] ->
    continueBackward ValNil
  List _ann (e : es) ->
    continueExpr env (Cons emptyAnno e (List emptyAnno es))
  Where _ann e ds -> do
    env' <- evalRecLocalDecls env ds
    let combinedEnv = Map.union env' env
    continueExpr combinedEnv e
  LetIn _ann ds e -> do
    env' <- evalRecLocalDecls env ds
    let combinedEnv = Map.union env' env
    continueExpr combinedEnv e
  -- the part runs beside the lines that end it ("L4.EvaluateLazy.Endings")
  e@(Ended _ _ part _) -> continueBackward (ValROp env ValRUntil (Left part) (Left e))
  e@(Regulative _ann MkDeonton {until = Just _}) -> forwardExpr env (endedPart e)
  Regulative _ann deonton@(MkDeonton _ subject action opens due _until _join followup lest) ->
    case subject of
      Party _ party ->
        continueBackward (ValObligation env (Left party) action (Left opens) (Left due) (fromMaybe fulfilExpr followup) (singlePartyLest action.modal lest))
      Every{} ->
        -- EVERY-EACH-QUANTIFIER-SPEC phase 2. A quantified obligation cannot
        -- become one obligation here, because it does not yet know its cast:
        -- the roll is read when the contract meets its event stream, which is
        -- when it is ARMED (R-Q6/R-T6, "the cast is evaluated once at
        -- arming"). So evaluation stops at a 'ValQuantified', which prints
        -- back as the source form and is expanded by the 'App1' frame.
        continueBackward (ValQuantified env deonton)
  Event _ann ev ->
    continueExpr env (desugarEvent ev)
  Fetch _ann e -> do
    pushFrame (UnaryBuiltin0 UnaryFetch Nothing)
    continueExpr env e
  Env _ann e -> do
    pushFrame (UnaryBuiltin0 UnaryEnv Nothing)
    continueExpr env e
  Post _ann e1 e2 e3 -> do
    pushFrame (Post1 e2 e3 env)
    continueExpr env e1
  Record ann mParty cell val isOfficial mHence -> do
    -- STATE-AS-LEDGER M1 (+ the ADVISE recipient): evaluate the cell to a String path, then
    -- the value to WHNF, append an Assign event to the ledger. M5: if a HENCE
    -- continuation is present, forward [time, events] to it (event-free deontic
    -- step); otherwise return the written value (M1 expression use). The 'env' is
    -- carried so the HENCE can be forwarded in the RECORD's lexical environment.
    --
    -- ADVISE: if a recipient qualifier is present (@RECORD q's <cell> IS v@),
    -- evaluate the RECIPIENT first (push 'Record0', mirroring 'ReadCell2'); on its
    -- WHNF we key it via 'keyParty' and route the write to that recipient's
    -- own ledger. A bare @RECORD@ (no qualifier) carries 'Nothing' and routes to
    -- the acting party's own ledger exactly as before.
    case mParty of
      Just partyExpr -> do
        pushFrame (Record0 cell val env isOfficial mHence (rangeOf ann))
        continueExpr env partyExpr
      Nothing -> do
        pushFrame (Record1 val env isOfficial mHence Nothing (rangeOf ann))
        continueExpr env cell
  ReadCell ann mParty isOfficial mode cell -> do
    -- STATE-AS-LEDGER M1.5 / M4.5: evaluate the cell to a String path first,
    -- carrying the optional party qualifier (still unevaluated), the isOfficial
    -- flag, the 'RecallMode' (approach B), and the env. The 'ReadCell1' frame then
    -- routes to the right ledger (own / cross-party / official) and reads it,
    -- yielding MAYBE (RecallLast) or a LIST (RecallAll).
    pushFrame (ReadCell1 mParty isOfficial mode env (rangeOf ann))
    continueExpr env cell
  -- NORM-LOG-SPEC N4b: evaluate the instant first (the @AS OF@ expression, or
  -- @THE TIME OF THE ACTION@, the stamp of the event a guard is matched against: the
  -- checker admits a read with neither only inside a guard), then the bearer.
  ReadNorm ann word _ mParty modal con _ branch asOf -> do
    pushFrame (ReadNorm1 word mParty modal con branch env (rangeOf ann))
    continueExpr env (fromMaybe (Lifecycle emptyAnno LifecycleInstant) asOf)
  Concat _ann [] ->
    continueBackward (ValString "")
  Concat _ann (e : es) -> do
    pushFrame (ConcatFrame [] es env)
    continueExpr env e
  AsString _ann e -> do
    pushFrame AsStringFrame
    continueExpr env e
  Breach ann mParty mReason -> do
    -- Explicit breach terminal clause - produces a breach value. The BY
    -- expression is a party or a LIST of parties (R-T3, spec §6.1): the
    -- checker admits both and leaves no mark, so the machine forces it and
    -- decides by shape ('BreachBy'). The one collision — a party type that
    -- is itself a LIST — the checker settles by handing the party over
    -- wrapped as a one-element list ('checkBreachParty'). A breach with no
    -- BY is ONE declared failure naming nobody.
    mReasonRef <- traverse (\r -> allocate_ r env) mReason
    case mParty of
      -- P2b: a declared breach is logged where it is constructed — here for
      -- a BREACH with no BY, and at the 'BreachBy' frame's end otherwise
      -- ('declareBreach'). No norm (a terminal is not an obligation), no
      -- clock (the expression arm has none in hand), and the blame is
      -- peeked, never forced.
      Nothing -> declareBreach (rangeOf ann) (ExplicitBreach (singleBlame (DeclaredBreach Nothing mReasonRef Nothing)))
      Just p  -> do
        partyRef <- allocate_ p env
        pushFrame $ ContractFrame $ BreachBy BreachByFrame
          { partyRef, acc = [], mReason = mReasonRef, clause = prettySrcRangeM (rangeOf ann), site = rangeOf ann }
        continueRef partyRef
  -- REFUSE only ever reaches 'forwardExpr' when the machine actually REDUCES
  -- it, so a refusal inside an unforced thunk is never entered. That is what
  -- makes @FALSE AND <refusing>@ answer FALSE while @<refusing> AND FALSE@
  -- refuses: 'And' desugars to an 'IfThenElse' whose scrutinee is forced first.
  Refuse _ann (Lit _ (StringLit _ txt)) ->
    raiseException (RefusalException (MkRefusal txt))
  Refuse _ann _msg ->
    -- Unreachable: the parser accepts only a literal message and the type
    -- checker requires that literal to be a STRING.
    internalException (RuntimeTypeError "the message of a REFUSE is not a string literal")
  Inert _ann _txt ctx ->
    -- Inert elements are grammatical scaffolding with context-aware evaluation
    -- In AND context: True (identity), in OR context: False (identity)
    case ctx of
      InertCtxAnd  -> continueBackward (ValBool True)
      InertCtxOr   -> continueBackward (ValBool False)
      InertCtxNone -> continueBackward (ValBool True)  -- Default to True for compatibility
  -- THE JOIN / THE DEADLINE / THE ARMING as a value (§2.6 card B1): the
  -- binding the nearest hand-off made in this environment ('bindLifecycle'),
  -- or this obligation's own arming ('withOwnArming'). Absent, the noun
  -- names a position that does not exist where it ran — which the checker
  -- refuses where it can see it ('L4.TypeCheck.checkLifecycle') — and the
  -- run refuses it by name rather than as a scope error.
  Lifecycle _ann p ->
    case Map.lookup (lifecyclePointUnique p) env of
      Just r  -> continueRef r
      Nothing -> userException (UserError (lifecycleValueRefusal p))

backward :: WHNF -> Machine Config
backward val = withPoppedFrameKeepingUpdate $ \ popped -> case asApp1 <$> popped of
  Nothing -> continueDone val
  Just (BinOp1 binOp e2 env) -> do
    pushFrame (BinOp2 binOp val)
    continueExpr env e2
  Just (BinOp2 binOp val1) -> do
    runBinOp binOp val1 val
  Just (Post1 e2 e3 env) -> do
    pushFrame (Post2 val e3 env)
    continueExpr env e2
  Just (Post2 val1 e3 env) -> do
    pushFrame (Post3 val1 val)
    continueExpr env e3
  Just (Post3 val1 val2) -> do
    runPost val1 val2 val
  Just (Record0 cell valExpr env isOfficial mHence site) -> do
    -- ADVISE: the recipient party qualifier has evaluated to 'val' (a WHNF);
    -- key it the SAME way a cross-party RECALL read does ('keyParty'), so the
    -- write-key matches the recipient's read-key by construction. Carry that key
    -- through to 'Record1'/'Record2'/'runRecord', then proceed to evaluate the
    -- cell exactly as a bare RECORD does.
    keyParty val (KeyRecipient cell valExpr env isOfficial mHence site)
  Just (Record1 valExpr env isOfficial mHence mRecipientKey site) -> do
    -- the cell has evaluated to 'val'; now evaluate the value expression. Carry
    -- the env, the M5 HENCE, and the ADVISE recipient key so 'runRecord' can
    -- route the write and forward to the continuation.
    pushFrame (Record2 val isOfficial env mHence mRecipientKey site)
    continueExpr env valExpr
  Just (Record2 cellVal isOfficial env mHence mRecipientKey site) -> do
    -- both the cell ('cellVal') and the value ('val') are evaluated: append the
    -- Assign event to the ledger (D2 / Rung 3). Then M5: with a HENCE, become the
    -- continuation (forward [time, events] to it); without, return the value (M1).
    whole <- wholeRecord (recordName isOfficial mRecipientKey cellVal site) val
    getCurrentParty >>= \ case
      Just party | not isOfficial, isNothing mRecipientKey -> keyParty party (KeyOwnWrite cellVal whole env mHence site)
      _ -> runRecord cellVal whole isOfficial env mHence mRecipientKey site
  Just (WholeParty party todo left next) -> wholeParty party (toList val <> todo) left next
  Just (ReadCell1 mParty isOfficial mode env site) -> do
    -- the cell has evaluated to 'val' (a String path). Route to the right
    -- ledger and finish (M1.5 / M4.5), carrying the 'RecallMode' (approach B):
    --   * isOfficial   -> read the shared OFFICIAL record.
    --   * Just party    -> evaluate the party qualifier (push ReadCell2 holding
    --                      the cell AND the mode), then key it and read that
    --                      party's ledger.
    --   * Nothing       -> read the CURRENT acting party's own ledger (M1.5).
    if isOfficial
      then do
        ledger <- officialLedgerEval
        finishRead mode val OfficialKey site ledger
      else case mParty of
        Just partyExpr -> do
          pushFrame (ReadCell2 val mode site)
          continueExpr env partyExpr
        Nothing -> getCurrentParty >>= \ case
          Just party -> keyParty party (KeyOwnRead val mode site)
          Nothing -> do
            ledger <- currentLedgerEval
            finishRead mode val (OwnKey anonymousParty) site ledger
  Just (ReadCell2 cellVal mode site) -> do
    -- the party qualifier has evaluated to 'val' (a WHNF): key it the SAME way
    -- a RECORD write does ('keyParty'), so a cross-party read matches a
    -- write, then read that party's own ledger and finish (M4.5), in 'mode'.
    keyParty val (KeyRead cellVal mode site)
  Just (ReadNorm1 word mParty modal con branch env site) -> case val of
    ValNumber d -> case mParty of
      Nothing -> readNormForcing word d AnyBearer modal con branch site
      Just p  -> do
        pushFrame (ReadNorm2 word d modal con branch site)
        continueExpr env p
    _ -> userException (UserError "the instant of a norm-log read did not evaluate to a number")
  Just (ReadNorm2 word d modal con branch site) ->
    keyParty val (KeyNormRead word d modal con branch site)
  Just (ReadNorm3 word d who modal con branch site) ->
    readNormClocks word d who modal con branch site
  Just (EndNormRun before) -> do
    endNormRun before
    continueBackward val
  Just (EndAsOf back) -> do
    -- what was read then is not read now, and the value is what it is from now on
    mine <- swapCtxReads noReads
    noteCtxRead noReads {crLedgerWrite = mine.crLedgerWrite, crWrites = mine.crWrites}
    was <- readEvalRef (.moment)
    comeBack back
    continueBackward =<< maybe (pure val) (`broughtBack` val) was
  Just (RestoreSibling path clock hosts) -> do
    restoreSibling path clock hosts
    continueBackward val
  Just (RestoreBehind n) -> do
    restoreBehind n
    continueBackward val
  Just (Lockstep ls) -> lockstepReturn ls val
  Just (RestoreCurrentParty mOriginal scoped) -> do
    -- the HENCE/LEST followup (and its App1 continuation) has fully evaluated:
    -- restore the enclosing acting party and pass the value on unchanged (M4).
    -- A state-layer LEST hand-off also leaves the log's re-look scope here.
    putCurrentParty mOriginal
    when scoped leaveRelookScope
    continueBackward val
  Just (BinBuiltin1 binOp r) -> do
    pushFrame (BinBuiltin2 binOp val)
    continueRef r
  Just (BinBuiltin2 binOp val1) ->
    runBinOp binOp val1 val
  Just f@(App1 rs mTy) -> do
    beginNormRun val rs
    case val of
      ValClosure givens e env' -> do
        noteApplication givens e
        env'' <- matchGivens env' givens f rs
        continueExpr (Map.union env'' env') e
      ValUnappliedConstructor r ->
        continueBackward (ValConstructor r rs)
      -- the count of a last day: the day is worked out as the count begins
      ValObligation env party act _ (Left (Just (MkDeadline _ len on))) _ (Just lest)
        | Just (kind, _) <- countKind lest, [time, events] <- rs
        , Just (day, isLength) <- case on of { Just (AnchorAt _ e) -> Just (e, False); Nothing -> Just (len, True); _ -> Nothing } -> do
            pushFrame (ContractFrame (CountFrom MkCountFrom {env, party, act, kind, lest, day, isLength, len = Nothing, time, events, from = Nothing}))
            if isLength then continueExpr env day else continueRef time
      ValObligation env0 _ _ _ _ _ _ -> do
        (time, events) <- case rs of
          [t, r] -> pure (t, r)
          rs' -> internalException $ RuntimeTypeError $
            "expected a time stamp, and a list of events but found: " <> foldMap prettyLayout rs'
        case Map.lookup lifecycleClockUnique env0 of
          -- An obligation an earlier run left waiting goes on from where that
          -- run's clock stood, and not from the start it is given: its
          -- deadline is a date, and does not move because the next call
          -- started later (ruled by Meng 2026-12-24, legalese/l4-ide#1273).
          -- Both are forced, to refuse a start before that clock.
          Just kept -> do
            pushFrame (ContractFrame (ResumeDuty ResumeDutyFrame {duty = val, start = time, events, kept, startSeen = Nothing}))
            continueRef time
          -- as the next step of another contract it begins now ('rearmed'), and
          -- what THE DEADLINE and the like name in it moves by as much
          Nothing | Just kept <- Map.lookup lifecyclePausedUnique env0 -> do
            pushFrame (ContractFrame (ResumeDuty ResumeDutyFrame {duty = val, start = time, events, kept, startSeen = Nothing}))
            continueRef time
          Nothing -> armObligation time time events val
      ValQuantified env deonton | Just kept <- Map.lookup lifecyclePausedUnique env, [start, events] <- rs -> do
        noteHandoff (rangeOf deonton)
        pushFrame (ContractFrame (ResumeDuty ResumeDutyFrame {duty = val, start, events, kept, startSeen = Nothing}))
        continueRef start
      ValQuantified env deonton -> do
        -- EVERY meets its event stream: this is the arming point, so the roll
        -- call runs here (spec §2.2.7.5 point 5, R-Q6).
        noteHandoff (rangeOf deonton)
        (time, events) <- case rs of
          [t, r] -> pure (t, r)
          rs' -> internalException $ RuntimeTypeError $
            "expected a time stamp, and a list of events but found: " <> foldMap prettyLayout rs'
        startRollCall env deonton time events
      ValROp env op rexpr1 rexpr2 -> do
        noteHandoff (operandsSite rexpr1 rexpr2)
        startCompound env op rexpr1 rexpr2 rs mTy
      -- a group that was waiting for its members when an earlier call ended
      -- goes on as the group (legalese/l4-ide#1266)
      ValGroup _ grp -> do
        noteHandoff (rangeOf grp.rule)
        (start, events) <- case rs of
          [t, r] -> pure (t, r)
          rs' -> internalException $ RuntimeTypeError $
            "expected a time stamp, and a list of events but found: " <> foldMap prettyLayout rs'
        pushFrame (ContractFrame (ResumeGroup ResumeGroupFrame {grp, start, events}))
        continueRef start
      -- what an earlier call left running beside its answer goes on. The
      -- time is forced first: where it stands past the breach's instant, the
      -- earlier call has seen a later event, and this one, which may be
      -- given none, must not mark the breach provisional again
      -- ('provisionalAt')
      ValHeld answer compound -> case rs of
        [t, _] -> do
          pushFrame (ContractFrame (ResumeHeld ResumeHeldFrame {answer, compound, args = rs, startAt = Nothing}))
          continueRef t
        _ -> do
          pushFrame (App1 rs mTy)
          continueBackward compound
      ValConnective conn ->
        case (conn, rs) of
          (ConnNot, [r]) -> do
            pushFrame (ConnectiveLeft ConnNot Nothing)
            autoApplyDischargedImport r
          (_, [r1, r2]) | conn /= ConnNot -> do
            pushFrame (ConnectiveLeft conn (Just (ConnRightRef r2)))
            autoApplyDischargedImport r1
          _ -> internalException $ RuntimeTypeError $
            connectiveName conn <> " applied to " <> Text.textShow (length rs) <> " arguments"
      ValUnaryBuiltinFun fn -> do
        r <- expect1 rs
        pushFrame (UnaryBuiltin0 fn mTy)
        continueRef r
      ValBinaryBuiltinFun fn -> do
        (x, y) <- expect2 rs
        case fn of
          -- 'BinOpCons' doesn't need to evaluate anything!
          BinOpCons -> do
            continueBackward $ ValCons x y
          _ -> do
            pushFrame (BinBuiltin1 fn y)
            continueRef x
      ValTernaryBuiltinFun fn -> do
        (x, y, z) <- expect3 rs
        -- Push frame for when we have all 3 args, then evaluate args right-to-left
        pushFrame (TernaryBuiltin1 fn y z)
        continueRef x
      ValPartialTernary fn arg1 -> do
        -- Already has 1 arg (as ref), need 2 more
        (y, z) <- expect2 rs
        -- We need to evaluate arg1, then y, then z
        pushFrame (TernaryBuiltin1 fn y z)
        continueRef arg1
      ValPartialTernary2 fn arg1 arg2 -> do
        -- Already has 2 args (as refs), need 1 more
        z <- expect1 rs
        -- We need to evaluate arg1, then arg2, then z
        pushFrame (TernaryBuiltin1 fn arg2 z)
        continueRef arg1
      ValFulfilled -> noteHandoff Nothing >> continueBackward ValFulfilled
      -- SEESAW (spec §6.1.2): a declared breach takes its effective instant
      -- from the clock of the hand-off that reached it — the deadline (no
      -- earlier than the failed obligation's arming) under a LEST, the
      -- violating stamp under a SHANT's LEST, the act's stamp or a kept
      -- SHANT's window end under a HENCE, the start of a run at the top.
      -- Here, where every contract value meets its @[time, events]@, is the
      -- one place every route to a BREACH passes. The clock is forced, and
      -- the stamp goes on a FRESH value: a @BREACH@ shared by two
      -- continuations is one cached thunk, reached at two clocks.
      ValBreached r
        | hasUntimed (breachBlame r), [t, evs] <- rs -> do
            noteHandoff Nothing
            pushFrame (ContractFrame (StampBreach StampBreachFrame {reason = r, eventsRef = evs}))
            continueRef t
        | otherwise -> do
            noteHandoff Nothing
            -- card S2: a provisional breach applied to a further stream is
            -- settled once that stream holds an evaluated later event; one
            -- nobody evaluated leaves the mark as it was
            r' <- case rs of
              [t, evs] | isProvisional r -> provisionalAt (Just (MkSpan [t] evs)) True r
              _                          -> pure r
            continueBackward (ValBreached r')
      -- An assumed function applied is a term (§4.2), keyed by the function
      -- and its arguments' values, read without forcing anything; an
      -- argument that cannot be read so leaves the call Stuck on the
      -- function, as it always was (§8 step 3).
      ValAssumed g gty -> do
        margs <- traverse refTerm rs
        case sequence margs of
          Just args -> do
            let t = TCall (TInput g gty) args
            noteTerm t
            continueBackward (ValTerm t)
          Nothing -> stuckOnAssumed g gty
      ValTerm t -> stuckOn (termNamesNE t)
      res -> internalException (RuntimeTypeError $ "expected a function but found: " <> prettyLayout res)
  -- Evaluate thunk under overridden system time (serial number)
  Just (EvalAsOfSystemTime1 thunkRef _env) -> do
    day <- expectDateValue val
    -- frame plumbing (save/override), not a context observation (see T6)
    originalCtx <- getTemporalContext
    let newCtx = applyEvalClauses [AsOfSystemTime (Time.UTCTime day 0)] originalCtx
    putTemporalContext newCtx
    pushFrame (EvalAsOfSystemTime2 originalCtx)
    continueRef thunkRef
  Just (EvalUnderValidTime1 thunkRef _env) -> do
    day <- expectDateValue val
    -- frame plumbing (save/override), not a context observation (see T6)
    originalCtx <- getTemporalContext
    let newCtx = applyEvalClauses [UnderValidTime day] originalCtx
    putTemporalContext newCtx
    pushFrame (EvalUnderValidTime2 originalCtx)
    continueRef thunkRef
  Just (EvalUnderRulesEffectiveAt1 thunkRef _env) -> do
    day <- expectDateValue val
    -- frame plumbing (save/override), not a context observation (see T6)
    originalCtx <- getTemporalContext
    let newCtx = applyEvalClauses [UnderRulesEffectiveAt day] originalCtx
    putTemporalContext newCtx
    pushFrame (EvalUnderRulesEffectiveAt2 originalCtx)
    continueRef thunkRef
  Just (EvalUnderRulesEncodedAt1 thunkRef _env) -> do
    day <- expectDateValue val
    -- frame plumbing (save/override), not a context observation (see T6)
    originalCtx <- getTemporalContext
    let newCtx = applyEvalClauses [UnderRulesEncodedAt (Time.UTCTime day 0)] originalCtx
    putTemporalContext newCtx
    pushFrame (EvalUnderRulesEncodedAt2 originalCtx)
    continueRef thunkRef
  Just (IfThenElse1 e2 e3 env) ->
    case val of
      ValBool True -> continueExpr env e2
      ValBool False -> continueExpr env e3

      -- An unknown condition, a bare input or a term, is Stuck on what it
      -- waits on until build step 5 builds joins (§4.3, §8 step 3).
      _ | Just ns <- unknownNames val -> stuckOn ns

      _ -> typeMismatch [val] "the condition of an IF" $
        "expected a BOOLEAN but found: " <> prettyLayout val <> " when evaluating IF-THEN-ELSE"
  Just (ConnectiveLeft conn right) ->
    connectiveLeft conn right val
  Just (ConnectiveRight conn p) ->
    connectiveRight conn p val
  Just (ConsiderWhen1 _generated _scrutinee e _branches env) -> do
    case val of
      ValEnvironment env' ->
        continueExpr (Map.union env' env) e
      _ ->
        internalException $ RuntimeTypeError $
          "expected an environment but found: " <> prettyLayout val <> " when evaluating WHEN"
  Just PatNil0 -> do
    case val of
      ValNil ->
        continueBackward (ValEnvironment Map.empty)
      _ | Just ns <- unknownNames val ->
        patternMetUnknown ns
      _ ->
        patternMatchFailure
  Just (PatCons0 p1 env p2) -> do
    case val of
      ValCons rf1 rf2 -> do
        pushFrame (PatCons1 rf2 env p2)
        continuePattern rf1 env p1
      _ | Just ns <- unknownNames val ->
        patternMetUnknown ns
      _ ->
        patternMatchFailure
  Just (PatCons1 rf2 env p2) -> do
    case val of
      ValEnvironment env1 -> do
        pushFrame (PatCons2 env1)
        continuePattern rf2 env p2
      _ ->
        internalException $ RuntimeTypeError $
          "expected an environment but found: " <> prettyLayout val <> " when matching FOLLOWED BY"
  Just (PatCons2 env1) ->
    case val of
      ValEnvironment env2 ->
        continueBackward (ValEnvironment (Map.union env2 env1))
      _ -> internalException $ RuntimeTypeError $
        "expected an environment but found: " <> prettyLayout val <> " when matching FOLLOWED BY"
  Just (PatApp0 n env ps) ->
    case val of
      ValConstructor n' rfs
        | sameResolved n n' ->
          if length rfs == length ps
            then
              let
                pairs = zip rfs ps
              in
                case pairs of
                  []             -> continueBackward (ValEnvironment Map.empty)
                  ((r, p) : rps) -> do
                    pushFrame (PatApp1 env [] rps)
                    continuePattern r env p
            else internalException $ RuntimeTypeError
              "pattern for constructor has the wrong number of arguments"
      _ | Just t <- unknownTerm val -> do
        -- A record's generated selector applied to an unknown record gives
        -- the field-path term, @d's age@ (§4.2, U5b); any other match on an
        -- unknown is what 'patternMetUnknown' says.
        projection <- selectorProjection n ps
        case projection of
          Just (field, fieldTy) -> do
            -- the selector's own CONSIDER, whose answer this is
            _ <- withPoppedFrame pure
            let path = TField t field fieldTy
            noteTerm path
            continueBackward (ValTerm path)
          Nothing -> patternMetUnknown (termNamesNE t)
      _ ->
        patternMatchFailure
  Just (PatApp1 ambient envs rps) ->
    case val of
      ValEnvironment env ->
        case rps of
          []              -> continueBackward (ValEnvironment (Map.unions (env : envs)))
          ((r, p) : rps') -> do
            pushFrame (PatApp1 ambient (env : envs) rps')
            -- 'ambient', NOT 'env': see the note on the 'PatApp1' frame.
            continuePattern r ambient p
      _ -> internalException $ RuntimeTypeError $
        "expected an environment but found: " <> prettyLayout val <> " when matching constructor"
  Just (PatLit0 env lit) -> do
    -- The pattern's expression is evaluated whatever the scrutinee is, as
    -- the match would: it can raise or refuse, and that must not turn into
    -- a failed branch because a LATER position clashes. 'PatLit1' consults
    -- the refinement, once both sides are in hand.
    pushFrame (PatLit1 val)
    continueExpr env lit
  Just (PatLit1 lit) -> do
    -- For a literal pattern 'lit' is the literal and 'val' the scrutinee;
    -- for an expression pattern 'lit' is the scrutinee and 'val' the
    -- expression's value. Either can be an unknown. The comparison names it
    -- ('runBinOpEquals' does on either side, U6), unless a sub-pattern still
    -- to be matched already clashes ('metUnknown').
    let compareLit = pushFrame PatLit2 >> runBinOpEquals lit val
        unknown = isJust . unknownTerm
    if unknown lit || unknown val
      then metUnknown >>= \ case
        BranchClashes  -> patternMatchFailure
        BranchMayMatch -> compareLit
      else compareLit
  Just PatLit2 ->
    case val of
      -- NOTE: in future, we may give the pattern that was matched a name, potentially
      ValBool True -> continueBackward $ ValEnvironment emptyEnvironment
      ValBool False -> patternMatchFailure
      -- the comparison is a term: a CONSIDER on a term, Stuck until build
      -- step 5 (§8 step 3)
      _ | Just ns <- unknownNames val -> stuckOn ns
      _ -> internalException $ RuntimeTypeError $
        "expected a boolean but found: " <> prettyLayout val <> " while matching literal pattern"
  Just (EqConstructor1 acc rf rfs) -> do
    pushFrame (EqConstructor2 acc val rfs)
    continueRef rf
  Just (EqConstructor2 acc val1 rfs) -> do
    pushFrame (EqConstructor3 acc rfs)
    runBinOpEquals val1 val
  Just (EqConstructor3 acc rfs) ->
    -- The component equalities combine left to right by the AND table
    -- (§8 step 3): a FALSE decides, a TRUE leaves what came before, and a
    -- term is conjoined to it.
    case val of
      ValBool False -> continueBackward $ valBool False
      ValBool True  -> nextComponent acc
      _ | Just t <- unknownTerm val -> do
          noteTerm t
          nextComponent (Just (maybe t (\ p -> TConn ConnAnd p t) acc))
      _ -> internalException $ RuntimeTypeError $
        "expected a BOOLEAN but found: " <> prettyLayout val <> " when testing equality"
    where
      nextComponent acc' = case rfs of
        [] -> continueBackward (maybe (valBool True) termValue acc')
        ((r1, r2) : rfs') -> do
          pushFrame (EqConstructor1 acc' r2 rfs')
          continueRef r1
  Just (UnaryBuiltin0 fn mTy) -> do
    runBuiltin val fn mTy
  -- Ternary builtin handling: got 1st arg value, need to eval 2nd
  Just (TernaryBuiltin1 fn refArg2 refArg3) -> do
    pushFrame (TernaryBuiltin2 fn val refArg3)
    continueRef refArg2
  -- Ternary builtin handling: got 2nd arg value, need to eval 3rd
  Just (TernaryBuiltin2 fn val1 refArg3) -> do
    pushFrame (TernaryBuiltin3 fn val1 val)
    continueRef refArg3
  -- Ternary builtin handling: got all 3 args
  Just (TernaryBuiltin3 fn val1 val2) -> do
    runTernaryBuiltin fn val1 val2 val
  -- Temporal context scoping: the pinned expression is forced to normal form
  -- BEFORE the original context is restored ('startDeepPin', #934), then the
  -- 'DeepPinRestore' frame underneath puts the original context back.
  -- These (and the iterator frames below) are frame plumbing — context
  -- writers, not context observations (see T6).
  Just (EvalAsOfSystemTime2 originalCtx) -> startDeepPin originalCtx val
  Just (EvalUnderValidTime2 originalCtx) -> startDeepPin originalCtx val
  Just (EvalUnderRulesEffectiveAt2 originalCtx) -> startDeepPin originalCtx val
  Just (EvalUnderRulesEncodedAt2 originalCtx) -> startDeepPin originalCtx val
  Just (DeepPinRestore originalCtx) -> do
    putTemporalContext originalCtx
    continueBackward val
  Just (DeepPinStep d seen pending result) -> do
    kids <- pinKids d val
    driveDeepPin kids seen pending result
  Just (EverBetweenFrame originalCtx predicate endDay currentDay step) -> do
    putTemporalContext originalCtx
    case boolView val of
      Just True -> continueBackward (valBool True)
      Just False ->
        if currentDay == endDay
          then continueBackward (valBool False)
          else do
            let nextDay = Time.addDays (fromIntegral step) currentDay
            let ctxForDay = applyEvalClauses [UnderValidTime nextDay, UnderRulesEffectiveAt nextDay] originalCtx
            putTemporalContext ctxForDay
            pushFrame (EverBetweenFrame originalCtx predicate endDay nextDay step)
            applyDatePredicate predicate nextDay
      Nothing ->
        iteratorNotBoolean "EVER BETWEEN" val
  Just (AlwaysBetweenFrame originalCtx predicate endDay currentDay step) -> do
    putTemporalContext originalCtx
    case boolView val of
      Just False -> continueBackward (valBool False)
      Just True ->
        if currentDay == endDay
          then continueBackward (valBool True)
          else do
            let nextDay = Time.addDays (fromIntegral step) currentDay
            let ctxForDay = applyEvalClauses [UnderValidTime nextDay, UnderRulesEffectiveAt nextDay] originalCtx
            putTemporalContext ctxForDay
            pushFrame (AlwaysBetweenFrame originalCtx predicate endDay nextDay step)
            applyDatePredicate predicate nextDay
      Nothing ->
        iteratorNotBoolean "ALWAYS BETWEEN" val
  Just (WhenLastFrame originalCtx predicate currentDay) -> do
    putTemporalContext originalCtx
    case boolView val of
      Just True -> do
        dateRef <- allocateValue (ValDate currentDay)
        continueBackward $ ValConstructor TypeCheck.justRef [dateRef]
      Just False -> do
        if dayNumberFromDay currentDay <= 0
          then continueBackward $ ValConstructor TypeCheck.nothingRef []
          else do
            let nextDay = Time.addDays (-1) currentDay
            let ctxForDay = applyEvalClauses [UnderValidTime nextDay, UnderRulesEffectiveAt nextDay] originalCtx
            putTemporalContext ctxForDay
            pushFrame (WhenLastFrame originalCtx predicate nextDay)
            applyDatePredicate predicate nextDay
      Nothing ->
        iteratorNotBoolean "WHEN LAST" val
  Just (WhenNextFrame originalCtx predicate currentDay limitDay) -> do
    putTemporalContext originalCtx
    case boolView val of
      Just True -> do
        dateRef <- allocateValue (ValDate currentDay)
        continueBackward $ ValConstructor TypeCheck.justRef [dateRef]
      Just False -> do
        if currentDay >= limitDay
          then continueBackward $ ValConstructor TypeCheck.nothingRef []
          else do
            let nextDay = Time.addDays 1 currentDay
            let ctxForDay = applyEvalClauses [UnderValidTime nextDay, UnderRulesEffectiveAt nextDay] originalCtx
            putTemporalContext ctxForDay
            pushFrame (WhenNextFrame originalCtx predicate nextDay limitDay)
            applyDatePredicate predicate nextDay
      Nothing ->
        iteratorNotBoolean "WHEN NEXT" val
  -- VALUE AT is the one interval builtin whose result is not forced to a
  -- BOOLEAN/DATE by its own frame, so it needs the same deep pin as the four
  -- EVAL clause builtins (#934). EVER/ALWAYS BETWEEN and WHEN LAST/NEXT demand
  -- a scalar from their predicate, for which WHNF is already normal form.
  Just (ValueAtFrame originalCtx) -> startDeepPin originalCtx val
  Just (ConcatFrame acc [] _env) -> do
    -- All arguments evaluated, concatenate them
    runConcat (reverse (val : acc))
  Just (ConcatFrame acc (e : es) env) -> do
    -- Evaluate next argument
    pushFrame (ConcatFrame (val : acc) es env)
    continueExpr env e
  Just AsStringFrame -> do
    -- Convert the value to string
    runAsString val
  Just (ToStringDate1 monthRef yearRef) -> do
    dayNum <- expectNumber val
    pushFrame (ToStringDate2 dayNum yearRef)
    continueRef monthRef
  Just (ToStringDate2 dayNum yearRef) -> do
    monthNum <- expectNumber val
    pushFrame (ToStringDate3 dayNum monthNum)
    continueRef yearRef
  Just (ToStringDate3 dayNum monthNum) -> do
    yearNum <- expectNumber val
    runDateToString dayNum monthNum yearNum
  Just (JsonEncodeListFrame acc tailRef expectingTail) -> do
    -- Handle the value we got back
    if expectingTail
      then
        -- We just evaluated the tail, so val is either ValNil or ValCons
        case val of
          ValNil -> do
            -- We're done! Combine all accumulated JSON strings into an array
            let jsonArray = "[" <> Text.intercalate "," (reverse acc) <> "]"
            continueBackward $ ValString jsonArray
          ValCons headRef nextTailRef -> do
            -- More elements to process. Evaluate the head element first
            pushFrame (JsonEncodeListFrame acc nextTailRef False)
            continueRef headRef
          -- a list whose rest is unknown
          v | Just ns <- unknownNames v ->
            stuckOn ns
          _ ->
            -- Should not happen - tail should be ValNil or ValCons
            internalException $ RuntimeTypeError "Expected list (ValNil or ValCons) for tail"
      else
        -- We just evaluated an element, so encode it and continue with the tail
        case val of
          ValNil -> do
            -- Element is an empty list
            pushFrame (JsonEncodeListFrame ("[]" : acc) tailRef True)
            continueRef tailRef
          ValCons elemHeadRef elemTailRef -> do
            -- Element is a non-empty list, need to recursively encode it
            -- Push a frame to wait for the nested encoding, then start encoding the nested list
            pushFrame (JsonEncodeNestedFrame acc tailRef)  -- Will continue with tail after nested encoding
            pushFrame (JsonEncodeListFrame [] elemTailRef False)  -- Encode the nested list
            continueRef elemHeadRef
          _ -> do
            -- Element needs encoding (could be constructor, primitive, etc.)
            -- allocateRecursive it and use frame-based encoding to handle all cases properly
            elemRef <- allocateValue val
            pushFrame (JsonEncodeNestedFrame acc tailRef)  -- Will add result to acc and continue with tail
            pushFrame (UnaryBuiltin0 UnaryJsonEncode Nothing)  -- Encode using proper frame-based logic
            continueRef elemRef
  Just (JsonEncodeNestedFrame acc tailRef) -> do
    -- We just finished encoding an element (nested list, constructor, or primitive), val should be a ValString with the JSON
    case val of
      ValString encodedJson -> do
        -- Add the encoded JSON to accumulator and continue with the tail
        pushFrame (JsonEncodeListFrame (encodedJson : acc) tailRef True)
        continueRef tailRef
      _ ->
        -- Should not happen - encoding should return ValString
        internalException $ RuntimeTypeError "Expected ValString from element encoding"
  Just JsonEncodeArrayOfOneFrame ->
    case val of
      ValString encodedJson -> continueBackward $ ValString ("[" <> encodedJson <> "]")
      _ ->
        -- Should not happen - the value's encoding should return ValString
        internalException $ RuntimeTypeError "Expected ValString from the encoding of an EITHER's value"
  Just (JsonEncodeConstructorFrame acc currentFieldName remaining) -> do
    -- We just finished encoding a field value, val should be a ValString with the JSON
    case val of
      ValString encodedJson -> do
        -- Pair the current field name with the encoded value
        let newPair = (currentFieldName, encodedJson)
            newAcc = newPair : acc
        -- Check if there are more fields to encode
        case remaining of
          [] -> do
            -- All fields encoded! Build the final JSON object
            -- Note: acc is in reverse order, so reverse it
            let allPairs = reverse newAcc
                jsonFields = map (\(fname, fval) -> "\"" <> escapeJson fname <> "\":" <> fval) allPairs
                jsonObject = "{" <> Text.intercalate "," jsonFields <> "}"
            continueBackward $ ValString jsonObject
          ((nextFieldName, nextFieldRef):rest) -> do
            -- More fields to encode
            pushFrame (JsonEncodeConstructorFrame newAcc nextFieldName rest)
            pushFrame (UnaryBuiltin0 UnaryJsonEncode Nothing)
            continueRef nextFieldRef
      _ ->
        -- Should not happen - field encoding should return ValString
        internalException $ RuntimeTypeError "Expected ValString from field encoding"
  Just (UpdateThunk rf saved displaced) -> do
    -- Close this force's read span. LIFO frame discipline guarantees any
    -- scope/iterator frames pushed during the force were popped (restoring
    -- the temporal context) before this frame, so 'mine' reflects exactly
    -- this force's observations. Reads propagate to the enclosing span so a
    -- consuming thunk inherits the dependency.
    mine <- swapCtxReads noReads
    noteCtxRead (saved <> mine)
    -- N18: a force that saw no tracked write forgets what a displaced
    -- cache of this thunk was registered with
    if IntSet.null mine.crWrites
      then when (isJust displaced) $ forgetWritten rf
      else registerWritten rf mine.crWrites
    if mine.crLedgerWrite
      -- STATE-AS-LEDGER write poison (see 'noteLedgerWrite'): this force
      -- APPENDED to the ledger, so re-forcing is NOT a deterministic replay
      -- — it would fire the RECORD again (double-write). Cache as a plain
      -- 'WHNF' (snapshot at first force): the write fires exactly once and
      -- every later use shares the first-force value.
      --
      -- Except where the value is a duty (a step of a contract, such as
      -- @helper MEANS COMMIT `signed` IS 1 acct@): a name that stands for a
      -- step records every time it is reached, as the same step written in
      -- place does (Meng's ruling of 2026-12-25 on legalese/l4-ide#1321,
      -- "Record every time"). Each use of the name works it out again, so the
      -- thunk goes back to what it was, and what a number's working-out
      -- records stays once ('ok/ledger/record-thunk-once.l4').
      then if isDutyValue val
        then restoreThunkOnUnwind rf Nothing
        else registerReads rf mine >> updateThunkToWHNF rf val
      else if hasReads mine
        -- Covers both plain temporal reads AND read-only ledger forces
        -- ('crLedgerRead' — finishRead always records the tx/vt axes, so a
        -- RECALL force lands here): the fingerprint re-serves the value
        -- while the observed axes match and re-forces under a different
        -- temporal scope, giving each scope its own ledger snapshot
        -- (smucclaw/l4-ide#914 §2B; snapshot-per-scope, see 'crLedgerRead').
        then updateThunkToWHNFWhen rf mine val
        else registerReads rf mine >> updateThunkToWHNF rf val -- read-free force: plain WHNF, full sharing forever
    dropTopFrame
    continueBackward val
  Just (ContractFrame cFrame) -> backwardContractFrame val cFrame
  -- 'asApp1' has turned every 'App1Operand' into the 'App1' it stands for
  Just App1Operand {} -> internalException $ RuntimeTypeError "an operand's application was not read as an application"

backwardContractFrame :: Value Reference -> ContractFrame -> Machine Config
backwardContractFrame val = \ case
  Contract1 ScrutinizeEvents {..} -> do
    case val of
      ValCons e es -> do
        ev'reoffered <- isReoffered e
        -- P2b: the state layer's mark, read beside the act layer's; 'False'
        -- with the log off
        ev'relooked <- relookAt e
        -- one more event taken: 'seen' is now this event's position in the
        -- stream, which is what a barrier orders same-stamp failures by
        pushCFrame (Contract2 ScrutinizeEvent {events = es, seen = seen + 1, ..})
        continueRef e
      -- A duty that nobody can do, and whose day may be over already, needs no later event
      -- to show that it failed: it is looked at once more, on the day where the clock stands.
      -- One with no day is looked at too, so that it is shown with its party's name
      ValNil | nobodyCan act, Left day <- due, maybe (either (const True) (const False) party) mayBeOver day -> do
        party' <- allocateValue ValNeverMatchesParty
        act' <- allocateValue ValNeverMatchesAct
        events <- allocateValue ValNil
        pushCFrame (Contract2 ScrutinizeEvent {ev'reoffered = Nothing, ev'relooked = False, ..})
        continueBackward (ValEvent party' act' time)
      ValNil -> do
        -- P2b: the stream ran out; the residual stands. The clock is peeked,
        -- not forced: with no event seen yet it may still be a thunk.
        whenDeonticLog \ l -> do
          clock <- peekClock time
          ending <- liftIO (readIORef l.dlEnding)
          case ending of
            Nothing -> logStep l (plainStep clock Nothing NoEvent norm Waiting)
            -- what is kept is armed again and goes on
            Just (c, before) -> unless (Map.member (endingUnique 'o' c) env) $ liftIO (writeIORef l.dlEnding (Just (c, norm : before)))
        -- NORM-LOG-SPEC N3: the residual may be armed again in another trace
        residualEnv <- withoutHandoffStamp env
        -- Time Units U4: on a dated trace the residual keeps its own clock,
        -- so that its edges, which are relative to that clock, can be printed
        -- as dates ('L4.EvaluateLazy.datedDisplayResidual'). A number trace's
        -- residual keeps it too (legalese/l4-ide#1135, item 3 of Meng's ruling
        -- of 2026-12-15), so that @l4 run@ can print where the clock stands
        -- beside it: its @WITHIN 9@ counts from there, and without it the
        -- text does not say from where. Under a key no program can name. The
        -- machine reads it when the obligation goes on ('ResumeDuty').
        residualEnv' <- leaveResidual norm armed fixed (Map.insert lifecycleClockUnique time residualEnv)
        continueBackward (ValObligation residualEnv' party act opens due followup lest)
      _ -> internalException $ RuntimeTypeError $
        "expected LIST EVENT but found: " <> prettyLayout val <> " when scrutinizing regulative events"
  Contract2 ScrutinizeEvent {..} -> case val of
    ValEvent ev'party ev'act ev'time -> do
      pushCFrame (Contract3 CurrentTimeWHNF {..})
      continueRef ev'time
    _ -> internalException $ RuntimeTypeError $
      "expected an EVENT but found: " <> prettyLayout val <> " when scrutinizing a regulative event"
  Contract3 CurrentTimeWHNF {..} -> do
    pushCFrame (Contract4 ScrutinizeDue {ev'time = val, ..})
    continueRef time
  Contract4 frame@ScrutinizeDue {..} -> do
    -- On a dated trace (Time Units U4) the events are taken in the order they
    -- are written: their stamps are expressions, which the literal-stamp sort
    -- ('sortByStablePinned') cannot order. An event dated before the clock
    -- (the trace's start, or the last event this obligation looked at) would
    -- be read as though time ran backwards, and a residual and @l4 lts@ would
    -- count from different instants, so it is refused, naming both dates
    -- (review of U4, 2026-12-03; decided by Claude, pending Meng's review). A
    -- number trace is not checked: its order is what it always was.
    asks (.traceClock) >>= \ case
      DatedClock -> do
        stamp <- assertTime ev'time
        clockAt <- assertTime val
        for_ (outOfDateOrderRefusal stamp clockAt) $ userException . UserError
      NumberClock -> pure ()
    -- 'val' is the frame's clock, forced. The window's OPENING edge comes
    -- first (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X5, 2026-09-16), because a
    -- bare WITHIN beside an AFTER counts from the instant the window opens
    -- (R-X5 as amended, §5.1.2.2: re-anchor). Like the deadline it is
    -- resolved ONCE, at the first event, when 'time' is still the arming
    -- time; after 'Contract5' it is a relative number ('MaybeOpened').
    case opens of
      -- the opening already resolved: the window opens 'rel' after the clock
      Right (Just rel) -> do
        time' <- assertTime val
        rel' <- assertTime rel
        scrutinizeDue val (Just (time' + rel')) False frame
      -- no opening edge, or the window already open
      Right Nothing -> scrutinizeDue val Nothing False frame
      Left Nothing  -> scrutinizeDue val Nothing False frame
      Left (Just (MkOpening _ offset Nothing)) -> do
        pushCFrame (Contract4o ScrutinizeOpening {time = val, openAnchorT = Nothing, ..})
        continueExpr env offset
      Left (Just (MkOpening _ offset (Just anchor))) -> do
        pushCFrame (Contract4oa ScrutinizeOpeningAnchor {time = val, ..})
        resolveAnchor env armed anchor
  Contract4oa ScrutinizeOpeningAnchor {..} -> do
    instant <- lowerInstant "The anchor of the AFTER" armed val
    pushCFrame (Contract4o ScrutinizeOpening {openAnchorT = Just instant, ..})
    continueExpr env offset
  Contract4o frame@ScrutinizeOpening {..} -> do
    -- the offset, forced: a duration from the opening's anchor (or from the
    -- clock, i.e. the arming on this first evaluation), or a DATE — the
    -- opening instant itself — lowered by its serial (the checker has
    -- refused an anchor on a DATE), or a calendar period, counted from the
    -- day of the instant a NUMBER would be added to ('periodEdge'), which
    -- comes back here as the NUMBER of days to its last day
    time' <- assertTime time
    if isPeriodValue val
      then periodEdge "AFTER" armed val (fromMaybe time' openAnchorT) (Contract4o frame)
      else do
        (open, absolute) <- case val of
          ValNumber d -> pure (fromMaybe time' openAnchorT + d, False)
          ValDate _   -> (, True) <$> lowerInstant "AFTER" armed val
          -- an offset that is not known (a section GIVEN with no value): say
          -- what the run waits on, as an unknown elsewhere does
          v | Just ns <- unknownNames v -> stuckOn ns
          v -> typeMismatch [v] "the offset after AFTER" $
            "expected a NUMBER or a DATE after AFTER but got: " <> prettyLayout v
        scrutinizeDue time (Just open) absolute (dueFrameOfOpening frame)
  Contract4b ScrutinizeAnchor {..} -> do
    -- the anchor's instant, lowered to the trace's clock: a DATE by its
    -- serial (what DATE_SERIAL computes), a NUMBER as it is ('lowerInstant',
    -- which guards 'anchorInstant' with the floating-clock refusal)
    instant <- lowerInstant "The anchor of the WITHIN" armed val
    pushCFrame (Contract5 CheckTiming {dueNow = Nothing, origin = Just instant, ..})
    continueExpr env duration
  -- A calendar period as the closing edge (Time Units U1): counted from the
  -- day of the instant a NUMBER would be added to ('periodEdge'), it comes
  -- back to the alternative below as the NUMBER of days to its last day, so
  -- the deadline is that day's serial and the edge stays a WITHIN.
  Contract5 frame@CheckTiming {..} | isPeriodValue val -> do
    time' <- assertTime time
    periodEdge "WITHIN" armed val (fromMaybe time' origin) (Contract5 frame)
  -- The last day of a period an edge met has been forced: go on with that
  -- edge, handing it the period as a number of days from its origin.
  ContractPeriod PeriodLastDay {..} -> do
    lastDay <- case val of
      ValDate d -> pure d
      v | Just ns <- unknownNames v -> stuckOn ns
      v -> internalException $ RuntimeTypeError $
        "expected a DATE as a calendar period's last day but got: " <> prettyLayout v
    pushCFrame resume
    continueBackward (ValNumber (fromInteger (dayNumberFromDay lastDay) - base))
  Contract5 frame@CheckTiming {..} -> do
    stamp <- assertTime ev'time
    time' <- assertTime time
    deadline <- closingInstant frame val
    -- The empty window (§5.1.2.2): a window that closes before it opens.
    -- The explicitly anchored @AFTER d1 WITHIN d2 OF …@ with @d1 > d2@ from
    -- one anchor is the ruled case, and the checker catches it when both
    -- offsets are literals; a run reports it here, once, when both instants
    -- are first known — and says which shape it met (a @BEFORE@ date
    -- earlier than the opening, two anchors, a negative bare @WITHIN@), for
    -- the note's wording is per shape (adversarial pass of 2026-09-16, F3).
    -- The obligation then runs as written: every act is early or late, and
    -- the expiry is what ends it. It is said here, before the side waits for its
    -- turn, so that a side that is dropped at an earlier deadline has said it
    -- whether or not an idle event came first (legalese/l4-ide#1200).
    case (opens, due) of
      (Left (Just opening), Left (Just closing)) -> forM_ openT \ open ->
        when (open > deadline) $
          do { inst <- instantRenderer; tellNote (emptyWindowNote inst opening closing openAbsolute (origin == Just time') open deadline) }
      -- a duty reused from another contract, whose closing date stayed while
      -- the days left to its opening began again ('rearmed')
      (Right (Just _), Left (Just closing)) -> forM_ openT \ open ->
        when (open > deadline) $
          do { inst <- instantRenderer; tellNote (emptyWindowNote inst (MkOpening emptyAnno (Lit emptyAnno (NumericLit emptyAnno 0)) Nothing) closing False False open deadline) }
      _ -> pure ()
    let go = backwardContractFrame val (Contract5b frame)
    if stamp > deadline
      then do
        -- it lapses at its instant, and before that everything that lapses
        -- earlier on another side (Note [One event, one instant at a time])
        lapses <- maybe deadline (max deadline) <$> peekClock armed
        awaitTurn events (Lapse lapses) val (Contract5b frame {dueNow = Just val}) go
      else go
  -- what waits in the part of an UNTIL is told that the part is over, or that its
  -- last day is, instead of being given the event in hand (UNTIL-SPEC §2, §6.1)
  Told signal -> withPoppedFrame \ case
    Just (Lockstep ls) -> lockstepTold ls signal
    -- it waits for its deadline to pass
    Just (ContractFrame (Contract5b frame@CheckTiming {dueNow = Just was, ..})) -> do
      deadline <- closingInstant frame was
      let goesOnFrom clock at = do
            newTime <- allocateValue clock
            tryNextEvent ScrutinizeEvents {time = newTime, opens = relOpening openT at opens, due = Right (ValNumber (deadline - relativeDue openT at)), ..} events
      case signal of
        PassOver   -> goesOnFrom time =<< assertTime time
        OverOn day -> goesOnFrom (ValNumber day) day
        DueBy _ _  -> do
          lapses <- maybe deadline (max deadline) <$> peekClock armed
          awaitTurn events (Lapse lapses) was (Contract5b frame) (backwardContractFrame was (Contract5b frame))
    -- it waits for the act
    Just (ContractFrame (Contract5c LookAtEvent {party, late, look = look@PartyWHNF {..}})) -> case signal of
      PassOver -> do
        newTime <- allocateValue time
        tryNextEvent ScrutinizeEvents {time = newTime, ..} events
      OverOn day -> do
        stamp <- assertTime time
        newTime <- allocateValue (ValNumber day)
        -- while the window has still to open, its end counts from the opening
        let back n = ValNumber (n + stamp - day)
            (opensThen, dueThen) = case (opens, due) of
              (Right (Just (ValNumber o)), _) -> (Right (Just (back o)), due)
              (_, Right (ValNumber n))        -> (opens, Right (back n))
              _                               -> (opens, due)
        tryNextEvent ScrutinizeEvents {time = newTime, opens = opensThen, due = dueThen, ..} events
      DueBy day ending
        -- a duty with no date is due on the last day, unless a failure left it owing
        | Left Nothing <- due, act.modal `elem` [DMust, DDo], not (Map.member (endingUnique 'o' ending) env) -> do
            stamp <- assertTime time
            backwardContractFrame (ValNumber (day - stamp)) (Contract5b CheckTiming {ev'time = time, origin = Nothing, openT = Nothing, openAbsolute = False, dueNow = Nothing, ..})
        | otherwise -> do
            let later = Contract5c LookAtEvent {party, look, late}
            awaitTurn events Act ValNil later (backwardContractFrame ValNil later)
    Just other -> do
      pushFrame other
      continueBackward val
    Nothing -> continueBackward val
  Settle MkSettle {..} -> continueWithFollowup party lifecycle env followup events time seen
  -- a length of time needs no clock, unless it is a period or below nothing
  CountFrom count@MkCountFrom {isLength = True, len = Nothing} -> case val of
    _ | Just ns <- unknownNames val -> stuckOn ns
    ValNumber n | n >= 0 -> do
      pushFrame (App1 [count.time, count.events] Nothing)
      continueBackward (ValObligation count.env count.party count.act (Left Nothing) (Right val) fulfilExpr (Just count.lest))
    _ -> do
      pushFrame (ContractFrame (CountFrom count {len = Just val}))
      continueRef count.time
  CountFrom count@MkCountFrom {from = Nothing} -> do
    clock <- assertTime val
    pushFrame (ContractFrame (CountFrom count {from = Just clock}))
    maybe (continueExpr count.env count.day) continueBackward count.len
  CountFrom MkCountFrom {from = Just clock, ..} -> do
    case val of
      -- L4's service runs a contract by the second, and which day a second is on is
      -- not ruled yet (UNTIL-SPEC §1.3, condition 6)
      ValDate d | clock > latestDateSerial -> userException (UserError (noDayRefusal d clock))
      _ | isLength, not (case val of { ValNumber _ -> True; _ -> False }) -> asks (.traceClock) >>= \ case
            NumberClock -> userException (UserError (periodRefusal "EXPIRES AFTER" (Just clock)))
            DatedClock  -> pure ()
        | otherwise -> pure ()
    counted <- if isLength
      then case val of
        ValNumber n -> pure (Just (clock + n))
        -- a period is counted on the calendar, as any WITHIN is
        _           -> pure Nothing
      else Just <$> lowerInstant "The last day of an EXPIRES" time val
    case counted of
     Nothing -> do
       pushFrame (ContractFrame (CountFrom MkCountFrom {from = Just clock, isLength = False, ..}))
       countPeriodFrom val (Time.utctDay (serialToUTCTime clock))
     Just lastDay -> if lastDay < clock
      then do
        inst <- instantRenderer
        case kind of
          -- nothing in the part has started, and nothing follows
          FixedDay -> do
            tellNote ("The last day, " <> inst lastDay <> ", was over before this part began at " <> inst clock <> ": nothing in it is owed.")
            closePart env Nothing time events (NeverBegan lastDay)
          NoticedDay -> do
            tellNote ("A notice given at " <> inst clock <> " names " <> inst lastDay <> " as the last day, which is over: it ends nothing.")
            continueBackward ValFulfilled
      else do
        pushFrame (App1 [time, events] Nothing)
        continueBackward (ValObligation env party act (Left Nothing) (Right (ValNumber (lastDay - clock))) fulfilExpr (Just lest))
  Contract5b frame@CheckTiming {..} -> do
    stamp <- assertTime ev'time
    time' <- assertTime time
    deadline <- closingInstant frame val
    let
      -- which edges are dates (legalese/l4-ide#1279): as they are written, at
      -- the first event, and as that event found them afterwards. A bare
      -- WITHIN beside an AFTER counts from the opening, so it is one when the
      -- opening is
      opensOnDate = opensOnDateOf openAbsolute fixed opens
      closesOnDate = case due of
        Left (Just (MkBefore _ date))              -> namesNoLifecycle date
        Left (Just (MkDeadline _ _ (Just anchor))) -> namesInstant anchor
        Left (Just (MkDeadline _ _ Nothing))       -> isJust openT && opensOnDate
        _                                         -> False
      -- NOTE: the new due is the current due minus the time that has passed
      -- by observing the current event e.g. if the thing
      -- was due within 3, then if the last current time
      -- is 2, and we are looking at an event at 3, then
      -- the current time is advances to 3 but the due is
      -- now earlier, it is  due within 2, i.e. 3 - (3 - 2).
      -- For an anchored deadline the same invariant — the absolute deadline
      -- is @time + due@ — is what makes the remaining due @deadline - stamp@.
      -- While the window has still to OPEN, the remaining due is relative
      -- to the opening instead ('relativeDue'): the residual then prints as
      -- the bare re-anchored window it is (@AFTER 1 WITHIN 30@ at 12 is
      -- @[13, 43]@, not @[13, 44]@), and the next scrutiny adds it back to
      -- the same instant ('scrutinizeDue', 'origin').
      newDue = deadline - relativeDue openT stamp
    -- NOTE: the deadline comparison is strict: an event arriving EXACTLY at
    -- the deadline instant is timely; expiry requires stamp strictly greater.
    -- The spec (doc/reference/regulative/README.md) speaks of the deadline
    -- "passing", which at the boundary instant it has not yet done.
    if stamp > deadline
      -- NOTE: the deadline has passed. What happens depends on the deontic modal:
      -- MUST/DO: deadline passed without action = BREACH (or LEST if specified)
      -- MUST NOT: deadline passed without prohibited action = FULFILLED (or HENCE if specified)
      -- MAY: deadline passed without exercising permission = FULFILLED (or LEST if specified)
      --
      -- NOTE: the event whose timestamp reveals that the deadline has passed
      -- is only a WITNESS that time advanced; it is not consumed by the
      -- expired obligation (CSL residuation: the obligation reduces to its
      -- continuation, which then processes the event). So we re-offer the
      -- revealing event to the HENCE/LEST continuation — e.g. a payment
      -- arriving after the deadline must still be able to discharge the LEST
      -- reparation it was authored for.
      --
      -- The continuation's CLOCK — what an unanchored WITHIN inside it
      -- counts from (R-Q7's default, spec §5.1/§5.2) — depends on the slot:
      --
      --   * under LEST it is the FAILURE TIME, which R-Q5 fixes by modal:
      --     for MUST/DO/MAY the deadline that was just missed (§5.2, built
      --     2026-09-16), so a defaulting party's silence cannot postpone
      --     the start of its own cure period; the re-offered event then
      --     decrements the continuation's WITHIN by the time that had
      --     already passed since the deadline. (For SHANT the failure is a
      --     violation, handled at 'Contract10' with the violating event's
      --     own stamp.)
      --   * under HENCE — here, a kept prohibition — it is the window's end
      --     (§2.6 card A3, built 2026-10-09): a kept SHANT achieves at its
      --     deadline, and that instant is also THE JOIN there. The
      --     revealing event's stamp would make the clock depend on how
      --     many idle events the trace carried before it (measured:
      --     @WAITUNTIL 10@ alone left a @WITHIN 1@ follow-up pending,
      --     @WAITUNTIL 6@ then 10 breached it).
      --
      -- Both are floored at the obligation's own arming (§2.6 card A2,
      -- built 2026-10-09): an obligation armed after its deadline — an
      -- anchored WITHIN whose anchor lay before it was entered — could
      -- never have been met, and fails (or lapses, or is kept) when it is
      -- armed, not before it existed; the run says so in a note
      -- ('armedAfterDeadlineNote'). THE DEADLINE in the continuation is
      -- still the deadline as written ('lifecycleAt'); it and the clock
      -- part only when the floor engages, so @WITHIN d@ and @WITHIN d OF
      -- THE DEADLINE@ agree under LEST everywhere else.
      --
      -- Before 2026-09-16 both slots used the revealing event's stamp,
      -- which made the re-offered event decrement a LEST's WITHIN by zero.
      --
      -- Termination. Because a LEST continuation counts from the missed
      -- deadline, its own deadline can lie BEFORE the re-offered event's
      -- stamp — the ordinary case whenever the miss came to light late —
      -- so the very same event reveals a second expiry, a third, and so
      -- on down a chain of LEST layers (or a continuation that names the
      -- enclosing obligation, @x MEANS PARTY p MUST a WITHIN d LEST x@).
      -- Every one of those layers is a real obligation whose window the
      -- event is past, and the event must reach the first layer whose
      -- window it is NOT past: that is the layer it can perform, or fail
      -- (spec §5.2, R-Q5). So a re-offered copy is ALWAYS handed on to the
      -- next layer, whatever that layer's deadline: a chain of DISTINCT
      -- layers is finite by its syntax, and withholding the copy from any
      -- of them is a wrong answer (round 2 of the adversarial pass of
      -- 2026-09-16: a middle layer anchored at or before the missed
      -- deadline, or a @WITHIN 0@, swallowed the next layer's timely
      -- performance, and the verdict at an instant depended on how many
      -- events the trace carried). The only chain that does not end is
      -- one that reaches ITSELF without the deadline advancing — a
      -- self-naming LEST, or a kept SHANT's self-naming HENCE (whose clock
      -- is the window's end since card A3), with a non-positive WITHIN, or
      -- anchored at an instant no later than the deadline just missed —
      -- whose every incarnation is already past when it is entered. That is an
      -- ill-founded contract, and the machine refuses it by name rather
      -- than walking it forever: the copy carries a 'Reoffered' mark
      -- ('markReoffered', read back at Contract1 as 'ev'reoffered') with
      -- the latest deadline it has revealed the expiry of and the number
      -- of hand-offs in a row that failed to pass that mark; past
      -- 'maximumStalledReoffers' of those the walk stops with
      -- 'stalledChainRefusal'. A chain whose deadlines advance is finite
      -- whenever the durations are bounded away from zero (the deadlines
      -- are increasing and bounded above by the stamp); the one chain
      -- neither bound catches is a Zeno chain — durations shrinking
      -- geometrically, so the deadlines advance forever without reaching
      -- the stamp — which is left to the machine's 'StackOverflow' guard
      -- ('maximumFrameDepth': every nested hand-off leaves a
      -- 'RestoreCurrentParty' frame on the stack, so a 1,500,000-layer
      -- chain of cheap steps reports the overflow in about a second); a
      -- halving chain's rationals grow a bit per layer, so it hangs long
      -- before that guard is reached — as ordinary non-terminating
      -- recursion (@f x MEANS f (x PLUS 1)@, a tail call that pushes no
      -- frame) hangs too. Until round 2 of the adversarial pass a copy
      -- whose deadline had not advanced was CONSUMED — applied to the
      -- events after it — which dropped it before the first layer whose
      -- window it was not past; until round 1 it was consumed on its
      -- second expiry, whatever the deadline did (spec §5.2.1).
      --
      -- STATE-AS-LEDGER (M4) integration: rather than calling 'continueWithFollowup'
      -- directly (as the re-offer logic did before the ledger landed),
      -- 'reofferResolve' pushes a 'ResolveParty' frame and forces the obligation
      -- party first, so a RECORD in the followup/reparation is attributed to the
      -- real acting party rather than the anonymous ledger. The (possibly
      -- re-offered) event stream and anchored time are carried in the frame and
      -- handed to 'continueWithFollowup' once the party has been keyed.
      then do
        memberLooked norm
        -- What the continuation may anchor to (R-Q7B): the deadline that
        -- just passed, this obligation's arming, and — only when the
        -- continuation is the HENCE, i.e. the join fired — the hand-off
        -- clock as THE JOIN. Under LEST the hand-off clock is the deadline
        -- (§5.2), floored at the arming ('clockR', §2.6 card A2), and THE
        -- DEADLINE is the deadline as written; the two are one reference
        -- unless the floor engages. A barrier member
        -- hands that same reference to the failure sentinel as its anchor
        -- ('continueWithFollowup', 'sentinelArgs'), which is how the
        -- barrier's LEST comes to count from the failing member's deadline
        -- without a mechanism of its own ('barrierFail').
        deadlineR <- allocateValue (ValNumber deadline)
        -- A2: the hand-off clock, no earlier than the arming, and a note
        -- when that floor engages (see the clock NOTE above)
        armedT <- peekClock armed
        let effective = maybe deadline (max deadline) armedT
        clockR <- case armedT of
          Just a | a > deadline -> do
            inst <- instantRenderer
            -- a duty that nobody can do was not meant to be met: the note would only puzzle
            unless (nobodyCan act) $ tellNote (armedAfterDeadlineNote inst act.modal act.action due a deadline)
            allocateValue (ValNumber a)
          _ -> pure deadlineR
        -- P2b: the 'Expired' step. It is built here, where the deadline and
        -- the revealing event are in hand, but LOGGED at the ResolveParty
        -- frame for the routed cases, because that is where the party gets
        -- forced and the key wants the bearer. The scrutiny follows the
        -- re-offer rule above: a fresh event's look is 'WitnessedOnly' (it
        -- is re-offered onward), a re-offered copy's look is 'Reoffered' —
        -- and since round 2 of the LEST pass (spec §5.2.1, 2026-09-16) the
        -- copy is handed on again either way, never consumed.
        let expiredStep :: DS.Branch -> Maybe WHNF -> Eval (Maybe DeonticStep)
            expiredStep branch mBearer = asks (.deonticLog) >>= \ case
              Nothing -> pure Nothing
              Just _  -> do
                mParty <- peekWHNF ev'party
                ev <- eventKeyAt stamp mParty ev'act
                norm' <- maybe (pure norm) (`naming` norm) mBearer
                pure $ Just $
                  (plainStep (Just time') (Just ev)
                    (scrutinyOf ev'reoffered ev'relooked WitnessedOnly) norm' (Expired branch deadline))
                    {dsEffective = Just effective}
        let lifecycleAt isHence = MkLifecycle
              { standing = standingAfter env act.modal isHence
              , join = if isHence || isCount lest then Just clockR else Nothing
              , deadline = Just deadlineR
              , armed
              , origin = Nothing } -- set at 'ResolveParty', once the party is keyed
            reofferResolve isHence followup' branch = do
              pending <- expiredStep branch Nothing
              -- The mark the copy carries on: a fresh event starts the walk
              -- at this deadline; a copy that has revealed an earlier
              -- expiry advances its high-water mark when this deadline
              -- passes it, and otherwise counts one more stalled hand-off
              -- — refused, by name, once there have been too many in a row
              -- (see NOTE above). The failure time is the deadline whether
              -- the event that revealed the miss was fresh or already
              -- marked.
              mark <- case ev'reoffered of
                Nothing -> pure MkReoffered {highWater = deadline, stalled = 0}
                Just m
                  | deadline > m.highWater -> pure MkReoffered {highWater = deadline, stalled = 0}
                  | m.stalled >= maximumStalledReoffers -> do { inst <- instantRenderer; userException (UserError (stalledChainRefusal inst m.highWater stamp)) }
                  | otherwise -> pure m {stalled = m.stalled + 1}
              ev'timeR <- allocateValue ev'time
              evR <- allocateValue (ValEvent ev'party ev'act ev'timeR)
              markReoffered evR mark
              eventsR <- allocateValue (ValCons evR events)
              pushCFrame (ResolveParty ResolvePartyFrame {followup = followup', env, events = eventsR, time = clockR, pending, seen, lifecycle = lifecycleAt isHence})
              maybeEvaluate env party
        noteLapse act party lest followup env deadline deadlineR effective events
        case act.modal of
          DMustNot ->
            -- Prohibition was RESPECTED: the prohibited action didn't occur before deadline
            -- Continue with HENCE (followup), which defaults to FULFILLED
            reofferResolve True followup ToHence
          DMay ->
            -- Permission was NOT EXERCISED: per the README default-consequence
            -- matrix, expiry of a MAY routes to LEST (default FULFILLED);
            -- HENCE fires only when the permitted action is taken. The
            -- LEST counts from the deadline, as a MUST's does (R-Q5: a MAY
            -- fails at its deadline).
            reofferResolve False (fromMaybe fulfilExpr lest) ToLest
          _ -> -- DMust, DDo: deadline passed = failure
            case lest of
              Nothing -> do
                -- NOTE: this is not too nice, but not wanting this would require to change `App1` to take MaybeEvaluated's
                -- The breach is DATED at the revealing event ('stamp') and
                -- carries the deadline it missed; §5.2 moves the LEST's
                -- clock, not this stamp (spec §3.4's last paragraph).
                partyR <- either (`allocate_` env) allocateValue party
                -- P2b: no continuation to force the party in; the bearer is
                -- what the breach's own party cell holds, if anything has
                -- forced it (a nullary constructor is allocated as a value,
                -- so @PARTY Alice@ is known; a computed party may not be).
                whenDeonticLog \ _ -> do
                  mBearer <- peekWHNF partyR
                  expiredStep ToBreach mBearer >>= traverse_ tellDeonticStep
                let timing = Timing {effective, observed = stamp, revealedBy = Just (ev'party, ev'act)}
                noteClose
                continueBackward (ValBreached (DeadlineMissed ev'party ev'act stamp (singleBlame (MissedDeadline partyR act deadline timing))))
              Just lestFollowup -> reofferResolve False lestFollowup ToLest
      else do
        -- NOTE: we have observed the event and do not branch, either, the
        -- only thing that may now happen is that we try a new event. Hence we
        -- drop the ev'time, set our time to ev'time and set our due to the new due
        -- (and the opening edge, when there is one, to what is still to run
        -- until the window opens — 'relOpening')
        let fixedOpen = if opensOnDate then openT <|> fixed.fixedOpen else Nothing
            fixedDue  = if closesOnDate then Just deadline else fixed.fixedDue
        lookAt stamp party PartyWHNF {time = ev'time, opens = relOpening openT stamp opens, due = Right $ ValNumber newDue, fixed = MkFixed {fixedDue, fixedOpen}, ..}
  Contract5c LookAtEvent {party, late = True, look = PartyWHNF {..}} -> do
    newTime <- allocateValue time
    tryNextEvent ScrutinizeEvents {time = newTime, ..} events
  Contract5c LookAtEvent {party, look} -> do
    memberLooked look.norm
    pushCFrame (Contract6 look)
    maybeEvaluate look.env party
  Contract6 PartyWHNF {..} -> do
    -- P2b: the party is forced now; every later frame's key knows the bearer.
    pushCFrame (Contract7 PartyEqual {party = val, norm = bearing val norm, ..})
    continueRef ev'party
  -- ANY PARTY, or nobody, in an ending line
  Contract7 PartyEqual {..} | ValConstructor who [] <- party, any (sameResolved who) [anyoneRef, nobodyRef] -> do
    let somebody = who `sameResolved` anyoneRef && case val of { ValNeverMatchesParty -> False; _ -> True }
    backwardContractFrame (ValBool somebody) (Contract8 ScrutinizeParty {ev'party = val, ..})
  Contract7 PartyEqual {..} -> do
    pushCFrame (Contract8 ScrutinizeParty {ev'party = val, ..})
    runBinOpEquals party val
  Contract8 ScrutinizeParty {..} -> do
    -- P2b: the equality at Contract7 has forced the party's fields (all of
    -- them on a match; up to the first difference otherwise), so this is
    -- where the key learns the bearer's comparable name. Peeked, not
    -- forced; a no-op with the log off.
    named <- naming party norm
    case val of
      ValBool True -> do
        pushCFrame (Contract11 (ActionDoesn'tmatch {norm = named, ..}))
        pushCFrame (Contract9 ScrutinizeEnvironment {norm = named, ..})
        continuePattern ev'act env act.action
      ValBool False -> do
        whenDeonticLog \ l -> do
          stamp <- assertTime time
          ev <- eventKeyAt stamp (Just ev'party) ev'act
          logStep l (plainStep (Just stamp) (Just ev) (scrutinyOf ev'reoffered ev'relooked WitnessedOnly) named PartyMismatch)
        -- an event that no duty was waiting for moves the clock of the contract too
        noteHorizon time
        newTime <- allocateValue time
        tryNextEvent ScrutinizeEvents {party = Right party, time = newTime, norm = named, ..} events
      -- whether the event's party is the obligation's depends on an
      -- unknown: Stuck on it, never a type error (§8 step 3)
      _ | Just ns <- unknownNames val -> stuckOn ns
      _ -> internalException $ RuntimeTypeError $
        "expected BOOLEAN but found: " <> prettyLayout val
  Contract11 ActionDoesn'tmatch {} ->
    -- NOTE: this is a "guard frame" which only matters if we're unwinding the stack after a pattern match failure
    continueBackward val
  Contract9 ScrutinizeEnvironment {..} ->
    case val of
      ValEnvironment henceEnv -> do
        -- smucclaw/l4-ide#1069: a RECALL in the PROVIDED is read at the
        -- event's stamp
        noteClockWHNF time
        noteHorizon time
        noteEventAt time events
        pushCFrame $ Contract10 ScrutinizeActions {..}
        -- N4 (P2): THE TIME OF THE ACTION in the guard is the stamp of this event
        guardEnv <- case act.provided of
          Nothing -> pure (env `Map.union` henceEnv)
          Just _  -> do
            instantRef <- instantCarrier time
            pure (Map.insert lifecycleInstantUnique instantRef (env `Map.union` henceEnv))
        continueExpr guardEnv (fromMaybe trueExpr act.provided)
      _ -> internalException $ RuntimeTypeError $
        "expected environment but found: " <> prettyLayout val
  Contract10 ScrutinizeActions {..} ->
    case val of
      -- THE act, by THIS party, BEFORE the window opened (R-X6, RULED
      -- 2026-09-07, EVERY-EACH-QUANTIFIER-SPEC §5.1.2): a NULLITY. It is not
      -- performance (MUST/MAY/DO), and not a violation (SHANT: the
      -- prohibition has not started). The obligation is unchanged — its
      -- absolute deadline is what it was, its opening instant too — and the
      -- party may act again once the window opens; the event is passed over
      -- exactly as a non-matching one is. What R-X6 adds is that the run
      -- REPORTS it: a silent nullity is how a party loses a deadline it
      -- believed it had met. This is the only place that can know the act
      -- was the act: party, action and PROVIDED have all matched here.
      ValBool True | Right (Just untilOpen) <- opens -> do
        stamp <- assertTime time
        rel <- assertTime untilOpen
        partyNF <- peekNF party
        -- the remaining due is measured from the opening while the window
        -- is still to open ('relativeDue'), which it is here
        let open = stamp + rel
            deadlineAt = case due of
              Right (ValNumber remaining) -> Just (open + remaining)
              _                           -> Nothing
        do { inst <- instantRenderer; tellNote (earlyActNote inst act.modal partyNF act.action stamp open deadlineAt) }
        -- P2b: the look is logged, as every other look at an event is (one
        -- record per scrutiny, 'DeonticStep'): a pass-over that names the
        -- opening, so a what-if can say WHY the act was not taken and a
        -- step log shows the event at all. 'WitnessedOnly': the event stays
        -- on the stream (or 'Reoffered', for a copy handed down a LEST chain).
        whenDeonticLog \ l -> do
          ev <- eventKeyAt stamp (Just ev'party) ev'act
          logStep l (plainStep (Just stamp) (Just ev) (scrutinyOf ev'reoffered ev'relooked WitnessedOnly) norm (EarlyAct open))
        newTime <- allocateValue time
        tryNextEvent ScrutinizeEvents {party = Right party, time = newTime, ..} events
      ValBool True -> do
        -- P2b: the match, routed per modal. Logged before the continuation
        -- is entered, so the log reads in machine order.
        let matchedStep branch = whenDeonticLog \ _ -> do
              stamp <- assertTime time
              ev <- eventKeyAt stamp (Just ev'party) ev'act
              tellRoutedStep norm branch
                (plainStep (Just stamp) (Just ev) (scrutinyOf ev'reoffered ev'relooked Consumed) norm (Matched branch))
        -- Action matched! What happens depends on the deontic modal:
        -- MUST/MAY/DO: action done = success → continue with HENCE (followup)
        -- what follows is the act's doer's, also where the line names nobody
        let actor = if isAnyone (Right party) then ev'party else party
            brokenAt led = assertTime time >>= \ stamp -> noteFailed act (Right party) lest env stamp led stamp events
        -- MUST NOT: action done = VIOLATION → continue with LEST (or BREACH if no LEST)
        case act.modal of
          DMustNot -> case lest of
            -- Prohibition violated: action was done, trigger LEST clause
            Just lestFollowup -> do
              matchedStep ToLest
              -- The LEST counts from the violating event's own stamp,
              -- which 'time' already is here ('Contract6' set it): R-Q5's
              -- failure time for SHANT, the one modal whose failure is an
              -- act rather than a lapse (spec §5.2). The violating event
              -- is consumed, not re-offered — 'events' is what followed it.
              timeR <- allocateValue time
              deadlineR <- absoluteDeadline time due
              brokenAt deadlineR
              -- LEST: THE JOIN is the violating stamp, which is the clock
              -- here (§2.6 card A3: a SHANT's failure is an act, so under
              -- its LEST there is an instant to name — under a MUST's, DO's
              -- or MAY's there is none, and the checker refuses THE JOIN
              -- there); THE DEADLINE is the window's end, which is NOT the
              -- clock here
              let seenAt = case time of { ValNumber t -> Just t; _ -> Nothing }
              datedClockGuard "the instant a hand-off is seen at" time
              origin <- handoffOrigin norm ViaLest seenAt
              let lifecycle = MkLifecycle {standing = standingAfter env act.modal False, join = Just timeR, deadline = deadlineR, armed, origin}
              continueWithFollowup (Just actor) lifecycle (env `Map.union` henceEnv) lestFollowup events timeR seen
            -- No LEST clause: immediate breach
            Nothing -> do
              matchedStep ToBreach
              brokenAt Nothing
              -- Extract timestamp from time (which has been updated to event time)
              stamp <- assertTime time
              -- allocateRecursive references for the WHNF values
              ev'partyRef <- allocateValue ev'party
              partyRef <- allocateValue party
              -- For prohibition breach, we use the action time as "deadline"
              -- since the action should never have happened. This sentinel
              -- (deadline == event timestamp) is deliberate and reaches the
              -- wire: a violated prohibition serializes with equal
              -- "timestamp" and "deadline" fields (see the ReasonForBreach
              -- ToJSON instance in L4.Evaluate.ValueLazyJSON). The README
              -- matrix only mandates SHANT+action => LEST/breach and does not
              -- prescribe the breach record's deadline field, so this does
              -- not contradict the spec.
              -- SEESAW: a violation takes effect when it happens, and is seen then
              let timing = Timing {effective = stamp, observed = stamp, revealedBy = Just (ev'partyRef, ev'act)}
              noteClose
              continueBackward (ValBreached (DeadlineMissed ev'partyRef ev'act stamp (singleBlame (MissedDeadline partyRef act stamp timing))))
          -- MUST, MAY, DO: action done = success
          _ -> do
            matchedStep ToHence
            timeR <- allocateValue time
            deadlineR <- absoluteDeadline time due
            -- HENCE: the join is this completion (R-Q7, §5.1: an unanchored
            -- continuation counts from here, so OF THE JOIN is the default
            -- said out loud)
            let seenAt = case time of { ValNumber t -> Just t; _ -> Nothing }
            datedClockGuard "the instant a hand-off is seen at" time
            origin <- handoffOrigin norm ViaHence seenAt
            let lifecycle = MkLifecycle {standing = standingAfter env act.modal True, join = Just timeR, deadline = deadlineR, armed, origin}
            continueWithFollowup (Just actor) lifecycle (env `Map.union` henceEnv) followup events timeR seen
      ValBool False -> do
        when (isNotice followup) do
          stamp <- assertTime time
          inst <- instantRenderer
          tellNote $ "The notice at " <> inst stamp <> " did not meet its condition, so it ends nothing."
        -- P2b: the action matched but the PROVIDED did not hold; next event.
        whenDeonticLog \ l -> do
          stamp <- assertTime time
          ev <- eventKeyAt stamp (Just ev'party) ev'act
          logStep l (plainStep (Just stamp) (Just ev) (scrutinyOf ev'reoffered ev'relooked WitnessedOnly) norm GuardFailed)
        newTime <- allocateValue time
        tryNextEvent ScrutinizeEvents {party = Right party, time = newTime, ..} events
      -- a PROVIDED that depends on an unknown: Stuck on it (§8 step 3)
      _ | Just ns <- unknownNames val -> stuckOn ns
      _ -> typeMismatch [val] "the condition of a PROVIDED" $
        "expected BOOLEAN but found: " <> prettyLayout val
  ResolveParty ResolvePartyFrame {..} -> do
    -- P2b: the party is forced; log the 'Expired' step Contract5 built,
    -- with the bearer filled in and the join progress worked out.
    for_ pending \ step -> for_ step.dsNorm \ norm ->
      for_ (expiredBranch step.dsOutcome) \ branch -> do
        named <- naming val norm
        tellRoutedStep named branch step
    -- N8: the continuation's parent link names the norm as the party's
    -- forcing has just refreshed it (the expiry path builds the lifecycle
    -- before the party is known)
    lifecycle' <- case pending >>= \ step -> (,) <$> step.dsNorm <*> expiredBranch step.dsOutcome of
      Just (norm, branch) -> do
        named <- naming val norm
        -- the event that revealed the miss is where the hand-off was seen.
        -- A last day runs as a permission of nobody's that lapses, with the
        -- ending as its LEST (L4.EvaluateLazy.Endings); what follows the
        -- ending is what its line says, a HENCE, so the parent link says so
        -- too and no UNDER LEST read finds it (#1479).
        let viaHence = case branch of { ToHence -> True; _ -> isCount (Just followup) }
        origin <- handoffOrigin named (if viaHence then ViaHence else ViaLest)
                    (pending >>= \ step -> (.ekStamp) <$> step.dsEvent)
        pure (withOrigin lifecycle origin)
      Nothing -> pure lifecycle
    -- 'val' is the obligation party, now forced to WHNF by 'maybeEvaluate env party'
    -- on the deadline-passed / LEST path. Key it exactly as the matched HENCE path
    -- does, so a RECORD in the followup/reparation attributes to the real party.
    -- 'time' is the continuation's clock as 'Contract5' chose it: the
    -- missed deadline under LEST, the revealing event's stamp under HENCE.
    continueWithFollowup (Just val) lifecycle' env followup events time seen
  -- R-Q7B: the continuation's value, about to meet its [time, events]: make
  -- the anchors inside it name THIS hand-off's obligation, whatever
  -- environment the value happened to capture ('rebindLifecycle').
  Handoff kind mlifecycle -> do
    -- N7 rule 2: a declared BREACH about to meet its time and events
    -- remembers the hand-off that reached it
    case val of
      ValBreached _ -> for_ mlifecycle (setBreachOrigin . (.origin))
      _             -> pure ()
    -- the mark takes no address from the evaluation's supply, which printed
    -- output shows ('instantCarrier')
    mark <- maybe (instantCarrier ValNil) (pure . (.armed)) mlifecycle
    continueBackward =<< rebindLifecycle kind mark mlifecycle val
  -- SEESAW: the hand-off clock a declared breach takes ('StampBreach'). It
  -- is observed at that clock too, unless the stream it was handed starts
  -- with a re-offered event — the event that revealed the miss its LEST (or
  -- a kept SHANT's HENCE) answers — which is then the observation. A clock
  -- that is not a number (an unknown, say) leaves the breach untimed.
  StampBreach StampBreachFrame {..} -> case val of
    ValNumber clock -> do
      revealed <- revealingEvent eventsRef
      let timing = case revealed of
            Just (p, a, stamp) -> Timing {effective = clock, observed = max clock stamp, revealedBy = Just (p, a)}
            Nothing            -> Timing {effective = clock, observed = clock, revealedBy = Nothing}
      tellBreached reason (Just timing.effective) (Just timing.observed)
      continueBackward (ValBreached (restamp timing reason))
    _ -> do
      datedClockGuard "the clock a declared breach is stamped with" val
      tellBreached reason Nothing Nothing
      continueBackward (ValBreached reason)
  -- the time a held compound is applied at has been forced; so is, next, the
  -- clock the earlier call ended at, which nothing need have looked at when
  -- that call had no events
  ResumeHeld frame@ResumeHeldFrame {startAt = Nothing} -> do
    datedClockGuard "the time a contract goes on from" val
    case clockLeft frame.compound of
      Just clock -> pushCFrame (ResumeHeld frame {startAt = Just val}) >> continueRef (either id id clock)
      Nothing    -> pushFrame (App1 frame.args Nothing) >> continueBackward frame.compound
  ResumeHeld frame@ResumeHeldFrame {startAt = Just start, ..} -> do
    -- A run that goes on from an earlier one starts no earlier than that one
    -- ended ('checkResumption'). As the @HENCE@ or @LEST@ of another rule
    -- the answer is a value of its own, which may be reached before then: it
    -- is then what it prints, as it was before a compound was held beside it.
    -- Going on would count what is left of the duties still running from too
    -- early, and could move the breach's instant and its blame (assumed, not
    -- ruled).
    let before = startsBefore start val
        goesOn = maybe False (either (const False) (const True)) (clockLeft compound)
    when goesOn (checkResumption start val)
    pushFrame (App1 args Nothing)
    continueBackward (if before then answer else frame.compound)
  ResumeGroup ResumeGroupFrame {..} -> do
    datedClockGuard "the time a contract goes on from" val
    resumeGroup grp start val events
  -- the time an obligation left waiting goes on from has been forced; so is,
  -- next, the clock the earlier run left it at
  ResumeDuty frame@ResumeDutyFrame {startSeen = Nothing} -> do
    datedClockGuard "the time a contract goes on from" val
    pushCFrame (ResumeDuty frame {startSeen = Just val})
    continueRef frame.kept
  ResumeDuty ResumeDutyFrame {startSeen = Just from, ..}
    | ValQuantified env deonton <- duty -> do
        env' <- anchorsMoved from val env
        startRollCall env' deonton start events
    | ValObligation env party act opens due followup lest <- duty, Map.notMember lifecycleClockUnique env -> do
        env' <- anchorsMoved from val env
        armObligation start start events (ValObligation env' party act opens due followup lest)
  ResumeDuty ResumeDutyFrame {startSeen = Just from, ..} -> do
    checkResumption from val
    case duty of
      ValObligation env _ _ _ _ _ _ -> actingAs =<< actorLeft env
      _                             -> pure ()
    armObligation start kept events duty
  -- EVERY, the roll call. One cons cell of the roll per step. A roll, or the
  -- rest of one, that is not known is Stuck on it: nobody can say who the
  -- group is.
  QuantRoll QuantRollFrame {..} ->
    case val of
      ValNil -> assembleQuantified ctx (reverse acc)
      ValCons hd tl -> do
        pushCFrame (QuantCast QuantCastFrame {candidate = hd, rest = tl, ..})
        continueRef hd
      _ | Just ns <- unknownNames val -> stuckOn ns
      _ -> typeMismatch [val] "the list EVERY draws from" $
        "expected a LIST for the cast of EVERY but found: " <> prettyLayout val
  -- EVERY: the cast test. @EVERY Tenant t@ admits only values built by the
  -- constructor @Tenant@; @EVERY t@ admits every entry of the roll. An
  -- unknown entry may or may not be a @Tenant@, so the cast neither admits
  -- nor drops it: it is Stuck, naming it (smucclaw/l4-ide#998). Dropping it
  -- was the bug: the join then released without that member's obligation.
  QuantCast QuantCastFrame {..} -> do
    admitted <- case ctx.cast of
      Nothing -> pure True
      Just c  -> case val of
        ValConstructor n _ -> pure (n `sameResolved` c)
        _ | Just ns <- unknownNames val -> stuckOn ns
        _                  -> pure False
    if not admitted
      then quantNext QuantRollFrame {..} rest
      else case ctx.filt of
        Nothing -> quantNext QuantRollFrame {acc = (candidate, val) : acc, ..} rest
        Just f  -> do
          pushCFrame (QuantFilter QuantFilterFrame {candidateV = val, ..})
          continueExpr (Map.insert (getUnique ctx.var) candidate ctx.env) f
  -- EVERY: the WHO filter's verdict for one candidate.
  QuantFilter QuantFilterFrame {..} ->
    case boolView val of
      Just True  -> quantNext QuantRollFrame {acc = (candidate, candidateV) : acc, ..} rest
      Just False -> quantNext QuantRollFrame {..} rest
      -- a WHO filter that depends on an unknown: Stuck on it (§8 step 3)
      Nothing | Just ns <- unknownNames val -> stuckOn ns
      Nothing    -> internalException $ RuntimeTypeError $
        "expected BOOLEAN from the WHO filter of EVERY but found: " <> prettyLayout val
  -- EVERY, the barrier: one member's result. NOTE: a barrier member never
  -- carries the barrier's LEST as an EXPRESSION — it carries a sentinel
  -- ('failpoint') in that slot instead. That is what keeps the three outcomes
  -- apart here: the checkpoint sentinel (completed), the failure sentinel
  -- (definitively did not), and a residual 'ValObligation' (still waiting).
  -- Hand a member the real LEST and the last two collapse, because a pending
  -- reparation and a pending member are both 'ValObligation'.
  -- EVERY, the barrier: a completion's timestamp. The LATEST one is the
  -- join's firing time, and the stream that followed it is what the HENCE
  -- scrutinizes (spec §3.4, §5.1).
  Barrier2 BarrierStampFrame {..} -> do
    stamp <- assertTime val
    -- of two acts at one instant the later in the history is the last
    -- (legalese/l4-ide#1181; assumed, not ruled, GM): members are read as
    -- they finish, event by event
    let better = case step.tLast of
          Just l | l.actAt > stamp -> step.tLast
          _                        -> Just MkLastAct {actAt = stamp, actRound = seen, actRest = evsRef}
        step' = step {tLast = better, doneBy = (step.current, stamp) : step.doneBy}
    -- the completer's own absolute deadline, when it had one, so the
    -- HENCE can be told the LATEST of them ('dueLatest'); a maximum, so the
    -- roll's order decides nothing here (it does decide the stream, above)
    case dueRef of
      Nothing -> barrierNext step'
      Just d  -> do
        pushCFrame (Barrier2b BarrierDueFrame {step = step'})
        continueRef d
  Barrier2b BarrierDueFrame {..} -> do
    due <- assertTime val
    barrierNext step {dueLatest = Just (maybe due (max due) step.dueLatest)}
  -- EVERY, the barrier over nobody: armed, and therefore joined — "all zero
  -- of them have acted" is true at once. The join fires at the arming time,
  -- through the ONCE line's WITHIN when it has one, like any other join;
  -- nobody had an act deadline, so there is no 'dueLatest'.
  BarrierEmpty BarrierEmptyFrame {..} -> do
    t <- assertTime val
    case joinStateDue ctx of
      Nothing -> barrierJoined ctx [] t ctx.events Nothing
      Just d  -> readGroupDeadline ctx (Just t) d
  -- EVERY, the barrier: a failing member's anchor, forced. Kept in roll
  -- order; 'barrierFinish' picks the earliest. The failure's stream position
  -- is forced next ('Barrier5c'): it breaks a tie between two failures at
  -- one stamp that two DIFFERENT events revealed (a SHANT barrier, where the
  -- failure is the member's own violating event). Then the member's
  -- deadline, when it had one ('Barrier5b'). Since the anchor became the
  -- deadline for MUST/DO/MAY (§5.2, 2026-09-16) the third key can no
  -- longer separate what the first two tied: two such members with one
  -- anchor have one deadline, and are revealed by one event. It is kept,
  -- and documented as redundant, rather than half-removed.
  Barrier5 BarrierFailStampFrame {..} -> do
    stamp <- assertTime val
    pushCFrame (Barrier5c BarrierFailPosFrame {step, failAt = stamp, timeRef, evsRef, dueRef})
    continueRef posRef
  Barrier5c BarrierFailPosFrame {..} -> do
    pos <- case val of
      ValNumber n -> pure (truncate n)
      v -> internalException $ RuntimeTypeError $
        "expected a NUMBER as a barrier sentinel's stream position but got: " <> prettyLayout v
    case dueRef of
      Nothing -> barrierNext step
        { failures = (step.current, BarrierFailedAt {failAt, failPos = pos, failDue = Nothing, failTimeRef = timeRef, failEvsRef = evsRef, failDueRef = Nothing}) : step.failures }
      Just d -> do
        pushCFrame (Barrier5b BarrierFailDueFrame {step, failAt, failPos = pos, timeRef, evsRef, dueRef = d})
        continueRef d
  Barrier5b BarrierFailDueFrame {..} -> do
    due <- assertTime val
    barrierNext step
      { failures = (step.current, BarrierFailedAt {failAt, failPos, failDue = Just due, failTimeRef = timeRef, failEvsRef = evsRef, failDueRef = Just dueRef}) : step.failures }
  -- BREACH BY e: the party expression, forced. A LIST names each of its
  -- elements (walked one cell per step, like the roll call), ONE declared
  -- failure each, in the list's order and WITH duplicates — @BY LIST a, a@
  -- is two entries (RULED 2026-09-15, spec §6.1: no dedup). The elements
  -- themselves stay thunks; nothing here needs them forced. Anything that is
  -- not a list is the one party. The head of the list is the anchor (a
  -- declared breach carries no time, so the choice is nominal).
  BreachBy BreachByFrame {..} ->
    case val of
      ValCons hd tl -> do
        pushCFrame (BreachBy BreachByFrame {acc = hd : acc, ..})
        continueRef tl
      ValNil -> case reverse acc of
        []       -> userException (UserError (emptyBreachByRefusal clause))
        (p : ps) -> declareBreach site $ ExplicitBreach
          Blame { before = [], anchor = declared p, after = map declared ps, alsoDecisive = [], provisional = False }
      _ | null acc -> declareBreach site (ExplicitBreach (singleBlame (declared partyRef)))
        | otherwise -> internalException $ RuntimeTypeError $
            "expected a LIST of parties after BREACH BY but found: " <> prettyLayout val
    where
      declared p = DeclaredBreach (Just p) mReason Nothing
  -- EVERY, the barrier: the WITHIN on the ONCE line (R-T2), which bounds the
  -- WHOLE (spec §2.2.7.5 point 3) rather than any one act.
  Barrier3 BarrierStateDueFrame {..} -> do
    stateDue <- case val of
      -- a WITHIN that is not known (a section GIVEN with no value): say what
      -- the run waits on, as on the act's own line ('Contract5')
      v | Just ns <- unknownNames v -> stuckOn ns
      v -> assertTime v
    pushCFrame (Barrier4 BarrierArmingFrame {..})
    -- what the state deadline counts from: the EVERY's arming (unanchored,
    -- and OF THE ARMING says the same thing on a join line), or the
    -- instant an OF-expression names. OF THE JOIN and OF THE DEADLINE are
    -- refused on a join line by the checker ('L4.TypeCheck.checkAnchor').
    case joinStateDue ctx of
      Just (MkDeadline _ _ (Just (AnchorAt _ e))) -> continueExpr (joinLineEnv ctx) e
      Just (MkDeadline _ _ (Just a@AnchorJoin{}))     -> unreachableAnchor a
      Just (MkDeadline _ _ (Just a@AnchorDeadline{})) -> unreachableAnchor a
      Just MkBefore{} -> beforeOnJoinLine
      _ -> continueRef ctx.time
  Barrier4 BarrierArmingFrame {..} -> do
    -- the state deadline's origin, forced (see 'Barrier3'): a NUMBER, or a
    -- DATE lowered to its serial ('anchorInstant')
    origin <- case anchorInstant val of
      Right t -> pure t
      -- an anchor that is not known: say what the run waits on
      Left _ | Just ns <- unknownNames val -> stuckOn ns
      Left e -> internalException (RuntimeTypeError e)
    let stateDeadline = origin + stateDue
    case empty of
      Nothing -> onBarrier \ step -> step {within = GroupDeadline stateDeadline}
      Just t
        | t > stateDeadline -> barrierStateMissed ctx [] t stateDeadline t ctx.events
        | otherwise         -> barrierJoined ctx [] t ctx.events (Just stateDeadline)
  RBinOp1 MkRBinOp1 {..}
    -- NOTE: this is weirdly asymmetric because
    -- in case of AND we can never abort earlier but have to instead
    -- wait for the left hand side expression to run to observe
    -- how we'll have to do the blame assignment
    | ValROr <- op
    , ValFulfilled <- val -> do
      -- P2b: the OR's commonest success path. The RBinOp2 arm for a
      -- fulfilled LEFT operand is unreachable because of this short-circuit,
      -- so the step is logged here.
      joinedStep scope env op JoinFulfilled noInstants (Just LeftSide) False
      -- smucclaw/l4-ide#1069: the right alternative is never run, so a
      -- record it would have made is never compared with a read; written the
      -- other way round it would have run first. Hand the check what it can
      -- make, from the ROR's start on ('registerUnrun').
      clock' <- case (clock, args) of
        (Nothing, t : _) -> peekClock t
        _                -> pure clock
      writes <- possibleWrites env rexpr2
      unless (null writes) $
        siblingCheck (registerUnrun scope 1 False outerPath (maybe (StartOf begun) At clock') writes)
      continueBackward ValFulfilled

  RBinOp1 MkRBinOp1 {..} -> do
    -- smucclaw/l4-ide#1069: the right operand runs on side 1 of the
    -- compound's scope, from the compound's own time, which the left operand
    -- has usually forced by now if it was still a thunk when the compound began
    clock' <- case (clock, args) of
      (Nothing, t : _) -> peekClock t
      _                -> pure clock
    hosts <- (.ssHosts) <$> readEvalRef (.siblings)
    restoreSibling ((scope, 1) : outerPath) (maybe (StartOf begun) At clock') hosts

    -- push a frame for when the evaluation of the
    -- second argument has completed
    let appliedTo = case args of
          [_, evs] -> Just (MkSpan clocks evs)
          _        -> Nothing
    pushCFrame $ RBinOp2 MkRBinOp2 {rval1 = val, ..}
    -- pass the arguments to the regulative expression
    pushFrame $ App1Operand args Nothing
    -- R-Q7B: the right operand is handed off like the left one was
    operandHandoff env rexpr2
    maybeEvaluate (operandEnv env) rexpr2

  RBinOp2 MkRBinOp2 {..}
    -- if both obligations have been breached — with ANY mix of breach kinds
    -- (DeadlineMissed / ExplicitBreach) — then the compound is breached:
    -- for RAND because all components must be fulfilled, for ROR because
    -- every alternative has been definitively lost.
    | ValBreached r1 <- shownValue rval1
    , ValBreached r2 <- shownValue val
    -> do
      -- NOTE: a RAND's breach NAMES every failure of both operands (R-T3,
      -- spec §6.1, built 2026-09-15; per-entry detail and no dedup RULED the
      -- same day); an ROR's names only the failures of the operands that
      -- decide it, both on a tie (card S4 of the Semantics Rulings bench,
      -- option C, 2026-12-16, amending R-T3 for ROR; NORM-LOG-SPEC §6.1).
      -- Either is dated along the operand tree (SEESAW, spec §6.1.2,
      -- RULED 2026-10-09): a RAND is lost at the EARLIER of its operands'
      -- effective instants, because the first failure already loses the
      -- conjunction; an ROR at the LATER, because that is when the last
      -- alternative missed its chance. The entries that fix that instant are
      -- the deciding operand's own decisive entries, or both operands' when
      -- the instants are equal ('combineBlame'). Nothing is chosen by
      -- position: swapping the operands decides the same entries, and only
      -- the order of the list — the drafter's — changes. Until 2026-10-09
      -- the operands' REVEALING stamps decided and a tie fell to the left
      -- operand, so one event that revealed two misses reported deadline 5
      -- one way round and 9 the other.
      --
      -- A RAND's failures are the CONCATENATION of both operands', left
      -- operand first, with duplicates: @PARTY alice MUST x RAND PARTY alice
      -- MUST y@ both missed names alice twice, once per way; an ROR's are the
      -- deciding operand's, or the concatenation on a tie. A breach with no BY is
      -- one entry naming nobody.
      let (decider, blame) = combineBlame op (breachBlame r1) (breachBlame r2)
          chosen = breachOf blame
      -- the limit on failures joined into one breach counts what it names
      noteJoin rsite [blame]
      -- P2b: which operand decides the compound's instant (both, on a tie).
      -- The summary names every failure the breach names.
      whenDeonticLog \ _ -> do
        summary <- breachSummary chosen
        joinedStep scope env op (JoinBreached summary) (breachInstants chosen) (Just (case decider of
          LeftDecides  -> LeftSide
          RightDecides -> RightSide
          BothDecide   -> BothSides)) False
      -- card S2: the compound's breach stays provisional while an operand's
      -- was and no event is later than its instant
      let undecided = [ v | (v, r) <- [(rval1, r1), (val, r2)], isProvisional r ]
      chosen' <- provisionalAt (standingAt undecided appliedTo) (not (null undecided)) chosen
      -- card S2 (option A): what either operand still waits on runs on
      continueBackward . heldBeside (ValBreached chosen') =<< leftOpen scope env op rval1 val

  RBinOp2 MkRBinOp2 {..}
    | ValFulfilled <- val
    , ValFulfilled <- rval1
    -> do
      joinedStep scope env op JoinFulfilled noInstants (Just BothSides) False
      continueBackward ValFulfilled

  -- NOTE: note that blame assignment in the case of AND
  -- operators may be wrong if the events are passed out
  -- of order wrt time

  -- AND
  RBinOp2 MkRBinOp2 {..}
    | ValRAnd <- op
    , ValBreached reason <- shownValue rval1
    -- NOTE: the breach is the answer, and the other operand is kept beside
    -- it when it still waits ('heldBeside'). A later event can add that
    -- operand's failure to the breach's list; it can change who is blamed
    -- only while the breach is provisional, which the mark below says (card
    -- S2, option A)
    -> do
      whenDeonticLog \ _ -> do
        summary <- breachSummary reason
        joinedStep scope env op (JoinBreached summary) (breachInstants reason) (Just LeftSide) False
      noteDropped [val] -- Note [What the open count counts]
      -- card S2 (condition 1): with the right operand still open, the breach
      -- is provisional until an event later than its instant
      let undecided = [ v | (v, True) <- [(rval1, isProvisional reason), (val, stillOpen val)] ]
      reason' <- provisionalAt (standingAt undecided appliedTo) (not (null undecided)) reason
      continueBackward . heldBeside (ValBreached reason') =<< leftOpen scope env op rval1 val
  RBinOp2 MkRBinOp2 {..}
    | ValRAnd <- op
    , ValBreached reason <- shownValue val
    -> do
      whenDeonticLog \ _ -> do
        summary <- breachSummary reason
        joinedStep scope env op (JoinBreached summary) (breachInstants reason) (Just RightSide) False
      noteDropped [rval1] -- Note [What the open count counts]
      let undecided = [ v | (v, True) <- [(val, isProvisional reason), (rval1, stillOpen rval1)] ]
      reason' <- provisionalAt (standingAt undecided appliedTo) (not (null undecided)) reason
      continueBackward . heldBeside (ValBreached reason') =<< leftOpen scope env op rval1 val

  -- OR
  RBinOp2 MkRBinOp2 {..}
    | ValROr <- op
    , ValFulfilled <- val
    -> do
      joinedStep scope env op JoinFulfilled noInstants (Just RightSide) False
      noteDropped [rval1] -- Note [What the open count counts]
      continueBackward ValFulfilled
  -- NOTE: unreachable — a fulfilled LEFT operand of an OR never gets past
  -- the RBinOp1 short-circuit above, which is where that step is logged.
  -- Kept so the arms read as the full table.
  RBinOp2 MkRBinOp2 {..}
    | ValROr <- op
    , ValFulfilled <- rval1
    -> do
      joinedStep scope env op JoinFulfilled noInstants (Just LeftSide) False
      noteDropped [val] -- Note [What the open count counts]
      continueBackward ValFulfilled


  -- NOTE: otherwise, we do not have enough information to do
  -- any reduction of the contract clauses and thus have to return
  -- a value that represents the operator applied to each operand
  RBinOp2 MkRBinOp2 {..} -> do
    joinedStep scope env op JoinPending noInstants Nothing False
    -- an ROR run one side after the other keeps a lost side with all that it
    -- still waits on, because within one run it runs such a side to the end
    -- of the events too, and its later failures join the list it prints
    continueBackward =<< leftOpen scope env op rval1 val
  where
    tryNextEvent :: ScrutinizeEvents -> Reference -> Machine Config
    tryNextEvent frame events = do
      pushCFrame (Contract1 frame)
      continueRef events

    -- The closing edge, once the opening instant (if any) is known: what
    -- 'Contract4' did on its own before the window had an opening edge.
    -- @timeW@ is the frame's clock, forced; @openT@ the absolute instant the
    -- window opens, when it has one, and @openAbsolute@ whether it was a
    -- DATE (for the empty window's note). Three shapes of closing edge, plus none:
    --
    --   * an already-evaluated remaining due, relative to the clock;
    --   * the source deadline, met for the first time — the arming point as
    --     far as the deadline is concerned: no event has advanced 'time' yet,
    --     so an anchor is resolved ONCE, here, in the obligation's own
    --     environment and at its arming clock (R-Q7C: "evaluated once at
    --     arming"). After 'Contract5' the due is a relative number and the
    --     anchor is spent. A bare WITHIN beside an AFTER takes the opening
    --     instant as its origin (re-anchor, §5.1.2.2); an anchored one takes
    --     its anchor's; a BEFORE is a DATE and has no origin to add to;
    --   * no closing edge at all: the timing step is skipped, so the clock
    --     is advanced to the event's stamp here, which the timing step would
    --     otherwise have done — and the opening edge, when the act has one
    --     (@AFTER@ alone: a window that opens and never closes), is still
    --     re-relativised to that stamp, so 'Contract10' can see whether the
    --     window has opened.
    scrutinizeDue :: WHNF -> Maybe Rational -> Bool -> ScrutinizeDue -> Machine Config
    scrutinizeDue timeW openT openAbsolute ScrutinizeDue {..} = case due of
      -- the remaining due is relative to the instant the WITHIN runs from:
      -- the window's opening while that is still ahead, the clock otherwise
      -- ('relativeDue'); 'openT' is that opening exactly when it is ahead
      Right due' -> do
        pushCFrame (Contract5 CheckTiming {time = timeW, origin = openT, openT, openAbsolute, dueNow = Nothing, ..})
        continueBackward due'
      Left (Just (MkDeadline _ duration Nothing)) -> do
        pushCFrame (Contract5 CheckTiming {time = timeW, origin = openT, openT, openAbsolute, dueNow = Nothing, ..})
        continueExpr env duration
      Left (Just (MkDeadline _ duration (Just anchor))) -> do
        pushCFrame (Contract4b ScrutinizeAnchor {time = timeW, openT, openAbsolute, ..})
        resolveAnchor env armed anchor
      Left (Just (MkBefore _ instant)) -> do
        pushCFrame (Contract5 CheckTiming {time = timeW, origin = Nothing, openT, openAbsolute, dueNow = Nothing, ..})
        continueExpr env instant
      Left Nothing -> do
        stamp <- assertTime ev'time
        let fixedOpen = if opensOnDateOf openAbsolute fixed opens then openT <|> fixed.fixedOpen else Nothing
        lookAt stamp party PartyWHNF {time = ev'time, opens = relOpening openT stamp opens, fixed = fixed {fixedOpen}, ..}

    -- An event in the obligation's window: is it the act? A member of a barrier
    -- does not ask once the group's own deadline has passed: what is done after
    -- it decides nothing, and its PROVIDED is not worked out ('groupSettle').
    lookAt :: Rational -> MaybeEvaluated -> PartyWHNF -> Machine Config
    lookAt stamp party frame@PartyWHNF {..} = do
      tooLate <- case followup of
        App _ r [] | isSentinel r -> pastGroup stamp
        _                         -> pure False
      if tooLate && Map.null (marksOf 'm' env)
        then do
          newTime <- allocateValue time
          tryNextEvent ScrutinizeEvents {time = newTime, ..} events
        else do
          let later = Contract5c LookAtEvent {party, look = frame, late = tooLate}
          awaitTurn events Act ValNil later (backwardContractFrame ValNil later)

    -- An anchor, put to the machine: an expression is evaluated in the
    -- obligation's environment (a NUMBER on the trace's clock, or a DATE);
    -- the lifecycle positions of the ENCLOSING obligation are read from the
    -- bindings its hand-off made ('bindLifecycle'); THE ARMING with no
    -- enclosing obligation is this obligation's own arming. Shared by both
    -- edges (R-Q7 for the WITHIN, R-X5 for the AFTER).
    resolveAnchor :: Environment -> Reference -> Anchor Resolved -> Machine Config
    resolveAnchor env armed anchor = case anchor of
      AnchorAt _ e     -> continueExpr env e
      AnchorJoin _     -> continueRef =<< lifecycleRef env anchor lifecycleJoinUnique Nothing
      AnchorDeadline _ -> continueRef =<< lifecycleRef env anchor lifecycleDeadlineUnique Nothing
      AnchorArming _   -> continueRef =<< lifecycleRef env anchor lifecycleArmingUnique (Just armed)

    -- Is the opening edge a date, or counted from one?
    opensOnDateOf :: Bool -> Fixed -> MaybeOpened -> Bool
    opensOnDateOf openAbsolute fixed = \ case
      Left (Just (MkOpening _ offset anchor)) -> maybe openAbsolute namesInstant anchor && namesNoLifecycle offset
      _                                  -> isJust fixed.fixedOpen

    -- The opening edge re-relativised to an event's stamp, for the frames
    -- after 'Contract5' and for the residual: what is still to run until the
    -- window opens while it has not, nothing once it has. An act with no
    -- opening edge keeps its @Left Nothing@.
    relOpening :: Maybe Rational -> Rational -> MaybeOpened -> MaybeOpened
    relOpening openT stamp opens = case openT of
      Nothing   -> opens
      Just open
        | open > stamp -> Right (Just (ValNumber (open - stamp)))
        | otherwise    -> Right Nothing

    -- The instant a remaining due is measured from: the window's opening
    -- while that is still ahead of the stamp, the stamp otherwise.
    relativeDue :: Maybe Rational -> Rational -> Rational
    relativeDue openT stamp = maybe stamp (max stamp) openT

    -- 'Contract4o' carries the same fields as 'Contract4' plus the opening's
    -- anchor; hand the deadline scrutiny the frame it expects.
    dueFrameOfOpening :: ScrutinizeOpening -> ScrutinizeDue
    dueFrameOfOpening ScrutinizeOpening {..} = ScrutinizeDue {time = armed, ..}

    pushCFrame = pushFrame . ContractFrame

    -- P2b: the branch a pending 'Expired' step was routed to.
    expiredBranch :: StepOutcome -> Maybe DS.Branch
    expiredBranch (Expired b _) = Just b
    expiredBranch _             = Nothing

    -- M4 party-threading hinge: set the acting party for the DURATION of the
    -- HENCE/LEST body, so a RECORD fired inside it routes to that party's own
    -- ledger and stamps its provenance. Because the CEK machine is trampolined
    -- (the followup is forced later by 'runConfig', not inline here), a plain
    -- monadic bracket would restore the party BEFORE the followup runs. So we
    -- use the SAME save/restore-FRAME idiom as 'EvalAsOfSystemTime': capture the
    -- enclosing party, set the new one, and push 'RestoreCurrentParty' FIRST (so
    -- it is processed LAST — after the followup and its App1 continuation have
    -- fully evaluated). The party goes over as it is: whose ledger that is gets
    -- worked out by the first read or write that needs it ('keyParty'). A nested
    -- obligation's own followup re-sets and re-restores the party around its body.
    --
    -- The obligation's 'Lifecycle' is bound into the continuation's
    -- environment here ('bindLifecycle'), which is what an anchored
    -- @WITHIN … OF THE JOIN \/ THE DEADLINE \/ THE ARMING@ inside it reads
    -- (R-Q7B). An @A AND B@ continuation captures this environment for
    -- both operand EXPRESSIONS, so an operand written inline sees the one
    -- obligation whose hand-off this is; an operand that turns out to be a
    -- value built elsewhere is handed off again, with this same lifecycle,
    -- when the compound is applied ('operandHandoff').
    --
    -- A barrier's SENTINEL ('barrierMember') is the one continuation that
    -- takes two further arguments — the stream position of the hand-off and,
    -- when the member has one, its absolute deadline (see the paragraph below
    -- and 'sentinelArgs') — so that the barrier learns both without a second
    -- pass ('memberDone'). A sentinel is recognised by its unique ('isSentinel');
    -- every other continuation is applied to @[time, events]@ exactly as before.
    --
    -- The binding is made twice, on purpose. Into the environment the
    -- followup EXPRESSION is evaluated in, so an obligation written inline
    -- (or under a RECORD's HENCE, which forwards without a hand-off of its
    -- own) captures it; and again into the VALUE that expression produced,
    -- by the 'Handoff' frame, so a continuation that arrived as a value — a
    -- @GIVEN k IS A DEONTIC …@ parameter, a @WHERE@ local, a top-level rule
    -- named here — anchors to the obligation it is attached to now, not to
    -- whatever its closure captured when it was built. The type checker only
    -- ever sees where an anchor is WRITTEN, which is why it refuses THE JOIN
    -- and THE DEADLINE at the top level: a value's anchor is resolved here.
    --
    -- A barrier sentinel ('isSentinel') is handed two more things after the
    -- @[time, events]@ every continuation receives: the stream position of
    -- the event this hand-off happened at ('seen' — what a barrier orders
    -- same-stamp failures by), and the obligation's absolute deadline when
    -- it had one (what @OF THE DEADLINE@ in the barrier's @LEST@ names).
    -- See 'sentinelArgs'.
    continueWithFollowup :: Maybe WHNF -> Lifecycle -> Environment -> RExpr -> Reference -> Reference -> Int -> Machine Config
    continueWithFollowup mParty lifecycle0 env followup0 events time seen = do
      unread <- if asksNobody followup0 then pure Nothing else unreadPart (toList mParty) lifecycle0.standing
      case unread of
        Just part -> do
          pushFrame (ContractFrame (Settle MkSettle {party = mParty, lifecycle = lifecycle0, env, followup = followup0, events, time, seen}))
          continueRef part
        Nothing -> partyKnown mParty lifecycle0 env followup0 events time seen

    partyKnown :: Maybe WHNF -> Lifecycle -> Environment -> RExpr -> Reference -> Reference -> Int -> Machine Config
    partyKnown mParty lifecycle0 env followup0 events time seen = do
      standing <- if asksNobody followup0 then pure lifecycle0.standing {stepping = Nothing} else settled (toList mParty) lifecycle0.standing
      followup <- unlessDead standing time followup0
      let lifecycle = lifecycle0 {standing}
      -- smucclaw/l4-ide#1075: every hand-off closes the obligation that
      -- makes it; whatever the continuation arms is counted when it arms
      noteClose
      mOriginal <- getCurrentParty
      putCurrentParty mParty
      -- smucclaw/l4-ide#1069: a RECORD or RECALL in the continuation is made
      -- at the hand-off's clock (the act's stamp under HENCE, the missed
      -- deadline under LEST)
      noteClock time
      pushFrame (RestoreCurrentParty mOriginal False)
      args <- case followup of
        App _ r [] | isSentinel r -> do
          posRef <- allocateValue (ValNumber (fromIntegral seen))
          pure ([time, events, posRef] <> maybeToList lifecycle.deadline)
        _ -> pure [time, events]
      let next = bindLifecycle lifecycle env
      case followup of
        _ | Just follows <- endsPart followup -> closePart next follows time events ByAct
          | Just (_, follows) <- countKind followup -> do
              day <- peekClock time
              closePart next follows time events (maybe ByAct ByDay day)
          | isLate followup -> do
              at <- peekClock time
              inst <- instantRenderer
              tellNote ("The withdrawal" <> foldMap (\ t -> " at " <> inst t) at <> " came after the time for it was over, so it does nothing.")
              continueBackward ValFulfilled
        _ -> do
          when (isNotice followup) (noteUnseenSide time)
          pushFrame (App1 args Nothing)
          pushCFrame (Handoff NextStep (Just lifecycle))
          continueExpr next followup

    -- the obligation's absolute deadline at hand-off, if it has one: after
    -- 'Contract5' the due is the REMAINING due relative to 'time', so the
    -- absolute deadline is their sum (the invariant 'Contract5' keeps)
    absoluteDeadline :: WHNF -> MaybeEvaluated' (Maybe (Deadline Resolved)) -> Machine (Maybe Reference)
    absoluteDeadline time due = case due of
      Right (ValNumber remaining) -> do
        t <- assertTime time
        Just <$> allocateValue (ValNumber (t + remaining))
      _ -> pure Nothing

    -- an event's time can be the action of a WAITUNTIL, where the event was
    -- built from one
    assertTime = \ case
      ValNumber i -> pure i
      v -> typeMismatch [v] "a NUMBER" $
        "expected a NUMBER but got: " <> prettyLayout v

maybeEvaluate :: Environment -> MaybeEvaluated -> Machine Config
maybeEvaluate env = either (continueExpr env) continueBackward

-- * EVERY: running a quantified obligation
--
-- $every
--
-- EVERY-EACH-QUANTIFIER-SPEC phase 2. The shape of the implementation is
-- forced by one fact about the language: a quantified obligation ranges over
-- a party type that is usually OPEN. @Tenant HAS name IS A STRING@ has one
-- constructor and infinitely many values, so "every tenant" is not something
-- the machine can enumerate. The spec says so itself (§2.2.7.5 point 5: the
-- pattern form "ranges over an open type and needs §2.1's @WHO member_of …@
-- filter"), and every runnable example in the spec and on the doc page draws
-- its cast from a list.
--
-- So: the CAST comes from the ROLL, and the roll comes from the filter. A
-- @WHO@ condition with an @elem <variable> <list>@ conjunct names the list to
-- draw from; the whole condition then narrows it, and the cast constructor
-- narrows it again. Without such a conjunct there is nothing to call the roll
-- from and evaluation refuses, naming the fix ('rollCallRefusal') — the same
-- move the language makes for a non-exhaustive @CONSIDER@ or a continuation
-- with no join line: decline to guess.

-- | The FALLBACK for a quantifier that names no roll outright: the first
-- @elem v xs@ conjunct of the @WHO@ filter, read left to right through @AND@.
-- Returns @xs@.
--
-- Consulted only when there is no @IN@ clause (§11.0.2, 2026-09-08). @IN@ is
-- the spelling to reach for; this one is kept because it is what the corpus
-- and the published examples were written against, and because an
-- @elem v xs@ conjunct is a perfectly good FILTER in its own right, so
-- reading a roll out of it costs nothing when no roll was written.
--
-- DEPRECATED as a spelling, 2026-09-08 (§13.5), and note what that does and
-- does not mean for this function. It is NOT scheduled for removal, and there
-- is deliberately NO warning: the recognition happens here, in the evaluator,
-- and 'L4.EvaluateLazy.Machine' imports 'L4.TypeCheck' rather than the other
-- way round, so a check-time warning would mean moving this function across a
-- module boundary or keeping one rule in two phases. The corpus was migrated
-- instead (§13.5), and what still exercises this path is
-- @jl4\/examples\/ok\/every\/run-roll.l4@, which exists for that purpose --
-- including its @circular@ rule, whose run-time refusal has no @IN@
-- counterpart because an @IN@ roll naming the member is caught at check time.
-- If you are here to delete this, read §13.5 first: it says what a removal
-- would need, and a warning is the first step, not this.
--
-- Matched by SPELLING — the function must be called @elem@ — which is the
-- device the parser already uses for @EACH@ in @UPON EACH@ and for @TIMEZONE@.
-- A user-defined two-argument @elem@ that shadows the prelude's would be taken
-- as the roll; that sharp edge is stated on doc\/reference\/regulative\/EVERY.md,
-- and is one of the reasons @IN@ exists.
quantifierRoll :: Resolved -> Expr Resolved -> Maybe (Expr Resolved)
quantifierRoll v = go
  where
    go :: Expr Resolved -> Maybe (Expr Resolved)
    go = \ case
      -- The surface 'And' node does not survive type checking: 'inferExpr''
      -- rewrites @a AND b@ to an application of the overloadable @AND@
      -- function ('L4.TypeCheck.desugarBinOpToFunction'), so the resolved
      -- filter of @WHO elem t tenants AND NOT (t EQUALS carol)@ is an 'App'.
      -- Both shapes are matched: the surface one costs nothing and stops this
      -- from silently regressing if an unchecked tree ever reaches here.
      And _ e1 e2 -> either' (go e1) (go e2)
      App _ f [e1, e2]
        -- @AND@'s builtin is spelled @__AND__@ internally
        -- ('L4.TypeCheck.Environment': @"and" `rename` "__AND__"@); matching by
        -- that name rather than by 'andUnique' also catches the set-valued
        -- overload, which cannot occur in a BOOLEAN filter but costs nothing.
        | nameToText (TypeCheck.getName f) == "__AND__" -> either' (go e1) (go e2)
      App _ f [Var _ x, xs]
        | nameToText (TypeCheck.getName f) == "elem"
        , x `sameResolved` v -> Just xs
      _ -> Nothing

    either' :: Maybe a -> Maybe a -> Maybe a
    either' (Just r) _ = Just r
    either' Nothing  r = r

-- | What the machine says when an @EVERY@ has no roll to call.
rollCallRefusal :: Text
rollCallRefusal = Text.unwords
  [ "EVERY has nothing to draw its cast from. Running a quantified obligation"
  , "needs a list of the parties it ranges over, because a party type is"
  , "normally open: `Tenant HAS name IS A STRING` has infinitely many values."
  , "Name the list with IN, as `EVERY Tenant t IN tenants MUST ...`,"
  , "with `tenants` a LIST of the party type."
  , "(The older `EVERY Tenant t WHO elem t tenants` spelling is DEPRECATED"
  , "and still runs, but IN says the roll outright and is checked earlier.)"
  , "(EVERY-EACH-QUANTIFIER-SPEC sections 11.0.2 and 2.2.7.5 point 5;"
  , "doc/reference/regulative/EVERY.md.)"
  ]

-- | What the machine says when an INFERRED roll would have to know its own
-- answer. An @IN@ roll cannot get here: it is checked with the member out of
-- scope ('L4.TypeCheck.checkDeonton'), so the circular case is a check-time
-- error there. The filter genuinely does bind the member, so the same trick is
-- not available for the inferred form.
circularRollRefusal :: Text
circularRollRefusal = Text.unwords
  [ "EVERY's roll cannot mention the member it is drawing. The list after"
  , "`elem` is read once, before there is any member to speak of, so it may"
  , "not depend on one. Say the roll outright with IN -"
  , "`EVERY Tenant t IN tenants` - which also moves you off the DEPRECATED"
  , "`WHO elem` spelling that is the only way to reach this message. To"
  , "narrow the group by something about each member, put that in a WHO"
  , "condition, where the member IS in scope -"
  , "`EVERY Tenant t IN tenants WHO isAdult t`."
  ]

-- | Arm a quantified obligation: start the roll call.
--
-- The roll comes from the @IN@ clause when one is written (§11.0.2), and
-- otherwise from an @elem@ conjunct of the @WHO@ filter ('quantifierRoll',
-- §11.0). When BOTH are present the @IN@ clause wins and the @elem@ conjunct
-- keeps its ordinary job of narrowing: it is still evaluated per candidate,
-- like every other part of the filter, so the cast is the members of the @IN@
-- list that satisfy the whole filter, in the @IN@ list's order.
startRollCall :: Environment -> Deonton Resolved -> Reference -> Reference -> Machine Config
startRollCall env deonton time events =
  case deonton.subject of
    Party{} -> internalException $ RuntimeTypeError
      "a PARTY obligation reached the quantifier's roll call"
    Every _ cast var roll mFilt -> do
      -- P2b: arming is the join's own entry into its site.
      norm <- armJoinKey Nothing env deonton
      -- WHO and WHOSE are one filter to the machine: the checker has already
      -- rewritten a WHOSE operand's first word into @v's field@ (§13.6), so
      -- what runs here is a Boolean expression either way.
      let filt = filterExpr <$> mFilt
          ctx = MkQuantCtx {deonton, var, cast, roll, filt, env, time, events, norm}
      case maybe (filt >>= quantifierRoll var) Just roll of
        Nothing -> userException (UserError rollCallRefusal)
        -- The roll is read BEFORE any member exists, so it cannot depend on
        -- one. An IN roll is rejected for that at CHECK time; an inferred one
        -- cannot be — @WHO elem t (peersOf t)@ type-checks, because the
        -- variable is in scope throughout the filter — and would otherwise
        -- reach the evaluator as an unbound name, i.e. as "please report this
        -- as a bug".
        Just rollExpr
          | any (sameResolved var) rollExpr -> userException (UserError circularRollRefusal)
          | otherwise -> do
              pushFrame (ContractFrame (QuantRoll QuantRollFrame {ctx, acc = []}))
              continueExpr env rollExpr

-- | Continue the roll call with the rest of the roll.
quantNext :: QuantRollFrame -> Reference -> Machine Config
quantNext frame rest = do
  pushFrame (ContractFrame (QuantRoll frame))
  continueRef rest

-- | The roll has been called; build the family. Which family depends on the
-- join line (spec §2.4, R-Q1):
--
--   * no join line at all — and so, the checker having refused a bare
--     continuation, no HENCE and no LEST: the plain distributive obligation
--     (§3.3), one per member, interleaved;
--   * @UPON EACH@ — the fork (§3.2): each member carries its own copy of the
--     continuation, with the member variable bound to itself;
--   * @ONCE ALL HAVE@ — the barrier (§3.1): the continuation belongs to the
--     JOIN, not to any member, and fires once.
assembleQuantified :: QuantCtx -> [CastMember] -> Machine Config
assembleQuantified ctx members =
  case ctx.deonton.join of
    Nothing                      -> registerCast ctx Distributive members >> runQuantifiedFold ctx members memberDue
    Just JoinUpon{}              -> registerCast ctx Fork members >> runQuantifiedFold ctx members memberDue
    Just (JoinOnce _ threshold@AllHave{} _)
      -- A barrier's HENCE and LEST belong to the JOIN, not to a member (spec
      -- §3.1 writes them @shared_h@ / @shared_l@), so there is no member for
      -- the variable to denote. The type checker binds it throughout the rule
      -- — right for a fork, where each member carries its own copy — so this
      -- is caught here rather than at check time, and named rather than
      -- crashed on.
      | any (mentionsVar ctx.var) (catMaybes [ctx.deonton.hence, ctx.deonton.lest])
      -> userException (UserError (sharedContinuationRefusal ctx.var))
      | otherwise -> registerCast ctx (Barrier threshold) members >> startBarrier ctx members memberDue
  where
    -- The act's own WITHIN bounds each performance; the join's bounds the
    -- whole (R-T2). When only the join carries one it has to bound the acts
    -- too, or no member would ever expire and the rule could never fail —
    -- and that holds for a FORK as much as for a barrier, which is why this
    -- reads 'joinDue' (either join) and not 'joinStateDue' (the ONCE line
    -- only). When BOTH are present the act's governs each member, and a
    -- BARRIER additionally checks the state deadline at the join
    -- ('Barrier3'); a fork has no join event to check, so there the act's
    -- deadline is the only one enforced — a phase-2 limit, on the doc page
    -- and in the spec.
    --
    -- A demoted join-line deadline keeps its join-line meaning: OF THE
    -- ARMING on it is the EVERY's arming ('memberObligation' binds it), not
    -- the arming of whatever obligation the EVERY is nested in.
    memberDue = case ctx.deonton.due of
      Just d  -> MemberDue d
      Nothing -> maybe NoMemberDue DemotedJoinDue (joinDue ctx)

-- | Where a member's deadline comes from ('assembleQuantified').
data MemberDue
  = NoMemberDue
  | MemberDue (Deadline Resolved)         -- ^ the act's own WITHIN
  | DemotedJoinDue (Deadline Resolved)    -- ^ the join line's WITHIN, bounding each act because the act has none

-- | The deadline a member obligation is built with.
--
-- A demoted join-line @WITHIN@ bounds the whole from the EVERY's arming
-- (R-T2), whatever the act line says; so when the act has an @AFTER@
-- (§5.1.2, 2026-09-16), the bare join-line duration is handed to the member
-- anchored @OF THE ARMING@ explicitly — which 'memberEnv' binds to the
-- EVERY's arming — rather than as a bare @WITHIN@, which beside an @AFTER@
-- would count from the instant the member's window opened (re-anchor,
-- §5.1.2.2). Without an @AFTER@ the two readings coincide and the deadline
-- is handed over as written, so no residual of an older program prints
-- differently.
memberDueExpr :: Maybe (Opening Resolved) -> MemberDue -> Maybe (Deadline Resolved)
memberDueExpr mopen = \ case
  NoMemberDue      -> Nothing
  MemberDue d      -> Just d
  -- the anchor carries 'emptyAnno', and nothing a drafter writes does: that
  -- is how 'emptyWindowNote' knows not to tell them to drop it
  DemotedJoinDue (MkDeadline a d Nothing)
    | isJust mopen -> Just (MkDeadline a d (Just (AnchorArming emptyAnno)))
  DemotedJoinDue d -> Just d

-- | A member's environment: the EVERY's, with the member variable bound —
-- and, when the member's deadline is the join line's demoted one, with THE
-- ARMING bound to the EVERY's arming, which is what that anchor means on a
-- join line whatever the EVERY is nested in.
memberEnv :: QuantCtx -> MemberDue -> Reference -> Environment
memberEnv ctx mdue mref =
  demoted (Map.insert (getUnique ctx.var) mref ctx.env)
  where
    demoted = case mdue of
      DemotedJoinDue _ -> Map.insert lifecycleArmingUnique ctx.time
      _                -> id

-- | The environment a join line's own @WITHIN@ (its duration, and an
-- anchor written as an expression) is evaluated in: the EVERY's, with THE
-- ARMING bound to the EVERY's own arming — what a bare @OF THE ARMING@ on
-- that line already means ('Barrier3', 'memberEnv') — so that
-- @OF (THE ARMING PLUS 2)@ and @OF THE ARMING@ name the same instant
-- however deep the EVERY is nested. THE JOIN and THE DEADLINE are deleted:
-- that @WITHIN@ is what defines both, so an outer obligation's must not
-- show through (refusal 3; the checker refuses a noun WRITTEN there,
-- 'L4.TypeCheck.checkLifecycle'). A value built elsewhere keeps the
-- environment it closed over. Overriding an outer arming here, rather
-- than binding it only where absent, is assumed, not ruled (2026-10-24).
joinLineEnv :: QuantCtx -> Environment
joinLineEnv ctx =
  Map.insert lifecycleArmingUnique ctx.time
    . Map.delete lifecycleJoinUnique
    . Map.delete lifecycleDeadlineUnique
    $ ctx.env

-- | Does this expression name the quantifier's member variable anywhere?
mentionsVar :: Resolved -> Expr Resolved -> Bool
mentionsVar v = any (sameResolved v)

-- | What the machine says when a barrier's shared continuation names a member.
sharedContinuationRefusal :: Resolved -> Text
sharedContinuationRefusal v = Text.unwords
  [ "A barrier's HENCE and LEST belong to the join, not to any one member, so"
  , "they cannot name"
  , "`" <> nameToText (TypeCheck.getName v) <> "`:"
  , "`ONCE ALL HAVE` fires once, after everybody has acted, and there is no"
  , "member for the name to stand for. Either write the continuation without"
  , "it, or use the fork, `UPON EACH`, which fires once per member and does"
  , "bind the member inside it."
  ]

-- | The @WITHIN@ on EITHER join line, if there is one.
joinDue :: QuantCtx -> Maybe (Deadline Resolved)
joinDue ctx = case ctx.deonton.join of
  Just (JoinOnce _ _ d) -> d
  Just (JoinUpon _ _ d) -> d
  Nothing               -> Nothing

-- | The @WITHIN@ on a @ONCE@ line specifically: the deadline on the joined
-- STATE (R-T2), which only the barrier has an event to check against.
joinStateDue :: QuantCtx -> Maybe (Deadline Resolved)
joinStateDue ctx = joinStateDue' ctx.deonton

joinStateDue' :: Deonton Resolved -> Maybe (Deadline Resolved)
joinStateDue' rule = case rule.join of
  Just (JoinOnce _ _ d) -> d
  _                     -> Nothing

-- | One member's obligation: the member variable bound to it, the member
-- itself as the obligation's party (already forced by the roll call, so
-- 'Contract6' has nothing to evaluate).
memberObligation :: QuantCtx -> RExpr -> Maybe RExpr -> MemberDue -> CastMember -> WHNF
memberObligation ctx hence lest mdue (mref, mval) =
  ValObligation
    (memberEnv ctx mdue mref)
    (Right mval) ctx.deonton.action (Left ctx.deonton.opens) (Left (memberDueExpr ctx.deonton.opens mdue)) hence lest

-- | @A AND B AND C@, right-nested, as the source-level 'RAnd' would build it.
randFoldWHNF :: Environment -> WHNF -> [WHNF] -> WHNF
randFoldWHNF _   o []       = o
randFoldWHNF env o (x : xs) = ValROp env ValRAnd (Right o) (Right (randFoldWHNF env x xs))

-- | The distributive fold: the members run in parallel over the same event
-- stream, which is what @RAND@ already means (spec §3.3, §3.2). Under a fork
-- each member carries the continuation, with the member variable bound.
--
-- An EMPTY cast is fulfilled: nobody is bound, so nothing is owed. (§10.3
-- would have this warn; a warning is not built.)
runQuantifiedFold :: QuantCtx -> [CastMember] -> MemberDue -> Machine Config
runQuantifiedFold ctx members mdue =
  -- each member's obligation is one party's, so a plain @LEST BREACH@ is read
  -- as no @LEST@ here too ('singlePartyLest', smucclaw/l4-ide#1141)
  case map (memberObligation ctx (fromMaybe fulfilExpr ctx.deonton.hence) (singlePartyLest ctx.deonton.action.modal ctx.deonton.lest) mdue) members of
    []       -> continueBackward ValFulfilled
    (o : os) -> do
      pushFrame (App1 [ctx.time, ctx.events] Nothing)
      continueBackward (randFoldWHNF ctx.env o os)

-- | One member of a BARRIER. One difference from 'memberObligation': both
-- continuation slots hold SENTINELS rather than the drafter's expressions —
-- the checkpoint in the HENCE, and (when the barrier has a LEST) the
-- failpoint in the LEST. Each reports back to the barrier, carrying the
-- anchor and the residual stream the machine computed. See 'memberDone' for
-- why the real LEST is never handed to a member.
--
-- Each sentinel is a constructor minted with 'defSentinel', which is what
-- lets the member's hand-off recognise it and pass it the hand-off's stream
-- position and the member's absolute deadline as further arguments (see
-- 'continueWithFollowup') — how the barrier learns where in the stream a
-- member failed, and the deadline it met or missed, without a second pass.
barrierMember
  :: QuantCtx -> Resolved -> Reference -> Maybe (Resolved, Reference)
  -> MemberDue -> CastMember -> WHNF
barrierMember ctx cp cpRef mfail mdue (mref, mval) =
  ValObligation env' (Right mval) ctx.deonton.action (Left ctx.deonton.opens) (Left (memberDueExpr ctx.deonton.opens mdue))
    (Var emptyAnno cp)
    (fmap (\ (fp, _) -> Var emptyAnno fp) mfail)
  where
    env' =
      Map.insert (getUnique cp) cpRef
      $ maybe id (\ (fp, fpRef) -> Map.insert (getUnique fp) fpRef) mfail
      $ memberEnv ctx mdue mref

-- | The arguments a barrier sentinel reports: the anchor and the residual
-- stream every continuation receives, then the stream position of the event
-- the hand-off happened at, then the member's absolute deadline when it had
-- one. See 'barrierMember' and 'continueWithFollowup'.
--
-- For a MUST\/DO\/MAY member's failure the first and the fourth are the SAME
-- reference (§5.2: the LEST's clock is the missed deadline, and 'Contract5'
-- hands one 'deadlineR' as both). That is deliberate, not a duplicate to
-- fold away: the fourth argument is what OF THE DEADLINE reads and exists
-- for the checkpoint and the SHANT failure too, where it differs from the
-- first.
sentinelArgs :: [Reference] -> Maybe (Maybe Reference, Reference, Reference, Reference)
sentinelArgs = \ case
  [tRef, evRef, pRef]       -> Just (Nothing, pRef, tRef, evRef)
  [tRef, evRef, pRef, dRef] -> Just (Just dRef, pRef, tRef, evRef)
  _                         -> Nothing

-- | Mint a barrier sentinel: a fresh constructor whose unique is of sort
-- @s@, used nowhere else, so 'isSentinel' can tell it from every other name.
defSentinel :: Name -> Machine Resolved
defSentinel n = do
  u <- newUnique
  pure (Def u { sort = 's' } n)

-- | Is this a barrier sentinel ('defSentinel')?
isSentinel :: Resolved -> Bool
isSentinel r = (getUnique r).sort == 's'

-- | The names of the barrier's two sentinels, as a member's residual prints
-- them (@HENCE `the join` LEST `the join fails`@). They are minted fresh per
-- barrier ('startBarrier'), so the NAME is the only thing a reader of a
-- residual can recognise them by; "L4.Lts.Marking" does exactly that.
joinCheckpointName, joinFailpointName :: Text
joinCheckpointName = "the join"
joinFailpointName  = "the join fails"

-- | Arm the barrier. The checkpoint is a FRESH constructor, minted here and
-- bound into each member's environment: applied to the @[time, events]@ that
-- every continuation receives, it yields @ValConstructor cp [time, events]@,
-- which reports both that the member completed and when.
--
-- An empty cast fires the HENCE at once: "all zero of them have acted" is
-- vacuously true.
startBarrier :: QuantCtx -> [CastMember] -> MemberDue -> Machine Config
startBarrier ctx members mdue = do
  -- Both names are user-visible: a member that has not yet acted when the
  -- event stream runs out is printed as a residual obligation carrying these
  -- sentinels in its HENCE and LEST, so they have to read as English there.
  cp <- defSentinel (MkName emptyAnno (NormalName joinCheckpointName))
  cpRef <- allocateValue (ValUnappliedConstructor cp)
  mfail <- for ctx.deonton.lest \ _ -> do
    fp <- defSentinel (MkName emptyAnno (NormalName joinFailpointName))
    fpRef <- allocateValue (ValUnappliedConstructor fp)
    pure (fp, fpRef)
  -- no address from the supply for these ('instantCarrier')
  let unread env e = carrierOf (Unevaluated Set.empty e env)
  ofGroup <- case joinStateDue ctx of
    Just (MkDeadline _ duration anchor) -> do
      within <- unread (joinLineEnv ctx) duration
      from <- case anchor of
        Just (AnchorAt _ e) -> Just <$> unread (joinLineEnv ctx) e
        _                   -> pure Nothing
      pure (Map.insert lifecycleGroupWithinUnique within . maybe id (Map.insert lifecycleGroupFromUnique) from)
    _ -> pure id
  let carrying = \ case
        ValObligation env party act opens due hence lest -> ValObligation (ofGroup env) party act opens due hence lest
        v -> v
  case map (carrying . barrierMember ctx cp cpRef mfail mdue) members of
    -- an empty cast is joined at its arming: the join fires there, through
    -- the ONCE line's WITHIN when it has one ('BarrierEmpty', 'barrierJoined')
    []       -> do
      pushFrame (ContractFrame (BarrierEmpty BarrierEmptyFrame {ctx}))
      continueRef ctx.time
    armed    -> do
      -- the members run in step (Note [Operands in step]). They need no scope
      -- of their own in the sibling-read check, only a number for their gates
      sref <- asks (.siblings)
      gate <- liftIO (atomicModifyIORef' sref \ st -> (st {ssNext = st.ssNext + 1}, st.ssNext))
      dyn0 <- captureDyn
      lockstepNext MkLockstepFrame
        { lsGate = gate, lsScope = gate, lsOp = ValRAnd, lsAlts = [], lsEnv = ctx.env, lsSite = rangeOf ctx.deonton
        , lsTime = ctx.time, lsClocks = [ctx.time], lsType = Nothing
        , lsStream = ctx.events, lsSlots = Seq.fromList (map (SlotPending . Right) armed)
        , lsRunning = Nothing, lsRound = [0 .. length armed - 1], lsCell = Nothing, lsTurn = Nothing, lsAsking = Nothing, lsReached = Nothing, lsLeave = Nothing, lsTaken = 0, lsHead = Nothing
        , lsBase = dyn0, lsEvents = ctx.events, lsDropped = [], lsHeld = [], lsTelling = Nothing, lsAsked = Nothing, lsClosing = Nothing, lsOver = False
        , lsGroup = Just BarrierStepFrame
            { ctx, checkpoint = cp, failpoint = fmap fst mfail
            , current = 0, tLast = Nothing, roster = armed, doneBy = [], dueLatest = Nothing, failures = [], lapsed = False, before = 0
            , within = maybe NoGroupDeadline (const GroupDeadlineUnread) (joinStateDue ctx) }
        , lsRest = Nothing, lsAllLost = False }

-- | A member of a barrier has finished: read its result, which is one of its
-- two sentinels, a breach, a lapsed permission, or, when the events have
-- ended, what it still waits on.
memberDone :: LockstepFrame -> BarrierStepFrame -> WHNF -> Machine Config
memberDone ls step val = case val of
  ValConstructor n args
    | n `sameResolved` step.checkpoint
    , Just (dueRef, _, tRef, evsRef) <- sentinelArgs args -> do
        reading ValFulfilled (Barrier2 BarrierStampFrame {step, seen = ls.lsTaken, evsRef, dueRef})
        continueRef tRef
  -- The failure sentinel carries the anchor and the residual stream the
  -- machine computed for this member's miss, which is exactly what the
  -- barrier's LEST needs — so it runs ONCE, at the end of the round
  -- ('groupSettle'), anchored at the EARLIEST failure, and no member is ever
  -- applied to the stream a second time. The anchor is forced here so the
  -- failures can be ordered; it is R-Q5's failure time as 'Contract5' and
  -- 'Contract10' compute it for a single obligation — the member's missed
  -- deadline for MUST/DO/MAY (§5.2), its violating event's stamp for SHANT.
  -- The sentinel also carries the stream position of the event that revealed
  -- the miss (its third argument; forced next, 'Barrier5c') and the member's
  -- deadline (its fourth, when it had one; 'Barrier5b'), which is what OF THE
  -- DEADLINE in the LEST names (R-Q7B): kept beside the anchor, so the LEST
  -- is handed the deadline of the member whose failure anchors it — for
  -- MUST/DO/MAY the very same reference as the anchor.
  ValConstructor n args
    | Just fp <- step.failpoint, n `sameResolved` fp
    , Just (dueRef, posRef, timeRef, evsRef) <- sentinelArgs args -> do
        reading val (Barrier5 BarrierFailStampFrame {step, timeRef, evsRef, posRef, dueRef})
        continueRef timeRef
  -- Still waiting, at the end of the events: the RESIDUAL, whose deadline has
  -- been decremented by the time that has passed.
  ValObligation{} -> next step
  ValROp{}        -> next step
  -- A member's own breach, under a barrier with no LEST (so no sentinel was
  -- minted). The others run on, so that the verdict can name EVERY member
  -- that failed (R-T3, spec §6.1).
  ValBreached failReason -> next step {failures = (step.current, BarrierBreached {failReason}) : step.failures}
  -- A MAY member whose permission expired under a barrier with no LEST:
  -- nothing was owed, so nothing is breached, but the join cannot fire.
  ValFulfilled    -> next step {lapsed = True}
  -- Every terminal a member can reach is named above; anything else is a
  -- machine bug, and is loud (P2b) rather than returned as the verdict.
  other -> internalException $ RuntimeTypeError $
    "unexpected barrier member value: " <> prettyLayout other
  where
    done v = ls {lsSlots = setSlot step.current (SlotDone v) ls.lsSlots}
    next step' = lockstepNext (done val) {lsGroup = Just step'}
    reading v frame = pushFrame (Lockstep (done v)) >> pushFrame (ContractFrame frame)

-- | The instants in a member's sentinel have been read: go on with the round.
-- The barrier's frame lies under the ones that read them ('memberDone').
barrierNext :: BarrierStepFrame -> Machine Config
barrierNext step = onBarrier (const step)

-- | Go on with the barrier whose frame is the next one on the stack.
onBarrier :: (BarrierStepFrame -> BarrierStepFrame) -> Machine Config
onBarrier f = withPoppedFrame \ case
  Just (Lockstep ls) | Just step <- ls.lsGroup -> lockstepNext ls {lsGroup = Just (f step)}
  _ -> internalException $ RuntimeTypeError "a barrier's member was read outside its barrier"

-- | Asked by a member that is taking an event: has the deadline on its
-- barrier's @ONCE@ line passed? The barrier is the nearest compound that is
-- running.
pastGroup :: Rational -> Machine Bool
pastGroup stamp = runningCompound >>= \ case
  Just ls | Just step <- ls.lsGroup, GroupDeadline d <- step.within -> (stamp >) . fst <$> groupEnds step d
  _                                                                 -> pure False

-- | A barrier whose own deadline is @d@: the last instant at which something can
-- still be in time, and when the barrier fails if it is not done by then. Both
-- are @d@, unless it was entered later. Then it fails when it was entered, as an
-- obligation does, and nothing is in time; but a prohibition whose window was
-- over when it was entered is kept then, so for a group of them that instant is
-- in time.
groupEnds :: BarrierStepFrame -> Rational -> Eval (Rational, Rational)
groupEnds step d = do
  at <- maybe d (max d) <$> peekClock step.ctx.time
  pure (if step.ctx.deonton.action.modal == DMustNot then at else d, at)

-- | Every member has taken the event: does it decide the barrier?
--
-- The barrier fails at the first of its members' failures, or at the deadline
-- on its @ONCE@ line, whichever took effect first (the member's on a tie). That
-- deadline counts as soon as an event has passed it, whether or not the
-- members act later (ruled by Meng, 24 December 2026, legalese/l4-ide#1274).
--
-- A failure under a @LEST@ ends the barrier, and the members that still wait
-- are let go, with whatever they would have met later (assumed, not ruled,
-- 2026-12-24). So does a permission that has lapsed: the join cannot fire. With
-- no @LEST@ a member's failure does not end the others, and their later failures
-- join the barrier's list (card S2, option A). When nobody waits any more,
-- 'barrierFinish' decides.
--
-- The deadline on the @ONCE@ line ends every member, whatever its own window
-- (assumed, not ruled, 2026-12-24): what is done after it decides nothing. With no
-- @LEST@ a @MUST@ or @DO@ that was not done by then is a failure at that
-- deadline; a prohibition that still runs then has not been kept to its end, so
-- the barrier fails too, but nobody has done what is forbidden, and the breach
-- names nobody.
groupSettle :: LockstepFrame -> BarrierStepFrame -> Machine Config
groupSettle ls step = do
      passed <- groupLateBy ls step
      -- its turn comes after every earlier deadline of a member ('nextTurn')
      let late = case (passed, ls.lsTurn) of
            (Just l, Just (Lapse now)) | l.failsAt <= now -> passed
            _                                             -> Nothing
      case late of
        Just MkGroupLate {due = d, end, failsAt = at, atEntry, stamp, evParty = party, evAct = act, event = e}
          -- everybody was done in time, although this event is what shows it
          | null (undone end) -> decide
          -- the members that were not done by then are the ones that failed
          -- (R-Q5: "the blame is the set"), each when its own deadline came if
          -- that was first and otherwise when the group failed
          | isNothing step.ctx.deonton.lest, modal `elem` [DMust, DDo] -> do
              letGo
              failures <- for (undone end) \ (i, member) -> case lookup i step.failures of
                Just f | byItself d at f -> pure (i, f)
                _ -> do
                  case member of
                    ValObligation env who duty _ _ _ lest -> noteFailed duty who lest env d Nothing at ls.lsStream
                    _                                     -> pure ()
                  (i,) . BarrierBreached <$> missedBy d at stamp party act member
              within <- if lostBy d at
                then pure step.within
                else NoGroupDeadline <$ tellDeonticStep (plainStep (Just stamp) Nothing NoEvent step.ctx.norm (JoinExpired ToBreach d))
              barrierFinish ls step {failures, within} []
          | not atEntry, lostBy d at -> case step.ctx.deonton.lest of
              Nothing -> do
                letGo
                barrierFinish ls step {failures = filter (byItself d at . snd) step.failures} []
              Just _ -> decide
          | otherwise -> do
              letGo
              events <- allocateValue (ValCons e ls.lsStream)
              barrierStateMissed step.ctx (membersIn (snd <$> undone end)) stamp d at events
        Nothing -> decide
  where
    decide = settle step
    modal = step.ctx.deonton.action.modal
    undone end = [ (i, m) | (i, m) <- zip [0 ..] step.roster, maybe True (> end) (lookup i step.doneBy) ]
    missedBy d at stamp evParty evAct = \ case
      ValObligation env party act _ _ _ _ -> do
        partyR <- either (`allocate_` env) allocateValue party
        let timing = Timing {effective = at, observed = stamp, revealedBy = Just (evParty, evAct)}
        pure (DeadlineMissed evParty evAct stamp (singleBlame (MissedDeadline partyR act d timing)))
      other -> internalException $ RuntimeTypeError $
        "expected a barrier member's obligation but got: " <> prettyLayout other
    settle st
      | f : fs <- sortOn fst st.failures
      , (_, first'@BarrierFailedAt {failTimeRef, failEvsRef, failDueRef}) <- earliestFailure (snd <$> f :| fs) = do
          -- the LEST is handed the anchor, the residual stream AND the missed
          -- deadline of the member whose failure anchors it (R-Q7B's THE
          -- DEADLINE under a barrier's LEST is the earliest failer's, by the
          -- same choice)
          letGo
          let atOnce = [ m | (i, g) <- st.failures, failedAt g == failedAt first', m <- take 1 (drop i st.roster) ]
          barrierFail st.ctx (membersIn atOnce) failDueRef failTimeRef failEvsRef
      | st.lapsed = letGo >> barrierStalled st.ctx
      | not (null (pausedSlots ls.lsSlots)) = lockstepGoOn ls {lsGroup = Just st}
      | otherwise = do
          setDyn ls.lsBase
          barrierFinish ls st [ v | SlotDone v <- slotsOf ls ]
    lostBy d at = any (byItself d at . snd) step.failures
    -- did this member fail before the group did, or as it did? Two that were both
    -- past when the group was entered fail together, and there the earlier
    -- deadline counts
    byItself d at f = maybe False (<= at) (failedAt f) && (at == d || modal == DMustNot || maybe False (<= d) (deadlineOfFailure f))
    failedAt = \ case
      BarrierFailedAt {failAt}     -> Just failAt
      BarrierBreached {failReason} -> breachEffective (breachBlame failReason)
    letGo = do
      for_ (slotsOf ls) \ case
        SlotPaused po -> dropPaused po
        _             -> pure ()
      -- after the drops, which unwind state-restoring frames of their own
      setDyn ls.lsBase

-- | The deadline on a barrier's @ONCE@ line, passed by the event its members
-- have been handed.
data GroupLate = MkGroupLate
  { due :: Rational
  , end :: Rational
    -- ^ the last instant at which something can be in time ('groupEnds')
  , failsAt :: Rational
    -- ^ when the barrier fails
  , atEntry :: Bool
    -- ^ it fails at the instant it was entered, which the event has not passed
  , stamp :: Rational
  , evParty :: Reference
  , evAct :: Reference
  , event :: Reference
  }

-- | Has the event that the members have been handed passed the deadline on their
-- barrier's @ONCE@ line?
groupLateBy :: LockstepFrame -> BarrierStepFrame -> Machine (Maybe GroupLate)
groupLateBy ls step = case (step.within, ls.lsCell) of
  (GroupDeadline due, Just (Just event)) -> do
    -- a member has taken the event, so its stamp has been read
    (evParty, evAct, stamp) <- peekWHNF event >>= \ case
      Just (ValEvent party act t) -> peekClock t >>= maybe unread (pure . (party, act,))
      _                           -> unread
    (end, failsAt) <- groupEnds step due
    let atEntry = step.ctx.deonton.action.modal == DMustNot && failsAt > due && outlasts failsAt
    pure (if stamp > end || atEntry then Just MkGroupLate {..} else Nothing)
  _ -> pure Nothing
  where
    unread = internalException $ RuntimeTypeError "a barrier's members took an event without reading its time"
    -- A group of prohibitions entered after its own deadline can still be joined
    -- only if every member's window is over on the day it is entered
    -- ('groupEnds'). Once the members have taken an event they know when theirs
    -- are over. If one is not, the group failed when it was entered: what a member
    -- does that day comes after that, and what follows is given this event.
    outlasts at = or
      [ case dropWhile passesOnFrame po.poFrames of
          ContractFrame (Contract1 s) : _  -> stillLeft s.opens s.due
          ContractFrame (Contract5c l) : _ -> stillLeft l.look.opens l.look.due
          _                                -> False
      | SlotPaused po <- slotsOf ls ]
      || any (maybe False (> at) . deadlineOfFailure . snd) step.failures
    stillLeft opens due = case (opens, due) of
      -- what is left counts from the opening while the window is closed
      (Right (Just (ValNumber toOpen)), Right (ValNumber left)) -> max 0 toOpen + left > 0
      (_, Right (ValNumber left))                               -> left > 0
      _                                                         -> True

-- | The deadline a member of a barrier missed, or the end of the window it broke
-- a prohibition in.
deadlineOfFailure :: BarrierFailure -> Maybe Rational
deadlineOfFailure = \ case
  BarrierFailedAt {failDue}    -> failDue
  BarrierBreached {failReason} -> case (breachBlame failReason).anchor of
    MissedDeadline _ _ due _ -> Just due
    DeclaredBreach {}        -> Nothing

-- | The breaches a barrier with no @LEST@ has seen, in roll order.
groupBreaches :: BarrierStepFrame -> [ReasonForBreach Reference]
groupBreaches step = [ failReason | (_, BarrierBreached {failReason}) <- sortOn fst step.failures ]

-- | Work out the deadline on the @ONCE@ line ('Barrier3', 'Barrier4').
readGroupDeadline :: QuantCtx -> Maybe Rational -> Deadline Resolved -> Machine Config
readGroupDeadline ctx empty = \ case
  MkDeadline _ duration _ -> do
    pushFrame (ContractFrame (Barrier3 BarrierStateDueFrame {ctx, empty}))
    continueExpr (joinLineEnv ctx) duration
  MkBefore{} -> beforeOnJoinLine

-- | P2b: a @MAY@ barrier with no @LEST@ that cannot be joined any more: a
-- member's permission has lapsed, or the group's deadline has passed. Nothing
-- was owed. 'ValFulfilled' carries no time, so the step has no clock.
barrierStalled :: QuantCtx -> Machine Config
barrierStalled ctx = do
  tellDeonticStep $ plainStep Nothing Nothing NoEvent ctx.norm JoinStalled
  continueBackward ValFulfilled

-- | The breach of a barrier whose own deadline passed with nobody to name: a
-- prohibition's, or one over an empty cast.
groupLate :: Rational -> Rational -> Machine (ReasonForBreach Reference)
groupLate at stamp = do
  reason <- allocateValue (ValString "the group's deadline, on the ONCE line, passed before every member was done")
  let timing = Timing {effective = at, observed = max at stamp, revealedBy = Nothing}
  pure (ExplicitBreach (singleBlame (DeclaredBreach Nothing (Just reason) (Just timing))))

-- | What follows a barrier can start from an event before the one just taken:
-- a @HENCE@ from an act that a later one in the history did not overtake,
-- because the times of the events go backwards. The compounds
-- around the barrier have taken those events already, so an access in there
-- must not be ordered by their event counts ('takenOn'; smucclaw/l4-ide#1069).
takenBefore :: Machine ()
takenBefore = do
  sref <- asks (.siblings)
  outer <- liftIO (readIORef sref)
  pushFrame (RestoreBehind outer.ssBehind)
  liftIO (writeIORef sref outer {ssBehind = max outer.ssBehind (length outer.ssPath)})

-- | P2b: the barrier's own step when it is lost with no @LEST@. The clock is
-- the anchoring failure's revealing stamp — in hand for a missed deadline,
-- absent only when the anchoring member's own breach was an explicit BREACH.
-- It is lost along its members' operand tree, as a RAND (SEESAW rule 2), so
-- its entry takes the verdict's two instants. One lost at its own deadline has
-- said so already ('groupSettle').
tellGroupLost :: BarrierStepFrame -> ReasonForBreach Reference -> Eval ()
tellGroupLost step verdict = unless saidSo $ tellDeonticStep $
  (plainStep clock Nothing NoEvent step.ctx.norm (JoinFailed ToBreach)) {dsEffective = lostAt, dsObserved = seenAt}
  where
    saidSo = case step.within of
      NoGroupDeadline -> isJust (joinStateDue step.ctx)
      _               -> False
    (lostAt, seenAt) = breachInstants verdict
    clock = case verdict of
      DeadlineMissed _ _ stamp _ -> Just stamp
      ExplicitBreach {}          -> Nothing

-- | No member waits for an event: every one has completed or failed, or the
-- events have ended. @members@ is what each was left as, in roll order (empty
-- when that no longer matters).
--
-- Failures come first, because a member that definitively did not complete
-- settles the barrier whatever the others did; ALL of them are named and the
-- earliest of them is the anchor (R-T3, spec §6.1; ordering by R-Q5's failure
-- time, §5.2).
--
--   * with a @LEST@, each failure arrived through the failpoint sentinel
--     ('BarrierFailedAt'). The @LEST@ runs ONCE, with the anchor, the
--     residual stream AND the missed deadline (R-Q7B's @THE DEADLINE@) of
--     the EARLIEST failure. The ordering key is the sentinel's own anchor,
--     forced ('failAt' is the same reference the @LEST@ is handed), and
--     since 2026-09-16 that anchor IS R-Q5's failure time (§5.2): for
--     @MUST@\/@DO@\/@MAY@ the member's missed deadline, for @SHANT@ its
--     violating event's stamp — so the primary key orders by the failure
--     time directly, for every modal. For @MUST@\/@DO@\/@MAY@ a tie on it
--     is two members with one deadline, which the same event reveals, so
--     the later keys tie too and roll order names the same anchor, residual
--     and deadline either way. For @SHANT@ the window's end does not order
--     the failures at all, and two members violated at one stamp are two
--     DIFFERENT events with two different residuals — a tie there is NOT
--     the same event. So a tie on the stamp is broken first by the stream
--     position ('failPos': the failure the stream reached first, whose
--     residual still holds whatever followed it; measured before this key,
--     a refund between two same-stamp violations was dropped from the
--     chosen residual and the verdict flipped, spec §11.0.1 round 1), which
--     only the same event ties; then by the deadline ('failDue', added when
--     the anchor was still the revealing stamp and one event could reveal
--     two deadlines — measured then: `LIST alice, bob, carol` reported 19
--     and the reversed roll 10 for the same events; now redundant for every
--     modal, kept rather than half-removed), and only a tie on all three
--     keeps the first in roll order.
--   * with no @LEST@, each failure is the member's own breach
--     ('BarrierBreached'). The verdict is ONE breach: anchored at the
--     earliest failure — the smallest missed deadline for @MUST@\/@DO@, the
--     violating event's stamp for @SHANT@, which is R-Q5's failure time and
--     what the anchoring 'MissedDeadline' carries as its deadline — and
--     naming every failed member, in roll order, each with its own action
--     and deadline (no dedup: RULED 2026-09-15).
--
-- The first is for 'groupSettle', in the round that shows the failure; what is
-- left for here is the second, the members still waiting, and the join.
barrierFinish :: LockstepFrame -> BarrierStepFrame -> [WHNF] -> Machine Config
barrierFinish ls step members = case step.failures of
  _ : _ -> do
    noteDropped pending
    -- Every failed member's own failure, in roll order, combined as a RAND
    -- (SEESAW, spec §6.1.2): the barrier is lost at the earliest effective
    -- instant among them, and the members that failed at that instant are its
    -- decisive entries. A member listed twice on the roll fails twice (no
    -- dedup, RULED 2026-09-15).
    case nonEmpty (breachBlame <$> groupBreaches step) of
      Nothing -> internalException $ RuntimeTypeError
        "a barrier with no LEST recorded a failure that is not a breach"
      Just blames -> do
        -- A guard: no test reaches it. Each failed member gives one
        -- failure, its own missed deadline, and every member is armed when
        -- the barrier is, so a join longer than the open number was
        -- already stopped by 'OpenObligations' at arming (measured
        -- 2026-11-21: twelve members answer under an open number of 12,
        -- naming twelve failures, and stop as obligations under 11).
        noteJoin (rangeOf step.ctx.deonton) (toList blames)
        -- card S2 (condition 3, the same rule for a barrier): with members
        -- still waiting, the verdict is provisional until an event later
        -- than its instant
        verdict <- provisionalAt (standingAt pending (lockstepSpan ls)) (not (null pending)) (breachOf (combineAll blames))
        tellGroupLost step verdict
        -- the members that still wait go on beside the breach, in the group
        if null pending
          then continueBackward (ValBreached verdict)
          else do
            grp <- leaveGroup ls step members
            continueBackward (heldBeside (ValBreached verdict) (ValGroup (ValBreached verdict) grp))
  [] -> case pending of
    -- Some members are still waiting for their event. The barrier has neither
    -- fired nor failed; what remains to be done is those obligations, as the
    -- scan left them — deadlines already decremented by the time that passed.
    -- Their continuation slots still hold the sentinels, which print as
    -- @`the join`@ and @`the join fails`@. That is what the barrier is shown
    -- as; what goes on in a later call is the group ('ValGroup').
    o : os -> do
      o' <- dueInGroup step o
      shown <- randFoldWHNF step.ctx.env o' <$> traverse (dueInGroup step) os
      continueBackward . ValGroup shown =<< leaveGroup ls step members
    [] -> case step.tLast of
      -- every member ran, none is pending, none failed and no MAY lapsed,
      -- so every one of them passed through 'Barrier2', which records a
      -- completion; an empty cast never reaches this frame ('startBarrier')
      Nothing -> internalException $ RuntimeTypeError
        "the barrier finished with every member complete but no completion recorded"
      Just l -> do
        when (l.actRound < ls.lsTaken) takenBefore
        barrierJoined step.ctx (membersIn step.roster) l.actAt l.actRest case step.within of
          GroupDeadline d -> Just d
          _               -> step.dueLatest
  where
    pending = filter stillOpen members

-- | The barrier as it is when its events end, with a member still waiting, for
-- a call to come ('resumeGroup').
leaveGroup :: LockstepFrame -> BarrierStepFrame -> [WHNF] -> Eval Group
leaveGroup ls step left = do
  lastAct <- for step.tLast \ l -> (l.actAt, l.actRound,) <$>
    if l.actRound > step.before then after (l.actRound - step.before) ls.lsEvents else pure l.actRest
  logged <- asks (.deonticLog) >>= traverse \ l -> instantCarrier (ValNumber (originKey l step.ctx.norm.nkActivation))
  pure MkGroup
    { rule = step.ctx.deonton, member = step.ctx.var, env = step.ctx.env, armed = step.ctx.time
    , checkpoint = step.checkpoint, failpoint = step.failpoint, roster = step.roster, left
    , doneBy = step.doneBy, lastAct, latestDue = step.dueLatest
    , failed = [ (i, failReason) | (i, BarrierBreached {failReason}) <- step.failures ]
    , onceWithin = step.within, taken = ls.lsTaken, actor = ls.lsBase.dyParty, logged, paused = Nothing, dated = False }
  where
    -- the call's own list of events, which has been read to its end
    after :: Int -> Reference -> Eval Reference
    after 0 cell = pure cell
    after n cell = peekWHNF cell >>= \ case
      Just (ValCons _ rest) -> after (n - 1) rest
      _                     -> pure cell

-- | A barrier that was waiting for its members when an earlier call ended takes
-- the events of a new one: the members that still wait take them in step, beside
-- what the group already knows. The call starts at @start@, whose value is
-- @from@; a start before the earlier call's end is refused where the members
-- go on ('ResumeDuty').
resumeGroup :: Group -> Reference -> WHNF -> Reference -> Machine Config
resumeGroup grp start from events = do
  -- the next step of another contract starts the time that is left where it is
  -- reached, and what is past counts from there too ('rearmed')
  by <- case grp.paused of
    Nothing    -> pure 0
    Just clock -> do
      ended <- maybe (internalException $ RuntimeTypeError "a group was left at a time nobody has read") pure =<< peekClock clock
      case from of
        ValNumber begun -> pure (begun - ended)
        v -> internalException $ RuntimeTypeError $ "expected a NUMBER but got: " <> prettyLayout v
  kept <- asks (.deonticLog) >>= \ case
    Just l | Map.member lifecycleKeptUnique grp.env, Just rf <- grp.logged -> resumedFrom l (Map.singleton lifecycleResumedUnique rf)
    _ -> pure Nothing
  norm <- armJoinKey kept grp.env grp.rule
  let moved = isJust grp.paused
      ctx = MkQuantCtx
        { deonton = grp.rule, var = grp.member, cast = Nothing, roll = Nothing, filt = Nothing, env = Map.delete lifecycleKeptUnique grp.env
        , time = if moved then start else grp.armed, events, norm }
      waiting = [ i | (i, v) <- zip [0 ..] grp.left, stillOpen v ]
  -- as the next step of another contract it is there because of whoever acted
  -- in that one
  unless moved (actingAs grp.actor)
  whenDeonticLog \ l -> do
    registerCast ctx (Barrier (AllHave emptyAnno)) [ (start, party) | ValObligation _ (Right party) _ _ _ _ _ <- grp.roster ]
    liftIO (modifyIORef' l.dlJoinDone (Map.insert (joinSiteOf grp.rule) (length grp.doneBy)))
  tLast <- for grp.lastAct \ (at, round', rest) -> do
    actRest <- if moved then pure events else rest `followedBy` events
    pure MkLastAct {actAt = at + by, actRound = round', actRest}
  sref <- asks (.siblings)
  gate <- liftIO (atomicModifyIORef' sref \ st -> (st {ssNext = st.ssNext + 1}, st.ssNext))
  dyn0 <- captureDyn
  lockstepNext MkLockstepFrame
    { lsGate = gate, lsScope = gate, lsOp = ValRAnd, lsAlts = [], lsEnv = ctx.env, lsSite = rangeOf grp.rule
    , lsTime = start, lsClocks = startClocks start (Right <$> grp.left), lsType = Nothing
    , lsStream = events, lsSlots = Seq.fromList [ if stillOpen v then SlotPending (Right v) else SlotDone v | v <- grp.left ]
    , lsRunning = Nothing, lsRound = waiting, lsCell = Nothing, lsTurn = Nothing, lsAsking = Nothing, lsReached = Nothing, lsLeave = Nothing, lsTaken = grp.taken, lsHead = Nothing
    , lsBase = dyn0, lsEvents = events, lsDropped = [], lsHeld = [], lsTelling = Nothing, lsAsked = Nothing, lsClosing = Nothing, lsOver = False
    , lsGroup = Just BarrierStepFrame
        { ctx, checkpoint = grp.checkpoint, failpoint = grp.failpoint, current = 0, tLast
        , roster = grp.roster, doneBy = second (+ by) <$> grp.doneBy
        , dueLatest = if grp.dated then grp.latestDue else (+ by) <$> grp.latestDue
        , failures = second BarrierBreached <$> grp.failed, lapsed = False, before = grp.taken
        , within = case grp.onceWithin of
            GroupDeadline d | not onceDated -> GroupDeadline (d + by)
            w                               -> w }
    , lsRest = Nothing, lsAllLost = False }
  where
    onceDated = case joinStateDue' grp.rule of
      Just (MkDeadline _ duration (Just anchor)) -> namesInstant anchor && namesNoLifecycle duration
      _                                          -> False
    followedBy :: Reference -> Reference -> Machine Reference
    followedBy earlier now = peekWHNF earlier >>= \ case
      Just (ValCons e rest) -> allocateValue . ValCons e =<< followedBy rest now
      _                     -> pure now

-- | What a member still waits on, as it is shown when the events end: due by
-- the group's deadline where that comes before its own, which is when it ends
-- ('groupSettle'). It carries what THE DEADLINE names so far in what follows the
-- join, where that mentions it: two positions that differ in it go on to
-- different duties, and do not otherwise show it.
dueInGroup :: BarrierStepFrame -> WHNF -> Eval WHNF
dueInGroup step = \ case
  ValObligation env party act opens due hence lest -> do
    clock <- maybe (pure Nothing) peekClock (Map.lookup lifecycleClockUnique env)
    let toOpen = case opens of
          Right (Just (ValNumber o)) -> o
          _                          -> 0
        (due', outlasts) = case (step.within, clock, due) of
          (GroupDeadline d, Just now, Right (ValNumber left)) ->
            let ofGroup = d - now - toOpen
            in (Right (ValNumber (min left ofGroup)), step.ctx.deonton.action.modal == DMustNot && left > ofGroup)
          _ -> (due, False)
        soFar = case step.within of
          GroupDeadline d -> Just d
          _               -> step.dueLatest
    deadline <- if any namesTheDeadline step.ctx.deonton.hence
      then traverse (instantCarrier . ValNumber) soFar
      else pure Nothing
    mark <- if outlasts then traverse (instantCarrier . ValNumber) clock else pure Nothing
    let carrying = maybe id (Map.insert lifecycleGroupDeadlineUnique) deadline . maybe id (Map.insert lifecycleOutlastsGroupUnique) mark
    pure (ValObligation (carrying env) party act opens due' hence lest)
  v -> pure v
  where
    namesTheDeadline e =
      not (null [ () | Lifecycle _ LifecycleDeadline <- parts e ]) || not (null [ () | Regulative _ d <- parts e, any onIt (closing d <> opening d) ])
    parts = Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved)))
    onIt = (== Just LifecycleDeadline) . lifecyclePointOfAnchor
    closing d = [ a | Just (MkDeadline _ _ (Just a)) <- [d.due, joinDeadlineOf d] ]
    opening d = [ a | Just (MkOpening _ _ (Just a)) <- [d.opens] ]
    joinDeadlineOf d = case d.join of
      Just (JoinOnce _ _ w) -> w
      Just (JoinUpon _ _ w) -> w
      Nothing               -> Nothing

-- | The earliest of a barrier's failures, with its position in the order
-- they were recorded (roll order): a later one replaces the best so far only
-- when both carry a time and the later one's is strictly earlier — or the
-- times tie and the later one's stream position is strictly earlier — or
-- both tie and both carry a deadline and the later one's deadline is
-- strictly earlier — so a tie on all three keeps the first in roll order,
-- and an untimed failure ('ExplicitBreach', which no barrier member produces
-- today) neither wins nor loses. The second and third keys only ever apply
-- to 'BarrierFailedAt' (a 'BarrierBreached' orders by its deadline already,
-- and carries no position: with no @LEST@ there is no residual to hand on,
-- so a same-stamp tie there falls to roll order, and names every failure
-- regardless).
earliestFailure :: NonEmpty BarrierFailure -> (Int, BarrierFailure)
earliestFailure (f :| fs) = foldl' pick (0, f) (zip [1 ..] fs)
  where
    pick best@(_, b) cand@(_, c) = case (failureTime b, failureTime c) of
      (Just tb, Just tc)
        | tc < tb -> cand
        | tc == tb, Just pb <- failurePos b, Just pc <- failurePos c, pc < pb -> cand
        | tc == tb, failurePos b == failurePos c
        , Just db <- failureDue b, Just dc <- failureDue c, dc < db -> cand
      _ -> best
    failurePos = \ case
      BarrierFailedAt {failPos} -> Just failPos
      BarrierBreached {}        -> Nothing
    failureDue = \ case
      BarrierFailedAt {failDue} -> failDue
      BarrierBreached {}        -> Nothing
    failureTime = \ case
      BarrierFailedAt {failAt} -> Just failAt
      BarrierBreached {failReason} -> breachEffective (breachBlame failReason)

-- | The join has fired at @t@ (the last completion, or the arming for an
-- empty cast), with the stream that followed it: run the HENCE.
--
-- What THE DEADLINE names in that HENCE is the @ONCE@ line's @WITHIN@ when it
-- has one, and otherwise the latest of the members' act deadlines — the instant
-- by which all performance fell due (spec §5.1.1: "the cure period runs from
-- the date performance fell due"), which no roll order can change — and nothing
-- for an empty cast, where nobody had one ('lifecycleRefusal' names that case).
barrierJoined :: QuantCtx -> [WHNF] -> Rational -> Reference -> Maybe Rational -> Machine Config
barrierJoined ctx who t evs deadline = do
  tRef <- allocateValue (ValNumber t)
  dRef <- traverse (allocateValue . ValNumber) deadline
  fireBarrierHence ctx who dRef tRef evs

-- | A @BEFORE@ on a join line is refused by the checker
-- ('L4.TypeCheck.checkDeadline', @BeforeOnJoinLine@); the machine never
-- lowers one there. Named, so that a checker regression shows as this and
-- not as a type error on a DATE.
beforeOnJoinLine :: Machine Config
beforeOnJoinLine = internalException $ RuntimeTypeError
  "BEFORE on a join line is refused by the type checker and is not lowered here; please report this as a bug"

-- | The join fires. The HENCE is anchored at the last completion and sees the
-- stream that followed it (R-Q7, §5.1: unanchored, a HENCE counts from the
-- join's firing).
--
-- It runs with NO acting party: the join fired, not a person, so a RECORD
-- inside it goes to the anonymous ledger rather than to whichever member
-- happened to act last. Set explicitly, so the answer cannot depend on the
-- order events arrived in.
--
-- What the HENCE may anchor to (R-Q7B): THE JOIN is this firing; THE
-- DEADLINE is the @ONCE@ line's when it has one, else the latest of the
-- members' act deadlines ('barrierJoined' decides which); THE ARMING is the
-- EVERY's.
fireBarrierHence :: QuantCtx -> [WHNF] -> Maybe Reference -> Reference -> Reference -> Machine Config
fireBarrierHence ctx who deadlineRef timeRef eventsRef = do
  -- P2b: the join's own step. Peeked, not forced: for an empty cast the
  -- anchor is the arming time, which may still be a thunk.
  whenDeonticLog \ l -> do
    clock <- peekClock timeRef
    logStep l (plainStep clock Nothing NoEvent ctx.norm JoinReleased)
  mOriginal <- getCurrentParty
  putCurrentParty Nothing
  noteClock timeRef -- smucclaw/l4-ide#1069: the join's clock
  pushFrame (RestoreCurrentParty mOriginal False)
  pushFrame (App1 [timeRef, eventsRef] Nothing)
  releasedAt <- peekClock timeRef
  origin <- handoffOriginJoin ctx.norm ViaHence releasedAt
  standing <- settled who (standingAfter ctx.env ctx.deonton.action.modal True)
  let lifecycle = MkLifecycle {standing, join = Just timeRef, deadline = deadlineRef, armed = ctx.time, origin}
  pushFrame (ContractFrame (Handoff NextStep (Just lifecycle)))
  next <- unlessDead standing timeRef (fromMaybe fulfilExpr ctx.deonton.hence)
  continueExpr (bindLifecycle lifecycle ctx.env) next

-- | Some member did not complete, so the barrier cannot: run the barrier's
-- LEST, once, with the anchor and the residual stream the EARLIEST failing
-- member's own expiry produced ('barrierFinish'). Those arrive through the
-- 'failpoint' sentinel, which is why no member is applied to the event
-- stream twice.
--
-- The anchor is therefore the machine's usual one for a single-party
-- obligation, by construction: the member IS a single obligation, and its
-- 'Contract5' (a missed MUST\/DO\/MAY: the deadline, §5.2 since 2026-09-16)
-- or 'Contract10' (a SHANT violation: the event's stamp) chose the clock
-- before the sentinel ever saw it. There is one anchor mechanism in the
-- language and this function adds nothing to it — which is why it did not
-- change when the single-party clock did.
--
-- The LEST is the drafter's expression, run as written: a bare @LEST BREACH@
-- names nobody, and @LEST BREACH BY LIST a, b@ names whom the drafter named.
-- The machine does not inject the failed members into it — a quantified
-- @BY@ that would name them from inside a barrier's LEST is not ruled (spec
-- §6.1, BUILT 2026-09-15). Who failed is named by the verdict of a barrier
-- WITHOUT a LEST, which is one 'DeadlineMissed' over every non-completer.
--
-- What the LEST may anchor to (R-Q7B): THE DEADLINE is the failing member's
-- own — the act-layer deadline that was missed (R-Q5) — carried here by the
-- sentinel of the SAME member whose failure anchors the LEST (the earliest,
-- 'barrierFinish'); THE ARMING is the EVERY's; there is no THE JOIN.
--
-- When the barrier has NO LEST this is unreachable: no sentinel is minted.
barrierFail :: QuantCtx -> [WHNF] -> Maybe Reference -> Reference -> Reference -> Machine Config
barrierFail ctx who deadlineRef timeRef eventsRef = case ctx.deonton.lest of
  Nothing -> internalException $ RuntimeTypeError
    "the barrier's LEST sentinel fired for a barrier that has no LEST"
  Just lestExpr -> do
    -- P2b: the failing member's own expiry step precedes this one.
    -- the instants are the failing member's: it failed at 'timeRef' and the
    -- event that revealed it is the head of the residual stream it left
    -- (review of P1, W3e). Peeked, as everything the writer reads is
    revealedAt <- fmap (\ (_, _, stamp) -> stamp) <$> revealingEvent eventsRef
    whenDeonticLog \ l -> do
      clock <- peekClock timeRef
      logStep l (plainStep clock Nothing NoEvent ctx.norm (JoinFailed ToLest)) {dsEffective = clock, dsObserved = revealedAt}
    mOriginal <- getCurrentParty
    putCurrentParty Nothing
    noteClock timeRef -- smucclaw/l4-ide#1069: the failure's clock
    pushFrame (RestoreCurrentParty mOriginal False)
    pushFrame (App1 [timeRef, eventsRef] Nothing)
    origin <- handoffOriginJoin ctx.norm ViaLest revealedAt
    standing <- settled who (standingAfter ctx.env ctx.deonton.action.modal False)
    let lifecycle = MkLifecycle {standing, join = Nothing, deadline = deadlineRef, armed = ctx.time, origin}
    pushFrame (ContractFrame (Handoff NextStep (Just lifecycle)))
    continueExpr (bindLifecycle lifecycle ctx.env) lestExpr

-- | The @ONCE … WITHIN@ deadline, which bounds the whole (R-T2), has passed,
-- and the event stamped @seenAt@, the first of @events@, shows it.
--
-- The LEST is anchored at that deadline, which is also what THE DEADLINE
-- names in it (R-Q5's state layer, R-Q7B), and it is handed the events after
-- it, from the revealing event on — the same shape the act layer gives its
-- LEST. A group that was entered after that deadline fails when it was entered,
-- @failedAt@, as an obligation does, and THE DEADLINE still names the deadline.
-- With no LEST a permission's barrier is simply never joined; any other
-- is in breach.
--
-- P2b logs the 'JoinExpired' step here, in each arm beside the routing it
-- records, so the log cannot classify the routing differently from the
-- machine.
barrierStateMissed :: QuantCtx -> [WHNF] -> Rational -> Rational -> Rational -> Reference -> Machine Config
barrierStateMissed ctx who seenAt deadline failedAt events = case ctx.deonton.lest of
  Just lestExpr -> do
    tellDeonticStep $ plainStep (Just seenAt) Nothing NoEvent ctx.norm (JoinExpired ToLest deadline)
    dueRef <- allocateValue (ValNumber deadline)
    tRef <- if failedAt == deadline then pure dueRef else allocateValue (ValNumber failedAt)
    for_ who \ p -> noteFailed ctx.deonton.action (Right p) ctx.deonton.lest ctx.env deadline (Just dueRef) failedAt events
    barrierStateLest ctx who lestExpr dueRef tRef events seenAt
  Nothing | ctx.deonton.action.modal == DMay -> barrierStalled ctx
  Nothing -> do
    tellDeonticStep $ plainStep (Just seenAt) Nothing NoEvent ctx.norm (JoinExpired ToBreach deadline)
    continueBackward . ValBreached =<< groupLate failedAt seenAt

-- | The parties of a group's members.
membersIn :: [WHNF] -> [WHNF]
membersIn members = [ p | ValObligation _ (Right p) _ _ _ _ _ <- members ]

-- | The state-layer LEST. A member has looked at the first of its events
-- already, and the step log marks a second look at one ('enterRelookScope';
-- the 'RestoreCurrentParty' frame leaves it).
barrierStateLest :: QuantCtx -> [WHNF] -> RExpr -> Reference -> Reference -> Reference -> Rational -> Machine Config
barrierStateLest ctx who lestExpr dueRef tRef cellRef seenAt = do
  mOriginal <- getCurrentParty
  putCurrentParty Nothing
  noteClock tRef -- smucclaw/l4-ide#1069: the state deadline's clock
  scoped <- enterRelookScope (joinSiteOf ctx.deonton)
  pushFrame (RestoreCurrentParty mOriginal scoped)
  pushFrame (App1 [tRef, cellRef] Nothing)
  origin <- handoffOriginJoin ctx.norm ViaLest (Just seenAt)
  standing <- settled who (standingAfter ctx.env ctx.deonton.action.modal False)
  let lifecycle = MkLifecycle {standing, join = Nothing, deadline = Just dueRef, armed = ctx.time, origin}
  pushFrame (ContractFrame (Handoff NextStep (Just lifecycle)))
  continueExpr (bindLifecycle lifecycle ctx.env) lestExpr

-- * The lifecycle bindings an anchored WITHIN reads
--
-- $lifecycle
--
-- EVERY-EACH-QUANTIFIER-SPEC §5.1.1 (R-Q7B, built 2026-09-15). @WITHIN d OF
-- THE JOIN@, @OF THE DEADLINE@ and @OF THE ARMING@ name positions in the
-- life of the ENCLOSING obligation — the one whose HENCE or LEST the
-- anchored obligation is the continuation of. The machine already knows all
-- three at the moment it hands off; what was missing was a way for the
-- continuation to read them. It reads them from its ENVIRONMENT: the
-- hand-off ('continueWithFollowup', 'fireBarrierHence', 'barrierFail',
-- 'barrierStateMissed') binds them under three fixed uniques that live in
-- no name table, so no program can spell, shadow or capture them. Every
-- hand-off replaces all three — a position it does not have is DELETED, not
-- left to an outer obligation's binding — and it rebinds them into the
-- continuation's VALUE as well as into the expression's environment
-- ('Handoff', 'rebindLifecycle'), so the obligation an anchor names is the
-- one the continuation is attached to when it runs: the nearest enclosing
-- one, dynamically. For a continuation written inline that is exactly what
-- the type checker assumes ('L4.TypeCheck.checkAnchor'); for one that
-- arrives as a value the checker sees only where it was written, which is
-- why it refuses THE JOIN \/ THE DEADLINE at the top level and in a @WHERE@,
-- and why a value carrying THE JOIN that is later attached under a LEST is
-- refused here rather than there ('lifecycleRefusal').

-- | The three uniques. Sort @l@ is used nowhere else (@b@ builtins, @c@
-- checker, @d@ discharge, @e@ evaluator, @s@ the barrier's sentinels).
lifecycleScopeUnique, lifecycleOutlastsGroupUnique, lifecycleJoinUnique, lifecycleDeadlineUnique, lifecycleArmingUnique, lifecycleOriginUnique, lifecycleInstantUnique, lifecycleClockUnique, lifecycleArmedUnique, lifecycleResumedUnique, lifecyclePausedUnique, lifecycleHandedUnique, lifecycleFixedDueUnique, lifecycleFixedOpenUnique, lifecycleGroupWithinUnique, lifecycleGroupFromUnique, lifecycleGroupDeadlineUnique, lifecycleActorUnique :: Unique
lifecycleJoinUnique     = MkUnique 'l' 1 lifecycleUri
lifecycleDeadlineUnique = MkUnique 'l' 2 lifecycleUri
lifecycleArmingUnique   = MkUnique 'l' 3 lifecycleUri
-- | NORM-LOG-SPEC N8: the norm log writer's parent link, bound beside the
-- anchors so that it travels exactly as they do ('bindLifecycle',
-- 'rebindLifecycle', 'operandHandoff'). Not an anchor: no program can read it.
lifecycleOriginUnique   = MkUnique 'l' 4 lifecycleUri
-- | NORM-LOG-SPEC N4 (P2): @THE TIME OF THE ACTION@, bound for the evaluation of a
-- @PROVIDED@ guard only ('instantCarrier'), to the stamp of the event the
-- guard is matched against. Not a hand-off position: 'bindLifecycle' neither
-- sets nor deletes it, because a guard is not an obligation's continuation.
lifecycleInstantUnique  = MkUnique 'l' 5 lifecycleUri
-- | Time Units U4: a residual's own clock, bound when its event stream runs
-- out (@Contract1@ at 'ValNil'), and read by the printer: the display copy of
-- a dated trace ('L4.EvaluateLazy.datedDisplayResidual') and, since
-- legalese/l4-ide#1135, the clock line of a number trace
-- ('L4.EvaluateLazy.numberTraceClock'); and by the machine when the
-- obligation is applied to more events, whose deadline counts from it
-- ('ResumeDuty'). Not an anchor: no program can read it.
lifecycleClockUnique    = MkUnique 'l' 6 lifecycleUri
-- | The same clock, once the obligation has been handed off to as another
-- rule's continuation ('rearmed'): its own clock starts there, so this one only
-- says when the call that left it ended ('ResumeHeld').
lifecyclePausedUnique   = MkUnique 'l' 9 lifecycleUri
-- | Bound in the environment of a compound that was handed off to as the next
-- step of a contract ('rebindLifecycle'), and read by 'operandHandoff'. What it
-- is bound to means nothing.
lifecycleHandedUnique   = MkUnique 'l' 10 lifecycleUri
-- | The edges of a waiting obligation's window that are dates ('Fixed').
lifecycleFixedDueUnique  = MkUnique 'l' 11 lifecycleUri
lifecycleFixedOpenUnique = MkUnique 'l' 12 lifecycleUri
-- | What a member of an @EVERY … ONCE ALL HAVE@ carries of its group, for the
-- readers of a residual, which does not print the join line: the duration of the
-- @ONCE@ line's @WITHIN@ and the instant it counts from, if one is written, both
-- as they were written; and, once an event has come, what THE DEADLINE names so
-- far in what follows the join, if that mentions it ('dueInGroup').
lifecycleGroupWithinUnique   = MkUnique 'l' 13 lifecycleUri
lifecycleGroupFromUnique     = MkUnique 'l' 14 lifecycleUri
lifecycleGroupDeadlineUnique = MkUnique 'l' 15 lifecycleUri
-- | Bound in what is shown of a prohibition in such a group whose own window ends
-- after the group's deadline ('dueInGroup'). It is shown as due by the group's
-- deadline either way, and only one that is over by then is kept.
lifecycleOutlastsGroupUnique = MkUnique 'l' 17 lifecycleUri
-- | When an obligation still waiting at the end of its events was armed, and,
-- with the step log on, the activation that log gave it ('leaveResidual').
-- Read, and taken out again, when the obligation is applied to more events.
-- Apart from 'lifecycleArmingUnique', which under a @HENCE@ or @LEST@ is when
-- the obligation this one continues was entered. Not anchors: no program can
-- read them.
lifecycleArmedUnique    = MkUnique 'l' 7 lifecycleUri
lifecycleResumedUnique  = MkUnique 'l' 8 lifecycleUri
-- | The party who was acting when a waiting obligation was armed: the one whose
-- act, or whose missed deadline, led to it, and whose ledger a bare @RECALL@ in
-- it reads. Not there if nobody was ('leaveResidual', 'actingAs').
lifecycleActorUnique    = MkUnique 'l' 16 lifecycleUri

-- | Bound in the environment of a compound that stood open when its events ran out
-- ('leftOpen'), to the mark by which 'startCompound' knows it again. Not there
-- once it is the next step of another contract, where it begins anew.
lifecycleScopeUnique    = MkUnique 'l' 19 lifecycleUri

-- | The contract that @EVALTRACE@ was given, in its own body ('evalContractVal'),
-- so that a run is known for one whatever name @EVALTRACE@ was called by
-- ('enterInnerRun').
ranContractUnique :: Unique
ranContractUnique = MkUnique 'l' 18 lifecycleUri

-- | 'Standing', in the environment of a duty. The endings are
-- numbered, and each mark is a name of its own: 'm' for an ending round the duty,
-- 'o' for one in whose part it is owed for a failure (bound to the party who
-- failed), 'i' for the number of the compound the environment is of.
lifecycleEndedUnique :: Unique
lifecycleEndedUnique   = MkUnique 'l' 21 lifecycleUri

-- | On what is kept of a part that has ended, until it is armed again for the
-- events after that: it is the same norm in the log, and is not armed anew there.
lifecycleKeptUnique :: Unique
lifecycleKeptUnique    = MkUnique 'l' 22 lifecycleUri

endingUnique :: Char -> Int -> Unique
endingUnique kind n = MkUnique kind n lifecycleUri

marksOf :: Char -> Environment -> Map Int Reference
marksOf kind env = Map.fromList
  [ (u.unique, r) | (u, r) <- Map.toAscList (Map.takeWhileAntitone ((== kind) . (.sort)) (Map.dropWhileAntitone ((< kind) . (.sort)) env)) ]

withMarks :: Char -> Map Int Reference -> Environment -> Environment
withMarks kind marks env
  -- a contract without an ending has none, at every step of it
  | Map.null marks, Map.null (marksOf kind env) = env
  | otherwise = Map.fromList [ (endingUnique kind n, r) | (n, r) <- Map.toList marks ] `Map.union` before `Map.union` later
  where
    (before, rest) = Map.spanAntitone ((< kind) . (.sort)) env
    later = Map.dropWhileAntitone ((== kind) . (.sort)) rest

-- | An UNTIL keeps the number it got when it was first run, across runs.
numbered :: Int -> Reference -> Environment -> Environment
numbered scope at' env
  | Map.null (marksOf 'i' env) = Map.insert (endingUnique 'i' scope) at' env
  | otherwise = env

-- | Is a duty, given its environment, owed for a failure in the part of the compound
-- whose environment comes first?
keptFor :: Environment -> Environment -> Bool
keptFor whole env = or [ Map.member (endingUnique 'o' c) env | c <- Map.keys (marksOf 'i' whole) ]

endingOf :: LockstepFrame -> Int
endingOf ls = maybe 0 fst (Map.lookupMin (marksOf 'i' ls.lsEnv))

standingIn :: Environment -> Standing
standingIn env = MkStanding {inside = marksOf 'm' env, owed = marksOf 'o' env, afterEnd = Map.lookup lifecycleEndedUnique env, stepping = Nothing}

-- | The next step after a duty, given its environment and modal and whether the
-- step is its @HENCE@.
standingAfter :: Environment -> DeonticModal -> Bool -> Standing
standingAfter env modal isHence = (standingIn env) {stepping = Just (if isHence then DidIt else if modal == DMay then LetItLapse else FailedIt)}

-- | The step, once the party of the duty is known: what a failure leads to is owed
-- for it, and goes on being so until the party who failed does what is asked.
settled :: [WHNF] -> Standing -> Eval Standing
settled who st = case st.stepping of
  Just FailedIt -> do
    refs <- traverse allocateValue who
    failed <- allocateValue =<< foldrM (\ p rest -> ValCons p <$> allocateValue rest) ValNil refs
    pure st {owed = failed <$ st.inside, stepping = Nothing}
  Just DidIt | failed : _ <- Map.elems st.owed -> do
    inBreach <- partiesIn failed
    cured <- or <$> sequence [ (\ case { SameOne -> True; _ -> False }) <$> sameParty a b | a <- who, b <- inBreach ]
    pure (if cured then st {owed = Map.empty, stepping = Nothing} else st {stepping = Nothing})
  _ -> pure st {stepping = Nothing}

partiesIn :: Reference -> Eval [WHNF]
partiesIn list = peekWHNF list >>= \ case
  Just (ValCons p rest) -> maybe id (:) <$> peekWHNF p <*> partiesIn rest
  _ -> pure []

-- | Whether two parties are one, as @EQUALS@ would say.
data SameParty
  = TwoParties
  | Unread Reference
    -- ^ this part has to be worked out first: nothing worked out so far differs
  | NotKnown [Value NF]
    -- ^ these values, which nobody supplied, decide it
  | SameOne

sameParty :: WHNF -> WHNF -> Eval SameParty
sameParty a b = do
  budget <- liftIO (newIORef maximumPartyParts)
  let values v w = case (v, w) of
        (ValConstructor c as, ValConstructor d bs)
          | getUnique c == getUnique d, length as == length bs -> parts (zip as bs)
        (ValCons x xs, ValCons y ys) -> parts [(x, y), (xs, ys)]
        _ -> pure case PartyKey.undecided (Omitted <$ v) (Omitted <$ w) of
          Nothing -> TwoParties
          Just [] -> SameOne
          Just ns -> NotKnown ns
      parts [] = pure SameOne
      parts ((x, y) : rest) = one x y >>= \ case
        TwoParties -> pure TwoParties
        SameOne  -> parts rest
        so         -> flip fmap (parts rest) \ rest' -> case (so, rest') of
          (_, TwoParties)      -> TwoParties
          (NotKnown _, Unread _) -> rest'
          _                    -> so
      one x y
        | x.pointer == y.pointer = pure SameOne
        | otherwise = do
            left <- liftIO (atomicModifyIORef' budget (\ n -> (n - 1, n)))
            if left <= 0 then pure (NotKnown []) else (,) <$> peekWHNF x <*> peekWHNF y >>= \ case
              (Just v, Just w) -> values v w
              (Nothing, _)     -> pure (Unread x)
              _                -> pure (Unread y)
  -- a party that is only a name nobody gave a value goes by the name, as its record does
  if isName a || isName b
    then (\ case { SameOne -> SameOne; _ -> TwoParties }) <$> values a b
    else values a b
  where
    isName = PartyKey.isUnknown . (Omitted <$)

-- | The part of a party that has to be worked out next before 'settled' can say if
-- the party who failed is the one who has now done what was asked.
unreadPart :: [WHNF] -> Standing -> Machine (Maybe Reference)
unreadPart who st = case (st.stepping, Map.elems st.owed) of
  (Just DidIt, failed : _) -> do
    inBreach <- partiesIn failed
    pairs <- sequence [ sameParty a b | a <- who, b <- inBreach ]
    let missing = nubTerms (concatMap waitsOn (concat [ ns | NotKnown ns <- pairs ]))
    case [ r | Unread r <- pairs ] of
      _ | or [ True | SameOne <- pairs ] -> pure Nothing
      r : _ -> pure (Just r)
      []    -> maybe (pure Nothing) stuckOn (nonEmpty missing)
  _ -> pure Nothing

-- | The contract would go on from here, and it has ended.
isDead :: Standing -> Bool
isDead st = isJust st.afterEnd && Map.null st.owed

-- | What follows a duty, where the contract may have ended before it. What does not
-- start for that reason is named in a note, with the time at which it would have.
unlessDead :: Standing -> Reference -> RExpr -> Eval RExpr
unlessDead st at next = case next of
  App _ r []  | isSentinel r -> pure next
  _ | isDead st, isNothing (endsPart next), isNothing (countKind next), not (isNotice next) -> do
        noteNotStarted st at next
        pure fulfilExpr
    | otherwise -> pure next

noteNotStarted :: Standing -> Reference -> RExpr -> Eval ()
noteNotStarted st at next = for_ (somethingOf next) \ e -> do
  inst <- instantRenderer
  now <- peekClock at
  ended <- join <$> traverse peekClock st.afterEnd
  let what = Text.unwords (Text.words (prettyLayout e))
  tellNote $ "What would come next" <> maybe "" ((" at " <>) . inst) now <> " does not start, because the part it is in ended"
    <> maybe " before" ((" at " <>) . inst) ended <> (if Text.length what > 160 then "." else ": " <> what)

lifecycleUri :: NormalizedUri
lifecycleUri = toNormalizedUri (Uri "jl4:lifecycle")

-- | Bind an obligation's lifecycle into its continuation's environment. A
-- position this hand-off does not have is deleted: otherwise an enclosing
-- obligation's binding would show through, and @OF THE DEADLINE@ in the
-- HENCE of a barrier over nobody, nested under an obligation with a WITHIN,
-- would silently read THAT deadline (measured before this was a delete:
-- 10 + 5 = 15, exit 0).
bindLifecycle :: Lifecycle -> Environment -> Environment
bindLifecycle lc =
  Map.insert lifecycleArmingUnique lc.armed
  . maybe (Map.delete lifecycleEndedUnique) (Map.insert lifecycleEndedUnique) lc.standing.afterEnd
  . withMarks 'm' lc.standing.inside
  . withMarks 'o' lc.standing.owed
  . maybe (Map.delete lifecycleOriginUnique) (Map.insert lifecycleOriginUnique) lc.origin
  . maybe (Map.delete lifecycleDeadlineUnique) (Map.insert lifecycleDeadlineUnique) lc.deadline
  . maybe (Map.delete lifecycleJoinUnique) (Map.insert lifecycleJoinUnique) lc.join

-- | An obligation an earlier run left waiting, handed off to as the next step
-- of another contract, begins when that step is reached: it is armed there, and
-- what is left of its deadline counts from there (ruled by Meng 2026-12-24,
-- legalese/l4-ide#1273).
--
-- An edge that is a date stays that date (legalese/l4-ide#1279; assumed, not
-- ruled, GM, 24 December 2026): it is written again as an instant, which is
-- what the duty would have said had it never been run.
rearmed :: WHNF -> Eval WHNF
rearmed = \ case
  ValObligation env party act opens due followup lest | Map.member lifecycleClockUnique env -> do
    fixed <- fixedLeft env
    let onDate at = AnchorAt emptyAnno (literal at)
        literal = Lit emptyAnno . NumericLit emptyAnno
        due' = maybe due (\ at -> Left (Just (MkDeadline emptyAnno (literal 0) (Just (onDate at))))) fixed.fixedDue
        opens' = case (opens, fixed.fixedOpen) of
          (Right _, Just at) | keepsOpening -> Left (Just (MkOpening emptyAnno (literal 0) (Just (onDate at))))
          _                                 -> opens
        -- an opening that is a date is written again also when the earlier run
        -- went past it, because the step can be reached before it. Not beside a
        -- number of days that counts from the clock: written beside an
        -- opening, those would count from the opening
        keepsOpening = case (opens, due) of
          (Right Nothing, Right _) -> isJust fixed.fixedDue
          _                        -> True
        env' = maybe id (Map.insert lifecyclePausedUnique) (Map.lookup lifecycleClockUnique env)
             $ foldr Map.delete env [lifecycleClockUnique, lifecycleArmedUnique, lifecycleFixedDueUnique, lifecycleFixedOpenUnique, lifecycleActorUnique]
    pure (ValObligation env' party act opens' due' followup lest)
  -- a group that has taken no event is as it was written; one that has goes on
  -- with the time that it and its members have left ('resumeGroup')
  ValGroup shown grp
    | grp.taken == 0 -> pure (ValQuantified (maybe id (Map.insert lifecyclePausedUnique . either id id) (clockLeft (ValGroup shown grp)) grp.env) grp.rule)
    | Nothing <- grp.paused -> do
        left <- traverse rearmed grp.left
        let dated = or [ Map.member lifecycleFixedDueUnique env | ValObligation env _ _ _ _ _ _ <- grp.left ]
        pure (ValGroup shown (grp :: Group) {left, dated, paused = either id id <$> clockLeft (ValGroup shown grp)})
  v -> pure v

-- | THE DEADLINE, THE ARMING and THE JOIN in what an earlier run left waiting are that
-- run's own. As the next step of another contract it begins at @start@, and they move
-- with the rest of its time: by as much as that is after the clock the run stopped at
-- (legalese/l4-ide#1305; decided by Claude 2026-12-25, pending Meng's review).
anchorsMoved :: WHNF -> WHNF -> Environment -> Eval Environment
anchorsMoved start ended env = case (start, ended) of
  (ValNumber from, ValNumber clock) -> foldM (move (from - clock)) (Map.delete lifecyclePausedUnique env)
    [lifecycleDeadlineUnique, lifecycleArmingUnique, lifecycleJoinUnique]
  _ -> internalException $ RuntimeTypeError "a contract was left at a time that is not a number"
  where
    move by env' u = maybe (pure Nothing) peekClock (Map.lookup u env') >>= \ case
      Just at -> (\ moved -> Map.insert u moved env') <$> instantCarrier (ValNumber (at + by))
      Nothing -> pure env'

-- | Rebind a hand-off's lifecycle into the continuation VALUE it is about to
-- apply, so the anchors inside name this hand-off's obligation whatever the
-- value's closure captured. Reaches every obligation-shaped value: a single
-- obligation, an armed-but-not-run EVERY, and a compound. For a compound
-- only the compound's OWN environment is rebound here; its operands are
-- handed off one at a time when the compound is applied ('operandHandoff'),
-- because an operand written as an expression is not a value yet — it is
-- evaluated later, in 'App1' and 'RBinOp1', and may then turn out to be a
-- continuation built somewhere else (a @GIVEN k IS A DEONTIC@ parameter, a
-- @WHERE@ local). Rebinding the two operand expressions' shared environment
-- here does nothing for such a value, which carries its own (measured
-- before 'operandHandoff' existed: @HENCE (k RAND …)@ with @k@ a parameter
-- anchored @OF THE JOIN@ read the join of the obligation @k@ was WRITTEN
-- under — 3 + 5 = 8 instead of 50 + 5 = 55, exit 0). Anything else (a
-- sentinel, FULFILLED, a breach) has no anchors and passes through.
--
-- What an earlier run left waiting is armed anew only as the next step of
-- another contract ('NextStep'), and keeps its own anchors ('anchorsMoved').
-- They used to be rebound to that contract's if no event had looked at the duty. In a compound that is merely written inside
-- a continuation or a guard, and run there by an @EVALTRACE@ of its own
-- ('SamePlace'), it goes on as the contract it is, anchors included. With no
-- lifecycle ('runRecord') there are no anchors to bind.
rebindLifecycle :: HandoffKind -> Reference -> Maybe Lifecycle -> WHNF -> Eval WHNF
rebindLifecycle kind mark mlc value = case (kind, clockLeft value) of
  (SamePlace, Just (Right _)) -> pure value
  _                           -> go value
  where
    go = \ case
      ValObligation env party act opens due followup lest ->
        anew (ValObligation (if isLeft env then handedOver env else bound env) party act opens due followup lest)
      ValQuantified env deonton -> pure (ValQuantified (bound env) deonton)
      ValROp env op r1 r2 -> case kind of
        -- the mark tells the compound's operands that they are handed off
        -- with it ('operandHandoff')
        NextStep  -> ValROp (Map.insert lifecycleHandedUnique mark (Map.delete lifecycleScopeUnique (bound env))) op <$> traverse armedAnew r1 <*> traverse armedAnew r2
        SamePlace -> pure (ValROp (bound env) op r1 r2)
      ValHeld answer whole      -> ValHeld <$> go answer <*> go whole
      grp@ValGroup {}           -> anew grp >>= \ case
        ValQuantified env deonton -> pure (ValQuantified (if isLeft env then handedOver env else bound env) deonton)
        v                         -> pure v
      v                         -> pure v
    bound = maybe id bindLifecycle mlc
    isLeft env = kind == NextStep && (Map.member lifecycleClockUnique env || Map.member lifecyclePausedUnique env)
    -- the norm log's hand-off is this one all the same
    handedOver = maybe id (\ lc -> maybe (Map.delete lifecycleOriginUnique) (Map.insert lifecycleOriginUnique) lc.origin) mlc
    anew = case kind of { NextStep -> rearmed; SamePlace -> pure }
    -- an operand that is a value keeps its own bindings ('operandHandoff'),
    -- but one that an earlier run left waiting is armed here and not there
    -- ('leaveResidual'), as 'bindLifecycle' has it for a single obligation
    armedAnew = \ case
      ValROp env op r1 r2  -> ValROp (Map.delete lifecycleScopeUnique env) op <$> traverse armedAnew r1 <*> traverse armedAnew r2
      ValHeld answer whole -> ValHeld <$> armedAnew answer <*> armedAnew whole
      v                    -> rearmed v

-- | The lifecycle a compound's environment carries, read back under the
-- three uniques. Exact, because 'bindLifecycle' deletes the positions a
-- hand-off does not have; 'Nothing' when no obligation has handed off to
-- this environment at all (the top level).
lifecycleOf :: Environment -> Maybe Lifecycle
lifecycleOf env = do
  armed <- Map.lookup lifecycleArmingUnique env
  pure MkLifecycle
    { standing = standingIn env
    , join     = Map.lookup lifecycleJoinUnique env
    , deadline = Map.lookup lifecycleDeadlineUnique env
    , armed
    , origin   = Map.lookup lifecycleOriginUnique env
    }

-- | Hand an operand of a compound off before it is evaluated and applied:
-- push a 'Handoff' carrying the lifecycle the compound's environment holds,
-- so the operand's VALUE is rebound the way a HENCE's or LEST's value is.
-- Only an operand still written as an EXPRESSION is handed off. One already
-- reduced to a value was built by the machine in this compound's own
-- context — a fork's member ('randFoldWHNF', whose environment binds THE
-- ARMING to the EVERY's own arming for a demoted join-line deadline and
-- must keep it), or this compound's residual ('RBinOp2') — and carries the
-- bindings it needs. At the top level there is no lifecycle and nothing is
-- pushed: the operand keeps whatever its closure captured, as before.
--
-- An operand is handed off as the next step of a contract only if the
-- compound itself was, which the mark in its environment says.
operandHandoff :: Environment -> MaybeEvaluated -> Machine ()
operandHandoff env = \ case
  Left _
    | Map.member lifecycleHandedUnique env -> pushFrame (ContractFrame (Handoff NextStep (lifecycleOf env)))
    | Just lc <- lifecycleOf env           -> pushFrame (ContractFrame (Handoff SamePlace (Just lc)))
  _ -> pure ()

-- | A compound's operand is evaluated without the compound's own mark: a
-- compound written inside it, and run there by an @EVALTRACE@ of its own, was
-- not handed off.
operandEnv :: Environment -> Environment
operandEnv = Map.delete lifecycleHandedUnique

-- | The unique a lifecycle VALUE reads ('Lifecycle', §2.6 card B1): the
-- same three the anchors read.
lifecyclePointUnique :: LifecyclePoint -> Unique
lifecyclePointUnique = \ case
  LifecycleJoin     -> lifecycleJoinUnique
  LifecycleDeadline -> lifecycleDeadlineUnique
  LifecycleArming   -> lifecycleArmingUnique
  LifecycleInstant  -> lifecycleInstantUnique

-- | An obligation's environment as it is armed: THE ARMING bound to the
-- arming instant ONLY where no hand-off bound one (§2.6 card B1, "THE
-- ARMING bound only where absent"). Under a HENCE or LEST the hand-off's
-- binding stands — THE ARMING there is when the obligation this one
-- continues was entered, as a bare @OF THE ARMING@ says ('resolveAnchor'
-- falls back to 'armed' exactly where this binds it). At the top level it
-- is this obligation's own arming, so @WITHIN 5 OF (THE ARMING)@ and
-- @WITHIN 5 OF THE ARMING@ agree there too. What it cannot reach is a
-- value that never reaches an obligation: a top-level
-- @WHERE t MEANS THE ARMING@ is a thunk over the rule's environment, which
-- no arming touched. The checker refuses that where it is written
-- (refusal 8, 'L4.TypeCheck.checkLifecycle', whose 'inOwnSlots' is set at
-- exactly the slots this environment serves); the run refuses it by name
-- when forced, as the backstop.
withOwnArming :: Reference -> Environment -> Environment
withOwnArming armedAt = Map.alter (Just . fromMaybe armedAt) lifecycleArmingUnique

-- | Resolve a lifecycle anchor: the binding, or the fallback (THE ARMING with
-- no enclosing obligation is the obligation's own arming), or — for an
-- anchor the checker should have refused — a named refusal rather than a
-- scope error.
lifecycleRef :: Environment -> Anchor Resolved -> Unique -> Maybe Reference -> Machine Reference
lifecycleRef env a u fallback =
  case Map.lookup u env of
    Just r  -> pure r
    Nothing -> maybe (userException (UserError (lifecycleRefusal a))) pure fallback

-- | What the machine says when an anchor names a position that does not
-- exist here. The checker refuses what it can see ('L4.TypeCheck.checkAnchor');
-- this is the run-time's answer for the cases only a run can reveal, each
-- named: a barrier over an EMPTY cast (nobody had a deadline, and the ONCE
-- line names none), and a continuation that arrived as a VALUE and is
-- attached where the position does not exist — under a LEST for THE JOIN,
-- under an obligation with no WITHIN for THE DEADLINE, or at the top level.
-- The anchor may sit on either edge (a WITHIN, or since 2026-09-16 an
-- AFTER); the wording names the anchor, which is what was refused.
lifecycleRefusal :: Anchor Resolved -> Text
lifecycleRefusal a = Text.unwords
  [ "WITHIN … OF " <> Text.strip (prettyLayout a) <> " names a position in the life of the"
  , "obligation this one is the continuation of, and here that position does"
  , "not exist. One of: this is the HENCE of a barrier whose cast was EMPTY,"
  , "so nobody had a deadline to meet and the ONCE line names none (THE"
  , "DEADLINE); this obligation was passed as a value and attached under a"
  , "LEST, whose join never fired (THE JOIN), or under an obligation with no"
  , "WITHIN (THE DEADLINE); or it is running with no enclosing obligation at"
  , "all. Anchor it to THE ARMING or to an instant, give the enclosing"
  , "obligation the WITHIN, or guard an EVERY that may range over nobody."
  ]

-- | What the machine says when a lifecycle VALUE ('Lifecycle') is forced
-- where the position it names does not exist: the value's counterpart of
-- 'lifecycleRefusal', worded for an expression rather than an @OF@. Its
-- first cause, a noun defined at the top level and used there, is refused
-- by the checker where it is written (refusals 1 and 8,
-- 'L4.TypeCheck.checkLifecycle'), so a checked module reaches this only by
-- the other causes; the wording keeps it as the backstop.
lifecycleValueRefusal :: LifecyclePoint -> Text
lifecycleValueRefusal p = Text.unwords
  [ lifecyclePointWords p <> " was read where it names nothing: it is the"
  , Text.toLower (Text.drop 4 (lifecyclePointWords p)) <> " of the obligation an expression"
  , "sits in the HENCE or LEST of, and this one was evaluated where no"
  , "obligation had that position. One of: it was defined at the top level"
  , "(a top-level rule's WHERE, or a function's body) and used there, where no"
  , "obligation has been entered; it was passed in a value attached under a"
  , "LEST, whose join never fired (THE JOIN), or under an obligation with no"
  , "WITHIN (THE DEADLINE); or this is the HENCE of a barrier whose cast was"
  , "EMPTY, so nobody had a deadline (THE DEADLINE). Read it inside the HENCE"
  , "or LEST whose position it means, and pass it to a function as an"
  , "argument from there."
  ]

-- | An anchor's instant on the trace's clock (R-Q7C): a NUMBER as it is, a
-- DATE by its serial — the same arithmetic as @DATE_SERIAL@, not a call
-- through it. This is the ONE place the lowering is defined: 'Barrier4' (a
-- join line's anchor) applies it directly, the act line's edges apply it
-- through 'lowerInstant' (which adds the floating-clock refusal, R-X5), and
-- "L4.Lts.WhatIf" reads an unforced anchored deadline through it rather
-- than re-deriving it (LTS-VISUALISER §2.4).
anchorInstant :: WHNF -> Either Text Rational
anchorInstant = \ case
  ValNumber t -> Right t
  ValDate d   -> Right (fromIntegral (dayNumberFromDay d))
  v -> Left ("expected a NUMBER or a DATE as the anchor of a WITHIN but got: " <> prettyLayout v)

-- | A join-line anchor the checker refuses ('OnJoinLine'), met at run time.
unreachableAnchor :: Anchor Resolved -> Machine Config
unreachableAnchor a = userException (UserError (lifecycleRefusal a))

-- | Which member of an @EVERY@ a party is, in the cast register: the value as it stands,
-- with the heap address of each field. It is an identity of that value and never a party's
-- text: the roll call files it before any field has been worked out, and the member's own
-- obligation, armed with the same value, finds it again whatever has been worked out since.
-- Two equal records written apart are two members; two equal constants are one.
-- It is compared with no text of the log ('peekBearer').
memberKey :: WHNF -> Text
memberKey = partyKeyWHNF

-- | A party as a text, without evaluating any more of it. A field that is not a constant
-- prints as its heap address, evaluated or not, so this is the text of a party with no
-- fields only: it is no party's key (see 'peekBearer', 'keyParty'), and a text of the norm
-- log is never made with it.
partyKeyWHNF :: WHNF -> Text
partyKeyWHNF = \ case
  ValString t -> t
  v           -> prettyLayout v


-- | What the machine says when @BREACH BY@ is given a list with nobody in it.
emptyBreachByRefusal :: Text -> Text
emptyBreachByRefusal clause = Text.unwords
  [ "BREACH BY names an empty list, at " <> clause <> "."
  , "A breach blames at least one party: give BY a party, or a LIST with"
  , "someone in it, or leave BY out to blame nobody."
  , "(EVERY-EACH-QUANTIFIER-SPEC section 6.1, R-T3.)"
  ]

-- | STATE-AS-LEDGER M1: perform a RECORD/COMMIT/ATTEST write.
--
-- The cell has already evaluated to a 'WHNF' that must be a 'ValString'; we
-- lower it to a single-segment 'Path' (typed nested schemas are deferred).
-- We append an 'Assign' event to the ledger (D2 / Rung 3 — an APPEND, not a
-- store) and return the written value so it can chain in a HENCE continuation.
--
-- M4: own ('RECORD') writes route to the acting party's own ledger, official
-- ('COMMIT'/'ATTEST') writes route to the shared official record. The acting
-- party is read from 'getCurrentParty' (set by 'continueWithFollowup' around the
-- HENCE/LEST body) and recorded in the provenance @party@. A top-level
-- @#EVAL RECORD@ has no enclosing party, so @party@ is "" and it routes to the
-- anonymous own ledger.
--
-- M5: 'runRecord' fires the write EXACTLY ONCE per forward-eval of the 'Record'
-- node — it is reached precisely when the 'Record2' frame is popped (once). It
-- then branches on the optional HENCE continuation @mHence@:
--
--   * 'Nothing' (M1, expression position): 'continueBackward' the written value.
--   * @Just hence@ (M5, deontic step): 'continueExpr' the continuation in the
--     RECORD's lexical @env@. The 'App1 [time, events]' that the ENCLOSING
--     'continueWithFollowup' already pushed is still on the stack, so once
--     @hence@ reduces to a 'ValObligation' that 'App1' applies it to
--     @[time, events]@ — the next step scrutinizes the SAME event stream.
runRecord :: WHNF -> WHNF -> Bool -> Environment -> Maybe (Expr Resolved) -> Maybe Text -> Maybe SrcRange -> Machine Config
runRecord cellVal val isOfficial env mHence mRecipientKey site = do
  cell <- expectString cellVal
  -- Bitemporal stamps (smucclaw/l4-ide#914 §2A). Transaction time is the
  -- ROOT eval clock ('getEvalTime'): a plain EvalState field that
  -- @EVAL AS OF SYSTEM TIME@ never touches — that clause scopes reads,
  -- never writes (the audit invariant). Valid-from is the ambient fact-time
  -- axis when set (an enclosing @EVAL UNDER VALID TIME@ = an explicitly
  -- dated assertion), 'Nothing' otherwise (contemporaneous; the effective
  -- valid-from defaults to the tx day at read time, 'effectiveVt'). The
  -- axis is read through the instrumented reader per the READER CONTRACT;
  -- the enclosing force is write-poisoned by 'tellEventRouted' anyway, so
  -- the observation can never install a context-fingerprint cache entry.
  -- The whole context is stamped on the row as well ('writeCtx'), raw: it
  -- affects no value here, only where the row's value is later forced for
  -- display, and that force runs under it (see 'Provenance').
  evalNow <- getEvalTime
  mVt     <- readTcValidTime
  ctx     <- getTemporalContext
  acting  <- actingName
  path    <- currentOperand
  ledgerRef <- asks (.envLedger)
  serial  <- liftIO (atomicModifyIORef' ledgerRef storeTakeSerial)
  let prov = MkProvenance
        { party    = acting
        , source   = if isOfficial then "COMMIT"
                     else maybe "RECORD" (const "ADVISE") mRecipientKey
        , txTime   = evalNow
        , vtFrom   = mVt
        , writeCtx = ctx
        , operand  = path
        , serial
        }
      -- ADVISE: a recipient-qualified RECORD routes the write to the named
      -- recipient's own ledger ('RouteNotify recipientKey'); a bare RECORD routes
      -- to the acting party's own ledger ('RouteOwn'); COMMIT/ATTEST stays
      -- official. The recipient key was computed via 'keyParty' (Record0), the
      -- same key a cross-party RECALL reads — so write-key ≡ read-key.
      route = if isOfficial
              then RouteOfficial
              else maybe RouteOwn RouteNotify mRecipientKey
      -- the ledger the write lands in, keyed as 'tellEventRouted' keys it
      key = case route of
        RouteOfficial  -> OfficialKey
        -- keyed by now ('KeyOwnWrite'), so its name is its key
        RouteOwn       -> OwnKey acting
        RouteNotify rk -> OwnKey rk
  -- smucclaw/l4-ide#1069: rules 2, 4 and 5 of the sibling-read check, before
  -- the write. The value is printed only if it is already evaluated through
  -- and through ('peekName'): the check forces nothing.
  shown <- peekName val
  siblingCheck (checkWrite key cell prov.source serial shown site)
  tellEventRouted route (Assign [cell] val prov)
  -- N18: a write made inside an ROR's alternative can be skipped once the
  -- choice settles, unless another operand reaches it through a shared name,
  -- so the force that made it is remembered. A write outside every ROR is
  -- never skipped, and is not tracked
  scopes <- (.ssScopes) <$> readEvalRef (.siblings)
  let inRor (s, _) = maybe False ((== "ROR") . (.scOp)) (IntMap.lookup s scopes)
  when (any inRor path) $ noteCtxRead noReads {crWrites = IntSet.singleton serial}
  case mHence of
    Nothing    -> continueBackward val          -- M1: terminal / expression use
    Just hence -> do                            -- M5: become the deontic continuation
      -- its HENCE is a next step too, so a duty an earlier run left waiting
      -- begins there ('rearmed'). Under another rule's hand-off, or after
      -- another record, that frame is on the stack already
      onStack <- handoffOnTop
      unless onStack $ pushFrame (ContractFrame (Handoff NextStep Nothing))
      continueExpr env hence

-- | STATE-AS-LEDGER M1.5 / M4.5 (+ approach B): finish a RECALL (cell read)
-- against a given ledger, in the requested 'RecallMode'.
--
-- The cell has already evaluated to a 'WHNF' that must be a 'ValString'; we
-- lower it to a single-segment 'Path' (mirroring 'runRecord'). The @ledger@ is
-- chosen by the caller — the current party's own ledger (M1.5, the default), a
-- named party's own ledger (M4.5 cross-party), or the shared official record
-- (M4.5 @official's@).
--
--   * 'RecallLast' (@RECALL …@): read through the AMBIENT TEMPORAL CONTEXT
--     via 'readCellBitemporal' (smucclaw\/l4-ide#914 §2B): entries appended
--     after the system-time bound (@EVAL AS OF SYSTEM TIME@) are invisible,
--     and a fact-time point (@EVAL UNDER VALID TIME@) selects the visible
--     entry whose positional valid interval covers it. With no clause in
--     scope this degenerates to the last-write-wins projection. Result
--     @MAYBE a@: @JUST v@ when a visible entry answers, @NOTHING@ otherwise
--     — including when the cell HAS been written but the write is hidden by
--     the tx bound or postdates the vt point (a principled miss).
--   * 'RecallAll' (@RECALL ALL …@, approach B): fold every VISIBLE 'Assign'
--     (the tx bound applies; a vt point deliberately does not — ALL is a
--     whole-history projection) into a @LIST OF a@ via
--     'readCellAllBitemporal' (oldest->newest, append order), building it
--     right-to-left as 'ValCons'\/'ValNil'. Result @[]@ (ValNil) when no
--     visible entry exists — NOT @NOTHING@.
finishRead :: RecallMode -> WHNF -> LedgerKey -> Maybe SrcRange -> Ledger -> Machine Config
finishRead mode cellVal key site ledger = do
  cell <- expectString cellVal
  -- smucclaw/l4-ide#1069: rules 1 and 3 of the sibling-read check. The
  -- @key@ is the ledger the caller chose, keyed as a write to it is.
  store <- readStore
  case key of
    OwnKey party -> checkWhoseCell party store [cell]
    OfficialKey  -> pure ()
  siblingCheck (checkRead key cell (mode == RecallAll) (skippedAt store) site)
  readEvalRef (.moment) >>= traverse_ \ m -> when m.inSide (noteUnchecked m.record)
  noteCtxRead noReads {crLedgerReads = Map.singleton (readKeyOf key cell (mode == RecallAll)) site}
  -- Bitemporal read bounds (smucclaw/l4-ide#914 §2B): RECALL reads THROUGH
  -- the ambient temporal context. @EVAL AS OF SYSTEM TIME t@ hides entries
  -- appended after t (tx > t); @EVAL UNDER VALID TIME t@ selects, among
  -- visible entries, the one whose positional valid interval covers t. With
  -- neither clause in scope, tcSystemTime is the root eval clock — every
  -- entry's tx equals it, so nothing is hidden — and the valid-time axis is
  -- unset, so the fold degenerates to the historical last-write-wins
  -- projection: bare RECALL is unchanged by construction. The axes are read
  -- through the instrumented readers (READER CONTRACT): together with the
  -- 'crLedgerRead' marker they make the enclosing force WHNFWhen-cached on
  -- exactly these observations, so a SHARED thunk containing this RECALL is
  -- re-served only under an unchanged context, ledger version and acting
  -- party, and re-forced under a new one
  -- (snapshot per temporal scope — see 'noteLedgerRead').
  txBound <- readTcSystemTime
  vtBound <- readTcValidTime
  case mode of
    RecallLast ->
      -- N18: a plain RECALL does not see what a dropped ROR side wrote
      case readCellBitemporal (Just txBound) vtBound [cell] (plainView store ledger) of
        Just storedVal -> do
          valueRef <- allocateValue storedVal
          continueBackward (ValConstructor TypeCheck.justRef [valueRef])
        Nothing ->
          continueBackward (ValConstructor TypeCheck.nothingRef [])
    RecallAll -> do
      -- oldest->newest list of every VISIBLE assignment to this cell (the
      -- tx cutoff applies; a valid-time point deliberately does not — RECALL
      -- ALL is a whole-history projection). Build the spine right-to-left as
      -- ValCons cells terminating in ValNil (ValueLazy list representation):
      -- the resulting WHNF has the oldest value at the head.
      let storedVals = readCellAllBitemporal (Just txBound) [cell] ledger
      listVal <- foldrM
        (\v tailWHNF -> do
            headRef <- allocateValue v
            tailRef <- allocateValue tailWHNF
            pure (ValCons headRef tailRef))
        ValNil
        storedVals
      continueBackward listVal

-- | A bare reference to a definition in an IMPORTED module that discharge gave
-- trailing parameters.
--
-- The companion to 'matchGivens'''s under-application case, for the references
-- that never become applications at all. Discharge runs per module, so nothing
-- rewrote this reference into a call, and handing the consumer the closure gives
-- a function where a value was asked for: measured on an importer of a module
-- with a section binder, @#EVAL doubled@ printed @\<function\>@ -- silently,
-- not as an error -- and @doubled PLUS 1@ died with a runtime type error.
--
-- Reads the thunk WITHOUT forcing it. Any definition with parameters is stored
-- as a 'ValClosure' at 'WHNF' by 'evalDecide', so this needs no evaluation and
-- leaves laziness exactly as it was; anything still 'Unevaluated' is passed
-- through untouched.
--
-- Guarded exactly as 'matchGivens'' is, and for the same reason: EVERY one of
-- the closure's parameters must already be a key in its OWN captured
-- environment, which is true only of parameters discharge appended for that
-- module's section binders. An ordinary function passed as a value has
-- parameters bound nowhere, so it is returned unchanged -- including a reader
-- that still has declared parameters of its own, such as @bump@, which must
-- stay a function so its caller can apply it.
-- | Is the top of the stack an application waiting for its function?
--
-- 'App1' with a NON-empty argument list. The empty one is what
-- 'autoApplyDischargedImport' itself pushes, and must not count. Neither does
-- an 'App1Operand', which a compound pushes above its operand's application.
topFrameAppliesArguments :: Machine Bool
topFrameAppliesArguments = do
  stackRef <- asks (.stack)
  st <- liftIO (readIORef stackRef)
  pure case st.frames of
    App1 (_ : _) _ : _ -> True
    _                  -> False

-- | Is the value being evaluated about to be handed off as a next step?
handoffOnTop :: Machine Bool
handoffOnTop = do
  stackRef <- asks (.stack)
  st <- liftIO (readIORef stackRef)
  pure case st.frames of
    ContractFrame (Handoff NextStep _) : _ -> True
    _                                      -> False

-- | An 'App1Operand' as the 'App1' it stands for; every other frame as it is.
asApp1 :: Frame -> Frame
asApp1 = \ case
  App1Operand rs mTy -> App1 rs mTy
  f                  -> f

-- | The type a bare @JSONDECODE@ reference decodes into, when it is passed as
-- a function (@map JSONDECODE xs@) rather than applied where it is written
-- (smucclaw/l4-ide#1078).
--
-- A decode is otherwise typed by the node that applies it (the 'App' case,
-- 'UnaryJsonDecode'), and for a function passed on, that node is wherever it
-- is finally applied: inside the prelude's @map@ it is @f x@, whose type says
-- nothing about this call. The reference's own annotation does, once the type
-- checker has resolved it ('L4.TypeCheck.zonkDecodeTargets').
--
-- Only a target the decoder can find is used: every type it names must be a
-- type in the evaluator's entity table, the same table the decoder looks a
-- record or an enumeration up in. A type parameter (@GIVEN a IS A TYPE@)
-- never is, and a reference checked at one is common: the body of
-- @GIVEN a IS A TYPE GIVETH A FUNCTION FROM STRING TO EITHER STRING a@ is
-- stamped with that type. Using it would replace the type of the node that
-- applies the function, which can be concrete, with @a@, and stop a decode
-- that works. So anything else, an inference variable included, gives
-- 'Nothing', and the reference stays the shared builtin, as before.
jsonDecodeTargetOfReference :: Anno -> Resolved -> Machine (Maybe (Type' Resolved))
jsonDecodeTargetOfReference ann n
  | getUnique n == TypeCheck.jsonDecodeUnique
  , Anno {extra = Extension {resolvedInfo = Just (TypeInfo ty _)}} <- ann
  , Fun _ [_] (TyApp _ eitherRef [_, target]) <- ty
  , getUnique eitherRef == TypeCheck.eitherUnique = do
      entityInfo <- getEntityInfo
      let declared r = case Map.lookup (getUnique r) entityInfo of
            Just (_, TypeCheck.KnownType {}) -> True
            _ -> False
          decodable = \ case
            TyApp _ r ts -> declared r && all decodable ts
            _ -> False
      pure (if decodable target then Just target else Nothing)
  | otherwise = pure Nothing

autoApplyDischargedImport :: Reference -> Machine Config
autoApplyDischargedImport r = do
  needsIt <- dischargedImportClosure r
  if needsIt
    then do
      pushFrame (App1 [] Nothing)
      continueRef r
    else continueRef r

-- | Does this reference hold a closure that only discharge could have built --
-- every one of its parameters already a key in its OWN captured environment?
--
-- Reads the thunk without forcing it: 'evalDecide' stores any definition with
-- parameters as a 'ValClosure' at 'WHNF' already, and anything still
-- 'Unevaluated' answers 'False' and is left alone.
--
-- An ordinary function value fails this test, because its parameters are bound
-- by the application that has not happened yet, not by the environment it
-- captured. That is what keeps a genuine higher-order argument a function.
dischargedImportClosure :: Reference -> Machine Bool
dischargedImportClosure r = do
  thunk <- readThunk r
  pure case thunk of
    WHNF (ValClosure (MkGivenSig _ otns) _ closureEnv) ->
      let ps = foldMap (either (const []) (\ x -> [fst x]) . TypeCheck.isQuantifier) otns
      in not (null ps) && all (\ p -> Map.member (getUnique p) closureEnv) ps
    _ -> False

matchGivens :: Environment -> GivenSig Resolved -> Frame -> [Reference] -> Machine Environment
matchGivens closureEnv (MkGivenSig _ann otns) f es = do
  let others = foldMap (either (const []) (\x -> [fst x]) . TypeCheck.isQuantifier) otns
  matchGivens' closureEnv others f es

-- | Bind a closure's parameters to the arguments a call site supplied.
--
-- The under-applied case is 'L4.Discharge' crossing an @IMPORT@. Discharge runs
-- per module, so a definition in an IMPORTED module gains its trailing section
-- binders when THAT module is discharged, while the importer's call site — which
-- the checker saw at the callee's original arity, and which declares no binder of
-- its own to discharge — still passes only the declared arguments. Before this
-- fallback the result was
-- @Internal error: given signatures' values' lengths do not match@ on a correct
-- program: measured on the @ASSUME@ sweep's tree, six sites in
-- @legal\/regcf\/regcf-wizard.l4@, which @IMPORT@s @regcf@.
--
-- Every parameter discharge appends is a section binder of the callee's own
-- module, so its 0-ary cell is in the closure's captured environment. We
-- therefore bind only what was supplied and let @Map.union env'' env'@ at the
-- call site resolve the rest from that environment — the imported module's own
-- binder cell, which is exactly what the callee would have read before
-- discharge.
--
-- Guarded so it cannot mask a real arity error: it fires only when the call is
-- UNDER-applied and every missing parameter is a key the closure's environment
-- already holds. An ordinary parameter the writer forgot is a fresh binding that
-- no module environment carries, so it still reaches the error below — and the
-- checker rejects a genuine arity mistake long before evaluation anyway.
--
-- What it does NOT give the importer is the ability to @WITH@-supply that
-- binder: 'L4.TypeCheck.CheckEnv.sectionBinderNames' is per module, so the name
-- is not suppliable across the boundary. The importer sees whatever the imported
-- module's own binder evaluates to — its @TYPICALLY@, or \"assumed term\".
matchGivens' :: Environment -> [Resolved] -> Frame -> [Reference] -> Machine Environment
matchGivens' closureEnv ns f rs = do
  let (supplied, missing) = splitAt (length rs) ns
  if length ns == length rs
    then
      pure $ Map.fromList (zipWith (\ r v -> (getUnique r, v)) ns rs)
    else if length rs < length ns
           && all (\ n -> Map.member (getUnique n) closureEnv) missing
      then
        pure $ Map.fromList (zipWith (\ r v -> (getUnique r, v)) supplied rs)
      else do
        pushFrame f -- provides better error context
        internalException $
          RuntimeTypeError "given signatures' values' lengths do not match"

-- | Stops the run on a value that no branch of a CONSIDER matches, in terms of
-- what the drafter wrote: the CONSIDER, the clauses or the reading of a field.
noBranchFor :: Maybe PmSynthetic -> WHNF -> Machine a
noBranchFor generated val = case generated of
  Just (PmFieldRead field con)
    | Just part <- waitUntilPart val ->
        waitUntilRead part ("a value with the field " <> quotedName (MkName emptyAnno field))
    | otherwise -> userException . MissingField field con =<< writtenNF val
  Just (PmConsider g _ _) -> userException . NonExhaustivePatterns (Just g) =<< unmatchedValue val
  _                       -> userException . NonExhaustivePatterns Nothing =<< unmatchedValue val

-- | What a CONSIDER that has no branch for a value shows of it. The party or the
-- action of a WAITUNTIL, and an event that is one, are shown as what they are
-- and not as a constructor or the heap references of one: no branch that names
-- a party or an action of the declared types can match them, and a rule that
-- has one for every party or every action and no OTHERWISE reaches this when it
-- is given a WAITUNTIL (legalese/l4-ide#1308).
unmatchedValue :: WHNF -> Machine Unmatched
unmatchedValue val = case waitUntilPart val of
  Just part -> pure (UnmatchedWaitUntilPart part)
  Nothing -> case val of
    ValEvent p a t -> do
      clock <- (\ pw aw -> isJust (pw >>= waitUntilPart) && isJust (aw >>= waitUntilPart)) <$> peekWHNF p <*> peekWHNF a
      if clock
        then UnmatchedWaitUntil <$> (timeAsWritten t)
        else UnmatchedValue <$> writtenNF val
    _ -> UnmatchedValue <$> writtenNF val
 where
  -- the time of the event as it is written, where it is a number or a date
  -- already, or a literal that has not been looked at
  timeAsWritten t = readThunk t >>= \ case
    WHNF w           -> pure (shown w)
    WHNFWhen _ w _ _ -> pure (shown w)
    Unevaluated _ (Lit _ lit) _ -> shown <$> runLit lit
    Unevaluated {}   -> pure Nothing
  shown = \ case
    w@(ValNumber _) -> Just (prettyLayout w)
    w@(ValDate _)   -> Just (prettyLayout w)
    _               -> Nothing

matchBranches :: Maybe PmSynthetic -> Reference -> Environment -> [Branch Resolved] -> Machine Config
matchBranches generated scrutinee _env [] =
  -- The scrutinee has been forced by the failed branch matches, so we can
  -- usually show the actual value in the error instead of a heap reference.
  readThunk scrutinee >>= \ case
    WHNF val          -> noBranchFor generated val
    -- A context-dependent cache still holds the value the branches were
    -- matched against, so it names the scrutinee just as well as a plain
    -- 'WHNF'; we are inside that very force, so it cannot be stale here.
    WHNFWhen _ val _ _ -> noBranchFor generated val
    -- a CONSIDER with no branches at all has not looked at its scrutinee
    Unevaluated{}     -> userException (NonExhaustivePatterns Nothing (UnmatchedUnforced scrutinee))
matchBranches _generated _scrutinee env (MkBranch _ann (Otherwise _ann') e : _) =
  continueExpr env e
matchBranches generated scrutinee env (MkBranch _ann (When _ann' pat) e : branches) = do
  pushFrame (ConsiderWhen1 generated scrutinee e branches env)
  continuePattern scrutinee env pat

matchPattern :: Reference -> Environment -> Pattern Resolved -> Machine Config
matchPattern scrutinee _env (PatVar _ann n) = do
  continueBackward (ValEnvironment (Map.singleton (getUnique n) scrutinee))
matchPattern scrutinee _env (PatApp _ann n [])
  | getUnique n == TypeCheck.emptyUnique = do -- pattern for the empty list
  pushFrame PatNil0
  continueRef scrutinee
matchPattern scrutinee env (PatCons _ann p1 p2) = do
  pushFrame (PatCons0 p1 env p2 )
  continueRef scrutinee
matchPattern scrutinee env (PatApp _ann n ps) = do
  pushFrame (PatApp0 n env ps)
  continueRef scrutinee
matchPattern scrutinee env (PatExpr _ann expr) = do
  pushFrame (PatLit0 env expr)
  continueRef scrutinee
matchPattern scrutinee _env (PatLit _ann lit) = do
  pushFrame $ PatLit1 case lit of
    NumericLit _ n -> ValNumber n
    StringLit _ s -> ValString  s
  continueRef scrutinee

-- | This unwinds the stack until it finds the enclosing pattern match and then resumes.
patternMatchFailure :: Machine Config
patternMatchFailure = withPoppedFrame $ \ case
  Nothing ->
    internalException UnhandledPatternMatch
  Just (ConsiderWhen1 generated scrutinee _ branches env) ->
    continueBranches generated scrutinee env branches
  -- we have unwound the frame that would reenter when scrutinizing the event
  Just (ContractFrame (Contract11 ActionDoesn'tmatch {..})) -> do
    -- P2b: the action pattern did not match; next event.
    whenDeonticLog \ l -> do
      stamp <- case time of
        ValNumber t -> pure t
        v -> internalException $ RuntimeTypeError $ "expected a NUMBER but got: " <> prettyLayout v
      ev <- eventKeyAt stamp (Just ev'party) ev'act
      logStep l (plainStep (Just stamp) (Just ev) (scrutinyOf ev'reoffered ev'relooked WitnessedOnly) norm ActionMismatch)
    -- an act that is not the one that is owed moves the clock of the contract too
    noteHorizon time
    newTime <- allocateValue time
    pushFrame $ ContractFrame $ Contract1 ScrutinizeEvents {party = Right party, time = newTime, ..}
    continueRef events
  -- an in-step compound's paused operands are dropped with it, so their
  -- blackholed thunks must be made forcible again
  Just (Lockstep ls) -> do
    unwindLockstep ls
    patternMatchFailure
  Just (RestoreBehind n) -> do
    restoreBehind n
    patternMatchFailure
  Just _ ->
    patternMatchFailure

-- | A pattern frame met an unknown where it needed a constructor or a list.
--
-- Under the regulative action matcher this is Stuck, naming the unknown
-- (smucclaw/l4-ide#999): failing the match would move on to the next
-- event, which asserts that the act was not this one, and nothing says so.
-- Under a @CONSIDER@ (and so a record selector, a one-branch @CONSIDER@) it
-- is Stuck too: failing the match would hand the unknown to the next branch,
-- where a catch-all takes it silently, or would report an exhaustive
-- @CONSIDER@ as having no branch for it (UNKNOWN-EVALUATION-SPEC §8 step 1).
-- The exception is a sub-pattern still to be matched that is already KNOWN
-- to clash, with every sub-pattern the match would reach before it already
-- known to match; then the branch cannot match whatever the unknown is, and
-- the match fails exactly as for any mismatch ('metUnknown').
patternMetUnknown :: NonEmpty Term -> Machine Config
patternMetUnknown ns = metUnknown >>= \ case
  BranchMayMatch -> stuckOn ns
  BranchClashes  -> patternMatchFailure

-- | What a pattern that met an unknown is to do. The literal patterns
-- ('PatLit1') ask too, and on 'BranchMayMatch' leave the raising to their
-- comparison, which names an unknown on either side.
data MetUnknown
  = BranchClashes
    -- ^ a sub-pattern still to be matched already clashes: fail the match
  | BranchMayMatch
    -- ^ the branch may match, depending on the unknown: it is Stuck

-- | Decide 'MetUnknown' by reading the stack, without popping it, down to the
-- frame 'patternMatchFailure' would unwind to. The sub-patterns still to be
-- matched sit in the 'PatApp1' and 'PatCons1' frames between here and that
-- handler, innermost first, which is the order the match would take them, and
-- the refinement ('anyKnownClash') does not depend on which handler it is.
metUnknown :: Machine MetUnknown
metUnknown = do
  stack <- liftIO . readIORef =<< asks (.stack)
  -- the handler is the frame 'patternMatchFailure' would unwind to
  case break isMatchHandler stack.frames of
    (pending, handler : _) | metUnknownHandled handler -> do
      clash <- anyKnownClash (concatMap pendingPositions pending)
      pure (if clash then BranchClashes else BranchMayMatch)
    -- No handler: every pattern match is rooted at one, so this cannot
    -- happen, and failing the match reports 'UnhandledPatternMatch'.
    _ -> pure BranchClashes
  where
    isMatchHandler = \ case
      ConsiderWhen1{}              -> True
      ContractFrame (Contract11 _) -> True
      _                            -> False
    pendingPositions = \ case
      PatApp1 _ _ rps -> rps
      PatCons1 rf _ p -> [(rf, p)]
      _               -> []

-- | The handlers under which an unknown met by a pattern is Stuck rather than
-- a failed match: the regulative action matcher, and a @CONSIDER@ (by
-- UNKNOWN-EVALUATION-SPEC §8 step 1).
metUnknownHandled :: Frame -> Bool
metUnknownHandled = \ case
  ContractFrame (Contract11 _) -> True
  ConsiderWhen1{}              -> True
  _                            -> False

-- | What reading a pending position tells us, without forcing anything.
data PendingVerdict
  = KnownClash  -- ^ the match would fail here, whatever any unknown is
  | KnownMatch  -- ^ the match would succeed here, forcing nothing new
  | Undecided   -- ^ the match would have to force something to say

-- | Whether the pending positions, taken in the order the match would take
-- them, reach a KNOWN clash before anything the match would have to force.
--
-- Cells are read, never forced: a check made only so that a mismatch stays a
-- mismatch must not raise or diverge where the match itself would not have.
-- And the scan stops at the first position it cannot decide, rather than
-- looking past it for a later clash, because the match would force that
-- position first, and forcing it can refuse, raise or diverge. Skipping it
-- would answer "no match" for every value of the unknown when some values
-- would refuse: with @tbd MEANS REFUSE ...@, the event @Send3 k tbd Wholesale@
-- against @MUST Send3 Retail 7 Retail@ refuses when @k@ is @Retail@, so it is
-- Stuck, not passed over.
--
-- A position is decided when its cell is already a value, or an unevaluated
-- literal; a variable pattern binds without looking, so it always matches.
-- A context-dependent cache ('WHNFWhen') is not trusted, since it may not hold
-- for this context, and a pattern expression other than a literal would be
-- evaluated, so neither is decided.
--
-- So the refinement is conservative. A computed argument (@2 PLUS 3@), or a
-- list longer than the pattern whose tail is not yet evaluated, is Stuck
-- rather than skipped, and whether a position counts as decided can depend on
-- whether something else has already forced its cell. Either way a clash is
-- claimed only where the match, run in order, would reach one.
anyKnownClash :: [(Reference, Pattern Resolved)] -> Machine Bool
anyKnownClash positions = pendingVerdict positions >>= \ case
  KnownClash -> pure True
  _          -> pure False

-- | The positions in matching order: the first that is not 'KnownMatch' is
-- the answer.
pendingVerdict :: [(Reference, Pattern Resolved)] -> Machine PendingVerdict
pendingVerdict = \ case
  [] -> pure KnownMatch
  ((rf, p) : rest) -> knownClash rf p >>= \ case
    KnownMatch -> pendingVerdict rest
    verdict    -> pure verdict

knownClash :: Reference -> Pattern Resolved -> Machine PendingVerdict
knownClash rf pat = case pat of
  PatVar{} -> pure KnownMatch
  PatExpr _ e | not (isLiteral e) -> pure Undecided
  _ -> readThunk rf >>= \ case
    WHNF v                      -> verdictOn v
    -- the placeholder a recorded part holds for a reader that evaluates nothing is no text
    -- anyone wrote ('laterPlaceholder', legalese/l4-ide#1376)
    Unevaluated _ e _ | isLaterPlaceholder e -> pure Undecided
    Unevaluated _ (Lit _ lit) _ -> verdictOn =<< runLit lit
    Unevaluated{}               -> pure Undecided
    WHNFWhen{}                  -> pure Undecided
  where
    isLiteral = \ case
      Lit{} -> True
      _     -> False
    verdictOn v = case pat of
      PatApp _ n []
        | getUnique n == TypeCheck.emptyUnique -> pure case v of
            ValNil    -> KnownMatch
            ValCons{} -> KnownClash
            _         -> Undecided
      PatApp _ n ps -> case v of
        ValConstructor n' rfs
          | sameResolved n n' -> pendingVerdict (zip rfs ps)
          | otherwise         -> pure KnownClash
        _ -> pure Undecided
      PatCons _ p1 p2 -> case v of
        ValNil        -> pure KnownClash
        ValCons r1 r2 -> pendingVerdict [(r1, p1), (r2, p2)]
        _             -> pure Undecided
      PatLit _ lit          -> pure (literalVerdict lit v)
      PatExpr _ (Lit _ lit) -> pure (literalVerdict lit v)
      PatExpr{}             -> pure Undecided
      PatVar{}              -> pure KnownMatch
    literalVerdict lit v = case (lit, v) of
      (NumericLit _ n, ValNumber m) -> if n == m then KnownMatch else KnownClash
      (StringLit _ s, ValString t)  -> if s == t then KnownMatch else KnownClash
      _                             -> Undecided

runLit :: Lit -> Machine WHNF
runLit (NumericLit _ann num) = pure (ValNumber num)
runLit (StringLit _ann str)  = pure (ValString str)

expect1 :: [a] -> Machine a
expect1 = \ case
  [x] -> pure x
  xs -> internalException (RuntimeTypeError $ "Expected 1 argument, but got " <> Text.textShow (length xs))

expect2 :: [a] -> Machine (a, a)
expect2 = \ case
  [x, y] -> pure (x, y)
  xs -> internalException (RuntimeTypeError $ "Expected 2 arguments, but got " <> Text.textShow (length xs))

expect3 :: [a] -> Machine (a, a, a)
expect3 = \ case
  [x, y, z] -> pure (x, y, z)
  xs -> internalException (RuntimeTypeError $ "Expected 3 arguments, but got " <> Text.textShow (length xs))

-- | The party or the action of a WAITUNTIL, if this value is one: the two
-- constructors that stand in an event whatever its party and action types are
-- ('ValNeverMatchesParty', 'ValNeverMatchesAct'). A rule that reads events can
-- be given a WAITUNTIL, and uses what it reads at the type it declared; these
-- two are neither a STRING nor a NUMBER nor anything else but themselves, so
-- anything but a comparison for equality, which says no, has nothing to work
-- on (legalese/l4-ide#1163).
waitUntilPart :: WHNF -> Maybe Text
waitUntilPart = \ case
  ValNeverMatchesParty -> Just "party"
  ValNeverMatchesAct   -> Just "action"
  _                    -> Nothing

-- | What a rule that uses the party or the action of a WAITUNTIL is told:
-- the part, and what it was used as.
waitUntilRead :: Text -> Text -> Machine a
waitUntilRead part need = userException (WaitUntilPartUsed part need)

-- | An internal type error for a value that is not of the type the machine
-- needed, unless a value that is not is the party or the action of a WAITUNTIL,
-- which is the rule's to be told ('waitUntilRead') and not a bug to report.
-- The text names what was needed, as the internal message does.
typeMismatch :: [WHNF] -> Text -> Text -> Machine a
typeMismatch vals need msg = case mapMaybe waitUntilPart vals of
  part : _ -> waitUntilRead part need
  []       -> internalException (RuntimeTypeError msg)

expectNumber :: WHNF -> Machine Rational
expectNumber = \ case
  ValNumber f -> pure f
  v | Just ns <- unknownNames v -> stuckOn ns
  v -> typeMismatch [v] "a NUMBER" $ "expected a NUMBER but got: " <> prettyLayout v

expectString :: WHNF -> Machine Text
expectString = \ case
  ValString f -> pure f
  v | Just ns <- unknownNames v -> stuckOn ns
  v -> typeMismatch [v] "a STRING" $ "expected a STRING but got: " <> prettyLayout v

expectDateValue :: WHNF -> Machine Time.Day
expectDateValue = \ case
  ValDate d -> pure d
  ValNumber serial -> pure (Time.utctDay (serialToUTCTime serial))
  v | Just ns <- unknownNames v -> stuckOn ns
  v -> typeMismatch [v] "a DATE" $ "expected a DATE but got: " <> prettyLayout v

expectInteger :: BinOp -> Rational -> Machine Integer
expectInteger op n = do
  case isInteger n of
    Nothing -> userException (NotAnInteger op n)
    Just i -> pure i

-- | A number as a place in a text. One too long for an Int is a place past
-- every text, and not the one it comes to as an Int.
placeInText :: Rational -> Int
placeInText = fromInteger . max (toInteger (minBound :: Int)) . min (toInteger (maxBound :: Int)) . floor

expectWhole :: Text -> Rational -> Machine Integer
expectWhole label n =
  case isInteger n of
    Nothing -> userException $ UserError $ label <> ", but got: " <> prettyRatio n
    Just i -> pure i

-- | Extract field names from a constructor's function type
-- The constructor type is typically: forall args. (field1: Type1, field2: Type2, ...) -> ResultType
extractFieldNames :: Type' Resolved -> Machine [Text]
extractFieldNames ty = case ty of
  -- Strip forall quantifier if present
  Forall _ _ innerTy -> extractFieldNames innerTy
  -- Extract field names from function arguments
  Fun _ argTypes _resultTy -> do
    pure $ mapMaybe getFieldName argTypes
  -- Not a function type - might be a nullary constructor
  _ -> pure []
  where
    getFieldName :: OptionallyNamedType Resolved -> Maybe Text
    getFieldName (MkOptionallyNamedType _ maybeName _ty) =
      nameToText . TypeCheck.getName <$> maybeName

-- | Extract both field names AND types from a constructor's function type
-- This is needed for type-directed JSON decoding of nested structures
extractFieldNamesAndTypes :: Type' Resolved -> Machine [(Text, Type' Resolved)]
extractFieldNamesAndTypes ty = case ty of
  -- Strip forall quantifier if present
  Forall _ _ innerTy -> extractFieldNamesAndTypes innerTy
  -- Extract field names and types from function arguments
  Fun _ argTypes _resultTy -> do
    pure $ mapMaybe getFieldNameAndType argTypes
  -- Not a function type - might be a nullary constructor
  _ -> pure []
  where
    getFieldNameAndType :: OptionallyNamedType Resolved -> Maybe (Text, Type' Resolved)
    getFieldNameAndType (MkOptionallyNamedType _ maybeName fieldType) =
      case maybeName of
        Just name -> Just (nameToText (TypeCheck.getName name), fieldType)
        Nothing -> Nothing

-- | A JSON value the typed decoder cannot make into the type it was asked
-- for. Each caller of this used to fall back to the untyped
-- 'jsonValueToWHNF', which turns an object into @NOTHING@ and passes a string
-- or a number through as itself: a value of the wrong type, carried on with no
-- error, so that a rule reaching an @OTHERWISE@ answered with that branch and
-- @l4 batch@ reported success (smucclaw/l4-ide#1012).
cannotDecode :: DecodeAt -> Text -> Aeson.Value -> Text -> Machine a
cannotDecode at typeName jsonValue why =
  userException $ UserError $
    couldNotDecodeText (TE.decodeUtf8 (BS.toStrict (Aeson.encode jsonValue))) typeName (atField at) why

-- | Check if a constructor type is nullary (no arguments) and returns the given type
-- Used for enum (ONE OF) type detection
isNullaryConstructorReturning :: Type' Resolved -> Resolved -> Bool
isNullaryConstructorReturning conType targetTypeRef = case conType of
  -- Strip forall quantifier if present
  Forall _ _ innerTy -> isNullaryConstructorReturning innerTy targetTypeRef
  -- If it's a function type, it's not nullary
  Fun {} -> False
  -- If it's directly a type application, check if it matches our target
  -- (a type that takes types too: Skip in Pick a IS ONE OF Skip, Take ...)
  TyApp _ tyRef _ -> getUnique tyRef == getUnique targetTypeRef
  -- Other cases: not a match
  _ -> False

-- | Encode an L4 value to JSON string
encodeValueToJson :: WHNF -> Machine Text
encodeValueToJson = \case
  ValString s -> pure $ "\"" <> escapeJson s <> "\""
  ValNumber n
    | denominator n == 1 -> pure $ Text.pack $ show (numerator n)
    | otherwise -> pure $ Text.pack $ show (fromRational n :: Double)
  ValBool True -> pure "true"
  ValBool False -> pure "false"
  -- A DATE and a TIME are written as strings in the text form the language
  -- prints them in (@2026-01-31@, @10:30:00@), and a DATETIME as RFC 3339 in
  -- UTC, whatever its own zone (@2026-01-31T10:30:00Z@), the one text every
  -- writer of a DATETIME uses (W1, option B: smucclaw/l4-ide#1083).
  -- 'parseDateText' and 'parseTimeText' read the first two back at the same
  -- type, and 'readDatetime' the third (the text ends in @Z@, so the instant
  -- is the one written).
  ValDate day -> pure $ quoted (formatDateIso day)
  ValTime tod -> pure $ quoted (formatTimeOfDayExact tod)
  ValDateTime utc _tz -> pure $ quoted (formatUTCTimeIsoExact utc)
  ValNil -> pure "[]"
  ValCons _x _xs ->
    -- This should not be reached as lists are handled in runBuiltin with frames
    internalException $ RuntimeTypeError "Internal error: ValCons should be handled by frame-based evaluation in runBuiltin"
  ValConstructor conRef []
    | nameToText (TypeCheck.getName conRef) == "NOTHING" -> pure "null"
    | nameToText (TypeCheck.getName conRef) == "TRUE" -> pure "true"
    | nameToText (TypeCheck.getName conRef) == "FALSE" -> pure "false"
    | otherwise -> pure $ "\"" <> escapeJson (nameToText (TypeCheck.getName conRef)) <> "\""
  -- Note: For constructors with fields, we can't encode them directly within encodeValueToJson
  -- because we need to evaluate (force) each field reference. This requires frames.
  -- So constructors are handled in runBuiltin where we can push frames.
  ValConstructor conRef _fields -> do
    internalException $ RuntimeTypeError $
      "Internal error: Constructor encoding should be handled in runBuiltin, not encodeValueToJson: " <>
      nameToText (TypeCheck.getName conRef)
  -- an unknown cannot be encoded, and it is not an internal error either
  v | Just ns <- unknownNames v -> stuckOn ns
  val -> internalException $ RuntimeTypeError $ "Cannot encode value to JSON: " <> prettyLayout val
  where
    quoted :: Text -> Text
    quoted t = "\"" <> escapeJson t <> "\""

-- | A text as the inside of a JSON string, the quotes left off: a quote, a
-- backslash and every control character are escaped, as RFC 8259 requires,
-- so a string value, an object's key and a constructor's name used as a key
-- all come out as valid JSON. It escaped only the quote, the backslash, and
-- newline, return and tab, and object keys were written as they stood, so a
-- constructor or a field named with a quote gave text no JSON reader takes.
escapeJson :: Text -> Text
escapeJson = Text.concatMap \case
  '"' -> "\\\""
  '\\' -> "\\\\"
  '\n' -> "\\n"
  '\r' -> "\\r"
  '\t' -> "\\t"
  c | Char.ord c < 0x20 ->
        Text.pack ['\\', 'u', '0', '0', Char.intToDigit (Char.ord c `div` 16), Char.intToDigit (Char.ord c `mod` 16)]
    | otherwise -> Text.singleton c

-- | Decode JSON string to L4 value wrapped in EITHER
-- Returns LEFT errorMsg on parse error, RIGHT value on success
-- | Type-directed JSON decoding - uses type information to construct proper records
decodeJsonToValueTyped :: Text -> Type' Resolved -> Machine WHNF
decodeJsonToValueTyped jsonStr ty = do
  decodeJsonText jsonStr >>= \case
    Left err -> do
      -- Parse error: return LEFT errorMsg
      errorRef <- allocateValue (ValString (Text.pack err))
      pure $ ValConstructor TypeCheck.leftRef [errorRef]
    Right jsonValue -> do
      -- Parse success: convert to L4 value using type information and wrap in RIGHT
      at <- decodeRoot ty
      l4Value <- jsonValueToWHNFTyped at jsonValue ty
      valueRef <- allocateValue l4Value
      pure $ ValConstructor TypeCheck.rightRef [valueRef]

-- | Where in a JSON value the typed decoder is: the type the decode started
-- from, and the path of field names (and list indices) down to here. The path
-- names a field in an error, and is where a default that the decoder filled is
-- reported ('Presumed').
data DecodeAt = MkDecodeAt
  { decodeFrom :: !Text
  , fieldPath  :: ![Text]
  , isRequest  :: !Bool
    -- ^ whether this is the request's own decode ('EvalState.requestRecord')
  }

-- | The start of a decode at a type. It is the request's when the type is
-- the record this evaluation decodes its request into.
decodeRoot :: Type' Resolved -> Machine DecodeAt
decodeRoot ty = do
  rr <- asks (.requestRecord)
  owners <- asks (.recordOwners)
  let isRequest = case (rr, ty) of
        (Just r, TyApp _ tyRef []) -> nameToText (TypeCheck.getName tyRef) == r
        _                          -> False
      -- a record declared under a heading is named behind it, as a WITH default
      -- is, whichever way the decode site spelled the type
      root = case ty of
        TyApp _ tyRef [] | Just owner <- Map.lookup (getUnique tyRef) owners -> owner
        _                                                                    -> prettyLayout ty
  pure (MkDecodeAt root [] isRequest)

-- | @ for field 'a.b'@, or nothing at the root of the decode.
atField :: DecodeAt -> Text
atField at
  | null at.fieldPath = ""
  | otherwise         = " for field '" <> renderPresumedPath at.fieldPath <> "'"

-- | The value of a @TYPICALLY@ default, which is a literal ('L4.TypeCheck.isTypicallyLiteral'):
-- a number, a string, or a nullary constructor. 'Nothing' for anything else,
-- which the checker does not admit: HAIRCUT (2026-10-12) ruled that a default
-- is a literal, so expression defaults (R8 rule 3, W7) are withdrawn.
typicallyLiteralValue :: Expr Resolved -> Maybe WHNF
typicallyLiteralValue = \ case
  Lit _ (NumericLit _ r) -> Just (ValNumber r)
  Lit _ (StringLit _ t)  -> Just (ValString t)
  App _ r []             -> Just (ValConstructor r [])
  _                      -> Nothing

-- | Convert Aeson Value to L4 WHNF using type information
-- This function recursively handles nested structures: lists of records, records containing records, etc.
jsonValueToWHNFTyped :: DecodeAt -> Aeson.Value -> Type' Resolved -> Machine WHNF
jsonValueToWHNFTyped at jsonValue ty0 = do
  -- a synonym decodes as what it stands for (a synonym for MAYBE X as MAYBE X)
  ty <- expandTypeSynonyms ty0
  case ty of
    -- Handle LIST OF α
    TyApp _anno listRef [elementType]
      | nameToText (TypeCheck.getName listRef) == "LIST" -> do
        case jsonValue of
          Aeson.Array vec -> do
            -- Recursively decode each element with the element type
            let values = Vector.toList vec
            jsonListToWHNFTyped at values elementType
          _ -> do
            userException $ UserError $
              "Expected JSON array to decode to LIST type" <> atField at <> ", but got: " <> jsonForMessage jsonValue

    -- Handle MAYBE α
    TyApp _anno maybeRef [innerType]
      | nameToText (TypeCheck.getName maybeRef) == "MAYBE" -> do
        case jsonValue of
          Aeson.Null ->
            -- JSON null maps to NOTHING
            pure $ ValConstructor TypeCheck.nothingRef []
          _ -> do
            -- Non-null value: decode and wrap in JUST
            innerVal <- jsonValueToWHNFTyped at jsonValue innerType
            innerRef <- allocateValue innerVal
            pure $ ValConstructor TypeCheck.justRef [innerRef]

    -- An EITHER is read only in the form Meng ruled for the wire on 2026-10-15
    -- (card J3, "Wire Form of Sums", option B), the one the service publishes
    -- and JSONENCODE writes (card E1b, option (a), condition 1): an object with
    -- the side as its one key and an array of one value under it,
    -- {"LEFT": [v]} or {"RIGHT": [v]}, the value decoded at the type of that
    -- side. The array keeps a payload that is itself a list apart from the
    -- wrapper. Anything else, a bare value, {"RIGHT": 5} without the array, or
    -- an object with both keys or neither, is refused, as a value of the wrong
    -- JSON type is for a NUMBER: read without its side, it reached the rule as
    -- a value its type does not allow, and a CONSIDER on it fell through to its
    -- OTHERWISE (review of #779, 2026-11-17; smucclaw/l4-ide#1084, where it
    -- decoded to NOTHING).
    --
    -- Two readers of this came together in the sync of main into unstable, #779's
    -- and #859's, which read the same form. This is #779's, with its message, as
    -- main has it; from #859 it takes the path of the value, e.RIGHT[0], as a list
    -- element is at e[0] (decided by Claude 2026-12-05, pending Meng's review).
    TyApp _anno eitherRef [leftType, rightType]
      | getUnique eitherRef == TypeCheck.eitherUnique ->
        case eitherSide jsonValue of
          Just (conRef, sideType, key, v) -> do
            let payloadAt = at { fieldPath = at.fieldPath <> [key, "[0]"] }
            sideVal <- jsonValueToWHNFTyped payloadAt v sideType
            sideRef <- allocateValue sideVal
            pure $ ValConstructor conRef [sideRef]
          Nothing ->
            userException $ UserError $
              "Expected an EITHER written {\"LEFT\": [value]} or {\"RIGHT\": [value]}" <> atField at <> " but got: " <> jsonForMessage jsonValue
      where
        eitherSide = \case
          Aeson.Object obj
            | [(key, Aeson.Array vec)] <- KeyMap.toList obj
            , [v] <- Vector.toList vec ->
                case Key.toText key of
                  "LEFT" -> Just (TypeCheck.leftRef, leftType, "LEFT", v)
                  "RIGHT" -> Just (TypeCheck.rightRef, rightType, "RIGHT", v)
                  _ -> Nothing
          _ -> Nothing

    -- A declared type given types (Box OF NUMBER): read as the type is, with
    -- what it is given put in place of its parameters in each constructor's
    -- fields (review of #779, 2026-11-20: without them, every form of such a
    -- type that the schemas publish decoded to NOTHING).
    TyApp _anno tyRef args@(_ : _) -> jsonValueToDeclared at tyRef args jsonValue

    -- Handle custom record types and primitives: TyApp conRef []
    TyApp _anno tyRef [] -> do
      let typeName = nameToText (TypeCheck.getName tyRef)

      -- Handle primitive types first
      case typeName of
        "STRING" -> do
          case jsonValue of
            Aeson.String s -> pure $ ValString s
            _ -> userException $ UserError $
                  "Expected JSON string" <> atField at <> " but got: " <> jsonForMessage jsonValue
        "NUMBER" -> do
          case jsonValue of
            Aeson.Number _ -> jsonNumberToWHNF jsonValue
            _ -> userException $ UserError $
                  "Expected JSON number" <> atField at <> " but got: " <> jsonForMessage jsonValue
        "BOOLEAN" -> do
          case jsonValue of
            Aeson.Bool b -> pure $ if b then ValBool True else ValBool False
            _ -> userException $ UserError $
                  "Expected JSON boolean" <> atField at <> " but got: " <> jsonForMessage jsonValue
        "DATE" -> do
          -- DATE fields in JSON should be ISO-8601 strings (YYYY-MM-DD)
          case jsonValue of
            Aeson.String s -> do
              case jsonDateText s of
                Just day -> pure $ ValDate day
                Nothing -> userException $ UserError $
                  "Could not parse date string '" <> s <> "'. Expected format: YYYY-MM-DD"
            _ -> userException $ UserError $
                  "Expected JSON string for DATE" <> atField at <> " but got: " <> jsonForMessage jsonValue
        "TIME" -> do
          -- TIME fields in JSON should be strings (HH:MM:SS or HH:MM)
          case jsonValue of
            Aeson.String s -> do
              case jsonTimeText s of
                Just tod -> pure $ ValTime tod
                Nothing -> userException $ UserError $
                  "Could not parse time string '" <> s <> "'. Expected format: HH:MM:SS or HH:MM"
            _ -> userException $ UserError $
                  "Expected JSON string for TIME" <> atField at <> " but got: " <> jsonForMessage jsonValue
        "DATETIME" -> do
          -- DATETIME fields in JSON should be ISO-8601 strings: the one reader
          -- of a DATETIME from text ('readDatetimeText'). A zone the text names
          -- is the DATETIME's zone; otherwise the document's is, and that read
          -- is instrumented ('evalReadDatetime': the tz affects the result
          -- value, T6)
          case jsonValue of
            Aeson.String s -> do
              evalReadDatetime s >>= \case
                Right (utc, tzName) -> pure $ ValDateTime utc tzName
                Left refusal -> userException $ UserError refusal
            _ -> userException $ UserError $
                  "Expected JSON string for DATETIME" <> atField at <> " but got: " <> jsonForMessage jsonValue

        -- Not a primitive, check if it's a custom record type
        _ -> jsonValueToDeclared at tyRef [] jsonValue

    -- For other types, fall back to generic decoding
    _ -> jsonValueToWHNF jsonValue

-- | A value of a declared type, given what the type is given ('instantiate').
jsonValueToDeclared :: DecodeAt -> Resolved -> [Type' Resolved] -> Aeson.Value -> Machine WHNF
jsonValueToDeclared at tyRef args jsonValue = do
          -- For record types, we need to find the constructor with the same name
          entityInfo <- getEntityInfo
          let typeName = nameToText (TypeCheck.getName tyRef)

          -- First check if this is a type
          case Map.lookup (getUnique tyRef) entityInfo of
            Nothing ->
              -- The type's declaration is not among those the evaluator can
              -- see (a choice type under a § section is one way to get here,
              -- smucclaw/l4-ide#947). See 'cannotDecode' for why this is an
              -- error rather than an untyped decode.
              cannotDecode at typeName jsonValue $
                "the decoder cannot find the declaration of " <> typeName
            Just (typeNameRef, _checkEntity)
              -- A type with a constructor that carries fields, other than a
              -- record's one constructor named like the type, is written tagged:
              -- a constructor that carries fields is {"Card": {its fields}},
              -- one that carries none its name, "Cash" (the wire-form bench, card
              -- J1, option A; HATBOX, Meng, 2026-11-18). Anything else is refused,
              -- as a value of the wrong JSON type is for a NUMBER.
              | ctors <- [ (u, n, instantiate args t) | (u, n, t) <- constructorsOf entityInfo tyRef ]
              , any (\(_, _, conType) -> not (isNullaryConstructorReturning conType tyRef)) ctors
              , not (isRecordShaped typeNameRef ctors) ->
                  jsonValueToTagged at (getUnique tyRef) typeNameRef ctors jsonValue
            -- A type none of whose constructors carries fields, other than a
            -- type with one constructor named like it (DECLARE Unit IS ONE OF
            -- Unit, read below), is an enumeration: it is written as the name
            -- of one of its constructors, "Landlord", as both schemas publish
            -- it and JSONENCODE writes it. Anything else, a name it does not
            -- have or a value that is not a string, is refused, as it is for
            -- every other kind of type. It reached the rule as it stood, so a
            -- CONSIDER on it found no branch, and one that ends in OTHERWISE
            -- answered it (review of #779, 2026-11-21).
            Just (typeNameRef, _checkEntity)
              | ctors@(_ : _) <- constructorsOf entityInfo tyRef
              , all (\(_, _, conType) -> isNullaryConstructorReturning conType tyRef) ctors
              , not (isRecordShaped typeNameRef ctors) ->
                  jsonValueToEnumeration at typeNameRef ctors jsonValue
            Just (typeNameRef, _checkEntity) -> do
              -- Now look for a constructor with the same name
              let constructors = Map.toList entityInfo
                  matchingConstructor = listToMaybe
                    [ (unique, name, conType)
                    | (unique, (name, TypeCheck.KnownTerm conType Constructor)) <- constructors
                    , nameToText (TypeCheck.getName name) == nameToText (TypeCheck.getName typeNameRef)
                    ]
                    & fmap (\(u, n, t) -> (u, n, instantiate args t))

              case matchingConstructor of
                -- No constructor named like the type, and, after the cases
                -- above, none of its own: a type declared with no body, or one
                -- the table does not know. It is refused, as every value the
                -- typed decoder cannot make into its type is ('cannotDecode',
                -- smucclaw/l4-ide#1012). #779 read it as JSON is read without
                -- a type (decided by Claude 2026-12-04, pending Meng's review).
                Nothing ->
                  cannotDecode at typeName jsonValue (choiceExpectation typeName [] [])
                Just (conUnique, conName, conType) -> do
                  -- Construct a Resolved reference for the constructor
                  let conRef = Def conUnique conName
                  case jsonValue of
                    Aeson.Object obj -> decodeConstructorFields at (getUnique tyRef) conRef conType obj
                    -- A constructor that carries no fields, named like its
                    -- type, is also read as its name, which is how JSONENCODE
                    -- writes it and the schemas publish one declared IS ONE OF
                    -- (DECLARE Unit IS ONE OF Unit): so "Unit" is read on every
                    -- path and JSONENCODE's output reads back. The entity table
                    -- cannot tell it from DECLARE Unit HAS, which this reads so
                    -- too (assumed, not ruled; review of #779, 2026-11-19).
                    Aeson.String s
                      | isNullaryConstructorReturning conType tyRef
                      , s == nameToText (TypeCheck.getName conName) ->
                          pure $ ValConstructor conRef []
                    -- Anything else is refused, naming the type and the form
                    -- it is read in, as the service's check names it
                    -- ('recordFormMessage'): one whose constructor carries no
                    -- fields is the string of its name, published so, and one
                    -- that carries fields is an object of them. It said
                    -- "record type" for both, though the first is published
                    -- as a string (review of #779, 2026-11-20).
                    _ | isNullaryConstructorReturning conType tyRef ->
                          userException $ UserError $
                            "Expected a `" <> typeText <> "`" <> atField at <> " written as the string \"" <> typeText
                              <> "\", the name of its constructor, but got: " <> jsonForMessage jsonValue
                      | otherwise -> do
                          fields <- extractFieldNamesAndTypes conType
                          userException $ UserError $
                            "Expected a `" <> typeText <> "`" <> atField at <> " written as an object of its fields ("
                              <> Text.intercalate ", " (map fst fields) <> "), but got: " <> jsonForMessage jsonValue
                 where
                  typeText = nameToText (TypeCheck.getName typeNameRef)

-- | The constructors of a declared type, from the entity info: each one's
-- unique, name and type.
constructorsOf :: EntityInfo -> Resolved -> [(Unique, Name, Type' Resolved)]
constructorsOf entityInfo tyRef =
  [ (unique, name, conType)
  | (unique, (name, TypeCheck.KnownTerm conType Constructor)) <- Map.toList entityInfo
  , constructorResult conType == Just (getUnique tyRef)
  ]
 where
  constructorResult = \case
    Forall _ _ t -> constructorResult t
    Fun _ _ t -> constructorResult t
    TyApp _ r _ -> Just (getUnique r)
    _ -> Nothing

-- | A record: one constructor, named like the type.
isRecordShaped :: Name -> [(Unique, Name, Type' Resolved)] -> Bool
isRecordShaped typeName = \case
  [(_, conName, _)] -> nameToText (TypeCheck.getName conName) == nameToText (TypeCheck.getName typeName)
  _ -> False

-- | Whether JSONENCODE writes a value built with a constructor of this type
-- (given the constructor's own type) tagged, @{"Injury": {its fields}}@: when
-- the type is not a record. It is the form 'jsonValueToTagged' reads, so
-- JSONDECODE gives back what JSONENCODE wrote (card J1, option A, 2026-10-15;
-- card E1b, option (a), 2026-12-04). A type the entity info does not hold is
-- written as before, its fields alone (decided by Claude 2026-12-05, pending
-- Meng's review: no way to reach it was found, a constructor present with its
-- type absent, so it keeps the old output rather than raising an error).
writtenTagged :: EntityInfo -> Type' Resolved -> Bool
writtenTagged entityInfo conType = case resultType conType of
  Just tyRef
    | Just (typeName, _) <- Map.lookup (getUnique tyRef) entityInfo ->
        not (isRecordShaped typeName (constructorsOf entityInfo tyRef))
  _ -> False
 where
  resultType = \case
    Forall _ _ t -> resultType t
    Fun _ _ t -> resultType t
    TyApp _ r _ -> Just r
    _ -> Nothing

-- | A constructor's type with what its type is given put in place of the
-- type's parameters: @Holding OF NUMBER@'s constructor @Holding@, of type
-- @FOR ALL a. amount IS AN a -> Holding OF a@, has a field @amount@ of type
-- @NUMBER@. The parameters are matched by place in the constructor's result,
-- which names them in the order the type declares them.
instantiate :: [Type' Resolved] -> Type' Resolved -> Type' Resolved
instantiate [] conType = conType
instantiate args conType = case conType of
  Forall _ vs body
    | TyApp _ _ resultArgs <- resultOf body ->
        substituteTypeParams
          (Map.fromList
            [ (getUnique v, arg)
            | (TyApp _ v [], arg) <- zip resultArgs args
            , getUnique v `elem` map getUnique vs
            ])
          body
  _ -> conType
 where
  resultOf = \case
    Fun _ _ t -> resultOf t
    t -> t

-- | A value of an enumeration (see 'jsonValueToDeclared'): the name of one of
-- its constructors. A constructor declared under a § is named bare, as
-- JSONENCODE writes it, or by the name it is stored with, `Part A.Red`
-- ('namesConstructor', smucclaw/l4-ide#947); the message names it bare.
jsonValueToEnumeration :: DecodeAt -> Name -> [(Unique, Name, Type' Resolved)] -> Aeson.Value -> Machine WHNF
jsonValueToEnumeration at typeName ctors jsonValue = case jsonValue of
  Aeson.String s
    | (u, n, _) : _ <- [ c | c@(_, n, _) <- ctors, namesConstructor s n ] ->
        pure (ValConstructor (Def u n) [])
  _ -> userException $ UserError $
    "Expected a `" <> nameToText (TypeCheck.getName typeName) <> "`" <> atField at <> " written as " <> theNames <> ", but got: " <> jsonForMessage jsonValue
 where
  quoted = [ "\"" <> jsonConName n <> "\"" | (_, n, _) <- ctors ]
  theNames = case quoted of
    [one] -> "the string " <> one <> ", the name of its constructor"
    _ -> "one of the strings " <> Text.intercalate ", " quoted <> ", the names of its constructors"

-- | A value of a type written tagged (see 'jsonValueToWHNFTyped'). The fields
-- of a constructor are read as a record's are ('decodeConstructorFields'), at
-- the path of the constructor's key.
jsonValueToTagged :: DecodeAt -> Unique -> Name -> [(Unique, Name, Type' Resolved)] -> Aeson.Value -> Machine WHNF
jsonValueToTagged at tyUnique typeName ctors jsonValue = case jsonValue of
  Aeson.String s
    | Just (u, n, conType) <- byName s ->
        if carriesFields conType
          then userException $ UserError $
            "The constructor `" <> jsonConName n <> "` carries fields, so it is written {\"" <> jsonConName n <> "\": {its fields}}" <> atField at <> ", but got: " <> jsonForMessage jsonValue
          else pure (ValConstructor (Def u n) [])
  Aeson.Object obj
    | [(key, given)] <- KeyMap.toList obj
    , Just inner <- case given of
        Aeson.Object o -> Just o
        -- no fields given, as the service's wrapper writes {"Voucher": {}}
        Aeson.Null -> Just KeyMap.empty
        _ -> Nothing
    , Just (u, n, conType) <- byName (Key.toText key)
    , carriesFields conType ->
        decodeConstructorFields at { fieldPath = at.fieldPath <> [Key.toText key] } tyUnique (Def u n) conType inner
  _ -> userException $ UserError $
    "Expected a `" <> nameToText (TypeCheck.getName typeName) <> "`" <> atField at <> " written as the name of a constructor that carries no fields ("
      <> Text.intercalate ", " [ jsonConName n | (_, n, t) <- ctors, not (carriesFields t) ]
      <> ") or as {\"<constructor>\": {its fields}} for one that does ("
      <> Text.intercalate ", " [ jsonConName n | (_, n, t) <- ctors, carriesFields t ]
      <> "), but got: " <> jsonForMessage jsonValue
 where
  byName s = listToMaybe [ c | c@(_, n, _) <- ctors, namesConstructor s n ]
  carriesFields = \case
    Forall _ _ t -> carriesFields t
    Fun {} -> True
    _ -> False

-- | A constructor's name as JSON writes it: bare, without the section path that
-- a constructor declared under a § is stored with (`Part A.Red` is @Red@).
jsonConName :: Name -> Text
jsonConName n = unqualifiedRawNameToText (rawName (TypeCheck.getName n))

-- | Whether a JSON string names a constructor: by its bare name, which is what
-- JSONENCODE writes, or by the name it is stored with (smucclaw/l4-ide#947).
namesConstructor :: Text -> Name -> Bool
namesConstructor s n = s == nameToText (TypeCheck.getName n) || s == jsonConName n

-- | A JSON value as it is written, compactly, for an error message: the value
-- a reader refused, which the caller sent as JSON and should see as JSON, not
-- in Haskell's notation (@Object (fromList [...])@; review of #779,
-- 2026-11-20). A value longer than 'jsonInMessageLimit' characters is cut
-- there, and the message says so, and how long it was.
jsonForMessage :: Aeson.Value -> Text
jsonForMessage v = cutForMessage (TE.decodeUtf8 (BSL.toStrict (Aeson.encode v)))

-- | A text for an error message, cut at 'jsonInMessageLimit' characters, with
-- how many characters it had.
cutForMessage :: Text -> Text
cutForMessage t
  | Text.length t <= jsonInMessageLimit = t
  | otherwise =
      Text.take jsonInMessageLimit t
        <> "... (the first " <> Text.pack (show jsonInMessageLimit)
        <> " of " <> Text.pack (show (Text.length t)) <> " characters)"

-- | How much of a refused JSON value an error message shows.
jsonInMessageLimit :: Int
jsonInMessageLimit = 200

-- | A constructor's fields, read by name from a JSON object, each by its type:
-- a record's, and those of a constructor written tagged. What a field left out
-- or sent as null comes to is decided by 'fillDecision'; the defaults are those
-- declared on the type with the given unique ('EvalState.recordDefaults').
decodeConstructorFields :: DecodeAt -> Unique -> Resolved -> Type' Resolved -> Aeson.Object -> Machine WHNF
decodeConstructorFields at tyUnique conRef conType obj = do
  -- Extract BOTH field names AND types from the constructor type
  fieldNamesAndTypes <- extractFieldNamesAndTypes conType
  -- Decode each field from the JSON object WITH TYPE INFORMATION.
  -- Extra fields are ignored (Postel's Law), except in an
  -- object where a field took its default (below).
  -- The presumption switch reaches the request's own
  -- decode only; a decode the rules make always fills its
  -- defaults, because no request can supply them (T4b).
  presumeOn <- if at.isRequest then asks (.presume) else pure True
  declared <- asks (.recordDefaults)
  let defaults = Map.findWithDefault Map.empty tyUnique declared
      origin | at.isRequest = FromRequest
             | otherwise    = FromDecode at.decodeFrom
  fields <- forM fieldNamesAndTypes $ \(fieldName, fieldType0) -> do
    -- a synonym for MAYBE is a MAYBE: expand before deciding
    fieldType <- expandTypeSynonyms fieldType0
    let given = suppliedField (KeyMap.lookup (Key.fromText fieldName) obj)
        fieldAt  = at { fieldPath = at.fieldPath <> [fieldName] }
        mDefault = Map.lookup fieldName defaults >>= \ d -> (d,) <$> typicallyLiteralValue d
        decision = fillDecision presumeOn (isMaybeFieldTy fieldType) mDefault given
    pure (fieldType, fieldAt, given, decision)
  -- Where a field left out takes its default, a key that
  -- matches no field is refused, naming it and the nearest
  -- field, rather than ignored: it may misspell the one left
  -- out, which would otherwise take the default with no
  -- error (review M1; decided overnight 2026-10-02, pending
  -- Meng's review, spec §4.1).
  let fieldNames = map fst fieldNamesAndTypes
      tookDefault = or [ True | (_, _, _, UseDefault _) <- fields ]
      unknown = [ Key.toText k | k <- KeyMap.keys obj, Key.toText k `notElem` fieldNames ]
      pathTo k = renderPresumedPath (at.fieldPath <> [k])
  when (tookDefault && not (null unknown)) $
    userException $ UserError $ unrecognisedMessage "field"
      [ (pathTo k, pathTo <$> nearestName k fieldNames) | k <- unknown ]
  -- Every field that is absent and that nothing fills,
  -- named together, so that one run names them all (as
  -- @l4 batch --validate-only@ does), rather than the
  -- first and then the next on the following run.
  let missing =
        [ (renderPresumedPath fieldAt.fieldPath, withheldText why)
        | (_, fieldAt, _, RefuseMissing why) <- fields
        ]
  unless (null missing) $
    userException $ UserError $ missingFieldsMessage missing
  fieldRefs <- forM fields $ \(fieldType, fieldAt, given, decision) -> do
    let fieldTxt = renderPresumedPath fieldAt.fieldPath
        presumedHere declaredAt =
          MkPresumed { path = fieldAt.fieldPath, declaredAt, origin, valueText = Nothing }
    case (decision, given) of
      -- A declared default, reported when it is forced,
      -- not here: a field the rule never reads did not
      -- shape the answer (T6).
      (UseDefault (d, v), _) -> do
        rf <- allocateValue v
        registerPresumable rf (presumedHere (rangeOf d))
        pure rf
      -- D7.3's NOTHING for a MAYBE left out: a presumption
      -- too (T1b puts it under the switch), reported the
      -- same way, with no TYPICALLY behind it.
      (UseNothing, _) -> do
        rf <- allocateValue $ ValConstructor TypeCheck.nothingRef []
        registerPresumable rf (presumedHere Nothing)
        pure rf
      (NullIsNothing, _) ->
        allocateValue $ ValConstructor TypeCheck.nothingRef []
      -- "Not known" on a non-MAYBE is refused, naming the
      -- field, and never takes a default (T3).
      (RefuseNull spelling hasDefault, _) ->
        userException $ UserError $
          "Field '" <> fieldTxt <> "' " <> nullRefusalText spelling hasDefault
      (_, Supplied fieldValue) -> do
        -- RECURSIVELY decode the field value WITH TYPE INFORMATION
        fieldWHNF <- jsonValueToWHNFTyped fieldAt fieldValue fieldType
        allocateValue fieldWHNF
      -- unreachable: an absent field that nothing fills
      -- was refused above, with the others
      _ -> internalException $ RuntimeTypeError $
             "decoder: no value for field '" <> fieldTxt <> "'"
  -- Construct the record with the decoded fields
  pure $ ValConstructor conRef fieldRefs

-- | The error for the fields an object leaves out that nothing fills. One
-- field keeps the message the documentation quotes; several are listed in it.
missingFieldsMessage :: [(Text, Text)] -> Text
missingFieldsMessage = \ case
  [(f, why)] -> "Missing required field '" <> f <> "' in JSON object" <> why
  fs -> "Missing required fields " <> Text.intercalate ", " [ "'" <> f <> "'" <> why | (f, why) <- fs ]
          <> " in JSON object"

-- | What a JSON value says about a field or a list element
-- ('L4.Presumption.Supplied'). @{}@ means "not known", exactly like @null@
-- (T3), whatever the type, a record's included: so it never takes a default,
-- and on a record that is not a MAYBE it is refused, naming the field (review
-- M2; decided overnight 2026-10-02, pending Meng's review, spec §4.1). Only a
-- whole object decoded at the root, such as a batch row @{}@, is a record
-- that supplies nothing.
suppliedField :: Maybe Aeson.Value -> Supplied Aeson.Value
suppliedField = \ case
  Nothing                                -> Absent
  Just Aeson.Null                        -> SuppliedNull "null"
  Just (Aeson.Object o) | KeyMap.null o  -> SuppliedNull "{}"
  Just v                                 -> Supplied v

-- | A type with its synonyms expanded at the head, as far as they go. The
-- checker records a synonym's body on its 'TypeCheck.KnownType'; a
-- parameterised synonym has its arguments substituted for its parameters.
-- Without this, @DECLARE Year IS A NUMBER@ is not a primitive here, and a JSON
-- string for a @Year@ is accepted as it stands instead of refused as it is for
-- a @NUMBER@.
expandTypeSynonyms :: Type' Resolved -> Machine (Type' Resolved)
expandTypeSynonyms = go synonymExpansionFuel
  where
    go 0 ty = pure ty
    go n ty@(TyApp _ tyRef args) = do
      entityInfo <- getEntityInfo
      case Map.lookup (getUnique tyRef) entityInfo of
        Just (_, TypeCheck.KnownType _ params (Just body))
          | length params == length args ->
              go (n - 1) (substituteTypeParams (Map.fromList (zip (map getUnique params) args)) body)
        _ -> pure ty
    go _ ty = pure ty

-- | Check if a type is MAYBE α (used for optional record field handling)
isMaybeFieldTy :: Type' Resolved -> Bool
isMaybeFieldTy (TyApp _ tyName [_]) = nameToText (TypeCheck.getName tyName) == "MAYBE"
isMaybeFieldTy _ = False

-- | Convert list of JSON values to L4 list (ValCons/ValNil) with type information
-- This recursively decodes each element using the provided element type
jsonListToWHNFTyped :: DecodeAt -> [Aeson.Value] -> Type' Resolved -> Machine WHNF
jsonListToWHNFTyped at = go (0 :: Int)
  where
    go _ [] _elementType = pure ValNil
    go i (x:xs) elementType0 = do
      let elementAt = at { fieldPath = at.fieldPath <> ["[" <> Text.pack (show i) <> "]"] }
      -- An element is a value, so @null@ and @{}@ are "not known" there too
      -- (T3): NOTHING in a list of MAYBEs, refused by its path otherwise.
      elementType <- expandTypeSynonyms elementType0
      headVal <- case suppliedField (Just x) of
        SuppliedNull spelling
          | isMaybeFieldTy elementType -> pure (ValConstructor TypeCheck.nothingRef [])
          | otherwise -> userException $ UserError $
              "Field '" <> renderPresumedPath elementAt.fieldPath <> "' " <> nullRefusalText spelling NoDefaultToTake
        _ -> jsonValueToWHNFTyped elementAt x elementType
      headRef <- allocateValue headVal
      tailVal <- go (i + 1) xs elementType
      tailRef <- allocateValue tailVal
      pure $ ValCons headRef tailRef

decodeJsonToValue :: Text -> Machine WHNF
decodeJsonToValue jsonStr = do
  decodeJsonText jsonStr >>= \case
    Left err -> do
      -- Parse error: return LEFT errorMsg
      errorRef <- allocateValue (ValString (Text.pack err))
      pure $ ValConstructor TypeCheck.leftRef [errorRef]
    Right jsonValue -> do
      -- Parse success: convert to L4 value and wrap in RIGHT
      l4Value <- jsonValueToWHNF jsonValue
      valueRef <- allocateValue l4Value
      pure $ ValConstructor TypeCheck.rightRef [valueRef]

-- | Convert Aeson Value to L4 WHNF
jsonValueToWHNF :: Aeson.Value -> Machine WHNF
jsonValueToWHNF jsonValue = case jsonValue of
  Aeson.Null -> pure $ ValConstructor TypeCheck.nothingRef []
  Aeson.Bool b -> pure $ if b then ValBool True else ValBool False
  Aeson.Number _ -> jsonNumberToWHNF jsonValue
  Aeson.String s -> pure $ ValString s
  Aeson.Array vec -> do
    -- Convert array to L4 list (cons cells)
    let values = Vector.toList vec
    jsonListToWHNF values
  Aeson.Object _obj -> do
    -- Convert object to L4 constructor with named fields
    -- Without type information, we can't properly construct typed records
    -- Return NOTHING to indicate we can't decode this
    pure $ ValConstructor TypeCheck.nothingRef []

-- | JSON as aeson reads it, unless a number in it has a power of ten too long
-- for a machine integer, which aeson reads as another power
-- ('powerOverflows'). The text is parsed first and looked at for such a power
-- only when it is JSON: a text that is not JSON is a 'Left', whatever it has in
-- it. (Decided by Claude 2026-12-30, pending Meng's review: this departs from
-- main, which looks at the text before it is parsed and so refuses `error id
-- 3e1234567890`, which is not JSON, where this gives a 'Left'.)
decodeJsonText :: Text -> Machine (Either String Aeson.Value)
decodeJsonText json = case Aeson.eitherDecodeStrict' (TE.encodeUtf8 json) of
  Left err -> pure (Left err)
  Right value -> case overflowing json of
    Just n -> userException $ UserError $ numberExpected <> ", but got: " <> cutForMessage n
    Nothing -> pure (Right value)
 where
  overflowing t = case Text.uncons next of
    Nothing -> Nothing
    Just ('"', inside) -> overflowing (afterString inside)
    _ | powerOverflows number -> Just number
      | otherwise -> overflowing after
   where
    next = Text.dropWhile (\c -> c /= '"' && c /= '-' && not (Char.isDigit c)) t
    (number, after) = Text.span (\c -> Char.isDigit c || c `elem` ("+-.eE" :: String)) next
  afterString t = case Text.uncons (Text.dropWhile (\c -> c /= '"' && c /= '\\') t) of
    Just ('\\', escaped) -> afterString (Text.drop 1 escaped)
    Just (_, after) -> after
    Nothing -> ""

-- | A JSON number, unless it is too long to write out ('fromScientific').
jsonNumberToWHNF :: Aeson.Value -> Machine WHNF
jsonNumberToWHNF jsonValue = case jsonValue of
  Aeson.Number n | Just r <- fromScientific n -> pure $ ValNumber r
  _ -> userException $ UserError $ numberExpected <> ", but got: " <> jsonForMessage jsonValue

-- | Convert list of JSON values to L4 list (ValCons/ValNil)
jsonListToWHNF :: [Aeson.Value] -> Machine WHNF
jsonListToWHNF [] = pure ValNil
jsonListToWHNF (x:xs) = do
  headVal <- jsonValueToWHNF x
  headRef <- allocateValue headVal
  tailVal <- jsonListToWHNF xs
  tailRef <- allocateValue tailVal
  pure $ ValCons headRef tailRef

-- | Convert list of Text values to L4 list (ValCons/ValNil)
textListToWHNF :: [Text] -> Machine WHNF
textListToWHNF [] = pure ValNil
textListToWHNF (x:xs) = do
  headRef <- allocateValue (ValString x)
  tailVal <- textListToWHNF xs
  tailRef <- allocateValue tailVal
  pure $ ValCons headRef tailRef

#ifdef HTTP_ENABLED
runPost :: WHNF -> WHNF -> WHNF -> Machine Config
runPost urlVal headersVal bodyVal = do
  safe <- getSafeMode
  if safe
    then internalException (RuntimeTypeError "POST is disabled in safe mode (no HTTP requests allowed)")
    else do
      url <- expectString urlVal
      headersStr <- expectString headersVal
      body <- expectString bodyVal
      let (url', options) = Text.breakOn "?" url
          (protocol, _) = Text.breakOn "://" url'
      case protocol of
        "https" -> do
          let (hostname, path) = Text.breakOn "/" (Text.drop (Text.length "https://") url')
              pathSegments = filter (not . Text.null) $ Text.splitOn "/" path
              reqBase = Req.https hostname
              reqWithPath = foldl (Req./:) reqBase pathSegments
              params = if Text.null options then [] else Text.splitOn "&" (Text.drop 1 options)

              -- Parse headers from newline-separated format: "Header-Name: value\nAnother-Header: value"
              headerLines = filter (not . Text.null) $ Text.splitOn "\n" headersStr
              parseHeader line =
                let (name, rest) = Text.breakOn ":" line
                    value = Text.strip $ Text.drop 1 rest  -- drop the colon and strip whitespace
                in if Text.null rest
                   then Nothing  -- invalid header format
                   else Just (Req.header (TE.encodeUtf8 name) (TE.encodeUtf8 value))
              headerOptions = mapMaybe parseHeader headerLines

              queryOptions = map (\p -> let (k,v) = Text.breakOn "=" p in k =: Text.drop 1 v) params
              req_options = mconcat (headerOptions <> queryOptions)

          refuseOutside
          res <- liftIO $ Req.runReq Req.defaultHttpConfig $ do
            Req.req Req.POST reqWithPath (Req.ReqBodyLbs $ LBS.fromStrict $ TE.encodeUtf8 body) Req.lbsResponse req_options
          continueBackward $ ValString (TE.decodeUtf8 . LBS.toStrict $ Req.responseBody res)
        _ -> internalException (RuntimeTypeError "POST only supports https")
#else
runPost :: WHNF -> WHNF -> WHNF -> Machine Config
runPost _ _ _ = internalException (RuntimeTypeError "POST is not available (HTTP support disabled at compile time)")
#endif

runConcat :: [WHNF] -> Machine Config
runConcat vals = do
  strings <- traverse expectString vals
  continueBackward $ ValString (Text.concat strings)

runAsString :: WHNF -> Machine Config
runAsString = coerceToString

coerceToString :: WHNF -> Machine Config
coerceToString val = case val of
  ValNumber n ->
    continueBackward $ ValString (prettyRatio n)
  ValString s ->
    continueBackward $ ValString s
  ValBool b ->
    continueBackward $ ValString (if b then "TRUE" else "FALSE")
  ValDate day ->
    continueBackward $ ValString (formatDateIso day)
  ValTime tod ->
    continueBackward $ ValString (formatTimeOfDay tod)
  ValDateTime utc tzName ->
    continueBackward $ ValString (formatDateTimeIso utc tzName)
  ValConstructor con fields
    | isDateConstructor con -> do
        case fields of
          [dayRef, monthRef, yearRef] -> do
            pushFrame (ToStringDate1 monthRef yearRef)
            continueRef dayRef
          _ ->
            internalException $ RuntimeTypeError "DATE values must have three fields (day, month, year) for string conversion"
    | otherwise ->
        incompatible
  -- an unknown is not of the wrong type: name it
  _ | Just ns <- unknownNames val ->
    stuckOn ns
  _ ->
    incompatible
  where
    incompatible = case waitUntilPart val of
      Just part -> waitUntilRead part "text to convert"
      Nothing ->
        userException $ UserError $
          "AS STRING/TOSTRING can only convert NUMBER, BOOLEAN, DATE, TIME, DATETIME, or STRING to STRING, but found: " <> prettyLayout val

formatDateIso :: Time.Day -> Text
formatDateIso day =
  let (year, month, dayOfMonth) = Time.toGregorian day
  in formatDateParts (fromIntegral year) (fromIntegral month) (fromIntegral dayOfMonth)

isDateConstructor :: Resolved -> Bool
isDateConstructor con =
  Text.toUpper (nameToText (TypeCheck.getName con)) == "DATE"

runDateToString :: Rational -> Rational -> Rational -> Machine Config
runDateToString dayNum monthNum yearNum = do
  dayInt <- expectWhole "Expected an integer day" dayNum
  monthInt <- expectWhole "Expected an integer month" monthNum
  yearInt <- expectWhole "Expected an integer year" yearNum
  continueBackward $ ValString (formatDateParts yearInt monthInt dayInt)

formatDateParts :: Integer -> Integer -> Integer -> Text
formatDateParts year month day =
  pad 4 year <> "-" <> pad 2 month <> "-" <> pad 2 day
  where
    pad width v =
      let raw = Text.textShow v
      in if Text.length raw >= width
           then raw
           else Text.replicate (width - Text.length raw) "0" <> raw

runBuiltin :: WHNF -> UnaryBuiltinFun -> Maybe (Type' Resolved) -> Machine Config
runBuiltin es op mTy = do
  case op of
    UnaryJsonEncode -> do
      case es of
        ValCons headRef tailRef -> do
          -- Start frame-based evaluation for non-empty lists
          -- We're about to evaluate the head element (expectingTail = False)
          pushFrame (JsonEncodeListFrame [] tailRef False)
          continueRef headRef
        ValNil -> do
          -- Empty list is simple
          continueBackward $ ValString "[]"
        ValConstructor conRef []
          | nameToText (TypeCheck.getName conRef) == "NOTHING" ->
            -- NOTHING encodes to null
            continueBackward $ ValString "null"
          | nameToText (TypeCheck.getName conRef) == "TRUE" ->
            -- TRUE encodes to true
            continueBackward $ ValString "true"
          | nameToText (TypeCheck.getName conRef) == "FALSE" ->
            -- FALSE encodes to false
            continueBackward $ ValString "false"
        ValConstructor conRef [field]
          | nameToText (TypeCheck.getName conRef) == "JUST" -> do
            -- JUST wraps a single value, evaluate it and encode
            pushFrame (UnaryBuiltin0 UnaryJsonEncode Nothing)
            continueRef field
        ValConstructor conRef fields -> do
          -- Encode a constructor's fields as a JSON object with their names
          entityInfo <- getEntityInfo
          case Map.lookup (getUnique conRef) entityInfo of
            Nothing ->
              typeMismatch [ValConstructor conRef fields] "a value to encode as JSON" $
                "Cannot find constructor in entity info: " <> nameToText (TypeCheck.getName conRef)
            Just (_name, checkEntity) -> case checkEntity of
              TypeCheck.KnownTerm conType Constructor -> do
                -- Extract field names from the constructor's function type
                fieldNames <- extractFieldNames conType
                case (fieldNames, fields) of
                 ([], [field]) -> do
                  -- One argument without a name, as in LEFT x and RIGHT x:
                  -- an object keyed by the constructor, with the value in an
                  -- array of one, {"LEFT": [x]}, so the two sides of an EITHER
                  -- stay apart and a value that is itself a list stays apart
                  -- from the wrapper. It is the form Meng ruled for an EITHER
                  -- on the wire (card J3, "Wire Form of Sums", option B,
                  -- 2026-10-15; card E1b, option (a), 2026-12-04), and the one
                  -- JSONDECODE reads at an EITHER type.
                  pushFrame (JsonEncodeConstructorFrame [] (nameToText (TypeCheck.getName conRef)) [])
                  pushFrame JsonEncodeArrayOfOneFrame
                  pushFrame (UnaryBuiltin0 UnaryJsonEncode Nothing)
                  continueRef field
                 _ ->
                  if length fieldNames /= length fields
                  then internalException $ RuntimeTypeError $
                    "Field count mismatch for constructor " <> nameToText (TypeCheck.getName conRef) <>
                    ": expected " <> Text.pack (show (length fieldNames)) <>
                    " but got " <> Text.pack (show (length fields))
                  else
                    let fieldPairs = zip fieldNames fields
                    in case fieldPairs of
                      [] -> do
                        -- Nullary constructor (no fields) - encode as JSON string with constructor name
                        -- This handles enum (ONE OF) values
                        let conName = nameToText (TypeCheck.getName conRef)
                        jsonStr <- encodeValueToJson (ValString conName)
                        continueBackward $ ValString jsonStr
                      ((fn, fr):rest) -> do
                        -- A constructor of a type that is not a record is
                        -- written tagged, {"Injury": {"days off work": 3}}
                        -- ('writtenTagged'): an object keyed by the
                        -- constructor around the object of its fields. A
                        -- record is its fields alone, {"name": "Alice"}.
                        when (writtenTagged entityInfo conType) $
                          pushFrame (JsonEncodeConstructorFrame [] (nameToText (TypeCheck.getName conRef)) [])
                        -- Start frame-based encoding of fields
                        -- The frame stores: accumulated pairs, current field name being encoded, remaining pairs
                        pushFrame (JsonEncodeConstructorFrame [] fn rest)
                        -- Push frame to encode the first field value
                        pushFrame (UnaryBuiltin0 UnaryJsonEncode Nothing)
                        -- Evaluate the first field
                        continueRef fr
              _ ->
                internalException $ RuntimeTypeError $
                  "Expected constructor term but got different entity type for: " <> nameToText (TypeCheck.getName conRef)
        _ -> do
          -- For non-list, non-constructor values, use direct encoding
          jsonStr <- encodeValueToJson es
          continueBackward $ ValString jsonStr
    UnaryJsonDecode -> do
      jsonStr <- expectString es
      result <- case mTy of
        Just ty -> do
          -- Extract inner type from EITHER if present
          -- JSONDECODE returns EITHER STRING α, so if we have EITHER STRING Person, extract Person
          let innerTy = case ty of
                TyApp _ eitherRef [_errorType, valueType]
                  | nameToText (TypeCheck.getName eitherRef) == "EITHER" -> valueType
                _ -> ty
          decodeJsonToValueTyped jsonStr innerTy
        Nothing ->
          decodeJsonToValue jsonStr
      continueBackward result
    -- The type came with the function value ('jsonDecodeTargetOfReference');
    -- the node applying it, here, may know less.
    UnaryJsonDecodeAt target -> do
      jsonStr <- expectString es
      result <- decodeJsonToValueTyped jsonStr target
      continueBackward result
#ifdef HTTP_ENABLED
    UnaryFetch -> do
      safe <- getSafeMode
      if safe
        then internalException (RuntimeTypeError "FETCH is disabled in safe mode (no HTTP requests allowed)")
        else do
          url <- expectString es
          let (url', options) = Text.breakOn "?" url
              (protocol, _) = Text.breakOn "://" url'
          case protocol of
            "https" -> do
              let (hostname, path) = Text.breakOn "/" (Text.drop (Text.length "https://") url')
                  pathSegments = filter (not . Text.null) $ Text.splitOn "/" path
                  reqBase = Req.https hostname
                  reqWithPath = foldl (Req./:) reqBase pathSegments
                  params = if Text.null options then [] else Text.splitOn "&" (Text.drop 1 options)
                  req_options =
                    mconcat (map (\p -> let (k,v) = Text.breakOn "=" p in k =: Text.drop 1 v) params)
              refuseOutside
              res <- liftIO $ Req.runReq Req.defaultHttpConfig $ do
                Req.req Req.GET reqWithPath Req.NoReqBody Req.lbsResponse req_options
              continueBackward $ ValString (TE.decodeUtf8 . LBS.toStrict $ Req.responseBody res)
            _ -> internalException (RuntimeTypeError "FETCH only supports https")
#else
    UnaryFetch -> do
      internalException (RuntimeTypeError "FETCH is not available (HTTP support disabled at compile time)")
#endif
    UnaryEnv -> do
      varName <- expectString es
      refuseOutside
      maybeValue <- liftIO $ lookupEnv (Text.unpack varName)
      case maybeValue of
        Just value -> do
          -- Return JUST value
          valueRef <- allocateValue (ValString (Text.pack value))
          continueBackward (ValConstructor TypeCheck.justRef [valueRef])
        Nothing -> do
          -- Return NOTHING
          continueBackward (ValConstructor TypeCheck.nothingRef [])
    UnaryToString -> do
      coerceToString es
    UnaryToNumber -> do
      str <- expectString es
      case parseNumberText str of
        Just num -> do
          numRef <- allocateValue (ValNumber num)
          continueBackward $ ValConstructor TypeCheck.justRef [numRef]
        Nothing ->
          continueBackward $ ValConstructor TypeCheck.nothingRef []
    UnaryToDate -> do
      str <- expectString es
      case parseDateText str of
        Nothing ->
          continueBackward $ ValConstructor TypeCheck.nothingRef []
        Just parsedDay -> do
          maybeInner <- resolveMaybeInnerType mTy
          dateVal <- buildDateValue parsedDay maybeInner
          dateRef <- allocateValue dateVal
          continueBackward $ ValConstructor TypeCheck.justRef [dateRef]
    -- String unary operations
    UnaryStringLength -> do
      str <- expectString es
      continueBackward $ ValNumber (fromIntegral $ Text.length str)
    UnaryToUpper -> do
      str <- expectString es
      continueBackward $ ValString (Text.toUpper str)
    UnaryToLower -> do
      str <- expectString es
      continueBackward $ ValString (Text.toLower str)
    UnaryTrim -> do
      str <- expectString es
      continueBackward $ ValString (Text.strip str)
    UnaryDateValue -> do
      str <- expectString es
      case parseDateValueText str of
        Left err -> do
          errRef <- allocateValue (ValString err)
          continueBackward $ ValConstructor TypeCheck.leftRef [errRef]
        Right dayVal -> do
          valRef <- allocateValue (ValDate dayVal)
          continueBackward $ ValConstructor TypeCheck.rightRef [valRef]
    UnaryDateSerial -> do
      day <- expectDateValue es
      continueBackward $ ValNumber (fromIntegral (dayNumberFromDay day))
    UnaryDateFromSerial -> do
      serial <- expectNumber es
      continueBackward $ ValDate (Time.utctDay (serialToUTCTime serial))
    UnaryDateDay -> do
      day <- expectDateValue es
      let (_, _, d) = Time.toGregorian day
      continueBackward $ ValNumber (fromIntegral d)
    UnaryDateMonth -> do
      day <- expectDateValue es
      let (_, m, _) = Time.toGregorian day
      continueBackward $ ValNumber (fromIntegral m)
    UnaryDateYear -> do
      day <- expectDateValue es
      let (y, _, _) = Time.toGregorian day
      continueBackward $ ValNumber (fromIntegral y)
    UnaryTimeValue -> do
      str <- expectString es
      case parseTimeValueText str of
        Left err -> do
          errRef <- allocateValue (ValString err)
          continueBackward $ ValConstructor TypeCheck.leftRef [errRef]
        Right fraction -> do
          valRef <- allocateValue (ValNumber fraction)
          continueBackward $ ValConstructor TypeCheck.rightRef [valRef]
    -- TIME builtins
    UnaryTimeHour -> do
      tod <- expectTimeValue es
      continueBackward $ ValNumber (fromIntegral $ todHour tod)
    UnaryTimeMinute -> do
      tod <- expectTimeValue es
      continueBackward $ ValNumber (fromIntegral $ todMin tod)
    UnaryTimeSecond -> do
      tod <- expectTimeValue es
      continueBackward $ ValNumber (realToFrac $ todSec tod)
    UnaryTimeToSerial -> do
      tod <- expectTimeValue es
      let seconds = timeOfDayToTime tod
      continueBackward $ ValNumber (toRational seconds / toRational (86400 :: Pico))
    UnaryTimeFromSerial -> do
      serial <- expectNumber es
      let seconds = realToFrac (serial * 86400) :: Pico
      continueBackward $ ValTime (timeToTimeOfDay (realToFrac seconds))
    UnaryToTime -> do
      str <- expectString es
      case parseTimeText str of
        Just tod -> do
          todRef <- allocateValue (ValTime tod)
          continueBackward $ ValConstructor TypeCheck.justRef [todRef]
        Nothing ->
          continueBackward $ ValConstructor TypeCheck.nothingRef []
    -- DATETIME builtins
    UnaryDatetimeDate -> do
      (utc, tzName) <- expectDateTimeValue es
      case tryLoadTZPure tzName of
        Just tz -> do
          let localTime' = TZ.utcToLocalTimeTZ tz utc
          continueBackward $ ValDate (localDay localTime')
        Nothing ->
          userException $ UserError $ "Could not load timezone: " <> tzName
    UnaryDatetimeTime -> do
      (utc, tzName) <- expectDateTimeValue es
      case tryLoadTZPure tzName of
        Just tz -> do
          let localTime' = TZ.utcToLocalTimeTZ tz utc
          continueBackward $ ValTime (localTimeOfDay localTime')
        Nothing ->
          userException $ UserError $ "Could not load timezone: " <> tzName
    UnaryDatetimeSerial -> do
      (utc, _tzName) <- expectDateTimeValue es
      continueBackward $ ValNumber (utcDatestamp utc)
    UnaryDatetimeTzName -> do
      (_utc, tzName) <- expectDateTimeValue es
      continueBackward $ ValString tzName
    UnaryToDatetime -> do
      str <- expectString es
      -- The one reader of a DATETIME from text ('readDatetimeText'). A zone
      -- the text names is the DATETIME's zone. Otherwise the document timezone
      -- is, and a text with no zone and no offset is a clock reading in it
      -- (instrumented read: the tz affects the result value, T6)
      evalReadDatetime str >>= \case
        Right (utc, tzName) -> do
          dtRef <- allocateValue (ValDateTime utc tzName)
          continueBackward $ ValConstructor TypeCheck.justRef [dtRef]
        Left _ ->
          continueBackward $ ValConstructor TypeCheck.nothingRef []
    -- DATETIME_FROM_TEXT: the reading TODATETIME gives ('evalReadDatetime'), as
    -- a DATETIME, and a refusal is an evaluation error carrying the reader's own
    -- words, as JSONDECODE's is. jl4-service's direct path and its wrapper read a
    -- DATETIME input with it, so that both paths read the document's zone as
    -- TODATETIME does and refuse for the same reasons (decided by Claude
    -- 2026-12-05, pending Meng's review).
    UnaryDatetimeFromText -> do
      str <- expectString es
      evalReadDatetime str >>= \case
        Right (utc, tzName) -> continueBackward $ ValDateTime utc tzName
        Left refusal -> userException $ UserError refusal
    -- Numeric unary operations (catch-all)
    _ -> do
      val :: Rational <- expectNumber es
      let valDouble :: Double
          valDouble = fromRational val
          -- The functions computed on a double. An answer that is not finite
          -- would reach 'toRational' as a meaningless 309-digit number, so it
          -- raises, naming the input when the input is what did not fit. A
          -- finite answer is returned, even for an input past the range: ATAN
          -- of 10^400 is pi/2 to the last digit.
          viaDouble :: Text -> (Double -> Double) -> Machine Config
          viaDouble name f
            | isNaN r || isInfinite r =
                userException $ UserError (name <> " cannot compute this: " <> why)
            | otherwise = continueBackward $ ValNumber (toRational r)
            where
              r = f valDouble
              why
                | isInfinite valDouble = "the number is past the range of numbers it handles (about 1.8E308 either side of 0)"
                | valDouble == 0 && val /= 0 = "the number is too close to 0 for the numbers it handles (about 4.9E-324)"
                | otherwise = "the result is too large (it handles results up to about 1.8E308)"
      case op of
        UnaryLn ->
          if val <= 0
            then userException $ UserError "LN expects input greater than 0"
            else viaDouble "LN" log
        UnaryLog10 ->
          if val <= 0
            then userException $ UserError "LOG10 expects input greater than 0"
            else viaDouble "LOG10" (logBase 10)
        UnarySin ->
          viaDouble "SIN" sin
        UnaryCos ->
          viaDouble "COS" cos
        UnaryTan ->
          viaDouble "TAN" tan
        UnaryAsin ->
          if val < (-1) || val > 1
            then userException $ UserError "ASIN expects input between -1 and 1"
            else viaDouble "ASIN" asin
        UnaryAcos ->
          if val < (-1) || val > 1
            then userException $ UserError "ACOS expects input between -1 and 1"
            else viaDouble "ACOS" acos
        UnaryAtan ->
          viaDouble "ATAN" atan
        UnaryIsInteger -> continueBackward $ valBool $ isJust $ isInteger val
        UnaryRound -> continueBackward $ valInt $ round val
        UnaryCeiling -> continueBackward $ valInt $ ceiling val
        UnaryFloor -> continueBackward $ valInt $ floor val
        UnaryPercent -> continueBackward $ ValNumber (val / 100)
        UnarySqrt ->
          if val < 0
            then userException $ UserError "SQRT expects input greater than or equal to 0"
            else viaDouble "SQRT" sqrt
  where
    valInt :: Integer -> WHNF
    valInt = ValNumber . toRational

runTernaryBuiltin :: TernaryBuiltinFun -> WHNF -> WHNF -> WHNF -> Machine Config
runTernaryBuiltin TernarySubstring val1 val2 val3 = do
  str <- expectString val1
  start <- expectNumber val2
  len <- expectNumber val3
  let startInt = placeInText start
      lenInt = placeInText len
  -- Use Text.take and Text.drop for substring
  continueBackward $ ValString (Text.take lenInt (Text.drop startInt str))
runTernaryBuiltin TernaryReplace val1 val2 val3 = do
  str <- expectString val1
  old <- expectString val2
  new <- expectString val3
  -- Use Text.replace: replace needle replacement haystack
  continueBackward $ ValString (Text.replace old new str)
runTernaryBuiltin TernaryPost val1 val2 val3 = runPost val1 val2 val3
runTernaryBuiltin TernaryDateFromDMY dVal mVal yVal = do
  dNum <- expectNumber dVal
  mNum <- expectNumber mVal
  yNum <- expectNumber yVal
  dInt <- expectWhole "DATE_FROM_DMY expects integer day" dNum
  mInt <- expectWhole "DATE_FROM_DMY expects integer month" mNum
  yInt <- expectWhole "DATE_FROM_DMY expects integer year" yNum
  -- The month and the day are checked as the Integers they are, before they are
  -- converted to Ints, which wrap modulo 2^64 ('calendarDay').
  case calendarDay yInt mInt dInt of
    Just day -> continueBackward (ValDate day)
    Nothing ->
      userException $ UserError $
        "DATE_FROM_DMY produced an invalid date from day="
        <> Text.pack (show dInt) <> ", month=" <> Text.pack (show mInt) <> ", year=" <> Text.pack (show yInt)
runTernaryBuiltin TernaryTimeFromHMS hVal mVal sVal = do
  hNum <- expectNumber hVal
  mNum <- expectNumber mVal
  sNum <- expectNumber sVal
  hInt <- expectWhole "TIME_FROM_HMS expects integer hour" hNum
  mInt <- expectWhole "TIME_FROM_HMS expects integer minute" mNum
  let sPico = realToFrac sNum :: Pico
  if hInt >= 0 && hInt < 24 && mInt >= 0 && mInt < 60 && sPico >= 0 && sPico < 60
    then continueBackward $ ValTime (TimeOfDay (fromInteger hInt) (fromInteger mInt) sPico)
    else userException $ UserError "TIME_FROM_HMS: values out of range (H: 0-23, M: 0-59, S: 0-59)"
runTernaryBuiltin TernaryDatetimeFromDTZ dateVal timeVal tzVal = do
  day <- expectDateValue dateVal
  tod <- expectTimeValue timeVal
  tzName <- expectString tzVal
  case tryLoadTZPure tzName of
    Just tz -> do
      let localTime = LocalTime day tod
          utc = TZ.localTimeToUTCTZ tz localTime
      continueBackward $ ValDateTime utc tzName
    Nothing ->
      userException $ UserError $ "Unknown timezone: '" <> tzName <> "'. Use an IANA timezone name like \"Asia/Singapore\" or \"America/New_York\"."
runTernaryBuiltin TernaryEverBetween startVal endVal predicate =
  startEverBetween startVal endVal predicate
runTernaryBuiltin TernaryAlwaysBetween startVal endVal predicate =
  startAlwaysBetween startVal endVal predicate

runBinOp :: BinOp -> WHNF -> WHNF -> Machine Config
runBinOp BinOpPlus   (ValNumber num1) (ValNumber num2)           = continueBackward $ ValNumber (num1 + num2)
runBinOp BinOpMinus  (ValNumber num1) (ValNumber num2)           = continueBackward $ ValNumber (num1 - num2)
runBinOp BinOpTimes  (ValNumber num1) (ValNumber num2)           = continueBackward $ ValNumber (num1 * num2)
runBinOp BinOpDividedBy (ValNumber num1) (ValNumber num2)        = do
  if num2 /= 0
    then continueBackward $ ValNumber (num1 / num2)
    else userException (DivisionByZero BinOpDividedBy)
runBinOp BinOpModulo    (ValNumber num1) (ValNumber num2)      = do
  n1 <- expectInteger BinOpModulo num1
  n2 <- expectInteger BinOpModulo num2
  if n2 /= 0
    then continueBackward $ ValNumber (toRational $ n1 `mod` n2)
    else userException (DivisionByZero BinOpModulo)
runBinOp BinOpExponent  (ValNumber base) (ValNumber exp_)
  -- Checked on the exact values: as doubles, a huge negative base is -Infinity,
  -- and a power that is nearly whole rounds to whole, and then no NaN says so.
  | base == 0 && exp_ < 0 =
      userException $ UserError "EXPONENT of 0 to a negative power has no result"
  | base < 0 && denominator exp_ /= 1 =
      userException $ UserError "EXPONENT does not compute a negative number to a fractional power"
  | otherwise =
      let base' = fromRational base :: Double
          exp' = fromRational exp_ :: Double
          result = base' ** exp'
      -- Only an answer that is not finite raises; a finite one is returned,
      -- even for an input past the range: 10^400 to the power 0 is 1.
      in if isNaN result || isInfinite result
           then userException $ UserError (exponentNotFinite base' exp')
           else continueBackward $ ValNumber (toRational result)
  where
    -- A result that is not finite is not always too large: an input that is
    -- past the range of a double is already infinite, or 0, before the power is
    -- taken, and then the true result may well fit. Only when every input fits
    -- is the result said to be too large.
    exponentNotFinite base' exp'
      | isInfinite base' = "EXPONENT cannot compute this: the base is past the range of numbers it handles (about 1.8E308 either side of 0)"
      | base' == 0 && base /= 0 = "EXPONENT cannot compute this: the base is too close to 0 for the numbers it handles (about 4.9E-324)"
      | isInfinite exp' = "EXPONENT cannot compute this: the power is past the range of numbers it handles (about 1.8E308 either side of 0)"
      | otherwise = "EXPONENT overflowed: the result is too large (it handles results up to about 1.8E308)"
runBinOp BinOpTrunc (ValNumber value) (ValNumber digits) =
  let digitsInt = round digits :: Integer
      scale k = (10 :: Rational) ^^ k
      truncated =
        if digitsInt >= 0
          then
            let factor = scale digitsInt
            in fromInteger (truncate (value * factor)) / factor
          else
            let factor = scale (abs digitsInt)
            in fromInteger (truncate (value / factor)) * factor
  -- as many digits are worked out in full
  in if abs digitsInt > fromIntegral largestPower
       then userException $ UserError $
              "TRUNC keeps at most " <> Text.textShow largestPower <> " decimal places, or cuts as many digits before them, but was asked for "
              <> prettyRatio digits
       else continueBackward $ ValNumber truncated
runBinOp BinOpEquals val1             val2                       = runBinOpEquals val1 val2
runBinOp BinOpLeq    (ValNumber num1) (ValNumber num2)           = continueBackward $ ValBool (num1 <= num2)
runBinOp BinOpLeq    (ValString str1) (ValString str2)           = continueBackward $ ValBool (str1 <= str2)
runBinOp BinOpLeq    (ValBool b1)     (ValBool b2)               = continueBackward $ ValBool (b1 <= b2)
runBinOp BinOpLeq    (ValDate d1)     (ValDate d2)               = continueBackward $ ValBool (d1 <= d2)
runBinOp BinOpLeq    (ValTime t1)     (ValTime t2)               = continueBackward $ ValBool (t1 <= t2)
runBinOp BinOpLeq    (ValDateTime u1 _) (ValDateTime u2 _)       = continueBackward $ ValBool (u1 <= u2)
runBinOp BinOpGeq    (ValNumber num1) (ValNumber num2)           = continueBackward $ ValBool (num1 >= num2)
runBinOp BinOpGeq    (ValString str1) (ValString str2)           = continueBackward $ ValBool (str1 >= str2)
runBinOp BinOpGeq    (ValBool b1)     (ValBool b2)               = continueBackward $ ValBool (b1 >= b2)
runBinOp BinOpGeq    (ValDate d1)     (ValDate d2)               = continueBackward $ ValBool (d1 >= d2)
runBinOp BinOpGeq    (ValTime t1)     (ValTime t2)               = continueBackward $ ValBool (t1 >= t2)
runBinOp BinOpGeq    (ValDateTime u1 _) (ValDateTime u2 _)       = continueBackward $ ValBool (u1 >= u2)
runBinOp BinOpLt     (ValNumber num1) (ValNumber num2)           = continueBackward $ ValBool (num1 < num2)
runBinOp BinOpLt     (ValString str1) (ValString str2)           = continueBackward $ ValBool (str1 < str2)
runBinOp BinOpLt     (ValBool b1)     (ValBool b2)               = continueBackward $ ValBool (b1 < b2)
runBinOp BinOpLt     (ValDate d1)     (ValDate d2)               = continueBackward $ ValBool (d1 < d2)
runBinOp BinOpLt     (ValTime t1)     (ValTime t2)               = continueBackward $ ValBool (t1 < t2)
runBinOp BinOpLt     (ValDateTime u1 _) (ValDateTime u2 _)       = continueBackward $ ValBool (u1 < u2)
runBinOp BinOpGt     (ValNumber num1) (ValNumber num2)           = continueBackward $ ValBool (num1 > num2)
runBinOp BinOpGt     (ValString str1) (ValString str2)           = continueBackward $ ValBool (str1 > str2)
runBinOp BinOpGt     (ValBool b1)     (ValBool b2)               = continueBackward $ ValBool (b1 > b2)
runBinOp BinOpGt     (ValDate d1)     (ValDate d2)               = continueBackward $ ValBool (d1 > d2)
runBinOp BinOpGt     (ValTime t1)     (ValTime t2)               = continueBackward $ ValBool (t1 > t2)
runBinOp BinOpGt     (ValDateTime u1 _) (ValDateTime u2 _)       = continueBackward $ ValBool (u1 > u2)
-- String binary operations
runBinOp BinOpContains   (ValString haystack) (ValString needle) = continueBackward $ ValBool (needle `Text.isInfixOf` haystack)
runBinOp BinOpStartsWith (ValString text) (ValString prefix)     = continueBackward $ ValBool (prefix `Text.isPrefixOf` text)
runBinOp BinOpEndsWith   (ValString text) (ValString suffix)     = continueBackward $ ValBool (suffix `Text.isSuffixOf` text)
runBinOp BinOpIndexOf    (ValString haystack) (ValString needle)
  | Text.null needle = continueBackward $ ValNumber 0  -- empty string found at position 0
  | otherwise =
    let (before, match) = Text.breakOn needle haystack
    in if Text.null match
       then continueBackward $ ValNumber (-1)  -- not found
       else continueBackward $ ValNumber (fromIntegral $ Text.length before)
-- SPLIT: STRING → STRING → LIST OF STRING
runBinOp BinOpSplit      (ValString text) (ValString delim) = do
  -- Text.splitOn returns [Text], convert to ValCons/ValNil list with proper allocation
  let parts = Text.splitOn delim text
  listVal <- textListToWHNF parts
  continueBackward listVal
-- CHARAT: STRING → NUMBER → STRING
runBinOp BinOpCharAt     (ValString text) (ValNumber idx) =
  let i = placeInText idx
  in if i < 0 || i >= Text.length text
     then continueBackward $ ValString ""  -- Out of bounds returns empty string
     else continueBackward $ ValString (Text.singleton (Text.index text i))
runBinOp BinOpWhenLast startVal predicateVal = startWhenLast startVal predicateVal
runBinOp BinOpWhenNext startVal predicateVal = startWhenNext startVal predicateVal
runBinOp BinOpValueAt dateVal attrVal = startValueAt dateVal attrVal
-- DATETIME_IN_TZ: DATETIME → STRING → DATETIME. The same instant on another
-- zone's clock. The zone is looked up in the list compiled into the binary
-- ('knownTZ'), which opens no file, because the name may be input text, and
-- not with 'tryLoadTZPure', which DATETIME_FROM_DTZ uses and which opens a file
-- named after the zone. After 2037 a zone that still changes its clocks is
-- refused, as a name in brackets in the text of a DATETIME is
-- ('readDatetimeText'; decided by Claude 2026-12-05, pending Meng's review).
runBinOp BinOpDatetimeInTz (ValDateTime utc _) (ValString tzName) =
  case knownTZ tzName of
    Nothing ->
      userException $ UserError $ "Unknown timezone: '" <> tzName <> "'. Use an IANA timezone name like \"Asia/Singapore\" or \"America/New_York\"."
    Just tz
      | floor (utcTimeToPOSIXSeconds utc) >= endOf2037 && zoneDataEndsEarly tz ->
          userException $ UserError $
            "DATETIME_IN_TZ does not give the local time in " <> tzName <> " after 2037: the time zone data this program carries cannot be relied on then for a zone that still changes its clocks."
              <> " The program cannot work out local time in this zone after 2037 however the zone is given."
      | otherwise -> continueBackward $ ValDateTime utc tzName
runBinOp op          v1 v2
  | isJust (unknownTerm v1) || isJust (unknownTerm v2)           = binOpOnUnknown op v1 v2
runBinOp op          v1               v2
  | Just part <- waitUntilPart v1 <|> waitUntilPart v2           = waitUntilRead part ("an operand of " <> prettyLayout op)
runBinOp _           _                _                          = internalException (RuntimeTypeError "running bin op with invalid operation / value combination")

-- | A built-in operation with an unknown operand (UNKNOWN-EVALUATION-SPEC
-- §4.3, §4.6): the total arithmetic and the comparisons build their term,
-- keyed by their operands; every other operation is Stuck on the unknown,
-- as it always was. A partial operation (DIVIDED BY, MODULO, TO THE POWER
-- OF) stays Stuck until build step 5 can emit its definedness guard, and the
-- string operations, the iterators and the temporal switches are not lifted
-- at this step (assumed, not ruled; §8 step 3).
binOpOnUnknown :: BinOp -> WHNF -> WHNF -> Machine Config
binOpOnUnknown op v1 v2
  | op `elem` [BinOpPlus, BinOpMinus, BinOpTimes, BinOpLeq, BinOpGeq, BinOpLt, BinOpGt] = do
      mt1 <- valueTerm v1
      mt2 <- valueTerm v2
      case (mt1, mt2) of
        (Just a, Just b) -> do
          let t = TBin op a b
          noteTerm t
          continueBackward (ValTerm t)
        _ -> stuckOnOperands v1 v2
  | otherwise = stuckOnOperands v1 v2

-- | Stuck on whatever the two operands wait on, the left's first.
stuckOnOperands :: WHNF -> WHNF -> Machine a
stuckOnOperands v1 v2 =
  case nubTerms (foldMap toList (unknownNames v1) <> foldMap toList (unknownNames v2)) of
    (n : rest) -> stuckOn (n :| rest)
    []         -> internalException (RuntimeTypeError "an operation on an unknown found no unknown")

runBinOpEquals :: WHNF -> WHNF -> Machine Config
runBinOpEquals v1 v2
  | isJust (unknownTerm v1) || isJust (unknownTerm v2) = equalsOnUnknown v1 v2
runBinOpEquals (ValNumber num1)        (ValNumber num2) = continueBackward $ valBool $ num1 == num2
runBinOpEquals (ValString str1)        (ValString str2) = continueBackward $ valBool $ str1 == str2
runBinOpEquals (ValDate d1)            (ValDate d2) = continueBackward $ valBool $ d1 == d2
runBinOpEquals (ValTime t1)            (ValTime t2) = continueBackward $ valBool $ t1 == t2
runBinOpEquals (ValDateTime u1 _)      (ValDateTime u2 _) = continueBackward $ valBool $ u1 == u2
runBinOpEquals ValNil                  ValNil           = continueBackward $ valBool True
runBinOpEquals (ValCons r1 rs1)        (ValCons r2 rs2) = do
  pushFrame (EqConstructor1 Nothing r2 [(rs1, rs2)])
  continueRef r1
runBinOpEquals ValNil                  (ValCons _ _)   = continueBackward $ ValBool False
runBinOpEquals (ValCons _ _)           ValNil           = continueBackward $ ValBool False
runBinOpEquals (ValConstructor n1 rs1) (ValConstructor n2 rs2)
  | sameResolved n1 n2 && length rs1 == length rs2 =
    let
      pairs = zip rs1 rs2
    in
      case pairs of
        [] -> continueBackward $ ValBool True
        ((r1, r2) : rss) -> do
          pushFrame (EqConstructor1 Nothing r2 rss)
          continueRef r1
  | otherwise                                           = continueBackward $ ValBool False
-- The party and the act of a WAITUNTIL are two constructors that belong to no
-- declared type, and stand in an event whatever its party and action types
-- are. The clause above compares them with a constructor. Neither is equal to
-- a STRING, a NUMBER, a LIST or any other value that has an equality.
runBinOpEquals v1 v2
  | clockEvent v1 && supportsEquality v2 || clockEvent v2 && supportsEquality v1
  = continueBackward $ ValBool False
  where
    clockEvent = \ case
      ValNeverMatchesParty -> True
      ValNeverMatchesAct   -> True
      _                    -> False
-- TODO: we probably also want to check ValObligations for equality
runBinOpEquals v1                       v2              = userException (EqualityOnUnsupportedType v1 v2)

-- | @EQUALS@ with an unknown on either side (UNKNOWN-EVALUATION-SPEC §4.6).
--
-- The same keyed term on both sides is @TRUE@ when its type supports
-- equality (the identity rule, U6, U6b, C1), and the unsupported-type error
-- when that type is a function or a @CONTRACT@; a type that only contains
-- one, or is not known, is Stuck on the term, which is what it was before.
-- Otherwise an equality over @BOOLEAN@s is the biconditional, a connective
-- and not an atom, and any other equality is a comparison atom keyed by its
-- two sides. A side that cannot be read without forcing anything, or a
-- determined side of a type equality does not support, keeps the answer it
-- had before this step: Stuck on the unknown, or the unsupported-type error
-- for a function on the left.
equalsOnUnknown :: WHNF -> WHNF -> Machine Config
equalsOnUnknown v1 v2 = do
  mt1 <- valueTerm v1
  mt2 <- valueTerm v2
  case (mt1, mt2) of
    (Just a, Just b)
      | a == b -> termEqualityType a >>= \ case
          EqualitySupported   -> do
            noteTerm a
            continueBackward (valBool True)
          EqualityUnsupported -> userException (EqualityOnUnsupportedType v1 v2)
          EqualityExcluded    -> stuckOn (termNamesNE a)
      | otherwise -> do
          ta <- termEqualityType a
          tb <- termEqualityType b
          case (ta, tb) of
            (EqualityUnsupported, _) -> userException (EqualityOnUnsupportedType v1 v2)
            (_, EqualityUnsupported) -> userException (EqualityOnUnsupportedType v1 v2)
            (EqualitySupported, EqualitySupported) -> do
              booleans <- (||) <$> isBooleanTerm a <*> isBooleanTerm b
              let t = if booleans
                        then biconditional (asTruth a) (asTruth b)
                        else Unknown (TBin BinOpEquals a b)
              case t of
                Known bool -> continueBackward (valBool bool)
                Unknown u  -> do
                  noteTerm u
                  continueBackward (termValue u)
            _ -> stuckOnOperands v1 v2
    _ | isJust (unknownTerm v1) -> stuckOnOperands v1 v2
      | supportsEquality v1      -> stuckOnOperands v1 v2
      | otherwise                -> userException (EqualityOnUnsupportedType v1 v2)

-- | A Boolean that is known, or a term (§4.3's table, over values that are
-- already in hand).
data Truth = Known Bool | Unknown Term

asTruth :: Term -> Truth
asTruth t = case t of
  TCon c [] | getUnique c == getUnique TypeCheck.trueRef  -> Known True
            | getUnique c == getUnique TypeCheck.falseRef -> Known False
  _ -> Unknown t

andTruth, orTruth :: Truth -> Truth -> Truth
andTruth (Known False) _           = Known False
andTruth (Known True)  r           = r
andTruth (Unknown _)   (Known False) = Known False
andTruth (Unknown p)   (Known True)  = Unknown p
andTruth (Unknown p)   (Unknown q)   = Unknown (TConn ConnAnd p q)
orTruth (Known True)   _           = Known True
orTruth (Known False)  r           = r
orTruth (Unknown _)    (Known True)  = Known True
orTruth (Unknown p)    (Known False) = Unknown p
orTruth (Unknown p)    (Unknown q)   = Unknown (TConn ConnOr p q)

notTruth :: Truth -> Truth
notTruth (Known b)   = Known (not b)
notTruth (Unknown p) = Unknown (TNot p)

-- | @a EQUALS b@ over @BOOLEAN@s: @(a AND b) OR (NOT a AND NOT b)@ (§4.6).
biconditional :: Truth -> Truth -> Truth
biconditional a b = orTruth (andTruth a b) (andTruth (notTruth a) (notTruth b))

-- | Whether a term is a @BOOLEAN@, as far as its form or its declared type
-- says.
isBooleanTerm :: Term -> Machine Bool
isBooleanTerm = \ case
  TCon c [] -> pure (getUnique c == getUnique TypeCheck.trueRef || getUnique c == getUnique TypeCheck.falseRef)
  TNot{}    -> pure True
  TConn{}   -> pure True
  TBin op _ _ -> pure (op `elem` [BinOpEquals, BinOpLeq, BinOpGeq, BinOpLt, BinOpGt])
  TInput _ ty    -> pure (maybe False isBooleanType ty)
  TField _ _ ty  -> pure (maybe False isBooleanType ty)
  TCall (TInput _ (Just fty)) args -> pure (maybe False isBooleanType (callResultType fty (length args)))
  _ -> pure False
  where
    isBooleanType = \ case
      TyApp _ r [] -> getUnique r == TypeCheck.booleanUnique
      _            -> False

-- | The type an assumed function's result has once it is given this many
-- arguments, if it takes that many.
callResultType :: Type' Resolved -> Int -> Maybe (Type' Resolved)
callResultType ty n = case ty of
  Forall _ _ t -> callResultType t n
  Fun _ ps r
    | length ps == n -> Just r
    | length ps > n  -> Just (Fun emptyAnno (drop n ps) r)
  _ -> Nothing

-- | What equality can say about two copies of one keyed term (§4.6, U6b).
data EqualityType
  = EqualitySupported
    -- ^ no function or @CONTRACT@ anywhere inside: the identity rule applies
  | EqualityUnsupported
    -- ^ a function or a @CONTRACT@ itself: the unsupported-type error
  | EqualityExcluded
    -- ^ one inside, or a type that is not known: the term stays unknown

termEqualityType :: Term -> Machine EqualityType
termEqualityType = \ case
  TInput _ ty    -> equalityType ty
  TField _ _ ty  -> equalityType ty
  TCall (TInput _ (Just fty)) args -> do
    fty' <- expandTypeHead fty
    equalityType (callResultType fty' (length args))
  TCall{}        -> pure EqualityExcluded
  TBin{}         -> pure EqualitySupported
  TNot{}         -> pure EqualitySupported
  TConn{}        -> pure EqualitySupported
  TNumber{}      -> pure EqualitySupported
  TString{}      -> pure EqualitySupported
  TDate{}        -> pure EqualitySupported
  TTime{}        -> pure EqualitySupported
  TDateTime{}    -> pure EqualitySupported
  TNil           -> pure EqualitySupported
  TCons a b      -> worst <$> traverse termEqualityType [a, b]
  TCon _ ts      -> worst <$> traverse termEqualityType ts
  where
    worst ts
      | any isUnsupported ts = EqualityUnsupported
      | all isSupported ts   = EqualitySupported
      | otherwise            = EqualityExcluded
    isUnsupported = \ case EqualityUnsupported -> True; _ -> False
    isSupported   = \ case EqualitySupported -> True; _ -> False

-- | The declared type's verdict: a function or @CONTRACT@ type itself is
-- unsupported; a type with one anywhere inside, through declared records, or
-- a type variable, an inference variable or a type the module does not
-- describe, is excluded; anything else is supported. A synonym is read as
-- the type it names, at the top and inside ('expandTypeHead'), so @f@ of a
-- synonym @Fn@ for a function type is a function. @typeHasFunctionComponent@
-- (in the DMN exporter) walks the same structure.
equalityType :: Maybe (Type' Resolved) -> Machine EqualityType
equalityType = \ case
  Nothing -> pure EqualityExcluded
  Just ty0 -> expandTypeHead ty0 >>= \ ty -> case ty of
    Fun{} -> pure EqualityUnsupported
    TyApp _ r _ | getUnique r == TypeCheck.contractUnique -> pure EqualityUnsupported
    _ -> do
      ok <- functionFree Set.empty ty
      pure (if ok then EqualitySupported else EqualityExcluded)
  where
    functionFree seen ty0 = expandTypeHead ty0 >>= \ case
      TyApp _ r ts
        | u `elem` primitives -> pure True
        | u `elem` [TypeCheck.listUnique, TypeCheck.maybeUnique, TypeCheck.eitherUnique] ->
            allM (functionFree seen) ts
        | u == TypeCheck.contractUnique -> pure False
        | Set.member u seen -> pure True
        | otherwise -> typeComponents u >>= \ case
            Nothing    -> pure False
            Just comps -> allM (functionFree (Set.insert u seen)) comps
        where u = getUnique r
      _ -> pure False
    primitives =
      [ TypeCheck.numberUnique, TypeCheck.stringUnique, TypeCheck.booleanUnique
      , TypeCheck.dateUnique, TypeCheck.timeUnique, TypeCheck.datetimeUnique ]
    allM f = foldr (\ x acc -> f x >>= \ b -> if b then acc else pure False) (pure True)

-- | The field types of a declared type with no parameters, read from its
-- constructors; 'Nothing' if the module does not describe it so. A synonym
-- is not such a type: 'expandTypeHead' reads it as the type it names first.
typeComponents :: Unique -> Machine (Maybe [Type' Resolved])
typeComponents u = do
  entityInfo <- getEntityInfo
  case Map.lookup u entityInfo of
    Just (_, TypeCheck.KnownType 0 _ Nothing) ->
      let fields =
            [ map (\ (MkOptionallyNamedType _ _ t) -> t) ps
            | (_, (_, TypeCheck.KnownTerm (Fun _ ps (TyApp _ r [])) Constructor)) <- Map.toList entityInfo
            , getUnique r == u
            ]
      in pure (Just (concat fields))
    _ -> pure Nothing

-- | A type with any synonym at its head replaced by the type it names, as
-- the type checker's @tryExpandTypeSynonym@ does, until the head is not a
-- synonym: @Fn@, declared @IS FUNCTION FROM NUMBER TO NUMBER@, is that
-- function type. A synonym in a declaration cycle is installed without a
-- body and does not expand; the fuel bounds a cycle that arrives otherwise.
expandTypeHead :: Type' Resolved -> Machine (Type' Resolved)
expandTypeHead ty0 = do
  entityInfo <- getEntityInfo
  let go :: Int -> Type' Resolved -> Type' Resolved
      go fuel ty = case ty of
        TyApp _ r args
          | fuel > 0
          , Just (_, TypeCheck.KnownType _ params (Just body)) <- Map.lookup (getUnique r) entityInfo ->
              go (fuel - 1) (TypeCheck.substituteType (Map.fromList (zipWith (\ p a -> (getUnique p, a)) params args)) body)
        _ -> ty
  pure (go 100 ty0)

-- | The type of a constructor's i-th field, as its declaration gives it.
constructorFieldType :: Resolved -> Int -> Machine (Maybe (Type' Resolved))
constructorFieldType con i = do
  entityInfo <- getEntityInfo
  pure case Map.lookup (getUnique con) entityInfo of
    Just (_, TypeCheck.KnownTerm ty Constructor) -> fieldOf ty
    _ -> Nothing
  where
    fieldOf = \ case
      Forall _ _ t -> fieldOf t
      Fun _ ps _   -> case drop i ps of
        (MkOptionallyNamedType _ _ t : _) -> Just t
        []                                -> Nothing
      _ -> Nothing

-- | Whether the match in progress is a record's generated selector (built by
-- 'evalConDecl'): its own one-branch CONSIDER, with no source position, that
-- matches the constructor and answers with one of the fields it binds. If so,
-- and the constructor is the only one its type has, that field's name and
-- declared type. A type with several constructors gets no field path: an
-- unknown of it may be one without the field, whose selector has no branch
-- for it, so @s's radius@ for a @Shape@ that may be a @Square@ stays Stuck on
-- @s@, as it was before this step.
selectorProjection :: Resolved -> [Pattern Resolved] -> Machine (Maybe (Resolved, Maybe (Type' Resolved)))
selectorProjection con ps = do
  stack <- liftIO . readIORef =<< asks (.stack)
  case stack.frames of
    (ConsiderWhen1 _ _ (App ann body []) [] _ : _)
      | isNothing ann.range
      , Just vars <- traverse patVar ps
      , Just i <- elemIndex (getUnique body) (map getUnique vars) -> do
          sole <- isSoleConstructor con
          if sole
            then do
              ty <- constructorFieldType con i
              pure (Just (body, ty))
            else pure Nothing
    _ -> pure Nothing
  where
    patVar = \ case
      PatVar _ v -> Just v
      _          -> Nothing

-- | Whether a constructor is the only one the type it builds has, as the
-- module's entity information describes that type. 'False' when the
-- constructor or its type is not described.
isSoleConstructor :: Resolved -> Machine Bool
isSoleConstructor con = do
  entityInfo <- getEntityInfo
  pure case Map.lookup (getUnique con) entityInfo >>= builds . snd of
    Nothing -> False
    Just u  -> length [ () | (_, e) <- Map.elems entityInfo, builds e == Just u ] == 1
  where
    builds = \ case
      TypeCheck.KnownTerm ty Constructor -> resultHead ty
      _                                  -> Nothing
    resultHead = \ case
      Forall _ _ t          -> resultHead t
      Fun _ _ (TyApp _ r _) -> Just (getUnique r)
      TyApp _ r _           -> Just (getUnique r)
      _                     -> Nothing

-- | The names a term waits on, non-empty.
termNamesNE :: Term -> NonEmpty Term
termNamesNE t = case termNames t of
  (n : rest) -> n :| rest
  []         -> t :| []

-- | The term a value stands for, read without forcing anything (§8 step 3):
-- its determined parts must already be values, or unevaluated literals, or
-- names bound to either, and the whole no larger than a bound. 'Nothing' for
-- a value that cannot be read so, or that no term describes, a function.
valueTerm :: WHNF -> Machine (Maybe Term)
valueTerm v = do
  budget <- liftIO (newIORef termReadBound)
  readValueTerm budget v

-- | The term a reference's value stands for, read the same way.
refTerm :: Reference -> Machine (Maybe Term)
refTerm r = do
  budget <- liftIO (newIORef termReadBound)
  readRefTerm budget r

-- | How many steps 'valueTerm' takes before it gives up: one for each value
-- node it reads and one for each alias (a name bound to a name) it follows,
-- so that a cycle of aliases, @one IS two@ and @two IS one@, ends too.
termReadBound :: Int
termReadBound = 1000

readValueTerm :: IORef Int -> WHNF -> Machine (Maybe Term)
readValueTerm budget v = do
  left <- liftIO (readIORef budget)
  if left <= 0
    then pure Nothing
    else do
      liftIO (writeIORef budget (left - 1))
      case v of
        ValAssumed r ty    -> pure (Just (TInput r ty))
        ValTerm t          -> pure (Just t)
        ValNumber q        -> pure (Just (TNumber q))
        ValString s        -> pure (Just (TString s))
        ValDate d          -> pure (Just (TDate d))
        ValTime t          -> pure (Just (TTime t))
        ValDateTime u tz   -> pure (Just (TDateTime u tz))
        ValNil             -> pure (Just TNil)
        ValCons r1 r2      -> do
          a <- readRefTerm budget r1
          b <- readRefTerm budget r2
          pure (TCons <$> a <*> b)
        ValConstructor c rs -> fmap (TCon c) . sequence <$> traverse (readRefTerm budget) rs
        _ -> pure Nothing

readRefTerm :: IORef Int -> Reference -> Machine (Maybe Term)
readRefTerm budget r = do
  left <- liftIO (readIORef budget)
  if left <= 0 then pure Nothing else readThunk r >>= \ case
    WHNF v -> readValueTerm budget v
    -- not the placeholder a recorded part holds ('laterPlaceholder', legalese/l4-ide#1376)
    Unevaluated _ e _ | isLaterPlaceholder e -> pure Nothing
    Unevaluated _ (Lit _ lit) _ -> readValueTerm budget =<< runLit lit
    Unevaluated _ (App _ n []) env | Just r' <- Map.lookup (getUnique n) env -> hop r'
    Unevaluated _ (Var _ n) env    | Just r' <- Map.lookup (getUnique n) env -> hop r'
    _ -> pure Nothing
  where
    hop r' = do
      liftIO (modifyIORef' budget (subtract 1))
      readRefTerm budget r'

-- | The value forms 'runBinOpEquals' compares, when both sides have one.
supportsEquality :: WHNF -> Bool
supportsEquality = \ case
  ValNumber {}      -> True
  ValString {}      -> True
  ValDate {}        -> True
  ValTime {}        -> True
  ValDateTime {}    -> True
  ValNil            -> True
  ValCons {}        -> True
  ValConstructor {} -> True
  _                 -> False

infinityDay :: Time.Day
infinityDay = Time.fromGregorian 9999 12 31

-- | A temporal iterator's predicate returned something other than a BOOLEAN.
-- An unknown is not of the wrong type: name it.
iteratorNotBoolean :: Text -> WHNF -> Machine a
iteratorNotBoolean _    v | Just ns <- unknownNames v = stuckOn ns
iteratorNotBoolean what _              =
  userException $ UserError (what <> " expects predicate returning BOOLEAN")

applyDatePredicate :: WHNF -> Time.Day -> Machine Config
applyDatePredicate predicate day = do
  argRef <- allocateValue (ValDate day)
  pushFrame (App1 [argRef] Nothing)
  continueBackward predicate

-- NOTE (T6): the getTemporalContext calls in the iterator starters below are
-- frame plumbing (save/override), not context observations. The per-day
-- contexts override only the currently-latent tcValidTime/tcRule* axes, so
-- fingerprinted caches deliberately remain valid across iteration days.
startEverBetween :: WHNF -> WHNF -> WHNF -> Machine Config
startEverBetween startVal endVal predicate = do
  startDay <- expectDateValue startVal
  endDay <- expectDateValue endVal
  case compare startDay endDay of
    GT -> continueBackward (valBool False)
    _ -> do
      originalCtx <- getTemporalContext
      let step = if startDay <= endDay then 1 else -1
          ctxForDay = applyEvalClauses [UnderValidTime startDay, UnderRulesEffectiveAt startDay] originalCtx
      putTemporalContext ctxForDay
      pushFrame (EverBetweenFrame originalCtx predicate endDay startDay step)
      applyDatePredicate predicate startDay

startAlwaysBetween :: WHNF -> WHNF -> WHNF -> Machine Config
startAlwaysBetween startVal endVal predicate = do
  startDay <- expectDateValue startVal
  endDay <- expectDateValue endVal
  case compare startDay endDay of
    GT -> continueBackward (valBool True)
    _ -> do
      originalCtx <- getTemporalContext
      let step = if startDay <= endDay then 1 else -1
          ctxForDay = applyEvalClauses [UnderValidTime startDay, UnderRulesEffectiveAt startDay] originalCtx
      putTemporalContext ctxForDay
      pushFrame (AlwaysBetweenFrame originalCtx predicate endDay startDay step)
      applyDatePredicate predicate startDay

startWhenLast :: WHNF -> WHNF -> Machine Config
startWhenLast startVal predicate = do
  startDay <- expectDateValue startVal
  originalCtx <- getTemporalContext
  let ctxForDay = applyEvalClauses [UnderValidTime startDay, UnderRulesEffectiveAt startDay] originalCtx
  putTemporalContext ctxForDay
  pushFrame (WhenLastFrame originalCtx predicate startDay)
  applyDatePredicate predicate startDay

startWhenNext :: WHNF -> WHNF -> Machine Config
startWhenNext startVal predicate = do
  startDay <- expectDateValue startVal
  originalCtx <- getTemporalContext
  let ctxForDay = applyEvalClauses [UnderValidTime startDay, UnderRulesEffectiveAt startDay] originalCtx
  putTemporalContext ctxForDay
  pushFrame (WhenNextFrame originalCtx predicate startDay infinityDay)
  applyDatePredicate predicate startDay

startValueAt :: WHNF -> WHNF -> Machine Config
startValueAt dateVal attrVal = do
  day <- expectDateValue dateVal
  originalCtx <- getTemporalContext
  let ctxForDay = applyEvalClauses [UnderValidTime day, UnderRulesEffectiveAt day] originalCtx
  putTemporalContext ctxForDay
  pushFrame (ValueAtFrame originalCtx)
  applyDatePredicate attrVal day

-- ---------------------------------------------------------------------------
-- Deep pinning (smucclaw/l4-ide#934)
--
-- An EVAL clause builtin used to restore the ambient temporal context as soon
-- as its argument reached WHNF. For a scalar that is exact (WHNF = NF), but a
-- constructor, record or list returned from under the pin carries UNFORCED
-- child thunks out of the scope, and those are forced later under the AMBIENT
-- context. The pin then silently did not hold for them: the reported symptom
-- was `EVAL UNDER RULES EFFECTIVE AT (Date 1 6 2023) (JUST `GST rate`)`
-- answering @JUST OF 9@ (today's regime) where the same expression without the
-- `JUST` answered @7@ (the pinned regime), with no diagnostic and identical
-- types.
--
-- RULING (recorded in specs/todo/TEMPORAL-RULE-VERSION-DESIGN.md §1.4.1): the
-- pin is DEEP. `EVAL UNDER … e` means "the value of @e@, computed under this
-- context", not "the outermost constructor of @e@".
--
-- FORCING ALONE IS NOT ENOUGH, and this is the whole subtlety. Deep-forcing
-- the result under the pin does NOT change the answer, because a child
-- reference of a pinned result is usually the SHARED module-level thunk
-- (@allocate_@ short-circuits a @Var@ argument to 'expectTerm' rather than
-- minting a fresh thunk). Forcing it under the pin installs a 'WHNFWhen'
-- cache fingerprinted on the pinned axes; when the printer forces it again
-- after the context is restored, T6's 'validFor' correctly rejects that cache
-- and RE-forces under the ambient context — back to the wrong answer. T6 is
-- doing its job; the value simply has to leave the scope.
--
-- So the pin runs in two passes, both while the pinned context is installed:
--
--   1. FORCE every reachable child ('driveDeepPin', an explicit worklist over
--      the frame stack, de-duplicated by 'Address'), to 'wholeReadBudget':
--      200 levels of nesting, each list as far as its list length limit, a
--      cell taking no level of the cells after it, and all the lists together
--      as far as 'totalListCells' (legalese/l4-ide#1485). That is whatever
--      asks, so that a pinned list that a rule computes with is pinned to the
--      same cell for 'l4 run' as for 'l4 batch'.
--   2. SNAPSHOT ('snapshotRef'): rebuild the result with every reachable
--      reference replaced by a FRESH reference holding a plain 'WHNF' — a
--      context-independent, final cache that nothing will ever re-derive. The
--      originals are never mutated, so the rest of the program keeps its
--      sharing and its own context-sensitivity. Pass 2 forces nothing (pass 1
--      already did), so it is ordinary monadic recursion rather than more
--      frames, and it can carry a proper memo.
--
-- Reachability is 'Foldable' on 'Value', which is exactly what
-- 'L4.EvaluateLazy.nfAux' traverses — the same fields, and nothing inside a
-- 'ValClosure' or 'ValEnvironment' (whose environments are not @a@-shaped).
--
-- Three boundaries, all deliberate:
--
--   * CLOSURES are opaque to both passes, as they are to 'nfAux'. A function
--     returned from under a pin still reads the AMBIENT context when it is
--     later applied: a pin cannot follow a value into a scope it does not
--     dominate. Asserted by case I of the fixture.
--   * A BACK-EDGE into a force we are still inside ('blackholedHere') is
--     skipped rather than forced, so a self-referential value whose recursion
--     runs through the pin keeps printing instead of raising "Infinite loop".
--   * Beyond the depth budget the original reference is kept: what is read
--     there is read under the ambient context, and nothing says so
--     (legalese/l4-ide#1491 asks the pin to warn). A list past its limit, or
--     past the total of cells, is pinned as far as that, and what lies past it
--     fails, naming the limit, if something reads it ('pinKids').
--
-- The cost is strictness: a field the consumer never demands is now forced,
-- so an error or a divergence hiding in an undemanded field of a pinned
-- result becomes reachable. Measured against the corpus, nothing in the tree
-- relies on that laziness.

-- | Pass 1 entry: force @val@'s reachable children while the pinned context is
-- still installed. The 'DeepPinRestore' frame pushed underneath restores
-- @originalCtx@ once pass 2 has handed the snapshot back.
startDeepPin :: TemporalContext -> WHNF -> Machine Config
startDeepPin originalCtx val = do
  pushFrame (DeepPinRestore originalCtx)
  count <- liftIO (newIORef 0)
  kids <- pinKids wholeReadBudget { tally = Just count } val
  driveDeepPin kids Set.empty [] val

-- | The children of a value that the pin has forced, with the budget each is
-- read with ('readChildren'). A cell of a list is counted against the total of
-- all the lists of the pinned value ('totalListCells'), as 'L4.EvaluateLazy.nf'
-- counts the cells of an answer. A list that goes on past its limit, or past
-- the total, cannot be pinned whole: pass 1 does not force the rest of it, and
-- pass 2 ('snapshotVal', 'snapshotRef') puts a reference there that fails and
-- names the limit when it is read, since the rest would otherwise be read under
-- the ambient context and give a wrong answer with nothing to show it
-- (legalese/l4-ide#1485). So a rule that reads only the start of a long list
-- answers, and one that reads past the limit fails. The pin reads to
-- 'wholeReadBudget' whoever asks: the value it pins is not the answer that is
-- shown, and a rule may compute with all of it.
pinKids :: ReadBudget -> WHNF -> Machine [(ReadBudget, Reference)]
pinKids d val = case val of
  ValCons {}
    | not (consRead d) -> pure (readChildren d val)
    | otherwise -> do
        tooMany <- liftIO (countCell d)
        pure (if tooMany then [] else readChildren d val)
  _ -> pure (readChildren d val)

-- | One step of pass 1. @kids@ are the children of the value just forced,
-- each with the budget it is read with ('readChildren', the one rule
-- 'L4.EvaluateLazy.nf' reads by); @seen@ are the addresses already scheduled;
-- @pending@ is the rest of the worklist; @result@ is the pinned value, handed
-- to pass 2 once the worklist drains. A child whose budget is spent is not
-- forced: 'L4.EvaluateLazy.nf' does not read it either.
driveDeepPin :: [(ReadBudget, Reference)] -> Set Address -> [(ReadBudget, Reference)] -> WHNF -> Machine Config
driveDeepPin kids seen pending result =
  step seen ([ kid | kid@(d, _) <- kids, not (exhausted d) ] <> pending)
  where
    step :: Set Address -> [(ReadBudget, Reference)] -> Machine Config
    step _seen [] = do
      (_memo, snapshot) <- snapshotVal wholeReadBudget Map.empty result
      continueBackward snapshot
    step seen' ((d', r) : rest)
      | r.address `Set.member` seen' = step seen' rest
      | otherwise = do
          backEdge <- blackholedHere r
          let seen'' = Set.insert r.address seen'
          if backEdge
            then step seen'' rest
            else do
              pushFrame (DeepPinStep d' seen'' rest result)
              continueRef r

-- | Pass 2 on a value: replace each child reference by its snapshot,
-- threading the memo left to right. Forces nothing.
snapshotVal :: ReadBudget -> Map Address Reference -> WHNF -> Machine (Map Address Reference, WHNF)
snapshotVal d memo0 val = case val of
  -- the cell after the last one that may be read: the pin did not force its
  -- element or its rest, and they are not left to be read under the ambient
  -- context, but fail, naming the limit, if anything reads them
  ValCons {} | not (consRead d) -> do
    failing <- allocateValue (ValNullaryBuiltinFun (NullaryFails (pinCutMessage d.limit)))
    pure (memo0, ValCons failing failing)
  _ -> snapshotKids
  where
    snapshotKids = do
      (memo', rs) <- mapAccumLM snapshotKid memo0 (readChildren d val)
      pure (memo', refill rs val)
    snapshotKid memo (d', r) = snapshotRef d' memo r
    -- 'Traversable' and 'Foldable' agree on order, so refilling in list order
    -- is the exact inverse of 'toList'.
    refill :: [Reference] -> WHNF -> WHNF
    refill rs v = evalState (traverse (const next) v) rs
      where
        next = state \ case
          (x : xs) -> (x, xs)
          []       -> error "internal error: deep pin snapshot lost a reference"

    mapAccumLM :: Monad m => (s -> a -> m (s, b)) -> s -> [a] -> m (s, [b])
    mapAccumLM f = go
      where
        go s []       = pure (s, [])
        go s (x : xs) = do
          (s', y) <- f s x
          (s'', ys) <- go s' xs
          pure (s'', y : ys)

-- | Pass 2 on a reference. Returns a FRESH reference holding a plain 'WHNF'
-- of the snapshotted value, so the pinned answer can never be re-derived
-- under a later context. The original reference is left untouched.
--
-- Three cases keep the original reference instead: the depth budget is spent;
-- the thunk is still 'Unevaluated' and is being forced (pass 1 skipped it as a
-- back-edge; one that no thread entered, because the total of cells was
-- spent, gets a reference that fails when it is read); or the
-- address is already in the memo, in which case its snapshot is reused so
-- sharing and cycles in the pinned value survive as sharing and cycles in the
-- snapshot. The memo is seeded with a placeholder BEFORE recursing, which is
-- what makes a cycle terminate.
snapshotRef :: ReadBudget -> Map Address Reference -> Reference -> Machine (Map Address Reference, Reference)
snapshotRef d memo r
  | Just r' <- Map.lookup r.address memo = pure (memo, r')
  | exhausted d = pure (memo, r)
  | otherwise = do
      thunk <- readThunk r
      case thunk of
        -- never entered by a thread: pass 1 did not force it, because the lists
        -- of the pinned value hold more cells together than the total allows
        -- ('pinKids'); one that is being forced (a back-edge) keeps its reference
        Unevaluated tids _ _
          | Set.null tids -> do
              failing <- allocateValue (ValNullaryBuiltinFun (NullaryFails pinTallyMessage))
              pure (memo, failing)
          | otherwise -> pure (memo, r)
        WHNF v           -> freeze Nothing v
        WHNFWhen fp v _ _ -> freeze (Just fp.crLedgerReads) v
  where
    freeze held v = do
      r' <- allocateValue v
      -- a pinned copy of a default is still that default (W8's event)
      lookupPresumable r >>= traverse_ (registerPresumable r')
      lookupWritten r >>= traverse_ (registerWritten r')
      -- (a pinned copy of a ledger read is still that read: legalese/l4-ide#1264)
      maybe (lookupRead r) (pure . Just) held >>= traverse_ (registerRead r')
      let memo' = Map.insert r.address r' memo
      (memo'', v') <- snapshotVal d memo' v
      liftIO (writeIORef r'.pointer (WHNF v'))
      pure (memo'', r')

-- ----------------------------------------------------------------------------
-- What a record holds (legalese/l4-ide#1093)
-- ----------------------------------------------------------------------------

-- | The value of a @RECORD@, a @COMMIT@, an @ATTEST@ or an @ADVISE@: as it was when it
-- was made, with everything in it. Its parts used to be worked out when something first
-- needed them, from the records there were by then, so a @RECALL@ inside a @LIST@ that
-- was recorded on one day could answer with what was recorded on a later one.
--
-- A part that is not worked out when the record is made is worked out when it is needed,
-- as before, but from that 'Moment': the records, the acting party and the temporal
-- context there were ('workedLater'). So whoever reads it gets what it was, a record
-- takes no answer away, and one that nobody reads costs nothing. A part that fails,
-- never ends or waits for an input nobody supplied matters only to who reads it (card
-- LED, ruled by Meng 2026-10-24: a verdict stands beside a recorded value that nobody
-- needed).
--
-- The parts are worked out at once as far as 'recordingSteps' go, outside the directive's
-- counted budgets as the listing's work is. The value is the same either way. What it
-- buys is the check on the two sides of a compound: a read made at once is a read of the
-- side that records, and is refused where the same @RECALL@ recorded bare is. One made
-- later is not checked.
--
-- A part that makes a record of its own is worked out in those steps or not at all: later
-- its record would land after those that were made since ('changeStore').
--
-- As under a pin, the body of a function is left alone: it reads what there is when it
-- is applied.
--
-- (Decided by Claude 2026-12-25, pending Meng's review.)
wholeRecord :: Text -> WHNF -> Machine WHNF
wholeRecord what value
  | null value = pure value
  | otherwise = do
      moment <- thisMoment what
      budget <- liftIO (newIORef recordingSteps)
      copies <- liftIO (newIORef Map.empty)
      -- a value in which nothing depends on the moment is recorded as it is
      needed <- liftIO (newIORef False)
      let whole v = traverse part v
          part r = do
            done <- readEvalRef (.recordedParts)
            copied <- Map.lookup r.address <$> liftIO (readIORef copies)
            case copied of
              _ | r.address `Set.member` done -> pure r
              Just r' -> pure r'
              Nothing -> do
                r' <- workedAt r
                r' <$ liftIO (modifyIORef' copies (Map.insert r.address r'))
          workedAt r = attempt budget r >>= \ case
            Worked v -> do
              dated  <- readThunk r >>= \ case { WHNFWhen {} -> pure True; _ -> pure False }
              marked <- (\ rds wrs -> isJust rds || isJust wrs) <$> lookupRead r <*> lookupWritten r
              -- a part that is a duty whose working-out recorded is not kept as a value:
              -- it goes back to what it was, and would record again each time it is used
              -- ('UpdateThunk', legalese/l4-ide#1321). The record holds the copy of it.
              unkept <- readThunk r >>= \ case { Unevaluated {} -> pure True; _ -> pure False }
              when (dated || marked || unkept) $ liftIO (writeIORef needed True)
              r' <- allocateValue v
              lookupPresumable r >>= traverse_ (registerPresumable r')
              -- before its own parts, which may lead back to it
              liftIO (modifyIORef' copies (Map.insert r.address r'))
              v' <- whole v
              r' <$ liftIO (writeIORef r'.pointer (WHNF v'))
            NotNow -> liftIO (writeIORef needed True) >> workedLater moment r
            GivenUp e -> liftIO (writeIORef needed True) >> failsAs r e
      copy <- whole value
      copied <- liftIO (readIORef needed)
      parts <- liftIO (readIORef copies)
      done <- asks (.recordedParts)
      liftIO (modifyIORef' done (Set.union (if copied then Set.fromList (map (.address) (Map.elems parts)) else Map.keysSet parts)))
      pure (if copied then copy else value)
  where
    -- one step for looking at a part, so that a value with very many ends
    attempt budget r = do
      left <- liftIO (atomicModifyIORef' budget \ n -> (n - 1, n))
      readThunk r >>= \ case
        _ | left <= 0 -> pure NotNow
        WHNF v        -> pure (Worked v)
        _             -> do
          -- no step of this is counted as the program's own on an unknown (§4.5), nor is
          -- an input it meets one that the answer turns on. In a part of a part, or in a
          -- row of the listing, the budget that is running goes on
          steps   <- readEvalRef (.unknownSteps)
          reached <- readEvalRef (.unknownReached)
          nested  <- (>= 0) <$> readEvalRef (.displaySteps)
          before  <- swapCtxReads noReads
          tracing <- asks (.evalTrace)
          traced  <- liftIO (newIORef mempty)
          unless nested $ writeEvalRef (.displaySteps) left
          writeEvalRef (.sidesClash) False
          beside <- asks (.runBeside)
          result <- local (\ st -> st {evalTrace = traced <$ tracing}) (tryOutsideCountedBudgets (beside emptyStack (continueRef r)))
          unless nested do
            readEvalRef (.displaySteps) >>= liftIO . writeIORef budget
            stopDisplayBudget
          writeEvalRef (.unknownSteps) steps
          writeEvalRef (.unknownReached) reached
          mine <- swapCtxReads noReads
          noteCtxRead (before <> mine)
          clash <- readEvalRef (.sidesClash)
          case result of
            Right v -> do
              -- its trace is the run's, in a frame of its own like that of any other value
              -- that is waited for (a run on a stack of its own ends in a 'Pop' already)
              for_ tracing \ tr -> liftIO (readIORef traced >>= \ tas -> modifyIORef' tr (<> DList.cons Push tas))
              pure (Worked v)
            Left e
              | clash                                                       -> raiseException e
              | UserEvalException (OverBudget _) <- e                       -> raiseException e
              | UserEvalException (NotEvaluated _ _) <- e                   -> raiseException e
              | UserEvalException DisplayBudgetExhausted <- e, nested       -> raiseException e
              -- it would record again if it were worked out again
              | mine.crLedgerWrite -> pure $ GivenUp case e of
                  UserEvalException DisplayBudgetExhausted -> UserEvalException (UserError (recordsLate what))
                  _                                        -> e
              -- the steps that are taken when a record is made ran out: the part is worked out
              -- when it is wanted, whatever it read before that
              | UserEvalException DisplayBudgetExhausted <- e               -> pure NotNow
              -- a read of the norm log that was refused was refused by the log as it stood
              -- when the record was made. Worked out again after the run there is no log, and
              -- what it would say is not why it failed
              | mine.crNormRead                                             -> pure (GivenUp e)
              | otherwise                                                   -> pure NotNow

-- | Why a part of a recorded value that records in its turn was not worked out.
recordsLate :: Text -> Text
recordsLate what = "A part of what " <> what <> " makes a record of its own, and was not worked out in the first "
  <> Text.textShow recordingSteps <> " steps, which L4 takes when a record is made. Its record would come too late. Make that record first."

-- | A read that is made as of an earlier record is not checked against the other sides of
-- the compound that the record was made in, and the run says so, once for each record.
noteUnchecked :: Text -> Eval ()
noteUnchecked what = tellNote $ "Not checked: a RECALL in what " <> what <> ". When the record was made, L4 worked out the first "
  <> Text.textShow recordingSteps <> " steps of its value, and did not reach this RECALL. It answers from the records there were then,"
  <> " but L4 did not check whether another side of the RAND or the ROR made one of them at the same time."

-- | How many steps the parts of one record may take when it is made.
recordingSteps :: Int
recordingSteps = 10_000

-- | What came of a part of a recorded value when the record was made.
data RecordedPart
  = Worked WHNF
  | NotNow
  | GivenUp EvalException

-- | A record as a message names it.
recordName :: Bool -> Maybe Text -> WHNF -> Maybe SrcRange -> Text
recordName isOfficial mRecipient cell site = "the " <> verb <> " of `" <> named <> "` at " <> prettySrcRangeM site <> " holds"
  where
    verb | isOfficial        = "COMMIT"
         | isJust mRecipient = "ADVISE"
         | otherwise         = "RECORD"
    named = case cell of
      ValString t -> t
      v           -> prettyLayout v

-- | The moment it is, for a record.
thisMoment :: Text -> Eval Moment
thisMoment what = readEvalRef (.moment) >>= \ case
  Just m  -> (\ party context -> m {party, context}) <$> getCurrentParty <*> getTemporalContext
  Nothing -> do
    store <- readEvalRef (.envLedger)
    side  <- inCompound <$> readEvalRef (.siblings)
    party <- getCurrentParty
    context <- getTemporalContext
    pure MkMoment {ledger = store, version = storeVersion store, party, context, record = what, inSide = side}

-- | A part of a recorded value that is worked out when it is needed, as of the moment
-- of the record ('evalRef').
workedLater :: Moment -> Reference -> Eval Reference
workedLater m r = laterPart r (AsOf r m)

-- | A part of a recorded value that fails for whoever reads it, as it failed when it was
-- recorded.
failsAs :: Reference -> EvalException -> Eval Reference
failsAs r e = laterPart r (Fails e)

laterPart :: Reference -> LaterPart -> Eval Reference
laterPart r how = do
  address <- newAddress
  thunk <- readThunk r
  -- 'evalRef' goes by the address; this is what a reader that evaluates nothing sees
  pointer <- liftIO $ newIORef case thunk of
    Unevaluated _ e env -> Unevaluated Set.empty e env
    WHNFWhen _ _ e env  -> Unevaluated Set.empty e env
    WHNF _              -> Unevaluated Set.empty laterPlaceholder Map.empty
  later <- asks (.laterParts)
  liftIO (modifyIORef' later (Map.insert address how))
  pure (MkReference address pointer)

-- | Go back to a moment, for a value that is worked out as of it. The evaluation is in
-- no side of a compound meanwhile: what it reads was there to be read when the record was
-- made, and is not read now.
goBackTo :: Moment -> Machine ()
goBackTo m = do
  st <- readEvalRef (.siblings)
  now <- readEvalRef (.moment)
  party <- getCurrentParty
  context <- getTemporalContext
  again <- readEvalRef (.afresh)
  pushFrame (EndAsOf MkReturn {rtMoment = now, rtParty = party, rtContext = context, rtPath = st.ssPath, rtClock = st.ssClock, rtHosts = st.ssHosts, rtAfresh = again})
  writeEvalRef (.afresh) Map.empty
  writeEvalRef (.moment) (Just m)
  putCurrentParty m.party
  putTemporalContext m.context
  restoreSibling [] st.ssClock []

comeBack :: Return -> Eval ()
comeBack r = do
  writeEvalRef (.moment) r.rtMoment
  writeEvalRef (.afresh) r.rtAfresh
  putCurrentParty r.rtParty
  putTemporalContext r.rtContext
  restoreSibling r.rtPath r.rtClock r.rtHosts

-- | A value that was worked out as of a moment, for use now: what is not worked out in
-- it yet is of that moment too.
broughtBack :: Moment -> WHNF -> Eval WHNF
broughtBack m = traverse \ r -> readThunk r >>= \ case
  WHNF v | null v -> do
    marked <- (\ rds wrs -> isJust rds || isJust wrs) <$> lookupRead r <*> lookupWritten r
    if marked then allocateValue v else pure r
  _ -> workedLater m r

-- | Is this thunk currently being forced by THIS thread?
--
-- Such a reference is a back-edge into a force we are still inside: a
-- self-referential value whose recursion runs THROUGH the pin, e.g.
-- @xs MEANS EVAL UNDER … (1 FOLLOWED BY xs)@. Forcing it would raise the
-- blackhole \"Infinite loop detected\" error, where before the deep pin the
-- child was simply carried out unforced and the printer expanded it to its
-- own depth budget. Leaving it alone keeps that behaviour: the deep pin must
-- not turn a program that printed into a program that errors.
--
-- This is the only child the walk skips. A ref blackholed by a DIFFERENT
-- thread is another evaluation's business and 'continueRef' already handles
-- it.
blackholedHere :: Reference -> Machine Bool
blackholedHere r = do
  tid <- liftIO myThreadId
  thunk <- readThunk r
  pure $ case thunk of
    Unevaluated tids _ _ -> tid `Set.member` tids
    WHNF {}              -> False
    WHNFWhen {}          -> False

pattern ValFulfilled :: Value a
pattern ValFulfilled <- (fulfilView -> True)
  where
    ValFulfilled = ValConstructor TypeCheck.fulfilRef []

pattern ValEvent :: a -> a -> a -> Value a
pattern ValEvent p a t <- (eventCView -> Just (p, a, t))
  where
    ValEvent p a t = ValConstructor TypeCheck.eventCRef [p, a, t]

eventCView :: Value a -> Maybe (a, a, a)
eventCView (ValConstructor n [p, a, t]) | n `sameResolved` TypeCheck.eventCRef = pure (p, a, t)
eventCView _ = Nothing

fulfilView :: Value a -> Bool
fulfilView v
  | ValConstructor r [] <- v = r `sameResolved` TypeCheck.fulfilRef
  | otherwise = False

pattern ValBool :: Bool -> Value a
pattern ValBool b <- (boolView -> Just b)
  where
    ValBool b = valBool b

valBool :: Bool -> Value a
valBool False = falseVal
valBool True  = trueVal

-- | Checks if a value is a Boolean constructor.
boolView :: Value a -> Maybe Bool
boolView val =
  case val of
    ValConstructor n []
      | sameResolved n TypeCheck.trueRef  -> Just True
      | sameResolved n TypeCheck.falseRef -> Just False
    _ -> Nothing

sameResolved :: Resolved -> Resolved -> Bool
sameResolved r1 r2 =
  getUnique r1 == getUnique r2

def :: Name -> Machine Resolved
def n = do
  u <- newUnique
  pure (Def u n)

ref :: Name -> Resolved -> Machine Resolved
ref n a =
  let
    (u, o) = getUniqueName a
  in
    pure (Ref n u o)


lookupTerm :: Environment -> Resolved -> Maybe Reference
lookupTerm env r =
  Map.lookup (getUnique r) env

expectTerm :: Environment -> Resolved -> Machine Reference
expectTerm env r =
  case lookupTerm env r of
    Nothing -> internalException (RuntimeScopeError r)
    Just rf -> pure rf

updateThunk :: Reference -> Thunk -> Machine ()
updateThunk rf !thunk = pokeThunk rf \_ _ -> (thunk, ())

updateThunkToWHNF :: Reference -> WHNF -> Machine ()
updateThunkToWHNF rf v =
  updateThunk rf (WHNF v)

-- | Write back a context-DEPENDENT force result (T6), tagged with the reads
-- made during the force. The expr\/env are recovered from the blackholed
-- thunk itself so it can be re-forced when the fingerprint no longer matches
-- the current temporal context. If another thread\/session already completed
-- the thunk, keep theirs: a plain 'WHNF' implies a read-free
-- (context-independent) force, and a 'WHNFWhen' revalidates at serve time.
updateThunkToWHNFWhen :: Reference -> CtxReads -> WHNF -> Machine ()
updateThunkToWHNFWhen rf fp v =
  pokeThunk rf \_tid -> \ case
    Unevaluated _tids e env -> (WHNFWhen fp v e env, ())
    other                   -> (other, ())

-- NOTE: Once we start evaluating a thunk, we store the (Haskell) thread
-- that does so. If we encounter a thunk with such an entry created by
-- ourselves, we treat it as a blackhole: we tried to evaluate the thunk
-- again recursively, which means we're in a loop. If the evaluation was
-- triggered by a different thread though (in our case, this basically
-- means from a different module, then it's not necessarily a loop. We could
-- just wait (which is what GHC does), but we just try to evaluate it as
-- well, which should be benign.
evalRef :: Reference -> Machine Config
evalRef rf = do
  -- A default that took effect is reported where it is forced, whichever
  -- fill site put it here ('notePresumedForce', 'Presumed').
  notePresumedForce rf
  -- Fast path: plain-WHNF thunk updates are monotonic (Unevaluated ->
  -- Unevaluated with more blackhole marks, or Unevaluated -> WHNF, never
  -- back), so a thunk observed in WHNF is final and can be returned from a
  -- plain read, without the atomic read-modify-write and the 'myThreadId'
  -- call. Context-dependent caches ('WHNFWhen', T6) are validated against
  -- the current temporal context before being served; genuinely unevaluated
  -- (or stale) thunks take the atomic path below.
  thunk0 <- readThunk rf
  case thunk0 of
    WHNF val -> noteReach rf >> whnfConfig val
    WHNFWhen fp val _ _ -> do
      -- Lock-free serve: the fingerprint and the context are both
      -- effectively thread-local reads; a mismatch merely routes through
      -- the atomic path. Serving records the fingerprint into the current
      -- span, so a consuming thunk INHERITS the dependency.
      tc <- getTemporalContext
      when (fp.crLedgerParty /= NotRead) keyActing
      now <- ledgerNow
      if validFor tc now fp
        then replayReads fp.crLedgerReads >> noteCtxRead fp >> noteReach rf >> whnfConfig val
        else forceIt
    Unevaluated _ e env -> do
      later <- readEvalRef (.laterParts)
      case if Map.null later then Nothing else Map.lookup rf.address later of
        Nothing            -> do
          -- a name that is being worked out now may be needed as of an earlier record,
          -- such as a total that adds to the one recorded before
          back <- isJust <$> readEvalRef (.moment)
          busy <- if back then blackholedHere rf else pure False
          if busy then workedAfresh e env else forceIt
        Just (Fails err)   -> raiseException err
        Just (AsOf part m) -> do
          saved <- swapCtxReads noReads
          pushFrame (UpdateThunk rf saved Nothing)
          traceEval (Enter e)
          goBackTo m
          continueRef part
  where
    -- the second time round, the copy is what is being worked out, and a loop is a loop
    workedAfresh e env = readEvalRef (.afresh) >>= \ again -> case Map.lookup rf.address again of
      _ | any ((== rf.address) . (.address)) again -> forceIt
      Just copy -> continueRef copy
      Nothing   -> do
        copy <- newAddress >>= \ address -> MkReference address <$> liftIO (newIORef (Unevaluated Set.empty e env))
        writeEvalRef (.afresh) (Map.insert rf.address copy again)
        continueRef copy

    -- The UpdateThunk frame goes on BEFORE the thunk is marked, so that an
    -- exception between the two finds a frame and no mark, and 'unwindFrame'
    -- ('restoreThunkOnUnwind' ignores a thunk without our mark); the other
    -- order left a mark with no frame to undo it (smucclaw/l4-ide#1020). A
    -- thunk that turns out not to need forcing (another thread finished it
    -- since the read above), or a blackhole, takes the frame off again.
    forceIt :: Machine Config
    forceIt = do
      -- Read the context BEFORE the atomic poke (the poke fn must stay pure).
      tc <- getTemporalContext
      now <- ledgerNow
      -- Open a fresh read span for this force; the enclosing span's
      -- accumulator travels on the UpdateThunk frame and is merged back
      -- (together with this force's reads) in 'backward'.
      saved <- swapCtxReads noReads
      pushFrame (UpdateThunk rf saved Nothing)
      let notForced = traceEval Pop >> dropTopFrame >> void (swapCtxReads saved)
      join $ pokeThunk rf \tid -> \ case
        thunk@(WHNF val) ->
          -- Another thread finished it between our read and the atomic poke.
          (thunk, notForced >> noteReach rf >> whnfConfig val)
        thunk@(WHNFWhen fp val e env)
          | validFor tc now fp -> (thunk, notForced >> replayReads fp.crLedgerReads >> noteCtxRead fp >> noteReach rf >> whnfConfig val)
          | otherwise ->
              -- Stale for the current temporal context: re-force under it.
              -- The cache this poke displaced travels on the UpdateThunk
              -- frame so an aborted force can put it back
              -- ('restoreThunkOnUnwind'); it is the one the poke saw, not one
              -- read earlier, which another thread may have replaced.
              (Unevaluated (Set.singleton tid) e env, setTopDisplaced (fp, val) >> continueExpr env e)
        thunk@(Unevaluated tids e env)
          | tid `Set.member` tids ->  (thunk, notForced >> userException (BlackholeForced e))
          | otherwise -> (Unevaluated (Set.insert tid tids) e env, continueExpr env e)
    whnfConfig :: WHNF -> Machine Config
    whnfConfig val =
      case val of
        ValNullaryBuiltinFun fn -> do
          -- Nullary builtins (TIMEZONE, TODAY, NOW, CURRENTTIME) are stored
          -- as function values and (re-)evaluated on every serve because
          -- their results depend on the mutable TemporalContext. Evaluation
          -- routes through the instrumented readTc* readers, recording the
          -- observation into the CURRENT force span — which is exactly how
          -- an ordinary thunk whose body mentions TODAY ends up carrying a
          -- 'CtxReads' fingerprint (see 'UpdateThunk' / 'WHNFWhen').
          evaluated <- evalNullaryBuiltin fn
          continueBackward evaluated
        _ ->
          continueBackward val

-- | Recursive pre-allocation, used for mutually recursive let-bindings / declarations.
preAllocate :: [Resolved] -> Machine Environment
preAllocate ns = do
  pairs <- traverse preAllocateRef ns
  pure (Map.fromList pairs)

-- | Allocate the cell of one argument of an application.
--
-- A default the checker added ('DefaultFill') always gets a cell of its own,
-- even when it is a bare constructor (@TRUE@, @NOTHING@, an enum value).
-- 'allocate_' would hand such an argument the one cell every use of that
-- constructor shares, and 'registerPresumable' would then mark that shared
-- cell: every later force of @FALSE@ anywhere in the run would report the
-- default, whether or not the rule read it, and two defaults that are the same
-- constructor would take the one registry slot between them. A numeric or
-- string default was never affected, because a literal always gets a cell.
allocateArgument :: Environment -> Expr Resolved -> Machine Reference
allocateArgument env e
  | isJust (exprDefaultFill e) = fst <$> allocateRecursive e (const env)
  | otherwise                  = allocate_ e env

allocate_ :: Expr Resolved -> Environment -> Machine Reference
allocate_ (Var ann n) env = do
  -- An argument that is a bare JSONDECODE, as in @map JSONDECODE xs@, gets
  -- its own cell, which knows the type to decode at; sharing the builtin's
  -- cell would lose it ('jsonDecodeTargetOfReference', smucclaw/l4-ide#1078).
  target <- jsonDecodeTargetOfReference ann n
  case target of
    Just ty -> allocateValue (ValUnaryBuiltinFun (UnaryJsonDecodeAt ty))
    Nothing ->
      -- special case where we do not actually need to allocate: the name's
      -- own cell is the reference
      do
        r <- expectTerm env n
        -- With one exception: a discharged import ('dischargedImportClosure').
        -- Sharing its cell hands the consumer the CLOSURE where it asked for a
        -- value, and 'forwardExpr', the only other place that applies one, is
        -- not where every consumer looks. A built-in forces its operands with
        -- 'continueRef' (@doubled PLUS 1@ was an internal error and
        -- @doubled EQUALS 30@ compared a function); a list element or a record
        -- field simply held the function; a rule's argument and a projection's
        -- scrutinee passed it on to those (smucclaw/l4-ide#1115). So such a
        -- reference gets a thunk of its own, @App n []@, which 'forwardExpr'
        -- applies when it is forced, as it does for a bare @#EVAL doubled@.
        --
        -- The guard is the one 'autoApplyDischargedImport' and 'matchGivens''
        -- use. A rule with inputs of its own, and a record constructor, each
        -- passed on as a value, still fail it and stay functions
        -- (pinned by a fixture that has since been deleted with TYPICALLY).
        discharged <- dischargedImportClosure r
        if discharged
          then fst <$> allocateRecursive (App ann n []) (const env)
          else pure r
allocate_ expr env =
  fst <$> allocateRecursive expr (const env)

-----------------------------------------------------------------------------
-- Prescanning and evaluation of modules
-----------------------------------------------------------------------------

evalModule :: Environment -> Module Resolved -> Machine (Environment, [EvalDirective])
evalModule env (MkModule _ann _uri section) = do
  names <- scanSection section
  env' <- preAllocate names
  let combinedEnv = Map.union env' env
  directives <- evalSection combinedEnv section
  pure (env', directives)

-- | Doesn't do any actual evaluation, just performs allocations
-- and returns the environment containing all the new bindings.
evalRecLocalDecls :: Environment -> [LocalDecl Resolved] -> Machine Environment
evalRecLocalDecls env decls = do
  names <- concat <$> traverse scanLocalDecl decls
  env' <- preAllocate names
  let combinedEnv = Map.union env' env
  traverse_ (evalLocalDecl combinedEnv) decls
  pure env'

-- | Just collect all defined names; could plausibly be done generically.
scanSection :: Section Resolved -> Machine [Resolved]
scanSection (MkSection _ann _mn _maka _ topdecls) =
  concat <$> traverse scanTopDecl topdecls

-- | Just collect all defined names; could plausibly be done generically.
scanTopDecl :: TopDecl Resolved -> Machine [Resolved]
scanTopDecl (Declare _ann declare) =
  scanDeclare declare
scanTopDecl (Decide _ann decide) =
  scanDecide decide
scanTopDecl (Assume _ann assume) =
  scanAssume assume
scanTopDecl (Section _ann section) =
  scanSection section
scanTopDecl (Directive _ann _directive) =
  pure []
scanTopDecl (Import _ann _import_) =
  pure []
scanTopDecl (Timezone _ann _expr) =
  pure []

-- | Just collect all defined names; could plausibly be done generically.
scanLocalDecl :: LocalDecl Resolved -> Machine [Resolved]
scanLocalDecl (LocalDecide _ann decide) =
  scanDecide decide
scanLocalDecl (LocalAssume _ann assume) =
  scanAssume assume

scanDecide :: Decide Resolved -> Machine [Resolved]
scanDecide (MkDecide _ann _tysig (MkAppForm _ n _ _) _expr) = pure [n]

scanAssume :: Assume Resolved -> Machine [Resolved]
scanAssume (MkAssume _ann _tysig (MkAppForm _ n _ _) _t _mTypically) = pure [n]

-- | The only run-time names a type declaration brings into scope are constructors and selectors.
scanDeclare :: Declare Resolved -> Machine [Resolved]
scanDeclare (MkDeclare _ann _tysig _appFormAka t) = scanTypeDecl t

scanTypeDecl :: TypeDecl Resolved -> Machine [Resolved]
scanTypeDecl (EnumDecl _ann conDecls) =
  concat <$> traverse scanConDecl conDecls
scanTypeDecl (RecordDecl _ann mcon tns) =
  concat <$> traverse (\ c -> scanConDecl (MkConDecl emptyAnno c tns)) (toList mcon)
scanTypeDecl (SynonymDecl _ann _t) =
  pure []
scanTypeDecl (OpaqueDecl _ann) =
  pure []

scanConDecl :: ConDecl Resolved -> Machine [Resolved]
scanConDecl (MkConDecl _ann n [])  = pure [n]
scanConDecl (MkConDecl _ann n tns) = pure (n : ((\ (MkTypedName _ n' _ _ _) -> n') <$> tns))

evalSection :: Environment -> Section Resolved -> Machine [EvalDirective]
evalSection env (MkSection _ann _mn _maka _ topdecls) =
  concat <$> traverse (evalTopDecl env) topdecls

evalTopDecl :: Environment -> TopDecl Resolved -> Machine [EvalDirective]
evalTopDecl env (Declare _ann declare) =
  [] <$ evalDeclare env declare
evalTopDecl env (Decide _ann decide) =
  [] <$ evalDecide env decide
evalTopDecl env (Assume _ann assume) =
  [] <$ evalAssume env assume
evalTopDecl env (Directive _ann directive) =
  evalDirective env directive
evalTopDecl env (Section _ann section) =
  evalSection env section
evalTopDecl _env (Import _ann _import_) =
  pure []
evalTopDecl env (Timezone _ann expr) = do
  -- Extract timezone string from the expression and set it in TemporalContext.
  -- We store the timezone name without eagerly validating it here, because a
  -- userException at module level aborts ALL evaluation (including unrelated
  -- #EVAL directives).  Validation happens lazily when TODAY / CURRENTTIME is
  -- actually used, where the error is caught per-directive and surfaced as a
  -- proper diagnostic.
  mTzName <- extractTimezoneString env expr
  case mTzName of
    Just tzName -> do
      -- Persistent context WRITE, not an observation (see T6). No ambient
      -- mirror is needed: fingerprinted caches revalidate against whatever
      -- the context is at serve time, so thunks forced before a mid-module
      -- TIMEZONE IS are correctly invalidated after it.
      tc <- getTemporalContext
      putTemporalContext tc { tcDocumentTimezone = Just tzName }
    Nothing ->
      userException $ UserError
        "TIMEZONE IS must be a string literal or a simple identifier that resolves to a string."
  pure []

evalDirective :: Environment -> Directive Resolved -> Machine [EvalDirective]
evalDirective env (LazyEval ann expr) = do
  tracePolicy <- getTracePolicy
  let shouldTrace = case tracePolicy.evalDirectiveTrace of
        TracePolicy.NoTrace -> False
        TracePolicy.CollectTrace _ -> True
  pure [MkEvalDirective (rangeOf ann) shouldTrace NotAnAssert expr env NumberClock]
evalDirective env (LazyEvalTrace ann expr) = do
  tracePolicy <- getTracePolicy
  let shouldTrace = case tracePolicy.evaltraceDirectiveTrace of
        TracePolicy.NoTrace -> False
        TracePolicy.CollectTrace _ -> True
  pure [MkEvalDirective (rangeOf ann) shouldTrace NotAnAssert expr env NumberClock]
evalDirective _env (Check _ann _expr) =
  pure []
evalDirective env (Contract ann expr t evs) = do
  ds <- evalDirective env . LazyEval ann =<< contractToEvalDirective expr t evs
  -- a trace whose start the checker found to be a DATE is dated (Time Units
  -- U4): its instants print as dates ('L4.Instant.isDatedStart')
  let clk = if isDatedStart t then DatedClock else NumberClock
  pure [ MkEvalDirective r traced kind e env' clk | MkEvalDirective r traced kind e env' _ <- ds ]
evalDirective env (Assert ann expr) = do
  tracePolicy <- getTracePolicy
  let shouldTrace = case tracePolicy.evalDirectiveTrace of
        TracePolicy.NoTrace -> False
        TracePolicy.CollectTrace _ -> True
  pure [MkEvalDirective (rangeOf ann) shouldTrace AssertHolds expr env NumberClock]
evalDirective env (AssertRefused ann expr mmsg) = do
  tracePolicy <- getTracePolicy
  let shouldTrace = case tracePolicy.evalDirectiveTrace of
        TracePolicy.NoTrace -> False
        TracePolicy.CollectTrace _ -> True
  -- The BECAUSE message is a literal, so the comparison the directive asks for
  -- is decided statically here rather than evaluated.
  --
  -- 'Nothing' here means "the directive imposes no constraint on the reason",
  -- so it MUST be unreachable for a reason the author wrote: a reason we
  -- cannot read, or one that never reaches the directive, would otherwise
  -- become an assertion that holds for every refusal reason. Three upstream
  -- checks make it so -- 'Parser.directive' accepts only a 'lit' after
  -- BECAUSE, 'Parser.assertRefusedSubject' rejects a BECAUSE that a BREACH in
  -- the expression would take as its own, and 'TypeCheck.inferDirective'
  -- requires the literal to be a STRING -- which leaves the wildcard reachable
  -- only for a module that never type-checked. If you widen any of those,
  -- decide what an unreadable reason means before you land it.
  let wanted = case mmsg of
        Just (Lit _ (StringLit _ t)) -> Just t
        _                            -> Nothing
  pure [MkEvalDirective (rangeOf ann) shouldTrace (AssertRefuses wanted) expr env NumberClock]

contractToEvalDirective :: Expr Resolved -> Expr Resolved -> [Expr Resolved] -> Machine (Expr Resolved)
contractToEvalDirective contract t evs = do
  pure $ App emptyAnno TypeCheck.evalContractRef [contract, lower t, evListExpr]
  where
  -- A DATED trace (its start is a DATE, Time Units U4) runs on day serials:
  -- its start, each stamp written in its events and each WAITUNTIL's
  -- argument become their DATE_SERIAL here, so everything after this point is
  -- the machine as it was, THE JOIN, THE DEADLINE and THE ARMING are day
  -- numbers (U4 condition 7), and a trace started at a NUMBER takes no new
  -- path. A literal number stamp is left alone: the checker refuses one in a
  -- dated trace's source, so only a stamp a tool synthesised has one (the
  -- what-if's hypothetical acts and ticks, already serials). These Apps exist
  -- only at run time, like the EVALTRACE App itself.
  dated = isDatedStart t
  lower e
    | not dated = e
    | Lit _ (NumericLit _ _) <- e = e
    | otherwise = App emptyAnno TypeCheck.dateSerialRef [e]
  -- Every event and every WAITUNTIL written anywhere inside an element, not
  -- only at its top: the checker stamps them all with a DATE, because
  -- 'datedTraceList' holds while the whole element is checked, so an IF's
  -- branches and a WHERE-bound WAITUNTIL are lowered too (review of U4,
  -- 2026-12-03: those type-checked and then met a DATE where the machine
  -- wants a NUMBER, an internal error). A number trace is not walked.
  lowerEvent
    | not dated = id
    | otherwise = Optics.transformOf (Optics.gplate @(Expr Resolved)) \ case
        Event ann (MkEvent a p act stamp atFirst) -> Event ann (MkEvent a p act (lower stamp) atFirst)
        App ann f [x] | getUnique f == TypeCheck.waitUntilUnique -> App ann f [lower x]
        o -> o
  -- A trace is a SET of timestamped facts that must be processed in time order.
  -- The events written with AT are STABLY sorted by AT (nondecreasing), keeping the
  -- order they are written in for equal times, by 'eventsInRunOrder', the one place
  -- the order is decided: this is the single point where a @#TRACE@'s event stream
  -- is built and handed to residuation, so it uniformly governs all RAND/ROR
  -- strands. A stable sort of an already-monotonic trace is the identity, and we do
  -- NOT touch the deadline/blame logic: sorting makes its "earlier events already
  -- seen" assumption hold. Only a @#TRACE@'s events are put in order, here and,
  -- for a time that is not written out, in 'L4.EvaluateLazy.inTimeOrder'. The list an
  -- @EVALTRACE@ is given is not a @#TRACE@'s: the machine takes its events as
  -- they are given, whatever their times.
  --
  -- Only an event written @PARTY p DOES a AT t@ or @EVENT p a t@ is put in order
  -- ('eventTimeExpr' says which), among the others of those whose time is a number
  -- written out. Entries that carry no such time (e.g. @WAITUNTIL 100@, which is a
  -- runtime @Number -> Event@ application, or an event given as any other
  -- expression) have no extractable key and stay PINNED in their authored positions
  -- -- 'eventsInRunOrder' never moves an unkeyed element. This is why we use a
  -- comparison that only orders when both keys are present, rather than a plain
  -- @sortOn@ (which would float unkeyed entries to one end and scramble positional
  -- markers like WAITUNTIL).
  --
  -- A time written as a name (or as any expression that is not a literal) cannot be
  -- read here, before anything has run. A trace with one of those on a clock that
  -- counts numbers is therefore handed on as it is written, and the run that
  -- evaluates the directive puts its events in order by what each time comes to
  -- ('L4.EvaluateLazy.inTimeOrder'), the literal ones as well, so that a name is
  -- put where the number it is would be, and events at one time keep the order
  -- they are written in whichever way their times are written. A dated trace is
  -- not sorted by value: its events run in the order they are written, and one
  -- that is out of date order is refused ('Contract4').
  evListExpr = List emptyAnno $ map (eventExpr . lowerEvent) ordered
  ordered
    | not dated, any namedEvent evs = evs
    | otherwise = eventsInRunOrder [ (eventAtKey e, e) | e <- evs ]

-- | The expression that gives an authored event the time the run places it by:
-- the @AT@ of a @PARTY p DOES a AT t@, and the third argument of an @EVENT p a t@
-- (what the first desugars to). 'Nothing' for anything else, which the run does not
-- place: a @WAITUNTIL@, and an event given as any other expression (a rule that
-- names one, an @IF@). This is the one place that says which events are placed
-- (legalese/l4-ide#1348, decided by Claude 2026-12-24, pending Meng's review: an
-- event written @EVENT p a t@ is placed by @t@ as @PARTY p DOES a AT t@ is, because a
-- time sorts the same however it is written, legalese/l4-ide#1325); the run
-- ('contractToEvalDirective', 'L4.EvaluateLazy.inTimeOrder') and what @l4 lts@ and
-- @l4 explore@ put a trace's events in order by ('L4.Lts.WhatIf.placementsOf') all ask
-- it.
eventTimeExpr :: Expr Resolved -> Maybe (Expr Resolved)
eventTimeExpr = \ case
  Event _ (MkEvent _ _ _ at _) -> Just at
  App _ f [_, _, at] | getUnique f == TypeCheck.eventCUnique -> Just at
  _ -> Nothing

-- | The number a time is, when it is written as one.
literalTime :: Expr Resolved -> Maybe Rational
literalTime = \ case
  Lit _ (NumericLit _ r) -> Just r
  _ -> Nothing

-- | Sort key for an authored event: its time, when it is a number written out
-- ('eventTimeExpr', 'literalTime'). An event whose time is a name or an expression
-- is keyed later, by what it comes to ('L4.EvaluateLazy.inTimeOrder').
eventAtKey :: Expr Resolved -> Maybe Rational
eventAtKey e = eventTimeExpr e >>= literalTime

-- | An event that is placed by a time that is not a number written out: a name, a
-- sum, any other expression.
namedEvent :: Expr Resolved -> Bool
namedEvent e = case eventTimeExpr e of
  Just at -> isNothing (literalTime at)
  Nothing -> False

-- | The event with the time it is placed by replaced.
withEventTime :: Expr Resolved -> Expr Resolved -> Expr Resolved
withEventTime e at = case e of
  Event ann (MkEvent a p act _ atFirst) -> Event ann (MkEvent a p act at atFirst)
  App ann f [p, act, _] | getUnique f == TypeCheck.eventCUnique -> App ann f [p, act, at]
  other -> other

-- | The events of a trace that starts at a number, in the order the run takes
-- them, each given with the time the run places it by. An event whose time is
-- 'Nothing' is not moved: a @WAITUNTIL@, an event whose time is not a number
-- written out and cannot be worked out before the run, and anything that is not
-- an event written with @AT@ or as @EVENT p a t@ ('eventTimeExpr') stay where
-- they are written. The others are put in
-- time order among the places they stand in, and events at one time keep the
-- order they are written in. It is the one place this order is made: the run
-- ('contractToEvalDirective', 'L4.EvaluateLazy.inTimeOrder'), the history that
-- @l4 explore --from-trace@ and @l4 run@'s note judge, and the clock that
-- @l4 lts@ reads all call it, so that no one of them has a copy of it to drift
-- (legalese/l4-ide#1348). Not a dated trace's: its events run as written. Not an
-- @EVALTRACE@'s own list either: the machine takes that as it is given.
eventsInRunOrder :: [(Maybe Rational, a)] -> [a]
eventsInRunOrder placed = map snd (sortByStablePinned fst placed)

-- | A stable sort by a partial key that leaves every element whose key is 'Nothing'
-- pinned at its original index. Keyed elements ('Just') are stably sorted by their key
-- among themselves and then poured back into the non-pinned slots in that sorted order;
-- equal keys preserve authored order. Unkeyed elements (e.g. @WAITUNTIL 100@, whose
-- AT is not a parse-time literal) never move, so positional markers are preserved.
-- For an all-keyed, already-monotonic list this is the identity.
sortByStablePinned :: Ord k => (a -> Maybe k) -> [a] -> [a]
sortByStablePinned key xs =
  let keyed  = [ (k, x) | x <- xs, Just k <- [key x] ]
      sorted = map snd (sortOn fst keyed)   -- stable sort of just the keyed elements
  in  refill sorted xs
  where
    refill _      []       = []
    refill sorted (x : rest) = case key x of
      Nothing -> x : refill sorted rest                       -- pinned slot
      Just _  -> case sorted of
        (s : ss) -> s : refill ss rest
        []       -> x : refill [] rest                        -- unreachable

eventExpr :: Expr Resolved -> Expr Resolved
eventExpr (Event _ann ev) = desugarEvent ev
eventExpr o = o -- NOTE: we must assume that the event is already desugared

desugarEvent :: Event Resolved -> Expr Resolved
desugarEvent (MkEvent ann party act timestamp _atFirst) = App ann TypeCheck.eventCRef [party, act, timestamp]

evalLocalDecl :: Environment -> LocalDecl Resolved -> Machine ()
evalLocalDecl env (LocalDecide _ann decide) =
  evalDecide env decide
evalLocalDecl env (LocalAssume _ann assume) =
  evalAssume env assume

-- We are assuming that the environment already contains an entry with an address for us.
evalAssume :: Environment -> Assume Resolved -> Machine ()
evalAssume env (MkAssume _ann _tysig (MkAppForm _ n []   _maka) mty _) =
  updateTerm env n (WHNF (ValAssumed n mty))
evalAssume env (MkAssume _ann _tysig (MkAppForm _ n _args _maka) _ _) = do
  -- TODO: we should create a given here yielding an assumed, but we currently cannot do that easily,
  -- because we do not have Assumed as an expression, and we also cannot embed values into expressions.
  -- Its declared type is its result's, not a function's, so it is not
  -- carried (§4.6: no type counts as excluded from the identity rule).
  updateTerm env n (WHNF (ValAssumed n Nothing))

-- NOTE (T6): writes module-eval-time closures/ValAssumed/Unevaluated bodies,
-- not force results — deliberately unfingerprinted.
updateTerm :: Environment -> Resolved -> Thunk -> Machine ()
updateTerm env n thunk = do
  rf <- expectTerm env n
  updateThunk rf thunk

-- We are assuming that the environment already contains an entry with an address for us.
evalDecide :: Environment -> Decide Resolved -> Machine ()
evalDecide env (MkDecide _ann _tysig (MkAppForm _ n []   _maka) expr) = do
  updateTerm env n (Unevaluated Set.empty expr env)
  -- A definition that IS a default ('presumableDefs') reports itself when it
  -- is first forced. Registered per allocation, so each directive's fresh
  -- heap ('L4.EvaluateLazy.forEachDirectiveFreshHeap') registers its own.
  defs <- asks (.presumableDefs)
  unless (Map.null defs) $
    for_ (Map.lookup (getUnique n) defs) \ p -> do
      rf <- expectTerm env n
      registerPresumable rf p
evalDecide env (MkDecide _ann _tysig (MkAppForm _ n args _maka) expr) = do
  let
    v = ValClosure (MkGivenSig emptyAnno ((\ r -> MkOptionallyTypedName emptyAnno r Nothing Nothing) <$> args)) expr env
  updateTerm env n (WHNF v)

-- We are assuming that the environment already contains an entry with an address for us.
evalDeclare :: Environment -> Declare Resolved -> Machine ()
evalDeclare env (MkDeclare _ann _tysig _appFormAka t) =
  evalTypeDecl env t

evalTypeDecl :: Environment -> TypeDecl Resolved -> Machine ()
evalTypeDecl env (EnumDecl _ann conDecls) =
  traverse_ (evalConDecl env) conDecls
evalTypeDecl env (RecordDecl _ann mcon tns) =
  traverse_ (\ c -> evalConDecl env (MkConDecl emptyAnno c tns)) mcon
evalTypeDecl _env (SynonymDecl _ann _t) =
  pure ()
evalTypeDecl _env (OpaqueDecl _ann) =
  pure ()

evalConDecl :: Environment -> ConDecl Resolved -> Machine ()
evalConDecl env (MkConDecl _ann n []) =
  updateTerm env n (WHNF (ValConstructor n []))
evalConDecl env (MkConDecl _ann n tns) = do
  -- constructor
  updateTerm env n (WHNF (ValUnappliedConstructor n))
  conRef <- ref (TypeCheck.getName n) n
  -- selectors (we need to create fresh names for the lambda abstractions so that every binder is unique)
  traverse_ (\ (i, MkTypedName _ sn _t _ _) -> do
    arg    <- def (TypeCheck.getName n)
    argRef <- ref (TypeCheck.getName n) arg
    args <- traverse (def . TypeCheck.getName) tns
    body <- ref (TypeCheck.getName sn) (args !! i)
    let
      sel =
        ValClosure
          (MkGivenSig emptyAnno [MkOptionallyTypedName emptyAnno arg Nothing Nothing])      -- \ x ->
          (Consider (setPmSynthetic (PmFieldRead (rawName (TypeCheck.getName sn)) (rawName (TypeCheck.getName n))) emptyAnno) (App emptyAnno argRef []) -- case x of
            [ MkBranch emptyAnno (When emptyAnno (PatApp emptyAnno conRef (PatVar emptyAnno <$> args)))  --   Con y_1 ... y_n ->
                (App emptyAnno body [])                                             --     y_i
            ]
          )
          emptyEnvironment
    updateTerm env sn (WHNF sel)
    ) (zip [0 ..] tns)

-----------------------------------------------------------------------------
-- Premade expressions and values
-----------------------------------------------------------------------------

falseVal :: Value a
falseVal = ValConstructor TypeCheck.falseRef []

trueExpr :: Expr Resolved
trueExpr = App emptyAnno TypeCheck.trueRef []

trueVal :: Value a
trueVal = ValConstructor TypeCheck.trueRef []

fulfilExpr :: Expr Resolved
fulfilExpr = App emptyAnno TypeCheck.fulfilRef []

-- \a b c. a b c
evalContractVal :: Machine (Value a)
evalContractVal = do
  let mn = MkName emptyAnno . NormalName
      (na, nb, nc) = (mn "a", mn "b", mn "c")
      ad = Def ranContractUnique na
  -- drawn and not used: the addresses that a print shows count what was drawn
  _ <- newUnique
  bd <- def nb
  cd <- def nc
  ar <- ref na ad
  br <- ref nb bd
  cr <- ref nc cd

  pure $ ValClosure
    (MkGivenSig emptyAnno
      [ MkOptionallyTypedName emptyAnno ad Nothing Nothing
      , MkOptionallyTypedName emptyAnno bd Nothing Nothing
      , MkOptionallyTypedName emptyAnno cd Nothing Nothing
      ]
    )
    (App emptyAnno ar [App emptyAnno br [], App emptyAnno cr []])
    emptyEnvironment

waitUntilVal :: Reference -> Reference -> Reference -> Machine (Value a)
waitUntilVal eventcRef neverMatchesPartyRef neverMatchesActRef = do
  let an = MkName emptyAnno $ NormalName "a"
  ad <- def an
  ar <- ref an ad
  pure $ ValClosure
    (MkGivenSig emptyAnno [MkOptionallyTypedName emptyAnno ad Nothing Nothing])
    (App emptyAnno TypeCheck.eventCRef [neverMatchesPartyExpr, neverMatchesActExpr, Var emptyAnno ar])
    (Map.fromList
      [ (TypeCheck.eventCUnique, eventcRef)
      , (TypeCheck.neverMatchesPartyUnique, neverMatchesPartyRef)
      , (TypeCheck.neverMatchesActUnique, neverMatchesActRef)
      ]
    )

pattern ValNeverMatchesParty, ValNeverMatchesAct :: Value a
pattern ValNeverMatchesParty <- (\case ValConstructor r [] -> r `sameResolved` TypeCheck.neverMatchesPartyRef; _ -> False -> True)
  where ValNeverMatchesParty = ValConstructor TypeCheck.neverMatchesPartyRef []
pattern ValNeverMatchesAct <- (\case ValConstructor r [] -> r `sameResolved` TypeCheck.neverMatchesActRef; _ -> False -> True)
  where ValNeverMatchesAct = ValConstructor TypeCheck.neverMatchesActRef []

neverMatchesPartyExpr, neverMatchesActExpr :: Expr Resolved
neverMatchesPartyExpr = App emptyAnno TypeCheck.neverMatchesPartyRef []
neverMatchesActExpr = App emptyAnno TypeCheck.neverMatchesActRef []

-- EVENT :: party -> act -> Number -> EVENT party act
eventCVal :: Value a
eventCVal = ValUnappliedConstructor TypeCheck.eventCRef

emptyEnvironment :: Environment
emptyEnvironment = Map.empty

-- | What kind of assertion (if any) a directive is.
--
-- Replaces a bare @isAssert :: Bool@, so that adding @#ASSERT REFUSED@ made
-- every consumer decide what it means rather than inheriting the plain
-- assertion's answer.
data AssertKind
  = NotAnAssert
    -- ^ @#EVAL@ \/ @#EVALTRACE@ \/ @#TRACE@: reduce and report the value.
  | AssertHolds
    -- ^ @#ASSERT e@: @e@ must evaluate to TRUE.
  | AssertRefuses !(Maybe Text)
    -- ^ @#ASSERT REFUSED e [BECAUSE m]@: @e@ must refuse, and when @m@ is
    -- present the refusal's reason must equal it.
  deriving stock (Generic, Show)

data EvalDirective =
  MkEvalDirective
    { range    :: Maybe SrcRange -- ^ of the (L)EVAL directive
    , trace    :: !Bool -- ^ whether a trace is wanted
    , assertKind :: !AssertKind -- ^ whether, and how, it is to be treated as an assertion
    , expr     :: !(Expr Resolved) -- ^ expression to evaluate
    , env      :: !Environment -- ^ environment to evaluate the expression in
    , clock    :: !TraceClock -- ^ a dated @#TRACE@ (Time Units U4) prints its instants as dates
    }
  deriving stock (Generic, Show)

-----------------------------------------------------------------------------
-- Prettyprinting of the EvalExceptions
-----------------------------------------------------------------------------

-- The initial environment has to be built by pre-allocation.
initialEnvironment :: Machine Environment
initialEnvironment = do
  falseRef <- allocateValue falseVal
  trueRef  <- allocateValue trueVal
  nilRef   <- allocateValue ValNil
  nothingRef <- allocateValue (ValConstructor TypeCheck.nothingRef [])
  justRef <- allocateValue (ValUnappliedConstructor TypeCheck.justRef)
  leftRef <- allocateValue (ValUnappliedConstructor TypeCheck.leftRef)
  rightRef <- allocateValue (ValUnappliedConstructor TypeCheck.rightRef)
  evalContractRef <- allocateValue =<< evalContractVal
  eventCRef <- allocateValue eventCVal
  isIntegerRef <- allocateValue (ValUnaryBuiltinFun UnaryIsInteger)
  roundRef <- allocateValue (ValUnaryBuiltinFun UnaryRound)
  ceilingRef <- allocateValue (ValUnaryBuiltinFun UnaryCeiling)
  floorRef <- allocateValue (ValUnaryBuiltinFun UnaryFloor)
  sqrtRef <- allocateValue (ValUnaryBuiltinFun UnarySqrt)
  lnRef <- allocateValue (ValUnaryBuiltinFun UnaryLn)
  log10Ref <- allocateValue (ValUnaryBuiltinFun UnaryLog10)
  sinRef <- allocateValue (ValUnaryBuiltinFun UnarySin)
  cosRef <- allocateValue (ValUnaryBuiltinFun UnaryCos)
  tanRef <- allocateValue (ValUnaryBuiltinFun UnaryTan)
  asinRef <- allocateValue (ValUnaryBuiltinFun UnaryAsin)
  acosRef <- allocateValue (ValUnaryBuiltinFun UnaryAcos)
  atanRef <- allocateValue (ValUnaryBuiltinFun UnaryAtan)
  -- String unary builtins
  stringLengthRef <- allocateValue (ValUnaryBuiltinFun UnaryStringLength)
  toUpperRef <- allocateValue (ValUnaryBuiltinFun UnaryToUpper)
  toLowerRef <- allocateValue (ValUnaryBuiltinFun UnaryToLower)
  trimRef <- allocateValue (ValUnaryBuiltinFun UnaryTrim)
  toStringRef <- allocateValue (ValUnaryBuiltinFun UnaryToString)
  toNumberRef <- allocateValue (ValUnaryBuiltinFun UnaryToNumber)
  toDateRef <- allocateValue (ValUnaryBuiltinFun UnaryToDate)
  -- TIME builtins
  timeHourRef <- allocateValue (ValUnaryBuiltinFun UnaryTimeHour)
  timeMinuteRef <- allocateValue (ValUnaryBuiltinFun UnaryTimeMinute)
  timeSecondRef <- allocateValue (ValUnaryBuiltinFun UnaryTimeSecond)
  timeToSerialRef <- allocateValue (ValUnaryBuiltinFun UnaryTimeToSerial)
  timeFromSerialRef <- allocateValue (ValUnaryBuiltinFun UnaryTimeFromSerial)
  timeFromHMSRef <- allocateValue (ValTernaryBuiltinFun TernaryTimeFromHMS)
  toTimeRef <- allocateValue (ValUnaryBuiltinFun UnaryToTime)
  -- DATETIME builtins
  datetimeDateRef <- allocateValue (ValUnaryBuiltinFun UnaryDatetimeDate)
  datetimeTimeRef <- allocateValue (ValUnaryBuiltinFun UnaryDatetimeTime)
  datetimeSerialRef <- allocateValue (ValUnaryBuiltinFun UnaryDatetimeSerial)
  datetimeTzNameRef <- allocateValue (ValUnaryBuiltinFun UnaryDatetimeTzName)
  datetimeFromDTZRef <- allocateValue (ValTernaryBuiltinFun TernaryDatetimeFromDTZ)
  toDatetimeRef <- allocateValue (ValUnaryBuiltinFun UnaryToDatetime)
  datetimeFromTextRef <- allocateValue (ValUnaryBuiltinFun UnaryDatetimeFromText)
  -- TIMEZONE nullary builtin
  timezoneRef <- allocateValue (ValNullaryBuiltinFun NullaryTimezone)
  -- Ternary string builtins
  substringRef <- allocateValue (ValTernaryBuiltinFun TernarySubstring)
  replaceRef <- allocateValue (ValTernaryBuiltinFun TernaryReplace)
  -- IO/JSON builtins from main
  fetchRef <- allocateValue (ValUnaryBuiltinFun UnaryFetch)
  envRef <- allocateValue (ValUnaryBuiltinFun UnaryEnv)
  jsonEncodeRef <- allocateValue (ValUnaryBuiltinFun UnaryJsonEncode)
  jsonDecodeRef <- allocateValue (ValUnaryBuiltinFun UnaryJsonDecode)
  todayRef <- allocateValue (ValNullaryBuiltinFun NullaryTodaySerial)
  nowRef <- allocateValue (ValNullaryBuiltinFun NullaryNowSerial)
  currentTimeRef <- allocateValue (ValNullaryBuiltinFun NullaryCurrentTime)
  rulesEffectiveDateRef <- allocateValue (ValNullaryBuiltinFun NullaryRulesEffectiveDate)
  dateFromTextRef <- allocateValue (ValUnaryBuiltinFun UnaryDateValue)
  dateSerialRef <- allocateValue (ValUnaryBuiltinFun UnaryDateSerial)
  dateFromSerialRef <- allocateValue (ValUnaryBuiltinFun UnaryDateFromSerial)
  dateFromDMYRef <- allocateValue (ValTernaryBuiltinFun TernaryDateFromDMY)
  dateDayRef <- allocateValue (ValUnaryBuiltinFun UnaryDateDay)
  dateMonthRef <- allocateValue (ValUnaryBuiltinFun UnaryDateMonth)
  dateYearRef <- allocateValue (ValUnaryBuiltinFun UnaryDateYear)
  timeValueRef <- allocateValue (ValUnaryBuiltinFun UnaryTimeValue)
  everBetweenRef <- allocateValue (ValTernaryBuiltinFun TernaryEverBetween)
  alwaysBetweenRef <- allocateValue (ValTernaryBuiltinFun TernaryAlwaysBetween)
  -- Temporal context switching entry (handled specially by the evaluator)
  evalAsOfSystemTimeRef <- allocateValue (ValAssumed TypeCheck.evalAsOfSystemTimeRef Nothing)
  evalUnderValidTimeRef <- allocateValue (ValAssumed TypeCheck.evalUnderValidTimeRef Nothing)
  evalUnderRulesEffectiveAtRef <- allocateValue (ValAssumed TypeCheck.evalUnderRulesEffectiveAtRef Nothing)
  evalUnderRulesEncodedAtRef <- allocateValue (ValAssumed TypeCheck.evalUnderRulesEncodedAtRef Nothing)
  fulfilRef <- allocateValue ValFulfilled
  neverMatchesPartyRef <- allocateValue ValNeverMatchesParty
  neverMatchesActRef <- allocateValue ValNeverMatchesAct
  waitUntilRef <- allocateValue =<< waitUntilVal eventCRef neverMatchesPartyRef neverMatchesActRef
  andRef <- allocateValue (ValConnective ConnAnd)
  orRef <- allocateValue (ValConnective ConnOr)
  impliesRef <- allocateValue (ValConnective ConnImplies)
  notRef <- allocateValue (ValConnective ConnNot)
  periodCountedByRef <- allocateValue (ValUnappliedConstructor TypeCheck.periodCountedByRef)

  builtinBinOpRefs <-
    traverse
      (\(funVal, uniq) -> do
        r <- allocateValue $ ValBinaryBuiltinFun funVal
        pure (uniq, r)
      )
      builtinBinOps

  pure $
    Map.fromList $
      [ (TypeCheck.falseUnique, falseRef)
      , (TypeCheck.trueUnique,  trueRef)
      , (TypeCheck.emptyUnique, nilRef)
      , (TypeCheck.nothingUnique, nothingRef)
      , (TypeCheck.justUnique, justRef)
      , (TypeCheck.leftUnique, leftRef)
      , (TypeCheck.rightUnique, rightRef)
      , (TypeCheck.evalContractUnique, evalContractRef)
      , (TypeCheck.eventCUnique, eventCRef)
      , (TypeCheck.fulfilUnique, fulfilRef)
      , (TypeCheck.isIntegerUnique, isIntegerRef)
      , (TypeCheck.roundUnique, roundRef)
      , (TypeCheck.ceilingUnique, ceilingRef)
      , (TypeCheck.floorUnique, floorRef)
      , (TypeCheck.sqrtUnique, sqrtRef)
      , (TypeCheck.lnUnique, lnRef)
      , (TypeCheck.log10Unique, log10Ref)
      , (TypeCheck.sinUnique, sinRef)
      , (TypeCheck.cosUnique, cosRef)
      , (TypeCheck.tanUnique, tanRef)
      , (TypeCheck.asinUnique, asinRef)
      , (TypeCheck.acosUnique, acosRef)
      , (TypeCheck.atanUnique, atanRef)
      , (TypeCheck.fetchUnique, fetchRef)
      , (TypeCheck.envUnique, envRef)
      , (TypeCheck.jsonEncodeUnique, jsonEncodeRef)
      , (TypeCheck.jsonDecodeUnique, jsonDecodeRef)
      , (TypeCheck.todaySerialUnique, todayRef)
      , (TypeCheck.nowSerialUnique, nowRef)
      , (TypeCheck.currentTimeUnique, currentTimeRef)
      , (TypeCheck.rulesEffectiveDateUnique, rulesEffectiveDateRef)
      , (TypeCheck.dateFromTextUnique, dateFromTextRef)
      , (TypeCheck.dateSerialUnique, dateSerialRef)
      , (TypeCheck.dateFromSerialUnique, dateFromSerialRef)
      , (TypeCheck.dateFromDMYUnique, dateFromDMYRef)
      , (TypeCheck.dateDayUnique, dateDayRef)
      , (TypeCheck.dateMonthUnique, dateMonthRef)
      , (TypeCheck.dateYearUnique, dateYearRef)
      , (TypeCheck.timeValueFractionUnique, timeValueRef)
      , (TypeCheck.everBetweenUnique, everBetweenRef)
      , (TypeCheck.alwaysBetweenUnique, alwaysBetweenRef)
      , (TypeCheck.evalAsOfSystemTimeUnique, evalAsOfSystemTimeRef)
      , (TypeCheck.evalUnderValidTimeUnique, evalUnderValidTimeRef)
      , (TypeCheck.evalUnderRulesEffectiveAtUnique, evalUnderRulesEffectiveAtRef)
      , (TypeCheck.evalUnderRulesEncodedAtUnique, evalUnderRulesEncodedAtRef)
      , (TypeCheck.waitUntilUnique, waitUntilRef)
      , (TypeCheck.andUnique, andRef)
      , (TypeCheck.orUnique, orRef)
      , (TypeCheck.impliesUnique, impliesRef)
      , (TypeCheck.notUnique, notRef)
      -- String unary builtins
      , (TypeCheck.stringLengthUnique, stringLengthRef)
      , (TypeCheck.toUpperUnique, toUpperRef)
      , (TypeCheck.toLowerUnique, toLowerRef)
      , (TypeCheck.trimUnique, trimRef)
      , (TypeCheck.toStringUnique, toStringRef)
      , (TypeCheck.toNumberUnique, toNumberRef)
      , (TypeCheck.toDateUnique, toDateRef)
      -- TIME builtins
      , (TypeCheck.timeHourUnique, timeHourRef)
      , (TypeCheck.timeMinuteUnique, timeMinuteRef)
      , (TypeCheck.timeSecondUnique, timeSecondRef)
      , (TypeCheck.timeToSerialUnique, timeToSerialRef)
      , (TypeCheck.timeFromSerialUnique, timeFromSerialRef)
      , (TypeCheck.timeFromHMSUnique, timeFromHMSRef)
      , (TypeCheck.toTimeUnique, toTimeRef)
      -- DATETIME builtins
      , (TypeCheck.datetimeDateUnique, datetimeDateRef)
      , (TypeCheck.datetimeTimeUnique, datetimeTimeRef)
      , (TypeCheck.datetimeSerialUnique, datetimeSerialRef)
      , (TypeCheck.datetimeTzNameUnique, datetimeTzNameRef)
      , (TypeCheck.datetimeFromDTZUnique, datetimeFromDTZRef)
      , (TypeCheck.toDatetimeUnique, toDatetimeRef)
      , (TypeCheck.datetimeFromTextUnique, datetimeFromTextRef)
      -- TIMEZONE
      , (TypeCheck.timezoneUnique, timezoneRef)
      -- Ternary string functions
      , (TypeCheck.substringUnique, substringRef)
      , (TypeCheck.replaceUnique, replaceRef)
      -- PERIOD (Time Units U1)
      , (TypeCheck.periodCountedByUnique, periodCountedByRef)
      ]
      <> builtinBinOpRefs

builtinBinOps :: [(BinOp, Unique)]
builtinBinOps =
  [ (val, unique)
  | (val, uniques) <-
      [ (BinOpLt,        TypeCheck.ltUniques)
      , (BinOpLeq,       TypeCheck.leqUniques)
      , (BinOpGt,        TypeCheck.gtUniques)
      , (BinOpGeq,       TypeCheck.geqUniques)
      , (BinOpPlus,      [TypeCheck.plusUnique])
      , (BinOpMinus,     [TypeCheck.minusUnique])
      , (BinOpTimes,     [TypeCheck.timesUnique])
      , (BinOpDividedBy, [TypeCheck.divideUnique])
      , (BinOpModulo,    [TypeCheck.moduloUnique])
      , (BinOpExponent,  [TypeCheck.exponentUnique])
      , (BinOpTrunc,     [TypeCheck.truncUnique])
      , (BinOpCons,      [TypeCheck.consUnique])
      , (BinOpEquals,    [TypeCheck.equalsUnique])
      -- String binary operations
      , (BinOpContains,   [TypeCheck.containsUnique])
      , (BinOpStartsWith, [TypeCheck.startsWithUnique])
      , (BinOpEndsWith,   [TypeCheck.endsWithUnique])
      , (BinOpIndexOf,    [TypeCheck.indexOfUnique])
      , (BinOpSplit,      [TypeCheck.splitUnique])
      , (BinOpCharAt,     [TypeCheck.charAtUnique])
      , (BinOpWhenLast,   [TypeCheck.whenLastUnique])
      , (BinOpWhenNext,   [TypeCheck.whenNextUnique])
      , (BinOpValueAt,    [TypeCheck.valueAtUnique])
      -- DATETIME_IN_TZ
      , (BinOpDatetimeInTz, [TypeCheck.datetimeInTzUnique])
      ]
  , unique <- uniques
  ]

----------------------------------------------------------------------------
-- Clock & parsing utilities
----------------------------------------------------------------------------

-- NOTE (T6): all temporal-context access here goes through the instrumented
-- readTc* readers so the observation is recorded into the current force
-- span (see the READER CONTRACT on 'TemporalContext'). The error branches
-- (missing TIMEZONE) throw before any thunk write-back, so their reads are
-- moot but harmless.
evalNullaryBuiltin :: NullaryBuiltinFun -> Machine WHNF
evalNullaryBuiltin = \case
  NullaryFails message -> userException (UserError message)
  NullaryTodaySerial -> do
    sysTime <- readTcSystemTime
    mTzName <- readTcDocumentTimezone
    case mTzName of
      Just tzName -> do
        mTz <- liftIO $ tryLoadTZ (Text.unpack tzName)
        case mTz of
          Just tz -> do
            let localTime = TZ.utcToLocalTimeTZ tz sysTime
                todayDay = localDay localTime
            pure $ ValDate todayDay
          Nothing ->
            userException $ UserError $
              "Could not load timezone '" <> tzName <> "' for TODAY."
      Nothing ->
        userException $ UserError
          "TIMEZONE is not declared. TODAY requires 'TIMEZONE IS \"<IANA timezone>\"' in your document."
  NullaryNowSerial -> do
    sysTime <- readTcSystemTime
    mTzName <- readTcDocumentTimezone
    let tzName = fromMaybe "Etc/UTC" mTzName
    pure $ ValDateTime sysTime tzName
  NullaryTimezone -> do
    mTzName <- readTcDocumentTimezone
    case mTzName of
      Just tzName -> pure $ ValString tzName
      Nothing ->
        userException $ UserError
          "TIMEZONE is not declared. Add 'TIMEZONE IS \"<IANA timezone>\"' to your document."
  NullaryCurrentTime -> do
    sysTime <- readTcSystemTime
    mTzName <- readTcDocumentTimezone
    case mTzName of
      Just tzName -> do
        mTz <- liftIO $ tryLoadTZ (Text.unpack tzName)
        case mTz of
          Just tz -> do
            let localTime = TZ.utcToLocalTimeTZ tz sysTime
                tod = localTimeOfDay localTime
            pure $ ValTime tod
          Nothing ->
            userException $ UserError $
              "Could not load timezone '" <> tzName <> "' for CURRENTTIME."
      Nothing ->
        userException $ UserError
          "TIMEZONE is not declared. CURRENTTIME requires 'TIMEZONE IS \"<IANA timezone>\"' in your document."
  NullaryRulesEffectiveDate -> do
    -- Resolve which version of the law is in force, reading axes through the
    -- instrumented readers so every observation (including pre-fallback
    -- @ReadEq Nothing@) lands in the current force span's fingerprint.
    -- Fallback order (option (b), see TEMPORAL-RULE-VERSION-DESIGN.md §6 Q1):
    --   1. tcRuleValidTime  — the rule-version axis, if explicitly pinned;
    --   2. tcValidTime      — else the fact/valid-time axis (law-time tracks
    --                         fact-time, matching the interval builtins);
    --   3. localized today  — else "the rules in force now" (same computation
    --                         as TODAY, via instrumented readers).
    mRuleDay <- readTcRuleValidTime
    case mRuleDay of
      Just day -> pure $ ValDate day
      Nothing -> do
        mValidDay <- readTcValidTime
        case mValidDay of
          Just day -> pure $ ValDate day
          Nothing -> do
            sysTime <- readTcSystemTime
            mTzName <- readTcDocumentTimezone
            case mTzName of
              Just tzName -> do
                mTz <- liftIO $ tryLoadTZ (Text.unpack tzName)
                case mTz of
                  Just tz -> do
                    let localTime = TZ.utcToLocalTimeTZ tz sysTime
                    pure $ ValDate (localDay localTime)
                  Nothing ->
                    userException $ UserError $
                      "Could not load timezone '" <> tzName <> "' for RULES EFFECTIVE DATE."
              Nothing ->
                userException $ UserError
                  "TIMEZONE is not declared. RULES EFFECTIVE DATE (with no EVAL UNDER RULES EFFECTIVE AT or EVAL UNDER VALID TIME in scope) requires 'TIMEZONE IS \"<IANA timezone>\"' in your document."

utcDatestamp :: Time.UTCTime -> Rational
utcDatestamp time =
  fromIntegral (dayNumberFromDay (Time.utctDay time))
    + diffTimeFraction (Time.utctDayTime time)

diffTimeFraction :: Time.DiffTime -> Rational
diffTimeFraction dt =
  let seconds :: Pico
      seconds = realToFrac dt
  in toRational seconds / secondsPerDay

-- | An instant, forced, lowered to the trace's clock: a NUMBER as it is; a
-- DATE by its serial — the same arithmetic as @DATE_SERIAL@, not a call
-- through it (an 'App' inserted into the AST would have no tokens and would
-- break exactprint). Used for an anchor (@WITHIN d OF …@, @AFTER d OF …@,
-- R-Q7C) and for the absolute edges (@AFTER date@, @BEFORE date@, R-X5).
--
-- A DATE is refused when the obligation's clock, at arming, reads an
-- instant that no calendar date has a serial for — anything below
-- @DATE_SERIAL (YMD 1 1 1)@ ('earliestDateSerial'), which is every trace
-- that starts @AT 0@. Until 2026-09-16 such a date was silently a serial in
-- the hundreds of thousands, so on an @AT 0@ trace every act was "in time"
-- for a @WITHIN 0 OF (YMD …)@ and every act would have been for a
-- @BEFORE (YMD …)@, exit 0 (EVERY-EACH-QUANTIFIER-SPEC §5.1.2.1, T1: the
-- origin is not declared at the contract level, and the sorts are not
-- separated — neither is built; this is the machine's answer meanwhile,
-- and it is a heuristic: a floating trace that starts at 365 or above is
-- not caught, and the doc page says so in one sentence). @what@ names the
-- edge for the refusal.
--
-- The lowering itself is 'anchorInstant', the one place it is defined (and
-- what "L4.Lts.WhatIf" reads an unforced anchored deadline through); this
-- is the machine's guard around it.
lowerInstant :: Text -> Reference -> WHNF -> Machine Rational
lowerInstant what armed v = do
  case v of
    ValDate d -> do
      armedT <- readThunk armed >>= \ case
        WHNF (ValNumber t)         -> pure (Just t)
        WHNFWhen _ (ValNumber t) _ _ -> pure (Just t)
        WHNF w                     -> Nothing <$ datedClockGuard "the arming instant" w
        WHNFWhen _ w _ _           -> Nothing <$ datedClockGuard "the arming instant" w
        _                          -> pure Nothing
      -- the arming instant is a forced NUMBER on every path that reaches an
      -- edge ('App1' hands the frames the trace's clock); should it not be,
      -- the date is lowered without the check rather than refused for a
      -- reason that is not the drafter's
      case armedT of
        Just t | t < earliestDateSerial -> userException (UserError (floatingClockRefusal what d t))
        _ -> pure ()
    _ -> pure ()
  case anchorInstant v of
    Right t -> pure t
    -- an instant that is not known: say what the run waits on
    Left _ | Just ns <- unknownNames v -> stuckOn ns
    Left _  -> internalException $ RuntimeTypeError $
      what <> " is expected to be a NUMBER or a DATE but got: " <> prettyLayout v

-- | A calendar period, forced (Time Units U1): the one constructor of
-- @PERIOD@ applied to its counting function.
isPeriodValue :: Value a -> Bool
isPeriodValue = \ case
  ValConstructor n [_] -> n `sameResolved` TypeCheck.periodCountedByRef
  _ -> False

-- | A calendar period after @WITHIN@ or @AFTER@, forced (Time Units U1).
-- @base@ is the instant the edge would add a NUMBER to, and @resume@ the
-- edge itself.
--
-- On a dated trace the period's counting function is applied to the day
-- @base@ falls on ('countPeriodFrom'), and its last day comes back to
-- 'ContractPeriod', which resumes the edge. The deadline is the last day's
-- serial, the start of that day. Every stamp written in a dated trace's own
-- event list is a DATE (card U4, condition 1), so an act stamped on the last
-- day meets it, as it meets @BEFORE@ that day: the two forms give the same
-- last day (card U1). An event built elsewhere is not checked and may carry
-- a time of day; part-way through the last day it is late, for @BEFORE@ that
-- day too. @base@ itself need not be whole (@AFTER 0.5@): it is counted from
-- the day it falls on.
--
-- On a trace started at a number it is refused (card U1, condition 1), as
-- a date is there ('floatingClockRefusal'): a period counts calendar days,
-- and that trace's clock is in floating units.
periodEdge :: Text -> Reference -> WHNF -> Rational -> ContractFrame -> Machine Config
periodEdge what armed v base resume = asks (.traceClock) >>= \ case
  DatedClock -> do
    pushFrame (ContractFrame (ContractPeriod PeriodLastDay {resume, base}))
    countPeriodFrom v (Time.utctDay (serialToUTCTime base))
  NumberClock -> do
    armedT <- readThunk armed >>= \ case
      WHNF (ValNumber t)           -> pure (Just t)
      WHNFWhen _ (ValNumber t) _ _ -> pure (Just t)
      _                            -> pure Nothing
    userException (UserError (periodRefusal what armedT))

periodRefusal :: Text -> Maybe Rational -> Text
periodRefusal what armedT = Text.unwords
  [ what <> " takes a calendar period here, which counts calendar days, but this trace"
  , "does not start at a date"
    <> maybe "" (\ t -> ": this obligation's clock read " <> prettyRatio t <> " when it was entered") armedT
    <> "."
  , "Start the trace at a DATE (#TRACE … AT (YMD …)), with its events stamped with dates,"
  , "or write the edge as a number of the trace's units."
  ]

-- | Apply a calendar period's counting function to the day it is counted
-- from (Time Units U1). The result, the period's last day, goes to the
-- frame on top of the stack. The machine's edges ('periodEdge') and the
-- residual printer ("L4.EvaluateLazy", 'datedDisplayResidual') both count a
-- period through this, so a run and a printed residual cannot disagree
-- about a period's last day.
countPeriodFrom :: WHNF -> Time.Day -> Machine Config
countPeriodFrom v day = case v of
  ValConstructor _ [counting] -> do
    from <- allocateValue (ValDate day)
    pushFrame (App1 [from] Nothing)
    evalRef counting
  _ -> internalException $ RuntimeTypeError $
    "expected a PERIOD but got: " <> prettyLayout v

-- | The serial of the earliest calendar date, @DATE_SERIAL (YMD 1 1 1)@: a
-- clock reading below it is not on the date-serial scale ('lowerInstant').
earliestDateSerial :: Rational
earliestDateSerial = fromIntegral (dayNumberFromDay (Time.fromGregorian 1 1 1))

latestDateSerial :: Rational
latestDateSerial = fromIntegral (dayNumberFromDay (Time.fromGregorian 9999 12 31))

noDayRefusal :: Time.Day -> Rational -> Text
noDayRefusal d t = Text.unwords
  [ "EXPIRES names the date " <> Text.pack (Time.showGregorian d) <> ", but this contract's clock read"
  , prettyRatio t <> ", which is later than any date's number (" <> prettyRatio latestDateSerial <> " is 31 December 9999)."
  , "L4's service counts seconds, and L4 does not say yet which day a second is on for a contract, so it runs no end date there."
  , "Write the end as a length of time, EXPIRES AFTER a number of the clock's units, or run the contract from a date with l4 run."
  ]

floatingClockRefusal :: Text -> Time.Day -> Rational -> Text
floatingClockRefusal what d t = Text.unwords
  [ what <> " names the date " <> Text.pack (Time.showGregorian d) <> ", but this obligation's clock"
  , "read " <> prettyRatio t <> " when it was entered, which is not a date serial (DATE_SERIAL"
  , "(YMD 1 1 1) is " <> prettyRatio earliestDateSerial <> "): the trace counts in floating"
  , "units from an origin such as 0, and a date has no place on that scale."
  , "Start the trace at a date serial — #TRACE … AT (DATE_SERIAL (YMD …)) with"
  , "the events stamped the same way — or write the edge as a duration."
  , "(EVERY-EACH-QUANTIFIER-SPEC section 5.1.2.1.)"
  ]

-- | R-X6's report (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, RULED 2026-09-07):
-- the act came before the window opened, so it does not count — and the
-- run says so rather than swallowing it.
--
-- In a window that closes before it opens (§5.1.2.2, reported by
-- 'emptyWindowNote') the act can never be repeated in time, so the note
-- says that instead of "once the window is open" (round 2, R2-4).
--
-- The act is printed through 'printActionPattern', the deontic-action
-- printer (PATTERN-REFERENCE-RULE-SPEC §6): a bare name the checker resolved
-- as a reference is printed bare, as the source spelled it. The generic
-- 'Pattern' printer would re-emit it as @(EXACTLY name)@, the deprecated
-- spelling, for a source that never wrote it.
-- | An obligation entered after its own deadline (§2.6 card A2, and Meng's
-- ruling with SEESAW on 2026-10-09: _"surely we should warn/error loudly
-- about the impossible to satisfy obligation"_). It cannot be refused when
-- the file is checked — deadlines are values the run computes — and an error
-- would stop the whole trace, its @LEST@ (the drafter's own answer to a
-- failure) included. So it runs, fails (or lapses, or is kept) the moment
-- it is entered rather than before it existed, and the run says so here.
armedAfterDeadlineNote :: (Rational -> Text) -> DeonticModal -> Pattern Resolved -> MaybeEvaluated' (Maybe (Deadline Resolved)) -> Rational -> Rational -> Text
armedAfterDeadlineNote inst modal actPat due entered deadline = Text.unwords $
  [ what <> ", " <> modalWord <> " " <> act <> ","
  , "was entered at " <> inst entered <> ", after its own deadline of " <> inst deadline <> ","
  ] <> outcome <> cause <> [ "(EVERY-EACH-QUANTIFIER-SPEC section 6.1.2.)" ]
  where
    act = Text.strip (docText (printActionPattern actPat))
    (what, modalWord) = case modal of
      DMust    -> ("An obligation", "MUST")
      DDo      -> ("An obligation", "DO")
      DMay     -> ("A permission", "MAY")
      DMustNot -> ("A prohibition", "SHANT")
    outcome = case modal of
      DMustNot -> [ "so nothing could violate it: it is kept at " <> inst entered <> ", when it was entered." ]
      DMay     -> [ "so it could never be exercised in time: it lapses at " <> inst entered <> ", when it was entered." ]
      _        -> [ "so it could never be met in time: it fails at " <> inst entered <> ", when it was entered." ]
    cause = case due of
      Left (Just (MkDeadline _ _ (Just a)))
        | lifecyclePointOfAnchor a == Just LifecycleArming ->
        [ "Its WITHIN counts from THE ARMING, which inside a HENCE or LEST is when"
        , "the obligation it continues was entered, not when this one was." ]
      -- a date that a duty reused from another contract kept ('rearmed')
      Left (Just (MkDeadline _ (Lit _ (NumericLit _ 0)) (Just (AnchorAt ann Lit {})))) | isNothing (rangeOf ann) ->
        [ "The date it was due by had already passed." ]
      Left (Just (MkDeadline _ _ (Just anchor))) ->
        [ "Its WITHIN counts from " <> Text.strip (prettyLayout anchor) <> ", which came before it was entered." ]
      Left (Just (MkBefore _ _)) ->
        [ "Its BEFORE date had already passed." ]
      _ -> []

earlyActNote :: (Rational -> Text) -> DeonticModal -> NF -> Pattern Resolved -> Rational -> Rational -> Maybe Rational -> Text
earlyActNote inst modal partyNF actPat stamp open deadlineAt = Text.unwords $
  [ "PARTY " <> prettyLayout partyNF <> " did " <> Text.strip (docText (printActionPattern actPat))
  , "at " <> inst stamp <> ", before the window opened at " <> inst open <> ":"
  ] <> case (modal, closedBeforeOpen) of
    (DMustNot, Just d) ->
      [ "the prohibition had not started, so this is not a violation. It stays"
      , "in force until " <> inst d <> ", before the window opens, so nothing"
      , "can violate it." ]
    (DMustNot, Nothing) ->
      [ "the prohibition had not started, so this is not a violation. It stays"
      , "in force" <> untilClose <> "." ]
    (_, Just d) ->
      [ "the act does not count as performance. The obligation stays live, but"
      , "its window closes at " <> inst d <> ", before it opens, so no act can"
      , "be in time. (EVERY-EACH-QUANTIFIER-SPEC section 5.1.2, R-X6.)" ]
    (_, Nothing) ->
      [ "the act does not count as performance. The obligation stays live," <> clockClause
      , "and may be performed once the window is open."
      , "(EVERY-EACH-QUANTIFIER-SPEC section 5.1.2, R-X6.)" ]
  where
    -- the closing instant when it precedes the opening: the empty window
    closedBeforeOpen = case deadlineAt of
      Just d | d < open -> Just d
      _                 -> Nothing
    -- with a closing edge the deadline is what the early act leaves alone;
    -- without one (AFTER alone) there is no deadline to speak of
    clockClause = case deadlineAt of
      Just d  -> " with its deadline untouched (the window closes at " <> inst d <> "),"
      Nothing -> " with no closing edge,"
    untilClose = maybe "" (\ d -> " (the window closes at " <> inst d <> ")") deadlineAt

-- | An empty window met at run time (§5.1.2.2): the closing instant is
-- before the opening one. Worded per the shape of the two edges as written
-- — the checker sees only the explicitly anchored form with literal
-- offsets, so this is the one report the other shapes get, and the first
-- cut's single wording ("both edges count from one anchor … drop the
-- anchor from the WITHIN") was false for every shape but that one
-- (adversarial pass of 2026-09-16, F3\/R1-3): a @BEFORE@ date has no
-- anchor to drop, two anchors are two origins, and a demoted join-line
-- @WITHIN@ reaches here anchored @OF THE ARMING@ by the machine's own
-- hand, not the drafter's ('memberDueExpr' gives that anchor 'emptyAnno',
-- which is how it is told from a written one). The first Bool says whether
-- the opening instant was written as a DATE (@AFTER (YMD …)@), which counts
-- from nothing — the frames carry only the lowered instant, and the
-- @(YMD …)@ is an application, not a literal, so the source node cannot
-- tell (round 2, R2-3: the first wording called it an offset from the
-- WITHIN's anchor). The second says whether the @WITHIN@'s anchor instant
-- IS the obligation's own clock — the join under @HENCE@, say — in which
-- case a bare @AFTER@ shares it and the ruled advice applies.
emptyWindowNote :: (Rational -> Text) -> Opening Resolved -> Deadline Resolved -> Bool -> Bool -> Rational -> Rational -> Text
emptyWindowNote inst (MkOpening _ _ moa) closing openAbsolute anchorIsClock open close = Text.unwords $
  [ "This window closes at " <> inst close <> ", before it opens at " <> inst open <> ":" ]
  <> shape
  <> [ "so no act can be performed in time. (EVERY-EACH-QUANTIFIER-SPEC section 5.1.2.2.)" ]
  where
    shape = case (closing, moa) of
      -- a date that a duty reused from another contract kept ('rearmed')
      (MkDeadline _ (Lit _ (NumericLit _ 0)) (Just (AnchorAt ann Lit {})), _) | isEmptyAnno ann ->
        [ "its closing date stayed when the duty was reused, and the instant the AFTER opens the window is later," ]
      -- the absolute closing edge: a date, before the instant the AFTER reaches
      (MkBefore _ _, _) ->
        [ "the BEFORE date is earlier than the instant the AFTER opens the window," ]
      -- bare WITHIN beside an AFTER re-anchors, so only a negative offset gets here
      (MkDeadline _ _ Nothing, _) ->
        [ "the WITHIN counts from the opening and its offset is negative," ]
      -- the join line's WITHIN, demoted to the member and anchored by the machine
      (MkDeadline _ _ (Just ca), _) | demoted ca ->
        [ "the join line's WITHIN bounds each member from the arming, and the"
        , "member's AFTER opens later than that," ]
      -- the absolute opening edge: a date, later than the instant the anchored WITHIN reaches
      (MkDeadline _ _ (Just ca), _) | openAbsolute ->
        [ "the AFTER date is later than the instant the WITHIN, counted from"
        , words' ca <> ", closes the window," ]
      -- one anchor on both edges: the ruled case, with the ruled advice
      (MkDeadline _ _ (Just ca), Just oa) | sameNoun oa ca ->
        oneAnchor (words' ca)
      (MkDeadline _ _ (Just ca), Nothing) | anchorIsClock ->
        oneAnchor (words' ca <> " (the obligation's own clock here)")
      -- two anchors, two origins
      (MkDeadline _ _ (Just ca), Just oa) ->
        [ "the AFTER counts from " <> words' oa <> " and the WITHIN from " <> words' ca <> "," ]
      -- a bare AFTER counts from the obligation's own clock, whatever the WITHIN names
      (MkDeadline _ _ (Just ca), Nothing) ->
        [ "the WITHIN counts from " <> words' ca <> " and the AFTER from the"
        , "obligation's own clock," ]
    oneAnchor a =
      [ "both edges count from " <> a <> " and the opening offset is the larger."
      , "Drop the anchor from the WITHIN to count it from the instant the window"
      , "opens, or make the closing offset at least the opening one —" ]
    words' a = Text.strip (prettyLayout a)
    -- bare or bracketed, @OF THE JOIN@ and @OF (THE JOIN)@ are one noun
    sameNoun a b = isJust (lifecyclePointOfAnchor a) && lifecyclePointOfAnchor a == lifecyclePointOfAnchor b
    demoted = \ case
      AnchorArming a -> isEmptyAnno a
      _              -> False

-- | A value as far as it has already been evaluated, for a note's wording:
-- references whose thunks are in WHNF are followed, anything still
-- unevaluated prints as @…@ ('Omitted'). Forces nothing, so it can be
-- called mid-step; a party that has just been matched against an event
-- ('runBinOpEquals' forces the fields it compares) prints whole.
peekNF :: WHNF -> Machine NF
peekNF = go (8 :: Int)
  where
    go 0 _ = pure Omitted
    go d v = MkNF <$> traverse (peekRef (d - 1)) v
    peekRef d r = readThunk r >>= \ case
      WHNF w           -> go d w
      WHNFWhen _ w _ _ -> go d w
      Unevaluated{}    -> pure Omitted

-- | A value as it is written, for the message of a run that has stopped: the
-- parts that have been evaluated, and a number or a piece of text written in
-- place; anything else is 'Omitted' (@…@). Forces nothing. Not 'peekNF', which
-- a note's wording and the norm log read, and which stops after 8 levels.
--
-- Only data is followed (a constructor, a list, an event): a function's
-- environment can hold the function itself. At most 'writtenNodes' parts are
-- shown, so a value that holds itself still ends, and a long list stops near
-- where main's 'peekNF' stops, at about 200 elements (assumed, not ruled:
-- decided by Claude 2026-12-29, pending Meng's review).
writtenNF :: WHNF -> Machine NF
writtenNF = \ val -> evalStateT (go val) writtenNodes
  where
    go :: WHNF -> StateT Int Machine NF
    go v = MkNF <$> case v of
      ValConstructor{} -> traverse part v
      ValCons{}        -> traverse part v
      ValEvent{}       -> traverse part v
      _                -> traverse (const (pure Omitted)) v
    part :: Reference -> StateT Int Machine NF
    part rf = do
      left <- get
      if left <= 0 then pure Omitted else do
        put (left - 1)
        lift (readThunk rf) >>= \ case
          WHNF w                      -> go w
          WHNFWhen _ w _ _            -> go w
          Unevaluated _ (Lit _ lit) _ -> go =<< lift (runLit lit)
          Unevaluated{}               -> pure Omitted
    -- A list element is two parts: the element and the rest.
    writtenNodes :: Int
    writtenNodes = 400

-- The serial helpers ('dayNumberFromDay', 'l4EpochDay', 'secondsPerDay',
-- 'serialToUTCTime') are in "L4.Instant", which the printers can import.

dateFormats :: [String]
dateFormats =
  [ "%Y-%m-%d"
  , "%Y/%m/%d"
  , "%Y.%m.%d"
  , "%m/%d/%Y"
  , "%m-%d-%Y"
  , "%m/%d/%y"
  , "%m-%d-%y"
  , "%d/%m/%Y"
  , "%d-%m-%Y"
  , "%d.%m.%Y"
  , "%d-%b-%Y"
  , "%b %d, %Y"
  , "%d %b %Y"
  ]

toDateFormats :: [String]
toDateFormats =
  [ "%Y-%m-%d"
  , "%Y/%m/%d"
  , "%d-%b-%Y"
  , "%d/%m/%Y"
  , "%b %e, %Y"
  ]

parseNumberText :: Text -> Maybe Rational
parseNumberText raw
  | powerOverflows trimmed = Nothing
  | otherwise = readMaybe (Text.unpack trimmed) >>= fromScientific
 where
  trimmed = Text.strip raw

-- | Has a number's power of ten more digits than a machine integer holds?
-- 'readMaybe' and aeson read the power into an 'Int', and such a one comes out
-- as another: @5e18446744073709551617@ was 50.
powerOverflows :: Text -> Bool
powerOverflows number = Text.length (Text.dropWhile (`elem` ("+-0" :: String)) power) > 9
 where power = Text.drop 1 (Text.dropWhile (`notElem` ("eE" :: String)) number)

parseDateText :: Text -> Maybe Time.Day
parseDateText raw =
  let trimmed = Text.strip raw
      variants = [trimmed, Text.toUpper trimmed, Text.toLower trimmed]
  in listToMaybe
       [ day
       | candidate <- variants
       , fmt <- toDateFormats
       , Just day <- [TimeFormat.parseTimeM True TimeFormat.defaultTimeLocale fmt (Text.unpack candidate)]
       , let (year, _, _) = Time.toGregorian day
       , year >= 1
       , year <= 9999
       ]

resolveMaybeInnerType :: Maybe (Type' Resolved) -> Machine (Maybe (Type' Resolved))
resolveMaybeInnerType Nothing = pure Nothing
resolveMaybeInnerType (Just ty) =
  case ty of
    TyApp _ maybeRef [inner]
      | nameToText (TypeCheck.getName maybeRef) == "MAYBE" -> pure (Just inner)
    _ -> pure Nothing

-- | Build a DATE value from a Time.Day. Since DATE is now a builtin type,
-- we simply wrap the day in ValDate.
buildDateValue :: Time.Day -> Maybe (Type' Resolved) -> Machine WHNF
buildDateValue day _mInner = pure $ ValDate day

parseDateValueText :: Text -> Either Text Time.Day
parseDateValueText rawInput =
  let trimmed = Text.strip rawInput
  in if Text.null trimmed
       then Left "DATEVALUE: input is empty."
        else
          case firstSuccessful trimmed of
            Nothing -> Left "DATEVALUE: could not parse date string."
            Just day -> Right day
  where
    firstSuccessful :: Text -> Maybe Time.Day
    firstSuccessful txt = go dateFormats
      where
        str = Text.unpack txt
        go = \case
          [] -> Nothing
          fmt : rest ->
            case TimeFormat.parseTimeM True TimeFormat.defaultTimeLocale fmt str of
              Just day -> Just day
              Nothing -> go rest

data AmPm = AM | PM

parseTimeValueText :: Text -> Either Text Rational
parseTimeValueText rawInput =
  let trimmed = Text.strip rawInput
  in if Text.null trimmed
        then Left "TIMEVALUE: input is empty."
        else do
          (timePortion, mSuffix) <- extractSuffix trimmed
          let pieces = Text.splitOn ":" timePortion
          case pieces of
            [hTxt, mTxt] -> buildTime hTxt mTxt "0" mSuffix
            [hTxt, mTxt, sTxt] -> buildTime hTxt mTxt sTxt mSuffix
            _ -> Left "TIMEVALUE: expected HH:MM or HH:MM:SS."

buildTime :: Text -> Text -> Text -> Maybe AmPm -> Either Text Rational
buildTime hTxt mTxt sTxt mSuffix = do
  hourRaw <- parseNatBound "hour" 0 99 hTxt
  minute <- parseNatBound "minute" 0 59 mTxt
  secondsVal <- parseSecondsPart sTxt
  hour24 <- case mSuffix of
    Nothing -> if hourRaw >= 0 && hourRaw < 24
                  then Right hourRaw
                  else Left "TIMEVALUE: hour must be between 0 and 23."
    Just AM ->
      if hourRaw >= 1 && hourRaw <= 12
        then Right (if hourRaw == 12 then 0 else hourRaw)
        else Left "TIMEVALUE: hour must be between 1 and 12 for AM."
    Just PM ->
      if hourRaw >= 1 && hourRaw <= 12
        then Right (if hourRaw == 12 then 12 else hourRaw + 12)
        else Left "TIMEVALUE: hour must be between 1 and 12 for PM."
  let totalSeconds =
        fromIntegral hour24 * 3600
          + fromIntegral minute * 60
          + secondsVal
  if totalSeconds < 0 || totalSeconds >= fromRational secondsPerDay
    then Left "TIMEVALUE: time must be less than 24 hours."
    else Right (toRational totalSeconds / secondsPerDay)

extractSuffix :: Text -> Either Text (Text, Maybe AmPm)
extractSuffix input =
  let trimmed = Text.dropWhileEnd Char.isSpace input
      letters = Text.takeWhileEnd Char.isLetter trimmed
      rest = Text.dropWhileEnd Char.isLetter trimmed
      base = Text.stripEnd rest
  in if Text.null letters
        then Right (base, Nothing)
        else case Text.toCaseFold letters of
          "am" -> Right (base, Just AM)
          "pm" -> Right (base, Just PM)
          _ -> Left "TIMEVALUE: unknown suffix; only AM/PM are supported."

parseNatBound :: Text -> Int -> Int -> Text -> Either Text Int
parseNatBound label lo hi txt =
  case TR.decimal txt of
    Right (value, rest)
      | Text.null rest && value >= lo && value <= hi -> Right value
      | Text.null rest -> Left (label <> " out of range.")
    _ -> Left ("TIMEVALUE: " <> label <> " must be numeric.")

parseSecondsPart :: Text -> Either Text Rational
parseSecondsPart txt =
  let (wholePart, fractionalPart) = Text.breakOn "." txt
  in do
    sec <- parseNatBound "second" 0 59 wholePart
    frac <-
      if Text.null fractionalPart
        then Right 0
        else do
          let digits = Text.drop 1 fractionalPart
          when (Text.null digits) $
            Left "TIMEVALUE: fractional seconds must have digits."
          fracInt <- parseDigits digits
          let denom = 10 ^ Text.length digits :: Integer
          pure (toRational fracInt / toRational denom)
    pure (fromIntegral sec + frac)

parseDigits :: Text -> Either Text Integer
parseDigits txt =
  if Text.all Char.isDigit txt
    then Right (Text.foldl' (\acc ch -> acc * 10 + toInteger (Char.digitToInt ch)) 0 txt)
    else Left "TIMEVALUE: expected only digits in fractional part."

----------------------------------------------------------------------------
-- Timezone utilities
----------------------------------------------------------------------------

-- | Extract a timezone string from a TIMEZONE IS expression.
-- Handles string literals directly and simple identifiers by peeking at thunks.
extractTimezoneString :: Environment -> Expr Resolved -> Machine (Maybe Text)
extractTimezoneString _env (Lit _ (StringLit _ s)) = pure (Just s)
extractTimezoneString env (App _ nameRef []) = do
  case Map.lookup (getUnique nameRef) env of
    Just refId ->
      pokeThunk refId $ \_ thunk -> case thunk of
        WHNF (ValString s) -> (thunk, Just s)
        -- peek only (no read recorded): matches baseline behaviour of
        -- accepting a previously-forced cached string (see T6)
        WHNFWhen _ (ValString s) _ _ -> (thunk, Just s)
        -- not the placeholder a recorded part holds ('laterPlaceholder', legalese/l4-ide#1376)
        Unevaluated _ e _ | isLaterPlaceholder e -> (thunk, Nothing)
        Unevaluated _ (Lit _ (StringLit _ s)) _ -> (thunk, Just s)
        _ -> (thunk, Nothing)
    Nothing -> pure Nothing
extractTimezoneString _ _ = pure Nothing

-- | Parse a time string in HH:MM:SS or HH:MM format to TimeOfDay
parseTimeText :: Text -> Maybe TimeOfDay
parseTimeText raw =
  let trimmed = Text.strip raw
      formats = ["%H:%M:%S", "%H:%M:%S%Q", "%H:%M"]
  in listToMaybe
       [ tod
       | fmt <- formats
       , Just tod <- [TimeFormat.parseTimeM True TimeFormat.defaultTimeLocale fmt (Text.unpack trimmed)]
       ]

-- | What a DATETIME written as text says, before the document's time zone is
-- read: the result of 'readDatetimeText', the one reader of a DATETIME from
-- text. @TODATETIME@, @JSONDECODE@ (so @l4 batch@ and the wrapper path of
-- jl4-service) and the text of @Datetime@ read a DATETIME with it, and so does
-- @DATETIME_FROM_TEXT@, which jl4-service's direct path and its wrapper
-- convert a DATETIME input with. jl4-service's check before routing reads with
-- it too, for the forms alone, as the document's zone is not at hand there.
--
-- The text is one of
--
-- * an instant with no zone name: @Z@, an offset (@+0800@, @+08:00@), the word
--   @UTC@ or @GMT@ straight after the time, or a space and @UTC@ or @GMT@
--   ('DatetimeInstant'). The DATETIME's zone is the document's;
-- * an instant or a local time and the IANA name of a zone: an offset or @Z@
--   and then the name in brackets, or the name in brackets after a time with
--   no offset, or a time with seconds, a space and an @Area/City@ name the list
--   in the binary has ('DatetimeNamed'). The DATETIME's zone is that name. A
--   name with no @/@ in it, other than @UTC@ and @GMT@, fixes no instant here
--   (see 'abbreviationRefusal');
-- * a date and a time with no zone and no offset ('DatetimeClock'): a clock
--   reading, in the document's zone.
--
-- Card Z1b (option B, accepted 2026-12-04) rules the zone, and what follows
-- fills in what the card leaves to the builder (decided by Claude 2026-12-05,
-- pending Meng's review):
--
-- * D1: the forms read are the union of what TODATETIME read on unstable and
--   what jl4-service's direct path read, so that no surface refuses a form it
--   read before, except a name with no @/@ in it, other than @UTC@ and @GMT@,
--   after a space (@EST@, @CET@ and @Singapore@, which the direct path read as
--   that local time: see 'abbreviationRefusal'); only the zone, and the instant
--   of a text with no zone, change. D2 refuses some times written in those
--   forms that a surface read before: a second 60 as a local time, which the
--   direct path read (as UTC with no zone, and as that local time after a
--   zone's name and a space), and a time with no zone that the document's zone
--   skips, has twice or has after 2037 in a zone that still changes its
--   clocks, which the direct path read as UTC.
-- * D2: a clock reading in the document's zone that the zone skips or has
--   twice, or that falls after 2037 in a zone that still changes its clocks,
--   is refused, as the same text with that zone's name after it is. So is a
--   second 60 as a local time, which no local clock has. A refusal is never a
--   wrong time.
-- * D3: a document with no TIMEZONE has the zone @Etc/UTC@, which is how
--   @NOW@ and TODATETIME have always spelt it.
-- * D5: a zone's name in brackets with no offset before it is the local time
--   in that zone, refused only where that local time occurs twice, does not
--   exist, or falls after 2037 in a zone that still changes its clocks.
-- * D6: a clock reading with no zone, in a document whose zone the list in the
--   binary ('knownTZ') does not have, is refused, naming the zone, and is never
--   read as UTC.
data DatetimeText
  = DatetimeInstant UTCTime
  | DatetimeNamed UTCTime Text
  | DatetimeClock LocalTime
  deriving stock (Eq, Show)

-- | A DATETIME read from text, in a document whose time zone is the first
-- argument (@Nothing@ when it declares none, which is spelt @Etc/UTC@, as
-- @NOW@ spells it): the instant, the name of the zone the DATETIME carries,
-- or the reason the text is refused.
--
-- The zone of the DATETIME is the one the text names by name, and otherwise
-- the document's. The instant is the one the text names, and for a date and a
-- time with no zone and no offset it is that clock reading in the document's
-- zone (D6, decided by Claude 2026-12-05, pending Meng's review): a document
-- whose zone the list in the binary ('knownTZ') does not have has no clock to
-- read it by, so that text is refused, naming the zone, and is never read as
-- UTC.
readDatetime :: Maybe Text -> Text -> Either Text (UTCTime, Text)
readDatetime documentZone raw = readDatetimeText raw >>= \case
  DatetimeInstant utc -> Right (utc, fromMaybe "Etc/UTC" documentZone)
  DatetimeNamed utc name -> Right (utc, name)
  DatetimeClock clock -> clockInDocumentZone raw documentZone clock

-- | 'readDatetime' for the evaluator. The document's zone is read, through the
-- instrumented reader (T6), only when the text leaves something to it: the
-- zone of an instant, or the zone and the instant of a clock reading.
evalReadDatetime :: Text -> Machine (Either Text (UTCTime, Text))
evalReadDatetime raw = case readDatetimeText raw of
  Left refusal -> pure (Left refusal)
  Right (DatetimeNamed utc name) -> pure (Right (utc, name))
  Right (DatetimeInstant utc) -> do
    documentZone <- readTcDocumentTimezone
    pure (Right (utc, fromMaybe "Etc/UTC" documentZone))
  Right (DatetimeClock clock) -> do
    documentZone <- readTcDocumentTimezone
    pure (clockInDocumentZone raw documentZone clock)

-- | The text of a DATETIME, read as far as the text alone takes it: an ISO-8601
-- date and time, then
--
-- * @Z@, an offset, or the word @UTC@ or @GMT@, which stand for the offset 0,
--   straight after the time; or a space and @UTC@ or @GMT@. No other letters are
--   read:
--   @CST@ is US Central to one reader and China Standard Time to another, so
--   the text does not fix an instant. 'datetimeRefusal' says so when a text is
--   refused;
-- * nothing: a clock reading, in the document's zone;
-- * a space and an IANA zone name, after a time with seconds: that local time
--   in that zone, the name being looked up in the list compiled into the
--   binary ('knownTZ'), which opens no file, because the name is input text;
-- * after an offset or @Z@, an IANA zone name in square brackets,
--   @2026-07-01T23:00:00-05:00[America/Chicago]@ (RFC 9557). The offset still
--   fixes the instant; the name is the DATETIME's zone;
-- * after a time with no offset, a name in square brackets,
--   @2026-07-01T23:00:00[Asia/Singapore]@: that local time in that zone (D5).
--
-- A name in brackets after an offset is taken only when
--
-- * the time zone database lists it, spelt as the database spells it;
-- * an offset before it is that zone's offset at that instant, to the second,
--   or the offset is @Z@, which says the UTC time and leaves the zone to the
--   name;
-- * the zone's data reaches the instant: see 'zoneDataEndsEarly'.
--
-- A local time (a time with a name and no offset) is taken only where it
-- occurs once, where the zone's data reaches it ('clockInZone'). A second
-- bracket, such as RFC 9557's @[u-ca=gregory]@ tag, and a space before the
-- bracket are refused.
readDatetimeText :: Text -> Either Text DatetimeText
readDatetimeText raw = case splitZoneName (Text.strip raw) of
  Nothing -> case parseDatetimeInstant raw of
    Just (utc, _) -> Right (DatetimeInstant utc)
    Nothing -> fromMaybe (Left (datetimeRefusal raw)) (unbracketedClock raw)
  Just (core, bracket)
    | Just (_, c) <- Text.unsnoc core, Char.isSpace c -> Left bracketFormat
    | otherwise -> case parseDatetimeInstant core of
        Just (utc, written) -> instantNamed core (bracketName bracket) utc written
        Nothing -> case parseDatetimeInstant (core <> "Z") of
          -- no offset before the name: the text reads as a local time. The time
          -- library rolls a second 60 into the next minute before 'clockInZone'
          -- sees it, so the text's own seconds field is read here
          Just (clockAsUtc, _)
            | secondIs60 core -> Left (leapSecondRefusal raw)
            | otherwise -> clockNamed (bracketName bracket) (Time.utcToLocalTime Time.utc clockAsUtc)
          Nothing -> Left bracketFormat
  where
    refused why = "Could not parse datetime string '" <> raw <> "': " <> why
    bracketFormat = "Could not parse datetime string '" <> raw <> "'. Expected ISO-8601 format: YYYY-MM-DDTHH:MM:SS followed by Z or an offset such as +08:00, then optionally an IANA zone name in brackets such as [Asia/Singapore]"
    -- RFC 9557's critical flag, @[!Asia/Singapore]@, is read as the name
    bracketName b = fromMaybe b (Text.stripPrefix "!" b)
    notAZone name = refused $ "'" <> name <> "' is not an IANA time zone name. Write a name such as Asia/Singapore or America/Chicago in the brackets, spelt as the time zone database spells it."
    instantNamed core name utc written =
      let seconds = floor (utcTimeToPOSIXSeconds utc) :: Int64
      in case knownTZ name of
           Nothing -> Left (notAZone name)
           Just tz
             | seconds >= endOf2037, zoneDataEndsEarly tz -> Left (refused (after2037Named name))
             | Just given <- written
             , given * 60 /= TZ.diffForPOSIX tz seconds ->
                 Left $ refused $ offsetRefusal tz name utc (given * 60) (writtenOffset core)
             | otherwise -> Right (DatetimeNamed utc name)
    clockNamed name clock = case knownTZ name of
      Nothing -> Left (notAZone name)
      Just _ | noAreaCity name -> Left (refused (abbreviationRefusal name))
      Just tz -> (\utc -> DatetimeNamed utc name) <$> clockInZone raw ZoneInText name tz clock

-- | The forms that have no offset before them, which 'readDatetimeText' reads
-- after those it reads with the time library: a date and a time (a month, a
-- day, an hour and a minute of one or two digits, seconds optional, with a
-- fraction of a second), with a @T@ or a space between them, followed by
--
-- * nothing: a clock reading in the document's zone ('DatetimeClock');
-- * @Z@, @UTC@ or a space and @UTC@ or @GMT@: the clock reading as UTC, at the
--   document's zone ('DatetimeInstant');
-- * when the time has seconds, a space and an @Area/City@ name the binary's
--   list has: that local time in that zone ('DatetimeNamed').
--
-- These are what jl4-service's direct path read with parsers of its own before
-- it read inputs as JSONDECODE does (see 'jsonDateText'), and TODATETIME read
-- none of them (D1, decided by Claude 2026-12-05, pending Meng's review).
-- Where the first reading of such a text is refused, that refusal is the
-- reason given: @Nothing@ is for a text that is none of these forms.
--
-- A name with no @/@ in it other than @UTC@ and @GMT@ is refused, as the
-- abbreviation @CST@ is ('abbreviationRefusal'): @EST@ is a fixed -05:00 and
-- @CET@ follows summer time, which a writer of either rarely means, and the
-- rule of 2026-11-23 is that letters after the time other than @Z@, @UTC@ and
-- @GMT@ are an abbreviation and are not read (decided by Claude 2026-12-05,
-- pending Meng's review). Until then the list's @EST@, @CET@ and @Singapore@
-- were read on the direct path and refused by TODATETIME; this narrows what the
-- direct path read. A space and @GMT@ is read as a space and @UTC@ is, the
-- instant the text names, in the document's zone.
unbracketedClock :: Text -> Maybe (Either Text DatetimeText)
unbracketedClock s = do
  day <- strictYmd (Text.take 10 s)
  (sep, afterDate) <- Text.uncons (Text.drop 10 s)
  if sep == 'T' || sep == ' ' then Just () else Nothing
  (tod, hasSeconds, zone) <- looseClock afterDate
  let clock = LocalTime day tod
  case zone of
    "" | todSec tod >= 60 -> Just (Left (leapSecondRefusal s))
       | otherwise -> Just (Right (DatetimeClock clock))
    _ | zone `elem` ["Z", " UTC", " GMT", "UTC"] -> Just (Right (DatetimeInstant (Time.UTCTime day (timeOfDayToTime tod))))
    _ | Just (' ', name) <- Text.uncons zone
      , hasSeconds
      , Just tz <- knownTZ name ->
          if noAreaCity name
            then Just (Left ("Could not parse datetime string '" <> s <> "': " <> abbreviationRefusal name))
            else Just ((\utc -> DatetimeNamed utc name) <$> clockInZone s ZoneInText name tz clock)
    _ -> Nothing

-- | Whether a name the list has is one the reader refuses where the text puts it
-- after a time with no offset before it: a name with no @/@ in it, other than
-- @UTC@ and @GMT@ (@EST@, @CET@, @Singapore@, @Japan@, @Zulu@, @EST5EDT@). The
-- list keeps these as aliases of its @Area/City@ names and as old fixed or
-- summer-time zones, and a text that writes one reads as a text that writes an
-- abbreviation does (decided by Claude 2026-12-05, pending Meng's review).
noAreaCity :: Text -> Bool
noAreaCity name = not (Text.any (== '/') name) && name `notElem` ["UTC", "GMT"]

-- | Why such a name is refused, in the words of 'datetimeRefusal', and naming
-- an @Area/City@ name as the fix.
abbreviationRefusal :: Text -> Text
abbreviationRefusal name =
  "the time zone name '" <> name <> "' is not read, because a name with no Area/City form is refused as an abbreviation is"
    <> " (EST is -05:00 all year, and CET follows summer time, which a writer of either rarely means). Write Z or an offset such as +08:00 after the time,"
    <> " or an offset and an Area/City name in brackets, as in 2026-07-01T23:00:00-05:00[America/Chicago]."

-- | The refusal of a clock reading whose second is 60. A leap second is a second
-- of UTC, not of a zone's clock: the library rolls 23:59:60 over into the next
-- minute, a wrong time, so a local time with it is refused, whatever the zone
-- (decided by Claude 2026-12-05, pending Meng's review; a time with Z, an
-- offset or UTC is an instant and is read as it always was). It is refused by
-- 'readDatetimeText' itself, so jl4-service's check before routing refuses it,
-- naming the input, where it does not need the document's zone to say so.
leapSecondRefusal :: Text -> Text
leapSecondRefusal raw =
  "Could not parse datetime string '" <> raw <> "': the second 60 is not read as a local time, which has no leap second. Write a second from 00 to 59."

-- | Whether the seconds field of a time the time library has parsed, as the
-- text writes it, is 60: the library reads it as the next minute's 00, so the
-- value it hands back cannot say.
secondIs60 :: Text -> Bool
secondIs60 t = case Text.splitOn ":" (Text.strip t) of
  [_, _, secs] -> Text.take 2 secs == "60"
  _ -> False

-- | A year of four digits, and a month and a day of two, separated by hyphens,
-- that make a date.
strictYmd :: Text -> Maybe Time.Day
strictYmd t = case Text.splitOn "-" t of
  [_, m, d] | Text.length m == 2, Text.length d == 2 -> looseYmd t
  _ -> Nothing

-- | A clock reading read in the zone of the document, with the document's
-- zone, which is spelt @Etc/UTC@ when it declares none. A zone the list in the
-- binary does not have gives no clock to read the text by, so the text is
-- refused, naming the zone, whatever it is (D6, decided by Claude 2026-12-05,
-- pending Meng's review).
clockInDocumentZone :: Text -> Maybe Text -> LocalTime -> Either Text (UTCTime, Text)
clockInDocumentZone raw documentZone clock = case knownTZ name of
  Nothing ->
    Left $ "Could not parse datetime string '" <> raw <> "': it has no zone and no offset, so it is read in the time zone of the document, '"
      <> name <> "', which is not an IANA time zone name this program knows. Write Z or an offset after the time, or give the document a zone"
      <> " the time zone database lists, such as TIMEZONE IS \"Asia/Singapore\"."
  Just tz -> (\utc -> (utc, name)) <$> clockInZone raw ZoneOfDocument name tz clock
  where
    name = fromMaybe "Etc/UTC" documentZone

-- | Where the zone that a clock reading is read in came from, which changes
-- the advice a refusal gives.
data ClockZone
  = ZoneInText      -- ^ the text names it
  | ZoneOfDocument  -- ^ the text names none, and the document's is used

-- | A clock reading in a zone, as an instant, when the reading fixes one: it
-- must occur once (on the day the clocks go back a local time occurs twice,
-- and on the day they go forward not at all, so the text would not fix an
-- instant), and the zone's data must reach it ('zoneDataEndsEarly').
--
-- The refusal is of the reading the text writes. @TZ.localTimeToUTCTZ@ gives
-- no sign: in tz 0.1.3.6 it takes the later of the two instants of a time the
-- zone has twice, and reads a time the zone skips at the offset in force
-- before the skip (decided by Claude 2026-12-04, pending Meng's review, when
-- the two readers were joined).
clockInZone :: Text -> ClockZone -> Text -> TZ.TZ -> LocalTime -> Either Text UTCTime
clockInZone raw source name tz clock
  -- see 'leapSecondRefusal'
  | todSec (localTimeOfDay clock) >= 60 = Left (leapSecondRefusal raw)
  | otherwise = case TZ.localTimeToUTCFull tz clock of
    TZ.LTUNone _ _ ->
      Left $ refused $ case source of
        ZoneInText -> "that local time does not exist in " <> name <> ": the clocks go forward over it. Write a local time the zone has."
        ZoneOfDocument -> "that local time does not exist in " <> name <> ", the time zone of the document: the clocks go forward over it. Write a local time the zone has, or write the time with an offset or Z."
    TZ.LTUAmbiguous u1 u2 _ _ ->
      Left $ refused $ case source of
        ZoneInText ->
          "that local time occurs twice in " <> name <> ", at " <> offsetText (offsetAt u1) <> " and " <> offsetText (offsetAt u2)
            <> ", because the clocks go back over it, so the name alone does not fix an instant."
            <> " Write the offset meant before the name, in brackets, as in 2026-07-01T23:00:00+08:00[Asia/Singapore]."
        ZoneOfDocument ->
          "that local time occurs twice in " <> name <> ", the time zone of the document, at " <> offsetText (offsetAt u1) <> " and " <> offsetText (offsetAt u2)
            <> ", because the clocks go back over it, so a time with no zone does not fix an instant."
            <> " Write the time with the offset meant, " <> offsetText (offsetAt u1) <> " or " <> offsetText (offsetAt u2) <> ", or with Z."
    TZ.LTUUnique utc _
      | floor (utcTimeToPOSIXSeconds utc) >= endOf2037 && zoneDataEndsEarly tz ->
          Left $ refused $ case source of
            ZoneInText -> after2037Named name
            ZoneOfDocument -> after2037Document name
      | otherwise -> Right utc
  where
    refused why = "Could not parse datetime string '" <> raw <> "': " <> why
    offsetAt u = TZ.diffForPOSIX tz (floor (utcTimeToPOSIXSeconds u))

-- | The refusal of a time after 2037 in a zone that still changes its clocks
-- (see 'zoneDataEndsEarly'), when the text names the zone.
after2037Named :: Text -> Text
after2037Named name =
  "the time zone data this program carries cannot be relied on after 2037 for " <> name
    <> ", so a time then is not read with this name. Write the time with its offset and no zone name, or with Z."
    <> " The program cannot work out local time in this zone after 2037 however the zone is given."

-- | The same, when the zone is the document's.
after2037Document :: Text -> Text
after2037Document name =
  "the time zone data this program carries cannot be relied on after 2037 for " <> name
    <> ", the time zone of the document, so a time with no zone then is not read in it. Write the time with its offset, or with Z."
    <> " The program cannot work out local time in this zone after 2037 however the zone is given."

-- | Why the offset a text wrote (@written@ as it wrote it, @given@ seconds) is
-- not the zone's at the instant @utc@. The diagnosis is of the local time the
-- text writes, its own clock reading, and not of the instant: the writer meant
-- that clock reading, with the wrong offset. The zone has, for it,
--
-- * no time at all, because the clocks go forward over it, and no offset would
--   make it exist;
-- * two, because the clocks go back over it, and the offset says which is meant;
-- * one, and that is the offset to write, unless it has seconds (Singapore
--   before 1901 was @+06:55:25@), which an offset in the text cannot carry.
--
-- Each is said as what it is, so that the advice does not send the writer
-- round in a circle, and does not call a local time that exists one that
-- does not.
offsetRefusal :: TZ.TZ -> Text -> UTCTime -> Int -> Text -> Text
offsetRefusal tz name utc given written = case TZ.localTimeToUTCFull tz clockReading of
  TZ.LTUNone _ _ ->
    "that local time does not exist in " <> name <> ": the clocks go forward over it. Write a local time the zone has."
  TZ.LTUUnique u _
    | hasSeconds (offsetAt u) -> secondsRefusal (offsetAt u)
    | otherwise ->
        "the offset " <> written <> " is not the offset of " <> name
          <> " at that time, which is " <> offsetText (offsetAt u)
          <> ". Write the offset the zone has at that time, or leave the zone name out."
  TZ.LTUAmbiguous u1 u2 _ _
    | hasSeconds (offsetAt u1) -> secondsRefusal (offsetAt u1)
    | hasSeconds (offsetAt u2) -> secondsRefusal (offsetAt u2)
    | otherwise ->
        "the offset " <> written <> " is not an offset of " <> name
          <> " at that time: the clocks go back over it, so it occurs twice, at " <> offsetText (offsetAt u1)
          <> " and " <> offsetText (offsetAt u2) <> ". Write one of them, or leave the zone name out."
  where
    clockReading = Time.utcToLocalTime Time.utc (Time.addUTCTime (fromIntegral given) utc)
    offsetAt u = TZ.diffForPOSIX tz (floor (utcTimeToPOSIXSeconds u))
    hasSeconds o = o `mod` 60 /= 0
    secondsRefusal o =
      "the offset of " <> name <> " at that time is " <> offsetText o
        <> ", which has seconds, and an offset in the text cannot carry them. Leave the zone name out."

-- | The offset a text wrote, as written (@-00:00@, @+0800@), for a message: the
-- sign and what follows the last @+@ or @-@. @-00:00@ is read as the offset 0,
-- so it would otherwise come back as @+00:00@.
writtenOffset :: Text -> Text
writtenOffset t = case Text.unsnoc rest of
  Just (_, sign) -> Text.cons sign digits
  Nothing        -> digits
  where
    digits = Text.takeWhileEnd (\c -> c /= '+' && c /= '-') t
    rest = Text.dropEnd (Text.length digits) t

-- | POSIX seconds of 2038-01-01T00:00:00Z.
endOf2037 :: Int64
endOf2037 = 2145916800

-- | Whether the time zone library's data for the zone cannot be relied on after
-- 2037. For most zones the library lists no clock change after 2037 and keeps
-- the offset it has at the end of 2037 for every later time. A zone that still
-- changes its clocks (Chicago, London, Sydney) has a change during 2037, so
-- from 2038 the library gives it the wrong offset for part of every year: July
-- 2040 in Chicago comes out as @-06:00@. A zone with no change in 2037
-- (Singapore, Tokyo, UTC) is right after 2037 as it is before.
--
-- Measured on 2026-12-06 over all 598 zones of this program's list (tzdata
-- 0.2.20260911.0), every day from 2038-01-01 to 2100-01-01: 193 zones change
-- during 2037, and 596 keep the end-2037 offset on every one of those days.
-- The two that do not (Asia/Gaza, Asia/Hebron) list some later changes, which
-- cannot be relied on either, and both change during 2037, so this answers
-- True for them too. The numbers move with the time zone database the program
-- is built with (an earlier measurement, 201 changing and four that did not,
-- counted Africa/Casablanca and Africa/El_Aaiun, which do not change in 2037
-- in this database).
zoneDataEndsEarly :: TZ.TZ -> Bool
zoneDataEndsEarly tz = or (zipWith (/=) offsets (drop 1 offsets))
  where
    -- a sample a day through 2037, and the last second of it
    offsets = [ TZ.diffForPOSIX tz t | t <- [startOf2037, startOf2037 + 86400 .. endOf2037 - 1] ++ [endOf2037 - 1] ]
    startOf2037 = 2114380800

-- | The text split at its last @[@: what comes before, and what is inside the
-- brackets, when the text ends in a bracket. @Nothing@ for a text that does not.
splitZoneName :: Text -> Maybe (Text, Text)
splitZoneName t = do
  inner <- Text.stripSuffix "]" t
  let (open, name) = Text.breakOnEnd "[" inner
  core <- Text.stripSuffix "[" open
  pure (core, name)

-- | An offset in seconds as @+08:00@ or @-05:00@, and with its seconds when it
-- has some (@+06:55:25@).
offsetText :: Int -> Text
offsetText s = Text.pack (sign : two (a `div` 3600) <> ":" <> two (a `mod` 3600 `div` 60) <> rest)
  where
    a = abs s
    sign = if s < 0 then '-' else '+'
    rest = if a `mod` 60 == 0 then "" else ":" <> two (a `mod` 60)
    two n = (if n < 10 then "0" else "") <> show n

-- | The instant a datetime text stands for when it carries no zone name, and the
-- offset it wrote in minutes (@Nothing@ when it wrote @Z@, @UTC@ or @GMT@). The
-- time ends in @Z@, in a numeric offset, or in the word @UTC@ or @GMT@.
parseDatetimeInstant :: Text -> Maybe (UTCTime, Maybe Int)
parseDatetimeInstant raw =
  listToMaybe
    [ (Time.zonedTimeToUTC zt, if offsetWritten then Just (Time.timeZoneMinutes (Time.zonedTimeZone zt)) else Nothing)
    | (fmt, offsetWritten) <- formats
    , Just zt <- [parseZoned fmt (Text.unpack zoned)]
    ]
  where
    parseZoned :: String -> String -> Maybe Time.ZonedTime
    parseZoned = TimeFormat.parseTimeM True TimeFormat.defaultTimeLocale
    trimmed = Text.strip raw
    -- the word touches the time, as it did when the zone was read by name
    zoned = case [ body
                 | word <- ["UTC", "GMT"]
                 , Just body <- [Text.stripSuffix word trimmed]
                 , not (Text.null body)
                 , not (Char.isSpace (Text.last body))
                 ] of
      body : _ -> body <> "Z"
      []       -> trimmed
    formats =
      [ ("%Y-%m-%dT%H:%M:%SZ", False)
      , ("%Y-%m-%dT%H:%M:%S%QZ", False)
      , ("%Y-%m-%dT%H:%M:%S%z", True)
      , ("%Y-%m-%dT%H:%M:%S%Q%z", True)
      , ("%Y-%m-%d %H:%M:%SZ", False)
      , ("%Y-%m-%d %H:%M:%S%z", True)
      -- the text of a UTCTime, which jl4-service answered a DATETIME with
      -- before card W1 (Backend/Jl4.hs, @textShow utc@): @2026-01-31 10:30:00 UTC@, with a
      -- fraction of a second after the seconds when there is one
      -- (smucclaw/l4-ide#1085). The word is separated from the time by a space
      -- here, so 'zoned' above leaves it alone.
      , ("%Y-%m-%d %H:%M:%S UTC", False)
      , ("%Y-%m-%d %H:%M:%S%Q UTC", False)
      ]

-- | What is said of a text that 'readDatetimeText' refused. It names the fix:
-- the time is followed by Z or by an offset such as @+08:00@. A text that
-- would be read if its time zone abbreviation were a Z says that it is the
-- abbreviation that is not read.
datetimeRefusal :: Text -> Text
datetimeRefusal s
  | Text.length letters >= 2, isJust (parseDatetimeInstant (body <> "Z")) =
      "Could not parse datetime string '" <> s <> "': the time zone abbreviation '" <> letters
        <> "' is not read, because an abbreviation does not fix one offset. Write Z or an offset such as +08:00 after the time."
  | otherwise =
      "Could not parse datetime string '" <> s <> "'. Expected ISO-8601 format: YYYY-MM-DDTHH:MM:SS followed by Z or an offset such as +08:00"
  where
    letters = Text.takeWhileEnd Char.isAlpha (Text.strip s)
    body = Text.stripEnd (Text.dropWhileEnd Char.isAlpha (Text.strip s))

-- | A DATE as JSONDECODE reads it: what TODATE reads ('parseDateText'), or a
-- year, month and day whose month and day may have one digit (@"2026-1-5"@).
--
-- The form beyond TODATE's is one jl4-service's direct path read before it
-- read inputs as JSONDECODE does, so that no input it read is refused now,
-- and so that both paths read the same values (assumed, not ruled; review of
-- #779, 2026-11-21). A string with anything else after its date, which that
-- path also read, is not one of them. Nor is a date with a time after it
-- (@"2026-01-31T10:30:00Z"@), which main's JSONDECODE reads as the date
-- written: JSONDECODE refuses it, as TODATE does and as JSONDECODE did on
-- unstable before main was merged in, and so do @l4 batch@ and the service's
-- wrapper path, which read a DATE with JSONDECODE or TODATE. Only the
-- service's direct path reads it ('directDateText').
jsonDateText :: Text -> Maybe Time.Day
jsonDateText s = parseDateText s <|> looseYmd s

-- | A DATE as jl4-service's direct path reads it, and as its check before
-- routing lets one through: what JSONDECODE reads ('jsonDateText'), or the
-- date written at the start of a date and a time in a form main's JSONDECODE
-- read a DATETIME in ('mainDatetimeForm'), so that @"2026-01-31T10:30:00Z"@
-- and @"2026-01-31 10:30:00 EST"@ are 31 January 2026.
--
-- That is what main's direct path read. Unstable's direct path read every
-- such string too, as the same date, from its first ten characters, and read
-- more: a date with a word after it (@"2026-01-31xyz"@), a time followed by a
-- zone's name in brackets or by a zone the list does not have, a date with
-- nothing after the @T@. This reads only what both read, and refuses what
-- either refused (decided by Claude 2026-12-05, pending Meng's review,
-- when main was merged into unstable). The wrapper path, which reads a DATE
-- with JSONDECODE or TODATE, refuses a date with a time after it, as it did
-- on unstable.
directDateText :: Text -> Maybe Time.Day
directDateText s =
  jsonDateText s
    <|> (if mainDatetimeForm s then looseYmd (Text.take 10 s) else Nothing)

-- | Whether a string is a date and a time in a form main's JSONDECODE read a
-- DATETIME in when main was merged into unstable: one main's TODATETIME read
-- (the formats below: @Z@, an offset, or an abbreviation the time library
-- knows, such as @EST@ or @CST@, straight after the seconds), or a date, a
-- @T@ or a space, and a clock ('looseClock') followed by nothing, @Z@ or
-- @UTC@, or, when the clock has seconds, by a space and the name of a zone.
-- Main looked that name up with 'tryLoadTZ', which opens a file the name
-- leads to; this looks it up in the list compiled into the binary
-- ('knownTZ'), because the name is input text (decided by Claude 2026-12-05,
-- pending Meng's review). Only the form is checked and no instant is read,
-- so a local time the zone skips or has twice is a form like any other, as it
-- was on main. 'directDateText' reads the date of such a string.
mainDatetimeForm :: Text -> Bool
mainDatetimeForm s = any parses formats || isJust loose
 where
  trimmed = Text.unpack (Text.strip s)
  parses fmt = isJust (TimeFormat.parseTimeM True TimeFormat.defaultTimeLocale fmt trimmed :: Maybe UTCTime)
  formats =
    [ "%Y-%m-%dT%H:%M:%S%Z"
    , "%Y-%m-%dT%H:%M:%S%Q%Z"
    , "%Y-%m-%dT%H:%M:%SZ"
    , "%Y-%m-%dT%H:%M:%S%QZ"
    , "%Y-%m-%dT%H:%M:%S%z"
    , "%Y-%m-%dT%H:%M:%S%Q%z"
    , "%Y-%m-%d %H:%M:%S%Z"
    , "%Y-%m-%d %H:%M:%S%z"
    ]
  loose = do
    _ <- strictYmd (Text.take 10 s)
    (sep, afterDate) <- Text.uncons (Text.drop 10 s)
    (_, hasSeconds, zone) <- if sep == 'T' || sep == ' ' then looseClock afterDate else Nothing
    if zone `elem` ["", "Z", " UTC", "UTC"] || (hasSeconds && maybe False (isJust . knownTZ) (Text.stripPrefix " " zone))
      then Just ()
      else Nothing

-- | A TIME as JSONDECODE reads it: what TOTIME reads ('parseTimeText'), or
-- hours, minutes and optionally seconds, each of one or two digits, with a
-- fraction of a second (@"1:5"@), with nothing after them. A TIME followed by
-- @Z@, an offset or the name of a zone is refused, as TOTIME refuses it and as
-- JSONDECODE refused it on unstable before main was merged in: a TIME has no
-- zone, and main's reader, which read the clock and dropped the zone, read
-- @"23:30:00-05:00"@ as 23:30 in a document whose zone is Asia/Singapore
-- (review of the sync of main, 2026-12-05). jl4-service's direct path reads
-- those forms ('directTimeText').
jsonTimeText :: Text -> Maybe TimeOfDay
jsonTimeText s = parseTimeText s <|> do
  (tod, _, rest) <- looseClock s
  if Text.null rest then Just tod else Nothing

-- | A TIME as jl4-service's direct path reads it: what 'jsonTimeText' reads,
-- and the same clock followed by @Z@, @" UTC"@, an offset on either side of
-- UTC (@"+08:00"@, @"-05:00"@, @"-0500"@) or the name of a zone
-- (@" Asia/Singapore"@), the clock read as written and the zone left out,
-- because a TIME has no zone. Main's and unstable's direct paths both read
-- @Z@, @" UTC"@, an offset ahead of UTC and a zone's name so, to the same clock
-- (measured on 2026-12-05 against builds of both, 32 texts, at the top level,
-- in a record's field and on the batch route). Where they differed this reads
-- main's value (decided by Claude 2026-12-05, pending Meng's review):
-- unstable's dropped a fraction of a second (@"14:30:15.5"@ was 14:30:15,
-- where its wrapper path read 14:30:15.5), and passed an offset behind UTC
-- (@"14:30:00-05:00"@) or a leading space to the rule as text. What only
-- unstable's read, such as @"14:30:00 CST"@, @"14:30:00+08"@ or @"2:30 PM"@,
-- which it read as 02:30, is refused, as main refuses it.
directTimeText :: Text -> Maybe TimeOfDay
directTimeText s = parseTimeText s <|> do
  (tod, _, rest) <- looseClock s
  if rest `elem` ["", "Z", " UTC"] || isOffset rest || isZoneName rest
    then Just tod
    else Nothing
 where
  -- a negative offset was refused until review of #779, 2026-11-25
  isOffset r = case Text.uncons r of
    Just (sign, o) | sign == '+' || sign == '-' -> isHhMm o
    _ -> False
  isHhMm o = case Text.splitOn ":" o of
    [h, m] -> twoDigits h && twoDigits m
    [hm] -> Text.length hm == 4 && Text.all Char.isDigit hm
    _ -> False
  twoDigits t = Text.length t == 2 && Text.all Char.isDigit t
  -- looked up in the list compiled into the binary, which opens no file,
  -- because the name is input text ('knownTZ')
  isZoneName r = case Text.uncons r of
    Just (' ', name) -> isJust (knownTZ name)
    _ -> False

-- | A year of four digits, and a month and a day of one or two, separated by
-- hyphens, that make a date.
looseYmd :: Text -> Maybe Time.Day
looseYmd t = case Text.splitOn "-" t of
  [y, m, d]
    | Text.length y == 4
    , all (\x -> not (Text.null x) && Text.all Char.isDigit x) [y, m, d]
    , Text.length m <= 2
    , Text.length d <= 2 ->
        Time.fromGregorianValid (read (Text.unpack y)) (read (Text.unpack m)) (read (Text.unpack d))
  _ -> Nothing

-- | A clock at the start of a string: hours and minutes, and optionally
-- seconds with a fraction, each of one or two digits, separated by colons,
-- that make a time of day; whether it had seconds; and what follows it.
looseClock :: Text -> Maybe (TimeOfDay, Bool, Text)
looseClock t = do
  (h, r1) <- field t
  r1' <- Text.stripPrefix ":" r1
  (m, r2) <- field r1'
  (sec, hasSeconds, rest) <- case Text.stripPrefix ":" r2 of
    Just r2' -> do
      (whole, r3) <- field r2'
      case Text.stripPrefix "." r3 of
        Just r3' | (frac, r4) <- Text.span Char.isDigit r3', not (Text.null frac) ->
          Just (fromIntegral whole + read ("0." <> Text.unpack frac), True, r4)
        _ -> Just (fromIntegral whole, True, r3)
    Nothing -> Just (0, False, r2)
  tod <- Time.makeTimeOfDayValid h m sec
  pure (tod, hasSeconds, rest)
 where
  field :: Text -> Maybe (Int, Text)
  field x = case Text.span Char.isDigit x of
    (ds, rest) | not (Text.null ds), Text.length ds <= 2 -> Just (read (Text.unpack ds), rest)
    _ -> Nothing

-- | Format a TimeOfDay as HH:MM:SS
formatTimeOfDay :: TimeOfDay -> Text
formatTimeOfDay tod =
  Text.pack $ TimeFormat.formatTime TimeFormat.defaultTimeLocale "%H:%M:%S" tod

-- | 'formatTimeOfDay', with the fraction of a second after the seconds when
-- there is one (@10:30:00.5@), so that 'parseTimeText' reads back the same
-- time. A whole number of seconds is written as before.
formatTimeOfDayExact :: TimeOfDay -> Text
formatTimeOfDayExact tod =
  Text.pack $ TimeFormat.formatTime TimeFormat.defaultTimeLocale "%H:%M:%S%Q" tod

-- | Format a 'UTCTime' as a plain ISO-8601 UTC string (e.g.
-- @2026-06-12T08:30:00Z@). Used for ledger provenance positions (M2), where we
-- only have the evaluation clock and no tz context.
formatUTCTimeIso :: UTCTime -> Text
formatUTCTimeIso utc =
  Text.pack $ TimeFormat.formatTime TimeFormat.defaultTimeLocale "%Y-%m-%dT%H:%M:%SZ" utc

-- | Format a UTCTime with timezone offset as ISO-8601
formatDateTimeIso :: UTCTime -> Text -> Text
formatDateTimeIso = formatDateTimeIsoWith "%S"

-- | An instant as RFC 3339 in UTC (@2026-01-31T10:30:00Z@), with the fraction
-- of a second after the seconds when there is one (@2026-01-31T10:30:00.5Z@),
-- so that 'readDatetime' reads back the same instant. 'iso8601Show' keeps
-- four digits for a year before 1000 (@0099-01-31T10:30:00Z@), which
-- @formatTime@'s @%Y@ does not.
formatUTCTimeIsoExact :: UTCTime -> Text
formatUTCTimeIsoExact = Text.pack . iso8601Show

-- | The datetime in the given timezone as @YYYY-MM-DDTHH:MM:SS@ followed by its
-- UTC offset, the seconds written with the given format.
formatDateTimeIsoWith :: String -> UTCTime -> Text -> Text
formatDateTimeIsoWith secondsFmt utc tzName =
  case tryLoadTZPure tzName of
    Just tz ->
      let localTime' = TZ.utcToLocalTimeTZ tz utc
          offset = TZ.timeZoneForUTCTime tz utc
          offsetStr = TimeFormat.formatTime TimeFormat.defaultTimeLocale "%z" offset
      in Text.pack (TimeFormat.formatTime TimeFormat.defaultTimeLocale ("%Y-%m-%dT%H:%M:" <> secondsFmt) localTime') <> Text.pack offsetStr
    Nothing ->
      -- Fallback: format as UTC
      Text.pack $ TimeFormat.formatTime TimeFormat.defaultTimeLocale ("%Y-%m-%dT%H:%M:" <> secondsFmt <> "Z") utc

-- | Pure-ish wrapper for TZ loading (uses unsafePerformIO since TZ data is static)
tryLoadTZPure :: Text -> Maybe TZ.TZ
tryLoadTZPure name = unsafePerformIO $ tryLoadTZ (Text.unpack name)
{-# NOINLINE tryLoadTZPure #-}

-- | Extract TimeOfDay from a WHNF value
expectTimeValue :: WHNF -> Machine TimeOfDay
expectTimeValue (ValTime tod) = pure tod
expectTimeValue val = typeMismatch [val] "a TIME" $
  "Expected TIME value but got: " <> prettyLayout val

-- | Extract UTCTime and timezone from a WHNF value
expectDateTimeValue :: WHNF -> Machine (UTCTime, Text)
expectDateTimeValue (ValDateTime utc tz) = pure (utc, tz)
expectDateTimeValue val = typeMismatch [val] "a DATETIME" $
  "Expected DATETIME value but got: " <> prettyLayout val

-- | Evaluate a built-in connective written out as a call (UNKNOWN-EVALUATION-SPEC
-- §4.4, U2, U2b). The left operand (NOT's only one) is evaluated in a frame of
-- its own, so it shows in a trace as a child of the call, under its own source
-- text and with its value; the right operand, if the left does not decide, is
-- evaluated in tail position ('connectiveLeft'). In two-valued evaluation this
-- computes exactly what @IF a THEN b ELSE FALSE@ and its siblings did, in the
-- same order, for programs that finish. One that does not finish through the
-- right operand, such as @loop n MEANS TRUE AND loop n@, now runs until it is
-- stopped, since the operand is in tail position, where the @IF@'s closure
-- body overflowed the frame cap; a recursion through an @IF@'s branch already
-- ran that way.
connective :: Environment -> Connective -> Expr Resolved -> Maybe (Expr Resolved) -> Machine Config
connective env conn left right = do
  pushFrame (ConnectiveLeft conn ((`ConnRightExpr` env) <$> right))
  continueExpr env left

-- | The left operand's value has arrived: decide, or go on to the right
-- operand. The right operand continues in tail position, with no frame of its
-- own and no check that it is a BOOLEAN, so the prelude's @x AND and xs@ stays
-- flat and its value is whatever the right operand's is.
connectiveLeft :: Connective -> Maybe ConnRight -> WHNF -> Machine Config
connectiveLeft conn right val =
  case val of
    ValBool b ->
      case (conn, b) of
        (ConnNot,     _)     -> continueBackward (valBool (not b))
        (ConnAnd,     False) -> continueBackward (valBool False)
        (ConnOr,      True)  -> continueBackward (valBool True)
        (ConnImplies, False) -> continueBackward (valBool True)
        _ -> continueRight
    -- The left operand is unknown (§4.3): NOT builds its node; the others
    -- evaluate the right operand in a frame of their own, which combines it
    -- with the left by the connective's table ('connectiveRight').
    _ | Just p <- unknownTerm val -> do
      noteTerm p
      case conn of
        ConnNot -> continueBackward (ValTerm (TNot p))
        _       -> do
          pushFrame (ConnectiveRight conn p)
          continueRight
    _ -> typeMismatch [val] ("an operand of " <> connectiveName conn) $
      "expected a BOOLEAN but found: " <> prettyLayout val <> " when evaluating " <> connectiveName conn
  where
    continueRight = case right of
      Just (ConnRightExpr e env) -> continueExpr env e
      Just (ConnRightRef r)      -> autoApplyDischargedImport r
      Nothing -> internalException $ RuntimeTypeError $
        connectiveName conn <> " has no right operand"

-- | The right operand of a connective whose left operand is the term @p@ has
-- arrived: §4.3's table for an unknown left operand. A known right operand
-- that decides the connective decides it, as @x AND FALSE@ is @FALSE@; one
-- that does not leaves @p@, as @x AND TRUE@ is @x@; an unknown one builds the
-- connective's node. @IMPLIES@ builds its node whatever the right operand
-- is, so that the seam between a rule's scope and its requirement survives
-- (§4.2).
connectiveRight :: Connective -> Term -> WHNF -> Machine Config
connectiveRight conn p val = case (conn, val) of
  (ConnAnd, ValBool False) -> continueBackward (valBool False)
  (ConnAnd, ValBool True)  -> continueBackward (termValue p)
  (ConnOr,  ValBool True)  -> continueBackward (valBool True)
  (ConnOr,  ValBool False) -> continueBackward (termValue p)
  (ConnImplies, ValBool b) -> continueBackward (ValTerm (TConn ConnImplies p (boolTerm b)))
  _ | Just q <- unknownTerm val -> do
        noteTerm q
        continueBackward (ValTerm (TConn conn p q))
  _ -> typeMismatch [val] ("an operand of " <> connectiveName conn) $
    "expected a BOOLEAN but found: " <> prettyLayout val <> " when evaluating " <> connectiveName conn

-- | @TRUE@ or @FALSE@ as a term.
boolTerm :: Bool -> Term
boolTerm b = TCon (if b then TypeCheck.trueRef else TypeCheck.falseRef) []

-- | The built-in connective a name stands for, if it is one.
builtinConnective :: Unique -> Maybe Connective
builtinConnective u
  | u == TypeCheck.andUnique     = Just ConnAnd
  | u == TypeCheck.orUnique      = Just ConnOr
  | u == TypeCheck.impliesUnique = Just ConnImplies
  | u == TypeCheck.notUnique     = Just ConnNot
  | otherwise                    = Nothing

-- | A connective's operands, if the call has the connective's arity.
connectiveOperands :: Connective -> [Expr Resolved] -> Maybe (Expr Resolved, Maybe (Expr Resolved))
connectiveOperands ConnNot [e]      = Just (e, Nothing)
connectiveOperands ConnNot _        = Nothing
connectiveOperands _       [e1, e2] = Just (e1, Just e2)
connectiveOperands _       _        = Nothing

connectiveName :: Connective -> Text
connectiveName = \ case
  ConnAnd     -> "AND"
  ConnOr      -> "OR"
  ConnImplies -> "IMPLIES"
  ConnNot     -> "NOT"

----------------------------------------------------------------------------
-- JSON to Environment conversion for batch processing
----------------------------------------------------------------------------

-- | Write JSON values into existing References in the environment.
-- This should be called after preAllocate has created References for ASSUME'd variables.
-- The function looks up ASSUME'd variables by name from EntityInfo,
-- finds their References in the provided environment, and writes JSON values into them.
writeJSONToReferences :: Aeson.Value -> Environment -> Machine ()
writeJSONToReferences json env = case json of
  Aeson.Object obj -> do
    entityInfo <- getEntityInfo
    let assumedVars =
          [ (u, n, ty)
          | (u, (n, TypeCheck.KnownTerm ty Assumed)) <- Map.toList entityInfo
          ]
    forM_ assumedVars $ \(unique, name, ty) -> do
      let key = nameToText (TypeCheck.getName name)
      case KeyMap.lookup (Key.fromText key) obj of
        Nothing -> pure ()  -- No JSON value for this variable
        Just val -> do
          -- Look up the existing Reference for this variable
          case Map.lookup unique env of
            Nothing -> pure ()  -- No Reference found (shouldn't happen after preAllocate)
            Just existingRef -> do
              -- Convert JSON to WHNF and write into the existing Reference.
              -- NOTE (T6): deliberately a plain WHNF — externally injected
              -- batch input is a per-run constant, not a force result.
              -- the values a caller writes into the module's ASSUMEs are
              -- its request, each its own root, named by the input
              whnf <- jsonValueToWHNFTyped (MkDecodeAt (prettyLayout ty) [key] True) val ty
              updateThunkToWHNF existingRef whnf
  _ -> pure ()
