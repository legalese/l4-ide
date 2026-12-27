-- | M0 ledger-substrate tests.
--
-- These exercise the event-sourced ledger end-to-end THROUGH the 'Eval' monad
-- (via the 'runEvalAction' test seam), not just the pure data model: we append
-- 'Assign' events with 'tellEvent', read the log back with 'currentLedger', and
-- assert that 'snapshot' / 'readCell' project it correctly — including
-- last-write-wins and the empty-ledger base case.
module LedgerSubstrateSpec (spec) where

import Control.Monad (void)
import qualified Data.IntMap.Strict as IntMap
import qualified Data.IntSet as IntSet
import qualified Data.Map.Strict as Map

import L4.Evaluate.Ledger
  ( Ledger
  , LedgerEvent' (..)
  , LedgerStore' (..)
  , Provenance (..)
  , Settle (..)
  , emptyStore
  , readCell
  , skipped
  , snapshot
  , storeDrop
  , storeReach
  , storeTakeSerial
  , storeVersion
  )
import L4.Evaluate.ValueLazy (Reference (..), Value (..), WHNF)
import L4.EvaluateLazy.Machine (allocateValue, currentLedgerEval, forgetWritten, lookupRead, lookupWritten, officialLedgerEval, partyLedgerEval, registerRead, registerWritten, tryEval, whileWorkingOutEarly)
import L4.TemporalContext (initialTemporalContext)
import L4.EvaluateLazy
  ( Eval
  , currentLedger
  , resolveEvalConfig
  , runEvalAction
  , tellEvent
  )
import L4.TracePolicy (apiDefaultPolicy)

import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

-- A fixed time keeps 'runEvalAction' deterministic.
fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

prov :: Provenance
prov = MkProvenance { party = "tester", source = "LedgerSubstrateSpec", txTime = fixedNow, vtFrom = Nothing, writeCtx = initialTemporalContext fixedNow, operand = [], serial = 0 }

-- 273.15 K = 0 degrees Celsius. 'ValNumber' needs no 'Reference', so it is a
-- valid 'WHNF' (= 'Value Reference') for any element type.
celsiusZero :: WHNF
celsiusZero = ValNumber 273.15

absoluteZero :: WHNF
absoluteZero = ValNumber 0

-- 'WHNF' has no 'Eq' instance (it contains 'IORef' thunks via 'Reference'), so
-- we compare values via their derived 'Show'. The literal numbers we store
-- contain no 'Reference', so their 'Show' is total and stable.
showVal :: WHNF -> String
showVal = show

spec :: Spec
spec = describe "M0 ledger substrate (event-sourced)" $ do
  cfg <- runIO (resolveEvalConfig (Just fixedNow) apiDefaultPolicy)

  -- Run an 'Eval' action through the monad, failing the test on an exception.
  let run :: Eval Ledger -> IO Ledger
      run action = do
        r <- runEvalAction cfg action
        case r of
          Left e  -> do
            expectationFailure ("unexpected Eval exception: " <> show e)
            error "unreachable"
          Right a -> pure a

  it "records an Assign and reads it back through the Eval monad" $ do
    ledger <- run (tellEvent (Assign ["x"] celsiusZero prov) >> currentLedger)
    let snap = snapshot ledger
    fmap showVal (Map.lookup ["x"] snap) `shouldBe` Just (showVal celsiusZero)
    fmap showVal (readCell ["x"] ledger) `shouldBe` Just (showVal celsiusZero)
    Map.size snap `shouldBe` 1

  it "last write wins for two Assigns to the same path" $ do
    ledger <- run $ do
      tellEvent (Assign ["temp"] celsiusZero prov)   -- first write
      tellEvent (Assign ["temp"] absoluteZero prov)  -- second write to SAME path
      currentLedger
    -- the projection must reflect the SECOND (newest) write
    fmap showVal (readCell ["temp"] ledger) `shouldBe` Just (showVal absoluteZero)
    Map.size (snapshot ledger) `shouldBe` 1

  it "keeps distinct paths distinct" $ do
    ledger <- run $ do
      tellEvent (Assign ["a"] celsiusZero prov)
      tellEvent (Assign ["b"] absoluteZero prov)
      currentLedger
    let snap = snapshot ledger
    Map.size snap `shouldBe` 2
    fmap showVal (readCell ["a"] ledger) `shouldBe` Just (showVal celsiusZero)
    fmap showVal (readCell ["b"] ledger) `shouldBe` Just (showVal absoluteZero)

  it "a freshly-initialized ledger is empty" $ do
    ledger <- run currentLedger
    Map.size (snapshot ledger) `shouldBe` 0
    fmap showVal (readCell ["anything"] ledger) `shouldBe` Nothing

  -- legalese/l4-ide#1325: a time that is worked out before the events of its
  -- trace run may never be reached, so working it out performs no effect (a
  -- request, a variable read, a write) and reads no ledger: every effect goes
  -- through 'refuseEffectUnderUnknown', and every read of a ledger through one of
  -- the three functions below. A ledger write is the effect that needs no network
  it "refuses a write while a time is worked out before its event is reached, and writes nothing" $ do
    r <- runEvalAction cfg do
      attempt <- tryEval (whileWorkingOutEarly (tellEvent (Assign ["x"] celsiusZero prov)))
      ledger <- currentLedger
      pure (either (const False) (const True) attempt, Map.size (snapshot ledger))
    r `shouldSatisfy` either (const False) (== (False, 0))

  it "refuses a read of a ledger, whichever it is, while a time is worked out before its event is reached" $ do
    r <- runEvalAction cfg do
      let refused action = either (const True) (const False) <$> tryEval (whileWorkingOutEarly action)
          allowed action = either (const False) (const True) <$> tryEval action
      early <- sequence [refused (void currentLedgerEval), refused (void (partyLedgerEval "bob")), refused (void officialLedgerEval)]
      late <- sequence [allowed (void currentLedgerEval), allowed (void (partyLedgerEval "bob")), allowed (void officialLedgerEval)]
      pure (early, late)
    r `shouldSatisfy` either (const False) (== ([True, True, True], [True, True, True]))

  -- NORM-LOG-SPEC N18 follow-up (TIMESHARE), over hand-built stores. A path
  -- is a list of (compound scope, operand index), innermost first
  describe "which writes a settled ROR leaves for no operand (N18 follow-up, TIMESHARE)" $ do
    let writer path = prov {operand = path, serial = 7}
        reached paths store = foldr (\ p -> storeReach p (IntSet.singleton 7)) store paths
        dropping = storeDrop Nothing [(1, 0)] emptyStore

    it "nothing is skipped while nothing is dropped" $
      skipped (reached [[(1, 1)]] emptyStore) (writer [(1, 0)]) `shouldBe` False

    it "a write on a dropped path is skipped" $
      skipped dropping (writer [(1, 0)]) `shouldBe` True

    it "a write also reached by a path that was not dropped is kept" $ do
      skipped (reached [[(1, 1)]] dropping) (writer [(1, 0)]) `shouldBe` False
      -- from outside every compound too: ruled, CURTAINCALL
      skipped (reached [[]] dropping) (writer [(1, 0)]) `shouldBe` False

    it "a write is skipped when every path that reached it was dropped" $
      skipped (reached [[(1, 1)]] (storeDrop Nothing [(1, 1)] dropping)) (writer [(1, 0)]) `shouldBe` True

    it "a write outside every compound is never skipped" $
      skipped dropping (writer []) `shouldBe` False

    it "a path inside a dropped alternative is dropped with it" $
      skipped dropping (writer [(2, 1), (1, 0)]) `shouldBe` True

    it "another write's reaches do not count" $
      skipped (storeReach [(1, 1)] (IntSet.singleton 8) dropping) (writer [(1, 0)]) `shouldBe` True

    it "a path keeps the position it first reached a write at, and an alternative its first settle" $ do
      let first = storeReach [(1, 1)] (IntSet.singleton 7) emptyStore {nextSerial = 3}
          again = storeReach [(1, 1)] (IntSet.singleton 7) first {nextSerial = 9}
          settled = storeDrop (Just 2) [(1, 0)] again
          resettled = storeDrop (Just 5) [(1, 0)] settled {nextSerial = 12}
      fmap Map.toList (IntMap.lookup 7 again.reachedBy) `shouldBe` Just [([(1, 1)], 3)]
      Map.toList resettled.dropped `shouldBe` [((1, 0), MkSettle {stPosition = 9, stStamp = Just 2, stSeen = Nothing})]

  -- NORM-LOG-SPEC N12, option D: a ledger read's cache entry is keyed on this
  -- number, so it must change whenever what a read can see changes
  it "the ledger's version rises with every write, every settle and every new reach, and with nothing else" $ do
    let afterWrite = fst (storeTakeSerial emptyStore)
        afterReach = storeReach [(1, 1)] (IntSet.singleton 7) afterWrite
        sameAgain = storeReach [(1, 1)] (IntSet.singleton 7) afterReach
        otherPath = storeReach [(2, 1)] (IntSet.singleton 7) sameAgain
        settled = storeDrop (Just 2) [(1, 0)] otherPath
    map storeVersion [emptyStore, afterWrite, afterReach, sameAgain, otherPath, settled]
      `shouldBe` [0, 1, 2, 2, 3, 4]

  -- legalese/l4-ide#1264: the thunks that hold ledger reads, found by the whole
  -- address and the pointer, as the thunks a write came through are
  it "a thunk's registered reads are found by its pointer, not by the address alone" $ do
    result <- runEvalAction cfg $ do
      a <- allocateValue celsiusZero
      b <- allocateValue absoluteZero
      let twin = MkReference a.address b.pointer
          reads' = Map.singleton (Nothing, "a", False) Nothing
      registerRead a reads'
      kept <- lookupRead a
      missed <- lookupRead twin
      pure (kept, missed)
    case result of
      Left e -> expectationFailure ("unexpected Eval exception: " <> show e)
      Right found -> found `shouldBe` (Just (Map.singleton (Nothing, "a", False) Nothing), Nothing)

  -- NORM-LOG-SPEC N18: the thunks a write came through, found by the whole
  -- address and the pointer
  it "forgetting a thunk's writes takes that thunk, not another at its address" $ do
    result <- runEvalAction cfg $ do
      a <- allocateValue celsiusZero
      b <- allocateValue absoluteZero
      let twin = MkReference a.address b.pointer
      registerWritten a (IntSet.singleton 3)
      forgetWritten twin
      kept <- lookupWritten a
      missed <- lookupWritten twin
      forgetWritten a
      gone <- lookupWritten a
      pure (kept, missed, gone)
    case result of
      Left e -> expectationFailure ("unexpected Eval exception: " <> show e)
      Right seen -> seen `shouldBe` (Just (IntSet.singleton 3), Nothing, Nothing)

