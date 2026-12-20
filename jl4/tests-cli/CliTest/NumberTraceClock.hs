-- | Black-box tests for legalese/l4-ide#1135 (item 3 of Meng's ruling of
-- 2026-12-15): @l4 run@ says where a number trace's clock stands beside its
-- residual, because the residual's deadlines count from it and a number
-- carries no calendar to read it by.
--
-- The line is @NOTE: the clock stands at 1@, after the value, in the text
-- surfaces. It is not in @l4 run --json@'s @value@ or its notes, nor in the
-- state keys of @l4 explore@, which are machine-readable output that the
-- line would split; @l4 lts@ says the clock in its own words and is read
-- in @jl4\/examples\/lts\/expected@.
module CliTest.NumberTraceClock (spec, fixtures) where

import Data.Aeson (Value (..))
import Data.Foldable (toList)
import Data.List (isInfixOf)
import qualified Data.Text as T
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

clock :: FilePath
clock = "tests-cli" </> "fixtures" </> "number-trace-clock" </> "clock.l4"

fixtures :: [FilePath]
fixtures = [clock]

-- | Everything on one line, single spaces: the printer indents a block over
-- many lines and a test should not depend on how many.
flat :: String -> String
flat = unwords . words . filter (/= '\r')

-- | How many times a phrase occurs in a text.
occurrences :: String -> String -> Int
occurrences needle = T.count (T.pack needle) . T.pack

spec :: FilePath -> Spec
spec bin = describe "where a number trace's clock stands (legalese/l4-ide#1135)" $ do
  it "says it after a residual that an event left, with the deadlines counted from it" $ do
    Output code sout _ <- runL4 bin ["run", clock]
    code `shouldBe` ExitSuccess
    flat sout `shouldSatisfy`
      ("Result: FULFILLED RAND PARTY Q MUST y WITHIN 9 HENCE FULFILLED NOTE: the clock stands at 1" `isInfixOf`)

  it "says it after a wait with no event, on either side of a ROR" $ do
    Output _ sout _ <- runL4 bin ["run", clock]
    flat sout `shouldSatisfy`
      ("PARTY Q MUST y WITHIN 8 HENCE FULFILLED NOTE: the clock stands at 2" `isInfixOf`)

  it "says the later of two clocks, and not the first" $ do
    Output _ sout _ <- runL4 bin ["run", clock]
    flat sout `shouldSatisfy`
      ("Result: PARTY Q MUST y WITHIN 6 HENCE FULFILLED NOTE: the clock stands at 4" `isInfixOf`)

  it "says a clock that is not a whole number as a decimal" $ do
    Output _ sout _ <- runL4 bin ["run", clock]
    flat sout `shouldSatisfy` ("NOTE: the clock stands at 1.5" `isInfixOf`)

  it "says it after a continuation the event entered" $ do
    Output _ sout _ <- runL4 bin ["run", clock]
    flat sout `shouldSatisfy`
      ("Result: PARTY Q MUST y WITHIN 7 HENCE FULFILLED NOTE: the clock stands at 3" `isInfixOf`)

  it "says it five times, and not for a trace with no event, a fulfilled contract or a breach" $ do
    Output _ sout _ <- runL4 bin ["run", clock]
    occurrences "NOTE: the clock stands at" (flat sout) `shouldBe` 5
    -- the trace with no event prints its residual as it always did, and none
    -- of the three prints a clock
    flat sout `shouldSatisfy` ("Result: PARTY P MUST x WITHIN 5 HENCE FULFILLED Trace:" `isInfixOf`)
    flat sout `shouldSatisfy` ("Result: FULFILLED Trace:" `isInfixOf`)

  it "leaves --json's value and notes as they were" $ do
    env <- jsonEnvelope bin ["run", "--json", clock]
    case objField env "results" of
      Just (Array rs) -> do
        let values = [ T.unpack v | r <- toList rs, Just (String v) <- [objField r "value"] ]
        length values `shouldBe` 8
        any (isInfixOf "the clock stands") values `shouldBe` False
        let noted = [ T.unpack n | r <- toList rs, Just (Array ns) <- [objField r "notes"], String n <- toList ns ]
        any (isInfixOf "the clock stands") noted `shouldBe` False
      other -> expectationFailure ("expected a results array, got " <> show other)

  it "leaves the state keys of l4 explore and the text of l4 lts as they were" $ do
    Output _ ex _ <- runL4 bin ["explore", clock, "--json"]
    ex `shouldSatisfy` (not . ("NOTE: the clock stands" `isInfixOf`))
    Output _ lts _ <- runL4 bin ["lts", clock]
    lts `shouldSatisfy` (not . ("NOTE: the clock stands" `isInfixOf`))
    -- l4 lts has its own words for it
    lts `shouldSatisfy` ("the clock stands at 1" `isInfixOf`)
