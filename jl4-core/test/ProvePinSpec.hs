-- | How "L4.Prove.Pin" reads the two z3 versions and compares them.
module ProvePinSpec (spec) where

import Base
import Test.Hspec

import L4.Prove.Pin (olderZ3Line, pinVersion, pinnedZ3, z3Version)

spec :: Spec
spec = describe "the pinned z3" do
  it "is embedded where etc/z3.pin is there, as in this tree" do
    pinnedZ3 `shouldSatisfy` isJust

  it "reads the version line of a pin file, and z3's own answer" do
    pinVersion "# version 1.2.3\nversion 4.15.4\nlicence x y\n" `shouldBe` Just [4, 15, 4]
    pinVersion "licence x y\n" `shouldBe` Nothing
    z3Version "Z3 version 4.8.12 - 64 bit" `shouldBe` Just [4, 8, 12]
    z3Version "Z3 version 4.8.x - 64 bit" `shouldBe` Nothing
    z3Version "stub-z3 version 0" `shouldBe` Nothing

  it "compares versions as numbers, component by component" do
    let older said = isJust (olderZ3Line (Just [4, 15, 4]) said)
    map (older . ("Z3 version " <>)) ["4.8.12", "4.15.3", "3.99.99"] `shouldBe` [True, True, True]
    map (older . ("Z3 version " <>)) ["4.15.4", "4.15.4.0", "4.16.0", "10.0.0"] `shouldBe` [False, False, False, False]
    olderZ3Line Nothing "Z3 version 4.8.12" `shouldBe` Nothing
