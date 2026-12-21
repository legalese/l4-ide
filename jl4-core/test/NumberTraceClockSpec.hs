{-# LANGUAGE OverloadedStrings #-}
-- | legalese/l4-ide#1135: the one clock that @l4 run@ says beside a number
-- trace's residual is said only when every obligation of the residual stands
-- at it. The black-box side (the line itself, in each surface) is
-- @CliTest.NumberTraceClock@; no trace has been found whose obligations
-- disagree, so the refusal to say a clock for those that do is read here.
module NumberTraceClockSpec (spec) where

import Test.Hspec

import L4.EvaluateLazy (agreedClock)

spec :: Spec
spec = describe "the clock said beside a number trace's residual (#1135)" do
  it "says nothing when no obligation is left" do
    agreedClock [] `shouldBe` Nothing
  it "says the clock of one obligation" do
    agreedClock [Just 6] `shouldBe` Just (Just 6)
  it "says the clock the obligations of a RAND or ROR share" do
    agreedClock [Just 5, Just 5, Just 5] `shouldBe` Just (Just 5)
  it "says a decimal clock as it is" do
    agreedClock [Just 1.5, Just 1.5] `shouldBe` Just (Just 1.5)
  it "says no clock when the obligations stand at different clocks, in either order" do
    agreedClock [Just 2, Just 4] `shouldBe` Just Nothing
    agreedClock [Just 4, Just 2] `shouldBe` Just Nothing
  it "says no clock when one obligation's was not read" do
    agreedClock [Just 2, Nothing] `shouldBe` Just Nothing
    agreedClock [Nothing, Just 2] `shouldBe` Just Nothing
    agreedClock [Nothing] `shouldBe` Just Nothing
