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
, ContractMemo (..)
, emptyContractMemo
, clearedMemo
, resetContractMemo
, appliedHash
-- * What the evaluator does to two numbers for the arithmetic operators,
-- which the key of an expression not yet evaluated is worked out with too.
, arithmetic
, Stack (..)
, emptyStack
, runEval
, tryEval
, traceEval
, tellDeonticStep
, raiseException
, withPoppedFrame
, newUnique
, getTemporalContext
, putTemporalContext
, getEvalTime
, getModuleUri
, getSafeMode
, getAnswerInJust
-- * The string parsers TODATE, TOTIME and TODATETIME use, for callers that must
-- agree with them (jl4-service names the input one of them refused).
, parseDateText
, parseTimeText
, parseDatetimeText
, givenDatetime
-- * The string readers JSONDECODE reads a DATE and a TIME with, for callers
-- that must read what it reads (jl4-service's direct path). A DATETIME it reads
-- as TODATETIME does.
, jsonDateText
, jsonTimeText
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
, pattern ValFulfilled
-- * Constants exposed for the eager evaluator
, builtinBinOps
, writeJSONToReferences
)
where

import Base
import qualified Base.DList as DList
import qualified Base.Text as Text
import qualified Base.Map as Map
import qualified Base.Set as Set
import Control.Concurrent
import System.Environment (lookupEnv)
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
import Control.Applicative ((<|>))
import Data.Time.LocalTime (TimeOfDay(..), LocalTime(..), timeToTimeOfDay, timeOfDayToTime)
import qualified Data.Time.Format as TimeFormat
import qualified Data.Time.Zones as TZ
import qualified Data.Time.Zones.All as TZAll
import L4.Annotation
import L4.Evaluate.Operators
import L4.Evaluate.ValueLazy
import L4.TemporalContext (TemporalContext (..))
import L4.Parser.SrcSpan (SrcRange)
import L4.Print hiding (tryLoadTZ, tryLoadTZPure, formatDateTimeIso)
import L4.Syntax
import qualified L4.TypeCheck as TypeCheck
import L4.TypeCheck.Environment.TH (builtinUri)
import L4.TypeCheck.Types (EntityInfo)
import L4.EvaluateLazy.ContractFrame
import L4.EvaluateLazy.DeonticStep hiding (Branch)
import L4.EvaluateLazy.Exceptions
import L4.EvaluateLazy.Trace (EvalTrace, EvalTraceAction (..))
import L4.TypeSynonym (substituteTypeParams)
import L4.TypeCheck.Unify (synonymExpansionFuel)
import L4.TracePolicy (TracePolicy)
import qualified L4.TracePolicy as TracePolicy
import L4.Utils.Calendar (calendarDay, formatDateIso, formatDateParts)
import L4.Utils.Ratio
import Text.Read (readMaybe)
import qualified Data.IntMap.Strict as IntMap
import System.Mem.StableName (StableName, makeStableName, hashStableName)
import System.IO.Unsafe (unsafePerformIO)
import Control.Exception (SomeException, catch)
import qualified Control.Exception

data Frame =
    BinOp1 BinOp {- -} (Expr Resolved) Environment
  | BinOp2 BinOp WHNF {- -}
  | Post1 {- -} (Expr Resolved) (Expr Resolved) Environment
  | Post2 WHNF {- -} (Expr Resolved) Environment
  | Post3 WHNF WHNF {- -}
  | App1 {- -} [Reference] (Maybe (Type' Resolved)) -- Added type for type-directed builtins
  | IfThenElse1 {- -} (Expr Resolved) (Expr Resolved) Environment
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
    -- an @EXACTLY e@ sub-pattern evaluates @e@, and so does a name that refers
    -- to something (R1 of @specs\/todo\/PATTERN-REFERENCE-RULE-SPEC.md@), and
    -- each must do so where the pattern was written, not where the previous
    -- sub-pattern's bindings live. 'PatCons0'\/'PatCons1' already carry the
    -- ambient environment this way; 'PatApp1' did not, which is why
    -- @Pay (EXACTLY t) (EXACTLY theLandlord)@ reported @theLandlord is not in
    -- scope@ while @Pay (EXACTLY theLandlord) payee@ worked.
  | EqConstructor1 {- -} Reference [(Reference, Reference)]
  | EqConstructor2 WHNF {- -} [(Reference, Reference)]
  | EqConstructor3 {- -} [(Reference, Reference)]
  | UnaryBuiltin0 UnaryBuiltinFun (Maybe (Type' Resolved)) -- Added type for type-directed decoding
  | BinBuiltin1 BinOp Reference
  | BinBuiltin2 BinOp WHNF
  -- Ternary builtin frames: accumulate evaluated args
  | TernaryBuiltin1 TernaryBuiltinFun Reference Reference  -- evaluating 1st arg, has refs to 2nd and 3rd
  | TernaryBuiltin2 TernaryBuiltinFun WHNF Reference       -- has 1st arg value, evaluating 2nd, has ref to 3rd
  | TernaryBuiltin3 TernaryBuiltinFun WHNF WHNF            -- has 1st and 2nd arg values, evaluating 3rd
  | UpdateThunk !Bool Reference -- whether the thunk is a RAND or ROR operand ('awaitsOperand'), the thunk
  | ContractFrame ContractFrame
  | ConcatFrame [WHNF] {- -} [Expr Resolved] Environment -- accumulated values, remaining exprs, env
  | AsStringFrame -- AsString frame
  | ToStringDate1 Reference Reference -- evaluating DATE day, have month & year refs
  | ToStringDate2 Rational Reference  -- have day, evaluating month, have year ref
  | ToStringDate3 Rational Rational   -- have day & month, evaluating year
  | JsonEncodeListFrame [Text] {- -} Reference Bool -- accumulated JSON strings, tail reference, expecting_tail (True = next value is tail, False = next value is element)
  | JsonEncodeNestedFrame [Text] {- -} Reference -- accumulated JSON strings, tail reference (waiting for element encoding to complete)
  | JsonEncodeConstructorFrame [(Text, Text)] Text [(Text, Reference)] -- accumulated (fieldName, encodedJson) pairs, current field name, remaining (fieldName, fieldRef) pairs to encode
  | JsonEncodeEvent1 {- -} Reference Reference Reference -- party, action and time of an event; waiting for the party
  | JsonEncodeEvent2 Reference {- -} Reference Reference -- the same; waiting for the action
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

data EvalState =
  MkEvalState
    { moduleUri  :: !NormalizedUri
    , stack      :: !(IORef Stack)
    , supply     :: !(IORef Int)   -- used for uniques and addresses
    , evalTrace  :: !(Maybe (IORef (DList EvalTraceAction)))
    , deonticLog :: !(Maybe DeonticLog)
      -- ^ the deontic step log, when one is being captured; 'Nothing' otherwise
      -- (see "L4.EvaluateLazy.DeonticStep")
    , entityInfo :: !EntityInfo    -- type information for constructors/records
    , evalTime   :: !UTCTime
    , temporalContext :: !(IORef TemporalContext)
    , tracePolicy :: !TracePolicy  -- controls trace collection and output
    , safeMode   :: !Bool          -- when True, HTTP operations return errors
    , answerInJust :: !Bool        -- see 'L4.EvaluateLazy.EvalConfig'
    , maxFrameDepth :: !Int        -- see 'maximumFrameDepth'
    , maxObligations :: !Int       -- see 'maximumObligations'
    , tracePostprocessor :: [EvalTraceAction] -> EvalTrace  -- see 'L4.EvaluateLazy.EvalConfig'
    , memoOperands :: !Bool        -- see 'L4.EvaluateLazy.EvalConfig'
    , reofferedEvents :: !(IORef (Map Address Reoffered))
      -- ^ the EVENT copies an expiring obligation has re-offered to its
      -- HENCE/LEST continuation in a STALLED hand-off, each keyed by its
      -- store address and carrying its 'Reoffered' mark: the deadline no
      -- continuation since has passed, and how many hand-offs in a row failed
      -- to pass it (see the Contract5 expiry NOTE in 'backwardContractFrame').
      -- An entry goes when its copy can no longer be read ('markReoffered'). The
      -- mark never withholds an event from a layer; it only lets the
      -- machine refuse a chain whose deadlines have stopped advancing,
      -- loudly, instead of walking it forever.
    , contractMemo :: !(IORef ContractMemo)
      -- ^ the results of RAND and ROR operands already applied to a clock and
      -- events, by 'AppliedKey' (see 'applyOperand'). Emptied at each
      -- directive and whenever the temporal context changes.
    }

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

-- | The historical name of the evaluation monad; the machine code below is
-- written against this alias.
type Machine = Eval

runEval :: EvalState -> Eval a -> IO a
runEval s (MkEval f) = f s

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
    Just tr -> liftIO (modifyIORef' tr (`DList.snoc` ta))

-- | Throw an evaluation exception: unwind the stack frame by frame (so an
-- active trace records the pops, mirroring the historical behaviour) and
-- then throw an IO exception.
raiseException :: EvalException -> Eval a
raiseException e = do
  traceEval (Exit (Left e))
  withPoppedFrame \ case
    Nothing -> liftIO (Control.Exception.throwIO e)
    Just f -> do
      unwindThunk f
      raiseException e

-- | An exception aborted the force that this frame belongs to. If it is an
-- 'UpdateThunk' frame, take the thunk's blackhole mark back, so that a later
-- force of the thunk evaluates it again, and raises again.
--
-- Without this the aborted force leaves the mark behind, and every later force
-- of the same thunk, in the same file or on the same deployment, is reported as
-- an infinite loop: a definition that raised, used by a second directive, said
-- @Infinite loop detected@ instead of what it raised.
--
-- A genuine loop is still found: the mark is only given back as the exception
-- unwinds, and a loop forces the thunk again while its mark is still there.
--
-- Only 'UpdateThunk' has state to give back on this branch, so the other frames
-- are matched by a wildcard here; unstable's @unwindFrame@ also restores the
-- temporal context and the acting party, and lists every frame (unstable only).
unwindThunk :: Frame -> Eval ()
unwindThunk = \ case
  UpdateThunk _ rf -> pokeThunk rf \tid -> \ case
    Unevaluated tids e env -> (Unevaluated (Set.delete tid tids) e env, ())
    thunk                  -> (thunk, ())
  _ -> pure ()

internalException :: InternalEvalException -> Eval a
internalException = raiseException . InternalEvalException

userException :: UserEvalException -> Eval a
userException = raiseException . UserEvalException

stuckOnAssumed :: Resolved -> Eval a
stuckOnAssumed assumedResolved = userException (Stuck assumedResolved)

-- | REFUSE: stop evaluation with the author's reason.
--
-- UNCATCHABLE, and that is the point. 'tryEval' is the only @try@ over an
-- 'EvalException' inside the machine, and it is used only at the directive
-- boundary ('L4.EvaluateLazy.nfDirective'); the module driver's own @try@
-- sits outside every directive. There is no user-facing catch construct, so
-- nothing between a 'Refuse' and the directive that demanded it can observe
-- the refusal or turn it into a value: not a CONSIDER arm, not a boolean
-- connective, not a WHERE\/LET binding. THIS IS AN INVARIANT, not an accident
-- of the code: a static refusal analysis is only sound while it holds.
-- Anything that adds a second @try@ (a TRY\/RECOVER construct, a
-- service-level resume) breaks it.
refuseWith :: Refusal -> Eval a
refuseWith = raiseException . RefusalException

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

-- | Pops a stack frame (if any are left) and calls the continuation on it.
withPoppedFrame :: (Maybe Frame -> Eval a) -> Eval a
withPoppedFrame k = do
  traceEval Pop
  stackRef <- asks (.stack)
  s <- liftIO (readIORef stackRef)
  case s.frames of
    []       -> k Nothing
    (f : fs) -> do
      liftIO (writeIORef stackRef (MkStack (s.size - 1) fs))
      k (Just f)
{-# INLINE withPoppedFrame #-}

getEvalTime :: Eval UTCTime
getEvalTime = asks (.evalTime)

getTracePolicy :: Eval TracePolicy
getTracePolicy = asks (.tracePolicy)

getSafeMode :: Eval Bool
getSafeMode = asks (.safeMode)

getAnswerInJust :: Eval Bool
getAnswerInJust = asks (.answerInJust)

getEntityInfo :: Eval EntityInfo
getEntityInfo = asks (.entityInfo)

-----------------------------------------------------------------------------
-- The deontic step log.
--
-- Modelled on 'traceEval': an optional IORef in the reader environment,
-- newest-last. Every call site goes through 'whenDeonticLog', so with the log
-- off the machine computes nothing for it; what it does do is carry a
-- 'NormKey' through the contract frames, which with the log off is a constant
-- that nothing reads. The types are in "L4.EvaluateLazy.DeonticStep".
-----------------------------------------------------------------------------

-- | Run a log-side action only when the log is on. The action receives the
-- log so it can also bump the counters the key needs.
whenDeonticLog :: (DeonticLog -> Eval ()) -> Eval ()
whenDeonticLog k = asks (.deonticLog) >>= maybe (pure ()) k

-- | Append a step to the log, if there is one. The write; the read is
-- 'L4.EvaluateLazy.captureDeonticSteps'.
tellDeonticStep :: DeonticStep -> Eval ()
tellDeonticStep step = whenDeonticLog \ l -> liftIO (modifyIORef' l.dlSteps (`DList.snoc` step))

-- | Increment a per-key counter and return the new count (from 1).
bumpCounter :: Ord k => IORef (Map k Int) -> k -> IO Int
bumpCounter counter k = atomicModifyIORef' counter \ m ->
  let n = Map.findWithDefault 0 k m + 1 in (Map.insert k n m, n)

-- | Read a reference WITHOUT forcing it. The log must never change what the
-- machine evaluates, so anything it reports about an unforced thunk is
-- 'Nothing'.
peekWHNF :: Reference -> Eval (Maybe WHNF)
peekWHNF rf = liftIO (readIORef rf.pointer) >>= pure . \ case
  WHNF v         -> Just v
  Unevaluated {} -> Nothing

-- | The contract clock held in a reference, if it has been forced.
peekClock :: Reference -> Eval (Maybe Rational)
peekClock rf = peekWHNF rf >>= pure . \ case
  Just (ValNumber t) -> Just t
  _                  -> Nothing

-- | NOTE [The entry of an obligation]
--
-- An obligation is entered at the clock it is applied at. A deadline that has
-- already passed by then (a negative @WITHIN@) is missed at the entry, not
-- before the obligation existed, and the failure, and the rule that follows a
-- @LEST@, count from there: the failure took effect at the later of the
-- deadline and the entry, whichever events come first. An event stamped before
-- the entry moves the clock the obligation counts its deadline from back to its
-- own stamp, but it does not move the entry.
--
-- So the entry is kept apart from that clock. The first event an obligation
-- sees binds it in the obligation's environment under 'entryUnique'. When the
-- events run out, the residual keeps it there, and a call of EVALTRACE that
-- goes on with the residual reads it back, so a stepped run counts from the
-- same entry as one run. An obligation that has seen no event keeps none: it is
-- entered at the clock of the call that applies it. A continuation after
-- @HENCE@ or @LEST@ is a new obligation, entered at the clock it is handed, and
-- ignores the entry of the one before it, which its environment still holds,
-- because it has no deadline worked out yet.
entryUnique :: Unique
entryUnique = MkUnique 'l' 7 (toNormalizedUri (Uri "jl4:entry"))

-- | A forced value read through to normal form WITHOUT forcing anything:
-- every reference under it is peeked, and the answer is 'Nothing' as soon as
-- one is still a thunk. This is what lets the log carry a party in the form
-- the list compares bearers by ('peekName') while keeping to the rule that it
-- never changes what the machine evaluates. The depth cutoff keeps a cyclic
-- value from looping.
peekWholeNF :: WHNF -> Eval (Maybe (Value NF))
peekWholeNF = go maximumStackSize
  where
    go d v
      | d < 0     = pure Nothing
      | otherwise = sequenceA <$> traverse (field d) v
    field d rf = peekWHNF rf >>= \ case
      Nothing -> pure Nothing
      Just w  -> fmap MkNF <$> go (d - 1) w

-- | The party as "L4.Lts.Marking" renders a live norm's bearer: the
-- 'prettyLayout' of its @Value NF@, so that a step's 'nkBearerName' and a
-- live norm's @lnBearer@ compare by equality. 'Nothing' unless every field
-- has been forced; see 'peekWholeNF'.
peekName :: WHNF -> Eval (Maybe Text)
peekName v = fmap prettyLayout <$> peekWholeNF v

-- | A party as the log keys it: a string is its own key, anything else is its
-- pretty layout.
partyKeyWHNF :: WHNF -> Text
partyKeyWHNF = \ case
  ValString t -> t
  v           -> prettyLayout v

-- | The event key for a scrutiny, from the pieces the frame holds. The stamp
-- is always in hand (it is what the deadline was compared with); the party is
-- passed when the frame holds it forced, and is then keyed as 'partyKeyWHNF'
-- keys it and, if its fields are forced too, named as the list names it.
eventKeyAt :: Rational -> Maybe WHNF -> Reference -> Eval EventKey
eventKeyAt stamp mParty actRef = do
  action <- fmap prettyLayout <$> peekWHNF actRef
  name <- maybe (pure Nothing) peekName mParty
  pure MkEventKey
    { ekStamp = stamp, ekParty = partyKeyWHNF <$> mParty, ekPartyName = name, ekAction = action }

-- | The key an obligation is armed with when it meets its event stream (the
-- @App1@ arm below). With the log off this is a constant nothing reads; with
-- it on, the site's activation counter is bumped.
armNormKey :: Environment -> MaybeEvaluated -> RAction Resolved -> Eval NormKey
armNormKey env party act = asks (.deonticLog) >>= \ case
  Nothing -> pure inertNormKey
  Just l  -> do
    let site = rangeOf act
    n <- liftIO (bumpCounter l.dlActivations site)
    -- the party as a value, when it is one already: a party that arrived as a
    -- value, or one written as a constructor that takes nothing, which the
    -- environment holds evaluated. Anything else is not looked into: the
    -- party's value is first learned at Contract8 ('naming'), and until then
    -- it is the party as written
    known <- either (peekConstant env) (pure . Just) party
    -- the name is read off a known value only where its fields have been
    -- forced; a constructor that takes nothing has none
    name <- maybe (pure Nothing) peekName known
    pure MkNormKey
      { nkSite = site
      , nkActivation = n
      , nkBearer = partyKeyWHNF <$> known
      , nkBearerName = name
      -- the party as written: syntax, so rendering it forces nothing. A party
      -- that is known as a value has no use for it, since its bearer is known
      , nkBearerSource = case (known, party) of
          (Nothing, Left written) -> Just (prettyLayout written)
          _                       -> Nothing
      , nkModal = act.modal
      }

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

-- | The key every frame carries while the log is off. Nothing reads it.
inertNormKey :: NormKey
inertNormKey = MkNormKey
  { nkSite = Nothing, nkActivation = 0, nkBearer = Nothing, nkBearerName = Nothing
  , nkBearerSource = Nothing, nkModal = DMust }

-- | Refresh a key's bearer once the machine has forced the party to WHNF; a
-- no-op with the log off.
bearing :: WHNF -> NormKey -> Eval NormKey
bearing v k = asks (.deonticLog) >>= \ case
  Nothing -> pure k
  Just _  -> pure k {nkBearer = Just (partyKeyWHNF v)}

-- | Refresh a key's bearer AND its comparable name, at a site where the
-- machine has (or may have) forced the party's fields: after the party
-- equality, and on the expiry path. The name is peeked, never forced, and a
-- name already known is kept if this peek finds a thunk. A no-op with the log
-- off.
naming :: WHNF -> NormKey -> Eval NormKey
naming v k = asks (.deonticLog) >>= \ case
  Nothing -> pure k
  Just _  -> do
    name <- peekName v
    pure k {nkBearer = Just (partyKeyWHNF v), nkBearerName = name `mplus` k.nkBearerName}

-- | A step an obligation took.
plainStep :: Maybe Rational -> Maybe EventKey -> Scrutiny -> NormKey -> StepOutcome -> DeonticStep
plainStep clock ev scrutiny norm outcome = MkDeonticStep
  { dsClock = clock, dsEvent = ev, dsScrutiny = scrutiny, dsNorm = Just norm, dsOutcome = outcome }

-- | A step no obligation took and no event caused: a compound's reduction, or
-- a declared breach.
terminalStep :: StepOutcome -> DeonticStep
terminalStep outcome = MkDeonticStep
  { dsClock = Nothing, dsEvent = Nothing, dsScrutiny = NoEvent, dsNorm = Nothing, dsOutcome = outcome }

-- | An 'RBinOp1'\/'RBinOp2' reduction, logged as a 'Joined' step. The
-- compound is not an obligation, so the step carries no key.
joinedStep :: RBinOp -> JoinResult -> Maybe Side -> Bool -> Eval ()
joinedStep op result winner tieBreak = tellDeonticStep $ terminalStep $
  Joined connective MkJoinNote {jnResult = result, jnWinner = winner, jnTieBreak = tieBreak}
  where
    connective = case op of
      ValRAnd -> ConnAnd
      ValROr  -> ConnOr

-- | The party a breach names, and the failure it names, as far as they have
-- been forced: the key and, if the fields are forced too, the name the list
-- compares bearers by. All peeked, never forced.
breachSummary :: ReasonForBreach Reference -> Eval BreachSummary
breachSummary = \ case
  DeadlineMissed _ _ stamp partyR act deadline _ -> do
    (party, name) <- blameOf partyR
    pure MkBreachSummary
      { bsBlame = party, bsBlameName = name, bsStamp = Just stamp, bsDeadline = Just deadline
      , bsFailures = [MissedSummary party (prettyLayout act) deadline], bsAnchor = 0 }
  ExplicitBreach mParty mReason _ -> do
    (party, name) <- maybe (pure (Nothing, Nothing)) blameOf mParty
    -- whether BY named anyone is known without forcing; who, only if forced
    let who = maybe NobodyNamed (const (PartyNamed party)) mParty
    why <- maybe (pure Nothing) peekReason mReason
    pure MkBreachSummary
      { bsBlame = party, bsBlameName = name, bsStamp = Nothing, bsDeadline = Nothing
      , bsFailures = [DeclaredSummary who why], bsAnchor = 0 }
  where
    blameOf rf = peekWHNF rf >>= \ case
      Nothing -> pure (Nothing, Nothing)
      Just v  -> (\ name -> (Just (partyKeyWHNF v), name)) <$> peekName v
    peekReason rf = peekWHNF rf >>= pure . \ case
      Just (ValString t) -> Just t
      _                  -> Nothing

getModuleUri :: Eval NormalizedUri
getModuleUri = asks (.moduleUri)

getTemporalContext :: Eval TemporalContext
getTemporalContext = do
  r <- asks (.temporalContext)
  liftIO (readIORef r)

putTemporalContext :: TemporalContext -> Eval ()
putTemporalContext ctx = do
  r <- asks (.temporalContext)
  liftIO (writeIORef r ctx)
  -- a rule that reads the clock or the timezone could answer differently now
  resetContractMemo

-- | Record that an EVENT value (identified by its store address) has been
-- re-offered to a HENCE/LEST continuation in a stalled hand-off, with its
-- 'Reoffered' mark. See the Contract5 expiry NOTE in 'backwardContractFrame'.
--
-- The mark is dropped when the copy can no longer be read, so a long walk keeps
-- only the marks of copies still in use. It is not dropped when a layer reads
-- it: both operands of a RAND or ROR read the same copy, and the right one,
-- reading after the left, would then restart its count at every layer.
markReoffered :: Reference -> Reoffered -> Eval ()
markReoffered rf mark = do
  r <- asks (.reofferedEvents)
  let address = rf.address
  liftIO do
    atomicModifyIORef' r (\ m -> (Map.insert address mark m, ()))
    void (mkWeakIORef rf.pointer (atomicModifyIORef' r (\ m -> (Map.delete address m, ()))))

-- | Is this EVENT value a re-offered copy, and if so what is its mark?
-- (see 'markReoffered')
isReoffered :: Reference -> Eval (Maybe Reoffered)
isReoffered rf = do
  r <- asks (.reofferedEvents)
  liftIO (Map.lookup rf.address <$> readIORef r)

-- | Allocate an EVENT copy re-offered to a HENCE\/LEST continuation, whether
-- or not the hand-off stalled, so that a declared breach the continuation
-- reaches can name it as the event that revealed the miss
-- ('revealingEvent'). Such a copy, and only such a copy, is given a NEGATIVE
-- address: 'newAddress' counts up from 0, and this takes the same count
-- below zero, so addresses stay distinct and 'isRevealing' reads the fact
-- off the address.
--
-- NOTE [Revealing events are not part of the memo key]
--
-- Whether an event is a revealing copy is not recorded anywhere: there is no
-- registry to keep, and nothing to drop when a copy can no longer be read. A
-- registry of every copy, each entry dropped by a weak pointer when its copy
-- died, took the walk of an event a million windows late from 0.26 s and
-- 45 MB to 0.69 s and 63 MB; with negative addresses it takes 0.27 s and
-- 45 MB (2026-11-19, best of three, @l4 run@ of
-- @MUST tick WITHIN 1 LEST x@ with the event at 1000000.5).
--
-- The memo of NOTE [Applying RAND and ROR operands once] keys an operand's
-- events by what can be seen of them ('eventListKey''), and that includes a
-- STALLED copy's 'Reoffered' mark but not the address of the event itself.
-- That is sound because nothing a keyed application returns depends on
-- whether the head of its incoming events is a revealing copy. The one reader
-- is the @App1@ frame's 'ValBreached' arm, reached by a breach VALUE applied
-- to events, and a breach is never keyed: only a rule written as a
-- 'Regulative' is ('memoKey'). An obligation never hands its incoming head on
-- unchanged: it performs it, passes over it to the rest of the stream, or
-- re-offers a FRESH copy of it, allocated here. And a copy only ever sits at
-- the head of the fresh list made for it, so the rest of any stream holds no
-- revealing copy. Keeping it out of the key keeps two applications that
-- differ only in it sharing one result.
allocateRevealing :: WHNF -> Eval Reference
allocateRevealing whnf = do
  i <- nextSupply
  u <- asks (.moduleUri)
  pointer <- liftIO (newIORef (WHNF whnf))
  pure (MkReference (MkAddress u (-1 - i)) pointer)

-- | Is this EVENT value a copy re-offered to a continuation? (see
-- 'allocateRevealing')
isRevealing :: Reference -> Bool
isRevealing rf = case rf.address of
  MkAddress _ i -> i < 0

-- | The memo behind 'applyOperand': applications of RAND and ROR operands
-- already evaluated, and the names each rule's syntax uses. Each map is keyed
-- by a hash, and holds every entry with that hash with its whole key.
data ContractMemo = MkContractMemo
  { applied   :: !(IntMap.IntMap [(AppliedKey, WHNF)])
  , ruleNamesOf :: !(IntMap.IntMap [(RuleSyntax, [Unique])])
  , residuals :: !(IntMap.IntMap [((Bool, [StableName WHNF]), WHNF)])
    -- ^ residual compounds by operator and operand objects ('internResidual')
  , referenceKeys :: !(Map Address ValueKey)
    -- ^ the key each reference was first given ('referenceKey')
  , objectKeys :: !(IntMap.IntMap [(StableName WHNF, ValueKey)])
    -- ^ the key of a reference already seen holding each value object
  , ruleNameKeys :: !(IntMap.IntMap [(RuleSyntax, [(Unique, ValueKey)])])
    -- ^ the last 'ruleNames' worked out for each rule, shared by every key
    -- that has the same
  , eventsKeys :: !(Map Address EventsKey)
    -- ^ the key each list of events was first given ('eventListKey')
  , primedArgs :: ![Reference]
    -- ^ the arguments of the call that 'keyOperandArguments' keyed last, which
    -- the operand that call returns is applied with ('memoKey', which takes
    -- them). They stay set when that operand is not an obligation, as when the
    -- call returns a @RAND@ or an @ROR@, and the next 'memoKey' then reads them.
    -- That is harmless: they only decide which names get a second key, which is
    -- the key of the value the name denotes, and equal keys of values mean equal
    -- values, so a name has at worst one key too few, as when it was not keyed
    -- before the rule read it, or one too many, which is also a key of its value.
  , shapes :: !(Map ShapeNode Int)
    -- ^ the number each shape of an expression was given ('KShape')
  , shapeCount :: !Int
    -- ^ the numbers given so far. A reset of the memo keeps it, so that a key
    -- made before the reset, which a frame may still hold, never meets a
    -- different shape that took its number afterwards.
  }

emptyContractMemo :: ContractMemo
emptyContractMemo = MkContractMemo IntMap.empty IntMap.empty IntMap.empty Map.empty IntMap.empty IntMap.empty Map.empty [] Map.empty 0

-- | The memo with everything dropped but the count of shapes numbered so far.
clearedMemo :: ContractMemo -> ContractMemo
clearedMemo m = emptyContractMemo { shapeCount = m.shapeCount }

resetContractMemo :: Eval ()
resetContractMemo = do
  r <- asks (.contractMemo)
  liftIO (atomicModifyIORef' r \ m -> (clearedMemo m, ()))

-- | NOTE [Applying RAND and ROR operands once]
--
-- Every operand of a RAND or ROR is applied to the clock and the events of
-- the compound. When two operands, at whatever depth, are the same rule
-- applied to the same clock and events, they reach the same result, because
-- evaluation is pure; so the second is answered from the memo instead of
-- being evaluated again.
--
-- This is what keeps a rule that names itself, or two rules that name each
-- other, under a RAND or ROR from costing twice as much at every window: @x@
-- and @y@, each @WITHIN 1 LEST (x RAND y)@, start @x@ and @y@ again at every
-- window an event is past, once from @x@'s @LEST@ and once from @y@'s, so the
-- applications double at each window although only two of them, @x@ and @y@
-- from that window's deadline, are different. 'sameRule' catches only the case
-- where both operands are written as the same name; the memo also catches the
-- same rule reached through a second name for it, through a parameter, and from
-- two or more rules that name each other, when the argument they pass on is
-- a form that NOTE [Keying an expression by its shape] in 'referenceKey' reads
-- (a number, a date, a record, a call, an @IF@, a @CONSIDER@ and others). An
-- argument in any other form, or nested more than 'maximumShapeDepth' levels or
-- made of more than 'maximumShapeNodes' nodes, is keyed by its reference and
-- evaluated again, unless it is a number, a text or data and every rule that
-- uses it has evaluated it and, for data, every part of it that the rules write
-- in different shapes or that the shape cannot read: NOTE [Keying an operand's
-- arguments before its rule reads them].
--
-- A rule that reads its argument first, as an end-of-term guard does, and a rule
-- that does not are joined, when they write the argument they pass on the same
-- way in both and in a form the shape reads, by keying the arguments of the call
-- that applies them twice: NOTE [Keying an operand's arguments before its rule
-- reads them]. A contractor's @monthly report@ and a
-- client's @monthly confirmation@, each @WITHIN 30@ and each continuing with
-- @LEST (monthly report (the period after period) RAND monthly confirmation
-- (the period after period))@, where @period@ is a record of a month and a year,
-- @the period after@ is a function that returns the next one, and only the
-- report checks the end of the term, are applied once at each window. Keyed
-- only once the report had read it, the report's argument was a record and the
-- confirmation's the call that makes it, and one late report left the
-- confirmation listed 2,048 times at 12 months late. The cases that this does not
-- join, and the numbers, are in specs/as-built/eval-breach.md.
--
-- The key ('AppliedKey') is the rule's syntax node by identity, what every
-- name the rule uses denotes, the clock, and the events, each compared only
-- by what can be seen without evaluating anything. Only a rule written as a
-- 'Regulative' and not yet advanced by an event is keyed; a compound operand
-- is evaluated as before, and its own operands are keyed.
--
-- The memo is consulted only at an operand, never at the hand-off from a
-- rule to its @HENCE@ or @LEST@. A hand-off is a tail call, and a chain of
-- them, an event a million windows late, keeps the stack flat; recording a
-- result there would need a frame per window. An operand already holds a
-- frame for its RAND or ROR, and the key rides in that frame
-- ('RBinOp1'/'RBinOp2'), so the memo adds no frame.
--
-- What it does not change: the result. An application answered from the memo
-- returns the very value the first one did. What it does change: a trace
-- (#EVALTRACE) shows that operand returning at once, without the steps the
-- first application took, and the deontic step log has no steps for it.
memoKey :: WHNF -> [Reference] -> Eval [AppliedKey]
memoKey (ValObligation env (Left party) act (Left due) followup lest) [time, events] = do
  memoR <- asks (.contractMemo)
  reofferedR <- asks (.reofferedEvents)
  liftIO do
    syn <- MkRuleSyntax
      <$> stableName party <*> stableName act <*> stableName due
      <*> stableName followup <*> stableName lest
    let h = ruleSyntaxHash syn
    memo <- readIORef memoR
    names <- case lookup syn =<< IntMap.lookup h memo.ruleNamesOf of
      Just names -> pure names
      Nothing -> do
        let names = Set.toList $ Set.fromList $ map getUnique $
              toList party <> toList act <> foldMap toList due <> toList followup <> foldMap toList lest
        atomicModifyIORef' memoR \ m ->
          (m { ruleNamesOf = IntMap.insertWith (<>) h [(syn, names)] m.ruleNamesOf }, ())
        pure names
    nameKeys0 <- for [ (u, rf) | u <- names, Just rf <- [Map.lookup u env] ] \ (u, rf) ->
      (u,) <$> referenceKey memoR rf
    -- one copy of the list for every key of this rule that has the same one,
    -- which is all of them for a rule that uses no parameter: a walk of a
    -- million windows keeps one list, not a million
    nameKeys <- atomicModifyIORef' memoR \ m ->
      case lookup syn =<< IntMap.lookup h m.ruleNameKeys of
        Just shared | shared == nameKeys0 -> (m, shared)
        _ -> (m { ruleNameKeys = IntMap.insert h [(syn, nameKeys0)] m.ruleNameKeys }, nameKeys0)
    clockKey <- referenceKey memoR time
    eventsKey <- eventListKey memoR reofferedR events
    let byName = MkAppliedKey syn nameKeys clockKey eventsKey
    case memo.primedArgs of
      [] -> pure [byName]
      primed -> do
        atomicModifyIORef' memoR \ m -> (m { primedArgs = [] }, ())
        -- the second key differs from the first only for an argument the rule
        -- has evaluated, so a walk whose rules never read theirs works out none
        let anyEvaluated = \ case
              [] -> pure False
              p : ps -> readIORef p.pointer >>= \ case
                WHNF _ -> pure True
                _ -> anyEvaluated ps
        evaluated <- anyEvaluated primed
        if not evaluated then pure [byName] else do
          let named = [ (u, rf) | u <- names, Just rf <- [Map.lookup u env] ]
          nowKeys <- nowArgumentKeys memoR primed (zip named nameKeys0)
          pure $ byName : [ MkAppliedKey syn nowKeys clockKey eventsKey | nowKeys /= nameKeys0 ]
  where
    stableName :: a -> IO (StableName a)
    stableName x = Control.Exception.evaluate x >>= makeStableName
memoKey _ _ = pure []

-- | The keys of a rule's names with each argument of the call that has been
-- evaluated, and is a number, a text or data, keyed by what it is now
-- ('evaluatedKey') in place of the key it was given before the rule read it,
-- which 'referenceKey' keeps. Any other name keeps its key. See NOTE [Keying an
-- operand's arguments before its rule reads them].
nowArgumentKeys :: IORef ContractMemo -> [Reference] -> [((Unique, Reference), (Unique, ValueKey))] -> IO [(Unique, ValueKey)]
nowArgumentKeys memoR primed = traverse \ ((u, rf), (_, before)) ->
  if any (\ p -> p.address == rf.address) primed
    then readIORef rf.pointer >>= \ case
      WHNF (ValNumber n) -> pure (u, KNumber n)
      WHNF (ValString t) -> pure (u, KString t)
      WHNF v | dataValue v -> (u,) <$> evaluatedKey memoR rf
      _ -> pure (u, before)
    else pure (u, before)
  where
    -- the values that 'referenceKey' keys by what they are made of
    dataValue = \ case
      ValNil -> True
      ValConstructor {} -> True
      ValUnappliedConstructor {} -> True
      ValCons {} -> True
      ValDate {} -> True
      ValTime {} -> True
      ValDateTime {} -> True
      _ -> False
{-# NOINLINE nowArgumentKeys #-}

ruleSyntaxHash :: RuleSyntax -> Int
ruleSyntaxHash (MkRuleSyntax a b _ d _) = hashStableName a * 7919 + hashStableName b * 31 + hashStableName d

-- | The bucket of the memo an application is kept in. It reads everything the
-- key does, the rule's syntax, what each name it uses denotes, the clock and
-- the events, so that the applications of one rule at one clock that differ
-- only in an argument or in the events do not all land in one bucket, which a
-- lookup would scan one by one. Keys that are equal hash alike.
appliedHash :: AppliedKey -> Int
appliedHash k =
  ((ruleSyntaxHash k.ruleSyntax * 1000003 + hashValueKey k.clock) * 31
    + foldl' (\ acc (_, v) -> acc * 31 + hashValueKey v) 17 k.ruleNames) * 31
    + hashEventsKey k.events

hashValueKey :: ValueKey -> Int
hashValueKey = \ case
  KNumber n -> fromInteger ((numerator n * 31 + denominator n) `mod` 1000003)
  KString t -> Text.foldl' (\ acc c -> acc * 33 + Char.ord c) 5381 t
  KAddress (MkAddress _ i) -> i * 7 + 3
  KShape i -> i * 13 + 11

hashEventsKey :: EventsKey -> Int
hashEventsKey = \ case
  KNoEvents -> 1
  KEvent p a t mark (MkAddress _ i) ->
    ((((hashValueKey p * 31 + hashValueKey a) * 31 + hashValueKey t) * 31
      + maybe 0 (\ (high, stalled) -> fromInteger ((numerator high * 31 + denominator high) `mod` 1000003) * 31 + stalled) mark) * 31)
      + i
  KEventsAt (MkAddress _ i) -> i * 7 + 2

-- | What a reference denotes, without evaluating it ('ValueKey'): a number or
-- a string already evaluated, or a literal not yet evaluated, by its value; a
-- name not yet evaluated by what the name refers to, a few steps deep; a sum,
-- difference, product, quotient or remainder not yet evaluated, by the number
-- it comes to when every operand is a literal or a name that already has a
-- number as its key ('numberOf'), which is how one inside a call or a record
-- is read as well; any other expression not yet evaluated by its shape
-- ('KShape', NOTE [Keying an expression by its shape]); a record, a
-- constructor, a list or a date already evaluated by what it is made of; a
-- function by its body and what the names it captures denote (NOTE [Keying a
-- function]); and anything else by a reference: its own, or that of another
-- reference already seen holding the very same value object.
--
-- A value has one key whether or not it has been evaluated, so that it does not
-- matter whether a rule has read it yet, when what builds it is a literal,
-- arithmetic on numbers that have keys, a constructor applied to such, or a
-- list of such. Anything else has two: a date, which evaluated is a "date"
-- shape and written as a call of the library's @Date@ is a call; a number a
-- function returns, which evaluated is that number and unevaluated is the
-- call; a value that @JSONDECODE@ returns. Two rules applied to the same such
-- value, one that has read it and one that has not, are then two entries
-- where one would do (a date: 2 obligations where 1 would do), unless the
-- reading is the rule's own, in the call that makes it an operand: an
-- application has the key from before the rule reads its arguments and the key
-- after (NOTE [Keying an operand's arguments before its rule reads them]).
--
-- The key of an expression is why a rule that passes @n + 1@, a record built
-- from the previous one, a call or an @IF@ to the next rule is applied once
-- for each value it is applied to: each application of it makes a new thunk
-- for the argument, and a key by the thunk's own reference would differ at
-- every application, so that no application would ever find another in the
-- memo. A rule that reads its argument before the memo keys it, an end-of-term
-- guard on a record's field or on a date, has evaluated that thunk to a new
-- value object by then, which is why such a value is keyed by what it is made
-- of and not by the object.
--
-- The key of a reference not yet evaluated is the first one worked out for
-- it, kept for the rest of the directive. A reference never changes what it
-- denotes, so a key that was true once stays true; and keeping it means the
-- key does not change when the reference is evaluated. Without that, a second name for a rule, or
-- a rule not yet evaluated, would be keyed one way before it is first
-- evaluated and another way after, and the applications on either side of
-- that moment would never meet in the memo.
--
-- Working out a key does not evaluate a thunk: it reads thunks and
-- environments, and does arithmetic on numbers of at most 'maximumNumberBits'
-- bits, so it cannot raise the error an argument would raise, run a call that
-- never ends, fetch what an argument fetches, or work out a number that takes
-- longer than the argument ever would.
--
-- NOTE [Keying an expression by its shape]
--
-- An expression not yet evaluated comes to the same value as another when it
-- is made of the same operations on parts that come to the same values, because
-- evaluation is pure. Its key is therefore a tree: the kind of each expression
-- in it, the constructors and fields it names, and, for each name that its
-- environment binds, the key of what the name denotes, not the name. So the
-- argument @n + 1@ of one rule and of another, or applied where @n@ is bound
-- to two thunks that denote the same value, has one key, which is what lets
-- the applications of two rules to the arguments they compute meet in the
-- memo. A name bound inside the expression (by a @CONSIDER@, a @LET@ or a
-- @WHERE@) is numbered by its place there, not by its unique, for the same
-- reason.
--
-- A tree is kept as a number ('KShape'): each node, with the keys of its parts,
-- is given a number the first time it is seen, so keys compare and hash in one
-- step however deep the expression is, and a key does not grow with the number
-- of windows an argument has been passed through.
--
-- The shape covers the forms an argument is made of: literals, names, calls,
-- the operators, @IF@ and its multi-way form, record construction and
-- projection, lists, @CONSIDER@ with its patterns, @LET@ and @WHERE@ with
-- their declarations (a name a declaration binds, and the parameters of one
-- that takes parameters, are numbered like the names a @CONSIDER@ binds),
-- string concatenation and conversion. Anything else, an expression that
-- fetches, posts or reads the environment, a rule, a function written as an
-- argument, a declaration that assumes a name, is keyed by its reference, as is
-- an expression nested more than 'maximumShapeDepth' deep or made of more than
-- 'maximumShapeNodes' nodes: for those the application is evaluated again, as
-- when there was no memo, unless it is a number, a text or data and every rule
-- that uses it has evaluated it and, for data, every part of it that the rules
-- write in different shapes or that the shape cannot read (NOTE [Keying an
-- operand's arguments before its rule reads them]). A name that neither the
-- environment nor the expression binds cannot be evaluated (the evaluator
-- raises a scope error for it), and the shape tells such names apart by their
-- unique.
--
-- NOTE [Keying a function]
--
-- A function the program declares at the top is one object for the whole run.
-- One that a rule's own @LET@ or @WHERE@ declares is made again at each
-- application of the rule, and an argument that names it, @bump n@, would have
-- a new key at every window if the function were keyed by its object: 32, 128
-- and 512 obligations at 6, 8 and 10 windows, against 2. Its key is what the
-- evaluator reads of it: how many inputs it takes, the shape of its body with
-- the inputs numbered by their places, and, for each name the body uses that
-- the environment it closes over binds, what that name denotes. Two
-- applications of one declaration have one key when what they capture has the
-- same key, so two with different captures (@scale j MEANS j * k@, where @k@
-- is 3 in one and 2 in the other) have two, and so do two that capture a
-- value (a date, a number a function returns, a decoded value) that one has
-- read and the other has not: those have two keys, as 'referenceKey' says.
--
-- A function met again while its own body is being read, which is one that
-- calls itself or is called by one that it calls, is keyed by how many
-- functions out it is, so that its key is finite and the same at every
-- application. Such a key means what it does only inside the function it
-- points at: a thunk or a record that is read in the body of @f@ and names @f@
-- is keyed with a way back to @f@, and read from the body of another function,
-- or from outside, that way back would point at something else. So a key is
-- kept for later requests, for its reference and for the object that
-- reference holds, only when it is closed: every way back met while it was
-- worked out points at a function that the working out began reading
-- ('closedSince'). That tests the ways back met and not those the key holds:
-- one met by an attempt that was given up (a number that 'numberOf' did not
-- come to), or cut away by a budget, counts too, so a key with no way back in
-- it can fail the test. That loses sharing and nothing else. A key that is not
-- closed is the key it has where it was read, and is worked out again where it
-- is read next. A function that is met only in the body of another is kept
-- when its key is closed, which is not the case of one that leads back to the
-- function it was met in, whether it calls that function or names a constant
-- or a record that does: @g@ met in the body of @f@, with @g y MEANS ... c@
-- and @c MEANS f 5@, has a key whose way back points at @f@.
--
-- Within one request a key that is not closed is remembered for the stack of
-- functions being read when it is met, so that it is worked out once for each
-- stack ('Walk'). Under one stack a way back points at the same function
-- wherever it is met, so the key means the same. The place a way back in it
-- pointed at is remembered with it and passed on at every read, so that a key
-- built from it is closed exactly when working it out again would make it
-- closed (the key of @f@, built from the key of a constant that leads back to
-- @f@, is closed). Without the cache, a constant that is a sum of copies of
-- the next, seven levels down, was worked out at every place it was named:
-- 12^6 places at a width of 12, 4.2 s, and 22 s at 16. A cache that did not
-- pass the place on would not be slow but unsound: a key built from a
-- remembered one would test as closed and be kept with a way back to a
-- function it does not contain. A request reads at most 64 functions
-- ('maximumClosureNodes'), so it has at most 64 stacks, and it works out each
-- reference once under each, except a function whose body cannot be read
-- under a stack (past a budget, or in a form the shape does not cover): that
-- is keyed by its address, which is neither remembered nor kept, so it is read
-- again each time it is met, until the 64 functions of the request are spent.
-- That costs time and no verdict. The work of a request is in proportion to
-- the references it reaches.
--
-- Reading functions has budgets of its own, so that a function that names a
-- library does not use up what the records of the same request have: 64
-- functions ('maximumClosureNodes'), and 8,192 nodes between their bodies
-- ('maximumBodyNodes'), each read to a depth of 96 ('maximumBodyDepth'), which
-- is more than an argument gets because a helper may be a long chain of @IF@s.
-- A function past those, one deeper than references are read, and one whose
-- body has a form the shape does not cover (a rule, a @FETCH@) is keyed by its
-- object, as before. A chain of 94 @IF@s is read and one of 95 is not; the
-- second, declared by a rule's own @WHERE@, leaves 32, 128 and 512 obligations
-- at 6, 8 and 10 windows.
--
-- What decides the value of such an expression is what the evaluator reads
-- of it, and the node of each form holds all of that. The evaluator reads the
-- operation (the node's kind); the names (what each denotes, its place, or,
-- for a name the environment does not bind, its unique, which the evaluator
-- would raise a scope error for); and the fields a record is built with, in
-- the order the constructor takes them (a record built with named fields is
-- keyed as built in that order, as the evaluator sorts them and drops the
-- names). Of the annotations of the checker it reads two, found by searching
-- this module for every use of 'getAnno' and 'annPmSynthetic'. The type given
-- to a call ('annotatedType') is passed to the function called, and read by
-- two unary built-ins ('unaryReadsExpectedType'): @JSONDECODE@, which decodes
-- by it, and @TODATE@, which reads it and answers the same date whatever it
-- is, so that no program can show the difference. The node of a call holds
-- it unless what is called is known not to read it: a
-- function the program defines (a function a LET or WHERE declares too), a
-- constructor, a built-in of two or three arguments, or a unary built-in that
-- does not decode by it. The clauses of a multi-clause @CONSIDER@ are read for
-- the message of its error and nowhere else, so they are in no node: a message
-- is not a value. So two expressions with the same shape in the same
-- environment come to the same value, or both raise an error.
referenceKey :: IORef ContractMemo -> Reference -> IO ValueKey
referenceKey memoR rf0 = referenceKeyWith False memoR rf0

-- | The key of a reference by what it is now, when it has been evaluated to a
-- number, a string or a value made of data: not the key that 'referenceKey'
-- kept for it from before it was evaluated, and not the key of another
-- reference to the same value object. Any other reference, one not yet
-- evaluated or a function, has the key 'referenceKey' gives it.
-- NOTE [Keying an operand's arguments before its rule reads them] says why an
-- application has both.
evaluatedKey :: IORef ContractMemo -> Reference -> IO ValueKey
evaluatedKey memoR rf0 = referenceKeyWith True memoR rf0

referenceKeyWith :: Bool -> IORef ContractMemo -> Reference -> IO ValueKey
referenceKeyWith byValue memoR rf0 = do
  memo0 <- readIORef memoR
  thunk0 <- readIORef rf0.pointer
  case if byValue && evaluatedData thunk0 then Nothing else Map.lookup rf0.address memo0.referenceKeys of
    Just k -> do
      case thunk0 of
        WHNF v | not (atomic v) -> void (objectKey v k)
        _ -> pure ()
      pure k
    Nothing -> case thunk0 of
      WHNF (ValNumber n) -> pure (KNumber n)
      WHNF (ValString t) -> pure (KString t)
      _ -> do
        walk <- MkWalk <$> newIORef maximumValueNodes <*> newIORef maximumClosureNodes <*> newIORef maximumBodyNodes <*> newIORef [] <*> newIORef Map.empty <*> newIORef maxBound <*> pure byValue
        go walk top rf0
  where
    top = 8 :: Int
    go walk d rf = do
      memo <- readIORef memoR
      thunk <- readIORef rf.pointer
      let byWhatItIs = walk.byValue && d == top && evaluatedData thunk
      case if byWhatItIs then Nothing else Map.lookup rf.address memo.referenceKeys of
        Just k -> do
          -- once evaluated, let a second reference to the same value find it
          case thunk of
            WHNF v | not (atomic v) -> void (objectKey v k)
            _ -> pure ()
          pure k
        Nothing -> case thunk of
          -- an evaluated number or string gives the same key every time, so it
          -- is not kept: by its value; any other value by what it is made of
          -- if it is made of data, or else by the reference first seen
          -- holding it
          WHNF (ValNumber n) -> pure (KNumber n)
          WHNF (ValString t) -> pure (KString t)
          _ -> do
            running <- readIORef walk.inProgress
            -- no function is being read, so every key is closed and kept
            earlier <- if null running then pure Nothing
              else Map.lookup (rf.address, running) <$> readIORef walk.seen
            case earlier of
              -- worked out already in this request, under the same functions
              -- being read, so a way back in it means what it did
              Just (k, pointed) -> do
                atomicModifyIORef' walk.escape \ e -> (min e pointed, ())
                pure k
              Nothing -> afresh walk d rf thunk running
    -- the key of a reference not yet worked out in this request under these
    -- functions being read, which the request then remembers unless it is
    -- closed or is that of a function whose body could not be read
    afresh walk d rf thunk running = case thunk of
          WHNF v@(ValClosure (MkGivenSig _ takes) body cenv) -> do
            case lookup rf.address (zip running [0 :: Int ..]) of
              -- a function met again inside its own body, or inside the body of
              -- one it is read from: by how many functions out it is, not by
              -- the function, so that a function that calls itself has a key
              Just i -> do
                atomicModifyIORef' walk.escape \ e -> (min e (length running - 1 - i), ())
                internShape memoR (MkShapeNode "back" [] [KNumber (fromIntegral i)])
              Nothing -> do
                known <- knownObject v
                case known of
                  Just k -> pure k
                  Nothing -> do
                    left <- atomicModifyIORef' walk.closureBudget \ b -> (b - 1, b)
                    let parameters = foldMap (either (const []) (\ x -> [fst x]) . TypeCheck.isQuantifier) takes
                        locals = foldl' (\ l n -> Map.insert (getUnique n) (Map.size l, False) l) Map.empty parameters
                        byAddress = if null running then objectKey v (KAddress rf.address) else pure (KAddress rf.address)
                    if d <= 0 || left <= 0 then byAddress else do
                      (made, pointed, closed) <- closedSince walk do
                        writeIORef walk.inProgress (rf.address : running)
                        made <- shapeOf walk (d - 1) cenv locals (maximumBodyDepth, Just walk.bodyBudget) body
                        writeIORef walk.inProgress running
                        pure made
                      case made of
                        Nothing -> byAddress
                        Just bk -> do
                          k <- internShape memoR (MkShapeNode "closure" [] [KNumber (fromIntegral (length parameters)), bk])
                          unless closed $ remember walk rf running k pointed
                          keepIf closed rf v k
          WHNF v -> do
            known <- if walk.byValue && d == top then pure Nothing else knownObject v
            case known of
              Just k -> pure k
              Nothing -> do
                (made, pointed, closed) <- closedSince walk (valueShape walk d v)
                case made of
                  -- kept like the key of a reference not yet evaluated, so that
                  -- a value made of values made of values is read one step
                  -- deep, however many windows it has been passed through
                  Just k -> do
                    unless closed $ remember walk rf running k pointed
                    -- by what it is now, the key is not kept, and is not that
                    -- recorded for the object by an earlier key of it
                    if walk.byValue && d == top then pure k else keepIf closed rf v k
                  Nothing -> objectKey v (KAddress rf.address)
          Unevaluated tids e env -> do
            (k, pointed, closed) <- closedSince walk $ if Set.null tids && d > 0
              then case e of
                Lit _ (NumericLit _ n) -> pure (KNumber n)
                Lit _ (StringLit _ t) -> pure (KString t)
                Var _ n | Just rf' <- lookupTerm env n -> go walk (d - 1) rf'
                App _ n [] | Just rf' <- lookupTerm env n -> go walk (d - 1) rf'
                _ -> do
                  number <- numberOf walk (d - 1) env e
                  case number of
                    Just n -> pure (KNumber n)
                    Nothing -> fromMaybe (KAddress rf.address) <$> shapeOf walk (d - 1) env Map.empty (maximumShapeDepth, Nothing) e
              else pure (KAddress rf.address)
            unless closed $ remember walk rf running k pointed
            when closed $ atomicModifyIORef' memoR \ m ->
              (m { referenceKeys = Map.insert rf.address k m.referenceKeys }, ())
            pure k
    remember walk rf running k pointed =
      atomicModifyIORef' walk.seen \ m -> (Map.insert (rf.address, running) (k, pointed) m, ())
    -- A key is kept, for this reference and for the object it holds, only when
    -- it is closed (NOTE [Keying a function]); otherwise it is the key it has
    -- in the function being read and nowhere else.
    keepIf closed rf v k
      | closed = do
          atomicModifyIORef' memoR \ m ->
            (m { referenceKeys = Map.insertWith (\ _new old -> old) rf.address k m.referenceKeys }, ())
          objectKey v k
      | otherwise = pure k
    atomic = \ case
      ValNumber _ -> True
      ValString _ -> True
      _ -> False
    evaluatedData = \ case
      WHNF ValClosure {} -> False
      WHNF _ -> True
      _ -> False
    -- A value already evaluated, by what it is made of: a constructor by its
    -- unique and the keys of its fields, and a list by its cells, as the
    -- expression that builds it is keyed; a date or a time by its number,
    -- which the call that builds it has not ('referenceKey'). A function is
    -- read in 'go' (NOTE [Keying a function]). 'Nothing' for any other value
    -- (an obligation, a built-in), for a value read more than @d@ references
    -- down, and for one past the budget of nodes this request has for
    -- values.
    valueShape :: Walk -> Int -> WHNF -> IO (Maybe ValueKey)
    valueShape walk d = \ case
      ValNil -> Just <$> shape "nil" [] []
      ValConstructor c [] -> Just <$> shape "nullary" [getUnique c] []
      ValUnappliedConstructor c -> Just <$> shape "constructor" [getUnique c] []
      ValConstructor c rs -> compound do
        ck <- shape "constructor" [getUnique c] []
        ks <- traverse (go walk (d - 1)) rs
        shape "call" [] (ck : ks)
      ValCons h t -> compound do
        kh <- go walk (d - 1) h
        kt <- go walk (d - 1) t
        shape "cons" [] [kh, kt]
      ValDate day -> Just <$> shape "date" [] [KNumber (toRational (Time.toModifiedJulianDay day))]
      ValTime tod -> Just <$> shape "time" [] [KNumber (toRational (timeOfDayToTime tod))]
      ValDateTime utc zone ->
        Just <$> shape "datetime" [] [ KNumber (toRational (Time.toModifiedJulianDay (Time.utctDay utc)) * 86400 + toRational (Time.utctDayTime utc)), KString zone ]
      _ -> pure Nothing
      where
        shape tag uniques keys = internShape memoR (MkShapeNode tag uniques keys)
        compound build = do
          left <- atomicModifyIORef' walk.valueBudget \ b -> (b - 1, b)
          if d > 0 && left > 0 then Just <$> build else pure Nothing
    -- The number an expression comes to, if it can be told without evaluating
    -- anything: a literal, a name whose key is a number, or +, -, *, / and
    -- MODULO of such, worked out by 'arithmetic', which is what 'runBinOp'
    -- does on two numbers, as long as every number is of at most
    -- 'maximumNumberBits' bits. A division or remainder that the evaluation
    -- raises an error for has no number here.
    numberOf :: Walk -> Int -> Environment -> Expr Resolved -> IO (Maybe Rational)
    numberOf walk d env = \ case
      Lit _ (NumericLit _ n) -> pure (Just n)
      Var _ n | Just rf' <- lookupTerm env n -> viaKey rf'
      App _ n [] | Just rf' <- lookupTerm env n -> viaKey rf'
      Plus _ a b -> operator BinOpPlus a b
      Minus _ a b -> operator BinOpMinus a b
      Times _ a b -> operator BinOpTimes a b
      DividedBy _ a b -> operator BinOpDividedBy a b
      Modulo _ a b -> operator BinOpModulo a b
      -- the checker may have turned an operator into a call of the function
      -- that stands for it
      App _ f [a, b] | Just op <- lookup (getUnique f) arithmeticOps -> operator op a b
      _ -> pure Nothing
      where
        viaKey rf'
          | d > 0 = (\ case KNumber n -> Just n; _ -> Nothing) <$> go walk (d - 1) rf'
          | otherwise = pure Nothing
        operator op a b
          | d > 0 = do
              x <- numberOf walk (d - 1) env a
              y <- numberOf walk (d - 1) env b
              pure case (x, y) of
                (Just x', Just y') | smallEnough x' && smallEnough y' ->
                  case arithmetic op x' y' of
                    Just r | smallEnough r -> Just r
                    _ -> Nothing
                _ -> Nothing
          | otherwise = pure Nothing
    -- The shape of an expression not yet evaluated, as NOTE [Keying an
    -- expression by its shape] says, or 'Nothing' for a form it does not cover.
    shapeOf :: Walk -> Int -> Environment -> Locals -> (Int, Maybe (IORef Int)) -> Expr Resolved -> IO (Maybe ValueKey)
    shapeOf walk d env locals0 (depth0, shared) e0 = do
      budget <- maybe (newIORef maximumShapeNodes) pure shared
      either (const Nothing) Just <$> runExceptT (expr budget depth0 locals0 e0)
      where
        refuse :: ExceptT () IO a
        refuse = throwError ()
        node :: IORef Int -> Text -> [Unique] -> [ValueKey] -> ExceptT () IO ValueKey
        node budget tag uniques keys = do
          left <- liftIO (atomicModifyIORef' budget \ b -> (b - 1, b))
          when (left <= 0) refuse
          liftIO (internShape memoR (MkShapeNode tag uniques keys))
        -- a name: bound inside the expression, bound by the environment, or
        -- one the evaluator reads by its unique; and whether a call of it is
        -- read for the type the checker gave the call
        called :: IORef Int -> Locals -> Resolved -> ExceptT () IO (ValueKey, Bool)
        called budget locals n = case Map.lookup (getUnique n) locals of
          -- a local function never reads the type of a call of it; any other
          -- name bound inside the expression may come to a built-in that does
          Just (i, isFunction) -> (, not isFunction) <$> node budget "local" [] [KNumber (fromIntegral i)]
          Nothing -> case lookupTerm env n of
            Just rf -> do
              k <- liftIO (go walk d rf)
              thunk <- liftIO (readIORef rf.pointer)
              pure (k, case thunk of
                -- The 'App1' frame passes the type of the call on to a unary
                -- built-in and to nothing else, and 'runBuiltin' reads it for
                -- some of those ('unaryReadsExpectedType'). A name not yet
                -- evaluated may come to one of them, so its calls are read for it.
                WHNF (ValUnaryBuiltinFun fn) -> unaryReadsExpectedType fn
                WHNF ValClosure {} -> False
                WHNF (ValUnappliedConstructor _) -> False
                WHNF (ValBinaryBuiltinFun _) -> False
                WHNF (ValTernaryBuiltinFun _) -> False
                WHNF (ValPartialTernary _ _) -> False
                WHNF (ValPartialTernary2 _ _ _) -> False
                _ -> True)
            Nothing -> (, True) <$> node budget "name" [getUnique n] []
        name budget locals n = fst <$> called budget locals n
        -- a call of a name: the name, the arguments, and the type
        call :: IORef Int -> Int -> Locals -> Anno -> Resolved -> [Expr Resolved] -> ExceptT () IO ValueKey
        call budget depth locals ann f args = do
          (fk, readsType) <- called budget locals f
          ks <- traverse (expr budget (depth - 1) locals) args
          callNode budget ann readsType fk ks
        callNode :: IORef Int -> Anno -> Bool -> ValueKey -> [ValueKey] -> ExceptT () IO ValueKey
        callNode budget ann readsType fk ks = case annotatedType ann of
          Just ty | readsType -> do
            tk <- typeShape budget ty
            node budget "typed call" [] (tk : fk : ks)
          _ -> node budget "call" [] (fk : ks)
        typeShape :: IORef Int -> Type' Resolved -> ExceptT () IO ValueKey
        typeShape budget = \ case
          Type _ -> node budget "type" [] []
          TyApp _ n ts -> traverse (typeShape budget) ts >>= node budget "type application" [getUnique n]
          Fun _ args result -> do
            ks <- for args \ (MkOptionallyNamedType _ _ t) -> typeShape budget t
            rk <- typeShape budget result
            node budget "function type" [] (ks <> [rk])
          Forall _ ns t -> typeShape budget t >>= \ k -> node budget "universal type" (map getUnique ns) [k]
          -- left in the annotation of a call whose type nothing fixed; the
          -- evaluator reads it as it stands
          InfVar _ raw i -> node budget "inference variable" [] [KString (rawNameToText raw), KNumber (fromIntegral i)]
        expr :: IORef Int -> Int -> Locals -> Expr Resolved -> ExceptT () IO ValueKey
        expr budget depth locals e
          | depth <= 0 = refuse
          | otherwise = case e of
              Lit _ (NumericLit _ n) -> pure (KNumber n)
              Lit _ (StringLit _ t) -> pure (KString t)
              App _ f [] -> name budget locals f
              -- the checker may have turned an operator into a call of the
              -- function that stands for it
              App ann f [a, b] | Just op <- lookup (getUnique f) arithmeticOps ->
                folded op (\ ka kb -> do
                  (fk, readsType) <- called budget locals f
                  callNode budget ann readsType fk [ka, kb]) a b
              App ann f args -> call budget depth locals ann f args
              And _ a b -> binary "and" a b
              Or _ a b -> binary "or" a b
              Implies _ a b -> binary "implies" a b
              Equals _ a b -> binary "equals" a b
              Plus _ a b -> folded BinOpPlus (binaryNode "plus") a b
              Minus _ a b -> folded BinOpMinus (binaryNode "minus") a b
              Times _ a b -> folded BinOpTimes (binaryNode "times") a b
              DividedBy _ a b -> folded BinOpDividedBy (binaryNode "dividedby") a b
              Modulo _ a b -> folded BinOpModulo (binaryNode "modulo") a b
              Cons _ a b -> binary "cons" a b
              Leq _ a b -> binary "leq" a b
              Geq _ a b -> binary "geq" a b
              Lt _ a b -> binary "lt" a b
              Gt _ a b -> binary "gt" a b
              Not _ a -> unary "not" a
              Percent _ a -> unary "percent" a
              AsString _ a -> unary "asstring" a
              -- the evaluator reads the field as a name, a function applied to the record
              Proj _ a field -> do
                k <- sub a
                fk <- name budget locals field
                node budget "proj" [] [fk, k]
              IfThenElse _ c t f -> traverse sub [c, t, f] >>= node budget "if" []
              MultiWayIf _ guards fallback -> do
                gs <- for guards \ (MkGuardedExpr _ c r) -> (\ a b -> [a, b]) <$> sub c <*> sub r
                k <- sub fallback
                node budget "multiif" [] (concat gs <> [k])
              -- the cells of the list, as the evaluator builds it and as an evaluated one is keyed
              List _ es -> foldr (\ x rest -> do
                  kx <- sub x
                  kr <- rest
                  node budget "cons" [] [kx, kr])
                (node budget "nil" [] []) es
              Concat _ es -> traverse sub es >>= node budget "concat" []
              AppNamed _ f [] _ -> name budget locals f
              AppNamed ann f named (Just order) ->
                -- the evaluator puts the arguments in the order the constructor
                -- or function takes them, and drops the names
                call budget depth locals ann f
                  [ a | (_, MkNamedExpr _ _ a) <- sortOn fst (zip order named) ]
              Consider _ scrutinee branches -> do
                sk <- sub scrutinee
                bs <- for branches \ (MkBranch _ lhs body) -> case lhs of
                  Otherwise _ -> do
                    bk <- sub body
                    node budget "otherwise" [] [bk]
                  When _ pat -> do
                    (pk, locals') <- patternShape budget (depth - 1) locals pat
                    bk <- expr budget (depth - 1) locals' body
                    node budget "when" [] [pk, bk]
                node budget "consider" [] (sk : bs)
              LetIn _ decls body -> scoped decls body
              Where _ body decls -> scoped decls body
              _ -> refuse
          where
            sub = expr budget (depth - 1) locals
            bind isFunction l n = Map.insert (getUnique n) (Map.size l, isFunction) l
            -- A LET or a WHERE: every name its declarations bind is in scope in
            -- all of them and in the body, numbered in the order they are
            -- written, and the parameters of a declaration are numbered after
            -- them in its own right-hand side. A declaration that takes
            -- parameters is a function the evaluator closes over the same
            -- environment, so it is read the same way. A declaration that
            -- assumes a name, or that is given another name, is not read.
            scoped decls body = do
              names <- for decls \ case
                LocalDecide _ (MkDecide _ _ (MkAppForm _ n params Nothing) _) -> pure (n, not (null params))
                _ -> refuse
              let inScope = foldl' (\ l (n, isFunction) -> bind isFunction l n) locals names
              ks <- for decls \ case
                LocalDecide _ (MkDecide _ _ (MkAppForm _ _ params _) rhs) -> do
                  rk <- expr budget (depth - 1) (foldl' (bind False) inScope params) rhs
                  node budget "declaration" [] [KNumber (fromIntegral (length params)), rk]
                _ -> refuse
              bk <- expr budget (depth - 1) inScope body
              node budget "let" [] (ks <> [bk])
            unary tag a = sub a >>= \ k -> node budget tag [] [k]
            binary tag a b = do
              ka <- sub a
              kb <- sub b
              binaryNode tag ka kb
            binaryNode tag ka kb = node budget tag [] [ka, kb]
            -- An operator on two numbers that its operands' keys are is the
            -- number it comes to, as 'numberOf' works it out for an
            -- expression the evaluation then gives that number, so that the
            -- expression and its value are one key whichever of them is read.
            -- Where the operands are not both such numbers, or the evaluation
            -- raises an error, or a number is too large, it is a node.
            folded op unfolded a b = do
              ka <- sub a
              kb <- sub b
              case (ka, kb) of
                (KNumber x, KNumber y)
                  | smallEnough x && smallEnough y
                  , Just r <- arithmetic op x y
                  , smallEnough r -> pure (KNumber r)
                _ -> unfolded ka kb
        -- a pattern, with the names it binds numbered in the order they are met
        patternShape :: IORef Int -> Int -> Locals -> Pattern Resolved -> ExceptT () IO (ValueKey, Locals)
        patternShape budget depth locals p
          | depth <= 0 = refuse
          | otherwise = case p of
              PatVar _ n -> do
                k <- node budget "patvar" [] []
                pure (k, Map.insert (getUnique n) (Map.size locals, False) locals)
              PatApp _ c ps -> do
                (ks, locals') <- patterns locals ps
                k <- node budget "patapp" [getUnique c] ks
                pure (k, locals')
              PatCons _ a b -> do
                (ka, l1) <- patternShape budget (depth - 1) locals a
                (kb, l2) <- patternShape budget (depth - 1) l1 b
                k <- node budget "patcons" [] [ka, kb]
                pure (k, l2)
              PatLit _ (NumericLit _ n) -> (, locals) <$> node budget "patlit" [] [KNumber n]
              PatLit _ (StringLit _ t) -> (, locals) <$> node budget "patlit" [] [KString t]
              PatExpr _ e -> do
                ek <- expr budget (depth - 1) locals e
                (, locals) <$> node budget "patexpr" [] [ek]
          where
            patterns l [] = pure ([], l)
            patterns l (q : qs) = do
              (k, l1) <- patternShape budget (depth - 1) l q
              (ks, l2) <- patterns l1 qs
              pure (k : ks, l2)
    -- the key already recorded for the object a value is, if there is one
    knownObject v = do
      v' <- Control.Exception.evaluate v
      sn <- makeStableName v'
      memo <- readIORef memoR
      pure (lookup sn =<< IntMap.lookup (hashStableName sn) memo.objectKeys)
    -- the key already recorded for this value object, or else record this one
    objectKey v k = do
      known <- knownObject v
      case known of
        Just k' -> pure k'
        Nothing -> do
          v' <- Control.Exception.evaluate v
          sn <- makeStableName v'
          atomicModifyIORef' memoR \ m ->
            (m { objectKeys = IntMap.insertWith (<>) (hashStableName sn) [(sn, k)] m.objectKeys }, ())
          pure k

-- | The type the checker gave an application, which the evaluator passes on to
-- a built-in that reads it ('forwardExpr', 'runBuiltin').
annotatedType :: Anno -> Maybe (Type' Resolved)
annotatedType ann = case getAnno ann of
  Anno {extra = Extension {resolvedInfo = Just (TypeInfo ty _)}} -> Just ty
  _ -> Nothing

-- | What the evaluator does to two numbers for @+@, @-@, @*@, @/@ and @MODULO@,
-- with 'Nothing' where it raises an error instead: a division by 0, and a
-- remainder when a number is not whole or the divisor is 0. 'runBinOp' computes
-- these with it, and so does the key of an expression not yet evaluated
-- ('referenceKey'), so that what a key says a sum comes to is what evaluating
-- the sum gives.
arithmetic :: BinOp -> Rational -> Rational -> Maybe Rational
arithmetic op x y = case op of
  BinOpPlus -> Just (x + y)
  BinOpMinus -> Just (x - y)
  BinOpTimes -> Just (x * y)
  BinOpDividedBy | y /= 0 -> Just (x / y)
  BinOpModulo
    | Just i <- isInteger x, Just j <- isInteger y, j /= 0 -> Just (toRational (i `mod` j))
  _ -> Nothing

-- | The functions that stand for the operators of 'arithmetic', after the
-- checker has turned an operator into a call.
arithmeticOps :: [(Unique, BinOp)]
arithmeticOps =
  [ (TypeCheck.plusUnique,   BinOpPlus)
  , (TypeCheck.minusUnique,  BinOpMinus)
  , (TypeCheck.timesUnique,  BinOpTimes)
  , (TypeCheck.divideUnique, BinOpDividedBy)
  , (TypeCheck.moduloUnique, BinOpModulo)
  ]

-- | The names bound inside an expression being read for its shape: each with
-- its place, and whether it is a function a @LET@ or @WHERE@ declares.
type Locals = Map Unique (Int, Bool)

-- | How deep an expression is read for its shape ('referenceKey'). A deeper
-- one is keyed by its reference.
maximumShapeDepth :: Int
maximumShapeDepth = 24

-- | How many nodes the shape of one expression may have ('referenceKey'). A
-- larger one is keyed by its reference.
maximumShapeNodes :: Int
maximumShapeNodes = 512

-- | How many nodes the values one request for a key reads may have
-- ('referenceKey'). A value past them is keyed by its reference.
maximumValueNodes :: Int
maximumValueNodes = 256

-- | How many functions one request for a key may read the body of
-- ('referenceKey'). A function past them is keyed by its reference. It is a
-- budget of its own: a function that names a library reads functions the
-- library declares, and must not use up what the records of the request have.
maximumClosureNodes :: Int
maximumClosureNodes = 64

-- | How deep the body of a function is read for its shape ('referenceKey'): more
-- than the 'maximumShapeDepth' of an argument, because a helper that a rule
-- declares may be a long chain of @IF@s. A deeper one is keyed by its object.
maximumBodyDepth :: Int
maximumBodyDepth = 96

-- | How many nodes the bodies of the functions one request for a key reads may
-- have between them ('referenceKey'). The constants and records that a body
-- names are not counted: one not yet evaluated has the 'maximumShapeNodes' of
-- an argument, a value already evaluated shares the 'maximumValueNodes' of the
-- request, and each is worked out once under each stack of functions being
-- read ('Walk'). A body past the budget is keyed by its object.
maximumBodyNodes :: Int
maximumBodyNodes = 8192

-- | What one request for a key ('referenceKey') has left to spend, and the
-- functions it is reading the body of, innermost first.
data Walk = MkWalk
  { valueBudget :: !(IORef Int)
  , closureBudget :: !(IORef Int)
  , bodyBudget :: !(IORef Int)
  , inProgress :: !(IORef [Address])
  , seen :: !(IORef (Map (Address, [Address]) (ValueKey, Int)))
    -- ^ the key worked out in this request for each reference under each
    -- stack of functions being read, with the place a way back met while it
    -- was worked out pointed at ('closedSince'); only a key that is not closed
    -- is here, as a closed one is kept in the memo, and not that of a function
    -- whose body could not be read under the stack, which is read again each
    -- time it is met
  , escape :: !(IORef Int)
    -- ^ the place, counted from the outermost function being read, of the
    -- outermost function that a way back has pointed at since it was last
    -- reset ('closedSince')
  , byValue :: !Bool
    -- ^ whether the key asked for is that of the reference by what it is now
    -- ('evaluatedKey'), and not the one it was first given ('referenceKey'); it
    -- is a field here and not an argument so that the many local functions of
    -- 'referenceKeyWith' do not each take one more
  }

-- | Run a step of working out a key, and say whether the key it works out is
-- closed: every way back the step met points at a function that the step
-- itself began reading, so that the key means the same wherever it is read. A
-- way back that points at a function that was already being read when the
-- step began means what that function is, and nothing else. The place of the
-- outermost function a way back pointed at, counted from the bottom of the
-- stack, comes back too, or 'maxBound' when none did. The test is of the ways
-- back met, which includes those of an attempt that was given up or cut by a
-- budget: a key with none in it can fail it, which loses sharing and no
-- verdict. NOTE [Keying a function].
closedSince :: Walk -> IO a -> IO (a, Int, Bool)
closedSince walk step = do
  entered <- length <$> readIORef walk.inProgress
  before <- readIORef walk.escape
  writeIORef walk.escape maxBound
  result <- step
  pointed <- readIORef walk.escape
  writeIORef walk.escape (min before pointed)
  pure (result, pointed, pointed >= entered)

-- | A number a key works out is small enough when it is smaller than
-- 'numberLimit' and so is its denominator.
smallEnough :: Rational -> Bool
smallEnough r = abs (numerator r) < numberLimit && denominator r < numberLimit

-- | The size, in bits of the numerator and of the denominator, of the largest
-- number that a key works out ('referenceKey'). A sum or product of larger
-- numbers is read as the expression it is. A rule that never reads an
-- argument like @n * n@ would otherwise make its key a number with twice the
-- digits at each window.
maximumNumberBits :: Int
maximumNumberBits = 256

-- | A number a key works out is smaller than this, and so is its denominator.
numberLimit :: Integer
numberLimit = 2 ^ maximumNumberBits

-- | The key of a node of a shape: the number it has, given the first time it is
-- seen.
internShape :: IORef ContractMemo -> ShapeNode -> IO ValueKey
internShape memoR node = atomicModifyIORef' memoR \ m ->
  case Map.lookup node m.shapes of
    Just i -> (m, KShape i)
    Nothing ->
      let i = m.shapeCount
      in (m { shapes = Map.insert node i m.shapes, shapeCount = i + 1 }, KShape i)

-- | A list of events, without evaluating it ('EventsKey'). The head event's
-- 'Reoffered' mark is part of it: the walk that reads the event depends on it.
-- Like 'referenceKey', the key of a list not yet evaluated is the first one
-- worked out for it, so that it does not change when the list is evaluated.
eventListKey :: IORef ContractMemo -> IORef (Map Address Reoffered) -> Reference -> IO EventsKey
eventListKey memoR reofferedR rf = do
  memo <- readIORef memoR
  case Map.lookup rf.address memo.eventsKeys of
    Just k -> pure k
    Nothing -> do
      k <- eventListKey' memoR reofferedR rf
      -- a key read from the evaluated list is the same every time; only one
      -- read from a list or event not yet evaluated could change, and is kept
      case k of
        KEventsAt _ -> atomicModifyIORef' memoR \ m ->
          (m { eventsKeys = Map.insert rf.address k m.eventsKeys }, ())
        _ -> pure ()
      pure k

eventListKey' :: IORef ContractMemo -> IORef (Map Address Reoffered) -> Reference -> IO EventsKey
eventListKey' memoR reofferedR rf = do
  thunk <- readIORef rf.pointer
  case thunk of
    WHNF ValNil -> pure KNoEvents
    WHNF (ValCons e es) -> do
      ev <- readIORef e.pointer
      case ev of
        WHNF (ValEvent p a t) -> do
          pk <- referenceKey memoR p
          ak <- referenceKey memoR a
          tk <- referenceKey memoR t
          mark <- Map.lookup e.address <$> readIORef reofferedR
          pure (KEvent pk ak tk (fmap (\ m -> (m.highWater, m.stalled)) mark) es.address)
        _ -> pure (KEventsAt rf.address)
    _ -> pure (KEventsAt rf.address)

-- | NOTE [One residual for the same operand twice]
--
-- When both operands of a RAND or ROR return the very same value, the
-- compound is that value: @R RAND R@ and @R ROR R@ each behave as @R@. A
-- residual is a value of the machine, not a description of how it was
-- reached, so the same object on both sides is one rule waiting for the same
-- events, and whatever happens to one copy happens to the other; when both
-- are the same breach, the tie-break picks one of two identical breaches.
--
-- The same holds when the object is one of several. The leaves of a residual
-- compound are its operands, with the operands of any compound of the same
-- operator among them taken in its place, left to right. Both operands of a
-- RAND or ROR read the same events, so an object that appears twice among the
-- leaves is one rule, and 'internResidual' cuts one of its appearances out
-- where it stood ('pruneLeaves'): a compound that loses an operand is
-- replaced by the other, and every other compound keeps its place and its
-- nesting. The rest is not rebuilt as a chain, because a residual that is
-- stepped on with one call of EVALTRACE folds its compounds as they are nested,
-- as one run folds the contract as it was written.
--
-- Which appearance is cut out ('cutOutRepeats'): that of the right operand, so
-- that the first copy stays, under a RAND and under an ROR, which is also the
-- one that a both-breached compound names when breaches tie (the one shown
-- first, and then the left one); except an object that is the last of the
-- leaves that the left operand still has and the first of those that the right
-- operand still has, once the repeats before it (in the order they come in the
-- left operand) have been cut out, which is cut out of the left. LateEventScaleSpec's
-- @z RAND ((z RAND t) RAND (y ROR y))@
-- is a contract of that shape.
--
-- What is checked, and what is not. LateEventScaleSpec, under "a residual that
-- has dropped a copy of a rule", steps each of 21 contracts that name a rule
-- twice on with one call of EVALTRACE and compares the breach with that of one
-- run. The two are the same in every one, among them contracts in which the
-- failure of the repeated rule ties with another failure. For other nestings
-- that name a rule twice, the cut-out is not shown to give the answer of one
-- run.
--
-- The memo of NOTE [Applying RAND and ROR operands once] is what makes this
-- arise: an operand answered from it returns the value the first application
-- did. Together they keep the residual of @x@ and @y@, each
-- @WITHIN 1 LEST (x RAND y)@, at two obligations however many windows an event
-- is past, and that of three rules each continuing with the other two at
-- three: the pairs of operands differ from one window to the next, but the
-- leaves are the three obligations of the last window.
--
-- A compound with no duplicate among its leaves is made of its two operands
-- as they are, and a second compound over the same two objects is the first
-- one. 'cutOutRepeats' takes it that no operand repeats a leaf inside itself:
-- one that did could lose that leaf from both sides. None does today, because
-- 'internResidual' is the only place that makes a compound of two evaluated
-- operands, and it cuts the repeats out first.
--
-- Sameness is by object identity ('StableName'), never by how the values
-- print: two equal-looking residuals reached separately stay two. A contract
-- still open prints one copy of each object it holds more than once. A rule
-- that two hand-offs each name alone is applied at each of them without the
-- memo, so it is two objects that print alike: @x@ with @LEST y@ and @y@ with
-- @LEST (x RAND y)@ leave @y@ twice.
sameObject :: WHNF -> WHNF -> IO Bool
sameObject a b = do
  sa <- Control.Exception.evaluate a >>= makeStableName
  sb <- Control.Exception.evaluate b >>= makeStableName
  pure (sa == sb)

-- | The residual @l op r@ (NOTE [One residual for the same operand twice]).
-- The environment is not part of it, because an operand already evaluated
-- ('Right') never reads it.
--
-- One with more than 'maximumObligations' in force raises. They are counted as
-- a reader would, each as often as it is listed: a HENCE or LEST that leads
-- back to two obligations doubles that each time round, though what the machine
-- holds is shared and stays small.
internResidual :: Environment -> RBinOp -> WHNF -> WHNF -> Eval WHNF
internResidual env op l r = do
  residual <- residualOf env op l r
  most <- asks (.maxObligations)
  when (exceeds most [residual]) $ userException (TooManyObligations most)
  pure residual
 where
  exceeds :: Int -> [WHNF] -> Bool
  exceeds left = \ case
    [] -> False
    ValObligation {} : more -> left == 0 || exceeds (left - 1) more
    ValROp _ _ a b : more -> exceeds left (toList a <> toList b <> more)
    _ : more -> exceeds left more

residualOf :: Environment -> RBinOp -> WHNF -> WHNF -> Eval WHNF
residualOf env op l r = do
  memoR <- asks (.contractMemo)
  liftIO do
    l' <- Control.Exception.evaluate l
    r' <- Control.Exception.evaluate r
    leavesL <- residualLeaves op l'
    leavesR <- residualLeaves op r'
    let isAnd = case op of ValRAnd -> True; ValROr -> False
        -- the compound of two operands that are not the same object, which is
        -- the one that was made from the same two before, if there is one
        compound nodeEnv a b = do
          names <- traverse makeStableName [a, b]
          let key = (isAnd, names)
              h = foldl' (\ acc sn -> acc * 1000003 + hashStableName sn) (fromEnum isAnd) names
          memo <- readIORef memoR
          case lookup key =<< IntMap.lookup h memo.residuals of
            Just v -> pure v
            Nothing -> do
              let v = ValROp nodeEnv op (Right a) (Right b)
              atomicModifyIORef' memoR \ m ->
                (m { residuals = IntMap.insertWith (<>) h [(key, v)] m.residuals }, ())
              pure v
        (fromLeft, fromRight) = cutOutRepeats leavesL leavesR
    if null fromLeft && null fromRight
      then compound env l' r'
      else do
        l'' <- pruneLeaves compound op (map fst fromLeft) l'
        r'' <- pruneLeaves compound op (map fst fromRight) r'
        case (l'', r'') of
          (Just a, Just b) -> compound env a b
          (Just a, Nothing) -> pure a
          (Nothing, Just b) -> pure b
          (Nothing, Nothing) -> compound env l' r' -- not reached: one copy of each stays

-- | The leaves of the left operand and of the right that are cut out, so that
-- an object that is a leaf of both is a leaf of one (NOTE [One residual for the
-- same operand twice]): from the right operand, so that the first copy stays,
-- for a RAND and for an ROR; except that an object that is the last of the
-- leaves that the left operand still has and the first of those that the right
-- still has, once the repeats before it (in the order they come in the left
-- operand) have been cut out, is cut out of the left.
cutOutRepeats
  :: [(StableName WHNF, WHNF)] -> [(StableName WHNF, WHNF)]
  -> ([(StableName WHNF, WHNF)], [(StableName WHNF, WHNF)])
cutOutRepeats leavesL leavesR = go leavesL leavesR [] [] repeats
  where
    -- the leaves of the left operand that the right has too, in the order the
    -- left has them, found with one table of the names of the smaller side by
    -- hash, so that a compound with nothing repeated costs the leaves it has
    -- and not their product, and a chain nested to the right, whose left has
    -- one leaf at every level, does not tabulate the rest of the chain at each
    -- one
    repeats
      | length leavesL <= length leavesR =
          let namesL = tabulate leavesL
              common = tabulate [ leaf | leaf <- leavesR, memberOf (fst leaf) namesL ]
          in [ leaf | leaf <- leavesL, memberOf (fst leaf) common ]
      | otherwise =
          let namesR = tabulate leavesR
          in [ leaf | leaf <- leavesL, memberOf (fst leaf) namesR ]
    tabulate leaves = IntMap.fromListWith (<>) [ (hashStableName sn, [sn]) | (sn, _) <- leaves ]
    memberOf sn table = maybe False (sn `elem`) (IntMap.lookup (hashStableName sn) table)
    go _ _ fromLeft fromRight [] = (reverse fromLeft, reverse fromRight)
    go ls rs fromLeft fromRight (leaf@(sn, _) : rest)
      | adjacent = go (filter ((/= sn) . fst) ls) rs (leaf : fromLeft) fromRight rest
      | otherwise = go ls (filter ((/= sn) . fst) rs) fromLeft (leaf : fromRight) rest
      where
        adjacent = fmap fst (lastOf ls) == Just sn && fmap fst (listToMaybe rs) == Just sn
    lastOf = foldl' (\ _ x -> Just x) Nothing

-- | The value with the given leaves cut out where they stood: each compound of
-- the operator that loses an operand is replaced by the other, and every other
-- compound keeps its place and its nesting, rebuilt by the given function when
-- an operand of it changed. 'Nothing' when nothing of the value is kept.
pruneLeaves
  :: (Environment -> WHNF -> WHNF -> IO WHNF) -> RBinOp -> [StableName WHNF] -> WHNF -> IO (Maybe WHNF)
pruneLeaves compound op cut value
  | null cut = pure (Just value)
  | otherwise = prune value
  where
    prune v = do
      v' <- Control.Exception.evaluate v
      case v' of
        ValROp nodeEnv op' (Right a) (Right b) | sameOperator op op' -> do
          a' <- prune a
          b' <- prune b
          case (a', b') of
            (Just x, Just y) -> do
              unchanged <- (&&) <$> sameObject a x <*> sameObject b y
              if unchanged then pure (Just v') else Just <$> compound nodeEnv x y
            (Just x, Nothing) -> pure (Just x)
            (Nothing, Just y) -> pure (Just y)
            (Nothing, Nothing) -> pure Nothing
        _ -> do
          sn <- makeStableName v'
          pure if sn `elem` cut then Nothing else Just v'
    sameOperator ValRAnd ValRAnd = True
    sameOperator ValROr ValROr = True
    sameOperator _ _ = False

-- | The leaves of a residual under an operator, left to right, each with its
-- object's name: the value itself unless it is a compound of that operator
-- over two evaluated operands, which is replaced by its own leaves.
residualLeaves :: RBinOp -> WHNF -> IO [(StableName WHNF, WHNF)]
residualLeaves op = go
  where
    go v = do
      v' <- Control.Exception.evaluate v
      case v' of
        ValROp _ op' (Right a) (Right b) | sameOperator op op' -> (<>) <$> go a <*> go b
        _ -> (\ sn -> [(sn, v')]) <$> makeStableName v'
    sameOperator ValRAnd ValRAnd = True
    sameOperator ValROr ValROr = True
    sameOperator _ _ = False

-- | How many hand-offs in a row a re-offered event may make to a
-- continuation whose deadline is no later than one it has already revealed
-- the expiry of, before the machine refuses the chain as one that cannot
-- end ('stalledChainRefusal'). Deliberately generous: the number decides only
-- how soon an ill-founded chain is reported, not whether, and a chain of
-- DISTINCT layers is finite by its syntax and never comes near it.
maximumStalledReoffers :: Int
maximumStalledReoffers = 1_000

-- | What the machine says when a re-offered event has walked
-- 'maximumStalledReoffers' continuations in a row without the deadline
-- advancing: a continuation that names itself and is already past its deadline
-- when it is entered.
stalledChainRefusal :: Rational -> Rational -> Text
stalledChainRefusal highWater stamp = Text.unwords
  [ "A chain of HENCE or LEST continuations has stalled: the event at " <> prettyRatio stamp
  , "has been handed on " <> Text.textShow maximumStalledReoffers <> " times in a row to"
  , "continuations already past their deadlines, none of them later than " <> prettyRatio highWater <> ","
  , "so no continuation this chain reaches can ever be open to it. A continuation"
  , "that names itself and is already past its deadline when it is entered - a"
  , "negative WITHIN, or a WITHIN 0 - is such a chain. Give it a positive WITHIN,"
  , "or end the chain with BREACH."
  ]

-- | The event at the head of a stream, when it is a copy RE-OFFERED to a
-- continuation (Contract5's expiry: the event that revealed a missed
-- deadline, or a kept SHANT's discharge) — its party, action and stamp.
-- Peeked, never forced: a re-offered copy is allocated as a value, so a head
-- that is still a thunk is not one.
--
-- NOTE [A declared breach in a RAND is observed at the revealing event]
--
-- A declared BREACH reached by a hand-off is observed at the event that revealed the miss, when the events it was handed start with one ('StampBreach'), and that holds when the BREACH is an operand of a RAND or ROR under the hand-off too.
-- With @PARTY Alice MUST deliver WITHIN 5 LEST (FULFILLED RAND (BREACH BY Alice))@ and one event, at 20, the breach takes effect at 5 and is observed at 20, as it is under a bare @LEST BREACH BY Alice@.
-- Which instant a compound is breached at does not depend on the observation (only the instants its failures took effect at decide that), but a result reports it, so the same breach is observed at the same instant whether or not a RAND or ROR holds it.
-- @BreachJsonSpec@ pins both ("when a declared breach was observed, as JSON").
revealingEvent :: Reference -> Eval (Maybe (Reference, Reference, Rational))
revealingEvent evs = peekWHNF evs >>= \ case
  Just (ValCons hd _)
    | isRevealing hd -> peekWHNF hd >>= \ case
        Just (ValEvent p a tR) -> fmap (p, a,) <$> peekClock tR
        _                      -> pure Nothing
  _ -> pure Nothing

-- | Atomically inspect-and-update a thunk. The update function additionally
-- receives the current thread id (for blackhole bookkeeping).
pokeThunk :: Reference -> (ThreadId -> Thunk -> (Thunk, a)) -> Eval a
pokeThunk rf k = liftIO do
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
    -- ^ what the CONSIDER was generated from, if the drafter did not write it:
    -- a multi-clause definition's clauses, or the reading of a field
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

-- | Are the two operands of a RAND or ROR the same rule: the same name, applied
-- to the same names and literals? Both operands read the same events from the
-- same moment, so the same rule on both sides reaches the same outcome on both,
-- and @A RAND A@ and @A ROR A@ each behave as @A@ (when both are breached, the
-- tie-break picks one of two identical breaches). Evaluating such an operand
-- once matters for a rule that names itself on both sides, @x RAND x@: there,
-- each window an event is past would otherwise double the work. Any other pair
-- compares unequal, so two operands that could differ are never merged.
--
-- This is only the case that can be seen in the syntax, and it is kept because
-- it also decides how such a compound prints before it is applied to events.
-- The same rule reached any other way, under another name, through a
-- parameter, or from two rules that name each other, is applied once by the
-- memo behind 'applyOperand' (NOTE [Applying RAND and ROR operands once], which
-- says which arguments it can tell apart).
sameRule :: Expr Resolved -> Expr Resolved -> Bool
sameRule (App _ n1 args1) (App _ n2 args2) =
  getUnique n1 == getUnique n2
    && length args1 == length args2
    && and (zipWith sameArg args1 args2)
  where
    sameArg (Lit _ (NumericLit _ a)) (Lit _ (NumericLit _ b)) = a == b
    sameArg (Lit _ (StringLit _ a)) (Lit _ (StringLit _ b)) = a == b
    sameArg a b = sameRule a b
sameRule _ _ = False


forwardExpr :: Environment -> Expr Resolved -> Machine Config
forwardExpr env = \ case
  RAnd _ann e1 e2
    | sameRule e1 e2 -> continueExpr env e1
    | otherwise -> continueBackward (ValROp env ValRAnd (Left e1) (Left e2))
  ROr  _ann e1 e2
    | sameRule e1 e2 -> continueExpr env e1
    | otherwise -> continueBackward (ValROp env ValROr (Left e1) (Left e2))
  And  _ann e1 e2 ->
    continueExpr env (IfThenElse emptyAnno e1 e2 falseExpr)
  Or   _ann e1 e2 ->
    continueExpr env (IfThenElse emptyAnno e1 trueExpr e2)
  Implies _ann e1 e2 ->
    continueExpr env (IfThenElse emptyAnno e1 e2 trueExpr)
  Not _ann e ->
    continueExpr env (IfThenElse emptyAnno e falseExpr trueExpr)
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
  Var _ann n -> -- still problematic: similarity / overlap between this and App with no args
    expectTerm env n >>= continueRef
  Cons _ann e1 e2 -> do
    rf1 <- allocate_ e1 env
    rf2 <- allocate_ e2 env
    continueBackward (ValCons rf1 rf2)
  Lam _ann givens e ->
    continueBackward (ValClosure givens e env)
  App _ann n [] ->
    expectTerm env n >>= continueRef
  App ann n es@(_ : _) -> do
    let expectedType = annotatedType ann
    rs <- traverse (`allocate_` env) es
    pushFrame (App1 rs expectedType)
    continueExpr env (Var emptyAnno n)
  AppNamed ann n [] _ ->
    continueExpr env (App ann n [])
  AppNamed _ann _n _nes Nothing ->
    internalException $ RuntimeTypeError
      "named application where the order of arguments is not resolved"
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
  Regulative _ann (MkDeonton _ party action due followup lest) ->
    continueBackward (ValObligation env (Left party) action (Left due) (fromMaybe fulfilExpr followup) lest)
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
  Concat _ann [] ->
    continueBackward (ValString "")
  Concat _ann (e : es) -> do
    pushFrame (ConcatFrame [] es env)
    continueExpr env e
  AsString _ann e -> do
    pushFrame AsStringFrame
    continueExpr env e
  Breach _ann mParty mReason -> do
    -- Explicit breach terminal clause - immediately produces a breach value
    mPartyRef <- traverse (\p -> allocate_ p env) mParty
    mReasonRef <- traverse (\r -> allocate_ r env) mReason
    let reason = ExplicitBreach mPartyRef mReasonRef Nothing
    -- the step log: a terminal, not an obligation; the blame is peeked, never forced
    whenDeonticLog \ _ -> do
      summary <- breachSummary reason
      tellDeonticStep (terminalStep (Breached summary))
    continueBackward (ValBreached reason)
  -- REFUSE only ever reaches 'forwardExpr' when the machine actually REDUCES
  -- it, so a refusal inside an unforced thunk is never entered. That is what
  -- makes @FALSE AND <refusing>@ answer FALSE while @<refusing> AND FALSE@
  -- refuses: the type checker reads AND as an application of the builtin
  -- AND, which 'andValClosure' evaluates as an 'IfThenElse' whose scrutinee
  -- is forced first.
  Refuse _ann (Lit _ (StringLit _ txt)) ->
    refuseWith (MkRefusal txt)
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

backward :: WHNF -> Machine Config
backward val = withPoppedFrame $ \ case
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
  Just (BinBuiltin1 binOp r) -> do
    pushFrame (BinBuiltin2 binOp val)
    continueRef r
  Just (BinBuiltin2 binOp val1) ->
    runBinOp binOp val1 val
  Just f@(App1 rs mTy) -> do
    case val of
      ValClosure givens e env' -> do
        keyOperandArguments rs
        env'' <- matchGivens givens f rs
        continueExpr (Map.union env'' env') e
      ValUnappliedConstructor r ->
        continueBackward (ValConstructor r rs)
      ValObligation env party act due followup lest -> do
        (time, events) <- case rs of
          [t, r] -> pure (t, r)
          rs' -> internalException $ RuntimeTypeError $
            "expected a time stamp, and a list of events but found: " <> foldMap prettyLayout rs'
        norm <- armNormKey env party act
        pushFrame (ContractFrame (Contract1 ScrutinizeEvents {..}))
        continueRef events
      ValROp env op rexpr1 rexpr2 -> do
        -- make sure to reassemble the operation after returning
        pushFrame $ ContractFrame $ RBinOp1 MkRBinOp1 {args = rs, record1 = [], ..}
        -- apply the arguments of the left hand expression to the
        -- expression, once it is a rule (see 'applyOperand')
        pushFrame (ContractFrame (ROperand rs))
        maybeEvaluate env rexpr1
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
      ValFulfilled -> continueBackward ValFulfilled
      -- A declared breach takes its effective instant from the clock of the
      -- hand-off that reached it: the deadline (no earlier than the clock the
      -- failed obligation counts from) under a LEST or a kept SHANT's HENCE, the
      -- violating stamp under a SHANT's LEST, the act's stamp under a HENCE,
      -- the start of a run at the top. Here, where every contract value meets
      -- its @[time, events]@, is the one place every route to a BREACH passes.
      -- The clock is forced, and the stamp goes on a FRESH value: a @BREACH@
      -- shared by two continuations is one cached thunk, reached at two
      -- clocks.
      ValBreached r
        | isUntimed r, [t, evs] <- rs -> do
            pushFrame (ContractFrame (StampBreach StampBreachFrame {reason = r, eventsRef = evs}))
            continueRef t
        | otherwise -> continueBackward (ValBreached r)
      ValAssumed r ->
        stuckOnAssumed r -- TODO: we can do better here
      res -> internalException (RuntimeTypeError $ "expected a function but found: " <> prettyLayout res)
  Just (IfThenElse1 e2 e3 env) ->
    case val of
      ValBool True -> continueExpr env e2
      ValBool False -> continueExpr env e3

      ValAssumed r -> stuckOnAssumed r

      _ -> notUsable val "a condition" $
        "expected a BOOLEAN but found: " <> prettyLayout val <> " when evaluating IF-THEN-ELSE"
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
      -- An ASSUMEd value is not known to be any constructor, so it neither
      -- matches nor fails to: falling through to the next branch (or to
      -- OTHERWISE) would answer for a value nobody supplied.
      ValAssumed r -> stuckOnAssumed r
      _ ->
        patternMatchFailure
  Just (PatCons0 p1 env p2) -> do
    case val of
      ValCons rf1 rf2 -> do
        pushFrame (PatCons1 rf2 env p2)
        continuePattern rf1 env p1
      ValAssumed r -> stuckOnAssumed r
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
      ValAssumed r -> stuckOnAssumed r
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
    pushFrame (PatLit1 val)
    continueExpr env lit
  Just (PatLit1 lit) -> do
    pushFrame PatLit2
    runBinOpEquals lit val
  Just PatLit2 ->
    case val of
      -- NOTE: in future, we may give the pattern that was matched a name, potentially
      ValBool True -> continueBackward $ ValEnvironment emptyEnvironment
      ValBool False -> patternMatchFailure
      _ -> internalException $ RuntimeTypeError $
        "expected a boolean but found: " <> prettyLayout val <> " while matching literal pattern"
  Just (EqConstructor1 rf rfs) -> do
    pushFrame (EqConstructor2 val rfs)
    continueRef rf
  Just (EqConstructor2 val1 rfs) -> do
    pushFrame (EqConstructor3 rfs)
    runBinOpEquals val1 val
  Just (EqConstructor3 rfs) ->
    case boolView val of
      Just False -> continueBackward $ valBool False
      Just True ->
        case rfs of
          [] -> continueBackward $ valBool True
          ((r1, r2) : rfs') -> do
            pushFrame (EqConstructor1 r2 rfs')
            continueRef r1
      Nothing -> internalException $ RuntimeTypeError $
        "expected a BOOLEAN but found: " <> prettyLayout val <> " when testing equality"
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
  Just (JsonEncodeEvent1 party act time) -> do
    party' <- nobodyAsNothing val party
    pushFrame (JsonEncodeEvent2 party' act time)
    continueRef act
  Just (JsonEncodeEvent2 party act time) -> do
    act' <- nobodyAsNothing val act
    pushFrame (JsonEncodeConstructorFrame [] "party" [("action", act'), ("at", time)])
    pushFrame (UnaryBuiltin0 UnaryJsonEncode Nothing)
    continueRef party
  Just (UpdateThunk _ rf) -> do
    updateThunkToWHNF rf val
    continueBackward val
  Just (ContractFrame (RBinOp1 frame)) -> do
    val' <- recordOperand frame.record1 val
    backwardContractFrame val' (RBinOp1 frame)
  Just (ContractFrame (RBinOp2 frame)) -> do
    val' <- recordOperand frame.record2 val
    -- See NOTE [One residual for the same operand twice].
    same <- liftIO (sameObject frame.rval1 val')
    if same
      then continueBackward val'
      else backwardContractFrame val' (RBinOp2 frame)
  Just (ContractFrame cFrame) -> backwardContractFrame val cFrame

backwardContractFrame :: Value Reference -> ContractFrame -> Machine Config
backwardContractFrame val = \ case
  Contract1 ScrutinizeEvents {..} -> do
    case val of
      ValCons e es -> do
        ev'reoffered <- isReoffered e
        pushCFrame (Contract2 ScrutinizeEvent {events = es, ..})
        continueRef e
      ValNil -> do
        -- the stream ran out; the residual stands. The clock is peeked, not
        -- forced: with no event seen yet it may still be a thunk.
        whenDeonticLog \ _ -> do
          clock <- peekClock time
          tellDeonticStep (plainStep clock Nothing NoEvent norm Waiting)
        continueBackward (ValObligation env party act due followup lest)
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
  Contract4 ScrutinizeDue {..} -> do
    case due of
       Right due' -> do
         pushCFrame (Contract5 CheckTiming {time = val, ..})
         continueBackward due'
       Left (Just due') -> do
         pushCFrame (Contract5 CheckTiming {time = val,..})
         continueExpr env due'
       Left Nothing -> do
         -- NOTE: we skip the timing step, hence we need to immediately update the current time to the event time
         -- because normally the timing check does that.
         pushCFrame (Contract6 PartyWHNF {time = ev'time, ..})
         maybeEvaluate env party
  Contract5 CheckTiming {..} -> do
    stamp <- assertTime ev'time
    due' <- assertTime val
    time' <- assertTime time
    -- NOTE [The entry of an obligation]
    entry <- case due of
      -- no event has been seen yet: the clock it was applied at is its entry
      Left _ -> pure time'
      -- a deadline already worked out: the entry was bound where the first
      -- event was seen, and stays in the environment of what is left when the
      -- events run out
      Right _ -> fromMaybe time' . join <$> traverse peekClock (Map.lookup entryUnique env)
    let
      deadline = time' + due'
      -- NOTE: the new due is the current due minus the time that has passed
      -- by observing the current event e.g. if the thing
      -- was due within 3, then if the last current time
      -- is 2, and we are looking at an event at 3, then
      -- the current time is advances to 3 but the due is
      -- now earlier, it is  due within 2, i.e. 3 - (3 - 2)
      newDue = due' - (stamp - time')
    -- NOTE: the deadline comparison is strict: an event arriving EXACTLY at
    -- the deadline instant is timely; expiry requires stamp strictly greater.
    -- doc/reference/regulative/consequences.md speaks of the deadline
    -- passing, which at the boundary instant it has not yet done.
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
      -- reparation it was authored for, if it falls inside that reparation's
      -- own window.
      --
      -- The continuation's clock starts at the missed deadline, not at the
      -- event: a party who misses a deadline and goes quiet does not push back
      -- the start of their own cure period, and a kept prohibition was
      -- discharged at the end of its window. Counting from the event would let
      -- a payment thousands of days late discharge a 14-day grace period.
      --
      -- The clock is floored at the entry of the obligation: one that was
      -- already past its deadline when it was entered (a computed negative
      -- WITHIN) fails when it is entered, not before it existed, and its breach
      -- says so ("but was only entered at, and so failed at"), whatever events
      -- come first (NOTE [The entry of an obligation]).
      --
      -- Termination. Because a continuation counts from the missed deadline,
      -- its own deadline can lie BEFORE the re-offered event's stamp, so the
      -- very same event reveals a second expiry, a third, and so on down a
      -- chain of layers. Every one of them is a real obligation whose window
      -- the event is past, and the event must reach the first layer whose
      -- window it is NOT past: that is the layer it can perform, or fail. So a
      -- re-offered copy is ALWAYS handed on to the next layer. A chain of
      -- DISTINCT layers is finite by its syntax. The only chain that does not
      -- end is one that reaches ITSELF without the deadline advancing, a
      -- self-naming rule with a non-positive WITHIN. That is an ill-founded
      -- contract, and the machine refuses it: a copy handed on without the
      -- deadline advancing carries a 'Reoffered' mark with the deadline the
      -- chain has failed to pass and the number of hand-offs in a row that
      -- failed to pass it, and past 'maximumStalledReoffers' of those the walk
      -- stops with 'stalledChainRefusal'.
      --
      -- Only a STALLED hand-off is marked. An unmarked event takes this layer's
      -- clock as its high-water mark: for a copy handed on by a layer whose
      -- deadline advanced, that clock is the deadline it revealed, or later.
      -- So a walk whose deadlines keep advancing, however long, records no
      -- mark. Every copy, stalled or not, is allocated as a REVEALING event
      -- instead ('allocateRevealing'), which only a declared breach reached at
      -- the hand-off reads, to name the event that revealed the miss; that
      -- costs nothing to keep, and is not part of the memo's key.
      then do
        -- the step log: the event revealed the expiry. The obligation does
        -- not take it: it is re-offered to what follows (see 'reoffer'), so
        -- the step only witnesses it. The party is whatever has been forced
        -- by now, never more.
        let expiredStep branch = whenDeonticLog \ _ -> do
              mParty <- peekWHNF ev'party
              ev <- eventKeyAt stamp mParty ev'act
              norm' <- either (const (pure norm)) (`naming` norm) party
              tellDeonticStep (plainStep (Just time') (Just ev) WitnessedOnly norm' (Expired branch deadline))
        let floored = max deadline entry
            reoffer followup' = do
              let highWater = maybe time' (.highWater) ev'reoffered
                  stalled = maybe 0 (.stalled) ev'reoffered
              mark <-
                if deadline > highWater
                  then pure Nothing
                  else if stalled >= maximumStalledReoffers
                    then userException (UserError (stalledChainRefusal highWater stamp))
                    else pure (Just MkReoffered {highWater, stalled = stalled + 1})
              clock <- allocateValue (ValNumber floored)
              ev'timeR <- allocateValue ev'time
              evR <- allocateRevealing (ValEvent ev'party ev'act ev'timeR)
              traverse_ (markReoffered evR) mark
              eventsR <- allocateValue (ValCons evR events)
              continueWithFollowup env followup' eventsR clock
        case act.modal of
          DMustNot -> do
            -- Prohibition was RESPECTED: the prohibited action didn't occur before deadline
            -- Continue with HENCE (followup), which defaults to FULFILLED
            expiredStep ToHence
            reoffer followup
          DMay -> do
            -- Permission was NOT EXERCISED: per the table in consequences.md,
            -- expiry of a MAY routes to LEST (default FULFILLED);
            -- HENCE fires only when the permitted action is taken.
            expiredStep ToLest
            reoffer (fromMaybe fulfilExpr lest)
          _ -> -- DMust, DDo: deadline passed = failure
            case lest of
              Nothing -> do
                -- NOTE: this is not too nice, but not wanting this would require to change `App1` to take MaybeEvaluated's
                -- The breach is observed at the revealing event ('stamp') and
                -- carries the deadline it missed. It took effect at that
                -- deadline, floored as the clock above is.
                partyR <- either (`allocate_` env) allocateValue party
                expiredStep ToBreach
                continueBackward (ValBreached (DeadlineMissed ev'party ev'act stamp partyR act deadline floored))
              Just lestFollowup -> do
                expiredStep ToLest
                reoffer lestFollowup
      else do
        -- NOTE: we have observed the event and do not branch, either, the
        -- only thing that may now happen is that we try a new event. Hence we
        -- drop the ev'time, set our time to ev'time and set our due to the new due
        --
        -- The first event also binds the entry (NOTE [The entry of an
        -- obligation]), so that the residual keeps it.
        env' <- case due of
          Left _ -> do
            entryRef <- allocateValue (ValNumber entry)
            pure (Map.insert entryUnique entryRef env)
          Right _ -> pure env
        pushCFrame (Contract6 PartyWHNF {time = ev'time, due = Right $ ValNumber newDue, env = env', ..})
        maybeEvaluate env party
  Contract6 PartyWHNF {..} -> do
    -- the party is forced now; every later frame's key knows the bearer
    norm' <- bearing val norm
    pushCFrame (Contract7 PartyEqual {party = val, norm = norm', ..})
    continueRef ev'party
  Contract7 PartyEqual {..} -> do
    pushCFrame (Contract8 ScrutinizeParty {ev'party = val, ..})
    runBinOpEquals party val
  Contract8 ScrutinizeParty {..} -> do
    -- the equality at Contract7 has forced the party's fields (all of them on
    -- a match; up to the first difference otherwise), so this is where the key
    -- learns the bearer's comparable name. Peeked, not forced.
    named <- naming party norm
    case val of
      ValBool True -> do
        pushCFrame (Contract11 (ActionDoesn'tmatch {norm = named, ..}))
        pushCFrame (Contract9 ScrutinizeEnvironment {norm = named, ..})
        continuePattern ev'act env act.action
      ValBool False -> do
        whenDeonticLog \ _ -> do
          stamp <- assertTime time
          ev <- eventKeyAt stamp (Just ev'party) ev'act
          tellDeonticStep (plainStep (Just stamp) (Just ev) WitnessedOnly named PartyMismatch)
        newTime <- allocateValue time
        tryNextEvent ScrutinizeEvents {party = Right party, time = newTime, norm = named, ..} events
      _ -> internalException $ RuntimeTypeError $
        "expected BOOLEAN but found: " <> prettyLayout val
  Contract11 ActionDoesn'tmatch {} ->
    -- NOTE: this is a "guard frame" which only matters if we're unwinding the stack after a pattern match failure
    continueBackward val
  Contract9 ScrutinizeEnvironment {..} ->
    case val of
      ValEnvironment henceEnv -> do
        pushCFrame $ Contract10 ScrutinizeActions {..}
        continueExpr (env `Map.union` henceEnv) (fromMaybe trueExpr act.provided)
      _ -> internalException $ RuntimeTypeError $
        "expected environment but found: " <> prettyLayout val
  Contract10 ScrutinizeActions {..} ->
    case val of
      ValBool True -> do
        -- the step log: the match, routed per modal, logged before the
        -- continuation is entered so the log reads in machine order
        let matchedStep branch = whenDeonticLog \ _ -> do
              stamp <- assertTime time
              ev <- eventKeyAt stamp (Just ev'party) ev'act
              tellDeonticStep (plainStep (Just stamp) (Just ev) Consumed norm (Matched branch))
        -- Action matched! What happens depends on the deontic modal:
        -- MUST/MAY/DO: action done = success → continue with HENCE (followup)
        -- MUST NOT: action done = VIOLATION → continue with LEST (or BREACH if no LEST)
        case act.modal of
          DMustNot -> case lest of
            -- Prohibition violated: action was done, trigger LEST clause
            Just lestFollowup -> do
              matchedStep ToLest
              allocateValue time
                >>= continueWithFollowup (env `Map.union` henceEnv) lestFollowup events
            -- No LEST clause: immediate breach
            Nothing -> do
              matchedStep ToBreach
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
              -- ToJSON instance in L4.Evaluate.ValueLazyJSON). The table in
              -- consequences.md only mandates SHANT+action => LEST/breach and
              -- does not prescribe the breach record's deadline field, so this
              -- does not contradict it. A violation takes effect when it
              -- happens, and is seen then, so the effective instant is the
              -- stamp as well.
              continueBackward (ValBreached (DeadlineMissed ev'partyRef ev'act stamp partyRef act stamp stamp))
          -- MUST, MAY, DO: action done = success
          _ -> do
            matchedStep ToHence
            allocateValue time
              >>= continueWithFollowup (env `Map.union` henceEnv) followup events
      ValBool False -> do
        -- the action matched but the PROVIDED did not hold; next event
        whenDeonticLog \ _ -> do
          stamp <- assertTime time
          ev <- eventKeyAt stamp (Just ev'party) ev'act
          tellDeonticStep (plainStep (Just stamp) (Just ev) WitnessedOnly norm GuardFailed)
        newTime <- allocateValue time
        tryNextEvent ScrutinizeEvents {party = Right party, time = newTime, ..} events
      _ -> notUsable val "a condition" $
        "expected BOOLEAN but found: " <> prettyLayout val
  RBinOp1 MkRBinOp1 {..}
    -- NOTE: this is weirdly asymmetric because
    -- in case of AND we can never abort earlier but have to instead
    -- wait for the left hand side expression to run to observe
    -- how we'll have to do the blame assignment
    | ValROr <- op
    , ValFulfilled <- val -> do
      -- the ROR's commonest success path: the RBinOp2 arm for a fulfilled
      -- LEFT operand is unreachable because of this short-circuit, so the step
      -- is logged here
      joinedStep op JoinFulfilled (Just LeftSide) False
      continueBackward ValFulfilled

  RBinOp1 MkRBinOp1 {..} -> do

    -- push a frame for when the evaluation of the
    -- second argument has completed
    pushCFrame $ RBinOp2 MkRBinOp2 {rval1 = val, record2 = [], ..}
    -- pass the arguments to the regulative expression (see 'applyOperand')
    pushCFrame (ROperand args)
    maybeEvaluate env rexpr2

  ROperand args -> applyOperand val args

  -- The hand-off clock a declared breach takes ('StampBreach'). The breach is
  -- observed at that clock too, unless the stream it was handed starts with a
  -- re-offered event, the one that revealed the miss its LEST (or a kept
  -- SHANT's HENCE) answers, which is then the observation, also for an operand
  -- of a RAND (NOTE [A declared breach in a RAND is observed at the revealing
  -- event]). A clock that is not a number leaves the breach untimed.
  StampBreach StampBreachFrame {..} -> case val of
    ValNumber clock -> do
      revealed <- revealingEvent eventsRef
      let timing = case revealed of
            Just (_, _, stamp) -> Timing {effective = clock, observed = max clock stamp}
            Nothing            -> Timing {effective = clock, observed = clock}
      continueBackward (ValBreached (stampDeclared timing reason))
    _ -> continueBackward (ValBreached reason)

  RBinOp2 MkRBinOp2 {..}
    -- if both obligations have been breached — with ANY mix of breach kinds
    -- (DeadlineMissed / ExplicitBreach) — then the compound is breached:
    -- for RAND because all components must be fulfilled, for ROR because
    -- every alternative has been definitively lost.
    | ValBreached r1 <- rval1
    , ValBreached r2 <- val
    -> do
      -- NOTE: the compound is breached when its operands' failures took
      -- effect, not when the events that revealed them arrived: a RAND at
      -- the EARLIER of the two, because the first failure already loses the
      -- conjunction, and an ROR at the LATER, because that is when the last
      -- alternative missed its chance. The breach is that of the operand that
      -- fixes the instant. If both took effect together, it is the one that
      -- came to light first (the failure shown first), and if both came to
      -- light together too, the left operand. A breach with no instant (a
      -- declared BREACH whose hand-off clock was not a number) comes before
      -- every instant ('datingOperand'), as if it were in effect from the
      -- start. Nothing else decides it, so a chain of RANDs or of RORs gives
      -- the same breach however it is bracketed.
      let (operand, tieBreak) = datingOperand op r1 r2
          (reason, side) = case operand of
            LeftOperand  -> (r1, LeftSide)
            RightOperand -> (r2, RightSide)
      whenDeonticLog \ _ -> do
        summary <- breachSummary reason
        joinedStep op (JoinBreached summary) (Just side) tieBreak
      continueBackward (ValBreached reason)

  RBinOp2 MkRBinOp2 {..}
    | ValFulfilled <- val
    , ValFulfilled <- rval1
    -> do
      joinedStep op JoinFulfilled (Just BothSides) False
      continueBackward ValFulfilled

  -- NOTE: note that blame assignment in the case of AND
  -- operators may be wrong if the events are passed out
  -- of order wrt time

  -- AND
  RBinOp2 MkRBinOp2 {..}
    | ValRAnd <- op
    , ValBreached reason <- rval1
    -- NOTE: we have a breach and we assume that all "previous"
    -- events have been seen, thus this is the "actual" breach
    -- more specifically, with this assumption, there's no
    -- possibility for future events to advance a possible
    -- remaining obligation while changing the blame assignment
    -- (the exception is an operand that is an ROR with an alternative already
    -- lost and another still open: when a later event loses it at this
    -- breach's instant, the alternative that was shown first, if it was shown
    -- before this breach, or with it and stands to the left, is named instead,
    -- as 'datingOperand' orders them. That breach is provisional on
    -- @unstable@, which keeps the open operand and marks the breach; here the
    -- operand is dropped, so a stepped run can differ from one run)
    -> do
      whenDeonticLog \ _ -> do
        summary <- breachSummary reason
        joinedStep op (JoinBreached summary) (Just LeftSide) False
      continueBackward (ValBreached reason)
  RBinOp2 MkRBinOp2 {..}
    | ValRAnd <- op
    , ValBreached reason <- val
    -> do
      whenDeonticLog \ _ -> do
        summary <- breachSummary reason
        joinedStep op (JoinBreached summary) (Just RightSide) False
      continueBackward (ValBreached reason)

  -- OR
  RBinOp2 MkRBinOp2 {..}
    | ValROr <- op
    , ValFulfilled <- val
    -> do
      joinedStep op JoinFulfilled (Just RightSide) False
      continueBackward ValFulfilled
  -- NOTE: unreachable: a fulfilled LEFT operand of an OR never gets past the
  -- RBinOp1 short-circuit above, which is where that step is logged. Kept so
  -- the arms read as the full table.
  RBinOp2 MkRBinOp2 {..}
    | ValROr <- op
    , ValFulfilled <- rval1
    -> do
      joinedStep op JoinFulfilled (Just LeftSide) False
      continueBackward ValFulfilled


  -- NOTE: otherwise, we do not have enough information to do
  -- any reduction of the contract clauses and thus have to return
  -- a value that represents the operator applied to each operand
  RBinOp2 MkRBinOp2 {..} -> do
    joinedStep op JoinPending Nothing False
    internResidual env op rval1 val >>= continueBackward
  where
    tryNextEvent :: ScrutinizeEvents -> Reference -> Machine Config
    tryNextEvent frame events = do
      pushCFrame (Contract1 frame)
      continueRef events

    pushCFrame = pushFrame . ContractFrame

    continueWithFollowup :: Environment -> RExpr -> Reference -> Reference -> Machine Config
    continueWithFollowup env followup events time = do
      pushFrame (App1 [time, events] Nothing)
      continueExpr env followup

    assertTime = \ case
      ValNumber i -> pure i
      v -> notUsable v "a NUMBER" $
        "expected a NUMBER but got: " <> prettyLayout v

-- | Apply an operand of a RAND or ROR, now evaluated to a rule, to the
-- compound's clock and events: from the memo if the same rule has already been
-- applied to the same, and otherwise by evaluating it and recording the
-- result. See NOTE [Applying RAND and ROR operands once].
applyOperand :: WHNF -> [Reference] -> Machine Config
applyOperand rule args = do
  useMemo <- asks (.memoOperands)
  keys <- if useMemo then memoKey rule args else pure []
  case keys of
    [] -> apply
    _ -> do
      memoR <- asks (.contractMemo)
      memo <- liftIO (readIORef memoR)
      let looked = [ (key, lookup key =<< IntMap.lookup (appliedHash key) memo.applied) | key <- keys ]
      case [ result | (_, Just result) <- looked ] of
        result : _ -> do
          -- one application has every key it was given, so the ones that did
          -- not find it are recorded too
          case [ key | (key, Nothing) <- looked ] of
            [] -> pure ()
            missing -> liftIO (insertApplied memoR missing result)
          continueBackward result
        [] -> do
          -- the compound's own frame, just below, records the result when
          -- the operand returns to it
          withPoppedFrame \ case
            Just (ContractFrame (RBinOp1 f)) -> pushFrame (ContractFrame (RBinOp1 f {record1 = keys}))
            Just (ContractFrame (RBinOp2 f)) -> pushFrame (ContractFrame (RBinOp2 f {record2 = keys}))
            Just f -> pushFrame f
            Nothing -> pure ()
          apply
  where
    apply = do
      pushFrame (App1 args Nothing)
      continueBackward rule

-- | NOTE [Keying an operand's arguments before its rule reads them]
--
-- An operand is applied through the memo once it has been evaluated to a rule
-- ('applyOperand'), and evaluating a rule that opens with a guard on its
-- argument, @IF period's year GREATER THAN 2035 THEN FULFILLED ELSE (PARTY ...)@,
-- reads the argument on the way. A value that a function returns, which
-- includes a record that a call builds, has one key before it is evaluated (the
-- call) and another after (what it is made of): see 'referenceKey'. So a rule
-- that guards was keyed by the record, and a rule that does not, applied to the
-- same value, by the call, and the two were applied twice at each window.
--
-- 'keyOperandArguments' keys each argument of the call that makes a rule an
-- operand before the rule can read it, and 'referenceKey' keeps that first key.
-- Both rules are then keyed by the call, and joined, when they pass the
-- argument written the same way. Two rules that pass it in ways that the key
-- tells apart (a call @bump n@ and a sum @n + 1@, or two functions that work
-- out a record) have different first keys, and an argument that the shape
-- cannot read, one nested past 'maximumShapeDepth' or made of more than
-- 'maximumShapeNodes' nodes, is keyed by its reference, which differs at every
-- application. So an application of a rule from such a call has a second key,
-- for those of the arguments that are a number, a text or data: the argument as
-- far as the rules have evaluated it when the application is made
-- ('nowArgumentKeys', with 'evaluatedKey'), when that is not the same as the
-- first. It is joined to an earlier application that has either key, and
-- remembered under both ('insertApplied'). Two expressions with the same shape
-- in the same environment come to the same value, and two values with the same
-- key are equal, so a join by either key is as safe as each.
--
-- A number or a text that a rule has evaluated is keyed by its value, so
-- @bump n@ and @n + 1@ have one key once both rules have read them. A record
-- that a rule has evaluated is keyed by its constructor and its fields, and a
-- field that no rule has read is still the expression that makes it. So two
-- functions that work out the same record are joined only when both
-- applications have evaluated every field that the functions write in
-- different shapes. The monthly contract with one helper that writes the next
-- month as @period's month + 1@ and another that writes it as
-- @(period's month MODULO 12) + 1@, in which each rule checks only
-- @period's year@, is not joined: one late report leaves 1,025 obligations at
-- 12 months late. With the operands written in the call it is joined, and
-- leaves 1, when each rule checks @period's year * 12 + period's month@, and
-- when both rules call the same helper (specs/as-built/eval-breach.md).
--
-- The second key replaces only the arguments of the operand's call. A name that
-- the rule declares from its argument, such as a @WHERE@ that names the next
-- period (@nx MEANS the period after period@, with @LEST (monthly report nx
-- RAND monthly confirmation nx)@), is not one of them and keeps the key of the
-- call that makes it, which names a different helper in each rule. So the same
-- two helpers with the next period, or the operands, named in a @WHERE@ are not
-- joined even when both rules check @period's year * 12 + period's month@: one
-- late report leaves 2,048 obligations at 12 months late, and 1 when both rules
-- call the same helper.
--
-- The call whose arguments are keyed is the one under 'ROperand', whether the
-- operand is the call itself, a call in tail position of a function that the
-- operand is, or a name that a @WHERE@ or @LET@ declares, whose thunk's
-- 'UpdateThunk' frame is looked through. A call that has other frames above
-- 'ROperand' is not keyed first: its arguments have the key they have when the
-- operand is applied, which is by what they are if the rule has evaluated
-- them, and by the call if it has not. Two rules that pass an argument with
-- different first keys, as @bump n@ and @n + 1@ do and @n + 1@ and @1 + n@ do
-- not, are joined only when every rule that uses it has evaluated it, and, for
-- a record, every field that they write in different shapes: only an
-- application that has evaluated the argument has a second key.
-- Working a key out reads thunks and environments and evaluates nothing, so
-- keying an argument early cannot raise an error that the argument would raise
-- or run a call that never ends.
keyOperandArguments :: [Reference] -> Eval ()
keyOperandArguments rs = do
  useMemo <- asks (.memoOperands)
  when useMemo do
    stackRef <- asks (.stack)
    s <- liftIO (readIORef stackRef)
    when (awaitsOperand s.frames && not (null rs)) do
      memoR <- asks (.contractMemo)
      liftIO do
        traverse_ (referenceKey memoR) rs
        atomicModifyIORef' memoR \ m -> (m { primedArgs = rs }, ())

-- | Whether what is being evaluated is the operand of a RAND or ROR: the top
-- frame is 'ROperand', or there are only 'UpdateThunk' frames above it.
--
-- This is asked at every call of a function, in a contract or not, so it reads
-- the top frame only: an 'UpdateThunk' frame holds the answer for the frames
-- below it, which do not change while it is on the stack. Looking through the
-- 'UpdateThunk' frames here instead made a recursion that names its own result,
-- @f n MEANS IF n AT MOST 0 THEN 0 ELSE rest WHERE rest MEANS f (n - 1)@, take
-- the square of its depth: each call leaves one such frame.
awaitsOperand :: [Frame] -> Bool
awaitsOperand = \ case
  ContractFrame (ROperand _) : _ -> True
  UpdateThunk operand _ : _ -> operand
  _ -> False

-- | Push the frame that updates a thunk with what it evaluates to.
pushUpdateThunk :: Reference -> Eval ()
pushUpdateThunk rf = do
  stackRef <- asks (.stack)
  s <- liftIO (readIORef stackRef)
  pushFrame (UpdateThunk (awaitsOperand s.frames) rf)

-- | Record an operand's result in the memo under its key, if it has one, and
-- return the result evaluated, so that an application answered from the memo
-- returns the very object this one does.
recordOperand :: [AppliedKey] -> WHNF -> Eval WHNF
recordOperand [] val = pure val
recordOperand keys val = do
  memoR <- asks (.contractMemo)
  liftIO do
    result <- Control.Exception.evaluate val
    insertApplied memoR keys result
    pure result

-- | Remember an application's result under each of its keys.
insertApplied :: IORef ContractMemo -> [AppliedKey] -> WHNF -> IO ()
insertApplied memoR keys result =
  atomicModifyIORef' memoR \ m ->
    (foldl' (\ m' key -> m' { applied = IntMap.insertWith (<>) (appliedHash key) [(key, result)] m'.applied }) m keys, ())

maybeEvaluate :: Environment -> MaybeEvaluated -> Machine Config
maybeEvaluate env = either (continueExpr env) continueBackward

matchGivens :: GivenSig Resolved -> Frame -> [Reference] -> Machine Environment
matchGivens (MkGivenSig _ann otns) f es = do
  let others = foldMap (either (const []) (\x -> [fst x]) . TypeCheck.isQuantifier) otns
  matchGivens' others f es

matchGivens' :: [Resolved] -> Frame -> [Reference] -> Machine Environment
matchGivens' ns f rs = do
  if length ns == length rs
    then do
      pure $ Map.fromList (zipWith (\ r v -> (getUnique r, v)) ns rs)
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
        userException (WaitUntilPartUsed part ("a value with the field " <> quotedName (MkName emptyAnno field)))
    | otherwise -> userException . MissingField field con =<< peekNF val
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
        then UnmatchedWaitUntil . timeIfKnown <$> peekFieldNF maximumStackSize t
        else UnmatchedValue <$> peekNF val
    _ -> UnmatchedValue <$> peekNF val
 where
  timeIfKnown = \ case
    Omitted   -> Nothing
    MkNF time -> Just (prettyLayout time)

-- | A value as far as it is known, for a message: a part that has not been
-- evaluated is 'Omitted' (printed @...@), unless it is a number or a piece of
-- text as written. Nothing is forced, since the run has already stopped.
peekNF :: WHNF -> Machine NF
peekNF = knownParts maximumStackSize

knownParts :: Int -> WHNF -> Machine NF
knownParts depth val
  | depth <= 0 = pure Omitted
  | otherwise  = MkNF <$> traverse (peekFieldNF (depth - 1)) val

peekFieldNF :: Int -> Reference -> Machine NF
peekFieldNF depth rf = readThunk rf >>= \ case
  WHNF v                      -> knownParts depth v
  Unevaluated _ (Lit _ lit) _ -> knownParts depth =<< runLit lit
  Unevaluated {}              -> pure Omitted

-- | The party or the action of a WAITUNTIL, if this value is one: the two
-- constructors that stand in an event whatever its party and action types are
-- ('ValNeverMatchesParty', 'ValNeverMatchesAct').
waitUntilPart :: WHNF -> Maybe Text
waitUntilPart = \ case
  ValNeverMatchesParty -> Just "party"
  ValNeverMatchesAct   -> Just "action"
  _                    -> Nothing

-- | Stops the run on a value that is not of the kind the machine needs. The
-- type checker rules that out, so it is an internal error, with the message
-- given; but not of the party or the action of a WAITUNTIL, which have the
-- types a rule declares for its events and are no value of them
-- (legalese/l4-ide#1163). The rule's author is told that, and what the rule
-- used it as.
notUsable :: WHNF -> Text -> Text -> Machine a
notUsable val purpose msg = case waitUntilPart val of
  Just part -> userException (WaitUntilPartUsed part purpose)
  Nothing   -> internalException (RuntimeTypeError msg)

matchBranches :: Maybe PmSynthetic -> Reference -> Environment -> [Branch Resolved] -> Machine Config
matchBranches generated scrutinee _env [] =
  -- The failed branch matches have forced the scrutinee, so its value is there
  -- to show; a CONSIDER with no branches at all has not looked at it.
  readThunk scrutinee >>= \ case
    WHNF val      -> noBranchFor generated val
    Unevaluated{} -> userException (NonExhaustivePatterns Nothing (UnmatchedValue Omitted))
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
    -- the step log: the action pattern did not match; next event
    whenDeonticLog \ _ -> do
      stamp <- case time of
        ValNumber t -> pure t
        v -> internalException $ RuntimeTypeError $ "expected a NUMBER but got: " <> prettyLayout v
      ev <- eventKeyAt stamp (Just ev'party) ev'act
      tellDeonticStep (plainStep (Just stamp) (Just ev) WitnessedOnly norm ActionMismatch)
    newTime <- allocateValue time
    pushFrame $ ContractFrame $ Contract1 ScrutinizeEvents {party = Right party, time = newTime, ..}
    continueRef events
  Just _ ->
    patternMatchFailure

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

expectNumber :: WHNF -> Machine Rational
expectNumber = \ case
  ValNumber f -> pure f
  -- an ASSUMEd value is waiting for an input, not of the wrong type
  ValAssumed r -> stuckOnAssumed r
  v -> notUsable v "a NUMBER" $ "expected a NUMBER but got: " <> prettyLayout v

expectString :: WHNF -> Machine Text
expectString = \ case
  ValString f -> pure f
  ValAssumed r -> stuckOnAssumed r
  v -> notUsable v "a STRING" $ "expected a STRING but got: " <> prettyLayout v

expectDateValue :: WHNF -> Machine Time.Day
expectDateValue = \ case
  ValDate d -> pure d
  ValAssumed r -> stuckOnAssumed r
  ValNumber serial -> pure (Time.utctDay (serialToUTCTime serial))
  v -> notUsable v "a DATE" $ "expected a DATE but got: " <> prettyLayout v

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
  -- "2026-01-31", "10:30:00", and the instant in UTC, "2026-01-31T02:30:00Z"
  ValDate day -> pure $ aesonText day
  ValTime tod -> pure $ aesonText tod
  ValDateTime utc _tzName -> pure $ aesonText utc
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
  val -> internalException $ RuntimeTypeError $ "Cannot encode value to JSON: " <> prettyLayout val
  where
    aesonText :: Aeson.ToJSON a => a -> Text
    aesonText = TE.decodeUtf8 . BSL.toStrict . Aeson.encode

-- | The text of a JSON string or of an object's key, without its quotes.
escapeJson :: Text -> Text
escapeJson = Text.concatMap \case
  '"' -> "\\\""
  '\\' -> "\\\\"
  '\n' -> "\\n"
  '\r' -> "\\r"
  '\t' -> "\\t"
  c -> Text.singleton c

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
      l4Value <- jsonValueToWHNFTyped jsonValue ty
      valueRef <- allocateValue l4Value
      pure $ ValConstructor TypeCheck.rightRef [valueRef]

-- | Convert Aeson Value to L4 WHNF using type information
-- This function recursively handles nested structures: lists of records, records containing records, etc.
jsonValueToWHNFTyped :: Aeson.Value -> Type' Resolved -> Machine WHNF
jsonValueToWHNFTyped jsonValue ty0 = do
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
            jsonListToWHNFTyped values elementType
          _ -> do
            userException $ UserError $
              "Expected JSON array to decode to LIST type, but got: " <> jsonForMessage jsonValue

    -- Handle MAYBE α
    TyApp _anno maybeRef [innerType]
      | nameToText (TypeCheck.getName maybeRef) == "MAYBE" -> do
        case jsonValue of
          Aeson.Null ->
            -- JSON null maps to NOTHING
            pure $ ValConstructor TypeCheck.nothingRef []
          _ -> do
            -- Non-null value: decode and wrap in JUST
            innerVal <- jsonValueToWHNFTyped jsonValue innerType
            innerRef <- allocateValue innerVal
            pure $ ValConstructor TypeCheck.justRef [innerRef]

    -- An EITHER is read only in the form the service publishes, {"LEFT": [v]}
    -- or {"RIGHT": [v]} (card J3, option B). Anything else, a bare value or an
    -- object with both keys or neither, is refused, as a value of the wrong
    -- JSON type is for a NUMBER: read without its side, it reached the rule
    -- as a value its type does not allow, and a CONSIDER on it fell through to
    -- its OTHERWISE (review of #779, 2026-11-17). JSONENCODE writes
    -- {"RIGHT": v}, without the array, which is refused too.
    TyApp _anno eitherRef [leftType, rightType]
      | getUnique eitherRef == TypeCheck.eitherUnique ->
        case eitherSide jsonValue of
          Just (conRef, sideType, v) -> do
            sideVal <- jsonValueToWHNFTyped v sideType
            sideRef <- allocateValue sideVal
            pure $ ValConstructor conRef [sideRef]
          Nothing ->
            userException $ UserError $
              "Expected an EITHER written {\"LEFT\": [value]} or {\"RIGHT\": [value]} but got: " <> jsonForMessage jsonValue
      where
        eitherSide = \case
          Aeson.Object obj
            | [(key, Aeson.Array vec)] <- KeyMap.toList obj
            , [v] <- Vector.toList vec ->
                case Key.toText key of
                  "LEFT" -> Just (TypeCheck.leftRef, leftType, v)
                  "RIGHT" -> Just (TypeCheck.rightRef, rightType, v)
                  _ -> Nothing
          _ -> Nothing

    -- An EVENT is read in the form JSONENCODE writes. One with neither a party
    -- nor an action is a WAITUNTIL. One with only one of the two null is read
    -- at the types of its party and its action, so it is refused, unless that
    -- type is a MAYBE: read as an event that nobody acted in, a null left by a
    -- mistake would go unnoticed.
    TyApp _anno eventRef [partyType, actType]
      | getUnique eventRef == TypeCheck.eventUnique ->
        case jsonValue of
          Aeson.Object obj
            | Just Aeson.Null <- KeyMap.lookup "party" obj
            , Just Aeson.Null <- KeyMap.lookup "action" obj -> do
                party <- allocateValue ValNeverMatchesParty
                act <- allocateValue ValNeverMatchesAct
                at <- decodeFields [timeField] obj
                pure $ ValConstructor TypeCheck.eventCRef (party : act : at)
            | otherwise ->
                ValConstructor TypeCheck.eventCRef
                  <$> decodeFields [("party", partyType), ("action", actType), timeField] obj
          _ ->
            userException $ UserError $
              "Expected an EVENT written {\"party\": ..., \"action\": ..., \"at\": ...} but got: " <> jsonForMessage jsonValue
      where
        timeField = ("at", TypeCheck.number)

    -- A declared type given types (Box OF NUMBER): read as the type is, with
    -- what it is given put in place of its parameters in each constructor's
    -- fields (review of #779, 2026-11-20: without them, every form of such a
    -- type that the schemas publish decoded to NOTHING).
    TyApp _anno tyRef args@(_ : _) -> jsonValueToDeclared tyRef args jsonValue

    -- Handle custom record types and primitives: TyApp conRef []
    TyApp _anno tyRef [] -> do
      let typeName = nameToText (TypeCheck.getName tyRef)

      -- Handle primitive types first
      case typeName of
        "STRING" -> do
          case jsonValue of
            Aeson.String s -> pure $ ValString s
            _ -> userException $ UserError $
                  "Expected JSON string but got: " <> jsonForMessage jsonValue
        "NUMBER" -> do
          case jsonValue of
            Aeson.Number _ -> jsonNumberToWHNF jsonValue
            _ -> userException $ UserError $
                  "Expected JSON number but got: " <> jsonForMessage jsonValue
        "BOOLEAN" -> do
          case jsonValue of
            Aeson.Bool b -> pure $ if b then ValBool True else ValBool False
            _ -> userException $ UserError $
                  "Expected JSON boolean but got: " <> jsonForMessage jsonValue
        "DATE" -> do
          -- DATE fields in JSON should be ISO-8601 strings (YYYY-MM-DD)
          case jsonValue of
            Aeson.String s -> do
              case jsonDateText s of
                Just day -> pure $ ValDate day
                Nothing -> userException $ UserError $
                  "Could not parse date string '" <> s <> "'. Expected format: YYYY-MM-DD"
            _ -> userException $ UserError $
                  "Expected JSON string for DATE field but got: " <> jsonForMessage jsonValue
        "TIME" -> do
          -- TIME fields in JSON should be strings (HH:MM:SS or HH:MM)
          case jsonValue of
            Aeson.String s -> do
              case jsonTimeText s of
                Just tod -> pure $ ValTime tod
                Nothing -> userException $ UserError $
                  "Could not parse time string '" <> s <> "'. Expected format: HH:MM:SS or HH:MM"
            _ -> userException $ UserError $
                  "Expected JSON string for TIME field but got: " <> jsonForMessage jsonValue
        "DATETIME" -> do
          -- DATETIME fields in JSON should be ISO-8601 strings
          case jsonValue of
            Aeson.String s -> do
              zone <- documentZone
              readDatetimeText zone s >>= \case
                Just datetime -> pure datetime
                Nothing -> userException $ UserError $
                  "Could not parse datetime string '" <> s <> "'. Expected ISO-8601 format: YYYY-MM-DDTHH:MM:SSZ"
            _ -> userException $ UserError $
                  "Expected JSON string for DATETIME field but got: " <> jsonForMessage jsonValue

        -- Not a primitive, check if it's a custom record type
        _ -> jsonValueToDeclared tyRef [] jsonValue

    -- For other types, fall back to generic decoding
    _ -> jsonValueToWHNF jsonValue

-- | A value of a declared type, given what the type is given ('instantiate').
jsonValueToDeclared :: Resolved -> [Type' Resolved] -> Aeson.Value -> Machine WHNF
jsonValueToDeclared tyRef args jsonValue = do
          -- For record types, we need to find the constructor with the same name
          entityInfo <- getEntityInfo

          -- First check if this is a type
          case Map.lookup (getUnique tyRef) entityInfo of
            Nothing ->
              jsonValueToWHNF jsonValue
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
                  jsonValueToTagged typeNameRef ctors jsonValue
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
                  jsonValueToEnumeration typeNameRef ctors jsonValue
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
                -- the table does not know. It is read as JSON is read without
                -- a type, as it was (assumed, not ruled).
                Nothing -> jsonValueToWHNF jsonValue
                Just (conUnique, conName, conType) -> do
                  -- Construct a Resolved reference for the constructor
                  let conRef = Def conUnique conName
                  case jsonValue of
                    Aeson.Object obj -> decodeConstructorFields conRef conType obj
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
                            "Expected a `" <> typeText <> "` written as the string \"" <> typeText
                              <> "\", the name of its constructor, but got: " <> jsonForMessage jsonValue
                      | otherwise -> do
                          fields <- extractFieldNamesAndTypes conType
                          userException $ UserError $
                            "Expected a `" <> typeText <> "` written as an object of its fields ("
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

-- | Whether JSONENCODE writes the fields of a constructor, given the
-- constructor's type, under its name: when its type is not a record. That is
-- the form 'jsonValueToDeclared' reads.
writtenTagged :: EntityInfo -> Type' Resolved -> Bool
writtenTagged entityInfo conType = case conType of
  Forall _ _ t -> writtenTagged entityInfo t
  Fun _ _ t -> writtenTagged entityInfo t
  TyApp _ tyRef _
    | Just (typeName, _) <- Map.lookup (getUnique tyRef) entityInfo ->
        not (isRecordShaped typeName (constructorsOf entityInfo tyRef))
  _ -> False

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
-- its constructors.
jsonValueToEnumeration :: Name -> [(Unique, Name, Type' Resolved)] -> Aeson.Value -> Machine WHNF
jsonValueToEnumeration typeName ctors jsonValue = case jsonValue of
  Aeson.String s
    | (u, n, _) : _ <- [ c | c@(_, n, _) <- ctors, conText n == s ] ->
        pure (ValConstructor (Def u n) [])
  _ -> userException $ UserError $
    "Expected a `" <> conText typeName <> "` written as " <> theNames <> ", but got: " <> jsonForMessage jsonValue
 where
  conText n = nameToText (TypeCheck.getName n)
  quoted = [ "\"" <> conText n <> "\"" | (_, n, _) <- ctors ]
  theNames = case quoted of
    [one] -> "the string " <> one <> ", the name of its constructor"
    _ -> "one of the strings " <> Text.intercalate ", " quoted <> ", the names of its constructors"

-- | A value of a type written tagged (see 'jsonValueToWHNFTyped').
jsonValueToTagged :: Name -> [(Unique, Name, Type' Resolved)] -> Aeson.Value -> Machine WHNF
jsonValueToTagged typeName ctors jsonValue = case jsonValue of
  Aeson.String s
    | Just (u, n, conType) <- byName s ->
        if carriesFields conType
          then userException $ UserError $
            "The constructor `" <> s <> "` carries fields, so it is written {\"" <> s <> "\": {its fields}}, but got: " <> jsonForMessage jsonValue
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
        decodeConstructorFields (Def u n) conType inner
  _ -> userException $ UserError $
    "Expected a `" <> nameToText (TypeCheck.getName typeName) <> "` written as the name of a constructor that carries no fields ("
      <> Text.intercalate ", " [ conText n | (_, n, t) <- ctors, not (carriesFields t) ]
      <> ") or as {\"<constructor>\": {its fields}} for one that does ("
      <> Text.intercalate ", " [ conText n | (_, n, t) <- ctors, carriesFields t ]
      <> "), but got: " <> jsonForMessage jsonValue
 where
  conText n = nameToText (TypeCheck.getName n)
  byName s = listToMaybe [ c | c@(_, n, _) <- ctors, conText n == s ]
  carriesFields = \case
    Forall _ _ t -> carriesFields t
    Fun {} -> True
    _ -> False

-- | A JSON value as it is written, compactly, for an error message: the value
-- a reader refused, which the caller sent as JSON and should see as JSON, not
-- in Haskell's notation (@Object (fromList [...])@; review of #779,
-- 2026-11-20). A value longer than 'jsonInMessageLimit' characters is cut
-- there, and the message says so, and how long it was.
jsonForMessage :: Aeson.Value -> Text
jsonForMessage v
  | Text.length t <= jsonInMessageLimit = t
  | otherwise =
      Text.take jsonInMessageLimit t
        <> "... (the first " <> Text.pack (show jsonInMessageLimit)
        <> " of " <> Text.pack (show (Text.length t)) <> " characters)"
 where
  t = TE.decodeUtf8 (BSL.toStrict (Aeson.encode v))

-- | How much of a refused JSON value an error message shows.
jsonInMessageLimit :: Int
jsonInMessageLimit = 200

-- | A constructor's fields, read by name from a JSON object, each by its type.
-- A MAYBE field that is missing is NOTHING; extra keys are ignored.
decodeConstructorFields :: Resolved -> Type' Resolved -> Aeson.Object -> Machine WHNF
decodeConstructorFields conRef conType obj = do
  -- Extract BOTH field names AND types from the constructor type
  fieldNamesAndTypes <- extractFieldNamesAndTypes conType
  -- Construct the record with the decoded fields
  ValConstructor conRef <$> decodeFields fieldNamesAndTypes obj

-- | Decode each field from the JSON object WITH TYPE INFORMATION
-- Note: We ignore extra fields in the JSON (Postel's Law)
decodeFields :: [(Text, Type' Resolved)] -> Aeson.Object -> Machine [Reference]
decodeFields fieldNamesAndTypes obj =
  forM fieldNamesAndTypes $ \(fieldName, fieldType0) -> do
    -- a synonym for MAYBE is a MAYBE: expand before deciding
    fieldType <- expandTypeSynonyms fieldType0
    case KeyMap.lookup (Key.fromText fieldName) obj of
      Nothing
        | isMaybeFieldTy fieldType ->
          -- MAYBE field missing in JSON: treat as NOTHING
          allocateValue $ ValConstructor TypeCheck.nothingRef []
        | otherwise -> do
          -- Required field missing in JSON: error
          userException $ UserError $
            "Missing required field '" <> fieldName <> "' in JSON object"
      Just fieldValue -> do
        -- RECURSIVELY decode the field value WITH TYPE INFORMATION
        fieldWHNF <- jsonValueToWHNFTyped fieldValue fieldType
        allocateValue fieldWHNF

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
jsonListToWHNFTyped :: [Aeson.Value] -> Type' Resolved -> Machine WHNF
jsonListToWHNFTyped [] _elementType = pure ValNil
jsonListToWHNFTyped (x:xs) elementType = do
  headVal <- jsonValueToWHNFTyped x elementType
  headRef <- allocateValue headVal
  tailVal <- jsonListToWHNFTyped xs elementType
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
-- ('powerOverflows').
decodeJsonText :: Text -> Machine (Either String Aeson.Value)
decodeJsonText json = case overflowing json of
  Just n -> userException $ UserError $ numberExpected <> ", but got: " <> n
  Nothing -> pure (Aeson.eitherDecodeStrict' (TE.encodeUtf8 json))
 where
  overflowing t = case Text.uncons next of
    Nothing -> Nothing
    Just ('"', inside) -> overflowing (afterString inside)
    _ | powerOverflows number -> Just number
      | otherwise -> overflowing after
   where
    next = Text.dropWhile (\c -> c /= '"' && not (Char.isDigit c)) t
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
    then userException (RequestNotMade "POST")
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
  _ ->
    incompatible
  where
    incompatible = case waitUntilPart val of
      Just part -> userException (WaitUntilPartUsed part "text")
      Nothing ->
        userException $ UserError $
          "AS STRING/TOSTRING can only convert NUMBER, BOOLEAN, DATE, TIME, DATETIME, or STRING to STRING, but found: " <> prettyLayout val

isDateConstructor :: Resolved -> Bool
isDateConstructor con =
  Text.toUpper (nameToText (TypeCheck.getName con)) == "DATE"

runDateToString :: Rational -> Rational -> Rational -> Machine Config
runDateToString dayNum monthNum yearNum = do
  dayInt <- expectWhole "Expected an integer day" dayNum
  monthInt <- expectWhole "Expected an integer month" monthNum
  yearInt <- expectWhole "Expected an integer year" yearNum
  continueBackward $ ValString (formatDateParts yearInt monthInt dayInt)

-- | The party or the action of an event, for its JSON: that of a WAITUNTIL,
-- which nobody acted in, is written as NOTHING is, null.
nobodyAsNothing :: WHNF -> Reference -> Machine Reference
nobodyAsNothing val part
  | isJust (waitUntilPart val) = allocateValue (ValConstructor TypeCheck.nothingRef [])
  | otherwise                  = pure part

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
        -- EVENT is builtin and its arguments have no names to take from its
        -- type, so they are given here.
        ValEvent party act time -> do
          pushFrame (JsonEncodeEvent1 party act time)
          continueRef party
        ValConstructor conRef fields -> do
          -- Encode record constructors as JSON objects with field names
          entityInfo <- getEntityInfo
          case Map.lookup (getUnique conRef) entityInfo of
            Nothing ->
              notUsable es "JSON" $ "Cannot find constructor in entity info: " <> nameToText (TypeCheck.getName conRef)
            Just (_name, checkEntity) -> case checkEntity of
              TypeCheck.KnownTerm conType Constructor -> do
                -- Extract field names from the constructor's function type
                fieldNames <- extractFieldNames conType
                case (fieldNames, fields) of
                 ([], [field]) -> do
                  -- One argument without a name, as in LEFT x and RIGHT x:
                  -- an object keyed by the constructor, {"LEFT": x}, so the
                  -- two sides of an EITHER stay apart.
                  pushFrame (JsonEncodeConstructorFrame [] (nameToText (TypeCheck.getName conRef)) [])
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
                        -- {"payment": {its fields}}, except for a record,
                        -- which is its fields alone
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
#ifdef HTTP_ENABLED
    UnaryFetch -> do
      safe <- getSafeMode
      if safe
        then userException (RequestNotMade "FETCH")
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
      zone <- documentZone
      readDatetimeText zone str >>= continueWithMaybe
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
  if Text.null old
    then userException $ UserError "REPLACE expects a text to look for, and was given an empty one"
    else continueBackward $ ValString (Text.replace old new str)
runTernaryBuiltin TernaryPost val1 val2 val3 = runPost val1 val2 val3
runTernaryBuiltin TernaryDateFromDMY dVal mVal yVal = do
  dNum <- expectNumber dVal
  mNum <- expectNumber mVal
  yNum <- expectNumber yVal
  dInt <- expectWhole "DATE_FROM_DMY expects integer day" dNum
  mInt <- expectWhole "DATE_FROM_DMY expects integer month" mNum
  yInt <- expectWhole "DATE_FROM_DMY expects integer year" yNum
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
      userException (unknownZone tzName)

unknownZone :: Text -> UserEvalException
unknownZone zone = UserError $ "Unknown timezone: '" <> zone <> "'. Use an IANA timezone name like \"Asia/Singapore\" or \"America/New_York\"."

-- | The result of one of the operators of 'arithmetic' on two numbers, or the
-- error for a division or remainder by 0.
arithmeticResult :: BinOp -> Rational -> Rational -> Machine Config
arithmeticResult op x y = case arithmetic op x y of
  Just result -> continueBackward $ ValNumber result
  Nothing -> userException (DivisionByZero op)

runBinOp :: BinOp -> WHNF -> WHNF -> Machine Config
runBinOp BinOpPlus   (ValNumber num1) (ValNumber num2)           = arithmeticResult BinOpPlus num1 num2
runBinOp BinOpMinus  (ValNumber num1) (ValNumber num2)           = arithmeticResult BinOpMinus num1 num2
runBinOp BinOpTimes  (ValNumber num1) (ValNumber num2)           = arithmeticResult BinOpTimes num1 num2
runBinOp BinOpDividedBy (ValNumber num1) (ValNumber num2)        = arithmeticResult BinOpDividedBy num1 num2
runBinOp BinOpModulo    (ValNumber num1) (ValNumber num2)      = do
  _ <- expectInteger BinOpModulo num1
  _ <- expectInteger BinOpModulo num2
  arithmeticResult BinOpModulo num1 num2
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
runBinOp BinOpSplit      (ValString _)    (ValString "")    =
  userException $ UserError "SPLIT expects a text to split at, and was given an empty one"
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
-- DATETIME_FROM_TEXT: STRING → STRING → MAYBE DATETIME
runBinOp BinOpDatetimeFromText (ValString text) (ValString zone)
  | isNothing (tryLoadTZPure zone) = userException (unknownZone zone)
  | otherwise = readDatetimeText zone text >>= continueWithMaybe
runBinOp _op         (ValAssumed r) _e2                          = stuckOnAssumed r
runBinOp _op         _e1 (ValAssumed r)                          = stuckOnAssumed r
runBinOp op          v1               v2
  | Just part <- waitUntilPart v1 <|> waitUntilPart v2           = userException (WaitUntilPartUsed part ("an operand of " <> prettyLayout op))
runBinOp _           _                _                          = internalException (RuntimeTypeError "running bin op with invalid operation / value combination")

runBinOpEquals :: WHNF -> WHNF -> Machine Config
runBinOpEquals (ValNumber num1)        (ValNumber num2) = continueBackward $ valBool $ num1 == num2
runBinOpEquals (ValString str1)        (ValString str2) = continueBackward $ valBool $ str1 == str2
runBinOpEquals (ValDate d1)            (ValDate d2) = continueBackward $ valBool $ d1 == d2
runBinOpEquals (ValTime t1)            (ValTime t2) = continueBackward $ valBool $ t1 == t2
runBinOpEquals (ValDateTime u1 _)      (ValDateTime u2 _) = continueBackward $ valBool $ u1 == u2
runBinOpEquals ValNil                  ValNil           = continueBackward $ valBool True
runBinOpEquals (ValCons r1 rs1)        (ValCons r2 rs2) = do
  pushFrame (EqConstructor1 r2 [(rs1, rs2)])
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
          pushFrame (EqConstructor1 r2 rss)
          continueRef r1
  | otherwise                                           = continueBackward $ ValBool False
-- TODO: we probably also want to check ValObligations for equality
runBinOpEquals (ValAssumed r)          _                = stuckOnAssumed r
-- on either side: a literal pattern compares its literal with the value
runBinOpEquals _                       (ValAssumed r)   = stuckOnAssumed r
-- The party and the act of a WAITUNTIL are two constructors that belong to no
-- declared type, and stand in an event whatever its party and action types
-- are. The constructor clause above compares them with a constructor. Neither
-- is equal to a STRING, a NUMBER, a LIST or any other value that has an
-- equality.
runBinOpEquals v1 v2
  | clockEvent v1 && hasEquality v2 || clockEvent v2 && hasEquality v1
  = continueBackward $ ValBool False
  where
    clockEvent = isJust . waitUntilPart
    -- the value forms that the clauses above compare
    hasEquality = \ case
      ValNumber {}      -> True
      ValString {}      -> True
      ValDate {}        -> True
      ValTime {}        -> True
      ValDateTime {}    -> True
      ValNil            -> True
      ValCons {}        -> True
      ValConstructor {} -> True
      _                 -> False
runBinOpEquals v1                       v2              = userException (EqualityOnUnsupportedType v1 v2)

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
  -- Fast path: thunk updates are monotonic (Unevaluated -> Unevaluated with
  -- more blackhole marks, or Unevaluated -> WHNF, never back), so a thunk
  -- observed in WHNF is final and can be returned from a plain read, without
  -- the atomic read-modify-write and the 'myThreadId' call. Only genuinely
  -- unevaluated thunks take the atomic path below (once each).
  thunk0 <- readThunk rf
  case thunk0 of
    WHNF val -> whnfConfig val
    Unevaluated{} ->
      join $ pokeThunk rf \tid -> \ case
        thunk@(WHNF val) ->
          -- Another thread finished it between our read and the atomic poke.
          (thunk, whnfConfig val)
        thunk@(Unevaluated tids e env)
          | tid `Set.member` tids ->  (thunk, userException (BlackholeForced e))
          | otherwise -> (Unevaluated (Set.insert tid tids) e env, pushUpdateThunk rf *> continueExpr env e)
  where
    whnfConfig :: WHNF -> Machine Config
    whnfConfig val =
      case val of
        ValNullaryBuiltinFun fn -> do
          -- Don't cache nullary builtins (e.g. TIMEZONE, TODAY, NOW) because
          -- their results depend on mutable state (TemporalContext) that can
          -- change between evaluations while the thunk IORef persists in
          -- cached import environments.
          evaluated <- evalNullaryBuiltin fn
          continueBackward evaluated
        _ ->
          continueBackward val

-- | Recursive pre-allocation, used for mutually recursive let-bindings / declarations.
preAllocate :: [Resolved] -> Machine Environment
preAllocate ns = do
  pairs <- traverse preAllocateRef ns
  pure (Map.fromList pairs)

allocate_ :: Expr Resolved -> Environment -> Machine Reference
allocate_ (Var _ann n) env = do
  -- special case where we do not actually need to allocate
  expectTerm env n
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
scanSection (MkSection _ann _mn _maka topdecls) =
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
scanAssume (MkAssume _ann _tysig (MkAppForm _ n _ _) _t) = pure [n]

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

scanConDecl :: ConDecl Resolved -> Machine [Resolved]
scanConDecl (MkConDecl _ann n [])  = pure [n]
scanConDecl (MkConDecl _ann n tns) = pure (n : ((\ (MkTypedName _ n' _ _) -> n') <$> tns))

evalSection :: Environment -> Section Resolved -> Machine [EvalDirective]
evalSection env (MkSection _ann _mn _maka topdecls) =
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
  pure [MkEvalDirective (rangeOf ann) shouldTrace NotAnAssert expr env]
evalDirective env (LazyEvalTrace ann expr) = do
  tracePolicy <- getTracePolicy
  let shouldTrace = case tracePolicy.evaltraceDirectiveTrace of
        TracePolicy.NoTrace -> False
        TracePolicy.CollectTrace _ -> True
  pure [MkEvalDirective (rangeOf ann) shouldTrace NotAnAssert expr env]
evalDirective _env (Check _ann _expr) =
  pure []
evalDirective env (Contract ann expr t evs) =
  evalDirective env . LazyEval ann =<< contractToEvalDirective expr t evs
evalDirective env (Assert ann expr) = do
  tracePolicy <- getTracePolicy
  let shouldTrace = case tracePolicy.evalDirectiveTrace of
        TracePolicy.NoTrace -> False
        TracePolicy.CollectTrace _ -> True
  pure [MkEvalDirective (rangeOf ann) shouldTrace AssertHolds expr env]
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
  pure [MkEvalDirective (rangeOf ann) shouldTrace (AssertRefuses wanted) expr env]

contractToEvalDirective :: Expr Resolved -> Expr Resolved -> [Expr Resolved] -> Machine (Expr Resolved)
contractToEvalDirective contract t evs = do
  pure $ App emptyAnno TypeCheck.evalContractRef [contract, t, evListExpr]
  where
  evListExpr = List emptyAnno $ map eventExpr evs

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
evalAssume env (MkAssume _ann _tysig (MkAppForm _ n []   _maka) _) =
  updateTerm env n (WHNF (ValAssumed n))
evalAssume env (MkAssume _ann _tysig (MkAppForm _ n _args _maka) _) = do
  -- TODO: we should create a given here yielding an assumed, but we currently cannot do that easily,
  -- because we do not have Assumed as an expression, and we also cannot embed values into expressions.
  updateTerm env n (WHNF (ValAssumed n))

updateTerm :: Environment -> Resolved -> Thunk -> Machine ()
updateTerm env n thunk = do
  rf <- expectTerm env n
  updateThunk rf thunk

-- We are assuming that the environment already contains an entry with an address for us.
evalDecide :: Environment -> Decide Resolved -> Machine ()
evalDecide env (MkDecide _ann _tysig (MkAppForm _ n []   _maka) expr) =
  updateTerm env n (Unevaluated Set.empty expr env)
evalDecide env (MkDecide _ann _tysig (MkAppForm _ n args _maka) expr) = do
  let
    v = ValClosure (MkGivenSig emptyAnno ((\ r -> MkOptionallyTypedName emptyAnno r Nothing) <$> args)) expr env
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

evalConDecl :: Environment -> ConDecl Resolved -> Machine ()
evalConDecl env (MkConDecl _ann n []) =
  updateTerm env n (WHNF (ValConstructor n []))
evalConDecl env (MkConDecl _ann n tns) = do
  -- constructor
  updateTerm env n (WHNF (ValUnappliedConstructor n))
  conRef <- ref (TypeCheck.getName n) n
  -- selectors (we need to create fresh names for the lambda abstractions so that every binder is unique)
  traverse_ (\ (i, MkTypedName _ sn _t _) -> do
    arg    <- def (TypeCheck.getName n)
    argRef <- ref (TypeCheck.getName n) arg
    args <- traverse (def . TypeCheck.getName) tns
    body <- ref (TypeCheck.getName sn) (args !! i)
    let
      sel =
        ValClosure
          (MkGivenSig emptyAnno [MkOptionallyTypedName emptyAnno arg Nothing])      -- \ x ->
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

falseExpr :: Expr Resolved
falseExpr = App emptyAnno TypeCheck.falseRef []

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
  ad <- def na
  bd <- def nb
  cd <- def nc
  ar <- ref na ad
  br <- ref nb bd
  cr <- ref nc cd

  pure $ ValClosure
    (MkGivenSig emptyAnno
      [ MkOptionallyTypedName emptyAnno ad Nothing
      , MkOptionallyTypedName emptyAnno bd Nothing
      , MkOptionallyTypedName emptyAnno cd Nothing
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
    (MkGivenSig emptyAnno [MkOptionallyTypedName emptyAnno ad Nothing])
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
-- A sum rather than a Boolean, so that every consumer decides what
-- @#ASSERT REFUSED@ means rather than inheriting the plain assertion's answer.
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
  dateFromTextRef <- allocateValue (ValUnaryBuiltinFun UnaryDateValue)
  dateSerialRef <- allocateValue (ValUnaryBuiltinFun UnaryDateSerial)
  dateFromSerialRef <- allocateValue (ValUnaryBuiltinFun UnaryDateFromSerial)
  dateFromDMYRef <- allocateValue (ValTernaryBuiltinFun TernaryDateFromDMY)
  dateDayRef <- allocateValue (ValUnaryBuiltinFun UnaryDateDay)
  dateMonthRef <- allocateValue (ValUnaryBuiltinFun UnaryDateMonth)
  dateYearRef <- allocateValue (ValUnaryBuiltinFun UnaryDateYear)
  timeValueRef <- allocateValue (ValUnaryBuiltinFun UnaryTimeValue)
  fulfilRef <- allocateValue ValFulfilled
  neverMatchesPartyRef <- allocateValue ValNeverMatchesParty
  neverMatchesActRef <- allocateValue ValNeverMatchesAct
  waitUntilRef <- allocateValue =<< waitUntilVal eventCRef neverMatchesPartyRef neverMatchesActRef
  andRef <- allocateValue =<< andValClosure trueRef falseRef
  orRef <- allocateValue =<< orValClosure trueRef falseRef
  impliesRef <- allocateValue =<< impliesValClosure trueRef falseRef
  notRef <- allocateValue =<< notValClosure trueRef falseRef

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
      , (TypeCheck.dateFromTextUnique, dateFromTextRef)
      , (TypeCheck.dateSerialUnique, dateSerialRef)
      , (TypeCheck.dateFromSerialUnique, dateFromSerialRef)
      , (TypeCheck.dateFromDMYUnique, dateFromDMYRef)
      , (TypeCheck.dateDayUnique, dateDayRef)
      , (TypeCheck.dateMonthUnique, dateMonthRef)
      , (TypeCheck.dateYearUnique, dateYearRef)
      , (TypeCheck.timeValueFractionUnique, timeValueRef)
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
      -- TIMEZONE
      , (TypeCheck.timezoneUnique, timezoneRef)
      -- Ternary string functions
      , (TypeCheck.substringUnique, substringRef)
      , (TypeCheck.replaceUnique, replaceRef)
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
      , (BinOpDatetimeFromText, [TypeCheck.datetimeFromTextUnique])
      ]
  , unique <- uniques
  ]

----------------------------------------------------------------------------
-- Clock & parsing utilities
----------------------------------------------------------------------------

evalNullaryBuiltin :: NullaryBuiltinFun -> Machine WHNF
evalNullaryBuiltin = \case
  NullaryTodaySerial -> do
    tc <- getTemporalContext
    case tc.tcDocumentTimezone of
      Just tzName -> do
        mTz <- liftIO $ tryLoadTZ (Text.unpack tzName)
        case mTz of
          Just tz -> do
            let localTime = TZ.utcToLocalTimeTZ tz tc.tcSystemTime
                todayDay = localDay localTime
            pure $ ValDate todayDay
          Nothing ->
            userException $ UserError $
              "Could not load timezone '" <> tzName <> "' for TODAY."
      Nothing ->
        userException $ UserError
          "TIMEZONE is not declared. TODAY requires 'TIMEZONE IS \"<IANA timezone>\"' in your document."
  NullaryNowSerial -> do
    tc <- getTemporalContext
    let tzName = fromMaybe "Etc/UTC" tc.tcDocumentTimezone
    pure $ ValDateTime tc.tcSystemTime tzName
  NullaryTimezone -> do
    tc <- getTemporalContext
    case tc.tcDocumentTimezone of
      Just tzName -> pure $ ValString tzName
      Nothing ->
        userException $ UserError
          "TIMEZONE is not declared. Add 'TIMEZONE IS \"<IANA timezone>\"' to your document."
  NullaryCurrentTime -> do
    tc <- getTemporalContext
    case tc.tcDocumentTimezone of
      Just tzName -> do
        mTz <- liftIO $ tryLoadTZ (Text.unpack tzName)
        case mTz of
          Just tz -> do
            let localTime = TZ.utcToLocalTimeTZ tz tc.tcSystemTime
                tod = localTimeOfDay localTime
            pure $ ValTime tod
          Nothing ->
            userException $ UserError $
              "Could not load timezone '" <> tzName <> "' for CURRENTTIME."
      Nothing ->
        userException $ UserError
          "TIMEZONE is not declared. CURRENTTIME requires 'TIMEZONE IS \"<IANA timezone>\"' in your document."

utcDatestamp :: Time.UTCTime -> Rational
utcDatestamp time =
  fromIntegral (dayNumberFromDay (Time.utctDay time))
    + diffTimeFraction (Time.utctDayTime time)

diffTimeFraction :: Time.DiffTime -> Rational
diffTimeFraction dt =
  let seconds :: Pico
      seconds = realToFrac dt
  in toRational seconds / secondsPerDay

dayNumberFromDay :: Time.Day -> Integer
dayNumberFromDay day =
  Time.diffDays day l4EpochDay - 1

l4EpochDay :: Time.Day
l4EpochDay = Time.fromGregorian 0 1 1

secondsPerDay :: Rational
secondsPerDay = 86400

serialToUTCTime :: Rational -> Time.UTCTime
serialToUTCTime serial =
  -- `floor` (not `properFraction`/`truncate`) so the fractional part is always
  -- in [0,1): `properFraction` truncates toward zero, which for a negative
  -- serial yields a negative `fraction`, hence a negative DiffTime and an
  -- invalid UTCTime. `floor` == `truncate` for all non-negative serials, so
  -- this is behaviour-preserving on every real (all non-negative) input.
  let wholeDays = floor serial :: Integer
      fraction  = serial - fromInteger wholeDays
      day = Time.addDays (wholeDays + 1) l4EpochDay
      seconds :: Pico
      seconds = realToFrac (fraction * secondsPerDay)
  in Time.UTCTime day (realToFrac seconds)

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

-- | Try to load a TZ from the IANA database. Returns Nothing on failure.
tryLoadTZ :: String -> IO (Maybe TZ.TZ)
tryLoadTZ name =
  (Just <$> TZ.loadTZFromDB name) `catch` \(_ :: SomeException) ->
    -- Fall back to the embedded timezone database.  The system DB may be
    -- unavailable when the LSP runs inside VS Code or other sandboxed
    -- environments on macOS.
    pure $ TZAll.tzByLabel <$> TZAll.fromTZName (TE.encodeUtf8 (Text.pack name))

-- | Extract a timezone string from a TIMEZONE IS expression.
-- Handles string literals directly and simple identifiers by peeking at thunks.
extractTimezoneString :: Environment -> Expr Resolved -> Machine (Maybe Text)
extractTimezoneString _env (Lit _ (StringLit _ s)) = pure (Just s)
extractTimezoneString env (App _ nameRef []) = do
  case Map.lookup (getUnique nameRef) env of
    Just refId ->
      pokeThunk refId $ \_ thunk -> case thunk of
        WHNF (ValString s) -> (thunk, Just s)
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

-- | Parse an ISO-8601 datetime string that says how far its clocks are from UTC
parseInstantText :: Text -> Maybe UTCTime
parseInstantText raw =
  let trimmed = Text.strip raw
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
  in listToMaybe
       [ utc
       | fmt <- formats
       , Just utc <- [TimeFormat.parseTimeM True TimeFormat.defaultTimeLocale fmt (Text.unpack trimmed)]
       ]

-- | A DATE as JSONDECODE reads it: what TODATE reads ('parseDateText'), a
-- year, month and day whose month and day may have one digit
-- (@"2026-1-5"@), or the date as written of a string 'parseDatetimeText'
-- reads (@"2026-01-31T10:30:00Z"@).
--
-- The forms beyond TODATE's are those jl4-service's direct path read before
-- it read inputs as JSONDECODE does, so that no input it read is refused now,
-- and so that both paths read the same values (assumed, not ruled; review of
-- #779, 2026-11-21). A string with anything else after its date, which that
-- path also read, is not one of them.
jsonDateText :: Text -> Maybe Time.Day
jsonDateText s =
  parseDateText s
    <|> looseYmd s
    <|> (parseDatetimeText s *> looseYmd (Text.take 10 s))

-- | A TIME as JSONDECODE reads it: what TOTIME reads ('parseTimeText'), or
-- hours, minutes and optionally seconds, each of one or two digits, with a
-- fraction of a second, followed by nothing, @Z@, @" UTC"@, an offset on
-- either side of UTC (@"+08:00"@, @"-05:00"@, @"-0500"@) or the name of a zone
-- (@" Asia/Singapore"@). A TIME has no zone, so the clock is read as written
-- and the zone left out, as the direct path read it (see 'jsonDateText').
jsonTimeText :: Text -> Maybe TimeOfDay
jsonTimeText s = parseTimeText s <|> do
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
  isZoneName r = case Text.uncons r of
    Just (' ', name) -> isJust (tryLoadTZPure name)
    _ -> False

-- | What a string says of a DATETIME: the moment itself, or what clocks show
-- then, in the time zone it names or, if it names none, in the file's.
data DatetimeText
  = Moment !UTCTime
  | OnClocks !(Maybe Text) !LocalTime

-- | A DATETIME as TODATETIME and JSONDECODE read it. An offset, @Z@ or @UTC@
-- after the time says which moment it is ('parseInstantText'). A date and a time
-- (@"2026-01-31 10:30"@, @"2026-01-31T10:30:00.5"@) with nothing after it is what
-- clocks show, and so is one whose time has seconds and is followed by the name
-- of a zone (@"2026-01-31 10:30:00 Asia/Singapore"@).
parseDatetimeText :: Text -> Maybe DatetimeText
parseDatetimeText raw = (Moment <$> parseInstantText s) <|> do
  day <- strictYmd (Text.take 10 s)
  (sep, afterDate) <- Text.uncons (Text.drop 10 s)
  if sep == 'T' || sep == ' ' then Just () else Nothing
  (tod, hasSeconds, zone) <- looseClock afterDate
  let written = LocalTime day tod
  case zone of
    "" -> Just (OnClocks Nothing written)
    _ | zone `elem` ["Z", " UTC", "UTC"] -> Just (Moment (Time.localTimeToUTC Time.utc written))
      | hasSeconds, Just name <- Text.stripPrefix " " zone, isJust (tryLoadTZPure name) -> Just (OnClocks (Just name) written)
      | otherwise -> Nothing
 where
  s = Text.strip raw
  strictYmd t = case Text.splitOn "-" t of
    [_, m, d] | Text.length m == 2, Text.length d == 2 -> looseYmd t
    _ -> Nothing

-- | The DATETIME that a string stands for, if it reads as one: in the time zone
-- that it names, or in the one given.
readDatetimeText :: Text -> Text -> Machine (Maybe WHNF)
readDatetimeText given s = for (parseDatetimeText s) \case
  Moment utc -> pure (ValDateTime utc given)
  OnClocks named shown -> do
    let zone = fromMaybe given named
    case tryLoadTZPure zone of
      Just tz -> pure (ValDateTime (TZ.localTimeToUTCTZ tz shown) zone)
      Nothing -> userException $ UserError $ "Could not load timezone: " <> zone

-- | The document's time zone, or UTC if it sets none.
documentZone :: Machine Text
documentZone = fromMaybe "Etc/UTC" . (.tcDocumentTimezone) <$> getTemporalContext

-- | Go on with JUST the value, or with NOTHING.
continueWithMaybe :: Maybe WHNF -> Machine Config
continueWithMaybe = \case
  Nothing -> continueBackward $ ValConstructor TypeCheck.nothingRef []
  Just val -> do
    valRef <- allocateValue val
    continueBackward $ ValConstructor TypeCheck.justRef [valRef]

-- | The DATETIME that a string stands for, as an expression, for a caller that
-- writes its inputs into one: which moment it is depends on the file it is
-- evaluated in. The string must read as one ('parseDatetimeText').
givenDatetime :: Text -> Expr Resolved
givenDatetime s =
  Consider emptyAnno (App emptyAnno TypeCheck.toDatetimeRef [Lit emptyAnno (StringLit emptyAnno s)])
    [ MkBranch emptyAnno (When emptyAnno (PatApp emptyAnno TypeCheck.justRef [PatVar emptyAnno (Def unique name)])) (App emptyAnno (Ref name unique name) []) ]
 where
  name = MkName emptyAnno (PreDef "the date and time")
  unique = MkUnique 't' 0 builtinUri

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

-- | Format a UTCTime with timezone offset as ISO-8601
formatDateTimeIso :: UTCTime -> Text -> Text
formatDateTimeIso utc tzName =
  case tryLoadTZPure tzName of
    Just tz ->
      let localTime' = TZ.utcToLocalTimeTZ tz utc
          offset = TZ.timeZoneForUTCTime tz utc
          offsetStr = TimeFormat.formatTime TimeFormat.defaultTimeLocale "%z" offset
      in Text.pack (TimeFormat.formatTime TimeFormat.defaultTimeLocale "%Y-%m-%dT%H:%M:%S" localTime') <> Text.pack offsetStr
    Nothing ->
      -- Fallback: format as UTC
      Text.pack $ TimeFormat.formatTime TimeFormat.defaultTimeLocale "%Y-%m-%dT%H:%M:%SZ" utc

-- | Pure-ish wrapper for TZ loading (uses unsafePerformIO since TZ data is static)
tryLoadTZPure :: Text -> Maybe TZ.TZ
tryLoadTZPure name = unsafePerformIO $ tryLoadTZ (Text.unpack name)
{-# NOINLINE tryLoadTZPure #-}

-- | Extract TimeOfDay from a WHNF value
expectTimeValue :: WHNF -> Machine TimeOfDay
expectTimeValue (ValTime tod) = pure tod
expectTimeValue val = notUsable val "a TIME" $
  "Expected TIME value but got: " <> prettyLayout val

-- | Extract UTCTime and timezone from a WHNF value
expectDateTimeValue :: WHNF -> Machine (UTCTime, Text)
expectDateTimeValue (ValDateTime utc tz) = pure (utc, tz)
expectDateTimeValue val = notUsable val "a DATETIME" $
  "Expected DATETIME value but got: " <> prettyLayout val

boolBinOpClosure :: Reference -> Reference -> (Resolved -> Resolved -> Expr Resolved) -> Machine (Value a)
boolBinOpClosure true false buildExpr = do
  let
    mkName = MkName emptyAnno . NormalName
    na = mkName "a"
    nb = mkName "b"
  aDef <- def na
  bDef <- def nb
  aRef <- ref na aDef
  bRef <- ref nb bDef
  pure $ ValClosure
    (MkGivenSig emptyAnno
      [ MkOptionallyTypedName emptyAnno aDef (Just TypeCheck.boolean)
      , MkOptionallyTypedName emptyAnno bDef (Just TypeCheck.boolean)
      ])
    (buildExpr aRef bRef)
    ( Map.fromList
      [ (TypeCheck.trueUnique, true)
      , (TypeCheck.falseUnique, false)
      ]
    )

boolUnaryOpClosure :: Reference -> Reference -> (Resolved -> Expr Resolved) -> Machine (Value a)
boolUnaryOpClosure true false buildExpr = do
  let
    mkName = MkName emptyAnno . NormalName
    na = mkName "a"
  aDef <- def na
  aRef <- ref na aDef
  pure $ ValClosure
    (MkGivenSig emptyAnno
      [ MkOptionallyTypedName emptyAnno aDef (Just TypeCheck.boolean)
      ])
    (buildExpr aRef)
    ( Map.fromList
      [ (TypeCheck.trueUnique, true)
      , (TypeCheck.falseUnique, false)
      ]
    )

andValClosure :: Reference -> Reference -> Machine (Value a)
andValClosure true false =
  boolBinOpClosure true false
    (\aRef bRef ->
      IfThenElse emptyAnno
        (Var emptyAnno aRef)
        (Var emptyAnno bRef)
        falseExpr
    )

notValClosure :: Reference -> Reference -> Machine (Value a)
notValClosure true false =
  boolUnaryOpClosure true false
    (\aRef ->
      IfThenElse emptyAnno
        (Var emptyAnno aRef)
        falseExpr
        trueExpr
    )

orValClosure :: Reference -> Reference -> Machine (Value a)
orValClosure true false =
  boolBinOpClosure true false
    (\aRef bRef ->
      IfThenElse emptyAnno
        (Var emptyAnno aRef)
        trueExpr
        (Var emptyAnno bRef)
    )

impliesValClosure :: Reference -> Reference -> Machine (Value a)
impliesValClosure true false =
  boolBinOpClosure true false
    (\aRef bRef ->
      IfThenElse emptyAnno
        (Var emptyAnno aRef)
        (Var emptyAnno bRef)
        trueExpr
    )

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
              -- Convert JSON to WHNF and write into the existing Reference
              whnf <- jsonValueToWHNFTyped val ty
              updateThunkToWHNF existingRef whnf
  _ -> pure ()
