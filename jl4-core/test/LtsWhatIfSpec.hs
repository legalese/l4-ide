{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | The what-if: the enabled set and its discharging \/ breaching partition,
-- in the replay form.
--
-- The cases:
--
--   1. the candidates of a position: each obligation's own act, and a tick
--      past each distinct deadline;
--   2. the tick that reveals ONE deadline and not the next ('tickPast');
--   3. the partition: what discharges, what breaches, what moves things on;
--   4. a tick is held to the machine: one that reveals no expiry is Untried;
--   5. an act the contract passes over, and the reason the machine's own step
--      gave;
--   6. a deadline written as a name is listed, not dropped, and not guessed;
--   7. an action that binds a value: the set, the witness, and what a passed-
--      over witness establishes;
--   8. the refusals: a rule that names no contract, an ambiguous name;
--   9. the replay appends to the trace as written and reads what came back;
--  10. a candidate under @RAND@ or @ROR@ is credited only with what it caused;
--  11. a trace whose events are written out of order is read as the machine
--      reads it: from the last event as written;
--  12. an obligation with no deadline has no tick to try;
--  13. a tick that leaves an @ROR@ of breaches the evaluator does not reduce;
--  14. a tick is confirmed only by the expiry of the obligations it was computed for;
--  15. an act is held to the step of the obligation it was built for, which one
--      rule used for two obligations writes at one place;
--  16. an act that names an input of the rule is tried with the input's value.
module LtsWhatIfSpec (spec) where

import Control.Monad (forM_)
import qualified Data.Text as Text

import L4.EvaluateLazy.DeonticStep (Branch (..), DeonticStep (..), EventKey (..), NormKey (..), Scrutiny (..), StepOutcome (..))
import L4.Lts.Marking
import L4.Lts.WhatIf
import L4.Print (prettyLayout)
import L4.Syntax (DeonticModal (..), getOriginal)

import Test.Hspec

import ContractSource (module', prologue)
import LtsTestSupport (loadTraces)

-- | The enabled set of the n-th trace.
enabledAt :: Int -> Text.Text -> IO EnabledSet
enabledAt n src = do
  (rig, traces) <- loadTraces src
  case drop n traces of
    (tr : _) -> enabledSet rig tr >>= maybe (fail "the trace produced no result") pure
    []       -> fail "no such trace"

-- | A verdict in a form a test can compare.
data V = D | B (Maybe Text.Text) | A | P PassOver | U
  deriving stock (Eq, Show)

verdictV :: Verdict -> V
verdictV = \ case
  Discharging -> D
  Breaching b -> B b.blParty
  Advancing _ -> A
  PassedOver r -> P r
  Untried _ -> U

-- | What each candidate was, and what the machine said of it.
outcomes :: EnabledSet -> [(Text.Text, V)]
outcomes es = [ (kindText o.ocCandidate.cdKind, verdictV o.ocVerdict) | o <- es.esOutcomes ]
  where
    kindText = \ case
      ActBy n -> "act " <> n.lnAction
      TickPast d _ -> "tick past " <> Text.pack (show (fromRational d :: Double))
      NoTick n -> "no tick for " <> n.lnAction

spec :: Spec
spec = describe "the what-if" do

  describe "1. the candidates of a position" do
    it "are each obligation's own act and a tick past each distinct deadline" do
      es <- enabledAt 0 (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 3 HENCE PARTY Bob MUST pay 5 WITHIN 4" ]
        [ "#TRACE c AT 0 WITH" ])
      outcomes es `shouldBe`
        [ ("act deliver", A)
        , ("tick past 3.0", B (Just "Alice"))
        ]

  describe "2. the tick" do
    it "is one unit past the deadline, so that it reveals that deadline and no later one" do
      tickPast [3, 4] 3 `shouldBe` 4
      tickPast [3, 4] 4 `shouldBe` 5
    it "goes half-way only when the next deadline is less than a unit away" do
      tickPast [3, 3.5] 3 `shouldBe` 3.25

  describe "3. the partition" do
    it "puts what ends the contract fulfilled, what breaches it, and what moves on in their own places" do
      es <- enabledAt 0 (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 3 HENCE FULFILLED" ]
        [ "#TRACE c AT 0 WITH" ])
      length (discharging es) `shouldBe` 1
      length (breaching es) `shouldBe` 1
      length (advancing es) `shouldBe` 0
      length (passedOver es) `shouldBe` 0
      length (untried es) `shouldBe` 0
    it "reads a LEST that is another obligation as moving on, not as a breach" do
      es <- enabledAt 0 (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 3 LEST PARTY Bob MUST pay 5 WITHIN 4" ]
        [ "#TRACE c AT 0 WITH" ])
      map snd (outcomes es) `shouldBe` [D, A]

  describe "4. a tick is held to the machine" do
    it "is Untried when it revealed no expiry" do
      es <- enabledAt 0 (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 3" ]
        [ "#TRACE c AT 0 WITH" ])
      case [ o | o <- es.esOutcomes, TickPast _ _ <- [o.ocCandidate.cdKind] ] of
        (o : _) -> do
          -- a tick that reaches only the deadline reveals nothing
          let early = confirmTick o.ocCandidate.cdKind (Tick 3) [] (Advancing [])
          early `shouldSatisfy` \ case { Untried _ -> True; _ -> False }
          -- the same tick is accepted when the steps show the expiry
          let steps = [ s | s <- o.ocSteps, case s.dsOutcome of { Expired _ _ -> True; _ -> False } ]
          confirmTick o.ocCandidate.cdKind (Tick 4) steps (Advancing []) `shouldBe` Advancing []
        [] -> expectationFailure "no tick candidate"

  describe "5. an act the contract passes over" do
    it "is PassedOver, with the machine's own reason: the guard was false" do
      es <- enabledAt 0 (module'
        [ "c MEANS PARTY Alice MUST pay 5 PROVIDED 1 > 2 WITHIN 3" ]
        [ "#TRACE c AT 0 WITH" ])
      [ (k, v) | (k, v) <- outcomes es, k /= "tick past 3.0" ] `shouldBe` [("act pay 5", P GuardFalse)]
    it "is told apart from an act that moves on" do
      es <- enabledAt 0 (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 3 HENCE PARTY Bob MUST pay 5 WITHIN 4" ]
        [ "#TRACE c AT 0 WITH" ])
      length (passedOver es) `shouldBe` 0

  describe "6. a deadline written as a name" do
    it "is worked out before any event has made the machine do so" do
      es <- enabledAt 0 (Text.unlines
        [ "DECLARE Person IS ONE OF Alice"
        , "DECLARE Action IS ONE OF deliver"
        , "GIVETH DEONTIC Person Action"
        , "c MEANS PARTY Alice MUST deliver WITHIN period"
        , "period MEANS 7"
        , "#TRACE c AT 0 WITH"
        ])
      [ k | (k, _) <- outcomes es ] `shouldBe` ["act deliver", "tick past 7.0"]
    it "is listed with the evaluator's reason when it has no value" do
      es <- enabledAt 0 (Text.unlines
        [ "DECLARE Person IS ONE OF Alice"
        , "DECLARE Action IS ONE OF deliver"
        , "GIVETH DEONTIC Person Action"
        , "c MEANS PARTY Alice MUST deliver WITHIN period"
        , "period MEANS 7 DIVIDED BY 0"
        , "#TRACE c AT 0 WITH"
        ])
      [ k | (k, _) <- outcomes es ] `shouldBe` ["act deliver", "no tick for deliver"]
      [ why | o <- es.esOutcomes, NoTick _ <- [o.ocCandidate.cdKind], Left why <- [o.ocCandidate.cdHypothetical] ]
        `shouldSatisfy` \ whys -> case whys of
          [w] -> "its deadline could not be worked out; the evaluator says: Division by zero" `Text.isInfixOf` w
          _   -> False
    it "is known once an event has made the machine work it out" do
      es <- enabledAt 0 (Text.unlines
        [ "DECLARE Person IS ONE OF Alice, Bob"
        , "DECLARE Action IS ONE OF deliver"
        , "GIVETH DEONTIC Person Action"
        , "c MEANS PARTY Alice MUST deliver WITHIN period"
        , "period MEANS 7"
        , "#TRACE c AT 0 WITH"
        , "  PARTY Bob DOES deliver AT 1"
        ])
      [ k | (k, _) <- outcomes es ] `shouldBe` ["act deliver", "tick past 7.0"]

  describe "7. an action that binds a value" do
    it "answers for the set by replaying one act, and names the witness" do
      es <- enabledAt 0 (module'
        [ "c MEANS PARTY Alice MUST pay n WITHIN 3" ]
        [ "#TRACE c AT 0 WITH" ])
      case [ b | o <- es.esOutcomes, ActBy _ <- [o.ocCandidate.cdKind], Just b <- [o.ocCandidate.cdBound] ] of
        [b] -> do
          b.baScope `shouldBe` BoundArgument
          map (unqualifiedName . getOriginal) b.baBinders `shouldBe` ["n"]
          fmap (map (prettyLayout . snd)) b.baWitness `shouldBe` Right ["0"]
        other -> expectationFailure ("expected one bound act, got " <> show (length other))
    it "takes the witness from the guard when there is one" do
      es <- enabledAt 0 (module'
        [ "c MEANS PARTY Alice MUST pay n PROVIDED n >= 20 WITHIN 3" ]
        [ "#TRACE c AT 0 WITH" ])
      case [ b | o <- es.esOutcomes, ActBy _ <- [o.ocCandidate.cdKind], Just b <- [o.ocCandidate.cdBound] ] of
        [b] -> fmap (map (prettyLayout . snd)) b.baWitness `shouldBe` Right ["20"]
        other -> expectationFailure ("expected one bound act, got " <> show (length other))
    it "does not let a passed-over witness stand for the set" do
      es <- enabledAt 0 (module'
        [ "c MEANS PARTY Alice MUST pay n PROVIDED n > 20 WITHIN 3" ]
        [ "#TRACE c AT 0 WITH" ])
      [ v | (k, v) <- outcomes es, k /= "tick past 3.0" ] `shouldBe` [U]

  describe "8. a rule named on the command line" do
    it "is refused when no rule has that name" do
      (rig, _) <- loadTraces (module' [ "c MEANS PARTY Alice MUST deliver WITHIN 3" ] [])
      ruleNamed rig.rigEntityInfo rig.rigModule "nothing" `shouldSatisfy` isLeftWith "no rule named `nothing` that takes no inputs"
    it "is refused when its type is positively not a contract" do
      (rig, _) <- loadTraces (module' [ "c MEANS PARTY Alice MUST deliver WITHIN 3", "five MEANS 5" ] [])
      ruleNamed rig.rigEntityInfo rig.rigModule "five" `shouldSatisfy` isLeftWith "`five` is not a contract"
    it "is taken when it is a contract" do
      (rig, _) <- loadTraces (module' [ "c MEANS PARTY Alice MUST deliver WITHIN 3" ] [])
      ruleNamed rig.rigEntityInfo rig.rigModule "c" `shouldSatisfy` isRight'
    it "is refused, with each rule's line, when two sections define it" do
      (rig, _) <- loadTraces (Text.unlines
        [ "DECLARE Person IS ONE OF Alice"
        , "DECLARE Action IS ONE OF deliver"
        , ""
        , "§ First"
        , "GIVETH DEONTIC Person Action"
        , "duty MEANS PARTY Alice MUST deliver WITHIN 3"
        , ""
        , "§ Second"
        , "GIVETH DEONTIC Person Action"
        , "duty MEANS PARTY Alice MUST deliver WITHIN 4"
        ])
      ruleNamed rig.rigEntityInfo rig.rigModule "duty" `shouldSatisfy` \ case
        Left why -> "names more than one rule" `Text.isInfixOf` why && "line 6" `Text.isInfixOf` why && "line 10" `Text.isInfixOf` why
        Right _  -> False

  describe "9. the replay" do
    it "appends the hypothetical to the trace as written and reads what came back" do
      (rig, traces) <- loadTraces (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 3 HENCE FULFILLED" ]
        [ "#TRACE c AT 0 WITH" ])
      case traces of
        (tr : _) -> do
          pos <- position rig tr >>= maybe (fail "no position") pure
          pos.posClock `shouldBe` Just 0
          (v, _) <- whatIf rig tr pos (Tick 5)
          verdictV v `shouldBe` B (Just "Alice")
        [] -> expectationFailure "no trace"
    it "reads a position whose clock is the last stamp it saw" do
      (rig, traces) <- loadTraces (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 10" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Bob DOES deliver AT 4"
        ])
      case traces of
        (tr : _) -> do
          pos <- position rig tr >>= maybe (fail "no position") pure
          pos.posClock `shouldBe` Just 4
          deadlines <- mapM (deadlineOf rig pos) (maybe [] liveObligations pos.posResidual)
          deadlines `shouldBe` [Right 10]
        [] -> expectationFailure "no trace"

  describe "10. a candidate under RAND or ROR" do
    -- The machine runs the left operand over every event, then the right. The
    -- right operand's earlier matches are in the position's log and in the
    -- replay's, but not at the same place in them.
    let compound op bound =
          [ "c MEANS"
          , "  (PARTY Alice MUST pay " <> bound <> " WITHIN 7)"
          , "  " <> op
          , "  (PARTY Bob MUST deliver WITHIN 10 HENCE PARTY Bob MUST pay 6 WITHIN 5)"
          ]
        trace = [ "#TRACE c AT 0 WITH", "  PARTY Bob DOES deliver AT 2" ]
        taken :: DeonticStep -> Bool
        taken s = case s.dsOutcome of
          Matched _   -> True
          Expired _ _ -> True
          Breached _  -> True
          _           -> False
    forM_ ["RAND", "ROR"] \ op -> do
      it ("passes over an act whose condition is false, whichever side the old match is on (" <> Text.unpack op <> ")") do
        es <- enabledAt 0 (module' (compound op "5 PROVIDED 1 > 2") trace)
        lookup "act pay 5" (outcomes es) `shouldBe` Just (P GuardFalse)
      it ("does not let a witness the contract passed over stand for the set (" <> Text.unpack op <> ")") do
        es <- enabledAt 0 (module' (compound op "n PROVIDED n > 20") trace)
        lookup "act pay n" (outcomes es) `shouldBe` Just U
      it ("credits a candidate with no step the position already had (" <> Text.unpack op <> ")") do
        es <- enabledAt 0 (module' (compound op "5 PROVIDED 1 > 2") trace)
        forM_ es.esOutcomes \ o ->
          [ s | s <- o.ocSteps, taken s, s `elem` es.esPosition.posSteps ] `shouldBe` []
    it "still takes an act the left operand does take" do
      es <- enabledAt 0 (module' (compound "RAND" "5") trace)
      lookup "act pay 5" (outcomes es) `shouldBe` Just A

  describe "11. events out of order" do
    let outOfOrder =
          module' [ "c MEANS PARTY Alice MUST deliver WITHIN 7" ]
            [ "#TRACE c AT 0 WITH"
            , "  PARTY Bob DOES deliver AT 5"
            , "  PARTY Bob DOES deliver AT 3"
            ]
    it "counts the clock from the last event as written, as the machine does" do
      (rig, traces) <- loadTraces outOfOrder
      case traces of
        (tr : _) -> do
          pos <- position rig tr >>= maybe (fail "no position") pure
          pos.posClock `shouldBe` Just 3
          deadlines <- mapM (deadlineOf rig pos) (maybe [] liveObligations pos.posResidual)
          deadlines `shouldBe` [Right 7]
        [] -> expectationFailure "no trace"
    it "ticks past the deadline the machine holds" do
      es <- enabledAt 0 outOfOrder
      lookup "tick past 7.0" (outcomes es) `shouldBe` Just (B (Just "Alice"))

  describe "14. a tick is confirmed by the expiry of its own obligations" do
    it "is Untried when the only expiry it revealed is another obligation's" do
      es <- enabledAt 0 (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 7)"
        , "  RAND"
        , "  (PARTY Bob MUST pay 5 WITHIN 1 LEST PARTY Bob MUST deliver WITHIN 100)"
        ]
        [ "start MEANS 5"
        , "#TRACE c AT start WITH"
        ])
      let ticks = [ o | o <- es.esOutcomes, TickPast _ _ <- [o.ocCandidate.cdKind] ]
          stepsOf d = [ o.ocSteps | o <- ticks, TickPast d' _ <- [o.ocCandidate.cdKind], d' == d ]
      map (\ o -> case o.ocCandidate.cdKind of { TickPast d _ -> d; _ -> 0 }) ticks `shouldBe` [6, 12]
      case ([ o | o <- ticks, TickPast 12 _ <- [o.ocCandidate.cdKind] ], stepsOf 6) of
        ([alice], [bobsSteps]) | Right hyp <- alice.ocCandidate.cdHypothetical -> do
          -- the tick for Alice's deadline, given only the steps of Bob's expiry
          confirmTick alice.ocCandidate.cdKind hyp bobsSteps (Advancing []) `shouldSatisfy` \ case { Untried _ -> True; _ -> False }
          -- and given its own steps, it is confirmed
          confirmTick alice.ocCandidate.cdKind hyp alice.ocSteps (Advancing []) `shouldBe` Advancing []
        _ -> expectationFailure "expected a tick for each of the two deadlines"

  describe "12. an obligation with no deadline" do
    it "has no tick to try: time alone does not move it" do
      es <- enabledAt 0 (module' [ "c MEANS PARTY Alice MUST deliver" ] [ "#TRACE c AT 0 WITH" ])
      map fst (outcomes es) `shouldBe` ["act deliver"]

  describe "13. an ROR whose alternatives are both breached" do
    it "is a tick that breaches, by the right-hand alternative, which is the one the evaluator reduces a pair of declared breaches to" do
      es <- enabledAt 0 (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 7 LEST BREACH BY Alice BECAUSE \"no delivery\")"
        , "  ROR"
        , "  (PARTY Bob MUST pay 5 WITHIN 10 LEST BREACH BY Bob BECAUSE \"no payment\")"
        ]
        [ "#TRACE c AT 0 WITH", "  WAITUNTIL 8" ])
      lookup "tick past 10.0" (outcomes es) `shouldBe` Just (B (Just "Bob"))

  describe "13b. an RAND with a lost pair as one of its parts" do
    it "has nothing to try: no act or tick changes it" do
      es <- enabledAt 0 (module'
        [ "c MEANS"
        , "  ((PARTY Alice MUST deliver WITHIN 7 LEST BREACH BY Alice BECAUSE \"no delivery\")"
        , "   ROR"
        , "   (PARTY Bob MUST pay 5 WITHIN 10 LEST BREACH BY Bob BECAUSE \"no payment\"))"
        , "  RAND"
        , "  (PARTY Alice MUST pay 9 WITHIN 20)"
        ]
        [ "#TRACE c AT 0 WITH", "  WAITUNTIL 11" ])
      outcomes es `shouldBe` []

  describe "the steps a hypothetical caused" do
    it "newSteps drops what the position's log already had, wherever it sits in the replay's" do
      let a = [stepAt 1, stepAt 2]
      newSteps a (a <> [stepAt 3]) `shouldBe` [stepAt 3]
      newSteps a [stepAt 1, stepAt 9, stepAt 2] `shouldBe` [stepAt 9]
      newSteps a [stepAt 2, stepAt 9, stepAt 1] `shouldBe` [stepAt 9]
    it "newSteps takes a step the position had for the same step when only what the log peeked at differs" do
      -- the machine peeks and never forces, so the printed action (a value that holds references to the heap,
      -- whose numbers depend on what was evaluated before) and the party's rendering say what had been
      -- forced by then, and not which step it is
      let eventAt action = Just MkEventKey {ekStamp = 1, ekParty = Just "Bob", ekPartyName = Nothing, ekAction = action}
          norm bearer = Just MkNormKey
            { nkSite = Nothing, nkActivation = 2, nkBearer = bearer, nkBearerName = bearer, nkBearerSource = Just "who", nkModal = DMust }
          matched action bearer = (stepAt 1) { dsEvent = eventAt action, dsScrutiny = Consumed, dsNorm = norm bearer, dsOutcome = Matched ToHence }
      newSteps [matched (Just "pay OF &124@main.l4") Nothing] [matched (Just "pay OF &131@main.l4") (Just "Bob")] `shouldBe` []
      -- a step with another outcome is not the same step
      newSteps [matched (Just "pay OF &124@main.l4") Nothing]
        [ matched (Just "pay OF &131@main.l4") Nothing, (matched Nothing Nothing) { dsOutcome = GuardFailed } ]
        `shouldSatisfy` \ case { [s] -> s.dsOutcome == GuardFailed; _ -> False }
    it "newSteps drops one occurrence for each the position had, so a repeat still counts" do
      newSteps [stepAt 1] [stepAt 1, stepAt 1] `shouldBe` [stepAt 1]
      newSteps [stepAt 1, stepAt 1] [stepAt 1, stepAt 1, stepAt 1] `shouldBe` [stepAt 1]

  describe "15. the obligation an act was built for" do
    -- one rule, used for two obligations: both are written at one place
    let twoParties =
          Text.unlines $ prologue <>
            [ "GIVEN who IS A Person"
            , "GIVETH DEONTIC Person Action"
            , "guarded who MEANS PARTY who MUST pay 5 PROVIDED 1 > 2 WITHIN 7"
            , ""
            , "GIVETH DEONTIC Person Action"
            , "c MEANS (guarded Alice) RAND (guarded Bob)"
            , ""
            , "#TRACE c AT 0 WITH"
            ]
        -- the right side of the ROR is met by Bob, and the left, Alice's, leaves a step of its own beside
        -- the one obligation still in force at the same place. The last is written with another argument
        -- (`1 > 2` for `FALSE`), so that the evaluator's memo does not take the two Alices for one application.
        oneDropped =
          Text.unlines $ prologue <>
            [ "GIVEN who IS A Person"
            , "      ok IS A BOOLEAN"
            , "GIVETH DEONTIC Person Action"
            , "guarded who ok MEANS PARTY who MUST pay 5 PROVIDED ok WITHIN 7"
            , ""
            , "GIVETH DEONTIC Person Action"
            , "c MEANS ((guarded Alice FALSE) ROR (guarded Bob TRUE)) RAND (guarded Alice (1 > 2))"
            , ""
            , "#TRACE c AT 0 WITH"
            , "  PARTY Bob DOES pay 5 AT 1"
            ]
        refsOf src = do
          (rig, traces) <- loadTraces src
          case traces of
            (tr : _) -> do
              pos <- position rig tr >>= maybe (fail "no position") pure
              pure (liveRefs pos.posSteps (map renderLive (maybe [] liveObligations pos.posResidual)))
            [] -> fail "no trace"
    it "pairs the obligations written at one place with their own steps, in the order the residual holds them" do
      refs <- refsOf twoParties
      map (fmap (.nrActivation)) refs `shouldBe` [Just 1, Just 2]
      case refs of
        [Just a, Just b] -> a.nrSite `shouldBe` b.nrSite
        _ -> expectationFailure ("expected two keys, got " <> show refs)
    it "pairs none of them when the place holds a step of an obligation that is no longer in force" do
      refs <- refsOf oneDropped
      refs `shouldBe` [Nothing]
    it "gives each act the reason of its own obligation" do
      es <- enabledAt 0 twoParties
      [ (k, v) | (k, v) <- outcomes es, k /= "tick past 7.0" ] `shouldBe` [("act pay 5", P GuardFalse), ("act pay 5", P GuardFalse)]
    it "is Untried, and gives no reason, when the step of its own obligation says the party did not match" do
      es <- enabledAt 0 twoParties
      case [ o | o <- es.esOutcomes, Just ref <- [o.ocCandidate.cdNorm], ref.nrActivation == 2 ] of
        (o : _) | Just ref <- o.ocCandidate.cdNorm -> do
          let own :: DeonticStep -> Bool
              own s = case s.dsNorm of
                Just k -> k.nkSite == ref.nrSite && k.nkActivation == ref.nrActivation && s.dsOutcome == GuardFailed
                Nothing -> False
              -- the machine's own step for the obligation, said the other way
              mismatched = [ if own s then s {dsOutcome = PartyMismatch} else s | s <- o.ocSteps ]
          length (filter own o.ocSteps) `shouldBe` 1
          confirmAct o.ocCandidate.cdKind o.ocCandidate.cdNorm o.ocSteps (Advancing []) `shouldBe` PassedOver GuardFalse
          confirmAct o.ocCandidate.cdKind o.ocCandidate.cdNorm mismatched (Advancing []) `shouldSatisfy` \ case
            Untried why -> "did not take it as that party's" `Text.isInfixOf` why
            _ -> False
          -- with no key, the steps at the place are all the list has: they give two reasons, the other
          -- obligation's and its own, so no reason is given
          confirmAct o.ocCandidate.cdKind Nothing o.ocSteps (Advancing []) `shouldSatisfy` \ case
            Untried why -> "cannot tell this act's obligation from another of the same rule" `Text.isInfixOf` why
            _ -> False
          -- and when the steps at the place agree, the reason they agree on is the act's own
          confirmAct o.ocCandidate.cdKind Nothing (filter own o.ocSteps) (Advancing []) `shouldBe` PassedOver GuardFalse
        _ -> expectationFailure "no candidate for the second obligation"
    it "is Untried, as with a key, when every step it chooses among says the party did not match" do
      es <- enabledAt 0 twoParties
      case [ o | o <- es.esOutcomes, Just ref <- [o.ocCandidate.cdNorm], ref.nrActivation == 2 ] of
        (o : _) | Just ref <- o.ocCandidate.cdNorm -> do
          let ownStep :: DeonticStep -> Bool
              ownStep s = case s.dsNorm of
                Just k -> k.nkSite == ref.nrSite && k.nkActivation == ref.nrActivation && s.dsOutcome == GuardFailed
                Nothing -> False
              onlyMismatch = [ s {dsOutcome = PartyMismatch} | s <- o.ocSteps, ownStep s ]
          length onlyMismatch `shouldBe` 1
          confirmAct o.ocCandidate.cdKind Nothing onlyMismatch (Advancing []) `shouldSatisfy` \ case
            Untried why -> "did not take it as that party's" `Text.isInfixOf` why
            _ -> False
        _ -> expectationFailure "no candidate for the second obligation"

  describe "16. an act that names an input of the rule" do
    -- the act of a rule @r@ that takes @x@, handed @arg@, and what became of it
    let actIn input body arg = do
          es <- enabledAt 0 $ Text.unlines $ prologue <>
            [ "GIVEN x IS A " <> input
            , "GIVETH DEONTIC Person Action"
            , "r MEANS PARTY Alice MUST " <> body <> " WITHIN 30"
            , ""
            , "#TRACE (r " <> arg <> ") AT 0 WITH" ]
          pure [ (fmap actionText o.ocCandidate.cdHypothetical, verdictV o.ocVerdict)
               | o <- es.esOutcomes, ActBy _ <- [o.ocCandidate.cdKind] ]
        actionText = \ case
          Act {hyAction = a} -> prettyLayout a
          Tick _ -> "a tick"
    it "is tried with the input's value, before any event has been read" do
      actIn "NUMBER" "pay x" "1000" `shouldReturn` [(Right "pay OF 1000", D)]
    it "is tried with what a computation over the input comes to" do
      actIn "NUMBER" "pay (x PLUS 50)" "1000" `shouldReturn` [(Right "pay OF 1050", D)]
    it "is tried when the input is the whole act" do
      actIn "Action" "x" "(pay 7)" `shouldReturn` [(Right "pay OF 7", D)]
    it "takes the witness from a condition that reads the input" do
      actIn "NUMBER" "pay n PROVIDED n AT LEAST x" "1000" `shouldReturn` [(Right "pay OF 1000", D)]
    it "is Untried, with the evaluator's reason, when the input cannot be worked out" do
      actIn "NUMBER" "pay x" "(1 DIVIDED BY 0)" >>= \ case
        [(Left why, U)] -> why `shouldSatisfy` ("the value of x could not be worked out; the evaluator says: " `Text.isPrefixOf`)
        other -> expectationFailure ("expected one untried act, got " <> show other)

-- A step that only says when it was logged, for the prefix cases.
stepAt :: Rational -> DeonticStep
stepAt t = MkDeonticStep
  { dsClock = Just t, dsEvent = Nothing, dsScrutiny = NoEvent, dsNorm = Nothing, dsOutcome = Waiting }

isLeftWith :: Text.Text -> Either Text.Text a -> Bool
isLeftWith needle = \ case
  Left why -> needle `Text.isInfixOf` why
  Right _  -> False

isRight' :: Either a b -> Bool
isRight' = \ case
  Right _ -> True
  Left _  -> False
