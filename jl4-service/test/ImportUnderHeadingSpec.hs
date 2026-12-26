{-# LANGUAGE OverloadedStrings #-}

-- | An IMPORT below a § heading: refused in a new deploy, and let through, with
-- a warning, in a stored deployment that holds one.
--
-- Such an IMPORT is not read. Until legalese/l4-ide#1437 nothing said so, and a
-- deployment was accepted whose names came from another module or from none:
-- the service treats a name that nothing defines in an @\@export@ as an input
-- the caller supplies, so the schema it published was wrong. The checker now
-- refuses the IMPORT, and a new deploy that holds one is refused with it.
--
-- A deployment stored before that holds such an IMPORT may be serving, and
-- must not be taken away at the next restart. When the service restores it, it
-- compiles the stored sources as they are, with that one error left out of the
-- check, in that file and in any file it imports, and logs a WARN for each
-- such IMPORT.
--
-- The servers here come from @testWithApplication@; the store is the one the
-- test helpers make.
module ImportUnderHeadingSpec (spec) where

import Test.Hspec

import Backend.Api (FnLiteral (..), ResponseWithReason (..))
import Compiler (compileBundle, computeVersion)
import DeploymentLoader (warnImportsUnderHeadings)
import IntegrationSpec
  ( answerOrError, assertRecompiled, assertSuccess, buildMultipartMethod, buildMultipartRequest, createZipBundle, evalFunction
  , httpGet, pollUpdate, statusCode', wireAt, withEmptyService, withServiceFromSources
  , withServicesRestarted
  )
import UnresolvedImportSpec (withLog)

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy as LBS
import Data.Foldable (toList)
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text.Encoding
import qualified Data.Text.IO as Text.IO
import Network.HTTP.Client (Response, httpLbs, responseBody)
import System.FilePath ((</>))

-- | An exported rule that reads `the rate`, after these lines.
exported :: [Text] -> Text
exported above = Text.unlines $
  above <>
  [ ""
  , "@export Works out a number"
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE worked x IS x TIMES `the rate`"
  ]

rates :: Text
rates = "DECIDE `the rate` IS 2\n"

-- | Why a bundle was refused, if it was.
refusal :: Map FilePath Text -> IO (Maybe Text)
refusal bundle = fmap fst $ withLog \logger ->
  either Just (const Nothing) <$> compileBundle logger "import-under-heading" bundle

refusedForTheImport :: Maybe Text -> Bool
refusedForTheImport = maybe False ("An IMPORT must stand before the first § heading" `Text.isInfixOf`)

-- | A deployment as an older service may have stored it: two IMPORTs below a
-- heading, one of a module that exists and one of a module that does not. The
-- rule reads nothing from either.
storedMain :: Text
storedMain = Text.unlines
  [ "§ Rates"                        -- 1
  , ""                               -- 2
  , "IMPORT rates"                   -- 3
  , "IMPORT `no such module`"        -- 4
  , ""                               -- 5
  , "@export Works out a number"     -- 6
  , "GIVEN x IS A NUMBER"            -- 7
  , "GIVETH A NUMBER"                -- 8
  , "DECIDE worked x IS x TIMES 2"   -- 9
  ]

-- | The same rule with the IMPORTs gone, which a new deploy accepts.
withoutImports :: Text
withoutImports = Text.unlines
  [ "§ Rates"
  , ""
  , ""
  , ""
  , ""
  , "@export Works out a number"
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE worked x IS x TIMES 2"
  ]

fourArg :: Aeson.Value
fourArg = Aeson.object ["arguments" Aeson..= Aeson.object ["x" Aeson..= (4 :: Int)]]

-- | The log lines of a restore that say an IMPORT was left out, as (file, line,
-- module), for one deployment.
leftOut :: Text -> [Aeson.Value] -> [(Text, Int, Text)]
leftOut deployId logLines =
  [ (file, line, modName)
  | Aeson.Object o <- logLines
  , KeyMap.lookup "level" o == Just (Aeson.String "warn")
  , Just (Aeson.String msg) <- [KeyMap.lookup "msg" o]
  , "IMPORT below a § heading" `Text.isInfixOf` msg
  , KeyMap.lookup "deploymentId" o == Just (Aeson.String deployId)
  , Just (Aeson.String file) <- [KeyMap.lookup "file" o]
  , Just (Aeson.Number n) <- [KeyMap.lookup "line" o]
  , Just (Aeson.String modName) <- [KeyMap.lookup "module" o]
  , let line = round n
  ]

-- | The text of the one file that the file browser returns.
servedContent :: Response LBS.ByteString -> Maybe Text
servedContent resp = case wireAt resp ["files"] of
  Right (Aeson.Array files)
    | (Aeson.Object file : _) <- toList files
    , Just (Aeson.String content) <- KeyMap.lookup "content" file -> Just content
  _ -> Nothing

-- | What 'warnImportsUnderHeadings' logs for one file.
warned :: Text -> IO [BS8.ByteString]
warned content = fmap snd $ withLog \logger ->
  warnImportsUnderHeadings logger "warning" (Map.singleton "main.l4" content)

isWarning :: BS8.ByteString -> Bool
isWarning = BS8.isInfixOf "which is not read; a new deploy of it would be refused"

-- | A rule that doubles, in a module of its own.
twiceOf :: Text
twiceOf = Text.unlines ["GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`twice of` n MEANS n TIMES 2"]

spec :: Spec
spec = describe "an IMPORT below a § heading" do
  describe "in a new deploy" do
    it "is accepted when the IMPORT is above the first heading, which is what the bundles below break" do
      why <- refusal $ Map.fromList
        [ ("main.l4", exported ["IMPORT rates", "", "§ Rates"])
        , ("rates.l4", rates)
        ]
      why `shouldBe` Nothing

    it "is refused when the module exists, and the error says where to move the IMPORT" do
      why <- refusal $ Map.fromList
        [ ("main.l4", exported ["§ Rates", "", "IMPORT rates"])
        , ("rates.l4", rates)
        ]
      why `shouldSatisfy` refusedForTheImport
      why `shouldSatisfy` maybe False ("Move this IMPORT (line 3) to above the first § heading, which is on line 1" `Text.isInfixOf`)

    it "is refused when the module does not exist, which used to check clean" do
      why <- refusal $ Map.fromList
        [ ("main.l4", exported ["§ Rates", "", "IMPORT nosuchmodule"]) ]
      why `shouldSatisfy` refusedForTheImport

    it "is refused when the IMPORT is below a second heading" do
      why <- refusal $ Map.fromList
        [ ("main.l4", exported ["§ First", "", "DECIDE `a number` IS 1", "", "§ Second", "", "IMPORT rates"])
        , ("rates.l4", rates)
        ]
      why `shouldSatisfy` refusedForTheImport

    it "is refused by the control plane: the job is rejected, with the error, and nothing is deployed" do
      withEmptyService \baseUrl mgr -> do
        resp <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") "under-heading-new"
          (createZipBundle [("main.l4", storedMain)])
        statusCode' resp `shouldBe` 202
        (st, err) <- pollUpdate baseUrl mgr "under-heading-new" resp
        st `shouldBe` "rejected"
        err `shouldSatisfy` refusedForTheImport
        gone <- httpGet mgr (baseUrl <> "/deployments/under-heading-new")
        statusCode' gone `shouldBe` 404

  describe "in a deployment stored before the error" do
    let bundle = [("main.l4", storedMain), ("rates.l4", rates)]
        deployId = "under-heading-stored"

    it "is restored, answers as the same rule does without the IMPORTs, and says at WARN which IMPORTs it left out" do
      withServicesRestarted [(deployId, bundle)] (const (pure ())) \logLines baseUrl mgr -> do
        assertRecompiled deployId logLines
        status <- httpGet mgr (baseUrl <> "/deployments/" <> Text.unpack deployId)
        wireAt status ["status"] `shouldBe` Right (Aeson.String "ready")
        resp <- evalFunction baseUrl mgr deployId "worked" fourArg
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 8)
        leftOut deployId logLines `shouldBe` [("main.l4", 3, "rates"), ("main.l4", 4, "`no such module`")]
      -- the same rule with no IMPORTs, compiled as a deploy compiles it
      withServiceFromSources "under-heading-before" [("main.l4", withoutImports)] \baseUrl mgr -> do
        resp <- evalFunction baseUrl mgr "under-heading-before" "worked" fourArg
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 8)

    it "answers on the wrapper path as on the direct path: a call with an input given as {} is evaluated through a wrapper module, which checks the stored sources again" do
      let storedBool = Text.unlines
            [ "§ Rules"
            , ""
            , "IMPORT rates"
            , ""
            , "@export Whether b holds"
            , "GIVEN b IS A BOOLEAN"
            , "      pad IS A BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "DECIDE holds IF b"
            ]
          call baseUrl mgr pad = evalFunction baseUrl mgr "under-heading-wrapper" "holds"
            (Aeson.object ["arguments" Aeson..= Aeson.object ["b" Aeson..= True, "pad" Aeson..= pad]])
      withServicesRestarted [("under-heading-wrapper", [("main.l4", storedBool), ("rates.l4", rates)])] (const (pure ()))
        \logLines baseUrl mgr -> do
          leftOut "under-heading-wrapper" logLines `shouldBe` [("main.l4", 3, "rates")]
          direct <- call baseUrl mgr (Aeson.Bool False)
          answerOrError direct `shouldBe` (200, Right (FnLitBool True))
          wrapped <- call baseUrl mgr (Aeson.object [])
          answerOrError wrapped `shouldBe` (200, Right (FnLitBool True))

    it "keeps the stored file and what the service shows of it exactly as the client sent them" do
      storeDir <- newIORef ""
      withServicesRestarted [(deployId, bundle)] (writeIORef storeDir) \_ baseUrl mgr -> do
        dir <- readIORef storeDir
        -- the file in the store
        onDisk <- Text.IO.readFile (dir </> Text.unpack deployId </> "sources" </> "main.l4")
        onDisk `shouldBe` storedMain
        -- the file as the service serves it
        served <- httpGet mgr (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/files?file=main.l4")
        servedContent served `shouldBe` Just storedMain
        -- the version names the sources as they were deployed
        status <- httpGet mgr (baseUrl <> "/deployments/" <> Text.unpack deployId)
        wireAt status ["metadata", "version"]
          `shouldBe` Right (Aeson.String (computeVersion (Map.fromList bundle)))

    it "does not read the IMPORT: a name that only that module defines stays undefined, as it was, and a call that reads it is answered with an error that names it" do
      -- The rule reads `the rate`, which only rates.l4 defines. Were the IMPORT
      -- read where it stands (hoisted, say), `the rate` would be 2 and the call
      -- would answer 8, as the deployment with the IMPORT above its heading
      -- does (the test below). Not read, `the rate` has no value.
      let readsRates = [("main.l4", exported ["§ Rates", "", "IMPORT rates"]), ("rates.l4", rates)]
      withServicesRestarted [("under-heading-reads", readsRates)] (const (pure ())) \logLines baseUrl mgr -> do
        leftOut "under-heading-reads" logLines `shouldBe` [("main.l4", 3, "rates")]
        status <- httpGet mgr (baseUrl <> "/deployments/under-heading-reads")
        wireAt status ["status"] `shouldBe` Right (Aeson.String "ready")
        resp <- evalFunction baseUrl mgr "under-heading-reads" "worked" fourArg
        statusCode' resp `shouldBe` 422
        Text.Encoding.decodeUtf8 (LBS.toStrict (responseBody resp))
          `shouldSatisfy` Text.isInfixOf "`the rate` is read in main.l4 and never declared"

    it "refuses an update of the same files, and a deploy of them under another id, and keeps serving; the same files posted under the same id are the deployment as it stands" do
      withServicesRestarted [(deployId, bundle)] (const (pure ())) \_ baseUrl mgr -> do
        -- an update (PUT) is compiled, and refused
        put <- (`httpLbs` mgr) =<< buildMultipartMethod "PUT" (baseUrl <> "/deployments/" <> Text.unpack deployId) Nothing
          (createZipBundle bundle)
        (putStatus, putError) <- pollUpdate baseUrl mgr deployId put
        putStatus `shouldBe` "rejected"
        putError `shouldSatisfy` refusedForTheImport
        -- so is a deploy under another id
        post <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") "under-heading-other"
          (createZipBundle bundle)
        (postStatus, postError) <- pollUpdate baseUrl mgr "under-heading-other" post
        postStatus `shouldBe` "rejected"
        postError `shouldSatisfy` refusedForTheImport
        gone <- httpGet mgr (baseUrl <> "/deployments/under-heading-other")
        statusCode' gone `shouldBe` 404
        -- exactly the stored files, posted under the id they are stored under,
        -- are what the service answers for any identical POST: the deployment
        -- as it stands, with no job
        same <- (`httpLbs` mgr) =<< buildMultipartRequest (baseUrl <> "/deployments") deployId (createZipBundle bundle)
        wireAt same ["status"] `shouldBe` Right (Aeson.String "ready")
        -- and the deployment is still serving
        resp <- evalFunction baseUrl mgr deployId "worked" fourArg
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 8)

    it "says nothing about a deployment that has no such IMPORT" do
      withServicesRestarted [("under-heading-clean", [("main.l4", exported ["IMPORT rates", "", "§ Rates"]), ("rates.l4", rates)])]
        (const (pure ())) \logLines baseUrl mgr -> do
          leftOut "under-heading-clean" logLines `shouldBe` []
          resp <- evalFunction baseUrl mgr "under-heading-clean" "worked" fourArg
          assertSuccess resp \r ->
            Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 8)

    it "reads the file as the earlier build did when a section holds nothing but such an IMPORT: an IMPORT at the left margin after it is at the top of the file, and is read" do
      -- The section's body is the one indented IMPORT. The IMPORT at the left
      -- margin after it ends the section, so it is at the top of the file and
      -- is read: `twice of` comes from other.l4, and only from there. The file
      -- is compiled as it is stored, so its layout is the one the earlier
      -- build read.
      let sectionOfImports = Text.unlines
            [ "§ Rates"                              -- 1
            , "  IMPORT rates"                       -- 2
            , "IMPORT other"                         -- 3
            , ""                                     -- 4
            , "@export Works out a number"           -- 5
            , "GIVEN x IS A NUMBER"                  -- 6
            , "GIVETH A NUMBER"                      -- 7
            , "DECIDE worked x IS `twice of` x"      -- 8
            ]
          files = [("main.l4", sectionOfImports), ("rates.l4", rates), ("other.l4", twiceOf)]
      why <- refusal (Map.fromList files)
      why `shouldSatisfy` maybe False ("Move this IMPORT (line 2)" `Text.isInfixOf`)
      withServicesRestarted [("under-heading-section", files)] (const (pure ())) \logLines baseUrl mgr -> do
        leftOut "under-heading-section" logLines `shouldBe` [("main.l4", 2, "rates")]
        status <- httpGet mgr (baseUrl <> "/deployments/under-heading-section")
        wireAt status ["status"] `shouldBe` Right (Aeson.String "ready")
        resp <- evalFunction baseUrl mgr "under-heading-section" "worked" fourArg
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 8)

    it "answers with the module imported above the heading when a second module that defines the same name is imported below it (the case that gave a wrong answer with no error)" do
      let twiceBy k = Text.unlines ["GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`twice of` n MEANS n TIMES " <> k]
          twoLibs = Text.unlines
            [ "IMPORT helperlib"                     -- 1
            , ""                                     -- 2
            , "§ Rates"                              -- 3
            , ""                                     -- 4
            , "IMPORT otherlib"                      -- 5
            , ""                                     -- 6
            , "@export Works out a number"           -- 7
            , "GIVEN x IS A NUMBER"                  -- 8
            , "GIVETH A NUMBER"                      -- 9
            , "DECIDE worked x IS `twice of` x"      -- 10
            ]
          files = [("main.l4", twoLibs), ("helperlib.l4", twiceBy "2"), ("otherlib.l4", twiceBy "3")]
      why <- refusal (Map.fromList files)
      why `shouldSatisfy` refusedForTheImport
      withServicesRestarted [("under-heading-twolibs", files)] (const (pure ())) \logLines baseUrl mgr -> do
        leftOut "under-heading-twolibs" logLines `shouldBe` [("main.l4", 5, "otherlib")]
        status <- httpGet mgr (baseUrl <> "/deployments/under-heading-twolibs")
        wireAt status ["status"] `shouldBe` Right (Aeson.String "ready")
        -- helperlib's `twice of`, as before the error existed: 4 gives 8, not 12
        resp <- evalFunction baseUrl mgr "under-heading-twolibs" "worked" fourArg
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 8)

    it "is let through in a file that the deployment imports, and the file that imports it is not told it has errors" do
      let helper = Text.unlines
            [ "§ Helper"                             -- 1
            , ""                                     -- 2
            , "IMPORT `no such module`"              -- 3
            , ""                                     -- 4
            , "DECIDE `the rate` IS 2"               -- 5
            ]
          files = [("main.l4", exported ["IMPORT helper", "", "§ Rates"]), ("helper.l4", helper)]
      why <- refusal (Map.fromList files)
      why `shouldSatisfy` refusedForTheImport
      withServicesRestarted [("under-heading-imported", files)] (const (pure ())) \logLines baseUrl mgr -> do
        leftOut "under-heading-imported" logLines `shouldBe` [("helper.l4", 3, "`no such module`")]
        status <- httpGet mgr (baseUrl <> "/deployments/under-heading-imported")
        wireAt status ["status"] `shouldBe` Right (Aeson.String "ready")
        resp <- evalFunction baseUrl mgr "under-heading-imported" "worked" fourArg
        assertSuccess resp \r ->
          Map.lookup "value" r.fnResult `shouldBe` Just (FnLitInt 8)

  describe "the warning for a stored file" do
    it "names one below a heading at any depth, and not one at the top of the file" do
      let source = Text.unlines
            [ "IMPORT prelude"
            , ""
            , "§ Outer"
            , ""
            , "  §§ Inner"
            , ""
            , "  IMPORT daydate"
            , ""
            , "DECIDE `a number` IS 1"
            ]
      logLines <- warned source
      case filter isWarning logLines of
        [one] -> do
          one `shouldSatisfy` BS8.isInfixOf "\"module\":\"daydate\""
          one `shouldSatisfy` BS8.isInfixOf "\"line\":7"
        other -> expectationFailure ("expected one line, got " <> show (length other))

    it "says nothing about a file that does not parse, which the compile reports" do
      logLines <- warned "§ Rates\n\nIMPORT rates\n\nDECIDE ( IS\n"
      filter isWarning logLines `shouldBe` []

    it "names a module written in backticks as it is written" do
      logLines <- warned "§ Rates\n\nIMPORT `my rates`\n"
      case filter isWarning logLines of
        [one] -> one `shouldSatisfy` BS8.isInfixOf "\"module\":\"`my rates`\""
        other -> expectationFailure ("expected one line, got " <> show (length other))
