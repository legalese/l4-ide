{-# LANGUAGE OverloadedStrings #-}

-- | How the check of a chain of obligations scales when the name in their
-- deadlines has two meanings (legalese/l4-ide#1350).
--
-- @WITHIN d@ is checked as a NUMBER, then as a PERIOD ('L4.TypeCheck.checkDeadline'),
-- and a name defined twice, with both meanings checking, is ambiguous. The
-- outcomes of the check of a deadline all ran the rest of the chain, so each
-- obligation of a chain nested by @HENCE@ multiplied the work by the number of
-- them: with the ambiguity reported as such, 12 obligations were 172 GB of
-- allocation and 70 seconds, and the same chain with one definition of @d@
-- 1.2 GB. The outcomes that leave the state alike are now one
-- ('L4.TypeCheck.Types.softpruneAlike'), and the report is the ambiguity of
-- each @d@, once.
module DeadlineAmbiguityScaleSpec (spec) where

import Data.Text (Text)
import qualified Data.Text as Text
import System.Timeout (timeout)
import Test.Hspec

import OverloadScaleSpec (errorsIn, watchdogSeconds)

spec :: Spec
spec = describe "a chain of obligations with a deadline that names two definitions" $ do
  -- Each of the 12 deadlines is ambiguous, and is reported once.
  it "reports each ambiguous deadline once, in time" $ do
    r <- timeout (watchdog * 1000000) (errorsIn (chain True 12))
    case r of
      Nothing -> expectationFailure ("the check did not finish within " <> show watchdog <> " s")
      Just n -> n `shouldBe` 12

  -- The same chain with one definition checks, as it did.
  it "checks the same chain with one definition" $ do
    r <- timeout (watchdog * 1000000) (errorsIn (chain False 12))
    case r of
      Nothing -> expectationFailure ("the check did not finish within " <> show watchdog <> " s")
      Just n -> n `shouldBe` 0

-- | How long one check may run. Short of the other scale specs' watchdog: the
-- check of this size is a second or two, and more than 30 s was the fault.
watchdog :: Int
watchdog = min 30 watchdogSeconds

-- | @n@ obligations nested by @HENCE@, each with @WITHIN d@; @d@ is defined
-- in two sections when the flag is set, in one otherwise.
chain :: Bool -> Int -> Text
chain twice n =
  Text.unlines $
    [ "DECLARE Person IS ONE OF Buyer, Seller"
    , "DECLARE Action IS ONE OF deliver"
    , ""
    , "§ `A`"
    , "d MEANS 5"
    , ""
    ]
      <> (if twice then [ "§ `B`", "d MEANS 6", "" ] else [])
      <> [ "§ `D`"
         , "GIVETH A DEONTIC Person Action"
         , "`the duty` MEANS"
         , "  PARTY Seller MUST deliver WITHIN d"
         ]
      <> concat
           [ [ Text.replicate (2 + 4 * (i - 1)) " " <> "HENCE"
             , Text.replicate (6 + 4 * (i - 1)) " " <> "PARTY Seller MUST deliver WITHIN d"
             ]
           | i <- [1 .. n - 1]
           ]
