{-# LANGUAGE CPP #-}

-- | Folder listings, kept between the IMPORTs that read them.
--
-- Finding an IMPORT lists the folders it searches, so without this every IMPORT
-- line of every file reads the same folder again: 2,000 files beside a hundred
-- modules that import each other more than doubled the time to check them.
--
-- A kept listing is used only while the filesystem says the folder is the same
-- one, unchanged: the same device and inode, the same modification time and the
-- same status-change time. The modification time alone is not enough. @tar@,
-- @unzip@, @rsync -a@ and @cp -p@ put an old one back after writing into a
-- folder, and a symbolic link can be moved to another folder that carries the
-- same one, as every folder in the Nix store does. A program cannot set the
-- status-change time, and another folder has another inode.
--
-- One case is still missed, as measured in review on ExFAT and FAT32 disk
-- images. Those disks report no status-change time of their own, so renaming a
-- file to different capitals and then restoring the folder's modification time
-- leaves the old listing in a long-running editor or REPL. Network file systems
-- were not tested.
--
-- What is kept is whatever the reading function returns, so that the resolver
-- can keep a folder's listing together with its case-folded index
-- ('L4.Import.ModuleNameCase.Listing'): the folder is folded once per read, not
-- once for each IMPORT that looks in it.
--
-- A listing is kept only if the folder had been still for two seconds when it
-- was read, because some filesystems keep times to the whole second (HFS+),
-- where a folder changed twice within one second carries one time for both.
--
-- On Windows nothing is kept, and every folder is read each time: the inode and
-- the status-change time are not to be had there without more than this is
-- worth.
module LSP.L4.FolderListing
  ( ListingCache
  , newListingCache
  , cachedListing
  , cachedListingWith
  , readFolder
  ) where

import Control.Exception.Safe (SomeException, tryAny)
import Control.Monad.IO.Class (MonadIO, liftIO)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import qualified Data.Map.Strict as Map
import Data.Time.Clock.POSIX (POSIXTime, getPOSIXTime)
import System.Directory (listDirectory)
#ifndef mingw32_HOST_OS
import System.Posix.Files
  (deviceID, fileID, getFileStatus, modificationTimeHiRes, statusChangeTimeHiRes)
import System.Posix.Types (DeviceID, FileID)
#endif

#ifndef mingw32_HOST_OS
-- | What tells whether a folder is the one that was listed, unchanged: its
-- device, its inode, its modification time and its status-change time.
data FolderStamp = FolderStamp !DeviceID !FileID !POSIXTime !POSIXTime
  deriving stock Eq

-- | 'Nothing' when the folder cannot be looked at. A symbolic link is followed,
-- so the stamp is that of the folder it leads to now.
folderStamp :: FilePath -> IO (Maybe FolderStamp)
folderStamp dir =
  either (\ (_ :: SomeException) -> Nothing) (Just . stampOf) <$> tryAny (getFileStatus dir)
 where
  stampOf s = FolderStamp (deviceID s) (fileID s) (modificationTimeHiRes s) (statusChangeTimeHiRes s)

lastChange :: FolderStamp -> POSIXTime
lastChange (FolderStamp _ _ modified statusChanged) = max modified statusChanged
#else
-- | Never made: on Windows nothing is kept.
data FolderStamp = FolderStamp
  deriving stock Eq

folderStamp :: FilePath -> IO (Maybe FolderStamp)
folderStamp _ = pure Nothing

lastChange :: FolderStamp -> POSIXTime
lastChange FolderStamp = 0
#endif

newtype ListingCache a = ListingCache (IORef (Map.Map FilePath (FolderStamp, a)))

newListingCache :: MonadIO m => m (ListingCache a)
newListingCache = liftIO (ListingCache <$> newIORef Map.empty)

-- | The entries of a folder, 'Nothing' when it cannot be listed.
readFolder :: FilePath -> IO (Maybe [FilePath])
readFolder dir = either (\ (_ :: SomeException) -> Nothing) Just <$> tryAny (listDirectory dir)

-- | 'readFolder', answered from memory while the folder is unchanged.
cachedListing :: ListingCache [FilePath] -> FilePath -> IO (Maybe [FilePath])
cachedListing = cachedListingWith getPOSIXTime readFolder

-- | 'cachedListing' with the clock and the reading of a folder given, so that a
-- test can see when the folder is read, and with whatever the reading returns
-- kept, which the resolver uses to keep an index of the entries beside them.
cachedListingWith
  :: IO POSIXTime
  -> (FilePath -> IO (Maybe a))
  -> ListingCache a
  -> FilePath
  -> IO (Maybe a)
cachedListingWith clock list (ListingCache cache) dir =
  -- the stamp is taken before the folder is read, so that a change made while
  -- it is being read shows the next time
  folderStamp dir >>= \ case
    Nothing -> list dir
    Just stamp -> do
      kept <- Map.lookup dir <$> readIORef cache
      case kept of
        Just (then_, entries) | then_ == stamp -> pure (Just entries)
        _ -> do
          now <- clock
          listing <- list dir
          case listing of
            Just entries | now - lastChange stamp > 2 ->
              atomicModifyIORef' cache \ m -> (Map.insert dir (stamp, entries) m, ())
            _ -> pure ()
          pure listing
