{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}

-- | How the check of an assertion scales with its conditions when later
-- sections have a @GIVEN@ with the same input names (legalese/l4-ide#1335).
--
-- A section's @GIVEN@ is elaborated to a 0-ary @ASSUME@ whose type is not known
-- until that @ASSUME@ is inferred, which is after every use above it. A use of
-- the name in the first section therefore has, besides the binding of its own
-- section, one candidate for each later section that binds the name again
-- ('L4.TypeCheck.Types.resolveTermFilteredIn', FIX D of the section-scoping
-- spec). Each candidate runs the rest of the check, and each binds a variable
-- of its own, so no two of the outcomes are alike and none is merged: the
-- number of outcomes grew by a factor of about ten with each condition (five
-- sections, 4 conditions: 22 GB allocated; 5: not done in 30 s), where the
-- same assertion in the last section, or with the later sections above it, is
-- checked in 13 MB. 'L4.TypeCheck.Types.pruneAvoidingDeferred' checks a
-- top-level declaration or directive first without those candidates and
-- keeps its answer when it is one answer without an error.
module SectionBinderScaleSpec (spec) where

import Data.Text (Text)
import qualified Data.Text as Text
import System.Timeout (timeout)
import Test.Hspec

import OverloadScaleSpec (errorsIn, growthLimit, growthRatio, watchdogSeconds)

spec :: Spec
spec = describe "an assertion over inputs that later sections bind again" $ do
  -- The shape of the report: five sections with the same two inputs, the
  -- assertion in the first.
  it "checks without an error" $ do
    checkWithin (assertThenSections 5 6)

  -- A section that binds the names again, and no other, is the whole of
  -- what the later sections add to the check.
  it "checks without an error when the sections come first" $ do
    checkWithin (sectionsThenAssert 5 6)

  -- 6 and 12 conditions: linear growth is about 2; ten times the work for each
  -- condition is a million times the work for six. Before the fix the 6-condition
  -- check did not finish in 30 s with five sections, so it is stopped by the
  -- watchdog and the test fails.
  it "is checked in CPU time linear in the number of conditions" $ do
    ratio <- growthRatio checkWithLaterSections 6 12 growthLimit
    case ratio of
      Nothing -> pendingWith "the CPU clock did not tick enough while the smaller check ran, so there is no ratio to judge"
      Just r -> r `shouldSatisfy` (< growthLimit)

  -- The same, for a rule whose body has the conditions: a @DECIDE@ in the first
  -- section is checked the same way as a directive.
  it "is checked in CPU time linear in the number of conditions of a rule's body" $ do
    ratio <- growthRatio checkRuleWithLaterSections 6 12 growthLimit
    case ratio of
      Nothing -> pendingWith "the CPU clock did not tick enough while the smaller check ran, so there is no ratio to judge"
      Just r -> r `shouldSatisfy` (< growthLimit)

-- | How long one check may run before the guard gives up on it. Short of the
-- other scale specs' watchdog: with the fix a check of this size is a few
-- hundredths of a second.
watchdog :: Int
watchdog = min 30 watchdogSeconds

-- | Check the assertion of @k@ conditions with five later sections, failing if
-- it reports anything or does not finish within the watchdog.
checkWithLaterSections :: Int -> IO ()
checkWithLaterSections k = checkWithin (assertThenSections 5 k)

-- | The same, for a rule.
checkRuleWithLaterSections :: Int -> IO ()
checkRuleWithLaterSections k = checkWithin (ruleThenSections 5 k)

checkWithin :: Text -> IO ()
checkWithin src = do
  r <- timeout (watchdog * 1000000) (errorsIn src)
  case r of
    Nothing -> expectationFailure ("the check did not finish within " <> show watchdog <> " s")
    Just n -> n `shouldBe` 0

-- | The conditions of the assertion: @k@ of them, over @a@ and @b@, joined by
-- @AND@.
conditions :: Int -> Text
conditions k = Text.intercalate " AND " (take k (cycle ["a AT LEAST 0", "a AT MOST b", "b AT LEAST 1", "b AT MOST 9"]))

-- | A section of the given number, with the two inputs.
section :: Int -> Text
section i = Text.unlines [ "§ `Part " <> Text.pack (show i) <> "`", "    GIVEN a IS A NUMBER, b IS A NUMBER", "" ]

-- | The assertion in the first of @n@ sections.
assertThenSections :: Int -> Int -> Text
assertThenSections n k =
  section 1 <> Text.unlines [ "#ASSERT " <> conditions k, "" ] <> Text.concat (map section [2 .. n])

-- | The assertion in the last of @n@ sections.
sectionsThenAssert :: Int -> Int -> Text
sectionsThenAssert n k =
  Text.concat (map section [1 .. n]) <> Text.unlines [ "#ASSERT " <> conditions k ]

-- | A rule over the same names, in the first of @n@ sections.
ruleThenSections :: Int -> Int -> Text
ruleThenSections n k =
  section 1
    <> Text.unlines [ "GIVETH A BOOLEAN", "`the bounds hold` MEANS", "    " <> conditions k, "" ]
    <> Text.concat (map section [2 .. n])
