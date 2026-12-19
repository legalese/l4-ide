module BundleStore (
  BundleStore (..),
  StoredMetadata (..),
  initStore,
  cleanupStore,
  staleTmpAge,
  newTmpDirName,
  isTmpName,
  saveBundle,
  saveStoredMetadata,
  loadBundle,
  listDeployments,
  deleteBundle,
  saveMetadataCache,
  loadMetadataCache,
  loadSingleFile,
  listSourceFiles,
  isSafeRelativePath,
  isSafeDeploymentId,
) where

import Control.Exception (IOException, catch, onException)
import Control.Monad (forM, unless)
import Data.Aeson (FromJSON, ToJSON, eitherDecodeFileStrict', encodeFile, toJSON)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as Text.IO
import Data.Time (NominalDiffTime, diffUTCTime, getCurrentTime)
import qualified Data.UUID as UUID
import Data.UUID.V4 (nextRandom)
import GHC.Generics (Generic)
import Data.Char (isAlpha)
import Data.List (isSuffixOf)
import Logging (Logger, logInfo, logWarn)
import System.Directory
  ( createDirectoryIfMissing
  , doesDirectoryExist
  , doesFileExist
  , getModificationTime
  , listDirectory
  , removeDirectoryRecursive
  , removeFile
  , removePathForcibly
  , renameDirectory
  , renameFile
  )
import System.FilePath ((</>), takeExtension, makeRelative)

-- | Handle to the on-disk bundle store.
newtype BundleStore = BundleStore { storePath :: FilePath }
  deriving stock (Show)

-- | Metadata that is persisted alongside the sources.
-- This is the on-disk representation; it matches 'Types.DeploymentMetadata'
-- but is kept here to avoid circular imports.
data StoredMetadata = StoredMetadata
  { smVersion     :: !Text
  , smCreatedAt   :: !Text  -- UTCTime serialized as ISO-8601 string
  , smDescription :: !(Maybe Text)
  -- ^ Operator-supplied deployment description ("Intended use").
  -- Optional for backward compatibility: metadata.json written before this
  -- field existed decodes with 'Nothing'.
  , smServiceVersion    :: !(Maybe Text)
  -- ^ jl4-service build version this deployment was last deployed with.
  , smDeploymentVersion :: !(Maybe Text)
  -- ^ Computed @MAJOR.BREAKING.RUNNING@ deployment version, stored as a single
  -- string. The BREAKING/RUNNING counters are parsed back out of it (and
  -- bumped) at the next deploy, so no separate counter fields are persisted.
  -- Both are optional for backward compatibility: metadata.json written before
  -- deployment versioning decodes them as 'Nothing'.
  }
  deriving stock (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | Initialize the bundle store, creating the root directory if absent.
initStore :: FilePath -> IO BundleStore
initStore path = do
  createDirectoryIfMissing True path
  pure (BundleStore path)

-- | Clean up the temporary directories that interrupted deploys left behind.
--
-- Several jl4-service processes may share one store directory, and one that
-- starts up must not remove a temporary directory that another is still
-- writing. So a temporary directory is removed only when its modification time
-- is more than @maxAge@ ago ('staleTmpAge'); a younger one is left for a later
-- start to remove.
cleanupStore :: Logger -> NominalDiffTime -> BundleStore -> IO ()
cleanupStore logger maxAge (BundleStore root) = do
  exists <- doesDirectoryExist root
  if not exists then pure ()
  else do
    now <- getCurrentTime
    entries <- filter isTmpName <$> listDirectory root
    outcomes <- forM entries \d -> do
      let path = root </> d
      -- one that is gone already was put in place, or removed, by its owner
      mAge <- (do isDir <- doesDirectoryExist path
                  if isDir then Just . diffUTCTime now <$> getModificationTime path else pure Nothing)
        `catch` \(_ :: IOException) -> pure Nothing
      case mAge of
        Nothing -> pure Nothing
        Just age
          | age <= maxAge -> pure (Just False)
          | otherwise -> (removePathForcibly path >> pure (Just True))
              `catch` \(e :: IOException) -> do
                logWarn logger "Failed to clean up tmp directory"
                  [("path", toJSON d), ("error", toJSON (show e))]
                pure Nothing
    let removed = length [() | Just True <- outcomes]
        kept = length [() | Just False <- outcomes]
    unless (removed == 0) $
      logInfo logger "Cleaned up stale tmp directories" [("count", toJSON removed)]
    unless (kept == 0) $
      logInfo logger "Left recent tmp directories, which a deploy may still be writing"
        [("count", toJSON kept), ("maxAgeSeconds", toJSON (realToFrac maxAge :: Double))]

-- | How old a temporary directory must be before 'cleanupStore' removes it,
-- given the compile timeout in seconds: twice the compile timeout and five
-- minutes more, and never less than ten minutes. A deploy's temporary
-- directory lives only while its files are written, after the compile, so this
-- leaves a wide margin for a slow store and for clocks that differ a little.
staleTmpAge :: Int -> NominalDiffTime
staleTmpAge compileTimeoutSeconds =
  max (10 * 60) (fromIntegral (2 * max 0 compileTimeoutSeconds) + 5 * 60)

-- | Is this the name of a temporary directory, which is never a deployment?
isTmpName :: FilePath -> Bool
isTmpName = (".tmp" `isSuffixOf`)

-- | A fresh name for a deploy's temporary directory, directly under the store:
-- the deployment id, a random UUID, and @.tmp@. No two deploys, of the same id
-- or of two ids, write into one directory: the UUID has a fixed length, so the
-- name splits back into one id and one UUID.
newTmpDirName :: Text -> IO FilePath
newTmpDirName deployId = do
  unique <- nextRandom
  pure (Text.unpack deployId <> "." <> UUID.toString unique <> ".tmp")

-- | Atomically save bundle sources and metadata.
-- Uses a temp directory + rename for crash safety.
saveBundle
  :: BundleStore
  -> Text           -- ^ deployment id
  -> Map FilePath Text  -- ^ .l4 source files (relative paths as keys)
  -> StoredMetadata
  -> IO ()
saveBundle (BundleStore root) deployId sources meta = do
  let did = Text.unpack deployId
      targetDir = root </> did

  -- An id that is not a plain name would put the directories below somewhere
  -- other than directly under the store.
  unless (isSafeDeploymentId deployId) $
    ioError (userError "saveBundle: the deployment id is not a plain name")

  -- Nothing is written, and nothing removed, for a bundle with a path that would
  -- leave the sources directory. The upload refuses such a name already; this is
  -- the second guard, at the one place that joins a name to a directory.
  unless (all isSafeRelativePath (Map.keys sources)) $
    ioError (userError "saveBundle: a source path is not a safe relative path")

  -- Write to a temp directory of this deploy's own first, and remove it if the
  -- deploy fails before it is in place.
  tmpDir <- (root </>) <$> newTmpDirName deployId
  (do
    createDirectoryIfMissing True (tmpDir </> "sources")

    -- Write each source file
    mapM_ (\(relPath, content) -> do
      let fullPath = tmpDir </> "sources" </> relPath
      createDirectoryIfMissing True (takeDirectory fullPath)
      Text.IO.writeFile fullPath content
      ) (Map.toList sources)

    -- Write metadata
    encodeFile (tmpDir </> "metadata.json") meta

    -- Swap: remove the old directory if it exists, then rename. Another
    -- process may put a deploy of the same id in place in between, and the
    -- rename then fails, so the swap is tried again a few times: the last
    -- deploy wins.
    let swap :: Int -> IO ()
        swap triesLeft =
          (removePathForcibly targetDir >> renameDirectory tmpDir targetDir)
            `catch` \(e :: IOException) ->
              if triesLeft > 1 then swap (triesLeft - 1) else ioError e
    swap 10
    ) `onException` removePathForcibly tmpDir

-- | Atomically overwrite just the @metadata.json@ of an existing deployment
-- (sources untouched). Used to persist late-computed fields — e.g. the
-- backfilled deployment version — without rewriting the whole bundle.
saveStoredMetadata :: BundleStore -> Text -> StoredMetadata -> IO ()
saveStoredMetadata (BundleStore root) deployId meta = do
  unless (isSafeDeploymentId deployId) $
    ioError (userError "saveStoredMetadata: the deployment id is not a plain name")
  let targetDir = root </> Text.unpack deployId
      metaFile = targetDir </> "metadata.json"
  atomicWriteFile metaFile (\tmpFile -> encodeFile tmpFile meta)

-- | Load sources and metadata from a stored deployment.
loadBundle
  :: BundleStore
  -> Text          -- ^ deployment id
  -> IO (Map FilePath Text, StoredMetadata)
loadBundle (BundleStore root) deployId = do
  let did = Text.unpack deployId
      deployDir = root </> did
      sourcesDir = deployDir </> "sources"
      metaFile = deployDir </> "metadata.json"

  -- An id that is not a plain name is no deployment; like a missing one, it has
  -- no metadata to decode.
  unless (isSafeDeploymentId deployId) $
    fail $ "Failed to decode metadata for " <> did <> ": no such deployment"

  -- Load all .l4 files recursively
  sources <- loadSourcesRecursive sourcesDir sourcesDir

  -- Load metadata
  metaResult <- eitherDecodeFileStrict' metaFile
  meta <- case metaResult of
    Left err -> fail $ "Failed to decode metadata for " <> did <> ": " <> err
    Right m -> pure m

  pure (sources, meta)

-- | Recursively load all .l4 files from a directory.
loadSourcesRecursive :: FilePath -> FilePath -> IO (Map FilePath Text)
loadSourcesRecursive baseDir dir = do
  exists <- doesDirectoryExist dir
  if not exists
    then pure Map.empty
    else do
      entries <- listDirectory dir
      maps <- mapM (\entry -> do
        let fullPath = dir </> entry
        isDir <- doesDirectoryExist fullPath
        if isDir
          then loadSourcesRecursive baseDir fullPath
          else if takeExtension entry == ".l4"
            then do
              content <- Text.IO.readFile fullPath
              let relPath = makeRelative baseDir fullPath
              pure (Map.singleton relPath content)
            else pure Map.empty
        ) entries
      pure (Map.unions maps)

-- | List all deployment IDs in the store.
listDeployments :: BundleStore -> IO [Text]
listDeployments (BundleStore root) = do
  exists <- doesDirectoryExist root
  if not exists
    then pure []
    else do
      -- A temporary directory is a deploy being written, not a deployment,
      -- though it may hold a metadata.json already.
      entries <- filter (not . isTmpName) <$> listDirectory root
      -- Filter to directories that contain metadata.json
      validEntries <- filterM (\entry -> do
        let metaFile = root </> entry </> "metadata.json"
        doesFileExist metaFile
        ) entries
      pure (map Text.pack validEntries)

-- | Delete a deployment's directory from the store.
-- Returns False if removal failed (e.g. a race with stale files).
deleteBundle :: BundleStore -> Text -> IO Bool
deleteBundle (BundleStore root) deployId = do
  let deployDir = root </> Text.unpack deployId
  -- an id that is not a plain name is no deployment, so there is nothing to delete
  exists <- if isSafeDeploymentId deployId then doesDirectoryExist deployDir else pure False
  if exists
    then do
      removeDirectoryRecursive deployDir
      pure True
    `catch` \(_ :: IOException) -> pure False
  else pure True

-- | Save the full DeploymentMetadata as a JSON cache after successful compilation.
-- This allows serving metadata for pending/lazy-loaded deployments without recompilation.
saveMetadataCache :: BundleStore -> Text -> LBS.ByteString -> IO ()
saveMetadataCache (BundleStore root) deployId metaJson = do
  unless (isSafeDeploymentId deployId) $
    ioError (userError "saveMetadataCache: the deployment id is not a plain name")
  let cacheFile = root </> Text.unpack deployId </> "metadata-cache.json"
  atomicWriteFile cacheFile (\tmpFile -> LBS.writeFile tmpFile metaJson)

-- | Replace @target@ with a file written by @write@, in one step.
--
-- @write@ is given the path of a temp file in the same directory as @target@
-- (so the rename stays on one filesystem) with a name no other call shares, so
-- two saves for one deployment that overlap each write their own file instead
-- of one file. The temp file is then renamed over @target@, which on POSIX
-- replaces it atomically: a reader sees the old file or the new one, never a
-- partial one, and nothing is removed before the rename. If @write@ or the
-- rename throws, the temp file is removed and the original exception is
-- rethrown.
atomicWriteFile :: FilePath -> (FilePath -> IO ()) -> IO ()
atomicWriteFile target write = do
  suffix <- UUID.toString <$> nextRandom
  let tmpFile = target <> "." <> suffix <> ".tmp"
  (write tmpFile >> renameFile tmpFile target)
    `onException` (removeFile tmpFile `catch` \(_ :: IOException) -> pure ())

-- | Try to load the cached DeploymentMetadata for a deployment.
-- Returns the raw JSON ByteString (caller decodes as DeploymentMetadata).
loadMetadataCache :: BundleStore -> Text -> IO (Maybe LBS.ByteString)
loadMetadataCache (BundleStore root) deployId = do
  let cacheFile = root </> Text.unpack deployId </> "metadata-cache.json"
  exists <- if isSafeDeploymentId deployId then doesFileExist cacheFile else pure False
  if not exists
    then pure Nothing
    else (Just . LBS.fromStrict <$> BS.readFile cacheFile)
      `catch` \(_ :: IOException) -> pure Nothing

-- | Load a single source file from a deployment.
-- Returns 'Nothing' if the file doesn't exist, or the path or the deployment id is unsafe.
loadSingleFile :: BundleStore -> Text -> FilePath -> IO (Maybe Text)
loadSingleFile (BundleStore root) deployId relPath
  | not (isSafeDeploymentId deployId) = pure Nothing
  | not (isSafeRelativePath relPath) = pure Nothing
  | otherwise = do
      let fullPath = root </> Text.unpack deployId </> "sources" </> relPath
      exists <- doesFileExist fullPath
      if exists
        then (Just <$> Text.IO.readFile fullPath)
          `catch` \(_ :: IOException) -> pure Nothing
        else pure Nothing

-- | Is this a path that stays inside the directory it is joined to?
--
-- It is for a path that arrives from outside: a zip entry's name, a file name
-- asked for over HTTP or MCP. 'System.FilePath.</>' discards its left side when
-- the right side is absolute, so @sources </> "\/abs"@ is @"\/abs"@, and a check
-- that only looked for @..@ let such a name through to the file system. So a
-- path is safe only if it is non-empty, has no NUL, is not rooted (a leading
-- @\/@ or @\\@, or a drive such as @C:@), and has no @..@ component, with the
-- components cut at both kinds of separator because the host may be Windows.
isSafeRelativePath :: FilePath -> Bool
isSafeRelativePath path =
  not (null path)
    && '\0' `notElem` path
    && not (rooted path)
    && ".." `notElem` components path
 where
  rooted = \case
    c : _ | isSeparatorChar c -> True
    c : ':' : _ | isAlpha c -> True
    _ -> False
  components p = case break isSeparatorChar p of
    (a, []) -> [a]
    (a, _ : rest) -> a : components rest

-- | A separator on either kind of host.
isSeparatorChar :: Char -> Bool
isSeparatorChar c = c == '/' || c == '\\'

-- | Is this a deployment id that names one directory directly under the store?
--
-- The id arrives from outside as well (a URL segment, the @deployment@ argument
-- of an MCP tool) and is joined to the store root, so it has the hazard of a file
-- name: a rooted id, or one with a separator or @..@ in it, names a directory
-- somewhere else. A safe id is a single plain path component: safe as a relative
-- path, with no separator at all, and not @.@. Nor does it end in @.tmp@: such a
-- name is a temporary directory ('isTmpName'), which a deployment's directory
-- must never be mistaken for. An id that is not safe names no deployment, and
-- the functions here treat it as they treat one that is missing.
isSafeDeploymentId :: Text -> Bool
isSafeDeploymentId deployId =
  isSafeRelativePath path && not (any isSeparatorChar path) && path /= "."
    && not (isTmpName path)
 where
  path = Text.unpack deployId

-- | List all .l4 source files in a deployment.
listSourceFiles :: BundleStore -> Text -> IO [FilePath]
listSourceFiles (BundleStore root) deployId = do
  let sourcesDir = root </> Text.unpack deployId </> "sources"
  exists <- if isSafeDeploymentId deployId then doesDirectoryExist sourcesDir else pure False
  if not exists
    then pure []
    else listL4FilesRecursive sourcesDir sourcesDir

-- | Recursively list .l4 file paths relative to a base directory.
listL4FilesRecursive :: FilePath -> FilePath -> IO [FilePath]
listL4FilesRecursive baseDir dir = do
  entries <- listDirectory dir
  paths <- mapM (\entry -> do
    let fullPath = dir </> entry
    isDir <- doesDirectoryExist fullPath
    if isDir
      then listL4FilesRecursive baseDir fullPath
      else if takeExtension entry == ".l4"
        then pure [makeRelative baseDir fullPath]
        else pure []
    ) entries
  pure (concat paths)

-- | Get the directory component of a file path.
takeDirectory :: FilePath -> FilePath
takeDirectory path =
  let parts = break (== '/') (reverse path)
  in case parts of
    (_, '/':rest) -> reverse rest
    _ -> "."

-- | Filter a list using a monadic predicate.
filterM :: Monad m => (a -> m Bool) -> [a] -> m [a]
filterM _ [] = pure []
filterM p (x:xs) = do
  b <- p x
  rest <- filterM p xs
  pure (if b then x : rest else rest)
