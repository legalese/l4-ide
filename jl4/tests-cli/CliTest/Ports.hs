-- | What unstable's @l4 verify@, @prove@, @coverage@ and @lts@ did and main's
-- did not, put back onto main's commands (PR B, step B4-ports). Each example
-- also holds on unstable a3aa5e187f, which is where its expectations come from.
module CliTest.Ports (spec) where

import Data.Aeson (Value)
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

spec :: FilePath -> Spec
spec bin = describe "ported from unstable's analysis commands" $ do
  let verifyJson args = jsonRun (runner bin) ("verify" : "--format" : "json" : args)

  -- N4: @x is recorded as 7@ is FALSE before the RECORD and TRUE after it, so
  -- the two reads are two atoms, and @NOT A AND ... AND A@ is no contradiction.
  it "verify: a ledger read is its own atom at each occurrence" $ do
    (code, report) <- verifyJson [fixtureDir </> "verify-ledger-reads.l4"]
    findingsIn report "top" `shouldBe` []
    findingsIn report "`x is recorded as`" `shouldBe` []
    code `shouldBe` ExitSuccess
