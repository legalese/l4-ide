{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | The list: a position of a @#TRACE@ in plain words.
--
-- The cases:
--
--   1. where the contract stands: in progress, fulfilled, breached;
--   2. what is owed now, and what the list says of an act whose value is the
--      party's to choose;
--   3. what would discharge it, breach it and move things along;
--   4. the next deadline, and an obligation whose deadline the list could not
--      confirm, named and not left out;
--   5. a trace the file does not hold: a rule at its outset;
--   6. the step log, in words;
--   7. the JSON: its keys, and that the steps come only when asked for;
--   8. nothing the list prints names a Haskell constructor;
--   9. a compound of breaches is the one breach the evaluator reduces it to;
--  10. the clock is the machine's, not the largest stamp;
--  11. each modal in its own words: a permission is open, a prohibition is
--      in force, and a violated prohibition is a violation;
--  12. the clock when no literal gives it: a start or a last event written as
--      a name.
module LtsListSpec (spec) where

import Control.Monad (foldM, forM_)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (toList)
import Data.Maybe (listToMaybe)
import qualified Data.Text as Text

import L4.Lts.Ahead (Ahead (..))
import L4.Lts.List
import L4.Lts.WhatIf (Rig (..), Trace (..))

import Test.Hspec

import ContractSource (module', prologue)
import LtsTestSupport (loadTraces)

-- | The list's report for each of the module's traces, in order.
reportsOf :: Text.Text -> IO [TraceReport]
reportsOf = reportsAhead 0

-- | ... and what it finds over so many situations further ahead.
reportsAhead :: Int -> Text.Text -> IO [TraceReport]
reportsAhead ahead src = do
  (rig, traces) <- loadTraces src
  mapM (\ tr -> reportOf ahead rig tr >>= maybe (fail "a trace produced no result") pure) traces

-- | The list of the n-th trace, as text, with or without the step log.
textAt :: Bool -> Int -> Text.Text -> IO Text.Text
textAt withSteps n src = do
  reports <- reportsOf src
  case drop n reports of
    (r : _) -> pure (renderReport withSteps r)
    []      -> fail "no such trace"

-- | Is this fragment somewhere in the text?
has :: Text.Text -> Text.Text -> Bool
has needle = Text.isInfixOf needle

-- The contract most cases read.
rent :: [Text.Text]
rent =
  [ "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  HENCE PARTY Bob MUST pay 50 WITHIN 4"
  ]

spec :: Spec
spec = describe "the list" do

  -- What is said of every way forward has to hold for the ways not tried: an
  -- act at another moment, or with another value. "always breached" is claimed
  -- where it does, and no more than "none was found" where it may not.
  describe "0. what a contract can still come to" do
    let aheadOf contract events = do
          reports <- reportsAhead 40 (module' contract ("#TRACE c AT 0 WITH" : events))
          case reports of
            [r] | Just a <- r.rpAhead -> pure a
            _ -> fail "nothing was looked at"
        doomed a = toList <$> a.ahDoomed
        fulfilled a = length <$> a.ahFulfilled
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

  describe "1. where the contract stands" do
    it "is in progress while something is owed" do
      txt <- textAt False 0 (module' rent [ "#TRACE c AT 0 WITH" ])
      txt `shouldSatisfy` has "Standing: in progress."
    it "is FULFILLED when nothing more is owed, and says no more is owed" do
      txt <- textAt False 0 (module' rent
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 1"
        , "  PARTY Bob DOES pay 50 AT 2"
        ])
      txt `shouldSatisfy` has "Standing: FULFILLED — nothing more is owed."
      txt `shouldNotSatisfy` has "Owed now"
    it "is BREACHED when it is, with who and what they missed" do
      txt <- textAt False 0 (module' rent
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      txt `shouldSatisfy` has "Standing: BREACHED — Alice is in breach: MUST deliver was due by 3; the clock reached 5 without it."

  describe "2. what is owed now" do
    it "says who, what, and by when, on the contract clock" do
      txt <- textAt False 0 (module' rent
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 2"
        ])
      txt `shouldSatisfy` has "Owed now:"
      txt `shouldSatisfy` has "Bob MUST pay OF 50 — due by 6 (4 from now)"
    it "says a permission with no deadline has none" do
      txt <- textAt False 0 (module'
        [ "c MEANS PARTY Alice MAY deliver" ]
        [ "#TRACE c AT 0 WITH" ])
      txt `shouldSatisfy` has "Alice MAY deliver — no deadline"
    it "says the act is the party's to choose when the rule binds it" do
      txt <- textAt False 0 (module'
        [ "c MEANS PARTY Alice MUST pay n WITHIN 3" ]
        [ "#TRACE c AT 0 WITH" ])
      txt `shouldSatisfy` has "this obligation's pattern matches any `n`: the rule binds it and does not test it"
      txt `shouldSatisfy` has "the verdict above is one act's, not the set's: `n` = 0 was replayed, and another member may end elsewhere"

  describe "3. what would happen" do
    it "lists the act that discharges, the tick that breaches, and the act that moves on" do
      txt <- textAt False 0 (module' rent [ "#TRACE c AT 0 WITH" ])
      txt `shouldSatisfy` has "What would put someone in breach:"
      txt `shouldSatisfy` has "nothing happens by 3 (the clock reaches 4) → Alice is in breach: MUST deliver was due by 3; the clock reached 4 without it"
      txt `shouldSatisfy` has "What would move things along (neither ends nor breaches it):"
      txt `shouldSatisfy` has "Alice does deliver now (at 0) → then:"
    it "lists an act the contract would pass over, with the machine's reason" do
      txt <- textAt False 0 (module'
        [ "c MEANS PARTY Alice MUST pay 5 PROVIDED 1 > 2 WITHIN 3" ]
        [ "#TRACE c AT 0 WITH" ])
      txt `shouldSatisfy` has "What the contract would pass over (nothing changes):"
      txt `shouldSatisfy` has "its condition (PROVIDED) does not hold"

  describe "4. the next deadline" do
    it "is the soonest the machine confirmed, and whose it is" do
      txt <- textAt False 0 (module' rent [ "#TRACE c AT 0 WITH" ])
      txt `shouldSatisfy` has "Next deadline: 3 (Alice: deliver)"
    it "is worked out of a WITHIN that is a name or a sum" do
      txt <- textAt False 0 (Text.unlines $ prologue <>
        [ "GIVETH DEONTIC Person Action"
        , "c MEANS PARTY Alice MUST deliver WITHIN period PLUS 1"
        , "period MEANS 7"
        , "#TRACE c AT 2 WITH"
        ])
      txt `shouldSatisfy` has "Alice MUST deliver — due by 10 (8 from now)"
      txt `shouldSatisfy` has "Next deadline: 10 (Alice: deliver)"
    it "names an obligation whose deadline could not be confirmed, and does not leave it out" do
      txt <- textAt False 0 (Text.unlines $ prologue <>
        [ "GIVETH DEONTIC Person Action"
        , "c MEANS PARTY Alice MUST deliver WITHIN period"
        , "ASSUME period IS A NUMBER"
        , "#TRACE c AT 0 WITH"
        ])
      txt `shouldSatisfy` has "Next deadline: not known here — Alice: deliver has a deadline this list could not work out"
      txt `shouldSatisfy` has "What could not be tried:"

  describe "5. a rule at its outset" do
    it "is a trace with no events, at 0" do
      (rig, _) <- loadTraces (module' rent [])
      case freshTrace rig.rigEntityInfo rig.rigModule "c" of
        Right (_, tr) -> do
          tr.trEvents `shouldBe` []
        Left why -> expectationFailure (Text.unpack why)
    it "is refused, in words, for a name that is no rule" do
      (rig, _) <- loadTraces (module' rent [])
      case freshTrace rig.rigEntityInfo rig.rigModule "nothing" of
        Left why -> why `shouldSatisfy` has "no rule named `nothing` that takes no inputs"
        Right _  -> expectationFailure "expected a refusal"

  describe "6. the step log" do
    it "says what the contract did with each event, in order" do
      txt <- textAt True 0 (module' rent
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Bob DOES deliver AT 1"
        , "  PARTY Alice DOES deliver AT 2"
        ])
      txt `shouldSatisfy` has "Steps, in order:"
      txt `shouldSatisfy` has "at 1: Bob does deliver at 1; Alice MUST — not this party's event; passed over"
      txt `shouldSatisfy` has "at 2: Alice does deliver at 2; Alice MUST — done; on to what follows"
    it "puts the clock into words when the event is the machine's own tick" do
      txt <- textAt True 0 (module' rent
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      txt `shouldSatisfy` has "the clock runs to 5 with nothing happening"
      txt `shouldSatisfy` has "deadline 3 passed without the act; that is a breach"
    it "is left out unless asked for" do
      txt <- textAt False 0 (module' rent
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 2"
        ])
      txt `shouldNotSatisfy` has "Steps, in order:"

  describe "7. the JSON" do
    it "has the keys a program reads, and the steps only when asked for" do
      reports <- reportsOf (module' rent
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 2"
        ])
      case reports of
        [r] -> do
          let plain = reportJson False r
              full  = reportJson True r
              keys v = case v of
                Aeson.Object o -> map Key.toText (KeyMap.keys o)
                _ -> []
          ["format", "contract", "standing", "owed", "discharging", "breaching", "advancing", "nextDeadline"]
            `shouldSatisfy` all (`elem` keys plain)
          keys plain `shouldNotSatisfy` elem "steps"
          keys full `shouldSatisfy` elem "steps"
          (case plain of Aeson.Object o -> KeyMap.lookup "format" o; _ -> Nothing) `shouldBe` Just (Aeson.Number 1)
        other -> expectationFailure ("expected one report, got " <> show (length other))
    it "writes, on every breach, the failures it names and which is the anchor" do
      reports <- reportsOf (module' rent
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      case reports of
        [r] -> do
          let v = reportJson True r
          fmap arrayLength (path ["standing", "breach", "names"] v) `shouldBe` Just 1
          path ["standing", "breach", "anchor"] v `shouldBe` Just (Aeson.Number 0)
          (path ["standing", "breach", "names"] v >>= firstOf >>= lookupKey "party")
            `shouldBe` Just (Aeson.String "Alice")
        other -> expectationFailure ("expected one report, got " <> show (length other))
    it "writes the same on the step that declared a breach" do
      reports <- reportsOf (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 3 LEST BREACH BY Alice BECAUSE \"late\"" ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      case reports of
        [r] -> do
          let v = reportJson True r
              breachSteps =
                [ o | Just (Aeson.Array ss) <- [lookupKey "steps" v], s <- toList ss
                , Just o <- [lookupKey "outcome" s]
                , lookupKey "what" o == Just (Aeson.String "breached") ]
          length breachSteps `shouldBe` 1
          forM_ breachSteps \ o -> do
            fmap arrayLength (lookupKey "names" o) `shouldBe` Just 1
            lookupKey "anchor" o `shouldBe` Just (Aeson.Number 0)
          (path ["standing", "breach", "names"] v >>= firstOf >>= lookupKey "reason")
            `shouldBe` Just (Aeson.String "\"late\"")
        other -> expectationFailure ("expected one report, got " <> show (length other))

  describe "9. every alternative of an ROR breached" do
    -- The evaluator reduces a pair of breaches of any kind to one: for an ROR
    -- the one that failed later, and the right one when they failed together (a
    -- declared breach in a run takes the instant of the hand-off that reached
    -- it, here the deadline of its rule). The list shows that breach and does
    -- not say the contract stands.
    let eitherLest =
          [ "c MEANS"
          , "  (PARTY Alice MUST deliver WITHIN 7 LEST BREACH BY Alice BECAUSE \"no delivery\")"
          , "  ROR"
          , "  (PARTY Bob MUST pay 5 WITHIN 10 LEST BREACH BY Bob BECAUSE \"no payment\")"
          ]
    it "is not in progress, and the contract does not stand" do
      txt <- textAt False 0 (module' eitherLest
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 8"
        , "  WAITUNTIL 11"
        ])
      txt `shouldNotSatisfy` has "Standing: in progress."
      txt `shouldNotSatisfy` has "the contract stands"
      txt `shouldSatisfy` has "Standing: BREACHED"
      txt `shouldNotSatisfy` has "every alternative is breached"
    it "names the breach the evaluator reduced the pair to: the one that failed later, here the right-hand one" do
      txt <- textAt False 0 (module' eitherLest
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 8"
        , "  WAITUNTIL 11"
        ])
      txt `shouldSatisfy` has "Bob is in breach"
      txt `shouldSatisfy` has "no payment"
      txt `shouldNotSatisfy` has "no delivery"
    it "puts the tick that leaves every alternative breached with the breaches, not with what moves things along" do
      txt <- textAt False 0 (module' eitherLest
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 8"
        ])
      txt `shouldSatisfy` has "What would put someone in breach:"
      txt `shouldSatisfy` has "nothing happens by 10"
    it "still says the contract stands while one alternative is live" do
      txt <- textAt False 0 (module' eitherLest
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 8"
        ])
      txt `shouldSatisfy` has "Standing: in progress."
      txt `shouldSatisfy` has "this alternative was lost; the contract stands"

    -- a pair that is reduced to one breach is one lost alternative beside a
    -- live one, and the whole of an RAND's answer when it is one of its parts
    let lostPair =
          [ "  ((PARTY Alice MUST deliver WITHIN 7 LEST BREACH BY Alice BECAUSE \"no delivery\")"
          , "   ROR"
          , "   (PARTY Bob MUST pay 5 WITHIN 10 LEST BREACH BY Bob BECAUSE \"no payment\"))"
          ]
        live = [ "  (PARTY Alice MUST pay 9 WITHIN 20)" ]
    it "is one lost alternative, not every alternative breached, beside a live one" do
      forM_ [ [ "c MEANS" ] <> live <> [ "  ROR" ] <> lostPair
            , [ "c MEANS" ] <> lostPair <> [ "  ROR" ] <> live ] \ contract -> do
        txt <- textAt False 0 (module' contract
          [ "#TRACE c AT 0 WITH"
          , "  WAITUNTIL 11"
          ])
        -- what stands now: the standing and what is owed. (A tick past the live
        -- alternative's deadline would leave both lost, and is listed so.)
        let now = fst (Text.breakOn "What would" txt)
        now `shouldSatisfy` has "Standing: in progress."
        now `shouldNotSatisfy` has "every alternative is breached"
        now `shouldSatisfy` has "Alice MUST pay OF 9 — due by 20 (9 from now)"
        length (Text.splitOn "no longer available (this alternative was lost; the contract stands)" now) `shouldBe` 2
    it "is not offered as a breach when a tick leaves it beside a live alternative" do
      txt <- textAt False 0 (module' ([ "c MEANS" ] <> live <> [ "  ROR" ] <> lostPair)
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 8"
        ])
      -- the tick past the lost pair's last deadline moves things along: the pair
      -- is lost, and the live alternative stands
      let items = takeWhile (not . Text.null . Text.strip) (dropWhile (not . has "nothing happens by 10") (Text.lines txt))
      items `shouldSatisfy` (not . null)
      Text.unlines items `shouldNotSatisfy` has "every alternative is breached"
      Text.unlines items `shouldSatisfy` has "no longer available"
    it "is the whole of an RAND's answer when it is one of the RAND's parts: the RAND cannot be met" do
      txt <- textAt False 0 (module' ([ "c MEANS" ] <> lostPair <> [ "  RAND" ] <> live)
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 11"
        ])
      txt `shouldNotSatisfy` has "Standing: in progress."
      txt `shouldSatisfy` has "Standing: BREACHED — Bob is in breach"
      -- nothing is offered: no act or tick changes it
      txt `shouldNotSatisfy` has "What would"
    it "is worded in the step log as the breach it reduced to, decided by the one that failed later" do
      txt <- textAt True 0 (module' eitherLest
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 8"
        , "  WAITUNTIL 11"
        ])
      txt `shouldNotSatisfy` has "still open"
      txt `shouldSatisfy` has "either part: breached by Bob (decided by the second part)"
      txt `shouldNotSatisfy` has "tie-break"
    it "is worded in the step log as kept as two parts, not as still open, while neither part can be reduced" do
      txt <- textAt True 0 (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 7)"
        , "  ROR"
        , "  (PARTY Bob MUST pay 5 WITHIN 10)"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 3"
        ])
      txt `shouldNotSatisfy` has "still open"
      txt `shouldSatisfy` has "kept as two parts, not combined into one"

  describe "10. the clock" do
    it "is the stamp of the last event as written, as the machine counts from it" do
      txt <- textAt False 0 (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 7" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Bob DOES deliver AT 5"
        , "  PARTY Bob DOES deliver AT 3"
        ])
      txt `shouldSatisfy` has "the clock stands at 3"
      txt `shouldSatisfy` has "Alice MUST deliver — due by 7 (4 from now)"
      txt `shouldSatisfy` has "Next deadline: 7 (Alice: deliver)"

  describe "12. the clock when no literal gives it" do
    it "is the stamp of the last event, when that is written as a name and the contract is closed" do
      txt <- textAt False 0 (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 10" ]
        [ "start MEANS 5"
        , "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 1"
        , "  PARTY Alice DOES deliver AT start"
        ])
      txt `shouldSatisfy` has "Standing: FULFILLED"
      txt `shouldSatisfy` has "the clock stands at 5"
    it "is the start the evaluator reads, when there is no event and the start is written as a name" do
      txt <- textAt False 0 (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 7)"
        , "  RAND"
        , "  (PARTY Bob MUST pay 5 WITHIN 1 LEST PARTY Bob MUST deliver WITHIN 100)"
        ]
        [ "start MEANS 5"
        , "#TRACE c AT start WITH"
        ])
      txt `shouldSatisfy` has "the clock stands at 5"
      txt `shouldSatisfy` has "Alice MUST deliver — due by 12 (7 from now)"
      txt `shouldSatisfy` has "Bob MUST pay OF 5 — due by 6 (1 from now)"
      txt `shouldSatisfy` has "Next deadline: 6 (Bob: pay OF 5)"

  describe "11. each modal in its own words" do
    it "says a permission is open until its deadline, not due" do
      txt <- textAt False 0 (module'
        [ "c MEANS PARTY Alice MAY deliver WITHIN 5" ]
        [ "#TRACE c AT 0 WITH" ])
      txt `shouldSatisfy` has "Alice MAY deliver — open until 5 (5 from now)"
      txt `shouldNotSatisfy` has "due by"
    it "says a prohibition is in force until its deadline, not due" do
      txt <- textAt False 0 (module'
        [ "c MEANS PARTY Alice SHANT deliver WITHIN 5" ]
        [ "#TRACE c AT 0 WITH" ])
      txt `shouldSatisfy` has "Alice SHANT deliver — in force until 5 (5 from now)"
      txt `shouldNotSatisfy` has "due by"
    it "still says an obligation is due by its deadline" do
      txt <- textAt False 0 (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 5" ]
        [ "#TRACE c AT 0 WITH" ])
      txt `shouldSatisfy` has "Alice MUST deliver — due by 5 (5 from now)"
    it "does not call an obligation with no deadline untried" do
      txt <- textAt False 0 (module'
        [ "c MEANS PARTY Alice MUST deliver" ]
        [ "#TRACE c AT 0 WITH" ])
      txt `shouldNotSatisfy` has "What could not be tried:"
      txt `shouldNotSatisfy` has "time runs out"
    it "calls a violated prohibition a violation, not a missed duty" do
      txt <- textAt False 0 (module'
        [ "c MEANS PARTY Alice SHANT deliver WITHIN 5" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 2"
        ])
      txt `shouldSatisfy` has "Standing: BREACHED — Alice is in breach: did what MUST NOT be done — deliver, at 2"
      txt `shouldNotSatisfy` has "was due by"
      txt `shouldNotSatisfy` has "happened instead"

  describe "8. what a reader of the text must not see" do
    it "names no Haskell constructor" do
      txts <- mapM (\ n -> textAt True n (module' rent
        [ "#TRACE c AT 0 WITH"
        , "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 2"
        , "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])) [0, 1, 2]
      let txt = Text.intercalate "\n" txts
          hits = [ n | n <- constructors, n `Text.isInfixOf` txt ]
      hits `shouldBe` []

-- | A key of a JSON object.
lookupKey :: Text.Text -> Aeson.Value -> Maybe Aeson.Value
lookupKey k = \ case
  Aeson.Object o -> KeyMap.lookup (Key.fromText k) o
  _ -> Nothing

-- | A chain of keys.
path :: [Text.Text] -> Aeson.Value -> Maybe Aeson.Value
path ks v = foldM (flip lookupKey) v ks

arrayLength :: Aeson.Value -> Int
arrayLength = \ case
  Aeson.Array a -> length a
  _ -> -1

firstOf :: Aeson.Value -> Maybe Aeson.Value
firstOf = \ case
  Aeson.Array a -> listToMaybe (toList a)
  _ -> Nothing

-- | Names a reader must never see, from every type the list renders. If a
-- constructor is added to one of them, add it here.
constructors :: [Text.Text]
constructors =
  [ "Waiting", "PartyMismatch", "ActionMismatch", "GuardFailed", "Matched", "Expired", "Breached", "Joined"
  , "ToHence", "ToLest", "ToBreach"
  , "Created", "InEffect", "Violated", "Lapsed"
  , "Discharging", "Breaching", "Advancing", "PassedOver", "Untried"
  , "GuardFalse", "WrongAct", "WrongParty", "NoTaker"
  , "ValObligation", "ValBreached", "ValFulfilled", "ValROp"
  , "DeadlineMissed", "ExplicitBreach", "MkBlame", "MkBlameEntry", "KnownParty", "UnforcedParty"
  , "UnforcedDeadline", "NoDeadline", "Remaining"
  , "neverMatches", "NEVERMATCHES"
  ]
