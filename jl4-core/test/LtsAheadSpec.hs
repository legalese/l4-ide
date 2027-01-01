{-# LANGUAGE OverloadedStrings #-}

-- | What @l4 lts@ says of where a contract can still go (main's #1483), with
-- main's cases from its LtsListSpec, which this branch's is not.
module LtsAheadSpec (spec) where

import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as LazyByteString
import Data.Foldable (for_, toList)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text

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

    -- A duty that begins when a deadline passes can be over before one whole unit
    -- more has gone by (legalese/l4-ide#1694). Each contract has events that keep it.
    let short title contract events steps = it ("tries a short duty that begins when a deadline passes: " <> title) do
          a <- aheadOf contract []
          (fulfilled a, doomed a, a.ahPlain) `shouldBe` (Just steps, Nothing, True)
          txt <- textAt False 0 (module' contract ("#TRACE c AT 0 WITH" : events))
          txt `shouldSatisfy` has "Standing: FULFILLED"
    short "after a prohibition"
      [ "c MEANS PARTY Bob MUST NOT deliver WITHIN 1 HENCE PARTY Alice MUST deliver WITHIN 0.5" ]
      [ "  PARTY Alice DOES deliver AT 1.25" ] 2
    short "after a duty that was missed"
      [ "c MEANS PARTY Bob MUST deliver WITHIN 5 HENCE BREACH LEST (PARTY Alice MUST deliver WITHIN 0.5)" ]
      [ "  PARTY Alice DOES deliver AT 5.5" ] 2
    short "with a deadline that is worked out"
      [ "c MEANS PARTY Bob MUST NOT deliver WITHIN 1 HENCE PARTY Alice MUST deliver WITHIN (1 DIVIDED BY 3)" ]
      [ "  PARTY Alice DOES deliver AT 1.25" ] 2
    short "that goes on to a breach when it is missed"
      [ "c MEANS", "  PARTY Bob MUST NOT deliver WITHIN 1"
      , "  HENCE (PARTY Alice MUST deliver WITHIN 0.5 LEST (PARTY Bob MUST deliver WITHIN 3 HENCE BREACH))" ]
      [ "  PARTY Alice DOES deliver AT 1.25" ] 2
    -- at 2, Bob's is missed already, which hides that Alice's shorter one is too
    short "behind the breach of another"
      [ "c MEANS", "  PARTY Bob MUST NOT deliver WITHIN 1"
      , "  HENCE ((PARTY Bob MUST deliver WITHIN 0.5) RAND (PARTY Alice MUST deliver WITHIN 0.1))" ]
      [ "  PARTY Alice DOES deliver AT 1.05", "  PARTY Bob DOES deliver AT 1.25" ] 3
    it "does not call the passing of a deadline a dead end where a short duty begins then" do
      let c = [ "c MEANS", "  PARTY Alice MUST deliver WITHIN 3"
              , "  HENCE (PARTY Bob MUST deliver WITHIN 2 HENCE BREACH LEST (PARTY Bob MUST deliver WITHIN 0.5))"
              , "  LEST FULFILLED" ]
      a <- aheadOf c []
      (fulfilled a, doomed a, length a.ahDeadEnds) `shouldBe` (Just 1, Nothing, 0)
    it "still says that it always ends in breach where the short duty cannot help" do
      a <- aheadOf [ "c MEANS PARTY Bob MUST NOT deliver WITHIN 1 HENCE PARTY Alice MUST deliver WITHIN 0.5 HENCE BREACH" ] []
      (fulfilled a, doomed a) `shouldBe` (Nothing, Just [])

    -- A step that leaves a choice is named by the value that was tried: of the
    -- others, each may end elsewhere (legalese/l4-ide#1695). Here any `n` below 5
    -- is a breach, and 5 is the one that was tried.
    let banned = [ "c MEANS (PARTY Alice MUST pay amount WITHIN 10)"
                 , "  RAND (PARTY Alice MUST NOT pay n PROVIDED n LESS THAN 5 WITHIN 10)" ]
    it "names the value with which a contract can end fulfilled" do
      txt <- textAhead banned
      txt `shouldSatisfy` has "it can end fulfilled: Alice does pay OF 5 now (at 0), then nothing happens by 10 (the clock reaches 11)"
      for_ [ ("5", "FULFILLED"), ("3", "BREACHED") ] \(n, end) -> do
        kept <- textAt False 0 (module' banned [ "#TRACE c AT 0 WITH", "  PARTY Alice DOES pay " <> n <> " AT 0", "  (WAITUNTIL 11)" ])
        kept `shouldSatisfy` has ("Standing: " <> end)
    it "names it in the JSON too" do
      reports <- reportsAhead 40 (module' banned ["#TRACE c AT 0 WITH"])
      let json = Text.concat [ Text.decodeUtf8 (LazyByteString.toStrict (Aeson.encode (reportJson False r))) | r <- reports ]
      json `shouldSatisfy` has "\"fulfilledBy\":[{\"action\":\"pay OF 5\",\"at\":0,"
    it "names the act where the rule leaves all of it open" do
      -- the act tried is one that the trace has
      reports <- reportsAhead 40 (module'
        [ "c MEANS PARTY Bob MUST deliver WITHIN 3 HENCE (PARTY Alice MUST `some act` WITHIN 3 HENCE PARTY Bob MUST deliver WITHIN 3)" ]
        [ "#TRACE c AT 0 WITH", "  PARTY Bob DOES deliver AT 1" ])
      map (renderReport False) reports `shouldSatisfy` all (has "it can end fulfilled: Alice does deliver now (at 1), then Bob does deliver now (at 1)")
