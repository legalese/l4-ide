-- | What unstable's @l4 verify@, @prove@, @coverage@ and @lts@ did and main's
-- did not, put back onto main's commands (PR B, step B4-ports). Each example
-- also holds on unstable a3aa5e187f, which is where its expectations come from.
module CliTest.Ports (spec) where

import Control.Monad (forM_)
import Data.Aeson (Value)
import Data.List (isPrefixOf)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common
import CliTest.Report hiding (fixtures)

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
 where
  mayRefuseWithFindings = ["`redundant, may refuse`"]
