-- | What the tests of @l4 prove@, @l4 coverage@ and @l4 verify@ that came
-- before main's checked, and that no other test of this tree checks. An
-- answer is read from the JSON report where it is carried there.
--
-- Where the program that is now built says something else than the one those
-- tests were written for, an example says which of the two is so: one that is
-- marked pending states what is right and is not so today.
module CliTest.Returned (spec, fixtures) where

import Control.Monad (forM_)
import Data.Aeson (Value (..), object, toJSON, (.=))
import qualified Data.Aeson.Key as Key
import Data.Foldable (fold)
import Data.List (intercalate, isInfixOf, isPrefixOf, isSuffixOf, nub, sort)
import System.Directory (doesFileExist, listDirectory)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common
import CliTest.Prove (withStubSolvers)
import CliTest.Report hiding (fixtures)
import CliTest.StubReply (StubReply (..))
import L4.Prove.Pin (pinnedZ3)

returned, proveFixture, plainFixture, coverageExample :: String -> FilePath
returned n = fixtureDir </> "returned" </> (n <> ".l4")
proveFixture n = fixtureDir </> "prove" </> (n <> ".l4")
plainFixture n = fixtureDir </> (n <> ".l4")
coverageExample n = "examples/coverage-report" </> (n <> ".l4")

fixtures :: [FilePath]
fixtures =
  map returned ["integers", "hash-name", "numbers", "third", "wrong-sat", "half-past", "far-witness", "eval-limit-first"]
    <> map proveFixture ["dates-catala-gate", "dates-catala-gate-order", "dates-catala-gate-serial", "placeholder-deep22", "placeholder-deep30", "z3-old"]
    <> map plainFixture ["date-from-dmy-wrap", "verify-unsat"]
    <> map coverageExample ["divide", "dates", "consider-shapes", "later-arm-covered", "consider", "consider-partial", "consider-limits", "consider-text"]

-- | What z3 and cvc5 print for @unsat@: the answer, and then the error they
-- give for the script's closing get-value.
stubUnsat :: StubReply
stubUnsat = Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 0

----------------------------------------------------------------------------
-- Reading the reports
----------------------------------------------------------------------------

-- | A run's exit status, its JSON report, and its standard error.
jsonOf :: FilePath -> Maybe [(String, String)] -> [String] -> IO (ExitCode, Value, String)
jsonOf bin env args = do
  Output code sout serr <- runL4WithEnv env bin args
  report <- decodeOrFail sout
  pure (code, report, serr)

-- | The one element of a list that satisfies the test, or a failure that says
-- what was looked for.
theOne :: String -> (a -> Bool) -> [a] -> IO a
theOne what p xs = case filter p xs of
  [x] -> pure x
  found -> do
    expectationFailure ("expected one " <> what <> ", found " <> show (length found))
    fail what

-- | The @#ASSERT@ of @l4 prove --json@ on this line.
assertionAt :: Int -> Value -> IO Value
assertionAt line report =
  theOne ("#ASSERT on line " <> show line) ((== Just line) . intAt "line") (arrayAt "assertions" report)

verdicts :: Value -> [(Maybe Int, Maybe String)]
verdicts report = [ (intAt "line" a, stringAt "verdict" a) | a <- arrayAt "assertions" report ]

-- | The decision of this name in a coverage report.
decisionNamed :: String -> Value -> IO Value
decisionNamed name report =
  theOne ("decision " <> name) ((== Just name) . fmap (filter (/= '`')) . stringAt "name") (decisionsIn report)

-- | The bucket of a decision where its conditions have these values:
-- 'Nothing' is a condition that has none.
bucketAt :: [Maybe Bool] -> Value -> IO Value
bucketAt values decision =
  theOne ("bucket " <> show values) ((== Just (toJSON values)) . field "assignment") (arrayAt "buckets" decision)

t, f :: Maybe Bool
t = Just True
f = Just False

witnesses :: Value -> [Value]
witnesses = arrayAt "witnesses"

-- | A bucket's status, and the answer at its first witness.
firstAnswer :: Value -> (Maybe String, Maybe String)
firstAnswer b = (stringAt "status" b, stringAt "answer" =<< case witnesses b of w : _ -> Just w; [] -> Nothing)

allStatuses :: Value -> [String]
allStatuses decision = [ s | b <- arrayAt "buckets" decision, Just s <- [stringAt "status" b] ]

covered :: Value -> Maybe Value
covered = field "covered"

-- | A JSON object of texts, such as the inputs of a witness.
objectFrom :: [(String, String)] -> Value
objectFrom pairs = object [ Key.fromString k .= v | (k, v) <- pairs ]

spec :: FilePath -> Spec
spec bin = do
  proveSpec bin
  coverageSpec bin
  coverageStubSpec bin
  verifySpec bin

----------------------------------------------------------------------------
-- l4 prove
----------------------------------------------------------------------------

proveSpec :: FilePath -> Spec
proveSpec bin = describe "l4 prove, checks made before main's tests took their place" $ do
  -- Run with @--emit-smt@: no solver is run.
  let emitted fixture body = withSystemTempDirectory "l4-returned-smt" \dir -> do
        Output code _ _ <- runL4 bin ["prove", fixture, "--emit-smt", dir]
        code `shouldBe` ExitSuccess
        files <- sort . filter (".smt2" `isSuffixOf`) <$> listDirectory dir
        body dir files
      declared script = filter ("(declare" `isPrefixOf`) (lines script)

  it "declares every NUMBER Real in the emitted SMT-LIB2, with a guard as the antecedent of the goal" $
    emitted (returned "integers") \dir files -> do
      length (filter (not . ("-premises.smt2" `isSuffixOf`)) files) `shouldBe` 6
      forM_ files \name -> do
        script <- readUtf8 (dir </> name)
        script `shouldSatisfy` ("(declare-const |l4_x| Real)" `isInfixOf`)
        declared script `shouldSatisfy` all (not . ("Int" `isInfixOf`))
      guarded <- readUtf8 (dir </> "integers-10-1.smt2")
      guarded `shouldSatisfy` ("(=> (is_int |l4_x|)" `isInfixOf`)

  it "keeps a shadowed name's numbered symbol apart from a name spelled `x#2`" $ do
    emitted (returned "hash-name") \dir _ -> do
      script <- readUtf8 (dir </> "hash-name-15-1.smt2")
      forM_ ["x", "x#2", "x_h2"] \symbol ->
        script `shouldSatisfy` (("(declare-const |l4_" <> symbol <> "| Real)") `isInfixOf`)
    -- three independent numbers, so the claim that x plus the first x is the third is FALSE somewhere
    withZ3 $ do
      (code, report, _) <- jsonOf bin Nothing ["prove", "--json", returned "hash-name"]
      code `shouldBe` ExitFailure 2
      verdicts report `shouldBe` [(Just 15, Just "refuted")]

  it "leaves a script that reaches no date as it was" $
    emitted (returned "numbers") \dir _ -> do
      script <- readUtf8 (dir </> "numbers-12-1.smt2")
      script `shouldNotSatisfy` ("l4.Date" `isInfixOf`)
      script `shouldNotSatisfy` ("l4.leap" `isInfixOf`)

  it "leaves the Catala witness gate refusing a DATE and each day-number built-in, and keeping the exhaustive grid" $ do
    let gate fixture = runL4 bin ["export", "catala", proveFixture fixture]
        refuses serr (decision, why) =
          serr `shouldSatisfy` (("no witness gate for `" <> decision <> "` (out of fragment: " <> why <> "); its ladder keeps the exhaustive grid") `isInfixOf`)
    Output code _ serr <- gate "dates-catala-gate"
    code `shouldBe` ExitSuccess
    refuses serr ("rate by year", "DATE")
    Output codeO _ serrO <- gate "dates-catala-gate-order"
    codeO `shouldBe` ExitSuccess
    refuses serrO ("rate by date", "DATE")
    Output codeS _ serrS <- gate "dates-catala-gate-serial"
    codeS `shouldBe` ExitFailure 1
    refuses serrS ("fee by day number", "a call to `DATE_SERIAL`")
    refuses serrS ("fee by date of a day number", "a call to `DATE_FROM_SERIAL`")

  it "raises, and does not wrap, at a day or a month that no Int holds" $ do
    Output _ sout serr <- runL4 bin ["run", plainFixture "date-from-dmy-wrap"]
    let out = filter (/= '\r') (sout <> serr)
    forM_
      [ "day=1, month=18446744073709551617, year=2020"
      , "day=18446744073709551617, month=1, year=2020"
      , "day=1, month=-18446744073709551615, year=2020" ] \invalid ->
        out `shouldSatisfy` (("DATE_FROM_DMY produced an invalid date from " <> invalid) `isInfixOf`)
    out `shouldNotSatisfy` ("DATE OF 1, 1, 2020" `isInfixOf`)
    out `shouldSatisfy` ("DATE OF 31, 12, 2020" `isInfixOf`)
    out `shouldSatisfy` ("DATE OF 1, 1, 100000000000000000000" `isInfixOf`)

  describe "says once that an old z3 may be why claims timed out" do
    let pinned = intercalate "." (map show (fold pinnedZ3))
        noted = filter ("may settle what this one ran out of time on" `isInfixOf`) . lines . filter (/= '\r')
        asked version reply body =
          withStubSolvers [("z3", reply)] \dir env -> do
            writeFile (dir </> "z3.says-version") ("Z3 version " <> version <> " - 64 bit\n")
            Output code sout _ <- runL4WithEnv (Just env) bin ["prove", proveFixture "z3-old", "--solver", "z3", "--timeout", "1"]
            -- the stand-in was asked, so what is not said is not for want of a question
            doesFileExist (dir </> "z3.in") `shouldReturn` True
            body code sout

    it "says nothing where no claim timed out" $
      asked "4.8.12" (Says "unknown" 0) \code sout -> do
        code `shouldBe` ExitFailure 3
        noted sout `shouldBe` []

    it "says nothing of a z3 at or above the pinned version, or of a version it cannot read" $ do
      pinned `shouldSatisfy` (not . null)
      forM_ [pinned, "999.0.0", "4.8.x"] \version ->
        asked version Hangs \code sout -> do
          code `shouldBe` ExitFailure 3
          noted sout `shouldBe` []

  it "writes a script for a record nested 22 and 30 levels deep that is no bigger than the levels" $
    forM_ ["placeholder-deep22", "placeholder-deep30"] \name ->
      emitted (proveFixture name) \dir files -> do
        files `shouldSatisfy` (not . null)
        forM_ files \file -> do
          script <- readUtf8 (dir </> file)
          length script `shouldSatisfy` (< 20000)

  -- The stand-in is asked first (@--solver-first@) and leaves the last claim
  -- open; the evaluator, which was stopped at the first, still decides it.
  it "settles by trying values a claim z3 leaves open, after another evaluation was stopped at the memory limit" $
    withStubSolvers [("z3", ByPosition [("eval-limit-first.l4:12:", Says "unknown" 0)] stubUnsat)] \_ env -> do
      (code, report, serr) <- jsonOf bin (Just env) ["prove", "--solver-first", "--json", returned "eval-limit-first"]
      code `shouldBe` ExitFailure 2
      verdicts report `shouldBe` [(Just 9, Just "unknown"), (Just 11, Just "proved"), (Just 12, Just "refuted")]
      stopped <- assertionAt 9 report
      stringAt "detail" stopped `shouldSatisfy` maybe False ("it used more than 2048 MB of memory" `isInfixOf`)
      stringAt "detail" stopped `shouldSatisfy` maybe False ("--max-memory-mb" `isInfixOf`)
      open <- assertionAt 12 report
      field "counterexample" open `shouldBe` Just (objectFrom [("x", "0")])
      [ stringAt "solver" a | a <- arrayAt "noAnswerFrom" open ] `shouldBe` [Just "z3"]
      serr `shouldNotSatisfy` ("I stopped the run" `isInfixOf`)

  -- The claim is FALSE at -1/3 alone, so no simpler value replaces the
  -- solver's, and a misread quotient is a value at which the evaluator says
  -- TRUE, which is a DEFECT.
  it "reads a quotient in cvc5's model, (/ (- 1) 3), as that quotient" $
    withStubSolvers
      [ ("z3", Says "unknown\n((l4_x 0.0) (l4.defined true) (l4.goal true))" 0)
      , ("cvc5", Says "sat\n((l4_x (/ (- 1) 3)) (l4.defined true) (l4.goal false))" 0) ] \_ env -> do
      (code, report, _) <- jsonOf bin (Just env) ["prove", "--solver-first", "--json", returned "third"]
      code `shouldBe` ExitFailure 2
      claim <- assertionAt 6 report
      stringAt "verdict" claim `shouldBe` Just "refuted"
      stringAt "answeredBy" claim `shouldBe` Just "cvc5"
      field "counterexample" claim `shouldBe` Just (objectFrom [("x", "-1 DIVIDED BY 3")])

  -- Without @--solver-first@: no value tried refutes the first claim, so the
  -- stand-in is asked, and the value it gives contradicts it. The second claim
  -- is the evaluator's own word that the first is TRUE at that value.
  it "calls it a DEFECT, and exits 4, where a solver asked after the trial of values gives a model at which the claim is TRUE" $
    withStubSolvers [("z3", Says "sat\n((l4_x 2.0) (l4.defined true) (l4.goal false))" 0)] \dir env -> do
      (code, report, _) <- jsonOf bin (Just env) ["prove", "--json", returned "wrong-sat"]
      doesFileExist (dir </> "z3.in") `shouldReturn` True
      code `shouldBe` ExitFailure 4
      verdicts report `shouldBe` [(Just 5, Just "defect"), (Just 6, Just "holds")]
      claim <- assertionAt 5 report
      stringAt "detail" claim `shouldSatisfy` maybe False ("at x = 2, but the evaluator says it holds there" `isInfixOf`)

----------------------------------------------------------------------------
-- l4 coverage
----------------------------------------------------------------------------

coverageSpec :: FilePath -> Spec
coverageSpec bin = describe "l4 coverage, checks made before main's tests took their place" $ do
  let json args = jsonOf bin Nothing (["coverage", "--json"] <> args)
      text args = runL4 bin ("coverage" : args)

  -- A combination that L4 reaches is witnessed, whether the answer there is a
  -- value or an error, and the run exits 0. The program these tests were first
  -- written for called the error's bucket undecided and exited 2.
  it "carries the error L4 raises at a witness in the JSON report" $ withZ3 $ do
    (code, report, _) <- json [coverageExample "divide"]
    code `shouldBe` ExitSuccess
    decision <- decisionNamed "hourly pay" report
    b <- bucketAt [f] decision
    stringAt "status" b `shouldBe` Just "witnessed"
    map (stringAt "error") (witnesses b) `shouldBe` [Just "Division by zero in the operation: DIVIDED BY"]

  it "names the error L4 raises at a witness, and the input, without mentioning Catala" $ withZ3 $ do
    let errorsAt decision values = do
          b <- bucketAt values decision
          pure [ (e, field "inputs" w) | w <- witnesses b, Just e <- [stringAt "error" w] ]
    (_, datesReport, _) <- json [coverageExample "dates"]
    dates <- decisionNamed "days since 1 March" datesReport
    atDates <- errorsAt dates [t]
    -- the bucket has more than one witness that raises; the first is read
    take 1 atDates `shouldBe`
      [ ( "DATE_FROM_DMY produced an invalid date from day=0, month=3, year=0"
        , Just (objectFrom [("d", "0"), ("m", "3"), ("y", "0")]) ) ]
    (_, divideReport, _) <- json [coverageExample "divide"]
    divide <- decisionNamed "hourly pay" divideReport
    atDivide <- errorsAt divide [f]
    atDivide `shouldBe`
      [ ( "Division by zero in the operation: DIVIDED BY"
        , Just (objectFrom [("casual", "FALSE"), ("flat", "0"), ("hours", "0"), ("salary", "0")]) ) ]
    forM_ ["dates", "divide"] \name -> do
      Output _ sout _ <- text [coverageExample name]
      sout `shouldNotSatisfy` ("Catala" `isInfixOf`)

  it "covers a CONSIDER with no OTHERWISE, and a CONSIDER over numbers, at leaf level" $ withZ3 $ do
    (code, report, _) <- json [coverageExample "consider-shapes"]
    code `shouldBe` ExitSuccess
    map (stringAt "level") (decisionsIn report) `shouldBe` replicate 4 (Just "leaf")
    map covered (decisionsIn report) `shouldBe` replicate 4 (Just (Bool True))
    nub (concatMap allStatuses (decisionsIn report)) `shouldMatchList` ["witnessed", "impossible"]
    arrayAt "withoutCondition" report `shouldBe` []
    seats <- decisionNamed "fee for seats" report
    answers <- mapM (fmap firstAnswer . (`bucketAt` seats)) [[t, f], [f, t], [f, f]]
    answers `shouldBe` map ((,) (Just "witnessed") . Just) ["5", "9", "20"]
    impossible <- bucketAt [t, t] seats
    stringAt "status" impossible `shouldBe` Just "impossible"

  it "names each WHEN of a CONSIDER over numbers apart" $ do
    let labelledApart file rule texts line = do
          (_, report, _) <- json [coverageExample file]
          points <- arrayAt "coverPoints" <$> decisionNamed rule report
          map (stringAt "text") points `shouldBe` map Just texts
          map (field "at") points `shouldBe` [ Just (object ["line" .= n, "column" .= (5 :: Int)]) | n <- [line, line + 1 :: Int] ]
    labelledApart "consider-shapes" "fee for seats" ["seats EQUALS 1", "seats EQUALS 2"] 20
    labelledApart "consider-text" "fee by colour" ["colour EQUALS \"red\"", "colour EQUALS \"blue\""] 8

  it "covers a rule whose later arm raises where another input reaches the earlier arm with every condition decided" $ withZ3 $ do
    (code, report, _) <- json [coverageExample "later-arm-covered"]
    code `shouldBe` ExitSuccess
    forM_
      [ ("guarded ratio", [t, f]), ("share band", [t, f])
      , ("share band by BRANCH", [t, f]), ("is eligible", [f, f])
      , ("always first", [t, f]), ("guarded via a call", [t, f])
      , ("per head band", [t, f]), ("dead third arm", [t, f, f])
      , ("true condition between", [t, f, f]), ("third arm is heavy", [t, f, f])
      , ("proviso not reached at zero", [f, f, f]) ] \(name, values) -> do
        decision <- decisionNamed name report
        (name, stringAt "level" decision) `shouldBe` (name, Just "leaf")
        b <- bucketAt values decision
        (name, stringAt "status" b, map (field "foundBySolver") (take 1 (witnesses b)))
          `shouldBe` (name, Just "witnessed", [Just (Bool False)])

  it "decides every combination of those controls with a solver, and exits 0" $ withZ3 $ do
    (code, report, _) <- json [coverageExample "later-arm-covered"]
    code `shouldBe` ExitSuccess
    length (decisionsIn report) `shouldBe` 12
    nub (concatMap allStatuses (decisionsIn report)) `shouldMatchList` ["witnessed", "impossible"]
    dead <- decisionNamed "dead third arm" report >>= bucketAt [t, t, t]
    stringAt "status" dead `shouldBe` Just "impossible"

  it "does not evaluate a condition L4 does not reach at the left-out input" $ do
    pendingWith "at --max-steps 300 a condition that L4 never reaches at an input is still evaluated there, goes over the bound, and leaves the whole decision not covered"
    (code, report, _) <- json ["--max-steps", "300", "--decision", "third arm is heavy", coverageExample "later-arm-covered"]
    code `shouldBe` ExitSuccess
    decision <- decisionNamed "third arm is heavy" report
    covered decision `shouldBe` Just (Bool True)
    stringAt "level" decision `shouldBe` Just "leaf"

  -- The combination is reached at n = 0, so it is witnessed, with no answer;
  -- the program these tests were first written for called it undecided.
  it "names the step bound where the answer at a witness takes more steps than it" $ withZ3 $ do
    (code, report, _) <- json ["--max-steps", "300", "--decision", "heavy at zero", coverageExample "later-arm-covered"]
    code `shouldBe` ExitSuccess
    b <- decisionNamed "heavy at zero" report >>= bucketAt [t]
    stringAt "status" b `shouldBe` Just "witnessed"
    map (stringAt "answer") (witnesses b) `shouldBe` [Nothing]
    map (stringAt "noAnswer") (witnesses b)
      `shouldSatisfy` all (maybe False ("it took more than 300 steps" `isInfixOf`))

  it "covers each WHEN of a CONSIDER over options, as it covers each IF of the BRANCH twin" $ withZ3 $ do
    (code, report, _) <- json [coverageExample "consider"]
    code `shouldBe` ExitSuccess
    consider <- decisionNamed "monthly fee" report
    twin <- decisionNamed "monthly fee by BRANCH" report
    map (stringAt "text") (arrayAt "coverPoints" consider) `shouldBe` [Just "p IS basic", Just "p IS pro"]
    map (stringAt "text") (arrayAt "coverPoints" twin) `shouldBe` [Just "p EQUALS basic", Just "p EQUALS pro"]
    let buckets d = [ (field "assignment" b, stringAt "status" b, map (stringAt "answer") (witnesses b)) | b <- arrayAt "buckets" d ]
    buckets consider `shouldSatisfy` (not . null)
    buckets consider `shouldBe` buckets twin
    stringAt "level" consider `shouldBe` Just "leaf"

  -- Where no WHEN matches, the decision raises: the combination is reached,
  -- the error is its answer, and the run exits 0. The program these tests were
  -- first written for left it undecided and exited 2.
  it "covers the bucket of a CONSIDER that no WHEN matches, with or without @nonexhaustive, with the error as its answer" $ withZ3 $ do
    (code, report, _) <- json [coverageExample "consider-partial"]
    code `shouldBe` ExitSuccess
    forM_ ["fee for some plans", "fee for some plans, on purpose"] \name -> do
      decision <- decisionNamed name report
      covered decision `shouldBe` Just (Bool True)
      b <- bucketAt [f, f] decision
      firstAnswer b `shouldBe` (Just "witnessed", Nothing)
      map (stringAt "error") (witnesses b) `shouldSatisfy` all (maybe False (const True))

  it "quotes the error a CONSIDER with no branch for an option raises at it" $ withZ3 $ do
    (_, report, _) <- json [coverageExample "consider-partial"]
    forM_ ["fee for some plans", "fee for some plans, on purpose"] \name -> do
      b <- decisionNamed name report >>= bucketAt [f, f]
      map (field "inputs") (witnesses b) `shouldBe` [Just (objectFrom [("p", "team")])]
      map (stringAt "error") (witnesses b)
        `shouldSatisfy` all (maybe False ("The value team reached a CONSIDER that has no branch for it." `isPrefixOf`))

  it "covers the CONSIDERs whose WHENs name fields, match anything, or come before another after an OTHERWISE" $ withZ3 $ do
    (code, report, _) <- json [coverageExample "consider-limits"]
    code `shouldBe` ExitSuccess
    map covered (decisionsIn report) `shouldBe` replicate 4 (Just (Bool True))
    let at name values = decisionNamed name report >>= bucketAt values
        answers name values = firstAnswer <$> at name values
        statusAt name values = stringAt "status" <$> at name values
    answers "fee by seats" [t, f] `shouldReturn` (Just "witnessed", Just "5")
    answers "fee by seats" [f, t] `shouldReturn` (Just "witnessed", Just "0")
    statusAt "fee by seats" [f, f] `shouldReturn` Just "impossible"
    answers "fee if any" [t] `shouldReturn` (Just "witnessed", Just "5")
    answers "fee if any" [f] `shouldReturn` (Just "witnessed", Just "0")
    answers "fee with a new name" [f] `shouldReturn` (Just "witnessed", Just "50")
    -- L4 takes the OTHERWISE before the WHEN that follows it
    answers "fee with an early OTHERWISE" [f] `shouldReturn` (Just "witnessed", Just "50")

  it "covers a CONSIDER over text, each WHEN a condition" $ withZ3 $ do
    (code, report, _) <- json [coverageExample "consider-text"]
    code `shouldBe` ExitSuccess
    decision <- decisionNamed "fee by colour" report
    covered decision `shouldBe` Just (Bool True)
    answers <- mapM (fmap firstAnswer . (`bucketAt` decision)) [[t, f], [f, t], [f, f]]
    answers `shouldBe` map ((,) (Just "witnessed") . Just) ["5", "9", "20"]
    both <- bucketAt [t, t] decision
    stringAt "status" both `shouldBe` Just "impossible"

----------------------------------------------------------------------------
-- l4 coverage, with a stand-in solver
----------------------------------------------------------------------------

coverageStubSpec :: FilePath -> Spec
coverageStubSpec bin = describe "l4 coverage, with a stand-in in the solver's place" $ do
  -- No value that is tried reaches the combination, so the stand-in is asked
  -- for one.
  let asked reply args body =
        withStubSolvers [("z3", reply)] \dir env -> do
          (code, report, _) <- jsonOf bin (Just env) (["coverage", "--json"] <> args)
          doesFileExist (dir </> "z3.in") `shouldReturn` True
          body code report
      sat model = Says ("sat\n" <> model <> "\n") 0
      -- the bucket where the condition holds, undecided, for this reason
      undecidedFor why code report = do
        code `shouldBe` ExitFailure 2
        b <- decisionNamed "half past" report >>= bucketAt [t]
        stringAt "status" b `shouldBe` Just "undecided"
        stringAt "why" b `shouldSatisfy` maybe False (why `isInfixOf`)

  it "leaves the combination undecided where the solver's witness does not realise it, and never calls it impossible" $
    asked (sat "((|l4_x| 7.0))") [returned "half-past"] (undecidedFor "the solver's witness does not realise this combination in L4")

  it "leaves the combination undecided where the solver gives no answer, and never calls it impossible" $
    asked (Says "unknown\n" 0) [returned "half-past"] (undecidedFor "the solver said unknown")

  -- The stand-in's witness takes about 18,000 steps to evaluate, so L4 cannot
  -- confirm it within 3,000: the decision is not covered, and nothing in it is
  -- said to be impossible.
  it "leaves a decision not covered, naming the step bound, where the solver's witness takes more steps than it, and calls nothing impossible" $
    asked (sat "((|l4_m| 6000.0))") ["--max-steps", "3000", returned "far-witness"] \code report -> do
      code `shouldBe` ExitFailure 2
      decision <- decisionNamed "far" report
      covered decision `shouldBe` Just (Bool False)
      allStatuses decision `shouldBe` []
      forM_ ["it took more than 3000 steps", "at m = 6000"] \said ->
        stringAt "why" decision `shouldSatisfy` maybe False (said `isInfixOf`)

----------------------------------------------------------------------------
-- l4 verify
----------------------------------------------------------------------------

verifySpec :: FilePath -> Spec
verifySpec bin = describe "l4 verify, checks made before main's tests took their place" $
  it "still finds a binder-level contradiction with --no-coalesce-atoms" $ do
    pendingWith "with --no-coalesce-atoms, l4 verify no longer finds x AND NOT x over one input: it reports no findings and exits 0"
    (code, report, _) <- jsonOf bin Nothing ["verify", "--json", plainFixture "verify-unsat", "--no-coalesce-atoms"]
    code `shouldBe` ExitFailure 2
    [ stringAt "kind" x | d <- decisionsIn report, x <- arrayAt "findings" d ] `shouldBe` [Just "unsat"]
