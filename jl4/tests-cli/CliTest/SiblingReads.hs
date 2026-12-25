-- | Black-box tests for smucclaw/l4-ide#1069: operands that read each
-- other's records. Before the fix @l4 explore@ said the issue's property held,
-- exit 0, and @l4 run@ printed an official record out of time order, exit 0.
-- A @RAND@'s sides now take the trace's events in step, traced or not, so the
-- issue's file runs with the record in time order and @l4 explore@ finds the
-- race. An @ROR@ with a side that could refuse (or reads an unknown input, or
-- holds a barrier) still runs one side after the other, and never runs its
-- right side once the left is fulfilled, so a read whose result depended on
-- that (on its own sides, or on the other side of a @RAND@ around it) is
-- refused, and @l4 check@ warns where one might be. Every other @ROR@ runs in
-- step, whether or not its sides record. Two sides that record
-- one cell are checked against each other too: different values at one event
-- stop the run (NORM-LOG-SPEC N19), and so does a record that lands after the
-- other side's record from a later instant. Of the first nine tests, seven
-- fail on a binary built before the fix (dd045f8aa, measured 2026-11-13); the
-- single-party explore and the @l4 check@ test pin answers it already gave.
module CliTest.SiblingReads (spec, fixtures) where

import Data.List (isInfixOf, isPrefixOf, stripPrefix, tails)
import Data.Maybe (mapMaybe)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures" </> "sibling-reads"

dinnerAB, writerFirst, readerFirst, rorReaderFirst, rorInStep, oneEvent, dinnerOne, rorInRand, rorInRandSwapped, traced, twoValues, lateRecord, lateRecordSwapped, equalValuesRead, equalValuesReadAll, readFirstWriteIfEmpty, namedReadOtherSide, tallyRor, tallyUnnumbered, innerRun, innerRunRecords :: FilePath
dinnerAB = dir </> "dinner-ab.l4"
writerFirst = dir </> "writer-first.l4"
readerFirst = dir </> "reader-first.l4"
rorReaderFirst = dir </> "ror-reader-first.l4"
rorInStep = dir </> "ror-in-step.l4"
oneEvent = dir </> "one-event.l4"
rorInRand = dir </> "ror-in-rand.l4"
rorInRandSwapped = dir </> "ror-in-rand-swapped.l4"
traced = dir </> "traced.l4"
twoValues = dir </> "two-values.l4"
lateRecord = dir </> "late-record.l4"
lateRecordSwapped = dir </> "late-record-swapped.l4"
equalValuesRead = dir </> "equal-values-read.l4"
equalValuesReadAll = dir </> "equal-values-read-all.l4"
readFirstWriteIfEmpty = dir </> "read-first-write-if-empty.l4"
namedReadOtherSide = dir </> "named-read-other-side.l4"
innerRun = dir </> "inner-run.l4"
innerRunRecords = dir </> "inner-run-records.l4"
-- the skills' probes of entry 5.13: the tally over an ROR that calls itself, and over two unnumbered copies
tallyRor = ".." </> "skills" </> "writing-l4-rules" </> "references" </> "entry-probes" </> "e5-13-tally-ror.l4"
tallyUnnumbered = ".." </> "skills" </> "writing-l4-rules" </> "references" </> "entry-probes" </> "e5-13-tally-unnumbered.l4"
-- the single-party original, which has no RAND and must not change
dinnerOne = ".." </> "doc" </> "reference" </> "regulative" </> "explore-example.l4"

fixtures :: [FilePath]
fixtures = [dinnerAB, writerFirst, readerFirst, rorReaderFirst, rorInStep, oneEvent, dinnerOne, rorInRand, rorInRandSwapped, traced, twoValues, lateRecord, lateRecordSwapped, equalValuesRead, equalValuesReadAll, readFirstWriteIfEmpty, namedReadOtherSide, tallyRor, tallyUnnumbered]

property :: [String]
property = ["--until", "100", "--always", "every dinner was accepted while open"]

-- | The official record's entries, as @l4 run@ prints them after "Result:",
-- with each entry's bracketed stamp dropped.
officialRecord :: String -> [String]
officialRecord out =
  let afterResult = drop 1 (dropWhile (/= "Result:") (lines out))
      record = takeWhile (\ l -> "  " `isPrefixOf` l) (drop 1 (dropWhile (/= "Official record:") afterResult))
  in map (trim . takeWhile (/= '[')) record
  where
    trim = reverse . dropWhile (== ' ') . reverse . dropWhile (== ' ')

spec :: FilePath -> Spec
spec bin = describe "operands that read each other's records (smucclaw/l4-ide#1069)" $ do
  it "a contract that a side runs, for a value or in a guard, does not move that side's clock (legalese/l4-ide#1318)" $ do
    Output _ sout _ <- runL4 bin ["run", innerRun]
    let results = [ r | l : r : _ <- tails (lines sout), l == "Result:" ]
    case results of
      [inOrder, outOfOrder, readInOrder] -> do
        inOrder `shouldBe` "  FULFILLED"
        outOfOrder `shouldSatisfy` ("record one cell out of time order" `isInfixOf`)
        outOfOrder `shouldSatisfy` ("recorded it as 1 at 7" `isInfixOf`)
        readInOrder `shouldBe` "  FULFILLED"
      _ -> expectationFailure ("expected three results, got " <> show results)

  it "what a contract that a side runs reads and records counts, for the other side, when the side runs it (legalese/l4-ide#1332)" $ do
    Output _ sout _ <- runL4 bin ["run", innerRunRecords]
    let results = [ r | l : r : _ <- tails (lines sout), l == "Result:" ]
        stops words' r = for_' words' \ w -> r `shouldSatisfy` (w `isInfixOf`)
        met = (`shouldBe` "  FULFILLED")
        expected =
          [ met, met
          , stops ["record one cell out of time order", "as 2 at 2", "recorded it as 1 at 7"]
          , stops ["read each other's records", "`cell` at 7", "at 2"]
          , stops ["record one cell out of time order", "as 3 at 3", "recorded it as 1 at 5"]
          , met
          , stops ["record one cell out of time order", "as 2 at 2", "recorded it as 1 at 3"]
          , met ]
    length results `shouldBe` length expected
    for_' (zip expected results) \ (check, r) -> check r

  it "l4 run runs the issue's file, exit 0, with the official record in the order of the events" $ do
    Output code sout serr <- runL4 bin ["run", dinnerAB]
    (code, serr) `shouldBe` (ExitSuccess, serr)
    officialRecord sout `shouldBe`
      [ "COMMIT `dinner status record` IS opened"
      , "COMMIT `dinner status record` IS taken"
      , "COMMIT `dinners bought` IS `dinner for two`"
      , "COMMIT `open at acceptance` IS FALSE"
      ]

  it "l4 explore finds the issue's race, exit 4, with a counterexample in Alice's and Bob's names" $ do
    Output code sout _ <- runL4 bin (["explore", dinnerAB] <> property)
    code `shouldBe` ExitFailure 4
    sout `shouldSatisfy` ("violated after 3 events" `isInfixOf`)
    sout `shouldNotSatisfy` ("read each other's records" `isInfixOf`)
    let acts = mapMaybe (stripPrefix "    PARTY ") (lines sout)
    take 3 (map (takeWhile (/= ' ')) acts) `shouldBe` ["Alice", "Bob", "Alice"]
    take 3 (map (\ a -> "`buys dinner`" `isInfixOf` a) acts) `shouldBe` [False, True, True]

  it "l4 explore still finds the race in the single-party original, exit 4" $ do
    Output code sout _ <- runL4 bin (["explore", dinnerOne] <> property)
    code `shouldBe` ExitFailure 4
    sout `shouldSatisfy` ("violated after 3 events" `isInfixOf`)

  it "l4 check does not warn on a RAND, whose sides run in step" $ do
    Output code sout serr <- runL4 bin ["check", dinnerAB]
    code `shouldBe` ExitSuccess
    (sout <> serr) `shouldNotSatisfy` ("read each other's records" `isInfixOf`)

  it "l4 run gives the same answer with the sides of the RAND either way round" $ do
    Output wcode wout _ <- runL4 bin ["run", writerFirst]
    Output rcode rout _ <- runL4 bin ["run", readerFirst]
    (wcode, rcode) `shouldBe` (ExitSuccess, ExitSuccess)
    officialRecord wout `shouldBe` ["COMMIT `notice given` IS TRUE", "COMMIT `possession sought` IS TRUE"]
    officialRecord rout `shouldBe` officialRecord wout

  it "l4 explore lists as untried, exit 2, a move whose two sides record and read at one instant" $ do
    Output code sout serr <- runL4 bin ["explore", oneEvent, "--until", "20"]
    code `shouldBe` ExitFailure 2
    let out = sout <> serr
    out `shouldSatisfy` ("UNTRIED" `isInfixOf`)
    out `shouldSatisfy` ("read each other's records" `isInfixOf`)

  it "l4 run refuses an ROR whose left side reads a record its right side makes earlier, and l4 check warns" $ do
    Output code sout serr <- runL4 bin ["run", rorReaderFirst]
    code `shouldBe` ExitFailure 1
    let out = sout <> serr
    for_' ["read each other's records", "`notice given`", "`possession`", "`notice`", "ROR"] $ \ w ->
      (w, w `isInfixOf` out) `shouldBe` (w, True)
    Output ccode csout cserr <- runL4 bin ["check", rorReaderFirst]
    ccode `shouldBe` ExitSuccess
    (csout <> cserr) `shouldSatisfy` ("may read each other's records" `isInfixOf`)

  it "l4 run refuses a read on the other side of a RAND that an ROR's unrun alternative could have answered, and answers the ROR written the other way round" $ do
    Output code sout serr <- runL4 bin ["run", rorInRand]
    code `shouldBe` ExitFailure 1
    let out = sout <> serr
    for_' ["read each other's records", "`c` read OFFICIAL's `x` at 30", "`b`", "never ran"] $ \ w ->
      (w, w `isInfixOf` out) `shouldBe` (w, True)
    -- what an ROR run this way does, not what N18 rules: see the fixture
    Output scode ssout _ <- runL4 bin ["run", rorInRandSwapped]
    scode `shouldBe` ExitSuccess
    officialRecord ssout `shouldBe` ["COMMIT `x` IS TRUE", "COMMIT `c saw x` IS TRUE"]
    Output ccode csout cserr <- runL4 bin ["check", rorInRand]
    ccode `shouldBe` ExitSuccess
    (csout <> cserr) `shouldSatisfy` ("later alternative of the ROR" `isInfixOf`)

  it "l4 run gives the same answer to a RAND under #EVALTRACE as under #EVAL, exit 0" $ do
    Output code sout serr <- runL4 bin ["run", traced]
    (code, serr) `shouldBe` (ExitSuccess, serr)
    sout `shouldNotSatisfy` ("read each other's records" `isInfixOf`)
    let results = [ l | (prev, l) <- zip ("" : lines sout) (lines sout), prev == "Result:" ]
    results `shouldBe` ["  FULFILLED", "  FULFILLED"]

  it "l4 run stops, exit 1, when the two sides of a RAND record different values of one cell at one event (N19)" $ do
    Output code sout serr <- runL4 bin ["run", twoValues]
    code `shouldBe` ExitFailure 1
    let out = sout <> serr
    for_' ["record one cell with different values at one event", "`x`", "`one`", "`two`"] $ \ w ->
      (w, w `isInfixOf` out) `shouldBe` (w, True)

  it "l4 run refuses, exit 1, a record that lands after the other side's from a later instant, and answers the RAND written the other way round" $ do
    Output code sout serr <- runL4 bin ["run", lateRecord]
    code `shouldBe` ExitFailure 1
    (sout <> serr) `shouldSatisfy` ("record one cell out of time order" `isInfixOf`)
    Output scode ssout sserr <- runL4 bin ["run", lateRecordSwapped]
    (scode, sserr) `shouldBe` (ExitSuccess, sserr)
    officialRecord ssout `shouldBe` ["COMMIT `x` IS 1", "COMMIT `x` IS 2"]

  it "l4 run answers a RECALL made after two clauses recorded the same value of one cell at one event, exit 0 (legalese/l4-ide#1252)" $ do
    Output code sout serr <- runL4 bin ["run", equalValuesRead]
    (code, serr) `shouldBe` (ExitSuccess, serr)
    sout `shouldNotSatisfy` ("read each other's records" `isInfixOf`)
    resultLines sout `shouldBe` ["  FULFILLED", "  FULFILLED", "  FULFILLED"]

  it "l4 run answers a RECALL ALL made after two clauses recorded the same value of one cell at one event, with both records, exit 0 (legalese/l4-ide#1252, ruled 2026-12-24)" $ do
    Output code sout serr <- runL4 bin ["run", equalValuesReadAll]
    (code, serr) `shouldBe` (ExitSuccess, serr)
    sout `shouldNotSatisfy` ("read each other's records" `isInfixOf`)
    resultLines sout `shouldBe` ["  FULFILLED", "  FULFILLED"]
    length (filter ("COMMIT `notices counted` IS 2" `isInfixOf`) (lines sout)) `shouldSatisfy` (>= 2)

  -- Meng's ruling of 2026-12-24 is about the two sides of an "and": across an
  -- ROR a RECALL ALL of two equal records is still refused (assumed, not ruled),
  -- so the tally over an ROR that calls itself, which would otherwise count
  -- every record of every copy, stops on all four traces as it always did.
  -- This test keeps it from turning silent.
  it "l4 run still stops, exit 1, on all four traces of the tally over an ROR that calls itself (entry 5.13, legalese/l4-ide#1252, #1304)" $ do
    Output code sout serr <- runL4 bin ["run", tallyRor]
    code `shouldBe` ExitFailure 1
    let results = resultLines (sout <> serr)
    length results `shouldBe` 4
    results `shouldSatisfy` all ("The two sides of an ROR read each other's records" `isInfixOf`)

  it "l4 run answers the tally over two unnumbered copies on a RAND, and l4 check warns about the copies (entry 5.13, legalese/l4-ide#1252)" $ do
    Output code sout serr <- runL4 bin ["run", tallyUnnumbered]
    (code, serr) `shouldBe` (ExitSuccess, serr)
    sout `shouldNotSatisfy` ("read each other's records" `isInfixOf`)
    Output ccode csout cserr <- runL4 bin ["check", tallyUnnumbered]
    ccode `shouldBe` ExitSuccess
    (csout <> cserr) `shouldSatisfy` ("has the same rule on both sides" `isInfixOf`)

  it "l4 check warns, and exits 0, on the same rule on both sides of a RAND that records, and l4 run runs it (legalese/l4-ide#1252)" $ do
    Output ccode csout cserr <- runL4 bin ["check", equalValuesReadAll]
    ccode `shouldBe` ExitSuccess
    (csout <> cserr) `shouldSatisfy` ("has the same rule on both sides" `isInfixOf`)
    (csout <> cserr) `shouldSatisfy` ("lint/same-rule-on-both-sides" `isInfixOf`)

  it "l4 run refuses, exit 1, two sides that each read a cell and record it only when it is empty: that is no way round the error for two values (legalese/l4-ide#1252)" $ do
    Output code sout serr <- runL4 bin ["run", readFirstWriteIfEmpty]
    code `shouldBe` ExitFailure 1
    (sout <> serr) `shouldSatisfy` ("read each other's records" `isInfixOf`)

  it "l4 run refuses, exit 1, every one of seven traces in which a name for a read is used on both sides, in either order, as the read written in place is refused (legalese/l4-ide#1264)" $ do
    Output code sout serr <- runL4 bin ["run", namedReadOtherSide]
    code `shouldBe` ExitFailure 1
    let results = resultLines (sout <> serr)
    length results `shouldBe` 7
    results `shouldSatisfy` all ("read each other's records" `isInfixOf`)

  it "l4 run runs an ROR whose sides record in step, exit 0, and l4 check does not warn" $ do
    Output code sout serr <- runL4 bin ["run", rorInStep]
    (code, serr) `shouldBe` (ExitSuccess, serr)
    officialRecord sout `shouldBe` ["COMMIT `notice given` IS TRUE"]
    Output ccode csout cserr <- runL4 bin ["check", rorInStep]
    ccode `shouldBe` ExitSuccess
    (csout <> cserr) `shouldNotSatisfy` ("read each other's records" `isInfixOf`)
  where
    for_' xs f = mapM_ f xs
    -- the line after each "Result:" heading
    resultLines out = [ l | (prev, l) <- zip ("" : lines out) (lines out), prev == "Result:" ]
