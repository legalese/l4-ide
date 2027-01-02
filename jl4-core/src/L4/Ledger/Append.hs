-- | The instance ledger's operations (OPERATIONAL-LOWERING-SPEC §3.2-§3.4):
-- create an instance, propose an act to it ('appendIf'), write down the
-- deadlines the clock has passed ('appendDueTicks'), and ask what may be done now
-- ('positionOf').
--
-- An instance's step is a compare-and-append loop, not a held lock: read
-- the rows, evaluate with nothing locked, append at head plus one, and on a
-- lost race re-run from the read. Every act and every tick goes through it,
-- so the step recording Bob's purchase and the step accepting Alice's buy
-- share one serialization point, which is design D3 by construction.
--
-- What each 'Result' means, sorted as a caller meets them:
--
-- * __Loud__: 'Refused' (the proposal cannot be an event of this contract:
--   not of its action type, a party it does not know, a text that cannot
--   stand in a @#TRACE@ line, no idempotency key) and 'Conflict' (a strict
--   proposal whose versioned cell moved since the head it decided against).
--   The act is not appended, and the caller is told.
-- * __Silent, if ignored__: 'Unknown' (the evaluator could not decide, or
--   the time bound passed). The act is not appended either, but a proposer
--   that reads it as permission and acts anyway is design D1, unguarded.
-- * __Written with the act, and listed__: the due ticks, the deadlines that
--   were missed before the time the act counts at. They are worked out in
--   hand and written just before the act's own row, so an act that is
--   refused, conflicts or cannot be decided leaves the store as it was. A
--   tick that is written is a row and stays one, and there are three ways in
--   which its act may not follow: another appender wins the race; the store
--   fails, or the process ends, between the two; or the caller's limit stops
--   the call, and the caller writes the ticks that were in hand
--   ('writeInHand'). Every 'Result'
--   but 'NotFound' lists the ticks this call wrote under @ticks@
--   ('resultTicks'); where the call ends in an exception there is no
--   'Result', and a caller that wants them has to watch the store.
-- * __Silent, if nobody asks__: a report that arrives when a later row is
--   already there counts from that row's time and not from its own, and is
--   'Appended' like any other. 'L4.Ledger.Late.lateRows' of the rows in
--   @upTo@ says so.
-- * 'Appended' covers every act that evaluates, breaching and passed-over
--   ones included (R-O2): the verdict is on the row, and an act the rule
--   blocked is auditable because it is there.
module L4.Ledger.Append
  ( Ledger (..)
  , InHand (..)
  , writeInHand
  , Instance (..)
  , instanceKey
  , Proposed (..)
  , Result (..)
  , resultTicks
  , createInstance
  , appendIf
  , appendDueTicks
  , LedgerPosition (..)
  , positionOf
  ) where

import Base
import qualified Base.Text as Text
import Data.Functor ((<&>))

import L4.EvaluateLazy (EvalConfig)
import L4.EvaluateLazy.DeonticStep (DeonticStep (..), StepOutcome (..))
import L4.Ledger.Replay
import L4.Ledger.Row
import L4.Ledger.Store
import L4.Lts.List (TraceReport)
import L4.Lts.WhatIf (EnabledSet)

-- | The ledger: a store, the clock it stamps rows by, and the evaluator's
-- configuration and bounds.
data Ledger = MkLedger
  { store      :: !LedgerStore
  , clock      :: !(IO Rational)
    -- ^ the ledger clock, on the contract's time axis (§3.4); what one unit
    -- of it is, and where an instance's start sits against wall time, is
    -- D-O8 and not decided here
  , evalConfig :: !EvalConfig
  , timeBound  :: !Int
    -- ^ microseconds one evaluation may take before its answer is 'Unknown'
  , retryCap   :: !Int
    -- ^ how many lost compare-and-append races before 'Unknown'
  , inHand     :: !(Maybe InHand -> IO ())
    -- ^ told what 'appendIf' has worked out and not written, each time that
    -- changes; 'Nothing' once it has found no missed deadline before the act,
    -- when the act is a row already, and when it begins again after a lost race.
    -- A caller that can stop the call from outside, by a limit, listens, and
    -- calls 'writeInHand' when it has; any other passes one that does nothing
  }

-- | The ticks that a call has worked out and not written.
data InHand = MkInHand
  { instanceOf :: !InstanceKey
  , ticksDue   :: ![Row]
    -- ^ oldest first. Empty while the rows are read and the first of them is
    -- being worked out, or it is not known yet whether there is one: a call stopped there has come
    -- no further than the one before it
  }
  deriving stock (Eq, Show)

-- | Write what a stopped call had in hand, and give the rows that went in.
--
-- They were due whatever becomes of the act, and the next call for it goes on
-- from them. Without this a contract that had missed enough deadlines, or
-- whose file or history is long enough, would be stopped at the same place at
-- every try, and never take an event again. So each call that a limit stops
-- leaves a row more than there was, or had nothing in hand, and then one tick
-- alone does not fit in the limit and another try gets no further.
writeInHand :: LedgerStore -> InHand -> IO [Row]
writeInHand st h = go h.ticksDue
  where
    go [] = pure []
    go (r : rest) = st.appendRow h.instanceOf r.seqNo r >>= \ case
      Left _ -> pure []
      Right () -> (r :) <$> go rest

-- | One instance of a deployment.
data Instance = MkInstance
  { deploymentOf :: !Deployment
  , instanceId   :: !Text
  }

instanceKey :: Instance -> InstanceKey
instanceKey i = MkInstanceKey {deployment = i.deploymentOf.deploymentId, instanceName = i.instanceId}

-- | An act, proposed (§3.2).
data Proposed = MkProposed
  { party          :: !Text
  , action         :: !Text
    -- ^ L4 source of a value of the contract's action type
  , claimedAt      :: !(Maybe Rational)
    -- ^ when the party says the act happened in the world. Kept on the row,
    -- and followed only for an act whose step does not @COMMIT@ to the
    -- official record, clamped to @[previous row's at, txTime]@; an act that
    -- does @COMMIT@, at that time or at @txTime@, is stamped @txTime@
    -- whatever is claimed (R-O1)
  , decidedAgainst :: !(Maybe SeqNo)
    -- ^ the head the proposer decided against: provenance, and what a
    -- strict proposal is checked against
  , idempotencyKey :: !Text
  , strict         :: !Bool
  }
  deriving stock (Eq, Show)

data Result
  = Appended
      { row      :: !Row
      , steps    :: ![DeonticStep]
        -- ^ what the act caused, past the head; empty for a retry
      , wrote    :: ![Text]
        -- ^ the ledger entries the act's step appended, as @l4 run@ words
        -- them less the provenance stamp; empty for a retry
      , commits  :: !(Maybe [Commit])
        -- ^ the entries of 'wrote' that went to the official record, as
        -- cells and values; empty when the step committed nothing, which
        -- is a recorded attempt and not a completed one. 'Nothing' for a
        -- retry, whose step is not replayed: an empty list there would say
        -- that nothing was committed of an act that may have committed
        -- something, so the reply leaves the field out
      , replayed :: !Bool
        -- ^ 'False' when the idempotency key was found: the row is the
        -- original, and nothing was replayed
      , ticks    :: ![Row]
        -- ^ ticks that were due and were appended first
      , upTo     :: ![Row]
        -- ^ the instance's rows up to this one, with it; empty for a retry,
        -- whose row may have others after it
      }
  | Refused  { because :: !Text, headSeq :: !SeqNo, ticks :: ![Row] }
    -- ^ every constructor but 'NotFound' carries @ticks@: the ticks that
    -- this call appended, oldest first, whether or not the act followed
  | Conflict { because :: !Text, headSeq :: !SeqNo, ticks :: ![Row] }
  | Unknown  { because :: !Text, ticks :: ![Row] }
  | NotFound
    -- ^ the store does not hold the instance; never a fresh one (§3.2)
  deriving stock (Show)

-- | The ticks a call appended, whatever it answered: total, where the
-- field @ticks@ is not ('NotFound' wrote nothing).
resultTicks :: Result -> [Row]
resultTicks = \ case
  Appended {ticks} -> ticks
  Refused {ticks} -> ticks
  Conflict {ticks} -> ticks
  Unknown {ticks} -> ticks
  NotFound -> []

-- | Create an instance: its opening, row 1, is the @#TRACE@ header naming
-- the contract expression, stamped with the ledger's clock. Refused if the
-- store already holds the instance, or if the contract expression is not
-- one the deployment can run, or if a part of it counts by the calendar, which
-- the ledger's clock cannot run ("L4.Ledger.Calendar").
createInstance :: Ledger -> Instance -> Text -> IO Result
createInstance l inst contract = do
  existing <- l.store.readRows key
  if not (null existing)
    then pure (Refused "the instance already exists" (length existing) [])
    else case canonicalExpr contract of
      Left why -> pure (Refused why 0 [])
      Right c -> do
        now <- l.clock
        let tx = nextTxTime Nothing now
            provisional = MkRow
              { seqNo = 1
              , event = OpeningEvent c
              , at = tx
              , txTime = tx
              , verdict = VAdvancing
              , decidedAgainst = Nothing
              , idempotencyKey = Nothing
              , ruleVersion = inst.deploymentOf.deploymentVersion
              , claimedAt = Nothing
              }
        r <- replayOpening l.evalConfig l.timeBound inst.deploymentOf provisional
        case r of
          Left (Malformed why) -> pure (Refused why 0 [])
          Left (Undecided why) -> pure (Unknown why [])
          Right rep -> do
            let opening = withVerdict rep.headVerdict provisional
            appended <- l.store.appendRow key 1 opening
            pure case appended of
              Left current -> Refused "the instance already exists" current []
              Right () -> Appended {row = opening, steps = rep.headSteps, wrote = rep.headLedger, commits = Just rep.headCommits, replayed = True, ticks = [], upTo = [opening]}
  where
    key = instanceKey inst

-- | Propose an act (§3.2). In order: the idempotency key is looked up, and
-- a hit returns the original row without replaying anything; the rows are
-- read, and the clock; the act is given its time (§3.4), the one claimed for
-- it unless it writes to the official record, and is replayed as sent on the
-- rows, after the ticks of the deadlines missed before that time; a strict
-- proposal is held to its versioned cells; and the ticks and then the act
-- are appended at head plus one, the whole step re-run from the read if
-- another appender won.
--
-- A deadline between the act's time and the clock is not written here: an
-- act reported later may yet have met it (legalese/l4-ide#1631).
--
-- All the ticks are worked out, and then the act after them, before any is
-- written, so an act that is refused, conflicts or cannot be decided has
-- written nothing. A caller's limit may stop that half-way; 'inHand' says what
-- the caller then writes.
appendIf :: Ledger -> Instance -> Proposed -> IO Result
appendIf l inst p = do
  l.inHand (Just MkInHand {instanceOf = key, ticksDue = []})
  attempt MkBegun {races = 0, written = [], atClock = False}
  where
    dep = inst.deploymentOf
    key = instanceKey inst

    attempt :: Begun -> IO Result
    attempt b
      | b.races > l.retryCap = pure (Unknown ("lost the race to append " <> Text.pack (show b.races) <> " times; the act was not appended") b.written)
      | otherwise = l.store.readRows key >>= \ case
          [] -> pure NotFound
          rows -> case find (\ r -> r.idempotencyKey == Just p.idempotencyKey) rows of
            Just original -> l.inHand Nothing *> pure Appended {row = original, steps = [], wrote = [], commits = Nothing, replayed = False, ticks = b.written, upTo = []}
            Nothing -> fresh b rows

    fresh b rows
      | Text.null (Text.strip p.idempotencyKey) = pure (Refused "a proposal carries an idempotency key" (length rows) b.written)
      | otherwise = case (,) <$> canonicalExpr p.party <*> canonicalExpr p.action of
          Left why -> pure (Refused why (length rows) b.written)
          Right (party', action') -> do
            now <- l.clock
            propose b rows now (ActEvent party' action')

    propose b rows now ev = do
      let headNo = length rows
          tx = nextTxTime (Just (lastRow rows).txTime) now
          failed = \ case
            Malformed why -> Refused why headNo b.written
            Undecided why -> Unknown why b.written
      case spelled ev tx of
        Just why -> pure (Refused why headNo b.written)
        Nothing -> do
          placed b rows tx ev >>= \ case
            Left f -> pure (failed f)
            Right t -> strictCheck b.written rows t.before >>= \ case
              Just stop -> pure stop
              Nothing -> do
                let due = map (.tick) t.due
                (new, allIn) <- appendRows l inst due
                let written = b.written <> new
                    -- a limit that falls after this has paid for the replays so
                    -- far too, and another call may well have room
                    lostRace = do
                      l.inHand Nothing
                      attempt MkBegun {races = b.races + 1, written, atClock = t.forWriting && not (null written)}
                    newRow = MkRow
                      { seqNo = headNo + length due + 1
                      , event = ev
                      , at = t.time
                      , txTime = tx
                      , verdict = t.outcome.verdict
                      , decidedAgainst = p.decidedAgainst
                      , idempotencyKey = Just p.idempotencyKey
                      , ruleVersion = dep.deploymentVersion
                      , claimedAt = p.claimedAt
                      }
                if not allIn
                  then lostRace
                  else l.store.appendRow key newRow.seqNo newRow >>= \ case
                    Left _ -> lostRace
                    Right () -> pure Appended
                      { row = newRow
                      , steps = t.outcome.steps
                      , wrote = t.outcome.wrote
                      , commits = Just t.outcome.commits
                      , replayed = True
                      , ticks = written
                      , upTo = rows <> due <> [newRow]
                      }

    -- The act where it counts (R-O1): at the time claimed for it, held to the
    -- last row's and the clock's, unless its step writes to the official
    -- record there, and then at the clock. What it would do at the clock does
    -- not matter otherwise: a purchase made in time writes nothing, though
    -- one made after the deadline would be recorded as late, and it is the
    -- purchase in time that is reported.
    --
    -- The deadlines missed before the time claimed are the first of those
    -- missed before the clock, so their ticks are carried over from the one
    -- question to the other.
    --
    -- Once ticks past the time claimed are written for an act that counts at
    -- the clock, that time can no longer be asked about, and the answer
    -- stands, for as long as this call runs. Another call does not know of
    -- it: an act that a limit stopped there, sent again, is asked about at
    -- the last tick that was written. So a call that is stopped there leaves
    -- the ticks before the time claimed, where there are some, and no others.
    placed :: Begun -> [Row] -> Rational -> RowEvent -> IO (Either Failure Tried)
    placed b rows tx ev
      | b.atClock, any (< lastAt) p.claimedAt = forIts <$> tried Nothing rows tx ev tx
      | otherwise = tried Nothing rows tx ev reported >>= \ case
          Right t | t.writes, reported /= tx -> forIts <$> tried (Just t) rows tx ev tx
          atClaim -> pure atClaim
      where
        lastAt = (lastRow rows).at
        reported = maybe tx (clampReported lastAt tx) p.claimedAt
        forIts = fmap \ t -> MkTried {before = t.before, due = t.due, time = t.time, outcome = t.outcome, writes = t.writes, forWriting = True}

    tried :: Maybe Tried -> [Row] -> Rational -> RowEvent -> Rational -> IO (Either Failure Tried)
    tried earlier rows tx ev time = case earlier of
      Just t -> afterTicks t.before (takeWhile (.sameAtClock) t.due) (map (.tick) t.due)
      -- one replay finds the deadlines that are missed, and is the act's own
      -- where there are none
      Nothing -> replayUnlessDue l.evalConfig l.timeBound dep rows (ev, time) >>= \ case
        Left f -> pure (Left f)
        Right rep -> case rep.outcome of
          Just outcome -> l.inHand Nothing *> judged rep [] outcome
          Nothing -> afterTicks rep [] []
      where
        afterTicks rep0 carried spare = missedBefore l inst carried spare rows rep0 tx time >>= \ case
          Left f -> pure (Left f)
          Right due -> replay l.evalConfig l.timeBound dep (rows <> map (.tick) due) (Just (ev, time)) >>= \ case
            Left f -> pure (Left f)
            Right rep -> case rep.outcome of
              Nothing -> pure (Left (Undecided "the replay returned no outcome for the act"))
              Just outcome -> judged rep0 due outcome
        judged rep0 due outcome
          | time == tx || null outcome.commits = pure (Right (given False))
          | all ofTheAct outcome.steps = pure (Right (given True))
          -- asked of the act's own step, and not of a missed deadline that the
          -- act is the first to show
          | otherwise = fmap given <$> writesOfItself l.evalConfig l.timeBound dep rows (ev, time)
          where given writes = MkTried {before = rep0, due, time, outcome, writes, forWriting = False}
        -- steps that no deadline takes, so that what they wrote is the act's
        ofTheAct step = case step.dsOutcome of
          Waiting -> True
          PartyMismatch -> True
          ActionMismatch -> True
          GuardFailed -> True
          EarlyAct _ -> True
          Matched _ -> True
          Joined _ _ -> True
          _ -> False

    -- The act must read back from its own line as itself, or the line
    -- says something the proposal did not.
    spelled ev tx = case eventLine ev tx >>= parseEventLine of
      Right back | back == (ev, tx) -> Nothing
                 | otherwise -> Just "the act does not read back from its #TRACE line as itself"
      Left why -> Just why

    -- R-O4's opt-in (b): the per-cell version, the count of recorded
    -- entries of each versioned cell, must not have moved since the head
    -- the proposer decided against. It is held to the rows that were there:
    -- the ticks that go in with the act moved nothing the proposer could
    -- have read. That holds for ticks that this call wrote before it lost a
    -- race too: nothing is written before this check has passed, so where
    -- every row since is this call's own, it has.
    strictCheck written rows rep0
      | not p.strict = pure Nothing
      | (firstOwn : _) <- own, all (`elem` own) [firstOwn .. headNo] = pure Nothing
      | otherwise = case p.decidedAgainst of
          Nothing -> pure (Just (Refused "a strict proposal names the head it decided against" headNo written))
          Just seen
            | seen < 1 || seen > headNo -> pure (Just (Refused ("the head decided against, " <> showT seen <> ", is not one this instance has had") headNo written))
            | seen == headNo -> pure Nothing
            | null dep.versionedCells -> pure (Just (Conflict ("the head moved from " <> showT seen <> " to " <> showT headNo) headNo written))
            | otherwise -> replay l.evalConfig l.timeBound dep (take seen rows) Nothing <&> \ case
                Left f -> Just (Unknown ("the version at the head decided against could not be read: " <> failureText f) written)
                Right then' ->
                  let moved = [ (c, before, now')
                              | c <- dep.versionedCells
                              , let before = officialCount c then'.headOfficial
                                    now' = officialCount c rep0.headOfficial
                              , before /= now' ]
                  in case moved of
                    [] -> Nothing
                    _ -> Just (Conflict (Text.intercalate "; "
                           [ "the version of `" <> c <> "` moved from " <> showT b <> " to " <> showT a
                           | (c, b, a) <- moved ]) headNo written)
      where
        headNo = length rows
        own = map (.seqNo) written

-- | How far a call to 'appendIf' has come.
data Begun = MkBegun
  { races   :: !Int
    -- ^ the races lost
  , written :: ![Row]
    -- ^ every tick this call has appended so far. They are rows by the next
    -- read, no longer due, so only this list remembers them
  , atClock :: !Bool
    -- ^ ticks were written for an act that counts at the clock because it
    -- writes to the official record
  }

-- | An act replayed at one time: the ticks that go in before it, and what it
-- did.
data Tried = MkTried
  { before     :: !Replayed
    -- ^ the rows there were, replayed
  , due        :: ![MissedDeadline]
  , time       :: !Rational
  , outcome    :: !EventOutcome
  , writes     :: !Bool
    -- ^ its own step writes to the official record there; not asked at the
    -- clock, where it makes no difference
  , forWriting :: !Bool
    -- ^ it is at the clock because of what it writes at the time claimed
  }

-- | Append every tick that is due, oldest deadline first (§3.4, WPO1), with
-- no act after them: the deadlines the clock has passed, through the same
-- compare-and-append as any act. 'Left' is 'NotFound' or 'Unknown'; the
-- ticks that the call wrote are listed on 'Right', and on an 'Unknown' that
-- follows some.
--
-- No route of the service calls it. A tick says that nothing was done in
-- time, and an act reported after it can no longer say otherwise, so a
-- caller that only looks should not write one.
appendDueTicks :: Ledger -> Instance -> IO (Either Result [Row])
appendDueTicks l inst = go (0 :: Int) []
  where
    go n written
      | n > l.retryCap = pure (Left (Unknown "lost the race to append a tick too many times" written))
      | otherwise = l.store.readRows (instanceKey inst) >>= \ case
          [] -> pure (Left NotFound)
          rows -> do
            now <- l.clock
            let unknown f = pure (Left (Unknown (failureText f) written))
            replay l.evalConfig l.timeBound inst.deploymentOf rows Nothing >>= \ case
              Left f -> unknown f
              Right rep0 -> missedBefore l inst [] [] rows rep0 (nextTxTime (Just (lastRow rows).txTime) now) now >>= \ case
                Left f -> unknown f
                Right due -> appendRows l inst (map (.tick) due) >>= \ case
                  (new, False) -> go (n + 1) (written <> new)
                  (new, True) -> pure (Right (written <> new))

-- | Append these rows, each at its own number, and stop at the first that
-- another appender got in before: the ones that went in, and whether all did.
appendRows :: Ledger -> Instance -> [Row] -> IO ([Row], Bool)
appendRows l inst = go []
  where
    go acc [] = pure (reverse acc, True)
    go acc (r : rest) = do
      l.inHand (Just MkInHand {instanceOf = instanceKey inst, ticksDue = r : rest})
      l.store.appendRow (instanceKey inst) r.seqNo r >>= \ case
        Left _ -> pure (reverse acc, False)
        Right () -> l.inHand (Just MkInHand {instanceOf = instanceKey inst, ticksDue = rest}) *> go (r : acc) rest

-- | A tick that is due.
data MissedDeadline = MkMissedDeadline
  { tick        :: !Row
  , left        :: ![(Rational, Rational)]
    -- ^ each live deadline after it, as 'headDeadlines' has them
  , sameAtClock :: !Bool
    -- ^ it has the stamp that it would have for an act at the clock
  }

-- | The ticks that are due before an instant, worked out over rows already
-- read and their replay, and not written, oldest first. Each is stamped just
-- past its
-- deadline, as 'L4.Lts.WhatIf.tickPast' does (the machine expires on a
-- stamp strictly past the deadline), but never past the instant, and held to
-- 'L4.Lts.WhatIf.confirmTick': a tick that reveals no expiry is not one.
--
-- It goes on from the first ticks it is given, which are the first of them.
-- The second it is given are those that a caller which stops the call is to
-- write; where there are none, it is to write the ones worked out here.
--
-- A tick that leaves the deadlines as they were would go on for ever, and is
-- a failure.
missedBefore :: Ledger -> Instance -> [MissedDeadline] -> [Row] -> [Row] -> Replayed -> Rational -> Rational -> IO (Either Failure [MissedDeadline])
missedBefore l inst carried spare rows0 rep0 tx limit = go (reverse carried)
  where
    dep = inst.deploymentOf
    go acc = do
      let worked = map (.tick) (reverse acc)
          rows = rows0 <> worked
          deadlines = maybe rep0.headDeadlines (.left) (listToMaybe acc)
          due = [ dt | dt@(d, _) <- deadlines, d < limit ]
      unless (null acc && null due) $
        l.inHand (Just MkInHand {instanceOf = instanceKey inst, ticksDue = if null spare then worked else spare})
      case due of
        [] -> pure (Right (reverse acc))
        ((d, past) : _) -> do
          let stamp = max (lastRow rows).at (min past limit)
          replay l.evalConfig l.timeBound dep rows (Just (TickEvent, stamp)) >>= \ case
            Left f | f == outOfTime l.timeBound -> pure (Left f)
                   | otherwise -> pure (Left (Undecided ("the tick at " <> either id id (renderStamp stamp) <> " could not be appended: " <> failureText f)))
            Right rep -> case rep.outcome of
              Nothing -> pure (Left (Undecided "the replay returned no outcome for the tick"))
              Just o
                | o.deadlinesAfter == deadlines -> pure (Left (Undecided ("the clock was moved past the deadline at " <> either id id (renderStamp d) <> ", and the contract still waits for it")))
                | otherwise -> do
                    let tickRow = MkRow
                          { seqNo = length rows + 1
                          , event = TickEvent
                          , at = stamp
                          , txTime = tx
                          , verdict = o.verdict
                          , decidedAgainst = Nothing
                          , idempotencyKey = Nothing
                          , ruleVersion = dep.deploymentVersion
                          , claimedAt = Nothing
                          }
                    go (MkMissedDeadline {tick = tickRow, left = o.deadlinesAfter, sameAtClock = min past limit == min past tx} : acc)

-- | What may be done now (§3.3): advisory, stamped with the head it was
-- computed at.
data LedgerPosition = MkLedgerPosition
  { headSeq      :: !SeqNo
  , enabled      :: !EnabledSet
  , report       :: !TraceReport
    -- ^ the same position in the words @l4 lts@ prints ("L4.Lts.List")
  , nextDeadline :: !(Maybe Rational)
  , terminal     :: !Bool
  , ledgerAtHead :: ![Text]
  , history      :: ![Row]
    -- ^ the rows it was worked out from, for "L4.Ledger.Late"
  }

-- | The position query over the rows: the enabled set at the head, with the
-- next deadline the marking can read. 'Left' is 'NotFound' or 'Unknown'.
positionOf :: Ledger -> Instance -> IO (Either Result LedgerPosition)
positionOf l inst = l.store.readRows (instanceKey inst) >>= \ case
  [] -> pure (Left NotFound)
  rows -> do
    rep <- replay l.evalConfig l.timeBound inst.deploymentOf rows Nothing
    es <- positionAt l.evalConfig l.timeBound inst.deploymentOf rows
    pure case (rep, es) of
      (Left f, _) -> Left (Unknown (failureText f) [])
      (_, Left f) -> Left (Unknown (failureText f) [])
      (Right r, Right (e, rp)) -> Right MkLedgerPosition
        { headSeq = length rows
        , enabled = e
        , report = rp
        , nextDeadline = fst <$> listToMaybe r.headDeadlines
        , terminal = r.headTerminal
        , ledgerAtHead = r.headLedger
        , history = rows
        }

lastRow :: [Row] -> Row
lastRow rows = case reverse rows of
  (r : _) -> r
  [] -> error "lastRow: an instance always holds its opening"

showT :: Show a => a -> Text
showT = Text.pack . show
