{-# LANGUAGE OverloadedStrings #-}
-- | @--max-compile-memory-mb@ is a limit on the compile, and is lifted when
-- the compile ends (smucclaw/l4-ide#1131): a deploy job runs on after the
-- compile, on the same thread, to check for breaking changes, save the
-- bundle and register it, and the limit left on used to run out there and
-- stop the job before it was applied, leaving the update "compiling" for
-- good.
module CompileLimitSpec (spec) where

import Test.Hspec

import Application (app)
import BundleStore (initStore)
import ControlPlane (DeploymentStatusResponse (..), UpdateStatusResponse (..))
import DeploymentLoader (withCompileMemoryLimit)
import Logging (newLogger)
import Options (Options (..))
import Ledger.Store.Config (defaultLedgerStoreConfig)
import Types

import Control.Concurrent (threadDelay)
import Control.Concurrent.STM (newTVarIO)
import Control.Exception (SomeException, evaluate, finally, try)
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Map.Strict as Map
import Data.Either (isRight)
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text.Encoding
import qualified Codec.Archive.Zip as Zip
import GHC.Conc (disableAllocationLimit)
import Network.HTTP.Client
  ( Manager, Request, RequestBody (..), Response
  , defaultManagerSettings, httpLbs, method, newManager, parseRequest
  , requestBody, requestHeaders, responseBody, responseStatus )
import Network.HTTP.Types.Method (Method)
import Network.HTTP.Types.Status (statusCode)
import Network.Wai.Handler.Warp (testWithApplication)
import TestStoreDir (withStoreDir)

spec :: Spec
spec = describe "the compile memory limit (smucclaw/l4-ide#1131)" do
  it "is lifted when the compile ends: the thread then allocates freely" do
    r <- ( do
             withCompileMemoryLimit 1 (pure ())
             try (evaluate (LBS.length (LBS.fromStrict (Text.Encoding.encodeUtf8 (Text.replicate 50_000_000 "x")))))
         ) `finally` disableAllocationLimit
    (r :: Either SomeException Int64) `shouldSatisfy` isRight

  -- The compile of 'sixtyRules' allocates in this thread about 0.2 MB for each
  -- @export, so the limit has to be above what the compile needs and below
  -- what the compile and the job after it need together.
  --
  -- Measured 2026-12-22 with a calibration version of this spec, which polled
  -- for 60 s. With the limit lifted when the compile ends: rejected at every
  -- limit from 1 MB to 12 MB, applied at 14, 16 and 32 MB. With the limit left
  -- on, as it was before the fix: rejected at 12 MB and 13 MB, because the
  -- compile ran out of it, still "compiling" at 14 MB and 16 MB, because it
  -- ran out in the work after the compile, outside the compile's handler, and
  -- applied from 18 MB. Rules like these with one @export in place of sixty
  -- were applied at each limit tried, 1 MB to 14 MB. This spec used 1 MB when
  -- the rules, with sixty @exports, needed less than that. This test as
  -- written fails without the fix: "still compiling".
  it "does not stop a deploy whose compile fits: at 16 MB, the job is still applied" do
    st <- withService testOpts { maxCompileMemoryMb = 16 } \baseUrl mgr -> do
      r <- deployPost baseUrl mgr "limited" sixtyRules
      statusCode (responseStatus r) `shouldBe` 202
      case Aeson.decode (responseBody r) :: Maybe DeploymentStatusResponse of
        Just d | Just uid <- d.dsUpdateId -> pollJob baseUrl mgr "limited" uid 120
        _ -> pure "no job id in the deploy response"
    st `shouldBe` "applied"

-- | Sixty exported rules, synthetic.
sixtyRules :: Text
sixtyRules = Text.unlines (concatMap fn [1 .. 60 :: Int])
 where
  fn k =
    [ "@export rule number " <> tshow k
    , "GIVEN a IS A NUMBER"
    , "      b IS A NUMBER"
    , "      flag IS A BOOLEAN"
    , "GIVETH A NUMBER"
    , "DECIDE `rule " <> tshow k <> "` IS"
    , "  IF flag AND a GREATER THAN " <> tshow k
    , "    THEN a TIMES b PLUS " <> tshow k
    , "    ELSE IF b GREATER THAN a THEN b MINUS a ELSE a PLUS b TIMES " <> tshow k
    , ""
    ]
  tshow = Text.pack . show

-- | A job's final status, polled every half second for at most @n@ polls;
-- "still compiling" if it has not finished by then.
pollJob :: String -> Manager -> Text -> Text -> Int -> IO Text
pollJob _ _ _ _ 0 = pure "still compiling"
pollJob baseUrl mgr deployId uid n = do
  req <- parseRequest (baseUrl <> "/deployments/" <> Text.unpack deployId <> "/updates/" <> Text.unpack uid)
  resp <- httpLbs req mgr
  case Aeson.decode (responseBody resp) :: Maybe UpdateStatusResponse of
    Just u | u.usStatus /= "compiling" -> pure (u.usStatus <> maybe "" (": " <>) u.usError)
    _ -> threadDelay 500_000 >> pollJob baseUrl mgr deployId uid (n - 1)

testOpts :: Options
testOpts = Options
  { port = 0
  , host = "127.0.0.1"
  , storePath = "/tmp/jl4-service-test-compilelimit"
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
  , maxLadderNodes = 10000
  , checkStore = Nothing
  , checkJson = False
  , ledgerStore = defaultLedgerStoreConfig
  , ledgerMaxEvalMemoryMb = 8192
  , ledgerMcpWrite = False
  }

withService :: Options -> (String -> Manager -> IO a) -> IO a
withService opts act = withStoreDir "compilelimit" \tmpPath -> do
  logger <- newLogger False
  store <- initStore tmpPath
  registry <- newTVarIO Map.empty
  pendingUpd <- newTVarIO Map.empty
  tasksReg <- newTVarIO Map.empty
  slots <- newBatchSlots
  let env = MkAppEnv registry pendingUpd store Nothing logger opts tasksReg slots Nothing
  mgr <- newManager defaultManagerSettings
  testWithApplication (pure $ app env) $ \prt ->
    act ("http://localhost:" <> show prt) mgr

deployPost :: String -> Manager -> Text -> Text -> IO (Response LBS.ByteString)
deployPost baseUrl mgr deployId src = do
  req <- multipartReq "POST" (baseUrl <> "/deployments") [("id", deployId)]
           (createZipBundle [("rules.l4", src)])
  httpLbs req mgr

createZipBundle :: [(FilePath, Text)] -> LBS.ByteString
createZipBundle entries =
  Zip.fromArchive $ foldr addEntry Zip.emptyArchive entries
 where
  addEntry (path, content) archive =
    Zip.addEntryToArchive
      (Zip.toEntry path 0 (LBS.fromStrict $ Text.Encoding.encodeUtf8 content))
      archive

multipartReq :: Method -> String -> [(Text, Text)] -> LBS.ByteString -> IO Request
multipartReq httpMethod url textFields zipBytes = do
  req <- parseRequest url
  let boundary = "----CompileLimitBoundary"
      crlf = "\r\n"
      dd = "--"
      field (k, v) =
        [ dd <> boundary <> crlf
        , "Content-Disposition: form-data; name=\"" <> Text.Encoding.encodeUtf8 k <> "\"" <> crlf <> crlf
        , Text.Encoding.encodeUtf8 v <> crlf
        ]
      filePreamble =
        [ dd <> boundary <> crlf
        , "Content-Disposition: form-data; name=\"sources\"; filename=\"bundle.zip\"" <> crlf
        , "Content-Type: application/zip" <> crlf <> crlf
        ]
      body = LBS.fromChunks (concatMap field textFields)
               <> LBS.fromChunks filePreamble
               <> zipBytes
               <> LBS.fromChunks [crlf, dd <> boundary <> dd <> crlf]
  pure req
    { method = httpMethod
    , requestBody = RequestBodyLBS body
    , requestHeaders = [("Content-Type", "multipart/form-data; boundary=" <> boundary)]
    }
