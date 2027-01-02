{-# LANGUAGE OverloadedStrings #-}
-- | The instance ledger's routes, OPERATIONAL-LOWERING-SPEC WPO3, over
-- HTTP: the dinner protocol of §6 against the sqlite default, with no
-- configuration beyond the store path.
--
-- The service here is built as 'Application.defaultMain' builds it, from
-- the options @--store-path <dir>@ alone, with one difference: the ledger
-- clock is one the test sets, because §6's times (18:00 is 64800 on the
-- dinner fixture's clock) are not the service's own clock, whole seconds
-- since the Unix epoch, and what one unit of a contract's time is, and
-- where its start sits against wall time, is D-O8 and open.
module LedgerRoutesSpec
  ( spec
    -- * For the MCP tool's spec
  , Service (..)
  , LedgerChoice (..)
  , withService
  , withServiceUsing
  , withEnvUsing
  , loadDinnerBundle
  , at
  , request
  , requestWith
  , create
  , propose
  , proposeWith
  , position
  , field
  , texts
  , int
  , str
  , tickRows
  , check
  , bobBuys
  , buy
  , commitsDinner
  , commitsOf
  , dinnersAtHead
  ) where

import Control.Concurrent.MVar (modifyMVar_, readMVar)
import Control.Exception (throwIO)
import Control.Concurrent.STM (newTVarIO)
import Control.Monad (forM_)
import qualified Codec.Archive.Zip as Zip
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Lazy as LBS
import Data.Foldable (for_, toList)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text.Encoding
import qualified Data.Text.IO as Text.IO
import Network.HTTP.Client
import Network.HTTP.Client.MultipartFormData (formDataBody, partBS, partFileRequestBody)
import Network.HTTP.Types (Header, statusCode)
import Network.Wai.Handler.Warp (testWithApplication)
import Options.Applicative (defaultPrefs, execParserPure, getParseResult)
import System.Directory (doesFileExist, getCurrentDirectory)
import System.FilePath (takeDirectory, (</>))
import Test.Hspec

import Application (app)
import qualified BundleStore
import Compiler (compileBundle, computeVersion)
import Ledger (ledgerDeployment, validInstanceId)
import Ledger.Service
import Ledger.Store.Config (OpenedStore (..), ResolvedStore, resolveStoreConfig)
import Ledger.Store.Sql (LedgerStoreError (..))
import Ledger.Store.Sqlite (ledgerFileName)
import Logging (newLogger)
import Options (Options (..), buildOpts)
import TestStoreDir (withStoreDir)
import TestData (takenLibJL4, takenMainAloneJL4, takenLocalAloneJL4)
import IntegrationSpec (withFixedNow)
import Types

import L4.Ledger.Replay (Deployment (..))
import L4.Ledger.Row (Row (..), RowEvent (..))
import L4.Ledger.Store (LedgerStore (..))

spec :: Spec
spec = do
  dinner <- runIO loadDinnerBundle
  describe "the instance ledger's routes (WPO3)" do
    contractSpec dinner
    requestNumberSpec dinner
    protocolSpec dinner
    guardSpec dinner
    restartSpec dinner
    limitSpec dinner
  lateReportSpec
  importedRuleSpec
  refusingGuardSpec
  partyGivenSpec
  readsNormLogSpec
  calendarSpec
  namedDaySpec

----------------------------------------------------------------------------
-- The service
----------------------------------------------------------------------------

-- | The dinner bundle as a deployment uploads it: the brief's
-- @d3-atomic.l4@ and the @properties.l4@ it imports.
loadDinnerBundle :: IO (Map FilePath Text)
loadDinnerBundle = do
  root <- getCurrentDirectory >>= findRoot
  d3 <- Text.IO.readFile (root </> "jl4/examples/explore/brief/d3-atomic.l4")
  props <- Text.IO.readFile (root </> "jl4/examples/explore/brief/properties.l4")
  pure (Map.fromList [("d3-atomic.l4", d3), ("properties.l4", props)])
  where
    findRoot d = do
      found <- doesFileExist (d </> "jl4/examples/explore/brief/d3-atomic.l4")
      if found then pure d
      else if takeDirectory d == d then fail "LedgerRoutesSpec: the repository root (jl4/examples/explore/brief/d3-atomic.l4) was not found above the working directory"
      else findRoot (takeDirectory d)

-- | A service in a store directory: these deployments saved and compiled,
-- the options parsed from @--store-path@ alone, the ledger over the store
-- those options choose, and its clock the given one.
data Service = MkService
  { baseUrl  :: String
  , manager  :: Manager
  , options  :: Options
  , clockRef :: IORef Rational
  }

withService :: FilePath -> IORef Rational -> [(Text, Map FilePath Text)] -> (Service -> IO a) -> IO a
withService = withServiceArgs []

-- | Which ledger the service runs: the one its options choose, none, or
-- one over a store of the test's choosing.
-- Or the one its options choose, with its opened store changed by the test.
data LedgerChoice = DefaultLedger | NoLedger | LedgerAt ResolvedStore | LedgerChanged (OpenedStore -> OpenedStore)

-- | 'withService' with more options than the store path.
withServiceArgs :: [String] -> FilePath -> IORef Rational -> [(Text, Map FilePath Text)] -> (Service -> IO a) -> IO a
withServiceArgs = withServiceUsing DefaultLedger

withServiceUsing :: LedgerChoice -> [String] -> FilePath -> IORef Rational -> [(Text, Map FilePath Text)] -> (Service -> IO a) -> IO a
withServiceUsing choice args dir clockRef deployments act =
  withEnvUsing choice args dir clockRef deployments \ env -> do
    mgr <- newManager defaultManagerSettings {managerResponseTimeout = responseTimeoutMicro 300_000_000}
    testWithApplication (pure (app env)) \ port ->
      act MkService {baseUrl = "http://localhost:" <> show port, manager = mgr, options = env.options, clockRef = clockRef}

-- | The environment that 'withServiceUsing' serves, for a test that needs a hand
-- on the ledger itself.
withEnvUsing :: LedgerChoice -> [String] -> FilePath -> IORef Rational -> [(Text, Map FilePath Text)] -> (AppEnv -> IO a) -> IO a
withEnvUsing choice args dir clockRef deployments act = do
  info <- buildOpts
  opts <- maybe (fail "the options did not parse") pure
    (getParseResult (execParserPure defaultPrefs info (["--store-path", dir] <> args)))
  store <- BundleStore.initStore opts.storePath
  logger <- newLogger False
  states <- traverse (register store logger) deployments
  registry <- newTVarIO (Map.fromList states)
  pendingUpd <- newTVarIO Map.empty
  tasksReg <- newTVarIO Map.empty
  slots <- newBatchSlots
  mLedger <- case choice of
    NoLedger -> pure Nothing
    LedgerAt resolved -> Just <$> newLedgerService opts resolved (readIORef clockRef)
    DefaultLedger -> Just <$> chosen opts
    LedgerChanged change -> do
      ldg <- chosen opts
      withOpenedStore ldg pure >>= either (fail . Text.unpack) \ o -> modifyMVar_ ldg.opened (const (pure (Just (change o))))
      pure (Just ldg)
  r <- act (MkAppEnv registry pendingUpd store Nothing logger opts tasksReg slots mLedger)
  for_ mLedger \ ldg -> readMVar ldg.opened >>= traverse_' (.close)
  pure r
  where
    traverse_' f = maybe (pure ()) f
    chosen opts = do
      resolved <- either (fail . Text.unpack) pure (resolveStoreConfig opts.storePath opts.ledgerStore)
      newLedgerService opts resolved (readIORef clockRef)
    register store logger (did, sources) = do
      -- a deployment already on disk (a restart) keeps its stored version
      existing <- BundleStore.listDeployments store
      if did `elem` existing then pure () else
        BundleStore.saveBundle store did sources BundleStore.StoredMetadata
          { BundleStore.smVersion = computeVersion sources
          , BundleStore.smCreatedAt = "2026-10-26T00:00:00Z"
          , BundleStore.smDescription = Nothing
          , BundleStore.smServiceVersion = Nothing
          , BundleStore.smDeploymentVersion = Just "1.0.0"
          }
      compileBundle logger did sources >>= \ case
        Left err -> fail ("LedgerRoutesSpec: " <> Text.unpack did <> " did not compile: " <> Text.unpack err)
        Right (fns, meta) -> pure (DeploymentId did, DeploymentReady fns meta)

at :: Service -> Rational -> IO a -> IO a
at s t act = writeIORef s.clockRef t >> act

-- | A JSON request, and the status and JSON body of its reply.
request :: Service -> String -> String -> Maybe Aeson.Value -> IO (Int, Aeson.Value)
request s = requestWith s []

-- | 'request' with more headers.
requestWith :: Service -> [Header] -> String -> String -> Maybe Aeson.Value -> IO (Int, Aeson.Value)
requestWith s headers verb path mbody = do
  req0 <- parseRequest (s.baseUrl <> path)
  let req = req0
        { method = Text.Encoding.encodeUtf8 (Text.pack verb)
        , requestBody = maybe mempty (RequestBodyLBS . Aeson.encode) mbody
        , requestHeaders = ("Content-Type", "application/json") : headers
        }
  resp <- httpLbs req s.manager
  pure (statusCode (responseStatus resp), maybe Aeson.Null id (Aeson.decode (responseBody resp)))

create :: Service -> Text -> Text -> IO (Int, Aeson.Value)
create s dep name = request s "POST" ("/deployments/" <> Text.unpack dep <> "/instances") (Just (Aeson.object
  ["instance" Aeson..= name, "contract" Aeson..= ("`the arrangement`" :: Text)]))

propose :: Service -> Text -> Text -> Text -> Text -> IO (Int, Aeson.Value)
propose s dep name key act = proposeWith s dep name [] key act

proposeWith :: Service -> Text -> Text -> [(Aeson.Key, Aeson.Value)] -> Text -> Text -> IO (Int, Aeson.Value)
proposeWith s dep name extra key act = request s "POST" ("/deployments/" <> Text.unpack dep <> "/instances/" <> Text.unpack name <> "/events")
  (Just (Aeson.object ([ "party" Aeson..= ("World" :: Text), "action" Aeson..= act, "idempotencyKey" Aeson..= key ] <> [ k Aeson..= v | (k, v) <- extra ])))

position :: Service -> Text -> Text -> IO (Int, Aeson.Value)
position s dep name = request s "GET" ("/deployments/" <> Text.unpack dep <> "/instances/" <> Text.unpack name <> "/position") Nothing

-- The evening's acts, as the fixture spells them.
check, bobBuys, buy, done :: Text
check = "`Alice checks whether dinner is bought`"
bobBuys = "`ledger records Bob's purchase`"
buy = "`Alice buys dinner` TRUE"
done = "`Alice is done`"

field :: Text -> Aeson.Value -> Maybe Aeson.Value
field k = \ case
  Aeson.Object o -> KeyMap.lookup (Key.fromText k) o
  _ -> Nothing

-- | The tick rows a reply lists: their seq and their time.
tickRows :: Aeson.Value -> [(Maybe Int, Maybe Aeson.Value)]
tickRows v = case field "ticks" v of
  Just (Aeson.Array ts) -> map (\ t -> (int "seq" t, field "at" t)) (toList ts)
  _ -> []

texts :: Text -> Aeson.Value -> [Text]
texts k v = case field k v of
  Just (Aeson.Array xs) -> [ t | Aeson.String t <- toList xs ]
  _ -> []

int :: Text -> Aeson.Value -> Maybe Int
int k v = case field k v of
  Just (Aeson.Number n) -> Just (round n)
  _ -> Nothing

str :: Text -> Aeson.Value -> Maybe Text
str k v = case field k v of
  Just (Aeson.String t) -> Just t
  _ -> Nothing

-- | What a reply says the step committed to the official record, as cells
-- and values; 'Nothing' when the reply has no @commits@ at all.
commitsOf :: Aeson.Value -> Maybe [(Text, Text)]
commitsOf v = case field "commits" v of
  Just (Aeson.Array xs) -> Just [ (c, x) | e <- toList xs, Just c <- [str "cell" e], Just x <- [str "value" e] ]
  _ -> Nothing

commitsDinner :: Aeson.Value -> Bool
commitsDinner v = any (Text.isPrefixOf "COMMIT `dinners bought`") (texts "wrote" v)

dinnersAtHead :: Aeson.Value -> Int
dinnersAtHead v = length (filter (Text.isPrefixOf "COMMIT `dinners bought`") (texts "ledger" v))

-- | The status, and the result and seq of the body.
outcome :: (Int, Aeson.Value) -> (Int, Maybe Text, Maybe Int)
outcome (code, v) = (code, str "result" v, int "seq" v)

-- | A number in a request that is too long to write out in full is refused.
requestNumberSpec :: Map FilePath Text -> Spec
requestNumberSpec dinner = it "refuses a number in a request that is too long to write out in full, and writes nothing" do
  withStoreDir "ledger-long-number" \ store -> do
    clock <- newIORef 64800
    withService store clock [("dinner", dinner)] \ s -> do
      _ <- at s 64800 (create s "dinner" "evening")
      forM_ ["1e999999999", "1e-999999999", "1e1100"] \ n -> do
        (code, _) <- at s 65100 (proposeWith s "dinner" "evening" [("claimedAt", Aeson.Number (read n))] "c1" check)
        (n, code) `shouldBe` (n, 400)
      (_, p) <- position s "dinner" "evening"
      int "head" p `shouldBe` Just 1

----------------------------------------------------------------------------
-- The contract a deployment runs
----------------------------------------------------------------------------

contractSpec :: Map FilePath Text -> Spec
contractSpec dinner = describe "the contract a deployment runs" do
  it "is its one .l4 file no other imports, with the rest as imports by name" do
    case ledgerDeployment "dinner" "1.0.0" dinner of
      Right dep -> do
        Just dep.deploymentSource `shouldBe` Map.lookup "d3-atomic.l4" dinner
        map fst dep.deploymentImports `shouldBe` ["properties"]
        dep.deploymentVersion `shouldBe` "1.0.0"
      Left why -> expectationFailure (Text.unpack why)

  -- #1109: a mixfix keyword may take several inputs in a row, and a call that
  -- starts with a literal (`5 \`lies within\` 1 10`) parses only with the
  -- first parse's retry, which the ledger's reading of imports now makes too.
  it "reads a file whose mixfix calls take their inputs in a row" do
    let src = Text.unlines
          [ "\xA7 `Inputs in a row`"
          , ""
          , "GIVEN x IS A NUMBER, low IS A NUMBER, high IS A NUMBER"
          , "GIVETH A BOOLEAN"
          , "x `lies within` low high MEANS x >= low AND x <= high"
          , ""
          , "#EVAL 5 `lies within` 1 10"
          ]
    case ledgerDeployment "inrow" "1.0.0" (Map.fromList [("rules.l4", src)]) of
      Right dep -> dep.deploymentSource `shouldBe` src
      Left why -> expectationFailure (Text.unpack why)

  it "is refused, naming them, when two files are imported by no other" do
    let two = Map.insert "d3-again.l4" (dinner Map.! "d3-atomic.l4") dinner
    case ledgerDeployment "two" "1.0.0" two of
      Left why -> why `shouldSatisfy` (\ w -> "d3-again.l4" `Text.isInfixOf` w && "d3-atomic.l4" `Text.isInfixOf` w)
      Right _ -> expectationFailure "a bundle with two root files was given a contract"

  it "takes an instance name that is one path segment, and nothing else" do
    validInstanceId "evening-1_b" `shouldBe` Nothing
    forM_ ["", "a.l4", "a/b", "a b", Text.replicate 129 "x"] \ n ->
      (n, validInstanceId n == Nothing) `shouldBe` (n, False)

----------------------------------------------------------------------------
-- §6 over HTTP
----------------------------------------------------------------------------

protocolSpec :: Map FilePath Text -> Spec
protocolSpec dinner = describe "the dinner protocol of §6, over HTTP, against the sqlite default with no configuration beyond the store path" do
  it "Sequence A: four rows, and the fourth row's step blocks the buy; no dinner is committed" do
    withStoreDir "ledger-routes-a" \ dir -> do
      clk <- newIORef 0
      withService dir clk [("dinner", dinner)] \ s -> do
        (code1, r1) <- at s 64800 (create s "dinner" "evening-a")
        (code1, str "result" r1, int "seq" r1, str "store" r1) `shouldBe` (201, Just "appended", Just 1, Just "sqlite")
        -- the opening commits that dinner is unbought, and says so
        commitsOf r1 `shouldBe` Just [("dinner status record", "opened")]
        outcome <$> at s 65100 (propose s "dinner" "evening-a" "a2" check) `shouldReturn` (200, Just "appended", Just 2)
        (_, r3) <- at s 65160 (propose s "dinner" "evening-a" "a3" bobBuys)
        (int "seq" r3, "COMMIT `dinner status record` IS taken" `elem` texts "wrote" r3) `shouldBe` (Just 3, True)
        (code4, r4) <- at s 65220 (propose s "dinner" "evening-a" "a4" buy)
        (code4, int "seq" r4, texts "wrote" r4) `shouldBe`
          (200, Just 4, ["RECORD Alice's `belief` IS taken", "RECORD Alice's `plan` IS stopped"])
        -- "appended" with no error, and nothing committed: a recorded attempt, not a purchase
        (str "result" r4, field "applied" r4, commitsOf r4) `shouldBe` (Just "appended", Just (Aeson.Bool True), Just [])
        (field "row" r4 >>= field "at") `shouldBe` Just (Aeson.Number 65220)
        (codeP, p) <- position s "dinner" "evening-a"
        (codeP, int "head" p, dinnersAtHead p) `shouldBe` (200, Just 4, 0)
      -- the default store: one sqlite file under the store path
      doesFileExist (dir </> ledgerFileName) `shouldReturn` True

  it "Sequence B: the buy is row 3 and commits the dinner, Bob's purchase is row 4, and the evening closes fulfilled with one dinner" do
    withStoreDir "ledger-routes-b" \ dir -> do
      clk <- newIORef 0
      withService dir clk [("dinner", dinner)] \ s -> do
        _ <- at s 64800 (create s "dinner" "evening-b")
        _ <- at s 65100 (propose s "dinner" "evening-b" "b2" check)
        (code3, r3) <- at s 65130 (propose s "dinner" "evening-b" "b3" buy)
        (code3, int "seq" r3, commitsDinner r3) `shouldBe` (200, Just 3, True)
        commitsOf r3 `shouldBe` Just [("dinners bought", "`dinner for two`"), ("open at acceptance", "TRUE")]
        (_, r4) <- at s 65160 (propose s "dinner" "evening-b" "b4" bobBuys)
        (int "seq" r4, commitsDinner r4) `shouldBe` (Just 4, False)
        -- a retry after a lost reply reads done, at the same seq, replaying nothing
        (codeR, rR) <- at s 65170 (propose s "dinner" "evening-b" "b3" buy)
        (codeR, int "seq" rR, field "replayed" rR) `shouldBe` (200, Just 3, Just (Aeson.Bool False))
        -- the step is not replayed, so what it committed is unknown: the field is absent, not []
        field "commits" rR `shouldBe` Nothing
        (_, mid) <- position s "dinner" "evening-b"
        (int "head" mid, dinnersAtHead mid, field "terminal" mid) `shouldBe` (Just 4, 1, Just (Aeson.Bool False))
        -- past closing, an act is preceded by the tick that is due, and the
        -- evening is over
        (_, late) <- at s 75700 (propose s "dinner" "evening-b" "b5" done)
        case field "ticks" late of
          Just (Aeson.Array ts) -> map (\ t -> (int "seq" t, field "at" t)) (toList ts) `shouldBe` [(Just 5, Just (Aeson.Number 75601))]
          other -> expectationFailure ("no ticks: " <> show other)
        int "seq" late `shouldBe` Just 6
        (_, end) <- position s "dinner" "evening-b"
        (field "terminal" end, dinnersAtHead end) `shouldBe` (Just (Aeson.Bool True), 1)

  it "says not-found for an instance the ledger does not hold, and creates none in its place" do
    withStoreDir "ledger-routes-nf" \ dir -> do
      clk <- newIORef 65100
      withService dir clk [("dinner", dinner)] \ s -> do
        outcome <$> propose s "dinner" "nobody" "n1" check `shouldReturn` (404, Just "not found", Nothing)
        fst <$> position s "dinner" "nobody" `shouldReturn` 404
        outcome <$> propose s "dinner" "nobody" "n2" check `shouldReturn` (404, Just "not found", Nothing)
        fst <$> create s "no-such-deployment" "x" `shouldReturn` 404

  it "refuses to create an instance twice, an act that is not the contract's, and a strict proposal whose cell moved" do
    withStoreDir "ledger-routes-refuse" \ dir -> do
      clk <- newIORef 64800
      withService dir clk [("dinner", dinner)] \ s -> do
        fst <$> create s "dinner" "evening" `shouldReturn` 201
        fst <$> create s "dinner" "evening" `shouldReturn` 409
        outcome <$> at s 65100 (propose s "dinner" "evening" "r1" "`Alice sings`") `shouldReturn` (422, Just "refused", Nothing)
        _ <- at s 65100 (propose s "dinner" "evening" "r2" check)
        _ <- at s 65160 (propose s "dinner" "evening" "r3" bobBuys)
        -- Alice decided against head 2; the dinner status record moved since
        (codeC, c) <- at s 65220 (proposeWith s "dinner" "evening"
          [("decidedAgainst", Aeson.Number 2), ("strict", Aeson.Bool True), ("cells", Aeson.toJSON ["dinner status record" :: Text])] "r4" buy)
        (codeC, str "result" c, field "applied" c) `shouldBe` (409, Just "conflict", Just (Aeson.Bool False))
        (_, p) <- position s "dinner" "evening"
        int "head" p `shouldBe` Just 3

  it "writes no tick for a proposal it refuses: an instance at head 2 past its deadline, given an act that is not the contract's, answers 422 and stays at head 2" do
    withStoreDir "ledger-routes-late-refusal" \ dir -> do
      clk <- newIORef 0
      withService dir clk [("dinner", dinner)] \ s -> do
        _ <- at s 64800 (create s "dinner" "evening-late")
        _ <- at s 65100 (propose s "dinner" "evening-late" "l2" check)
        (code, r) <- at s 75700 (propose s "dinner" "evening-late" "l3" "`Alice sings`")
        (code, str "result" r, field "applied" r, int "head" r) `shouldBe` (422, Just "refused", Just (Aeson.Bool False), Just 2)
        field "ticks" r `shouldBe` Just (Aeson.toJSON ([] :: [Int]))
        (_, p) <- position s "dinner" "evening-late"
        (int "head" p, field "terminal" p) `shouldBe` (Just 2, Just (Aeson.Bool False))
        -- the act that is kept writes it
        (_, k) <- at s 75700 (propose s "dinner" "evening-late" "l4" done)
        (tickRows k, int "seq" k) `shouldBe` ([(Just 3, Just (Aeson.Number 75601))], Just 4)

----------------------------------------------------------------------------
-- An act that is reported after it was done (legalese/l4-ide#1631)
----------------------------------------------------------------------------

lateReportSpec :: Spec
lateReportSpec = describe "an act reported after it was done (legalese/l4-ide#1631)" do
  small <- runIO loadSmallContracts
  let -- create an instance with the clock at 0, and send each act at its time
      run s contract acts = do
        (made, _) <- at s 0 (request s "POST" "/deployments/small/instances"
          (Just (Aeson.object ["instance" Aeson..= ("i" :: Text), "contract" Aeson..= (contract :: Text)])))
        made `shouldBe` 201
        mapM (tell s) acts
      tell s (claimed, told, party, action) = at s told (request s "POST" "/deployments/small/instances/i/events"
        (Just (Aeson.object (
          [ "party" Aeson..= (party :: Text), "action" Aeson..= (action :: Text)
          , "idempotencyKey" Aeson..= (party <> action <> Text.pack (show told)) ]
          <> [ "claimedAt" Aeson..= (c :: Int) | Just c <- [claimed] ]))))
      verdictOf (code, v) = (code, field "row" v >>= field "verdict", tickRows v, field "late" v)
      discharging = Aeson.object ["kind" Aeson..= ("discharging" :: Text)]
      advancing = Aeson.object ["kind" Aeson..= ("advancing" :: Text)]
      withSmall = withSmallUsing DefaultLedger []
      withSmallUsing choice args act = withStoreDir "ledger-routes-late" \ dir -> do
        clk <- newIORef 0
        withServiceUsing choice args dir clk [("small", small)] act

  it "is no breach if it was done in time: Ann must buy within 4, buys on 1, and it is reported on 7" do
    withSmall \ s -> do
      [r] <- run s "duty" [(Just 1, 7, "Ann", "buy")]
      verdictOf r `shouldBe` (200, Just discharging, [], Nothing)
      fmap (\ row -> (field "at" row, field "txTime" row, field "claimedAt" row)) (field "row" (snd r))
        `shouldBe` Just (Just (Aeson.Number 1), Just (Aeson.Number 7), Just (Aeson.Number 1))
      (_, p) <- position s "small" "i"
      (field "terminal" p, field "late" p) `shouldBe` (Just (Aeson.Bool True), Nothing)

  it "is a breach if it was one: a ban broken on 1 and reported on 70 leaves the payment owed, and one broken on 0 and reported on 9 is Ann's breach and not Bob's" do
    withSmall \ s -> do
      [r] <- run s "banremedy" [(Just 1, 70, "Ann", "leave")]
      verdictOf r `shouldBe` (200, Just advancing, [], Nothing)
      (_, p) <- position s "small" "i"
      (field "terminal" p, field "nextDeadline" p, field "deadlinePassed" p)
        `shouldBe` (Just (Aeson.Bool False), Just (Aeson.Number 4), Just (Aeson.Bool True))
    withSmall \ s -> do
      [r] <- run s "ban" [(Just 0, 9, "Ann", "leave")]
      verdictOf r `shouldBe` (200, Just (Aeson.object ["kind" Aeson..= ("breaching" :: Text), "party" Aeson..= ("Ann" :: Text)]), [], Nothing)

  it "says so, in the reply and in every position after it, where another row came first: Ann buys on 2, Bob pays on 7, and her purchase is reported on 8" do
    withSmall \ s -> do
      [bob, ann] <- run s "`buy and pay`" [(Nothing, 7, "Bob", "pay 10"), (Just 2, 8, "Ann", "buy")]
      (tickRows (snd bob), field "late" (snd bob)) `shouldBe` ([(Just 2, Just (Aeson.Number 6))], Nothing)
      let times = ["claimedAt" Aeson..= (2 :: Int), "countedAt" Aeson..= (7 :: Int)]
          standings =
            [ "stands" Aeson..= Aeson.object ["standing" Aeson..= ("in breach" :: Text), "parties" Aeson..= ["Ann" :: Text]]
            , "ifCountedWhenClaimed" Aeson..= Aeson.object ["standing" Aeson..= ("fulfilled" :: Text)] ]
          inPosition = Just (Aeson.object (("rows" Aeson..= [Aeson.object (("seq" Aeson..= (4 :: Int)) : times)]) : standings))
      (fst ann, int "seq" (snd ann), field "late" (snd ann)) `shouldBe` (200, Just 4, Just (Aeson.object (times <> standings)))
      (_, p) <- position s "small" "i"
      field "late" p `shouldBe` inPosition
      -- the same report again gives the row again, and the mark is the position's to give
      again <- tell s (Just 2, 8, "Ann", "buy")
      (fst again, int "seq" (snd again), field "late" (snd again)) `shouldBe` (200, Just 4, Nothing)
      -- a later event, in time by itself, has no mark of its own
      bobAgain <- tell s (Nothing, 9, "Bob", "pay 10")
      field "late" (snd bobAgain) `shouldBe` Nothing
      (_, p') <- position s "small" "i"
      field "late" p' `shouldBe` inPosition
      -- an agent reads the same
      (_, listed) <- request s "POST" "/deployments/small/.mcp" (Just (Aeson.object
        [ "jsonrpc" Aeson..= ("2.0" :: Text), "id" Aeson..= (1 :: Int), "method" Aeson..= ("tools/call" :: Text)
        , "params" Aeson..= Aeson.object ["name" Aeson..= ("what-may-I-do-now" :: Text), "arguments" Aeson..= Aeson.object ["instance" Aeson..= ("i" :: Text)]] ]))
      Text.isInfixOf "ifCountedWhenClaimed" (Text.pack (show listed)) `shouldBe` True

  it "keeps the event and says why where the other standing cannot be worked out" do
    withSmall \ s -> do
      [_, r] <- run s "`silent ban`" [(Nothing, 12, "Bob", "pay 10"), (Just 3, 13, "Ann", "leave")]
      (fst r, field "applied" (snd r)) `shouldBe` (200, Just (Aeson.Bool True))
      let other = field "late" (snd r) >>= field "ifCountedWhenClaimed"
      (other >>= str "standing") `shouldBe` Just "not worked out"
      (other >>= str "because") `shouldSatisfy` maybe False ("the text does not say what follows" `Text.isInfixOf`)

  it "says who owes what where the contract is open both ways, as the position says it: late, Ann owes a fee; in time, Bob owes the price" do
    withSmall \ s -> do
      [_, r] <- run s "fee" [(Nothing, 5, "Cat", "leave"), (Just 2, 5, "Ann", "buy")]
      (_, p) <- position s "small" "i"
      let mark = field "late" (snd r)
          owedIn which v = v >>= field which >>= field "owed"
          owes which v = debts (owedIn which v)
          debts = \ case
            Just (Aeson.Array os) -> [ (str "party" o, str "action" o, int "dueBy" o) | o <- toList os ]
            _ -> []
      (mark >>= field "stands" >>= str "standing", mark >>= field "ifCountedWhenClaimed" >>= str "standing") `shouldBe` (Just "open", Just "open")
      owes "stands" mark `shouldBe` [(Just "Ann", Just "pay OF 10", Just 94)]
      owes "ifCountedWhenClaimed" mark `shouldBe` [(Just "Bob", Just "pay OF 100", Just 92)]
      owes "stands" mark `shouldBe` debts (field "position" p >>= field "owed")
      [ owedIn w (field "late" p) | w <- ["stands", "ifCountedWhenClaimed"] ] `shouldBe` [ owedIn w mark | w <- ["stands", "ifCountedWhenClaimed"] ]

  it "gives a claim that lies before the clock's zero as a number" do
    withSmall \ s -> do
      [r] <- run s "duty" [(Just (-5), 1, "Ann", "buy")]
      (field "row" (snd r) >>= field "claimedAt", field "late" (snd r) >>= field "claimedAt")
        `shouldBe` (Just (Aeson.Number (-5)), Just (Aeson.Number (-5)))

  it "says how the contract stands where a limit stops only the other standing" do
    -- the record is written to when this contract begins, so each act that
    -- counts at a time it claims is asked again whether it writes there: nine
    -- replays, against four at most for an event, the position, or the first
    -- half, so one of these limits, each half as much again, lies in between
    let acts = [(Nothing, 10, "Cat", "leave"), (Just 1, 11, "Ann", "buy")] <> [ (Just t, fromIntegral t + 1, "Cat", "leave") | t <- [11 .. 17 :: Int] ]
        under mb = withSmallUsing DefaultLedger ["--ledger-max-eval-memory-mb", show (mb :: Int)] \ s -> do
          (made, _) <- at s 0 (request s "POST" "/deployments/small/instances"
            (Just (Aeson.object ["instance" Aeson..= ("i" :: Text), "contract" Aeson..= ("`fee on the record`" :: Text)])))
          kept <- if made == 201 then mapM (tell s) acts else pure []
          (code, p) <- position s "small" "i"
          let part which = field "late" p >>= field which
          pure ( all ((== 200) . fst) kept && code == 200
               , part "stands" >>= str "standing"
               , part "ifCountedWhenClaimed" >>= str "standing"
               , maybe False ("--ledger-max-eval-memory-mb" `Text.isInfixOf`) (part "ifCountedWhenClaimed" >>= str "because") )
    answers <- mapM under [256, 384, 576, 864, 1296, 1944]
    answers `shouldSatisfy` elem (True, Just "open", Just "not worked out", True)
    -- with room enough, both are there
    under 8192 `shouldReturn` (True, Just "open", Just "open", False)

  it "lists the missed deadlines that went in before the store failed, and the same event goes in after them" do
    refusing <- newIORef True
    let failingOn o = MkOpenedStore {store = failing o.store, backend = o.backend, nonDurable = o.nonDurable, instancesOf = o.instancesOf, close = o.close, inHand = o.inHand}
        failing st = MkLedgerStore {readRows = st.readRows, appendRow = \ k n row -> readIORef refusing >>= \ case
          True | ActEvent _ _ <- row.event -> throwIO (LedgerStoreError "the disk is full")
          _ -> st.appendRow k n row}
    withSmallUsing (LedgerChanged failingOn) [] \ s -> do
      [(code, r)] <- run s "both" [(Nothing, 5, "Bob", "pay 10")]
      (code, field "applied" r, tickRows r) `shouldBe` (503, Just (Aeson.Bool False), [(Just 2, Just (Aeson.Number 4))])
      str "because" r `shouldSatisfy` maybe False ("the disk is full" `Text.isInfixOf`)
      writeIORef refusing False
      (code', r') <- tell s (Nothing, 5, "Bob", "pay 10")
      (code', int "seq" r', tickRows r') `shouldBe` (200, Just 3, [])

  let -- rent that is due in every second, in a file that is as long as asked
      rentFile rules = Map.fromList [("rent.l4", Text.unlines (rentRules <> concatMap charge [1 .. rules :: Int]))]
      rentRules =
        [ "IMPORT prelude", "", "DECLARE Person IS ONE OF Ann, Bob", "DECLARE Act IS ONE OF", "    `pay the rent`", "    `give notice`", ""
        , "GIVETH A DEONTIC Person Act", "`rent` MEANS", "    PARTY Ann MUST `pay the rent` WITHIN 1", "    HENCE `rent`", "    LEST `rent`" ]
      charge i = let n = Text.pack (show i) in
        [ "", "GIVEN `the sum " <> n <> "` IS A NUMBER", "      `the rate " <> n <> "` IS A NUMBER", "      `it applies " <> n <> "` IS A BOOLEAN", "GIVETH A NUMBER"
        , "`charge number " <> n <> "` MEANS", "    IF `it applies " <> n <> "` AND `the sum " <> n <> "` > " <> n
        , "    THEN `the sum " <> n <> "` TIMES `the rate " <> n <> "` PLUS " <> n, "    ELSE `the sum " <> n <> "` MINUS `the rate " <> n <> "`", "" ]
      -- the event of this second, sent again with the same key until it is
      -- kept: every reply but the last is a 503 that lists some new ticks
      untilKept mb rules second = withStoreDir "ledger-routes-many" \ dir -> do
        clk <- newIORef 0
        withServiceArgs ["--ledger-max-eval-memory-mb", show (mb :: Int)] dir clk [("rent", rentFile rules)] \ s -> do
          (made, _) <- at s 0 (request s "POST" "/deployments/rent/instances"
            (Just (Aeson.object ["instance" Aeson..= ("i" :: Text), "contract" Aeson..= ("`rent`" :: Text)])))
          made `shouldBe` 201
          let send n listed
                | n > (40 :: Int) = fail "the event was not kept in 40 tries"
                | otherwise = at s (fromIntegral (second + n)) (request s "POST" "/deployments/rent/instances/i/events" (Just (Aeson.object
                    [ "party" Aeson..= ("Ann" :: Text), "action" Aeson..= ("`pay the rent`" :: Text), "idempotencyKey" Aeson..= ("k" :: Text), "claimedAt" Aeson..= (second :: Int) ]))) >>= \ case
                      (200, r) -> pure (n, listed <> map fst (tickRows r), int "seq" r, field "row" r >>= field "at")
                      (code, r) -> do
                        (code, str "because" r, null (tickRows r)) `shouldSatisfy` \ (c, why, none) ->
                          c == 503 && maybe False ("--ledger-max-eval-memory-mb" `Text.isInfixOf`) why && not none
                        send (n + 1) (listed <> map fst (tickRows r))
          send 1 []
      through (tries, listed, seqNo, countsAt) second = do
        tries `shouldSatisfy` (> 1)
        (listed, seqNo, countsAt) `shouldBe` (map Just [2 .. second], Just (second + 1), Just (Aeson.Number (fromIntegral second)))

  it "goes on from where a limit stopped it: 59 missed deadlines in a file of 262 lines, under 2048 MB" do
    untilKept 2048 25 60 >>= (`through` 60)

  it "goes on from where a limit stopped it: 29 missed deadlines in a file of 1,012 lines, under the limit that is the default" do
    untilKept 8192 100 30 >>= (`through` 30)

-- | The small contracts that the library's own tests run.
loadSmallContracts :: IO (Map FilePath Text)
loadSmallContracts = do
  root <- getCurrentDirectory >>= findRoot
  src <- Text.IO.readFile (root </> path)
  pure (Map.fromList [("late-reports.l4", src)])
  where
    path = "jl4/examples/explore/ledger/late-reports.l4"
    findRoot d = do
      found <- doesFileExist (d </> path)
      if found then pure d
      else if takeDirectory d == d then fail ("LedgerRoutesSpec: the repository root (" <> path <> ") was not found above the working directory")
      else findRoot (takeDirectory d)

----------------------------------------------------------------------------
-- A deployment with instances (R-O5)
----------------------------------------------------------------------------

guardSpec :: Map FilePath Text -> Spec
guardSpec dinner = describe "a deployment the ledger holds instances of" do
  it "refuses a silent DELETE and an ungated POST overwrite, and still takes an identical upload and deletes a deployment with none" do
    withStoreDir "ledger-routes-guard" \ dir -> do
      clk <- newIORef 64800
      withService dir clk [("dinner", dinner), ("dinner-unused", dinner)] \ s -> do
        fst <$> create s "dinner" "evening" `shouldReturn` 201
        (codeD, d) <- request s "DELETE" "/deployments/dinner" Nothing
        codeD `shouldBe` 409
        str "error" d `shouldSatisfy` maybe False ("1 instance of it (evening)" `Text.isInfixOf`)
        fst <$> request s "GET" "/deployments/dinner" Nothing `shouldReturn` 200
        -- the short route deletes through the same handler
        fst <$> request s "DELETE" "/dinner" Nothing `shouldReturn` 409
        (codeP, p) <- upload s "dinner" (Map.insert "d3-atomic.l4" ((dinner Map.! "d3-atomic.l4") <> "\n-- changed\n") dinner)
        codeP `shouldBe` 409
        str "error" p `shouldSatisfy` maybe False ("ungated POST" `Text.isInfixOf`)
        -- the same bytes again is not an overwrite: no job, no refusal
        (codeSame, same) <- upload s "dinner" dinner
        (codeSame, str "status" same) `shouldBe` (202, Just "ready")
        fst <$> request s "DELETE" "/deployments/dinner-unused" Nothing `shouldReturn` 204

  it "deletes a deployment, and creates no ledger file to say it holds no instances, when no instance route was used" do
    withStoreDir "ledger-routes-nofile" \ dir -> do
      clk <- newIORef 64800
      withService dir clk [("dinner", dinner)] \ s ->
        fst <$> request s "DELETE" "/deployments/dinner" Nothing `shouldReturn` 204
      doesFileExist (dir </> ledgerFileName) `shouldReturn` False

----------------------------------------------------------------------------
-- The ledger's own limits
----------------------------------------------------------------------------

limitSpec :: Map FilePath Text -> Spec
limitSpec dinner = describe "the ledger's own allocation limit" do
  -- Under a limit that creating the instance exceeds, the request is stopped,
  -- applies nothing, and the reply names the flag. The limit is 64 MB. It was
  -- 256, the MB a decision gets, because creating a dinner instance allocated
  -- between 1,024 and 1,536 MB on unstable before main's #1189 (stopped at
  -- 1,024, not at 1,536). Since the check of an embedded library is shared by
  -- the requests that import it, creating the instance allocates between 96
  -- and 128 MB (stopped at 96, not at 128), and an append between 192 and
  -- 256 (stopped at 192, not at 256). Measured 2026-12-23 on a 4-core Linux machine, in a fresh
  -- service for each limit, after one request that had checked the libraries.
  -- 64 is a third under what creating needs.
  it "stops a request that allocates more than its limit: under 64 MB, creating a dinner instance is stopped, applies nothing, and says which limit" do
    withStoreDir "ledger-routes-limit" \ dir -> do
      clk <- newIORef 64800
      withServiceArgs ["--ledger-max-eval-memory-mb", "64"] dir clk [("dinner", dinner)] \ s -> do
        (code, r) <- create s "dinner" "evening"
        (code, field "applied" r) `shouldBe` (503, Just (Aeson.Bool False))
        str "because" r `shouldSatisfy` maybe False ("--ledger-max-eval-memory-mb" `Text.isInfixOf`)
        -- nothing was created, or, had the limit fallen after the row, the
        -- position is stopped by the same limit
        (codeP, _) <- position s "dinner" "evening"
        codeP `shouldSatisfy` (`elem` [404, 503])

  -- under 4 MB not even the rows are replayed, so there is no missed deadline
  -- to write, and another try would get no further
  it "says that another try is of no use where not even one missed deadline fits, and takes the event once the limit is raised" do
    withStoreDir "ledger-routes-no-room" \ dir -> do
      clk <- newIORef 0
      let rent = Map.fromList [("rent.l4", Text.unlines
            [ "IMPORT prelude", "", "DECLARE Person IS ONE OF Ann, Bob", "DECLARE Act IS ONE OF pay, leave", ""
            , "GIVETH A DEONTIC Person Act", "`rent` MEANS", "    PARTY Ann MUST pay WITHIN 1", "    HENCE `rent`", "    LEST `rent`" ])]
          under mb = withServiceArgs ["--ledger-max-eval-memory-mb", show (mb :: Int)] dir clk [("rent", rent)]
          post s path = request s "POST" ("/deployments/rent/instances" <> path) . Just . Aeson.object
          leave s = at s 5 (post s "/i/events" ["party" Aeson..= ("Bob" :: Text), "action" Aeson..= ("leave" :: Text), "idempotencyKey" Aeson..= ("k" :: Text)])
      under 8192 \ s -> fst <$> at s 0 (post s "" ["instance" Aeson..= ("i" :: Text), "contract" Aeson..= ("`rent`" :: Text)]) `shouldReturn` 201
      under 4 \ s -> do
        (code, r) <- leave s
        (code, field "applied" r, field "retry" r, tickRows r) `shouldBe` (503, Just (Aeson.Bool False), Nothing, [])
        str "because" r `shouldSatisfy` maybe False ("nothing was written. Another try gets no further under this limit" `Text.isInfixOf`)
      -- the first tick is the second row, so the try before had written none
      under 8192 \ s -> do
        (code, r) <- leave s
        (code, map fst (tickRows r), int "seq" r) `shouldBe` (200, map Just [2 .. 5], Just 6)

-- | POST /deployments with this id and these files, as a zip.
upload :: Service -> Text -> Map FilePath Text -> IO (Int, Aeson.Value)
upload s did files = do
  let archive = foldr Zip.addEntryToArchive Zip.emptyArchive
        [ Zip.toEntry p 0 (LBS.fromStrict (Text.Encoding.encodeUtf8 src)) | (p, src) <- Map.toList files ]
  req0 <- parseRequest (s.baseUrl <> "/deployments")
  req <- formDataBody
    [ partBS "id" (Text.Encoding.encodeUtf8 did)
    , partFileRequestBody "sources" "bundle.zip" (RequestBodyLBS (Zip.fromArchive archive)) ]
    req0 {method = "POST"}
  resp <- httpLbs req s.manager
  pure (statusCode (responseStatus resp), maybe Aeson.Null id (Aeson.decode (responseBody resp)))

----------------------------------------------------------------------------
-- Restart (§8)
----------------------------------------------------------------------------

restartSpec :: Map FilePath Text -> Spec
restartSpec dinner = describe "a restart, with the sqlite default" do
  it "reloads every instance with the deployments; an unknown instance is still not-found" do
    withStoreDir "ledger-routes-restart" \ dir -> do
      clk <- newIORef 64800
      withService dir clk [("dinner", dinner)] \ s -> do
        _ <- create s "dinner" "kept"
        for_ [(65100, "k2", check), (65160, "k3", bobBuys)] \ (t, k, a) -> at s t (propose s "dinner" "kept" k a)
      withService dir clk [("dinner", dinner)] \ s -> do
        (_, p) <- at s 65200 (position s "dinner" "kept")
        int "head" p `shouldBe` Just 3
        outcome <$> at s 65220 (propose s "dinner" "kept" "k4" buy) `shouldReturn` (200, Just "appended", Just 4)
        outcome <$> at s 65230 (propose s "dinner" "kept" "k3" bobBuys) `shouldReturn` (200, Just "appended", Just 3)
        fst <$> position s "dinner" "forgotten" `shouldReturn` 404

----------------------------------------------------------------------------
-- An imported rule that reads a ledger (smucclaw/l4-ide#1116)
----------------------------------------------------------------------------

-- | The issue's contract, as an instance. The deployment that imports `taken
-- now` and the deployment that has the same rules written in its one file are
-- asked the same four things, and must answer them alike: create the instance,
-- propose @go skip@, read the position, then propose @buy@, which `taken` passes
-- over (the step commits nothing, where a @buy@ that took would commit
-- @taken@ a second time).
--
-- A guard, not a repair: the unfixed service answers these alike too, under the
-- clock free and under the clock pinned (measured 2026-11-26), and so does the
-- fixed one. It does not show whether the replays of one call share the
-- imports' environment, and this sequence is not one that could. A call
-- builds its own environment of the imports ('L4.Ledger.Replay.check'), so no
-- call meets what an earlier one worked out; the rows and then the rows with
-- the act are replayed on one environment, and each of them reads `taken now` at
-- the ledger the rows left (read from "L4.Ledger.Replay", not measured), so what
-- the first replay worked out is what the second would. A contract whose rows
-- read an imported rule at a ledger that the act then changes would be needed,
-- and none is written here.
importedRuleSpec :: Spec
importedRuleSpec = describe "an instance of a contract that reads an imported rule that reads a ledger (smucclaw/l4-ide#1116)" do
  let ask name sources = withStoreDir ("ledger-routes-imported-" <> name) \ dir -> do
        clk <- newIORef 0
        withService dir clk [(Text.pack name, Map.fromList sources)] \ s -> do
          let dep = Text.pack name
              path = "/deployments/" <> name <> "/instances"
              propose' k act = request s "POST" (path <> "/i1/events") (Just (Aeson.object
                [ "party" Aeson..= ("Bob" :: Text), "action" Aeson..= (act :: Text), "idempotencyKey" Aeson..= (k :: Text) ]))
          created <- at s 0 (request s "POST" path (Just (Aeson.object ["instance" Aeson..= ("i1" :: Text), "contract" Aeson..= ("`start`" :: Text)])))
          skipped <- at s 1 (propose' "k1" "go skip")
          mid <- position s dep "i1"
          bought <- at s 2 (propose' "k2" "buy")
          end <- position s dep "i1"
          pure (map (\ (c, v) -> (c, summary v)) [created, skipped, mid, bought, end])
      summary v = [ (k, field k v) | k <- ["result", "applied", "head", "seq", "wrote", "ledger", "commits", "terminal", "because"] ]
      clocks = [("the clock free", Nothing), ("the clock pinned", Just "2025-01-31T15:45:30Z")]
  for_ clocks \ (clockName, clock) ->
    it ("answers as the same rules written in the contract's file do, " <> clockName) do
      withFixedNow clock do
        imported <- ask "imported" [("closed.l4", takenMainAloneJL4), ("taken.l4", takenLibJL4)]
        local <- ask "local" [("closed.l4", takenLocalAloneJL4)]
        imported `shouldBe` local

----------------------------------------------------------------------------
-- A rule that refuses, met by the ledger
----------------------------------------------------------------------------

-- | The ledger appends an act to an instance, and answers whether it did. A
-- contract whose act has a guard that reaches a @REFUSE@ gives the ledger no
-- verdict to record, so it appends nothing and says so, loudly: 503, @unknown@,
-- @applied@ false, as for any act the evaluator cannot decide. That is a write
-- that did not happen, and not an answer to a question put to the rules, so a
-- refusal is not answered with a 200 here, as it is by @/evaluation@ (ruled
-- 2026-11-02, on #762): a client that reads the status alone would take a 200
-- for an act that was appended.
refusingGuardSpec :: Spec
refusingGuardSpec = describe "an act whose guard reaches a REFUSE" do
  let contract = Text.unlines
        [ "DECLARE Actor IS ONE OF Bob"
        , "DECLARE Act IS ONE OF go"
        , ""
        , "GIVETH A BOOLEAN"
        , "`the price check` MEANS REFUSE \"the price is not modelled\""
        , ""
        , "GIVETH A DEONTIC Actor Act"
        , "`start` MEANS"
        , "    PARTY Bob"
        , "    MAY go PROVIDED `the price check`"
        , "    WITHIN 10"
        , "    HENCE FULFILLED"
        , "    LEST FULFILLED"
        ]
  it "is not appended, and the ledger says it could not decide: 503, unknown, not applied" do
    withStoreDir "ledger-routes-refusing-guard" \ dir -> do
      clk <- newIORef 0
      withService dir clk [("guarded", Map.fromList [("guarded.l4", contract)])] \ s -> do
        created <- at s 0 (request s "POST" "/deployments/guarded/instances"
          (Just (Aeson.object ["instance" Aeson..= ("i1" :: Text), "contract" Aeson..= ("`start`" :: Text)])))
        fst created `shouldBe` 201
        (code, r) <- at s 1 (request s "POST" "/deployments/guarded/instances/i1/events"
          (Just (Aeson.object ["party" Aeson..= ("Bob" :: Text), "action" Aeson..= ("go" :: Text), "idempotencyKey" Aeson..= ("k1" :: Text)])))
        (code, str "result" r, field "applied" r) `shouldBe` (503, Just "unknown", Just (Aeson.Bool False))
        -- `unknown` is also what an error or a timeout in the replay is called, so
        -- it is the refusal's text in `because` that says the REFUSE was met: its
        -- reason is not the name of the rule that holds it
        str "because" r `shouldSatisfy` maybe False ("the price is not modelled" `Text.isInfixOf`)
        str "because" r `shouldSatisfy` maybe False ("The model refuses to answer" `Text.isInfixOf`)
        -- and the instance is where it was: only the opening is on it
        (_, p) <- position s "guarded" "i1"
        int "head" p `shouldBe` Just 1

----------------------------------------------------------------------------
-- A party that reads a section GIVEN (legalese/l4-ide#1255)
----------------------------------------------------------------------------

-- | The position of an instance whose contract has a party that is a call on a section @GIVEN@, written in place or through a rule, in a file with no @WITH@ for it and in one that has one (legalese/l4-ide#1255).
-- After the first act, the awaited payment is the party's.
-- The @GIVEN@ had a @TYPICALLY@ default, which is removed, so a run can no longer take a default for it where no @WITH@ names it.
--
-- Measured 2026-12-27 on the branch that removed @TYPICALLY@, in process, the position after the ask:
--
-- * no @WITH@, in place or through a rule: the payment is not offered and not passed over; it is untried, and the reason is that the evaluator needed the value of the @GIVEN@, an assumed term.
-- * a @WITH@ in the file: untried with the reason that the party reads the @GIVEN@, which a @WITH@ can supply.
--
-- Measured 2026-12-23 on @unstable@ with the default (before the removal), the first case was different.
-- In place, the payment was offered (under @discharging@), a run having taken the default.
-- Through a rule it was untried with the evaluator's internal error as the reason.
-- Before that change, a @WITH@ in the file passed the payment over as "not this party's to do", which a run contradicts.
partyGivenSpec :: Spec
partyGivenSpec = describe "an instance whose party reads a section GIVEN (legalese/l4-ide#1255)" do
  let bundle extra = Map.fromList [("party.l4", Text.unlines (
        [ "IMPORT prelude"
        , "DECLARE Actor IS ONE OF Alice, Bob"
        , "DECLARE Act IS ONE OF ask, pay"
        , "GIVEN p IS AN Actor"
        , "GIVETH AN Actor"
        , "other p MEANS IF p EQUALS Alice THEN Bob ELSE Alice"
        , "§ `Terms`"
        , "    GIVEN `the payer` IS AN Actor"
        , "GIVETH AN Actor"
        , "`the other payer` MEANS other `the payer`"
        , "GIVETH A DEONTIC Actor Act"
        , "`in place` MEANS"
        , "    PARTY Alice MUST ask WITHIN 5"
        , "    HENCE PARTY (other `the payer`) MUST pay WITHIN 5"
        , "GIVETH A DEONTIC Actor Act"
        , "`through a rule` MEANS"
        , "    PARTY Alice MUST ask WITHIN 5"
        , "    HENCE PARTY `the other payer` MUST pay WITHIN 5"
        , "@export default"
        , "GIVETH A BOOLEAN"
        , "`always` MEANS TRUE"
        ] <> extra))]
      supplied = [ "GIVETH A DEONTIC Actor Act", "`supplied` MEANS `in place` WITH `the payer` IS other Alice" ]
      afterAsk name extra contract = withStoreDir ("ledger-routes-party-" <> name) \ dir -> do
        clk <- newIORef 0
        withService dir clk [(Text.pack name, bundle extra)] \ s -> do
          let dep = Text.pack name
          created <- at s 0 (request s "POST" ("/deployments/" <> name <> "/instances") (Just (Aeson.object
            ["instance" Aeson..= ("i1" :: Text), "contract" Aeson..= (contract :: Text)])))
          asked <- at s 1 (request s "POST" ("/deployments/" <> name <> "/instances/i1/events") (Just (Aeson.object
            [ "party" Aeson..= ("Alice" :: Text), "action" Aeson..= ("ask" :: Text), "idempotencyKey" Aeson..= ("k1" :: Text) ])))
          (code, pos) <- position s dep "i1"
          pure (fst created, fst asked, code, pos)
      listIn k v = case field "position" v >>= field k of
        Just (Aeson.Array xs) -> toList xs
        _ -> []
      whys v = [ t | u <- listIn "untried" v, Just t <- [str "why" u] ]
      assumedPayer w = "needed to know the value of\n  `the payer`\nbut it is an assumed term." `Text.isInfixOf` w
  it "does not offer the payment of a party that is a call on a GIVEN with no WITH, and does not pass it over: it is untried, with the GIVEN an assumed term" do
    (c, a, p, pos) <- afterAsk "in-place" [] "`in place`"
    (c, a, p) `shouldBe` (201, 200, 200)
    listIn "discharging" pos `shouldBe` []
    listIn "passedOver" pos `shouldBe` []
    whys pos `shouldSatisfy` (\ws -> not (null ws) && all assumedPayer ws)
  it "does not offer the payment of a party that names a rule that reads the GIVEN, and does not pass it over" do
    (c, a, p, pos) <- afterAsk "through-rule" [] "`through a rule`"
    (c, a, p) `shouldBe` (201, 200, 200)
    listIn "discharging" pos `shouldBe` []
    listIn "passedOver" pos `shouldBe` []
    whys pos `shouldSatisfy` (\ws -> not (null ws) && all assumedPayer ws)
  it "does not pass the payment over as not the party's to do where a WITH supplies the GIVEN: it is untried, with the reason" do
    (c, a, p, pos) <- afterAsk "supplied" supplied "`supplied`"
    (c, a, p) `shouldBe` (201, 200, 200)
    listIn "discharging" pos `shouldBe` []
    listIn "passedOver" pos `shouldBe` []
    whys pos `shouldSatisfy` any ("the party reads `the payer`, a section GIVEN, which a WITH can supply" `Text.isInfixOf`)

-- | A contract that reads the norm log has no instance: the ledger decides each act
-- by a replay that cannot answer a read, and recorded an act the contract took as
-- passed over (probed 2026-12-27, found with the review of legalese/l4-ide#893).
readsNormLogSpec :: Spec
readsNormLogSpec = describe "an instance of a contract that reads the norm log" do
  let bundle guard = Map.fromList [("reading.l4", Text.unlines
        [ "DECLARE Party IS ONE OF Customer, Provider"
        , "DECLARE Act IS ONE OF deliver, terminate"
        , "GIVETH A DEONTIC Party Act"
        , "`no ending` MEANS"
        , "  (PARTY Customer MAY terminate PROVIDED " <> guard <> " WITHIN 100) RAND (PARTY Provider MUST deliver WITHIN 3)"
        ])]
      createIn name guard = withStoreDir ("ledger-routes-reads-" <> name) \ dir -> do
        clk <- newIORef 0
        withService dir clk [(Text.pack name, bundle guard)] \ s ->
          request s "POST" ("/deployments/" <> name <> "/instances")
            (Just (Aeson.object ["instance" Aeson..= ("i1" :: Text), "contract" Aeson..= ("`no ending`" :: Text)]))
  it "is refused by name when the instance is created, and the same contract without the read is not" do
    (code, body) <- createIn "reading" "EVER FAILED (PARTY Provider MUST deliver)"
    code `shouldBe` 422
    str "result" body `shouldBe` Just "refused"
    maybe "" id (str "because" body) `shouldSatisfy` Text.isInfixOf "reads the norm log"
    (code', body') <- createIn "twin" "TRUE"
    code' `shouldBe` 201
    str "result" body' `shouldBe` Just "appended"

-- | A contract that counts by the calendar has no instance: the ledger's clock
-- counts seconds from a number, so the contract would stop at that part and take no
-- more events (legalese/l4-ide#1639). Which contracts those are is tested with the
-- ledger itself, in jl4-core's LedgerSpec.
calendarSpec :: Spec
calendarSpec = describe "an instance of a contract with a period in months" do
  it "is refused by name when the instance is created, and another contract of the same file is not" do
    let bundle = Map.fromList [("loan.l4", Text.unlines
          [ "IMPORT periods"
          , "DECLARE Person IS ONE OF Alice, Bank"
          , "DECLARE Act IS ONE OF pay, lend"
          , "GIVETH A DEONTIC Person Act"
          , "monthly MEANS PARTY Alice MUST pay WITHIN 1000 HENCE PARTY Bank MUST lend WITHIN 2 months"
          , "GIVETH A DEONTIC Person Act"
          , "`in seconds` MEANS PARTY Alice MUST pay WITHIN 1000"
          ])]
    withStoreDir "ledger-routes-calendar" \ dir -> do
      clk <- newIORef 1798817832
      withService dir clk [("loan", bundle)] \ s -> do
        let new i c = request s "POST" "/deployments/loan/instances"
              (Just (Aeson.object ["instance" Aeson..= (i :: Text), "contract" Aeson..= (c :: Text)]))
        (code, body) <- new "i1" "monthly"
        code `shouldBe` 422
        str "result" body `shouldBe` Just "refused"
        maybe "" id (str "because" body) `shouldSatisfy` Text.isInfixOf "`monthly` (line 5) says WITHIN 2 months"
        (code', _) <- request s "GET" "/deployments/loan/instances/i1/position" Nothing
        code' `shouldBe` 404
        (code'', body'') <- new "i2" "`in seconds`"
        code'' `shouldBe` 201
        str "result" body'' `shouldBe` Just "appended"

-- | A contract with a limit that names a day has no instance either: on the ledger's
-- clock a duty due BEFORE a day in 2090 was in breach at its first event.
namedDaySpec :: Spec
namedDaySpec = describe "an instance of a contract with a limit that names a day" do
  it "is refused by name when the instance is created" do
    let bundle = Map.fromList [("sale.l4", Text.unlines
          [ "IMPORT periods"
          , "DECLARE Person IS ONE OF Alice, Bank"
          , "DECLARE Act IS ONE OF pay, lend"
          , "GIVETH A DEONTIC Person Act"
          , "`due before` MEANS PARTY Alice MUST pay BEFORE (YMD 2090 6 1)"
          ])]
    withStoreDir "ledger-routes-named-day" \ dir -> do
      clk <- newIORef 1798817832
      withService dir clk [("sale", bundle)] \ s -> do
        (code, body) <- request s "POST" "/deployments/sale/instances"
          (Just (Aeson.object ["instance" Aeson..= ("i1" :: Text), "contract" Aeson..= ("`due before`" :: Text)]))
        code `shouldBe` 422
        str "result" body `shouldBe` Just "refused"
        maybe "" id (str "because" body) `shouldSatisfy` Text.isInfixOf "`due before` (line 5) says BEFORE (YMD 2090 6 1), which names a day"
