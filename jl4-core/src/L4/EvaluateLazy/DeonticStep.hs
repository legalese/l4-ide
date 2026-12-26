-- | The deontic step log: one record per scrutiny of one event by one
-- obligation, on the contract clock.
--
-- It is the one piece of back end that @l4 lts@ needs from the evaluator,
-- and it defines no second semantics: every step is written at the point
-- where "L4.EvaluateLazy.Machine" has already decided what happens, and
-- records that decision. Nothing here is consulted by the machine.
--
-- The log is optional and off by default. It rides an @IORef@ in the reader
-- environment exactly as the evaluation trace does, and every call site
-- checks that @Maybe@ before it computes anything. With the log off, the work
-- the machine does for it is carrying a 'NormKey' through the contract frames
-- (a constant, never read), so a run's result is the same with the log on or
-- off.
--
-- == What a consumer can rely on
--
-- * Steps are newest-last, in the order the machine took them.
-- * 'dsClock' is the CONTRACT clock (the obligation's own time value),
--   never wall time.
-- * 'NormKey' says which obligation took the step: the source range of its
--   'L4.Syntax.RAction', the activation ordinal (the /n/-th time this trace
--   entered that site), and the party.
-- * A step the machine never logs is silent: nothing errors, the log is
--   merely shorter than the run. @jl4-core/test/DeonticStepSpec.hs@ pins the
--   exact sequence for each shape of contract; a machine change that skips a
--   site turns those tests red, which is the only guard.
--
-- == What the evaluator does with an event that reveals an expiry
--
-- An event that is past an obligation's deadline only reveals that the
-- deadline has passed: the obligation does not take it. The event is offered
-- again to the @HENCE@ or @LEST@ that follows, which starts its clock at the
-- missed deadline, so the step is 'WitnessedOnly', and the continuation logs
-- its own steps for the same event. So an event can appear in the log more than
-- once, once for the obligation whose expiry it revealed and once for each rule
-- it is offered to, and the log does not mark the later looks as repeats.
--
-- == What the operands of an @RAND@ or @ROR@ log
--
-- Each operand reads the same events from the start and logs its own steps for
-- them, with one exception. An operand that is the same rule applied to the
-- same arguments, clock and events as one the machine has already run is
-- answered from a memo (NOTE [Applying RAND and ROR operands once] in
-- "L4.EvaluateLazy.Machine"): it is not run again and logs nothing. So an
-- obligation that the residual holds twice can be in the log once.
module L4.EvaluateLazy.DeonticStep
  ( -- * The step
    DeonticStep (..)
  , NormKey (..)
  , EventKey (..)
  , Scrutiny (..)
  , StepOutcome (..)
  , Branch (..)
  , Connective (..)
  , JoinNote (..)
  , JoinResult (..)
  , Side (..)
  , BreachSummary (..)
  , FailureSummary (..)
  , NamedParty (..)
    -- * The log
  , DeonticLog (..)
  , newDeonticLog
  ) where

import Base
import qualified Base.Map as Map
import L4.Parser.SrcSpan (SrcRange)
import L4.Syntax (DeonticModal (..))

-- | One scrutiny of one event by one obligation, on the contract clock.
--
-- 'dsClock' is a @Maybe@ because two step shapes genuinely have no clock in
-- hand: a 'Waiting' step logged before the obligation has forced its time (a
-- @#TRACE@ with no events at all, where the time is still a thunk and forcing
-- it for the log would change what the machine evaluates), and a 'Breached'
-- step for an explicit @BREACH@, which the expression arm constructs with no
-- time. Every other step carries the clock the machine had.
data DeonticStep = MkDeonticStep
  { dsClock    :: !(Maybe Rational)
    -- ^ the contract clock at this step
  , dsEvent    :: !(Maybe EventKey)
    -- ^ the event under scrutiny; 'Nothing' for a step no event caused
    -- ('Waiting', 'Breached', 'Joined')
  , dsScrutiny :: !Scrutiny
    -- ^ how this step related to its event
  , dsNorm     :: !(Maybe NormKey)
    -- ^ which obligation took the step. 'Nothing' for a 'Joined' step, which
    -- belongs to an @RAND@\/@ROR@ compound and not to an obligation, and for a
    -- 'Breached' step, which is a terminal and not an obligation
  , dsOutcome  :: !StepOutcome
  }
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | Which obligation took a step.
data NormKey = MkNormKey
  { nkSite       :: !(Maybe SrcRange)
    -- ^ @rangeOf@ the 'L4.Syntax.RAction'
  , nkActivation :: !Int
    -- ^ the /n/-th entry into that site in this trace, counting from 1. A
    -- recursive continuation (@x MEANS PARTY p MUST a WITHIN d LEST x@)
    -- re-enters the same site; the ordinal is what tells the entries apart.
    -- Always @0@ when the log is off.
  , nkBearer     :: !(Maybe Text)
    -- ^ the party, keyed as the evaluator keys a party: a string is its own
    -- key, anything else is its pretty layout, unforced fields and all.
    -- 'Nothing' when the machine has not forced the party expression yet: a
    -- @PARTY p@ obligation evaluates @p@ lazily, on the match path and on the
    -- expiry path. The log PEEKS and never forces, so a 'Waiting' step before
    -- any event, or an expiry that goes straight to a breach with a computed
    -- party, may not know its bearer. A party written as a constructor that
    -- takes nothing (@PARTY Buyer@) is the exception: the environment holds it
    -- evaluated, so it is known from the start.
  , nkBearerName :: !(Maybe Text)
    -- ^ the party as the list writes it: the forced value rendered through
    -- the same printer "L4.Lts.Marking" renders 'L4.Lts.Marking.lnBearer'
    -- with, so the two compare by equality. Recorded where the machine has
    -- forced the party's FIELDS, not just its head: the party comparison
    -- forces them (all of them on a match, up to the first difference on a
    -- mismatch). Still a peek, never a force: 'Nothing' while any field is a
    -- thunk. Where it is 'Nothing', 'nkBearer' is what there is.
  , nkBearerSource :: !(Maybe Text)
    -- ^ the party AS WRITTEN: the pretty layout of the @PARTY p@ expression's
    -- syntax, taken at arming, for a party whose value is not known yet (a
    -- constructor that takes nothing is, so it has none). It is a rendering of
    -- source, so computing it forces nothing, which is what lets it be known on
    -- a step neither field above can be: the no-@LEST@ breach of a computed
    -- party. A consumer that
    -- prints it must mark it as the written form: a name is not a resolved
    -- party, and @theLandlord@ and @Landlord OF "Ms Ng"@ do not compare by
    -- equality.
  , nkModal      :: !DeonticModal
    -- ^ all four, including @DDo@
  }
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | What identifies the event a step looked at. The stamp is always known
-- (it is what the machine compared against the deadline); party and action
-- are reported when the machine had forced them by the time of the step and
-- left as 'Nothing' otherwise, because forcing them for the log would change
-- evaluation.
data EventKey = MkEventKey
  { ekStamp     :: !Rational
  , ekParty     :: !(Maybe Text)   -- ^ keyed as 'nkBearer' is
  , ekPartyName :: !(Maybe Text)
    -- ^ rendered as 'nkBearerName' is, when the party's fields had been
    -- forced (the party comparison forces the event's party alongside the
    -- obligation's); 'Nothing' otherwise
  , ekAction    :: !(Maybe Text)   -- ^ the action value, pretty-printed
  }
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | How a step related to its event.
data Scrutiny
  = Consumed
    -- ^ the event was taken off the stream by the obligation: it matched
  | WitnessedOnly
    -- ^ the event was looked at and passed over: it advanced the clock (a
    -- mismatch, a failed guard) and stays on the stream for the obligation's
    -- next look, or, when it revealed that the obligation's deadline had
    -- passed, for what follows the obligation
  | NoEvent
    -- ^ the step had no event: the stream ran out, or a compound reduced
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | What the step decided. The single-obligation outcomes name the
-- @ContractFrame@ constructor that takes them.
data StepOutcome
  = Waiting
    -- ^ @Contract1@, @ValNil@: no events left; the residual stands
  | PartyMismatch
    -- ^ @Contract8@, the event's party is not the obligation's; next event
  | ActionMismatch
    -- ^ @Contract11@, the action pattern did not match; next event
  | GuardFailed
    -- ^ @Contract10@, the @PROVIDED@ came out false; next event
  | Matched !Branch
    -- ^ @Contract10@, the action matched and the guard held; routed per modal
    -- (a @SHANT@ routes to @LEST@, or to a breach when it has none)
  | Expired !Branch !Rational
    -- ^ @Contract5@, the event's stamp is past the deadline (carried); routed
    -- per modal: @MUST@\/@DO@ to @LEST@ or a breach, @SHANT@ to @HENCE@, @MAY@
    -- to @LEST@ (which is fulfilment when there is none)
  | Breached !BreachSummary
    -- ^ the @BREACH@ expression (@LEST BREACH@, @BREACH BY p@, a bare
    -- @BREACH@): the machine constructed an explicit breach value here. It is
    -- a terminal, not an obligation, so the step has no norm; the expression
    -- arm holds no clock and no event either. A missed deadline is NOT logged
    -- this way: it is the 'Expired' \/ 'Matched' @ToBreach@ step of the
    -- obligation that missed
  | Joined !Connective !JoinNote
    -- ^ @RBinOp1@ (the @ROR@ short-circuit on a fulfilled left operand) or
    -- @RBinOp2@ (both operands are values): what the compound reduced to, and
    -- which side decided it
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | Where a routed step sends control.
data Branch
  = ToHence
  | ToLest
  | ToBreach   -- ^ no continuation to run: a 'L4.Evaluate.ValueLazy.ValBreached' is the result
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | Which connective a compound is: @RAND@ or @ROR@.
data Connective = ConnAnd | ConnOr
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | What an @RAND@ \/ @ROR@ reduction did.
data JoinNote = MkJoinNote
  { jnResult   :: !JoinResult
  , jnWinner   :: !(Maybe Side)
    -- ^ the operand whose value became the compound's; 'Nothing' when
    -- 'JoinPending'
  , jnTieBreak :: !Bool
    -- ^ 'True' when both operands had breached at the same instant, or when
    -- either breach carries no time (a declared @BREACH@), which the evaluator
    -- treats as the same instant, and the winner was chosen by the convention
    -- that the left wins for @RAND@ and the right for @ROR@
  }
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

data JoinResult
  = JoinFulfilled
  | JoinBreached !BreachSummary
  | JoinPending    -- ^ neither operand reducible: the @ValROp@ stands
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

data Side = LeftSide | RightSide | BothSides
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | The party a breach names, as far as the machine has forced it.
data BreachSummary = MkBreachSummary
  { bsBlame     :: !(Maybe Text)     -- ^ the party, keyed as 'nkBearer'; 'Nothing' if unforced or nobody named
  , bsBlameName :: !(Maybe Text)     -- ^ the party, rendered as 'nkBearerName' when its fields were forced
  , bsStamp     :: !(Maybe Rational) -- ^ when the breach materialised (the revealing stamp); 'Nothing' for an @ExplicitBreach@
  , bsDeadline  :: !(Maybe Rational) -- ^ the deadline missed; equal to 'bsStamp' for a violated prohibition
  , bsFailures  :: ![FailureSummary] -- ^ every failure the breach names; this evaluator's breach names exactly one
  , bsAnchor    :: !Int              -- ^ which of 'bsFailures' the scalars above describe (0-based)
  }
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | One failed obligation of a breach, as far as forced.
data FailureSummary
  = MissedSummary !(Maybe Text) !Text !Rational
    -- ^ the party (if forced), the action it owed (printed), the deadline it missed
  | DeclaredSummary !NamedParty !(Maybe Text)
    -- ^ @BREACH [BY p] [BECAUSE r]@: whom @BY@ named, the reason (if any, and forced)
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | Whom a @BREACH BY@ named, as far as forced. Whether the drafter named
-- anyone is a fact of the source; whether the machine has forced that party's
-- cell is a fact of the run. The two are kept apart because the log peeks and
-- never forces: a @BREACH BY p@ whose @p@ is still a thunk is a @BY@ nobody
-- should read as "nobody named".
data NamedParty
  = NobodyNamed          -- ^ a bare @BREACH@: no @BY@
  | PartyNamed !(Maybe Text)
    -- ^ @BREACH BY p@: the party, if forced; 'Nothing' means named but not yet known
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass NFData

-- | The log's mutable state, one per capture. Modelled on the evaluation
-- trace's @IORef (DList EvalTraceAction)@, with the counter the key needs
-- beside it.
data DeonticLog = MkDeonticLog
  { dlSteps       :: !(IORef (DList DeonticStep))
    -- ^ the steps, newest-last
  , dlActivations :: !(IORef (Map (Maybe SrcRange) Int))
    -- ^ per site, how many times this trace has entered it ('nkActivation')
  }

newDeonticLog :: IO DeonticLog
newDeonticLog = MkDeonticLog <$> newIORef mempty <*> newIORef Map.empty
