{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | Time Units U4: what a dated trace's result says about itself when its
-- directive is traced. A @#TRACE@ is traced under a policy that traces
-- every directive, which is what the REPL's @:trace@ and @:traceascii@ use
-- on a loaded file ('L4.TracePolicy.fullTracePolicy').
module DatedTraceSpec (spec) where

import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.EvaluateLazy
import L4.EvaluateLazy.Exceptions (EvalException)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.EvaluateLazy.Trace (EvalTrace (..))
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.TracePolicy (fullTracePolicy)

spec :: Spec
spec = describe "a dated trace, traced (Time Units U4)" do
  it "says a date-order refusal at its trace's root, in place of the refusal its run met" do
    -- The run refuses at the first event, which the obligation reads; the
    -- event written after it is dated earlier, so the trace is refused for
    -- its date order after the run, and that refusal replaces the result.
    -- Before 2026-12-03 the root kept saying the run's refusal.
    results <- runTraced refusedOutOfOrder
    case results of
      [res] -> case (res.result, res.trace) of
        (Reduction (ReducedErrored e), Just (Trace _ _ (Left e'))) -> do
          said e `shouldSatisfy` Text.isInfixOf "must be written in date order"
          said e' `shouldBe` said e
        (other, t) ->
          expectationFailure
            ("expected the order refusal as the result and at the root, got "
              <> show other <> ", with the root " <> show (fmap rootOf t))
      _ -> expectationFailure ("expected one directive, got " <> show (length results))
  where
    said :: EvalException -> Text.Text
    said = Text.unwords . Text.words . Text.unlines . prettyEvalException
    rootOf :: EvalTrace -> Text.Text
    rootOf = \ case
      Trace _ _ (Left e) -> said e
      Trace _ _ (Right _) -> "a value"
      TraceDefault {} -> "a default"

refusedOutOfOrder :: Text.Text
refusedOutOfOrder = Text.unlines
  [ "DECLARE Party IS ONE OF Buyer, Seller"
  , "DECLARE Act IS ONE OF pay HAS amount IS A NUMBER"
  , "GIVETH A DEONTIC Party Act"
  , "`pay an amount not known` MEANS"
  , "  PARTY Buyer MUST pay (REFUSE \"the amount is not known\") WITHIN 14"
  , "#TRACE `pay an amount not known` AT (DATE_FROM_DMY 1 6 2026) WITH"
  , "    PARTY Buyer DOES pay 100 AT (DATE_FROM_DMY 10 6 2026)"
  , "    PARTY Buyer DOES pay 100 AT (DATE_FROM_DMY 5 6 2026)"
  ]

runTraced :: Text.Text -> IO [EvalDirectiveResult]
runTraced src = do
  cfg <- resolveEvalConfig (Just fixedNow) (fullTracePolicy defaultGraphVizOptions)
  case checkWithImports (vfsFromList []) src of
    Left errs -> [] <$ expectationFailure ("typecheck failed: " <> show errs)
    Right r -> snd <$> execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)
