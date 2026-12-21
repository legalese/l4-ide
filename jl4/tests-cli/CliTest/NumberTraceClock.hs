{-# LANGUAGE LambdaCase #-}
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
import Data.Char (isDigit)
import Data.Foldable (toList)
import Data.List (isInfixOf, sort)
import qualified Data.Text as T
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec
import Text.Read (readMaybe)

import CliTest.Common

clock :: FilePath
clock = "tests-cli" </> "fixtures" </> "number-trace-clock" </> "clock.l4"

-- | Residuals of more than one obligation, and of obligations that a HENCE or
-- a LEST entered: the cases in which the clock beside them could have been
-- wrong for one of the parts.
parts :: FilePath
parts = "tests-cli" </> "fixtures" </> "number-trace-clock" </> "clock-parts.l4"

fixtures :: [FilePath]
fixtures = [clock, parts]

-- | Everything on one line, single spaces: the printer indents a block over
-- many lines and a test should not depend on how many.
flat :: String -> String
flat = unwords . words . filter (/= '\r')

-- | How many times a phrase occurs in a text.
occurrences :: String -> String -> Int
occurrences needle = T.count (T.pack needle) . T.pack

-- | The instants a result's obligations are due by, worked out from what
-- @l4 run@ prints: the clock beside the residual, plus each @WITHIN@ and each
-- @AFTER@ before one (a window counts from where it opens). The words of one
-- result, in the order printed. Right only for a @WITHIN@ that counts from the
-- obligation's own clock: not one written @OF@ an anchor, nor one inside a
-- continuation not yet entered, and the traces it is used on have none.
dueFromRun :: [String] -> [Integer]
dueFromRun ws = case clockOf ws of
  Nothing -> []
  Just c -> go c 0 ws
  where
    clockOf = \ case
      "stands" : "at" : c : _ -> readMaybe c
      _ : rest -> clockOf rest
      [] -> Nothing
    go :: Integer -> Integer -> [String] -> [Integer]
    go _ _ [] = []
    go c _ ("AFTER" : a : rest) | Just n <- readMaybe a = go c n rest
    go c off ("WITHIN" : d : rest) | Just n <- readMaybe d = (c + off + n) : go c 0 rest
    go c off (_ : rest) = go c off rest

-- | The instants @l4 lts@ says the obligations of each trace's position are
-- due by, in its \"Owed now:\" list, one list for each trace.
dueFromLts :: String -> [[Integer]]
dueFromLts = map owed . sections . lines
  where
    sections ls = case break isHeader ls of
      (_, []) -> []
      (_, h : rest) -> let (body, more) = break isHeader rest in (h : body) : sections more
    isHeader l = case l of
      c : _ -> c /= ' ' && "the clock stands at" `isInfixOf` l
      [] -> False
    owed sec =
      [ n
      | l <- takeWhile (T.isPrefixOf (T.pack "- ") . T.strip . T.pack)
               (drop 1 (dropWhile ((/= "Owed now:") . T.unpack . T.strip . T.pack) sec))
      , let digits = T.takeWhile isDigit (T.drop 7 (snd (T.breakOn (T.pack "due by ") (T.pack l))))
      , Just n <- [readMaybe (T.unpack digits)]
      ]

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

  it "says the start of a trace with no event, as l4 lts does" $ do
    Output _ sout _ <- runL4 bin ["run", clock]
    flat sout `shouldSatisfy`
      ("Result: PARTY P MUST x WITHIN 5 HENCE FULFILLED NOTE: the clock stands at 3" `isInfixOf`)
    Output _ lts _ <- runL4 bin ["lts", clock]
    flat lts `shouldSatisfy` ("before anything has happened, the clock stands at 3" `isInfixOf`)

  it "says no clock for a trace with no event whose start is a name" $ do
    -- the start is read from the source and not worked out, so that printing
    -- the line forces nothing the run did not; here nothing else works
    -- `three` out, so none is printed, and a file that did would print one
    Output _ sout _ <- runL4 bin ["run", clock]
    flat sout `shouldSatisfy`
      ("Result: PARTY P MUST x WITHIN 5 HENCE FULFILLED Trace:" `isInfixOf`)

  it "says it seven times, and not for a contract that was fulfilled or one that was breached" $ do
    Output _ sout _ <- runL4 bin ["run", clock]
    occurrences "NOTE: the clock stands at" (flat sout) `shouldBe` 7
    flat sout `shouldSatisfy` ("Result: FULFILLED Trace:" `isInfixOf`)
    flat sout `shouldSatisfy` ("DEONTIC BREACHED:" `isInfixOf`)

  -- --trace full is the default, which every other run here is; this is the
  -- other mode
  it "says the same with the trace left out" $ do
    Output _ sout _ <- runL4 bin ["run", "--trace", "none", clock]
    occurrences "NOTE: the clock stands at" (flat sout) `shouldBe` 7

  it "says it for an #EVAL of an EVALTRACE written out, which is a number trace's residual too" $ do
    Output _ sout _ <- runL4 bin ["run", clock]
    flat sout `shouldSatisfy`
      ("Result: FULFILLED RAND PARTY Q MUST y WITHIN 8 HENCE FULFILLED NOTE: the clock stands at 2" `isInfixOf`)

  it "says a clock that, with the WITHIN beside each obligation, gives the instant l4 lts says it is due by" $ do
    Output c1 run _ <- runL4 bin ["run", parts]
    Output _ lts _ <- runL4 bin ["lts", parts]
    c1 `shouldBe` ExitSuccess
    let blocks = drop 1 (T.splitOn (T.pack "Evaluation[") (T.pack run))
        fromRun = [ sort (dueFromRun (words (T.unpack b))) | b <- blocks ]
        fromLts = map sort (dueFromLts lts)
    length fromRun `shouldBe` 8
    fromRun `shouldBe` fromLts
    -- and every one of them has something in it to compare
    all (not . null) fromRun `shouldBe` True

  it "says the clock of a LEST continuation, and of an AFTER window the tick came before" $ do
    Output _ sout _ <- runL4 bin ["run", parts]
    flat sout `shouldSatisfy`
      ("Result: PARTY Q MUST y WITHIN 6 HENCE FULFILLED NOTE: the clock stands at 6" `isInfixOf`)
    flat sout `shouldSatisfy`
      ("Result: PARTY P MUST x AFTER 1 WITHIN 10 HENCE FULFILLED NOTE: the clock stands at 2" `isInfixOf`)

  it "leaves --json's value and notes as they were" $ do
    env <- jsonEnvelope bin ["run", "--json", clock]
    case objField env "results" of
      Just (Array rs) -> do
        let values = [ T.unpack v | r <- toList rs, Just (String v) <- [objField r "value"] ]
        length values `shouldBe` 10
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
