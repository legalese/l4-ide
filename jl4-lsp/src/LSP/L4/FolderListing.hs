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
-- On Windows the same four are the volume's serial number, the folder's file
-- ID, its last-write time and its change time, which NTFS and ReFS keep for a
-- folder as a Unix filesystem keeps its status-change time: adding, removing or
-- renaming an entry moves both times, and putting the last-write time back
-- (@SetFileTime@, what an unpacking program that keeps times calls) leaves the
-- change time moved (measured 2026-12-20 on NTFS, Windows 11; ReFS was not
-- measured). A listing is kept there only on NTFS and ReFS; on any other
-- filesystem (FAT32, ExFAT) a folder is read each time.
--
-- Elsewhere one case is still missed, as measured in review on ExFAT and FAT32
-- disk images. Those disks report no status-change time of their own, so
-- renaming a file to different capitals and then restoring the folder's
-- modification time leaves the old listing in a long-running editor or REPL.
-- Network file systems were not tested.
--
-- What is kept is whatever the reading function returns, so that the resolver
-- can keep a folder's listing together with its case-folded index
-- ('L4.Import.ModuleNameCase.Listing'): the folder is folded once per read, not
-- once for each IMPORT that looks in it.
--
-- A listing is kept only if the folder had been still for two seconds when it
-- was read, because some filesystems keep times to the whole second (HFS+),
-- where a folder changed twice within one second carries one time for both.
module LSP.L4.FolderListing
  ( ListingCache
  , newListingCache
  , cachedListing
  , cachedListingWith
  , readFolder
  , keepsListingOf
  ) where

import Control.Exception.Safe (SomeException, tryAny)
import Control.Monad.IO.Class (MonadIO, liftIO)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import qualified Data.Map.Strict as Map
import Data.Time.Clock.POSIX (POSIXTime, getPOSIXTime)
import Data.Maybe (isJust)
import System.Directory (listDirectory)
#ifndef mingw32_HOST_OS
import System.Posix.Files
  (deviceID, fileID, getFileStatus, modificationTimeHiRes, statusChangeTimeHiRes)
import System.Posix.Types (DeviceID, FileID)
#else
import Control.Exception.Safe (bracket)
import Data.Bits ((.|.))
import Data.Int (Int64)
import Data.Word (Word64)
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Marshal.Array (allocaArray)
import Foreign.Ptr (Ptr, nullPtr)
import Foreign.Storable (peekByteOff)
import System.Win32.File
  ( closeHandle, createFile, fILE_FLAG_BACKUP_SEMANTICS, fILE_READ_ATTRIBUTES
  , fILE_SHARE_DELETE, fILE_SHARE_READ, fILE_SHARE_WRITE, oPEN_EXISTING )
import System.Win32.Types (BOOL, DWORD, HANDLE, LPWSTR, peekTString)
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
-- | What tells whether a folder is the one that was listed, unchanged: the
-- volume's serial number, the folder's 128-bit file ID, its last-write time and
-- its change time, the two times in the 100-nanosecond ticks Windows keeps.
data FolderStamp = FolderStamp !Word64 !Word64 !Word64 !Int64 !Int64
  deriving stock Eq

-- | 'Nothing' when the folder cannot be looked at, or is on a filesystem other
-- than NTFS and ReFS, whose change time this relies on. A symbolic link or a
-- junction is followed, so the stamp is that of the folder it leads to now.
-- The folder is opened for its attributes only, and shared for reading,
-- writing and deleting, so that nobody else is kept from changing it meanwhile.
folderStamp :: FilePath -> IO (Maybe FolderStamp)
folderStamp dir =
  either (\ (_ :: SomeException) -> Nothing) id <$> tryAny (bracket open closeHandle stampOf)
 where
  open = createFile dir fILE_READ_ATTRIBUTES (fILE_SHARE_READ .|. fILE_SHARE_WRITE .|. fILE_SHARE_DELETE)
    Nothing oPEN_EXISTING fILE_FLAG_BACKUP_SEMANTICS Nothing
  stampOf h = do
    fs <- fileSystemName h
    if fs `notElem` ["NTFS", "ReFS"] then pure Nothing else do
      -- FILE_ID_INFO: the volume's serial number, then the file ID's 16 bytes
      ids <- askHandle h fileIdInfo 24 \ p ->
        (,,) <$> peekByteOff p 0 <*> peekByteOff p 8 <*> peekByteOff p 16
      -- FILE_BASIC_INFO: creation, last-access, last-write and change times
      times <- askHandle h fileBasicInfo 40 \ p ->
        (,) <$> peekByteOff p 16 <*> peekByteOff p 24
      pure do
        (volume, idLow, idHigh) <- ids
        (written, changed) <- times
        Just (FolderStamp volume idLow idHigh written changed)

-- | Ask @GetFileInformationByHandleEx@ for one class of information about an
-- open handle, read out of a buffer of the given size; 'Nothing' when it fails.
askHandle :: HANDLE -> Int -> Int -> (Ptr () -> IO a) -> IO (Maybe a)
askHandle h infoClass size readOut = allocaBytes size \ p -> do
  ok <- c_GetFileInformationByHandleEx h (fromIntegral infoClass) p (fromIntegral size)
  if ok then Just <$> readOut p else pure Nothing

-- | The @FILE_INFO_BY_HANDLE_CLASS@ values asked for.
fileBasicInfo, fileIdInfo :: Int
fileBasicInfo = 0
fileIdInfo = 18

-- | The name of the filesystem the handle's file is on, such as @NTFS@; empty
-- when it cannot be told.
fileSystemName :: HANDLE -> IO String
fileSystemName h = allocaArray maxName \ buf -> do
  ok <- c_GetVolumeInformationByHandleW h nullPtr 0 nullPtr nullPtr nullPtr buf (fromIntegral maxName)
  if ok then peekTString buf else pure ""
 where
  maxName = 261

foreign import ccall unsafe "windows.h GetFileInformationByHandleEx"
  c_GetFileInformationByHandleEx :: HANDLE -> DWORD -> Ptr () -> DWORD -> IO BOOL

foreign import ccall unsafe "windows.h GetVolumeInformationByHandleW"
  c_GetVolumeInformationByHandleW
    :: HANDLE -> LPWSTR -> DWORD -> Ptr DWORD -> Ptr DWORD -> Ptr DWORD -> LPWSTR -> DWORD -> IO BOOL

-- | The later of the two times, as a 'POSIXTime': a tick is 100 nanoseconds,
-- counted from 1601.
lastChange :: FolderStamp -> POSIXTime
lastChange (FolderStamp _ _ _ written changed) =
  fromIntegral (max written changed - 116444736000000000) / 10000000
#endif

-- | Whether a listing of this folder can be kept here: the folder can be looked
-- at, and on Windows it is on NTFS or ReFS. A test that counts the reads of a
-- folder is pending where it cannot.
keepsListingOf :: FilePath -> IO Bool
keepsListingOf dir = isJust <$> folderStamp dir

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
