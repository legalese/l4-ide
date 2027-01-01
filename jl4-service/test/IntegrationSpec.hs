{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE QuasiQuotes #-}

-- | The helpers are exported for "StdlibResolutionSpec", which needs the same
-- in-process service but must control the environment around it.
module IntegrationSpec (spec, withServiceFromSources, evalFunction, assertSuccess, testOptions) where

import Test.Hspec

import Application (app)
import Backend.Api
import qualified BundleStore
import BundleStore (initStore)
import Compiler (compileBundle, computeVersion)
import Shared (encodeMetadataCache)
import qualified DeploymentLoader
import qualified Version
import ControlPlane (DeploymentStatusResponse (..))
import Logging (newLogger, newLoggerTo)
import Options (Options (..))
import Types
import ExplorerPage (renderExplorerPageBS)
import WebMCPPage (RawJs (..), mkOriginTrialToken, renderOrgWebMCPScript)
import L4.FunctionSchema (Parameter (..), Parameters (..))

import Control.Monad (forM, forM_, guard, unless, when)
import Control.Concurrent (threadDelay)
import Control.Concurrent.STM (atomically, modifyTVar', newTVarIO)
import Control.Exception (bracket, finally, try)
import System.Timeout (timeout)
import Data.Int (Int64)
import GHC.Conc (disableAllocationLimit, enableAllocationLimit, setAllocationCounter)
import GHC.IO.Exception (AllocationLimitExceeded (..))
import Data.Char (isSpace)
import Data.Foldable (for_, toList)
import Data.IORef (newIORef, readIORef, writeIORef)
import qualified Data.List as List
import Data.Time.Clock.POSIX (getPOSIXTime)
import qualified Codec.Archive.Zip as Zip
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.Aeson.KeyMap as Aeson.KeyMap
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy.Char8 as LBS8
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Maybe as Maybe
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as Text.IO
import qualified Data.Text.Encoding as Text.Encoding
import Network.HTTP.Client (defaultManagerSettings, managerRetryableException, newManager, httpLbs, parseRequest, requestBody, requestHeaders, method, Request, RequestBody (..), Response, responseStatus, responseBody, Manager)
import Network.HTTP.Types.Status (statusCode)
import Network.Wai.Handler.Warp (testWithApplication)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, getTemporaryDirectory, removeDirectoryRecursive, removePathForcibly, withCurrentDirectory)
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.FilePath ((</>))
import System.IO (Handle, IOMode (..), hClose, openFile, withFile)
import System.IO.Temp (createTempDirectory, getCanonicalTemporaryDirectory)
import System.IO.Error (isPermissionError)
import TestData (inputThenInputJL4, synonymKindsJL4, synonymParamJL4, synonymWrapperJL4)

import TestData (qualifiesJL4, recordJL4, maybeParamJL4, saleContractJL4, spacedFieldsJL4, assumeParamJL4, missingBooleanJL4, assumeBooleanJL4, hyphenatedInputsJL4, hyphenatedAssumeJL4, hyphenatedMotorwayJL4, importedRecordDeclJL4, importedRecordMainJL4, wireProbeJL4, declineLabelsJL4, twoDatesJL4, lineBreakJL4, clauseGroupEnumJL4, handEnumJL4, letEnumJL4, clauseGroupMixedJL4, handMixedJL4, clauseGroupSingleJL4, handSingleJL4, clauseGroupCallJL4, handCallJL4, clauseTableJL4, handTableJL4, clauseTable2JL4, handTable2JL4, clauseNewNameJL4, handNewNameJL4, clauseGroupNoGivethJL4, clauseGroupLetResultJL4, letChainJL4, longClausesJL4, longNumberClausesJL4, catchAllHugeJL4, handCatchAllHugeJL4, newNameHugeJL4, newNameDnfJL4, maybeTableJL4, exactlyNameDnfJL4, exactlyHugeJL4, dnfClauseJL4, handDnfJL4, jsonDecodePersonJL4, taxpayerJL4, implicitFlagJL4, nameClashJL4, partialClausesJL4)

spec :: SpecWith ()
spec = describe "integration" do
  describe "data plane (direct compilation)" do
    it "evaluates a deployed function with all args true" do
      withServiceFromSources "eval-true" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "eval-true" "compute_qualifies"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= True
                , "eats" Aeson..= True
                , "drinks" Aeson..= True
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)

    it "evaluates a deployed function with all args false" do
      withServiceFromSources "eval-false" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "eval-false" "compute_qualifies"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= False
                , "eats" Aeson..= False
                , "drinks" Aeson..= False
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool False)

    it "promotes referenced ASSUMEs to parameters on @export (true case)" do
      -- Verifies the direct-AST path binds module-level ASSUMEs from the
      -- caller's input via a LET wrapper around the call.
      withServiceFromSources "assume-true" [("adult.l4", assumeParamJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "assume-true" "is_adult"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "threshold" Aeson..= (18 :: Int)
                , "age" Aeson..= (25 :: Int)
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)

    it "promotes referenced ASSUMEs to parameters on @export (false case)" do
      withServiceFromSources "assume-false" [("adult.l4", assumeParamJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "assume-false" "is_adult"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "threshold" Aeson..= (18 :: Int)
                , "age" Aeson..= (15 :: Int)
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool False)

    -- The type of this ASSUME is in the GIVETH above it, and not after IS A.
    -- The export publishes it as an input of that type and the direct-AST path
    -- binds it ('extractAssumeParamResolveds'), so a request answers.
    it "binds an ASSUME whose type is written in a GIVETH, from the caller's input" do
      let source = Text.unlines
            [ "GIVETH A NUMBER"
            , "ASSUME rate"
            , ""
            , "@export Add the rate"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "addRate n MEANS n PLUS rate"
            ]
      withServiceFromSources "assume-giveth" [("rate.l4", source)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "assume-giveth" "addRate"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "n" Aeson..= (1 :: Int)
                , "rate" Aeson..= (10 :: Int)
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 11)

    it "lists functions for a deployment" do
      withServiceFromSources "list-fns" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/list-fns/functions")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200

    it "returns 404 for unknown deployment" do
      withServiceFromSources "exists" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/nonexistent/functions")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 404

    it "returns 404 for unknown function" do
      withServiceFromSources "exists2" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/exists2/functions/no_such_fn")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 404

  describe "record output with named fields" do
    it "returns record fields as named object keys" do
      withServiceFromSources "record-named" [("record.l4", recordJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "record-named" "make_person"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "n" Aeson..= ("Alice" :: Text)
                , "a" Aeson..= (30 :: Int)
                ]
            ])
        assertSuccess resp \r -> do
          let mValue = Map.lookup "value" r.fnResult
          case mValue of
            Just (FnObject [(conName, FnObject fields)]) -> do
              conName `shouldBe` "Person"
              let fieldMap = Map.fromList fields
              Map.lookup "name" fieldMap `shouldBe` Just (FnLitString "Alice")
              Map.lookup "age" fieldMap `shouldBe` Just (FnLitInt 30)
            other ->
              expectationFailure ("Expected FnObject with named fields, got: " <> show other)

  describe "record parameter declared in an imported file" do
    -- Regression: before the fix, the direct-AST fast path's
    -- `buildModuleInfo` only walked the entry module's own
    -- `flattenDeclares`, so a DECLARE that lived in an IMPORTed file
    -- wasn't in `miRecords`. `lookupRecord` missed → evaluation bailed
    -- with "FnObject but expected type is not a known record" for any
    -- rule whose parameter was a cross-file record. The ASEAN Cosmetic
    -- Directive deployment surfaced this in production. This test
    -- pins the behaviour so we can't regress again.
    it "resolves the record type across IMPORT boundaries" do
      withServiceFromSources
        "imported-record"
        [ ("imported_record_decl.l4", importedRecordDeclJL4)
        , ("imported_record_main.l4", importedRecordMainJL4)
        ] \baseUrl mgr -> do
          resp <- evalFunction baseUrl mgr "imported-record" "applicant-is-an-adult"
            (Aeson.object
              [ "arguments" Aeson..= Aeson.object
                  [ "applicant" Aeson..= Aeson.object
                      [ "name" Aeson..= ("Alice" :: Text)
                      , "age" Aeson..= (30 :: Int)
                      ]
                  ]
              ])
          assertSuccess resp \r ->
            Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)

  -- smucclaw/l4-ide#1025: `l4 run` and the editor do not evaluate a file whose
  -- import has errors. The service deploys a bundle whose imported file's only
  -- errors are names it reads and never declares, which 'Compiler' tolerates
  -- ('isOutOfScope'), and it builds a deployed file's environment as it did
  -- before, without the imported file. So a function that reads nothing from
  -- that file is answered on the direct path, and the wrapper path, which a
  -- `{}` for an input takes, must answer it too, not refuse what the direct
  -- path answers.
  --
  -- A function that does read a name from the imported file is told, on both
  -- paths, that the name is defined in a file that is not evaluated, and which
  -- names that file reads and never declares ('notInScopeAnswer'). It used to
  -- answer an internal error that the name is not in scope, which asks to be
  -- reported as a bug. `l4 deploy` and the editor's Deploy refuse such a
  -- bundle, so only one posted straight to `/deployments` reaches it.
  describe "a function over an import whose only errors are names it reads and never declares (#1025)" do
    let implicitBundle =
          [ ("implicit_lib.l4", "`the answer` MEANS 42\n\n`the flag value` MEANS flag\n")
          , ("implicit_main.l4", Text.unlines
              [ "IMPORT implicit_lib.l4"
              , ""
              , "@export Whether b holds"
              , "GIVEN b IS A BOOLEAN"
              , "      pad IS A BOOLEAN"
              , "GIVETH A BOOLEAN"
              , "DECIDE holds IF b"
              , ""
              , "@export Whether b holds and the answer is 42"
              , "GIVEN b IS A BOOLEAN"
              , "      pad IS A BOOLEAN"
              , "GIVETH A BOOLEAN"
              , "DECIDE answered IF b AND `the answer` EQUALS 42"
              ])
          ]
        call baseUrl mgr fn args =
          evalFunction baseUrl mgr "implicit-import" fn
            (Aeson.object [ "arguments" Aeson..= Aeson.object args ])
        bothPaths = [ [ "b" Aeson..= True, "pad" Aeson..= False ], [ "b" Aeson..= True, "pad" Aeson..= Aeson.object [] ] ]

    it "answers a function that reads nothing from the import alike on the direct path and on the wrapper path" do
      withServiceFromSources "implicit-import" implicitBundle \baseUrl mgr ->
        forM_ bothPaths \args -> do
          resp <- call baseUrl mgr "holds" args
          answerOrError resp `shouldBe` (200, Right (FnLitBool True))

    it "tells a function that reads a name from the import which file is not evaluated, and why, on both paths" do
      withServiceFromSources "implicit-import" implicitBundle \baseUrl mgr ->
        forM_ bothPaths \args -> do
          resp <- call baseUrl mgr "answered" args
          answerOrError resp `shouldBe`
            ( 422
            , Left "`the answer` is defined in implicit_lib.l4, which is not evaluated, because it reads `flag` and never declares it. Declare it in implicit_lib.l4 and deploy again." )

  -- The same tolerance in the deployed file itself: the deploy lists a name
  -- the file reads and never declares as an input ('extractImplicitAssumeParams'),
  -- but nothing binds a value to it, so a call that reaches it is told so, on
  -- both paths, whatever value it gives. Such a file has no heap of its own
  -- ('Rules.GetLazyEvaluationDependencies' needs its 'SuccessfulTypeCheck'), and
  -- used to be called with no environment at all, so even a function that never
  -- reaches the name answered an internal error for a name from a sound import;
  -- it is evaluated on top of its imports now ('evaluateDeployedFile').
  describe "a function in a file that reads a name it never declares (#1025)" do
    let flagBundle =
          [ ("sound_helper.l4", Text.unlines
              [ "GIVEN n IS A NUMBER"
              , "GIVETH A BOOLEAN"
              , "DECIDE `is big` IF n > 10"
              ])
          , ("flagged.l4", Text.unlines
              [ "IMPORT sound_helper"
              , ""
              , "@export Whether the number is big"
              , "GIVEN threshold IS A NUMBER"
              , "      pad IS A BOOLEAN"
              , "GIVETH A BOOLEAN"
              , "DECIDE big IF `is big` threshold"
              , ""
              , "@export Whether the number is big while a standing flag holds"
              , "GIVEN threshold IS A NUMBER"
              , "      pad IS A BOOLEAN"
              , "GIVETH A BOOLEAN"
              , "DECIDE flagged IF `is big` threshold AND flag"
              ])
          ]
        call baseUrl mgr fn args =
          evalFunction baseUrl mgr "flagged-file" fn
            (Aeson.object [ "arguments" Aeson..= Aeson.object args ])
        bothPaths = [ [ "threshold" Aeson..= (20 :: Int), "pad" Aeson..= False ], [ "threshold" Aeson..= (20 :: Int), "pad" Aeson..= Aeson.object [] ] ]

    it "answers a function that reads only a sound import, on both paths" do
      withServiceFromSources "flagged-file" flagBundle \baseUrl mgr ->
        forM_ bothPaths \args -> do
          resp <- call baseUrl mgr "big" args
          answerOrError resp `shouldBe` (200, Right (FnLitBool True))

    it "tells a function that reads the undeclared name which name it is and where, on both paths, with or without a value for it" do
      withServiceFromSources "flagged-file" flagBundle \baseUrl mgr ->
        forM_ [ args <> flag | args <- bothPaths, flag <- [[], [ "flag" Aeson..= True ]] ] \args -> do
          resp <- call baseUrl mgr "flagged" args
          answerOrError resp `shouldBe`
            ( 422
            , Left "`flag` is read in flagged.l4 and never declared, so it has no value, even when the call gives it one. Declare it in flagged.l4, as a GIVEN or an ASSUME, and deploy again." )

    -- A library that sat on the service's host is not found ('bundleScope'),
    -- and a name it declared is then one the file reads and never declares.
    -- The service's WARN names the module, but the Logs page of Legalese Cloud
    -- does not show that field, so the answer names it too.
    it "names an IMPORT of the file that finds no module, where the name may have been meant to come from" do
      let bundle =
            [ ("main.l4", Text.unlines
                [ "IMPORT sitelib"
                , ""
                , "@export The pay with the site's bonus"
                , "GIVEN pay IS A NUMBER"
                , "GIVETH A NUMBER"
                , "DECIDE `pay with bonus` IS pay PLUS `site bonus`"
                ])
            ]
      withServiceFromSources "missing-import" bundle \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "missing-import" "pay with bonus"
          (Aeson.object [ "arguments" Aeson..= Aeson.object [ "pay" Aeson..= (1 :: Int) ] ])
        answerOrError resp `shouldBe`
          ( 422
          , Left "`site bonus` is read in main.l4 and never declared, so it has no value, even when the call gives it one. main.l4 imports `sitelib`, which is neither a file of the deployment nor a module of the standard library. Add that module to the deployment, or declare it in main.l4, as a GIVEN or an ASSUME, and deploy again." )

  -- An input whose type has a type argument of its own, on the wrapper path.
  -- The wrapper declares each input as a MAYBE of the input's type
  -- (MaybeLiftSpec). The printer brackets a
  -- type argument that has arguments of its own, and the lifting, which read
  -- the type from its printed text, read `LIST OF (MAYBE NUMBER)` as a list of
  -- `(MAYBE OF NUMBER)`, wrapped that element in a second MAYBE, and the
  -- wrapper did not check: a list with a null in it, which is the request such
  -- a type exists for, was answered "check/type-mismatch". Each rule below is
  -- called with a pad of 1, which keeps a request on the direct path unless the
  -- request itself takes the wrapper (a null in a list does), and with a pad of
  -- {}, which sends it through the wrapper. A MAYBE DATE input is read the same
  -- way, as a MAYBE STRING that the wrapper converts: read from its text, it was
  -- left as a MAYBE DATE, and the wrapper applied TODATE to a date.
  --
  -- A list is passed to the rule as it was decoded, so it is decoded as the type
  -- the rule takes, and JSONDECODE reads the dates in it. The wrapper took every
  -- type with one argument for a MAYBE when it looked for a DATE, so it applied
  -- TODATE to a list of dates, and it declared the elements of a list as MAYBE,
  -- which a rule that takes a LIST OF NUMBER does not accept: a rule with either
  -- input was answered "check/type-mismatch" on this path, whatever was sent.
  describe "an input whose type has a type argument of its own, on the wrapper path" do
    let nestedInputs = Text.unlines
          [ "GIVEN ys IS A LIST OF NUMBER"
          , "GIVETH A NUMBER"
          , "`size of` ys MEANS"
          , "  CONSIDER ys"
          , "    WHEN EMPTY THEN 0"
          , "    WHEN y FOLLOWED BY rest THEN 1 PLUS `size of` rest"
          , ""
          , "GIVEN m IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`one if present` m MEANS"
          , "  CONSIDER m"
          , "    WHEN NOTHING THEN 0"
          , "    WHEN JUST n THEN 1"
          , ""
          , "@export how many of the numbers are present"
          , "GIVEN xs IS A LIST OF (MAYBE NUMBER)"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`present count` xs pad MEANS"
          , "  CONSIDER xs"
          , "    WHEN EMPTY THEN 0"
          , "    WHEN x FOLLOWED BY rest THEN `one if present` x PLUS `present count` rest pad"
          , ""
          , "@export how many numbers there are, if there is a list"
          , "GIVEN xs IS A MAYBE (LIST OF NUMBER)"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`optional size` xs pad MEANS"
          , "  CONSIDER xs"
          , "    WHEN NOTHING THEN 0"
          , "    WHEN JUST ys THEN `size of` ys"
          , ""
          , "@export one if there is a date"
          , "GIVEN d IS A MAYBE DATE"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`has date` d pad MEANS"
          , "  CONSIDER d"
          , "    WHEN NOTHING THEN 0"
          , "    WHEN JUST day THEN 1"
          , ""
          , "@export how many numbers there are in a plain list"
          , "GIVEN xs IS A LIST OF NUMBER"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`plain size` xs pad MEANS `size of` xs"
          , ""
          , "@export how many numbers there are in all the rows"
          , "GIVEN rows IS A LIST OF (LIST OF NUMBER)"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`cell count` rows pad MEANS"
          , "  CONSIDER rows"
          , "    WHEN EMPTY THEN 0"
          , "    WHEN row FOLLOWED BY rest THEN `size of` row PLUS `cell count` rest pad"
          , ""
          , "GIVEN d IS A MAYBE DATE"
          , "GIVETH A NUMBER"
          , "`year if known` d MEANS"
          , "  CONSIDER d"
          , "    WHEN NOTHING THEN 0"
          , "    WHEN JUST day THEN DATE_YEAR day"
          , ""
          , "@export the sum of the years of the dates"
          , "GIVEN ds IS A LIST OF DATE"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`sum of years` ds pad MEANS"
          , "  CONSIDER ds"
          , "    WHEN EMPTY THEN 0"
          , "    WHEN d FOLLOWED BY rest THEN DATE_YEAR d PLUS `sum of years` rest pad"
          , ""
          , "@export the sum of the years of the dates that are known"
          , "GIVEN ds IS A LIST OF (MAYBE DATE)"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`sum of known years` ds pad MEANS"
          , "  CONSIDER ds"
          , "    WHEN EMPTY THEN 0"
          , "    WHEN d FOLLOWED BY rest THEN `year if known` d PLUS `sum of known years` rest pad"
          , ""
          , "@export the sum of the years of the dates, if there is a list"
          , "GIVEN ds IS A MAYBE (LIST OF DATE)"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`optional sum of years` ds pad MEANS"
          , "  CONSIDER ds"
          , "    WHEN NOTHING THEN 0"
          , "    WHEN JUST days THEN `sum of years` days pad"
          , ""
          , "@export the sum of the hours of the times"
          , "GIVEN ts IS A LIST OF TIME"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`sum of hours` ts pad MEANS"
          , "  CONSIDER ts"
          , "    WHEN EMPTY THEN 0"
          , "    WHEN t FOLLOWED BY rest THEN TIME_HOUR t PLUS `sum of hours` rest pad"
          , ""
          , "@export the sum of the years of the datetimes"
          , "GIVEN ts IS A LIST OF DATETIME"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`sum of datetime years` ts pad MEANS"
          , "  CONSIDER ts"
          , "    WHEN EMPTY THEN 0"
          , "    WHEN t FOLLOWED BY rest THEN DATE_YEAR (DATETIME_DATE t) PLUS `sum of datetime years` rest pad"
          , ""
          , "DECLARE Many OF a IS A LIST OF a"
          , ""
          , "@export how many numbers there are, through a synonym that takes a type"
          , "GIVEN xs IS A Many OF NUMBER"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`synonym size` xs pad MEANS `size of` xs"
          ]
        -- each rule, how its call reads (for the example's name), what it is
        -- called with, and what it answers
        calls :: [(Text, Text, [(Aeson.Key.Key, Aeson.Value)], Int)]
        calls =
          [ ("present count", "[1, null, 3]", ["xs" Aeson..= [Aeson.Number 1, Aeson.Null, Aeson.Number 3]], 2)
          , ("present count", "[null, null]", ["xs" Aeson..= [Aeson.Null, Aeson.Null]], 0)
          , ("optional size", "[1, 2, 3]", ["xs" Aeson..= [1, 2, 3 :: Int]], 3)
          , ("has date", "\"2024-01-15\"", ["d" Aeson..= ("2024-01-15" :: Text)], 1)
          , ("plain size", "[1, 2, 3]", ["xs" Aeson..= [1, 2, 3 :: Int]], 3)
          , ("cell count", "[[1, 2], [3]]", ["rows" Aeson..= [[1, 2], [3 :: Int]]], 3)
          , ("sum of years", "[\"2020-01-15\", \"2021-06-30\"]", ["ds" Aeson..= ["2020-01-15", "2021-06-30" :: Text]], 4041)
          -- the forms JSONDECODE reads and TODATE does not, on both paths
          , ("sum of years", "[\"2020-1-5\"]", ["ds" Aeson..= ["2020-1-5" :: Text]], 2020)
          , ("sum of years", "[]", ["ds" Aeson..= ([] :: [Text])], 0)
          , ("sum of known years", "[\"2020-01-15\", null]", ["ds" Aeson..= [Aeson.String "2020-01-15", Aeson.Null]], 2020)
          , ("sum of known years", "[\"2020-01-15\", \"2021-06-30\"]", ["ds" Aeson..= ["2020-01-15", "2021-06-30" :: Text]], 4041)
          , ("optional sum of years", "[\"2020-01-15\"]", ["ds" Aeson..= ["2020-01-15" :: Text]], 2020)
          , ("optional sum of years", "null", ["ds" Aeson..= Aeson.Null], 0)
          , ("sum of hours", "[\"14:30:00\", \"09:15\"]", ["ts" Aeson..= ["14:30:00", "09:15" :: Text]], 23)
          , ("synonym size", "[1, 2, 3]", ["xs" Aeson..= [1, 2, 3 :: Int]], 3)
          , ("sum of datetime years", "[\"2026-01-31T14:30:00Z\"]", ["ts" Aeson..= ["2026-01-31T14:30:00Z" :: Text]], 2026)
          ]
    aroundAll (\k -> withServiceFromSources "nested-inputs" [("nested.l4", nestedInputs)] (curry k)) do
      forM_ calls \(fn, shown, args, answer) ->
        -- named by the pad, not by the path: a null in a list takes the wrapper
        -- with either pad
        forM_ [("pad 1", Aeson.Number 1), ("pad {}", Aeson.object [])] \(padName, pad) ->
          it (Text.unpack fn <> " " <> Text.unpack shown <> ", " <> padName <> ": answers " <> show answer) \(baseUrl, mgr) -> do
            resp <- evalFunction baseUrl mgr "nested-inputs" fn
              (Aeson.object [ "arguments" Aeson..= Aeson.object (args <> ["pad" Aeson..= pad]) ])
            resp `shouldCarry` Answers (Aeson.Number (fromIntegral answer))

      -- A null in a list whose elements the rule does not take as MAYBE has no
      -- value to give the rule, so the request is refused, for what it sent and
      -- not for the text the service generated.
      forM_
        [ ("plain size", "xs", [Aeson.Number 1, Aeson.Null], "Expected JSON number but got: null")
        , ("sum of years", "ds", [Aeson.String "2020-01-15", Aeson.Null], "Expected JSON string for DATE field but got: null")
        ] \(fn, input, sent, message) ->
          it (Text.unpack fn <> " with a null in the list: says that the null is not a value of the element's type") \(baseUrl, mgr) -> do
            resp <- evalFunction baseUrl mgr "nested-inputs" fn
              (Aeson.object [ "arguments" Aeson..= Aeson.object [input Aeson..= sent, "pad" Aeson..= (1 :: Int)] ])
            resp `shouldCarry` Refuses message

  -- A TIME and a DATETIME are read from a string and converted on the wrapper
  -- path, as a DATE is (TOTIME, TODATETIME): the wrapper's input record declares
  -- the input as a MAYBE STRING. Declared as the MAYBE TIME or MAYBE DATETIME
  -- it printed as, the wrapper applied TOTIME to a time and TODATETIME to a
  -- datetime and did not check, so a request that took the wrapper was answered
  -- "check/type-mismatch". Each rule is called with a pad of 1, which keeps the
  -- request on the direct path, and with a pad of {}, which sends it through the
  -- wrapper.
  describe "a TIME and a DATETIME input, and a MAYBE of each, on the wrapper path" do
    let temporalInputs = Text.unlines
          [ "@export one for a time"
          , "GIVEN t IS A TIME"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`has time` t pad MEANS 1"
          , ""
          , "@export one for a time, if there is one"
          , "GIVEN t IS A MAYBE TIME"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`has maybe time` t pad MEANS"
          , "  CONSIDER t"
          , "    WHEN NOTHING THEN 0"
          , "    WHEN JUST x THEN 1"
          , ""
          , "@export one for a datetime"
          , "GIVEN t IS A DATETIME"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`has datetime` t pad MEANS 1"
          , ""
          , "@export one for a datetime, if there is one"
          , "GIVEN t IS A MAYBE DATETIME"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A NUMBER"
          , "`has maybe datetime` t pad MEANS"
          , "  CONSIDER t"
          , "    WHEN NOTHING THEN 0"
          , "    WHEN JUST x THEN 1"
          ]
        calls :: [(Text, Text, Aeson.Value, Int)]
        calls =
          [ ("has time", "\"14:30:00\"", "14:30:00", 1)
          , ("has time", "\"14:30\"", "14:30", 1)
          , ("has maybe time", "\"14:30:00\"", "14:30:00", 1)
          , ("has maybe time", "null", Aeson.Null, 0)
          , ("has datetime", "\"2026-01-31T14:30:00Z\"", "2026-01-31T14:30:00Z", 1)
          , ("has maybe datetime", "\"2026-01-31T14:30:00Z\"", "2026-01-31T14:30:00Z", 1)
          , ("has maybe datetime", "null", Aeson.Null, 0)
          ]
    aroundAll (\k -> withServiceFromSources "temporal-inputs" [("temporal.l4", temporalInputs)] (curry k)) do
      forM_ calls \(fn, shown, value, answer) ->
        forM_ [("pad 1", Aeson.Number 1), ("pad {}", Aeson.object [])] \(padName, pad) ->
          it (Text.unpack fn <> " " <> Text.unpack shown <> ", " <> padName <> ": answers " <> show answer) \(baseUrl, mgr) -> do
            resp <- evalFunction baseUrl mgr "temporal-inputs" fn
              (Aeson.object [ "arguments" Aeson..= Aeson.object ["t" Aeson..= value, "pad" Aeson..= pad] ])
            resp `shouldCarry` Answers (Aeson.Number (fromIntegral answer))

  -- With no time zone of its own, a DATETIME is in the file's, or in UTC if that
  -- sets none, whichever path reads it. A DATE and a TIME are as written.
  describe "the time zone of a DATETIME input" do
    let rules zone = Text.unlines (zone <>
          [ "@export the date of a moment"
          , "GIVEN t IS A DATETIME"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A DATE"
          , "`date of moment` t pad MEANS DATETIME_DATE t"
          , ""
          , "@export the date"
          , "GIVEN t IS A DATE"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A DATE"
          , "`date itself` t pad MEANS t"
          ])
        late = "2025-03-31T23:30:00"
        calls = -- what is sent, and the date with no zone, in Singapore and in New York
          [ ("date of moment", late, "2025-03-31", "2025-03-31", "2025-03-31")
          , ("date of moment", late <> "Z", "2025-03-31", "2025-04-01", "2025-03-31")
          , ("date of moment", "2025-04-01T01:30:00Z", "2025-04-01", "2025-04-01", "2025-03-31")
          , ("date of moment", late <> "-05:00", "2025-04-01", "2025-04-01", "2025-04-01")
          , ("date of moment", "2025-03-31 23:30:00 Europe/London", "2025-03-31", "2025-03-31", "2025-03-31")
          , ("date itself", late <> "Z", "2025-03-31", "2025-03-31", "2025-03-31")
          ] :: [(Text, Text, Text, Text, Text)]
    forM_
      [ ("no time zone", [], \(_, _, a, _, _) -> a)
      , ("Singapore, by name", ["IMPORT timezone", "TIMEZONE IS SGT", ""], \(_, _, _, a, _) -> a)
      , ("New York", ["TIMEZONE IS \"America/New_York\"", ""], \(_, _, _, _, a) -> a)
      ] \(zoneName, zone, expected) ->
        aroundAll (\k -> withServiceFromSources "moments" [("moments.l4", rules zone)] (curry k)) do
          forM_ calls \call@(fn, sent, _, _, _) ->
            forM_ [("pad 1", Aeson.Number 1), ("pad {}", Aeson.object [])] \(padName, pad) ->
              it (Text.unpack (zoneName <> ": " <> fn <> " " <> sent <> ", " <> padName <> ": answers " <> expected call)) \(baseUrl, mgr) -> do
                resp <- evalFunction baseUrl mgr "moments" fn
                  (Aeson.object [ "arguments" Aeson..= Aeson.object ["t" Aeson..= sent, "pad" Aeson..= pad] ])
                resp `shouldCarry` Answers (Aeson.String (expected call))

  describe "MAYBE parameter handling" do
    it "handles NOTHING (null) for a MAYBE parameter" do
      withServiceFromSources "maybe-null" [("maybe.l4", maybeParamJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "maybe-null" "with_maybe"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "label" Aeson..= ("test" :: Text)
                , "extra" Aeson..= Aeson.Null
                ]
            ])
        assertSuccess resp \r -> do
          let mValue = Map.lookup "value" r.fnResult
          case mValue of
            Just (FnObject [(conName, FnObject fields)]) -> do
              conName `shouldBe` "Result"
              let fieldMap = Map.fromList fields
              Map.lookup "label" fieldMap `shouldBe` Just (FnLitString "test")
              Map.lookup "extra_provided" fieldMap `shouldBe` Just (FnLitBool False)
            other ->
              expectationFailure ("Expected FnObject with named fields, got: " <> show other)

    it "handles JUST (non-null) for a MAYBE parameter" do
      withServiceFromSources "maybe-just" [("maybe.l4", maybeParamJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "maybe-just" "with_maybe"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "label" Aeson..= ("test" :: Text)
                , "extra" Aeson..= ("hello" :: Text)
                ]
            ])
        assertSuccess resp \r -> do
          let mValue = Map.lookup "value" r.fnResult
          case mValue of
            Just (FnObject [(conName, FnObject fields)]) -> do
              conName `shouldBe` "Result"
              let fieldMap = Map.fromList fields
              Map.lookup "label" fieldMap `shouldBe` Just (FnLitString "test")
              Map.lookup "extra_provided" fieldMap `shouldBe` Just (FnLitBool True)
            other ->
              expectationFailure ("Expected FnObject with named fields, got: " <> show other)

    it "handles omitted MAYBE parameter (not present in JSON)" do
      withServiceFromSources "maybe-omit" [("maybe.l4", maybeParamJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "maybe-omit" "with_maybe"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "label" Aeson..= ("test" :: Text)
                -- "extra" is intentionally omitted
                ]
            ])
        assertSuccess resp \r -> do
          let mValue = Map.lookup "value" r.fnResult
          case mValue of
            Just (FnObject [(conName, FnObject fields)]) -> do
              conName `shouldBe` "Result"
              let fieldMap = Map.fromList fields
              Map.lookup "label" fieldMap `shouldBe` Just (FnLitString "test")
              Map.lookup "extra_provided" fieldMap `shouldBe` Just (FnLitBool False)
            other ->
              expectationFailure ("Expected FnObject with named fields, got: " <> show other)

    -- A synonym for a MAYBE is a MAYBE: the service read only a type written
    -- as MAYBE itself, so a value given for `MaybeYear` reached the rule as a
    -- bare number ("reached a CONSIDER that has no branch for it") and a null
    -- or an omitted one was "missing required parameter", both a 422.
    it "reads a synonym for a MAYBE as a MAYBE: a value, a null and an omitted one" do
      withServiceFromSources "maybe-synonym" [("synonym.l4", synonymParamJL4)] \baseUrl mgr ->
        forM_ ["year maybe", "optional number" :: Text] \fn -> do
          let answer args = do
                resp <- evalFunction baseUrl mgr "maybe-synonym" fn
                  (Aeson.object [ "arguments" Aeson..= Aeson.object args ])
                pure ( statusCode' resp
                     , case Aeson.decode (responseBody resp) of
                         Just (SimpleResponse r) -> Map.lookup "value" r.fnResult
                         _ -> Nothing )
          answer [ "y" Aeson..= (2020 :: Int) ] >>= (`shouldBe` (200, Just (FnLitInt 2021)))
          answer [ "y" Aeson..= Aeson.Null ]    >>= (`shouldBe` (200, Just (FnLitInt 0)))
          answer []                             >>= (`shouldBe` (200, Just (FnLitInt 0)))

    -- A synonym for a MAYBE twenty deep is a MAYBE too. The service's wrapper
    -- and the decoder followed a chain for 16 steps, so past that a null for the
    -- input was refused although JSONDECODE accepted one for a field.
    it "reads a synonym for a MAYBE twenty deep as a MAYBE: a value, a null and an omitted one" do
      let chain = Text.unlines $
            [ "DECLARE S" <> tshow k <> " IS AN S" <> tshow (k + 1) | k <- [1 .. 19 :: Int] ]
            <> [ "DECLARE S20 IS A MAYBE NUMBER"
               , ""
               , "@export a number that may be left out, through twenty synonyms"
               , "GIVEN y IS AN S1"
               , "GIVETH A NUMBER"
               , "`deep maybe` y MEANS"
               , "  CONSIDER y"
               , "    WHEN JUST n THEN n PLUS 1"
               , "    WHEN NOTHING THEN 0"
               ]
          tshow = Text.pack . show
      withServiceFromSources "maybe-synonym-chain" [("chain.l4", chain)] \baseUrl mgr -> do
        let answer args = do
              resp <- evalFunction baseUrl mgr "maybe-synonym-chain" "deep maybe"
                (Aeson.object [ "arguments" Aeson..= Aeson.object args ])
              pure ( statusCode' resp
                   , case Aeson.decode (responseBody resp) of
                       Just (SimpleResponse r) -> Map.lookup "value" r.fnResult
                       _ -> Nothing )
        answer [ "y" Aeson..= (2020 :: Int) ] >>= (`shouldBe` (200, Just (FnLitInt 2021)))
        answer [ "y" Aeson..= Aeson.Null ]    >>= (`shouldBe` (200, Just (FnLitInt 0)))
        answer []                             >>= (`shouldBe` (200, Just (FnLitInt 0)))

    -- Three kinds of request go through the generated wrapper and not the direct
    -- path: an input whose value is `{}`, a batch case with a `null`, and an MCP
    -- call with a `null`. The wrapper read the head of an input's type only, so
    -- it took a synonym for a MAYBE as a required input and refused the null as
    -- "missing required parameter" (for `Optional OF NUMBER`, with a parser
    -- error). `plain maybe` is the control that always answered.
    describe "a synonym for a MAYBE, on the wrapper path" do
      let deployId = "maybe-synonym-wrapper"
          withSynonyms = withServiceFromSources deployId [("synonym.l4", synonymParamJL4)]
          pathOf fn = Text.unpack (Text.replace " " "%20" fn)
      forM_ ["year maybe", "optional number", "plain maybe" :: Text] \fn -> describe (Text.unpack fn) do
        it "answers a {} value as NOTHING" do
          withSynonyms \baseUrl mgr -> do
            resp <- evalFunction baseUrl mgr deployId fn
              (Aeson.object [ "arguments" Aeson..= Aeson.object [ "y" Aeson..= Aeson.object [] ] ])
            let value = case Aeson.decode (responseBody resp) of
                  Just (SimpleResponse r) -> Map.lookup "value" r.fnResult
                  _ -> Nothing
            (statusCode' resp, value) `shouldBe` (200, Just (FnLitInt 0))
        it "answers a null, a {} and a left-out input in a batch case as NOTHING" do
          withSynonyms \baseUrl mgr -> do
            req <- buildJsonPost (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/functions/" <> pathOf fn <> "/evaluation/batch")
              (Aeson.object
                [ "outcomes" Aeson..= ([] :: [Text])
                , "cases" Aeson..=
                    [ Aeson.object [ "@id" Aeson..= (1 :: Int), "y" Aeson..= (2020 :: Int) ]
                    , Aeson.object [ "@id" Aeson..= (2 :: Int), "y" Aeson..= Aeson.Null ]
                    , Aeson.object [ "@id" Aeson..= (3 :: Int) ]
                    , Aeson.object [ "@id" Aeson..= (4 :: Int), "y" Aeson..= Aeson.object [] ]
                    ]
                ])
            resp <- httpLbs req mgr
            statusCode' resp `shouldBe` 200
            fmap (map (\c -> (c.outcome, Map.lookup "value" c.attributes)) . (.cases))
                (Aeson.decode (responseBody resp) :: Maybe BatchResponse)
              `shouldBe` Just [ (CaseAnswered, Just (FnLitInt 2021))
                              , (CaseAnswered, Just (FnLitInt 0))
                              , (CaseAnswered, Just (FnLitInt 0))
                              , (CaseAnswered, Just (FnLitInt 0)) ]
        it "answers a null, a {} and a left-out input in an MCP tool call as NOTHING" do
          withSynonyms \baseUrl mgr ->
            forM_ ([ ("2020", Aeson.object [ "y" Aeson..= (2020 :: Int) ], "2021")
                   , ("null", Aeson.object [ "y" Aeson..= Aeson.Null ], "0")
                   , ("{}", Aeson.object [ "y" Aeson..= Aeson.object [] ], "0")
                   , ("left out", Aeson.object [], "0") ] :: [(Text, Aeson.Value, Text)]) \(what, args, expected) -> do
              req <- buildJsonPost (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/.mcp") $ Aeson.object
                [ "jsonrpc" Aeson..= ("2.0" :: Text)
                , "id" Aeson..= (1 :: Int)
                , "method" Aeson..= ("tools/call" :: Text)
                , "params" Aeson..= Aeson.object
                    [ "name" Aeson..= Text.replace " " "-" fn
                    , "arguments" Aeson..= args
                    ]
                ]
              resp <- httpLbs req mgr
              let answered = case mcpToolText (responseBody resp) of
                    Just (isErr, text) -> Just (isErr, ("\"value\":" <> expected) `Text.isInfixOf` text)
                    Nothing -> Nothing
              (what, statusCode' resp, answered) `shouldBe` (what, 200, Just (False, True))

    -- Every kind these examples cover is answered on the wrapper path. The JSON
    -- decoder expands a synonym for a record, an enum or a DATE, which is why
    -- those answer (stop it expanding and only those examples fail); a synonym for
    -- a LIST, a TIME, a DATETIME or a BOOLEAN answers because the wrapper leaves
    -- its name alone. Only a synonym for a MAYBE is expanded in the wrapper
    -- ('Backend.Jl4.maybeSynonymHeads', pinned above).
    -- Each request below has a spare MAYBE input, pad, that is @null@ or @{}@,
    -- which sends it through the wrapper. `plain point x` and `plain deadline
    -- year` write a record and a DATE out: the control.
    describe "a synonym at the head of an input's type, on the wrapper path" do
      let deployId = "wrapper-synonym"
          withSynonyms = withServiceFromSources deployId [("synonym.l4", synonymWrapperJL4)]
          pathOf fn = Text.unpack (Text.replace " " "%20" fn)
          recordInput = ("p" :: Aeson.Key.Key, Aeson.object [ "x" Aeson..= (7 :: Int) ])
          enumInput = ("h" :: Aeson.Key.Key, Aeson.String "Green")
          dateInput = ("d" :: Aeson.Key.Key, Aeson.String "2020-06-15")
          listInput = ("ys" :: Aeson.Key.Key, Aeson.toJSON [7, 8 :: Int])
          timeInput = ("t" :: Aeson.Key.Key, Aeson.String "12:30:00")
          datetimeInput = ("dt" :: Aeson.Key.Key, Aeson.String "2020-06-15T12:30:00Z")
      forM_ ([ ("point x", recordInput, 7), ("plain point x", recordInput, 7)
             , ("hue code", enumInput, 2)
             , ("deadline year", dateInput, 2020), ("plain deadline year", dateInput, 2020)
             , ("first year", listInput, 7)
             , ("clock code", timeInput, 5)
             , ("stamp code", datetimeInput, 6) ]
              :: [(Text, (Aeson.Key.Key, Aeson.Value), Int)]) \(fn, (name, input), expected) -> describe (Text.unpack fn) do
        it "answers a {} for the spare input" do
          withSynonyms \baseUrl mgr -> do
            resp <- evalFunction baseUrl mgr deployId fn
              (Aeson.object [ "arguments" Aeson..= Aeson.object [ name Aeson..= input, "pad" Aeson..= Aeson.object [] ] ])
            let value = case Aeson.decode (responseBody resp) of
                  Just (SimpleResponse r) -> Map.lookup "value" r.fnResult
                  _ -> Nothing
            (statusCode' resp, value) `shouldBe` (200, Just (FnLitInt (fromIntegral expected)))
        it "answers a batch case with a null for the spare input" do
          withSynonyms \baseUrl mgr -> do
            req <- buildJsonPost (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/functions/" <> pathOf fn <> "/evaluation/batch")
              (Aeson.object
                [ "outcomes" Aeson..= ([] :: [Text])
                , "cases" Aeson..=
                    [ Aeson.object [ "@id" Aeson..= (1 :: Int), name Aeson..= input, "pad" Aeson..= Aeson.Null ]
                    , Aeson.object [ "@id" Aeson..= (2 :: Int), name Aeson..= input, "pad" Aeson..= (1 :: Int) ]
                    ]
                ])
            resp <- httpLbs req mgr
            statusCode' resp `shouldBe` 200
            fmap (map (\c -> (c.outcome, Map.lookup "value" c.attributes)) . (.cases))
                (Aeson.decode (responseBody resp) :: Maybe BatchResponse)
              `shouldBe` Just (replicate 2 (CaseAnswered, Just (FnLitInt (fromIntegral expected))))
        it "answers an MCP tool call with a null for the spare input" do
          withSynonyms \baseUrl mgr -> do
            req <- buildJsonPost (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/.mcp") $ Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/call" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "name" Aeson..= Text.replace " " "-" fn
                  , "arguments" Aeson..= Aeson.object [ name Aeson..= input, "pad" Aeson..= Aeson.Null ]
                  ]
              ]
            resp <- httpLbs req mgr
            let answered = case mcpToolText (responseBody resp) of
                  Just (isErr, text) -> Just (isErr, ("\"value\":" <> Text.pack (show expected)) `Text.isInfixOf` text)
                  Nothing -> Nothing
            (statusCode' resp, answered) `shouldBe` (200, Just (False, True))

    -- A MAYBE input followed by another input, on the wrapper path. The wrapper
    -- wrote its input record with a leading comma on each field after the first,
    -- which does not parse after a field whose type is an application
    -- (`MAYBE OF NUMBER`), so a function with such an input before another input
    -- failed with a parser error on every request that takes the wrapper: a `{}`
    -- value, a batch case or an MCP call with a `null`. `syn then number` and
    -- `syn then maybe` take a synonym for a MAYBE first, `plain maybe then
    -- number` a MAYBE NUMBER written out first, and `number then syn` takes the
    -- synonym last: the control.
    describe "a MAYBE input followed by another input, on the wrapper path" do
      let deployId = "wrapper-then-input"
          withFns = withServiceFromSources deployId [("then-input.l4", inputThenInputJL4)]
          valueOf resp = case Aeson.decode (responseBody resp) of
            Just (SimpleResponse r) -> Map.lookup "value" r.fnResult
            _ -> Nothing
      forM_ ["syn then number", "syn then maybe", "plain maybe then number", "number then syn" :: Text] \fn -> describe (Text.unpack fn) do
        it "answers a {} for the MAYBE input" do
          withFns \baseUrl mgr -> do
            resp <- evalFunction baseUrl mgr deployId fn
              (Aeson.object [ "arguments" Aeson..= Aeson.object [ "y" Aeson..= Aeson.object [], "z" Aeson..= (3 :: Int) ] ])
            (statusCode' resp, valueOf resp) `shouldBe` (200, Just (FnLitInt 3))
        it "answers a batch case with a null for the MAYBE input" do
          withFns \baseUrl mgr -> do
            req <- buildJsonPost (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/functions/" <> Text.unpack (Text.replace " " "%20" fn) <> "/evaluation/batch")
              (Aeson.object
                [ "outcomes" Aeson..= ([] :: [Text])
                , "cases" Aeson..=
                    [ Aeson.object [ "@id" Aeson..= (1 :: Int), "y" Aeson..= Aeson.Null, "z" Aeson..= (3 :: Int) ]
                    , Aeson.object [ "@id" Aeson..= (2 :: Int), "y" Aeson..= (2020 :: Int), "z" Aeson..= (3 :: Int) ]
                    ]
                ])
            resp <- httpLbs req mgr
            statusCode' resp `shouldBe` 200
            fmap (map (\c -> (c.outcome, Map.lookup "value" c.attributes)) . (.cases))
                (Aeson.decode (responseBody resp) :: Maybe BatchResponse)
              `shouldBe` Just [ (CaseAnswered, Just (FnLitInt 3)), (CaseAnswered, Just (FnLitInt 2023)) ]
        it "answers an MCP tool call with a null for the MAYBE input" do
          withFns \baseUrl mgr -> do
            req <- buildJsonPost (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/.mcp") $ Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/call" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "name" Aeson..= Text.replace " " "-" fn
                  , "arguments" Aeson..= Aeson.object [ "y" Aeson..= Aeson.Null, "z" Aeson..= (3 :: Int) ]
                  ]
              ]
            resp <- httpLbs req mgr
            let answered = case mcpToolText (responseBody resp) of
                  Just (isErr, text) -> Just (isErr, "\"value\":3" `Text.isInfixOf` text)
                  Nothing -> Nothing
            (statusCode' resp, answered) `shouldBe` (200, Just (False, True))

    -- A synonym for a BOOLEAN answers when the host has no copy of the standard
    -- library in the places this example controls: a bundle's import of the
    -- standard library is served from the one built into the service
    -- (StdlibResolutionSpec). So this passes whatever the host holds, and with
    -- every head expanded too: it pins the answer, and does not tell the rules
    -- apart, and it fails in no state of `Backend/Jl4.hs`. Around its call it drops
    -- JL4_LIBRARY_PATH and puts XDG_DATA_HOME and the working directory in an empty
    -- directory; the path beside the executable, which the service also searches,
    -- it does not touch.
    it "answers a synonym for a BOOLEAN when the host has no library to import" do
      withNoLibraryOnTheHost $
        withServiceFromSources "wrapper-synonym-bool" [("synonym.l4", synonymWrapperJL4)] \baseUrl mgr -> do
          resp <- evalFunction baseUrl mgr "wrapper-synonym-bool" "flag code"
            (Aeson.object [ "arguments" Aeson..= Aeson.object [ "b" Aeson..= True, "pad" Aeson..= Aeson.object [] ] ])
          let value = case Aeson.decode (responseBody resp) of
                Just (SimpleResponse r) -> Map.lookup "value" r.fnResult
                _ -> Nothing
          (statusCode' resp, value) `shouldBe` (200, Just (FnLitInt 1))

    -- The same fault showed on a synonym for a record, an enum and a list: the
    -- service looked for each by the synonym's own name, and answered
    -- "FnObject but expected type is not a known record", "check equality on
    -- types that do not support it" and "FnArray but expected type is not LIST".
    it "reads a synonym for a record, an enum and a list as the type it stands for" do
      withServiceFromSources "kinds-synonym" [("kinds.l4", synonymKindsJL4)] \baseUrl mgr -> do
        let answer fn args = do
              resp <- evalFunction baseUrl mgr "kinds-synonym" fn
                (Aeson.object [ "arguments" Aeson..= Aeson.object args ])
              pure ( statusCode' resp
                   , case Aeson.decode (responseBody resp) of
                       Just (SimpleResponse r) -> Map.lookup "value" r.fnResult
                       _ -> Nothing )
        answer "point x" [ "p" Aeson..= Aeson.object [ "x" Aeson..= (5 :: Int) ] ]
          >>= (`shouldBe` (200, Just (FnLitInt 5)))
        answer "hue code" [ "h" Aeson..= ("Red" :: Text) ] >>= (`shouldBe` (200, Just (FnLitInt 1)))
        answer "hue code" [ "h" Aeson..= ("Green" :: Text) ] >>= (`shouldBe` (200, Just (FnLitInt 2)))
        answer "first year" [ "ys" Aeson..= [2020, 2021 :: Int] ] >>= (`shouldBe` (200, Just (FnLitInt 2020)))

    it "MAYBE parameter is not in the required list of the schema" do
      withServiceFromSources "maybe-schema" [("maybe.l4", maybeParamJL4)] \baseUrl mgr -> do
        -- GET /deployments?functions=full returns deployment with function schemas
        req <- parseRequest (baseUrl <> "/deployments?functions=full")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = Aeson.decode @Aeson.Value (responseBody resp)
        case body of
          Just (Aeson.Array deployments) -> do
            -- Find the with_maybe function's parameters.required list
            -- Response structure: [{metadata: {functions: [{name, parameters: {required: [...]}}]}}]
            let findRequired = do
                  Aeson.Object deploy <- toList deployments
                  Aeson.Object meta <- toList $ Aeson.KeyMap.lookup "metadata" deploy
                  Aeson.Array fns <- toList $ Aeson.KeyMap.lookup "functions" meta
                  Aeson.Object fn <- toList fns
                  guard (Aeson.KeyMap.lookup "name" fn == Just (Aeson.String "with_maybe"))
                  Aeson.Object params <- toList $ Aeson.KeyMap.lookup "parameters" fn
                  Aeson.Array reqArr <- toList $ Aeson.KeyMap.lookup "required" params
                  pure [t | Aeson.String t <- toList reqArr]
            case findRequired of
              (reqList:_) -> do
                reqList `shouldContain` ["label"]
                reqList `shouldNotContain` ["extra"]
              [] -> expectationFailure "Could not find with_maybe function in deployment response"
          other -> expectationFailure ("Expected JSON array of deployments, got: " <> show other)

  describe "answers on the direct and wrapper paths (smucclaw/l4-ide#1003)" do
    -- The wrapper answers JUST (f args). Its JUST used to be dissolved with
    -- every other JUST before anything looked at it, so a NOTHING answer came
    -- back as an error and a one-element list as its element.
    aroundAll (\k -> withServiceFromSources "wire" [("probe.l4", wireProbeJL4)] (curry k)) do
      forM_ wireCases \(caseId, fn, args, expected) ->
        it (Text.unpack (caseId <> " " <> fn <> " " <> Text.Encoding.decodeUtf8 (LBS.toStrict (Aeson.encode args)))) \(baseUrl, mgr) -> do
          resp <- evalFunction baseUrl mgr "wire" (Text.replace " " "%20" fn) (Aeson.object ["arguments" Aeson..= args])
          resp `shouldCarry` expected

      -- A pad of {} takes the wrapper, which reads its inputs with decodeArgs,
      -- and a pad of 1 the direct path, which does not: so the wrapper rows
      -- above test the wrapper. Its trace says so.
      it "a pad of {} takes the wrapper, and a pad of 1 does not" \(baseUrl, mgr) -> do
        let traced pad = do
              req <- buildJsonPost (baseUrl <> "/deployments/wire/functions/twice/evaluation?trace=full")
                (Aeson.object ["arguments" Aeson..= Aeson.object ["n" Aeson..= (5 :: Int), "pad" Aeson..= pad]])
              httpLbs req mgr
        throughWrapper <- traced (Aeson.object [])
        onDirect <- traced (Aeson.Number 1)
        map (Text.isInfixOf "decodeArgs" . Text.Encoding.decodeUtf8 . LBS.toStrict . responseBody) [throughWrapper, onDirect] `shouldBe` [True, False]
        map statusCode' [throughWrapper, onDirect] `shouldBe` [200, 200]

      -- Under trace=full the wrapper's directive is #EVALTRACE rather than #EVAL.
      it "trace=full, wrapper path: cap and single" \(baseUrl, mgr) -> do
        let traced fn = do
              req <- buildJsonPost (baseUrl <> "/deployments/wire/functions/" <> fn <> "/evaluation?trace=full")
                (Aeson.object ["arguments" Aeson..= Aeson.object ["n" Aeson..= (5 :: Int), "pad" Aeson..= Aeson.object []]])
              httpLbs req mgr
        cap <- traced "cap"
        cap `shouldCarry` Answers Aeson.Null
        wireAt cap ["contents", "reasoning"] `shouldSatisfy` \case
          Right (Aeson.Object o) -> not (Aeson.KeyMap.null o)
          _ -> False
        single <- traced "single"
        single `shouldCarry` Answers (Aeson.toJSON [5 :: Int])

      -- A batch case's null is an unknown value, not a missing one, so it takes
      -- the wrapper; and a case that errors comes back with its @error, the
      -- batch still answering 200.
      it "batch, where null takes the wrapper: cap, single and twice" \(baseUrl, mgr) -> do
        let batch fn cases = do
              req <- buildJsonPost (baseUrl <> "/deployments/wire/functions/" <> fn <> "/evaluation/batch")
                (Aeson.object ["outcomes" Aeson..= ([] :: [Text]), "cases" Aeson..= cases])
              httpLbs req mgr
            input :: Int -> [(Aeson.Key, Aeson.Value)] -> Aeson.Value
            input caseId kvs = Aeson.object (("@id" Aeson..= caseId) : ("pad" Aeson..= Aeson.Null) : kvs)
            n :: Int -> [(Aeson.Key, Aeson.Value)]
            n v = ["n" Aeson..= v]
            answers resp = do
              Aeson.Array cs <- either (const Nothing) Just (wireAt resp ["cases"])
              Aeson.Number ignored <- either (const Nothing) Just (wireAt resp ["summary", "casesIgnored"])
              pure ([ Aeson.KeyMap.lookup "value" c | Aeson.Object c <- toList cs ], ignored)
        cap <- batch "cap" [input 1 (n 5), input 2 (n 15)]
        answers cap `shouldBe` Just ([Just Aeson.Null, Just (Aeson.Number 15)], 0)
        single <- batch "single" [input 1 (n 5)]
        answers single `shouldBe` Just ([Just (Aeson.toJSON [5 :: Int])], 0)
        -- Case 1 has no n. It used to come back answered "NOTHING", and then
        -- not at all, counted only in casesIgnored.
        twice <- batch "twice" [input 1 [], input 2 (n 4)]
        answers twice `shouldBe` Just ([Nothing, Just (Aeson.Number 8)], 1)
        caseKeys twice ["@id", "@error"] `shouldBe`
          Just [ [Just (Aeson.Number 1), Just (Aeson.String "Parameter 'n': missing required parameter")]
               , [Just (Aeson.Number 2), Nothing] ]

    -- What an IMPORT under a § heading brings in is in scope in that section
    -- only, so the wrapper has to stand in the rule's own section: there it
    -- reads a type as the rule does, and calls the rule itself, where the last
    -- section of the file imports another of the same name.
    describe "for a rule in a section with an IMPORT of its own" do
      let rules =
            [ ("shapes.l4", Text.unlines
                [ "DECLARE Shape HAS", "  sides IS A NUMBER" ])
            , ("colours.l4", Text.unlines
                [ "DECLARE Shape IS ONE OF Red, Green"
                , "GIVEN n IS A NUMBER", "      pad IS A MAYBE BOOLEAN"
                , "GIVETH A NUMBER"
                , "`twice` n pad MEANS 0"
                ])
            , ("rules.l4", Text.unlines
                [ "§ `Shapes`"
                , "IMPORT shapes"
                , "@export"
                , "GIVEN shape IS A Shape", "      pad IS A MAYBE BOOLEAN"
                , "GIVETH A NUMBER"
                , "`corners` shape pad MEANS shape's sides"
                , "#EVAL 1"
                , "§§ `Counting`"
                , "@export"
                , "GIVEN n IS A NUMBER", "      pad IS A MAYBE BOOLEAN"
                , "GIVETH A NUMBER"
                , "`twice` n pad MEANS n TIMES 2"
                , "§ `Colours`"
                , "IMPORT colours"
                , "`first` MEANS Red"
                , "#EVAL `first`"
                ])
            ]
          -- {} takes the wrapper and TRUE the direct path, as above.
          pads = [("the wrapper", Aeson.object []), ("the direct path", Aeson.Bool True)]
      forM_ pads \(path, pad) -> do
        it ("reads an input of a type the section imports, by " <> path) do
          withServiceFromSources "section-import" rules \baseUrl mgr -> do
            resp <- evalFunction baseUrl mgr "section-import" "corners" $ Aeson.object
              ["arguments" Aeson..= Aeson.object ["shape" Aeson..= Aeson.object ["sides" Aeson..= (4 :: Int)], "pad" Aeson..= pad]]
            resp `shouldCarry` Answers (Aeson.Number 4)
        it ("calls the rule and not another section's import, by " <> path) do
          withServiceFromSources "section-import" rules \baseUrl mgr -> do
            resp <- evalFunction baseUrl mgr "section-import" "twice" $ Aeson.object
              ["arguments" Aeson..= Aeson.object ["n" Aeson..= (4 :: Int), "pad" Aeson..= pad]]
            resp `shouldCarry` Answers (Aeson.Number 8)

    describe "when the wrapper cannot call the function" do
      it "quotes a DATE it could not read, and names a missing one" do
        withServiceFromSources "decline-date" [("labels.l4", declineLabelsJL4)] \baseUrl mgr -> do
          let call d = evalFunction baseUrl mgr "decline-date" "date%20first" $ Aeson.object
                [ "arguments" Aeson..= Aeson.object (("pad" Aeson..= Aeson.object []) : d) ]
          unread <- call ["end date" Aeson..= ("garbage" :: Text)]
          unread `shouldCarry` Refuses "Parameter 'end date': could not read \"garbage\" as a DATE"
          missing <- call []
          missing `shouldCarry` Refuses "Parameter 'end date': missing required parameter"

      it "names the DATE TODATE could not read, not one it could" do
        withServiceFromSources "decline-dates" [("dates.l4", twoDatesJL4)] \baseUrl mgr -> do
          let call one two = evalFunction baseUrl mgr "decline-dates" "later" $ Aeson.object
                [ "arguments" Aeson..= Aeson.object
                    [ "d one" Aeson..= (one :: Text), "d two" Aeson..= (two :: Text), "pad" Aeson..= Aeson.object [] ] ]
          readable <- call "2026/01/31" "2026-02-28"
          readable `shouldCarry` Answers (Aeson.Number 1)
          declined <- call "2026/01/31" "2026-02-30"
          declined `shouldCarry` Refuses "Parameter 'd two': could not read \"2026-02-30\" as a DATE"

      -- A DATE that does not parse is refused before the request is routed
      -- now (review of #779, 2026-11-21), where the wrapper refused it and the
      -- direct path answered it as text. The case comes back with the message
      -- as its @error, where it used to be dropped and only counted.
      it "returns a batch case the wrapper declines with its @error, and counts it" do
        withServiceFromSources "decline-batch" [("labels.l4", declineLabelsJL4)] \baseUrl mgr -> do
          req <- buildJsonPost (baseUrl <> "/deployments/decline-batch/functions/date%20first/evaluation/batch")
            (Aeson.object
              [ "outcomes" Aeson..= ([] :: [Text])
              , "cases" Aeson..=
                  [ Aeson.object ["@id" Aeson..= (1 :: Int), "end date" Aeson..= ("garbage" :: Text), "pad" Aeson..= Aeson.Null]
                  , Aeson.object ["@id" Aeson..= (2 :: Int), "end date" Aeson..= ("2026-01-31" :: Text), "pad" Aeson..= Aeson.Null]
                  ]
              ])
          resp <- httpLbs req mgr
          statusCode' resp `shouldBe` 200
          wireAt resp ["summary", "casesIgnored"] `shouldBe` Right (Aeson.Number 1)
          wireAt resp ["summary", "casesProcessed"] `shouldBe` Right (Aeson.Number 1)
          caseKeys resp ["@id", "@error", "value"] `shouldBe`
            Just [ [ Just (Aeson.Number 1)
                   , Just (Aeson.String "Parameter 'end date': could not read \"garbage\" as a DATE, a string such as \"2026-01-31\"")
                   , Nothing ]
                 , [Just (Aeson.Number 2), Nothing, Just (Aeson.String "2026-01-31")] ]
          -- and a client decoding the body reads the same outcomes
          fmap (map (.outcome) . (.cases)) (Aeson.decode (responseBody resp) :: Maybe BatchResponse)
            `shouldBe` Just [CaseErrored "Parameter 'end date': could not read \"garbage\" as a DATE, a string such as \"2026-01-31\"", CaseAnswered]

      it "names a missing ASSUME as the direct path does" do
        withServiceFromSources "decline-assume" [("labels.l4", declineLabelsJL4)] \baseUrl mgr -> do
          let call rate = evalFunction baseUrl mgr "decline-assume" "plus%20rate" $
                Aeson.object ["arguments" Aeson..= Aeson.object (("n" Aeson..= (1 :: Int)) : rate)]
          wrapped <- call ["rate" Aeson..= Aeson.object []]
          wrapped `shouldCarry` Refuses "ASSUME 'rate': missing required parameter"
          direct <- call []
          direct `shouldCarry` Refuses "ASSUME 'rate': missing required parameter"


  describe "a missing BOOLEAN on the wrapper path (smucclaw/l4-ide#992)" do
    -- A {} anywhere in a request sends it through the generated wrapper,
    -- which read every missing BOOLEAN as FALSE.
    let uncertain = Aeson.object []

    it "stops and names a missing BOOLEAN that the rule reads" do
      withServiceFromSources "w1-read" [("eligible.l4", missingBooleanJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "w1-read" "eligible"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "is resident" Aeson..= True
                , "unused flag" Aeson..= uncertain
                ]
            ])
        assertStopsOn resp "has criminal record (not supplied)"

    it "short-circuits past a missing BOOLEAN that the rule does not read" do
      withServiceFromSources "w1-skip" [("eligible.l4", missingBooleanJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "w1-skip" "eligible"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "is resident" Aeson..= False
                , "unused flag" Aeson..= uncertain
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool False)

    it "uses a BOOLEAN that is supplied" do
      withServiceFromSources "w1-given" [("eligible.l4", missingBooleanJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "w1-given" "eligible"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "is resident" Aeson..= True
                , "has criminal record" Aeson..= False
                , "unused flag" Aeson..= uncertain
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)

    -- This pins the answer, not the wrapper's binding for the ASSUME, and it
    -- passes on main too. The wrapper binds an ASSUME with a LET around the
    -- call, and that LET never reaches the rule's body: the rule reads the
    -- module's own ASSUME, so evaluation stops on it whatever the LET binds
    -- (FALSE on main, the placeholder here). A value supplied for an ASSUME
    -- is ignored on this path for the same reason, on main as well; that is
    -- not fixed here. 'evaluateDirectAST' in Backend/Jl4.hs explains why the
    -- direct path binds ASSUMEs around the inlined body instead.
    it "refuses, naming the rule's own ASSUME, when a BOOLEAN ASSUME is left uncertain" do
      withServiceFromSources "w1-assume" [("eligible.l4", assumeBooleanJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "w1-assume" "eligible"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "is resident" Aeson..= True
                , "has criminal record" Aeson..= uncertain
                ]
            ])
        assertStopsOn resp "has criminal record"
        responseBody resp `shouldNotSatisfy` (BS8.isInfixOf "(not supplied)" . LBS.toStrict)

  describe "an input name that needs backticks but has no space, on the wrapper path" do
    -- The wrapper names its own variables after each input (supplied_<name>,
    -- unwrapped_<name>, converted_<name>) and binds an ASSUME under its own
    -- name. Each must be backticked whenever it is not a plain identifier,
    -- not only when it contains a space: `LET supplied_self-employed =` does
    -- not parse, so every wrapper request to such a rule failed.
    let uncertain = Aeson.object []
        taxDue args = Aeson.object [ "arguments" Aeson..= Aeson.object (("unused flag" Aeson..= uncertain) : args) ]
        income = "net-income" Aeson..= (1000 :: Int)
        filed = "filing-date" Aeson..= ("2025-01-31" :: Text)

    it "answers when the hyphenated BOOLEAN, NUMBER and DATE are supplied" do
      withServiceFromSources "hy-all" [("tax.l4", hyphenatedInputsJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "hy-all" "tax%20due" $
          taxDue ["self-employed" Aeson..= True, income, filed]
        resp `shouldCarry` Answers (Aeson.Number 100)

    it "stops and names a hyphenated BOOLEAN that is left out" do
      withServiceFromSources "hy-bool" [("tax.l4", hyphenatedInputsJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "hy-bool" "tax%20due" $ taxDue [income, filed]
        assertStopsOn resp "self-employed (not supplied)"

    it "names a hyphenated NUMBER that is left out" do
      withServiceFromSources "hy-num" [("tax.l4", hyphenatedInputsJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "hy-num" "tax%20due" $
          taxDue ["self-employed" Aeson..= True, filed]
        resp `shouldCarry` Refuses "Parameter 'net-income': missing required parameter"

    it "stops and names a hyphenated BOOLEAN ASSUME that is left uncertain" do
      withServiceFromSources "hy-assume" [("eligible.l4", hyphenatedAssumeJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "hy-assume" "eligible" $ Aeson.object
          [ "arguments" Aeson..= Aeson.object
              [ "is resident" Aeson..= True, "unused flag" Aeson..= uncertain, "on-record" Aeson..= uncertain ] ]
        assertStopsOn resp "on-record"

    -- `on-motorway` is read by the rule, and the input beside it carries the
    -- {} that sends the request through the wrapper.
    it "answers when a hyphenated BOOLEAN that the rule reads is supplied, true or false" do
      withServiceFromSources "hy-motorway" [("speed.l4", hyphenatedMotorwayJL4)] \baseUrl mgr -> do
        let call onMotorway = evalFunction baseUrl mgr "hy-motorway" "speed%20limit" $ Aeson.object
              [ "arguments" Aeson..= Aeson.object [ "on-motorway" Aeson..= (onMotorway :: Bool), "unused flag" Aeson..= uncertain ] ]
        on <- call True
        on `shouldCarry` Answers (Aeson.Number 70)
        off <- call False
        off `shouldCarry` Answers (Aeson.Number 30)

    it "stops and names a hyphenated BOOLEAN that the rule reads and the request leaves out" do
      withServiceFromSources "hy-motorway-missing" [("speed.l4", hyphenatedMotorwayJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "hy-motorway-missing" "speed%20limit" $ Aeson.object
          [ "arguments" Aeson..= Aeson.object [ "unused flag" Aeson..= uncertain ] ]
        assertStopsOn resp "on-motorway (not supplied)"

  describe "field name sanitization (hyphen remapping)" do
    it "accepts hyphenated field names and hyphenated function name in URL" do
      withServiceFromSources "hyphen-eval" [("spaced.l4", spacedFieldsJL4)] \baseUrl mgr -> do
        -- Use hyphenated function name and field keys (as advertised in schemas)
        resp <- evalFunction baseUrl mgr "hyphen-eval" "check-person"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "first-name" Aeson..= ("Alice" :: Text)
                , "is-a-citizen" Aeson..= True
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)

    it "accepts URL-encoded spaced function name (percent encoding)" do
      withServiceFromSources "urlenc-eval" [("spaced.l4", spacedFieldsJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "urlenc-eval" "check%20person"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "first-name" Aeson..= ("Alice" :: Text)
                , "is-a-citizen" Aeson..= True
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)

    it "accepts plus-encoded spaced function name" do
      withServiceFromSources "plus-eval" [("spaced.l4", spacedFieldsJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "plus-eval" "check+person"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "first-name" Aeson..= ("Alice" :: Text)
                , "is-a-citizen" Aeson..= True
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)

    it "accepts original spaced field names in REST API" do
      withServiceFromSources "space-eval" [("spaced.l4", spacedFieldsJL4)] \baseUrl mgr -> do
        -- Use original spaced keys (backwards compatibility)
        resp <- evalFunction baseUrl mgr "space-eval" "check%20person"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "first name" Aeson..= ("Bob" :: Text)
                , "is a citizen" Aeson..= False
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool False)

    it "returns original spaced field names in OpenAPI schema" do
      withServiceFromSources "openapi-san" [("spaced.l4", spacedFieldsJL4)] \baseUrl mgr -> do
        -- Use /deployments?functions=full to check parameter schemas
        req <- parseRequest (baseUrl <> "/deployments?functions=full")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = responseBody resp
        case Aeson.decode body of
          Just (Aeson.Array deps) -> do
            length deps `shouldSatisfy` (> 0)
            let dep = case toList deps of { (x:_) -> x; [] -> error "empty deployments" }
                mFns = case dep of
                  Aeson.Object o -> case Aeson.KeyMap.lookup "metadata" o of
                    Just (Aeson.Object m) -> Aeson.KeyMap.lookup "functions" m
                    _ -> Nothing
                  _ -> Nothing
            case mFns of
              Just (Aeson.Array fns) -> do
                length fns `shouldSatisfy` (> 0)
                let fn = case toList fns of { (x:_) -> x; [] -> error "empty functions" }
                    mParams = case fn of
                      Aeson.Object o -> Aeson.KeyMap.lookup "parameters" o
                      _ -> Nothing
                    mProps = case mParams of
                      Just (Aeson.Object p) -> Aeson.KeyMap.lookup "properties" p
                      _ -> Nothing
                case mProps of
                  Just (Aeson.Object props) -> do
                    -- Deployments endpoint preserves original L4 names (spaces, not hyphens)
                    Aeson.KeyMap.member "first name" props `shouldBe` True
                    Aeson.KeyMap.member "is a citizen" props `shouldBe` True
                  other ->
                    expectationFailure ("Expected properties object, got: " <> show other)
              other ->
                expectationFailure ("Expected functions array, got: " <> show other)
          other ->
            expectationFailure ("Expected deployments array, got: " <> show other)

  describe "batch evaluation" do
    it "evaluates multiple cases in parallel" do
      withServiceFromSources "batch" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let batchBody = Aeson.object
              [ "outcomes" Aeson..= ([] :: [Text])
              , "cases" Aeson..= map mkBatchCase [1..10 :: Int]
              ]
        req <- buildJsonPost (baseUrl <> "/deployments/batch/functions/compute_qualifies/evaluation/batch") batchBody
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let mBatch = Aeson.decode (responseBody resp) :: Maybe BatchResponse
        case mBatch of
          Nothing -> expectationFailure ("Failed to decode batch response: " <> show (responseBody resp))
          Just batch -> do
            length batch.cases `shouldBe` 10
            batch.summary.casesRead `shouldBe` 10
            batch.summary.casesProcessed `shouldBe` 10
            batch.summary.casesIgnored `shouldBe` 0

    -- specs/as-built/service-wire-format.md states this shape for a case that
    -- refuses; a change to it changes that page. The single request, the
    -- batch case and the MCP tool result carry the same refusal, its reason
    -- as the rule gives it: the reason names an input, and the MCP tool's name
    -- for that input does not replace it.
    it "returns a case that refuses as refused and processed, and every door carries the same refusal" do
      let src = Text.unlines
            [ "@export Whether a person qualifies"
            , "GIVEN `age in years` IS A NUMBER"
            , "GIVETH A BOOLEAN"
            , "qualifies `age in years` MEANS"
            , "  IF `age in years` >= 18 THEN TRUE ELSE REFUSE \"an age in years under 18 is not modelled\""
            ]
          reason = "an age in years under 18 is not modelled"
      withServiceFromSources "refuse-batch" [("refuse.l4", src)] \baseUrl mgr -> do
        req <- buildJsonPost (baseUrl <> "/deployments/refuse-batch/functions/qualifies/evaluation/batch")
          (Aeson.object
            [ "outcomes" Aeson..= ([] :: [Text])
            , "cases" Aeson..=
                [ Aeson.object ["@id" Aeson..= (1 :: Int), "age in years" Aeson..= (10 :: Int)]
                , Aeson.object ["@id" Aeson..= (2 :: Int), "age in years" Aeson..= (20 :: Int)]
                ]
            ])
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        wireAt resp ["summary", "casesIgnored"] `shouldBe` Right (Aeson.Number 0)
        wireAt resp ["summary", "casesProcessed"] `shouldBe` Right (Aeson.Number 2)
        caseKeys resp ["@id", "@error", "@refused", "value"] `shouldBe`
          Just [ [Just (Aeson.Number 1), Nothing, Just (refusalOf reason), Nothing]
               , [Just (Aeson.Number 2), Nothing, Nothing, Just (Aeson.Bool True)] ]
        single <- evalFunction baseUrl mgr "refuse-batch" "qualifies"
          (Aeson.object ["arguments" Aeson..= Aeson.object ["age in years" Aeson..= (10 :: Int)]])
        single `shouldCarry` RefusedWith reason
        mcpReq <- buildJsonPost (baseUrl <> "/deployments/refuse-batch/.mcp") $ Aeson.object
          [ "jsonrpc" Aeson..= ("2.0" :: Text)
          , "id" Aeson..= (1 :: Int)
          , "method" Aeson..= ("tools/call" :: Text)
          , "params" Aeson..= Aeson.object
              [ "name" Aeson..= ("qualifies" :: Text)
              , "arguments" Aeson..= Aeson.object ["age-in-years" Aeson..= (10 :: Int)]
              ]
          ]
        mcp <- httpLbs mcpReq mgr
        let toolResult = fmap (fmap (Aeson.decodeStrict . Text.Encoding.encodeUtf8)) (mcpToolText (responseBody mcp))
        (statusCode' mcp, toolResult) `shouldBe`
          (200, Just (False, Just (Aeson.object ["tag" Aeson..= ("Refused" :: Text), "contents" Aeson..= refusalOf reason])))
        -- the evaluation's body, as the MCP tool result carries it, with no isError
        Aeson.decode (responseBody single) `shouldBe` (snd =<< toolResult :: Maybe Aeson.Value)

    -- A tool call that arrives while its deployment is still compiling, from a
    -- client that asked for tasks, is answered with a task, which evaluates the
    -- call once the deployment is compiled. The task's result is the text the
    -- call answers: for a refusal, the evaluation's body, tagged Refused, its
    -- reason as the rule gives it, and for an answer, the answer's.
    it "answers an MCP tool called as a task, while its deployment compiles, as a call is answered, a refusal among them" do
      let src = Text.unlines
            [ "@export Whether a person qualifies"
            , "GIVEN `age in years` IS A NUMBER"
            , "GIVETH A BOOLEAN"
            , "qualifies `age in years` MEANS"
            , "  IF `age in years` >= 18 THEN TRUE ELSE REFUSE \"an age in years under 18 is not modelled\""
            ]
          reason = "an age in years under 18 is not modelled"
      withCompilingService "refuse-task" [("refuse.l4", src)] \baseUrl mgr compiling compiled -> do
        let request :: Int -> IO (Response LBS.ByteString)
            request age = evalFunction baseUrl mgr "refuse-task" "qualifies"
              (Aeson.object ["arguments" Aeson..= Aeson.object ["age in years" Aeson..= age]])
            asTask :: Int -> IO (Maybe (Bool, Text))
            asTask age = mcpToolAsTask baseUrl mgr "refuse-task" "qualifies" compiling compiled
              (Aeson.object ["age-in-years" Aeson..= age])
        compiled
        refused <- request 10
        refused `shouldCarry` RefusedWith reason
        answered <- request 20
        answered `shouldCarry` Answers (Aeson.Bool True)
        refusedTask <- asTask 10
        answeredTask <- asTask 20
        asJson refusedTask `shouldBe` Just (False, Aeson.decode (responseBody refused))
        asJson answeredTask `shouldBe` Just (False, Aeson.decode (responseBody answered))

  -- The wrapper path evaluates a module with its directives taken out line by
  -- line, and a directive's lines end at the first line that is neither blank
  -- nor indented further than the directive. A BECAUSE of an #ASSERT REFUSED
  -- on a line of its own is indented further (the parser rejects one that is
  -- not), so it is taken out with its directive, and the function answers on
  -- both paths. Both measure indentation in columns, a tab reaching the next
  -- multiple of eight, so they agree on a line indented by a tab as well.
  -- A {} for a MAYBE input takes the wrapper, and a null stays direct.
  describe "a module whose #ASSERT REFUSED has its BECAUSE on a line of its own" do
    it "answers on the direct path and on the wrapper path" do
      let src = Text.unlines
            [ "GIVETH A NUMBER"
            , "`not modelled` MEANS REFUSE \"not modelled\""
            , ""
            , "@export default the fee"
            , "GIVEN y IS A NUMBER"
            , "      pad IS A MAYBE NUMBER"
            , "GIVETH A NUMBER"
            , "fee y pad MEANS"
            , "    IF y AT LEAST 2000 THEN 100 ELSE `not modelled`"
            , ""
            , "#ASSERT REFUSED fee 1999 NOTHING"
            , "  BECAUSE \"not modelled\""
            , ""
            , "#ASSERT fee 2001 NOTHING EQUALS 100"
            ]
          call baseUrl mgr pad = evalFunction baseUrl mgr "because-line" "fee"
            (Aeson.object ["arguments" Aeson..= Aeson.object ["y" Aeson..= (2001 :: Int), "pad" Aeson..= pad]])
      withServiceFromSources "because-line" [("fee.l4", src)] \baseUrl mgr -> do
        direct <- call baseUrl mgr Aeson.Null
        direct `shouldCarry` Answers (Aeson.Number 100)
        wrapped <- call baseUrl mgr (Aeson.object [])
        wrapped `shouldCarry` Answers (Aeson.Number 100)

    it "answers on both paths in a section, for a BECAUSE indented by a tab and by spaces" do
      let src = Text.unlines
            [ "§ `Fees`"
            , "    GIVETH A NUMBER"
            , "    `not modelled` MEANS REFUSE \"not modelled\""
            , ""
            , "    @export default the fee"
            , "    GIVEN y IS A NUMBER"
            , "          pad IS A MAYBE NUMBER"
            , "    GIVETH A NUMBER"
            , "    fee y pad MEANS"
            , "        IF y AT LEAST 2000 THEN 100 ELSE `not modelled`"
            , ""
            , "    #ASSERT REFUSED fee 1999 NOTHING"
            , "\tBECAUSE \"not modelled\""
            , ""
            , "    #ASSERT REFUSED fee 1999 NOTHING"
            , "      BECAUSE \"not modelled\""
            , ""
            , "    #ASSERT fee 2001 NOTHING EQUALS 100"
            ]
          call baseUrl mgr pad = evalFunction baseUrl mgr "because-tab" "fee"
            (Aeson.object ["arguments" Aeson..= Aeson.object ["y" Aeson..= (2001 :: Int), "pad" Aeson..= pad]])
      withServiceFromSources "because-tab" [("fee.l4", src)] \baseUrl mgr -> do
        direct <- call baseUrl mgr Aeson.Null
        direct `shouldCarry` Answers (Aeson.Number 100)
        wrapped <- call baseUrl mgr (Aeson.object [])
        wrapped `shouldCarry` Answers (Aeson.Number 100)

    -- A line the filter keeps must not be read as a directive's continuation
    -- either. Here the section's items stand at column 9, eight spaces in or
    -- two spaces and a tab in, which the parser reads as the same column; the
    -- function after the #ASSERT REFUSED is indented the second way, and the
    -- filter keeps it, so the wrapper path finds the function.
    it "answers on both paths in a section whose items are indented by spaces, and by spaces and a tab" do
      let src = Text.unlines
            [ "§ `Fees`"
            , "        GIVETH A NUMBER"
            , "        `not modelled` MEANS REFUSE \"not modelled\""
            , ""
            , "        #ASSERT REFUSED `not modelled` BECAUSE \"not modelled\""
            , ""
            , "  \t@export default the fee"
            , "  \tGIVEN y IS A NUMBER"
            , "  \t      pad IS A MAYBE NUMBER"
            , "  \tGIVETH A NUMBER"
            , "  \tfee y pad MEANS"
            , "  \t    IF y AT LEAST 2000 THEN 100 ELSE `not modelled`"
            , ""
            , "  \t#ASSERT fee 2001 NOTHING EQUALS 100"
            ]
          call baseUrl mgr pad = evalFunction baseUrl mgr "items-tab" "fee"
            (Aeson.object ["arguments" Aeson..= Aeson.object ["y" Aeson..= (2001 :: Int), "pad" Aeson..= pad]])
      withServiceFromSources "items-tab" [("fee.l4", src)] \baseUrl mgr -> do
        direct <- call baseUrl mgr Aeson.Null
        direct `shouldCarry` Answers (Aeson.Number 100)
        wrapped <- call baseUrl mgr (Aeson.object [])
        wrapped `shouldCarry` Answers (Aeson.Number 100)

    -- The lexer takes every character that Data.Char.isSpace accepts as
    -- whitespace, and a line of whitespace alone carries no token. So a
    -- BECAUSE indented by two of any of them is indented further than the
    -- #ASSERT, and the "\r" that is all a blank line of a CRLF file holds
    -- makes a blank line; the filter reads both so, and both paths answer.
    -- At the margin a "\r" line is indented further than the #ASSERT as
    -- well, so the CRLF case runs in a section too, where only its being
    -- blank keeps it in the directive, and so does a line of each other
    -- whitespace character alone. A section indented by one tab, with a
    -- BECAUSE indented by two, asks that a tab after a tab count to the next
    -- multiple of eight as well.
    let (feeHead, feeTail) =
          ( [ "GIVETH A NUMBER"
            , "`not modelled` MEANS REFUSE \"not modelled\""
            , ""
            , "@export default the fee"
            , "GIVEN y IS A NUMBER"
            , "      pad IS A MAYBE NUMBER"
            , "GIVETH A NUMBER"
            , "fee y pad MEANS"
            , "    IF y AT LEAST 2000 THEN 100 ELSE `not modelled`"
            , ""
            , "#ASSERT REFUSED fee 1999 NOTHING"
            ]
          , [ ""
            , "#ASSERT fee 2001 NOTHING EQUALS 100"
            ] )
        feeModule becauseLines = feeHead <> becauseLines <> feeTail
        -- the same module as a section whose items are indented by
        -- @indent@; the BECAUSE lines are given as they stand
        sectionFeeModule indent becauseLines =
          let indented l = if Text.null l then l else indent <> l
          in "§ `Fees`" : map indented feeHead <> becauseLines <> map indented feeTail
        -- the direct path's outcome, then the wrapper path's
        bothPaths deployId src = withServiceFromSources deployId [("fee.l4", src)] \baseUrl mgr ->
          forM [Aeson.Null, Aeson.object []] \pad -> do
            resp <- evalFunction baseUrl mgr deployId "fee"
              (Aeson.object ["arguments" Aeson..= Aeson.object ["y" Aeson..= (2001 :: Int), "pad" Aeson..= pad]])
            pure (statusCode' resp, wireAt resp ["contents", "result", "value"])
        answersOnBoth = replicate 2 (200, Right (Aeson.Number 100))

    it "answers on both paths for a BECAUSE indented by two of any whitespace character but a newline" do
      let whitespace = [ c | c <- [minBound .. maxBound], isSpace c, c /= '\n' ]
      whitespace `shouldSatisfy` \cs -> all (`elem` cs) ("\t\v\f\r \x00A0\x2003\x3000" :: String)
      outcomes <- forM whitespace \c ->
        (,) c <$> bothPaths ("because-ws-" <> Text.pack (show (fromEnum c)))
          (Text.unlines (feeModule [Text.pack [c, c] <> "BECAUSE \"not modelled\""]))
      [ (c, outcome) | (c, outcome) <- outcomes, outcome /= answersOnBoth ] `shouldBe` []

    it "answers on both paths for a BECAUSE after a blank line, in a file whose lines end in CRLF" do
      outcome <- bothPaths "because-crlf"
        (Text.concat [ l <> "\r\n" | l <- feeModule ["", "  BECAUSE \"not modelled\""] ])
      outcome `shouldBe` answersOnBoth

    it "answers on both paths in a section, for a BECAUSE after a blank line, in a file whose lines end in CRLF" do
      outcome <- bothPaths "because-crlf-section"
        (Text.concat [ l <> "\r\n" | l <- sectionFeeModule "    " ["", "      BECAUSE \"not modelled\""] ])
      outcome `shouldBe` answersOnBoth

    it "answers on both paths in a section, for a BECAUSE after a line of any one whitespace character but a newline" do
      let whitespace = [ c | c <- [minBound .. maxBound], isSpace c, c /= '\n' ]
      outcomes <- forM whitespace \c ->
        (,) c <$> bothPaths ("blank-ws-" <> Text.pack (show (fromEnum c)))
          (Text.unlines (sectionFeeModule "    " [Text.singleton c, "      BECAUSE \"not modelled\""]))
      [ (c, outcome) | (c, outcome) <- outcomes, outcome /= answersOnBoth ] `shouldBe` []

    it "answers on both paths in a section indented by a tab, for a BECAUSE indented by two" do
      outcome <- bothPaths "because-tabs-section"
        (Text.unlines (sectionFeeModule "\t" ["\t\tBECAUSE \"not modelled\""]))
      outcome `shouldBe` answersOnBoth

  -- A directive reads a list answer only so deep, so a REFUSE or a division by
  -- zero at the end of a long list stops it for a short list and not for a
  -- longer one. The direct path, the wrapper and the batch door read an answer
  -- to the same depth, so they give the same verdict on each side of the depth
  -- limit, and an answered list carries the same entries on each.
  describe "answers read to the same depth on every path" do
    let depthSource = Text.unlines
          [ "@export the numbers, then a refusal as one more element"
          , "GIVEN n IS A NUMBER"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A LIST OF NUMBER"
          , "`refusal in the list` n pad MEANS"
          , "  IF n EQUALS 0 THEN LIST (REFUSE \"deep\") ELSE n FOLLOWED BY `refusal in the list` (n MINUS 1) pad"
          , ""
          , "@export the numbers, then a refusal as the rest of the list"
          , "GIVEN n IS A NUMBER"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A LIST OF NUMBER"
          , "`refusal as the rest` n pad MEANS"
          , "  IF n EQUALS 0 THEN REFUSE \"deep\" ELSE n FOLLOWED BY `refusal as the rest` (n MINUS 1) pad"
          , ""
          , "@export the numbers, then a division by zero as one more element"
          , "GIVEN n IS A NUMBER"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A LIST OF NUMBER"
          , "`division in the list` n pad MEANS"
          , "  IF n EQUALS 0 THEN LIST (1 DIVIDED BY 0) ELSE n FOLLOWED BY `division in the list` (n MINUS 1) pad"
          , ""
          , "@export the numbers, then a division by zero as the rest of the list"
          , "GIVEN n IS A NUMBER"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A LIST OF NUMBER"
          , "`division as the rest` n pad MEANS"
          , "  IF n EQUALS 0 THEN (IF 1 DIVIDED BY 0 EQUALS 0 THEN EMPTY ELSE EMPTY) ELSE n FOLLOWED BY `division as the rest` (n MINUS 1) pad"
          , ""
          , "@export the numbers in a MAYBE, then a refusal as one more element"
          , "GIVEN n IS A NUMBER"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH A MAYBE (LIST OF NUMBER)"
          , "`refusal in a MAYBE list` n pad MEANS JUST (`refusal in the list` n pad)"
          , ""
          , "DECLARE Box HAS items IS A LIST OF NUMBER"
          , "DECLARE Outer HAS inner IS A Box"
          , ""
          , "@export the numbers in a record in a record, then a refusal as one more element"
          , "GIVEN n IS A NUMBER"
          , "      pad IS A MAYBE NUMBER"
          , "GIVETH AN Outer"
          , "`refusal in a record in a record` n pad MEANS Outer WITH inner IS (Box WITH items IS `refusal in the list` n pad)"
          ]
        -- each rule, the largest n at which a directive still reaches the end
        -- of the list, what it says there, how many entries the list answered
        -- one past that n carries, and where in the answer the list is. Each
        -- constructor around the list takes a level: the rule's own JUST, so
        -- a list inside it is reached one element sooner, and a record in a
        -- record, so a list in its field is reached two sooner.
        depthRules :: [(Text, Int, WireOutcome, Int, [Aeson.Key])]
        depthRules =
          [ ("refusal in the list", 200, RefusedWith "deep", 202, [])
          , ("refusal as the rest", 201, RefusedWith "deep", 202, [])
          , ("division in the list", 200, Refuses "Division by zero", 202, [])
          , ("division as the rest", 201, Refuses "Division by zero", 202, [])
          , ("refusal in a MAYBE list", 199, RefusedWith "deep", 201, [])
          , ("refusal in a record in a record", 198, RefusedWith "deep", 200, ["Outer", "inner", "Box", "items"])
          ]
        -- a batch case's @error, @refused and value, for a case that stops as
        -- the single request does
        stoppedAs :: WireOutcome -> [Maybe Aeson.Value] -> Bool
        stoppedAs stop keys = case (stop, keys) of
          (RefusedWith reason, [Nothing, Just r, Nothing]) -> r == refusalOf reason
          (Refuses message, [Just (Aeson.String e), Nothing, Nothing]) -> message `Text.isInfixOf` e
          _ -> False
        -- A pad of 1 keeps a request on the direct path and a pad of {} sends
        -- it through the wrapper; in a batch case a null takes the wrapper too.
        pads :: [(String, Aeson.Value)]
        pads = [("direct", Aeson.Number 1), ("wrapper", Aeson.object [])]
        args :: Int -> Aeson.Value -> Aeson.Value
        args n pad = Aeson.object ["n" Aeson..= n, "pad" Aeson..= pad]
        -- the number of entries of the list at a path in an answer
        listEntries :: [Aeson.Key] -> Maybe Aeson.Value -> Maybe Int
        listEntries at answer = case foldl (\mv k -> mv >>= \case Aeson.Object o -> Aeson.KeyMap.lookup k o; _ -> Nothing) answer at of
          Just (Aeson.Array xs) -> Just (length xs)
          _ -> Nothing
    aroundAll (\k -> withServiceFromSources "depth" [("depth.l4", depthSource)] (curry k)) do
      forM_ depthRules \(fn, limit, stop, entries, at) -> do
        let path = Text.replace " " "%20" fn
        forM_ pads \(padName, pad) ->
          it (Text.unpack fn <> ", " <> padName <> ": stops at n = " <> show limit <> " and answers " <> show entries <> " entries at n = " <> show (limit + 1)) \(baseUrl, mgr) -> do
            stopped <- evalFunction baseUrl mgr "depth" path (Aeson.object ["arguments" Aeson..= args limit pad])
            stopped `shouldCarry` stop
            answered <- evalFunction baseUrl mgr "depth" path (Aeson.object ["arguments" Aeson..= args (limit + 1) pad])
            statusCode' answered `shouldBe` 200
            listEntries at (either (const Nothing) Just (wireAt answered ["contents", "result", "value"])) `shouldBe` Just entries

        it (Text.unpack fn <> ", batch: every case stops at n = " <> show limit <> " and answers alike at n = " <> show (limit + 1)) \(baseUrl, mgr) -> do
          let cases = [ Aeson.object ["@id" Aeson..= (i :: Int), "n" Aeson..= n, "pad" Aeson..= pad]
                      | (i, (n, pad)) <- zip [1 ..] [ (n, pad) | n <- [limit, limit + 1]
                                                               , pad <- [Aeson.Number 1, Aeson.Null, Aeson.object []] ] ]
          req <- buildJsonPost (baseUrl <> "/deployments/depth/functions/" <> Text.unpack path <> "/evaluation/batch")
            (Aeson.object ["outcomes" Aeson..= ([] :: [Text]), "cases" Aeson..= cases])
          resp <- httpLbs req mgr
          statusCode' resp `shouldBe` 200
          case caseKeys resp ["@error", "@refused", "value"] of
            Just [s1, s2, s3, a1, a2, a3] -> do
              let valueOf = \case
                    [Nothing, Nothing, v] -> v
                    _ -> Nothing
              map (stoppedAs stop) [s1, s2, s3] `shouldBe` [True, True, True]
              map (listEntries at . valueOf) [a1, a2, a3] `shouldBe` replicate 3 (Just entries)
              a2 `shouldBe` a1
              a3 `shouldBe` a1
            other -> expectationFailure ("Expected six cases, got " <> take 300 (show other))

  -- One @export that cannot be sent no longer refuses its file: the deploy
  -- serves the file's other exports, and names the refused one, with its
  -- reasons, in the job, in the deployment's status and in the 404 that a call
  -- to it gets (Meng, DEADWOOD, 2026-11-24). A deployment in which every
  -- @export is refused still fails, with the reasons.
  describe "an @export that cannot be sent" do
    let eventExport = Text.unlines
          [ "DECLARE Party IS ONE OF alice, bob"
          , "DECLARE Act IS ONE OF ping, pong"
          , ""
          , "@export Who acted"
          , "GIVEN e IS AN EVENT Party Act"
          , "GIVETH A Party"
          , "`who acted` MEANS"
          , "  CONSIDER e"
          , "  WHEN EVENT p a n THEN p"
          ]
        bigExport = Text.unlines
          [ "@export Whether a number is big"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A BOOLEAN"
          , "DECIDE big IF n > 10"
          ]
        -- One file: one export that can be sent, one that cannot.
        mixed = bigExport <> "\n" <> eventExport
        eventReason = "its input `e` is an EVENT"
        -- The refused exports a response names at a path: each name and its reasons.
        refusedAt :: Response LBS.ByteString -> [Aeson.Key] -> [(Text, [Text])]
        refusedAt resp path = either (const []) refusedOf (wireAt resp path)
        refusedOf :: Aeson.Value -> [(Text, [Text])]
        refusedOf = \case
          Aeson.Array xs ->
            [ (n, [r | Aeson.String r <- reasons])
            | Aeson.Object o <- toList xs
            , Just (Aeson.String n) <- [Aeson.KeyMap.lookup "name" o]
            , let reasons = case Aeson.KeyMap.lookup "reasons" o of
                    Just (Aeson.Array a) -> toList a
                    _ -> []
            ]
          _ -> []
        refusedAsEvent :: [(Text, [Text])] -> Bool
        refusedAsEvent = \case
          [("who acted", [reason])] -> eventReason `Text.isInfixOf` reason
          _ -> False
        -- A call to the refused export is not found, and says why.
        callRefused baseUrl mgr deployId = do
          resp <- evalFunction baseUrl mgr deployId "who%20acted"
            (Aeson.object ["arguments" Aeson..= Aeson.object []])
          statusCode' resp `shouldBe` 404
          case wireAt resp ["error"] of
            Right (Aeson.String e) -> do
              e `shouldSatisfy` Text.isInfixOf "Function not found: `who acted` cannot be deployed, because"
              e `shouldSatisfy` Text.isInfixOf eventReason
            other -> expectationFailure ("Expected an error naming the refusal, got " <> show other)
        callBig baseUrl mgr deployId = do
          resp <- evalFunction baseUrl mgr deployId "big"
            (Aeson.object ["arguments" Aeson..= Aeson.object ["n" Aeson..= (11 :: Int)]])
          assertSuccess resp \r ->
            Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)
        -- Each refused entry's fields other than its reasons.
        refusedFields :: Either LBS.ByteString Aeson.Value -> [[(Aeson.Key, Aeson.Value)]]
        refusedFields = \case
          Right (Aeson.Array xs) ->
            [ List.sortOn fst [(k, v) | (k, v) <- Aeson.KeyMap.toList o, k /= "reasons"]
            | Aeson.Object o <- toList xs ]
          _ -> []
        absent :: Either LBS.ByteString Aeson.Value -> Bool
        absent = either (const True) (const False)
        -- The visibility headers a gateway sets for a caller that may see
        -- nothing, or everything but the files.
        hideAll = [("X-Include-Functions", "false"), ("X-Include-Files", "false"), ("X-Include-Evaluate", "false")]
        hideFiles = [("X-Include-Files", "false")]
        getWith mgr hs url = do
          req <- parseRequest url
          httpLbs req { requestHeaders = hs } mgr
        mcpWith baseUrl mgr deployId hs method' params = do
          req <- buildJsonPost (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/.mcp") $ Aeson.object
            [ "jsonrpc" Aeson..= ("2.0" :: Text), "id" Aeson..= (1 :: Int)
            , "method" Aeson..= (method' :: Text), "params" Aeson..= params ]
          httpLbs req { requestHeaders = hs <> requestHeaders req } mgr
        callTool baseUrl mgr deployId hs name args =
          mcpWith baseUrl mgr deployId hs "tools/call" $ Aeson.object
            ["name" Aeson..= (name :: Text), "arguments" Aeson..= Aeson.object args]

    it "deploys the file's other exports, and names the refused one in the job, the status and a call to it" do
      withEmptyService \baseUrl mgr -> do
        resp <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") "refused-one"
          (createZipBundle [("mixed.l4", mixed)])
        statusCode' resp `shouldBe` 202
        (st, err) <- pollUpdate baseUrl mgr "refused-one" resp
        (st, err) `shouldBe` ("applied", Nothing)
        -- the job, read again once it is applied
        job <- case jobOutcome resp of
          Just j -> httpGet mgr (baseUrl <> "/deployments/refused-one/updates/" <> Text.unpack j)
          Nothing -> fail "the deploy named no job"
        refusedAt job ["refusedExports"] `shouldSatisfy` refusedAsEvent
        -- the deployment's status, as a later read returns it
        status <- httpGet mgr (baseUrl <> "/deployments/refused-one")
        wireAt status ["status"] `shouldBe` Right (Aeson.String "ready")
        refusedAt status ["metadata", "refusedExports"] `shouldSatisfy` refusedAsEvent
        refusedFields (wireAt status ["metadata", "refusedExports"])
          `shouldBe` [[("file", Aeson.String "mixed.l4"), ("name", Aeson.String "who acted")]]
        -- and the list of deployments
        list <- httpGet mgr (baseUrl <> "/deployments")
        case Aeson.decode (responseBody list) :: Maybe [Aeson.Value] of
          Just entries ->
            [ refusedOf refused
            | Aeson.Object o <- entries
            , Aeson.KeyMap.lookup "id" o == Just (Aeson.String "refused-one")
            , let refused = case Aeson.KeyMap.lookup "metadata" o of
                    Just (Aeson.Object m) -> Maybe.fromMaybe Aeson.Null (Aeson.KeyMap.lookup "refusedExports" m)
                    _ -> Aeson.Null
            ] `shouldSatisfy` \case [one] -> refusedAsEvent one; _ -> False
          Nothing -> expectationFailure "Failed to decode the list of deployments"
        listed <- httpGet mgr (baseUrl <> "/deployments/refused-one/functions")
        functionNames (responseBody listed) `shouldBe` ["big"]
        callBig baseUrl mgr "refused-one"
        callRefused baseUrl mgr "refused-one"

    -- One export reads the ASSUME itself, and is published with it as an input;
    -- the other reaches it only through a helper, and is refused. The file's
    -- deploy applies, and a call to the refused export is not found.
    it "deploys an @export that reads an ASSUME itself, and refuses one in the same file that reaches it through a helper" do
      let reachMixed = Text.unlines
            [ "ASSUME rate IS A NUMBER"
            , ""
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`scaled` n MEANS n TIMES rate"
            , ""
            , "@export Read it directly"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`direct` n MEANS n PLUS rate"
            , ""
            , "@export Reach it through a helper"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`via` n MEANS `scaled` n"
            ]
          reachReason = "it reaches the ASSUME `rate` through `scaled`"
          refusedAsReach = \case
            [("via", [reason])] -> reachReason `Text.isInfixOf` reason
            _ -> False
      withEmptyService \baseUrl mgr -> do
        resp <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") "reach-mixed"
          (createZipBundle [("reach.l4", reachMixed)])
        statusCode' resp `shouldBe` 202
        pollUpdate baseUrl mgr "reach-mixed" resp `shouldReturn` ("applied", Nothing)
        status <- httpGet mgr (baseUrl <> "/deployments/reach-mixed")
        wireAt status ["status"] `shouldBe` Right (Aeson.String "ready")
        refusedAt status ["metadata", "refusedExports"] `shouldSatisfy` refusedAsReach
        listed <- httpGet mgr (baseUrl <> "/deployments/reach-mixed/functions")
        functionNames (responseBody listed) `shouldBe` ["direct"]
        -- `direct` is served, and `rate` is an input of it
        called <- evalFunction baseUrl mgr "reach-mixed" "direct"
          (Aeson.object ["arguments" Aeson..= Aeson.object ["n" Aeson..= (3 :: Int), "rate" Aeson..= (4 :: Int)]])
        assertSuccess called \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 7)
        -- `via` is not found, and says why
        refused <- evalFunction baseUrl mgr "reach-mixed" "via"
          (Aeson.object ["arguments" Aeson..= Aeson.object ["n" Aeson..= (3 :: Int), "rate" Aeson..= (4 :: Int)]])
        statusCode' refused `shouldBe` 404
        case wireAt refused ["error"] of
          Right (Aeson.String e) -> do
            e `shouldSatisfy` Text.isInfixOf "Function not found: `via` cannot be deployed, because"
            e `shouldSatisfy` Text.isInfixOf reachReason
          other -> expectationFailure ("Expected an error naming the refusal, got " <> show other)

    -- An ASSUME with no written type, read by the exported rule itself, was
    -- published as a required input that a request could not make use of: the
    -- rule stopped with an assumed term whatever was sent. Its export is
    -- refused, and the file's other export is served.
    it "refuses an @export that reads an ASSUME with no written type, and serves the rest of the file" do
      let untyped = Text.unlines
            [ "ASSUME rate"
            , "ASSUME bonus IS A NUMBER"
            , ""
            , "@export Add the rate"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`addRate` n MEANS n PLUS rate"
            , ""
            , "@export Add the bonus"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`addBonus` n MEANS n PLUS bonus"
            ]
          untypedReason = "it reads the ASSUME `rate`, which has no written type"
          refusedAsUntyped = \case
            [("addRate", [reason])] -> untypedReason `Text.isInfixOf` reason
            _ -> False
      withEmptyService \baseUrl mgr -> do
        resp <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") "untyped-assume"
          (createZipBundle [("untyped.l4", untyped)])
        statusCode' resp `shouldBe` 202
        pollUpdate baseUrl mgr "untyped-assume" resp `shouldReturn` ("applied", Nothing)
        status <- httpGet mgr (baseUrl <> "/deployments/untyped-assume")
        refusedAt status ["metadata", "refusedExports"] `shouldSatisfy` refusedAsUntyped
        listed <- httpGet mgr (baseUrl <> "/deployments/untyped-assume/functions")
        functionNames (responseBody listed) `shouldBe` ["addBonus"]
        called <- evalFunction baseUrl mgr "untyped-assume" "addBonus"
          (Aeson.object ["arguments" Aeson..= Aeson.object ["n" Aeson..= (3 :: Int), "bonus" Aeson..= (4 :: Int)]])
        assertSuccess called \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 7)
        refused <- evalFunction baseUrl mgr "untyped-assume" "addRate"
          (Aeson.object ["arguments" Aeson..= Aeson.object ["n" Aeson..= (3 :: Int), "rate" Aeson..= (4 :: Int)]])
        statusCode' refused `shouldBe` 404

    it "answers an MCP call to the refused export with why, and names it under the tool list's _meta" do
      withServiceFromSources "refused-mcp" [("mixed.l4", mixed)] \baseUrl mgr -> do
        let rpc method' params = do
              req <- buildJsonPost (baseUrl <> "/deployments/refused-mcp/.mcp") $ Aeson.object
                [ "jsonrpc" Aeson..= ("2.0" :: Text), "id" Aeson..= (1 :: Int)
                , "method" Aeson..= (method' :: Text), "params" Aeson..= params ]
              httpLbs req mgr
        called <- rpc "tools/call" $ Aeson.object
          ["name" Aeson..= ("who-acted" :: Text), "arguments" Aeson..= Aeson.object []]
        case wireAt called ["error", "message"] of
          Right (Aeson.String m) -> do
            m `shouldSatisfy` Text.isInfixOf "Unknown tool: who-acted: `who acted` cannot be deployed, because"
            m `shouldSatisfy` Text.isInfixOf eventReason
          other -> expectationFailure ("Expected an error naming the refusal, got " <> show other)
        -- a name that is no export at all is still just unknown
        unknown <- rpc "tools/call" $ Aeson.object
          ["name" Aeson..= ("no-such-rule" :: Text), "arguments" Aeson..= Aeson.object []]
        wireAt unknown ["error", "message"] `shouldBe` Right (Aeson.String "Unknown tool: no-such-rule")
        listed <- rpc "tools/list" (Aeson.object [])
        refusedAt listed ["result", "_meta", "l4/refusedExports"] `shouldSatisfy` refusedAsEvent
        case wireAt listed ["result", "tools"] of
          Right (Aeson.Array tools) ->
            [n | Aeson.Object t <- toList tools, Just (Aeson.String n) <- [Aeson.KeyMap.lookup "name" t]]
              `shouldSatisfy` notElem "who-acted"
          other -> expectationFailure ("Expected a tool list, got " <> show other)

    -- The refused exports name rules and quote their inputs, so they follow
    -- the visibility headers as the functions and files do.
    it "names no refused export to a caller that may not see functions, and no file to one that may not see files: status, list, job and a repeated POST" do
      withEmptyService \baseUrl mgr -> do
        let bundle = createZipBundle [("mixed.l4", mixed)]
        resp <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") "refused-vis" bundle
        pollUpdate baseUrl mgr "refused-vis" resp `shouldReturn` ("applied", Nothing)
        jobUrl <- case jobOutcome resp of
          Just j -> pure (baseUrl <> "/deployments/refused-vis/updates/" <> Text.unpack j)
          Nothing -> fail "the deploy named no job"
        let statusUrl = baseUrl <> "/deployments/refused-vis"
            listed hs = do
              list <- getWith mgr hs (baseUrl <> "/deployments")
              pure [ Aeson.KeyMap.lookup "refusedExports" m
                   | Just entries <- [Aeson.decode (responseBody list) :: Maybe [Aeson.Value]]
                   , Aeson.Object o <- entries
                   , Aeson.KeyMap.lookup "id" o == Just (Aeson.String "refused-vis")
                   , Just (Aeson.Object m) <- [Aeson.KeyMap.lookup "metadata" o] ]
        -- nothing visible: no names anywhere
        hidden <- getWith mgr hideAll statusUrl
        wireAt hidden ["metadata", "refusedExports"] `shouldSatisfy` absent
        BS8.unpack (LBS.toStrict (responseBody hidden)) `shouldNotContain` "who acted"
        listed hideAll `shouldReturn` [Nothing]
        hiddenJob <- getWith mgr hideAll jobUrl
        wireAt hiddenJob ["refusedExports"] `shouldSatisfy` absent
        again <- (`httpLbs` mgr) =<< (\r -> r { requestHeaders = hideAll <> requestHeaders r })
          <$> buildMultipartRequest (baseUrl <> "/deployments") "refused-vis" bundle
        wireAt again ["status"] `shouldBe` Right (Aeson.String "ready")
        wireAt again ["metadata", "refusedExports"] `shouldSatisfy` absent
        BS8.unpack (LBS.toStrict (responseBody again)) `shouldNotContain` "who acted"
        -- functions visible, files not: the names, without their files
        let nameOnly = [[("name", Aeson.String "who acted")]]
        noFiles <- getWith mgr hideFiles statusUrl
        refusedFields (wireAt noFiles ["metadata", "refusedExports"]) `shouldBe` nameOnly
        refusedAt noFiles ["metadata", "refusedExports"] `shouldSatisfy` refusedAsEvent
        map (refusedFields . maybe (Left "") Right) <$> listed hideFiles `shouldReturn` [nameOnly]
        noFilesJob <- getWith mgr hideFiles jobUrl
        refusedFields (wireAt noFilesJob ["refusedExports"]) `shouldBe` nameOnly

    it "names no refused export under MCP's tools/list, and gives no reason for a call, to a caller that may not see functions" do
      withServiceFromSources "refused-mcp-vis" [("mixed.l4", mixed)] \baseUrl mgr -> do
        let rpc hs = mcpWith baseUrl mgr "refused-mcp-vis" hs
        hidden <- rpc hideAll "tools/list" (Aeson.object [])
        wireAt hidden ["result", "_meta"] `shouldSatisfy` absent
        BS8.unpack (LBS.toStrict (responseBody hidden)) `shouldNotContain` "who acted"
        called <- callTool baseUrl mgr "refused-mcp-vis" hideAll "who-acted" []
        wireAt called ["error", "message"] `shouldBe` Right (Aeson.String "Unknown tool: who-acted")
        -- functions visible, files not: named, without the file
        noFiles <- rpc hideFiles "tools/list" (Aeson.object [])
        map (filter ((/= "deployment") . fst)) (refusedFields (wireAt noFiles ["result", "_meta", "l4/refusedExports"]))
          `shouldBe` [[("name", Aeson.String "who acted")]]
        withFiles <- rpc [] "tools/list" (Aeson.object [])
        map (lookup "file") (refusedFields (wireAt withFiles ["result", "_meta", "l4/refusedExports"]))
          `shouldBe` [Just (Aeson.String "mixed.l4")]

    it "gives no reason in a REST call's 404 to a caller that may not see functions" do
      withServiceFromSources "refused-rest-vis" [("mixed.l4", mixed)] \baseUrl mgr -> do
        req <- buildJsonPost (baseUrl <> "/deployments/refused-rest-vis/functions/who%20acted/evaluation")
          (Aeson.object ["arguments" Aeson..= Aeson.object []])
        resp <- httpLbs req { requestHeaders = hideAll <> requestHeaders req } mgr
        statusCode' resp `shouldBe` 404
        wireAt resp ["error"] `shouldBe` Right (Aeson.String "Function not found")

    -- Two files may export the same name, and the export check may refuse
    -- one and not the other. The name is served, by the export it does not
    -- refuse, and the refused entry says so, with its file.
    it "marks a refused export whose name another file's export serves, and serves the call" do
      let numberWho = "@export Who acted\nGIVEN p IS A NUMBER\nGIVETH A NUMBER\n`who acted` MEANS p\n"
      withServiceFromSources "refused-shared-name" [("a.l4", numberWho), ("b.l4", eventExport)] \baseUrl mgr -> do
        status <- httpGet mgr (baseUrl <> "/deployments/refused-shared-name")
        refusedFields (wireAt status ["metadata", "refusedExports"])
          `shouldBe` [[("file", Aeson.String "b.l4"), ("name", Aeson.String "who acted"), ("nameServed", Aeson.Bool True)]]
        listed <- httpGet mgr (baseUrl <> "/deployments/refused-shared-name/functions")
        functionNames (responseBody listed) `shouldBe` ["who acted"]
        resp <- evalFunction baseUrl mgr "refused-shared-name" "who%20acted"
          (Aeson.object ["arguments" Aeson..= Aeson.object ["p" Aeson..= (3 :: Int)]])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 3)
        tools <- mcpWith baseUrl mgr "refused-shared-name" [] "tools/list" (Aeson.object [])
        map (lookup "nameServed") (refusedFields (wireAt tools ["result", "_meta", "l4/refusedExports"]))
          `shouldBe` [Just (Aeson.Bool True)]
        called <- callTool baseUrl mgr "refused-shared-name" [] "who-acted" ["p" Aeson..= (3 :: Int)]
        wireAt called ["error"] `shouldSatisfy` absent

    -- One file may export two names that a call addresses the same way; the
    -- check refuses one, and the other serves the name.
    it "marks a refused export whose name an export of the same file serves once sanitized" do
      let hyphenWho = "@export Who acted, hyphenated\nGIVEN p IS A NUMBER\nGIVETH A NUMBER\n`who-acted` MEANS p\n"
      withServiceFromSources "refused-same-file" [("both.l4", hyphenWho <> "\n" <> eventExport)] \baseUrl mgr -> do
        status <- httpGet mgr (baseUrl <> "/deployments/refused-same-file")
        refusedFields (wireAt status ["metadata", "refusedExports"])
          `shouldBe` [[("file", Aeson.String "both.l4"), ("name", Aeson.String "who acted"), ("nameServed", Aeson.Bool True)]]
        resp <- evalFunction baseUrl mgr "refused-same-file" "who%20acted"
          (Aeson.object ["arguments" Aeson..= Aeson.object ["p" Aeson..= (3 :: Int)]])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 3)

    -- Under --lazy-load the tool list is read from the metadata cache that
    -- the service which last compiled the deployment wrote. One written
    -- before the export check lists an export this build refuses; a call to
    -- it compiles the deployment, and then says why it is not there.
    it "says why, when a call to a function a stale cache lists finds it refused once compiled" do
      let staleCache meta = meta
            { metaFunctions = meta.metaFunctions <> [fs { fsName = "who acted" } | fs <- take 1 meta.metaFunctions]
            , metaRefusedExports = []
            }
      withPendingCachedService "refused-stale-cache" [("mixed.l4", mixed)] staleCache \baseUrl mgr -> do
        tools <- mcpWith baseUrl mgr "refused-stale-cache" [] "tools/list" (Aeson.object [])
        case wireAt tools ["result", "tools"] of
          Right (Aeson.Array ts) ->
            [n | Aeson.Object t <- toList ts, Just (Aeson.String n) <- [Aeson.KeyMap.lookup "name" t]]
              `shouldSatisfy` elem "who-acted"
          other -> expectationFailure ("Expected a tool list, got " <> show other)
        let untilCompiled (n :: Int) = do
              called <- callTool baseUrl mgr "refused-stale-cache" [] "who-acted" []
              if n > 0 && BS8.isInfixOf "compiling" (LBS.toStrict (responseBody called))
                then threadDelay 500_000 >> untilCompiled (n - 1)
                else pure called
        called <- untilCompiled 120
        case wireAt called ["error", "message"] of
          Right (Aeson.String m) -> do
            m `shouldSatisfy` Text.isInfixOf "Function not found: `who acted` cannot be deployed, because"
            m `shouldSatisfy` Text.isInfixOf eventReason
          other -> expectationFailure ("Expected an error naming the refusal, got " <> show other)
        callRefused baseUrl mgr "refused-stale-cache"

    it "still refuses a deployment in which every @export is refused, with the reasons" do
      withEmptyService \baseUrl mgr -> do
        resp <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") "refused-all"
          (createZipBundle [("event.l4", eventExport), ("plain.l4", "DECIDE nothing IS 1\n")])
        statusCode' resp `shouldBe` 202
        (st, err) <- pollUpdate baseUrl mgr "refused-all" resp
        st `shouldBe` "rejected"
        err `shouldSatisfy` maybe False (Text.isInfixOf eventReason)
        gone <- httpGet mgr (baseUrl <> "/deployments/refused-all")
        statusCode' gone `shouldBe` 404

    it "names a live rule that a redeploy now refuses as removed because it is refused" do
      withEmptyService \baseUrl mgr -> do
        first <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") "refused-put"
          (createZipBundle [("rules.l4", bigExport <> "\n@export Who acted\nGIVEN p IS A NUMBER\nGIVETH A NUMBER\n`who acted` MEANS p\n")])
        pollUpdate baseUrl mgr "refused-put" first `shouldReturn` ("applied", Nothing)
        put <- (`httpLbs` mgr) =<< buildMultipartMethod "PUT" (baseUrl <> "/deployments/refused-put") Nothing
          (createZipBundle [("rules.l4", mixed)])
        (st, err) <- pollUpdate baseUrl mgr "refused-put" put
        st `shouldBe` "rejected"
        err `shouldSatisfy` maybe False (Text.isInfixOf "rule who acted removed: `who acted` cannot be deployed, because")
        err `shouldSatisfy` maybe False (Text.isInfixOf eventReason)

    it "loads a stored deployment that has a refused export with its other exports after a restart" do
      -- A store an older service wrote, before the export check refused
      -- anything, holds such a file; the restart used to register it as failed.
      withServicesRestarted [("refused-restart", [("qualifies.l4", qualifiesJL4), ("mixed.l4", mixed)])] (const (pure ())) \logLines baseUrl mgr -> do
        assertRecompiled "refused-restart" logLines
        status <- httpGet mgr (baseUrl <> "/deployments/refused-restart")
        wireAt status ["status"] `shouldBe` Right (Aeson.String "ready")
        refusedAt status ["metadata", "refusedExports"] `shouldSatisfy` refusedAsEvent
        listed <- httpGet mgr (baseUrl <> "/deployments/refused-restart/functions")
        functionNames (responseBody listed) `shouldBe` ["big", "compute_qualifies"]
        resp <- evalFunction baseUrl mgr "refused-restart" "compute_qualifies" allTrueArgs
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)
        callBig baseUrl mgr "refused-restart"
        callRefused baseUrl mgr "refused-restart"

  describe "control plane (HTTP multipart)" do
    it "deploys a bundle and reaches ready state" do
      withEmptyService \baseUrl mgr -> do
        let zipBytes = createZipBundle [("qualifies.l4", qualifiesJL4)]
        postReq <- buildMultipartRequest (baseUrl <> "/deployments") "http-deploy" zipBytes
        postResp <- httpLbs postReq mgr
        statusCode' postResp `shouldBe` 202
        let mStatus = Aeson.decode (responseBody postResp) :: Maybe DeploymentStatusResponse
        case mStatus of
          Nothing -> expectationFailure "Failed to decode deployment response"
          Just status -> do
            status.dsId `shouldBe` "http-deploy"
            status.dsStatus `shouldBe` "compiling"

        pollUntilReady baseUrl mgr "http-deploy" 60

    it "accepts a zip entry in a sub-folder" do
      withEmptyService \baseUrl mgr -> do
        let zipBytes = createZipBundle [("rules/qualifies.l4", qualifiesJL4)]
        postReq <- buildMultipartRequest (baseUrl <> "/deployments") "nested-entry" zipBytes
        postResp <- httpLbs postReq mgr
        statusCode' postResp `shouldBe` 202
        pollUntilReady baseUrl mgr "nested-entry" 60

    it "refuses a zip entry whose path is not relative, and writes nothing" do
      tmp <- getCanonicalTemporaryDirectory
      dir <- createTempDirectory tmp "jl4-service-zip-entry-spec"
      (withEmptyService \baseUrl mgr -> do
          let absolute = dir </> "outside.l4"
          forM_ [absolute, "\\rooted.l4", "C:/drive.l4", "a/../../up.l4"] \name -> do
            postReq <- buildMultipartRequest (baseUrl <> "/deployments") "bad-entry"
              (createZipBundle [(name, qualifiesJL4)])
            postResp <- httpLbs postReq mgr
            statusCode' postResp `shouldBe` 400
          doesFileExist absolute `shouldReturn` False)
        `finally` removePathForcibly dir

    it "lists deployments" do
      withEmptyService \baseUrl mgr -> do
        let zipBytes = createZipBundle [("qualifies.l4", qualifiesJL4)]
        req1 <- buildMultipartRequest (baseUrl <> "/deployments") "list-a" zipBytes
        _ <- httpLbs req1 mgr
        req2 <- buildMultipartRequest (baseUrl <> "/deployments") "list-b" zipBytes
        _ <- httpLbs req2 mgr
        pollUntilReady baseUrl mgr "list-a" 60
        pollUntilReady baseUrl mgr "list-b" 60

        listReq <- parseRequest (baseUrl <> "/deployments")
        listResp <- httpLbs listReq mgr
        statusCode' listResp `shouldBe` 200
        let mList = Aeson.decode (responseBody listResp) :: Maybe [DeploymentStatusResponse]
        case mList of
          Nothing -> expectationFailure "Failed to decode deployment list"
          Just deploys -> do
            length deploys `shouldSatisfy` (>= 2)
            map (.dsId) deploys `shouldContain` ["list-a"]
            map (.dsId) deploys `shouldContain` ["list-b"]

    -- The content-hash shortcut is keyed on the id too. Keyed on content
    -- alone, a POST for "beta" whose bytes equalled "alpha"'s answered with
    -- alpha's id and metadata, and created nothing.
    it "skips recompiling identical sources only under the same id" do
      withEmptyService \baseUrl mgr -> do
        let zipBytes = createZipBundle [("qualifies.l4", qualifiesJL4)]
            postAs did = do
              req <- buildMultipartRequest (baseUrl <> "/deployments") did zipBytes
              resp <- httpLbs req mgr
              statusCode' resp `shouldBe` 202
              case Aeson.decode (responseBody resp) :: Maybe DeploymentStatusResponse of
                Just s -> pure s
                Nothing -> fail ("Failed to decode deployment response: " <> show (responseBody resp))
        _ <- postAs "alpha"
        pollUntilReady baseUrl mgr "alpha" 60

        beta <- postAs "beta"
        beta.dsId `shouldBe` "beta"
        pollUntilReady baseUrl mgr "beta" 60
        getReq <- parseRequest (baseUrl <> "/deployments/beta")
        getResp <- httpLbs getReq mgr
        statusCode' getResp `shouldBe` 200

        again <- postAs "beta"
        (again.dsId, again.dsStatus, again.dsUpdateId) `shouldBe` ("beta", "ready", Nothing)

    it "deletes a deployment" do
      withEmptyService \baseUrl mgr -> do
        let zipBytes = createZipBundle [("qualifies.l4", qualifiesJL4)]
        postReq <- buildMultipartRequest (baseUrl <> "/deployments") "to-delete" zipBytes
        _ <- httpLbs postReq mgr
        pollUntilReady baseUrl mgr "to-delete" 60

        deleteReq <- parseRequest (baseUrl <> "/deployments/to-delete")
        let deleteReq' = deleteReq { method = "DELETE" }
        deleteResp <- httpLbs deleteReq' mgr
        statusCode' deleteResp `shouldBe` 204

        getReq <- parseRequest (baseUrl <> "/deployments/to-delete")
        getResp <- httpLbs getReq mgr
        statusCode' getResp `shouldBe` 404

    it "stamps the deployment version and bumps RUNNING on redeploy" do
      withEmptyService \baseUrl mgr -> do
        let major = Text.pack (show Version.serviceMajor)
            -- Read deploymentVersion off GET /deployments/{id}?functions=full.
            getVersion did = do
              req <- parseRequest
                (baseUrl <> "/deployments/" <> did <> "?functions=full")
              resp <- httpLbs req mgr
              statusCode' resp `shouldBe` 200
              case Aeson.decode (responseBody resp) :: Maybe DeploymentStatusResponse of
                Just s | Just m <- s.dsMetadata -> pure m.metaDeploymentVersion
                _ -> expectationFailure "no metadata" >> pure ""

        -- First deploy → {major}.0.0
        postReq <- buildMultipartRequest (baseUrl <> "/deployments") "ver-test"
          (createZipBundle [("qualifies.l4", qualifiesJL4)])
        _ <- httpLbs postReq mgr
        pollUntilReady baseUrl mgr "ver-test" 60
        getVersion "ver-test" `shouldReturn` (major <> ".0.0")

        -- Redeploy the same id with different (compatible) source → RUNNING
        -- bumps, BREAKING unchanged → {major}.0.1. The old version is already
        -- "ready", so poll the version itself rather than readiness (which
        -- would return immediately on the stale deployment).
        let awaitVersion expected n = do
              v <- getVersion "ver-test"
              if v == expected || n <= (0 :: Int)
                then v `shouldBe` expected
                else threadDelay 200_000 >> awaitVersion expected (n - 1)
        reReq <- buildMultipartRequest (baseUrl <> "/deployments") "ver-test"
          (createZipBundle [("qualifies.l4", qualifiesJL4 <> "\n-- v2\n")])
        _ <- httpLbs reReq mgr
        awaitVersion (major <> ".0.1") 50

  describe "query-plan" do
    it "returns a query plan with no bindings" do
      withServiceFromSources "qp-empty" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- queryPlan' baseUrl mgr "qp-empty" "compute_qualifies"
          (Aeson.object ["arguments" Aeson..= Aeson.object []])
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "determined" body `shouldBe` Just Aeson.Null
        lookupArrayLength "stillNeeded" body `shouldSatisfy` maybe False (> 0)
        lookupArrayLength "asks" body `shouldSatisfy` maybe False (> 0)

    it "determines True when all args are true" do
      withServiceFromSources "qp-all-true" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- queryPlan' baseUrl mgr "qp-all-true" "compute_qualifies"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= True
                , "eats" Aeson..= True
                , "drinks" Aeson..= True
                ]
            ])
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "determined" body `shouldBe` Just (Aeson.Bool True)
        lookupArrayLength "stillNeeded" body `shouldBe` Just 0

    it "determines False when one arg is false" do
      withServiceFromSources "qp-one-false" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- queryPlan' baseUrl mgr "qp-one-false" "compute_qualifies"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= False
                ]
            ])
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "determined" body `shouldBe` Just (Aeson.Bool False)

    it "is undetermined with partial true bindings" do
      withServiceFromSources "qp-partial" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- queryPlan' baseUrl mgr "qp-partial" "compute_qualifies"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= True
                , "eats" Aeson..= True
                ]
            ])
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "determined" body `shouldBe` Just Aeson.Null
        lookupArrayLength "stillNeeded" body `shouldSatisfy` maybe False (> 0)

    it "caches the query plan across requests" do
      withServiceFromSources "qp-cache" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        -- First request builds the cache
        resp1 <- queryPlan' baseUrl mgr "qp-cache" "compute_qualifies"
          (Aeson.object ["arguments" Aeson..= Aeson.object []])
        statusCode' resp1 `shouldBe` 200

        -- Second request should use the cached version
        resp2 <- queryPlan' baseUrl mgr "qp-cache" "compute_qualifies"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= True
                , "eats" Aeson..= True
                , "drinks" Aeson..= True
                ]
            ])
        statusCode' resp2 `shouldBe` 200
        let body = decodeObject (responseBody resp2)
        lookupKey "determined" body `shouldBe` Just (Aeson.Bool True)

    it "is held to --eval-timeout, and says so when it runs out" do
      -- A timeout of zero is over before the plan is computed. A plan left to
      -- be computed while the response was sent was under no limit of ours,
      -- and one that took too long lost its connection without a reason.
      withServicesRestartedOpts testOptions {evalTimeout = 0}
        [("qp-timeout", [("qualifies.l4", qualifiesJL4)])] (const (pure ())) \_ baseUrl mgr -> do
          status <- deploymentStatus baseUrl mgr "qp-timeout"
          fmap (.dsStatus) status `shouldBe` Just "ready"
          resp <- queryPlan' baseUrl mgr "qp-timeout" "compute_qualifies"
            (Aeson.object ["arguments" Aeson..= Aeson.object []])
          statusCode' resp `shouldBe` 500
          lookupKey "error" (decodeObject (responseBody resp))
            `shouldBe` Just (Aeson.String "Query plan timed out")

    it "is not held to the memory limit of an evaluation or a tool call before it on the same connection" do
      -- The limit is the thread's, and Warp serves a kept-alive connection's
      -- requests on one thread. Left on after an evaluation or an MCP tool
      -- call that answered, what was left of it ran down over the requests
      -- that followed, and the one that used it up lost its connection with
      -- no answer. The client here does not retry such a request on a new
      -- connection, as the default manager does, which hid it.
      withServicesRestartedOpts testOptions {maxEvalMemoryMb = 1}
        [("qp-after-limit", [("qualifies.l4", qualifiesJL4)])] (const (pure ())) \_ baseUrl _ -> do
          mgr <- newManager defaultManagerSettings {managerRetryableException = const False}
          let inputs = Aeson.object [ "walks" Aeson..= True, "eats" Aeson..= True, "drinks" Aeson..= True ]
              allTrue = Aeson.object [ "arguments" Aeson..= inputs ]
              plans = forM [1 .. 100 :: Int] \_ ->
                statusCode' <$> queryPlan' baseUrl mgr "qp-after-limit" "compute_qualifies" allTrue
          evaluated <- evalFunction baseUrl mgr "qp-after-limit" "compute_qualifies" allTrue
          statusCode' evaluated `shouldBe` 200
          afterEvaluation <- plans
          afterEvaluation `shouldBe` replicate 100 200
          called <- mcpRpc baseUrl mgr "qp-after-limit" "tools/call" $ Aeson.object
            [ "name" Aeson..= ("compute_qualifies" :: Text), "arguments" Aeson..= inputs ]
          fmap fst (mcpPayloadText =<< called) `shouldBe` Just False
          afterToolCall <- plans
          afterToolCall `shouldBe` replicate 100 200

    it "returns 404 for unknown function" do
      withServiceFromSources "qp-404" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- queryPlan' baseUrl mgr "qp-404" "no_such_fn"
          (Aeson.object ["arguments" Aeson..= Aeson.object []])
        statusCode' resp `shouldBe` 404

    -- A rule that may refuse to answer is not planned. The service answers 400
    -- with the one value core gives for such a rule, which names the rule and
    -- every reason it may refuse with, read from the rule as written and from
    -- the definitions it calls, here in a file it imports.
    describe "a rule that may refuse" do
      let noArguments = Aeson.object ["arguments" Aeson..= Aeson.object []]
          sources = [("helper.l4", mayRefuseHelperJL4), ("main.l4", mayRefuseMainJL4)]
      it "is declined with a 400, also with an answer for every input, and a rule beside it is planned" do
        withServiceFromSources "qp-may-refuse" sources \baseUrl mgr -> do
          declined <- queryPlan' baseUrl mgr "qp-may-refuse" "covered" noArguments
          statusCode' declined `shouldBe` 400
          Aeson.decode (responseBody declined) `shouldBe` Just (Aeson.object
            [ "error" Aeson..= ("No query plan for covered: it may refuse to answer, with the reason \"insurance is not modelled\"." :: Text)
            , "kind" Aeson..= ("declined" :: Text)
            , "rule" Aeson..= ("covered" :: Text)
            , "reasons" Aeson..= (["insurance is not modelled"] :: [Text])
            ])
          answered <- queryPlan' baseUrl mgr "qp-may-refuse" "covered"
            (Aeson.object ["arguments" Aeson..= Aeson.object ["adult" Aeson..= False, "applicant" Aeson..= True]])
          statusCode' answered `shouldBe` 400
          responseBody answered `shouldBe` responseBody declined
          planned <- queryPlan' baseUrl mgr "qp-may-refuse" "planned" noArguments
          statusCode' planned `shouldBe` 200
          lookupKey "determined" (decodeObject (responseBody planned)) `shouldBe` Just Aeson.Null
      it "is declined with every reason it may refuse with, its own and a called definition's" do
        withServiceFromSources "qp-may-refuse-both" sources \baseUrl mgr -> do
          declined <- queryPlan' baseUrl mgr "qp-may-refuse-both" "checked" noArguments
          statusCode' declined `shouldBe` 400
          Aeson.decode (responseBody declined) `shouldBe` Just (Aeson.object
            [ "error" Aeson..= ("No query plan for checked: it may refuse to answer, with the reason \"insurance is not modelled\" or \"minors are not modelled\"." :: Text)
            , "kind" Aeson..= ("declined" :: Text)
            , "rule" Aeson..= ("checked" :: Text)
            , "reasons" Aeson..= (["insurance is not modelled", "minors are not modelled"] :: [Text])
            ])

    -- A rule written as DECIDE clauses is the same rule as the CONSIDER it
    -- stands for, so its plan, with the ladder the plan carries, must be the
    -- same: the same inputs, the same questions, the same atoms. Compared
    -- whole, modulo the numbering of nodes and the head as written
    -- ('withoutNodeIds'), so that a clause group drawn as one leaf that asks
    -- nothing (or one that names a generated binding) fails. This ladder draws a BOOLEAN CONSIDER as a lane per WHEN,
    -- each named for its input and pattern, so the hand-written forms below are
    -- written as the CONSIDER the clauses read through to, nested where a
    -- table's rows are.
    describe "a BOOLEAN rule written as DECIDE clauses" do
      let noArguments = Aeson.object ["arguments" Aeson..= Aeson.object []]
          sameAsHandWritten :: Text -> Text -> Text -> SpecWith ()
          sameAsHandWritten name clauses hand =
            it (Text.unpack ("has the plan and the ladder of its hand-written CONSIDER: " <> name)) do
              withServiceFromSources ("cg-" <> name) [("rule.l4", clauses)] \baseUrl mgr -> do
                withServiceFromSources ("hw-" <> name) [("rule.l4", hand)] \baseUrl' mgr' -> do
                  qpC <- queryPlan' baseUrl mgr ("cg-" <> name) "rule" noArguments
                  qpH <- queryPlan' baseUrl' mgr' ("hw-" <> name) "rule" noArguments
                  statusCode' qpC `shouldBe` 200
                  statusCode' qpH `shouldBe` 200
                  let planC = withoutNodeIds <$> (Aeson.decode (responseBody qpC) :: Maybe Aeson.Value)
                      planH = withoutNodeIds <$> (Aeson.decode (responseBody qpH) :: Maybe Aeson.Value)
                  planC `shouldBe` planH
                  -- the plan asks something
                  lookupArrayLength "inputs" (decodeObject (responseBody qpC)) `shouldSatisfy` maybe False (> 0)
                  -- and no name the desugarer made up reaches a label, an ask or an input
                  let text = Text.pack (show (responseBody qpC))
                  for_ ["the result of", "input 1", "__pm_", "LET"] \g ->
                    (g, g `Text.isInfixOf` text) `shouldBe` (g, False)

          -- The plans above are compared whole, atomIds included. This compares
          -- the atomIds alone, so that a failure names them: the ladder's, and the
          -- plan's. The two are not compared with each other: here the plan names
          -- an atom's inputs by their labels and the ladder by their numbers, so
          -- they differ for every rule with inputs, however it is written.
          sameAtomIds :: Text -> Text -> Text -> SpecWith ()
          sameAtomIds name clauses hand =
            it (Text.unpack ("names every atom as its hand-written CONSIDER does: " <> name)) do
              withServiceFromSources ("cga-" <> name) [("rule.l4", clauses)] \baseUrl mgr -> do
                withServiceFromSources ("hwa-" <> name) [("rule.l4", hand)] \baseUrl' mgr' -> do
                  qpC <- queryPlan' baseUrl mgr ("cga-" <> name) "rule" noArguments
                  qpH <- queryPlan' baseUrl' mgr' ("hwa-" <> name) "rule" noArguments
                  for_ [qpC, qpH] \r -> statusCode' r `shouldBe` 200
                  let ladderIds r = case lookupKey "ladder" (decodeObject (responseBody r)) of
                        Just (Aeson.Object l) | Just (Aeson.Object fd) <- Aeson.KeyMap.lookup "funDecl" l ->
                          List.sort (List.nub (ladderLeafField "atomId" fd))
                        _ -> []
                      planIds r = case lookupKey "impactByAtomId" (decodeObject (responseBody r)) of
                        Just (Aeson.Object m) -> List.sort (map Aeson.Key.toText (Aeson.KeyMap.keys m))
                        _ -> []
                  -- both are non-empty, so the equalities below mean something
                  ladderIds qpC `shouldSatisfy` (not . null)
                  planIds qpC `shouldSatisfy` (not . null)
                  ladderIds qpC `shouldBe` ladderIds qpH
                  planIds qpC `shouldBe` planIds qpH

      sameAsHandWritten "enum" clauseGroupEnumJL4 handEnumJL4
      sameAsHandWritten "mixed" clauseGroupMixedJL4 handMixedJL4
      sameAsHandWritten "single" clauseGroupSingleJL4 handSingleJL4
      -- The hand-written CONSIDER without a GIVETH is itself refused (its type is an
      -- inference variable the service never resolves), so the group without one is
      -- compared with the hand-written rule that has one.
      sameAsHandWritten "nogiveth" clauseGroupNoGivethJL4 handEnumJL4
      sameAsHandWritten "call" clauseGroupCallJL4 handCallJL4
      -- Rows that share an earlier column: the desugarer tests it again in every
      -- later clause, and the ladder reads each test with what the branches
      -- around it already decided.
      sameAsHandWritten "table" clauseTableJL4 handTableJL4
      sameAsHandWritten "table2" clauseTable2JL4 handTable2JL4
      -- A last clause whose pattern is a new name is the OTHERWISE.
      sameAsHandWritten "newname" clauseNewNameJL4 handNewNameJL4

      sameAtomIds "enum" clauseGroupEnumJL4 handEnumJL4
      sameAtomIds "mixed" clauseGroupMixedJL4 handMixedJL4
      sameAtomIds "single" clauseGroupSingleJL4 handSingleJL4
      sameAtomIds "nogiveth" clauseGroupNoGivethJL4 handEnumJL4
      sameAtomIds "call" clauseGroupCallJL4 handCallJL4
      sameAtomIds "table" clauseTableJL4 handTableJL4
      sameAtomIds "table2" clauseTable2JL4 handTable2JL4
      sameAtomIds "newname" clauseNewNameJL4 handNewNameJL4

      -- A restart compiles the stored sources again, as a deploy does (#666), so
      -- a clause group is planned after one as it was when deployed. Before #666
      -- a restart read a cache that kept no type for the generated nodes, and
      -- /query-plan answered 400 for every boolean rule, written as clauses or by
      -- hand. The fresh side must answer 200 with a body, so that two empty
      -- answers cannot pass for equal.
      for_ [ ("enum", clauseGroupEnumJL4), ("mixed", clauseGroupMixedJL4), ("single", clauseGroupSingleJL4)
           , ("nogiveth", clauseGroupNoGivethJL4), ("call", clauseGroupCallJL4), ("table", clauseTableJL4)
           , ("table2", clauseTable2JL4), ("newname", clauseNewNameJL4) ] \(name, src) ->
        it ("restarted: is planned as it was before the restart: " <> name) do
          let probe baseUrl mgr deployId =
                answerOf baseUrl deployId <$> queryPlan' baseUrl mgr deployId "rule" noArguments
          (fresh, restarted) <- beforeAndAfterRestart ("cg-restart-" <> Text.pack name) [("rule.l4", src)] probe
          fst fresh `shouldBe` 200
          snd fresh `shouldSatisfy` Maybe.isJust
          restarted `shouldBe` fresh

      -- A clause whose result is a LET the drafter wrote: the group around it is
      -- read through, and the LET inside the clause stays as written.
      it "answers a clause group whose clause result is a LET" do
        withServiceFromSources "cg-let-result" [("rule.l4", clauseGroupLetResultJL4)] \baseUrl mgr -> do
          resp <- queryPlan' baseUrl mgr "cg-let-result" "rule" noArguments
          statusCode' resp `shouldBe` 200
          -- the colour is asked: the group's CONSIDER is read through
          lookupArrayLength "inputs" (decodeObject (responseBody resp)) `shouldSatisfy` maybe False (> 0)

      -- Only the LETs the desugarer generated are read through. A LET the
      -- drafter wrote stays as written, so a chain of LETs that each use the one
      -- before twice (which doubles for each LET when written out) is the one
      -- atom it always was, however long.
      it "answers a LET the drafter wrote as written" do
        withServiceFromSources "let-enum" [("rule.l4", letEnumJL4)] \baseUrl mgr -> do
          resp <- queryPlan' baseUrl mgr "let-enum" "rule" noArguments
          statusCode' resp `shouldBe` 200
          LBS.toStrict (responseBody resp) `shouldSatisfy` BS.isInfixOf "LET"
      for_ [3 :: Int, 7] \n ->
        it ("answers a chain of " <> show n <> " doubling LETs fast, as written") do
          withServiceFromSources "chain" [("rule.l4", letChainJL4 n)] \baseUrl mgr -> do
            resp <- queryPlan' baseUrl mgr "chain" "rule" noArguments
            statusCode' resp `shouldBe` 200
            LBS.toStrict (responseBody resp) `shouldSatisfy` BS.isInfixOf "LET"

      -- Clauses whose CONSIDER, written out, would be more than 20,000 parts are
      -- not read through, and not drawn as the generated LETs either (one leaf
      -- that asks nothing): the answer says why.
      it "refuses clauses that come to more than 20000 parts, naming why" do
        withServiceFromSources "long-rows" [("rule.l4", longClausesJL4 60 200)] \baseUrl mgr -> do
          resp <- queryPlan' baseUrl mgr "long-rows" "rule" noArguments
          statusCode' resp `shouldBe` 400
          LBS.toStrict (responseBody resp) `shouldSatisfy` BS.isInfixOf "too long to draw"
          LBS.toStrict (responseBody resp) `shouldSatisfy` BS.isInfixOf "more than 20000 parts"
      it "says long clauses that return a number are not boolean, not that they are too long" do
        withServiceFromSources "long-num" [("rule.l4", longNumberClausesJL4 60 200)] \baseUrl mgr -> do
          resp <- queryPlan' baseUrl mgr "long-num" "rule" noArguments
          statusCode' resp `shouldBe` 400
          LBS.toStrict (responseBody resp) `shouldSatisfy` BS.isInfixOf "returns a boolean"

      -- A group whose first clause names each of its inputs as the GIVEN does has
      -- nothing to read through: the clauses after it are never reached, and its
      -- body is that clause's result, as a rule written without clauses has it.
      -- `main` plans such a rule however long or large its result, and so does the
      -- service. The service simplifies the ladder, and a disjunction of
      -- conjunctions rewritten into conjunctive normal form grows past 300 boxes
      -- at six pairs of inputs (449 boxes).
      it "catch-all: answers a group whose first clause names each input as the GIVEN does, simplified to 193 boxes" do
        withServiceFromSources "dnf-5" [("rule.l4", dnfClauseJL4 5)] \baseUrl mgr -> do
          resp <- queryPlan' baseUrl mgr "dnf-5" "rule" noArguments
          statusCode' resp `shouldBe` 200
      it "catch-all: answers such a group whose simplified ladder is 449 boxes, as it answers the rule written without clauses" do
        withServiceFromSources "dnf-6" [("rule.l4", dnfClauseJL4 6)] \baseUrl mgr -> do
          withServiceFromSources "hand-dnf-6" [("rule.l4", handDnfJL4 6)] \baseUrl' mgr' -> do
            qpC <- queryPlan' baseUrl mgr "dnf-6" "rule" noArguments
            qpH <- queryPlan' baseUrl' mgr' "hand-dnf-6" "rule" noArguments
            statusCode' qpC `shouldBe` 200
            statusCode' qpH `shouldBe` 200
            let planOf r = withoutNodeIds <$> (Aeson.decode (responseBody r) :: Maybe Aeson.Value)
            planOf qpC `shouldBe` planOf qpH
            lookupArrayLength "inputs" (decodeObject (responseBody qpC)) `shouldSatisfy` maybe False (> 0)
      it "catch-all: answers such a group whose result is more than 20000 parts long, as it answers the rule written without clauses" do
        withServiceFromSources "catchall-huge" [("rule.l4", catchAllHugeJL4)] \baseUrl mgr -> do
          withServiceFromSources "hand-catchall-huge" [("rule.l4", handCatchAllHugeJL4)] \baseUrl' mgr' -> do
            qpC <- queryPlan' baseUrl mgr "catchall-huge" "rule" noArguments
            qpH <- queryPlan' baseUrl' mgr' "hand-catchall-huge" "rule" noArguments
            statusCode' qpC `shouldBe` 200
            statusCode' qpH `shouldBe` 200
            let planOf r = withoutNodeIds <$> (Aeson.decode (responseBody r) :: Maybe Aeson.Value)
            planOf qpC `shouldSatisfy` Maybe.isJust
            planOf qpC `shouldBe` planOf qpH

      -- A first clause that matches every input through a NEW name is not that: it
      -- is a test the desugarer generates, with the clauses after it as the other
      -- answer, so the group is read through and limited like any other. `main`
      -- answers such a group with 400 "Can only visualize, as a ladder diagram, a
      -- DECIDE that returns a boolean" (it cannot plan a clause group at all), so
      -- these say what this branch answers; they pass with and without the guard
      -- that exempts the own-name first clause.
      it "new name: refuses a group whose first clause gives an input a new name when its simplified ladder is more than 300 boxes" do
        withServiceFromSources "newname-dnf-6" [("rule.l4", newNameDnfJL4 6)] \baseUrl mgr -> do
          resp <- queryPlan' baseUrl mgr "newname-dnf-6" "rule" noArguments
          statusCode' resp `shouldBe` 400
          LBS.toStrict (responseBody resp) `shouldSatisfy` BS.isInfixOf "more than 300 boxes"
      -- `(EXACTLY n)` for the input's own name is not exempt either: only the bare
      -- name and `_` are, so the desugarer tests it and the group is read through.
      -- Six pairs of it are planned; a first clause of 22,000 parts is refused. (I
      -- infer it reads through to one CONSIDER, which is one box, so that the
      -- 300-box limit is not reached; that is not drawn.)
      it "EXACTLY its own name: plans a group of six pairs, which reads through to one CONSIDER" do
        withServiceFromSources "exactly-dnf-6" [("rule.l4", exactlyNameDnfJL4 6)] \baseUrl mgr -> do
          resp <- queryPlan' baseUrl mgr "exactly-dnf-6" "rule" noArguments
          statusCode' resp `shouldBe` 200
      it "EXACTLY its own name: refuses such a group whose result is more than 20000 parts long" do
        withServiceFromSources "exactly-huge" [("rule.l4", exactlyHugeJL4)] \baseUrl mgr -> do
          resp <- queryPlan' baseUrl mgr "exactly-huge" "rule" noArguments
          statusCode' resp `shouldBe` 400
          LBS.toStrict (responseBody resp) `shouldSatisfy` BS.isInfixOf "too long to draw"
      -- A table of optional inputs taken apart with `JUST`, with new names for the
      -- others, was refused only after a minute (24 clauses): see the same-named
      -- block in ClauseGroupLadderSpec. The wait is far above what it takes now
      -- (about a second) and far below the minute.
      it "new names: refuses a table of 24 clauses of optional inputs taken apart with JUST within seconds" do
        withServiceFromSources "maybe-new-24" [("rule.l4", maybeTableJL4 False 24)] \baseUrl mgr -> do
          answer <- timeout 8_000_000 (queryPlan' baseUrl mgr "maybe-new-24" "rule" noArguments)
          case answer of
            Nothing -> expectationFailure "no answer within 8 seconds"
            Just resp -> do
              statusCode' resp `shouldBe` 400
              LBS.toStrict (responseBody resp) `shouldSatisfy` BS.isInfixOf "too long to draw"
      it "new names: still plans the same table at 8 clauses, as it plans it with the GIVEN's names" do
        withServiceFromSources "maybe-new-8" [("rule.l4", maybeTableJL4 False 8)] \baseUrl mgr -> do
          withServiceFromSources "maybe-own-8" [("rule.l4", maybeTableJL4 True 8)] \baseUrl' mgr' -> do
            qpN <- timeout 8_000_000 (queryPlan' baseUrl mgr "maybe-new-8" "rule" noArguments)
            qpO <- timeout 8_000_000 (queryPlan' baseUrl' mgr' "maybe-own-8" "rule" noArguments)
            fmap statusCode' qpN `shouldBe` Just 200
            fmap statusCode' qpO `shouldBe` Just 200
      it "new name: answers such a group when its simplified ladder is less than 300 boxes" do
        withServiceFromSources "newname-dnf-5" [("rule.l4", newNameDnfJL4 5)] \baseUrl mgr -> do
          resp <- queryPlan' baseUrl mgr "newname-dnf-5" "rule" noArguments
          statusCode' resp `shouldBe` 200
      it "new name: refuses such a group whose result is more than 20000 parts long" do
        withServiceFromSources "newname-huge" [("rule.l4", newNameHugeJL4)] \baseUrl mgr -> do
          resp <- queryPlan' baseUrl mgr "newname-huge" "rule" noArguments
          statusCode' resp `shouldBe` 400
          LBS.toStrict (responseBody resp) `shouldSatisfy` BS.isInfixOf "too long to draw"
          LBS.toStrict (responseBody resp) `shouldSatisfy` BS.isInfixOf "more than 20000 parts"

  -- A deployment outlives the process that compiled it. On restart the service
  -- compiles the stored sources again, as a deploy does. Everything below asks
  -- one question of one deployment, once on the freshly compiled functions and
  -- once on a service that came back from the store, and wants the same answer.
  describe "after a restart" do
    it "answers query-plan for a boolean rule as it did before the restart" do
      let asks =
            [ Aeson.object ["arguments" Aeson..= Aeson.object []]
            , Aeson.object
                [ "arguments" Aeson..= Aeson.object
                    [ "walks" Aeson..= True
                    , "eats" Aeson..= True
                    , "drinks" Aeson..= True
                    ]
                ]
            ]
          probe baseUrl mgr deployId = forM asks \ask ->
            answerOf baseUrl deployId <$> queryPlan' baseUrl mgr deployId "compute_qualifies" ask
      (fresh, restarted) <- beforeAndAfterRestart "qp-restart-same" [("qualifies.l4", qualifiesJL4)] probe
      map fst fresh `shouldBe` [200, 200]
      restarted `shouldBe` fresh

    it "answers query-plan for a rule that decodes JSON as it did before the restart" do
      -- The call smucclaw/l4-ide#1040 measures: 200 before the restart, 400 after.
      let probe baseUrl mgr deployId =
            answerOf baseUrl deployId <$> queryPlan' baseUrl mgr deployId "is%20a%20person"
              (Aeson.object ["arguments" Aeson..= Aeson.object []])
      (fresh, restarted) <- beforeAndAfterRestart "qp-decode-restart" [("person.l4", jsonDecodePersonJL4)] probe
      fst fresh `shouldBe` 200
      restarted `shouldBe` fresh

    it "decodes JSON into a record as it did before the restart" do
      -- The seven requests of smucclaw/l4-ide#1040, in its order. The names are
      -- percent-encoded because they go straight into the URL.
      let cases =
            [ ("age%20next%20year", "{\"name\":\"Alice\",\"age\":40}")
            , ("age%20next%20year", "{\"name\":\"Alice\",\"age\":\"forty\"}")
            , ("is%20a%20person", "{\"name\":\"Alice\",\"age\":40}")
            , ("is%20a%20person", "{\"name\":\"Alice\",\"age\":\"forty\"}")
            , ("is%20a%20person", "{\"foo\":1}")
            , ("is%20a%20person", "[1,2]")
            , ("is%20a%20person", "not json")
            ]
          probe baseUrl mgr deployId = forM cases \(fnName, json) -> do
            resp <- evalFunction baseUrl mgr deployId fnName
              (Aeson.object ["arguments" Aeson..= Aeson.object ["json" Aeson..= (json :: Text)]])
            let (status, body) = answerOf baseUrl deployId resp
                contents = do
                  Aeson.Object c <- lookupKey "contents" (body >>= asObject)
                  pure c
                result = resultValue body
                -- {"tag": "Error", "contents": {"tag": "InterpreterError", "contents": "..."}}
                message = Aeson.KeyMap.lookup "contents" =<< contents
            pure (fnName, json, status, result, message)
      (fresh, restarted) <- beforeAndAfterRestart "decode-restart" [("person.l4", jsonDecodePersonJL4)] probe
      -- What the answers should be, so that "the same as before" cannot be
      -- satisfied by two runs that are wrong in the same way.
      [(status, result) | (_, _, status, result, _) <- fresh] `shouldBe`
        [ (200, Just (Aeson.Number 41))
        , (422, Nothing)
        , (200, Just (Aeson.Bool True))
        , (422, Nothing)
        , (422, Nothing)
        , (422, Nothing)
        , (200, Just (Aeson.Bool False))
        ]
      -- The inputs whose answer, message included, changed across the restart.
      [(f, r) | (f, r) <- zip fresh restarted, f /= r] `shouldBe` []

    it "evaluates and describes functions as it did before the restart" do
      -- The control. /evaluation needs no type annotations, so it kept working
      -- throughout; if this goes red the restart harness itself is broken, not
      -- the visualization or decoding paths.
      let probe baseUrl mgr deployId = do
            evalResp <- evalFunction baseUrl mgr deployId "compute_qualifies"
              (Aeson.object
                [ "arguments" Aeson..= Aeson.object
                    [ "walks" Aeson..= True
                    , "eats" Aeson..= True
                    , "drinks" Aeson..= True
                    ]
                ])
            detailsResp <- httpGet mgr (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/functions/compute_qualifies")
            listResp <- httpGet mgr (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/functions")
            pure (map (answerOf baseUrl deployId) [evalResp, detailsResp, listResp])
      (fresh, restarted) <- beforeAndAfterRestart "ctl-restart" [("qualifies.l4", qualifiesJL4)] probe
      map fst fresh `shouldBe` [200, 200, 200]
      restarted `shouldBe` fresh

    -- A rule written as clauses words an input that no clause matches in the
    -- drafter's terms, from a mark on the CONSIDERs the clauses compile to. The
    -- mark is on their annotations, which bundle.cbor used to drop, so a
    -- restarted service reported a CONSIDER the drafter never wrote (review of
    -- legalese/l4-ide#545). A restart now compiles the sources again.
    it "words a rule written as clauses as it did before the restart" do
      let probe baseUrl mgr deployId = do
            resp <- evalFunction baseUrl mgr deployId "price" blue
            assertNoClauseForBlue resp
            pure (answerOf baseUrl deployId resp)
      (fresh, restarted) <- beforeAndAfterRestart "clauses-restart" [("price.l4", partialClausesJL4)] probe
      restarted `shouldBe` fresh

    it "reads a record input declared in an imported file as it did before the restart" do
      let probe baseUrl mgr deployId = do
            resp <- evalFunction baseUrl mgr deployId "applicant-is-an-adult"
              (Aeson.object
                [ "arguments" Aeson..= Aeson.object
                    [ "applicant" Aeson..= Aeson.object
                        [ "name" Aeson..= ("Alice" :: Text)
                        , "age" Aeson..= (30 :: Int)
                        ]
                    ]
                ])
            pure (answerOf baseUrl deployId resp)
      (fresh, restarted) <- beforeAndAfterRestart "record-restart"
        [ ("imported_record_decl.l4", importedRecordDeclJL4)
        , ("imported_record_main.l4", importedRecordMainJL4)
        ] probe
      resultValue (snd fresh) `shouldBe` Just (Aeson.Bool True)
      restarted `shouldBe` fresh

    it "describes a function, and its fields, as it did before the restart" do
      -- The schema is built from the DECLAREs, whose @desc text sits on
      -- annotations that a cache of the checked module did not keep.
      let probe baseUrl mgr deployId = do
            let url path = baseUrl <> "/deployments/" <> Text.unpack deployId <> path
            openapi <- httpGet mgr (url "/openapi.json")
            details <- httpGet mgr (url "/functions/disclosure")
            list <- httpGet mgr (url "/functions")
            -- The document's version is the deployment's, which a test that
            -- registers its functions directly never gave one.
            let withoutInfo (status, body) = (status, withoutKey "info" <$> body)
                withoutKey k (Aeson.Object o) = Aeson.Object (Aeson.KeyMap.delete (Aeson.Key.fromText k) o)
                withoutKey _ v = v
            pure
              [ withoutInfo (answerOf baseUrl deployId openapi)
              , answerOf baseUrl deployId details
              , answerOf baseUrl deployId list
              ]
      (fresh, restarted) <- beforeAndAfterRestart "schema-restart" [("taxpayer.l4", taxpayerJL4)] probe
      map fst fresh `shouldBe` [200, 200, 200]
      -- the descriptions are there to be lost: the OpenAPI document and the
      -- function's own page carry them (the list of functions does not)
      forM_ (take 2 (map snd fresh)) \body ->
        show body `shouldSatisfy` ("Income earned abroad, if any" `Text.isInfixOf`) . Text.pack
      restarted `shouldBe` fresh

    it "lists an input the module never declared as it did before the restart" do
      -- The deploy turns a name the type checker finds out of scope into an
      -- input, from the type checker's errors, which a cache of the checked
      -- module did not hold. (Calling `above` is told that `flag` is never
      -- declared, on a fresh deploy too, so only the listing is compared.)
      let probe baseUrl mgr deployId =
            answerOf baseUrl deployId <$> httpGet mgr (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/functions/above")
      (fresh, restarted) <- beforeAndAfterRestart "implicit-restart" [("flag.l4", implicitFlagJL4)] probe
      fst fresh `shouldBe` 200
      show fresh `shouldSatisfy` ("flag" `Text.isInfixOf`) . Text.pack
      restarted `shouldBe` fresh

    it "serves a function added to a stored file, as a deploy of the edited files would" do
      -- A restart used to take the list of files that had functions from its
      -- cache, so a function added to any other file never appeared.
      let helper = Text.unlines ["GIVEN n IS A NUMBER", "GIVETH A BOOLEAN", "DECIDE big IF n > 10"]
          deployments = [("grown", [("qualifies.l4", qualifiesJL4), ("helper.l4", helper)])]
          export = editSource "grown" "helper.l4" ("@export Whether a number is big\n" <>)
      withServicesRestarted deployments export \_logLines baseUrl mgr -> do
        listed <- httpGet mgr (baseUrl <> "/deployments/grown/functions")
        functionNames (responseBody listed) `shouldBe` ["big", "compute_qualifies"]
        resp <- evalFunction baseUrl mgr "grown" "big" (Aeson.object ["arguments" Aeson..= Aeson.object ["n" Aeson..= (11 :: Int)]])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)

    it "ignores a bundle.cbor that an older build left, and leaves it where it is" do
      -- Older builds kept a cache of the checked module beside the sources and
      -- started from it. This one compiles the sources and does not read it, so
      -- what is in the file changes nothing; and the file is not touched, so a
      -- rollback to a build that reads it finds it as it was.
      storeDir <- newIORef ""
      let oldCache = "what an older build wrote"
          leave dir = do
            writeIORef storeDir dir
            Text.IO.writeFile (dir </> "old" </> "bundle.cbor") oldCache
      withServicesRestarted [("old", [("qualifies.l4", qualifiesJL4)])] leave \logLines baseUrl mgr -> do
        assertRecompiled "old" logLines
        [m | m <- messagesAbout "old" logLines, "cbor" `Text.isInfixOf` Text.toLower m] `shouldBe` []
        resp <- evalFunction baseUrl mgr "old" "compute_qualifies" allTrueArgs
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)
        dir <- readIORef storeDir
        Text.IO.readFile (dir </> "old" </> "bundle.cbor") `shouldReturn` oldCache

    it "serves a function that calls sum from a store whose cache holds the standard library at its old address" do
      -- bundle.cbor in the fixture directory was written by a service built from
      -- main before library resolution changed (00298eb60): it holds the
      -- prelude at `file://prelude.l4`, 1,084 times, and never at
      -- `jl4-embedded:`. A build that read it paired it with a library
      -- environment at the new address, and every library function, `sum`
      -- among them, was "not in scope" at call time. This build compiles the
      -- sources and reads no cache, so the function answers, and the file is
      -- left as it was.
      let fixtureDir = "test/fixtures/old-prelude-cache"
      here <- doesFileExist (fixtureDir </> "bundle.cbor")
      let dirOfFixture = if here then fixtureDir else "jl4-service" </> fixtureDir
      oldCache <- BS.readFile (dirOfFixture </> "bundle.cbor")
      total <- Text.IO.readFile (dirOfFixture </> "total.l4")
      storeDir <- newIORef ""
      let plant dir = do
            writeIORef storeDir dir
            BS.writeFile (dir </> "oldsum" </> "bundle.cbor") oldCache
      withServicesRestarted [("oldsum", [("total.l4", total)])] plant \logLines baseUrl mgr -> do
        assertRecompiled "oldsum" logLines
        resp <- evalFunction baseUrl mgr "oldsum" "total"
          (Aeson.object ["arguments" Aeson..= Aeson.object ["xs" Aeson..= ([1, 2, 3] :: [Int])]])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 6)
        dir <- readIORef storeDir
        BS.readFile (dir </> "oldsum" </> "bundle.cbor") `shouldReturn` oldCache

    it "compiles a restarted deployment under --compile-timeout, as a deploy does" do
      -- A timeout of zero is over before the compile starts. A restart that
      -- read a cache instead did not compile, and so was not subject to it.
      withServicesRestartedOpts testOptions {compileTimeout = 0}
        [("slow", [("qualifies.l4", qualifiesJL4)])] (const (pure ())) \logLines baseUrl mgr -> do
          status <- deploymentStatus baseUrl mgr "slow"
          fmap (.dsStatus) status `shouldBe` Just "failed"
          messagesAbout "slow" logLines `shouldContain` ["Compilation timed out or exceeded memory limit"]

    describe "when compiling a stored deployment throws" do
      -- A source whose inputs collide once their names are sanitised
      -- (`a b` and `a-b`) makes the compiler raise an error rather than refuse
      -- it. The service loads every deployment of the store before it listens,
      -- so one of them must not stop it: the deployment is failed, with the
      -- reason, and the others load.
      let deployments = [("fine", [("qualifies.l4", qualifiesJL4)]), ("clash", [("clash.l4", nameClashJL4)])]
      it "fails that deployment and loads the others when the store is loaded eagerly" do
        withServicesRestarted deployments (const (pure ())) \logLines baseUrl mgr -> do
          status <- deploymentStatus baseUrl mgr "clash"
          fmap (.dsStatus) status `shouldBe` Just "failed"
          fmap (.dsError) status `shouldSatisfy` maybe False (maybe False ("collision after sanitization" `Text.isInfixOf`))
          messagesAbout "clash" logLines `shouldContain` ["Deployment failed"]
          fineStatus <- deploymentStatus baseUrl mgr "fine"
          fmap (.dsStatus) fineStatus `shouldBe` Just "ready"
          resp <- evalFunction baseUrl mgr "fine" "compute_qualifies" allTrueArgs
          assertSuccess resp \r ->
            Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)

      it "fails it, with the reason, when the store is loaded lazily" do
        withPendingService "clash-lazy" [("clash.l4", nameClashJL4)] \baseUrl mgr -> do
          resp <- evalFunction baseUrl mgr "clash-lazy" "clash" (Aeson.object ["arguments" Aeson..= Aeson.object []])
          statusCode' resp `shouldSatisfy` (>= 500)
          status <- deploymentStatus baseUrl mgr "clash-lazy"
          fmap (.dsStatus) status `shouldBe` Just "failed"
          fmap (.dsError) status `shouldSatisfy` maybe False (maybe False ("collision after sanitization" `Text.isInfixOf`))

    describe "when the stored sources no longer check" do
      -- The sources on disk are what the operator last deployed, but they are
      -- only files. A restart compiles what they are now: if that does not
      -- parse or type-check, the deployment is failed, with the errors a deploy
      -- of those sources would get and a warning that names the file and prints
      -- them, and the others in the store load as usual.
      let deployments =
            [ ("kept", [("qualifies.l4", qualifiesJL4)])
            , ("edited", [("qualifies.l4", qualifiesJL4)])
            ]
          -- @mention@ is something the errors must say: what a deploy of the
          -- edited source would be told, and what the warning prints.
          refusesTheEdit label edit mention =
            it label do
              withServicesRestarted deployments (editSource "edited" "qualifies.l4" edit) \logLines baseUrl mgr -> do
                status <- deploymentStatus baseUrl mgr "edited"
                fmap (.dsStatus) status `shouldBe` Just "failed"
                -- the reason is given
                fmap (.dsError) status `shouldSatisfy` maybe False (maybe False (mention `Text.isInfixOf`))
                -- the log prints it, naming the file
                errorsLoggedFor "edited" "qualifies.l4" logLines `shouldSatisfy` any (mention `Text.isInfixOf`)
                -- and nothing is served
                resp <- evalFunction baseUrl mgr "edited" "compute_qualifies" allTrueArgs
                statusCode' resp `shouldBe` 500
                -- the other deployment is not affected
                keptStatus <- deploymentStatus baseUrl mgr "kept"
                fmap (.dsStatus) keptStatus `shouldBe` Just "ready"
                keptResp <- evalFunction baseUrl mgr "kept" "compute_qualifies" allTrueArgs
                assertSuccess keptResp \r ->
                  Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)
      refusesTheEdit "fails a deployment whose stored source has a type error"
        (Text.replace "walks AND eats AND drinks" "walks AND eats AND 5")
        "is expected to be of type"
      refusesTheEdit "fails a deployment whose stored source does not parse"
        (<> "\nDECIDE ( IS\n")
        "unexpected ("

    it "answers a record input as before when an edit shifts the numbering of the types" do
      -- The stored sources are re-checked, and the record's type is found by
      -- its Unique, which is the position of its DECLARE in the file. Add a
      -- DECLARE above it and every Unique after it moves.
      let call baseUrl mgr deployId = do
            resp <- evalFunction baseUrl mgr deployId "disclosure"
              (Aeson.object
                [ "arguments" Aeson..= Aeson.object
                    [ "tp" Aeson..= Aeson.object
                        [ "name" Aeson..= ("Alice" :: Text)
                        , "income" Aeson..= (20000 :: Int)
                        ]
                    ]
                ])
            pure (answerOf baseUrl deployId resp)
      fresh <- withServiceFromSources "shift-fresh" [("taxpayer.l4", taxpayerJL4)] \baseUrl mgr ->
        call baseUrl mgr "shift-fresh"
      fst fresh `shouldBe` 200
      restarted <- withServicesRestarted [("shifted", [("taxpayer.l4", taxpayerJL4)])]
        (editSource "shifted" "taxpayer.l4" ("DECLARE Shift HAS\n    sx IS A NUMBER\n\n" <>))
        \_logLines baseUrl mgr -> call baseUrl mgr "shifted"
      -- the same answer, or none, and never "not a known record"
      restarted `shouldBe` fresh

  describe "evaluation with trace" do
    it "includes reasoning when trace=full" do
      withServiceFromSources "trace-full" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- buildJsonPost
          (baseUrl <> "/deployments/trace-full/functions/compute_qualifies/evaluation?trace=full")
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= True
                , "eats" Aeson..= True
                , "drinks" Aeson..= True
                ]
            ])
        resp <- httpLbs req mgr
        assertSuccess resp \r -> do
          -- trace=full should produce a non-trivial reasoning tree
          let ResponseWithReason{reasoning = tree} = r
          isEmptyReasoning tree `shouldBe` False

    -- `exampleCode` is source: it prints a string literal as the source
    -- spells it, a line break as \n and a tab as \t. #595 changed that from a
    -- raw line break, and with it `l4 trace`. `explanation` prints a VALUE, and
    -- keeps the line break. Ruled 2026-10-12: printed string literals stay
    -- escaped on every surface, as the valid spelling of the source.
    it "spells a string literal in exampleCode as source, and keeps the line break in explanation" do
      withServiceFromSources "trace-line-break" [("line-break.l4", lineBreakJL4)] \baseUrl mgr -> do
        req <- buildJsonPost
          (baseUrl <> "/deployments/trace-line-break/functions/s/evaluation?trace=full")
          (Aeson.object [ "arguments" Aeson..= Aeson.object [ "x" Aeson..= (1 :: Int) ] ])
        resp <- httpLbs req mgr
        assertSuccess resp \r -> do
          let ResponseWithReason{reasoning = tree} = r
              nodes t = t : concatMap nodes t.children
              code = concatMap (.exampleCode) (nodes tree)
              explained = concatMap (.explanation) (nodes tree)
          -- the literal is in the tree at all, spelled with a backslash and an n
          code `shouldSatisfy` any (Text.isInfixOf "\"line\\nnext\"")
          -- and no step of the code holds a raw line break
          code `shouldSatisfy` all (not . Text.isInfixOf "\n")
          -- the value's own print keeps the break
          explained `shouldSatisfy` any (Text.isInfixOf "\"line\nnext\"")

    it "includes graphviz DOT when trace=full and graphviz=true" do
      withServiceFromSources "trace-gv" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- buildJsonPost
          (baseUrl <> "/deployments/trace-gv/functions/compute_qualifies/evaluation?trace=full&graphviz=true")
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= True
                , "eats" Aeson..= True
                , "drinks" Aeson..= True
                ]
            ])
        resp <- httpLbs req mgr
        assertSuccess resp \r ->
          case r.graphviz of
            Just gv ->
              gv.dot `shouldSatisfy` Text.isInfixOf "digraph"
            Nothing ->
              expectationFailure "Expected graphviz to be present with trace=full&graphviz=true"

    it "omits graphviz when trace=none" do
      withServiceFromSources "trace-none" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- buildJsonPost
          (baseUrl <> "/deployments/trace-none/functions/compute_qualifies/evaluation?trace=none")
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= True
                , "eats" Aeson..= True
                , "drinks" Aeson..= True
                ]
            ])
        resp <- httpLbs req mgr
        assertSuccess resp \r ->
          r.graphviz `shouldBe` Nothing

  describe "function details and metadata" do
    it "returns function schema via GET" do
      withServiceFromSources "fn-details" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/fn-details/functions/compute_qualifies")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        -- FunctionSummary has name, parameters, returnType
        lookupKey "name" body `shouldBe` Just (Aeson.String "compute_qualifies")
        lookupKey "returnType" body `shouldSatisfy` Maybe.isJust

    -- The function-schema endpoint is the single source of truth for chat-side
    -- render metadata: it must surface "x-l4-type" recursively on record/enum
    -- nodes plus a full structured "returnSchema" so the chat can render
    -- arguments and results back into L4 syntax.
    it "function-schema endpoint surfaces x-l4-type and returnSchema for record types" do
      withServiceFromSources "fn-render-meta" [("record.l4", recordJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/fn-render-meta/functions/make_person")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        -- returnSchema present and tagged with the L4 record name
        case lookupKey "returnSchema" body of
          Just (Aeson.Object rs) -> do
            Aeson.KeyMap.lookup "x-l4-type" rs `shouldBe` Just (Aeson.String "Person")
            Aeson.KeyMap.lookup "type" rs `shouldBe` Just (Aeson.String "object")
          other ->
            expectationFailure ("Expected returnSchema object with x-l4-type, got: " <> show other)

    it "OpenAPI spec strips x-l4-type so the LLM-facing surface stays byte-clean" do
      withServiceFromSources "no-l4ext-openapi" [("record.l4", recordJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/no-l4ext-openapi/openapi.json")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let bs = LBS.toStrict (responseBody resp)
        BS.isInfixOf "x-l4-type" bs `shouldBe` False

    it "MCP tools/list strips x-l4-type from inputSchema" do
      withServiceFromSources "no-l4ext-mcp" [("record.l4", recordJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/list" :: Text)
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let bs = LBS.toStrict (responseBody resp)
        BS.isInfixOf "x-l4-type" bs `shouldBe` False

    -- ------------------------------------------------------------------------
    -- MCP 2026-07-28 spec migration: version negotiation, stateless model,
    -- Tasks extension surface. Tasks lifecycle against a real slow-compile
    -- is covered by the out-of-tree smoke test client.
    -- ------------------------------------------------------------------------

    it "MCP initialize echoes 2026-07-28 when client requests it" do
      withServiceFromSources "mcp-init-new" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("initialize" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "protocolVersion" Aeson..= ("2026-07-28" :: Text) ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        case lookupKey "result" body of
          Just (Aeson.Object res) ->
            Aeson.KeyMap.lookup "protocolVersion" res
              `shouldBe` Just (Aeson.String "2026-07-28")
          _ -> expectationFailure "Missing result object"

    it "MCP initialize echoes legacy 2025-03-26 for old clients" do
      withServiceFromSources "mcp-init-old" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("initialize" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "protocolVersion" Aeson..= ("2025-03-26" :: Text) ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        resp <- httpLbs req mgr
        let body = decodeObject (responseBody resp)
        case lookupKey "result" body of
          Just (Aeson.Object res) ->
            Aeson.KeyMap.lookup "protocolVersion" res
              `shouldBe` Just (Aeson.String "2025-03-26")
          _ -> expectationFailure "Missing result object"

    it "MCP initialize defaults to latest when client sends unknown version" do
      withServiceFromSources "mcp-init-unknown" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("initialize" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "protocolVersion" Aeson..= ("9999-99-99" :: Text) ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        resp <- httpLbs req mgr
        let body = decodeObject (responseBody resp)
        case lookupKey "result" body of
          Just (Aeson.Object res) ->
            Aeson.KeyMap.lookup "protocolVersion" res
              `shouldBe` Just (Aeson.String "2026-07-28")
          _ -> expectationFailure "Missing result object"

    it "MCP initialize advertises Tasks extension under both namespaces" do
      withServiceFromSources "mcp-init-caps" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("initialize" :: Text)
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        resp <- httpLbs req mgr
        let bs = LBS.toStrict (responseBody resp)
        BS.isInfixOf "io.modelcontextprotocol/tasks" bs `shouldBe` True
        BS.isInfixOf "ext-tasks" bs `shouldBe` True

    -- AI providers accept [a-zA-Z0-9_-] in the names of tools and inputs, and
    -- one other character in one name is enough to have a request refused.
    it "lists rules and inputs in German and Hebrew under names a provider accepts, and runs them" do
      let rules = Text.unlines
            [ "@export Kündigungsfrist"
            , "GIVEN `Jahre im Betrieb` IS A NUMBER"
            , "      `Größe` IS A NUMBER @desc Zahl der Beschäftigten"
            , "GIVETH A NUMBER"
            , "`Kündigungsfrist in Tagen` MEANS `Jahre im Betrieb` * 10 + `Größe`"
            , ""
            , "@export דמי שכירות"
            , "GIVEN `שטח הדירה` IS A NUMBER"
            , "      `מספר חדרים` IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`דמי שכירות` MEANS `שטח הדירה` * 100 + `מספר חדרים`"
            , ""
            , "@export שנת הבחירה"
            , "GIVEN `שטח הדירה` IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`שנת הבחירה` MEANS `שטח הדירה`"
            ]
      withServiceFromSources "mcp-outside-ascii" [("seat.l4", rules)] \baseUrl mgr -> do
        listed <- mcpRpc baseUrl mgr "mcp-outside-ascii" "tools/list" (Aeson.object [])
        let tools = [t | t@(name, _) <- mcpTools listed, name `notElem` ["list_files", "read_file", "search_identifier", "search_text"]]
            accepted n = Text.length n <= 64 && Text.all (`elem` (['a' .. 'z'] <> ['A' .. 'Z'] <> ['0' .. '9'] <> "_-")) n
        length tools `shouldBe` 3
        [n | (tool, inputs) <- tools, n <- tool : map fst inputs, not (accepted n)] `shouldBe` []
        lookup "Kundigungsfrist-in-Tagen" tools
          `shouldBe` Just [("Grosse", "Größe: Zahl der Beschäftigten"), ("Jahre-im-Betrieb", "")]
        let inputNamed l4Name inputs = Text.concat [n | (n, d) <- inputs, d == l4Name]
            run tool args = fmap snd . (mcpPayloadText =<<) <$> mcpRpc baseUrl mgr "mcp-outside-ascii" "tools/call"
              (Aeson.object ["name" Aeson..= (tool :: Text), "arguments" Aeson..= Aeson.object [Aeson.Key.fromText k Aeson..= (v :: Int) | (k, v) <- args]])
        run "Kundigungsfrist-in-Tagen" [("Jahre-im-Betrieb", 3), ("Grosse", 7)] >>= (`shouldSatisfy` maybe False (Text.isInfixOf "\"value\":37"))
        case [t | t@(_, inputs) <- tools, length inputs == 2, fst t /= "Kundigungsfrist-in-Tagen"] of
          [(rent, inputs)] ->
            run rent [(inputNamed "שטח הדירה" inputs, 4), (inputNamed "מספר חדרים" inputs, 2)]
              >>= (`shouldSatisfy` maybe False (Text.isInfixOf "\"value\":402"))
          other -> expectationFailure ("Expected one Hebrew rule with two inputs, got " <> show other)
        -- a URL by the name in letters outside ASCII, spaced or hyphenated, and by the tool's name
        forM_ ["K%C3%BCndigungsfrist%20in%20Tagen", "K%C3%BCndigungsfrist-in-Tagen", "Kundigungsfrist-in-Tagen"] \name -> do
          resp <- evalFunction baseUrl mgr "mcp-outside-ascii" name $ Aeson.object
            ["arguments" Aeson..= Aeson.object ["Jahre im Betrieb" Aeson..= (1 :: Int), "Größe" Aeson..= (2 :: Int)]]
          assertSuccess resp \r -> Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 12)

    -- Both used to be listed as "section-33D-1-m", and a call ran one of them
    -- whichever was meant.
    it "gives two rules of one deployment that sanitize the same a tool each" do
      let rule name n = Text.unlines ["@export " <> name, "GIVETH A NUMBER", "`" <> name <> "` MEANS " <> n]
          long = "the employee is treated as having broken the contract of service by "
          named = [("section 33D(1)", "1"), ("section 33D-1", "2"), (long <> "absence", "3"), (long <> "leaving", "4")]
      withServiceFromSources "mcp-same-name" [("act.l4", Text.intercalate "\n" (map (uncurry rule) named))] \baseUrl mgr -> do
        listed <- mcpRpc baseUrl mgr "mcp-same-name" "tools/list" (Aeson.object [])
        let tools = [n | (n, _) <- mcpTools listed, any (`Text.isPrefixOf` n) ["section", "the-employee"]]
        length (List.nub tools) `shouldBe` 4
        answers <- forM tools \tool ->
          fmap snd . (mcpPayloadText =<<) <$> mcpRpc baseUrl mgr "mcp-same-name" "tools/call"
            (Aeson.object ["name" Aeson..= tool, "arguments" Aeson..= Aeson.object []])
        List.sort [v | (_, v) <- named, any (maybe False (Text.isInfixOf ("\"value\":" <> v))) answers] `shouldBe` ["1", "2", "3", "4"]
        -- The OpenAPI document lists them side by side too, at addresses that
        -- each reach their own rule.
        doc <- httpGet mgr (baseUrl <> "/deployments/mcp-same-name/openapi.json")
        let paths = case wireAt doc ["paths"] of
              Right (Aeson.Object o) -> [p | p <- map Aeson.Key.toText (Aeson.KeyMap.keys o), "/evaluation" `Text.isSuffixOf` p]
              _ -> []
            evaluate path = do
              resp <- (`httpLbs` mgr) =<< buildJsonPost (baseUrl <> Text.unpack path) (Aeson.object ["arguments" Aeson..= Aeson.object []])
              pure (answerOrError resp)
        length paths `shouldBe` 4
        List.sortOn show <$> mapM evaluate paths `shouldReturn` [(200, Right (FnLitInt n)) | n <- [1 .. 4]]
        -- By the name that two of them share, neither.
        shared <- evalFunction baseUrl mgr "mcp-same-name" "section-33D-1" (Aeson.object ["arguments" Aeson..= Aeson.object []])
        statusCode' shared `shouldBe` 404
        wireAt shared ["error"] `shouldBe` Right (Aeson.String
          "Function not found: `section-33D-1` is short for more than one function. Use section-33D-1-78b80a (`section 33D(1)`) or section-33D-1-6a7560 (`section 33D-1`)")
        hiddenReq <- buildJsonPost (baseUrl <> "/deployments/mcp-same-name/functions/section-33D-1/evaluation") (Aeson.object ["arguments" Aeson..= Aeson.object []])
        hidden <- httpLbs hiddenReq { requestHeaders = ("X-Include-Functions", "false") : requestHeaders hiddenReq } mgr
        wireAt hidden ["error"] `shouldBe` Right (Aeson.String "Function not found")

    it "MCP server is stateless: tools/list works without prior initialize" do
      -- Two cold POSTs back-to-back, no initialize between them. The new
      -- stateless model says this MUST work; a server that maintained
      -- session state would 4xx the second call.
      withServiceFromSources "mcp-stateless" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let listReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/list" :: Text)
              ]
        r1 <- buildJsonPost (baseUrl <> "/.mcp") listReq >>= flip httpLbs mgr
        r2 <- buildJsonPost (baseUrl <> "/.mcp") listReq >>= flip httpLbs mgr
        statusCode' r1 `shouldBe` 200
        statusCode' r2 `shouldBe` 200
        responseBody r1 `shouldBe` responseBody r2

    it "MCP tools/list accepts _meta.io.modelcontextprotocol/clientInfo" do
      withServiceFromSources "mcp-clientinfo" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/list" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "_meta" Aeson..= Aeson.object
                      [ "io.modelcontextprotocol/clientInfo" Aeson..= Aeson.object
                          [ "name" Aeson..= ("smoke-test" :: Text)
                          , "version" Aeson..= ("1.0" :: Text)
                          ]
                      ]
                  ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200

    it "MCP tasks/get on unknown id returns server-error code" do
      withServiceFromSources "mcp-tasks-404" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tasks/get" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "taskId" Aeson..= ("does-not-exist" :: Text) ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        resp <- httpLbs req mgr
        let body = decodeObject (responseBody resp)
        case lookupKey "error" body of
          Just (Aeson.Object err) ->
            Aeson.KeyMap.lookup "code" err `shouldBe` Just (Aeson.Number (-32000))
          _ -> expectationFailure "Expected error object"

    it "MCP tasks/cancel on unknown id returns server-error code" do
      withServiceFromSources "mcp-tasks-cancel-404" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tasks/cancel" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "taskId" Aeson..= ("nope" :: Text) ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        resp <- httpLbs req mgr
        let body = decodeObject (responseBody resp)
        case lookupKey "error" body of
          Just (Aeson.Object err) ->
            Aeson.KeyMap.lookup "code" err `shouldBe` Just (Aeson.Number (-32000))
          _ -> expectationFailure "Expected error object"

    it "MCP discovery exposes supported protocol versions and Tasks extension" do
      withServiceFromSources "mcp-discovery" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/.well-known/mcp")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let bs = LBS.toStrict (responseBody resp)
        BS.isInfixOf "2026-07-28" bs `shouldBe` True
        BS.isInfixOf "supported_protocol_versions" bs `shouldBe` True
        BS.isInfixOf "io.modelcontextprotocol/tasks" bs `shouldBe` True

    it "returns OpenAPI 3.0 spec via per-deployment openapi.json" do
      withServiceFromSources "openapi" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/openapi/openapi.json")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "openapi" body `shouldBe` Just (Aeson.String "3.0.0")
        lookupKey "paths" body `shouldSatisfy` Maybe.isJust

    it "lists the query plan's route parameter" do
      withServiceFromSources "openapi-route" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- httpGet mgr (baseUrl <> "/deployments/openapi-route/openapi.json")
        statusCode' resp `shouldBe` 200
        let routeParams = case lookupKey "paths" (decodeObject (responseBody resp)) of
              Just (Aeson.Object paths) ->
                [ p
                | (k, Aeson.Object item) <- Aeson.KeyMap.toList paths
                , "/query-plan" `Text.isSuffixOf` Aeson.Key.toText k
                , Just (Aeson.Object post) <- [Aeson.KeyMap.lookup "post" item]
                , Just (Aeson.Array ps) <- [Aeson.KeyMap.lookup "parameters" post]
                , Aeson.Object p <- toList ps
                , Aeson.KeyMap.lookup "name" p == Just (Aeson.String "route")
                ]
              _ -> []
        routeParams `shouldNotBe` []
        [ (Aeson.KeyMap.lookup "in" p, Aeson.KeyMap.lookup "schema" p) | p <- routeParams ]
          `shouldSatisfy` all (== (Just (Aeson.String "query"), Just (Aeson.object ["type" Aeson..= ("boolean" :: Text)])))

    it "says that an evaluation's 200 may be a refusal, with a reason and no result" do
      withServiceFromSources "openapi-refused" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- httpGet mgr (baseUrl <> "/deployments/openapi-refused/openapi.json")
        statusCode' resp `shouldBe` 200
        let schemas = case lookupKey "components" (decodeObject (responseBody resp)) of
              Just (Aeson.Object c) | Just (Aeson.Object ss) <- Aeson.KeyMap.lookup "schemas" c -> Just ss
              _ -> Nothing
            schema n = lookupKey n schemas
            tagMapping = do
              Aeson.Object r <- schema "EvaluationResponse"
              Aeson.Object d <- Aeson.KeyMap.lookup "discriminator" r
              Aeson.KeyMap.lookup "mapping" d
        tagMapping `shouldBe` Just (Aeson.object
          [ "SimpleResponse" Aeson..= ("#/components/schemas/EvaluationAnswer" :: Text)
          , "TraceResponse" Aeson..= ("#/components/schemas/EvaluationAnswer" :: Text)
          , "GraphVizResponse" Aeson..= ("#/components/schemas/EvaluationAnswer" :: Text)
          , "Refused" Aeson..= ("#/components/schemas/EvaluationRefusal" :: Text)
          ])
        let refusalContents = do
              Aeson.Object r <- schema "EvaluationRefusal"
              Aeson.Object ps <- Aeson.KeyMap.lookup "properties" r
              Aeson.Object c <- Aeson.KeyMap.lookup "contents" ps
              Aeson.KeyMap.lookup "required" c
        refusalContents `shouldBe` Just (Aeson.toJSON (["kind", "reason"] :: [Text]))

    it "returns OpenAPI 3.0 spec via org-wide /openapi.json" do
      withServiceFromSources "org-openapi" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/openapi.json")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "openapi" body `shouldBe` Just (Aeson.String "3.0.0")
        lookupKey "paths" body `shouldSatisfy` Maybe.isJust

    it "filters deployments by scope" do
      withServiceFromSources "scope-test" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        -- With matching scope
        req1 <- parseRequest (baseUrl <> "/deployments?functions=full&scope=scope-test/*")
        resp1 <- httpLbs req1 mgr
        statusCode' resp1 `shouldBe` 200
        case Aeson.decode (responseBody resp1) of
          Just (Aeson.Array deps) -> length deps `shouldSatisfy` (> 0)
          _ -> expectationFailure "Expected non-empty deployments array"
        -- With non-matching scope
        req2 <- parseRequest (baseUrl <> "/deployments?functions=full&scope=nonexistent/*")
        resp2 <- httpLbs req2 mgr
        statusCode' resp2 `shouldBe` 200
        case Aeson.decode (responseBody resp2) of
          Just (Aeson.Array deps) -> length deps `shouldBe` 0
          _ -> expectationFailure "Expected empty deployments array"

  describe "state graphs" do
    it "returns empty list for a boolean-only module" do
      withServiceFromSources "sg-empty" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/sg-empty/functions/compute_qualifies/state-graphs")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupArrayLength "graphs" body `shouldBe` Just 0

    it "returns state graphs for a module with regulative rules" do
      withServiceFromSources "sg-contract" [("contract.l4", saleContractJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/sg-contract/functions/test_fn/state-graphs")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupArrayLength "graphs" body `shouldSatisfy` maybe False (> 0)

    it "returns DOT text for a specific state graph" do
      withServiceFromSources "sg-dot" [("contract.l4", saleContractJL4)] \baseUrl mgr -> do
        -- First get the list to find a graph name
        listReq <- parseRequest (baseUrl <> "/deployments/sg-dot/functions/test_fn/state-graphs")
        listResp <- httpLbs listReq mgr
        statusCode' listResp `shouldBe` 200
        let listBody = decodeObject (responseBody listResp)
        case lookupKey "graphs" listBody of
          Just (Aeson.Array graphs) | not (null graphs) -> do
            -- Extract the first graph name
            case toList graphs of
              (Aeson.Object g : _) ->
                case Aeson.KeyMap.lookup "graphName" g of
                  Just (Aeson.String graphName) -> do
                    -- Fetch the DOT output
                    dotReq <- parseRequest (baseUrl <> "/deployments/sg-dot/functions/test_fn/state-graphs/" <> Text.unpack graphName)
                    dotResp <- httpLbs dotReq mgr
                    statusCode' dotResp `shouldBe` 200
                    let dotText = Text.Encoding.decodeUtf8 (LBS.toStrict (responseBody dotResp))
                    dotText `shouldSatisfy` Text.isInfixOf "digraph"
                  _ -> expectationFailure "Graph object missing graphName"
              _ -> expectationFailure "Expected graph object in array"
          _ -> expectationFailure "Expected non-empty graphs array"

    it "returns 404 for non-existent state graph" do
      withServiceFromSources "sg-404" [("contract.l4", saleContractJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/sg-404/functions/test_fn/state-graphs/nonexistent")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 404

  describe "visibility headers" do
    it "X-Include-Functions: false hides functions from deployment response" do
      withServiceFromSources "vis-fn" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments")
        let req' = req { requestHeaders = [("X-Include-Functions", "false")] }
        resp <- httpLbs req' mgr
        statusCode' resp `shouldBe` 200
        case Aeson.decode (responseBody resp) of
          Just (Aeson.Array deps) -> do
            length deps `shouldSatisfy` (> 0)
            let dep = safeHead (toList deps)
                mFns = case dep of
                  Aeson.Object o -> case Aeson.KeyMap.lookup "metadata" o of
                    Just (Aeson.Object m) -> Aeson.KeyMap.lookup "functions" m
                    _ -> Nothing
                  _ -> Nothing
            -- functions should be absent (empty = omitted)
            mFns `shouldBe` Nothing
          _ -> expectationFailure "Expected deployments array"

    it "X-Include-Files: false hides files from deployment response" do
      withServiceFromSources "vis-fi" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments")
        let req' = req { requestHeaders = [("X-Include-Files", "false")] }
        resp <- httpLbs req' mgr
        statusCode' resp `shouldBe` 200
        case Aeson.decode (responseBody resp) of
          Just (Aeson.Array deps) -> do
            length deps `shouldSatisfy` (> 0)
            let dep = safeHead (toList deps)
                mFiles = case dep of
                  Aeson.Object o -> case Aeson.KeyMap.lookup "metadata" o of
                    Just (Aeson.Object m) -> Aeson.KeyMap.lookup "files" m
                    _ -> Nothing
                  _ -> Nothing
            -- files should be absent
            mFiles `shouldBe` Nothing
          _ -> expectationFailure "Expected deployments array"

    it "X-Include-Evaluate: false hides evaluation paths from OpenAPI" do
      withServiceFromSources "vis-ev" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/openapi.json")
        let req' = req { requestHeaders = [("X-Include-Evaluate", "false")] }
        resp <- httpLbs req' mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        case lookupKey "paths" body of
          Just (Aeson.Object paths) -> do
            -- Should have function GET paths but no evaluation POST paths
            let pathKeys = map Aeson.Key.toText (Aeson.KeyMap.keys paths)
                hasEval = any (Text.isInfixOf "/evaluation") pathKeys
            hasEval `shouldBe` False
          _ -> expectationFailure "Expected paths object"

    it "X-Include-Evaluate: false hides evaluation tools from MCP" do
      withServiceFromSources "vis-mcp" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/list" :: Text)
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        let req' = req { requestHeaders = ("X-Include-Evaluate", "false") : requestHeaders req }
        resp <- httpLbs req' mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        -- result.tools should exist but have no function evaluation tools
        case lookupKey "result" body of
          Just (Aeson.Object result) ->
            case Aeson.KeyMap.lookup "tools" result of
              Just (Aeson.Array tools) ->
                -- Should have file tools but no function tools
                let toolNames = [ n | Aeson.Object t <- toList tools
                                    , Just (Aeson.String n) <- [Aeson.KeyMap.lookup "name" t] ]
                    hasEvalTool = any (\n -> n /= "list_files" && n /= "read_file"
                                          && n /= "search_identifier" && n /= "search_text") toolNames
                in hasEvalTool `shouldBe` False
              _ -> expectationFailure "Expected tools array"
          _ -> expectationFailure "Expected result object"

    it "X-Include-Functions: false hides all function tools from MCP" do
      withServiceFromSources "vis-mcp-fn" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/list" :: Text)
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        let req' = req { requestHeaders = ("X-Include-Functions", "false") : requestHeaders req }
        resp <- httpLbs req' mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        case lookupKey "result" body of
          Just (Aeson.Object result) ->
            case Aeson.KeyMap.lookup "tools" result of
              Just (Aeson.Array tools) ->
                -- Should only have file tools, no function evaluation tools
                let toolNames = [ n | Aeson.Object t <- toList tools
                                    , Just (Aeson.String n) <- [Aeson.KeyMap.lookup "name" t] ]
                    fileToolNames = ["list_files", "read_file", "search_identifier", "search_text"] :: [Text]
                    nonFileTools = filter (`notElem` fileToolNames) toolNames
                in nonFileTools `shouldBe` []
              _ -> expectationFailure "Expected tools array"
          _ -> expectationFailure "Expected result object"

    it "X-Include-Files: false hides file tools from MCP" do
      withServiceFromSources "vis-mcp-fi" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let mcpReq = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/list" :: Text)
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") mcpReq
        let req' = req { requestHeaders = ("X-Include-Files", "false") : requestHeaders req }
        resp <- httpLbs req' mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        case lookupKey "result" body of
          Just (Aeson.Object result) ->
            case Aeson.KeyMap.lookup "tools" result of
              Just (Aeson.Array tools) ->
                -- Should have function tools but no file tools
                let toolNames = [ n | Aeson.Object t <- toList tools
                                    , Just (Aeson.String n) <- [Aeson.KeyMap.lookup "name" t] ]
                    fileToolNames = ["list_files", "read_file", "search_identifier", "search_text"] :: [Text]
                    hasFileTool = any (`elem` fileToolNames) toolNames
                in hasFileTool `shouldBe` False
              _ -> expectationFailure "Expected tools array"
          _ -> expectationFailure "Expected result object"

  describe "WebMCP embed script origin-trial token" do
    let fetchEmbedScript baseUrl mgr headers = do
          req <- parseRequest (baseUrl <> "/.webmcp/embed.js")
          resp <- httpLbs req { requestHeaders = headers } mgr
          statusCode' resp `shouldBe` 200
          pure (Text.Encoding.decodeUtf8 (LBS.toStrict (responseBody resp)))
        token = "AbCd0123+/EfGh4567==" :: BS.ByteString

    it "adds no token when the request carries none" do
      withServiceFromSources "ot-none" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        script <- fetchEmbedScript baseUrl mgr []
        script `shouldSatisfy` (not . Text.isInfixOf "origin-trial")
        script `shouldSatisfy` Text.isInfixOf "modelContext"

    it "adds the token passed in X-Origin-Trial-Token" do
      withServiceFromSources "ot-some" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        script <- fetchEmbedScript baseUrl mgr [("X-Origin-Trial-Token", token)]
        script `shouldSatisfy` Text.isInfixOf "otMeta.httpEquiv = 'origin-trial';"
        script `shouldSatisfy` Text.isInfixOf ("otMeta.content = '" <> Text.Encoding.decodeUtf8 token <> "';")

    it "adds no token when the value is not base64" do
      withServiceFromSources "ot-bad" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        script <- fetchEmbedScript baseUrl mgr [("X-Origin-Trial-Token", "x';alert(1);//")]
        script `shouldSatisfy` (not . Text.isInfixOf "origin-trial")
        script `shouldSatisfy` (not . Text.isInfixOf "alert(1)")

    it "accepts only non-empty base64 of bounded length" do
      Maybe.isJust (mkOriginTrialToken token) `shouldBe` True
      Maybe.isNothing (mkOriginTrialToken "") `shouldBe` True
      Maybe.isNothing (mkOriginTrialToken "abc def") `shouldBe` True
      Maybe.isNothing (mkOriginTrialToken (BS8.replicate 4097 'A')) `shouldBe` True

  describe "WebMCP embed script loading" do
    it "asks browser agents to wait while it registers its tools" do
      let RawJs js = renderOrgWebMCPScript Nothing
          script = Text.Encoding.decodeUtf8 (LBS.toStrict js)
      script `shouldSatisfy` Text.isInfixOf "mc.waitForToolsUntil(promise);"
      script `shouldSatisfy` Text.isInfixOf "waitForTools(toolsRegistered);"

    it "is loaded in the explorer page's head, so it runs before the page has loaded" do
      let page = Text.Encoding.decodeUtf8 (LBS.toStrict (renderExplorerPageBS Map.empty))
          headPart = fst (Text.breakOn "</head>" page)
      headPart `shouldSatisfy` Text.isInfixOf "<script src=\"/.webmcp/embed.js\"></script>"

  describe "deployments query params" do
    it "?functions=full includes parameters in listing" do
      withServiceFromSources "qp-full" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments?functions=full")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        case Aeson.decode (responseBody resp) of
          Just (Aeson.Array deps) -> do
            length deps `shouldSatisfy` (> 0)
            let dep = safeHead (toList deps)
                hasFnParams = case dep of
                  Aeson.Object o -> case Aeson.KeyMap.lookup "metadata" o of
                    Just (Aeson.Object m) -> case Aeson.KeyMap.lookup "functions" m of
                      Just (Aeson.Array fns) | not (null fns) ->
                        case safeHead (toList fns) of
                          Aeson.Object fn -> Aeson.KeyMap.member "parameters" fn
                          _ -> False
                      _ -> False
                    _ -> False
                  _ -> False
            hasFnParams `shouldBe` True
          _ -> expectationFailure "Expected deployments array"

    it "default listing includes functions with name but not parameters" do
      withServiceFromSources "qp-default" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        case Aeson.decode (responseBody resp) of
          Just (Aeson.Array deps) -> do
            length deps `shouldSatisfy` (> 0)
            let dep = safeHead (toList deps)
                check = case dep of
                  Aeson.Object o -> case Aeson.KeyMap.lookup "metadata" o of
                    Just (Aeson.Object m) -> case Aeson.KeyMap.lookup "functions" m of
                      Just (Aeson.Array fns) | not (null fns) ->
                        case safeHead (toList fns) of
                          Aeson.Object fn ->
                            -- Has name but parameters should be empty (simple mode)
                            Aeson.KeyMap.member "name" fn
                          _ -> False
                      _ -> False
                    _ -> False
                  _ -> False
            check `shouldBe` True
          _ -> expectationFailure "Expected deployments array"

    it "?scope= filters deployments" do
      withServiceFromSources "qp-scope" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        -- Matching scope
        req1 <- parseRequest (baseUrl <> "/deployments?scope=qp-scope")
        resp1 <- httpLbs req1 mgr
        statusCode' resp1 `shouldBe` 200
        case Aeson.decode (responseBody resp1) of
          Just (Aeson.Array deps) -> length deps `shouldSatisfy` (> 0)
          _ -> expectationFailure "Expected non-empty deployments array"
        -- Non-matching scope
        req2 <- parseRequest (baseUrl <> "/deployments?scope=nonexistent")
        resp2 <- httpLbs req2 mgr
        statusCode' resp2 `shouldBe` 200
        case Aeson.decode (responseBody resp2) of
          Just (Aeson.Array deps) -> length deps `shouldBe` 0
          _ -> expectationFailure "Expected empty deployments array"

  describe "lazy-load (compile on first request)" do
    -- A pending deployment's cached metadata was written by the binary that
    -- deployed it. A PUT or POST over it used to be compared with that cache,
    -- so a schema this binary writes differently refused an unchanged PUT, and
    -- bumped BREAKING on a POST, where an eager start compared the bundle with
    -- itself. Now the stored sources are compiled first, as eager mode does
    -- (STALEMENU, Meng, 2026-11-18).
    describe "PUT and POST over a pending deployment whose cached schema differs" do
      let major = Text.pack (show Version.serviceMajor)
          staleCache meta = meta
            { metaFunctions =
                [ fs { fsParameters = MkParameters (Map.map (\p -> p { parameterType = "string" }) m) r }
                | fs <- meta.metaFunctions
                , let MkParameters m r = fs.fsParameters
                ]
            }
          src = [("qualifies.l4", qualifiesJL4)]
      it "applies a PUT of the unchanged bundle, at RUNNING + 1" do
        withPendingCachedService "lazy-stale-put" src staleCache \baseUrl mgr -> do
          resp <- (`httpLbs` mgr) =<< buildMultipartMethod "PUT" (baseUrl <> "/deployments/lazy-stale-put") Nothing (createZipBundle src)
          statusCode' resp `shouldBe` 202
          outcome <- pollUpdate baseUrl mgr "lazy-stale-put" resp
          outcome `shouldBe` ("applied", Nothing)
          deploymentVersionOf baseUrl mgr "lazy-stale-put" `shouldReturn` Just (major <> ".0.1")
      it "answers a POST of the unchanged bundle with the deployment as it stands, as in eager mode" do
        withPendingCachedService "lazy-stale-post-same" src staleCache \baseUrl mgr -> do
          resp <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") "lazy-stale-post-same" (createZipBundle src)
          let decoded = Aeson.decode (responseBody resp) :: Maybe DeploymentStatusResponse
          fmap (\d -> (d.dsStatus, d.dsUpdateId)) decoded `shouldBe` Just ("ready", Nothing)
          deploymentVersionOf baseUrl mgr "lazy-stale-post-same" `shouldReturn` Just (major <> ".0.0")
      it "does not bump BREAKING on a POST of a bundle with the same interface" do
        withPendingCachedService "lazy-stale-post" src staleCache \baseUrl mgr -> do
          resp <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") "lazy-stale-post"
            (createZipBundle [("qualifies.l4", qualifiesJL4 <> "\n-- v2\n")])
          outcome <- pollUpdate baseUrl mgr "lazy-stale-post" resp
          outcome `shouldBe` ("applied", Nothing)
          deploymentVersionOf baseUrl mgr "lazy-stale-post" `shouldReturn` Just (major <> ".0.1")

    it "GET /deployments/{id} compiles pending deployment and returns ready" do
      withPendingService "lazy-get" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/lazy-get")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let mStatus = Aeson.decode (responseBody resp) :: Maybe DeploymentStatusResponse
        case mStatus of
          Just s -> s.dsStatus `shouldBe` "ready"
          Nothing -> expectationFailure "Failed to decode deployment status response"

    it "evaluation on pending deployment compiles and succeeds in one request" do
      withPendingService "lazy-eval" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "lazy-eval" "compute_qualifies"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= True
                , "eats" Aeson..= True
                , "drinks" Aeson..= True
                ]
            ])
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitBool True)

    it "listing functions on pending deployment compiles and returns functions" do
      withPendingService "lazy-fns" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/lazy-fns/functions")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200

    it "GET /deployments lists pending deployments without triggering compilation" do
      withPendingService "lazy-list" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let mList = Aeson.decode (responseBody resp) :: Maybe [DeploymentStatusResponse]
        case mList of
          Just ds -> do
            length ds `shouldBe` 1
            case ds of
              (d:_) -> d.dsStatus `shouldBe` "pending"
              [] -> expectationFailure "Expected at least one deployment"
          Nothing -> expectationFailure "Failed to decode deployment list"

    it "health endpoint shows pending count before compilation" do
      withPendingService "lazy-health" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/health")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "deployments" body `shouldSatisfy` \case
          Just (Aeson.Object dObj) ->
            case Aeson.KeyMap.lookup "pending" dObj of
              Just (Aeson.Number n) -> n >= 1
              _ -> False
          _ -> False

  describe "pre-compilation file access" do
    it "GET /deployments/{id}/files returns files for pending deployment" do
      withPendingService "precomp-files" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/precomp-files/files")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        case lookupKey "files" body of
          Just (Aeson.Array files) -> length files `shouldSatisfy` (> 0)
          _ -> expectationFailure "Expected 'files' array in response"

    it "GET /deployments/{id}/files?file=qualifies.l4 returns file content for pending deployment" do
      withPendingService "precomp-file" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/precomp-file/files?file=qualifies.l4")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        -- Response should include file content with L4 keywords
        let body = LBS.toStrict (responseBody resp)
        body `shouldSatisfy` ("DECIDE" `BS.isInfixOf`)

    it "GET /deployments/{id}/files?search=DECIDE returns matches for pending deployment" do
      withPendingService "precomp-search" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/precomp-search/files?search=DECIDE")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let respBody = responseBody resp
        -- Response should contain both files and search matches
        LBS.toStrict respBody `shouldSatisfy` \bs ->
          "DECIDE" `BS.isInfixOf` bs && "matches" `BS.isInfixOf` bs

    it "MCP list_files returns files for pending deployment" do
      withPendingService "precomp-mcp-list" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let rpcBody = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/call" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "name" Aeson..= ("list_files" :: Text)
                  , "arguments" Aeson..= Aeson.object
                      [ "deployment" Aeson..= ("precomp-mcp-list" :: Text)
                      ]
                  ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") rpcBody
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        -- Should have a result with content (not an error)
        lookupKey "error" body `shouldBe` Nothing
        lookupKey "result" body `shouldSatisfy` Maybe.isJust

    it "MCP read_file returns content for pending deployment" do
      withPendingService "precomp-mcp-read" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let rpcBody = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/call" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "name" Aeson..= ("read_file" :: Text)
                  , "arguments" Aeson..= Aeson.object
                      [ "deployment" Aeson..= ("precomp-mcp-read" :: Text)
                      , "path" Aeson..= ("qualifies.l4" :: Text)
                      ]
                  ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") rpcBody
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "error" body `shouldBe` Nothing
        -- The content text should contain L4 source
        let mResult = lookupKey "result" body
        mResult `shouldSatisfy` Maybe.isJust

    it "MCP search_identifier returns results for pending deployment" do
      withPendingService "precomp-mcp-ident" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let rpcBody = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/call" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "name" Aeson..= ("search_identifier" :: Text)
                  , "arguments" Aeson..= Aeson.object
                      [ "identifier" Aeson..= ("compute_qualifies" :: Text)
                      , "deployment" Aeson..= ("precomp-mcp-ident" :: Text)
                      ]
                  ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") rpcBody
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "error" body `shouldBe` Nothing
        -- Should find the function definition
        LBS.toStrict (responseBody resp) `shouldSatisfy` ("compute_qualifies" `BS.isInfixOf`)

    it "MCP file tools on a scoped endpoint reach only the deployment of the scope" do
      let marker = "scope_marker_rule" :: Text
      withPendingServices "scope-files"
        [ ("scope-own", [("qualifies.l4", qualifiesJL4)])
        , ("scope-other", [("other.l4", "DECIDE " <> marker <> " IS TRUE\n")])
        ] \baseUrl mgr -> do
          let toolText endpoint name arguments = do
                req <- buildJsonPost (baseUrl <> endpoint) $ Aeson.object
                  [ "jsonrpc" Aeson..= ("2.0" :: Text)
                  , "id" Aeson..= (1 :: Int)
                  , "method" Aeson..= ("tools/call" :: Text)
                  , "params" Aeson..= Aeson.object
                      [ "name" Aeson..= (name :: Text)
                      , "arguments" Aeson..= Aeson.object arguments
                      ]
                  ]
                maybe "" snd . mcpToolText . responseBody <$> httpLbs req mgr
              reachesOther text = marker `Text.isInfixOf` text || "other.l4" `Text.isInfixOf` text
              other = [ "deployment" Aeson..= ("scope-other" :: Text) ]
              -- each file tool, naming the other deployment and naming none
              calls =
                [ ("read_file", other <> [ "path" Aeson..= ("other.l4" :: Text) ])
                , ("list_files", other)
                , ("list_files", [])
                , ("search_text", other <> [ "query" Aeson..= marker ])
                , ("search_text", [ "query" Aeson..= marker ])
                , ("search_identifier", other <> [ "identifier" Aeson..= marker ])
                , ("search_identifier", [ "identifier" Aeson..= marker ])
                ]
              scoped = "/deployments/scope-own/.mcp"
          -- the controls: on the org-wide endpoint each call reaches the other
          -- deployment, and the scoped endpoint reaches its own
          forM_ calls \(name, arguments) -> do
            text <- toolText "/.mcp" name arguments
            (name, Aeson.object arguments, reachesOther text) `shouldBe` (name, Aeson.object arguments, True)
          toolText scoped "read_file" [ "deployment" Aeson..= ("scope-own" :: Text), "path" Aeson..= ("qualifies.l4" :: Text) ]
            >>= (`shouldSatisfy` ("compute_qualifies" `Text.isInfixOf`))
          toolText scoped "list_files" [] >>= (`shouldSatisfy` ("qualifies.l4" `Text.isInfixOf`))
          -- on the scoped endpoint none of them does
          forM_ calls \(name, arguments) -> do
            text <- toolText scoped name arguments
            (name, Aeson.object arguments, reachesOther text) `shouldBe` (name, Aeson.object arguments, False)

    it "MCP search_text keeps the matches first, and explains an empty result after them" do
      withPendingService "search-hint" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let texts query = do
              req <- buildJsonPost (baseUrl <> "/.mcp") $ Aeson.object
                [ "jsonrpc" Aeson..= ("2.0" :: Text)
                , "id" Aeson..= (1 :: Int)
                , "method" Aeson..= ("tools/call" :: Text)
                , "params" Aeson..= Aeson.object
                    [ "name" Aeson..= ("search_text" :: Text)
                    , "arguments" Aeson..= Aeson.object [ "query" Aeson..= (query :: Text) ]
                    ]
                ]
              mcpTexts . responseBody <$> httpLbs req mgr
        found <- texts "^.*(compute_qualifies|no_such_rule)"
        length found `shouldBe` 1
        found `shouldSatisfy` all ("compute_qualifies" `Text.isInfixOf`)
        empty <- texts "nothing_like_this_anywhere"
        take 1 empty `shouldBe` ["[]"]
        drop 1 empty `shouldSatisfy` \case
          [hint] -> "No matches." `Text.isPrefixOf` hint
                      && not ("nothing_like_this_anywhere" `Text.isInfixOf` hint)
          _ -> False
        invalid <- texts "f(x"
        invalid `shouldSatisfy` any ("is not a valid regular expression" `Text.isInfixOf`)

    it "MCP read_file rejects path traversal (../)" do
      withPendingService "precomp-traversal" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let rpcBody = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/call" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "name" Aeson..= ("read_file" :: Text)
                  , "arguments" Aeson..= Aeson.object
                      [ "deployment" Aeson..= ("precomp-traversal" :: Text)
                      , "path" Aeson..= ("../metadata.json" :: Text)
                      ]
                  ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") rpcBody
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        -- Should return a "File not found" result (path safety check rejects ../)
        lookupKey "result" body `shouldSatisfy` Maybe.isJust

    it "MCP read_file does not read a file named by an absolute path" do
      tmp <- getCanonicalTemporaryDirectory
      dir <- createTempDirectory tmp "jl4-service-read-file-spec"
      let planted = dir </> "planted.txt"
      writeFile planted "PLANTED-CONTENT-FOR-THE-READ-FILE-SPEC\n"
      (withPendingService "precomp-abs-read" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
          let readFileOf path = do
                let rpcBody = Aeson.object
                      [ "jsonrpc" Aeson..= ("2.0" :: Text)
                      , "id" Aeson..= (1 :: Int)
                      , "method" Aeson..= ("tools/call" :: Text)
                      , "params" Aeson..= Aeson.object
                          [ "name" Aeson..= ("read_file" :: Text)
                          , "arguments" Aeson..= Aeson.object
                              [ "deployment" Aeson..= ("precomp-abs-read" :: Text)
                              , "path" Aeson..= (Text.pack path :: Text)
                              ]
                          ]
                      ]
                req <- buildJsonPost (baseUrl <> "/.mcp") rpcBody
                responseBody <$> httpLbs req mgr
          -- the control: a file of the deployment is read
          control <- readFileOf "qualifies.l4"
          LBS.toStrict control `shouldSatisfy` ("compute_qualifies" `BS.isInfixOf`)
          -- the planted file is reached by no spelling of its absolute path
          -- (the route strips one leading slash, so two slashes used to be an
          -- absolute path again)
          forM_ [planted, "/" <> planted, "//" <> planted] \path -> do
            body <- readFileOf path
            LBS.toStrict body `shouldSatisfy` (not . BS.isInfixOf "PLANTED-CONTENT")
            LBS.toStrict body `shouldSatisfy` BS.isInfixOf "File not found")
        `finally` removePathForcibly dir

    it "a deployment id that is not a plain name reaches nothing outside the store" do
      tmp <- getCanonicalTemporaryDirectory
      dir <- createTempDirectory tmp "jl4-service-deployment-id-spec"
      -- a deployment of its own, in a store this test owns, apart from the service's
      outsideStore <- initStore dir
      BundleStore.saveBundle outsideStore "outside"
        (Map.singleton "planted.l4" "PLANTED-CONTENT-FOR-THE-DEPLOYMENT-ID-SPEC\n")
        (BundleStore.StoredMetadata "v" "2026-01-01T00:00:00Z" Nothing Nothing Nothing)
      -- its absolute path, as the MCP argument that names it
      let outsideId = dir </> "outside"
      (withPendingService "precomp-idguard" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
          let toolCall name arguments = do
                let rpcBody = Aeson.object
                      [ "jsonrpc" Aeson..= ("2.0" :: Text)
                      , "id" Aeson..= (1 :: Int)
                      , "method" Aeson..= ("tools/call" :: Text)
                      , "params" Aeson..= Aeson.object
                          [ "name" Aeson..= (name :: Text)
                          , "arguments" Aeson..= Aeson.object arguments
                          ]
                      ]
                req <- buildJsonPost (baseUrl <> "/.mcp") rpcBody
                LBS.toStrict . responseBody <$> httpLbs req mgr
              readFileOf deployment path = toolCall "read_file"
                [ "deployment" Aeson..= (deployment :: Text)
                , "path" Aeson..= (path :: Text) ]
              listFilesOf deployment = toolCall "list_files"
                [ "deployment" Aeson..= (deployment :: Text) ]
          -- the controls: the deployment's own id works
          control <- readFileOf "precomp-idguard" "qualifies.l4"
          control `shouldSatisfy` ("compute_qualifies" `BS.isInfixOf`)
          controlList <- listFilesOf "precomp-idguard"
          controlList `shouldSatisfy` ("qualifies.l4" `BS.isInfixOf`)
          -- the absolute path of the other deployment names nothing
          readFileOf (Text.pack outsideId) "planted.l4" >>= \body -> do
            body `shouldSatisfy` (not . BS.isInfixOf "PLANTED-CONTENT")
            body `shouldSatisfy` BS.isInfixOf "File not found"
          -- (Two routes are not tried here. The raw .l4 route is a middleware of
          -- defaultMain, not of app, so this harness cannot reach it. For an id
          -- that names nothing, the file browser fails inside its handler, and
          -- testWithApplication rethrows that into the test, so it fails for a
          -- refused id as for an unknown one. Both routes end in functions that
          -- BundleStoreSpec covers: loadSingleFile, as read_file does, and
          -- loadBundle.)
          listFilesOf (Text.pack outsideId) >>= \body ->
            body `shouldSatisfy` (not . BS.isInfixOf "planted.l4"))
        `finally` removePathForcibly dir

    it "GET /deployments/{id}/files rejects path traversal in file param" do
      withPendingService "precomp-traversal2" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/precomp-traversal2/files?file=../metadata.json")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        -- Response should have empty files array (path doesn't match any .l4 file)
        let body = decodeObject (responseBody resp)
        case lookupKey "files" body of
          Just (Aeson.Array files) -> length files `shouldBe` 0
          _ -> pure ()  -- Any non-success is fine

  describe "failed deployment file access" do
    it "GET /deployments/{id}/files returns files for failed deployment" do
      withFailedService "failed-files" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        req <- parseRequest (baseUrl <> "/deployments/failed-files/files")
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        case lookupKey "files" body of
          Just (Aeson.Array files) -> length files `shouldSatisfy` (> 0)
          _ -> expectationFailure "Expected 'files' array in response"

    it "MCP list_files returns files for failed deployment" do
      withFailedService "failed-mcp-list" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let rpcBody = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/call" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "name" Aeson..= ("list_files" :: Text)
                  , "arguments" Aeson..= Aeson.object
                      [ "deployment" Aeson..= ("failed-mcp-list" :: Text)
                      ]
                  ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") rpcBody
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "error" body `shouldBe` Nothing

    it "MCP read_file returns content for failed deployment" do
      withFailedService "failed-mcp-read" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        let rpcBody = Aeson.object
              [ "jsonrpc" Aeson..= ("2.0" :: Text)
              , "id" Aeson..= (1 :: Int)
              , "method" Aeson..= ("tools/call" :: Text)
              , "params" Aeson..= Aeson.object
                  [ "name" Aeson..= ("read_file" :: Text)
                  , "arguments" Aeson..= Aeson.object
                      [ "deployment" Aeson..= ("failed-mcp-read" :: Text)
                      , "path" Aeson..= ("qualifies.l4" :: Text)
                      ]
                  ]
              ]
        req <- buildJsonPost (baseUrl <> "/.mcp") rpcBody
        resp <- httpLbs req mgr
        statusCode' resp `shouldBe` 200
        let body = decodeObject (responseBody resp)
        lookupKey "error" body `shouldBe` Nothing

    it "evaluation on failed deployment returns 500" do
      withFailedService "failed-eval" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "failed-eval" "compute_qualifies"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= True
                , "eats" Aeson..= True
                , "drinks" Aeson..= True
                ]
            ])
        statusCode' resp `shouldBe` 500

  describe "optimistic compilation" do
    it "evaluation on pending deployment returns 200 (compiles within 2s for small file)" do
      withPendingService "precomp-eval" [("qualifies.l4", qualifiesJL4)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "precomp-eval" "compute_qualifies"
          (Aeson.object
            [ "arguments" Aeson..= Aeson.object
                [ "walks" Aeson..= True
                , "eats" Aeson..= True
                , "drinks" Aeson..= True
                ]
            ])
        -- Small file compiles fast enough for the 2s optimistic timeout
        statusCode' resp `shouldSatisfy` (\s -> s == 200 || s == 202)

  -- An EITHER input is read as the schema writes it (card J3, option B): on the
  -- direct path, and through JSONDECODE on the wrapper path, which `pad: {}`
  -- takes. Any other form, a bare value among them, is refused, naming the
  -- input, on every path (review of #779, 2026-11-17).
  describe "reads an EITHER input as {\"LEFT\": [v]} or {\"RIGHT\": [v]}" do
    aroundAll (\k -> withServiceFromSources "either-in" [("either.l4", eitherInputJL4)] (curry k)) do
      let call baseUrl mgr fn args = evalFunction baseUrl mgr "either-in" fn (Aeson.object ["arguments" Aeson..= args])
          side :: Aeson.Value -> Aeson.Value
          side v = Aeson.object ["e" Aeson..= v]
      it "RIGHT and LEFT, on the direct path" \(baseUrl, mgr) -> do
        call baseUrl mgr "side" (side (Aeson.object ["RIGHT" Aeson..= [5 :: Int]])) >>= (`shouldCarry` Answers (Aeson.Number 5))
        call baseUrl mgr "side" (side (Aeson.object ["LEFT" Aeson..= ["x" :: Text]])) >>= (`shouldCarry` Answers (Aeson.Number (-1)))
      it "a field of a record, on the wrapper path" \(baseUrl, mgr) -> do
        let boxed v = Aeson.object ["b" Aeson..= Aeson.object ["v" Aeson..= v], "pad" Aeson..= Aeson.object []]
        call baseUrl mgr "boxed" (boxed (Aeson.object ["RIGHT" Aeson..= [7 :: Int]])) >>= (`shouldCarry` Answers (Aeson.Number 7))
        call baseUrl mgr "boxed" (boxed (Aeson.object ["LEFT" Aeson..= ["x" :: Text]])) >>= (`shouldCarry` Answers (Aeson.Number (-1)))
      -- The wrapper's input record used to declare the input as `MAYBE EITHER
      -- OF STRING, NUMBER`, which does not parse, so these failed.
      it "an EITHER input itself, on the wrapper path: a batch case with a null" \(baseUrl, mgr) -> do
        req <- buildJsonPost (baseUrl <> "/deployments/either-in/functions/side/evaluation/batch")
          (Aeson.object
            [ "outcomes" Aeson..= ([] :: [Text])
            , "cases" Aeson..=
                [ Aeson.object ["@id" Aeson..= (1 :: Int), "e" Aeson..= Aeson.object ["RIGHT" Aeson..= [5 :: Int]], "pad" Aeson..= Aeson.Null]
                , Aeson.object ["@id" Aeson..= (2 :: Int), "e" Aeson..= Aeson.object ["LEFT" Aeson..= ["x" :: Text]], "pad" Aeson..= Aeson.Null]
                ]
            ])
        resp <- httpLbs req mgr
        wireAt resp ["cases"] `shouldBe` Right (Aeson.toJSON
          [ Aeson.object ["@id" Aeson..= (1 :: Int), "value" Aeson..= (5 :: Int)]
          , Aeson.object ["@id" Aeson..= (2 :: Int), "value" Aeson..= (-1 :: Int)]
          ])
      it "refuses an object that is neither form, on the direct path" \(baseUrl, mgr) ->
        call baseUrl mgr "side" (side (Aeson.object ["RIGHT" Aeson..= [1 :: Int, 2]]))
          >>= (`shouldCarry` Refuses "an EITHER is written {\"LEFT\": [value]} or {\"RIGHT\": [value]}")
      -- The reviewer's rule: `WHEN RIGHT amount THEN amount * 0.05`, `OTHERWISE
      -- 50`. A bare 2000 reached it without its side and answered 50, on both
      -- paths, in a batch and through MCP.
      describe "refuses a bare value, or an object with both keys, naming the input" do
        let refusal = "Parameter 'the claim': an EITHER is written {\"LEFT\": [value]} or {\"RIGHT\": [value]}"
            claim v extra = Aeson.object (("the claim" Aeson..= v) : extra)
            bare = Aeson.Number 2000
            both = Aeson.object ["LEFT" Aeson..= ["x" :: Text], "RIGHT" Aeson..= [1 :: Int]]
            wrapped = ["pad" Aeson..= Aeson.object []]
        it "answers the published form, on both paths" \(baseUrl, mgr) -> do
          let right = Aeson.object ["RIGHT" Aeson..= [2000 :: Int]]
          call baseUrl mgr "fee" (claim right []) >>= (`shouldCarry` Answers (Aeson.Number 100))
          call baseUrl mgr "fee" (claim right wrapped) >>= (`shouldCarry` Answers (Aeson.Number 100))
        it "on the direct path" \(baseUrl, mgr) -> do
          call baseUrl mgr "fee" (claim bare []) >>= (`shouldCarry` Refuses refusal)
          call baseUrl mgr "fee" (claim both []) >>= (`shouldCarry` Refuses refusal)
          call baseUrl mgr "fee" (claim (Aeson.String "2000") []) >>= (`shouldCarry` Refuses refusal)
        it "on the wrapper path" \(baseUrl, mgr) -> do
          call baseUrl mgr "fee" (claim bare wrapped) >>= (`shouldCarry` Refuses refusal)
          call baseUrl mgr "fee" (claim both wrapped) >>= (`shouldCarry` Refuses refusal)
        it "in a record's field, on both paths" \(baseUrl, mgr) -> do
          let boxed extra = Aeson.object (("b" Aeson..= Aeson.object ["v" Aeson..= bare]) : extra)
              inField = "Parameter 'b': an EITHER is written"
          call baseUrl mgr "boxed" (boxed []) >>= (`shouldCarry` Refuses inField)
          call baseUrl mgr "boxed" (boxed wrapped) >>= (`shouldCarry` Refuses inField)
        it "in an element of a list" \(baseUrl, mgr) ->
          call baseUrl mgr "total" (Aeson.object ["es" Aeson..= [Aeson.object ["RIGHT" Aeson..= [1 :: Int]], bare]])
            >>= (`shouldCarry` Refuses "Parameter 'es': an EITHER is written")
        it "in a batch case" \(baseUrl, mgr) -> do
          req <- buildJsonPost (baseUrl <> "/deployments/either-in/functions/fee/evaluation/batch")
            (Aeson.object
              [ "outcomes" Aeson..= ([] :: [Text])
              , "cases" Aeson..=
                  [ Aeson.object ["@id" Aeson..= (1 :: Int), "the claim" Aeson..= bare]
                  , Aeson.object ["@id" Aeson..= (2 :: Int), "the claim" Aeson..= bare, "pad" Aeson..= Aeson.Null]
                  , Aeson.object ["@id" Aeson..= (3 :: Int), "the claim" Aeson..= Aeson.object ["RIGHT" Aeson..= [2000 :: Int]]]
                  ]
              ])
          resp <- httpLbs req mgr
          wireAt resp ["cases"] `shouldBe` Right (Aeson.toJSON
            [ Aeson.object ["@id" Aeson..= (1 :: Int), "@error" Aeson..= refusal]
            , Aeson.object ["@id" Aeson..= (2 :: Int), "@error" Aeson..= refusal]
            , Aeson.object ["@id" Aeson..= (3 :: Int), "value" Aeson..= (100 :: Int)]
            ])
        it "in an MCP tool call" \(baseUrl, mgr) -> do
          called <- mcpRpc baseUrl mgr "either-in" "tools/call" $ Aeson.object
            ["name" Aeson..= ("fee" :: Text), "arguments" Aeson..= claim bare []]
          fmap fst (mcpPayloadText =<< called) `shouldBe` Just True
          fmap (Text.isInfixOf "an EITHER is written" . snd) (mcpPayloadText =<< called) `shouldBe` Just True
        it "still calls a missing, null or {} EITHER input missing" \(baseUrl, mgr) -> do
          let missing = "Parameter 'the claim': missing required parameter"
          call baseUrl mgr "fee" (Aeson.object []) >>= (`shouldCarry` Refuses missing)
          call baseUrl mgr "fee" (claim Aeson.Null []) >>= (`shouldCarry` Refuses missing)
          call baseUrl mgr "fee" (claim (Aeson.object []) []) >>= (`shouldCarry` Refuses missing)

  -- A constructor that carries fields is read as {"Card": {its fields}}, and
  -- one that carries none as its name (wire-form card J1, option A; HATBOX,
  -- Meng, 2026-11-18). Any other form, the bare name of a constructor that
  -- carries fields among them, is refused, naming the input, on every path.
  describe "reads a constructor that carries data as {\"Card\": {its fields}}" do
    aroundAll (\k -> withServiceFromSources "tagged-in" [("tagged.l4", taggedInputJL4)] (curry k)) do
      let call baseUrl mgr fn args = evalFunction baseUrl mgr "tagged-in" fn (Aeson.object ["arguments" Aeson..= args])
          pay v extra = Aeson.object (("p" Aeson..= v) : extra)
          wrapped = ["pad" Aeson..= Aeson.object []]
          card = Aeson.object ["Card" Aeson..= Aeson.object ["card fee" Aeson..= (2 :: Int)]]
          bare = "Parameter 'p': the constructor `Card` carries fields, so it is written {\"Card\": {its fields}}"
          malformed = "Parameter 'p': a `Payment` is the name of a constructor that carries no fields (Cash) or {\"<constructor>\": {its fields}} for one that does (Card, Voucher)"
      it "answers the tagged form and a fieldless name, on both paths" \(baseUrl, mgr) -> do
        forM_ [[], wrapped] \extra -> do
          call baseUrl mgr "fee for" (pay card extra) >>= (`shouldCarry` Answers (Aeson.Number 2))
          call baseUrl mgr "fee for" (pay (Aeson.String "Cash") extra) >>= (`shouldCarry` Answers (Aeson.Number 0))
      it "gives a constructor whose fields are all MAYBE as {\"Voucher\": {}}" \(baseUrl, mgr) ->
        call baseUrl mgr "fee for" (pay (Aeson.object ["Voucher" Aeson..= Aeson.object []]) [])
          >>= (`shouldCarry` Answers (Aeson.Number 1))
      it "refuses the bare name of a constructor that carries fields, on both paths" \(baseUrl, mgr) ->
        forM_ [[], wrapped] \extra ->
          call baseUrl mgr "fee for" (pay (Aeson.String "Card") extra) >>= (`shouldCarry` Refuses bare)
      it "refuses a malformed object, on both paths" \(baseUrl, mgr) ->
        forM_ [ Aeson.object ["card fee" Aeson..= (2 :: Int)]
              , Aeson.object ["Cash" Aeson..= Aeson.object []]
              , Aeson.object ["Card" Aeson..= Aeson.object ["card fee" Aeson..= (2 :: Int)], "Cash" Aeson..= Aeson.object []]
              ] \v -> forM_ [[], wrapped] \extra ->
          call baseUrl mgr "fee for" (pay v extra) >>= (`shouldCarry` Refuses malformed)
      it "in a batch case and an MCP tool call" \(baseUrl, mgr) -> do
        req <- buildJsonPost (baseUrl <> "/deployments/tagged-in/functions/fee%20for/evaluation/batch")
          (Aeson.object
            [ "outcomes" Aeson..= ([] :: [Text])
            , "cases" Aeson..=
                [ Aeson.object ["@id" Aeson..= (1 :: Int), "p" Aeson..= card]
                , Aeson.object ["@id" Aeson..= (2 :: Int), "p" Aeson..= card, "pad" Aeson..= Aeson.Null]
                , Aeson.object ["@id" Aeson..= (3 :: Int), "p" Aeson..= Aeson.String "Card"]
                ]
            ])
        resp <- httpLbs req mgr
        wireAt resp ["cases"] `shouldBe` Right (Aeson.toJSON
          [ Aeson.object ["@id" Aeson..= (1 :: Int), "value" Aeson..= (2 :: Int)]
          , Aeson.object ["@id" Aeson..= (2 :: Int), "value" Aeson..= (2 :: Int)]
          , Aeson.object ["@id" Aeson..= (3 :: Int), "@error" Aeson..= bare]
          ])
        called <- mcpRpc baseUrl mgr "tagged-in" "tools/call" $ Aeson.object
          ["name" Aeson..= ("fee-for" :: Text), "arguments" Aeson..= pay card []]
        fmap (Text.isInfixOf "\"value\":2" . snd) (mcpPayloadText =<< called) `shouldBe` Just True
      -- JSONDECODE, which the wrapper path reads with, used to take a type with
      -- a constructor named like it for a record.
      it "reads a type with a constructor named like it, on both paths" \(baseUrl, mgr) ->
        forM_ [[], wrapped] \extra -> do
          let v x = Aeson.object (("v" Aeson..= x) : extra)
          call baseUrl mgr "verdict" (v (Aeson.object ["Verdict" Aeson..= Aeson.object ["reason" Aeson..= ("ok" :: Text)]])) >>= (`shouldCarry` Answers (Aeson.Number 1))
          call baseUrl mgr "verdict" (v (Aeson.String "None")) >>= (`shouldCarry` Answers (Aeson.Number 0))
      it "in a record's field and a list's element" \(baseUrl, mgr) -> do
        call baseUrl mgr "boxed fee" (Aeson.object ["b" Aeson..= Aeson.object ["p" Aeson..= card]]) >>= (`shouldCarry` Answers (Aeson.Number 2))
        call baseUrl mgr "boxed fee" (Aeson.object ["b" Aeson..= Aeson.object ["p" Aeson..= Aeson.String "Card"]])
          >>= (`shouldCarry` Refuses "Parameter 'b': the constructor `Card` carries fields")
        call baseUrl mgr "total fee" (Aeson.object ["ps" Aeson..= [card, Aeson.String "Cash", card]]) >>= (`shouldCarry` Answers (Aeson.Number 4))
      -- The schema says so: a oneOf of the names and the tagged constructors
      -- (MULLET), on the function's schema and in MCP's tools/list, where a
      -- field's name is hyphenated and read back.
      it "publishes the oneOf, and MCP reads a hyphenated field back" \(baseUrl, mgr) -> do
        fnResp <- (`httpLbs` mgr) =<< parseRequest (baseUrl <> "/deployments/tagged-in/functions/fee%20for")
        let pSchema = wireAt fnResp ["parameters", "properties", "p"]
            oneOf = case pSchema of
              Right (Aeson.Object o) -> Aeson.KeyMap.lookup "oneOf" o
              _ -> Nothing
        fmap (\case Aeson.Array a -> length a; _ -> 0) oneOf `shouldBe` Just 2
        listed <- mcpRpc baseUrl mgr "tagged-in" "tools/list" (Aeson.object [])
        let tool = case listed of
              Just (Aeson.Object r) | Just (Aeson.Array ts) <- Aeson.KeyMap.lookup "tools" r ->
                [ t | Aeson.Object t <- toList ts, Aeson.KeyMap.lookup "name" t == Just (Aeson.String "fee-for") ]
              _ -> []
        show tool `shouldSatisfy` List.isInfixOf "card-fee"
        called <- mcpRpc baseUrl mgr "tagged-in" "tools/call" $ Aeson.object
          ["name" Aeson..= ("fee-for" :: Text), "arguments" Aeson..= Aeson.object ["p" Aeson..= Aeson.object ["Card" Aeson..= Aeson.object ["card-fee" Aeson..= (3 :: Int)]]]]
        fmap (Text.isInfixOf "\"value\":3" . snd) (mcpPayloadText =<< called) `shouldBe` Just True

  -- A record is an object of its fields. A value that is not one used to reach
  -- the rule on the direct path as a value its type does not allow, where
  -- JSONDECODE, on the wrapper path, refused it; it is refused before routing
  -- now, naming the input, on both paths (assumed, not ruled; review of #779,
  -- 2026-11-19).
  describe "refuses a record input that is not an object" do
    aroundAll (\k -> withServiceFromSources "record-form" [("pair.l4", recordFormJL4)] (curry k)) do
      let call baseUrl mgr args = evalFunction baseUrl mgr "record-form" "pair sum" (Aeson.object ["arguments" Aeson..= args])
          wrapped = ["pad" Aeson..= Aeson.object []]
          notObject = "Parameter 'p': a `Pair` is an object of its fields (left, right)"
      it "on both paths, for a string, a number and an array" \(baseUrl, mgr) ->
        forM_ [[], wrapped] \extra -> do
          forM_ [Aeson.String "x", Aeson.Number 5, Aeson.toJSON [1 :: Int, 2]] \v ->
            call baseUrl mgr (Aeson.object (("p" Aeson..= v) : extra)) >>= (`shouldCarry` Refuses notObject)
          call baseUrl mgr (Aeson.object (("p" Aeson..= Aeson.object ["left" Aeson..= (2 :: Int), "right" Aeson..= (3 :: Int)]) : extra))
            >>= (`shouldCarry` Answers (Aeson.Number 5))
      it "in a record's field" \(baseUrl, mgr) -> do
        let held v = evalFunction baseUrl mgr "record-form" "held sum" (Aeson.object ["arguments" Aeson..= Aeson.object ["h" Aeson..= Aeson.object ["q" Aeson..= v]]])
        held (Aeson.String "x") >>= (`shouldCarry` Refuses "Parameter 'h': a `Pair` is an object of its fields (left, right)")
        held (Aeson.object ["left" Aeson..= (2 :: Int), "right" Aeson..= (3 :: Int)]) >>= (`shouldCarry` Answers (Aeson.Number 5))

  -- An enumeration, a type none of whose constructors carries fields, is the
  -- name of one of them. A name it does not have was refused on the direct
  -- path only, and a number or a boolean reached the rule as it stood on both,
  -- which answered it from its OTHERWISE; it is refused before routing now,
  -- naming the input, on both paths (review of #779, 2026-11-21).
  describe "refuses a value of an enumeration that is not one of its names" do
    aroundAll (\k -> withServiceFromSources "enum-form" [("party.l4", enumFormJL4)] (curry k)) do
      let call baseUrl mgr fn args = evalFunction baseUrl mgr "enum-form" fn (Aeson.object ["arguments" Aeson..= args])
          wrapped = ["pad" Aeson..= Aeson.object []]
          notParty input = "Parameter '" <> input <> "': a `Party` is one of the strings \"Landlord\", \"Tenant\", the names of its constructors"
          refused = [Aeson.String "Lodger", Aeson.Number 5, Aeson.Bool True, Aeson.object ["x" Aeson..= (1 :: Int)]]
      it "answers each of its names, on both paths" \(baseUrl, mgr) ->
        forM_ [[], wrapped] \extra -> do
          let given input v = Aeson.object ((input Aeson..= v) : extra)
          call baseUrl mgr "who pays" (given "p" (Aeson.String "Landlord")) >>= (`shouldCarry` Answers (Aeson.Number 1))
          call baseUrl mgr "who pays" (given "p" (Aeson.String "Tenant")) >>= (`shouldCarry` Answers (Aeson.Number 2))
          -- JSONDECODE, on the wrapper path, took Tone for a type with one
          -- constructor named like it, and refused "Loud"
          call baseUrl mgr "tone" (given "t" (Aeson.String "Tone")) >>= (`shouldCarry` Answers (Aeson.Number 1))
          call baseUrl mgr "tone" (given "t" (Aeson.String "Loud")) >>= (`shouldCarry` Answers (Aeson.Number 2))
          call baseUrl mgr "waiver" (given "w" (Aeson.String "Signed Waiver")) >>= (`shouldCarry` Answers (Aeson.Number 1))
      it "refuses a name it does not have, a number, a boolean and an object, on both paths" \(baseUrl, mgr) ->
        forM_ [[], wrapped] \extra -> do
          let given input v = Aeson.object ((input Aeson..= v) : extra)
          forM_ refused \v ->
            call baseUrl mgr "who pays" (given "p" v) >>= (`shouldCarry` Refuses (notParty "p"))
          forM_ [Aeson.String "Quiet", Aeson.Number 5] \v ->
            call baseUrl mgr "tone" (given "t" v)
              >>= (`shouldCarry` Refuses "Parameter 't': a `Tone` is one of the strings \"Tone\", \"Loud\", the names of its constructors")
          forM_ [Aeson.String "Unsigned", Aeson.Number 5] \v ->
            call baseUrl mgr "waiver" (given "w" v)
              >>= (`shouldCarry` Refuses "Parameter 'w': a `Signed Waiver` is the string \"Signed Waiver\", the name of its constructor")
      it "in a record's field, a list's element and a MAYBE, on both paths" \(baseUrl, mgr) -> do
        forM_ [[], wrapped] \extra -> do
          let given input v = Aeson.object ((input Aeson..= v) : extra)
          call baseUrl mgr "lease payer" (given "l" (Aeson.object ["payer" Aeson..= ("Tenant" :: Text)])) >>= (`shouldCarry` Answers (Aeson.Number 2))
          forM_ refused \v -> do
            call baseUrl mgr "lease payer" (given "l" (Aeson.object ["payer" Aeson..= v])) >>= (`shouldCarry` Refuses (notParty "l"))
            call baseUrl mgr "first party" (given "ps" (Aeson.toJSON [Aeson.String "Landlord", v])) >>= (`shouldCarry` Refuses (notParty "ps"))
            call baseUrl mgr "maybe party" (given "mp" v) >>= (`shouldCarry` Refuses (notParty "mp"))
          call baseUrl mgr "maybe party" (given "mp" (Aeson.String "Tenant")) >>= (`shouldCarry` Answers (Aeson.Number 2))
          call baseUrl mgr "maybe party" (given "mp" Aeson.Null) >>= (`shouldCarry` Answers (Aeson.Number 0))
        -- a LIST input fails on the wrapper path whatever its elements (a
        -- limit of the wrapper, in the design note), so it is answered on the
        -- direct path only
        call baseUrl mgr "first party" (Aeson.object ["ps" Aeson..= [Aeson.String "Tenant", Aeson.String "Landlord"]]) >>= (`shouldCarry` Answers (Aeson.Number 2))
      it "refuses a name a type with a constructor that carries fields does not have, on both paths" \(baseUrl, mgr) ->
        forM_ [[], wrapped] \extra ->
          call baseUrl mgr "payment" (Aeson.object (("pay" Aeson..= Aeson.String "Cheque") : extra))
            >>= (`shouldCarry` Refuses "Parameter 'pay': a `Payment` is the name of a constructor that carries no fields (Cash) or {\"<constructor>\": {its fields}} for one that does (Card)")

  -- A value of a basic type that JSONDECODE refuses, which the wrapper path
  -- reads its inputs with, is refused before routing, naming the input: the
  -- direct path passed it to the rule as it stood, so "TRUE" for a BOOLEAN
  -- stopped on an internal type error and 5 for a STRING was answered 5. What
  -- JSONDECODE reads the direct path reads the same way (assumed, not ruled;
  -- review of #779, 2026-11-21).
  describe "refuses a value of a basic type that JSONDECODE refuses" do
    aroundAll (\k -> withServiceFromSources "scalar-form" [("scalars.l4", scalarFormJL4)] (curry k)) do
      let call baseUrl mgr fn args = evalFunction baseUrl mgr "scalar-form" fn (Aeson.object ["arguments" Aeson..= args])
          wrapped = ["pad" Aeson..= Aeson.object []]
          paths = [[], wrapped]
          given extra input v = Aeson.object ((input Aeson..= v) : extra)
          str :: Text -> Aeson.Value
          str = Aeson.String
          notBoolean input = "Parameter '" <> input <> "': a BOOLEAN is true or false"
          notNumber input = "Parameter '" <> input <> "': a NUMBER is a number, such as 5 or 2.5"
          notString input = "Parameter '" <> input <> "': a STRING is a string, in quotes"
      it "at the top level, on both paths" \(baseUrl, mgr) ->
        forM_ paths \extra -> do
          forM_ [str "TRUE", Aeson.Number 1, Aeson.object ["x" Aeson..= (1 :: Int)]] \v ->
            call baseUrl mgr "flag" (given extra "b" v) >>= (`shouldCarry` Refuses (notBoolean "b"))
          forM_ [str "5", Aeson.Bool True] \v ->
            call baseUrl mgr "plus one" (given extra "n" v) >>= (`shouldCarry` Refuses (notNumber "n"))
          forM_ [Aeson.Number 5, Aeson.Bool True] \v ->
            call baseUrl mgr "echo" (given extra "s" v) >>= (`shouldCarry` Refuses (notString "s"))
          call baseUrl mgr "day of" (given extra "d" (Aeson.Number 20260131))
            >>= (`shouldCarry` Refuses "Parameter 'd': a DATE is a string such as \"2026-01-31\"")
          call baseUrl mgr "day of" (given extra "d" (str "2026-13-45"))
            >>= (`shouldCarry` Refuses "Parameter 'd': could not read \"2026-13-45\" as a DATE, a string such as \"2026-01-31\"")
          call baseUrl mgr "clock" (given extra "t" (Aeson.Number 1030))
            >>= (`shouldCarry` Refuses "Parameter 't': a TIME is a string such as \"14:30:00\" or \"14:30\"")
          call baseUrl mgr "clock" (given extra "t" (str "25:99"))
            >>= (`shouldCarry` Refuses "Parameter 't': could not read \"25:99\" as a TIME")
          call baseUrl mgr "when" (given extra "w" (Aeson.Number 1))
            >>= (`shouldCarry` Refuses "Parameter 'w': a DATETIME is a string such as \"2026-01-31T14:30:00Z\"")
          call baseUrl mgr "when" (given extra "w" (str "2026-01-3110:30"))
            >>= (`shouldCarry` Refuses "Parameter 'w': could not read \"2026-01-3110:30\" as a DATETIME")
      it "in a record's field, a list's element and a MAYBE, and a LIST that is not an array, on both paths" \(baseUrl, mgr) ->
        forM_ paths \extra -> do
          call baseUrl mgr "held flag" (given extra "h" (Aeson.object ["f" Aeson..= str "TRUE", "t" Aeson..= str "10:30", "w" Aeson..= str "2026-01-31T10:30:00Z"]))
            >>= (`shouldCarry` Refuses (notBoolean "h"))
          call baseUrl mgr "total" (given extra "ns" (Aeson.toJSON [Aeson.Number 1, str "2"])) >>= (`shouldCarry` Refuses (notNumber "ns"))
          call baseUrl mgr "maybe echo" (given extra "m" (Aeson.Number 5)) >>= (`shouldCarry` Refuses (notString "m"))
          forM_ [Aeson.Number 5, Aeson.object ["x" Aeson..= (1 :: Int)]] \v ->
            call baseUrl mgr "total" (given extra "ns" v) >>= (`shouldCarry` Refuses "Parameter 'ns': a LIST is an array")
      it "answers what JSONDECODE reads, the same on both paths" \(baseUrl, mgr) -> do
        forM_ paths \extra -> do
          call baseUrl mgr "flag" (given extra "b" (Aeson.Bool True)) >>= (`shouldCarry` Answers (Aeson.Number 1))
          call baseUrl mgr "plus one" (given extra "n" (Aeson.Number 2.5)) >>= (`shouldCarry` Answers (Aeson.Number 3.5))
          call baseUrl mgr "echo" (given extra "s" (str "a")) >>= (`shouldCarry` Answers (str "a"))
          -- the direct path read "31/01/2026" as the text, and the wrapper as a DATE
          call baseUrl mgr "day of" (given extra "d" (str "31/01/2026")) >>= (`shouldCarry` Answers (str "2026-01-31"))
          call baseUrl mgr "maybe echo" (given extra "m" Aeson.Null) >>= (`shouldCarry` Answers (str "none"))
          -- a TIME and a DATETIME in a record's field, as the wrapper path
          -- cannot take one at the top level (a limit in the design note): the
          -- direct path dropped the half second, and stopped on the offset as
          -- an unknown timezone
          let held = Aeson.object ["f" Aeson..= True, "t" Aeson..= str "10:30:15.5", "w" Aeson..= str "2026-01-31T10:30:00+08:00"]
          call baseUrl mgr "held time" (given extra "h" held) >>= (`shouldCarry` Answers (str "10:30:15.5"))
          call baseUrl mgr "held when" (given extra "h" held) >>= (`shouldCarry` Answers (str "2026-01-31 02:30:00 UTC"))
        call baseUrl mgr "total" (Aeson.object ["ns" Aeson..= [1, 2 :: Int]]) >>= (`shouldCarry` Answers (Aeson.Number 3))
      -- JSONDECODE reads the forms the direct path read with parsers of its
      -- own, so none of them is refused, among them the service's own answer
      -- for a DATETIME; the wrapper reads a DATE at the top level with TODATE,
      -- so it is given the date as JSONDECODE reads it (assumed, not ruled;
      -- review of #779, 2026-11-21)
      it "reads the forms the direct path read, the same on both paths" \(baseUrl, mgr) ->
        forM_ paths \extra -> do
          call baseUrl mgr "day of" (given extra "d" (str "2026-1-5")) >>= (`shouldCarry` Answers (str "2026-01-05"))
          call baseUrl mgr "day of" (given extra "d" (str "2026-01-31T10:30:00Z")) >>= (`shouldCarry` Answers (str "2026-01-31"))
          let held t w = Aeson.object ["f" Aeson..= True, "t" Aeson..= str t, "w" Aeson..= str w]
          call baseUrl mgr "held time" (given extra "h" (held "10:30:00Z" "2026-01-31 10:30:00 UTC")) >>= (`shouldCarry` Answers (str "10:30:00"))
          forM_ ["2026-01-31 10:30:00 UTC", "2026-01-31 10:30", "2026-01-31T10:30:00", "2026-01-31 18:30:00 Asia/Singapore"] \w ->
            call baseUrl mgr "held when" (given extra "h" (held "10:30" w)) >>= (`shouldCarry` Answers (str "2026-01-31 10:30:00 UTC"))
      -- A TIME followed by an offset is the clock as written, whichever side
      -- of UTC the offset is, as http-json.md says; a DATETIME followed by
      -- one is the instant it names (review of #779, 2026-11-25, which found
      -- "-05:00" refused after a TIME where "+08:00" was read)
      it "reads a TIME followed by an offset of either sign as the clock written, on both paths" \(baseUrl, mgr) -> do
        let offsets = ["14:30:00+08:00", "14:30:00-05:00", "14:30:00+00:00", "14:30:00-00:00", "14:30:00Z", "14:30:00+0800", "14:30:00-0500", "14:30-05:00"]
            held t w = Aeson.object ["f" Aeson..= True, "t" Aeson..= str t, "w" Aeson..= str w]
        -- the wrapper path cannot take a TIME at the top level (a limit in the
        -- design note), so the top level is asked of the direct path only
        forM_ offsets \t ->
          call baseUrl mgr "clock" (Aeson.object ["t" Aeson..= str t]) >>= (`shouldCarry` Answers (str "14:30:00"))
        forM_ paths \extra -> do
          forM_ offsets \t ->
            call baseUrl mgr "held time" (given extra "h" (held t "2026-01-31T10:30:00Z")) >>= (`shouldCarry` Answers (str "14:30:00"))
          forM_ ["14:30:00-05", "14:30:00+05"] \t ->
            call baseUrl mgr "held time" (given extra "h" (held t "2026-01-31T10:30:00Z"))
              >>= (`shouldCarry` Refuses ("could not read " <> Text.pack (show t) <> " as a TIME"))
          forM_ [("2026-01-31T10:30:00-05:00", "2026-01-31 15:30:00 UTC"), ("2026-01-31T10:30:00-00:00", "2026-01-31 10:30:00 UTC"), ("2026-01-31T10:30:00+08:00", "2026-01-31 02:30:00 UTC")] \(w, answer) ->
            call baseUrl mgr "held when" (given extra "h" (held "10:30" w)) >>= (`shouldCarry` Answers (str answer))

  -- A type whose only constructor is named like it and carries fields is what
  -- DECLARE T HAS declares, to the evaluator, so JSONDECODE reads it as a
  -- record; the schemas and the direct path read it so too, and every path
  -- reads the one form, its fields alone (assumed, not ruled; review of #779,
  -- 2026-11-19, which found it published tagged and refused by JSONDECODE).
  describe "reads a type whose only constructor is named like it as a record" do
    aroundAll (\k -> withServiceFromSources "record-like" [("refund.l4", recordLikeJL4)] (curry k)) do
      let call baseUrl mgr fn args = evalFunction baseUrl mgr "record-like" fn (Aeson.object ["arguments" Aeson..= args])
          refund v extra = Aeson.object (("r" Aeson..= v) : extra)
          wrapped = ["pad" Aeson..= Aeson.object []]
          fields = Aeson.object ["amount" Aeson..= (40 :: Int)]
          tagged = Aeson.object ["Deposit Refund" Aeson..= fields]
          notObject = "Parameter 'r': a `Deposit Refund` is an object of its fields (amount)"
      it "answers its fields alone, on both paths" \(baseUrl, mgr) ->
        forM_ [[], wrapped] \extra ->
          call baseUrl mgr "refund amount" (refund fields extra) >>= (`shouldCarry` Answers (Aeson.Number 40))
      it "refuses the tagged form, as a record sent in its envelope is, on both paths" \(baseUrl, mgr) -> do
        call baseUrl mgr "refund amount" (refund tagged []) >>= (`shouldCarry` Refuses "Parameter 'r': missing required parameter")
        call baseUrl mgr "refund amount" (refund tagged wrapped) >>= (`shouldCarry` Refuses "Missing required field 'amount' in JSON object")
      it "refuses its bare name, as a record that is not an object is, naming the input on both paths" \(baseUrl, mgr) ->
        forM_ [[], wrapped] \extra ->
          call baseUrl mgr "refund amount" (refund (Aeson.String "Deposit Refund") extra) >>= (`shouldCarry` Refuses notObject)
      it "publishes it as a record, its fields alone, and answers it as a record is answered" \(baseUrl, mgr) -> do
        fnResp <- (`httpLbs` mgr) =<< parseRequest (baseUrl <> "/deployments/record-like/functions/refund%20amount")
        let keysAt path = case wireAt fnResp path of
              Right (Aeson.Object o) -> Just (map Aeson.Key.toText (Aeson.KeyMap.keys o))
              _ -> Nothing
        keysAt ["parameters", "properties", "r", "properties"] `shouldBe` Just ["amount"]
        wireAt fnResp ["parameters", "properties", "r", "required"] `shouldBe` Right (Aeson.toJSON ["amount" :: Text])
        -- the answer keeps the envelope a record's has (card J2, not built)
        call baseUrl mgr "refund of" (Aeson.object ["n" Aeson..= (40 :: Int)])
          >>= (`shouldCarry` Answers (Aeson.object ["Deposit Refund" Aeson..= fields]))

  -- A type whose only constructor is named like it and carries no fields is
  -- published as its name, and JSONDECODE, which the fallback path reads with,
  -- reads that name too, so both paths answer it (assumed, not ruled; review
  -- of #779, 2026-11-19).
  describe "reads a fieldless type named like its constructor as its name" do
    aroundAll (\k -> withServiceFromSources "unit" [("unit.l4", unitJL4)] (curry k)) do
      let call baseUrl mgr fn args = evalFunction baseUrl mgr "unit" fn (Aeson.object ["arguments" Aeson..= args])
      it "on both paths, and answers it as its name" \(baseUrl, mgr) -> do
        forM_ [[], ["pad" Aeson..= Aeson.object []]] \extra ->
          call baseUrl mgr "takes unit" (Aeson.object (("u" Aeson..= Aeson.String "Unit") : extra))
            >>= (`shouldCarry` Answers (Aeson.Number 1))
        call baseUrl mgr "gives unit" (Aeson.object ["n" Aeson..= (1 :: Int)])
          >>= (`shouldCarry` Answers (Aeson.String "Unit"))

  -- A type that takes a type is read with what it is given in place of its
  -- parameters. The direct path read each of these; JSONDECODE, which the
  -- fallback path reads with, decoded every one to NOTHING (review of #779,
  -- 2026-11-20).
  describe "reads a type that takes a type, as the schemas publish it" do
    aroundAll (\k -> withServiceFromSources "type-params" [("params.l4", typeParamsJL4)] (curry k)) do
      let call baseUrl mgr fn args = evalFunction baseUrl mgr "type-params" fn (Aeson.object ["arguments" Aeson..= args])
          bothPaths = [[], ["pad" Aeson..= Aeson.object []]]
          number = Aeson.Number
          cases =
            [ ("holding amount", "h", Aeson.object ["amount" Aeson..= (5 :: Int)], number 5)
            , ("box value", "b", Aeson.object ["value" Aeson..= (5 :: Int)], number 5)
            , ("pick value", "p", Aeson.object ["Take" Aeson..= Aeson.object ["item" Aeson..= (5 :: Int)]], number 5)
            , ("pick value", "p", Aeson.String "Skip", number 0)
            , ("bag total", "g", Aeson.object ["items" Aeson..= [1, 2 :: Int]], number 3)
            , ("opt value", "o", Aeson.object ["inner" Aeson..= (5 :: Int)], number 5)
              -- a null takes the fallback path with or without the pad
            , ("opt value", "o", Aeson.object ["inner" Aeson..= Aeson.Null], number (-1))
            ]
      it "answers each form on both paths" \(baseUrl, mgr) ->
        forM_ cases \(fn, input, v, answer) -> forM_ bothPaths \extra ->
          call baseUrl mgr fn (Aeson.object ((Aeson.Key.fromText input Aeson..= v) : extra)) >>= (`shouldCarry` Answers answer)
      it "publishes a record of its fields, and a type with a constructor that carries data as a oneOf" \(baseUrl, mgr) -> do
        let paramAt fn path = do
              resp <- (`httpLbs` mgr) =<< parseRequest (baseUrl <> "/deployments/type-params/functions/" <> fn)
              pure (wireAt resp (["parameters", "properties"] <> path))
            keysOf = \case
              Right (Aeson.Object o) -> Just (map Aeson.Key.toText (Aeson.KeyMap.keys o))
              _ -> Nothing
        (keysOf <$> paramAt "holding%20amount" ["h", "properties"]) `shouldReturn` Just ["amount"]
        (either (const False) (const True) <$> paramAt "pick%20value" ["p", "oneOf"]) `shouldReturn` True

  -- What such a type is given is a type like any other, so what stands in its
  -- place is read by its kind: a DATE from its string, a MAYBE as a JUST or a
  -- NOTHING, an enumeration by its constructor's name. The direct path looked up
  -- a field's type as it is declared, `content IS AN a`, and passed the value on
  -- as JSON reads it: a DATE and an enumeration as strings, a MAYBE NUMBER as a
  -- bare number, and a record or a list it refused. A CONSIDER on such a value
  -- found no branch, and one that ends in OTHERWISE, as `sealed colour` does,
  -- answered it.
  describe "reads what a type is given by its kind" do
    aroundAll (\k -> withServiceFromSources "type-arguments" [("arguments.l4", typeArgumentsJL4)] (curry k)) do
      let call baseUrl mgr fn v extra = evalFunction baseUrl mgr "type-arguments" fn
            (Aeson.object ["arguments" Aeson..= Aeson.object (("s" Aeson..= v) : extra)])
          sealed v = Aeson.object ["content" Aeson..= (v :: Aeson.Value)]
          wrapped = ["pad" Aeson..= Aeson.object []]
          day = Aeson.String "2020-01-15"
          number = Aeson.Number
      -- The wrapper path reads these with JSONDECODE, which puts in what the
      -- type is given; they answer alike on both.
      forM_
        [ ("sealed maybe", sealed (number 5), 5)
          -- a null takes the wrapper path with or without the pad
        , ("sealed maybe", sealed Aeson.Null, 0)
        , ("sealed colour", sealed (Aeson.String "Green"), 2)
        , ("sealed point", sealed (Aeson.object ["x" Aeson..= (7 :: Int)]), 7)
        , ("sealed numbers", sealed (Aeson.toJSON [7, 8 :: Int]), 7)
        ] \(fn, v, answer) ->
          it (Text.unpack fn <> " " <> LBS8.unpack (Aeson.encode v) <> ": answers " <> show answer <> ", on both paths") \(baseUrl, mgr) ->
            forM_ [[], wrapped] \extra ->
              call baseUrl mgr fn v extra >>= (`shouldCarry` Answers (number answer))
      -- On the direct path only: the wrapper path applies TODATE to an input
      -- whose type has one argument that ends in a DATE, which #1112 mends.
      forM_
        [ ("sealed date", sealed day, 2020)
        , ("sealed time", sealed (Aeson.String "14:30"), 14)
        , ("sealed datetime", sealed (Aeson.String "2026-01-31T14:30:00Z"), 2026)
        , ("sealed dates", sealed (Aeson.toJSON [day]), 2020)
        , ("sealed sealed date", sealed (sealed day), 2020)
        , ("wrapped date", Aeson.object ["inner" Aeson..= sealed day], 2020)
        , ("taken date", Aeson.object ["Take" Aeson..= Aeson.object ["item" Aeson..= day]], 2020)
          -- each parameter by its place
        , ("labelled date", Aeson.object ["label" Aeson..= (5 :: Int), "value" Aeson..= day], 2025)
        ] \(fn, v, answer) ->
          it (Text.unpack fn <> " " <> LBS8.unpack (Aeson.encode v) <> ": answers " <> show answer) \(baseUrl, mgr) ->
            call baseUrl mgr fn v [] >>= (`shouldCarry` Answers (number answer))
      it "refuses a value that is not of the type given, naming the input" \(baseUrl, mgr) -> do
        call baseUrl mgr "sealed date" (sealed (Aeson.String "garbage")) []
          >>= (`shouldCarry` Refuses "Parameter 's': could not read \"garbage\" as a DATE")
        call baseUrl mgr "sealed numbers" (sealed (Aeson.toJSON ["seven" :: Text])) []
          >>= (`shouldCarry` Refuses "Parameter 's': a NUMBER is a number")

  describe "compiler" do
    it "compiles valid L4 sources" do
      logger <- newLogger False
      let sources = Map.singleton "qualifies.l4" qualifiesJL4
      result <- compileBundle logger "test" sources
      case result of
        Left err -> expectationFailure ("Compilation failed: " <> Text.unpack err)
        Right (fns, meta) -> do
          Map.size fns `shouldSatisfy` (> 0)
          length meta.metaFunctions `shouldSatisfy` (> 0)
          Text.length meta.metaVersion `shouldBe` 64  -- SHA-256 hex

    it "says why a source does not parse, to the caller and in the log" do
      -- A file that does not parse has no check result at all, so the reason
      -- is not among the type errors; it used to be said nowhere ("Typecheck
      -- failed", and a warning that named the file and nothing else).
      (logPath, h) <- openTempFile' "jl4-service-parse-error"
      logger <- newLoggerTo h False
      result <- compileBundle logger "test" (Map.singleton "broken.l4" (qualifiesJL4 <> "\nDECIDE ( IS\n"))
      hClose h
      logLines <- Maybe.mapMaybe Aeson.decodeStrict . BS8.lines <$> BS.readFile logPath
      removePathForcibly logPath
      case result of
        Left err -> do
          err `shouldSatisfy` ("broken.l4" `Text.isInfixOf`)
          err `shouldSatisfy` ("unexpected (" `Text.isInfixOf`)
        Right _ -> expectationFailure "A source that does not parse was compiled"
      errorsLoggedFor "test" "broken.l4" logLines `shouldSatisfy` any ("unexpected (" `Text.isInfixOf`)

    -- An input and a record field typed with the same imported synonym for a
    -- MAYBE are both optional. The field was read with every module's
    -- declarations, the input with the importing module's alone, so the input
    -- was required.
    it "reads an imported synonym for a MAYBE alike for an input and for a field" do
      logger <- newLogger False
      let lib = Text.unlines
            [ "DECLARE Optional OF a IS A MAYBE a"
            , "DECLARE OptNum IS A MAYBE NUMBER"
            ]
          entry = Text.unlines
            [ "IMPORT optlib"
            , ""
            , "DECLARE Holder HAS"
            , "  o IS AN Optional NUMBER"
            , "  p IS AN OptNum"
            , "  n IS A NUMBER"
            , ""
            , "@export default reads a holder"
            , "GIVEN h IS A Holder"
            , "      x IS AN Optional NUMBER"
            , "      y IS AN OptNum"
            , "GIVETH A NUMBER"
            , "f h x y MEANS h's n"
            ]
      result <- compileBundle logger "test" (Map.fromList [("main.l4", entry), ("optlib.l4", lib)])
      case result of
        Left err -> expectationFailure ("Compilation failed: " <> Text.unpack err)
        Right (_, meta) -> case [ fs | fs <- meta.metaFunctions, fs.fsName == "f" ] of
          [fs] -> do
            fs.fsParameters.required `shouldBe` ["h"]
            fmap (.parameterRequired) (Map.lookup "h" fs.fsParameters.parameterMap) `shouldBe` Just (Just ["n"])
          other -> expectationFailure ("expected one function f, got " <> show (length other))

    it "rejects empty bundles" do
      logger <- newLogger False
      let sources = Map.empty :: Map FilePath Text
      result <- compileBundle logger "test" sources
      case result of
        Left err -> err `shouldBe` "No .l4 files found in bundle"
        Right _ -> expectationFailure "Expected compilation to fail for empty bundle"

    -- A module with a genuine type error must be rejected with the actual
    -- error, not compiled into a garbage schema. An @export with no GIVETH
    -- whose body fails to typecheck used to leave its return type as an
    -- unresolved inference variable (e.g. "res184"), which then tripped the
    -- breaking-change check with a baffling "return type changed to res184".
    it "rejects a module with a type error instead of leaking an inference variable" do
      logger <- newLogger False
      let sources = Map.singleton "broken.l4" $ Text.unlines
            [ "IMPORT prelude"
            , "IMPORT daydate"
            , ""
            , "@export The date this was last updated"
            , "`last updated on` MEANS Date 2 6"  -- no 2-arg `Date` overload
            ]
      result <- compileBundle logger "test" sources
      case result of
        Left err -> do
          err `shouldNotSatisfy` Text.isInfixOf "res"
          err `shouldSatisfy` (not . Text.null)
        Right (_fns, meta) ->
          expectationFailure $
            "Expected rejection, but compiled with return types: "
              <> show [fs.fsReturnType | fs <- meta.metaFunctions]
    -- A type name nothing declares is reported as an out-of-scope error whose
    -- type is TYPE, and the deploy must refuse it with that error. The deploy
    -- tolerates out-of-scope errors for names that an @export reads without
    -- declaring them (they become implicit inputs), and that tolerance must
    -- not reach a type name: an undeclared result type was once refused only
    -- because the checker went on to report a second, internal error about it.
    it "rejects an @export whose result type was never declared" do
      logger <- newLogger False
      result <- compileBundle logger "test" $ Map.singleton "badreturn.l4" $ Text.unlines
        [ "@export Double a number"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A Numbr"
        , "`double it` MEANS n * 2"
        ]
      case result of
        Left err -> do
          err `shouldSatisfy` Text.isInfixOf "I could not find a definition for the identifier"
          err `shouldSatisfy` Text.isInfixOf "Numbr"
          err `shouldNotSatisfy` Text.isInfixOf "should be reported as a bug"
        Right (_fns, meta) ->
          expectationFailure $
            "Expected rejection, but published the inputs "
              <> show [Map.keys fs.fsParameters.parameterMap | fs <- meta.metaFunctions]

    it "rejects an @export whose input type was never declared, even if the body never uses it" do
      logger <- newLogger False
      result <- compileBundle logger "test" $ Map.singleton "badinput.l4" $ Text.unlines
        [ "@export Add one"
        , "GIVEN n IS A Numbr"
        , "GIVETH A NUMBER"
        , "`add one` MEANS 1"
        ]
      case result of
        Left err -> do
          err `shouldSatisfy` Text.isInfixOf "I could not find a definition for the identifier"
          err `shouldSatisfy` Text.isInfixOf "Numbr"
        Right (_fns, meta) ->
          expectationFailure $
            "Expected rejection, but published the inputs "
              <> show [Map.keys fs.fsParameters.parameterMap | fs <- meta.metaFunctions]

    it "still publishes an input the module never declared as a name, not as a type" do
      -- The same out-of-scope error, raised for a name an expression reads:
      -- the deploy turns it into an input (here `flag`), as it always did.
      logger <- newLogger False
      result <- compileBundle logger "test" (Map.singleton "flag.l4" implicitFlagJL4)
      case result of
        Left err -> expectationFailure ("Compilation failed: " <> Text.unpack err)
        Right (_fns, meta) ->
          [Map.keys fs.fsParameters.parameterMap | fs <- meta.metaFunctions]
            `shouldBe` [["flag", "threshold"]]
    -- An EVENT cannot be supplied by a request, and was published as an input
    -- typed "object" (`typeToParameter` has no declaration for it). Since
    -- the EVENT type resolves, nothing else stops it, so the deploy refuses it,
    -- as an input and as a result.
    it "rejects an @export that takes an EVENT" do
      logger <- newLogger False
      result <- compileBundle logger "test" $ Map.singleton "eventin.l4" $ Text.unlines
        [ "DECLARE Party IS ONE OF alice, bob"
        , "DECLARE Act IS ONE OF ping, pong"
        , ""
        , "@export Who acted"
        , "GIVEN e IS AN EVENT Party Act"
        , "GIVETH A Party"
        , "`who acted` MEANS"
        , "  CONSIDER e"
        , "  WHEN EVENT p a n THEN p"
        ]
      case result of
        Left err -> do
          err `shouldSatisfy` Text.isInfixOf "its input `e` is an EVENT"
          err `shouldSatisfy` Text.isInfixOf "who acted"
        Right (_fns, meta) ->
          expectationFailure $
            "Expected rejection, but published the inputs "
              <> show [Map.keys fs.fsParameters.parameterMap | fs <- meta.metaFunctions]

    it "rejects an @export that returns an EVENT" do
      logger <- newLogger False
      result <- compileBundle logger "test" $ Map.singleton "eventout.l4" $ Text.unlines
        [ "DECLARE Party IS ONE OF alice, bob"
        , "DECLARE Act IS ONE OF ping, pong"
        , ""
        , "@export Make an event"
        , "GIVEN p IS A Party"
        , "GIVETH AN EVENT Party Act"
        , "`make event` MEANS EVENT p ping 0"
        ]
      case result of
        Left err -> do
          err `shouldSatisfy` Text.isInfixOf "its result is an EVENT"
          err `shouldSatisfy` Text.isInfixOf "make event"
        Right (_fns, meta) ->
          expectationFailure $
            "Expected rejection, but published "
              <> show [fs.fsName | fs <- meta.metaFunctions]

    -- 'evaluateDirectAST' (Backend/Jl4.hs) binds the ASSUMEs that the exported
    -- body references as local declarations around the inlined body of the
    -- exported rule, and a helper is evaluated in its own defining environment,
    -- so a helper's read of one is not bound: the call stopped with an assumed
    -- term whenever that read was evaluated. The export check refuses it
    -- instead, so the deploy leaves it out; here it is the file's only @export,
    -- so the deploy fails, with the reason.
    it "rejects an @export that reaches an ASSUME through a helper" do
      logger <- newLogger False
      result <- compileBundle logger "test" $ Map.singleton "reach.l4" $ Text.unlines
        [ "ASSUME rate IS A NUMBER"
        , ""
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`scaled` n MEANS n TIMES rate"
        , ""
        , "@export Scaled again"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`scaled again` n MEANS `scaled` n"
        ]
      case result of
        Left err -> do
          err `shouldSatisfy` Text.isInfixOf "it reaches the ASSUME `rate` through `scaled`"
          err `shouldSatisfy` Text.isInfixOf "scaled again"
        Right (_fns, meta) ->
          expectationFailure $
            "Expected rejection, but published "
              <> show [fs.fsName | fs <- meta.metaFunctions]

    -- The service refuses a deployment whose compile allocates more than
    -- @--max-compile-memory-mb@ (256 MB by default), and the export check
    -- follows every rule that an @export calls. It used to start that walk
    -- again for each @export, and to pay about half a megabyte for each rule it
    -- visited: 40 exports over a chain of 60 one-line rules, with no ASSUME in
    -- sight, needed a limit of between 1,200 and 1,280 MB, where `main` needs
    -- between 20 and 24, and the deploy was rejected as "compilation timed out
    -- or exceeded the memory limit" at the default (found before this change,
    -- on 2026-12-11, by trying limits on a local service).
    it "compiles 40 exports over a chain of 60 rules within the default compile memory" do
      logger <- newLogger False
      let rule i = "`helper " <> Text.pack (show i) <> "`"
          source = Text.unlines $
            concat
              [ ["", "GIVEN n IS A NUMBER", "GIVETH A NUMBER", rule i <> " n MEANS " <> (if i < 60 then rule (i + 1) <> " n PLUS 1" else "n")]
              | i <- [1 .. 60 :: Int]
              ]
            ++ concat
              [ [ ""
                , "@export Export " <> Text.pack (show j)
                , "GIVEN n IS A NUMBER"
                , "GIVETH A NUMBER"
                , "`export " <> Text.pack (show j) <> "` n MEANS " <> rule (1 :: Int) <> " n PLUS " <> Text.pack (show j)
                ]
              | j <- [1 .. 40 :: Int]
              ]
          limit = 256 * 1024 * 1024 :: Int64
      outcome <- try
        ( (setAllocationCounter limit *> enableAllocationLimit *> compileBundle logger "test" (Map.singleton "chain.l4" source))
            `finally` disableAllocationLimit
        )
      case outcome of
        Left AllocationLimitExceeded ->
          expectationFailure "The compile allocated more than the default 256 MB, which the service refuses."
        Right (Left err) -> expectationFailure ("Expected the deploy to apply, got: " <> Text.unpack err)
        Right (Right (fns, _meta)) -> Map.size fns `shouldBe` 40

    -- The prelude's TBD is a REFUSE, not an ASSUME, so an @export that reads it
    -- has no ASSUME for the check to refuse. The service reads the prelude from
    -- its embedded copy, so this pins that it is one there too, and not only in
    -- the editor's tree.
    it "publishes an @export that reads the prelude's TBD, itself or through a helper" do
      logger <- newLogger False
      result <- compileBundle logger "test" $ Map.singleton "tbd.l4" tbdBundleJL4
      case result of
        Right (_fns, meta) ->
          List.sort [fs.fsName | fs <- meta.metaFunctions] `shouldBe` ["draft", "draft via"]
        Left err -> expectationFailure ("Expected the deploy to apply, got: " <> Text.unpack err)

    -- A rule that reads the prelude's TBD answers for an input that does not
    -- reach it, and refuses, with the reason that the prelude gives, for one
    -- that does: the answer that a rule's own REFUSE gets.
    it "answers an input that avoids the prelude's TBD, and refuses one that reaches it" do
      let reason = "TBD: this rule has not been written yet"
      withServiceFromSources "tbd-refuse" [("tbd.l4", tbdBundleJL4)] \baseUrl mgr ->
        forM_ ["draft", "draft via"] \fn -> do
          let call n = evalFunction baseUrl mgr "tbd-refuse" fn
                (Aeson.object ["arguments" Aeson..= Aeson.object ["n" Aeson..= (n :: Int)]])
          answered <- call 5
          answered `shouldCarry` Answers (Aeson.Number 5)
          refused <- call 0
          refused `shouldCarry` RefusedWith reason

    -- A rule that returns a DEONTIC is a contract, and contract rules cannot be
    -- deployed: the export check refuses it, and the service no longer takes a
    -- startTime and events for one. The rule still evaluates in the editor.
    it "rejects an @export that returns a DEONTIC" do
      logger <- newLogger False
      result <- compileBundle logger "test" $ Map.singleton "contract.l4" $ Text.unlines
        [ "DECLARE Party IS ONE OF alice, bob"
        , "DECLARE Act IS ONE OF ping, pong"
        , ""
        , "@export The duty"
        , "GIVETH A DEONTIC Party Act"
        , "`the duty` MEANS PARTY alice MUST ping WITHIN 3"
        ]
      case result of
        Left err -> do
          err `shouldSatisfy` Text.isInfixOf "its result is a DEONTIC, a contract rule"
          err `shouldSatisfy` Text.isInfixOf "the duty"
        Right (_fns, meta) ->
          expectationFailure $
            "Expected rejection, but published "
              <> show [fs.fsName | fs <- meta.metaFunctions]
    -- A constructor's fields are looked at too: one that carries a DEONTIC is
    -- refused, where it used to deploy as a function that is not a contract and
    -- answer with the contract.
    it "rejects an @export whose result has a constructor with a DEONTIC field" do
      logger <- newLogger False
      result <- compileBundle logger "test" $ Map.singleton "carrier.l4" $ Text.unlines
        [ "DECLARE Party IS ONE OF alice, bob"
        , "DECLARE Act IS ONE OF ping, pong"
        , "DECLARE Carrier IS ONE OF Duty HAS d IS A DEONTIC Party Act"
        , ""
        , "@export The carrier"
        , "GIVETH A Carrier"
        , "`the carrier` MEANS Duty (PARTY alice MUST ping WITHIN 3)"
        ]
      case result of
        Left err ->
          err `shouldSatisfy` Text.isInfixOf "its result is of a type `Carrier` whose constructor `Duty` has a field `d` that is a DEONTIC, a contract rule"
        Right (_fns, meta) ->
          expectationFailure $
            "Expected rejection, but published "
              <> show [fs.fsName | fs <- meta.metaFunctions]

    -- Ruling M2, option A (2026-10-08). A clause group with no GIVEN has
    -- inputs that only the compiler named, and that nothing gives a type. It
    -- used to be published as the inputs `input 1` and `input 2`, typed
    -- "object", and every call to it failed; now the deploy is refused.
    it "refuses a module that @exports a clause group with no GIVEN" do
      logger <- newLogger False
      result <- compileBundle logger "test" (Map.singleton "size.l4" (exportedSizeGroup []))
      case result of
        Left err ->
          err `shouldSatisfy` Text.isInfixOf "`size` is published with @export, but its inputs have no names"
        Right (_fns, meta) ->
          expectationFailure $
            "Expected rejection, but published the inputs "
              <> show [Map.keys fs.fsParameters.parameterMap | fs <- meta.metaFunctions]

    -- Overloads written one after another are gathered by the parser and
    -- separated by the checker; the @export above the second one must stay
    -- with it (refutation of legalese/l4-ide#545's review, round 3).
    it "publishes the overload whose @export is written above it" do
      logger <- newLogger False
      result <- compileBundle logger "test" $ Map.singleton "twice.l4" $ Text.unlines
        [ "DECIDE twice n IS n * 2"
        , "@export the boolean version"
        , "DECIDE twice b IS b AND b"
        ]
      case result of
        Left err -> expectationFailure ("Compilation failed: " <> Text.unpack err)
        Right (_fns, meta) ->
          [(fs.fsName, Map.keys fs.fsParameters.parameterMap) | fs <- meta.metaFunctions] `shouldBe` [("twice", ["b"])]

    it "publishes the same clause group with a GIVEN, under the names it gives" do
      logger <- newLogger False
      result <- compileBundle logger "test" $ Map.singleton "size.l4" $ exportedSizeGroup
        [ "GIVEN c IS A Colour"
        , "      n IS A NUMBER"
        , "GIVETH A NUMBER"
        ]
      case result of
        Left err -> expectationFailure ("Compilation failed: " <> Text.unpack err)
        Right (_fns, meta) ->
          [Map.keys fs.fsParameters.parameterMap | fs <- meta.metaFunctions] `shouldBe` [["c", "n"]]


-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------

-- | What 'partialClausesJL4' says when called with Blue, which no clause matches.
noClauseForBlue :: Text
noClauseForBlue = "No clause of `price` matches these inputs."

blue :: Aeson.Value
blue = Aeson.object ["arguments" Aeson..= Aeson.object ["c" Aeson..= ("Blue" :: Text)]]

assertNoClauseForBlue :: Response LBS.ByteString -> IO ()
assertNoClauseForBlue resp = case Aeson.decode (responseBody resp) :: Maybe SimpleResponse of
  Just (SimpleError (InterpreterError msg)) -> msg `shouldSatisfy` Text.isInfixOf noClauseForBlue
  other -> expectationFailure ("Expected " <> show noClauseForBlue <> ", got: " <> show other)

-- | Run an action with no copy of the standard library in the places a test can
-- control, and put everything back afterwards: JL4_LIBRARY_PATH is dropped,
-- XDG_DATA_HOME points at an empty directory (the service looks in its
-- jl4/libraries), and the working directory is that empty directory too. The
-- path beside the executable is not touched. CI exports JL4_LIBRARY_PATH for the
-- whole run, and a developer's host can hold a library under
-- ~/.local/share/jl4/libraries, so either would hide a wrapper that reached for
-- the host's library.
withNoLibraryOnTheHost :: IO a -> IO a
withNoLibraryOnTheHost act = bracket acquire release (\(_, _, empty) -> withCurrentDirectory empty act)
  where
    acquire = do
      savedLibrary <- lookupEnv "JL4_LIBRARY_PATH"
      savedXdg <- lookupEnv "XDG_DATA_HOME"
      tmp <- getTemporaryDirectory
      stamp <- (floor . (* 1000000)) <$> getPOSIXTime :: IO Integer
      let empty = tmp </> ("jl4-service-no-library-" <> show stamp)
      createDirectoryIfMissing True empty
      unsetEnv "JL4_LIBRARY_PATH"
      setEnv "XDG_DATA_HOME" empty
      pure (savedLibrary, savedXdg, empty)
    release (savedLibrary, savedXdg, empty) = do
      restore "JL4_LIBRARY_PATH" savedLibrary
      restore "XDG_DATA_HOME" savedXdg
      removeDirectoryRecursive empty
    restore name = maybe (unsetEnv name) (setEnv name)

statusCode' :: Response a -> Int
statusCode' = statusCode . responseStatus

-- | A helper, in a file of its own, that refuses for a person who is not
-- insured.
mayRefuseHelperJL4 :: Text
mayRefuseHelperJL4 = Text.unlines
  [ "GIVEN person IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`the person is insured` person MEANS"
  , "    IF person THEN TRUE"
  , "    ELSE REFUSE \"insurance is not modelled\""
  ]

-- | Three published rules: one that may refuse through the imported helper,
-- one that may also refuse with a reason of its own, and one that cannot
-- refuse.
mayRefuseMainJL4 :: Text
mayRefuseMainJL4 = Text.unlines
  [ "IMPORT helper"
  , ""
  , "@export Whether the applicant is covered"
  , "GIVEN adult IS A BOOLEAN"
  , "      applicant IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE covered IF adult AND `the person is insured` applicant"
  , ""
  , "@export Whether the applicant is checked"
  , "GIVEN adult IS A BOOLEAN"
  , "      applicant IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE checked IF"
  , "    IF adult THEN `the person is insured` applicant"
  , "    ELSE REFUSE \"minors are not modelled\""
  , ""
  , "@export Whether the applicant is planned for"
  , "GIVEN adult IS A BOOLEAN"
  , "      resident IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE planned IF adult AND resident"
  ]

-- | Two published rules that read the prelude's TBD for an input of 0 or less:
-- one in its own body, and one through a helper.
tbdBundleJL4 :: Text
tbdBundleJL4 = Text.unlines
  [ "IMPORT prelude"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`pending` n MEANS IF n > 0 THEN n ELSE TBD"
  , ""
  , "@export Draft"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`draft` n MEANS IF n > 0 THEN n ELSE TBD"
  , ""
  , "@export Draft through a helper"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`draft via` n MEANS `pending` n"
  ]

-- | A clause group published with @export, under the given signature lines
-- (none: no GIVEN at all).
exportedSizeGroup :: [Text] -> Text
exportedSizeGroup signature = Text.unlines $
  [ "DECLARE Colour IS ONE OF Red, Green, Blue"
  , ""
  , "@export"
  ] <> signature <>
  [ "DECIDE size Red   n IS n"
  , "DECIDE size Green n IS n + 1"
  , "DECIDE size Blue  n IS 0"
  ]


-- | What a client is meant to get back from an evaluation request.
data WireOutcome
  = Answers Aeson.Value
    -- ^ 200, with this JSON as the answer
  | Refuses Text
    -- ^ 422, with an error message that contains this text
  | RefusedWith Text
    -- ^ 200, tagged Refused, with the refusal of this reason in place of an answer

-- | How the service writes a refusal wherever it answers one: in the
-- @contents@ of an evaluation tagged Refused, in a batch case's @\@refused@,
-- and in an MCP tool result.
refusalOf :: Text -> Aeson.Value
refusalOf reason = Aeson.object ["kind" Aeson..= ("refused" :: Text), "reason" Aeson..= reason]

shouldCarry :: Response LBS.ByteString -> WireOutcome -> Expectation
shouldCarry resp = \case
  Answers v -> (statusCode' resp, wireAt resp ["contents", "result", "value"]) `shouldBe` (200, Right v)
  RefusedWith reason ->
    (statusCode' resp, wireAt resp ["tag"], wireAt resp ["contents"])
      `shouldBe` (200, Right (Aeson.String "Refused"), Right (refusalOf reason))
  Refuses t -> do
    statusCode' resp `shouldBe` 422
    wireAt resp ["contents", "contents"] `shouldSatisfy` \case
      Right (Aeson.String msg) -> t `Text.isInfixOf` msg
      _ -> False

-- | The value at a path in a response body, or the whole body when there is none.
wireAt :: Response LBS.ByteString -> [Aeson.Key] -> Either LBS.ByteString Aeson.Value
wireAt resp path =
  maybe (Left (responseBody resp)) Right $
    foldl (\mv k -> mv >>= \case Aeson.Object o -> Aeson.KeyMap.lookup k o; _ -> Nothing)
      (Aeson.decode (responseBody resp)) path

-- | Some keys of each case of a batch response, in order; 'Nothing' when the
-- body has no @cases@ array.
caseKeys :: Response LBS.ByteString -> [Aeson.Key] -> Maybe [[Maybe Aeson.Value]]
caseKeys resp keys = case wireAt resp ["cases"] of
  Right (Aeson.Array cs) -> Just [ [ Aeson.KeyMap.lookup k c | k <- keys ] | Aeson.Object c <- toList cs ]
  _ -> Nothing

-- | Requests against 'wireProbeJL4': the 28 measured for smucclaw/l4-ide#1003,
-- then B7, B8, D3d and E1-E4. A pad of 1 keeps a request on the direct path
-- and a pad of {} sends it through the wrapper; on this endpoint a JSON null
-- is a missing input, and stays direct. Every 200 answer on the wrapper path
-- is the direct path's. Before legalese/l4-ide#162's encoding came to this
-- branch, A1-A7, B7, B8, C1 and C2 answered "NOTHING", {"JUST": [x]} or a
-- backticked enum name, and D3 answered "NOTHING" as if the rule had.
wireCases :: [(Text, Text, Aeson.Value, WireOutcome)]
wireCases =
  [ ("A1", "cap", args [n 5, direct], Answers Aeson.Null)
  , ("A2", "cap", args [n 5, wrapper], Answers Aeson.Null)
  , ("A3", "cap", args [n 15, direct], Answers (num 15))
  , ("A4", "cap", args [n 15, wrapper], Answers (num 15))
  , ("A5", "pass", args ["x" Aeson..= (5 :: Int)], Answers (num 5))
  , ("A6", "pass", args ["x" Aeson..= uncertain], Answers Aeson.Null)
  , ("A7", "pass", args ["x" Aeson..= Aeson.Null], Answers Aeson.Null)
  , ("B1", "single", args [n 5, direct], Answers (nums [5]))
  , ("B2", "single", args [n 5, wrapper], Answers (nums [5]))
  , ("B3", "double list", args [n 5, direct], Answers (nums [5, 5]))
  , ("B4", "double list", args [n 5, wrapper], Answers (nums [5, 5]))
  , ("B5", "none", args [n 5, direct], Answers (nums []))
  , ("B6", "none", args [n 5, wrapper], Answers (nums []))
  , ("B7", "maybe single", args [n 5, direct], Answers (nums [5]))
  , ("B8", "maybe single", args [n 5, wrapper], Answers (nums [5]))
  , ("C1", "outcome", args [n 15, direct], Answers (Aeson.String "fully covered"))
  , ("C2", "outcome", args [n 15, wrapper], Answers (Aeson.String "fully covered"))
  , ("C3", "pair", args [n 5, direct], Answers pair)
  , ("C4", "pair", args [n 5, wrapper], Answers pair)
  , ("C5", "solo", args [n 5, direct], Answers solo)
  , ("C6", "solo", args [n 5, wrapper], Answers solo)
  , ("C7", "big", args [n 15, direct], Answers (Aeson.Bool True))
  , ("C8", "big", args [n 15, wrapper], Answers (Aeson.Bool True))
  , ("C9", "twice", args [n 5, direct], Answers (num 10))
  , ("C10", "twice", args [n 5, wrapper], Answers (num 10))
    -- A value of a basic type that JSONDECODE refuses is refused before the
    -- request is routed, so both paths give the same words and name the input
    -- (assumed, not ruled; review of #779, 2026-11-21). D1, D4 and D5 used to
    -- show that a pad of {} takes the wrapper, by JSONDECODE's own words; the
    -- trace=full test below shows it now. D2, on the direct path, stopped on an
    -- internal type error.
  , ("D1", "twice", args ["n" Aeson..= ("abc" :: Text), wrapper], Refuses notNumber)
  , ("D2", "twice", args ["n" Aeson..= ("abc" :: Text), direct], Refuses notNumber)
  , ("D3", "twice", args [wrapper], Refuses "Parameter 'n': missing required parameter")
  , ("D3d", "twice", args [direct], Refuses "Parameter 'n': missing required parameter")
  , ("D4", "twice", args ["n" Aeson..= [1, 2 :: Int], wrapper], Refuses notNumber)
  , ("D5", "twice", args ["n" Aeson..= Aeson.object ["a" Aeson..= (1 :: Int)], wrapper], Refuses notNumber)
    -- A rule's own Nothing and Just are answers, not L4's MAYBE.
  , ("E1", "penalty", args [n 5, direct], Answers (Aeson.String "Nothing"))
  , ("E2", "penalty", args [n 5, wrapper], Answers (Aeson.String "Nothing"))
  , ("E3", "verdict", args [n 5, direct], Answers verdict)
  , ("E4", "verdict", args [n 5, wrapper], Answers verdict)
  ]
 where
  args = Aeson.object
  n :: Int -> (Aeson.Key, Aeson.Value)
  n v = "n" Aeson..= v
  direct = "pad" Aeson..= (1 :: Int)
  wrapper = "pad" Aeson..= uncertain
  uncertain = Aeson.object []
  notNumber = "Parameter 'n': a NUMBER is a number, such as 5 or 2.5"
  num :: Int -> Aeson.Value
  num = Aeson.toJSON
  nums :: [Int] -> Aeson.Value
  nums = Aeson.toJSON
  pair = Aeson.object ["Pair" Aeson..= Aeson.object ["left" Aeson..= (5 :: Int), "right" Aeson..= (6 :: Int)]]
  solo = Aeson.object ["Solo" Aeson..= Aeson.object ["only" Aeson..= (5 :: Int)]]
  verdict = Aeson.object ["Just" Aeson..= Aeson.object ["reason" Aeson..= ("lawful" :: Text)]]

mkBatchCase :: Int -> Aeson.Value
mkBatchCase n = Aeson.object
  [ "@id" Aeson..= n
  , "walks" Aeson..= True
  , "eats" Aeson..= True
  , "drinks" Aeson..= True
  ]

-- | Save sources to the BundleStore and register as DeploymentPending,
-- simulating a lazy-load restart. The sources exist on disk but are not compiled.
withPendingService :: Text -> [(FilePath, Text)] -> (String -> Manager -> IO a) -> IO a
withPendingService deployId sources = withPendingServices deployId [(deployId, sources)]

-- | 'withPendingService' with several deployments, in a store named by the first argument.
withPendingServices :: Text -> [(Text, [(FilePath, Text)])] -> (String -> Manager -> IO a) -> IO a
withPendingServices storeName deployments act = do
  resOrExc <- try (withPendingServices' storeName deployments act)
  case resOrExc of
    Left ioe ->
      if isPermissionError ioe
        then pendingWith ("Skipping integration test (cannot bind sockets): " <> show ioe) >> pure undefined
        else do
          expectationFailure (show ioe)
          pure undefined
    Right result -> pure result

withPendingServices' :: Text -> [(Text, [(FilePath, Text)])] -> (String -> Manager -> IO a) -> IO a
withPendingServices' storeName deployments act = do
  let tmpPath = "/tmp/jl4-service-test-" <> Text.unpack storeName
  cleanDir tmpPath
  store <- initStore tmpPath
  logger <- newLogger False

  -- Save sources to the BundleStore (so loadAndRegister can find them)
  forM_ deployments \(deployId, sources) -> do
    let sourceMap = Map.fromList sources
        version = computeVersion sourceMap
        storedMeta = BundleStore.StoredMetadata
          { BundleStore.smVersion = version
          , BundleStore.smCreatedAt = "2026-01-01T00:00:00Z"
          , BundleStore.smDescription = Nothing
          , BundleStore.smServiceVersion = Nothing
          , BundleStore.smDeploymentVersion = Nothing
          }
    BundleStore.saveBundle store deployId sourceMap storedMeta

  -- Register as Pending (not compiled)
  registry <- newTVarIO $ Map.fromList [(DeploymentId deployId, DeploymentPending Nothing) | (deployId, _) <- deployments]
  pendingUpd <- newTVarIO Map.empty
  tasksReg <- newTVarIO Map.empty
  let env = MkAppEnv registry pendingUpd store Nothing logger testOptions tasksReg

  mgr <- newManager defaultManagerSettings
  testWithApplication (pure $ app env) \port -> do
    let baseUrl = "http://localhost:" <> show port
    result <- act baseUrl mgr
    cleanDir tmpPath
    pure result

-- | A deployment registered as pending, as after a lazy restart, whose stored
-- metadata says version MAJOR.0.0 and whose cached metadata (in the registry
-- and in the store) is what this binary compiles the sources to, changed by
-- the given function: the cache an older binary would have written.
withPendingCachedService
  :: Text -> [(FilePath, Text)] -> (DeploymentMetadata -> DeploymentMetadata)
  -> (String -> Manager -> IO a) -> IO a
withPendingCachedService deployId sources change act = do
  let tmpPath = "/tmp/jl4-service-test-" <> Text.unpack deployId
      sourceMap = Map.fromList sources
      major = Text.pack (show Version.serviceMajor) <> ".0.0"
  cleanDir tmpPath
  store <- initStore tmpPath
  logger <- newLogger False
  compiled <- compileBundle logger deployId sourceMap
  meta <- case compiled of
    Right (_, m) -> pure (change m) {metaDeploymentVersion = major}
    Left err -> expectationFailure (Text.unpack err) >> fail "did not compile"
  BundleStore.saveBundle store deployId sourceMap BundleStore.StoredMetadata
    { BundleStore.smVersion = computeVersion sourceMap
    , BundleStore.smCreatedAt = "2026-01-01T00:00:00Z"
    , BundleStore.smDescription = Nothing
    , BundleStore.smServiceVersion = Nothing
    , BundleStore.smDeploymentVersion = Just major
    }
  -- A lazy start registers the pending deployment with the cache it reads
  -- from the store (Application.hs), and the tool list reads the same cache,
  -- so both hold the changed metadata.
  BundleStore.saveMetadataCache store deployId (encodeMetadataCache meta)
  registry <- newTVarIO (Map.singleton (DeploymentId deployId) (DeploymentPending (Just meta)))
  pendingUpd <- newTVarIO Map.empty
  tasksReg <- newTVarIO Map.empty
  let env = MkAppEnv registry pendingUpd store Nothing logger testOptions tasksReg
  mgr <- newManager defaultManagerSettings
  testWithApplication (pure $ app env) \port -> do
    result <- act ("http://localhost:" <> show port) mgr
    cleanDir tmpPath
    pure result

-- | Compile sources, and register the deployment as still compiling, with its
-- metadata cached in the BundleStore, as a service has a deployment that it
-- compiles after a restart. The test is given two actions: one marks the
-- deployment as compiling, and one finishes its compilation. A request made
-- between the two waits for the compilation, as it waits on a service.
withCompilingService :: Text -> [(FilePath, Text)] -> (String -> Manager -> IO () -> IO () -> IO a) -> IO a
withCompilingService deployId sources act = do
  resOrExc <- try (withCompilingService' deployId sources act)
  case resOrExc of
    Left ioe ->
      if isPermissionError ioe
        then pendingWith ("Skipping integration test (cannot bind sockets): " <> show ioe) >> pure undefined
        else do
          expectationFailure (show ioe)
          pure undefined
    Right result -> pure result

withCompilingService' :: Text -> [(FilePath, Text)] -> (String -> Manager -> IO () -> IO () -> IO a) -> IO a
withCompilingService' deployId sources act = do
  let tmpPath = "/tmp/jl4-service-test-" <> Text.unpack deployId
  cleanDir tmpPath
  store <- initStore tmpPath
  logger <- newLogger False

  let sourceMap = Map.fromList sources
      storedMeta = BundleStore.StoredMetadata
        { BundleStore.smVersion = computeVersion sourceMap
        , BundleStore.smCreatedAt = "2026-01-01T00:00:00Z"
        , BundleStore.smDescription = Nothing
        , BundleStore.smServiceVersion = Nothing
        , BundleStore.smDeploymentVersion = Nothing
        }
  result <- compileBundle logger "test" sourceMap
  (fns, meta) <- case result of
    Left err -> fail ("Test setup: compilation failed: " <> Text.unpack err)
    Right (f, m) -> pure (f, m)
  BundleStore.saveBundle store deployId sourceMap storedMeta
  BundleStore.saveMetadataCache store deployId (encodeMetadataCache meta)

  registry <- newTVarIO $ Map.singleton (DeploymentId deployId) DeploymentCompiling
  let markAs st = atomically $ modifyTVar' registry (Map.insert (DeploymentId deployId) st)
  pendingUpd <- newTVarIO Map.empty
  tasksReg <- newTVarIO Map.empty
  let env = MkAppEnv registry pendingUpd store Nothing logger testOptions tasksReg

  mgr <- newManager defaultManagerSettings
  testWithApplication (pure $ app env) \port -> do
    let baseUrl = "http://localhost:" <> show port
    r <- act baseUrl mgr (markAs DeploymentCompiling) (markAs (DeploymentReady fns meta))
    cleanDir tmpPath
    pure r

-- | Save sources to disk and register as DeploymentFailed,
-- simulating a deployment that failed to compile. Sources exist on disk.
withFailedService :: Text -> [(FilePath, Text)] -> (String -> Manager -> IO a) -> IO a
withFailedService deployId sources act = do
  resOrExc <- try (withFailedService' deployId sources act)
  case resOrExc of
    Left ioe ->
      if isPermissionError ioe
        then pendingWith ("Skipping integration test (cannot bind sockets): " <> show ioe) >> pure undefined
        else do
          expectationFailure (show ioe)
          pure undefined
    Right result -> pure result

withFailedService' :: Text -> [(FilePath, Text)] -> (String -> Manager -> IO a) -> IO a
withFailedService' deployId sources act = do
  let tmpPath = "/tmp/jl4-service-test-" <> Text.unpack deployId
  cleanDir tmpPath
  store <- initStore tmpPath
  logger <- newLogger False

  let sourceMap = Map.fromList sources
      version = computeVersion sourceMap
      storedMeta = BundleStore.StoredMetadata
        { BundleStore.smVersion = version
        , BundleStore.smCreatedAt = "2026-01-01T00:00:00Z"
        , BundleStore.smDescription = Nothing
        , BundleStore.smServiceVersion = Nothing
        , BundleStore.smDeploymentVersion = Nothing
        }
  BundleStore.saveBundle store deployId sourceMap storedMeta

  -- Register as Failed
  registry <- newTVarIO $ Map.singleton (DeploymentId deployId) (DeploymentFailed "Test: simulated compilation failure")
  pendingUpd <- newTVarIO Map.empty
  tasksReg <- newTVarIO Map.empty
  let env = MkAppEnv registry pendingUpd store Nothing logger testOptions tasksReg

  mgr <- newManager defaultManagerSettings
  testWithApplication (pure $ app env) \port -> do
    let baseUrl = "http://localhost:" <> show port
    result <- act baseUrl mgr
    cleanDir tmpPath
    pure result

-- | Compile sources and register them directly in the TVar,
-- then run a test against the WAI app.
withServiceFromSources :: Text -> [(FilePath, Text)] -> (String -> Manager -> IO a) -> IO a
withServiceFromSources deployId sources act = do
  resOrExc <- try (withServiceFromSources' deployId sources act)
  case resOrExc of
    Left ioe ->
      if isPermissionError ioe
        then pendingWith ("Skipping integration test (cannot bind sockets): " <> show ioe) >> pure undefined
        else do
          expectationFailure (show ioe)
          pure undefined
    Right result -> pure result

withServiceFromSources' :: Text -> [(FilePath, Text)] -> (String -> Manager -> IO a) -> IO a
withServiceFromSources' deployId sources act = do
  let tmpPath = "/tmp/jl4-service-test-" <> Text.unpack deployId
  cleanDir tmpPath
  store <- initStore tmpPath
  logger <- newLogger False

  -- Compile the bundle directly
  let sourceMap = Map.fromList sources
  result <- compileBundle logger "test" sourceMap
  (fns, meta) <- case result of
    Left err -> fail ("Test setup: compilation failed: " <> Text.unpack err)
    Right (f, m) -> pure (f, m)

  -- Register directly in the TVar
  registry <- newTVarIO $ Map.singleton (DeploymentId deployId) (DeploymentReady fns meta)
  pendingUpd <- newTVarIO Map.empty
  tasksReg <- newTVarIO Map.empty
  let env = MkAppEnv registry pendingUpd store Nothing logger testOptions tasksReg

  mgr <- newManager defaultManagerSettings
  testWithApplication (pure $ app env) \port -> do
    let baseUrl = "http://localhost:" <> show port
    result' <- act baseUrl mgr
    cleanDir tmpPath
    pure result'

-- | Persist each deployment to the store as a deploy does (its sources and its
-- @metadata.json@), let the caller do something to the store while the service
-- is down, then throw the in-memory registry away and bring every deployment
-- back through the production restart path, 'DeploymentLoader.loadAndRegister'.
--
-- Every other helper in this file registers freshly-compiled
-- 'ValidatedFunction's straight into the TVar, which makes the whole suite
-- blind to anything that differs only after a restart. A restart used to read
-- a cache, @bundle.cbor@, that kept no part of an annotation but the
-- multi-clause mark, so a restarted service answered differently from the one
-- that was deployed: @\/query-plan@ answered 400 ("Can only visualize, as a
-- ladder diagram, a DECIDE that returns a boolean"), a @JSONDECODE@ lost its
-- record type, field descriptions vanished. These tests ask a question of a
-- fresh deployment and of a restarted one, and want the same answer.
--
-- The action gets the lines the restart logged, as JSON.
withServicesRestarted
  :: [(Text, [(FilePath, Text)])]
  -> (FilePath -> IO ())
  -- ^ Given the store's directory, while the service is down.
  -> ([Aeson.Value] -> String -> Manager -> IO a)
  -> IO a
withServicesRestarted = withServicesRestartedOpts testOptions

-- | 'withServicesRestarted' under the options the restarted service is given.
withServicesRestartedOpts
  :: Options
  -> [(Text, [(FilePath, Text)])]
  -> (FilePath -> IO ())
  -> ([Aeson.Value] -> String -> Manager -> IO a)
  -> IO a
withServicesRestartedOpts opts deployments editStore act = do
  resOrExc <- try (withServicesRestarted' opts deployments editStore act)
  case resOrExc of
    Left ioe ->
      if isPermissionError ioe
        then pendingWith ("Skipping integration test (cannot bind sockets): " <> show ioe) >> pure undefined
        else do
          expectationFailure (show ioe)
          pure undefined
    Right result -> pure result

withServicesRestarted'
  :: Options
  -> [(Text, [(FilePath, Text)])]
  -> (FilePath -> IO ())
  -> ([Aeson.Value] -> String -> Manager -> IO a)
  -> IO a
withServicesRestarted' opts deployments editStore act = do
  -- Like the other helpers in this file, a fixed place under /tmp, named for
  -- the deployments so that tests with different ones do not share it.
  let tmpPath = "/tmp/jl4-service-test-restarted-" <> Text.unpack (Text.intercalate "-" (map fst deployments))
      logPath = tmpPath <> ".restart.log"
  cleanDir tmpPath
  store <- initStore tmpPath
  logger <- newLogger False

  forM_ deployments \(deployId, sources) -> do
    let sourceMap = Map.fromList sources
        storedMeta = BundleStore.StoredMetadata
          { BundleStore.smVersion = computeVersion sourceMap
          , BundleStore.smCreatedAt = "2026-01-01T00:00:00Z"
          , BundleStore.smDescription = Nothing
          , BundleStore.smServiceVersion = Nothing
          , BundleStore.smDeploymentVersion = Nothing
          }
    BundleStore.saveBundle store deployId sourceMap storedMeta

  editStore tmpPath

  -- The restart. Nothing survives it but the store on disk. The log goes
  -- beside the store. The file is closed, and read, before the service is up:
  -- a handle that is open for writing locks the file against being read.
  registry <- newTVarIO Map.empty
  withFile logPath WriteMode \h -> do
    restartLogger <- newLoggerTo h False
    DeploymentLoader.loadAllAndRegister restartLogger opts registry store (map fst deployments)
  logLines <- Maybe.mapMaybe Aeson.decodeStrict . BS8.lines <$> BS.readFile logPath

  pendingUpd <- newTVarIO Map.empty
  tasksReg <- newTVarIO Map.empty
  let env = MkAppEnv registry pendingUpd store Nothing logger opts tasksReg

  mgr <- newManager defaultManagerSettings
  testWithApplication (pure $ app env) \port -> do
    let baseUrl = "http://localhost:" <> show port
    result <- act logLines baseUrl mgr
    cleanDir tmpPath
    removePathForcibly logPath
    pure result

-- | One deployment, restarted, and served.
--
-- Fails if the restart did not compile the deployment (see
-- 'assertRecompiled'), or did not leave it ready.
withServiceRestarted :: Text -> [(FilePath, Text)] -> (String -> Manager -> IO a) -> IO a
withServiceRestarted deployId sources act =
  withServicesRestarted [(deployId, sources)] (const (pure ())) \logLines baseUrl mgr -> do
    assertRecompiled deployId logLines
    status <- deploymentStatus baseUrl mgr deployId
    fmap (.dsStatus) status `shouldBe` Just "ready"
    act baseUrl mgr

-- | The restart compiled this deployment from its sources.
--
-- 'Compiler.compileBundle' logs @Compilation complete@ for a deployment with
-- functions. A restart that served the deployment from anything else (a cache
-- an older build kept, say) would not, and a test of what a restart serves
-- would then be a test of something other than the restart.
assertRecompiled :: Text -> [Aeson.Value] -> Expectation
assertRecompiled deployId logLines =
  unless ("Compilation complete" `elem` messagesAbout deployId logLines) $
    expectationFailure
      ( "Test setup: the restart did not compile " <> Text.unpack deployId
        <> " from its sources. It logged: " <> show (messagesAbout deployId logLines)
      )

-- | The messages a restart logged about one deployment.
messagesAbout :: Text -> [Aeson.Value] -> [Text]
messagesAbout deployId logLines =
  [ msg
  | Aeson.Object o <- logLines
  , Aeson.KeyMap.lookup "deploymentId" o == Just (Aeson.String deployId)
  , Just (Aeson.String msg) <- [Aeson.KeyMap.lookup "msg" o]
  ]

-- | A file under /tmp, open for writing, for a test to log into.
openTempFile' :: String -> IO (FilePath, Handle)
openTempFile' name = do
  let path = "/tmp/" <> name <> ".jsonl"
  h <- openFile path WriteMode
  pure (path, h)

-- | The errors a warning about one deployment prints for one of its files:
-- the @errors@ of the warnings that name the file.
errorsLoggedFor :: Text -> FilePath -> [Aeson.Value] -> [Text]
errorsLoggedFor deployId file logLines =
  [ err
  | Aeson.Object o <- logLines
  , Aeson.KeyMap.lookup "level" o == Just (Aeson.String "warn")
  , Aeson.KeyMap.lookup "deploymentId" o == Just (Aeson.String deployId)
  , Aeson.KeyMap.lookup "file" o == Just (Aeson.String (Text.pack file))
  , Just (Aeson.Array errs) <- [Aeson.KeyMap.lookup "errors" o]
  , Aeson.String err <- toList errs
  ]

-- | The names in a deployment's list of functions, sorted.
functionNames :: LBS.ByteString -> [Text]
functionNames body = List.sort
  [ name
  | Just (Aeson.Array fns) <- [Aeson.decode body]
  , Aeson.Object o <- toList fns
  , Just (Aeson.Object f) <- [Aeson.KeyMap.lookup "function" o]
  , Just (Aeson.String name) <- [Aeson.KeyMap.lookup "name" f]
  ]

-- | The arguments that make @compute_qualifies@ true.
allTrueArgs :: Aeson.Value
allTrueArgs = Aeson.object
  [ "arguments" Aeson..= Aeson.object
      [ "walks" Aeson..= True
      , "eats" Aeson..= True
      , "drinks" Aeson..= True
      ]
  ]

-- | Change one of a deployment's stored sources, while the service is down.
-- Fails if the edit changes nothing, so that a pattern that stopped matching
-- cannot turn a test into one about an unedited deployment.
editSource :: Text -> FilePath -> (Text -> Text) -> FilePath -> IO ()
editSource deployId file edit storeDir = do
  let path = storeDir </> Text.unpack deployId </> "sources" </> file
  old <- Text.IO.readFile path
  let new = edit old
  when (new == old) $ fail ("Test setup: the edit did not change " <> path)
  Text.IO.writeFile path new

-- | A deployment's status, as the control plane reports it.
deploymentStatus :: String -> Manager -> Text -> IO (Maybe DeploymentStatusResponse)
deploymentStatus baseUrl mgr deployId = do
  resp <- httpGet mgr (baseUrl <> "/deployments/" <> Text.unpack deployId)
  pure (Aeson.decode (responseBody resp))

-- | A response reduced to what a caller sees: the status and the decoded body,
-- with the deployment's ID (also as the OpenAPI operation IDs spell it, with
-- underscores) and the service's address blanked so that two deployments of the
-- same sources can be compared.
answerOf :: String -> Text -> Response LBS.ByteString -> (Int, Maybe Aeson.Value)
answerOf baseUrl deployId resp =
  ( statusCode' resp
  , Aeson.decode
      (LBS.fromStrict (Text.Encoding.encodeUtf8
        ( Text.replace (Text.replace "-" "_" deployId) "DEPLOYMENT"
        . Text.replace deployId "DEPLOYMENT"
        . Text.replace (Text.pack baseUrl) "BASE"
        . Text.Encoding.decodeUtf8
        . LBS.toStrict
        $ responseBody resp)))
  )

asObject :: Aeson.Value -> Maybe Aeson.Object
asObject (Aeson.Object o) = Just o
asObject _ = Nothing

-- | The @value@ of an evaluation's answer:
-- @{"tag": "SimpleResponse", "contents": {"result": {"value": ...}}}@.
resultValue :: Maybe Aeson.Value -> Maybe Aeson.Value
resultValue body = do
  Aeson.Object c <- lookupKey "contents" (body >>= asObject)
  Aeson.Object r <- Aeson.KeyMap.lookup "result" c
  Aeson.KeyMap.lookup "value" r

httpGet :: Manager -> String -> IO (Response LBS.ByteString)
httpGet mgr url = do
  req <- parseRequest url
  httpLbs req mgr

-- | Ask the same questions of one deployment twice: on the freshly compiled
-- functions, and on a service that came back from the store.
--
-- The probe gets the base URL, the HTTP manager and the deployment's ID, and
-- returns whatever it saw. The two runs use different IDs, so the probe must
-- not depend on the ID in what it returns ('answerOf' blanks it).
beforeAndAfterRestart
  :: Text -> [(FilePath, Text)] -> (String -> Manager -> Text -> IO a) -> IO (a, a)
beforeAndAfterRestart deployId sources probe = do
  let freshId = deployId <> "-fresh"
      restartedId = deployId <> "-restarted"
  fresh <- withServiceFromSources freshId sources \baseUrl mgr -> probe baseUrl mgr freshId
  restarted <- withServiceRestarted restartedId sources \baseUrl mgr -> probe baseUrl mgr restartedId
  pure (fresh, restarted)

-- | Start a service with an empty deployment registry.
withEmptyService :: (String -> Manager -> IO a) -> IO a
withEmptyService act = do
  resOrExc <- try (withEmptyService' act)
  case resOrExc of
    Left ioe ->
      if isPermissionError ioe
        then pendingWith ("Skipping integration test (cannot bind sockets): " <> show ioe) >> pure undefined
        else do
          expectationFailure (show ioe)
          pure undefined
    Right result -> pure result

withEmptyService' :: (String -> Manager -> IO a) -> IO a
withEmptyService' act = do
  let tmpPath = "/tmp/jl4-service-test-empty"
  cleanDir tmpPath
  store <- initStore tmpPath
  logger <- newLogger False
  registry <- newTVarIO Map.empty
  pendingUpd <- newTVarIO Map.empty
  tasksReg <- newTVarIO Map.empty
  let env = MkAppEnv registry pendingUpd store Nothing logger testOptions tasksReg

  mgr <- newManager defaultManagerSettings
  testWithApplication (pure $ app env) \port -> do
    let baseUrl = "http://localhost:" <> show port
    result <- act baseUrl mgr
    cleanDir tmpPath
    pure result

-- | Evaluate a function via the API.
evalFunction :: String -> Manager -> Text -> Text -> Aeson.Value -> IO (Response LBS.ByteString)
evalFunction baseUrl mgr deployId fnName body = do
  req <- buildJsonPost (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/functions/" <> Text.unpack fnName <> "/evaluation") body
  httpLbs req mgr

-- | Assert a successful evaluation response.
assertSuccess :: Response LBS.ByteString -> (ResponseWithReason -> IO ()) -> IO ()
assertSuccess resp check = do
  statusCode' resp `shouldBe` 200
  case Aeson.decode (responseBody resp) :: Maybe SimpleResponse of
    Nothing -> expectationFailure ("Failed to decode eval response: " <> show (responseBody resp))
    Just (SimpleResponse r) -> check r
    Just (SimpleError e) -> expectationFailure ("Evaluation error: " <> show e)

-- | A call's status, and its answer or the message of its error.
answerOrError :: Response LBS.ByteString -> (Int, Either Text FnLiteral)
answerOrError resp =
  ( statusCode' resp
  , case Aeson.decode (responseBody resp) :: Maybe SimpleResponse of
      Just (SimpleResponse r) -> maybe (Left "no value") Right (Map.lookup "value" r.fnResult)
      Just (SimpleError (InterpreterError msg)) -> Left msg
      other -> Left ("not an answer: " <> Text.pack (show other)) )

-- | Assert an evaluation stopped, with a message that names the given term.
assertStopsOn :: Response LBS.ByteString -> Text -> IO ()
assertStopsOn resp term =
  case Aeson.decode (responseBody resp) :: Maybe SimpleResponse of
    Just (SimpleError (InterpreterError msg)) ->
      msg `shouldSatisfy` Text.isInfixOf ("`" <> term <> "`")
    other ->
      expectationFailure ("Expected evaluation to stop on " <> show term <> ", got: " <> show other)

-- | Poll a deployment until its status is "ready", with a timeout in seconds.
pollUntilReady :: String -> Manager -> String -> Int -> IO ()
pollUntilReady baseUrl mgr deployId timeoutSec = go timeoutSec
 where
  go 0 = expectationFailure $ "Deployment " <> deployId <> " did not become ready within timeout"
  go remaining = do
    req <- parseRequest (baseUrl <> "/deployments/" <> deployId)
    resp <- httpLbs req mgr
    let mStatus = Aeson.decode (responseBody resp) :: Maybe DeploymentStatusResponse
    case mStatus of
      Just s | s.dsStatus == "ready" -> pure ()
      Just s | s.dsStatus == "failed" ->
        expectationFailure $ "Deployment failed: " <> show s.dsError
      _ -> do
        threadDelay 500_000  -- 0.5 seconds
        go (remaining - 1)

-- | Create a zip archive from a list of (filename, content) pairs.
createZipBundle :: [(FilePath, Text)] -> LBS.ByteString
createZipBundle entries =
  Zip.fromArchive $ foldr addEntry Zip.emptyArchive entries
 where
  addEntry (path, content) archive =
    Zip.addEntryToArchive
      (Zip.toEntry path 0 (LBS.fromStrict $ Text.Encoding.encodeUtf8 content))
      archive

-- | Build a multipart POST request with an "id" field and a "sources" zip file.
buildMultipartRequest :: String -> Text -> LBS.ByteString -> IO Request
buildMultipartRequest url deployId zipBytes = do
  req <- parseRequest url
  let boundary = "----TestBoundary12345" :: BS.ByteString
      crlf = "\r\n" :: BS.ByteString
      dashdash = "--" :: BS.ByteString
      bodyParts =
        [ dashdash <> boundary <> crlf
        , "Content-Disposition: form-data; name=\"id\"" <> crlf <> crlf
        , Text.Encoding.encodeUtf8 deployId <> crlf
        , dashdash <> boundary <> crlf
        , "Content-Disposition: form-data; name=\"sources\"; filename=\"bundle.zip\"" <> crlf
        , "Content-Type: application/zip" <> crlf <> crlf
        ]
      body = LBS.fromChunks bodyParts <> zipBytes <> LBS.fromChunks [crlf, dashdash <> boundary <> dashdash <> crlf]
  pure req
    { method = "POST"
    , requestBody = RequestBodyLBS body
    , requestHeaders = [("Content-Type", "multipart/form-data; boundary=" <> boundary)]
    }

-- | A multipart request by this method, with an "id" field when given, and a
-- "sources" zip file.
buildMultipartMethod :: BS.ByteString -> String -> Maybe Text -> LBS.ByteString -> IO Request
buildMultipartMethod httpMethod url mDeployId zipBytes = do
  req <- parseRequest url
  let boundary = "----TestBoundary12345" :: BS.ByteString
      crlf = "\r\n" :: BS.ByteString
      dashdash = "--" :: BS.ByteString
      idPart = case mDeployId of
        Nothing -> []
        Just deployId ->
          [ dashdash <> boundary <> crlf
          , "Content-Disposition: form-data; name=\"id\"" <> crlf <> crlf
          , Text.Encoding.encodeUtf8 deployId <> crlf
          ]
      bodyParts = idPart <>
        [ dashdash <> boundary <> crlf
        , "Content-Disposition: form-data; name=\"sources\"; filename=\"bundle.zip\"" <> crlf
        , "Content-Type: application/zip" <> crlf <> crlf
        ]
      body = LBS.fromChunks bodyParts <> zipBytes <> LBS.fromChunks [crlf, dashdash <> boundary <> dashdash <> crlf]
  pure req
    { method = httpMethod
    , requestBody = RequestBodyLBS body
    , requestHeaders = [("Content-Type", "multipart/form-data; boundary=" <> boundary)]
    }

-- | The update id of a deploy response, if it has one.
jobOutcome :: Response LBS.ByteString -> Maybe Text
jobOutcome resp = (Aeson.decode (responseBody resp) :: Maybe DeploymentStatusResponse) >>= (.dsUpdateId)

-- | Poll the job a deploy response names until it is applied or rejected:
-- its status and error.
pollUpdate :: String -> Manager -> Text -> Response LBS.ByteString -> IO (Text, Maybe Text)
pollUpdate baseUrl mgr deployId resp = case jobOutcome resp of
  Nothing -> pure ("no job: " <> Text.Encoding.decodeUtf8 (LBS.toStrict (responseBody resp)), Nothing)
  Just job -> go job (120 :: Int)
 where
  go _ 0 = pure ("timeout", Nothing)
  go job n = do
    r <- (`httpLbs` mgr) =<< parseRequest (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/updates/" <> Text.unpack job)
    let field k = case wireAt r [k] of Right (Aeson.String t) -> Just t; _ -> Nothing
    case field "status" of
      Just st | st `elem` ["applied", "rejected"] -> pure (st, field "error")
      _ -> threadDelay 250_000 >> go job (n - 1)

-- | The deploymentVersion GET /deployments/{id} reports.
deploymentVersionOf :: String -> Manager -> Text -> IO (Maybe Text)
deploymentVersionOf baseUrl mgr deployId = do
  r <- (`httpLbs` mgr) =<< parseRequest (baseUrl <> "/deployments/" <> Text.unpack deployId)
  pure $ case wireAt r ["metadata", "deploymentVersion"] of
    Right (Aeson.String v) -> Just v
    _ -> Nothing

-- | Build a JSON POST request.
buildJsonPost :: String -> Aeson.Value -> IO Request
buildJsonPost url body = do
  req <- parseRequest url
  pure req
    { method = "POST"
    , requestBody = RequestBodyLBS (Aeson.encode body)
    , requestHeaders = [("Content-Type", "application/json")]
    }

-- | Clean/remove a directory if it exists.
cleanDir :: FilePath -> IO ()
cleanDir path = do
  exists <- doesDirectoryExist path
  if exists then removeDirectoryRecursive path else pure ()

-- | Query a function's query-plan via the API.
queryPlan' :: String -> Manager -> Text -> Text -> Aeson.Value -> IO (Response LBS.ByteString)
queryPlan' baseUrl mgr deployId fnName body = do
  req <- buildJsonPost (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/functions/" <> Text.unpack fnName <> "/query-plan") body
  httpLbs req mgr

-- | Decode a JSON response body as an Aeson Object.
decodeObject :: LBS.ByteString -> Maybe Aeson.Object
decodeObject = Aeson.decode

-- | Look up a key in a Maybe Object.
lookupKey :: Text -> Maybe Aeson.Object -> Maybe Aeson.Value
lookupKey k = (>>= Aeson.KeyMap.lookup (Aeson.Key.fromText k))

-- | The text of an MCP tool call's answer, and whether the call was an error.
-- | Every text item of an MCP tool result, in order.
mcpTexts :: LBS.ByteString -> [Text]
mcpTexts body = Maybe.fromMaybe [] do
  Aeson.Object o <- Aeson.decode body
  Aeson.Object r <- Aeson.KeyMap.lookup "result" o
  Aeson.Array cs <- Aeson.KeyMap.lookup "content" r
  pure [ t | Aeson.Object c <- toList cs, Just (Aeson.String t) <- [Aeson.KeyMap.lookup "text" c] ]

mcpToolText :: LBS.ByteString -> Maybe (Bool, Text)
mcpToolText body = do
  Aeson.Object o <- Aeson.decode body
  mcpPayloadText =<< Aeson.KeyMap.lookup "result" o

-- | The text of an MCP tool result, and whether it is an error: the result of a
-- tools/call, or of a task that has completed.
mcpPayloadText :: Aeson.Value -> Maybe (Bool, Text)
mcpPayloadText payload = do
  Aeson.Object r <- pure payload
  Aeson.Array cs <- Aeson.KeyMap.lookup "content" r
  Aeson.Object c : _ <- pure (toList cs)
  Aeson.String t <- Aeson.KeyMap.lookup "text" c
  let isErr = case Aeson.KeyMap.lookup "isError" r of
        Just (Aeson.Bool b) -> b
        _                   -> False
  pure (isErr, t)

-- | One JSON-RPC request to a deployment's MCP endpoint, and its result.
mcpRpc :: String -> Manager -> Text -> Text -> Aeson.Value -> IO (Maybe Aeson.Value)
mcpRpc baseUrl mgr deployId method' params = do
  req <- buildJsonPost (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/.mcp") $ Aeson.object
    [ "jsonrpc" Aeson..= ("2.0" :: Text)
    , "id" Aeson..= (1 :: Int)
    , "method" Aeson..= method'
    , "params" Aeson..= params
    ]
  resp <- httpLbs req mgr
  statusCode' resp `shouldBe` 200
  pure (lookupKey "result" (decodeObject (responseBody resp)))

-- | The tools of a @tools/list@ result: each one's name, and the name and
-- description of its inputs.
mcpTools :: Maybe Aeson.Value -> [(Text, [(Text, Text)])]
mcpTools listed =
  [ (name, inputs)
  | Just (Aeson.Object r) <- [listed]
  , Just (Aeson.Array ts) <- [Aeson.KeyMap.lookup "tools" r]
  , Aeson.Object t <- toList ts
  , Just (Aeson.String name) <- [Aeson.KeyMap.lookup "name" t]
  , Just (Aeson.Object schema) <- [Aeson.KeyMap.lookup "inputSchema" t]
  , let inputs = List.sort
          [ (Aeson.Key.toText k, case Aeson.KeyMap.lookup "description" p of Just (Aeson.String d) -> d; _ -> "")
          | Just (Aeson.Object props) <- [Aeson.KeyMap.lookup "properties" schema]
          , (k, Aeson.Object p) <- Aeson.KeyMap.toList props
          ]
  ]

-- | An MCP tool's answer read as JSON, beside whether it is an error, to set
-- against the body of an evaluation request.
asJson :: Maybe (Bool, Text) -> Maybe (Bool, Maybe Aeson.Value)
asJson = fmap (fmap (Aeson.decodeStrict . Text.Encoding.encodeUtf8))

-- | The text of an MCP tool's answer to a call made as a task while the
-- deployment compiles, polled for as a client polls for it, and whether it is
-- an error. The two actions are 'withCompilingService''s.
mcpToolAsTask :: String -> Manager -> Text -> Text -> IO () -> IO () -> Aeson.Value -> IO (Maybe (Bool, Text))
mcpToolAsTask baseUrl mgr deployId toolName compiling compiled arguments = do
  compiling
  started <- mcpRpc baseUrl mgr deployId "tools/call" $ Aeson.object
    [ "name" Aeson..= toolName
    , "arguments" Aeson..= arguments
    , "_meta" Aeson..= Aeson.object [ "io.modelcontextprotocol/tasks" Aeson..= Aeson.object [] ]
    ]
  compiled
  case started of
    Just (Aeson.Object h) | Just (Aeson.String taskId) <- Aeson.KeyMap.lookup "taskId" h ->
      (>>= mcpPayloadText) <$> completed taskId (100 :: Int)
    other -> do
      expectationFailure ("Expected a task handle, got " <> show other)
      pure Nothing
  where
    completed taskId tries = do
      got <- mcpRpc baseUrl mgr deployId "tasks/get" (Aeson.object ["taskId" Aeson..= taskId])
      case got of
        Just (Aeson.Object t)
          | Aeson.KeyMap.lookup "status" t == Just (Aeson.String "completed") ->
              pure (Aeson.KeyMap.lookup "result" t)
          | tries > 0 -> threadDelay 100_000 >> completed taskId (tries - 1)
        other -> do
          expectationFailure ("Expected a completed task, got " <> show other)
          pure Nothing

-- | Look up a JSON array in a Maybe Object, returning its length.
lookupArrayLength :: Text -> Maybe Aeson.Object -> Maybe Int
lookupArrayLength k obj = do
  v <- lookupKey k obj
  arr <- Aeson.decode (Aeson.encode v) :: Maybe [Aeson.Value]
  Just (length arr)

-- | Safe head for lists — avoids partial function warning.
safeHead :: [a] -> a
safeHead (x:_) = x
safeHead [] = error "safeHead: empty list"

-- | Default options for tests.
testOptions :: Options
testOptions = Options
  { port = 0
  , storePath = "/tmp/jl4-service-test"
  , serverName = Nothing
  , lazyLoad = False
  , debug = True
  , maxZipSize = 2097152
  , maxFileCount = 5096
  , maxDeployments = 1024
  , maxConcurrentRequests = 20
  , maxEvalMemoryMb = 256
  , maxCompileMemoryMb = 512
  , evalTimeout = 60
  , compileTimeout = 60
  , instanceToken = Nothing
  }

-- | A JSON answer without the numbers the visualizer gave its nodes: the
-- @id@ and @unique@ fields, the per-node @impact@ table keyed by them, and the
-- document version; and without the ladder's @head@, the rule's head as written,
-- which clauses and the CONSIDER they stand for write differently, and its
-- @line@, where the rule starts. What is left is the shape of the answer and
-- its atom ids.
withoutNodeIds :: Aeson.Value -> Aeson.Value
withoutNodeIds = \case
  Aeson.Object o ->
    Aeson.Object (Aeson.KeyMap.map withoutNodeIds
      (Aeson.KeyMap.filterWithKey (\k _ -> k `notElem` ["id", "unique", "impact", "verDocId", "head", "line"]) o))
  Aeson.Array xs -> Aeson.Array (fmap withoutNodeIds xs)
  v -> v

-- | A field of every node of a ladder's body: the text if it is a string, or
-- the @label@ if it is a name.
ladderLeafField :: Text -> Aeson.Object -> [Text]
ladderLeafField field fd = maybe [] go (Aeson.KeyMap.lookup "body" fd)
 where
  go :: Aeson.Value -> [Text]
  go (Aeson.Object o) =
    let here = case Aeson.KeyMap.lookup (Aeson.Key.fromText field) o of
          Just (Aeson.String t) -> [t]
          Just (Aeson.Object nm) -> case Aeson.KeyMap.lookup "label" nm of
            Just (Aeson.String t) -> [t]
            _ -> []
          _ -> []
        kids = concatMap go (Aeson.KeyMap.elems o)
     in here <> kids
  go (Aeson.Array xs) = concatMap go (toList xs)
  go _ = []

-- | Rules with a type whose constructors carry data, as an input and as the
-- result.
taggedInputJL4 :: Text
taggedInputJL4 = Text.unlines
  [ "IMPORT prelude"
  , ""
  , "DECLARE Payment IS ONE OF"
  , "  Cash"
  , "  Card HAS `card fee` IS A NUMBER"
  , "  Voucher HAS code IS A MAYBE STRING"
  , ""
  , "DECLARE Box HAS p IS A Payment"
  , ""
  , "DECLARE Verdict IS ONE OF"
  , "  Verdict HAS reason IS A STRING"
  , "  None"
  , ""
  , "GIVEN p IS A Payment"
  , "GIVETH A NUMBER"
  , "`fee of` p MEANS"
  , "  CONSIDER p"
  , "  WHEN Card f THEN f"
  , "  WHEN Voucher c THEN 1"
  , "  WHEN Cash THEN 0"
  , ""
  , "@export Fee for a payment"
  , "GIVEN p IS A Payment"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`fee for` MEANS `fee of` p"
  , ""
  , "@export Fee in a box"
  , "GIVEN b IS A Box"
  , "GIVETH A NUMBER"
  , "`boxed fee` MEANS `fee of` (b's p)"
  , ""
  , "@export Total fee"
  , "GIVEN ps IS A LIST OF Payment"
  , "GIVETH A NUMBER"
  , "`total fee` MEANS sum (map `fee of` ps)"
  , ""
  , "@export Verdict"
  , "GIVEN v IS A Verdict"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`verdict` MEANS"
  , "  CONSIDER v"
  , "  WHEN Verdict r THEN 1"
  , "  WHEN None THEN 0"
  ]

unitJL4 :: Text
unitJL4 = Text.unlines
  [ "IMPORT prelude"
  , ""
  , "DECLARE Unit IS ONE OF Unit"
  , ""
  , "@export Takes a unit"
  , "GIVEN u IS A Unit"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`takes unit` MEANS"
  , "  CONSIDER u"
  , "  WHEN Unit THEN 1"
  , ""
  , "@export Gives a unit"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A Unit"
  , "`gives unit` MEANS Unit"
  ]

recordFormJL4 :: Text
recordFormJL4 = Text.unlines
  [ "DECLARE Pair HAS"
  , "  left IS A NUMBER"
  , "  right IS A NUMBER"
  , ""
  , "@export Pair sum"
  , "GIVEN p IS A Pair"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`pair sum` MEANS p's left + p's right"
  , ""
  , "DECLARE Holder HAS q IS A Pair"
  , ""
  , "@export Held sum"
  , "GIVEN h IS A Holder"
  , "GIVETH A NUMBER"
  , "`held sum` MEANS h's q's left + h's q's right"
  ]

scalarFormJL4 :: Text
scalarFormJL4 = Text.unlines
  [ "IMPORT prelude"
  , ""
  , "DECLARE Held HAS"
  , "  f IS A BOOLEAN"
  , "  t IS A TIME"
  , "  w IS A DATETIME"
  , ""
  , "@export Flag"
  , "GIVEN b IS A BOOLEAN"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`flag` MEANS IF b THEN 1 ELSE 0"
  , ""
  , "@export Plus one"
  , "GIVEN n IS A NUMBER"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`plus one` MEANS n + 1"
  , ""
  , "@export Echo"
  , "GIVEN s IS A STRING"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A STRING"
  , "`echo` MEANS s"
  , ""
  , "@export Day of"
  , "GIVEN d IS A DATE"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A DATE"
  , "`day of` MEANS d"
  , ""
  , "@export Clock"
  , "GIVEN t IS A TIME"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A TIME"
  , "`clock` MEANS t"
  , ""
  , "@export When"
  , "GIVEN w IS A DATETIME"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A DATETIME"
  , "`when` MEANS w"
  , ""
  , "@export Held flag"
  , "GIVEN h IS A Held"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`held flag` MEANS IF h's f THEN 1 ELSE 0"
  , ""
  , "@export Held time"
  , "GIVEN h IS A Held"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A TIME"
  , "`held time` MEANS h's t"
  , ""
  , "@export Held when"
  , "GIVEN h IS A Held"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A DATETIME"
  , "`held when` MEANS h's w"
  , ""
  , "@export Total"
  , "GIVEN ns IS A LIST OF NUMBER"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`total` MEANS sum ns"
  , ""
  , "@export Maybe echo"
  , "GIVEN m IS A MAYBE STRING"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A STRING"
  , "`maybe echo` MEANS"
  , "  CONSIDER m"
  , "  WHEN JUST x THEN x"
  , "  WHEN NOTHING THEN \"none\""
  ]

enumFormJL4 :: Text
enumFormJL4 = Text.unlines
  [ "DECLARE Party IS ONE OF Landlord, Tenant"
  , "DECLARE Lease HAS payer IS A Party"
  , "DECLARE Tone IS ONE OF Tone, Loud"
  , "DECLARE `Signed Waiver` IS ONE OF `Signed Waiver`"
  , "DECLARE Payment IS ONE OF"
  , "  Cash"
  , "  Card HAS fee IS A NUMBER"
  , ""
  , "GIVEN p IS A Party"
  , "GIVETH A NUMBER"
  , "`payer number` p MEANS"
  , "  CONSIDER p"
  , "  WHEN Landlord THEN 1"
  , "  OTHERWISE 2"
  , ""
  , "@export Who pays"
  , "GIVEN p IS A Party"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`who pays` MEANS `payer number` p"
  , ""
  , "@export Lease payer"
  , "GIVEN l IS A Lease"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`lease payer` MEANS `payer number` (l's payer)"
  , ""
  , "@export First party"
  , "GIVEN ps IS A LIST OF Party"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`first party` MEANS"
  , "  CONSIDER ps"
  , "  WHEN EMPTY THEN 0"
  , "  WHEN x FOLLOWED BY rest THEN `payer number` x"
  , ""
  , "@export Maybe party"
  , "GIVEN mp IS A MAYBE Party"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`maybe party` MEANS"
  , "  CONSIDER mp"
  , "  WHEN NOTHING THEN 0"
  , "  WHEN JUST x THEN `payer number` x"
  , ""
  , "@export Tone"
  , "GIVEN t IS A Tone"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`tone` MEANS"
  , "  CONSIDER t"
  , "  WHEN Tone THEN 1"
  , "  WHEN Loud THEN 2"
  , ""
  , "@export Waiver"
  , "GIVEN w IS A `Signed Waiver`"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`waiver` MEANS 1"
  , ""
  , "@export Payment"
  , "GIVEN pay IS A Payment"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`payment` MEANS"
  , "  CONSIDER pay"
  , "  WHEN Cash THEN 1"
  , "  OTHERWISE 2"
  ]

typeArgumentsJL4 :: Text
typeArgumentsJL4 = Text.unlines $
  [ "DECLARE Sealed OF a HAS content IS AN a"
  , "DECLARE Wrapped OF a HAS inner IS A Sealed OF a"
  , "DECLARE Labelled OF a, b HAS"
  , "  label IS AN a"
  , "  value IS A b"
  , "DECLARE Pick OF a IS ONE OF"
  , "  Skip"
  , "  Take HAS item IS AN a"
  , "DECLARE Colour IS ONE OF Red, Green"
  , "DECLARE Pt HAS x IS A NUMBER"
  ] <> concatMap rule
  [ ("sealed date", "Sealed OF DATE", ["DATE_YEAR (s's content)"])
  , ("sealed time", "Sealed OF TIME", ["TIME_HOUR (s's content)"])
  , ("sealed datetime", "Sealed OF DATETIME", ["DATE_YEAR (DATETIME_DATE (s's content))"])
  , ("sealed dates", "Sealed OF (LIST OF DATE)",
      ["CONSIDER s's content", "  WHEN EMPTY THEN 0", "  WHEN d FOLLOWED BY rest THEN DATE_YEAR d"])
  , ("sealed sealed date", "Sealed OF (Sealed OF DATE)", ["DATE_YEAR (s's content's content)"])
  , ("wrapped date", "Wrapped OF DATE", ["DATE_YEAR (s's inner's content)"])
  , ("taken date", "Pick OF DATE", ["CONSIDER s", "  WHEN Skip THEN 0", "  WHEN Take d THEN DATE_YEAR d"])
  , ("labelled date", "Labelled OF NUMBER, DATE", ["s's label PLUS DATE_YEAR (s's value)"])
  , ("sealed maybe", "Sealed OF (MAYBE NUMBER)", ["CONSIDER s's content", "  WHEN NOTHING THEN 0", "  WHEN JUST n THEN n"])
  , ("sealed colour", "Sealed OF Colour", ["CONSIDER s's content", "  WHEN Green THEN 2", "  OTHERWISE 1"])
  , ("sealed point", "Sealed OF Pt", ["s's content's x"])
  , ("sealed numbers", "Sealed OF (LIST OF NUMBER)",
      ["CONSIDER s's content", "  WHEN EMPTY THEN 0", "  WHEN n FOLLOWED BY rest THEN n"])
  ]
 where
  rule :: (Text, Text, [Text]) -> [Text]
  rule (name, ty, body) =
    [ "", "@export " <> name, "GIVEN s IS A " <> ty, "      pad IS A MAYBE NUMBER", "GIVETH A NUMBER", "`" <> name <> "` s pad MEANS" ]
      <> map ("  " <>) body

typeParamsJL4 :: Text
typeParamsJL4 = Text.unlines
  [ "IMPORT prelude"
  , ""
  , "DECLARE Holding a IS ONE OF"
  , "  Holding HAS amount IS AN a"
  , "DECLARE Box a HAS value IS AN a"
  , "DECLARE Pick a IS ONE OF"
  , "  Skip"
  , "  Take HAS item IS AN a"
  , "DECLARE Bag a HAS items IS A LIST OF a"
  , "DECLARE Opt a HAS inner IS A MAYBE a"
  , ""
  , "@export Holding amount"
  , "GIVEN h IS A Holding OF NUMBER"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`holding amount` MEANS"
  , "  CONSIDER h"
  , "  WHEN Holding n THEN n"
  , ""
  , "@export Box value"
  , "GIVEN b IS A Box OF NUMBER"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`box value` MEANS b's value"
  , ""
  , "@export Pick value"
  , "GIVEN p IS A Pick OF NUMBER"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`pick value` MEANS"
  , "  CONSIDER p"
  , "  WHEN Skip THEN 0"
  , "  WHEN Take n THEN n"
  , ""
  , "@export Bag total"
  , "GIVEN g IS A Bag OF NUMBER"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`bag total` MEANS sum (g's items)"
  , ""
  , "@export Opt value"
  , "GIVEN o IS AN Opt OF NUMBER"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`opt value` MEANS"
  , "  CONSIDER o's inner"
  , "  WHEN JUST n THEN n"
  , "  WHEN NOTHING THEN -1"
  ]

recordLikeJL4 :: Text
recordLikeJL4 = Text.unlines
  [ "IMPORT prelude"
  , ""
  , "DECLARE `Deposit Refund` IS ONE OF"
  , "  `Deposit Refund` HAS amount IS A NUMBER"
  , ""
  , "@export Refund amount"
  , "GIVEN r IS A `Deposit Refund`"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`refund amount` MEANS"
  , "  CONSIDER r"
  , "  WHEN `Deposit Refund` a THEN a"
  , ""
  , "@export A refund"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A `Deposit Refund`"
  , "`refund of` MEANS `Deposit Refund` n"
  ]

eitherInputJL4 :: Text
eitherInputJL4 = Text.unlines
  [ "DECLARE Box HAS v IS AN EITHER STRING NUMBER"
  , ""
  , "GIVEN e IS AN EITHER STRING NUMBER"
  , "GIVETH A NUMBER"
  , "`value of` e MEANS"
  , "  CONSIDER e"
  , "  WHEN LEFT s THEN -1"
  , "  WHEN RIGHT n THEN n"
  , ""
  , "@export Side"
  , "GIVEN e IS AN EITHER STRING NUMBER"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`side` MEANS `value of` e"
  , ""
  , "@export Boxed"
  , "GIVEN b IS A Box"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`boxed` MEANS `value of` (b's v)"
  , ""
  , "@export Fee"
  , "GIVEN `the claim` IS AN EITHER STRING NUMBER"
  , "      pad IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`fee` MEANS"
  , "  CONSIDER `the claim`"
  , "  WHEN RIGHT amount THEN amount * 0.05"
  , "  OTHERWISE 50"
  , ""
  , "@export Total"
  , "GIVEN es IS A LIST OF (EITHER STRING NUMBER)"
  , "GIVETH A NUMBER"
  , "`total` MEANS 0"
  ]
