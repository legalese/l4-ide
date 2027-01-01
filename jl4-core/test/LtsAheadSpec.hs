{-# LANGUAGE OverloadedStrings #-}

-- | What @l4 lts@ says of where a contract can still go (main's #1483), with
-- main's cases from its LtsListSpec, which this branch's is not.
module LtsAheadSpec (spec) where

import Data.Foldable (toList)
import qualified Data.Text as Text

import L4.Lts.Ahead (Ahead (..))
import L4.Lts.List

import Test.Hspec

import ContractSource (module')
import LtsTestSupport (loadTraces)

reportsAhead :: Int -> Text.Text -> IO [TraceReport]
reportsAhead ahead src = do
  (rig, traces) <- loadTraces src
  mapM (\ tr -> reportOf ahead rig tr >>= maybe (fail "a trace produced no result") pure) traces

textAt :: Bool -> Int -> Text.Text -> IO Text.Text
textAt withSteps n src = do
  reports <- reportsAhead 0 src
  case drop n reports of
    (r : _) -> pure (renderReport withSteps r)
    []      -> fail "no such trace"

has :: Text.Text -> Text.Text -> Bool
has needle = Text.isInfixOf needle

rent :: [Text.Text]
rent =
  [ "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  HENCE PARTY Bob MUST pay 50 WITHIN 4"
  ]

spec :: Spec
spec = describe "what a contract can still come to" do

    let aheadOf contract events = do
          reports <- reportsAhead 40 (module' contract ("#TRACE c AT 0 WITH" : events))
          case reports of
            [r] | Just a <- r.rpAhead -> pure a
            _ -> fail "nothing was looked at"
        doomed a = toList <$> a.ahDoomed
        fulfilled a = length <$> a.ahFulfilled
        textAhead contract = do
          reports <- reportsAhead 40 (module' contract ["#TRACE c AT 0 WITH"])
          case reports of
            [r] -> pure (renderReport False r)
            _ -> fail "no such trace"
    it "finds the steps that fulfil it, however many" do
      a <- aheadOf rent []
      (fulfilled a, doomed a, length a.ahDeadEnds, a.ahFinished) `shouldBe` (Just 2, Nothing, 0, True)
    it "says that it always ends in breach, and by whom, where every step does" do
      a <- aheadOf [ "c MEANS PARTY Alice MUST deliver WITHIN 3 HENCE (PARTY Bob MUST deliver WITHIN 3 HENCE BREACH BY Bob BECAUSE \"x\")" ] []
      (fulfilled a, doomed a) `shouldBe` (Nothing, Just ["Alice", "Bob"])
    -- Bob may not deliver until 12 and has 3 to do so once Alice has: at 0 she
    -- is too early, at 10 she is not
    it "does not say so where an act at another moment would fulfil it" do
      let c = [ "c MEANS"
              , "  (PARTY Alice MUST deliver WITHIN 10 HENCE (PARTY Bob MUST deliver WITHIN 3))"
              , "  RAND (PARTY Bob MUST NOT deliver WITHIN 12)" ]
      a <- aheadOf c []
      (fulfilled a, doomed a, length a.ahDeadEnds) `shouldBe` (Nothing, Nothing, 1)
      txt <- textAt False 0 (module' c [ "#TRACE c AT 0 WITH", "  PARTY Alice DOES deliver AT 10", "  PARTY Bob DOES deliver AT 13" ])
      txt `shouldSatisfy` has "Standing: FULFILLED"
    it "does not say so where another value would fulfil it" do
      a <- aheadOf
        [ "c MEANS PARTY Alice MUST pay n PROVIDED n AT LEAST 5 WITHIN 3"
        , "        HENCE (IF n GREATER THAN 9 THEN FULFILLED ELSE BREACH BY Alice BECAUSE \"too little\")" ] []
      (fulfilled a, doomed a) `shouldBe` (Nothing, Nothing)
    it "does not say so where nobody has to do anything" do
      a <- aheadOf [ "c MEANS PARTY Alice MAY deliver HENCE BREACH BY Alice BECAUSE \"x\"" ] []
      doomed a `shouldBe` Nothing

    -- What this branch's language adds: an act that is of no use when it is
    -- tried can be what fulfils the contract later. Each contract has the events
    -- that keep it.
    let never title contract events = it ("does not say so " <> title) do
          a <- aheadOf contract []
          (fulfilled a, doomed a, length a.ahDeadEnds, a.ahPlain) `shouldBe` (Nothing, Nothing, 0, False)
          txt <- textAt False 0 (module' contract ("#TRACE c AT 0 WITH" : events))
          txt `shouldSatisfy` has "Standing: FULFILLED"
    never "before a window opens"
      [ "c MEANS PARTY Alice MUST deliver AFTER 10 WITHIN 5" ]
      [ "  PARTY Alice DOES deliver AT 12" ]
    never "where the condition reads the time of the action"
      [ "c MEANS PARTY Alice MUST deliver PROVIDED THE TIME OF THE ACTION AT LEAST 10 WITHIN 30" ]
      [ "  PARTY Alice DOES deliver AT 12" ]
    it "does not call a step a dead end where the window of what follows is not open" do
      let c = [ "c MEANS"
              , "  PARTY Bob MUST deliver WITHIN 3"
              , "  HENCE (PARTY Alice MUST deliver AFTER 10 WITHIN 5)"
              , "  LEST FULFILLED" ]
      a <- aheadOf c []
      (doomed a, length a.ahDeadEnds) `shouldBe` (Nothing, 0)
      txt <- textAt False 0 (module' c [ "#TRACE c AT 0 WITH", "  PARTY Bob DOES deliver AT 1", "  PARTY Alice DOES deliver AT 13" ])
      txt `shouldSatisfy` has "Standing: FULFILLED"
    it "says how the acts were tried, where one that can be done only later may help" do
      txt <- textAhead [ "c MEANS PARTY Bob MUST deliver WITHIN 3 HENCE (PARTY Alice MUST deliver AFTER 10 WITHIN 5)" ]
      txt `shouldSatisfy` has "each act tried once, at once, so one that can be done only later was not seen to help"
    it "still says so of a duty whose condition is never met" do
      a <- aheadOf [ "c MEANS PARTY Alice MUST deliver PROVIDED FALSE WITHIN 3 HENCE FULFILLED" ] []
      (doomed a, a.ahPlain) `shouldBe` (Just ["Alice"], True)
    it "still says so of a contract made of other rules of the file" do
      a <- aheadOf
        [ "c MEANS (first OF Alice) RAND second"
        , ""
        , "GIVEN who IS A Person"
        , "first who MEANS PARTY who MUST NOT deliver WITHIN 3 HENCE FULFILLED LEST (BREACH BY who BECAUSE \"x\")"
        , ""
        , "second MEANS PARTY Alice MUST deliver WITHIN 1 HENCE FULFILLED" ] []
      (doomed a, a.ahPlain) `shouldBe` (Just ["Alice"], True)
    it "does not say so where another rule of the file has the window" do
      a <- aheadOf
        [ "c MEANS PARTY Bob MUST deliver WITHIN 3 HENCE later"
        , ""
        , "later MEANS PARTY Alice MUST deliver AFTER 10 WITHIN 5" ] []
      (doomed a, a.ahPlain) `shouldBe` (Nothing, False)
