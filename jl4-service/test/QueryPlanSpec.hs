{-# LANGUAGE QuasiQuotes #-}

-- | Unit tests for the query plan computation.
-- Tests both the jl4-service path (buildDecisionQueryCacheFromCompiled + queryPlan)
-- and the LSP path (buildQueryPlanCache / queryPlanFromLadder).
module QueryPlanSpec (spec) where

import Test.Hspec

import qualified Data.Aeson as Aeson
import qualified Data.Map.Strict as Map
import qualified Data.ByteString.Lazy as LBS
import Data.Maybe (isNothing, maybeToList)
import L4Source (l4)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text
import Control.Monad.Trans.Except (runExceptT)
import Servant.Server (ServerError (..))

import Backend.Jl4 (CompiledModule (..), precompileModule)
import qualified Backend.DecisionQueryPlan as Service
import Backend.Api (FnArguments (..), FnLiteral (..))

import qualified LSP.L4.Viz.Ladder as LadderViz
import qualified LSP.L4.Viz.QueryPlan as LspQP
import qualified LSP.L4.Viz.VizExpr as VizExpr
import qualified L4.Decision.QueryPlan as QP
import qualified Language.LSP.Protocol.Types as LSP

import L4.Syntax (RawName (..))


-- ----------------------------------------------------------------------------
-- Test L4 sources
-- ----------------------------------------------------------------------------

simpleAndL4 :: Text
simpleAndL4 = [l4|
GIVEN a IS A BOOLEAN
      b IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE `simple and` IF a AND b
|]

-- | A rule that looks a name up in a list another rule writes out.
watchedNamesL4 :: Text
watchedNamesL4 = [l4|
IMPORT prelude

GIVETH A LIST OF STRING
DECIDE `watched names` IS LIST "Ada Example", "Bo Example"

GIVEN name IS A STRING
      `is new` IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE `needs a second look` IF `is new` AND elem name `watched names`
|]

-- | A CONSIDER that leaves out a case, after an operand of an AND and
-- before one: evaluation reaches the first only when the form is signed, and
-- the second always.
considerOrderL4 :: Text
considerOrderL4 = [l4|
DECLARE `Employment type` IS ONE OF
  `full-time employee`
  `part-time employee`
  contractor
  intern

GIVEN `employment type` IS AN `Employment type`
      `has signed` IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE `signed employee` IF
      `has signed`
  AND (CONSIDER `employment type`
         WHEN `full-time employee` THEN TRUE
         WHEN `part-time employee` THEN TRUE
         WHEN contractor THEN FALSE)

GIVEN `employment type` IS AN `Employment type`
      `has signed` IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE `employee who signed` IF
      (CONSIDER `employment type`
         WHEN `full-time employee` THEN TRUE
         WHEN `part-time employee` THEN TRUE
         WHEN contractor THEN FALSE)
  AND `has signed`
|]

-- | A CONSIDER that leaves out a case.
partialConsiderL4 :: Text
partialConsiderL4 = [l4|
DECLARE `Employment type` IS ONE OF
  `full-time employee`
  `part-time employee`
  contractor
  intern

GIVEN `employment type` IS AN `Employment type`
      `is on the payroll` IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE `is an employee` IF
  CONSIDER `employment type`
    WHEN `full-time employee` THEN TRUE
    WHEN `part-time employee` THEN `is on the payroll`
    WHEN contractor THEN FALSE
|]

simpleOrL4 :: Text
simpleOrL4 = [l4|
GIVEN a IS A BOOLEAN
      b IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE `simple or` IF a OR b
|]

nestedL4 :: Text
nestedL4 = [l4|
GIVEN a IS A BOOLEAN
      b IS A BOOLEAN
      c IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE `nested` IF (a AND b) OR c
|]

notL4 :: Text
notL4 = [l4|
GIVEN a IS A BOOLEAN
      b IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE `with not` IF (NOT a) AND b
|]

threeWayAndL4 :: Text
threeWayAndL4 = [l4|
GIVEN walks IS A BOOLEAN
      eats  IS A BOOLEAN
      drinks IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE compute_qualifies IF walks AND eats AND drinks
|]


-- | A helper that refuses for a person who is not insured.
insuredHelperL4 :: Text
insuredHelperL4 = [l4|
GIVEN person IS A BOOLEAN
GIVETH A BOOLEAN
`the person is insured` person MEANS
    IF person THEN TRUE
    ELSE REFUSE "insurance is not modelled"
|]

-- | The same helper, with an answer for every person.
insuredHelperAnswersL4 :: Text
insuredHelperAnswersL4 = [l4|
GIVEN person IS A BOOLEAN
GIVETH A BOOLEAN
`the person is insured` person MEANS person
|]

-- | A rule that reads the helper in a file it imports.
coveredL4 :: Text
coveredL4 = [l4|
IMPORT helper

GIVEN adult IS A BOOLEAN
      applicant IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE covered IF adult AND `the person is insured` applicant
|]

-- | The helper and a rule that reads it, in one file.
coveredHereL4 :: Text
coveredHereL4 = [l4|
GIVEN person IS A BOOLEAN
GIVETH A BOOLEAN
`the person is insured` person MEANS
    IF person THEN TRUE
    ELSE REFUSE "insurance is not modelled"

GIVEN adult IS A BOOLEAN
      applicant IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE covered IF adult AND `the person is insured` applicant
|]

-- | A rule over a number that refuses below zero.
feeL4 :: Text
feeL4 = [l4|
GIVEN n IS A NUMBER
GIVETH A NUMBER
fee n MEANS IF n < 0 THEN REFUSE "a negative fee is not modelled" ELSE n
|]


-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------

-- | What the service's plan builder answers for the rule of that name, in
-- @main.l4@ checked beside the given files.
serviceAnswer :: [(FilePath, Text)] -> Text -> Text -> IO (Either ServerError Service.CachedDecisionQuery)
serviceAnswer neighbours fnName source = do
  result <- precompileModule "main.l4" source (Map.fromList neighbours) (NormalName fnName)
  cm <- either (fail . ("Compilation failed: " <>) . show) pure result
  runExceptT $ Service.buildDecisionQueryCacheFromCompiled fnName cm source

-- | The answer is the 400 that declines a rule, with this body.
declinedWith :: Either ServerError a -> Aeson.Value -> Expectation
declinedWith answer body = case answer of
  Left err -> do
    errHTTPCode err `shouldBe` 400
    Aeson.decode (errBody err) `shouldBe` Just body
  Right _ -> expectationFailure "a plan was built for a rule that may refuse"

-- | Compile L4 source and return the CompiledModule.
compile :: Text -> Text -> IO CompiledModule
compile fnName source = do
  result <- precompileModule (show fnName <> ".l4") source Map.empty (NormalName fnName)
  case result of
    Left err -> fail ("Compilation failed: " <> show err)
    Right cm -> pure cm

-- | Build a jl4-service CachedDecisionQuery from source.
serviceCache :: Text -> Text -> IO Service.CachedDecisionQuery
serviceCache fnName source = do
  cm <- compile fnName source
  result <- runExceptT $ Service.buildDecisionQueryCacheFromCompiled fnName cm source
  case result of
    Left err -> fail ("buildDecisionQueryCacheFromCompiled failed: " <> show err)
    Right c -> pure c

-- | Build an LSP CachedDecisionQuery + helpers from source.
lspCache :: Text -> Text -> IO (VizExpr.RenderAsLadderInfo, LadderViz.VizState, Map.Map Int Text)
lspCache fnName source = do
  cm <- compile fnName source
  let verDocId = LSP.VersionedTextDocumentIdentifier
        { _uri = LSP.filePathToUri (show fnName <> ".l4")
        , _version = 1
        }
      vizCfg = LadderViz.mkVizConfig verDocId cm.compiledModule Map.empty True
  case LadderViz.doVisualize cm.compiledDecide vizCfg of
    Left err -> fail ("doVisualize failed: " <> show (LadderViz.prettyPrintVizError err))
    Right (info, state) -> do
      let params = LspQP.buildParamsByUnique info
      pure (info, state, params)

-- | Run a jl4-service query plan.
svcQP :: Service.CachedDecisionQuery -> [(Text, Bool)] -> Service.QueryPlanResponse
svcQP cache bindings =
  Service.queryPlan "test" cache FnArguments
    { fnEvalBackend = Nothing
    , fnArguments = Map.fromList [(k, Just (FnLitBool v)) | (k, v) <- bindings]
    }

-- | Run an LSP query plan.
lspQP :: Text -> Map.Map Int Text -> VizExpr.RenderAsLadderInfo -> LadderViz.VizState -> [(Text, Bool)] -> QP.QueryPlanResponse
lspQP = LspQP.queryPlanFromLadder


-- ----------------------------------------------------------------------------
-- Tests
-- ----------------------------------------------------------------------------

spec :: Spec
spec = do
  describe "jl4-service query plan" serviceTests
  describe "LSP query plan" lspTests
  describe "service and LSP paths agree" agreementTests


-- | The phrases a ladder's boxes say ('VizExpr.MemberPhrase').
phrasesIn :: VizExpr.IRExpr -> [VizExpr.MemberPhrase]
phrasesIn = \case
  VizExpr.UBoolVar _ _ _ _ _ _ p -> maybeToList p
  VizExpr.And _ xs -> concatMap phrasesIn xs
  VizExpr.Or _ xs -> concatMap phrasesIn xs
  VizExpr.Not _ x -> phrasesIn x
  _ -> []

serviceTests :: Spec
serviceTests = do
  describe "a check against a list that another rule writes out" do
    it "names the list, and sends none of its items" do
      c <- serviceCache "needs a second look" watchedNamesL4
      let sent = Text.decodeUtf8 (LBS.toStrict (Aeson.encode (svcQP c [])))
      sent `shouldSatisfy` Text.isInfixOf "watched names"
      [ name | name <- ["Ada Example", "Bo Example", "phrase"], name `Text.isInfixOf` sent ] `shouldBe` []
      -- the editor's drawing of the same module has them: the service's is
      -- without them because it is the service's, not because it does not know
      -- the prelude's elem
      cm <- compile "needs a second look" watchedNamesL4
      let verDocId = LSP.VersionedTextDocumentIdentifier {_uri = LSP.filePathToUri "editor.l4", _version = 1}
      case LadderViz.doVisualize cm.compiledDecide (LadderViz.withOpenCalls (LadderViz.mkVizConfig verDocId cm.compiledModule Map.empty True)) of
        Left err -> fail ("doVisualize failed: " <> show (LadderViz.prettyPrintVizError err))
        Right (info, _) -> map (.items) (phrasesIn info.funDecl.body) `shouldBe` [Just ["\"Ada Example\"", "\"Bo Example\""]]

  describe "a CONSIDER drawn as lanes" do
    it "lists it as a choice, draws the case it leaves out, and plans the route only when asked" do
      c <- serviceCache "is an employee" partialConsiderL4
      let noArgs = FnArguments {fnEvalBackend = Nothing, fnArguments = Map.empty}
          withRoute = Service.queryPlanWith (QP.QueryPlanOptions True) "test" c noArgs
          without = Service.queryPlan "test" c noArgs
      -- as sent: without backticks
      sent <- either fail pure (Aeson.eitherDecode (Aeson.encode withRoute)) :: IO Service.QueryPlanResponse
      [ (ch.label, map (.label) ch.lanes) | ch <- sent.choices ]
        `shouldBe` [("employment type", ["full-time employee", "part-time employee", "contractor"])]
      fmap (\ r -> (r.atMost, r.atLeast, r.exact)) withRoute.route `shouldBe` Just (2, 1, True)
      without.route `shouldBe` Nothing
      [ m | VizExpr.Consider _ _ _ m <- [c.ladderInfo.funDecl.body] ] `shouldBe` [["intern"]]

    it "sends a case's label as written, and finds its atom by it" do
      c <- serviceCache "is an employee" partialConsiderL4
      let noArgs = FnArguments {fnEvalBackend = Nothing, fnArguments = Map.empty}
      sent <- either fail pure (Aeson.eitherDecode (Aeson.encode (Service.queryPlan "test" c noArgs))) :: IO Service.QueryPlanResponse
      -- one name loses its backticks; a case, two names, keeps them all, not
      -- only the two inside. The contractor's lane is asked too: it answers
      -- FALSE, where the case left out stops.
      [ a.label | a <- sent.stillNeeded ]
        `shouldMatchList` ["is on the payroll", "`employment type` is `full-time employee`", "`employment type` is `part-time employee`", "`employment type` is contractor"]
      (svcQP c [("`employment type` is `part-time employee`", True), ("is on the payroll", True)]).determined
        `shouldBe` Just True

    it "stops at the CONSIDER for the case it leaves out, as evaluation does" do
      c <- serviceCache "is an employee" partialConsiderL4
      let noArgs = FnArguments {fnEvalBackend = Nothing, fnArguments = Map.empty}
          open = Service.queryPlanWith (QP.QueryPlanOptions True) "test" c noArgs
          lanes = [ l.atomId | ch <- open.choices, l <- ch.lanes ]
          intern = Service.queryPlanWith (QP.QueryPlanOptions True) "test" c FnArguments
            { fnEvalBackend = Nothing
            , fnArguments = Map.fromList [ (l, Just (FnLitBool False)) | l <- lanes ]
            }
      open.stopsAt `shouldBe` Nothing
      intern.determined `shouldBe` Nothing
      -- as sent: without backticks
      sent <- either fail pure (Aeson.eitherDecode (Aeson.encode intern)) :: IO Service.QueryPlanResponse
      fmap (\ st -> ([st.choiceId], st.label, st.missing)) sent.stopsAt
        `shouldBe` Just (map (.choiceId) open.choices, "employment type", ["intern"])
      -- nothing is left to ask
      (intern.stillNeeded, intern.asks, intern.choices, intern.route) `shouldSatisfy` \ (a, b, ch, r) -> null a && null b && null ch && isNothing r

    it "does not stop at a CONSIDER evaluation never reaches" do
      c <- serviceCache "signed employee" considerOrderL4
      let r = svcQP c [("has signed", False)]
      r.determined `shouldBe` Just False
      r.stopsAt `shouldBe` Nothing

    it "asks the CONSIDER evaluation meets first, though the rest settles the rule" do
      c <- serviceCache "employee who signed" considerOrderL4
      let unsigned = svcQP c [("has signed", False)]
          lanes = [ l.atomId | ch <- unsigned.choices, l <- ch.lanes ]
      -- FALSE whatever the case, unless the case has no WHEN: evaluation
      -- reads the CONSIDER before the form
      unsigned.determined `shouldBe` Nothing
      map (.label) unsigned.choices `shouldBe` ["`employment type`"]
      (svcQP c (("has signed", False) : take 1 [ (l, True) | l <- lanes ])).determined `shouldBe` Just False
      fmap (.missing) (svcQP c (("has signed", False) : [ (l, False) | l <- lanes ])).stopsAt `shouldBe` Just ["intern"]

    it "counts a stop as an answer when it plans the route" do
      c <- serviceCache "employee who signed" considerOrderL4
      let noArgs = FnArguments {fnEvalBackend = Nothing, fnArguments = Map.empty}
          r = Service.queryPlanWith (QP.QueryPlanOptions True) "test" c noArgs
      -- the case first: a contractor or an intern settles it, a full-time or
      -- part-time employee leaves the form
      fmap (\ rt -> ([rt.next], rt.atMost, rt.atLeast, rt.exact)) r.route
        `shouldBe` Just (map (QP.NextChoice . (.choiceId)) r.choices, 2, 1, True)

  describe "AND" do
    it "undetermined with no bindings" do
      c <- serviceCache "simple and" simpleAndL4
      let r = svcQP c []
      r.determined `shouldBe` Nothing
      length r.stillNeeded `shouldSatisfy` (> 0)

    it "determined False on short-circuit" do
      c <- serviceCache "simple and" simpleAndL4
      let r = svcQP c [("a", False)]
      r.determined `shouldBe` Just False

    it "undetermined when one True" do
      c <- serviceCache "simple and" simpleAndL4
      let r = svcQP c [("a", True)]
      r.determined `shouldBe` Nothing

    it "determined True when all True" do
      c <- serviceCache "simple and" simpleAndL4
      let r = svcQP c [("a", True), ("b", True)]
      r.determined `shouldBe` Just True
      r.stillNeeded `shouldBe` []

  describe "OR" do
    it "determined True on short-circuit" do
      c <- serviceCache "simple or" simpleOrL4
      let r = svcQP c [("a", True)]
      r.determined `shouldBe` Just True

    it "undetermined when one False" do
      c <- serviceCache "simple or" simpleOrL4
      let r = svcQP c [("a", False)]
      r.determined `shouldBe` Nothing

    it "determined False when all False" do
      c <- serviceCache "simple or" simpleOrL4
      let r = svcQP c [("a", False), ("b", False)]
      r.determined `shouldBe` Just False

  describe "(a AND b) OR c" do
    it "determined True when c is True" do
      c <- serviceCache "nested" nestedL4
      let r = svcQP c [("c", True)]
      r.determined `shouldBe` Just True

    it "determined True when a and b are True" do
      c <- serviceCache "nested" nestedL4
      let r = svcQP c [("a", True), ("b", True)]
      r.determined `shouldBe` Just True

    it "determined False when a is False and c is False" do
      c <- serviceCache "nested" nestedL4
      let r = svcQP c [("a", False), ("c", False)]
      r.determined `shouldBe` Just False

    it "undetermined when only a is True" do
      c <- serviceCache "nested" nestedL4
      let r = svcQP c [("a", True)]
      r.determined `shouldBe` Nothing

  describe "(NOT a) AND b" do
    it "undetermined with no bindings" do
      c <- serviceCache "with not" notL4
      let r = svcQP c []
      r.determined `shouldBe` Nothing
      length r.stillNeeded `shouldSatisfy` (> 0)

    it "determined when both bound" do
      c <- serviceCache "with not" notL4
      let r = svcQP c [("a", False), ("b", True)]
      r.determined `shouldBe` Just True

  -- A rule that may refuse to answer gets no plan: the builder declines it
  -- before it draws a ladder, from what the rule and the definitions it calls
  -- are written to do, in a file it imports or in its own.
  describe "a rule that may refuse" do
    it "is declined with a 400 that names the rule and the reason of a definition it imports" do
      answer <- serviceAnswer [("helper.l4", insuredHelperL4)] "covered" coveredL4
      answer `declinedWith` Aeson.object
        [ "error" Aeson..= ("No query plan for covered: it may refuse to answer, with the reason \"insurance is not modelled\"." :: Text)
        , "kind" Aeson..= ("declined" :: Text)
        , "rule" Aeson..= ("covered" :: Text)
        , "reasons" Aeson..= (["insurance is not modelled"] :: [Text])
        ]
    it "is declined with the reason of a definition in its own file" do
      answer <- serviceAnswer [] "covered" coveredHereL4
      answer `declinedWith` Aeson.object
        [ "error" Aeson..= ("No query plan for covered: it may refuse to answer, with the reason \"insurance is not modelled\"." :: Text)
        , "kind" Aeson..= ("declined" :: Text)
        , "rule" Aeson..= ("covered" :: Text)
        , "reasons" Aeson..= (["insurance is not modelled"] :: [Text])
        ]
    it "is declined whatever it answers with, a number here" do
      answer <- serviceAnswer [] "fee" feeL4
      answer `declinedWith` Aeson.object
        [ "error" Aeson..= ("No query plan for fee: it may refuse to answer, with the reason \"a negative fee is not modelled\"." :: Text)
        , "kind" Aeson..= ("declined" :: Text)
        , "rule" Aeson..= ("fee" :: Text)
        , "reasons" Aeson..= (["a negative fee is not modelled"] :: [Text])
        ]
    it "is planned when the definition it imports has an answer for every input" do
      answer <- serviceAnswer [("helper.l4", insuredHelperAnswersL4)] "covered" coveredL4
      case answer of
        Left err -> expectationFailure ("no plan: " <> show err)
        Right c -> (svcQP c [("adult", False)]).determined `shouldBe` Just False

  describe "elicitation" do
    it "returns asks when no bindings" do
      c <- serviceCache "compute_qualifies" threeWayAndL4
      let r = svcQP c []
      length r.asks `shouldSatisfy` (> 0)

    it "fewer asks when some bindings known" do
      c <- serviceCache "compute_qualifies" threeWayAndL4
      let rNone = svcQP c []
          rPartial = svcQP c [("walks", True)]
      length rPartial.asks `shouldSatisfy` (<= length rNone.asks)


lspTests :: Spec
lspTests = do
  describe "AND" do
    it "undetermined with no bindings" do
      (info, state, params) <- lspCache "simple and" simpleAndL4
      let r = lspQP "simple and" params info state []
      r.determined `shouldBe` Nothing
      length r.stillNeeded `shouldSatisfy` (> 0)

    it "determined False on short-circuit" do
      (info, state, params) <- lspCache "simple and" simpleAndL4
      let r = lspQP "simple and" params info state [("a", False)]
      r.determined `shouldBe` Just False

    it "determined True when all True" do
      (info, state, params) <- lspCache "simple and" simpleAndL4
      let r = lspQP "simple and" params info state [("a", True), ("b", True)]
      r.determined `shouldBe` Just True
      r.stillNeeded `shouldBe` []

  describe "OR" do
    it "determined True on short-circuit" do
      (info, state, params) <- lspCache "simple or" simpleOrL4
      let r = lspQP "simple or" params info state [("a", True)]
      r.determined `shouldBe` Just True

    it "determined False when all False" do
      (info, state, params) <- lspCache "simple or" simpleOrL4
      let r = lspQP "simple or" params info state [("a", False), ("b", False)]
      r.determined `shouldBe` Just False


agreementTests :: Spec
agreementTests = do
  let testAgreement name fnName source bindings = do
        it (name <> " with " <> show bindings) do
          sCache <- serviceCache fnName source
          (info, state, params) <- lspCache fnName source
          let sResp = svcQP sCache bindings
              lResp = lspQP fnName params info state bindings
          sResp.determined `shouldBe` lResp.determined

  describe "simple AND" do
    testAgreement "no bindings" "simple and" simpleAndL4 []
    testAgreement "a=True" "simple and" simpleAndL4 [("a", True)]
    testAgreement "a=False" "simple and" simpleAndL4 [("a", False)]
    testAgreement "both True" "simple and" simpleAndL4 [("a", True), ("b", True)]

  describe "nested" do
    testAgreement "c=True" "nested" nestedL4 [("c", True)]
    testAgreement "a=False,c=False" "nested" nestedL4 [("a", False), ("c", False)]
    testAgreement "a=True" "nested" nestedL4 [("a", True)]
