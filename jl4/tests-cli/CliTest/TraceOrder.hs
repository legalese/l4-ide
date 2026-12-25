-- | Black-box tests for legalese/l4-ide#1348: the events of a @#TRACE@ that
-- starts at a number are taken in the order the run puts them in, by every
-- command that reads them. @l4 explore --from-trace@ judges the history in that
-- order, and so does the note @l4 run@ prints under a @FULFILLED@ result, so an
-- event that is written after a later one is not found "already fulfilled"; and
-- the clock @l4 lts@ says is the time of the last event in that order, a
-- @WAITUNTIL@ counting as one, as the clock @l4 run@ says is. @l4 explore@ takes
-- the events in the run's order except where the reference page on dated traces
-- says it differs (the section "A trace that starts at a number says where its
-- clock stands": it works each history time out to a number first, and refuses a
-- history event written as an expression), and the tests below pin those
-- differences too.
module CliTest.TraceOrder (spec, fixtures) where

import Data.List (isInfixOf, isPrefixOf, tails)
import Data.Time.Clock (diffUTCTime, getCurrentTime)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "examples" </> "ok"

history, waituntil, unplaced, eventExpr, ended, eventRule, recall, heldApart, lateSigner, dated, grind, neverReached, neverReachedThenAnother, slowNeverReached, heavyStart, overTheBound, owedNote :: FilePath
history = dir </> "trace-order-history.l4"
waituntil = dir </> "trace-order-waituntil.l4"
unplaced = dir </> "trace-order-unplaced.l4"
eventExpr = dir </> "trace-order-event-expr.l4"
ended = dir </> "trace-order-ended.l4"
eventRule = dir </> "trace-order-event-rule.l4"
recall = dir </> "trace-order-recall.l4"
heldApart = dir </> "trace-order-held-apart.l4"
lateSigner = dir </> "trace-order-late-signer.l4"
dated = "tests-cli" </> "fixtures" </> "trace-order" </> "dated-out-of-order.l4"
grind = "tests-cli" </> "fixtures" </> "trace-order" </> "grind.l4"
neverReached = "tests-cli" </> "fixtures" </> "trace-order" </> "never-reached.l4"
neverReachedThenAnother = "tests-cli" </> "fixtures" </> "trace-order" </> "never-reached-then-another.l4"
slowNeverReached = "tests-cli" </> "fixtures" </> "trace-order" </> "slow-never-reached.l4"
heavyStart = "tests-cli" </> "fixtures" </> "trace-order" </> "heavy-start.l4"
overTheBound = "tests-cli" </> "fixtures" </> "trace-order" </> "over-the-bound.l4"
owedNote = "tests-cli" </> "fixtures" </> "trace-order" </> "owed-note-never-reached.l4"

fixtures :: [FilePath]
fixtures = [history, waituntil, unplaced, eventExpr, ended, eventRule, recall, heldApart, lateSigner, dated, grind, neverReached, neverReachedThenAnother, slowNeverReached, heavyStart, overTheBound, owedNote]

-- | The text of each evaluation of a run, in order: what follows each
-- @Evaluation[n]@ heading up to the next.
evaluations :: String -> [String]
evaluations out = case break (isHeading . trim) (lines (filter (/= '\r') out)) of
  (_, []) -> []
  (_, _ : rest) -> go rest
  where
    trim = dropWhile (== ' ')
    isHeading l = take 11 l == "Evaluation["
    go ls = case break (isHeading . trim) ls of
      (body, [])       -> [unlines body]
      (body, _ : more) -> unlines body : go more

-- | The coverage line of each exploration, in order.
coverageLines :: String -> [String]
coverageLines = filter (("Coverage:" `isInfixOf`)) . lines . filter (/= '\r')

-- | The clock each exploration of @l4 explore --from-trace@ says its history
-- left, in order: the words after @as at@ in its coverage line.
asAt :: String -> [String]
asAt out =
  [ takeWhile (/= ',') (drop (length needle) t)
  | l <- coverageLines out, t <- take 1 [ t' | t' <- tails l, needle `isPrefixOf` t' ] ]
  where needle = "as at "

-- | The clock each trace of an @l4 lts@ listing says it stands at, in order:
-- the words after @the clock stands at@ in its heading line.
clocks :: String -> [String]
clocks out =
  [ takeWhile (/= ' ') (drop (length needle) t)
  | l <- lines (filter (/= '\r') out), t <- take 1 [ t' | t' <- tails l, needle `isPrefixOf` t' ] ]
  where needle = "the clock stands at "

spec :: FilePath -> Spec
spec bin = describe "the events of a #TRACE are taken in the order the run puts them in (legalese/l4-ide#1348)" $ do
  let pingTaken n = "HISTORY EVENTS PASSED OVER 1: event " <> show (n :: Int) <> ", `PARTY tenant DOES ping AT 3` (no obligation took it)"

  it "names the ping taken by nobody in l4 explore --from-trace, whichever way the events are written" $ do
    Output ec sout _ <- runL4 bin ["explore", history, "--from-trace", "--max-depth", "0"]
    ec `shouldBe` ExitSuccess
    case coverageLines sout of
      [written, inOrder, named] -> do
        -- the ping is the second event as written, in the first and third trace
        written `shouldSatisfy` (pingTaken 2 `isInfixOf`)
        inOrder `shouldSatisfy` (pingTaken 1 `isInfixOf`)
        named `shouldSatisfy` (pingTaken 2 `isInfixOf`)
        -- and the contract is not found already fulfilled when the ping comes
        mapM_ (`shouldNotSatisfy` ("already fulfilled" `isInfixOf`)) [written, inOrder, named]
      other -> expectationFailure ("expected three coverage lines, got " <> show (length other))

  it "notes the same event under l4 run's result, for the traces written in either order" $ do
    Output ec sout _ <- runL4 bin ["run", history]
    ec `shouldBe` ExitSuccess
    case evaluations sout of
      [written, inOrder, named] -> do
        written `shouldSatisfy` (pingTaken 2 `isInfixOf`)
        inOrder `shouldSatisfy` (pingTaken 1 `isInfixOf`)
        named `shouldSatisfy` (pingTaken 2 `isInfixOf`)
      other -> expectationFailure ("expected three evaluations, got " <> show (length other))

  it "says the clock l4 run says, for a WAITUNTIL written after a later event and for a start later than the event" $ do
    Output ec rout _ <- runL4 bin ["run", waituntil]
    ec `shouldBe` ExitSuccess
    case evaluations rout of
      [behind, later, _ended] -> do
        behind `shouldSatisfy` ("WITHIN 7" `isInfixOf`)
        behind `shouldSatisfy` ("the clock stands at 3" `isInfixOf`)
        later `shouldSatisfy` ("WITHIN 17" `isInfixOf`)
        later `shouldSatisfy` ("the clock stands at 3" `isInfixOf`)
      other -> expectationFailure ("expected three evaluations, got " <> show (length other))
    Output ec' lout _ <- runL4 bin ["lts", waituntil]
    ec' `shouldBe` ExitSuccess
    -- the third trace is breached by its WAITUNTIL at 12, and the payment written after it is looked at by nothing
    clocks lout `shouldBe` ["3", "3", "12"]
    lout `shouldSatisfy` ("due by 10 (7 from now)" `isInfixOf`)
    lout `shouldSatisfy` ("due by 20 (17 from now)" `isInfixOf`)
    Output _ eout _ <- runL4 bin ["explore", waituntil, "--from-trace", "--max-depth", "0"]
    eout `shouldSatisfy` ("as at 12, after the history" `isInfixOf`)

  it "says the clock l4 run says, for a name that cannot be worked out before the events run" $ do
    Output ec rout _ <- runL4 bin ["run", unplaced]
    ec `shouldBe` ExitSuccess
    case evaluations rout of
      [first, second, evaltrace, _fulfilled] -> do
        first `shouldSatisfy` ("the clock stands at 3" `isInfixOf`)
        second `shouldSatisfy` ("the clock stands at 5" `isInfixOf`)
        evaltrace `shouldSatisfy` ("the clock stands at 3" `isInfixOf`)
      other -> expectationFailure ("expected four evaluations, got " <> show (length other))
    Output ec' lout _ <- runL4 bin ["lts", unplaced]
    ec' `shouldBe` ExitSuccess
    -- the last trace is fulfilled by the payment at the name, 5, and the ping at 3 written after it is looked at by nothing
    clocks lout `shouldBe` ["3", "5", "5"]

  it "puts an event written EVENT p a t in time order by its time, as PARTY p DOES a AT t is: l4 run, its note and l4 lts agree" $ do
    Output ec rout _ <- runL4 bin ["run", eventExpr]
    ec `shouldBe` ExitSuccess
    case evaluations rout of
      [nameLive, numberLive, nameFul, numberFul, partyFul] -> do
        -- the ping at 4 is taken first, so the clock ends at the event written at 9, whichever way the 4 is written
        mapM_ (`shouldSatisfy` ("the clock stands at 9" `isInfixOf`)) [nameLive, numberLive]
        -- and the ping at 4 comes before the payment at 9, which nothing took it for, whichever way the events are written
        nameFul `shouldSatisfy` ("event 2, `PARTY tenant DOES ping AT four` (no obligation took it)" `isInfixOf`)
        numberFul `shouldSatisfy` ("event 2, `PARTY tenant DOES ping AT 4` (no obligation took it)" `isInfixOf`)
        partyFul `shouldSatisfy` ("event 2, `PARTY tenant DOES ping AT four` (no obligation took it)" `isInfixOf`)
      other -> expectationFailure ("expected five evaluations, got " <> show (length other))
    Output ec' lout _ <- runL4 bin ["lts", eventExpr]
    ec' `shouldBe` ExitSuccess
    clocks lout `shouldBe` ["9", "9", "9", "9", "9"]

  it "stands where a contract ended, whatever the events after the end are, and whatever times they share with events before it" $ do
    Output ec lout _ <- runL4 bin ["lts", ended]
    ec `shouldBe` ExitSuccess
    -- breached at 12 (with a ping at 5 before, and a payment or a second ping at 5 after), fulfilled at 8 (with a
    -- ping at 2 before and a WAITUNTIL at 2 after)
    clocks lout `shouldBe` ["12", "12", "8", "12"]
    Output ec' ejson _ <- runL4 bin ["lts", ended, "--json"]
    ec' `shouldBe` ExitSuccess
    -- the end the run records for each breach
    length (filter ("\"seenAt\": 12" `isPrefixOf`) (tails (filter (/= '\r') ejson))) `shouldBe` 3
    Output ec'' eout _ <- runL4 bin ["explore", ended, "--from-trace", "--max-depth", "0"]
    ec'' `shouldBe` ExitSuccess
    asAt eout `shouldBe` ["12", "12", "8", "12"]

  it "reads the time of an event given as a rule that names one from the run, and takes the last event in the run's order" $ do
    Output ec rout _ <- runL4 bin ["run", eventRule]
    ec `shouldBe` ExitSuccess
    case evaluations rout of
      [early, _fulfilled] -> do
        early `shouldSatisfy` ("WITHIN 17" `isInfixOf`)
        early `shouldSatisfy` ("the clock stands at 3" `isInfixOf`)
      other -> expectationFailure ("expected two evaluations, got " <> show (length other))
    Output ec' lout _ <- runL4 bin ["lts", eventRule]
    ec' `shouldBe` ExitSuccess
    -- the second trace is fulfilled at 5, with pings written 8 then 6 after the end
    clocks lout `shouldBe` ["3", "8"]
    -- l4 explore reads history events written out and refuses the rule's event, naming it
    Output ec'' _ eerr <- runL4 bin ["explore", eventRule, "--from-trace", "--max-depth", "0"]
    ec'' `shouldBe` ExitFailure 1
    eerr `shouldSatisfy` ("the history's event `the early ping` is written as an expression" `isInfixOf`)

  it "stands at the time the run read for the last event of a contract that has not ended, though the text works it out to another" $ do
    -- the last event's time reads the ledger: 4 in the run, 15 outside it
    Output ec rout _ <- runL4 bin ["run", recall]
    ec `shouldBe` ExitSuccess
    rout `shouldSatisfy` ("WITHIN 16" `isInfixOf`)
    rout `shouldSatisfy` ("the clock stands at 4" `isInfixOf`)
    Output ec' lout _ <- runL4 bin ["lts", recall]
    ec' `shouldBe` ExitSuccess
    clocks lout `shouldBe` ["4"]
    lout `shouldSatisfy` ("due by 20 (16 from now)" `isInfixOf`)
    -- l4 explore works the history time out without the run's ledger, as the reference page says
    -- (the exit status is 3 here: the contract is still open and `--max-depth 0` stops at the history)
    Output _ eout _ <- runL4 bin ["explore", recall, "--from-trace", "--max-depth", "0"]
    asAt eout `shouldBe` ["15"]

  it "stands where the run does when an alternative held apart from the other is lost early, so that the log ends with it" $ do
    -- the live alternative looks at every event first, then the lost one's log follows
    Output ec rout _ <- runL4 bin ["run", heldApart]
    ec `shouldBe` ExitSuccess
    case evaluations rout of
      [apart, inStep] -> do
        apart `shouldSatisfy` ("WITHIN 2" `isInfixOf`)
        apart `shouldSatisfy` ("the clock stands at 8" `isInfixOf`)
        inStep `shouldSatisfy` ("the clock stands at 2" `isInfixOf`)
      other -> expectationFailure ("expected two evaluations, got " <> show (length other))
    Output ec' lout _ <- runL4 bin ["lts", heldApart]
    ec' `shouldBe` ExitSuccess
    clocks lout `shouldBe` ["8", "2"]
    lout `shouldSatisfy` ("due by 10 (2 from now)" `isInfixOf`)
    Output _ eout _ <- runL4 bin ["explore", heldApart, "--from-trace", "--max-depth", "0"]
    asAt eout `shouldBe` ["8", "2"]
    Output _ rout' _ <- runL4 bin ["run", lateSigner]
    rout' `shouldSatisfy` ("the clock stands at 8" `isInfixOf`)
    Output _ lout' _ <- runL4 bin ["lts", lateSigner]
    clocks lout' `shouldBe` ["8"]
    Output _ eout' _ <- runL4 bin ["explore", lateSigner, "--from-trace", "--max-depth", "0"]
    asAt eout' `shouldBe` ["8"]

  it "refuses a dated trace written out of date order in l4 explore --from-trace, in the words l4 run and l4 lts use" $ do
    let refusal = "This #TRACE's events must be written in date order: an event at 2026-06-04, Thursday is written after 2026-06-06, Saturday"
    Output _ rout _ <- runL4 bin ["run", dated]
    rout `shouldSatisfy` (refusal `isInfixOf`)
    Output _ lout _ <- runL4 bin ["lts", dated]
    lout `shouldSatisfy` (refusal `isInfixOf`)
    Output ec _ eerr <- runL4 bin ["explore", dated, "--from-trace", "--max-depth", "0"]
    ec `shouldBe` ExitFailure 1
    eerr `shouldSatisfy` (refusal `isInfixOf`)

  it "holds the working out of a time to --eval-timeout in l4 lts, as it does in l4 run" $ do
    -- With the limit held, `l4 lts` stops after about a second for each working out of the
    -- time, which took 3 to 4 seconds on a 10-core Mac. A build that left the limit off
    -- while the time is placed took 55 seconds there, since each working out then ran to
    -- the bound the run puts on a time before its events, so the bound below is more than
    -- nine times the first and less than three quarters of the second.
    started <- getCurrentTime
    Output _ lout _ <- runL4 bin ["lts", grind, "--eval-timeout", "1"]
    finished <- getCurrentTime
    lout `shouldSatisfy` ("I stopped the run: this took longer than 1 second" `isInfixOf`)
    (realToFrac (diffUTCTime finished started) :: Double) `shouldSatisfy` (< 40)

  -- legalese/l4-ide#1349. A time that never ends, written for an event the run never reaches, was worked
  -- out by `l4 lts` and by the note under `l4 run`'s result under the counted work number alone: 10 000 000
  -- steps, which took 8.2 s (`l4 lts`) and 10.7 s (`l4 run`) on a 10-core Mac on 2026-12-25, one run each,
  -- before the change, and 0.05 s and 0.07 s after it (1.7 s for a first `l4 run`, which loaded the
  -- libraries cold). Each now holds the time of an event to the bound that the run puts on a time before its
  -- events. The bound below is under the shortest reading from before the change and three times the
  -- longest from after it. A start, and what `l4 explore` reads, are not held to it: a number is needed
  -- there, and the tests say what each does.
  describe "a time worked out from outside the run is held to the bound the run puts on it (legalese/l4-ide#1349)" $ do
    let timed args = do
          started <- getCurrentTime
          out <- runL4 bin args
          finished <- getCurrentTime
          pure (out, realToFrac (diffUTCTime finished started) :: Double)
        bound = 5

    it "finishes l4 run on a time that never ends, for an event the run never reaches, with the result it had" $ do
      (Output ec sout _, took) <- timed ["run", neverReached]
      ec `shouldBe` ExitSuccess
      case evaluations sout of
        [only] -> do
          only `shouldSatisfy` ("FULFILLED" `isInfixOf`)
          only `shouldNotSatisfy` ("HISTORY EVENTS PASSED OVER" `isInfixOf`)
        other -> expectationFailure ("expected one evaluation, got " <> show (length other))
      (took < bound) `shouldBe` True

    it "finishes l4 lts on it, at the clock where the contract ended" $ do
      (Output ec lout _, took) <- timed ["lts", neverReached]
      ec `shouldBe` ExitSuccess
      clocks lout `shouldBe` ["1"]
      lout `shouldSatisfy` ("FULFILLED" `isInfixOf`)
      (took < bound) `shouldBe` True

    it "gives a trace that is owed a note the note, under --eval-timeout 3, though a time that never ends is written after its events" $ do
      -- the replay used to run the time to the limit, 3 s in, and the trace had no note
      (Output ec sout _, took) <- timed ["run", owedNote, "--eval-timeout", "3"]
      ec `shouldBe` ExitSuccess
      case evaluations sout of
        [only] -> only `shouldSatisfy` ("HISTORY EVENTS PASSED OVER 1: event 1, `PARTY tenant DOES ping AT 1` (no obligation took it)" `isInfixOf`)
        other -> expectationFailure ("expected one evaluation, got " <> show (length other))
      (took < bound) `shouldBe` True

    it "leaves the time of an event that is over the bound out of the clock in l4 lts, and has l4 explore read it" $ do
      -- 30 000 iterations of a loop come to 50 after about a tenth of a second, which is over the bound
      Output ec lout _ <- runL4 bin ["lts", overTheBound]
      ec `shouldBe` ExitSuccess
      clocks lout `shouldBe` ["1"]
      Output _ eout _ <- runL4 bin ["explore", overTheBound, "--from-trace", "--max-depth", "0"]
      asAt eout `shouldBe` ["50"]

    it "reads a trace's start, written as a name, however long it takes: the clock begins at it in l4 lts and l4 explore" $ do
      Output ec lout _ <- runL4 bin ["lts", heavyStart]
      ec `shouldBe` ExitSuccess
      clocks lout `shouldBe` ["50"]
      lout `shouldSatisfy` ("due by 60 (10 from now)" `isInfixOf`)
      Output _ eout _ <- runL4 bin ["explore", heavyStart, "--from-trace", "--max-depth", "0"]
      asAt eout `shouldBe` ["50"]

    it "refuses a history time that goes over the step limit in plain sentences, naming the limit" $ do
      -- the time never ends, and the limit is set low so that the refusal is quick
      Output ec _ eerr <- runL4 bin ["explore", neverReached, "--from-trace", "--max-depth", "0", "--max-steps", "1000"]
      ec `shouldBe` ExitFailure 1
      eerr `shouldSatisfy` ("which could not be worked out, so it cannot say when it happened. I stopped evaluating: it took more than 1000 steps" `isInfixOf`)

    it "explores every trace whose history names a time that is over the bound, as it did, and says where the clock stands" $ do
      -- the reference page on dated traces says why `l4 explore` stands at 5 where `l4 run` stands at 3 for the first trace (legalese/l4-ide#1369)
      Output _ eout eerr <- runL4 bin ["explore", unplaced, "--from-trace", "--max-depth", "0"]
      asAt eout `shouldBe` ["5", "5", "5"]
      (eout <> eerr) `shouldNotSatisfy` ("so it cannot say when it happened" `isInfixOf`)

    it "gives the trace after it no note under --eval-timeout 3, as the file gives it with no limit" $ do
      Output ec sout _ <- runL4 bin ["run", neverReachedThenAnother, "--eval-timeout", "3"]
      ec `shouldBe` ExitSuccess
      case evaluations sout of
        [first, second] -> do
          first `shouldSatisfy` ("FULFILLED" `isInfixOf`)
          second `shouldSatisfy` ("FULFILLED" `isInfixOf`)
          second `shouldNotSatisfy` ("HISTORY EVENTS PASSED OVER" `isInfixOf`)
        other -> expectationFailure ("expected two evaluations, got " <> show (length other))

    -- a time that takes about 40 s to work out is held to the limits of the command, and each
    -- trace's replay has its own stop, so the limit that one passes does not refuse the next one's
    it "gives each trace's replay its own stop: a limit passed in one gives the next no false note, and the next after it its true one" $ do
      (Output ec sout _, took) <- timed ["run", slowNeverReached, "--eval-timeout", "1"]
      ec `shouldBe` ExitSuccess
      case evaluations sout of
        [slow, fulfilled, passed] -> do
          slow `shouldSatisfy` ("FULFILLED" `isInfixOf`)
          slow `shouldNotSatisfy` ("HISTORY EVENTS PASSED OVER" `isInfixOf`)
          fulfilled `shouldSatisfy` ("FULFILLED" `isInfixOf`)
          fulfilled `shouldNotSatisfy` ("HISTORY EVENTS PASSED OVER" `isInfixOf`)
          passed `shouldSatisfy` ("HISTORY EVENTS PASSED OVER 1: event 1, `PARTY tenant DOES ping AT 1` (no obligation took it)" `isInfixOf`)
        other -> expectationFailure ("expected three evaluations, got " <> show (length other))
      -- the first trace's replay ends at the limit, about a second in, and nothing else takes long
      (took < 30) `shouldBe` True
