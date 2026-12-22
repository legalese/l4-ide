{-# LANGUAGE OverloadedStrings #-}

-- | How a #TRACE scales when an event is many windows late.
--
-- A rule after LEST counts from the deadline that was missed, so an event many
-- windows late is handed down one layer per window it is past
-- ('L4.EvaluateLazy.Machine', the Contract5 expiry NOTE). The cases here are
-- the ones whose answer does not depend on how a RAND or ROR that names a rule
-- twice is evaluated, and each runs with a time limit.
--
-- What is not here: @main@ applies an operand of a RAND or ROR that is the same
-- rule, at the same clock and events, once, and evaluates @x RAND x@ as @x@, and
-- its cases for those shapes count the obligations left. This tree does not do
-- either (see specs/as-built/eval-breach.md), so a rule that names itself on
-- both sides of a RAND or ROR leaves more obligations for each window an event
-- is past, and those cases are not run.
module LateEventScaleSpec (spec) where

import Control.DeepSeq (force)
import Control.Exception (AllocationLimitExceeded (..), evaluate, try)
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as Text
import System.Mem (disableAllocationLimit, enableAllocationLimit, setAllocationCounter)
import System.Timeout (timeout)
import Test.Hspec

import L4.API (l4Eval)

-- | Seconds each case may take.
budgetSeconds :: Int
budgetSeconds = 20

-- | Bytes a case may allocate, besides the time limit: it does not depend on
-- how busy the machine is.
allocationBytes :: Int64
allocationBytes = 2 * 1024 * 1024 * 1024

-- | A module with one rule @x@ and one #TRACE of it.
traced :: Text -> [Text] -> Text
traced rule events = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF tick"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`x` MEANS"
  , "  " <> rule
  , ""
  , "#TRACE `x` AT 0 WITH"
  ] <> map ("  " <>) events

tick :: Text -> Text
tick at = "PARTY Alice DOES tick AT " <> at

-- | Evaluate within the budget, failing the test if it runs past it.
evalWithin :: Text -> IO Text
evalWithin src = do
  r <- timeout (budgetSeconds * 1000000) (l4Eval src >>= evaluate . force)
  case r of
    Nothing -> expectationFailure ("did not finish in " <> show budgetSeconds <> " s") >> pure ""
    Just out -> pure out

-- | Evaluate within the time budget and the allocation bound, failing the test
-- if it runs past either.
evalBounded :: Text -> IO Text
evalBounded src = do
  setAllocationCounter allocationBytes
  enableAllocationLimit
  r <- try (timeout (budgetSeconds * 1000000) (l4Eval src >>= evaluate . force))
  disableAllocationLimit
  case r of
    Left AllocationLimitExceeded ->
      expectationFailure ("allocated more than " <> show allocationBytes <> " bytes") >> pure ""
    Right Nothing ->
      expectationFailure ("did not finish in " <> show budgetSeconds <> " s") >> pure ""
    Right (Just out) -> pure out

spec :: Spec
spec = describe "a #TRACE whose event is many windows late" $ do
  -- On this tree the walk keeps a frame for each window it passes
  -- (@RestoreCurrentParty@, which the ledger's party threading pushes at every
  -- hand-off), so an event a million windows late stops at the frame limit with
  -- "Stack overflow"; this is the largest round number that finishes.
  it "walks 500,000 windows to the one the event is in" $ do
    out <- evalWithin $ traced "PARTY Alice MUST tick WITHIN 1 LEST `x`"
      [tick "500000.5"]
    out `shouldSatisfy` Text.isInfixOf "FULFILLED"

  it "gives p RAND p the verdict p gives, however the second p is reached" $ do
    out <- evalBounded $ Text.unlines $
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF pay"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "p MEANS PARTY Alice MUST pay WITHIN 10 HENCE FULFILLED LEST BREACH BY Alice"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`p again` MEANS p"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "twice MEANS p RAND p"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`second name` MEANS p RAND `p again`"
      , ""
      , "GIVETH A DEONTIC Person Action"
      , "`written out` MEANS (PARTY Alice MUST pay WITHIN 10 HENCE FULFILLED LEST BREACH BY Alice) RAND (PARTY Alice MUST pay WITHIN 10 HENCE FULFILLED LEST BREACH BY Alice)"
      , ""
      ] <>
      concat
        [ [ "#TRACE " <> rule <> " AT 0 WITH", "  " <> events, "" ]
        | rule <- ["twice", "`second name`", "`written out`"]
        , events <- ["PARTY Alice DOES pay AT 1", "PARTY Alice DOES pay AT 20"]
        ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    -- performed in time: FULFILLED, three times; paid late: one breach each
    Text.count "\"FULFILLED\"" out `shouldBe` 3
    Text.count "DEONTIC BREACHED" out `shouldBe` 3

  -- Ordinary L4, with no contract in it: a recursion that names its own result
  -- in a WHERE leaves a frame at each call, and a check made at each call that
  -- looked through all of them would take the square of the depth. That
  -- allocates nothing, so only the time limit shows it.
  it "evaluates a recursion 200,000 calls deep that names its result in a WHERE, with no contract" $ do
    out <- evalWithin $ Text.unlines
      [ "GIVEN n IS A NUMBER"
      , "GIVETH A NUMBER"
      , "`count down` n MEANS IF n AT MOST 0 THEN 7 ELSE rest"
      , "  WHERE rest MEANS `count down` (n - 1)"
      , ""
      , "#EVAL `count down` 200000"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    out `shouldSatisfy` Text.isInfixOf "\"7\""
