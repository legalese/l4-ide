module BooleanDecisionQuerySpec (spec) where

import L4.Decision.BooleanDecisionQuery
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Test.Hspec

spec :: Spec
spec = do
  describe "compileDecisionQuery" do
    it "supports absorption: x ∨ (x ∧ y) has support {x}" do
      let expr = BOr [BVar ("x" :: String), BAnd [BVar "x", BVar "y"]]
          c = compileDecisionQuery ["x", "y"] expr
          r = queryDecision c Map.empty
      r.determined `shouldBe` Nothing
      r.support `shouldBe` Set.fromList ["x"]
      r.ranked `shouldBe` ["x"]

    it "restriction makes support shrink: (x ∨ y) with x=true is determined" do
      let expr = BOr [BVar ("x" :: String), BVar "y"]
          c = compileDecisionQuery ["x", "y"] expr
          rTrue = queryDecision c (Map.fromList [("x", True)])
          rFalse = queryDecision c (Map.fromList [("x", False)])
      rTrue.determined `shouldBe` Just True
      rTrue.support `shouldBe` Set.empty
      rFalse.determined `shouldBe` Nothing
      rFalse.support `shouldBe` Set.fromList ["y"]

  describe "planRoute" do
    let yesNo v = [Map.fromList [(v, True)], Map.fromList [(v, False)]]
        plan expr order known qs =
          planRoute defaultRouteBudget (compileDecisionQuery order expr) (Map.fromList known) qs

    it "has nothing to ask once the bindings settle the formula" do
      plan (BAnd [BVar ("x" :: String), BVar "y"]) ["x", "y"] [("x", False)] [yesNo "x", yesNo "y"]
        `shouldBe` RouteDecided

    it "asks x ∧ y in two questions at most and one at least" do
      -- whichever is asked, a FALSE settles it: one question at least
      plan (BAnd [BVar ("x" :: String), BVar "y"]) ["x", "y"] [] [yesNo "x", yesNo "y"]
        `shouldBe` RoutePlanned 0 2 1
      plan (BOr [BAnd [BVar ("x" :: String), BVar "y"], BAnd [BVar "x", BVar "z"]]) ["x", "y", "z"] [] [yesNo "x", yesNo "y", yesNo "z"]
        `shouldBe` RoutePlanned 0 3 1

    it "asks a choice among lanes as one question" do
      -- the first lane of three that holds decides: a holds, b needs y, c fails
      let lanes = [Map.fromList [("a", True), ("b", False)], Map.fromList [("a", False), ("b", True)], Map.fromList [("a", False), ("b", False)]]
          expr = BOr [BVar ("a" :: String), BAnd [BNot (BVar "a"), BVar "b", BVar "y"]]
      plan expr ["a", "b", "y"] [] [yesNo "y", lanes]
        `shouldBe` RoutePlanned 1 2 1

    it "breaks a tie on the worst case by the luckiest answer, then by order" do
      -- x ∧ (y ∨ z): asking x or y first both take three at worst, but
      -- x = FALSE settles it at once
      let expr = BAnd [BVar ("x" :: String), BOr [BVar "y", BVar "z"]]
      plan expr ["x", "y", "z"] [] [yesNo "y", yesNo "x", yesNo "z"]
        `shouldBe` RoutePlanned 1 3 1
      -- x ∨ y: either first, two at worst and one at best: the first listed
      plan (BOr [BVar ("x" :: String), BVar "y"]) ["x", "y"] [] [yesNo "y", yesNo "x"]
        `shouldBe` RoutePlanned 0 2 1

    it "drops an answer that disagrees with what is known" do
      -- b is known FALSE, so the lane that makes it TRUE, and a FALSE, cannot
      -- be chosen: the choice cannot settle the formula at once, and y can
      let lanes = [Map.fromList [("a", True), ("b", False)], Map.fromList [("a", False), ("b", True)]]
          expr = BAnd [BVar ("a" :: String), BVar "y"]
      plan expr ["a", "b", "y"] [("b", False)] [lanes, yesNo "y"]
        `shouldBe` RoutePlanned 1 2 1
      plan expr ["a", "b", "y"] [] [lanes, yesNo "y"]
        `shouldBe` RoutePlanned 0 2 1

    it "counts a formula that depends on a stop alone as settled" do
      -- a stops evaluation (the result is s, which no question asks); else y
      -- decides
      let expr = BOr [BAnd [BVar ("a" :: String), BVar "s"], BAnd [BNot (BVar "a"), BVar "y"]]
          compiled = compileDecisionQuery ["a", "y", "s"] expr
      planRouteWith (Set.fromList ["s"]) defaultRouteBudget compiled Map.empty [yesNo "a", yesNo "y"]
        `shouldBe` RoutePlanned 0 2 1
      planRouteWith (Set.fromList ["s"]) defaultRouteBudget compiled (Map.fromList [("a", True)]) [yesNo "a", yesNo "y"]
        `shouldBe` RouteDecided
      -- without it, a stop is never settled
      planRoute defaultRouteBudget compiled Map.empty [yesNo "a", yesNo "y"]
        `shouldBe` RouteOverBudget

    it "gives up past its budget" do
      let vars = [ "v" <> show i | i <- [1 .. 12 :: Int] ]
          expr = BOr [ BAnd [BVar a, BVar b] | (a, b) <- zip vars (drop 6 vars) ]
          compiled = compileDecisionQuery vars expr
      planRoute (RouteBudget {maxSupport = 40, maxStates = 5}) compiled Map.empty (map yesNo vars)
        `shouldBe` RouteOverBudget
      planRoute (RouteBudget {maxSupport = 4, maxStates = 20000}) compiled Map.empty (map yesNo vars)
        `shouldBe` RouteOverBudget
