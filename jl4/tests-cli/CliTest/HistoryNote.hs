-- | Black-box tests for legalese/l4-ide#1232: a @#TRACE@ whose result is
-- @FULFILLED@ although an event of its history was taken by no obligation said
-- nothing, so an author who expected a breach saw no sign of the mistake.
-- @l4 run@ now notes such an event under the result, in the words of the
-- coverage line of @l4 explore --from-trace@ (@HISTORY EVENTS PASSED OVER@). It
-- is a note: the result and the exit status are as they were. It names only an
-- event that no obligation took and that did nothing else; a late event, an
-- early act and an event after the contract ended are left out, and so is every
-- trace whose result is not @FULFILLED@.
module CliTest.HistoryNote (spec, fixtures) where

import Data.List (isInfixOf)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures" </> "history-note"

wrongParty, wrongAction, wrongPartyAndLapse, breach, late, afterFulfilled, taken, twoTraces, handoff, heldApart, readsTheRecord, readsTheRecordBreach :: FilePath
wrongParty = dir </> "wrong-party.l4"
wrongAction = dir </> "wrong-action.l4"
wrongPartyAndLapse = dir </> "wrong-party-and-lapse.l4"
breach = dir </> "breach.l4"
late = dir </> "late.l4"
afterFulfilled = dir </> "after-fulfilled.l4"
taken = dir </> "taken.l4"
twoTraces = dir </> "two-traces.l4"
handoff = dir </> "handoff.l4"
heldApart = dir </> "held-apart.l4"
readsTheRecord = dir </> "reads-the-record.l4"
readsTheRecordBreach = dir </> "reads-the-record-breach.l4"

fixtures :: [FilePath]
fixtures = [wrongParty, wrongAction, wrongPartyAndLapse, breach, late, afterFulfilled, taken, twoTraces, handoff, heldApart, readsTheRecord, readsTheRecordBreach]

passedOver :: String
passedOver = "HISTORY EVENTS PASSED OVER"

occurrences :: String -> String -> Int
occurrences needle = length . filter (needle `isInfixOf`) . lines

-- | The coverage line's words for the one event of 'wrongParty'.
hostSmokes :: String
hostSmokes = "HISTORY EVENTS PASSED OVER 1: event 1, `PARTY Host DOES smoke AT 10` (no obligation took it)"

spec :: FilePath -> Spec
spec bin = describe "a history event no obligation took, under l4 run (legalese/l4-ide#1232)" $ do
  it "notes the event of a FULFILLED trace, in the words of l4 explore, and leaves the result and the exit status" $ do
    Output ec sout _ <- runL4 bin ["run", wrongParty]
    ec `shouldBe` ExitSuccess
    map (filter (/= '\r')) (lines sout) `shouldSatisfy` ("  FULFILLED" `elem`)
    sout `shouldSatisfy` ("Notes:" `isInfixOf`)
    sout `shouldSatisfy` (hostSmokes `isInfixOf`)
    sout `shouldSatisfy` ("1 obligation for another party" `isInfixOf`)
    Output _ eout _ <- runL4 bin ["explore", wrongParty, "--from-trace", "--max-depth", "0"]
    eout `shouldSatisfy` (hostSmokes `isInfixOf`)

  it "says when the act was not the one the obligation names, for each event" $ do
    Output ec sout _ <- runL4 bin ["run", wrongAction]
    ec `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("HISTORY EVENTS PASSED OVER 2: event 1, `PARTY Guest DOES `air the room` AT 10` (no obligation took it); event 2," `isInfixOf`)
    sout `shouldSatisfy` ("1 obligation wanting another action" `isInfixOf`)

  it "names an act another obligation turned away although it also moved the clock past a deadline" $ do
    Output ec sout _ <- runL4 bin ["run", wrongPartyAndLapse]
    ec `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("(no obligation took it; it also moved the clock past a deadline)" `isInfixOf`)
    sout `shouldSatisfy` ("1 obligation for another party" `isInfixOf`)

  it "puts the note under the trace that has the event, and under no other" $ do
    Output ec sout _ <- runL4 bin ["run", twoTraces]
    ec `shouldBe` ExitSuccess
    occurrences passedOver sout `shouldBe` 1
    let (first, second) = break ("Evaluation[2]" `isInfixOf`) (lines sout)
    unlines first `shouldNotSatisfy` (passedOver `isInfixOf`)
    unlines second `shouldSatisfy` (hostSmokes `isInfixOf`)

  it "carries the note in the notes of the JSON" $ do
    Output ec sout _ <- runL4 bin ["run", "--json", wrongParty]
    ec `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("\"notes\":[\"HISTORY EVENTS PASSED OVER 1: event 1" `isInfixOf`)

  it "says nothing where the result is a breach, whatever was passed over" $ do
    Output ec sout _ <- runL4 bin ["run", breach]
    ec `shouldBe` ExitSuccess
    sout `shouldNotSatisfy` (passedOver `isInfixOf`)

  it "says nothing of an event that only moved the clock past a deadline" $ do
    Output ec sout _ <- runL4 bin ["run", late]
    ec `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("FULFILLED" `isInfixOf`)
    sout `shouldNotSatisfy` (passedOver `isInfixOf`)

  it "says nothing of an event after the contract was fulfilled" $ do
    Output ec sout _ <- runL4 bin ["run", afterFulfilled]
    ec `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("FULFILLED" `isInfixOf`)
    sout `shouldNotSatisfy` (passedOver `isInfixOf`)

  it "says nothing where every event was taken" $ do
    Output ec sout _ <- runL4 bin ["run", taken]
    ec `shouldBe` ExitSuccess
    sout `shouldNotSatisfy` (passedOver `isInfixOf`)

  -- legalese/l4-ide#1206: an event that a later one hands to a LEST was taken, and one that nothing took
  -- is still named when another event of the same party at the same instant was
  it "names an event that nothing took, and not one that a later event hands to a LEST, in l4 run and in l4 explore" $ do
    Output ec sout _ <- runL4 bin ["run", handoff]
    ec `shouldBe` ExitSuccess
    let results = [ drop 2 l | l <- map (filter (/= '\r')) (lines sout), "  FULFILLED" == l || "  DEONTIC BREACHED:" == l ]
    results `shouldBe` ["FULFILLED", "DEONTIC BREACHED:", "FULFILLED", "FULFILLED"]
    -- the first trace's refund fulfils it; the third names the wrong-valued refund only; the fourth is over with the first of two identical ones
    occurrences passedOver sout `shouldBe` 1
    sout `shouldSatisfy` ("HISTORY EVENTS PASSED OVER 1: event 2, `PARTY theLandlord DOES Refund OF alice AT 11` (no obligation took it" `isInfixOf`)
    Output eec eout _ <- runL4 bin ["explore", handoff, "--from-trace", "--max-depth", "0"]
    eec `shouldBe` ExitSuccess
    -- the explorer lists bob's late signature too, which is after the end in three of them
    occurrences passedOver eout `shouldBe` 4
    eout `shouldSatisfy` ("HISTORY EVENTS PASSED OVER 1: event 3, `PARTY bob DOES Sign OF bob AT 12` (the contract was already fulfilled)" `isInfixOf`)
    eout `shouldSatisfy` ("HISTORY EVENTS PASSED OVER 2: event 2, `PARTY theLandlord DOES Refund OF alice AT 11` (no obligation took it" `isInfixOf`)
    eout `shouldSatisfy` ("HISTORY EVENTS PASSED OVER 2: event 3, `PARTY theLandlord DOES Refund OF theLandlord AT 11` (the contract was already fulfilled)" `isInfixOf`)

  -- legalese/l4-ide#1324: an ROR that the machine runs apart from its other alternative logs the
  -- second alternative's looks at the earlier events again, further on than the point where the
  -- log parts from the position's, and those repeats were read as alice's event being taken
  it "names an event that nothing took under an ROR held apart from its other alternative, as under one run in step" $ do
    Output ec sout _ <- runL4 bin ["run", heldApart]
    ec `shouldBe` ExitSuccess
    occurrences passedOver sout `shouldBe` 2
    let note = "HISTORY EVENTS PASSED OVER 1: event 2, `PARTY alice DOES pay OF 7 AT 2` (no obligation took it"
    occurrences note sout `shouldBe` 2
    Output eec eout _ <- runL4 bin ["explore", heldApart, "--from-trace", "--max-depth", "0"]
    eec `shouldBe` ExitSuccess
    occurrences note eout `shouldBe` 2
    eout `shouldNotSatisfy` ("no history event passed over" `isInfixOf`)

  -- legalese/l4-ide#893: the replay behind the note cannot answer a read of the norm log, so it took
  -- nothing, and the note named both acts of a history in which both were taken
  it "does not name the acts of a contract that reads the norm log as passed over, and says that they were not checked" $ do
    Output ec sout _ <- runL4 bin ["run", readsTheRecord]
    ec `shouldBe` ExitSuccess
    map (filter (/= '\r')) (lines sout) `shouldSatisfy` ("  FULFILLED" `elem`)
    sout `shouldNotSatisfy` (passedOver `isInfixOf`)
    sout `shouldNotSatisfy` ("no obligation took it" `isInfixOf`)
    occurrences "Events passed over are not checked for a contract that reads the norm log" sout `shouldBe` 1
    -- l4 explore refuses such a contract, so the note does not send the reader there
    sout `shouldNotSatisfy` ("l4 explore FILE --from-trace" `isInfixOf`)

  it "says nothing of the check where the result of a contract that reads is a breach" $ do
    Output ec sout _ <- runL4 bin ["run", readsTheRecordBreach]
    ec `shouldBe` ExitSuccess
    sout `shouldNotSatisfy` ("not checked for a contract that reads" `isInfixOf`)
    sout `shouldNotSatisfy` (passedOver `isInfixOf`)
