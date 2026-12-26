-- | Shared deployment loading and compilation logic.
--
-- Used by Application (eager/lazy startup) and DataPlane (compile-on-first-request).
module DeploymentLoader (
  loadAndRegister,
  warnImportsUnderHeadings,
  loadAllAndRegister,
  triggerCompilationIfPending,
  tryCompileWithTimeout,
  CompilationResult (..),
) where

import qualified BundleStore
import BundleStore (BundleStore)
import Compiler (compileStoredBundle)
import Logging (Logger, logInfo, logWarn, logError, logDebug)
import Options (Options (..))
import qualified Shared
import Types

import Control.Concurrent (getNumCapabilities, newQSem, signalQSem, waitQSem)
import Control.Concurrent.Async (async, mapConcurrently_)
import Control.Concurrent.STM (TVar, atomically, modifyTVar', readTVar, retry)
import Control.Exception (ErrorCall (..), SomeAsyncException, SomeException, bracket_, catch, displayException, finally, fromException, throwIO, try)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.Reader (asks, ask)
import Data.Aeson (toJSON)
import Control.Monad (forM_, when)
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
          let msg = case fromException e of
                Just (ErrorCall err) -> Text.pack err
                Nothing -> Text.pack (displayException e)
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
--
-- Which @IMPORT@s are named is what 'importsUnderHeadings' names, the function
-- the checker's error is made from, so the two cannot disagree. A file that
-- does not parse is passed over here, and the compile reports it.
warnImportsUnderHeadings :: Logger -> Text -> Map.Map FilePath Text -> IO ()
warnImportsUnderHeadings logger deployId sources =
  forM_ (Map.toList sources) \ (path, content) ->
    when (takeExtension path == ".l4" && "IMPORT" `Text.isInfixOf` content) $
      case execProgramParser (normalizedFilePathToUri (toNormalizedFilePath ("./" <> path))) content of
        Left _ -> pure ()
        Right (m, _) ->
          forM_ (importsUnderHeadings m) \ (name, mrange) ->
            logWarn logger "Stored deployment has an IMPORT below a § heading, which is not read; a new deploy of it would be refused"
              [ ("deploymentId", toJSON deployId)
              , ("file", toJSON path)
              , ("line", toJSON ((\ r -> r.start.line) <$> mrange))
              , ("module", toJSON name)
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
loadAllAndRegister logger options registry store deployIds = do
  capabilities <- getNumCapabilities
  slot <- newQSem capabilities
  mapConcurrently_
    (bracket_ (waitQSem slot) (signalQSem slot) . loadAndRegister logger options registry store)
    deployIds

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

-- | Compile from source with timeout and memory limit.
--
-- The stored sources are compiled as they are, letting an @IMPORT@ below a
-- @§@ heading through with a warning for each ('warnImportsUnderHeadings',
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
  let memLimitBytes = fromIntegral memLimitMb * 1024 * 1024 :: Int64
      compileLimited = do
        setAllocationCounter memLimitBytes
        enableAllocationLimit
        warnImportsUnderHeadings logger deployId sources
        compileStoredBundle logger deployId sources
  -- The limit is lifted when the compile ends, as 'DataPlane.timeoutAction'
  -- lifts an evaluation's: a lazy load compiles on the thread that serves the
  -- connection's next request.
  mResult <- timeout timeoutMicros (compileLimited `finally` disableAllocationLimit)
    `catch` \AllocationLimitExceeded -> do
      logError logger "Compilation exceeded memory limit"
        [ ("deploymentId", toJSON deployId)
        , ("maxCompileMemoryMb", toJSON memLimitMb)
        ]
      pure Nothing
  case mResult of
    Nothing -> do
      logError logger "Compilation timed out or exceeded memory limit"
        [("deploymentId", toJSON deployId)]
      pure $ Left "Compilation timed out or exceeded memory limit"
    Just result -> pure result
