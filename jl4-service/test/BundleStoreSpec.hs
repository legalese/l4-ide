{-# LANGUAGE OverloadedStrings #-}

module BundleStoreSpec (spec) where

import Test.Hspec

import BundleStore
import Control.Concurrent (forkIO, newEmptyMVar, putMVar, takeMVar)
import Control.Concurrent.Async (concurrently, forConcurrently)
import Control.Exception (SomeException, finally, try)
import Control.Monad (forM, forM_)
import Data.Aeson (Value, eitherDecodeFileStrict', encode, encodeFile, object, (.=))
import qualified Data.ByteString as BS
import Data.List (isSuffixOf)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Time (addUTCTime, getCurrentTime)
import Logging (Logger, newLoggerTo)
import System.Directory (doesDirectoryExist, doesFileExist, createDirectoryIfMissing, listDirectory, removePathForcibly, setModificationTime)
import System.FilePath ((</>))
import System.IO (IOMode (WriteMode), hClose, openFile)
import System.IO.Temp (createTempDirectory, getCanonicalTemporaryDirectory)

import TestStoreDir (withStoreDir)

spec :: Spec
spec = describe "BundleStore" do
  around withTempStore do
    describe "initStore" do
      it "creates the store directory" \store -> do
        exists <- doesDirectoryExist store.storePath
        exists `shouldBe` True

    describe "isSafeRelativePath" do
      it "accepts a plain or nested relative path" \_ -> do
        mapM_ (\p -> (p, isSafeRelativePath p) `shouldBe` (p, True))
          ["main.l4", "rules/main.l4", "a/b/c.l4", "./x.l4", "a.b/c..d.l4", "..a/b", "a../b"]

      it "refuses a path that is rooted, whatever the separator" \_ -> do
        mapM_ (\p -> (p, isSafeRelativePath p) `shouldBe` (p, False))
          ["/abs.l4", "//abs.l4", "///abs.l4", "\\rooted.l4", "\\\\share\\x.l4", "C:/drive.l4", "c:\\drive.l4", "C:x.l4"]

      it "refuses a path with a parent component, cut at either separator" \_ -> do
        mapM_ (\p -> (p, isSafeRelativePath p) `shouldBe` (p, False))
          ["..", "../x.l4", "a/../../x.l4", "a/..", "a\\..\\x.l4"]

      it "refuses the empty path and a NUL" \_ -> do
        mapM_ (\p -> (p, isSafeRelativePath p) `shouldBe` (p, False))
          ["", "a\0b.l4"]

    describe "saveBundle with a path that leaves the sources directory" do
      it "refuses it, and writes and removes nothing" \store -> do
        -- an absolute path in a directory this test owns, so that a write that was
        -- not refused would land and be seen (a path under "/" would fail for want
        -- of permission and make the test pass for the wrong reason)
        tmp <- getCanonicalTemporaryDirectory
        outside <- createTempDirectory tmp "jl4-bundle-store-spec-outside"
        let target = outside </> "x.l4"
            meta = StoredMetadata "v" "2025-01-01T00:00:00Z" Nothing Nothing Nothing
        (do saveBundle store "keep" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta
            r <- try (saveBundle store "keep" (Map.singleton target "DECIDE f IS TRUE") meta) :: IO (Either SomeException ())
            r `shouldSatisfy` either (const True) (const False)
            -- the earlier bundle is untouched, and nothing was written outside
            (kept, _) <- loadBundle store "keep"
            Map.keys kept `shouldBe` ["main.l4"]
            doesFileExist target `shouldReturn` False)
          `finally` removePathForcibly outside

    describe "isSafeDeploymentId" do
      it "accepts a plain name, as the API's own ids are" \_ -> do
        mapM_ (\p -> (p, isSafeDeploymentId p) `shouldBe` (p, True))
          ["a", "my-deploy_1", "0b1d5c7e-2f4a-4a8e-9c3d-6e7f8a9b0c1d", "a.b", "tmp", "a.tmp.b", "a.tmpx"]

      it "refuses an id that is not one plain path component" \_ -> do
        mapM_ (\p -> (p, isSafeDeploymentId p) `shouldBe` (p, False))
          ["", ".", "..", "../x", "a/b", "a/", "/abs", "//abs", "\\rooted", "a\\b", "C:", "c:x", "a\0b"]

      it "refuses a temporary directory's name, which is never a deployment" \_ -> do
        mapM_ (\p -> (p, isSafeDeploymentId p) `shouldBe` (p, False))
          [".tmp", "a.tmp", "a.0b1d5c7e-2f4a-4a8e-9c3d-6e7f8a9b0c1d.tmp"]

    describe "saveBundle and loadBundle" do
      it "round-trips sources and metadata" \store -> do
        let sources = Map.fromList
              [ ("main.l4", "DECIDE f IS TRUE")
              , ("helper.l4", "DECIDE g IS FALSE")
              ]
            meta = StoredMetadata
              { smVersion = "abc123"
              , smCreatedAt = "2025-01-01T00:00:00Z"
              , smDescription = Nothing
              , smServiceVersion = Nothing
              , smDeploymentVersion = Nothing
              }
        saveBundle store "test-deploy" sources meta
        (loadedSources, loadedMeta) <- loadBundle store "test-deploy"
        loadedSources `shouldBe` sources
        loadedMeta.smVersion `shouldBe` "abc123"
        loadedMeta.smCreatedAt `shouldBe` "2025-01-01T00:00:00Z"

      it "saveStoredMetadata overwrites only metadata.json, preserving sources" \store -> do
        let sources = Map.singleton "main.l4" "DECIDE f IS TRUE"
            meta0 = StoredMetadata
              { smVersion = "v1"
              , smCreatedAt = "2025-01-01T00:00:00Z"
              , smDescription = Just "intended use"
              , smServiceVersion = Nothing
              , smDeploymentVersion = Nothing
              }
        saveBundle store "bf" sources meta0
        -- Backfill the version fields without touching sources.
        saveStoredMetadata store "bf" meta0
          { smServiceVersion = Just "1.5.81"
          , smDeploymentVersion = Just "1.0.0"
          }
        (loadedSources, loadedMeta) <- loadBundle store "bf"
        loadedSources `shouldBe` sources -- untouched
        loadedMeta.smServiceVersion `shouldBe` Just "1.5.81"
        loadedMeta.smDeploymentVersion `shouldBe` Just "1.0.0"
        loadedMeta.smDescription `shouldBe` Just "intended use"

      it "leaves no temporary directory behind" \store -> do
        saveBundle store "once" (Map.singleton "main.l4" "DECIDE f IS TRUE") someMeta
        saveBundle store "once" (Map.singleton "main.l4" "DECIDE f IS FALSE") someMeta
        listDirectory store.storePath `shouldReturn` ["once"]

      it "puts concurrent deploys of one id in place, each in a directory of its own" \store -> do
        let bundles = [Map.singleton "main.l4" (Text.pack ("DECIDE f IS " <> show i)) | i <- [1 .. 4 :: Int]]
        dones <- forM bundles \srcs -> do
          done <- newEmptyMVar
          _ <- forkIO (try (saveBundle store "same" srcs someMeta) >>= putMVar done)
          pure done
        results <- mapM takeMVar dones
        [show e | Left (e :: SomeException) <- results] `shouldBe` []
        -- the last one in place wins, whole: its sources are one bundle's
        (loaded, _) <- loadBundle store "same"
        loaded `shouldSatisfy` (`elem` bundles)
        listDirectory store.storePath `shouldReturn` ["same"]

      it "overwrites existing deployment atomically" \store -> do
        let sources1 = Map.singleton "main.l4" "DECIDE f IS TRUE"
            sources2 = Map.singleton "main.l4" "DECIDE f IS FALSE"
            meta1 = StoredMetadata "v1" "2025-01-01T00:00:00Z" Nothing Nothing Nothing
            meta2 = StoredMetadata "v2" "2025-01-02T00:00:00Z" Nothing Nothing Nothing
        saveBundle store "deploy-overwrite" sources1 meta1
        saveBundle store "deploy-overwrite" sources2 meta2
        (loadedSources, loadedMeta) <- loadBundle store "deploy-overwrite"
        loadedSources `shouldBe` sources2
        loadedMeta.smVersion `shouldBe` "v2"

      -- Regression for smucclaw/l4-ide#850. The tmp staging dir name used to
      -- be deterministic (@<id>.tmp@), so an interrupted deploy could leave a
      -- stale staging dir behind (the nginx `requires` restart cascade during
      -- `nixos-rebuild switch` is exactly such an interruption), and the next
      -- deploy wrote the NEW sources on top of the stale ones; the atomic swap
      -- then installed the MERGED result. Each deploy now writes into a
      -- temporary directory of its own ('newTmpDirName'), so a leftover
      -- @<id>.tmp@ is never written into; 'cleanupStore' removes it later.
      it "cleans a leftover tmp staging dir so a redeploy replaces, not merges (smucclaw/l4-ide#850)" \store -> do
        let deployId = "ifema-cross-defaults"
            staleTmpSources =
              store.storePath </> (Text.unpack deployId <> ".tmp") </> "sources"
            newSources = Map.fromList
              [ ("ifema/find-cross-defaults.l4", "IMPORT ifema-definitions\nDECIDE f IS TRUE")
              , ("ifema/ifema-definitions.l4", "DECIDE g IS FALSE")
              ]
            meta = StoredMetadata "v1" "2025-01-01T00:00:00Z" Nothing Nothing Nothing
        -- Simulate the leftover from an interrupted previous deploy: an old
        -- src/l4 file staged in a tmp dir that was never swapped in.
        createDirectoryIfMissing True (staleTmpSources </> "src" </> "l4")
        writeFile (staleTmpSources </> "src" </> "l4" </> "find-cross-defaults.l4")
          "IMPORT ifema-definitions\nDECIDE f IS TRUE"
        saveBundle store deployId newSources meta
        (loadedSources, _) <- loadBundle store deployId
        -- Only the new sources survive; the stale src/l4 copy must be gone.
        loadedSources `shouldBe` newSources
        Map.keys loadedSources `shouldNotContain` ["src/l4/find-cross-defaults.l4"]
        -- listSourceFiles agrees: no stale path lingering on disk.
        files <- listSourceFiles store deployId
        files `shouldNotContain` ["src/l4/find-cross-defaults.l4"]

    describe "overlapping saves for one deployment" do
      -- The two single-file saves used to write a temp file with a FIXED name
      -- (@metadata.json.tmp@, @metadata-cache.json.tmp@), and the cache save
      -- also removed the target before renaming. Two saves for one deployment
      -- that overlapped therefore shared one temp file, and the second rename
      -- found it already gone. The cause is inferred from one such failure
      -- under load, not reproduced. Each save now writes a temp file of its
      -- own and renames it over the target.
      it "50 concurrent saves of each file all succeed and leave whole JSON" \store -> do
        let meta0 = StoredMetadata "v1" "2025-01-01T00:00:00Z" Nothing Nothing Nothing
            dir = store.storePath </> "contended"
            -- Payloads of different sizes, so that one write over another's
            -- would leave a tail and not decode.
            pad n = Text.replicate (n * 400) "x"
        saveBundle store "contended" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta0
        (metaResults, cacheResults) <- concurrently
          (forConcurrently [1 .. 50 :: Int] \n -> try @SomeException $
            saveStoredMetadata store "contended" meta0 { smDescription = Just (pad n) })
          (forConcurrently [1 .. 50 :: Int] \n -> try @SomeException $
            saveMetadataCache store "contended" (encode (object ["worker" .= n, "pad" .= pad n])))
        [show e | Left e <- metaResults ++ cacheResults] `shouldBe` []
        metaDecoded <- eitherDecodeFileStrict' @StoredMetadata (dir </> "metadata.json")
        either (const Nothing) (Just . (.smVersion)) metaDecoded `shouldBe` Just "v1"
        cacheDecoded <- eitherDecodeFileStrict' @Value (dir </> "metadata-cache.json")
        cacheDecoded `shouldSatisfy` either (const False) (const True)
        -- No temp file is left behind.
        entries <- listDirectory dir
        filter (".tmp" `isSuffixOf`) entries `shouldBe` []

    describe "listDeployments" do
      it "lists saved deployments" \store -> do
        let meta = StoredMetadata "v1" "2025-01-01T00:00:00Z" Nothing Nothing Nothing
        saveBundle store "deploy-a" (Map.singleton "a.l4" "DECIDE a IS TRUE") meta
        saveBundle store "deploy-b" (Map.singleton "b.l4" "DECIDE b IS TRUE") meta
        deployIds <- listDeployments store
        length deployIds `shouldBe` 2
        deployIds `shouldContain` ["deploy-a"]
        deployIds `shouldContain` ["deploy-b"]

      it "returns empty list for fresh store" \store -> do
        deployIds <- listDeployments store
        deployIds `shouldBe` []

      it "skips a temporary directory, even one that holds a metadata.json already" \store -> do
        saveBundle store "deploy-a" (Map.singleton "a.l4" "DECIDE a IS TRUE") someMeta
        tmpName <- newTmpDirName "deploy-b"
        createDirectoryIfMissing True (store.storePath </> tmpName </> "sources")
        encodeFile (store.storePath </> tmpName </> "metadata.json") someMeta
        listDeployments store `shouldReturn` ["deploy-a"]

    describe "newTmpDirName" do
      it "gives two deploys of the same id two names, each a temporary name and no deployment id" \_ -> do
        a <- newTmpDirName "same"
        b <- newTmpDirName "same"
        a `shouldNotBe` b
        forM_ [a, b] \n -> do
          n `shouldSatisfy` List.isPrefixOf "same."
          n `shouldSatisfy` isTmpName
          isSafeDeploymentId (Text.pack n) `shouldBe` False

    describe "staleTmpAge" do
      it "is ten minutes at least, and twice the compile timeout and five minutes more for a long one" \_ -> do
        map staleTmpAge [-1, 0, 60, 120, 150, 600] `shouldBe` [600, 600, 600, 600, 600, 1500]

    describe "cleanupStore" do
      it "removes an old temporary directory, and keeps a recent one and every deployment" \store -> do
        let root = store.storePath
            maxAge = staleTmpAge 60
        saveBundle store "old-deploy" (Map.singleton "main.l4" "DECIDE f IS TRUE") someMeta
        oldTmp <- newTmpDirName "crashed"
        recentTmp <- newTmpDirName "in-progress"
        forM_ [oldTmp, recentTmp] \n -> do
          createDirectoryIfMissing True (root </> n </> "sources")
          writeFile (root </> n </> "sources" </> "main.l4") "DECIDE f IS TRUE"
        -- set last: writing into a directory moves its modification time
        now <- getCurrentTime
        let longAgo = addUTCTime (negate (maxAge + 60)) now
        setModificationTime (root </> oldTmp) longAgo
        setModificationTime (root </> "old-deploy") longAgo
        withQuietLogger \logger -> cleanupStore logger maxAge store
        doesDirectoryExist (root </> oldTmp) `shouldReturn` False
        doesDirectoryExist (root </> recentTmp) `shouldReturn` True
        (srcs, _) <- loadBundle store "old-deploy"
        Map.keys srcs `shouldBe` ["main.l4"]

      it "removes the recent one at a later start, once it is old" \store -> do
        let root = store.storePath
            maxAge = staleTmpAge 60
        tmpName <- newTmpDirName "crashed"
        createDirectoryIfMissing True (root </> tmpName </> "sources")
        withQuietLogger \logger -> cleanupStore logger maxAge store
        doesDirectoryExist (root </> tmpName) `shouldReturn` True
        now <- getCurrentTime
        setModificationTime (root </> tmpName) (addUTCTime (negate (maxAge + 1)) now)
        withQuietLogger \logger -> cleanupStore logger maxAge store
        doesDirectoryExist (root </> tmpName) `shouldReturn` False

    describe "deleteBundle" do
      it "removes a deployment from disk" \store -> do
        let meta = StoredMetadata "v1" "2025-01-01T00:00:00Z" Nothing Nothing Nothing
        saveBundle store "to-delete" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta
        ok <- deleteBundle store "to-delete"
        ok `shouldBe` True
        deployIds <- listDeployments store
        deployIds `shouldNotContain` ["to-delete"]

      it "is idempotent for non-existent deployments" \store -> do
        -- Should not throw
        ok <- deleteBundle store "nonexistent"
        ok `shouldBe` True

  idsOutsideTheStore

-- | Metadata for a bundle whose metadata does not matter to the test.
someMeta :: StoredMetadata
someMeta = StoredMetadata "v1" "2025-01-01T00:00:00Z" Nothing Nothing Nothing

-- | A logger that writes to a file of its own, out of the test's output.
withQuietLogger :: (Logger -> IO a) -> IO a
withQuietLogger act = do
  tmp <- getCanonicalTemporaryDirectory
  dir <- createTempDirectory tmp "jl4-bundle-store-spec-log"
  (do h <- openFile (dir </> "service.jsonl") WriteMode
      (newLoggerTo h False >>= act) `finally` hClose h)
    `finally` removePathForcibly dir

-- | Create a temp store, run the test, then clean up.
withTempStore :: (BundleStore -> IO ()) -> IO ()
withTempStore action = withStoreDir "store" \tmpPath -> do
  store <- initStore tmpPath
  action store

-- | Deployment ids that are not plain names, in a layout this test owns: the
-- store is @base/store@, and each of @base@, @base/outside@ and the store's own
-- root holds files a deployment would hold, so that a join that was not refused
-- would find them (an id that points at nothing would make a test pass for the
-- wrong reason).
idsOutsideTheStore :: Spec
idsOutsideTheStore = describe "a deployment id that is not a plain name" do
  around withIdLayout do
    it "loadSingleFile reads nothing for it" \(store, base) -> do
      saveBundle store "real" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta
      loadSingleFile store "real" "main.l4" `shouldReturn` Just "DECIDE f IS TRUE"
      forM_ (badIds base) \b ->
        loadSingleFile store b "planted.l4" >>= \r -> (b, r) `shouldBe` (b, Nothing)

    it "listSourceFiles lists nothing for it" \(store, base) -> do
      saveBundle store "real" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta
      listSourceFiles store "real" `shouldReturn` ["main.l4"]
      forM_ (badIds base) \b ->
        listSourceFiles store b >>= \r -> (b, r) `shouldBe` (b, [])

    it "loadMetadataCache finds nothing for it" \(store, base) -> do
      saveBundle store "real" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta
      saveMetadataCache store "real" "{}"
      loadMetadataCache store "real" `shouldReturn` Just "{}"
      forM_ (badIds base) \b ->
        loadMetadataCache store b >>= \r -> (b, r) `shouldBe` (b, Nothing)

    it "loadBundle fails for it, as for a missing deployment" \(store, base) -> do
      saveBundle store "real" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta
      (srcs, _) <- loadBundle store "real"
      Map.keys srcs `shouldBe` ["main.l4"]
      forM_ (badIds base) \b -> do
        r <- try (loadBundle store b)
        (b, either (const "refused") (const "loaded") (r :: Either SomeException (Map.Map FilePath Text, StoredMetadata)))
          `shouldBe` (b, "refused" :: String)

    it "saveBundle refuses it, and writes and removes nothing" \(store, base) -> do
      saveBundle store "real" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta
      atStart <- snapshot base
      forM_ (badIds base) \b -> do
        r <- try (saveBundle store b (Map.singleton "main.l4" "DECIDE g IS TRUE") meta)
        (b, refused r) `shouldBe` (b, True)
      snapshot base `shouldReturn` atStart

    it "saveStoredMetadata refuses it, and writes nothing" \(store, base) -> do
      saveBundle store "real" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta
      saveStoredMetadata store "real" meta { smVersion = "v2" }
      atStart <- snapshot base
      forM_ (badIds base) \b -> do
        r <- try (saveStoredMetadata store b meta { smVersion = "v3" })
        (b, refused r) `shouldBe` (b, True)
      snapshot base `shouldReturn` atStart

    it "saveMetadataCache refuses it, and writes nothing" \(store, base) -> do
      saveBundle store "real" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta
      atStart <- snapshot base
      forM_ (badIds base) \b -> do
        r <- try (saveMetadataCache store b "NEW")
        (b, refused r) `shouldBe` (b, True)
      snapshot base `shouldReturn` atStart

    it "deleteBundle deletes nothing for it" \(store, base) -> do
      saveBundle store "real" (Map.singleton "main.l4" "DECIDE f IS TRUE") meta
      atStart <- snapshot base
      forM_ (badIds base) \b ->
        deleteBundle store b >>= \r -> (b, r) `shouldBe` (b, True)
      snapshot base `shouldReturn` atStart
      -- the control: a real deployment is deleted
      deleteBundle store "real" `shouldReturn` True
      doesDirectoryExist (store.storePath </> "real") `shouldReturn` False
 where
  meta = StoredMetadata "v" "2025-01-01T00:00:00Z" Nothing Nothing Nothing
  planted = "PLANTED-CONTENT-FOR-THE-DEPLOYMENT-ID-SPEC"
  -- an absolute path, one that climbs out of the store, the parent, and the
  -- store's own root by two spellings
  badIds :: FilePath -> [Text]
  badIds base = [Text.pack (base </> "outside"), "../outside", "..", ".", ""]
  refused :: Either SomeException () -> Bool
  refused = either (const True) (const False)
  withIdLayout act = do
    tmp <- getCanonicalTemporaryDirectory
    base <- createTempDirectory tmp "jl4-bundle-store-spec-ids"
    (do store <- initStore (base </> "store")
        createDirectoryIfMissing True (base </> "outside")
        forM_ [base, base </> "outside", base </> "store"] \dir -> do
          createDirectoryIfMissing True (dir </> "sources")
          writeFile (dir </> "sources" </> "planted.l4") planted
          writeFile (dir </> "metadata-cache.json") planted
          encodeFile (dir </> "metadata.json") meta
        act (store, base))
      `finally` removePathForcibly base

-- | Every file and directory under a directory, with file contents, to compare
-- before and after.
snapshot :: FilePath -> IO [(FilePath, Maybe BS.ByteString)]
snapshot dir = do
  names <- List.sort <$> listDirectory dir
  concat <$> mapM entry names
 where
  entry name = do
    let path = dir </> name
    isDir <- doesDirectoryExist path
    if isDir
      then ((path, Nothing) :) <$> snapshot path
      else (\content -> [(path, Just content)]) <$> BS.readFile path
