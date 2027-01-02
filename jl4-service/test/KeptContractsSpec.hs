{-# LANGUAGE OverloadedStrings #-}
-- | New rules for a deployment whose contracts are kept (legalese/l4-ide#1632,
-- OPERATIONAL-LOWERING-SPEC D-O9): a @PUT@ that differs in any rule file is
-- refused, unless the caller insists.
module KeptContractsSpec (spec) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (wait, withAsync)
import Control.Concurrent.MVar (modifyMVar_, putMVar, takeMVar)
import qualified Codec.Archive.Zip as Zip
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as LBS
import Data.Foldable (for_)
import Data.IORef (atomicModifyIORef', newIORef)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text.Encoding
import Network.HTTP.Client
import Network.HTTP.Client.MultipartFormData (formDataBody, partBS, partFileRequestBody)
import Network.HTTP.Types (Header, statusCode)
import Network.Wai.Handler.Warp (testWithApplication)
import System.Directory (createDirectoryIfMissing, createFileLink, removeFile)
import System.FilePath ((</>))
import Test.Hspec

import Application (app)
import qualified BundleStore
import BundleStore (StoredMetadata (..))
import Compiler (computeVersion)
import ControlPlane (UpdateStatusResponse (..))
import Ledger.Kept
import Ledger.Service (LedgerService (..))
import Ledger.Store.Config (OpenedStore (..))
import Ledger.Store.Sqlite (ledgerFileName)
import LedgerRoutesSpec hiding (spec)
import TestStoreDir (withStoreDir)
import Types

import L4.Ledger.Store (LedgerStore (..))

----------------------------------------------------------------------------
-- The rules
----------------------------------------------------------------------------

type Bundle = Map FilePath Text

-- | A sale at this price, which stands in a file of its own.
sale :: Text -> Bundle
sale price = Map.fromList
  [ ("sale.l4", Text.unlines
      [ "IMPORT terms"
      , "DECLARE Person IS ONE OF Seller, Buyer"
      , "DECLARE Act IS ONE OF"
      , "    deliver"
      , "    cancel"
      , "    pay HAS amount IS A NUMBER"
      , "GIVETH A DEONTIC Person Act"
      , "`the sale` MEANS"
      , "    PARTY Seller MUST deliver WITHIN 1000"
      , "    HENCE PARTY Buyer MUST pay amount PROVIDED amount >= price WITHIN 1000" ])
  , ("terms.l4", Text.unlines ["GIVETH A NUMBER", "price MEANS " <> price]) ]

-- | The sale with these lines at the end of its first file.
saleAnd :: [Text] -> Bundle
saleAnd ls = Map.adjust (<> Text.unlines ls) "sale.l4" (sale "100")

----------------------------------------------------------------------------
-- The service
----------------------------------------------------------------------------

-- | A service with the deployment @sale@, and these contracts of it: @new@,
-- where nothing has happened, and @paid@, which is fulfilled.
withSale :: String -> [Text] -> (FilePath -> Service -> IO a) -> IO a
withSale name contracts act = withStoreDir ("kept-" <> name) \ dir -> do
  clk <- newIORef 1000
  withService dir clk [("sale", sale "100")] \ s -> do
    for_ contracts \ i -> fst <$> make s i `shouldReturn` 201
    for_ (filter (== "paid") contracts) \ i -> do
      deliveredAndPaid s "sale" i
      ended s i `shouldReturn` Just True
    act dir s

make :: Service -> Text -> IO (Int, Aeson.Value)
make s = makeOf s "sale"

makeOf :: Service -> String -> Text -> IO (Int, Aeson.Value)
makeOf s deployment i = request s "POST" ("/deployments/" <> deployment <> "/instances")
  (Just (Aeson.object ["instance" Aeson..= i, "contract" Aeson..= ("`the sale`" :: Text)]))

-- | The goods are delivered and 100 is paid; both are events of the contract.
deliveredAndPaid :: Service -> String -> Text -> IO ()
deliveredAndPaid s deployment i =
  for_ [("Seller", "deliver"), ("Buyer", "pay 100")] \ (who, what) ->
    fst <$> request s "POST" ("/deployments/" <> deployment <> "/instances/" <> Text.unpack i <> "/events")
      (Just (Aeson.object ["party" Aeson..= (who :: Text), "action" Aeson..= what, "idempotencyKey" Aeson..= (who <> what)])) `shouldReturn` 200

-- | Is the contract at its end? 'Nothing' when it has no position.
ended :: Service -> Text -> IO (Maybe Bool)
ended s = endedOf s "sale"

endedOf :: Service -> Text -> Text -> IO (Maybe Bool)
endedOf s deployment i = position s deployment i >>= \ case
  (200, p) | Just (Aeson.Bool b) <- field "terminal" p -> pure (Just b)
  _ -> pure Nothing

-- | An upload with these further fields: the status and body of the answer.
upload :: Service -> String -> String -> [Header] -> [(Text, Text)] -> Bundle -> IO (Int, Aeson.Value)
upload s verb path headers fields files = do
  req0 <- parseRequest (s.baseUrl <> path)
  let verbatim = Text.Encoding.encodeUtf8 (Text.pack verb)
  req <- formDataBody
    ( partFileRequestBody "sources" "bundle.zip" (RequestBodyLBS (zipped files))
      : [ partBS k (Text.Encoding.encodeUtf8 v) | (k, v) <- fields ] ) req0
  resp <- httpLbs req {method = verbatim, requestHeaders = headers <> requestHeaders req} s.manager
  pure (statusCode (responseStatus resp), maybe Aeson.Null id (Aeson.decode (responseBody resp)))
 where
  zipped bundle = Zip.fromArchive (foldr Zip.addEntryToArchive Zip.emptyArchive
    [ Zip.toEntry p 0 (LBS.fromStrict (Text.Encoding.encodeUtf8 src)) | (p, src) <- Map.toList bundle ])

put :: Service -> Bundle -> IO (Int, Aeson.Value)
put s = upload s "PUT" "/deployments/sale" [] []

-- | The last answer of the job that an upload was given.
jobEnd :: Service -> (Int, Aeson.Value) -> IO UpdateStatusResponse
jobEnd s (code, accepted) = do
  code `shouldBe` 202
  job <- maybe (fail "no updateId") pure (str "updateId" accepted)
  deployment <- maybe (fail "no id") pure (str "id" accepted)
  go (Text.unpack deployment <> "/updates/" <> Text.unpack job) (1200 :: Int)
 where
  go _ 0 = fail "the job did not end"
  go job n = do
    (_, v) <- request s "GET" ("/deployments/" <> job) Nothing
    if str "status" v == Just "compiling" then threadDelay 100_000 >> go job (n - 1) else
      case Aeson.fromJSON v of
        Aeson.Success u -> pure u
        Aeson.Error e   -> fail e

stored :: FilePath -> IO Bundle
stored dir = do
  store <- BundleStore.initStore dir
  fst <$> BundleStore.loadBundle store "sale"

says :: [Text] -> Maybe Text -> Bool
says parts = maybe False (\ t -> all (`Text.isInfixOf` t) parts)

-- | The fields of a report on these contracts and these files.
report :: [Text] -> [FileDifference] -> Maybe Aeson.Value
report names ds = Just (reportFields True MkKeptReport {contracts = Right names, files = Right ds})

spec :: Spec
spec = describe "new rules while contracts are kept (legalese/l4-ide#1632)" do
  describe "are refused, and the old ones stay live," do
    let changedAt line new = [MkFileDifference "sale.l4" (Changed line [] new)]
    for_
      [ ( "with another price", sale "200", [MkFileDifference "terms.l4" (Changed 2 ["price MEANS 100"] ["price MEANS 200"])])
      , ( "with a second name for a definition", saleAnd more, changedAt 11 more)
      , ( "with a comment more", saleAnd ["-- a comment"], changedAt 11 ["-- a comment"])
      , ( "with a file added, which nothing imports", Map.insert "more.l4" "more MEANS 1\n" (sale "100"), [MkFileDifference "more.l4" Added])
      , ( "with a file removed", Map.fromList [("sale.l4", Text.replace "IMPORT terms" "GIVETH A NUMBER\nprice MEANS 100" (sale "100" Map.! "sale.l4"))]
        , [MkFileDifference "sale.l4" (Changed 1 ["IMPORT terms"] ["GIVETH A NUMBER", "price MEANS 100"]), MkFileDifference "terms.l4" Removed])
      ] \ (name, rules, expected) ->
        it name do
          withSale "refused" ["new", "paid"] \ dir s -> do
            live <- snd <$> request s "GET" "/deployments/sale" Nothing
            (code, no) <- put s rules
            (code, field "keptContracts" no) `shouldBe` (409, report ["new", "paid"] expected)
            str "error" no `shouldSatisfy` says
              [ "keeps 2 contracts", "Nothing has been saved", "has not been worked out" ]
            -- the ordinary way first, and insisting after it, with its cost
            Text.breakOn "under another name" <$> str "error" no `shouldSatisfy` \ case
              Just (first, second) -> not ("applyToKeptContracts" `Text.isInfixOf` first)
                && says ["applyToKeptContracts=true with them: 2 contracts (new, paid) are then read under them, the past too"] (Just second)
              Nothing -> False
            str "error" no `shouldSatisfy` says [ Text.pack d.file | d <- expected ]
            snd <$> request s "GET" "/deployments/sale" Nothing `shouldReturn` live
            stored dir `shouldReturn` sale "100"
            ended s "paid" `shouldReturn` Just True

    it "when the only contract is at its end" do
      withSale "finished" ["paid"] \ _ s -> do
        (code, no) <- put s (sale "200")
        code `shouldBe` 409
        str "error" no `shouldSatisfy` says
          ["keeps 1 contract,", "terms.l4 is changed, first at line 2:", "old \"price MEANS 100\"", "new \"price MEANS 200\""]

    it "when a stored file cannot be read" do
      withSale "unreadable" ["new"] \ dir s -> do
        let terms = dir </> "sale" </> "sources" </> "terms.l4"
        removeFile terms
        createFileLink (dir </> "nowhere") terms
        (code, no) <- put s (sale "100")
        code `shouldBe` 409
        str "error" no `shouldSatisfy` says ["keeps 1 contract,", "may change its rules", "the stored files could not be read: ", "terms.l4"]
        str "error" no `shouldSatisfy` maybe False (not . Text.isInfixOf "CallStack")
        -- and the file is not named to a caller that may not see the files
        (_, hidden) <- upload s "PUT" "/sale" [("X-Include-Files", "false")] [] (sale "100")
        str "error" hidden `shouldSatisfy` says ["the stored files could not be read."]
        str "error" hidden `shouldSatisfy` maybe False (not . Text.isInfixOf "terms.l4")
        -- and insisting repairs it
        yes <- jobEnd s =<< upload s "PUT" "/deployments/sale" [] [("applyToKeptContracts", "true")] (sale "100")
        yes.usStatus `shouldBe` "applied"
        stored dir `shouldReturn` sale "100"

    it "when the store cannot say which contracts it has: a 503" do
      withStoreDir "kept-broken" \ dir -> do
        clk <- newIORef 1000
        createDirectoryIfMissing True dir
        writeFile (dir </> ledgerFileName) (concat (replicate 200 "this is no database. "))
        withService dir clk [("sale", sale "100")] \ s -> do
          (code, no) <- put s (sale "200")
          (code, field "held" =<< field "keptContracts" no) `shouldBe` (503, Just Aeson.Null)
          str "error" no `shouldSatisfy` says ["may keep contracts", "which contracts are kept"]
          str "error" no `shouldSatisfy` maybe False (not . Text.isInfixOf "CallStack")
          -- the same rules change nothing, whatever it holds
          same <- jobEnd s =<< put s (sale "100")
          same.usStatus `shouldBe` "applied"

    it "for a contract that was made while the update compiled, by PUT or by POST" do
      -- none when the upload arrives, and one when its job is about to save
      withListed [[], ["late"]] \ dir s -> do
        no <- jobEnd s =<< put s (sale "200")
        (no.usStatus, no.usKeptContracts) `shouldBe` ("rejected", report ["late"] [MkFileDifference "terms.l4" (Changed 2 ["price MEANS 100"] ["price MEANS 200"])])
        no.usError `shouldSatisfy` says ["Update refused", "1 contract (late) is then read"]
        stored dir `shouldReturn` sale "100"
      withListed [[], ["late"]] \ dir s -> do
        no <- jobEnd s =<< upload s "POST" "/deployments" [] [("id", "sale")] (sale "200")
        no.usStatus `shouldBe` "rejected"
        no.usError `shouldSatisfy` says ["is not overwritten", "holds 1 instance of it (late)"]
        stored dir `shouldReturn` sale "100"

  it "the ordinary way: the new rules under another name, and the contracts go on under the old ones" do
    withSale "beside" ["new", "paid"] \ _ s -> do
      fst <$> put s (sale "200") `shouldReturn` 409
      u <- jobEnd s =<< upload s "POST" "/deployments" [] [("id", "sale-2")] (sale "200")
      u.usStatus `shouldBe` "applied"
      ended s "paid" `shouldReturn` Just True
      -- 100 is enough for the one that was made before, and not for a new one
      deliveredAndPaid s "sale" "new"
      ended s "new" `shouldReturn` Just True
      fst <$> makeOf s "sale-2" "new" `shouldReturn` 201
      deliveredAndPaid s "sale-2" "new"
      endedOf s "sale-2" "new" `shouldReturn` Just False

  describe "go live" do
    it "when they are the same files, and the answer does not speak of contracts" do
      withSale "same" ["new", "paid"] \ _ s -> do
        -- a file that is no rule file is not stored rules, and counts for nothing
        for_ [sale "100", Map.insert "readme.txt" "hello" (sale "100")] \ rules -> do
          u <- jobEnd s =<< put s rules
          (u.usStatus, u.usKeptContracts) `shouldBe` ("applied", Nothing)
        ended s "paid" `shouldReturn` Just True

    it "when no contract is kept" do
      withSale "none" [] \ dir s -> do
        u <- jobEnd s =<< put s (sale "200")
        (u.usStatus, u.usKeptContracts) `shouldBe` ("applied", Nothing)
        stored dir `shouldReturn` sale "200"

    it "when the caller insists, in the query or in the upload, and the answer names the contracts" do
      for_ [ ("/deployments/sale?applyToKeptContracts=true", []), ("/sale?applyToKeptContracts=true", []), ("/sale", [("applyToKeptContracts", "true")]) ] \ (path, fields) ->
        withSale "insist" ["new", "paid"] \ dir s -> do
          fst <$> upload s "PUT" (takeWhile (/= '?') path) [] [] (sale "200") `shouldReturn` 409
          u <- jobEnd s =<< upload s "PUT" path [] fields (sale "200")
          (u.usStatus, u.usKeptContracts) `shouldBe` ("applied", report ["new", "paid"] [MkFileDifference "terms.l4" (Changed 2 ["price MEANS 100"] ["price MEANS 200"])])
          stored dir `shouldReturn` sale "200"
          -- which is what the refusal is for: the sale that was paid owes again
          ended s "paid" `shouldReturn` Just False

  it "insisting does not pass the check of the published functions" do
    let fee input = Text.unlines ["@export the fee", "GIVEN " <> input <> " IS A NUMBER", "GIVETH A NUMBER", "fee MEANS " <> input]
    withStoreDir "kept-breaking" \ dir -> do
      clk <- newIORef 1000
      withService dir clk [("sale", saleAnd [fee "days"])] \ s -> do
        fst <$> make s "new" `shouldReturn` 201
        u <- jobEnd s =<< upload s "PUT" "/sale?applyToKeptContracts=true" [] [] (saleAnd [fee "weeks"])
        (u.usStatus, u.usKeptContracts) `shouldBe` ("rejected", Nothing)
        u.usError `shouldSatisfy` says ["would break existing integrations"]

  it "a word that is neither true nor false is a 400, and false is a no" do
    withSale "word" ["new"] \ _ s ->
      for_ [("yes please", 400), ("false", 409)] \ (word, code) ->
        fst <$> upload s "PUT" "/sale" [] [("applyToKeptContracts", word)] (sale "200") `shouldReturn` code

  it "a caller that may not see the files is not shown them" do
    withSale "hidden" ["new"] \ _ s -> do
      (code, no) <- upload s "PUT" "/sale" [("X-Include-Files", "false")] [] (sale "200")
      (code, field "files" =<< field "keptContracts" no) `shouldBe` (409, Nothing)
      str "error" no `shouldSatisfy` says ["keeps 1 contract,"]
      str "error" no `shouldSatisfy` maybe False (not . Text.isInfixOf "terms.l4")

  it "a contract is made under the rules that are live, not under ones that were replaced while it waited" do
    withStoreDir "kept-made-late" \ dir -> do
      clk <- newIORef 1000
      withEnvUsing DefaultLedger [] dir clk [("sale", sale "100")] \ env -> do
        ldg <- maybe (fail "no ledger") pure env.ledger
        serving env \ s -> do
          takeMVar ldg.creationLock
          withAsync (make s "late") \ asked -> do
            threadDelay 2_000_000 -- it has read the old rules, and waits for the lock
            let renamed = Map.map (Text.replace "`the sale`" "`the other sale`") (sale "100")
            BundleStore.saveBundle env.bundleStore "sale" renamed StoredMetadata
              { smVersion = computeVersion renamed, smCreatedAt = "2027-01-02T00:00:00Z", smDescription = Nothing
              , smServiceVersion = Nothing, smDeploymentVersion = Just "1.0.1" }
            putMVar ldg.creationLock ()
            (code, _) <- wait asked
            code `shouldNotBe` 201
          fst <$> position s "sale" "late" `shouldReturn` 404

  it "new rules do not go live while a contract is being made" do
    withStoreDir "kept-saved-late" \ dir -> do
      clk <- newIORef 1000
      withEnvUsing DefaultLedger [] dir clk [("sale", sale "100")] \ env -> do
        ldg <- maybe (fail "no ledger") pure env.ledger
        serving env \ s -> do
          takeMVar ldg.creationLock
          job <- put s (sale "200")
          threadDelay 3_000_000 -- compiled by now, and it waits for the lock
          stored dir `shouldReturn` sale "100"
          putMVar ldg.creationLock ()
          u <- jobEnd s job
          u.usStatus `shouldBe` "applied"
          stored dir `shouldReturn` sale "200"

  describe "the report" do
    it "counts every contract and names the first hundred" do
      let names = [ "s" <> Text.pack (show i) | i <- [1 .. 120 :: Int] ]
          r = MkKeptReport {contracts = Right names, files = Right []}
      field "held" (reportFields True r) `shouldBe` Just (Aeson.Number 120)
      field "instances" (reportFields True r) `shouldBe` Just (Aeson.toJSON (take 100 names))
      refusalText True r `shouldSatisfy` \ t -> says ["keeps 120 contracts", "120 contracts (s1, s2, s3, s4, s5, and 115 more) are"] (Just t)
    it "shows a few lines of a difference, cut, from shortly before the place where they part" do
      let long end = Text.replicate 300 "a" <> end <> Text.replicate 300 "b"
          lines' = Map.singleton "a.l4" . Text.intercalate "\n"
      case differences (lines' ["same", long "x", "1", "2", "3", "end"]) (lines' ["same", long "y", "end"]) of
        [MkFileDifference "a.l4" (Changed 2 old new)] -> do
          map (Text.take 62) old `shouldBe` ["…" <> Text.replicate 60 "a" <> "x", "1", "2"]
          map (Text.take 62) new `shouldBe` ["…" <> Text.replicate 60 "a" <> "y"]
          maximum (map Text.length (old <> new)) `shouldBe` 162
        other -> expectationFailure (show other)
    it "goes by the text and by the name that a file is stored under" do
      let one p t = Map.singleton p t
      differences (one "a.l4" "x\n") (one "./a.l4" "x\n") `shouldBe` []
      differences (one "a.l4" "x\n") (one "a.l4" "x\r\n") `shouldBe` [MkFileDifference "a.l4" (Changed 1 ["x"] ["x\r"])]
      differences (one "a.l4" "x\n") (one "b/a.l4" "x\n") `shouldBe` [MkFileDifference "a.l4" Removed, MkFileDifference "b/a.l4" Added]
 where
  more = ["GIVETH AN Act", "`call it off` AKA deliver MEANS cancel"]

serving :: AppEnv -> (Service -> IO a) -> IO a
serving env act = do
  clk <- newIORef 1000
  mgr <- newManager defaultManagerSettings
  testWithApplication (pure (app env)) \ port ->
    act MkService {baseUrl = "http://localhost:" <> show port, manager = mgr, options = env.options, clockRef = clk}

-- | A service with the deployment @sale@ whose store lists these contracts, each
-- time that it is asked the next list.
withListed :: [[Text]] -> (FilePath -> Service -> IO a) -> IO a
withListed lists act = withStoreDir "kept-meanwhile" \ dir -> do
  clk <- newIORef 1000
  withEnvUsing DefaultLedger [] dir clk [("sale", sale "100")] \ env -> do
    ldg <- maybe (fail "no ledger") pure env.ledger
    asked <- newIORef lists
    let next = atomicModifyIORef' asked \ case
          l : rest@(_ : _) -> (rest, l)
          ls               -> (ls, concat ls)
    modifyMVar_ ldg.opened \ _ -> pure (Just MkOpenedStore
      { store = MkLedgerStore {readRows = \ _ -> pure [], appendRow = \ _ _ _ -> fail "nothing is appended here"}
      , backend = "script", nonDurable = Nothing, instancesOf = const next, close = pure (), inHand = const (pure ()) })
    serving env (act dir)
