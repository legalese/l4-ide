{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | "L4.Prove.Apart": what the questions are that an assertion is asked in, and
-- when it is not asked in parts. That their answers are those of the question as a
-- whole is for a solver to say: jl4/tests-cli/CliTest/Prove.hs asks z3.
module ProveApartSpec (spec) where

import Data.Either (isLeft)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import Test.Hspec

import L4.Prove.Apart
import L4.Prove.LowerOurs (Parts (..))
import L4.Prove.Smt (SExpr (..), parseSExprs, renderScript)

spec :: Spec
spec = describe "an assertion asked in parts" do
  it "is asked for the claim by itself, and for each rule that can fail after those it calls" do
    let a = apartOf ordinary
    text a.apClaim `shouldSatisfy` has "(assert (not (|l4.late| (|l4_g| |l4_x|))))"
    text a.apClaim `shouldSatisfy` lacks ["l4def_"]
    map (.rqRule) a.apRules `shouldBe` ["f", "g"]
  it "asks of a rule whether it gives a value for every input, and a real one" do
    let f = firstAsked (apartOf ordinary)
    text f `shouldSatisfy` has "(declare-const |l4p_d| |D|)"
    text f `shouldSatisfy` has "(assert (|real| |l4p_d|))"
    text f `shouldSatisfy` has "(assert (not (and (|l4def_f| |l4p_d| true) (|real| (|next| |l4p_d|)))))"
  -- the rule's question must hold wherever the rule is read, so what this assertion
  -- supposes is no part of it, and nor is any rule that calls it
  it "says nothing in it of the assertion, or of what calls the rule" do
    let f = firstAsked (apartOf ordinary)
    text f `shouldSatisfy` lacks ["l4_g", "l4def_g", "l4.late", "l4_x"]
  it "uses what is proved of the rules that a rule calls, and only what is" do
    let a = apartOf ordinary
        (_, proved, unproved) = rule 0 a nothingKnown
        question known = let (q, _, _) = rule 1 a known in q
    -- g is f of f, so with f proved there is nothing left to ask of it
    question proved `shouldBe` Nothing
    fmap text (question unproved) `shouldSatisfy` maybe False (has "(|l4def_f| (|l4_f| |l4p_d|) (|l4def_f| |l4p_d| |l4pd_d|))")
  it "asks last whether anything else fails, and nothing where the rules are enough" do
    let a = apartOf ordinary
        known = foldl (\k q -> let (_, k', _) = q.rqAsk k in k') nothingKnown a.apRules
    a.apExists known `shouldBe` Nothing
    fmap text (a.apExists nothingKnown) `shouldSatisfy` maybe False (has "(assert (not (|l4def_g| |l4_x| true)))")
  it "lets a rule read an input it is not handed, of which only that its date is real is said" do
    let a = apartOf unhanded
        f = firstAsked a
    text f `shouldSatisfy` has "(declare-const |l4_m| Int)"
    text f `shouldSatisfy` lacks ["(<= |l4_m| 12)"]
    text f `shouldSatisfy` has "(assert (|real| |l4_x|))"
  it "may have a condition of its own beside what it asks, with a name and several parts" do
    let named = "(let ((c (and (< 1 (|n| |l4_x|)) (and (< 2 (|n| |l4_x|)) true)))) (ite c (|l4def_g| |l4_x| true) true))"
        a = apartOf ordinary { ptDefined = one named }
        known = foldl (\k q -> let (_, k', _) = q.rqAsk k in k') nothingKnown a.apRules
    fmap text (a.apExists known) `shouldSatisfy` maybe False (has "(let ((c (and (< 1 (|n| |l4_x|)) (and (< 2 (|n| |l4_x|)) true)))) (ite c (|real| |l4_x|) true))")
  describe "is not" do
    it "one in which nothing can fail" do
      notAsked ordinary { ptDefined = Atom "true" }
      -- nor one that reads a rule that gives a value wherever its argument exists
      notAsked ordinary
        { ptHead = script "(declare-const |l4_x| |D|)\n(define-fun |l4_h| ((|l4p_d| |D|)) Int 1)\n(define-fun |l4def_h| ((|l4p_d| |D|) (|l4pd_d| Bool)) Bool |l4pd_d|)"
        , ptGoal = one "(= (|l4_h| |l4_x|) 1)", ptDefined = one "(|l4def_h| |l4_x| true)" }
    -- where a stronger thing does not make the whole stronger, what is proved
    -- would not be what is asked
    it "one that reads whether a value exists where it cannot be said by what is enough for it" do
      let with d = isLeft (apart ordinary { ptDefined = one d })
      with "(not (|l4def_g| |l4_x| true))" `shouldBe` True
      with "(=> (|l4def_g| |l4_x| true) (|l4.late| |l4_x|))" `shouldBe` True
      with "(ite (|l4def_g| |l4_x| true) true false)" `shouldBe` True
      with "(= (|l4def_g| |l4_x| true) true)" `shouldBe` True
      with "(let ((e (|l4def_g| |l4_x| true))) (not e))" `shouldBe` True
      with "(=> (|l4.late| |l4_x|) (|l4def_g| |l4_x| true))" `shouldBe` False
      with "(let ((e (|l4def_g| |l4_x| true))) (and e (|l4.late| |l4_x|)))" `shouldBe` False
    it "one with a rule that reads in such a place whether its argument exists" do
      notAsked ordinary { ptHead = script "(define-fun |l4_h| ((|l4p_a| Int)) Int |l4p_a|)\n(define-fun |l4def_h| ((|l4p_a| Int) (|l4pd_a| Bool)) Bool (not |l4pd_a|))" }
    it "one whose claim, or a rule's value, reads whether another value exists" do
      notAsked ordinary { ptGoal = one "(|l4def_g| |l4_x| true)" }
      notAsked ordinary { ptHead = ordinary.ptHead <> script "(define-fun |l4_h| ((|l4p_d| |D|)) |D| (ite (|l4def_f| |l4p_d| true) |l4p_d| (|next| |l4p_d|)))" }
 where
  notAsked p = isLeft (apart p) `shouldBe` True
  has t s = t `Text.isInfixOf` s
  lacks ts s = not (any (`Text.isInfixOf` s) ts)
  text = renderScript
  rule n a known = case drop n a.apRules of
    q : _ -> q.rqAsk known
    [] -> error "there is no such rule"
  firstAsked a = case rule 0 a nothingKnown of
    (Just f, _, _) -> f
    _ -> error "nothing is asked of the first rule"
  apartOf = either (error . Text.unpack) id . apart

script :: Text -> [SExpr]
script = either (error . Text.unpack) id . parseSExprs

one :: Text -> SExpr
one t = case script t of
  [e] -> e
  _ -> error "one term"

-- | Two rules on a type @D@ of which some values are real: @f@, which gives the
-- next, if there is one, and @g@, which is @f@ twice.
ordinary :: Parts
ordinary = Parts
  { ptHead = script
      "(declare-datatypes ((|D| 0)) (((|mk| (|n| Int)))))\n\
      \(define-fun |real| ((x |D|)) Bool (<= 0 (|n| x)))\n\
      \(define-fun |next| ((x |D|)) |D| (|mk| (+ (|n| x) 1)))\n\
      \(define-fun |l4.late| ((x |D|)) Bool (< 5 (|n| x)))\n\
      \(declare-const |l4_x| |D|)\n\
      \(define-fun |l4_f| ((|l4p_d| |D|)) |D| (|next| |l4p_d|))\n\
      \(define-fun |l4def_f| ((|l4p_d| |D|) (|l4pd_d| Bool)) Bool (and |l4pd_d| (|real| (|next| |l4p_d|))))\n\
      \(define-fun |l4_g| ((|l4p_d| |D|)) |D| (|l4_f| (|l4_f| |l4p_d|)))\n\
      \(define-fun |l4def_g| ((|l4p_d| |D|) (|l4pd_d| Bool)) Bool (|l4def_f| (|l4_f| |l4p_d|) (|l4def_f| |l4p_d| |l4pd_d|)))"
  , ptInputs = script "(assert (|real| |l4_x|))"
  , ptFacts = []
  , ptGoal = one "(|l4.late| (|l4_g| |l4_x|))"
  , ptDefined = one "(|l4def_g| |l4_x| true)"
  , ptRules = Map.fromList [("|l4_f|", "f"), ("|l4_g|", "g")]
  , ptReal = \sort e -> if sort == Atom "|D|" then Just (SList [Atom "|real|", e]) else Nothing
  }

-- | A rule that reads two inputs of the section, and an assertion that supposes
-- something of one of them.
unhanded :: Parts
unhanded = ordinary
  { ptHead = script
      "(declare-datatypes ((|D| 0)) (((|mk| (|n| Int)))))\n\
      \(define-fun |real| ((x |D|)) Bool (<= 0 (|n| x)))\n\
      \(declare-const |l4_m| Int)\n\
      \(declare-const |l4_x| |D|)\n\
      \(define-fun |l4_f| () Int (+ |l4_m| (|n| |l4_x|)))\n\
      \(define-fun |l4def_f| () Bool (<= |l4_m| (|n| |l4_x|)))"
  , ptGoal = one "(=> (<= |l4_m| 12) (<= 0 |l4_f|))"
  , ptDefined = one "(=> (<= |l4_m| 12) |l4def_f|)"
  , ptRules = Map.fromList [("|l4_f|", "f")]
  }
