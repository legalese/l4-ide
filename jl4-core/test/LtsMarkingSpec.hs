{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | 'markingOf', the norm-plane marking.
--
-- Each test runs one directive through 'execEvalModuleWithDeonticLog' and
-- reads the marking off the residual it returned. The cases:
--
--   1. FULFILLED marks nothing;
--   2. a breach marks Violated, with its blame;
--   3. an obligation marks InEffect, its countdown decremented;
--   4. an RAND of two live obligations marks both;
--   5. an ROR's breached alternative is Lapsed, not Violated;
--   6. an unentered operand is Created;
--   7. a non-regulative value marks nothing;
--
-- the facts the marking rests on, each as a run:
--
--   F1. an RAND never holds a breach: it reduces to the breach;
--   F2. an ROR never holds a fulfilled operand: it reduces to FULFILLED;
--   F3. an ROR of two missed deadlines does not survive: it reduces to a breach;
--   F4. an ROR of two breaches, one of them declared, does survive, and is read
--       as what it is: every alternative breached, unreduced;
--   F5. that reading is of the whole contract: a lost pair of alternatives
--       beside a live one is two lost alternatives, and an RAND with a lost
--       pair as one of its parts is read the same way as the pair;
--
-- and the two readings of a party and a deadline the machine has not worked
-- out yet.
module LtsMarkingSpec (spec) where

import qualified Data.Text as Text

import L4.API.VirtualFS (checkWithImports, emptyVFS)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.EvaluateLazy
  ( EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , execEvalModuleWithDeonticLog
  , resolveEvalConfig
  )
import L4.Evaluate.ValueLazy (NF (..), Value)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Lts.Marking
import L4.Syntax (DeonticModal (..))
import L4.TracePolicy (apiDefaultPolicy)

import Test.Hspec

import ContractSource (fixedNow, module', prologue)

-- | Run a one-module source with the log on; return each directive's residual
-- (when it reduced) and its marking.
runMarked :: Text.Text -> IO [(Maybe (Value NF), [NormPlacement])]
runMarked src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports emptyVFS src of
    Left errs -> do
      expectationFailure ("typecheck failed: " <> show errs)
      pure []
    Right r -> do
      (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      pure
        [ (residual, maybe [] markingOf residual)
        | (res, _) <- results
        , let residual = case res.result of
                Reduction (Reduced (MkNF v)) -> Just v
                _                            -> Nothing
        ]

-- | The n-th directive's marking.
markingAt :: Int -> [(a, [NormPlacement])] -> [NormPlacement]
markingAt n rs = case drop n rs of
  ((_, m) : _) -> m
  []           -> []

-- | A compact view of a placement, for pinning.
data P
  = PCreated Text.Text
  | PInEffect Text.Text DeonticModal Text.Text Countdown
  | PViolated (Maybe Text.Text) (Maybe Rational)
  | PLapsed (Maybe Text.Text) (Maybe Rational)
  | PUnreduced [Maybe Text.Text]
  deriving stock (Eq, Show)

view :: NormPlacement -> P
view = \ case
  Created {crSource} -> PCreated crSource
  InEffect n -> PInEffect (bearer n.lnBearer) n.lnModal n.lnAction n.lnDue
  Violated b -> PViolated b.blParty b.blDeadline
  Lapsed b -> PLapsed b.blParty b.blDeadline
  UnreducedBreaches bs -> PUnreduced (map (.blParty) bs)
  where
    bearer = \ case
      KnownParty t    -> t
      UnforcedParty t -> t

-- Two obligations the compounds are made of.
sides :: [Text.Text]
sides =
  [ "left MEANS PARTY Alice MUST deliver WITHIN 3"
  , "right MEANS PARTY Bob MUST pay 5 WITHIN 8"
  ]

spec :: Spec
spec = describe "the marking" do

  describe "1. FULFILLED" do
    it "marks nothing" do
      rs <- runMarked (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 3" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 1"
        ])
      markingAt 0 rs `shouldBe` []

  describe "2. a breach" do
    it "is Violated, with the party, the deadline missed and the instant" do
      rs <- runMarked (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 3" ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      map view (markingAt 0 rs) `shouldBe` [PViolated (Just "Alice") (Just 3)]
      case markingAt 0 rs of
        [Violated b] -> do
          b.blStamp `shouldBe` Just 5
          b.blObliged `shouldBe` Just "MUST deliver"
        other -> expectationFailure ("expected one Violated, got " <> show other)
    it "is Violated with no party and no instant for a bare BREACH" do
      rs <- runMarked (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 3 LEST BREACH BECAUSE \"too late\"" ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 5"
        ])
      case markingAt 0 rs of
        [Violated b] -> (b.blParty, b.blStamp, b.blReason) `shouldBe` (Nothing, Nothing, Just "\"too late\"")
        other -> expectationFailure ("expected one Violated, got " <> show other)

  describe "3. an obligation" do
    it "is InEffect, with its countdown decremented by the clock" do
      rs <- runMarked (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 10" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Bob DOES deliver AT 4"
        ])
      map view (markingAt 0 rs) `shouldBe` [PInEffect "Alice" DMust "deliver" (Remaining 6)]
    it "holds its deadline as written until an event makes the machine work it out" do
      rs <- runMarked (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 10" ]
        [ "#TRACE c AT 0 WITH" ])
      map view (markingAt 0 rs) `shouldBe` [PInEffect "Alice" DMust "deliver" (UnforcedDeadline "10")]
    it "reads each modal as the source spells it" do
      rs <- runMarked (module'
        [ "mayd MEANS PARTY Alice MAY deliver"
        , "shant MEANS PARTY Alice SHANT deliver"
        , "dod MEANS PARTY Alice DO deliver"
        ]
        [ "#TRACE mayd AT 0 WITH"
        , "#TRACE shant AT 0 WITH"
        , "#TRACE dod AT 0 WITH"
        ])
      [ [ modalWord n.lnModal | InEffect n <- markingAt i rs ] | i <- [0, 1, 2] ]
        `shouldBe` [["MAY"], ["SHANT"], ["DO"]]

  describe "party: known or not yet" do
    it "is UnforcedParty while the party is the expression the rule wrote" do
      rs <- runMarked (Text.unlines $ prologue <>
        [ "alice MEANS Alice"
        , "GIVETH DEONTIC Person Action"
        , "c MEANS PARTY alice MUST deliver WITHIN 10"
        , ""
        , "#TRACE c AT 0 WITH"
        ])
      [ n.lnBearer | InEffect n <- markingAt 0 rs ] `shouldBe` [UnforcedParty "alice"]
    it "is KnownParty once the machine has compared it with an event" do
      rs <- runMarked (module'
        [ "c MEANS PARTY Alice MUST deliver WITHIN 10" ]
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Bob DOES deliver AT 1"
        ])
      [ n.lnBearer | InEffect n <- markingAt 0 rs ] `shouldBe` [KnownParty "Alice"]

  describe "4. an RAND of two live obligations" do
    it "marks both" do
      rs <- runMarked (module' (sides <> ["c MEANS left RAND right"])
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES pay 1 AT 1"
        ])
      [ n.lnBearer | InEffect n <- markingAt 0 rs ] `shouldBe` [KnownParty "Alice", KnownParty "Bob"]

  describe "5. the ROR counterexample" do
    it "marks a breached alternative Lapsed, and the surviving one InEffect" do
      rs <- runMarked (module' (sides <> ["c MEANS left ROR right"])
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 4"
        ])
      map view (markingAt 0 rs) `shouldBe`
        [ PLapsed (Just "Alice") (Just 3)
        , PInEffect "Bob" DMust "pay 5" (Remaining 4)
        ]

  describe "6. an operand the machine has not entered" do
    -- a compound as @#EVAL@ prints it, before any event has reached it. A
    -- @#TRACE@'s residual holds none: both operands are applied to the events
    it "is Created, as the residual prints it" do
      rs <- runMarked (module' (sides <> ["c MEANS left RAND right"])
        [ "#EVAL c" ])
      map view (markingAt 0 rs) `shouldBe`
        [ PCreated "left"
        , PCreated "right"
        ]

  describe "7. a value that is not regulative" do
    it "marks nothing" do
      rs <- runMarked "#EVAL 1 PLUS 1\n"
      markingAt 0 rs `shouldBe` []

  describe "the facts the marking rests on" do
    it "F1: an RAND never holds a breach: it reduces to the breach" do
      rs <- runMarked (module' (sides <> ["c MEANS left RAND right"])
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 4"
        ])
      map view (markingAt 0 rs) `shouldBe` [PViolated (Just "Alice") (Just 3)]
    it "F2: an ROR never holds a fulfilled operand: it reduces to FULFILLED" do
      rs <- runMarked (module' (sides <> ["c MEANS left ROR right"])
        [ "#TRACE c AT 0 WITH"
        , "  PARTY Alice DOES deliver AT 1"
        ])
      markingAt 0 rs `shouldBe` []
    it "F3: an ROR of two missed deadlines does not survive: it reduces to a breach" do
      rs <- runMarked (module' (sides <> ["c MEANS left ROR right"])
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 9"
        ])
      case markingAt 0 rs of
        [Violated _] -> pure ()
        other -> expectationFailure ("expected one Violated, got " <> show other)

    it "F4: an ROR of two breaches, one of them declared, survives, and is read as every alternative breached" do
      rs <- runMarked (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 3 LEST BREACH BY Alice BECAUSE \"late\")"
        , "  ROR"
        , "  (PARTY Bob MUST pay 5 WITHIN 8)"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 9"
        ])
      map view (markingAt 0 rs) `shouldBe` [PUnreduced [Just "Alice", Just "Bob"]]
      -- one live alternative is not that: it is Lapsed beside the one in force
      rs' <- runMarked (module'
        [ "c MEANS"
        , "  (PARTY Alice MUST deliver WITHIN 3 LEST BREACH BY Alice BECAUSE \"late\")"
        , "  ROR"
        , "  (PARTY Bob MUST pay 5 WITHIN 8)"
        ]
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 4"
        ])
      map view (markingAt 0 rs') `shouldBe`
        [ PLapsed (Just "Alice") Nothing
        , PInEffect "Bob" DMust "pay 5" (Remaining 4)
        ]

    it "F5: a lost pair beside a live alternative is two lost alternatives, in either order" do
      let alt = [ "  (PARTY Alice MUST pay 9 WITHIN 20)" ]
          lostPair =
            [ "  ((PARTY Alice MUST deliver WITHIN 7 LEST BREACH BY Alice BECAUSE \"no delivery\")"
            , "   ROR"
            , "   (PARTY Bob MUST pay 5 WITHIN 10 LEST BREACH BY Bob BECAUSE \"no payment\"))"
            ]
          rightNested = [ "c MEANS" ] <> alt <> [ "  ROR" ] <> lostPair
          leftNested = [ "c MEANS" ] <> lostPair <> [ "  ROR" ] <> alt
      rsR <- runMarked (module' rightNested [ "#TRACE c AT 0 WITH", "  WAITUNTIL 11" ])
      map view (markingAt 0 rsR) `shouldBe`
        [ PInEffect "Alice" DMust "pay 9" (Remaining 9)
        , PLapsed (Just "Alice") Nothing
        , PLapsed (Just "Bob") Nothing
        ]
      rsL <- runMarked (module' leftNested [ "#TRACE c AT 0 WITH", "  WAITUNTIL 11" ])
      map view (markingAt 0 rsL) `shouldBe`
        [ PLapsed (Just "Alice") Nothing
        , PLapsed (Just "Bob") Nothing
        , PInEffect "Alice" DMust "pay 9" (Remaining 9)
        ]
    it "F5: an RAND with a lost pair as one of its parts cannot be met, and is read as the pair" do
      rs <- runMarked (module'
        [ "c MEANS"
        , "  ((PARTY Alice MUST deliver WITHIN 7 LEST BREACH BY Alice BECAUSE \"no delivery\")"
        , "   ROR"
        , "   (PARTY Bob MUST pay 5 WITHIN 10 LEST BREACH BY Bob BECAUSE \"no payment\"))"
        , "  RAND"
        , "  (PARTY Alice MUST pay 9 WITHIN 20)"
        ]
        [ "#TRACE c AT 0 WITH", "  WAITUNTIL 11" ])
      map view (markingAt 0 rs) `shouldBe` [PUnreduced [Just "Alice", Just "Bob"]]

  describe "the text of a place" do
    it "says in words what each place is" do
      rs <- runMarked (module' (sides <> ["c MEANS left ROR right"])
        [ "#TRACE c AT 0 WITH"
        , "  WAITUNTIL 4"
        ])
      map placementText (markingAt 0 rs) `shouldBe`
        [ "lapsed (alternative lost, compound stands): Alice missed MUST deliver due 3 at 4 because revealed by NEVERMATCHESPARTY doing NEVERMATCHESACT"
        , "in effect: Bob MUST pay 5 WITHIN 4"
        ]
