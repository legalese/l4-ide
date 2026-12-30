-- | The deontic step log: one record per scrutiny of one event by one
-- obligation, on the contract clock.
--
-- This is P2b of @specs/todo/lexipedia-superset/LTS-VISUALISER.md@ (§4.3,
-- amended by §4.9 "What follows for P2"). It is the one piece of back end the
-- LTS visualiser needs from the evaluator, and it defines /no second
-- semantics/ (§2.4): every step is written at the point where
-- 'L4.EvaluateLazy.Machine' has already decided what happens, and records
-- that decision. Nothing here is consulted by the machine.
--
-- The log is OPTIONAL and off by default (ruling R5, §8): it rides an
-- @IORef@ in the reader environment exactly as 'traceEval' does, and every
-- call site checks that @Maybe@ before it computes anything. With the log
-- off, the work the machine does for it is carrying state it never reads:
-- a lazy 'NormKey' through the contract frames (never forced), the
-- re-offer mark @ev'reoffered@ the machine already looked up at @Contract1@
-- (a @Bool@ when P2b was built; the EVERY wave's LEST pass re-typed it, see
-- 'Reoffered') through six more frames past the one that consults it, the
-- state layer's @ev'relooked :: Bool@ beside it (always 'False' when off;
-- 'dlMemberLooks'), a @pending :: Maybe DeonticStep@ (always 'Nothing' when
-- off) on the @ResolveParty@ frame, and a 'False' on every
-- @RestoreCurrentParty@ frame ('dlRelookScope').
--
-- == What a consumer can rely on
--
-- * Steps are newest-last, in the order the machine took them.
-- * 'dsClock' is the CONTRACT clock (the obligation's own time value),
--   never wall time. The ledger's @txTime@ is the wrong axis for this
--   (§4.2).
-- * 'NormKey' is the §3.4 correlation key with §4.9's per-member identity:
--   the source range of the 'L4.Syntax.RAction', the activation ordinal
--   (the /n/-th time this trace entered that site), and the bearer. Under an
--   @EVERY@ the members share a site and differ in bearer and ordinal.
-- * An event can appear more than once: 'WitnessedOnly' by the obligation
--   whose expiry it revealed, then 'Reoffered' by each continuation it was
--   handed to in turn (§4.4; an event past @k@ LEST windows appears @k+1@
--   times, EVERY-EACH-QUANTIFIER-SPEC §5.2.1). The animator must not draw
--   that as several events. A barrier's STATE-layer @LEST@ (@ONCE ALL HAVE
--   WITHIN d@ missed, 'JoinExpired') is handed the members' own stream
--   from the event past the state deadline on, and since 2026-09-19 (R6\/S3) its second looks are marked
--   too: a look, anywhere under that hand-off, at an event one of the
--   barrier's members had already looked at — the completion that landed
--   after the deadline, and whatever the members passed over on the way to
--   it — is 'Reoffered'; an event no member reached is a fresh look. The
--   act layer marks a COPY it allocates (@ev'reoffered@, @Contract5@); the
--   state layer hands on the members' own cells, so its mark is kept
--   beside the log ('dlMemberLooks', 'dlRelookScope') and read at
--   @Contract1@, and the machine never consults it. So a consumer counting
--   events counts every 'Reoffered' step as zero, whichever layer handed
--   the event on (pinned by DeonticStepSpec case 18). What is NOT marked:
--   a look by a sibling operand of an @AND@\/@OR@ at an event the other
--   operand also looked at (two obligations, one stream, no hand-off).
--
-- == Loud and silent
--
-- A step the machine never logs is silent: nothing errors, the log is merely
-- shorter than the run. The call sites are enumerated in the LANDED block of
-- spec §4.3, and 'test/DeonticStepSpec.hs' pins the exact sequence for each
-- shape of contract; a machine change that skips a site turns those tests
-- red, which is the only guard.
module L4.EvaluateLazy.DeonticStep
  ( -- * The step
    DeonticStep (..)
  , NormKey (..)
  , ResumedRun (..)
  , MemberOf (..)
  , JoinKind (..)
  , isBarrier
  , EventKey (..)
  , Scrutiny (..)
  , StepOutcome (..)
  , Branch (..)
  , JoinProgress (..)
  , JoinNote (..)
  , JoinResult (..)
  , Side (..)
  , BreachSummary (..)
  , FailureSummary (..)
  , NamedParty (..)
    -- * The log
  , DeonticLog (..)
  , newDeonticLog
  , copyDeonticLog
  , newDeonticLogWith
  ) where

import Base
import Data.Unique (hashUnique, newUnique)
import qualified Base.Map as Map
import qualified Base.Set as Set
import L4.Evaluate.NormLog (NormOrigin, NormRef)
import L4.Evaluate.ValueLazy (Address, RBinOp (..), Reference, WHNF)
import L4.Parser.SrcSpan (SrcRange)
import L4.Syntax (DeonticModal (..), Resolved, Threshold (..))

-- | One scrutiny of one event by one obligation, on the contract clock.
--
-- Spec §4.3 wrote @dsClock :: Rational@. It is a @Maybe@ here because four
-- step shapes genuinely have no clock in hand: a 'Waiting' step logged
-- before the obligation has forced its time (a @#TRACE@ with no events at
-- all — the time is still a thunk, and forcing it for the log would change
-- what the machine evaluates); a 'Joined' step, whose frame holds two
-- values and no time; a 'Breached' step for an explicit @BREACH@
-- terminal, which the expression arm constructs with no time in hand (the
-- 'ExplicitBreach' reason carries none either); and a barrier with no
-- @LEST@ whose member ends in a value that carries no time — a 'JoinStalled'
-- (the member's 'ValFulfilled'), or a 'JoinFailed' whose member's breach was
-- itself an explicit @BREACH@ (a missed deadline carries its stamp, and that
-- 'JoinFailed' is clocked). Every other step carries the clock the machine
-- had.
data DeonticStep = MkDeonticStep
  { dsClock    :: !(Maybe Rational)
    -- ^ the contract clock at this step
  , dsEvent    :: !(Maybe EventKey)
    -- ^ the event under scrutiny; 'Nothing' for a step no event caused
    -- ('Waiting', 'Joined', the @EVERY@ join's own steps)
  , dsScrutiny :: !Scrutiny
    -- ^ how this step related to its event (§4.4)
  , dsNorm     :: !(Maybe NormKey)
    -- ^ which norm instance took the step. Spec §4.3 wrote this as a bare
    -- 'NormKey'; it is a @Maybe@ because a 'Joined' step belongs to an
    -- @AND@\/@OR@ compound, which is not a norm instance (§2.3 gives places
    -- to obligations, not to connectives) and, as 'ValROp' carries no
    -- annotation, has no site either (the norm log's writer gives it one in
    -- 'jnRef'). Every other step has a key.
  , dsOutcome  :: !StepOutcome
  , dsJoin     :: !(Maybe JoinProgress)
    -- ^ §4.9's amendment: what this step did to an @EVERY@ join, when the
    -- norm is a member of one. See 'JoinProgress' for why the join's own
    -- release is NOT recorded here.
  , dsEffective :: !(Maybe Rational)
    -- ^ NORM-LOG-SPEC N3: the instant the step's fate took effect, where it
    -- is not 'dsClock'. Set on an 'Expired' step (the missed deadline, no
    -- earlier than the obligation's own arming) and on a barrier's
    -- 'JoinFailed' and 'JoinExpired' steps (the failure time of the member
    -- that decided it; the @ONCE … WITHIN@ deadline). The norm log writer
    -- reads it; the step log's consumers never do, and 'Nothing' everywhere
    -- else
  , dsObserved :: !(Maybe Rational)
    -- ^ NORM-LOG-SPEC N3: the stamp of the event on which the machine saw the
    -- step's fate, where it is not 'dsClock'. Set on a barrier's 'JoinFailed'
    -- step only: the member failure's revealing event. 'Nothing' everywhere
    -- else, and the step log's consumers never read it
  , dsOwn :: !Bool
    -- ^ the step was taken by the run that the directive asks for. 'False'
    -- where that run needed the value of another one: an @EVALTRACE@ in a
    -- @PROVIDED@ or a @HENCE@, or the earlier call that this one goes on from.
    -- Such a run has a clock and events of its own, which say nothing of where
    -- the directive's run stands (legalese/l4-ide#1314). Set in
    -- 'L4.EvaluateLazy.Machine.logStepAt'
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | The correlation key of spec §3.4, with §4.9's per-member identity.
--
-- The runtime has the site in hand because 'L4.Evaluate.ValueLazy.ValObligation'
-- keeps the whole @RAction Resolved@, whose annotation carries the source
-- range. It is the STATIC side (B1) that has to learn to carry it.
data NormKey = MkNormKey
  { nkSite       :: !(Maybe SrcRange)
    -- ^ @rangeOf@ the 'L4.Syntax.RAction'; 'Nothing' for a synthesised
    -- action with no source (none exist today, but the annotation allows it)
  , nkActivation :: !Int
    -- ^ the /n/-th entry into that site in this trace, counting from 1.
    -- A recursive continuation (@x MEANS PARTY p MUST a WITHIN d LEST x@)
    -- re-enters the same site; the ordinal is what tells the entries apart.
    -- Under an @EVERY@, each member's obligation is its own entry, in roll
    -- order. Always @0@ when the log is off.
  , nkBearer     :: !(Maybe Text)
    -- ^ the party as it stands, for the PRINTERS, as 'L4.EvaluateLazy.Machine.partyKeyWHNF'
    -- prints it: a field prints as its heap address, which the list and the explorer cut
    -- to @…@ (@Tenant OF …@). It is no party's key and is compared with nothing: see
    -- 'nkBearerKey'. 'Nothing' when the
    -- machine has not forced the party expression yet: a @PARTY p@
    -- obligation evaluates @p@ lazily, on the match path at @Contract6@ and
    -- on the expiry path at @ResolveParty@. The log PEEKS and never forces,
    -- so a 'Waiting' step before any event, or an expiry that goes straight
    -- to a breach with a computed party, may not know its bearer. A party
    -- written as a constructor that takes nothing (@PARTY Buyer@) is the
    -- exception: the environment holds it evaluated, so arming reads it off
    -- ('L4.EvaluateLazy.Machine.peekConstant') and it is known from the start.
    -- Under an @EVERY@ the roll call forces every member, so members always
    -- know theirs.
  , nkBearerKey  :: !(Maybe Text)
    -- ^ the party for the NORM LOG, as 'L4.EvaluateLazy.PartyKey.partyKey' writes the whole
    -- value: the same text that a read of the log asks about
    -- ('L4.EvaluateLazy.Machine.peekBearer'), and never one that holds a heap address.
    -- 'Nothing' until the machine has worked out ALL of the party, which it does when the
    -- party meets an event ('Contract8'), if then: a comparison stops at the first
    -- difference. Read only by 'L4.EvaluateLazy.Fates.normBearerOf'.
  , nkBearerName :: !(Maybe Text)
    -- ^ the party as the list writes it: the forced value rendered through
    -- the same printer "L4.Lts.Marking" renders 'lnBearer' with
    -- ('L4.Print.prettyLayout' on a @Value NF@ — @Tenant OF "Alice"@, not
    -- @Tenant OF &161\@main.l4@), so the two compare by equality. Recorded
    -- where the machine has forced the party's FIELDS, not just its head:
    -- the party equality at @Contract7@ forces them (all of them on a
    -- match, up to the first difference on a mismatch), so it is read at
    -- @Contract8@ and carried into every later step of the same scrutiny;
    -- the expiry path reads it at @ResolveParty@. Still a peek, never a
    -- force: 'Nothing' while any field is a thunk, which is the case for a
    -- 'Waiting' step before any event has been compared. Where it is
    -- 'Nothing', 'nkBearer' is what there is.
  , nkBearerSource :: !(Maybe Text)
    -- ^ the party AS WRITTEN: the 'L4.Print.prettyLayout' of the @PARTY p@
    -- expression's syntax — @theLandlord@ for @PARTY theLandlord@, @Landlord
    -- OF "Ms Ng"@ for the literal — taken at arming ('armNormKey'). It is a
    -- rendering of source, not of a value, so computing it forces nothing;
    -- that is what lets it be known on the one step neither of the fields
    -- above can be: the no-@LEST@ breach of a computed party, which the
    -- machine allocates as a thunk and never forces (O1, 2026-09-19; the
    -- witness is @ok/every/run-lest.l4@'s trace at :108). 'Nothing' for an
    -- obligation whose party arrived as a value rather than an expression —
    -- an @EVERY@ member, whose bearer the roll call has forced and 'nkBearer'
    -- always knows — for one whose party is a constructor that takes nothing,
    -- which is known as a value from arming and has no use for its written
    -- form, and for a join's own key. A consumer that prints it
    -- must mark it as the written form: a name is not a resolved party, and
    -- @theLandlord@ and @Landlord OF "Ms Ng"@ do not compare by equality.
  , nkModal      :: !DeonticModal
    -- ^ all four, including @DDo@
  , nkMember     :: !(Maybe MemberOf)
    -- ^ §4.9 "Sequencing": which @EVERY@ this obligation is a member of, if
    -- any. The site and bearer alone cannot say whether a join is waiting
    -- on this norm; this can.
  , nkAction     :: !(Maybe Text)
    -- ^ the action pattern the norm owes or permits, as written
    -- ('L4.Print.prettyLayout' of the pattern): a rendering of source, so it
    -- forces nothing. 'Nothing' for a join's own key
  , nkOrigin     :: !(Maybe NormOrigin)
    -- ^ NORM-LOG-SPEC N8: the norm whose @HENCE@ or @LEST@ armed this one,
    -- and which. 'Nothing' for a norm armed from the top level, and always
    -- 'Nothing' unless the norm log writer is on, because the hand-off only
    -- registers an origin for a writer to read ('dlOrigins').
  , nkActionHead :: !(Maybe Text)
    -- ^ NORM-LOG-SPEC N2 (P2): the constructor the action pattern names (the
    -- head of a 'PatApp'), taken from the syntax, so a read can match on it
    -- without taking a head out of printed text. 'Nothing' for a join's own
    -- key and for an action pattern with no constructor (a variable, a
    -- literal)
  , nkSides :: ![Maybe SrcRange]
    -- ^ where the operand of each @ROR@\/@RAND@ this norm is armed inside is written, innermost first:
    -- which side of the compound it is on, told by the source and not by the order, because a side
    -- that is lost leaves the others at other indices. Two obligations of one rule called from the
    -- two sides of an @ROR@ have one site, one bearer and, when one act can reveal either, one line;
    -- this is what tells them apart (legalese/l4-ide#1377). Empty outside every compound, and always
    -- empty unless a deontic log is on
  , nkEnclosing :: ![NormRef]
    -- ^ NORM-LOG-SPEC N13 (P2): the @AND@\/@OR@ applications whose operand
    -- this norm is armed inside, innermost first, so a read can tell that a
    -- compound has already decided it. The tail is shared with the compound
    -- the head names, so the chain of an @EVERY@'s n members, which fold into
    -- n nested compounds, is built once per compound and not copied per norm.
    -- Empty outside every
    -- compound, and always empty unless the norm log writer is on
  , nkResumes :: !(Maybe Int)
    -- ^ the 'nkActivation', at the same site, of the entry this one goes on
    -- from: an obligation an earlier run left waiting (@EVALTRACE@ on what an
    -- earlier @EVALTRACE@ returned) and this one applies to more events. That
    -- entry's 'Waiting' step then says where the earlier run ended, and not
    -- where the contract stands
  , nkPower :: !Bool
    -- ^ a line that ends a part of the contract: it is a power and no norm, so the norm
    -- log has no entry for it (UNTIL-SPEC §8)
  , nkAside :: !Bool
    -- ^ no norm of anybody's, but the count of a last day, or a withdrawal that
    -- is waited for only to say that it came too late ("L4.EvaluateLazy.Endings"):
    -- the norm log and the list of steps leave it out
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | Membership of an @EVERY@'s cast, as known when the member was armed.
data MemberOf = MkMemberOf
  { moJoin     :: !JoinKind
  , moIndex    :: !Int            -- ^ position in the roll, from 1
  , moTotal    :: !Int            -- ^ size of the cast
  , moJoinSite :: !(Maybe SrcRange)
    -- ^ @rangeOf@ the join line (@ONCE ALL HAVE@ \/ @UPON EACH@) when there
    -- is one, else of the whole @EVERY@ rule; the site the join's own steps
    -- ('JoinReleased', 'JoinExpired', 'JoinFailed') carry
  , moJoinRef  :: !NormRef
    -- ^ NORM-LOG-SPEC N13 (P2): which application of the @EVERY@ this member
    -- belongs to, as its own join entries name it ('armJoinKey'). A barrier
    -- that fails leaves its other members armed, and this is how a read
    -- tells them from members still owed ('nkEnclosing')
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | The three families an @EVERY@ can assemble (EVERY-EACH-QUANTIFIER-SPEC
-- §2.4, §3.1–§3.3).
--
-- A 'Barrier' carries the 'Threshold' its @ONCE@ line waits for (P2c, spec
-- §4.9: the marking is written against 'Threshold', not against the phase-1
-- barrier alone), so a consumer reading the cast register back out of the
-- steps can say what "released" would take without re-reading the source.
data JoinKind
  = Barrier !(Threshold Resolved)
    -- ^ @ONCE …@: level-triggered, the continuation fires once, when the
    -- threshold is met
  | Fork          -- ^ @UPON EACH@: edge-triggered, each member carries its own copy
  | Distributive  -- ^ no join line and no continuation: one obligation per member
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | Is this the barrier family? The 'Threshold' is what it waits for.
isBarrier :: JoinKind -> Bool
isBarrier = \ case
  Barrier{}    -> True
  Fork         -> False
  Distributive -> False

-- | What identifies the event a step looked at. The stamp is always known
-- (it is what the machine compared against the deadline); party and action
-- are reported when the machine had forced them by the time of the step and
-- left as 'Nothing' otherwise, because forcing them for the log would change
-- evaluation.
data EventKey = MkEventKey
  { ekStamp     :: !Rational
  , ekParty     :: !(Maybe Text)   -- ^ printed as 'nkBearer' is
  , ekPartyName :: !(Maybe Text)
    -- ^ rendered as 'nkBearerName' is, when the party's fields had been
    -- forced (the equality at @Contract7@ forces the event's party
    -- alongside the obligation's); 'Nothing' otherwise
  , ekAction    :: !(Maybe Text)   -- ^ the action value, pretty-printed
  , ekActionNF  :: !(Maybe Text)
    -- ^ the action, pretty-printed from its normal form, when every field of it had been
    -- forced by the time of the step ('L4.EvaluateLazy.Machine.peekWholeNF'): 'ekAction' of an
    -- action with a field prints a heap address for each field, which is new in each replay and
    -- says nothing across two positions, and this has the values. 'Nothing' when a field was
    -- still a thunk, which the log never forces (legalese/l4-ide#1436)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | How a step related to its event (§4.4, R6).
--
-- 'Reoffered' takes precedence: it marks the SECOND look at an event that an
-- expiring obligation re-offered to its continuation, whatever that look
-- decided. A consumer counting events counts a 'Reoffered' step as zero.
data Scrutiny
  = Consumed
    -- ^ the event was taken off the stream by a match
  | WitnessedOnly
    -- ^ the event was looked at and passed over: it advanced the clock
    -- (a mismatch, a failed guard) or revealed an expiry and was re-offered
    -- to the continuation
  | Reoffered
    -- ^ this is a continuation's look at a re-offered copy of an event —
    -- every layer's look, since a copy is handed on to each expired layer
    -- in turn (EVERY-EACH-QUANTIFIER-SPEC §5.2.1, 2026-09-16: an event past
    -- @k@ LEST windows is looked at @k+1@ times, the last look by the first
    -- layer whose window it is not past), including a look that reveals
    -- another expiry; a chain whose deadlines stop advancing is refused by
    -- the machine, never consumed. Also (2026-09-19, R6\/S3) a look under a
    -- barrier's state-layer @LEST@ at an event one of that barrier's
    -- members had already looked at — the same cell, not a copy; see
    -- 'dlMemberLooks'
  | NoEvent
    -- ^ the step had no event: the stream ran out, or a join reduced
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | What the step decided. The single-obligation outcomes name the
-- @ContractFrame@ constructor that takes them; the join outcomes name the
-- @EVERY@ machinery.
data StepOutcome
  = Waiting
    -- ^ @Contract1@, @ValNil@: no events left; the residual stands
  | DroppedByEnd
    -- ^ the part of an @UNTIL@ or @EXPIRES@ that it was in has ended, and it is not
    -- owed for a failure there. The step's clock is the ending's
  | PartyMismatch
    -- ^ @Contract8@, the event's party is not the obligation's; next event
  | ActionMismatch
    -- ^ @Contract11@, the action pattern did not match; next event
  | GuardFailed
    -- ^ @Contract10@, the @PROVIDED@ came out false; next event
  | EarlyAct !Rational
    -- ^ @Contract10@, the act by this party, the pattern and the @PROVIDED@
    -- all matched — but before the window's opening edge (@AFTER@,
    -- EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X6): a NULLITY, neither
    -- performance nor a violation. The obligation stands unchanged and the
    -- next event is tried; the run's note reports the act. Carries the
    -- instant the window opens, on the contract clock. Logged since
    -- 2026-09-17 (adversarial round 1 of the third rebase, S2): without it
    -- the log had no record of the look, and a what-if read the act as
    -- taken by nobody
  | Matched !Branch
    -- ^ @Contract10@, the action matched and the guard held; routed per modal
    -- (a @SHANT@ routes to @LEST@, or to a breach when it has none)
  | Expired !Branch !Rational
    -- ^ @Contract5@, the event's stamp is past the deadline (carried);
    -- routed per modal: @MUST@\/@DO@ to @LEST@ or a breach, @SHANT@ to
    -- @HENCE@, @MAY@ to @LEST@ (defaulting to @FULFILLED@)
  | Breached !BreachSummary
    -- ^ the @BREACH@ expression (@LEST BREACH@, @BREACH BY p@, a bare
    -- @BREACH@): the machine constructed an explicit breach value here. It
    -- is a terminal, not an obligation, so the step has no norm; the
    -- expression arm holds no clock and no event either. A @DeadlineMissed@
    -- breach is NOT logged this way — it is the 'Expired' \/ 'Matched'
    -- @ToBreach@ step of the obligation that missed
  | Joined !RBinOp !JoinNote
    -- ^ @RBinOp1@ (the @OR@ short-circuit on a fulfilled left operand) or
    -- @RBinOp2@ (both operands are values): what the compound reduced to,
    -- which side decided it, and whether CSL's tie-break was what decided
  | JoinReleased
    -- ^ the @EVERY@ barrier: every arm satisfied and the @ONCE … WITHIN@
    -- (if any) met; the shared @HENCE@ runs. Also logged for an empty cast,
    -- which is vacuously satisfied.
  | JoinExpired !Branch !Rational
    -- ^ the @EVERY@ barrier: its @ONCE … WITHIN@ deadline (carried) has passed
    -- before every arm was satisfied, whether or not one was satisfied since;
    -- the shared @LEST@ runs, or the compound breaches
  | JoinFailed !Branch
    -- ^ the @EVERY@ barrier: a member definitively did not complete. To
    -- @LEST@ when the barrier has one; to a breach when the member's own
    -- breach stands as the barrier's
  | JoinStalled
    -- ^ the @EVERY@ barrier, with no @LEST@: a @MAY@ member's permission
    -- lapsed. Nothing was owed, so nothing is breached, but the join can
    -- never fire; the member's @FULFILLED@ stands as the barrier's value
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | Where a routed step sends control.
--
-- Under a barrier the member's @HENCE@ and @LEST@ slots hold the join's
-- sentinels rather than anything the drafter wrote, so for a norm whose
-- 'nkMember' is a 'Barrier', 'ToHence' reads "reported satisfied to the
-- join" and 'ToLest' "reported failed to the join"; the join's own step
-- follows.
data Branch
  = ToHence
  | ToLest
  | ToBreach   -- ^ no continuation to run: a 'ValBreached' is the result
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | §4.9's amendment: what a member's step did to its @EVERY@ join.
--
-- The representation chosen is a field on the member's own step, because
-- the fact belongs to that step: it is the match (or the expiry that
-- satisfies a @SHANT@) that satisfies the arm. The join's RELEASE is
-- deliberately not a value here, and is the join's own 'JoinReleased' step
-- instead: the last member's step cannot honestly say "released", because
-- whether the barrier fires is decided after it, by the @ONCE … WITHIN@
-- check ('JoinExpired' is the other answer). So a barrier's log reads
-- @MemberSatisfied 1 3@, @MemberSatisfied 2 3@, @MemberSatisfied 3 3@, and
-- then either 'JoinReleased' or 'JoinExpired'; the second can also come before
-- every arm is satisfied.
data JoinProgress
  = MemberSatisfied { done :: !Int, total :: !Int }
    -- ^ barrier: this member's arm is now satisfied, @done@ of @total@.
    -- The continuation is NOT released by this step, even at @done == total@.
  | ForkContinued { member :: !Int, total :: !Int }
    -- ^ fork: this member's own copy of the continuation runs now (its
    -- @HENCE@ on a match, its @LEST@ on an expiry), independently of the
    -- other members
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | What an @RBinOp2@ reduction did.
data JoinNote = MkJoinNote
  { jnResult   :: !JoinResult
  , jnRef      :: !(Maybe NormRef)
    -- ^ NORM-LOG-SPEC N8, review of P1 (W3c): which application of which
    -- compound this is. The site is the source range of the compound, where
    -- the machine still has the operands' expressions ('Nothing' otherwise),
    -- and the activation counts the times that site was entered, as a norm's
    -- does. 'Nothing' unless the norm log writer is on. Written for the norm
    -- log only; the step log's consumers never read it
  , jnOrigin   :: !(Maybe NormOrigin)
    -- ^ the hand-off that armed the compound (review of P1, W3b): the same
    -- parent link its operands carry. 'Nothing' for a compound armed from
    -- the top level, and when the writer is off
  , jnEnclosing :: ![NormRef]
    -- ^ the compounds this one is an operand of, innermost first, as
    -- 'nkEnclosing' is for a norm (P2). Empty for a compound outside every
    -- other, and when the writer is off
  , jnEffective :: !(Maybe Rational)
  , jnObserved  :: !(Maybe Rational)
    -- ^ SEESAW rule 2 (review of P1, W3a): a breached compound's own two
    -- instants, along its operand tree, a @RAND@ at the earlier effective
    -- instant and an @ROR@ at the later ('L4.Evaluate.ValueLazy.breachEffective',
    -- 'L4.Evaluate.ValueLazy.breachObserved' of the breach the compound
    -- reduced to). 'Nothing' for a fulfilled compound, because
    -- @FULFILLED@ carries no time; not built (NORM-LOG-SPEC §6.2, N1)
  , jnWinner   :: !(Maybe Side)
    -- ^ the operand whose value became the compound's; 'Nothing' when
    -- 'JoinPending'
  , jnTieBreak :: !Bool
    -- ^ 'True' when both operands had breached and the winner was chosen by
    -- CSL's convention — the left for @AND@, the right for @OR@ — because
    -- their breaches were simultaneous, or one carried no timestamp
    -- (an @ExplicitBreach@)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

data JoinResult
  = JoinFulfilled
  | JoinBreached !BreachSummary
  | JoinPending    -- ^ neither operand reducible: the @ValROp@ stands
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

data Side = LeftSide | RightSide | BothSides
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | The blame a breach carries, as far as the machine has forced it.
--
-- Since R-T3 (EVERY-EACH-QUANTIFIER-SPEC §6.1, built 2026-09-15) a breach
-- names EVERY obligation that failed — one entry each, no dedup — with one
-- of them the ANCHOR, the failure the breach's time comes from. The three
-- scalars here describe the anchor, exactly as the wire's scalars do
-- (@obligatedParty@ \/ @deadline@ in "L4.Evaluate.ValueLazyJSON"): they are
-- the headline, and for a single obligation's breach they are the whole
-- story. 'bsFailures' is the full list, the anchor among it at 'bsAnchor',
-- so a compound's non-anchor failures are never dropped.
data BreachSummary = MkBreachSummary
  { bsBlame     :: !(Maybe Text)     -- ^ the ANCHOR's party, printed as 'nkBearer'; 'Nothing' if unforced or nobody named
  , bsBlameName :: !(Maybe Text)     -- ^ the anchor's party, rendered as 'nkBearerName' when its fields were forced
  , bsStamp     :: !(Maybe Rational) -- ^ when the breach materialised (the anchor's revealing stamp); 'Nothing' for an @ExplicitBreach@
  , bsDeadline  :: !(Maybe Rational) -- ^ the anchor's deadline missed; equal to 'bsStamp' for a violated prohibition
  , bsFailures  :: ![FailureSummary] -- ^ every failure the breach names, in operand \/ roll \/ list order
  , bsAnchor    :: !Int              -- ^ the anchor's index into 'bsFailures' (0-based)
  , bsSite      :: !(Maybe SrcRange)
    -- ^ where the @BREACH@ was written, when this summary is of the breach that
    -- expression constructed (the 'Breached' step), with the module: a failure
    -- is the same failure to the log only if it was declared in the same place.
    -- 'Nothing' for the summary of a breach that came of a deadline, or of a
    -- compound of breaches ('JoinBreached'), which name no one expression
    -- (legalese/l4-ide#1377)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | One failed obligation of a breach, as far as forced — the log's view of
-- 'L4.Evaluate.ValueLazy.Failure'.
data FailureSummary
  = MissedSummary !(Maybe Text) !Text !Rational
    -- ^ the party (if forced), the action it owed (printed), the deadline it missed
  | DeclaredSummary !NamedParty !(Maybe Text) !Bool
    -- ^ @BREACH [BY p] [BECAUSE r]@: whom @BY@ named, the reason (if any, and read: a
    -- text written out is read where nothing has evaluated it, a name that holds a
    -- text is read, and nothing else is forced), and whether a @BECAUSE@ was given
    -- that the log did not read, which a reader must not take for none
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | Whom a @BREACH BY@ named, as far as forced. Whether the drafter named
-- anyone is a fact of the SOURCE, known regardless of forcing; whether the
-- machine has forced that party's cell is a fact of the RUN. The two are
-- kept apart because the log peeks and never forces: a @BREACH BY LIST bob,
-- alice@ leaves @bob@'s cell unforced unless something else shares it, and
-- collapsing "named but not yet known" into "nobody named" made the step
-- log deny a party the drafter had written (found 2026-09-16, review of the
-- PR-A absorb).
data NamedParty
  = NobodyNamed          -- ^ a bare @BREACH@: no @BY@
  | PartyNamed !(Maybe Text)
    -- ^ @BREACH BY p@: the party, if forced; 'Nothing' means named but not yet known
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | The log's mutable state, one per capture. Modelled on 'traceEval''s
-- @IORef (DList EvalTraceAction)@, with the two counters the key needs
-- beside it.
data DeonticLog = MkDeonticLog
  { dlSteps       :: !(IORef (DList DeonticStep))
    -- ^ the steps, newest-last
  , dlActivations :: !(IORef (Map (Maybe SrcRange) Int))
    -- ^ per site, how many times this trace has entered it ('nkActivation')
  , dlMembers     :: !(IORef (Map (Maybe SrcRange, Text) MemberOf))
    -- ^ the cast register: @(action site, bearer) ↦ membership@, written
    -- when an @EVERY@ assembles its family and read when a member's
    -- obligation meets the event stream. Keyed by value because the
    -- 'ValObligation' a member becomes has no slot for its membership.
  , dlJoinDone    :: !(IORef (Map (Maybe SrcRange) Int))
    -- ^ per barrier (join site), how many arms are satisfied so far
  , dlMemberLooks :: !(IORef (Set (Maybe SrcRange, Address)))
    -- ^ the state layer's re-offer mark (R6\/S3, 2026-09-19): every event a
    -- barrier member has looked at, as @(join site, the event's store
    -- address)@, written at @Contract1@ when the looking obligation is a
    -- barrier member. Keyed by the event's own address because the state
    -- layer's @LEST@ is handed the members' own cells, not copies — the act
    -- layer's mark ('L4.EvaluateLazy.ContractFrame.Reoffered') is on a copy
    -- it allocates, and the machine reads that one at @Contract5@; this one
    -- the machine never reads. Keyed by the join too, so that a sibling
    -- barrier's members, or an @AND@ operand that scanned the same cells
    -- earlier, do not make a fresh look read as a second one.
  , dlAnswered    :: !(IORef Bool)
    -- ^ the directive's answer is known, and only being worked out for printing
    -- ('dsOwn')
  , dlKeepSteps   :: !Bool
    -- ^ keep the steps in 'dlSteps'. 'True' for the step log
    -- ('L4.EvaluateLazy.captureDeonticSteps'); 'False' when the log is here
    -- only to feed the norm log writer, which keeps no look steps (N6)
  , dlWriteFates  :: !Bool
    -- ^ project every fate-bearing step to a 'L4.Evaluate.NormLog.NormEntry'
    -- in the evaluation's norm ledger (NORM-LOG-SPEC N5, N6). Off in P1
    -- unless the evaluation's configuration turns the writer on
  , dlOrigins     :: !(IORef (Map Int (NormOrigin, Maybe Rational)))
    -- ^ N8's carrier: a hand-off registers the parent it hands off from here,
    -- with the stamp of the event that revealed the hand-off (review of P1,
    -- W2), and binds the key in the continuation's environment; the norm that
    -- the continuation arms reads it back at 'armNormKey'. Written only when
    -- 'dlWriteFates' is on. The key carries 'dlEpoch', so that a continuation
    -- shared from another evaluation (a residual defined in an imported
    -- module) is not read against this evaluation's table (review of P1, W1)
  , dlEpoch       :: !Int
    -- ^ which evaluation's table a key in 'dlOrigins' belongs to: unique per
    -- log, so a key made by another directive's log is told from this one's
  , dlCompounds   :: !(IORef (Map Int (NormRef, [NormRef], [(Int, Int)])))
    -- ^ the sibling-check scope of each @AND@\/@OR@ application the writer
    -- has seen start, with the identity its join entry carries (review of P1,
    -- W3c), the compounds it is an operand of, innermost first (P2), and the
    -- operand path it started on, which its own entry is tagged with (N18).
    -- Written only when 'dlWriteFates' is on
  , dlPendingArmed :: !(IORef [(NormKey, Reference, Maybe Rational, [(Int, Int)])])
    -- ^ norms armed while their arming clock was still an unevaluated thunk,
    -- NEWEST first (an append here made an @EVERY@ with many members
    -- quadratic: review of P1, cost), each with the reference holding that
    -- clock, the observed stamp of the hand-off that armed it, if there
    -- was one, and the operand path it was armed on (N18). The writer only
    -- peeks, and a root norm's clock is forced at
    -- its first event, so an 'Armed' entry written at the moment of arming
    -- would carry no instant exactly when it matters. It is written instead
    -- before the next entry once the clock has been forced
    -- ('L4.EvaluateLazy.Machine.flushArmed'), or at the end of the directive
    -- with whatever is known
  , dlBreachOrigin :: !(IORef (Maybe NormOrigin))
    -- ^ the origin of the hand-off whose continuation has just evaluated to a
    -- declared @BREACH@, until the breach is stamped and logged (N7 rule 2).
    -- Set and read with no event taken between, so a paused operand never
    -- sees another's
  , dlRelookScope :: !(IORef [Maybe SrcRange])
    -- ^ the joins whose state-layer @LEST@ hand-off the machine is
    -- currently inside, innermost first: pushed by @barrierStateLest@ and
    -- popped by the @RestoreCurrentParty@ frame that hand-off already
    -- leaves on the stack (so the extent is exactly the continuation's,
    -- unwinding included). A look at @Contract1@ is a re-look iff its event
    -- is in 'dlMemberLooks' under one of these joins — the enclosing ones
    -- too, since a barrier nested under another's @LEST@ is handed cells
    -- the outer members had looked at. Empty outside any such hand-off, so
    -- members' own parallel looks at one stream are never marked.
  , dlEnding :: !(IORef (Maybe (Int, [NormKey])))
    -- ^ the @UNTIL@ or @EXPIRES@ whose part is told that no more events come, by its
    -- number, and what waited in the part and does not wait on, latest first
    -- ('DroppedByEnd')
  , dlHorizon     :: !(IORef (Maybe Rational))
    -- ^ the latest event stamp a guard has been matched at (N4b, review of
    -- P2b B1): with the entries' observed instants it is how far the run has
    -- got, and a read asks at no later an instant. Written only when
    -- 'dlWriteFates' is on
  , dlRunDepth    :: !(IORef Int)
    -- ^ 1 while a contract run that started at the top is on the stack, else
    -- 0: a contract value applied to its time and events at depth 0 starts a
    -- run, and the application of an operand or a continuation is inside one.
    -- Written only when 'dlWriteFates' is on
  , dlRunStart    :: !(IORef Int)
    -- ^ how many entries the norm ledger held when the current run began: a
    -- read sees the entries from there on, so a second run in one directive
    -- (@EVALTRACE@ twice) does not read the first's norms (review of P2b, B2)
  , dlResumedRun  :: !(IORef ResumedRun)
    -- ^ whether the current run arms a norm that goes on from one an earlier run
    -- left waiting (@EVALTRACE@ on what an earlier @EVALTRACE@ returned): the
    -- record of that earlier run is not this run's, so a read whose answer
    -- could turn on it is refused ('finishNormRead'; the GM session's decision of 2026-12-26, pending Meng's review,
    -- on the treaty cut in two calls)
  , dlEventStamps :: !(IORef (Map Rational (Set Address)))
    -- ^ for each event stamp a guard has been matched at, the events (by the address of the
    -- stream at them) that it was matched at: a stamp with two events is shared by them, and a read at the
    -- second cannot tell a decision of the first from one of its own ('finishNormRead';
    -- legalese/l4-ide#1456). Written only when 'dlWriteFates' is on
  , dlParties     :: !(IORef (Map (Maybe SrcRange, Int) WHNF))
    -- ^ the party of each norm the machine has forced, as a value, by the norm's site and
    -- activation (its 'NormRef'), kept when the party is forced and not yet worked out
    -- whole. The log never forces a party; a read may, and so works out what is left, and
    -- gives every entry of a norm the party's text ('L4.EvaluateLazy.Machine.completeBearers').
    -- Written only when 'dlWriteFates' is on
  }

-- | Whether a run goes on from an earlier one ('dlResumedRun').
data ResumedRun
  = FreshRun
    -- ^ it arms nothing that an earlier run left
  | ResumedHere
    -- ^ it goes on from a run of this evaluation, whose record is in the log before 'dlRunStart'
  | ResumedElsewhere
    -- ^ it goes on from a residual that another evaluation left (its mark carries
    -- another epoch, or is not yet worked out): that record is not in this log at all
  deriving stock (Eq, Show)

-- | The step log: steps kept, no fates written.
newDeonticLog :: IO DeonticLog
newDeonticLog = newDeonticLogWith True False

-- | A log that keeps its steps ('True') and/or writes fates ('True'). With
-- neither it is inert and callers should not install it.
newDeonticLogWith :: Bool -> Bool -> IO DeonticLog
newDeonticLogWith keep write =
  MkDeonticLog <$> newIORef mempty <*> newIORef Map.empty <*> newIORef Map.empty <*> newIORef Map.empty
    <*> newIORef Set.empty <*> newIORef False <*> pure keep <*> pure write <*> newIORef Map.empty
    <*> (hashUnique <$> newUnique) <*> newIORef Map.empty <*> newIORef []
    <*> newIORef Nothing <*> newIORef [] <*> newIORef Nothing <*> newIORef Nothing <*> newIORef 0 <*> newIORef 0 <*> newIORef FreshRun <*> newIORef Map.empty
    <*> newIORef Map.empty

-- | The log as it stands, in cells of its own: what is written to the copy is not in the
-- one it was made from.
copyDeonticLog :: DeonticLog -> IO DeonticLog
copyDeonticLog l =
  MkDeonticLog <$> copy l.dlSteps <*> copy l.dlActivations <*> copy l.dlMembers <*> copy l.dlJoinDone
    <*> copy l.dlMemberLooks <*> copy l.dlAnswered <*> pure l.dlKeepSteps <*> pure l.dlWriteFates <*> copy l.dlOrigins
    <*> pure l.dlEpoch <*> copy l.dlCompounds <*> copy l.dlPendingArmed
    <*> copy l.dlBreachOrigin <*> copy l.dlRelookScope <*> copy l.dlEnding <*> copy l.dlHorizon <*> copy l.dlRunDepth <*> copy l.dlRunStart
    <*> copy l.dlResumedRun <*> copy l.dlEventStamps <*> copy l.dlParties
  where
    copy :: IORef a -> IO (IORef a)
    copy r = readIORef r >>= newIORef
