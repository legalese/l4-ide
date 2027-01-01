{-# LANGUAGE OverloadedStrings #-}

-- | The keys of a breach that jl4-service writes: @obligatedParty@, the party
-- whose deadline was missed, and @effective@ and @observed@, when the breach
-- took effect and when it came to light ('serializeBreachReason').
--
-- Contract rules cannot be deployed, so no request reaches that function. The
-- test evaluates a module whose @#TRACE@ ends in a breach and hands the breach
-- to it. The CLI writes the same breach with 'evalDirectiveResultToJsonWithFields',
-- which @l4 batch@ calls (@jl4/app/L4/Cli/Batch.hs@), so the test compares the
-- two writers through that function. No helper of this suite runs the binary.
module BreachReasonSpec (spec) where

import Control.Monad.Trans.Except (runExceptT)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (for_)
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import Backend.Api (FnLiteral (..))
import Backend.Jl4 (serializeBreachReason)
import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Evaluate.ValueLazy
import L4.EvaluateLazy
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Print (extractConstructorFieldNames)
import L4.TracePolicy (apiDefaultPolicy)

-- | The buyer's deadline is 5, and the one event, at 10, shows that it passed.
-- So the breach took effect at 5 and came to light at 10.
source :: Text
source = Text.unlines
  [ "DECLARE Party IS ONE OF Buyer"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "GIVETH A DEONTIC Party Action"
  , "`late payment` MEANS PARTY Buyer MUST pay WITHIN 5"
  , ""
  , "#TRACE `late payment` AT 0 WITH"
  , "  WAITUNTIL 10"
  ]

-- | The module's one result, with what it was evaluated against.
evaluated :: IO (EntityInfo, EvalDirectiveResult)
evaluated = do
  cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
  case checkWithImports (vfsFromList []) source of
    Left errs -> fail ("the module did not check: " <> show errs)
    Right r -> do
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      case results of
        [res] -> pure (r.tcdEntityInfo, res)
        _ -> fail ("expected one result, got " <> show (length results))

-- | The breach of a result.
breachOf :: EvalDirectiveResult -> IO (ReasonForBreach NF)
breachOf res = case res.result of
  Reduction (Reduced (MkNF (ValBreached reason))) -> pure reason
  _ -> fail "expected a breach"

-- | The keys of a JSON object.
field :: Text -> Aeson.Value -> Maybe Aeson.Value
field k = \ case
  Aeson.Object o -> KeyMap.lookup (Key.fromText k) o
  _ -> Nothing

spec :: Spec
spec = describe "a breach as jl4-service writes it" do
  it "writes obligatedParty, effective and observed" do
    (ei, res) <- evaluated
    reason <- breachOf res
    written <- runExceptT (serializeBreachReason ei reason)
    case written of
      Right (FnObject keys) -> do
        lookup "obligatedParty" keys `shouldBe` Just (FnLitString "Buyer")
        lookup "effective" keys `shouldBe` Just (FnLitDouble 5)
        lookup "observed" keys `shouldBe` Just (FnLitDouble 10)
      Right other -> expectationFailure ("expected an object, got " <> show other)
      Left _ -> expectationFailure "the breach was not written"

  it "agrees with the JSON of the CLI for the same breach" do
    (ei, res) <- evaluated
    reason <- breachOf res
    written <- runExceptT (serializeBreachReason ei reason)
    service <- case written of
      Right lit -> pure (Aeson.toJSON lit)
      Left _ -> fail "the breach was not written"
    let cli = field "breached" =<< field "result" (evalDirectiveResultToJsonWithFields (extractConstructorFieldNames ei) res)
    for_ ["obligatedParty", "effective", "observed"] \ k -> do
      -- all three are there, so that two absent keys are not "the same"
      (k, field k service) `shouldSatisfy` (\ (_, v) -> v /= Nothing)
      (k, field k service) `shouldBe` (k, cli >>= field k)
