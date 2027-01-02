-- | Shared deployment loading and compilation logic.
--
-- Used by Application (eager/lazy startup) and DataPlane (compile-on-first-request).
module DeploymentLoader (
  loadAndRegister,
  warnImportsUnderHeadings,
  importsUnderHeadingsIn,
  loadAllAndRegister,
  checkDeployments,
  CheckedDeployment (..),
  triggerCompilationIfPending,
  tryCompileWithTimeout,
  withCompileMemoryLimit,
  CompilationResult (..),
) where

import qualified BundleStore
import BundleStore (BundleStore)
import Compiler (checkStoredBundle, compileStoredBundle)
import Logging (Logger, logInfo, logWarn, logError, logDebug)
import Options (Options (..))
import qualified Shared
import Types
import UndeclaredReach (UndeclaredName)

import Control.Concurrent (getNumCapabilities, newQSem, signalQSem, waitQSem)
import Control.Concurrent.Async (async, mapConcurrently)
import Control.Concurrent.STM (TVar, atomically, modifyTVar', readTVar, retry)
import Control.DeepSeq (NFData, force)
import Data.IORef (newIORef, readIORef, writeIORef)
import Control.Exception (ErrorCall (..), SomeAsyncException, SomeException, bracket_, catch, displayException, evaluate, finally, fromException, throwIO, try)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.Reader (asks, ask)
import Data.Aeson (toJSON)
import Control.Monad (forM_, void, when)
import Data.Int (Int64)
import Data.Maybe (fromMaybe)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import L4.Parser (execProgramParser)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.TypeCheck (importsUnderHeadings)
import Language.LSP.Protocol.Types (normalizedFilePathToUri, toNormalizedFilePath)
import System.FilePath (takeExtension)
import qualified Version
import GHC.Conc (setAllocationCounter, enableAllocationLimit, disableAllocationLimit)
import GHC.IO.Exception (AllocationLimitExceeded (..))
import System.Timeout (timeout)

-- | Load a deployment from the store and register it.
--
-- The stored sources are compiled afresh, as a deploy compiles them, under the
-- same @--compile-timeout@ and @--max-compile-memory-mb@. Nothing is kept of an
-- earlier compile: a deployment is exactly what its sources compile to now, so
-- one that no longer parses or type-checks is registered as failed, with the
-- errors a deploy of those sources would get. The one exception is an
-- @IMPORT@ below a @§@ heading, which a new deploy is refused for and a restore
-- lets through with a warning ('compileFromSource'). A @bundle.cbor@ that an
-- older build left beside the sources is not read, and not touched.
--
-- A deployment that cannot be loaded does not stop the service. The compiler
-- can raise an error instead of refusing a source (inputs whose names collide
-- once sanitised do), and a store can hold a @metadata.json@ that does not
-- decode; either is registered as failed, with the message, like a refusal,
-- for the eager startup and the lazy one alike. An asynchronous exception (the
-- thread being cancelled) is not the deployment's, and goes on.
loadAndRegister :: Logger -> Options -> TVar (Map.Map DeploymentId DeploymentState) -> BundleStore -> Text -> IO ()
loadAndRegister logger options registry store deployId = do
  outcome <- try (loadAndRegisterThrowing logger options registry store deployId)
  case outcome of
    Right () -> pure ()
    Left e
      | Just (_ :: SomeAsyncException) <- fromException e -> throwIO e
      | otherwise -> do
          let msg = failureMessage e
          logError logger "Deployment failed"
            [ ("deploymentId", toJSON deployId)
            , ("error", toJSON msg)
            ]
          atomically $ modifyTVar' registry $
            Map.insert (DeploymentId deployId) (DeploymentFailed msg)

-- | 'loadAndRegister', without the net under it.
loadAndRegisterThrowing :: Logger -> Options -> TVar (Map.Map DeploymentId DeploymentState) -> BundleStore -> Text -> IO ()
loadAndRegisterThrowing logger options registry store deployId = do
  -- Load sources and metadata (always needed)
  (sources, storedMeta) <- BundleStore.loadBundle store deployId

  let compileTimeoutMicros = options.compileTimeout * 1_000_000
      compileMemLimitMb = options.maxCompileMemoryMb

  logDebug logger "Compiling deployment"
    [("deploymentId", toJSON deployId)]
  result <- compileFromSource logger compileTimeoutMicros compileMemLimitMb deployId sources

  case result of
    Right (fns, meta0) -> do
      -- The operator-supplied description and the deploy-time version strings
      -- are not derived from sources, so the compiler can't
      -- reproduce them — restore them from the persisted StoredMetadata so the
      -- version (and the counters encoded in it) survives restarts.
      --
      -- Deployments that predate versioning have no stored deploymentVersion;
      -- backfill them to {major}.0.0 on this (re)compile so they aren't left
      -- blank until their next redeploy. The next redeploy then bumps RUNNING
      -- from this baseline (→ {major}.0.1). We persist the backfill to
      -- metadata.json below so it freezes — it won't recompute (or re-major) on
      -- a later restart under a different service major.
      let storedDepVersion = fromMaybe "" storedMeta.smDeploymentVersion
          backfilled = Text.null storedDepVersion
          depVersion =
            if backfilled
              then Text.pack (show Version.serviceMajor) <> ".0.0"
              else storedDepVersion
          svcVersion = case storedMeta.smServiceVersion of
            Just v | not (Text.null v) -> v
            _                          -> Version.serviceVersion
          meta = meta0
            { metaDescription = storedMeta.smDescription
            , metaServiceVersion = svcVersion
            , metaDeploymentVersion = depVersion
            }
      atomically $ modifyTVar' registry $
        Map.insert (DeploymentId deployId) (DeploymentReady fns meta)
      -- Persist the backfilled version to metadata.json (once), so it's frozen
      -- across restarts. Non-fatal: a write failure just means it re-backfills
      -- (deterministically) next time.
      when backfilled $
        BundleStore.saveStoredMetadata store deployId
          storedMeta
            { BundleStore.smServiceVersion = Just svcVersion
            , BundleStore.smDeploymentVersion = Just depVersion
            }
          `catch` \(e :: SomeException) ->
            logWarn logger "Failed to persist backfilled version (non-fatal)"
              [ ("deploymentId", toJSON deployId)
              , ("error", toJSON (displayException e))
              ]
      -- Cache the full metadata to disk so it survives restarts.
      -- This is optional — a write failure must not fail the deployment.
      BundleStore.saveMetadataCache store deployId (Shared.encodeMetadataCache meta)
        `catch` \(e :: SomeException) ->
          logWarn logger "Failed to save metadata cache (non-fatal)"
            [ ("deploymentId", toJSON deployId)
            , ("error", toJSON (displayException e))
            ]
      logInfo logger "Deployment ready"
        [("deploymentId", toJSON deployId)]
    Left err -> do
      atomically $ modifyTVar' registry $
        Map.insert (DeploymentId deployId) (DeploymentFailed err)
      logError logger "Deployment failed"
        [ ("deploymentId", toJSON deployId)
        , ("error", toJSON err)
        ]

-- | A WARN for each @IMPORT@ below a @§@ heading in the sources of a stored
-- deployment (the deployment, the file, the line and the module's name).
--
-- Such an @IMPORT@ is not read, and a new deploy that holds one is refused
-- (the checker's @import/under-heading@). A deployment stored before that
-- error existed may hold one, and refusing it at the next restart would take
-- away a deployment that was serving. So a restore compiles the stored sources
-- as they are, with that one error left out ('Compiler.compileStoredBundle'),
-- and says so here. The @IMPORT@ was never read, so the deployment answers as
-- it did.
warnImportsUnderHeadings :: Logger -> Text -> Map.Map FilePath Text -> IO ()
warnImportsUnderHeadings logger deployId = logImportsUnderHeadings logger deployId . importsUnderHeadingsIn

-- | The WARNs of 'warnImportsUnderHeadings', for a list already worked out.
logImportsUnderHeadings :: Logger -> Text -> [(FilePath, Maybe Int, Text)] -> IO ()
logImportsUnderHeadings logger deployId found =
  forM_ found \ (path, line, name) ->
    logWarn logger "Stored deployment has an IMPORT below a § heading, which is not read; a new deploy of it would be refused"
      [ ("deploymentId", toJSON deployId)
      , ("file", toJSON path)
      , ("line", toJSON line)
      , ("module", toJSON name)
      ]

-- | Each @IMPORT@ below a @§@ heading in the @.l4@ files of a bundle: the file,
-- the line, and the module's name as it would be written, in the order of the
-- files and then of the lines.
--
-- Which @IMPORT@s are named is what 'importsUnderHeadings' names, the function
-- the checker's error is made from, so the two cannot disagree. A file that
-- does not parse is passed over here, and the compile reports it. It parses
-- only a file that has both a @§@ heading and an @IMPORT@ in it, since such an
-- @IMPORT@ needs a heading above it (@§@ is the only way to write one).
importsUnderHeadingsIn :: Map.Map FilePath Text -> [(FilePath, Maybe Int, Text)]
importsUnderHeadingsIn sources =
  [ (path, (\ r -> r.start.line) <$> mrange, name)
  | (path, content) <- Map.toList sources
  , takeExtension path == ".l4"
  , "\167" `Text.isInfixOf` content
  , "IMPORT" `Text.isInfixOf` content
  , Right (m, _) <- [execProgramParser (normalizedFilePathToUri (toNormalizedFilePath ("./" <> path))) content]
  , (name, mrange) <- importsUnderHeadings m
  ]

-- | Load every deployment of a store, as many at once as there are
-- capabilities.
--
-- A restart compiles each deployment as a deploy does, under
-- @--compile-timeout@ and @--max-compile-memory-mb@, and a timeout counts
-- wall-clock time. If every deployment started together, each would be waiting
-- for the CPU behind all the others, and a store large enough would run every
-- one of them out of time at once.
loadAllAndRegister :: Logger -> Options -> TVar (Map.Map DeploymentId DeploymentState) -> BundleStore -> [Text] -> IO ()
loadAllAndRegister logger options registry store deployIds =
  void (boundedByCapabilities (loadAndRegister logger options registry store) deployIds)

-- | Run an action on every item, as many at once as there are capabilities, and
-- give the results in the order of the items.
boundedByCapabilities :: (a -> IO b) -> [a] -> IO [b]
boundedByCapabilities act items = do
  capabilities <- getNumCapabilities
  slot <- newQSem capabilities
  mapConcurrently (bracket_ (waitQSem slot) (signalQSem slot) . act) items

-- | What a deployment's failure says: the message of an @error@ the compiler
-- raised, or the exception as it displays.
failureMessage :: SomeException -> Text
failureMessage e = case fromException e of
  Just (ErrorCall err) -> Text.pack err
  Nothing -> Text.pack (displayException e)

-- | What checking one stored deployment gave ('checkDeployments').
data CheckedDeployment a = CheckedDeployment
  { cdId :: !Text
  , cdResult :: !(Either Text a)
  -- ^ What was asked of the compiled deployment, or why it does not compile.
  , cdUnders :: ![(FilePath, Maybe Int, Text)]
  -- ^ The @IMPORT@s below a @§@ heading that its sources hold
  -- ('importsUnderHeadingsIn').
  }

-- | Compile every deployment of a store, as a restart would, and say for each
-- why it does not compile, or what the given question answers about it.
--
-- This is 'loadAllAndRegister' without what it keeps. Each deployment is read
-- from the store and compiled by the same code, under the same
-- @--compile-timeout@ and @--max-compile-memory-mb@, with the same bound on how
-- many compile at once, and a deployment that cannot be loaded (a
-- @metadata.json@ that does not decode, a compiler error) is failed with its
-- message. Nothing is registered and nothing is written: not the backfilled
-- version that a load persists, not the metadata cache. The store is only read.
--
-- The question is asked of a compiled deployment before the next one may take
-- its place, and its answer is worked out whole there, so that the checked
-- modules, which the undeclared names are read from, are not all kept at once.
-- It is outside the limits, which are those of a restart, and a restart does not
-- ask it. It is given the functions, the metadata that the compile made and the
-- undeclared names.
--
-- Each deployment comes with the @IMPORT@s below a @§@ heading that its sources
-- hold ('importsUnderHeadingsIn'): a restart compiles it without the error
-- that a new deploy of it would be refused for, so it is @ok@ either way, and
-- the report says which @IMPORT@s a rollout lets through.
checkDeployments
  :: NFData a
  => Logger
  -> Options
  -> BundleStore
  -> (Text -> (Map.Map Text ValidatedFunction, DeploymentMetadata, [UndeclaredName]) -> IO a)
  -> [Text]
  -> IO [CheckedDeployment a]
checkDeployments logger options store question =
  boundedByCapabilities (checkDeployment logger options store question)

-- | 'checkDeployments', for one.
--
-- The list of @IMPORT@s is the one the compile logs, worked out inside its
-- limits and before it ('compileFromSourceListing'), so it is given when the
-- compile then fails, times out or raises an error, and is empty only when the
-- limits cut off the listing itself, or the sources cannot be read.
checkDeployment
  :: NFData a
  => Logger
  -> Options
  -> BundleStore
  -> (Text -> (Map.Map Text ValidatedFunction, DeploymentMetadata, [UndeclaredName]) -> IO a)
  -> Text
  -> IO (CheckedDeployment a)
checkDeployment logger options store question deployId = do
  loaded <- try (BundleStore.loadBundle store deployId)
  case loaded of
    Left e
      | Just (_ :: SomeAsyncException) <- fromException e -> throwIO e
      | otherwise -> pure (CheckedDeployment deployId (Left (failureMessage e)) [])
    Right (sources, _storedMeta) -> do
      (outcome, unders) <- compileFromSourceListing checkStoredBundle logger (options.compileTimeout * 1_000_000) options.maxCompileMemoryMb deployId sources
      result <- case outcome of
        Left e -> pure (Left (failureMessage e))
        Right (Left why) -> pure (Left why)
        Right (Right compiled) -> Right <$> (question deployId compiled >>= evaluate . force)
      pure (CheckedDeployment deployId result unders)

-- | If the deployment is in Pending state, compile it synchronously.
-- Atomically transitions Pending → Compiling, then blocks until compilation
-- finishes (updating to Ready or Failed). This makes the first request to a
-- lazy-loaded deployment slower but avoids requiring the client to poll.
-- Concurrent callers that arrive while compilation is already in progress
-- will see DeploymentCompiling and are not affected.
triggerCompilationIfPending :: DeploymentId -> AppM ()
triggerCompilationIfPending deployId = do
  env <- asks id
  wasPending <- liftIO $ atomically $ do
    registry <- readTVar env.deploymentRegistry
    case Map.lookup deployId registry of
      Just (DeploymentPending _) -> do
        modifyTVar' env.deploymentRegistry $
          Map.insert deployId DeploymentCompiling
        pure True
      _ -> pure False
  liftIO $ case wasPending of
    True -> do
      let DeploymentId did = deployId
      loadAndRegister env.logger env.options env.deploymentRegistry env.bundleStore did
        `catch` \(e :: SomeException) -> do
          logError env.logger "Compilation threw an exception"
            [ ("deploymentId", toJSON did)
            , ("error", toJSON (displayException e))
            ]
          atomically $ modifyTVar' env.deploymentRegistry $
            Map.insert deployId (DeploymentFailed "Compilation failed unexpectedly")
    False -> pure ()

-- | Result of an optimistic compilation attempt.
data CompilationResult
  = CompilationReady !(Map.Map Text ValidatedFunction) !DeploymentMetadata
  -- ^ Compilation finished in time (or was already ready).
  | CompilationInProgress
  -- ^ Compilation started but did not finish within the timeout.
  -- The compilation continues in the background; the client should retry.
  | CompilationError !Text
  -- ^ Compilation failed or the deployment was not found.

-- | Try to compile a deployment within a timeout (microseconds).
-- If already Ready, returns immediately. If Pending, starts background
-- compilation and waits up to the timeout. If Compiling (by another request),
-- waits up to the timeout for it to finish. Returns 'CompilationInProgress'
-- if the timeout expires before compilation completes.
tryCompileWithTimeout :: DeploymentId -> Int -> AppM CompilationResult
tryCompileWithTimeout deployId timeoutMicros = do
  env <- ask
  let registryTVar = env.deploymentRegistry
  state <- liftIO $ atomically $ Map.lookup deployId <$> readTVar registryTVar
  case state of
    Just (DeploymentReady fns meta) -> pure (CompilationReady fns meta)
    Just (DeploymentFailed err) -> pure (CompilationError err)
    Nothing -> pure (CompilationError "Deployment not found")
    Just (DeploymentPending _) -> do
      -- Atomically transition Pending → Compiling, or detect another thread did it
      wasPending <- liftIO $ atomically $ do
        reg <- readTVar registryTVar
        case Map.lookup deployId reg of
          Just (DeploymentPending _) -> do
            modifyTVar' registryTVar $ Map.insert deployId DeploymentCompiling
            pure True
          _ -> pure False
      if wasPending
        then do
          -- We won the race: start compilation in the background
          let DeploymentId did = deployId
          _ <- liftIO $ async $
            loadAndRegister env.logger env.options registryTVar env.bundleStore did
              `catch` \(e :: SomeException) -> do
                logError env.logger "Compilation threw an exception"
                  [ ("deploymentId", toJSON did)
                  , ("error", toJSON (displayException e))
                  ]
                atomically $ modifyTVar' registryTVar $
                  Map.insert deployId (DeploymentFailed "Compilation failed unexpectedly")
          waitForResult registryTVar deployId timeoutMicros
        else
          -- Another thread transitioned it; wait for the result
          waitForResult registryTVar deployId timeoutMicros
    Just DeploymentCompiling ->
      waitForResult registryTVar deployId timeoutMicros

-- | Wait for a deployment to leave 'DeploymentCompiling' state, with a timeout.
-- Uses STM retry to block efficiently until the TVar changes.
waitForResult :: TVar (Map.Map DeploymentId DeploymentState) -> DeploymentId -> Int -> AppM CompilationResult
waitForResult registryTVar deployId timeoutMicros = do
  mResult <- liftIO $ timeout timeoutMicros $ atomically $ do
    reg <- readTVar registryTVar
    case Map.lookup deployId reg of
      Just DeploymentCompiling -> retry  -- block until state changes
      Just (DeploymentReady fns meta) -> pure (CompilationReady fns meta)
      Just (DeploymentFailed err) -> pure (CompilationError err)
      _ -> pure (CompilationError "Deployment disappeared during compilation")
  pure $ case mResult of
    Nothing -> CompilationInProgress
    Just r  -> r

-- | Run a compile under @--max-compile-memory-mb@, an allocation limit on the
-- calling thread alone, and lift the limit when the compile ends, however it
-- ends, as 'EvalLimits.withThreadLimits' lifts an evaluation's. The thread goes on
-- to other work that the limit is not for: a lazy load compiles on the thread
-- that serves the connection's next request, and a deploy job goes on to
-- check for breaking changes, save the bundle and register it
-- ('ControlPlane.runDeployJob'). Left on, the limit ran out in that work and
-- stopped the job before it was applied (smucclaw/l4-ide#1131).
withCompileMemoryLimit :: Int -> IO a -> IO a
withCompileMemoryLimit memLimitMb act =
  ( do
      setAllocationCounter (fromIntegral memLimitMb * 1024 * 1024 :: Int64)
      enableAllocationLimit
      act
  ) `finally` disableAllocationLimit

-- | Compile from source with timeout and memory limit.
--
-- This is for stored sources, a restore or a check of the store: they are
-- compiled as they are, letting an @IMPORT@ below a @§@ heading through with a
-- warning for each ('warnImportsUnderHeadings',
-- 'Compiler.compileStoredBundle'). The warnings are worked out inside the
-- limits, since that parses each file that has an @IMPORT@.
compileFromSource
  :: Logger
  -> Int  -- ^ timeout in microseconds
  -> Int  -- ^ memory limit in MB
  -> Text
  -> Map.Map FilePath Text
  -> IO (Either Text (Map.Map Text ValidatedFunction, DeploymentMetadata))
compileFromSource logger timeoutMicros memLimitMb deployId sources = do
  (outcome, _) <- compileFromSourceListing compileStoredBundle logger timeoutMicros memLimitMb deployId sources
  either throwIO pure outcome

-- | 'compileFromSource', also giving the @IMPORT@s below a @§@ heading that it
-- logs. They are worked out first, inside the same limits, and kept aside, so
-- they are known when the compile then fails, runs out of time or memory, or
-- raises an error, which is handed back rather than thrown
-- ('checkDeployment' reports it). An asynchronous exception is not the
-- deployment's, and goes on.
compileFromSourceListing
  :: (Logger -> Text -> Map.Map FilePath Text -> IO (Either Text a))
  -- ^ the compile: 'compileStoredBundle', or 'checkStoredBundle' for the check
  -> Logger
  -> Int  -- ^ timeout in microseconds
  -> Int  -- ^ memory limit in MB
  -> Text
  -> Map.Map FilePath Text
  -> IO (Either SomeException (Either Text a), [(FilePath, Maybe Int, Text)])
compileFromSourceListing compile logger timeoutMicros memLimitMb deployId sources = do
  found <- newIORef []
  let limited = withCompileMemoryLimit memLimitMb do
        unders <- evaluate (force (importsUnderHeadingsIn sources))
        writeIORef found unders
        logImportsUnderHeadings logger deployId unders
        compile logger deployId sources
  outcome <- try $ timeout timeoutMicros limited
    `catch` \AllocationLimitExceeded -> do
      logError logger "Compilation exceeded memory limit"
        [ ("deploymentId", toJSON deployId)
        , ("maxCompileMemoryMb", toJSON memLimitMb)
        ]
      pure Nothing
  unders <- readIORef found
  result <- case outcome of
    Left e
      | Just (_ :: SomeAsyncException) <- fromException e -> throwIO e
      | otherwise -> pure (Left e)
    Right Nothing -> do
      logError logger "Compilation timed out or exceeded memory limit"
        [("deploymentId", toJSON deployId)]
      pure (Right (Left "Compilation timed out or exceeded memory limit"))
    Right (Just r) -> pure (Right r)
  pure (result, unders)
