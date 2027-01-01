-- | The parameters of @l4/verify@, @l4/coverage@, @l4/prove@ and
-- @l4/obligations@: what each defaults to, and the values refused, with the
-- reasons the @l4@ command gives for its options. That the reports themselves
-- agree with the commands' is l4-agreement-test's.
module AnalysisProtocolSpec (spec) where

import Data.Aeson (Value, object, (.=))
import qualified Data.Aeson as Aeson
import Data.Text (Text)
import qualified Data.Text as Text

import LSP.L4.Analysis.Coverage (CoverageConfig (..))
import LSP.L4.Analysis.Obligations (Asked (..), ObligationsConfig (..), collectReports, defaultObligationsConfig, obligationsText)
import LSP.L4.Analysis.Protocol
import LSP.L4.Analysis.Prove (ProveConfig (..))
import LSP.L4.Analysis.Report (cliSurface)
import LSP.L4.Analysis.Solver (SolverKind (..), kindArgs)
import LSP.L4.Analysis.Verify (VerifyConfig (..))

import Test.Hspec

-- | A request's parameters: the document, then the given fields.
params :: [(Aeson.Key, Value)] -> Value
params fields = object (("textDocument" .= object ["uri" .= ("file:///rules.l4" :: Text)]) : fields)

parsed :: Aeson.FromJSON p => Value -> Either Text p
parsed v = case Aeson.fromJSON v of
  Aeson.Success p -> Right p
  Aeson.Error e -> Left (Text.pack e)

verifyWith :: [(Aeson.Key, Value)] -> Either Text VerifyConfig
verifyWith fields = parsed (params fields) >>= verifyConfigFrom

coverageWith :: [(Aeson.Key, Value)] -> Either Text CoverageConfig
coverageWith fields = parsed (params fields) >>= coverageConfigFrom

proveWith :: [(Aeson.Key, Value)] -> Either Text ProveConfig
proveWith fields = parsed (params fields) >>= proveConfigFrom

obligationsWith :: [(Aeson.Key, Value)] -> Either Text ObligationsConfig
obligationsWith fields = parsed (params fields) >>= obligationsConfigFrom

refusal :: Either Text a -> Maybe Text
refusal = either Just (const Nothing)

spec :: Spec
spec = describe "the analysis requests' parameters" do
  describe "l4/verify" do
    it "defaults to the command's bound and coalescing, and every decision" do
      fmap (\c -> (c.decisions, c.maxNodes, c.coalesceAtoms)) (verifyWith [])
        `shouldBe` Right ([], 4096, True)
    it "takes the decisions, maxNodes and coalesceAtoms it is given" do
      fmap (\c -> (c.decisions, c.maxNodes, c.coalesceAtoms))
        (verifyWith ["decisions" .= ["eligible" :: Text], "maxNodes" .= (10 :: Int), "coalesceAtoms" .= False])
        `shouldBe` Right (["eligible"], 10, False)
    it "takes failOnMayRefuse, which is off unless it is given" do
      fmap (.failOnMayRefuse) (verifyWith []) `shouldBe` Right False
      fmap (.failOnMayRefuse) (verifyWith ["failOnMayRefuse" .= True]) `shouldBe` Right True
    it "refuses a maxNodes below 1" do
      refusal (verifyWith ["maxNodes" .= (0 :: Int)])
        `shouldBe` Just "maxNodes must be a positive whole number, not 0"
    it "takes an effort of 1 or more" do
      fmap (.effort) (verifyWith []) `shouldBe` Right 1
      fmap (.effort) (verifyWith ["effort" .= (10 :: Int)]) `shouldBe` Right 10
      refusal (verifyWith ["effort" .= (0 :: Int)])
        `shouldBe` Just "effort must be a positive whole number, not 0"

  -- A solver whose caller is killed by a signal it cannot catch stops by itself.
  describe "what each solver is run with" do
    it "tells z3 and cvc5 to stop by themselves, some seconds after the limit kept here" do
      kindArgs Z3 Nothing 10 `shouldBe` ["-smt2", "-in", "-T:15"]
      kindArgs Z3 (Just 2048) 10 `shouldBe` ["-smt2", "-in", "-memory:2048", "-T:15"]
      kindArgs Cvc5 Nothing 10 `shouldBe` ["--lang=smt2", "--dag-thresh=0", "--tlimit=15000"]

  describe "l4/coverage" do
    it "reads --all as all" do
      fmap (.showAll) (coverageWith ["all" .= True]) `shouldBe` Right True
    it "takes a timeout from 1 to 86400 seconds" do
      fmap (.timeout) (coverageWith ["timeout" .= (1 :: Int)]) `shouldBe` Right 1
      fmap (.timeout) (coverageWith ["timeout" .= (86400 :: Int)]) `shouldBe` Right 86400
    it "refuses a timeout outside them" do
      refusal (coverageWith ["timeout" .= (0 :: Int)])
        `shouldBe` Just "timeout must be a whole number of seconds between 1 and 86400, not 0"
      refusal (coverageWith ["timeout" .= (86401 :: Int)])
        `shouldBe` Just "timeout must be a whole number of seconds between 1 and 86400, not 86401"
    it "refuses a timeout that is not whole" do
      refusal (coverageWith ["timeout" .= (1.5 :: Double)]) `shouldNotBe` Nothing

  describe "l4/obligations" do
    it "leaves the step log out unless it is asked for" do
      fmap (.showSteps) (obligationsWith []) `shouldBe` Right False
      fmap (.showSteps) (obligationsWith ["steps" .= True]) `shouldBe` Right True

  describe "l4/obligations' report" do
    it "names a #TRACE that produced no result, and does not say the file has none" do
      let report = collectReports (defaultObligationsConfig cliSurface) False [] [(FromTrace "`the sale`", Nothing)]
      obligationsText report `shouldBe` "A #TRACE produced no result and is not listed: `the sale`"

    it "names a contract at its outset that produced no result" do
      let report = collectReports (defaultObligationsConfig cliSurface) False [] [(AtOutset "`the sale`", Nothing)]
      obligationsText report `shouldBe` "A contract produced no result and is not listed: `the sale`"

  describe "l4/prove" do
    it "keeps the solvers in the order given" do
      fmap (.solvers) (proveWith ["solvers" .= ["cvc5", "z3" :: Text]]) `shouldBe` Right [Cvc5, Z3]
    it "refuses a solver named twice" do
      refusal (proveWith ["solvers" .= ["z3", "z3" :: Text]]) `shouldBe` Just "solvers names z3 twice"
    it "refuses a solver it does not know" do
      refusal (proveWith ["solvers" .= ["yices" :: Text]])
        `shouldBe` Just "unknown solver yices: the solvers are z3 and cvc5"
