-- | 'LSP.L4.FolderListing': a folder's listing is answered from memory while
-- the folder is unchanged, and the folder is read again as soon as it may not
-- be.
--
-- Where an example must see a time move, it waits just over a second first,
-- because some filesystems keep times to the whole second.
module FolderListingSpec (spec) where

import Control.Concurrent (threadDelay)
import Control.Exception (IOException, throwIO, try)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (sort)
import Data.Time.Calendar (fromGregorian)
import Data.Time.Clock (UTCTime (..))
import Data.Time.Clock.POSIX (getPOSIXTime)
import System.Directory
  ( createDirectory
  , createDirectoryLink
  , getModificationTime
  , removeDirectoryLink
  , renameFile
  , setModificationTime
  )
import System.FilePath ((</>))
import System.IO.Error (isPermissionError)
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import LSP.L4.FolderListing (ListingCache, cachedListingWith, keepsListingOf, newListingCache, readFolder)

-- | A cache, and how many times it has read a folder.
data Watched = Watched (ListingCache [FilePath]) (IORef Int)

watched :: IO Watched
watched = Watched <$> newListingCache <*> newIORef 0

-- | The listing, as a cache that believes @later@ seconds have passed since the
-- folder was last changed would give it. With 60 a folder looks still; with 0
-- it has only just changed.
listedAfter :: Int -> Watched -> FilePath -> IO (Maybe [FilePath])
listedAfter later (Watched cache reads_) dir =
  fmap sort <$> cachedListingWith clock counted cache dir
 where
  clock = (+ fromIntegral later) <$> getPOSIXTime
  counted d = modifyIORef' reads_ (+ 1) >> readFolder d

listed :: Watched -> FilePath -> IO (Maybe [FilePath])
listed = listedAfter 60

readsSoFar :: Watched -> IO Int
readsSoFar (Watched _ n) = readIORef n

-- | A new folder holding these files.
folder :: FilePath -> [FilePath] -> IO FilePath
folder dir files = do
  createDirectory dir
  mapM_ (\ f -> writeFile (dir </> f) "") files
  pure dir

aSecond :: IO ()
aSecond = threadDelay 1_100_000

spec :: Spec
spec = describe "cachedListing" $ around (withSystemTempDirectory "l4-folder-listing") $ do
  -- A listing is kept only where the folder can be stamped: on Windows, on
  -- NTFS or ReFS ('keepsListingOf').
  let whereKept tmp act = do
        kept <- keepsListingOf tmp
        if kept then act else pendingWith "a folder's listing is not kept on this filesystem"

  it "reads a folder once while it is unchanged" $ \ tmp -> whereKept tmp do
    dir <- folder (tmp </> "d") ["a.l4"]
    w <- watched
    listed w dir `shouldReturn` Just ["a.l4"]
    listed w dir `shouldReturn` Just ["a.l4"]
    readsSoFar w `shouldReturn` 1

  it "reads it again once a file is added" $ \ tmp -> do
    dir <- folder (tmp </> "d") ["a.l4"]
    w <- watched
    listed w dir `shouldReturn` Just ["a.l4"]
    aSecond
    writeFile (dir </> "b.l4") ""
    listed w dir `shouldReturn` Just ["a.l4", "b.l4"]

  -- What tar, unzip, rsync -a and cp -p do.
  it "reads it again when a file is added and the old modification time is put back" $ \ tmp -> do
    dir <- folder (tmp </> "d") ["Old.l4"]
    earlier <- getModificationTime dir
    w <- watched
    listed w dir `shouldReturn` Just ["Old.l4"]
    aSecond
    renameFile (dir </> "Old.l4") (dir </> "new.l4")
    setModificationTime dir earlier
    getModificationTime dir `shouldReturn` earlier
    listed w dir `shouldReturn` Just ["new.l4"]

  -- Every folder in the Nix store carries the same modification time. On
  -- Windows an account without the privilege to make a symbolic link gets
  -- "permission denied", and the example is pending there.
  it "reads again when a symbolic link moves to another folder with the same modification time" $ \ tmp -> do
    v1 <- folder (tmp </> "v1") ["Helper.l4"]
    v2 <- folder (tmp </> "v2") ["helper.l4", "added.l4"]
    let longAgo = UTCTime (fromGregorian 1970 1 1) 1
    setModificationTime v1 longAgo
    setModificationTime v2 longAgo
    let lib = tmp </> "lib"
    linked <- try @IOException (createDirectoryLink v1 lib)
    case linked of
      Left e | isPermissionError e -> pendingWith ("cannot make a symbolic link here (" <> show e <> ")")
             | otherwise -> throwIO e
      Right () -> do
        w <- watched
        listed w lib `shouldReturn` Just ["Helper.l4"]
        removeDirectoryLink lib
        createDirectoryLink v2 lib
        getModificationTime lib `shouldReturn` longAgo
        listed w lib `shouldReturn` Just ["added.l4", "helper.l4"]

  it "does not keep the listing of a folder that has only just changed" $ \ tmp -> do
    dir <- folder (tmp </> "d") ["a.l4"]
    w <- watched
    listedAfter 0 w dir `shouldReturn` Just ["a.l4"]
    listedAfter 0 w dir `shouldReturn` Just ["a.l4"]
    readsSoFar w `shouldReturn` 2

  it "says nothing for a folder that is not there" $ \ tmp -> do
    w <- watched
    listed w (tmp </> "no-such-folder") `shouldReturn` Nothing
