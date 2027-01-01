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
--   hand and written just before the act's own row, so an act that is not
--   appended leaves the store as it was. The one exception is a lost race:
--   a tick that went in before another appender won is a row and stays one,
--   whatever the next attempt comes to. Every 'Result' but 'NotFound' lists
--   the ticks this call wrote under @ticks@ ('resultTicks'), those of a lost
--   race included.
-- * __Silent, if nobody asks__: a report that arrives when a later row is
--   already there counts from that row's time and not from its own, and is
--   'Appended' like any other. 'L4.Ledger.Late.lateRows' of the rows in
--   @upTo@ says so.
-- * 'Appended' covers every act that evaluates, breaching and passed-over
--   ones included (R-O2): the verdict is on the row, and an act the rule
--   blocked is auditable because it is there.
module L4.Ledger.Append
  ( Ledger (..)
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
import L4.EvaluateLazy.DeonticStep (DeonticStep)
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
  }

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
appendIf :: Ledger -> Instance -> Proposed -> IO Result
appendIf l inst p = attempt 0 []
  where
    dep = inst.deploymentOf
    key = instanceKey inst
    -- @written@ is every tick this call has appended so far, across lost
    -- races: a lost race re-reads the rows, and the ticks it already wrote
    -- are rows by then, no longer due, so only this list remembers them.
    attempt :: Int -> [Row] -> IO Result
    attempt n written
      | n > l.retryCap = pure (Unknown ("lost the race to append " <> Text.pack (show n) <> " times; the act was not appended") written)
      | otherwise = l.store.readRows key >>= \ case
          [] -> pure NotFound
          rows -> case find (\ r -> r.idempotencyKey == Just p.idempotencyKey) rows of
            Just original -> pure Appended {row = original, steps = [], wrote = [], commits = Nothing, replayed = False, ticks = written, upTo = []}
            Nothing -> fresh n written rows

    fresh n written rows
      | Text.null (Text.strip p.idempotencyKey) = pure (Refused "a proposal carries an idempotency key" (length rows) written)
      | otherwise = case (,) <$> canonicalExpr p.party <*> canonicalExpr p.action of
          Left why -> pure (Refused why (length rows) written)
          Right (party', action') -> do
            now <- l.clock
            propose n written rows now (ActEvent party' action')

    propose n written rows now ev = do
      let headNo = length rows
          tx = nextTxTime (Just (lastRow rows).txTime) now
          failed = \ case
            Malformed why -> Refused why headNo written
            Undecided why -> Unknown why written
      case spelled ev tx of
        Just why -> pure (Refused why headNo written)
        Nothing -> replay l.evalConfig l.timeBound dep rows Nothing >>= \ case
          Left f -> pure (failed f)
          Right rep0 -> placed rows rep0 tx ev >>= \ case
            Left f -> pure (failed f)
            Right t -> strictCheck written rows rep0 >>= \ case
              Just stop -> pure stop
              Nothing -> do
                let newRow = MkRow
                      { seqNo = headNo + length t.due + 1
                      , event = ev
                      , at = t.time
                      , txTime = tx
                      , verdict = t.outcome.verdict
                      , decidedAgainst = p.decidedAgainst
                      , idempotencyKey = Just p.idempotencyKey
                      , ruleVersion = dep.deploymentVersion
                      , claimedAt = p.claimedAt
                      }
                appendRows l inst t.due >>= \ case
                  (new, False) -> attempt (n + 1) (written <> new)
                  (new, True) -> l.store.appendRow key newRow.seqNo newRow >>= \ case
                    Left _ -> attempt (n + 1) (written <> new)
                    Right () -> pure Appended
                      { row = newRow
                      , steps = t.outcome.steps
                      , wrote = t.outcome.wrote
                      , commits = Just t.outcome.commits
                      , replayed = True
                      , ticks = written <> new
                      , upTo = rows <> t.due <> [newRow]
                      }

    -- The act where it counts (R-O1): at the time claimed for it, held to the
    -- last row's and the clock's, unless its step writes to the official
    -- record there or at the clock, and then at the clock. An act that the
    -- rules give no answer for at the clock is not known to write there, so
    -- it still counts at the time claimed (a contract can refuse to say what
    -- follows a deadline that the act in fact met); but a replay that ran out
    -- of time says nothing about the rules.
    placed rows rep0 tx ev = do
      let reported = maybe tx (clampReported (lastRow rows).at tx) p.claimedAt
      atClock <- tried rows rep0 tx ev tx
      if reported == tx || either (== outOfTime l.timeBound) (.commits) atClock
        then pure atClock
        else tried rows rep0 tx ev reported <&> \ case
          Right t | t.commits -> atClock
          atClaim -> atClaim

    tried rows rep0 tx ev time = dueRows l inst rows rep0 tx time >>= \ case
      Left f -> pure (Left f)
      Right due -> replay l.evalConfig l.timeBound dep (rows <> due) (Just (ev, time)) <&> \ case
        Left f -> Left f
        Right rep -> case rep.outcome of
          Nothing -> Left (Undecided "the replay returned no outcome for the act")
          Just outcome -> Right MkTried {due, time, outcome, commits = length outcome.official > length rep.headOfficial}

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
    -- have read.
    strictCheck written rows rep0
      | not p.strict = pure Nothing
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
      where headNo = length rows

-- | An act replayed at one time: the ticks that go in before it, what it
-- did, and whether its step wrote to the official record.
data Tried = MkTried
  { due     :: ![Row]
  , time    :: !Rational
  , outcome :: !EventOutcome
  , commits :: !Bool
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
              Right rep0 -> dueRows l inst rows rep0 (nextTxTime (Just (lastRow rows).txTime) now) now >>= \ case
                Left f -> unknown f
                Right due -> appendRows l inst due >>= \ case
                  (new, True) -> pure (Right (written <> new))
                  (new, False) -> go (n + 1) (written <> new)

-- | Append these rows, each at its own number, and stop at the first that
-- another appender got in before: the ones that went in, and whether all did.
appendRows :: Ledger -> Instance -> [Row] -> IO ([Row], Bool)
appendRows l inst = go []
  where
    go acc [] = pure (reverse acc, True)
    go acc (r : rest) = l.store.appendRow (instanceKey inst) r.seqNo r >>= \ case
      Left _ -> pure (reverse acc, False)
      Right () -> go (r : acc) rest

-- | The ticks that are due before an instant, worked out over rows already
-- read and their replay, and not written. Each is stamped just past its
-- deadline, as 'L4.Lts.WhatIf.tickPast' does (the machine expires on a
-- stamp strictly past the deadline), but never past the instant, and held to
-- 'L4.Lts.WhatIf.confirmTick': a tick that reveals no expiry is not one.
--
-- All of them, however many: an act that was replayed after some of them
-- alone would be told of the others itself, and be kept as the breach that
-- they are. A tick that leaves the deadlines as they were would go on for
-- ever, and is a failure.
dueRows :: Ledger -> Instance -> [Row] -> Replayed -> Rational -> Rational -> IO (Either Failure [Row])
dueRows l inst rows0 rep0 tx limit = go rows0 rep0 []
  where
    dep = inst.deploymentOf
    go rows rep acc = case [ dt | dt@(d, _) <- rep.headDeadlines, d < limit ] of
      [] -> pure (Right (reverse acc))
      ((d, past) : _) -> do
        let stamp = max (lastRow rows).at (min past limit)
        replay l.evalConfig l.timeBound dep rows (Just (TickEvent, stamp)) >>= \ case
          Left f | f == outOfTime l.timeBound -> pure (Left f)
                 | otherwise -> pure (Left (Undecided ("the tick at " <> either id id (renderStamp stamp) <> " could not be appended: " <> failureText f)))
          Right rep2 -> case rep2.outcome of
            Nothing -> pure (Left (Undecided "the replay returned no outcome for the tick"))
            Just o -> do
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
                  rows' = rows <> [tickRow]
              replay l.evalConfig l.timeBound dep rows' Nothing >>= \ case
                Left f -> pure (Left (Undecided (failureText f)))
                Right rep'
                  | rep'.headDeadlines == rep.headDeadlines -> pure (Left (Undecided ("the clock was moved past the deadline at " <> either id id (renderStamp d) <> ", and the contract still waits for it")))
                  | otherwise -> go rows' rep' (tickRow : acc)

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
