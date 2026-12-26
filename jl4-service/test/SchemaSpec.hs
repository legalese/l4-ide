{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wno-orphans #-}

module SchemaSpec (spec) where

import Test.Hspec
import Test.QuickCheck (Arbitrary (..))
import qualified Test.QuickCheck as Q
import Test.QuickCheck.Instances ()

import Backend.Api
import Backend.DecisionQueryPlan (QueryAtom (..), QueryOutcome (..), QueryImpact (..), QueryInput (..), QueryAsk (..), QueryRefusal (..), QueryPlanResponse (..))
import qualified L4.Decision.QueryPlan as QP
import L4.FunctionSchema (Parameters (..), Parameter (..))
import ControlPlane (DeploymentStatusResponse (..))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as Aeson.KeyMap
import qualified Data.Map as Map
import qualified Data.Text as Text
import Schema (serverOpenApi)
import Servant.API (FromHttpApiData (..))
import Types
import qualified Test.Hspec.QuickCheck as Hspec
import Test.QuickCheck.Property
import Data.Time (UTCTime (..))
import Data.Time.Calendar (fromGregorian)

spec :: Spec
spec = do
  describe "Schema" do
    describe "BatchResponse" do
      it "describes the report every batch response states (UNKNOWN-EVALUATION-SPEC U7b)" do
        let at k v = case v of
              Aeson.Object o -> Aeson.KeyMap.lookup k o
              _              -> Nothing
            report = at "components" (Aeson.toJSON (serverOpenApi Nothing))
              >>= at "schemas" >>= at "BatchResponse" >>= at "properties" >>= at "report"
        (report >>= at "enum") `shouldBe` Just (Aeson.toJSON ["default" :: Text.Text])

    -- legalese/l4-ide#1390: an answer says what it was given despite, and a
    -- response with nothing to say is the bytes it was before there was a field.
    describe "ResponseWithReason warnings" do
      let answer ws = ResponseWithReason
            { fnResult = Map.fromList [("value", FnLitInt 6)], reasoning = emptyTree
            , graphviz = Nothing, presumed = [], warnings = ws }
          said = "Unknown parameter 'factro' (did you mean 'factor'?). A name that matches no input is ignored, and the answer does not use it. Presumption hard refuses such a name" :: Text.Text
          bare = [ "result" Aeson..= Aeson.object ["value" Aeson..= (6 :: Int)], "presumed" Aeson..= ([] :: [Text.Text]) ]
      it "has no warnings key at all when there are none, as before" do
        Aeson.toJSON (answer []) `shouldBe` Aeson.object bare
        Aeson.toJSON (SimpleResponse (answer [])) `shouldBe` Aeson.object
          [ "tag" Aeson..= ("SimpleResponse" :: Text.Text), "contents" Aeson..= Aeson.object bare, "report" Aeson..= ("default" :: Text.Text) ]
        show (Aeson.encode (answer [])) `shouldNotContain` "warnings"
      it "writes the warnings when there are some, and reads them back" do
        Aeson.toJSON (answer [said]) `shouldBe` Aeson.object (bare <> ["warnings" Aeson..= [said]])
        Aeson.fromJSON (Aeson.toJSON (answer [said])) `shouldBe` Aeson.Success (answer [said])
      it "reads a response written before the field, as one with none" do
        Aeson.fromJSON (Aeson.object bare) `shouldBe` Aeson.Success (answer [])

    describe "Param Schema" do
      describe "FnLiteral" do
        Hspec.prop "Int" $ \(n :: Integer) ->
          parseQueryParam (Text.pack $ show n) === Right (FnLitInt n)
        Hspec.prop "Bool" $ \(n :: Bool) ->
          parseQueryParam (Text.pack $ show n) === Right (FnLitBool n)

    describe "Parameter x-l4-type" do
      it "serialises parameterL4Type as \"x-l4-type\" only when set" do
        let p = Parameter
              { parameterType = "object"
              , parameterAlias = Nothing
              , parameterFormat = Nothing
              , parameterEnum = []
              , parameterDescription = ""
              , parameterProperties = Nothing
              , parameterPropertyOrder = Nothing
              , parameterItems = Nothing
              , parameterRequired = Nothing
              , parameterL4Type = Just "Child Order"
              , parameterDefault = Nothing
              , parameterOneOf = Nothing
              }
        case Aeson.toJSON p of
          Aeson.Object o ->
            Aeson.KeyMap.lookup "x-l4-type" o `shouldBe` Just (Aeson.String "Child Order")
          v -> expectationFailure ("Expected JSON object, got: " <> show v)
      it "omits x-l4-type when parameterL4Type is Nothing" do
        let p = Parameter "string" Nothing Nothing [] "" Nothing Nothing Nothing Nothing Nothing Nothing Nothing
        case Aeson.toJSON p of
          Aeson.Object o ->
            Aeson.KeyMap.member "x-l4-type" o `shouldBe` False
          v -> expectationFailure ("Expected JSON object, got: " <> show v)
      it "serialises parameterDefault as \"default\" only when set" do
        let p = (Parameter "boolean" Nothing Nothing [] "" Nothing Nothing Nothing Nothing Nothing Nothing Nothing)
                  { parameterDefault = Just (Aeson.Bool True) }
        case Aeson.toJSON p of
          Aeson.Object o ->
            Aeson.KeyMap.lookup "default" o `shouldBe` Just (Aeson.Bool True)
          v -> expectationFailure ("Expected JSON object, got: " <> show v)
      it "omits default when parameterDefault is Nothing" do
        let p = Parameter "boolean" Nothing Nothing [] "" Nothing Nothing Nothing Nothing Nothing Nothing Nothing
        case Aeson.toJSON p of
          Aeson.Object o ->
            Aeson.KeyMap.member "default" o `shouldBe` False
          v -> expectationFailure ("Expected JSON object, got: " <> show v)
      Hspec.prop "round-trips through JSON" $ \p ->
        Aeson.fromJSON (Aeson.toJSON (p :: Parameter)) === Aeson.Success p
      -- NOTHING is a default: a MAYBE input with TYPICALLY NOTHING publishes
      -- "default": null. Read back from the metadata cache it must still be a
      -- default, or a redeploy that changes it is not reported.
      it "reads an explicit null default back as a default, not as none" do
        let p = (Parameter "number" Nothing Nothing [] "" Nothing Nothing Nothing Nothing Nothing Nothing Nothing)
                  { parameterDefault = Just Aeson.Null }
        Aeson.fromJSON (Aeson.toJSON p) `shouldBe` Aeson.Success p
        (.parameterDefault) <$> (Aeson.eitherDecode "{\"type\":\"number\",\"default\":null}" :: Either String Parameter)
          `shouldBe` Right (Just Aeson.Null)
        (.parameterDefault) <$> (Aeson.eitherDecode "{\"type\":\"number\"}" :: Either String Parameter)
          `shouldBe` Right Nothing

    -- A batch case that failed is written with @error and no value, and read
    -- back as failed rather than as an answer whose result is named "@error".
    describe "OutputCase" do
      let errored = OutputCase
            { id = 1, attributes = Map.empty, graphviz = Nothing, presumed = [], warnings = []
            , outcome = CaseErrored "Parameter 'n': missing required parameter" }
          answered = OutputCase
            { id = 2, attributes = Map.singleton "value" (FnLitInt 8), graphviz = Nothing, presumed = [], warnings = []
            , outcome = CaseAnswered }
      it "writes an errored case as @id and @error" do
        Aeson.toJSON errored `shouldBe` Aeson.object
          [ "@id" Aeson..= (1 :: Int)
          , "@presumed" Aeson..= ([] :: [Text.Text])
          , "@error" Aeson..= ("Parameter 'n': missing required parameter" :: Text.Text) ]
      it "writes an answered case as @id and its result" do
        Aeson.toJSON answered `shouldBe` Aeson.object
          [ "@id" Aeson..= (2 :: Int), "@presumed" Aeson..= ([] :: [Text.Text]), "value" Aeson..= (8 :: Int) ]
      it "reads both back as they were written" do
        Aeson.fromJSON (Aeson.toJSON [errored, answered]) `shouldBe` Aeson.Success [errored, answered]
      -- A refusal is an answer: a batch case that refused carries the reason as
      -- @refused, beside the defaults it rests on, and is neither an answer nor an
      -- error.
      it "writes a refused case as @id and @refused, and reads it back as a refusal" do
        let refused = OutputCase
              { id = 3, attributes = Map.empty, graphviz = Nothing, presumed = ["is resident"], warnings = []
              , outcome = CaseRefused "cannot decide for a non-resident" }
        Aeson.toJSON refused `shouldBe` Aeson.object
          [ "@id" Aeson..= (3 :: Int)
          , "@presumed" Aeson..= (["is resident"] :: [Text.Text])
          , "@refused" Aeson..= ("cannot decide for a non-resident" :: Text.Text) ]
        Aeson.fromJSON (Aeson.toJSON [refused, errored, answered]) `shouldBe` Aeson.Success [refused, errored, answered]
      -- legalese/l4-ide#1390: a case that was answered despite a name that matches
      -- no input says so beside @presumed; one with nothing to say is as it was
      it "writes @warnings only when the case has some, and reads them back" do
        let said = "Unknown parameter 'factro' (did you mean 'factor'?). A name that matches no input is ignored, and the answer does not use it. Presumption hard refuses such a name" :: Text.Text
            warned = OutputCase
              { id = 4, attributes = Map.singleton "value" (FnLitInt 30), graphviz = Nothing, presumed = []
              , warnings = [said], outcome = CaseAnswered }
        Aeson.toJSON warned `shouldBe` Aeson.object
          [ "@id" Aeson..= (4 :: Int), "@presumed" Aeson..= ([] :: [Text.Text]), "@warnings" Aeson..= [said], "value" Aeson..= (30 :: Int) ]
        Aeson.fromJSON (Aeson.toJSON [warned, answered]) `shouldBe` Aeson.Success [warned, answered]
        show (Aeson.encode answered) `shouldNotContain` "warnings"

    -- A refusal is held in the slot of an error, and written as the refusal and
    -- its reason: in the contents of a response tagged Refused, as here, in a
    -- batch case's @refused, and in an MCP tool result. Only an error that is
    -- not a refusal is tagged Error (ruled 2026-11-02, on #762).
    describe "a refusal in the place of an error" do
      it "reads a refusal as an EvaluatorError and writes it back as it was" do
        fmap Aeson.toJSON (Aeson.fromJSON refusal :: Aeson.Result EvaluatorError)
          `shouldBe` Aeson.Success refusal
      it "reads a response that refused and writes it back as it was" do
        let body = Aeson.object
              [ "tag" Aeson..= ("Refused" :: Text.Text), "contents" Aeson..= refusal, "report" Aeson..= ("default" :: Text.Text) ]
        fmap Aeson.toJSON (Aeson.fromJSON body :: Aeson.Result SimpleResponse)
          `shouldBe` Aeson.Success body
      it "writes a response that refused tagged Refused, and one that stopped with an error tagged Error" do
        tagOf (SimpleError (EvaluatorRefused "not modelled" ["is resident"])) `shouldBe` Just (Aeson.String "Refused")
        tagOf (SimpleError (InterpreterError "division by zero")) `shouldBe` Just (Aeson.String "Error")
        tagOf (SimpleError (EvaluatorLimited TimeLimitHit "stopped")) `shouldBe` Just (Aeson.String "Error")
      it "reads a refusal tagged Error, as one was written before, and writes it tagged Refused" do
        let old = Aeson.object [ "tag" Aeson..= ("Error" :: Text.Text), "contents" Aeson..= refusal ]
            new = Aeson.object
              [ "tag" Aeson..= ("Refused" :: Text.Text), "contents" Aeson..= refusal, "report" Aeson..= ("default" :: Text.Text) ]
        fmap Aeson.toJSON (Aeson.fromJSON old :: Aeson.Result SimpleResponse)
          `shouldBe` Aeson.Success new
 where
  -- a refusal as the service writes it: the reason a string under contents,
  -- and the defaults it rests on beside it
  refusal = Aeson.object
    [ "tag" Aeson..= ("EvaluatorRefused" :: Text.Text)
    , "contents" Aeson..= ("not modelled" :: Text.Text)
    , "presumed" Aeson..= (["is resident"] :: [Text.Text])
    ]
  tagOf resp = case Aeson.toJSON resp of
    Aeson.Object o -> Aeson.KeyMap.lookup "tag" o
    _ -> Nothing

-- ----------------------------------------------------------------------------
-- Arbitrary instances
-- ----------------------------------------------------------------------------

instance Arbitrary FnLiteral where
  arbitrary =
    Q.frequency
      [ (1, FnLitBool <$> arbitrary)
      , (4, FnLitDouble <$> arbitrary)
      , (4, FnLitString <$> arbitrary)
      , (4, FnLitInt <$> arbitrary)
      , (1, pure FnUnknown)
      , (1, pure FnUncertain)
      ]

instance Arbitrary Reasoning where
  arbitrary = Q.sized $ \n -> do
    k <- Q.chooseInt (0, n)
    go k
   where
    go n = do
      code <- arbitrary
      expl <- arbitrary
      pars <- arbPartition (n - 1)
      forest <- mapM go pars
      return Reasoning
        { exampleCode = code
        , explanation = expl
        , children = forest
        }

    arbPartition :: Int -> Q.Gen [Int]
    arbPartition k = case compare k 1 of
      LT -> pure []
      EQ -> pure [1]
      GT -> do
        first <- Q.chooseInt (1, k)
        rest <- arbPartition $ k - first
        Q.shuffle (first : rest)

instance Arbitrary ResponseWithReason where
  arbitrary = ResponseWithReason <$> arbitrary <*> pure emptyTree <*> pure Nothing <*> arbitrary <*> arbitrary

instance Arbitrary EvaluatorError where
  arbitrary = Q.oneof
    [ InterpreterError <$> arbitrary
    , EvaluatorLimited <$> Q.arbitraryBoundedEnum <*> arbitrary ]

instance Arbitrary SimpleResponse where
  arbitrary =
    Q.oneof
      [ SimpleResponse <$> arbitrary
      , SimpleError <$> arbitrary
      ]

instance Arbitrary Parameters where
  arbitrary = do
    params <- arbitrary
    pure $ MkParameters params (Map.keys params)

instance Arbitrary Parameter where
  arbitrary = Q.sized $ \n ->
    if n <= 0
      then Parameter <$> arbitrary <*> arbitrary <*> arbitrary <*> arbitrary <*> arbitrary <*> pure Nothing <*> pure Nothing <*> pure Nothing <*> pure Nothing <*> pure Nothing <*> pure Nothing <*> pure Nothing
      else
        Parameter
          <$> arbitrary
          <*> arbitrary
          <*> arbitrary
          <*> arbitrary
          <*> arbitrary
          <*> Q.resize (n `div` 4) arbitrary
          <*> Q.resize (n `div` 4) arbitrary
          <*> Q.resize (n `div` 4) arbitrary
          <*> Q.resize (n `div` 4) arbitrary
          <*> arbitrary
          <*> pure Nothing
          <*> Q.resize (n `div` 4) arbitrary

instance Arbitrary Function where
  arbitrary = Types.Function <$> arbitrary <*> arbitrary <*> arbitrary <*> arbitrary <*> arbitrary <*> arbitrary

instance Arbitrary EvalBackend where
  arbitrary = Q.chooseEnum (minBound, maxBound)

instance Arbitrary FnArguments where
  arbitrary = FnArguments <$> arbitrary <*> arbitrary <*> arbitrary

instance Arbitrary Presumption where
  arbitrary = Q.chooseEnum (minBound, maxBound)

instance Arbitrary SimpleFunction where
  arbitrary = SimpleFunction <$> arbitrary <*> arbitrary

instance Arbitrary OutcomeStyle where
  arbitrary = Q.chooseEnum (ValueOnly, BaseAttributes)

instance Arbitrary OutcomeObject where
  arbitrary =
    OutcomeObject
      <$> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary

instance Arbitrary BatchRequest where
  arbitrary =
    BatchRequest
      <$> arbitrary
      <*> arbitrary
      <*> arbitrary

instance Arbitrary BatchResponse where
  arbitrary =
    BatchResponse
      <$> arbitrary
      <*> arbitrary

instance Arbitrary Outcomes where
  arbitrary = Q.oneof [OutcomeAttribute <$> arbitrary, OutcomePropertyObject <$> arbitrary]

instance Arbitrary InputCase where
  arbitrary = InputCase <$> arbitrary <*> arbitrary

instance Arbitrary OutputCase where
  arbitrary =
    OutputCase
      <$> arbitrary
      <*> arbitrary
      <*> pure Nothing  -- Exclude GraphViz from QuickCheck
      <*> arbitrary
      <*> arbitrary
      <*> Q.oneof
            [ pure CaseAnswered, CaseRefused <$> arbitrary, CaseErrored <$> arbitrary
            , CaseLimited <$> Q.arbitraryBoundedEnum <*> arbitrary ]

instance Arbitrary OutputSummary where
  arbitrary =
    OutputSummary
      <$> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary

instance Arbitrary QueryAtom where
  arbitrary = QueryAtom <$> arbitrary <*> arbitrary <*> arbitrary <*> pure []

instance Arbitrary QP.Verdict where
  arbitrary = Q.elements [minBound .. maxBound]

instance Arbitrary QueryOutcome where
  arbitrary = QueryOutcome <$> arbitrary <*> arbitrary <*> arbitrary

instance Arbitrary QueryImpact where
  arbitrary = QueryImpact <$> arbitrary <*> arbitrary

instance Arbitrary QueryInput where
  arbitrary =
    QueryInput
      <$> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary

instance Arbitrary QueryAsk where
  arbitrary =
    QueryAsk
      <$> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary

instance Arbitrary QueryPlanResponse where
  arbitrary =
    QueryPlanResponse
      <$> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> arbitrary
      <*> pure Nothing

instance Arbitrary QueryRefusal where
  arbitrary = QueryRefusal <$> arbitrary <*> arbitrary

instance Arbitrary StateGraphInfo where
  arbitrary = StateGraphInfo <$> arbitrary <*> arbitrary

instance Arbitrary StateGraphListResponse where
  arbitrary = StateGraphListResponse <$> arbitrary

instance Arbitrary DeploymentMetadata where
  arbitrary = DeploymentMetadata
    <$> arbitrary
    <*> arbitrary
    <*> arbitrary
    <*> pure (UTCTime (fromGregorian 2025 1 1) 0)
    <*> arbitrary
    <*> arbitrary
    <*> arbitrary
    <*> arbitrary

instance Arbitrary RefusedExport where
  arbitrary = RefusedExport <$> arbitrary <*> arbitrary <*> arbitrary <*> arbitrary

instance Arbitrary FunctionSummary where
  arbitrary = FunctionSummary <$> arbitrary <*> arbitrary <*> arbitrary <*> arbitrary <*> arbitrary <*> arbitrary <*> arbitrary

instance Arbitrary FileEntry where
  arbitrary = FileEntry <$> arbitrary <*> arbitrary

instance Arbitrary DeploymentStatusResponse where
  arbitrary = DeploymentStatusResponse
    <$> arbitrary
    <*> Q.elements ["compiling", "ready", "failed"]
    <*> arbitrary
    <*> arbitrary
    <*> arbitrary
