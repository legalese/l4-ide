{-# LANGUAGE OverloadedRecordDot, OverloadedStrings #-}
-- | What @l4 prove@ and the editor say of an answer about a file that uses
-- @ENV@. No file here is evaluated: the files are only checked and the verdicts
-- are written by hand, so nothing reads this machine's environment.
module ProveEnvironmentSpec (spec) where

import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Map.Strict as Map
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Test.Hspec

import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.TracePolicy (lspDefaultPolicy)
import LSP.L4.Analysis.Load (Loaded (..))
import LSP.L4.Analysis.Prove
import LSP.L4.Analysis.Report (plainStyle)

import CheckSource (checkSource)

-- | The report on a file whose @#ASSERT@s came to these verdicts, in order.
reportOn :: String -> [T.Text] -> [Verdict] -> IO ProveReport
reportOn stem source verdicts = do
  (_, tc) <- checkSource stem (T.unlines source)
  evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
  let inp = ProveInputs evalConfig (Loaded tc Map.empty [] tc) Nothing
  pure (reportOf hoverProveConfig inp (lowerQuestions hoverProveConfig inp) [ (v, Nothing) | v <- verdicts ])

-- | As text, as JSON, and as the editor shows each row.
shown :: ProveReport -> [T.Text]
shown report =
  [ proveText plainStyle "f.l4" report
  , TE.decodeUtf8 (LBS.toStrict (Aeson.encode (proveJson "f.l4" report)))
  , T.concat [ hoverText hoverProveConfig row.rowResult Nothing | row <- report.rows ] ]

refuted, held, proved :: Verdict
refuted = Refuted [("x", "0")] "the evaluator found this one: the assertion is FALSE there"
held = Evaluated OHolds "the evaluator found it TRUE"
proved = Proved (ProofCheck 3 Nothing Nothing Nothing Nothing Nothing Nothing [] Nothing)

-- | A rule that reads a variable, through another rule.
reader :: [T.Text]
reader =
  [ "GIVEN n IS A NUMBER"
  , "GIVETH A STRING"
  , "`look` MEANS"
  , "  CONSIDER ENV \"L4_TEST_NEVER_READ\""
  , "  WHEN JUST value THEN value"
  , "  WHEN NOTHING THEN \"unset\""
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "`is unset` MEANS `look` n EQUALS \"unset\""
  ]

spec :: Spec
spec = describe "an answer about something that uses ENV" do
  let said = "This answer may come from this machine's environment: the assertion uses ENV, which reads the variable "
      name = "L4_TEST_NEVER_READ"
      source = reader <> ["", "ASSUME x IS A NUMBER", "", "#ASSERT `is unset` x"]

  it "is said of a refutation, naming the variable" do
    report <- reportOn "prove-env-refuted" source [refuted]
    flip mapM_ (shown report) \out -> do
      T.unpack out `shouldContain` T.unpack said
      T.unpack out `shouldContain` name

  it "is said of an #ASSERT that holds" do
    report <- reportOn "prove-env-held" source [held]
    flip mapM_ (shown report) \out -> T.unpack out `shouldContain` T.unpack said

  it "is said where ENV is in an imported file, or its name is worked out" do
    _ <- checkSource "prove-env-lib" (T.unlines reader)
    imported <- reportOn "prove-env-importer"
      ["IMPORT `prove-env-lib`", "", "ASSUME x IS A NUMBER", "", "#ASSERT `is unset` x"] [refuted]
    flip mapM_ (shown imported) \out -> T.unpack out `shouldContain` name
    computed <- reportOn "prove-env-computed"
      ["ASSUME x IS A STRING", "", "#ASSERT ENV x EQUALS NOTHING"] [refuted]
    flip mapM_ (shown computed) \out ->
      T.unpack out `shouldContain` "which reads a variable whose name the file works out there"

  it "is not said of a proof, which holds whatever the environment" do
    report <- reportOn "prove-env-proof" source [proved]
    flip mapM_ (shown report) \out -> T.unpack out `shouldNotContain` "environment"

  it "is not said of one that uses none" do
    report <- reportOn "prove-env-none" (reader <> ["", "#ASSERT 1 EQUALS 1", "#ASSERT 2 EQUALS 2"]) [held, proved]
    flip mapM_ (shown report) \out -> T.unpack out `shouldNotContain` "ENV, which"
