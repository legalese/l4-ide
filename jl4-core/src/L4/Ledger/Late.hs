-- | Reports that came too late to count when they say they happened, and how
-- the contract would stand if they had (legalese/l4-ide#1631).
--
-- A report counts at the time claimed for it, but never before the row that
-- was last when it arrived (§3.4, R-O1): what the ledger already holds, and
-- has already answered, is not overtaken. So Ann, who bought on 2 and is
-- reported after Bob's payment of 7, bought on 7 as far as the contract goes,
-- and may be in breach for it. The ledger keeps that answer and takes nothing
-- back; this module says which rows are such reports ('lateRows'), and works
-- out what it would have been ('lateMark').
--
-- What the second answer means, in one sentence: if every act of the contract
-- that was reported late had been kept at the time claimed for it, with all
-- other acts where they are kept and the missed deadlines worked out again,
-- the contract would stand so at the time of the last row.
--
-- Three things that sentence needs, and that a reader could miss:
--
-- * __No tick is carried over.__ A kept tick is a deadline that was missed
--   in the history as kept, and may not be one in the other. The evaluator
--   settles every deadline that an event has passed before it looks at the
--   event, so the acts alone, and one tick at the last row's time, settle
--   them all.
-- * __The acts are put in order here.__ The evaluator does not move an act
--   over a @WAITUNTIL@ that stands before it.
-- * __An act that writes to the official record counts when it is kept__,
--   whatever it claims, so it is not a late report and is not moved. And an
--   act that counts at the time it claims, and in the other history would
--   write there, could never have been kept at that time: there is then no
--   such history, and 'lateMark' says so in place of an answer.
module L4.Ledger.Late
  ( lateRows
  , asClaimed
  , askedAgain
  , Stands (..)
  , LateMark (..)
  , lateMark
  , standsAsKept
  , standsIfClaimed
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import Data.Functor ((<&>))

import L4.EvaluateLazy (EvalConfig)
import L4.Ledger.Replay
import L4.Ledger.Row
import L4.Lts.List (Standing (..))
import L4.Lts.Marking (Blame (..), BlameEntry (..))

-- | The rows that are reports of a time before the row that was last when
-- they arrived, and so count later than claimed. Read off the rows alone.
--
-- A report that was held to the last row's time has that time as its own
-- ('clampReported'). An act that counts at the clock because it writes to
-- the official record has the clock's, which is later than the last row's
-- unless the two fell on the same instant; then the claim could not have
-- been followed in any case, and the row is listed. The ticks that the act's
-- own request wrote before it are not what it was held to: they carry its
-- transaction time, and are passed by where the act counts at that time.
-- A tick that another request left in that same second looks the same in the
-- rows, and hides the report that it held back: nothing here can tell.
lateRows :: [Row] -> [Row]
lateRows = go []
  where
    go _ [] = []
    go before (r : rest) = [ r | late before r ] <> go (r : before) rest
    -- @before@ is newest first
    late before r = case r.claimedAt of
      Just claimed | claimed < r.at, (held : _) <- dropWhile (ownTick r) before -> held.at == r.at
      _ -> False
    ownTick r b = b.event == TickEvent && b.txTime == r.txTime && r.at == r.txTime

-- | The opening and the acts, in the order they would have been kept in had
-- each late one been kept at the time claimed for it, and no earlier than the
-- contract began. Acts at one instant stand in the order of their rows.
asClaimed :: [Row] -> [Row]
asClaimed rows = case rows of
  [] -> []
  opening : later -> opening : sortOn (.at) [ moved opening r | r@MkRow {event = ActEvent _ _} <- later ]
  where
    late = map (.seqNo) (lateRows rows)
    moved opening r = case r.claimedAt of
      Just claimed | r.seqNo `elem` late -> r {at = max opening.at claimed}
      _ -> r

-- | How a contract stands, for a reader who needs no more than that.
data Stands
  = StandsFulfilled
  | StandsBreached ![Text]
    -- ^ the parties named, each once
  | StandsOpen ![Aeson.Value]
    -- ^ who owes what, as the position's @owed@ has it: two contracts that
    -- are both open can have different debtors
  | NotWorkedOut !Text
    -- ^ why there is no answer
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | What is said of a contract that has late reports.
data LateMark = MkLateMark
  { stands               :: !Stands
    -- ^ as the rows have it, at the last one
  , ifCountedWhenClaimed :: !Stands
    -- ^ at the same time, had each late report counted when it says
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | The acts whose own step has to be asked again whether it writes to the
-- official record: those that in the other history count at a time they claim,
-- each with what then stands before it. An act that stands before the first
-- one that was moved has the history that it was kept with, and was asked then.
askedAgain :: [Row] -> [([Row], Row)]
askedAgain rows = [ (before, r) | (before, r : _) <- dropWhile (not . moved) (zip (inits claimed) (tails claimed)), r.at < r.txTime ]
  where
    claimed = asClaimed rows
    late = map (.seqNo) (lateRows rows)
    moved (_, rest) = any ((`elem` late) . (.seqNo)) (take 1 rest)

-- | The mark for these rows, which hold at least one of 'lateRows'. It
-- writes nothing, and each of its replays is under the time bound.
lateMark :: EvalConfig -> Int -> Deployment -> [Row] -> IO LateMark
lateMark cfg bound dep rows = MkLateMark <$> standsAsKept cfg bound dep rows <*> standsIfClaimed cfg bound dep rows

-- | The first half of the mark. The halves are apart so that a caller can
-- give each its own limits: the second costs more.
--
-- Both look at the time of the last row, and both with a tick there. The kept
-- rows do not need it to stand as they do, but a duty that no event has come
-- after is worded as the contract writes it (@dueWithin@), and after a tick as
-- what is left of it: the same debt would read differently in the two halves.
standsAsKept :: EvalConfig -> Int -> Deployment -> [Row] -> IO Stands
standsAsKept cfg bound dep rows = answerOf <$> standingAt cfg bound dep (map rowEventAt rows <> tickAtLast rows)

-- | The clock brought to the time of the last row.
tickAtLast :: [Row] -> [(RowEvent, Rational)]
tickAtLast rows = [ (TickEvent, r.at) | r <- take 1 (reverse rows) ]

-- | The second half.
standsIfClaimed :: EvalConfig -> Int -> Deployment -> [Row] -> IO Stands
standsIfClaimed cfg bound dep rows = do
  other <- standingAt cfg bound dep (map rowEventAt (asClaimed rows) <> tickAtLast rows)
  case other of
    Right (_, _, _ : _) -> firstJustM writesThere (askedAgain rows) <&> maybe (answerOf other) NotWorkedOut
    _ -> pure (answerOf other)
  where
    writesThere (before, r) = writesOfItself cfg bound dep before (rowEventAt r) <&> \ case
      Left f -> Just (failureText f)
      Right True -> Just ("the act of row " <> Text.pack (show r.seqNo) <> " would then write to the official record at a time claimed for it, and an act that writes there counts when it is kept, whatever it claims")
      Right False -> Nothing
    firstJustM f = foldr (\ x next -> f x >>= maybe next (pure . Just)) (pure Nothing)

answerOf :: Either Failure (Standing, [Aeson.Value], [Text]) -> Stands
answerOf = either (NotWorkedOut . Text.strip . failureText) \ (standing, owed, _) -> case standing of
  Fulfilled -> StandsFulfilled
  InProgress -> StandsOpen owed
  InBreach b -> StandsBreached (nubOrd (catMaybes (map (.beParty) b.blNamed <> [b.blParty])))
  NotEvaluated why -> NotWorkedOut (Text.strip why)
