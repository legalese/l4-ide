-- | The run-time check on compounds whose operands read each other's records
-- (smucclaw/l4-ide#1069; NORM-LOG-SPEC card N10, "a run-time check now,
-- lockstep operands as the goal", extended here to black ink, which N10's
-- option B does not cover: N12 proposes that extension, and N12's ruling of
-- 2026-10-26 holds it until goal A lands, so that reach is not ruled; the
-- norm log, red ink, is reached too since 2026-12-26: 'checkNormRead' and
-- 'checkNormWrite', NORM-LOG-SPEC §6.5, STATES condition 5).
-- N20 amends N10: once goal A is built as N20 says, the check is unruled for
-- streams whose stamps never go backwards. It is not built as N20 says
-- (below), so the check is still N10's option B here.
--
-- A @RAND@ runs its operands in step (N10's goal, option A; Note [Operands in
-- step] in 'L4.EvaluateLazy.Machine'): event n of the @#TRACE@ is handed to
-- the left operand and then to the right before event n+1 is handed to
-- either. An @EVERY … UPON EACH@ and the distributive @EVERY@ fold their
-- members into the same right-nested @RAND@, so their members run in step
-- too, with or without an evaluation trace (@#EVALTRACE@, the REPL). An
-- @ROR@ runs in step too (NORM-LOG-SPEC N17), an alternative that refuses
-- included (card S1's held refusal), except one with an alternative that
-- reads an unknown input ('L4.EvaluateLazy.Machine.heldBackFromStep'), which
-- still runs operand-major, the left operand over the whole trace and then
-- the right.
-- All operands share one ledger, whose entries carry no contract instant.
--
-- In Hvitved's contract specification language, which L4's contract evaluator
-- follows (@jl4/README.md@), a conjunct is a function of the trace alone
-- (thesis Def. 2.2.7, p. 35; Fig. 2.8, p. 49): CSL has no shared state, so an
-- operand reading its sibling's record is outside CSL. In step, a read sees
-- the sibling's records from earlier events and none from later ones, which
-- is the reading the shared ledger has when the trace is taken one event at a
-- time; what in step cannot order, this module refuses, and refusing keeps L4
-- inside CSL. For operands that do not read each other's records the check
-- observes and never fires, so verdicts, breach instants and blamed parties
-- are exactly what they were.
--
-- This module holds the check's state and its rules; the machine calls
-- 'checkRead' at every @RECALL@ and 'checkWrite' at every @RECORD@, @COMMIT@,
-- @ATTEST@ and @ADVISE@ made inside a compound's operand, and turns a 'Left'
-- into an evaluation error. Two accesses are ordered by their contract
-- instants and, at one instant, by the number of steps the compound where
-- their operands part had taken when each was made ('addStep'; 'earlier'):
-- in step, a later event has a later step, and so has a later deadline of those
-- that one event shows have passed. The check
-- refuses a read that saw a sibling's record not 'earlier' than it, a read
-- that missed one 'earlier' than it, and a @RECALL ALL@ that saw sibling
-- records out of that order, unless they are known to be equal and part at a
-- @RAND@. The check changes no read, stores nothing in
-- the ledger, and forces nothing: a compound's time that is still a thunk is
-- logged as the compound's start ('StartOf') and filled in once the machine
-- has evaluated it for its own reasons.
--
-- What is refused in step, where the rulings give an answer this build does
-- not compute: a read and a sibling's record made in ONE step, which is at one
-- instant (two operands that match one event, or two deadlines that passed
-- together). N19 (2026-10-26) rules it: a match does not see what a sibling
-- records while matching the same event. That is not built (no snapshot of the
-- ledger for a step), so the check refuses it rather than answer in operand
-- order; that is N10's option B. What N20 rules, that every deadline is settled
-- before any operand matches the event, is built (legalese/l4-ide#1200; Note
-- [One event, one instant at a time] in "L4.EvaluateLazy.Machine"), so accesses
-- at two instants that one event shows are made in the order of the instants.
-- An @ROR@ run one operand after the other, or a
-- barrier (@EVERY … ONCE ALL HAVE@), inside an operand goes over events the
-- compound has already taken (that @ROR@'s right operand, the barrier's later
-- members and its join), so an access inside one carries no event count for
-- the compounds outside it ('takenOn'), and is ordered against their other
-- operands by instant alone.
--
-- An @ROR@ whose left operand is @FULFILLED@ never runs its right one, so a
-- record the right one would have made is never in the ledger. Written the
-- other way round, the same alternative would have run first and could have
-- made it, so a read that misses it depends on how the alternatives are
-- written. At that short cut the machine hands 'registerUnrun' every record
-- the unrun alternative can reach (the @RECORD@s, @COMMIT@s and @ADVISE@s in
-- its expressions and in the definitions they use, followed through the
-- heap without forcing anything), and the check refuses a read of such a
-- cell on another side of a compound, made before or after, unless it is
-- strictly earlier than the @ROR@'s start, from which the alternative's
-- records would date. This is the one rule that guesses: the alternative
-- might never have made the record (assumed, not ruled). An @ROR@ run in step
-- does the same at the one short cut it has, an alternative fulfilled before
-- the first event. Otherwise it does what N17 and N18 (2026-10-26) rule: every
-- alternative steps on every event, and a losing alternative's entries are
-- kept, tagged, and skipped by a plain @RECALL@ made after the choice settles.
-- That changes what a read on another side of a compound sees, so it is held
-- to the order rule too ('registerChange').
--
-- A side can run another contract with @EVALTRACE@, whose clock says nothing of
-- when its reads and records are made as the other side sees it. So the check
-- counts them at the clock of the side that needed the run ('beginInnerRun').
--
-- What it does not see, sorted by how it fails:
--
-- * Not silent any more, since NORM-LOG-SPEC N19 (2026-10-26): two operands
--   that write one cell, with no read of it inside the compound, are checked
--   against each other too ('checkWrite', rules 4 and 5), because what reads
--   the ledger after the compound (@l4 run@'s listing, an @l4 explore@
--   property) gets the cell's last entry. Different values at one event stop
--   the run, as N19 rules; a record that lands after a sibling's record from
--   a later instant, which in step takes a list of events whose stamps go
--   backwards or an @ROR@ that is not run in step, is refused. Equal values pass both,
--   and a @RECALL@ made later passes them too (legalese/l4-ide#1252); so does
--   a @RECALL ALL@ when the two records part at a @RAND@ (ruled by Meng
--   2026-12-24: two records, one on each side of an "and", are two records, and
--   a @RECALL ALL@ lists both), and not when they part at an @ROR@ (assumed,
--   not ruled: still refused).
-- * Silent: a read whose evaluation is deferred (a @RECALL@ in an input or a
--   @LET@ that is first needed later) is checked where it is forced, not where
--   it is written. One in a recorded value is checked where the value is recorded
--   if it is reached in the first steps there (@recordingSteps@), and otherwise
--   not at all, though it answers as of then, and a note says so
--   (@noteUnchecked@, legalese/l4-ide#1093).
-- * Not silent any more, since legalese/l4-ide#1264: a definition with no
--   inputs that reads the ledger is given the answer it already has while
--   nothing has been recorded since (the read cache is keyed on the ledger's
--   version, N12's option D, legalese/l4-ide#1237), and one that also records
--   is worked out once. A use served that way makes no read of its own, so the
--   machine shows the check the reads the value stands for (@replayReads@ in
--   @L4.EvaluateLazy.Machine@) and the use is checked as the @RECALL@ written
--   in its place would be. The place a refusal names is that of the earliest
--   read of the cell in the value.
-- * Over-refusal, by design (assumed, not ruled): @EVAL AS OF SYSTEM TIME@
--   and @EVAL UNDER VALID TIME@ bounds are not applied, so a write such a
--   bound would hide is still compared; and an access whose instant is never
--   known counts as simultaneous with every other. Equal as printed is equal
--   here: a non-whole number prints through @Double@, so two numbers that differ
--   past its precision pass for equal, and a @RECALL ALL@ then shows which came
--   first (legalese/l4-ide#1252); two functions print alike too.
module L4.EvaluateLazy.SiblingReads
  ( LedgerKey (..)
  , OperandPath
  , Scope (..)
  , Clock (..)
  , Access (..)
  , CellLog (..)
  , Host (..)
  , SiblingState (..)
  , PossibleWrite (..)
  , Unrun (..)
  , emptySiblingState
  , inCompound
  , openScope
  , knownScope
  , reopenScope
  , leaveScope
  , traceHere
  , startKnown
  , addStep
  , beginInnerRun
  , checkRead
  , checkWrite
  , checkNormRead
  , checkNormWrite
  , normLogKey
  , joinCell
  , Change (..)
  , registerChange
  , registerUnrun
  , siblingReadMarker
  , isSiblingReadRefusal
  , lineOf
  ) where

import Base
import Control.Applicative ((<|>))
import Data.Char (toUpper)
import qualified Base.Map as Map
import qualified Base.Text as Text
import qualified Data.IntMap.Strict as IntMap
import Data.IntMap.Strict (IntMap)
import Data.Sequence (Seq, (|>))
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import L4.Evaluate.ValueLazy (Address, Reference (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))

-- | Which ledger a cell lives in: the shared official record (@COMMIT@,
-- @ATTEST@, @RECALL OFFICIAL's@) or one party's own (@RECORD@, @ADVISE@,
-- @RECALL@, @RECALL p's@), keyed exactly as the machine keys it.
data LedgerKey = OfficialKey | OwnKey !Text
  deriving stock (Eq, Ord, Show)

-- | The compound operands an evaluation is inside, innermost first: each a
-- compound's scope (a fresh number per application of a compound to its
-- events) and the side, 0 for the left operand and 1 for the right.
type OperandPath = [(Int, Int)]

-- | What a message needs to know about one compound: its operator and how to
-- name each side.
data Scope = MkScope
  { scOp    :: !Text
  , scLeft  :: !Text
  , scRight :: !Text
  , scLeftAt  :: !(Maybe SrcRange)
    -- ^ where the left operand is written, when it is source: what tells one side from another
    -- whatever has become of the others, as the label does not (a rule called from two sides is
    -- named alike on both), and as the index of the operand does not (a side that is lost leaves
    -- the others with a smaller index). 'Nothing' for an @EVERY@'s member, which is not source
  , scRightAt :: !(Maybe SrcRange)
  , scFork  :: !Bool
    -- ^ the compound looks like the members of an @EVERY@, folded into a
    -- @RAND@ (its left operand is an obligation value, not source); it
    -- only adds a sentence to the message, so a wrong guess costs nothing
  , scLockstep :: !Bool
    -- ^ the machine runs this compound's operands in step, one event at a
    -- time (a @RAND@, 'L4.EvaluateLazy.Machine'\'s @Lockstep@ frame), so the
    -- events its operands have taken order two of its accesses at one instant
  }
  deriving stock Show

-- | When an access happened, as the machine knew it at the time.
data Clock
  = At !Rational
    -- ^ an event's stamp, a hand-off's clock (the act's stamp under @HENCE@,
    -- the missed deadline under @LEST@), an obligation's arming, or a
    -- compound's own time when an operand starts
  | StartOf !Int
    -- ^ the start of the compound with this scope, whose time was still a
    -- thunk then: the check never forces it, and reads it once something
    -- else has ('startKnown')
  | Unclocked
  deriving stock (Eq, Show)

-- | What a side of a compound was doing when it began a run of another contract
-- that it needs for a value or a condition ('beginInnerRun').
data Host = MkHost
  { hoFrom  :: !Int
    -- ^ the scope number the next compound would have got: a compound with a
    -- smaller one is outside the run, and one with this or a greater is in it
  , hoClock :: !Clock
  , hoTaken :: !(IntMap Int)
    -- ^ 'acTaken' for an access made by the side itself at that moment
  }
  deriving stock (Eq, Show)

-- | One logged read or write.
data Access = MkAccess
  { acInstant :: !(Maybe Rational)
    -- ^ the contract instant, as far as it is known now: 'acClock' resolved
    -- against the compound start times known when the access is compared
  , acClock   :: !Clock
  , acPath    :: !OperandPath
  , acSite    :: !(Maybe SrcRange)
  , acVerb    :: !Text
    -- ^ @RECORD@, @COMMIT@ or @ADVISE@ for a write; @RECALL@ or
    -- @RECALL ALL@ for a read
  , acTaken   :: !(IntMap Int)
    -- ^ for each in-step compound on 'acPath', how many events it had handed
    -- its operands when the access was made ('ssTaken')
  , acValue   :: !(Maybe Text)
    -- ^ for a write, the value written, printed, when every part of it was
    -- already evaluated (the check forces nothing); 'Nothing' for a read, or
    -- when part of the value is still a thunk
  , acSerial  :: !(Maybe Int)
    -- ^ for a write, its serial in the ledger, by which a plain read's check
    -- leaves out an entry the read does not see (N18); 'Nothing' otherwise
  , acHosts   :: ![Host]
    -- ^ the runs of other contracts it was made in, innermost first: a compound
    -- outside one of them sees it at the clock of the side that needed that run
    -- ('seenFrom'), and not at 'acInstant'
  , acSeen    :: !(Maybe Rational)
    -- ^ for an access to the norm log ('normLogKey'): the instant a read asks
    -- as at, or the instant from which an entry a write makes is in a read's
    -- past (the instant it was observed: the reader counts an entry from the
    -- first event that showed it); 'Nothing' for a ledger access, and for an
    -- entry with no instant, which every read could see
  , acSensitive :: !Bool
    -- ^ for a read of the norm log: whether a compound's outcome can change its
    -- answer. Only the words about what is still outstanding and about repair
    -- look at whether a compound had decided ('decidedWithout' and the cure of a
    -- failure); the other six ask what a norm's own entry says, which a compound's
    -- decision does not alter, so a compound's outcome written after such a read
    -- is nothing the read could have missed. 'True' for every other access
  , acSettles :: !Bool
    -- ^ for a read of the norm log: whether the settle of an @ROR@ can change its answer. A norm on
    -- the side that lost is left out of @OUTSTANDING@, @EVER FAILED@, @UNCURED@ and @REPAIRED@ once
    -- the settle has been shown (N18; #1450, remedy 4), so a read of one of those, made beside an
    -- @ROR@ that settles at the same event, would answer by the order the sides run in. (A read inside
    -- it is not compared: the fulfilment carries no effective instant, and a read does not see the
    -- consequence of its own event, N19.)
    -- It is compared with the outcome of an @ROR@ fulfilled in step, and with no other. 'True'
    -- for every other access
  , acTie :: !Bool
    -- ^ for a read of the norm log: whether another event shares the stamp of the event the read
    -- is made at. Such a read cannot tell a compound that the other event decided from one that its
    -- own event decides, so a compound that took effect at that stamp is refused it by name
    -- (legalese/l4-ide#1456). 'False' for every other access
  }
  deriving stock (Eq, Show)

-- | Every logged write to one cell, oldest first, every logged read of it,
-- and every change of what a plain @RECALL@ sees of it ('registerChange').
data CellLog = MkCellLog
  { clWrites  :: !(Seq Access)
  , clReads   :: ![Access]
  , clChanges :: ![Access]
  }
  deriving stock Show

emptyLog :: CellLog
emptyLog = MkCellLog Seq.empty [] []

-- | The check's state for one directive. Reset with the ledger.
data SiblingState = MkSiblingState
  { ssPath   :: !OperandPath
  , ssClock  :: !Clock
  , ssStarts :: !(IntMap Rational)
    -- ^ the start times of compounds whose time was a thunk when they started,
    -- once the machine has evaluated it for some other reason
  , ssScopes :: !(IntMap Scope)
  , ssCells  :: !(Map (LedgerKey, Text) CellLog)
  , ssNext   :: !Int
    -- ^ the next scope number. Kept here rather than drawn from the
    -- machine's supply, so that the check moves no address or unique.
  , ssTaken  :: !(IntMap Int)
    -- ^ for each compound whose operands run in step, by scope, how many
    -- steps they have taken: with each event of its stream, one to work out
    -- their deadlines, one for each instant at which a deadline that the event
    -- has passed lapses, and one to look at it as an act (Note [One event, one
    -- instant at a time] in "L4.EvaluateLazy.Machine"). Two accesses made in
    -- different steps are ordered by them even at one instant.
  , ssBehind :: !Int
    -- ^ how many of the outermost entries of 'ssPath' belong to compounds
    -- whose events are being taken again: inside a barrier ('startBarrier'
    -- in "L4.EvaluateLazy.Machine"), the members after the first and the
    -- join take events the compounds around it have already taken, so an
    -- access in there is not ordered by those compounds' counts. 0 outside.
  , ssUnrun  :: ![Unrun]
    -- ^ the @ROR@ alternatives the machine did not run, with the records
    -- each could have made ('registerUnrun')
  , ssHosts  :: ![Host]
    -- ^ the runs of other contracts the evaluation is in, innermost first
    -- ('acHosts'); empty but for a side that needs one
  , ssLeft   :: !(Map Address (Reference, Int))
    -- ^ the compounds that stood open when their events ran out, each with the
    -- mark its value carries and its scope ('leaveScope'), for a run that
    -- applies that value to more events ('reopenScope')
  , ssTraced :: !(Set (Int, Int))
    -- ^ the sides that have recorded, reached a record or read one, each with
    -- its scope ('traceHere')
  }
  deriving stock Show

-- | A record an alternative of an @ROR@ can make: in the ledger kind its
-- verb names, of the cell named ('Nothing' when the name is computed, which
-- matches every cell of that kind), at a site.
data PossibleWrite = MkPossibleWrite
  { pwOfficial :: !Bool
  , pwCell     :: !(Maybe Text)
  , pwSite     :: !(Maybe SrcRange)
  , pwVerb     :: !Text
  }
  deriving stock (Eq, Ord, Show)

-- | An alternative of an @ROR@ that settled without it, so that the machine
-- never ran it, or ran it only until it refused (card S1).
data Unrun = MkUnrun
  { unScope  :: !Int
    -- ^ the @ROR@'s scope
  , unSide   :: !Int
    -- ^ which alternative it is: 1, the right one, for an alternative never
    -- run because the left was fulfilled; 0 or 1 for one that refused
  , unRefused :: !Bool
    -- ^ it ran, and refused: the records it made before are in the ledger, and
    -- what it could still have made is what this holds
  , unPath   :: !OperandPath
    -- ^ the path the alternative would have run on
  , unClock  :: !Clock
    -- ^ the @ROR@'s start: the alternative's records would date from then on
  , unWrites :: ![PossibleWrite]
  , unHosts  :: ![Host]
    -- ^ as 'acHosts'
  }
  deriving stock Show

emptySiblingState :: SiblingState
emptySiblingState = MkSiblingState [] Unclocked IntMap.empty IntMap.empty Map.empty 0 IntMap.empty 0 [] [] Map.empty Set.empty

-- | The operands of the in-step compound with this scope take their next step.
addStep :: Int -> SiblingState -> SiblingState
addStep s st = st {ssTaken = IntMap.insertWith (+) s 1 st.ssTaken}

-- | What 'acTaken' records for an access made now on @path@: the counts of
-- the in-step compounds the access is taking its event from at the head of
-- their streams. Walking out from the innermost compound, that stops at the
-- first compound that is not in step (an @ROR@ run one operand after the
-- other, whose right operand takes again the events its left one took) and at the compounds a barrier is
-- taking events again from ('ssBehind'). An access with no count for the
-- compound where it parts from another is ordered by instant alone, and at
-- one instant not at all ('earlier').
takenOn :: OperandPath -> SiblingState -> IntMap Int
takenOn path st = IntMap.fromList
  [ (s, n)
  | (s, _) <- takeWhile inStep (take (length path - st.ssBehind) path)
  , Just n <- [IntMap.lookup s st.ssTaken] ]
  where
    inStep (s, _) = maybe False (.scLockstep) (IntMap.lookup s st.ssScopes)

-- | A side of a compound begins a run of another contract, with @EVALTRACE@,
-- whose answer it needs for a value or a condition. The run has a clock and
-- events of its own, which say nothing of when its reads and records are made as
-- the other side sees it: that is when the side needed them. So against a
-- compound outside the run they count at the side's clock, and only the sides of
-- a compound inside it are ordered by the run's own (legalese/l4-ide#1332;
-- assumed, not ruled).
beginInnerRun :: SiblingState -> SiblingState
beginInnerRun st = st {ssHosts = MkHost st.ssNext st.ssClock (takenOn st.ssPath st) : st.ssHosts}

-- | The run of another contract, if any, that something was made in and the
-- compound with this scope is outside of: the outermost one.
hostAt :: Int -> [Host] -> Maybe Host
hostAt s hosts = listToMaybe (reverse (takeWhile ((s <) . (.hoFrom)) hosts))

-- | An access as the compound with this scope sees it.
seenFrom :: SiblingState -> Int -> Access -> Access
seenFrom st s a = case hostAt s a.acHosts of
  Nothing -> a
  Just h  -> a {acInstant = instantOf st h.hoClock, acClock = h.hoClock, acTaken = h.hoTaken}

-- | A compound meets its events at @clock@ ('Nothing' while its time is a
-- thunk): a fresh scope, and the left operand's path into it.
openScope :: Scope -> Maybe Rational -> SiblingState -> (Int, SiblingState)
openScope sc clock st =
  ( st.ssNext
  , st { ssPath = (st.ssNext, 0) : st.ssPath
       , ssClock = maybe (StartOf st.ssNext) At clock
       , ssScopes = IntMap.insert st.ssNext sc st.ssScopes
       , ssNext = st.ssNext + 1
       } )

-- | A compound's events ran out while it was open: the value it leaves carries
-- this mark.
leaveScope :: Reference -> Int -> SiblingState -> SiblingState
leaveScope mark s st = st {ssLeft = Map.insert mark.address (mark, s) st.ssLeft}

-- | A compound that an earlier run left open meets more events, and is the same
-- compound: what its sides read and recorded then, and which side did, still
-- counts (legalese/l4-ide#1260, cases 3 and 5). So it takes its old scope, and
-- its count of events goes on from there; and its sides go on as they ran before,
-- in step or one after the other ('scLockstep'). The number that is new names only
-- this start, for a clock that is not worked out yet ('StartOf'), and the gates.
reopenScope :: Reference -> Int -> Maybe Rational -> SiblingState -> ((Int, Int), SiblingState)
reopenScope mark s clock st =
  ( (st.ssNext, s)
  , st { ssPath = (s, 0) : st.ssPath
       , ssClock = maybe (StartOf st.ssNext) At clock
       , ssNext = st.ssNext + 1
       , ssLeft = Map.delete mark.address st.ssLeft
       } )

-- | The scope of the compound that left this mark, if it can be taken up here.
--
-- 'Nothing' when it cannot be the same compound, and has to be opened as a new
-- one: the value was left in another evaluation, or has been gone on with
-- already, since what one run does then says nothing of the other; or it stands
-- now inside a compound, or a run of another contract, that began after it, and
-- a path's numbers have to fall from the innermost out.
knownScope :: Reference -> SiblingState -> Maybe (Int, Scope)
knownScope mark st = case Map.lookup mark.address st.ssLeft of
  Just (kept, s)
    | kept.pointer == mark.pointer
    , all ((< s) . fst) (take 1 st.ssPath)
    , all ((<= s) . (.hoFrom)) (take 1 st.ssHosts) -> (s,) <$> IntMap.lookup s st.ssScopes
  _ -> Nothing

-- | The sides the evaluation is on have left a trace: a record, one reached under
-- a name, or a read. A side that has is kept once it is lost
-- ('L4.EvaluateLazy.Machine.rorSurvivor'). The sides around one that is in the set
-- are in it too.
traceHere :: SiblingState -> SiblingState
traceHere st = st {ssTraced = go st.ssPath st.ssTraced}
  where
    go (p : ps) traced | p `Set.notMember` traced = go ps (Set.insert p traced)
    go _ traced = traced

-- | The start time of the compound with this scope, now that it is known.
startKnown :: Int -> Rational -> SiblingState -> SiblingState
startKnown s t st = st {ssStarts = IntMap.insert s t st.ssStarts}

-- | A clock as an instant, as far as it is known now.
instantOf :: SiblingState -> Clock -> Maybe Rational
instantOf st = \ case
  At t      -> Just t
  StartOf s -> IntMap.lookup s st.ssStarts
  Unclocked -> Nothing

-- | A cell's log with every write's and read's instant resolved as far as it
-- is known now. A change's is resolved where it is compared ('checkRead').
resolved :: SiblingState -> CellLog -> CellLog
resolved st cl = cl {clWrites = fmap (resolvedAccess st) cl.clWrites, clReads = map (resolvedAccess st) cl.clReads}

resolvedAccess :: SiblingState -> Access -> Access
resolvedAccess st a = a {acInstant = instantOf st a.acClock}

-- | Whether the evaluation is inside some compound's operand. Outside every
-- compound nothing is logged: such an access can never be a sibling's.
inCompound :: SiblingState -> Bool
inCompound s = not (null s.ssPath)

-- | The scope at which two paths take different sides, if they do: the
-- compound one access is on the left of and the other on the right of. The
-- scope numbers are unique per directive, so a shared number is a shared
-- compound.
divergence :: OperandPath -> OperandPath -> Maybe Int
divergence p q = listToMaybe [ s | (s, side) <- p, Just side' <- [lookup s q], side /= side' ]

-- | Two accesses on two sides of one compound: its scope, and the two as it sees
-- them.
apart :: SiblingState -> Access -> Access -> Maybe (Int, Access, Access)
apart st a b = (\ s -> (s, seenFrom st s a, seenFrom st s b)) <$> divergence a.acPath b.acPath

-- | @an ROR@, @an UNTIL@, @a RAND@.
withArticle :: Text -> Text
withArticle op = (if op `elem` ["ROR", "UNTIL", "EVERY"] then "an " else "a ") <> op

-- | The words every refusal message contains, so that a front end can tell a
-- sibling-read refusal from other evaluation errors without parsing it.
siblingReadMarker :: Text
siblingReadMarker = "read each other's records"

isSiblingReadRefusal :: Text -> Bool
isSiblingReadRefusal t = siblingReadMarker `Text.isInfixOf` t || siblingWriteMarker `Text.isInfixOf` t

-- | Whether access @a@ happened strictly before access @b@ in the trace's
-- time, as far as the compound with scope @s@, where the two diverge, can
-- tell: at an earlier instant; or, at one instant, while the compound's
-- operands were taking an earlier event of its stream, which only an in-step
-- compound knows ('acTaken'), since the trace orders two events with one
-- stamp as they were written. An unknown instant is never earlier, so a
-- comparison involving one refuses.
earlier :: Int -> Access -> Access -> Bool
earlier s a b = case (a.acInstant, b.acInstant) of
  (Just x, Just y)
    | x < y     -> True
    | x > y     -> False
    | otherwise -> case (IntMap.lookup s a.acTaken, IntMap.lookup s b.acTaken) of
        (Just m, Just n) -> m < n
        _                -> False
  _ -> False

-- | A @RECALL@ of @cell@ in @key@'s ledger, made now. Rules 1 and 3; the read
-- is logged when nothing refuses. A plain @RECALL@ does not see the entries
-- @hidden@ picks out (N18), so the rules leave them out, and it is held to
-- the changes of that view too ('registerChange').
--
-- 1. A record from the read's future: some entry the read sees was written by
--    a sibling at an instant at or after the read's.
-- 3. Records seen out of order: two entries the read sees, written by two
--    siblings of each other, stand in the ledger in an order other than the
--    order of their instants (or at one instant, where no order between them
--    is the trace's), and the read's answer depends on that order: the last
--    entry for @RECALL@, the whole list for @RECALL ALL@. A @RECALL@ passes
--    when the last entry and the one it is out of order with are known to
--    carry the same value ('knownEqual'): whichever of the two is last, it
--    answers the same (legalese/l4-ide#1252, NORM-LOG-SPEC N19: equal values
--    are not an error). A @RECALL ALL@ passes a pair of equal entries that part
--    at a @RAND@ (or at the members of an @EVERY@, which run as its sides):
--    exchanging two equal entries leaves the list as it is, and Meng ruled on
--    2026-12-24 that two records, one on each side of an "and", are two
--    records. Where the two part at an @ROR@ the @RECALL ALL@ is still refused,
--    assumed and not ruled ('partsAtRand'). 'checkWrite' (rules 4 and 5)
--    refuses, when the second of two sibling records is made, every pair that
--    is out of order and not known to be equal, so the pairs that reach this
--    rule are the equal ones: the rule is the guard for the day the two checks
--    come apart, and for a @RECALL ALL@ across an @ROR@.
checkRead :: LedgerKey -> Text -> Bool -> (Int -> OperandPath -> Bool) -> Maybe SrcRange -> (Rational -> Text) -> SiblingState -> Either Text SiblingState
checkRead key cell readAll hidden site inst st
  | not (inCompound st) = Right st
  | otherwise =
      case changed <|> future <|> outOfOrder <|> unrunMissed inst st key cell theRead of
        Just msg -> Left msg
        Nothing
          -- a read the log already ends with adds nothing to what a later
          -- write is compared with: a value served from the cache is shown to
          -- the check at every use (legalese/l4-ide#1264), and logging each
          -- one made the check of a write quadratic in the uses before it
          | (r : _) <- cl.clReads, r == theRead -> Right st
          | otherwise -> Right (traceHere st) {ssCells = Map.insert (key, cell) cl {clReads = theRead : cl.clReads} st.ssCells}
  where
    cl = resolved st (Map.findWithDefault emptyLog (key, cell) st.ssCells)
    writes
      | readAll = toList cl.clWrites
      | otherwise = [ w | w <- toList cl.clWrites, not (maybe False (`hidden` w.acPath) w.acSerial) ]
    -- the compound where the two records part is a RAND (an EVERY's members
    -- run as the sides of one): two records, one on each side of an "and"
    -- (ruled 2026-12-24). Where they part at an ROR the refusal stays, assumed
    -- and not ruled.
    partsAtRand s = maybe False ((== "RAND") . (.scOp)) (IntMap.lookup s st.ssScopes)
    theRead = MkAccess (instantOf st st.ssClock) st.ssClock st.ssPath site (if readAll then "RECALL ALL" else "RECALL") (takenOn st.ssPath st) Nothing Nothing st.ssHosts Nothing True True False
    changed
      | readAll = Nothing
      | otherwise = listToMaybe
          [ changeRefusal inst st key cell r c s
          | c0 <- cl.clChanges, Just (s, r, c) <- [apart st theRead (resolvedAccess st c0)]
          , not (earlier s c r) ]
    future = listToMaybe
      [ refusal inst st key cell (FutureSeen w) r w s
      | w0 <- writes, Just (s, r, w) <- [apart st theRead w0]
      , not (earlier s w r) ]
    outOfOrder
      | readAll = listToMaybe
          [ refusal inst st key cell (OutOfOrder a) (seenFrom st s theRead) b s
          | (i, a0) <- zip [0 :: Int ..] writes, (j, b0) <- zip [0 ..] writes, i < j
          , Just (s, a, b) <- [apart st a0 b0]
          , not (earlier s a b)
          , not (knownEqual a b && partsAtRand s) ]
      | otherwise = case reverse writes of
          -- the entry the read returns is the last in the ledger; the trace's
          -- order gives the same one only when it is later than every entry a
          -- sibling of it made, or the two have an order the trace knows
          lastW0 : _ -> listToMaybe
            [ refusal inst st key cell (OutOfOrder w) (seenFrom st s theRead) lastW s
            | w0 <- writes, Just (s, w, lastW) <- [apart st w0 lastW0]
            , not (earlier s w lastW)
            , not (knownEqual w lastW) ]
          [] -> Nothing

-- | A read that an alternative the machine did not run could have answered
-- differently: one on another side of a compound from an unrun alternative
-- that can make a record of the cell, unless the read is strictly earlier
-- than the @ROR@'s start.
unrunMissed :: (Rational -> Text) -> SiblingState -> LedgerKey -> Text -> Access -> Maybe Text
unrunMissed inst st key cell r0 = listToMaybe
  [ unrunRefusal inst st key cell r un pw s
  | un0 <- st.ssUnrun, pw <- un0.unWrites, possiblyWrites pw key cell
  , Just s <- [divergence r0.acPath un0.unPath]
  , let r  = seenFrom st s r0
        un = maybe un0 (\ h -> un0 {unClock = h.hoClock}) (hostAt s un0.unHosts)
  , not (beforeStart st r un) ]

-- | Could this possible write land in @key@'s ledger under @cell@?
possiblyWrites :: PossibleWrite -> LedgerKey -> Text -> Bool
possiblyWrites pw key cell =
  pw.pwOfficial == (key == OfficialKey) && maybe True (== cell) pw.pwCell

-- | Was the read made strictly before the unrun alternative could have
-- started making records? An unknown instant is never before.
beforeStart :: SiblingState -> Access -> Unrun -> Bool
beforeStart st r un = case (r.acInstant, instantOf st un.unClock) of
  (Just x, Just y) -> x < y
  _                -> False

-- | An alternative (@side@, 0 or 1) of the @ROR@ with this scope was not run,
-- because the other was fulfilled first, or refused (@refused@) and was held,
-- and it can make these records: refuse if a read already made on another side
-- could have seen one of them, and otherwise remember them for the reads still
-- to come ('unrunMissed').
registerUnrun :: Int -> Int -> Bool -> OperandPath -> Clock -> [PossibleWrite] -> (Rational -> Text) -> SiblingState -> Either Text SiblingState
registerUnrun scope side refused outer clock writes inst st
  | null writes = Right st
  | otherwise = case listToMaybe missed of
      Just msg -> Left msg
      Nothing  -> Right st {ssUnrun = un : st.ssUnrun}
  where
    un = MkUnrun scope side refused ((scope, side) : outer) clock writes st.ssHosts
    missed =
      [ msg
      | ((key, cell), cl0) <- Map.toList st.ssCells
      , let cl = resolved st cl0
      , r <- reverse cl.clReads
      , Just msg <- [unrunMissed inst st {ssUnrun = [un]} key cell r] ]

-- | Why what a plain @RECALL@ sees of a cell changed (NORM-LOG-SPEC N18).
data Change
  = Settled
    -- ^ an @ROR@ settled, and dropped a side whose records are in the cell
  | Returned
    -- ^ a side that was not dropped used a name whose record had been hidden
    -- with the side that first used it (CURTAINCALL)
  deriving stock (Eq, Show)

-- | The plain view of these cells may have changed: an @ROR@ settled, or a
-- hidden record came back. A @RECALL@ on another side of a compound sees a
-- cell one way before and another after, so the two are ordered, or the run
-- stops. Without this the order the sides of a @RAND@ are written in would
-- decide what a @RECALL@ sees at the event where an @ROR@ settles (N19).
--
-- The change is made at @clock@: a choice settles at the deadline that
-- lapsed, or at the act (legalese/l4-ide#1200). A plain read already made
-- passes if it is dated before that, or was made while the two sides were
-- taking an earlier event of the trace and is not dated after it (a list of
-- events whose stamps go backwards). A read still to come passes only if it is
-- later ('checkRead').
--
-- Every cell a dropped side wrote is listed, also one whose latest record is
-- still the same, so a run can stop where either order would have answered
-- the same (assumed, not ruled).
registerChange :: Change -> Clock -> [(LedgerKey, Text)] -> (Rational -> Text) -> SiblingState -> Either Text SiblingState
registerChange why clock cells inst st
  | not (inCompound st) = Right st
  | otherwise = foldlM one st cells
  where
    one st1 (key, cell) = case missed of
      Just msg -> Left msg
      Nothing  -> Right st1 {ssCells = Map.insert (key, cell) cl {clChanges = theChange : cl.clChanges} st1.ssCells}
      where
        -- only the reads are resolved: a settle must not cost a pass over
        -- every write of the cell
        cl = Map.findWithDefault emptyLog (key, cell) st1.ssCells
        verb = case why of
          Settled  -> "ROR"
          Returned -> "RECALL"
        theChange = MkAccess (instantOf st1 clock) clock st1.ssPath Nothing verb (takenOn st1.ssPath st1) Nothing Nothing st1.ssHosts Nothing True True False
        madeBefore s r c = datedAfter c.acInstant r.acInstant
          || case (IntMap.lookup s r.acTaken, IntMap.lookup s c.acTaken) of
            (Just m, Just n) -> m < n && not (datedAfter r.acInstant c.acInstant)
            _                -> False
        datedAfter a b = fromMaybe False ((>) <$> a <*> b)
        missed = listToMaybe
          [ changeRefusal inst st1 key cell r c s
          | r0 <- reverse cl.clReads, r0.acVerb == "RECALL"
          , Just (s, r, c) <- [apart st1 (resolvedAccess st1 r0) theChange]
          , not (madeBefore s r c) ]

-- | The message for a plain read and a change of the cell's view that L4
-- cannot put in order: @r@ read, @c@ changed, @s@ is where their sides part.
changeRefusal :: (Rational -> Text) -> SiblingState -> LedgerKey -> Text -> Access -> Access -> Int -> Text
changeRefusal inst st key cell r c s = Text.unwords
  [ "The two sides of " <> opName <> " " <> siblingReadMarker <> ","
  , "so what the read saw may depend on which side L4 runs first,"
  , "and evaluation stops here."
  , sideName r <> " read " <> record <> at r <> site r <> ","
  , "and " <> sideName c <> ", on the other side of the " <> op <> ", " <> what <> "."
  , "L4 cannot tell which of the two came first."
  , "Read the cell at an earlier or a later time, or record it outside the ROR."
  , "(smucclaw/l4-ide#1069.)"
  ]
  where
    scope = IntMap.lookup s st.ssScopes
    op = maybe "RAND" (.scOp) scope
    opName = withArticle op
    what
      | c.acVerb == "ROR" = "settles an ROR" <> at c <> ", which can stop a RECALL seeing a record of that cell that a dropped side made"
      | otherwise = "uses a name" <> at c <> " that brings back a record of that cell that an ROR had dropped"
    sideName a = case (scope, lookup s a.acPath) of
      (Just sc, Just 0) -> sc.scLeft
      (Just sc, Just _) -> sc.scRight
      _                 -> "one side"
    record = keyName key <> " `" <> cell <> "`"
    at a = maybe "" (\ t -> " at " <> inst t) a.acInstant
    site a = maybe "" (\ rng -> " (" <> a.acVerb <> ", line " <> Text.pack (show (lineOf rng)) <> ")") a.acSite
    keyName = \ case
      OfficialKey -> "OFFICIAL's"
      OwnKey ""   -> "the anonymous ledger's"
      OwnKey p    -> p <> "'s"

-- | A @RECORD@, @COMMIT@, @ATTEST@ or @ADVISE@ of @cell@ into @key@'s ledger,
-- with @value@ ('acValue'), made now. Rules 2, 4 and 5; the write is logged
-- when nothing refuses.
--
-- 2. A record the read missed: a sibling read of the cell, already made, at an
--    instant at or after this write's, could not see it.
-- 4. Two values at one event (NORM-LOG-SPEC N19, ruled 2026-10-26): a sibling
--    already wrote the cell at this write's instant, while the two took the
--    same event (or with no event count to tell them apart), and the two
--    values are not known to be equal. "When two siblings write different
--    values to one cell at one event, the run stops with an error naming the
--    cell and both writers. Equal values are not an error." A value that is
--    not yet fully evaluated is not known to be equal (assumed, not ruled).
-- 5. A record out of time order: a sibling already wrote the cell at a later
--    instant. In step, every deadline is settled before an event is matched, in
--    the order of the instants (N20), so on a stream whose stamps never go
--    backwards the ledger is in time order. It is not where they do (the list
--    an @EVALTRACE@ is handed is taken as written), nor beside an @ROR@ that is
--    run one side after the other, and the last entry of the cell is then not
--    the latest. Nothing inside the compound need read the cell for that to
--    matter: what reads the ledger after it, @l4 run@'s listing and an
--    @l4 explore@ property, gets the wrong last entry. So it is refused. Equal
--    values are not refused: the last entry has the same value either way.
checkWrite :: LedgerKey -> Text -> Text -> Int -> Maybe Text -> Maybe SrcRange -> (Rational -> Text) -> SiblingState -> Either Text SiblingState
checkWrite key cell verb serial value site inst st
  | not (inCompound st) = Right st
  | otherwise =
      case missed <|> clash of
        Just msg -> Left msg
        Nothing  -> Right (traceHere st) {ssCells = Map.insert (key, cell) cl {clWrites = cl.clWrites |> theWrite} st.ssCells}
  where
    cl = resolved st (Map.findWithDefault emptyLog (key, cell) st.ssCells)
    theWrite = MkAccess (instantOf st st.ssClock) st.ssClock st.ssPath site verb (takenOn st.ssPath st) value (Just serial) st.ssHosts Nothing True True False
    missed = listToMaybe
      [ refusal inst st key cell PastMissed r w s
      | r0 <- reverse cl.clReads, Just (s, r, w) <- [apart st r0 theWrite]
      , not (earlier s r w) ]
    clash = listToMaybe
      [ writeRefusal inst st key cell (if simultaneous s p w then TwoValues else LateRecord) p w s
      | p0 <- toList cl.clWrites, Just (s, p, w) <- [apart st p0 theWrite]
      , not (knownEqual p w)
      , simultaneous s p w || not (earlier s p w) ]

-- ---------------------------------------------------------------------------
-- The norm log (NORM-LOG-SPEC N4b, N19, N20; legalese/l4-ide#893)

-- | The ledger key the norm log's accesses are filed under. A cell is an
-- action's name: a read matches a norm by it, and an entry carries it.
normLogKey :: LedgerKey
normLogKey = OwnKey "\NULnorm log"

-- | A read of the norm log, as at @d@, of the norms of the action @cell@, made
-- now inside an operand. It is the same check as for a @RECALL@, extended
-- (STATES, condition 5, 2026-12-26; assumed, not ruled where it goes past N19):
-- an entry a sibling wrote that the read could see (its instant at or before
-- @d@, or none) must have been written strictly earlier in the trace than the
-- read, by the compound's steps ('earlier'), which is what N20's order gives:
-- deadlines settle first, in the order of the instants, then the event. An
-- entry written at the same event, or one that is not in the read's past
-- when it is made but is by the instant it carries, is refused by name, and
-- not answered from: N19's snapshot, which would answer it, is not built.
-- The entries of the read's own chain are not a sibling's.
checkNormRead :: Text -> Text -> Rational -> Bool -> Bool -> Bool -> Maybe SrcRange -> (Rational -> Text) -> SiblingState -> Either Text SiblingState
checkNormRead pat cell d sensitive settles tie site inst st
  | not (inCompound st) = Right st
  | otherwise = case conflict of
      Just msg -> Left msg
      Nothing  -> Right (traceHere st) {ssCells = Map.insert (normLogKey, cell) cl {clReads = theRead : cl.clReads} st.ssCells}
  where
    cl = normCell st cell
    -- the writes that could decide the answer: those of this cell, and the
    -- outcomes of compounds, which are for no action ('joinCell')
    wild = normCell st joinCell
    theRead = MkAccess (instantOf st st.ssClock) st.ssClock st.ssPath site pat (takenOn st.ssPath st) Nothing Nothing st.ssHosts (Just d) sensitive settles tie
    conflict = listToMaybe
      [ normRefusal inst st cell s r w
      | w0 <- toList cl.clWrites <> toList wild.clWrites, Just (s, r, w) <- [apart st theRead w0]
      , inPast d w, not (precedes s w r), not (asksFirst st s theRead) ]

-- | The cell of a compound's outcome (an @AND@\/@OR@ reduced, an @EVERY@
-- barrier released or failed): an entry for no action, which any read of the
-- norms inside the compound can depend on, so it conflicts with a read of any
-- cell.
joinCell :: Text
joinCell = ""

normCell :: SiblingState -> Text -> CellLog
normCell st cell = resolved st (Map.findWithDefault emptyLog (normLogKey, cell) st.ssCells)

-- | An entry of the norm log, for the action @cell@ (or 'joinCell'), written
-- now inside an operand, from the instant @seen@ (or none). Refused when a
-- sibling read that should have seen it was made before it, and not strictly
-- earlier in the trace than it ('checkNormRead' is the other half).
--
-- An arming entry written late is not a write at this event. The writer
-- writes the entry that arms a norm when something first needs it, which can
-- be an event after the instant it holds from (a norm armed at 0 that nothing
-- looked at until event 2), and a read forces it before it answers
-- ('flushArmed'), so what a read sees does not depend on who writes it. It is
-- recorded at the instant it holds from, and what is checked is a write at
-- that instant (review of 2026-12-26, F2). The same holds at the event's own
-- instant for a norm that no other norm armed (@rootArming@): the contract's
-- start armed it, not this event, and the read that needs it forces it before it
-- answers, so on the first day of a contract two sides that each read a duty
-- were refused for an entry that neither wrote (found in use, 2026-12-27). A norm
-- that a @HENCE@ or @LEST@ armed at this event is a write of this event, and is
-- checked as before.
-- @breached@ says that the entry is the breach of a compound; @settleOr@, that it is the fulfilment of an
-- @ROR@ run in step, which settled a choice and dropped a side.
--
-- No test reaches the @settleOr@ check: with it forced off (and with the read's @settles@ flag in
-- 'L4.EvaluateLazy.Machine'), none of the norm-log examples and none of the core specs changes, and
-- no case was found that needs it (#1450). It is kept as a guard, because it can only add a refusal.
-- A case that makes it fire should become a fixture, and then this note goes.
checkNormWrite :: Bool -> Bool -> Bool -> Bool -> Text -> Maybe Rational -> Maybe Rational -> Maybe SrcRange -> (Rational -> Text) -> SiblingState -> Either Text SiblingState
checkNormWrite isArming rootArming breached settleOr cell seen effective site inst st
  | not (inCompound st) && cell /= joinCell = Right st
  | isArming, Just t <- seen, Just now <- instantOf st st.ssClock, t < now || (rootArming && t <= now) = Right st
  | otherwise = case conflict of
      Just msg -> Left msg
      Nothing  -> Right (traceHere st) {ssCells = Map.insert (normLogKey, cell) cl {clWrites = cl.clWrites |> theWrite} st.ssCells}
  where
    cl = normCell st cell
    theWrite = MkAccess (instantOf st st.ssClock) st.ssClock st.ssPath site (if cell == joinCell then "JOIN" else "FATE") (takenOn st.ssPath st) Nothing Nothing st.ssHosts seen True True False
    -- a compound's outcome can be what a read in the compound depends on, if the read is of a word
    -- that looks at whether a compound had decided ('acSensitive')
    readsToCheck
      | cell == joinCell = [ (c, r0) | ((k, c), cl') <- Map.toList st.ssCells, k == normLogKey, r0 <- reverse (resolved st cl').clReads, r0.acSensitive || (settleOr && r0.acSettles) ]
      | otherwise        = [ (cell, r0) | r0 <- reverse cl.clReads ]
    conflict = listToMaybe (siblingConflicts <> insideConflicts)
    siblingConflicts =
      [ normRefusal inst st c s r w
      | (c, r0) <- readsToCheck, Just (s, r, w) <- [apart st r0 theWrite]
      , Just d <- [r.acSeen], inPast d w, not (precedes s r w)
      -- what the part of an UNTIL does at an event comes after what its ending lines
      -- have asked there. An entry for an earlier instant would have been missed
      , not (asksFirst st s r0 && (maybe True (>= d) (effective <|> seen) || breachesPart s w)) ]
    -- a read made inside the compound whose outcome this is, before the outcome
    -- was written, as at an instant by which it had decided: the machine writes a
    -- compound's outcome at the end of a round of its operands, so the read could
    -- not see a decision that the specification counts from an earlier instant
    -- (found by a second program written from the specification on fresh seeds,
    -- 2026-12-27: a guard inside a RAND that a BREACH had decided at 0 answered
    -- "outstanding" for a norm of that RAND)
    insideConflicts
      | cell /= joinCell = []
      | otherwise =
          [ normRefusalInside inst c r theWrite
          | (c, r) <- readsToCheck, inside theWrite.acPath r.acPath
          , Just d <- [r.acSeen], Just t <- [seen], Just eff <- [effective], Just ri <- [r.acInstant]
          , t <= d, eff < ri || (eff == ri && r.acTie), not (breached && inEndingLine r) ]
    -- Only a decision that took effect at an earlier instant than the read's own event counts: it
    -- was made by a deadline that passed, which the event's settle step shows before any act is
    -- matched (N20), and a read sees what the settle step decided, so it is refused if that is not
    -- yet written; one that takes effect at the event itself is the consequence of the act the read
    -- is part of, or of a sibling's at the same event, and a read does not see those (N19). A
    -- fulfilled compound has no instant to compare.
    -- the path of the read passes through the compound whose outcome is written: the write's
    -- path, outside it, is the end of the read's (paths are innermost first)
    inside w r = length w < length r && drop (length r - length w) r == w
    -- the ending line of an UNTIL in the compound asks after the breach, and the machine writes
    -- that the UNTIL breached, and what is round it, only when all is done. The compound has
    -- breached whatever the line answers, as in 'breachesPart'
    inEndingLine r = or [ asksFirst st s r | (s, _) <- take (length r.acPath - length theWrite.acPath) r.acPath ]
    -- An RAND says that it breached once its other side is done, which can be after an
    -- ending line has asked. The answer does not matter then: a breach goes up through
    -- every compound but an ROR, so the part had breached, and that stands
    breachesPart s w = cell == joinCell && breached && not (any (isRor . fst) (takeWhile ((/= s) . fst) w.acPath))
    isRor i = maybe True ((== "ROR") . (.scOp)) (IntMap.lookup i st.ssScopes)

-- | Was this read made in an ending line of the @UNTIL@ with this scope? Those lines
-- look at an act before the part does, and after every deadline that the event shows
-- has passed, whichever way the contract is written (UNTIL-SPEC §2).
asksFirst :: SiblingState -> Int -> Access -> Bool
asksFirst st s r = maybe False ((== "UNTIL") . (.scOp)) (IntMap.lookup s st.ssScopes) && maybe False (> 0) (lookup s r.acPath)

-- | Whether the first access was made strictly before the second, where the
-- compound with scope @s@ parts them. An entry of the log is ordered by its
-- instant ('earlier'); a compound's outcome (@\"JOIN\"@) is written at the
-- end of a round of its operands and the clock it is written with is that of
-- the compound's start, not of the event, so it is ordered by the round alone
-- ('acTaken': how many events the compound's operands had taken). Review of
-- 2026-12-26, F3.
precedes :: Int -> Access -> Access -> Bool
precedes s a b
  | a.acVerb == "JOIN" || b.acVerb == "JOIN" = case (IntMap.lookup s a.acTaken, IntMap.lookup s b.acTaken) of
      (Just m, Just n) -> m < n
      _                -> False
  | otherwise = earlier s a b

-- | Is an entry that a write made in a read's past, a read as at @d@?
inPast :: Rational -> Access -> Bool
inPast d w = maybe True (<= d) w.acSeen

-- | The message of a read of the norm log made inside a compound whose own outcome,
-- written after the read, could decide it.
normRefusalInside :: (Rational -> Text) -> Text -> Access -> Access -> Text
normRefusalInside inst cell r w = Text.unwords
  [ "A read of the norm log was made inside a compound (an AND, an OR or an EVERY barrier) that had decided by the instant it asks about,"
  , "but the machine writes a compound's outcome after its operands have run their event, so what the read saw depends on that order,"
  , "and evaluation stops here."
  , "The read of the norms of `" <> r.acVerb <> "`" <> (if cell /= r.acVerb && cell /= joinCell then " (and what a failure of it armed, `" <> cell <> "`)" else "")
      <> maybe "" (\ d -> " as at " <> inst d) r.acSeen <> siteOf r.acSite <> ","
  , "was made before the compound's outcome" <> maybe "" (\ t -> ", which holds from " <> inst t <> ",") w.acSeen <> " was written."
  , "L4 does not answer a read from an outcome of its own compound written after it (NORM-LOG-SPEC N19: the snapshot that would is not built)."
  , "Ask as at an instant before the compound decided, or move the read outside it."
  ]
  where
    siteOf = maybe "" (\ rg -> " (line " <> Text.pack (show rg.start.line) <> ")")

-- | The message of a read of the norm log that a sibling's entry could decide.
-- The read's 'acVerb' is the action it names, and @cell@ is the one its answer
-- depends on (the same, or an action that a failure of it armed).
normRefusal :: (Rational -> Text) -> SiblingState -> Text -> Int -> Access -> Access -> Text
normRefusal inst st cell s r w = Text.unwords
  [ "The sides of " <> opName <> " " <> siblingReadMarker <> ", here the norm log,"
  , "so what the read saw depends on which side L4 runs first, not on when the norm was decided,"
  , "and evaluation stops here."
  , readerName <> " read the norms of `" <> pat <> "`" <> viaText <> maybe "" (\ d -> " as at " <> inst d) r.acSeen <> siteOf r.acSite <> ","
  , "but " <> writerName <> ", on the other side, " <> writes <> siteOf w.acSite
  , "at the same event, or after the read, so that the read could have seen it or not."
  , "L4 does not answer a read from a sibling's entry made at the same event (NORM-LOG-SPEC N19: the snapshot that would is not built)."
  , "Ask as at an earlier instant, read it after the event, or move the read to the side that writes the norm."
  ]
  where
    pat = r.acVerb
    viaText
      | cell /= pat && cell /= joinCell = " (and what a failure of it armed, `" <> cell <> "`)"
      | otherwise = ""
    writes
      | w.acVerb == "JOIN" = "decides a compound that the norms sit in (an AND, an OR or an EVERY barrier)"
      | otherwise = "writes an entry for them" <> maybe "" (\ t -> " that holds from " <> inst t) w.acSeen
    sc = IntMap.lookup s st.ssScopes
    op = maybe "RAND" (.scOp) sc
    opName = withArticle op
    sideName a = case a.acPath of
      (s', side) : _ | Just sc' <- IntMap.lookup s' st.ssScopes -> if side == 0 then sc'.scLeft else sc'.scRight
      _ -> "A side"
    readerName = sideName r
    writerName = sideName w
    siteOf = \ case
      Just rng -> " (line " <> Text.pack (show (lineOf rng)) <> ")"
      Nothing  -> ""

-- | Whether two writes are known to have written the same value: both were
-- printed in full when they were made ('acValue'), and the prints are alike.
-- A value that was not fully evaluated then is not known to be equal to any
-- (rule 4 of 'checkWrite' assumes the same).
-- Equal here is equal as printed, which is how 'checkWrite' has always
-- compared: a number that is not whole prints through 'Double', so two
-- different such numbers that differ past its precision print alike, and two
-- different functions both print as @<function>@.
knownEqual :: Access -> Access -> Bool
knownEqual a b = isJust a.acValue && a.acValue == b.acValue

-- | Whether two accesses on two sides of the compound with scope @s@ were made
-- at one instant while its operands took one event: both instants known and
-- equal, and the compound's event counts equal, or unknown for either (inside
-- an @ROR@ or a barrier, where nothing tells two events at one instant apart).
simultaneous :: Int -> Access -> Access -> Bool
simultaneous s a b = case (a.acInstant, b.acInstant) of
  (Just x, Just y) | x == y -> case (IntMap.lookup s a.acTaken, IntMap.lookup s b.acTaken) of
    (Just m, Just n) -> m == n
    _                -> True
  _ -> False

data Rule = FutureSeen Access | PastMissed | OutOfOrder Access

-- | What rule 4 or rule 5 of 'checkWrite' found.
data WriteRule = TwoValues | LateRecord

-- | The words every write refusal contains ('isSiblingReadRefusal').
siblingWriteMarker :: Text
siblingWriteMarker = "record one cell"

-- | The message for two sides' records of one cell ('checkWrite', rules 4
-- and 5): @p@ was made first, @w@ now; @s@ is where their operands part.
writeRefusal :: (Rational -> Text) -> SiblingState -> LedgerKey -> Text -> WriteRule -> Access -> Access -> Int -> Text
writeRefusal inst st key cell rule p w s = Text.unwords $ case rule of
  TwoValues ->
    [ "The two sides of " <> opName <> " " <> siblingWriteMarker <> " with different values at one event, and evaluation stops here."
    , who p <> " records " <> record <> valueOf p <> at p <> site p <> ","
    , "and " <> who w <> ", on the other side of the " <> op <> ", records it" <> valueOf w <> at w <> site w <> ","
    , "while the two sides take the same event."
    , "Nothing in the trace orders the two records, so the cell would hold whichever L4 happened to write last."
    ]
    <> [ "One value is not fully worked out yet, so L4 cannot tell whether the two are the same." | isNothing p.acValue || isNothing w.acValue ]
    <>
    [ "Record the cell on one side only, or record the same value on both."
    , "(smucclaw/l4-ide#1069.)"
    ]
  LateRecord ->
    [ "The two sides of " <> opName <> " " <> siblingWriteMarker <> " out of time order, and evaluation stops here."
    , who w <> " records " <> record <> valueOf w <> at w <> site w <> ","
    , "after " <> who p <> ", on the other side of the " <> op <> ", recorded it" <> valueOf p <> at p <> site p <> "."
    , "Here L4 did not make the two records in the order of their instants."
    , "The last entry of the cell would then be the older one, and whatever reads the cell after the " <> op <> " would read it."
    , "Record the cell on one side only, or before the " <> op <> " starts."
    , "(smucclaw/l4-ide#1069.)"
    ]
  where
    scope = IntMap.lookup s st.ssScopes
    op = maybe "RAND" (.scOp) scope
    opName = withArticle op
    record = keyName key <> " `" <> cell <> "`"
    who a = case a.acPath of
      (s', side) : _ | Just sc <- IntMap.lookup s' st.ssScopes -> if side == 0 then sc.scLeft else sc.scRight
      _ -> "One side"
    valueOf a = maybe "" (" as " <>) a.acValue
    at a = maybe "" (\ t -> " at " <> inst t) a.acInstant
    site a = case a.acSite of
      Just rng -> " (" <> a.acVerb <> ", line " <> Text.pack (show (lineOf rng)) <> ")"
      Nothing  -> " (" <> a.acVerb <> ")"
    keyName = \ case
      OfficialKey -> "OFFICIAL's"
      OwnKey ""   -> "the anonymous ledger's"
      OwnKey p'   -> p' <> "'s"

-- | The message: what stopped, the two places, the
-- instants, why it matters, and what to do.
refusal :: (Rational -> Text) -> SiblingState -> LedgerKey -> Text -> Rule -> Access -> Access -> Int -> Text
refusal inst st key cell rule r w s = Text.unwords $
  [ "The two sides of " <> opName <> " " <> siblingReadMarker <> ","
  , "so what the read saw depends on which side L4 runs first, not on when the record was made,"
  , "and evaluation stops here."
  ]
  <> capitalised middle
  <>
  ( if lockstep
      then
        [ "L4 runs the sides of " <> opName <> " in step, one event of the trace at a time:"
        , "first the deadlines that the event shows have passed, in the order they passed, and then the event itself, each first on the left side and then on the right" <> (if op == "UNTIL" then " (an act is looked at by the lines that end the part, and then by the part)" else "") <> ","
        , "so a read and a record made at one instant while the sides take the same event,"
        , "or inside an EVERY … ONCE ALL HAVE, or an ROR run one side after the other, on one side, which go over events already taken,"
        , "come in an order that need not be the order of their instants; at one instant the trace gives them no order at all."
        ]
      else
        [ "L4 runs one side of " <> opName <> " over the whole trace before it starts the other,"
        , "so a record made on one side is not in step with a read on the other."
        ]
        <> [ "To know whether this changes the ROR's answer, L4 would have to keep running the other alternative too, which it does not do yet, so it refuses the read rather than answer from it."
           | op == "ROR" ] )
  <> [ "An EVERY runs its members as the sides of a RAND, so this holds between its members too." | fork ]
  <> equalRecordsHint
  <>
  [ "Rewrite the rule so that the side that reads the record also makes it,"
  , "or make the record before the " <> op <> " starts."
  , "(smucclaw/l4-ide#1069.)"
  ]
  where
    scope = IntMap.lookup s st.ssScopes
    op = maybe "RAND" (.scOp) scope
    fork = maybe False (.scFork) scope
    lockstep = maybe False (.scLockstep) scope
    -- only our own words are capitalised: a rule's name is always quoted, and
    -- a party's name is printed as it was declared
    capitalised = \ case
      t : ts | "the " `Text.isPrefixOf` t, Just (c, rest) <- Text.uncons t -> Text.cons (toUpper c) rest : ts
      ts -> ts
    opName = withArticle op
    record = ledgerName key <> " `" <> cell <> "`"
    sideOf a = case (scope, lookup s a.acPath) of
      (Just sc, Just 0) -> sc.scLeft
      (Just sc, Just _) -> sc.scRight
      _                 -> "one side"
    whoAt a = innermost a <> describeSide a
    -- the operand closest to the access, then (when that is not the side of
    -- the diverging compound itself) which side of it the access is on
    innermost a = case a.acPath of
      (s', side) : _ | s' /= s, Just sc <- IntMap.lookup s' st.ssScopes ->
        if side == 0 then sc.scLeft else sc.scRight
      _ -> sideOf a
    -- between the members of one fold the member's own name is enough
    describeSide a = case a.acPath of
      (s', _) : _ | s' /= s, not (fork && maybe False (.scFork) (IntMap.lookup s' st.ssScopes)) -> ", inside " <> sideOf a <> ","
      _ -> ""
    -- The two records of a RECALL ALL read out of order carry one value
    -- (checkWrite stops every other pair when the second is made). At a RAND
    -- the read passes (ruled 2026-12-24), so what reaches here is an ROR, where
    -- it is still refused, assumed and not ruled: a plain RECALL, which gives
    -- the last one, would answer, and numbering copies of one rule that take
    -- one event gives each its own (legalese/l4-ide#1252).
    equalRecordsHint = case rule of
      OutOfOrder a | knownEqual a w ->
        [ "The two records carry the same value, so a plain RECALL, which gives the last record, would answer either way."
        , "A RECALL ALL lists both records of the two sides of a RAND, but it is still refused over the two alternatives of an ROR (assumed, not ruled)."
        , "If both come from two copies of one rule that take the same event, number the copies (a charge number in the act) so that each takes only its own."
        ]
      _ -> []
    middle = case rule of
      FutureSeen _ ->
        [ whoAt r <> " read " <> record <> at r <> site r <> ","
        , "and saw a record that " <> whoAt w <> ", on the other side of the " <> op <> ","
        , "made" <> at w <> site w <> ":"
        , "a record from the read's " <> (if w.acInstant == r.acInstant then "own instant, whose order with the read is unknown." else "future.")
        ]
      PastMissed ->
        [ whoAt r <> " read " <> record <> at r <> site r <> ","
        , "but " <> whoAt w <> ", on the other side of the " <> op <> ","
        , "makes that record" <> at w <> site w <> ","
        , "which the read " <> (if w.acInstant == r.acInstant then "may or may not have been meant to see, at the same instant." else if op == "ROR" then "did not see, although it is from the read's past." else "should have seen and did not.")
        ]
      OutOfOrder a ->
        [ whoAt r <> " read " <> record <> at r <> site r <> ","
        , "and saw two records in an order that is not the order they were made in:"
        , "one by " <> whoAt a <> at a <> site a <> ","
        , "then one by " <> whoAt w <> at w <> site w <> ","
        , "on the other side of the " <> op <> "."
        ]
    at a = maybe "" (\ t -> " at " <> inst t) a.acInstant
    site a = case a.acSite of
      Just rng -> " (" <> a.acVerb <> ", line " <> Text.pack (show (lineOf rng)) <> ")"
      Nothing  -> " (" <> a.acVerb <> ")"
    ledgerName = \ case
      OfficialKey -> "OFFICIAL's"
      OwnKey ""   -> "the anonymous ledger's"
      OwnKey p    -> p <> "'s"

-- | The message for a read that an unrun @ROR@ alternative could have
-- answered differently ('unrunMissed'). @s@ is the compound where the read
-- and the alternative part.
unrunRefusal :: (Rational -> Text) -> SiblingState -> LedgerKey -> Text -> Access -> Unrun -> PossibleWrite -> Int -> Text
unrunRefusal inst st key cell r un pw s = Text.unwords
  [ "The sides of " <> opName <> " " <> siblingReadMarker <> ","
  , "so what the read saw depends on how the alternatives of an ROR are written, not on when records are made,"
  , "and evaluation stops here."
  , readerName <> " read " <> record <> maybe "" (\ t -> " at " <> inst t) r.acInstant <> siteOf r.acVerb r.acSite <> ","
  , "but " <> unrunName <> ", an alternative of an ROR, can make that record" <> siteOf pw.pwVerb pw.pwSite <> ","
  , if un.unRefused
      then "and it refused, so L4 cannot tell what it would have recorded after that: an alternative that refuses is held, and does no more once another, " <> winnerName <> ", is fulfilled."
      else "and L4 never ran it: it runs no more of an ROR once an earlier alternative, " <> winnerName <> ", is fulfilled."
  , if un.unRefused
      then "Had it not refused, it could have made the record" <> start <> "."
      else "Written the other way round, " <> unrunName <> " would have run first and could have made the record" <> start <> "."
  , "Rewrite the rule so that the side that reads the record also makes it, or make the record before the ROR starts."
  , "(smucclaw/l4-ide#1069.)"
  ]
  where
    sc = IntMap.lookup s st.ssScopes
    op = maybe "RAND" (.scOp) sc
    opName = withArticle op
    ror = IntMap.lookup un.unScope st.ssScopes
    unrunName
      | un.unSide == 0 = maybe "the first alternative" (.scLeft) ror
      | otherwise      = maybe "the second alternative" (.scRight) ror
    winnerName
      | un.unSide == 0 = maybe "the second" (.scRight) ror
      | otherwise      = maybe "the first" (.scLeft) ror
    -- the reader: the operand closest to the read
    readerName = case r.acPath of
      (s', side) : _ | Just sc' <- IntMap.lookup s' st.ssScopes -> if side == 0 then sc'.scLeft else sc'.scRight
      _ -> "A read"
    start = case instantOf st un.unClock of
      Just t | Just x <- r.acInstant, x == t -> " at " <> inst t <> ", the instant of the read"
      Just t  -> " at any instant from " <> inst t <> ", when the ROR started"
      Nothing -> ""
    record = keyName key <> " `" <> cell <> "`"
    siteOf verb = \ case
      Just rng -> " (" <> verb <> ", line " <> Text.pack (show (lineOf rng)) <> ")"
      Nothing  -> " (" <> verb <> ")"
    keyName = \ case
      OfficialKey -> "OFFICIAL's"
      OwnKey ""   -> "the anonymous ledger's"
      OwnKey p    -> p <> "'s"

-- | The line a range starts on, as a message names it.
lineOf :: SrcRange -> Int
lineOf MkSrcRange {start = MkSrcPos {line = n}} = n
