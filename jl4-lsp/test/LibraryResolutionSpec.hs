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

import Control.Concurrent (ThreadId, forkIO, killThread, threadDelay, yield)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Exception (ErrorCall (..), IOException, bracket, finally, throwIO, try)
import Control.Monad (forM, forM_, void)
import Data.Char (toLower)
import Data.IORef (atomicModifyIORef', modifyIORef', newIORef, readIORef)
import Data.List (nub, sort)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust, isNothing)
import Data.Text (Text)
import qualified Data.Text as T
import System.Directory
  ( canonicalizePath
  , createDirectoryIfMissing
  , createFileLink
  , emptyPermissions
  , getTemporaryDirectory
  , listDirectory
  , removePathForcibly
  , setOwnerReadable
  , setOwnerSearchable
  , setOwnerWritable
  , setPermissions
  )
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.FilePath ((</>), (<.>), takeDirectory, takeFileName)
import GHC.Conc (BlockReason (..), ThreadStatus (..), threadStatus)
import System.IO.Error (isPermissionError)
import System.Timeout (timeout)

import Language.LSP.Protocol.Types (Diagnostic (..), normalizedFilePathToUri, toNormalizedFilePath)
import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.TracePolicy (lspDefaultPolicy)
import LSP.Core.Types.Diagnostics (FileDiagnostic (..))
import qualified LSP.Core.Shake as Shake
import LSP.L4.Oneshot (oneshotL4ActionAndDiagnosticsOn)
import LSP.L4.Rules
  ( LibraryCandidate (..)
  , LibraryProbe (..)
  , LibraryResolution (..)
  , LibraryScope (..)
  , distinctCopies
  , KeptListing (..)
  , listingCacheFor
  , newListingCache
  , readFolder
  , rereadFolder
  , restartListingPass
  , pattern TypeCheck
  , realLibraryProbe
  , resolveLibrary
  , resolveLibraryFor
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

-- | Wait for a step that a correct 'readFolder' or 'rereadFolder' always
-- completes, for at most 30 seconds (the examples that use it finish in
-- milliseconds). Without a bound, a fault in them (a listing that said
-- 'Nothing' and is not forgotten, so that every later reader retries for ever
-- on a thread that keeps running; a slot that is never filled) would hang the
-- suite instead of failing it. The failure names what was waited for.
withinLimit :: HasCallStack => String -> IO a -> IO a
withinLimit = withinSeconds 30

-- | 'withinLimit' for a number of seconds. 'spec' uses it for a whole example,
-- as the bound of last resort: every example that resolves two imports against
-- one cache can hang the same way, and not all of them wait on something that
-- 'withinLimit' names.
withinSeconds :: HasCallStack => Int -> String -> IO a -> IO a
withinSeconds secs what act = timeout (secs * 1000000) act >>= \case
  Just a -> pure a
  Nothing -> expectationFailure ("gave up after " <> show secs <> " seconds waiting for " <> what) >> throwIO (ErrorCall what)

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
spec = around (\ runExample -> withSandbox \ sb -> withinSeconds 60 "the example to finish" (runExample sb)) $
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
              , probeListing = \ _ -> pure (Just ["cafe\x301.l4"])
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
              , probeListing = \ dir -> pure (Just (if dir == sb.siblingDir then ["Zzself.l4", "ZZSELF.l4"] else []))
              }
        res <- resolveLibraryWith probe AmbientLibraries sb.rootDir
          (Just (toNormalizedFilePath (sb.siblingDir </> "Zzself.l4"))) "zzself"
        variantsByTier res `shouldBe` [("importer-relative", ["ZZSELF.l4"])]
        res.importerCaseVariant `shouldBe` Just "Zzself.l4"

    -- The cost of a large project folder: every import of a file asks about
    -- the project's own folder, and listing a folder of tens of thousands of
    -- files for each of dozens of resolutions made `l4 check` several times
    -- slower. A pass reads a folder once. The counts are of listings, not of
    -- time, so they hold on a slow or a busy machine.
    describe "a resolution pass reads each folder once" $ do
      -- A probe that records each folder it is asked to list.
      let counting inner = do
            seen <- newIORef []
            pure ( inner { probeListing = \ dir -> modifyIORef' seen (dir :) >> inner.probeListing dir }
                 , reverse <$> readIORef seen )
          importer sb = toNormalizedFilePath (sb.siblingDir </> "importer.l4")
          -- Six imports of the embedded standard library, none of which has a
          -- copy or a variant anywhere on disk.
          stdlibImports = ["prelude", "daydate", "math", "time", "currency", "jurisdiction"]
          inPass probe cache sb = resolveLibraryFor probe cache AmbientLibraries sb.rootDir
            (Just (importer sb)) (Just (importer sb))
          summary res =
            ( res.winner, res.existing, res.caseVariantsFound, res.importerCaseVariant
            , res.embeddedCaseVariants, res.unlistedFolders )

      it "lists the project folder and the importer's folder once, for six imports that resolve to the standard library" $ \sb -> do
        (probe, listed) <- counting caseSensitiveDisk
        cache <- newListingCache
        forM_ stdlibImports $ \ m -> do
          res <- inPass probe cache sb m
          winnerIsEmbedded res `shouldBe` True
          res.caseVariantsFound `shouldBe` []
        sort <$> listed `shouldReturn` sort [sb.rootDir, sb.siblingDir]

      -- The same through the rules that `l4 check` runs (the oneshot path):
      -- three rules resolve every IMPORT of the file, and they share the one
      -- cache of the session. A cache made afresh for each resolution, which the
      -- examples above cannot tell from this one, lists the folder of the file
      -- dozens of times for this file.
      it "lists each folder once for a whole check of a file with six standard-library imports" $ \ _ ->
        withTree "listing" [("main", T.unlines (["IMPORT " <> T.pack m | m <- stdlibImports] <> ["", "x MEANS 1", ""]))] \ dir -> do
          (probe, listed) <- counting realLibraryProbe
          evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
          (_, diags, _) <- oneshotL4ActionAndDiagnosticsOn probe AmbientLibraries evalConfig (dir </> "main.l4") \ nfp -> do
            _ <- Shake.addVirtualFileFromFS nfp
            Shake.use TypeCheck (normalizedFilePathToUri nfp)
          -- every import resolved, so the listings are those of the resolutions
          [ d.fdLspDiagnostic._message | d <- diags, "not found" `T.isInfixOf` T.toLower d.fdLspDiagnostic._message ] `shouldBe` []
          seen <- listed
          dir `shouldSatisfy` (`elem` seen)
          seen `shouldBe` nub seen

      it "lists again for each import when each is a pass of its own" $ \sb -> do
        (probe, listed) <- counting caseSensitiveDisk
        forM_ stdlibImports $ \ m ->
          resolveLibraryWith probe AmbientLibraries sb.rootDir (Just (importer sb)) m
        length <$> listed `shouldReturn` 2 * length stdlibImports

      it "gives the answers it gave when each import was a pass of its own, on either kind of disk" $ \sb -> do
        _ <- plant sb.siblingDir "Zzmod"
        _ <- plant sb.xdgLibs "zzmod"
        _ <- plant sb.rootDir "zzcase"
        self <- plant sb.siblingDir "Zzself"
        let asked = ["zzmod", "zzCase", "zzself", "prelude", "dayDate", "zz-l4-libres-spec-not-embedded"]
        forM_ [caseInsensitiveDisk, caseSensitiveDisk] $ \ probe -> do
          shared <- newListingCache
          together <- forM asked $ \ m ->
            summary <$> resolveLibraryFor probe shared AmbientLibraries sb.rootDir
              (Just (toNormalizedFilePath self)) (Just (toNormalizedFilePath self)) m
          alone <- forM asked $ \ m ->
            summary <$> resolveLibraryWith probe AmbientLibraries sb.rootDir
              (Just (toNormalizedFilePath self)) m
          together `shouldBe` alone

      -- The lifetime is the pass. A cache that outlived it would not see a
      -- file added or renamed since, and nothing would say so.
      it "does not see a file added after the pass read the folder, and the next pass does" $ \sb -> do
        _ <- plant sb.xdgLibs "zzmod"
        (probe, _) <- counting caseSensitiveDisk
        first <- newListingCache
        firstRead <- inPass probe first sb "zzmod"
        variantsByTier firstRead `shouldBe` []
        _ <- plant sb.siblingDir "Zzmod"
        sameCache <- inPass probe first sb "zzmod"
        variantsByTier sameCache `shouldBe` []
        second <- newListingCache
        nextPass <- inPass probe second sb "zzmod"
        variantsByTier nextPass `shouldBe` [("importer-relative", ["Zzmod.l4"])]

      -- The rules hold one cache for each Shake session: the command line's
      -- whole run, and a language server's time between two edits.
      it "keeps one cache for a session and starts a new one for the next session" $ \sb -> do
        (probe, listed) <- counting caseSensitiveDisk
        held <- newListingCache >>= \ c -> newIORef (-1, c)
        let inSession generation m = do
              cache <- listingCacheFor held generation
              inPass probe cache sb m
        _ <- inSession 2 "prelude"
        _ <- inSession 2 "math"
        length <$> listed `shouldReturn` 2
        _ <- inSession 4 "daydate"
        length <$> listed `shouldReturn` 4

      -- A host that never starts a new session (jl4-repl) starts a pass itself.
      it "starts a new pass when the host says so, within one session" $ \sb -> do
        (probe, listed) <- counting caseSensitiveDisk
        held <- newListingCache >>= \ c -> newIORef (-1, c)
        let inSession generation m = do
              cache <- listingCacheFor held generation
              inPass probe cache sb m
        _ <- inSession 2 "prelude"
        _ <- inSession 2 "math"
        length <$> listed `shouldReturn` 2
        restartListingPass held
        _ <- inSession 2 "daydate"
        length <$> listed `shouldReturn` 4

    -- The listing kept for a pass can be older than the disk: the language
    -- server does not handle `workspace/didChangeWatchedFiles`, so a file
    -- created or renamed outside the editor reaches the next resolution of the
    -- same session unannounced. Where the disk's answer and the kept listing
    -- contradict each other about the exact entry, the folder is listed again.
    -- The disks here are held in memory, so that one example can hold both
    -- `Zzmod.l4` and `zzmod.l4`, which a case-insensitive disk cannot, and so
    -- that every example runs on every operating system.
    describe "a kept listing that the disk contradicts is read again" $ do
      let importer sb = toNormalizedFilePath (sb.siblingDir </> "importer.l4")
          inPass probe cache sb = resolveLibraryFor probe cache AmbientLibraries sb.rootDir
            (Just (importer sb)) (Just (importer sb))
          -- the disk, as a map from folder to entries; a folder not in it is empty
          memoryDisk insensitive ref = LibraryProbe
            { probeExists = \ p -> do
                folders <- readIORef ref
                let wanted = takeFileName p
                    same e = if insensitive then map toLower e == map toLower wanted else e == wanted
                pure (any same (Map.findWithDefault [] (takeDirectory p) folders))
            , probeListing = \ dir -> Just . Map.findWithDefault [] dir <$> readIORef ref
            }
          counting inner = do
            seen <- newIORef []
            pure ( inner { probeListing = \ dir -> modifyIORef' seen (dir :) >> inner.probeListing dir }
                 , reverse <$> readIORef seen )
          withDisk insensitive entries act = \ sb -> do
            ref <- newIORef (Map.fromList (entries sb))
            (probe, listings) <- counting (memoryDisk insensitive ref)
            cache <- newListingCache
            act sb ref probe listings cache
          setFolder ref dir es = modifyIORef' ref (Map.insert dir es)
          rootOnly es sb = [(sb.rootDir, es), (sb.siblingDir, [])]
          timesListed dir = length . filter (== dir)

      forM_ [("case-insensitive", True), ("case-sensitive", False)] $ \ (kind, insensitive) -> describe kind $ do
        -- Created: nothing there at the first resolution; `zzmod.l4` and
        -- `Zzother.l4` are there at the second. The kept listing has neither.
        it "sees a file created since the folder was listed" $ withDisk insensitive (rootOnly ["main.l4"]) $ \ sb ref probe listings cache -> do
          first <- inPass probe cache sb "zzmod"
          first.winner `shouldSatisfy` isNothing
          setFolder ref sb.rootDir ["main.l4", "zzmod.l4", "Zzother.l4"]
          created <- inPass probe cache sb "zzmod"
          winnerFile created `shouldBe` Just (sb.rootDir </> "zzmod.l4")
          other <- inPass probe cache sb "zzother"
          other.winner `shouldSatisfy` isNothing
          variantsByTier other `shouldBe` [("project root", ["Zzother.l4"])]
          -- the project folder was read three times when the disk accepts any
          -- capitals, because `zzother` keeps disagreeing with its listing, and
          -- twice when it does not
          timesListed sb.rootDir <$> listings `shouldReturn` (if insensitive then 3 else 2)

        -- Renamed to the capitals the hint named: the listing still has
        -- `Rates.l4`, and the disk now has `rates.l4`. On a case-insensitive
        -- disk the three rules that resolve each IMPORT have already disagreed
        -- with the listing three times before the rename.
        it "sees a file renamed to the capitals the import asks for" $ withDisk insensitive (rootOnly ["Rates.l4"]) $ \ sb ref probe _ cache -> do
          forM_ [1 .. 3 :: Int] $ \ _ -> do
            refused <- inPass probe cache sb "rates"
            refused.winner `shouldSatisfy` isNothing
            variantsByTier refused `shouldBe` [("project root", ["Rates.l4"])]
          setFolder ref sb.rootDir ["rates.l4"]
          renamed <- inPass probe cache sb "rates"
          winnerFile renamed `shouldBe` Just (sb.rootDir </> "rates.l4")
          renamed.caseVariantsFound `shouldBe` []

        -- The importer's folder is the project folder, as it is from the
        -- command line: one resolution that finds the disk and the listing
        -- disagreeing about a folder it has just read does not read it again.
        it "does not read again a folder that this resolution has just read" $ withDisk insensitive (\ sb -> [(sb.rootDir, ["Rates.l4"])]) $ \ sb _ probe listings cache -> do
          let inRoot = toNormalizedFilePath (sb.rootDir </> "importer.l4")
          res <- resolveLibraryFor probe cache AmbientLibraries sb.rootDir (Just inRoot) (Just inRoot) "rates"
          res.winner `shouldSatisfy` isNothing
          timesListed sb.rootDir <$> listings `shouldReturn` 1

      -- Deleted. Only a case-sensitive disk holds `zzmod.l4` and `Zzmod.l4`
      -- side by side. With `zzmod.l4` gone the listing's exact entry hides the
      -- variant, so the near miss is missing until the folder is read again.
      it "sees a file deleted since the folder was listed (case-sensitive)" $ withDisk False (rootOnly ["zzmod.l4", "Zzmod.l4"]) $ \ sb ref probe _ cache -> do
        first <- inPass probe cache sb "zzmod"
        winnerFile first `shouldBe` Just (sb.rootDir </> "zzmod.l4")
        setFolder ref sb.rootDir ["Zzmod.l4"]
        gone <- inPass probe cache sb "zzmod"
        gone.winner `shouldSatisfy` isNothing
        variantsByTier gone `shouldBe` [("project root", ["Zzmod.l4"])]

      it "sees a file deleted since the folder was listed (case-insensitive)" $ withDisk True (rootOnly ["zzmod.l4"]) $ \ sb ref probe listings cache -> do
        first <- inPass probe cache sb "zzmod"
        winnerFile first `shouldBe` Just (sb.rootDir </> "zzmod.l4")
        setFolder ref sb.rootDir []
        gone <- inPass probe cache sb "zzmod"
        gone.winner `shouldSatisfy` isNothing
        timesListed sb.rootDir <$> listings `shouldReturn` 2

      -- A listing that keeps disagreeing with the disk costs one more read for
      -- each resolution after the first: the folder holds `Math.l4`, and the
      -- disk says yes to `math.l4`.
      it "reads a folder again at each later resolution while the disk and the listing disagree" $ withDisk True (rootOnly ["Math.l4"]) $ \ sb _ probe listings cache -> do
        forM_ [1 .. 5 :: Int] $ \ _ -> void (inPass probe cache sb "math")
        timesListed sb.rootDir <$> listings `shouldReturn` 5
        timesListed sb.siblingDir <$> listings `shouldReturn` 1

      -- No disagreement, no extra read: the six imports of the first example.
      it "reads nothing again when the disk and the listing agree" $ withDisk False (rootOnly ["main.l4"]) $ \ sb _ probe listings cache -> do
        forM_ ["prelude", "daydate", "math", "time", "currency", "jurisdiction"] $ \ m -> void (inPass probe cache sb m)
        sort <$> listings `shouldReturn` sort [sb.rootDir, sb.siblingDir]

      -- A limit that is stated: a variant created on a case-sensitive disk,
      -- where the disk says no to every other spelling, agrees with the
      -- listing about the exact entry, so nothing prompts a second read.
      it "does not see a variant created on a case-sensitive disk until the next pass" $ withDisk False (rootOnly ["main.l4"]) $ \ sb ref probe _ cache -> do
        _ <- inPass probe cache sb "zzmod"
        setFolder ref sb.rootDir ["main.l4", "Zzmod.l4"]
        stale <- inPass probe cache sb "zzmod"
        variantsByTier stale `shouldBe` []
        fresh <- newListingCache
        next <- inPass probe fresh sb "zzmod"
        variantsByTier next `shouldBe` [("project root", ["Zzmod.l4"])]

      -- The same limit from the other side, on either kind of disk: a variant
      -- deleted after the folder was listed. The disk says the exact name is
      -- not there and so does the listing, so nothing prompts a second read,
      -- and the hint goes on naming a file that is gone.
      forM_ [("case-insensitive", True), ("case-sensitive", False)] $ \ (kind, insensitive) ->
        it ("does not see a variant deleted since the folder was listed until the next pass (" <> kind <> ")") $ withDisk insensitive (rootOnly ["Rates.l4"]) $ \ sb ref probe _ cache -> do
          first <- inPass probe cache sb "rates"
          variantsByTier first `shouldBe` [("project root", ["Rates.l4"])]
          setFolder ref sb.rootDir []
          stale <- inPass probe cache sb "rates"
          variantsByTier stale `shouldBe` [("project root", ["Rates.l4"])]
          fresh <- newListingCache
          next <- inPass probe fresh sb "rates"
          variantsByTier next `shouldBe` []

    -- What a pass costs and what it still misses, each as a number or an
    -- answer, so that the sentences in the specs about them are pinned. The
    -- importer is in the project folder, as it is from the command line.
    describe "a lasting disagreement between the disk and a kept listing" $ do
      let inRoot sb = toNormalizedFilePath (sb.rootDir </> "importer.l4")
          cliPass probe cache sb = resolveLibraryFor probe cache AmbientLibraries sb.rootDir
            (Just (inRoot sb)) (Just (inRoot sb))
          memoryDisk' insensitive ref = LibraryProbe
            { probeExists = \ p -> do
                folders <- readIORef ref
                let wanted = takeFileName p
                    same e = if insensitive then map toLower e == map toLower wanted else e == wanted
                pure (any same (Map.findWithDefault [] (takeDirectory p) folders))
            , probeListing = \ dir -> Just . Map.findWithDefault [] dir <$> readIORef ref
            }
          setFolder' ref dir es = modifyIORef' ref (Map.insert dir es)
          counted inner = do
            seen <- newIORef []
            pure ( inner { probeListing = \ dir -> modifyIORef' seen (dir :) >> inner.probeListing dir }
                 , readIORef seen )
          withMemory insensitive es act = \ sb -> do
            ref <- newIORef (Map.fromList (es sb))
            (probe, seen) <- counted (memoryDisk' insensitive ref)
            cache <- newListingCache
            act sb ref probe (length . filter (== sb.rootDir) <$> seen) cache

      -- The folder is read again once for the importer's folder, not once for
      -- each of the two tiers that name it. Without the folder marked as read
      -- this resolution, the second tier reads it again.
      it "reads the folder once for the two tiers that name it, after another import has listed it" $
        withMemory True (\ sb -> [(sb.rootDir, ["Rates.l4"])]) $ \ sb _ probe rootListings cache -> do
          _ <- cliPass probe cache sb "prelude"
          rootListings `shouldReturn` 1
          res <- cliPass probe cache sb "rates"
          res.winner `shouldSatisfy` isNothing
          variantsByTier res `shouldBe` [("project root", ["Rates.l4"]), ("importer-relative", ["Rates.l4"])]
          rootListings `shouldReturn` 2

      -- `prelude` and k imports whose capitals are wrong, each resolved by the
      -- three rules: the folder is listed 1 + 3k times.
      forM_ [1, 2, 6 :: Int] $ \ k ->
        it ("lists the project folder " <> show (1 + 3 * k) <> " times for `prelude` and " <> show k <> " import(s) with wrong capitals, resolved three times each") $
          withMemory True (\ sb -> [(sb.rootDir, [ "M" <> show i <> ".l4" | i <- [1 .. k] ])]) $ \ sb _ probe rootListings cache -> do
            forM_ [1 .. 3 :: Int] $ \ _ ->
              forM_ ("prelude" : [ "m" <> show i | i <- [1 .. k] ]) $ \ m -> void (cliPass probe cache sb m)
            rootListings `shouldReturn` 1 + 3 * k

      -- An entry the disk calls absent (a directory, or a dangling link, named
      -- `zzmod.l4`) is a disagreement the other way round, and lasts as well.
      it "reads the folder again at each resolution after the first for an entry the disk calls absent" $ \ sb -> do
        ref <- newIORef (Map.fromList [(sb.rootDir, ["zzmod.l4"])])
        (inner, seen) <- counted (memoryDisk' False ref)
        let probe = inner { probeExists = \ _ -> pure False }
        cache <- newListingCache
        forM_ [1 .. 3 :: Int] $ \ _ -> void (cliPass probe cache sb "zzmod")
        length . filter (== sb.rootDir) <$> seen `shouldReturn` 3

      -- A name with an accented letter, on a disk that stores it taken apart
      -- (HFS+): the disk says yes to the composed spelling the IMPORT has, the
      -- listing has only the decomposed one, so a correct IMPORT disagrees with
      -- its listing every time, and the file is used.
      it "reads the folder again at each resolution after the first for a correct name that the disk stores taken apart" $ \ sb -> do
        let composed = "caf\xe9.l4"
            decomposed = "cafe\x301.l4"
        ref <- newIORef (Map.fromList [(sb.rootDir, [decomposed])])
        (inner, seen) <- counted (memoryDisk' False ref)
        let probe = inner { probeExists = \ p -> pure (takeFileName p == composed) }
        cache <- newListingCache
        res1 <- cliPass probe cache sb "caf\xe9"
        winnerFile res1 `shouldBe` Just (sb.rootDir </> composed)
        forM_ [2, 3 :: Int] $ \ _ -> void (cliPass probe cache sb "caf\xe9")
        length . filter (== sb.rootDir) <$> seen `shouldReturn` 3

      -- A limit that is stated: a case-only rename away from the spelling an
      -- IMPORT asks for, on a disk that ignores capitals. The kept listing
      -- still has `rates.l4` and the disk says yes to it, so they agree, and
      -- the import loads `Rates.l4` until the pass ends.
      it "loads a file renamed to other capitals, on a case-insensitive disk, until the next pass" $
        withMemory True (\ sb -> [(sb.rootDir, ["rates.l4"])]) $ \ sb ref probe _ cache -> do
          first <- cliPass probe cache sb "rates"
          winnerFile first `shouldBe` Just (sb.rootDir </> "rates.l4")
          setFolder' ref sb.rootDir ["Rates.l4"]
          stale <- cliPass probe cache sb "rates"
          winnerFile stale `shouldBe` Just (sb.rootDir </> "rates.l4")
          fresh <- newListingCache
          next <- cliPass probe fresh sb "rates"
          next.winner `shouldSatisfy` isNothing
          variantsByTier next `shouldBe` [("project root", ["Rates.l4"]), ("importer-relative", ["Rates.l4"])]

      -- And the three rules that resolve one IMPORT can answer it differently
      -- in one pass: another resolution reads the folder again between them.
      it "can answer one import differently twice in a pass, when another resolution reads the folder again between" $
        withMemory True (\ sb -> [(sb.rootDir, ["rates.l4"])]) $ \ sb ref probe _ cache -> do
          first <- cliPass probe cache sb "rates"
          winnerFile first `shouldBe` Just (sb.rootDir </> "rates.l4")
          setFolder' ref sb.rootDir ["Rates.l4", "zzother.l4"]
          again <- cliPass probe cache sb "rates"
          winnerFile again `shouldBe` Just (sb.rootDir </> "rates.l4")
          other <- cliPass probe cache sb "zzother"
          winnerFile other `shouldBe` Just (sb.rootDir </> "zzother.l4")
          third <- cliPass probe cache sb "rates"
          third.winner `shouldSatisfy` isNothing
          variantsByTier third `shouldBe` [("project root", ["Rates.l4"]), ("importer-relative", ["Rates.l4"])]

    -- Resolutions that overlap. A probe that blocks until the test releases it
    -- keeps one read in flight; the test waits until the other thread is
    -- blocked before it lets the read go on.
    describe "resolutions that overlap" $ do
      let waitUntilBlocked :: ThreadId -> IO ()
          waitUntilBlocked tid = go (20000 :: Int)
            where
              go 0 = expectationFailure "the other thread never blocked"
              go n = do
                st <- threadStatus tid
                case st of
                  ThreadBlocked BlockedOnMVar -> pure ()
                  _ -> yield >> threadDelay 500 >> go (n - 1)
          -- the listing that is the nth call tells the test it has begun, blocks
          -- until the test releases it, and then says what @blocked@ says; every
          -- other listing says the folder holds `zzmod.l4`
          probeBlockingOn nth gate entered calls blocked = LibraryProbe
            { probeExists = \ _ -> pure False
            , probeListing = \ _ -> do
                n <- atomicModifyIORef' calls (\ k -> (k + 1, k))
                if n == nth then putMVar entered () >> takeMVar gate >> pure blocked else pure (Just ["zzmod.l4"])
            }

      -- A reads the folder and fails to list it; B arrived meanwhile and
      -- waited for A's read. B must not take A's "no listing" for its answer:
      -- it asks again, and gets the listing.
      it "makes a resolution that waited for a read that gave no listing ask again" $ \ sb -> do
        gate <- newEmptyMVar
        entered <- newEmptyMVar
        calls <- newIORef (0 :: Int)
        resA <- newEmptyMVar
        resB <- newEmptyMVar
        let probe = probeBlockingOn 0 gate entered calls Nothing
        cache <- newListingCache
        tidA <- forkIO (readFolder probe cache sb.rootDir >>= putMVar resA)
        flip finally (killThread tidA) do
          withinLimit "the first read to begin listing the folder" (takeMVar entered)
          tidB <- forkIO (readFolder probe cache sb.rootDir >>= putMVar resB)
          flip finally (killThread tidB) do
            waitUntilBlocked tidB
            putMVar gate ()
            (a, aRead) <- withinLimit "the first resolution's answer" (takeMVar resA)
            (b, bRead) <- withinLimit "the second resolution, which waited for the first read, to ask again and answer" (takeMVar resB)
            isNothing a `shouldBe` True
            aRead `shouldBe` True
            isJust b `shouldBe` True
            bRead `shouldBe` True
            readIORef calls `shouldReturn` 2

      -- Two resolutions found the disk contradicting the same listing and both
      -- ask for it to be read again: one read serves both.
      it "reads the folder again once for two resolutions that saw the same listing" $ \ sb -> do
        calls <- newIORef (0 :: Int)
        let probe = LibraryProbe
              { probeExists = \ _ -> pure False
              , probeListing = \ _ -> atomicModifyIORef' calls (\ k -> (k + 1, ())) >> pure (Just ["zzmod.l4"])
              }
        cache <- newListingCache
        (Just seen, _) <- readFolder probe cache sb.rootDir
        Just first <- rereadFolder probe cache sb.rootDir seen
        Just second <- rereadFolder probe cache sb.rootDir seen
        (first.readNo, second.readNo) `shouldBe` (1, 1)
        readIORef calls `shouldReturn` 2

      it "reads the folder again once for two resolutions that saw the same listing and overlap" $ \ sb -> do
        gate <- newEmptyMVar
        entered <- newEmptyMVar
        calls <- newIORef (0 :: Int)
        resA <- newEmptyMVar
        resB <- newEmptyMVar
        let probe = probeBlockingOn 1 gate entered calls (Just ["zzmod.l4"])
        cache <- newListingCache
        (Just seen, _) <- readFolder probe cache sb.rootDir
        tidA <- forkIO (rereadFolder probe cache sb.rootDir seen >>= putMVar resA)
        flip finally (killThread tidA) do
          withinLimit "the first read again to begin listing the folder" (takeMVar entered)
          tidB <- forkIO (rereadFolder probe cache sb.rootDir seen >>= putMVar resB)
          flip finally (killThread tidB) do
            waitUntilBlocked tidB
            putMVar gate ()
            Just a <- withinLimit "the first resolution's second listing" (takeMVar resA)
            Just b <- withinLimit "the second resolution, which met the same listing, to be served by the first read" (takeMVar resB)
            (a.readNo, b.readNo) `shouldBe` (1, 1)
            readIORef calls `shouldReturn` 2

    -- A read that fails is not kept: a probe that throws, or a thread that is
    -- killed while it lists, must not leave a slot that is empty, or `Nothing`,
    -- for the rest of the pass.
    describe "a listing that fails is not kept" $ do
      let importer sb = toNormalizedFilePath (sb.siblingDir </> "importer.l4")
          inPass probe cache sb = resolveLibraryFor probe cache AmbientLibraries sb.rootDir
            (Just (importer sb)) (Just (importer sb))

      it "reads the folder again after a probe that threw" $ \ sb -> do
        calls <- newIORef (0 :: Int)
        let probe = LibraryProbe
              { probeExists = \ p -> pure (takeDirectory p == sb.rootDir && takeFileName p == "zzmod.l4")
              , probeListing = \ dir -> do
                  n <- atomicModifyIORef' calls (\ k -> (k + 1, k))
                  if n == 0 then throwIO (ErrorCall "listing failed")
                  else pure (Just (if dir == sb.rootDir then ["zzmod.l4"] else []))
              }
        cache <- newListingCache
        inPass probe cache sb "zzmod" `shouldThrow` anyErrorCall
        second <- withinLimit "the resolution after a read that threw, which must read the folder again" (inPass probe cache sb "zzmod")
        second.unlistedFolders `shouldBe` []
        winnerFile second `shouldBe` Just (sb.rootDir </> "zzmod.l4")
        readIORef calls `shouldReturn` 2

      -- The real probe turns a failure to list into 'Nothing' (a folder that
      -- is not there, or that the user may not read), so that is the answer
      -- that must not stick: on a case-insensitive disk it means that any
      -- capitals are accepted.
      it "reads the folder again after a read that said it could not list" $ \ sb -> do
        calls <- newIORef (0 :: Int)
        let probe = LibraryProbe
              { probeExists = \ p -> pure (takeDirectory p == sb.rootDir && takeFileName p == "zzmod.l4")
              , probeListing = \ dir -> do
                  n <- atomicModifyIORef' calls (\ k -> (k + 1, k))
                  pure if n == 0 then Nothing else Just (if dir == sb.rootDir then ["zzmod.l4"] else [])
              }
        cache <- newListingCache
        first <- withinLimit "the resolution that could not list the folder" (inPass probe cache sb "zzmod")
        first.unlistedFolders `shouldBe` [sb.rootDir]
        second <- withinLimit "the resolution after a read that could not list the folder, which must read it again" (inPass probe cache sb "zzmod")
        second.unlistedFolders `shouldBe` []
        winnerFile second `shouldBe` Just (sb.rootDir </> "zzmod.l4")
        readIORef calls `shouldReturn` 2

      it "reads the folder again after the thread that was listing it was killed" $ \ sb -> do
        calls <- newIORef (0 :: Int)
        entered <- newEmptyMVar
        let probe = LibraryProbe
              { probeExists = \ _ -> pure False
              , probeListing = \ _ -> do
                  n <- atomicModifyIORef' calls (\ k -> (k + 1, k))
                  if n == 0 then putMVar entered () >> threadDelay 1000000000 >> pure Nothing
                  else pure (Just ["Zzmod.l4"])
              }
        cache <- newListingCache
        tid <- forkIO (void (inPass probe cache sb "zzmod"))
        withinLimit "the thread that lists the folder to begin" (takeMVar entered)
        killThread tid
        again <- withinLimit "the resolution after the killed read, which must read the folder again" (inPass probe cache sb "zzmod")
        variantsByTier again `shouldSatisfy` (("project root", ["Zzmod.l4"]) `elem`)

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
