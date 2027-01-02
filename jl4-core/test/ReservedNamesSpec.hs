-- | The names under which the machine keeps what a duty carries with it: one
-- constructor each, and no two of them the same name.
module ReservedNamesSpec (spec) where

import qualified Base.Set as Set

import L4.EvaluateLazy.ReservedNames (Reserved, endingUnique, reserved)
import L4.Syntax (Unique (..))

import Test.Hspec

spec :: Spec
spec = describe "the machine's reserved names" do
  let names = map reserved [minBound .. maxBound :: Reserved]
  it "are all different" $
    Set.size (Set.fromList names) `shouldBe` length names
  it "are of a sort of their own, apart from the marks of an ending" $
    [ n.sort | n <- names <> [ endingUnique kind 1 | kind <- "moi" ], n.sort == 'l' ] `shouldBe` map (const 'l') names
