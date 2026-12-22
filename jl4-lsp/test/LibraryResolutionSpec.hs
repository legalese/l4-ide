{-# LANGUAGE PatternSynonyms #-}

-- | Table-driven unit tests for 'LSP.L4.Rules.resolveLibrary' — the ordered
-- candidate walk behind bare-module-name @IMPORT@ resolution.
--
-- These pin the Option B′ ordering (specs/as-built/import-resolution.md):
--
--   $JL4_LIBRARY_PATH > project root > importer-relative > EMBEDDED > XDG > bundle
--
-- i.e. project-scoped sources outrank the binary's own embedded stdlib, and
-- ambient machine-global sources (XDG data dir, VSCode bundle) rank below it.
--
-- The tests steer the resolver through environment variables only
-- (@JL4_LIBRARY_PATH@, @XDG_DATA_HOME@), saved and restored around each case;
-- hspec runs items sequentially so this does not race.
module LibraryResolutionSpec (spec) where

import Control.Concurrent (threadDelay)
import Control.DeepSeq (force)
import Control.Exception (IOException, bracket, evaluate, finally, throwIO, try)
import Control.Monad (forM_)
import Control.Monad.IO.Class (liftIO)
import Data.Char (toLower)
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.List (nub, sort)
import Data.Maybe (fromMaybe, isNothing)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time.Clock.POSIX (getPOSIXTime)
import System.Directory
  ( canonicalizePath
  , createDirectoryIfMissing
  , createFileLink
  , emptyPermissions
  , getTemporaryDirectory
  , listDirectory
  , removeFile
  , removePathForcibly
  , renameFile
  , setOwnerReadable
  , setOwnerSearchable
  , setOwnerWritable
  , setPermissions
  )
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.FilePath ((</>), (<.>), takeDirectory, takeFileName)
import GHC.Stats (allocated_bytes, getRTSStats, getRTSStatsEnabled)
import System.IO.Error (isPermissionError)

import Language.LSP.Protocol.Types (Diagnostic (..), normalizedFilePathToUri, toNormalizedFilePath)
import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.TracePolicy (lspDefaultPolicy)
import LSP.Core.Types.Diagnostics (FileDiagnostic (..))
import L4.Import.ModuleNameCase (indexListing)
import qualified LSP.Core.Shake as Shake
import LSP.L4.FolderListing (cachedListingWith, keepsListingOf, newListingCache, readFolder)
import LSP.L4.Oneshot (oneshotL4ActionAndDiagnosticsOn)
import LSP.L4.Rules
  ( GetImportEdges (..)
  , GetImports (..)
  , ImportResult (..)
  , LibraryCandidate (..)
  , LibraryProbe (..)
  , LibraryResolution (..)
  , LibraryScope (..)
  , distinctCopies
  , pattern TypeCheck
  , readListing
  , realLibraryProbe
  , resolveLibrary
  , resolveLibraryWith
  )

import ImportOnceSpec (withTree)
import Test.Hspec

-- | An embedded stdlib module ('L4.API.EmbeddedLibraries' always carries the
-- prelude; jl4-core's ImportResolutionSpec asserts this independently).
embeddedMod :: String
embeddedMod = "prelude"

-- | A module name that is certainly not part of the embedded stdlib.
strayMod :: String
strayMod = "zz-l4-libres-spec-not-embedded"

data Sandbox = Sandbox
  { rootDir    :: FilePath  -- ^ pretend project root
  , siblingDir :: FilePath  -- ^ directory of the pretend importing file
  , xdgLibs    :: FilePath  -- ^ the fabricated @$XDG_DATA_HOME/jl4/libraries@
  , envLibs    :: FilePath  -- ^ directory for @JL4_LIBRARY_PATH@ cases
  , elsewhere  :: FilePath  -- ^ symlink targets live here
  }

-- | Build a fresh sandbox, point XDG_DATA_HOME into it, drop
-- JL4_LIBRARY_PATH, and restore the previous environment afterwards.
withSandbox :: (Sandbox -> IO ()) -> IO ()
withSandbox act = bracket acquire release (act . fst)
  where
    acquire = do
      savedEnv <- traverse (\k -> (k,) <$> lookupEnv k) ["JL4_LIBRARY_PATH", "XDG_DATA_HOME"]
      tmp <- getTemporaryDirectory
      let base = tmp </> "jl4-library-resolution-spec"
          sb = Sandbox
            { rootDir    = base </> "root"
            , siblingDir = base </> "root" </> "sub"
            , xdgLibs    = base </> "xdg" </> "jl4" </> "libraries"
            , envLibs    = base </> "envlibs"
            , elsewhere  = base </> "elsewhere"
            }
      removePathForcibly base
      forM_ [sb.rootDir, sb.siblingDir, sb.xdgLibs, sb.envLibs, sb.elsewhere] $
        createDirectoryIfMissing True
      setEnv "XDG_DATA_HOME" (base </> "xdg")
      unsetEnv "JL4_LIBRARY_PATH"
      pure (sb, savedEnv)
    release (_, savedEnv) =
      forM_ savedEnv $ \(k, mv) -> maybe (unsetEnv k) (setEnv k) mv

-- | Resolve @modName@ as if imported by a file in the sandbox's sibling dir.
resolveIn :: Sandbox -> String -> IO LibraryResolution
resolveIn = resolveInScope AmbientLibraries

resolveInScope :: LibraryScope -> Sandbox -> String -> IO LibraryResolution
resolveInScope scope sb modName =
  resolveLibrary scope sb.rootDir (Just (toNormalizedFilePath (sb.siblingDir </> "importer.l4"))) modName

-- | Try to create a symbolic link; 'Left' says why it could not be made. On
-- Windows an account without the symlink privilege gets "permission denied".
-- Any other failure is a real one and is rethrown.
tryLink :: FilePath -> FilePath -> IO (Either String ())
tryLink target link = do
  r <- try (createFileLink target link) :: IO (Either IOException ())
  case r of
    Right () -> pure (Right ())
    Left e
      | isPermissionError e -> pure (Left ("cannot create a symbolic link here (" <> show e <> ")"))
      | otherwise -> throwIO e

-- | Create a symbolic link, or mark the example pending where this account may
-- not: the example is about what the resolver does with a link, not about
-- whether the platform lets a test make one.
linkOrPending :: FilePath -> FilePath -> IO ()
linkOrPending target link = tryLink target link >>= either pendingWith pure

-- | A listing is kept only where its folder can be stamped
-- ('LSP.L4.FolderListing.keepsListingOf': on Windows, a folder on NTFS or ReFS),
-- so an example that counts how often a folder was read is not true elsewhere:
-- each resolution reads the folder it asks about. It is pending there, as the
-- cache's own spec is. The examples' folders are made in the temporary folder.
whereKept :: IO () -> IO ()
whereKept act = do
  kept <- keepsListingOf =<< getTemporaryDirectory
  if kept then act else pendingWith "a folder's listing is not kept on this filesystem"

plant :: FilePath -> String -> IO FilePath
plant dir modName = do
  let p = dir </> modName <.> "l4"
  writeFile p ("-- planted by LibraryResolutionSpec\n`marker " <> modName <> "` MEANS TRUE\n")
  pure p

winnerFile :: LibraryResolution -> Maybe FilePath
winnerFile res = case res.winner of
  Just (_, FileCandidate _ p) -> Just p
  _                           -> Nothing

winnerIsEmbedded :: LibraryResolution -> Bool
winnerIsEmbedded res = case res.winner of
  Just (_, EmbeddedCandidate) -> True
  _                           -> False

-- | The near misses as (tier label, entry names), for assertions that should
-- not depend on the tier's index.
variantsByTier :: LibraryResolution -> [(Text, [FilePath])]
variantsByTier res = [ (lbl, es) | (_, FileCandidate lbl _, es) <- res.caseVariantsFound ]

-- | A case-INSENSITIVE disk, on any disk: a file "exists" when its folder has
-- an entry equal to it ignoring ASCII capitals, which is how the macOS and
-- Windows defaults answer. The listing is the real one. PR CI runs this suite
-- on Linux only, where the real disk is case-sensitive and so already refuses
-- what the case rule refuses; with this stand-in, the examples that use it
-- fail on Linux too when the rule is broken.
caseInsensitiveDisk :: LibraryProbe
caseInsensitiveDisk = realLibraryProbe { probeExists = exists }
  where
    exists p = do
      entries <- entriesOf (takeDirectory p)
      pure (any (\ e -> map toLower e == map toLower (takeFileName p)) entries)

-- | A case-SENSITIVE disk, on any disk: a file exists only when its folder has
-- an entry spelled exactly so, which is how Linux answers. On a Mac this is
-- what shows that a near miss does not depend on the disk's yes: there the
-- real disk says yes for every variant, so an example on the real disk cannot
-- tell a listing taken whatever the disk said from one taken only after a yes.
caseSensitiveDisk :: LibraryProbe
caseSensitiveDisk = realLibraryProbe { probeExists = exists }
  where
    exists p = elem (takeFileName p) <$> entriesOf (takeDirectory p)

entriesOf :: FilePath -> IO [FilePath]
entriesOf dir = either (const []) id <$> (try (listDirectory dir) :: IO (Either IOException [FilePath]))

spec :: Spec
spec = around withSandbox $
  describe "resolveLibrary (Option B′, specs/as-built/import-resolution.md)" $ do

    it "candidate order is env? > root > sibling > embedded > XDG > bundle" $ \sb -> do
      res <- resolveIn sb embeddedMod
      -- env unset: no env candidate, embedded present
      [ c | c@EmbeddedCandidate <- res.candidates ] `shouldSatisfy` (not . null)
      let labels = [ lbl | FileCandidate lbl _ <- res.candidates ]
      labels `shouldBe` ["project root", "importer-relative", "XDG data dir", "VSCode bundle"]
      -- embedded sits after the project-scoped tiers, before the ambient ones
      let tierOf c = case c of
            FileCandidate lbl _ -> lbl
            EmbeddedCandidate   -> "embedded"
      map tierOf res.candidates
        `shouldBe` ["project root", "importer-relative", "embedded", "XDG data dir", "VSCode bundle"]

    it "JL4_LIBRARY_PATH wins over everything and disables the embedded copy" $ \sb -> do
      p <- plant sb.envLibs embeddedMod
      _ <- plant sb.rootDir embeddedMod
      setEnv "JL4_LIBRARY_PATH" sb.envLibs
      res <- resolveIn sb embeddedMod
      res.hasExplicitPath `shouldBe` True
      winnerFile res `shouldBe` Just p
      [ c | c@EmbeddedCandidate <- res.candidates ] `shouldBe` []

    it "with JL4_LIBRARY_PATH set but empty, ambient tiers still resolve (no embedded fallback)" $ \sb -> do
      p <- plant sb.xdgLibs embeddedMod
      setEnv "JL4_LIBRARY_PATH" sb.envLibs  -- exists but has no copy
      res <- resolveIn sb embeddedMod
      winnerFile res `shouldBe` Just p

    it "a project-root copy outranks the embedded stdlib" $ \sb -> do
      p <- plant sb.rootDir embeddedMod
      res <- resolveIn sb embeddedMod
      winnerFile res `shouldBe` Just p

    it "an importer-relative copy outranks the embedded stdlib" $ \sb -> do
      p <- plant sb.siblingDir embeddedMod
      res <- resolveIn sb embeddedMod
      winnerFile res `shouldBe` Just p

    it "the embedded stdlib outranks an XDG copy (the §3.1 incident)" $ \sb -> do
      xdgPath <- plant sb.xdgLibs embeddedMod
      res <- resolveIn sb embeddedMod
      winnerIsEmbedded res `shouldBe` True
      -- the shadowed ambient copy is still reported as existing, so the
      -- shadow warning (Option E) has what it needs
      [ p | (_, FileCandidate _ p) <- res.existing ] `shouldBe` [xdgPath]

    it "an XDG copy still serves modules the embed does not carry" $ \sb -> do
      p <- plant sb.xdgLibs strayMod
      res <- resolveIn sb strayMod
      winnerFile res `shouldBe` Just p

    it "reports nothing found for an unknown module, listing the searched paths" $ \sb -> do
      res <- resolveIn sb strayMod
      res.winner `shouldSatisfy` isNothing
      res.existing `shouldBe` []
      -- root, sibling, XDG, bundle (embedded is not a filesystem path)
      length res.searchedPaths `shouldBe` 4

    it "symlinked XDG entries canonicalize to their real target" $ \sb -> do
      target <- plant sb.elsewhere strayMod
      let link = sb.xdgLibs </> strayMod <.> "l4"
      linkOrPending target link
      res <- resolveIn sb strayMod
      winnerFile res `shouldBe` Just link
      realWinner <- traverse canonicalizePath (winnerFile res)
      realTarget <- canonicalizePath target
      realWinner `shouldBe` Just realTarget

    -- The examples that need a symbolic link are marked pending where the account
    -- may not make one (Windows without the symlink privilege), instead of
    -- failing. This pins the path they take: a link made in a folder the account
    -- may not write to is reported, not thrown.
    it "reports a link it may not create, instead of throwing" $ \sb -> do
      target <- plant sb.elsewhere strayMod
      let locked = sb.elsewhere </> "locked"
          open' = setOwnerWritable True (setOwnerSearchable True (setOwnerReadable True emptyPermissions))
      createDirectoryIfMissing True locked
      setPermissions locked emptyPermissions
      r <- tryLink target (locked </> strayMod <.> "l4") `finally` setPermissions locked open'
      case r of
        Left why -> why `shouldContain` "cannot create a symbolic link"
        Right () -> pendingWith "this account can make a link in a read-only folder (root, or a platform that ignores the mode)"

    -- smucclaw/l4-ide#1080: capitals count in a module name, on every tier and
    -- every disk. Each example says whether it is evidence on Linux, where PR
    -- CI runs this suite: a real case-sensitive disk already refuses
    -- `dayDate.l4` beside `daydate.l4`, so an example that only checks the
    -- refusal against the real disk proves nothing there.
    describe "the case rule (#1080)" $ do
      let resolveWith probe sb modName =
            resolveLibraryWith probe AmbientLibraries sb.rootDir
              (Just (toNormalizedFilePath (sb.siblingDir </> "importer.l4"))) modName

      -- Linux evidence: the stand-in disk answers yes, as a Mac does.
      it "refuses a file the disk reports under other capitals, and names it as a near miss" $ \sb -> do
        _ <- plant sb.rootDir "zzcase"
        res <- resolveWith caseInsensitiveDisk sb "zzCase"
        res.winner `shouldSatisfy` isNothing
        res.existing `shouldBe` []
        variantsByTier res `shouldBe` [("project root", ["zzcase.l4"])]

      -- Linux evidence: the same stand-in, for the folder JL4_LIBRARY_PATH
      -- names, which is how `IMPORT dayDate` reached `daydate.l4` on a Mac.
      it "refuses it in the JL4_LIBRARY_PATH folder too" $ \sb -> do
        _ <- plant sb.envLibs "zzcase"
        setEnv "JL4_LIBRARY_PATH" sb.envLibs
        res <- resolveWith caseInsensitiveDisk sb "zzCase"
        res.winner `shouldSatisfy` isNothing
        variantsByTier res `shouldBe` [("$JL4_LIBRARY_PATH", ["zzcase.l4"])]

      -- Linux evidence: the stand-in, for a resolved import. The refused file
      -- is in neither the winner nor the copies the shadow warning compares.
      it "lets a lower tier win, and records the refused file above it" $ \sb -> do
        _ <- plant sb.siblingDir "Zzmod"
        xdgCopy <- plant sb.xdgLibs "zzmod"
        res <- resolveWith caseInsensitiveDisk sb "zzmod"
        winnerFile res `shouldBe` Just xdgCopy
        [ p | (_, FileCandidate _ p) <- res.existing ] `shouldBe` [xdgCopy]
        variantsByTier res `shouldBe` [("importer-relative", ["Zzmod.l4"])]

      -- Linux evidence: fully stubbed. HFS+ lists `café.l4` decomposed while
      -- the source spells it composed (measured 2026-11-21 on HFS+); that is the right
      -- file, correctly named, and must not be refused as a case variant.
      it "keeps a file whose listing spells the name in another Unicode normal form" $ \sb -> do
        let probe = LibraryProbe
              { probeExists  = \ _ -> pure True
              , probeListing = \ _ -> pure (Just (indexListing ["cafe\x301.l4"]))
              }
        res <- resolveWith probe sb "caf\xe9"
        winnerFile res `shouldBe` Just (sb.rootDir </> "caf\xe9.l4")
        res.caseVariantsFound `shouldBe` []

      -- Linux evidence: fully stubbed.
      it "keeps the disk's answer where the folder cannot be listed, and says so" $ \sb -> do
        let probe = LibraryProbe
              { probeExists  = \ p -> pure (takeDirectory p == sb.rootDir)
              , probeListing = \ _ -> pure Nothing
              }
        res <- resolveWith probe sb "zzCase"
        winnerFile res `shouldBe` Just (sb.rootDir </> "zzCase.l4")
        res.unlistedFolders `shouldBe` [sb.rootDir]

      -- Linux evidence: the real disk. The near miss comes from the listing,
      -- whatever the existence probe said (no on Linux, yes on a Mac), so the
      -- hint is the same on both.
      it "finds a near miss in the XDG store on any disk" $ \sb -> do
        _ <- plant sb.xdgLibs "zzcase"
        res <- resolveIn sb "zzCase"
        res.winner `shouldSatisfy` isNothing
        variantsByTier res `shouldBe` [("XDG data dir", ["zzcase.l4"])]

      -- Evidence on every OS: the case-sensitive stand-in says no for
      -- `zzCase.l4`, as Linux does, so the near miss must come from a listing
      -- taken whatever the disk said. Taken only after a yes, it would appear
      -- on a Mac and not on Linux, and so would the hint.
      it "finds the near miss on a disk that says no (as Linux does)" $ \sb -> do
        _ <- plant sb.xdgLibs "zzcase"
        res <- resolveWith caseSensitiveDisk sb "zzCase"
        res.winner `shouldSatisfy` isNothing
        variantsByTier res `shouldBe` [("XDG data dir", ["zzcase.l4"])]

      it "records the skipped variant above the winner on a disk that says no" $ \sb -> do
        _ <- plant sb.siblingDir "Zzmod"
        xdgCopy <- plant sb.xdgLibs "zzmod"
        res <- resolveWith caseSensitiveDisk sb "zzmod"
        winnerFile res `shouldBe` Just xdgCopy
        variantsByTier res `shouldBe` [("importer-relative", ["Zzmod.l4"])]

      -- Linux evidence: the real disk, and this shape: on a Mac the
      -- importer-relative `Zzmod.l4` used to win `IMPORT zzmod`; on Linux the
      -- XDG copy won silently. Both now record the skipped file.
      it "records a variant beside the importer above an exact XDG copy, on any disk" $ \sb -> do
        _ <- plant sb.siblingDir "Zzmod"
        xdgCopy <- plant sb.xdgLibs "zzmod"
        res <- resolveIn sb "zzmod"
        winnerFile res `shouldBe` Just xdgCopy
        variantsByTier res `shouldBe` [("importer-relative", ["Zzmod.l4"])]

      -- Linux evidence: no disk at all (the embedded names).
      it "names the embedded daydate for dayDate when the embedded tier is consulted" $ \sb -> do
        res <- resolveIn sb "dayDate"
        res.winner `shouldSatisfy` isNothing
        res.embeddedCaseVariants `shouldBe` ["daydate"]

      it "does not suggest an embedded module when JL4_LIBRARY_PATH hides the embedded tier" $ \sb -> do
        setEnv "JL4_LIBRARY_PATH" sb.envLibs
        res <- resolveIn sb "dayDate"
        res.embeddedCaseVariants `shouldBe` []

      it "names the embedded daydate under EmbeddedStdlibOnly too" $ \sb -> do
        res <- resolveInScope EmbeddedStdlibOnly sb "dayDate"
        res.winner `shouldSatisfy` isNothing
        res.embeddedCaseVariants `shouldBe` ["daydate"]

      -- Linux evidence: the real disk. A variant ranked below the winner could
      -- not have won under any rule, so it is not a near miss.
      it "ignores a variant below the winner" $ \sb -> do
        rootCopy <- plant sb.rootDir "zzmod"
        _ <- plant sb.xdgLibs "Zzmod"
        res <- resolveIn sb "zzmod"
        winnerFile res `shouldBe` Just rootCopy
        res.caseVariantsFound `shouldBe` []

      -- macOS and Windows evidence only: on Linux the real disk never reports
      -- the XDG `Zzmod.l4` for `zzmod`, so this passes there with or without
      -- the rule. On a Mac it is the shadow warning's input: a variant must not
      -- be listed as a copy of the module.
      it "does not count a variant below the winner as a copy (case-insensitive disks)" $ \sb -> do
        rootCopy <- plant sb.rootDir "zzmod"
        _ <- plant sb.xdgLibs "Zzmod"
        res <- resolveIn sb "zzmod"
        [ p | (_, FileCandidate _ p) <- res.existing ] `shouldBe` [rootCopy]

      -- `Zzself.l4` that
      -- writes `IMPORT zzself` must not be offered itself, since either
      -- suggested fix would make it import itself; it is set apart, so that
      -- the messages can say that a module cannot import itself. Linux
      -- evidence: the stand-in says yes, as a Mac does, and the file is still
      -- refused, still not a near miss, and still recognised as the importer.
      it "refuses the importing file under other capitals, and sets it apart from the near misses" $ \sb -> do
        self <- plant sb.siblingDir "Zzself"
        let resolveFrom probe = resolveLibraryWith probe AmbientLibraries sb.rootDir
              (Just (toNormalizedFilePath self)) "zzself"
        insensitive <- resolveFrom caseInsensitiveDisk
        insensitive.winner `shouldSatisfy` isNothing
        insensitive.caseVariantsFound `shouldBe` []
        insensitive.importerCaseVariant `shouldBe` Just "Zzself.l4"
        sensitive <- resolveFrom caseSensitiveDisk
        sensitive.caseVariantsFound `shouldBe` []
        sensitive.importerCaseVariant `shouldBe` Just "Zzself.l4"

      -- The same, where another file beside it IS a near miss: only the
      -- importer is left out. Linux evidence: the listing is stubbed and
      -- nothing is planted, because a case-insensitive disk cannot hold
      -- `Zzself.l4` and `ZZSELF.l4` side by side.
      it "still names another variant beside the importing file" $ \sb -> do
        let probe = LibraryProbe
              { probeExists  = \ _ -> pure False
              , probeListing = \ dir -> pure (Just (indexListing (if dir == sb.siblingDir then ["Zzself.l4", "ZZSELF.l4"] else [])))
              }
        res <- resolveLibraryWith probe AmbientLibraries sb.rootDir
          (Just (toNormalizedFilePath (sb.siblingDir </> "Zzself.l4"))) "zzself"
        variantsByTier res `shouldBe` [("importer-relative", ["ZZSELF.l4"])]
        res.importerCaseVariant `shouldBe` Just "Zzself.l4"

    -- The rules keep a folder's listing between the IMPORTs of a session
    -- ('LSP.L4.FolderListing'), for as long as the folder is the same and
    -- unchanged, so a listing is never older than the folder. Each example
    -- here lists a real folder through that cache, on a clock a minute ahead so
    -- that a folder made a moment ago counts as still, changes the folder, and
    -- resolves again with the same cache. The disk's own answer is the stand-in
    -- for a case-insensitive or a case-sensitive disk, so each runs on every
    -- operating system. Where an example changes a folder after it was listed,
    -- it waits just over a second first, because some filesystems keep times to
    -- the whole second.
    describe "a listing the session keeps follows its folder" $ do
      let importer sb = toNormalizedFilePath (sb.siblingDir </> "importer.l4")
          inRoot sb = toNormalizedFilePath (sb.rootDir </> "importer.l4")
          aSecond = threadDelay 1100000
          -- the disk, with its listings through one session's cache, and the
          -- folders it was asked to read, in order
          keeping disk = do
            cache <- newListingCache
            seen <- newIORef []
            let counted dir = modifyIORef' seen (dir :) >> readListing dir
                clock = (+ 60) <$> getPOSIXTime
            pure ( disk { probeListing = cachedListingWith clock counted cache }
                 , reverse <$> readIORef seen )
          resolveFrom probe sb who m =
            resolveLibraryWith probe AmbientLibraries sb.rootDir (Just (who sb)) m

      -- Six imports of the embedded standard library, none of which has a copy
      -- or a variant anywhere on disk: a resolution lists the folders of the
      -- tiers above the embedded copy, and the session reads each once.
      it "reads the project folder and the importer's folder once, for six imports that resolve to the standard library" $ \ sb -> whereKept do
        (probe, listed) <- keeping caseSensitiveDisk
        forM_ ["prelude", "daydate", "math", "time", "currency", "jurisdiction"] $ \ m -> do
          res <- resolveFrom probe sb importer m
          winnerIsEmbedded res `shouldBe` True
          res.caseVariantsFound `shouldBe` []
        sort <$> listed `shouldReturn` sort [sb.rootDir, sb.siblingDir]

      -- The same through the rules that `l4 check` runs (the oneshot path):
      -- three rules resolve every IMPORT of the file, and they share the one
      -- cache of the session. A cache made afresh for each resolution, which the
      -- examples above cannot tell from this one, reads the folder of the file
      -- once for each of them. The folder must have been still for two seconds
      -- by the real clock before its listing is kept, so the example waits.
      it "reads each folder once for a whole check of a file with six standard-library imports" $ \ _ -> whereKept do
        let stdlibImports = ["prelude", "daydate", "math", "time", "currency", "jurisdiction"]
        withTree "listing" [("main", T.unlines (["IMPORT " <> T.pack m | m <- stdlibImports] <> ["", "x MEANS 1", ""]))] \ dir -> do
          threadDelay 2200000
          seen <- newIORef []
          let probe = realLibraryProbe { probeListing = \ d -> modifyIORef' seen (d :) >> readListing d }
          evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
          (_, diags, _) <- oneshotL4ActionAndDiagnosticsOn probe AmbientLibraries evalConfig (dir </> "main.l4") \ nfp -> do
            _ <- Shake.addVirtualFileFromFS nfp
            Shake.use TypeCheck (normalizedFilePathToUri nfp)
          -- every import resolved, so the listings are those of the resolutions
          [ d.fdLspDiagnostic._message | d <- diags, "not found" `T.isInfixOf` T.toLower d.fdLspDiagnostic._message ] `shouldBe` []
          listed <- reverse <$> readIORef seen
          dir `shouldSatisfy` (`elem` listed)
          listed `shouldBe` nub listed

      -- A kept listing is folded once. Each of the three rules that resolve an
      -- IMPORT asks about the importer's folder, and answering compares the
      -- asked name with every entry under full case folding, so a listing that
      -- is folded again at each question costs the number of entries, times
      -- their length, times the number of questions. Measured 2026-12-12 on a
      -- Mac (GHC 9.10.3), for six standard-library imports and 3,000 names of
      -- 150 characters: 47 KB allocated for each name when the folder is folded
      -- at each question (46,660 bytes), and 7 to 10 KB when it is folded once
      -- for as long as its listing is kept (8,361 bytes in a run of this example
      -- alone; 6,985, 9,293, 10,036 and 10,189 in four runs of the whole suite).
      -- The example checks one file in a folder of its own and in a folder
      -- beside 3,000 such names, both still for two seconds, and bounds the
      -- difference, less one read of each folder, at 25 KB a name. The read is
      -- left out because what it costs is the platform's: on Windows
      -- 'listDirectory' alone allocates 59 KB for each such name, more than
      -- the bound, and folding and indexing it 2.8 KB (measured 2026-12-20,
      -- GHC 9.10.2, Windows 11, where the check beside the names allocated
      -- 59,452 bytes a name with the read in: one read and one fold). It
      -- reads the bytes the runtime allocated
      -- (the suite runs with +RTS -T) and not a count of folds, so that it fails
      -- for a listing whose names are folded at each question; it says nothing
      -- about a comparison that allocates little, such as one that stops at the
      -- first difference. It goes through the rules, so that it fails for a
      -- cache that keeps the entries and not their index.
      it "folds a kept listing once, not once for each import that looks in it" $ \ _ -> whereKept do
        enabled <- getRTSStatsEnabled
        if not enabled then pendingWith "the runtime's statistics are off (+RTS -T)" else do
          let stdlibImports = ["prelude", "daydate", "math", "time", "currency", "jurisdiction"]
              source = T.unlines (["IMPORT " <> T.pack m | m <- stdlibImports] <> ["", "x MEANS 1", ""])
              names = 3000 :: Int
              bytesPerName = 25000 :: Integer
              nameOf i = take 147 (("Case-" <> show i <> "-") <> repeat 'x') <> ".l4"
              bytesOfCheck dir = do
                bytesBefore <- allocated_bytes <$> getRTSStats
                evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
                (_, diags, _) <- oneshotL4ActionAndDiagnosticsOn realLibraryProbe AmbientLibraries evalConfig (dir </> "main.l4") \ nfp -> do
                  _ <- Shake.addVirtualFileFromFS nfp
                  Shake.use TypeCheck (normalizedFilePathToUri nfp)
                bytesAfter <- allocated_bytes <$> getRTSStats
                -- every import resolved, so the cost is that of resolving them
                [ d.fdLspDiagnostic._message | d <- diags, "not found" `T.isInfixOf` T.toLower d.fdLspDiagnostic._message ] `shouldBe` []
                pure (fromIntegral (bytesAfter - bytesBefore) :: Integer)
              -- one read of the folder, every name in full
              bytesOfRead dir = do
                bytesBefore <- allocated_bytes <$> getRTSStats
                _ <- evaluate . force =<< readFolder dir
                bytesAfter <- allocated_bytes <$> getRTSStats
                pure (fromIntegral (bytesAfter - bytesBefore) :: Integer)
          withTree "fold-alone" [("main", source)] \ alone ->
            withTree "fold-crowded" [("main", source)] \ crowded -> do
              forM_ [1 .. names] \ i -> writeFile (crowded </> nameOf i) ""
              threadDelay 2200000
              bytesAlone <- bytesOfCheck alone
              bytesCrowded <- bytesOfCheck crowded
              readAlone <- bytesOfRead alone
              readCrowded <- bytesOfRead crowded
              let beyondRead = (bytesCrowded - readCrowded) - (bytesAlone - readAlone)
              putStrLn ("      allocated: " <> show bytesAlone <> " alone, " <> show bytesCrowded <> " beside " <> show names <> " names, " <> show ((bytesCrowded - bytesAlone) `div` fromIntegral names) <> " bytes a name, " <> show (beyondRead `div` fromIntegral names) <> " beyond a read of the folder")
              beyondRead `shouldSatisfy` (< bytesPerName * fromIntegral names)

      -- The warning for a file passed over because of its capitals, through the
      -- rules and a kept listing. On a disk that says no to `math.l4` beside
      -- `Math.l4` the listing is the only evidence there is, so this is the
      -- check where the warning comes from the one listing that the three rules
      -- share, and not from a fresh read: once, with the text that
      -- SkippedVariantDiagnosticSpec pins for a folder that was just made, and
      -- the folder read once. The disk is stood in for, so this runs on every
      -- operating system.
      it "gives the skipped-variant warning once for a whole check, from the kept listing, on a disk that says no" $ \ _ -> whereKept do
        withTree "listing-skipped" [("Math", "DECIDE siblingMarker IS 11\n"), ("main", "IMPORT math\n#EVAL 1 PLUS 1\n")] \ dir -> do
          threadDelay 2200000
          seen <- newIORef []
          let probe = caseSensitiveDisk { probeListing = \ d -> modifyIORef' seen (d :) >> readListing d }
          evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
          (_, diags, _) <- oneshotL4ActionAndDiagnosticsOn probe AmbientLibraries evalConfig (dir </> "main.l4") \ nfp -> do
            _ <- Shake.addVirtualFileFromFS nfp
            Shake.use TypeCheck (normalizedFilePathToUri nfp)
          let said = [ d.fdLspDiagnostic._message | d <- diags, "did not use `Math.l4`" `T.isInfixOf` d.fdLspDiagnostic._message ]
          length said `shouldBe` 1
          listed <- reverse <$> readIORef seen
          dir `shouldSatisfy` (`elem` listed)
          listed `shouldBe` nub listed

      -- The skipped variant is told from the listing whatever the disk said, so
      -- it is told from the kept listing too, on a disk that says no.
      it "still records the skipped variant above the winner, from a kept listing, on a disk that says no" $ \ sb -> do
        _ <- plant sb.siblingDir "Zzmod"
        xdgCopy <- plant sb.xdgLibs "zzmod"
        (probe, listed) <- keeping caseSensitiveDisk
        forM_ [1, 2 :: Int] $ \ _ -> do
          res <- resolveFrom probe sb importer "zzmod"
          winnerFile res `shouldBe` Just xdgCopy
          variantsByTier res `shouldBe` [("importer-relative", ["Zzmod.l4"])]
        whereKept $ length . filter (== sb.siblingDir) <$> listed `shouldReturn` 1

      -- Created: a variant on a case-sensitive disk, where the disk says no to
      -- every spelling but the exact one and so agrees with the old listing.
      it "sees a variant created since the folder was listed (case-sensitive disk)" $ \ sb -> do
        (probe, _) <- keeping caseSensitiveDisk
        first <- resolveFrom probe sb inRoot "zzmod"
        variantsByTier first `shouldBe` []
        aSecond
        _ <- plant sb.rootDir "Zzmod"
        second <- resolveFrom probe sb inRoot "zzmod"
        second.winner `shouldSatisfy` isNothing
        variantsByTier second `shouldBe` [("project root", ["Zzmod.l4"]), ("importer-relative", ["Zzmod.l4"])]

      -- Deleted: the disk says the exact name is not there and so did the old
      -- listing, and the hint went on naming a file that was gone.
      forM_ [("case-insensitive", caseInsensitiveDisk), ("case-sensitive", caseSensitiveDisk)] $ \ (kind, disk) ->
        it ("sees a variant deleted since the folder was listed (" <> kind <> " disk)") $ \ sb -> do
          p <- plant sb.rootDir "Rates"
          (probe, _) <- keeping disk
          first <- resolveFrom probe sb inRoot "rates"
          variantsByTier first `shouldBe` [("project root", ["Rates.l4"]), ("importer-relative", ["Rates.l4"])]
          aSecond
          removeFile p
          second <- resolveFrom probe sb inRoot "rates"
          variantsByTier second `shouldBe` []

      -- Renamed to other capitals, away from the spelling the IMPORT asks for,
      -- on a disk that ignores capitals: the disk says yes to `rates.l4` before
      -- and after, and the old listing still had it.
      it "refuses a file renamed to other capitals since the folder was listed (case-insensitive disk)" $ \ sb -> do
        p <- plant sb.rootDir "rates"
        (probe, _) <- keeping caseInsensitiveDisk
        first <- resolveFrom probe sb inRoot "rates"
        winnerFile first `shouldBe` Just p
        aSecond
        renameFile p (sb.rootDir </> "Rates.l4")
        second <- resolveFrom probe sb inRoot "rates"
        second.winner `shouldSatisfy` isNothing
        variantsByTier second `shouldBe` [("project root", ["Rates.l4"]), ("importer-relative", ["Rates.l4"])]

      -- The rules that resolve an IMPORT meet one listing, so they give one
      -- answer: GetImports (what the file imports, an unresolved one standing
      -- for the importing file itself) and GetImportEdges (the same without the
      -- unresolved ones) are read for two files that write `IMPORT rates`, one
      -- before `rates.l4` is renamed to `Rates.l4` and one after, in one
      -- session, on a disk that ignores capitals. The first resolves; the
      -- second is refused by both, and says so in one diagnostic. A listing
      -- that is not read again after the rename gives the second file the
      -- first's answer, since the disk says yes to `rates.l4` either way.
      it "gives the rules one answer to an import after the folder changed" $ \ _ -> whereKept do
        let importsRates = "IMPORT rates\n\nx MEANS 1\n"
        withTree "rules-after-rename" [("a", importsRates), ("b", importsRates), ("rates", "`rates marker` MEANS TRUE\n")] \ dir -> do
          threadDelay 2200000
          evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
          let asked file = do
                let nfp = toNormalizedFilePath (dir </> file <.> "l4")
                    uri = normalizedFilePathToUri nfp
                _ <- Shake.addVirtualFileFromFS nfp
                imports <- Shake.use GetImports uri
                edges <- Shake.use GetImportEdges uri
                pure (uri, [ r.moduleUri | r <- fromMaybe [] imports ], [ u | (_, u) <- fromMaybe [] edges ])
          (_, diags, (uriA, importsA, edgesA, uriB, importsB, edgesB)) <-
            oneshotL4ActionAndDiagnosticsOn caseInsensitiveDisk AmbientLibraries evalConfig (dir </> "a.l4") \ _ -> do
              (uriA', importsA', edgesA') <- asked "a"
              liftIO $ do
                threadDelay 1100000
                renameFile (dir </> "rates.l4") (dir </> "Rates.l4")
              (uriB', importsB', edgesB') <- asked "b"
              pure (uriA', importsA', edgesA', uriB', importsB', edgesB')
          -- before the rename: one import, resolved, and the same by both rules
          length edgesA `shouldBe` 1
          importsA `shouldBe` edgesA
          importsA `shouldNotBe` [uriA]
          -- after it: refused by both, GetImports with the placeholder
          edgesB `shouldBe` []
          importsB `shouldBe` [uriB]
          length [ () | d <- diags, "I could not find a module with this name: rates" `T.isInfixOf` d.fdLspDiagnostic._message ] `shouldBe` 1

    -- A host that serves uploaded bundles must not let its own files or
    -- environment replace the stdlib (jl4-service). Every tier but the embedded
    -- copy is switched off, whatever is planted where.
    describe "EmbeddedStdlibOnly" $ do
      it "ignores JL4_LIBRARY_PATH, the project root, the importer's directory and the XDG store" $ \sb -> do
        _ <- plant sb.envLibs embeddedMod
        _ <- plant sb.rootDir embeddedMod
        _ <- plant sb.siblingDir embeddedMod
        _ <- plant sb.xdgLibs embeddedMod
        setEnv "JL4_LIBRARY_PATH" sb.envLibs
        res <- resolveInScope EmbeddedStdlibOnly sb embeddedMod
        winnerIsEmbedded res `shouldBe` True
        res.candidates `shouldBe` [EmbeddedCandidate]
        res.searchedPaths `shouldBe` []
        res.tiersInOrder `shouldBe` [EmbeddedCandidate]
        -- the variable is set but this scope does not read it, so the embed
        -- is consulted and the logs take the ordinary (unpinned) form
        res.hasExplicitPath `shouldBe` False

      it "does not find a module the embed lacks, even where the ambient tiers hold one" $ \sb -> do
        _ <- plant sb.rootDir strayMod
        _ <- plant sb.xdgLibs strayMod
        res <- resolveInScope EmbeddedStdlibOnly sb strayMod
        res.winner `shouldSatisfy` isNothing
        res.existing `shouldBe` []

    describe "distinctCopies" $ do
      it "keeps a file once when two tiers name it, at the rank of the first" $ \sb -> do
        p <- plant sb.rootDir embeddedMod
        let existing = [(1, FileCandidate "project root" p), (2, FileCandidate "importer-relative" p), (3, EmbeddedCandidate)]
        distinctCopies existing `shouldReturn` [(1, FileCandidate "project root" p), (3, EmbeddedCandidate)]

      it "merges a symlink with its target" $ \sb -> do
        target <- plant sb.elsewhere strayMod
        let link = sb.xdgLibs </> strayMod <.> "l4"
        linkOrPending target link
        let existing = [(1, FileCandidate "project root" target), (2, FileCandidate "XDG data dir" link)]
        distinctCopies existing `shouldReturn` [(1, FileCandidate "project root" target)]

      it "keeps two different files, and never merges the embed with a file" $ \sb -> do
        a <- plant sb.rootDir strayMod
        b <- plant sb.siblingDir strayMod
        let existing = [(1, FileCandidate "project root" a), (2, FileCandidate "importer-relative" b), (3, EmbeddedCandidate)]
        distinctCopies existing `shouldReturn` existing
