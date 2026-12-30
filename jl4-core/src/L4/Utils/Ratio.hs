module L4.Utils.Ratio (Rational, denominator, numerator, isInteger, prettyRatio, prettyRatioExact, writtenExactly, fromScientific, fromDecimal, largestPower, numberExpected) where

import Data.Ratio
import Base
import qualified Base.Text as Text
import qualified Data.Scientific as Sci

isInteger :: Rational -> Maybe Integer
isInteger r =
  if denominator r == 1
    then Just $ numerator r
    else Nothing

-- | A number read from text or JSON, exactly. An L4 number is held written out
-- in full, so @1e999999999@, eleven characters, would be a thousand million
-- digits: one with a power of ten past 'largestPower', either way, is
-- 'Nothing'. Use this for every number that comes from outside, never
-- 'toRational'.
fromScientific :: Sci.Scientific -> Maybe Rational
fromScientific s
  | Sci.coefficient s == 0 = Just 0
  | abs (Sci.base10Exponent s) > largestPower = Nothing
  | otherwise = Just (toRational s)

-- | A number written as @digits@ with @places@ of them after the point, unless
-- it is too long to write out ('fromScientific').
fromDecimal :: Integer -> Int -> Maybe Rational
fromDecimal digits places = fromScientific (Sci.scientific digits (negate places))

-- | The limit aeson has for the exact numbers it reads itself. A double ends
-- at about 1.8e308.
largestPower :: Int
largestPower = 1024

-- | The start of the message for a number 'fromScientific' does not take.
numberExpected :: Text
numberExpected = "Expected a number with at most " <> Text.textShow largestPower <> " zeros or decimal places when written out in full"

prettyRatio :: Rational -> Text
prettyRatio r = case isInteger r of
  Nothing -> Text.pack $ Sci.formatScientific Sci.Fixed Nothing $ Sci.fromFloatDigits (fromRational @Double r)
  Just i -> Text.textShow i

-- | Does 'prettyRatioExact' write this number as it is: an integer, or a
-- decimal that terminates? A number with no terminating decimal is written
-- through 'Double', so the text stands for another number.
writtenExactly :: Rational -> Bool
writtenExactly r = case isInteger r of
  Just _  -> True
  Nothing -> case Sci.fromRationalRepetend (Just 1000) r of
    Right (_, Nothing) -> True
    _                  -> False

-- | A number as source text that reads back as the same number: the exact
-- decimal when it terminates, as every literal written in a source file does.
-- 'prettyRatio' goes through 'Double' and loses digits past the seventeenth,
-- which is right for showing a result and wrong for re-emitting a literal:
-- @l4 batch@ re-prints the module it runs, so a lossy literal there is a
-- different program (TYPICALLY-ONE-BEHAVIOUR-SPEC.md §4.1, review m1). A
-- number with no terminating decimal falls back to 'prettyRatio'.
prettyRatioExact :: Rational -> Text
prettyRatioExact r = case isInteger r of
  Just i -> Text.textShow i
  Nothing -> case Sci.fromRationalRepetend (Just 1000) r of
    Right (s, Nothing) -> Text.pack (Sci.formatScientific Sci.Fixed Nothing s)
    _                  -> prettyRatio r
