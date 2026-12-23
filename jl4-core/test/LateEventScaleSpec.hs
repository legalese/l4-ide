{-# LANGUAGE OverloadedStrings #-}

-- | How a #TRACE scales when an event is many windows late.
--
-- A rule after LEST counts from the deadline that was missed, so an event many
-- windows late is handed down one layer per window it is past
-- ('L4.EvaluateLazy.Machine', the Contract5 expiry NOTE). The cases here are
-- the ones whose answer does not depend on how a RAND or ROR that names a rule
-- twice is evaluated, and each runs with a time limit. So do the cases that two
-- arguments made differently are told apart: the answer of each is a verdict,
-- which does not depend on whether an operand is shared, and each would be
-- wrong if a later sharing took two different arguments for one.
--
-- What is not here: @main@ applies an operand of a RAND or ROR that is the same
-- rule, at the same clock and events, once, and evaluates @x RAND x@ as @x@, and
-- its cases for those shapes count the obligations left. This tree does not do
-- either (see specs/as-built/eval-breach.md), so a rule that names itself on
-- both sides of a RAND or ROR leaves more obligations for each window an event
-- is past, and those cases are not run. One of @main@'s cases is pending: an
-- event a million windows late, which this tree stops at the frame limit
-- (legalese\/l4-ide#1227).
module LateEventScaleSpec (spec) where

import Control.DeepSeq (force)
import Control.Exception (AllocationLimitExceeded (..), evaluate, try)
import Data.Foldable (for_)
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

  -- Pending, not removed: @main@ answers this in 0.29 s. Here the walk stops
  -- with "Stack overflow: Recursion depth of 1000000 exceeded", and
  -- JL4_MAX_FRAME_DEPTH raises the limit.
  it "walks a million windows to the one the event is in" $
    pendingWith "an event 1,000,000 windows late stops at the frame limit on this tree, where main answers: legalese/l4-ide#1227 (the RestoreCurrentParty frame that each hand-off leaves)"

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

  -- A false hit is a wrong verdict. The two arguments below are made of the
  -- same operations on the same numbers in a different order, so they are
  -- different values and must not share an entry: x's window closes at 0.5, so
  -- y 1 is due at 1.5 and y 2 at 2.5, and Bob acts at 1.7, so y 1 is breached.
  -- The one that is breached is the second operand, so an entry shared with
  -- the first would give y 2 twice and no breach.
  it "keeps two arguments made of the same parts in a different order apart" $ do
    out <- evalBounded $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`y` n MEANS PARTY Bob MUST act WITHIN n"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`x` n MEANS"
      , "  PARTY Alice MUST act WITHIN 0.5"
      , "  LEST (`y` (IF n GREATER THAN 0 THEN 2 ELSE 1)"
      , "        RAND `y` (IF n GREATER THAN 0 THEN 1 ELSE 2))"
      , ""
      , "#TRACE `x` 1 AT 0 WITH"
      , "  PARTY Bob DOES act AT 1.7"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    out `shouldSatisfy` Text.isInfixOf "DEONTIC BREACHED"
    out `shouldSatisfy` Text.isInfixOf "which was at\\n    1.5"

  -- The same shape, the same operations, but the name in it denotes a
  -- different value each time: the arguments are told apart by what the name
  -- denotes, not by the name.
  it "keeps two arguments made of the same operations on different values apart" $ do
    out <- evalBounded $ Text.unlines
      [ "DECLARE Person IS ONE OF Alice, Bob"
      , "DECLARE Action IS ONE OF act"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`y` n MEANS PARTY Bob MUST act WITHIN n"
      , ""
      , "GIVEN a IS A NUMBER"
      , "      b IS A NUMBER"
      , "GIVETH A DEONTIC Person Action"
      , "`x` a b MEANS"
      , "  PARTY Alice MUST act WITHIN 0.5"
      , "  LEST (`y` (IF b GREATER THAN 0 THEN b ELSE a)"
      , "        RAND `y` (IF a GREATER THAN 0 THEN a ELSE b))"
      , ""
      , "#TRACE `x` 1 2 AT 0 WITH"
      , "  PARTY Bob DOES act AT 1.7"
      ]
    out `shouldSatisfy` Text.isInfixOf "\"success\":true"
    out `shouldSatisfy` Text.isInfixOf "DEONTIC BREACHED"
    out `shouldSatisfy` Text.isInfixOf "which was at\\n    1.5"

  -- Arguments written as a LET or a WHERE are told by what they declare and
  -- what their body names. In each pair below the first operand is the one
  -- that does not breach and the second is due at 1.5, where Bob acts at 1.7,
  -- so an entry shared by the two would give no breach.
  describe "two LETs that must not share an entry" $
    for_ keptApartLets \ (label, firstArgument, secondArgument) ->
      it ("keeps apart " <> label) $ do
        out <- evalBounded $ Text.unlines
          [ "DECLARE Person IS ONE OF Alice, Bob"
          , "DECLARE Action IS ONE OF act"
          , ""
          , "GIVEN n IS A NUMBER"
          , "GIVETH A DEONTIC Person Action"
          , "`y` n MEANS PARTY Bob MUST act WITHIN n"
          , ""
          , "GIVETH A DEONTIC Person Action"
          , "`x` MEANS"
          , "  PARTY Alice MUST act WITHIN 0.5"
          , "  LEST (`y` (" <> firstArgument <> ")"
          , "        RAND `y` (" <> secondArgument <> "))"
          , ""
          , "#TRACE `x` AT 0 WITH"
          , "  PARTY Bob DOES act AT 1.7"
          ]
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        out `shouldSatisfy` Text.isInfixOf "DEONTIC BREACHED"
        out `shouldSatisfy` Text.isInfixOf "which was at\\n    1.5"

  -- Arguments that are made of the same operations in the same order but read
  -- a different field, name a record's fields in a different order, or match a
  -- different constructor, come to different values, and are told apart by the
  -- field, the order the constructor takes its fields in, and the constructor
  -- the pattern names. In each pair the first operand does not breach and the
  -- second is due at 1.5, where Bob acts at 1.7.
  --
  -- A title that starts "(control)" is for a pair that something other than
  -- an operand's own key would tell apart. This tree shares no operand, so
  -- every pair here is told apart today; they are the checks that a later
  -- sharing (legalese/l4-ide#1227) has to keep passing.
  describe "arguments of other shapes that must not share an entry" $
    for_ keptApartOthers \ (label, declarations, firstArgument, secondArgument) ->
      it ("(control) keeps apart " <> label) $ do
        out <- evalBounded (keptApartModule declarations firstArgument secondArgument)
        out `shouldSatisfy` Text.isInfixOf "\"success\":true"
        out `shouldSatisfy` Text.isInfixOf "DEONTIC BREACHED"
        out `shouldSatisfy` Text.isInfixOf "which was at\\n    1.5"

-- | Pairs of arguments written as a LET that must not share an entry, each
-- with the one that does not breach first: two LETs that bind the same name to
-- different values, two that bind different names and name a different one in
-- the same body, and two that declare a function with different right-hand
-- sides.
keptApartLets :: [(String, Text, Text)]
keptApartLets =
  [ ("the same name bound to different values", "LET m IS 2 IN m", "LET m IS 1 IN m")
  , ("different names in the same body", "LET a IS 2 IN LET b IS 1 IN a", "LET a IS 2 IN LET b IS 1 IN b")
  , ("a function declared with different right-hand sides", "LET f k IS k + 2 IN f 0", "LET f k IS k + 1 IN f 0")
  ]

-- | Pairs of arguments of shapes other than a LET that must not share an
-- entry, with the declarations they need and the one that does not breach
-- first: a different field of one record, one record named in two orders, and
-- two patterns that name different constructors of one type.
keptApartOthers :: [(String, [Text], Text, Text)]
keptApartOthers =
  [ ( "two fields of one record"
    , ["DECLARE Pair HAS first IS A NUMBER", "                 second IS A NUMBER", "", "DECIDE p IS Pair WITH first IS 1, second IS 2"]
    , "p's second", "p's first")
  , ( "two records that name the same fields in different orders to different values"
    , [ "DECLARE Pair HAS first IS A NUMBER", "                 second IS A NUMBER", ""
      , "DECIDE p IS Pair WITH first IS 2, second IS 1"
      , "DECIDE q IS Pair WITH second IS 2, first IS 1" ]
    , "p's first", "q's first")
  , ( "two patterns that name different constructors"
    , [ "DECLARE Shape IS ONE OF", "  Circle HAS radius IS A NUMBER", "  Square HAS side IS A NUMBER", ""
      , "DECIDE sh IS Circle 2" ]
    , "CONSIDER sh\n               WHEN Circle k THEN k\n               OTHERWISE 1"
    , "CONSIDER sh\n               WHEN Square k THEN k\n               OTHERWISE 1")
  ]

-- | The module of the "must not share an entry" examples: two applications of
-- @y@ under a RAND whose second is due at 1.5, with the declarations they need.
keptApartModule :: [Text] -> Text -> Text -> Text
keptApartModule declarations firstArgument secondArgument = Text.unlines $
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF act"
  , ""
  ] <> declarations <>
  [ ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "`y` n MEANS PARTY Bob MUST act WITHIN n"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`x` MEANS"
  , "  PARTY Alice MUST act WITHIN 0.5"
  , "  LEST (`y` (" <> firstArgument <> ")"
  , "        RAND `y` (" <> secondArgument <> "))"
  , ""
  , "#TRACE `x` AT 0 WITH"
  , "  PARTY Bob DOES act AT 1.7"
  ]
