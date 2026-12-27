{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | NORM-LOG-SPEC (P2): the pure read of the norm log.
--
-- Hand-made entries, no machine: what the reader decides is a function of the
-- entries and an instant, and each rule it carries is pinned on its own.
--
--   * N13: a norm's state as at an instant, compared with @observed@;
--   * N13's join condition: an operand a compound has decided is not
--     outstanding;
--   * N2: a pattern over bearer, action constructor, modal and branch;
--   * N7 rule 4: a read that cannot place an entry refuses by name, and only
--     for a norm the rest of the pattern matches;
--   * N8: a failure is cured when its @LEST@ continuation is fulfilled by the
--     party that failed.
module NormLogReadSpec (spec) where

import qualified Data.Text as Text
import Data.Foldable (for_)
import Data.List (find, sort)

import L4.Evaluate.NormLog
import L4.Evaluate.NormLog.Read
import L4.Syntax (DeonticModal (..), ReadBranch (..), ReadWord (..))
import Test.Hspec

ref :: Int -> NormRef
ref n = MkNormRef {nrSite = Nothing, nrActivation = n}

-- | A norm's entry: a @MUST pay@ by Alice, with no instant yet.
entry :: Fate -> Int -> NormEntry
entry f n = MkNormEntry
  { neFate = f, neNorm = Just (ref n), neModal = Just DMust, neBearer = KnownBearer "Alice"
  , neAction = Just "pay 5", neActionHead = Just "pay", neEnclosing = []
  , neOrigin = Nothing, neMember = Nothing, neOperand = [], neEffective = Nothing, neObserved = Nothing }

at :: Rational -> NormEntry -> NormEntry
at t e = e {neObserved = Just t, neEffective = Just t}

armedAt :: Rational -> Int -> NormEntry
armedAt t n = at t (entry FateArmed n)

fateAt :: Fate -> Rational -> Int -> NormEntry
fateAt f t n = at t (entry f n)

bearer :: Text.Text -> NormEntry -> NormEntry
bearer b e = e {neBearer = KnownBearer b}

headed :: Text.Text -> NormEntry -> NormEntry
headed h e = e {neActionHead = Just h}

modalled :: DeonticModal -> NormEntry -> NormEntry
modalled m e = e {neModal = Just m}

-- | Armed by the @HENCE@ or @LEST@ of norm @parent@.
child :: OriginBranch -> Int -> NormEntry -> NormEntry
child br parent e = e
  {neOrigin = Just MkNormOrigin {noParent = ref parent, noParentModal = DMust, noParentBearer = KnownBearer "Alice", noBranch = br}}

-- | Change every entry of one norm instance.
ofNorm :: Int -> (NormEntry -> NormEntry) -> [NormEntry] -> [NormEntry]
ofNorm n f = map (\ e -> if e.neNorm == Just (ref n) then f e else e)

-- | Armed inside these compounds, innermost first.
within :: [Int] -> NormEntry -> NormEntry
within cs e = e {neEnclosing = map ref cs}

-- | A compound's reduction: breached with its instants, or fulfilled with none.
joinBreached :: Int -> Rational -> NormEntry
joinBreached c t = (compound (FateJoinedBreached JoinAnd) c) {neObserved = Just t, neEffective = Just t}

joinFulfilled, joinFulfilledAnd :: Int -> NormEntry
joinFulfilled = compound (FateJoinedFulfilled JoinOr)
joinFulfilledAnd = compound (FateJoinedFulfilled JoinAnd)

compound :: Fate -> Int -> NormEntry
compound f c = MkNormEntry
  { neFate = f, neNorm = Just (ref c), neModal = Nothing, neBearer = NobodyBearer
  , neAction = Nothing, neActionHead = Nothing, neEnclosing = []
  , neOrigin = Nothing, neMember = Nothing, neOperand = [], neEffective = Nothing, neObserved = Nothing }

-- | An @EVERY ... ONCE@ barrier's own outcome: its join failed, with its instants.
barrierFailed :: Int -> Rational -> NormEntry
barrierFailed c t = (compound FateJoinFailed c) {neObserved = Just t, neEffective = Just t}

-- | A declared @BREACH@ that a continuation reached, hanging from norm @parent@.
breachFrom :: Int -> Rational -> NormEntry
breachFrom parent t = child ViaLest parent
  ((compound FateBreached 0) {neNorm = Nothing, neObserved = Just t, neEffective = Just t})

states :: Rational -> NormPattern -> [NormEntry] -> Either Refusal [NormState]
states d p es = map (.nvState) <$> readNorms d p es

norms :: Rational -> NormPattern -> [NormEntry] -> Either Refusal [NormRef]
norms d p es = map (.nvNorm) <$> readNorms d p es

-- | Is the failure of norm @n@ cured as at @d@? The failed norms are read by a
-- pattern first, as a contract's read does (here, the norms armed from the top
-- level), so a norm elsewhere in the log that the read cannot place does not
-- stop it.
cured :: Rational -> [NormEntry] -> Int -> Either Refusal Bool
cured d es n = do
  vs <- readNorms d anyNorm {npBranch = TopLevel} es
  case find (\ v -> v.nvNorm == ref n) vs of
    Just v  -> isCured d es v
    Nothing -> Right False

-- | Norm 1 failed to its @LEST@ at 10; its reparation is norm 2 (armed by the
-- @LEST@, parent 1).
failedAt10 :: [NormEntry]
failedAt10 =
  [ armedAt 1 1, fateAt (FateFailed FailedToLest) 10 1
  , child ViaLest 1 (armedAt 10 2) ]

spec :: Spec
spec = describe "NormLogRead, the pure read of the norm log (NORM-LOG-SPEC P2)" do
  describe "N13: a norm's state as at an instant, compared with observed" do
    it "a norm is not seen before it is armed, is outstanding once armed, and has its fate from the fate's instant" do
      let es = [armedAt 2 1, fateAt FatePerformed 4 1]
      states 1 anyNorm es `shouldBe` Right []
      states 2 anyNorm es `shouldBe` Right [Outstanding]
      states 3 anyNorm es `shouldBe` Right [Outstanding]
      states 4 anyNorm es `shouldBe` Right [Performed]
      states 100 anyNorm es `shouldBe` Right [Performed]

    for_
      [ (FatePerformed, Performed)
      , (FateFailed FailedToLest, Failed FailedToLest)
      , (FateFailed FailedToBreach, Failed FailedToBreach)
      , (FateFailed FailedToJoin, Failed FailedToJoin)
      , (FateViolated, Violated)
      , (FateKept, Kept)
      , (FateExercised, Exercised)
      , (FateLapsed, Lapsed)
      , (FateDropped, Dropped)
      ] \ (f, st) ->
      it ("the fate " <> Text.unpack (fateText f) <> " is the state " <> show st) do
        states 9 anyNorm [armedAt 1 1, fateAt f 5 1] `shouldBe` Right [st]
        states 4 anyNorm [armedAt 1 1, fateAt f 5 1] `shouldBe` Right [Outstanding]

    it "the norms come back in the order they first appear in the log" do
      norms 9 anyNorm [armedAt 1 2, armedAt 1 1, fateAt FatePerformed 3 2] `shouldBe` Right [ref 2, ref 1]

  describe "N13's join condition: an operand a compound has decided is not outstanding" do
    -- a RAND (9) whose left operand (norm 1) failed at 5: the right operand
    -- (norm 2) is left armed with no fate
    it "an ending after the compound had decided does not change that, so what was repaired stays repaired" do
      let decided = [ within [9] (armedAt 1 1), within [9] (fateAt (FateFailed FailedToBreach) 5 1), within [9] (armedAt 1 2), joinBreached 9 5 ]
      states 9 anyNorm (decided <> [within [9] (fateAt FateDropped 7 2)]) `shouldBe` Right [Failed FailedToBreach, DecidedWithout]
      states 9 anyNorm (take 3 decided <> [within [9] (fateAt FateDropped 7 2)]) `shouldBe` Right [Failed FailedToBreach, Dropped]

    let randBreached =
          [ within [9] (armedAt 1 1), within [9] (fateAt (FateFailed FailedToBreach) 5 1)
          , within [9] (armedAt 1 2)
          , joinBreached 9 5 ]

    it "is outstanding until the compound decided, and decided without it from then on" do
      states 4 anyNorm randBreached `shouldBe` Right [Outstanding, Outstanding]
      states 5 anyNorm randBreached `shouldBe` Right [Failed FailedToBreach, DecidedWithout]
      states 9 anyNorm randBreached `shouldBe` Right [Failed FailedToBreach, DecidedWithout]

    it "climbs the whole chain: a compound that has not reduced writes no entry, and the one outside it still decides" do
      let es = [ within [8, 9] (armedAt 1 1), joinBreached 9 5 ]
      states 4 anyNorm es `shouldBe` Right [Outstanding]
      states 6 anyNorm es `shouldBe` Right [DecidedWithout]

    it "a barrier that failed has decided the members it left armed (N13's join condition for EVERY ... ONCE)" do
      -- members 1 and 2 of barrier 8: member 1 failed to the join at 10, member 2 is still armed
      let es = [ within [8] (armedAt 1 1), within [8] (armedAt 1 2)
               , within [8] (fateAt (FateFailed FailedToJoin) 10 1), barrierFailed 8 10 ]
      states 9 anyNorm es `shouldBe` Right [Outstanding, Outstanding]
      states 10 anyNorm es `shouldBe` Right [Failed FailedToJoin, DecidedWithout]
      states 30 anyNorm es `shouldBe` Right [Failed FailedToJoin, DecidedWithout]

    it "a RAND that was fulfilled cannot have decided before its last operand did, so an earlier read is not refused" do
      -- operand 2 performed at 5; operand 1's fate is not in the log yet
      let es = [ within [9] (armedAt 1 1), within [9] (armedAt 1 2), within [9] (fateAt FatePerformed 5 2), joinFulfilledAnd 9 ]
      states 4 anyNorm es `shouldBe` Right [Outstanding, Outstanding]
      -- once every fate the log has is behind the read, the instant of the join is unknowable again
      states 6 anyNorm es `shouldBe` Left (CompoundNoInstant (ref 9))
      -- and at the last operand's own instant the RAND may just have decided, which the log cannot say
      states 5 anyNorm es `shouldBe` Left (CompoundNoInstant (ref 9))

    it "refuses when the compound was fulfilled, because a fulfilment carries no time" do
      let es = [ within [9] (armedAt 1 1), joinFulfilled 9 ]
      states 6 anyNorm es `shouldBe` Left (CompoundNoInstant (ref 9))

    it "does not refuse for a norm that has its fate, or when a compound outside settles it" do
      states 6 anyNorm [ within [9] (armedAt 1 1), within [9] (fateAt FatePerformed 2 1), joinFulfilled 9 ]
        `shouldBe` Right [Performed]
      let es = [ within [8, 9] (armedAt 1 1), joinFulfilled 8, joinBreached 9 5 ]
      states 6 anyNorm es `shouldBe` Right [DecidedWithout]
      states 4 anyNorm es `shouldBe` Left (CompoundNoInstant (ref 8))

  describe "N2: a pattern over bearer, action constructor, modal and branch" do
    let es = [ armedAt 1 1, bearer "Bob" (headed "deliver" (armedAt 1 2))
             , modalled DMay (armedAt 1 3)
             , child ViaLest 1 (armedAt 5 4), child ViaHence 1 (armedAt 5 5) ]
    it "matches on the bearer" do
      norms 9 anyNorm {npBearer = BearerIs "Bob"} es `shouldBe` Right [ref 2]
    it "matches on the constructor of the action" do
      norms 9 anyNorm {npAction = Just "deliver"} es `shouldBe` Right [ref 2]
      norms 9 anyNorm {npAction = Just "nothing"} es `shouldBe` Right []
    it "matches on the modal" do
      norms 9 anyNorm {npModal = Just DMay} es `shouldBe` Right [ref 3]
    it "matches on how the norm was armed" do
      norms 9 anyNorm {npBranch = TopLevel} es `shouldBe` Right [ref 1, ref 2, ref 3]
      norms 9 anyNorm {npBranch = ArmedByLest} es `shouldBe` Right [ref 4]
      norms 9 anyNorm {npBranch = ArmedByHence} es `shouldBe` Right [ref 5]

  describe "N7 rule 4: a read that cannot place an entry refuses by name, and only for a norm the rest of the pattern matches" do
    let alice = anyNorm {npBearer = BearerIs "Alice"}
    it "a bearer filter meets a party the machine never forced" do
      let unknown = [ (armedAt 1 1) {neBearer = UnknownBearer} ]
      states 9 alice unknown `shouldBe` Left (BearerNotKnown (ref 1) UnknownBearer)
      states 9 alice {npModal = Just DMay} unknown `shouldBe` Right []
      states 9 anyNorm unknown `shouldBe` Right [Outstanding]
    it "a party known only as written is no better" do
      states 9 alice [ (armedAt 1 1) {neBearer = WrittenBearer "theLandlord"} ]
        `shouldBe` Left (BearerNotKnown (ref 1) (WrittenBearer "theLandlord"))
    it "a later entry that knew the party settles it" do
      states 9 alice [ (armedAt 1 1) {neBearer = WrittenBearer "theLandlord"}, fateAt FatePerformed 3 1 ]
        `shouldBe` Right [Performed]
    it "nobody named is a plain non-match, not a refusal" do
      states 9 alice [ (armedAt 1 1) {neBearer = NobodyBearer} ] `shouldBe` Right []
    it "a bearer filter refuses on a norm whose party is only known as written, whoever the filter names" do
      let es = [ (armedAt 1 1) {neBearer = WrittenBearer "Bob"} ]
      states 9 alice es `shouldBe` Left (BearerNotKnown (ref 1) (WrittenBearer "Bob"))
      states 9 anyNorm {npBearer = BearerIs "Bob"} es `shouldBe` Left (BearerNotKnown (ref 1) (WrittenBearer "Bob"))
    it "an entry with no instant cannot be placed at one" do
      states 9 anyNorm [ entry FateArmed 1 ] `shouldBe` Left (NoInstant (ref 1) FateArmed)
      states 9 anyNorm [ armedAt 1 1, entry FatePerformed 1 ] `shouldBe` Left (NoInstant (ref 1) FatePerformed)
      states 9 anyNorm {npModal = Just DMay} [ entry FateArmed 1 ] `shouldBe` Right []

  describe "N8: a failure is cured when its LEST continuation is fulfilled by the party that failed" do
    it "is not cured while the reparation is outstanding, and is once it is performed by the same party" do
      let es = failedAt10 <> [ fateAt FatePerformed 12 2 ]
      cured 11 es 1 `shouldBe` Right False
      cured 12 es 1 `shouldBe` Right True
    it "is not cured when someone else performed the reparation" do
      -- every entry of the norm names its party, as the machine writes them
      let es = ofNorm 2 (bearer "Bob") (failedAt10 <> [ fateAt FatePerformed 12 2 ])
      cured 12 es 1 `shouldBe` Right False
    it "is not cured when the reparation failed with nothing to repair it" do
      cured 12 (failedAt10 <> [ fateAt (FateFailed FailedToBreach) 12 2 ]) 1 `shouldBe` Right False
    it "a reparation that is itself repaired is a cure (the chained LEST)" do
      let es = failedAt10 <>
            [ fateAt (FateFailed FailedToLest) 12 2, child ViaLest 2 (armedAt 12 3), fateAt FatePerformed 15 3 ]
      cured 14 es 1 `shouldBe` Right False
      cured 15 es 1 `shouldBe` Right True
    it "is not cured once a declared BREACH in the continuation has been reached" do
      let es = failedAt10 <> [ fateAt FatePerformed 12 2, breachFrom 2 14 ]
      cured 13 es 1 `shouldBe` Right True
      cured 14 es 1 `shouldBe` Right False
    it "a failure that went straight to a breach, and a norm that did not fail, are not cured" do
      let es = [ armedAt 1 1, fateAt (FateFailed FailedToBreach) 10 1, armedAt 1 2, fateAt FatePerformed 3 2 ]
      cured 20 es 1 `shouldBe` Right False
      cured 20 es 2 `shouldBe` Right False
    it "a RAND of two reparations is cured only when both were performed by the party that failed" do
      let rand = failedAt10 <>
            [ within [9] (child ViaLest 1 (armedAt 10 3)), within [9] (fateAt FatePerformed 12 2)
            , within [9] (fateAt FatePerformed 13 3) ]
          -- norm 2 and 3 are both operands of compound 9, so give norm 2 the same chain
          es = map (\ e -> if e.neNorm == Just (ref 2) then within [9] e else e) rand
      cured 13 es 1 `shouldBe` Right True
      cured 12 es 1 `shouldBe` Right False
      let other = ofNorm 3 (bearer "Bob") es
      cured 13 other 1 `shouldBe` Right False
    it "a party the machine never forced stops the read instead of being guessed" do
      let es = ofNorm 2 (\ e -> e {neBearer = UnknownBearer}) (failedAt10 <> [ fateAt FatePerformed 12 2 ])
      cured 12 es 1 `shouldBe` Left (BearerNotKnown (ref 2) UnknownBearer)
    it "a MAY reparation that merely lapsed is not a repair: REPAIRED is false and UNCURED true (CURED card, condition 1)" do
      let es = failedAt10 <> [ modalled DMay (fateAt FateLapsed 12 2) ]
          topPay = (readPattern AnyBearer DMust "pay" ReadAnyBranch) {npBranch = TopLevel}
      cured 12 es 1 `shouldBe` Right False
      answerRead ReadRepaired 12 topPay es `shouldBe` Right False
      answerRead ReadUncured 12 topPay es `shouldBe` Right True
      -- a reparation that was performed is one
      answerRead ReadRepaired 12 topPay (failedAt10 <> [ fateAt FatePerformed 12 2 ]) `shouldBe` Right True
    it "a lapsed MAY whose own LEST reached a BREACH is not a cure" do
      let es = failedAt10 <> [ fateAt FateLapsed 12 2, breachFrom 2 12 ]
      cured 11 es 1 `shouldBe` Right False
      cured 12 es 1 `shouldBe` Right False
    it "an exercised MAY whose HENCE reached a BREACH is not a cure; with no BREACH it is" do
      cured 12 (failedAt10 <> [ fateAt FateExercised 12 2, breachFrom 2 12 ]) 1 `shouldBe` Right False
      cured 12 (failedAt10 <> [ fateAt FateExercised 12 2 ]) 1 `shouldBe` Right True
    it "a kept SHANT with nothing armed after it is a cure; one whose own LEST reached a BREACH is not" do
      cured 12 (failedAt10 <> [ fateAt FateKept 12 2 ]) 1 `shouldBe` Right True
      cured 12 (failedAt10 <> [ fateAt FateKept 12 2, breachFrom 2 12 ]) 1 `shouldBe` Right False
    it "a violated SHANT is a cure when its own LEST was performed by the failing party, and not when nothing was armed after it" do
      let repaired = failedAt10
            <> [ fateAt FateViolated 11 2, child ViaLest 2 (armedAt 11 3), fateAt FatePerformed 13 3 ]
      cured 13 repaired 1 `shouldBe` Right True
      cured 12 repaired 1 `shouldBe` Right False
      cured 13 (failedAt10 <> [ fateAt FateViolated 11 2 ]) 1 `shouldBe` Right False
    it "a breached compound among what a reparation armed is not a cure, whatever its operands say" do
      let es = failedAt10 <> [ fateAt FatePerformed 12 2, child ViaLest 1 (joinBreached 7 13) ]
      cured 12 es 1 `shouldBe` Right True
      cured 13 es 1 `shouldBe` Right False

  describe "N8 and N18: an ROR in a reparation is settled by the alternative that was fulfilled first" do
    -- norm 1 failed at 10; its LEST armed the two alternatives, norms 2 and 3 of compound 9
    let alternatives =
          [ armedAt 1 1, fateAt (FateFailed FailedToLest) 10 1
          , within [9] (child ViaLest 1 (armedAt 10 2)), within [9] (child ViaLest 1 (armedAt 10 3)) ]
        settled = alternatives <> [ child ViaLest 1 (joinFulfilled 9) ]
        winner = within [9] (fateAt FatePerformed 12 2)
    it "is a cure when the winner was the failing party's, whatever the other alternative did" do
      -- the other alternative failed first
      let loserFirst = settled <> [ within [9] (fateAt (FateFailed FailedToBreach) 11 3), winner ]
      cured 12 loserFirst 1 `shouldBe` Right True
      -- before the winner, nothing has settled the choice
      cured 11 loserFirst 1 `shouldBe` Right False
      -- the other alternative still armed
      cured 12 (settled <> [ winner ]) 1 `shouldBe` Right True
    it "is not a cure when the winner was someone else's" do
      cured 12 (ofNorm 2 (bearer "Bob") (settled <> [ winner ])) 1 `shouldBe` Right False
    it "is settled by the alternative fulfilled first, when both were" do
      -- norm 3 by Bob at 11, norm 2 by Alice at 12: Bob's settled it
      let bobFirst = ofNorm 3 (bearer "Bob") (settled <> [ winner, within [9] (fateAt FatePerformed 11 3) ])
      cured 12 bobFirst 1 `shouldBe` Right False
      -- the other way round, Alice's did
      let aliceFirst = settled <> [ within [9] (fateAt FatePerformed 11 2), within [9] (fateAt FatePerformed 12 3) ]
      cured 12 aliceFirst 1 `shouldBe` Right True
    it "cannot be read when no norm of the continuation was fulfilled, because the choice was settled by something the log does not say" do
      cured 13 settled 1 `shouldBe` Left (CompoundNoInstant (ref 9))
    it "is not a cure when both alternatives failed and the compound breached" do
      let es = alternatives
            <> [ within [9] (fateAt (FateFailed FailedToBreach) 11 2), within [9] (fateAt (FateFailed FailedToBreach) 12 3)
               , child ViaLest 1 (joinBreached 9 12) ]
      cured 12 es 1 `shouldBe` Right False
    it "cannot be read when an alternative is itself a compound, because nothing says which alternative won" do
      -- norm 2 was performed by the failing party, but norm 4, performed earlier, belongs to a
      -- compound (8) that is itself an alternative of 9, and may have settled it first
      let nested = settled <> [ winner, within [8, 9] (child ViaLest 1 (armedAt 10 4)), within [8, 9] (fateAt FatePerformed 11 4) ]
      cured 13 nested 1 `shouldBe` Left (CompoundNoInstant (ref 9))
    it "cannot be read when the alternative that breached is a compound and the other was performed: the breach is the loser's, and no group may answer before that is known" do
      -- norm 1 failed at 10; its LEST armed an ROR (9) of a compound (8) of norms 2 and 3, and norm 4.
      -- Norm 2 failed at 12 and the compound breached with it; norm 4 was performed at 15, and the
      -- ROR was fulfilled. Counting the compound's breach among the breaches the failure's own LEST
      -- reached read this as "not cured", and the group that would refuse was never looked at, since the
      -- conjunction over groups stops at the first no (review of #893, 2026-12-27)
      let nestedBreach =
            [ armedAt 1 1, fateAt (FateFailed FailedToLest) 10 1
            , within [8, 9] (child ViaLest 1 (armedAt 10 2)), within [8, 9] (child ViaLest 1 (armedAt 10 3))
            , within [9] (child ViaLest 1 (armedAt 10 4))
            , within [8, 9] (fateAt (FateFailed FailedToBreach) 12 2)
            , within [9] (child ViaLest 1 (joinBreached 8 12))
            , within [9] (fateAt FatePerformed 15 4)
            , child ViaLest 1 (joinFulfilled 9) ]
      cured 16 nestedBreach 1 `shouldBe` Left (CompoundNoInstant (ref 9))
      -- as at any instant after the failure: the answer does not turn on which group is read first
      for_ [10, 12, 14, 15] \ d -> cured d nestedBreach 1 `shouldBe` Left (CompoundNoInstant (ref 9))
      -- and with the ROR not fulfilled (nothing settled it) the compound's breach is read as before
      cured 16 (filter (\ e -> e.neFate /= FateJoinedFulfilled JoinOr) nestedBreach) 1 `shouldBe` Right False
    it "a reparation is owed although a compound the failed norm sits in has decided: that compound leaves it owing, not moot (found by a second program written from the specification, 2026-12-27)" do
      -- norm 1 sits inside compound 9, a RAND that breached at 0; it failed at 5 and its LEST armed
      -- norm 2. Norm 2 is "decided without" by compound 9 in the log's own terms, and was read as
      -- fulfilled: REPAIRED while it was owing, and "not repaired" once it was breached at 9
      let base = [ joinBreached 9 0, within [9] (armedAt 0 1), within [9] (fateAt (FateFailed FailedToLest) 5 1)
                 , within [9] (child ViaLest 1 (armedAt 5 2)) ]
      cured 5 base 1 `shouldBe` Right False
      cured 9 (base <> [ within [9] (fateAt (FateFailed FailedToBreach) 9 2) ]) 1 `shouldBe` Right False
      -- performed at 6: repaired as at 6 and after, and not as at 5
      let done = base <> [ within [9] (fateAt FatePerformed 6 2) ]
      cured 5 done 1 `shouldBe` Right False
      cured 6 done 1 `shouldBe` Right True
      cured 9 done 1 `shouldBe` Right True
    it "a norm left behind by a compound inside the reparation is still not part of the answer" do
      -- the reparation is an ROR (9) of norms 2 and 3; 2 was performed at 6 and settled it, and 3 is
      -- decided without by that compound: the repair holds
      let es = [ armedAt 1 1, fateAt (FateFailed FailedToLest) 5 1
               , within [9] (child ViaLest 1 (armedAt 5 2)), within [9] (child ViaLest 1 (armedAt 5 3))
               , within [9] (fateAt FatePerformed 6 2), child ViaLest 1 (joinFulfilled 9) ]
      cured 6 es 1 `shouldBe` Right True
    it "a declared BREACH that is one alternative of an ROR the other alternative fulfilled is a refusal, not a breach reached (found by a second program written from the specification, 2026-12-27)" do
      -- norm 1 failed at 1; its LEST armed an ROR (9) of a BREACH and norm 2, a MAY exercised at 3
      let ror = [ armedAt 0 1, fateAt (FateFailed FailedToLest) 1 1
                , (breachFrom 1 1) {neOperand = [(9, 0)]}
                , modalled DMay (within [9] (child ViaLest 1 (armedAt 1 2)))
                , modalled DMay (within [9] (fateAt FateExercised 3 2))
                , child ViaLest 1 (joinFulfilled 9) ]
      cured 4 ror 1 `shouldBe` Left (CompoundNoInstant (ref 9))
      -- the BREACH that is the reparation itself, in no compound, is a breach reached
      cured 4 [ armedAt 0 1, fateAt (FateFailed FailedToLest) 1 1, breachFrom 1 1 ] 1 `shouldBe` Right False
      -- and with the ROR not yet settled nothing is fulfilled, and nothing refuses
      cured 2 (filter (\ e -> e.neFate /= FateJoinedFulfilled JoinOr && e.neFate /= FateExercised) ror) 1 `shouldBe` Right False
    it "a compound alternative that breached, beside an alternative that was done, is a refusal even when it has no norm of its own to read" do
      -- the alternative is a RAND (8) of two literals that breached at 1; the other is norm 2, performed at 3
      let es = [ armedAt 0 1, fateAt (FateFailed FailedToLest) 1 1
               , within [9] (child ViaLest 1 (joinBreached 8 1))
               , within [9] (child ViaLest 1 (armedAt 1 2)), within [9] (fateAt FatePerformed 3 2)
               , child ViaLest 1 (joinFulfilled 9) ]
      cured 4 es 1 `shouldBe` Left (CompoundNoInstant (ref 9))
    it "a read as at an instant between a barrier's group deadline and the event that showed the miss is refused, and any other instant is as logged (legalese/l4-ide#1445)" do
      -- barrier 7 expired at its group deadline 1, and the event at 2 showed it; the breach it armed is
      -- logged at 1, so a read as at 1 saw a compound decided that the specification counts from 2
      let expired = (compound FateJoinExpired 7) {neEffective = Just 1, neObserved = Just 2}
          es = [ armedAt 0 1, expired ]
      states 1 anyNorm es `shouldBe` Left (BarrierMissNotPlaced (ref 7) 1 2)
      states 0 anyNorm es `shouldSatisfy` either (const False) (const True)
      states 2 anyNorm es `shouldSatisfy` either (const False) (const True)
      -- a miss shown at the event of its own deadline has no window
      states 1 anyNorm [ armedAt 0 1, (compound FateJoinExpired 7) {neEffective = Just 1, neObserved = Just 1} ] `shouldSatisfy` either (const False) (const True)
    it "a read as at an instant between a declared breach's logged instant and the event that showed the miss that armed it is refused (legalese/l4-ide#1445)" do
      -- norm 1 failed to its LEST at 3 and was shown by the event at 8; its LEST reached a BREACH that is
      -- logged at 3, though nothing could have shown it before 8
      let es = [ armedAt 0 1, (fateAt (FateFailed FailedToLest) 8 1) {neEffective = Just 3}, breachFrom 1 3 ]
      states 4 anyNorm es `shouldBe` Left (BreachLoggedEarly (ref 1) 3 8)
      states 2 anyNorm es `shouldSatisfy` either (const False) (const True)
      states 8 anyNorm es `shouldSatisfy` either (const False) (const True)
      -- a breach logged at the instant of its cause has no window
      states 4 anyNorm [ armedAt 0 1, (fateAt (FateFailed FailedToLest) 8 1) {neEffective = Just 3}, breachFrom 1 8 ] `shouldSatisfy` either (const False) (const True)
    it "a failure under a compound that was fulfilled by an ROR is a refusal, not a failure: the reader cannot tell it from one the compound made moot" do
      let es = settled <> [ within [9] (fateAt (FateFailed FailedToBreach) 11 3), winner ]
      states 12 anyNorm es `shouldBe` Left (CompoundNoInstant (ref 9))
    it "a barrier member's miss under a fulfilled ROR is a refusal as well: the ROR is not the innermost compound it sits in" do
      -- member 4 of barrier 8, inside the ROR 9, failed to the join at 12
      let es = [ within [8, 9] (armedAt 10 4), within [8, 9] (fateAt (FateFailed FailedToJoin) 12 4), joinFulfilled 9 ]
      states 12 anyNorm es `shouldBe` Left (CompoundNoInstant (ref 9))

  describe "N8 and N18: the alternative that settles an ROR is one that was fulfilled, not one whose first norm was performed" do
    let alternatives =
          [ armedAt 1 1, fateAt (FateFailed FailedToLest) 10 1
          , within [9] (child ViaLest 1 (armedAt 10 2)), within [9] (child ViaLest 1 (armedAt 10 3)) ]
        settled = alternatives <> [ child ViaLest 1 (joinFulfilled 9) ]
        performed t n = within [9] (fateAt FatePerformed t n)
    it "an alternative whose HENCE reached a BREACH did not settle the choice: the other one did" do
      -- norm 2 was performed at 11 and its HENCE was a BREACH; norm 3 was performed at 12
      let es = settled <> [ performed 11 2, breachFrom 2 11, performed 12 3 ]
      cured 11 es 1 `shouldBe` Right False
      cured 12 es 1 `shouldBe` Right True
      -- by someone else, it is not a cure
      cured 12 (ofNorm 3 (bearer "Bob") es) 1 `shouldBe` Right False
    it "an alternative whose HENCE norm was violated, with nothing after it, did not settle the choice, whoever performed it" do
      let es = settled <>
            [ performed 11 2
            , within [9] (child ViaHence 2 (modalled DMustNot (armedAt 11 4)))
            , within [9] (fateAt FateViolated 12 4)
            , performed 13 3 ]
          bobs = ofNorm 2 (bearer "Bob") es
      cured 13 bobs 1 `shouldBe` Right True
      cured 12 bobs 1 `shouldBe` Right False
    it "an alternative's own continuation, failed or still owed, is read by its own entries: it neither refuses nor settles" do
      let owed = settled <> [ performed 11 2, within [9] (child ViaHence 2 (armedAt 11 4)), performed 13 3 ]
          failedToo = owed <> [ within [9] (fateAt (FateFailed FailedToBreach) 12 4) ]
      cured 13 owed 1 `shouldBe` Right True
      cured 13 failedToo 1 `shouldBe` Right True
      cured 12 owed 1 `shouldBe` Right False
    it "the alternative that settled it may itself have failed and been repaired inside, which its own entries say without refusing" do
      let es = settled <>
            [ performed 11 2
            , within [9] (child ViaHence 2 (armedAt 11 4))
            , within [9] (fateAt (FateFailed FailedToLest) 12 4)
            , within [9] (child ViaLest 4 (armedAt 12 5))
            , performed 13 5 ]
      cured 13 es 1 `shouldBe` Right True
    it "two alternatives fulfilled, one of them only by a reparation, cannot be ordered, so the read refuses" do
      let es = settled <>
            [ performed 11 2
            , within [9] (fateAt (FateFailed FailedToLest) 11 3)
            , within [9] (child ViaLest 3 (armedAt 11 5))
            , performed 12 5 ]
      cured 12 es 1 `shouldBe` Left (CompoundNoInstant (ref 9))
    it "a known limit (X4): an alternative that is fulfilled only through its own reparation makes an earlier read refuse, where not-yet is knowable; a later read answers" do
      -- norm 2 failed at 12, its LEST armed norm 5, which was performed at 20
      let es = settled <>
            [ within [9] (fateAt (FateFailed FailedToLest) 12 2)
            , within [9] (child ViaLest 2 (armedAt 12 5))
            , performed 20 5 ]
      cured 15 es 1 `shouldBe` Left (CompoundNoInstant (ref 9))
      cured 20 es 1 `shouldBe` Right True
    it "two alternatives fulfilled at one instant by different parties cannot be told apart, so the read refuses; by the same party it answers" do
      let tied = settled <> [ performed 11 2, performed 11 3 ]
      cured 11 (ofNorm 3 (bearer "Bob") tied) 1 `shouldBe` Left (CompoundNoInstant (ref 9))
      cured 11 tied 1 `shouldBe` Right True
      cured 11 (ofNorm 2 (bearer "Bob") (ofNorm 3 (bearer "Bob") tied)) 1 `shouldBe` Right False

  describe "N4b: the four phrases over the entries (answerRead)" do
    -- every norm here is a MUST pay by Alice, so a pattern for it matches them all
    let pay = readPattern AnyBearer DMust "pay" ReadAnyBranch
        ask w d es = answerRead w d pay es
    it "OUTSTANDING is true while some matching norm has no fate, as at the instant" do
      ask ReadOutstanding 5 [ armedAt 1 1 ] `shouldBe` Right True
      let done = [ armedAt 1 1, fateAt FatePerformed 3 1 ]
      ask ReadOutstanding 2 done `shouldBe` Right True
      ask ReadOutstanding 5 done `shouldBe` Right False
    it "any matching norm is enough: one outstanding among others that are not" do
      ask ReadOutstanding 5 [ armedAt 1 1, fateAt FatePerformed 3 1, armedAt 1 2 ] `shouldBe` Right True
    it "EVER FAILED is true from the instant a MUST's LEST fired, cured or not, and a violated SHANT is not a failure" do
      ask ReadEverFailed 9 failedAt10 `shouldBe` Right False
      ask ReadEverFailed 10 failedAt10 `shouldBe` Right True
      ask ReadEverFailed 30 (failedAt10 <> [ fateAt FatePerformed 12 2 ]) `shouldBe` Right True
      let violated = [ modalled DMustNot (armedAt 1 1), modalled DMustNot (fateAt FateViolated 3 1) ]
      answerRead ReadEverFailed 9 (readPattern AnyBearer DMustNot "pay" ReadAnyBranch) violated `shouldBe` Right False
    it "UNCURED, and REPAIRED, follow N8's cure" do
      let repaired = failedAt10 <> [ fateAt FatePerformed 12 2 ]
      ask ReadUncured 11 repaired `shouldBe` Right True
      ask ReadRepaired 11 repaired `shouldBe` Right False
      ask ReadUncured 12 repaired `shouldBe` Right False
      ask ReadRepaired 12 repaired `shouldBe` Right True
      -- a norm that never failed is neither
      ask ReadUncured 30 [ armedAt 1 1, fateAt FatePerformed 3 1 ] `shouldBe` Right False
      ask ReadRepaired 30 [ armedAt 1 1, fateAt FatePerformed 3 1 ] `shouldBe` Right False
    describe "STATES B: every word against every state a norm of every modal can be in" do
      -- the nine words, each as at 20 over a norm armed at 1 and decided by the entries given;
      -- a table of the words that are true, and only those. The pattern reads the norms armed
      -- from the top level, so that a reparation a failure armed is not itself read.
      let allWords = [minBound .. maxBound] :: [ReadWord]
          top m = (readPattern AnyBearer m "pay" ReadAnyBranch) {npBranch = TopLevel}
          armed m = modalled m (armedAt 1 1)
          fate m f t n = modalled m (fateAt f t n)
          reparation m = child ViaLest 1 (modalled m (armedAt 10 2))
          table :: [(String, DeonticModal, [NormEntry], [ReadWord])]
          table =
            [ ("a MUST armed", DMust, [armed DMust], [ReadOutstanding])
            , ("a MUST performed", DMust, [armed DMust, fate DMust FatePerformed 5 1], [ReadPerformed])
            , ("a MUST failed to its LEST, the reparation owed", DMust
              , [armed DMust, fate DMust (FateFailed FailedToLest) 10 1, reparation DMust], [ReadEverFailed, ReadUncured])
            , ("a MUST failed to its LEST, the reparation performed", DMust
              , [armed DMust, fate DMust (FateFailed FailedToLest) 10 1, reparation DMust, fate DMust FatePerformed 12 2]
              , [ReadEverFailed, ReadRepaired])
            , ("a MUST failed to its LEST, the reparation failed too", DMust
              , [armed DMust, fate DMust (FateFailed FailedToLest) 10 1, reparation DMust, fate DMust (FateFailed FailedToBreach) 12 2]
              , [ReadEverFailed, ReadUncured])
            , ("a MUST failed to a breach", DMust, [armed DMust, fate DMust (FateFailed FailedToBreach) 10 1], [ReadEverFailed, ReadUncured])
            , ("a MUST failed to a join", DMust, [armed DMust, fate DMust (FateFailed FailedToJoin) 10 1], [ReadEverFailed, ReadUncured])
            , ("a DO armed", DDo, [armed DDo], [ReadOutstanding])
            , ("a DO performed", DDo, [armed DDo, fate DDo FatePerformed 5 1], [ReadPerformed])
            , ("a DO failed", DDo, [armed DDo, fate DDo (FateFailed FailedToBreach) 10 1], [ReadEverFailed, ReadUncured])
            , ("a MAY armed", DMay, [armed DMay], [ReadOutstanding])
            , ("a MAY exercised", DMay, [armed DMay, fate DMay FateExercised 5 1], [ReadExercised])
            , ("a MAY lapsed", DMay, [armed DMay, fate DMay FateLapsed 10 1], [ReadLapsed])
            , ("a SHANT armed", DMustNot, [armed DMustNot], [ReadOutstanding])
            , ("a SHANT violated", DMustNot, [armed DMustNot, fate DMustNot FateViolated 5 1], [ReadViolated])
            , ("a SHANT kept", DMustNot, [armed DMustNot, fate DMustNot FateKept 10 1], [ReadKept])
            ]
          -- the pattern reads a DO as a MUST, as a rule's own is written
          patternFor = \ case { DDo -> DMust; m -> m }
      for_ table \ (name, m, es, truths) ->
        it (name <> ": the words that are true at 20, and no other") do
          let trueAt d = [ w | w <- allWords, answerRead w d (top (patternFor m)) es == Right True ]
          trueAt 20 `shouldBe` filter (`elem` truths) allWords
      for_ table \ (name, m, es, _) ->
        it (name <> ": before it was armed no word is true") do
          [ w | w <- allWords, answerRead w 0 (top (patternFor m)) es /= Right False ] `shouldBe` []
      for_ table \ (name, m, es, _) ->
        it (name <> ": between its arming and its first fate only OUTSTANDING is true") do
          let fates = [ t | e <- es, e.neNorm == Just (ref 1), e.neFate /= FateArmed, Just t <- [e.neObserved] ]
          for_ (take 1 (sort fates)) \ t0 ->
            [ w | w <- allWords, answerRead w (t0 - 1) (top (patternFor m)) es == Right True ] `shouldBe` [ReadOutstanding]

    it "UNDER LEST and UNDER HENCE narrow the pattern to the norms armed that way" do
      let reparation = readPattern AnyBearer DMust "pay" ReadUnderLest
          fresh = readPattern AnyBearer DMust "pay" ReadUnderHence
      -- norm 1 is outstanding, norm 2 (armed by a LEST) is performed
      let es = [ armedAt 1 1, child ViaLest 3 (armedAt 1 2), fateAt FatePerformed 4 2 ]
      answerRead ReadOutstanding 5 reparation es `shouldBe` Right False
      answerRead ReadOutstanding 5 pay es `shouldBe` Right True
      answerRead ReadOutstanding 5 fresh es `shouldBe` Right False
    it "a refusal of the reader is the answer's refusal, never False" do
      let written = [ (armedAt 1 1) {neBearer = WrittenBearer "Alice"} ]
      answerRead ReadOutstanding 5 (readPattern (BearerIs "Alice") DMust "pay" ReadAnyBranch) written
        `shouldBe` Left (BearerNotKnown (ref 1) (WrittenBearer "Alice"))

  -- #1450, remedy 1: a read that matches no norm of the log is no read of a compound's outcome
  describe "patternCouldMatch: whether some norm of the log could be what the pattern means" do
    let pat who = readPattern who DMust "pay" ReadAnyBranch
        alicePay = [ armedAt 1 1 ]
    it "matches a norm of the action and modal, for any party, or for the party named" do
      patternCouldMatch (pat AnyBearer) alicePay `shouldBe` True
      patternCouldMatch (pat (BearerIs "Alice")) alicePay `shouldBe` True
    it "does not match another party's norm, nor another action, nor another modal" do
      patternCouldMatch (pat (BearerIs "Bob")) alicePay `shouldBe` False
      patternCouldMatch (readPattern AnyBearer DMust "ship" ReadAnyBranch) alicePay `shouldBe` False
      patternCouldMatch (readPattern AnyBearer DMay "pay" ReadAnyBranch) alicePay `shouldBe` False
    it "does not match a log with no norm in it" do
      patternCouldMatch (pat AnyBearer) [] `shouldBe` False
    it "may match a norm whose party is not yet known, or only known as written: the read must still be asked" do
      patternCouldMatch (pat (BearerIs "Bob")) [ (armedAt 1 1) {neBearer = UnknownBearer} ] `shouldBe` True
      patternCouldMatch (pat (BearerIs "Bob")) [ (armedAt 1 1) {neBearer = WrittenBearer "who"} ] `shouldBe` True
    it "does not match a norm of nobody when a party is named" do
      patternCouldMatch (pat (BearerIs "Bob")) [ (armedAt 1 1) {neBearer = NobodyBearer} ] `shouldBe` False
    it "takes the party from any entry of the norm: one entry that knows it decides" do
      let es = [ (armedAt 1 1) {neBearer = UnknownBearer}, (fateAt FatePerformed 3 1) {neBearer = KnownBearer "Alice"} ]
      patternCouldMatch (pat (BearerIs "Bob")) es `shouldBe` False
      patternCouldMatch (pat (BearerIs "Alice")) es `shouldBe` True
    it "UNDER LEST and UNDER HENCE match only a norm armed that way" do
      let byLest = [ armedAt 1 1, child ViaLest 1 (armedAt 2 2) ]
      patternCouldMatch (readPattern AnyBearer DMust "pay" ReadUnderLest) byLest `shouldBe` True
      patternCouldMatch (readPattern AnyBearer DMust "pay" ReadUnderHence) byLest `shouldBe` False
      patternCouldMatch (readPattern AnyBearer DMust "pay" ReadUnderLest) alicePay `shouldBe` False
    it "does not look at the instant: a norm armed after the read's instant still counts, so the check stays on" do
      patternCouldMatch (pat AnyBearer) [ armedAt 50 1 ] `shouldBe` True
    it "one norm among several that could match is enough" do
      patternCouldMatch (pat (BearerIs "Bob")) [ armedAt 1 1, bearer "Bob" (armedAt 2 2) ] `shouldBe` True
  -- #1450, remedy 4 (NORM-LOG-SPEC N18, ruled 2026-10-26): after a choice settles, a norm on
  -- the side that lost is not outstanding, and its failure is neither counted nor cured; a
  -- read made before the settle sees it as it stood. Four words skip it; the others count it
  -- as built. The settle is the 'Drop', and its instant places it.
  describe "N18: a norm on a side that a settle dropped (#1450, remedy 4)" do
    -- an ROR (compound 9, scope 1): the left side is norm 1 (Alice), the right is norm 2 (Bob).
    -- Alice's side settled it at 3, so Bob's side lost
    let onSide i = \ e -> e {neOperand = [(1, i)]}
        alice = within [9] . onSide 0
        bob = within [9] . onSide 1 . bearer "Bob"
        settledAt3 = (joinFulfilled 9) {neObserved = Just 3}
        base = [ alice (armedAt 0 1), alice (fateAt FatePerformed 3 1), bob (armedAt 0 2), settledAt3 ]
        pay = readPattern (BearerIs "Bob") DMust "pay" ReadAnyBranch
        dropped = [MkDrop 1 1 (Just 3)]
        ask w d es = answerReadWith dropped w d pay es
    it "OUTSTANDING: the loser's norm is outstanding before the settle was shown and not after" do
      ask ReadOutstanding 2 base `shouldBe` Right True
      ask ReadOutstanding 3 base `shouldBe` Right False
      ask ReadOutstanding 30 base `shouldBe` Right False
    it "EVER FAILED: a miss the loser made before the settle counts for a read before it, and not after" do
      let missed = base <> [ bob (fateAt (FateFailed FailedToBreach) 2 2) ]
      ask ReadEverFailed 2 missed `shouldBe` Right True
      ask ReadEverFailed 3 missed `shouldBe` Right False
      ask ReadEverFailed 30 missed `shouldBe` Right False
    it "UNCURED and REPAIRED: a failure on the side that lost is neither" do
      let missed = base <> [ bob (fateAt (FateFailed FailedToBreach) 2 2) ]
      ask ReadUncured 2 missed `shouldBe` Right True
      ask ReadUncured 30 missed `shouldBe` Right False
      ask ReadRepaired 30 missed `shouldBe` Right False
    it "a miss on the side that won counts after the settle: the side's own entries are not a loser's" do
      let alicePay = readPattern (BearerIs "Alice") DMust "pay" ReadAnyBranch
          missed = [ alice (armedAt 0 1), alice (fateAt (FateFailed FailedToLest) 2 1)
                   , alice (child ViaLest 1 (armedAt 2 3)), alice (child ViaLest 1 (fateAt FatePerformed 3 3)), settledAt3 ]
      answerReadWith dropped ReadEverFailed 30 alicePay missed `shouldBe` Right True
    it "the other words count the loser, as built: PERFORMED is true of a norm the loser performed before the settle" do
      let done = base <> [ bob (fateAt FatePerformed 1 2) ]
      answerReadWith dropped ReadPerformed 30 pay done `shouldBe` Right True
    it "VIOLATED is not skipped: a violated ban on the side that lost still refuses, by name" do
      let ban = readPattern (BearerIs "Bob") DMustNot "pay" ReadAnyBranch
          violated = [ alice (armedAt 0 1), alice (fateAt FatePerformed 3 1), settledAt3
                     , bob (modalled DMustNot (armedAt 0 2)), bob (modalled DMustNot (fateAt FateViolated 2 2)) ]
      answerReadWith dropped ReadViolated 30 ban violated `shouldBe` Left (LostSideMiss (ref 2) (ref 9))
      answerReadWith dropped ReadViolated 2 ban violated `shouldBe` Right True
    it "a settle whose instant is not known, or a fulfilment with none, still refuses as before" do
      let unplaced = [ alice (armedAt 0 1), alice (fateAt FatePerformed 3 1), bob (armedAt 0 2), joinFulfilled 9 ]
      answerReadWith [MkDrop 1 1 Nothing] ReadOutstanding 30 pay unplaced `shouldBe` Left (CompoundNoInstant (ref 9))
