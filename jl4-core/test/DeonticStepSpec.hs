{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | The deontic step log.
--
-- Each test runs one @#TRACE@ through 'execEvalModuleWithDeonticLog' and pins
-- the EXACT step sequence the machine logged, projected onto the fields a
-- consumer reads: bearer, activation, outcome, scrutiny, the event's stamp and
-- the clock. Source ranges are not pinned (they are a line\/column pair that
-- moves when a fixture is edited).
--
-- The shapes, in order:
--
--   1. a match routed to HENCE;
--   2. an expiry routed to LEST, the revealing event not taken by the
--      expiring obligation but offered on to the LEST;
--   3. a MAY that expires, routed to LEST (or to FULFILLED when it has none);
--   4. a party mismatch and then a match;
--   5. an ROR where both sides breach at the same instant, and an RAND where
--      both do: the tie is broken by position, and the step says so;
--   6. an obligation still pending when the events run out, with and without
--      an event before it;
--   7. a prohibition violated, with a LEST and without one, and a prohibition
--      respected;
--   8. a PROVIDED that comes out false;
--   9. an action that does not match the pattern;
--  10. a record-shaped party: the key carries the bearer's rendered NAME from
--      the step where the machine had forced its fields, and not before;
--  11. a MEANS-named party that misses its deadline with no LEST: the machine
--      never forces the party, so the key has neither bearer nor name, and
--      carries the party AS WRITTEN instead;
--  12. an explicit BREACH, which is a step of its own with no norm;
--  13. an ROR whose LEFT side fulfils: the right side is never run, and the ROR
--      is Joined from the short-circuit;
--  14. a recursive continuation: the same site entered twice, activations 1
--      and 2;
--  15. the same rule twice among the operands of an RAND and an ROR: it is run
--      once, and its steps are logged once;
--
-- plus: the log-off path returns the same results as the log-on path, and a
-- directive with no regulative content logs nothing.
module DeonticStepSpec (spec) where

import qualified Data.Text as Text

import L4.API.VirtualFS (checkWithImports, emptyVFS)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.EvaluateLazy
  ( EvalDirectiveResult (..)
  , execEvalModuleWithDeonticLog
  , execEvalModuleWithEnv
  , prettyEvalDirectiveResult
  , resolveEvalConfig
  )
import L4.EvaluateLazy.DeonticStep
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Syntax (DeonticModal (..))
import L4.TracePolicy (apiDefaultPolicy)

import Test.Hspec

import ContractSource (fixedNow, module', prologue)

-- | Typecheck a one-module source and run its directives with the log on.
runLogged :: Text.Text -> IO [(EvalDirectiveResult, [DeonticStep])]
runLogged src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports emptyVFS src of
    Left errs -> do
      expectationFailure ("typecheck failed: " <> show errs)
      pure []
    Right r -> do
      (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      pure results

-- | The same, log off.
runPlain :: Text.Text -> IO [EvalDirectiveResult]
runPlain src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports emptyVFS src of
    Left errs -> do
      expectationFailure ("typecheck failed: " <> show errs)
      pure []
    Right r -> do
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      pure results

-- | What a test pins about one step.
data Row = Row
  { bearer     :: Maybe Text.Text
  , activation :: Int
  , modal      :: Maybe DeonticModal
  , outcome    :: StepOutcome
  , scrutiny   :: Scrutiny
  , stamp      :: Maybe Rational   -- ^ the event's
  , clock      :: Maybe Rational
  }
  deriving stock (Eq, Show)

row :: DeonticStep -> Row
row s = Row
  { bearer     = (.nkBearer) =<< s.dsNorm
  , activation = maybe 0 (.nkActivation) s.dsNorm
  , modal      = (.nkModal) <$> s.dsNorm
  , outcome    = s.dsOutcome
  , scrutiny   = s.dsScrutiny
  , stamp      = (.ekStamp) <$> s.dsEvent
  , clock      = s.dsClock
  }

-- | The bearer as the list writes it ('nkBearerName'): the forced value,
-- fields and all, rendered as "L4.Lts.Marking" renders a live norm's party —
-- so @Tenant OF "Alice"@, comparable by equality. Recorded only once the party
-- comparison has forced the fields; 'Nothing' before.
bearerName :: DeonticStep -> Maybe Text.Text
bearerName s = (.nkBearerName) =<< s.dsNorm

-- | The bearer as the rule WROTE it ('nkBearerSource'): the source form of the
-- @PARTY@ expression, rendered at arming without forcing anything.
bearerSource :: DeonticStep -> Maybe Text.Text
bearerSource s = (.nkBearerSource) =<< s.dsNorm

-- | Steps of the n-th directive.
stepsOf :: Int -> [(EvalDirectiveResult, [DeonticStep])] -> [DeonticStep]
stepsOf n rs = case drop n rs of
  ((_, ss) : _) -> ss
  []            -> []

spec :: Spec
spec = describe "the deontic step log" do

  describe "1. a match routed to HENCE" do
    it "logs each match, consumed, on the clock of the event" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  PARTY Alice MUST deliver WITHIN 10"
        , "  HENCE PARTY Bob MUST pay 50 WITHIN 10"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 2"
        , "  PARTY Bob DOES pay 50 AT 4"
        ])
      map row steps `shouldBe`
        [ Row (Just "Alice") 1 (Just DMust) (Matched ToHence) Consumed (Just 2) (Just 2)
        , Row (Just "Bob")   1 (Just DMust) (Matched ToHence) Consumed (Just 4) (Just 4)
        ]

  describe "2. an expiry routed to LEST" do
    it "logs the expiry with the deadline, and the revealing event is offered on to the LEST" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  PARTY Alice MUST deliver WITHIN 3"
        , "  LEST PARTY Bob MUST pay 50 WITHIN 10"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        , "  PARTY Bob DOES pay 50 AT 7"
        ])
      map row steps `shouldBe`
        [ Row (Just "Alice") 1 (Just DMust) (Expired ToLest 3) WitnessedOnly (Just 5) (Just 0)
        , Row (Just "Bob") 1 (Just DMust) PartyMismatch WitnessedOnly (Just 5) (Just 5)
        , Row (Just "Bob") 1 (Just DMust) (Matched ToHence) Consumed (Just 7) (Just 7)
        ]

  describe "3. a MAY that expires" do
    it "routes to LEST, as the machine does, and the revealing event is offered on to it" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  PARTY Alice MAY deliver WITHIN 3"
        , "  LEST PARTY Bob MUST pay 50 WITHIN 4"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map (\ r -> (r.modal, r.outcome)) (map row steps) `shouldBe`
        [ (Just DMay, Expired ToLest 3)
        , (Just DMust, PartyMismatch)
        , (Just DMust, Waiting)
        ]
    it "is fulfilled when it has no LEST: its HENCE is not entered" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  PARTY Alice MAY deliver WITHIN 3"
        , "  HENCE PARTY Bob MUST pay 50 WITHIN 4"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map (\ r -> (r.modal, r.outcome)) (map row steps) `shouldBe`
        [ (Just DMay, Expired ToLest 3) ]

  describe "4. a party mismatch and then a match" do
    it "passes the first event over, and consumes the second" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 10"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Bob DOES deliver AT 1"
        , "  PARTY Alice DOES deliver AT 2"
        ])
      map row steps `shouldBe`
        [ Row (Just "Alice") 1 (Just DMust) PartyMismatch WitnessedOnly (Just 1) (Just 1)
        , Row (Just "Alice") 1 (Just DMust) (Matched ToHence) Consumed (Just 2) (Just 2)
        ]

  describe "5. two sides that breach at the same instant" do
    it "an ROR is decided by the right side, by the tie-break" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 3)"
        , "  ROR"
        , "  (PARTY Bob MUST deliver WITHIN 3)"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map (.dsOutcome) steps `shouldSatisfy` \ os -> case os of
        [Expired ToBreach 3, Expired ToBreach 3, Joined ConnOr note] ->
          note.jnWinner == Just RightSide && note.jnTieBreak && isBreached note.jnResult
        _ -> False
    it "an RAND is decided by the left side, by the tie-break" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 3)"
        , "  RAND"
        , "  (PARTY Bob MUST deliver WITHIN 3)"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map (.dsOutcome) steps `shouldSatisfy` \ os -> case os of
        [Expired ToBreach 3, Expired ToBreach 3, Joined ConnAnd note] ->
          note.jnWinner == Just LeftSide && note.jnTieBreak && isBreached note.jnResult
        _ -> False

  describe "5a. two sides that breach at different instants" do
    -- The side that fixes the instant decides it, whichever side it is written
    -- on, so a rule that went by position would fail one of these four: an
    -- ROR is lost at the later instant and a RAND at the earlier.
    it "an ROR whose later side is the right one is decided by the right side" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 3)"
        , "  ROR"
        , "  (PARTY Bob MUST deliver WITHIN 4)"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map (.dsOutcome) steps `shouldSatisfy` \ os -> case os of
        [Expired ToBreach 3, Expired ToBreach 4, Joined ConnOr note] ->
          note.jnWinner == Just RightSide && not note.jnTieBreak && namesParty "Bob" note.jnResult
        _ -> False
    it "an ROR whose later side is the left one is decided by the left side" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 4)"
        , "  ROR"
        , "  (PARTY Bob MUST deliver WITHIN 3)"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map (.dsOutcome) steps `shouldSatisfy` \ os -> case os of
        [Expired ToBreach 4, Expired ToBreach 3, Joined ConnOr note] ->
          note.jnWinner == Just LeftSide && not note.jnTieBreak && namesParty "Alice" note.jnResult
        _ -> False
    it "a RAND whose earlier side is the left one is decided by the left side" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 3)"
        , "  RAND"
        , "  (PARTY Bob MUST deliver WITHIN 4)"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map (.dsOutcome) steps `shouldSatisfy` \ os -> case os of
        [Expired ToBreach 3, Expired ToBreach 4, Joined ConnAnd note] ->
          note.jnWinner == Just LeftSide && not note.jnTieBreak && namesParty "Alice" note.jnResult
        _ -> False
    it "a RAND whose earlier side is the right one is decided by the right side" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 4)"
        , "  RAND"
        , "  (PARTY Bob MUST deliver WITHIN 3)"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map (.dsOutcome) steps `shouldSatisfy` \ os -> case os of
        [Expired ToBreach 4, Expired ToBreach 3, Joined ConnAnd note] ->
          note.jnWinner == Just RightSide && not note.jnTieBreak && namesParty "Bob" note.jnResult
        _ -> False

  describe "6. an obligation still pending when the events run out" do
    it "with no event, logs Waiting with no clock: the time is still a thunk" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 10" ]
        [ "#TRACE c AT 0 WITH" ])
      map row steps `shouldBe`
        [ Row (Just "Alice") 1 (Just DMust) Waiting NoEvent Nothing Nothing ]
    it "knows a party written as a constructor that takes nothing from the start, and keeps no written form of it" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 10" ]
        [ "#TRACE c AT 0 WITH" ])
      map (\ s -> ((row s).bearer, bearerName s, bearerSource s)) steps `shouldBe`
        [ (Just "Alice", Just "Alice", Nothing) ]
    it "after an event, logs Waiting on the clock of the last event" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 10" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Bob DOES deliver AT 4"
        ])
      map row steps `shouldBe`
        [ Row (Just "Alice") 1 (Just DMust) PartyMismatch WitnessedOnly (Just 4) (Just 4)
        , Row (Just "Alice") 1 (Just DMust) Waiting NoEvent Nothing (Just 4)
        ]

  describe "7. a prohibition" do
    it "violated, with a LEST, routes to the LEST" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  PARTY Alice SHANT deliver WITHIN 5"
        , "  LEST PARTY Bob MUST pay 5 WITHIN 5"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 2"
        ])
      map (\ r -> (r.modal, r.outcome, r.scrutiny)) (map row steps) `shouldBe`
        [ (Just DMustNot, Matched ToLest, Consumed)
        , (Just DMust, Waiting, NoEvent)
        ]
    it "violated, with no LEST, is a breach at once" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS PARTY Alice SHANT deliver WITHIN 5" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 2"
        ])
      map row steps `shouldBe`
        [ Row (Just "Alice") 1 (Just DMustNot) (Matched ToBreach) Consumed (Just 2) (Just 2) ]
    it "respected, routes to HENCE when the deadline passes" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS PARTY Alice SHANT deliver WITHIN 5" ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 6"
        ])
      map row steps `shouldBe`
        [ Row (Just "Alice") 1 (Just DMustNot) (Expired ToHence 5) WitnessedOnly (Just 6) (Just 0) ]

  describe "8. a PROVIDED that comes out false" do
    it "logs GuardFailed and passes the event over" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS PARTY Alice MUST pay n PROVIDED n > 10 WITHIN 10" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES pay 5 AT 1"
        ])
      map (\ r -> (r.outcome, r.scrutiny)) (map row steps) `shouldBe`
        [ (GuardFailed, WitnessedOnly)
        , (Waiting, NoEvent)
        ]

  describe "9. an action that does not match" do
    it "logs ActionMismatch and passes the event over" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 10" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES pay 5 AT 1"
        ])
      map (\ r -> (r.outcome, r.scrutiny, r.stamp)) (map row steps) `shouldBe`
        [ (ActionMismatch, WitnessedOnly, Just 1)
        , (Waiting, NoEvent, Nothing)
        ]

  describe "10. a record-shaped party" do
    it "knows the bearer's name from the step where its fields were forced" do
      steps <- stepsOf 0 <$> runLogged (Text.unlines
        [ "DECLARE Person IS ONE OF Tenant HAS name IS A STRING"
        , "DECLARE Action IS ONE OF deliver"
        , ""
        , "GIVETH DEONTIC Person Action"
        , "c MEANS PARTY Tenant \"Alice\" MUST deliver WITHIN 10"
        , ""
        , "#TRACE c AT 0 WITH"
        , "  PARTY Tenant \"Bob\" DOES deliver AT 1"
        , "  PARTY Tenant \"Alice\" DOES deliver AT 2"
        ])
      map bearerName steps `shouldBe`
        [ Just "Tenant OF \"Alice\""
        , Just "Tenant OF \"Alice\""
        ]

  describe "11. a MEANS-named party that misses its deadline with no LEST" do
    it "carries the party as written, because the machine never forced it" do
      steps <- stepsOf 0 <$> runLogged (Text.unlines $ prologue <>
        [ "alice MEANS Alice"
        , ""
        , "GIVETH DEONTIC Person Action"
        , "c MEANS PARTY alice MUST deliver WITHIN 3"
        , ""
        , "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map (\ s -> (row s).bearer) steps `shouldBe` [Nothing]
      map bearerSource steps `shouldBe` [Just "alice"]

  describe "12. an explicit BREACH" do
    it "is a step of its own, with no norm, no clock and no event" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  PARTY Alice MUST deliver WITHIN 3"
        , "  LEST BREACH BY Bob BECAUSE \"too late\""
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map (.dsOutcome) steps `shouldSatisfy` \ os -> case os of
        [Expired ToLest 3, Breached _] -> True
        _ -> False
      case reverse steps of
        (s : _) -> (s.dsNorm, s.dsClock, s.dsEvent, s.dsScrutiny) `shouldBe` (Nothing, Nothing, Nothing, NoEvent)
        []      -> expectationFailure "no steps"

  describe "13. an ROR whose left side fulfils" do
    it "never runs the right side: Matched, then Joined from the short-circuit" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 3)"
        , "  ROR"
        , "  (PARTY Bob MUST deliver WITHIN 3)"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 1"
        ])
      map (.dsOutcome) steps `shouldSatisfy` \ os -> case os of
        [Matched ToHence, Joined ConnOr note] ->
          note.jnResult == JoinFulfilled && note.jnWinner == Just LeftSide && not note.jnTieBreak
        _ -> False

  describe "14. a recursive continuation" do
    it "enters the same site twice, and the key says which entry" do
      steps <- stepsOf 0 <$> runLogged (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 5 HENCE c" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 1"
        , "  PARTY Alice DOES deliver AT 2"
        ])
      map (\ r -> (r.activation, r.outcome)) (map row steps) `shouldBe`
        [ (1, Matched ToHence)
        , (2, Matched ToHence)
        , (3, Waiting)
        ]

  describe "15. the same rule twice among the operands" do
    it "logs its steps once, though its obligation stands twice" do
      -- the second `a` is answered from the machine's memo and not run again
      rs <- runLogged (module'
        [ "a MEANS PARTY Alice MUST deliver WITHIN 10"
        , ""
        , "GIVETH DEONTIC Person Action"
        , "b MEANS PARTY Bob MUST deliver WITHIN 10"
        , ""
        , "GIVETH DEONTIC Person Action"
        , "d MEANS PARTY Bob MUST pay 5 WITHIN 10"
        ]
        [ "#TRACE ((a RAND b) ROR (a ROR d)) AT 0 WITH"
        , "  WAITUNTIL 3"
        ])
      [ r.bearer | r <- map row (stepsOf 0 rs), r.outcome == Waiting ]
        `shouldBe` [Just "Alice", Just "Bob", Just "Bob"]
      map (Text.count "PARTY Alice" . prettyEvalDirectiveResult . fst) rs `shouldBe` [2]

  describe "the log is optional" do
    it "gives the same result with the log off as on" do
      let src = module'
            [ "c MEANS"
            , "  PARTY Alice MUST deliver WITHIN 3"
            , "  HENCE PARTY Bob MUST pay 50 WITHIN 10"
            , "  LEST BREACH BY Alice"
            ]
            [ "#TRACE c AT 0 WITH"
            , "  PARTY Alice DOES deliver AT 2"
            , ""
            , "#TRACE c AT 0 WITH"
            , "  WAITUNTIL 5"
            ]
      logged <- runLogged src
      plain <- runPlain src
      map (prettyEvalDirectiveResult . fst) logged `shouldBe` map prettyEvalDirectiveResult plain
    it "logs nothing for a directive with no regulative content" do
      logged <- runLogged (Text.unlines ["#EVAL 1 PLUS 1"])
      concatMap snd logged `shouldBe` []

isBreached :: JoinResult -> Bool
isBreached = \ case
  JoinBreached _ -> True
  _              -> False

-- | A breach whose summary names exactly this one party.
namesParty :: Text.Text -> JoinResult -> Bool
namesParty party = \ case
  JoinBreached b -> [ p | MissedSummary (Just p) _ _ <- b.bsFailures ] == [party]
  _              -> False
