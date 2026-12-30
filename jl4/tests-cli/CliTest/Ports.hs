-- | What unstable's @l4 verify@, @prove@, @coverage@ and @lts@ did and main's
-- did not, put back onto main's commands (PR B, step B4-ports). Each example
-- also holds on unstable a3aa5e187f, which is where its expectations come from.
module CliTest.Ports (spec) where

import Control.Monad (forM_)
import Data.Aeson (Value)
import Data.List (isInfixOf, isPrefixOf)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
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

  -- N4: @x is recorded as 7@ is FALSE before the RECORD and TRUE after it, so
  -- the two reads are two atoms, and @NOT A AND ... AND A@ is no contradiction.
  it "verify: a ledger read is its own atom at each occurrence" $ do
    (code, report) <- verifyJson [fixtureDir </> "verify-ledger-reads.l4"]
    findingsIn report "top" `shouldBe` []
    findingsIn report "`x is recorded as`" `shouldBe` []
    code `shouldBe` ExitSuccess

  -- N2: the prelude's TBD is a rule not yet written and not a refusal
  -- (REFUSES D, condition 4, and ruling R7). The report sets it apart in its
  -- own field, and reads it as one more condition that can be TRUE or FALSE.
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

  -- N3: a finding that says a condition adds nothing, or what the rule comes
  -- to, holds only where the rule answers, if the rule may refuse, and says so
  -- (REFUSES D, condition 2).
  it "verify: a finding about a rule that may refuse says where the rule answers" $ do
    (_, report) <- verifyJson [fixtureDir </> "verify-refuse-answers.l4"]
    let said name = [ m | f <- findingsIn report name, stringAt "kind" f /= Just "unsat", Just m <- [stringAt "message" f] ]
    said "redundant" `shouldSatisfy` \ms -> not (null ms) && not (any ("where the rule answers" `isPrefixOf`) ms)
    forM_ mayRefuseWithFindings \name ->
      (name, said name) `shouldSatisfy` \(_, ms) -> not (null ms) && all ("where the rule answers, " `isPrefixOf`) ms

  -- A REFUSE is one more condition that can be TRUE or FALSE, so a rule that can
  -- only refuse or be FALSE has no finding, and is marked (REFUSES D).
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

  -- P22: a z3 older than the one l4 is tested with is not helped by more time,
  -- and the report says so, once, however many claims it ran out of time on.
  it "prove: says, once, that a z3 which ran out of time is old" $
    withStubSolvers [("z3", Hangs)] \dir env -> do
      writeFile (dir </> "z3.says-version") "Z3 version 4.8.12 - 64 bit\n"
      (_, out, _) <- run (Just env) ["prove", "--timeout", "1", fixtureDir </> "ports-old-z3.l4"]
      length [ () | l <- lines out, "is older than" `isInfixOf` l ] `shouldBe` 1
      out `shouldSatisfy` ("z3 4.8.12 is older than" `isInfixOf`)
      out `shouldNotSatisfy` ("raise --timeout" `isInfixOf`)
 where
  mayRefuseWithFindings = ["`redundant, may refuse`"]
