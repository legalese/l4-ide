{-# LANGUAGE OverloadedStrings #-}
-- | Instants on a dated trace's clock (Time Units card U4, accepted by Meng
-- 2026-12-02): how 'L4.Instant' prints them, and the guard that refuses a
-- date where the machine expects a day serial, on a dated trace only.
module InstantSpec (spec) where

import Base (local)
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.EvaluateLazy (resolveEvalConfig, runEvalAction)
import L4.EvaluateLazy.Machine (EvalState (..), datedClockGuard)
import L4.Evaluate.ValueLazy (Value (..))
import L4.Instant
import L4.TracePolicy (apiDefaultPolicy)


spec :: Spec
spec = describe "L4.Instant (Time Units U4)" do
  describe "renderDatedInstant" do
    -- the ruling's own example
    it "prints 30 June 2026 as a Tuesday" do
      renderDatedInstant (serial 2026 6 30) `shouldBe` "2026-06-30, Tuesday"
    -- each weekday read from the date, never from the serial modulo 7: one
    -- date per weekday, each checked against a calendar, not against this code
    it "names every weekday from the date" do
      map (\ (y, m, d) -> renderDatedInstant (serial y m d))
        [ (2026, 6, 29), (2026, 6, 30), (2026, 7, 1), (2026, 7, 2), (2026, 7, 3), (2026, 7, 4), (2026, 7, 5) ]
        `shouldBe`
        [ "2026-06-29, Monday", "2026-06-30, Tuesday", "2026-07-01, Wednesday", "2026-07-02, Thursday"
        , "2026-07-03, Friday", "2026-07-04, Saturday", "2026-07-05, Sunday" ]
    it "names the weekday of dates far from 2026" do
      map (\ (y, m, d) -> renderDatedInstant (serial y m d)) [ (1, 1, 1), (1970, 1, 1), (2000, 1, 1) ]
        `shouldBe` [ "0001-01-01, Monday", "1970-01-01, Thursday", "2000-01-01, Saturday" ]
    it "adds the time of day, in UTC, to an instant that is not a whole day" do
      renderDatedInstant (serial 2026 6 30 + 1 / 2) `shouldBe` "2026-06-30, Tuesday, 12:00 UTC"
    it "shows seconds only when there are some" do
      renderDatedInstant (serial 2026 6 30 + 3661 / 86400) `shouldBe` "2026-06-30, Tuesday, 01:01:01 UTC"
    it "shows a fraction of a second without trailing zeros" do
      renderDatedInstant (serial 2026 6 30 + (3661 + 1 / 4) / 86400) `shouldBe` "2026-06-30, Tuesday, 01:01:01.25 UTC"

  describe "renderInstant" do
    it "prints a number trace's instant as the number it is" do
      renderInstant NumberClock 43 `shouldBe` "43"
      renderInstant NumberClock (serial 2026 6 30) `shouldBe` "740161"
    it "prints a dated trace's instant as a date" do
      renderInstant DatedClock (serial 2026 6 30) `shouldBe` "2026-06-30, Tuesday"

  describe "the day serial" do
    -- what DATE_SERIAL computes (doc/reference/builtins/README.md), and the
    -- numbers the AFTER page's own trace prints (jl4/examples/lts/expected/after-example.txt)
    it "is 365 on 1 January of year 1, and 740161 on 30 June 2026" do
      dayNumberFromDay (fromGregorian 1 1 1) `shouldBe` 365
      dayNumberFromDay (fromGregorian 2026 6 30) `shouldBe` 740161
    it "goes to UTC and back unchanged" do
      map (serialFromUTCTime . serialToUTCTime) [serial 2026 6 30, serial 2026 6 30 + 1 / 4, serial 1 1 1 + 3 / 8]
        `shouldBe` [serial 2026 6 30, serial 2026 6 30 + 1 / 4, serial 1 1 1 + 3 / 8]

  -- D5a, with GM's note (b) of 2026-12-03: on a dated trace a date where a
  -- clock should be is refused; on a number trace the sites that skip a clock
  -- that is not a number skip it exactly as before
  describe "datedClockGuard" do
    cfg <- runIO (resolveEvalConfig (Just fixedNow) apiDefaultPolicy)
    let guardOn clock v = runEvalAction cfg (local (\ st -> st {traceClock = clock}) (datedClockGuard "the clock" v))
        isLeft' = either (const True) (const False)
    it "refuses a DATE clock on a dated trace" do
      r <- guardOn DatedClock (ValDate (fromGregorian 2026 6 30))
      isLeft' r `shouldBe` True
    it "refuses a DATETIME clock on a dated trace" do
      r <- guardOn DatedClock (ValDateTime fixedNow "UTC")
      isLeft' r `shouldBe` True
    it "says nothing about a DATE clock on a number trace" do
      r <- guardOn NumberClock (ValDate (fromGregorian 2026 6 30))
      isLeft' r `shouldBe` False
    it "says nothing about a number clock on either" do
      a <- guardOn DatedClock (ValNumber (serial 2026 6 30))
      b <- guardOn NumberClock (ValNumber 5)
      map isLeft' [a, b] `shouldBe` [False, False]
 where
  serial :: Integer -> Int -> Int -> Rational
  serial y m d = fromInteger (dayNumberFromDay (fromGregorian y m d))
  fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)
