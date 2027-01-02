-- | What @l4 verify@, @prove@, @coverage@ and @lts@ did on unstable before
-- main's commands replaced them, and still do. Each example also holds on
-- unstable a3aa5e187f, which is where its expectations come from.
module CliTest.Ports (spec) where

import Control.Monad (forM_)
import Data.Aeson (Value)
import Data.List (isInfixOf, isPrefixOf, nub, sort)
import System.IO.Temp (withSystemTempDirectory)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Timeout (timeout)
import Test.Hspec

import CliTest.Common
import CliTest.Prove (withStubSolvers)
import CliTest.Report hiding (fixtures)
import CliTest.StubReply (StubReply (..))

-- | A decision of a @l4 verify --format json@ report, by its name. A decision
-- the report does not list fails the test.
decision :: Value -> String -> Value
decision report name =
  case [ d | d <- decisionsIn report, stringAt "name" d == Just name ] of
    [d] -> d
    ds -> error ("expected one decision named " <> name <> ", found " <> show (length ds))

findingsIn :: Value -> String -> [Value]
findingsIn report = arrayAt "findings" . decision report

stringsOf :: String -> Value -> [String]
stringsOf k v = [ s | x <- arrayAt k v, Just s <- [stringValue x] ]

-- | The reasons a decision may refuse with. unstable's report lists them
-- under @refusals@, main's under @mayRefuse@.
reasons :: Value -> [String]
reasons d = case field "refusals" d of
  Just _ -> stringsOf "refusals" d
  Nothing -> stringsOf "mayRefuse" d

spec :: FilePath -> Spec
spec bin = describe "ported from unstable's analysis commands" $ do
  let run = runner bin
      verifyJson args = jsonRun run ("verify" : "--format" : "json" : args)

  -- @x is recorded as 7@ is FALSE before the RECORD and TRUE after it, so
  -- the two reads are two atoms, and @NOT A AND ... AND A@ is no contradiction.
  it "verify: a ledger read is its own atom at each occurrence" $ do
    (code, report) <- verifyJson [fixtureDir </> "verify-ledger-reads.l4"]
    findingsIn report "top" `shouldBe` []
    findingsIn report "`x is recorded as`" `shouldBe` []
    code `shouldBe` ExitSuccess

  -- The prelude's TBD is a rule not yet written and not a refusal. The report
  -- sets it apart in its own field, and reads it as one more condition that can
  -- be TRUE or FALSE.
  it "verify: a rule not yet written (TBD) is told apart from a refusal" $ do
    (_, report) <- verifyJson [fixtureDir </> "verify-refuse-imports.l4"]
    let tbd = ["TBD: this rule has not been written yet"]
    stringsOf "placeholders" (decision report "`reads TBD`") `shouldBe` tbd
    stringsOf "placeholders" (decision report "`reads TBD and a refusal`") `shouldBe` tbd
    stringsOf "placeholders" (decision report "`reads an imported refusal`") `shouldBe` []
    reasons (decision report "`reads TBD`") `shouldBe` []
    reasons (decision report "`reads TBD and a refusal`") `shouldBe` ["the age limit is not modelled"]
    findingsIn report "`reads TBD`" `shouldBe` []
    summaryInt "placeholders" report `shouldBe` Just 2
    summaryInt "mayRefuse" report `shouldBe` Just 2

  it "verify --fail-on-may-refuse: TBD alone does not fail the run" $ do
    (code, _, _) <- run Nothing ["verify", "--fail-on-may-refuse", fixtureDir </> "verify-refuse-tbd-only.l4"]
    code `shouldBe` ExitSuccess

  -- A finding that says a condition adds nothing, or what the rule comes
  -- to, holds only where the rule answers, if the rule may refuse, and says
  -- so.
  it "verify: a finding about a rule that may refuse says where the rule answers" $ do
    (_, report) <- verifyJson [fixtureDir </> "verify-refuse-answers.l4"]
    let said name = [ m | f <- findingsIn report name, stringAt "kind" f /= Just "unsat", Just m <- [stringAt "message" f] ]
    said "redundant" `shouldSatisfy` \ms -> not (null ms) && not (any ("where the rule answers" `isPrefixOf`) ms)
    forM_ mayRefuseWithFindings \name ->
      (name, said name) `shouldSatisfy` \(_, ms) -> not (null ms) && all ("where the rule answers, " `isPrefixOf`) ms

  -- A REFUSE is one more condition that can be TRUE or FALSE, so a rule that can
  -- only refuse or be FALSE has no finding, and is marked.
  it "verify: a rule that can only refuse or be FALSE is marked, and has no finding" $ do
    (code, report) <- verifyJson [fixtureDir </> "verify" </> "refuses.l4"]
    findingsIn report "`may sign`" `shouldBe` []
    findingsIn report "`may sign before a witness`" `shouldBe` []
    reasons (decision report "`may sign`") `shouldBe` ["minors are not covered"]
    reasons (decision report "`may sign before a witness`") `shouldBe` ["minors are not covered"]
    code `shouldBe` ExitSuccess

  -- A called rule that matches on a constructor says what the comparison says,
  -- so the two conditions below are one, and each makes the other redundant.
  it "verify: reads a WHEN on a constructor through a call as the comparison" $ do
    (_, report) <- verifyJson [fixtureDir </> "ports-enum-read-through.l4"]
    length (findingsIn report "eligible") `shouldBe` 2

  -- A z3 older than the one l4 is tested with is not helped by more time,
  -- and the report says so, once, however many claims it ran out of time on.
  it "prove: says, once, that a z3 which ran out of time is old" $
    withStubSolvers [("z3", Hangs)] \dir env -> do
      writeFile (dir </> "z3.says-version") "Z3 version 4.8.12 - 64 bit\n"
      (_, out, _) <- run (Just env) ["prove", "--timeout", "1", fixtureDir </> "ports-old-z3.l4"]
      length [ () | l <- lines out, "is older than" `isInfixOf` l ] `shouldBe` 1
      out `shouldSatisfy` ("z3 4.8.12 is older than" `isInfixOf`)
      out `shouldNotSatisfy` ("raise --timeout" `isInfixOf`)
  -- A module that reads the norm log is refused, and says so. A what-if
  -- builds no log, so every read would find nothing.
  it "lts: refuses a module that reads the norm log" $ do
    (code, _, err) <- run Nothing ["lts", "examples/ok/norm-log/treaty-article-4.l4"]
    code `shouldBe` ExitFailure 1
    err `shouldSatisfy` ("l4 lts does not support that yet" `isInfixOf`)

  -- A listing shows no ledger row, so it works out no recorded value.
  -- One that does takes well over a minute here: it works the value out again
  -- at each situation it looks into.
  it "lts: does not work out a ledger row that it never shows" $ do
    done <- timeout (40 * 1000000) (run Nothing ["lts", fixtureDir </> "ports-lts-ledger-display.l4"])
    fmap (\(code, _, _) -> code) done `shouldBe` Just ExitSuccess

  -- L-traps: the look-ahead reads a deadline written as a name, with the
  -- readers the what-if reads it with. Unread, no act was found to end it.
  it "lts: looks ahead past a deadline written as the name of an imported rule" $ do
    (_, out, _) <- run Nothing ["lts", fixtureDir </> "ports-lts-named-deadline.l4"]
    out `shouldSatisfy` ("it can end fulfilled: buyer does pay now (at 0), then nothing happens by 10" `isInfixOf`)
  -- The dates a date input is tried at hold the edges unstable tried, so a
  -- case is reached without a solver only where unstable reached it.
  it "coverage: tries a date before the year 0 and the March after 1900's February" $
    withStubSolvers [("z3", Says "unknown\n" 0)] \_ env -> do
      (_, out, _) <- run (Just env) ["coverage", "--all", fixtureDir </> "ports-coverage-dates.l4"]
      -- unstable writes a date as the call that makes it, main as words
      let tried words' call = words' `isInfixOf` out || call `isInfixOf` out
      tried "d = 29 February -4 " "d = DATE_FROM_DMY OF 29, 2, -4 " `shouldBe` True
      tried "d = 1 March 1900 " "d = DATE_FROM_DMY OF 1, 3, 1900 " `shouldBe` True

  -- A local whose value is a function is kept where it is called with an
  -- argument. Without its definition the two calls of `helper` read as one
  -- condition, and the rule was reported as one that no input makes TRUE.
  it "verify: keeps a local that is still called with arguments, so two of it are not one condition" $ do
    (code, report) <- verifyJson [fixtureDir </> "ports-local-applied.l4"]
    findingsIn report "differ" `shouldBe` []
    code `shouldBe` ExitSuccess

  -- FP1: twenty ORs of eight two-condition ANDs, which took five times
  -- unstable's time. The bytes allocated do not depend on how busy the machine
  -- is: unstable allocates 6e9 here, and a walk that compiles all that holds
  -- beside each part again allocated 31e9.
  it "verify: a walk over a wide rule compiles what must hold once" $
    withSystemTempDirectory "l4-ports-verify" \dir -> do
      let stats = dir </> "stats"
      Output code _ _ <-
        runL4WithEnvExtra [("GHCRTS", "-t" <> stats <> " --machine-readable")] bin
          ["verify", fixtureDir </> "verify" </> "wide-eight-twenty.l4"]
      code `shouldBe` ExitSuccess
      counts <- read . dropWhile (/= '[') <$> readFile stats :: IO [(String, String)]
      fmap read (lookup "allocated_bytes" counts) `shouldSatisfy` maybe False (< (12000000000 :: Integer))

  -- Once every row has its examples there is nothing more to look for. The same
  -- file took 15e9 bytes where the combinations of TRUE and FALSE were tried to
  -- the end, and takes 1.2e9.
  it "coverage: stops trying combinations once every row has its examples" $
    withSystemTempDirectory "l4-ports-coverage" \dir -> do
      let stats = dir </> "stats"
      Output _ out _ <-
        runL4WithEnvExtra [("GHCRTS", "-t" <> stats <> " --machine-readable")] bin
          ["coverage", fixtureDir </> "verify" </> "wide-eight-twenty.l4"]
      out `shouldSatisfy` ("20 decisions covered: 40 buckets, 40 witnessed" `isInfixOf`)
      counts <- read . dropWhile (/= '[') <$> readFile stats :: IO [(String, String)]
      fmap read (lookup "allocated_bytes" counts) `shouldSatisfy` maybe False (< (5000000000 :: Integer))

  -- A WHEN that is only a name matches whatever is left. The walk over the
  -- conditions did not end on it, so the run has little memory and time to do it in.
  it "coverage: ends on a CONSIDER whose last WHEN is only a name" $ do
    done <- timeout (60 * 1000000) $
      runL4WithEnvExtra [("GHCRTS", "-M1g")] bin ["coverage", "--all", "--json", fixtureDir </> "ports-when-only-a-name.l4"]
    let ended = fmap (\(Output code _ _) -> code) done
    -- it ended; without a solver one row is left undecided and the status is 2
    ended `shouldSatisfy` (`elem` [Just ExitSuccess, Just (ExitFailure 2)])
    whereZ3 $ ended `shouldBe` Just ExitSuccess
    (_, report) <- jsonRun run ["coverage", "--all", "--json", fixtureDir </> "ports-when-only-a-name.l4"]
    let answers name = nub (sort [ a | b <- arrayAt "buckets" (decision report name), w <- arrayAt "witnesses" b, Just a <- [stringAt "answer" w] ])
    answers "`fee by colour`" `shouldBe` ["1", "2"]
    -- the name stands for what is looked at, in a condition of its own arm too
    answers "`fee by number`" `shouldBe` ["5", "7", "8"]
    answers "`large, by its other name`" `shouldBe` ["FALSE", "TRUE"]

  -- A rule's own meaning for an operator is not the built-in one's.
  it "verify: does not take a rule's own operator for the built-in one" $ do
    forM_ ["ports-own-operators.l4", "ports-own-order-of-dates.l4"] \file -> do
      (ran, _, _) <- run Nothing ["run", fixtureDir </> file]
      (file, ran) `shouldBe` (file, ExitSuccess)
      (_, report) <- verifyJson [fixtureDir </> file]
      (file, [ (name, kind) | d <- decisionsIn report, Just name <- [stringAt "name" d], f <- arrayAt "findings" d, Just kind <- [stringAt "kind" f], kind == "unsat" ])
        `shouldBe` (file, [])

  it "verify: still reads the date library's order as the calendar's" $ withZ3 $ do
    (ran, _, _) <- run Nothing ["run", fixtureDir </> "ports-library-order-of-dates.l4"]
    ran `shouldBe` ExitSuccess
    (_, report) <- verifyJson [fixtureDir </> "ports-library-order-of-dates.l4"]
    [ stringAt "kind" f | f <- findingsIn report "`later in the same year`" ] `shouldBe` [Just "unsat"]

  it "coverage, verify: a rule with an @nlg line is found, and reported, by its name alone" $
    forM_ [["coverage", "--json"], ["verify", "--format", "json"]] \args -> do
      (code, report) <- jsonRun run (args <> ["--decision", "in order", fixtureDir </> "ports-rule-with-nlg.l4"])
      (args, map (stringAt "name") (decisionsIn report)) `shouldBe` (args, [Just "`in order`"])
      -- without a solver, coverage leaves a row undecided and its status is 2
      (if args == ["coverage", "--json"] then whereZ3 else id) $
        (args, code) `shouldBe` (args, ExitSuccess)

  -- A WITH that gives a section GIVEN its value at a call. unstable decided the
  -- claims that hold, and the walk that reads the claim did not read the call.
  it "prove: decides a WITH that gives a section GIVEN its value, and asks for every value of one it leaves" $ withZ3 $ do
    (_, report) <- jsonRun run ["prove", "--json", fixtureDir </> "ports-prove-with.l4"]
    let claims = arrayAt "assertions" report
    map (stringAt "verdict") claims `shouldBe` map Just ["holds", "holds", "proved", "refuted", "refuted"]
    [ stringAt "`the rate`" c | a <- claims, Just c <- [field "counterexample" a] ] `shouldBe` [Just "0", Just "5"]

  -- The pass that gives a WITH its meaning does not cross IMPORT, so a call from
  -- another file reads the GIVEN as it is, whatever the file it is in does.
  it "prove: reads a section GIVEN of an imported rule that a call from here leaves out" $ withZ3 $ do
    (_, report) <- jsonRun run ["prove", "--json", fixtureDir </> "ports-prove-with-importer.l4"]
    let claims = arrayAt "assertions" report
    map (stringAt "verdict") claims `shouldBe` map Just ["holds", "refuted", "refuted"]
    [ stringAt "`the rate`" c | a <- claims, Just c <- [field "counterexample" a] ] `shouldBe` [Just "3", Just "3"]

  -- A BUT WITH is written out as the record it makes before a condition is
  -- read, as for l4 prove, and the condition is shown as it was written.
  it "coverage: reads a BUT WITH inside a condition" $ do
    (_, report) <- jsonRun run ["coverage", "--json", fixtureDir </> "ports-coverage-update.l4"]
    let ds = decisionsIn report
    [ stringAt "status" b | d <- ds, b <- arrayAt "buckets" d ] `shouldBe` [Just "witnessed", Just "witnessed"]
    [ stringAt "text" p | d <- ds, p <- arrayAt "coverPoints" d ]
      `shouldBe` [Just "(`the applicant` BUT WITH age IS 43) EQUALS `the applicant`"]

  -- How many obligations may be open at once is one number, 10,000, for a run
  -- and for a list of them.
  it "run: 2,051 obligations open at once are within the limit" $ do
    (code, sout, _) <- run Nothing ["run", fixtureDir </> "ports-open-2050.l4"]
    (code, "obligations would be in force" `isInfixOf` sout, "obligations were open at once" `isInfixOf` sout)
      `shouldBe` (ExitSuccess, False, False)

 where
  mayRefuseWithFindings = ["`redundant, may refuse`"]
