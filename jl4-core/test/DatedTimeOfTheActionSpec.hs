{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | The warning for a guard that compares THE TIME OF THE ACTION with a number
-- below 365, in a rule that a @#TRACE@ starting on a date runs (the trap
-- recorded in doc/reference/regulative/consequences.md: on a dated trace the
-- time of the action is a day number, 739981 for 1 January 2026, so
-- @PROVIDED THE TIME OF THE ACTION <= 10@ holds on no date, and nothing said so).
--
-- What it must find, and what it must leave alone, is the whole of the
-- design: a number trace is no trap, and neither is a comparison of a
-- difference or with a date.
module DatedTimeOfTheActionSpec (spec) where

import Data.Text (Text)
import qualified Data.Text as Text
import Test.Hspec

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.TypeCheck.Types (CheckErrorWithContext (..), CheckError (..), CheckWarning (..))

-- | What the warning says of each comparison it finds, in the order of the
-- file: the operator, the number, and whether the comparison holds on every date.
found :: [Text] -> IO [(Text, Rational, Bool)]
found src = case checkWithImports (vfsFromList []) (Text.unlines src) of
  Left errs -> fail (Text.unpack (Text.unlines errs))
  Right r -> pure [ (op, n, always) | e <- r.tcdErrors, CheckWarning (DatedTimeOfTheAction _ op n always) <- [e.kind] ]

prologue :: [Text]
prologue =
  [ "IMPORT daydate"
  , "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF"
  , "  deliver"
  , "  pay HAS amount IS A NUMBER"
  , ""
  ]

-- | A rule with the given guard, and a trace of the given start and stamp.
rule :: Text -> [Text]
rule guard =
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST pay n PROVIDED " <> guard
  , "  WITHIN 30"
  , ""
  ]

datedTrace, numberTrace :: [Text]
datedTrace =
  [ "#TRACE c AT (YMD 2026 1 1) WITH"
  , "  PARTY Alice DOES pay 3 AT (YMD 2026 1 7)"
  ]
numberTrace =
  [ "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 3 AT 7"
  ]

spec :: Spec
spec = describe "a comparison of THE TIME OF THE ACTION with a small number, on a dated trace" do
  it "is reported when the trace starts on a date, with the operator and whether it ever holds" do
    found (prologue <> rule "THE TIME OF THE ACTION <= 10" <> datedTrace)
      `shouldReturn` [("<=", 10, False)]
    found (prologue <> rule "THE TIME OF THE ACTION >= 10" <> datedTrace)
      `shouldReturn` [(">=", 10, True)]
    found (prologue <> rule "THE TIME OF THE ACTION EQUALS 10" <> datedTrace)
      `shouldReturn` [("EQUALS", 10, False)]

  it "reads the comparison with the number first as the same comparison, turned round" do
    found (prologue <> rule "10 >= THE TIME OF THE ACTION" <> datedTrace)
      `shouldReturn` [("<=", 10, False)]

  it "is reported for the old spelling too, and for the other spellings of a comparison" do
    found (prologue <> rule "THE INSTANT < 10" <> datedTrace) `shouldReturn` [("<", 10, False)]
    found (prologue <> rule "THE TIME OF THE ACTION AT MOST 10" <> datedTrace) `shouldReturn` [("<=", 10, False)]
    found (prologue <> rule "THE TIME OF THE ACTION LESS THAN 10" <> datedTrace) `shouldReturn` [("<", 10, False)]

  it "reports every comparison of a guard, and a number below 365 whether whole or not" do
    found (prologue <> rule "THE TIME OF THE ACTION >= 5 AND THE TIME OF THE ACTION <= 364" <> datedTrace)
      `shouldReturn` [(">=", 5, True), ("<=", 364, False)]
    found (prologue <> rule "THE TIME OF THE ACTION <= 10.5" <> datedTrace)
      `shouldReturn` [("<=", 21 / 2, False)]

  it "is not reported on a trace that starts at a number" do
    found (prologue <> rule "THE TIME OF THE ACTION <= 10" <> numberTrace) `shouldReturn` []

  it "is not reported without a trace, or for a trace of another rule" do
    found (prologue <> rule "THE TIME OF THE ACTION <= 10") `shouldReturn` []
    found (prologue
      <> rule "THE TIME OF THE ACTION <= 10"
      <> [ "GIVETH DEONTIC Person Action"
         , "d MEANS"
         , "  PARTY Alice MUST pay n WITHIN 30"
         , ""
         , "#TRACE d AT (YMD 2026 1 1) WITH"
         , "  PARTY Alice DOES pay 3 AT (YMD 2026 1 7)"
         ]) `shouldReturn` []

  it "is not reported for a date, a difference, or a number from 365 up" do
    found (prologue <> rule "THE TIME OF THE ACTION <= DATE_SERIAL (YMD 2026 1 10)" <> datedTrace) `shouldReturn` []
    found (prologue <> rule "THE TIME OF THE ACTION MINUS DATE_SERIAL (YMD 2026 1 1) <= 10" <> datedTrace) `shouldReturn` []
    found (prologue <> rule "THE TIME OF THE ACTION <= 365" <> datedTrace) `shouldReturn` []

  it "follows the rules the contract names, and counts a comparison once however many traces run it" do
    found (prologue
      <> [ "GIVETH DEONTIC Person Action"
         , "inner MEANS"
         , "  PARTY Alice MUST pay n PROVIDED THE TIME OF THE ACTION <= 10"
         , "  WITHIN 30"
         , ""
         , "GIVETH DEONTIC Person Action"
         , "c MEANS inner"
         , ""
         ]
      <> datedTrace
      <> [ "#TRACE c AT (YMD 2026 2 1) WITH"
         , "  PARTY Alice DOES pay 3 AT (YMD 2026 2 7)"
         ]) `shouldReturn` [("<=", 10, False)]
