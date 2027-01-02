{-# LANGUAGE OverloadedStrings #-}

-- | Black-box tests for what @l4 deploy@ and @l4 redeploy@ print about a
-- changed default (U2 option B of the TYPICALLY wave, bench ruling
-- 2026-11-17: a redeploy that changes a published default is applied and
-- reported, never blocked).
--
-- The service's own behaviour is tested in @jl4-service@. These tests put a
-- stub in its place, answering the calls the command makes in the order it
-- makes them, so that what the command does with the @notices@ of a job is
-- the only thing under test: lines on stdout when the update is applied, lines
-- on stderr beside the error when it is rejected, the same list as JSON under
-- @--json@, and nothing extra when the service sends none (an older service).
--
-- The same for @keptContracts@: the contracts that the service keeps of the
-- deployment, for which it refuses an update (legalese/l4-ide#1632).
module CliTest.Deploy (spec) where

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Data.List (isInfixOf)
import System.Exit (ExitCode (..))
import Test.Hspec

import Network.HTTP.Types (hContentType, status200, status202, status404, status409)
import Network.Wai (Application, pathInfo, requestMethod, responseLBS, strictRequestBody)
import Network.Wai.Handler.Warp (testWithApplication)

import CliTest.Common

-- | One changed default, as the service writes it.
fee :: Aeson.Value
fee = Aeson.object
  [ "kind" Aeson..= ("default-changed" :: String)
  , "function" Aeson..= ("fee" :: String)
  , "input" Aeson..= ("grace days" :: String)
  , "old" Aeson..= (5 :: Int)
  , "new" Aeson..= (7 :: Int)
  ]

-- | A record field's default, which is a dotted path, and a text value.
colour :: Aeson.Value
colour = Aeson.object
  [ "kind" Aeson..= ("default-changed" :: String)
  , "function" Aeson..= ("pick colour" :: String)
  , "input" Aeson..= ("cfg.shade" :: String)
  , "old" Aeson..= ("Green" :: String)
  , "new" Aeson..= ("Red" :: String)
  ]

-- | A service that has a deployment called @late-fee@ and answers a @PUT@ with
-- one job whose terminal answer is the given object.
stub :: Aeson.Value -> Application
stub job req respond = respond $ case (requestMethod req, pathInfo req) of
  ("GET", ["deployments", "late-fee"]) -> json status200 ready
  ("PUT", ["deployments", "late-fee"]) ->
    json status202 (Aeson.object ["id" Aeson..= ("late-fee" :: String), "status" Aeson..= ("compiling" :: String), "updateId" Aeson..= ("job-1" :: String)])
  ("GET", ["deployments", "late-fee", "updates", "job-1"]) -> json status200 job
  _ -> json status404 (Aeson.object ["error" Aeson..= ("not found" :: String)])
 where
  json st v = responseLBS st [(hContentType, "application/json")] (Aeson.encode v)
  ready = Aeson.object
    [ "id" Aeson..= ("late-fee" :: String)
    , "status" Aeson..= ("ready" :: String)
    , "metadata" Aeson..= Aeson.object
        [ "deploymentVersion" Aeson..= ("1.0.1" :: String)
        , "functions" Aeson..= [Aeson.object ["name" Aeson..= ("fee" :: String)]]
        ]
    ]

applied :: [Aeson.Value] -> Aeson.Value
applied ns = Aeson.object
  [ "updateId" Aeson..= ("job-1" :: String), "deploymentId" Aeson..= ("late-fee" :: String)
  , "status" Aeson..= ("applied" :: String), "notices" Aeson..= ns ]

rejected :: [Aeson.Value] -> Aeson.Value
rejected ns = Aeson.object
  [ "updateId" Aeson..= ("job-1" :: String), "deploymentId" Aeson..= ("late-fee" :: String)
  , "status" Aeson..= ("rejected" :: String), "notices" Aeson..= ns
  , "error" Aeson..= ("Update rejected \8212 it would break existing integrations: fee parameter late days removed" :: String) ]

-- | An older service: the job has no @notices@ at all.
appliedOld :: Aeson.Value
appliedOld = Aeson.object
  [ "updateId" Aeson..= ("job-1" :: String), "deploymentId" Aeson..= ("late-fee" :: String)
  , "status" Aeson..= ("applied" :: String) ]

-- | The @notices@ member of the JSON a command printed; 'Nothing' when there
-- is no such member, so that "null" and "absent" are not mixed up either.
noticesIn :: String -> Maybe Aeson.Value
noticesIn out = case Aeson.decode (BSL8.pack out) of
  Just (Aeson.Object o) -> KeyMap.lookup "notices" o
  _ -> Nothing

-- | What the service says of the contracts that it keeps.
kept :: Aeson.Value
kept = Aeson.object
  [ "held" Aeson..= (2 :: Int), "instances" Aeson..= (["s1", "s2"] :: [String])
  , "files" Aeson..= [Aeson.object ["file" Aeson..= ("terms.l4" :: String), "difference" Aeson..= ("added" :: String)]] ]

refusal :: String
refusal = "Update refused: this deployment keeps 2 contracts, and the update changes its rules.\n  terms.l4 is added"

-- | A service that keeps contracts: it refuses a @PUT@ at once, unless the
-- upload has the field that insists, and the job then names the contracts.
keeping :: Application
keeping req respond = do
  body <- strictRequestBody req
  if requestMethod req == "PUT" && not ("applyToKeptContracts" `isInfixOf` BSL8.unpack body)
    then respond $ responseLBS status409 [(hContentType, "application/json")]
      (Aeson.encode (Aeson.object ["error" Aeson..= refusal, "keptContracts" Aeson..= kept]))
    else stub (withKept (applied [])) req respond

withKept :: Aeson.Value -> Aeson.Value
withKept = \ case
  Aeson.Object o -> Aeson.Object (KeyMap.insert "keptContracts" kept o)
  v -> v

keptSpec :: FilePath -> Spec
keptSpec bin = describe "l4 redeploy, contracts that the service keeps (stub service)" $ do
  let redeploy port extra = runL4 bin
        ([ "redeploy", cleanFixture, "--name", "late-fee", "--server", "http://127.0.0.1:" <> show port ] <> extra)
      against service act = testWithApplication (pure service) act
      member k out = case Aeson.decode (BSL8.pack out) of
        Just (Aeson.Object o) -> KeyMap.lookup k o
        _ -> Nothing
      -- an update that came upon a contract while it compiled
      late = stub (withKept (Aeson.object ["status" Aeson..= ("rejected" :: String), "notices" Aeson..= ([] :: [Int]), "error" Aeson..= refusal]))

  it "prints what the service says, and the option that applies it, which is not --force" $
    mapM_ (\service -> against service $ \port -> do
      Output code _ serr <- redeploy port []
      code `shouldBe` ExitFailure 1
      mapM_ (\l -> serr `shouldSatisfy` (l `isInfixOf`)) ["keeps 2 contracts", "  terms.l4 is added", "--name NEW-NAME`, and the second", "--name late-fee --apply-to-kept-contracts`."]
      serr `shouldSatisfy` (not . ("--force" `isInfixOf`))) [keeping, late]

  it "says the same under --json, and with --no-wait" $
    against keeping $ \port ->
      mapM_ (\extra -> do
        Output code sout _ <- redeploy port ("--json" : extra)
        code `shouldBe` ExitFailure 1
        (member "status" sout, member "error" sout, member "keptContracts" sout)
          `shouldBe` (Just "rejected", Just (Aeson.toJSON refusal), Just kept)) [[], ["--no-wait"]]

  it "insists when asked to, and names the contracts" $
    against keeping $ \port -> do
      Output code sout _ <- redeploy port ["--apply-to-kept-contracts"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("The service keeps 2 contracts of this deployment, now read under the new rules, past and all: s1, s2." `isInfixOf`)
      Output _ json _ <- redeploy port ["--apply-to-kept-contracts", "--json"]
      member "keptContracts" json `shouldBe` Just kept

  it "does not send an update that breaks callers round to --force, when it was told to insist" $
    against (stub (rejected [])) $ \port -> do
      Output code _ serr <- redeploy port ["--apply-to-kept-contracts"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--name NEW-NAME`" `isInfixOf`)
      serr `shouldSatisfy` (not . ("--force" `isInfixOf`))

  it "says nothing of contracts when the service did not" $
    against (stub (applied [])) $ \port -> do
      Output _ sout _ <- redeploy port []
      sout `shouldSatisfy` (not . ("The service keeps" `isInfixOf`))

  it "does not take --force with it, which the service refuses while contracts are kept" $
    against keeping $ \port -> do
      Output code _ serr <- redeploy port ["--force", "--apply-to-kept-contracts"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("do not go together" `isInfixOf`)

spec :: FilePath -> Spec
spec bin = keptSpec bin >> defaultSpec bin

defaultSpec :: FilePath -> Spec
defaultSpec bin = describe "l4 redeploy, a changed default (stub service)" $ do
  let redeploy port extra = runL4 bin
        ([ "redeploy", cleanFixture, "--name", "late-fee", "--server", "http://127.0.0.1:" <> show port ] <> extra)
      against job act = testWithApplication (pure (stub job)) act

  it "applies the update and lists each changed default on stdout" $
    against (applied [fee, colour]) $ \port -> do
      Output code sout serr <- redeploy port []
      (code, serr) `shouldBe` (ExitSuccess, serr)
      sout `shouldSatisfy` ("Deployed 'late-fee'" `isInfixOf`)
      sout `shouldSatisfy` ("Changed defaults (reported, not blocking)" `isInfixOf`)
      sout `shouldSatisfy` ("fee, input grace days: 5 -> 7" `isInfixOf`)
      sout `shouldSatisfy` ("pick colour, input cfg.shade: \"Green\" -> \"Red\"" `isInfixOf`)

  it "says one changed default in the singular" $
    against (applied [fee]) $ \port -> do
      Output _ sout _ <- redeploy port []
      sout `shouldSatisfy` ("Changed default (reported, not blocking)" `isInfixOf`)

  it "carries the same list under --json" $
    against (applied [fee]) $ \port -> do
      Output code sout _ <- redeploy port ["--json"]
      code `shouldBe` ExitSuccess
      case Aeson.decode (BSL8.pack sout) of
        Just (Aeson.Object o) -> KeyMap.lookup "notices" o `shouldBe` Just (Aeson.toJSON [fee])
        other -> expectationFailure ("not a JSON object: " <> show other)

  it "prints nothing extra when there is no changed default" $
    against (applied []) $ \port -> do
      Output code sout _ <- redeploy port []
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Deployed 'late-fee'" `isInfixOf`)
      sout `shouldSatisfy` (not . ("Changed default" `isInfixOf`))

  it "prints nothing extra for a job from an older service, which sent no notices" $
    against appliedOld $ \port -> do
      Output code sout _ <- redeploy port []
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` (not . ("Changed default" `isInfixOf`))

  -- A script reading .notices must be able to tell a service that said there
  -- were none ([]) from one that did not say (null): an older service sends
  -- no notices at all.
  it "says [] under --json when the service said there were none, and null when it did not say" $ do
    against (applied []) $ \port -> do
      Output _ sout _ <- redeploy port ["--json"]
      noticesIn sout `shouldBe` Just (Aeson.Array mempty)
    against appliedOld $ \port -> do
      Output _ sout _ <- redeploy port ["--json"]
      noticesIn sout `shouldBe` Just Aeson.Null

  it "lists the changed defaults beside the error when the update is rejected, and still fails" $
    against (rejected [fee]) $ \port -> do
      Output code _ serr <- redeploy port []
      code `shouldNotBe` ExitSuccess
      serr `shouldSatisfy` ("would break existing integrations" `isInfixOf`)
      serr `shouldSatisfy` ("The upload also changes 1 default (reported, not a reason for the rejection)" `isInfixOf`)
      serr `shouldSatisfy` ("fee, input grace days: 5 -> 7" `isInfixOf`)
